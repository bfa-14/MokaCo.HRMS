using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Report;
using MokaCo.HRMS.Repository.Attendance;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.HR;

namespace MokaCo.HRMS.Repository.Report;

/// <summary>
/// Dapper access for the printable reports via the report.usp_Report_* stored procedures.
///
/// Every one of these procedures returns TWO result sets — the header, then the rows — so every
/// method here reads BOTH with QueryMultiple. Reading only the first would leave a titled report
/// with no data; reading only the second would leave an anonymous table nobody can date. The
/// procedures are read-only: reports change nothing.
/// </summary>
public class ReportRepository : IReportRepository
{
    private readonly IDbConnectionFactory _factory;
    public ReportRepository(IDbConnectionFactory factory) => _factory = factory;

    /// <summary>
    /// The monthly sheet. UnpaidAbsenceDays — "the deduction", the column HR looks at hardest — is replaced by
    /// the payslip's own short-days figure (QA3 REL-15, <see cref="UnpaidAbsence"/>): the report procedure's
    /// "Absent − leave usage" counted leave twice since script 76, and the procedure is a stale copy (CON-7).
    /// </summary>
    public async Task<ReportResult<MonthlyAttendanceHeader, MonthlyAttendanceRow>> GetMonthlyAttendanceAsync(string periodYearMonth, int? branchId)
    {
        using var db = _factory.Create();
        ReportResult<MonthlyAttendanceHeader, MonthlyAttendanceRow> report;
        // Both result sets are read, and the reader closed, before the connection is asked anything else.
        using (var multi = await db.QueryMultipleAsync(
            "report.usp_Report_MonthlyAttendance",
            new { PeriodYearMonth = periodYearMonth, BranchId = branchId },
            commandType: CommandType.StoredProcedure))
        {
            report = new ReportResult<MonthlyAttendanceHeader, MonthlyAttendanceRow>
            {
                Header = await multi.ReadSingleAsync<MonthlyAttendanceHeader>(),
                Rows = (await multi.ReadAsync<MonthlyAttendanceRow>()).ToList(),
            };
        }
        // Script 124: somebody set to "No salary, attendance or roster" is not on the sheet (the procedure is a stale copy).
        report.Rows = ExemptEmployees.Without(report.Rows, await ExemptEmployees.ReadAsync(db), r => r.EmployeeId);
        UnpaidAbsence.Apply(report.Rows, await UnpaidAbsence.ReadAsync(db, periodYearMonth),
            r => r.EmployeeId, (r, days) => r.UnpaidAbsenceDays = days);
        return report;
    }

    /// <summary>The day sheet. Somebody set to "No salary, attendance or roster" is left out (script 124; the procedure is a stale copy).</summary>
    public async Task<ReportResult<DailyAttendanceHeader, DailyAttendanceRow>> GetDailyAttendanceAsync(DateTime workDate, int? branchId)
    {
        using var db = _factory.Create();
        ReportResult<DailyAttendanceHeader, DailyAttendanceRow> report;
        // Both result sets are read, and the reader closed, before the connection is asked anything else.
        using (var multi = await db.QueryMultipleAsync(
            "report.usp_Report_DailyAttendance",
            new { WorkDate = workDate, BranchId = branchId },
            commandType: CommandType.StoredProcedure))
        {
            report = new ReportResult<DailyAttendanceHeader, DailyAttendanceRow>
            {
                Header = await multi.ReadSingleAsync<DailyAttendanceHeader>(),
                Rows = (await multi.ReadAsync<DailyAttendanceRow>()).ToList(),
            };
        }
        report.Rows = ExemptEmployees.Without(report.Rows, await ExemptEmployees.ReadAsync(db), r => r.EmployeeId);
        return report;
    }

    public async Task<ReportResult<LeaveBalanceHeader, LeaveBalanceRow>> GetLeaveBalanceAsync(string asOfYearMonth, int? employeeId, int? branchId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "report.usp_Report_LeaveBalance",
            new { AsOfYearMonth = asOfYearMonth, EmployeeId = employeeId, BranchId = branchId },
            commandType: CommandType.StoredProcedure);

        return new ReportResult<LeaveBalanceHeader, LeaveBalanceRow>
        {
            Header = await multi.ReadSingleAsync<LeaveBalanceHeader>(),
            Rows = (await multi.ReadAsync<LeaveBalanceRow>()).ToList(),
        };
    }

    public Task<(WorkedTimeStandard Standard, IEnumerable<WorkedTimeEmployeeDay> Days)> GetWorkedTimeDaysAsync(DateTime from, DateTime to, int? branchId, int? employeeId)
        => MissingScriptException.GuardAsync(Scripts.WorkedTime113, "report.usp_Report_WorkedTime_Days", async () =>
        {
            using var db = _factory.Create();
            WorkedTimeStandard standard;
            List<WorkedTimeEmployeeDay> rows;
            // Both result sets are read, and the reader closed, before the connection is asked anything else.
            using (var multi = await db.QueryMultipleAsync(
                "report.usp_Report_WorkedTime_Days",
                new { From = from.Date, To = to.Date, BranchId = branchId, EmployeeId = employeeId },
                commandType: CommandType.StoredProcedure))
            {
                standard = await multi.ReadSingleAsync<WorkedTimeStandard>();
                rows = (await multi.ReadAsync<WorkedTimeEmployeeDay>()).ToList();
            }
            // Script 124: the calendar leaves out somebody set to "No salary, attendance or roster" (the procedure is script
            // 113's marker, so script 124 does not redefine it: trap 19); the report is built on this calendar.
            IEnumerable<WorkedTimeEmployeeDay> days = ExemptEmployees.Without(rows, await ExemptEmployees.ReadAsync(db), r => r.EmployeeId);
            return (standard, days);
        });

    public async Task<IEnumerable<WorkedTimePunchDay>> GetWorkedTimePunchDaysAsync(DateTime from, DateTime to, int? employeeId)
    {
        // Script 131: the same days with their punches read by attendance.fn_DayPunchRoles, as the day rule reads them (a
        // punch placed on the day before, a trusted check-out key, a repeat press set aside). The same parameters and
        // columns; without the script, script 117's procedure as before.
        try
        {
            return await PunchDaysWithAsync(Scripts.PunchPlacement131, "report.usp_Report_WorkedTime_PunchDaysRead", from, to, employeeId);
        }
        catch (MissingScriptException)
        {
            // Script 117: measured against the shift the first punch fits (its break, its length) - script 114's procedure
            // measured every such day as a day with no shift at all.
            return await PunchDaysWithAsync(Scripts.ShiftHours117, "report.usp_Report_WorkedTime_PunchDaysByShift", from, to, employeeId);
        }
    }

    private Task<IEnumerable<WorkedTimePunchDay>> PunchDaysWithAsync(string script, string procedure, DateTime from, DateTime to, int? employeeId)
        => MissingScriptException.GuardAsync(script, procedure, async () =>
        {
            using var db = _factory.Create();
            return await db.QueryAsync<WorkedTimePunchDay>(
                procedure,
                new { From = from.Date, To = to.Date, EmployeeId = employeeId },
                commandType: CommandType.StoredProcedure);
        });
}
