/* ============================================================================
   tests/qa3/booking/02_sis_bookings.sql - script 133, bookings to SIS and the Whish number
   (docs/133_sis_sends_branches_bookings.sql, sections 9-10).

     whish_trigger      booking.trg_BOOKING_PAYMENT_WhishNo copies the number the API puts on the session onto the ONE payment
                        row a call inserts (payment or refund, with who took it); without the session key, or for a statement
                        inserting two rows, it writes nothing; a refund may carry the number of a payment (counted apart);
                        booking.usp_WhishNumber_Find finds a counter number and an online Whish payment's order id
                        (GatewayOrderId), payments and refunds apart; booking.usp_WhishNumber_Set writes a missing number once
     whish_duplicate    the same number on a second payment is refused by the unique index inside the payment's own
                        statement: the payment is not recorded either
     sync_rules         sis.usp_Bookings_Sync: nothing while "Send bookings to SIS" is off; a booking created from the first
                        day and Confirmed (or a no-show known to have been confirmed: a staff booking, or its online payment)
                        gets its row (Waiting, confirmed at its online payment), a Pending one, a website no-show never
                        confirmed, one created the day before, and one cancelled before it was seen get none; payments get rows, refunds
                        not; a waiting booking cancelled since is Skipped with its payments; a posted one cancelled since
                        gets its cancel (Waiting); a lost import (MaybeInSis) is never skipped
     due_and_claim      sis.usp_Bookings_GetDue waits two minutes after a row is first seen; the invoice's claim chooses the
                        first waiting payment ONCE; a second claim is refused; Lost keeps the choice and waits 3 minutes;
                        Posted marks the payment WithInvoice; a refusal with nothing possibly in SIS lets the choice go;
                        Posted without the chosen payment in the row leaves it Waiting for /pay
     pay_and_cancel     a payment is claimed only once its invoice is posted; the cancel waits for the payments being sent;
                        a payment's send that stopped half-way becomes Lost (never sent again by itself); a lost cancel waits
                        3 minutes; Done
     send_again         sis.usp_Bookings_SendAgain puts back what waits for a person (a refused invoice, refused payments, a
                        refused cancel; a lost payment only when checked in SIS, and then the invoice's own payment goes
                        through /pay); sis.usp_Bookings_MarkNotAvailable makes the
                        other waiting invoices wait the hour (not one held by an HRMS problem, not one after a lost answer)
     summary            sis.usp_Summary_Get's bookings: the states that wait (the invoice, PaymentRefused, PaymentLost,
                        CancelRefused), never a booking made before the first day, never one fully posted
     settings           sis.usp_Bookings_SaveSettings: the first day is set when first switched on and kept afterwards; rooms'
                        branches and payment names saved and cleared; sis.usp_Bookings_GetSettings reads them; refusals last

   Needs script 133. Each phase is one transaction, rolled back; it prints 'ok <phase>' or raises 'FAIL ...'.
   sqlcmd -I -b -d <dev database> -i tests/qa3/booking/02_sis_bookings.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
GO

/* ---------------------------------------------------------------- whish_trigger */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM), @U INT = (SELECT MIN(UserId) FROM security.[USER]);
DECLARE @Whish INT = (SELECT PaymentMethodId FROM booking.PAYMENT_METHOD WHERE Name = N'Whish');
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @B INT, @P1 INT, @P2 INT, @R1 INT, @P3 INT;
DECLARE @found TABLE (PaymentId INT, BookingId INT, BookingRef VARCHAR(12), Amount DECIMAL(10,2), IsRefund BIT, PaidUtc DATETIME2, CurrencyCode CHAR(3));

BEGIN TRAN;
BEGIN TRY
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-20', '18:00', '20:00', 2, N'QA3 Guest', '70000001', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3W0001');
    SET @B = SCOPE_IDENTITY();

    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = N'  QA3-77001 ';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, ReceivedByUserId, IsRefund) VALUES (@B, @Whish, 30, SYSUTCDATETIME(), @U, 0);
    SET @P1 = SCOPE_IDENTITY();
    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = NULL;
    IF NOT EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH WHERE PaymentId = @P1 AND TransactionNo = 'QA3-77001' AND IsRefund = 0 AND ISNULL(ByUserId, -1) = ISNULL(@U, -1))
        SET @fail = CONCAT(@fail, ' the session number was not copied onto the payment;');

    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 10, SYSUTCDATETIME(), 0);
    SET @P2 = SCOPE_IDENTITY();
    IF EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH WHERE PaymentId = @P2)
        SET @fail = CONCAT(@fail, ' a payment without the session key got a number;');

    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = N'QA3-77002';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund)
    VALUES (@B, @Cash, 1, SYSUTCDATETIME(), 0), (@B, @Cash, 1, SYSUTCDATETIME(), 0);
    IF EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH WHERE TransactionNo = 'QA3-77002')
        SET @fail = CONCAT(@fail, ' a statement inserting two rows got the number;');

    -- a refund may carry the number of the payment it gives back
    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = N'QA3-77001';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Whish, -30, SYSUTCDATETIME(), 1);
    SET @R1 = SCOPE_IDENTITY();
    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = NULL;
    IF NOT EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH WHERE PaymentId = @R1 AND TransactionNo = 'QA3-77001' AND IsRefund = 1)
        SET @fail = CONCAT(@fail, ' a refund could not carry its payment''s number;');

    -- an online Whish payment: its number is its order id
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund, GatewayOrderId, GatewayTransactionId)
    VALUES (@B, @Whish, 5, SYSUTCDATETIME(), 0, 'MC-QA3W0001-A1', 'MC-QA3W0001-A1');
    SET @P3 = SCOPE_IDENTITY();

    INSERT INTO @found EXEC booking.usp_WhishNumber_Find @TransactionNo = 'qa3-77001 ', @IsRefund = 0;
    INSERT INTO @found EXEC booking.usp_WhishNumber_Find @TransactionNo = 'MC-QA3W0001-A1', @IsRefund = 0;
    INSERT INTO @found EXEC booking.usp_WhishNumber_Find @TransactionNo = 'QA3-77001', @IsRefund = 1;
    INSERT INTO @found EXEC booking.usp_WhishNumber_Find @TransactionNo = 'QA3-NONE', @IsRefund = 0;
    IF (SELECT COUNT(*) FROM @found) <> 3
       OR NOT EXISTS (SELECT 1 FROM @found WHERE PaymentId = @P1 AND BookingRef = 'MC-QA3W0001' AND IsRefund = 0)
       OR NOT EXISTS (SELECT 1 FROM @found WHERE PaymentId = @P3)
       OR NOT EXISTS (SELECT 1 FROM @found WHERE PaymentId = @R1 AND IsRefund = 1)
        SET @fail = CONCAT(@fail, ' usp_WhishNumber_Find does not find the counter number, the online order id and the refund apart;');

    EXEC booking.usp_WhishNumber_Set @PaymentId = @P2, @TransactionNo = ' QA3-77003 ', @UserId = @U;
    EXEC booking.usp_WhishNumber_Set @PaymentId = @P2, @TransactionNo = 'QA3-OTHER', @UserId = @U;
    IF NOT EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH WHERE PaymentId = @P2 AND TransactionNo = 'QA3-77003')
        SET @fail = CONCAT(@fail, ' usp_WhishNumber_Set did not write the missing number once;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = NULL;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings whish_trigger:%s', 16, 1, @fail);
ELSE PRINT 'ok whish_trigger';
GO

/* ---------------------------------------------------------------- whish_duplicate */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM), @err INT = NULL, @msg NVARCHAR(2048);
DECLARE @Whish INT = (SELECT PaymentMethodId FROM booking.PAYMENT_METHOD WHERE Name = N'Whish');
DECLARE @B INT, @Before INT;

BEGIN TRAN;
BEGIN TRY
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-21', '18:00', '20:00', 2, N'QA3 Guest', '70000002', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3W0002');
    SET @B = SCOPE_IDENTITY();
    EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = N'QA3-88001';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Whish, 30, SYSUTCDATETIME(), 0);
    SET @Before = (SELECT COUNT(*) FROM booking.BOOKING_PAYMENT WHERE BookingId = @B);
    -- the refusal comes last: an error raised by a trigger dooms the caller's transaction
    BEGIN TRY
        INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Whish, 20, SYSUTCDATETIME(), 0);
    END TRY
    BEGIN CATCH
        SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE();
    END CATCH
    IF ISNULL(@err, 0) NOT IN (2601, 2627) OR CHARINDEX('UX_PAYMENT_WHISH_Number', @msg) = 0
        SET @fail = CONCAT(@fail, ' a second payment with the same number was not refused by the unique index (', @err, ');');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
EXEC sys.sp_set_session_context @key = N'WhishTransactionNo', @value = NULL;
IF NOT EXISTS (SELECT 1 FROM booking.BOOKING WHERE BookingRef = 'MC-QA3W0002') AND @fail IS NULL AND @Before = 1
    PRINT 'ok whish_duplicate';
ELSE IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings whish_duplicate:%s', 16, 1, @fail);
ELSE RAISERROR('FAIL 02_sis_bookings whish_duplicate: the first payment was not recorded, or the test booking stayed', 16, 1);
GO

/* ---------------------------------------------------------------- sync_rules */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM);
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @A INT, @Pend INT, @Old INT, @Canc INT, @NoShow INT, @NoShowW INT, @NoShowP INT, @W INT, @Post INT, @Lost INT, @PA INT, @RA INT, @PW INT;

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = 0, BookingsFromDate = @Today WHERE SettingsId = 1;
    DELETE FROM booking.SIS_BOOKING_PAYMENT; DELETE FROM booking.SIS_BOOKING;

    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef, PaidConfirmedUtc)
    VALUES (@Room, '2026-12-22', '18:00', '20:00', 2, N'QA3 A', '70000011', 100, 30, 'USD', 'Confirmed', 'Website', SYSUTCDATETIME(), 'MC-QA3S0001', DATEADD(MINUTE, 1, SYSUTCDATETIME()));
    SET @A = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-22', '08:00', '09:00', 2, N'QA3 Pending', '70000012', 50, 15, 'USD', 'Pending', 'Website', SYSUTCDATETIME(), 'MC-QA3S0002');
    SET @Pend = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-23', '08:00', '09:00', 2, N'QA3 Old', '70000013', 50, 15, 'USD', 'Confirmed', 'Manual', DATEADD(DAY, -2, SYSUTCDATETIME()), 'MC-QA3S0003');
    SET @Old = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-23', '10:00', '11:00', 2, N'QA3 Cancelled', '70000014', 50, 15, 'USD', 'Cancelled', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0004');
    SET @Canc = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-23', '12:00', '13:00', 2, N'QA3 NoShow', '70000015', 50, 15, 'USD', 'NoShow', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0005');
    SET @NoShow = SCOPE_IDENTITY();
    -- review E-1: a website booking marked no-show while still Pending (never confirmed), and one its online payment confirmed
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-23', '14:00', '15:00', 2, N'QA3 NoShow W', '70000025', 40, 15, 'USD', 'NoShow', 'Website', SYSUTCDATETIME(), 'MC-QA3S0015');
    SET @NoShowW = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef, PaidConfirmedUtc)
    VALUES (@Room, '2026-12-23', '16:00', '17:00', 2, N'QA3 NoShow P', '70000026', 40, 15, 'USD', 'NoShow', 'Website', SYSUTCDATETIME(), 'MC-QA3S0016', SYSUTCDATETIME());
    SET @NoShowP = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@A, @Cash, 30, SYSUTCDATETIME(), 0);
    SET @PA = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@A, @Cash, -5, SYSUTCDATETIME(), 1);
    SET @RA = SCOPE_IDENTITY();

    EXEC sis.usp_Bookings_Sync;            -- off: nothing
    IF EXISTS (SELECT 1 FROM booking.SIS_BOOKING) SET @fail = CONCAT(@fail, ' rows were made while "Send bookings to SIS" is off;');

    UPDATE sis.SETTINGS SET BookingsOn = 1 WHERE SettingsId = 1;
    EXEC sis.usp_Bookings_Sync;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING sb JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
                   WHERE sb.BookingId = @A AND sb.[State] = 'Waiting' AND sb.BookingRef = 'MC-QA3S0001' AND sb.ConfirmedUtc = CAST(b.PaidConfirmedUtc AS DATETIME2(3)))
        SET @fail = CONCAT(@fail, ' the confirmed booking has no Waiting row confirmed at its online payment;');
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @NoShow AND [State] = 'Waiting')
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @NoShowP AND [State] = 'Waiting')
        SET @fail = CONCAT(@fail, ' a no-show known to have been confirmed (a staff booking, or one its online payment confirmed) has no row;');
    IF EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @NoShowW)
        SET @fail = CONCAT(@fail, ' a website booking marked no-show while still Pending (never confirmed) got a row;');
    IF EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId IN (@Pend, @Old, @Canc))
        SET @fail = CONCAT(@fail, ' a pending booking, one made before the first day or one cancelled before it was seen got a row;');
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @PA AND [State] = 'Waiting' AND BookingId = @A)
       OR EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @RA)
        SET @fail = CONCAT(@fail, ' the payment has no row, or the refund has one;');

    -- a waiting booking cancelled since: Skipped with its payments; a lost import is never skipped; a posted one gets its cancel
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-24', '08:00', '09:00', 2, N'QA3 W', '70000016', 50, 15, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0006'),
           (@Room, '2026-12-24', '10:00', '11:00', 2, N'QA3 Post', '70000017', 50, 15, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0007'),
           (@Room, '2026-12-24', '12:00', '13:00', 2, N'QA3 Lost', '70000018', 50, 15, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0008');
    SELECT @W = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3S0006';
    SELECT @Post = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3S0007';
    SELECT @Lost = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3S0008';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@W, @Cash, 15, SYSUTCDATETIME(), 0);
    SET @PW = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    UPDATE booking.SIS_BOOKING SET [State] = 'Posted', SisInvoiceNumber = N'INV-QA3' WHERE BookingId = @Post;
    UPDATE booking.SIS_BOOKING SET MaybeInSis = 1, RetryAfterUtc = DATEADD(MINUTE, 3, SYSUTCDATETIME()) WHERE BookingId = @Lost;
    UPDATE booking.BOOKING SET [Status] = 'Cancelled' WHERE BookingId IN (@W, @Post, @Lost);
    EXEC sis.usp_Bookings_Sync;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @W AND [State] = 'Skipped' AND LastMessage = N'Cancelled before it was sent to SIS: nothing was sent.')
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @PW AND [State] = 'Skipped')
        SET @fail = CONCAT(@fail, ' a waiting booking cancelled since is not Skipped with its payment;');
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @Post AND [State] = 'Posted' AND CancelState = 'Waiting')
        SET @fail = CONCAT(@fail, ' a posted booking cancelled since has no cancel waiting;');
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @Lost AND [State] = 'Waiting' AND CancelState IS NULL)
        SET @fail = CONCAT(@fail, ' a booking after a lost import was skipped (SIS may have it);');

    -- a second sync changes nothing
    DECLARE @n1 INT = (SELECT COUNT(*) FROM booking.SIS_BOOKING) + (SELECT COUNT(*) FROM booking.SIS_BOOKING_PAYMENT);
    EXEC sis.usp_Bookings_Sync;
    IF @n1 <> (SELECT COUNT(*) FROM booking.SIS_BOOKING) + (SELECT COUNT(*) FROM booking.SIS_BOOKING_PAYMENT)
        SET @fail = CONCAT(@fail, ' a second sync added rows;');

    -- while SIS lacks the bookings (one NotAvailable whose hour is not over), a new booking joins that wait
    DECLARE @New INT, @Until DATETIME2(3) = DATEADD(MINUTE, 50, SYSUTCDATETIME());
    UPDATE booking.SIS_BOOKING SET [State] = 'NotAvailable', RetryAfterUtc = @Until, LastMessage = N'Waiting: SIS does not have bookings yet.' WHERE BookingId = @NoShow;
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-24', '14:00', '15:00', 2, N'QA3 New', '70000019', 50, 15, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3S0009');
    SET @New = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @New AND [State] = 'NotAvailable' AND RetryAfterUtc = @Until
                   AND LastMessage = N'Waiting: SIS does not have bookings yet.')
        SET @fail = CONCAT(@fail, ' a new booking did not join the wait while SIS lacks the bookings;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings sync_rules:%s', 16, 1, @fail);
ELSE PRINT 'ok sync_rules';
GO

/* ---------------------------------------------------------------- due_and_claim */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM);
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @B INT, @P1 INT, @P2 INT, @Claimed BIT, @Imp INT;
DECLARE @due TABLE (BookingId INT);

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = 1, BookingsFromDate = @Today WHERE SettingsId = 1;
    DELETE FROM booking.SIS_BOOKING_PAYMENT; DELETE FROM booking.SIS_BOOKING;
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-25', '18:00', '20:00', 2, N'QA3 D', '70000021', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3D0001');
    SET @B = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 30, SYSUTCDATETIME(), 0);
    SET @P1 = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;

    INSERT INTO @due EXEC sis.usp_Bookings_GetDue;
    IF EXISTS (SELECT 1 FROM @due WHERE BookingId = @B) SET @fail = CONCAT(@fail, ' a booking first seen now is due before two minutes;');
    UPDATE booking.SIS_BOOKING SET CreatedUtc = DATEADD(MINUTE, -3, CreatedUtc) WHERE BookingId = @B;
    DELETE FROM @due; INSERT INTO @due EXEC sis.usp_Bookings_GetDue;
    IF NOT EXISTS (SELECT 1 FROM @due WHERE BookingId = @B) SET @fail = CONCAT(@fail, ' a waiting booking is not due after two minutes;');

    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    IF ISNULL(@Claimed, 0) <> 1 OR ISNULL(@Imp, 0) <> @P1 SET @fail = CONCAT(@fail, ' the invoice''s claim did not choose the first payment;');
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 SET @fail = CONCAT(@fail, ' a second claim of the invoice was not refused;');

    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Lost', @Message = N'lost', @RetryAfterSeconds = 180, @RealSent = 1;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Waiting' AND MaybeInSis = 1 AND ImportFrozen = 1 AND ImportPaymentId = @P1
                   AND Attempts = 1 AND RetryAfterUtc BETWEEN DATEADD(SECOND, 170, SYSUTCDATETIME()) AND DATEADD(SECOND, 190, SYSUTCDATETIME()))
        SET @fail = CONCAT(@fail, ' a lost import did not wait 3 minutes with its choice kept;');
    DELETE FROM @due; INSERT INTO @due EXEC sis.usp_Bookings_GetDue;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    IF EXISTS (SELECT 1 FROM @due WHERE BookingId = @B) OR ISNULL(@Claimed, 1) <> 0
        SET @fail = CONCAT(@fail, ' a lost import was due or claimed within its 3 minutes;');

    -- a payment recorded meanwhile with a lower... none can be lower; the choice stays the first one
    UPDATE booking.SIS_BOOKING SET RetryAfterUtc = DATEADD(SECOND, -1, SYSUTCDATETIME()) WHERE BookingId = @B;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    IF ISNULL(@Claimed, 0) <> 1 OR ISNULL(@Imp, 0) <> @P1 SET @fail = CONCAT(@fail, ' the import after the wait did not keep its payment;');
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Posted', @Message = N'Posted in SIS: INV-QA3-1.', @SisInvoiceId = 9,
         @SisInvoiceNumber = N'INV-QA3-1', @RealSent = 1, @ImportPaymentState = 'WithInvoice', @ImportPaymentMessage = N'Sent with the invoice INV-QA3-1.';
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Posted' AND MaybeInSis = 0 AND SisInvoiceNumber = N'INV-QA3-1' AND Attempts = 2 AND PostedUtc IS NOT NULL)
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P1 AND [State] = 'WithInvoice' AND PostedUtc IS NOT NULL)
        SET @fail = CONCAT(@fail, ' Posted did not post the invoice and mark its payment WithInvoice;');
    -- a finish of a row nobody claimed changes nothing
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Refused', @Message = N'late';
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Posted')
        SET @fail = CONCAT(@fail, ' a finish without a claim changed a posted row;');

    -- a refusal with nothing possibly in SIS lets the choice go
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-26', '18:00', '20:00', 2, N'QA3 E', '70000022', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3D0002');
    SET @B = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 30, SYSUTCDATETIME(), 0);
    SET @P2 = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Refused', @Message = N'SIS refused: date: closed.', @RealSent = 1;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Refused' AND ImportFrozen = 0 AND ImportPaymentId IS NULL AND LastMessage = N'SIS refused: date: closed.')
        SET @fail = CONCAT(@fail, ' a refusal kept the payment chosen, or lost SIS''s words;');
    -- held: nothing sent, the reason kept apart, waiting again
    UPDATE booking.SIS_BOOKING SET [State] = 'Waiting' WHERE BookingId = @B;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Held', @Message = N'Match the branch QA3 with SIS first.';
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Waiting' AND HeldReason = N'Match the branch QA3 with SIS first.'
                   AND LastMessage = N'SIS refused: date: closed.' AND Attempts = 1)
        SET @fail = CONCAT(@fail, ' Held did not keep the reason apart;');

    -- review E-3: posted WITHOUT the payment chosen to go with it (no payment state: it was not in the row): that payment
    -- is not marked as sent with the invoice; it stays Waiting, is no longer the invoice's and goes through /pay
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    IF ISNULL(@Imp, 0) <> @P2 SET @fail = CONCAT(@fail, ' the claim did not choose the waiting payment;');
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Posted', @Message = N'Posted in SIS: INV-QA3-3.', @SisInvoiceNumber = N'INV-QA3-3', @RealSent = 1;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND [State] = 'Posted' AND ImportPaymentId IS NULL)
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P2 AND [State] = 'Waiting' AND PostedUtc IS NULL)
        SET @fail = CONCAT(@fail, ' an invoice posted without its chosen payment marked it as sent, or kept it as the invoice''s;');
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P2, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 0) <> 1 SET @fail = CONCAT(@fail, ' that payment was not claimed for /pay;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings due_and_claim:%s', 16, 1, @fail);
ELSE PRINT 'ok due_and_claim';
GO

/* ---------------------------------------------------------------- pay_and_cancel */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM);
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @B INT, @P1 INT, @P2 INT, @P3 INT, @Claimed BIT, @Imp INT;
DECLARE @due TABLE (BookingId INT);

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = 1, BookingsFromDate = @Today WHERE SettingsId = 1;
    DELETE FROM booking.SIS_BOOKING_PAYMENT; DELETE FROM booking.SIS_BOOKING;
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-27', '18:00', '20:00', 2, N'QA3 P', '70000031', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3P0001');
    SET @B = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 30, SYSUTCDATETIME(), 0);
    SET @P1 = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 20, SYSUTCDATETIME(), 0);
    SET @P2 = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;

    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P2, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 SET @fail = CONCAT(@fail, ' a payment was claimed before its invoice was posted;');

    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'import', @Claimed = @Claimed OUTPUT, @ImportPaymentId = @Imp OUTPUT;
    EXEC sis.usp_Bookings_FinishImport @BookingId = @B, @Outcome = 'Posted', @SisInvoiceNumber = N'INV-QA3-2', @RealSent = 1, @ImportPaymentState = 'WithInvoice';
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P1, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 SET @fail = CONCAT(@fail, ' the payment that went with the invoice was claimed again;');
    UPDATE booking.BOOKING SET [Status] = 'Cancelled', CancelReason = N'QA3 reason' WHERE BookingId = @B;
    EXEC sis.usp_Bookings_Sync;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P2, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 0) <> 1 SET @fail = CONCAT(@fail, ' a later payment of a posted booking was not claimed;');
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'cancel', @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 SET @fail = CONCAT(@fail, ' the cancel was claimed while a payment was being sent;');

    EXEC sis.usp_Bookings_FinishPayment @PaymentId = @P2, @Outcome = 'Lost', @Message = N'Answer lost: check the payment in SIS before sending it again.', @RealSent = 1;
    DELETE FROM @due; INSERT INTO @due EXEC sis.usp_Bookings_GetDue;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P2 AND [State] = 'Lost' AND Attempts = 1)
        SET @fail = CONCAT(@fail, ' a lost payment answer is not Lost;');
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P2, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 SET @fail = CONCAT(@fail, ' a lost payment was claimed again by itself;');

    -- a payment's send that stopped half-way becomes Lost, never sent again by itself
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 5, SYSUTCDATETIME(), 0);
    SET @P3 = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    UPDATE booking.SIS_BOOKING_PAYMENT SET [State] = 'Sending', ClaimedUtc = DATEADD(MINUTE, -20, SYSUTCDATETIME()) WHERE PaymentId = @P3;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P3, @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P3 AND [State] = 'Lost')
        SET @fail = CONCAT(@fail, ' a payment''s send that stopped half-way was not made Lost;');

    -- the cancel: no payment waiting or being sent now (Lost ones wait for a person)
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'cancel', @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 0) <> 1 SET @fail = CONCAT(@fail, ' the cancel was not claimed after the payments;');
    EXEC sis.usp_Bookings_FinishCancel @BookingId = @B, @Outcome = 'Lost', @Message = N'lost cancel', @RetryAfterSeconds = 180;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'cancel', @Claimed = @Claimed OUTPUT;
    IF ISNULL(@Claimed, 1) <> 0 OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND CancelState = 'Waiting' AND CancelRetryAfterUtc > SYSUTCDATETIME())
        SET @fail = CONCAT(@fail, ' a lost cancel did not wait 3 minutes;');
    UPDATE booking.SIS_BOOKING SET CancelRetryAfterUtc = DATEADD(SECOND, -1, SYSUTCDATETIME()) WHERE BookingId = @B;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'cancel', @Claimed = @Claimed OUTPUT;
    EXEC sis.usp_Bookings_FinishCancel @BookingId = @B, @Outcome = 'Done', @Message = N'Cancelled in SIS: INV-QA3-2.';
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND CancelState = 'Done' AND CancelledInSisUtc IS NOT NULL)
        SET @fail = CONCAT(@fail, ' the cancel is not Done;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings pay_and_cancel:%s', 16, 1, @fail);
ELSE PRINT 'ok pay_and_cancel';
GO

/* ---------------------------------------------------------------- send_again */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM);
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @B INT, @B2 INT, @B3 INT, @B4 INT, @P1 INT, @P2 INT;

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = 1, BookingsFromDate = @Today WHERE SettingsId = 1;
    DELETE FROM booking.SIS_BOOKING_PAYMENT; DELETE FROM booking.SIS_BOOKING;
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-28', '08:00', '09:00', 2, N'QA3 S1', '70000041', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3A0001'),
           (@Room, '2026-12-28', '10:00', '11:00', 2, N'QA3 S2', '70000042', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3A0002'),
           (@Room, '2026-12-28', '12:00', '13:00', 2, N'QA3 S3', '70000043', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3A0003'),
           (@Room, '2026-12-28', '14:00', '15:00', 2, N'QA3 S4', '70000044', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3A0004');
    SELECT @B = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3A0001';
    SELECT @B2 = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3A0002';
    SELECT @B3 = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3A0003';
    SELECT @B4 = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3A0004';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 10, SYSUTCDATETIME(), 0);
    SET @P1 = SCOPE_IDENTITY();
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@B, @Cash, 20, SYSUTCDATETIME(), 0);
    SET @P2 = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    UPDATE booking.SIS_BOOKING SET [State] = 'Posted', CancelState = 'Refused', ImportFrozen = 1, ImportPaymentId = @P2 WHERE BookingId = @B;   -- @P2 went "with" it
    UPDATE booking.SIS_BOOKING_PAYMENT SET [State] = 'Refused' WHERE PaymentId = @P1;
    UPDATE booking.SIS_BOOKING_PAYMENT SET [State] = 'Lost' WHERE PaymentId = @P2;
    UPDATE booking.SIS_BOOKING SET [State] = 'Refused', LastMessage = N'SIS refused: x.' WHERE BookingId = @B2;

    EXEC sis.usp_Bookings_SendAgain @BookingId = @B, @CheckedInSis = 0;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P1 AND [State] = 'Waiting')
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P2 AND [State] = 'Lost')
       OR NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND CancelState = 'Waiting')
        SET @fail = CONCAT(@fail, ' Send again without "checked in SIS" did not put back the refused payment and cancel, or sent the lost payment again;');
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND ImportPaymentId = @P2)
        SET @fail = CONCAT(@fail, ' Send again without "checked in SIS" let go of the invoice''s payment;');
    EXEC sis.usp_Bookings_SendAgain @BookingId = @B, @CheckedInSis = 1;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT WHERE PaymentId = @P2 AND [State] = 'Waiting')
        SET @fail = CONCAT(@fail, ' Send again checked in SIS did not put back the lost payment;');
    -- review E-2: the payment meant to go with the posted invoice, checked in SIS, goes through /pay
    DECLARE @Claimed BIT;
    DECLARE @dueA TABLE (BookingId INT);
    INSERT INTO @dueA EXEC sis.usp_Bookings_GetDue;
    EXEC sis.usp_Bookings_Claim @BookingId = @B, @Part = 'pay', @PaymentId = @P2, @Claimed = @Claimed OUTPUT;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B AND ImportPaymentId IS NULL)
       OR NOT EXISTS (SELECT 1 FROM @dueA WHERE BookingId = @B) OR ISNULL(@Claimed, 0) <> 1
        SET @fail = CONCAT(@fail, ' the invoice''s payment checked in SIS is not due or not claimed for /pay;');
    EXEC sis.usp_Bookings_SendAgain @BookingId = @B2;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B2 AND [State] = 'Waiting' AND RetryAfterUtc IS NULL)
        SET @fail = CONCAT(@fail, ' Send again did not put back a refused invoice;');

    -- not available: the other waiting invoices wait the hour (not one held, not one after a lost answer)
    UPDATE booking.SIS_BOOKING SET HeldReason = N'Match the branch QA3 with SIS first.' WHERE BookingId = @B3;
    UPDATE booking.SIS_BOOKING SET MaybeInSis = 1 WHERE BookingId = @B4;
    EXEC sis.usp_Bookings_MarkNotAvailable @Message = N'Waiting: SIS does not have bookings yet.', @RetryAfterSeconds = 3600;
    IF NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId = @B2 AND [State] = 'NotAvailable' AND RetryAfterUtc > DATEADD(MINUTE, 59, SYSUTCDATETIME()))
       OR EXISTS (SELECT 1 FROM booking.SIS_BOOKING WHERE BookingId IN (@B3, @B4) AND [State] <> 'Waiting')
        SET @fail = CONCAT(@fail, ' MarkNotAvailable did not make only the plain waiting invoices wait the hour;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings send_again:%s', 16, 1, @fail);
ELSE PRINT 'ok send_again';
GO

/* ---------------------------------------------------------------- summary */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM);
DECLARE @Cash INT = (SELECT MIN(PaymentMethodId) FROM booking.PAYMENT_METHOD WHERE Name = N'Cash');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @Ok INT, @Ref INT, @PayL INT, @CanR INT, @Old INT, @P INT;
DECLARE @counts TABLE (PayrollCount INT, BookingCount INT, LinkSinceUtc DATETIME2);
DECLARE @rows TABLE (BookingId INT, BookingRef VARCHAR(20), [State] VARCHAR(20), LastMessage NVARCHAR(2000));

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = 1, BookingsFromDate = @Today WHERE SettingsId = 1;
    DELETE FROM booking.SIS_BOOKING_PAYMENT; DELETE FROM booking.SIS_BOOKING;
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-29', '08:00', '09:00', 2, N'QA3 M1', '70000051', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3M0001'),
           (@Room, '2026-12-29', '10:00', '11:00', 2, N'QA3 M2', '70000052', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3M0002'),
           (@Room, '2026-12-29', '12:00', '13:00', 2, N'QA3 M3', '70000053', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3M0003'),
           (@Room, '2026-12-29', '14:00', '15:00', 2, N'QA3 M4', '70000054', 100, 30, 'USD', 'Confirmed', 'Manual', SYSUTCDATETIME(), 'MC-QA3M0004');
    SELECT @Ok = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3M0001';
    SELECT @Ref = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3M0002';
    SELECT @PayL = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3M0003';
    SELECT @CanR = BookingId FROM booking.BOOKING WHERE BookingRef = 'MC-QA3M0004';
    INSERT INTO booking.BOOKING_PAYMENT (BookingId, PaymentMethodId, Amount, PaidUtc, IsRefund) VALUES (@PayL, @Cash, 10, SYSUTCDATETIME(), 0);
    SET @P = SCOPE_IDENTITY();
    EXEC sis.usp_Bookings_Sync;
    UPDATE booking.SIS_BOOKING SET [State] = 'Posted' WHERE BookingId IN (@Ok, @PayL, @CanR);
    UPDATE booking.SIS_BOOKING SET [State] = 'Refused', LastMessage = N'SIS refused: QA3.' WHERE BookingId = @Ref;
    UPDATE booking.SIS_BOOKING_PAYMENT SET [State] = 'Lost', LastMessage = N'Answer lost: check the payment in SIS before sending it again.' WHERE PaymentId = @P;
    UPDATE booking.SIS_BOOKING SET CancelState = 'Refused', CancelMessage = N'SIS refused the cancel: QA3.' WHERE BookingId = @CanR;
    -- made before the first day (a row copied from elsewhere): never listed
    INSERT INTO booking.BOOKING (RoomId, BookDate, StartTime, EndTime, Persons, GuestName, GuestPhone, TotalAmount, DepositDue, CurrencyCode, [Status], Source, CreatedUtc, BookingRef)
    VALUES (@Room, '2026-12-30', '08:00', '09:00', 2, N'QA3 Old', '70000055', 100, 30, 'USD', 'Confirmed', 'Manual', DATEADD(DAY, -3, SYSUTCDATETIME()), 'MC-QA3M0005');
    SET @Old = SCOPE_IDENTITY();
    INSERT INTO booking.SIS_BOOKING (BookingId, BookingRef, [State]) VALUES (@Old, 'MC-QA3M0005', 'Refused');

    INSERT INTO @counts EXEC sis.usp_Summary_Get @Part = 'counts';
    INSERT INTO @rows EXEC sis.usp_Summary_Get @Part = 'bookings';
    IF (SELECT BookingCount FROM @counts) <> 3 OR (SELECT COUNT(*) FROM @rows) <> 3
        SET @fail = CONCAT(@fail, ' expected 3 bookings waiting in the summary, got ', (SELECT BookingCount FROM @counts), ';');
    IF NOT EXISTS (SELECT 1 FROM @rows WHERE BookingId = @Ref AND [State] = 'Refused' AND LastMessage = N'SIS refused: QA3.')
       OR NOT EXISTS (SELECT 1 FROM @rows WHERE BookingId = @PayL AND [State] = 'PaymentLost' AND LastMessage LIKE N'Answer lost%')
       OR NOT EXISTS (SELECT 1 FROM @rows WHERE BookingId = @CanR AND [State] = 'CancelRefused' AND LastMessage = N'SIS refused the cancel: QA3.')
       OR EXISTS (SELECT 1 FROM @rows WHERE BookingId IN (@Ok, @Old))
        SET @fail = CONCAT(@fail, ' the summary''s bookings are not the waiting ones with their states and words;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings summary:%s', 16, 1, @fail);
ELSE PRINT 'ok summary';
GO

/* ---------------------------------------------------------------- settings */
DECLARE @fail NVARCHAR(2000) = NULL, @Room INT = (SELECT MIN(RoomId) FROM booking.ROOM), @Room2 INT = (SELECT MAX(RoomId) FROM booking.ROOM);
DECLARE @Branch INT = (SELECT MIN(BranchId) FROM hr.BRANCH), @U INT = (SELECT MIN(UserId) FROM security.[USER]);
DECLARE @Whish INT = (SELECT PaymentMethodId FROM booking.PAYMENT_METHOD WHERE Name = N'Whish');
DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);
DECLARE @json NVARCHAR(MAX), @mj NVARCHAR(MAX), @e1 NVARCHAR(2048) = NULL, @e2 NVARCHAR(2048) = NULL, @e3 NVARCHAR(2048) = NULL, @e4 NVARCHAR(2048) = NULL;
DECLARE @s TABLE (BookingsOn BIT, BookingsFromDate DATE, BookingsBranchId INT, BookingsBranchName NVARCHAR(200), BookingsChangedAtUtc DATETIME2, BookingsChangedBy NVARCHAR(200));

BEGIN TRAN;
BEGIN TRY
    UPDATE sis.SETTINGS SET BookingsOn = NULL, BookingsFromDate = NULL, BookingsBranchId = NULL WHERE SettingsId = 1;
    DELETE FROM booking.ROOM_BRANCH; DELETE FROM sis.PAYMENT_METHOD_MAP;

    SET @json = CONCAT(N'[{"roomId":', @Room, N',"branchId":', @Branch, N'},{"roomId":', @Room2, N',"branchId":null}]');
    SET @mj = CONCAT(N'[{"paymentMethodId":', @Whish, N',"sisName":"  Whish (Other) "}]');
    EXEC sis.usp_Bookings_SaveSettings @On = 0, @BranchId = @Branch, @RoomsJson = @json, @MethodsJson = @mj, @UserId = @U;
    IF EXISTS (SELECT 1 FROM sis.SETTINGS WHERE SettingsId = 1 AND (BookingsOn <> 0 OR BookingsFromDate IS NOT NULL OR BookingsBranchId <> @Branch))
        SET @fail = CONCAT(@fail, ' saved off, the first day was set or the branch not saved;');
    IF NOT EXISTS (SELECT 1 FROM booking.ROOM_BRANCH WHERE RoomId = @Room AND BranchId = @Branch) OR EXISTS (SELECT 1 FROM booking.ROOM_BRANCH WHERE RoomId = @Room2)
       OR NOT EXISTS (SELECT 1 FROM sis.PAYMENT_METHOD_MAP WHERE PaymentMethodId = @Whish AND SisPaymentName = N'Whish (Other)')
        SET @fail = CONCAT(@fail, ' the rooms'' branches or the payment name were not saved as sent;');

    EXEC sis.usp_Bookings_SaveSettings @On = 1, @BranchId = @Branch, @RoomsJson = @json, @MethodsJson = @mj, @UserId = @U;
    IF NOT EXISTS (SELECT 1 FROM sis.SETTINGS WHERE SettingsId = 1 AND BookingsOn = 1 AND BookingsFromDate = @Today)
        SET @fail = CONCAT(@fail, ' switched on, the first day is not today;');
    UPDATE sis.SETTINGS SET BookingsFromDate = DATEADD(DAY, -5, @Today) WHERE SettingsId = 1;
    EXEC sis.usp_Bookings_SaveSettings @On = 0, @BranchId = NULL, @RoomsJson = N'[]', @MethodsJson = N'[]', @UserId = @U;
    EXEC sis.usp_Bookings_SaveSettings @On = 1, @BranchId = NULL, @RoomsJson = N'[]', @MethodsJson = N'[]', @UserId = @U;
    IF NOT EXISTS (SELECT 1 FROM sis.SETTINGS WHERE SettingsId = 1 AND BookingsOn = 1 AND BookingsFromDate = DATEADD(DAY, -5, @Today) AND BookingsBranchId IS NULL)
        SET @fail = CONCAT(@fail, ' off and on again moved the first day;');
    IF EXISTS (SELECT 1 FROM booking.ROOM_BRANCH) OR EXISTS (SELECT 1 FROM sis.PAYMENT_METHOD_MAP)
        SET @fail = CONCAT(@fail, ' empty lists did not clear the rooms'' branches and the payment names;');

    INSERT INTO @s EXEC sis.usp_Bookings_GetSettings @Part = 'settings';
    IF NOT EXISTS (SELECT 1 FROM @s WHERE BookingsOn = 1 AND BookingsFromDate = DATEADD(DAY, -5, @Today))
        SET @fail = CONCAT(@fail, ' usp_Bookings_GetSettings does not read the switch;');

    -- refusals last, with a plain EXEC
    BEGIN TRY EXEC sis.usp_Bookings_SaveSettings @On = 1, @RoomsJson = N'[{"roomId":987654,"branchId":null}]'; END TRY BEGIN CATCH SET @e1 = ERROR_MESSAGE(); END CATCH
    BEGIN TRY EXEC sis.usp_Bookings_SaveSettings @On = 1, @BranchId = 987654; END TRY BEGIN CATCH SET @e2 = ERROR_MESSAGE(); END CATCH
    BEGIN TRY EXEC sis.usp_Bookings_SaveSettings @On = 1, @MethodsJson = N'[{"paymentMethodId":987654,"sisName":"X"}]'; END TRY BEGIN CATCH SET @e3 = ERROR_MESSAGE(); END CATCH
    SET @mj = CONCAT(N'[{"paymentMethodId":', @Whish, N',"sisName":"', REPLICATE(N'w', 101), N'"}]');
    BEGIN TRY EXEC sis.usp_Bookings_SaveSettings @On = 1, @MethodsJson = @mj; END TRY BEGIN CATCH SET @e4 = ERROR_MESSAGE(); END CATCH
    IF ISNULL(@e1, N'') <> N'This room does not exist: 987654. Reload the page.'
       OR ISNULL(@e2, N'') <> N'This HRMS branch does not exist: 987654. Reload the page.'
       OR ISNULL(@e3, N'') <> N'This payment method does not exist: 987654. Reload the page.'
       OR ISNULL(@e4, N'') <> N'A SIS payment method name can be at most 100 characters.'
        SET @fail = CONCAT(@fail, ' the refusals are not the expected sentences: ', @e1, ' | ', @e2, ' | ', @e3, ' | ', @e4, ';');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 02_sis_bookings settings:%s', 16, 1, @fail);
ELSE PRINT 'ok settings';
GO
