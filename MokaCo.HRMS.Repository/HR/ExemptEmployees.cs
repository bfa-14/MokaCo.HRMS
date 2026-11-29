using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.HR;

/// <summary>
/// WHO IS SET TO "NO SALARY, ATTENDANCE OR ROSTER" (script 124, hr.EMPLOYEE.IsExempt).
///
/// The numbered procedures leave such a person out themselves. A few readers exist in the repository only as stale
/// unnumbered copies of newer live procedures (CON-7: attendance.usp_Attendance_MonthlySummary_All and _MonthlyByBranch,
/// report.usp_Report_MonthlyAttendance and _DailyAttendance), so they are not redefined: the API drops the person's
/// rows from their answers instead, with the list hr.usp_Employee_GetExemptIds gives. Without script 124 nobody is
/// exempt (the column does not exist), so a missing procedure reads as an empty list.
/// </summary>
public static class ExemptEmployees
{
    public const string Procedure = "hr.usp_Employee_GetExemptIds";

    /// <summary>The ids of the exempt employees, on the caller's open connection; empty without script 124.</summary>
    public static async Task<IReadOnlySet<int>> ReadAsync(IDbConnection db)
    {
        try
        {
            return (await db.QueryAsync<int>(Procedure, commandType: CommandType.StoredProcedure)).ToHashSet();
        }
        catch (SqlException ex) when (MissingScriptException.IsMissingObject(ex.Number))
        {
            return new HashSet<int>();
        }
    }

    /// <summary>The rows whose employee is not in <paramref name="exempt"/>, in their order.</summary>
    public static List<T> Without<T>(IEnumerable<T> rows, IReadOnlySet<int> exempt, Func<T, int> employeeOf)
        => exempt.Count == 0 ? rows.ToList() : rows.Where(r => !exempt.Contains(employeeOf(r))).ToList();
}
