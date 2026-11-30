using System.Reflection;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Routing;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Logging;
using Moq;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.Hubs;
using MokaCo.HRMS.Api.Jobs;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Model.Core;
using MokaCo.HRMS.Model.HR;
using MokaCo.HRMS.Model.Workflow;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Core;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Core;
using MokaCo.HRMS.Services.HR;
using MokaCo.HRMS.Services.Workflow;
using Quartz;

namespace MokaCo.HRMS.Tests.Attendance;

/// <summary>
/// Script 131, punches on the right day, through the API: the processor and the day re-derive fall back to production's
/// procedures on a database without the script; the procedures' refusals keep their sentence with the status the web
/// expects; the answers keep the HTTP contract's shape; the controllers carry their permissions; the nightly job measures
/// the keys before it processes, then re-derives the last three days and sweeps; a roster change runs the rule again
/// without ever failing the change.
/// </summary>
public class PunchPlacementTests
{
    private const int Caller = 3;

    private sealed class ListLogger<T> : ILogger<T>
    {
        public List<(LogLevel Level, string Text)> Lines { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
            => Lines.Add((logLevel, formatter(state, exception)));
    }

    /* ---- a SqlException as the server sends it (the type has no public constructor) ---- */

    private static SqlException SqlError(int number, string message)
    {
        const BindingFlags Hidden = BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance;
        var errorCtor = typeof(SqlError).GetConstructor(Hidden, null,
            [typeof(int), typeof(byte), typeof(byte), typeof(string), typeof(string), typeof(string), typeof(int), typeof(Exception)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlError constructor to build a test error.");
        var error = (SqlError)errorCtor.Invoke([number, (byte)1, (byte)16, "test", message, "", 0, null]);
        var errors = (SqlErrorCollection)Activator.CreateInstance(typeof(SqlErrorCollection), nonPublic: true)!;
        typeof(SqlErrorCollection).GetMethod("Add", Hidden, null, [typeof(SqlError)], null)!.Invoke(errors, [error]);
        var create = typeof(SqlException).GetMethod("CreateException", BindingFlags.NonPublic | BindingFlags.Static, null,
            [typeof(SqlErrorCollection), typeof(string)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlException.CreateException.");
        return (SqlException)create.Invoke(null, [errors, "16.00.4000"])!;
    }

    private static MissingScriptException Missing(string procedure)
        => new(Scripts.PunchPlacement131, procedure, MissingScriptException.ProcedureNotFound);

    /* ---- the processor and the re-derive: script 131's procedures, else production's ---- */

    [Fact]
    public async Task Without_script_131_the_processor_falls_back_to_production_s()
    {
        var calls = new List<string>();
        var result = await AttendanceRepository.OrBefore131Async<ProcessResult>(
            "attendance.usp_Attendance_ProcessPunches",
            () => { calls.Add("ProcessPunches"); throw SqlError(MissingScriptException.ProcedureNotFound, "Could not find stored procedure 'attendance.usp_Attendance_ProcessPunches'."); },
            () => { calls.Add("ProcessRawLogs"); return Task.FromResult(new ProcessResult { EmployeeDaysProcessed = 4 }); });

        Assert.Equal(["ProcessPunches", "ProcessRawLogs"], calls);
        Assert.Equal(4, result.EmployeeDaysProcessed);
    }

    [Fact]
    public async Task With_script_131_the_old_procedure_is_never_called()
    {
        var before = false;
        var result = await AttendanceRepository.OrBefore131Async(
            "attendance.usp_Attendance_ReprocessDays",
            () => Task.FromResult(new ProcessResult { EmployeeDaysProcessed = 29 }),
            () => { before = true; return Task.FromResult(new ProcessResult()); });

        Assert.False(before);
        Assert.Equal(29, result.EmployeeDaysProcessed);
    }

    [Fact]
    public async Task A_refusal_of_script_131_s_procedure_is_not_a_reason_to_fall_back()
    {
        var before = false;
        var thrown = await Assert.ThrowsAsync<SqlException>(() => AttendanceRepository.OrBefore131Async<ProcessResult>(
            "attendance.usp_Attendance_ReprocessDays",
            () => throw SqlError(50000, "Attendance is being processed; try again in a moment."),
            () => { before = true; return Task.FromResult(new ProcessResult()); }));

        Assert.False(before);
        Assert.Equal(50000, thrown.Number);
    }

    [Fact]
    public async Task The_re_process_button_and_its_range_go_through_the_span_procedure()
    {
        var repo = new Mock<IAttendanceRepository>(MockBehavior.Strict);
        repo.Setup(r => r.ReprocessDayAsync(new DateTime(2026, 11, 25))).ReturnsAsync(new ProcessResult { EmployeeDaysProcessed = 3 });
        repo.Setup(r => r.ReprocessDaysAsync(new DateTime(2026, 11, 20), new DateTime(2026, 11, 30), null))
            .ReturnsAsync(new ProcessResult { EmployeeDaysProcessed = 29 });
        var service = new AttendanceService(repo.Object, Mock.Of<IIngestionRepository>());

        Assert.Equal(3, (await service.ReprocessDayAsync(new DateTime(2026, 11, 25))).EmployeeDaysProcessed);
        Assert.Equal(29, (await service.ReprocessRangeAsync(new DateTime(2026, 11, 20), new DateTime(2026, 11, 30))).EmployeeDaysProcessed);
        repo.Verify(r => r.ReprocessDaysAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), It.IsAny<DateTime?>()), Times.Once);
    }

    /* ---- refusals: the sentence intact, the status the web expects ---- */

    [Theory]
    [InlineData("You can only change the punches of the branches you manage.", 403)]
    [InlineData("You can only see the punches of the branches you manage.", 403)]
    [InlineData("Attendance is being processed; try again in a moment.", 409)]
    [InlineData("Tue 10 Nov was entered by hand. Give it back to the machine first — or choose 'Give 10 Nov back and make 00:40 its time out'.", 409)]
    [InlineData("Tue 10 Nov was entered by hand. Give it back to the machine first.", 409)]
    [InlineData("Fri 31 Oct is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead.", 409)]
    [InlineData("Mon 30 Nov is paid: it cannot be given back to the machine. Raise a payroll adjustment instead.", 409)]
    [InlineData("A correction request for this day is waiting: decide it first.", 409)]
    [InlineData("This punch can count only on its own day or the day before.", 400)]
    [InlineData("This punch is not this person's.", 400)]
    [InlineData("This day was not entered by hand: the machine already reads its punches.", 400)]
    [InlineData("A punch check is decided with its own buttons: count the overtime, count the shift only, or change how a punch is read.", 400)]
    [InlineData("A day worked outside its rostered shift cannot be excused: keep the roster, enter the day by hand or change the roster.", 400)]
    [InlineData("00:40 on 11 Nov is counted on 11 Nov: make that punch the time out of 10 Nov instead (Daily attendance, the day, Punches).", 400)]
    [InlineData("This punch has no placement to take back.", 400)]
    [InlineData("Role must be IN, OUT, SKIP or empty.", 400)]
    public void The_general_rules_give_each_131_sentence_its_status(string message, int status)
    {
        var mapped = WorkflowSqlErrors.MapMessage(message);
        Assert.Equal(status, mapped.StatusCode);
        Assert.Equal(message, mapped.Message);
    }

    [Fact]
    public void The_older_paid_period_sentence_keeps_its_400_in_the_general_rules()
        => Assert.Equal(400, WorkflowSqlErrors.MapMessage("This period is paid — raise a payroll adjustment instead.").StatusCode);

    [Theory]
    [InlineData("Employee not found.", 404)]
    [InlineData("Attendance record not found.", 404)]
    [InlineData("Punch check not found.", 404)]
    [InlineData("Device not found.", 404)]
    [InlineData("This period is paid — raise a payroll adjustment instead.", 409)]
    [InlineData("This check was answered when the day was entered by hand.", 400)]
    [InlineData("Decision must be Worked or ShiftOnly.", 400)]
    [InlineData("Key use must be Auto, Trust or Ignore.", 400)]
    [InlineData("Attendance is being processed; try again in a moment.", 409)]
    [InlineData("You can only change the punches of the branches you manage.", 403)]
    [InlineData("Sun 1 Nov is paid: a punch cannot be put back on a paid day. Raise a payroll adjustment instead.", 409)]
    public void The_placement_service_adds_its_own_404s_and_the_paid_period(string message, int status)
        => Assert.Equal(status, PunchPlacementService.RefusalStatus(message));

    private static (PunchPlacementService Service, Mock<IPunchPlacementRepository> Repo, Mock<ISettingRepository> Settings, ListLogger<MissingScriptWarning> Warnings, ListLogger<PunchPlacementService> Log)
        Service(string? autoFrom = null)
    {
        var repo = new Mock<IPunchPlacementRepository>(MockBehavior.Strict);
        var settings = new Mock<ISettingRepository>();
        settings.Setup(s => s.GetAsync("PunchAutoFrom")).ReturnsAsync(new Setting { SettingKey = "PunchAutoFrom", SettingValue = autoFrom ?? string.Empty });
        var warnings = new ListLogger<MissingScriptWarning>();
        var log = new ListLogger<PunchPlacementService>();
        return (new PunchPlacementService(repo.Object, settings.Object, new MissingScriptWarning(warnings), log), repo, settings, warnings, log);
    }

    [Fact]
    public async Task Without_the_script_every_endpoint_is_a_plain_404_and_the_log_names_the_file_once()
    {
        var (service, repo, _, warnings, _) = Service();
        repo.Setup(r => r.GetDayAsync(57, new DateTime(2026, 11, 10), Caller)).ThrowsAsync(Missing("attendance.usp_PunchPlacement_GetDay"));
        repo.Setup(r => r.GetChecksAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), null, Caller)).ThrowsAsync(Missing("attendance.usp_PunchCheck_GetList"));

        var day = await Assert.ThrowsAsync<WorkflowException>(() => service.GetDayAsync(57, new DateTime(2026, 11, 10, 9, 0, 0), Caller));
        var checks = await Assert.ThrowsAsync<WorkflowException>(() => service.GetChecksAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, Caller));

        Assert.Equal((404, PunchPlacementService.NotAvailable), (day.StatusCode, day.Message));
        Assert.Equal(404, checks.StatusCode);
        foreach (var jargon in new[] { "docs/", ".sql", "131", "script", "procedure" })
            Assert.DoesNotContain(jargon, PunchPlacementService.NotAvailable, StringComparison.OrdinalIgnoreCase);
        Assert.Single(warnings.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains(Scripts.PunchPlacement131));
    }

    [Fact]
    public async Task A_refusal_from_sql_leaves_with_its_status_and_sentence()
    {
        var (service, repo, _, _, _) = Service();
        repo.Setup(r => r.PlaceAsync(It.IsAny<PunchPlacementRequest>(), Caller))
            .ThrowsAsync(SqlError(50000, "Employee not found."));
        repo.Setup(r => r.TakeBackAsync(57, 9, false, Caller))
            .ThrowsAsync(SqlError(50000, "Fri 31 Oct is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead."));

        var place = await Assert.ThrowsAsync<WorkflowException>(() => service.PlaceAsync(new PunchPlacementRequest { EmployeeId = 999 }, Caller));
        var take = await Assert.ThrowsAsync<WorkflowException>(() => service.TakeBackAsync(new PunchTakeBackRequest { EmployeeId = 57, RawLogId = 9 }, Caller));

        Assert.Equal((404, "Employee not found."), (place.StatusCode, place.Message));
        Assert.Equal(409, take.StatusCode);
        Assert.StartsWith("Fri 31 Oct is paid:", take.Message);
    }

    [Fact]
    public async Task The_shape_of_a_request_is_checked_before_the_database()
    {
        var (service, _, _, _, _) = Service();   // strict repository: any call would throw

        var decision = await Assert.ThrowsAsync<WorkflowException>(() => service.DecideCheckAsync(5, new PunchCheckDecisionRequest { Decision = "Excuse" }, Caller));
        var longNote = await Assert.ThrowsAsync<WorkflowException>(() => service.DecideCheckAsync(5,
            new PunchCheckDecisionRequest { Decision = "Worked", Note = new string('x', PunchPlacementService.CheckNoteMax + 1) }, Caller));
        var keys = await Assert.ThrowsAsync<WorkflowException>(() => service.SetDeviceKeysAsync(4, new DevicePunchKeysRequest { KeyUse = "Always" }, Caller));
        var order = await Assert.ThrowsAsync<WorkflowException>(() => service.DryRunAsync(
            new PunchAutoDryRunRequest { From = new DateTime(2026, 11, 30), To = new DateTime(2026, 11, 1) }, Caller));
        var tooLong = await Assert.ThrowsAsync<WorkflowException>(() => service.GetLogAsync(57, new DateTime(2026, 9, 1), new DateTime(2026, 11, 30), Caller));
        var checks = await Assert.ThrowsAsync<WorkflowException>(() => service.GetChecksAsync(new DateTime(2026, 11, 2), new DateTime(2026, 11, 1), null, Caller));

        Assert.Equal((400, PunchPlacementService.BadDecision), (decision.StatusCode, decision.Message));
        Assert.Equal((400, PunchPlacementService.CheckNoteTooLong), (longNote.StatusCode, longNote.Message));
        Assert.Equal((400, PunchPlacementService.BadKeyUse), (keys.StatusCode, keys.Message));
        Assert.Equal((400, PunchPlacementService.PeriodOrder), (order.StatusCode, order.Message));
        Assert.Equal((400, PunchPlacementService.TooLong), (tooLong.StatusCode, tooLong.Message));
        Assert.Equal((400, PunchPlacementService.FromAfterTo), (checks.StatusCode, checks.Message));
    }

    [Theory]
    [InlineData("2026-11-01", "2026-12-31", null)]
    [InlineData("2026-11-01", "2027-01-01", null)]
    [InlineData("2026-11-01", "2027-01-02", "Choose at most 62 days at a time.")]
    [InlineData("2026-11-30", "2026-11-29", "Choose the first and the last day of the period (the last on or after the first).")]
    public void A_period_is_at_most_62_days_and_ends_on_or_after_its_start(string from, string to, string? problem)
        => Assert.Equal(problem, PunchPlacementService.PeriodProblem(DateTime.Parse(from), DateTime.Parse(to)));

    [Theory]
    [InlineData("Auto", "Auto")]
    [InlineData(" trust ", "Trust")]
    [InlineData("IGNORE", "Ignore")]
    [InlineData("Always", null)]
    [InlineData("", null)]
    [InlineData(null, null)]
    public void A_key_use_is_one_of_three(string? asked, string? stored) => Assert.Equal(stored, PunchPlacementService.KeyUseOf(asked));

    [Fact]
    public async Task A_placement_sends_the_role_in_capitals_and_an_empty_note_as_none()
    {
        var (service, repo, _, _, _) = Service();
        PunchPlacementRequest? sent = null;
        repo.Setup(r => r.PlaceAsync(It.IsAny<PunchPlacementRequest>(), Caller))
            .Callback<PunchPlacementRequest, int>((r, _) => sent = r)
            .ReturnsAsync(new PunchPlacementResult { DryRun = true });

        await service.PlaceAsync(new PunchPlacementRequest { EmployeeId = 57, RawLogId = 9, WorkDate = new DateTime(2026, 11, 10), Role = " out ", Note = "  ", DryRun = true }, Caller);
        await service.PlaceAsync(new PunchPlacementRequest { EmployeeId = 57, RawLogId = 9, WorkDate = new DateTime(2026, 11, 11), Role = "", Note = " Forgot ", DryRun = true }, Caller);

        Assert.NotNull(sent);
        Assert.Null(sent!.Role);                 // the second call: "" = keep it on this day
        Assert.Equal("Forgot", sent.Note);
        repo.Verify(r => r.PlaceAsync(It.Is<PunchPlacementRequest>(x => x.WorkDate.Day == 10 && x.Role == "OUT" && x.Note == null), Caller), Times.Once);
    }

    /* ---- the notes as the contract words them ---- */

    [Fact]
    public void The_following_days_note_is_the_contract_s_sentence_on_a_real_call_and_none_on_a_dry_run()
    {
        var paid = "30 Nov is paid: its figures stay as they were paid. 1 Dec stops counting this punch.";

        Assert.Equal([paid, "1 following days were placed the same way."],
            PunchPlacementService.ContractNotes([paid, "1 following day was placed the same way."], dryRun: false));
        Assert.Equal(["5 following days were placed the same way."],
            PunchPlacementService.ContractNotes(["5 following days were placed the same way."], dryRun: false));
        Assert.Equal([paid], PunchPlacementService.ContractNotes([paid, "5 following days would be placed the same way."], dryRun: true));
        Assert.Equal(["The rule may place it again; choose Keep it on this day to stop it."],
            PunchPlacementService.ContractNotes(["The rule may place it again; choose Keep it on this day to stop it."], dryRun: true));
    }

    /* ---- the procedures' columns to the contract's shapes ---- */

    [Fact]
    public void A_day_without_a_record_is_null_on_that_side_and_lists_are_split()
    {
        var row = new PunchPlacementRepository.DayChangeRow
        {
            EmployeeId = 57, FullName = "Test Employee", WorkDate = new DateTime(2026, 11, 30),
            BeforeAttendanceId = 81, BeforeStatus = "Present", BeforeLastOutUtc = new DateTime(2026, 11, 30, 0, 28, 0), BeforeWorkedMinutes = 0,
            BeforeOvertimeMinutes = 0, BeforeHeldMinutes = 0, BeforeAnomalies = "MissingPunch,PunchCheck", BeforeCheckReasons = "DayBefore",
            BeforeIsManual = false, BeforeIsPaid = false,
            AfterAttendanceId = null, AfterWorkedMinutes = 0, AfterAnomalies = "", AfterCheckReasons = "",
        };

        var change = PunchPlacementRepository.ToChange(row);

        Assert.Null(change.After);
        Assert.NotNull(change.Before);
        Assert.Equal(["MissingPunch", "PunchCheck"], change.Before!.Anomalies);
        Assert.Equal(["DayBefore"], change.Before.CheckReasons);
        Assert.Null(change.Before.FirstInUtc);
        Assert.Equal(new DateTime(2026, 11, 30), change.Before.WorkDate);
        Assert.Empty(PunchPlacementRepository.SplitList(""));
        Assert.Empty(PunchPlacementRepository.SplitList(null));
        Assert.Equal(["LongDay", "DayBefore"], PunchPlacementRepository.SplitList("LongDay,DayBefore"));
    }

    [Fact]
    public void A_punch_without_a_placement_has_none_and_an_hr_row_carries_no_rule_code()
    {
        var plain = PunchPlacementRepository.ToPunch(new PunchPlacementRepository.PunchRow
        {
            RawLogId = 1, PunchTimeUtc = new DateTime(2026, 11, 11, 14, 55, 0), PunchType = 0, Source = "Pull",
            CountsOn = new DateTime(2026, 11, 11), ReadAs = "IN",
        });
        var hr = PunchPlacementRepository.ToPunch(new PunchPlacementRepository.PunchRow
        {
            RawLogId = 2, PunchTimeUtc = new DateTime(2026, 11, 11, 0, 40, 0), PunchType = 5, Source = "Pull",
            CountsOn = new DateTime(2026, 11, 10), ReadAs = "OUT", ForcedBy = "Placement",
            PlacementSource = "HR", PlacementWorkDate = new DateTime(2026, 11, 10), PlacementRole = "OUT", ReasonCode = "B",
            Reason = "Forgot to punch in", ByUserId = 3, ByName = "Reda", AtUtc = new DateTime(2026, 11, 30, 10, 12, 0),
        });

        Assert.Null(plain.Placement);
        Assert.Equal(0, plain.PunchType);
        Assert.Equal(5, hr.PunchType);
        Assert.Equal(("HR", "OUT", null, "Forgot to punch in", "Reda"),
            (hr.Placement!.Source, hr.Placement.Role, hr.Placement.ReasonCode, hr.Placement.Reason, hr.Placement.ByName));
    }

    /* ---- the rule again after a change it reads ---- */

    [Fact]
    public async Task While_the_rule_is_off_nothing_runs_again()
    {
        var (service, _, _, _, _) = Service(autoFrom: "");   // strict repository: AutoRange would throw

        Assert.False(await service.AfterChangeAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, 3, null, "test"));
    }

    [Fact]
    public async Task The_rule_runs_from_its_date_as_the_system_and_never_before()
    {
        var (service, repo, _, _, _) = Service(autoFrom: "2026-11-15");
        repo.Setup(r => r.AutoRangeAsync(new DateTime(2026, 11, 15), new DateTime(2026, 11, 30), null, 3, null, false, null))
            .ReturnsAsync(new PunchAutoDryRun());

        Assert.True(await service.AfterChangeAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, 3, null, "test"));
        Assert.False(await service.AfterChangeAsync(new DateTime(2026, 10, 1), new DateTime(2026, 10, 31), null, 3, null, "test"));
        repo.VerifyAll();
    }

    [Fact]
    public async Task A_failure_of_the_rule_after_a_change_is_logged_never_thrown()
    {
        var (service, repo, _, _, log) = Service(autoFrom: "2026-11-01");
        repo.Setup(r => r.AutoRangeAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), null, null, 4, false, null))
            .ThrowsAsync(SqlError(50000, "Attendance is being processed; try again in a moment."));

        Assert.False(await service.AfterChangeAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, null, 4, "the key use of terminal 4"));
        Assert.Contains(log.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains("terminal 4"));
    }

    /* ---- PunchAutoFrom changed: the days already built follow it ---- */

    [Fact]
    public async Task Switching_the_rule_off_takes_every_automatic_placement_away_and_runs_nothing()
    {
        var (service, repo, _, _, _) = Service(autoFrom: "");
        repo.Setup(r => r.RemoveAutoAsync(null, null)).ReturnsAsync(new PunchAutoRemoval { RemovedRows = 25, DaysRederived = 400 });

        Assert.True(await service.AfterAutoFromChangeAsync(new DateTime(2026, 11, 1), null));
        repo.VerifyAll();
        repo.VerifyNoOtherCalls();
    }

    [Fact]
    public async Task Switching_the_rule_on_or_moving_it_takes_away_what_is_before_and_runs_it_from_its_date()
    {
        var (service, repo, _, _, _) = Service(autoFrom: "");
        var today = MokaCo.HRMS.Services.Booking.BeirutTime.Now.Date;
        var from = today.AddDays(-3);
        repo.Setup(r => r.RemoveAutoAsync(null, from.AddDays(-1))).ReturnsAsync(new PunchAutoRemoval());
        repo.Setup(r => r.AutoRangeAsync(from, today, null, null, null, false, null)).ReturnsAsync(new PunchAutoDryRun());

        Assert.True(await service.AfterAutoFromChangeAsync(null, from));
        Assert.True(await service.AfterAutoFromChangeAsync(from.AddDays(-20), from));
        repo.VerifyAll();
        Assert.False(await service.AfterAutoFromChangeAsync(from, from));     // unchanged: nothing
    }

    [Fact]
    public void The_rule_switched_on_from_long_ago_runs_from_the_first_of_last_month()
    {
        Assert.Equal(new DateTime(2026, 10, 1), PunchPlacementService.AutoRunStart(new DateTime(2026, 1, 1), new DateTime(2026, 11, 30)));
        Assert.Equal(new DateTime(2026, 11, 15), PunchPlacementService.AutoRunStart(new DateTime(2026, 11, 15), new DateTime(2026, 11, 30)));
        Assert.Equal(new DateTime(2026, 12, 1), PunchPlacementService.AutoRunStart(new DateTime(2026, 12, 1), new DateTime(2027, 1, 5)));
        Assert.Null(PunchPlacementService.AutoFromOf(""));
        Assert.Null(PunchPlacementService.AutoFromOf("1 Nov"));
        Assert.Equal(new DateTime(2026, 11, 1), PunchPlacementService.AutoFromOf(" 2026-11-01 "));
    }

    [Fact]
    public async Task A_failure_after_PunchAutoFrom_changed_is_logged_never_thrown()
    {
        var (service, repo, _, _, log) = Service(autoFrom: "");
        repo.Setup(r => r.RemoveAutoAsync(null, null)).ThrowsAsync(SqlError(50000, "Attendance is being processed; try again in a moment."));

        Assert.False(await service.AfterAutoFromChangeAsync(new DateTime(2026, 11, 1), null));
        Assert.Contains(log.Lines, l => l.Level == LogLevel.Warning && l.Text.Contains("PunchAutoFrom"));
    }

    [Fact]
    public async Task A_key_use_change_answers_the_row_then_runs_the_rule_for_the_terminal_s_people()
    {
        var (service, repo, _, _, _) = Service(autoFrom: "2026-01-01");
        repo.Setup(r => r.SetDeviceKeysAsync(4, "Trust", Caller)).ReturnsAsync(new DevicePunchKeys { DeviceId = 4, KeyUse = "Trust", Followed = true });
        repo.Setup(r => r.AutoRangeAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), null, null, 4, false, null)).ReturnsAsync(new PunchAutoDryRun());

        var row = await service.SetDeviceKeysAsync(4, new DevicePunchKeysRequest { KeyUse = "trust" }, Caller);

        Assert.Equal(("Trust", true), (row.KeyUse, row.Followed));
        repo.Verify(r => r.AutoRangeAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), null, null, 4, false, null), Times.Once);
    }

    [Fact]
    public async Task A_month_derived_again_runs_the_rule_for_its_branch_and_month()
    {
        var repo = new Mock<IRosterRepository>();
        repo.Setup(r => r.RederiveMonthAsync(3, 2026, 11, Caller)).ReturnsAsync(120);
        var punches = new Mock<IPunchPlacementService>(MockBehavior.Strict);
        punches.Setup(p => p.AfterChangeAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, 3, null, It.IsAny<string>())).ReturnsAsync(true);

        var result = await new RosterService(repo.Object, null, punches.Object).RederiveMonthAsync(3, 2026, 11, Caller);

        Assert.Equal(120, result.DaysRederived);
        punches.VerifyAll();
    }

    [Fact]
    public async Task A_rebuild_runs_the_rule_after_its_finish_for_its_period_and_branch()
    {
        var repo = new Mock<IRosterRebuildRepository>(MockBehavior.Strict);
        var order = new List<string>();
        repo.Setup(r => r.CommitAsync(new DateTime(2026, 11, 1), 3, "ABC123", null, true, Caller)).Callback(() => order.Add("commit"))
            .ReturnsAsync(new RosterRebuildCommitted { RebuildId = 7, MonthDate = new DateTime(2026, 11, 1), FromDate = new DateTime(2026, 11, 1), ToDate = new DateTime(2026, 11, 29) });
        repo.Setup(r => r.FinishAsync(7, Caller)).Callback(() => order.Add("finish"))
            .ReturnsAsync(new RosterRebuildFinished { RebuildId = 7, FromDate = new DateTime(2026, 11, 1), ToDate = new DateTime(2026, 11, 29), DaysToCheck = 0 });
        var punches = new Mock<IPunchPlacementService>(MockBehavior.Strict);
        punches.Setup(p => p.AfterChangeAsync(new DateTime(2026, 11, 1), new DateTime(2026, 11, 29), null, 3, null, It.IsAny<string>()))
            .Callback(() => order.Add("rule")).ReturnsAsync(true);

        await new RosterRebuildService(repo.Object, null, punches.Object).CommitAsync(
            new RosterRebuildCommitRequest { Month = "2026-11", BranchId = 3, PlanHash = "ABC123", ExcuseLateEarly = true }, Caller);

        Assert.Equal(["commit", "finish", "rule"], order);
    }

    /* ---- the controllers ---- */

    [Theory]
    [InlineData(nameof(PunchPlacementController.GetDay), "GET", "day-punches/{employeeId:int}/{date:datetime}", "ATTENDANCE_VIEW")]
    [InlineData(nameof(PunchPlacementController.Place), "POST", "punch-placements", "ATTENDANCE_CORRECT")]
    [InlineData(nameof(PunchPlacementController.TakeBack), "POST", "punch-placements/take-back", "ATTENDANCE_CORRECT")]
    [InlineData(nameof(PunchPlacementController.GetLog), "GET", "punch-placements", "ATTENDANCE_VIEW")]
    [InlineData(nameof(PunchPlacementController.GiveBack), "POST", "{attendanceId:long}/give-back", "ATTENDANCE_CORRECT")]
    [InlineData(nameof(PunchPlacementController.GetChecks), "GET", "punch-checks", "ATTENDANCE_VIEW")]
    [InlineData(nameof(PunchPlacementController.DecideCheck), "POST", "anomalies/{id:long}/punch-check", "ATTENDANCE_CORRECT")]
    [InlineData(nameof(PunchPlacementController.DryRun), "POST", "punch-placements/dry-run", "ATTENDANCE_MANAGE")]
    public void Every_placement_endpoint_has_its_route_and_permission(string action, string verb, string template, string permission)
    {
        var type = typeof(PunchPlacementController);
        Assert.Equal("api/attendance", type.GetCustomAttribute<RouteAttribute>()!.Template);
        Assert.Contains("ATTENDANCE_VIEW", Permissions(type.GetCustomAttributes<HasPermissionAttribute>()));

        var method = type.GetMethod(action)!;
        var http = Assert.Single(method.GetCustomAttributes<HttpMethodAttribute>());
        Assert.Equal(verb, Assert.Single(http.HttpMethods));
        Assert.Equal(template, http.Template);
        Assert.Equal([permission], Permissions(method.GetCustomAttributes<HasPermissionAttribute>()));
    }

    [Theory]
    [InlineData(nameof(PunchPlacementController.GetDay), ScopeTarget.Employee, "employeeId")]
    [InlineData(nameof(PunchPlacementController.GetLog), ScopeTarget.Employee, "employeeId")]
    [InlineData(nameof(PunchPlacementController.GiveBack), ScopeTarget.Attendance, "attendanceId")]
    public void The_reads_of_one_person_and_the_give_back_are_in_the_caller_s_branches(string action, ScopeTarget target, string key)
    {
        var scope = typeof(PunchPlacementController).GetMethod(action)!.GetCustomAttribute<InCallerScopeAttribute>();
        Assert.NotNull(scope);
        Assert.Equal((target, key), (scope!.Target, scope.RouteKey));
    }

    [Fact]
    public void The_placement_log_needs_its_three_query_values_before_the_scope_check()
    {
        // [InCallerScope] reads employeeId from the bound arguments: without [BindRequired] a request missing it reached the
        // filter unbound and left as a 500; now [ApiController] answers 400 first.
        var parameters = typeof(PunchPlacementController).GetMethod(nameof(PunchPlacementController.GetLog))!.GetParameters();
        Assert.Equal(["employeeId", "from", "to"], parameters.Select(p => p.Name!).ToArray());
        Assert.All(parameters, p => Assert.NotNull(p.GetCustomAttribute<Microsoft.AspNetCore.Mvc.ModelBinding.BindRequiredAttribute>()));
    }

    [Theory]
    [InlineData(nameof(DevicesController.GetPunchKeys), "GET", "punch-keys", "ATTENDANCE_VIEW")]
    [InlineData(nameof(DevicesController.SetPunchKeys), "POST", "{id:int}/punch-keys", "DEVICE_MANAGE")]
    [InlineData(nameof(DevicesController.MeasurePunchKeys), "POST", "punch-keys/measure", "DEVICE_MANAGE")]
    public void The_terminal_key_endpoints_have_their_route_and_permission(string action, string verb, string template, string permission)
    {
        var method = typeof(DevicesController).GetMethod(action)!;
        var http = Assert.Single(method.GetCustomAttributes<HttpMethodAttribute>());
        Assert.Equal(verb, Assert.Single(http.HttpMethods));
        Assert.Equal(template, http.Template);
        Assert.Equal([permission], Permissions(method.GetCustomAttributes<HasPermissionAttribute>()));
    }

    private static List<string> Permissions(IEnumerable<HasPermissionAttribute> attributes)
        => attributes.Select(a => a.Policy!.Substring(HasPermissionAttribute.Prefix.Length)).ToList();

    [Fact]
    public async Task A_refusal_leaves_the_controller_as_error_json_with_its_status()
    {
        var punches = new Mock<IPunchPlacementService>();
        punches.Setup(p => p.PlaceAsync(It.IsAny<PunchPlacementRequest>(), It.IsAny<int>()))
            .ThrowsAsync(new WorkflowException(409, "Attendance is being processed; try again in a moment."));
        var live = new Mock<ILiveNotifier>();
        var controller = new PunchPlacementController(punches.Object, live.Object) { ControllerContext = TestPrincipal.For(Caller) };

        var result = Assert.IsType<ObjectResult>(await controller.Place(new PunchPlacementRequest { DryRun = false }));

        Assert.Equal(409, result.StatusCode);
        Assert.Equal("Attendance is being processed; try again in a moment.", result.Value!.GetType().GetProperty("error")!.GetValue(result.Value));
        live.Verify(l => l.NotifyAsync(It.IsAny<string[]>()), Times.Never);
    }

    [Fact]
    public async Task Only_a_real_change_tells_the_live_screens()
    {
        var punches = new Mock<IPunchPlacementService>();
        punches.Setup(p => p.PlaceAsync(It.IsAny<PunchPlacementRequest>(), Caller)).ReturnsAsync(new PunchPlacementResult());
        var live = new Mock<ILiveNotifier>();
        var controller = new PunchPlacementController(punches.Object, live.Object) { ControllerContext = TestPrincipal.For(Caller) };

        Assert.IsType<OkObjectResult>(await controller.Place(new PunchPlacementRequest { DryRun = true }));
        live.Verify(l => l.NotifyAsync(It.IsAny<string[]>()), Times.Never);

        Assert.IsType<OkObjectResult>(await controller.Place(new PunchPlacementRequest { DryRun = false }));
        live.Verify(l => l.NotifyAsync(It.IsAny<string[]>()), Times.Once);
    }

    /* ---- the nightly job's order ---- */

    [Fact]
    public async Task The_night_measures_the_keys_then_processes_then_re_derives_three_days_then_sweeps()
    {
        var order = new List<string>();
        var attendance = new Mock<IAttendanceService>();
        attendance.Setup(a => a.ProcessAsync(null)).Callback(() => order.Add("process")).ReturnsAsync(new ProcessResult());
        DateTime? reFrom = null, reTo = null, reFallback = null;
        attendance.Setup(a => a.ReprocessDaysAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), It.IsAny<DateTime>()))
            .Callback<DateTime, DateTime, DateTime>((f, t, fb) => { order.Add("reprocess"); (reFrom, reTo, reFallback) = (f, t, fb); })
            .ReturnsAsync(new ProcessResult());
        attendance.Setup(a => a.MarkAbsenteesAsync(It.IsAny<DateTime>())).Callback(() => order.Add("absentees")).ReturnsAsync(new MarkAbsenteesResult());
        attendance.Setup(a => a.MarkLeaveDaysAsync(It.IsAny<string>())).ReturnsAsync(new MarkLeaveDaysResult());

        var punches = new Mock<IPunchPlacementService>(MockBehavior.Strict);
        punches.Setup(p => p.MeasureKeysQuietlyAsync()).Callback(() => order.Add("measure")).Returns(Task.CompletedTask);
        punches.Setup(p => p.SweepAsync()).Callback(() => order.Add("sweep")).ReturnsAsync(0);

        var shifts = new Mock<IShiftService>();
        shifts.Setup(s => s.SyncCurrentAsync()).Callback(() => order.Add("shifts")).ReturnsAsync(0);
        var exits = new Mock<IExitPermissionService>();
        exits.Setup(e => e.ApplyToAttendanceAsync(null, null)).ReturnsAsync(new ApplyResult());
        var overtime = new Mock<IOvertimeService>();
        overtime.Setup(o => o.ApplyToAttendanceAsync(null)).ReturnsAsync(new OvertimeApplyResult());
        var requests = new Mock<IRequestService>();
        requests.Setup(r => r.ReconcileApprovalEffectsAsync()).ReturnsAsync(new EffectReconcileResult());
        var leaveYear = new Mock<ILeaveYearService>();
        leaveYear.Setup(l => l.ExpireCarryOverAsync()).ReturnsAsync(new LeaveCarryOverExpired());
        var employees = new Mock<IEmployeeService>();
        employees.Setup(e => e.ApplyDueTerminationsAsync()).ReturnsAsync(new TerminationSweepResult());
        var roster = new Mock<IRosterService>();
        roster.Setup(r => r.RederivePendingMonthsAsync()).ReturnsAsync(new RosterRederivePendingResult());
        var rebuilds = new Mock<IRosterRebuildService>();
        rebuilds.Setup(r => r.FinishPendingAsync()).ReturnsAsync(new RosterRebuildPendingResult());

        var job = new NightlyAttendanceJob(roster.Object, attendance.Object, exits.Object, overtime.Object, requests.Object, leaveYear.Object,
            employees.Object, shifts.Object, rebuilds.Object, punches.Object, new ListLogger<NightlyAttendanceJob>());
        await job.Execute(Mock.Of<IJobExecutionContext>());

        Assert.Equal(["shifts", "measure", "process", "reprocess", "sweep", "absentees"], order);
        Assert.Equal(reTo!.Value.AddDays(-2), reFrom);
        Assert.Equal(reTo, reFallback);   // without script 131: yesterday alone, as before
    }

    [Fact]
    public async Task A_night_without_script_131_still_processes()
    {
        var order = new List<string>();
        var attendance = new Mock<IAttendanceService>();
        attendance.Setup(a => a.ProcessAsync(null)).Callback(() => order.Add("process")).ReturnsAsync(new ProcessResult());
        attendance.Setup(a => a.ReprocessDaysAsync(It.IsAny<DateTime>(), It.IsAny<DateTime>(), It.IsAny<DateTime>())).ReturnsAsync(new ProcessResult());
        attendance.Setup(a => a.MarkAbsenteesAsync(It.IsAny<DateTime>())).Callback(() => order.Add("absentees")).ReturnsAsync(new MarkAbsenteesResult());
        attendance.Setup(a => a.MarkLeaveDaysAsync(It.IsAny<string>())).ReturnsAsync(new MarkLeaveDaysResult());
        var punches = new Mock<IPunchPlacementService>();
        punches.Setup(p => p.MeasureKeysQuietlyAsync()).ThrowsAsync(Missing("attendance.usp_DevicePunchKeys_Measure"));
        punches.Setup(p => p.SweepAsync()).ThrowsAsync(Missing("attendance.usp_PunchPlacement_Sweep"));
        var log = new ListLogger<NightlyAttendanceJob>();

        var exits = new Mock<IExitPermissionService>();
        exits.Setup(e => e.ApplyToAttendanceAsync(null, null)).ReturnsAsync(new ApplyResult());
        var overtime = new Mock<IOvertimeService>();
        overtime.Setup(o => o.ApplyToAttendanceAsync(null)).ReturnsAsync(new OvertimeApplyResult());
        var requests = new Mock<IRequestService>();
        requests.Setup(r => r.ReconcileApprovalEffectsAsync()).ReturnsAsync(new EffectReconcileResult());
        var leaveYear = new Mock<ILeaveYearService>();
        leaveYear.Setup(l => l.ExpireCarryOverAsync()).ReturnsAsync(new LeaveCarryOverExpired());
        var employees = new Mock<IEmployeeService>();
        employees.Setup(e => e.ApplyDueTerminationsAsync()).ReturnsAsync(new TerminationSweepResult());
        var roster = new Mock<IRosterService>();
        roster.Setup(r => r.RederivePendingMonthsAsync()).ReturnsAsync(new RosterRederivePendingResult());
        var rebuilds = new Mock<IRosterRebuildService>();
        rebuilds.Setup(r => r.FinishPendingAsync()).ReturnsAsync(new RosterRebuildPendingResult());

        await new NightlyAttendanceJob(roster.Object, attendance.Object, exits.Object, overtime.Object, requests.Object, leaveYear.Object,
            employees.Object, Mock.Of<IShiftService>(), rebuilds.Object, punches.Object, log).Execute(Mock.Of<IJobExecutionContext>());

        Assert.Equal(["process", "absentees"], order);
        Assert.DoesNotContain(log.Lines, l => l.Level >= LogLevel.Error);   // the startup check names the missing script
    }

    /* ---- the four settings ---- */

    [Theory]
    [InlineData("PunchAutoFrom", "", true)]
    [InlineData("PunchAutoFrom", "2026-12-01", true)]
    [InlineData("PunchAutoFrom", "01/12/2026", false)]
    [InlineData("PunchAutoFrom", "2026-02-30", false)]
    [InlineData("PunchAutoBefore", "04:00", true)]
    [InlineData("PunchAutoBefore", "4:00", false)]
    [InlineData("PunchAutoBefore", "24:00", false)]
    [InlineData("PunchAutoBefore", "", false)]
    [InlineData("PunchLongDayHours", "4", true)]
    [InlineData("PunchLongDayHours", "0", false)]
    [InlineData("PunchLongDayHours", "13", false)]
    [InlineData("PunchLongDayHours", "4.5", false)]
    [InlineData("PunchRepeatMinutes", "0", true)]
    [InlineData("PunchRepeatMinutes", "60", true)]
    [InlineData("PunchRepeatMinutes", "61", false)]
    [InlineData("PunchRepeatMinutes", "-1", false)]
    public void The_four_punch_settings_are_checked_at_the_door(string key, string value, bool accepted)
        => Assert.Equal(accepted, SettingValueRules.Problem(key, value) is null);
}
