using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Booking.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// BOOKINGS TO SIS (script 133).
///
///   GET  /api/bookings/{id}/sis         BOOKING_VIEW: the booking's SIS state, its payments' states, SIS's words, the last sends
///   POST /api/bookings/{id}/sis/send    SIS_LINK_ADMIN or BOOKING_MANAGE: "Send again" ({ checkedInSis } after a lost payment answer)
///   POST /api/bookings/{id}/sis/check   the same two: "Check with SIS" - SIS's dry run of the invoice (logged as BookingCheck)
///   GET  /api/sis/bookings              SIS_LINK_ADMIN: Settings > SIS link > Bookings (the switch, rooms' branches, payment methods)
///   PUT  /api/sis/bookings              SIS_LINK_ADMIN: save that card, all of it at once
///
/// The worker (BookingSisWorker) sends everything by itself every minute; these are for looking and for a person's act after
/// a refusal. A send runs to its end even if the browser goes away (CancellationToken.None). A refusal is { error }; while
/// script 133 is missing every action answers 503 with what to apply. Nothing ever answers a password, a token or a cipher.
/// </summary>
[ApiController]
public sealed class BookingSisController(IBookingSisService sis, ILiveNotifier live) : ControllerBase
{
    /// <summary>Either code may send or check: the SIS admin (the link is theirs) or whoever manages bookings.</summary>
    public static bool MaySend(ClaimsPrincipal user)
        => user.HasPermission(SisLinkController.Permission) || user.HasPermission("BOOKING_MANAGE");

    [HttpGet("api/bookings/{id:int}/sis")]
    [HasPermission("BOOKING_VIEW")]
    public Task<IActionResult> Get(int id)
        => Act(async () => await sis.GetAsync(id) is { } view ? Ok(view) : NotFound(new { error = "This booking does not exist." }));

    /// <summary>Checked here rather than with an attribute, which can demand one code only (as the payroll run's Send again).</summary>
    [HttpPost("api/bookings/{id:int}/sis/send")]
    [Authorize]
    public Task<IActionResult> Send(int id, [FromBody] BookingSisSendRequest? request)
        => Act(async () =>
        {
            if (!MaySend(User))
                return StatusCode(403, new { error = "Sending a booking to SIS needs the SIS link permission or the booking management permission." });
            var result = await sis.SendAgainAsync(id, request?.CheckedInSis ?? false, User.UserId());
            await live.NotifyAsync("bookings");
            return Ok(result);
        });

    [HttpPost("api/bookings/{id:int}/sis/check")]
    [Authorize]
    public Task<IActionResult> Check(int id)
        => Act(async () =>
        {
            if (!MaySend(User))
                return StatusCode(403, new { error = "Checking a booking with SIS needs the SIS link permission or the booking management permission." });
            return await sis.CheckAsync(id, User.UserId()) is { } result ? Ok(result) : NotFound(new { error = "This booking does not exist." });
        });

    [HttpGet("api/sis/bookings")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> Settings() => Act(async () => Ok(await sis.GetSettingsAsync()));

    [HttpPut("api/sis/bookings")]
    [HasPermission(SisLinkController.Permission)]
    public Task<IActionResult> SaveSettings([FromBody] BookingSisSettingsRequest? request)
        => Act(async () => Ok(await sis.SaveSettingsAsync(request ?? new BookingSisSettingsRequest(), User.UserId())));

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
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { error = SisController.MissingScript });
        }
    }
}
