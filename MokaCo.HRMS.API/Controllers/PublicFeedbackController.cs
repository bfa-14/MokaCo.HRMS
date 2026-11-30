using System.Text.Json;
using System.Text.Unicode;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Api.PublicBooking;
using MokaCo.HRMS.Services.Booking;
using static MokaCo.HRMS.Services.Booking.WebsiteFeedbackRules;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// TABLE FEEDBACK FROM THE WEBSITE (script 132, docs/WEBSITE_FEEDBACK.md): the QR card's page ends in "How was your
/// visit?", and the website POSTs the answer here. Anonymous: stars, an optional line and where the guest was, never a
/// name or a phone.
///
///   POST /api/public/feedback   { "stars": 4, "text": "optional", "source": "qr-verdun" }   ->   200 { "ok": true }
///
/// EVERY REFUSAL IS { error, code } (field too for 400), the website shows "error" verbatim:
///   400 invalid_input   stars missing or not 1..5 (field "stars"), a body that is not a JSON object
///   429 rate_limited    5 a minute from one address (the limiter, Program.cs, Retry-After 60), or 20 in 24 hours from
///                       one address (counted in SQL from the stored rows, so a restart does not reset it; Retry-After 3600)
///   503 unavailable     the database is down or lacks script 132: the website then offers its WhatsApp link. Also
///                       while the door below has not yet read its settings since the API started (the database was
///                       down then): <see cref="WhileGateUnreadAttribute"/>, rather than a 401 the site cannot act on.
/// Not in the website's list, because nginx always sends the site's own Origin: 401 unauthorized from the same door as
/// the public booking API (<see cref="PublicBookingAccessAttribute"/>: an Origin in BookingCorsOrigins, or the server key).
///
/// THE BODY IS READ HERE, NOT BY THE MODEL BINDER, so every unreadable body - not JSON, not UTF-8, empty, more than
/// 16 KB - gets the same one sentence rather than a ProblemDetails or a 415 the site cannot read (a form the binder
/// cannot read is answered the same way by Program.cs's InvalidModelStateResponseFactory).
///
/// ONLY Content-Type application/json. nginx gives every request on this path the site's own Origin, so the door
/// cannot tell the site's page from another one; what keeps another site out is the browser: a cross-site POST of
/// JSON needs a preflight, which the CORS policy refuses, whereas a text/plain one (an HTML form, no script) is sent
/// without asking. Accepting text/plain let any page post feedback through its visitors' browsers (FB-R1-2).
///
/// THE GUEST'S ADDRESS (the real one: ForwardedHeaders trusts the loopback nginx) is used only to count the day limit,
/// through a keyed hash (<see cref="FeedbackIpHasher"/>). It is never stored and never logged.
/// </summary>
[ApiController]
[Route("api/public/feedback")]
[AllowAnonymous]
[EnableCors(PublicBookingController.BookingCorsPolicy)]
[PublicBookingAccess]
public sealed class PublicFeedbackController : ControllerBase
{
    /// <summary>The path the rate limiter's refusal (Program.cs OnRejected) recognises.</summary>
    public const string Path = "/api/public/feedback";

    /// <summary>5 a minute per address: a guest answers once.</summary>
    public const string RateLimitPolicy = "public-feedback";

    /// <summary>The largest body read (nginx's client_max_body_size on the site is the same).</summary>
    public const int MaxBodyBytes = 16 * 1024;

    private readonly IWebsiteFeedbackService _feedback;
    private readonly ILogger<PublicFeedbackController>? _log;

    public PublicFeedbackController(IWebsiteFeedbackService feedback, ILogger<PublicFeedbackController>? log = null)
    {
        _feedback = feedback;
        _log = log;
    }

    [HttpPost]
    [EnableRateLimiting(RateLimitPolicy)]
    [RequestSizeLimit(MaxBodyBytes)]
    [WhileGateUnread(UnavailableSentence, Unavailable)]
    public async Task<IActionResult> Post(CancellationToken cancellationToken)
    {
        if (!Request.HasJsonContentType())
            return Refusal(StatusCodes.Status400BadRequest, InvalidInput, UnreadableSentence, null);

        JsonElement body;
        try
        {
            using var bytes = new MemoryStream();
            await Request.Body.CopyToAsync(bytes, cancellationToken);
            // JSON is UTF-8 (RFC 8259); the parser would let other bytes through inside a string and fail only later.
            if (!Utf8.IsValid(bytes.GetBuffer().AsSpan(0, (int)bytes.Length)))
                return Refusal(StatusCodes.Status400BadRequest, InvalidInput, UnreadableSentence, null);

            using var document = JsonDocument.Parse(bytes.GetBuffer().AsMemory(0, (int)bytes.Length));
            body = document.RootElement.Clone();
        }
        catch (Exception ex) when (ex is JsonException or BadHttpRequestException)
        {
            return Refusal(StatusCodes.Status400BadRequest, InvalidInput, UnreadableSentence, null);
        }

        var (input, problem) = Read(body);
        if (problem is not null || input is null)
            return Refusal(StatusCodes.Status400BadRequest, InvalidInput, problem?.Error ?? UnreadableSentence, problem?.Field);

        try
        {
            await _feedback.AddAsync(input, HttpContext.Connection.RemoteIpAddress);
            return Ok(new { ok = true });
        }
        catch (SqlException refusal) when (refusal.Number == 50000)
        {
            var (status, code, error, field) = ClassifyRefusal(RaisedMessage(refusal));
            if (status == StatusCodes.Status429TooManyRequests)
                Response.Headers.RetryAfter = DayLimitRetryAfterSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture);
            else if (status == StatusCodes.Status503ServiceUnavailable)
                _log?.LogWarning(refusal, "Website feedback was refused by the database in a way the guest cannot fix; answered 503 unavailable.");
            return Refusal(status, code, error, field);
        }
        catch (Exception ex) when (!cancellationToken.IsCancellationRequested)
        {
            // The database is down, slow, or lacks script 132 (MissingScriptException names the file to apply). Never the
            // guest's address or text in the log: the reason is enough.
            _log?.LogWarning(ex, "Website feedback could not be stored; answered 503 unavailable (the website offers WhatsApp).");
            return Refusal(StatusCodes.Status503ServiceUnavailable, Unavailable, UnavailableSentence, null);
        }
    }

    /// <summary>
    /// The rate limiter's refusal for this path (Program.cs OnRejected): 429 { error, code: "rate_limited" }, Retry-After 60.
    /// The limiter answers before any controller runs, so the body is written here.
    /// </summary>
    public static async Task WriteTooFastAsync(HttpContext http, CancellationToken cancellationToken)
    {
        http.Response.StatusCode = StatusCodes.Status429TooManyRequests;
        http.Response.Headers.RetryAfter = TooFastRetryAfterSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture);
        await http.Response.WriteAsJsonAsync(new { error = TooFastSentence, code = RateLimited }, cancellationToken);
    }

    private static ObjectResult Refusal(int status, string code, string error, string? field)
        => status == StatusCodes.Status400BadRequest
            ? new ObjectResult(new { error, code, field }) { StatusCode = status }
            : new ObjectResult(new { error, code }) { StatusCode = status };

    /// <summary>The procedure's sentence alone (SqlException.Message joins every error of the batch).</summary>
    private static string RaisedMessage(SqlException exception)
    {
        foreach (SqlError error in exception.Errors)
            if (error.Number == 50000)
                return error.Message;
        return exception.Message;
    }
}
