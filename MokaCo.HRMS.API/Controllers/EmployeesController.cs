using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.HR;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.HR;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

[ApiController]
[Route("api/employees")]
public class EmployeesController : ControllerBase
{
    private readonly IEmployeeService _employees;
    private readonly ILeaveRequestService _leave;
    private readonly IRosterService _roster;
    private readonly IOvertimeService _overtime;
    private readonly IExpenseService _expenses;
    private readonly ISalaryComponentService _salaryComponents;
    private readonly ILiveNotifier _live;

    /// <summary>
    /// The people records are what the dashboard counts and what the chains resolve approvers
    /// against, so a change here is never local to this screen.
    /// </summary>
    private Task NotifyPeopleAsync() => _live.NotifyAsync("hr", "dashboard");

    public EmployeesController(
        IEmployeeService employees,
        ILeaveRequestService leave,
        IRosterService roster,
        IOvertimeService overtime,
        IExpenseService expenses,
        ISalaryComponentService salaryComponents,
        ILiveNotifier live)
    {
        _live = live;
        _employees = employees;
        _leave = leave;
        _roster = roster;
        _overtime = overtime;
        _expenses = expenses;
        _salaryComponents = salaryComponents;
    }

    private int CurrentUserId =>
        int.Parse(User.FindFirstValue(ClaimTypes.NameIdentifier) ?? User.FindFirstValue("sub")!);

    [HttpGet]
    [HasPermission("EMP_VIEW")]
    public async Task<IActionResult> GetAll() => Ok(await _employees.GetAllAsync(User.UserId()));

    [HttpGet("{id:int}")]
    [HasPermission("EMP_VIEW")]

    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetProfile(int id)
    {
        var profile = await _employees.GetProfileAsync(id);
        return profile is null ? NotFound() : Ok(profile);
    }

    [HttpPost]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> Create([FromBody] EmployeeCreateRequest request)
    {
        try
        {
            var id = await _employees.CreateAsync(request, CurrentUserId);
            await NotifyPeopleAsync();
            return CreatedAtAction(nameof(GetProfile), new { id }, new { employeeId = id });
        }
        catch (WorkflowException ex)
        {
            // A taken login gets the friendly "already linked to {name}" message, not a raw 500.
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <remarks>
    /// A CHANGED BRANCH IS A TRANSFER (D7): it takes effect on branchEffectiveFrom (omitted = today in Beirut), and the
    /// days before it stay under the old branch in rosters, attendance and reports. The procedure refuses a date before
    /// the hire, before a later transfer already on file, or in a period that is paid; its sentence travels as it is.
    /// </remarks>
    [HttpPut("{id:int}")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> Update(int id, [FromBody] EmployeeUpdateRequest request)
    {
        await _employees.UpdateAsync(id, request, CurrentUserId);
        await NotifyPeopleAsync();
        return NoContent();
    }

    /// <summary>D7: the branches this employee has belonged to, newest first, each with the dates it covers.</summary>
    [HttpGet("{id:int}/branch-history")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetBranchHistory(int id) => Ok(await _employees.GetBranchHistoryAsync(id));

    /// <summary>
    /// D7: withdraws a transfer that was recorded AHEAD of its date. One that has taken effect is part of the record
    /// (rosters, attendance and payroll were filed under it) and the procedure refuses it — transfer the employee again instead.
    /// </summary>
    [HttpDelete("{id:int}/branch-history/{historyId:int}")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> CancelFutureTransfer(int id, int historyId)
    {
        await _employees.CancelFutureTransferAsync(historyId, CurrentUserId);
        await NotifyPeopleAsync();
        return NoContent();
    }

    /// <summary>
    /// Sets the employee's approval tier — which published chain their requests follow. Kept separate
    /// from the main edit because it is a workflow decision (management/executive get shorter chains),
    /// not a demographic field, and it has its own validation: any tier of the dictionary
    /// (hr.APPROVAL_TIER, 1 = the head), refused otherwise (SQL 106). EMP_EDIT, the same trust as any edit.
    /// </summary>
    [HttpPut("{id:int}/approval-tier")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> SetApprovalTier(int id, [FromBody] ApprovalTierRequest request)
    {
        try
        {
            var result = await _employees.SetApprovalTierAsync(id, request.ApprovalTier);
            if (result is null) return NotFound();

            // The tier picks WHICH published chain their requests run, so this changes who will be
            // asked to sign the next one.
            await _live.NotifyAsync("hr", "workflow", "dashboard");
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>
    /// Sets who this employee reports to — the reporting line a LineManager chain step climbs. The
    /// procedure REFUSES a self-reference or a loop, and that message is the whole value (it names the
    /// problem), so it is surfaced verbatim rather than swallowed.
    /// </summary>
    [HttpPut("{id:int}/reports-to")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> SetReportsTo(int id, [FromBody] ReportsToRequest request)
    {
        try
        {
            var result = await _employees.SetReportsToAsync(id, request.ReportsToEmployeeId);
            if (result is null) return NotFound();

            // A LineManager step resolves up this reporting line — moving it moves who signs.
            await _live.NotifyAsync("hr", "workflow", "dashboard");
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>
    /// "No salary, attendance or roster" (script 124) — meant for the owner, who keeps his employee record (approvals,
    /// the branch manager post, the org chart) but has no payslip, no attendance and no roster. Its own permission,
    /// EMP_EXEMPT_SET (granted to Owner and Admin), never the edit form's EMP_EDIT: turning it ON removes what is not
    /// paid yet in the same transaction (roster rows, attendance days, a draft payslip; the punches stay). The answer
    /// says what was removed; Changed = false when the employee already had that value. Every change is logged.
    /// </summary>
    [HttpPut("{id:int}/exempt")]
    [HasPermission("EMP_EXEMPT_SET")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> SetExempt(int id, [FromBody] EmployeeExemptRequest request)
    {
        var result = await _employees.SetExemptAsync(id, request, CurrentUserId);
        // The person leaves (or joins) the roster, attendance and the open payroll runs at once.
        if (result.Changed)
            await _live.NotifyAsync("hr", "attendance", "payroll", "dashboard");
        return Ok(result);
    }

    /// <summary>Script 124: every change of "No salary, attendance or roster" for this employee (who, when, on or off), newest first.</summary>
    [HttpGet("{id:int}/exempt-history")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetExemptHistory(int id) => Ok(await _employees.GetExemptHistoryAsync(id));

    /// <summary>This employee's chain of command, bottom-up — shown under the "Reports to" field.</summary>
    [HttpGet("{id:int}/reporting-line")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetReportingLine(int id)
        => Ok(await _employees.GetReportingLineAsync(id));

    /// <summary>The whole org tree for the org-chart page, pre-sorted depth-first.</summary>
    [HttpGet("org-tree")]
    [HasPermission("EMP_VIEW")]
    public async Task<IActionResult> GetOrgTree()
        => Ok(await _employees.GetOrgTreeAsync());

    /// <summary>
    /// This employee's ROSTER over a window — the day, the shift on it, and whether it is a rest
    /// day. The shift-swap form reads it to show what is actually rostered beside each date picker,
    /// so nobody proposes swapping a day they are not working (which the create procedure refuses).
    ///
    /// Backed by the existing attendance.usp_ShiftAssignment_GetByDateRange rather than a new read:
    /// it already answers exactly this question, and a second procedure would be a second answer.
    /// EMP_VIEW, like the rest of an employee's record.
    /// </summary>
    [HttpGet("{id:int}/assignments")]
    [HasPermission("EMP_VIEW")]
    public async Task<IActionResult> GetAssignments(int id, [FromQuery] DateTime from, [FromQuery] DateTime to)
    {
        if (to < from)
            return BadRequest(new { error = "The end of the range is before its start." });

        return Ok(await _roster.GetAsync(from, to, id, callerUserId: User.UserId()));
    }

    /// <summary>
    /// QA3 WEB-2: who this employee can swap a rostered day with — the active colleagues of their branch in the same
    /// position, and the employee themself for the form's wording. The shift-swap form used to filter GET /api/employees,
    /// which is branch-scoped (script 87): a barista saw nobody to swap with.
    ///
    /// No permission beyond being signed in: the PROCEDURE decides, and answers only the employee themself, somebody who
    /// sees them (EMP_VIEW_ALL or their branch's manager) or somebody who raises requests for others — anyone else gets
    /// its sentence as a 400.
    /// </summary>
    [HttpGet("{id:int}/swap-counterparts")]
    [Authorize]
    public async Task<IActionResult> GetSwapCounterparts(int id)
    {
        try
        {
            return Ok(await _employees.GetSwapCounterpartsAsync(id, User.UserId()));
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>
    /// This employee's leave requests, newest first. The date bounds OVERLAP rather than contain, so
    /// a request spanning the window is included — which is what someone checking a date needs.
    /// </summary>
    [HttpGet("{id:int}/leave-requests")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetLeaveRequests(int id, [FromQuery] DateTime? from, [FromQuery] DateTime? to)
        => Ok(await _leave.GetForEmployeeAsync(id, from, to));

    /// <summary>This employee's expense claims, newest first, optionally bounded by expense date.</summary>
    [HttpGet("{id:int}/expenses")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetExpenses(int id, [FromQuery] DateTime? from, [FromQuery] DateTime? to)
        => Ok(await _expenses.GetForEmployeeAsync(id, from, to));

    /// <summary>This employee's overtime requests, newest first, optionally bounded by work date.</summary>
    [HttpGet("{id:int}/overtime")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetOvertime(int id, [FromQuery] DateTime? from, [FromQuery] DateTime? to)
        => Ok(await _overtime.GetForEmployeeAsync(id, from, to));

    /// <summary>
    /// This employee's balance for ONE leave type — the all-time ledger sum, shown beside a leave
    /// request so the requester and the approver see the same figure. 404 when the leave type does not
    /// exist; an employee with no ledger movements is a balance of zero, not a 404.
    ///
    /// WITHOUT a leaveTypeId it answers for the whole LEAVE YEAR instead (hr.vw_LEAVE_BALANCE via
    /// hr.usp_Leave_GetBalanceByYear): one row per leave type — LeaveType, Entitlement, CarriedOver,
    /// Used, Adjusted, Remaining, Year — under { employeeId, year, yearOpened, balances }. When the
    /// year was never opened for this employee, balances is EMPTY and yearOpened is false: there is
    /// no entitlement to measure against yet. `year` defaults to the current year.
    /// </summary>
    /// <remarks>
    /// EMP_VIEW reads anybody in the caller's scope. An employee with only REQUEST_RAISE_SELF reads their OWN balance:
    /// the leave request form shows it beside the request, and without it the form of the Employee role was empty.
    /// </remarks>
    [HttpGet("{id:int}/leave-balance")]
    [InCallerScope(ScopeTarget.Employee)]
    public async Task<IActionResult> GetLeaveBalance(int id, [FromQuery] int? leaveTypeId, [FromQuery] int? year,
        [FromServices] MokaCo.HRMS.Services.Workflow.IWorkflowSupportService support)
    {
        if (!User.HasPermission("EMP_VIEW"))
        {
            var me = User.HasPermission("REQUEST_RAISE_SELF") ? await support.GetEmployeeByUserIdAsync(User.UserId()) : null;
            if (me is null || me.EmployeeId != id)
                return StatusCode(403, new { error = "You may only see your own leave balance." });
        }

        if (leaveTypeId is null)
            return Ok(await _leave.GetBalanceByYearAsync(id, year));

        var balance = await _leave.GetBalanceAsync(id, leaveTypeId.Value);
        return balance is null ? NotFound() : Ok(balance);
    }

    /// <remarks>
    /// QA3 REL-5: the procedure refuses — in a sentence that travels as it is — anybody still employed, and a
    /// leaver with a month no locked primary run has paid or an adjustment or advance still open: a removed employee is
    /// invisible to payroll from then on.
    /// </remarks>
    [HttpDelete("{id:int}")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> Delete(int id)
    {
        await _employees.SoftDeleteAsync(id, CurrentUserId);
        await NotifyPeopleAsync();
        return NoContent();
    }

    /* ---- employee <-> user account linking (USER_MANAGE: this is account administration) ---- */

    /// <summary>
    /// Every active employee with their login state — the accounts screen. onlyMissing=true returns
    /// only the ones who still need an account. Each row carries a Warning for the case that quietly
    /// breaks approvals: a branch manager who cannot sign because they have no usable login.
    /// </summary>
    [HttpGet("login-status")]
    [HasPermission("USER_MANAGE")]
    public async Task<IActionResult> LoginStatus([FromQuery] bool onlyMissing = false)
        => Ok(await _employees.GetLoginStatusAsync(onlyMissing));

    /// <summary>
    /// Links an existing account to this employee (or corrects which one). Refuses with a 400 whose
    /// message names the other employee if the account is already taken — surfaced as-is, never
    /// swallowed. A non-null Warning in the result means "linked, but the account is disabled".
    /// </summary>
    [HttpPut("{id:int}/user")]
    [HasPermission("USER_MANAGE")]
    public async Task<IActionResult> LinkUser(int id, [FromBody] LinkUserRequest request)
    {
        try
        {
            var result = await _employees.LinkUserAsync(id, request.UserId, CurrentUserId);
            if (result is null) return NotFound();

            // Giving somebody a login is what makes them able to SIGN — a branch manager without
            // one silently skips their step.
            await _live.NotifyAsync("hr", "workflow", "dashboard");
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>
    /// Breaks the link. Returns what it cost — whether they managed a branch, and how many pending
    /// requests can no longer be signed by them — so the UI can report the consequence.
    /// </summary>
    [HttpDelete("{id:int}/user")]
    [HasPermission("USER_MANAGE")]
    public async Task<IActionResult> UnlinkUser(int id)
    {
        var result = await _employees.UnlinkUserAsync(id, CurrentUserId);
        // It reports how many pending requests they can no longer sign — those chains just changed.
        await _live.NotifyAsync("hr", "workflow", "dashboard");
        return Ok(result);
    }

    // ───────────────────── salary administration ─────────────────────
    //
    // THE HISTORY-PRESERVING PATH, and the only way to change a salary: a change here CLOSES the
    // standing row the day before and OPENS a new one, so a month already paid keeps saying what it
    // paid; a row is closed with POST /api/salary-components/{id}/end. The older POST/PUT/DELETE on
    // /api/salary-components, which edited a row in place, are retired (QA3 PAY-6 / REL-2).
    //
    // The gate is EMP_VIEW/EMP_EDIT for consistency with the rest of this controller, but the real
    // authority is the procedure — it checks for the HR (or Admin) role itself and refuses with
    // "Salaries are administered by HR." That check is not repeated here, because two opinions
    // about who may change a salary is one too many.

    /// <summary>Every salary row for the employee — the standing ones and the closed history.</summary>
    [HttpGet("{id:int}/salary-components")]
    [HasPermission("EMP_VIEW")]
    [InCallerScope(ScopeTarget.Employee, Salary = true)]
    public async Task<IActionResult> GetSalaryComponents(int id)
        => Ok(await _salaryComponents.GetForEmployeeAsync(id));

    /// <summary>
    /// Sets what a component is worth FROM a date, closing whatever stood before it.
    ///
    /// The refusal to expect is the locked-through one — it names the earliest date that would
    /// work, so the message contains its own fix. Returned verbatim.
    /// </summary>
    [HttpPut("{id:int}/salary-components")]
    [HasPermission("EMP_EDIT")]
    public async Task<IActionResult> SetSalaryComponent(int id, [FromBody] SalaryComponentSetRequest request)
    {
        try
        {
            var saved = await _salaryComponents.SetAsync(id, request, CurrentUserId);
            await _live.NotifyAsync("hr", "payroll", "dashboard");
            return Ok(saved);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }
}
