using System.Globalization;
using System.Text.Json;
using Microsoft.Data.SqlClient;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Booking;
using MokaCo.HRMS.Repository.Common;
using MokaCo.HRMS.Repository.Core;
using MokaCo.HRMS.Services.Booking.Sis;
using MokaCo.HRMS.Services.Workflow;

namespace MokaCo.HRMS.Services.Booking;

/// <summary>
/// Bookings. Almost every rule lives in the procedures; what lives here is the PROJECTION of a
/// booking for an anonymous reader, and the resolution of a refund's payment method.
///
/// NOTHING IS QUEUED HERE. The old "create, then queue the guest's copy" orchestration went with
/// SQL 66/69: booking.trg_Booking_Notify and trg_Payment_RefundNotify write the outbox rows inside
/// the transaction that changed the row, so an explicit usp_Booking_QueueEmail call from this layer
/// would send every message twice.
/// </summary>
public class BookingService : IBookingService
{
    private const string DepositRequiredSetting = "BookingDepositRequired";

    private readonly IBookingRepository _bookings;
    private readonly IRoomRepository _rooms;
    private readonly ISettingRepository _settings;

    /// <summary>Script 133: the booking's SIS state and the Whish numbers; null = not wired (tests), read as "before 133".</summary>
    private readonly IBookingSisRepository? _sis;

    public BookingService(IBookingRepository bookings, IRoomRepository rooms, ISettingRepository settings, IBookingSisRepository? sis = null)
    {
        _bookings = bookings;
        _rooms = rooms;
        _settings = settings;
        _sis = sis;
    }

    /* ---- public ---------------------------------------------------------------------------- */

    public Task<BookingCreated?> CreateFromWebsiteAsync(PublicBookingRequest request)
        => _bookings.CreateFromWebsiteAsync(request);

    public async Task<BookingQuote?> QuoteAsync(PublicQuoteRequest request)
    {
        var quote = await _bookings.QuoteAsync(request);
        if (quote is not null)
            quote.DepositRequired = await IsDepositRequiredAsync();   // read in either dialect (QA3), not the base procedure's way
        return quote;
    }

    public async Task<PublicBookingRecap?> GetPublicRecapAsync(string bookingRef)
    {
        var booking = await _bookings.GetByRefAsync(bookingRef);
        return booking is null ? null : ToRecap(booking);
    }

    public Task<BookingHoldReleased?> ReleaseHoldAsync(string bookingRef)
        => _bookings.ReleaseHoldAsync(bookingRef);

    public async Task<PublicBookingRecap?> CancelByGuestAsync(string bookingRef, string phone)
    {
        var booking = await _bookings.CancelByGuestAsync(bookingRef, phone);
        return booking is null ? null : ToRecap(booking);
    }

    public Task<IReadOnlyList<string>> ExpireHoldsAsync()
        => _bookings.ExpireHoldsAsync();

    /// <summary>
    /// ON for '1', 'true', 'yes' or 'on' (QA3): the Settings page writes 'true'/'false' to a row with no
    /// dialect, and '1' alone read a 'true' as off. A missing row is off (step 1).
    /// </summary>
    public async Task<bool> IsDepositRequiredAsync()
    {
        var setting = await _settings.GetAsync(DepositRequiredSetting);
        return SettingSwitch.IsOn(setting?.SettingValue);
    }

    /// <summary>
    /// The projection for an anonymous holder of the reference, in ONE place so that a new endpoint
    /// cannot leak a phone number by forgetting to project. No phone, no email, no note, no gateway
    /// ids; the name is cut to "Rami H.".
    /// </summary>
    public static PublicBookingRecap ToRecap(BookingRefDetail booking) => new()
    {
        Ref = booking.BookingRef,
        Status = booking.Status,
        RoomCode = booking.RoomCode,
        RoomName = booking.RoomName,
        Date = booking.BookDate,
        StartMin = booking.StartMin,
        EndMin = booking.EndMin,
        VacateByMin = booking.VacateByMin,
        TurnaroundMinutes = booking.TurnaroundMinutes,
        Hours = booking.Hours,
        Persons = booking.Persons,
        GuestName = ShortenName(booking.GuestName),
        Total = booking.TotalAmount,
        DiscountPercent = booking.DiscountPercent,
        DiscountAmount = booking.DiscountAmount,
        Deposit = booking.DepositDue,
        Paid = booking.PaidAmount,
        Balance = BookingBalance.Owed(booking.Status, booking.BalanceDue),     // QA3 BKG-8
        RefundAmount = booking.RefundAmount,
        RefundStatus = booking.RefundStatus,
        CancelledBy = booking.CancelledBy,
        Currency = booking.CurrencyCode,
        PolicyText = booking.PolicyText,
        CanCancelOnline = booking.CanCancelOnline,
        CancelHours = booking.CancelHours,
        Addons = booking.Addons,
    };

    /// <summary>"Rami Haddad" → "Rami H."; a single name stays as it is. Enough to recognise, not enough to identify.</summary>
    public static string ShortenName(string guestName)
    {
        var parts = (guestName ?? string.Empty).Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries);

        return parts.Length switch
        {
            0 => string.Empty,
            1 => parts[0],
            _ => $"{parts[0]} {char.ToUpper(parts[^1][0], CultureInfo.InvariantCulture)}.",
        };
    }

    /* ---- staff ----------------------------------------------------------------------------- */

    public Task<BookingCreated?> CreateManuallyAsync(BookingCreateRequest request, int createdByUserId)
        => _bookings.CreateAsync(request, source: "Manual", createdByUserId);

    /// <summary>
    /// The staff New booking form's price (WEB-9 / QA3 BKG-10): the website's quote procedure, by room
    /// id and with the staff rules (Source 'Manual': no lead-time window), so the form shows the hour
    /// discount, the lead-time deposit tier and the floor exactly as the booking will store them.
    /// </summary>
    public Task<BookingQuote?> QuoteForStaffAsync(StaffQuoteRequest request)
        => _bookings.QuoteForStaffAsync(request);

    /// <summary>A Cancelled or No-show booking owes nothing (QA3 BKG-8): its balance leaves as 0.</summary>
    public async Task<BookingRange> GetForRangeAsync(DateTime fromDate, DateTime toDate, int? roomId, string? status)
    {
        var range = await _bookings.GetForRangeAsync(fromDate, toDate, roomId, status);
        foreach (var row in range.Bookings)
            row.BalanceDue = BookingBalance.Owed(row.Status, row.BalanceDue);
        return range;
    }

    /// <summary>
    /// The receipt is read for its payment lines and for the reference; the row itself comes from
    /// usp_Booking_GetByRef, which is the one read that carries RefundedUtc, CancelledBy and the
    /// cancel window together. Two procedure calls, one shape.
    /// </summary>
    public async Task<BookingStaffDetail?> GetStaffDetailAsync(int bookingId)
    {
        var receipt = await _bookings.GetReceiptAsync(bookingId);
        if (receipt.Header is not { } header || string.IsNullOrEmpty(header.BookingRef))
            return null;

        var booking = await _bookings.GetByRefAsync(header.BookingRef);
        if (booking is null)
            return null;

        booking.BalanceDue = BookingBalance.Owed(booking.Status, booking.BalanceDue);     // QA3 BKG-8
        var detail = new BookingStaffDetail { Booking = booking, Payments = receipt.Payments };
        await AddSisAsync(detail, bookingId);
        return detail;
    }

    /// <summary>
    /// Script 133: the booking's SIS state in short and each payment's Whish number and SIS state. Nothing while the script
    /// is missing; a failure here never hides the booking (the drawer's SIS block reads its own endpoint).
    /// </summary>
    private async Task AddSisAsync(BookingStaffDetail detail, int bookingId)
    {
        if (_sis is null) return;
        try
        {
            var store = await _sis.GetAsync(bookingId);
            if (store.Booking is not { } row) return;
            detail.Sis = BookingSisViews.Brief(row, store.Payments, DateTime.UtcNow);
            foreach (var p in store.Payments)
                detail.PaymentSis[p.PaymentId] = new BookingPaymentSisInfo(p.WhishTransactionNo, p.IsRefund ? null : p.SisState, p.SisPaymentNumber);
        }
        catch (MissingScriptException)
        {
            // before script 133: no SIS state, no Whish numbers
        }
    }

    public Task<BookingStatusChanged?> SetStatusAsync(int bookingId, BookingStatusRequest request, int actedByUserId)
        => _bookings.SetStatusAsync(
            bookingId, request.Status, actedByUserId, request.EffectiveNote,
            string.IsNullOrWhiteSpace(request.CancelledBy) ? "Staff" : request.CancelledBy.Trim());

    /// <summary>
    /// Records a payment. Script 133: a Whish payment carries its Whish transaction number (refused without one, or with a
    /// number already on another payment: 400 / 409 as WorkflowException), stored in the payment's own transaction.
    /// </summary>
    public async Task<PaymentAdded?> AddPaymentAsync(int bookingId, BookingPaymentRequest request, int receivedByUserId)
    {
        var method = (await _rooms.GetPaymentMethodsAsync()).FirstOrDefault(m => m.PaymentMethodId == request.PaymentMethodId);
        request.WhishTransactionNo = await WhishNumberAsync(method?.Name, request.WhishTransactionNo, isRefund: false);
        try
        {
            return await _bookings.AddPaymentAsync(bookingId, request, receivedByUserId);
        }
        catch (SqlException ex) when (request.WhishTransactionNo is not null && IsWhishDuplicate(ex))
        {
            throw await WhishTakenAsync(request.WhishTransactionNo, isRefund: false);
        }
    }

    public async Task<RefundOutcome> AddRefundAsync(int bookingId, BookingRefundRequest request, int receivedByUserId)
    {
        var (method, resolvedBy, error) = await ResolveMethodAsync(request);
        if (method is null)
            return new RefundOutcome { Error = error };

        var number = await WhishNumberAsync(method.Name, request.WhishTransactionNo, isRefund: true);
        RefundAdded? added;
        try
        {
            added = await _bookings.AddRefundAsync(bookingId, request.Amount, method.PaymentMethodId, request.Reference, receivedByUserId, number);
        }
        catch (SqlException ex) when (number is not null && IsWhishDuplicate(ex))
        {
            throw await WhishTakenAsync(number, isRefund: true);
        }
        return new RefundOutcome { Added = added, Method = method, ResolvedBy = resolvedBy };
    }

    /// <summary>
    /// THE WHISH NUMBER (script 133): required with the method Whish, refused with any other, at most 50 characters, and
    /// never one already recorded on another payment (payments and refunds counted apart; an online Whish payment counts
    /// with its order id). Returns the number to store, or null. Before the script nothing is required and nothing stored.
    /// </summary>
    private async Task<string?> WhishNumberAsync(string? methodName, string? value, bool isRefund)
    {
        if (_sis is null) return null;
        var (number, problem) = BookingSisRules.NormalizeWhishNumber(value);
        if (problem is not null) throw new WorkflowException(400, problem);
        var whish = BookingSisRules.IsWhish(methodName);
        if (!whish && number is not null) throw new WorkflowException(400, BookingSisRules.WhishNumberOnlyWhish);
        if (!whish) return null;

        WhishNumberOwner? owner;
        try
        {
            owner = number is null ? null : await _sis.FindWhishNumberAsync(number, isRefund);
            if (number is null)
                await _sis.FindWhishNumberAsync("-", isRefund);      // asks only whether script 133 is there
        }
        catch (MissingScriptException)
        {
            return null;      // before script 133: as before (no number required, none stored)
        }
        if (number is null) throw new WorkflowException(400, BookingSisRules.WhishNumberRequired);
        if (owner is not null) throw new WorkflowException(409, BookingSisRules.WhishNumberTaken(owner));
        return number;
    }

    /// <summary>The trigger's unique index refused a number another payment recorded meanwhile (the race the check cannot see).</summary>
    private static bool IsWhishDuplicate(SqlException ex)
        => ex.Number is 2601 or 2627 || ex.Message.Contains("UX_PAYMENT_WHISH_Number", StringComparison.OrdinalIgnoreCase);

    private async Task<WorkflowException> WhishTakenAsync(string number, bool isRefund)
    {
        var owner = _sis is null ? null : await _sis.FindWhishNumberAsync(number, isRefund);
        return new WorkflowException(409, owner is not null
            ? BookingSisRules.WhishNumberTaken(owner)
            : "This Whish transaction number is already recorded on another payment.");
    }

    /// <summary>
    /// `method` may be a PaymentMethodId (a JSON number, or a numeric string) or a method name
    /// ("Cash", "Card", "Whish", "OMT" — case-insensitive); `paymentMethodId` is accepted as well.
    /// Only ACTIVE methods resolve: a retired method is not a way to give money back.
    /// </summary>
    private async Task<(PaymentMethod? Method, string ResolvedBy, string? Error)> ResolveMethodAsync(BookingRefundRequest request)
    {
        var methods = (await _rooms.GetPaymentMethodsAsync()).Where(m => m.IsActive).ToList();

        int? id = request.PaymentMethodId;
        string? name = null;

        if (request.Method is { } element)
        {
            switch (element.ValueKind)
            {
                case JsonValueKind.Number when element.TryGetInt32(out var number):
                    id = number;
                    break;
                case JsonValueKind.String:
                    var text = element.GetString()?.Trim();
                    if (int.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsed))
                        id = parsed;
                    else
                        name = text;
                    break;
                case JsonValueKind.Null:
                case JsonValueKind.Undefined:
                    break;
                default:
                    return (null, string.Empty, "method must be a payment method id or name.");
            }
        }

        if (id is { } wanted)
        {
            var byId = methods.FirstOrDefault(m => m.PaymentMethodId == wanted);
            return byId is null
                ? (null, string.Empty, $"Unknown payment method id {wanted}.")
                : (byId, "id", null);
        }

        if (!string.IsNullOrWhiteSpace(name))
        {
            var byName = methods.FirstOrDefault(m => string.Equals(m.Name, name, StringComparison.OrdinalIgnoreCase));
            return byName is null
                ? (null, string.Empty, $"Unknown payment method '{name}'. Active methods: {string.Join(", ", methods.Select(m => m.Name))}.")
                : (byName, "name", null);
        }

        return (null, string.Empty, "Say how the money went back: method is a payment method id or name.");
    }

    /// <summary>The receipt's footer is PAID or BALANCE DUE; a Cancelled or No-show booking is never "due" (QA3 BKG-8).</summary>
    public async Task<BookingReceipt> GetReceiptAsync(int bookingId)
    {
        var receipt = await _bookings.GetReceiptAsync(bookingId);
        if (receipt.Header is { } header)
            header.BalanceDue = BookingBalance.Owed(header.Status, header.BalanceDue);
        return receipt;
    }

    public Task<BlockCreated?> CreateBlockAsync(BlockCreateRequest request, int createdByUserId)
        => _bookings.CreateBlockAsync(request, createdByUserId);

    public Task DeleteBlockAsync(int blockId)
        => _bookings.DeleteBlockAsync(blockId);

    public Task<BookingReport> GetReportAsync(DateTime fromDate, DateTime toDate, string groupBy)
        => _bookings.GetReportAsync(fromDate, toDate, groupBy);
}
