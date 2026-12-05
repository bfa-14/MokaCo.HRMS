using System.Data;
using System.Net;
using System.Text.RegularExpressions;
using Dapper;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Services.Booking;
using MokaCo.HRMS.Tests.Attendance;

namespace MokaCo.HRMS.Tests.Booking;

/// <summary>
/// Script 132 (docs/132_website_feedback.sql) against the database the API uses: a feedback stored with its hash and its
/// mail queued through the bookings mailbox, read back by the staff list as the repository reads it; the 21st of a day
/// from one address refused with the sentence the API answers 429 for; the script run again keeping the owner's address.
/// Each test runs inside a transaction that is rolled back. Skipped, with the reason, when no database is reachable.
/// </summary>
[Collection(DatabaseCollection.Name)]
public class WebsiteFeedbackDbTests
{
    private const string Secret = "a-test-signing-key-that-is-long-enough-0123456789";

    private static async Task RequireScriptAsync(SqlConnection db, SqlTransaction tx)
    {
        var there = await db.ExecuteScalarAsync<int>("SELECT IIF(OBJECT_ID('booking.usp_WebsiteFeedback_Add') IS NOT NULL, 1, 0)", transaction: tx);
        Assert.True(there == 1, "apply docs/132_website_feedback.sql");
    }

    private static async Task SetAsync(SqlConnection db, SqlTransaction tx, string key, string value)
        => await db.ExecuteAsync(
            "IF EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = @Key) UPDATE core.SETTING SET SettingValue = @Value WHERE SettingKey = @Key " +
            "ELSE INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES (@Key, @Value, 'string');",
            new { Key = key, Value = value }, tx);

    [DbFact]
    public async Task A_feedback_is_stored_mailed_through_the_bookings_mailbox_and_listed()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        try
        {
            await RequireScriptAsync(db, tx);
            await SetAsync(db, tx, "FeedbackEmailTo", "zz-owner@example.invalid");
            await SetAsync(db, tx, "BookingFromEmail", "zz-bookings@example.invalid");

            var hash = new FeedbackIpHasher(Secret).Hash(IPAddress.Parse("198.51.100.23"));
            var now = DateTime.UtcNow;
            var (subject, body) = WebsiteFeedbackMail.Compose(4, "ZZ script 132 test", "zz-qr-test", now, production: false);

            var added = await db.QuerySingleAsync<WebsiteFeedbackAdded>("booking.usp_WebsiteFeedback_Add",
                WebsiteFeedbackRepository.AddParameters(4, "ZZ script 132 test", "zz-qr-test", hash, subject, body), tx,
                commandType: CommandType.StoredProcedure);

            Assert.Equal(1, added.Queued);
            Assert.NotNull(added.EmailId);

            var stored = await db.QuerySingleAsync<(int Stars, string Text, string Source, string IpHash, int? EmailId)>(
                "SELECT CAST(Stars AS INT), [Text], Source, IpHash, EmailId FROM booking.WEBSITE_FEEDBACK WHERE FeedbackId = @Id",
                new { Id = added.FeedbackId }, tx);
            Assert.Equal((4, "ZZ script 132 test", "zz-qr-test", hash, added.EmailId), stored);

            var mail = await db.QuerySingleAsync<(string ToAddress, string Subject, string Body, string MailKind, string SmtpAccount, string FromEmail, int? BookingId)>(
                "SELECT ToAddress, [Subject], Body, MailKind, SmtpAccount, FromEmail, BookingId FROM core.EMAIL_OUTBOX WHERE EmailId = @Id",
                new { Id = added.EmailId }, tx);
            Assert.Equal(("zz-owner@example.invalid", "[TEST] Table feedback \u00B7 4/5 \u00B7 zz-qr-test", body, "Feedback", "Booking", "zz-bookings@example.invalid", (int?)null), mail);

            // the staff list, read exactly as the repository reads it (its Beirut day is today's or yesterday's in UTC)
            var beirutToday = BeirutTime.FromUtc(now).Date;
            using var grid = await db.QueryMultipleAsync("booking.usp_WebsiteFeedback_GetList",
                new { FromDate = beirutToday, ToDate = beirutToday, Source = "ZZ-QR-TEST", Stars = (int?)null, MaxRows = 2000 }, tx,
                commandType: CommandType.StoredProcedure);
            var list = await WebsiteFeedbackRepository.ReadListAsync(grid);

            var row = Assert.Single(list.Items);
            Assert.Equal(added.FeedbackId, row.FeedbackId);
            Assert.Equal(DateTimeKind.Utc, row.CreatedUtc.Kind);
            Assert.True(Math.Abs((row.CreatedUtc - now).TotalMinutes) < 2);
            Assert.Equal(1, list.Summary.Count);
            Assert.Equal(4.00m, list.Summary.Average);
            Assert.Equal(1, list.Summary.Stars4);
            Assert.Contains("zz-qr-test", list.Sources);
            Assert.False(list.Truncated);
        }
        finally
        {
            try { await tx.RollbackAsync(); } catch { /* already rolled back by an aborted batch */ }
        }
    }

    [DbFact]
    public async Task The_21st_of_a_day_from_one_address_is_the_sentence_the_api_answers_429_for()
    {
        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        try
        {
            await RequireScriptAsync(db, tx);
            await SetAsync(db, tx, "FeedbackEmailTo", "");
            var hash = new FeedbackIpHasher(Secret).Hash(IPAddress.Parse("198.51.100.99"));

            await db.ExecuteAsync(
                "INSERT INTO booking.WEBSITE_FEEDBACK (Stars, Source, IpHash) SELECT TOP (20) 5, N'zz-qr-test', @Hash FROM sys.all_objects;",
                new { Hash = hash }, tx);

            var refused = await Assert.ThrowsAsync<SqlException>(() => db.ExecuteAsync("booking.usp_WebsiteFeedback_Add",
                WebsiteFeedbackRepository.AddParameters(3, null, "zz-qr-test", hash, "s", "b"), tx, commandType: CommandType.StoredProcedure));

            Assert.Equal(50000, refused.Number);
            var (status, code, error, _) = WebsiteFeedbackRules.ClassifyRefusal(refused.Errors[0].Message);
            Assert.Equal((429, "rate_limited", WebsiteFeedbackRules.DayLimitSentence), (status, code, error));

            // nothing was written, and the caller's transaction is still usable
            Assert.Equal(20, await db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK WHERE IpHash = @Hash", new { Hash = hash }, tx));
        }
        finally
        {
            try { await tx.RollbackAsync(); } catch { /* already rolled back */ }
        }
    }

    [DbFact]
    public async Task Running_the_script_again_keeps_the_owners_address_and_adds_nothing()
    {
        var script = File.ReadAllText(Path.Combine(DocsDir(), "132_website_feedback.sql"));
        var batches = Regex.Split(script, @"^\s*GO\s*$", RegexOptions.Multiline).Where(b => !string.IsNullOrWhiteSpace(b)).ToList();

        await using var db = new SqlConnection(DbFactAttribute.ConnectionString);
        await db.OpenAsync();
        await using var tx = db.BeginTransaction();
        try
        {
            await RequireScriptAsync(db, tx);
            await SetAsync(db, tx, "FeedbackEmailTo", "zz-kept@example.invalid; zz-second@example.invalid");

            foreach (var batch in batches)
                await db.ExecuteAsync(batch, transaction: tx, commandTimeout: 120);

            Assert.Equal("zz-kept@example.invalid; zz-second@example.invalid",
                await db.ExecuteScalarAsync<string>("SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo'", transaction: tx));
            Assert.Equal(1, await db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo'", transaction: tx));
            Assert.Equal(1, await db.ExecuteScalarAsync<int>("SELECT COUNT(*) FROM security.PERMISSION WHERE Code = 'FEEDBACK_VIEW'", transaction: tx));
            Assert.Equal(("View table feedback", "Booking"), await db.QuerySingleAsync<(string, string)>(
                "SELECT [Name], Module FROM security.PERMISSION WHERE Code = 'FEEDBACK_VIEW'", transaction: tx));
            Assert.Equal(2, await db.ExecuteScalarAsync<int>(
                "SELECT COUNT(*) FROM sys.indexes WHERE object_id = OBJECT_ID('booking.WEBSITE_FEEDBACK') AND name IN ('IX_WEBSITE_FEEDBACK_Created', 'IX_WEBSITE_FEEDBACK_IpHash')",
                transaction: tx));
        }
        finally
        {
            try { await tx.RollbackAsync(); } catch { /* already rolled back */ }
        }
    }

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
