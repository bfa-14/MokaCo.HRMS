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
/// says plainly when SIS refuses that day from this user (back-dating) - SIS checks closed days only when it saves.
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

        public SisSession? Session { get; private set; }

        public Task SignInAsync(string companyRef, string email, string password, CancellationToken cancellationToken = default)
        {
            Calls.Add("signIn");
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

        public Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, CancellationToken cancellationToken = default)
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

        public Task SignOutAsync(CancellationToken cancellationToken = default) { Calls.Add("signOut"); return Task.CompletedTask; }
    }

    private sealed class Factory(FakeSis sis) : ISisClientFactory
    {
        public ISisClient Create(string baseUrl) => sis;
    }

    private static (SisLinkService Service, FakeSis Sis) Make(string dateRule = "PeriodEnd")
    {
        var repo = new Mock<ISisLinkRepository>();
        var link = new SisLinkRow
        {
            Enabled = true, CompanyRef = "MOKA", CategoryName = "Salaries", PaymentType = "Bank", DateRule = dateRule,
            CredentialsCipher = SisCredentials.Protect(Protector, "hrms@example.com", "not-a-real-password"),
        };
        repo.Setup(r => r.GetLinkAsync()).ReturnsAsync(new SisLinkStore(link,
            [new SisBranchMapRow { BranchId = 1, BranchName = "Hamra", BranchIsActive = true, SisBranchId = 3, SisBranchName = "Hamra" }]));
        var sis = new FakeSis();
        var reader = new SisLinkReader(repo.Object, Protector, new SisServerFacts(false));
        return (new SisLinkService(repo.Object, reader, Protector, new Factory(sis)), sis);
    }

    [Fact]
    public async Task Test_connection_signs_out_at_the_end_and_checks_an_earlier_day_with_the_period_end_rule()
    {
        var (service, sis) = Make();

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
        var (service, sis) = Make();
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
        var (service, sis) = Make(dateRule: "SendDay");
        await service.TestAsync();
        Assert.Equal([(1, (string?)null)], Assert.Single(sis.Imports).Select(r => (r.RowNumber, r.Date)));

        var (failing, broken) = Make();
        broken.LookupsFail = new SisException("SIS is not working right now (error 503). Try again later.", "Server", 503);
        var result = await failing.TestAsync();
        Assert.False(result.Ok);
        Assert.Equal("signOut", broken.Calls[^1]);

        var (branches, listed) = Make();
        listed.LookupsFail = new SisException("SIS is not working right now (error 503). Try again later.", "Server", 503);
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => branches.GetSisBranchesAsync());
        Assert.Equal(502, refused.StatusCode);
        Assert.Equal(["signIn", "lookups", "signOut"], listed.Calls);
    }
}
