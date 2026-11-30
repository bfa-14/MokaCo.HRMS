using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.ModelBinding;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Attendance;
using MokaCo.HRMS.Services.Attendance;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// PUNCHES ON THE RIGHT DAY (docs/131_punch_placement.sql). A punch counts on its own day or the day before, read as a time
/// in, a time out or not at all: a placement is a row of its own, the raw punch is never edited. The day drawer's Punches
/// section, HR's placements with their before and after, giving a manual day back to the machine, the "Check the punches"
/// list and its decisions, and the month's dry run before the automatic rule is switched on.
///
/// WHO MAY CALL WHAT (no new codes):
///   ATTENDANCE_VIEW     the day's punches, the placement log, the punch checks
///   ATTENDANCE_CORRECT  place, take back, give back, decide a check - they change what a person is paid
///   ATTENDANCE_MANAGE   the month's dry run (it reads every person of the period)
/// The caller's branches are checked in SQL (@CallerUserId, from the token, never the body); the reads of one employee or
/// one day also through [InCallerScope] (404 no such record, 403 another branch's). A dry run writes nothing and tells no
/// live screen.
/// </summary>
[ApiController]
[Route("api/attendance")]
// Class-level floor (see AttendanceController): an action added later without its own permission still needs ATTENDANCE_VIEW.
[HasPermission("ATTENDANCE_VIEW")]
public class PunchPlacementController : ControllerBase
{
    private readonly IPunchPlacementService _punches;
    private readonly ILiveNotifier _live;

    public PunchPlacementController(IPunchPlacementService punches, ILiveNotifier live)
    {
        _punches = punches;
        _live = live;
    }

    /// <summary>A real change moves a day's figures, what payroll readiness counts and the dashboard's tiles.</summary>
    private Task NotifyAsync() => _live.NotifyAsync("attendance", "payroll", "dashboard");

    private async Task<IActionResult> Answer<T>(Func<Task<T>> call, bool notify = false)
    {
        try
        {
            var result = await call();
            if (notify)
                await NotifyAsync();
            return Ok(result);
        }
        catch (WorkflowException ex)
        {
            return StatusCode(ex.StatusCode, new { error = ex.Message });
        }
    }

    /// <summary>The drawer's Punches section: the three days around the day, every punch from the day before to noon of the next.</summary>
    [HttpGet("day-punches/{employeeId:int}/{date:datetime}")]
    [HasPermission("ATTENDANCE_VIEW")]
    [InCallerScope(ScopeTarget.Employee, RouteKey = "employeeId")]
    public Task<IActionResult> GetDay(int employeeId, DateTime date)
        => Answer(() => _punches.GetDayAsync(employeeId, date, User.UserId()));

    /// <summary>Places one punch on its own day or the day before (and the following days the same way, when asked).</summary>
    [HttpPost("punch-placements")]
    [HasPermission("ATTENDANCE_CORRECT")]
    public Task<IActionResult> Place([FromBody] PunchPlacementRequest request)
        => Answer(() => _punches.PlaceAsync(request, User.UserId()), notify: !request.DryRun);

    /// <summary>Removes a punch's placement, HR's or the automatic rule's (which may then place it again).</summary>
    [HttpPost("punch-placements/take-back")]
    [HasPermission("ATTENDANCE_CORRECT")]
    public Task<IActionResult> TakeBack([FromBody] PunchTakeBackRequest request)
        => Answer(() => _punches.TakeBackAsync(request, User.UserId()), notify: !request.DryRun);

    /// <summary>
    /// The placement log of one person's punches (PunchTimeUtc in from .. to + 1 day 12:00), newest first. The three query
    /// values are required: a request without one is a 400 before the scope check, which needs the employee.
    /// </summary>
    [HttpGet("punch-placements")]
    [HasPermission("ATTENDANCE_VIEW")]
    [InCallerScope(ScopeTarget.Employee, RouteKey = "employeeId")]
    public Task<IActionResult> GetLog([FromQuery, BindRequired] int employeeId, [FromQuery, BindRequired] DateTime from,
                                      [FromQuery, BindRequired] DateTime to)
        => Answer(() => _punches.GetLogAsync(employeeId, from, to, User.UserId()));

    /// <summary>A day entered by hand goes back to the machine: its punches are read again, its manual figures kept aside.</summary>
    [HttpPost("{attendanceId:long}/give-back")]
    [HasPermission("ATTENDANCE_CORRECT")]
    [InCallerScope(ScopeTarget.Attendance, RouteKey = "attendanceId")]
    public Task<IActionResult> GiveBack(long attendanceId, [FromBody] GiveBackDayRequest request)
        => Answer(() => _punches.GiveBackDayAsync(attendanceId, request, User.UserId()), notify: !request.DryRun);

    /// <summary>Every "Check the punches" of the period the caller may see, decided or not (the web filters the open ones).</summary>
    [HttpGet("punch-checks")]
    [HasPermission("ATTENDANCE_VIEW")]
    public Task<IActionResult> GetChecks([FromQuery] DateTime from, [FromQuery] DateTime to, [FromQuery] int? branchId = null)
        => Answer(() => _punches.GetChecksAsync(from, to, branchId, User.UserId()));

    /// <summary>
    /// A long day or a day on another shift: Worked counts the overtime (stored Excused), ShiftOnly the shift only (stored
    /// Deducted). A check whose only reason is the day before is answered by a placement, not here.
    /// </summary>
    [HttpPost("anomalies/{id:long}/punch-check")]
    [HasPermission("ATTENDANCE_CORRECT")]
    public Task<IActionResult> DecideCheck(long id, [FromBody] PunchCheckDecisionRequest request)
        => Answer(() => _punches.DecideCheckAsync(id, request, User.UserId()), notify: true);

    /// <summary>
    /// "Check a month before switching on": every punch the automatic rule would move and every day that would carry a check,
    /// with the figures before and after. Run as if PunchAutoFrom were `from` while it is empty or later; writes nothing.
    /// </summary>
    [HttpPost("punch-placements/dry-run")]
    [HasPermission("ATTENDANCE_MANAGE")]
    public Task<IActionResult> DryRun([FromBody] PunchAutoDryRunRequest request)
        => Answer(() => _punches.DryRunAsync(request, User.UserId()));
}
