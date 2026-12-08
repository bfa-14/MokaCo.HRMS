using System.Data;
using Dapper;
using MokaCo.HRMS.Model.HR;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.HR;

/// <summary>Dapper access for employees via the hr.usp_Employee_* stored procedures.</summary>
public class EmployeeRepository : IEmployeeRepository
{
    private readonly IDbConnectionFactory _factory;
    public EmployeeRepository(IDbConnectionFactory factory) => _factory = factory;

    public async Task<IEnumerable<EmployeeListItem>> GetAllAsync(int? callerUserId = null)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<EmployeeListItem>(
            "hr.usp_Employee_GetAll",
            new { CallerUserId = callerUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<EmployeeProfile?> GetProfileAsync(int employeeId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "hr.usp_Employee_GetProfile",
            new { EmployeeId = employeeId },
            commandType: CommandType.StoredProcedure);

        var profile = await multi.ReadSingleOrDefaultAsync<EmployeeProfile>();
        if (profile is null)
            return null;

        profile.SalaryComponents = (await multi.ReadAsync<SalaryComponentLine>()).ToList();
        return profile;
    }

    public async Task<int> CreateAsync(
        int? userId, int branchId, int departmentId, int positionId, string fullName,
        string? nationalId, string? nssfNumber, DateTime hireDate, int? createdBy,
        string? email, string? phoneNumber, string? preferredLanguage, int? approvalTier)
    {
        using var db = _factory.Create();
        return await db.ExecuteScalarAsync<int>(
            "hr.usp_Employee_Create",
            new
            {
                UserId = userId,
                BranchId = branchId,
                DepartmentId = departmentId,
                PositionId = positionId,
                FullName = fullName,
                NationalId = nationalId,
                NssfNumber = nssfNumber,
                HireDate = hireDate,
                CreatedBy = createdBy,
                Email = email,
                PhoneNumber = phoneNumber,
                PreferredLanguage = preferredLanguage,
                // QA3 LEAD-1 (SQL 106): null = the lowest tier of the dictionary, decided by the procedure — never 1 (the head).
                ApprovalTier = approvalTier
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task UpdateAsync(
        int employeeId, int branchId, int departmentId, int positionId, string fullName,
        string? nationalId, string? nssfNumber, DateTime hireDate, DateTime? terminationDate, int? modifiedBy,
        string? email, string? phoneNumber, string? preferredLanguage, DateTime? branchEffectiveFrom)
    {
        using var db = _factory.Create();
        await db.ExecuteAsync(
            "hr.usp_Employee_Update",
            new
            {
                EmployeeId = employeeId,
                BranchId = branchId,
                DepartmentId = departmentId,
                PositionId = positionId,
                FullName = fullName,
                NationalId = nationalId,
                NssfNumber = nssfNumber,
                HireDate = hireDate,
                TerminationDate = terminationDate,
                ModifiedBy = modifiedBy,
                Email = email,
                PhoneNumber = phoneNumber,
                PreferredLanguage = preferredLanguage,
                // Only read by the procedure when the branch changes: the transfer's effective date (SQL 85, D7).
                BranchEffectiveFrom = branchEffectiveFrom?.Date
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<EmployeeBranchHistoryRow>> GetBranchHistoryAsync(int employeeId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<EmployeeBranchHistoryRow>(
            "hr.usp_EmployeeBranchHistory_Get",
            new { EmployeeId = employeeId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task CancelFutureTransferAsync(int employeeBranchHistoryId, int? actedByUserId)
    {
        using var db = _factory.Create();
        await db.ExecuteAsync(
            "hr.usp_EmployeeBranchHistory_CancelFuture",
            new { EmployeeBranchHistoryId = employeeBranchHistoryId, ActedByUserId = actedByUserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task SoftDeleteAsync(int employeeId, int? modifiedBy)
    {
        using var db = _factory.Create();
        await db.ExecuteAsync(
            "hr.usp_Employee_SoftDelete",
            new { EmployeeId = employeeId, ModifiedBy = modifiedBy },
            commandType: CommandType.StoredProcedure);
    }

    // ---- employee <-> user account linking ----

    public async Task<IEnumerable<EmployeeLoginStatus>> GetLoginStatusAsync(bool onlyMissing)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<EmployeeLoginStatus>(
            "hr.usp_Employee_GetLoginStatus",
            new { OnlyMissing = onlyMissing },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<EmployeeUserLinkResult?> LinkUserAsync(int employeeId, int userId, int? actedBy)
    {
        using var db = _factory.Create();
        // The procedure RAISERRORs (not found / already linked to someone else) — that surfaces as a
        // SqlException the service maps to a 400 with the message intact; on success it returns one row.
        return await db.QuerySingleOrDefaultAsync<EmployeeUserLinkResult>(
            "hr.usp_Employee_LinkUser",
            new { EmployeeId = employeeId, UserId = userId, ActedBy = actedBy },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<EmployeeUserUnlinkResult> UnlinkUserAsync(int employeeId, int? actedBy)
    {
        using var db = _factory.Create();
        // The procedure never raises — it always returns exactly one row describing what the unlink cost.
        return await db.QuerySingleAsync<EmployeeUserUnlinkResult>(
            "hr.usp_Employee_UnlinkUser",
            new { EmployeeId = employeeId, ActedBy = actedBy },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<EmployeeApprovalTier?> SetApprovalTierAsync(int employeeId, int approvalTier)
    {
        using var db = _factory.Create();
        // RAISERRORs on a tier hr.APPROVAL_TIER does not have (SQL 106); on success returns the employee's new tier row.
        return await db.QuerySingleOrDefaultAsync<EmployeeApprovalTier>(
            "hr.usp_Employee_SetApprovalTier",
            new { EmployeeId = employeeId, ApprovalTier = approvalTier },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<EmployeeReportsTo?> SetReportsToAsync(int employeeId, int? reportsToEmployeeId)
    {
        using var db = _factory.Create();
        // RAISERRORs on a self-reference or a loop; on success returns the new manager + any login warning.
        return await db.QuerySingleOrDefaultAsync<EmployeeReportsTo>(
            "hr.usp_Employee_SetReportsTo",
            new { EmployeeId = employeeId, ReportsToEmployeeId = reportsToEmployeeId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<ReportingLineEntry>> GetReportingLineAsync(int employeeId)
    {
        using var db = _factory.Create();
        return await db.QueryAsync<ReportingLineEntry>(
            "hr.usp_Employee_GetReportingLine",
            new { EmployeeId = employeeId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<OrgTreeNode>> GetOrgTreeAsync()
    {
        using var db = _factory.Create();
        // Pre-sorted depth-first by the procedure — the caller renders in the order it comes back.
        return await db.QueryAsync<OrgTreeNode>(
            "hr.usp_Employee_GetOrgTree",
            commandType: CommandType.StoredProcedure);
    }

    public async Task<int> GetOrgMaxDepthAsync()
    {
        using var db = _factory.Create();
        // Single scalar: the deepest ReportsTo chain among current employees, 0 when nobody reports to anyone.
        return await db.ExecuteScalarAsync<int>(
            "hr.usp_Org_GetMaxDepth",
            commandType: CommandType.StoredProcedure);
    }

    public async Task<TerminationSweepResult> ApplyDueTerminationsAsync()
    {
        using var db = _factory.Create();
        // Always exactly one row (zeros on an ordinary night). Today is Beirut's, decided by the procedure.
        return await db.QuerySingleAsync<TerminationSweepResult>(
            "hr.usp_Employee_ApplyDueTerminations",
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<SwapCounterpartRow>> GetSwapCounterpartsAsync(int employeeId, int? callerUserId)
    {
        using var db = _factory.Create();
        return await ReadSwapCounterpartsAsync(db, null, employeeId, callerUserId);
    }

    /// <summary>
    /// hr.usp_Employee_GetSwapCounterparts without the people set to "No salary, attendance or roster" (script 134): they
    /// have no shift to swap, so are never offered as the other person (the procedure is script 106's marker: trap 19).
    /// The requester's own row always stays. On the caller's connection, so a test can read inside its own transaction.
    /// </summary>
    public static async Task<List<SwapCounterpartRow>> ReadSwapCounterpartsAsync(IDbConnection db, IDbTransaction? tx, int employeeId, int? callerUserId)
    {
        var rows = await db.QueryAsync<SwapCounterpartRow>(
            "hr.usp_Employee_GetSwapCounterparts",
            new { EmployeeId = employeeId, CallerUserId = callerUserId },
            tx,
            commandType: CommandType.StoredProcedure);
        var exempt = await ExemptEmployees.ReadAsync(db, tx);
        return rows.Where(r => r.IsRequester || !exempt.Contains(r.EmployeeId)).ToList();
    }

    public Task<EmployeeExemptResult> SetExemptAsync(int employeeId, bool isExempt, string? note, int? callerUserId)
        => MissingScriptException.GuardAsync(Scripts.OwnerExemption124, "hr.usp_Employee_SetExempt", async () =>
        {
            using var db = _factory.Create();
            return await db.QuerySingleAsync<EmployeeExemptResult>(
                "hr.usp_Employee_SetExempt",
                new { EmployeeId = employeeId, IsExempt = isExempt, CallerUserId = callerUserId, Note = note },
                commandType: CommandType.StoredProcedure);
        });

    public Task<IEnumerable<EmployeeExemptChange>> GetExemptHistoryAsync(int employeeId)
        => MissingScriptException.GuardAsync(Scripts.OwnerExemption124, "hr.usp_Employee_GetExemptHistory", async () =>
        {
            using var db = _factory.Create();
            IEnumerable<EmployeeExemptChange> rows = (await db.QueryAsync<EmployeeExemptChange>(
                "hr.usp_Employee_GetExemptHistory",
                new { EmployeeId = employeeId },
                commandType: CommandType.StoredProcedure)).ToList();
            return rows;
        });
}
