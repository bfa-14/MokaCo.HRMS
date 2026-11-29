/* QA3 payroll - script 127: each approved payroll run posted to the SIS expenses. What the HRMS side holds:
   1. the cost of a generated run per HRMS branch (payroll.usp_SisPosting_Costs): earnings without tips and expense refunds,
      minus deductions without the employee's NSSF, income tax and advance repayments, plus the employer's cost; LBP lines at
      the run's frozen rate, to the cent; the branch is the one on the period's last day; a missing rate is named.
   2. the posting log (usp_SisPosting_Start / _Finish / _GetForRun): attempts numbered, rows kept, a stale Pending closed.
   3. its refusals: not approved, already posted, being sent, finished twice, a second Posted row (the unique index), and
      a new attempt within the wait after a lost answer (RetryAfterUtc), allowed again once the wait is over.
   4. the link (usp_SisLink_Get / _Save / _SaveCredentials / _DeleteCredentials / _SaveBranchMap) and the permission; the
      testing site's database key, and a refused password (usp_SisLink_SignInRefused) marked only for the link as it was
      read and lifted by saving the SIS user or the settings again.
   5. what other features delete: a payroll run takes its posting log with it (a reset is never stopped by it), and a
      mapped branch nobody uses can still be deleted (the map has no foreign key; its leftover row is never read).
   Runs on a dev database with docs/127 applied. Every phase is its own transaction, rolled back; a refusal (raised with
   XACT_ABORT ON inside the procedure, trap 21) is always the last statement of its transaction.
   sqlcmd -I -b -i tests/qa3/payroll/10_sis_posting.sql   ->  prints 'ok 10_sis_posting' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
DECLARE @fails INT = 0, @x NVARCHAR(2000), @err NVARCHAR(2000);
DECLARE @Hr INT = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 OR payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 ORDER BY UserId);
DECLARE @Run INT, @A INT, @B INT, @Basic INT, @Transport INT, @Late INT, @Tips INT, @Exp INT, @Adv INT, @E1 INT, @E2 INT, @E3 INT, @E4 INT, @Ps1 INT;
DECLARE @Id INT, @Att INT, @Id2 INT, @Att2 INT, @Id3 INT, @Att3 INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @hdr TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), PeriodStart DATE, PeriodEnd DATE, RunType VARCHAR(12), [Status] VARCHAR(12),
                    PrimaryCurrency CHAR(3), ApprovedAtUtc DATETIME2, ApprovedOn DATE, PayslipCount INT, MissingRate CHAR(3));
DECLARE @br TABLE (BranchId INT, BranchName NVARCHAR(100), EmployeeCount INT, EarningsUsd DECIMAL(18,2), DeductionsUsd DECIMAL(18,2),
                   EmployerCostUsd DECIMAL(18,2), TotalUsd DECIMAL(18,2), TipsUsd DECIMAL(18,2), RefundsUsd DECIMAL(18,2),
                   WithheldUsd DECIMAL(18,2), AdvancesUsd DECIMAL(18,2));
DECLARE @attempts TABLE (SisPostingId INT, PayrollRunId INT, Attempt INT, [Status] VARCHAR(10), [Trigger] VARCHAR(10), BaseUrl NVARCHAR(200),
                    CompanyRef NVARCHAR(100), ExpenseDate DATE, TotalUsd DECIMAL(18,2), ExpenseNumbers NVARCHAR(1000), [Message] NVARCHAR(2000),
                    UserId INT, UserName NVARCHAR(200), StartedAtUtc DATETIME2, FinishedAtUtc DATETIME2, RetryAfterUtc DATETIME2);
DECLARE @postRows TABLE (SisPostingId INT, RowNo INT, SisBranchId INT, SisBranchName NVARCHAR(200), HrmsBranches NVARCHAR(1000), EmployeeCount INT,
                     Amount DECIMAL(18,2), Reference VARCHAR(100), [Description] NVARCHAR(300), Sent BIT, Note NVARCHAR(400),
                     ExpenseNumber NVARCHAR(40), SisExpenseId INT);
DECLARE @link TABLE ([Enabled] BIT, BaseUrl NVARCHAR(200), CompanyRef NVARCHAR(100), CategoryName NVARCHAR(100), PaymentType VARCHAR(10),
                     DateRule VARCHAR(10), DefaultSisBranchId INT, DefaultSisBranchName NVARCHAR(200), CredentialsCipher VARBINARY(4000),
                     CredentialsAtUtc DATETIME2, CredentialsBy NVARCHAR(200), ModifiedAtUtc DATETIME2, ModifiedBy NVARCHAR(200),
                     DatabaseKey VARCHAR(20), SignInRefusedAtUtc DATETIME2);
DECLARE @map TABLE (BranchId INT, BranchName NVARCHAR(100), BranchIsActive BIT, SisBranchId INT, SisBranchName NVARCHAR(200));
DECLARE @Rows NVARCHAR(MAX) = N'[{"rowNo":1,"sisBranchId":3,"sisBranchName":"Hamra","hrmsBranches":"QA3 SIS A","employeeCount":2,"amount":4444.84,"reference":"HRMS-RUN-1-209908-3","description":"Payroll August 2099 - Hamra","sent":true},
                                 {"rowNo":2,"sisBranchId":4,"sisBranchName":"Verdun","hrmsBranches":"QA3 SIS B","employeeCount":2,"amount":0,"reference":"HRMS-RUN-1-209908-4","description":"Payroll August 2099 - Verdun","sent":false,"note":"Not sent: 0 or less."}]';

/* ============================================================== 1. the cost of a generated run, per branch */
BEGIN TRAN;
/* its own configuration (rolled back): the handoff's NSSF and tax, a rate of 90 000 LBP to the dollar */
UPDATE core.SETTING SET SettingValue = v.V FROM core.SETTING s JOIN (VALUES ('StandardWorkingDaysPerMonth','26'), ('NssfCeilingUsd','2500'),
    ('TaxFamilyDeductionAnnualUsd','0'), ('PayrollPrimaryCurrency','USD'), ('PayrollRateType','QA3')) v(K, V) ON v.K = s.SettingKey;
UPDATE hr.APPROVAL_TIER SET MinBasicSalary = NULL, MaxBasicSalary = NULL;
INSERT INTO core.EXCHANGE_RATE (FromCurrency, ToCurrency, RateType, EffectiveDate, Rate) VALUES ('USD', 'LBP', 'QA3', '2099-01-01', 90000);
UPDATE hr.NSSF_RATE SET EffectiveTo = '2098-12-31' WHERE EffectiveTo IS NULL OR EffectiveTo > '2098-12-31';
DECLARE @col SYSNAME = CASE WHEN COL_LENGTH('hr.NSSF_RATE', 'Scheme') IS NOT NULL THEN N'Scheme' ELSE N'SchemeName' END;
DECLARE @ins NVARCHAR(MAX) = N'INSERT INTO hr.NSSF_RATE (' + QUOTENAME(@col) + N', EmployeeRate, EmployerRate, IsCeilinged, CeilingAmount, EffectiveFrom) VALUES
    (N''QA3 Sickness'', 0.03, 0.08, 1, 2500, ''2099-01-01''), (N''QA3 Family'', 0, 0.06, 1, 2500, ''2099-01-01''), (N''QA3 End of service'', 0, 0.085, 0, NULL, ''2099-01-01'');';
EXEC sys.sp_executesql @ins;
INSERT INTO hr.TAX_BRACKET (MinAnnual, MaxAnnual, Rate, CurrencyCode, EffectiveFrom) VALUES (0, 6000, 0.02, 'USD', '2099-01-01'), (6000, 15000, 0.04, 'USD', '2099-01-01'),
    (15000, 30000, 0.07, 'USD', '2099-01-01'), (30000, 60000, 0.11, 'USD', '2099-01-01'), (60000, 120000, 0.15, 'USD', '2099-01-01'), (120000, NULL, 0.20, 'USD', '2099-01-01');
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS A'); SET @A = SCOPE_IDENTITY();
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS B'); SET @B = SCOPE_IDENTITY();
SELECT @Basic = MAX(CASE WHEN SystemCode = 'BASIC' THEN ComponentTypeId END), @Late = MAX(CASE WHEN SystemCode = 'LATE' THEN ComponentTypeId END),
       @Tips = MAX(CASE WHEN SystemCode = 'TIPS' THEN ComponentTypeId END), @Exp = MAX(CASE WHEN SystemCode = 'EXPENSE' THEN ComponentTypeId END),
       @Adv = MAX(CASE WHEN SystemCode = 'ADVANCE' THEN ComponentTypeId END)
FROM hr.COMPONENT_TYPE;
INSERT INTO hr.COMPONENT_TYPE (Name, Category, [Sign], IsStanding, IsBasicSalary, IsActive) VALUES (N'QA3 SIS Transport', 'Earning', 1, 1, 0, 1); SET @Transport = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
SELECT @A, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), v.N, '2020-01-01'
FROM (VALUES (N'QA3 SIS Worked check'), (N'QA3 SIS In B'), (N'QA3 SIS Moved mid-month'), (N'QA3 SIS Moved after')) v(N);
SELECT @E1 = MAX(CASE WHEN FullName = N'QA3 SIS Worked check' THEN EmployeeId END), @E2 = MAX(CASE WHEN FullName = N'QA3 SIS In B' THEN EmployeeId END),
       @E3 = MAX(CASE WHEN FullName = N'QA3 SIS Moved mid-month' THEN EmployeeId END), @E4 = MAX(CASE WHEN FullName = N'QA3 SIS Moved after' THEN EmployeeId END)
FROM hr.EMPLOYEE WHERE FullName LIKE N'QA3 SIS %';
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES
    (@E1, @A, '2020-01-01'), (@E2, @B, '2020-01-01'), (@E3, @A, '2020-01-01'), (@E4, @A, '2020-01-01'),
    (@E3, @B, '2099-08-15'),       -- moved to B in the middle of August: B on the period's last day
    (@E4, @B, '2099-09-05');       -- moved after August: still A for August
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom) VALUES
    (@E1, @Basic, 3500, 'USD', '2020-01-01'), (@E1, @Transport, 6000000, 'LBP', '2020-01-01'),
    (@E2, @Basic, 1000, 'USD', '2020-01-01'), (@E3, @Basic, 500, 'USD', '2020-01-01'), (@E4, @Basic, 200, 'USD', '2020-01-01');

INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-08', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10', @AsOfDate = '2099-09-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-09-02';
SET @Ps1 = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @E1);
/* what the cost leaves out, and one deduction it keeps: a tip, an expense refund, an advance repayment, a late deduction */
INSERT INTO payroll.PAYSLIP_LINE (PayslipId, ComponentTypeId, ComponentName, Category, [Sign], Amount, CurrencyCode, SourceType, SourceId, SortOrder) VALUES
    (@Ps1, @Tips, N'Tips', 'Earning', 1, 50, 'USD', 'Tip', NULL, 50), (@Ps1, @Exp, N'Expense Reimbursement', 'Earning', 1, 30, 'USD', 'Expense', NULL, 51),
    (@Ps1, @Adv, N'Advance Repayment', 'Deduction', -1, 100, 'USD', 'Advance', NULL, 75), (@Ps1, @Late, N'Late Deduction', 'Deduction', -1, 20, 'USD', 'Attendance', NULL, 20);

INSERT INTO @hdr EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @Run, @Part = 'run';
INSERT INTO @br EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @Run, @Part = 'branches';
SELECT @x = STRING_AGG(CONCAT(BranchName, ': ', EmployeeCount, ' emp, E ', EarningsUsd, ' D ', DeductionsUsd, ' C ', EmployerCostUsd, ' T ', TotalUsd,
                              ' (tips ', TipsUsd, ', refunds ', RefundsUsd, ', withheld ', WithheldUsd, ', advances ', AdvancesUsd, ')'), '; ')
FROM @br WHERE BranchId IN (@A, @B);

/* A: the worked check (3 500 USD + 6 000 000 LBP = 3 566.67; employer 2 500 x 14 % + 3 566.67 x 8.5 % = 653.17), the late 20,
      and the one moved after August (200; employer 45.00): 3 566.67 + 200 - 20 + 653.17 + 45.00 = 4 444.84 */
IF NOT EXISTS (SELECT 1 FROM @br WHERE BranchId = @A AND EmployeeCount = 2 AND EarningsUsd = 3766.67 AND DeductionsUsd = 20.00
               AND EmployerCostUsd = 698.17 AND TotalUsd = 4444.84 AND TipsUsd = 50.00 AND RefundsUsd = 30.00 AND AdvancesUsd = 100.00
               AND WithheldUsd = (SELECT SUM(l.Amount) FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP p ON p.PayslipId = l.PayslipId
                                  WHERE p.PayrollRunId = @Run AND p.EmployeeId IN (@E1, @E4) AND l.SourceType = 'Statutory' AND l.Category = 'Deduction')
               AND WithheldUsd >= 75.00)
    BEGIN SET @fails += 1; RAISERROR('10.1: branch A costs the wrong amount: %s', 16, 1, @x); END
/* B: 1 000 (employer 225.00) and the one moved in the middle of August (500; employer 112.50) = 1 837.50 */
IF NOT EXISTS (SELECT 1 FROM @br WHERE BranchId = @B AND EmployeeCount = 2 AND EarningsUsd = 1500.00 AND DeductionsUsd = 0
               AND EmployerCostUsd = 337.50 AND TotalUsd = 1837.50 AND TipsUsd = 0 AND AdvancesUsd = 0)
    BEGIN SET @fails += 1; RAISERROR('10.1: branch B costs the wrong amount: %s', 16, 1, @x); END
/* the run: Draft, its period, every currency converts */
IF NOT EXISTS (SELECT 1 FROM @hdr WHERE PayrollRunId = @Run AND PeriodEnd = '2099-08-31' AND [Status] = 'Draft' AND RunType = 'Primary'
               AND ApprovedOn IS NULL AND PayslipCount >= 4 AND MissingRate IS NULL)
    BEGIN SET @fails += 1; RAISERROR('10.1: the run header is wrong.', 16, 1); END
/* a run with LBP lines and no frozen LBP rate names the currency */
DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId = @Run;
DELETE FROM @hdr;
INSERT INTO @hdr EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @Run, @Part = 'run';
IF NOT EXISTS (SELECT 1 FROM @hdr WHERE MissingRate = 'LBP')
    BEGIN SET @fails += 1; RAISERROR('10.1: a missing LBP rate is not named.', 16, 1); END
/* the approval day is Beirut's: 22:30 UTC on 1 Sep (summer, +03:00) is 2 Sep in Beirut */
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = '2099-09-01T22:30:00', LockedAt = '2099-09-01T22:30:00' WHERE PayrollRunId = @Run;
DELETE FROM @hdr;
INSERT INTO @hdr EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @Run, @Part = 'run';
IF NOT EXISTS (SELECT 1 FROM @hdr WHERE [Status] = 'Approved' AND ApprovedOn = '2099-09-02')
    BEGIN SET @fails += 1; RAISERROR('10.1: the approval day is not read in Beirut time.', 16, 1); END
/* an unknown run: no header, no rows, no error */
DELETE FROM @hdr; DELETE FROM @br;
INSERT INTO @hdr EXEC payroll.usp_SisPosting_Costs @PayrollRunId = -1, @Part = 'run';
INSERT INTO @br EXEC payroll.usp_SisPosting_Costs @PayrollRunId = -1, @Part = 'branches';
IF EXISTS (SELECT 1 FROM @hdr) OR EXISTS (SELECT 1 FROM @br) BEGIN SET @fails += 1; RAISERROR('10.1: an unknown run answers rows.', 16, 1); END
ROLLBACK TRAN;

/* ============================================================== 2. the posting log */
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 log', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME(), LockedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;

/* attempt 1, right after the approval, fails with its rows kept */
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @UserId = @Hr, @BaseUrl = N'https://test.82-146-175-34.sslip.io',
     @CompanyRef = N'MOKA', @SisPostingId = @Id OUTPUT, @Attempt = @Att OUTPUT, @Quiet = 1;
IF @Att <> 1 OR NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id AND [Status] = 'Pending' AND [Trigger] = 'Approve' AND UserId = @Hr
                                                               AND BaseUrl = N'https://test.82-146-175-34.sslip.io' AND CompanyRef = N'MOKA')
    BEGIN SET @fails += 1; RAISERROR('10.2: the first attempt is not a Pending attempt 1.', 16, 1); END
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Failed', @Message = N'SIS refused the expenses: Hamra: Monday 31 Aug 2099 is closed for Hamra.',
     @ExpenseDate = '2099-07-31', @TotalUsd = 4444.84, @RowsJson = @Rows;
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id AND [Status] = 'Failed' AND FinishedAtUtc IS NOT NULL AND TotalUsd = 4444.84
                                                   AND ExpenseDate = '2099-07-31' AND [Message] LIKE N'SIS refused%')
   OR (SELECT COUNT(*) FROM payroll.SIS_POSTING_ROW WHERE SisPostingId = @Id) <> 2
   OR NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING_ROW WHERE SisPostingId = @Id AND RowNo = 2 AND Sent = 0 AND Amount = 0 AND Reference = 'HRMS-RUN-1-209908-4')
    BEGIN SET @fails += 1; RAISERROR('10.2: a failed attempt does not keep its message and rows.', 16, 1); END

/* attempt 2 (a retry) is left Pending - the server stopped half-way; attempt 3 closes it as Failed first */
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @UserId = @Hr, @SisPostingId = @Id2 OUTPUT, @Attempt = @Att2 OUTPUT, @Quiet = 1;
UPDATE payroll.SIS_POSTING SET StartedAtUtc = DATEADD(MINUTE, -20, SYSUTCDATETIME()) WHERE SisPostingId = @Id2;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @UserId = @Hr, @SisPostingId = @Id3 OUTPUT, @Attempt = @Att3 OUTPUT, @Quiet = 1;
IF @Att2 <> 2 OR @Att3 <> 3
   OR NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id2 AND [Status] = 'Failed' AND [Message] LIKE N'This attempt stopped before SIS answered%')
   OR NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id3 AND [Status] = 'Pending' AND [Trigger] = 'Manual')
    BEGIN SET @fails += 1; RAISERROR('10.2: a stale Pending attempt is not closed before the next one.', 16, 1); END

/* attempt 3 is posted, with SIS's numbers on its rows */
SET @Rows = REPLACE(@Rows, N'"sent":true}', N'"sent":true,"expenseNumber":"EXP-2099-00001","sisExpenseId":41}');
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id3, @Status = 'Posted', @Message = N'Posted to SIS: EXP-2099-00001 (4,444.84 USD).',
     @ExpenseDate = '2099-07-31', @TotalUsd = 4444.84, @ExpenseNumbers = N'EXP-2099-00001', @RowsJson = @Rows;
INSERT INTO @attempts EXEC payroll.usp_SisPosting_GetForRun @PayrollRunId = @Run, @Part = 'attempts';
INSERT INTO @postRows EXEC payroll.usp_SisPosting_GetForRun @PayrollRunId = @Run, @Part = 'rows';
SELECT @x = STRING_AGG(CONCAT(Attempt, ' ', [Status]), ', ') WITHIN GROUP (ORDER BY Attempt DESC) FROM @attempts;
IF @x <> N'3 Posted, 2 Failed, 1 Failed'
   OR (SELECT TOP 1 Attempt FROM @attempts) <> 3
   OR NOT EXISTS (SELECT 1 FROM @attempts WHERE Attempt = 3 AND ExpenseNumbers = N'EXP-2099-00001' AND UserName IS NOT NULL)
   OR (SELECT COUNT(*) FROM @postRows) <> 4
   OR NOT EXISTS (SELECT 1 FROM @postRows WHERE SisPostingId = @Id3 AND RowNo = 1 AND ExpenseNumber = N'EXP-2099-00001' AND SisExpenseId = 41 AND Sent = 1
                                        AND HrmsBranches = N'QA3 SIS A' AND [Description] = N'Payroll August 2099 - Hamra')
    BEGIN SET @fails += 1; RAISERROR('10.2: the log reads back wrong: %s', 16, 1, @x); END
/* a Skipped attempt (the link was off when the run was approved) is just another finished attempt */
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-06', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 skip', @AsOfDate = '2099-07-02';
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = (SELECT PayrollRunId FROM @c);
SET @Id = NULL;
DECLARE @R2 INT = (SELECT PayrollRunId FROM @c);
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @R2, @Trigger = 'Approve', @SisPostingId = @Id OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Skipped', @Message = N'Not sent: the SIS link was off when the run was approved.';
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id AND [Status] = 'Skipped' AND NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING_ROW r WHERE r.SisPostingId = @Id))
    BEGIN SET @fails += 1; RAISERROR('10.2: a Skipped attempt is not recorded.', 16, 1); END
ROLLBACK TRAN;

/* ============================================================== 3. the refusals, each the last word of its own transaction */
-- a run that is not approved
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r1', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c); SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @Quiet = 1; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'Only an approved payroll run is posted to SIS. This run is Draft.%' OR EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE PayrollRunId = @Run)
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: a Draft run is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a run already posted
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r2', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @SisPostingId = @Id OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Posted', @ExpenseNumbers = N'EXP-2099-00007, EXP-2099-00008';
SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @Quiet = 1; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'This run is already posted to SIS (EXP-2099-00007, EXP-2099-00008).%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: a posted run is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a run another attempt is sending right now
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r3', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @Quiet = 1;
SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @Quiet = 1; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'This run is being sent to SIS right now.%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: a second attempt at once is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- an attempt finished twice
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r4', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @SisPostingId = @Id OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Failed', @Message = N'first';
SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Posted', @Message = N'second'; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'This posting attempt is already finished.%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: an attempt finished twice is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a second Posted row, written past the procedures: the unique index
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r5', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO payroll.SIS_POSTING (PayrollRunId, Attempt, [Status], [Trigger]) VALUES (@Run, 1, 'Posted', 'Manual');
SET @err = NULL;
BEGIN TRY INSERT INTO payroll.SIS_POSTING (PayrollRunId, Attempt, [Status], [Trigger]) VALUES (@Run, 2, 'Posted', 'Manual'); END TRY BEGIN CATCH SET @err = CONCAT(ERROR_NUMBER(), N' ', ERROR_MESSAGE()); END CATCH
IF @err IS NULL OR @err NOT LIKE N'2601 %UX_SIS_POSTING_Posted%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: two Posted attempts of one run are not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a new attempt while SIS may still be saving the last one (its answer to the real import was lost); a Posted or
-- Skipped attempt never waits, and once the wait is over the next attempt starts
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 r6', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @SisPostingId = @Id OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Failed', @Message = N'SIS did not answer in time.', @RetryAfterSeconds = 180;
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id AND RetryAfterUtc > DATEADD(SECOND, 170, SYSUTCDATETIME())
                                                   AND RetryAfterUtc <= DATEADD(SECOND, 181, SYSUTCDATETIME()))
    BEGIN SET @fails += 1; RAISERROR('10.3: a lost answer does not set the wait.', 16, 1); END
/* the wait over: the next attempt starts */
UPDATE payroll.SIS_POSTING SET RetryAfterUtc = DATEADD(SECOND, -1, SYSUTCDATETIME()) WHERE SisPostingId = @Id;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @SisPostingId = @Id2 OUTPUT, @Attempt = @Att2 OUTPUT, @Quiet = 1;
IF @Att2 <> 2 BEGIN SET @fails += 1; RAISERROR('10.3: the attempt after the wait does not start.', 16, 1); END
/* a Skipped attempt given a wait keeps none */
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id2, @Status = 'Skipped', @Message = N'x', @RetryAfterSeconds = 180;
IF EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE SisPostingId = @Id2 AND RetryAfterUtc IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('10.3: only a Failed attempt waits.', 16, 1); END
/* lost again: the next attempt is refused, in minutes */
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @SisPostingId = @Id3 OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id3, @Status = 'Failed', @Message = N'SIS did not answer in time.', @RetryAfterSeconds = 150;
SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Manual', @Quiet = 1; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'SIS may still be saving the last attempt. Retry in 3 min: it looks in SIS first%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.3: a new attempt within the wait is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* ============================================================== 4. the link and the permission */
BEGIN TRAN;
UPDATE payroll.SIS_LINK SET [Enabled] = 0, CredentialsCipher = NULL, CompanyRef = NULL, CategoryName = N'Salaries', PaymentType = 'Bank', DateRule = 'PeriodEnd',
                            BaseUrl = NULL, DefaultSisBranchId = NULL, DefaultSisBranchName = NULL WHERE LinkId = 1;
INSERT INTO @link EXEC payroll.usp_SisLink_Get @Part = 'link';
IF NOT EXISTS (SELECT 1 FROM @link WHERE [Enabled] = 0 AND CategoryName = N'Salaries' AND PaymentType = 'Bank' AND DateRule = 'PeriodEnd' AND BaseUrl IS NULL)
    BEGIN SET @fails += 1; RAISERROR('10.4: the link does not read back its defaults.', 16, 1); END
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS Map A'); SET @A = SCOPE_IDENTITY();
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS Map B'); SET @B = SCOPE_IDENTITY();
/* the SIS user (a made-up cipher: the API's encryption is tested in C#), then the link on */
EXEC payroll.usp_SisLink_SaveCredentials @CredentialsCipher = 0x0102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F2021222324252627, @UserId = @Hr;
EXEC payroll.usp_SisLink_Save @Enabled = 1, @BaseUrl = N' https://test.82-146-175-34.sslip.io ', @CompanyRef = N' MOKA ', @CategoryName = N' Salaries ', @PaymentType = 'Cash',
     @DateRule = 'SendDay', @DefaultSisBranchId = 7, @DefaultSisBranchName = N'Head office', @UserId = @Hr;
SET @x = N'[{"branchId":' + CAST(@A AS NVARCHAR(10)) + N',"sisBranchId":3,"sisBranchName":"Hamra"},{"branchId":' + CAST(@B AS NVARCHAR(10)) + N',"sisBranchId":4,"sisBranchName":"Verdun"}]';
EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = @x, @UserId = @Hr;
DELETE FROM @link;
INSERT INTO @link EXEC payroll.usp_SisLink_Get @Part = 'link';
INSERT INTO @map EXEC payroll.usp_SisLink_Get @Part = 'branches';
IF NOT EXISTS (SELECT 1 FROM @link WHERE [Enabled] = 1 AND BaseUrl = N'https://test.82-146-175-34.sslip.io' AND CompanyRef = N'MOKA' AND CategoryName = N'Salaries'
                                     AND PaymentType = 'Cash' AND DateRule = 'SendDay' AND DefaultSisBranchId = 7 AND DATALENGTH(CredentialsCipher) = 39
                                     AND CredentialsBy IS NOT NULL AND ModifiedBy IS NOT NULL)
   OR NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @A AND SisBranchId = 3 AND SisBranchName = N'Hamra')
   OR NOT EXISTS (SELECT 1 FROM @map WHERE BranchId = @B AND SisBranchId = 4)
    BEGIN SET @fails += 1; RAISERROR('10.4: the link or the map does not read back what was saved.', 16, 1); END
/* the map is saved whole: B left out is no longer mapped, A moves */
SET @x = N'[{"branchId":' + CAST(@A AS NVARCHAR(10)) + N',"sisBranchId":5,"sisBranchName":"Achrafieh"},{"branchId":' + CAST(@B AS NVARCHAR(10)) + N',"sisBranchId":null}]';
EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = @x, @UserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP WHERE BranchId = @A AND SisBranchId = 5 AND SisBranchName = N'Achrafieh')
   OR EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP WHERE BranchId = @B)
    BEGIN SET @fails += 1; RAISERROR('10.4: the map is not replaced whole.', 16, 1); END
/* the testing site's database key: read as SIS reads it */
EXEC payroll.usp_SisLink_Save @Enabled = 1, @BaseUrl = N'https://test.82-146-175-34.sslip.io', @CompanyRef = N'MOKA', @CategoryName = N'Salaries',
     @PaymentType = 'Cash', @DateRule = 'SendDay', @UserId = @Hr, @DatabaseKey = ' Gamma-2 ';
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND DatabaseKey = 'gamma-2')
    BEGIN SET @fails += 1; RAISERROR('10.4: the database key is not saved as SIS reads it.', 16, 1); END
/* a refused password: marked only while the link is as it was read, once; saving the SIS user or the settings lifts it */
DECLARE @cipher VARBINARY(4000), @mod DATETIME2, @marked BIT;
SELECT @cipher = CredentialsCipher, @mod = ModifiedAtUtc FROM payroll.SIS_LINK WHERE LinkId = 1;
EXEC payroll.usp_SisLink_SignInRefused @CredentialsCipher = 0x0102, @ModifiedAtUtc = @mod, @Marked = @marked OUTPUT;
IF @marked <> 0 BEGIN SET @fails += 1; RAISERROR('10.4: another SIS user than the one read is marked refused.', 16, 1); END
EXEC payroll.usp_SisLink_SignInRefused @CredentialsCipher = @cipher, @ModifiedAtUtc = '2000-01-01', @Marked = @marked OUTPUT;
IF @marked <> 0 BEGIN SET @fails += 1; RAISERROR('10.4: settings saved after the read are marked refused.', 16, 1); END
EXEC payroll.usp_SisLink_SignInRefused @CredentialsCipher = @cipher, @ModifiedAtUtc = @mod, @Marked = @marked OUTPUT;
IF @marked <> 1 OR NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND SignInRefusedAtUtc IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('10.4: the refused password is not marked.', 16, 1); END
EXEC payroll.usp_SisLink_SignInRefused @CredentialsCipher = @cipher, @ModifiedAtUtc = @mod, @Marked = @marked OUTPUT;
IF @marked <> 0 BEGIN SET @fails += 1; RAISERROR('10.4: a refused password is marked twice.', 16, 1); END
EXEC payroll.usp_SisLink_SaveCredentials @CredentialsCipher = @cipher, @UserId = @Hr;
IF EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND SignInRefusedAtUtc IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('10.4: saving the SIS user again does not lift the refused password.', 16, 1); END
SELECT @mod = ModifiedAtUtc FROM payroll.SIS_LINK WHERE LinkId = 1;
EXEC payroll.usp_SisLink_SignInRefused @CredentialsCipher = @cipher, @ModifiedAtUtc = @mod, @Marked = @marked OUTPUT;
EXEC payroll.usp_SisLink_Save @Enabled = 1, @BaseUrl = N'https://test.82-146-175-34.sslip.io', @CompanyRef = N'MOKA', @CategoryName = N'Salaries',
     @PaymentType = 'Cash', @DateRule = 'SendDay', @UserId = @Hr;
IF @marked <> 1 OR EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND (SignInRefusedAtUtc IS NOT NULL OR DatabaseKey IS NOT NULL))
    BEGIN SET @fails += 1; RAISERROR('10.4: saving the settings again does not lift the refused password (or keeps a blank key).', 16, 1); END
/* removing the SIS user turns the link off */
EXEC payroll.usp_SisLink_DeleteCredentials @UserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND [Enabled] = 0 AND CredentialsCipher IS NULL)
    BEGIN SET @fails += 1; RAISERROR('10.4: removing the SIS user leaves the link on.', 16, 1); END
/* the permission: on the Payroll card, granted to Owner and Admin */
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'SIS_LINK_ADMIN' AND Module = 'Payroll')
   OR EXISTS (SELECT 1 FROM security.[ROLE] r WHERE r.Name IN (N'Owner', N'Admin')
              AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION rp JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                              WHERE rp.RoleId = r.RoleId AND p.Code = 'SIS_LINK_ADMIN'))
    BEGIN SET @fails += 1; RAISERROR('10.4: SIS_LINK_ADMIN is missing or not granted to Owner and Admin.', 16, 1); END
/* last: turning the link on without a SIS user is refused */
SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisLink_Save @Enabled = 1, @CompanyRef = N'MOKA', @CategoryName = N'Salaries'; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'Save the SIS user''s e-mail and password before turning the link on.%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.4: the link turns on without a SIS user: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a database key SIS could not know
BEGIN TRAN; SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisLink_Save @Enabled = 0, @CategoryName = N'Salaries', @DatabaseKey = 'gamma db'; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'The SIS database key is a short name of letters, digits and hyphens%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.4: a database key SIS could not know is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a blank category
BEGIN TRAN; SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisLink_Save @Enabled = 0, @CategoryName = N'  '; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'Enter the SIS expense category%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.4: a blank category is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

-- a branch that does not exist
BEGIN TRAN; SET @err = NULL;
BEGIN TRY EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = N'[{"branchId":-5,"sisBranchId":3}]'; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NULL OR @err NOT LIKE N'These HRMS branches do not exist: -5.%'
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(nothing)'); RAISERROR('10.4: an unknown branch is not refused: %s', 16, 1, @err); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* ============================================================== 5. what other features delete */
BEGIN TRAN;
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-05', @CreatedByUserId = @Hr, @Notes = N'QA3 payroll 10 del', @AsOfDate = '2099-06-02';
SET @Run = (SELECT PayrollRunId FROM @c);
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE PayrollRunId = @Run;
EXEC payroll.usp_SisPosting_Start @PayrollRunId = @Run, @Trigger = 'Approve', @SisPostingId = @Id OUTPUT, @Quiet = 1;
EXEC payroll.usp_SisPosting_Finish @SisPostingId = @Id, @Status = 'Posted', @ExpenseNumbers = N'EXP-2099-00009', @RowsJson = @Rows;
/* a payroll run deleted the way a reset does it, its own rows first: the posting log goes with it */
DELETE FROM payroll.PAYSLIP_LINE WHERE PayslipId IN (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @Run);
DELETE FROM payroll.PAYSLIP WHERE PayrollRunId = @Run;
IF OBJECT_ID('payroll.PAYROLL_RUN_RATE') IS NOT NULL DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId = @Run;
IF OBJECT_ID('payroll.PAYROLL_RUN_EVENT') IS NOT NULL DELETE FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @Run;
SET @err = NULL;
BEGIN TRY DELETE FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NOT NULL OR EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE PayrollRunId = @Run) OR EXISTS (SELECT 1 FROM payroll.SIS_POSTING_ROW WHERE SisPostingId = @Id)
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(the log stayed)'); RAISERROR('10.5: deleting a posted payroll run is stopped by its log: %s', 16, 1, @err); END
/* a mapped branch nobody uses is deleted; its leftover map row is never listed, and the next save of the map drops it */
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 SIS Unused'); SET @A = SCOPE_IDENTITY();
SET @x = N'[{"branchId":' + CAST(@A AS NVARCHAR(10)) + N',"sisBranchId":3,"sisBranchName":"Hamra"}]';
EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = @x, @UserId = @Hr;
SET @err = NULL;
BEGIN TRY EXEC hr.usp_Branch_Delete @BranchId = @A; END TRY BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err IS NOT NULL OR EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @A)
    BEGIN SET @fails += 1; SET @err = ISNULL(@err, N'(still there)'); RAISERROR('10.5: a mapped branch nobody uses cannot be deleted: %s', 16, 1, @err); END
DELETE FROM @map;
INSERT INTO @map EXEC payroll.usp_SisLink_Get @Part = 'branches';
IF EXISTS (SELECT 1 FROM @map WHERE BranchId = @A) BEGIN SET @fails += 1; RAISERROR('10.5: a deleted branch is still listed in the map.', 16, 1); END
EXEC payroll.usp_SisLink_SaveBranchMap @MapJson = N'[]', @UserId = @Hr;
IF EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP WHERE BranchId = @A) BEGIN SET @fails += 1; RAISERROR('10.5: the next save keeps a deleted branch''s row.', 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails = 0 PRINT 'ok 10_sis_posting';
