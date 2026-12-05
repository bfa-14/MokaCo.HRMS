using System.Globalization;
using System.Text.Json;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Logging;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Payroll;
using MokaCo.HRMS.Services.Payroll.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Booking.Sis;

/* ---- what the pages are answered with (HTTP_CONTRACT_BOOKINGS.md) ------------------------------------------------- */

public sealed record BookingSisPaymentView(int PaymentId, decimal Amount, bool IsRefund, string? CurrencyCode, string? Method, string? SisPayment,
    string? WhishTransactionNo, DateTime PaidUtc, string State, string? SisPaymentNumber, string? Message);

/// <param name="State">none | waiting | sending | done | refused</param>
public sealed record BookingSisCancelView(string State, string? Message, DateTime? DoneUtc);

/// <summary>GET /api/bookings/{id}/sis.</summary>
public sealed record BookingSisView(
    int BookingId, string? BookingRef, string BookingStatus, bool FeatureOn, bool LinkOn, string? FromDate,
    string State, string Message, bool Attention, string? InvoiceNumber, int? SisInvoiceId, DateTime? PostedUtc, DateTime? LastTriedUtc,
    int Attempts, DateTime? RetryAfterUtc, bool MaybeInSis, string? Date, BookingSisBranch? SisBranch, IReadOnlyList<string> Problems,
    BookingSisCancelView Cancel, IReadOnlyList<BookingSisPaymentView> Payments, IReadOnlyList<string> Notes,
    bool CanSend, bool CanCheck, bool NeedsCheckedInSis, IReadOnlyList<SisSendView> Sends);

/// <summary>POST /api/bookings/{id}/sis/send.</summary>
public sealed record BookingSisSendResult(bool Ok, string Message, BookingSisView? View);

/// <summary>POST /api/bookings/{id}/sis/check.</summary>
/// <param name="Verdict">ok | alreadyInSis | refused | notReady | notAvailable | lost | failed</param>
public sealed record BookingSisCheckResult(string Verdict, string Message, DateTime CheckedAtUtc, int? SendId, SisBookingImportRow? Row,
    string? SisAction, IReadOnlyList<SisImportError> SisErrors, string? SisMessage, IReadOnlyList<string> Problems);

public sealed record BookingSisMatchView(int SisBranchId, string? Code, string? Name, bool IsHeadOffice);
public sealed record BookingSisBranchOption(int BranchId, string Name, bool IsActive, BookingSisMatchView? SisMatch);
public sealed record BookingSisMethodView(int PaymentMethodId, string Name, bool IsOnline, bool IsActive, string SisName, bool IsDefault);
public sealed record BookingSisCountsView(int Posted, int Waiting, int NotReady, int Refused, int NotAvailable, int Attention);

/// <summary>GET /api/sis/bookings.</summary>
public sealed record BookingSisSettingsView(
    bool On, string? FromDate, DateTime? ChangedUtc, string? ChangedBy, bool LinkOn, int? DefaultBranchId, string? DefaultBranchName,
    IReadOnlyList<BookingSisRoomRow> Rooms, IReadOnlyList<BookingSisBranchOption> Branches, IReadOnlyList<BookingSisMethodView> PaymentMethods,
    BookingSisCountsView Counts, IReadOnlyList<string> Notes);

/// <summary>
/// The SIS state of a booking in words, from what is stored (and, when given, the link as it stands and the problems of
/// now). Pure, so the drawer, the staff detail and the tests read the same thing.
/// </summary>
public static class BookingSisViews
{
    /// <param name="linkOn">The SIS link is on; null = not read (the staff detail).</param>
    /// <param name="linkProblem">What stops every sign-in to SIS (null = none or not read).</param>
    public static (string State, string Message) Describe(BookingSisRow b, bool? linkOn, string? linkProblem, IReadOnlyList<string> problems, DateTime nowUtc)
    {
        var from = b.BookingsFromDate is { } f ? DateOnly.FromDateTime(f) : (DateOnly?)null;
        if (!b.HasRow)
        {
            if (!b.BookingsOn) return (BookingSisRules.States.Off, BookingSisRules.OffMessage);
            if (from is { } day && !BookingSisRules.IsIncluded(b)) return (BookingSisRules.States.NotIncluded, BookingSisRules.NotIncludedMessage(day));
            if (BookingSisRules.IsCancelled(b.BookingStatus)) return (BookingSisRules.States.Skipped, BookingSisRules.CancelledBeforeMessage);
            if (!BookingSisRules.IsSendable(b))
                return (BookingSisRules.States.NotSent,
                    BookingSisRules.IsNoShow(b.BookingStatus) ? BookingSisRules.NoShowNotConfirmedMessage : BookingSisRules.NotConfirmedMessage);
            if (problems.Count > 0) return (BookingSisRules.States.NotReady, problems[0]);
            return (BookingSisRules.States.NotSent, BookingSisRules.NotPickedUpMessage);
        }
        if (from is { } d2 && !BookingSisRules.IsIncluded(b)) return (BookingSisRules.States.NotIncluded, BookingSisRules.NotIncludedMessage(d2));

        switch (b.State)
        {
            case "Posted":
                return (BookingSisRules.States.Posted, b.LastMessage ?? BookingSisRules.PostedMessage(b.SisInvoiceNumber));
            case "Refused":
                return (BookingSisRules.States.Refused, b.LastMessage ?? "SIS refused it.");
            case "NotAvailable":
                return (BookingSisRules.States.NotAvailable, b.LastMessage ?? BookingSisRules.NotAvailableMessage(SisBookingRoutes.NotYet));
            case "Skipped":
                return (BookingSisRules.States.Skipped, b.LastMessage ?? BookingSisRules.CancelledBeforeMessage);
            case "Sending" when b.ClaimedUtc is { } claimed && nowUtc - Utc(claimed) < TimeSpan.FromMinutes(15):
                return (BookingSisRules.States.Sending, BookingSisRules.SendingMessage);
        }
        // Waiting (or a send that stopped half-way: it is taken again)
        if (!string.IsNullOrWhiteSpace(b.HeldReason)) return (BookingSisRules.States.NotReady, b.HeldReason);
        if (problems.Count > 0) return (BookingSisRules.States.NotReady, problems[0]);
        if (!b.BookingsOn) return (BookingSisRules.States.Off, BookingSisRules.OffMessage);
        if (linkOn == false) return (BookingSisRules.States.Waiting, BookingSisRules.LinkOffMessage);
        if (!string.IsNullOrWhiteSpace(linkProblem)) return (BookingSisRules.States.Waiting, $"Waiting: {linkProblem}");
        if (b.RetryAfterUtc is { } retry && Utc(retry) > nowUtc)
            return (BookingSisRules.States.Waiting, b.MaybeInSis ? BookingSisRules.LostImportMessage(Utc(retry)) : b.LastMessage ?? BookingSisRules.WaitingMessage);
        return (BookingSisRules.States.Waiting, BookingSisRules.WaitingMessage);
    }

    public static BookingSisPaymentView Payment(BookingSisRow b, BookingSisPaymentRow p, int? importCandidate)
    {
        var sisPayment = p.IsRefund ? null : BookingSisRules.SisPaymentOf(p);
        string state;
        string? message = p.SisMessage;
        if (p.IsRefund || p.SisState is null)
        {
            state = "notSent";
            message = p.IsRefund ? "Refunds are not sent to SIS." : null;
        }
        else
        {
            switch (p.SisState)
            {
                case "Waiting" when b.State == "Posted":
                    state = "waiting";
                    message ??= BookingSisRules.WaitingMessage;
                    break;
                case "Waiting":
                    state = "notSent";
                    message = p.PaymentId == importCandidate ? "Goes to SIS with the invoice." : "Sent to SIS once the invoice is there.";
                    break;
                case "Sending":
                    state = "sending";
                    message = BookingSisRules.SendingMessage;
                    break;
                case "WithInvoice":
                    state = "withInvoice";
                    message ??= BookingSisRules.WithInvoiceMessage(b.SisInvoiceNumber);
                    break;
                case "Posted":
                    state = "posted";
                    message ??= BookingSisRules.PaymentPostedMessage(p.SisPaymentNumber);
                    break;
                case "Refused":
                    state = "refused";
                    break;
                case "Lost":
                    state = "lost";
                    message ??= BookingSisRules.LostPaymentMessage;
                    break;
                default:
                    state = "skipped";
                    break;
            }
        }
        return new BookingSisPaymentView(p.PaymentId, p.Amount, p.IsRefund, p.CurrencyCode ?? b.CurrencyCode, p.MethodName, sisPayment,
            p.WhishTransactionNo, Utc(p.PaidUtc), state, p.SisPaymentNumber, message);
    }

    public static BookingSisCancelView Cancel(BookingSisRow b, DateTime nowUtc) => b.CancelState switch
    {
        "Waiting" => new BookingSisCancelView("waiting",
            b.CancelRetryAfterUtc is { } r && Utc(r) > nowUtc ? b.CancelMessage ?? BookingSisRules.LostCancelMessage(Utc(r)) : "Waiting to be cancelled in SIS.", null),
        "Sending" => new BookingSisCancelView("sending", "Being cancelled in SIS right now.", null),
        "Done" => new BookingSisCancelView("done", b.CancelMessage ?? BookingSisRules.CancelledInSisMessage(b.SisInvoiceNumber),
            b.CancelledInSisUtc is { } done ? Utc(done) : null),
        "Refused" => new BookingSisCancelView("refused", b.CancelMessage ?? "SIS refused the cancel.", null),
        _ => new BookingSisCancelView("none", null, null),
    };

    /// <summary>A person must act: a refused invoice, a refused or lost payment, a refused cancel.</summary>
    public static bool Attention(BookingSisRow b, IReadOnlyList<BookingSisPaymentRow> payments)
        => b.State == "Refused" || b.CancelState == "Refused" || payments.Any(p => p.SisState is "Refused" or "Lost");

    /// <summary>The staff detail's short SIS state: from what is stored only (the link is not read there).</summary>
    public static BookingSisSummary Brief(BookingSisRow b, IReadOnlyList<BookingSisPaymentRow> payments, DateTime nowUtc)
    {
        var (state, message) = Describe(b, null, null, [], nowUtc);
        return new BookingSisSummary(state, message, b.SisInvoiceNumber, Attention(b, payments));
    }

    public static DateTime Utc(DateTime value) => DateTime.SpecifyKind(value, DateTimeKind.Utc);
}

/// <summary>
/// BOOKINGS TO SIS (script 133), as income, behind "Send bookings to SIS" (off by default). Nothing is queued by a
/// trigger and no live booking table or procedure is changed: <see cref="ProcessDueAsync"/> (the worker, every minute)
/// derives what to send from the data (sis.usp_Bookings_Sync) and sends each booking's parts in order:
///
///   1. THE INVOICE (POST /api/invoicing/bookings/import, SIS v33): one booking per import, its MC- reference as SIS's key,
///      with the first payment not yet in SIS (chosen once). A dry run first; done only on "saved": true, or SIS's "skip"
///      (it has the booking already, so sending again is always safe). A lost answer: Waiting again after 3 minutes. A 404
///      ("SIS does not have bookings yet", or the module off): every waiting booking waits an hour (one send an hour at most).
///      A refusal keeps SIS's words and waits for a person (Send again). An HRMS problem (no branch, an unmatched branch)
///      sends nothing and is looked at again every minute.
///   2. THE LATER PAYMENTS (POST .../pay), each once. A LOST ANSWER IS NEVER SENT AGAIN BY ITSELF (the payment could be
///      recorded twice): "Answer lost: check the payment in SIS before sending it again", and Send again asks first.
///   3. THE CANCEL (POST .../cancel) of a posted booking cancelled since, after its payments. A lost answer: again after
///      3 minutes. A booking cancelled before it was ever sent is never sent. Refunds and no-shows send nothing more.
///
/// Every POST goes through the send log (sis.SEND_LOG, kinds Booking, BookingPay, BookingCancel, BookingCheck). Every piece
/// of work signs in to SIS once, lazily, and signs out at its end. Sends are never tied to a browser request
/// (CancellationToken.None): stopped half-way, SIS could save what the HRMS never hears about.
/// </summary>
public interface IBookingSisService
{
    Task<BookingSisView?> GetAsync(int bookingId);
    Task<BookingSisSendResult> SendAgainAsync(int bookingId, bool checkedInSis, int? userId);
    Task<BookingSisCheckResult?> CheckAsync(int bookingId, int? userId);
    /// <summary>The worker's minute: returns how many bookings it looked at.</summary>
    Task<int> ProcessDueAsync(CancellationToken stoppingToken);
    /// <summary>A failure of the worker itself (the sign-in, the database), as an Error row of the send log. Never throws.</summary>
    Task RecordWorkerErrorAsync(string message);
    Task<BookingSisSettingsView> GetSettingsAsync();
    Task<SisActionResult> SaveSettingsAsync(BookingSisSettingsRequest request, int userId);
}

public sealed class BookingSisService(
    IBookingSisRepository repo, SisLinkReader reader, ISisClientFactory clients, ILogger<BookingSisService> log,
    ISisSendLog? sendLog = null, ISisSendsRepository? sends = null)
    : IBookingSisService
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private static int Seconds(TimeSpan t) => (int)t.TotalSeconds;

    /* ---- reading ------------------------------------------------------------------------------------------------- */

    public async Task<BookingSisView?> GetAsync(int bookingId)
    {
        var store = await repo.GetAsync(bookingId);
        if (store.Booking is not { } b) return null;
        var state = await reader.ReadAsync();
        return await ViewAsync(store, state);
    }

    private async Task<BookingSisView> ViewAsync(BookingSisStore store, SisLinkState link)
    {
        var b = store.Booking!;
        var now = DateTime.UtcNow;
        var branch = BookingSisRules.Branch(b, link.Map);
        IReadOnlyList<string> problems = b.State is "Posted" or "Skipped" || (b.TotalAmount <= 0 && !b.HasRow)
            ? Array.Empty<string>() : BookingSisRules.Problems(b, branch);
        var (state, message) = BookingSisViews.Describe(b, link.Link.Enabled, link.Problem, problems, now);
        var candidate = b.State == "Posted" ? null : BookingSisRules.ImportPayment(b, store.Payments)?.PaymentId;
        var payments = store.Payments.Select(p => BookingSisViews.Payment(b, p, candidate)).ToList();

        var notes = new List<string>();
        if (store.Payments.Any(p => p.IsRefund)) notes.Add(BookingSisRules.RefundsNote);
        if (BookingSisRules.IsNoShow(b.BookingStatus) && (b.HasRow || BookingSisRules.IsSendable(b))) notes.Add(BookingSisRules.NoShowNote);

        var included = b.BookingsFromDate is not null && BookingSisRules.IsIncluded(b);
        var lostPayments = store.Payments.Any(p => p.SisState == "Lost");
        var pending = b.State is "Waiting" or "Refused" or "NotAvailable"
                      || store.Payments.Any(p => p.SisState is "Waiting" or "Refused" or "Lost")
                      || b.CancelState is "Waiting" or "Refused"
                      || (!b.HasRow && BookingSisRules.IsSendable(b));
        var lostWait = b.State == "Waiting" && b.MaybeInSis && b.RetryAfterUtc is { } r && BookingSisViews.Utc(r) > now;
        var busy = state == BookingSisRules.States.Sending;
        var canSend = b.BookingsOn && link.Link.Enabled && link.Problem is null && included && pending && !lostWait && !busy
                      && b.State != "Skipped" && problems.Count == 0;
        var canCheck = link.Problem is null && (BookingSisRules.IsSendable(b) || b.HasRow) && b.State != "Skipped";

        return new BookingSisView(b.BookingId, b.BookingRef, b.BookingStatus, b.BookingsOn, link.Link.Enabled,
            b.BookingsFromDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            state, message, BookingSisViews.Attention(b, store.Payments), b.SisInvoiceNumber, b.SisInvoiceId,
            b.PostedUtc is { } posted ? BookingSisViews.Utc(posted) : null, b.LastTriedUtc is { } tried ? BookingSisViews.Utc(tried) : null,
            b.Attempts, b.RetryAfterUtc is { } retry ? BookingSisViews.Utc(retry) : null, b.MaybeInSis,
            BookingSisRules.InvoiceDay(b, null).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), branch, problems,
            BookingSisViews.Cancel(b, now), payments, notes, canSend, canCheck, lostPayments, await SendsAsync(b.BookingId));
    }

    private async Task<IReadOnlyList<SisSendView>> SendsAsync(int bookingId)
    {
        if (sends is null) return [];
        try
        {
            var now = DateTime.UtcNow;
            return (await sends.GetRecentSendsAsync(10, null, bookingId)).Select(r => SisSendViews.From(r, now)).ToList();
        }
        catch (MissingScriptException)
        {
            return [];
        }
    }

    /* ---- Send again ---------------------------------------------------------------------------------------------- */

    public async Task<BookingSisSendResult> SendAgainAsync(int bookingId, bool checkedInSis, int? userId)
    {
        var store = await repo.GetAsync(bookingId);
        var b = store.Booking ?? throw new WorkflowException(404, "This booking does not exist.");
        if (!b.BookingsOn)
            throw new WorkflowException(409, "\"Send bookings to SIS\" is off. Turn it on in Settings > SIS link first.");
        var link = await reader.ReadAsync();
        if (!link.Link.Enabled)
            throw new WorkflowException(409, "The SIS link is off. Turn it on in Settings > SIS link first.");
        if (link.Problem is not null)
            throw new WorkflowException(409, link.Problem);
        if (b.BookingsFromDate is { } from && !BookingSisRules.IsIncluded(b))
            throw new WorkflowException(409, $"This booking was made before bookings were sent to SIS (from {BookingSisRules.Day(DateOnly.FromDateTime(from))}): it is not sent.");

        if (!b.HasRow)
        {
            if (BookingSisRules.IsCancelled(b.BookingStatus))
                throw new WorkflowException(409, "This booking was cancelled before it was sent to SIS: nothing is sent.");
            if (!BookingSisRules.IsSendable(b))
                throw new WorkflowException(409, NotSendableRefusal(b));
            await repo.SyncAsync();
            store = await repo.GetAsync(bookingId);
            b = store.Booking!;
            if (!b.HasRow)
                throw new WorkflowException(409, "This booking is not confirmed: a booking goes to SIS once it is confirmed.");
        }

        var now = DateTime.UtcNow;
        if (b.State == "Skipped")
            throw new WorkflowException(409, BookingSisRules.IsCancelled(b.BookingStatus)
                ? "This booking was cancelled before it was sent to SIS: nothing is sent."
                : b.LastMessage ?? BookingSisRules.ZeroTotalMessage);
        if (b.State == "Sending" && b.ClaimedUtc is { } claimed && now - BookingSisViews.Utc(claimed) < TimeSpan.FromMinutes(15))
            throw new WorkflowException(409, "This booking is being sent to SIS right now. Wait a moment and look again.");
        if (b.State == "Waiting" && b.MaybeInSis && b.RetryAfterUtc is { } retry && BookingSisViews.Utc(retry) > now)
            throw new WorkflowException(409,
                $"SIS may still be saving the last attempt. Send again after {BookingSisViews.Utc(retry).ToString("HH:mm", CultureInfo.InvariantCulture)} (UTC): SIS never takes a booking twice.");
        var lost = store.Payments.FirstOrDefault(p => p.SisState == "Lost");
        if (lost is not null && !checkedInSis)
            throw new WorkflowException(409, string.Create(CultureInfo.InvariantCulture,
                $"Answer lost: check the payment of {lost.Amount:0.00} {lost.CurrencyCode ?? b.CurrencyCode}{(lost.WhishTransactionNo is { } no ? $" (Whish · {no})" : string.Empty)} in SIS before sending it again."));
        var nothing = b.State == "Posted"
                      && !store.Payments.Any(p => p.SisState is "Waiting" or "Refused" || (p.SisState == "Lost" && checkedInSis))
                      && b.CancelState is not ("Waiting" or "Refused");
        if (nothing)
            throw new WorkflowException(409, $"Nothing to send: booking {b.BookingRef} is in SIS with every payment.");

        await repo.SendAgainAsync(bookingId, checkedInSis);

        string? failure = null;
        var work = new Work(clients.Create(link.EffectiveUrl, link.Link.DatabaseKey, sendLog), link, reader);
        try
        {
            await ProcessBookingAsync(work, bookingId, userId);
        }
        catch (SisException ex)
        {
            failure = ex.Message;      // the sign-in or SIS's lists: nothing was claimed (the claims come after the sign-in)
        }
        finally
        {
            await work.Client.SignOutAsync(CancellationToken.None);
        }

        var view = await GetAsync(bookingId);
        if (failure is not null) return new BookingSisSendResult(false, failure, view);
        var ok = view is not null && view.State == BookingSisRules.States.Posted
                 && view.Payments.All(p => p.State is not ("waiting" or "refused" or "lost" or "sending" or "notSent") || p.IsRefund)
                 && view.Cancel.State is "none" or "done";
        var message = view is null ? "This booking does not exist." : SummaryOf(view);
        return new BookingSisSendResult(ok, message, view);
    }

    /// <summary>Why a booking without a row is not sent: not confirmed (yet), or a no-show never confirmed.</summary>
    private static string NotSendableRefusal(BookingSisRow b) => BookingSisRules.IsNoShow(b.BookingStatus)
        ? BookingSisRules.NoShowNotConfirmedRefusal
        : "This booking is not confirmed: a booking goes to SIS once it is confirmed.";

    /// <summary>One sentence for Send again's answer: the invoice's, then the first payment or the cancel that is not done.</summary>
    private static string SummaryOf(BookingSisView view)
    {
        if (view.State != BookingSisRules.States.Posted) return view.Message;
        var payment = view.Payments.FirstOrDefault(p => !p.IsRefund && p.State is "refused" or "lost" or "waiting");
        if (payment is not null) return $"{view.Message} Payment of {payment.Amount.ToString("0.00", CultureInfo.InvariantCulture)}: {payment.Message}";
        if (view.Cancel.State is "refused" or "waiting") return $"{view.Message} {view.Cancel.Message}";
        if (view.Cancel.State == "done") return view.Cancel.Message ?? view.Message;
        return view.Message;
    }

    /* ---- Check with SIS ------------------------------------------------------------------------------------------ */

    public async Task<BookingSisCheckResult?> CheckAsync(int bookingId, int? userId)
    {
        var store = await repo.GetAsync(bookingId);
        if (store.Booking is not { } b) return null;
        var link = await reader.ReadAsync();
        if (link.Problem is not null)
            throw new WorkflowException(409, link.Problem);
        if (!BookingSisRules.IsSendable(b) && !b.HasRow)
            throw new WorkflowException(409, NotSendableRefusal(b));

        var now = DateTime.UtcNow;
        var branch = BookingSisRules.Branch(b, link.Map);
        var problems = BookingSisRules.Problems(b, branch);
        if (b.TotalAmount <= 0) problems = [.. problems, "The booking's total is 0: there is nothing to invoice."];
        if (problems.Count > 0)
            return new BookingSisCheckResult("notReady", problems[0], now, null, null, null, [], null, problems);

        var first = BookingSisRules.ImportPayment(b, store.Payments);
        var work = new Work(clients.Create(link.EffectiveUrl, link.Link.DatabaseKey, sendLog), link, reader);
        SisBookingImportRow? row = null;
        BookingImportAnswer? answer = null;
        try
        {
            await work.EnsureAsync();
            row = BookingSisRules.ImportRow(b, first, branch!, BookingSisRules.InvoiceDay(b, work.WorkingDay));
            var context = new SisSendContext(SisSendKinds.BookingCheck, BookingId: b.BookingId, PaymentId: first?.PaymentId, UserId: userId);
            var bookingRef = row.BookingId;
            await work.Client.PostLoggedAsync(SisBookingRoutes.Import, new { dryRun = true, rows = new[] { row } }, true, context,
                (_, body) => (answer = BookingSisRules.ReadImport(work.Host, true, bookingRef, body)).Verdict, $"booking {bookingRef}", CancellationToken.None);
        }
        catch (SisException ex)
        {
            var verdict = ex.Kind is "NotFound" or "ModuleOff" ? "notAvailable"
                : BookingSisRules.IsLost(ex) ? "lost"
                : ex.Kind is "Refused" or "Forbidden" && work.Client.LastSendId is not null ? "refused"
                : "failed";
            return new BookingSisCheckResult(verdict, ex.Message, now, work.Client.LastSendId, row, answer?.Action, answer?.Errors ?? [], answer?.SisMessage, []);
        }
        finally
        {
            await work.Client.SignOutAsync(CancellationToken.None);
        }

        var a = answer!;
        var v = a.Skip ? "alreadyInSis" : a.Refused ? "refused" : a.Clean ? "ok" : "refused";
        return new BookingSisCheckResult(v, a.Verdict.Message, now, work.Client.LastSendId, row, a.Action, a.Errors, a.SisMessage, []);
    }

    /* ---- the worker ---------------------------------------------------------------------------------------------- */

    public async Task<int> ProcessDueAsync(CancellationToken stoppingToken)
    {
        await repo.SyncAsync();
        var due = await repo.GetDueAsync(50);
        if (due.Count == 0) return 0;
        var link = await reader.ReadAsync();
        // the link off, or a problem that stops every sign-in: nothing is sent and nothing changes (the drawer says why)
        if (!link.Link.Enabled || link.Problem is not null) return 0;

        var work = new Work(clients.Create(link.EffectiveUrl, link.Link.DatabaseKey, sendLog), link, reader);
        var looked = 0;
        try
        {
            foreach (var bookingId in due)
            {
                if (stoppingToken.IsCancellationRequested) break;
                await ProcessBookingAsync(work, bookingId, null);
                looked++;
            }
        }
        finally
        {
            await work.Client.SignOutAsync(CancellationToken.None);
        }
        return looked;
    }

    public async Task RecordWorkerErrorAsync(string message)
    {
        if (sendLog is null) return;
        await sendLog.ErrorAsync(new SisSendContext(SisSendKinds.Booking), message);   // never throws
    }

    /// <summary>One piece of work with SIS: the client, a sign-in made the first time it is needed, SIS's working day.</summary>
    private sealed class Work(ISisClient client, SisLinkState state, SisLinkReader reader)
    {
        public ISisClient Client { get; } = client;
        public SisLinkState State { get; } = state;
        public bool SignedIn { get; private set; }
        public DateOnly? WorkingDay { get; private set; }
        /// <summary>SIS answered 404 to an import in this piece of work: no other import is tried in it.</summary>
        public bool NoImports { get; set; }
        public string Host => Uri.TryCreate(State.EffectiveUrl, UriKind.Absolute, out var uri) ? uri.Host : State.EffectiveUrl;

        public async Task EnsureAsync()
        {
            if (SignedIn) return;
            await reader.SignInAsync(Client, State, CancellationToken.None);
            SignedIn = true;
            WorkingDay = (await Client.GetWorkingDayAsync(CancellationToken.None))?.Day;
        }
    }

    /// <summary>A booking's due parts, in order: the invoice, its later payments, its cancel. SisExceptions of the
    /// sign-in escape (nothing was claimed); every send's outcome is recorded on its row.</summary>
    private async Task ProcessBookingAsync(Work work, int bookingId, int? userId)
    {
        var store = await repo.GetAsync(bookingId);
        if (store.Booking is not { HasRow: true } b) return;

        // 1. the invoice
        if (b.State is "Waiting" or "NotAvailable" or "Sending")
        {
            if (b.TotalAmount <= 0)
            {
                if ((await repo.ClaimAsync(bookingId, "import")).Claimed)
                    await repo.FinishImportAsync(bookingId, "Skipped", BookingSisRules.ZeroTotalMessage, null, null, null, null, false);
            }
            else
            {
                var branch = BookingSisRules.Branch(b, work.State.Map);
                var problems = BookingSisRules.Problems(b, branch);
                if (problems.Count > 0)
                {
                    if (!(b.State == "Waiting" && b.HeldReason == problems[0]) && (await repo.ClaimAsync(bookingId, "import")).Claimed)
                        await repo.FinishImportAsync(bookingId, "Held", problems[0], null, null, null, null, false);
                }
                else if (!work.NoImports)
                {
                    await work.EnsureAsync();
                    await SendInvoiceAsync(work, store, branch!, userId);
                }
            }
            store = await repo.GetAsync(bookingId);
            b = store.Booking!;
        }

        if (b.State != "Posted") return;

        // 2. the later payments
        foreach (var p in store.Payments.Where(p => !p.IsRefund && p.PaymentId != b.ImportPaymentId && p.SisState is "Waiting" or "Sending"))
        {
            await work.EnsureAsync();
            await SendPaymentAsync(work, b, p, userId);
        }

        // 3. the cancel, after the payments
        if (b.CancelState is "Waiting" or "Sending")
        {
            await work.EnsureAsync();
            await SendCancelAsync(work, b, userId);
        }
    }

    private async Task SendInvoiceAsync(Work work, BookingSisStore store, BookingSisBranch branch, int? userId)
    {
        var b = store.Booking!;
        var (claimed, importPaymentId) = await repo.ClaimAsync(b.BookingId, "import");
        if (!claimed) return;
        var maybeInSis = b.MaybeInSis || b.State == "Sending";      // a send that stopped half-way counts as a lost answer

        // The row is built from what is stored AFTER the claim (review E-3): the claim chooses, once, the payment that goes
        // with the invoice, and it may be one recorded since the booking was read (during the sign-in). Its status is read
        // again too (review E-4): a booking cancelled meanwhile is not invoiced unless SIS already has it.
        var fresh = await repo.GetAsync(b.BookingId);
        if (fresh.Booking is { } now)
        {
            (b, store) = (now, fresh);
            maybeInSis |= now.MaybeInSis;
        }
        var chosen = importPaymentId is { } id ? store.Payments.FirstOrDefault(p => p.PaymentId == id) : null;
        var bookingRef = (b.BookingRef ?? string.Empty).Trim();
        var row = BookingSisRules.ImportRow(b, chosen, branch, BookingSisRules.InvoiceDay(b, work.WorkingDay));
        // the payment that is really IN the row; a chosen payment left out (it could not be read, or its amount is 0) is
        // not marked as sent with the invoice: it stays Waiting and goes through /pay (sis.usp_Bookings_FinishImport)
        var first = row.Payment is not null ? chosen : null;
        var rows = new[] { row };
        var context = new SisSendContext(SisSendKinds.Booking, BookingId: b.BookingId, PaymentId: first?.PaymentId, UserId: userId);
        var what = $"booking {bookingRef}";

        // the dry run
        BookingImportAnswer? check = null;
        try
        {
            await work.Client.PostLoggedAsync(SisBookingRoutes.Import, new { dryRun = true, rows }, true, context,
                (_, body) => (check = BookingSisRules.ReadImport(work.Host, true, bookingRef, body)).Verdict, what, CancellationToken.None);
        }
        catch (SisException ex)
        {
            // nothing real was sent - unless SIS says it saved a check: then it is a lost answer (it may have it)
            await FinishInvoiceFailureAsync(work, b, ex, realSent: check?.Verdict.Saved == true);
            return;
        }
        var dry = check!;
        if (dry.Skip)
        {
            await FinishInvoiceAlreadyAsync(work, b, first, dry, maybeInSis);
            return;
        }
        if (!dry.Clean)
        {
            await repo.FinishImportAsync(b.BookingId, "Refused", dry.Verdict.Message, null, null, work.Client.LastSendId, null, false);
            return;
        }
        if (BookingSisRules.IsCancelled(b.BookingStatus))
        {
            // cancelled while it waited after a lost answer (review E-4): SIS's check says it does not have the booking, so
            // nothing is invoiced (only SIS's "skip" - it has it - leads on to Posted and then the cancel)
            await repo.FinishImportAsync(b.BookingId, "Skipped", BookingSisRules.CancelledBeforeSisMessage, null, null, work.Client.LastSendId, null, false);
            return;
        }

        // the real import
        BookingImportAnswer? answer = null;
        try
        {
            await work.Client.PostLoggedAsync(SisBookingRoutes.Import, new { dryRun = false, rows }, false, context,
                (_, body) => (answer = BookingSisRules.ReadImport(work.Host, false, bookingRef, body)).Verdict, what, CancellationToken.None);
        }
        catch (SisException ex)
        {
            await FinishInvoiceFailureAsync(work, b, ex, realSent: ex.Kind != "LogFailed");
            return;
        }
        var real = answer!;
        if (real.Verdict.Saved == true)
            await repo.FinishImportAsync(b.BookingId, "Posted", BookingSisRules.PostedMessage(real.InvoiceNumber), real.InvoiceId, real.InvoiceNumber,
                work.Client.LastSendId, null, true, first is null ? null : "WithInvoice", BookingSisRules.WithInvoiceMessage(real.InvoiceNumber));
        else if (real.Skip)
            await FinishInvoiceAlreadyAsync(work, b, first, real, maybeInSis, realSent: true);
        else
            await repo.FinishImportAsync(b.BookingId, "Refused", real.Verdict.Message, null, null, work.Client.LastSendId, null, true);
    }

    /// <summary>
    /// SIS already has the booking ("skip"): the invoice is posted. The payment that went with it is in SIS when SIS got it
    /// from an earlier send of OURS whose answer was lost (the same payload, chosen once); otherwise SIS had the booking
    /// from somewhere else and the payment is a person's to check (Lost: never sent again by itself).
    /// </summary>
    private Task FinishInvoiceAlreadyAsync(Work work, BookingSisRow b, BookingSisPaymentRow? first, BookingImportAnswer answer, bool maybeInSis, bool realSent = false)
        => repo.FinishImportAsync(b.BookingId, "Posted", BookingSisRules.AlreadyMessage(answer.InvoiceNumber), answer.InvoiceId, answer.InvoiceNumber,
            work.Client.LastSendId, null, realSent,
            first is null ? null : maybeInSis ? "WithInvoice" : "Lost",
            first is null ? null : maybeInSis ? BookingSisRules.WithInvoiceMessage(answer.InvoiceNumber) : BookingSisRules.SkipUnknownPaymentMessage(b.BookingRef ?? $"#{b.BookingId}"));

    private async Task FinishInvoiceFailureAsync(Work work, BookingSisRow b, SisException ex, bool realSent)
    {
        var sendId = work.Client.LastSendId;
        if (ex.Kind is "NotFound" or "ModuleOff")
        {
            var message = BookingSisRules.NotAvailableMessage(ex.Message);
            await repo.FinishImportAsync(b.BookingId, "NotAvailable", message, null, null, sendId, Seconds(BookingSisRules.NotAvailableWait), false);
            // every other booking waiting for SIS waits the hour too: one send an hour at most while SIS lacks them
            await repo.MarkNotAvailableAsync(message, Seconds(BookingSisRules.NotAvailableWait));
            work.NoImports = true;
            return;
        }
        if (BookingSisRules.IsLost(ex) && realSent)
        {
            var retry = DateTime.UtcNow + BookingSisRules.LostAnswerWait;
            await repo.FinishImportAsync(b.BookingId, "Lost", $"{BookingSisRules.LostImportMessage(retry)} ({ex.Message})", null, null, sendId,
                Seconds(BookingSisRules.LostAnswerWait), true);
            return;
        }
        if (BookingSisRules.IsLost(ex) || BookingSisRules.IsTransient(ex))
        {
            // nothing was saved for sure (the check's answer lost, SIS's limit of requests, the log not written): again later
            await repo.FinishImportAsync(b.BookingId, "Retry", $"{ex.Message} The HRMS tries again in a few minutes.", null, null, sendId,
                Seconds(BookingSisRules.LostAnswerWait), false);
            return;
        }
        await repo.FinishImportAsync(b.BookingId, "Refused", ex.Message, null, null, sendId, null, realSent);
    }

    private async Task SendPaymentAsync(Work work, BookingSisRow b, BookingSisPaymentRow p, int? userId)
    {
        var (claimed, _) = await repo.ClaimAsync(b.BookingId, "pay", p.PaymentId);
        if (!claimed) return;      // another send holds it, or it stopped half-way (now Lost: a person's to check)
        var sisName = BookingSisRules.SisPaymentOf(p);
        if (string.IsNullOrWhiteSpace(sisName))
        {
            await repo.FinishPaymentAsync(p.PaymentId, "Held", $"The SIS payment method for {p.MethodName ?? "this payment"} is not set.", null, null, false);
            return;
        }
        var bookingRef = (b.BookingRef ?? string.Empty).Trim();
        var body = BookingSisRules.PayBody(b, p, BookingSisRules.PaymentDay(p, work.WorkingDay));
        var context = new SisSendContext(SisSendKinds.BookingPay, BookingId: b.BookingId, PaymentId: p.PaymentId, UserId: userId);
        string? number = null;
        try
        {
            await work.Client.PostLoggedAsync(SisBookingRoutes.Pay, body, false, context,
                (_, text) =>
                {
                    var read = BookingSisRules.ReadPay(work.Host, bookingRef, text);
                    number = read.PaymentNumber;
                    return read.Verdict;
                }, $"the payment of booking {bookingRef}", CancellationToken.None);
            await repo.FinishPaymentAsync(p.PaymentId, "Posted", BookingSisRules.PaymentPostedMessage(number), number, work.Client.LastSendId, true);
        }
        catch (SisException ex)
        {
            if (BookingSisRules.IsLost(ex))
                await repo.FinishPaymentAsync(p.PaymentId, "Lost", BookingSisRules.LostPaymentMessage, null, work.Client.LastSendId, true);
            else if (BookingSisRules.IsTransient(ex))
                await repo.FinishPaymentAsync(p.PaymentId, "Held", $"{ex.Message} The HRMS tries again in a minute.", null, work.Client.LastSendId, false);
            else
                await repo.FinishPaymentAsync(p.PaymentId, "Refused", ex.Message, null, work.Client.LastSendId, true);
        }
    }

    private async Task SendCancelAsync(Work work, BookingSisRow b, int? userId)
    {
        var (claimed, _) = await repo.ClaimAsync(b.BookingId, "cancel");
        if (!claimed) return;      // its payments go first, or another send holds it
        var bookingRef = (b.BookingRef ?? string.Empty).Trim();
        var context = new SisSendContext(SisSendKinds.BookingCancel, BookingId: b.BookingId, UserId: userId);
        string? number = null;
        try
        {
            await work.Client.PostLoggedAsync(SisBookingRoutes.Cancel, BookingSisRules.CancelBody(b), false, context,
                (_, text) =>
                {
                    var read = BookingSisRules.ReadCancel(work.Host, bookingRef, text);
                    number = read.InvoiceNumber;
                    return read.Verdict;
                }, $"the cancel of booking {bookingRef}", CancellationToken.None);
            await repo.FinishCancelAsync(b.BookingId, "Done", BookingSisRules.CancelledInSisMessage(number ?? b.SisInvoiceNumber), work.Client.LastSendId, null);
        }
        catch (SisException ex)
        {
            if (BookingSisRules.AlreadyCancelled(ex))
                await repo.FinishCancelAsync(b.BookingId, "Done", $"{BookingSisRules.CancelledInSisMessage(b.SisInvoiceNumber)} (SIS says: {ex.Message})", work.Client.LastSendId, null);
            else if (BookingSisRules.IsLost(ex))
            {
                var retry = DateTime.UtcNow + BookingSisRules.LostAnswerWait;
                await repo.FinishCancelAsync(b.BookingId, "Lost", $"{BookingSisRules.LostCancelMessage(retry)} ({ex.Message})", work.Client.LastSendId,
                    Seconds(BookingSisRules.LostAnswerWait));
            }
            else if (BookingSisRules.IsTransient(ex))
                await repo.FinishCancelAsync(b.BookingId, "Held", $"{ex.Message} The HRMS tries again in a minute.", work.Client.LastSendId, null);
            else
                await repo.FinishCancelAsync(b.BookingId, "Refused", ex.Message, work.Client.LastSendId, null);
        }
    }

    /* ---- Settings > SIS link > Bookings -------------------------------------------------------------------------- */

    public async Task<BookingSisSettingsView> GetSettingsAsync()
    {
        var store = await repo.GetSettingsAsync();
        var link = await reader.ReadAsync();
        var s = store.Settings;
        var branches = (link.Matches?.Branches ?? [])
            .Select(m => new BookingSisBranchOption(m.BranchId, m.BranchName, m.BranchIsActive,
                m.SisBranchId is { } sid ? new BookingSisMatchView(sid, m.SisBranchCode, m.SisBranchName, m.SisIsHeadOffice) : null))
            .ToList();
        var methods = store.Methods
            .Select(m => new BookingSisMethodView(m.PaymentMethodId, m.Name, m.IsOnline, m.IsActive,
                string.IsNullOrWhiteSpace(m.SisPaymentName) ? BookingSisRules.DefaultSisPayment(m.Name) : m.SisPaymentName.Trim(),
                string.IsNullOrWhiteSpace(m.SisPaymentName)))
            .ToList();
        var c = store.Counts;
        return new BookingSisSettingsView(s.BookingsOn, s.BookingsFromDate?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            s.BookingsChangedAtUtc is { } at ? BookingSisViews.Utc(at) : null, s.BookingsChangedBy, link.Link.Enabled,
            s.BookingsBranchId, s.BookingsBranchName, store.Rooms, branches, methods,
            new BookingSisCountsView(c.Posted ?? 0, c.Waiting ?? 0, c.NotReady ?? 0, c.Refused ?? 0, c.NotAvailable ?? 0, c.Attention ?? 0),
            [BookingSisRules.WhishMethodNote]);
    }

    public async Task<SisActionResult> SaveSettingsAsync(BookingSisSettingsRequest request, int userId)
    {
        var methods = request.PaymentMethods ?? [];
        if (methods.Any(m => (m.SisName ?? string.Empty).Trim().Length > 100))
            throw new WorkflowException(400, "A SIS payment method name can be at most 100 characters.");
        var roomsJson = JsonSerializer.Serialize((request.Rooms ?? []).Select(r => new { roomId = r.RoomId, branchId = r.BranchId }), Json);
        var methodsJson = JsonSerializer.Serialize(methods.Select(m => new { paymentMethodId = m.PaymentMethodId, sisName = string.IsNullOrWhiteSpace(m.SisName) ? null : m.SisName.Trim() }), Json);
        try
        {
            await repo.SaveSettingsAsync(request.On, request.DefaultBranchId, roomsJson, methodsJson, userId);
        }
        catch (SqlException ex) when (ex.Number == 50000)
        {
            throw new WorkflowException(400, ex.Message);
        }
        var saved = await repo.GetSettingsAsync();
        log.LogInformation("Bookings to SIS saved by user {User}: {On}", userId, saved.Settings.BookingsOn ? "on" : "off");
        return saved.Settings.BookingsOn && saved.Settings.BookingsFromDate is { } from
            ? new SisActionResult(true, $"Saved. Bookings created from {BookingSisRules.Day(DateOnly.FromDateTime(from))} are sent to SIS.")
            : new SisActionResult(true, "Saved. Bookings are not sent to SIS.");
    }
}
