using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// THE SIS CARD OF THE PAYROLL RUN PAGE (script 127).
///
///   GET  /api/payroll/runs/{id}/sis        PAYROLL_VIEW: the SIS state of the run, the rows it posts (or posted), the log
///   POST /api/payroll/runs/{id}/sis/post   SIS_LINK_ADMIN or PAYROLL_APPROVE: post it now ("Post to SIS", "Retry")
///
/// An approved run is posted on its own right after the approval (PayrollController.Approve queues it); this is for a
/// run approved while the link was off, and for a retry after SIS refused or could not be reached. A run is posted once:
/// the database refuses a second posting, and the post looks in SIS for the run's expenses before it sends anything.
/// </summary>
[ApiController]
[Route("api/payroll/runs/{id:int}/sis")]
public class PayrollSisController(ISisPostingService posting, ILiveNotifier live) : ControllerBase
{
    [HttpGet]
    [HasPermission("PAYROLL_VIEW")]
    public async Task<IActionResult> Get(int id)
    {
        var view = await posting.GetRunAsync(id);
        return view is null ? NotFound() : Ok(view);
    }

    /// <summary>
    /// Either code may post: the SIS admin (the link is theirs) or whoever may approve payroll. Checked here rather than
    /// with an attribute, because an attribute can only demand one code.
    /// </summary>
    [HttpPost("post")]
    [HasPermission("PAYROLL_VIEW")]
    public async Task<IActionResult> Post(int id, CancellationToken cancellationToken)
    {
        if (!User.HasPermission(SisLinkController.Permission) && !User.HasPermission("PAYROLL_APPROVE"))
            return StatusCode(403, new { error = "Posting payroll to SIS needs the SIS link permission or the payroll approval permission." });

        try
        {
            var outcome = await posting.PostAsync(id, User.UserId(), SisTriggers.Manual, cancellationToken);
            await live.NotifyAsync("payroll");
            return Ok(new { status = outcome.Status, message = outcome.Message, expenseNumbers = outcome.ExpenseNumbers, run = await posting.GetRunAsync(id) });
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }
}
