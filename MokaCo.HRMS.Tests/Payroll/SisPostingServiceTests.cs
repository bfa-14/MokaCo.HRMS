using System.Text.Json;
using Microsoft.Extensions.Logging.Abstractions;
using Moq;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// POSTING AN APPROVED RUN TO SIS (script 127), with the repository mocked and SIS faked: the run is posted once - its
/// references found in SIS mark it Posted with nothing sent again; a dry run comes before the real import and a refusal
/// stops it; a lost answer says Retry looks in SIS first; the link off at approval is a Skipped attempt and a refusal for
/// "Post to SIS"; a branch with no SIS branch sends nothing; every attempt that starts is finished. The SIS user's
/// password is encrypted with the gateways' protector and never appears in a message.
/// </summary>
public class SisPostingServiceTests
{
    private const string Password = "not-a-real-password";
    private static readonly GatewayKeyProtector Protector = new("a-made-up-server-signing-key-for-tests-only-0123456789");

    /// <summary>A SIS that answers from what the test set, and records what it was asked.</summary>
    private sealed class FakeSis : ISisClient
    {
        public List<string> Calls { get; } = [];
        public List<(bool DryRun, IReadOnlyList<SisImportRow> Rows)> Imports { get; } = [];
        public List<SisExpenseRow> Existing { get; } = [];
        public SisException? SignInFails { get; set; }
        public Func<bool, SisImportResult>? Answer { get; set; }
        public SisException? RealImportFails { get; set; }
        public SisWorkingDay? Day { get; set; } = new() { Date = "2026-12-02", CanBackDate = true };
        public SisLookups Lookups { get; set; } = new()
        {
            Branches = [new SisBranch { Id = 3, Code = "HAM", Name = "Hamra" }, new SisBranch { Id = 4, Code = "VER", Name = "Verdun" }],
            Categories = [new SisCategory { Id = 1, Name = "Salaries", IsActive = true }],
            Currencies = [new SisCurrency { Id = 1, Code = "USD", IsActive = true, IsBase = true }],
        };

        public SisSession? Session { get; private set; }

        public Task SignInAsync(string companyRef, string email, string password, CancellationToken cancellationToken = default)
        {
            Calls.Add($"signIn {companyRef} {email}");
            if (SignInFails is not null) throw SignInFails;
            Session = new SisSession { Company = new SisCompany { Id = 2, Name = "Moka & Co" } };
            return Task.CompletedTask;
        }

        public Task<SisLookups> GetLookupsAsync(CancellationToken cancellationToken = default) { Calls.Add("lookups"); return Task.FromResult(Lookups); }
        public Task<SisWorkingDay?> GetWorkingDayAsync(CancellationToken cancellationToken = default) { Calls.Add("day"); return Task.FromResult(Day); }

        public Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, CancellationToken cancellationToken = default)
        {
            Calls.Add(dryRun ? "dry" : "import");
            Imports.Add((dryRun, rows));
            if (!dryRun && RealImportFails is not null) throw RealImportFails;
            return Task.FromResult(Answer?.Invoke(dryRun) ?? new SisImportResult
            {
                DryRun = dryRun,
                Saved = !dryRun,
                Rows = rows.Select((r, i) => new SisImportRowResult { RowNumber = r.RowNumber, Action = "add", Id = dryRun ? null : 40 + i, Code = dryRun ? null : $"EXP-2026-{12 + i:00000}" }).ToList(),
            });
        }

        public Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default)
        {
            Calls.Add($"find {referencePrefix}");
            return Task.FromResult<IReadOnlyList<SisExpenseRow>>(Existing);
        }
    }

    private sealed class Factory(FakeSis sis) : ISisClientFactory
    {
        public List<string> Urls { get; } = [];
        public ISisClient Create(string baseUrl) { Urls.Add(baseUrl); return sis; }
    }

    private sealed record Finished(int Id, string Status, string? Message, DateTime? Date, decimal? Total, string? Numbers, string? RowsJson);

    private sealed class World
    {
        public Mock<ISisLinkRepository> Repo { get; } = new();
        public FakeSis Sis { get; } = new();
        public Factory Clients { get; }
        public SisPostingQueue Queue { get; } = new();
        public List<Finished> Finishes { get; } = [];
        public List<string> Starts { get; } = [];
        public SisLinkRow Link { get; }
        public SisRunHeader Run { get; } = new()
        {
            PayrollRunId = 12, PeriodYearMonth = "2026-11", PeriodStart = new DateTime(2026, 11, 1), PeriodEnd = new DateTime(2026, 11, 30),
            RunType = "Primary", Status = "Approved", ApprovedOn = new DateTime(2026, 12, 2), PayslipCount = 3,
        };
        public List<SisBranchCost> Costs { get; } =
        [
            new() { BranchId = 1, BranchName = "Hamra", EmployeeCount = 2, TotalUsd = 4444.84m },
            new() { BranchId = 2, BranchName = "Verdun", EmployeeCount = 1, TotalUsd = 1837.50m },
        ];
        public List<SisPostingAttempt> Attempts { get; } = [];
        public string? StartRefusal { get; set; }

        public World(bool enabled = true, bool production = false)
        {
            Clients = new Factory(Sis);
            Link = new SisLinkRow
            {
                Enabled = enabled, CompanyRef = "MOKA", CategoryName = "Salaries", PaymentType = "Bank", DateRule = "PeriodEnd",
                CredentialsCipher = SisCredentials.Protect(Protector, "hrms@example.com", Password),
            };
            Production = production;
            Repo.Setup(r => r.GetLinkAsync()).ReturnsAsync(() => new SisLinkStore(Link,
            [
                new SisBranchMapRow { BranchId = 1, BranchName = "Hamra", BranchIsActive = true, SisBranchId = 3, SisBranchName = "Hamra" },
                new SisBranchMapRow { BranchId = 2, BranchName = "Verdun", BranchIsActive = true, SisBranchId = 4, SisBranchName = "Verdun" },
            ]));
            Repo.Setup(r => r.GetCostsAsync(12)).ReturnsAsync(() => new SisRunCosts(Run, Costs));
            Repo.Setup(r => r.GetForRunAsync(12)).ReturnsAsync(() => Attempts);
            Repo.Setup(r => r.StartAsync(12, It.IsAny<string>(), It.IsAny<int?>(), It.IsAny<string?>(), It.IsAny<string?>()))
                .Returns((int run, string trigger, int? user, string? url, string? company) =>
                {
                    if (StartRefusal is not null) throw SqlRefusal(StartRefusal);
                    Starts.Add($"{trigger} {url} {company}");
                    return Task.FromResult(new SisPostingStarted { SisPostingId = 100 + Starts.Count, PayrollRunId = run, Attempt = Starts.Count });
                });
            Repo.Setup(r => r.FinishAsync(It.IsAny<int>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<DateTime?>(), It.IsAny<decimal?>(), It.IsAny<string?>(), It.IsAny<string?>()))
                .Returns((int id, string status, string? message, DateTime? date, decimal? total, string? numbers, string? rows) =>
                {
                    Finishes.Add(new Finished(id, status, message, date, total, numbers, rows));
                    return Task.CompletedTask;
                });
        }

        public bool Production { get; }

        public SisPostingService Service() => new(Repo.Object, new SisLinkReader(Repo.Object, Protector, new SisServerFacts(Production)), Clients, Queue,
            NullLogger<SisPostingService>.Instance);
    }

    /// <summary>A procedure's RAISERROR, as SqlClient would carry it (the service maps it with WorkflowSqlErrors).</summary>
    private static Exception SqlRefusal(string message) => new WorkflowException(400, message);

    [Fact]
    public async Task An_approved_run_is_checked_then_posted_in_one_import_and_the_attempt_closed_Posted_with_the_numbers()
    {
        var world = new World();

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Posted", outcome.Status);
        Assert.Equal("EXP-2026-00012, EXP-2026-00013", outcome.ExpenseNumbers);
        Assert.Equal("Posted to SIS: EXP-2026-00012, EXP-2026-00013 (6,282.34 USD, dated 2026-11-30).", outcome.Message);
        Assert.Equal(["signIn MOKA hrms@example.com", "find HRMS-RUN-12-", "lookups", "day", "dry", "import"], world.Sis.Calls);
        Assert.Equal(["https://test.sis.mokanco.com.lb"], world.Clients.Urls);              // a test system's default: the test SIS
        Assert.Equal(["Approve https://test.sis.mokanco.com.lb MOKA"], world.Starts);
        Assert.All(world.Sis.Imports, i => Assert.Equal(2, i.Rows.Count));                // all the rows in one import, twice
        Assert.Equal(world.Sis.Imports[0].Rows.Select(r => r.Reference), world.Sis.Imports[1].Rows.Select(r => r.Reference));

        var done = Assert.Single(world.Finishes);
        Assert.Equal(("Posted", 6282.34m, new DateTime(2026, 11, 30)), (done.Status, done.Total, done.Date));
        using var rows = JsonDocument.Parse(done.RowsJson!);
        Assert.Equal("EXP-2026-00012", rows.RootElement[0].GetProperty("expenseNumber").GetString());
        Assert.Equal(40, rows.RootElement[0].GetProperty("sisExpenseId").GetInt32());
        Assert.Equal("HRMS-RUN-12-3", rows.RootElement[0].GetProperty("reference").GetString());
        Assert.DoesNotContain(Password, done.RowsJson);
    }

    [Fact]
    public async Task A_run_already_in_SIS_is_marked_Posted_and_nothing_is_sent_again()
    {
        var world = new World();
        world.Sis.Existing.Add(new SisExpenseRow { Id = 41, Number = "EXP-2026-00012", Status = "Posted", BranchId = 3, BranchName = "Hamra", Amount = 4444.84m, Reference = "HRMS-RUN-12-3" });
        world.Sis.Existing.Add(new SisExpenseRow { Id = 42, Number = "EXP-2026-00013", Status = "Posted", BranchId = 4, BranchName = "Verdun", Amount = 1837.50m, Reference = "HRMS-RUN-12-4" });

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Posted", outcome.Status);
        Assert.StartsWith("Already in SIS: EXP-2026-00012, EXP-2026-00013", outcome.Message);
        Assert.DoesNotContain("dry", world.Sis.Calls);
        Assert.DoesNotContain("import", world.Sis.Calls);
        var done = Assert.Single(world.Finishes);
        Assert.Equal(("Posted", 6282.34m, "EXP-2026-00012, EXP-2026-00013"), (done.Status, done.Total, done.Numbers));
        using var rows = JsonDocument.Parse(done.RowsJson!);
        // the rows found name the HRMS branches the map sends to each SIS branch
        Assert.Equal(("Hamra", 2, "EXP-2026-00012"), (rows.RootElement[0].GetProperty("hrmsBranches").GetString(),
            rows.RootElement[0].GetProperty("employeeCount").GetInt32(), rows.RootElement[0].GetProperty("expenseNumber").GetString()));
        Assert.Equal("Verdun", rows.RootElement[1].GetProperty("hrmsBranches").GetString());
    }

    [Fact]
    public async Task The_database_refusing_a_second_posting_stops_a_click_and_quietly_ends_the_approval_one()
    {
        var world = new World { StartRefusal = "This run is already posted to SIS (EXP-2026-00012). A run is posted once." };

        var click = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal("This run is already posted to SIS (EXP-2026-00012). A run is posted once.", click.Message);

        var afterApproval = await world.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Skipped", afterApproval.Status);
        Assert.Empty(world.Sis.Calls);
        Assert.Empty(world.Finishes);
    }

    [Fact]
    public async Task A_refused_dry_run_sends_nothing_real_and_says_why_by_branch()
    {
        var world = new World();
        world.Sis.Answer = dry => new SisImportResult
        {
            DryRun = dry,
            Rows = [new SisImportRowResult { RowNumber = 1, Action = "error", Errors = [new SisImportError { Field = "date", Message = "Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it." }] }],
            Failed = 1,
        };

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Failed", outcome.Status);
        Assert.StartsWith("SIS refused the expenses: Hamra: Monday 30 Nov 2026 is closed for Hamra.", outcome.Message);
        Assert.Contains("back-dating", outcome.Message);
        Assert.DoesNotContain("import", world.Sis.Calls);
        Assert.Equal("Failed", Assert.Single(world.Finishes).Status);
    }

    [Fact]
    public async Task A_lost_answer_on_the_real_import_is_Failed_and_says_Retry_looks_in_SIS_first()
    {
        var world = new World { };
        world.Sis.RealImportFails = new SisException("SIS (test.sis.mokanco.com.lb) did not answer in time. Try again later.", "Timeout");

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Failed", outcome.Status);
        Assert.EndsWith("SIS may have saved the expenses anyway: Retry looks in SIS first, so nothing is posted twice.", outcome.Message);

        // the retry finds them and posts nothing new
        world.Sis.Existing.Add(new SisExpenseRow { Id = 41, Number = "EXP-2026-00012", Status = "Posted", Amount = 4444.84m, Reference = "HRMS-RUN-12-3" });
        world.Sis.Calls.Clear();
        var retry = await world.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal("Posted", retry.Status);
        Assert.DoesNotContain("import", world.Sis.Calls);
    }

    [Fact]
    public async Task The_link_off_is_a_Skipped_attempt_after_approval_and_a_refusal_for_Post_to_SIS()
    {
        var world = new World(enabled: false);

        var approve = await world.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Skipped", approve.Status);
        Assert.StartsWith("Not sent: the SIS link was off when the run was approved.", approve.Message);
        Assert.Equal("Skipped", Assert.Single(world.Finishes).Status);
        Assert.Empty(world.Sis.Calls);

        var click = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal(409, click.StatusCode);
        Assert.Equal("The SIS link is off. Turn it on in Settings > SIS link first.", click.Message);
    }

    [Fact]
    public async Task A_run_that_is_not_approved_is_refused_before_anything_starts()
    {
        var world = new World();
        world.Run.Status = "Review";

        var ex = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal("Only an approved payroll run is posted to SIS. This run is Review.", ex.Message);
        Assert.Empty(world.Starts);
    }

    [Fact]
    public async Task A_branch_without_a_SIS_branch_or_a_wrong_password_sends_nothing_and_every_started_attempt_is_finished()
    {
        var world = new World();
        world.Costs.Add(new SisBranchCost { BranchId = 5, BranchName = "Jbeil", EmployeeCount = 1, TotalUsd = 10m });
        var unmapped = await world.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", unmapped.Status);
        Assert.Contains("Jbeil has no SIS branch.", unmapped.Message);
        Assert.DoesNotContain("dry", world.Sis.Calls);

        var refused = new World();
        refused.Sis.SignInFails = new SisException("SIS refused the sign-in: Invalid email or password. Check the SIS user's e-mail and password on the SIS link page.", "SignIn", 401);
        var outcome = await refused.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", outcome.Status);
        Assert.StartsWith("SIS refused the sign-in", outcome.Message);
        Assert.Single(refused.Finishes);
        Assert.DoesNotContain(Password, outcome.Message);
    }

    [Fact]
    public async Task A_SIS_user_saved_on_another_server_or_a_test_system_aimed_at_the_live_SIS_never_signs_in()
    {
        var foreign = new World();
        foreign.Link.CredentialsCipher = new GatewayKeyProtector("another-servers-signing-key-0123456789-abcdef").Protect("sis", "link",
            new Dictionary<string, string> { ["email"] = "x@y.z", ["password"] = "p" });
        var outcome = await foreign.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", outcome.Status);
        Assert.Contains("cannot be opened on this server", outcome.Message);
        Assert.Empty(foreign.Sis.Calls);

        var live = new World(production: false);
        live.Link.BaseUrl = "https://sis.mokanco.com.lb";
        var guarded = await live.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", guarded.Status);
        Assert.StartsWith("This is a test system: it never sends anything to the live SIS", guarded.Message);
        Assert.Empty(live.Sis.Calls);

        var production = new World(production: true);
        Assert.Equal("Posted", (await production.Service().PostAsync(12, 7, SisTriggers.Approve)).Status);
        Assert.Equal(["https://sis.mokanco.com.lb"], production.Clients.Urls);
    }

    [Fact]
    public async Task The_run_page_reads_the_state_the_rows_and_what_may_be_done()
    {
        var world = new World();
        var view = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.NotSent, true, true), (view!.State, view.CanPost, view.LinkEnabled));
        Assert.Equal(6282.34m, view.Preview!.TotalUsd);
        Assert.Equal("2026-11-30", view.Preview.ExpenseDate);
        Assert.Equal(["Hamra", "Verdun"], view.Preview.Rows.Select(r => r.SisBranchName));

        world.Queue.Enqueue(12, 7);
        Assert.Equal((SisPostingStates.Sending, false), ((await world.Service().GetRunAsync(12))!.State, (await world.Service().GetRunAsync(12))!.CanPost));
        world.Queue.Done(12);

        world.Attempts.Add(new SisPostingAttempt { Attempt = 1, Status = "Failed", Message = "SIS refused the sign-in: wrong.", StartedAtUtc = DateTime.UtcNow });
        var failed = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Failed, "SIS refused the sign-in: wrong.", true), (failed!.State, failed.Message, failed.CanPost));

        world.Attempts.Insert(0, new SisPostingAttempt { Attempt = 2, Status = "Posted", ExpenseNumbers = "EXP-2026-00012", Message = "Posted to SIS: EXP-2026-00012.", StartedAtUtc = DateTime.UtcNow });
        var posted = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Posted, "EXP-2026-00012", false), (posted!.State, posted.ExpenseNumbers, posted.CanPost));

        var off = new World(enabled: false);
        Assert.Equal((SisPostingStates.LinkOff, false), ((await off.Service().GetRunAsync(12))!.State, (await off.Service().GetRunAsync(12))!.CanPost));
        off.Run.Status = "Review";
        var review = await off.Service().GetRunAsync(12);
        Assert.Equal(SisPostingStates.NotApproved, review!.State);
        Assert.NotNull(review.Preview);
    }

    [Fact]
    public void The_SIS_user_is_encrypted_bound_to_its_slot_and_unreadable_elsewhere()
    {
        var blob = SisCredentials.Protect(Protector, "hrms@example.com", Password);
        Assert.DoesNotContain(Password, System.Text.Encoding.UTF8.GetString(blob));
        Assert.Equal(("hrms@example.com", Password), SisCredentials.Open(Protector, blob));
        Assert.Null(SisCredentials.Open(new GatewayKeyProtector("another-servers-signing-key-0123456789-abcdef"), blob));
        Assert.Null(Protector.Unprotect("whish", "live", blob));                  // not a gateway's keys
        Assert.Null(SisCredentials.Open(Protector, null));
    }

    [Fact]
    public void The_queue_holds_a_run_once_until_it_is_done()
    {
        var queue = new SisPostingQueue();
        Assert.True(queue.Enqueue(12, 7));
        Assert.False(queue.Enqueue(12, 7));
        Assert.True(queue.IsQueued(12));
        queue.Done(12);
        Assert.False(queue.IsQueued(12));
        Assert.True(queue.Enqueue(12, 7));
    }
}
