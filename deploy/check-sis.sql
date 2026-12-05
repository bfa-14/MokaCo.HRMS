/* =====================================================================================================================
   deploy/check-sis.sql - READ ONLY: what reached SIS, what did not, and why (scripts 127 and 133).

   Run it on the server, on the live database (the copy synced to the VM):
     /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS -i ~/src/MokaCo.HRMS/deploy/check-sis.sql
   sqlcmd asks for the password (no -P: never put it on the command line or in a chat). Run it WITHOUT -b, so one
   failing section does not hide the others. The whole answer is printed as plain lines at the end: paste it back.

   It only reads. It writes nothing to the database: its only work tables are #temporary ones of this session, and the
   one procedure it runs, payroll.usp_SisPosting_Costs, is the pure read the posting itself uses (what each HRMS branch
   costs). It never shows a password, a token or the encrypted SIS user (only whether one is saved), and of the SIS
   address only the host. It works before and after script 133 (the parts of 133 are read only when they exist).

   What it prints:
     1. whether scripts 127 and 133 are in this database, when 127 was FIRST applied here (= when the SIS link existed)
        and when 133 was (the automatic sweep posts only runs approved after it)
     2. the SIS link now: on/off, host, company, SIS user saved or not, a refused sign-in, date rule, "employees with no
        branch go to"
     3. the branch map: where each HRMS branch's staff are sent (with 133: SIS's code; an unmatched branch is not sent)
     4. the last 6 payroll runs, each with a plain VERDICT (LINK OFF AT APPROVAL / APPROVED BEFORE THE SIS LINK EXISTED /
        NO ATTEMPT RECORDED although approved after / REFUSED BY SIS: <SIS's words> / STOPPED IN HRMS / ANSWER LOST /
        POSTED with its EXP numbers / NOT APPROVED), its attempts and the rows of each attempt (with 133: SIS's answer
        per row)
     5. for the newest approved runs not posted: what a send would carry per HRMS branch now, and what would stop it
     6. with 133: the last 20 sends of the send log (sis.SEND_LOG), and the bookings sent to SIS: the switch, its first
        day and "bookings belong to", the invoices and payments by state, and each booking not done with its sentence
     7. a short summary for the newest approved run
   ===================================================================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET XACT_ABORT OFF;
IF OBJECT_ID('tempdb..#out') IS NOT NULL DROP TABLE #out;
CREATE TABLE #out (n INT IDENTITY(1,1) PRIMARY KEY, line NVARCHAR(4000) NULL);
IF OBJECT_ID('tempdb..#facts') IS NOT NULL DROP TABLE #facts;
CREATE TABLE #facts (K VARCHAR(40) NOT NULL PRIMARY KEY, V NVARCHAR(400) NULL, D DATETIME2(0) NULL);
GO

/* ---------------------------------------------------------------- 0 + 1. where we are, and script 127 */
DECLARE @utc DATETIME2(0) = SYSUTCDATETIME();
DECLARE @localOffset INT = DATEDIFF(MINUTE, GETUTCDATE(), GETDATE());   -- sys.objects dates are in the server's local time
DECLARE @first127 DATETIME2(0) = (SELECT DATEADD(MINUTE, -@localOffset, create_date) FROM sys.objects WHERE object_id = OBJECT_ID('payroll.SIS_POSTING'));
DECLARE @procs127 DATETIME2(0) = (SELECT DATEADD(MINUTE, -@localOffset, MAX(modify_date)) FROM sys.objects
                                  WHERE object_id IN (OBJECT_ID('payroll.usp_SisPosting_Start'), OBJECT_ID('payroll.usp_SisPosting_Finish'),
                                                      OBJECT_ID('payroll.usp_SisLink_SignInRefused'), OBJECT_ID('payroll.usp_SisLink_Get')));
DECLARE @costs128 BIT = CASE WHEN CHARINDEX(N'script 128', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_SisPosting_Costs')), N'')) > 0 THEN 1 ELSE 0 END;

DECLARE @first133 DATETIME2(0) = NULL;
IF OBJECT_ID('sis.SETTINGS', 'U') IS NOT NULL
    EXEC sys.sp_executesql N'SELECT @d = InstalledAtUtc FROM sis.SETTINGS WHERE SettingsId = 1', N'@d DATETIME2(0) OUTPUT', @d = @first133 OUTPUT;
INSERT INTO #facts (K, D) VALUES ('first127', @first127), ('first133', @first133);

INSERT INTO #out (line) VALUES
 (N'==== SIS CHECK (read only, deploy/check-sis.sql) ==========================================================='),
 (CONCAT(N'database ', DB_NAME(), N' on ', @@SERVERNAME, N'; now ', CONVERT(NVARCHAR(19), @utc, 120), N' UTC = ',
         CONVERT(NVARCHAR(19), CAST(CAST(@utc AS DATETIMEOFFSET) AT TIME ZONE 'Middle East Standard Time' AS DATETIME2(0)), 120), N' Beirut')),
 (N''),
 (N'1. SCRIPT 127 IN THIS DATABASE'),
 (CONCAT(N'   tables: SIS_LINK ', IIF(OBJECT_ID('payroll.SIS_LINK', 'U') IS NULL, N'MISSING', N'yes'),
         N', SIS_BRANCH_MAP ', IIF(OBJECT_ID('payroll.SIS_BRANCH_MAP', 'U') IS NULL, N'MISSING', N'yes'),
         N', SIS_POSTING ', IIF(OBJECT_ID('payroll.SIS_POSTING', 'U') IS NULL, N'MISSING', N'yes'),
         N', SIS_POSTING_ROW ', IIF(OBJECT_ID('payroll.SIS_POSTING_ROW', 'U') IS NULL, N'MISSING', N'yes'))),
 (CONCAT(N'   procedures: usp_SisPosting_Start ', IIF(OBJECT_ID('payroll.usp_SisPosting_Start') IS NULL, N'MISSING', N'yes'),
         N', usp_SisPosting_Costs ', IIF(OBJECT_ID('payroll.usp_SisPosting_Costs') IS NULL, N'MISSING', IIF(@costs128 = 1, N'yes (128''s version)', N'yes (127''s version: 128 not applied or put back by a re-run of 127)')),
         N', marker usp_SisLink_SignInRefused ', IIF(OBJECT_ID('payroll.usp_SisLink_SignInRefused') IS NULL, N'MISSING (an earlier copy of 127, or none)', N'yes'))),
 (CONCAT(N'   columns: SIS_LINK.DatabaseKey ', IIF(COL_LENGTH('payroll.SIS_LINK', 'DatabaseKey') IS NULL, N'MISSING', N'yes'),
         N', SIS_LINK.SignInRefusedAtUtc ', IIF(COL_LENGTH('payroll.SIS_LINK', 'SignInRefusedAtUtc') IS NULL, N'MISSING', N'yes'),
         N', SIS_POSTING.RetryAfterUtc ', IIF(COL_LENGTH('payroll.SIS_POSTING', 'RetryAfterUtc') IS NULL, N'MISSING', N'yes'))),
 (CASE WHEN @first127 IS NULL
       THEN N'   SCRIPT 127 IS NOT APPLIED HERE: the HRMS never posted any run of this database to SIS, and nothing posts old runs later by itself.'
       ELSE CONCAT(N'   127 FIRST applied here: ', CONVERT(NVARCHAR(16), @first127, 120), N' UTC (the posting log table was created then); its procedures last (re)applied ',
                   CONVERT(NVARCHAR(16), @procs127, 120), N' UTC (= when the SIS link existed). A run approved before that was never posted by itself.') END),
 (CASE WHEN @first133 IS NULL
       THEN N'   SCRIPT 133 IS NOT APPLIED HERE: no send log, no SIS answers per row, unmatched branches still go to the default SIS branch, and nothing posts a run the restart lost.'
       ELSE CONCAT(N'   133 FIRST applied here: ', CONVERT(NVARCHAR(16), @first133, 120), N' UTC. Every send to SIS is logged since; the API posts by itself (within 5 minutes of running) an approved run with no attempt only when it was approved after this moment.') END);
GO

/* the whole posting log in one line: no row at all means nothing was ever approved (or posted by hand) since 127 */
IF OBJECT_ID('payroll.SIS_POSTING', 'U') IS NOT NULL
    INSERT INTO #out (line)
    SELECT CONCAT(N'   posting log, all runs: ', COUNT(*), N' attempt(s) ever',
                  IIF(COUNT(*) = 0, N' - NO run was ever approved or posted by hand while this API had 127 (an approval with the link off still leaves a Skipped attempt)',
                      CONCAT(N' (Posted ', SUM(IIF([Status] = 'Posted', 1, 0)), N', Failed ', SUM(IIF([Status] = 'Failed', 1, 0)),
                             N', Skipped ', SUM(IIF([Status] = 'Skipped', 1, 0)), N', Pending ', SUM(IIF([Status] = 'Pending', 1, 0)),
                             N'; after an approval ', SUM(IIF([Trigger] = 'Approve', 1, 0)), N', by hand ', SUM(IIF([Trigger] = 'Manual', 1, 0)),
                             N'); the latest started ', CONVERT(NVARCHAR(16), MAX(StartedAtUtc), 120), N' UTC')))
    FROM payroll.SIS_POSTING;
GO

/* ---------------------------------------------------------------- 2. the link */
INSERT INTO #out (line) VALUES (N''), (N'2. THE SIS LINK NOW (Settings > SIS link)');
IF OBJECT_ID('payroll.SIS_LINK', 'U') IS NULL
BEGIN
    INSERT INTO #out (line) VALUES (N'   no SIS_LINK table (script 127 is not applied)');
    RETURN;
END
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1)
BEGIN
    INSERT INTO #out (line) VALUES (N'   SIS_LINK has no row: the API reads that as "off". Applying 127 again inserts it (off).');
    RETURN;
END
BEGIN TRY
    DECLARE @sql NVARCHAR(MAX) = N'
    SELECT @Enabled = l.[Enabled], @BaseUrl = l.BaseUrl, @CompanyRef = l.CompanyRef, @Category = l.CategoryName, @Payment = l.PaymentType,
           @DateRule = l.DateRule, @DefId = l.DefaultSisBranchId, @DefName = l.DefaultSisBranchName,
           @HasUser = CASE WHEN l.CredentialsCipher IS NULL OR DATALENGTH(l.CredentialsCipher) = 0 THEN 0 ELSE 1 END,
           @UserAt = l.CredentialsAtUtc, @UserBy = cu.Username, @ModAt = l.ModifiedAtUtc, @ModBy = mu.Username,
           @DbKey = ' + IIF(COL_LENGTH('payroll.SIS_LINK', 'DatabaseKey') IS NULL, N'NULL', N'l.DatabaseKey') + N',
           @Refused = ' + IIF(COL_LENGTH('payroll.SIS_LINK', 'SignInRefusedAtUtc') IS NULL, N'NULL', N'l.SignInRefusedAtUtc') + N'
    FROM payroll.SIS_LINK l
    LEFT JOIN security.[USER] cu ON cu.UserId = l.CredentialsByUserId
    LEFT JOIN security.[USER] mu ON mu.UserId = l.ModifiedByUserId
    WHERE l.LinkId = 1;';
    DECLARE @Enabled BIT, @BaseUrl NVARCHAR(200), @CompanyRef NVARCHAR(100), @Category NVARCHAR(100), @Payment VARCHAR(10), @DateRule VARCHAR(10),
            @DefId INT, @DefName NVARCHAR(200), @HasUser BIT, @UserAt DATETIME2, @UserBy NVARCHAR(200), @ModAt DATETIME2, @ModBy NVARCHAR(200),
            @DbKey VARCHAR(20), @Refused DATETIME2;
    EXEC sys.sp_executesql @sql,
        N'@Enabled BIT OUTPUT, @BaseUrl NVARCHAR(200) OUTPUT, @CompanyRef NVARCHAR(100) OUTPUT, @Category NVARCHAR(100) OUTPUT, @Payment VARCHAR(10) OUTPUT,
          @DateRule VARCHAR(10) OUTPUT, @DefId INT OUTPUT, @DefName NVARCHAR(200) OUTPUT, @HasUser BIT OUTPUT, @UserAt DATETIME2 OUTPUT,
          @UserBy NVARCHAR(200) OUTPUT, @ModAt DATETIME2 OUTPUT, @ModBy NVARCHAR(200) OUTPUT, @DbKey VARCHAR(20) OUTPUT, @Refused DATETIME2 OUTPUT',
        @Enabled OUTPUT, @BaseUrl OUTPUT, @CompanyRef OUTPUT, @Category OUTPUT, @Payment OUTPUT, @DateRule OUTPUT, @DefId OUTPUT, @DefName OUTPUT,
        @HasUser OUTPUT, @UserAt OUTPUT, @UserBy OUTPUT, @ModAt OUTPUT, @ModBy OUTPUT, @DbKey OUTPUT, @Refused OUTPUT;

    /* the host only: no scheme, no path, and nothing before an @ (never a user or password typed into the address) */
    DECLARE @h NVARCHAR(400) = LTRIM(RTRIM(ISNULL(@BaseUrl, N'')));
    SET @h = CASE WHEN CHARINDEX(N'://', @h) > 0 THEN SUBSTRING(@h, CHARINDEX(N'://', @h) + 3, 400) ELSE @h END;
    SET @h = LEFT(@h, PATINDEX(N'%[/?#]%', @h + N'/') - 1);
    SET @h = CASE WHEN CHARINDEX(N'@', @h) > 0 THEN SUBSTRING(@h, CHARINDEX(N'@', @h) + 1, 400) ELSE @h END;

    INSERT INTO #facts (K, V) VALUES ('enabled', CAST(@Enabled AS NVARCHAR(1))), ('dateRule', @DateRule), ('defaultSis', CAST(@DefId AS NVARCHAR(20))),
                                     ('defaultSisName', @DefName), ('hasUser', CAST(@HasUser AS NVARCHAR(1))), ('company', @CompanyRef);
    INSERT INTO #facts (K, D) VALUES ('refused', @Refused), ('linkSaved', @ModAt), ('userSaved', @UserAt);

    INSERT INTO #out (line) VALUES
     (CONCAT(N'   link: ', IIF(@Enabled = 1, N'ON', N'OFF (an approval then records a Skipped attempt "the SIS link was off"; nothing is retried by itself)'))),
     (CONCAT(N'   address: ', IIF(@h = N'', N'blank = this server''s default (production API: sis.mokanco.com.lb; any other: test.82-146-175-34.sslip.io)', N'host ' + @h),
             N'; SIS database key: ', ISNULL(@DbKey, N'none'), IIF(@DbKey IS NOT NULL, N' (production needs none: a key the live SIS does not know is its 404)', N''))),
     (CONCAT(N'   SIS company: ', ISNULL(@CompanyRef, N'NOT SET'))),
     (CONCAT(N'   SIS user: ', IIF(@HasUser = 1, CONCAT(N'saved (encrypted) ', CONVERT(NVARCHAR(16), @UserAt, 120), N' UTC by ', ISNULL(@UserBy, N'?')), N'NOT SAVED'))),
     (CONCAT(N'   refused sign-in: ', IIF(@Refused IS NULL, N'none recorded',
             CONCAT(CONVERT(NVARCHAR(16), @Refused, 120), N' UTC - SIS refused the saved password (or locked the SIS user); NOTHING signs in to SIS until the SIS user or the link''s settings are saved again')))),
     (CONCAT(N'   category: ', @Category, N'; paid by: ', @Payment, N'; date rule: ', @DateRule,
             CASE @DateRule WHEN 'PeriodEnd' THEN N' (a primary run is dated its last day: sent after the month, the SIS user needs Controls.BackDate, and that day must not be closed in SIS)'
                            WHEN 'SendDay' THEN N' (dated SIS''s working day when it is sent)' ELSE N'' END)),
     (CASE WHEN OBJECT_ID('sis.SEND_LOG', 'U') IS NOT NULL
           THEN CONCAT(N'   employees with no branch go to: ', IIF(@DefId IS NULL, N'not chosen (staff with no branch and a cost then stop the send: "Give a branch to ...")',
                       CONCAT(N'SIS branch ', @DefId, N' ', ISNULL(@DefName, N''))), N'. Since 133 it never takes an unmatched HRMS branch.')
           ELSE CONCAT(N'   default SIS branch: ', IIF(@DefId IS NULL, N'none (an HRMS branch with no SIS branch, or staff with no branch, then stops the posting unless they cost 0 or less)',
                       CONCAT(@DefId, N' ', ISNULL(@DefName, N'')))) END),
     (CONCAT(N'   settings last saved: ', CONVERT(NVARCHAR(16), @ModAt, 120), N' UTC by ', ISNULL(@ModBy, N'nobody (as script 127 left it)'),
             N' (the database keeps no history of on/off: the attempts below say what the link was when each run was sent)')),
     (CONCAT(N'   what stops a sign-in now, as far as the database can tell: ',
             CASE WHEN @HasUser = 0 THEN N'the SIS user is not saved'
                  WHEN @CompanyRef IS NULL THEN N'the SIS company is not set'
                  WHEN @Refused IS NOT NULL THEN N'the refused password above'
                  ELSE N'nothing (the address, the certificate, a SIS user saved on another server, and everything on SIS''s side are checked only by the API: Settings > SIS link > Test connection)' END));
END TRY
BEGIN CATCH
    INSERT INTO #out (line) VALUES (CONCAT(N'   could not read the link: ', ERROR_MESSAGE()));
END CATCH
GO

/* ---------------------------------------------------------------- 3. the branch map */
INSERT INTO #out (line) VALUES (N''), (N'3. THE BRANCH MAP (HRMS branch -> SIS branch; the branch is the employee''s branch on the period''s last day)');
IF OBJECT_ID('payroll.SIS_BRANCH_MAP', 'U') IS NULL OR OBJECT_ID('payroll.SIS_LINK', 'U') IS NULL
BEGIN
    INSERT INTO #out (line) VALUES (N'   no map (script 127 is not applied)');
    RETURN;
END
BEGIN TRY
    DECLARE @DefId INT, @DefName NVARCHAR(200);
    DECLARE @has133 BIT = IIF(COL_LENGTH('payroll.SIS_BRANCH_MAP', 'SisBranchCode') IS NOT NULL, 1, 0);
    SELECT @DefId = DefaultSisBranchId, @DefName = DefaultSisBranchName FROM payroll.SIS_LINK WHERE LinkId = 1;
    DECLARE @codes TABLE (BranchId INT PRIMARY KEY, Code NVARCHAR(50), HeadOffice BIT);
    IF @has133 = 1
        INSERT INTO @codes (BranchId, Code, HeadOffice)
        EXEC sys.sp_executesql N'SELECT BranchId, SisBranchCode, SisIsHeadOffice FROM payroll.SIS_BRANCH_MAP';
    INSERT INTO #out (line)
    SELECT CONCAT(N'   [', b.BranchId, N'] ', b.Name, IIF(ISNULL(b.IsActive, 1) = 0, N' (inactive)', N''), N' -> ',
                  CASE WHEN m.SisBranchId IS NOT NULL THEN CONCAT(N'SIS branch ', m.SisBranchId, N' ', ISNULL(m.SisBranchName, N''),
                                                                  IIF(c.Code IS NOT NULL, N' (code ' + c.Code + N')', N''), IIF(c.HeadOffice = 1, N' - Head office', N''))
                       WHEN @has133 = 1 THEN N'NOT MATCHED: a send with staff of this branch costing more than 0 stops ("Match the branch ... with SIS first.")'
                       WHEN @DefId IS NOT NULL THEN CONCAT(N'not mapped: the default SIS branch ', @DefId, N' ', ISNULL(@DefName, N''))
                       ELSE N'NOT MAPPED and no default: a posting with staff of this branch costing more than 0 stops ("... has no SIS branch")' END)
    FROM hr.BRANCH b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
    LEFT JOIN @codes c ON c.BranchId = b.BranchId
    ORDER BY CASE WHEN ISNULL(b.IsActive, 1) = 1 THEN 0 ELSE 1 END, b.Name, b.BranchId;
    INSERT INTO #out (line)
    SELECT CONCAT(N'   leftover map row of a deleted HRMS branch ', m.BranchId, N' -> SIS ', m.SisBranchId, N' (never read)')
    FROM payroll.SIS_BRANCH_MAP m WHERE NOT EXISTS (SELECT 1 FROM hr.BRANCH b WHERE b.BranchId = m.BranchId);
    INSERT INTO #out (line) VALUES (CONCAT(N'   staff with no branch go to: ', CASE WHEN @DefId IS NULL THEN N'NOTHING (not chosen): a send with such staff costing more than 0 stops' ELSE CONCAT(N'SIS branch ', @DefId, N' ', @DefName) END));
END TRY
BEGIN CATCH
    INSERT INTO #out (line) VALUES (CONCAT(N'   could not read the map: ', ERROR_MESSAGE()));
END CATCH
GO

/* ---------------------------------------------------------------- 4. the last 6 runs, their attempts and rows */
IF OBJECT_ID('tempdb..#runs') IS NOT NULL DROP TABLE #runs;
IF OBJECT_ID('tempdb..#att') IS NOT NULL DROP TABLE #att;
IF OBJECT_ID('tempdb..#rows') IS NOT NULL DROP TABLE #rows;
CREATE TABLE #runs (PayrollRunId INT PRIMARY KEY, RunType VARCHAR(20), PeriodYearMonth VARCHAR(7), PeriodStart DATE, PeriodEnd DATE, [Status] VARCHAR(20),
                    CreatedAt DATETIME2(0), ApprovedAt DATETIME2(0), ApprovedBeirut DATETIME2(0), ApprovedBy NVARCHAR(200), LockedEarly BIT, Payslips INT,
                    CancelledAt DATETIME2(0));
CREATE TABLE #att (SisPostingId INT PRIMARY KEY, PayrollRunId INT, Attempt INT, [Status] VARCHAR(10), [Trigger] VARCHAR(10), Host NVARCHAR(400),
                   CompanyRef NVARCHAR(100), ExpenseDate DATE, TotalUsd DECIMAL(18,2), ExpenseNumbers NVARCHAR(1000), [Message] NVARCHAR(2000),
                   UserName NVARCHAR(200), StartedAtUtc DATETIME2(0), FinishedAtUtc DATETIME2(0), RetryAfterUtc DATETIME2(0), Cause VARCHAR(40));
CREATE TABLE #rows (SisPostingId INT, RowNo INT, SisBranchId INT, SisBranchName NVARCHAR(200), HrmsBranches NVARCHAR(1000), EmployeeCount INT,
                    Amount DECIMAL(18,2), Reference VARCHAR(100), Sent BIT, Note NVARCHAR(400), ExpenseNumber NVARCHAR(40), SisExpenseId INT,
                    SisAction VARCHAR(10), SisErrors NVARCHAR(2000));
GO

INSERT INTO #runs (PayrollRunId, RunType, PeriodYearMonth, PeriodStart, PeriodEnd, [Status], CreatedAt, ApprovedAt, ApprovedBeirut, ApprovedBy, LockedEarly, Payslips, CancelledAt)
SELECT TOP 6 r.PayrollRunId, r.RunType, r.PeriodYearMonth, r.PeriodStart, r.PeriodEnd, r.[Status], r.CreatedAt, r.ApprovedAt,
       CASE WHEN r.ApprovedAt IS NOT NULL THEN CAST(CAST(r.ApprovedAt AS DATETIMEOFFSET) AT TIME ZONE 'Middle East Standard Time' AS DATETIME2(0)) END,
       u.Username, r.LockedEarly, (SELECT COUNT(*) FROM payroll.PAYSLIP ps WHERE ps.PayrollRunId = r.PayrollRunId), r.CancelledAt
FROM payroll.PAYROLL_RUN r
LEFT JOIN security.[USER] u ON u.UserId = r.ApprovedByUserId
ORDER BY r.PayrollRunId DESC;
GO

IF OBJECT_ID('payroll.SIS_POSTING', 'U') IS NOT NULL
BEGIN TRY
    DECLARE @sql NVARCHAR(MAX) = N'
    INSERT INTO #att (SisPostingId, PayrollRunId, Attempt, [Status], [Trigger], Host, CompanyRef, ExpenseDate, TotalUsd, ExpenseNumbers, [Message],
                      UserName, StartedAtUtc, FinishedAtUtc, RetryAfterUtc)
    SELECT p.SisPostingId, p.PayrollRunId, p.Attempt, p.[Status], p.[Trigger], h3.Host, p.CompanyRef, p.ExpenseDate, p.TotalUsd, p.ExpenseNumbers, p.[Message],
           u.Username, p.StartedAtUtc, p.FinishedAtUtc, ' + IIF(COL_LENGTH('payroll.SIS_POSTING', 'RetryAfterUtc') IS NULL, N'NULL', N'p.RetryAfterUtc') + N'
    FROM payroll.SIS_POSTING p
    JOIN #runs r ON r.PayrollRunId = p.PayrollRunId
    LEFT JOIN security.[USER] u ON u.UserId = p.UserId
    CROSS APPLY (SELECT LTRIM(RTRIM(ISNULL(p.BaseUrl, N''''))) AS u0) h0
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N''://'', h0.u0) > 0 THEN SUBSTRING(h0.u0, CHARINDEX(N''://'', h0.u0) + 3, 400) ELSE h0.u0 END AS u1) h1
    CROSS APPLY (SELECT LEFT(h1.u1, PATINDEX(N''%[/?#]%'', h1.u1 + N''/'') - 1) AS u2) h2
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N''@'', h2.u2) > 0 THEN SUBSTRING(h2.u2, CHARINDEX(N''@'', h2.u2) + 1, 400) ELSE h2.u2 END AS Host) h3;';
    EXEC sys.sp_executesql @sql;

    INSERT INTO #rows (SisPostingId, RowNo, SisBranchId, SisBranchName, HrmsBranches, EmployeeCount, Amount, Reference, Sent, Note, ExpenseNumber, SisExpenseId)
    SELECT w.SisPostingId, w.RowNo, w.SisBranchId, w.SisBranchName, w.HrmsBranches, w.EmployeeCount, w.Amount, w.Reference, w.Sent, w.Note, w.ExpenseNumber, w.SisExpenseId
    FROM payroll.SIS_POSTING_ROW w JOIN #att a ON a.SisPostingId = w.SisPostingId;
    -- script 133: SIS's own answer per row
    IF COL_LENGTH('payroll.SIS_POSTING_ROW', 'SisErrors') IS NOT NULL
        EXEC sys.sp_executesql N'UPDATE r SET SisAction = w.SisAction, SisErrors = w.SisErrors
                                 FROM #rows r JOIN payroll.SIS_POSTING_ROW w ON w.SisPostingId = r.SisPostingId AND w.RowNo = r.RowNo';
END TRY
BEGIN CATCH
    INSERT INTO #out (line) VALUES (CONCAT(N'   could not read the posting log: ', ERROR_MESSAGE()));
END CATCH
GO

/* What each message says, as a short code (the API's own sentences; the most specific first). */
UPDATE #att SET Cause = CASE
    WHEN [Status] = 'Posted' AND [Message] LIKE N'Already in SIS:%'                                   THEN 'ALREADY_IN_SIS'
    WHEN [Status] = 'Posted'                                                                          THEN 'POSTED'
    WHEN [Status] = 'Pending'                                                                         THEN 'PENDING'
    WHEN [Message] LIKE N'Not sent: the SIS link was off when the run was approved%'                  THEN 'LINK_OFF_AT_APPROVAL'
    WHEN [Message] LIKE N'Nothing to post%'                                                           THEN 'NOTHING_TO_POST'
    WHEN [Message] LIKE N'SIS did not save the expenses: the day is closed in SIS%'                   THEN 'CLOSED_DAY'
    WHEN [Message] LIKE N'%You can only enter transactions for today%'                                THEN 'NO_BACKDATE_RIGHT'
    WHEN [Message] LIKE N'%cannot be in the future%'                                                  THEN 'FUTURE_DATE'
    WHEN [Message] LIKE N'%this payroll or file was already sent%'                                    THEN 'SIS_SAYS_ALREADY_SENT'
    WHEN [Message] LIKE N'%Another import with the same reference is being saved%'                    THEN 'SIS_BUSY_SAME_REFERENCE'
    WHEN [Message] LIKE N'SIS already has expenses with this run''s reference%'                       THEN 'REFERENCE_FOUND_NOT_MATCHING'
    WHEN [Message] LIKE N'SIS''s answer to the check%'                                                THEN 'CHECK_ANSWER_ODD'
    WHEN [Message] LIKE N'The HRMS could not record this send in its log%'                            THEN 'SEND_LOG_FAILED'
    WHEN [Message] LIKE N'Match the branch % with SIS first.%'                                        THEN 'BRANCH_NOT_MATCHED'
    WHEN [Message] LIKE N'%Give a branch to %, or choose where employees with no branch go.%'          THEN 'STAFF_WITHOUT_BRANCH'
    WHEN [Message] LIKE N'The posting was stopped before SIS answered%'                               THEN 'STOPPED_LOST_ANSWER'
    WHEN [Message] LIKE N'This attempt stopped before SIS answered%'                                  THEN 'STOPPED_HALF_WAY'
    WHEN [Message] LIKE N'%SIS may have saved the expenses anyway%'                                   THEN 'LOST_ANSWER_ON_REAL_IMPORT'
    WHEN [Message] LIKE N'SIS refused the saved SIS user''s password on%'                             THEN 'SIGN_IN_BLOCKED_BY_EARLIER_REFUSAL'
    WHEN [Message] LIKE N'SIS refused the sign-in:%Nothing will sign in%'                             THEN 'PASSWORD_REFUSED'
    WHEN [Message] LIKE N'SIS has locked the SIS user%'                                               THEN 'SIS_USER_LOCKED_OUT'
    WHEN [Message] LIKE N'SIS refused the sign-in%'                                                   THEN 'SIGN_IN_REFUSED_403'
    WHEN [Message] LIKE N'The SIS user''s e-mail and password are not saved%'                         THEN 'NO_SIS_USER'
    WHEN [Message] LIKE N'The saved SIS user cannot be opened on this server%'                        THEN 'SIS_USER_UNREADABLE'
    WHEN [Message] LIKE N'The SIS company is not set%' OR [Message] LIKE N'Enter the SIS company%'
      OR [Message] LIKE N'SIS has no company%'                                                        THEN 'COMPANY'
    WHEN [Message] LIKE N'This is a test system%'                                                     THEN 'TEST_SYSTEM_GUARD'
    WHEN [Message] LIKE N'The SIS address%'                                                           THEN 'ADDRESS'
    WHEN [Message] LIKE N'%SIS database key%' OR [Message] LIKE N'SIS has no database with this key%' THEN 'DATABASE_KEY'
    WHEN [Message] LIKE N'The Expenses module is off in SIS%'                                         THEN 'MODULE_OFF'
    WHEN [Message] LIKE N'The SIS user may not do this%'                                              THEN 'NO_PERMISSION_403'
    WHEN [Message] LIKE N'%has no SIS branch%' OR [Message] LIKE N'%have no branch. Choose a default%'
      OR [Message] LIKE N'%has no branch. Choose a default%'                                          THEN 'BRANCH_NOT_MAPPED'
    WHEN [Message] LIKE N'%is not one of the SIS user''s active branches%'                            THEN 'SIS_BRANCH_NOT_OPEN_TO_USER'
    WHEN [Message] LIKE N'SIS has no expense category%' OR [Message] LIKE N'The SIS expense category%' THEN 'CATEGORY'
    WHEN [Message] LIKE N'%USD currency%' OR [Message] LIKE N'USD is inactive%'                       THEN 'USD_IN_SIS'
    WHEN [Message] LIKE N'The run has no frozen rate%'                                                THEN 'MISSING_FROZEN_RATE'
    WHEN [Message] LIKE N'%There is no exchange rate for%'                                            THEN 'NO_EXCHANGE_RATE_IN_SIS'
    WHEN [Message] LIKE N'%There is no branch %you can use%' OR [Message] LIKE N'%is inactive. Choose an active branch%' THEN 'SIS_BRANCH_REFUSED'
    WHEN [Message] LIKE N'SIS could not be reached%' OR [Message] LIKE N'SIS''s certificate is not valid%' THEN 'UNREACHABLE'
    WHEN [Message] LIKE N'%did not answer in time%'                                                   THEN 'TIMEOUT'
    WHEN [Message] LIKE N'SIS is not working right now%'                                              THEN 'SIS_5XX'
    WHEN [Message] LIKE N'%is not SIS. Check the SIS address%' OR [Message] LIKE N'SIS at % sends the request on%' THEN 'NOT_SIS_OR_REDIRECT'
    WHEN [Message] LIKE N'%answered without saying whether it saved%'                                 THEN 'LOST_ANSWER'
    WHEN [Message] LIKE N'SIS ended the session%'                                                     THEN 'SESSION_ENDED'
    WHEN [Message] LIKE N'SIS refused for now%'                                                       THEN 'SIS_RATE_LIMIT'
    WHEN [Message] LIKE N'SIS answered "not found"%'                                                  THEN 'NOT_FOUND_404'
    WHEN [Message] LIKE N'The posting stopped on an unexpected error%'                                THEN 'UNEXPECTED_ERROR'
    WHEN [Message] LIKE N'SIS refused the expenses:%'                                                 THEN 'SIS_REFUSED_ROWS'
    WHEN [Message] LIKE N'SIS refused%'                                                               THEN 'SIS_REFUSED'
    ELSE 'OTHER' END;
GO

INSERT INTO #out (line) VALUES (N''), (N'4. THE LAST 6 PAYROLL RUNS (newest first), each with what its SIS card shows, its attempts and their rows');
DECLARE @first127 DATETIME2(0) = (SELECT D FROM #facts WHERE K = 'first127');
DECLARE @first133 DATETIME2(0) = (SELECT D FROM #facts WHERE K = 'first133');
DECLARE @enabled BIT = (SELECT TRY_CAST(V AS BIT) FROM #facts WHERE K = 'enabled');
DECLARE @problem BIT = CASE WHEN (SELECT V FROM #facts WHERE K = 'hasUser') = N'0' OR (SELECT V FROM #facts WHERE K = 'company') IS NULL
                                 OR (SELECT D FROM #facts WHERE K = 'refused') IS NOT NULL THEN 1 ELSE 0 END;
DECLARE @notSentCard NVARCHAR(200) = CASE WHEN @enabled = 1 AND @problem = 0 THEN N'"Not posted to SIS" with "Send again".'
                                          WHEN @enabled = 1 THEN N'"Not sent to SIS yet." and the link''s problem (section 2), no button.'
                                          ELSE N'"Not sent: the SIS link is off." (no button).' END;
DECLARE @rule NVARCHAR(20) = (SELECT V FROM #facts WHERE K = 'dateRule');
DECLARE @now DATETIME2(0) = SYSUTCDATETIME();
DECLARE @id INT = (SELECT MAX(PayrollRunId) + 1 FROM #runs);
WHILE 1 = 1
BEGIN
    SELECT @id = MAX(PayrollRunId) FROM #runs WHERE PayrollRunId < @id;
    IF @id IS NULL BREAK;

    DECLARE @st VARCHAR(20), @type VARCHAR(20), @ym VARCHAR(7), @ps DATE, @pe DATE, @appr DATETIME2(0), @apprB DATETIME2(0), @by NVARCHAR(200),
            @early BIT, @slips INT, @created DATETIME2(0), @cancelled DATETIME2(0);
    SELECT @st = [Status], @type = RunType, @ym = PeriodYearMonth, @ps = PeriodStart, @pe = PeriodEnd, @appr = ApprovedAt, @apprB = ApprovedBeirut,
           @by = ApprovedBy, @early = LockedEarly, @slips = Payslips, @created = CreatedAt, @cancelled = CancelledAt
    FROM #runs WHERE PayrollRunId = @id;

    DECLARE @n INT = (SELECT COUNT(*) FROM #att WHERE PayrollRunId = @id);
    DECLARE @postedNo NVARCHAR(1000) = (SELECT TOP 1 ISNULL(ExpenseNumbers, N'(no numbers kept)') FROM #att WHERE PayrollRunId = @id AND [Status] = 'Posted');
    DECLARE @lSt VARCHAR(10), @lCause VARCHAR(40), @lMsg NVARCHAR(2000), @lStart DATETIME2(0), @lRetry DATETIME2(0);
    SELECT @lSt = NULL, @lCause = NULL, @lMsg = NULL, @lStart = NULL, @lRetry = NULL;
    SELECT TOP 1 @lSt = [Status], @lCause = Cause, @lMsg = [Message], @lStart = StartedAtUtc FROM #att WHERE PayrollRunId = @id ORDER BY Attempt DESC;
    SELECT @lRetry = MAX(RetryAfterUtc) FROM #att WHERE PayrollRunId = @id AND RetryAfterUtc > @now;
    DECLARE @sisDayAtApproval DATE = CASE WHEN @apprB IS NOT NULL THEN CAST(DATEADD(HOUR, -4, @apprB) AS DATE) END;   -- SIS's day starts at 04:00 Beirut
    DECLARE @wantedDate DATE = CASE WHEN @type = 'Supplemental' THEN CAST(@apprB AS DATE) ELSE @pe END;

    INSERT INTO #out (line) VALUES
     (N''),
     (CONCAT(N'RUN ', @id, N'  ', @type, N' ', @ym, N' (', CONVERT(NVARCHAR(10), @ps, 120), N'..', CONVERT(NVARCHAR(10), @pe, 120), N')  status ', @st,
             N'  payslips ', @slips, N'  created ', CONVERT(NVARCHAR(16), @created, 120), N' UTC',
             CASE WHEN @appr IS NOT NULL THEN CONCAT(N'  approved ', CONVERT(NVARCHAR(16), @appr, 120), N' UTC (', CONVERT(NVARCHAR(16), @apprB, 120), N' Beirut) by ', ISNULL(@by, N'?'),
                                                     IIF(@early = 1, N', locked early', N'')) ELSE N'' END,
             CASE WHEN @cancelled IS NOT NULL THEN CONCAT(N'  cancelled ', CONVERT(NVARCHAR(16), @cancelled, 120), N' UTC') ELSE N'' END)),
     (CONCAT(N'  VERDICT: ', CASE
        WHEN @st <> 'Approved' THEN CONCAT(N'NOT APPROVED (', @st, N'): only an approved run is posted. Card: "Not approved yet" (or nothing).')
        WHEN @postedNo IS NOT NULL THEN CONCAT(N'POSTED to SIS with ', @postedNo, N'. Look for them in SIS Expenses by the reference HRMS-RUN-', @id, N'- and the expense date shown below (not today''s list).')
        WHEN @lSt = 'Pending' AND @lStart > DATEADD(MINUTE, -15, @now) THEN N'BEING SENT right now (an attempt started less than 15 minutes ago). Card: "Sending...".'
        WHEN @lSt = 'Pending' THEN N'FAILED - STOPPED HALF-WAY: an attempt was left Pending (the API stopped while sending, or could not record SIS''s answer). Card: "Not posted to SIS - The last attempt stopped before SIS answered ..."; "Send again" looks in SIS first.'
        WHEN @lSt = 'Failed' AND @lCause IN ('CLOSED_DAY', 'NO_BACKDATE_RIGHT', 'FUTURE_DATE', 'SIS_SAYS_ALREADY_SENT', 'SIS_BUSY_SAME_REFERENCE', 'SIS_REFUSED_ROWS',
                                             'SIS_REFUSED', 'NO_EXCHANGE_RATE_IN_SIS', 'SIS_BRANCH_REFUSED', 'MODULE_OFF', 'NO_PERMISSION_403', 'PASSWORD_REFUSED',
                                             'SIS_USER_LOCKED_OUT', 'SIGN_IN_REFUSED_403', 'SESSION_ENDED', 'SIS_RATE_LIMIT', 'NOT_FOUND_404')
            THEN CONCAT(N'REFUSED BY SIS (', @lCause, N'): ', LEFT(@lMsg, 1200), N' -> fix that, then "Send again" (it was "Retry") on the run page.')
        WHEN @lSt = 'Failed' AND @lCause IN ('LOST_ANSWER_ON_REAL_IMPORT', 'LOST_ANSWER', 'STOPPED_LOST_ANSWER', 'STOPPED_HALF_WAY', 'UNREACHABLE', 'TIMEOUT', 'SIS_5XX',
                                             'NOT_SIS_OR_REDIRECT', 'CHECK_ANSWER_ODD')
            THEN CONCAT(N'ANSWER LOST (', @lCause, N'): ', LEFT(@lMsg, 1200), N' -> "Send again" looks in SIS for the run''s reference first, so nothing is posted twice.')
        WHEN @lSt = 'Failed' THEN CONCAT(N'STOPPED IN HRMS BEFORE ANYTHING WAS SENT (', @lCause, N'): ', LEFT(@lMsg, 1200), N' -> ',
                                         CASE WHEN @enabled = 1 AND @problem = 0 THEN N'fix that, then "Send again".' WHEN @enabled = 1 THEN N'fix the link''s problem (section 2) first.' ELSE N'the link is off now.' END)
        WHEN @lSt = 'Skipped' AND @lCause = 'LINK_OFF_AT_APPROVAL' THEN CONCAT(N'LINK OFF AT APPROVAL: the SIS link was off when the run was approved, so it was not sent. ',
                                          CASE WHEN @enabled = 1 AND @problem = 0 THEN N'The link is on now: press "Send again" (it was "Post to SIS").' WHEN @enabled = 1 THEN N'The link is on but has a problem (section 2): fix it first.' ELSE N'The link is still off.' END)
        WHEN @lSt = 'Skipped' AND @lCause = 'NOTHING_TO_POST' THEN CONCAT(N'NOTHING TO POST: ', LEFT(@lMsg, 1200),
                                          N' Nothing is missing in SIS and nothing needs to be sent: the run is settled (not counted as "Not posted to SIS").')
        WHEN @lSt = 'Skipped' THEN CONCAT(N'NOT SENT (', @lCause, N'): ', LEFT(@lMsg, 1200))
        WHEN @n = 0 AND @first127 IS NULL THEN N'NO ATTEMPT: script 127 is not in this database (no SIS link existed).'
        WHEN @n = 0 AND @appr < @first127 THEN CONCAT(N'APPROVED BEFORE THE SIS LINK EXISTED (script 127 first applied ', CONVERT(NVARCHAR(16), @first127, 120),
                                                      N' UTC): it was never sent, by design (its salaries may have been entered in SIS by hand: check SIS first). Card: ', @notSentCard)
        WHEN @n = 0 AND @first133 IS NOT NULL AND @appr >= @first133 THEN CONCAT(N'NO ATTEMPT RECORDED although approved after the SIS link existed, and after script 133: ',
                                N'the API''s sweep posts it by itself within 5 minutes of running (section 6 shows its sends, or an Error row). Card: ', @notSentCard)
        WHEN @n = 0 THEN CONCAT(N'NO ATTEMPT RECORDED although approved after the SIS link existed: the API restarted between the approval and the worker''s claim (the queue was in memory: every deploy), ',
                                N'the worker failed before claiming the run (a database error: only in the API log), the approval''s own claim was refused (logged at Information only), ',
                                N'or an API without script 127''s code was running at that moment. Nothing sends it by itself: "Send again" on the run page (it asks first). Card: ', @notSentCard)
        ELSE N'?' END)),
     (CASE WHEN @st = 'Approved' AND @lRetry IS NOT NULL
           THEN CONCAT(N'  WAIT: SIS''s answer to the last real import was lost; no new attempt before ', CONVERT(NVARCHAR(19), @lRetry, 120), N' UTC (SIS may still be saving it).') END),
     (CASE WHEN ISNULL(@lCause, '') = 'NOTHING_TO_POST' THEN NULL                -- settled: no date to explain
           WHEN @st = 'Approved' AND @postedNo IS NULL AND @rule = 'SendDay'
           THEN N'  date: the link''s rule is "the day it is sent": dated SIS''s working day when sent (no back-dating), refused only if that day is already closed in SIS'
           WHEN @st = 'Approved' AND @wantedDate IS NOT NULL AND @postedNo IS NULL
           THEN CONCAT(N'  date: under "last day of the month" (the link''s rule now) this run is dated ', CONVERT(NVARCHAR(10), @wantedDate, 120),
                       CASE WHEN @wantedDate < @sisDayAtApproval
                            THEN CONCAT(N', ', DATEDIFF(DAY, @wantedDate, @sisDayAtApproval), N' day(s) before SIS''s working day at the approval (',
                                        CONVERT(NVARCHAR(10), @sisDayAtApproval, 120), N'): SIS takes it only from a SIS user with Controls.BackDate, and only if that day is not closed for the branch in SIS')
                            ELSE N' (not before SIS''s working day at the approval: no back-dating needed then)' END,
                       IIF(@wantedDate = @sisDayAtApproval, N'. A "Send again" on a later day keeps this date, which then needs back-dating.', N'')) END);
    DELETE FROM #out WHERE line IS NULL;

    INSERT INTO #out (line)
    SELECT x.line FROM (
        SELECT a.Attempt AS A, 0 AS K, 0 AS R,
               CONCAT(N'  attempt ', a.Attempt, N': ', a.[Status], N' [', a.Cause, N']  by ', IIF(a.[Trigger] = 'Approve', N'the approval', N'hand'),
                      IIF(a.UserName IS NOT NULL, N' (' + a.UserName + N')', N''),
                      N'  started ', CONVERT(NVARCHAR(19), a.StartedAtUtc, 120), N' UTC',
                      IIF(a.FinishedAtUtc IS NOT NULL, CONCAT(N', finished after ', DATEDIFF(SECOND, a.StartedAtUtc, a.FinishedAtUtc), N' s'), N', NOT finished'),
                      IIF(a.ExpenseDate IS NOT NULL, N'  dated ' + CONVERT(NVARCHAR(10), a.ExpenseDate, 120), N''),
                      IIF(a.TotalUsd IS NOT NULL, CONCAT(N'  total ', FORMAT(a.TotalUsd, N'#,##0.00', 'en-US'), N' USD'), N''),
                      IIF(a.Host <> N'', N'  to ' + a.Host, N''), IIF(a.CompanyRef IS NOT NULL, N'  company ' + a.CompanyRef, N''),
                      IIF(a.RetryAfterUtc IS NOT NULL, N'  retry after ' + CONVERT(NVARCHAR(19), a.RetryAfterUtc, 120) + N' UTC', N''),
                      IIF(a.ExpenseNumbers IS NOT NULL, N'  numbers ' + a.ExpenseNumbers, N'')) AS line
        FROM #att a WHERE a.PayrollRunId = @id
        UNION ALL
        SELECT a.Attempt, 1, 0, N'      message: ' + ISNULL(a.[Message], N'(none)') FROM #att a WHERE a.PayrollRunId = @id
        UNION ALL
        SELECT a.Attempt, 2, w.RowNo,
               CONCAT(N'      row ', w.RowNo, N': ',
                      IIF(w.SisBranchId IS NULL, N'no SIS branch', CONCAT(N'SIS branch ', w.SisBranchId, N' ', ISNULL(w.SisBranchName, N''))),
                      N' <- ', ISNULL(w.HrmsBranches, N'?'), N' (', ISNULL(CAST(w.EmployeeCount AS NVARCHAR(10)), N'?'), N' staff)  ',
                      FORMAT(w.Amount, N'#,##0.00', 'en-US'), N' USD  ref ', ISNULL(w.Reference, N'-'), IIF(w.Sent = 1, N'  sent', N'  NOT sent'),
                      IIF(w.ExpenseNumber IS NOT NULL, N'  ' + w.ExpenseNumber, N''), IIF(w.SisExpenseId IS NOT NULL, CONCAT(N' (SIS id ', w.SisExpenseId, N')'), N''),
                      IIF(w.Note IS NOT NULL, N'  note: ' + w.Note, N''),
                      IIF(w.SisAction IS NOT NULL, N'  SIS: ' + w.SisAction, N''),
                      IIF(w.SisErrors IS NOT NULL, N'  SIS says: ' + REPLACE(w.SisErrors, NCHAR(10), N' | '), N''))
        FROM #rows w JOIN #att a ON a.SisPostingId = w.SisPostingId WHERE a.PayrollRunId = @id
    ) x
    ORDER BY x.A DESC, x.K, x.R;

    IF @n = 0 AND @st = 'Approved' INSERT INTO #out (line) VALUES (N'  attempts: none');
END
GO

/* ---------------------------------------------------------------- 5. what a posting of the newest approved runs would send now */
INSERT INTO #out (line) VALUES (N''), (N'5. WHAT A POSTING WOULD SEND NOW (up to 3 of the newest approved runs above that are not posted; payroll.usp_SisPosting_Costs, a pure read)');
IF OBJECT_ID('payroll.usp_SisPosting_Costs') IS NULL OR OBJECT_ID('payroll.SIS_LINK', 'U') IS NULL
BEGIN
    INSERT INTO #out (line) VALUES (N'   (script 127 is not applied)');
    RETURN;
END
DECLARE @hdr TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), PeriodStart DATE, PeriodEnd DATE, RunType VARCHAR(12), [Status] VARCHAR(12),
                    PrimaryCurrency CHAR(3), ApprovedAtUtc DATETIME2, ApprovedOn DATE, PayslipCount INT, MissingRate CHAR(3));
DECLARE @br TABLE (BranchId INT, BranchName NVARCHAR(200), EmployeeCount INT, EarningsUsd DECIMAL(18,2), DeductionsUsd DECIMAL(18,2),
                   EmployerCostUsd DECIMAL(18,2), TotalUsd DECIMAL(18,2), TipsUsd DECIMAL(18,2), RefundsUsd DECIMAL(18,2),
                   WithheldUsd DECIMAL(18,2), AdvancesUsd DECIMAL(18,2));
DECLARE @DefId INT, @DefName NVARCHAR(200);
SELECT @DefId = DefaultSisBranchId, @DefName = DefaultSisBranchName FROM payroll.SIS_LINK WHERE LinkId = 1;
-- script 133: the default SIS branch takes ONLY the staff with no branch; before it, every unmapped branch too
DECLARE @rule133 BIT = IIF(OBJECT_ID('sis.SEND_LOG', 'U') IS NOT NULL, 1, 0);
DECLARE @id INT = 2147483647, @k INT = 0;
WHILE @k < 3
BEGIN
    SELECT @id = MAX(r.PayrollRunId) FROM #runs r
    WHERE r.PayrollRunId < @id AND r.[Status] = 'Approved' AND NOT EXISTS (SELECT 1 FROM #att a WHERE a.PayrollRunId = r.PayrollRunId AND a.[Status] = 'Posted');
    IF @id IS NULL BREAK;
    SET @k += 1;
    DELETE FROM @hdr; DELETE FROM @br;
    BEGIN TRY
        INSERT INTO @hdr EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @id, @Part = 'run';
        INSERT INTO @br EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @id, @Part = 'branches';
    END TRY
    BEGIN CATCH
        INSERT INTO #out (line) VALUES (CONCAT(N'   run ', @id, N': the cost reader failed: ', ERROR_MESSAGE()));
        CONTINUE;
    END CATCH

    DECLARE @missing CHAR(3) = (SELECT MissingRate FROM @hdr);
    DECLARE @ym CHAR(7) = (SELECT PeriodYearMonth FROM @hdr);
    INSERT INTO #out (line) VALUES (CONCAT(N'   RUN ', @id, N' (', @ym, N'): reference prefix HRMS-RUN-', @id, N'-', REPLACE(@ym, N'-', N''),
                                           N'- (search SIS Expenses for it)', IIF(@missing IS NOT NULL, N'; PROBLEM: no frozen rate from ' + @missing + N' to USD - the posting stops', N'')));
    INSERT INTO #out (line)
    SELECT CONCAT(N'     ', ISNULL(b.BranchName, IIF(b.BranchId IS NULL, N'(no branch)', CONCAT(N'branch ', b.BranchId))), N': ', b.EmployeeCount, N' staff, ',
                  FORMAT(b.TotalUsd, N'#,##0.00', 'en-US'), N' USD (earnings ', FORMAT(b.EarningsUsd, N'#,##0.00', 'en-US'), N' - deductions ', FORMAT(b.DeductionsUsd, N'#,##0.00', 'en-US'),
                  N' + employer ', FORMAT(b.EmployerCostUsd, N'#,##0.00', 'en-US'), N') -> ',
                  CASE WHEN m.SisBranchId IS NOT NULL THEN CONCAT(N'SIS branch ', m.SisBranchId, N' ', ISNULL(m.SisBranchName, N''))
                       WHEN t.Target IS NOT NULL THEN CONCAT(IIF(b.BranchId IS NULL, N'"employees with no branch go to" ', N'default SIS branch '), @DefId, N' ', ISNULL(@DefName, N''))
                       WHEN b.TotalUsd <= 0 THEN N'no SIS branch, 0 or less: shown, not sent'
                       WHEN @rule133 = 1 AND b.BranchId IS NOT NULL THEN N'PROBLEM: not matched with SIS - the send stops on this ("Match the branch ... with SIS first.")'
                       WHEN @rule133 = 1 THEN N'PROBLEM: staff with no branch, and "employees with no branch go to" is not chosen - the send stops ("Give a branch to ...")'
                       ELSE N'PROBLEM: no SIS branch and no default - the posting stops on this ("... has no SIS branch" / "... no branch. Choose a default SIS branch")' END,
                  IIF(b.TotalUsd <= 0 AND (m.SisBranchId IS NOT NULL OR t.Target IS NOT NULL), N' (0 or less: not sent)', N''))
    FROM @br b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
    CROSS APPLY (SELECT CASE WHEN m.SisBranchId IS NOT NULL THEN m.SisBranchId WHEN b.BranchId IS NULL OR @rule133 = 0 THEN @DefId END AS Target) t
    ORDER BY CASE WHEN b.BranchId IS NULL THEN 1 ELSE 0 END, b.BranchName;
    IF NOT EXISTS (SELECT 1 FROM @br)
        INSERT INTO #out (line) VALUES (N'     no payslip lines: a posting would end Skipped ("Nothing to post: the run has no payslip lines.")');
    DECLARE @stops INT = (SELECT COUNT(*) FROM @br b LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
                          WHERE m.SisBranchId IS NULL AND b.TotalUsd > 0
                            AND (@DefId IS NULL OR (@rule133 = 1 AND b.BranchId IS NOT NULL))) + IIF(@missing IS NOT NULL, 1, 0);
    IF @stops > 0
        INSERT INTO #out (line) VALUES (CONCAT(N'     a posting STOPS before sending anything (Failed, with ', @stops, N' problem(s) above in its message): nothing reaches SIS'));
    ELSE IF EXISTS (SELECT 1 FROM @br)
        INSERT INTO #out (line)
        SELECT CONCAT(N'     would send ', COUNT(*), N' expense(s), ', FORMAT(ISNULL(SUM(t.Total), 0), N'#,##0.00', 'en-US'), N' USD in all',
                      IIF(COUNT(*) = 0, N' - every total is 0 or less: Skipped ("Nothing to post")', N' (then SIS checks them: category, USD, branches, the date, the back-dating right; a closed day only at the real import)'))
        FROM (SELECT x.Target, SUM(b.TotalUsd) AS Total
              FROM @br b LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
              CROSS APPLY (SELECT CASE WHEN m.SisBranchId IS NOT NULL THEN m.SisBranchId WHEN b.BranchId IS NULL OR @rule133 = 0 THEN @DefId END AS Target) x
              WHERE x.Target IS NOT NULL
              GROUP BY x.Target
              HAVING ROUND(SUM(b.TotalUsd), 2) > 0) t;
END
IF @k = 0 INSERT INTO #out (line) VALUES (N'   no approved run that is not posted among the last 6');
GO

/* ---------------------------------------------------------------- 6. script 133: the send log and the bookings */
INSERT INTO #out (line) VALUES (N''), (N'6. THE SEND LOG (sis.SEND_LOG: every POST of data to SIS, newest first) AND THE BOOKINGS');
IF OBJECT_ID('sis.SEND_LOG', 'U') IS NULL
    INSERT INTO #out (line) VALUES (N'   (script 133 is not applied: sends were not logged)');
ELSE
BEGIN TRY
    EXEC sys.sp_executesql N'
    DECLARE @now DATETIME2(0) = SYSUTCDATETIME();
    INSERT INTO #out (line)
    SELECT CONCAT(N''   counts: '', COUNT(*), N'' send(s) logged; Saved '', ISNULL(SUM(IIF(Outcome = ''Saved'', 1, 0)), 0), N'', NotSaved '', ISNULL(SUM(IIF(Outcome = ''NotSaved'', 1, 0)), 0),
                  N'', Refused '', ISNULL(SUM(IIF(Outcome = ''Refused'', 1, 0)), 0), N'', NotAvailable '', ISNULL(SUM(IIF(Outcome = ''NotAvailable'', 1, 0)), 0),
                  N'', Lost '', ISNULL(SUM(IIF(Outcome = ''Lost'', 1, 0)), 0), N'', Error '', ISNULL(SUM(IIF(Outcome = ''Error'', 1, 0)), 0),
                  N'', never finished '', ISNULL(SUM(IIF(FinishedUtc IS NULL, 1, 0)), 0))
    FROM sis.SEND_LOG;
    INSERT INTO #out (line)
    SELECT x.line FROM (
        SELECT TOP (20) s.SendId,
               CONCAT(N''   #'', s.SendId, N'' '', CONVERT(NVARCHAR(19), s.StartedUtc, 120), N'' UTC  '', s.Kind, IIF(s.DryRun = 1, N'' (check)'', N''''),
                      IIF(s.RunId IS NOT NULL, CONCAT(N''  run '', s.RunId), N''''), IIF(s.PostingId IS NOT NULL, CONCAT(N'' attempt-id '', s.PostingId), N''''),
                      IIF(s.BookingId IS NOT NULL, CONCAT(N''  booking '', s.BookingId), N''''), IIF(s.PaymentId IS NOT NULL, CONCAT(N'' payment '', s.PaymentId), N''''),
                      IIF(s.UserId IS NULL, N''  automatic'', CONCAT(N''  by '', ISNULL(u.Username, CAST(s.UserId AS NVARCHAR(20))))),
                      IIF(s.Host IS NOT NULL, N''  to '' + s.Host + ISNULL(s.[Path], N''''), N''''),
                      N''  -> '', COALESCE(s.Outcome, IIF(DATEDIFF(SECOND, s.StartedUtc, @now) > 120, N''NEVER FINISHED (stopped before SIS answered)'', N''running'')),
                      IIF(s.HttpStatus IS NOT NULL, CONCAT(N'' HTTP '', s.HttpStatus), N''''),
                      IIF(s.Saved IS NOT NULL, CONCAT(N'' saved='', IIF(s.Saved = 1, N''true'', N''false'')), N''''),
                      IIF(s.[Message] IS NOT NULL, N'': '' + LEFT(s.[Message], 600), N'''')) AS line
        FROM sis.SEND_LOG s
        LEFT JOIN security.[USER] u ON u.UserId = s.UserId
        ORDER BY s.SendId DESC) x
    ORDER BY x.SendId DESC;';
END TRY
BEGIN CATCH
    INSERT INTO #out (line) VALUES (CONCAT(N'   could not read the send log: ', ERROR_MESSAGE()));
END CATCH

IF OBJECT_ID('booking.SIS_BOOKING', 'U') IS NULL
    INSERT INTO #out (line) VALUES (N'   bookings: not sent to SIS on this database (no booking.SIS_BOOKING)');
ELSE
BEGIN TRY
    EXEC sys.sp_executesql N'
    INSERT INTO #out (line)
    SELECT CONCAT(N''   "Send bookings to SIS": '', IIF(ISNULL(s.BookingsOn, 0) = 1, N''ON'', N''OFF''),
                  N''; bookings created from: '', COALESCE(CONVERT(NVARCHAR(10), s.BookingsFromDate, 23), N''never switched on''),
                  N''; bookings belong to: '', ISNULL(b.Name, N''not chosen''),
                  N''; rooms with a branch of their own: '', (SELECT COUNT(*) FROM booking.ROOM_BRANCH))
    FROM sis.SETTINGS s LEFT JOIN hr.BRANCH b ON b.BranchId = s.BookingsBranchId WHERE s.SettingsId = 1;
    INSERT INTO #out (line) VALUES (N''''), (N''   bookings sent to SIS (booking.SIS_BOOKING), by state of the invoice:'');
    INSERT INTO #out (line)
    SELECT CONCAT(N''     '', [State], IIF(MAX(IIF(HeldReason IS NULL, 0, 1)) = 1 AND [State] = ''Waiting'', N'' (some held by the HRMS)'', N''''), N'': '', COUNT(*))
    FROM booking.SIS_BOOKING GROUP BY [State] ORDER BY [State];
    INSERT INTO #out (line)
    SELECT CONCAT(N''     payments: '', [State], N'': '', COUNT(*)) FROM booking.SIS_BOOKING_PAYMENT GROUP BY [State] ORDER BY [State];
    INSERT INTO #out (line)
    SELECT x.line FROM (
        SELECT TOP (15) sb.BookingId, CONCAT(N''     not done: booking '', sb.BookingId, N'' '', ISNULL(sb.BookingRef, N''''), N''  '',
               CASE WHEN sb.[State] <> ''Posted'' THEN sb.[State] + IIF(sb.MaybeInSis = 1, N'' (an answer was lost)'', N'''')
                    WHEN pr.PaymentId IS NOT NULL THEN CONCAT(N''posted, payment '', pr.PaymentId, N'' '', pr.[State])
                    ELSE N''posted, cancel '' + sb.CancelState END,
               N'': '', LEFT(COALESCE(CASE WHEN sb.[State] <> ''Posted'' THEN COALESCE(sb.HeldReason, sb.LastMessage) END, pr.LastMessage, sb.CancelMessage, N''''), 400)) AS line
        FROM booking.SIS_BOOKING sb
        OUTER APPLY (SELECT TOP (1) sp.PaymentId, sp.[State], sp.LastMessage FROM booking.SIS_BOOKING_PAYMENT sp
                     WHERE sp.BookingId = sb.BookingId AND sp.[State] IN (''Refused'', ''Lost'') ORDER BY sp.PaymentId) pr
        WHERE sb.[State] IN (''Waiting'', ''Sending'', ''Refused'', ''NotAvailable'') OR pr.PaymentId IS NOT NULL OR sb.CancelState IN (''Refused'', ''Waiting'')
        ORDER BY sb.BookingId DESC) x
    ORDER BY x.BookingId DESC;';
END TRY
BEGIN CATCH
    INSERT INTO #out (line) VALUES (CONCAT(N'   could not read the bookings'' SIS states: ', ERROR_MESSAGE()));
END CATCH
GO

/* ---------------------------------------------------------------- 7. summary */
INSERT INTO #out (line) VALUES (N''), (N'7. SUMMARY FOR THE NEWEST APPROVED RUN');
DECLARE @id INT = (SELECT MAX(PayrollRunId) FROM #runs WHERE [Status] = 'Approved');
DECLARE @first127 DATETIME2(0) = (SELECT D FROM #facts WHERE K = 'first127');
DECLARE @enabled BIT = (SELECT TRY_CAST(V AS BIT) FROM #facts WHERE K = 'enabled');
IF @id IS NULL
    INSERT INTO #out (line) VALUES (N'   none of the last 6 runs is approved: nothing is posted before Approve & lock.');
ELSE
BEGIN
    DECLARE @appr DATETIME2(0) = (SELECT ApprovedAt FROM #runs WHERE PayrollRunId = @id);
    DECLARE @lSt VARCHAR(10), @lCause VARCHAR(40), @posted INT = (SELECT COUNT(*) FROM #att WHERE PayrollRunId = @id AND [Status] = 'Posted');
    SELECT TOP 1 @lSt = [Status], @lCause = Cause FROM #att WHERE PayrollRunId = @id ORDER BY Attempt DESC;
    INSERT INTO #out (line) VALUES (CONCAT(N'   run ', @id, N': ', CASE
        WHEN @posted > 0 THEN N'it IS posted (see its numbers above): check SIS under the date and branch shown, not today''s expenses.'
        WHEN @lSt IS NULL AND (@first127 IS NULL OR @appr < @first127) THEN N'approved before the SIS link existed: it was never sent, by design. Check SIS for salaries entered by hand, then "Check with SIS" and "Send again" on the run page.'
        WHEN @lSt IS NULL THEN N'approved after the SIS link existed, but no attempt was ever recorded: look in the API log for that moment (journalctl -u mokaco-api --since "<approval time UTC>" | grep -i "SIS posting"), then "Check with SIS" and "Send again".'
        WHEN @lCause = 'LINK_OFF_AT_APPROVAL' THEN IIF(@enabled = 1, N'the link was OFF when it was approved (Skipped). It is on now: press "Check with SIS", then "Send again".',
                                                                   N'the link was OFF when it was approved (Skipped), and it is still off: set up Settings > SIS link, Test connection, switch it on, then "Send again".')
        WHEN @lSt = 'Pending' THEN N'an attempt is Pending: being sent, or stopped half-way (after 15 minutes the card offers "Send again", which looks in SIS first).'
        WHEN @lSt = 'Skipped' AND @lCause = 'NOTHING_TO_POST' THEN N'it has nothing to post (every branch''s total is 0 or less, or no payslip lines): nothing is missing in SIS and nothing needs to be sent.'
        ELSE CONCAT(N'the last attempt is ', @lSt, N' with cause ', @lCause, N': read its message above; fix that, then "Send again".') END));
END
INSERT INTO #out (line) VALUES (N''), (N'==== end ====================================================================================================');
GO

/* ---------------------------------------------------------------- print it all */
DECLARE @n INT = 0, @l NVARCHAR(4000);
WHILE 1 = 1
BEGIN
    SELECT TOP 1 @n = n, @l = line FROM #out WHERE n > @n ORDER BY n;
    IF @@ROWCOUNT = 0 BREAK;
    PRINT ISNULL(@l, N'');
END
DROP TABLE #out;
GO
