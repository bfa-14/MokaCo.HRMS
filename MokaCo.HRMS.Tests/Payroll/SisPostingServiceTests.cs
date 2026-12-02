using System.Reflection;
using System.Text.Json;
using Microsoft.Data.SqlClient;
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
/// "Post to SIS"; a branch with no SIS branch sends nothing; every attempt that starts is finished, also when it is
/// stopped from outside; what SIS holds under the run's reference counts only when it adds up to the run; a lost answer
/// waits before the next attempt; a race on the claim is a 409 in words; every sign-in is signed out; a password SIS
/// refuses is marked and never tried again until it is saved again; a day closed in SIS (seen only by the real import)
/// says whom to ask in SIS, and nothing retries by itself; the link off or a run not approved never reaches SIS at all.
/// The SIS user's password is encrypted with the gateways' protector and never appears in a message.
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
        /// <summary>Runs just before the real import answers (a test stops the posting there).</summary>
        public Action? BeforeRealImport { get; set; }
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

        public Task<SisImportResult> ImportAsync(IReadOnlyList<SisImportRow> rows, bool dryRun, SisSendContext? context = null, CancellationToken cancellationToken = default)
        {
            Calls.Add(dryRun ? "dry" : "import");
            Imports.Add((dryRun, rows));
            Contexts.Add(context);
            if (!dryRun) BeforeRealImport?.Invoke();
            if (!dryRun && RealImportFails is not null) throw RealImportFails;
            return Task.FromResult(Answer?.Invoke(dryRun) ?? new SisImportResult
            {
                DryRun = dryRun,
                Saved = !dryRun,
                Rows = rows.Select((r, i) => new SisImportRowResult { RowNumber = r.RowNumber, Action = "add", Id = dryRun ? null : 40 + i, Code = dryRun ? null : $"EXP-2026-{12 + i:00000}" }).ToList(),
            });
        }

        /// <summary>Like SIS's search and the real client: the posted expenses whose reference starts with the prefix.</summary>
        public Task<IReadOnlyList<SisExpenseRow>> FindPostedAsync(string referencePrefix, CancellationToken cancellationToken = default)
        {
            Calls.Add($"find {referencePrefix}");
            return Task.FromResult<IReadOnlyList<SisExpenseRow>>(
                Existing.Where(e => (e.Reference ?? string.Empty).StartsWith(referencePrefix, StringComparison.OrdinalIgnoreCase)).ToList());
        }

        public List<SisSendContext?> Contexts { get; } = [];
        public int? LastSendId => null;
        public Task<IReadOnlyList<SisBranchFull>> GetBranchesAsync(bool includeInactive, CancellationToken cancellationToken = default)
            => Task.FromResult<IReadOnlyList<SisBranchFull>>([]);
        public Task<string> PostLoggedAsync(string path, object body, bool dryRun, SisSendContext? context, Func<int, string, SisSendVerdict> classify,
            string what, CancellationToken cancellationToken = default) => throw new NotSupportedException("not used by these tests");

        public Task SignOutAsync(CancellationToken cancellationToken = default)
        {
            Calls.Add("signOut");
            return Task.CompletedTask;
        }
    }

    private sealed class Factory(FakeSis sis) : ISisClientFactory
    {
        public List<string> Urls { get; } = [];
        public List<string?> Keys { get; } = [];
        public ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null) { Urls.Add(baseUrl); Keys.Add(databaseKey); return sis; }
    }

    private sealed record Finished(int Id, string Status, string? Message, DateTime? Date, decimal? Total, string? Numbers, string? RowsJson, int? RetryAfter);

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
        public Exception? StartFails { get; set; }

        public World(bool enabled = true, bool production = false)
        {
            Clients = new Factory(Sis);
            Link = new SisLinkRow
            {
                Enabled = enabled, CompanyRef = "MOKA", CategoryName = "Salaries", PaymentType = "Bank", DateRule = "PeriodEnd",
                CredentialsCipher = SisCredentials.Protect(Protector, "hrms@example.com", Password),
                ModifiedAtUtc = new DateTime(2026, 11, 20, 8, 15, 30, DateTimeKind.Utc),
            };
            Production = production;
            Repo.Setup(r => r.MarkSignInRefusedAsync(It.IsAny<byte[]>(), It.IsAny<DateTime?>()))
                .Callback(() => Link.SignInRefusedAtUtc = new DateTime(2026, 12, 2, 9, 0, 0, DateTimeKind.Utc))
                .ReturnsAsync(true);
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
                    if (StartFails is not null) throw StartFails;
                    if (StartRefusal is not null) throw SqlRefusal(StartRefusal);
                    Starts.Add($"{trigger} {url} {company}");
                    return Task.FromResult(new SisPostingStarted { SisPostingId = 100 + Starts.Count, PayrollRunId = run, Attempt = Starts.Count });
                });
            Repo.Setup(r => r.FinishAsync(It.IsAny<int>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<DateTime?>(), It.IsAny<decimal?>(), It.IsAny<string?>(), It.IsAny<string?>(), It.IsAny<int?>()))
                .Returns((int id, string status, string? message, DateTime? date, decimal? total, string? numbers, string? rows, int? retryAfter) =>
                {
                    Finishes.Add(new Finished(id, status, message, date, total, numbers, rows, retryAfter));
                    return Task.CompletedTask;
                });
        }

        public bool Production { get; }

        public SisPostingService Service() => new(Repo.Object, new SisLinkReader(Repo.Object, Protector, new SisServerFacts(Production)), Clients, Queue,
            NullLogger<SisPostingService>.Instance);
    }

    /// <summary>A procedure's RAISERROR, as SqlClient would carry it (the service maps it with WorkflowSqlErrors).</summary>
    private static Exception SqlRefusal(string message) => SqlError(50000, message);

    /// <summary>A SqlException as the server sends it (the type has no public constructor).</summary>
    private static SqlException SqlError(int number, string message)
    {
        const BindingFlags Hidden = BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance;
        var errorCtor = typeof(SqlError).GetConstructor(Hidden, null,
            [typeof(int), typeof(byte), typeof(byte), typeof(string), typeof(string), typeof(string), typeof(int), typeof(Exception)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlError(int, byte, byte, string, string, string, int, Exception).");
        var error = (SqlError)errorCtor.Invoke([number, (byte)1, (byte)16, "test", message, "", 0, null]);
        var errors = (SqlErrorCollection)Activator.CreateInstance(typeof(SqlErrorCollection), nonPublic: true)!;
        typeof(SqlErrorCollection).GetMethod("Add", Hidden)!.Invoke(errors, [error]);
        var create = typeof(SqlException).GetMethod("CreateException", BindingFlags.NonPublic | BindingFlags.Static, null,
            [typeof(SqlErrorCollection), typeof(string)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlException.CreateException(SqlErrorCollection, string).");
        return (SqlException)create.Invoke(null, [errors, "16.00.4000"])!;
    }

    /// <summary>The run's two expenses, as SIS holds them once posted (references of run 12, November 2026).</summary>
    private static void PostedInSis(World world)
    {
        world.Sis.Existing.Add(new SisExpenseRow { Id = 41, Number = "EXP-2026-00012", Status = "Posted", BranchId = 3, BranchName = "Hamra", Amount = 4444.84m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-3" });
        world.Sis.Existing.Add(new SisExpenseRow { Id = 42, Number = "EXP-2026-00013", Status = "Posted", BranchId = 4, BranchName = "Verdun", Amount = 1837.50m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-4" });
    }

    [Fact]
    public async Task An_approved_run_is_checked_then_posted_in_one_import_and_the_attempt_closed_Posted_with_the_numbers()
    {
        var world = new World();

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Posted", outcome.Status);
        Assert.Equal("EXP-2026-00012, EXP-2026-00013", outcome.ExpenseNumbers);
        Assert.Equal("Posted to SIS: EXP-2026-00012, EXP-2026-00013 (6,282.34 USD, dated 2026-11-30).", outcome.Message);
        Assert.Equal(["signIn MOKA hrms@example.com", "find HRMS-RUN-12-202611-", "lookups", "day", "dry", "import", "signOut"], world.Sis.Calls);
        Assert.Equal(["https://test.82-146-175-34.sslip.io"], world.Clients.Urls);              // a test system's default: the test SIS
        Assert.Equal(["Approve https://test.82-146-175-34.sslip.io MOKA"], world.Starts);
        Assert.All(world.Sis.Imports, i => Assert.Equal(2, i.Rows.Count));                // all the rows in one import, twice
        Assert.Equal(world.Sis.Imports[0].Rows.Select(r => r.Reference), world.Sis.Imports[1].Rows.Select(r => r.Reference));

        var done = Assert.Single(world.Finishes);
        Assert.Equal(("Posted", 6282.34m, new DateTime(2026, 11, 30)), (done.Status, done.Total, done.Date));
        using var rows = JsonDocument.Parse(done.RowsJson!);
        Assert.Equal("EXP-2026-00012", rows.RootElement[0].GetProperty("expenseNumber").GetString());
        Assert.Equal(40, rows.RootElement[0].GetProperty("sisExpenseId").GetInt32());
        Assert.Equal("HRMS-RUN-12-202611-3", rows.RootElement[0].GetProperty("reference").GetString());
        Assert.DoesNotContain(Password, done.RowsJson);
        Assert.Null(done.RetryAfter);
    }

    [Fact]
    public async Task A_run_already_in_SIS_is_marked_Posted_and_nothing_is_sent_again()
    {
        var world = new World();
        PostedInSis(world);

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
        Assert.Equal("signOut", world.Sis.Calls[^1]);
    }

    [Fact]
    public async Task A_run_found_in_SIS_keeps_the_plan_s_order_and_the_date_the_expenses_carry()
    {
        // SIS lists the newest first: the numbers are still given in the plan's order, as a direct posting gives them
        var world = new World();
        world.Sis.Existing.Add(new SisExpenseRow { Id = 42, Number = "EXP-2026-00013", Status = "Posted", BranchId = 4, BranchName = "Verdun", Amount = 1837.50m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-4", ExpenseDate = "2026-11-30" });
        world.Sis.Existing.Add(new SisExpenseRow { Id = 41, Number = "EXP-2026-00012", Status = "Posted", BranchId = 3, BranchName = "Hamra", Amount = 4444.84m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-3", ExpenseDate = "2026-11-30T00:00:00" });

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal(("Posted", "EXP-2026-00012, EXP-2026-00013"), (outcome.Status, outcome.ExpenseNumbers));
        var done = Assert.Single(world.Finishes);
        Assert.Equal(("EXP-2026-00012, EXP-2026-00013", (DateTime?)new DateTime(2026, 11, 30)), (done.Numbers, done.Date));
        using var rows = JsonDocument.Parse(done.RowsJson!);
        Assert.Equal(["EXP-2026-00012", "EXP-2026-00013"], rows.RootElement.EnumerateArray().Select(r => r.GetProperty("expenseNumber").GetString()));
        Assert.Equal([1, 2], rows.RootElement.EnumerateArray().Select(r => r.GetProperty("rowNo").GetInt32()));
    }

    [Fact]
    public async Task Expenses_under_the_run_s_reference_that_do_not_add_up_to_the_run_are_never_taken_for_it()
    {
        // run ids come round again (a test reset, a renumbering, a test copy of the live data): SIS holds another run's
        // expense under a reference this run would use. The old guard marked the run Posted with that expense's number.
        var world = new World();
        world.Sis.Existing.Add(new SisExpenseRow { Id = 9, Number = "EXP-2026-00003", Status = "Posted", Amount = 100m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-3" });

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Failed", outcome.Status);
        Assert.Equal("SIS already has expenses with this run's reference (EXP-2026-00003: 100.00 USD) that do not match this run (6,282.34 USD). "
                     + "Nothing was sent. Check them in SIS: they may belong to an earlier run with the same number.", outcome.Message);
        Assert.DoesNotContain("dry", world.Sis.Calls);
        Assert.DoesNotContain("import", world.Sis.Calls);
        Assert.Equal("Failed", Assert.Single(world.Finishes).Status);

        // amounts in another currency never count as this run's either
        var other = new World();
        PostedInSis(other);
        other.Sis.Existing[1].CurrencyCode = "LBP";
        Assert.Equal("Failed", (await other.Service().PostAsync(12, 7, SisTriggers.Manual)).Status);

        // a run of the same number in ANOTHER month is not found at all: the month is part of the reference
        var older = new World();
        older.Sis.Existing.Add(new SisExpenseRow { Id = 5, Number = "EXP-2025-00001", Status = "Posted", Amount = 6282.34m, Reference = "HRMS-RUN-12-202510-3" });
        var posted = await older.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal("Posted", posted.Status);
        Assert.Contains("import", older.Sis.Calls);
    }

    [Fact]
    public async Task A_post_stopped_from_outside_is_finished_Failed_with_the_wait_of_a_lost_answer_never_left_Pending()
    {
        // The controller and the worker pass CancellationToken.None; a caller that cancels all the same must not leave the
        // attempt Pending (it read "being sent" for 15 minutes, and refused every retry).
        var world = new World();
        using var stop = new CancellationTokenSource();
        world.Sis.BeforeRealImport = () => { stop.Cancel(); stop.Token.ThrowIfCancellationRequested(); };

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual, stop.Token));

        var done = Assert.Single(world.Finishes);
        Assert.Equal("Failed", done.Status);
        Assert.StartsWith("The posting was stopped before SIS answered. SIS may have saved the expenses anyway", done.Message);
        Assert.Equal(180, done.RetryAfter);
        Assert.Equal("signOut", world.Sis.Calls[^1]);
    }

    [Fact]
    public async Task A_race_on_the_claim_is_a_409_in_words_and_quietly_ends_the_approval_one()
    {
        // the filtered unique index caught a second Pending attempt (two clicks at the same instant)
        var world = new World { StartFails = SqlError(2601, "Cannot insert duplicate key row in object 'payroll.SIS_POSTING' with unique index 'UX_SIS_POSTING_Pending'.") };
        var click = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal((409, "This run is being sent to SIS right now. Wait a moment and look again."), (click.StatusCode, click.Message));
        Assert.Equal("Skipped", (await world.Service().PostAsync(12, 7, SisTriggers.Approve)).Status);
        Assert.Empty(world.Finishes);

        // ... or a second Posted one: the sentence names the posted numbers
        world.Attempts.Add(new SisPostingAttempt { Attempt = 1, Status = "Posted", ExpenseNumbers = "EXP-2026-00012", StartedAtUtc = DateTime.UtcNow });
        world.StartFails = SqlError(2627, "Violation of UNIQUE KEY constraint.");
        var posted = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal((409, "This run is already posted to SIS (EXP-2026-00012). A run is posted once."), (posted.StatusCode, posted.Message));

        // a deadlock victim is told the same as a second click, not the workflow's "decided a moment ago"
        world.StartFails = SqlError(1205, "Transaction was deadlocked on lock resources with another process and has been chosen as the deadlock victim.");
        var deadlock = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal((409, "This run is being sent to SIS right now. Wait a moment and look again."), (deadlock.StatusCode, deadlock.Message));

        // the procedure's own refusals are 409 too: what exists refuses the post, not the request
        world.StartFails = null;
        foreach (var refusal in new[]
                 {
                     "This run is already posted to SIS (EXP-2026-00012). A run is posted once.",
                     "This run is being sent to SIS right now. Wait a moment and look again.",
                     "SIS may still be saving the last attempt. Retry in 3 min: it looks in SIS first, so nothing is posted twice.",
                 })
        {
            world.StartRefusal = refusal;
            var refused = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
            Assert.Equal((409, refusal), (refused.StatusCode, refused.Message));
        }

        // anything else from the database is not ours to word
        world.StartRefusal = null;
        world.StartFails = SqlError(547, "The INSERT statement conflicted with the FOREIGN KEY constraint.");
        await Assert.ThrowsAsync<SqlException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
    }

    [Fact]
    public async Task The_database_refusing_a_second_posting_stops_a_click_and_quietly_ends_the_approval_one()
    {
        var world = new World { StartRefusal = "This run is already posted to SIS (EXP-2026-00012). A run is posted once." };

        var click = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        Assert.Equal((409, "This run is already posted to SIS (EXP-2026-00012). A run is posted once."), (click.StatusCode, click.Message));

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
    public async Task A_lost_answer_on_the_real_import_is_Failed_waits_before_the_next_attempt_and_says_Retry_looks_in_SIS_first()
    {
        var world = new World { };
        world.Sis.RealImportFails = new SisException("SIS (test.82-146-175-34.sslip.io) did not answer in time. Try again later.", "Timeout");

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Failed", outcome.Status);
        Assert.EndsWith("SIS may have saved the expenses anyway: Retry looks in SIS first, so nothing is posted twice.", outcome.Message);
        // SIS may still be inside its import: no new attempt for three minutes (usp_SisPosting_Start refuses until then)
        Assert.Equal(180, Assert.Single(world.Finishes).RetryAfter);

        // a refusal in SIS's words, by contrast, may be retried at once
        var refused = new World();
        refused.Sis.RealImportFails = new SisException("SIS refused the expenses: Monday 30 Nov 2026 is closed for Hamra.", "Refused", 400);
        await refused.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Null(Assert.Single(refused.Finishes).RetryAfter);

        // the retry finds them and posts nothing new
        PostedInSis(world);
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
        Assert.Empty(world.Clients.Urls);                      // no SIS client is even made: nothing can reach SIS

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

        // the worker's path after an approval refuses the same way (only the Owner approves: usp_PayrollRun_Approve)
        foreach (var status in new[] { "Draft", "Review", "Cancelled" })
        {
            world.Run.Status = status;
            await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, null, SisTriggers.Approve));
        }
        Assert.Empty(world.Starts);
        Assert.Empty(world.Clients.Urls);
    }

    [Fact]
    public async Task A_branch_without_a_SIS_branch_or_a_wrong_password_sends_nothing_and_every_started_attempt_is_finished()
    {
        var world = new World();
        world.Costs.Add(new SisBranchCost { BranchId = 5, BranchName = "Jbeil", EmployeeCount = 1, TotalUsd = 10m });
        var unmapped = await world.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", unmapped.Status);
        Assert.Contains("Match the branch Jbeil with SIS first.", unmapped.Message);        // script 133: never the default SIS branch
        Assert.DoesNotContain("dry", world.Sis.Calls);

        var refused = new World();
        refused.Sis.SignInFails = new SisException("SIS refused the sign-in: Invalid email or password. " + SisClient.PasswordRefusedAdvice, "PasswordRefused", 401);
        var outcome = await refused.Service().PostAsync(12, 7, SisTriggers.Approve);
        Assert.Equal("Failed", outcome.Status);
        Assert.StartsWith("SIS refused the sign-in", outcome.Message);
        Assert.Single(refused.Finishes);
        Assert.DoesNotContain(Password, outcome.Message);
        Assert.Equal("signOut", refused.Sis.Calls[^1]);        // a failed sign-in is signed out too (it does nothing then)
    }

    [Fact]
    public async Task A_refused_password_is_never_tried_again_not_by_Retry_nor_after_the_next_approval_until_it_is_saved_again()
    {
        // 5 wrong passwords in a row lock the SIS account for 15 minutes: the first refusal stops every sign-in with it
        var world = new World();
        world.Sis.SignInFails = new SisException("SIS refused the sign-in: Invalid email or password. " + SisClient.PasswordRefusedAdvice, "PasswordRefused", 401);

        var first = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Failed", first.Status);
        Assert.Contains("5 wrong passwords in a row lock the SIS account for 15 minutes", first.Message);
        world.Repo.Verify(r => r.MarkSignInRefusedAsync(world.Link.CredentialsCipher!, world.Link.ModifiedAtUtc), Times.Once());
        Assert.Single(world.Sis.Calls, c => c.StartsWith("signIn", StringComparison.Ordinal));

        world.Sis.Calls.Clear();
        // Retry is not offered, and a click that comes anyway is refused before any attempt is claimed (it would only log
        // one more failed attempt that sent nothing); the next approval's own posting still records why it was not sent
        var page = await world.Service().GetRunAsync(12);
        Assert.False(page!.CanPost);
        Assert.StartsWith("SIS refused the saved SIS user's password on 2026-12-02 09:00 UTC.", page.LinkProblem);
        var retry = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().PostAsync(12, 7, SisTriggers.Manual));
        var nextApproval = await world.Service().PostAsync(12, null, SisTriggers.Approve);

        Assert.Empty(world.Sis.Calls);                                         // no sign-in at all
        Assert.Equal(409, retry.StatusCode);
        Assert.StartsWith("SIS refused the saved SIS user's password on 2026-12-02 09:00 UTC.", retry.Message);
        Assert.Equal("Failed", nextApproval.Status);
        Assert.Equal(2, world.Starts.Count);                                   // the click claimed no attempt
        Assert.Equal(2, world.Finishes.Count);                                 // each attempt still closed, with the sentence

        // saved again (usp_SisLink_SaveCredentials / _Save clear the mark): SIS is asked again
        world.Link.SignInRefusedAtUtc = null;
        world.Sis.SignInFails = null;
        Assert.Equal("Posted", (await world.Service().PostAsync(12, 7, SisTriggers.Manual)).Status);
    }

    [Fact]
    public async Task A_day_closed_in_SIS_seen_by_the_real_import_says_whom_to_ask_and_nothing_retries_by_itself()
    {
        // SIS's dry run never checks closed days: the clean check passes, and the real import refuses every row of the day
        var world = new World();
        world.Sis.Answer = dry => dry
            ? new SisImportResult { DryRun = true, Rows = [new SisImportRowResult { RowNumber = 1, Action = "add" }, new SisImportRowResult { RowNumber = 2, Action = "add" }] }
            : new SisImportResult
            {
                DryRun = false, Saved = false, Failed = 2,
                Rows =
                [
                    new SisImportRowResult { RowNumber = 1, Action = "error", Errors = [new SisImportError { Field = "date", Message = "Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it." }] },
                    new SisImportRowResult { RowNumber = 2, Action = "add" },
                ],
            };

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Approve);

        Assert.Equal("Failed", outcome.Status);
        Assert.Equal("SIS did not save the expenses: the day is closed in SIS (Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it.). "
                     + "Nothing was saved in SIS, and nothing is retried by itself. Ask the SIS manager (a SIS user with the Daily Closing \"Reopen\" "
                     + "permission) to reopen 2026-11-30 for the branch named, then press Retry; or choose \"the day it is sent\" on the SIS link page and press Retry.",
            outcome.Message);
        Assert.Equal(["dry", "import"], world.Sis.Calls.Where(c => c is "dry" or "import"));     // one real import, no loop
        var done = Assert.Single(world.Finishes);
        Assert.Null(done.RetryAfter);                                          // a person may retry at once, once the day is open

        // the run page words it itself (English or Arabic), with SIS's words and the date sent as its figures
        world.Attempts.Add(new SisPostingAttempt { Attempt = 1, Status = "Failed", Message = done.Message, ExpenseDate = done.Date, StartedAtUtc = DateTime.UtcNow });
        var page = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Failed, SisMessageCodes.ClosedDay, true), (page!.State, page.MessageCode, page.CanPost));
        Assert.Equal("Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it.", page.MessageArgs!["sisText"]);
        Assert.Equal("2026-11-30", page.MessageArgs["date"]);
        Assert.Equal(done.Message, page.Message);                              // the English sentence stays the fallback

        // any other refusal of the real import keeps SIS's words as before
        var other = new World();
        other.Sis.Answer = dry => dry
            ? new SisImportResult { DryRun = true, Rows = [new SisImportRowResult { RowNumber = 1, Action = "add" }, new SisImportRowResult { RowNumber = 2, Action = "add" }] }
            : new SisImportResult { DryRun = false, Rows = [new SisImportRowResult { RowNumber = 1, Action = "error", Errors = [new SisImportError { Field = "amount", Message = "The amount must be more than 0." }] }], Failed = 1 };
        Assert.StartsWith("SIS refused the expenses: Hamra: The amount must be more than 0.", (await other.Service().PostAsync(12, 7, SisTriggers.Approve)).Message);
    }

    [Fact]
    public async Task The_testing_site_s_database_key_goes_to_the_client_of_the_posting()
    {
        var world = new World();
        world.Link.DatabaseKey = "gamma";

        Assert.Equal("Posted", (await world.Service().PostAsync(12, 7, SisTriggers.Approve)).Status);

        Assert.Equal(["gamma"], world.Clients.Keys);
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
        world.Run.PeriodEnd = new DateTime(2026, 10, 31);                     // a month long past: dated its last day
        var view = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.NotSent, true, true), (view!.State, view.CanPost, view.LinkEnabled));
        Assert.Equal(6282.34m, view.Preview!.TotalUsd);
        Assert.Equal("2026-10-31", view.Preview.ExpenseDate);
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
    public async Task A_run_locked_before_its_month_ends_previews_the_day_it_would_be_sent_not_a_day_still_ahead()
    {
        // SIS refuses a future date, so the posting is dated SIS's working day: the preview (and the Post / Retry
        // confirmation built from it) says the same, not the month's last day
        var world = new World();
        world.Run.PeriodEnd = new DateTime(2099, 12, 31);
        var today = SisPostingPlanner.BeirutWorkingDay(DateTimeOffset.UtcNow).ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);

        var view = await world.Service().GetRunAsync(12);

        Assert.Equal(today, view!.Preview!.ExpenseDate);
        world.Link.DateRule = "SendDay";
        Assert.Null((await world.Service().GetRunAsync(12))!.Preview!.ExpenseDate);   // "dated the day it is sent"
    }

    [Fact]
    public async Task The_run_page_gets_a_code_for_each_fixed_sentence_and_no_Retry_while_SIS_may_still_be_saving()
    {
        var world = new World();
        var notSent = await world.Service().GetRunAsync(12);
        Assert.Equal((SisMessageCodes.NotSent, "https://test.82-146-175-34.sslip.io"), (notSent!.MessageCode, notSent.SisAddress));

        // a lost answer a minute ago: failed, SIS's sentence as it is, no Retry until the wait is over
        var until = DateTime.UtcNow.AddMinutes(2);
        world.Attempts.Add(new SisPostingAttempt { Attempt = 1, Status = "Failed", Message = "SIS did not answer in time.", StartedAtUtc = DateTime.UtcNow.AddMinutes(-1), RetryAfterUtc = until });
        var waiting = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Failed, (string?)null, "SIS did not answer in time.", false, (DateTime?)until),
            (waiting!.State, waiting.MessageCode, waiting.Message, waiting.CanPost, waiting.RetryAfterUtc));
        world.Attempts[0].RetryAfterUtc = DateTime.UtcNow.AddSeconds(-1);
        var over = await world.Service().GetRunAsync(12);
        Assert.Equal((true, (DateTime?)null), (over!.CanPost, over.RetryAfterUtc));

        // the link was off at the approval; an attempt that stopped half-way
        world.Attempts[0] = new SisPostingAttempt { Attempt = 1, Status = "Skipped", Message = SisPostingService.LinkOffAtApprovalMessage, StartedAtUtc = DateTime.UtcNow };
        Assert.Equal(SisMessageCodes.LinkOffAtApproval, (await world.Service().GetRunAsync(12))!.MessageCode);
        world.Attempts[0] = new SisPostingAttempt { Attempt = 1, Status = "Pending", StartedAtUtc = DateTime.UtcNow.AddMinutes(-20) };
        var stopped = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Failed, SisMessageCodes.StoppedHalfWay, true), (stopped!.State, stopped.MessageCode, stopped.CanPost));

        // posted, or found in SIS
        world.Attempts[0] = new SisPostingAttempt { Attempt = 1, Status = "Posted", ExpenseNumbers = "EXP-2026-00012", Message = "Posted to SIS: EXP-2026-00012 (6,282.34 USD).", StartedAtUtc = DateTime.UtcNow };
        Assert.Equal(SisMessageCodes.Posted, (await world.Service().GetRunAsync(12))!.MessageCode);
        world.Attempts[0].Message = "Already in SIS: EXP-2026-00012 (found by the run's reference; nothing new was sent).";
        Assert.Equal(SisMessageCodes.AlreadyInSis, (await world.Service().GetRunAsync(12))!.MessageCode);

        // SIS's own refusal: no code, the sentence as SIS said it
        world.Attempts[0] = new SisPostingAttempt { Attempt = 1, Status = "Failed", Message = "SIS refused the expenses: Hamra: closed.", StartedAtUtc = DateTime.UtcNow };
        Assert.Null((await world.Service().GetRunAsync(12))!.MessageCode);

        Assert.Equal(SisMessageCodes.LinkOff, (await new World(enabled: false).Service().GetRunAsync(12))!.MessageCode);
    }

    [Fact]
    public async Task A_run_with_nothing_to_post_is_settled_not_Not_posted_and_offers_no_Send_again()
    {
        // review R1-1: a run whose only line is an expense refund (cost 0 for SIS) ended Skipped "Nothing to post": nothing
        // is missing in SIS, so the page neither says "Not posted to SIS" nor offers a "Send again" that only skips again
        var world = new World();
        world.Attempts.Add(new SisPostingAttempt { Attempt = 1, Status = "Skipped", Message = "Nothing to post: every branch's total is 0 or less.", StartedAtUtc = DateTime.UtcNow });
        var view = await world.Service().GetRunAsync(12);
        Assert.Equal((SisPostingStates.Skipped, false, false, (string?)null), (view!.State, view.NotPosted, view.CanPost, view.NotPostedLabel));
        Assert.Equal("Nothing to post: every branch's total is 0 or less.", view.Message);
        Assert.True(SisPostingService.IsNothingToPost(world.Attempts[0]));

        // the link off at the approval is a Skipped attempt too, but one that still waits for "Send again"
        world.Attempts[0] = new SisPostingAttempt { Attempt = 1, Status = "Skipped", Message = SisPostingService.LinkOffAtApprovalMessage, StartedAtUtc = DateTime.UtcNow };
        var linkOff = await world.Service().GetRunAsync(12);
        Assert.Equal((true, true), (linkOff!.NotPosted, linkOff.CanPost));
        Assert.False(SisPostingService.IsNothingToPost(world.Attempts[0]));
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
