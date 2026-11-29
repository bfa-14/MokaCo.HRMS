/* Script 128 - the pay basis: a primary run created on FULL SALARY while attendance is not ready (the wrapper), what full
   salary switches off (unpaid leave, exit permissions beyond the balance; on an approved roster the sick-pay tiers, the
   short days and the unpaid public holiday) and keeps (overtime, proration by hire date, holiday work),
   one person set back to attendance and cleared again, an edit that no longer matches a line (not applied), readiness per
   run against the company's (the same 14 columns), a person on full salary whose undecided anomaly does not block
   Generate or Approve, the Approve guards (a change saved after the last generation, a regenerate after the Owner's list),
   everything refused once the run is approved, sizes and users, and the insert-only record.
   Runs on a dev database with scripts 124-128 applied, in transactions that are rolled back; months of 2099, the
   procedures' clock injected; its own NSSF / tax / rate / settings (those of 01_worked_check_and_salary).
   The refusals of a block come LAST: the payroll procedures SET XACT_ABORT ON, so a refusal caught in TRY leaves the
   transaction uncommittable (trap 21). 128's own procedures refuse before they open a transaction, so several of their
   refusals can follow one another.
   sqlcmd -I -b -i tests/qa3/payroll/11_pay_basis.sql   ->  prints 'ok 11_pay_basis' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
GO
/* the configuration of 01 (rolled back with the block), two people, F1's March: 2 unpaid days, half a day of exit
   permissions beyond the balance, 120 approved overtime minutes on a 10-hour day, and an UNDECIDED anomaly */
CREATE PROCEDURE #qa3_11_setup @F1 INT OUTPUT, @F2 INT OUTPUT, @Hr INT OUTPUT, @Owner INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @B INT, @Basic INT, @RT INT, @WD INT, @Ri INT, @Unpaid INT, @Att BIGINT;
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
    INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 Basis Branch'); SET @B = SCOPE_IDENTITY();
    SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Basis One', '2020-01-01');
    SET @F1 = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Basis Hired', '2099-03-16');
    SET @F2 = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
    SELECT e.EmployeeId, @B, e.HireDate FROM hr.EMPLOYEE e WHERE e.EmployeeId IN (@F1, @F2)
      AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId);
    INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom) VALUES
        (@F1, @Basic, 2600, 'USD', '2020-01-01'), (@F2, @Basic, 3100, 'USD', '2099-03-16');
    SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
    INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'QA3 Basis Unpaid', 0); SET @Unpaid = SCOPE_IDENTITY();
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @F1, @Hr, 'Approved', N'QA3 basis unpaid');
    SET @Ri = SCOPE_IDENTITY();
    INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
    VALUES (@Ri, @F1, @Unpaid, '2099-03-10', '2099-03-11', 2, 2, '2099-03-11', 0);
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @F1, @Hr, 'Approved', N'QA3 basis overtime');
    SET @Ri = SCOPE_IDENTITY();
    INSERT INTO workflow.OVERTIME_REQUEST (RequestInstanceId, EmployeeId, WorkDate, RequestedMinutes, ApprovedMinutes, RateMultiplier) VALUES (@Ri, @F1, '2099-03-05', 120, 120, 1.5);
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, OvertimeMinutes, HasAnomaly, [Source])
    VALUES (@F1, '2099-03-05', 'Present', 1, 600, 720, 120, 1, 'Manual');
    SET @Att = SCOPE_IDENTITY();
    INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type]) VALUES (@Att, @F1, '2099-03-05', 'LateArrival');
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, ExitUnpaidDays, [Source])
    VALUES (@F1, '2099-03-20', 'Present', 1, 480, 480, 0.5, 'Manual');
END
GO
/* one payslip as a line of text: basic / overtime / leave / exit permissions / NSSF / employer / tax / net */
CREATE PROCEDURE #qa3_11_slip @Run INT, @E INT, @Text NVARCHAR(400) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Text = CONCAT('basic ', ISNULL(SUM(CASE WHEN c.SystemCode = 'BASIC' AND l.SourceType = 'Salary' THEN l.Amount END), 0),
                          ' / ot ', ISNULL(SUM(CASE WHEN l.SourceType = 'Overtime' THEN l.Amount END), 0),
                          ' / leave ', ISNULL(SUM(CASE WHEN l.SourceType = 'Leave' THEN l.Amount END), 0),
                          ' / exit ', ISNULL(SUM(CASE WHEN l.SourceType = 'ExitPermission' THEN l.Amount END), 0),
                          ' / nssf ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYEE' THEN l.Amount END), 0),
                          ' / employer ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYER' THEN l.Amount END), 0),
                          ' / tax ', ISNULL(SUM(CASE WHEN c.SystemCode = 'INCOME_TAX' THEN l.Amount END), 0),
                          ' / net ', MAX(ps.NetUsd))
    FROM payroll.PAYSLIP ps
    LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
    LEFT JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId
    WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @E;
END
GO
DECLARE @fails INT = 0, @F1 INT, @F2 INT, @Hr INT, @Owner INT, @Run INT, @Apr INT, @Gen DATETIME2, @x NVARCHAR(2048), @n INT, @rc INT,
        @Ct INT, @Ccy CHAR(3), @Seen DECIMAL(18,2), @Edit INT, @Att BIGINT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
DECLARE @ap TABLE (PayrollRunId INT, [Status] VARCHAR(12), LockedAt DATETIME2);

/* ======== A. the whole month on full salary ======== */
BEGIN TRAN;
EXEC #qa3_11_setup @F1 OUTPUT, @F2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;

/* 2. created on full salary while F1's anomaly is undecided: the basis, one record row, one event */
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Notes = N'QA3 128 basis',
                                                    @Reason = N'The attendance system was down in March', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
IF @Run IS NULL OR (SELECT PayBasis FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @Run) <> 'Full'
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @Run AND Kind = 'RunBasis' AND [Action] = 'Set' AND NewBasis = 'Full') <> 1
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @Run AND [Action] = 'BasisChanged') <> 1
    BEGIN SET @fails += 1; RAISERROR('11 A2: the run was not created on full salary with its record and event.', 16, 1); END

/* 3. generated despite the anomaly. F1: 2600 + 30.00 overtime (2600 / 26 / 10 h x 2 h x 1.5), no unpaid leave, no exit
   permission; NSSF 2500 x 3% = 75.00; employer 2500 x 14% + 2630 x 8.5% = 573.55; tax (2630 - 75) x 12 = 30660 ->
   120 + 360 + 1050 + 72.60 = 1602.60 / 12 = 133.55; net 2421.45.
   F2 (hired on the 16th): 3100 x 16/31 = 1600.00; NSSF 48.00; employer 1600 x 22.5% = 360.00; tax (1600 - 48) x 12 =
   18624 -> 120 + 360 + 253.68 = 733.68 / 12 = 61.14; net 1490.86 */
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
EXEC #qa3_11_slip @Run, @F1, @x OUTPUT;
IF @x <> 'basic 2600.00 / ot 30.00 / leave 0.00 / exit 0.00 / nssf 75.00 / employer 573.55 / tax 133.55 / net 2421.45'
    BEGIN SET @fails += 1; RAISERROR('11 A3: F1 on full salary: %s', 16, 1, @x); END
EXEC #qa3_11_slip @Run, @F2, @x OUTPUT;
IF @x <> 'basic 1600.00 / ot 0.00 / leave 0.00 / exit 0.00 / nssf 48.00 / employer 360.00 / tax 61.14 / net 1490.86'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
                  WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @F2 AND l.SourceType = 'Salary' AND l.Note LIKE N'Prorated 16/31%')
    BEGIN SET @fails += 1; RAISERROR('11 A3: F2 hired on the 16th: %s', 16, 1, @x); END
IF NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP_INPUT pi JOIN payroll.PAYSLIP ps ON ps.PayslipId = pi.PayslipId
               WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @F1 AND pi.Source = 'Basis')
   OR EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run))
    BEGIN SET @fails += 1; RAISERROR('11 A3: the basis fingerprint is missing, or the run reads out of date straight after Generate.', 16, 1); END

/* 4. F1 back to attendance: the run reads out of date for F1 ('Basis'); readiness for this run now counts F1's anomaly */
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F1, @Basis = 'Attendance', @Reason = N'F1 came every day; pay by attendance', @ActedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run) WHERE EmployeeId = @F1 AND Source = 'Basis')
    BEGIN SET @fails += 1; RAISERROR('11 A4: F1 set to attendance does not read out of date.', 16, 1); END
SET @x = NULL;
BEGIN TRY EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = '2099-03', @AsOfDate = '2099-04-02', @PayrollRunId = @Run; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'Attendance for 2099-03 has 1 undecided anomaly up to 2099-03-31%People on full salary in this run are not counted.' OR XACT_STATE() <> 1
    BEGIN SET @fails += 1; RAISERROR('11 A4: readiness for the run does not count F1 any more (%s).', 16, 1, @x); END
UPDATE attendance.ATTENDANCE_ANOMALY SET Decision = 'Excused', DecidedByUserId = @Hr, DecidedAt = SYSUTCDATETIME() WHERE EmployeeId = @F1 AND WorkDate = '2099-03-05';
UPDATE attendance.ATTENDANCE_RECORD SET HasAnomaly = 0 WHERE EmployeeId = @F1 AND WorkDate = '2099-03-05';
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
/* F1 by attendance: 2 unpaid days x 100 = 200.00, half a day = 50.00; base 2380: NSSF 71.40, employer 333.20 + 202.30 =
   535.50, tax (2380 - 71.40) x 12 = 27703.20 -> 120 + 360 + 889.22 = 1369.22 / 12 = 114.10; net 2194.50 */
EXEC #qa3_11_slip @Run, @F1, @x OUTPUT;
IF @x <> 'basic 2600.00 / ot 30.00 / leave 200.00 / exit 50.00 / nssf 71.40 / employer 535.50 / tax 114.10 / net 2194.50'
    BEGIN SET @fails += 1; RAISERROR('11 A4: F1 by attendance: %s', 16, 1, @x); END

/* 5. an edit of F1's exit permission line to 20.00: base 2410, NSSF 72.30, employer 337.40 + 204.85 = 542.25, tax
   (2410 - 72.30) x 12 = 28052.40 -> 1393.67 / 12 = 116.14; net 2221.56. Then F1 back to the run's full salary: the line
   is not computed any more, the edit is kept and not applied, net 2421.45 again */
SELECT @Ct = l.ComponentTypeId, @Ccy = l.CurrencyCode, @Seen = l.Amount
FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @F1 AND l.SourceType = 'ExitPermission';
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @Run, @EmployeeId = @F1, @SourceType = 'ExitPermission', @SourceId = NULL,
                    @ComponentTypeId = @Ct, @CurrencyCode = @Ccy, @SeenAmount = @Seen, @NewAmount = 20, @Reason = N'Half of it was a doctor visit', @ActedByUserId = @Hr;
SET @Edit = (SELECT LineEditId FROM @r);
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
EXEC #qa3_11_slip @Run, @F1, @x OUTPUT;
IF @x <> 'basic 2600.00 / ot 30.00 / leave 200.00 / exit 20.00 / nssf 72.30 / employer 542.25 / tax 116.14 / net 2221.56'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
                  WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @F1 AND l.SourceType = 'ExitPermission' AND l.UnitAmount IS NULL)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE_EDIT le JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = le.PayrollRunId
                  WHERE le.LineEditId = @Edit AND le.ComputedAmount = 50.00 AND le.ComputedAtEdit = 50.00 AND le.AppliedGeneratedAt = r.GeneratedAt)
    BEGIN SET @fails += 1; RAISERROR('11 A5: the exit permission edited to 20: %s', 16, 1, @x); END
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F1, @Basis = NULL, @Reason = N'Back to the run: full salary for all', @ActedByUserId = @Hr;
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
EXEC #qa3_11_slip @Run, @F1, @x OUTPUT;
IF @x <> 'basic 2600.00 / ot 30.00 / leave 0.00 / exit 0.00 / nssf 75.00 / employer 573.55 / tax 133.55 / net 2421.45'
   OR (SELECT AppliedGeneratedAt FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @Edit) IS NOT NULL
   OR (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@Run) WHERE LineEditId = @Edit) <> 'NotApplied'
   OR EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @F1 AND Notes IS NOT NULL)
    BEGIN SET @fails += 1; RAISERROR('11 A5: the edit of a line no longer computed: %s', 16, 1, @x); END

/* 6. readiness per run against the company's: April created clean, then an undecided anomaly for F2 on the 3rd. The two
   functions agree on every column until F2 is set to full salary in April */
DELETE FROM @c;
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-04', @CreatedByUserId = @Hr, @Notes = N'QA3 128 April', @AsOfDate = '2099-04-02';
SET @Apr = (SELECT PayrollRunId FROM @c);
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, HasAnomaly, [Source])
VALUES (@F2, '2099-04-03', 'Present', 1, 480, 470, 1, 'Manual');
SET @Att = SCOPE_IDENTITY();
INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type]) VALUES (@Att, @F2, '2099-04-03', 'LateArrival');
SET @n = (SELECT COUNT(*) FROM (SELECT * FROM attendance.fn_PayrollReadinessForRun(@Apr, '2099-05-02')
                                EXCEPT SELECT * FROM attendance.fn_PayrollReadiness('2099-04', '2099-05-02')) x)
       + (SELECT COUNT(*) FROM (SELECT * FROM attendance.fn_PayrollReadiness('2099-04', '2099-05-02')
                                EXCEPT SELECT * FROM attendance.fn_PayrollReadinessForRun(@Apr, '2099-05-02')) x);
IF @n <> 0 OR (SELECT UndecidedAnomalies FROM attendance.fn_PayrollReadinessForRun(@Apr, '2099-05-02')) <> 1
    BEGIN SET @fails += 1; RAISERROR('11 A6: readiness for the run differs from the company''s with nobody on full salary.', 16, 1); END
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Apr, @EmployeeId = @F2, @Basis = 'Full', @Reason = N'F2 trains abroad in April', @ActedByUserId = @Hr;
IF (SELECT CONCAT(UndecidedAnomalies, OpenAnomalies, IsReady) FROM attendance.fn_PayrollReadinessForRun(@Apr, '2099-05-02')) <> '001'
   OR (SELECT CONCAT(UndecidedAnomalies, OpenAnomalies, IsReady) FROM attendance.fn_PayrollReadiness('2099-04', '2099-05-02')) <> '110'
    BEGIN SET @fails += 1; RAISERROR('11 A6: F2 on full salary still counts in April''s readiness for the run (or no longer in the company''s).', 16, 1); END

/* 7. F2 (on full salary through the run) gets an undecided anomaly in March: the run reads out of date for F2's attendance,
   and Generate still succeeds. Set to attendance, readiness for the run refuses; back to the run's basis, Generate */
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, HasAnomaly, [Source])
VALUES (@F2, '2099-03-20', 'Present', 1, 480, 460, 1, 'Manual');
SET @Att = SCOPE_IDENTITY();
INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type]) VALUES (@Att, @F2, '2099-03-20', 'LateArrival');
IF NOT EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run) WHERE EmployeeId = @F2 AND Source = 'Attendance')
    BEGIN SET @fails += 1; RAISERROR('11 A7: F2''s new attendance record does not make the run out of date.', 16, 1); END
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F2, @Basis = 'Attendance', @Reason = N'Pay F2 by attendance', @ActedByUserId = @Hr;
SET @x = NULL;
BEGIN TRY EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = '2099-03', @AsOfDate = '2099-04-02', @PayrollRunId = @Run; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'Attendance for 2099-03 has 1 undecided anomaly up to 2099-03-31%'
    BEGIN SET @fails += 1; RAISERROR('11 A7: F2 by attendance does not count in readiness for the run (%s).', 16, 1, @x); END
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F2, @Basis = NULL, @Reason = N'Full salary after all', @ActedByUserId = @Hr;
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';

/* 8. approved with the generation the Owner was shown, while F2's anomaly is still undecided */
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review' WHERE PayrollRunId = @Run;          -- what usp_PayrollRun_SendToReview does
SET @Gen = (SELECT GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run);
INSERT INTO @ap EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Run, @ActedByUserId = @Owner, @AsOfDate = '2099-04-02', @ExpectedGeneratedAt = @Gen;
IF (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Approved'
   OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @F2 AND WorkDate = '2099-03-20' AND Decision IS NULL)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @Run AND [Action] = 'Approved' AND Detail LIKE N'%on full salary%')
    BEGIN SET @fails += 1; RAISERROR('11 A8: the run on full salary was not approved with F2''s anomaly undecided.', 16, 1); END

/* 10. none of 128's objects is on 126's list of what does not follow the Owner and Admin rule */
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() p
           WHERE p.Name LIKE N'%PayBasis%' OR p.Name LIKE N'%LineEdit%' OR p.Name LIKE N'%ForRun%'
              OR p.Name IN (N'payroll.usp_PayrollRun_Generate', N'payroll.usp_PayrollRun_Approve', N'payroll.usp_PayrollRun_AssertReady', N'payroll.fn_PayslipInputs'))
    BEGIN SET @fails += 1; RAISERROR('11 A10: a 128 object is on security.fn_FullAccess_Pending().', 16, 1); END

/* 9. LAST: once approved, every change is refused (the refusals open no transaction, so they can follow one another) */
SELECT @x = NULL, @n = 0;
BEGIN TRY EXEC payroll.usp_PayBasis_SetRun @PayrollRunId = @Run, @PayBasis = 'Attendance', @Reason = N'late', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'The pay basis and payslip lines can be changed only while the run is a Draft or in Review.%' SET @n += 1;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F1, @Basis = 'Attendance', @Reason = N'late', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'The pay basis and payslip lines can be changed only while the run is a Draft or in Review.%' SET @n += 1;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @Run, @EmployeeId = @F1, @SourceType = 'ExitPermission', @SourceId = NULL, @ComponentTypeId = @Ct,
                @CurrencyCode = @Ccy, @SeenAmount = 20, @NewAmount = 10, @Reason = N'late', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'The pay basis and payslip lines can be changed only while the run is a Draft or in Review.%' SET @n += 1;
SET @x = NULL;
SET @Ct = (SELECT TOP 1 ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode IS NULL AND IsActive = 1 AND Category = 'Earning' ORDER BY ComponentTypeId);
BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @Run, @EmployeeId = @F1, @ComponentTypeId = @Ct, @Amount = 10, @CurrencyCode = 'USD',
                @Reason = N'late', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'The pay basis and payslip lines can be changed only while the run is a Draft or in Review.%' SET @n += 1;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_LineEdit_Revert @LineEditId = @Edit, @Reason = N'late', @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x LIKE N'The pay basis and payslip lines can be changed only while the run is a Draft or in Review.%' SET @n += 1;
IF @n <> 5 BEGIN SET @x = CAST(@n AS NVARCHAR(10)); SET @fails += 1; RAISERROR('11 A9: only %s of the 5 changes were refused on the approved run.', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block A failed.', 16, 1);
GO

/* ======== B. the Approve guards, and the wrapper when Create refuses ======== */
DECLARE @fails INT = 0, @F1 INT, @F2 INT, @Hr INT, @Owner INT, @Run INT, @Gen DATETIME2, @Early DATETIME2, @x NVARCHAR(2048), @y NVARCHAR(2048), @z NVARCHAR(2048),
        @Ct INT, @Seen DECIMAL(18,2), @rc INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_11_setup @F1 OUTPUT, @F2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Reason = N'Full salary in March', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review' WHERE PayrollRunId = @Run;
SET @Gen = (SELECT GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run);
SET @Early = DATEADD(MILLISECOND, -1, @Gen);
/* F2's income tax edited to 60.00 and NOT regenerated */
SELECT @Ct = l.ComponentTypeId, @Seen = l.Amount FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId AND c.SystemCode = 'INCOME_TAX'
WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @F2;
INSERT INTO @r EXEC payroll.usp_LineEdit_Save @PayrollRunId = @Run, @EmployeeId = @F2, @SourceType = 'Statutory', @SourceId = NULL, @ComponentTypeId = @Ct,
                    @CurrencyCode = 'USD', @SeenAmount = @Seen, @NewAmount = 60, @Reason = N'Tax agreed with the office', @ActedByUserId = @Hr;
IF (SELECT [State] FROM payroll.fn_LineEdit_ForRun(@Run) WHERE EmployeeId = @F2) <> 'Waiting'
    BEGIN SET @fails += 1; RAISERROR('11 B: an edit saved after the generation does not read Waiting.', 16, 1); END
/* LAST: the refusals. Approve refuses the change saved after the last generation; with the generation the Owner was shown
   one millisecond off, it refuses first that the run was regenerated after the list was opened. The wrapper for a period
   that already has its primary refuses in Create's own words and writes no basis and no record. */
SELECT @x = NULL, @y = NULL, @z = NULL;
/* the wrapper first: it writes its temporary table before Create refuses */
BEGIN TRY EXEC @rc = payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Reason = N'again', @AsOfDate = '2099-04-02'; END TRY BEGIN CATCH SET @z = ERROR_MESSAGE(); END CATCH;
BEGIN TRY EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Run, @ActedByUserId = @Owner, @AsOfDate = '2099-04-02'; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
BEGIN TRY EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Run, @ActedByUserId = @Owner, @AsOfDate = '2099-04-02', @ExpectedGeneratedAt = @Early; END TRY BEGIN CATCH SET @y = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'A change was saved after the run was last generated. Regenerate the run, check it, then approve.'
    BEGIN SET @fails += 1; RAISERROR('11 B: Approve did not refuse a change saved after the generation (%s).', 16, 1, @x); END
IF @y IS NULL OR @y NOT LIKE N'The run was regenerated after you opened it%'
    BEGIN SET @fails += 1; RAISERROR('11 B: Approve did not refuse a generation other than the one shown (%s).', 16, 1, @y); END
IF @z IS NULL OR @z NOT LIKE N'A primary run for 2099-03 already exists.%'
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @Run) <> 1
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @Run AND Kind = 'RunBasis') <> 1
   OR (SELECT COUNT(*) FROM payroll.PAYROLL_RUN WHERE PeriodYearMonth = '2099-03' AND RunType = 'Primary') <> 1
    BEGIN SET @fails += 1; RAISERROR('11 B5: the wrapper wrote something when Create refused (%s).', 16, 1, @z); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block B failed.', 16, 1);
GO

/* ======== R. a plain run is still refused while F1's anomaly is undecided (Create asks for the whole company) ======== */
DECLARE @fails INT = 0, @F1 INT, @F2 INT, @Hr INT, @Owner INT, @x NVARCHAR(2048);
BEGIN TRAN;
EXEC #qa3_11_setup @F1 OUTPUT, @F2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
BEGIN TRY EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @AsOfDate = '2099-04-02'; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'Attendance for 2099-03 has 1 undecided anomaly%' OR @x LIKE N'%full salary%'
    BEGIN SET @fails += 1; RAISERROR('11 R: a plain run was not refused for the undecided anomaly (%s).', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block R failed.', 16, 1);
GO

/* ======== B6. sizes and users ======== */
DECLARE @fails INT = 0, @F1 INT, @F2 INT, @F3 INT, @Hr INT, @Owner INT, @Run INT, @x NVARCHAR(2048), @n INT, @r400 NVARCHAR(400), @r401 NVARCHAR(401), @Name NVARCHAR(150);
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_11_setup @F1 OUTPUT, @F2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
SET @Name = LEFT(CONCAT(N'QA3 Basis Long ', REPLICATE(N'x', 150)), 150);
SET @r400 = REPLICATE(N'r', 400); SET @r401 = REPLICATE(N'r', 401);
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
SELECT BranchId, DepartmentId, PositionId, @Name, '2020-01-01' FROM hr.EMPLOYEE WHERE EmployeeId = @F1;
SET @F3 = SCOPE_IDENTITY();
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Reason = N'Full salary in March', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F3, @Basis = 'Attendance', @Reason = @r400, @ActedByUserId = @Hr;
IF (SELECT TOP 1 LEN(Detail) FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @Run AND [Action] = 'BasisChanged' ORDER BY PayrollRunEventId DESC) <> 500
   OR (SELECT LEN(Reason) FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @Run AND EmployeeId = @F3) <> 400
    BEGIN SET @fails += 1; RAISERROR('11 B6: a 400-character reason on a 150-character name did not give a 500-character event and the whole reason in the record.', 16, 1); END
/* F3 leaves before March: no longer in the run, the row can still be taken away */
UPDATE hr.EMPLOYEE SET TerminationDate = '2099-02-01' WHERE EmployeeId = @F3;
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F3, @Basis = NULL, @Reason = N'Left in February', @ActedByUserId = @Hr;
IF EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS WHERE PayrollRunId = @Run AND EmployeeId = @F3)
    BEGIN SET @fails += 1; RAISERROR('11 B6: the row of somebody no longer in the run could not be taken away.', 16, 1); END
/* LAST: a 401-character reason; every write procedure refuses an unknown user */
SET @n = 0;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F1, @Basis = 'Attendance', @Reason = @r401, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'The reason can be 400 characters at most.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_PayBasis_SetRun @PayrollRunId = @Run, @PayBasis = 'Attendance', @Reason = N'r', @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @F1, @Basis = 'Attendance', @Reason = N'r', @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-05', @CreatedByUserId = NULL, @Reason = N'r', @AsOfDate = '2099-05-02'; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_LineEdit_Save @PayrollRunId = @Run, @EmployeeId = @F1, @SourceType = 'Salary', @SourceId = 1, @ComponentTypeId = 1, @CurrencyCode = 'USD', @SeenAmount = 1, @NewAmount = 1, @Reason = N'r', @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_LineEdit_Add @PayrollRunId = @Run, @EmployeeId = @F1, @ComponentTypeId = 1, @Amount = 1, @CurrencyCode = 'USD', @Reason = N'r', @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_LineEdit_Revert @LineEditId = 1, @Reason = N'r', @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
SET @x = NULL; BEGIN TRY EXEC payroll.usp_LineEdit_ApplySupplemental @PayrollRunId = @Run, @ActedByUserId = NULL; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x = N'Who made the change must be known.' SET @n += 1;
IF @n <> 8 BEGIN SET @x = CAST(@n AS NVARCHAR(10)); SET @fails += 1; RAISERROR('11 B6: %s of the 8 refusals (401 characters, unknown user) were given.', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block B6 failed.', 16, 1);
GO

/* ======== D. what full salary switches off on an approved roster: the sick-pay tiers, the short days and the unpaid public
   holiday; the holiday worked stays (the unpaid leave and the exit permissions are block A's) ======== */
DECLARE @fails INT = 0, @F1 INT, @F2 INT, @Hr INT, @Owner INT, @Run INT, @x NVARCHAR(2048), @P INT, @B INT, @S INT, @Sick INT, @Ri INT,
        @WD INT, @RT INT, @d DATE;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
BEGIN TRAN;
EXEC #qa3_11_setup @F1 OUTPUT, @F2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
/* P, Basic 2600 (a day = 100.00), rostered 08-16 every day of July 2099 in an approved month; a tiered sick type with no
   full-pay days and 10 half-pay days; sick on the 7th and the 8th, absent on the 14th, an unpaid public holiday on the
   21st (rostered, a Holiday record with nothing worked), a paid one on the 28th worked 8 hours (HolidayWorkRate 2.0) */
INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 Basis Roster'); SET @B = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes) VALUES (N'QA3 Basis 08-16', '08:00', '16:00', NULL, 0, 0);
SET @S = SCOPE_IDENTITY();
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@B, '2099-07-01', 'Approved', SYSUTCDATETIME());
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Basis Rostered', '2020-01-01');
SET @P = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
SELECT @P, @B, '2020-01-01' WHERE NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = @P);
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
VALUES (@P, (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC'), 2600, 'USD', '2020-01-01');
INSERT INTO hr.LEAVE_TYPE (Name, IsPaid) VALUES (N'QA3 Basis Illness', 1); SET @Sick = SCOPE_IDENTITY();
INSERT INTO hr.LEAVE_PAY_TIER (LeaveTypeId, MinServiceYears, FullPayDays, HalfPayDays) VALUES (@Sick, 0, 0, 10);
SELECT TOP 1 @WD = WorkflowDefinitionId, @RT = RequestTypeId FROM workflow.WORKFLOW_DEFINITION ORDER BY WorkflowDefinitionId;
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title) VALUES (@RT, @WD, @P, @Hr, 'Approved', N'QA3 basis sick');
SET @Ri = SCOPE_IDENTITY();
INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, DaysApproved, ApprovedToDate, PaidSnapshot)
VALUES (@Ri, @P, @Sick, '2099-07-07', '2099-07-08', 2, 2, '2099-07-08', 1);
INSERT INTO core.HOLIDAY (HolidayDate, Name, IsPaid) VALUES ('2099-07-21', N'QA3 basis unpaid holiday', 0), ('2099-07-28', N'QA3 basis paid holiday', 1);
SET @d = '2099-07-01';
WHILE @d <= '2099-07-31'
BEGIN
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@P, @S, @d, 0);
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, ShortfallMinutes, StandardMinutes, WorkedMinutes, [Source])
    VALUES (@P, @d,
            CASE WHEN @d IN ('2099-07-07', '2099-07-08') THEN 'Leave' WHEN @d = '2099-07-14' THEN 'Absent' WHEN @d IN ('2099-07-21', '2099-07-28') THEN 'Holiday' ELSE 'Present' END,
            CASE WHEN @d IN ('2099-07-07', '2099-07-08') THEN NULL WHEN @d = '2099-07-14' THEN 0 ELSE 1 END,
            CASE WHEN @d = '2099-07-14' THEN 480 ELSE 0 END, 480,
            CASE WHEN @d IN ('2099-07-07', '2099-07-08', '2099-07-14', '2099-07-21') THEN 0 ELSE 480 END, 'Device');
    SET @d = DATEADD(DAY, 1, @d);
END
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-07', @CreatedByUserId = @Hr, @Notes = N'QA3 128 basis D', @AsOfDate = '2099-08-02';
SET @Run = (SELECT PayrollRunId FROM @c);

/* 1. by attendance: sick 2 days x 0.5 = 100.00, short 1 day = 100.00, the unpaid holiday 100.00, holiday work 480 min
   x (100 / 480 min) x (2.0 - 1) = 100.00; base 2600 + 100 - 300 = 2400: NSSF 72.00, employer 336.00 + 204.00 = 540.00,
   tax (2400 - 72) x 12 = 27936 -> 120 + 360 + 905.52 = 1385.52 / 12 = 115.46; net 2400 - 72 - 115.46 = 2212.54 */
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-08-02';
SELECT @x = CONCAT('sick ', ISNULL(SUM(CASE WHEN l.SourceType = 'Leave' AND c.SystemCode = 'ABSENCE' THEN l.Amount END), 0),
                   ' / short ', ISNULL(SUM(CASE WHEN l.SourceType = 'Attendance' AND c.SystemCode = 'LATE' THEN l.Amount END), 0),
                   ' / unpaid holiday ', ISNULL(SUM(CASE WHEN l.SourceType = 'Attendance' AND c.SystemCode = 'ABSENCE' THEN l.Amount END), 0),
                   ' / holiday work ', ISNULL(SUM(CASE WHEN c.SystemCode = 'HOLIDAY_WORK' THEN l.Amount END), 0),
                   ' / nssf ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYEE' THEN l.Amount END), 0),
                   ' / employer ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYER' THEN l.Amount END), 0),
                   ' / tax ', ISNULL(SUM(CASE WHEN c.SystemCode = 'INCOME_TAX' THEN l.Amount END), 0), ' / net ', MAX(ps.NetUsd))
FROM payroll.PAYSLIP ps LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId LEFT JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId
WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @P;
IF @x IS NULL OR @x <> 'sick 100.00 / short 100.00 / unpaid holiday 100.00 / holiday work 100.00 / nssf 72.00 / employer 540.00 / tax 115.46 / net 2212.54'
    BEGIN SET @fails += 1; RAISERROR('11 D1: P by attendance: %s', 16, 1, @x); END

/* 2. P on full salary: none of the three, the holiday work stays; base 2700: NSSF 75.00 (ceiling), employer 350.00 +
   229.50 = 579.50, tax (2700 - 75) x 12 = 31500 -> 120 + 360 + 1050 + 165 = 1695 / 12 = 141.25; net 2483.75 */
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @P, @Basis = 'Full', @Reason = N'QA3: paid in full for July', @ActedByUserId = @Hr;
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-08-02';
SELECT @x = CONCAT('sick ', ISNULL(SUM(CASE WHEN l.SourceType = 'Leave' AND c.SystemCode = 'ABSENCE' THEN l.Amount END), 0),
                   ' / short ', ISNULL(SUM(CASE WHEN l.SourceType = 'Attendance' AND c.SystemCode = 'LATE' THEN l.Amount END), 0),
                   ' / unpaid holiday ', ISNULL(SUM(CASE WHEN l.SourceType = 'Attendance' AND c.SystemCode = 'ABSENCE' THEN l.Amount END), 0),
                   ' / holiday work ', ISNULL(SUM(CASE WHEN c.SystemCode = 'HOLIDAY_WORK' THEN l.Amount END), 0),
                   ' / nssf ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYEE' THEN l.Amount END), 0),
                   ' / employer ', ISNULL(SUM(CASE WHEN c.SystemCode = 'NSSF_EMPLOYER' THEN l.Amount END), 0),
                   ' / tax ', ISNULL(SUM(CASE WHEN c.SystemCode = 'INCOME_TAX' THEN l.Amount END), 0), ' / net ', MAX(ps.NetUsd))
FROM payroll.PAYSLIP ps LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId LEFT JOIN hr.COMPONENT_TYPE c ON c.ComponentTypeId = l.ComponentTypeId
WHERE ps.PayrollRunId = @Run AND ps.EmployeeId = @P;
IF @x IS NULL OR @x <> 'sick 0.00 / short 0.00 / unpaid holiday 0.00 / holiday work 100.00 / nssf 75.00 / employer 579.50 / tax 141.25 / net 2483.75'
    BEGIN SET @fails += 1; RAISERROR('11 D2: P on full salary: %s', 16, 1, @x); END
ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block D failed.', 16, 1);
GO

/* ======== T. the record of changes is kept for good while its run exists; deleting the run takes it with it ======== */
DECLARE @fails INT = 0, @Hr INT, @Run INT, @x NVARCHAR(2048);
BEGIN TRAN;
SET @Hr = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, Notes, CreatedByUserId, RunType)
VALUES ('2099-11', '2099-11-01', '2099-11-30', 'USD', N'QA3 128 record', @Hr, 'Primary');
SET @Run = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_RUN_BASIS (PayrollRunId, PayBasis, Reason, SetByUserId) VALUES (@Run, 'Full', N'QA3', @Hr);
INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, Kind, [Action], NewBasis, Reason, ActedByUserId) VALUES (@Run, 'RunBasis', 'Set', 'Full', N'QA3', @Hr);
DELETE FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run;
IF EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @Run) OR EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG WHERE PayrollRunId = @Run)
    BEGIN SET @fails += 1; RAISERROR('11 T: deleting the run left its basis or its record behind.', 16, 1); END
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, Notes, CreatedByUserId, RunType)
VALUES ('2099-11', '2099-11-01', '2099-11-30', 'USD', N'QA3 128 record', @Hr, 'Primary');
SET @Run = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, Kind, [Action], NewBasis, Reason, ActedByUserId) VALUES (@Run, 'RunBasis', 'Set', 'Full', N'QA3', @Hr);
/* LAST: a change of a row of the record */
BEGIN TRY UPDATE payroll.PAYROLL_EDIT_LOG SET Reason = N'changed' WHERE PayrollRunId = @Run; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT LIKE N'The record of payroll changes is kept for good%'
    BEGIN SET @fails += 1; RAISERROR('11 T: a row of the record of changes could be changed (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('11: block T failed.', 16, 1);
ELSE PRINT 'ok 11_pay_basis';
GO
