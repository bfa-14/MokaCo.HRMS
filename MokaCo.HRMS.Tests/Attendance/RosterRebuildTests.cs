using System.Reflection;
using System.Text.Json;
using Dapper;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Routing;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Logging;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Attendance;

/// <summary>
/// Script 125, rebuild a past month's roster from attendance, through the API: the service checks the request's
/// shape (a month, the preview's fingerprint, one choice per day), sends the choices as the procedure reads them,
/// keeps the procedures' sentences with the right status, and never turns a saved rebuild into an error when working
/// the days out again fails afterwards ("Try again" and the nightly net finish it); the controller has its routes and
/// permission and tells the live screens only after a commit or a finish. Against a real database (skipped without one): the procedures bind, map and refuse by sentence,
/// writing nothing; the permission is on the Role permissions page and granted to Owner and Admin.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class RosterRebuildTests
{
    private const int Caller = 31;

    private static object? Field(object? value, string name) => value?.GetType().GetProperty(name)?.GetValue(value);

    private sealed class ListLogger<T> : ILogger<T>
    {
        public List<(LogLevel Level, string Text)> Lines { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
            => Lines.Add((logLevel, formatter(state, exception)));
    }

    private static RosterRebuildCommitted Committed(int id = 7) => new()
    {
        RebuildId = id, MonthDate = new DateTime(2026, 11, 1), FromDate = new DateTime(2026, 11, 1), ToDate = new DateTime(2026, 11, 30),
        DaysChanged = 41, DaysChosen = 2, BranchesApproved = 1, Branches = 1, ExcuseLateEarly = true,
    };

    private static RosterRebuildCommitRequest Request(params RosterRebuildChoice[] choices) => new()
    {
        Month = "2026-11", BranchId = 3, PlanHash = "ABC123", Choices = [.. choices], ExcuseLateEarly = true,
    };

    /* ---- the month ---- */

    [Theory]
    [InlineData("2026-11", 2026, 11)]
    [InlineData("2027-01", 2027, 1)]
    public void A_month_is_its_first_day(string text, int year, int month)
        => Assert.Equal(new DateTime(year, month, 1), RosterRebuildService.ParseMonth(text));

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("2026-13")]
    [InlineData("2026-1")]
    [InlineData("11-2026")]
    [InlineData("2026-11-01")]
    [InlineData("November")]
    public void Anything_else_is_not_a_month(string? text) => Assert.Null(RosterRebuildService.ParseMonth(text));

    [Fact]
    public async Task A_preview_of_a_bad_month_is_refused_before_the_database()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);

        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            new RosterRebuildService(repo.Object).PreviewAsync(new RosterRebuildPreviewRequest { Month = "Nov" }, Caller));

        Assert.Equal(400, ex.StatusCode);
        Assert.Equal(RosterRebuildService.BadMonth, ex.Message);
    }

    [Fact]
    public async Task The_preview_reads_the_month_for_the_branch_or_every_branch_and_the_caller()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        var one = new RosterRebuildPreview { Summary = new RosterRebuildSummary { PlanHash = "H1" } };
        var all = new RosterRebuildPreview { Summary = new RosterRebuildSummary { PlanHash = "H2" } };
        repo.Setup(r => r.PreviewAsync(new DateTime(2026, 11, 1), 3, Caller)).ReturnsAsync(one);
        repo.Setup(r => r.PreviewAsync(new DateTime(2026, 11, 1), null, Caller)).ReturnsAsync(all);
        var service = new RosterRebuildService(repo.Object);

        Assert.Same(one, await service.PreviewAsync(new RosterRebuildPreviewRequest { Month = "2026-11", BranchId = 3 }, Caller));
        Assert.Same(all, await service.PreviewAsync(new RosterRebuildPreviewRequest { Month = "2026-11" }, Caller));
    }

    /* ---- the commit's request ---- */

    [Fact]
    public async Task A_commit_without_the_previews_fingerprint_is_refused()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        var request = Request();
        request.PlanHash = " ";

        var ex = await Assert.ThrowsAsync<WorkflowException>(() => new RosterRebuildService(repo.Object).CommitAsync(request, Caller));

        Assert.Equal(400, ex.StatusCode);
        Assert.Equal(RosterRebuildService.NoPreview, ex.Message);
    }

    [Fact]
    public async Task The_same_day_chosen_twice_or_a_working_day_without_a_shift_is_refused()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        var service = new RosterRebuildService(repo.Object);
        var day = new DateTime(2026, 11, 5);

        var twice = await Assert.ThrowsAsync<WorkflowException>(() => service.CommitAsync(Request(
            new RosterRebuildChoice { EmployeeId = 4, WorkDate = day, ShiftId = 1 },
            new RosterRebuildChoice { EmployeeId = 4, WorkDate = day.AddHours(3), IsRestDay = true }), Caller));
        var noShift = await Assert.ThrowsAsync<WorkflowException>(() => service.CommitAsync(Request(
            new RosterRebuildChoice { EmployeeId = 4, WorkDate = day, ShiftId = null, IsRestDay = false }), Caller));

        Assert.Equal((400, RosterRebuildService.ChosenTwice), (twice.StatusCode, twice.Message));
        Assert.Equal((400, RosterRebuildService.ShiftOrRest), (noShift.StatusCode, noShift.Message));
    }

    [Fact]
    public void The_choices_go_as_the_procedure_reads_them_and_a_rest_day_carries_no_shift()
    {
        var json = RosterRebuildRepository.ChoicesJson([
            new RosterRebuildChoice { EmployeeId = 4, WorkDate = new DateTime(2026, 11, 5, 13, 0, 0), ShiftId = 2 },
            new RosterRebuildChoice { EmployeeId = 9, WorkDate = new DateTime(2026, 11, 6), ShiftId = 2, IsRestDay = true },
        ]);

        using var doc = JsonDocument.Parse(json!);
        var rows = doc.RootElement.EnumerateArray().ToList();
        Assert.Equal(2, rows.Count);
        Assert.Equal(4, rows[0].GetProperty("employeeId").GetInt32());
        Assert.Equal("2026-11-05", rows[0].GetProperty("workDate").GetString());
        Assert.Equal(2, rows[0].GetProperty("shiftId").GetInt32());
        Assert.False(rows[0].GetProperty("isRestDay").GetBoolean());
        Assert.Equal(JsonValueKind.Null, rows[1].GetProperty("shiftId").ValueKind);
        Assert.True(rows[1].GetProperty("isRestDay").GetBoolean());
        Assert.Null(RosterRebuildRepository.ChoicesJson([]));
        Assert.Null(RosterRebuildRepository.ChoicesJson(null));
    }

    /* ---- the commit, then the finish ---- */

    [Fact]
    public async Task The_commit_sends_the_plan_and_choices_then_finishes_and_says_what_it_did()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        string? sentJson = null;
        var order = new List<string>();
        repo.Setup(r => r.CommitAsync(new DateTime(2026, 11, 1), 3, "ABC123", It.IsAny<string?>(), true, Caller))
            .Callback<DateTime, int?, string, string?, bool, int?>((_, _, _, json, _, _) => { sentJson = json; order.Add("commit"); })
            .ReturnsAsync(Committed());
        repo.Setup(r => r.FinishAsync(7, Caller)).Callback(() => order.Add("finish"))
            .ReturnsAsync(new RosterRebuildFinished { RebuildId = 7, DaysRederived = 870, AnomaliesExcused = 55, LateEarlyLeft = 0, MissingPunchesLeft = 6, DaysToCheck = 0 });

        var result = await new RosterRebuildService(repo.Object).CommitAsync(
            Request(new RosterRebuildChoice { EmployeeId = 4, WorkDate = new DateTime(2026, 11, 5), IsRestDay = true }), Caller);

        Assert.Equal(["commit", "finish"], order);
        Assert.Contains("\"workDate\":\"2026-11-05\"", sentJson);
        Assert.True(result.Finished);
        Assert.Equal((7, 41, 2, 1), (result.RebuildId, result.DaysChanged, result.DaysChosen, result.BranchesApproved));
        Assert.Equal((870, 55, 0, 6), (result.DaysRederived, result.AnomaliesExcused, result.LateEarlyLeft, result.MissingPunchesLeft));
        Assert.Equal(0, result.DaysToCheck);
        Assert.Equal((new DateTime(2026, 11, 1), new DateTime(2026, 11, 30)), (result.FromDate, result.ToDate));
    }

    [Fact]
    public async Task A_finish_that_fails_after_the_commit_is_not_an_error_it_is_left_to_the_night()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.CommitAsync(It.IsAny<DateTime>(), 3, "ABC123", null, true, Caller)).ReturnsAsync(Committed(12));
        repo.Setup(r => r.FinishAsync(12, Caller)).ThrowsAsync(new TimeoutException("too slow"));
        var log = new ListLogger<RosterRebuildService>();

        var result = await new RosterRebuildService(repo.Object, log).CommitAsync(Request(), Caller);

        Assert.False(result.Finished);
        Assert.Equal(12, result.RebuildId);
        Assert.Equal(41, result.DaysChanged);
        Assert.Contains(log.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains("12") && l.Text.Contains("nightly"));
        // The page needs the run's id to offer "Try again", and the excuse option to say plainly that nothing was excused.
        Assert.True(result.ExcuseLateEarly);
        Assert.Null(result.DaysToCheck);
    }

    [Fact]
    public async Task The_days_to_check_are_named_after_the_commit_and_only_read_when_there_are_some()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.CommitAsync(It.IsAny<DateTime>(), 3, "ABC123", null, true, Caller)).ReturnsAsync(Committed(7));
        repo.Setup(r => r.FinishAsync(7, Caller)).ReturnsAsync(new RosterRebuildFinished { RebuildId = 7, DaysToCheck = 2 });
        repo.Setup(r => r.GetDaysToCheckAsync(7, Caller)).ReturnsAsync([
            new RosterRebuildDayToCheck { EmployeeId = 4, FullName = "Lina Saad", WorkDate = new DateTime(2026, 11, 10), PlanPunches = 1, SavedPunches = 2 },
            new RosterRebuildDayToCheck { EmployeeId = 4, FullName = "Lina Saad", WorkDate = new DateTime(2026, 11, 11), PlanPunches = 3, SavedPunches = 2 },
        ]);
        var service = new RosterRebuildService(repo.Object);

        var result = await service.CommitAsync(Request(), Caller);

        Assert.Equal(2, result.DaysToCheck);
        Assert.Equal([new DateTime(2026, 11, 10), new DateTime(2026, 11, 11)], result.DaysToCheckList.Select(d => d.WorkDate));

        // None to check: nothing more is read.
        repo.Setup(r => r.FinishAsync(8, Caller)).ReturnsAsync(new RosterRebuildFinished { RebuildId = 8, DaysToCheck = 0 });
        var none = await service.FinishAsync(8, Caller);
        Assert.Empty(none.DaysToCheckList);
        repo.Verify(r => r.GetDaysToCheckAsync(8, It.IsAny<int?>()), Times.Never);
    }

    [Fact]
    public async Task Days_to_check_that_cannot_be_read_leave_the_count_and_never_fail_the_action()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.CommitAsync(It.IsAny<DateTime>(), 3, "ABC123", null, true, Caller)).ReturnsAsync(Committed(7));
        repo.Setup(r => r.FinishAsync(7, Caller)).ReturnsAsync(new RosterRebuildFinished { RebuildId = 7, DaysToCheck = 3 });
        repo.Setup(r => r.GetDaysToCheckAsync(7, Caller)).ThrowsAsync(new TimeoutException("slow"));
        var log = new ListLogger<RosterRebuildService>();

        var result = await new RosterRebuildService(repo.Object, log).CommitAsync(Request(), Caller);

        Assert.True(result.Finished);
        Assert.Equal(3, result.DaysToCheck);
        Assert.Empty(result.DaysToCheckList);
        Assert.Contains(log.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains("7"));
    }

    /* ---- "Try again" and the nightly net ---- */

    [Fact]
    public async Task Try_again_finishes_the_run_and_answers_with_it_as_it_now_stands()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.FinishAsync(12, Caller)).ReturnsAsync(new RosterRebuildFinished
        {
            RebuildId = 12, MonthDate = new DateTime(2026, 11, 1), FromDate = new DateTime(2026, 11, 1), ToDate = new DateTime(2026, 11, 30),
            DaysChanged = 41, DaysChosen = 2, BranchesApproved = 3, Branches = 3, ExcuseLateEarly = true,
            DaysRederived = 0, AnomaliesExcused = 55, LateEarlyLeft = 0, MissingPunchesLeft = 6, DaysToCheck = 1,
        });
        repo.Setup(r => r.GetDaysToCheckAsync(12, Caller)).ReturnsAsync([
            new RosterRebuildDayToCheck { EmployeeId = 4, FullName = "Lina Saad", BranchId = 3, WorkDate = new DateTime(2026, 11, 10), PlanPunches = 1, SavedPunches = 2 },
        ]);

        var result = await new RosterRebuildService(repo.Object).FinishAsync(12, Caller);

        Assert.True(result.Finished);
        var named = Assert.Single(result.DaysToCheckList);
        Assert.Equal(("Lina Saad", new DateTime(2026, 11, 10), 1, 2), (named.FullName, named.WorkDate, named.PlanPunches, named.SavedPunches));
        Assert.Equal((12, 41, 2, 3, 3, true), (result.RebuildId, result.DaysChanged, result.DaysChosen, result.BranchesApproved, result.Branches, result.ExcuseLateEarly));
        Assert.Equal((55, 0, 6, 1), (result.AnomaliesExcused, result.LateEarlyLeft, result.MissingPunchesLeft, result.DaysToCheck));
        Assert.Equal(new DateTime(2026, 11, 30), result.ToDate);
    }

    [Fact]
    public async Task Try_again_on_an_unknown_run_is_a_404_with_its_sentence()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.FinishAsync(99, Caller)).ThrowsAsync(WorkflowSqlErrors.MapMessage(RosterRebuildService.NotFound));

        var unknown = await Assert.ThrowsAsync<WorkflowException>(() => new RosterRebuildService(repo.Object).FinishAsync(99, Caller));
        var zero = await Assert.ThrowsAsync<WorkflowException>(() => new RosterRebuildService(repo.Object).FinishAsync(0, Caller));

        Assert.Equal((404, RosterRebuildService.NotFound), (unknown.StatusCode, unknown.Message));
        Assert.Equal(404, zero.StatusCode);
        repo.Verify(r => r.FinishAsync(0, It.IsAny<int?>()), Times.Never);
    }

    [Fact]
    public async Task The_nightly_net_is_the_repositorys_answer()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.FinishPendingAsync()).ReturnsAsync(new RosterRebuildPendingResult { RunsFinished = 2, RunsFailed = 1, FirstError = "#9: x" });

        var night = await new RosterRebuildService(repo.Object).FinishPendingAsync();

        Assert.Equal((2, 1, "#9: x"), (night.RunsFinished, night.RunsFailed, night.FirstError));
    }

    [Fact]
    public void The_nightly_job_is_given_the_rebuilds_to_finish()
    {
        var ctor = Assert.Single(typeof(MokaCo.HRMS.Api.Jobs.NightlyAttendanceJob).GetConstructors());
        Assert.Contains(ctor.GetParameters(), p => p.ParameterType == typeof(IRosterRebuildService));
    }

    [Theory]
    [InlineData("The roster or the attendance changed since the preview was opened. Open the preview again.", 409)]
    [InlineData("The roster of Hamra for November 2026 is waiting for approval (request #88). Withdraw that request, then rebuild.", 409)]
    [InlineData("Somebody is submitting or rebuilding this roster right now. Try again in a moment.", 409)]
    [InlineData("You do not have the permission to rebuild a roster from attendance.", 403)]
    [InlineData("You can only plan rosters for the branches you manage.", 403)]
    [InlineData("That roster rebuild was not found.", 404)]
    [InlineData("A shift can only be chosen for a day the preview asks to confirm.", 400)]
    [InlineData("Choose an active shift or a rest day for each day to confirm.", 400)]
    [InlineData("Choose a month that has started: only days up to yesterday can be rebuilt from attendance.", 400)]
    [InlineData("Nobody worked in that branch that month: there is nothing to rebuild.", 400)]
    [InlineData("Branch not found.", 400)]
    public void Each_refusal_gets_its_status(string message, int status) => Assert.Equal(status, RosterRebuildService.RefusalStatus(message));

    [Fact]
    public async Task A_refused_commit_keeps_its_sentence_with_its_status_and_finishes_nothing()
    {
        const string moved = "The roster or the attendance changed since the preview was opened. Open the preview again.";
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.CommitAsync(It.IsAny<DateTime>(), 3, "ABC123", null, true, Caller))
            .ThrowsAsync(WorkflowSqlErrors.MapMessage(moved));     // what MapAsync would make of the SqlException: a 400

        var ex = await Assert.ThrowsAsync<WorkflowException>(() => new RosterRebuildService(repo.Object).CommitAsync(Request(), Caller));

        // The general rules read it as a 400; the rebuild's own rule makes it the conflict it is, the sentence intact.
        Assert.Equal(409, ex.StatusCode);
        Assert.Equal(moved, ex.Message);
        repo.Verify(r => r.FinishAsync(It.IsAny<int>(), It.IsAny<int?>()), Times.Never);
    }

    [Fact]
    public async Task Before_the_script_is_applied_the_answer_is_a_plain_503_and_the_log_names_the_file()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        repo.Setup(r => r.PreviewAsync(It.IsAny<DateTime>(), It.IsAny<int?>(), Caller))
            .ThrowsAsync(new MissingScriptException(Scripts.RosterRebuild125, "attendance.usp_RosterRebuild_Preview", MissingScriptException.ProcedureNotFound));
        var log = new ListLogger<RosterRebuildService>();

        var ex = await Assert.ThrowsAsync<WorkflowException>(() =>
            new RosterRebuildService(repo.Object, log).PreviewAsync(new RosterRebuildPreviewRequest { Month = "2026-11" }, Caller));

        Assert.Equal(503, ex.StatusCode);
        Assert.Equal(RosterRebuildService.NotAvailable, ex.Message);
        foreach (var jargon in new[] { "docs/", ".sql", "125", "script", "procedure" })
            Assert.DoesNotContain(jargon, RosterRebuildService.NotAvailable, StringComparison.OrdinalIgnoreCase);
        Assert.Contains(log.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains(Scripts.RosterRebuild125));
    }

    /* ---- the controller ---- */

    [Theory]
    [InlineData(nameof(RosterRebuildController.Preview), "preview")]
    [InlineData(nameof(RosterRebuildController.Commit), "commit")]
    [InlineData(nameof(RosterRebuildController.Finish), "{id:int}/finish")]
    public void Every_call_is_a_post_under_the_roster_and_needs_the_rebuild_permission(string action, string template)
    {
        var type = typeof(RosterRebuildController);
        Assert.Equal("api/roster/rebuild", type.GetCustomAttribute<RouteAttribute>()?.Template);
        var method = type.GetMethod(action)!;
        var http = Assert.Single(method.GetCustomAttributes<HttpMethodAttribute>());
        Assert.Equal("POST", Assert.Single(http.HttpMethods));
        Assert.Equal(template, http.Template);
        var permission = Assert.Single(method.GetCustomAttributes<HasPermissionAttribute>());
        Assert.Equal("ROSTER_REBUILD", permission.Policy!.Substring(HasPermissionAttribute.Prefix.Length));
    }

    private static (RosterRebuildController Controller, Mock<IRosterRebuildService> Service, Mock<ILiveNotifier> Live) Build()
    {
        var service = new Mock<IRosterRebuildService>(MockBehavior.Strict);
        var live = new Mock<ILiveNotifier>(MockBehavior.Strict);
        return (new RosterRebuildController(service.Object, live.Object) { ControllerContext = TestPrincipal.For(userId: Caller) }, service, live);
    }

    [Fact]
    public async Task A_preview_answers_for_the_caller_and_tells_no_live_screen()
    {
        var (controller, service, live) = Build();
        var request = new RosterRebuildPreviewRequest { Month = "2026-11", BranchId = 3 };
        var preview = new RosterRebuildPreview();
        service.Setup(s => s.PreviewAsync(request, Caller)).ReturnsAsync(preview);

        Assert.Same(preview, Assert.IsType<OkObjectResult>(await controller.Preview(request)).Value);
        live.VerifyNoOtherCalls();
    }

    [Fact]
    public async Task A_commit_tells_the_attendance_screens_and_the_dashboard()
    {
        var (controller, service, live) = Build();
        var request = Request();
        var result = new RosterRebuildResult { RebuildId = 7, Finished = true };
        service.Setup(s => s.CommitAsync(request, Caller)).ReturnsAsync(result);
        live.Setup(l => l.NotifyAsync(It.IsAny<string[]>())).Returns(Task.CompletedTask);

        Assert.Same(result, Assert.IsType<OkObjectResult>(await controller.Commit(request)).Value);
        live.Verify(l => l.NotifyAsync(It.Is<string[]>(a => a.SequenceEqual(new[] { "attendance", "dashboard" }))), Times.Once);
    }

    [Fact]
    public async Task Try_again_tells_the_attendance_screens_and_a_refusal_tells_nobody()
    {
        var (controller, service, live) = Build();
        var result = new RosterRebuildResult { RebuildId = 12, Finished = true };
        service.Setup(s => s.FinishAsync(12, Caller)).ReturnsAsync(result);
        service.Setup(s => s.FinishAsync(13, Caller)).ThrowsAsync(new WorkflowException(404, RosterRebuildService.NotFound));
        live.Setup(l => l.NotifyAsync(It.IsAny<string[]>())).Returns(Task.CompletedTask);

        Assert.Same(result, Assert.IsType<OkObjectResult>(await controller.Finish(12)).Value);
        var refused = Assert.IsAssignableFrom<ObjectResult>(await controller.Finish(13));

        Assert.Equal(404, refused.StatusCode);
        Assert.Equal(RosterRebuildService.NotFound, Field(refused.Value, "error"));
        live.Verify(l => l.NotifyAsync(It.IsAny<string[]>()), Times.Once);
    }

    [Fact]
    public async Task A_refusal_keeps_its_status_and_sentence_and_tells_nobody()
    {
        var (controller, service, live) = Build();
        const string open = "The roster of Hamra for November 2026 is waiting for approval (request #88). Withdraw that request, then rebuild.";
        service.Setup(s => s.CommitAsync(It.IsAny<RosterRebuildCommitRequest>(), Caller)).ThrowsAsync(new WorkflowException(409, open));

        var answer = Assert.IsAssignableFrom<ObjectResult>(await controller.Commit(Request()));

        Assert.Equal(409, answer.StatusCode);
        Assert.Equal(open, Field(answer.Value, "error"));
        live.VerifyNoOtherCalls();
    }

    /* ---- against the database (script 125 applied), skipped without one: nothing is written ---- */

    private static RosterRebuildRepository Repo() => new(new SqlConnectionFactory(DbFactAttribute.ConnectionString));

    private static async Task<List<string>> ColumnsOf(string procedure)
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        return (await db.QueryAsync<string>(
            "SELECT name FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(@p), 0) ORDER BY column_ordinal",
            new { p = procedure })).ToList();
    }

    [DbFact]
    public async Task The_commit_and_the_finish_map_into_their_models_inside_a_transaction_rolled_back()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)", transaction: tx);
        var month = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
        // A branch of its own with one person and no punch: every day of the month becomes a rest day.
        var branch = await db.QuerySingleAsync<int>(
            "INSERT INTO hr.BRANCH (Name, IsActive) OUTPUT INSERTED.BranchId VALUES (N'QA3 Rebuild Api', 1);", transaction: tx);
        await db.ExecuteAsync(
            """
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
            SELECT @branch, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT), (SELECT TOP 1 PositionId FROM hr.[POSITION]), N'QA3 Rebuild Api E', '2020-01-01';
            """, new { branch }, tx);
        var hash = await db.QuerySingleAsync<string>(
            "SELECT TOP 1 PlanHash FROM attendance.fn_RosterRebuild_Plan(@month, @branch, NULL)", new { month, branch }, tx);

        var committed = await db.QuerySingleAsync<RosterRebuildCommitted>("attendance.usp_RosterRebuild_Commit",
            new { MonthDate = month, BranchId = branch, PlanHash = hash, ChoicesJson = (string?)null, ExcuseLateEarly = true, CallerUserId = (int?)null },
            tx, commandType: System.Data.CommandType.StoredProcedure);
        // The finish RUNS decide-all (trap 14), whose result set comes first: the repository reads the LAST one.
        RosterRebuildFinished? finished;
        using (var grid = await db.QueryMultipleAsync("attendance.usp_RosterRebuild_Finish",
                   new { RebuildId = committed.RebuildId, CallerUserId = (int?)null }, tx, commandTimeout: 300,
                   commandType: System.Data.CommandType.StoredProcedure))
            finished = await RosterRebuildRepository.LastRowAsync<RosterRebuildFinished>(grid);
        Assert.NotNull(finished);

        var days = DateTime.DaysInMonth(month.Year, month.Month);
        Assert.True(committed.RebuildId > 0);
        Assert.Equal((month, month, month.AddDays(days - 1)), (committed.MonthDate, committed.FromDate, committed.ToDate));
        Assert.Equal((days, 0, 1, 1, true), (committed.DaysChanged, committed.DaysChosen, committed.BranchesApproved, committed.Branches, committed.ExcuseLateEarly));
        Assert.Equal(committed.RebuildId, finished.RebuildId);
        Assert.Equal(days, finished.DaysRederived);
        Assert.Equal((0, 0, 0), (finished.AnomaliesExcused, finished.LateEarlyLeft, finished.MissingPunchesLeft));
        Assert.Equal((month, days, 1, 1, true, 0), (finished.MonthDate, finished.DaysChanged, finished.BranchesApproved, finished.Branches,
                                                   finished.ExcuseLateEarly, finished.DaysToCheck));
        Assert.Equal("Approved", await db.QuerySingleAsync<string>(
            "SELECT [Status] FROM attendance.ROSTER_MONTH WHERE BranchId = @branch AND MonthDate = @month", new { branch, month }, tx));
        await tx.RollbackAsync();
    }

    [DbFact]
    public async Task Somebody_set_to_no_roster_is_never_in_the_preview_and_the_commit_rebuilds_the_others_inside_a_transaction_rolled_back()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)", transaction: tx);
        var month = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
        // A branch with one shift and two people who both punched on the 2nd; the owner is then set to "No salary,
        // attendance or roster" (script 124): his punches stay, and the roster trigger would refuse a row of his.
        var (branch, owner, worker) = await db.QuerySingleAsync<(int Branch, int Owner, int Worker)>(
            """
            DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
            DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
            INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Api Exempt', 1); DECLARE @B INT = SCOPE_IDENTITY();
            INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
            VALUES (N'QA3 Rebuild Api 08-16', '08:00', '16:00', NULL, 0, 0, 1); DECLARE @S INT = SCOPE_IDENTITY();
            INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @S, 1, 1);
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Rebuild Api Owner', '2020-01-01');
            DECLARE @O INT = SCOPE_IDENTITY();
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Rebuild Api Worker', '2020-01-01');
            DECLARE @W INT = SCOPE_IDENTITY();
            DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
            IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-API-X', @B); SET @Dev = SCOPE_IDENTITY(); END
            DECLARE @d2 DATETIME2 = DATEADD(DAY, 1, CAST(@Month AS DATETIME2));
            INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
            SELECT @Dev, CONCAT('QA3API', e.Id), e.Id, DATEADD(MINUTE, m.M, @d2), 0, 'Device', CONCAT('QA3-RB-API-', NEWID()), 0
            FROM (VALUES (@O), (@W)) e(Id) CROSS JOIN (VALUES (8 * 60), (16 * 60)) m(M);
            SELECT @B AS Branch, @O AS Owner, @W AS Worker;
            """, new { Month = month }, tx);
        await db.ExecuteAsync("hr.usp_Employee_SetExempt", new { EmployeeId = owner, IsExempt = true, CallerUserId = (int?)null, Note = "QA3 rebuild" },
            tx, commandType: System.Data.CommandType.StoredProcedure);

        RosterRebuildSummary summary;
        List<RosterRebuildEmployee> employees;
        List<RosterRebuildDay> days;
        using (var grid = await db.QueryMultipleAsync("attendance.usp_RosterRebuild_Preview",
                   new { MonthDate = month, BranchId = branch, CallerUserId = (int?)null }, tx, commandType: System.Data.CommandType.StoredProcedure))
        {
            summary = await grid.ReadSingleAsync<RosterRebuildSummary>();
            await grid.ReadAsync<RosterRebuildBranch>();
            employees = (await grid.ReadAsync<RosterRebuildEmployee>()).ToList();
            days = (await grid.ReadAsync<RosterRebuildDay>()).ToList();
            await grid.ReadAsync<RosterRebuildShift>();
        }

        var inMonth = DateTime.DaysInMonth(month.Year, month.Month);
        Assert.Equal(1, summary.Employees);
        Assert.Equal(worker, Assert.Single(employees).EmployeeId);
        Assert.Equal(1, employees[0].PunchedDays);      // the 2nd only (0 = no punch all month: flagged on the page)
        Assert.DoesNotContain(days, d => d.EmployeeId == owner);
        Assert.Equal(inMonth, days.Count);

        var committed = await db.QuerySingleAsync<RosterRebuildCommitted>("attendance.usp_RosterRebuild_Commit",
            new { MonthDate = month, BranchId = branch, PlanHash = summary.PlanHash, ChoicesJson = (string?)null, ExcuseLateEarly = false, CallerUserId = (int?)null },
            tx, commandType: System.Data.CommandType.StoredProcedure);

        Assert.Equal((inMonth, 1), (committed.DaysChanged, committed.BranchesApproved));
        Assert.Equal(0, await db.QuerySingleAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @owner", new { owner }, tx));
        Assert.Equal(inMonth, await db.QuerySingleAsync<int>("SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @worker", new { worker }, tx));
        Assert.Equal(1, await db.QuerySingleAsync<int>(
            "SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @worker AND IsRestDay = 0", new { worker }, tx));
        await tx.RollbackAsync();
    }

    [DbFact]
    public async Task The_1sts_punch_from_last_months_night_is_set_aside_and_named_in_the_preview_inside_a_transaction_rolled_back()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)", transaction: tx);
        var month = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
        /* a night worker whose last night of the month before is saved as a morning there, and who works the night of the
           1st too: 21:55 to 06:05 every night but the 4th */
        var (branch, night) = await db.QuerySingleAsync<(int, int)>(
            """
            UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
            INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Api First Night', 1);
            DECLARE @B INT = SCOPE_IDENTITY();
            INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 API Morning', '06:00', '14:00', NULL, 0, 0, 1);
            DECLARE @Mor INT = SCOPE_IDENTITY();
            INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive) VALUES (N'QA3 API Night', '22:00', '06:00', NULL, 1, 0, 1);
            DECLARE @Nig INT = SCOPE_IDENTITY();
            INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Nig, 1, 1);
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
            SELECT @B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT), (SELECT TOP 1 PositionId FROM hr.[POSITION]), N'QA3 Rebuild Api Night', '2020-01-01';
            DECLARE @J INT = SCOPE_IDENTITY();
            INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@J, @Mor, DATEADD(DAY, -1, @Month), 0);
            DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
            IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-API-N', @B); SET @Dev = SCOPE_IDENTITY(); END
            INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
            SELECT @Dev, 'QA3APIN', @J, x.T, 0, 'Device', CONCAT('QA3-RB-API-N-', NEWID()), 0
            FROM (VALUES (-1), (0), (1), (2), (4), (5), (6)) d(N)
            CROSS APPLY (VALUES (DATEADD(MINUTE, 21 * 60 + 55, CAST(DATEADD(DAY, d.N, @Month) AS DATETIME2))),
                                (DATEADD(MINUTE, 6 * 60 + 5, CAST(DATEADD(DAY, d.N + 1, @Month) AS DATETIME2)))) x(T);
            SELECT @B, @Nig;
            """, new { Month = month }, tx);

        List<RosterRebuildDay> days;
        using (var grid = await db.QueryMultipleAsync("attendance.usp_RosterRebuild_Preview",
                   new { MonthDate = month, BranchId = branch, CallerUserId = (int?)null }, tx, commandType: System.Data.CommandType.StoredProcedure))
        {
            await grid.ReadSingleAsync<RosterRebuildSummary>();
            await grid.ReadAsync<RosterRebuildBranch>();
            await grid.ReadAsync<RosterRebuildEmployee>();
            days = (await grid.ReadAsync<RosterRebuildDay>()).ToList();
            await grid.ReadAsync<RosterRebuildShift>();
        }

        var first = Assert.Single(days, d => d.WorkDate == month);
        Assert.Equal(("PrevNightOutWorked", true, night, 2), (first.Reason, first.NeedsConfirm, first.NewShiftId, first.PunchCount));
        Assert.Equal(month.AddHours(6).AddMinutes(5), first.PrevNightOutPunch);      // the 06:05 set aside, not counted
        Assert.Equal(month.AddHours(21).AddMinutes(55), first.FirstPunch);
        Assert.All(days.Where(d => d.WorkDate != month), d => Assert.Null(d.PrevNightOutPunch));
        Assert.DoesNotContain(days, d => d.Reason == "LongDay");                       // the nights after it were 16-hour days
        Assert.Equal(night, Assert.Single(days, d => d.WorkDate == month.AddDays(1)).NewShiftId);

        /* saved as proposed and worked out again: the 1st still holds the 06:05 (the day before is not a night), so it is
           the one day to check, named as the 1st with a punch set aside */
        var plan = await db.QuerySingleAsync<string>(
            "SELECT TOP 1 PlanHash FROM attendance.fn_RosterRebuild_Plan(@month, @branch, NULL)", new { month, branch }, tx);
        var committed = await db.QuerySingleAsync<RosterRebuildCommitted>("attendance.usp_RosterRebuild_Commit",
            new { MonthDate = month, BranchId = branch, PlanHash = plan, ChoicesJson = (string?)null, ExcuseLateEarly = true, CallerUserId = (int?)null },
            tx, commandType: System.Data.CommandType.StoredProcedure);
        await db.ExecuteAsync("attendance.usp_RosterRebuild_Finish", new { committed.RebuildId, CallerUserId = (int?)null, Quiet = true },
            tx, commandType: System.Data.CommandType.StoredProcedure, commandTimeout: 300);
        var named = (await db.QueryAsync<RosterRebuildDayToCheck>("attendance.usp_RosterRebuild_GetDaysToCheck",
            new { committed.RebuildId, CallerUserId = (int?)null }, tx, commandType: System.Data.CommandType.StoredProcedure)).ToList();

        var check = Assert.Single(named);
        Assert.Equal((month, 2, 3, true), (check.WorkDate, check.PlanPunches, check.SavedPunches, check.PrevNightOut));
        await tx.RollbackAsync();
    }

    [DbFact]
    public async Task The_nightly_net_finishes_a_run_left_unfinished_inside_a_transaction_rolled_back()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)", transaction: tx);
        var month = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
        var branch = await db.QuerySingleAsync<int>(
            "INSERT INTO hr.BRANCH (Name, IsActive) OUTPUT INSERTED.BranchId VALUES (N'QA3 Rebuild Night', 1);", transaction: tx);
        await db.ExecuteAsync(
            """
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
            SELECT @branch, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT), (SELECT TOP 1 PositionId FROM hr.[POSITION]), N'QA3 Rebuild Night E', '2020-01-01';
            """, new { branch }, tx);
        var hash = await db.QuerySingleAsync<string>(
            "SELECT TOP 1 PlanHash FROM attendance.fn_RosterRebuild_Plan(@month, @branch, NULL)", new { month, branch }, tx);
        var committed = await db.QuerySingleAsync<RosterRebuildCommitted>("attendance.usp_RosterRebuild_Commit",
            new { MonthDate = month, BranchId = branch, PlanHash = hash, ChoicesJson = (string?)null, ExcuseLateEarly = true, CallerUserId = (int?)null },
            tx, commandType: System.Data.CommandType.StoredProcedure);
        // Saved an hour ago, its finish never ran (the page closed, the server stopped).
        await db.ExecuteAsync("UPDATE attendance.ROSTER_REBUILD SET CreatedAtUtc = DATEADD(HOUR, -1, SYSUTCDATETIME()) WHERE RebuildId = @id",
            new { id = committed.RebuildId }, tx);

        RosterRebuildPendingResult? night;
        using (var grid = await db.QueryMultipleAsync("attendance.usp_RosterRebuild_FinishPending", transaction: tx, commandTimeout: 600,
                   commandType: System.Data.CommandType.StoredProcedure))
            night = await RosterRebuildRepository.LastRowAsync<RosterRebuildPendingResult>(grid);

        Assert.NotNull(night);
        Assert.True(night.RunsFinished >= 1, $"finished {night.RunsFinished}, failed {night.RunsFailed}: {night.FirstError}");
        Assert.NotNull(await db.QuerySingleAsync<DateTime?>(
            "SELECT FinishedAtUtc FROM attendance.ROSTER_REBUILD WHERE RebuildId = @id", new { id = committed.RebuildId }, tx));
        await tx.RollbackAsync();
    }

    [DbFact]
    public async Task The_days_to_check_map_by_name_for_who_may_and_are_refused_for_anyone_else_inside_a_transaction_rolled_back()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        var (rebuild, employee) = await db.QuerySingleAsync<(int Rebuild, int Employee)>(
            """
            INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Check', 1); DECLARE @B INT = SCOPE_IDENTITY();
            INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
            SELECT @B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT), (SELECT TOP 1 PositionId FROM hr.[POSITION]), N'QA3 Rebuild Check E', '2020-01-01';
            DECLARE @E INT = SCOPE_IDENTITY();
            INSERT INTO attendance.ROSTER_REBUILD (MonthDate, BranchId, FromDate, ToDate, RequestedByUserId, PlanHash, ExcuseLateEarly)
            VALUES ('2026-10-01', @B, '2026-10-01', '2026-10-31', NULL, 'x', 0);
            DECLARE @R INT = SCOPE_IDENTITY();
            INSERT INTO attendance.ROSTER_REBUILD_CHECK (RebuildId, EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches)
            VALUES (@R, @E, '2026-10-11', @B, 3, 2), (@R, @E, '2026-10-10', @B, 1, 2), (@R, @E, '2026-10-20', @B, 2, 1);
            -- the 10th was a day to confirm (kept, not chosen now): it and the 11th may simply follow its shift; the 20th not
            INSERT INTO attendance.ROSTER_REBUILD_DAY (RebuildId, EmployeeId, WorkDate, BranchId, BeforeExists, AfterIsRestDay, Changed,
                                                       Reason, ChosenByUser, PunchCount)
            VALUES (@R, @E, '2026-10-10', @B, 1, 0, 1, 'NightNoIn', 0, 1);
            SELECT @R AS Rebuild, @E AS Employee;
            """, transaction: tx);

        var days = (await db.QueryAsync<RosterRebuildDayToCheck>("attendance.usp_RosterRebuild_GetDaysToCheck",
            new { RebuildId = rebuild, CallerUserId = (int?)null }, tx, commandType: System.Data.CommandType.StoredProcedure)).ToList();

        Assert.Equal([new DateTime(2026, 10, 10), new DateTime(2026, 10, 11), new DateTime(2026, 10, 20)], days.Select(d => d.WorkDate));
        Assert.All(days, d => Assert.Equal((employee, "QA3 Rebuild Check E"), (d.EmployeeId, d.FullName)));
        Assert.Equal((1, 2), (days[0].PlanPunches, days[0].SavedPunches));
        Assert.Equal([true, true, false], days.Select(d => d.NextToConfirmed));
        var nobody = await db.QuerySingleAsync<int>(
            "INSERT INTO security.[USER] (Username, PasswordHash, IsActive) OUTPUT INSERTED.UserId VALUES (N'qa3.rb.check.nobody', N'x', 1);", transaction: tx);
        var refused = await Assert.ThrowsAsync<SqlException>(() => db.QueryAsync<RosterRebuildDayToCheck>("attendance.usp_RosterRebuild_GetDaysToCheck",
            new { RebuildId = rebuild, CallerUserId = nobody }, tx, commandType: System.Data.CommandType.StoredProcedure));
        Assert.Equal("You do not have the permission to rebuild a roster from attendance.", refused.Message);
        await tx.RollbackAsync();
    }

    [DbFact]
    public async Task The_preview_binds_and_maps_all_five_lists_for_a_month_that_has_started()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var branch = await db.QueryFirstOrDefaultAsync<int?>("SELECT TOP 1 BranchId FROM hr.BRANCH WHERE IsActive = 1 ORDER BY BranchId");
        Assert.NotNull(branch);
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)");
        var month = new DateTime(today.Year, today.Month, 1).AddMonths(-1);

        var preview = await Repo().PreviewAsync(month, branch, null);

        Assert.Equal(month, preview.Summary.MonthDate);
        Assert.Equal(new DateTime(month.Year, month.Month, DateTime.DaysInMonth(month.Year, month.Month)), preview.Summary.ToDate);
        Assert.Equal(preview.Days.Count, preview.Summary.Days);
        Assert.Equal(preview.Days.Count(d => d.Changed), preview.Summary.ChangedDays);
        Assert.All(preview.Days, d => Assert.Equal(branch, d.BranchId));
        Assert.All(preview.Days, d => Assert.False(string.IsNullOrEmpty(d.Reason)));
        Assert.All(preview.Shifts, s => Assert.Equal(branch, s.BranchId));
        if (preview.Days.Count > 0)
            Assert.Equal(64, preview.Summary.PlanHash.Length);
    }

    [DbFact]
    public async Task The_calls_refuse_by_sentence_and_write_nothing()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var before = await db.QuerySingleAsync<int>("SELECT COUNT(*) FROM attendance.ROSTER_REBUILD");
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)");
        var next = new DateTime(today.Year, today.Month, 1).AddMonths(1);
        var branch = await db.QueryFirstAsync<int>("SELECT TOP 1 BranchId FROM hr.BRANCH ORDER BY BranchId");

        var future = await Assert.ThrowsAsync<SqlException>(() => Repo().PreviewAsync(next, branch, null));
        var unknown = await Assert.ThrowsAsync<SqlException>(() => Repo().PreviewAsync(next.AddMonths(-2), -1, null));
        var finish = await Assert.ThrowsAsync<SqlException>(() => Repo().FinishAsync(-1, null));
        var stale = await Assert.ThrowsAsync<SqlException>(() => Repo().CommitAsync(next.AddMonths(-2), branch, "not-the-plan", null, true, null));

        Assert.Equal("Choose a month that has started: only days up to yesterday can be rebuilt from attendance.", future.Errors[0].Message);
        Assert.Equal("Branch not found.", unknown.Errors[0].Message);
        Assert.Equal("That roster rebuild was not found.", finish.Errors[0].Message);
        Assert.Contains(stale.Errors[0].Message, new[]
        {
            "The roster or the attendance changed since the preview was opened. Open the preview again.",
            "Nobody worked in that branch that month: there is nothing to rebuild.",
        });
        Assert.Equal(before, await db.QuerySingleAsync<int>("SELECT COUNT(*) FROM attendance.ROSTER_REBUILD"));
    }

    [DbFact]
    public async Task Somebody_without_the_permission_is_refused()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var nobody = await db.QueryFirstOrDefaultAsync<int?>(
            "SELECT TOP 1 UserId FROM security.[USER] WHERE attendance.fn_RosterRebuild_May(UserId) = 0 ORDER BY UserId");
        if (nobody is null) return;     // every login of this database may rebuild: nothing to refuse
        var today = await db.QuerySingleAsync<DateTime>("SELECT CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)");

        var ex = await Assert.ThrowsAsync<SqlException>(() => Repo().PreviewAsync(new DateTime(today.Year, today.Month, 1).AddMonths(-1), null, nobody));

        Assert.Equal("You do not have the permission to rebuild a roster from attendance.", ex.Errors[0].Message);
    }

    [DbFact]
    public async Task The_permission_is_on_the_role_permissions_page_and_owner_and_admin_hold_it()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        var module = await db.QuerySingleOrDefaultAsync<string>("SELECT Module FROM security.PERMISSION WHERE Code = 'ROSTER_REBUILD'");
        // What the roles grant (script 126): the Owner and Admin hold every code with no ticked row.
        var holders = (await db.QueryAsync<string>(
            """
            SELECT r.Name FROM security.[ROLE] r
            JOIN security.vw_RolePermissionEffective rp ON rp.RoleId = r.RoleId
            JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
            WHERE p.Code = 'ROSTER_REBUILD'
            """)).ToList();
        var roles = (await db.QueryAsync<string>("SELECT Name FROM security.[ROLE] WHERE Name IN (N'Owner', N'Admin')")).ToList();

        Assert.Equal("Attendance", module);
        Assert.All(roles, r => Assert.Contains(r, holders));
    }

    [DbFact]
    public async Task Owner_and_admin_got_the_view_permissions_of_the_two_pages_once_and_it_is_recorded()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        // Granted once per database, with the days-to-check table, and recorded on it: a database that ran an earlier copy
        // of 124 and 125 (granted only when each permission was first created) gets them too, and a later run never again.
        var recorded = await db.QuerySingleAsync<int>(
            """
            SELECT COUNT(*) FROM sys.extended_properties
            WHERE class = 1 AND minor_id = 0 AND name = N'MokaCo125ViewGrants' AND major_id = OBJECT_ID('attendance.ROSTER_REBUILD_CHECK')
            """);
        // Held as the roles grant them (script 126: the Owner and Admin need no ticked row, so none is required here).
        var held = (await db.QueryAsync<(string Role, string Code)>(
            """
            SELECT r.Name, p.Code FROM security.[ROLE] r
            JOIN security.vw_RolePermissionEffective rp ON rp.RoleId = r.RoleId
            JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
            WHERE r.Name IN (N'Owner', N'Admin') AND p.Code IN ('EMP_VIEW', 'ATTENDANCE_VIEW', 'REPORT_VIEW')
            """)).ToHashSet();
        var roles = (await db.QueryAsync<string>("SELECT Name FROM security.[ROLE] WHERE Name IN (N'Owner', N'Admin')")).ToList();

        Assert.Equal(1, recorded);
        foreach (var role in roles)
            foreach (var code in new[] { "EMP_VIEW", "ATTENDANCE_VIEW", "REPORT_VIEW" })
                Assert.Contains((role, code), held);
    }
}
