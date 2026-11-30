using MokaCo.HRMS.Model.Attendance;

namespace MokaCo.HRMS.Repository.Attendance;

public interface IAttendanceRepository
{
    /* -- the processor -- */
    Task<ProcessResult> ProcessRawLogsAsync(DateTime? workDate);

    /// <summary>Whether the employee is set to "No salary, attendance or roster" (script 124; false without it).</summary>
    Task<bool> IsExemptAsync(int employeeId);

    /// <summary>
    /// Re-derives ONE day from all of its punches. The companion to a punch-interpretation change:
    /// the ordinary processor is incremental, so a day already built is never revisited when the
    /// rules for reading its punches change.
    /// </summary>
    Task<ProcessResult> ReprocessDayAsync(DateTime workDate);

    /// <summary>
    /// Re-derives every day from <paramref name="from"/> to <paramref name="to"/> (script 131: with the automatic rule and
    /// the days a punch moved on, under the processor's lock). Without script 131, script 76's day re-derive for each day
    /// from <paramref name="fallbackFrom"/> (default: <paramref name="from"/>), as before.
    /// </summary>
    Task<ProcessResult> ReprocessDaysAsync(DateTime from, DateTime to, DateTime? fallbackFrom = null);

    Task<MarkAbsenteesResult> MarkAbsenteesAsync(DateTime workDate);
    Task<MarkLeaveDaysResult> MarkLeaveDaysAsync(string periodYearMonth);

    /* -- reads -- */
    Task<IEnumerable<AttendanceRecord>> GetByDateRangeAsync(DateTime fromDate, DateTime toDate, int? employeeId, int? branchId, int? callerUserId = null);
    Task<AttendanceDetail?> GetByIdAsync(long attendanceId);
    /// <summary>One row per anomaly (late arrival / early departure at or beyond the tolerance, missing punch) of the days in range — script 77.</summary>
    Task<IEnumerable<AttendanceAnomaly>> GetAnomaliesAsync(DateTime fromDate, DateTime toDate, bool onlyUndecided, int? branchId, int? callerUserId = null);
    Task<IEnumerable<ExitVariance>> GetExitVariancesAsync(DateTime fromDate, DateTime toDate, bool onlyUndecided, int? callerUserId = null);

    /* -- HR overrides -- */
    Task<AttendanceRecord?> ManualUpsertAsync(ManualAttendanceRequest request);
    Task<AttendanceRecord?> SetExitApprovalAsync(long attendanceId, int exitApprovedMinutes, int? exitPermissionId, bool alsoSetActual, string? hrNote, bool clearHrApproval = false);
    Task<AttendanceRecord?> SetExitDispositionAsync(long attendanceId, string disposition, int? exitLeaveMinutesOverride, string? hrNote);
    Task<AttendanceRecord?> HrAdjustDayAsync(long attendanceId, int? workedMinutes, decimal? dayFraction, string? status, string hrNote, int? modifiedBy);

    /* -- anomaly decisions (script 77) -- */
    Task<AnomalyDecisionResult?> DecideAnomalyAsync(long anomalyId, string decision, DateTime? correctedTimeUtc, string? note, int? decidedByUserId);
    Task<AnomalyDecideAllResult> DecideAllAnomaliesAsync(string periodYearMonth, string decision, int? branchId, string? note, int? decidedByUserId);

    /* -- payroll interface -- */
    Task<PayrollReadiness> GetPayrollReadinessAsync(string periodYearMonth);
    Task<AttendanceSummary?> GetMonthlySummaryAsync(int employeeId, string periodYearMonth);
    Task<IEnumerable<AttendanceSummary>> GetMonthlySummaryAllAsync(string periodYearMonth);
    Task<IEnumerable<AttendanceBranchSummary>> GetMonthlyByBranchAsync(string periodYearMonth, int? employeeId);

    /* -- roster sign-off -- */

    /// <summary>
    /// Where one branch-month of roster has got to. NULL when no row exists yet, which is the
    /// ordinary state of a month nobody has put up for approval — not an error, and not a "Draft"
    /// this layer should invent on the procedure's behalf.
    /// </summary>
    Task<RosterMonthStatus?> GetRosterMonthAsync(int branchId, DateTime monthDate);

    /// <summary>Employee-days with punches but no record because the approved roster has no row for them (SQL 83).</summary>
    Task<IEnumerable<WorkedWithoutRoster>> GetWorkedWithoutRosterAsync(DateTime fromDate, DateTime toDate, int? branchId, int? callerUserId = null);

    /// <summary>
    /// The same days with their state and whether the caller may decide each (script 108). Throws
    /// <see cref="Common.MissingScriptException"/> while that script is not applied.
    /// </summary>
    Task<IEnumerable<UnrosteredDay>> GetUnrosteredDaysAsync(DateTime fromDate, DateTime toDate, int? branchId, int? employeeId, int? callerUserId);

    /// <summary>The decision on one such day: a shift, a rest day worked, or not work (script 108).</summary>
    Task<UnrosteredDayDecisionResult> DecideUnrosteredDayAsync(UnrosteredDayDecisionRequest request, int? callerUserId);

    /// <summary>A dismissal taken back (script 108).</summary>
    Task ReopenUnrosteredDayAsync(int employeeId, DateTime workDate, int? callerUserId);

    /// <summary>D9: the unknown device users, one line per (device, PIN).</summary>
    Task<IEnumerable<QuarantinedDeviceUser>> GetDeviceQuarantineAsync(int? branchId);

    /// <summary>D9: enrol the PIN to the employee, hand over the quarantined punches and REPLAY them into their days.</summary>
    Task<QuarantineMapResult> MapQuarantinedDeviceUserAsync(QuarantineMapRequest request, int actedByUserId);

    /// <summary>QA3: set aside the waiting punches of a PIN that belongs to nobody, with the reason.</summary>
    Task<QuarantineDismissResult> DismissQuarantinedDeviceUserAsync(QuarantineDismissRequest request, int actedByUserId);
}
