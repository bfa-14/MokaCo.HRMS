using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// SETTINGS > SIS LINK, WHAT SCRIPT 133 ADDS. EVERY ACTION NEEDS SIS_LINK_ADMIN (Owner and Admin).
///
///   GET  /api/sis/sends?take=20[&amp;runId=&amp;bookingId=]   the last sends to SIS (sis.SEND_LOG), newest first (1..100)
///   GET  /api/sis/sends/{sendId}                  one send with what was sent and SIS's answer
///   GET  /api/sis/summary                         "Not posted to SIS": approved payroll runs and bookings, each with a link
///   GET  /api/sis/branches                        HRMS branches beside SIS's, the matches, proposals, "employees with no branch go to"
///   PUT  /api/sis/branches                        { items: [{ branchId, sisBranchId, sisBranchCode, sisBranchName, isHeadOffice }], noBranch }
///   POST /api/sis/branches/bring                  "Bring the branches from SIS": create the missing HRMS branches and match them
///
/// A refusal is { error } in a sentence; while script 133 is not applied every action answers 503 with what to apply.
/// Nothing here ever answers the SIS user's password, a token or a cipher.
/// </summary>
[ApiController]
[Route("api/sis")]
public sealed class SisController(ISisSendsService sends, ISisBranchesService branches) : ControllerBase
{
    public const string MissingScript =
        "The SIS sends need docs/133_sis_sends_branches_bookings.sql on this database. Ask the administrator to apply it.";

    [HttpGet("sends")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Sends([FromQuery] int? take, [FromQuery] int? runId, [FromQuery] int? bookingId)
        => Act(async () => Ok(new { items = await sends.GetRecentAsync(take ?? 20, runId, bookingId) }));

    [HttpGet("sends/{sendId:int}")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Send(int sendId)
        => Act(async () => await sends.GetAsync(sendId) is { } send ? Ok(send) : NotFound(new { error = "This send does not exist." }));

    [HttpGet("summary")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Summary() => Act(async () => Ok(await sends.GetSummaryAsync()));

    [HttpGet("branches")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Branches() => Act(async () => Ok(await branches.GetAsync(CancellationToken.None)));

    [HttpPut("branches")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> SaveBranches([FromBody] SisBranchesSaveRequest request)
        => Act(async () => Ok(await branches.SaveAsync(request ?? new SisBranchesSaveRequest(), User.UserId())));

    /// <summary>Runs to its end even if the browser goes away: HRMS branches are created one by one, then matched.</summary>
    [HttpPost("branches/bring")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Bring() => Act(async () => Ok(await branches.BringAsync(User.UserId(), CancellationToken.None)));

    private async Task<IActionResult> Act(Func<Task<IActionResult>> act)
    {
        try
        {
            return await act();
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
        catch (MissingScriptException)
        {
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { error = MissingScript });
        }
    }
}
