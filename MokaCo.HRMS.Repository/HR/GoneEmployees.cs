using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.HR;

/// <summary>
/// WHO IS GONE (script 134, hr.usp_Employee_GetGoneIds): the people removed from the employee list, and those whose last
/// day is before today in Beirut. Lists of people to choose from today leave them out where their own procedure is
/// another script's (trap 19), as <see cref="ExemptEmployees"/> does for the exempt. Without script 134 the list is
/// empty: nobody is left out, as before the script.
/// </summary>
public static class GoneEmployees
{
    public const string Procedure = "hr.usp_Employee_GetGoneIds";

    /// <summary>The ids of the people removed or gone before today, on the caller's connection; empty without script 134.</summary>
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
}
