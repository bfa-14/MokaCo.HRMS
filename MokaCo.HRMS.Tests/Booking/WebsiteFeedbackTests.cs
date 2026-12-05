using System.Net;
using System.Reflection;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Metadata;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Api.Auth;
using MokaCo.HRMS.Api.Controllers;
using MokaCo.HRMS.Api.PublicBooking;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Services.Booking;
using MokaCo.HRMS.Services.Core;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Booking;

/// <summary>
/// Script 132, table feedback from the website: how the body is read and cleaned, the guest's sentences and codes, the
/// owner's mail, the address hash, the doors of the two endpoints (anonymous with the booking API's origin gate and its
/// own rate limit; the staff list behind FEEDBACK_VIEW), the limiter's 429 body, and the setting's rule. No database.
/// </summary>
public class WebsiteFeedbackTests
{
    private static JsonElement Json(string text) => JsonDocument.Parse(text).RootElement.Clone();

    /* ---- the body ---- */

    [Fact]
    public void A_body_is_read_and_cleaned()
    {
        var (input, problem) = WebsiteFeedbackRules.Read(Json("""{ "stars": 4, "text": "  Great\r\n\tcoffee  ", "source": " QR-Verdun " }"""));
        Assert.Null(problem);
        Assert.Equal(new WebsiteFeedbackRules.Input(4, "Great coffee", "qr-verdun"), input);
    }

    [Fact]
    public void Names_are_read_in_any_case_and_other_fields_are_ignored()
    {
        var (input, _) = WebsiteFeedbackRules.Read(Json("""{ "STARS": 5, "Text": null, "name": "nobody", "Source": null }"""));
        Assert.Equal(new WebsiteFeedbackRules.Input(5, null, "unknown"), input);
    }

    [Theory]
    [InlineData("""{ "text": "no stars" }""")]
    [InlineData("""{ "stars": null }""")]
    [InlineData("""{ "stars": 0 }""")]
    [InlineData("""{ "stars": 6 }""")]
    [InlineData("""{ "stars": -1 }""")]
    [InlineData("""{ "stars": 4.5 }""")]
    [InlineData("""{ "stars": "4" }""")]
    [InlineData("""{ "stars": true }""")]
    [InlineData("""{ "stars": 99999999999999 }""")]
    public void Stars_outside_1_to_5_are_400_on_the_stars_field(string body)
    {
        var (input, problem) = WebsiteFeedbackRules.Read(Json(body));
        Assert.Null(input);
        Assert.Equal(new WebsiteFeedbackRules.Problem("Please choose from 1 to 5 stars.", "stars"), problem);
    }

    [Fact]
    public void A_whole_number_written_with_a_decimal_point_counts()
        => Assert.Equal(4, WebsiteFeedbackRules.Read(Json("""{ "stars": 4.0 }""")).Input?.Stars);

    [Theory]
    [InlineData("[1, 2]", null)]
    [InlineData("\"stars\"", null)]
    [InlineData("4", null)]
    [InlineData("""{ "stars": 4, "text": 12 }""", "text")]
    [InlineData("""{ "stars": 4, "source": ["qr"] }""", "source")]
    public void Anything_but_an_object_of_strings_is_unreadable(string body, string? field)
        => Assert.Equal(new WebsiteFeedbackRules.Problem(WebsiteFeedbackRules.UnreadableSentence, field), WebsiteFeedbackRules.Read(Json(body)).Problem);

    /* ---- strings .NET will not turn into text (FB-R1-1: these were 500s) ---- */

    [Fact]
    public void Half_an_emoji_at_the_end_of_the_text_is_dropped_and_the_feedback_kept()
    {
        // What JSON.stringify writes for 'Great coffee 👍'.slice(0, 14): the high half alone, as an escape.
        var (input, problem) = WebsiteFeedbackRules.Read(Json("""{"stars":5,"text":"Great coffee \ud83d","source":"qr-verdun"}"""));
        Assert.Null(problem);
        Assert.Equal(new WebsiteFeedbackRules.Input(5, "Great coffee", "qr-verdun"), input);
    }

    [Fact]
    public void A_lone_half_inside_the_text_or_the_source_is_dropped_and_the_rest_read_with_its_escapes()
    {
        var (input, problem) = WebsiteFeedbackRules.Read(Json("""{"stars":4,"text":"a\udc00b \u00e9t\u00e9\n\"ok\" \ud83d\ude00","source":"qr-\udc00verdun"}"""));
        Assert.Null(problem);
        Assert.Equal(new WebsiteFeedbackRules.Input(4, "ab été \"ok\" 😀", "qr-verdun"), input);
    }

    [Fact]
    public void A_name_holding_half_a_pair_is_ignored_like_any_other_field()
    {
        var (input, problem) = WebsiteFeedbackRules.Read(Json("""{"x\ud800":1,"stars":4}"""));
        Assert.Null(problem);
        Assert.Equal(new WebsiteFeedbackRules.Input(4, null, "unknown"), input);
    }

    [Fact]
    public void Bytes_that_are_not_UTF8_inside_the_text_are_unreadable_never_an_exception()
    {
        // The parser lets a raw 0xE9 through inside a string; reading it is what fails.
        var bytes = Encoding.ASCII.GetBytes("""{"stars":4,"text":"caf?"}""");
        bytes[Array.IndexOf(bytes, (byte)'?')] = 0xE9;
        var root = JsonDocument.Parse(bytes).RootElement.Clone();

        var (input, problem) = WebsiteFeedbackRules.Read(root);
        Assert.Null(input);
        Assert.Equal(new WebsiteFeedbackRules.Problem(WebsiteFeedbackRules.UnreadableSentence, "text"), problem);
    }

    /* ---- the text ---- */

    [Theory]
    [InlineData(null, null)]
    [InlineData("", null)]
    [InlineData("  \r\n\t ", null)]
    [InlineData("Line one\nline two", "Line one line two")]
    [InlineData("tabs\tand\r\nnew  lines", "tabs and new lines")]
    [InlineData("  many     spaces  ", "many spaces")]
    [InlineData("\u202Ereversed\u202C and \u2066isolated\u2069", "reversed and isolated")]
    [InlineData("قهوة ممتازة ☕", "قهوة ممتازة ☕")]
    [InlineData("no\u00A0break and\u2028separator", "no break and separator")]
    public void The_text_is_one_clean_line(string? raw, string? expected)
        => Assert.Equal(expected, WebsiteFeedbackRules.CleanText(raw));

    [Fact]
    public void Control_characters_and_half_pairs_are_removed()
    {
        Assert.Equal("bell and null gone", WebsiteFeedbackRules.CleanText("bell\u0007 and null\u0000 gone"));
        Assert.Equal("broken pair", WebsiteFeedbackRules.CleanText("broken \uD83D pair"));
        Assert.Equal("ends", WebsiteFeedbackRules.CleanText("ends\uDE00"));
        Assert.Equal("smile \uD83D\uDE00 kept", WebsiteFeedbackRules.CleanText("smile \uD83D\uDE00 kept"));
    }

    [Fact]
    public void A_long_text_is_cut_at_1000_characters_not_refused()
    {
        var cleaned = WebsiteFeedbackRules.CleanText(new string('a', 5000));
        Assert.Equal(1000, cleaned!.Length);
    }

    [Fact]
    public void The_cut_never_splits_a_character_of_two_halves()
    {
        var raw = new string('a', 999) + "\uD83D\uDE00" + "tail";      // an emoji across the 1000th character
        var cleaned = WebsiteFeedbackRules.CleanText(raw)!;
        Assert.Equal(999, cleaned.Length);
        Assert.False(char.IsHighSurrogate(cleaned[^1]));
    }

    /* ---- the source ---- */

    [Theory]
    [InlineData("qr-verdun", "qr-verdun")]
    [InlineData("  QR-Verdun  ", "qr-verdun")]
    [InlineData("qr verdun!", "qrverdun")]
    [InlineData("table_7", "table_7")]
    [InlineData("", "unknown")]
    [InlineData(null, "unknown")]
    [InlineData("!!! ???", "unknown")]
    [InlineData("مقهى", "unknown")]
    public void The_source_keeps_lower_case_letters_digits_dashes_and_underscores(string? raw, string expected)
        => Assert.Equal(expected, WebsiteFeedbackRules.CleanSource(raw));

    [Fact]
    public void The_source_is_cut_at_40()
        => Assert.Equal(new string('x', 40), WebsiteFeedbackRules.CleanSource(new string('X', 90)));

    /* ---- the procedure's refusals as the website reads them ---- */

    [Fact]
    public void The_day_limit_is_429_rate_limited_with_its_own_sentence()
    {
        var (status, code, error, field) = WebsiteFeedbackRules.ClassifyRefusal(WebsiteFeedbackRules.DayLimitSentence);
        Assert.Equal((429, "rate_limited", WebsiteFeedbackRules.DayLimitSentence, (string?)null), (status, code, error, field));
    }

    [Fact]
    public void The_procedures_day_limit_sentence_is_the_one_the_api_knows()
    {
        var script = File.ReadAllText(Path.Combine(DocsDir(), "132_website_feedback.sql"));
        Assert.Contains($"RAISERROR('{WebsiteFeedbackRules.DayLimitSentence}', 16, 1);", script);
        Assert.Contains($"RAISERROR('{WebsiteFeedbackRules.StarsSentence}', 16, 1);", script);
    }

    [Theory]
    [InlineData("Please choose from 1 to 5 stars.", 400, "invalid_input", "stars")]
    [InlineData("The source may hold only the letters a to z, digits, - and _.", 400, "invalid_input", "source")]
    [InlineData("The feedback could not be saved just now (busy). Try again in a moment.", 503, "unavailable", null)]
    [InlineData(null, 503, "unavailable", null)]
    public void Other_refusals(string? message, int status, string code, string? field)
    {
        var classified = WebsiteFeedbackRules.ClassifyRefusal(message);
        Assert.Equal((status, code, field), (classified.Status, classified.Code, classified.Field));
        if (status == 503) Assert.Equal("Sorry, we could not send your feedback right now.", classified.Error);
    }

    /* ---- the owner's mail ---- */

    [Fact]
    public void The_mail_says_the_stars_the_text_the_place_and_the_Beirut_time()
    {
        var (subject, body) = WebsiteFeedbackMail.Compose(4, "Lovely flat white", "qr-verdun", new DateTime(2026, 11, 26, 12, 32, 0, DateTimeKind.Utc), production: true);

        Assert.Equal("Table feedback \u00B7 4/5 \u00B7 qr-verdun", subject);
        Assert.Equal("Stars:  4/5\r\nSays:   Lovely flat white\r\nWhere:  qr-verdun\r\nWhen:   2026-11-26 14:32 (Beirut)", body);
    }

    [Fact]
    public void No_text_reads_as_a_dash_and_summer_time_is_Beirut_summer_time()
    {
        var (_, body) = WebsiteFeedbackMail.Compose(5, null, "unknown", new DateTime(2026, 7, 1, 21, 30, 0, DateTimeKind.Utc), production: true);
        Assert.Contains("Says:   \u2014\r\n", body);
        Assert.EndsWith("When:   2026-07-02 00:30 (Beirut)", body);
    }

    [Fact]
    public void A_test_system_says_so_first_in_the_subject()
    {
        var (subject, _) = WebsiteFeedbackMail.Compose(2, "x", "qr-verdun", DateTime.UtcNow, production: false);
        Assert.Equal("[TEST] Table feedback \u00B7 2/5 \u00B7 qr-verdun", subject);
    }

    [Fact]
    public void The_longest_subject_fits_the_outbox()
    {
        var (subject, _) = WebsiteFeedbackMail.Compose(5, null, new string('x', WebsiteFeedbackRules.MaxSource), DateTime.UtcNow, production: false);
        Assert.True(subject.Length <= 200);
    }

    /* ---- the address hash ---- */

    private const string Secret = "a-test-signing-key-that-is-long-enough-0123456789";

    [Fact]
    public void The_address_is_a_keyed_hash_of_64_lower_case_hex_characters()
    {
        var hash = new FeedbackIpHasher(Secret).Hash(IPAddress.Parse("203.0.113.7"));
        Assert.Matches("^[0-9a-f]{64}$", hash);
        Assert.Equal(hash, new FeedbackIpHasher(Secret).Hash(IPAddress.Parse("203.0.113.7")));
    }

    [Fact]
    public void Another_address_or_another_server_gives_another_hash()
    {
        var hasher = new FeedbackIpHasher(Secret);
        Assert.NotEqual(hasher.Hash(IPAddress.Parse("203.0.113.7")), hasher.Hash(IPAddress.Parse("203.0.113.8")));
        Assert.NotEqual(hasher.Hash(IPAddress.Parse("203.0.113.7")), new FeedbackIpHasher(Secret + "x").Hash(IPAddress.Parse("203.0.113.7")));

        // Not a plain SHA-256 of the address: the server's key is in it.
        var plain = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes("203.0.113.7")));
        Assert.NotEqual(plain, hasher.Hash(IPAddress.Parse("203.0.113.7")));
    }

    [Fact]
    public void An_IPv4_address_seen_as_IPv6_shares_its_hash_and_no_address_has_one_too()
    {
        var hasher = new FeedbackIpHasher(Secret);
        Assert.Equal(hasher.Hash(IPAddress.Parse("203.0.113.7")), hasher.Hash(IPAddress.Parse("::ffff:203.0.113.7")));
        Assert.Matches("^[0-9a-f]{64}$", hasher.Hash(null));
    }

    [Fact]
    public void The_hasher_needs_the_servers_key()
        => Assert.Throws<ArgumentException>(() => new FeedbackIpHasher(" "));

    /* ---- the service ---- */

    private sealed class FixedClock(DateTimeOffset now) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => now;
    }

    private sealed class FakeRepo : IWebsiteFeedbackRepository
    {
        public (int Stars, string? Text, string Source, string IpHash, string Subject, string Body)? Added;
        public Exception? Throw;

        public Task<WebsiteFeedbackAdded> AddAsync(int stars, string? text, string source, string ipHash, string subject, string body)
        {
            if (Throw is not null) throw Throw;
            Added = (stars, text, source, ipHash, subject, body);
            return Task.FromResult(new WebsiteFeedbackAdded { FeedbackId = 1, EmailId = 7, Queued = 1 });
        }

        public Task<WebsiteFeedbackList> GetListAsync(DateTime fromDate, DateTime toDate, string? source, int? stars, int maxRows)
            => Throw is not null ? throw Throw : Task.FromResult(new WebsiteFeedbackList([], new WebsiteFeedbackSummary(), []));
    }

    private static WebsiteFeedbackService Service(FakeRepo repo, bool production = true)
        => new(repo, new FeedbackIpHasher(Secret), new FeedbackServerFacts(production),
               new FixedClock(new DateTimeOffset(2026, 11, 26, 12, 32, 0, TimeSpan.Zero)));

    [Fact]
    public async Task The_service_stores_the_hash_never_the_address_and_composes_the_mail()
    {
        var repo = new FakeRepo();
        await Service(repo, production: false).AddAsync(new WebsiteFeedbackRules.Input(3, "ok", "qr-verdun"), IPAddress.Parse("198.51.100.4"));

        var added = repo.Added!.Value;
        Assert.Equal(new FeedbackIpHasher(Secret).Hash(IPAddress.Parse("198.51.100.4")), added.IpHash);
        Assert.DoesNotContain("198.51.100.4", $"{added}");
        Assert.Equal("[TEST] Table feedback \u00B7 3/5 \u00B7 qr-verdun", added.Subject);
        Assert.EndsWith("When:   2026-11-26 14:32 (Beirut)", added.Body);
    }

    [Fact]
    public async Task A_database_without_script_132_makes_the_staff_list_a_503()
    {
        var repo = new FakeRepo { Throw = new MissingScriptException(Scripts.WebsiteFeedback132, "booking.usp_WebsiteFeedback_GetList", 2812) };
        var refused = await Assert.ThrowsAsync<WorkflowException>(() =>
            Service(repo).GetListAsync(new WebsiteFeedbackRules.ListQuery(new DateTime(2026, 11, 1), new DateTime(2026, 11, 30), null, null)));
        Assert.Equal(503, refused.StatusCode);
    }

    /* ---- the public endpoint, without a database ---- */

    private sealed class FakeService : IWebsiteFeedbackService
    {
        public WebsiteFeedbackRules.Input? Input;
        public IPAddress? Client;
        public Exception? Throw;

        public Task<WebsiteFeedbackAdded> AddAsync(WebsiteFeedbackRules.Input input, IPAddress? client)
        {
            if (Throw is not null) throw Throw;
            (Input, Client) = (input, client);
            return Task.FromResult(new WebsiteFeedbackAdded { FeedbackId = 1 });
        }

        public Task<WebsiteFeedbackList> GetListAsync(WebsiteFeedbackRules.ListQuery query) => throw new NotSupportedException();
    }

    private static Task<(int Status, JsonElement Body, string? RetryAfter)> Post(FakeService service, string body, string? contentType = "application/json")
        => Post(service, Encoding.UTF8.GetBytes(body), contentType);

    private static async Task<(int Status, JsonElement Body, string? RetryAfter)> Post(FakeService service, byte[] body, string? contentType)
    {
        var http = new DefaultHttpContext();
        http.Request.Method = "POST";
        http.Request.ContentType = contentType;
        http.Request.Body = new MemoryStream(body);
        http.Connection.RemoteIpAddress = IPAddress.Parse("192.0.2.10");
        var controller = new PublicFeedbackController(service) { ControllerContext = new ControllerContext { HttpContext = http } };

        var result = (ObjectResult)await controller.Post(CancellationToken.None);
        var json = JsonSerializer.SerializeToElement(result.Value, JsonSerializerOptions.Web);
        return (result.StatusCode ?? 200, json, http.Response.Headers.RetryAfter.ToString() is { Length: > 0 } r ? r : null);
    }

    [Fact]
    public async Task A_good_body_is_200_ok_and_reaches_the_service_cleaned_with_the_callers_address()
    {
        var service = new FakeService();
        var (status, body, _) = await Post(service, """{"stars":5,"text":" Merci\n!","source":"QR-Verdun"}""");

        Assert.Equal(200, status);
        Assert.True(body.GetProperty("ok").GetBoolean());
        Assert.Equal(new WebsiteFeedbackRules.Input(5, "Merci !", "qr-verdun"), service.Input);
        Assert.Equal(IPAddress.Parse("192.0.2.10"), service.Client);
    }

    [Theory]
    [InlineData("not json at all", null)]
    [InlineData("", null)]
    [InlineData("{\"stars\":4", null)]
    [InlineData("{\"stars\":9}", "stars")]
    public async Task A_bad_body_is_400_invalid_input_with_one_sentence(string raw, string? field)
    {
        var service = new FakeService();
        var (status, body, _) = await Post(service, raw);

        Assert.Equal(400, status);
        Assert.Equal("invalid_input", body.GetProperty("code").GetString());
        Assert.False(string.IsNullOrWhiteSpace(body.GetProperty("error").GetString()));
        Assert.Equal(field, body.GetProperty("field").GetString());
        Assert.Null(service.Input);
    }

    [Theory]
    [InlineData("text/plain")]
    [InlineData("text/plain;charset=UTF-8")]
    [InlineData("application/x-www-form-urlencoded")]
    [InlineData("multipart/form-data; boundary=x")]
    [InlineData(null)]
    public async Task Only_JSON_is_read_so_another_sites_form_cannot_post_through_its_visitors(string? contentType)
    {
        // What <form enctype="text/plain"> sends with name '{"stars":1,"text":"spam from another site","x":"' and value 'y"}':
        // a browser sends it from any page without asking first, and nginx gives it the site's own Origin (FB-R1-2).
        var service = new FakeService();
        var (status, body, _) = await Post(service, """{"stars":1,"text":"spam from another site","x":"=y"}""", contentType);

        Assert.Equal(400, status);
        Assert.Equal("invalid_input", body.GetProperty("code").GetString());
        Assert.Equal(WebsiteFeedbackRules.UnreadableSentence, body.GetProperty("error").GetString());
        Assert.Equal(JsonValueKind.Null, body.GetProperty("field").ValueKind);
        Assert.Null(service.Input);
    }

    [Theory]
    [InlineData("application/json; charset=utf-8")]
    [InlineData("Application/JSON")]
    public async Task JSON_with_a_charset_or_in_capitals_is_read(string contentType)
        => Assert.Equal(200, (await Post(new FakeService(), """{"stars":3}""", contentType)).Status);

    [Fact]
    public async Task Half_an_emoji_cut_by_the_site_is_200_and_reaches_the_service_without_it()
    {
        var service = new FakeService();
        var (status, _, _) = await Post(service, """{"stars":5,"text":"Great coffee \ud83d","source":"qr-verdun"}""");
        Assert.Equal(200, status);
        Assert.Equal(new WebsiteFeedbackRules.Input(5, "Great coffee", "qr-verdun"), service.Input);
    }

    [Fact]
    public async Task A_body_that_is_not_UTF8_is_400_invalid_input_never_500()
    {
        var bytes = Encoding.ASCII.GetBytes("""{"stars":4,"text":"caf?","ignored":"?"}""");
        bytes[Array.IndexOf(bytes, (byte)'?')] = 0xE9;
        var service = new FakeService();
        var (status, body, _) = await Post(service, bytes, "application/json");

        Assert.Equal(400, status);
        Assert.Equal("invalid_input", body.GetProperty("code").GetString());
        Assert.Equal(JsonValueKind.Null, body.GetProperty("field").ValueKind);
        Assert.Null(service.Input);
    }

    [Fact]
    public void The_endpoint_answers_503_unavailable_while_the_door_has_never_read_its_settings()
    {
        var unread = typeof(PublicFeedbackController).GetMethod(nameof(PublicFeedbackController.Post))!.GetCustomAttribute<WhileGateUnreadAttribute>();
        Assert.NotNull(unread);
        Assert.Equal(WebsiteFeedbackRules.UnavailableSentence, unread.Error);
        Assert.Equal("unavailable", unread.Code);
    }

    [Fact]
    public void Program_answers_a_form_the_binder_cannot_read_on_this_path_with_the_unreadable_sentence()
    {
        var program = File.ReadAllText(Path.Combine(DocsDir(), "..", "MokaCo.HRMS.API", "Program.cs"));
        Assert.Contains("if (context.HttpContext.Request.Path.StartsWithSegments(PublicFeedbackController.Path))", program);
        Assert.Contains("error = WebsiteFeedbackRules.UnreadableSentence,", program);
    }

    [Fact]
    public async Task The_day_limit_is_429_rate_limited_with_retry_after()
    {
        var (status, body, retryAfter) = await Post(new FakeService { Throw = SqlRefusal(WebsiteFeedbackRules.DayLimitSentence) }, """{"stars":4}""");

        Assert.Equal(429, status);
        Assert.Equal("rate_limited", body.GetProperty("code").GetString());
        Assert.Equal(WebsiteFeedbackRules.DayLimitSentence, body.GetProperty("error").GetString());
        Assert.Equal("3600", retryAfter);
    }

    [Fact]
    public async Task A_database_without_script_132_or_down_is_503_unavailable()
    {
        foreach (var failure in new Exception[]
                 {
                     new MissingScriptException(Scripts.WebsiteFeedback132, "booking.usp_WebsiteFeedback_Add", 2812),
                     new TimeoutException("the database did not answer"),
                     SqlRefusal("The feedback could not be saved just now (busy). Try again in a moment."),
                 })
        {
            var (status, body, _) = await Post(new FakeService { Throw = failure }, """{"stars":4}""");
            Assert.Equal(503, status);
            Assert.Equal("unavailable", body.GetProperty("code").GetString());
            Assert.Equal("Sorry, we could not send your feedback right now.", body.GetProperty("error").GetString());
        }
    }

    /// <summary>A SqlException 50000 as the server sends it (the type has no public constructor).</summary>
    private static SqlException SqlRefusal(string message)
    {
        const BindingFlags Hidden = BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Instance;
        var errorCtor = typeof(SqlError).GetConstructor(Hidden, null,
            [typeof(int), typeof(byte), typeof(byte), typeof(string), typeof(string), typeof(string), typeof(int), typeof(Exception)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlError constructor to build a test error.");
        var error = (SqlError)errorCtor.Invoke([50000, (byte)1, (byte)16, "test", message, "", 0, null]);
        var errors = (SqlErrorCollection)Activator.CreateInstance(typeof(SqlErrorCollection), nonPublic: true)!;
        typeof(SqlErrorCollection).GetMethod("Add", Hidden, null, [typeof(SqlError)], null)!.Invoke(errors, [error]);
        var create = typeof(SqlException).GetMethod("CreateException", BindingFlags.NonPublic | BindingFlags.Static, null,
            [typeof(SqlErrorCollection), typeof(string)], null)
            ?? throw new InvalidOperationException("Microsoft.Data.SqlClient changed: no SqlException.CreateException.");
        return (SqlException)create.Invoke(null, [errors, "16.00.4000"])!;
    }

    /* ---- the limiter's refusal (Program.cs OnRejected writes it for this path) ---- */

    [Fact]
    public async Task The_limiters_refusal_is_429_with_a_sentence_and_retry_after_60()
    {
        var http = new DefaultHttpContext();
        http.Response.Body = new MemoryStream();

        await PublicFeedbackController.WriteTooFastAsync(http, CancellationToken.None);

        Assert.Equal(429, http.Response.StatusCode);
        Assert.Equal("60", http.Response.Headers.RetryAfter.ToString());
        http.Response.Body.Position = 0;
        var body = JsonDocument.Parse(http.Response.Body).RootElement;
        Assert.Equal("rate_limited", body.GetProperty("code").GetString());
        Assert.Equal(WebsiteFeedbackRules.TooFastSentence, body.GetProperty("error").GetString());
    }

    [Fact]
    public void Program_answers_the_feedback_path_with_that_body()
    {
        var program = File.ReadAllText(Path.Combine(DocsDir(), "..", "MokaCo.HRMS.API", "Program.cs"));
        Assert.Contains("path.StartsWithSegments(PublicFeedbackController.Path)", program);
        Assert.Contains("await PublicFeedbackController.WriteTooFastAsync(http, cancellationToken);", program);
        Assert.Contains("options.AddPolicy(PublicFeedbackController.RateLimitPolicy,", program);
    }

    /* ---- the doors ---- */

    [Fact]
    public void The_public_endpoint_is_anonymous_behind_the_booking_door_and_its_own_rate_limit()
    {
        var type = typeof(PublicFeedbackController);
        Assert.Equal("api/public/feedback", type.GetCustomAttribute<RouteAttribute>()?.Template);
        Assert.Equal(PublicFeedbackController.Path, "/" + type.GetCustomAttribute<RouteAttribute>()?.Template);
        Assert.NotNull(type.GetCustomAttribute<AllowAnonymousAttribute>());
        Assert.NotNull(type.GetCustomAttribute<PublicBookingAccessAttribute>());
        Assert.Equal(PublicBookingController.BookingCorsPolicy, type.GetCustomAttribute<EnableCorsAttribute>()?.PolicyName);

        var post = type.GetMethod(nameof(PublicFeedbackController.Post))!;
        Assert.NotNull(post.GetCustomAttribute<HttpPostAttribute>());
        Assert.Equal("public-feedback", post.GetCustomAttribute<EnableRateLimitingAttribute>()?.PolicyName);
        Assert.Equal(16 * 1024, ((IRequestSizeLimitMetadata)post.GetCustomAttribute<RequestSizeLimitAttribute>()!).MaxRequestBodySize);
        Assert.Null(post.GetCustomAttribute<HasPermissionAttribute>());

        // The paused switch of online booking does not stop feedback.
        Assert.Null(post.GetCustomAttribute<PausesWithWebsiteAttribute>());
        Assert.Null(post.GetCustomAttribute<GatewayReturnAttribute>());
    }

    [Fact]
    public void The_staff_list_needs_FEEDBACK_VIEW_and_is_never_anonymous()
    {
        var type = typeof(FeedbackController);
        Assert.Equal("api/feedback", type.GetCustomAttribute<RouteAttribute>()?.Template);
        Assert.Null(type.GetCustomAttribute<AllowAnonymousAttribute>());

        var get = type.GetMethod(nameof(FeedbackController.GetList))!;
        Assert.NotNull(get.GetCustomAttribute<HttpGetAttribute>());
        Assert.Null(get.GetCustomAttribute<AllowAnonymousAttribute>());
        Assert.Equal(HasPermissionAttribute.Prefix + "FEEDBACK_VIEW", get.GetCustomAttribute<HasPermissionAttribute>()?.Policy);
    }

    /* ---- the staff list ---- */

    [Theory]
    [InlineData(null, "2026-11-30", null, "Choose the period")]
    [InlineData("2026-11-01", "", null, "Choose the period")]
    [InlineData("01/11/2026", "2026-11-30", null, "written like 2026-11-01")]
    [InlineData("9999-12-01", "9999-12-31", null, "from 2000 to 2100")]
    [InlineData("9999-12-31", "9999-12-31", null, "from 2000 to 2100")]
    [InlineData("2100-12-31", "2101-01-01", null, "from 2000 to 2100")]
    [InlineData("1999-12-31", "2000-01-01", null, "from 2000 to 2100")]
    [InlineData("2026-11-30", "2026-11-01", null, "cannot be before")]
    [InlineData("2026-01-01", "2027-01-02", null, "366 days or less")]
    [InlineData("2026-11-01", "2026-11-30", "6", "stars must be")]
    [InlineData("2026-11-01", "2026-11-30", "four", "stars must be")]
    public void A_bad_list_query_is_refused_with_a_sentence(string? from, string? to, string? stars, string words)
    {
        var (query, error) = WebsiteFeedbackRules.ReadListQuery(from, to, null, stars);
        Assert.Null(query);
        Assert.Contains(words, error);
    }

    [Fact]
    public void A_good_list_query_keeps_366_days_and_cleans_the_source()
    {
        var (query, error) = WebsiteFeedbackRules.ReadListQuery("2028-01-01", "2028-12-31", " QR-Verdun ", "5");   // 2028 is a leap year: 366 days
        Assert.Null(error);
        Assert.Equal(new WebsiteFeedbackRules.ListQuery(new DateTime(2028, 1, 1), new DateTime(2028, 12, 31), "qr-verdun", 5), query);

        Assert.Null(WebsiteFeedbackRules.ReadListQuery("2026-11-01", "2026-11-01", "  ", "").Query!.Source);
        Assert.Null(WebsiteFeedbackRules.ReadListQuery("2100-01-01", "2100-12-31", null, null).Error);
    }

    [Fact]
    public void The_list_answers_items_summary_by_stars_sources_and_truncated_never_the_hash()
    {
        var list = new WebsiteFeedbackList(
            [new WebsiteFeedbackRow { FeedbackId = 9, Stars = 4, Text = null, Source = "qr-verdun", CreatedUtc = new DateTime(2026, 11, 26, 12, 32, 0) }],
            new WebsiteFeedbackSummary { Count = 3, Average = 4.25m, Stars1 = 0, Stars2 = 1, Stars3 = 0, Stars4 = 1, Stars5 = 1 },
            ["qr-verdun", "unknown"]);

        var json = JsonSerializer.SerializeToElement(FeedbackController.Shape(list), JsonSerializerOptions.Web);

        var item = json.GetProperty("items")[0];
        Assert.Equal(9, item.GetProperty("id").GetInt32());
        Assert.Equal(JsonValueKind.Null, item.GetProperty("text").ValueKind);
        Assert.Equal("2026-11-26T12:32:00Z", item.GetProperty("createdUtc").GetString());
        Assert.Equal(3, json.GetProperty("summary").GetProperty("count").GetInt32());
        Assert.Equal(4.25m, json.GetProperty("summary").GetProperty("average").GetDecimal());
        Assert.Equal(1, json.GetProperty("summary").GetProperty("byStars").GetProperty("2").GetInt32());
        Assert.Equal(0, json.GetProperty("summary").GetProperty("byStars").GetProperty("1").GetInt32());
        Assert.Equal(new[] { "qr-verdun", "unknown" }, json.GetProperty("sources").EnumerateArray().Select(s => s.GetString()).ToArray());
        Assert.True(json.GetProperty("truncated").GetBoolean());          // 3 matched, 1 returned
        Assert.DoesNotContain("hash", json.GetRawText(), StringComparison.OrdinalIgnoreCase);
    }

    /* ---- the setting ---- */

    [Theory]
    [InlineData("noreply@mokanco.com.lb")]
    [InlineData("owner@example.com; manager@example.com")]
    [InlineData("owner@example.com,manager@example.com")]
    [InlineData(" owner@example.com ; ")]
    [InlineData("")]
    [InlineData(null)]
    public void FeedbackEmailTo_takes_addresses_separated_by_semicolons_or_commas(string? value)
        => Assert.Null(SettingValueRules.Problem("FeedbackEmailTo", value));

    [Theory]
    [InlineData("not-an-address")]
    [InlineData("owner@example")]
    [InlineData("owner@example.com manager@example.com")]
    [InlineData("owner@@example.com")]
    [InlineData("owner@.com")]
    [InlineData("owner@example.com; bad")]
    [InlineData("Owner <owner@example.com>")]
    public void FeedbackEmailTo_refuses_anything_else_naming_it(string value)
    {
        var problem = SettingValueRules.Problem("FeedbackEmailTo", value);
        Assert.NotNull(problem);
        Assert.Contains("is not an e-mail address", problem);
    }

    [Fact]
    public void An_address_longer_than_the_outbox_takes_is_refused()
        => Assert.NotNull(SettingValueRules.Problem("FeedbackEmailTo", new string('a', 145) + "@example.com"));

    /* ---- helpers ---- */

    private static string DocsDir()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var docs = Path.Combine(dir.FullName, "docs");
            if (File.Exists(Path.Combine(docs, "132_website_feedback.sql")))
                return docs;
        }
        throw new InvalidOperationException("docs/132_website_feedback.sql not found above the test output.");
    }
}
