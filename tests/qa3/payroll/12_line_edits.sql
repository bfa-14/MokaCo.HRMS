/* Script 128 - payslip lines edited by hand: edits found by the line's key with the figure the editor saw, re-applied by
   every Generate, NSSF and tax recomputed from them (unless their own line was edited), 0 keeping a 0.00 line for a salary,
   adjustment or separation part and removing the others, lines added by hand (USD, LBP, in the NSSF base or not), what
   approval settles for each kind, the edit whose computed figure moved after it was made (D26: 'Changed', Approve refuses
   until HR keeps it), the cap, advances, settlements and the leave payout, a person set to "No salary, attendance or
   roster", a supplemental run, the owner's two rules (no upper limit: a figure is paid as edited; the Owner and the Admin
   may change their own pay, marked as such, and the mark stays when somebody else keeps the figure), the figures sent to
   SIS (script 127, as 128 redefines its cost: the parts above a record counted), the records' figures kept at approval,
   two editors on one line before the regenerate, and a line added in LBP to a supplemental whose rates have no LBP.
   Runs on a dev database with scripts 124-128 applied, in transactions that are rolled back; months of 2099, the
   procedures' clock injected; the configuration of 01_worked_check_and_salary. The refusals of a block come LAST (trap 21).
   sqlcmd -I -b -i tests/qa3/payroll/12_line_edits.sql   ->  prints 'ok 12_line_edits' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
GO
/* 01's configuration and E: Basic 2000, QA3 Transport 100 (standing), a tip of 50 (10 May), an approved expense of 80, an
   adjustment of +150 "QA3 Bonus" for May, an advance of 600 (200 a month from May); the type "QA3 Phone" */
CREATE PROCEDURE #qa3_12_setup @E INT OUTPUT, @Hr INT OUTPUT, @Owner INT OUTPUT, @Phone INT OUTPUT, @Bonus INT OUTPUT, @Adv INT OUTPUT, @B INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Basic INT, @Transport INT, @RT INT, @WD INT, @Ri INT;
    SET @Hr = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
    SET @Owner = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Owner') = 1 ORDER BY UserId);
    UPDATE core.SETTING SET SettingValue = v.V FROM core.SETTING s JOIN (VALUES ('StandardWorkingDaysPerMonth','26'), ('NssfCeilingUsd','2500'),
        ('TaxFamilyDeductionAnnualUsd','0'), ('PayrollPrimaryCurrency','USD'), ('PayrollRateType','QA3'), ('LeavePayoutOnTermination','1'), ('HolidayWorkRate','2.0')) v(K, V) ON v.K = s.SettingKey;
    UPDATE hr.APPROVAL_TIER SET MinBasicSalary = NULL, MaxBasicSalary = NULL;
    INSERT INTO core.EXCHANGE_RATE (FromCurrency, ToCurrency, RateType, EffectiveDate, Rate) VALUES ('USD', 'LBP', 'QA3', '2099-01-01', 90000);
    UPDATE hr.NSSF_RATE SET EffectiveTo = '2098-12-31' WHERE EffectiveTo IS NULL OR EffectiveTo > '2098-12-31';
    DECLARE @col SYSNAME = CASE WHEN COL_LENGTH('hr.NSSF_RATE', 'Scheme') IS NOT NULL THEN N'Scheme' ELSE N'SchemeName' END;
    DECLARE @ins NVARCHAR(MAX) = N'INSERT INTO hr.NSSF_RATE (' + QUOTENAME(@col) + N', EmployeeRate, EmployerRate, IsCeilinged, CeilingAmount, EffectiveFrom) VALUES
        (N''QA3 Sickness'', 0.03, 0.08, 1, 2500, ''2099-01-01''), (N''QA3 Family'', 0, 0.06, 1, 2500, ''2099-01-01''), (N''QA3 End of service'', 0, 0.085, 0, NULL, ''2099-01-01'');';
    EXEC sys.sp_executesql @ins;
    INSERT INTO hr.TAX_BRACKET (MinAnnual, MaxAnnual, Rate, CurrencyCode, EffectiveFrom) VALUES (0, 6000, 0.02, 'USD', '2099-01-01'), (6000, 15000, 0.04, 'USD', '2099-01-01'),
        (15000, 30000, 0.07, 'USD', '2099-01-01'), (30000, 60000, 0.11, 'USD', '2099-01-01'), (60000, 120000, 0.15, 'USD', '2099-01-01'), (120000, NULL, 0.20, 'USD', '2099-01-01');
    INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 Edit Branch'); SET @B = SCOPE_IDENTITY();
    SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
    INSERT INTO hr.COMPONENT_TYPE (Name, Category, [Sign], IsStanding, IsBasicSalary, IsActive) VALUES (N'QA3 Transport', 'Earning', 1, 1, 0, 1); SET @Transport = SCOPE_IDENTITY();
    INSERT INTO hr.COMPONENT_TYPE (Name, Category, [Sign], IsStanding, IsBasicSalary, IsActive) VALUES (N'QA3 Bonus', 'Earning', 1, 0, 0, 1); SET @Bonus = SCOPE_IDENTITY();
    INSERT INTO hr.COMPONENT_TYPE (Name, Category, [Sign], IsStanding, IsBasicSalary, IsActive) VALUES (N'QA3 Phone', 'Earning', 1, 0, 0, 1); SET @Phone = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Edited', '2020-01-01');
    SET @E = SCOPE_IDENTITY();
    IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY WHERE EmployeeId = @E) INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @B, '2020-01-01');
    INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom) VALUES (@E, @Basic, 2000, 'USD', '2020-01-01'), (@E, @Transport, 100, 'USD', '2020-01-01');
    SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @E, @Hr, 'Approved', N'QA3 tips');
    SET @Ri = SCOPE_IDENTITY();
    INSERT INTO workflow.TIP_DISTRIBUTION (RequestInstanceId, BranchId, ShiftDate, FinalizedAt) VALUES (@Ri, @B, '2099-05-10', SYSUTCDATETIME());
    INSERT INTO workflow.TIP_DISTRIBUTION_LINE (TipDistributionId, EmployeeId, CurrencyCode, Amount) VALUES (SCOPE_IDENTITY(), @E, 'USD', 50);
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @E, @Hr, 'Approved', N'QA3 expense');
    SET @Ri = SCOPE_IDENTITY();
    INSERT INTO workflow.EXPENSE_REIMBURSEMENT (RequestInstanceId, EmployeeId, ExpenseDate, Category, Amount, CurrencyCode) VALUES (@Ri, @E, '2099-05-04', N'Taxi', 80, 'USD');
    INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId) VALUES (@E, @Bonus, 150, 'USD', '2099-05', N'QA3 May bonus', @Hr);
    INSERT INTO payroll.SALARY_ADVANCE (EmployeeId, Amount, CurrencyCode, AdvanceDate, MonthlyDeduction, RemainingAmount, FirstDeductionPeriod, CreatedByUserId)
    VALUES (@E, 600, 'USD', '2099-04-20', 200, 600, '2099-05', @Hr);
    SET @Adv = SCOPE_IDENTITY();
END
GO
/* another person of the same branch, with a basic and a hire date */
CREATE PROCEDURE #qa3_12_person @Name NVARCHAR(150), @Basic DECIMAL(18,2), @E INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @B INT = (SELECT TOP 1 BranchId FROM hr.BRANCH WHERE Name = N'QA3 Edit Branch' ORDER BY BranchId DESC);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), @Name, '2020-01-01');
    SET @E = SCOPE_IDENTITY();
    IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY WHERE EmployeeId = @E) INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E, @B, '2020-01-01');
    IF @Basic > 0
        INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
        VALUES (@E, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), @Basic, 'USD', '2020-01-01');
END
GO
/* a primary run created and generated as of @AsOf */
CREATE PROCEDURE #qa3_12_run @Period CHAR(7), @AsOf DATE, @Run INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Hr INT = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
    DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
    INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = @Period, @CreatedByUserId = @Hr, @Notes = N'QA3 128 edits', @AsOfDate = @AsOf;
    SET @Run = (SELECT PayrollRunId FROM @c);
    EXEC #qa3_12_gen @Run, @AsOf;
END
GO
CREATE PROCEDURE #qa3_12_gen @Run INT, @AsOf DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Hr INT = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
    DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
    INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = @AsOf;
END
GO
/* edits one line, found as the page finds it (SourceType + system code, or the component type), with the figure it reads now */
CREATE PROCEDURE #qa3_12_edit @Run INT, @E INT, @SourceType VARCHAR(20), @Code VARCHAR(30), @Ct INT, @NewAmount DECIMAL(18,2), @By INT, @Edit INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SourceId INT, @Ccy CHAR(3), @Seen DECIMAL(18,2), @Key INT;
    DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
    SELECT TOP 1 @Key = l.ComponentTypeId, @SourceId = l.SourceId, @Ccy = l.CurrencyCode, @Seen = l.Amount
    FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId LEFT JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId
    WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @E AND l.SourceType = @SourceType AND (c.SystemCode = @Code OR l.ComponentTypeId = @Ct)
    ORDER BY l.PayslipLineId;
    INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @Run, @EmployeeId = @E, @SourceType = @SourceType, @SourceId = @SourceId, @ComponentTypeId = @Key,
                        @CurrencyCode = @Ccy, @SeenAmount = @Seen, @NewAmount = @NewAmount, @Reason = N'QA3 edit by hand', @ActedByUserId = @By;
    SET @Edit = (SELECT LineEditId FROM @r);
END
GO
/* one payslip as a line of text: every line in its order (kind:code or name=amount), then the net in USD */
CREATE PROCEDURE #qa3_12_slip @Run INT, @E INT, @Text NVARCHAR(2000) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Text = CONCAT(STRING_AGG(CAST(CONCAT(l.SourceType, ':', ISNULL(c.SystemCode, l.ComponentName), '=', l.Amount) AS NVARCHAR(MAX)), ', ')
                              WITHIN GROUP (ORDER BY l.SortOrder, ISNULL(c.SystemCode, l.ComponentName), l.PayslipLineId),
                          ' | net ', MAX(ps.NetUsd))
    FROM payroll.PAYSLIP ps
    JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
    LEFT JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId
    WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @E;
END
GO
CREATE PROCEDURE #qa3_12_approve @Run INT, @AsOf DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Owner INT = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Owner') = 1 ORDER BY UserId);
    DECLARE @Gen DATETIME2 = (SELECT GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run);
    DECLARE @ap TABLE (PayrollRunId INT, [Status] VARCHAR(12), LockedAt DATETIME2);
    UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review' WHERE PayrollRunId = @Run AND [Status] = 'Draft';     -- what usp_PayrollRun_SendToReview does
    INSERT INTO @ap EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Run, @ActedByUserId = @Owner, @AsOfDate = @AsOf, @ExpectedGeneratedAt = @Gen;
END
GO
/* ======== MAIN. May: the lines as generated, six edits and a line added, D26 on the tax line, a revert, approval ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Jun INT, @x NVARCHAR(2000), @n INT,
        @Tax INT, @TaxEdit INT, @ps INT;
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
DECLARE @m TABLE (PayslipId INT, EmployeeId INT, Basis VARCHAR(12), BasisIsOwn BIT, BasisReason NVARCHAR(400), EditCount INT, WaitingCount INT,
                  NotAppliedCount INT, ChangedCount INT, IsViewerOwn BIT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
SET @Tax = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'INCOME_TAX');

/* 1. base 2100: NSSF 63.00, employer 472.50, tax (2100 - 63) x 12 = 24444 -> 1141.08 / 12 = 95.09; the advance 200 */
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_slip @May, @E, @x OUTPUT;
IF @x <> N'Salary:BASIC=2000.00, Salary:QA3 Transport=100.00, Tip:TIPS=50.00, Expense:EXPENSE=80.00, Adjustment:QA3 Bonus=150.00, Statutory:NSSF_EMPLOYEE=63.00, Statutory:NSSF_EMPLOYER=472.50, Statutory:INCOME_TAX=95.09, Advance:ADVANCE=200.00 | net 2021.91'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E
                  AND l.SourceType = 'Advance' AND l.Note = N'Remaining after this: 400.00')
    BEGIN SET @fails += 1; RAISERROR('12 M1: May as generated: %s', 16, 1, @x); END

/* 3. edits by the lines' keys with the figures just generated, no regenerate in between, and a line added */
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr;
EXEC #qa3_12_edit @May, @E, 'Tip', 'TIPS', NULL, 40, @Hr;
EXEC #qa3_12_edit @May, @E, 'Expense', 'EXPENSE', NULL, 0, @Hr;
EXEC #qa3_12_edit @May, @E, 'Adjustment', NULL, @Bonus, 0, @Hr;
EXEC #qa3_12_edit @May, @E, 'Advance', 'ADVANCE', NULL, 300, @Hr;
EXEC #qa3_12_edit @May, @E, 'Statutory', 'INCOME_TAX', NULL, 100, @Hr, @TaxEdit OUTPUT;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @E, @ComponentTypeId = @Phone, @Amount = 25, @CurrencyCode = 'USD',
                    @Label = N'Phone allowance (May)', @Reason = N'Phone paid by the employee in May', @ActedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@May) WHERE EmployeeId = @E AND Source = 'LineEdits')
   OR (SELECT COUNT(*) FROM payroll.fn_LineEdit_ForRun(@May) WHERE [State] = 'Waiting') <> 7
   OR (SELECT InStatutoryBase FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @May AND IsAdded = 1) <> 0
    BEGIN SET @fails += 1; RAISERROR('12 M3: the saved edits do not read out of date and waiting.', 16, 1); END
EXEC #qa3_12_gen @May, '2099-06-02';
/* base 2300: NSSF 69.00, employer 2300 x 22.5% = 517.50; the typed tax 100.00; net 2200 + 100 + 40 + 25 - 69 - 100 - 300 = 1896.00 */
EXEC #qa3_12_slip @May, @E, @x OUTPUT;
IF @x <> N'Salary:BASIC=2200.00, Salary:QA3 Transport=100.00, Tip:TIPS=40.00, Adjustment:QA3 Bonus=0.00, Manual:QA3 Phone=25.00, Statutory:NSSF_EMPLOYEE=69.00, Statutory:NSSF_EMPLOYER=517.50, Statutory:INCOME_TAX=100.00, Advance:ADVANCE=300.00 | net 1896.00'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E
                  AND l.SourceType = 'Salary' AND l.Amount = 2200 AND l.UnitAmount IS NULL)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E
                  AND l.SourceType = 'Manual' AND l.Note = N'Phone allowance (May)')
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E
                  AND l.SourceType = 'Advance' AND l.Note = N'Remaining after this: 300.00')
    BEGIN SET @fails += 1; RAISERROR('12 M3: May with the edits: %s', 16, 1, @x); END
/* what was computed under each edit, and what each edit was decided against. The tax was edited when it read 95.09; the
   basic edit then moved it to 108.67 ((2300 - 69) x 12 = 26772 -> 1304.04 / 12): D26, the tax edit reads 'Changed' */
SELECT @x = STRING_AGG(CAST(CONCAT(f.SourceType, '=', ISNULL(CONVERT(VARCHAR(20), f.ComputedAmount), '-'), '/', ISNULL(CONVERT(VARCHAR(20), f.ComputedAtEdit), '-'), '/', f.[State]) AS NVARCHAR(MAX)), ', ')
                WITHIN GROUP (ORDER BY f.LineEditId)
FROM payroll.fn_LineEdit_ForRun(@May) f;
IF @x <> N'Salary=2000.00/2000.00/Applied, Tip=50.00/50.00/Applied, Expense=80.00/80.00/Applied, Adjustment=150.00/150.00/Applied, Advance=200.00/200.00/Applied, Statutory=108.67/95.09/Changed, Manual=-/-/Applied'
    BEGIN SET @fails += 1; RAISERROR('12 M3: computed / decided against / state: %s', 16, 1, @x); END
/* HR keeps the tax edit: the same amount saved again with a reason confirms it against today's figure */
EXEC #qa3_12_edit @May, @E, 'Statutory', 'INCOME_TAX', NULL, 100, @Hr;
IF (SELECT TOP 1 [Action] FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @May ORDER BY EditLogId DESC) <> 'Confirmed'
   OR (SELECT ComputedAtEdit FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @TaxEdit) <> 108.67
    BEGIN SET @fails += 1; RAISERROR('12 M3: keeping the tax edit did not confirm it against 108.67.', 16, 1); END
EXEC #qa3_12_gen @May, '2099-06-02';
IF EXISTS (SELECT 1 FROM payroll.fn_LineEdit_ForRun(@May) WHERE [State] <> 'Applied')
    BEGIN SET @fails += 1; RAISERROR('12 M3: an edit is not applied after the tax edit was kept.', 16, 1); END

/* 4. the tax edit taken back: 108.67, net 1887.33; six edits, none to confirm; nine rows in the record */
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_LineEdit_Revert @LineEditId = @TaxEdit, @Reason = N'The office recomputes it', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @E, @x OUTPUT;
IF @x NOT LIKE N'%Statutory:INCOME_TAX=108.67, Advance:ADVANCE=300.00 | net 1887.33'
    BEGIN SET @fails += 1; RAISERROR('12 M4: after the tax edit was taken back: %s', 16, 1, @x); END
INSERT INTO @m EXEC payroll.usp_LineEdit_GetMarks @PayrollRunId = @May, @ViewerUserId = @Hr;
IF (SELECT CONCAT(EditCount, '/', NotAppliedCount, '/', ChangedCount, '/', WaitingCount) FROM @m WHERE EmployeeId = @E) <> '6/0/0/0'
   OR (SELECT COUNT(*) FROM payroll.fn_LineEdit_ForRun(@May)) <> 6
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @May) <> 9
    BEGIN SET @fails += 1; RAISERROR('12 M4: the marks, the edits or the record do not count six edits and nine changes.', 16, 1); END

/* 5. approved with the generation shown: the advance goes down by 300 exactly, the expense waits for the next run, the
   adjustment is consumed by its 0.00 line */
EXEC #qa3_12_approve @May, '2099-06-02';
SET @ps = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @E);
IF (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @May) <> 'Approved'
   OR (SELECT CONCAT(RemainingAmount, '/', IsSettled) FROM payroll.SALARY_ADVANCE WHERE SalaryAdvanceId = @Adv) <> '300.00/0'
   OR EXISTS (SELECT 1 FROM workflow.EXPENSE_REIMBURSEMENT WHERE EmployeeId = @E AND ReimbursedInPayrollAt IS NOT NULL)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_ADJUSTMENT WHERE EmployeeId = @E AND ComponentTypeId = @Bonus AND AppliedToPayslipId = @ps)
    BEGIN SET @fails += 1; RAISERROR('12 M5: approval did not settle the records as the edits said.', 16, 1); END

/* 7. the figures sent to SIS (script 127): earnings 2200 + 100 + 25 + 0.00 = 2325.00, employer 517.50, total 2842.50; not
   counted: tips 40.00, withheld 69.00 + 108.67 = 177.67, advances 300.00 */
IF OBJECT_ID('payroll.usp_SisPosting_Costs') IS NOT NULL
BEGIN
    DECLARE @sis TABLE (BranchId INT, BranchName NVARCHAR(200), EmployeeCount INT, EarningsUsd DECIMAL(18,2), DeductionsUsd DECIMAL(18,2), EmployerCostUsd DECIMAL(18,2),
                        TotalUsd DECIMAL(18,2), TipsUsd DECIMAL(18,2), RefundsUsd DECIMAL(18,2), WithheldUsd DECIMAL(18,2), AdvancesUsd DECIMAL(18,2));
    INSERT INTO @sis EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @May, @Part = 'branches';
    SET @x = (SELECT CONCAT(EarningsUsd, '/', DeductionsUsd, '/', EmployerCostUsd, '/', TotalUsd, '/', TipsUsd, '/', WithheldUsd, '/', AdvancesUsd) FROM @sis WHERE BranchId = @B);
    IF @x <> N'2325.00/0.00/517.50/2842.50/40.00/177.67/300.00'
        BEGIN SET @fails += 1; RAISERROR('12 M7: the figures for SIS are not the edited ones: %s', 16, 1, @x); END
END

/* 6. June: the expense comes back in full, the adjustment is gone, the advance takes its 200 (100 left) */
EXEC #qa3_12_run '2099-06', '2099-07-02', @Jun OUTPUT;
EXEC #qa3_12_slip @Jun, @E, @x OUTPUT;
IF @x NOT LIKE N'%Expense:EXPENSE=80.00,%' OR @x LIKE N'%Adjustment:%'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @Jun AND ps.EmployeeId = @E
                  AND l.SourceType = 'Advance' AND l.Amount = 200 AND l.Note = N'Remaining after this: 100.00')
    BEGIN SET @fails += 1; RAISERROR('12 M6: June after the edited May: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: the main block failed.', 16, 1);
GO

/* ======== P2. the refusals (each with its sentence) ======== */
DECLARE @fails INT = 0, @E INT, @E2 INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2048), @n INT,
        @Nssf INT, @Tips INT, @Basic INT, @NoPerm INT, @SalaryId INT, @ok INT = 0;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Self', 1500, @E2 OUTPUT;
SELECT @Nssf = MAX(CASE WHEN SystemCode = 'NSSF_EMPLOYEE' THEN ComponentTypeId END), @Tips = MAX(CASE WHEN SystemCode = 'TIPS' THEN ComponentTypeId END),
       @Basic = MAX(CASE WHEN SystemCode = 'BASIC' THEN ComponentTypeId END) FROM hr.COMPONENT_TYPE;
SET @NoPerm = (SELECT TOP 1 UserId FROM security.[USER] u WHERE security.fn_UserHasPermission(u.UserId, 'PAYROLL_LINE_EDIT') = 0 ORDER BY UserId);
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';                      -- NSSF now 69.00
/* HR's own account is pointed at E2 (rolled back) */
UPDATE hr.EMPLOYEE SET UserId = NULL WHERE UserId = @Hr;
UPDATE hr.EMPLOYEE SET UserId = @Hr WHERE EmployeeId = @E2;
SET @SalaryId = (SELECT SalaryComponentId FROM hr.SALARY_COMPONENT WHERE EmployeeId = @E2);
/* LAST: the refusals given before a transaction is opened (they can follow one another) */
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Statutory', @SourceId = NULL, @ComponentTypeId = @Nssf, @CurrencyCode = 'USD',
                @SeenAmount = 69, @NewAmount = 60, @Reason = N'   ', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Give a reason: the Owner reads it before approving.' SET @ok += 1; ELSE RAISERROR('12 P2: blank reason: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Statutory', @SourceId = NULL, @ComponentTypeId = @Nssf, @CurrencyCode = 'USD',
                @SeenAmount = 69, @NewAmount = -5, @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'The amount cannot be negative. Type 0 to remove the line.' SET @ok += 1; ELSE RAISERROR('12 P2: -5: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Statutory', @SourceId = NULL, @ComponentTypeId = @Nssf, @CurrencyCode = 'USD',
                @SeenAmount = 69, @NewAmount = 60, @Reason = N'r', @ActedByUserId = @NoPerm; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'You may not edit payslip lines.' SET @ok += 1; ELSE RAISERROR('12 P2: no permission: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @E, @ComponentTypeId = @Tips, @Amount = 10, @CurrencyCode = 'USD', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'Tips is paid from its own record%' SET @ok += 1; ELSE RAISERROR('12 P2: add tips: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @E, @ComponentTypeId = @Phone, @Amount = 10, @CurrencyCode = 'EUR', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'An added line is in USD or LBP.' SET @ok += 1; ELSE RAISERROR('12 P2: EUR: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @E, @ComponentTypeId = @Nssf, @Amount = 10, @CurrencyCode = 'USD', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'This payslip already has a NSSF Employee Share line. Edit that line instead.' SET @ok += 1; ELSE RAISERROR('12 P2: NSSF twice: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E2, @SourceType = 'Salary', @SourceId = @SalaryId, @ComponentTypeId = @Basic, @CurrencyCode = 'USD',
                @SeenAmount = 1500, @NewAmount = 1600, @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.' SET @ok += 1; ELSE RAISERROR('12 P2: self: %s', 10, 1, @x) WITH NOWAIT;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @May, @EmployeeId = @E2, @Basis = 'Full', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.' SET @ok += 1; ELSE RAISERROR('12 P2: own basis: %s', 10, 1, @x) WITH NOWAIT;
IF @ok <> 8 BEGIN SET @x = CAST(@ok AS NVARCHAR(10)); SET @fails += 1; RAISERROR('12 P2: %s of the 8 refusals gave their sentence.', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block P2 failed.', 16, 1);
GO

/* ======== P2b. a save with a figure the line no longer reads (refused under the run's lock: its ROLLBACK ends the caller's
            transaction too, so it is alone in its block) ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2048), @Nssf INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
SET @Nssf = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'NSSF_EMPLOYEE');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';                      -- NSSF now 69.00
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Statutory', @SourceId = NULL, @ComponentTypeId = @Nssf, @CurrencyCode = 'USD',
                @SeenAmount = 63, @NewAmount = 60, @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'This line now reads 69.00 (the run was regenerated after you opened it). Open the payslip again.'
    BEGIN SET @fails += 1; RAISERROR('12 P2b: a save with the figure read before the regenerate was not refused (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block P2b failed.', 16, 1);
GO

/* ======== C1. D26: a raise recorded after the basic was edited - 'Changed', kept, then approved ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000), @Edit INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr, @Edit OUTPUT;
EXEC #qa3_12_gen @May, '2099-06-02';
/* the raise: a second BASIC row of 2400 from the 16th, the first never closed - the first is computed 2000 x 15/31 = 967.74
   (and stays at the 2200 typed), the second adds 2400 x 16/31 = 1238.71 */
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
VALUES (@E, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), 2400, 'USD', '2099-05-16');
EXEC #qa3_12_gen @May, '2099-06-02';
SELECT @x = CONCAT(STRING_AGG(CAST(l.Amount AS NVARCHAR(MAX)), '+') WITHIN GROUP (ORDER BY l.SourceId), ' ', MAX(f.[State]), ' ', MAX(f.ComputedAtEdit), '->', MAX(f.ComputedAmount))
FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId AND c.SystemCode = 'BASIC'
CROSS JOIN payroll.fn_LineEdit_ForRun(@May) f
WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E AND f.LineEditId = @Edit;
IF @x <> N'2200.00+1238.71 Changed 2000.00->967.74'
    BEGIN SET @fails += 1; RAISERROR('12 C1: the edited basic after the raise: %s', 16, 1, @x); END
/* kept: saved again at 2200 with a reason - confirmed against 967.74; after the regenerate it is applied and Approve passes */
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr;
IF (SELECT TOP 1 [Action] FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @May ORDER BY EditLogId DESC) <> 'Confirmed'
   OR (SELECT ComputedAtEdit FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @Edit) <> 967.74
    BEGIN SET @fails += 1; RAISERROR('12 C1: keeping the edit did not confirm it against 967.74.', 16, 1); END
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_approve @May, '2099-06-02';
IF (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> 'Applied' OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @May) <> 'Approved'
    BEGIN SET @fails += 1; RAISERROR('12 C1: the kept edit did not let the run be approved.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C1 failed.', 16, 1);
GO

/* ======== C1b. ... and while it reads 'Changed', Approve refuses, naming the person and the line ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2048), @Gen DATETIME2;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2200, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
VALUES (@E, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), 2400, 'USD', '2099-05-16');
EXEC #qa3_12_gen @May, '2099-06-02';
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review' WHERE PayrollRunId = @May;
SET @Gen = (SELECT GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @May);
BEGIN TRY EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @May, @ActedByUserId = @Owner, @AsOfDate = '2099-06-02', @ExpectedGeneratedAt = @Gen; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'1 edited line(s) were computed differently after they were edited (QA3 Edited: Basic Salary). HR keeps each edit (saves it again) or takes it back, then approve.'
    BEGIN SET @fails += 1; RAISERROR('12 C1b: Approve did not refuse the edit to confirm (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C1b failed.', 16, 1);
GO

/* ======== C2. the cap: an edited deduction stays as typed, a deduction after it is still cut ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000), @C INT, @Unpaid INT, @RT INT, @WD INT, @Ri INT,
        @EditExit INT, @Ct INT, @Seen DECIMAL(18,2), @LeaveA INT;
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Cap', 2600, @C OUTPUT;
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'QA3 Cap Unpaid', 0); SET @Unpaid = SCOPE_IDENTITY();
/* leave A: 1-10 May (10 x 100 = 1000), leave B: 11-25 May (1500), exit permissions beyond the balance: 2 days (200) -> 2700 */
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @C, @Hr, 'Approved', N'QA3 cap A');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
VALUES (@Ri, @C, @Unpaid, '2099-05-01', '2099-05-10', 10, 10, '2099-05-10', 0);
SET @LeaveA = SCOPE_IDENTITY();
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @C, @Hr, 'Approved', N'QA3 cap B');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
VALUES (@Ri, @C, @Unpaid, '2099-05-11', '2099-05-25', 15, 15, '2099-05-25', 0);
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, ExitUnpaidDays, [Source])
VALUES (@C, '2099-05-27', 'Present', 1, 480, 480, 2, 'Manual');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
/* the exit line is capped at 100 (2600 - 2500): an edit of a capped line does not know what was computed under it */
SELECT @Ct = l.ComponentTypeId, @Seen = l.Amount FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @C AND l.SourceType = 'ExitPermission' AND l.Note LIKE N'% - capped:%';
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @C, @SourceType = 'ExitPermission', @SourceId = NULL, @ComponentTypeId = @Ct,
                    @CurrencyCode = 'USD', @SeenAmount = @Seen, @NewAmount = 150, @Reason = N'QA3 edit by hand', @ActedByUserId = @Hr;
SET @EditExit = (SELECT LineEditId FROM @r);
IF @Seen <> 100 OR (SELECT ComputedAtEdit FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @EditExit) IS NOT NULL
    BEGIN SET @fails += 1; RAISERROR('12 C2: the capped exit line did not read 100.00, or its edit claims a computed figure.', 16, 1); END
EXEC #qa3_12_gen @May, '2099-06-02';
IF (SELECT CONCAT(ComputedAtEdit, '/', ComputedAmount) FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @EditExit) <> '200.00/200.00'
    BEGIN SET @fails += 1; RAISERROR('12 C2: the regenerate did not record the uncapped 200.00 under the exit edit.', 16, 1); END
/* leave A raised to 1200: it stays as typed (no cap note); leave B after it is cut to 2600 - 1200 = 1400; the exit edit stays 150 */
SELECT @Ct = l.ComponentTypeId, @Seen = l.Amount FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @C AND l.SourceType = 'Leave' AND l.SourceId = @LeaveA;
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @C, @SourceType = 'Leave', @SourceId = @LeaveA, @ComponentTypeId = @Ct,
                    @CurrencyCode = 'USD', @SeenAmount = @Seen, @NewAmount = 1200, @Reason = N'QA3 edit by hand', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
SELECT @x = STRING_AGG(CAST(CONCAT(l.SourceType, '=', l.Amount, IIF(l.Note LIKE N'% - capped:%', ' capped', '')) AS NVARCHAR(MAX)), ', ') WITHIN GROUP (ORDER BY l.SortOrder, l.PayslipLineId)
FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @C AND l.Category = 'Deduction';
IF @x <> N'Leave=1200.00, Leave=1400.00 capped, ExitPermission=150.00'
    BEGIN SET @fails += 1; RAISERROR('12 C2: the deductions under the cap: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C2 failed.', 16, 1);
GO

/* ======== C3. overtime and the statutory lines: an edited overtime moves the base; an edited NSSF flows into the tax; an edited
            employer share moves the employer cost only ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000), @O INT, @RT INT, @WD INT, @Ri INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Overtime', 1300, @O OUTPUT;
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @O, @Hr, 'Approved', N'QA3 overtime');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.OVERTIME_REQUEST (RequestInstanceId, EmployeeId, WorkDate, RequestedMinutes, ApprovedMinutes, RateMultiplier) VALUES (@Ri, @O, '2099-05-06', 120, 120, 1.5);
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, OvertimeMinutes, [Source])
VALUES (@O, '2099-05-06', 'Present', 1, 600, 720, 120, 'Manual');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
/* overtime 1300 / 26 / 10 h x 2 h x 1.5 = 15.00, edited to 30.00: base 1330, NSSF 39.90, employer 299.25, tax (1330 - 39.90) x 12 =
   15481.20 -> 513.68 / 12 = 42.81 */
EXEC #qa3_12_edit @May, @O, 'Overtime', 'OVERTIME', NULL, 30, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @O, @x OUTPUT;
IF @x <> N'Salary:BASIC=1300.00, Overtime:OVERTIME=30.00, Statutory:NSSF_EMPLOYEE=39.90, Statutory:NSSF_EMPLOYER=299.25, Statutory:INCOME_TAX=42.81 | net 1247.29'
    BEGIN SET @fails += 1; RAISERROR('12 C3: the edited overtime: %s', 16, 1, @x); END
/* NSSF employee 50.00: tax (1330 - 50) x 12 = 15360 -> 505.20 / 12 = 42.10; employer 400.00: the employer cost only */
EXEC #qa3_12_edit @May, @O, 'Statutory', 'NSSF_EMPLOYEE', NULL, 50, @Hr;
EXEC #qa3_12_edit @May, @O, 'Statutory', 'NSSF_EMPLOYER', NULL, 400, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @O, @x OUTPUT;
IF @x <> N'Salary:BASIC=1300.00, Overtime:OVERTIME=30.00, Statutory:NSSF_EMPLOYEE=50.00, Statutory:NSSF_EMPLOYER=400.00, Statutory:INCOME_TAX=42.10 | net 1237.90'
   OR (SELECT EmployerCostUsd FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @O) <> 400.00
    BEGIN SET @fails += 1; RAISERROR('12 C3: the edited NSSF shares: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C3 failed.', 16, 1);
GO

/* ======== C4. lines added by hand: LBP at the run's rate, one in the NSSF base; and a refusal when LBP has no rate ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2048), @A INT;
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Added', 2000, @A OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @A, @ComponentTypeId = @Phone, @Amount = 900000, @CurrencyCode = 'LBP',
                    @Reason = N'Phone in LBP', @ActedByUserId = @Hr;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @A, @ComponentTypeId = @Bonus, @Amount = 100, @CurrencyCode = 'USD',
                    @InStatutoryBase = 1, @Label = N'Extra hours (flat)', @Reason = N'Counts as wage', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
/* base 2100: NSSF 63.00, employer 472.50, tax 95.09; net 1941.91 USD + 900,000 LBP (10.00 at 90,000) = comparable 1951.91 */
EXEC #qa3_12_slip @May, @A, @x OUTPUT;
IF @x <> N'Salary:BASIC=2000.00, Manual:QA3 Bonus=100.00, Manual:QA3 Phone=900000.00, Statutory:NSSF_EMPLOYEE=63.00, Statutory:NSSF_EMPLOYER=472.50, Statutory:INCOME_TAX=95.09 | net 1941.91'
   OR (SELECT CONCAT(GrossLbp, '/', NetLbp, '/', NetPrimary) FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @A) <> '900000.00/900000.00/1951.91'
    BEGIN SET @fails += 1; RAISERROR('12 C4: the lines added by hand: %s', 16, 1, @x); END
/* LAST: without a rate for LBP the run is refused (the generator rolls back - the caller's transaction too - so it is not
   captured with INSERT ... EXEC, trap 14) */
DELETE FROM core.EXCHANGE_RATE WHERE RateType = 'QA3' AND (FromCurrency = 'LBP' OR ToCurrency = 'LBP');
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @May, @ActedByUserId = @Hr, @AsOfDate = '2099-06-02'; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'No LBP rate of type QA3 is on file for 2099-05%'
    BEGIN SET @fails += 1; RAISERROR('12 C4: an LBP line without a rate was not refused (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C4 failed.', 16, 1);
GO

/* ======== C5. a basic edited to 0 keeps its 0.00 line: no "no basic salary" warning, the unpaid deductions cut to 0 ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000), @Z INT, @Unpaid INT, @RT INT, @WD INT, @Ri INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Zero', 2600, @Z OUTPUT;
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'QA3 Zero Unpaid', 0); SET @Unpaid = SCOPE_IDENTITY();
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @Z, @Hr, 'Approved', N'QA3 zero');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
VALUES (@Ri, @Z, @Unpaid, '2099-05-10', '2099-05-11', 2, 2, '2099-05-11', 0);
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @Z, 'Salary', 'BASIC', NULL, 0, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @Z, @x OUTPUT;
IF @x <> N'Salary:BASIC=0.00, Leave:UNPAID_LEAVE=0.00 | net 0.00'
   OR (SELECT ISNULL(Notes, N'') FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @Z) LIKE N'%NO BASIC SALARY ON FILE%'
    BEGIN SET @fails += 1; RAISERROR('12 C5: the basic at 0: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C5 failed.', 16, 1);
GO

/* ======== C6. advances: an instalment skipped (the next one still capped at the net), an instalment above what is still owed ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000), @V INT, @A1 INT, @A2 INT, @Edit INT,
        @AdvCt INT = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'ADVANCE');
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Advances', 1000, @V OUTPUT;
INSERT INTO payroll.SALARY_ADVANCE (EmployeeId, Amount, CurrencyCode, AdvanceDate, MonthlyDeduction, RemainingAmount, FirstDeductionPeriod, CreatedByUserId)
VALUES (@V, 1000, 'USD', '2099-04-20', 400, 1000, '2099-05', @Hr);
SET @A1 = SCOPE_IDENTITY();
INSERT INTO payroll.SALARY_ADVANCE (EmployeeId, Amount, CurrencyCode, AdvanceDate, MonthlyDeduction, RemainingAmount, FirstDeductionPeriod, CreatedByUserId)
VALUES (@V, 1000, 'USD', '2099-04-21', 1000, 1000, '2099-05', @Hr);
SET @A2 = SCOPE_IDENTITY();
/* base 1000: NSSF 30.00, tax (1000 - 30) x 12 = 11640 -> 345.60 / 12 = 28.80; 941.20 before advances: 400 + 541.20 (capped) */
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_slip @May, @V, @x OUTPUT;
IF @x <> N'Salary:BASIC=1000.00, Statutory:NSSF_EMPLOYEE=30.00, Statutory:NSSF_EMPLOYER=225.00, Statutory:INCOME_TAX=28.80, Advance:ADVANCE=400.00, Advance:ADVANCE=541.20 | net 0.00'
    BEGIN SET @fails += 1; RAISERROR('12 C6: two advances as generated: %s', 16, 1, @x); END
/* the first instalment skipped (0): no line; the second is still capped at the net, 941.20 */
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @V, @SourceType = 'Advance', @SourceId = @A1,
                    @ComponentTypeId = @AdvCt, @CurrencyCode = 'USD',
                    @SeenAmount = 400, @NewAmount = 0, @Reason = N'Skip this month', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @V, @x OUTPUT;
IF @x NOT LIKE N'%Statutory:INCOME_TAX=28.80, Advance:ADVANCE=941.20 | net 0.00'
    BEGIN SET @fails += 1; RAISERROR('12 C6: the first instalment skipped: %s', 16, 1, @x); END
/* the second edited to 300 (700 left); then only 250 is owed: the 300 is still deducted (the owner's rule), and the note says
   how far above it goes; the computed instalment moved (1000 -> 250): the edit reads 'Changed' */
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @V, @SourceType = 'Advance', @SourceId = @A2,
                    @ComponentTypeId = @AdvCt, @CurrencyCode = 'USD',
                    @SeenAmount = 941.20, @NewAmount = 300, @Reason = N'Spread it', @ActedByUserId = @Hr;
SET @Edit = (SELECT LineEditId FROM @r);
EXEC #qa3_12_gen @May, '2099-06-02';
IF NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @V
               AND l.SourceType = 'Advance' AND l.SourceId = @A2 AND l.Amount = 300 AND l.Note = N'Remaining after this: 700.00')
    BEGIN SET @fails += 1; RAISERROR('12 C6: the second instalment edited to 300 is not 300 with 700 left.', 16, 1); END
UPDATE payroll.SALARY_ADVANCE SET RemainingAmount = 250 WHERE SalaryAdvanceId = @A2;
EXEC #qa3_12_gen @May, '2099-06-02';
IF NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @V
               AND l.SourceType = 'Advance' AND l.SourceId = @A2 AND l.Amount = 300
               AND l.Note = N'Remaining after this: 0.00 (50.00 more than was still owed on the advance)')
   OR (SELECT CONCAT([State], ' ', ComputedAtEdit, '->', ComputedAmount, ' limit ', SourceLimit) FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> N'Changed 1000.00->250.00 limit 250.00'
    BEGIN SET @fails += 1; RAISERROR('12 C6: the instalment above what is still owed is not deducted as edited, or its edit does not read Changed.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C6 failed.', 16, 1);
GO

/* ======== C7a. a settlement whose indemnity and unused leave are set to 0: two 0.00 lines; approval stamps the separation (waived)
             and closes the leave balance; June pays nothing more ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @Apr INT, @May INT, @Jun INT, @x NVARCHAR(2000), @S INT, @Ri INT,
        @RT INT, @WD INT, @Annual INT, @ps INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Leaver', 1300, @S OUTPUT;
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
SET @Annual = (SELECT TOP 1 lt.LeaveTypeId FROM hr.LEAVE_TYPE lt WHERE lt.IsPaid = 1 AND EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER t WHERE t.LeaveTypeId = lt.LeaveTypeId) ORDER BY lt.LeaveTypeId);
INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType, Days, EffectiveDate, Note) VALUES (@S, @Annual, '2099-01', 'Adjustment', 4, '2099-01-01', N'QA3 opening');
EXEC #qa3_12_run '2099-04', '2099-05-02', @Apr OUTPUT;
EXEC #qa3_12_approve @Apr, '2099-05-02';
UPDATE hr.EMPLOYEE SET TerminationDate = '2099-04-25' WHERE EmployeeId = @S;
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @S, @Hr, 'Approved', N'QA3 separation');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.SEPARATION (RequestInstanceId, EmployeeId, SeparationType, LastWorkingDate, CurrencyCode, ServiceYears, UnusedLeaveDays, UnusedLeaveAmount, IndemnityAmount, PreparedAt)
VALUES (@Ri, @S, 'Resignation', '2099-04-25', 'USD', 5.3, 4, 200, 4000, SYSUTCDATETIME());
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @S, 'Separation', 'INDEMNITY', NULL, 0, @Hr;
EXEC #qa3_12_edit @May, @S, 'Separation', 'UNUSED_LEAVE', NULL, 0, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @S, @x OUTPUT;
IF @x <> N'Separation:INDEMNITY=0.00, Separation:UNUSED_LEAVE=0.00 | net 0.00'
    BEGIN SET @fails += 1; RAISERROR('12 C7a: the settlement set to 0: %s', 16, 1, @x); END
EXEC #qa3_12_approve @May, '2099-06-02';
SET @ps = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @S);
IF NOT EXISTS (SELECT 1 FROM workflow.SEPARATION WHERE RequestInstanceId = @Ri AND PaidInPayslipId = @ps)
   OR NOT EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER WHERE EmployeeId = @S AND SourceType = 'TerminationPayout' AND SourceRef = @ps AND Days = -4)
   OR (SELECT SUM(Days) FROM hr.LEAVE_LEDGER WHERE EmployeeId = @S) <> 0
    BEGIN SET @fails += 1; RAISERROR('12 C7a: approval did not stamp the separation or close the leave balance.', 16, 1); END
EXEC #qa3_12_run '2099-06', '2099-07-02', @Jun OUTPUT;
IF EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Jun AND EmployeeId = @S)
    BEGIN SET @fails += 1; RAISERROR('12 C7a: June pays the waived settlement.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C7a failed.', 16, 1);
GO

/* ======== C7b. a leave payout set to 0 is removed and settles nothing: the next primary pays it ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @Apr INT, @May INT, @x NVARCHAR(2000), @L INT, @Annual INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Payout', 2600, @L OUTPUT;
UPDATE hr.EMPLOYEE SET TerminationDate = '2099-04-30' WHERE EmployeeId = @L;
SET @Annual = (SELECT TOP 1 lt.LeaveTypeId FROM hr.LEAVE_TYPE lt WHERE lt.IsPaid = 1 AND EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER t WHERE t.LeaveTypeId = lt.LeaveTypeId) ORDER BY lt.LeaveTypeId);
INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType, Days, EffectiveDate, Note) VALUES (@L, @Annual, '2099-01', 'Adjustment', 6, '2099-01-01', N'QA3 opening');
EXEC #qa3_12_run '2099-04', '2099-05-02', @Apr OUTPUT;
EXEC #qa3_12_slip @Apr, @L, @x OUTPUT;
IF @x NOT LIKE N'%LeavePayout:LEAVE_PAYOUT=600.00%' BEGIN SET @fails += 1; RAISERROR('12 C7b: April does not pay the 6 days: %s', 16, 1, @x); END
EXEC #qa3_12_edit @Apr, @L, 'LeavePayout', 'LEAVE_PAYOUT', NULL, 0, @Hr;
EXEC #qa3_12_gen @Apr, '2099-05-02';
EXEC #qa3_12_approve @Apr, '2099-05-02';
EXEC #qa3_12_slip @Apr, @L, @x OUTPUT;
IF @x LIKE N'%LeavePayout%' OR EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER WHERE EmployeeId = @L AND SourceType = 'TerminationPayout')
    BEGIN SET @fails += 1; RAISERROR('12 C7b: the payout set to 0 left a line or settled the balance: %s', 16, 1, @x); END
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_slip @May, @L, @x OUTPUT;
IF @x <> N'LeavePayout:LEAVE_PAYOUT=600.00 | net 600.00'
    BEGIN SET @fails += 1; RAISERROR('12 C7b: May does not pay the payout left over: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C7b failed.', 16, 1);
GO

/* ======== C8. a person set to "No salary, attendance or roster" after an edit: no payslip, the edit reads Exempt, approval passes ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @P INT, @Edit INT;
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Exempt', 1000, @P OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @P, 'Salary', 'BASIC', NULL, 900, @Hr, @Edit OUTPUT;
DECLARE @ex TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT, PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
INSERT INTO @ex EXEC hr.usp_Employee_SetExempt @EmployeeId = @P, @IsExempt = 1, @CallerUserId = @Owner, @Note = N'QA3 owner';
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_approve @May, '2099-06-02';
IF EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @May AND EmployeeId = @P)
   OR (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> 'Exempt'
   OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @May) <> 'Approved'
    BEGIN SET @fails += 1; RAISERROR('12 C8: the exempt person''s edit was applied, did not read Exempt, or stopped the approval.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C8 failed.', 16, 1);
GO

/* ======== C9a. a supplemental run, generated the API's way (production's generator, 124's clean-up, 128's edits in one
             transaction): its adjustment set to 0 and a line added; approved, the adjustment is consumed by it ======== */
CREATE PROCEDURE #qa3_12_supp @Run INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Hr INT = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
    DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
    DECLARE @d TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT, PayslipsRemoved INT);
    DECLARE @a TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT, EditsApplied INT);
    INSERT INTO @g EXEC payroll.usp_PayrollRun_GenerateSupplemental @PayrollRunId = @Run, @ActedByUserId = @Hr;
    INSERT INTO @d EXEC payroll.usp_PayrollRun_DropExemptPayslips @PayrollRunId = @Run, @ActedByUserId = @Hr;
    INSERT INTO @a EXEC payroll.usp_LineEdit_ApplySupplemental @PayrollRunId = @Run, @ActedByUserId = @Hr;
END
GO
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Sup INT, @x NVARCHAR(2000), @Adj INT, @ps INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_approve @May, '2099-06-02';
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId) VALUES (@E, @Bonus, 150, 'USD', '2099-05', N'QA3 late bonus', @Hr);
SET @Adj = SCOPE_IDENTITY();
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-05', @CreatedByUserId = @Hr, @RunType = 'Supplemental', @AsOfDate = '2099-06-03';
SET @Sup = (SELECT PayrollRunId FROM @c);
EXEC #qa3_12_supp @Sup;
EXEC #qa3_12_slip @Sup, @E, @x OUTPUT;
IF @x <> N'Adjustment:QA3 Bonus=150.00 | net 150.00' BEGIN SET @fails += 1; RAISERROR('12 C9a: the supplemental as generated: %s', 16, 1, @x); END
EXEC #qa3_12_edit @Sup, @E, 'Adjustment', NULL, @Bonus, 0, @Hr;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @Sup, @EmployeeId = @E, @ComponentTypeId = @Phone, @Amount = 25, @CurrencyCode = 'USD', @Reason = N'Phone', @ActedByUserId = @Hr;
EXEC #qa3_12_supp @Sup;
EXEC #qa3_12_slip @Sup, @E, @x OUTPUT;
IF @x <> N'Adjustment:QA3 Bonus=0.00, Manual:QA3 Phone=25.00 | net 25.00'
   OR (SELECT CONCAT(GrossUsd, '/', NetUsd, '/', NetPrimary, '/', ISNULL(Notes, N'-')) FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @E) <> N'25.00/25.00/25.00/-'
   OR EXISTS (SELECT 1 FROM payroll.fn_LineEdit_ForRun(@Sup) WHERE [State] <> 'Applied')
   OR (SELECT InStatutoryBase FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @Sup AND IsAdded = 1) <> 0
    BEGIN SET @fails += 1; RAISERROR('12 C9a: the supplemental with its edits: %s', 16, 1, @x); END
EXEC #qa3_12_approve @Sup, '2099-06-03';
SET @ps = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @E);
IF (SELECT AppliedToPayslipId FROM payroll.PAYROLL_ADJUSTMENT WHERE PayrollAdjustmentId = @Adj) <> @ps
    BEGIN SET @fails += 1; RAISERROR('12 C9a: the adjustment set to 0 was not consumed by the supplemental payslip.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C9a failed.', 16, 1);
GO

/* ======== C9b. a supplemental run has no pay basis and computes no NSSF ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Sup INT, @x NVARCHAR(2048), @y NVARCHAR(2048), @Nssf INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
SET @Nssf = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'NSSF_EMPLOYEE');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_approve @May, '2099-06-02';
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId) VALUES (@E, @Bonus, 150, 'USD', '2099-05', N'QA3 late bonus', @Hr);
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-05', @CreatedByUserId = @Hr, @RunType = 'Supplemental', @AsOfDate = '2099-06-03';
SET @Sup = (SELECT PayrollRunId FROM @c);
EXEC #qa3_12_supp @Sup;
BEGIN TRY EXEC payroll.usp_PayBasis_SetRun @PayrollRunId = @Sup, @PayBasis = 'Full', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @Sup, @EmployeeId = @E, @ComponentTypeId = @Nssf, @Amount = 10, @CurrencyCode = 'USD', @Reason = N'r', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @y = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'A supplemental run pays signed adjustments only; it has no pay basis.'
    BEGIN SET @fails += 1; RAISERROR('12 C9b: a pay basis on a supplemental run was not refused (%s).', 16, 1, @x); END
IF @y IS NULL OR @y <> N'A supplemental run computes no NSSF or income tax.'
    BEGIN SET @fails += 1; RAISERROR('12 C9b: an NSSF line on a supplemental run was not refused (%s).', 16, 1, @y); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C9b failed.', 16, 1);
GO

/* the cost of a run for SIS (script 127's procedure, as script 128 redefines it), one branch as a line of text:
   earnings/deductions/employer/total/tips/refunds/withheld/advances */
CREATE PROCEDURE #qa3_12_sis @Run INT, @B INT, @Text NVARCHAR(400) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sis TABLE (BranchId INT, BranchName NVARCHAR(200), EmployeeCount INT, EarningsUsd DECIMAL(18,2), DeductionsUsd DECIMAL(18,2), EmployerCostUsd DECIMAL(18,2),
                        TotalUsd DECIMAL(18,2), TipsUsd DECIMAL(18,2), RefundsUsd DECIMAL(18,2), WithheldUsd DECIMAL(18,2), AdvancesUsd DECIMAL(18,2));
    INSERT INTO @sis EXEC payroll.usp_SisPosting_Costs @PayrollRunId = @Run, @Part = 'branches';
    SET @Text = (SELECT CONCAT(EarningsUsd, '/', DeductionsUsd, '/', EmployerCostUsd, '/', TotalUsd, '/', TipsUsd, '/', RefundsUsd, '/', WithheldUsd, '/', AdvancesUsd)
                 FROM @sis WHERE BranchId = @B);
END
GO
/* ======== C10. the owner's rule: no upper limit - a tip above what was distributed, an expense above what was approved, an
             instalment above what is still owed are paid as edited; approval repays the advance to 0 and no further, keeps
             each record's figure as it stood, and the cost sent to SIS counts the parts above the records ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @x NVARCHAR(2000);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Tip', 'TIPS', NULL, 60, @Hr;
EXEC #qa3_12_edit @May, @E, 'Expense', 'EXPENSE', NULL, 100, @Hr;
EXEC #qa3_12_edit @May, @E, 'Advance', 'ADVANCE', NULL, 700, @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
/* net 2000 + 100 + 60 + 100 + 150 - 63 - 95.09 - 700 = 1551.91 */
EXEC #qa3_12_slip @May, @E, @x OUTPUT;
IF @x <> N'Salary:BASIC=2000.00, Salary:QA3 Transport=100.00, Tip:TIPS=60.00, Expense:EXPENSE=100.00, Adjustment:QA3 Bonus=150.00, Statutory:NSSF_EMPLOYEE=63.00, Statutory:NSSF_EMPLOYER=472.50, Statutory:INCOME_TAX=95.09, Advance:ADVANCE=700.00 | net 1551.91'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E
                  AND l.SourceType = 'Advance' AND l.Note = N'Remaining after this: 0.00 (100.00 more than was still owed on the advance)')
    BEGIN SET @fails += 1; RAISERROR('12 C10: the figures above their records: %s', 16, 1, @x); END
SELECT @x = STRING_AGG(CAST(CONCAT(SourceType, '=', NewAmount, '/', SourceLimit) AS NVARCHAR(MAX)), ', ') WITHIN GROUP (ORDER BY LineEditId) FROM payroll.fn_LineEdit_ForRun(@May);
IF @x <> N'Tip=60.00/50.00, Expense=100.00/80.00, Advance=700.00/600.00'
    BEGIN SET @fails += 1; RAISERROR('12 C10: the records'' own figures for the warnings: %s', 16, 1, @x); END
/* the cost for SIS: earnings 2000 + 100 + 150 + the 10.00 of tips and the 20.00 of expense above their records = 2280.00;
   deductions: the 100.00 deducted above what was still owed on the advance; employer 472.50; total 2652.50. Not counted:
   tips 50.00, refunds 80.00, withheld 63.00 + 95.09 = 158.09, advances 600.00 */
EXEC #qa3_12_sis @May, @B, @x OUTPUT;
IF @x IS NULL OR @x <> N'2280.00/100.00/472.50/2652.50/50.00/80.00/158.09/600.00'
    BEGIN SET @fails += 1; RAISERROR('12 C10: the cost for SIS before approval does not count the parts above the records: %s', 16, 1, @x); END
EXEC #qa3_12_approve @May, '2099-06-02';
IF (SELECT CONCAT(RemainingAmount, '/', IsSettled) FROM payroll.SALARY_ADVANCE WHERE SalaryAdvanceId = @Adv) <> '0.00/1'
   OR NOT EXISTS (SELECT 1 FROM workflow.EXPENSE_REIMBURSEMENT WHERE EmployeeId = @E AND ReimbursedInPayrollAt IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('12 C10: approval left the advance below 0 or the expense unpaid.', 16, 1); END
/* after approval the advance reads 0 owed: the record of changes and the cost read the figures approval kept */
SELECT @x = STRING_AGG(CAST(CONCAT(SourceType, '=', NewAmount, '/', SourceLimit) AS NVARCHAR(MAX)), ', ') WITHIN GROUP (ORDER BY LineEditId) FROM payroll.fn_LineEdit_ForRun(@May);
IF @x <> N'Tip=60.00/50.00, Expense=100.00/80.00, Advance=700.00/600.00'
    BEGIN SET @fails += 1; RAISERROR('12 C10: the records'' figures after approval are not the ones approval kept: %s', 16, 1, @x); END
EXEC #qa3_12_sis @May, @B, @x OUTPUT;
IF @x IS NULL OR @x <> N'2280.00/100.00/472.50/2652.50/50.00/80.00/158.09/600.00'
    BEGIN SET @fails += 1; RAISERROR('12 C10: the cost for SIS after approval: %s', 16, 1, @x); END
IF NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @May AND [Action] = 'Approved' AND Detail LIKE N'%3 line edit(s) (3 above their record)%')
    BEGIN SET @fails += 1; RAISERROR('12 C10: the approval''s event does not say three lines went above their record.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C10 failed.', 16, 1);
GO

/* ======== C11. the owner's rule: the Owner (and the Admin) may change their own pay; the change is marked as made by the person paid ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Edit INT, @Admin INT, @E2 INT;
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited Admin', 1500, @E2 OUTPUT;
SET @Admin = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 AND u.UserId <> @Owner ORDER BY UserId);
UPDATE hr.EMPLOYEE SET UserId = NULL WHERE UserId IN (@Owner, @Admin);
UPDATE hr.EMPLOYEE SET UserId = @Owner WHERE EmployeeId = @E;
UPDATE hr.EMPLOYEE SET UserId = @Admin WHERE EmployeeId = @E2;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2100, @Owner, @Edit OUTPUT;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @May, @EmployeeId = @E2, @Basis = 'Full', @Reason = N'My own month', @ActedByUserId = @Admin;
IF @Edit IS NULL OR (SELECT ByPersonPaid FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> 1
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb JOIN hr.EMPLOYEE e ON e.EmployeeId = eb.EmployeeId AND e.UserId = eb.SetByUserId
                  WHERE eb.PayrollRunId = @May AND eb.EmployeeId = @E2)
    BEGIN SET @fails += 1; RAISERROR('12 C11: the Owner''s or the Admin''s change of their own pay was refused or not marked.', 16, 1); END
/* HR keeps the Owner's figure (saves 2100 again after the regenerate): HR is now the last editor, and the figure is still
   the one the person paid chose - the red mark stays */
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_edit @May, @E, 'Salary', 'BASIC', NULL, 2100, @Hr;
IF (SELECT CONCAT(EditedByUserId, '/', NewAmount) FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @Edit) <> CONCAT(@Hr, '/2100.00')
   OR (SELECT ByPersonPaid FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> 1
    BEGIN SET @fails += 1; RAISERROR('12 C11: the mark of the person paid went when HR kept the figure.', 16, 1); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C11 failed.', 16, 1);
GO

/* ======== C13. two editors on one line before the run is regenerated: the second must have seen the first one's figure,
             which the page shows while it waits (refused under the run's lock - its ROLLBACK ends the caller's transaction -
             so the refusal comes last) ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Admin INT, @Basic INT, @Sid INT, @x NVARCHAR(2048);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
SET @Admin = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 AND u.UserId NOT IN (@Owner, @Hr) ORDER BY UserId);
SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
SET @Sid = (SELECT l.SourceId FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
            WHERE ps.PayrollRunId = @May AND ps.EmployeeId = @E AND l.SourceType = 'Salary' AND l.ComponentTypeId = @Basic);
/* HR: 2000 -> 2300, no regenerate (HR may not run payroll, say): the line still reads 2000.00, the edit waits */
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Salary', @SourceId = @Sid, @ComponentTypeId = @Basic,
                    @CurrencyCode = 'USD', @SeenAmount = 2000, @NewAmount = 2300, @Reason = N'HR: the new contract', @ActedByUserId = @Hr;
/* the Admin opened the payslip after it: the page shows 2300.00 waiting, and the save names it */
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Salary', @SourceId = @Sid, @ComponentTypeId = @Basic,
                    @CurrencyCode = 'USD', @SeenAmount = 2300, @NewAmount = 2200, @Reason = N'Admin: the contract says 2200', @ActedByUserId = @Admin;
SELECT @x = STRING_AGG(CAST(CONCAT(g.[Action], ' ', g.OldAmount, '->', g.NewAmount) AS NVARCHAR(MAX)), '; ') WITHIN GROUP (ORDER BY g.EditLogId)
FROM payroll.PAYROLL_EDIT_LOG g WHERE g.PayrollRunId = @May;
IF @x IS NULL OR @x <> N'Edited 2000.00->2300.00; Edited 2300.00->2200.00'
   OR (SELECT CONCAT(NewAmount, '/', EditedByUserId) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @May) <> CONCAT('2200.00/', @Admin)
   OR (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@May)) <> 'Waiting'
    BEGIN SET @fails += 1; RAISERROR('12 C13: a second editor who saw the waiting figure: %s', 16, 1, @x); END
/* LAST: somebody whose page still showed the line as generated (2000.00) is refused, naming the waiting figure */
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Salary', @SourceId = @Sid, @ComponentTypeId = @Basic,
                @CurrencyCode = 'USD', @SeenAmount = 2000, @NewAmount = 2100, @Reason = N'r', @ActedByUserId = @Owner; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'Somebody changed this line after you opened it: it now reads 2200.00, waiting for the run to be regenerated. Open the payslip again.'
    BEGIN SET @fails += 1; RAISERROR('12 C13: a save that did not see the waiting figure was not refused (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C13 failed.', 16, 1);
GO

/* ======== C9c. a line added in LBP to a supplemental whose rates have no LBP: the rate is added as of the period end and the
             comparable net counts it; with no rate on file at all the run is refused (LAST: the refusal rolls back) ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Sup INT, @x NVARCHAR(2048);
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @d TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT, PayslipsRemoved INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
EXEC #qa3_12_approve @May, '2099-06-02';
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId) VALUES (@E, @Bonus, 150, 'USD', '2099-05', N'QA3 late bonus', @Hr);
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-05', @CreatedByUserId = @Hr, @RunType = 'Supplemental', @AsOfDate = '2099-06-03';
SET @Sup = (SELECT PayrollRunId FROM @c);
DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId = @Sup AND (FromCurrency = 'LBP' OR ToCurrency = 'LBP');   -- no LBP in use when it was made
EXEC #qa3_12_supp @Sup;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @Sup, @EmployeeId = @E, @ComponentTypeId = @Phone, @Amount = 900000, @CurrencyCode = 'LBP',
                    @Reason = N'Phone in LBP', @ActedByUserId = @Hr;
EXEC #qa3_12_supp @Sup;
/* 150.00 USD + 900,000 LBP at 90,000 = comparable 160.00 */
IF (SELECT CONCAT(NetUsd, '/', NetLbp, '/', NetPrimary) FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @E) <> '150.00/900000.00/160.00'
   OR payroll.fn_RunRate(@Sup, 'LBP', 'USD') IS NULL
    BEGIN SET @fails += 1; RAISERROR('12 C9c: the LBP line of the supplemental is not counted at a rate added to the run.', 16, 1); END
/* LAST: no LBP rate on file at all - refused with Generate's sentence (the procedure rolls back: not captured, trap 14) */
DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId = @Sup AND (FromCurrency = 'LBP' OR ToCurrency = 'LBP');
DELETE FROM core.EXCHANGE_RATE WHERE RateType = 'QA3' AND (FromCurrency = 'LBP' OR ToCurrency = 'LBP');
INSERT INTO @g EXEC payroll.usp_PayrollRun_GenerateSupplemental @PayrollRunId = @Sup, @ActedByUserId = @Hr;
INSERT INTO @d EXEC payroll.usp_PayrollRun_DropExemptPayslips @PayrollRunId = @Sup, @ActedByUserId = @Hr;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_ApplySupplemental @PayrollRunId = @Sup, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'No LBP rate of type QA3 is on file for 2099-05 (on or before 2099-05-31).%'
    BEGIN SET @fails += 1; RAISERROR('12 C9c: an LBP line on a supplemental without a rate was not refused (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C9c failed.', 16, 1);
GO

/* ======== C14. from the second review of 128: an edit that matches no line at approval is named in the approval's event;
             the person who put the run on full salary and is paid by it gained from it only when attendance would have
             deducted something from them (payroll.fn_PayBasis_FullWaives: red for the Owner, otherwise a grey note); the
             open runs of a person set to "No salary, attendance or roster" are locked before the clean-up (the block in
             script 124's procedure); 0 as the component type is "no type" (the refusals come last) ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @Edit INT, @x NVARCHAR(2048),
        @y NVARCHAR(2048), @Unpaid INT, @Ri INT, @WD INT, @RT INT;
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
/* the bonus edited, then its adjustment withdrawn: the edit is kept, matches no line, never blocks */
EXEC #qa3_12_edit @May, @E, 'Adjustment', NULL, @Bonus, 120, @Hr, @Edit OUTPUT;
DELETE FROM payroll.PAYROLL_ADJUSTMENT WHERE EmployeeId = @E AND TargetPeriod = '2099-05';
/* HR is the person E: HR puts the whole run on full salary (allowed: it is not one person's pay) */
UPDATE hr.EMPLOYEE SET UserId = NULL WHERE UserId = @Hr;
UPDATE hr.EMPLOYEE SET UserId = @Hr WHERE EmployeeId = @E;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetRun @PayrollRunId = @May, @PayBasis = 'Full', @Reason = N'QA3 the whole month on full salary', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
IF (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@May) WHERE LineEditId = @Edit) <> 'NotApplied'
    BEGIN SET @fails += 1; RAISERROR('12 C14: the bonus edit with no adjustment left does not read as not applied.', 16, 1); END
/* nothing attendance would have deducted from E this month: full salary gave HR nothing */
IF (SELECT Waives FROM payroll.fn_PayBasis_FullWaives(@May, @E)) <> 0
    BEGIN SET @fails += 1; RAISERROR('12 C14: full salary waives something for a person with no leave, absence or short day.', 16, 1); END
/* two days of unpaid leave in May: by attendance they would have been deducted - now HR gained from full salary */
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'QA3 Edit Unpaid', 0); SET @Unpaid = SCOPE_IDENTITY();
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @E, @Owner, 'Approved', N'QA3 unpaid');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
VALUES (@Ri, @E, @Unpaid, '2099-05-12', '2099-05-13', 2, 2, '2099-05-13', 0);
IF (SELECT Waives FROM payroll.fn_PayBasis_FullWaives(@May, @E)) <> 1
    BEGIN SET @fails += 1; RAISERROR('12 C14: two unpaid days are not seen as waived by full salary.', 16, 1); END
/* approval: the event names the edit that matched no line */
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_approve @May, '2099-06-02';
IF NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @May AND [Action] = 'Approved'
               AND Detail LIKE N'%1 line edit(s) not applied (they match no line)%')
    BEGIN SET @fails += 1; RAISERROR('12 C14: the approval''s event does not name the edit that was not applied.', 16, 1); END
/* script 124's procedure carries the lock-order block (its behaviour: MokaCo.HRMS.Tests, PayrollLockOrderDbTests) */
IF CHARINDEX(N'script 128 (lock order)', OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt'))) = 0
    BEGIN SET @fails += 1; RAISERROR('12 C14: hr.usp_Employee_SetExempt has no lock-order block.', 16, 1); END
/* the refusals, last: a component type of 0 (what a body without it carries) is no type at all */
UPDATE hr.EMPLOYEE SET UserId = NULL WHERE EmployeeId = @E;
SET @x = NULL; BEGIN TRY
    INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @May, @EmployeeId = @E, @SourceType = 'Salary', @SourceId = 1, @ComponentTypeId = 0,
                        @CurrencyCode = 'USD', @SeenAmount = 2000, @NewAmount = 2100, @Reason = N'QA3 no type', @ActedByUserId = @Hr;
END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
SET @y = NULL; BEGIN TRY
    INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @E, @ComponentTypeId = 0, @Amount = 10, @CurrencyCode = 'USD',
                        @Reason = N'QA3 no type', @ActedByUserId = @Hr;
END TRY BEGIN CATCH SET @y = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@x, N'') NOT LIKE N'Say which line is edited%' OR ISNULL(@y, N'') <> N'Choose the type of the line.'
    BEGIN SET @fails += 1; RAISERROR('12 C14: a component type of 0 was not refused as missing: "%s" / "%s"', 16, 1, @x, @y); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C14 failed.', 16, 1);
GO

/* ======== C12. an NSSF line added for somebody with no salary on file: a statutory edit, nothing computed under it ======== */
DECLARE @fails INT = 0, @E INT, @Hr INT, @Owner INT, @Phone INT, @Bonus INT, @Adv INT, @B INT, @May INT, @N INT, @Nssf INT, @x NVARCHAR(2000);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_12_setup @E OUTPUT, @Hr OUTPUT, @Owner OUTPUT, @Phone OUTPUT, @Bonus OUTPUT, @Adv OUTPUT, @B OUTPUT;
EXEC #qa3_12_person N'QA3 Edited No Salary', 0, @N OUTPUT;
SET @Nssf = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'NSSF_EMPLOYEE');
EXEC #qa3_12_run '2099-05', '2099-06-02', @May OUTPUT;
INSERT INTO @r EXEC payroll.usp_LineEdit_Add @PayrollRunId = @May, @EmployeeId = @N, @ComponentTypeId = @Nssf, @Amount = 10, @CurrencyCode = 'LBP', @Reason = N'Voluntary NSSF', @ActedByUserId = @Hr;
EXEC #qa3_12_gen @May, '2099-06-02';
EXEC #qa3_12_slip @May, @N, @x OUTPUT;
IF @x <> N'Statutory:NSSF_EMPLOYEE=10.00 | net -10.00'
   OR (SELECT CONCAT(IsAdded, '/', SourceType, '/', CurrencyCode, '/', ISNULL(CONVERT(VARCHAR(20), ComputedAmount), '-'), '/', ComputedAtEdit) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @May AND EmployeeId = @N) <> '0/Statutory/USD/-/0.00'
   OR (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@May) WHERE EmployeeId = @N) <> 'Applied'
    BEGIN SET @fails += 1; RAISERROR('12 C12: the NSSF line added where none was computed: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('12: block C12 failed.', 16, 1);
ELSE PRINT 'ok 12_line_edits';
GO
