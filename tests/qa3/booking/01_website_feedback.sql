/* ============================================================================
   tests/qa3/booking/01_website_feedback.sql - script 132, table feedback from the website (docs/132_website_feedback.sql).

     insert_and_mail      booking.usp_WebsiteFeedback_Add stores the feedback (text and source cleaned again, the address
                          hash kept) and queues ONE mail per address of FeedbackEmailTo (; and , separate them, a repeat
                          in another case and a word without an @ are skipped), written as booking mail: MailKind
                          'Feedback', SmtpAccount 'Booking', From = BookingFromEmail / BookingFromName, no booking id;
                          core.usp_Email_GetBookingSenders returns them (the worker's sign of the bookings mailbox); the
                          feedback keeps the first mail's id
     no_mail_when_empty   an empty setting, a missing row and a setting of separators only store and queue nothing
     day_limit            20 in 24 hours from one address hash are taken and the 21st is refused with the guest's
                          sentence, writing nothing and leaving the caller's transaction usable; another hash is not
                          limited by it; rows older than 24 hours do not count
     table_checks         the table refuses stars out of 1..5, an address that is not a 64-character lower-case hash
                          (a raw IP), a source with other characters; the procedure refuses 6 stars with a sentence
     list                 booking.usp_WebsiteFeedback_GetList: a period of Beirut days (a row at 00:30 Beirut is the next
                          day's), newest first, the summary of the whole filtered period (count, average, per star), the
                          source and stars filters, @MaxRows cutting the rows but not the summary, every source, no
                          IpHash column; refusals of a period over 366 days, a reversed period, one ending 9999-12-31
                          (no midnight after it) and 6 stars
     setting_kept         the script's setting insert leaves a value the owner set; the setting and the permission rows

   Needs script 132. Each phase is one transaction, rolled back; it prints 'ok <phase>' or raises 'FAIL ...'. The
   refusals are called with a plain EXEC (an error inside INSERT ... EXEC leaves the caller's transaction uncommittable).
   sqlcmd -I -b -d <dev database> -i tests/qa3/booking/01_website_feedback.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
GO

/* ---------------------------------------------------------------- insert_and_mail */
DECLARE @fail NVARCHAR(2000) = NULL, @F INT, @E INT, @Q INT, @F2 INT, @Ids VARCHAR(100);
DECLARE @H1 CHAR(64) = REPLICATE('a1', 32);
DECLARE @added TABLE (FeedbackId INT, EmailId INT, Queued INT);
DECLARE @senders TABLE (EmailId INT, BookingId INT, MailKind VARCHAR(20), FromEmail NVARCHAR(150), FromName NVARCHAR(100), SmtpAccount VARCHAR(20), Template VARCHAR(60));

BEGIN TRAN;
BEGIN TRY
    DELETE FROM core.SETTING WHERE SettingKey IN ('FeedbackEmailTo', 'BookingFromEmail', 'BookingFromName');
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES
        ('FeedbackEmailTo', N'qa3-owner@example.invalid; QA3-second@example.invalid,QA3-OWNER@example.invalid , not-an-address', 'string'),
        ('BookingFromEmail', N'qa3-bookings@example.invalid', 'string'),
        ('BookingFromName', N'QA3 Bookings', 'string');

    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 4, @Text = N'  Lovely flat white  ', @Source = N' QR-Verdun ',
         @IpHash = @H1, @Subject = N'QA3 feedback subject', @Body = N'QA3 feedback body';
    SELECT @F = FeedbackId, @E = EmailId, @Q = Queued FROM @added;

    IF @F IS NULL OR NOT EXISTS (SELECT 1 FROM booking.WEBSITE_FEEDBACK WHERE FeedbackId = @F AND Stars = 4 AND [Text] = N'Lovely flat white'
                                    AND Source = N'qr-verdun' AND IpHash = @H1 AND EmailId = @E
                                    AND CreatedUtc BETWEEN DATEADD(MINUTE, -2, SYSUTCDATETIME()) AND DATEADD(MINUTE, 2, SYSUTCDATETIME()))
        SET @fail = CONCAT(@fail, ' the feedback row is not stored as sent;');
    IF ISNULL(@Q, -1) <> 2 SET @fail = CONCAT(@fail, ' expected 2 mails queued, got ', @Q, ';');

    IF (SELECT COUNT(*) FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject') <> 2
       OR EXISTS (SELECT 1 FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject'
                  AND NOT (Body = N'QA3 feedback body' AND Channel = 'Email' AND [Status] = 'Pending' AND BookingId IS NULL
                           AND RequestInstanceId IS NULL AND SmtpAccount = 'Booking'
                           AND FromEmail = N'qa3-bookings@example.invalid' AND FromName = N'QA3 Bookings'))
        SET @fail = CONCAT(@fail, ' the mails are not two booking-mailbox rows with the subject and body;');
    IF NOT EXISTS (SELECT 1 FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject' AND ToAddress = N'qa3-owner@example.invalid')
       OR NOT EXISTS (SELECT 1 FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject' AND ToAddress = N'QA3-second@example.invalid')
        SET @fail = CONCAT(@fail, ' the two addresses of the setting are not the recipients;');
    IF @E <> (SELECT MIN(EmailId) FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject')
        SET @fail = CONCAT(@fail, ' the feedback does not keep its first mail;');

    SELECT @Ids = STRING_AGG(CONVERT(VARCHAR(20), EmailId), ',') FROM core.EMAIL_OUTBOX WHERE MailKind = 'Feedback' AND [Subject] = N'QA3 feedback subject';
    INSERT INTO @senders EXEC core.usp_Email_GetBookingSenders @EmailIds = @Ids;
    IF (SELECT COUNT(*) FROM @senders WHERE SmtpAccount = 'Booking' AND MailKind = 'Feedback' AND FromEmail = N'qa3-bookings@example.invalid') <> 2
        SET @fail = CONCAT(@fail, ' core.usp_Email_GetBookingSenders does not read them as booking mail;');

    /* no source, a blank line: 'unknown' and no text */
    DELETE FROM @added;
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 5, @Text = N'   ', @Source = N'', @IpHash = @H1,
         @Subject = N'QA3 feedback subject 2', @Body = N'QA3 feedback body 2';
    SELECT @F2 = FeedbackId FROM @added;
    IF NOT EXISTS (SELECT 1 FROM booking.WEBSITE_FEEDBACK WHERE FeedbackId = @F2 AND Stars = 5 AND [Text] IS NULL AND Source = N'unknown')
        SET @fail = CONCAT(@fail, ' an empty source is not unknown or a blank text not NULL;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback insert_and_mail:%s', 16, 1, @fail);
ELSE PRINT 'ok insert_and_mail';
GO

/* ---------------------------------------------------------------- no_mail_when_empty */
DECLARE @fail NVARCHAR(2000) = NULL, @Before INT, @E INT, @Q INT;
DECLARE @added TABLE (FeedbackId INT, EmailId INT, Queued INT);

BEGIN TRAN;
BEGIN TRY
    SET @Before = (SELECT COUNT(*) FROM core.EMAIL_OUTBOX);

    DELETE FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo';
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('FeedbackEmailTo', N'', 'string');
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 3, @Text = N'empty setting', @Source = N'qa3-fb', @IpHash = NULL,
         @Subject = N'QA3 no mail', @Body = N'QA3 no mail';

    UPDATE core.SETTING SET SettingValue = N' ;  , ' WHERE SettingKey = 'FeedbackEmailTo';
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 3, @Text = N'separators only', @Source = N'qa3-fb', @IpHash = NULL,
         @Subject = N'QA3 no mail', @Body = N'QA3 no mail';

    DELETE FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo';
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 3, @Text = N'no setting', @Source = N'qa3-fb', @IpHash = NULL,
         @Subject = N'QA3 no mail', @Body = N'QA3 no mail';

    IF (SELECT COUNT(*) FROM @added WHERE FeedbackId IS NOT NULL AND EmailId IS NULL AND Queued = 0) <> 3
        SET @fail = CONCAT(@fail, ' a feedback with no address did not answer no mail;');
    IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK f JOIN @added a ON a.FeedbackId = f.FeedbackId WHERE f.EmailId IS NULL) <> 3
        SET @fail = CONCAT(@fail, ' the three feedbacks are not all stored without a mail;');
    IF (SELECT COUNT(*) FROM core.EMAIL_OUTBOX) <> @Before
        SET @fail = CONCAT(@fail, ' a mail was queued with no address;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback no_mail_when_empty:%s', 16, 1, @fail);
ELSE PRINT 'ok no_mail_when_empty';
GO

/* ---------------------------------------------------------------- day_limit */
DECLARE @fail NVARCHAR(2000) = NULL, @i INT = 0, @msg NVARCHAR(2048) = NULL;
DECLARE @A CHAR(64) = REPLICATE('b2', 32), @B CHAR(64) = REPLICATE('c3', 32), @C CHAR(64) = REPLICATE('d4', 32);
DECLARE @added TABLE (FeedbackId INT, EmailId INT, Queued INT);

BEGIN TRAN;
BEGIN TRY
    UPDATE core.SETTING SET SettingValue = N'' WHERE SettingKey = 'FeedbackEmailTo';

    WHILE @i < 20
    BEGIN
        INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 5, @Text = NULL, @Source = N'qa3-fb', @IpHash = @A,
             @Subject = N'QA3', @Body = N'QA3';
        SET @i += 1;
    END
    IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK WHERE IpHash = @A) <> 20 SET @fail = CONCAT(@fail, ' the first 20 of one hash were not all taken;');

    /* another hash is not limited by the first one's twenty */
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 4, @Text = NULL, @Source = N'qa3-fb', @IpHash = @B,
         @Subject = N'QA3', @Body = N'QA3';
    IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK WHERE IpHash = @B) <> 1 SET @fail = CONCAT(@fail, ' another hash was refused;');

    /* twenty rows of a hash 25 hours old do not count */
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, Source, IpHash, CreatedUtc)
    SELECT 3, N'qa3-fb', @C, DATEADD(HOUR, -25, SYSUTCDATETIME()) FROM (SELECT TOP (20) 1 AS x FROM sys.all_objects) n;
    INSERT INTO @added EXEC booking.usp_WebsiteFeedback_Add @Stars = 4, @Text = NULL, @Source = N'qa3-fb', @IpHash = @C,
         @Subject = N'QA3', @Body = N'QA3';
    IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK WHERE IpHash = @C) <> 21 SET @fail = CONCAT(@fail, ' rows older than 24 hours were counted;');

    /* the 21st of the day: refused with the guest's sentence (plain EXEC, last) */
    BEGIN TRY
        EXEC booking.usp_WebsiteFeedback_Add @Stars = 2, @Text = N'21st', @Source = N'qa3-fb', @IpHash = @A, @Subject = N'QA3', @Body = N'QA3';
        SET @fail = CONCAT(@fail, ' the 21st of the day was taken;');
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NULL OR @msg NOT LIKE N'Thank you! We have already received a lot of feedback from you today.%'
        SET @fail = CONCAT(@fail, ' the 21st was not refused with the guest''s sentence (', @msg, ');');
    IF XACT_STATE() <> 1 OR @@TRANCOUNT <> 1 SET @fail = CONCAT(@fail, ' the refusal left the caller''s transaction unusable;');
    IF (SELECT COUNT(*) FROM booking.WEBSITE_FEEDBACK WHERE IpHash = @A) <> 20 SET @fail = CONCAT(@fail, ' the refusal wrote a row;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback day_limit:%s', 16, 1, @fail);
ELSE PRINT 'ok day_limit';
GO

/* ---------------------------------------------------------------- table_checks */
DECLARE @fail NVARCHAR(2000) = NULL, @msg NVARCHAR(2048), @n INT;
DECLARE @bad TABLE (Seq INT IDENTITY(1,1), Stars INT, Source NVARCHAR(40), IpHash CHAR(64), Why NVARCHAR(100));
INSERT INTO @bad (Stars, Source, IpHash, Why) VALUES
    (6, N'qa3-fb', NULL, N'6 stars'), (0, N'qa3-fb', NULL, N'0 stars'),
    (5, N'qa3-fb', '192.0.2.44', N'a raw IPv4 address'), (5, N'qa3-fb', '::1', N'a raw IPv6 address'),
    (5, N'qa3-fb', REPLICATE('A1', 32), N'an upper-case hash'), (5, N'QR-Verdun', NULL, N'an upper-case source'),
    (5, N'qr verdun', NULL, N'a source with a space'), (5, N'', NULL, N'an empty source');

BEGIN TRAN;
BEGIN TRY
    DECLARE @s INT = 1, @stars INT, @src NVARCHAR(40), @h CHAR(64), @why NVARCHAR(100);
    WHILE @s <= (SELECT MAX(Seq) FROM @bad)
    BEGIN
        SELECT @stars = Stars, @src = Source, @h = IpHash, @why = Why FROM @bad WHERE Seq = @s;
        SET @n = NULL;
        BEGIN TRY
            INSERT INTO booking.WEBSITE_FEEDBACK (Stars, Source, IpHash) VALUES (@stars, @src, @h);
            SET @fail = CONCAT(@fail, ' the table took ', @why, ';');
        END TRY
        BEGIN CATCH
            SET @n = ERROR_NUMBER();
        END CATCH;
        IF @n IS NOT NULL AND @n <> 547 SET @fail = CONCAT(@fail, ' ', @why, ' failed with error ', @n, ', not the CHECK;');
        SET @s += 1;
    END

    BEGIN TRY
        EXEC booking.usp_WebsiteFeedback_Add @Stars = 6, @Text = NULL, @Source = N'qa3-fb', @IpHash = NULL, @Subject = N'QA3', @Body = N'QA3';
        SET @fail = CONCAT(@fail, ' the procedure took 6 stars;');
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF ISNULL(@msg, N'') <> N'Please choose from 1 to 5 stars.' SET @fail = CONCAT(@fail, ' 6 stars: ', @msg, ';');
    IF XACT_STATE() <> 1 SET @fail = CONCAT(@fail, ' the refusals left the transaction unusable;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback table_checks:%s', 16, 1, @fail);
ELSE PRINT 'ok table_checks';
GO

/* ---------------------------------------------------------------- list */
DECLARE @fail NVARCHAR(2000) = NULL, @msg NVARCHAR(2048), @R1 INT, @R2 INT, @R3 INT, @R4 INT, @R5 INT, @order NVARCHAR(200);
DECLARE @rows TABLE (Seq INT IDENTITY(1,1), FeedbackId INT, Stars INT, [Text] NVARCHAR(1000), Source NVARCHAR(40), CreatedUtc DATETIME2(0));
DECLARE @sum TABLE ([Count] INT, Average DECIMAL(4,2), Stars1 INT, Stars2 INT, Stars3 INT, Stars4 INT, Stars5 INT);
DECLARE @src TABLE (Source NVARCHAR(40));

BEGIN TRAN;
BEGIN TRY
    /* March 2099 in Beirut is UTC+2 (summer time starts on the last Sunday). The period is 2 to 3 March. */
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, CreatedUtc) VALUES (5, N'1 Mar 23:30 Beirut', N'qa3-fb-a', '2099-03-01T21:30:00'); SET @R1 = SCOPE_IDENTITY();
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, CreatedUtc) VALUES (4, N'2 Mar 00:30 Beirut', N'qa3-fb-a', '2099-03-01T22:30:00'); SET @R2 = SCOPE_IDENTITY();
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, CreatedUtc) VALUES (2, NULL,                  N'qa3-fb-b', '2099-03-02T10:00:00'); SET @R3 = SCOPE_IDENTITY();
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, CreatedUtc) VALUES (5, N'3 Mar 23:59 Beirut', N'qa3-fb-a', '2099-03-03T21:59:00'); SET @R4 = SCOPE_IDENTITY();
    INSERT INTO booking.WEBSITE_FEEDBACK (Stars, [Text], Source, CreatedUtc) VALUES (1, N'4 Mar 00:00 Beirut', N'qa3-fb-a', '2099-03-03T22:00:00'); SET @R5 = SCOPE_IDENTITY();

    INSERT INTO @rows (FeedbackId, Stars, [Text], Source, CreatedUtc)
    EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Part = 'rows';
    SELECT @order = STRING_AGG(CONVERT(NVARCHAR(20), FeedbackId), N',') WITHIN GROUP (ORDER BY Seq) FROM @rows;
    IF ISNULL(@order, N'') <> CONCAT(@R4, N',', @R3, N',', @R2)
        SET @fail = CONCAT(@fail, ' rows of 2-3 Mar: expected ', @R4, ',', @R3, ',', @R2, ' (newest first, Beirut days), got ', @order, ';');

    INSERT INTO @sum EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Part = 'summary';
    IF NOT EXISTS (SELECT 1 FROM @sum WHERE [Count] = 3 AND Average = 3.67 AND Stars1 = 0 AND Stars2 = 1 AND Stars3 = 0 AND Stars4 = 1 AND Stars5 = 1)
        SET @fail = CONCAT(@fail, ' the summary of 2-3 Mar is not 3 rows, average 3.67, 0/1/0/1/1;');

    /* the source filter (cleaned like the website's), then the stars filter */
    DELETE FROM @rows; DELETE FROM @sum;
    INSERT INTO @rows (FeedbackId, Stars, [Text], Source, CreatedUtc)
    EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Source = N' QA3-FB-A ', @Part = 'rows';
    INSERT INTO @sum EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Source = N'qa3-fb-a', @Part = 'summary';
    IF (SELECT COUNT(*) FROM @rows) <> 2 OR EXISTS (SELECT 1 FROM @rows WHERE Source <> N'qa3-fb-a')
       OR NOT EXISTS (SELECT 1 FROM @sum WHERE [Count] = 2 AND Average = 4.50 AND Stars4 = 1 AND Stars5 = 1 AND Stars2 = 0)
        SET @fail = CONCAT(@fail, ' the source filter;');

    DELETE FROM @rows; DELETE FROM @sum;
    INSERT INTO @rows (FeedbackId, Stars, [Text], Source, CreatedUtc)
    EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Stars = 5, @Part = 'rows';
    IF (SELECT COUNT(*) FROM @rows) <> 1 OR NOT EXISTS (SELECT 1 FROM @rows WHERE FeedbackId = @R4)
        SET @fail = CONCAT(@fail, ' the stars filter;');

    /* @MaxRows cuts the rows, never the summary */
    DELETE FROM @rows; DELETE FROM @sum;
    INSERT INTO @rows (FeedbackId, Stars, [Text], Source, CreatedUtc)
    EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @MaxRows = 2, @Part = 'rows';
    INSERT INTO @sum EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @MaxRows = 2, @Part = 'summary';
    SELECT @order = STRING_AGG(CONVERT(NVARCHAR(20), FeedbackId), N',') WITHIN GROUP (ORDER BY Seq) FROM @rows;
    IF ISNULL(@order, N'') <> CONCAT(@R4, N',', @R3) OR (SELECT [Count] FROM @sum) <> 3
        SET @fail = CONCAT(@fail, ' @MaxRows = 2: expected the 2 newest and a summary of 3, got ', @order, ';');

    /* a period with nothing: count 0, no average */
    DELETE FROM @sum;
    INSERT INTO @sum EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-02-01', @ToDate = '2099-02-28', @Part = 'summary';
    IF NOT EXISTS (SELECT 1 FROM @sum WHERE [Count] = 0 AND Average IS NULL AND Stars1 + Stars2 + Stars3 + Stars4 + Stars5 = 0)
        SET @fail = CONCAT(@fail, ' an empty period is not count 0 with no average;');

    /* every source ever stored, whatever the period */
    INSERT INTO @src EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-02-01', @ToDate = '2099-02-28', @Part = 'sources';
    IF NOT EXISTS (SELECT 1 FROM @src WHERE Source = N'qa3-fb-a') OR NOT EXISTS (SELECT 1 FROM @src WHERE Source = N'qa3-fb-b')
       OR (SELECT COUNT(*) FROM @src) <> (SELECT COUNT(DISTINCT Source) FROM booking.WEBSITE_FEEDBACK)
        SET @fail = CONCAT(@fail, ' the sources are not every source stored;');

    /* 366 days is the longest period */
    DELETE FROM @sum;
    INSERT INTO @sum EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-01-01', @ToDate = '2100-01-01', @Part = 'summary';
    IF (SELECT [Count] FROM @sum) <> 5 SET @fail = CONCAT(@fail, ' 366 days (2099-01-01 to 2100-01-01) did not answer the five rows;');

    /* refusals, last (plain EXEC) */
    SET @msg = NULL;
    BEGIN TRY EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-01-01', @ToDate = '2100-01-02', @Part = 'summary'; END TRY
    BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
    IF @msg IS NULL OR @msg NOT LIKE N'Choose a period of 366 days or less%' SET @fail = CONCAT(@fail, ' 367 days were not refused;');
    SET @msg = NULL;
    BEGIN TRY EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-03', @ToDate = '2099-03-02', @Part = 'summary'; END TRY
    BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
    IF @msg IS NULL SET @fail = CONCAT(@fail, ' a reversed period was not refused;');
    SET @msg = NULL;
    BEGIN TRY EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '2099-03-02', @ToDate = '2099-03-03', @Stars = 6, @Part = 'summary'; END TRY
    BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@msg, N'') <> N'Stars must be a whole number from 1 to 5.' SET @fail = CONCAT(@fail, ' 6 stars were not refused;');
    /* the last day there is: no midnight after it, so it is the period's refusal, not a date overflow */
    SET @msg = NULL;
    BEGIN TRY EXEC booking.usp_WebsiteFeedback_GetList @FromDate = '9999-12-01', @ToDate = '9999-12-31', @Part = 'summary'; END TRY
    BEGIN CATCH SET @msg = ERROR_MESSAGE(); END CATCH;
    IF @msg IS NULL OR @msg NOT LIKE N'Choose a period of 366 days or less%' SET @fail = CONCAT(@fail, ' a period ending 9999-12-31 was not refused with the period sentence (', ISNULL(@msg, N'no error'), ');');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback list:%s', 16, 1, @fail);
ELSE PRINT 'ok list';
GO

/* ---------------------------------------------------------------- setting_kept */
DECLARE @fail NVARCHAR(2000) = NULL;

BEGIN TRAN;
BEGIN TRY
    IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo' AND DataType = 'string' AND Section = 'Booking')
        SET @fail = CONCAT(@fail, ' the setting FeedbackEmailTo is not a string of the Booking section;');
    IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'FEEDBACK_VIEW' AND [Name] = N'View table feedback' AND Module = N'Booking')
        SET @fail = CONCAT(@fail, ' the permission FEEDBACK_VIEW is not there with its name and card;');

    UPDATE core.SETTING SET SettingValue = N'qa3-kept@example.invalid' WHERE SettingKey = 'FeedbackEmailTo';

    /* the script's own statement (docs/132_website_feedback.sql, section 3), as a re-run executes it */
    IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo')
    BEGIN
        INSERT INTO core.SETTING (SettingKey, SettingValue, DataType, [Description], Section, SortOrder, ModifiedAt)
        VALUES ('FeedbackEmailTo', N'noreply@mokanco.com.lb', 'string',
                N'Table feedback from the website (the QR card''s "How was your visit?") is e-mailed to these addresses, from the bookings mailbox. Several: separate them with ; or , - empty = kept in HRMS only, no e-mail.',
                'Booking', 31, SYSUTCDATETIME());
        PRINT 'SETTINGS | Booking: FeedbackEmailTo added (noreply@mokanco.com.lb)';
    END

    IF (SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo') <> N'qa3-kept@example.invalid'
        SET @fail = CONCAT(@fail, ' a re-run changed the value the owner set;');
    IF (SELECT COUNT(*) FROM core.SETTING WHERE SettingKey = 'FeedbackEmailTo') <> 1
        SET @fail = CONCAT(@fail, ' a re-run added a second row;');
END TRY
BEGIN CATCH
    SET @fail = CONCAT(@fail, ' error: ', ERROR_MESSAGE());
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fail IS NOT NULL RAISERROR('FAIL 01_website_feedback setting_kept:%s', 16, 1, @fail);
ELSE PRINT 'ok setting_kept';
GO
