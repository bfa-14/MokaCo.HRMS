using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.HR;

namespace MokaCo.HRMS.Repository.Attendance;

/// <summary>
/// Dapper access for processed attendance via the attendance.usp_Attendance_* stored procedures.
/// Every calculation — paired intervals, break handling, day fraction, exit variance — lives in
/// those procedures, so a manual day, a corrected day and a machine-read day are all measured by
/// exactly the same rules. This class must not add arithmetic of its own.
/// </summary>
public class AttendanceRepository : IAttendanceRepository
{
    private readonly IDbConnectionFactory _factory;
    public AttendanceRepository(IDbConnectionFactory factory) => _factory = factory;

    public async Task<bool> IsExemptAsync(int employeeId)
    {
        using var db = _factory.Create();
        return (await ExemptEmployees.ReadAsync(db)).Contains(employeeId);
    }

    /// <summary>
    /// The processor and the day re-derive wait up to 15 seconds for the processor's lock; with script 131 they also work
    /// out the punches' days (the automatic rule) and the days a punch moved on. A long night or a month of re-processing
    /// takes longer than Dapper's 30-second default.
    /// </summary>
    public const int ProcessTimeoutSeconds = 300;
    public const int ReprocessTimeoutSeconds = 600;

    /// <summary>
    /// Script 131's processor first (attendance.usp_Attendance_ProcessPunches: the same parameters and result as
    /// production's usp_Attendance_ProcessRawLogs, which it runs unchanged between the automatic rule and the re-derive of
    /// the days a punch moved on); on a database without the script, production's processor as before. Processing never
    /// stops because a database is behind: the startup check (SchemaCheck) and /health name the missing script.
    /// </summary>
    public static async Task<T> OrBefore131Async<T>(string procedure, Func<Task<T>> current, Func<Task<T>> before)
    {
        try
        {
            return await MissingScriptException.GuardAsync(Scripts.PunchPlacement131, procedure, current);
        }
        catch (MissingScriptException)
        {
            return await before();
        }
    }

    /// <summary>
    /// Turns unprocessed raw punches into employee-day records. Passing no date consumes EVERYTHING
    /// outstanding, which is what the nightly job does. It never touches a manual row, and it leaves
    /// punches on unresolved PINs unprocessed rather than losing them.
    /// </summary>
    public Task<ProcessResult> ProcessRawLogsAsync(DateTime? workDate)
        => OrBefore131Async(
            "attendance.usp_Attendance_ProcessPunches",
            () => ProcessWithAsync("attendance.usp_Attendance_ProcessPunches", workDate, ProcessTimeoutSeconds),
            () => ProcessWithAsync("attendance.usp_Attendance_ProcessRawLogs", workDate, null));

    private async Task<ProcessResult> ProcessWithAsync(string procedure, DateTime? workDate, int? timeoutSeconds)
    {
        using var db = _factory.Create();

        // The result set keeps its one column (INSERT-EXEC callers rely on that shape); the count of days that had
        // already been processed — late-arriving punches — comes back through an OUTPUT parameter (SQL 83, D6).
        var parameters = new DynamicParameters();
        parameters.Add("WorkDate", workDate, DbType.Date);
        parameters.Add("LateDaysOut", dbType: DbType.Int32, direction: ParameterDirection.Output);

        var result = await db.QuerySingleAsync<ProcessResult>(
            procedure, parameters, commandType: CommandType.StoredProcedure, commandTimeout: timeoutSeconds);
        result.LateDaysReprocessed = parameters.Get<int?>("LateDaysOut") ?? 0;
        return result;
    }

    /// <summary>
    /// RE-derives one day from ALL of its punches, rather than only the unconsumed ones.
    ///
    /// This is the companion to a settings change. <see cref="ProcessRawLogsAsync"/> is incremental
    /// by design — it consumes what is outstanding — so a day already processed under one
    /// interpretation is never revisited when that interpretation changes. Switching punch direction
    /// to Alternate, or adjusting the debounce window, therefore means nothing to yesterday until
    /// this is run against it.
    ///
    /// Manual and corrected rows stay untouched: a human's decision about a day outranks any amount
    /// of re-derivation.
    /// </summary>
    public Task<ProcessResult> ReprocessDayAsync(DateTime workDate) => ReprocessDaysAsync(workDate, workDate);

    /// <summary>
    /// Re-derives every day of a span. Script 131's attendance.usp_Attendance_ReprocessDays first: the automatic rule for
    /// the span and a day either side, script 76's usp_Attendance_ReprocessDay for each day, then every day a punch moved
    /// on and the day after each - under the processor's lock, so a busy processor refuses it ("Attendance is being
    /// processed"). On a database without the script, usp_Attendance_ReprocessDay for each day from
    /// <paramref name="fallbackFrom"/> (default: <paramref name="from"/>) to <paramref name="to"/>, as before.
    /// </summary>
    public Task<ProcessResult> ReprocessDaysAsync(DateTime from, DateTime to, DateTime? fallbackFrom = null)
        => OrBefore131Async(
            "attendance.usp_Attendance_ReprocessDays",
            async () =>
            {
                using var db = _factory.Create();
                return await db.QuerySingleAsync<ProcessResult>(
                    "attendance.usp_Attendance_ReprocessDays",
                    new { From = from.Date, To = to.Date },
                    commandType: CommandType.StoredProcedure,
                    commandTimeout: ReprocessTimeoutSeconds);
            },
            async () =>
            {
                var total = new ProcessResult();
                for (var day = (fallbackFrom ?? from).Date; day <= to.Date; day = day.AddDays(1))
                {
                    using var db = _factory.Create();
                    var one = await db.QuerySingleAsync<ProcessResult>(
                        "attendance.usp_Attendance_ReprocessDay",
                        new { WorkDate = day },
                        commandType: CommandType.StoredProcedure);
                    total.EmployeeDaysProcessed += one.EmployeeDaysProcessed;
                    total.LateDaysReprocessed += one.LateDaysReprocessed;
                }
                return total;
            });

    /// <summary>
    /// Writes records for people who were rostered but produced NO punches at all. The processor only
    /// sees days that have punches, so without this a fully-absent employee would have no record and
    /// payroll would never know they were missing. Run it AFTER the processor.
    /// </summary>
    public async Task<MarkAbsenteesResult> MarkAbsenteesAsync(DateTime workDate)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<MarkAbsenteesResult>(
            "attendance.usp_Attendance_MarkAbsentees",
            new { WorkDate = workDate },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>Reclassifies absences that are covered by APPROVED leave, so they are not deducted as if nobody knew.</summary>
    public async Task<MarkLeaveDaysResult> MarkLeaveDaysAsync(string periodYearMonth)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<MarkLeaveDaysResult>(
            "attendance.usp_Attendance_MarkLeaveDays",
            new { PeriodYearMonth = periodYearMonth },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<AttendanceRecord>> GetByDateRangeAsync(DateTime fromDate, DateTime toDate, int? employeeId, int? branchId, int? callerUserId = null)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<AttendanceRecord>(
            "attendance.usp_Attendance_GetByDateRange",
            new { FromDate = fromDate, ToDate = toDate, EmployeeId = employeeId, BranchId = branchId, CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// One day plus the PAIRED intervals behind it (two result sets). The intervals are the audit
    /// trail for WorkedMinutes — they are what let a human see WHY the number is what it is.
    /// </summary>
    public async Task<AttendanceDetail?> GetByIdAsync(long attendanceId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "attendance.usp_Attendance_GetById",
            new { AttendanceId = attendanceId },
            commandType: CommandType.StoredProcedure);

        var detail = await multi.ReadSingleOrDefaultAsync<AttendanceDetail>();
        if (detail is null)
            return null;

        detail.Intervals = (await multi.ReadAsync<AttendanceInterval>()).ToList();
        return detail;
    }

    public async Task<IEnumerable<AttendanceAnomaly>> GetAnomaliesAsync(DateTime fromDate, DateTime toDate, bool onlyUndecided, int? branchId, int? callerUserId = null)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<AttendanceAnomaly>(
            "attendance.usp_Attendance_GetAnomalies",
            new { FromDate = fromDate, ToDate = toDate, OnlyUndecided = onlyUndecided, BranchId = branchId, CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// HR's ruling on one anomaly. The procedure stores it and re-derives the day itself (ComputeDay,
    /// or the manual path for a manual day / a correction), so the figures that come back already
    /// carry the decision. Its refusals arrive as SqlException 50000 with the sentence to show.
    /// </summary>
    public async Task<AnomalyDecisionResult?> DecideAnomalyAsync(long anomalyId, string decision, DateTime? correctedTimeUtc, string? note, int? decidedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<AnomalyDecisionResult>(
            "attendance.usp_Anomaly_Decide",
            new
            {
                AnomalyId = anomalyId,
                Decision = decision,
                CorrectedTimeUtc = correctedTimeUtc,
                Note = note,
                DecidedByUserId = decidedByUserId
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<AnomalyDecideAllResult> DecideAllAnomaliesAsync(string periodYearMonth, string decision, int? branchId, string? note, int? decidedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<AnomalyDecideAllResult>(
            "attendance.usp_Anomaly_DecideAll",
            new
            {
                PeriodYearMonth = periodYearMonth,
                Decision = decision,
                BranchId = branchId,
                Note = note,
                DecidedByUserId = decidedByUserId
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<ExitVariance>> GetExitVariancesAsync(DateTime fromDate, DateTime toDate, bool onlyUndecided, int? callerUserId = null)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<ExitVariance>(
            "attendance.usp_Attendance_GetExitVariances",
            new { FromDate = fromDate, ToDate = toDate, OnlyUndecided = onlyUndecided, CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<AttendanceRecord?> ManualUpsertAsync(ManualAttendanceRequest request)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<AttendanceRecord>(
            "attendance.usp_Attendance_ManualUpsert",
            new
            {
                request.EmployeeId,
                request.WorkDate,
                request.FirstInUtc,
                request.LastOutUtc,
                request.ExitMinutes,
                request.ExitApprovedMins,
                request.Status,
                request.BranchId,
                request.HrNote
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>Records what was AUTHORISED. It never overwrites what the punches observed — the procedure keeps the two apart.</summary>
    public async Task<AttendanceRecord?> SetExitApprovalAsync(long attendanceId, int exitApprovedMinutes, int? exitPermissionId, bool alsoSetActual, string? hrNote, bool clearHrApproval = false)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<AttendanceRecord>(
            "attendance.usp_Attendance_SetExitApproval",
            new
            {
                AttendanceId = attendanceId,
                ExitApprovedMinutes = exitApprovedMinutes,
                ExitPermissionId = exitPermissionId,
                AlsoSetActual = alsoSetActual,
                HrNote = hrNote,
                ClearHrApproval = clearHrApproval
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>HR's ruling on the difference. Until this is set, payroll will not run for the period.</summary>
    public async Task<AttendanceRecord?> SetExitDispositionAsync(long attendanceId, string disposition, int? exitLeaveMinutesOverride, string? hrNote)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<AttendanceRecord>(
            "attendance.usp_Attendance_SetExitDisposition",
            new
            {
                AttendanceId = attendanceId,
                Disposition = disposition,
                ExitLeaveMinutesOverride = exitLeaveMinutesOverride,
                HrNote = hrNote
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<AttendanceRecord?> HrAdjustDayAsync(long attendanceId, int? workedMinutes, decimal? dayFraction, string? status, string hrNote, int? modifiedBy)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<AttendanceRecord>(
            "attendance.usp_Attendance_HrAdjustDay",
            new
            {
                AttendanceId = attendanceId,
                WorkedMinutes = workedMinutes,
                DayFraction = dayFraction,
                Status = status,
                HrNote = hrNote,
                ModifiedBy = modifiedBy
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// Script 108's answer (every count, the unrostered days among them). On a database that does not
    /// have that script yet, script 103's eleven columns: the page still opens, without the eighth count.
    /// </summary>
    public async Task<PayrollReadiness> GetPayrollReadinessAsync(string periodYearMonth)
    {
        using var db = _factory.Create();
        try
        {
            return await db.QuerySingleAsync<PayrollReadiness>(
                "attendance.usp_PayrollReadiness_Get",
                new { PeriodYearMonth = periodYearMonth },
                commandType: CommandType.StoredProcedure);
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return await db.QuerySingleAsync<PayrollReadiness>(
                "attendance.usp_Attendance_PayrollReadiness",
                new { PeriodYearMonth = periodYearMonth },
                commandType: CommandType.StoredProcedure);
        }
    }

    /// <summary>
    /// One employee's month. UnpaidAbsenceDays is replaced by the payslip's own short-days figure (QA3 REL-15 —
    /// see <see cref="UnpaidAbsence"/>): the procedure's "Absent − leave usage" counted leave twice since script 76.
    /// </summary>
    public async Task<AttendanceSummary?> GetMonthlySummaryAsync(int employeeId, string periodYearMonth)
    {
        using var db = _factory.Create();
        var summary = await db.QuerySingleOrDefaultAsync<AttendanceSummary>(
            "attendance.usp_Attendance_MonthlySummary",
            new { EmployeeId = employeeId, PeriodYearMonth = periodYearMonth },
            commandType: CommandType.StoredProcedure);
        if (summary is not null)
            UnpaidAbsence.Apply(new[] { summary }, await UnpaidAbsence.ReadAsync(db, periodYearMonth, employeeId),
                s => s.EmployeeId, (s, days) => s.UnpaidAbsenceDays = days);
        return summary;
    }

    /// <summary>
    /// Everybody's month — UnpaidAbsenceDays replaced as in <see cref="GetMonthlySummaryAsync"/> (QA3 REL-15). Somebody set
    /// to "No salary, attendance or roster" is left out (script 124): the procedure is a stale copy, not redefined.
    /// </summary>
    public async Task<IEnumerable<AttendanceSummary>> GetMonthlySummaryAllAsync(string periodYearMonth)
    {
        using var db = _factory.Create();
        var rows = ExemptEmployees.Without(await db.QueryAsync<AttendanceSummary>(
            "attendance.usp_Attendance_MonthlySummary_All",
            new { PeriodYearMonth = periodYearMonth },
            commandType: CommandType.StoredProcedure), await ExemptEmployees.ReadAsync(db), s => s.EmployeeId);
        UnpaidAbsence.Apply(rows, await UnpaidAbsence.ReadAsync(db, periodYearMonth),
            s => s.EmployeeId, (s, days) => s.UnpaidAbsenceDays = days);
        return rows;
    }

    /// <summary>The month per employee and branch. Exempt people are left out (script 124), as in <see cref="GetMonthlySummaryAllAsync"/>.</summary>
    public async Task<IEnumerable<AttendanceBranchSummary>> GetMonthlyByBranchAsync(string periodYearMonth, int? employeeId)
    {
        using var db = _factory.Create();
        var rows = await db.QueryAsync<AttendanceBranchSummary>(
            "attendance.usp_Attendance_MonthlyByBranch",
            new { PeriodYearMonth = periodYearMonth, EmployeeId = employeeId },
            commandType: CommandType.StoredProcedure);
        return ExemptEmployees.Without(rows, await ExemptEmployees.ReadAsync(db), r => r.EmployeeId);
    }

    public async Task<RosterMonthStatus?> GetRosterMonthAsync(int branchId, DateTime monthDate)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<RosterMonthStatus>(
            "attendance.usp_RosterMonth_Get",
            new
            {
                BranchId = branchId,
                /* Normalised the same way RosterApprovalRepository normalises it. The status of a
                   month and the request raised on it must be looked up under one date, or the
                   banner reads Draft for a month that is actually pending. */
                MonthDate = new DateTime(monthDate.Year, monthDate.Month, 1),
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<WorkedWithoutRoster>> GetWorkedWithoutRosterAsync(DateTime fromDate, DateTime toDate, int? branchId, int? callerUserId = null)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<WorkedWithoutRoster>(
            "attendance.usp_Attendance_GetWorkedWithoutRoster",
            new { FromDate = fromDate.Date, ToDate = toDate.Date, BranchId = branchId, CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<UnrosteredDay>> GetUnrosteredDaysAsync(DateTime fromDate, DateTime toDate, int? branchId, int? employeeId, int? callerUserId)
    {
        using var db = _factory.Create();
        return await MissingScriptException.GuardAsync(Scripts.Unrostered108, "attendance.usp_UnrosteredDay_GetList",
            () => db.QueryAsync<UnrosteredDay>(
                "attendance.usp_UnrosteredDay_GetList",
                new { FromDate = fromDate.Date, ToDate = toDate.Date, BranchId = branchId, EmployeeId = employeeId, CallerUserId = callerUserId },
                commandType: CommandType.StoredProcedure));
    }

    public async Task<UnrosteredDayDecisionResult> DecideUnrosteredDayAsync(UnrosteredDayDecisionRequest request, int? callerUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<UnrosteredDayDecisionResult>(
            "attendance.usp_UnrosteredDay_Decide",
            new
            {
                request.EmployeeId,
                WorkDate = request.WorkDate.Date,
                request.Decision,
                request.ShiftId,
                request.Note,
                CallerUserId = callerUserId,
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task ReopenUnrosteredDayAsync(int employeeId, DateTime workDate, int? callerUserId)
    {
        using var db = _factory.Create();
        await db.ExecuteAsync(
            "attendance.usp_UnrosteredDay_Reopen",
            new { EmployeeId = employeeId, WorkDate = workDate.Date, CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<QuarantinedDeviceUser>> GetDeviceQuarantineAsync(int? branchId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<QuarantinedDeviceUser>(
            "attendance.usp_DevicePunchQuarantine_GetAll",
            new { BranchId = branchId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<QuarantineMapResult> MapQuarantinedDeviceUserAsync(QuarantineMapRequest request, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<QuarantineMapResult>(
            "attendance.usp_DevicePunchQuarantine_MapToEmployee",
            new { request.DeviceId, EnrollPin = request.EnrollPin.Trim(), request.EmployeeId, ActedByUserId = actedByUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<QuarantineDismissResult> DismissQuarantinedDeviceUserAsync(QuarantineDismissRequest request, int actedByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleAsync<QuarantineDismissResult>(
            "attendance.usp_DevicePunchQuarantine_Dismiss",
            new { request.DeviceId, EnrollPin = request.EnrollPin.Trim(), Note = request.Note.Trim(), ActedByUserId = actedByUserId },
            commandType: CommandType.StoredProcedure);
    }
}
