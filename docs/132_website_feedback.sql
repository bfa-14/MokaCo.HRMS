/* ============================================================================
   132_website_feedback.sql - TABLE FEEDBACK FROM THE WEBSITE ("How was your visit?").

   The QR table card's page on the website (mokanco.com.lb/qr-verdun) ends in "How was your visit?": 1 to 5 stars and an
   optional line. The website POSTs it to the API (POST /api/public/feedback, anonymous: no name, no phone); the API
   cleans it and calls booking.usp_WebsiteFeedback_Add, which STORES it and QUEUES an e-mail to the owner in the SAME
   transaction (the outbox, sent later by the e-mail worker through the bookings mailbox; the guest never waits on a mail
   server, and a failed send is the worker's normal retry, never the guest's error). Staff read it on a page of their
   own (GET /api/feedback, permission FEEDBACK_VIEW).

   1. THE TABLE
        booking.WEBSITE_FEEDBACK   one row per accepted feedback: Stars (1..5, a CHECK), [Text] (cleaned by the API, at
                                   most 1000 characters, NULL = none), Source (where the guest was: 'qr-verdun';
                                   'unknown' when the site did not say), CreatedUtc, IpHash (a keyed hash of the
                                   guest's address, made by the API - NEVER the address itself: a CHECK lets only 64
                                   lower-case hexadecimal characters in), EmailId (the first outbox row the feedback
                                   queued, NULL = no mail). No foreign key to the outbox: a clean-up of old mail must
                                   never be stopped by it.

   2. THE PROCEDURES (this script's own; it never edits or redefines anything production already has)
        booking.usp_WebsiteFeedback_Add      the day limit (20 in 24 hours from one IpHash, counted from the stored rows
                                             under a lock per IpHash, so it survives a restart of the API), the insert,
                                             and the mail to every address of FeedbackEmailTo. The 21st is refused with
                                             a sentence for the guest (the API answers 429 rate_limited). Not XACT_ABORT
                                             and no ROLLBACK on that refusal: a caller's transaction stays usable
                                             (traps 21, 45, 51).
        booking.usp_WebsiteFeedback_GetList  the staff page: the rows of a period of Beirut days (newest first, at most
                                             @MaxRows), the summary of the whole filtered period (count, average, count
                                             per star) and every source ever stored. Never the IpHash.

   3. THE MAIL: one outbox row per address of the setting, written as booking mail - MailKind 'Feedback', SmtpAccount
      'Booking' (the bookings mailbox's own login when it has one, else the HR account: BookingMailRouting), FromEmail /
      FromName from BookingFromEmail / BookingFromName as the booking trigger writes them. The API composes the subject
      ("Table feedback", the stars and the source, separated by middle dots; "[TEST] " first on a system that is not
      production) and the plain-text body.

   4. THE SETTING FeedbackEmailTo (Settings > Advanced, the Booking card): one or more addresses separated by ; or ,
      (the API checks them when the setting is saved, and refuses more than 200 characters in all, the column's width).
      Created as 'noreply@mokanco.com.lb' when the row is missing; a re-run NEVER changes the value. Empty = stored only,
      no mail.

   5. THE PERMISSION FEEDBACK_VIEW ("View table feedback", card Booking on Security > Role permissions). Granted to no
      role here: the Owner and the Admin hold every permission (script 126); give it to others on that page.

   A name this script creates that already exists and is not its own (a table without its columns, a procedure whose text
   does not say "script 132") is named in an OWNER CHECK line and the script stops with an error: nothing applied.

   MARKER for the deploy guard (Scripts.Required, deploy/check-scripts.sql): booking.usp_WebsiteFeedback_Add, created
   LAST. Needs the booking schema and the outbox columns of script 88 (MailKind, FromEmail, SmtpAccount). Idempotent: a
   second run changes nothing. Pure ASCII.
   Apply: sqlcmd -S <server> -U <login> -C -I -b -d <database> -i docs/132_website_feedback.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ==================================== 0. prerequisites ==================================== */
IF SCHEMA_ID('booking') IS NULL OR OBJECT_ID('core.EMAIL_OUTBOX') IS NULL OR OBJECT_ID('core.SETTING') IS NULL
   OR OBJECT_ID('security.PERMISSION') IS NULL
   OR COL_LENGTH('core.EMAIL_OUTBOX', 'MailKind') IS NULL OR COL_LENGTH('core.EMAIL_OUTBOX', 'FromEmail') IS NULL
   OR COL_LENGTH('core.EMAIL_OUTBOX', 'FromName') IS NULL OR COL_LENGTH('core.EMAIL_OUTBOX', 'SmtpAccount') IS NULL
BEGIN
    RAISERROR('132_website_feedback.sql needs the booking schema and the booking mail columns of core.EMAIL_OUTBOX (script 88). Apply the earlier numbered scripts first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 1. names: every one this script creates must be its own ==================================== */
DECLARE @own TABLE (Name NVARCHAR(128) NOT NULL, OwnColumn NVARCHAR(128) NULL);
INSERT INTO @own (Name, OwnColumn) VALUES
    (N'booking.WEBSITE_FEEDBACK', N'IpHash'),
    (N'booking.usp_WebsiteFeedback_GetList', NULL),
    (N'booking.usp_WebsiteFeedback_Add', NULL);

DECLARE @lines NVARCHAR(MAX) = NULL;
SELECT @lines = STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(N'OWNER CHECK (132): ', o.Name, N' already exists and is not this script''s (',
                     CASE WHEN o.OwnColumn IS NOT NULL THEN CONCAT(N'no column ', o.OwnColumn) ELSE N'its text does not say script 132' END,
                     N'). Nothing was applied; send its definition.')), NCHAR(13) + NCHAR(10))
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND (COL_LENGTH(o.Name, o.OwnColumn) IS NULL OR COL_LENGTH(o.Name, N'EmailId') IS NULL))
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 132%'));

IF @lines IS NOT NULL
BEGIN
    PRINT @lines;
    RAISERROR('132_website_feedback.sql: a name this script creates already belongs to another object (the OWNER CHECK line above). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 2. the table ==================================== */
IF OBJECT_ID('booking.WEBSITE_FEEDBACK') IS NULL
BEGIN
    CREATE TABLE booking.WEBSITE_FEEDBACK
    (
        FeedbackId  INT            IDENTITY(1,1) NOT NULL CONSTRAINT PK_WEBSITE_FEEDBACK PRIMARY KEY,
        Stars       TINYINT        NOT NULL CONSTRAINT CK_WEBSITE_FEEDBACK_Stars CHECK (Stars BETWEEN 1 AND 5),
        [Text]      NVARCHAR(1000) NULL,
        Source      NVARCHAR(40)   NOT NULL,
        CreatedUtc  DATETIME2(0)   NOT NULL CONSTRAINT DF_WEBSITE_FEEDBACK_Created DEFAULT SYSUTCDATETIME(),
        IpHash      CHAR(64)       NULL,       -- the API's keyed hash of the guest's address, never the address
        EmailId     INT            NULL,       -- core.EMAIL_OUTBOX: the first mail queued for it (no foreign key, see the header)
        -- what the API sends: lower-case letters, digits, '-' and '_' ('unknown' when the site said nothing)
        CONSTRAINT CK_WEBSITE_FEEDBACK_Source CHECK (LEN(Source) BETWEEN 1 AND 40 AND Source COLLATE Latin1_General_BIN2 NOT LIKE N'%[^-a-z0-9_]%'),
        -- 64 lower-case hexadecimal characters or nothing: a raw address (dots, colons) can never be stored by mistake
        CONSTRAINT CK_WEBSITE_FEEDBACK_IpHash CHECK (IpHash IS NULL OR IpHash COLLATE Latin1_General_BIN2 NOT LIKE '%[^0-9a-f]%')
    );
    PRINT 'booking.WEBSITE_FEEDBACK created';
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('booking.WEBSITE_FEEDBACK') AND name = 'IX_WEBSITE_FEEDBACK_Created')
    CREATE INDEX IX_WEBSITE_FEEDBACK_Created ON booking.WEBSITE_FEEDBACK (CreatedUtc) INCLUDE (Stars, Source);
GO

/* the day limit counts one address's rows of the last 24 hours */
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('booking.WEBSITE_FEEDBACK') AND name = 'IX_WEBSITE_FEEDBACK_IpHash')
    CREATE INDEX IX_WEBSITE_FEEDBACK_IpHash ON booking.WEBSITE_FEEDBACK (IpHash, CreatedUtc);
GO

/* ==================================== 3. the setting and the permission ==================================== */
/* Inserted only when missing: a re-run never changes the addresses the owner chose. */
IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo')
BEGIN
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType, [Description], Section, SortOrder, ModifiedAt)
    VALUES ('FeedbackEmailTo', N'noreply@mokanco.com.lb', 'string',
            N'Table feedback from the website (the QR card''s "How was your visit?") is e-mailed to these addresses, from the bookings mailbox. Several: separate them with ; or , - empty = kept in HRMS only, no e-mail.',
            'Booking', 31, SYSUTCDATETIME());
    PRINT 'SETTINGS | Booking: FeedbackEmailTo added (noreply@mokanco.com.lb)';
END
GO

/* Granted to no role: the Owner and the Admin hold every permission (script 126); others get it on Security > Role permissions. */
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'FEEDBACK_VIEW')
BEGIN
    INSERT INTO security.PERMISSION (Code, [Name], Module) VALUES ('FEEDBACK_VIEW', N'View table feedback', N'Booking');
    PRINT 'PERMISSION | FEEDBACK_VIEW added (card Booking), granted to no role';
END
GO

/* ==================================== 4. the staff list ==================================== */
CREATE OR ALTER PROCEDURE booking.usp_WebsiteFeedback_GetList
    @FromDate DATE,
    @ToDate   DATE,
    @Source   NVARCHAR(40) = NULL,
    @Stars    INT          = NULL,
    @MaxRows  INT          = 2000,
    @Part     VARCHAR(10)  = NULL
AS
BEGIN
    /* script 132: the table feedback of a period of Beirut days, both included (at most 366 of them), optionally of one
       source and one number of stars. Three result sets:
         1. the rows, newest first, at most @MaxRows (never the IpHash);
         2. the summary of the WHOLE filtered period: Count, Average (2 decimals, NULL when there is none), Stars1..Stars5;
         3. every source ever stored, for the page's filter.
       @Part 'rows', 'summary' or 'sources' answers that set alone (a SQL caller that captures it with INSERT ... EXEC,
       which takes one shape); NULL answers the three, as the API reads them. */
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @ToDate < @FromDate OR DATEDIFF(DAY, @FromDate, @ToDate) > 365
       OR @ToDate = '9999-12-31'      -- the period ends at the midnight after its last day, which this one does not have
    BEGIN
        RAISERROR('Choose a period of 366 days or less: from and to, the first day before the last.', 16, 1);
        RETURN 1;
    END
    IF @Stars IS NOT NULL AND @Stars NOT BETWEEN 1 AND 5
    BEGIN
        RAISERROR('Stars must be a whole number from 1 to 5.', 16, 1);
        RETURN 1;
    END
    IF @Part IS NOT NULL AND @Part NOT IN ('rows', 'summary', 'sources')
    BEGIN
        RAISERROR('@Part is rows, summary, sources or NULL.', 16, 1);
        RETURN 1;
    END

    SET @Source = NULLIF(LOWER(LTRIM(RTRIM(@Source))), N'');
    IF @MaxRows IS NULL OR @MaxRows < 1 SET @MaxRows = 2000;

    /* the period's bounds as UTC instants: Beirut midnight of the first day, Beirut midnight after the last */
    DECLARE @FromUtc DATETIME2(0) = CONVERT(DATETIME2(0), (CAST(@FromDate AS DATETIME2(0)) AT TIME ZONE 'Middle East Standard Time') AT TIME ZONE 'UTC');
    DECLARE @ToUtc   DATETIME2(0) = CONVERT(DATETIME2(0), (CAST(DATEADD(DAY, 1, @ToDate) AS DATETIME2(0)) AT TIME ZONE 'Middle East Standard Time') AT TIME ZONE 'UTC');

    IF @Part IS NULL OR @Part = 'rows'
    SELECT TOP (@MaxRows) f.FeedbackId, CAST(f.Stars AS INT) AS Stars, f.[Text], f.Source, f.CreatedUtc
    FROM booking.WEBSITE_FEEDBACK f
    WHERE f.CreatedUtc >= @FromUtc AND f.CreatedUtc < @ToUtc
      AND (@Source IS NULL OR f.Source = @Source)
      AND (@Stars IS NULL OR f.Stars = @Stars)
    ORDER BY f.CreatedUtc DESC, f.FeedbackId DESC;

    IF @Part IS NULL OR @Part = 'summary'
    SELECT COUNT(*) AS [Count],
           CAST(ROUND(AVG(CAST(f.Stars AS DECIMAL(9,4))), 2) AS DECIMAL(4,2)) AS Average,
           ISNULL(SUM(CASE WHEN f.Stars = 1 THEN 1 ELSE 0 END), 0) AS Stars1,
           ISNULL(SUM(CASE WHEN f.Stars = 2 THEN 1 ELSE 0 END), 0) AS Stars2,
           ISNULL(SUM(CASE WHEN f.Stars = 3 THEN 1 ELSE 0 END), 0) AS Stars3,
           ISNULL(SUM(CASE WHEN f.Stars = 4 THEN 1 ELSE 0 END), 0) AS Stars4,
           ISNULL(SUM(CASE WHEN f.Stars = 5 THEN 1 ELSE 0 END), 0) AS Stars5
    FROM booking.WEBSITE_FEEDBACK f
    WHERE f.CreatedUtc >= @FromUtc AND f.CreatedUtc < @ToUtc
      AND (@Source IS NULL OR f.Source = @Source)
      AND (@Stars IS NULL OR f.Stars = @Stars);

    IF @Part IS NULL OR @Part = 'sources'
    SELECT DISTINCT f.Source FROM booking.WEBSITE_FEEDBACK f ORDER BY f.Source;
    RETURN 0;
END;
GO

/* ==================================== 5. the website's feedback (the MARKER: created last) ==================================== */
CREATE OR ALTER PROCEDURE booking.usp_WebsiteFeedback_Add
    @Stars   INT,
    @Text    NVARCHAR(1000),
    @Source  NVARCHAR(40),
    @IpHash  CHAR(64),
    @Subject NVARCHAR(200),
    @Body    NVARCHAR(MAX)
AS
BEGIN
    /* script 132: one feedback from the website, stored, and its e-mail queued in the same transaction.
       The API has cleaned the text and the source and hashed the address; it also composes @Subject and @Body. Answers
       FeedbackId, EmailId (the first mail queued, NULL = none) and Queued (how many mails).

       THE DAY LIMIT: 20 rows in 24 hours from one @IpHash; the 21st is refused with a sentence for the guest (the API
       answers 429 rate_limited). Counted under an application lock per @IpHash, so two requests at once cannot both be
       the 20th. Nothing is written by a refusal, and it COMMITs its own (empty) part of the transaction instead of rolling
       back, with XACT_ABORT OFF: a caller's open transaction stays usable (traps 21, 45, 51). A NULL @IpHash has no
       limit (only SQL callers send none). */
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;

    IF @Stars IS NULL OR @Stars NOT BETWEEN 1 AND 5
    BEGIN
        RAISERROR('Please choose from 1 to 5 stars.', 16, 1);
        RETURN 1;
    END

    SET @Text = NULLIF(LTRIM(RTRIM(@Text)), N'');
    SET @Source = ISNULL(NULLIF(LOWER(LTRIM(RTRIM(@Source))), N''), N'unknown');
    IF @Source COLLATE Latin1_General_BIN2 LIKE N'%[^-a-z0-9_]%'
    BEGIN
        RAISERROR('The source may hold only the letters a to z, digits, - and _.', 16, 1);
        RETURN 1;
    END
    IF @IpHash IS NOT NULL AND @IpHash COLLATE Latin1_General_BIN2 LIKE '%[^0-9a-f]%'
    BEGIN
        RAISERROR('The address key must be 64 lower-case hexadecimal characters.', 16, 1);
        RETURN 1;
    END

    /* every address of FeedbackEmailTo (separated by ; or ,), once each; a missing or empty setting = no mail */
    DECLARE @To NVARCHAR(400) = (SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo');
    DECLARE @rcpt TABLE (ToAddress NVARCHAR(150) NOT NULL PRIMARY KEY);
    INSERT INTO @rcpt (ToAddress)
    SELECT DISTINCT a.Addr
    FROM STRING_SPLIT(REPLACE(ISNULL(@To, N''), N';', N','), N',') s
    CROSS APPLY (SELECT LTRIM(RTRIM(s.value)) AS Addr) a
    WHERE a.Addr <> N'' AND LEN(a.Addr) <= 150 AND a.Addr LIKE N'%_@_%._%' AND CHARINDEX(N' ', a.Addr) = 0;

    IF EXISTS (SELECT 1 FROM @rcpt) AND (NULLIF(@Subject, N'') IS NULL OR NULLIF(@Body, N'') IS NULL)
    BEGIN
        RAISERROR('The mail''s subject and body are required.', 16, 1);
        RETURN 1;
    END

    /* written as booking mail, like booking.trg_Booking_Notify writes its rows */
    DECLARE @FromEmail NVARCHAR(150) = LEFT(NULLIF((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'BookingFromEmail'), N''), 150);
    DECLARE @FromName  NVARCHAR(100) = LEFT(NULLIF((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'BookingFromName'), N''), 100);

    DECLARE @Refused BIT = 0, @FeedbackId INT = NULL, @EmailId INT = NULL, @Queued INT = 0, @rc INT, @Lock NVARCHAR(255);
    DECLARE @ids TABLE (EmailId INT NOT NULL);

    BEGIN TRY
        BEGIN TRAN;

        IF @IpHash IS NOT NULL
        BEGIN
            SET @Lock = CONCAT(N'booking.WEBSITE_FEEDBACK:', @IpHash);
            EXEC @rc = sys.sp_getapplock @Resource = @Lock, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
            IF @rc < 0
                RAISERROR('The feedback could not be saved just now (busy). Try again in a moment.', 16, 1);

            IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK
                WHERE IpHash = @IpHash AND CreatedUtc > DATEADD(HOUR, -24, SYSUTCDATETIME())) >= 20
                SET @Refused = 1;
        END

        IF @Refused = 0
        BEGIN
            INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, IpHash)
            VALUES (CAST(@Stars AS TINYINT), @Text, @Source, @IpHash);
            SET @FeedbackId = SCOPE_IDENTITY();

            INSERT INTO core.EMAIL_OUTBOX (ToAddress, [Subject], Body, RequestInstanceId, Channel, Lang, BookingId, MailKind,
                                           FromEmail, FromName, SmtpAccount)
            OUTPUT inserted.EmailId INTO @ids (EmailId)
            SELECT r.ToAddress, @Subject, @Body, NULL, 'Email', 'en', NULL, 'Feedback', @FromEmail, @FromName, 'Booking'
            FROM @rcpt r;

            SELECT @EmailId = MIN(EmailId), @Queued = COUNT(*) FROM @ids;
            IF @EmailId IS NOT NULL
                UPDATE booking.WEBSITE_FEEDBACK SET EmailId = @EmailId WHERE FeedbackId = @FeedbackId;
        END

        COMMIT TRAN;      -- a refusal wrote nothing: this ends its own part (and the lock, when the transaction is its own)
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        THROW;
    END CATCH;

    IF @Refused = 1
    BEGIN
        RAISERROR('Thank you! We have already received a lot of feedback from you today. Please try again tomorrow.', 16, 1);
        RETURN 1;
    END

    SELECT @FeedbackId AS FeedbackId, @EmailId AS EmailId, @Queued AS Queued;
    RETURN 0;
END;
GO

/* ==================================== 6. closing ==================================== */
DECLARE @to NVARCHAR(400) = NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo'))), N'');
PRINT CONCAT(N'OWNER CHECK (132): table feedback from the website is e-mailed to: ', ISNULL(@to, N'nobody (kept in HRMS only)'),
             N' (Settings > Advanced > Booking: FeedbackEmailTo). In HRMS the Owner and the Admin read it on Bookings > Table feedback;',
             N' give FEEDBACK_VIEW to other roles on Security > Role permissions (card Booking).');
PRINT N'132_website_feedback.sql: table feedback is in place.';
GO
SET NOEXEC OFF;
GO
