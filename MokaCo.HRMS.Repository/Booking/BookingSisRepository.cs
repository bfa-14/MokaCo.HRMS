using System.Data;
using Dapper;
using MokaCo.HRMS.Model.Booking;
using MokaCo.HRMS.Repository.Common;

namespace MokaCo.HRMS.Repository.Booking;

/// <summary>
/// BOOKINGS TO SIS (script 133), through its procedures only: the worker's look at the data (sync, due), one booking's SIS
/// state, the claims and outcomes of each send (the invoice, a payment, the cancel), "Send again", the bookings part of
/// Settings > SIS link, and the Whish numbers already recorded. Every call throws <see cref="MissingScriptException"/>
/// while the script is not applied, so a caller can carry on as before it.
/// </summary>
public interface IBookingSisRepository
{
    /// <summary>sis.usp_Bookings_Sync: new rows for bookings now confirmed, their payments, cancelled ones skipped, cancels to send.</summary>
    Task SyncAsync();
    Task<IReadOnlyList<int>> GetDueAsync(int take);
    Task<BookingSisStore> GetAsync(int bookingId);

    /// <param name="part">import | pay | cancel</param>
    Task<(bool Claimed, int? ImportPaymentId)> ClaimAsync(int bookingId, string part, int? paymentId = null);

    /// <param name="outcome">Posted | Lost | Refused | NotAvailable | Held | Skipped</param>
    /// <param name="importPaymentState">WithInvoice | Lost: the payment that went with the invoice (Posted only).</param>
    Task FinishImportAsync(int bookingId, string outcome, string? message, int? sisInvoiceId, string? sisInvoiceNumber, int? sendId,
        int? retryAfterSeconds, bool realSent, string? importPaymentState = null, string? importPaymentMessage = null);

    /// <param name="outcome">Posted | Lost | Refused | Held</param>
    Task FinishPaymentAsync(int paymentId, string outcome, string? message, string? sisPaymentNumber, int? sendId, bool realSent);

    /// <param name="outcome">Done | Lost | Refused | Held</param>
    Task FinishCancelAsync(int bookingId, string outcome, string? message, int? sendId, int? retryAfterSeconds);

    Task SendAgainAsync(int bookingId, bool checkedInSis);
    Task MarkNotAvailableAsync(string message, int retryAfterSeconds);

    Task<BookingSisSettingsStore> GetSettingsAsync();
    /// <param name="roomsJson">[{ roomId, branchId }]</param>
    /// <param name="methodsJson">[{ paymentMethodId, sisName }]</param>
    Task SaveSettingsAsync(bool on, int? branchId, string roomsJson, string methodsJson, int? userId);

    /// <summary>The payment (or refund) that already carries this Whish number; null when none.</summary>
    Task<WhishNumberOwner?> FindWhishNumberAsync(string transactionNo, bool isRefund);
}

public sealed class BookingSisRepository(IDbConnectionFactory factory) : IBookingSisRepository
{
    private const string Script = Scripts.SisSends133;

    public Task SyncAsync()
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_Sync", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_Sync", commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task<IReadOnlyList<int>> GetDueAsync(int take)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_GetDue", async () =>
        {
            using var db = factory.Create();
            var rows = await db.QueryAsync<int>("sis.usp_Bookings_GetDue", new { Take = take }, commandType: CommandType.StoredProcedure);
            return (IReadOnlyList<int>)rows.ToList();
        });

    public Task<BookingSisStore> GetAsync(int bookingId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_Get", async () =>
        {
            using var db = factory.Create();
            using var sets = await db.QueryMultipleAsync("sis.usp_Bookings_Get", new { BookingId = bookingId }, commandType: CommandType.StoredProcedure);
            var booking = await sets.ReadSingleOrDefaultAsync<BookingSisRow>();
            var payments = (await sets.ReadAsync<BookingSisPaymentRow>()).ToList();
            return new BookingSisStore(booking, payments);
        });

    public Task<(bool Claimed, int? ImportPaymentId)> ClaimAsync(int bookingId, string part, int? paymentId = null)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_Claim", async () =>
        {
            using var db = factory.Create();
            var args = new DynamicParameters(new { BookingId = bookingId, Part = part, PaymentId = paymentId });
            args.Add("Claimed", dbType: DbType.Boolean, direction: ParameterDirection.Output);
            args.Add("ImportPaymentId", dbType: DbType.Int32, direction: ParameterDirection.Output);
            await db.ExecuteAsync("sis.usp_Bookings_Claim", args, commandType: CommandType.StoredProcedure);
            return (args.Get<bool?>("Claimed") ?? false, args.Get<int?>("ImportPaymentId"));
        });

    public Task FinishImportAsync(int bookingId, string outcome, string? message, int? sisInvoiceId, string? sisInvoiceNumber, int? sendId,
        int? retryAfterSeconds, bool realSent, string? importPaymentState = null, string? importPaymentMessage = null)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_FinishImport", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_FinishImport", new
            {
                BookingId = bookingId, Outcome = outcome, Message = Cut(message, 2000), SisInvoiceId = sisInvoiceId,
                SisInvoiceNumber = Cut(sisInvoiceNumber, 50), SendId = sendId, RetryAfterSeconds = retryAfterSeconds, RealSent = realSent,
                ImportPaymentState = importPaymentState, ImportPaymentMessage = Cut(importPaymentMessage, 2000),
            }, commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task FinishPaymentAsync(int paymentId, string outcome, string? message, string? sisPaymentNumber, int? sendId, bool realSent)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_FinishPayment", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_FinishPayment", new
            {
                PaymentId = paymentId, Outcome = outcome, Message = Cut(message, 2000), SisPaymentNumber = Cut(sisPaymentNumber, 50),
                SendId = sendId, RealSent = realSent,
            }, commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task FinishCancelAsync(int bookingId, string outcome, string? message, int? sendId, int? retryAfterSeconds)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_FinishCancel", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_FinishCancel", new
            {
                BookingId = bookingId, Outcome = outcome, Message = Cut(message, 2000), SendId = sendId, RetryAfterSeconds = retryAfterSeconds,
            }, commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task SendAgainAsync(int bookingId, bool checkedInSis)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_SendAgain", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_SendAgain", new { BookingId = bookingId, CheckedInSis = checkedInSis },
                commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task MarkNotAvailableAsync(string message, int retryAfterSeconds)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_MarkNotAvailable", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_MarkNotAvailable", new { Message = Cut(message, 2000), RetryAfterSeconds = retryAfterSeconds },
                commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task<BookingSisSettingsStore> GetSettingsAsync()
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_GetSettings", async () =>
        {
            using var db = factory.Create();
            using var sets = await db.QueryMultipleAsync("sis.usp_Bookings_GetSettings", commandType: CommandType.StoredProcedure);
            var settings = await sets.ReadSingleOrDefaultAsync<BookingSisSettingsRow>() ?? new BookingSisSettingsRow();
            var rooms = (await sets.ReadAsync<BookingSisRoomRow>()).ToList();
            var methods = (await sets.ReadAsync<BookingSisMethodRow>()).ToList();
            var counts = await sets.ReadSingleOrDefaultAsync<BookingSisCountsRow>() ?? new BookingSisCountsRow();
            return new BookingSisSettingsStore(settings, rooms, methods, counts);
        });

    public Task SaveSettingsAsync(bool on, int? branchId, string roomsJson, string methodsJson, int? userId)
        => MissingScriptException.GuardAsync(Script, "sis.usp_Bookings_SaveSettings", async () =>
        {
            using var db = factory.Create();
            await db.ExecuteAsync("sis.usp_Bookings_SaveSettings", new
            {
                On = on, BranchId = branchId, RoomsJson = roomsJson, MethodsJson = methodsJson, UserId = userId,
            }, commandType: CommandType.StoredProcedure);
            return true;
        });

    public Task<WhishNumberOwner?> FindWhishNumberAsync(string transactionNo, bool isRefund)
        => MissingScriptException.GuardAsync(Script, "booking.usp_WhishNumber_Find", async () =>
        {
            using var db = factory.Create();
            return await db.QuerySingleOrDefaultAsync<WhishNumberOwner>("booking.usp_WhishNumber_Find",
                new { TransactionNo = Cut(transactionNo, 50), IsRefund = isRefund }, commandType: CommandType.StoredProcedure);
        });

    private static string? Cut(string? value, int max) => value is null || value.Length <= max ? value : value[..max];
}
