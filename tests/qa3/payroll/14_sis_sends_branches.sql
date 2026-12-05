/* QA3 payroll - script 133: a send to SIS is never silent; branches matched with SIS. What the HRMS side holds:
   1. the send log (sis.usp_SendLog_Start / _Finish / _Error / _GetRecent / _Get): a row before the call, finished once after
      it (a second finish changes nothing), SIS's answer cut at 64 000 characters, an unknown kind refused, a worker failure
      as a finished Error row, "what" from the run's month.
   2. the branch map with SIS's codes (sis.usp_BranchMap_Get / _Save): the whole map replaced, SIS's code, name and
      head-office flag kept, "Employees with no branch go to" set and cleared (and left alone with @SetNoBranch = 0), the
      map saved by the older procedure still read, refusals: one SIS branch per HRMS branch, a branch that does not exist,
      a code longer than 50, a SIS branch id of 0.
   3. SIS's answer per row of an attempt (sis.usp_PostingRows_SetResults / _GetResults), written after the attempt is
      finished; the run's staff with no branch (sis.usp_PayrollNoBranch_Get: none while everybody has a branch).
   4. the sweep (sis.usp_PayrollSweep_GetDue): only approved runs, approved after the script first ran, with no attempt.
   5. the summary (sis.usp_Summary_Get): approved runs since the link existed without a Posted attempt, with the latest
      attempt's status; a run with a Posted attempt or approved before the link existed is not counted, nor one whose last
      attempt found nothing to post (settled; the link off at the approval still counts).
   Runs on a dev database with docs/127, 128 and 133 applied. Every phase is its own transaction, rolled back; a refusal is
   always the last statement of its transaction (traps 21, 45).
   sqlcmd -I -b -i tests/qa3/payroll/14_sis_sends_branches.sql   ->  prints 'ok 14_sis_sends_branches' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
DECLARE @fails INT = 0, @x NVARCHAR(2000), @err NVARCHAR(2000);
DECLARE @User INT = (SELECT TOP 1 UserId FROM security.[USER] ORDER BY UserId);
DECLARE @Send INT, @Send2 INT, @A INT, @B INT, @C INT, @Run1 INT, @Run2 INT, @Run3 INT, @Run4 INT, @Run5 INT, @Run6 INT, @Run7 INT, @P INT, @Installed DATETIME2(3), @Since DATETIME2(3);
DECLARE @recent TABLE (SendId INT, Kind VARCHAR(20), RunId INT, PostingId INT, BookingId INT, BookingRef VARCHAR(20), PaymentId INT, UserId INT,
                       UserName NVARCHAR(200), StartedUtc DATETIME2, FinishedUtc DATETIME2, DryRun BIT, Host NVARCHAR(200), [Path] NVARCHAR(200),
                       HttpStatus INT, Saved BIT, Outcome VARCHAR(20), [Message] NVARCHAR(2000), RunPeriod CHAR(7), RunType VARCHAR(12));
DECLARE @map TABLE (BranchId INT, BranchName NVARCHAR(200), BranchIsActive BIT, SisBranchId INT, SisBranchCode NVARCHAR(50), SisBranchName NVARCHAR(200),
                    SisIsHeadOffice BIT, EmployeeCount INT);
DECLARE @res TABLE (SisPostingId INT, RowNo INT, SisAction VARCHAR(10), SisErrors NVARCHAR(2000), SisMessage NVARCHAR(400));
DECLARE @due TABLE (PayrollRunId INT, ApprovedByUserId INT, ApprovedAtUtc DATETIME2);
DECLARE @names TABLE (EmployeeId INT, FullName NVARCHAR(300));

IF OBJECT_ID('sis.usp_Summary_Get') IS NULL
BEGIN
    RAISERROR('14_sis_sends_branches.sql needs docs/133_sis_sends_branches_bookings.sql.', 16, 1);
    RETURN;
END
SELECT @Installed = InstalledAtUtc, @Since = LinkSinceUtc FROM sis.SETTINGS WHERE SettingsId = 1;

/* ============================================================== 1. the send log */
BEGIN TRAN;
EXEC sis.usp_SendLog_Start @Kind = 'PayrollCheck', @DryRun = 1, @Host = N'test.sis.example', @Path = N'/api/expenses/import',
     @RequestJson = N'{"dryRun":true,"rows":[{"rowNumber":1}]}', @RunId = NULL, @UserId = @User, @SendId = @Send OUTPUT;
IF @Send IS NULL SELECT @fails += 1, @x = CONCAT(@x, N' [1a no id]');
IF NOT EXISTS (SELECT 1 FROM sis.SEND_LOG WHERE SendId = @Send AND FinishedUtc IS NULL AND Outcome IS NULL AND DryRun = 1 AND Kind = 'PayrollCheck')
    SELECT @fails += 1, @x = CONCAT(@x, N' [1b not an open row]');
EXEC sis.usp_SendLog_Finish @SendId = @Send, @Outcome = 'NotSaved', @HttpStatus = 200, @Saved = 0, @ResponseJson = N'{"saved":false}', @Message = N'SIS checked 1 row.';
EXEC sis.usp_SendLog_Finish @SendId = @Send, @Outcome = 'Saved', @HttpStatus = 500, @Saved = 1, @ResponseJson = N'x', @Message = N'second';   -- changes nothing
IF NOT EXISTS (SELECT 1 FROM sis.SEND_LOG WHERE SendId = @Send AND FinishedUtc IS NOT NULL AND Outcome = 'NotSaved' AND HttpStatus = 200 AND Saved = 0
                                          AND [Message] = N'SIS checked 1 row.' AND ResponseJson = N'{"saved":false}')
    SELECT @fails += 1, @x = CONCAT(@x, N' [1c finished once]');
-- SIS's answer is cut at 64 000 characters
EXEC sis.usp_SendLog_Start @Kind = 'Payroll', @DryRun = 0, @Host = N'test.sis.example', @Path = N'/api/expenses/import', @SendId = @Send2 OUTPUT;
DECLARE @big NVARCHAR(MAX) = REPLICATE(CONVERT(NVARCHAR(MAX), N'a'), 70000);
EXEC sis.usp_SendLog_Finish @SendId = @Send2, @Outcome = 'Lost', @ResponseJson = @big, @Message = N'lost';
IF (SELECT LEN(ResponseJson) FROM sis.SEND_LOG WHERE SendId = @Send2) <> 64000 SELECT @fails += 1, @x = CONCAT(@x, N' [1d cut]');
-- a worker failure: a finished Error row, no host
EXEC sis.usp_SendLog_Error @Kind = 'Payroll', @Message = N'The automatic send to SIS stopped on an unexpected error.', @RunId = 999999;
IF NOT EXISTS (SELECT 1 FROM sis.SEND_LOG WHERE RunId = 999999 AND Outcome = 'Error' AND FinishedUtc IS NOT NULL AND Host IS NULL)
    SELECT @fails += 1, @x = CONCAT(@x, N' [1e error row]');
INSERT INTO @recent EXEC sis.usp_SendLog_GetRecent @Take = 2;
IF (SELECT COUNT(*) FROM @recent) <> 2 OR (SELECT TOP 1 RunId FROM @recent ORDER BY SendId DESC) <> 999999
    SELECT @fails += 1, @x = CONCAT(@x, N' [1f newest first]');
DELETE FROM @recent;
INSERT INTO @recent EXEC sis.usp_SendLog_GetRecent @Take = 5, @RunId = 999999;
IF (SELECT COUNT(*) FROM @recent) <> 1 SELECT @fails += 1, @x = CONCAT(@x, N' [1g by run]');
ROLLBACK;

BEGIN TRAN;      -- the refusal comes last
BEGIN TRY
    EXEC sis.usp_SendLog_Start @Kind = 'Expense', @DryRun = 0, @Host = N'h', @Path = N'/p', @SendId = @Send OUTPUT;
    SELECT @fails += 1, @x = CONCAT(@x, N' [1h unknown kind accepted]');
END TRY
BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE N'A send to SIS must say what it is%' SELECT @fails += 1, @x = CONCAT(@x, N' [1h ', ERROR_MESSAGE(), N']');
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;

/* ============================================================== 2. the branch map with SIS's codes */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 133 Hamra'); SET @A = SCOPE_IDENTITY();
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 133 Office'); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 133 Jbeil'); SET @C = SCOPE_IDENTITY();
DECLARE @json NVARCHAR(MAX) = CONCAT(N'[{"branchId":', @A, N',"sisBranchId":4,"sisBranchCode":"HAMRA","sisBranchName":"Hamra","isHeadOffice":false},',
                                     N'{"branchId":', @B, N',"sisBranchId":3,"sisBranchCode":"HO","sisBranchName":"Head office","isHeadOffice":true},',
                                     N'{"branchId":', @C, N',"sisBranchId":null}]');
EXEC sis.usp_BranchMap_Save @MapJson = @json, @SetNoBranch = 1, @NoBranchSisBranchId = 3, @NoBranchSisBranchCode = N'HO',
     @NoBranchSisBranchName = N'Head office', @NoBranchIsHeadOffice = 1, @UserId = @User;
INSERT INTO @map EXEC sis.usp_BranchMap_Get @Part = 'branches';
IF NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @A AND SisBranchId = 4 AND SisBranchCode = N'HAMRA' AND SisBranchName = N'Hamra' AND SisIsHeadOffice = 0)
   OR NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @B AND SisBranchId = 3 AND SisBranchCode = N'HO' AND SisIsHeadOffice = 1)
   OR NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @C AND SisBranchId IS NULL)
    SELECT @fails += 1, @x = CONCAT(@x, N' [2a saved with codes]');
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND DefaultSisBranchId = 3 AND DefaultSisBranchCode = N'HO' AND DefaultSisIsHeadOffice = 1)
    SELECT @fails += 1, @x = CONCAT(@x, N' [2b no-branch choice]');
-- the whole map: Office left out is removed; the choice left alone with @SetNoBranch = 0
SET @json = CONCAT(N'[{"branchId":', @A, N',"sisBranchId":4,"sisBranchCode":"HAMRA2","sisBranchName":"Hamra","isHeadOffice":false}]');
EXEC sis.usp_BranchMap_Save @MapJson = @json, @SetNoBranch = 0, @UserId = @User;
IF EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP WHERE BranchId = @B)
   OR NOT EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP WHERE BranchId = @A AND SisBranchCode = N'HAMRA2')
   OR NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND DefaultSisBranchId = 3)
    SELECT @fails += 1, @x = CONCAT(@x, N' [2c whole map, choice kept]');
-- clearing the choice clears its code and name too
EXEC sis.usp_BranchMap_Save @MapJson = @json, @SetNoBranch = 1, @NoBranchSisBranchId = NULL, @NoBranchSisBranchCode = N'HO', @UserId = @User;
IF EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND (DefaultSisBranchId IS NOT NULL OR DefaultSisBranchCode IS NOT NULL OR DefaultSisBranchName IS NOT NULL))
    SELECT @fails += 1, @x = CONCAT(@x, N' [2d choice cleared]');
-- the older procedure still saves a map the new reader reads (no code)
SET @json = CONCAT(N'[{"branchId":', @C, N',"sisBranchId":1,"sisBranchName":"Main branch"}]');
EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = @json, @UserId = @User;
DELETE FROM @map;
INSERT INTO @map EXEC sis.usp_BranchMap_Get @Part = 'branches';
IF NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @C AND SisBranchId = 1 AND SisBranchCode IS NULL AND SisBranchName = N'Main branch')
    SELECT @fails += 1, @x = CONCAT(@x, N' [2e older save read]');
ROLLBACK;

BEGIN TRAN;
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 133 Twice'); SET @A = SCOPE_IDENTITY();
BEGIN TRY
    SET @json = CONCAT(N'[{"branchId":', @A, N',"sisBranchId":4},{"branchId":', @A, N',"sisBranchId":3}]');
    EXEC sis.usp_BranchMap_Save @MapJson = @json, @UserId = @User;
    SELECT @fails += 1, @x = CONCAT(@x, N' [2f twice accepted]');
END TRY
BEGIN CATCH
    IF ERROR_MESSAGE() <> N'Each HRMS branch can be matched with one SIS branch only.' SELECT @fails += 1, @x = CONCAT(@x, N' [2f ', ERROR_MESSAGE(), N']');
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;

BEGIN TRAN;
BEGIN TRY
    EXEC sis.usp_BranchMap_Save @MapJson = N'[{"branchId":-77,"sisBranchId":4}]', @UserId = @User;
    SELECT @fails += 1, @x = CONCAT(@x, N' [2g unknown branch accepted]');
END TRY
BEGIN CATCH
    IF ERROR_MESSAGE() <> N'These HRMS branches do not exist: -77. Reload the page.' SELECT @fails += 1, @x = CONCAT(@x, N' [2g ', ERROR_MESSAGE(), N']');
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;

BEGIN TRAN;
BEGIN TRY
    SET @json = CONCAT(N'[{"branchId":', (SELECT TOP 1 BranchId FROM hr.BRANCH), N',"sisBranchId":4,"sisBranchCode":"', REPLICATE(N'C', 51), N'"}]');
    EXEC sis.usp_BranchMap_Save @MapJson = @json, @UserId = @User;
    SELECT @fails += 1, @x = CONCAT(@x, N' [2h long code accepted]');
END TRY
BEGIN CATCH
    IF ERROR_MESSAGE() <> N'A SIS branch code can be at most 50 characters.' SELECT @fails += 1, @x = CONCAT(@x, N' [2h ', ERROR_MESSAGE(), N']');
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;

BEGIN TRAN;
BEGIN TRY
    SET @json = CONCAT(N'[{"branchId":', (SELECT TOP 1 BranchId FROM hr.BRANCH), N',"sisBranchId":0}]');
    EXEC sis.usp_BranchMap_Save @MapJson = @json, @UserId = @User;
    SELECT @fails += 1, @x = CONCAT(@x, N' [2i id 0 accepted]');
END TRY
BEGIN CATCH
    IF ERROR_MESSAGE() <> N'A SIS branch in the list is not a SIS branch. Read the SIS branches again.' SELECT @fails += 1, @x = CONCAT(@x, N' [2i ', ERROR_MESSAGE(), N']');
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;

/* ============================================================== 3, 4, 5. answers per row, the sweep, the summary */
BEGIN TRAN;
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-01', '2099-01-01', '2099-01-31', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(MINUTE, 5, @Installed));       -- due
SET @Run1 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-02', '2099-02-01', '2099-02-28', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(MINUTE, 6, @Installed));       -- has an attempt
SET @Run2 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-03', '2099-03-01', '2099-03-31', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(SECOND, -1, @Installed));      -- before 133
SET @Run3 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType)
VALUES ('2099-04', '2099-04-01', '2099-04-30', 'Review', 'USD', @User, 'Supplemental');                                                -- not approved
SET @Run4 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-05', '2099-05-01', '2099-05-31', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(MINUTE, 7, @Installed));       -- posted
SET @Run5 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-06', '2099-06-01', '2099-06-30', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(MINUTE, 8, @Installed));       -- nothing to post
SET @Run6 = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, [Status], PrimaryCurrency, CreatedByUserId, RunType, ApprovedByUserId, ApprovedAt)
VALUES ('2099-07', '2099-07-01', '2099-07-31', 'Approved', 'USD', @User, 'Supplemental', @User, DATEADD(MINUTE, 9, @Installed));       -- link off at approval
SET @Run7 = SCOPE_IDENTITY();
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run6, @Trigger = 'Approve', @Quiet = 1, @SisPostingId = @P OUTPUT;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @P, @Status = 'Skipped', @Message = N'Nothing to post: every branch''s total is 0 or less.';
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run7, @Trigger = 'Approve', @Quiet = 1, @SisPostingId = @P OUTPUT;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @P, @Status = 'Skipped',
     @Message = N'Not sent: the SIS link was off when the run was approved. Turn it on, then use "Post to SIS".';

EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run2, @Trigger = 'Approve', @Quiet = 1, @SisPostingId = @P OUTPUT;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @P, @Status = 'Failed', @Message = N'SIS refused the expenses: Hamra: You can only enter transactions for today (Wed 2 Dec 2026).',
     @RowsJson = N'[{"rowNo":1,"sisBranchId":4,"sisBranchName":"Hamra","amount":10,"reference":"HRMS-RUN-0-209902-4","sent":true},{"rowNo":2,"sisBranchId":3,"sisBranchName":"Head office","amount":5,"reference":"HRMS-RUN-0-209902-3","sent":true}]';
EXEC sis.usp_PostingRows_SetResults @SisPostingId = @P,
     @ResultsJson = N'[{"rowNo":1,"sisAction":"error","sisErrors":"date: You can only enter transactions for today (Wed 2 Dec 2026).","sisMessage":null},{"rowNo":2,"sisAction":"add"},{"rowNo":9,"sisAction":"error"}]';
INSERT INTO @res EXEC sis.usp_PostingRows_GetResults @PayrollRunId = @Run2;
IF (SELECT COUNT(*) FROM @res) <> 2
   OR NOT EXISTS (SELECT 1 FROM @res WHERE RowNo = 1 AND SisAction = 'error' AND SisErrors LIKE N'date: You can only enter%')
   OR NOT EXISTS (SELECT 1 FROM @res WHERE RowNo = 2 AND SisAction = 'add' AND SisErrors IS NULL)
    SELECT @fails += 1, @x = CONCAT(@x, N' [3a answers per row]');

INSERT INTO @names EXEC sis.usp_PayrollNoBranch_Get @PayrollRunId = @Run1;       -- no payslips: nobody
IF EXISTS (SELECT 1 FROM @names) SELECT @fails += 1, @x = CONCAT(@x, N' [3b no-branch names]');

EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run5, @Trigger = 'Manual', @Quiet = 1, @SisPostingId = @P OUTPUT;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @P, @Status = 'Posted', @Message = N'Posted to SIS: EXP-2099-00001.', @ExpenseNumbers = N'EXP-2099-00001';

INSERT INTO @due EXEC sis.usp_PayrollSweep_GetDue @Take = 50;
IF NOT EXISTS (SELECT 1 FROM @due WHERE PayrollRunId = @Run1 AND ApprovedByUserId = @User)
    SELECT @fails += 1, @x = CONCAT(@x, N' [4a due run missing]');
IF EXISTS (SELECT 1 FROM @due WHERE PayrollRunId IN (@Run2, @Run3, @Run4, @Run5, @Run6, @Run7))
    SELECT @fails += 1, @x = CONCAT(@x, N' [4b a run that is not due: attempt, before 133, not approved or posted]');

DECLARE @counts TABLE (PayrollCount INT, BookingCount INT, LinkSinceUtc DATETIME2);
DECLARE @sumRuns TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), RunType VARCHAR(12), ApprovedAtUtc DATETIME2, LastStatus VARCHAR(10), LastStartedAtUtc DATETIME2, LastMessage NVARCHAR(2000));
DECLARE @sumBooks TABLE (BookingId INT, BookingRef VARCHAR(20), [State] VARCHAR(20), LastMessage NVARCHAR(2000));
INSERT INTO @sumRuns EXEC sis.usp_Summary_Get @Take = 500, @Part = 'runs';
INSERT INTO @counts EXEC sis.usp_Summary_Get @Part = 'counts';
INSERT INTO @sumBooks EXEC sis.usp_Summary_Get @Part = 'bookings';
IF NOT EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId = @Run1 AND LastStatus IS NULL)
   OR NOT EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId = @Run2 AND LastStatus = 'Failed' AND LastMessage LIKE N'SIS refused the expenses:%')
   OR NOT EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId = @Run3)        -- approved after the link existed, before 133: counted, never swept
   OR EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId IN (@Run4, @Run5))
    SELECT @fails += 1, @x = CONCAT(@x, N' [5a not posted]');
-- review R1-1: a run whose last attempt found nothing to post is settled; the link off at the approval still waits
IF EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId = @Run6)
   OR NOT EXISTS (SELECT 1 FROM @sumRuns WHERE PayrollRunId = @Run7 AND LastStatus = 'Skipped')
    SELECT @fails += 1, @x = CONCAT(@x, N' [5c nothing to post is settled]');
IF (SELECT PayrollCount FROM @counts) < 3 OR (SELECT LinkSinceUtc FROM @counts) IS NULL
    SELECT @fails += 1, @x = CONCAT(@x, N' [5b counts]');
ROLLBACK;

IF @fails = 0 PRINT 'ok 14_sis_sends_branches';
ELSE BEGIN SET @err = CONCAT(N'FAIL 14_sis_sends_branches: ', @fails, N' check(s):', @x); RAISERROR(@err, 16, 1); END
