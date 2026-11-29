using MokaCo.HRMS.Model.HR;

namespace MokaCo.HRMS.Services.HR;

public interface IEmployeeService
{
    /// <summary>BUG-04: <paramref name="callerUserId"/> is the signed-in user — without EMP_VIEW_ALL the procedure returns only their own rows and the branches they manage. Null = the system itself, unscoped.</summary>
    Task<IEnumerable<EmployeeListItem>> GetAllAsync(int? callerUserId = null);
    Task<EmployeeProfile?> GetProfileAsync(int employeeId);
    Task<int> CreateAsync(EmployeeCreateRequest request, int? createdBy);
    Task UpdateAsync(int employeeId, EmployeeUpdateRequest request, int? modifiedBy);

    /// <summary>D7: the branches an employee has belonged to, newest first.</summary>
    Task<IEnumerable<EmployeeBranchHistoryRow>> GetBranchHistoryAsync(int employeeId);

    /// <summary>D7: withdraws a transfer recorded ahead of its date. The procedure refuses one that has already taken effect.</summary>
    Task CancelFutureTransferAsync(int employeeBranchHistoryId, int? actedByUserId);
    Task SoftDeleteAsync(int employeeId, int? modifiedBy);

    // ---- employee <-> user account linking ----
    Task<IEnumerable<EmployeeLoginStatus>> GetLoginStatusAsync(bool onlyMissing);
    Task<EmployeeUserLinkResult?> LinkUserAsync(int employeeId, int userId, int? actedBy);
    Task<EmployeeUserUnlinkResult> UnlinkUserAsync(int employeeId, int? actedBy);

    /// <summary>Sets the employee's approval tier (a tier of hr.APPROVAL_TIER; 1 = the head), which picks the chain their requests follow.</summary>
    Task<EmployeeApprovalTier?> SetApprovalTierAsync(int employeeId, int approvalTier);

    /// <summary>Sets who the employee reports to. A self-reference or a loop comes back as a WorkflowException.</summary>
    Task<EmployeeReportsTo?> SetReportsToAsync(int employeeId, int? reportsToEmployeeId);

    /// <summary>The employee's chain of command, bottom-up, each flagged for having a login.</summary>
    Task<IEnumerable<ReportingLineEntry>> GetReportingLineAsync(int employeeId);

    /// <summary>The whole org tree, pre-sorted depth-first.</summary>
    Task<IEnumerable<OrgTreeNode>> GetOrgTreeAsync();

    /// <summary>The deepest reporting-line chain among current employees — the builder warns past it.</summary>
    Task<int> GetOrgMaxDepthAsync();

    /// <summary>QA3 REL-4: what ends the day after a termination date (login, branch-manager post, device PINs). Nightly.</summary>
    Task<TerminationSweepResult> ApplyDueTerminationsAsync();

    /// <summary>
    /// QA3 WEB-2: who <paramref name="employeeId"/> can swap a rostered day with — for themselves, somebody who sees them,
    /// or somebody who raises requests for others; anyone else is refused with the procedure's sentence.
    /// </summary>
    Task<SwapCounterparts> GetSwapCounterpartsAsync(int employeeId, int callerUserId);

    /// <summary>
    /// Script 124: "No salary, attendance or roster" on or off for one employee, logged with the caller. Turning it ON
    /// removes what is not paid yet (roster rows, attendance days, a Draft or Review payslip); turning it OFF restores
    /// nothing. The procedure's refusals come back as a WorkflowException (400) with its sentence.
    /// </summary>
    Task<EmployeeExemptResult> SetExemptAsync(int employeeId, EmployeeExemptRequest request, int callerUserId);

    /// <summary>Script 124: every change of the setting for one employee, newest first.</summary>
    Task<IEnumerable<EmployeeExemptChange>> GetExemptHistoryAsync(int employeeId);
}
