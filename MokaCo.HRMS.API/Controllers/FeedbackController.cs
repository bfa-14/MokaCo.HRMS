using Microsoft.AspNetCore.Mvc;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Services.Booking;

namespace MokaCo.HRMS.Api.Controllers;

/// <summary>
/// TABLE FEEDBACK FOR STAFF (script 132): what guests answered to the website's "How was your visit?".
///
///   GET /api/feedback?from=2026-11-01&amp;to=2026-11-30&amp;source=&amp;stars=    FEEDBACK_VIEW
///
/// from and to are Beirut days, both included, at most 366 of them (else 400 { error }); source and stars filter. The
/// answer: the rows newest first, at most 2000 ("truncated" when more matched), the summary of the WHOLE filtered period,
/// and every source ever stored (for the page's filter). Every instant is UTC with its Z. Never the address hash.
/// </summary>
[ApiController]
[Route("api/feedback")]
public sealed class FeedbackController : ControllerBase
{
    public const string View = "FEEDBACK_VIEW";

    private readonly IWebsiteFeedbackService _feedback;

    public FeedbackController(IWebsiteFeedbackService feedback) => _feedback = feedback;

    [HttpGet]
    [HasPermission(View)]
    public async Task<IActionResult> GetList([FromQuery] string? from, [FromQuery] string? to, [FromQuery] string? source,
        [FromQuery] string? stars)
    {
        var (query, error) = WebsiteFeedbackRules.ReadListQuery(from, to, source, stars);
        if (error is not null || query is null)
            return BadRequest(new { error });

        return Ok(Shape(await _feedback.GetListAsync(query)));
    }

    /// <summary>The answer's shape: { items, summary { count, average, byStars }, sources, truncated }.</summary>
    public static object Shape(WebsiteFeedbackList list) => new
    {
        items = list.Items.Select(row => new
        {
            id = row.FeedbackId,
            stars = row.Stars,
            text = row.Text,
            source = row.Source,
            createdUtc = DateTime.SpecifyKind(row.CreatedUtc, DateTimeKind.Utc),
        }),
        summary = new
        {
            count = list.Summary.Count,
            average = list.Summary.Average,
            byStars = new Dictionary<string, int>
            {
                ["1"] = list.Summary.Stars1,
                ["2"] = list.Summary.Stars2,
                ["3"] = list.Summary.Stars3,
                ["4"] = list.Summary.Stars4,
                ["5"] = list.Summary.Stars5,
            },
        },
        sources = list.Sources,
        truncated = list.Truncated,
    };
}
