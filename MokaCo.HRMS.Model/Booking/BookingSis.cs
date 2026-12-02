namespace MokaCo.HRMS.Model.Booking;

/* ---- BOOKINGS TO SIS (script 133): what the procedures sis.usp_Bookings_* answer, and what the pages send ---------------- */

/// <summary>sis.usp_Bookings_Get, first result set: the booking, its room's branch, the bookings settings and its SIS row.</summary>
public sealed class BookingSisRow
{
    public int BookingId { get; set; }
    public string? BookingRef { get; set; }
    public string BookingStatus { get; set; } = string.Empty;
    public string? Source { get; set; }
    public int RoomId { get; set; }
    public string? RoomCode { get; set; }
    public string? RoomName { get; set; }
    public DateTime BookDate { get; set; }
    public int StartMin { get; set; }
    public int EndMin { get; set; }
    public int Persons { get; set; }
    public string? GuestName { get; set; }
    public string? GuestPhone { get; set; }
    public decimal TotalAmount { get; set; }
    public string CurrencyCode { get; set; } = "USD";
    public DateTime CreatedUtc { get; set; }
    public DateTime? PaidConfirmedUtc { get; set; }
    public DateTime? DecidedUtc { get; set; }
    public string? CancelReason { get; set; }
    public string? CancelledBy { get; set; }

    public int? RoomBranchId { get; set; }
    public string? RoomBranchName { get; set; }

    public bool BookingsOn { get; set; }
    public DateTime? BookingsFromDate { get; set; }
    public int? BookingsBranchId { get; set; }
    public string? BookingsBranchName { get; set; }

    /// <summary>The booking has a row in booking.SIS_BOOKING (the worker saw it confirmed).</summary>
    public bool HasRow { get; set; }
    /// <summary>Waiting | Sending | Posted | Refused | NotAvailable | Skipped; null without a row.</summary>
    public string? State { get; set; }
    public string? HeldReason { get; set; }
    public DateTime? ConfirmedUtc { get; set; }
    public int? ImportPaymentId { get; set; }
    public bool ImportFrozen { get; set; }
    public bool MaybeInSis { get; set; }
    public int? SisInvoiceId { get; set; }
    public string? SisInvoiceNumber { get; set; }
    public string? LastMessage { get; set; }
    public int? LastSendId { get; set; }
    public int Attempts { get; set; }
    public DateTime? RetryAfterUtc { get; set; }
    public DateTime? ClaimedUtc { get; set; }
    public DateTime? LastTriedUtc { get; set; }
    public DateTime? PostedUtc { get; set; }
    /// <summary>NULL | Waiting | Sending | Done | Refused.</summary>
    public string? CancelState { get; set; }
    public string? CancelMessage { get; set; }
    public DateTime? CancelRetryAfterUtc { get; set; }
    public DateTime? CancelClaimedUtc { get; set; }
    public DateTime? CancelledInSisUtc { get; set; }
}

/// <summary>sis.usp_Bookings_Get, second result set: one payment line (refunds too) with its Whish number and its SIS row.</summary>
public sealed class BookingSisPaymentRow
{
    public int PaymentId { get; set; }
    public decimal Amount { get; set; }
    public bool IsRefund { get; set; }
    public int PaymentMethodId { get; set; }
    public string? MethodName { get; set; }
    public bool IsOnline { get; set; }
    public string? Reference { get; set; }
    public DateTime PaidUtc { get; set; }
    public string? CurrencyCode { get; set; }
    public string? GatewayOrderId { get; set; }
    /// <summary>A counter number (booking.PAYMENT_WHISH), or an online Whish payment's order id; null otherwise.</summary>
    public string? WhishTransactionNo { get; set; }
    /// <summary>The SIS payment method name saved for its method; null = the default.</summary>
    public string? SisPaymentName { get; set; }

    /// <summary>Waiting | Sending | WithInvoice | Posted | Refused | Lost | Skipped; null = no row (a refund, or not seen yet).</summary>
    public string? SisState { get; set; }
    public string? SisPaymentNumber { get; set; }
    public string? SisMessage { get; set; }
    public int? SisLastSendId { get; set; }
    public int SisAttempts { get; set; }
    public DateTime? SisLastTriedUtc { get; set; }
    public DateTime? SisPostedUtc { get; set; }
    public DateTime? SisClaimedUtc { get; set; }
}

public sealed record BookingSisStore(BookingSisRow? Booking, IReadOnlyList<BookingSisPaymentRow> Payments);

/// <summary>sis.usp_Bookings_GetSettings, first result set.</summary>
public sealed class BookingSisSettingsRow
{
    public bool BookingsOn { get; set; }
    public DateTime? BookingsFromDate { get; set; }
    public int? BookingsBranchId { get; set; }
    public string? BookingsBranchName { get; set; }
    public DateTime? BookingsChangedAtUtc { get; set; }
    public string? BookingsChangedBy { get; set; }
}

public sealed class BookingSisRoomRow
{
    public int RoomId { get; set; }
    public string? Code { get; set; }
    public string? Name { get; set; }
    public bool IsActive { get; set; }
    public int? BranchId { get; set; }
    public string? BranchName { get; set; }
}

public sealed class BookingSisMethodRow
{
    public int PaymentMethodId { get; set; }
    public string Name { get; set; } = string.Empty;
    public bool IsOnline { get; set; }
    public bool IsActive { get; set; }
    /// <summary>The saved SIS name; null = the default.</summary>
    public string? SisPaymentName { get; set; }
}

public sealed class BookingSisCountsRow
{
    public int? Posted { get; set; }
    public int? Waiting { get; set; }
    public int? NotReady { get; set; }
    public int? Refused { get; set; }
    public int? NotAvailable { get; set; }
    public int? Attention { get; set; }
}

public sealed record BookingSisSettingsStore(BookingSisSettingsRow Settings, IReadOnlyList<BookingSisRoomRow> Rooms,
    IReadOnlyList<BookingSisMethodRow> Methods, BookingSisCountsRow Counts);

/// <summary>booking.usp_WhishNumber_Find: the payment that already carries a Whish number.</summary>
public sealed class WhishNumberOwner
{
    public int PaymentId { get; set; }
    public int BookingId { get; set; }
    public string? BookingRef { get; set; }
    public decimal Amount { get; set; }
    public bool IsRefund { get; set; }
    public DateTime PaidUtc { get; set; }
    public string? CurrencyCode { get; set; }
}

/* ---- requests ------------------------------------------------------------------------------------------------------ */

/// <summary>PUT /api/sis/bookings: the whole bookings card of Settings > SIS link.</summary>
public sealed class BookingSisSettingsRequest
{
    public bool On { get; set; }
    /// <summary>"Bookings belong to": the HRMS branch of a booking whose room has none.</summary>
    public int? DefaultBranchId { get; set; }
    public List<BookingSisRoomItem> Rooms { get; set; } = [];
    public List<BookingSisMethodItem> PaymentMethods { get; set; } = [];
}

public sealed class BookingSisRoomItem
{
    public int RoomId { get; set; }
    public int? BranchId { get; set; }
}

public sealed class BookingSisMethodItem
{
    public int PaymentMethodId { get; set; }
    /// <summary>Blank or null = the default (the same name; Card (MPGS) -> Card).</summary>
    public string? SisName { get; set; }
}

/// <summary>POST /api/bookings/{id}/sis/send.</summary>
public sealed class BookingSisSendRequest
{
    /// <summary>The person checked in SIS that a payment whose answer was lost is not there (needed to send it again).</summary>
    public bool CheckedInSis { get; set; }
}
