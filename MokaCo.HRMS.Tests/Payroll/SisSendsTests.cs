using System.Net;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.Logging.Abstractions;
using Moq;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.HR;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Payroll;

/// <summary>
/// A SEND TO SIS IS NEVER SILENT (script 133), with SIS faked at the HTTP level (a fake HttpMessageHandler behind the REAL
/// SisClient) and the database mocked: a 200 with "saved": false is a failure, with SIS's words kept per row; a dry run
/// with an error row stops the real send; a 200 without "saved" is a lost answer with the 3-minute wait, never a success;
/// a check that does not read as a check, or leaves a row out, stops; an unmatched branch, and staff with no branch
/// without "Employees with no branch go to", are refused before anything is sent; a retry reuses its reference; every POST
/// writes a send log row (status, body, outcome) and never a token or the password, and the sign-in is never logged; a
/// send that cannot be logged is not made; "Check with SIS" changes no attempt; the sweep posts what is due and skips what
/// the approval's queue holds; branches are matched by name or code and brought from SIS; GET /api/branches without
/// Branches.View falls back to the SIS user's own branches and says so.
/// </summary>
public class SisSendsTests
{
    private const string Base = "https://test.sis.example";
    private const string Password = "not-a-real-password-133";
    private const string AccessToken = "access-token-133-secret";
    private const string RefreshToken = "refresh-token-133-secret";
    private static readonly GatewayKeyProtector Protector = new("a-made-up-server-signing-key-for-tests-only-0123456789");

    /// <summary>SIS at the HTTP level: answers by method and path, and keeps every request (with its headers).</summary>
    private sealed class FakeSisHttp : HttpMessageHandler
    {
        public List<(string Method, string Path, string Body, string? Auth)> Sent { get; } = [];
        public List<SisExpenseRow> Existing { get; } = [];
        /// <summary>The answer to each POST /api/expenses/import: (dryRun, rows) -> (status, body).</summary>
        public Func<bool, JsonElement, (HttpStatusCode, string)> Import { get; set; } = (dry, rows) => (HttpStatusCode.OK, Answer(dry, rows));
        public (HttpStatusCode, string)? Branches { get; set; }
        public string DayJson { get; set; } = """{"date":"2026-12-02","branchName":"Hamra","isClosed":false,"canBackDate":true}""";

        public List<JsonElement> ImportBodies { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var body = request.Content is null ? string.Empty : await request.Content.ReadAsStringAsync(cancellationToken);
            var path = request.RequestUri!.PathAndQuery;
            Sent.Add((request.Method.Method, path, body, request.Headers.Authorization?.ToString()));
            (HttpStatusCode Status, string Text) answer = (request.Method.Method, request.RequestUri.AbsolutePath) switch
            {
                ("POST", "/api/auth/login") => (HttpStatusCode.OK,
                    $$$"""{"accessToken":"{{{AccessToken}}}","refreshToken":"{{{RefreshToken}}}","session":{"company":{"id":1,"code":"MOKACO","name":"Moka&Co"},"permissions":["Expenses.View","Expenses.Post"],"modules":["Expenses"]}}"""),
                ("POST", "/api/auth/logout") => (HttpStatusCode.NoContent, string.Empty),
                ("GET", "/api/expenses/lookups") => (HttpStatusCode.OK,
                    """{"baseCurrencyCode":"USD","defaultBranchId":3,"branches":[{"id":3,"code":"HO","name":"Head office","isHeadOffice":true},{"id":4,"code":"HAMRA","name":"Hamra","isHeadOffice":false}],"categories":[{"id":3,"name":"Salaries","isActive":true}],"currencies":[{"id":1,"code":"USD","isActive":true,"isBase":true}]}"""),
                ("GET", "/api/controls/working-day") => (HttpStatusCode.OK, DayJson),
                ("GET", "/api/expenses") => (HttpStatusCode.OK, JsonSerializer.Serialize(new
                {
                    items = Existing.Where(e => (e.Reference ?? "").StartsWith(Query(request.RequestUri, "search"), StringComparison.OrdinalIgnoreCase)),
                }, new JsonSerializerOptions(JsonSerializerDefaults.Web))),
                ("GET", "/api/branches") => Branches ?? (HttpStatusCode.OK,
                    """[{"id":3,"code":"HO","name":"Head office","isActive":true,"isHeadOffice":true},{"id":4,"code":"HAMRA","name":"Hamra","isActive":true,"isHeadOffice":false},{"id":1,"code":"MAIN","name":"Main branch","isActive":true,"isHeadOffice":false},{"id":5,"code":"VERDUN","name":"Verdun","isActive":false,"isHeadOffice":false}]"""),
                ("POST", "/api/expenses/import") => ImportOf(body),
                _ => (HttpStatusCode.NotFound, """{"title":"Not Found","status":404}"""),
            };
            return new HttpResponseMessage(answer.Status) { Content = new StringContent(answer.Text, Encoding.UTF8, "application/json") };
        }

        private (HttpStatusCode, string) ImportOf(string body)
        {
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement.Clone();
            ImportBodies.Add(root);
            return Import(root.GetProperty("dryRun").GetBoolean(), root.GetProperty("rows"));
        }

        private static string Query(Uri uri, string name)
            => uri.Query.TrimStart('?').Split('&').Select(p => p.Split('=', 2)).Where(p => p[0] == name).Select(p => Uri.UnescapeDataString(p[1])).FirstOrDefault() ?? "";

        public IEnumerable<string> ImportCalls => Sent.Where(s => s.Path == "/api/expenses/import").Select(s => JsonDocument.Parse(s.Body).RootElement.GetProperty("dryRun").GetBoolean() ? "dry" : "import");
    }

    /// <summary>SIS's answer to an import: every row added; numbered when it is the real one.</summary>
    private static string Answer(bool dryRun, JsonElement rows, Func<int, object?>? errorsOf = null)
    {
        var list = rows.EnumerateArray().Select((r, i) =>
        {
            var no = r.GetProperty("rowNumber").GetInt32();
            var errors = errorsOf?.Invoke(no);
            return new
            {
                rowNumber = no, action = errors is null ? "add" : "error", id = dryRun || errors is not null ? (int?)null : 40 + i,
                code = dryRun || errors is not null ? null : $"EXP-2026-{12 + i:00000}", errors, message = (string?)null,
            };
        }).ToList();
        var failed = list.Count(r => r.errors is not null);
        return JsonSerializer.Serialize(new { dryRun, saved = !dryRun && failed == 0, rows = list, added = list.Count - failed, failed, notes = Array.Empty<string>() });
    }

    /// <summary>The send log and the other procedures of script 133, in memory.</summary>
    private sealed class FakeSends : ISisSendsRepository
    {
        public List<SisSendLogRow> Rows { get; } = [];
        public List<(int PostingId, string Json)> Results { get; } = [];
        public List<SisSweepDue> Due { get; } = [];
        public List<string> NoBranchNames { get; } = [];
        public bool StartFails { get; set; }
        public SisBranchMatchStore Map { get; set; } = new(
        [
            new SisBranchMatchRow { BranchId = 1, BranchName = "Hamra", BranchIsActive = true, SisBranchId = 4, SisBranchCode = "HAMRA", SisBranchName = "Hamra" },
            new SisBranchMatchRow { BranchId = 2, BranchName = "Head office", BranchIsActive = true, SisBranchId = 3, SisBranchCode = "HO", SisBranchName = "Head office", SisIsHeadOffice = true },
        ], new SisNoBranchRow());
        public List<(string Json, bool SetNoBranch, SisBranchMatchItem? NoBranch)> MapSaves { get; } = [];

        public Task<int> StartSendAsync(string kind, bool dryRun, string? host, string? path, string? requestJson, int? runId, int? postingId, int? bookingId, int? paymentId, int? userId)
        {
            if (StartFails) throw new InvalidOperationException("the database is down");
            Rows.Add(new SisSendLogRow { SendId = Rows.Count + 1, Kind = kind, DryRun = dryRun, Host = host, Path = path, RequestJson = requestJson, RunId = runId, PostingId = postingId, UserId = userId, StartedUtc = DateTime.UtcNow });
            return Task.FromResult(Rows.Count);
        }

        public Task FinishSendAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string? message)
        {
            var row = Rows[sendId - 1];
            (row.Outcome, row.HttpStatus, row.Saved, row.ResponseJson, row.Message, row.FinishedUtc) = (outcome, httpStatus, saved, responseJson, message, DateTime.UtcNow);
            return Task.CompletedTask;
        }

        public Task ErrorSendAsync(string kind, string message, int? runId, int? bookingId, int? paymentId, int? userId)
        {
            Rows.Add(new SisSendLogRow { SendId = Rows.Count + 1, Kind = kind, RunId = runId, UserId = userId, Outcome = "Error", Message = message, StartedUtc = DateTime.UtcNow, FinishedUtc = DateTime.UtcNow });
            return Task.CompletedTask;
        }

        public Task<IReadOnlyList<SisSendLogRow>> GetRecentSendsAsync(int take, int? runId, int? bookingId)
            => Task.FromResult<IReadOnlyList<SisSendLogRow>>(Rows.Where(r => runId is null || r.RunId == runId).OrderByDescending(r => r.SendId).Take(take).ToList());
        public Task<SisSendLogRow?> GetSendAsync(int sendId) => Task.FromResult(Rows.FirstOrDefault(r => r.SendId == sendId));
        public Task<SisBranchMatchStore> GetBranchMapAsync() => Task.FromResult(Map);
        public Task SaveBranchMapAsync(string mapJson, bool setNoBranch, SisBranchMatchItem? noBranch, int? userId)
        {
            MapSaves.Add((mapJson, setNoBranch, noBranch));
            return Task.CompletedTask;
        }
        public Task<IReadOnlyList<string>> GetNoBranchNamesAsync(int payrollRunId) => Task.FromResult<IReadOnlyList<string>>(NoBranchNames);
        public Task SetRowResultsAsync(int sisPostingId, string resultsJson)
        {
            Results.Add((sisPostingId, resultsJson));
            return Task.CompletedTask;
        }
        public Task<IReadOnlyList<SisPostingRowResult>> GetRowResultsAsync(int payrollRunId) => Task.FromResult<IReadOnlyList<SisPostingRowResult>>([]);
        public Task<IReadOnlyList<SisSweepDue>> GetSweepDueAsync(int take) => Task.FromResult<IReadOnlyList<SisSweepDue>>(Due.Take(take).ToList());
        public Task<SisSummaryStore> GetSummaryAsync(int take) => Task.FromResult(new SisSummaryStore(new SisSummaryCounts(), [], []));
    }

    private sealed class Factory(FakeSisHttp http) : ISisClientFactory
    {
        public ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null)
            => new SisClient(new HttpClient(http), baseUrl, databaseKey, sameServer: false, sendLog);
    }

    private sealed record Finished(int Id, string Status, string? Message, string? Rows, int? RetryAfter);

    private sealed class World
    {
        public FakeSisHttp Sis { get; } = new();
        public FakeSends Sends { get; } = new();
        public Mock<ISisLinkRepository> Repo { get; } = new();
        public SisPostingQueue Queue { get; } = new();
        public List<Finished> Finishes { get; } = [];
        public List<int> Starts { get; } = [];
        public SisLinkRow Link { get; } = new()
        {
            Enabled = true, BaseUrl = Base, CompanyRef = "1", CategoryName = "Salaries", PaymentType = "Bank", DateRule = "PeriodEnd",
            CredentialsCipher = SisCredentials.Protect(Protector, "hrms-link@example.com", Password),
            ModifiedAtUtc = new DateTime(2026, 11, 20, 8, 15, 30, DateTimeKind.Utc),
        };
        public SisRunHeader Run { get; } = new()
        {
            PayrollRunId = 12, PeriodYearMonth = "2026-11", PeriodStart = new DateTime(2026, 11, 1), PeriodEnd = new DateTime(2026, 11, 30),
            RunType = "Primary", Status = "Approved", ApprovedOn = new DateTime(2026, 12, 2), PayslipCount = 3,
        };
        public List<SisBranchCost> Costs { get; } =
        [
            new() { BranchId = 1, BranchName = "Hamra", EmployeeCount = 2, TotalUsd = 4444.84m },
            new() { BranchId = 2, BranchName = "Head office", EmployeeCount = 1, TotalUsd = 1837.50m },
        ];

        public World()
        {
            Repo.Setup(r => r.GetLinkAsync()).ReturnsAsync(() => new SisLinkStore(Link, []));
            Repo.Setup(r => r.GetCostsAsync(It.IsAny<int>())).ReturnsAsync((int id) => new SisRunCosts(id == Run.PayrollRunId ? Run : null, Costs));
            Repo.Setup(r => r.GetForRunAsync(It.IsAny<int>())).ReturnsAsync(() => []);
            Repo.Setup(r => r.StartAsync(It.IsAny<int>(), It.IsAny<string>(), It.IsAny<int?>(), It.IsAny<string?>(), It.IsAny<string?>()))
                .Returns((int run, string trigger, int? user, string? url, string? company) =>
                {
                    Starts.Add(run);
                    return Task.FromResult(new SisPostingStarted { SisPostingId = 100 + Starts.Count, PayrollRunId = run, Attempt = Starts.Count });
                });
            Repo.Setup(r => r.FinishAsync(It.IsAny<int>(), It.IsAny<string>(), It.IsAny<string?>(), It.IsAny<DateTime?>(), It.IsAny<decimal?>(), It.IsAny<string?>(), It.IsAny<string?>(), It.IsAny<int?>()))
                .Returns((int id, string status, string? message, DateTime? date, decimal? total, string? numbers, string? rows, int? retryAfter) =>
                {
                    Finishes.Add(new Finished(id, status, message, rows, retryAfter));
                    return Task.CompletedTask;
                });
        }

        public SisLinkReader Reader() => new(Repo.Object, Protector, new SisServerFacts(false), null, Sends);

        public SisPostingService Service() => new(Repo.Object, Reader(), new Factory(Sis), Queue, NullLogger<SisPostingService>.Instance,
            Sends, new SisSendLog(Sends));
    }

    private static object Errors(string field, string message) => new[] { new { field, message } };

    /* ---- the answer read strictly -------------------------------------------------------------------------- */

    [Fact]
    public async Task A_200_with_saved_false_on_the_real_import_is_a_failure_and_SIS_s_words_are_kept_per_row()
    {
        var world = new World();
        world.Sis.Import = (dry, rows) => (HttpStatusCode.OK, dry ? Answer(true, rows)
            : Answer(false, rows, no => no == 1 ? Errors("date", "Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it.") : null));

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Failed", outcome.Status);
        Assert.StartsWith(SisPostingPlanner.ClosedDayStart, outcome.Message);
        Assert.Equal(["dry", "import"], world.Sis.ImportCalls);
        var results = JsonDocument.Parse(Assert.Single(world.Sends.Results).Json).RootElement;
        Assert.Equal(101, world.Sends.Results[0].PostingId);
        var first = results.EnumerateArray().Single(r => r.GetProperty("rowNo").GetInt32() == 1);
        Assert.Equal(("error", "date: Monday 30 Nov 2026 is closed for Hamra. Ask a manager to reopen it."),
            (first.GetProperty("sisAction").GetString(), first.GetProperty("sisErrors").GetString()));
        Assert.Equal("add", results.EnumerateArray().Single(r => r.GetProperty("rowNo").GetInt32() == 2).GetProperty("sisAction").GetString());
        // the real import's row in the log: Refused, SIS's "saved": false, its answer kept
        var real = world.Sends.Rows.Single(r => !r.DryRun);
        Assert.Equal(("Refused", (bool?)false, (int?)200), (real.Outcome, real.Saved, real.HttpStatus));
        Assert.Contains("\"saved\":false", real.ResponseJson);
    }

    [Fact]
    public async Task A_dry_run_with_an_error_row_stops_the_real_send()
    {
        var world = new World();
        world.Sis.Import = (dry, rows) => (HttpStatusCode.OK,
            Answer(dry, rows, no => no == 2 ? Errors("date", "You can only enter transactions for today (Wed 2 Dec 2026).") : null));

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Failed", outcome.Status);
        Assert.Equal(["dry"], world.Sis.ImportCalls);                     // nothing real was sent
        Assert.Contains("You can only enter transactions for today (Wed 2 Dec 2026).", outcome.Message);
        Assert.Null(Assert.Single(world.Finishes).RetryAfter);            // a check saves nothing: no wait
        var row2 = JsonDocument.Parse(Assert.Single(world.Sends.Results).Json).RootElement.EnumerateArray().Single(r => r.GetProperty("rowNo").GetInt32() == 2);
        Assert.Equal("date: You can only enter transactions for today (Wed 2 Dec 2026).", row2.GetProperty("sisErrors").GetString());
        Assert.Equal(("Refused", true), (world.Sends.Rows.Single().Outcome, world.Sends.Rows.Single().DryRun));
    }

    [Fact]
    public async Task A_200_without_saved_is_a_lost_answer_with_the_wait_never_a_success()
    {
        var world = new World();
        world.Sis.Import = (dry, rows) => (HttpStatusCode.OK, dry ? Answer(true, rows) : """{"ok":true,"rows":[]}""");

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Failed", outcome.Status);
        Assert.Contains("answered without saying whether it saved the rows", outcome.Message);
        Assert.Contains("SIS may have saved the expenses anyway: Retry looks in SIS first", outcome.Message);
        Assert.Equal((int)SisPostingService.LostAnswerWait.TotalSeconds, world.Finishes.Single().RetryAfter);
        Assert.Equal(("Lost", (bool?)null), (world.Sends.Rows.Single(r => !r.DryRun).Outcome, world.Sends.Rows.Single(r => !r.DryRun).Saved));

        // the same answer to the CHECK: it saved nothing (a dry run), so no wait - and nothing real is sent
        var check = new World();
        check.Sis.Import = (dry, rows) => (HttpStatusCode.OK, """{"dryRun":true,"rows":[]}""");
        var stopped = await check.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal(("Failed", (int?)null), (stopped.Status, check.Finishes.Single().RetryAfter));
        Assert.Equal(["dry"], check.Sis.ImportCalls);
    }

    [Fact]
    public async Task A_check_that_does_not_read_as_a_check_or_leaves_a_row_out_stops_before_the_real_send()
    {
        // SIS says it SAVED the rows of a check: it may have; the next attempt waits and looks in SIS first
        var saved = new World();
        saved.Sis.Import = (dry, rows) => (HttpStatusCode.OK, Answer(false, rows).Replace("\"dryRun\":false", "\"dryRun\":true"));
        var outcome = await saved.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal(("Failed", SisPostingService.NotACheckMessage), (outcome.Status, outcome.Message));
        Assert.Equal((int)SisPostingService.LostAnswerWait.TotalSeconds, saved.Finishes.Single().RetryAfter);
        Assert.Equal(["dry"], saved.Sis.ImportCalls);

        // a row left out of the answer
        var missing = new World();
        missing.Sis.Import = (dry, rows) =>
        {
            var answer = JsonDocument.Parse(Answer(dry, rows)).RootElement;
            var one = answer.GetProperty("rows").EnumerateArray().First();
            return (HttpStatusCode.OK, JsonSerializer.Serialize(new { dryRun = true, saved = false, rows = new[] { one }, added = 1, failed = 0 }));
        };
        var left = await missing.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal("Failed", left.Status);
        Assert.StartsWith("SIS's answer to the check left out row(s) 2", left.Message);
        Assert.Equal(["dry"], missing.Sis.ImportCalls);
    }

    [Fact]
    public void The_import_answer_verdict_is_strict()
    {
        IReadOnlyCollection<int> rows = [1, 2];
        Assert.Equal(("Lost", "BadAnswer"), Of(SisImportAnswer.Verdict("h", false, rows, """{"rows":[]}""")));
        Assert.Equal(("Lost", "BadAnswer"), Of(SisImportAnswer.Verdict("h", false, rows, """{"saved":"yes","rows":[]}""")));
        Assert.Equal(("Lost", "BadAnswer"), Of(SisImportAnswer.Verdict("h", false, rows, """[1,2]""")));
        Assert.Equal(("Lost", "NotSis"), Of(SisImportAnswer.Verdict("h", false, rows, "<html>nginx</html>")));
        Assert.Equal(("Saved", null), Of(SisImportAnswer.Verdict("h", false, rows, """{"saved":true,"rows":[{"rowNumber":1,"code":"EXP-1"},{"rowNumber":2,"code":"EXP-2"}]}""")));
        Assert.Equal(("NotSaved", null), Of(SisImportAnswer.Verdict("h", true, rows, """{"dryRun":true,"saved":false,"rows":[{"rowNumber":1,"action":"add"},{"rowNumber":2,"action":"add"}]}""")));
        var refused = SisImportAnswer.Verdict("h", true, rows, """{"dryRun":true,"saved":false,"rows":[{"rowNumber":1,"action":"add"},{"rowNumber":2,"action":"error","errors":[{"field":"branch","message":"There is no branch."}]}]}""");
        Assert.Equal(("Refused", "SIS refused: Row 2 - branch: There is no branch. Nothing was saved."), (refused.Outcome, refused.Message));
        Assert.Equal("Saved", SisImportAnswer.Verdict("h", true, rows, """{"dryRun":true,"saved":true,"rows":[]}""").Outcome);   // logged as SIS said it
        Assert.Contains("left out row(s) 2", SisImportAnswer.Verdict("h", true, rows, """{"dryRun":true,"saved":false,"rows":[{"rowNumber":1,"action":"add"}]}""").Message);

        static (string, string?) Of(SisSendVerdict v) => (v.Outcome, v.Failure?.Kind);
    }

    /* ---- branches ------------------------------------------------------------------------------------------- */

    [Fact]
    public async Task An_unmatched_branch_is_refused_before_anything_is_sent()
    {
        var world = new World();
        world.Costs.Add(new SisBranchCost { BranchId = 9, BranchName = "Jbeil", EmployeeCount = 1, TotalUsd = 10m });
        // a "no branch" choice exists: it never catches an unmatched HRMS branch
        world.Sends.Map = world.Sends.Map with { NoBranch = new SisNoBranchRow { DefaultSisBranchId = 3, DefaultSisBranchCode = "HO", DefaultSisBranchName = "Head office", DefaultSisIsHeadOffice = true } };

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal(("Failed", "Match the branch Jbeil with SIS first."), (outcome.Status, outcome.Message));
        Assert.Empty(world.Sis.ImportCalls);
        Assert.Empty(world.Sends.Rows);
    }

    [Fact]
    public async Task Staff_with_no_branch_without_the_choice_are_refused_by_name_and_with_it_go_there()
    {
        var world = new World();
        world.Costs.Add(new SisBranchCost { BranchId = null, BranchName = null, EmployeeCount = 2, TotalUsd = 300m });
        world.Sends.NoBranchNames.AddRange(["Sample One", "Sample Two"]);

        var refused = await world.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal(("Failed", "Give a branch to Sample One and Sample Two, or choose where employees with no branch go."), (refused.Status, refused.Message));
        Assert.Empty(world.Sis.ImportCalls);

        world.Sends.Map = world.Sends.Map with { NoBranch = new SisNoBranchRow { DefaultSisBranchId = 3, DefaultSisBranchCode = "HO", DefaultSisBranchName = "Head office", DefaultSisIsHeadOffice = true } };
        var posted = await world.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal("Posted", posted.Status);
        var real = world.Sis.ImportBodies.Last().GetProperty("rows").EnumerateArray().ToList();
        Assert.Equal(["HAMRA", "HO"], real.Select(r => r.GetProperty("branch").GetString()).OrderBy(b => b).ToList());   // the CODE, never the id
        Assert.Equal("2137.50", real.Single(r => r.GetProperty("branch").GetString() == "HO").GetProperty("amount").GetString());
    }

    [Fact]
    public async Task A_retry_reuses_its_reference_and_the_HRMS_search_comes_first()
    {
        var world = new World();
        var calls = 0;
        world.Sis.Import = (dry, rows) =>
        {
            calls++;
            return (HttpStatusCode.OK, calls == 1 ? Answer(true, rows, no => Errors("date", "You can only enter transactions for today (Wed 2 Dec 2026).")) : Answer(dry, rows));
        };

        Assert.Equal("Failed", (await world.Service().PostAsync(12, 7, SisTriggers.Manual)).Status);
        Assert.Equal("Posted", (await world.Service().PostAsync(12, 7, SisTriggers.Manual)).Status);

        var references = world.Sis.ImportBodies.Select(b => string.Join(",", b.GetProperty("rows").EnumerateArray().Select(r => r.GetProperty("reference").GetString()))).Distinct().ToList();
        Assert.Equal(["HRMS-RUN-12-202611-3,HRMS-RUN-12-202611-4"], references.Select(r => string.Join(",", r.Split(',').OrderBy(x => x))).Distinct().ToList());
        // each attempt searched SIS for the run's reference before sending anything
        Assert.Equal(2, world.Sis.Sent.Count(s => s.Path.StartsWith("/api/expenses?search=HRMS-RUN-12-202611-", StringComparison.Ordinal)));
    }

    /* ---- the send log -------------------------------------------------------------------------------------- */

    [Fact]
    public async Task Every_POST_writes_a_send_log_row_with_status_body_and_outcome_and_never_a_token_or_the_password()
    {
        var world = new World();

        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);

        Assert.Equal("Posted", outcome.Status);
        Assert.Equal(2, world.Sends.Rows.Count);                         // the dry run and the real import; never the sign-in
        var (dry, real) = (world.Sends.Rows[0], world.Sends.Rows[1]);
        Assert.Equal(("Payroll", true, "test.sis.example", "/api/expenses/import", 200, (bool?)false, "NotSaved"),
            (dry.Kind, dry.DryRun, dry.Host, dry.Path, dry.HttpStatus ?? 0, dry.Saved, dry.Outcome));
        Assert.Equal(("Payroll", false, 200, (bool?)true, "Saved"), (real.Kind, real.DryRun, real.HttpStatus ?? 0, real.Saved, real.Outcome));
        Assert.Equal((12, 101, 7), (real.RunId ?? 0, real.PostingId ?? 0, real.UserId ?? 0));
        Assert.StartsWith("SIS saved 2 rows: EXP-2026-00012, EXP-2026-00013", real.Message);
        Assert.Contains("HRMS-RUN-12-202611-4", real.RequestJson);        // the rows sent
        Assert.Contains("EXP-2026-00012", real.ResponseJson);             // SIS's answer
        Assert.All(world.Sends.Rows, r => Assert.NotNull(r.FinishedUtc));
        foreach (var text in world.Sends.Rows.SelectMany(r => new[] { r.RequestJson, r.ResponseJson, r.Message, r.Host, r.Path }))
        {
            Assert.DoesNotContain(AccessToken, text ?? "");
            Assert.DoesNotContain(RefreshToken, text ?? "");
            Assert.DoesNotContain(Password, text ?? "");
            Assert.DoesNotContain("Bearer", text ?? "");
        }
        Assert.DoesNotContain(world.Sends.Rows, r => r.Path is "/api/auth/login" or "/api/auth/logout");
    }

    [Fact]
    public async Task A_send_that_cannot_be_logged_is_not_made_and_a_refusal_or_timeout_is_still_finished()
    {
        var world = new World();
        world.Sends.StartFails = true;
        var outcome = await world.Service().PostAsync(12, 7, SisTriggers.Manual);
        Assert.Equal("Failed", outcome.Status);
        Assert.StartsWith("The HRMS could not record this send in its log, so nothing was sent to SIS.", outcome.Message);
        Assert.Empty(world.Sis.ImportCalls);

        // a 403 on the import: the row is finished as Refused with SIS's answer
        var refused = new World();
        refused.Sis.Import = (dry, rows) => (HttpStatusCode.Forbidden, """{"title":"Forbidden","status":403,"detail":"You do not have permission to do this (requires Expenses.Post)."}""");
        Assert.Equal("Failed", (await refused.Service().PostAsync(12, 7, SisTriggers.Manual)).Status);
        var row = Assert.Single(refused.Sends.Rows);
        Assert.Equal(("Refused", (int?)403), (row.Outcome, row.HttpStatus));
        Assert.Contains("requires Expenses.Post", row.ResponseJson);
    }

    [Fact]
    public async Task Check_with_SIS_changes_no_attempt_and_answers_each_row_with_SIS_s_words()
    {
        var world = new World();
        world.Sis.Import = (dry, rows) => (HttpStatusCode.OK,
            Answer(dry, rows, no => no == 1 ? Errors("reference", "The reference HRMS-RUN-12-202611-4 is already on expense EXP-2026-00001 of the same branch on 30 Nov 2026: this payroll or file was already sent.") : null));

        var result = await world.Service().CheckAsync(12, 7);

        Assert.NotNull(result);
        Assert.Equal(SisCheckVerdicts.Refused, result!.Verdict);
        Assert.Equal("SIS would refuse 1 of 2 rows. Nothing was saved. See each row.", result.Message);
        Assert.Empty(world.Starts);                                       // no attempt claimed
        Assert.Empty(world.Finishes);
        Assert.Equal(["dry"], world.Sis.ImportCalls);
        var log = Assert.Single(world.Sends.Rows);
        Assert.Equal(("PayrollCheck", true, (int?)12, (int?)null, (int?)7), (log.Kind, log.DryRun, log.RunId, log.PostingId, log.UserId));
        Assert.Equal(log.SendId, result.SendId);
        var first = result.Rows.Single(r => r.RowNo == 1);
        Assert.Equal("error", first.SisAction);
        Assert.Equal("reference", Assert.Single(first.SisErrors).Field);
        Assert.Equal("add", result.Rows.Single(r => r.RowNo == 2).SisAction);
        Assert.Equal("2026-11-30", result.ExpenseDate);

        var ok = new World();
        var fine = await ok.Service().CheckAsync(12, null);
        Assert.Equal((SisCheckVerdicts.Ok, "SIS checked 2 rows and would take them all (nothing was saved)."), (fine!.Verdict, fine.Message));

        // SIS already holds the run's expenses (the HRMS search): a send would mark it posted and send nothing
        var held = new World();
        held.Sis.Existing.AddRange([
            new SisExpenseRow { Id = 41, Number = "EXP-2026-00012", Status = "Posted", Amount = 4444.84m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-4" },
            new SisExpenseRow { Id = 42, Number = "EXP-2026-00013", Status = "Posted", Amount = 1837.50m, CurrencyCode = "USD", Reference = "HRMS-RUN-12-202611-3" }]);
        var already = await held.Service().CheckAsync(12, null);
        Assert.Equal(SisCheckVerdicts.AlreadyInSis, already!.Verdict);
        Assert.Equal("SIS already holds this run's expenses (EXP-2026-00012, EXP-2026-00013). A send would mark the run posted and send nothing again.", already.Message);
        Assert.Equal(2, already.FoundInSis.Count);
        held.Sis.Existing.RemoveAt(1);
        var other = await held.Service().CheckAsync(12, null);
        Assert.Equal(SisCheckVerdicts.Refused, other!.Verdict);
        Assert.StartsWith("SIS already has expenses with this run's reference (EXP-2026-00012: 4,444.84 USD) that do not match this run (6,282.34 USD).", other.Message);

        var notReady = new World();
        notReady.Costs.Add(new SisBranchCost { BranchId = 9, BranchName = "Jbeil", EmployeeCount = 1, TotalUsd = 10m });
        var stopped = await notReady.Service().CheckAsync(12, null);
        Assert.Equal((SisCheckVerdicts.NotReady, "Match the branch Jbeil with SIS first."), (stopped!.Verdict, stopped.Message));
        Assert.Empty(notReady.Sends.Rows);
        Assert.Null(await notReady.Service().CheckAsync(99, null));
    }

    /* ---- the sweep ----------------------------------------------------------------------------------------- */

    [Fact]
    public async Task The_sweep_posts_only_the_runs_the_database_says_are_due_and_skips_what_the_queue_holds()
    {
        var world = new World();
        // sis.usp_PayrollSweep_GetDue answers only approved runs with no attempt, approved after script 133 first ran
        world.Sends.Due.AddRange([new SisSweepDue { PayrollRunId = 12, ApprovedByUserId = 3 }, new SisSweepDue { PayrollRunId = 13, ApprovedByUserId = 3 }]);
        world.Queue.Enqueue(13, 3);                                       // the approval's own posting is about to run

        var started = await world.Service().SweepAsync();

        Assert.Equal(1, started);
        Assert.Equal([12], world.Starts);
        Assert.Equal("Posted", world.Finishes.Single().Status);
        Assert.All(world.Sends.Rows, r => Assert.Null(r.UserId));         // automatic: no person pressed (the attempt keeps the approver)

        // a run that cannot be posted is recorded in the send log (never only a log line)
        var broken = new World();
        broken.Sends.Due.Add(new SisSweepDue { PayrollRunId = 12 });
        broken.Repo.Setup(r => r.GetCostsAsync(12)).ThrowsAsync(new TimeoutException("db"));
        Assert.Equal(0, await broken.Service().SweepAsync());
        var error = Assert.Single(broken.Sends.Rows);
        Assert.Equal(("Error", (int?)12), (error.Outcome, error.RunId));
        Assert.Contains("TimeoutException", error.Message);
    }

    /* ---- branches matched with SIS ------------------------------------------------------------------------- */

    [Fact]
    public void Branches_are_proposed_by_name_or_code_ignoring_case_and_spaces_and_the_missing_ones_listed()
    {
        var sis = new List<SisBranchFull>
        {
            new() { Id = 3, Code = "HO", Name = "Head office", IsHeadOffice = true },
            new() { Id = 4, Code = "HAMRA", Name = "Hamra" },
            new() { Id = 1, Code = "MAIN", Name = "Main branch" },
            new() { Id = 5, Code = "VERDUN", Name = "Verdun", IsActive = false },
            new() { Id = 6, Code = "TWIN", Name = "Twin" }, new() { Id = 7, Code = "TWIN2", Name = "twin" },
        };
        Assert.Equal((4, "name"), (SisBranchMatching.Propose("  hamra ", sis)!.SisBranchId, SisBranchMatching.Propose("hamra", sis)!.By));
        Assert.Equal((1, "name"), (SisBranchMatching.Propose("MainBranch", sis)!.SisBranchId, "name"));
        Assert.Equal((3, "code"), (SisBranchMatching.Propose("h o", sis)!.SisBranchId, SisBranchMatching.Propose("h o", sis)!.By));
        Assert.Null(SisBranchMatching.Propose("Verdun", sis));            // inactive in SIS: never proposed
        Assert.Null(SisBranchMatching.Propose("Twin", sis));              // two SIS branches: the owner chooses
        Assert.Null(SisBranchMatching.Propose("Jbeil", sis));

        var hrms = new List<SisBranchMatchRow>
        {
            new() { BranchId = 1, BranchName = "Hamra", SisBranchId = null },
            new() { BranchId = 2, BranchName = "Achrafieh", SisBranchId = 6 },
        };
        // MAIN and the second twin are missing; Hamra exists by name, Twin is matched, the head office and Verdun never come
        Assert.Equal([1, 7], SisBranchMatching.Missing(sis, hrms).Select(b => b.Id).ToList());
    }

    [Fact]
    public async Task Branches_without_Branches_View_fall_back_to_the_SIS_user_s_own_and_bring_creates_and_matches_the_missing()
    {
        var world = new World();
        var branches = new Mock<IBranchService>();
        branches.Setup(b => b.CreateAsync(It.IsAny<string>())).ReturnsAsync(55);
        var service = new SisBranchesService(world.Sends, world.Reader(), new Factory(world.Sis), branches.Object);

        var view = await service.GetAsync();
        Assert.Equal("branches", view.SisSource);
        Assert.Equal([1], view.MissingInHrms.Select(m => m.Id).ToList());   // Main branch (Hamra and the head office are matched)
        Assert.Contains(view.SisBranches, b => b.Id == 5 && !b.IsActive);   // inactive SIS branches are shown
        Assert.Equal([1], view.SisBranches.Single(b => b.Id == 4).MatchedBranchIds);
        Assert.True(view.HrmsBranches.Single(h => h.BranchId == 2).Match!.IsHeadOffice);

        var brought = await service.BringAsync(3);
        Assert.Equal("Created 1 HRMS branch from SIS and matched it: Main branch.", brought.Message);
        branches.Verify(b => b.CreateAsync("Main branch"), Times.Once);
        var (json, setNoBranch, _) = Assert.Single(world.Sends.MapSaves);
        Assert.False(setNoBranch);                                          // "Employees with no branch go to" is left as it is
        var saved = JsonDocument.Parse(json).RootElement.EnumerateArray().ToList();
        Assert.Equal([1, 2, 55], saved.Select(m => m.GetProperty("branchId").GetInt32()).OrderBy(i => i).ToList());
        Assert.Equal("MAIN", saved.Single(m => m.GetProperty("branchId").GetInt32() == 55).GetProperty("sisBranchCode").GetString());

        world.Sis.Branches = (HttpStatusCode.Forbidden, """{"status":403,"detail":"You do not have permission to do this (requires Branches.View or Users.View)."}""");
        var fallback = await service.GetAsync();
        Assert.Equal(("lookups", SisBranchesService.LookupsNote), (fallback.SisSource, fallback.SisNote));
        Assert.Equal([3, 4], fallback.SisBranches.Select(b => b.Id).OrderBy(i => i).ToList());
        Assert.DoesNotContain(world.Sis.Sent, s => s.Method == "POST" && s.Path == "/api/expenses/import");   // reading branches posts nothing
    }

    [Fact]
    public async Task Saving_the_matches_checks_them_and_says_where_employees_with_no_branch_go()
    {
        var world = new World();
        var service = new SisBranchesService(world.Sends, world.Reader(), new Factory(world.Sis), new Mock<IBranchService>().Object);

        var twice = await Assert.ThrowsAsync<WorkflowException>(() => service.SaveAsync(new SisBranchesSaveRequest
        {
            Items = [new() { BranchId = 1, SisBranchId = 4 }, new() { BranchId = 1, SisBranchId = 3 }],
        }, 3));
        Assert.Equal((400, "Each HRMS branch can be matched with one SIS branch only."), (twice.StatusCode, twice.Message));

        var result = await service.SaveAsync(new SisBranchesSaveRequest
        {
            Items = [new() { BranchId = 1, SisBranchId = 4, SisBranchCode = "HAMRA", SisBranchName = "Hamra" }, new() { BranchId = 2, SisBranchId = null }],
            NoBranch = new() { SisBranchId = 3, SisBranchCode = "HO", SisBranchName = "Head office", IsHeadOffice = true },
        }, 3);
        Assert.Equal("Saved: 1 HRMS branch is matched with SIS. Employees with no branch go to Head office.", result.Message);
        var (json, setNoBranch, noBranch) = Assert.Single(world.Sends.MapSaves);
        Assert.True(setNoBranch);
        Assert.Equal(("HO", true), (noBranch!.SisBranchCode, noBranch.IsHeadOffice));
        Assert.Single(JsonDocument.Parse(json).RootElement.EnumerateArray());
    }
}
