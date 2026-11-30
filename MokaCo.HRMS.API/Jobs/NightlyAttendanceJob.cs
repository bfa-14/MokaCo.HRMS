using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Workflow;
using MokaCo.HRMS.Services.Booking;
using MokaCo.HRMS.Services.HR;
using Quartz;

namespace MokaCo.HRMS.Api.Jobs;

/// <summary>
/// Runs at 01:00 local (see the cron trigger in Program.cs) and brings attendance up to date for
/// the day that has just ended.
///
/// THE ORDER MATTERS, and it is not arbitrary:
///   0. Script 131: measure the terminals' keys first, so tonight's run reads a check-out key by what the terminal has
///      shown over the last 60 days.
///   1. Process raw punches — build the day records for everyone who actually punched. Then re-derive the last three
///      days (script 131: a punch that came in late can move a day's time out back onto the day before) and sweep the
///      placements whose punch is gone.
///   2. Mark absentees — the processor only sees days that HAVE punches, so somebody who never
///      turned up has no record at all until this runs. Without it, payroll never learns they were
///      missing. It must therefore run AFTER step 1, or it would write 'Absent' over people whose
///      punches simply had not been processed yet.
///   3. Mark leave days — reclassify absences that are covered by approved leave, so they are not
///      deducted as though nobody knew about them.
///
/// The scheduler is IN-MEMORY: if the API was down at 01:00, this run is simply MISSED — there is no
/// job store to catch up from. That is exactly why /api/attendance/process and /mark-absentees exist
/// as manual endpoints, and why every step here is idempotent and safe to re-run by hand.
/// </summary>
[DisallowConcurrentExecution]
public class NightlyAttendanceJob : IJob
{
    private readonly IRosterService _roster;
    private readonly IAttendanceService _attendance;
    private readonly IExitPermissionService _exitPermissions;
    private readonly IOvertimeService _overtime;
    private readonly IRequestService _requests;
    private readonly ILeaveYearService _leaveYear;
    private readonly IEmployeeService _employees;
    private readonly IShiftService _shifts;
    private readonly IRosterRebuildService _rebuilds;
    private readonly IPunchPlacementService _punches;
    private readonly ILogger<NightlyAttendanceJob> _logger;

    public NightlyAttendanceJob(
        IRosterService roster,
        IAttendanceService attendance,
        IExitPermissionService exitPermissions,
        IOvertimeService overtime,
        IRequestService requests,
        ILeaveYearService leaveYear,
        IEmployeeService employees,
        IShiftService shifts,
        IRosterRebuildService rebuilds,
        IPunchPlacementService punches,
        ILogger<NightlyAttendanceJob> logger)
    {
        _rebuilds = rebuilds;
        _punches = punches;
        _shifts = shifts;
        _leaveYear = leaveYear;
        _employees = employees;
        _attendance = attendance;
        _exitPermissions = exitPermissions;
        _overtime = overtime;
        _requests = requests;
        _logger = logger;
        _roster = roster;
    }

    public async Task Execute(IJobExecutionContext context)
    {
        // Script 117: a change of shift hours dated ahead takes its place on its day. Days are judged against the hours
        // in force on their date whatever this does; it only keeps what the shift list SHOWS at today's hours.
        try
        {
            var shiftsUpdated = await _shifts.SyncCurrentAsync();
            if (shiftsUpdated > 0)
                _logger.LogInformation("Nightly attendance: {Count} shift(s) now show the hours that start today.", shiftsUpdated);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Nightly attendance: could not bring the shifts to today's hours; the rest of the run goes on.");
        }

        // Script 131: how far each terminal's check-out key can be followed, measured over the last 60 days BEFORE the
        // processor reads tonight's punches. Its own try: without the script, or on a failure, the run goes on with the
        // measure of the night before (the startup check already names a missing script).
        try
        {
            await _punches.MeasureKeysQuietlyAsync();
        }
        catch (MissingScriptException)
        {
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Nightly attendance: the terminals' keys could not be measured (attendance.usp_DevicePunchKeys_Measure); the last measure is used, and Devices > Measure now can redo it.");
        }

        // No date: consume EVERYTHING still unprocessed, not just yesterday. If the API was down for
        // two days, a date-scoped run would silently leave the older punches behind forever.
        var processed = await _attendance.ProcessAsync(null);

        // Beirut's calendar, not the server's: a server on UTC is still on "yesterday" until 02:00 or 03:00 Beirut time.
        var today = BeirutTime.Now.Date;
        var yesterday = today.AddDays(-1);

        // Yesterday once more, now that it has ended: the hourly run built its days while it was being worked, and
        // something may have changed after its last punch - a roster month approved that afternoon (approval
        // re-derives only up to the day before), a holiday or a shift changed. The same as Daily attendance's
        // Re-process: manual days and paid periods are left alone. With script 131 the two days before it too: whether
        // an after-midnight punch is the time out of the day before is decided once the next day's punches are in.
        // Without the script, yesterday alone, as before. Its own try: a failure here must not stop the absentees below.
        try
        {
            await _attendance.ReprocessDaysAsync(yesterday.AddDays(-2), yesterday, yesterday);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Re-processing the days up to yesterday ({Yesterday:yyyy-MM-dd}) failed; Daily attendance > Re-process can redo it.", yesterday);
        }

        // Script 131: a placement whose raw punch was deleted counts nowhere; tonight it goes. Its own try, as above.
        try
        {
            var swept = await _punches.SweepAsync();
            if (swept > 0)
                _logger.LogInformation("Nightly attendance: {Count} placement(s) of punches that no longer exist removed.", swept);
        }
        catch (MissingScriptException)
        {
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Nightly attendance: the leftover punch placements could not be swept (attendance.usp_PunchPlacement_Sweep); it runs again tomorrow night.");
        }

        var absentees = await _attendance.MarkAbsenteesAsync(yesterday);

        var period = today.ToString("yyyy-MM");
        var leave = await _attendance.MarkLeaveDaysAsync(period);

        // Immediately after the processor: push every approved exit permission whose attendance day
        // now exists into that day. A permission approved before the day happened has been waiting
        // for exactly this moment. No arguments = sweep them all; idempotent, so a double run is safe.
        var applied = await _exitPermissions.ApplyToAttendanceAsync(null, null);

        // And overtime, in the SAME place and for the same reason: an approved request is linked to
        // its day only once that day exists. Until this runs the payload has nothing to compare the
        // approved minutes against, which is why the panel reads "awaiting the worked day".
        var overtimeStamped = await _overtime.ApplyToAttendanceAsync(null);

        // LAST, and the only step here that is not about attendance: a safety net for approvals whose
        // EFFECT never happened. An approved salary advance with no payroll row, a leave request that
        // never reached the ledger, a swap whose roster change was skipped — the request reads as done
        // while the money or the leave silently does not exist, and nothing else would ever notice.
        // Idempotent, so the ordinary result is an empty sweep and one quiet log line.
        var reconciled = await _requests.ReconcileApprovalEffectsAsync();

        // Two small housekeeping steps that belong to "a new day has started" (SQL 82 / 84). Both are idempotent and do
        // nothing on an ordinary night: a branch transfer recorded ahead of its date takes effect on that date, and
        // carried-over leave still unused after LeaveCarryOverExpiresOn expires — one 'Expiry' ledger line, once.
        var moved = await _leaveYear.ApplyDueBranchTransfersAsync();
        var expired = await _leaveYear.ExpireCarryOverAsync();
        if (moved > 0 || expired.EmployeesExpired > 0)
            _logger.LogInformation(
                "Nightly housekeeping: {Moved} employee(s) moved to the branch of a transfer that took effect today; carried-over leave expired for {Employees} employee(s) ({Days} day(s)).",
                moved, expired.EmployeesExpired, expired.DaysExpired);

        // QA3 REL-4 (SQL 106): access ends the day after the termination date — the login is disabled, the branch-manager
        // post vacated, the device PINs unmapped (each in hr.EMPLOYEE_TERMINATION_EFFECT), once per termination. AFTER the
        // punches above were processed, so nothing a leaver punched before leaving is stranded by the unmapping.
        // Its own try: it is not attendance, and a failure here (script 106 not applied yet) must not lose the
        // night's summary below. It is idempotent, so the next night applies whatever this one could not.
        try
        {
            var leavers = await _employees.ApplyDueTerminationsAsync();
            if (leavers.EmployeesApplied > 0)
                _logger.LogWarning(
                    "Terminations applied for {Count} leaver(s): {Disabled} login(s) disabled, {Kept} kept, {Branches} branch-manager post(s) vacated, {Pins} PIN mapping(s) removed; {Steps} open request step(s) still wait on them and {Open} open request(s) were raised for them (reported, not changed).\n{Summary}",
                    leavers.EmployeesApplied, leavers.UsersDisabled, leavers.UsersKept, leavers.BranchManagersCleared,
                    leavers.PinMappingsRemoved, leavers.StepsWaiting, leavers.OpenRequests, leavers.Summary);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "The leavers' sweep (hr.usp_Employee_ApplyDueTerminations, docs/106_qa3_webhr.sql) failed; it runs again tomorrow night.");
        }

        _logger.LogInformation(
            "Nightly attendance: processed {Days} employee-day(s), marked {Absentees} absentee(s) for {Yesterday:yyyy-MM-dd}, reclassified {Leave} day(s) as approved leave in {Period}, applied {Applied} exit permission(s) and stamped {Overtime} overtime request(s) to attendance.",
            processed.EmployeeDaysProcessed, absentees.AbsenteesMarked, yesterday, leave.DaysMarkedAsLeave, period, applied.PermissionsApplied, overtimeStamped.Stamped);

        /* QA3 ROS-2 (unit C): THE ROSTER SAFETY NET. Approving a roster month re-derives its days at once (RequestService);
           this catches what that missed - an approval whose re-derivation failed, one closed by another path, a month
           approved again, or one no longer approved - by the month's RederivedAt marker. After the reconciler, which may
           just have activated a month. Idempotent: an ordinary night finds nothing. */
        var rosterMonths = await _roster.RederivePendingMonthsAsync();
        if (rosterMonths.MonthsRederived > 0 || rosterMonths.MonthsFailed > 0)
            _logger.Log(rosterMonths.MonthsFailed > 0 ? LogLevel.Error : LogLevel.Information,
                "Roster safety net: {Done} approved roster month(s) derived again from their roster, {Failed} failed{FirstError}.",
                rosterMonths.MonthsRederived, rosterMonths.MonthsFailed,
                rosterMonths.FirstError is null ? string.Empty : $" (first: {rosterMonths.FirstError})");

        /* Script 125: a roster rebuilt from attendance whose last step (working the month out again, excusing its late
           arrivals when the owner asked) did not complete when it was saved - finished here, after the safety net above
           (which may just have derived the month: the finish then only excuses). Its own try: a failure (script 125 not
           applied yet) must not lose the night; the run stays unfinished and is tried again tomorrow. */
        try
        {
            var rebuilds = await _rebuilds.FinishPendingAsync();
            if (rebuilds.RunsFinished > 0 || rebuilds.RunsFailed > 0)
                _logger.Log(rebuilds.RunsFailed > 0 ? LogLevel.Error : LogLevel.Information,
                    "Roster rebuilds: {Done} unfinished rebuild(s) finished, {Failed} failed{FirstError}.",
                    rebuilds.RunsFinished, rebuilds.RunsFailed,
                    rebuilds.FirstError is null ? string.Empty : $" (first: {rebuilds.FirstError})");

            // Script 131: a rebuilt roster changes what the automatic rule reads (whose shift keeps an after-midnight punch).
            // The runs finished here are not named, and a rebuild is of a past month: the rule again from the first day of
            // last month to yesterday, for everybody. It never throws, and does nothing while the rule is off.
            if (rebuilds.RunsFinished > 0)
                await _punches.AfterChangeAsync(new DateTime(today.Year, today.Month, 1).AddMonths(-1), yesterday, null, null, null,
                    "the roster rebuilds finished tonight");
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Finishing roster rebuilds (attendance.usp_RosterRebuild_FinishPending, docs/125_roster_rebuild_from_attendance.sql) failed; it runs again tomorrow night.");
        }

        if (reconciled.Repaired.Count > 0)
        {
            _logger.LogWarning(
                "Approval-effect reconciler: applied the missing effects of {Count} approved request(s): {RequestIds}. These closed without them, which should not happen — check how they were approved.",
                reconciled.Repaired.Count, string.Join(", ", reconciled.Repaired));
        }

        // NOT lumped in with the repaired count. These were asked and still did not land, so they are
        // the ones a person has to look at — most likely a swap whose rostered day no longer exists.
        if (reconciled.StillUnapplied.Count > 0)
        {
            _logger.LogError(
                "Approval-effect reconciler: {Count} approved request(s) STILL have no effect after a repair attempt and need looking at by hand: {RequestIds}.",
                reconciled.StillUnapplied.Count, string.Join(", ", reconciled.StillUnapplied));
        }
    }
}
