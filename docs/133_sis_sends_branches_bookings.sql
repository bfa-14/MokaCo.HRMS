/* ============================================================================
   133_sis_sends_branches_bookings.sql - A SEND TO SIS IS NEVER SILENT; BRANCHES MATCHED WITH SIS; BOOKINGS TO SIS.

   The owner found that a payroll run had not reached SIS and nothing on the screen said why. This script adds, on the
   HRMS side only (NOTHING IN SIS IS CHANGED BY IT), what makes every send to SIS visible and safe:

   1. THE SEND LOG (new schema sis)
        sis.SETTINGS        one row: InstalledAtUtc (when this script first ran: the payroll sweep posts by itself only the
                            runs approved after it - an older run may have been entered in SIS by hand) and LinkSinceUtc
                            (when the SIS link first existed here: the "not posted to SIS" counts start there).
        sis.SEND_LOG        ONE ROW PER POST OF DATA TO SIS, dry runs included (never the sign-in): what was sent (the
                            rows, never a header or a token), where (the SIS host and path), SIS's HTTP status, its
                            "saved", its answer (at most 64 000 characters), the outcome (Saved | NotSaved | Refused |
                            NotAvailable | Lost | Error) and the sentence shown. The API writes the row BEFORE it calls
                            SIS and finishes it after: a row never finished is a send that stopped before SIS answered.
                            Kinds: PayrollCheck, Payroll, BookingCheck, Booking, BookingPay, BookingCancel. A worker
                            failure is an Error row too (no host), never only a line in the server's log.
   2. SIS'S ANSWER PER ROW of a payroll posting: payroll.SIS_POSTING_ROW gains SisAction (add | error | skip), SisErrors
      (SIS's "field: message" lines) and SisMessage (guarded nullable columns; the posting's own procedures are not
      redefined: sis.usp_PostingRows_SetResults writes them after the attempt is finished).
   3. BRANCHES MATCHED WITH SIS: payroll.SIS_BRANCH_MAP keeps SIS's code and head-office flag as read (SisBranchCode,
      SisIsHeadOffice), payroll.SIS_LINK the same for "Employees with no branch go to" (DefaultSisBranchCode,
      DefaultSisIsHeadOffice). Every row sent carries the matched SIS branch's CODE. An HRMS branch that is not matched is
      NOT SENT any more ("Match the branch <name> with SIS first."): the default SIS branch now catches ONLY the staff with
      no branch. sis.usp_BranchMap_Get / _Save read and save the map with them; sis.usp_PayrollNoBranch_Get names the
      staff of a run with no branch.
   4. THE PAYROLL SWEEP: sis.usp_PayrollSweep_GetDue lists the approved runs, approved after this script first ran, that
      have no posting attempt at all (the approval's in-memory queue is lost when the API restarts, at every deploy).
   5. BOOKINGS TO SIS, as income (sections 9-10), behind "Send bookings to SIS" (sis.SETTINGS.BookingsOn, off by default;
      BookingsFromDate = the first day it was switched on: only bookings CREATED from that day are sent; BookingsBranchId =
      "Bookings belong to"). NO TRIGGER QUEUES ANYTHING AND NO LIVE BOOKING TABLE OR PROCEDURE IS CHANGED: the API's worker
      looks at the data every minute (sis.usp_Bookings_Sync) and keeps one row per booking (booking.SIS_BOOKING: the
      invoice Waiting | Sending | Posted | Refused | NotAvailable | Skipped, and its cancel) and per payment
      (booking.SIS_BOOKING_PAYMENT: Waiting | Sending | WithInvoice | Posted | Refused | Lost | Skipped). The SIS
      reference is the booking's MC- reference. booking.ROOM_BRANCH gives a room its HRMS branch (matched with SIS through
      payroll.SIS_BRANCH_MAP like payroll); sis.PAYMENT_METHOD_MAP names the SIS payment method of each HRMS method (no row
      = the same name; Card (MPGS) -> Card).
      THE WHISH TRANSACTION NUMBER of a counter payment or refund: booking.PAYMENT_WHISH, written in the payment's own
      transaction by ONE small trigger, booking.trg_BOOKING_PAYMENT_WhishNo, that copies the number the API put on the
      session (SESSION_CONTEXT N'WhishTransactionNo'); nothing else sets that key, so for every other writer it does
      nothing (its comment says why it is safe). An online Whish payment's number is its Whish order id (GatewayOrderId).
   6. THE SUMMARY of Settings > SIS link: sis.usp_Summary_Get (approved runs not posted, bookings not posted).

   NOTHING THIS SCRIPT CREATES REDEFINES OR EDITS AN OBJECT OF ANOTHER SCRIPT, and its procedures never carry another
   script's name in their text (trap 49). Only new objects (one of them a new trigger on booking.BOOKING_PAYMENT, beside
   the live one), and guarded nullable column adds on the HRMS's own SIS tables.
   A name this script creates that already exists and is not its own (a table without its own column, a procedure whose
   text does not say "script 133") is named in an OWNER CHECK line and the script stops: nothing applied.

   MARKER for the deploy guard (Scripts.Required, deploy/check-scripts.sql): sis.usp_Summary_Get, the last procedure the
   script creates. Needs the SIS link's tables (the posting script) and the booking schema. Idempotent: a second run
   changes nothing. Pure ASCII.
   Apply: sqlcmd -S <server> -U <login> -C -I -b -d <database> -i docs/133_sis_sends_branches_bookings.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ==================================== 0. prerequisites ==================================== */
IF OBJECT_ID('payroll.SIS_LINK') IS NULL OR OBJECT_ID('payroll.SIS_BRANCH_MAP') IS NULL OR OBJECT_ID('payroll.SIS_POSTING') IS NULL
   OR OBJECT_ID('payroll.SIS_POSTING_ROW') IS NULL OR OBJECT_ID('payroll.usp_SisLink_SignInRefused') IS NULL
   OR COL_LENGTH('payroll.SIS_POSTING', 'RetryAfterUtc') IS NULL OR COL_LENGTH('payroll.SIS_LINK', 'DefaultSisBranchId') IS NULL
   OR OBJECT_ID('payroll.PAYROLL_RUN') IS NULL OR OBJECT_ID('payroll.PAYSLIP') IS NULL OR OBJECT_ID('hr.fn_EmployeeBranchOn') IS NULL
   OR OBJECT_ID('hr.BRANCH') IS NULL OR OBJECT_ID('security.[USER]') IS NULL
   OR OBJECT_ID('booking.BOOKING') IS NULL OR COL_LENGTH('booking.BOOKING', 'BookingRef') IS NULL
   OR OBJECT_ID('booking.BOOKING_PAYMENT') IS NULL OR COL_LENGTH('booking.BOOKING_PAYMENT', 'GatewayOrderId') IS NULL
   OR COL_LENGTH('booking.BOOKING', 'PaidConfirmedUtc') IS NULL OR COL_LENGTH('booking.BOOKING', 'DecidedUtc') IS NULL
   OR OBJECT_ID('booking.PAYMENT_METHOD') IS NULL OR OBJECT_ID('booking.ROOM') IS NULL
BEGIN
    RAISERROR('133_sis_sends_branches_bookings.sql needs the SIS link of the posting script (127, its latest copy) and the booking tables. Apply the earlier numbered scripts first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 1. names: every one this script creates must be its own ==================================== */
DECLARE @own TABLE (Name NVARCHAR(128) NOT NULL, OwnColumn NVARCHAR(128) NULL);
INSERT INTO @own (Name, OwnColumn) VALUES
    (N'sis.SETTINGS', N'InstalledAtUtc'),
    (N'sis.SEND_LOG', N'ResponseJson'),
    (N'sis.usp_SendLog_Start', NULL), (N'sis.usp_SendLog_Finish', NULL), (N'sis.usp_SendLog_Error', NULL),
    (N'sis.usp_SendLog_GetRecent', NULL), (N'sis.usp_SendLog_Get', NULL),
    (N'sis.usp_BranchMap_Get', NULL), (N'sis.usp_BranchMap_Save', NULL), (N'sis.usp_PayrollNoBranch_Get', NULL),
    (N'sis.usp_PostingRows_SetResults', NULL), (N'sis.usp_PostingRows_GetResults', NULL),
    (N'sis.usp_PayrollSweep_GetDue', NULL), (N'sis.usp_Summary_Get', NULL),
    -- the bookings part (sections 9-10)
    (N'booking.ROOM_BRANCH', N'BranchId'), (N'sis.PAYMENT_METHOD_MAP', N'SisPaymentName'), (N'booking.PAYMENT_WHISH', N'TransactionNo'),
    (N'booking.SIS_BOOKING', N'ImportPaymentId'), (N'booking.SIS_BOOKING_PAYMENT', N'SisPaymentNumber'),
    (N'booking.trg_BOOKING_PAYMENT_WhishNo', NULL),
    (N'booking.usp_WhishNumber_Find', NULL), (N'booking.usp_WhishNumber_Set', NULL),
    (N'sis.usp_Bookings_GetSettings', NULL), (N'sis.usp_Bookings_SaveSettings', NULL), (N'sis.usp_Bookings_Sync', NULL),
    (N'sis.usp_Bookings_GetDue', NULL), (N'sis.usp_Bookings_Get', NULL), (N'sis.usp_Bookings_Claim', NULL),
    (N'sis.usp_Bookings_FinishImport', NULL), (N'sis.usp_Bookings_FinishPayment', NULL), (N'sis.usp_Bookings_FinishCancel', NULL),
    (N'sis.usp_Bookings_SendAgain', NULL), (N'sis.usp_Bookings_MarkNotAvailable', NULL);

DECLARE @lines NVARCHAR(MAX) = NULL;
SELECT @lines = STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(N'OWNER CHECK (133): ', o.Name, N' already exists and is not this script''s (',
                     CASE WHEN o.OwnColumn IS NOT NULL THEN CONCAT(N'no column ', o.OwnColumn) ELSE N'its text does not say script 133' END,
                     N'). Nothing was applied; send its definition.')), NCHAR(13) + NCHAR(10))
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND COL_LENGTH(o.Name, o.OwnColumn) IS NULL)
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 133%'));

-- the columns this script adds to the SIS link's tables: one of the same name and another type is somebody else's
SELECT @lines = CONCAT(@lines + NCHAR(13) + NCHAR(10), STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(N'OWNER CHECK (133): ', x.T, N'.', x.C,
                     N' already exists with another type than this script adds. Nothing was applied; send the table''s definition.')), NCHAR(13) + NCHAR(10)))
FROM (VALUES (N'payroll.SIS_POSTING_ROW', N'SisAction', N'varchar', 10), (N'payroll.SIS_POSTING_ROW', N'SisErrors', N'nvarchar', 4000),
             (N'payroll.SIS_POSTING_ROW', N'SisMessage', N'nvarchar', 800), (N'payroll.SIS_BRANCH_MAP', N'SisBranchCode', N'nvarchar', 100),
             (N'payroll.SIS_BRANCH_MAP', N'SisIsHeadOffice', N'bit', 1), (N'payroll.SIS_LINK', N'DefaultSisBranchCode', N'nvarchar', 100),
             (N'payroll.SIS_LINK', N'DefaultSisIsHeadOffice', N'bit', 1),
             (N'sis.SETTINGS', N'BookingsOn', N'bit', 1), (N'sis.SETTINGS', N'BookingsFromDate', N'date', 3),
             (N'sis.SETTINGS', N'BookingsBranchId', N'int', 4)) x (T, C, Ty, Len)
WHERE EXISTS (SELECT 1 FROM sys.columns c WHERE c.object_id = OBJECT_ID(x.T) AND c.name = x.C
                                         AND (TYPE_NAME(c.user_type_id) <> x.Ty OR c.max_length <> x.Len));

IF NULLIF(@lines, N'') IS NOT NULL
BEGIN
    PRINT @lines;
    RAISERROR('133_sis_sends_branches_bookings.sql: a name this script creates already belongs to another object (the OWNER CHECK line above). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 2. the schema and its settings ==================================== */
IF SCHEMA_ID('sis') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA sis AUTHORIZATION dbo');
    PRINT 'schema sis created';
END
GO

IF OBJECT_ID('sis.SETTINGS') IS NULL
BEGIN
    CREATE TABLE sis.SETTINGS
    (
        SettingsId     TINYINT      NOT NULL CONSTRAINT PK_SIS_SETTINGS PRIMARY KEY CONSTRAINT CK_SIS_SETTINGS_One CHECK (SettingsId = 1),
        InstalledAtUtc DATETIME2(3) NOT NULL CONSTRAINT DF_SIS_SETTINGS_Installed DEFAULT SYSUTCDATETIME(),   -- when this script first ran
        LinkSinceUtc   DATETIME2(3) NULL       -- when the SIS link first existed here (its posting log's creation, in UTC)
    );
    PRINT 'sis.SETTINGS created';
END
GO

IF NOT EXISTS (SELECT 1 FROM sis.SETTINGS WHERE SettingsId = 1)
BEGIN
    -- sys.objects.create_date is the server's local time: turned into UTC with the server's offset of now
    INSERT INTO sis.SETTINGS (SettingsId, InstalledAtUtc, LinkSinceUtc)
    SELECT 1, SYSUTCDATETIME(), DATEADD(MINUTE, DATEDIFF(MINUTE, GETDATE(), GETUTCDATE()), o.create_date)
    FROM sys.objects o WHERE o.object_id = OBJECT_ID('payroll.SIS_POSTING');
    PRINT 'sis.SETTINGS: installed now; the payroll sweep posts by itself only the runs approved from now on';
END
GO

/* ==================================== 3. the send log ==================================== */
IF OBJECT_ID('sis.SEND_LOG') IS NULL
BEGIN
    CREATE TABLE sis.SEND_LOG
    (
        SendId       INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SIS_SEND_LOG PRIMARY KEY,
        Kind         VARCHAR(20)    NOT NULL,
        RunId        INT            NULL,       -- payroll.PAYROLL_RUN (no foreign key: a reset that deletes runs is never stopped by the log)
        PostingId    INT            NULL,       -- payroll.SIS_POSTING: the attempt it belongs to
        BookingId    INT            NULL,       -- booking.BOOKING
        PaymentId    INT            NULL,       -- booking.BOOKING_PAYMENT
        UserId       INT            NULL,       -- who pressed; NULL = automatic (a worker)
        StartedUtc   DATETIME2(3)   NOT NULL CONSTRAINT DF_SIS_SEND_LOG_Started DEFAULT SYSUTCDATETIME(),
        FinishedUtc  DATETIME2(3)   NULL,       -- NULL: SIS never answered as far as the HRMS knows (stopped before the answer)
        DryRun       BIT            NOT NULL CONSTRAINT DF_SIS_SEND_LOG_DryRun DEFAULT 0,
        Host         NVARCHAR(200)  NULL,       -- the SIS host only; NULL for a worker failure (nothing was sent)
        [Path]       NVARCHAR(200)  NULL,
        HttpStatus   INT            NULL,       -- NULL: no answer (timeout, unreachable)
        Saved        BIT            NULL,       -- SIS's "saved"; NULL when the answer had none
        Outcome      VARCHAR(20)    NULL,       -- NULL while the send is running
        RequestJson  NVARCHAR(MAX)  NULL,       -- the body sent: the rows, never a header or a token
        ResponseJson NVARCHAR(MAX)  NULL,       -- SIS's answer, at most 64 000 characters
        [Message]    NVARCHAR(2000) NULL,       -- the sentence shown
        CONSTRAINT CK_SIS_SEND_LOG_Kind CHECK (Kind IN ('PayrollCheck', 'Payroll', 'BookingCheck', 'Booking', 'BookingPay', 'BookingCancel')),
        CONSTRAINT CK_SIS_SEND_LOG_Outcome CHECK (Outcome IS NULL OR Outcome IN ('Saved', 'NotSaved', 'Refused', 'NotAvailable', 'Lost', 'Error')),
        CONSTRAINT CK_SIS_SEND_LOG_Response CHECK (ResponseJson IS NULL OR LEN(ResponseJson) <= 64000)
    );
    CREATE NONCLUSTERED INDEX IX_SIS_SEND_LOG_Run ON sis.SEND_LOG (RunId, SendId) WHERE RunId IS NOT NULL;
    CREATE NONCLUSTERED INDEX IX_SIS_SEND_LOG_Booking ON sis.SEND_LOG (BookingId, SendId) WHERE BookingId IS NOT NULL;
    PRINT 'sis.SEND_LOG created';
END
GO

/* ==================================== 4. columns on the SIS link's own tables (nullable, guarded) ==================================== */
IF COL_LENGTH('payroll.SIS_POSTING_ROW', 'SisAction') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_POSTING_ROW ADD SisAction VARCHAR(10) NULL;          -- SIS's action for the row: add | error | skip
    PRINT 'payroll.SIS_POSTING_ROW.SisAction added';
END
GO
IF COL_LENGTH('payroll.SIS_POSTING_ROW', 'SisErrors') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_POSTING_ROW ADD SisErrors NVARCHAR(2000) NULL;       -- SIS's "field: message" lines
    PRINT 'payroll.SIS_POSTING_ROW.SisErrors added';
END
GO
IF COL_LENGTH('payroll.SIS_POSTING_ROW', 'SisMessage') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_POSTING_ROW ADD SisMessage NVARCHAR(400) NULL;       -- SIS's own message for the row
    PRINT 'payroll.SIS_POSTING_ROW.SisMessage added';
END
GO
IF COL_LENGTH('payroll.SIS_BRANCH_MAP', 'SisBranchCode') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_BRANCH_MAP ADD SisBranchCode NVARCHAR(50) NULL;      -- SIS's code as read when it was matched
    PRINT 'payroll.SIS_BRANCH_MAP.SisBranchCode added';
END
GO
IF COL_LENGTH('payroll.SIS_BRANCH_MAP', 'SisIsHeadOffice') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_BRANCH_MAP ADD SisIsHeadOffice BIT NULL;             -- SIS's head office ("Head office" on the page)
    PRINT 'payroll.SIS_BRANCH_MAP.SisIsHeadOffice added';
END
GO
IF COL_LENGTH('payroll.SIS_LINK', 'DefaultSisBranchCode') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_LINK ADD DefaultSisBranchCode NVARCHAR(50) NULL;     -- "Employees with no branch go to": SIS's code
    PRINT 'payroll.SIS_LINK.DefaultSisBranchCode added';
END
GO
IF COL_LENGTH('payroll.SIS_LINK', 'DefaultSisIsHeadOffice') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_LINK ADD DefaultSisIsHeadOffice BIT NULL;
    PRINT 'payroll.SIS_LINK.DefaultSisIsHeadOffice added';
END
GO

/* ==================================== 5. the send log's procedures ==================================== */
/* Written by the API BEFORE it calls SIS: the row says what is being sent and where. @SendId = the new row. */
CREATE OR ALTER PROCEDURE sis.usp_SendLog_Start
    @Kind        VARCHAR(20),
    @DryRun      BIT,
    @Host        NVARCHAR(200),
    @Path        NVARCHAR(200),
    @RequestJson NVARCHAR(MAX) = NULL,
    @RunId       INT = NULL,
    @PostingId   INT = NULL,
    @BookingId   INT = NULL,
    @PaymentId   INT = NULL,
    @UserId      INT = NULL,
    @SendId      INT = NULL OUTPUT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SET @SendId = NULL;
    IF @Kind IS NULL OR @Kind NOT IN ('PayrollCheck', 'Payroll', 'BookingCheck', 'Booking', 'BookingPay', 'BookingCancel')
    BEGIN RAISERROR('A send to SIS must say what it is (PayrollCheck, Payroll, BookingCheck, Booking, BookingPay or BookingCancel).', 16, 1); RETURN; END

    INSERT INTO sis.SEND_LOG (Kind, RunId, PostingId, BookingId, PaymentId, UserId, DryRun, Host, [Path], RequestJson)
    VALUES (@Kind, @RunId, @PostingId, @BookingId, @PaymentId, @UserId, ISNULL(@DryRun, 0), LEFT(@Host, 200), LEFT(@Path, 200), @RequestJson);
    SET @SendId = CAST(SCOPE_IDENTITY() AS INT);
END;
GO

/* Written by the API AFTER SIS answered (or did not). Only an unfinished row is finished: a row is finished once. */
CREATE OR ALTER PROCEDURE sis.usp_SendLog_Finish
    @SendId       INT,
    @Outcome      VARCHAR(20),
    @HttpStatus   INT            = NULL,
    @Saved        BIT            = NULL,
    @ResponseJson NVARCHAR(MAX)  = NULL,
    @Message      NVARCHAR(2000) = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Outcome IS NULL OR @Outcome NOT IN ('Saved', 'NotSaved', 'Refused', 'NotAvailable', 'Lost', 'Error')
    BEGIN RAISERROR('A send to SIS ends as Saved, NotSaved, Refused, NotAvailable, Lost or Error.', 16, 1); RETURN; END

    UPDATE sis.SEND_LOG
    SET FinishedUtc = SYSUTCDATETIME(), Outcome = @Outcome, HttpStatus = @HttpStatus, Saved = @Saved,
        ResponseJson = LEFT(@ResponseJson, 64000), [Message] = LEFT(@Message, 2000)
    WHERE SendId = @SendId AND FinishedUtc IS NULL;
END;
GO

/* A worker that failed before or around a send: a finished Error row with the sentence (no host: nothing was sent). */
CREATE OR ALTER PROCEDURE sis.usp_SendLog_Error
    @Kind      VARCHAR(20),
    @Message   NVARCHAR(2000),
    @RunId     INT = NULL,
    @BookingId INT = NULL,
    @PaymentId INT = NULL,
    @UserId    INT = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Kind IS NULL OR @Kind NOT IN ('PayrollCheck', 'Payroll', 'BookingCheck', 'Booking', 'BookingPay', 'BookingCancel')
    BEGIN RAISERROR('A send to SIS must say what it is (PayrollCheck, Payroll, BookingCheck, Booking, BookingPay or BookingCancel).', 16, 1); RETURN; END

    INSERT INTO sis.SEND_LOG (Kind, RunId, BookingId, PaymentId, UserId, DryRun, FinishedUtc, Outcome, [Message])
    VALUES (@Kind, @RunId, @BookingId, @PaymentId, @UserId, 0, SYSUTCDATETIME(), 'Error', LEFT(@Message, 2000));
END;
GO

/* The last sends, newest first, with what a person calls the item: "Payroll November 2026" or the booking's MC- ref.
   Optionally of one run or one booking. Never the bodies (sis.usp_SendLog_Get has them). */
CREATE OR ALTER PROCEDURE sis.usp_SendLog_GetRecent
    @Take      INT = 20,
    @RunId     INT = NULL,
    @BookingId INT = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Take IS NULL OR @Take < 1 SET @Take = 20;
    IF @Take > 100 SET @Take = 100;

    SELECT TOP (@Take)
           s.SendId, s.Kind, s.RunId, s.PostingId, s.BookingId, b.BookingRef, s.PaymentId, s.UserId, u.Username AS UserName,
           s.StartedUtc, s.FinishedUtc, s.DryRun, s.Host, s.[Path], s.HttpStatus, s.Saved, s.Outcome, s.[Message],
           r.PeriodYearMonth AS RunPeriod, r.RunType
    FROM sis.SEND_LOG s
    LEFT JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = s.RunId
    LEFT JOIN booking.BOOKING b ON b.BookingId = s.BookingId
    LEFT JOIN security.[USER] u ON u.UserId = s.UserId
    WHERE (@RunId IS NULL OR s.RunId = @RunId)
      AND (@BookingId IS NULL OR s.BookingId = @BookingId)
    ORDER BY s.SendId DESC;
END;
GO

/* One send with its bodies. */
CREATE OR ALTER PROCEDURE sis.usp_SendLog_Get
    @SendId INT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SELECT s.SendId, s.Kind, s.RunId, s.PostingId, s.BookingId, b.BookingRef, s.PaymentId, s.UserId, u.Username AS UserName,
           s.StartedUtc, s.FinishedUtc, s.DryRun, s.Host, s.[Path], s.HttpStatus, s.Saved, s.Outcome, s.[Message],
           r.PeriodYearMonth AS RunPeriod, r.RunType, s.RequestJson, s.ResponseJson
    FROM sis.SEND_LOG s
    LEFT JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = s.RunId
    LEFT JOIN booking.BOOKING b ON b.BookingId = s.BookingId
    LEFT JOIN security.[USER] u ON u.UserId = s.UserId
    WHERE s.SendId = @SendId;
END;
GO

/* ==================================== 6. the branch map with SIS's codes ==================================== */
/* Two result sets.
   1. every HRMS branch with the SIS branch it is matched with (NULL = none), SIS's code, name and head-office flag as
      read when it was matched, and how many current employees it has today;
   2. "Employees with no branch go to" (the link's default SIS branch) and how many current employees have no branch
      today. */
CREATE OR ALTER PROCEDURE sis.usp_BranchMap_Get
    @Part VARCHAR(10) = NULL        -- 'branches' | 'noBranch': one result set only, for a SQL caller
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);

    IF ISNULL(@Part, 'branches') = 'branches'
    WITH staff AS (
        SELECT hr.fn_EmployeeBranchOn(e.EmployeeId, @Today) AS BranchId
        FROM hr.EMPLOYEE e
        WHERE e.IsDeleted = 0 AND e.HireDate <= @Today AND (e.TerminationDate IS NULL OR e.TerminationDate >= @Today)
    )
    SELECT b.BranchId, b.Name AS BranchName, CAST(ISNULL(b.IsActive, 1) AS BIT) AS BranchIsActive,
           m.SisBranchId, m.SisBranchCode, m.SisBranchName, CAST(ISNULL(m.SisIsHeadOffice, 0) AS BIT) AS SisIsHeadOffice,
           (SELECT COUNT(*) FROM staff s WHERE s.BranchId = b.BranchId) AS EmployeeCount
    FROM hr.BRANCH b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
    ORDER BY CASE WHEN ISNULL(b.IsActive, 1) = 1 THEN 0 ELSE 1 END, b.Name, b.BranchId;

    IF ISNULL(@Part, 'noBranch') = 'noBranch'
    SELECT l.DefaultSisBranchId, l.DefaultSisBranchCode, l.DefaultSisBranchName, CAST(ISNULL(l.DefaultSisIsHeadOffice, 0) AS BIT) AS DefaultSisIsHeadOffice,
           (SELECT COUNT(*) FROM hr.EMPLOYEE e
            WHERE e.IsDeleted = 0 AND e.HireDate <= @Today AND (e.TerminationDate IS NULL OR e.TerminationDate >= @Today)
              AND hr.fn_EmployeeBranchOn(e.EmployeeId, @Today) IS NULL) AS EmployeesWithoutBranch
    FROM payroll.SIS_LINK l
    WHERE l.LinkId = 1;
END;
GO

/* The WHOLE map at once, and (with @SetNoBranch = 1) "Employees with no branch go to":
   @MapJson = [{ "branchId": 2, "sisBranchId": 4, "sisBranchCode": "HAMRA", "sisBranchName": "Hamra", "isHeadOffice": false }, ...]
   An HRMS branch left out, or with no SIS branch, is not matched. Several HRMS branches may share one SIS branch. */
CREATE OR ALTER PROCEDURE sis.usp_BranchMap_Save
    @MapJson               NVARCHAR(MAX),
    @SetNoBranch           BIT           = 1,
    @NoBranchSisBranchId   INT           = NULL,
    @NoBranchSisBranchCode NVARCHAR(50)  = NULL,
    @NoBranchSisBranchName NVARCHAR(200) = NULL,
    @NoBranchIsHeadOffice  BIT           = NULL,
    @UserId                INT           = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @MapJson IS NULL OR ISJSON(@MapJson) = 0
    BEGIN RAISERROR('The branch matches could not be read.', 16, 1); RETURN; END

    DECLARE @map TABLE (BranchId INT NOT NULL PRIMARY KEY, SisBranchId INT NOT NULL, SisBranchCode NVARCHAR(50) NULL,
                        SisBranchName NVARCHAR(200) NULL, SisIsHeadOffice BIT NULL);
    DECLARE @bad NVARCHAR(400);

    IF EXISTS (SELECT 1 FROM OPENJSON(@MapJson) WITH (sisBranchCode NVARCHAR(4000) '$.sisBranchCode') j WHERE LEN(j.sisBranchCode) > 50)
    BEGIN RAISERROR('A SIS branch code can be at most 50 characters.', 16, 1); RETURN; END
    IF EXISTS (SELECT 1 FROM OPENJSON(@MapJson) WITH (sisBranchName NVARCHAR(4000) '$.sisBranchName') j WHERE LEN(j.sisBranchName) > 200)
    BEGIN RAISERROR('A SIS branch name can be at most 200 characters.', 16, 1); RETURN; END
    IF LEN(@NoBranchSisBranchCode) > 50
    BEGIN RAISERROR('A SIS branch code can be at most 50 characters.', 16, 1); RETURN; END

    BEGIN TRY
        INSERT INTO @map (BranchId, SisBranchId, SisBranchCode, SisBranchName, SisIsHeadOffice)
        SELECT j.branchId, j.sisBranchId, NULLIF(LTRIM(RTRIM(j.sisBranchCode)), N''), NULLIF(LTRIM(RTRIM(j.sisBranchName)), N''), ISNULL(j.isHeadOffice, 0)
        FROM OPENJSON(@MapJson) WITH (branchId INT '$.branchId', sisBranchId INT '$.sisBranchId', sisBranchCode NVARCHAR(50) '$.sisBranchCode',
                                      sisBranchName NVARCHAR(200) '$.sisBranchName', isHeadOffice BIT '$.isHeadOffice') j
        WHERE j.sisBranchId IS NOT NULL AND j.branchId IS NOT NULL;
    END TRY
    BEGIN CATCH
        RAISERROR('Each HRMS branch can be matched with one SIS branch only.', 16, 1); RETURN;
    END CATCH

    SELECT @bad = STRING_AGG(CAST(m.BranchId AS NVARCHAR(20)), N', ') FROM @map m
    WHERE NOT EXISTS (SELECT 1 FROM hr.BRANCH b WHERE b.BranchId = m.BranchId);
    IF @bad IS NOT NULL
    BEGIN RAISERROR('These HRMS branches do not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END
    IF EXISTS (SELECT 1 FROM @map WHERE SisBranchId <= 0) OR (@SetNoBranch = 1 AND @NoBranchSisBranchId <= 0)
    BEGIN RAISERROR('A SIS branch in the list is not a SIS branch. Read the SIS branches again.', 16, 1); RETURN; END

    SET @NoBranchSisBranchCode = NULLIF(LTRIM(RTRIM(@NoBranchSisBranchCode)), N'');
    SET @NoBranchSisBranchName = NULLIF(LTRIM(RTRIM(@NoBranchSisBranchName)), N'');

    BEGIN TRAN;
    DELETE m FROM payroll.SIS_BRANCH_MAP m WHERE NOT EXISTS (SELECT 1 FROM @map x WHERE x.BranchId = m.BranchId);
    UPDATE m SET SisBranchId = x.SisBranchId, SisBranchCode = x.SisBranchCode, SisBranchName = x.SisBranchName,
                 SisIsHeadOffice = x.SisIsHeadOffice, ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
    FROM payroll.SIS_BRANCH_MAP m JOIN @map x ON x.BranchId = m.BranchId
    WHERE m.SisBranchId <> x.SisBranchId OR ISNULL(m.SisBranchName, N'') <> ISNULL(x.SisBranchName, N'')
       OR ISNULL(m.SisBranchCode, N'') <> ISNULL(x.SisBranchCode, N'') OR ISNULL(m.SisIsHeadOffice, 0) <> ISNULL(x.SisIsHeadOffice, 0);
    INSERT INTO payroll.SIS_BRANCH_MAP (BranchId, SisBranchId, SisBranchName, SisBranchCode, SisIsHeadOffice, ModifiedByUserId)
    SELECT x.BranchId, x.SisBranchId, x.SisBranchName, x.SisBranchCode, x.SisIsHeadOffice, @UserId FROM @map x
    WHERE NOT EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP m WHERE m.BranchId = x.BranchId);

    IF @SetNoBranch = 1
        UPDATE payroll.SIS_LINK
        SET DefaultSisBranchId = @NoBranchSisBranchId,
            DefaultSisBranchCode = CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE @NoBranchSisBranchCode END,
            DefaultSisBranchName = CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE @NoBranchSisBranchName END,
            DefaultSisIsHeadOffice = CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE ISNULL(@NoBranchIsHeadOffice, 0) END,
            ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
        WHERE LinkId = 1
          AND (   ISNULL(DefaultSisBranchId, 0) <> ISNULL(@NoBranchSisBranchId, 0)
               OR ISNULL(DefaultSisBranchCode, N'') <> ISNULL(CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE @NoBranchSisBranchCode END, N'')
               OR ISNULL(DefaultSisBranchName, N'') <> ISNULL(CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE @NoBranchSisBranchName END, N'')
               OR ISNULL(DefaultSisIsHeadOffice, 0) <> ISNULL(CASE WHEN @NoBranchSisBranchId IS NULL THEN NULL ELSE @NoBranchIsHeadOffice END, 0));
    COMMIT;
END;
GO

/* The staff of a run whose branch on the period's last day is unknown (the "no branch" row of the run's costs), for the
   sentence "Give a branch to <names>, or choose where employees with no branch go." A pure read. */
CREATE OR ALTER PROCEDURE sis.usp_PayrollNoBranch_Get
    @PayrollRunId INT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @End DATE = (SELECT PeriodEnd FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId);
    SELECT ps.EmployeeId, ISNULL(e.FullName, CONCAT(N'Employee ', ps.EmployeeId)) AS FullName
    FROM payroll.PAYSLIP ps
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId
    WHERE ps.PayrollRunId = @PayrollRunId AND hr.fn_EmployeeBranchOn(ps.EmployeeId, @End) IS NULL
    ORDER BY e.FullName, ps.EmployeeId;
END;
GO

/* ==================================== 7. SIS's answer per row of a posting attempt ==================================== */
/* After the attempt is finished (its rows are written then): @ResultsJson = [{ "rowNo": 1, "sisAction": "error",
   "sisErrors": "date: You can only enter ...", "sisMessage": null }, ...]. Rows not named are left as they are. */
CREATE OR ALTER PROCEDURE sis.usp_PostingRows_SetResults
    @SisPostingId INT,
    @ResultsJson  NVARCHAR(MAX)
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ResultsJson IS NULL OR ISJSON(@ResultsJson) = 0
    BEGIN RAISERROR('SIS''s answers per row could not be read.', 16, 1); RETURN; END

    UPDATE r
    SET SisAction = LEFT(NULLIF(LTRIM(RTRIM(j.sisAction)), N''), 10),
        SisErrors = LEFT(NULLIF(j.sisErrors, N''), 2000),
        SisMessage = LEFT(NULLIF(j.sisMessage, N''), 400)
    FROM payroll.SIS_POSTING_ROW r
    JOIN OPENJSON(@ResultsJson) WITH (rowNo INT '$.rowNo', sisAction NVARCHAR(40) '$.sisAction', sisErrors NVARCHAR(4000) '$.sisErrors',
                                      sisMessage NVARCHAR(1000) '$.sisMessage') j ON j.rowNo = r.RowNo
    WHERE r.SisPostingId = @SisPostingId;
END;
GO

/* SIS's answers per row of every attempt of a run (merged by the API into the attempts' rows). */
CREATE OR ALTER PROCEDURE sis.usp_PostingRows_GetResults
    @PayrollRunId INT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SELECT r.SisPostingId, r.RowNo, r.SisAction, r.SisErrors, r.SisMessage
    FROM payroll.SIS_POSTING_ROW r
    JOIN payroll.SIS_POSTING p ON p.SisPostingId = r.SisPostingId
    WHERE p.PayrollRunId = @PayrollRunId AND (r.SisAction IS NOT NULL OR r.SisErrors IS NOT NULL OR r.SisMessage IS NOT NULL);
END;
GO

/* ==================================== 8. the payroll sweep ==================================== */
/* Approved runs with NO posting attempt at all, approved after this script first ran (sis.SETTINGS.InstalledAtUtc):
   what the approval's in-memory queue lost when the API restarted. An older run is never posted by itself (it may have
   been entered in SIS by hand): it keeps "Send again", which asks first. Oldest first. */
CREATE OR ALTER PROCEDURE sis.usp_PayrollSweep_GetDue
    @Take INT = 10
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @Since DATETIME2(3) = (SELECT InstalledAtUtc FROM sis.SETTINGS WHERE SettingsId = 1);
    IF @Since IS NULL RETURN;      -- not installed: nothing is posted by itself
    IF @Take IS NULL OR @Take < 1 SET @Take = 10;

    SELECT TOP (@Take) r.PayrollRunId, r.ApprovedByUserId, r.ApprovedAt AS ApprovedAtUtc
    FROM payroll.PAYROLL_RUN r
    WHERE r.[Status] = 'Approved' AND r.ApprovedAt >= @Since
      AND NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING p WHERE p.PayrollRunId = r.PayrollRunId)
    ORDER BY r.ApprovedAt, r.PayrollRunId;
END;
GO

/* ==================================== 9. BOOKINGS TO SIS: the tables ==================================== */
/* Nothing here changes a live booking table or procedure (trap 50): only new tables beside them, one small trigger that
   copies the Whish number the API puts on the session, and procedures of this script's own names. */

-- the switch, its first day and "Bookings belong to" (nullable: a database where this part is new reads them as off)
IF COL_LENGTH('sis.SETTINGS', 'BookingsOn') IS NULL
BEGIN
    ALTER TABLE sis.SETTINGS ADD BookingsOn BIT NULL;                -- "Send bookings to SIS" (NULL = off, the default)
    PRINT 'sis.SETTINGS.BookingsOn added';
END
GO
IF COL_LENGTH('sis.SETTINGS', 'BookingsFromDate') IS NULL
BEGIN
    ALTER TABLE sis.SETTINGS ADD BookingsFromDate DATE NULL;         -- the first day it was switched on (Beirut): bookings CREATED from that day are sent
    PRINT 'sis.SETTINGS.BookingsFromDate added';
END
GO
IF COL_LENGTH('sis.SETTINGS', 'BookingsBranchId') IS NULL
BEGIN
    ALTER TABLE sis.SETTINGS ADD BookingsBranchId INT NULL;          -- "Bookings belong to": the HRMS branch of a room with none (hr.BRANCH)
    PRINT 'sis.SETTINGS.BookingsBranchId added';
END
GO
IF COL_LENGTH('sis.SETTINGS', 'BookingsChangedByUserId') IS NULL
BEGIN
    ALTER TABLE sis.SETTINGS ADD BookingsChangedByUserId INT NULL, BookingsChangedAtUtc DATETIME2(3) NULL;
    PRINT 'sis.SETTINGS.BookingsChangedByUserId / BookingsChangedAtUtc added';
END
GO

-- the HRMS branch of each room (a new table: the live usp_Room_Upsert rewrites the whole ROOM row, so no column there)
IF OBJECT_ID('booking.ROOM_BRANCH') IS NULL
BEGIN
    CREATE TABLE booking.ROOM_BRANCH
    (
        RoomId           INT          NOT NULL CONSTRAINT PK_ROOM_BRANCH PRIMARY KEY,   -- booking.ROOM
        BranchId         INT          NOT NULL,                                          -- hr.BRANCH (no foreign key: an unused branch can still be deleted)
        ModifiedByUserId INT          NULL,
        ModifiedAtUtc    DATETIME2(3) NOT NULL CONSTRAINT DF_ROOM_BRANCH_Modified DEFAULT SYSUTCDATETIME()
    );
    PRINT 'booking.ROOM_BRANCH created';
END
GO

-- the SIS payment method NAME each HRMS payment method is sent as; no row = the default (the same name; Card (MPGS) -> Card)
IF OBJECT_ID('sis.PAYMENT_METHOD_MAP') IS NULL
BEGIN
    CREATE TABLE sis.PAYMENT_METHOD_MAP
    (
        PaymentMethodId  INT           NOT NULL CONSTRAINT PK_SIS_PAYMENT_METHOD_MAP PRIMARY KEY,   -- booking.PAYMENT_METHOD
        SisPaymentName   NVARCHAR(100) NOT NULL,
        ModifiedByUserId INT           NULL,
        ModifiedAtUtc    DATETIME2(3)  NOT NULL CONSTRAINT DF_SIS_PAYMENT_METHOD_MAP_Modified DEFAULT SYSUTCDATETIME()
    );
    PRINT 'sis.PAYMENT_METHOD_MAP created';
END
GO

-- THE WHISH TRANSACTION NUMBER of a payment or refund taken at the counter (an online Whish payment's number is its Whish
-- order id, BOOKING_PAYMENT.GatewayOrderId, MC-XXXXXXXX-A1). Written in the payment's own transaction by the trigger below.
-- Payments and refunds are counted apart: a refund may carry the number of the payment it gives back.
IF OBJECT_ID('booking.PAYMENT_WHISH') IS NULL
BEGIN
    CREATE TABLE booking.PAYMENT_WHISH
    (
        PaymentId     INT          NOT NULL CONSTRAINT PK_PAYMENT_WHISH PRIMARY KEY,
        TransactionNo VARCHAR(50)  NOT NULL,
        IsRefund      BIT          NOT NULL,
        ByUserId      INT          NULL,
        AtUtc         DATETIME2(3) NOT NULL CONSTRAINT DF_PAYMENT_WHISH_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT FK_PAYMENT_WHISH_Payment FOREIGN KEY (PaymentId) REFERENCES booking.BOOKING_PAYMENT (PaymentId) ON DELETE CASCADE
    );
    CREATE UNIQUE NONCLUSTERED INDEX UX_PAYMENT_WHISH_Number ON booking.PAYMENT_WHISH (IsRefund, TransactionNo);
    PRINT 'booking.PAYMENT_WHISH created';
END
GO

-- ONE ROW PER BOOKING SENT (or to send) TO SIS, created by the worker when it first sees the booking confirmed: the
-- invoice (Waiting | Sending | Posted | Refused | NotAvailable | Skipped) and the cancel (NULL | Waiting | Sending | Done | Refused).
IF OBJECT_ID('booking.SIS_BOOKING') IS NULL
BEGIN
    CREATE TABLE booking.SIS_BOOKING
    (
        BookingId           INT            NOT NULL CONSTRAINT PK_SIS_BOOKING PRIMARY KEY,
        BookingRef          VARCHAR(12)    NULL,          -- the MC- reference: the bookingId SIS knows it by
        [State]             VARCHAR(12)    NOT NULL CONSTRAINT DF_SIS_BOOKING_State DEFAULT 'Waiting',
        HeldReason          NVARCHAR(400)  NULL,          -- an HRMS problem stopped it (nothing sent); looked at again every minute
        ConfirmedUtc        DATETIME2(3)   NULL,          -- when it was confirmed, as first seen: the invoice's day (Beirut)
        ImportPaymentId     INT            NULL,          -- the payment that goes WITH the invoice (chosen once, at the first send)
        ImportFrozen        BIT            NOT NULL CONSTRAINT DF_SIS_BOOKING_Frozen DEFAULT 0,
        MaybeInSis          BIT            NOT NULL CONSTRAINT DF_SIS_BOOKING_Maybe DEFAULT 0,   -- an import's answer was lost
        SisInvoiceId        INT            NULL,
        SisInvoiceNumber    NVARCHAR(50)   NULL,
        LastMessage         NVARCHAR(2000) NULL,          -- the sentence shown (SIS's own words for a refusal; never a secret)
        LastSendId          INT            NULL,          -- sis.SEND_LOG
        Attempts            INT            NOT NULL CONSTRAINT DF_SIS_BOOKING_Attempts DEFAULT 0,   -- real imports sent
        RetryAfterUtc       DATETIME2(3)   NULL,          -- not sent again by the worker before this
        ClaimedUtc          DATETIME2(3)   NULL,
        LastTriedUtc        DATETIME2(3)   NULL,
        PostedUtc           DATETIME2(3)   NULL,
        CancelState         VARCHAR(10)    NULL,
        CancelMessage       NVARCHAR(2000) NULL,
        CancelRetryAfterUtc DATETIME2(3)   NULL,
        CancelClaimedUtc    DATETIME2(3)   NULL,
        CancelledInSisUtc   DATETIME2(3)   NULL,
        CancelSendId        INT            NULL,
        CreatedUtc          DATETIME2(3)   NOT NULL CONSTRAINT DF_SIS_BOOKING_Created DEFAULT SYSUTCDATETIME(),
        ModifiedUtc         DATETIME2(3)   NOT NULL CONSTRAINT DF_SIS_BOOKING_Modified DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_SIS_BOOKING_State CHECK ([State] IN ('Waiting', 'Sending', 'Posted', 'Refused', 'NotAvailable', 'Skipped')),
        CONSTRAINT CK_SIS_BOOKING_Cancel CHECK (CancelState IS NULL OR CancelState IN ('Waiting', 'Sending', 'Done', 'Refused')),
        CONSTRAINT FK_SIS_BOOKING_Booking FOREIGN KEY (BookingId) REFERENCES booking.BOOKING (BookingId) ON DELETE CASCADE
    );
    PRINT 'booking.SIS_BOOKING created';
END
GO

-- ONE ROW PER PAYMENT of a booking sent to SIS (refunds are not sent: SIS has no route for them):
-- Waiting | Sending | WithInvoice (went with the invoice) | Posted (its own SIS receipt) | Refused | Lost (never sent again by
-- itself: it could be recorded twice) | Skipped (its booking was cancelled before it was sent).
IF OBJECT_ID('booking.SIS_BOOKING_PAYMENT') IS NULL
BEGIN
    CREATE TABLE booking.SIS_BOOKING_PAYMENT
    (
        PaymentId        INT            NOT NULL CONSTRAINT PK_SIS_BOOKING_PAYMENT PRIMARY KEY,
        BookingId        INT            NOT NULL,
        [State]          VARCHAR(12)    NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_State DEFAULT 'Waiting',
        SisPaymentNumber NVARCHAR(50)   NULL,
        LastMessage      NVARCHAR(2000) NULL,
        LastSendId       INT            NULL,
        Attempts         INT            NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Attempts DEFAULT 0,
        ClaimedUtc       DATETIME2(3)   NULL,
        LastTriedUtc     DATETIME2(3)   NULL,
        PostedUtc        DATETIME2(3)   NULL,
        CreatedUtc       DATETIME2(3)   NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Created DEFAULT SYSUTCDATETIME(),
        ModifiedUtc      DATETIME2(3)   NOT NULL CONSTRAINT DF_SIS_BOOKING_PAYMENT_Modified DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_SIS_BOOKING_PAYMENT_State CHECK ([State] IN ('Waiting', 'Sending', 'WithInvoice', 'Posted', 'Refused', 'Lost', 'Skipped')),
        CONSTRAINT FK_SIS_BOOKING_PAYMENT_Payment FOREIGN KEY (PaymentId) REFERENCES booking.BOOKING_PAYMENT (PaymentId) ON DELETE CASCADE
    );
    CREATE NONCLUSTERED INDEX IX_SIS_BOOKING_PAYMENT_Booking ON booking.SIS_BOOKING_PAYMENT (BookingId, PaymentId);
    PRINT 'booking.SIS_BOOKING_PAYMENT created';
END
GO

/* THE WHISH NUMBER, IN THE PAYMENT'S OWN TRANSACTION. The live booking.usp_Payment_Add and usp_Refund_Add are not changed
   (trap 50) and give back no number of their own to tie a side row to safely, so the API puts the number on the session
   (SESSION_CONTEXT N'WhishTransactionNo', on the same open connection, written NULL afterwards) and this trigger copies it
   onto the ONE payment row the call inserted. Nothing else ever sets that key, so for every other writer (the website's
   payments, the live procedures, imports) the trigger returns before touching anything. It returns no result set (trap 10),
   raises nothing itself, ignores a statement that inserted several rows, and never writes a payment's number twice. The
   one way it can fail is the unique index: the same number recorded by another payment that committed meanwhile (the API
   asks first, so only a race gets there) - and then the payment is refused as a whole, which is exactly what a duplicate
   must get (the API answers 409). */
CREATE OR ALTER TRIGGER booking.trg_BOOKING_PAYMENT_WhishNo ON booking.BOOKING_PAYMENT AFTER INSERT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @No VARCHAR(50) = LTRIM(RTRIM(TRY_CONVERT(VARCHAR(50), SESSION_CONTEXT(N'WhishTransactionNo'))));
    IF @No IS NULL OR @No = '' RETURN;
    IF (SELECT COUNT(*) FROM inserted) <> 1 RETURN;

    INSERT INTO booking.PAYMENT_WHISH (PaymentId, TransactionNo, IsRefund, ByUserId)
    SELECT i.PaymentId, @No, i.IsRefund, i.ReceivedByUserId
    FROM inserted i
    WHERE NOT EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH w WHERE w.PaymentId = i.PaymentId);
END;
GO

/* ==================================== 10. BOOKINGS TO SIS: the procedures ==================================== */

/* The payment (or refund) that already carries a Whish transaction number, if any: a counter number (PAYMENT_WHISH) or an
   online Whish payment's order id (GatewayOrderId of a line paid with the method Whish). Payments and refunds apart. */
CREATE OR ALTER PROCEDURE booking.usp_WhishNumber_Find
    @TransactionNo VARCHAR(50),
    @IsRefund      BIT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SET @TransactionNo = LTRIM(RTRIM(@TransactionNo));
    SELECT TOP (1) p.PaymentId, p.BookingId, b.BookingRef, p.Amount, p.IsRefund, p.PaidUtc, b.CurrencyCode
    FROM booking.BOOKING_PAYMENT p
    JOIN booking.BOOKING b ON b.BookingId = p.BookingId
    LEFT JOIN booking.PAYMENT_WHISH w ON w.PaymentId = p.PaymentId
    LEFT JOIN booking.PAYMENT_METHOD m ON m.PaymentMethodId = p.PaymentMethodId
    WHERE p.IsRefund = ISNULL(@IsRefund, 0)
      AND (w.TransactionNo = @TransactionNo OR (m.Name = N'Whish' AND p.GatewayOrderId = @TransactionNo))
    ORDER BY p.PaymentId;
END;
GO

/* The fallback when the trigger did not store a payment's number (it should always have): written once, never replaced. */
CREATE OR ALTER PROCEDURE booking.usp_WhishNumber_Set
    @PaymentId     INT,
    @TransactionNo VARCHAR(50),
    @UserId        INT = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SET @TransactionNo = LTRIM(RTRIM(@TransactionNo));
    IF @TransactionNo IS NULL OR @TransactionNo = '' RETURN;
    INSERT INTO booking.PAYMENT_WHISH (PaymentId, TransactionNo, IsRefund, ByUserId)
    SELECT p.PaymentId, @TransactionNo, p.IsRefund, @UserId
    FROM booking.BOOKING_PAYMENT p
    WHERE p.PaymentId = @PaymentId AND NOT EXISTS (SELECT 1 FROM booking.PAYMENT_WHISH w WHERE w.PaymentId = p.PaymentId);
END;
GO

/* Settings > SIS link > Bookings. Four result sets:
   1. the switch, its first day, "Bookings belong to", who changed it last;
   2. every room with its HRMS branch;
   3. every payment method with its saved SIS name (NULL = the default, worked out by the API);
   4. the counts of the bookings' states (of bookings created from the first day). */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_GetSettings
    @Part VARCHAR(10) = NULL        -- 'settings' | 'rooms' | 'methods' | 'counts': one result set only, for a SQL caller
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @From DATE = (SELECT BookingsFromDate FROM sis.SETTINGS WHERE SettingsId = 1);
    DECLARE @FromUtc DATETIME2(3) = CASE WHEN @From IS NULL THEN NULL
        ELSE CAST(CAST(@From AS DATETIME2(3)) AT TIME ZONE 'Middle East Standard Time' AT TIME ZONE 'UTC' AS DATETIME2(3)) END;

    IF ISNULL(@Part, 'settings') = 'settings'
    SELECT CAST(ISNULL(s.BookingsOn, 0) AS BIT) AS BookingsOn, s.BookingsFromDate, s.BookingsBranchId, br.Name AS BookingsBranchName,
           s.BookingsChangedAtUtc, u.Username AS BookingsChangedBy
    FROM sis.SETTINGS s
    LEFT JOIN hr.BRANCH br ON br.BranchId = s.BookingsBranchId
    LEFT JOIN security.[USER] u ON u.UserId = s.BookingsChangedByUserId
    WHERE s.SettingsId = 1;

    IF ISNULL(@Part, 'rooms') = 'rooms'
    SELECT r.RoomId, r.Code, r.Name, CAST(r.IsActive AS BIT) AS IsActive, rb.BranchId, br.Name AS BranchName
    FROM booking.ROOM r
    LEFT JOIN booking.ROOM_BRANCH rb ON rb.RoomId = r.RoomId
    LEFT JOIN hr.BRANCH br ON br.BranchId = rb.BranchId
    ORDER BY CASE WHEN r.IsActive = 1 THEN 0 ELSE 1 END, r.SortOrder, r.Name, r.RoomId;

    IF ISNULL(@Part, 'methods') = 'methods'
    SELECT m.PaymentMethodId, m.Name, CAST(m.IsOnline AS BIT) AS IsOnline, CAST(m.IsActive AS BIT) AS IsActive, mm.SisPaymentName
    FROM booking.PAYMENT_METHOD m
    LEFT JOIN sis.PAYMENT_METHOD_MAP mm ON mm.PaymentMethodId = m.PaymentMethodId
    ORDER BY CASE WHEN m.IsActive = 1 THEN 0 ELSE 1 END, m.PaymentMethodId;

    IF ISNULL(@Part, 'counts') = 'counts'
    SELECT SUM(CASE WHEN sb.[State] = 'Posted' THEN 1 ELSE 0 END) AS Posted,
           SUM(CASE WHEN sb.[State] IN ('Waiting', 'Sending') AND sb.HeldReason IS NULL THEN 1 ELSE 0 END) AS Waiting,
           SUM(CASE WHEN sb.[State] = 'Waiting' AND sb.HeldReason IS NOT NULL THEN 1 ELSE 0 END) AS NotReady,
           SUM(CASE WHEN sb.[State] = 'Refused' THEN 1 ELSE 0 END) AS Refused,
           SUM(CASE WHEN sb.[State] = 'NotAvailable' THEN 1 ELSE 0 END) AS NotAvailable,
           SUM(CASE WHEN sb.[State] = 'Refused' OR sb.CancelState = 'Refused' OR pa.PaymentId IS NOT NULL THEN 1 ELSE 0 END) AS Attention
    FROM booking.SIS_BOOKING sb
    JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
    OUTER APPLY (SELECT TOP (1) sp.PaymentId FROM booking.SIS_BOOKING_PAYMENT sp
                 WHERE sp.BookingId = sb.BookingId AND sp.[State] IN ('Refused', 'Lost')) pa
    WHERE @FromUtc IS NOT NULL AND b.CreatedUtc >= @FromUtc;
END;
GO

/* Saves the bookings part of the SIS link, all of it at once:
   @RoomsJson   = [{ "roomId": 1, "branchId": 3 }, ...]          a room left out, or with no branch, has none of its own
   @MethodsJson = [{ "paymentMethodId": 3, "sisName": "Whish" }]  blank or left out = the default
   Switched on for the first time: the first day becomes today (Beirut); it is kept afterwards (off and on again sends the
   bookings made meanwhile too). */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_SaveSettings
    @On          BIT,
    @BranchId    INT           = NULL,
    @RoomsJson   NVARCHAR(MAX) = NULL,
    @MethodsJson NVARCHAR(MAX) = NULL,
    @UserId      INT           = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @bad NVARCHAR(400);
    DECLARE @rooms TABLE (RoomId INT NOT NULL PRIMARY KEY, BranchId INT NULL);
    DECLARE @methods TABLE (PaymentMethodId INT NOT NULL PRIMARY KEY, SisName NVARCHAR(4000) NULL);

    IF (@RoomsJson IS NOT NULL AND ISJSON(@RoomsJson) = 0) OR (@MethodsJson IS NOT NULL AND ISJSON(@MethodsJson) = 0)
    BEGIN RAISERROR('The bookings settings could not be read.', 16, 1); RETURN; END
    IF @BranchId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId)
    BEGIN SET @bad = CAST(@BranchId AS NVARCHAR(20)); RAISERROR('This HRMS branch does not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END

    BEGIN TRY
        INSERT INTO @rooms (RoomId, BranchId)
        SELECT j.roomId, j.branchId FROM OPENJSON(ISNULL(@RoomsJson, N'[]')) WITH (roomId INT '$.roomId', branchId INT '$.branchId') j
        WHERE j.roomId IS NOT NULL;
        INSERT INTO @methods (PaymentMethodId, SisName)
        SELECT j.paymentMethodId, NULLIF(LTRIM(RTRIM(j.sisName)), N'')
        FROM OPENJSON(ISNULL(@MethodsJson, N'[]')) WITH (paymentMethodId INT '$.paymentMethodId', sisName NVARCHAR(4000) '$.sisName') j
        WHERE j.paymentMethodId IS NOT NULL;
    END TRY
    BEGIN CATCH
        RAISERROR('Each room and each payment method can be listed once only.', 16, 1); RETURN;
    END CATCH

    SELECT @bad = STRING_AGG(CAST(x.RoomId AS NVARCHAR(20)), N', ') FROM @rooms x WHERE NOT EXISTS (SELECT 1 FROM booking.ROOM r WHERE r.RoomId = x.RoomId);
    IF @bad IS NOT NULL BEGIN RAISERROR('This room does not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END
    SELECT @bad = STRING_AGG(CAST(x.BranchId AS NVARCHAR(20)), N', ') FROM @rooms x
    WHERE x.BranchId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.BRANCH b WHERE b.BranchId = x.BranchId);
    IF @bad IS NOT NULL BEGIN RAISERROR('This HRMS branch does not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END
    SELECT @bad = STRING_AGG(CAST(x.PaymentMethodId AS NVARCHAR(20)), N', ') FROM @methods x
    WHERE NOT EXISTS (SELECT 1 FROM booking.PAYMENT_METHOD m WHERE m.PaymentMethodId = x.PaymentMethodId);
    IF @bad IS NOT NULL BEGIN RAISERROR('This payment method does not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END
    IF EXISTS (SELECT 1 FROM @methods WHERE LEN(SisName) > 100)
    BEGIN RAISERROR('A SIS payment method name can be at most 100 characters.', 16, 1); RETURN; END

    DECLARE @Today DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE);

    BEGIN TRAN;
    UPDATE sis.SETTINGS
    SET BookingsOn = ISNULL(@On, 0),
        BookingsFromDate = CASE WHEN ISNULL(@On, 0) = 1 AND BookingsFromDate IS NULL THEN @Today ELSE BookingsFromDate END,
        BookingsBranchId = @BranchId,
        BookingsChangedByUserId = @UserId, BookingsChangedAtUtc = SYSUTCDATETIME()
    WHERE SettingsId = 1;

    DELETE rb FROM booking.ROOM_BRANCH rb WHERE NOT EXISTS (SELECT 1 FROM @rooms x WHERE x.RoomId = rb.RoomId AND x.BranchId IS NOT NULL);
    UPDATE rb SET BranchId = x.BranchId, ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
    FROM booking.ROOM_BRANCH rb JOIN @rooms x ON x.RoomId = rb.RoomId
    WHERE x.BranchId IS NOT NULL AND rb.BranchId <> x.BranchId;
    INSERT INTO booking.ROOM_BRANCH (RoomId, BranchId, ModifiedByUserId)
    SELECT x.RoomId, x.BranchId, @UserId FROM @rooms x
    WHERE x.BranchId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM booking.ROOM_BRANCH rb WHERE rb.RoomId = x.RoomId);

    DELETE mm FROM sis.PAYMENT_METHOD_MAP mm WHERE NOT EXISTS (SELECT 1 FROM @methods x WHERE x.PaymentMethodId = mm.PaymentMethodId AND x.SisName IS NOT NULL);
    UPDATE mm SET SisPaymentName = x.SisName, ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
    FROM sis.PAYMENT_METHOD_MAP mm JOIN @methods x ON x.PaymentMethodId = mm.PaymentMethodId
    WHERE x.SisName IS NOT NULL AND mm.SisPaymentName <> x.SisName COLLATE Latin1_General_BIN2;
    INSERT INTO sis.PAYMENT_METHOD_MAP (PaymentMethodId, SisPaymentName, ModifiedByUserId)
    SELECT x.PaymentMethodId, x.SisName, @UserId FROM @methods x
    WHERE x.SisName IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sis.PAYMENT_METHOD_MAP mm WHERE mm.PaymentMethodId = x.PaymentMethodId);
    COMMIT;
END;
GO

/* THE WORKER'S LOOK AT THE DATA (every minute while "Send bookings to SIS" is on). Nothing is queued by triggers: what to
   send is derived from the bookings themselves, so no writer - live, website or staff - can be missed.
   1. a booking CREATED on or after the first day, now Confirmed or Completed (or a no-show known to have been confirmed:
      a staff booking, or one an online payment confirmed; a no-show that already has its row keeps it and its invoice),
      gets its row (Waiting), with the moment it was confirmed: its online payment's confirmation, else its
      decision while it is Confirmed, else its creation (a manual booking is confirmed when it is made). While SIS lacks
      the bookings (a booking NotAvailable whose hour is not over), a new row joins that wait instead (one send an hour);
   2. every payment (not a refund) of a booking with a row gets its row (Skipped when the booking's row is Skipped);
   3. a booking cancelled before anything reached SIS is Skipped, with its payments (never sent);
   4. a posted booking now Cancelled gets its cancel (Waiting). */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_Sync
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @On BIT, @From DATE;
    SELECT @On = ISNULL(BookingsOn, 0), @From = BookingsFromDate FROM sis.SETTINGS WHERE SettingsId = 1;
    IF ISNULL(@On, 0) = 0 OR @From IS NULL RETURN;
    DECLARE @FromUtc DATETIME2(3) = CAST(CAST(@From AS DATETIME2(3)) AT TIME ZONE 'Middle East Standard Time' AT TIME ZONE 'UTC' AS DATETIME2(3));
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME();
    DECLARE @WaitUntil DATETIME2(3), @WaitMessage NVARCHAR(2000);
    SELECT TOP (1) @WaitUntil = RetryAfterUtc, @WaitMessage = LastMessage
    FROM booking.SIS_BOOKING WHERE [State] = 'NotAvailable' AND RetryAfterUtc > @Now ORDER BY RetryAfterUtc DESC;

    INSERT INTO booking.SIS_BOOKING (BookingId, BookingRef, [State], ConfirmedUtc, RetryAfterUtc, LastMessage)
    SELECT b.BookingId, b.BookingRef, CASE WHEN @WaitUntil IS NULL THEN 'Waiting' ELSE 'NotAvailable' END,
           COALESCE(b.PaidConfirmedUtc, CASE WHEN b.[Status] = 'Confirmed' THEN b.DecidedUtc END, b.CreatedUtc),
           @WaitUntil, @WaitMessage
    FROM booking.BOOKING b
    WHERE b.CreatedUtc >= @FromUtc
      AND (   b.[Status] IN ('Confirmed', 'Completed')
           -- a no-show only when it is known to have been confirmed: a staff booking opens Confirmed, an online payment
           -- confirmed it. A website booking marked no-show while still Pending was never confirmed: never sent (review E-1)
           OR (b.[Status] = 'NoShow' AND (b.PaidConfirmedUtc IS NOT NULL OR b.[Source] = 'Manual')))
      AND NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING sb WHERE sb.BookingId = b.BookingId);

    -- cancelled before anything reached SIS (no import possibly saved): never sent
    UPDATE sb
    SET [State] = 'Skipped', HeldReason = NULL, RetryAfterUtc = NULL, ModifiedUtc = @Now,
        LastMessage = N'Cancelled before it was sent to SIS: nothing was sent.'
    FROM booking.SIS_BOOKING sb
    JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
    WHERE b.[Status] = 'Cancelled' AND sb.[State] IN ('Waiting', 'Refused', 'NotAvailable') AND sb.MaybeInSis = 0;

    INSERT INTO booking.SIS_BOOKING_PAYMENT (PaymentId, BookingId, [State], LastMessage)
    SELECT p.PaymentId, p.BookingId, CASE WHEN sb.[State] = 'Skipped' THEN 'Skipped' ELSE 'Waiting' END,
           CASE WHEN sb.[State] = 'Skipped' THEN N'Its booking was cancelled before it was sent to SIS: nothing was sent.' END
    FROM booking.BOOKING_PAYMENT p
    JOIN booking.SIS_BOOKING sb ON sb.BookingId = p.BookingId
    WHERE p.IsRefund = 0 AND NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT sp WHERE sp.PaymentId = p.PaymentId);

    UPDATE sp
    SET [State] = 'Skipped', ModifiedUtc = @Now, LastMessage = N'Its booking was cancelled before it was sent to SIS: nothing was sent.'
    FROM booking.SIS_BOOKING_PAYMENT sp
    JOIN booking.SIS_BOOKING sb ON sb.BookingId = sp.BookingId
    WHERE sb.[State] = 'Skipped' AND sp.[State] = 'Waiting';

    UPDATE sb
    SET CancelState = 'Waiting', CancelMessage = NULL, ModifiedUtc = @Now
    FROM booking.SIS_BOOKING sb
    JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
    WHERE b.[Status] = 'Cancelled' AND sb.[State] = 'Posted' AND sb.CancelState IS NULL;
END;
GO

/* The bookings with something due now (the invoice, a payment, the cancel), oldest first, of bookings created from the
   first day only (a test copy moves that day, so production's bookings are never sent from it). A Waiting invoice held by
   an HRMS problem is due every minute (looked at again; nothing is sent while the problem stands). */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_GetDue
    @Take INT = 50
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @On BIT, @From DATE;
    SELECT @On = ISNULL(BookingsOn, 0), @From = BookingsFromDate FROM sis.SETTINGS WHERE SettingsId = 1;
    IF ISNULL(@On, 0) = 0 OR @From IS NULL RETURN;
    IF @Take IS NULL OR @Take < 1 SET @Take = 50;
    DECLARE @FromUtc DATETIME2(3) = CAST(CAST(@From AS DATETIME2(3)) AT TIME ZONE 'Middle East Standard Time' AT TIME ZONE 'UTC' AS DATETIME2(3));
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME(), @Stale DATETIME2(3) = DATEADD(MINUTE, -15, SYSUTCDATETIME());

    SELECT TOP (@Take) sb.BookingId
    FROM booking.SIS_BOOKING sb
    JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
    WHERE b.CreatedUtc >= @FromUtc
      -- a new invoice waits two minutes after it was first seen, so that a payment taken at the desk right after a staff
      -- booking goes with it (a person's Send again does not wait)
      AND (   (sb.[State] = 'Waiting' AND (sb.RetryAfterUtc IS NULL OR sb.RetryAfterUtc <= @Now) AND sb.CreatedUtc <= DATEADD(MINUTE, -2, @Now))
           OR (sb.[State] = 'NotAvailable' AND (sb.RetryAfterUtc IS NULL OR sb.RetryAfterUtc <= @Now))
           OR (sb.[State] = 'Sending' AND sb.ClaimedUtc < @Stale)
           OR (sb.[State] = 'Posted' AND EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT sp
                                                 WHERE sp.BookingId = sb.BookingId AND sp.PaymentId <> ISNULL(sb.ImportPaymentId, 0)
                                                   AND (sp.[State] = 'Waiting' OR (sp.[State] = 'Sending' AND sp.ClaimedUtc < @Stale))))
           OR (sb.CancelState = 'Waiting' AND (sb.CancelRetryAfterUtc IS NULL OR sb.CancelRetryAfterUtc <= @Now))
           OR (sb.CancelState = 'Sending' AND sb.CancelClaimedUtc < @Stale))
    ORDER BY CASE WHEN sb.[State] = 'Waiting' AND sb.HeldReason IS NOT NULL THEN 1 ELSE 0 END, sb.BookingId;
END;
GO

/* One booking as the SIS part needs it. Two result sets:
   1. the booking (room, guest, money, status), the room's HRMS branch, the bookings settings and its SIS row (HasRow = 0
      and NULLs when it has none yet); no row at all when the booking does not exist;
   2. every payment line (refunds too) with its method, its Whish number (a counter number, or an online Whish payment's
      order id), the saved SIS payment name (NULL = the default) and its SIS row. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_Get
    @BookingId INT
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    SELECT b.BookingId, b.BookingRef, b.[Status] AS BookingStatus, b.Source, b.RoomId, r.Code AS RoomCode, r.Name AS RoomName,
           b.BookDate, b.StartMin, b.EndMin, b.Persons, b.GuestName, b.GuestPhone, b.TotalAmount, b.CurrencyCode,
           b.CreatedUtc, b.PaidConfirmedUtc, b.DecidedUtc, b.CancelReason, b.CancelledBy,
           rb.BranchId AS RoomBranchId, rbr.Name AS RoomBranchName,
           CAST(ISNULL(s.BookingsOn, 0) AS BIT) AS BookingsOn, s.BookingsFromDate, s.BookingsBranchId, dbr.Name AS BookingsBranchName,
           CAST(CASE WHEN sb.BookingId IS NULL THEN 0 ELSE 1 END AS BIT) AS HasRow,
           sb.[State], sb.HeldReason, sb.ConfirmedUtc, sb.ImportPaymentId, CAST(ISNULL(sb.ImportFrozen, 0) AS BIT) AS ImportFrozen,
           CAST(ISNULL(sb.MaybeInSis, 0) AS BIT) AS MaybeInSis, sb.SisInvoiceId, sb.SisInvoiceNumber, sb.LastMessage, sb.LastSendId,
           ISNULL(sb.Attempts, 0) AS Attempts, sb.RetryAfterUtc, sb.ClaimedUtc, sb.LastTriedUtc, sb.PostedUtc,
           sb.CancelState, sb.CancelMessage, sb.CancelRetryAfterUtc, sb.CancelClaimedUtc, sb.CancelledInSisUtc
    FROM booking.BOOKING b
    JOIN booking.ROOM r ON r.RoomId = b.RoomId
    LEFT JOIN booking.ROOM_BRANCH rb ON rb.RoomId = b.RoomId
    LEFT JOIN hr.BRANCH rbr ON rbr.BranchId = rb.BranchId
    LEFT JOIN booking.SIS_BOOKING sb ON sb.BookingId = b.BookingId
    CROSS JOIN sis.SETTINGS s
    LEFT JOIN hr.BRANCH dbr ON dbr.BranchId = s.BookingsBranchId
    WHERE b.BookingId = @BookingId AND s.SettingsId = 1;

    SELECT p.PaymentId, p.Amount, CAST(p.IsRefund AS BIT) AS IsRefund, p.PaymentMethodId, m.Name AS MethodName,
           CAST(ISNULL(m.IsOnline, 0) AS BIT) AS IsOnline, p.Reference, p.PaidUtc, p.CurrencyCode, p.GatewayOrderId,
           COALESCE(w.TransactionNo, CASE WHEN m.Name = N'Whish' AND p.GatewayOrderId IS NOT NULL THEN p.GatewayOrderId END) AS WhishTransactionNo,
           mm.SisPaymentName,
           sp.[State] AS SisState, sp.SisPaymentNumber, sp.LastMessage AS SisMessage, sp.LastSendId AS SisLastSendId,
           ISNULL(sp.Attempts, 0) AS SisAttempts, sp.LastTriedUtc AS SisLastTriedUtc, sp.PostedUtc AS SisPostedUtc, sp.ClaimedUtc AS SisClaimedUtc
    FROM booking.BOOKING_PAYMENT p
    LEFT JOIN booking.PAYMENT_METHOD m ON m.PaymentMethodId = p.PaymentMethodId
    LEFT JOIN booking.PAYMENT_WHISH w ON w.PaymentId = p.PaymentId
    LEFT JOIN sis.PAYMENT_METHOD_MAP mm ON mm.PaymentMethodId = p.PaymentMethodId
    LEFT JOIN booking.SIS_BOOKING_PAYMENT sp ON sp.PaymentId = p.PaymentId
    WHERE p.BookingId = @BookingId
    ORDER BY p.PaymentId;
END;
GO

/* Claims one part of a booking for a send (@Part 'import' | 'pay' | 'cancel'): @Claimed = 1 when this caller may send it now.
   A part another caller holds (Sending, less than 15 minutes) is not claimed. A send that stopped half-way (Sending for
   15 minutes: the server restarted) is taken again for the invoice (its answer counts as lost: sending it again is safe,
   SIS says skip) and the cancel; a payment's becomes Lost and is NOT sent again by itself (it could be recorded twice).
   The invoice's first claim also chooses, ONCE, the payment that goes with it (the first payment not yet sent):
   @ImportPaymentId. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_Claim
    @BookingId       INT,
    @Part            VARCHAR(10),
    @PaymentId       INT = NULL,
    @Claimed         BIT = 0 OUTPUT,
    @ImportPaymentId INT = NULL OUTPUT
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @Claimed = 0; SET @ImportPaymentId = NULL;
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME(), @Stale DATETIME2(3) = DATEADD(MINUTE, -15, SYSUTCDATETIME());

    IF @Part = 'import'
    BEGIN
        UPDATE sb
        SET MaybeInSis = CASE WHEN sb.[State] = 'Sending' THEN 1 ELSE sb.MaybeInSis END,
            ImportPaymentId = CASE WHEN sb.ImportFrozen = 1 THEN sb.ImportPaymentId
                                   ELSE (SELECT MIN(sp.PaymentId) FROM booking.SIS_BOOKING_PAYMENT sp
                                         JOIN booking.BOOKING_PAYMENT p ON p.PaymentId = sp.PaymentId
                                         WHERE sp.BookingId = sb.BookingId AND sp.[State] = 'Waiting' AND p.Amount > 0) END,
            ImportFrozen = 1,
            [State] = 'Sending', ClaimedUtc = @Now, ModifiedUtc = @Now,
            @ImportPaymentId = CASE WHEN sb.ImportFrozen = 1 THEN sb.ImportPaymentId
                                    ELSE (SELECT MIN(sp.PaymentId) FROM booking.SIS_BOOKING_PAYMENT sp
                                          JOIN booking.BOOKING_PAYMENT p ON p.PaymentId = sp.PaymentId
                                          WHERE sp.BookingId = sb.BookingId AND sp.[State] = 'Waiting' AND p.Amount > 0) END
        FROM booking.SIS_BOOKING sb
        WHERE sb.BookingId = @BookingId
          AND (   (sb.[State] IN ('Waiting', 'NotAvailable') AND (sb.RetryAfterUtc IS NULL OR sb.RetryAfterUtc <= @Now))
               OR (sb.[State] = 'Sending' AND sb.ClaimedUtc < @Stale));
        SET @Claimed = CASE WHEN @@ROWCOUNT > 0 THEN 1 ELSE 0 END;
        RETURN;
    END

    IF @Part = 'pay'
    BEGIN
        UPDATE sp
        SET [State] = 'Lost', ClaimedUtc = NULL, ModifiedUtc = @Now,
            LastMessage = N'The HRMS stopped before SIS answered. Answer lost: check the payment in SIS before sending it again.'
        FROM booking.SIS_BOOKING_PAYMENT sp
        WHERE sp.PaymentId = @PaymentId AND sp.BookingId = @BookingId AND sp.[State] = 'Sending' AND sp.ClaimedUtc < @Stale;

        UPDATE sp
        SET [State] = 'Sending', ClaimedUtc = @Now, ModifiedUtc = @Now
        FROM booking.SIS_BOOKING_PAYMENT sp
        JOIN booking.SIS_BOOKING sb ON sb.BookingId = sp.BookingId
        WHERE sp.PaymentId = @PaymentId AND sp.BookingId = @BookingId AND sp.[State] = 'Waiting'
          AND sb.[State] = 'Posted' AND sp.PaymentId <> ISNULL(sb.ImportPaymentId, 0);
        SET @Claimed = CASE WHEN @@ROWCOUNT > 0 THEN 1 ELSE 0 END;
        RETURN;
    END

    IF @Part = 'cancel'
    BEGIN
        UPDATE sb
        SET CancelState = 'Sending', CancelClaimedUtc = @Now, ModifiedUtc = @Now
        FROM booking.SIS_BOOKING sb
        WHERE sb.BookingId = @BookingId AND sb.[State] = 'Posted'
          AND (   (sb.CancelState = 'Waiting' AND (sb.CancelRetryAfterUtc IS NULL OR sb.CancelRetryAfterUtc <= @Now))
               OR (sb.CancelState = 'Sending' AND sb.CancelClaimedUtc < @Stale))
          -- the payments go first: none of this booking is waiting or being sent
          AND NOT EXISTS (SELECT 1 FROM booking.SIS_BOOKING_PAYMENT sp WHERE sp.BookingId = sb.BookingId
                          AND sp.PaymentId <> ISNULL(sb.ImportPaymentId, 0) AND sp.[State] IN ('Waiting', 'Sending'));
        SET @Claimed = CASE WHEN @@ROWCOUNT > 0 THEN 1 ELSE 0 END;
        RETURN;
    END

    RAISERROR('A part of a booking sent to SIS is import, pay or cancel.', 16, 1);
END;
GO

/* How the invoice's send ended (only a claimed row: State Sending). @Outcome:
     Posted        SIS has it (saved, or "skip": it had it already); the payment that went with it -> @ImportPaymentState
                   (NULL: no payment was in the row - the one chosen, if any, stays Waiting and goes through /pay)
     Lost          no usable answer: Waiting again after @RetryAfterSeconds, MaybeInSis (sending again is safe: SIS says skip)
     Refused       SIS said no: waits for a person (Send again)
     NotAvailable  SIS answered 404: tried again after @RetryAfterSeconds (an hour)
     Held          an HRMS problem stopped it before anything was sent: Waiting, looked at again every minute
     Retry         nothing reached SIS for sure (the check's answer was lost, SIS's limit of requests, the log could not
                   be written): Waiting again after @RetryAfterSeconds, nothing else changed
     Skipped       never to be sent (a total of 0)
   @RealSent = 1 when the real import was sent (counted in Attempts). When nothing may be in SIS after this send (not
   Posted, no lost answer), the payment chosen to go with the invoice is chosen again next time. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_FinishImport
    @BookingId            INT,
    @Outcome              VARCHAR(12),
    @Message              NVARCHAR(2000) = NULL,
    @SisInvoiceId         INT            = NULL,
    @SisInvoiceNumber     NVARCHAR(50)   = NULL,
    @SendId               INT            = NULL,
    @RetryAfterSeconds    INT            = NULL,
    @RealSent             BIT            = 0,
    @ImportPaymentState   VARCHAR(12)    = NULL,
    @ImportPaymentMessage NVARCHAR(2000) = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Outcome IS NULL OR @Outcome NOT IN ('Posted', 'Lost', 'Refused', 'NotAvailable', 'Held', 'Retry', 'Skipped')
    BEGIN RAISERROR('A send of a booking to SIS ends as Posted, Lost, Refused, NotAvailable, Held, Retry or Skipped.', 16, 1); RETURN; END
    IF @ImportPaymentState IS NOT NULL AND @ImportPaymentState NOT IN ('WithInvoice', 'Lost')
    BEGIN RAISERROR('The payment sent with the invoice ends as WithInvoice or Lost.', 16, 1); RETURN; END
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME(), @ImportPaymentId INT;

    BEGIN TRAN;
    UPDATE sb
    SET [State] = CASE @Outcome WHEN 'Posted' THEN 'Posted' WHEN 'Refused' THEN 'Refused' WHEN 'NotAvailable' THEN 'NotAvailable'
                                WHEN 'Skipped' THEN 'Skipped' ELSE 'Waiting' END,
        HeldReason = CASE WHEN @Outcome = 'Held' THEN LEFT(@Message, 400) END,
        LastMessage = CASE WHEN @Outcome = 'Held' THEN sb.LastMessage ELSE LEFT(@Message, 2000) END,
        MaybeInSis = CASE WHEN @Outcome = 'Posted' THEN 0 WHEN @Outcome = 'Lost' THEN 1 ELSE sb.MaybeInSis END,
        SisInvoiceId = CASE WHEN @Outcome = 'Posted' THEN @SisInvoiceId ELSE sb.SisInvoiceId END,
        SisInvoiceNumber = CASE WHEN @Outcome = 'Posted' THEN LEFT(@SisInvoiceNumber, 50) ELSE sb.SisInvoiceNumber END,
        PostedUtc = CASE WHEN @Outcome = 'Posted' THEN @Now ELSE sb.PostedUtc END,
        RetryAfterUtc = CASE WHEN @Outcome IN ('Lost', 'NotAvailable', 'Retry') AND @RetryAfterSeconds > 0 THEN DATEADD(SECOND, @RetryAfterSeconds, @Now) END,
        LastSendId = ISNULL(@SendId, sb.LastSendId),
        Attempts = sb.Attempts + CASE WHEN @RealSent = 1 THEN 1 ELSE 0 END,
        LastTriedUtc = CASE WHEN @Outcome = 'Held' THEN sb.LastTriedUtc ELSE @Now END,
        ClaimedUtc = NULL, ModifiedUtc = @Now,
        @ImportPaymentId = sb.ImportPaymentId
    FROM booking.SIS_BOOKING sb
    WHERE sb.BookingId = @BookingId AND sb.[State] = 'Sending';

    IF @@ROWCOUNT = 0 BEGIN COMMIT; RETURN; END      -- nothing claimed, nothing changed (never a ROLLBACK: it would undo a caller's transaction)

    IF @Outcome = 'Posted' AND @ImportPaymentId IS NOT NULL AND @ImportPaymentState IS NOT NULL
        UPDATE booking.SIS_BOOKING_PAYMENT
        SET [State] = @ImportPaymentState, LastMessage = LEFT(@ImportPaymentMessage, 2000), LastSendId = ISNULL(@SendId, LastSendId),
            Attempts = Attempts + 1, LastTriedUtc = @Now, PostedUtc = CASE WHEN @ImportPaymentState = 'WithInvoice' THEN @Now END,
            ClaimedUtc = NULL, ModifiedUtc = @Now
        WHERE PaymentId = @ImportPaymentId AND [State] IN ('Waiting', 'Sending');

    -- the invoice is in SIS WITHOUT the payment chosen to go with it (no @ImportPaymentState: it was not in the row): that
    -- payment is no longer the invoice's, so it stays Waiting and goes through /pay like a later payment (review E-3)
    IF @Outcome = 'Posted' AND @ImportPaymentId IS NOT NULL AND @ImportPaymentState IS NULL
        UPDATE booking.SIS_BOOKING SET ImportPaymentId = NULL WHERE BookingId = @BookingId;

    IF @Outcome = 'Skipped'
        UPDATE booking.SIS_BOOKING_PAYMENT SET [State] = 'Skipped', LastMessage = LEFT(@Message, 2000), ModifiedUtc = @Now
        WHERE BookingId = @BookingId AND [State] = 'Waiting';

    -- nothing can be in SIS after this send: the payment that goes with the invoice is chosen again next time
    UPDATE booking.SIS_BOOKING SET ImportFrozen = 0, ImportPaymentId = NULL
    WHERE BookingId = @BookingId AND [State] <> 'Posted' AND MaybeInSis = 0;
    COMMIT;
END;
GO

/* How a payment's own send (/pay) ended (only a claimed row). Posted | Lost (never sent again by itself) | Refused | Held. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_FinishPayment
    @PaymentId        INT,
    @Outcome          VARCHAR(12),
    @Message          NVARCHAR(2000) = NULL,
    @SisPaymentNumber NVARCHAR(50)   = NULL,
    @SendId           INT            = NULL,
    @RealSent         BIT            = 0
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Outcome IS NULL OR @Outcome NOT IN ('Posted', 'Lost', 'Refused', 'Held')
    BEGIN RAISERROR('A payment sent to SIS ends as Posted, Lost, Refused or Held.', 16, 1); RETURN; END
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME();
    UPDATE booking.SIS_BOOKING_PAYMENT
    SET [State] = CASE @Outcome WHEN 'Held' THEN 'Waiting' ELSE @Outcome END,
        SisPaymentNumber = CASE WHEN @Outcome = 'Posted' THEN LEFT(@SisPaymentNumber, 50) ELSE SisPaymentNumber END,
        LastMessage = LEFT(@Message, 2000), LastSendId = ISNULL(@SendId, LastSendId),
        Attempts = Attempts + CASE WHEN @RealSent = 1 THEN 1 ELSE 0 END,
        LastTriedUtc = CASE WHEN @Outcome = 'Held' THEN LastTriedUtc ELSE @Now END,
        PostedUtc = CASE WHEN @Outcome = 'Posted' THEN @Now ELSE PostedUtc END,
        ClaimedUtc = NULL, ModifiedUtc = @Now
    WHERE PaymentId = @PaymentId AND [State] = 'Sending';
END;
GO

/* How the cancel's send ended (only a claimed row). Done | Lost (Waiting again after @RetryAfterSeconds) | Refused | Held. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_FinishCancel
    @BookingId         INT,
    @Outcome           VARCHAR(12),
    @Message           NVARCHAR(2000) = NULL,
    @SendId            INT            = NULL,
    @RetryAfterSeconds INT            = NULL
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Outcome IS NULL OR @Outcome NOT IN ('Done', 'Lost', 'Refused', 'Held')
    BEGIN RAISERROR('A cancel sent to SIS ends as Done, Lost, Refused or Held.', 16, 1); RETURN; END
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME();
    UPDATE booking.SIS_BOOKING
    SET CancelState = CASE @Outcome WHEN 'Done' THEN 'Done' WHEN 'Refused' THEN 'Refused' ELSE 'Waiting' END,
        CancelMessage = LEFT(@Message, 2000),
        CancelRetryAfterUtc = CASE WHEN @Outcome = 'Lost' AND @RetryAfterSeconds > 0 THEN DATEADD(SECOND, @RetryAfterSeconds, @Now) END,
        CancelledInSisUtc = CASE WHEN @Outcome = 'Done' THEN @Now ELSE CancelledInSisUtc END,
        CancelSendId = ISNULL(@SendId, CancelSendId),
        CancelClaimedUtc = NULL, ModifiedUtc = @Now
    WHERE BookingId = @BookingId AND CancelState = 'Sending';
END;
GO

/* "Send again" on one booking: what waits for a person goes back to Waiting - a refused or not-available invoice, refused
   payments, a refused cancel, and the payments whose answer was lost only when the person says they checked SIS
   (@CheckedInSis = 1); the payment chosen to go with a posted invoice that is Waiting again goes through /pay. An invoice
   waiting after a lost answer keeps its wait (the API refuses before calling). */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_SendAgain
    @BookingId    INT,
    @CheckedInSis BIT = 0
AS BEGIN /* script 133 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME();
    BEGIN TRAN;
    UPDATE booking.SIS_BOOKING
    SET [State] = 'Waiting', RetryAfterUtc = NULL, HeldReason = NULL, ModifiedUtc = @Now
    WHERE BookingId = @BookingId AND [State] IN ('Refused', 'NotAvailable');
    UPDATE booking.SIS_BOOKING
    SET HeldReason = NULL, ModifiedUtc = @Now
    WHERE BookingId = @BookingId AND [State] = 'Waiting' AND HeldReason IS NOT NULL;
    UPDATE booking.SIS_BOOKING_PAYMENT
    SET [State] = 'Waiting', ModifiedUtc = @Now
    WHERE BookingId = @BookingId AND ([State] = 'Refused' OR ([State] = 'Lost' AND @CheckedInSis = 1));
    -- the payment chosen to go with the invoice of a POSTED booking that is Waiting again (the person checked SIS: it is not
    -- there) is no longer the invoice's: it goes through /pay like a later payment (review E-2)
    UPDATE sb
    SET ImportPaymentId = NULL, ModifiedUtc = @Now
    FROM booking.SIS_BOOKING sb
    JOIN booking.SIS_BOOKING_PAYMENT sp ON sp.PaymentId = sb.ImportPaymentId
    WHERE sb.BookingId = @BookingId AND sb.[State] = 'Posted' AND sp.[State] = 'Waiting';
    UPDATE booking.SIS_BOOKING
    SET CancelState = 'Waiting', CancelRetryAfterUtc = NULL, ModifiedUtc = @Now
    WHERE BookingId = @BookingId AND CancelState = 'Refused';
    COMMIT;
END;
GO

/* SIS answered 404 to the bookings import (it does not have bookings yet, or the part is switched off): every other
   invoice waiting to be sent is told so and waits too, so that while SIS lacks them one send an hour at most asks again. */
CREATE OR ALTER PROCEDURE sis.usp_Bookings_MarkNotAvailable
    @Message           NVARCHAR(2000),
    @RetryAfterSeconds INT = 3600
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    DECLARE @Now DATETIME2(3) = SYSUTCDATETIME();
    UPDATE booking.SIS_BOOKING
    SET [State] = 'NotAvailable', LastMessage = LEFT(@Message, 2000), ModifiedUtc = @Now,
        RetryAfterUtc = DATEADD(SECOND, CASE WHEN @RetryAfterSeconds > 0 THEN @RetryAfterSeconds ELSE 3600 END, @Now)
    WHERE ([State] = 'Waiting' AND HeldReason IS NULL AND MaybeInSis = 0)
       OR ([State] = 'NotAvailable' AND (RetryAfterUtc IS NULL OR RetryAfterUtc <= @Now));
END;
GO

/* ==================================== 11. the summary of Settings > SIS link (the MARKER: the last procedure) ==================================== */
/* Three result sets.
   1. the counts and since when: PayrollCount, BookingCount, LinkSinceUtc;
   2. the approved runs (approved after the SIS link first existed) without a Posted attempt, newest first (at most
      @Take), with the latest attempt's state and sentence; a run whose last attempt found nothing to post (Skipped
      "Nothing to post: ...") is settled and left out;
   3. the bookings whose send to SIS waits (sections 9-10): State Waiting | Sending | Refused | NotAvailable (the invoice),
      PaymentRefused | PaymentLost (a payment), CancelRefused (the cancel), with the matching sentence, newest first (at
      most @Take); only bookings created from the first day "Send bookings to SIS" was switched on. */
CREATE OR ALTER PROCEDURE sis.usp_Summary_Get
    @Take INT = 50,
    @Part VARCHAR(10) = NULL        -- 'counts' | 'runs' | 'bookings': one result set only, for a SQL caller (INSERT ... EXEC reads one shape)
AS BEGIN /* script 133 */
    SET NOCOUNT ON;
    IF @Take IS NULL OR @Take < 1 SET @Take = 50;
    DECLARE @Since DATETIME2(3) = (SELECT LinkSinceUtc FROM sis.SETTINGS WHERE SettingsId = 1);
    DECLARE @Runs TABLE (PayrollRunId INT NOT NULL PRIMARY KEY, PeriodYearMonth CHAR(7) NULL, RunType VARCHAR(12) NULL, ApprovedAtUtc DATETIME2 NULL,
                         LastStatus VARCHAR(10) NULL, LastStartedAtUtc DATETIME2 NULL, LastMessage NVARCHAR(2000) NULL);
    DECLARE @BookingCount INT = 0;

    INSERT INTO @Runs (PayrollRunId, PeriodYearMonth, RunType, ApprovedAtUtc, LastStatus, LastStartedAtUtc, LastMessage)
    SELECT r.PayrollRunId, r.PeriodYearMonth, r.RunType, r.ApprovedAt, a.[Status], a.StartedAtUtc, a.[Message]
    FROM payroll.PAYROLL_RUN r
    OUTER APPLY (SELECT TOP (1) p.[Status], p.StartedAtUtc, p.[Message] FROM payroll.SIS_POSTING p
                 WHERE p.PayrollRunId = r.PayrollRunId ORDER BY p.Attempt DESC) a
    WHERE r.[Status] = 'Approved' AND (@Since IS NULL OR r.ApprovedAt >= @Since)
      AND NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING p WHERE p.PayrollRunId = r.PayrollRunId AND p.[Status] = 'Posted')
      -- settled: the last attempt found nothing to post (every branch's total 0 or less, no lines): nothing is missing in SIS
      AND NOT (ISNULL(a.[Status], '') = 'Skipped' AND ISNULL(a.[Message], N'') LIKE N'Nothing to post%');

    -- the bookings whose send to SIS waits (sections 9-10): created from the first day "Send bookings to SIS" was switched on
    -- (a test copy moves that day), invoice not in SIS, or a payment refused / answer lost, or a cancel refused
    DECLARE @BFrom DATE = (SELECT BookingsFromDate FROM sis.SETTINGS WHERE SettingsId = 1);
    DECLARE @BFromUtc DATETIME2(3) = CASE WHEN @BFrom IS NULL THEN NULL
        ELSE CAST(CAST(@BFrom AS DATETIME2(3)) AT TIME ZONE 'Middle East Standard Time' AT TIME ZONE 'UTC' AS DATETIME2(3)) END;
    DECLARE @Bookings TABLE (BookingId INT NOT NULL PRIMARY KEY, BookingRef VARCHAR(20) NULL, [State] VARCHAR(20) NOT NULL, LastMessage NVARCHAR(2000) NULL);
    INSERT INTO @Bookings (BookingId, BookingRef, [State], LastMessage)
    SELECT x.BookingId, x.BookingRef, x.[State], x.LastMessage
    FROM (
        SELECT sb.BookingId, CAST(sb.BookingRef AS VARCHAR(20)) AS BookingRef,
               CASE WHEN sb.[State] IN ('Waiting', 'Sending', 'Refused', 'NotAvailable') THEN CAST(sb.[State] AS VARCHAR(20))
                    WHEN pr.PaymentId IS NOT NULL THEN 'PaymentRefused'
                    WHEN pl.PaymentId IS NOT NULL THEN 'PaymentLost'
                    WHEN sb.CancelState = 'Refused' THEN 'CancelRefused' END AS [State],
               CAST(LEFT(CASE WHEN sb.[State] IN ('Waiting', 'Sending', 'Refused', 'NotAvailable') THEN COALESCE(sb.HeldReason, sb.LastMessage)
                              WHEN pr.PaymentId IS NOT NULL THEN pr.LastMessage
                              WHEN pl.PaymentId IS NOT NULL THEN pl.LastMessage
                              ELSE sb.CancelMessage END, 2000) AS NVARCHAR(2000)) AS LastMessage
        FROM booking.SIS_BOOKING sb
        JOIN booking.BOOKING b ON b.BookingId = sb.BookingId
        OUTER APPLY (SELECT TOP (1) sp.PaymentId, sp.LastMessage FROM booking.SIS_BOOKING_PAYMENT sp
                     WHERE sp.BookingId = sb.BookingId AND sp.[State] = 'Refused' ORDER BY sp.PaymentId) pr
        OUTER APPLY (SELECT TOP (1) sp.PaymentId, sp.LastMessage FROM booking.SIS_BOOKING_PAYMENT sp
                     WHERE sp.BookingId = sb.BookingId AND sp.[State] = 'Lost' ORDER BY sp.PaymentId) pl
        WHERE @BFromUtc IS NOT NULL AND b.CreatedUtc >= @BFromUtc
    ) x
    WHERE x.[State] IS NOT NULL;
    SET @BookingCount = (SELECT COUNT(*) FROM @Bookings);

    IF ISNULL(@Part, 'counts') = 'counts'
        SELECT (SELECT COUNT(*) FROM @Runs) AS PayrollCount, @BookingCount AS BookingCount, @Since AS LinkSinceUtc;

    IF ISNULL(@Part, 'runs') = 'runs'
        SELECT TOP (@Take) PayrollRunId, PeriodYearMonth, RunType, ApprovedAtUtc, LastStatus, LastStartedAtUtc, LastMessage
        FROM @Runs ORDER BY ApprovedAtUtc DESC, PayrollRunId DESC;

    IF ISNULL(@Part, 'bookings') = 'bookings'
        SELECT TOP (@Take) BookingId, BookingRef, [State], LastMessage FROM @Bookings ORDER BY BookingId DESC;
END;
GO

/* ==================================== 12. what the owner should know ==================================== */
DECLARE @unmatched NVARCHAR(MAX), @default NVARCHAR(200), @notPosted INT, @since DATETIME2(3);
SELECT @unmatched = STRING_AGG(CONVERT(NVARCHAR(MAX), b.Name), N', ') WITHIN GROUP (ORDER BY b.Name)
FROM hr.BRANCH b
WHERE ISNULL(b.IsActive, 1) = 1 AND NOT EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP m WHERE m.BranchId = b.BranchId);
SELECT @default = DefaultSisBranchName FROM payroll.SIS_LINK WHERE LinkId = 1;
SELECT @since = LinkSinceUtc FROM sis.SETTINGS WHERE SettingsId = 1;
SELECT @notPosted = COUNT(*) FROM payroll.PAYROLL_RUN r
OUTER APPLY (SELECT TOP (1) p.[Status], p.[Message] FROM payroll.SIS_POSTING p WHERE p.PayrollRunId = r.PayrollRunId ORDER BY p.Attempt DESC) a
WHERE r.[Status] = 'Approved' AND (@since IS NULL OR r.ApprovedAt >= @since)
  AND NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING p WHERE p.PayrollRunId = r.PayrollRunId AND p.[Status] = 'Posted')
  AND NOT (ISNULL(a.[Status], '') = 'Skipped' AND ISNULL(a.[Message], N'') LIKE N'Nothing to post%');   -- nothing to post: settled

PRINT CONCAT(N'OWNER CHECK (133): HRMS branches not matched with SIS: ', ISNULL(@unmatched, N'none'),
             N'. From now on an unmatched branch with a cost is NOT sent ("Match the branch <name> with SIS first."): match them on Settings > SIS link > Branches.');
PRINT CONCAT(N'OWNER CHECK (133): the default SIS branch (', ISNULL(@default, N'not chosen'),
             N') now takes ONLY the employees with no branch ("Employees with no branch go to").');
PRINT CONCAT(N'OWNER CHECK (133): approved payroll runs not posted to SIS since the SIS link existed: ', @notPosted,
             N'. They are listed on Settings > SIS link; open each and use "Check with SIS", then "Send again".');
DECLARE @bOn BIT, @bFrom DATE, @bBranch NVARCHAR(200), @rooms INT, @roomsBranch INT;
SELECT @bOn = ISNULL(s.BookingsOn, 0), @bFrom = s.BookingsFromDate, @bBranch = br.Name
FROM sis.SETTINGS s LEFT JOIN hr.BRANCH br ON br.BranchId = s.BookingsBranchId WHERE s.SettingsId = 1;
SELECT @rooms = COUNT(*), @roomsBranch = SUM(CASE WHEN rb.RoomId IS NULL THEN 0 ELSE 1 END)
FROM booking.ROOM r LEFT JOIN booking.ROOM_BRANCH rb ON rb.RoomId = r.RoomId WHERE r.IsActive = 1;
PRINT CONCAT(N'OWNER CHECK (133): "Send bookings to SIS" is ', CASE WHEN @bOn = 1 THEN CONCAT(N'ON (bookings created from ', CONVERT(NVARCHAR(10), @bFrom, 23), N')') ELSE N'OFF' END,
             N'; bookings belong to: ', ISNULL(@bBranch, N'not chosen'), N'; active rooms with a branch of their own: ', ISNULL(@roomsBranch, 0), N' of ', ISNULL(@rooms, 0),
             N'. SIS takes bookings from its version 33 (until then each booking waits: "SIS does not have bookings yet"). Settings > SIS link > Bookings.');
PRINT '133_sis_sends_branches_bookings.sql applied: schema sis, the send log, SIS''s answers per row, branches matched with SIS, the payroll sweep, bookings to SIS, the Whish number, the summary.';
GO
