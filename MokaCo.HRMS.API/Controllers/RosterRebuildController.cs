using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// Rebuild a past month's roster from attendance (docs/125_roster_rebuild_from_attendance.sql) — the owner's action on
/// the Roster page, for a month whose roster did not match what people worked (the opening month).
///
/// Both calls need ROSTER_REBUILD (Owner and Admin; the procedures also let those two roles through by role). The
/// preview is a POST because it carries a body, but it WRITES NOTHING and tells no live screen anything. The commit
/// writes the month's roster, logs every day, approves the month, works its days out again and, when asked, excuses
/// its late arrivals, early departures and half-day absences; only then are the attendance screens and the dashboard
/// told. "Finish" runs that last step again for a commit whose finish did not complete.
/// </summary>
[ApiController]
[Route("api/roster/rebuild")]
public class RosterRebuildController : ControllerBase
{
    private readonly IRosterRebuildService _rebuild;
    private readonly ILiveNotifier _live;

    public RosterRebuildController(IRosterRebuildService rebuild, ILiveNotifier live)
    {
        _rebuild = rebuild;
        _live = live;
    }

    [HttpPost("preview")]
    [HasPermission("ROSTER_REBUILD")]
    public async Task<IActionResult> Preview([FromBody] RosterRebuildPreviewRequest request)
    {
        try
        {
            return Ok(await _rebuild.PreviewAsync(request, User.UserId()));
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>"Try again" after a commit whose finish did not complete (the result said Finished = false).</summary>
    [HttpPost("{id:int}/finish")]
    [HasPermission("ROSTER_REBUILD")]
    public async Task<IActionResult> Finish(int id)
    {
        try
        {
            var result = await _rebuild.FinishAsync(id, User.UserId());
            await _live.NotifyAsync("attendance", "dashboard");
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    [HttpPost("commit")]
    [HasPermission("ROSTER_REBUILD")]
    public async Task<IActionResult> Commit([FromBody] RosterRebuildCommitRequest request)
    {
        try
        {
            var result = await _rebuild.CommitAsync(request, User.UserId());
            await _live.NotifyAsync("attendance", "dashboard");
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }
}
