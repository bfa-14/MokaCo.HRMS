using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// THE SIS CARD OF THE PAYROLL RUN PAGE (script 127).
///
///   GET  /api/payroll/runs/{id}/sis         PAYROLL_VIEW: the SIS state of the run, the rows it posts (or posted), the log
///   POST /api/payroll/runs/{id}/sis/post    SIS_LINK_ADMIN or PAYROLL_APPROVE: post it now ("Send again")
///   POST /api/payroll/runs/{id}/sis/check   the same two: "Check with SIS" - SIS's dry run of what a send would make
///                                           (script 133: logged as PayrollCheck, no attempt and no run changed)
///
/// An approved run is posted on its own right after the approval (PayrollController.Approve queues it); this is for a
/// run approved while the link was off, and for a retry after SIS refused or could not be reached. A run is posted once:
/// the database refuses a second posting, and the post looks in SIS for the run's expenses before it sends anything.
///
/// A POST RUNS TO ITS END EVEN IF THE BROWSER GOES AWAY (CancellationToken.None, like SisPostingWorker): stopped half-way,
/// SIS could save expenses HRMS never hears about, and the attempt would read "being sent" for 15 minutes. Each call to
/// SIS has its own 45-second limit, so the work is bounded anyway; the card asks again while the run is being sent.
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

    /// <summary>Either code may post: the SIS admin (the link is theirs) or whoever may approve payroll.</summary>
    public static bool MayPost(ClaimsPrincipal user)
        => user.HasPermission(SisLinkController.Permission) || user.HasPermission("PAYROLL_APPROVE");

    /// <summary>
    /// Checked here rather than with an attribute, because an attribute can only demand one code: [Authorize] lets any
    /// signed-in user reach the check, and the check answers 403 to everyone but the two.
    /// </summary>
    [HttpPost("post")]
    [Authorize]
    public async Task<IActionResult> Post(int id)
    {
        if (!MayPost(User))
            return StatusCode(403, new { error = "Posting payroll to SIS needs the SIS link permission or the payroll approval permission." });

        try
        {
            var outcome = await posting.PostAsync(id, User.UserId(), SisTriggers.Manual, CancellationToken.None);
            await live.NotifyAsync("payroll");
            return Ok(new { status = outcome.Status, message = outcome.Message, expenseNumbers = outcome.ExpenseNumbers, run = await posting.GetRunAsync(id) });
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>"Check with SIS": always 200 once it ran (the verdict says how SIS answered); runs to its end like a post.</summary>
    [HttpPost("check")]
    [Authorize]
    public async Task<IActionResult> Check(int id)
    {
        if (!MayPost(User))
            return StatusCode(403, new { error = "Checking payroll with SIS needs the SIS link permission or the payroll approval permission." });

        try
        {
            var result = await posting.CheckAsync(id, User.UserId(), CancellationToken.None);
            return result is null ? NotFound(new { error = "This payroll run does not exist." }) : Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }
}
