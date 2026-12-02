using System.Net;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.Logging.Abstractions;
using Moq;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Model.Payroll;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Repository.Core;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Booking;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Booking.Sis;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Tests.Booking;

/// <summary>
/// BOOKINGS TO SIS (script 133), with SIS v33 faked at the HTTP level behind the REAL SisClient and the procedures of
/// script 133 kept in memory with the same rules: the invoice goes with the first payment (its Whish number as the
/// reference), later payments go through /pay, a cancel after posting through /cancel; a booking cancelled before it was
/// sent, one made before the switch-on day, and every booking while the feature is off are never sent; SIS's 404 to the
/// import says "SIS does not have bookings yet", sends nothing else and waits an hour; a lost /pay answer is never sent again
/// by itself; a lost import is sent again after 3 minutes; "skip" = already there = posted; a refusal keeps SIS's words; an
/// unmatched branch is refused before anything is sent; a Whish payment without its number, or with one already recorded,
/// is refused.
/// </summary>
public class BookingSisTests
{
    private const string Base = "https://test.sis.example";
    private const string Password = "not-a-real-password-133b";
    private const string AccessToken = "access-token-133b-secret";
    private static readonly GatewayKeyProtector Protector = new("a-made-up-server-signing-key-for-tests-only-0123456789");
    private static readonly DateTime From = new(2026, 12, 1);

    /* ---- SIS v33 at the HTTP level ---------------------------------------------------------------------------- */

    private sealed class FakeSisV33 : HttpMessageHandler
    {
        public List<(string Path, JsonElement Body)> Posts { get; } = [];
        public Func<bool, JsonElement, (HttpStatusCode, string)> Import { get; set; } = (dry, row) => (HttpStatusCode.OK, ImportAnswer(dry, "add"));
        public Func<JsonElement, (HttpStatusCode, string)> Pay { get; set; } = _ => (HttpStatusCode.OK, """{"invoiceNumber":"INV-2026-00012","paymentNumber":"RCT-2026-00031","balanceDue":0}""");
        public Func<JsonElement, (HttpStatusCode, string)> Cancel { get; set; } = _ => (HttpStatusCode.OK, """{"invoiceNumber":"INV-2026-00012"}""");
        public string Day { get; set; } = "2026-12-02";

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var text = request.Content is null ? string.Empty : await request.Content.ReadAsStringAsync(cancellationToken);
            var path = request.RequestUri!.AbsolutePath;
            JsonElement body = default;
            if (text.Length > 0 && path.StartsWith("/api/invoicing/", StringComparison.Ordinal))
            {
                body = JsonDocument.Parse(text).RootElement.Clone();
                Posts.Add((path, body));
            }
            (HttpStatusCode Status, string Text) answer = (request.Method.Method, path) switch
            {
                ("POST", "/api/auth/login") => (HttpStatusCode.OK, "{\"accessToken\":\"" + AccessToken + "\",\"refreshToken\":\"r-133b\",\"session\":{\"company\":{\"id\":1}}}"),
                ("POST", "/api/auth/logout") => (HttpStatusCode.NoContent, string.Empty),
                ("GET", "/api/controls/working-day") => (HttpStatusCode.OK, "{\"date\":\"" + Day + "\",\"isClosed\":false,\"canBackDate\":true}"),
                ("POST", "/api/invoicing/bookings/import") => Import(body.GetProperty("dryRun").GetBoolean(), body.GetProperty("rows")[0]),
                ("POST", "/api/invoicing/bookings/pay") => Pay(body),
                ("POST", "/api/invoicing/bookings/cancel") => Cancel(body),
                _ => (HttpStatusCode.NotFound, string.Empty),
            };
            return new HttpResponseMessage(answer.Status) { Content = new StringContent(answer.Text, Encoding.UTF8, "application/json") };
        }

        public IEnumerable<string> Calls => Posts.Select(p => p.Path switch
        {
            "/api/invoicing/bookings/import" => p.Body.GetProperty("dryRun").GetBoolean() ? "dry" : "import",
            "/api/invoicing/bookings/pay" => "pay",
            _ => "cancel",
        });
    }

    private static string ImportAnswer(bool dryRun, string action, object? errors = null, string? code = "INV-2026-00012", bool? saved = null)
        => JsonSerializer.Serialize(new
        {
            dryRun,
            saved = saved ?? (!dryRun && action == "add"),
            rows = new[] { new { rowNumber = 1, action, id = dryRun || action != "add" ? (int?)null : 55, code = dryRun && action == "add" ? null : code, errors } },
        });

    /* ---- script 133's booking procedures, in memory, with the same rules ------------------------------------- */

    private sealed class FakeRepo : IBookingSisRepository
    {
        public BookingSisRow Row { get; set; } = null!;
        public List<BookingSisPaymentRow> Payments { get; } = [];
        public Dictionary<string, WhishNumberOwner> Numbers { get; } = new(StringComparer.OrdinalIgnoreCase);
        public List<string> NotAvailableMarks { get; } = [];
        public List<(string Outcome, int? Retry)> ImportFinishes { get; } = [];
        public DateTime Now { get; set; } = DateTime.UtcNow;
        public int Syncs { get; private set; }
        /// <summary>Runs inside the import claim, before the payment that goes with the invoice is chosen (a payment
        /// recorded while the worker signed in).</summary>
        public Action? OnImportClaim { get; set; }

        private static T Clone<T>(T value) => JsonSerializer.Deserialize<T>(JsonSerializer.Serialize(value))!;
        private bool Included => Row.BookingsOn && Row.BookingsFromDate is { } f && BookingSisRules.BeirutDay(Row.CreatedUtc) >= DateOnly.FromDateTime(f);
        private bool Due(DateTime? retry) => retry is null || retry <= Now;

        public Task SyncAsync()
        {
            Syncs++;
            if (!Row.BookingsOn || !Included) return Task.CompletedTask;
            if (!Row.HasRow && BookingSisRules.IsSendable(Row))
            {
                (Row.HasRow, Row.State, Row.ConfirmedUtc) = (true, "Waiting", Row.CreatedUtc);
            }
            if (Row.HasRow && Row.BookingStatus == "Cancelled" && Row.State is "Waiting" or "Refused" or "NotAvailable" && !Row.MaybeInSis)
                (Row.State, Row.LastMessage) = ("Skipped", BookingSisRules.CancelledBeforeMessage);
            if (Row.HasRow)
                foreach (var p in Payments.Where(p => !p.IsRefund && p.SisState is null))
                    p.SisState = Row.State == "Skipped" ? "Skipped" : "Waiting";
            if (Row.HasRow && Row.BookingStatus == "Cancelled" && Row.State == "Posted" && Row.CancelState is null)
                Row.CancelState = "Waiting";
            return Task.CompletedTask;
        }

        public Task<IReadOnlyList<int>> GetDueAsync(int take)
        {
            var due = Row.HasRow && Included
                      && ((Row.State is "Waiting" or "NotAvailable" && Due(Row.RetryAfterUtc))
                          || (Row.State == "Posted" && Payments.Any(p => p.PaymentId != Row.ImportPaymentId && p.SisState == "Waiting"))
                          || (Row.CancelState == "Waiting" && Due(Row.CancelRetryAfterUtc)));
            return Task.FromResult<IReadOnlyList<int>>(due ? [Row.BookingId] : []);
        }

        public Task<BookingSisStore> GetAsync(int bookingId)
            => Task.FromResult(bookingId == Row.BookingId ? new BookingSisStore(Clone(Row), Payments.Select(Clone).ToList()) : new BookingSisStore(null, []));

        public Task<(bool Claimed, int? ImportPaymentId)> ClaimAsync(int bookingId, string part, int? paymentId = null)
        {
            switch (part)
            {
                case "import" when Row.State is "Waiting" or "NotAvailable" && Due(Row.RetryAfterUtc):
                    OnImportClaim?.Invoke();
                    OnImportClaim = null;
                    if (!Row.ImportFrozen)
                        Row.ImportPaymentId = Payments.Where(p => p.SisState == "Waiting" && p.Amount > 0).Select(p => (int?)p.PaymentId).Min();
                    (Row.ImportFrozen, Row.State, Row.ClaimedUtc) = (true, "Sending", Now);
                    return Task.FromResult((true, Row.ImportPaymentId));
                case "pay" when Row.State == "Posted" && paymentId != Row.ImportPaymentId && Payments.Single(p => p.PaymentId == paymentId).SisState == "Waiting":
                    Payments.Single(p => p.PaymentId == paymentId).SisState = "Sending";
                    return Task.FromResult((true, (int?)null));
                case "cancel" when Row.State == "Posted" && Row.CancelState == "Waiting" && Due(Row.CancelRetryAfterUtc)
                                   && !Payments.Any(p => p.PaymentId != Row.ImportPaymentId && p.SisState is "Waiting" or "Sending"):
                    Row.CancelState = "Sending";
                    return Task.FromResult((true, (int?)null));
                default:
                    return Task.FromResult((false, (int?)null));
            }
        }

        public Task FinishImportAsync(int bookingId, string outcome, string? message, int? sisInvoiceId, string? sisInvoiceNumber, int? sendId,
            int? retryAfterSeconds, bool realSent, string? importPaymentState = null, string? importPaymentMessage = null)
        {
            if (Row.State != "Sending") return Task.CompletedTask;
            ImportFinishes.Add((outcome, retryAfterSeconds));
            Row.State = outcome switch { "Posted" => "Posted", "Refused" => "Refused", "NotAvailable" => "NotAvailable", "Skipped" => "Skipped", _ => "Waiting" };
            Row.HeldReason = outcome == "Held" ? message : null;
            if (outcome != "Held") Row.LastMessage = message;
            if (outcome == "Posted") (Row.MaybeInSis, Row.SisInvoiceId, Row.SisInvoiceNumber) = (false, sisInvoiceId, sisInvoiceNumber);
            if (outcome == "Lost") Row.MaybeInSis = true;
            Row.RetryAfterUtc = outcome is "Lost" or "NotAvailable" or "Retry" && retryAfterSeconds > 0 ? Now.AddSeconds(retryAfterSeconds.Value) : null;
            if (realSent) Row.Attempts++;
            if (outcome == "Posted" && Row.ImportPaymentId is { } id)
            {
                if (importPaymentState is null)
                    Row.ImportPaymentId = null;        // not in the row: it goes through /pay
                else
                {
                    var p = Payments.Single(x => x.PaymentId == id);
                    (p.SisState, p.SisMessage) = (importPaymentState, importPaymentMessage);
                }
            }
            if (outcome == "Skipped")
                foreach (var p in Payments.Where(p => p.SisState == "Waiting")) (p.SisState, p.SisMessage) = ("Skipped", message);
            if (Row.State != "Posted" && !Row.MaybeInSis) (Row.ImportFrozen, Row.ImportPaymentId) = (false, null);
            return Task.CompletedTask;
        }

        public Task FinishPaymentAsync(int paymentId, string outcome, string? message, string? sisPaymentNumber, int? sendId, bool realSent)
        {
            var p = Payments.Single(x => x.PaymentId == paymentId);
            if (p.SisState != "Sending") return Task.CompletedTask;
            p.SisState = outcome == "Held" ? "Waiting" : outcome;
            p.SisMessage = message;
            if (outcome == "Posted") p.SisPaymentNumber = sisPaymentNumber;
            return Task.CompletedTask;
        }

        public Task FinishCancelAsync(int bookingId, string outcome, string? message, int? sendId, int? retryAfterSeconds)
        {
            if (Row.CancelState != "Sending") return Task.CompletedTask;
            Row.CancelState = outcome switch { "Done" => "Done", "Refused" => "Refused", _ => "Waiting" };
            Row.CancelMessage = message;
            Row.CancelRetryAfterUtc = outcome == "Lost" && retryAfterSeconds > 0 ? Now.AddSeconds(retryAfterSeconds.Value) : null;
            return Task.CompletedTask;
        }

        public Task SendAgainAsync(int bookingId, bool checkedInSis)
        {
            if (Row.State is "Refused" or "NotAvailable") (Row.State, Row.RetryAfterUtc, Row.HeldReason) = ("Waiting", null, null);
            if (Row.State == "Waiting") Row.HeldReason = null;
            foreach (var p in Payments.Where(p => p.SisState == "Refused" || (p.SisState == "Lost" && checkedInSis))) p.SisState = "Waiting";
            if (Row.State == "Posted" && Payments.Any(p => p.PaymentId == Row.ImportPaymentId && p.SisState == "Waiting")) Row.ImportPaymentId = null;
            if (Row.CancelState == "Refused") (Row.CancelState, Row.CancelRetryAfterUtc) = ("Waiting", null);
            return Task.CompletedTask;
        }

        public Task MarkNotAvailableAsync(string message, int retryAfterSeconds)
        {
            NotAvailableMarks.Add(message);
            return Task.CompletedTask;
        }

        public Task<BookingSisSettingsStore> GetSettingsAsync() => throw new NotSupportedException();
        public Task SaveSettingsAsync(bool on, int? branchId, string roomsJson, string methodsJson, int? userId) => throw new NotSupportedException();

        public Task<WhishNumberOwner?> FindWhishNumberAsync(string transactionNo, bool isRefund)
            => Task.FromResult(Numbers.TryGetValue($"{(isRefund ? "R" : "P")}:{transactionNo}", out var owner) ? owner : null);
    }

    /// <summary>The send log in memory, and the branch map the link reader reads (script 133).</summary>
    private sealed class FakeSends : ISisSendsRepository
    {
        public List<SisSendLogRow> Rows { get; } = [];
        public SisBranchMatchStore Map { get; set; } = new(
        [
            new SisBranchMatchRow { BranchId = 1, BranchName = "Hamra", BranchIsActive = true, SisBranchId = 4, SisBranchCode = "HAMRA", SisBranchName = "Hamra" },
            new SisBranchMatchRow { BranchId = 2, BranchName = "Verdun", BranchIsActive = true },
        ], new SisNoBranchRow());

        public Task<int> StartSendAsync(string kind, bool dryRun, string? host, string? path, string? requestJson, int? runId, int? postingId, int? bookingId, int? paymentId, int? userId)
        {
            Rows.Add(new SisSendLogRow { SendId = Rows.Count + 1, Kind = kind, DryRun = dryRun, Host = host, Path = path, RequestJson = requestJson, BookingId = bookingId, PaymentId = paymentId, UserId = userId, StartedUtc = DateTime.UtcNow });
            return Task.FromResult(Rows.Count);
        }

        public Task FinishSendAsync(int sendId, string outcome, int? httpStatus, bool? saved, string? responseJson, string? message)
        {
            var row = Rows[sendId - 1];
            (row.Outcome, row.HttpStatus, row.Saved, row.ResponseJson, row.Message, row.FinishedUtc) = (outcome, httpStatus, saved, responseJson, message, DateTime.UtcNow);
            return Task.CompletedTask;
        }

        public Task ErrorSendAsync(string kind, string message, int? runId, int? bookingId, int? paymentId, int? userId)
        {
            Rows.Add(new SisSendLogRow { SendId = Rows.Count + 1, Kind = kind, Outcome = "Error", Message = message, BookingId = bookingId });
            return Task.CompletedTask;
        }

        public Task<IReadOnlyList<SisSendLogRow>> GetRecentSendsAsync(int take, int? runId, int? bookingId)
            => Task.FromResult<IReadOnlyList<SisSendLogRow>>(Rows.Where(r => bookingId is null || r.BookingId == bookingId).OrderByDescending(r => r.SendId).Take(take).ToList());
        public Task<SisSendLogRow?> GetSendAsync(int sendId) => Task.FromResult(Rows.FirstOrDefault(r => r.SendId == sendId));
        public Task<SisBranchMatchStore> GetBranchMapAsync() => Task.FromResult(Map);
        public Task SaveBranchMapAsync(string mapJson, bool setNoBranch, SisBranchMatchItem? noBranch, int? userId) => Task.CompletedTask;
        public Task<IReadOnlyList<string>> GetNoBranchNamesAsync(int payrollRunId) => Task.FromResult<IReadOnlyList<string>>([]);
        public Task SetRowResultsAsync(int sisPostingId, string resultsJson) => Task.CompletedTask;
        public Task<IReadOnlyList<SisPostingRowResult>> GetRowResultsAsync(int payrollRunId) => Task.FromResult<IReadOnlyList<SisPostingRowResult>>([]);
        public Task<IReadOnlyList<SisSweepDue>> GetSweepDueAsync(int take) => Task.FromResult<IReadOnlyList<SisSweepDue>>([]);
        public Task<SisSummaryStore> GetSummaryAsync(int take) => Task.FromResult(new SisSummaryStore(new SisSummaryCounts(), [], []));
    }

    private sealed class Factory(FakeSisV33 http) : ISisClientFactory
    {
        public ISisClient Create(string baseUrl, string? databaseKey = null, ISisSendLog? sendLog = null)
            => new SisClient(new HttpClient(http), baseUrl, databaseKey, sameServer: false, sendLog);
    }

    private sealed class World
    {
        public FakeSisV33 Sis { get; } = new();
        public FakeSends Sends { get; } = new();
        public FakeRepo Repo { get; } = new();
        public Mock<ISisLinkRepository> Link { get; } = new();
        public SisLinkRow LinkRow { get; } = new()
        {
            Enabled = true, BaseUrl = Base, CompanyRef = "1",
            CredentialsCipher = SisCredentials.Protect(Protector, "hrms-link@example.com", Password),
        };

        public World(bool withPayment = true)
        {
            Link.Setup(r => r.GetLinkAsync()).ReturnsAsync(() => new SisLinkStore(LinkRow, []));
            Repo.Row = new BookingSisRow
            {
                BookingId = 7, BookingRef = "MC-1A2B3C4D", BookingStatus = "Confirmed", Source = "Website", RoomId = 1, RoomCode = "r1", RoomName = "Mokha",
                BookDate = new DateTime(2026, 12, 5), StartMin = 18 * 60, EndMin = 21 * 60, Persons = 6, GuestName = "Sample Guest", GuestPhone = "+961 70 000 000",
                TotalAmount = 120m, CurrencyCode = "USD", CreatedUtc = new DateTime(2026, 12, 1, 9, 0, 0, DateTimeKind.Utc),
                PaidConfirmedUtc = new DateTime(2026, 12, 1, 9, 5, 0, DateTimeKind.Utc), RoomBranchId = 1, RoomBranchName = "Hamra",
                BookingsOn = true, BookingsFromDate = From,
            };
            if (withPayment)
                Repo.Payments.Add(new BookingSisPaymentRow
                {
                    PaymentId = 31, Amount = 30m, PaymentMethodId = 3, MethodName = "Whish", PaidUtc = new DateTime(2026, 12, 1, 9, 5, 0, DateTimeKind.Utc),
                    CurrencyCode = "USD", GatewayOrderId = "MC-1A2B3C4D-A1", WhishTransactionNo = "MC-1A2B3C4D-A1",
                });
        }

        public void LaterCashPayment(int id = 32, decimal amount = 50m)
            => Repo.Payments.Add(new BookingSisPaymentRow
            {
                PaymentId = id, Amount = amount, PaymentMethodId = 1, MethodName = "Cash", Reference = "desk", PaidUtc = new DateTime(2026, 12, 2, 10, 0, 0, DateTimeKind.Utc),
            });

        public BookingSisService Service() => new(Repo, new SisLinkReader(Link.Object, Protector, new SisServerFacts(false), null, Sends),
            new Factory(Sis), NullLogger<BookingSisService>.Instance, new SisSendLog(Sends), Sends);

        /// <summary>What the worker does in a minute.</summary>
        public Task<int> MinuteAsync() => Service().ProcessDueAsync(CancellationToken.None);
    }

    private static JsonElement Row(JsonElement importBody) => importBody.GetProperty("rows")[0];

    /* ---- the invoice, with the first payment ------------------------------------------------------------------ */

    [Fact]
    public async Task The_invoice_goes_with_the_first_payment_and_its_Whish_number_dry_run_first()
    {
        var world = new World();

        await world.MinuteAsync();

        Assert.Equal(["dry", "import"], world.Sis.Calls);
        var row = Row(world.Sis.Posts[1].Body);
        Assert.Equal("MC-1A2B3C4D", row.GetProperty("bookingId").GetString());
        Assert.Equal("2026-12-01", row.GetProperty("date").GetString());               // the day it was confirmed (Beirut)
        Assert.Equal("HAMRA", row.GetProperty("branch").GetString());                  // the room's branch, matched: SIS's code
        Assert.Equal(("Sample Guest", "+961 70 000 000"), (row.GetProperty("customerName").GetString(), row.GetProperty("customerPhone").GetString()));
        Assert.Equal("Room hire: Mokha, Sat 5 Dec 2026 18:00-21:00, 6 guests", row.GetProperty("description").GetString());
        Assert.Equal(("120.00", "USD"), (row.GetProperty("amount").GetString(), row.GetProperty("currency").GetString()));
        Assert.Equal(("Whish", "30.00", "MC-1A2B3C4D-A1"), (row.GetProperty("payment").GetString(), row.GetProperty("paidAmount").GetString(),
            row.GetProperty("paymentReference").GetString()));

        Assert.Equal(("Posted", "INV-2026-00012", 55), (world.Repo.Row.State, world.Repo.Row.SisInvoiceNumber, world.Repo.Row.SisInvoiceId));
        Assert.Equal(("WithInvoice", "Sent with the invoice INV-2026-00012."), (world.Repo.Payments[0].SisState, world.Repo.Payments[0].SisMessage));
        // the log: a dry run and the real import, both kind Booking, automatic (no user), never the token or the password
        Assert.Equal([("Booking", true, "NotSaved"), ("Booking", false, "Saved")], world.Sends.Rows.Select(r => (r.Kind, r.DryRun, r.Outcome)).ToList());
        Assert.All(world.Sends.Rows, r => Assert.Null(r.UserId));
        Assert.All(world.Sends.Rows, r => Assert.DoesNotContain(AccessToken, (r.RequestJson ?? "") + r.ResponseJson));
        Assert.All(world.Sends.Rows, r => Assert.DoesNotContain(Password, (r.RequestJson ?? "") + r.ResponseJson));

        var view = (await world.Service().GetAsync(7))!;
        Assert.Equal(("posted", "Posted in SIS: INV-2026-00012."), (view.State, view.Message));
        Assert.Equal(("withInvoice", "MC-1A2B3C4D-A1"), (view.Payments[0].State, view.Payments[0].WhishTransactionNo));
    }

    [Fact]
    public async Task Later_payments_go_through_pay_with_their_method_name_reference_and_day()
    {
        var world = new World();
        await world.MinuteAsync();
        world.LaterCashPayment();

        await world.MinuteAsync();

        Assert.Equal(["dry", "import", "pay"], world.Sis.Calls);
        var pay = world.Sis.Posts[2].Body;
        Assert.Equal(("MC-1A2B3C4D", "Cash", 50m, "desk", "2026-12-02"), (pay.GetProperty("bookingId").GetString(), pay.GetProperty("payment").GetString(),
            pay.GetProperty("paidAmount").GetDecimal(), pay.GetProperty("paymentReference").GetString(), pay.GetProperty("date").GetString()));
        Assert.Equal(("Posted", "RCT-2026-00031"), (world.Repo.Payments[1].SisState, world.Repo.Payments[1].SisPaymentNumber));
        Assert.Equal(("BookingPay", 32), (world.Sends.Rows[^1].Kind, world.Sends.Rows[^1].PaymentId));

        await world.MinuteAsync();
        Assert.Equal(3, world.Sis.Posts.Count);                    // each payment once
    }

    [Fact]
    public async Task A_cancel_after_posting_goes_to_SIS_with_the_reason_once()
    {
        var world = new World();
        await world.MinuteAsync();
        (world.Repo.Row.BookingStatus, world.Repo.Row.CancelReason) = ("Cancelled", "The guest rang.");

        await world.MinuteAsync();
        await world.MinuteAsync();

        Assert.Equal(["dry", "import", "cancel"], world.Sis.Calls);
        Assert.Equal(("MC-1A2B3C4D", "The guest rang."), (world.Sis.Posts[2].Body.GetProperty("bookingId").GetString(), world.Sis.Posts[2].Body.GetProperty("reason").GetString()));
        Assert.Equal(("Done", "Cancelled in SIS: INV-2026-00012."), (world.Repo.Row.CancelState, world.Repo.Row.CancelMessage));
        Assert.Equal("BookingCancel", world.Sends.Rows[^1].Kind);
    }

    [Fact]
    public async Task A_booking_cancelled_before_it_was_sent_is_never_sent()
    {
        var world = new World();
        world.Repo.Row.BookingStatus = "Cancelled";

        await world.MinuteAsync();
        var view = (await world.Service().GetAsync(7))!;

        Assert.Empty(world.Sis.Posts);
        Assert.Equal(("skipped", BookingSisRules.CancelledBeforeMessage), (view.State, view.Message));
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().SendAgainAsync(7, false, 5));
        Assert.Equal((409, "This booking was cancelled before it was sent to SIS: nothing is sent."), (refused.StatusCode, refused.Message));
    }

    /* ---- SIS without bookings, lost answers, skip, refusals ---------------------------------------------------- */

    [Fact]
    public async Task A_404_to_the_import_says_SIS_does_not_have_bookings_yet_sends_nothing_else_and_waits_an_hour()
    {
        var world = new World();
        world.Sis.Import = (_, _) => (HttpStatusCode.NotFound, string.Empty);

        await world.MinuteAsync();

        Assert.Equal(["dry"], world.Sis.Calls);                    // no real import, no pay, no cancel
        Assert.Equal(("NotAvailable", 3600), (world.Repo.Row.State, world.Repo.ImportFinishes.Single().Retry));
        Assert.Equal("Waiting: SIS does not have bookings yet (it answered \"not found\" to the bookings import). The HRMS tries again every hour.",
            world.Repo.Row.LastMessage);
        Assert.Single(world.Repo.NotAvailableMarks);               // every other waiting booking waits the hour too
        Assert.Equal("NotAvailable", world.Sends.Rows.Single().Outcome);

        await world.MinuteAsync();                                 // within the hour: nothing
        Assert.Single(world.Sis.Posts);
        world.Repo.Now = world.Repo.Now.AddMinutes(61);
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "add"));
        await world.MinuteAsync();                                 // an hour later: asked again, and SIS has bookings now
        Assert.Equal("Posted", world.Repo.Row.State);
    }

    [Fact]
    public async Task SIS_s_module_off_words_are_shown_as_they_are()
    {
        var world = new World();
        world.Sis.Import = (_, _) => (HttpStatusCode.NotFound, """{"title":"Not found","detail":"This feature is not switched on for your company."}""");

        await world.MinuteAsync();

        Assert.Equal("NotAvailable", world.Repo.Row.State);
        Assert.Contains("SIS says: \"This feature is not switched on for your company.\"", world.Repo.Row.LastMessage);
    }

    [Fact]
    public async Task A_lost_pay_answer_is_never_sent_again_by_itself_and_Send_again_asks_first()
    {
        var world = new World();
        await world.MinuteAsync();
        world.LaterCashPayment();
        world.Sis.Pay = _ => (HttpStatusCode.BadGateway, string.Empty);

        await world.MinuteAsync();
        Assert.Equal(("Lost", BookingSisRules.LostPaymentMessage), (world.Repo.Payments[1].SisState, world.Repo.Payments[1].SisMessage));

        world.Repo.Now = world.Repo.Now.AddHours(5);
        await world.MinuteAsync();
        await world.MinuteAsync();
        Assert.Single(world.Sis.Calls, c => c == "pay");           // never again by itself

        var view = (await world.Service().GetAsync(7))!;
        Assert.True(view.NeedsCheckedInSis);
        Assert.True(view.Attention);
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().SendAgainAsync(7, false, 5));
        Assert.Equal((409, "Answer lost: check the payment of 50.00 USD in SIS before sending it again."), (refused.StatusCode, refused.Message));

        world.Sis.Pay = _ => (HttpStatusCode.OK, """{"invoiceNumber":"INV-2026-00012","paymentNumber":"RCT-2026-00032","balanceDue":40}""");
        var sent = await world.Service().SendAgainAsync(7, true, 5);
        Assert.True(sent.Ok);
        Assert.Equal(2, world.Sis.Calls.Count(c => c == "pay"));
        Assert.Equal(("Posted", "RCT-2026-00032"), (world.Repo.Payments[1].SisState, world.Repo.Payments[1].SisPaymentNumber));
        Assert.Equal(5, world.Sends.Rows[^1].UserId);              // a person's send names them
    }

    [Fact]
    public async Task A_lost_import_is_sent_again_after_3_minutes_and_SIS_s_skip_then_posts_it_with_its_payment()
    {
        var world = new World();
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, dry ? ImportAnswer(true, "add") : """{"ok":true}""");   // a 200 without "saved": lost

        await world.MinuteAsync();
        Assert.Equal(("Waiting", true, 180), (world.Repo.Row.State, world.Repo.Row.MaybeInSis, world.Repo.ImportFinishes.Single().Retry));
        Assert.Equal("Lost", world.Sends.Rows[^1].Outcome);
        var lostView = (await world.Service().GetAsync(7))!;
        Assert.Equal("waiting", lostView.State);
        Assert.StartsWith("SIS's answer was lost.", lostView.Message);

        await world.MinuteAsync();                                 // within the 3 minutes: nothing
        Assert.Equal(2, world.Sis.Posts.Count);
        var early = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().SendAgainAsync(7, false, 5));
        Assert.StartsWith("SIS may still be saving the last attempt.", early.Message);

        world.Repo.Now = world.Repo.Now.AddMinutes(4);
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "skip"));   // it had saved it
        await world.MinuteAsync();

        Assert.Equal(["dry", "import", "dry"], world.Sis.Calls);
        Assert.Equal(("Posted", "Already in SIS: INV-2026-00012."), (world.Repo.Row.State, world.Repo.Row.LastMessage));
        Assert.Equal("WithInvoice", world.Repo.Payments[0].SisState);          // the same payment went with that earlier send
        Assert.Equal(Row(world.Sis.Posts[1].Body).GetProperty("paymentReference").GetString(), Row(world.Sis.Posts[2].Body).GetProperty("paymentReference").GetString());
    }

    [Fact]
    public async Task Skip_on_a_first_send_means_already_there_posted_and_its_payment_is_a_person_s_to_check()
    {
        var world = new World();
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "skip", code: "INV-2026-00007"));

        await world.MinuteAsync();

        Assert.Equal(["dry"], world.Sis.Calls);
        Assert.Equal(("Posted", "INV-2026-00007"), (world.Repo.Row.State, world.Repo.Row.SisInvoiceNumber));
        Assert.Equal("Lost", world.Repo.Payments[0].SisState);
        Assert.Contains("SIS already had booking MC-1A2B3C4D before this send", world.Repo.Payments[0].SisMessage);
    }

    [Fact]
    public async Task After_I_looked_in_SIS_the_payment_meant_for_the_invoice_goes_through_pay_once()
    {
        // review E-2: SIS had the booking before the first send ("skip"), so the payment meant to go with the invoice is a
        // person's to check (Lost); the person looked, it is not in SIS: Send again sends it through /pay, once
        var world = new World();
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "skip", code: "INV-2026-00027"));
        await world.MinuteAsync();
        Assert.Equal(("Posted", "Lost"), (world.Repo.Row.State, world.Repo.Payments[0].SisState));

        var sent = await world.Service().SendAgainAsync(7, true, 5);

        Assert.True(sent.Ok);
        Assert.Equal(["dry", "pay"], world.Sis.Calls);
        var pay = world.Sis.Posts[1].Body;
        Assert.Equal(("MC-1A2B3C4D", 30m, "MC-1A2B3C4D-A1"), (pay.GetProperty("bookingId").GetString(), pay.GetProperty("paidAmount").GetDecimal(),
            pay.GetProperty("paymentReference").GetString()));
        Assert.Equal(("Posted", "RCT-2026-00031"), (world.Repo.Payments[0].SisState, world.Repo.Payments[0].SisPaymentNumber));
        await world.MinuteAsync();
        Assert.Single(world.Sis.Calls, c => c == "pay");
    }

    [Fact]
    public async Task A_payment_recorded_while_the_worker_signed_in_goes_with_the_invoice_it_is_marked_with()
    {
        // review E-3: the booking was read with no payment; a desk payment was recorded before the claim chose the payment
        // that goes with the invoice. The row is built after the claim, so the invoice carries it - never a payment marked
        // "Sent with the invoice" that the invoice went without
        var world = new World(withPayment: false);
        world.Repo.OnImportClaim = () => world.Repo.Payments.Add(new BookingSisPaymentRow
        {
            PaymentId = 44, Amount = 9m, PaymentMethodId = 1, MethodName = "Cash", Reference = "desk", SisState = "Waiting",
            PaidUtc = new DateTime(2026, 12, 2, 10, 0, 0, DateTimeKind.Utc),
        });

        await world.MinuteAsync();

        Assert.Equal(["dry", "import"], world.Sis.Calls);
        var row = Row(world.Sis.Posts[1].Body);
        Assert.Equal(("Cash", "9.00"), (row.GetProperty("payment").GetString(), row.GetProperty("paidAmount").GetString()));
        Assert.Equal(44, world.Sends.Rows[^1].PaymentId);
        Assert.Equal(("WithInvoice", "Sent with the invoice INV-2026-00012."), (world.Repo.Payments[0].SisState, world.Repo.Payments[0].SisMessage));
    }

    [Fact]
    public async Task An_invoice_posted_without_its_chosen_payment_leaves_that_payment_to_pay()
    {
        // the store's side of review E-3: "Posted" with no payment state never marks the chosen payment as sent with the
        // invoice; it is no longer the invoice's and goes through /pay
        var world = new World();
        (world.Repo.Row.HasRow, world.Repo.Row.State, world.Repo.Row.ImportFrozen, world.Repo.Row.ImportPaymentId) = (true, "Sending", true, 31);
        world.Repo.Payments[0].SisState = "Waiting";
        await world.Repo.FinishImportAsync(7, "Posted", "Posted in SIS: INV-2026-00019.", 19, "INV-2026-00019", null, null, true);
        Assert.Equal(("Posted", (int?)null, "Waiting"), (world.Repo.Row.State, world.Repo.Row.ImportPaymentId, world.Repo.Payments[0].SisState));

        await world.MinuteAsync();
        Assert.Equal(["pay"], world.Sis.Calls);
        Assert.Equal("Posted", world.Repo.Payments[0].SisState);
    }

    [Fact]
    public async Task A_booking_cancelled_while_it_waited_after_a_lost_import_is_not_invoiced_when_SIS_does_not_have_it()
    {
        // review E-4: the real import's answer was lost and SIS had NOT saved it; the guest cancelled meanwhile. SIS's check
        // answers "add" (it does not have it): nothing is invoiced, nothing is cancelled, the booking is Skipped
        var world = new World();
        world.Sis.Import = (dry, _) => dry ? (HttpStatusCode.OK, ImportAnswer(true, "add")) : (HttpStatusCode.BadGateway, string.Empty);
        await world.MinuteAsync();
        Assert.Equal(("Waiting", true), (world.Repo.Row.State, world.Repo.Row.MaybeInSis));

        (world.Repo.Row.BookingStatus, world.Repo.Row.CancelReason) = ("Cancelled", "The guest rang.");
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "add"));
        world.Repo.Now = world.Repo.Now.AddMinutes(4);
        await world.MinuteAsync();
        await world.MinuteAsync();

        Assert.Equal(["dry", "import", "dry"], world.Sis.Calls);
        Assert.Equal(("Skipped", BookingSisRules.CancelledBeforeSisMessage, (string?)null), (world.Repo.Row.State, world.Repo.Row.LastMessage, world.Repo.Row.CancelState));
        Assert.Equal("Skipped", world.Repo.Payments[0].SisState);
        var view = (await world.Service().GetAsync(7))!;
        Assert.Equal(("skipped", false), (view.State, view.CanSend));
    }

    [Fact]
    public async Task A_booking_cancelled_while_it_waited_after_a_lost_import_that_SIS_has_is_posted_then_cancelled()
    {
        var world = new World();
        world.Sis.Import = (dry, _) => dry ? (HttpStatusCode.OK, ImportAnswer(true, "add")) : (HttpStatusCode.BadGateway, string.Empty);
        await world.MinuteAsync();
        (world.Repo.Row.BookingStatus, world.Repo.Row.CancelReason) = ("Cancelled", "The guest rang.");
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "skip"));
        world.Repo.Now = world.Repo.Now.AddMinutes(4);

        await world.MinuteAsync();
        await world.MinuteAsync();

        Assert.Equal(["dry", "import", "dry", "cancel"], world.Sis.Calls);
        Assert.Equal(("Posted", "Done"), (world.Repo.Row.State, world.Repo.Row.CancelState));
    }

    [Fact]
    public async Task A_no_show_that_was_never_confirmed_is_never_sent_one_that_was_is()
    {
        // review E-1: a website booking still Pending, then marked no-show: never confirmed, nothing to invoice
        var world = new World(withPayment: false);
        (world.Repo.Row.BookingStatus, world.Repo.Row.PaidConfirmedUtc) = ("NoShow", null);

        await world.MinuteAsync();
        var view = (await world.Service().GetAsync(7))!;

        Assert.Empty(world.Sis.Posts);
        Assert.False(world.Repo.Row.HasRow);
        Assert.Equal(("notSent", BookingSisRules.NoShowNotConfirmedMessage, false, false), (view.State, view.Message, view.CanSend, view.CanCheck));
        Assert.DoesNotContain(BookingSisRules.NoShowNote, view.Notes);
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().SendAgainAsync(7, false, 5));
        Assert.Equal((409, BookingSisRules.NoShowNotConfirmedRefusal), (refused.StatusCode, refused.Message));
        var check = await Assert.ThrowsAsync<WorkflowException>(() => world.Service().CheckAsync(7, 5));
        Assert.Equal(409, check.StatusCode);

        // a staff booking opens Confirmed: marked no-show before the worker saw it, it is still invoiced (it keeps its invoice)
        var staff = new World(withPayment: false);
        (staff.Repo.Row.BookingStatus, staff.Repo.Row.Source, staff.Repo.Row.PaidConfirmedUtc) = ("NoShow", "Manual", null);
        await staff.MinuteAsync();
        Assert.Equal(["dry", "import"], staff.Sis.Calls);
        Assert.Contains(BookingSisRules.NoShowNote, (await staff.Service().GetAsync(7))!.Notes);

        // one confirmed by its online payment too
        var paid = new World();
        paid.Repo.Row.BookingStatus = "NoShow";
        await paid.MinuteAsync();
        Assert.Equal("Posted", paid.Repo.Row.State);
    }

    [Fact]
    public async Task A_refusal_keeps_SIS_s_words_and_waits_for_a_person()
    {
        var world = new World();
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "error", new[] { new { field = "date", message = "You can only enter transactions for today (Wed 2 Dec 2026)." } }));

        await world.MinuteAsync();
        await world.MinuteAsync();

        Assert.Equal(["dry"], world.Sis.Calls);                    // no real import, and not again by itself
        Assert.Equal(("Refused", "SIS refused: date: You can only enter transactions for today (Wed 2 Dec 2026)."), (world.Repo.Row.State, world.Repo.Row.LastMessage));
        var view = (await world.Service().GetAsync(7))!;
        Assert.Equal(("refused", true, true), (view.State, view.Attention, view.CanSend));

        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "add"));
        var sent = await world.Service().SendAgainAsync(7, false, 5);
        Assert.True(sent.Ok);
        Assert.Equal("Posted", world.Repo.Row.State);
    }

    [Fact]
    public async Task A_dry_run_that_does_not_read_as_one_stops_the_real_import()
    {
        var world = new World();
        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, """{"saved":false,"rows":[{"rowNumber":1,"action":"add"}]}""");   // no "dryRun": true

        await world.MinuteAsync();

        Assert.Equal(["dry"], world.Sis.Calls);
        Assert.Equal("Refused", world.Repo.Row.State);
        Assert.Contains("does not say it was a check", world.Repo.Row.LastMessage);
    }

    /* ---- refused before anything is sent ----------------------------------------------------------------------- */

    [Fact]
    public async Task An_unmatched_branch_is_refused_before_anything_is_sent()
    {
        var world = new World();
        (world.Repo.Row.RoomBranchId, world.Repo.Row.RoomBranchName) = (2, "Verdun");     // Verdun has no SIS branch

        await world.MinuteAsync();

        Assert.Empty(world.Sis.Posts);
        Assert.Empty(world.Sends.Rows);
        Assert.Equal(("Waiting", "Match the branch Verdun with SIS first."), (world.Repo.Row.State, world.Repo.Row.HeldReason));
        var view = (await world.Service().GetAsync(7))!;
        Assert.Equal(("notReady", "Match the branch Verdun with SIS first."), (view.State, view.Message));

        (world.Repo.Row.RoomBranchId, world.Repo.Row.BookingsBranchId) = (null, null);
        world.Repo.Row.HeldReason = null;
        await world.MinuteAsync();
        Assert.Equal(BookingSisRules.NoBranchProblem, world.Repo.Row.HeldReason);
        Assert.Empty(world.Sis.Posts);

        world.Repo.Row.BookingsBranchId = 1;                       // "Bookings belong to": Hamra
        await world.MinuteAsync();
        Assert.Equal(("Posted", "HAMRA"), (world.Repo.Row.State, Row(world.Sis.Posts[1].Body).GetProperty("branch").GetString()));
    }

    [Fact]
    public async Task Nothing_is_sent_while_the_feature_is_off_or_for_bookings_made_before_the_switch_on_day()
    {
        var off = new World();
        off.Repo.Row.BookingsOn = false;
        await off.MinuteAsync();
        Assert.Empty(off.Sis.Posts);
        Assert.Equal(("off", BookingSisRules.OffMessage), ((await off.Service().GetAsync(7))!.State, (await off.Service().GetAsync(7))!.Message));
        var refused = await Assert.ThrowsAsync<WorkflowException>(() => off.Service().SendAgainAsync(7, false, 5));
        Assert.Equal("\"Send bookings to SIS\" is off. Turn it on in Settings > SIS link first.", refused.Message);

        var before = new World();
        before.Repo.Row.CreatedUtc = new DateTime(2026, 11, 30, 21, 0, 0, DateTimeKind.Utc);   // 30 Nov 23:00 in Beirut: before 1 Dec
        await before.MinuteAsync();
        Assert.Empty(before.Sis.Posts);
        var view = (await before.Service().GetAsync(7))!;
        Assert.Equal(("notIncluded", "Not sent: made before bookings were sent to SIS (from 1 Dec 2026)."), (view.State, view.Message));
        var no = await Assert.ThrowsAsync<WorkflowException>(() => before.Service().SendAgainAsync(7, false, 5));
        Assert.Equal("This booking was made before bookings were sent to SIS (from 1 Dec 2026): it is not sent.", no.Message);
    }

    [Fact]
    public async Task The_link_off_sends_nothing_and_says_so()
    {
        var world = new World();
        world.LinkRow.Enabled = false;
        await world.Repo.SyncAsync();

        await world.MinuteAsync();

        Assert.Empty(world.Sis.Posts);
        var view = (await world.Service().GetAsync(7))!;
        Assert.Equal(("waiting", BookingSisRules.LinkOffMessage, false), (view.State, view.Message, view.CanSend));
    }

    [Fact]
    public async Task Check_with_SIS_is_a_logged_dry_run_that_changes_nothing()
    {
        var world = new World();
        world.Repo.Row.BookingsOn = false;                          // a check works before switching on

        var check = (await world.Service().CheckAsync(7, 5))!;

        Assert.Equal("ok", check.Verdict);
        Assert.Equal(["dry"], world.Sis.Calls);
        Assert.Equal(("BookingCheck", true, 5), (world.Sends.Rows.Single().Kind, world.Sends.Rows.Single().DryRun, world.Sends.Rows.Single().UserId));
        Assert.False(world.Repo.Row.HasRow);
        Assert.Equal("MC-1A2B3C4D-A1", check.Row!.PaymentReference);

        world.Sis.Import = (dry, _) => (HttpStatusCode.OK, ImportAnswer(dry, "skip", code: "INV-2026-00007"));
        Assert.Equal("alreadyInSis", (await world.Service().CheckAsync(7, 5))!.Verdict);
        world.Sis.Import = (_, _) => (HttpStatusCode.NotFound, string.Empty);
        Assert.Equal("notAvailable", (await world.Service().CheckAsync(7, 5))!.Verdict);
    }

    /* ---- the answers read strictly ----------------------------------------------------------------------------- */

    [Fact]
    public void A_200_without_saved_is_a_lost_answer_never_a_success()
    {
        var a = BookingSisRules.ReadImport("h", false, "MC-1", """{"rows":[{"rowNumber":1,"action":"add","code":"INV-1"}]}""");
        Assert.Equal((SisSendOutcomes.Lost, "BadAnswer"), (a.Verdict.Outcome, a.Verdict.Failure?.Kind));
        Assert.Equal(SisSendOutcomes.Lost, BookingSisRules.ReadPay("h", "MC-1", """{"invoiceNumber":"INV-1"}""").Verdict.Outcome);
        Assert.Equal(SisSendOutcomes.Lost, BookingSisRules.ReadCancel("h", "MC-1", "<html></html>").Verdict.Outcome);
        Assert.True(BookingSisRules.ReadImport("h", true, "MC-1", ImportAnswer(true, "add")).Clean);
        Assert.False(BookingSisRules.ReadImport("h", true, "MC-1", ImportAnswer(true, "add", saved: true)).Clean);
    }

    [Theory]
    [InlineData("Card (MPGS)", "Card")]
    [InlineData("Cash", "Cash")]
    [InlineData(" Whish ", "Whish")]
    public void The_SIS_payment_method_is_by_default_the_same_name_and_the_online_card_is_Card(string hrms, string sis)
        => Assert.Equal(sis, BookingSisRules.DefaultSisPayment(hrms));

    [Fact]
    public void The_invoice_day_is_never_after_SIS_s_working_day_and_past_midnight_wraps()
    {
        var b = new BookingSisRow { BookingStatus = "Confirmed", CreatedUtc = new DateTime(2026, 12, 3, 8, 0, 0, DateTimeKind.Utc) };
        Assert.Equal(new DateOnly(2026, 12, 2), BookingSisRules.InvoiceDay(b, new DateOnly(2026, 12, 2)));
        Assert.Equal("01:00", BookingSisRules.Clock(1500));
        b.ConfirmedUtc = new DateTime(2026, 11, 30, 22, 30, 0, DateTimeKind.Utc);          // 1 Dec 00:30 in Beirut
        Assert.Equal(new DateOnly(2026, 12, 1), BookingSisRules.InvoiceDay(b, null));
    }

    [Theory]
    [InlineData(" 1234 5678 ", "12345678", null)]
    [InlineData("١٢٣٤٥", "12345", null)]
    [InlineData("MC-1A2B3C4D-A1", "MC-1A2B3C4D-A1", null)]
    [InlineData("12#4", null, "The Whish transaction number can hold only letters, digits and - _ / .")]
    [InlineData("   ", null, null)]
    public void The_Whish_number_is_tidied_and_checked(string value, string? number, string? problem)
        => Assert.Equal((number, problem), BookingSisRules.NormalizeWhishNumber(value));

    /* ---- the Whish number on a payment ------------------------------------------------------------------------- */

    private static (BookingService Service, Mock<IBookingRepository> Bookings, FakeRepo Sis) PaymentDesk()
    {
        var bookings = new Mock<IBookingRepository>();
        bookings.Setup(b => b.AddPaymentAsync(It.IsAny<int>(), It.IsAny<BookingPaymentRequest>(), It.IsAny<int>()))
            .ReturnsAsync(new PaymentAdded { PaymentId = 40, PaidTotal = 30m, BalanceDue = 90m });
        var rooms = new Mock<IRoomRepository>();
        rooms.Setup(r => r.GetPaymentMethodsAsync()).ReturnsAsync(
        [
            new PaymentMethod { PaymentMethodId = 1, Name = "Cash", IsActive = true },
            new PaymentMethod { PaymentMethodId = 3, Name = "Whish", IsActive = true },
        ]);
        var sis = new FakeRepo { Row = new BookingSisRow() };
        return (new BookingService(bookings.Object, rooms.Object, Mock.Of<ISettingRepository>(), sis), bookings, sis);
    }

    [Fact]
    public async Task A_Whish_payment_without_its_number_is_refused()
    {
        var (service, bookings, _) = PaymentDesk();

        var refused = await Assert.ThrowsAsync<WorkflowException>(() => service.AddPaymentAsync(7, new BookingPaymentRequest { PaymentMethodId = 3, Amount = 30m }, 5));

        Assert.Equal((400, "Enter the Whish transaction number."), (refused.StatusCode, refused.Message));
        bookings.Verify(b => b.AddPaymentAsync(It.IsAny<int>(), It.IsAny<BookingPaymentRequest>(), It.IsAny<int>()), Times.Never());
        var cash = await Assert.ThrowsAsync<WorkflowException>(() => service.AddPaymentAsync(7, new BookingPaymentRequest { PaymentMethodId = 1, Amount = 30m, WhishTransactionNo = "123" }, 5));
        Assert.Equal("A Whish transaction number goes only with a Whish payment.", cash.Message);
    }

    [Fact]
    public async Task A_Whish_number_already_recorded_is_refused_naming_the_booking_and_a_new_one_is_stored_with_the_payment()
    {
        var (service, bookings, sis) = PaymentDesk();
        sis.Numbers["P:998877"] = new WhishNumberOwner { PaymentId = 12, BookingId = 3, BookingRef = "MC-9Z9Z9Z9Z", Amount = 30m, PaidUtc = new DateTime(2026, 12, 2, 8, 0, 0, DateTimeKind.Utc), CurrencyCode = "USD" };

        var taken = await Assert.ThrowsAsync<WorkflowException>(() => service.AddPaymentAsync(7, new BookingPaymentRequest { PaymentMethodId = 3, Amount = 30m, WhishTransactionNo = "998877" }, 5));
        Assert.Equal((409, "This Whish transaction number is already recorded on booking MC-9Z9Z9Z9Z (payment of 30.00 USD on 2 Dec 2026)."), (taken.StatusCode, taken.Message));

        // a refund may carry the number of the payment it gives back: payments and refunds are counted apart
        await service.AddPaymentAsync(7, new BookingPaymentRequest { PaymentMethodId = 3, Amount = 30m, WhishTransactionNo = " 1122 33 " }, 5);
        bookings.Verify(b => b.AddPaymentAsync(7, It.Is<BookingPaymentRequest>(r => r.WhishTransactionNo == "112233"), 5), Times.Once());
    }

    [Fact]
    public async Task Before_script_133_a_Whish_payment_is_taken_as_before()
    {
        var bookings = new Mock<IBookingRepository>();
        var rooms = new Mock<IRoomRepository>();
        rooms.Setup(r => r.GetPaymentMethodsAsync()).ReturnsAsync([new PaymentMethod { PaymentMethodId = 3, Name = "Whish", IsActive = true }]);
        var sis = new Mock<IBookingSisRepository>();
        sis.Setup(s => s.FindWhishNumberAsync(It.IsAny<string>(), It.IsAny<bool>()))
            .ThrowsAsync(new MokaCo.HRMS.Repository.Common.MissingScriptException("docs/133_sis_sends_branches_bookings.sql", "booking.usp_WhishNumber_Find", 2812));
        var service = new BookingService(bookings.Object, rooms.Object, Mock.Of<ISettingRepository>(), sis.Object);

        await service.AddPaymentAsync(7, new BookingPaymentRequest { PaymentMethodId = 3, Amount = 30m, WhishTransactionNo = "55" }, 5);

        bookings.Verify(b => b.AddPaymentAsync(7, It.Is<BookingPaymentRequest>(r => r.WhishTransactionNo == null), 5), Times.Once());
    }
}
