using Moq;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// Settings > SIS link (script 127), with the repository mocked and SIS faked: "Test connection" and "Load SIS branches"
/// sign out of SIS when they are done (every sign-in is a 7-day session in SIS), whatever happened; with the date rule
/// "last day of the month", Test connection has SIS check a second sample dated the last day of the previous month, and
/// says plainly when SIS refuses that day from this user (back-dating) - SIS checks closed days only when it saves - and
/// calls the earlier day fine only when SIS found nothing at all wrong with it. A password SIS refuses is marked at once,
/// and nothing signs in with it again until it is saved again. The testing site's database key goes to every client.
/// </summary>
public class SisLinkServiceTests
{
    private static readonly GatewayKeyProtector Protector = new("a-made-up-server-signing-key-for-tests-only-0123456789");

    private sealed class FakeSis : ISisClient
    {
        public List<string> Calls { get; } = [];
        public List<IReadOnlyList<SisImportRow>> Imports { get; } = [];
        public SisException? LookupsFail { get; set; }
        public Func<IReadOnlyList<SisImportRow>, SisImportResult>? Answer { get; set; }
        public SisWorkingDay? Day { get; set; } = new() { Date = "2026-12-02", CanBackDate = true };
        public SisException? SignInFails { get; set; }

        public SisSession? Session { get; private set; }

        public Task SignInAsync(string companyRef, string email, string password, CancellationToken cancellationToken = default)
        {
            Calls.Add("signIn");
            if (SignInFails is not null) throw SignInFails;
            Session = new SisSession { Company = new SisCompany { Id = 2, Code = "MOKA", Name = "Moka & Co" }, Modules = ["Expenses"], Permissions = ["Expenses.View", "Expenses.Post"] };
            return Task.CompletedTask;
        }

        public Task<SisLookups> GetLookupsAsync(CancellationToken cancellationToken = default)
        {
            Calls.Add("lookups");
            if (LookupsFail is not null) throw LookupsFail;
            return Task.FromResult(new SisLookups
            {
                Branches = [new SisBranch { Id = 3, Code = "HAM", Name = "Hamra" }],
                Categories = [new SisCategory { Id = 1, Name = "Salaries", IsActive = true }],
                Currencies = [new SisCurrency { Id = 1, Code = "USD", IsActive = true, IsBase = true }],
            });
        }

        public Task<SisWorkingDay?> GetWorkingDayAsync(CancellationToken cancellationToken = default) { Calls.Add("day"); return Task.FromResult(Day); }

        public Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, SisSendContext? context = null, CancellationToken cancellationToken = default)
        {
            Calls.Add(dryRun ? "dry" : "import");
            Imports.Add(rows);
            return Task.FromResult(Answer?.Invoke(rows) ?? new SisImportResult
            {
                DryRun = dryRun,
                Rows = rows.Select(r => new SisImportRowResult { RowNumber = r.RowNumber, Action = "add" }).ToList(),
                Added = rows.Count,
            });
        }

        public Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default)
            => Task.FromResult<IReadOnlyList<SisExpenseRow>>([]);

        public List<SisSendContext?> Contexts { get; } = [];
        public int? LastSendId => null;
        public Task<IReadOnlyList<SisBranchFull>> GetBranchesAsync(bool includeInactive, CancellationToken cancellationToken = default)
            => Task.FromResult<IReadOnlyList<SisBranchFull>>([]);
        public Task<string> PostLoggedAsync(string path, object body, bool dryRun, SisSendContext? context, Func<int, string, SisSendVerdict> classify,
            string what, CancellationToken cancellationToken = default) => throw new NotSupportedException("not used by these tests");

        public Task SignOutAsync(CancellationToken cancellationToken = default) { Calls.Add("signOut"); return Task.CompletedTask; }
    }

    private sealed class Factory(FakeSis sis) : ISisClientFactory
    {
        public List<(string Url, string? Key)> Made { get; } = [];
        public ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null) { Made.Add((baseUrl, databaseKey)); return sis; }
    }

    private static readonly DateTime Saved = new(2026, 11, 20, 8, 15, 30, 123, DateTimeKind.Utc);

    private static (SisLinkService Service, FakeSis Sis, Mock<ISisLinkRepository> Repo, SisLinkRow Link, Factory Factory) Make(
        string dateRule = "PeriodEnd", bool sameServer = false)
    {
        var repo = new Mock<ISisLinkRepository>();
        var link = new SisLinkRow
        {
            Enabled = true, CompanyRef = "MOKA", CategoryName = "Salaries", PaymentType = "Bank", DateRule = dateRule,
            CredentialsCipher = SisCredentials.Protect(Protector, "hrms@example.com", "not-a-real-password"),
            ModifiedAtUtc = Saved,
        };
        repo.Setup(r => r.GetLinkAsync()).ReturnsAsync(() => new SisLinkStore(link,
            [new SisBranchMapRow { BranchId = 1, BranchName = "Hamra", BranchIsActive = true, SisBranchId = 3, SisBranchName = "Hamra" }]));
        repo.Setup(r => r.MarkSignInRefusedAsync(It.IsAny<byte[]>(), It.IsAny<DateTime?>()))
            .Callback(() => link.SignInRefusedAtUtc = new DateTime(2026, 12, 2, 9, 0, 0, DateTimeKind.Utc))
            .ReturnsAsync(true);
        var sis = new FakeSis();
        var factory = new Factory(sis);
        var reader = new SisLinkReader(repo.Object, Protector, new SisServerFacts(false, sameServer));
        return (new SisLinkService(repo.Object, reader, Protector, factory), sis, repo, link, factory);
    }

    [Fact]
    public async Task Test_connection_signs_out_at_the_end_and_checks_an_earlier_day_with_the_period_end_rule()
    {
        var (service, sis, _, _, _) = Make();

        var result = await service.TestAsync();

        Assert.True(result.Ok);
        Assert.Equal(["signIn", "lookups", "day", "dry", "signOut"], sis.Calls);
        var rows = Assert.Single(sis.Imports);
        Assert.Equal([(1, (string?)null), (2, "2026-11-30")], rows.Select(r => (r.RowNumber, r.Date)));    // today, and last month's last day
        Assert.All(rows, r => Assert.Equal(SisLinkService.SampleReference, r.Reference));
        Assert.Equal("ok", Assert.Single(result.Steps, s => s.Step == "backDate").Outcome);
        Assert.Equal("SIS accepts a sample expense of 1.00 USD for Hamra (checked only, not saved).", Assert.Single(result.Steps, s => s.Step == "sample").Message);
    }

    [Fact]
    public async Task An_earlier_day_SIS_refuses_is_a_warning_in_SIS_s_words_and_the_sample_itself_still_passes()
    {
        var (service, sis, _, _, _) = Make();
        sis.Answer = rows => new SisImportResult
        {
            DryRun = true,
            Rows = rows.Select(r => r.RowNumber == 2
                ? new SisImportRowResult { RowNumber = 2, Action = "error", Errors = [new SisImportError { Field = "date", Message = "You cannot enter documents for an earlier day." }] }
                : new SisImportRowResult { RowNumber = r.RowNumber, Action = "add" }).ToList(),
            Failed = 1,
        };

        var result = await service.TestAsync();

        Assert.True(result.Ok);                                                // a warning, not a failure
        Assert.Equal("ok", Assert.Single(result.Steps, s => s.Step == "sample").Outcome);
        var backDate = Assert.Single(result.Steps, s => s.Step == "backDate");
        Assert.Equal("warn", backDate.Outcome);
        Assert.StartsWith("SIS refuses an expense dated 2026-11-30 from this user: You cannot enter documents for an earlier day. A payroll run is usually approved", backDate.Message);
    }

    [Fact]
    public async Task The_day_it_is_sent_rule_sends_one_sample_and_a_failure_still_signs_out()
    {
        var (service, sis, _, _, _) = Make(dateRule: "SendDay");
        await service.TestAsync();
        Assert.Equal([(1, (string?)null)], Assert.Single(sis.Imports).Select(r => (r.RowNumber, r.Date)));

        var (failing, broken, _, _, _) = Make();
        broken.LookupsFail = new SisException("SIS is not working right now (error 503). Try again later.", "Server", 503);
        var result = await failing.TestAsync();
        Assert.False(result.Ok);
        Assert.Equal("signOut", broken.Calls[^1]);

        var (branches, listed, _, _, _) = Make();
        listed.LookupsFail = new SisException("SIS is not working right now (error 503). Try again later.", "Server", 503);
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => branches.GetSisBranchesAsync());
        Assert.Equal(502, refused.StatusCode);
        Assert.Equal(["signIn", "lookups", "signOut"], listed.Calls);
    }

    [Fact]
    public async Task The_earlier_day_is_called_fine_only_when_SIS_found_nothing_wrong_with_it()
    {
        // Row 2 refused for something that is not the day itself but about that day (no USD rate on or before it, in a SIS
        // whose base currency is not USD): before, the step said "SIS takes an expense dated 2026-11-30".
        var (service, sis, _, _, _) = Make();
        sis.Answer = rows => new SisImportResult
        {
            DryRun = true,
            Rows = rows.Select(r => r.RowNumber == 2
                ? new SisImportRowResult { RowNumber = 2, Action = "error", Errors = [new SisImportError { Field = "currency", Message = "There is no exchange rate for USD on or before 2026-11-30. Add it in Exchange rates first." }] }
                : new SisImportRowResult { RowNumber = r.RowNumber, Action = "add" }).ToList(),
            Failed = 1,
        };

        var result = await service.TestAsync();

        var backDate = Assert.Single(result.Steps, s => s.Step == "backDate");
        Assert.Equal("warn", backDate.Outcome);
        Assert.StartsWith("SIS refuses an expense dated 2026-11-30: There is no exchange rate for USD on or before 2026-11-30.", backDate.Message);
        Assert.DoesNotContain(result.Steps, s => s.Message.Contains("SIS takes an expense dated", StringComparison.Ordinal));
        Assert.Equal("ok", Assert.Single(result.Steps, s => s.Step == "sample").Outcome);

        // an answer without the second row is no proof either
        var (quiet, empty, _, _, _) = Make();
        empty.Answer = rows => new SisImportResult { DryRun = true, Rows = [new SisImportRowResult { RowNumber = 1, Action = "add" }] };
        var said = await quiet.TestAsync();
        Assert.DoesNotContain(said.Steps, s => s.Step == "backDate" && s.Outcome == "ok");
    }

    [Fact]
    public async Task A_password_SIS_refuses_is_marked_and_nothing_signs_in_with_it_again_until_it_is_saved_again()
    {
        var (service, sis, repo, link, _) = Make();
        sis.SignInFails = new SisException("SIS refused the sign-in: Invalid email or password. " + SisClient.PasswordRefusedAdvice, "PasswordRefused", 401);

        var first = await service.TestAsync();

        Assert.False(first.Ok);
        Assert.Contains("5 wrong passwords in a row lock the SIS account", Assert.Single(first.Steps, s => s.Step == "signIn").Message);
        repo.Verify(r => r.MarkSignInRefusedAsync(link.CredentialsCipher!, Saved), Times.Once());   // the link as it was read

        // Test connection, Load SIS branches: no sign-in at all now, and the page says why
        sis.Calls.Clear();
        var second = await service.TestAsync();
        var refusedBranches = await Assert.ThrowsAsync<WorkflowException>(() => service.GetSisBranchesAsync());
        Assert.Empty(sis.Calls);
        Assert.StartsWith("SIS refused the saved SIS user's password on 2026-12-02 09:00 UTC.", Assert.Single(second.Steps).Message);
        Assert.Equal(409, refusedBranches.StatusCode);
        Assert.StartsWith("SIS refused the saved SIS user's password", (await service.GetAsync()).Problem);

        // any other refusal of the sign-in marks nothing (SIS's limit of requests from one address, no access to the company)
        var (other, otherSis, otherRepo, _, _) = Make();
        otherSis.SignInFails = new SisException("SIS refused for now: Too many requests. Wait a minute.", "Locked", 429);
        await other.TestAsync();
        otherRepo.Verify(r => r.MarkSignInRefusedAsync(It.IsAny<byte[]>(), It.IsAny<DateTime?>()), Times.Never());
    }

    [Fact]
    public async Task The_settings_page_is_told_which_problem_stops_the_link()
    {
        // the page words some of them itself ("enter them below"): the server's sentence names the SIS link page
        var (service, _, _, link, _) = Make();
        Assert.Equal(((string?)null, (string?)null), ((await service.GetAsync()).Problem, (await service.GetAsync()).ProblemCode));

        link.CompanyRef = " ";
        Assert.Equal(SisProblemCodes.NoCompany, (await service.GetAsync()).ProblemCode);
        link.CredentialsCipher = null;
        var none = await service.GetAsync();
        Assert.Equal((SisProblemCodes.NoUser, "The SIS user's e-mail and password are not saved. Enter them on the SIS link page."), (none.ProblemCode, none.Problem));
        link.BaseUrl = "ftp://sis";
        Assert.Equal(SisProblemCodes.Address, (await service.GetAsync()).ProblemCode);
        link.BaseUrl = "https://sis.mokanco.com.lb";
        Assert.Equal(SisProblemCodes.LiveFromTest, (await service.GetAsync()).ProblemCode);
    }

    [Fact]
    public async Task A_sis_user_locked_for_wrong_passwords_is_marked_like_a_refused_password()
    {
        // SIS answers the 5th wrong password in a row with 429, not 401: the saved password may be wrong, so it is not
        // tried again either (each try would be one more refused sign-in in SIS's log, and the page would never say why)
        var (service, sis, repo, link, _) = Make();
        sis.SignInFails = new SisException("SIS has locked the SIS user for now: Too many failed sign-in attempts. Try again in 15 minute(s). The saved password may be wrong. "
                                           + SisClient.PasswordRefusedAdvice, "LockedOut", 429);

        var first = await service.TestAsync();

        Assert.False(first.Ok);
        repo.Verify(r => r.MarkSignInRefusedAsync(link.CredentialsCipher!, Saved), Times.Once());
        sis.Calls.Clear();
        await service.TestAsync();
        Assert.Empty(sis.Calls);
    }

    [Fact]
    public async Task The_testing_site_s_database_key_goes_to_every_client_and_a_key_SIS_could_not_know_is_refused()
    {
        var (service, _, repo, link, factory) = Make(sameServer: true);
        link.DatabaseKey = "gamma";

        var result = await service.TestAsync();
        await service.GetSisBranchesAsync();
        var view = await service.GetAsync();

        Assert.All(factory.Made, m => Assert.Equal("gamma", m.Key));
        Assert.Equal(2, factory.Made.Count);
        Assert.Equal("Signed in to SIS (https://test.82-146-175-34.sslip.io on this computer, database gamma), company Moka & Co (MOKA).",
            Assert.Single(result.Steps, s => s.Step == "signIn").Message);
        Assert.Equal(("gamma", true), (view.DatabaseKey, view.SameServer));

        SisLinkSaveRequest? sent = null;
        repo.Setup(r => r.SaveLinkAsync(It.IsAny<SisLinkSaveRequest>(), It.IsAny<int?>())).Callback<SisLinkSaveRequest, int?>((r, _) => sent = r).Returns(Task.CompletedTask);
        await service.SaveAsync(new SisLinkSaveRequest { CategoryName = "Salaries", DatabaseKey = "  Gamma-2 " }, 1);
        Assert.Equal("gamma-2", sent!.DatabaseKey);
        await service.SaveAsync(new SisLinkSaveRequest { CategoryName = "Salaries", DatabaseKey = "   " }, 1);
        Assert.Null(sent.DatabaseKey);
        foreach (var bad in new[] { "-gamma", "gamma db", "gamma_1", "abcdefghijklmnopqrstu" })
        {
            var refused = await Assert.ThrowsAsync<WorkflowException>(() => service.SaveAsync(new SisLinkSaveRequest { CategoryName = "Salaries", DatabaseKey = bad }, 1));
            Assert.Equal(400, refused.StatusCode);
        }
    }
}
