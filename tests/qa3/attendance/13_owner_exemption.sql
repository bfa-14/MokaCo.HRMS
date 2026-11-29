/* Script 124 (docs/124_owner_exemption.sql) - "NO SALARY, ATTENDANCE OR ROSTER" (hr.EMPLOYEE.IsExempt).
   1  Turning it on removes what is not paid, in one transaction: roster rows, EVERY attendance day with its
      anomalies (a day with a correction request goes too - pending or long closed - with its corrections; an open
      "wrong day" report is closed, an answered one no longer points at the removed correction), the payslip of a
      Draft run (the run reads out of date until it is regenerated); raw punches stay, marked processed; the roster
      month stays "not changed since approval". Readiness then ignores everything of the person: punches, the
      quarantined punches of their PIN, anomalies, corrections, exit variances, rostered days with no record, days
      not on the roster. A regenerate makes no payslip; a new punch makes no attendance day; a stale non-manual day
      is removed by the day rule; the generators skip the person; the one-cell roster writer and the manual writer
      refuse by name.
   2  The roster table: a stray row of the person (written before the setting) can still be removed through the
      Roster page's delete; a writer that skips the guard is refused by name by the table's trigger, an INSERT or an
      UPDATE that moves a row to the person or changes theirs; a touch that changes nothing passes; a manager of another
      branch is told only that they may not plan it (not the person's setting).
   3  The supplemental run: production's generator still makes the person a payslip from an adjustment, and
      payroll.usp_PayrollRun_DropExemptPayslips (the API runs it right after) takes it out; a run that still holds one
      is never approved; a supplemental is not made for the person's adjustments alone.
   4  The change log: who and when, on and off, a no-op logs nothing; the readers (employee list, gaps, Daily
      attendance, worked without roster, the leave year) leave the person out. (The leader candidates, the worked time
      calendar, the leave overlay and the raw punch list are read through the API, which leaves the person out of
      them: tested in EmployeeExemptTests.)
   5  The refusals: without the permission EMP_EXEMPT_SET; a change or a delete of the log.
   Each phase runs in its own transaction, rolled back. Seeded rows start with 'QA3 ' (users 'qa3.ex.*'); payroll
   uses the periods 2099-08 and 2098-07. Runs on a dev database with every numbered script up to 124.
   sqlcmd -I -b -i tests/qa3/attendance/13_owner_exemption.sql   ->  prints 'ok 13_owner_exemption_clean',
   'ok 13_owner_exemption_roster_writers', 'ok 13_owner_exemption_supplemental', 'ok 13_owner_exemption_log',
   'ok 13_owner_exemption_refusals' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;

/* ======================================== 1. turning it on cleans what is not paid ======================================== */
BEGIN TRAN;
DECLARE @fails INT = 0, @err NVARCHAR(2000), @m NVARCHAR(2000), @n INT, @n2 INT, @Hr INT, @B INT, @S INT, @Dev INT, @Basic INT,
        @O INT, @W INT, @Run INT, @d DATE, @UAllowed INT, @RAllowed INT, @lc0 DATETIME2, @raw0 INT, @Att2 BIGINT, @Att4 BIGINT, @Rep INT,
        @Corr4 INT, @Rep4 INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @x TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT,
                  PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
DECLARE @bulk TABLE (EmployeesProcessed INT, RowsInserted INT);
DECLARE @copy TABLE (RowsInserted INT);
DECLARE @up TABLE (ShiftAssignmentId INT);
DECLARE @b0 TABLE (UnprocessedPunches INT, UnresolvedPinPunches INT, OpenAnomalies INT, PendingCorrections INT, RosteredDaysWithNoRecord INT,
                   UndecidedExitVariances INT, UndecidedAnomalies INT, UndecidedUnrosteredDays INT);
DECLARE @b1 TABLE (UnprocessedPunches INT, UnresolvedPinPunches INT, OpenAnomalies INT, PendingCorrections INT, RosteredDaysWithNoRecord INT,
                   UndecidedExitVariances INT, UndecidedAnomalies INT, UndecidedUnrosteredDays INT);

SET @Hr = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 OR payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 ORDER BY UserId);
UPDATE core.SETTING SET SettingValue = '26' WHERE SettingKey = 'StandardWorkingDaysPerMonth';
UPDATE hr.APPROVAL_TIER SET MinBasicSalary = NULL, MaxBasicSalary = NULL;
SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
IF COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NULL OR OBJECT_ID('hr.usp_Employee_SetExempt') IS NULL
    BEGIN SET @fails += 1; RAISERROR('13: hr.EMPLOYEE.IsExempt or hr.usp_Employee_SetExempt is missing (is script 124 applied?).', 16, 1); END

INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
VALUES (N'QA3 Exempt 08-16', '08:00', '16:00', NULL, 0, 0, 1);
SET @S = SCOPE_IDENTITY();
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name]) VALUES (CONCAT('QA3-EX-', @B), @B, N'QA3 exempt device');
SET @Dev = SCOPE_IDENTITY();
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt, LastChangedUtc)
VALUES (@B, '2099-08-01', 'Approved', '2026-01-01', '2025-12-31');
SET @lc0 = '2025-12-31';
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
SELECT @B, (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId), (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId), v.N, '2020-01-01'
FROM (VALUES (N'QA3 Exempt Owner'), (N'QA3 Exempt Worker')) v(N);
SET @O = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE BranchId = @B AND FullName = N'QA3 Exempt Owner');
SET @W = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE BranchId = @B AND FullName = N'QA3 Exempt Worker');
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
SELECT e.EmployeeId, @B, e.HireDate FROM hr.EMPLOYEE e WHERE e.BranchId = @B AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId);
INSERT INTO hr.SALARY_COMPONENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, EffectiveFrom)
VALUES (@O, @Basic, 2600, 'USD', '2020-01-01'), (@W, @Basic, 2600, 'USD', '2020-01-01');
INSERT INTO attendance.EMPLOYEE_DEVICE (EmployeeId, DeviceId, EnrollPin) VALUES (@O, @Dev, 'QA3EX1');

/* who may: a role holding EMP_EXEMPT_SET */
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.ex.allowed', N'x', 1);
SET @UAllowed = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.ex.allowed');
INSERT INTO security.[ROLE] (Name) VALUES (N'QA3 Exempt Setter'); SET @RAllowed = SCOPE_IDENTITY();
INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId) SELECT @RAllowed, PermissionId FROM security.PERMISSION WHERE Code = 'EMP_EXEMPT_SET';
INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@UAllowed, @RAllowed);
/* what the roles grant: since script 126 the Owner and Admin hold every code with no ticked row (its view), before it
   124's ticked rows */
DECLARE @exHolders INT, @exSql NVARCHAR(MAX) = CONCAT(N'SELECT @n = COUNT(DISTINCT r.Name) FROM ',
    IIF(OBJECT_ID('security.vw_RolePermissionEffective') IS NOT NULL, N'security.vw_RolePermissionEffective', N'security.ROLE_PERMISSION'),
    N' rp JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId JOIN security.[ROLE] r ON r.RoleId = rp.RoleId',
    N' WHERE p.Code = ''EMP_EXEMPT_SET'' AND r.Name IN (N''Owner'', N''Admin'')');
EXEC sp_executesql @exSql, N'@n INT OUTPUT', @n = @exHolders OUTPUT;
IF @exHolders < 2
    BEGIN SET @fails += 1; RAISERROR('13: EMP_EXEMPT_SET is not granted to the roles Owner and Admin.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'EMP_EXEMPT_SET' AND Module = 'HR')
    BEGIN SET @fails += 1; RAISERROR('13: EMP_EXEMPT_SET is not on the HR card of the permission catalogue.', 16, 1); END

/* both rostered 1-5 August, every day recorded and clean: the run can be made, and pays both */
SET @d = '2099-08-01';
WHILE @d <= '2099-08-05'
BEGIN
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@O, @S, @d, 0), (@W, @S, @d, 0);
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, ShiftAssignmentId, [Status], DayFraction, ShortfallMinutes, StandardMinutes, WorkedMinutes, [Source], BranchId)
    SELECT sa.EmployeeId, @d, sa.ShiftAssignmentId, 'Present', 1, 0, 480, 480, 'Device', @B
    FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.WorkDate = @d AND sa.EmployeeId IN (@O, @W);
    SET @d = DATEADD(DAY, 1, @d);
END
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2099-08', @CreatedByUserId = @Hr, @Notes = N'QA3 exempt', @AsOfDate = '2099-09-02';
SET @Run = (SELECT PayrollRunId FROM @c);
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-09-02';
IF NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @O)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: before the setting the draft run should pay both people.', 16, 1); END

INSERT INTO @b0 SELECT UnprocessedPunches, UnresolvedPinPunches, OpenAnomalies, PendingCorrections, RosteredDaysWithNoRecord,
                       UndecidedExitVariances, UndecidedAnomalies, UndecidedUnrosteredDays
                FROM attendance.fn_PayrollReadiness('2099-08', '2099-09-02');

/* then everything that holds payroll back, all of it the owner's: an undecided anomaly (3rd), an exit variance (4th), a
   correction waiting (2nd), a rostered day with no record (9th), a punched day not on the roster (6th), a punch of his
   PIN that reached no employee, and a punch not processed yet (8th). And what does not hold payroll back but is still
   his: a correction rejected long ago (4th) and a "wrong day" report still open (5th). */
UPDATE attendance.ATTENDANCE_RECORD SET HasAnomaly = 1, LateMinutes = 25 WHERE EmployeeId = @O AND WorkDate = '2099-08-03';
INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type], [Minutes])
SELECT AttendanceId, @O, WorkDate, 'LateArrival', 25 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = '2099-08-03';
UPDATE attendance.ATTENDANCE_RECORD SET ExitVarianceMinutes = 20, ExitVarianceDisposition = NULL WHERE EmployeeId = @O AND WorkDate = '2099-08-04';
SET @Att2 = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = '2099-08-02');
SET @Att4 = (SELECT AttendanceId FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = '2099-08-04');
INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, Reason, ApprovalStatus) VALUES (@Att2, @Hr, N'QA3 exempt correction', 'Pending');
INSERT INTO attendance.ATTENDANCE_CORRECTION (AttendanceId, RequestedBy, Reason, ApprovalStatus) VALUES (@Att4, @Hr, N'QA3 exempt old correction', 'Rejected');
SET @Corr4 = SCOPE_IDENTITY();
INSERT INTO attendance.DAY_REPORT (EmployeeId, WorkDate, [Message], ReportedByUserId) VALUES (@O, '2099-08-05', N'QA3 exempt wrong day', @Hr);
SET @Rep = SCOPE_IDENTITY();
/* a "wrong day" report answered long ago by the old correction of the 4th: it must not point at a removed correction */
INSERT INTO attendance.DAY_REPORT (EmployeeId, WorkDate, [Message], ReportedByUserId, [Status], DecidedByUserId, DecidedAtUtc, CorrectionId)
VALUES (@O, '2099-08-04', N'QA3 exempt wrong day answered', @Hr, 'Accepted', @Hr, SYSUTCDATETIME(), @Corr4);
SET @Rep4 = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@O, @S, '2099-08-09', 0);
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
VALUES (@Dev, 'QA3EX1', @O,   '2099-08-06T08:01:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 1),
       (@Dev, 'QA3EX1', @O,   '2099-08-06T16:05:00', 1, 'Device', CONVERT(VARCHAR(64), NEWID()), 1),
       (@Dev, 'QA3EX1', NULL, '2099-08-06T12:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 0),
       (@Dev, 'QA3EX1', @O,   '2099-08-08T08:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 0);
SET @raw0 = (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG WHERE DeviceId = @Dev);
/* the trigger stamped the month when the 9th was added: the stamp as it is now is what must stay */
SET @lc0 = (SELECT LastChangedUtc FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = '2099-08-01');

INSERT INTO @b1 SELECT UnprocessedPunches, UnresolvedPinPunches, OpenAnomalies, PendingCorrections, RosteredDaysWithNoRecord,
                       UndecidedExitVariances, UndecidedAnomalies, UndecidedUnrosteredDays
                FROM attendance.fn_PayrollReadiness('2099-08', '2099-09-02');
SET @m = (SELECT CONCAT(b1.UnprocessedPunches - b0.UnprocessedPunches, ',', b1.UnresolvedPinPunches - b0.UnresolvedPinPunches, ',',
                        b1.OpenAnomalies - b0.OpenAnomalies, ',', b1.PendingCorrections - b0.PendingCorrections, ',',
                        b1.RosteredDaysWithNoRecord - b0.RosteredDaysWithNoRecord, ',', b1.UndecidedExitVariances - b0.UndecidedExitVariances, ',',
                        b1.UndecidedAnomalies - b0.UndecidedAnomalies, ',', b1.UndecidedUnrosteredDays - b0.UndecidedUnrosteredDays)
          FROM @b0 b0 CROSS JOIN @b1 b1);
/* the days not on the roster: the 6th, and the 8th (its punch is not processed yet, and it has no row either) */
IF @m <> '1,1,1,1,1,1,1,2'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: before the setting, each of the owner''s blockers should count in readiness (two days not on the roster); got ', @m); RAISERROR(@m, 16, 1); END

/* ---- turn it on ---- */
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1, @CallerUserId = @UAllowed, @Note = N'QA3 the owner';
SET @m = (SELECT CONCAT(IsExempt, Changed, '|', RosterDaysRemoved, '|', AttendanceDaysRemoved, '|', RequestsClosed, '|', PayslipsRemoved, '|',
                        RunsOutOfDate, '|', PunchesSetAside) FROM @x);
IF ISNULL(@m, '') <> '11|6|5|3|1|1|1'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: turning it on should remove 6 roster days and 5 attendance days, close 3 requests (2 corrections, 1 report), remove 1 payslip, put 1 run out of date and set 1 punch aside; got ', ISNULL(@m, 'nothing')); RAISERROR(@m, 16, 1); END
IF (SELECT IsExempt FROM hr.EMPLOYEE WHERE EmployeeId = @O) <> 1
    BEGIN SET @fails += 1; RAISERROR('13: the setting is not stored on the employee.', 16, 1); END
/* nothing of his is left: a day with a correction (pending or closed) went with the rest */
IF EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: a roster row of the owner is still there (a day with a correction request must not keep it).', 16, 1); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: an attendance day of the owner is still there (a day with a correction request must go too).', 16, 1); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION WHERE AttendanceId IN (@Att2, @Att4))
    BEGIN SET @fails += 1; RAISERROR('13: a correction request of a removed day is still there.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.DAY_REPORT WHERE ReportId = @Rep AND [Status] = 'Rejected' AND DecidedAtUtc IS NOT NULL
                 AND DecisionNote = N'Closed: the employee is set to "No salary, attendance or roster".')
    BEGIN SET @fails += 1; RAISERROR('13: the owner''s open "wrong day" report should be closed, with a note.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM attendance.DAY_REPORT WHERE ReportId = @Rep4 AND [Status] = 'Accepted' AND CorrectionId IS NULL)
    BEGIN SET @fails += 1; RAISERROR('13: the answered "wrong day" report should stay Accepted and stop pointing at the removed correction.', 16, 1); END
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: an anomaly of the owner is still there.', 16, 1); END
IF (SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @W) <> 5 OR (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @W) <> 5
    BEGIN SET @fails += 1; RAISERROR('13: the worker''s roster or attendance was touched.', 16, 1); END
IF (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG WHERE DeviceId = @Dev) <> @raw0
   OR EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @O AND IsProcessed = 0)
    BEGIN SET @fails += 1; RAISERROR('13: the raw punches should all stay, the owner''s marked processed.', 16, 1); END
IF ISNULL((SELECT LastChangedUtc FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = '2099-08-01'), '19000101') <> ISNULL(@lc0, '19000101')
    BEGIN SET @fails += 1; RAISERROR('13: removing the owner''s roster marked the approved month as changed since approval.', 16, 1); END
IF EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @O)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: the owner''s draft payslip should be gone and the worker''s kept.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run))
    BEGIN SET @fails += 1; RAISERROR('13: the run should read out of date after the owner''s payslip was removed.', 16, 1); END
IF EXISTS (SELECT 1 FROM payroll.fn_RunEmployees(@Run) WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: the owner still belongs in the run.', 16, 1); END
IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_EXEMPT_LOG WHERE EmployeeId = @O AND IsExempt = 1 AND ChangedByUserId = @UAllowed AND Note = N'QA3 the owner'
                 AND RosterDaysRemoved = 6 AND AttendanceDaysRemoved = 5 AND RequestsClosed = 3 AND PayslipsRemoved = 1)
    BEGIN SET @fails += 1; RAISERROR('13: the change is not in the log with who, the note and what was removed.', 16, 1); END
IF EXISTS (SELECT 1 FROM attendance.fn_UnrosteredDays('2099-08-01', '2099-08-31') WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: a punched day of the owner is still a day to decide.', 16, 1); END

/* readiness: back to what it was before the owner's blockers */
SET @m = (SELECT CONCAT(r.UnprocessedPunches - b0.UnprocessedPunches, ',', r.UnresolvedPinPunches - b0.UnresolvedPinPunches, ',',
                        r.OpenAnomalies - b0.OpenAnomalies, ',', r.PendingCorrections - b0.PendingCorrections, ',',
                        r.RosteredDaysWithNoRecord - b0.RosteredDaysWithNoRecord, ',', r.UndecidedExitVariances - b0.UndecidedExitVariances, ',',
                        r.UndecidedAnomalies - b0.UndecidedAnomalies, ',', r.UndecidedUnrosteredDays - b0.UndecidedUnrosteredDays)
          FROM @b0 b0 CROSS JOIN attendance.fn_PayrollReadiness('2099-08', '2099-09-02') r);
IF @m <> '0,0,0,0,0,0,0,0'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: after the setting nothing of the owner should count in readiness; got ', @m); RAISERROR(@m, 16, 1); END

/* a regenerate pays the worker only, and the run is up to date again */
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_Generate @PayrollRunId = @Run, @ActedByUserId = @Hr, @AsOfDate = '2099-09-02';
IF EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @O)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Run AND EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: the regenerated run should pay the worker and not the owner.', 16, 1); END
IF EXISTS (SELECT 1 FROM payroll.fn_RunStaleness(@Run) WHERE EmployeeId IN (@O, @W) OR EmployeeId IS NULL)
    BEGIN SET @fails += 1; RAISERROR('13: the regenerated run still reads out of date.', 16, 1); END

/* a new punch makes no attendance day; a stale non-manual day of his is removed by the day rule */
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
VALUES (@Dev, 'QA3EX1', @O, '2099-08-07T08:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 0),
       (@Dev, 'QA3EX1', @O, '2099-08-07T16:00:00', 1, 'Device', CONVERT(VARCHAR(64), NEWID()), 0);
EXEC attendance.usp_Attendance_ProcessRawLogs @WorkDate = '2099-08-07', @Quiet = 1;
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = '2099-08-07')
   OR EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @O AND IsProcessed = 0)
    BEGIN SET @fails += 1; RAISERROR('13: a new punch of the owner made an attendance day, or was left unprocessed.', 16, 1); END
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, [Source], BranchId)
VALUES (@O, '2099-08-11', 'Present', 1, 480, 480, 'Device', @B);
EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @O, @WorkDate = '2099-08-11';
IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = '2099-08-11')
    BEGIN SET @fails += 1; RAISERROR('13: the day rule kept a non-manual day of the owner.', 16, 1); END

/* the generators skip him (no refusal): a range for both, a copied month */
SET @m = CONCAT(@O, ',', @W);
INSERT INTO @bulk EXEC attendance.usp_ShiftAssignment_GenerateRange_Bulk @EmployeeIds = @m, @FromDate = '2099-08-20', @ToDate = '2099-08-22', @ShiftId = @S,
     @Weekdays = '1111111', @BranchId = @B;
IF (SELECT RowsInserted FROM @bulk) <> 3 OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @O AND WorkDate >= '2099-08-20')
    BEGIN SET @fails += 1; RAISERROR('13: generating a range for both should roster the worker''s 3 days and none of the owner''s.', 16, 1); END
INSERT INTO @copy EXEC attendance.usp_ShiftAssignment_CopyPeriod @SourceYearMonth = '2099-08', @TargetYearMonth = '2099-09', @BranchId = @B;
IF EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @O AND WorkDate >= '2099-09-01')
   OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @W AND WorkDate >= '2099-09-01')
    BEGIN SET @fails += 1; RAISERROR('13: copying the month should roster the worker in September and not the owner.', 16, 1); END

/* the refusals (last: a refusal may leave the transaction uncommittable) */
SET @err = NULL;
BEGIN TRY INSERT INTO @up EXEC attendance.usp_ShiftAssignment_Upsert @EmployeeId = @O, @WorkDate = '2099-08-25', @ShiftId = @S; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'QA3 Exempt Owner has no roster: the employee is set to "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: rostering the owner on one day: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
SET @err = NULL;
BEGIN TRY EXEC attendance.usp_Attendance_ManualUpsert @EmployeeId = @O, @WorkDate = '2099-08-26', @FirstInUtc = '2099-08-26T08:00:00', @LastOutUtc = '2099-08-26T16:00:00', @Quiet = 1; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'QA3 Exempt Owner has no attendance: the employee is set to "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: a manual day for the owner: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END

IF XACT_STATE() <> 0 ROLLBACK TRAN;
IF @fails = 0 PRINT 'ok 13_owner_exemption_clean';
GO

/* ======================================== 2. the roster table: removal passes, every other writer is refused ======================================== */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
BEGIN TRAN;
DECLARE @fails INT = 0, @err NVARCHAR(2000), @m NVARCHAR(2000), @rc INT, @B INT, @B2 INT, @S INT, @O INT, @W INT, @Mgr INT, @UMgr INT,
        @Dep INT, @Pos INT, @Stray1 INT, @Stray2 INT, @WRow INT;
DECLARE @up TABLE (ShiftAssignmentId INT);
SET @Dep = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
SET @Pos = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Roster Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Other Branch', 1); SET @B2 = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
VALUES (N'QA3 Exempt R 08-16', '08:00', '16:00', NULL, 0, 0, 1);
SET @S = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt R Owner', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt R Worker', '2020-01-01');
SET @W = SCOPE_IDENTITY();
/* the manager of ANOTHER branch, who sees only their own branch */
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.ex.mgr', N'x', 1);
SET @UMgr = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.ex.mgr');
INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@UMgr, @B2, @Dep, @Pos, N'QA3 Exempt R Manager', '2020-01-01');
SET @Mgr = SCOPE_IDENTITY();
UPDATE hr.BRANCH SET ManagerEmployeeId = @Mgr WHERE BranchId = @B2;
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom)
SELECT e.EmployeeId, e.BranchId, e.HireDate FROM hr.EMPLOYEE e WHERE e.EmployeeId IN (@O, @W, @Mgr)
  AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId);

/* two roster rows of his written just before the setting (a writer racing the clean-up): stray rows */
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@O, @S, '2099-11-02', 0); SET @Stray1 = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@O, @S, '2099-11-03', 0); SET @Stray2 = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@W, @S, '2099-11-02', 0); SET @WRow = SCOPE_IDENTITY();
UPDATE hr.EMPLOYEE SET IsExempt = 1 WHERE EmployeeId = @O;

/* the Roster page's delete removes a stray row of his (it used to be refused by name) */
SET @err = NULL;
BEGIN TRY EXEC @rc = attendance.usp_ShiftAssignment_Delete @ShiftAssignmentId = @Stray1, @CallerUserId = NULL; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF @err IS NOT NULL OR @rc <> 0 OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE ShiftAssignmentId = @Stray1)
    BEGIN SET @fails += 1; SET @m = CONCAT('13: removing a stray roster row of the owner: ', ISNULL(@err, CONCAT('rc=', @rc))); RAISERROR(@m, 16, 1); END
/* a touch that changes nothing that matters passes (the change-stamp trigger does exactly this) */
SET @err = NULL;
BEGIN TRY UPDATE attendance.SHIFT_ASSIGNMENT SET ModifiedUtc = SYSUTCDATETIME() WHERE ShiftAssignmentId = @Stray2; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF @err IS NOT NULL
    BEGIN SET @fails += 1; SET @m = CONCAT('13: stamping a stray row of the owner was refused: ', @err); RAISERROR(@m, 16, 1); END

/* a manager of another branch is told only that (not the person's name or setting) */
SET @err = NULL;
BEGIN TRY INSERT INTO @up EXEC attendance.usp_ShiftAssignment_Upsert @EmployeeId = @O, @WorkDate = '2099-11-10', @ShiftId = @S, @CallerUserId = @UMgr; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'You can only plan rosters for the branches you manage.'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: a manager of another branch rostering the owner: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
/* the system (or HR) is told why, by name */
SET @err = NULL;
BEGIN TRY INSERT INTO @up EXEC attendance.usp_ShiftAssignment_Upsert @EmployeeId = @O, @WorkDate = '2099-11-10', @ShiftId = @S, @CallerUserId = NULL; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'QA3 Exempt R Owner has no roster: the employee is set to "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: rostering the owner through the one-cell writer: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
/* a writer that skips the guard (a rebuild, a swap, an import) is refused by the table, by name (last: it ends the transaction) */
SET @err = NULL;
BEGIN TRY INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@W, @S, '2099-11-04', 0), (@O, @S, '2099-11-04', 0); END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'QA3 Exempt R Owner has no roster: the employee is set to "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: a direct INSERT of a roster row for the owner: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() = 1 AND EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE WorkDate = '2099-11-04' AND EmployeeId IN (@O, @W))
    BEGIN SET @fails += 1; RAISERROR('13: a refused INSERT left rows behind.', 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* an UPDATE that moves somebody's row to him, or changes the shift of his, is refused the same way */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Roster Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
VALUES (N'QA3 Exempt R 08-16', '08:00', '16:00', NULL, 0, 0, 1);
SET @S = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt R Owner', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt R Worker', '2020-01-01');
SET @W = SCOPE_IDENTITY();
INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@W, @S, '2099-11-05', 0); SET @WRow = SCOPE_IDENTITY();
UPDATE hr.EMPLOYEE SET IsExempt = 1 WHERE EmployeeId = @O;
SET @err = NULL;
BEGIN TRY UPDATE attendance.SHIFT_ASSIGNMENT SET EmployeeId = @O WHERE ShiftAssignmentId = @WRow; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'QA3 Exempt R Owner has no roster: the employee is set to "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: moving a roster row to the owner: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

IF @fails = 0 PRINT 'ok 13_owner_exemption_roster_writers';
GO

/* ======================================== 3. the supplemental run pays nobody exempt ======================================== */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
BEGIN TRAN;
DECLARE @fails INT = 0, @err NVARCHAR(2000), @m NVARCHAR(2000), @Hr INT, @Owner INT, @Basic INT, @B INT, @O INT, @W INT, @Dep INT, @Pos INT,
        @Sup INT, @AdjO INT, @had INT;
DECLARE @c TABLE (PayrollRunId INT, PeriodYearMonth CHAR(7), [Status] VARCHAR(12), PrimaryCurrency CHAR(3), RunType VARCHAR(12));
DECLARE @g TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT);
DECLARE @dr TABLE (PayrollRunId INT, PayslipCount INT, PayslipsWithWarnings INT, PayslipsRemoved INT);
DECLARE @x TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT,
                  PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
DECLARE @a TABLE (PayrollRunId INT, [Status] VARCHAR(12), LockedAt DATETIME2);
SET @Hr = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'HR') = 1 OR payroll.fn_UserHasRole(u.UserId, N'Admin') = 1 ORDER BY UserId);
SET @Owner = (SELECT TOP 1 UserId FROM security.[USER] u WHERE payroll.fn_UserHasRole(u.UserId, N'Owner') = 1 ORDER BY UserId);
SET @Basic = (SELECT ComponentTypeId FROM hr.COMPONENT_TYPE WHERE SystemCode = 'BASIC');
SET @Dep = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
SET @Pos = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Sup Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Sup Owner', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Sup Worker', '2020-01-01');
SET @W = SCOPE_IDENTITY();
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1;
/* an adjustment signed for each later (a company-wide bonus gives the owner one too) */
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
VALUES (@O, @Basic, 100, 'USD', '2098-07', N'QA3 exempt bonus', @Hr);
SET @AdjO = SCOPE_IDENTITY();
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
VALUES (@W, @Basic, 50, 'USD', '2098-07', N'QA3 exempt bonus', @Hr);
INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2098-07', @CreatedByUserId = @Hr, @Notes = N'QA3 exempt sup', @RunType = 'Supplemental', @AsOfDate = '2099-09-02';
SET @Sup = (SELECT PayrollRunId FROM @c);
IF @Sup IS NULL
    BEGIN SET @fails += 1; RAISERROR('13: the supplemental run was not created.', 16, 1); END

/* production's generator (not redefined) pays whoever has an adjustment - the owner too ... */
INSERT INTO @g EXEC payroll.usp_PayrollRun_GenerateSupplemental @PayrollRunId = @Sup, @ActedByUserId = @Hr;
SET @had = (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @O);
IF @had = 0
    PRINT '13: (note) this database''s supplemental generator already leaves the owner out';
/* ... and what the API runs right after it, in the same transaction, takes his payslip out; the worker's stays */
INSERT INTO @dr EXEC payroll.usp_PayrollRun_DropExemptPayslips @PayrollRunId = @Sup, @ActedByUserId = @Hr;
IF EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @O)
   OR NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: after the supplemental is generated the owner''s payslip should be gone and the worker''s kept.', 16, 1); END
/* the answer replaces the generator's: the run's payslips now, and how many were left out */
SET @m = (SELECT CONCAT(PayrollRunId, '|', PayslipCount, '|', PayslipsRemoved) FROM @dr);
IF ISNULL(@m, '') <> CONCAT(@Sup, '|', (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup), '|', @had)
    BEGIN SET @fails += 1; SET @m = CONCAT('13: the answer should give the run''s payslips now and how many were left out; got ', ISNULL(@m, 'nothing')); RAISERROR(@m, 16, 1); END
IF (SELECT AppliedToPayslipId FROM payroll.PAYROLL_ADJUSTMENT WHERE PayrollAdjustmentId = @AdjO) IS NOT NULL
    BEGIN SET @fails += 1; RAISERROR('13: the owner''s adjustment should stay unpaid.', 16, 1); END

/* a run that still holds his payslip (generated outside the application) is never approved (last: Approve refuses with
   XACT_ABORT on, which leaves the transaction uncommittable) */
DELETE FROM @g;
INSERT INTO @g EXEC payroll.usp_PayrollRun_GenerateSupplemental @PayrollRunId = @Sup, @ActedByUserId = @Hr;
IF NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP WHERE PayrollRunId = @Sup AND EmployeeId = @O)
    INSERT INTO payroll.PAYSLIP (PayrollRunId, EmployeeId, EmployeeName) VALUES (@Sup, @O, N'QA3 Exempt Sup Owner');
UPDATE payroll.PAYROLL_RUN SET [Status] = 'Review' WHERE PayrollRunId = @Sup;        -- what usp_PayrollRun_SendToReview does
SET @err = NULL;
BEGIN TRY INSERT INTO @a EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = @Sup, @ActedByUserId = @Owner; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'This run pays somebody set to "No salary, attendance or roster" (QA3 Exempt Sup Owner). Regenerate the run, then approve it.'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: approving a run that pays the owner: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* a supplemental is not made for the owner's adjustments alone */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Sup Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Sup Owner', '2020-01-01');
SET @O = SCOPE_IDENTITY();
DELETE FROM @x;
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1;
INSERT INTO payroll.PAYROLL_ADJUSTMENT (EmployeeId, ComponentTypeId, Amount, CurrencyCode, TargetPeriod, Reason, CreatedByUserId)
VALUES (@O, @Basic, 100, 'USD', '2098-06', N'QA3 exempt bonus', @Hr);
IF NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_ADJUSTMENT WHERE TargetPeriod = '2098-06' AND AppliedToPayslipId IS NULL AND EmployeeId <> @O)
BEGIN
    SET @err = NULL;
    DELETE FROM @c;
    BEGIN TRY INSERT INTO @c EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = '2098-06', @CreatedByUserId = @Hr, @RunType = 'Supplemental', @AsOfDate = '2099-09-02'; END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@err, N'') <> N'No approved, unpaid adjustments target 2098-06. There is nothing for a supplemental to pay.'
        BEGIN SET @fails += 1; SET @m = CONCAT('13: a supplemental for the owner''s adjustment alone: ', ISNULL(@err, 'created')); RAISERROR(@m, 16, 1); END
END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

IF @fails = 0 PRINT 'ok 13_owner_exemption_supplemental';
GO

/* ======================================== 4. the log, on and off, and the readers ======================================== */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
BEGIN TRAN;
DECLARE @fails INT = 0, @m NVARCHAR(2000), @B INT, @O INT, @W INT, @U INT, @R INT, @Dep INT, @Pos INT, @Year INT, @Dev INT;
DECLARE @x TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT,
                  PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
DECLARE @h TABLE (ExemptLogId INT, EmployeeId INT, IsExempt BIT, ChangedAtUtc DATETIME2, ChangedByUserId INT, ChangedByName NVARCHAR(300), Note NVARCHAR(400),
                  RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT, PayslipsRemoved INT);
/* IsExempt is the LAST column: a caller that reads the list by position keeps the columns it had */
DECLARE @all TABLE (EmployeeId INT, FullName NVARCHAR(300), NationalId VARCHAR(50), NssfNumber VARCHAR(50), HireDate DATE, TerminationDate DATE,
                    ApprovalTier INT, Branch NVARCHAR(200), Department NVARCHAR(200), Position NVARCHAR(200), IsExempt BIT);
DECLARE @gaps TABLE (EmployeeId INT, FullName NVARCHAR(150), WorkDate DATE, BranchId INT);
DECLARE @wr TABLE (EmployeeId INT, EmployeeName NVARCHAR(200), BranchId INT, BranchName NVARCHAR(200), WorkDate DATE, FirstPunch DATETIME2, LastPunch DATETIME2, PunchCount INT, WorkedMinutes INT);
DECLARE @opened TABLE (LeaveTypeName NVARCHAR(60), EmployeesOpened INT, DaysGranted DECIMAL(9,2), ProratedEmployees INT, DaysCarriedOver DECIMAL(9,2), DaysExpired DECIMAL(9,2));
SET @Dep = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
SET @Pos = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);

INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Log Branch', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.ex.hr', N'x', 1);
SET @U = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.ex.hr');
INSERT INTO security.[ROLE] (Name) VALUES (N'QA3 Exempt Log Setter'); SET @R = SCOPE_IDENTITY();
INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId) SELECT @R, PermissionId FROM security.PERMISSION WHERE Code = 'EMP_EXEMPT_SET';
INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@U, @R);
INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate)
VALUES (@U, @B, @Dep, @Pos, N'QA3 Exempt Log HR Officer', '2020-01-01'), (NULL, @B, @Dep, @Pos, N'QA3 Exempt Log Owner', '2020-01-01'),
       (NULL, @B, @Dep, @Pos, N'QA3 Exempt Log Worker', '2020-01-01');
SET @O = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Exempt Log Owner');
SET @W = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Exempt Log Worker');

/* on, on again (nothing), off, on */
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1, @CallerUserId = @U;
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1, @CallerUserId = @U;
IF (SELECT COUNT(*) FROM hr.EMPLOYEE_EXEMPT_LOG WHERE EmployeeId = @O) <> 1 OR (SELECT SUM(CAST(Changed AS INT)) FROM @x) <> 1
    BEGIN SET @fails += 1; RAISERROR('13: setting the value it already has should change and log nothing.', 16, 1); END
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 0, @CallerUserId = @U, @Note = N'  ';
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1, @CallerUserId = NULL, @Note = N'QA3 again';
INSERT INTO @h EXEC hr.usp_Employee_GetExemptHistory @EmployeeId = @O;
SET @m = (SELECT STRING_AGG(CONCAT(IsExempt, ':', ISNULL(ChangedByName, '-'), ':', ISNULL(Note, '-')), ' | ') WITHIN GROUP (ORDER BY ExemptLogId DESC) FROM @h);
IF ISNULL(@m, '') <> '1:-:QA3 again | 0:QA3 Exempt Log HR Officer:- | 1:QA3 Exempt Log HR Officer:-'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: the history should list on, off, on - newest first, with who and the note; got ', ISNULL(@m, 'nothing')); RAISERROR(@m, 16, 1); END

/* the readers */
INSERT INTO @all EXEC hr.usp_Employee_GetAll @CallerUserId = NULL;
IF NOT EXISTS (SELECT 1 FROM @all WHERE EmployeeId = @O AND IsExempt = 1) OR NOT EXISTS (SELECT 1 FROM @all WHERE EmployeeId = @W AND IsExempt = 0)
    BEGIN SET @fails += 1; RAISERROR('13: the employee list does not say who is exempt.', 16, 1); END
INSERT INTO @gaps EXEC attendance.usp_ShiftAssignment_GetGaps @FromDate = '2099-10-01', @ToDate = '2099-10-03', @CallerUserId = NULL, @BranchId = @B;
IF EXISTS (SELECT 1 FROM @gaps WHERE EmployeeId = @O) OR (SELECT COUNT(*) FROM @gaps WHERE EmployeeId = @W) <> 3
    BEGIN SET @fails += 1; RAISERROR('13: the roster gaps should list the worker''s 3 days and never the owner.', 16, 1); END

/* a day of his already stored (a paid one, say) is not shown on Daily attendance; nor is a punched day not on the roster */
INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, [Status], DayFraction, StandardMinutes, WorkedMinutes, [Source], BranchId)
VALUES (@O, '2099-10-05', 'Present', 1, 480, 480, 'Device', @B), (@W, '2099-10-05', 'Present', 1, 480, 480, 'Device', @B);
DECLARE @rows TABLE (AttendanceId BIGINT, EmployeeId INT, FullName NVARCHAR(300), WorkDate DATE, FirstInUtc DATETIME2, LastOutUtc DATETIME2, PunchPairs INT,
                     WorkedMinutes INT, StandardMinutes INT, DayFraction DECIMAL(9,4), IsFullDay BIT, LateMinutes INT, OvertimeMinutes INT, ShortfallMinutes INT,
                     ExitActualMinutes INT, ExitApprovedMinutes INT, ExitVarianceMinutes INT, ExitLeaveMinutes INT, ExitVarianceDisposition VARCHAR(20),
                     [Status] VARCHAR(20), [Source] VARCHAR(20), IsManual BIT, HasAnomaly BIT, BranchId INT, BranchName NVARCHAR(200), HrNote NVARCHAR(300),
                     LateDeductMinutes INT, EarlyExitMinutes INT, CoveredMinutes INT, EarlyDeductMinutes INT, UndecidedAnomalies INT);
INSERT INTO @rows EXEC attendance.usp_Attendance_GetByDateRange @FromDate = '2099-10-05', @ToDate = '2099-10-05', @BranchId = @B, @CallerUserId = NULL;
IF EXISTS (SELECT 1 FROM @rows WHERE EmployeeId = @O) OR NOT EXISTS (SELECT 1 FROM @rows WHERE EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: Daily attendance should show the worker''s day and not the owner''s.', 16, 1); END
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@B, '2099-10-01', 'Approved', '2026-01-01');
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name]) VALUES (CONCAT('QA3-EXL-', @B), @B, N'QA3 exempt log device');
SET @Dev = SCOPE_IDENTITY();
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
VALUES (@Dev, 'QA3EXL1', @O, '2099-10-06T08:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 1),
       (@Dev, 'QA3EXL2', @W, '2099-10-06T08:00:00', 0, 'Device', CONVERT(VARCHAR(64), NEWID()), 1);
INSERT INTO @wr EXEC attendance.usp_Attendance_GetWorkedWithoutRoster @FromDate = '2099-10-06', @ToDate = '2099-10-06', @BranchId = @B;
IF EXISTS (SELECT 1 FROM @wr WHERE EmployeeId = @O) OR NOT EXISTS (SELECT 1 FROM @wr WHERE EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: "worked without roster" should list the worker and not the owner.', 16, 1); END

/* the leave year opens nothing for him (and something for the worker, when a leave type grants by tenure) */
SET @Year = YEAR(CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE));
INSERT INTO @opened EXEC hr.usp_LeaveYear_Open @Year = @Year, @ActedByUserId = @U, @EmployeeId = @O;
IF EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER WHERE EmployeeId = @O)
    BEGIN SET @fails += 1; RAISERROR('13: the leave year gave the owner an entitlement.', 16, 1); END
INSERT INTO @opened EXEC hr.usp_LeaveYear_Open @Year = @Year, @ActedByUserId = @U, @EmployeeId = @W;
IF EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER t JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId = t.LeaveTypeId AND lt.IsActive = 1)
   AND NOT EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER WHERE EmployeeId = @W)
    BEGIN SET @fails += 1; RAISERROR('13: the leave year should still open the worker''s year.', 16, 1); END

IF XACT_STATE() <> 0 ROLLBACK TRAN;
IF @fails = 0 PRINT 'ok 13_owner_exemption_log';
GO

/* ======================================== 5. the refusals, each in its own transaction ======================================== */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
DECLARE @fails INT = 0, @err NVARCHAR(2000), @m NVARCHAR(2000), @O INT, @U INT, @Dep INT, @Pos INT, @B INT;
DECLARE @x TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT,
                  PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
SET @Dep = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
SET @Pos = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);

/* without the permission (a role that sees everybody, but may not change this) */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Refusals', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Refused', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.ex.denied', N'x', 1);
SET @U = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.ex.denied');
INSERT INTO security.[ROLE] (Name) VALUES (N'QA3 Exempt Sees All');
INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId) SELECT SCOPE_IDENTITY(), PermissionId FROM security.PERMISSION WHERE Code IN ('EMP_VIEW_ALL', 'EMP_EDIT');
INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @U, RoleId FROM security.[ROLE] WHERE Name = N'QA3 Exempt Sees All';
SET @err = NULL;
BEGIN TRY INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1, @CallerUserId = @U; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'You do not have the permission to change "No salary, attendance or roster".'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: a user without EMP_EXEMPT_SET changing the setting: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* the log is never changed */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Refusals', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Logged', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1;
SET @err = NULL;
BEGIN TRY UPDATE hr.EMPLOYEE_EXEMPT_LOG SET IsExempt = 0 WHERE EmployeeId = @O; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') NOT LIKE N'The record of "No salary, attendance or roster" changes is kept for good%'
   OR (XACT_STATE() = 1 AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_EXEMPT_LOG WHERE EmployeeId = @O AND IsExempt = 1))
    BEGIN SET @fails += 1; SET @m = CONCAT('13: changing a row of the log: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* and never deleted */
BEGIN TRAN;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Exempt Refusals', 1); SET @B = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Exempt Logged', '2020-01-01');
SET @O = SCOPE_IDENTITY();
INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = @O, @IsExempt = 1;
SET @err = NULL;
BEGIN TRY DELETE FROM hr.EMPLOYEE_EXEMPT_LOG WHERE EmployeeId = @O; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') NOT LIKE N'The record of "No salary, attendance or roster" changes is kept for good%'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: deleting a row of the log: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

/* an unknown employee */
BEGIN TRAN;
SET @err = NULL;
BEGIN TRY INSERT INTO @x EXEC hr.usp_Employee_SetExempt @EmployeeId = -1, @IsExempt = 1; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
IF ISNULL(@err, N'') <> N'Employee not found.'
    BEGIN SET @fails += 1; SET @m = CONCAT('13: an unknown employee: ', ISNULL(@err, 'allowed')); RAISERROR(@m, 16, 1); END
IF XACT_STATE() <> 0 ROLLBACK TRAN;

IF @fails = 0 PRINT 'ok 13_owner_exemption_refusals';
GO
