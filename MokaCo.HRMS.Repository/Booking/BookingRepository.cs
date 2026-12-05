using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Booking;

/// <summary>
/// Dapper access to the bookings, entirely through the booking.usp_* procedures — no inline SQL.
///
/// THE PROCEDURES ARE THE RULES. Overlap, opening hours, lead times, person counts, deposit
/// arithmetic, status transitions, payment ceilings, refund ceilings: all of it is enforced in SQL,
/// inside the transaction that also writes the row. This class carries parameters in and result
/// sets out, and deliberately re-checks nothing.
/// </summary>
public class BookingRepository : IBookingRepository
{
    private readonly IDbConnectionFactory _factory;
    public BookingRepository(IDbConnectionFactory factory) => _factory = factory;

    public async Task<BookingCreated?> CreateAsync(BookingCreateRequest request, string source, int? createdByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingCreated>(
            "booking.usp_Booking_Create",
            new
            {
                request.RoomId,
                BookDate = request.BookDate.Date,
                request.StartTime,
                request.EndTime,
                request.Persons,
                request.GuestName,
                request.GuestPhone,
                request.GuestEmail,
                request.Note,
                AddonIds = JoinAddonIds(request.AddonIds),
                Source = source,
                CreatedByUserId = createdByUserId,
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// Source is 'Website' HERE, not taken from the body, so a caller cannot post 'Manual' and skip
    /// the lead-time rules; CreatedByUserId is null, so nothing is attributed to staff who never
    /// touched it. Price, deposit and status are computed by the procedure and never accepted.
    /// </summary>
    public async Task<BookingCreated?> CreateFromWebsiteAsync(PublicBookingRequest request)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingCreated>(
            "booking.usp_Booking_Create",
            new
            {
                RoomId = (int?)null,
                request.RoomCode,
                BookDate = request.Date.Date,
                StartTime = MinuteClock.StartTime(request.StartMin),
                EndTime = MinuteClock.EndTime(request.EndMin),
                request.Persons,
                GuestName = request.Name,
                GuestPhone = request.Phone,
                GuestEmail = request.Email,
                Note = request.Notes,
                AddonIds = JoinAddonIds(request.AddonIds),
                Source = "Website",
                CreatedByUserId = (int?)null,
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<BookingQuote?> QuoteAsync(PublicQuoteRequest request)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingQuote>(
            "booking.usp_Booking_Quote",
            new
            {
                request.RoomCode,
                RoomId = (int?)null,
                BookDate = request.Date.Date,
                request.StartMin,
                request.EndMin,
                AddonIds = JoinAddonIds(request.AddonIds),
                Source = "Website",
            },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>
    /// The same procedure as the website's quote, by room id and as STAFF (Source 'Manual': no
    /// lead-time window), so the New booking form shows what the booking will store (WEB-9). The end
    /// follows the manual create's rule: at or before the start is the next morning.
    /// </summary>
    public async Task<BookingQuote?> QuoteForStaffAsync(StaffQuoteRequest request)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingQuote>(
            "booking.usp_Booking_Quote",
            new
            {
                RoomCode = (string?)null,
                request.RoomId,
                BookDate = request.BookDate.Date,
                StartMin = (int)request.StartTime.TotalMinutes,
                EndMin = MinuteClock.EndMinOf(request.StartTime, request.EndTime),
                AddonIds = JoinAddonIds(request.AddonIds),
                Source = "Manual",
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<BookingRefDetail?> GetByRefAsync(string bookingRef)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "booking.usp_Booking_GetByRef",
            new { Ref = bookingRef },
            commandType: CommandType.StoredProcedure);

        return await ReadRefDetailAsync(multi);
    }

    public async Task<BookingHoldReleased?> ReleaseHoldAsync(string bookingRef)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingHoldReleased>(
            "booking.usp_Booking_ReleaseHold",
            new { Ref = bookingRef },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>@ReturnRows = 1 (SQL 80): one row per hold this call cancelled, so each can be announced on the hub.</summary>
    public async Task<IReadOnlyList<string>> ExpireHoldsAsync()
    {
        using var db = _factory.Create();
        var expired = await db.QueryAsync<(int BookingId, string? BookingRef)>(
            "booking.usp_Booking_ExpireHolds",
            new { ReturnRows = true },
            commandType: CommandType.StoredProcedure);
        return expired.Where(row => !string.IsNullOrEmpty(row.BookingRef)).Select(row => row.BookingRef!).ToList();
    }

    /// <summary>The procedure ends with EXEC usp_Booking_GetByRef, so the same two result sets come back and are read the same way.</summary>
    public async Task<BookingRefDetail?> CancelByGuestAsync(string bookingRef, string phone)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "booking.usp_Booking_CancelByGuest",
            new { Ref = bookingRef, Phone = phone },
            commandType: CommandType.StoredProcedure);

        return await ReadRefDetailAsync(multi);
    }

    private static async Task<BookingRefDetail?> ReadRefDetailAsync(SqlMapper.GridReader multi)
    {
        var booking = await multi.ReadFirstOrDefaultAsync<BookingRefDetail>();
        if (booking is null)
            return null;

        booking.Addons = (await multi.ReadAsync<BookingRefAddon>()).ToList();
        return booking;
    }

    public async Task<BookingRange> GetForRangeAsync(DateTime fromDate, DateTime toDate, int? roomId, string? status)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "booking.usp_Booking_GetForRange",
            new
            {
                FromDate = fromDate.Date,
                ToDate = toDate.Date,
                RoomId = roomId,
                Status = status,
            },
            commandType: CommandType.StoredProcedure);

        return new BookingRange
        {
            Bookings = (await multi.ReadAsync<BookingRow>()).ToList(),
            Blocks = (await multi.ReadAsync<BookingBlock>()).ToList(),
        };
    }

    public async Task<BookingStatusChanged?> SetStatusAsync(int bookingId, string newStatus, int actedByUserId, string? note, string cancelledBy)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BookingStatusChanged>(
            "booking.usp_Booking_SetStatus",
            new
            {
                BookingId = bookingId,
                NewStatus = newStatus,
                ActedByUserId = actedByUserId,
                Reason = note,
                CancelledBy = cancelledBy,
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<PaymentAdded?> AddPaymentAsync(int bookingId, BookingPaymentRequest request, int receivedByUserId)
    {
        using var db = _factory.Create();
        return await WithWhishNumberAsync(db, request.WhishTransactionNo, receivedByUserId, () => db.QuerySingleOrDefaultAsync<PaymentAdded>(
            "booking.usp_Payment_Add",
            new
            {
                BookingId = bookingId,
                request.PaymentMethodId,
                request.Amount,
                request.Reference,
                ReceivedByUserId = receivedByUserId,
            },
            commandType: CommandType.StoredProcedure), added => added?.PaymentId);
    }

    public async Task<RefundAdded?> AddRefundAsync(int bookingId, decimal amount, int paymentMethodId, string? reference, int receivedByUserId,
        string? whishTransactionNo = null)
    {
        using var db = _factory.Create();
        return await WithWhishNumberAsync(db, whishTransactionNo, receivedByUserId, () => db.QuerySingleOrDefaultAsync<RefundAdded>(
            "booking.usp_Refund_Add",
            new
            {
                BookingId = bookingId,
                Amount = amount,
                PaymentMethodId = paymentMethodId,
                Reference = reference,
                ReceivedByUserId = receivedByUserId,
            },
            commandType: CommandType.StoredProcedure), added => added?.PaymentId);
    }

    /// <summary>The session key script 133's trigger booking.trg_BOOKING_PAYMENT_WhishNo reads.</summary>
    public const string WhishNumberKey = "WhishTransactionNo";

    /// <summary>
    /// THE WHISH NUMBER GOES WITH THE PAYMENT, IN ITS OWN TRANSACTION (script 133). The live usp_Payment_Add / usp_Refund_Add
    /// are not changed, so the number is put on the session of the SAME open connection (SessionCaller) before the call,
    /// and the trigger copies it onto the one payment row the call inserts; it is written NULL again afterwards. A
    /// duplicate number makes the trigger's unique index refuse the payment as a whole (the service answers 409). Then,
    /// as a fallback that should never be needed, booking.usp_WhishNumber_Set writes the number if the trigger did not
    /// (it never replaces one). Without a number nothing is put on the session: the call is exactly as before.
    /// </summary>
    private static async Task<T> WithWhishNumberAsync<T>(IDbConnection db, string? whishNumber, int userId, Func<Task<T>> call, Func<T, int?> paymentIdOf)
    {
        if (string.IsNullOrWhiteSpace(whishNumber))
            return await call();

        await SessionCaller.SetValueAsync(db, WhishNumberKey, whishNumber);
        T result;
        try
        {
            result = await call();
        }
        finally
        {
            try
            {
                await SessionCaller.SetValueAsync<string?>(db, WhishNumberKey, null);
            }
            catch (Exception)
            {
                // a broken connection is discarded by the pool (and a reused one is reset): nothing carries over
            }
        }

        if (paymentIdOf(result) is { } paymentId)
        {
            try
            {
                await db.ExecuteAsync("booking.usp_WhishNumber_Set", new { PaymentId = paymentId, TransactionNo = whishNumber, UserId = userId },
                    commandType: CommandType.StoredProcedure);
            }
            catch (Exception)
            {
                // the trigger stored it in the payment's transaction; this second write is only a fallback
            }
        }
        return result;
    }

    /// <summary>ReadFirstOrDefault on the header, so an unknown booking id comes back as a receipt with no header rather than throwing.</summary>
    public async Task<BookingReceipt> GetReceiptAsync(int bookingId)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "booking.usp_Booking_GetReceipt",
            new { BookingId = bookingId },
            commandType: CommandType.StoredProcedure);

        return new BookingReceipt
        {
            Header = await multi.ReadFirstOrDefaultAsync<ReceiptHeader>(),
            Addons = (await multi.ReadAsync<ReceiptAddon>()).ToList(),
            Payments = (await multi.ReadAsync<ReceiptPayment>()).ToList(),
        };
    }

    /// <summary>
    /// booking.usp_Block_Add (docs/104, QA3 BKG-2), not the base usp_Block_Create: an end at or before
    /// the start is the next morning (up to 06:00), and live bookings are checked in absolute time,
    /// across midnight. Same parameters, same answer (BlockId).
    /// </summary>
    public async Task<BlockCreated?> CreateBlockAsync(BlockCreateRequest request, int createdByUserId)
    {
        using var db = _factory.Create();
        return await db.QuerySingleOrDefaultAsync<BlockCreated>(
            "booking.usp_Block_Add",
            new
            {
                request.RoomId,
                BlockDate = request.BlockDate.Date,
                request.StartTime,
                request.EndTime,
                request.Reason,
                CreatedByUserId = createdByUserId,
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task DeleteBlockAsync(int blockId)
    {
        using var db = _factory.Create();
        await db.ExecuteAsync(
            "booking.usp_Block_Delete",
            new { BlockId = blockId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<BookingReport> GetReportAsync(DateTime fromDate, DateTime toDate, string groupBy)
    {
        using var db = _factory.Create();
        using var multi = await db.QueryMultipleAsync(
            "booking.usp_Report_Bookings",
            new
            {
                FromDate = fromDate.Date,
                ToDate = toDate.Date,
                GroupBy = groupBy,
            },
            commandType: CommandType.StoredProcedure);

        return new BookingReport
        {
            Buckets = (await multi.ReadAsync<BookingReportBucket>()).ToList(),
            Rooms = (await multi.ReadAsync<BookingReportRoom>()).ToList(),
        };
    }

    /// <summary>
    /// The booking mail's own sender, SMTP account and template for the outbox rows the e-mail worker has
    /// just claimed (core.usp_Email_GetBookingSenders, docs/104 — QA3 BKG-7). Rows that are not booking
    /// mail are not returned.
    /// </summary>
    public async Task<IReadOnlyList<BookingMailSender>> GetMailSendersAsync(IReadOnlyCollection<int> emailIds)
    {
        if (emailIds.Count == 0)
            return [];

        using var db = _factory.Create();
        var rows = await db.QueryAsync<BookingMailSender>(
            "core.usp_Email_GetBookingSenders",
            new { EmailIds = string.Join(',', emailIds.Distinct()) },
            commandType: CommandType.StoredProcedure);
        return rows.ToList();
    }

    /// <summary>The list-to-string join the procedure's STRING_SPLIT needs. EMPTY BECOMES NULL — null is what "no add-ons" means to the procedure.</summary>
    private static string? JoinAddonIds(List<int>? addonIds)
        => addonIds is null || addonIds.Count == 0
            ? null
            : string.Join(',', addonIds.Distinct());
}
