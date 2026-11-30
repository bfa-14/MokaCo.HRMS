/* Script 114: the Worked time report measures a "not on roster" day (approved month, no roster row, no attendance day)
   from its punches EXACTLY as the processor measures a day with no shift. Each day below is measured by
   report.usp_Report_WorkedTime_PunchDaysByShift (script 117), then the month is taken off approval and attendance.usp_Attendance_ComputeDay
   builds the same day as a no-shift attendance day: worked minutes and the missing-punch flag must match.
   Both direction modes, a double press, a break, an odd number of punches, a single punch; a dismissed day is left out.
   Script 131 (report_parity): report.usp_Report_WorkedTime_PunchDaysRead reads the punches through
   attendance.fn_DayPunchRoles - on days with nothing placed it answers exactly what the 117 report answers, and on days
   with placements (an evening's out after midnight placed on the evening, a second press set aside, a punch read as an
   OUT or as an IN) exactly what the processor makes of them; both modes.
   Runs on a dev database with docs/113 and docs/114 applied (the second phase: docs/131), each phase inside a
   transaction that is rolled back.
   sqlcmd -I -b -i tests/qa3/attendance/11_worked_time_punch_days.sql   ->  prints 'ok 11_worked_time_punch_days' and
   'ok 11_worked_time_punch_days_read' */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
BEGIN TRAN;
DECLARE @fails INT = 0, @mode VARCHAR(20), @msg NVARCHAR(400);
DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
DECLARE @M DATE = '2026-09-01';
DECLARE @got TABLE (Mode VARCHAR(20), EmployeeId INT, WorkDate DATE, BranchId INT, FirstIn DATETIME2, LastOut DATETIME2, PunchCount INT, WorkedMinutes INT, MissingPunch BIT, StandardMinutes INT, RelatedShiftId INT);
DECLARE @one TABLE (EmployeeId INT, WorkDate DATE, BranchId INT, FirstIn DATETIME2, LastOut DATETIME2, PunchCount INT, WorkedMinutes INT, MissingPunch BIT, StandardMinutes INT, RelatedShiftId INT);

INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Punch Days', 1); DECLARE @B INT = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
VALUES (@B, @Dep, @Pos, N'QA3 Punch Days One', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Punch Days Two', '2020-01-01');
DECLARE @E1 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Punch Days One');
DECLARE @E2 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Punch Days Two');
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E1, @B, '2020-01-01'), (@E2, @B, '2020-01-01');
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name]) VALUES (CONCAT('QA3-PD-', @B), @B, N'QA3 punch days'); DECLARE @Dev INT = SCOPE_IDENTITY();
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status]) VALUES (@B, @M, 'Approved');

/* E1 day 8: in 08:00 (+ a double press 20 s later), out 12:00, in 12:45, out 17:10 -> 240 + 265 = 505, no missing punch
   E1 day 9: 09:00, 13:00, 14:00 -> odd: a missing punch
   E1 day 10: one punch only
   E2 day 8: keys sent by the terminal: in 07:30, in 07:35 (a second in), out 15:30 -> what each mode makes of it
   E2 day 9: punched, then dismissed by the branch manager -> not measured */
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash)
SELECT @Dev, 'QA3', p.E, p.T, p.K, 'Device', CONVERT(VARCHAR(64), NEWID())
FROM (VALUES (@E1, CAST('2026-09-08 08:00:00' AS DATETIME2), 0), (@E1, '2026-09-08 08:00:20', 0), (@E1, '2026-09-08 12:00', 1),
             (@E1, '2026-09-08 12:45', 0), (@E1, '2026-09-08 17:10', 1),
             (@E1, '2026-09-09 09:00', 0), (@E1, '2026-09-09 13:00', 1), (@E1, '2026-09-09 14:00', 0),
             (@E1, '2026-09-10 10:00', 0),
             (@E2, '2026-09-08 07:30', 0), (@E2, '2026-09-08 07:35', 0), (@E2, '2026-09-08 15:30', 1),
             (@E2, '2026-09-09 08:00', 0), (@E2, '2026-09-09 16:00', 1)) p (E, T, K);
INSERT INTO attendance.UNROSTERED_DAY_DECISION (EmployeeId, WorkDate, Decision, Note, PunchCount, FirstPunch, LastPunch, DecidedByUserId)
VALUES (@E2, '2026-09-09', 'Dismissed', N'QA3: came in to collect a payslip', 2, '2026-09-09 08:00', '2026-09-09 16:00', NULL);

/* script 117: a day is measured against the shift its first in fits - this test's own, so the figures do not depend
   on the database's shifts (a 30-minute break: a gap up to it is the break, a longer one is taken off whole) */
UPDATE attendance.SHIFT SET IsActive = 0;
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes) VALUES (N'QA3 PD 08-16', '08:00', '16:00', NULL, 0, 30);
DECLARE @Fit INT = SCOPE_IDENTITY();

IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes')
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDebounceMinutes', '1', 'int');
ELSE UPDATE core.SETTING SET SettingValue = '1' WHERE SettingKey = 'PunchDebounceMinutes';
IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode')
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDirectionMode', 'Alternate', 'string');

DECLARE modes CURSOR LOCAL FAST_FORWARD FOR SELECT m FROM (VALUES ('Alternate'), ('Device')) v (m);
OPEN modes; FETCH NEXT FROM modes INTO @mode;
WHILE @@FETCH_STATUS = 0
BEGIN
    UPDATE core.SETTING SET SettingValue = @mode WHERE SettingKey = 'PunchDirectionMode';
    DELETE FROM @one;
    INSERT INTO @one EXEC report.usp_Report_WorkedTime_PunchDaysByShift @From = '2026-09-01', @To = '2026-09-30', @EmployeeId = NULL;
    INSERT INTO @got SELECT @mode, * FROM @one WHERE EmployeeId IN (@E1, @E2);
    FETCH NEXT FROM modes INTO @mode;
END
CLOSE modes; DEALLOCATE modes;

/* 1. what the report measures */
IF NOT EXISTS (SELECT 1 FROM @got WHERE Mode = 'Alternate' AND EmployeeId = @E1 AND WorkDate = '2026-09-08' AND WorkedMinutes = 505 AND MissingPunch = 0 AND PunchCount = 4 AND BranchId = @B)
BEGIN SET @fails += 1; PRINT 'FAIL 1a: a day with a break and a double press is 505 minutes, 4 punches kept'; END
IF NOT EXISTS (SELECT 1 FROM @got WHERE Mode = 'Alternate' AND EmployeeId = @E1 AND WorkDate = '2026-09-09' AND MissingPunch = 1)
BEGIN SET @fails += 1; PRINT 'FAIL 1b: an odd number of punches is a missing punch'; END
IF NOT EXISTS (SELECT 1 FROM @got WHERE Mode = 'Alternate' AND EmployeeId = @E1 AND WorkDate = '2026-09-10' AND WorkedMinutes = 0 AND MissingPunch = 1)
BEGIN SET @fails += 1; PRINT 'FAIL 1c: a single punch is 0 minutes and a missing punch'; END
IF EXISTS (SELECT 1 FROM @got WHERE EmployeeId = @E2 AND WorkDate = '2026-09-09')
BEGIN SET @fails += 1; PRINT 'FAIL 1d: a dismissed day is not measured'; END
IF (SELECT COUNT(*) FROM @got WHERE Mode = 'Device') <> 4
BEGIN SET @fails += 1; PRINT 'FAIL 1e: four days measured in Device mode too'; END
IF EXISTS (SELECT 1 FROM @got WHERE ISNULL(StandardMinutes, 0) <> 450 OR ISNULL(RelatedShiftId, 0) <> @Fit)
BEGIN SET @fails += 1; PRINT 'FAIL 1f: every day is measured against the shift it fits (7 h 30 after its break)'; END
IF NOT EXISTS (SELECT 1 FROM @got WHERE Mode = 'Device' AND EmployeeId = @E2 AND WorkDate = '2026-09-08' AND WorkedMinutes = 450)
BEGIN SET @fails += 1; PRINT 'FAIL 1g: a day without a gap has the shift''s break taken off once (07:30-15:30 is 450 minutes)'; END

/* 2. the processor, given the same days without an approved roster, agrees in both modes */
UPDATE attendance.ROSTER_MONTH SET [Status] = 'PendingApproval' WHERE BranchId = @B AND MonthDate = @M;
DECLARE @E INT, @D DATE, @W INT, @Miss BIT, @RW INT, @RA BIT;
DECLARE days CURSOR LOCAL FAST_FORWARD FOR SELECT Mode, EmployeeId, WorkDate, WorkedMinutes, MissingPunch FROM @got ORDER BY Mode, EmployeeId, WorkDate;
OPEN days; FETCH NEXT FROM days INTO @mode, @E, @D, @W, @Miss;
WHILE @@FETCH_STATUS = 0
BEGIN
    UPDATE core.SETTING SET SettingValue = @mode WHERE SettingKey = 'PunchDirectionMode';
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @D;
    SELECT @RW = WorkedMinutes, @RA = HasAnomaly FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @D;
    IF @RW IS NULL OR @RW <> @W OR @RA <> @Miss
    BEGIN
        SET @fails += 1;
        SET @msg = CONCAT('FAIL 2: ', @mode, ' employee ', @E, ' on ', CONVERT(CHAR(10), @D, 23), ': report ', @W, ' min / missing ', @Miss,
                          ', processor ', ISNULL(CAST(@RW AS VARCHAR(10)), 'no day'), ' min / missing ', ISNULL(CAST(@RA AS VARCHAR(1)), '-'));
        PRINT @msg;
    END
    SELECT @RW = NULL, @RA = NULL;
    FETCH NEXT FROM days INTO @mode, @E, @D, @W, @Miss;
END
CLOSE days; DEALLOCATE days;

ROLLBACK;
IF @fails = 0 PRINT 'ok 11_worked_time_punch_days';
ELSE RAISERROR('11_worked_time_punch_days: %d failure(s)', 16, 1, @fails);
GO

/* ---------------------------------------- script 131: the punch days read with the placements ---------------------------------------- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
IF OBJECT_ID('report.usp_Report_WorkedTime_PunchDaysRead') IS NULL OR OBJECT_ID('attendance.PUNCH_PLACEMENT') IS NULL
    RAISERROR('11: report.usp_Report_WorkedTime_PunchDaysRead or attendance.PUNCH_PLACEMENT is missing (is script 131 applied?).', 16, 1);
BEGIN TRAN;
DECLARE @fails INT = 0, @mode VARCHAR(20), @msg NVARCHAR(400);
DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
DECLARE @M DATE = '2026-09-01';
DECLARE @read TABLE (Mode VARCHAR(20), EmployeeId INT, WorkDate DATE, BranchId INT, FirstIn DATETIME2, LastOut DATETIME2, PunchCount INT, WorkedMinutes INT, MissingPunch BIT, StandardMinutes INT, RelatedShiftId INT);
DECLARE @old TABLE (Mode VARCHAR(20), EmployeeId INT, WorkDate DATE, BranchId INT, FirstIn DATETIME2, LastOut DATETIME2, PunchCount INT, WorkedMinutes INT, MissingPunch BIT, StandardMinutes INT, RelatedShiftId INT);
DECLARE @one TABLE (EmployeeId INT, WorkDate DATE, BranchId INT, FirstIn DATETIME2, LastOut DATETIME2, PunchCount INT, WorkedMinutes INT, MissingPunch BIT, StandardMinutes INT, RelatedShiftId INT);

INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Punch Days Read', 1); DECLARE @B INT = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
VALUES (@B, @Dep, @Pos, N'QA3 Punch Days Read One', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Punch Days Read Two', '2020-01-01');
DECLARE @E1 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Punch Days Read One');
DECLARE @E2 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Punch Days Read Two');
INSERT INTO hr.EMPLOYEE_BRANCH_HISTORY (EmployeeId, BranchId, EffectiveFrom) VALUES (@E1, @B, '2020-01-01'), (@E2, @B, '2020-01-01');
INSERT INTO attendance.DEVICE (SerialNumber, BranchId, [Name]) VALUES (CONCAT('QA3-PDR-', @B), @B, N'QA3 punch days read'); DECLARE @Dev INT = SCOPE_IDENTITY();
INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status]) VALUES (@B, @M, 'Approved');
UPDATE attendance.SHIFT SET IsActive = 0;
INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes) VALUES (N'QA3 PDR 08-16', '08:00', '16:00', NULL, 0, 30);
IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes')
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDebounceMinutes', '1', 'int');
ELSE UPDATE core.SETTING SET SettingValue = '1' WHERE SettingKey = 'PunchDebounceMinutes';
IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode')
    INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDirectionMode', 'Alternate', 'string');
UPDATE core.SETTING SET SettingValue = N'' WHERE SettingKey = 'PunchAutoFrom';

/* E1 day 8: nothing placed (in 08:00 + a double press, out 12:00, in 12:45, out 17:10)
   E1 day 14: in 15:00, out 00:20 the next morning - placed on the 14th as its OUT (the 15th is left with no punch)
   E1 day 16: in 09:00, a second press 09:05 set aside, out 17:00
   E2 day 17: one punch, 09:00, read as an OUT (its IN forgotten)
   E2 day 18: 08:00, 12:00 read as an IN, 16:00 */
INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash)
SELECT @Dev, 'QA3R', p.E, p.T, p.K, 'Device', CONVERT(VARCHAR(64), NEWID())
FROM (VALUES (@E1, CAST('2026-09-08 08:00:00' AS DATETIME2), 0), (@E1, '2026-09-08 08:00:20', 0), (@E1, '2026-09-08 12:00', 1),
             (@E1, '2026-09-08 12:45', 0), (@E1, '2026-09-08 17:10', 1),
             (@E1, '2026-09-14 15:00', 0), (@E1, '2026-09-15 00:20', 0),
             (@E1, '2026-09-16 09:00', 0), (@E1, '2026-09-16 09:05', 0), (@E1, '2026-09-16 17:00', 1),
             (@E2, '2026-09-17 09:00', 0),
             (@E2, '2026-09-18 08:00', 0), (@E2, '2026-09-18 12:00', 0), (@E2, '2026-09-18 16:00', 1)) p (E, T, K);
INSERT INTO attendance.PUNCH_PLACEMENT (EmployeeId, PunchTimeUtc, RawLogId, WorkDate, [Role], Reason)
SELECT r.EmployeeId, r.PunchTimeUtc, r.RawLogId, v.D, v.R, N'QA3 read'
FROM (VALUES (@E1, CAST('2026-09-15 00:20' AS DATETIME2), CAST('2026-09-14' AS DATE), 'OUT'), (@E1, '2026-09-16 09:05', '2026-09-16', 'SKIP'),
             (@E2, '2026-09-17 09:00', '2026-09-17', 'OUT'), (@E2, '2026-09-18 12:00', '2026-09-18', 'IN')) v (E, T, D, R)
JOIN attendance.RAW_DEVICE_LOG r ON r.EmployeeId = v.E AND r.PunchTimeUtc = v.T;

DECLARE modes CURSOR LOCAL FAST_FORWARD FOR SELECT m FROM (VALUES ('Alternate'), ('Device')) v (m);
OPEN modes; FETCH NEXT FROM modes INTO @mode;
WHILE @@FETCH_STATUS = 0
BEGIN
    UPDATE core.SETTING SET SettingValue = @mode WHERE SettingKey = 'PunchDirectionMode';
    DELETE FROM @one;
    INSERT INTO @one EXEC report.usp_Report_WorkedTime_PunchDaysRead @From = '2026-09-01', @To = '2026-09-30', @EmployeeId = NULL;
    INSERT INTO @read SELECT @mode, * FROM @one WHERE EmployeeId IN (@E1, @E2);
    DELETE FROM @one;
    INSERT INTO @one EXEC report.usp_Report_WorkedTime_PunchDaysByShift @From = '2026-09-01', @To = '2026-09-30', @EmployeeId = NULL;
    INSERT INTO @old SELECT @mode, * FROM @one WHERE EmployeeId IN (@E1, @E2);
    FETCH NEXT FROM modes INTO @mode;
END
CLOSE modes; DEALLOCATE modes;

/* 1. the days: the 15th is gone (its only punch is the 14th's out); nothing placed reads as the 117 report reads it */
IF (SELECT COUNT(*) FROM @read) <> 10 OR EXISTS (SELECT 1 FROM @read WHERE WorkDate = '2026-09-15')
BEGIN SET @fails += 1; PRINT 'FAIL R1a: five days in each mode, the 15th not among them (its punch counts on the 14th)'; END
IF EXISTS (SELECT Mode, EmployeeId, WorkDate, BranchId, FirstIn, LastOut, PunchCount, WorkedMinutes, MissingPunch, StandardMinutes, RelatedShiftId
           FROM @read WHERE EmployeeId = @E1 AND WorkDate = '2026-09-08'
           EXCEPT SELECT Mode, EmployeeId, WorkDate, BranchId, FirstIn, LastOut, PunchCount, WorkedMinutes, MissingPunch, StandardMinutes, RelatedShiftId
           FROM @old WHERE EmployeeId = @E1 AND WorkDate = '2026-09-08')
   OR (SELECT COUNT(*) FROM @read WHERE EmployeeId = @E1 AND WorkDate = '2026-09-08' AND WorkedMinutes = 505 AND MissingPunch = 0) <> 2
BEGIN SET @fails += 1; PRINT 'FAIL R1b: a day with nothing placed does not read exactly as the 117 report reads it (505 minutes)'; END
IF NOT EXISTS (SELECT 1 FROM @read WHERE Mode = 'Alternate' AND EmployeeId = @E1 AND WorkDate = '2026-09-14' AND FirstIn = '2026-09-14 15:00'
                 AND LastOut = '2026-09-15 00:20' AND PunchCount = 2 AND MissingPunch = 0)
   OR NOT EXISTS (SELECT 1 FROM @read WHERE Mode = 'Alternate' AND EmployeeId = @E1 AND WorkDate = '2026-09-16' AND PunchCount = 2 AND MissingPunch = 0
                    AND WorkedMinutes = 450)
   OR NOT EXISTS (SELECT 1 FROM @read WHERE Mode = 'Alternate' AND EmployeeId = @E2 AND WorkDate = '2026-09-17' AND FirstIn IS NULL
                    AND LastOut = '2026-09-17 09:00' AND WorkedMinutes = 0 AND MissingPunch = 1)
   OR NOT EXISTS (SELECT 1 FROM @read WHERE Mode = 'Alternate' AND EmployeeId = @E2 AND WorkDate = '2026-09-18' AND FirstIn = '2026-09-18 12:00'
                    AND LastOut = '2026-09-18 16:00' AND MissingPunch = 1)
BEGIN SET @fails += 1; PRINT 'FAIL R1c: the placed days are not read as placed (the out after midnight, the press set aside, a punch read as OUT, as IN)'; END

/* 2. the processor, given the same days without an approved roster, agrees in both modes (worked, the missing punch,
      the first in and the last out) */
UPDATE attendance.ROSTER_MONTH SET [Status] = 'PendingApproval' WHERE BranchId = @B AND MonthDate = @M;
DECLARE @E INT, @D DATE, @W INT, @Miss BIT, @F DATETIME2, @L DATETIME2, @RW INT, @RA BIT, @RF DATETIME2, @RL DATETIME2;
DECLARE days CURSOR LOCAL FAST_FORWARD FOR SELECT Mode, EmployeeId, WorkDate, WorkedMinutes, MissingPunch, FirstIn, LastOut FROM @read ORDER BY Mode, EmployeeId, WorkDate;
OPEN days; FETCH NEXT FROM days INTO @mode, @E, @D, @W, @Miss, @F, @L;
WHILE @@FETCH_STATUS = 0
BEGIN
    UPDATE core.SETTING SET SettingValue = @mode WHERE SettingKey = 'PunchDirectionMode';
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @D;
    SELECT @RW = WorkedMinutes, @RA = HasAnomaly, @RF = FirstInUtc, @RL = LastOutUtc FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @D;
    IF @RW IS NULL OR @RW <> @W OR @RA <> @Miss OR ISNULL(@RF, '19000101') <> ISNULL(@F, '19000101') OR ISNULL(@RL, '19000101') <> ISNULL(@L, '19000101')
    BEGIN
        SET @fails += 1;
        SET @msg = CONCAT('FAIL R2: ', @mode, ' employee ', @E, ' on ', CONVERT(CHAR(10), @D, 23), ': report ', @W, ' min / missing ', @Miss,
                          ' / ', CONVERT(VARCHAR(16), @F, 120), '-', CONVERT(VARCHAR(16), @L, 120), ', processor ', ISNULL(CAST(@RW AS VARCHAR(10)), 'no day'),
                          ' min / missing ', ISNULL(CAST(@RA AS VARCHAR(1)), '-'), ' / ', CONVERT(VARCHAR(16), @RF, 120), '-', CONVERT(VARCHAR(16), @RL, 120));
        PRINT @msg;
    END
    SELECT @RW = NULL, @RA = NULL, @RF = NULL, @RL = NULL;
    FETCH NEXT FROM days INTO @mode, @E, @D, @W, @Miss, @F, @L;
END
CLOSE days; DEALLOCATE days;

ROLLBACK;
IF @fails = 0 PRINT 'ok 11_worked_time_punch_days_read';
ELSE RAISERROR('11_worked_time_punch_days_read: %d failure(s)', 16, 1, @fails);
