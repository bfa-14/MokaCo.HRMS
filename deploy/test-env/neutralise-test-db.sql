/* ============================================================================
   deploy/test-env/neutralise-test-db.sql — make a copy of production safe to run a second API on.

   MokaCo_HRMS_Test is restored from a production backup, so it carries production's settings and
   devices. A test API started on it unchanged would:
     * e-mail and WhatsApp real staff and guests (EmailWorker, every minute);
     * read the real fingerprint terminals. Worse, "Clear machine log" reads a terminal into THIS
       database and then erases the terminal's own log, so production loses those punches for good.
       The Pull now / Clear buttons ignore MachinePullEnabled and IsActive: only an empty PullIp
       stops them (MachinePullService);
     * accept website bookings: a MISSING BookingWebsiteEnabled row means ON (PublicBookingGate);
     * carry production's payment keys (script 119). The test server has its own signing key, so it cannot
       open them - and a saved key it cannot open hides the test keys of its own server file;
     * carry production's SIS link (script 127): switched on, with a SIS user encrypted by production's key, so
       every test approval would record a failed posting to SIS; and (script 133) send by itself, once a test SIS link
       is switched on, a run production approved and never posted, or a booking production took (bookings to SIS).
   It also turns the copy's Google sign-in gate off (docs/97_google_signin_gate.sql): production's
   switch would otherwise come along, and the test copy's gate is turned on by hand when it is tried.

   Run it after every restore and BEFORE mokaco-api-test starts; refresh-test-db.sh does both.
   Refuses to run in any database but MokaCo_HRMS_Test. Idempotent.
     sqlcmd -S 127.0.0.1 -U sa -C -I -b -d MokaCo_HRMS_Test -i neutralise-test-db.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;

-- ONE BATCH, NO GO: the guard's THROW ends the whole script, whatever runs it and with or without
-- sqlcmd -b. Split into batches, the ones after the guard would still run in the wrong database.
IF DB_NAME() <> N'MokaCo_HRMS_Test'
    THROW 50000, N'neutralise-test-db.sql runs only in MokaCo_HRMS_Test (sqlcmd -d MokaCo_HRMS_Test). Nothing was changed.', 1;

BEGIN TRANSACTION;

/* 1. Settings. A missing row already means "off" for each of these except BookingWebsiteEnabled,
      so that one is inserted when absent. The two secrets are blanked as well: production's mail
      password and WhatsApp token have no business in a copy. */
UPDATE s
SET SettingValue = v.V, ModifiedAt = SYSUTCDATETIME()
FROM core.SETTING s
JOIN (VALUES
    ('SmtpHost',              N''),     -- EmailWorker: no host = nothing queued or sent
    ('SmtpPassword',          N''),
    ('WhatsAppEnabled',       N'0'),
    ('WhatsAppAccessToken',   N''),
    ('MachinePullEnabled',    N'0'),    -- the scheduled pull; the buttons are step 3
    ('BookingWebsiteEnabled', N'0'),
    ('BookingCorsOrigins',    N''),
    ('BookingApiKey',         N''),
    ('BookingNotifyEmail',    N''),
    ('BookingSmtpHost',       N''),     -- QA3: booking mail now has its own account (script 104);
    ('BookingSmtpUser',       N''),     --   blank it too, or a test status change on a copied
    ('BookingSmtpPassword',   N''),     --   booking mails the real guest from the real mailbox
    ('GoogleSignInRequired',  N'0')     -- the gate; a missing row is off as well
) v (K, V) ON v.K = s.SettingKey;

IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'BookingWebsiteEnabled')
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType, [Description], ModifiedAt)
    VALUES ('BookingWebsiteEnabled', N'0', 'bool',
            N'Test copy: website bookings off (deploy/test-env/neutralise-test-db.sql).', SYSUTCDATETIME());

/* 2. The outbox. Pending rows would go out the moment somebody gives this copy a mail server.
      Failed is never picked up again (core.usp_Email_GetPending reads Pending only). */
UPDATE core.EMAIL_OUTBOX
SET [Status] = 'Failed',
    Error    = N'Not sent: test copy of production (deploy/test-env/neutralise-test-db.sql).'
WHERE [Status] = 'Pending';

/* 3. The fingerprint terminals: no address, so neither the worker nor a button can reach one. */
UPDATE attendance.DEVICE
SET PullEnabled = 0, PullIp = NULL
WHERE PullEnabled = 1 OR PullIp IS NOT NULL;

/* 4. Production's sign-ins. The copy holds the refresh tokens that were live in production when
      the backup was taken; with them, a production session could be renewed on the test API.
      Everyone signs in to the test copy afresh. */
DELETE FROM security.REFRESH_TOKEN;

/* 5. Payment gateways (script 119; a backup older than it has no such tables). The saved keys that CAME WITH
      THE BACKUP, test and live alike, are removed: they are production's secrets, this server cannot open them,
      and while they sit there the gateway reads "keys cannot be opened" instead of using the test keys of its
      own server file. A gateway production runs live is put on test, so nothing on the test side (Check,
      Refund, the gateway test page) starts out pointing at the real bank or at Whish with real money.
      "Came with the backup" = saved before this database was last restored (msdb keeps that time, in the
      server's local time). Keys typed into the test side afterwards are newer and are left alone, so running
      this again (refresh-test-db.sh --in-place, setup-test-api.sh) does not wipe them. No restore on record:
      nothing here came from a backup, nothing is removed. The history and the payment log stay: they are what
      one comes here to look at. Dynamic SQL: the tables may not exist. */
DECLARE @RestoredUtc DATETIME2(0) =
    (SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, GETDATE(), GETUTCDATE()), MAX(restore_date))
     FROM msdb.dbo.restorehistory WHERE destination_database_name = DB_NAME());
IF OBJECT_ID(N'booking.GATEWAY_CONFIG', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'DELETE FROM booking.GATEWAY_CONFIG WHERE ModifiedAtUtc < @At;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;
IF OBJECT_ID(N'booking.GATEWAY', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE booking.GATEWAY SET ActiveMode = ''test''
                             WHERE ActiveMode = ''live'' AND (ModifiedAtUtc IS NULL OR ModifiedAtUtc < @At);',
         N'@At DATETIME2(0)', @At = @RestoredUtc;

/* 6. The SIS link (script 127; a backup older than it has no such table). What was saved before the restore is
      production's: the link is switched off (a test approval then records "the link was off", nothing else), an
      address typed in production is cleared (blank = the test SIS on a test server), and production's SIS user is
      removed (this server could not open it anyway). Same rule as step 5: what was typed on the test side after the
      restore is newer and is kept, so running this again does not undo it. The company, category, branch map and
      the posting log stay: the test SIS is a copy of the live one. On the test side, type the test SIS user on
      Settings > SIS link, press Test connection, then switch the link on. Production's database key (none is used
      there) and the mark of a password SIS refused go too: both belong to what was cleared. */
IF COL_LENGTH(N'payroll.SIS_LINK', N'DatabaseKey') IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE payroll.SIS_LINK SET DatabaseKey = NULL WHERE ModifiedAtUtc < @At AND DatabaseKey IS NOT NULL;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;
IF COL_LENGTH(N'payroll.SIS_LINK', N'SignInRefusedAtUtc') IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE payroll.SIS_LINK SET SignInRefusedAtUtc = NULL
                             WHERE (ModifiedAtUtc < @At OR CredentialsAtUtc < @At) AND SignInRefusedAtUtc IS NOT NULL;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;
IF OBJECT_ID(N'payroll.SIS_LINK', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE payroll.SIS_LINK SET [Enabled] = 0, BaseUrl = NULL, ModifiedAtUtc = SYSUTCDATETIME()
                             WHERE ModifiedAtUtc < @At;
                             UPDATE payroll.SIS_LINK SET CredentialsCipher = NULL WHERE CredentialsAtUtc < @At AND CredentialsCipher IS NOT NULL;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;

/* 7. The sends to SIS (script 133; a backup older than it has no such table). The copy's posting log and send log stay
      (they are what one comes here to look at), but what production approved or recorded before the restore is never
      sent again from here to another SIS: the payroll sweep posts by itself only runs approved after
      sis.SETTINGS.InstalledAtUtc, which is moved to the moment of the restore (the copy's day). A run approved on
      the test side afterwards is newer and is swept as usual. Idempotent: a later moment is kept. */
IF OBJECT_ID(N'sis.SETTINGS', N'U') IS NOT NULL AND @RestoredUtc IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE sis.SETTINGS SET InstalledAtUtc = @At WHERE SettingsId = 1 AND InstalledAtUtc < @At;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;

/* 8. Bookings to SIS (script 133's bookings part). "Send bookings to SIS" is switched OFF on the copy, and its first day
      (only bookings created from it are ever sent, and the worker sends nothing of an older booking - its copied SIS state
      included) is moved to the day AFTER the restore in Beirut, so no booking production took - not even one of the
      restore's own day - is ever sent from here to another SIS. The copied SIS states stay as they are (posted, refused,
      waiting) for reading. Switched on later on the test side, it keeps this day (bookings made on the test side from the
      next day are sent to the test SIS). Idempotent: a later day is kept. */
DECLARE @BookingsFrom DATE = DATEADD(DAY, 1, CAST(@RestoredUtc AT TIME ZONE 'UTC' AT TIME ZONE 'Middle East Standard Time' AS DATE));
IF COL_LENGTH(N'sis.SETTINGS', N'BookingsFromDate') IS NOT NULL AND @BookingsFrom IS NOT NULL
    EXEC sys.sp_executesql N'UPDATE sis.SETTINGS
                             SET BookingsOn = 0,
                                 BookingsFromDate = CASE WHEN BookingsFromDate IS NULL OR BookingsFromDate < @Day THEN @Day ELSE BookingsFromDate END
                             WHERE SettingsId = 1;',
         N'@Day DATE', @Day = @BookingsFrom;

COMMIT;

/* What it left, for the operator to read. */
SELECT SettingKey, SettingValue
FROM core.SETTING
WHERE SettingKey IN ('SmtpHost', 'WhatsAppEnabled', 'MachinePullEnabled', 'BookingWebsiteEnabled',
                     'BookingCorsOrigins', 'BookingApiKey', 'BookingNotifyEmail', 'BookingSmtpHost',
                     'GoogleSignInRequired')
ORDER BY SettingKey;

SELECT (SELECT COUNT(*) FROM core.EMAIL_OUTBOX WHERE [Status] = 'Pending')  AS PendingOutbox,
       (SELECT COUNT(*) FROM attendance.DEVICE WHERE PullIp IS NOT NULL)    AS DevicesWithAddress;

IF OBJECT_ID(N'booking.GATEWAY_CONFIG', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT
       (SELECT COUNT(*) FROM booking.GATEWAY_CONFIG WHERE ModifiedAtUtc < @At)                    AS CopiedGatewayKeys,
       (SELECT COUNT(*) FROM booking.GATEWAY WHERE ActiveMode = ''live''
                                               AND (ModifiedAtUtc IS NULL OR ModifiedAtUtc < @At)) AS CopiedGatewaysOnLive,
       (SELECT COUNT(*) FROM booking.GATEWAY_CONFIG)                                              AS KeysTypedHere;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;

IF OBJECT_ID(N'payroll.SIS_LINK', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT
       (SELECT COUNT(*) FROM payroll.SIS_LINK WHERE [Enabled] = 1 AND ModifiedAtUtc < @At)                      AS CopiedSisLinkOn,
       (SELECT COUNT(*) FROM payroll.SIS_LINK WHERE CredentialsCipher IS NOT NULL AND CredentialsAtUtc < @At)   AS CopiedSisUser;',
         N'@At DATETIME2(0)', @At = @RestoredUtc;

IF COL_LENGTH(N'sis.SETTINGS', N'BookingsFromDate') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT CAST(ISNULL(BookingsOn, 0) AS BIT) AS SendBookingsToSis, BookingsFromDate AS BookingsSentFrom
       FROM sis.SETTINGS WHERE SettingsId = 1;';

IF OBJECT_ID(N'sis.SETTINGS', N'U') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT InstalledAtUtc AS SisSweepFromUtc,
       (SELECT COUNT(*) FROM payroll.PAYROLL_RUN r WHERE r.[Status] = ''Approved'' AND r.ApprovedAt >= s.InstalledAtUtc
          AND NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING p WHERE p.PayrollRunId = r.PayrollRunId)) AS RunsTheSweepWouldSend
       FROM sis.SETTINGS s WHERE s.SettingsId = 1;';
