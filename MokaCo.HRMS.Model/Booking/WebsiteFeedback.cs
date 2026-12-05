namespace MokaCo.HRMS.Model.Booking;

/// <summary>
/// What booking.usp_WebsiteFeedback_Add answers (docs/132_website_feedback.sql): the stored feedback, the first mail it
/// queued (null = none: FeedbackEmailTo is empty) and how many mails (one per address of the setting).
/// </summary>
public sealed class WebsiteFeedbackAdded
{
    public int FeedbackId { get; set; }
    public int? EmailId { get; set; }
    public int Queued { get; set; }
}

/// <summary>One row of booking.usp_WebsiteFeedback_GetList. Never the address hash.</summary>
public sealed class WebsiteFeedbackRow
{
    public int FeedbackId { get; set; }
    public int Stars { get; set; }
    public string? Text { get; set; }
    public string Source { get; set; } = string.Empty;

    /// <summary>UTC, as stored (DATETIME2(0)); the repository marks its Kind as Utc so it leaves with its Z.</summary>
    public DateTime CreatedUtc { get; set; }
}

/// <summary>The summary of the whole filtered period, not only of the rows returned.</summary>
public sealed class WebsiteFeedbackSummary
{
    public int Count { get; set; }

    /// <summary>Two decimals; null when the period has none.</summary>
    public decimal? Average { get; set; }

    public int Stars1 { get; set; }
    public int Stars2 { get; set; }
    public int Stars3 { get; set; }
    public int Stars4 { get; set; }
    public int Stars5 { get; set; }
}

/// <summary>The staff page's answer: the rows (newest first, at most the limit), the summary, every source ever stored.</summary>
public sealed record WebsiteFeedbackList(
    IReadOnlyList<WebsiteFeedbackRow> Items,
    WebsiteFeedbackSummary Summary,
    IReadOnlyList<string> Sources)
{
    /// <summary>More rows matched than were returned (the summary still counts them all).</summary>
    public bool Truncated => Summary.Count > Items.Count;
}
