using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.HR;

/// <summary>
/// WHO IS SET TO "NO SALARY, ATTENDANCE OR ROSTER" (script 124, hr.EMPLOYEE.IsExempt).
///
/// The numbered procedures leave such a person out themselves. A few readers may not be redefined by script 124: stale
/// unnumbered copies of newer live procedures (CON-7: attendance.usp_Attendance_MonthlySummary_All and _MonthlyByBranch,
/// report.usp_Report_MonthlyAttendance and _DailyAttendance), production's own raw punch list (attendance.usp_RawLog_GetByDate)
/// and other scripts' markers (trap 19: the leader candidates, the worked time calendar, the roster's leave days). The API
/// drops the person's rows from their answers instead, with the list hr.usp_Employee_GetExemptIds gives. Without script
/// 124 nobody is exempt (the column does not exist), so a missing procedure reads as an empty list.
/// </summary>
public static class ExemptEmployees
{
    public const string Procedure = "hr.usp_Employee_GetExemptIds";

    /// <summary>The ids of the exempt employees, on the caller's connection (and transaction); empty without script 124.</summary>
    public static async Task<IReadOnlySet<int>> ReadAsync(IDbConnection db, IDbTransaction? tx = null)
    {
        try
        {
            return (await db.QueryAsync<int>(Procedure, transaction: tx, commandType: CommandType.StoredProcedure)).ToHashSet();
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new HashSet<int>();
        }
    }

    /// <summary>The rows whose employee is not in <paramref name="exempt"/>, in their order.</summary>
    public static List<T> Without<T>(IEnumerable<T> rows, IReadOnlySet<int> exempt, Func<T, int> employeeOf)
        => exempt.Count == 0 ? rows.ToList() : rows.Where(r => !exempt.Contains(employeeOf(r))).ToList();

    /// <summary>
    /// A comma-separated list of employee ids ('10,11,12') without the exempt ones: the ids kept (each once, in their
    /// order) and how many exempt people the list named. The roster's bulk generation skips such a person without a
    /// word and used to count him as processed.
    /// </summary>
    public static (string Kept, int Skipped) SplitIds(string employeeIds, IReadOnlySet<int> exempt)
    {
        var ids = (employeeIds ?? string.Empty)
            .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(v => int.TryParse(v, out var id) ? id : (int?)null)
            .Where(id => id is not null)
            .Select(id => id!.Value)
            .Distinct()
            .ToList();
        var kept = ids.Where(id => !exempt.Contains(id)).ToList();
        return (string.Join(',', kept), ids.Count - kept.Count);
    }

    public const string PinsProcedure = "hr.usp_Employee_GetExemptPins";

    /// <summary>
    /// The device PINs enrolled for exempt employees (attendance.EMPLOYEE_DEVICE), on the caller's connection: a punch on
    /// one of them that reached no employee is still theirs. Empty without script 124 (or a copy of it from before the
    /// procedure).
    /// </summary>
    public static async Task<IReadOnlySet<(int DeviceId, string Pin)>> ReadPinsAsync(IDbConnection db, IDbTransaction? tx = null)
    {
        try
        {
            var pins = await db.QueryAsync<(int DeviceId, string Pin)>(PinsProcedure, transaction: tx, commandType: CommandType.StoredProcedure);
            return pins.ToHashSet();
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new HashSet<(int, string)>();
        }
    }

    /// <summary>
    /// The punches that are nobody's exempt punch, in their order: a punch of an exempt employee is dropped, and so is a
    /// punch that reached no employee on a PIN enrolled for one on that device. PINs are strings: '0042' is not '42'; they
    /// are compared as SQL Server compares them (trailing blanks and letter case ignored), as readiness does.
    /// </summary>
    public static List<RawPunch> WithoutPunches(IEnumerable<RawPunch> rows, IReadOnlySet<int> exempt, IReadOnlySet<(int DeviceId, string Pin)> pins)
    {
        if (exempt.Count == 0 && pins.Count == 0)
            return rows.ToList();
        var keys = pins.Select(p => (p.DeviceId, PinKey(p.Pin))).ToHashSet();
        return rows.Where(r => r.EmployeeId is { } id ? !exempt.Contains(id) : !keys.Contains((r.DeviceId, PinKey(r.EnrollPin)))).ToList();
    }

    private static string PinKey(string? pin) => (pin ?? string.Empty).TrimEnd().ToUpperInvariant();
}
