/* Script 130 - script 128 polished: the readiness counts of each person a run pays (attendance.fn_PayrollReadinessByPerson,
   payroll.usp_PayBasis_GetPeople), a person's basis set before the first Generate, the readiness refusal for a run naming
   the people paid by attendance who hold it back (and Create's sentence unchanged), a run that reads out of date not sent
   to review (payroll.usp_PayrollRun_SendToReviewChecked: a change saved after the last generation, a payslip's inputs
   changed), a current run sent, and Approve's sentence for a run regenerated after the Owner's list was read; the row of
   the person reading (IsViewerOwn); a long list of people out of date cut between two of them ("and N more"), and a user
   production's send to review refuses hearing its own sentence first (where its text checks a role).
   Runs on a dev database with scripts 124-130 applied (the stand-in, or a copy of the live server: production's send to
   review is the live text there, called and never changed), in transactions that are rolled back; months of 2099, the
   procedures' clock injected; its own NSSF / tax / rate / settings (those of 11_pay_basis).
   The refusals of a block come LAST where they could leave the transaction uncommittable (trap 21); the readiness gate and
   130's send to review refuse before any transaction, so they can follow one another - called with a plain EXEC: an
   error inside INSERT ... EXEC leaves the caller's transaction uncommittable.
   sqlcmd -I -b -i tests/qa3/payroll/13_pay_basis_polish.sql   ->  prints 'ok 13_pay_basis_polish' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
GO
/* two people of a branch of their own; P1's March has an UNDECIDED anomaly (5th) and a pending correction (6th) */
CREATE PROCEDURE #qa3_13_setup @P1 INT OUTPUT, @P2 INT OUTPUT, @Hr INT OUTPUT, @Owner INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @B INT, @Basic INT, @Att BIGINT;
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
    INSERT INTO hr.BRANCH (Name) VALUES (N'QA3 Polish Branch'); SET @B = SCOPE_IDENTITY();
    SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Polish One', '2020-01-01');
    SET @P1 = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId), N'QA3 Polish Two', '2020-01-01');
    SET @P2 = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
    SELECT e.EmployeeId, @B, e.HireDate FROM hr.EMPLOYEE e WHERE e.EmployeeId IN (@P1, @P2)
      AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId);
    INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom) VALUES
        (@P1, @Basic, 2600, 'USD', '2020-01-01'), (@P2, @Basic, 1300, 'USD', '2020-01-01');
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, HasAnomaly, [Source])
    VALUES (@P1, '2099-03-05', 'Present', 1, 480, 470, 1, 'Manual');
    SET @Att = SCOPE_IDENTITY();
    INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type]) VALUES (@Att, @P1, '2099-03-05', 'LateArrival');
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, [Source])
    VALUES (@P1, '2099-03-06', 'Present', 1, 480, 480, 'Manual');
    SET @Att = SCOPE_IDENTITY();
    INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, Reason, ApprovalStatus)
    VALUES (@Att, @Hr, N'QA3 polish: the punch was late', 'Pending');
END
GO
DECLARE @fails INT = 0, @P1 INT, @P2 INT, @Hr INT, @Owner INT, @Run INT, @Gen DATETIME2, @x NVARCHAR(2048), @y NVARCHAR(2048), @z NVARCHAR(2048),
        @n INT, @rc INT, @Basic INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @r TABLE (PayrollRunId INT, EmployeeId INT, LineEditId INT);
DECLARE @s TABLE (PayrollRunId INT, [Status] VARCHAR(12));
DECLARE @people TABLE (EmployeeId INT, EmployeeName NVARCHAR(150), BranchName NVARCHAR(150), Basis VARCHAR(12), IsOwn BIT, OwnReason NVARCHAR(400),
                       PayslipId INT, CountedUpTo DATE, UnprocessedPunches INT, OpenAnomalies INT, PendingCorrections INT, RosteredDaysWithNoRecord INT,
                       UndecidedExitVariances INT, UndecidedAnomalies INT, UndecidedUnrosteredDays INT, UnrosteredDaysBlock BIT, IsReady BIT,
                       IsViewerOwn BIT);
DECLARE @Viewer INT;

/* ======== A. who holds a run back, a run sent to review out of date, Approve's sentence ======== */
BEGIN TRAN;
EXEC #qa3_13_setup @P1 OUTPUT, @P2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;

/* 1. created on full salary while P1's month is not ready: each person's counts, whatever their basis */
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Notes = N'QA3 130',
                                                    @Reason = N'The device was down in March', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
IF (SELECT CONCAT(Basis, '|', IsOwn, '|', OpenAnomalies, '|', UndecidedAnomalies, '|', PendingCorrections, '|', IsReady, '|', CountedUpTo)
    FROM attendance.fn_PayrollReadinessByPerson(@Run, '2099-04-02') WHERE EmployeeId = @P1) <> 'Full|0|1|1|1|0|2099-03-31'
   OR (SELECT CONCAT(Basis, '|', OpenAnomalies + UndecidedAnomalies + PendingCorrections, '|', IsReady)
       FROM attendance.fn_PayrollReadinessByPerson(@Run, '2099-04-02') WHERE EmployeeId = @P2) <> 'Full|0|1'
    BEGIN SET @fails += 1; RAISERROR('13 A1: the counts per person are not P1: 1 open anomaly, 1 undecided, 1 pending correction; P2: none.', 16, 1); END
/* the per-person counts add up to the run's counts with nobody on full salary (the company's for the period) */
SET @n = (SELECT COUNT(*) FROM attendance.fn_PayrollReadiness('2099-03', '2099-04-02') c
          CROSS APPLY (SELECT SUM(OpenAnomalies) AS OA, SUM(UndecidedAnomalies) AS UA, SUM(PendingCorrections) AS PC
                       FROM attendance.fn_PayrollReadinessByPerson(@Run, '2099-04-02')) p
          WHERE c.OpenAnomalies = p.OA AND c.UndecidedAnomalies = p.UA AND c.PendingCorrections = p.PC);
IF @n <> 1 BEGIN SET @fails += 1; RAISERROR('13 A1: the counts per person do not add up to the company''s for the period.', 16, 1); END

/* 2. the run's people before the first Generate: no payslip yet, P1 set to attendance before any payslip exists */
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @P1, @Basis = 'Attendance',
                    @Reason = N'P1 came every day', @ActedByUserId = @Hr;
INSERT INTO @people EXEC payroll.usp_PayBasis_GetPeople @PayrollRunId = @Run, @AsOfDate = '2099-04-02';
IF (SELECT CONCAT(EmployeeName, '|', BranchName, '|', Basis, '|', IsOwn, '|', OwnReason, '|', ISNULL(PayslipId, 0), '|', IsReady) FROM @people WHERE EmployeeId = @P1)
       <> N'QA3 Polish One|QA3 Polish Branch|Attendance|1|P1 came every day|0|0'
   OR (SELECT CONCAT(Basis, '|', IsOwn, '|', IsReady) FROM @people WHERE EmployeeId = @P2) <> 'Full|0|1'
    BEGIN SET @fails += 1; RAISERROR('13 A2: the run''s people before Generate are not as set.', 16, 1); END
/* the row that pays the reader is marked (a user who is nobody's employee becomes P1's), and only for that reader */
SET @Viewer = (SELECT TOP 1 u.UserId FROM security.[USER] u WHERE NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE e WHERE e.UserId = u.UserId) ORDER BY u.UserId);
IF @Viewer IS NOT NULL
BEGIN
    UPDATE hr.EMPLOYEE SET UserId = @Viewer WHERE EmployeeId = @P1;
    DELETE FROM @people;
    INSERT INTO @people EXEC payroll.usp_PayBasis_GetPeople @PayrollRunId = @Run, @AsOfDate = '2099-04-02', @ViewerUserId = @Viewer;
    IF (SELECT IsViewerOwn FROM @people WHERE EmployeeId = @P1) <> 1 OR EXISTS (SELECT 1 FROM @people WHERE EmployeeId <> @P1 AND IsViewerOwn = 1)
        BEGIN SET @fails += 1; RAISERROR('13 A2: the reader''s own row is not the only one marked.', 16, 1); END
    DELETE FROM @people;
    INSERT INTO @people EXEC payroll.usp_PayBasis_GetPeople @PayrollRunId = @Run, @AsOfDate = '2099-04-02';
    IF EXISTS (SELECT 1 FROM @people WHERE IsViewerOwn = 1)
        BEGIN SET @fails += 1; RAISERROR('13 A2: a row is marked as the reader''s with no reader.', 16, 1); END
    UPDATE hr.EMPLOYEE SET UserId = NULL WHERE EmployeeId = @P1;
END

/* 3. readiness for the run names P1 (paid by attendance, one undecided anomaly) before 128's sentence; Create does not */
SET @x = NULL;
BEGIN TRY EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = '2099-03', @AsOfDate = '2099-04-02', @PayrollRunId = @Run; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'Attendance for 2099-03 has 1 undecided anomaly up to 2099-03-31 (late arrival, early departure or missing punch). Decide them in Attendance > Anomalies before running payroll. Paid by attendance and not ready: QA3 Polish One (1). People on full salary in this run are not counted.'
   OR XACT_STATE() <> 1
    BEGIN SET @fails += 1; RAISERROR('13 A3: the refusal for the run does not name P1 (%s).', 16, 1, @x); END
SET @y = NULL;
BEGIN TRY EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = '2099-03', @AsOfDate = '2099-04-02'; END TRY BEGIN CATCH SET @y = ERROR_MESSAGE(); END CATCH;
IF @y IS NULL OR @y LIKE N'%Paid by attendance and not ready%' OR @y NOT LIKE N'Attendance for 2099-03 has 1 undecided anomaly up to 2099-03-31 %before running payroll.'
    BEGIN SET @fails += 1; RAISERROR('13 A3: Create''s sentence changed (%s).', 16, 1, @y); END
/* the anomaly decided: the pending correction remains, and the general sentence names P1 with every count (2: the open
   anomaly flag of the day and the correction) */
UPDATE attendance.ATTENDANCE_ANOMALY SET Decision = 'Excused', DecidedByUserId = @Hr, DecidedAt = SYSUTCDATETIME() WHERE EmployeeId = @P1 AND WorkDate = '2099-03-05';
SET @x = NULL;
BEGIN TRY EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = '2099-03', @AsOfDate = '2099-04-02', @PayrollRunId = @Run; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'Attendance for 2099-03 is not ready for payroll up to 2099-03-31. Open the readiness check and clear the counts. Paid by attendance and not ready: QA3 Polish One (2). People on full salary in this run are not counted.'
    BEGIN SET @fails += 1; RAISERROR('13 A3: the general refusal does not name P1 with both counts (%s).', 16, 1, @x); END

/* 4. P1's month cleared: generated; straight after, the run is current */
UPDATE attendance.ATTENDANCE_RECORD SET HasAnomaly = 0 WHERE EmployeeId = @P1 AND WorkDate = '2099-03-05';
UPDATE attendance.ATTENDANCE_CORRECTION SET ApprovalStatus = 'Rejected'
WHERE AttendanceId IN (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @P1 AND WorkDate = '2099-03-06');
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
DELETE FROM @people;
INSERT INTO @people EXEC payroll.usp_PayBasis_GetPeople @PayrollRunId = @Run, @AsOfDate = '2099-04-02';
IF EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run))
   OR (SELECT COUNT(*) FROM @people p JOIN payroll.PAYSLIP ps ON ps.PayslipId = p.PayslipId AND ps.EmployeeId = p.EmployeeId
       WHERE p.EmployeeId IN (@P1, @P2)) <> 2
    BEGIN SET @fails += 1; RAISERROR('13 A4: after Generate the run is out of date, or the people do not name their payslips.', 16, 1); END

/* 5. P2 set to attendance after the generation: send to review refuses the change saved after it (a run of 130) */
DELETE FROM @r;
INSERT INTO @r EXEC payroll.usp_PayBasis_SetEmployee @PayrollRunId = @Run, @EmployeeId = @P2, @Basis = 'Attendance', @Reason = N'P2 too', @ActedByUserId = @Hr;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'A change was saved after the run was last generated. Regenerate the run, check it, then send it to review.'
   OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Draft' OR XACT_STATE() <> 1
    BEGIN SET @fails += 1; RAISERROR('13 A5: a run with a change saved after its generation was sent to review (%s).', 16, 1, @x); END

/* 6. regenerated, then P2's salary changes: the payslip's inputs moved, send to review names P2 and the source */
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom, EffectiveTo)
VALUES (@P2, (SELECT TOP 1 ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode IS NULL AND IsStanding = 1 AND Category = 'Earning' AND IsActive = 1 ORDER BY ComponentTypeId),
        50, 'USD', '2099-03-01', '2099-03-31');
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'This run is out of date: what 1 payslip(s) were computed from changed after it was generated (QA3 Polish Two: Salary). Regenerate the run, check it, then send it to review.'
   OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Draft'
    BEGIN SET @fails += 1; RAISERROR('13 A6: a run whose inputs changed was sent to review (%s).', 16, 1, @x); END

/* 7. regenerated: sent to review through production's procedure (its answer, its event) */
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
DELETE FROM @s;
INSERT INTO @s EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr;
IF (SELECT CONCAT(PayrollRunId, '|', [Status]) FROM @s) <> CONCAT(@Run, '|Review')
   OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Review'
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_EVENT WHERE PayrollRunId = @Run AND [Action] = 'Review')
    BEGIN SET @fails += 1; RAISERROR('13 A7: a current run was not sent to review.', 16, 1); END

/* 8. production's refusals pass through: a run in review is not a draft (the stand-in's words, or the live server's) */
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x NOT IN (N'A run is sent to review from Draft - this one is not a draft any more.', N'Only a draft goes to review.')
    BEGIN SET @fails += 1; RAISERROR('13 A8: production''s refusal did not pass through (%s).', 16, 1, @x); END

/* 9. none of 130's objects is on 126's list of what does not follow the Owner and Admin rule */
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() p
           WHERE p.Name IN (N'attendance.fn_PayrollReadinessByPerson', N'payroll.usp_PayBasis_GetPeople', N'payroll.usp_PayrollRun_SendToReviewChecked',
                            N'payroll.usp_PayrollRun_AssertReady', N'payroll.usp_PayrollRun_Approve'))
    BEGIN SET @fails += 1; RAISERROR('13 A9: a 130 object is on security.fn_FullAccess_Pending().', 16, 1); END

/* 10. LAST: Approve with a generation other than the one shown says only what is known */
SET @Gen = (SELECT GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run);
SET @Gen = DATEADD(MILLISECOND, -1, @Gen);
SET @z = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Run, @ActedByUserId = @Owner, @AsOfDate = '2099-04-02', @ExpectedGeneratedAt = @Gen; END TRY BEGIN CATCH SET @z = ERROR_MESSAGE(); END CATCH;
IF @z IS NULL OR @z <> N'The run was regenerated after you opened it. Open it again, check it, then approve.'
    BEGIN SET @fails += 1; RAISERROR('13 A10: Approve''s sentence for another generation is not the new one (%s).', 16, 1, @z); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('13: block A failed.', 16, 1);
GO

/* ======== M. many people out of date: at most ten named, cut between two of them, then "and N more"; a user production's
   send to review refuses (where its text checks a role) hears its sentence, not who changed what ======== */
DECLARE @fails INT = 0, @P1 INT, @P2 INT, @Hr INT, @Owner INT, @Run INT, @B INT, @Basic INT, @Extra INT, @i INT = 1, @E INT, @N INT,
        @Plain INT, @x NVARCHAR(2048), @list NVARCHAR(2048), @more NVARCHAR(40);
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
BEGIN TRAN;
EXEC #qa3_13_setup @P1 OUTPUT, @P2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
SET @B = (SELECT BranchId FROM hr.EMPLOYEE WHERE EmployeeId = @P1);
SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
SET @Extra = (SELECT TOP 1 ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode IS NULL AND IsStanding = 1 AND Category = 'Earning' AND IsActive = 1 ORDER BY ComponentTypeId);
WHILE @i <= 12
BEGIN
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.POSITION ORDER BY PositionId),
            CONCAT(N'QA3 Many ', RIGHT(CONCAT('0', @i), 2)), '2020-01-01');
    SET @E = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
    SELECT @E, @B, '2020-01-01' WHERE NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = @E);
    INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom) VALUES (@E, @Basic, 1000, 'USD', '2020-01-01');
    SET @i += 1;
END
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Notes = N'QA3 130 many',
                                                    @Reason = N'QA3 many people', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
SET @N = (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @Run);
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom, EffectiveTo)
SELECT ps.EmployeeId, @Extra, 50, 'USD', '2099-03-01', '2099-03-31' FROM payroll.PAYSLIP ps WHERE ps.PayrollRunId = @Run;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
/* the list between "(" and ")": ten "Name: Salary" entries, then " and N-10 more" */
SET @more = CONCAT(N' and ', @N - 10, N' more');
SET @list = SUBSTRING(@x, CHARINDEX(N'generated (', @x) + 11, LEN(@x) - CHARINDEX(N'generated (', @x) - 10 - LEN(N'). Regenerate the run, check it, then send it to review.'));
IF @N <= 10 OR @x IS NULL OR @x NOT LIKE CONCAT(N'This run is out of date: what ', @N, N' payslip(s) were computed from changed after it was generated (%')
   OR RIGHT(@list, LEN(@more)) <> @more
   OR (SELECT COUNT(*) FROM STRING_SPLIT(LEFT(@list, LEN(@list) - LEN(@more)), N';')) <> 10
   OR EXISTS (SELECT 1 FROM STRING_SPLIT(LEFT(@list, LEN(@list) - LEN(@more)), N';') v WHERE LTRIM(v.value) NOT LIKE N'%: Salary')
    BEGIN SET @fails += 1; RAISERROR('13 M1: %d people out of date are not listed as ten, then "and N more" (%s).', 16, 1, @N, @x); END
/* LAST: a user who is not HR, the Admin or the Owner */
SET @Plain = (SELECT TOP 1 u.UserId FROM security.[USER] u
              WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 0 AND payroll.fn_UserHasRole(u.UserId, N'Admin') = 0
                AND security.fn_UserHasFullAccess(u.UserId) = 0 ORDER BY u.UserId);
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Plain; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF CHARINDEX(N'fn_UserHasRole', OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_SendToReview'))) > 0
BEGIN
    IF @x IS NULL OR @x <> N'Payroll runs are prepared and submitted for review by HR.'
        BEGIN SET @fails += 1; RAISERROR('13 M1: a user production refuses was told who changed what (%s).', 16, 1, @x); END
END
ELSE IF @x IS NULL OR @x NOT LIKE N'This run is out of date: %'
    BEGIN SET @fails += 1; RAISERROR('13 M1: on a send to review with no role check, the run out of date was sent (%s).', 16, 1, @x); END
IF (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Draft'
    BEGIN SET @fails += 1; RAISERROR('13 M1: the run out of date left Draft.', 16, 1); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('13: block M1 failed.', 16, 1);
GO

/* M2: long names - the list stops before about 900 characters, between two people, and counts the rest */
DECLARE @fails INT = 0, @P1 INT, @P2 INT, @Hr INT, @Owner INT, @Run INT, @Extra INT, @N INT, @x NVARCHAR(2048), @list NVARCHAR(2048), @shown INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
BEGIN TRAN;
EXEC #qa3_13_setup @P1 OUTPUT, @P2 OUTPUT, @Hr OUTPUT, @Owner OUTPUT;
/* every name 150 characters: "Name: Salary" is 158, so five of them (with "; ") stay within 900 */
UPDATE hr.EMPLOYEE SET FullName = LEFT(CONCAT(N'QA3 Long ', RIGHT(CONCAT('00', EmployeeId), 3), N' ', REPLICATE(N'x', 150)), 150)
WHERE IsDeleted = 0 AND IsExempt = 0;
SET @Extra = (SELECT TOP 1 ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode IS NULL AND IsStanding = 1 AND Category = 'Earning' AND IsActive = 1 ORDER BY ComponentTypeId);
INSERT INTO @c EXEC payroll.usp_PayBasis_CreateRun @PeriodYearMonth = '2099-03', @CreatedByUserId = @Hr, @Notes = N'QA3 130 long',
                                                    @Reason = N'QA3 long names', @AsOfDate = '2099-04-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-04-02';
SET @N = (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @Run);
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom, EffectiveTo)
SELECT ps.EmployeeId, @Extra, 50, 'USD', '2099-03-01', '2099-03-31' FROM payroll.PAYSLIP ps WHERE ps.PayrollRunId = @Run;
SET @x = NULL;
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
SET @list = SUBSTRING(@x, CHARINDEX(N'generated (', @x) + 11, LEN(@x) - CHARINDEX(N'generated (', @x) - 10 - LEN(N'). Regenerate the run, check it, then send it to review.'));
SET @shown = IIF(@N > 5, 5, @N);
IF @N < 6 OR @x IS NULL
   OR RIGHT(@list, LEN(CONCAT(N' and ', @N - @shown, N' more'))) <> CONCAT(N' and ', @N - @shown, N' more')
   OR (SELECT COUNT(*) FROM STRING_SPLIT(@list, N';')) <> @shown
   OR EXISTS (SELECT 1 FROM STRING_SPLIT(REPLACE(@list, CONCAT(N' and ', @N - @shown, N' more'), N''), N';') v
              WHERE LTRIM(v.value) NOT LIKE N'QA3 Long ___ x%x: Salary' OR LEN(LTRIM(v.value)) <> 158)
    BEGIN SET @fails += 1; RAISERROR('13 M2: %d people with long names are not listed as five whole ones, then "and N more" (%s).', 16, 1, @N, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('13: block M2 failed.', 16, 1);
GO

/* ======== S. a supplemental: a line edited after its generation is not sent to review ======== */
DECLARE @fails INT = 0, @Hr INT, @Run INT, @E INT, @x NVARCHAR(2048);
DECLARE @s TABLE (PayrollRunId INT, [Status] VARCHAR(12));
BEGIN TRAN;
SET @Hr = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 ORDER BY UserId);
SET @E = (SELECT TOP 1 EmployeeId FROM hr.EMPLOYEE WHERE IsDeleted = 0 AND IsExempt = 0 ORDER BY EmployeeId);
INSERT INTO payroll.PAYROLL_RUN (PeriodYearMonth, PeriodStart, PeriodEnd, PrimaryCurrency, Notes, CreatedByUserId, RunType, GeneratedAt)
VALUES ('2099-10', '2099-10-01', '2099-10-31', 'USD', N'QA3 130 supplemental', @Hr, 'Supplemental', DATEADD(MINUTE, -5, SYSUTCDATETIME()));
SET @Run = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, EmployeeId, Kind, [Action], ComponentName, CurrencyCode, OldAmount, NewAmount, Reason, ActedByUserId)
VALUES (@Run, @E, 'Line', 'Edited', N'Bonus', 'USD', 100, 80, N'QA3 130', @Hr);
BEGIN TRY EXEC payroll.usp_PayrollRun_SendToReviewChecked @PayrollRunId = @Run, @ActedByUserId = @Hr; END TRY BEGIN CATCH SET @x = ERROR_MESSAGE(); END CATCH;
IF @x IS NULL OR @x <> N'A change was saved after the run was last generated. Regenerate the run, check it, then send it to review.'
   OR (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run) <> 'Draft'
    BEGIN SET @fails += 1; RAISERROR('13 S: a supplemental with a line edited after its generation was sent to review (%s).', 16, 1, @x); END
IF @@TRANCOUNT > 0 ROLLBACK TRAN;
IF @fails > 0 RAISERROR('13: block S failed.', 16, 1);
ELSE PRINT 'ok 13_pay_basis_polish';
GO
