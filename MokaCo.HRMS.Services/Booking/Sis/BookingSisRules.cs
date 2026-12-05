using System.Globalization;
using System.Text;
using System.Text.Json;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Services.Booking.Payments;
using MokaCo.HRMS.Services.Payroll.Sis;

namespace MokaCo.HRMS.Services.Booking.Sis;

/// <summary>One row of POST /api/invoicing/bookings/import (SIS v33): every cell as text, like the expense import.</summary>
public sealed class SisBookingImportRow
{
    public int RowNumber { get; set; } = 1;
    /// <summary>The booking's MC- reference: SIS's key for it ("skip" when it has it already).</summary>
    public string BookingId { get; set; } = string.Empty;
    public string? Date { get; set; }
    public string? Branch { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerPhone { get; set; }
    public string? Description { get; set; }
    public string? Amount { get; set; }
    public string? Currency { get; set; }
    public string? Payment { get; set; }
    public string? PaidAmount { get; set; }
    public string? PaymentReference { get; set; }
}

/// <summary>Where a booking goes in SIS: its HRMS branch (the room's, else "Bookings belong to") and SIS's match for it.</summary>
/// <param name="From">room | default</param>
public sealed record BookingSisBranch(int HrmsBranchId, string? HrmsBranchName, string From, int? SisBranchId, string? Code, string? Name, bool IsHeadOffice)
{
    /// <summary>What a row carries: SIS's code, its name only when the code is blank.</summary>
    [System.Text.Json.Serialization.JsonIgnore]
    public string? SisCell => string.IsNullOrWhiteSpace(Code) ? Name?.Trim() : Code.Trim();
}

/// <summary>SIS's answer to one booking import, read STRICTLY (script 133, trap 54). Pure.</summary>
/// <param name="Action">SIS's row action: add | skip | error | null.</param>
/// <param name="Clean">A dry run SIS answered as one ("dryRun": true, "saved": false), with the booking's row, action add, no error:
/// the real import may follow.</param>
public sealed record BookingImportAnswer(SisSendVerdict Verdict, string? Action, IReadOnlyList<SisImportError> Errors, string? SisMessage,
    int? InvoiceId, string? InvoiceNumber, bool Clean = false)
{
    public bool Skip => string.Equals(Action, "skip", StringComparison.OrdinalIgnoreCase);
    public bool Refused => Verdict.Outcome == SisSendOutcomes.Refused;
}

/// <summary>
/// THE RULES OF SENDING BOOKINGS TO SIS (script 133), pure so that every one is tested: which bookings, what a row says,
/// its date, its branch, its payment method, and how each of SIS's answers is read. Plain English sentences, once.
/// </summary>
public static class BookingSisRules
{
    /// <summary>After a lost answer to the import or the cancel, no new send for this long: SIS may still be saving it.</summary>
    public static readonly TimeSpan LostAnswerWait = TimeSpan.FromMinutes(3);

    /// <summary>After SIS's 404 to the import (no bookings yet), the worker asks again at most once an hour.</summary>
    public static readonly TimeSpan NotAvailableWait = TimeSpan.FromHours(1);

    public const int DescriptionMax = 200;
    public const int ReferenceMax = 50;
    public const int WhishNumberMax = 50;

    /// <summary>The view's states (GET /api/bookings/{id}/sis).</summary>
    public static class States
    {
        public const string Off = "off";
        public const string NotIncluded = "notIncluded";
        public const string NotSent = "notSent";
        public const string NotReady = "notReady";
        public const string Waiting = "waiting";
        public const string Sending = "sending";
        public const string Posted = "posted";
        public const string Refused = "refused";
        public const string NotAvailable = "notAvailable";
        public const string Skipped = "skipped";
    }

    /* ---- the sentences ------------------------------------------------------------------------------------------- */

    public const string OffMessage = "Not sent: \"Send bookings to SIS\" is off (Settings > SIS link).";
    public const string NotConfirmedMessage = "Not sent: a booking goes to SIS once it is confirmed.";
    public const string NotPickedUpMessage = "Not sent yet: the HRMS sends it within a minute.";
    public const string LinkOffMessage = "Waiting: the SIS link is off.";
    public const string WaitingMessage = "Waiting to be sent to SIS.";
    public const string SendingMessage = "Being sent to SIS right now.";
    public const string CancelledBeforeMessage = "Cancelled before it was sent to SIS: nothing was sent.";
    public const string ZeroTotalMessage = "Nothing to invoice: the booking's total is 0.";
    public const string NoBranchProblem = "Choose the branch of bookings on the SIS link page.";
    public const string LostPaymentMessage = "Answer lost: check the payment in SIS before sending it again.";
    public const string RefundsNote = "Refunds are not sent to SIS: SIS has no way to receive them yet. Record them in SIS by hand.";
    public const string NoShowNote = "A no-show keeps its invoice in SIS: nothing more is sent for it.";
    public const string NoShowNotConfirmedMessage = "Not sent: it was marked a no-show without being confirmed, so there is nothing to invoice.";
    public const string NoShowNotConfirmedRefusal = "This booking was marked a no-show without being confirmed: nothing is sent to SIS.";
    public const string CancelledBeforeSisMessage = "Cancelled before it reached SIS (SIS does not have it): nothing more is sent.";
    public const string WhishMethodNote = "SIS has no \"Whish\" payment method of its own: the SIS administrator adds one (type Other) before Whish payments are sent.";

    public static string NotIncludedMessage(DateOnly from) => $"Not sent: made before bookings were sent to SIS (from {Day(from)}).";
    public static string PostedMessage(string? number) => number is { Length: > 0 } ? $"Posted in SIS: {number}." : "Posted in SIS (it gave no invoice number).";
    public static string AlreadyMessage(string? number) => number is { Length: > 0 } ? $"Already in SIS: {number}." : "Already in SIS (it gave no invoice number).";
    public static string WithInvoiceMessage(string? number) => number is { Length: > 0 } ? $"Sent with the invoice {number}." : "Sent with the invoice.";
    public static string PaymentPostedMessage(string? number) => number is { Length: > 0 } ? $"Posted in SIS: {number}." : "Posted in SIS.";
    public static string CancelledInSisMessage(string? number) => number is { Length: > 0 } ? $"Cancelled in SIS: {number}." : "Cancelled in SIS.";
    public static string LostImportMessage(DateTime retryAfterUtc)
        => $"SIS's answer was lost. The HRMS asks again after {retryAfterUtc.ToString("HH:mm", CultureInfo.InvariantCulture)} (UTC); SIS never takes a booking twice.";
    public static string LostCancelMessage(DateTime retryAfterUtc)
        => $"SIS's answer to the cancel was lost. The HRMS asks again after {retryAfterUtc.ToString("HH:mm", CultureInfo.InvariantCulture)} (UTC).";
    public static string NotAvailableMessage(string sisWords) => $"Waiting: {Trim(sisWords)} The HRMS tries again every hour.";
    public static string SkipUnknownPaymentMessage(string bookingRef)
        => $"SIS already had booking {bookingRef} before this send: check in SIS whether this payment is recorded before sending it again.";

    /// <summary>"2 Dec 2026".</summary>
    public static string Day(DateOnly day) => day.ToString("d MMM yyyy", CultureInfo.InvariantCulture);

    private static string Trim(string text)
    {
        var t = text.Trim();
        return t.EndsWith('.') ? t : t + ".";
    }

    /* ---- which bookings ------------------------------------------------------------------------------------------ */

    /// <summary>Confirmed and Completed bookings are sent (the owner's rule: once it is confirmed).</summary>
    public static bool IsSendable(string? status)
        => status is not null && (status.Equals("Confirmed", StringComparison.OrdinalIgnoreCase) || status.Equals("Completed", StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// A booking that goes to SIS when the worker first sees it (sis.usp_Bookings_Sync applies the same rule): Confirmed or
    /// Completed, or a no-show known to have been confirmed - a staff booking opens Confirmed, an online payment confirmed
    /// it. A website booking marked no-show while still Pending was never confirmed: it is never sent. A no-show the worker
    /// already saw confirmed keeps its row (and its invoice in SIS).
    /// </summary>
    public static bool IsSendable(BookingSisRow b)
        => IsSendable(b.BookingStatus) || (IsNoShow(b.BookingStatus) && WasConfirmed(b));

    public static bool IsNoShow(string? status) => string.Equals(status, "NoShow", StringComparison.OrdinalIgnoreCase);

    /// <summary>Known to have been confirmed although its status changed since: an online payment confirmed it, or staff made it.</summary>
    public static bool WasConfirmed(BookingSisRow b)
        => b.PaidConfirmedUtc is not null || string.Equals(b.Source, "Manual", StringComparison.OrdinalIgnoreCase);

    public static bool IsCancelled(string? status) => string.Equals(status, "Cancelled", StringComparison.OrdinalIgnoreCase);

    public static DateOnly BeirutDay(DateTime utc)
        => DateOnly.FromDateTime(TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(utc, DateTimeKind.Utc), BeirutTime.Zone));

    /// <summary>Created on or after the first day "Send bookings to SIS" was switched on (Beirut).</summary>
    public static bool IsIncluded(BookingSisRow b)
        => b.BookingsFromDate is { } from && BeirutDay(b.CreatedUtc) >= DateOnly.FromDateTime(from);

    /// <summary>
    /// The invoice's day: the day it was confirmed (Beirut) - its online payment's confirmation, else its decision while it is
    /// Confirmed, else its creation (as the worker froze it when it first saw it) - never after SIS's working day.
    /// </summary>
    public static DateOnly InvoiceDay(BookingSisRow b, DateOnly? sisWorkingDay)
    {
        var confirmed = b.ConfirmedUtc
                        ?? b.PaidConfirmedUtc
                        ?? (string.Equals(b.BookingStatus, "Confirmed", StringComparison.OrdinalIgnoreCase) ? b.DecidedUtc : null)
                        ?? b.CreatedUtc;
        return Cap(BeirutDay(confirmed), sisWorkingDay);
    }

    /// <summary>A payment's day: the day it was paid (Beirut), never after SIS's working day.</summary>
    public static DateOnly PaymentDay(BookingSisPaymentRow p, DateOnly? sisWorkingDay) => Cap(BeirutDay(p.PaidUtc), sisWorkingDay);

    public static DateOnly Cap(DateOnly day, DateOnly? sisWorkingDay) => sisWorkingDay is { } w && day > w ? w : day;

    /* ---- what a row says ----------------------------------------------------------------------------------------- */

    /// <summary>The default SIS payment method of an HRMS one: the same name; the online card 'Card (MPGS)' is SIS's 'Card'.</summary>
    public static string DefaultSisPayment(string? hrmsName)
    {
        var name = (hrmsName ?? string.Empty).Trim();
        return string.Equals(name, "Card (MPGS)", StringComparison.OrdinalIgnoreCase) ? "Card" : name;
    }

    public static string SisPaymentOf(BookingSisPaymentRow p)
        => string.IsNullOrWhiteSpace(p.SisPaymentName) ? DefaultSisPayment(p.MethodName) : p.SisPaymentName.Trim();

    public static bool IsWhish(string? methodName) => string.Equals(methodName?.Trim(), PaymentMethods.WhishLineName, StringComparison.OrdinalIgnoreCase);

    /// <summary>The payment's reference in SIS: its Whish number, else what was written on it (cut to 50).</summary>
    public static string? PaymentReference(BookingSisPaymentRow p)
    {
        var text = !string.IsNullOrWhiteSpace(p.WhishTransactionNo) ? p.WhishTransactionNo.Trim() : p.Reference?.Trim();
        if (string.IsNullOrEmpty(text)) return null;
        return text.Length <= ReferenceMax ? text : text[..ReferenceMax];
    }

    /// <summary>"Room hire: Mokha, Wed 2 Dec 2026 18:00-21:00, 6 guests" (at most 200 characters).</summary>
    public static string Description(BookingSisRow b)
    {
        var day = DateOnly.FromDateTime(b.BookDate).ToString("ddd d MMM yyyy", CultureInfo.InvariantCulture);
        var guests = b.Persons == 1 ? "1 guest" : $"{b.Persons.ToString(CultureInfo.InvariantCulture)} guests";
        var text = $"Room hire: {(b.RoomName ?? b.RoomCode ?? "a room").Trim()}, {day} {Clock(b.StartMin)}-{Clock(b.EndMin)}, {guests}";
        return text.Length <= DescriptionMax ? text : text[..(DescriptionMax - 1)] + "…";
    }

    /// <summary>Minutes from the booking day's midnight as a clock time (past midnight wraps: 1500 = 01:00).</summary>
    public static string Clock(int minutes)
    {
        var m = ((minutes % 1440) + 1440) % 1440;
        return $"{(m / 60).ToString("00", CultureInfo.InvariantCulture)}:{(m % 60).ToString("00", CultureInfo.InvariantCulture)}";
    }

    public static string Money(decimal amount) => amount.ToString("0.00", CultureInfo.InvariantCulture);

    /// <summary>Where the booking goes: the room's HRMS branch, else "Bookings belong to"; null when neither is set.</summary>
    public static BookingSisBranch? Branch(BookingSisRow b, IReadOnlyDictionary<int, SisMatch> map)
    {
        var (branchId, name, from) = b.RoomBranchId is { } room ? (room, b.RoomBranchName, "room")
            : b.BookingsBranchId is { } d ? (d, b.BookingsBranchName, "default")
            : (0, null, string.Empty);
        if (branchId == 0) return null;
        return map.TryGetValue(branchId, out var m)
            ? new BookingSisBranch(branchId, name, from, m.SisBranchId, m.Code, m.Name, m.IsHeadOffice)
            : new BookingSisBranch(branchId, name, from, null, null, null, false);
    }

    /// <summary>What stops a booking's invoice on the HRMS side (nothing is sent while one stands).</summary>
    public static IReadOnlyList<string> Problems(BookingSisRow b, BookingSisBranch? branch)
    {
        var problems = new List<string>();
        if (branch is null) problems.Add(NoBranchProblem);
        else if (branch.SisBranchId is null || string.IsNullOrWhiteSpace(branch.SisCell))
            problems.Add(SisPostingPlanner.MatchFirst(branch.HrmsBranchName ?? $"#{branch.HrmsBranchId.ToString(CultureInfo.InvariantCulture)}"));
        if (string.IsNullOrWhiteSpace(b.BookingRef)) problems.Add("This booking has no MC- reference, so SIS could not know it again. Ask the administrator.");
        if (string.IsNullOrWhiteSpace(b.GuestName)) problems.Add("The booking has no guest name, which SIS needs.");
        return problems;
    }

    /// <summary>The payment that goes WITH the invoice: the one the worker chose once, else the first payment not yet sent.</summary>
    public static BookingSisPaymentRow? ImportPayment(BookingSisRow b, IReadOnlyList<BookingSisPaymentRow> payments, int? claimed = null)
    {
        if (claimed is { } id) return payments.FirstOrDefault(p => p.PaymentId == id);
        if (b.ImportFrozen) return b.ImportPaymentId is { } frozen ? payments.FirstOrDefault(p => p.PaymentId == frozen) : null;
        return payments.Where(p => !p.IsRefund && p.Amount > 0 && (p.SisState is null || p.SisState == "Waiting")).OrderBy(p => p.PaymentId).FirstOrDefault();
    }

    /// <summary>The import row of a booking (one booking per import), with its first payment when there is one.</summary>
    public static SisBookingImportRow ImportRow(BookingSisRow b, BookingSisPaymentRow? first, BookingSisBranch branch, DateOnly date)
    {
        var row = new SisBookingImportRow
        {
            RowNumber = 1,
            BookingId = (b.BookingRef ?? string.Empty).Trim(),
            Date = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
            Branch = branch.SisCell,
            CustomerName = Cut(b.GuestName, 150),
            CustomerPhone = Cut(b.GuestPhone, 50),
            Description = Description(b),
            Amount = Money(b.TotalAmount),
            Currency = (b.CurrencyCode ?? "USD").Trim().ToUpperInvariant(),
        };
        if (first is not null && first.Amount > 0)
        {
            row.Payment = SisPaymentOf(first);
            row.PaidAmount = Money(Math.Min(first.Amount, b.TotalAmount));
            row.PaymentReference = PaymentReference(first);
        }
        return row;
    }

    /// <summary>POST /api/invoicing/bookings/pay's body for a later payment.</summary>
    public static object PayBody(BookingSisRow b, BookingSisPaymentRow p, DateOnly date) => new
    {
        bookingId = (b.BookingRef ?? string.Empty).Trim(),
        payment = SisPaymentOf(p),
        paidAmount = Math.Round(p.Amount, 2),
        paymentReference = PaymentReference(p),
        date = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
    };

    /// <summary>POST /api/invoicing/bookings/cancel's body.</summary>
    public static object CancelBody(BookingSisRow b) => new
    {
        bookingId = (b.BookingRef ?? string.Empty).Trim(),
        reason = Cut(string.IsNullOrWhiteSpace(b.CancelReason) ? "Cancelled in the HRMS." : b.CancelReason.Trim(), 200),
    };

    private static string? Cut(string? text, int max)
    {
        var t = text?.Trim();
        return t is null || t.Length <= max ? t : t[..max];
    }

    /* ---- SIS's answers, read strictly ---------------------------------------------------------------------------- */

    /// <summary>
    /// A 200 to the bookings import. It must be an object with a boolean "saved" and a "rows" array, or it is a LOST answer
    /// (BadAnswer: SIS may have saved anyway; never a success). A dry run must say dryRun true and saved false and answer
    /// the booking's row with no error; a real import is done on saved true, or on the row's "skip" (SIS has it already).
    /// </summary>
    public static BookingImportAnswer ReadImport(string host, bool dryRun, string bookingRef, string text)
    {
        var lost = new SisException($"SIS ({host}) answered without saying whether it saved booking {bookingRef} (its answer has no \"saved\").", "BadAnswer", 200);
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(text);
        }
        catch (JsonException)
        {
            var notSis = new SisException($"The answer from {host} is not SIS. Check the SIS address.", "NotSis", 200);
            return new BookingImportAnswer(new SisSendVerdict(SisSendOutcomes.Lost, null, notSis.Message, notSis), null, [], null, null, null);
        }
        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("saved", out var savedElement) || savedElement.ValueKind is not (JsonValueKind.True or JsonValueKind.False)
                || !root.TryGetProperty("rows", out var rowsElement) || rowsElement.ValueKind != JsonValueKind.Array)
                return new BookingImportAnswer(new SisSendVerdict(SisSendOutcomes.Lost, null, lost.Message, lost), null, [], null, null, null);

            var saved = savedElement.GetBoolean();
            var answerDryRun = root.TryGetProperty("dryRun", out var d) && d.ValueKind == JsonValueKind.True;
            JsonElement? row = null;
            foreach (var r in rowsElement.EnumerateArray())
                if (r.ValueKind == JsonValueKind.Object && (row is null || (r.TryGetProperty("rowNumber", out var n) && n.ValueKind == JsonValueKind.Number && n.TryGetInt32(out var rn) && rn == 1)))
                    row = r;

            string? action = null, code = null, message = null;
            int? id = null;
            var errors = new List<SisImportError>();
            if (row is { } x)
            {
                action = x.TryGetProperty("action", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString()?.Trim() : null;
                code = x.TryGetProperty("code", out var c) && c.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(c.GetString()) ? c.GetString()!.Trim() : null;
                id = x.TryGetProperty("id", out var i) && i.ValueKind == JsonValueKind.Number && i.TryGetInt32(out var iv) ? iv : null;
                message = x.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(m.GetString()) ? m.GetString()!.Trim() : null;
                if (x.TryGetProperty("errors", out var e) && e.ValueKind == JsonValueKind.Array)
                    foreach (var error in e.EnumerateArray())
                        if (error.ValueKind == JsonValueKind.Object && error.TryGetProperty("message", out var em) && em.ValueKind == JsonValueKind.String
                            && !string.IsNullOrWhiteSpace(em.GetString()))
                            errors.Add(new SisImportError
                            {
                                Field = error.TryGetProperty("field", out var f) && f.ValueKind == JsonValueKind.String ? f.GetString()?.Trim() : null,
                                Message = em.GetString()!.Trim(),
                            });
                if (errors.Count == 0 && string.Equals(action, "error", StringComparison.OrdinalIgnoreCase))
                    errors.Add(new SisImportError { Message = message ?? "refused, with no reason given" });
            }
            var skip = string.Equals(action, "skip", StringComparison.OrdinalIgnoreCase);

            SisSendVerdict verdict;
            if (saved && dryRun)
                verdict = new SisSendVerdict(SisSendOutcomes.Saved, true, $"SIS says it SAVED booking {bookingRef} during a check (dry run): look in SIS before sending it again.",
                    new SisException($"SIS says it SAVED booking {bookingRef} during a check (dry run): look in SIS before sending it again.", "BadAnswer", 200));
            else if (saved)
                verdict = new SisSendVerdict(SisSendOutcomes.Saved, true, PostedMessage(code));
            else if (errors.Count > 0)
                verdict = new SisSendVerdict(SisSendOutcomes.Refused, false, RefusedText(errors));
            else if (skip)
                verdict = new SisSendVerdict(SisSendOutcomes.NotSaved, false, dryRun
                    ? $"SIS already has booking {bookingRef}{(code is null ? string.Empty : $" ({code})")} (a check: nothing was saved)."
                    : AlreadyMessage(code));
            else if (row is null)
                verdict = new SisSendVerdict(SisSendOutcomes.NotSaved, false, $"SIS's answer left out booking {bookingRef}. Nothing was saved.");
            else if (dryRun && !answerDryRun)
                verdict = new SisSendVerdict(SisSendOutcomes.NotSaved, false, "SIS's answer to a check does not say it was a check (no \"dryRun\": true).");
            else
                verdict = new SisSendVerdict(SisSendOutcomes.NotSaved, false, dryRun
                    ? $"SIS checked booking {bookingRef} and found nothing wrong (a check: nothing was saved)."
                    : $"SIS did not save booking {bookingRef} and gave no reason.");
            var clean = dryRun && !saved && answerDryRun && row is not null && errors.Count == 0
                        && string.Equals(action, "add", StringComparison.OrdinalIgnoreCase);
            return new BookingImportAnswer(verdict, action, errors, message, id, code, clean);
        }
    }

    /// <summary>"SIS refused: date: You can only enter ...; branch: ..." (at most 2000 characters).</summary>
    public static string RefusedText(IReadOnlyList<SisImportError> errors)
    {
        var lines = errors.Select(e => string.IsNullOrWhiteSpace(e.Field) ? e.Message?.Trim() : $"{e.Field!.Trim()}: {e.Message?.Trim()}")
                          .Where(l => !string.IsNullOrWhiteSpace(l)).Distinct().Take(8).ToList();
        var text = $"SIS refused: {string.Join(" ", lines.Select(l => l!.EndsWith('.') ? l : l + "."))}";
        return text.Length <= 2000 ? text : text[..1999] + "…";
    }

    /// <summary>A 200 to /pay: { invoiceNumber, paymentNumber, balanceDue }. Without a paymentNumber it is a LOST answer.</summary>
    public static (SisSendVerdict Verdict, string? PaymentNumber) ReadPay(string host, string bookingRef, string text)
    {
        var lost = new SisException($"SIS ({host}) answered without the payment's number for booking {bookingRef}: it may have recorded it.", "BadAnswer", 200);
        try
        {
            using var doc = JsonDocument.Parse(text);
            var root = doc.RootElement;
            if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("paymentNumber", out var p) && p.ValueKind == JsonValueKind.String
                && !string.IsNullOrWhiteSpace(p.GetString()))
            {
                var number = p.GetString()!.Trim();
                return (new SisSendVerdict(SisSendOutcomes.Saved, true, PaymentPostedMessage(number)), number);
            }
        }
        catch (JsonException)
        {
            // not JSON: lost
        }
        return (new SisSendVerdict(SisSendOutcomes.Lost, null, lost.Message, lost), null);
    }

    /// <summary>A 200 to /cancel: { invoiceNumber }. Without it, a LOST answer.</summary>
    public static (SisSendVerdict Verdict, string? InvoiceNumber) ReadCancel(string host, string bookingRef, string text)
    {
        var lost = new SisException($"SIS ({host}) answered the cancel of booking {bookingRef} without its invoice number: it may have cancelled it.", "BadAnswer", 200);
        try
        {
            using var doc = JsonDocument.Parse(text);
            var root = doc.RootElement;
            if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("invoiceNumber", out var p) && p.ValueKind == JsonValueKind.String
                && !string.IsNullOrWhiteSpace(p.GetString()))
            {
                var number = p.GetString()!.Trim();
                return (new SisSendVerdict(SisSendOutcomes.Saved, true, CancelledInSisMessage(number)), number);
            }
        }
        catch (JsonException)
        {
            // not JSON: lost
        }
        return (new SisSendVerdict(SisSendOutcomes.Lost, null, lost.Message, lost), null);
    }

    /// <summary>A refusal of a cancel that means it is done already (SIS's 409 "already cancelled").</summary>
    public static bool AlreadyCancelled(SisException ex)
        => ex.StatusCode == 409 && ex.Message.Contains("already cancel", StringComparison.OrdinalIgnoreCase);

    /// <summary>No usable answer: SIS may have received the send (timeout, unreachable, 5xx, not SIS, a 200 without its shape).</summary>
    public static bool IsLost(SisException ex) => SisSendOutcomes.Of(ex) == SisSendOutcomes.Lost;

    /// <summary>Nothing reached SIS, or SIS turned it away before reading it: safe to send again by itself later
    /// (the log could not be written, SIS's limit of requests, a session SIS ended).</summary>
    public static bool IsTransient(SisException ex) => ex.Kind is "LogFailed" or "Locked" or "Session";

    /* ---- the Whish number ----------------------------------------------------------------------------------------- */

    /// <summary>
    /// The number as it is stored: trimmed, Arabic-Indic and Persian digits turned into 0-9, inner spaces removed; null when
    /// blank. A problem in words when it is too long or holds other characters than letters, digits and - _ / .
    /// </summary>
    public static (string? Number, string? Problem) NormalizeWhishNumber(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return (null, null);
        var builder = new StringBuilder();
        foreach (var ch in value.Trim())
        {
            if (char.IsWhiteSpace(ch)) continue;
            if (ch is >= '٠' and <= '٩') builder.Append((char)('0' + (ch - '٠')));
            else if (ch is >= '۰' and <= '۹') builder.Append((char)('0' + (ch - '۰')));
            else builder.Append(ch);
        }
        var number = builder.ToString();
        if (number.Length > WhishNumberMax) return (null, "The Whish transaction number can be at most 50 characters.");
        if (number.Any(c => !(char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or '/' or '.')))
            return (null, "The Whish transaction number can hold only letters, digits and - _ / .");
        return (number, null);
    }

    public const string WhishNumberRequired = "Enter the Whish transaction number.";
    public const string WhishNumberOnlyWhish = "A Whish transaction number goes only with a Whish payment.";

    /// <summary>"This Whish transaction number is already recorded on booking MC-1A2B3C4D (payment of 30.00 USD on 2 Dec 2026)."</summary>
    public static string WhishNumberTaken(WhishNumberOwner owner)
        => string.Create(CultureInfo.InvariantCulture,
            $"This Whish transaction number is already recorded on booking {owner.BookingRef ?? $"#{owner.BookingId}"} ({(owner.IsRefund ? "refund" : "payment")} of {Math.Abs(owner.Amount):0.00} {owner.CurrencyCode ?? "USD"} on {Day(BeirutDay(owner.PaidUtc))}).");
}
