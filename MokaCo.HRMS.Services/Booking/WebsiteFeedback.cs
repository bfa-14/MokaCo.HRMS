using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Core;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Booking;

/// <summary>
/// TABLE FEEDBACK FROM THE WEBSITE (script 132): the QR card's "How was your visit?" - 1 to 5 stars and an optional line,
/// POSTed anonymously to /api/public/feedback. The rules here are pure, so every one of them is tested without a database
/// or a request: how the body is read, how the text and the source are cleaned, the guest's sentences and the codes the
/// website switches on, the staff list's query.
///
/// THE CONTRACT IS FIXED (the website already ships against it, docs/WEBSITE_FEEDBACK.md): every refusal is
/// { error, code } with a sentence the site shows verbatim, and 503 unavailable makes the site offer WhatsApp instead.
/// </summary>
public static class WebsiteFeedbackRules
{
    public const int MaxText = 1000;
    public const int MaxSource = 40;
    public const string UnknownSource = "unknown";

    /// <summary>The staff list: the longest period (both days included) and the most rows one answer carries.</summary>
    public const int MaxListDays = 366;
    public const int MaxListRows = 2000;

    public const string InvalidInput = "invalid_input";
    public const string RateLimited = "rate_limited";
    public const string Unavailable = "unavailable";

    public const string UnreadableSentence = "Sorry, we could not read your feedback. Please try again.";
    public const string StarsSentence = "Please choose from 1 to 5 stars.";
    public const string TooFastSentence = "Thank you! You have sent us several messages in a minute. Please wait a minute and try again.";

    /// <summary>booking.usp_WebsiteFeedback_Add's own words for the 21st feedback in 24 hours from one address.</summary>
    public const string DayLimitSentence = "Thank you! We have already received a lot of feedback from you today. Please try again tomorrow.";

    public const string UnavailableSentence = "Sorry, we could not send your feedback right now.";

    /// <summary>The per-minute limit's Retry-After (the window), and the day limit's: an hour, the shortest wait worth trying again after.</summary>
    public const int TooFastRetryAfterSeconds = 60;
    public const int DayLimitRetryAfterSeconds = 3600;

    /// <summary>What the guest sent, cleaned.</summary>
    public sealed record Input(int Stars, string? Text, string Source);

    /// <summary>A refusal of the body: the sentence and, when it is about one, the field.</summary>
    public sealed record Problem(string Error, string? Field);

    /// <summary>
    /// The body as the website sends it: { "stars": 4, "text": "optional", "source": "qr-verdun" }. Property names in any
    /// case. stars must be a whole number from 1 to 5 (4.0 counts as 4; "4" as text does not); text and source are
    /// strings or null and are cleaned (<see cref="CleanText"/>, <see cref="CleanSource"/>); anything else in the body is
    /// ignored. Anything but a JSON object is unreadable. NEVER THROWS: a name or a string .NET cannot turn into text
    /// (<see cref="TryString"/>) is a field it ignores or a refusal, never a 500 (FB-R1-1).
    /// </summary>
    public static (Input? Input, Problem? Problem) Read(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object)
            return (null, new Problem(UnreadableSentence, null));

        JsonElement? stars = null, text = null, source = null;
        foreach (var property in root.EnumerateObject())
        {
            // A name holding half of a surrogate pair ({"x\ud800": 1}) cannot be one of these three: ignored like any other.
            if (!TryString(() => property.Name, out var name))
                continue;
            if (string.Equals(name, "stars", StringComparison.OrdinalIgnoreCase))
                stars = property.Value;
            else if (string.Equals(name, "text", StringComparison.OrdinalIgnoreCase))
                text = property.Value;
            else if (string.Equals(name, "source", StringComparison.OrdinalIgnoreCase))
                source = property.Value;
        }

        if (stars is not { ValueKind: JsonValueKind.Number } number || !WholeStars(number, out var value))
            return (null, new Problem(StarsSentence, "stars"));

        if (text is { ValueKind: not (JsonValueKind.String or JsonValueKind.Null) } || !TryStringOf(text, out var rawText))
            return (null, new Problem(UnreadableSentence, "text"));
        if (source is { ValueKind: not (JsonValueKind.String or JsonValueKind.Null) } || !TryStringOf(source, out var rawSource))
            return (null, new Problem(UnreadableSentence, "source"));

        return (new Input(value, CleanText(rawText), CleanSource(rawSource)), null);
    }

    /// <summary>A string or null field as text (null when absent or null); false when it cannot be read at all.</summary>
    private static bool TryStringOf(JsonElement? field, out string? text)
    {
        text = null;
        if (field is not { ValueKind: JsonValueKind.String } value)
            return true;
        return TryString(() => value.GetString(), out text) || TryString(() => UnescapeLoosely(value.GetRawText()), out text);
    }

    /// <summary>
    /// System.Text.Json refuses to turn into text a string holding half of a surrogate pair written as an escape
    /// ("Great coffee \ud83d": what a page sends when it cuts a text with slice() in the middle of an emoji, and
    /// JSON.stringify writes) or bytes that are not UTF-8. The first is read again by <see cref="UnescapeLoosely"/>, so the
    /// guest's feedback is stored with the half dropped by <see cref="CleanText"/>; the second stays unreadable.
    /// </summary>
    private static bool TryString(Func<string?> read, out string? text)
    {
        try
        {
            text = read();
            return true;
        }
        catch (InvalidOperationException)
        {
            text = null;
            return false;
        }
    }

    /// <summary>
    /// A JSON string as written (quotes included, already checked by the parser) with its escapes taken one by one, so
    /// "\ud83d" alone stays a lone half instead of an error. Only for what GetString() refused.
    /// </summary>
    private static string UnescapeLoosely(string literal)
    {
        var body = literal.Length >= 2 && literal[0] == '"' && literal[^1] == '"' ? literal[1..^1] : literal;
        var text = new StringBuilder(body.Length);
        for (var i = 0; i < body.Length; i++)
        {
            if (body[i] != '\\' || i + 1 == body.Length)
            {
                text.Append(body[i]);
                continue;
            }

            var escaped = body[++i];
            if (escaped == 'u' && i + 4 < body.Length
                && ushort.TryParse(body.AsSpan(i + 1, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var code))
            {
                text.Append((char)code);
                i += 4;
                continue;
            }
            text.Append(escaped switch { 'b' => '\b', 'f' => '\f', 'n' => '\n', 'r' => '\r', 't' => '\t', _ => escaped });
        }
        return text.ToString();
    }

    private static bool WholeStars(JsonElement number, out int stars)
    {
        stars = 0;
        if (number.TryGetInt32(out var whole))
            stars = whole;
        else if (number.TryGetDecimal(out var dec) && dec >= 1 && dec <= 5 && dec == decimal.Truncate(dec))
            stars = (int)dec;
        return stars is >= 1 and <= 5;
    }

    /// <summary>
    /// The guest's line, safe to store and to put in a plain-text mail: new lines, tabs and other spaces become one space,
    /// other control characters and the bidirectional overrides (which can make a line read backwards) are removed, as is
    /// half of a broken surrogate pair; runs of spaces collapse; trimmed; cut (never refused) at 1000 characters without
    /// splitting a pair. Empty = null.
    /// </summary>
    public static string? CleanText(string? raw)
    {
        if (raw is null)
            return null;

        var clean = new StringBuilder(Math.Min(raw.Length, MaxText + 16));
        for (var i = 0; i < raw.Length && clean.Length <= MaxText + 1; i++)
        {
            var c = raw[i];
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 < raw.Length && char.IsLowSurrogate(raw[i + 1]))
                {
                    clean.Append(c).Append(raw[i + 1]);
                    i++;
                }
                continue;
            }
            if (char.IsLowSurrogate(c) || IsBidiControl(c))
                continue;
            if (char.IsWhiteSpace(c))
            {
                if (clean.Length > 0 && clean[^1] != ' ')
                    clean.Append(' ');
                continue;
            }
            if (char.IsControl(c))
                continue;
            clean.Append(c);
        }

        var text = clean.ToString().Trim();
        if (text.Length > MaxText)
        {
            var cut = char.IsHighSurrogate(text[MaxText - 1]) ? MaxText - 1 : MaxText;
            text = text[..cut].TrimEnd();
        }
        return text.Length == 0 ? null : text;
    }

    /// <summary>U+202A..U+202E (embeddings and overrides) and U+2066..U+2069 (isolates).</summary>
    private static bool IsBidiControl(char c) => c is >= '\u202A' and <= '\u202E' or >= '\u2066' and <= '\u2069';

    /// <summary>Where the guest was ('qr-verdun'): trimmed, lower case, only a-z, 0-9, '-' and '_', at most 40; empty = 'unknown'.</summary>
    public static string CleanSource(string? raw)
    {
        var kept = new StringBuilder(MaxSource);
        foreach (var c in (raw ?? string.Empty).Trim().ToLowerInvariant())
        {
            if (c is >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '_')
                kept.Append(c);
            if (kept.Length == MaxSource)
                break;
        }
        return kept.Length == 0 ? UnknownSource : kept.ToString();
    }

    /// <summary>
    /// A procedure's refusal (SqlException 50000) as the website reads it: the day limit is 429 rate_limited, the stars and
    /// the source 400 invalid_input (the API checks both first, so only a SQL caller meets them), anything else a 503:
    /// it is ours, not the guest's, and the site then offers WhatsApp.
    /// </summary>
    public static (int Status, string Code, string Error, string? Field) ClassifyRefusal(string? message)
    {
        var text = message ?? string.Empty;
        if (text.StartsWith("Thank you! We have already received", StringComparison.OrdinalIgnoreCase))
            return (429, RateLimited, text, null);
        if (text.StartsWith("Please choose from 1 to 5 stars", StringComparison.OrdinalIgnoreCase))
            return (400, InvalidInput, StarsSentence, "stars");
        if (text.StartsWith("The source may hold only", StringComparison.OrdinalIgnoreCase))
            return (400, InvalidInput, UnreadableSentence, "source");
        return (503, Unavailable, UnavailableSentence, null);
    }

    /// <summary>The staff list's query, checked: the days are Beirut dates, both included.</summary>
    public sealed record ListQuery(DateTime From, DateTime To, string? Source, int? Stars);

    /// <summary>GET /api/feedback?from=&amp;to=&amp;source=&amp;stars= - from and to required (yyyy-MM-dd), at most 366 days; stars 1-5 or none.</summary>
    public static (ListQuery? Query, string? Error) ReadListQuery(string? from, string? to, string? source, string? stars)
    {
        if (string.IsNullOrWhiteSpace(from) || string.IsNullOrWhiteSpace(to))
            return (null, "Choose the period: from and to, as yyyy-MM-dd (for example 2026-11-01).");
        if (!TryDay(from, out var first) || !TryDay(to, out var last))
            return (null, $"from and to must be days from {FirstListYear} to {LastListYear}, written like 2026-11-01.");
        if (last < first)
            return (null, "The 'to' date cannot be before the 'from' date.");
        if ((last - first).TotalDays + 1 > MaxListDays)
            return (null, $"Choose a period of {MaxListDays} days or less.");

        int? starsFilter = null;
        if (!string.IsNullOrWhiteSpace(stars))
        {
            if (!int.TryParse(stars.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out var n) || n is < 1 or > 5)
                return (null, "stars must be a whole number from 1 to 5.");
            starsFilter = n;
        }

        var sourceFilter = string.IsNullOrWhiteSpace(source) ? null : CleanSource(source);
        return (new ListQuery(first, last, sourceFilter, starsFilter), null);
    }

    /// <summary>
    /// The years a period may name. The procedure ends a period at the midnight after its last day, which 9999-12-31 does
    /// not have (a 500, FB-R1-4); no feedback is older than the feature or centuries ahead.
    /// </summary>
    public const int FirstListYear = 2000;
    public const int LastListYear = 2100;

    private static bool TryDay(string value, out DateTime day)
        => DateTime.TryParseExact(value.Trim(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out day)
           && day.Year is >= FirstListYear and <= LastListYear;
}

/// <summary>
/// The owner's mail for one feedback, plain text, composed here and queued by the procedure in the feedback's own
/// transaction. "[TEST] " starts the subject on any system that is not production (the same test the e-mail worker's
/// <c>MailGuard</c> makes, which also keeps that system's mail to its test recipients).
/// </summary>
public static class WebsiteFeedbackMail
{
    public const string TestPrefix = "[TEST] ";

    public static (string Subject, string Body) Compose(int stars, string? text, string source, DateTime utcNow, bool production)
    {
        var subject = $"{(production ? string.Empty : TestPrefix)}Table feedback \u00B7 {stars}/5 \u00B7 {source}";
        var when = BeirutTime.FromUtc(utcNow).ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
        var body = string.Join("\r\n",
            $"Stars:  {stars}/5",
            $"Says:   {(string.IsNullOrEmpty(text) ? "\u2014" : text)}",
            $"Where:  {source}",
            $"When:   {when} (Beirut)");
        return (subject, body);
    }
}

/// <summary>
/// THE GUEST'S ADDRESS IS NEVER STORED: the day limit counts a keyed hash of it - HMAC-SHA256 with a key derived (HKDF)
/// from the server's own signing key under a label of its own, written as 64 lower-case hex characters. The same
/// address gives the same hash on this server only; a copy of the database cannot be turned back into addresses without
/// the server's key, and the hash is useless anywhere else. An IPv4 address seen as IPv6 (::ffff:1.2.3.4) is hashed as
/// the IPv4 one, so the two spellings share a limit. No address at all (a test server) hashes as "unknown".
/// </summary>
public sealed class FeedbackIpHasher
{
    private readonly byte[] _key;

    public FeedbackIpHasher(string serverSecret)
    {
        if (string.IsNullOrWhiteSpace(serverSecret))
            throw new ArgumentException("The server's signing key is required to hash the feedback addresses.", nameof(serverSecret));

        _key = HKDF.DeriveKey(HashAlgorithmName.SHA256, Encoding.UTF8.GetBytes(serverSecret), 32,
            salt: Encoding.UTF8.GetBytes("MokaCo.HRMS"), info: Encoding.UTF8.GetBytes("website-feedback-ip/v1"));
    }

    public string Hash(IPAddress? address)
    {
        var text = address is null ? "unknown" : (address.IsIPv4MappedToIPv6 ? address.MapToIPv4() : address).ToString();
        return Convert.ToHexStringLower(HMACSHA256.HashData(_key, Encoding.UTF8.GetBytes(text)));
    }
}

/// <summary>Whether this API is the production one (ASPNETCORE_ENVIRONMENT = Production): any other system is a test system.</summary>
public sealed record FeedbackServerFacts(bool Production);

public interface IWebsiteFeedbackService
{
    /// <summary>
    /// Stores the feedback and queues its mail. A refusal of the procedure leaves as its SqlException (50000); a database
    /// without script 132 as <see cref="MissingScriptException"/>; the caller turns every failure into the website's codes.
    /// </summary>
    Task<WebsiteFeedbackAdded> AddAsync(WebsiteFeedbackRules.Input input, IPAddress? client);

    /// <summary>The staff list; 503 (WorkflowException) on a database without script 132.</summary>
    Task<WebsiteFeedbackList> GetListAsync(WebsiteFeedbackRules.ListQuery query);
}

public sealed class WebsiteFeedbackService : IWebsiteFeedbackService
{
    public const string NotAvailable = "Table feedback is not available yet: this database needs its update (script 132).";

    private readonly IWebsiteFeedbackRepository _repo;
    private readonly FeedbackIpHasher _hasher;
    private readonly FeedbackServerFacts _server;
    private readonly TimeProvider _clock;
    private readonly MissingScriptWarning? _warning;

    public WebsiteFeedbackService(IWebsiteFeedbackRepository repo, FeedbackIpHasher hasher, FeedbackServerFacts server,
        TimeProvider clock, MissingScriptWarning? warning = null)
    {
        _repo = repo;
        _hasher = hasher;
        _server = server;
        _clock = clock;
        _warning = warning;
    }

    public Task<WebsiteFeedbackAdded> AddAsync(WebsiteFeedbackRules.Input input, IPAddress? client)
    {
        var (subject, body) = WebsiteFeedbackMail.Compose(input.Stars, input.Text, input.Source, _clock.GetUtcNow().UtcDateTime, _server.Production);
        return _repo.AddAsync(input.Stars, input.Text, input.Source, _hasher.Hash(client), subject, body);
    }

    public async Task<WebsiteFeedbackList> GetListAsync(WebsiteFeedbackRules.ListQuery query)
    {
        try
        {
            return await _repo.GetListAsync(query.From, query.To, query.Source, query.Stars, WebsiteFeedbackRules.MaxListRows);
        }
        catch (MissingScriptException missing)
        {
            _warning?.FellBack(missing, "the table feedback list answers 503");
            throw new WorkflowException(503, NotAvailable);
        }
    }
}
