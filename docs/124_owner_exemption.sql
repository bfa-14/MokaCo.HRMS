/* ============================================================================
   124_owner_exemption.sql - "NO SALARY, ATTENDANCE OR ROSTER": A PERSON WHO KEEPS THEIR EMPLOYEE RECORD BUT HAS NO
   PAYSLIP, NO ATTENDANCE AND NO ROSTER.

   THE OWNER'S REQUEST. "The owner has no salary and no attendance in the attendance pages and no roster for him to be
   set." He has an employee record (linked to his login) and is enrolled on the fingerprint device like everybody
   else. The record stays: approvals, the branch manager post, the org chart and his own requests depend on it. He
   is not terminated and not removed.

   1  THE SETTING: hr.EMPLOYEE.IsExempt (BIT, default 0). Meant for the owner; it can be set on anybody. Only a holder
      of the NEW permission EMP_EXEMPT_SET may change it (granted once, when this script creates it, to the roles
      Owner and Admin, with EMP_VIEW where they lack it: the employee's page needs it; it is on Security > Role
      permissions, card HR). Every change is kept in hr.EMPLOYEE_EXEMPT_LOG
      (who, when, on or off, a note, and what turning it on removed): append-only, an UPDATE or DELETE is refused.
      Change it with hr.usp_Employee_SetExempt; read the changes with hr.usp_Employee_GetExemptHistory.
   2  TURNING IT ON CLEANS WHAT IS NOT PAID, in the same transaction: the person's roster rows (and auto-roster cells)
      on days not in a paid period, ALL their attendance days of unpaid periods (anomalies and punch pairs go with
      them; so do the correction requests on those days, pending or closed - the day they are about is gone - and the
      person's open "wrong day" reports of those periods are closed; an answered one stops pointing at a removed
      correction), the exit-permission leave posted for those days,
      and their payslip in any Draft or Review run - a primary run then reads "out of date" and cannot be approved
      until it is regenerated. The punches stay in attendance.RAW_DEVICE_LOG (marked processed). A roster month stays
      "approved, not changed" (the header's LastChangedUtc is put back): the person simply has no roster. It takes the
      punch processor's lock, so the hourly run cannot write a day for the person while the setting changes. Turning
      it OFF restores nothing; the person is rostered and paid again from then on.
   3  NOTHING IS CREATED FOR THEM AGAIN, where data is written:
        attendance.usp_Attendance_ComputeDay        an exempt person is treated like a day outside the employment
                                                    (a non-manual record is removed with its anomalies; nothing is written)
        attendance.usp_Attendance_ManualUpsert      refuses, by name
        attendance.usp_Roster_AssertEditable        takes them out of a generator's plan: the three generators skip them
        attendance.usp_ShiftAssignment_Upsert       refuses, by name (after the branch-scope check: somebody out of scope
                                                    is told only that)
        attendance.trg_ShiftAssignment_NoExempt     NEW trigger: any other writer that adds a roster row for them, or
                                                    changes one to them, is refused by name (rebuilds, swaps, imports);
                                                    removing a row always passes
        attendance.fn_UnrosteredDays                never lists their days (nothing to decide)
        payroll.fn_RunEmployees                     no payslip in a primary run (Create and Generate read it)
        payroll.usp_PayrollRun_DropExemptPayslips   NEW: takes their payslip out of a supplemental run. The supplemental
                                                    generator is production's own (not in the repository), so it is not
                                                    redefined: the API runs this right after it, in the same transaction
        payroll.usp_PayrollRun_Approve              never locks a run (primary or supplemental) holding their payslip
        payroll.usp_PayrollRun_Create               a supplemental needs an unpaid adjustment of somebody who is paid
        attendance.fn_PayrollReadiness              none of their punches, quarantined punches of their PIN, anomalies,
                                                    corrections, rostered days or exit variances counts
   4  THE READERS leave them out: hr.usp_Employee_GetAll returns IsExempt (the list shows a badge, the roster grid hides
      them), attendance.usp_ShiftAssignment_GetGaps, attendance.usp_AutoRoster_GetContext (staff), hr.usp_LeaveYear_Open
      (no entitlement), report.usp_Report_LeaveBalance, attendance.usp_Attendance_GetByDateRange (Daily attendance and its
      Today board), attendance.usp_Attendance_GetWorkedWithoutRoster. hr.usp_Employee_GetExemptIds lists the exempt
      people for the API, which leaves them out of what it does not redefine here:
        - procedures that exist in the repository only as stale unnumbered copies (trap 13, CON-7):
          attendance.usp_Attendance_MonthlySummary_All / _MonthlyByBranch, report.usp_Report_MonthlyAttendance /
          _DailyAttendance;
        - production's own raw punch list (attendance.usp_RawLog_GetByDate, read only by GET api/attendance/punches:
          Daily attendance's Punches view, the Today board's last punch, the punch pipeline card) - the punches stay
          stored, no page lists them; an unresolved punch on a PIN enrolled for them goes too
          (hr.usp_Employee_GetExemptPins);
        - the markers of other scripts (trap 19): report.usp_Report_WorkedTime_Days (113),
          attendance.usp_AutoRoster_GetLeaderCandidates (123) and attendance.usp_Roster_GetLeaveDays (102: the roster's
          leave overlay, the Today board's "on leave").

   NOT CHANGED: the payment sheet and the statutory report (production's own): an exempt person simply has no payslip.
   Their leave ledger, salary components, advances, approved expense claims, tip shares and adjustments stay as they
   are: no payroll run pays them while the setting is on (pay an expense claim or a tip share outside payroll).
   attendance.usp_AutoRoster_GetLeaders still lists a leader stored before the setting was turned on.

   STALE-COPY GUARDS. Sixteen procedures and functions are redefined from the numbered scripts that last defined them
   (87, 99, 102, 103, 108, 117). The first batches stop the whole script (nothing applied) when a live copy
   has a parameter this script does not know or lacks the text the repo copy holds: it is then newer than the repo and
   is merged by hand. A new name (the table, its two triggers, the five new procedures) that already exists must be
   this script's own. A later script that redefines one of the sixteen must start from THIS script's body
   (deploy/check-scripts.sql reads IsExempt in the main ones and shows 124 as missing when it is lost).

   MARKER for the deploy guard (Scripts.Required, deploy/check-scripts.sql): hr.usp_Employee_SetExempt, the LAST
   procedure the script creates. Needs 87, 99, 102, 103, 108, 117 (and 113, 123 before it). Idempotent. Pure ASCII.
   For the scripts after it: a writer of attendance.SHIFT_ASSIGNMENT should leave exempt people out itself (the trigger
   refuses the whole statement otherwise), and a redefinition of a procedure listed above starts from this body.
   Apply with: sqlcmd -S <server> -U <login> -C -I -b -d <database> -i docs/124_owner_exemption.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ------------------------- prerequisites (nothing changes before these pass) ------------------------- */
IF OBJECT_ID('attendance.usp_PayrollReadiness_Get') IS NULL OR OBJECT_ID('report.usp_Report_WorkedTime_PunchDaysByShift') IS NULL
   OR OBJECT_ID('attendance.usp_AutoRoster_GetLeaderCandidates') IS NULL OR OBJECT_ID('report.usp_Report_WorkedTime_Days') IS NULL
   OR OBJECT_ID('payroll.fn_RunEmployees') IS NULL OR OBJECT_ID('hr.usp_LeaveLedger_Reprice') IS NULL
BEGIN
    RAISERROR('124_owner_exemption.sql needs scripts 99, 103, 108, 113, 117 and 123 (attendance.usp_PayrollReadiness_Get, report.usp_Report_WorkedTime_PunchDaysByShift, attendance.usp_AutoRoster_GetLeaderCandidates, ...). Apply them first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ------------------------- a new name that already exists must be this script's own ------------------------- */
DECLARE @foreign NVARCHAR(MAX) = NULL;
SELECT @foreign = STRING_AGG(n.Name, N', ')
FROM (VALUES (N'hr.EMPLOYEE_EXEMPT_LOG'), (N'hr.tr_EMPLOYEE_EXEMPT_LOG_KeepForever'), (N'hr.usp_Employee_GetExemptIds'),
             (N'hr.usp_Employee_GetExemptPins'), (N'hr.usp_Employee_GetExemptHistory'), (N'hr.usp_Employee_SetExempt'),
             (N'attendance.trg_ShiftAssignment_NoExempt'), (N'payroll.usp_PayrollRun_DropExemptPayslips')) n(Name)
WHERE OBJECT_ID(n.Name) IS NOT NULL
  AND CASE WHEN n.Name = N'hr.EMPLOYEE_EXEMPT_LOG'
               THEN IIF(OBJECTPROPERTY(OBJECT_ID(n.Name), 'IsUserTable') = 1 AND COL_LENGTH(n.Name, N'AttendanceDaysRemoved') IS NOT NULL
                        AND COL_LENGTH(n.Name, N'ChangedByUserId') IS NOT NULL, 0, 1)
           WHEN ISNULL(OBJECT_DEFINITION(OBJECT_ID(n.Name)), N'') LIKE N'%script 124%' THEN 0
           ELSE 1 END = 1;
/* hr.EMPLOYEE.IsExempt is this script's when it is a BIT NOT NULL carrying the default constraint this script names
   (DF_EMPLOYEE_IsExempt): a column of that name with another meaning would otherwise be adopted silently, and everybody
   set to 1 in it would lose their salary, attendance and roster */
IF COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sys.columns c
                   JOIN sys.types t ON t.user_type_id = c.user_type_id
                   JOIN sys.default_constraints dc ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
                                                  AND dc.name = N'DF_EMPLOYEE_IsExempt'
                   WHERE c.object_id = OBJECT_ID('hr.EMPLOYEE') AND c.name = N'IsExempt' AND t.name = N'bit' AND c.is_nullable = 0)
    SET @foreign = CONCAT(@foreign, CASE WHEN @foreign IS NULL THEN N'' ELSE N', ' END,
                          N'hr.EMPLOYEE.IsExempt (not this script''s: no BIT NOT NULL with the default DF_EMPLOYEE_IsExempt)');
IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('124_owner_exemption.sql: this database already has object(s) with a name this script uses, which it did not create: %s. Nothing was applied.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ------------------------- the redefined objects are the versions this script was written from ------------------------- */
DECLARE @stale NVARCHAR(MAX) = NULL;
DECLARE @g TABLE (Obj NVARCHAR(128) NOT NULL, FromScript VARCHAR(10) NOT NULL, Params NVARCHAR(400) NOT NULL,
                  Text1 NVARCHAR(200) NOT NULL, Text2 NVARCHAR(200) NULL);
INSERT INTO @g (Obj, FromScript, Params, Text1, Text2) VALUES
 (N'attendance.usp_Attendance_ComputeDay', '117', N'|@EmployeeId|@WorkDate|@Outcome|',
     N'%IN FORCE ON THAT DAY%', N'%A DAY OUTSIDE THE EMPLOYMENT IS NOT A WORKING DAY FOR ANYONE%'),
 (N'attendance.usp_Attendance_ManualUpsert', '117', N'|@EmployeeId|@WorkDate|@FirstInUtc|@LastOutUtc|@ExitMinutes|@ExitApprovedMins|@Status|@BranchId|@HrNote|@Quiet|',
     N'%IN FORCE ON THAT DAY%', N'%is not one of their working days%'),
 (N'attendance.fn_UnrosteredDays', '108', N'|@FromDate|@ToDate|', N'%UNROSTERED_DAY_DECISION%', N'%IsDismissed%'),
 (N'payroll.fn_RunEmployees', '103', N'|@PayrollRunId|', N'%SettlementOnly%', N'%fn_RunLeavePayouts%'),
 (N'payroll.usp_PayrollRun_Approve', '103', N'|@PayrollRunId|@ActedByUserId|@AllowEarlyLock|@AsOfDate|',
     N'%AN ADJUSTMENT IS PAID ONCE%', N'%QA3 PAY-11%'),
 (N'payroll.usp_PayrollRun_Create', '103', N'|@PeriodYearMonth|@CreatedByUserId|@Notes|@RunType|@AsOfDate|',
     N'%There is nothing for a supplemental to pay%', N'%QA3 CON-9%'),
 (N'attendance.usp_Roster_AssertEditable', '108', N'|@CallerUserId|@AllowPastInsert|', N'%a generator does not fill it%', N'%fn_MayDecideUnrostered%'),
 (N'attendance.usp_ShiftAssignment_Upsert', '108', N'|@EmployeeId|@WorkDate|@ShiftId|@IsRestDay|@CallerUserId|@Quiet|',
     N'%@AllowPastInsert = 1%', N'%UNROSTERED_DAY_DECISION%'),
 (N'attendance.fn_PayrollReadiness', '108', N'|@PeriodYearMonth|@AsOfDate|', N'%UndecidedUnrosteredDays%', N'%RosteredDaysWithNoRecord%CountedUpTo%'),
 (N'hr.usp_Employee_GetAll', '87', N'|@CallerUserId|', N'%fn_CallerScope%', N'%e.ApprovalTier%'),
 (N'attendance.usp_ShiftAssignment_GetGaps', '102', N'|@FromDate|@ToDate|@CallerUserId|@BranchId|', N'%fn_CallerScope%', N'%core.fn_IsHoliday(c.d, b.BranchId) = 0%'),
 (N'attendance.usp_AutoRoster_GetContext', '102', N'|@BranchId|@MonthDate|@LookbackWeeks|@CallerUserId|',
     N'%ISNULL(lr.ApprovedToDate, lr.ToDate) ELSE lr.ToDate END%', N'%LastRun%'),
 (N'hr.usp_LeaveYear_Open', '99', N'|@Year|@ActedByUserId|@EmployeeId|@CarryOverMaxDays|', N'%LEV-12%', N'%LEV-13%'),
 (N'report.usp_Report_LeaveBalance', '99', N'|@AsOfYearMonth|@EmployeeId|@BranchId|', N'%the stale copy still read it%', NULL),
 (N'attendance.usp_Attendance_GetByDateRange', '87', N'|@FromDate|@ToDate|@EmployeeId|@BranchId|@CallerUserId|', N'%fn_CallerScope%', N'%EarlyDeductMinutes%'),
 (N'attendance.usp_Attendance_GetWorkedWithoutRoster', '87', N'|@FromDate|@ToDate|@BranchId|@CallerUserId|', N'%fn_CallerScope%', N'%ROSTER_MONTH%');

SELECT @stale = STRING_AGG(CONCAT(g.Obj, N' (script ', g.FromScript, N')'), N', ')
FROM @g g
WHERE OBJECT_ID(g.Obj) IS NULL
   OR EXISTS (SELECT 1 FROM sys.parameters p WHERE p.object_id = OBJECT_ID(g.Obj) AND p.parameter_id > 0
              AND CHARINDEX(N'|' + p.name + N'|', g.Params) = 0)
   OR ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') NOT LIKE g.Text1
   OR (g.Text2 IS NOT NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') NOT LIKE g.Text2);

/* the three table functions return exactly the columns their readers select */
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('attendance.fn_PayrollReadiness')
           AND name NOT IN (N'PeriodYearMonth', N'PeriodStart', N'PeriodEnd', N'UnprocessedPunches', N'UnresolvedPinPunches',
                            N'OpenAnomalies', N'PendingCorrections', N'RosteredDaysWithNoRecord', N'UndecidedExitVariances',
                            N'UndecidedAnomalies', N'IsReady', N'CountedUpTo', N'UndecidedUnrosteredDays', N'UnrosteredDaysBlock'))
   OR EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('attendance.fn_UnrosteredDays')
              AND name NOT IN (N'EmployeeId', N'WorkDate', N'BranchId', N'FirstPunch', N'LastPunch', N'PunchCount', N'WorkedMinutes',
                               N'DismissalId', N'IsDismissed'))
   OR EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('payroll.fn_RunEmployees')
              AND name NOT IN (N'EmployeeId', N'SettlementOnly'))
    SET @stale = CONCAT(@stale, CASE WHEN @stale IS NULL THEN N'' ELSE N', ' END,
                        N'a column of attendance.fn_PayrollReadiness, attendance.fn_UnrosteredDays or payroll.fn_RunEmployees');

IF NULLIF(@stale, N'') IS NOT NULL
BEGIN
    RAISERROR('124_owner_exemption.sql: the live copy of %s is not the version this script was written from (a parameter it does not know, or its text differs): it is newer than the repository. Merge by hand; nothing was applied.', 16, 1, @stale);
    SET NOEXEC ON;
END
GO

/* ==================================== 1. the setting ==================================== */
IF COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NULL
BEGIN
    ALTER TABLE hr.EMPLOYEE ADD IsExempt BIT NOT NULL CONSTRAINT DF_EMPLOYEE_IsExempt DEFAULT (0);
    PRINT 'column hr.EMPLOYEE.IsExempt added (everybody off)';
END
ELSE PRINT 'column hr.EMPLOYEE.IsExempt already there';
GO

/* ==================================== 2. every change, kept for good ==================================== */
/* No foreign key, on purpose: the log outlives anything done to the employee row (a test-data reset deletes employees). */
IF OBJECT_ID('hr.EMPLOYEE_EXEMPT_LOG') IS NULL
BEGIN
    CREATE TABLE hr.EMPLOYEE_EXEMPT_LOG (
        ExemptLogId           INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EMPLOYEE_EXEMPT_LOG PRIMARY KEY,
        EmployeeId            INT           NOT NULL,
        IsExempt              BIT           NOT NULL,     -- the value set: 1 = on, 0 = off
        ChangedAtUtc          DATETIME2(0)  NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_At DEFAULT SYSUTCDATETIME(),
        ChangedByUserId       INT           NULL,         -- NULL = the system (a change made in sqlcmd)
        Note                  NVARCHAR(400) NULL,
        RosterDaysRemoved     INT           NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Roster DEFAULT (0),
        AttendanceDaysRemoved INT           NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Days DEFAULT (0),
        RequestsClosed        INT           NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Requests DEFAULT (0),  -- corrections removed with their days, open day reports closed
        PayslipsRemoved       INT           NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Payslips DEFAULT (0)
    );
    CREATE INDEX IX_EMPLOYEE_EXEMPT_LOG_Employee ON hr.EMPLOYEE_EXEMPT_LOG (EmployeeId, ExemptLogId DESC);
    PRINT 'table hr.EMPLOYEE_EXEMPT_LOG created';
END
GO
/* A database that ran an earlier copy of this script (test databases only: it was never released) has
   AttendanceDaysKept instead (days kept because of a correction - no day is kept now). The new count is added; the old
   column keeps its default and is no longer read or written. */
IF COL_LENGTH('hr.EMPLOYEE_EXEMPT_LOG', 'RequestsClosed') IS NULL
BEGIN
    ALTER TABLE hr.EMPLOYEE_EXEMPT_LOG ADD RequestsClosed INT NOT NULL CONSTRAINT DF_EMPLOYEE_EXEMPT_LOG_Requests DEFAULT (0);
    PRINT 'column hr.EMPLOYEE_EXEMPT_LOG.RequestsClosed added';
END
GO

/* Append-only: a row is never changed or deleted. (A deliberate clean-up disables this trigger first.) */
CREATE OR ALTER TRIGGER hr.tr_EMPLOYEE_EXEMPT_LOG_KeepForever
ON hr.EMPLOYEE_EXEMPT_LOG
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    /* script 124 */
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR('The record of "No salary, attendance or roster" changes is kept for good: its rows are never changed or deleted.', 16, 1);
END;
GO

/* ==================================== 3. who may change it: EMP_EXEMPT_SET, granted once ==================================== */
DECLARE @created BIT = 0;
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'EMP_EXEMPT_SET')
BEGIN
    INSERT INTO security.PERMISSION (Code, Name, Module)
    VALUES ('EMP_EXEMPT_SET', N'Set "No salary, attendance or roster" on an employee', 'HR');
    SET @created = 1;
    PRINT 'permission EMP_EXEMPT_SET created';
END
ELSE PRINT 'permission EMP_EXEMPT_SET already there (its role grants are left as they are)';

/* the default grants - ONLY on the run that creates the code (a re-run never hands back what an administrator un-ticked) */
IF @created = 1
BEGIN
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r
    JOIN security.PERMISSION p ON p.Code = 'EMP_EXEMPT_SET'
    WHERE r.Name IN (N'Owner', N'Admin')
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('EMP_EXEMPT_SET granted now to ', @@ROWCOUNT, ' role(s): Owner and Admin');

    /* the setting is on the employee's page, which the web opens with EMP_VIEW (as the change history reads it): the two
       roles get it too where they lack it (the stand-in's Owner role had EMP_VIEW_ALL but not EMP_VIEW, so the owner
       could not reach the checkbox) */
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r
    JOIN security.PERMISSION p ON p.Code = 'EMP_VIEW'
    WHERE r.Name IN (N'Owner', N'Admin')
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('EMP_VIEW (the employee''s page) granted now to ', @@ROWCOUNT, ' of the roles Owner and Admin that lacked it');
END
GO

/* ---------------------------------------------------------------- 4. the day rule: nothing for an exempt person (script 117's body; the changes are marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_ComputeDay
    @EmployeeId INT,
    @WorkDate   DATE,
    @Outcome    VARCHAR(10) = NULL OUTPUT      -- 'Inserted' | 'Updated' | 'Skipped' (manual) | 'Locked' (paid) | 'None' (nothing to say)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Outcome = 'None';

    IF @EmployeeId IS NULL OR @WorkDate IS NULL
    BEGIN RAISERROR('EmployeeId and WorkDate are required.', 16, 1); RETURN; END

    /* ---- the record as it stands (HR's stored decisions are inputs, never recomputed) ---- */
    DECLARE @AttId BIGINT, @IsManual BIT = 0, @Disposition VARCHAR(20), @HrApproved INT,
            @LeaveOverride INT, @ExistingPermissionId INT, @OldExitLeave INT;
    SELECT @AttId = AttendanceId, @IsManual = IsManual, @Disposition = ExitVarianceDisposition,
           @HrApproved = ExitHrApprovedMinutes, @LeaveOverride = ExitLeaveOverrideMinutes,
           @ExistingPermissionId = ExitPermissionId, @OldExitLeave = ExitLeaveMinutes
    FROM attendance.ATTENDANCE_RECORD
    WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate;

    IF @IsManual = 1 BEGIN SET @Outcome = 'Skipped'; RETURN; END

    /* script 83 (D10): a day already PAID for this employee is never re-derived */
    IF payroll.fn_IsPeriodPaid(@EmployeeId, @WorkDate) = 1 BEGIN SET @Outcome = 'Locked'; RETURN; END

    DECLARE @EmpBranch INT, @EmpDeleted BIT, @Hire DATE, @Term DATE, @Exempt BIT;
    SELECT @EmpBranch = BranchId, @EmpDeleted = IsDeleted, @Hire = HireDate, @Term = TerminationDate,
           @Exempt = IsExempt                                              -- script 124
    FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId;
    IF @EmpBranch IS NULL AND @EmpDeleted IS NULL RETURN;              -- no such employee

    /* QA3 (ROS-1, ATT-2, REL-1): A DAY OUTSIDE THE EMPLOYMENT IS NOT A WORKING DAY FOR ANYONE - before the hire date or
       after the termination date there is nothing to derive, and a non-manual record left from before (an absence
       marked after the employee left, a hire date corrected later) is removed with the exit-permission leave posted
       for it. A record that carries a correction request stays for HR (the correction references it). */
    /* script 124: somebody set to "No salary, attendance or roster" (hr.EMPLOYEE.IsExempt) has no working day either:
       the same as a day outside the employment. The punches stay in RAW_DEVICE_LOG (processing marks them processed). */
    IF @WorkDate < @Hire OR @WorkDate > @Term OR @Exempt = 1
    BEGIN
        IF @AttId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c WHERE c.AttendanceId = @AttId)
        BEGIN
            BEGIN TRAN;
            DELETE FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @AttId AND IsManual = 0;   -- intervals and anomalies cascade
            EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;
            COMMIT TRAN;
        END
        RETURN;
    END

    /* script 83 (D7): the branch the employee belonged to ON that day */
    SET @EmpBranch = hr.fn_EmployeeBranchOn(@EmployeeId, @WorkDate);

    /* ---- settings ---- */
    DECLARE @StdDefault INT = core.fn_StandardDayMinutes();
    DECLARE @LeaveBasis VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'ExitLeaveBasis'), 'Actual');
    DECLARE @ToleranceSetting INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'AttendanceToleranceMinutes') AS INT), 10);
    DECLARE @FullDayThreshold DECIMAL(5,2) = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FullDayThreshold') AS DECIMAL(5,2)), 1.00);
    DECLARE @Mode VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode'), 'Device');
    DECLARE @DebounceSec INT = 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes') AS INT), 0);

    /* ---- the rostered shift: the roster is INERT until its month is Approved ---- */
    DECLARE @Sa INT, @IsRest BIT = 0, @ShiftStart TIME, @ShiftEnd TIME, @ShiftGrace INT, @Break INT = 0, @Crosses BIT = 0;
    SELECT @Sa = sa.ShiftAssignmentId, @IsRest = ISNULL(sa.IsRestDay, 0),
           @ShiftStart = s.StartTime, @ShiftEnd = s.EndTime,
           @ShiftGrace = s.GraceMinutes, @Break = ISNULL(s.BreakMinutes, 0), @Crosses = ISNULL(s.CrossesMidnight, 0)
    FROM attendance.SHIFT_ASSIGNMENT sa
    /* script 117: the shift's hours IN FORCE ON THAT DAY (attendance.SHIFT_HOURS), not the hours it has now */
    OUTER APPLY attendance.fn_ShiftHoursOn(sa.ShiftId, sa.WorkDate) s
    WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @WorkDate
      AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                  WHERE rm.BranchId = @EmpBranch
                    AND rm.MonthDate = DATEFROMPARTS(YEAR(@WorkDate), MONTH(@WorkDate), 1)
                    AND rm.[Status] = 'Approved');
    IF @IsRest = 1 SELECT @ShiftStart = NULL, @ShiftEnd = NULL, @ShiftGrace = NULL, @Break = 0;
    DECLARE @MonthApproved BIT = CASE WHEN EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                                                   WHERE rm.BranchId = @EmpBranch
                                                     AND rm.MonthDate = DATEFROMPARTS(YEAR(@WorkDate), MONTH(@WorkDate), 1)
                                                     AND rm.[Status] = 'Approved') THEN 1 ELSE 0 END;
    DECLARE @Tolerance INT = COALESCE(@ShiftGrace, @ToleranceSetting);

    DECLARE @ShiftStartUtc DATETIME2 = CASE WHEN @ShiftStart IS NULL THEN NULL
                                            ELSE DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @ShiftStart), CAST(@WorkDate AS DATETIME2)) END;
    DECLARE @ShiftEndUtc DATETIME2 = CASE WHEN @ShiftEnd IS NULL THEN NULL
                                          ELSE DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @ShiftEnd) + CASE WHEN @Crosses = 1 THEN 1440 ELSE 0 END, CAST(@WorkDate AS DATETIME2)) END;
    DECLARE @Standard INT = CASE WHEN @IsRest = 1 THEN 0
                                 WHEN @ShiftStart IS NULL THEN @StdDefault
                                 ELSE DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc) - @Break END;

    /* ---- the punches attributed to this day, exactly as the machine sent them ---- */
    DECLARE @src TABLE (RawLogId BIGINT, PunchTimeUtc DATETIME2, PunchType SMALLINT, [Source] VARCHAR(20), DeviceId INT);
    INSERT INTO @src (RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId)
    SELECT r.RawLogId, r.PunchTimeUtc, r.PunchType, r.[Source], r.DeviceId
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId = @EmployeeId
      AND r.PunchTimeUtc >= CAST(@WorkDate AS DATETIME2)
      AND r.PunchTimeUtc <  CAST(DATEADD(DAY, 2, @WorkDate) AS DATETIME2)
      AND attendance.fn_AttributedWorkDate(@EmployeeId, r.PunchTimeUtc) = @WorkDate;

    DECLARE @HasPunches BIT = CASE WHEN EXISTS (SELECT 1 FROM @src) THEN 1 ELSE 0 END;

    /* nothing rostered, nothing punched, nothing recorded -> nothing to say (no absence) */
    IF @HasPunches = 0 AND @Sa IS NULL AND @AttId IS NULL RETURN;

    /* script 83: an unrostered day of an APPROVED roster has no attendance record (listed as worked without roster) */
    IF @MonthApproved = 1 AND @Sa IS NULL AND @AttId IS NULL RETURN;

    /* debounce: a gap greater than the window starts a new press-group; only the first press of a group is kept */
    DECLARE @kept TABLE (RawLogId BIGINT, PunchTimeUtc DATETIME2, PunchType SMALLINT, [Source] VARCHAR(20), DeviceId INT, Seq INT);
    INSERT INTO @kept (RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, Seq)
    SELECT k.RawLogId, k.PunchTimeUtc, k.PunchType, k.[Source], k.DeviceId,
           ROW_NUMBER() OVER (ORDER BY k.PunchTimeUtc, k.RawLogId)
    FROM (
        SELECT g.*, ROW_NUMBER() OVER (PARTITION BY g.GrpNo ORDER BY g.PunchTimeUtc, g.RawLogId) AS RnInGrp
        FROM (
            SELECT x.*, SUM(x.NewGrp) OVER (ORDER BY x.PunchTimeUtc, x.RawLogId ROWS UNBOUNDED PRECEDING) AS GrpNo
            FROM (
                SELECT s.*,
                       CASE WHEN LAG(s.PunchTimeUtc) OVER (ORDER BY s.PunchTimeUtc, s.RawLogId) IS NULL
                              OR DATEDIFF(SECOND, LAG(s.PunchTimeUtc) OVER (ORDER BY s.PunchTimeUtc, s.RawLogId), s.PunchTimeUtc) > @DebounceSec
                            THEN 1 ELSE 0 END AS NewGrp
                FROM @src s
            ) x
        ) g
    ) k
    WHERE k.RnInGrp = 1;

    /* effective direction: 'Alternate' = In, Out, In, Out... ; 'Device' = the terminal's own key */
    DECLARE @punch TABLE (Seq INT, PunchTimeUtc DATETIME2, PunchType SMALLINT, PrevType SMALLINT);
    INSERT INTO @punch (Seq, PunchTimeUtc, PunchType, PrevType)
    SELECT e.Seq, e.PunchTimeUtc, e.EffType, LAG(e.EffType) OVER (ORDER BY e.Seq)
    FROM (SELECT k.Seq, k.PunchTimeUtc,
                 CASE WHEN @Mode = 'Alternate' THEN CAST((k.Seq - 1) % 2 AS SMALLINT) ELSE k.PunchType END AS EffType
          FROM @kept k) e;

    /* pair each opening In with the next Out; number the intervals; the gap after each */
    DECLARE @ivl TABLE (SeqNo INT, InTimeUtc DATETIME2, OutTimeUtc DATETIME2, [Minutes] INT, GapAfterMins INT);
    INSERT INTO @ivl (SeqNo, InTimeUtc, OutTimeUtc, [Minutes], GapAfterMins)
    SELECT ROW_NUMBER() OVER (ORDER BY p.InTimeUtc), p.InTimeUtc, p.OutTimeUtc,
           DATEDIFF(MINUTE, p.InTimeUtc, p.OutTimeUtc),
           ISNULL(DATEDIFF(MINUTE, p.OutTimeUtc, LEAD(p.InTimeUtc) OVER (ORDER BY p.InTimeUtc)), 0)
    FROM (
        SELECT i.PunchTimeUtc AS InTimeUtc,
               (SELECT MIN(o.PunchTimeUtc) FROM @punch o WHERE o.PunchType = 1 AND o.PunchTimeUtc > i.PunchTimeUtc) AS OutTimeUtc
        FROM @punch i
        WHERE i.PunchType = 0 AND (i.PrevType IS NULL OR i.PrevType = 1)
    ) p
    WHERE p.OutTimeUtc IS NOT NULL;

    DECLARE @FirstIn DATETIME2, @LastOut DATETIME2, @InCount INT = 0, @OutCount INT = 0,
            @SourceName VARCHAR(20), @DeviceId INT, @Pairs INT = 0, @Gross INT = 0, @Gap INT = 0;
    SELECT @FirstIn = MIN(PunchTimeUtc), @InCount = COUNT(*) FROM @punch WHERE PunchType = 0;
    SELECT @LastOut = MAX(PunchTimeUtc), @OutCount = COUNT(*) FROM @punch WHERE PunchType = 1;
    SELECT TOP 1 @SourceName = [Source], @DeviceId = DeviceId FROM @kept WHERE DeviceId IS NOT NULL ORDER BY Seq;
    IF @SourceName IS NULL SELECT TOP 1 @SourceName = [Source] FROM @kept ORDER BY Seq;
    SELECT @Pairs = COUNT(*), @Gross = ISNULL(SUM([Minutes]), 0), @Gap = ISNULL(SUM(GapAfterMins), 0) FROM @ivl;

    /* script 117: A DAY WITHOUT A ROSTERED SHIFT IS MEASURED AGAINST THE SHIFT ITS FIRST PUNCH FITS - the active shift
       whose start (its hours in force that day) is nearest to the first in. That shift gives the day its LENGTH and
       its break, nothing more: with no roster there is still no late or early rule. No punch, or no active shift:
       the default day (core.fn_StandardDayMinutes - a shift's length too, no longer a setting). */
    DECLARE @RelatedShiftId INT;
    IF @IsRest = 0 AND @ShiftStart IS NULL
        SELECT @RelatedShiftId = rs.ShiftId, @Standard = rs.StandardMinutes, @Break = rs.BreakMinutes
        FROM attendance.fn_ShiftByPunch(@WorkDate, @FirstIn) rs;

    /* ---- the day's kind and the approvals - read fresh on every run ---- */
    /* QA3 (ATT-8, LEV-2, REL-6): an approved leave covers its APPROVED days only - a partial approval keeps the first
       days (FromDate..ApprovedToDate, script 99); the days beyond are judged from the punches */
    DECLARE @OnLeave BIT = CASE WHEN EXISTS (
        SELECT 1 FROM workflow.LEAVE_REQUEST lr
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
        WHERE lr.EmployeeId = @EmployeeId AND ri.[Status] = 'Approved'
          AND lr.HalfDay IS NULL
          AND @WorkDate BETWEEN lr.FromDate AND ISNULL(lr.ApprovedToDate, lr.ToDate)) THEN 1 ELSE 0 END;
    /* script 83 (D3): an approved HALF-day leave covers half the standard; the other half follows the punches */
    DECLARE @Half CHAR(2) = (SELECT TOP 1 lr.HalfDay FROM workflow.LEAVE_REQUEST lr
                             JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
                             WHERE lr.EmployeeId = @EmployeeId AND ri.[Status] = 'Approved' AND lr.HalfDay IS NOT NULL
                               AND lr.FromDate = @WorkDate AND lr.ToDate = @WorkDate
                               AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= @WorkDate);
    /* script 83 (D1): a public holiday of every branch, or of the employee's branch that day */
    DECLARE @Holiday BIT = core.fn_IsHoliday(@WorkDate, @EmpBranch);
    DECLARE @PermApproved INT, @PermissionId INT;
    SELECT @PermApproved = SUM(ISNULL(ep.ApprovedMinutes, 0)), @PermissionId = MAX(ep.ExitPermissionId)
    FROM workflow.EXIT_PERMISSION ep
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ep.RequestInstanceId
    WHERE ep.EmployeeId = @EmployeeId AND ep.ExitDate = @WorkDate AND ri.[Status] = 'Approved';
    DECLARE @Approved INT = COALESCE(@HrApproved, @PermApproved, 0);

    DECLARE @OtApproved INT = ISNULL((
        SELECT SUM(ISNULL(o.ApprovedMinutes, 0))
        FROM workflow.OVERTIME_REQUEST o
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = o.RequestInstanceId
        WHERE o.EmployeeId = @EmployeeId AND o.WorkDate = @WorkDate AND ri.[Status] = 'Approved'), 0);

    /* script 83: WHERE the approved exit permissions lie matters (late window, early window, then the pool) */
    DECLARE @PermLate INT = 0, @PermEarly INT = 0;
    IF @HrApproved IS NULL AND @ShiftStartUtc IS NOT NULL AND @FirstIn IS NOT NULL
        SELECT @PermLate = ISNULL(SUM(x.LateOverlap), 0), @PermEarly = ISNULL(SUM(x.EarlyOverlap), 0)
        FROM (
            SELECT LateOverlap  = CASE WHEN w.LateRaw  > w.Cap THEN w.Cap ELSE w.LateRaw END,
                   EarlyOverlap = CASE WHEN w.EarlyRaw > w.Cap - CASE WHEN w.LateRaw > w.Cap THEN w.Cap ELSE w.LateRaw END
                                       THEN w.Cap - CASE WHEN w.LateRaw > w.Cap THEN w.Cap ELSE w.LateRaw END ELSE w.EarlyRaw END
            FROM (
                SELECT Cap = ISNULL(ep.ApprovedMinutes, 0),
                       LateRaw = CASE WHEN @FirstIn <= @ShiftStartUtc THEN 0
                                      ELSE (SELECT CASE WHEN o.e > o.s THEN DATEDIFF(MINUTE, o.s, o.e) ELSE 0 END
                                            FROM (SELECT s = CASE WHEN p.FromAt > @ShiftStartUtc THEN p.FromAt ELSE @ShiftStartUtc END,
                                                         e = CASE WHEN p.ToAt < @FirstIn THEN p.ToAt ELSE @FirstIn END) o) END,
                       EarlyRaw = CASE WHEN @LastOut IS NULL OR @LastOut >= @ShiftEndUtc THEN 0
                                       ELSE (SELECT CASE WHEN o.e > o.s THEN DATEDIFF(MINUTE, o.s, o.e) ELSE 0 END
                                             FROM (SELECT s = CASE WHEN p.FromAt > @LastOut THEN p.FromAt ELSE @LastOut END,
                                                          e = CASE WHEN p.ToAt < @ShiftEndUtc THEN p.ToAt ELSE @ShiftEndUtc END) o) END
                FROM workflow.EXIT_PERMISSION ep
                JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ep.RequestInstanceId
                /* the window as wall-clock moments of this day; past midnight for the small hours of an overnight shift */
                CROSS APPLY (SELECT FromAt = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, ep.FromTime)
                                                     + CASE WHEN @Crosses = 1 AND ep.FromTime < @ShiftStart THEN 1440 ELSE 0 END, CAST(@WorkDate AS DATETIME2)),
                                    ToAt   = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, ep.ToTime)
                                                     + CASE WHEN @Crosses = 1 AND ep.ToTime <= @ShiftStart THEN 1440 ELSE 0 END, CAST(@WorkDate AS DATETIME2))) p
                WHERE ep.EmployeeId = @EmployeeId AND ep.ExitDate = @WorkDate AND ri.[Status] = 'Approved'
            ) w
        ) x;

    /* script 83: the DST nights - the extra real hour of the autumn night is overtime only within an approved request */
    DECLARE @DstExtra INT = 0;
    IF @ShiftStartUtc IS NOT NULL AND @ShiftEndUtc IS NOT NULL
        SET @DstExtra = DATEDIFF(MINUTE, @ShiftStartUtc AT TIME ZONE 'Middle East Standard Time', @ShiftEndUtc AT TIME ZONE 'Middle East Standard Time')
                      - DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc);
    IF @DstExtra < 0 SET @DstExtra = 0;

    /* script 83 (D3): with a half-day leave the rule measures the OTHER half as a little day of its own -
       AM leave: from the middle of the shift to its end; PM leave: from its start to the middle. */
    DECLARE @FullStandard INT = @Standard, @HalfApplies BIT = 0;
    IF @Half IS NOT NULL AND @IsRest = 0 AND @OnLeave = 0 AND @Holiday = 0
    BEGIN
        SET @HalfApplies = 1;
        IF @ShiftStartUtc IS NOT NULL
        BEGIN
            DECLARE @Mid DATETIME2 = DATEADD(MINUTE, DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc) / 2, @ShiftStartUtc);
            IF @Half = 'AM' SET @ShiftStartUtc = @Mid; ELSE SET @ShiftEndUtc = @Mid;
        END
        SET @Break = @Break / 2;
        SET @Standard = @FullStandard / 2;
    END

    /* a decision answers a FACT: withdrawn (with a note) when the punch - QA3 (ATT-7): or the shift time - it was
       made about has changed since */
    EXEC attendance.usp_Anomaly_ClearIfPunchChanged @AttendanceId = @AttId, @FirstInUtc = @FirstIn, @LastOutUtc = @LastOut,
         @ShiftStartUtc = @ShiftStartUtc, @ShiftEndUtc = @ShiftEndUtc, @CheckShift = 1;
    /* HR's decisions on the day's anomalies are inputs of the rule */
    DECLARE @LateDecision VARCHAR(10), @EarlyDecision VARCHAR(10), @HalfAbsDecision VARCHAR(10);
    SELECT @LateDecision    = MAX(CASE WHEN [Type] = 'LateArrival'    THEN Decision END),
           @EarlyDecision   = MAX(CASE WHEN [Type] = 'EarlyDeparture' THEN Decision END),
           @HalfAbsDecision = MAX(CASE WHEN [Type] = 'HalfDayAbsence' THEN Decision END)
    FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @AttId;

    /* ---- the rule ---- */
    DECLARE @r TABLE ([Status] VARCHAR(20), LateMinutes INT, LateDeductMinutes INT, EarlyExitMinutes INT, MidDayGapMinutes INT,
                      ExitActualMinutes INT, ExitApprovedMinutes INT, ExitVarianceMinutes INT, OvertimeMinutes INT, WorkedMinutes INT,
                      CoveredMinutes INT, DayFraction DECIMAL(5,2), IsFullDay BIT, ShortfallMinutes INT, BreakApplied INT, StandardMinutes INT,
                      EarlyDeductMinutes INT, PermEdgeMinutes INT, PermGapMinutes INT);
    INSERT INTO @r
    SELECT [Status], LateMinutes, LateDeductMinutes, EarlyExitMinutes, MidDayGapMinutes,
           ExitActualMinutes, ExitApprovedMinutes, ExitVarianceMinutes, OvertimeMinutes, WorkedMinutes,
           CoveredMinutes, DayFraction, IsFullDay, ShortfallMinutes, BreakApplied, StandardMinutes, EarlyDeductMinutes,
           PermEdgeMinutes, PermGapMinutes
    FROM attendance.fn_AttendanceDayRule(@ShiftStartUtc, @ShiftEndUtc, @Break, @Tolerance, @Standard,
                                         @FirstIn, @LastOut, @Gap, @Approved, @Disposition, @OtApproved,
                                         @LateDecision, @EarlyDecision, @FullDayThreshold, @IsRest, @OnLeave, @Holiday,
                                         @PermLate, @PermEarly, @DstExtra);

    /* script 83 (D3): put the two halves together (the leave half covered, the measured half counts for half a day;
       no punch at all in the measured half is a HalfDayAbsence anomaly) */
    DECLARE @HalfAbsMinutes INT = 0;
    IF @HalfApplies = 1
    BEGIN
        SET @HalfAbsMinutes = CASE WHEN (SELECT [Status] FROM @r) = 'Absent' THEN @Standard ELSE 0 END;
        UPDATE @r
        SET DayFraction = CAST(0.50 + CASE WHEN [Status] = 'Absent' THEN CASE WHEN @HalfAbsDecision = 'Excused' THEN 0.50 ELSE 0.00 END
                                           ELSE ISNULL(DayFraction, 0) / 2 END AS DECIMAL(5,2)),
            CoveredMinutes = CoveredMinutes + (@FullStandard - @Standard)
                           + CASE WHEN [Status] = 'Absent' AND @HalfAbsDecision = 'Excused' THEN @Standard ELSE 0 END,
            StandardMinutes = @FullStandard;
        UPDATE @r SET IsFullDay = CASE WHEN DayFraction >= @FullDayThreshold THEN 1 ELSE 0 END,
                      ShortfallMinutes = CASE WHEN DayFraction >= 1 THEN 0 ELSE ShortfallMinutes END;
    END

    DECLARE @Status VARCHAR(20) = (SELECT [Status] FROM @r);
    /* QA3: a public holiday worked with a lost punch is a missing punch too (the holiday-work premium is paid on the
       worked minutes, which a lost out-punch leaves at 0) */
    DECLARE @HasAnomaly BIT = CASE WHEN @HasPunches = 1 AND @Status IN ('Present', 'RestDay', 'Holiday')
                                    AND (@InCount <> @OutCount OR @FirstIn IS NULL OR @LastOut IS NULL) THEN 1 ELSE 0 END;
    DECLARE @BranchId INT = @EmpBranch;
    /* QA3 (ATT-9): on the Actual basis the leave conversion takes the permission minutes the day USED - in the mid-day
       gap and at its edges - never the variance beyond them (ruled unpaid, offset against overtime or ignored) */
    DECLARE @ExitLeave INT = COALESCE(@LeaveOverride, CASE WHEN @LeaveBasis = 'Approved' THEN @Approved
                                                           ELSE (SELECT PermGapMinutes + PermEdgeMinutes FROM @r) END);

    BEGIN TRAN;

    /* QA3 (ATT-6): two writers of the same employee-day (a pull and a push, a reprocess and a replay) no longer both
       insert: the record is read again under an update lock; one HR entered meanwhile is left alone */
    IF @AttId IS NULL
    BEGIN
        DECLARE @NowManual BIT;
        SELECT @AttId = AttendanceId, @NowManual = IsManual, @OldExitLeave = ExitLeaveMinutes
        FROM attendance.ATTENDANCE_RECORD WITH (UPDLOCK, HOLDLOCK)
        WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate;
        IF @NowManual = 1 BEGIN COMMIT TRAN; SET @Outcome = 'Skipped'; RETURN; END
    END

    IF @AttId IS NULL
    BEGIN
        INSERT INTO attendance.ATTENDANCE_RECORD
            (EmployeeId, ShiftAssignmentId, WorkDate, FirstInUtc, LastOutUtc, PunchPairs, GrossMinutes, GapMinutes, BreakApplied,
             WorkedMinutes, StandardMinutes, DayFraction, IsFullDay, ShortfallMinutes, LateMinutes, LateDeductMinutes, EarlyExitMinutes,
             EarlyDeductMinutes, CoveredMinutes, OvertimeMinutes, ExitActualMinutes, ExitApprovedMinutes, ExitVarianceMinutes, ExitLeaveMinutes,
             ExitPermissionId, [Status], [Source], DeviceId, BranchId, HasAnomaly, IsManual, ProcessedUtc, RelatedShiftId)
        SELECT @EmployeeId, @Sa, @WorkDate, @FirstIn, @LastOut, @Pairs, @Gross, @Gap, r.BreakApplied,
               r.WorkedMinutes, r.StandardMinutes, r.DayFraction, r.IsFullDay, r.ShortfallMinutes, r.LateMinutes, r.LateDeductMinutes, r.EarlyExitMinutes,
               r.EarlyDeductMinutes, r.CoveredMinutes, r.OvertimeMinutes, r.ExitActualMinutes, r.ExitApprovedMinutes, r.ExitVarianceMinutes, @ExitLeave,
               @PermissionId, r.[Status], ISNULL(@SourceName, 'Device'), @DeviceId, @BranchId, @HasAnomaly, 0, SYSUTCDATETIME(), @RelatedShiftId
        FROM @r r;
        SET @AttId = SCOPE_IDENTITY();
        SET @Outcome = 'Inserted';
    END
    ELSE
    BEGIN
        UPDATE a
        SET a.ShiftAssignmentId = @Sa, a.FirstInUtc = @FirstIn, a.LastOutUtc = @LastOut, a.PunchPairs = @Pairs,
            a.GrossMinutes = @Gross, a.GapMinutes = @Gap, a.BreakApplied = r.BreakApplied,
            a.WorkedMinutes = r.WorkedMinutes, a.StandardMinutes = r.StandardMinutes, a.DayFraction = r.DayFraction,
            a.IsFullDay = r.IsFullDay, a.ShortfallMinutes = r.ShortfallMinutes, a.LateMinutes = r.LateMinutes,
            a.LateDeductMinutes = r.LateDeductMinutes, a.EarlyExitMinutes = r.EarlyExitMinutes, a.EarlyDeductMinutes = r.EarlyDeductMinutes,
            a.CoveredMinutes = r.CoveredMinutes,
            a.OvertimeMinutes = r.OvertimeMinutes, a.ExitActualMinutes = r.ExitActualMinutes,
            a.ExitApprovedMinutes = r.ExitApprovedMinutes, a.ExitVarianceMinutes = r.ExitVarianceMinutes, a.ExitLeaveMinutes = @ExitLeave,
            a.ExitPermissionId = COALESCE(@PermissionId, a.ExitPermissionId),
            a.[Status] = r.[Status],
            a.[Source] = CASE WHEN @HasPunches = 1 THEN ISNULL(@SourceName, a.[Source]) ELSE a.[Source] END,
            a.DeviceId = @DeviceId, a.BranchId = @BranchId, a.HasAnomaly = @HasAnomaly, a.ProcessedUtc = SYSUTCDATETIME(),
            a.RelatedShiftId = @RelatedShiftId
        FROM attendance.ATTENDANCE_RECORD a
        CROSS JOIN @r r
        WHERE a.AttendanceId = @AttId;
        SET @Outcome = 'Updated';
    END

    DELETE FROM attendance.ATTENDANCE_INTERVAL WHERE AttendanceId = @AttId;
    INSERT INTO attendance.ATTENDANCE_INTERVAL (AttendanceId, SeqNo, InTimeUtc, OutTimeUtc, [Minutes], GapAfterMins)
    SELECT @AttId, SeqNo, InTimeUtc, OutTimeUtc, [Minutes], GapAfterMins FROM @ivl;

    /* ---- the anomalies of the day ---- */
    DECLARE @Late INT = (SELECT LateMinutes FROM @r), @Early INT = (SELECT EarlyExitMinutes FROM @r);
    DECLARE @AutoNote NVARCHAR(300) = CASE WHEN @PermissionId IS NOT NULL THEN CONCAT(N'Covered by exit permission #', @PermissionId, N' (', @Approved, N' min approved).')
                                           ELSE CONCAT(N'Covered by HR exit approval (', @Approved, N' min).') END;
    EXEC attendance.usp_Attendance_SyncAnomalies
        @AttendanceId = @AttId, @EmployeeId = @EmployeeId, @WorkDate = @WorkDate,
        @LateMinutes = @Late, @EarlyExitMinutes = @Early, @HasAnomaly = @HasAnomaly,
        @ShiftStartUtc = @ShiftStartUtc, @ShiftEndUtc = @ShiftEndUtc, @FirstInUtc = @FirstIn, @LastOutUtc = @LastOut,
        @AutoExcuseEarly = 0, @AutoExcuseNote = @AutoNote, @HalfDayAbsenceMinutes = @HalfAbsMinutes;

    /* QA3 (REL-13): the leave minutes moved - a posting made at the period close follows them. script 117: so does a
       day whose LENGTH moved (its shift's hours changed): the same minutes are another share of the day. RepostDay
       changes nothing when the posting already says what the day says. */
    IF ISNULL(@OldExitLeave, 0) <> ISNULL(@ExitLeave, 0) OR ISNULL(@ExitLeave, 0) > 0
        EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;

    COMMIT TRAN;
END;
GO

/* ---------------------------------------------------------------- 5. the manual writer refuses an exempt person (script 117's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_ManualUpsert
    @EmployeeId       INT,
    @WorkDate         DATE,
    @FirstInUtc       DATETIME2 = NULL,
    @LastOutUtc       DATETIME2 = NULL,
    @ExitMinutes      INT = 0,                 -- a mid-day absence HR knows about (beyond the break)
    @ExitApprovedMins INT = 0,                 -- how much of it was authorised
    @Status           VARCHAR(20) = NULL,      -- NULL = the rule decides (roster, approved leave, punches)
    @BranchId         INT = NULL,
    @HrNote           NVARCHAR(300) = NULL,
    @Quiet            BIT = 0                  -- QA3: 1 = no result set (usp_Attendance_RecomputeManualDay)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @EmployeeId IS NULL OR @WorkDate IS NULL
    BEGIN RAISERROR('EmployeeId and WorkDate are required.', 16, 1); RETURN 1; END
    IF @FirstInUtc IS NOT NULL AND @LastOutUtc IS NOT NULL AND @LastOutUtc < @FirstInUtc
    BEGIN RAISERROR('The out time must not be before the in time.', 16, 1); RETURN 1; END
    IF @Status IS NOT NULL AND @Status NOT IN ('Present', 'Absent', 'RestDay', 'Leave', 'Holiday')
    BEGIN RAISERROR('Status must be Present, Absent, RestDay, Leave or Holiday.', 16, 1); RETURN 1; END
    /* script 83 (D10): a day that is already PAID for this employee is changed by a payroll adjustment, not here */
    DECLARE @PaidRc INT;
    EXEC @PaidRc = payroll.usp_AssertPeriodOpen @EmployeeId, @WorkDate;
    IF @PaidRc <> 0 RETURN 1;

    /* QA3 (ROS-1): outside the employment there is no working day to record */
    DECLARE @Hire DATE, @Term DATE, @EmpName NVARCHAR(150);
    SELECT @Hire = HireDate, @Term = TerminationDate, @EmpName = FullName FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId;
    IF @EmpName IS NULL BEGIN RAISERROR('Employee not found.', 16, 1); RETURN 1; END
    /* script 124: somebody set to "No salary, attendance or roster" has no attendance to record */
    IF EXISTS (SELECT 1 FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId AND IsExempt = 1)
    BEGIN
        RAISERROR(N'%s has no attendance: the employee is set to "No salary, attendance or roster".', 16, 1, @EmpName);
        RETURN 1;
    END
    IF @WorkDate < @Hire OR @WorkDate > @Term
    BEGIN
        DECLARE @OutsideMsg NVARCHAR(400) =
            CASE WHEN @WorkDate < @Hire
                 THEN CONCAT(@EmpName, N' was hired on ', CONVERT(CHAR(10), @Hire, 23), N': ', CONVERT(CHAR(10), @WorkDate, 23), N' is not one of their working days.')
                 ELSE CONCAT(@EmpName, N' left on ', CONVERT(CHAR(10), @Term, 23), N': ', CONVERT(CHAR(10), @WorkDate, 23), N' is not one of their working days.') END;
        RAISERROR('%s', 16, 1, @OutsideMsg);
        RETURN 1;
    END

    DECLARE @LeaveBasis VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'ExitLeaveBasis'), 'Actual');
    DECLARE @FullDayThreshold DECIMAL(5,2) = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'FullDayThreshold') AS DECIMAL(5,2)), 1.00);
    DECLARE @ToleranceSetting INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'AttendanceToleranceMinutes') AS INT), 10);
    DECLARE @StdDefault INT = core.fn_StandardDayMinutes();

    /* the record as it stands: HR's stored decisions are inputs */
    DECLARE @AttId BIGINT, @Disposition VARCHAR(20), @LeaveOverride INT, @OldExitLeave INT;
    SELECT @AttId = AttendanceId, @Disposition = ExitVarianceDisposition, @LeaveOverride = ExitLeaveOverrideMinutes,
           @OldExitLeave = ExitLeaveMinutes
    FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate;

    /* the rostered shift - QA3 (ATT-13): like the machine writer, only a roster whose month is APPROVED counts */
    DECLARE @EmpBranchOn INT = hr.fn_EmployeeBranchOn(@EmployeeId, @WorkDate);
    DECLARE @Sa INT, @ShiftGrace INT, @Break INT = 0, @IsRest BIT = 0, @ShiftStart TIME, @ShiftEnd TIME, @Crosses BIT = 0;
    SELECT @Sa = sa.ShiftAssignmentId, @IsRest = ISNULL(sa.IsRestDay, 0),
           @ShiftStart = s.StartTime, @ShiftEnd = s.EndTime,
           @ShiftGrace = s.GraceMinutes, @Break = ISNULL(s.BreakMinutes, 0), @Crosses = ISNULL(s.CrossesMidnight, 0)
    FROM attendance.SHIFT_ASSIGNMENT sa
    /* script 117: the shift's hours IN FORCE ON THAT DAY (attendance.SHIFT_HOURS), not the hours it has now */
    OUTER APPLY attendance.fn_ShiftHoursOn(sa.ShiftId, sa.WorkDate) s
    WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @WorkDate
      AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                  WHERE rm.BranchId = @EmpBranchOn
                    AND rm.MonthDate = DATEFROMPARTS(YEAR(@WorkDate), MONTH(@WorkDate), 1)
                    AND rm.[Status] = 'Approved');
    IF @Status = 'RestDay' SET @IsRest = 1;
    IF @IsRest = 1 SELECT @ShiftStart = NULL, @ShiftEnd = NULL, @ShiftGrace = NULL, @Break = 0;
    DECLARE @Tolerance INT = COALESCE(@ShiftGrace, @ToleranceSetting);

    DECLARE @ShiftStartUtc DATETIME2 = CASE WHEN @ShiftStart IS NULL THEN NULL
                                            ELSE DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @ShiftStart), CAST(@WorkDate AS DATETIME2)) END;
    DECLARE @ShiftEndUtc DATETIME2 = CASE WHEN @ShiftEnd IS NULL THEN NULL
                                          ELSE DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @ShiftEnd) + CASE WHEN @Crosses = 1 THEN 1440 ELSE 0 END, CAST(@WorkDate AS DATETIME2)) END;
    DECLARE @Standard INT = CASE WHEN @IsRest = 1 THEN 0
                                 WHEN @ShiftStart IS NULL THEN @StdDefault
                                 ELSE DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc) - @Break END;
    /* script 117: like the machine writer, a day without a rostered shift takes its length and break from the shift
       the first in fits (the default day when there is none) */
    DECLARE @RelatedShiftId INT;
    IF @IsRest = 0 AND @ShiftStart IS NULL
        SELECT @RelatedShiftId = rs.ShiftId, @Standard = rs.StandardMinutes, @Break = rs.BreakMinutes
        FROM attendance.fn_ShiftByPunch(@WorkDate, @FirstInUtc) rs;

    /* QA3 (ATT-13, ATT-8): a FULL-day approved leave covering its approved days; a half-day one is handled below */
    DECLARE @OnLeave BIT = CASE WHEN @Status = 'Leave' THEN 1
                                WHEN @Status IS NOT NULL THEN 0
                                WHEN EXISTS (SELECT 1 FROM workflow.LEAVE_REQUEST lr
                                             JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
                                             WHERE lr.EmployeeId = @EmployeeId AND ri.[Status] = 'Approved'
                                               AND lr.HalfDay IS NULL
                                               AND @WorkDate BETWEEN lr.FromDate AND ISNULL(lr.ApprovedToDate, lr.ToDate)) THEN 1 ELSE 0 END;
    DECLARE @Half CHAR(2) = (SELECT TOP 1 lr.HalfDay FROM workflow.LEAVE_REQUEST lr
                             JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
                             WHERE lr.EmployeeId = @EmployeeId AND ri.[Status] = 'Approved' AND lr.HalfDay IS NOT NULL
                               AND lr.FromDate = @WorkDate AND lr.ToDate = @WorkDate
                               AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= @WorkDate);
    /* script 83 (D1 / D7): with no status given, a public holiday of the employee's branch that day decides it */
    DECLARE @Holiday BIT = CASE WHEN @Status = 'Holiday' THEN 1
                                WHEN @Status IS NOT NULL THEN 0
                                ELSE core.fn_IsHoliday(@WorkDate, @EmpBranchOn) END;

    /* QA3 (ATT-13): the half-day leave, exactly as the machine writer does it - the other half is measured */
    DECLARE @FullStandard INT = @Standard, @HalfApplies BIT = 0;
    IF @Half IS NOT NULL AND @IsRest = 0 AND @OnLeave = 0 AND @Holiday = 0
    BEGIN
        SET @HalfApplies = 1;
        IF @ShiftStartUtc IS NOT NULL
        BEGIN
            DECLARE @Mid DATETIME2 = DATEADD(MINUTE, DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc) / 2, @ShiftStartUtc);
            IF @Half = 'AM' SET @ShiftStartUtc = @Mid; ELSE SET @ShiftEndUtc = @Mid;
        END
        SET @Break = @Break / 2;
        SET @Standard = @FullStandard / 2;
    END

    /* script 83: a decision answers a fact; a correction that moves the punch (QA3: or the shift) clears it */
    EXEC attendance.usp_Anomaly_ClearIfPunchChanged @AttendanceId = @AttId, @FirstInUtc = @FirstInUtc, @LastOutUtc = @LastOutUtc,
         @ShiftStartUtc = @ShiftStartUtc, @ShiftEndUtc = @ShiftEndUtc, @CheckShift = 1;
    DECLARE @LateDecision VARCHAR(10), @EarlyDecision VARCHAR(10), @HalfAbsDecision VARCHAR(10);
    SELECT @LateDecision    = MAX(CASE WHEN [Type] = 'LateArrival'    THEN Decision END),
           @EarlyDecision   = MAX(CASE WHEN [Type] = 'EarlyDeparture' THEN Decision END),
           @HalfAbsDecision = MAX(CASE WHEN [Type] = 'HalfDayAbsence' THEN Decision END)
    FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @AttId;

    DECLARE @Exit INT = ISNULL(@ExitMinutes, 0), @Approved INT = ISNULL(@ExitApprovedMins, 0);
    DECLARE @Gross INT = CASE WHEN @FirstInUtc IS NULL OR @LastOutUtc IS NULL THEN 0 ELSE DATEDIFF(MINUTE, @FirstInUtc, @LastOutUtc) END;
    /* @ExitMinutes is the absence BEYOND the break; the rule takes the raw gap and absorbs the break itself */
    DECLARE @Gap INT = CASE WHEN @Exit > 0 THEN @Exit + @Break ELSE 0 END;

    DECLARE @r TABLE ([Status] VARCHAR(20), LateMinutes INT, LateDeductMinutes INT, EarlyExitMinutes INT, MidDayGapMinutes INT,
                      ExitActualMinutes INT, ExitApprovedMinutes INT, ExitVarianceMinutes INT, OvertimeMinutes INT, WorkedMinutes INT,
                      CoveredMinutes INT, DayFraction DECIMAL(5,2), IsFullDay BIT, ShortfallMinutes INT, BreakApplied INT, StandardMinutes INT,
                      EarlyDeductMinutes INT, PermEdgeMinutes INT, PermGapMinutes INT);
    INSERT INTO @r
    SELECT [Status], LateMinutes, LateDeductMinutes, EarlyExitMinutes, MidDayGapMinutes,
           ExitActualMinutes, ExitApprovedMinutes, ExitVarianceMinutes, OvertimeMinutes, WorkedMinutes,
           CoveredMinutes, DayFraction, IsFullDay, ShortfallMinutes, BreakApplied, StandardMinutes, EarlyDeductMinutes,
           PermEdgeMinutes, PermGapMinutes
    FROM attendance.fn_AttendanceDayRule(@ShiftStartUtc, @ShiftEndUtc, @Break, @Tolerance, @Standard,
                                         @FirstInUtc, @LastOutUtc, @Gap, @Approved, @Disposition, 0,
                                         @LateDecision, @EarlyDecision, @FullDayThreshold, @IsRest, @OnLeave, @Holiday,
                                         0, 0, 0);      -- a manual entry states its exit minutes itself: no permission windows, no DST hour

    /* QA3 (ATT-13): the two halves together, as in the machine writer */
    DECLARE @HalfAbsMinutes INT = 0;
    IF @HalfApplies = 1
    BEGIN
        SET @HalfAbsMinutes = CASE WHEN (SELECT [Status] FROM @r) = 'Absent' THEN @Standard ELSE 0 END;
        UPDATE @r
        SET DayFraction = CAST(0.50 + CASE WHEN [Status] = 'Absent' THEN CASE WHEN @HalfAbsDecision = 'Excused' THEN 0.50 ELSE 0.00 END
                                           ELSE ISNULL(DayFraction, 0) / 2 END AS DECIMAL(5,2)),
            CoveredMinutes = CoveredMinutes + (@FullStandard - @Standard)
                           + CASE WHEN [Status] = 'Absent' AND @HalfAbsDecision = 'Excused' THEN @Standard ELSE 0 END,
            StandardMinutes = @FullStandard;
        UPDATE @r SET IsFullDay = CASE WHEN DayFraction >= @FullDayThreshold THEN 1 ELSE 0 END,
                      ShortfallMinutes = CASE WHEN DayFraction >= 1 THEN 0 ELSE ShortfallMinutes END;
    END

    DECLARE @FinalStatus VARCHAR(20) = COALESCE(@Status, (SELECT [Status] FROM @r));
    DECLARE @FinalBranch INT = COALESCE(@BranchId, @EmpBranchOn);
    DECLARE @ExitLeave INT = COALESCE(@LeaveOverride, CASE WHEN @LeaveBasis = 'Approved' THEN @Approved
                                                           ELSE (SELECT PermGapMinutes + PermEdgeMinutes FROM @r) END);
    DECLARE @Pairs INT = CASE WHEN @FirstInUtc IS NOT NULL AND @LastOutUtc IS NOT NULL THEN 1 ELSE 0 END;

    BEGIN TRAN;

    IF @AttId IS NOT NULL
        UPDATE a
        SET a.FirstInUtc = @FirstInUtc, a.LastOutUtc = @LastOutUtc, a.PunchPairs = @Pairs,
            a.GrossMinutes = @Gross, a.GapMinutes = @Exit, a.BreakApplied = r.BreakApplied,
            a.WorkedMinutes = r.WorkedMinutes, a.StandardMinutes = r.StandardMinutes, a.DayFraction = r.DayFraction,
            a.IsFullDay = r.IsFullDay, a.ShortfallMinutes = r.ShortfallMinutes,
            a.LateMinutes = r.LateMinutes, a.LateDeductMinutes = r.LateDeductMinutes,
            a.EarlyExitMinutes = r.EarlyExitMinutes, a.EarlyDeductMinutes = r.EarlyDeductMinutes, a.CoveredMinutes = r.CoveredMinutes,
            a.OvertimeMinutes = r.OvertimeMinutes,
            a.ExitActualMinutes = r.ExitActualMinutes, a.ExitApprovedMinutes = @Approved,
            a.ExitVarianceMinutes = r.ExitVarianceMinutes, a.ExitLeaveMinutes = @ExitLeave,
            a.[Status] = @FinalStatus, a.[Source] = 'Manual', a.IsManual = 1, a.HasAnomaly = 0,
            a.ShiftAssignmentId = @Sa, a.BranchId = @FinalBranch, a.DeviceId = NULL,
            a.HrNote = COALESCE(@HrNote, a.HrNote), a.ProcessedUtc = SYSUTCDATETIME()
        FROM attendance.ATTENDANCE_RECORD a CROSS JOIN @r r
        WHERE a.AttendanceId = @AttId;
    ELSE
    BEGIN
        INSERT INTO attendance.ATTENDANCE_RECORD
            (EmployeeId, ShiftAssignmentId, WorkDate, FirstInUtc, LastOutUtc, PunchPairs,
             GrossMinutes, GapMinutes, BreakApplied, WorkedMinutes, StandardMinutes,
             DayFraction, IsFullDay, ShortfallMinutes, LateMinutes, LateDeductMinutes, EarlyExitMinutes, EarlyDeductMinutes, CoveredMinutes,
             OvertimeMinutes, ExitActualMinutes, ExitApprovedMinutes, ExitVarianceMinutes, ExitLeaveMinutes,
             [Status], [Source], DeviceId, BranchId, HasAnomaly, IsManual, HrNote, ProcessedUtc)
        SELECT @EmployeeId, @Sa, @WorkDate, @FirstInUtc, @LastOutUtc, @Pairs,
               @Gross, @Exit, r.BreakApplied, r.WorkedMinutes, r.StandardMinutes,
               r.DayFraction, r.IsFullDay, r.ShortfallMinutes, r.LateMinutes, r.LateDeductMinutes, r.EarlyExitMinutes, r.EarlyDeductMinutes, r.CoveredMinutes,
               r.OvertimeMinutes, r.ExitActualMinutes, @Approved, r.ExitVarianceMinutes, @ExitLeave,
               @FinalStatus, 'Manual', NULL, @FinalBranch, 0, 1, @HrNote, SYSUTCDATETIME()
        FROM @r r;
        SET @AttId = SCOPE_IDENTITY();
    END

    /* script 117: the shift the day was measured against when it has no rostered one */
    UPDATE attendance.ATTENDANCE_RECORD SET RelatedShiftId = @RelatedShiftId WHERE AttendanceId = @AttId;

    /* a manual day has no intervals to show; the paired stretch is the entry itself */
    DELETE FROM attendance.ATTENDANCE_INTERVAL WHERE AttendanceId = @AttId;

    DECLARE @Late INT = (SELECT LateMinutes FROM @r), @Early INT = (SELECT EarlyExitMinutes FROM @r),
            @MidDay INT = (SELECT MidDayGapMinutes FROM @r);
    DECLARE @PermRemaining INT = @Approved - CASE WHEN @MidDay < @Approved THEN @MidDay ELSE @Approved END;
    DECLARE @AutoExcuse BIT = CASE WHEN @Early > 0 AND @Approved > 0 AND @PermRemaining >= @Early THEN 1 ELSE 0 END;
    DECLARE @AutoNote NVARCHAR(300) = CONCAT(N'Covered by the approved exit minutes of the manual entry (', @Approved, N' min).');
    EXEC attendance.usp_Attendance_SyncAnomalies
        @AttendanceId = @AttId, @EmployeeId = @EmployeeId, @WorkDate = @WorkDate,
        @LateMinutes = @Late, @EarlyExitMinutes = @Early, @HasAnomaly = 0,
        @ShiftStartUtc = @ShiftStartUtc, @ShiftEndUtc = @ShiftEndUtc, @FirstInUtc = @FirstInUtc, @LastOutUtc = @LastOutUtc,
        @AutoExcuseEarly = @AutoExcuse, @AutoExcuseNote = @AutoNote, @HalfDayAbsenceMinutes = @HalfAbsMinutes;

    /* QA3 (REL-13): a posting made at the period close follows the day's leave minutes - script 117: and the day's
       length (the same minutes are another share of a day whose shift hours changed) */
    IF ISNULL(@OldExitLeave, 0) <> ISNULL(@ExitLeave, 0) OR ISNULL(@ExitLeave, 0) > 0
        EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;

    COMMIT TRAN;

    IF ISNULL(@Quiet, 0) = 0
        SELECT AttendanceId, WorkedMinutes, StandardMinutes, DayFraction, IsFullDay,
               LateMinutes, OvertimeMinutes, ExitActualMinutes, ExitApprovedMinutes,
               ExitVarianceMinutes, ExitLeaveMinutes, [Status],
               CoveredMinutes, EarlyExitMinutes, LateDeductMinutes, EarlyDeductMinutes, HasAnomaly, IsManual, ShortfallMinutes
        FROM attendance.ATTENDANCE_RECORD
        WHERE AttendanceId = @AttId;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6. days that are not on the roster: never an exempt person's (script 108's body; the change is marked 'script 124') */
CREATE OR ALTER FUNCTION attendance.fn_UnrosteredDays (@FromDate DATE, @ToDate DATE)
RETURNS TABLE
AS RETURN
WITH p AS (
    SELECT r.EmployeeId, attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc) AS WorkDate, r.PunchTimeUtc
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId IS NOT NULL
      AND r.PunchTimeUtc >= CAST(@FromDate AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @ToDate) AS DATETIME2)
), d AS (
    SELECT p.EmployeeId, p.WorkDate, MIN(p.PunchTimeUtc) AS FirstPunch, MAX(p.PunchTimeUtc) AS LastPunch, COUNT(*) AS PunchCount
    FROM p WHERE p.WorkDate BETWEEN @FromDate AND @ToDate
    GROUP BY p.EmployeeId, p.WorkDate
)
SELECT d.EmployeeId, d.WorkDate, x.BranchId, d.FirstPunch, d.LastPunch, d.PunchCount,
       DATEDIFF(MINUTE, d.FirstPunch, d.LastPunch) AS WorkedMinutes,
       k.DecisionId AS DismissalId,
       CAST(CASE WHEN k.DecisionId IS NOT NULL AND k.PunchCount = d.PunchCount
                      AND k.FirstPunch = d.FirstPunch AND k.LastPunch = d.LastPunch THEN 1 ELSE 0 END AS BIT) AS IsDismissed
FROM d
JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId AND e.IsDeleted = 0
                  AND e.IsExempt = 0                                -- script 124: never a day to decide
CROSS APPLY (SELECT hr.fn_EmployeeBranchOn(d.EmployeeId, d.WorkDate) AS BranchId) x
OUTER APPLY (SELECT TOP 1 c.DecisionId, c.PunchCount, c.FirstPunch, c.LastPunch
             FROM attendance.UNROSTERED_DAY_DECISION c
             WHERE c.EmployeeId = d.EmployeeId AND c.WorkDate = d.WorkDate AND c.IsCurrent = 1 AND c.Decision = 'Dismissed'
             ORDER BY c.DecisionId DESC) k
WHERE EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
              WHERE rm.BranchId = x.BranchId AND rm.MonthDate = DATEFROMPARTS(YEAR(d.WorkDate), MONTH(d.WorkDate), 1) AND rm.[Status] = 'Approved')
  AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = d.EmployeeId AND sa.WorkDate = d.WorkDate)
  AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate);
GO

/* ---------------------------------------------------------------- 7. who gets a payslip: never an exempt person (script 103's body; the changes are marked 'script 124') */
CREATE OR ALTER FUNCTION payroll.fn_RunEmployees (@PayrollRunId INT)
RETURNS TABLE
AS RETURN
WITH r AS (SELECT PayrollRunId, PeriodStart, PeriodEnd, PeriodYearMonth FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId)
SELECT e.EmployeeId, CAST(0 AS BIT) AS SettlementOnly
FROM r
JOIN hr.EMPLOYEE e ON e.HireDate <= r.PeriodEnd AND (e.TerminationDate IS NULL OR e.TerminationDate >= r.PeriodStart)
WHERE e.IsExempt = 0                                                    -- script 124: no payslip at all
  AND (e.IsDeleted = 0
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = e.EmployeeId AND a.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd)
       OR EXISTS (SELECT 1 FROM payroll.PAYROLL_ADJUSTMENT adj WHERE adj.EmployeeId = e.EmployeeId AND adj.TargetPeriod = r.PeriodYearMonth AND adj.AppliedToPayslipId IS NULL))
UNION ALL
SELECT e.EmployeeId, CAST(1 AS BIT)
FROM r
JOIN hr.EMPLOYEE e ON e.TerminationDate < r.PeriodStart
WHERE e.IsExempt = 0                                                    -- script 124
  AND (EXISTS (SELECT 1 FROM payroll.fn_RunSeparations(@PayrollRunId) s WHERE s.EmployeeId = e.EmployeeId)
       OR EXISTS (SELECT 1 FROM payroll.fn_RunLeavePayouts(@PayrollRunId) p WHERE p.EmployeeId = e.EmployeeId));
GO

/* ---------------------------------------------------------------- 7b. a supplemental is made for people who are paid (script 103's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_Create
    @PeriodYearMonth CHAR(7), @CreatedByUserId INT,
    @Notes NVARCHAR(500)=NULL, @RunType VARCHAR(12)='Primary',
    @AsOfDate DATE = NULL      -- script 81: the clock. NULL = today in Beirut; a caller passes a date only to test the rule
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    /* script 78 (BUG-18): an explicit NULL or blank from the API means "the default", i.e. Primary. */
    SET @RunType = ISNULL(NULLIF(LTRIM(RTRIM(@RunType)), ''), 'Primary');

    IF payroll.fn_UserHasRole(@CreatedByUserId, N'HR') = 0
       AND payroll.fn_UserHasRole(@CreatedByUserId, N'Admin') = 0
    BEGIN RAISERROR('Payroll runs are prepared by HR.',16,1); RETURN 1; END
    IF @RunType NOT IN ('Primary','Supplemental')
    BEGIN RAISERROR('RunType is Primary or Supplemental.',16,1); RETURN 1; END
    IF @PeriodYearMonth NOT LIKE '[12][0-9][0-9][0-9]-[01][0-9]' OR TRY_CAST(@PeriodYearMonth + '-01' AS DATE) IS NULL
    BEGIN RAISERROR('The period must look like 2026-08.',16,1); RETURN 1; END

    DECLARE @Start DATE = CAST(@PeriodYearMonth + '-01' AS DATE);
    DECLARE @End   DATE = EOMONTH(@Start);
    DECLARE @Today DATE = ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE));
    DECLARE @UpTo  DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @End THEN DATEADD(DAY, -1, @Today) ELSE @End END;   -- completed days
    DECLARE @rc INT;

    IF @RunType = 'Primary'
    BEGIN
        IF EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN
                   WHERE PeriodYearMonth=@PeriodYearMonth AND RunType='Primary' AND [Status] <> 'Cancelled')
        BEGIN
            DECLARE @P1 CHAR(7)=@PeriodYearMonth;
            RAISERROR('A primary run for %s already exists. Cancel it first if it must be redone.',16,1,@P1);
            RETURN 1;
        END
        /* script 81: a primary may be created on ANY DAY OF ITS PERIOD - from the 1st on, not before */
        IF @Start > @Today
        BEGIN
            DECLARE @P0 CHAR(7)=@PeriodYearMonth; DECLARE @P0d VARCHAR(10)=CONVERT(VARCHAR(10),@Start,23);
            RAISERROR('The period %s has not started yet. Its primary run can be created from %s.',16,1,@P0,@P0d);
            RETURN 1;
        END
        EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = @PeriodYearMonth, @AsOfDate = @Today;
        IF @rc <> 0 RETURN 1;
    END
    ELSE
    BEGIN
        IF EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN
                   WHERE PeriodYearMonth=@PeriodYearMonth AND RunType='Supplemental' AND [Status] IN ('Draft','Review'))
        BEGIN RAISERROR('An open supplemental for this period already exists. Finish or cancel it first.',16,1); RETURN 1; END
        IF NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_ADJUSTMENT adj
                       WHERE adj.TargetPeriod=@PeriodYearMonth AND adj.AppliedToPayslipId IS NULL
                         /* script 124: an adjustment of somebody set to "No salary, attendance or roster" is never paid */
                         AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = adj.EmployeeId AND x.IsExempt = 1))
        BEGIN
            DECLARE @P3 CHAR(7)=@PeriodYearMonth;
            RAISERROR('No approved, unpaid adjustments target %s. There is nothing for a supplemental to pay.',16,1,@P3);
            RETURN 1;
        END
    END

    DECLARE @Primary CHAR(3) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey='PayrollPrimaryCurrency'),'USD');
    DECLARE @RateType VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey='PayrollRateType'),'Official');

    BEGIN TRAN;
    INSERT INTO payroll.PAYROLL_RUN
        (PeriodYearMonth,PeriodStart,PeriodEnd,PrimaryCurrency,Notes,CreatedByUserId,RunType)
    VALUES (@PeriodYearMonth,@Start,@End,@Primary,@Notes,@CreatedByUserId,@RunType);
    DECLARE @RunId INT = SCOPE_IDENTITY();

    ;WITH ccy AS (
        SELECT DISTINCT CurrencyCode FROM hr.SALARY_COMPONENT WHERE EffectiveTo IS NULL
        UNION SELECT CurrencyCode FROM workflow.TIP_DISTRIBUTION_AMOUNT
        UNION SELECT CurrencyCode FROM workflow.EXPENSE_REIMBURSEMENT
        UNION SELECT CurrencyCode FROM payroll.SALARY_ADVANCE WHERE IsSettled=0
        UNION SELECT CurrencyCode FROM payroll.PAYROLL_ADJUSTMENT WHERE AppliedToPayslipId IS NULL
        UNION SELECT @Primary
    )
    INSERT INTO payroll.PAYROLL_RUN_RATE
        (PayrollRunId,FromCurrency,ToCurrency,Rate,RateType,SourceEffectiveDate)
    SELECT @RunId, c.CurrencyCode, @Primary, x.Rate, x.RateType, x.EffectiveDate
    FROM ccy c
    CROSS APPLY (
        SELECT TOP 1
               CAST(CASE WHEN er.FromCurrency=c.CurrencyCode THEN er.Rate ELSE 1.0/er.Rate END AS DECIMAL(28,12)) AS Rate,
               er.RateType, er.EffectiveDate
        FROM core.EXCHANGE_RATE er
        WHERE ((er.FromCurrency=c.CurrencyCode AND er.ToCurrency=@Primary)
            OR (er.FromCurrency=@Primary AND er.ToCurrency=c.CurrencyCode))
          AND er.RateType=@RateType AND er.EffectiveDate <= @End
          AND er.Rate > 0                                   -- QA3 CON-9: a rate lost to rounding (0) is never used
        ORDER BY er.EffectiveDate DESC, er.ExchangeRateId DESC
    ) x
    WHERE c.CurrencyCode <> @Primary;

    IF @RunType='Primary'
    BEGIN
        DECLARE @NoRate CHAR(3) = (
            SELECT TOP 1 sc.CurrencyCode FROM hr.SALARY_COMPONENT sc
            WHERE sc.EffectiveTo IS NULL AND sc.CurrencyCode <> @Primary
              AND NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_RUN_RATE r
                              WHERE r.PayrollRunId=@RunId AND r.FromCurrency=sc.CurrencyCode));
        IF @NoRate IS NOT NULL
        BEGIN
            ROLLBACK TRAN;
            DECLARE @P4 CHAR(3)=@NoRate; DECLARE @P5 VARCHAR(20)=@RateType;
            RAISERROR('No %s rate of type %s is on file. Add the rate, then create the run.',16,1,@P4,@P5);
            RETURN 1;
        END
    END

    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId,[Action],ActedByUserId,Detail)
    VALUES (@RunId,'Created',@CreatedByUserId,
            CONCAT(@RunType,N' run for ',@PeriodYearMonth,N', rates read as of the period end (re-read while Draft, frozen from Review)',
                   CASE WHEN @RunType='Primary' AND @UpTo < @End
                        THEN CONCAT(N'; created on ',CONVERT(NVARCHAR(10),@Today,23),N', attendance checked up to ',CONVERT(NVARCHAR(10),@UpTo,23)) ELSE N'' END));
    COMMIT TRAN;

    SELECT @RunId AS PayrollRunId, @PeriodYearMonth AS PeriodYearMonth,
           'Draft' AS [Status], @Primary AS PrimaryCurrency, @RunType AS RunType;
END;
GO

/* ---------------------------------------------------------------- 7c. a run that pays an exempt person is never locked (script 103's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_Approve
    @PayrollRunId INT, @ActedByUserId INT,
    @AllowEarlyLock BIT = 0,    -- QA3 PAY-3: the Owner explicitly locks a primary before its period is over
    @AsOfDate DATE = NULL       -- the clock. NULL = today in Beirut; a caller passes a date only to test the rule
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    IF payroll.fn_UserHasRole(@ActedByUserId, N'Owner') = 0
    BEGIN RAISERROR('Only the Owner approves and locks a payroll run.',16,1); RETURN 1; END

    DECLARE @S VARCHAR(12), @Gen DATETIME2, @Type VARCHAR(12), @Period CHAR(7), @End DATE, @GenUpTo DATE;
    SELECT @S=[Status], @Gen=GeneratedAt, @Type=RunType, @Period=PeriodYearMonth, @End=PeriodEnd, @GenUpTo=GeneratedUpTo
    FROM payroll.PAYROLL_RUN WHERE PayrollRunId=@PayrollRunId;
    IF @S IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @S = 'Approved' BEGIN RAISERROR('This run is already approved and locked.',16,1); RETURN 1; END
    IF @S <> 'Review'
    BEGIN RAISERROR('A run is approved from Review - HR sends it there once the figures are ready.',16,1); RETURN 1; END
    IF @Gen IS NULL
    BEGIN RAISERROR('Nothing has been generated - there is nothing to approve.',16,1); RETURN 1; END

    /* script 124: NOBODY SET TO "No salary, attendance or roster" IS PAID. A primary run never gives them a payslip
       (fn_RunEmployees), and the API takes theirs out of a supplemental right after production's generator
       (usp_PayrollRun_DropExemptPayslips). A run that still holds one - generated outside the application, or before
       the setting was turned on - is never locked, whatever its type. */
    DECLARE @ExemptNames NVARCHAR(400) = (
        SELECT LEFT(STRING_AGG(CAST(ps.EmployeeName AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY ps.EmployeeName), 300)
        FROM payroll.PAYSLIP ps
        JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId AND e.IsExempt = 1
        WHERE ps.PayrollRunId = @PayrollRunId);
    IF @ExemptNames IS NOT NULL
    BEGIN
        RAISERROR(N'This run pays somebody set to "No salary, attendance or roster" (%s). Regenerate the run, then approve it.', 16, 1, @ExemptNames);
        RETURN 1;
    END

    /* script 81: AN ADJUSTMENT IS PAID ONCE - consumed by another run's payslip, or (for a primary) held by an open
       supplemental. QA3: or no longer there at all (its request was taken back after the run was generated). */
    DECLARE @Twice INT = (
        SELECT COUNT(DISTINCT adj.PayrollAdjustmentId)
        FROM payroll.PAYSLIP_LINE l
        JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId AND ps.PayrollRunId=@PayrollRunId
        JOIN payroll.PAYROLL_ADJUSTMENT adj ON adj.PayrollAdjustmentId=l.SourceId
        WHERE l.SourceType='Adjustment'
          AND (   EXISTS (SELECT 1 FROM payroll.PAYSLIP paid
                          WHERE paid.PayslipId=adj.AppliedToPayslipId AND paid.PayrollRunId<>@PayrollRunId)
               OR (@Type='Primary' AND EXISTS (
                          SELECT 1 FROM payroll.PAYSLIP_LINE sl
                          JOIN payroll.PAYSLIP sp ON sp.PayslipId=sl.PayslipId
                          JOIN payroll.PAYROLL_RUN sr ON sr.PayrollRunId=sp.PayrollRunId
                          WHERE sl.SourceType='Adjustment' AND sl.SourceId=adj.PayrollAdjustmentId
                            AND sr.PayrollRunId<>@PayrollRunId
                            AND sr.RunType='Supplemental' AND sr.[Status] IN ('Draft','Review')))));
    IF @Twice > 0
    BEGIN
        RAISERROR('This run carries %d adjustment(s) that a supplemental run pays. Regenerate the run so each adjustment is paid once, then approve it.',16,1,@Twice);
        RETURN 1;
    END
    DECLARE @Gone INT = (
        SELECT COUNT(DISTINCT l.SourceId)
        FROM payroll.PAYSLIP_LINE l
        JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId AND ps.PayrollRunId=@PayrollRunId
        WHERE l.SourceType='Adjustment'
          AND NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_ADJUSTMENT adj WHERE adj.PayrollAdjustmentId=l.SourceId));
    IF @Gone > 0
    BEGIN
        RAISERROR('This run pays %d adjustment(s) that no longer exist (the request was taken back). Regenerate the run, then approve it.',16,1,@Gone);
        RETURN 1;
    END

    DECLARE @Today DATE = ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE));
    DECLARE @Early BIT = 0, @rc INT;
    IF @Type = 'Primary'
    BEGIN
        /* QA3 PAY-3: a primary is locked once its last day is over. Before that, only by the Owner's explicit early lock -
           whatever happens after the run's attendance cut-off is then not paid by it (and the month counts as paid). */
        IF @Today <= @End
        BEGIN
            IF ISNULL(@AllowEarlyLock, 0) = 0
            BEGIN
                DECLARE @EndText VARCHAR(10) = CONVERT(VARCHAR(10), @End, 23),
                        @NextText VARCHAR(10) = CONVERT(VARCHAR(10), DATEADD(DAY, 1, @End), 23),
                        @CutText VARCHAR(10) = CONVERT(VARCHAR(10), ISNULL(@GenUpTo, DATEADD(DAY, -1, @Today)), 23);
                RAISERROR('The period %s runs until %s; it can be locked from %s. Locking it now is an EARLY LOCK, the Owner''s choice: the days after %s are paid as scheduled, and absences, overtime, holiday work and tips dated after that day, or anything entered for the month later, will not be paid by this run.',16,1,@Period,@EndText,@NextText,@CutText);
                RETURN 1;
            END
            SET @Early = 1;
        END

        /* QA3 PAY-4: the readiness gate of Create and Generate, asked once more for the completed days */
        EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = @Period, @AsOfDate = @Today;
        IF @rc <> 0 RETURN 1;

        /* QA3 PAY-5 / REL-3 / ATT-11: nothing the payslips were computed from may have changed since they were generated */
        DECLARE @StaleN INT, @StaleWhat NVARCHAR(1000);
        ;WITH st AS (SELECT DISTINCT EmployeeId, EmployeeName, Source FROM payroll.fn_RunStaleness(@PayrollRunId)),
              per AS (SELECT EmployeeId, EmployeeName, STRING_AGG(CAST(Source AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY Source) AS Sources
                      FROM st GROUP BY EmployeeId, EmployeeName)
        SELECT @StaleN = COUNT(*),
               @StaleWhat = LEFT(STRING_AGG(CAST(CONCAT(ISNULL(EmployeeName, N'the run'), N': ', Sources) AS NVARCHAR(MAX)), N'; ')
                                 WITHIN GROUP (ORDER BY EmployeeName), 900)
        FROM per;
        IF @StaleN > 0
        BEGIN
            RAISERROR(N'This run is out of date: what %d payslip(s) were computed from changed after it was generated (%s). Regenerate the run, check it, then approve it.',16,1,@StaleN,@StaleWhat);
            RETURN 1;
        END
    END

    BEGIN TRAN;
    /* QA3 PAY-11: the FIRST statement claims the run - only from Review and only as it was checked above. A second approval
       (or a regenerate or cancel in between) finds no row and changes nothing. */
    UPDATE payroll.PAYROLL_RUN
    SET [Status]='Approved', ApprovedByUserId=@ActedByUserId,
        ApprovedAt=SYSUTCDATETIME(), LockedAt=SYSUTCDATETIME(),
        LockedEarly = CASE WHEN @Early = 1 THEN CAST(1 AS BIT) ELSE NULL END
    WHERE PayrollRunId=@PayrollRunId AND [Status]='Review' AND GeneratedAt=@Gen;
    IF @@ROWCOUNT <> 1
    BEGIN
        ROLLBACK TRAN;
        RAISERROR('This run changed while it was being approved - approved, regenerated or cancelled by someone else. Open it again.',16,1);
        RETURN 1;
    END

    UPDATE er SET ReimbursedInPayrollAt=SYSUTCDATETIME()
    FROM workflow.EXPENSE_REIMBURSEMENT er
    WHERE er.ReimbursedInPayrollAt IS NULL
      AND EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE l
                  JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
                  WHERE ps.PayrollRunId=@PayrollRunId
                    AND l.SourceType='Expense' AND l.SourceId=er.ExpenseReimbursementId);

    UPDATE a SET RemainingAmount = a.RemainingAmount - d.Deducted,
                 IsSettled = IIF(a.RemainingAmount - d.Deducted <= 0, 1, 0)
    FROM payroll.SALARY_ADVANCE a
    JOIN (SELECT l.SourceId, SUM(l.Amount) AS Deducted
          FROM payroll.PAYSLIP_LINE l
          JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
          WHERE ps.PayrollRunId=@PayrollRunId AND l.SourceType='Advance'
          GROUP BY l.SourceId) d ON d.SourceId=a.SalaryAdvanceId;

    UPDATE adj SET AppliedToPayslipId = l.PayslipId
    FROM payroll.PAYROLL_ADJUSTMENT adj
    JOIN (SELECT l2.SourceId, MIN(l2.PayslipId) AS PayslipId
          FROM payroll.PAYSLIP_LINE l2
          JOIN payroll.PAYSLIP ps2 ON ps2.PayslipId=l2.PayslipId
          WHERE ps2.PayrollRunId=@PayrollRunId AND l2.SourceType='Adjustment'
          GROUP BY l2.SourceId) l ON l.SourceId=adj.PayrollAdjustmentId
    WHERE adj.AppliedToPayslipId IS NULL;

    /* QA3 PAY-2: the settlement is paid - by this payslip */
    UPDATE s SET PaidInPayslipId = l.PayslipId
    FROM workflow.SEPARATION s
    JOIN (SELECT l2.SourceId, MIN(l2.PayslipId) AS PayslipId
          FROM payroll.PAYSLIP_LINE l2
          JOIN payroll.PAYSLIP ps2 ON ps2.PayslipId=l2.PayslipId
          WHERE ps2.PayrollRunId=@PayrollRunId AND l2.SourceType='Separation'
          GROUP BY l2.SourceId) l ON l.SourceId=s.SeparationId
    WHERE s.PaidInPayslipId IS NULL;

    /* QA3 REL-14 / LEV-8: the leave balance paid (or recovered) on termination - by the payout line, or by the separation
       settlement's unused-leave line - is SETTLED in the ledger, per type, as of the termination date: the balance reads 0,
       so a moved termination date (or a later employment of the same person) never pays it twice */
    INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType, LeaveRequestId, Days, EffectiveDate, Note, CreatedBy, SourceType, SourceRef)
    SELECT e.EmployeeId, b.LeaveTypeId, CONVERT(CHAR(7), e.TerminationDate, 23), 'Adjustment', NULL, -b.Balance, e.TerminationDate,
           CONCAT(N'Leave balance settled on termination (payroll ', @Period, N', payslip ', ps.PayslipId, N').'), @ActedByUserId, 'TerminationPayout', ps.PayslipId
    FROM payroll.PAYSLIP ps
    JOIN hr.EMPLOYEE e ON e.EmployeeId=ps.EmployeeId AND e.TerminationDate IS NOT NULL
    CROSS APPLY (SELECT l.LeaveTypeId, CAST(SUM(l.Days) AS DECIMAL(9,2)) AS Balance
                 FROM hr.LEAVE_LEDGER l
                 JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId=l.LeaveTypeId AND lt.IsPaid=1
                 WHERE l.EmployeeId=e.EmployeeId AND l.EffectiveDate <= e.TerminationDate
                   AND EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER t WHERE t.LeaveTypeId=l.LeaveTypeId)
                 GROUP BY l.LeaveTypeId) b
    WHERE ps.PayrollRunId=@PayrollRunId
      AND EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE pl
                  LEFT JOIN hr.COMPONENT_TYPE pc ON pc.ComponentTypeId=pl.ComponentTypeId
                  WHERE pl.PayslipId=ps.PayslipId
                    AND (pl.SourceType='LeavePayout' OR (pl.SourceType='Separation' AND pc.SystemCode='UNUSED_LEAVE')))
      AND b.Balance <> 0
      AND NOT EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER z WHERE z.SourceType='TerminationPayout' AND z.SourceRef=ps.PayslipId AND z.LeaveTypeId=b.LeaveTypeId);

    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId,[Action],ActedByUserId,Detail)
    VALUES (@PayrollRunId,'Approved',@ActedByUserId,
            CONCAT(N'Locked by the Owner; expenses stamped, advances reduced, adjustments applied, settlements stamped, leave payouts settled in the ledger',
                   CASE WHEN @Early = 1
                        THEN CONCAT(N'; EARLY LOCK on ', CONVERT(NVARCHAR(10), @Today, 23), N': days after ',
                                    CONVERT(NVARCHAR(10), ISNULL(@GenUpTo, DATEADD(DAY, -1, @Today)), 23), N' paid as scheduled')
                        ELSE N'' END));
    COMMIT TRAN;

    SELECT @PayrollRunId AS PayrollRunId, 'Approved' AS [Status],
           (SELECT LockedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId=@PayrollRunId) AS LockedAt;
END;
GO

/* ---------------------------------------------------------------- 8. the guard of every roster writer: no roster for an exempt person (script 108's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_Roster_AssertEditable
    @CallerUserId    INT = NULL,
    @AllowPastInsert BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF OBJECT_ID('tempdb..#roster_change') IS NULL RETURN 0;
    IF NOT EXISTS (SELECT 1 FROM #roster_change) RETURN 0;

    DECLARE @msg NVARCHAR(400);

    /* a row for somebody who does not exist would otherwise die on the foreign key */
    IF EXISTS (SELECT 1 FROM #roster_change c
               WHERE NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE e WHERE e.EmployeeId = c.EmployeeId))
    BEGIN RAISERROR('Employee not found.', 16, 1); RETURN 1; END

    /* script 124: nobody set to "No salary, attendance or roster" (hr.EMPLOYEE.IsExempt) is rostered. The three
       generators (GenerateRange, CopyPeriod, ApplyPattern) insert from their #roster_plan AFTER this guard: an exempt
       person is taken out of the plan here, so a generator skips them. Nothing is refused here: this guard cannot tell
       a removal from an addition, and removing a stray row of theirs must pass. Adding or changing a row of theirs is
       refused by the table's trigger (attendance.trg_ShiftAssignment_NoExempt, by name), after the checks below - so
       somebody out of scope hears only that. */
    IF OBJECT_ID('tempdb..#roster_plan') IS NOT NULL
    BEGIN
        DELETE p FROM #roster_plan p JOIN hr.EMPLOYEE e ON e.EmployeeId = p.EmployeeId WHERE e.IsExempt = 1;
        DELETE c FROM #roster_change c JOIN hr.EMPLOYEE e ON e.EmployeeId = c.EmployeeId WHERE e.IsExempt = 1;
        IF NOT EXISTS (SELECT 1 FROM #roster_change) RETURN 0;
    END

    /* 102 (ROS-14): whose roster this caller may change */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    IF @SeesAll = 0 AND EXISTS (
        SELECT 1
        FROM #roster_change c
        WHERE NOT EXISTS (SELECT 1 FROM hr.BRANCH b
                          WHERE b.BranchId = hr.fn_EmployeeBranchOn(c.EmployeeId, c.WorkDate)
                            AND b.ManagerEmployeeId = @CallerEmp))
    BEGIN RAISERROR('You can only plan rosters for the branches you manage.', 16, 1); RETURN 1; END

    /* script 85 (D10): a day that is already PAID for the employee is not re-rostered - that is a payroll adjustment */
    IF EXISTS (SELECT 1 FROM #roster_change c WHERE payroll.fn_IsPeriodPaid(c.EmployeeId, c.WorkDate) = 1)
    BEGIN
        SET @msg = N'This period is paid ' + NCHAR(8212) + N' raise a payroll adjustment instead.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END

    /* (a) a branch-month with an OPEN roster request is read-only; "the branch" is the one of the day (D7) */
    DECLARE @OpenRid INT = (
        SELECT TOP 1 ri.RequestInstanceId
        FROM #roster_change c
        JOIN workflow.ROSTER_APPROVAL ra ON ra.BranchId = hr.fn_EmployeeBranchOn(c.EmployeeId, c.WorkDate)
                                        AND ra.MonthDate = DATEFROMPARTS(YEAR(c.WorkDate), MONTH(c.WorkDate), 1)
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
        WHERE ri.[Status] IN ('Draft', 'Pending', 'OnHold')
        ORDER BY ri.RequestInstanceId DESC);
    IF @OpenRid IS NOT NULL
    BEGIN
        SET @msg = N'Waiting for approval ' + NCHAR(8212) + N' request #%d. Withdraw or wait for the decision before editing.';
        RAISERROR(@msg, 16, 1, @OpenRid);
        RETURN 1;
    END

    /* (b) in an APPROVED month, the past - and any day attendance already judged - is a record */
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    /* 108: who may add a day the approved roster does not know is read from two permissions (Role permissions,
       card Attendance) - no longer "whoever holds EMP_VIEW_ALL". NULL = the system itself: allowed. */
    DECLARE @MayToday BIT = attendance.fn_MayDecideUnrostered(@CallerUserId, @Today),
            @MayPast  BIT = attendance.fn_MayDecideUnrostered(@CallerUserId, DATEADD(DAY, -1, @Today));
    DECLARE @locked TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, IsRecorded BIT NOT NULL, IsInsert BIT NOT NULL);
    INSERT INTO @locked (EmployeeId, WorkDate, IsRecorded, IsInsert)
    SELECT c.EmployeeId, c.WorkDate,
           CASE WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD ar
                             WHERE ar.EmployeeId = c.EmployeeId AND ar.WorkDate = c.WorkDate) THEN 1 ELSE 0 END,
           CASE WHEN EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                             WHERE sa.EmployeeId = c.EmployeeId AND sa.WorkDate = c.WorkDate) THEN 0 ELSE 1 END
    FROM #roster_change c
    JOIN attendance.ROSTER_MONTH rm ON rm.BranchId = hr.fn_EmployeeBranchOn(c.EmployeeId, c.WorkDate)
                                   AND rm.MonthDate = DATEFROMPARTS(YEAR(c.WorkDate), MONTH(c.WorkDate), 1)
                                   AND rm.[Status] = 'Approved';
    /* 108: a MISSING row for TODAY, for somebody who has ALREADY PUNCHED today, is a "not on roster" day being
       decided - that takes the permission for today. Planning today for people who have not punched, and every
       future day, stay as they were. */
    IF @MayToday = 0 AND EXISTS (
        SELECT 1 FROM @locked l
        WHERE l.WorkDate = @Today AND l.IsInsert = 1 AND l.IsRecorded = 0
          AND EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r
                      WHERE r.EmployeeId = l.EmployeeId
                        AND r.PunchTimeUtc >= CAST(l.WorkDate AS DATETIME2)
                        AND r.PunchTimeUtc <  CAST(DATEADD(DAY, 2, l.WorkDate) AS DATETIME2)
                        AND attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc) = l.WorkDate))
    BEGIN
        SET @msg = N'This day is already in an approved roster month and the employee has punched today ' + NCHAR(8212) + N' adding the day needs the permission to decide today''s days that are not on the roster.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END
    DELETE FROM @locked WHERE IsRecorded = 0 AND WorkDate >= @Today;      -- a future day may still change

    IF EXISTS (SELECT 1 FROM @locked WHERE IsRecorded = 1)
    BEGIN
        SET @msg = N'This day is already in an approved roster and attendance was recorded ' + NCHAR(8212) + N' correct the attendance record instead.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END
    IF EXISTS (SELECT 1 FROM @locked WHERE IsInsert = 0)
    BEGIN
        SET @msg = N'This day is already in an approved roster and is in the past ' + NCHAR(8212) + N' it can no longer be changed.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END
    /* what is left are MISSING past days with no record (the "not on roster" days): added one by one, by whoever
       holds the permission for past days (108; it was "HR", meaning EMP_VIEW_ALL, in script 102) */
    IF EXISTS (SELECT 1 FROM @locked) AND @AllowPastInsert = 0
    BEGIN
        SET @msg = N'This day is already in an approved roster and is in the past ' + NCHAR(8212) + N' a generator does not fill it; HR can add the missing day on its own.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END
    IF EXISTS (SELECT 1 FROM @locked) AND @MayPast = 0
    BEGIN
        SET @msg = N'This day is already in an approved roster and is in the past ' + NCHAR(8212) + N' adding the missing day needs the permission to decide past days that are not on the roster.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END

    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 9. the one-cell roster writer refuses an exempt person (script 108's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_ShiftAssignment_Upsert
    @EmployeeId INT, @WorkDate DATE, @ShiftId INT = NULL, @IsRestDay BIT = 0,
    @CallerUserId INT = NULL,         -- 102 (ROS-14): the signed-in user; NULL = the system
    @Quiet BIT = 0                    -- 108: 1 = no result set (attendance.usp_UnrosteredDay_Decide calls it)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @msg NVARCHAR(400), @Name NVARCHAR(150), @Hire DATE, @Term DATE, @DayText VARCHAR(20), @BoundText VARCHAR(20);
    SET @IsRestDay = ISNULL(@IsRestDay, 0);

    IF @ShiftId IS NULL AND @IsRestDay = 0
    BEGIN RAISERROR('Choose a shift, or mark the day as a rest day.', 16, 1); RETURN 1; END

    /* 102 (ROS-1): nobody is rostered outside their employment */
    SELECT @Name = FullName, @Hire = HireDate, @Term = TerminationDate FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId;
    IF @Name IS NOT NULL AND (@WorkDate < @Hire OR @WorkDate > @Term)
    BEGIN
        SET @DayText = CONVERT(VARCHAR(11), @WorkDate, 106);
        IF @WorkDate < @Hire
        BEGIN
            SET @BoundText = CONVERT(VARCHAR(11), @Hire, 106);
            SET @msg = N'%s is not employed yet on %s ' + NCHAR(8212) + N' the employment starts on %s.';
        END
        ELSE
        BEGIN
            SET @BoundText = CONVERT(VARCHAR(11), @Term, 106);
            SET @msg = N'%s is no longer employed on %s ' + NCHAR(8212) + N' the employment ended on %s.';
        END
        RAISERROR(@msg, 16, 1, @Name, @DayText, @BoundText);
        RETURN 1;
    END

    /* 102 (ROS-9): a retired shift is never rostered again (a day that already has it may keep it) */
    IF @IsRestDay = 0
       AND EXISTS (SELECT 1 FROM attendance.SHIFT WHERE ShiftId = @ShiftId AND IsActive = 0)
       AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT
                       WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate AND ShiftId = @ShiftId AND IsRestDay = 0)
    BEGIN
        SET @msg = N'That shift is retired ' + NCHAR(8212) + N' choose an active shift.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END

    /* 108: is this a "not on roster" day - punches, an approved month, no row, no record? Its facts are read BEFORE
       the write, because the write is what takes the day off that list. NULL = it is not one. */
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @UFirst DATETIME2, @ULast DATETIME2, @UCount INT;
    IF @WorkDate <= @Today
        SELECT @UFirst = FirstPunch, @ULast = LastPunch, @UCount = PunchCount
        FROM attendance.fn_UnrosteredDays(@WorkDate, @WorkDate) WHERE EmployeeId = @EmployeeId;

    IF OBJECT_ID('tempdb..#roster_change') IS NOT NULL DROP TABLE #roster_change;
    CREATE TABLE #roster_change (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL);
    INSERT INTO #roster_change (EmployeeId, WorkDate)
    SELECT @EmployeeId, @WorkDate
    WHERE NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT
                      WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate
                        AND ISNULL(ShiftId, -1) = ISNULL(@ShiftId, -1) AND IsRestDay = @IsRestDay);
    DECLARE @rc INT;
    EXEC @rc = attendance.usp_Roster_AssertEditable @CallerUserId = @CallerUserId, @AllowPastInsert = 1;
    DROP TABLE #roster_change;
    IF @rc <> 0 RETURN 1;

    /* script 124: nobody set to "No salary, attendance or roster" is rostered. Asked after the guard, so a caller who
       may not plan this person's branch is told only that (the table's trigger refuses any other writer the same way). */
    SET @Name = (SELECT FullName FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId AND IsExempt = 1);
    IF @Name IS NOT NULL
    BEGIN
        RAISERROR(N'%s has no roster: the employee is set to "No salary, attendance or roster".', 16, 1, @Name);
        RETURN 1;
    END

    DECLARE @Inserted BIT = 0;
    IF EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT
               WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate)
        /* a no-op click must not mark the roster as changed */
        UPDATE attendance.SHIFT_ASSIGNMENT
        SET ShiftId = @ShiftId, IsRestDay = @IsRestDay, ModifiedUtc = SYSUTCDATETIME()
        WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate
          AND (ISNULL(ShiftId, -1) <> ISNULL(@ShiftId, -1) OR IsRestDay <> @IsRestDay);
    ELSE
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay, ModifiedUtc)
        VALUES (@EmployeeId, @ShiftId, @WorkDate, @IsRestDay, SYSUTCDATETIME());
        SET @Inserted = 1;
    END

    /* 108: adding the row of a "not on roster" day IS the decision on it, through whichever door it came (the
       Roster page or the decision on the Daily attendance page): who decided, when, and the punches the decision
       answered are kept. A dismissal of the same day no longer stands. */
    IF @Inserted = 1 AND @UCount IS NOT NULL
    BEGIN
        /* the new row first, the older ones retired after it: if the INSERT fails, nothing has changed */
        DECLARE @NewDecision INT;
        INSERT INTO attendance.UNROSTERED_DAY_DECISION
            (EmployeeId, WorkDate, Decision, ShiftId, ShiftAssignmentId, PunchCount, FirstPunch, LastPunch, DecidedByUserId)
        SELECT @EmployeeId, @WorkDate, CASE WHEN @IsRestDay = 1 THEN 'RestDay' ELSE 'Shift' END, @ShiftId,
               sa.ShiftAssignmentId, @UCount, @UFirst, @ULast, @CallerUserId
        FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @WorkDate;
        SET @NewDecision = SCOPE_IDENTITY();
        IF @NewDecision IS NOT NULL
            UPDATE attendance.UNROSTERED_DAY_DECISION SET IsCurrent = 0
            WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate AND IsCurrent = 1 AND DecisionId <> @NewDecision;
    END

    /* 102 (ROS-6): a missing day added to the past of an APPROVED month is derived now - the punches of a
       "not on roster" day become an attendance record (the guard let it through: no record, not paid).
       108: so is TODAY's day when it already has punches - today's punches were processed when they arrived
       (with nothing to write), so without this the day would show nowhere until the next punch. A day of today
       nobody has punched on, and every future day, are still not derived here. */
    IF @Inserted = 1 AND (@WorkDate < @Today OR (@WorkDate = @Today AND @UCount IS NOT NULL))
       AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                   WHERE rm.BranchId = hr.fn_EmployeeBranchOn(@EmployeeId, @WorkDate)
                     AND rm.MonthDate = DATEFROMPARTS(YEAR(@WorkDate), MONTH(@WorkDate), 1)
                     AND rm.[Status] = 'Approved')
        EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;

    IF ISNULL(@Quiet, 0) = 0
        SELECT ShiftAssignmentId FROM attendance.SHIFT_ASSIGNMENT
        WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 9b. the roster table itself: no row is added for an exempt person, whoever writes it (NEW) */
/* Every roster writer of the repository goes through usp_Roster_AssertEditable, but not every writer has to (a rebuild
   from attendance, a swap, a test or an import writes the table directly). This trigger is the last word: a statement
   that adds a row for somebody set to "No salary, attendance or roster", or moves a row to them, or changes the shift
   or the day of one of theirs, is refused as a whole, by name. Removing a row always passes (a clean-up, the Roster
   page's delete), and so does an update that changes nothing that matters (the change-stamp trigger's ModifiedUtc).
   The person is read in the writer's transaction: while hr.usp_Employee_SetExempt is turning the setting on, the
   read waits for it, so a generator cannot slip a row in after the clean-up. THROW, not RAISERROR: inside a trigger
   it ends the statement and rolls the caller's transaction back, and the API shows the first sentence (50000). */
CREATE OR ALTER TRIGGER attendance.trg_ShiftAssignment_NoExempt
ON attendance.SHIFT_ASSIGNMENT
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    /* script 124 */
    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    DECLARE @Name NVARCHAR(150) = (
        SELECT TOP 1 e.FullName
        FROM inserted i
        JOIN hr.EMPLOYEE e ON e.EmployeeId = i.EmployeeId AND e.IsExempt = 1
        LEFT JOIN deleted d ON d.ShiftAssignmentId = i.ShiftAssignmentId
        WHERE d.ShiftAssignmentId IS NULL
           OR i.EmployeeId <> d.EmployeeId
           OR i.WorkDate <> d.WorkDate
           OR ISNULL(i.ShiftId, -1) <> ISNULL(d.ShiftId, -1)
           OR i.IsRestDay <> d.IsRestDay
        ORDER BY e.FullName);
    IF @Name IS NULL RETURN;
    DECLARE @msg NVARCHAR(400) = CONCAT(@Name, N' has no roster: the employee is set to "No salary, attendance or roster".');
    THROW 50000, @msg, 1;
END;
GO

/* ---------------------------------------------------------------- 10. payroll readiness: nothing of an exempt person counts (script 108's body; the changes are marked 'script 124') */
/* Unprocessed punches, the quarantined punches of a PIN mapped to the person, anomalies, corrections waiting, rostered
   days with no record and exit variances. Days not on the roster: attendance.fn_UnrosteredDays leaves them out
   already. usp_PayrollRun_AssertReady, usp_PayrollReadiness_Get and usp_Attendance_PayrollReadiness read this function. */
CREATE OR ALTER FUNCTION attendance.fn_PayrollReadiness (@PeriodYearMonth CHAR(7), @AsOfDate DATE)
RETURNS TABLE
AS RETURN
WITH p AS (
    SELECT CAST(@PeriodYearMonth + '-01' AS DATE) AS PeriodStart,
           EOMONTH(CAST(@PeriodYearMonth + '-01' AS DATE)) AS PeriodEnd,
           DATEADD(DAY, -1, ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE))) AS Yesterday
), q AS (
    SELECT PeriodStart, PeriodEnd, CASE WHEN Yesterday < PeriodEnd THEN Yesterday ELSE PeriodEnd END AS UpTo FROM p
), c AS (
    SELECT q.PeriodStart, q.PeriodEnd, q.UpTo,
        /* script 124: nothing of a person set to "No salary, attendance or roster" counts in any of these */
        (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG r
         WHERE r.IsProcessed = 0 AND r.EmployeeId IS NOT NULL AND CAST(r.PunchTimeUtc AS DATE) BETWEEN q.PeriodStart AND q.UpTo
           AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = r.EmployeeId AND x.IsExempt = 1)) AS UnprocessedPunches,
        /* the punches still WAITING for an owner: script 83's quarantine view, which (script 100, unit B) leaves out
           the punches HR set aside - so the "Set aside" button unblocks payroll */
        (SELECT COUNT(*) FROM attendance.DEVICE_PUNCH_QUARANTINE pq
         WHERE CAST(pq.PunchTime AS DATE) BETWEEN q.PeriodStart AND q.UpTo
           AND NOT EXISTS (SELECT 1 FROM attendance.EMPLOYEE_DEVICE ed JOIN hr.EMPLOYEE x ON x.EmployeeId = ed.EmployeeId AND x.IsExempt = 1
                           WHERE ed.DeviceId = pq.DeviceId AND ed.EnrollPin = pq.EnrollPin)) AS UnresolvedPinPunches,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD a
         WHERE a.HasAnomaly = 1 AND a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)) AS OpenAnomalies,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_CORRECTION cr
         JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = cr.AttendanceId
         WHERE cr.ApprovalStatus = 'Pending' AND a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)) AS PendingCorrections,
        /* a rostered day of an APPROVED roster month (the branch of the day), inside the employment (QA3 REL-1) */
        (SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT sa
         JOIN hr.EMPLOYEE e ON e.EmployeeId = sa.EmployeeId AND e.IsDeleted = 0 AND e.IsExempt = 0
         WHERE sa.WorkDate BETWEEN q.PeriodStart AND q.UpTo
           AND sa.WorkDate >= e.HireDate AND (e.TerminationDate IS NULL OR sa.WorkDate <= e.TerminationDate)
           AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                       WHERE rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate)
                         AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1)
                         AND rm.[Status] = 'Approved')
           AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                           WHERE a.EmployeeId = sa.EmployeeId AND a.WorkDate = sa.WorkDate)) AS RosteredDaysWithNoRecord,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD a
         WHERE a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND a.ExitVarianceMinutes > 0 AND a.ExitVarianceDisposition IS NULL
           AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)) AS UndecidedExitVariances,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY an
         WHERE an.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND an.Decision IS NULL AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = an.EmployeeId AND x.IsExempt = 1)) AS UndecidedAnomalies,
        /* 108: completed days somebody punched on that the approved roster does not know and nobody has decided
           (no roster row, no record, no dismissal that still stands), outside a period already paid for the employee */
        (SELECT COUNT(*) FROM attendance.fn_UnrosteredDays(q.PeriodStart, q.UpTo) u
         WHERE u.IsDismissed = 0 AND payroll.fn_IsPeriodPaid(u.EmployeeId, u.WorkDate) = 0) AS UndecidedUnrosteredDays,
        /* 108: do they block THIS period? From the month of setting OffRosterBlocksPayrollFrom on; empty, missing or
           unreadable = never (they are still counted) */
        CAST(CASE WHEN q.PeriodStart >= TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT TOP 1 SettingValue FROM core.SETTING
                                                                    WHERE SettingKey = 'OffRosterBlocksPayrollFrom'))), N'') + N'-01' AS DATE)
                  THEN 1 ELSE 0 END AS BIT) AS UnrosteredDaysBlock
    FROM q
)
SELECT @PeriodYearMonth AS PeriodYearMonth, c.PeriodStart, c.PeriodEnd,
       c.UnprocessedPunches, c.UnresolvedPinPunches, c.OpenAnomalies, c.PendingCorrections,
       c.RosteredDaysWithNoRecord, c.UndecidedExitVariances, c.UndecidedAnomalies,
       CAST(CASE WHEN c.UnprocessedPunches = 0 AND c.UnresolvedPinPunches = 0 AND c.OpenAnomalies = 0 AND c.PendingCorrections = 0
                  AND c.RosteredDaysWithNoRecord = 0 AND c.UndecidedExitVariances = 0 AND c.UndecidedAnomalies = 0
                  AND (c.UndecidedUnrosteredDays = 0 OR c.UnrosteredDaysBlock = 0)        -- 108
                 THEN 1 ELSE 0 END AS BIT) AS IsReady,
       c.UpTo AS CountedUpTo,
       c.UndecidedUnrosteredDays, c.UnrosteredDaysBlock                                    -- 108 (appended: every reader selects by name)
FROM c;
GO

/* ---------------------------------------------------------------- 11a. the employee list carries IsExempt (script 87's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE hr.usp_Employee_GetAll
    @CallerUserId INT = NULL      -- script 87 (BUG-04): the signed-in user; without EMP_VIEW_ALL they see their own rows and the branches they manage
AS BEGIN SET NOCOUNT ON;
    /* script 87 (BUG-04): what this caller may see. NULL caller = the system itself (jobs, other procedures): everything. */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    SELECT e.EmployeeId, e.FullName, e.NationalId, e.NssfNumber, e.HireDate, e.TerminationDate,
           e.ApprovalTier,
           b.Name AS Branch, d.Name AS Department, p.Title AS Position,
           e.IsExempt                                                      -- script 124 (appended: a reader by position keeps its columns): the list's badge; the roster hides them
    FROM hr.EMPLOYEE e
    JOIN hr.BRANCH b     ON b.BranchId = e.BranchId
    JOIN hr.DEPARTMENT d ON d.DepartmentId = e.DepartmentId
    JOIN hr.[POSITION] p ON p.PositionId = e.PositionId
    WHERE e.IsDeleted = 0
      AND (@SeesAll = 1 OR e.EmployeeId = @CallerEmp OR EXISTS (SELECT 1 FROM hr.BRANCH mb WHERE mb.ManagerEmployeeId = @CallerEmp AND mb.BranchId = e.BranchId))
    ORDER BY e.FullName;
END;
GO

/* ---------------------------------------------------------------- 11b. roster gaps: never an exempt person (script 102's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_ShiftAssignment_GetGaps
    @FromDate DATE, @ToDate DATE,
    @CallerUserId INT = NULL,         -- script 87 (BUG-04): without EMP_VIEW_ALL, own rows and the branches managed
    @BranchId     INT = NULL          -- 102 (ROS-8)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    ;WITH cal_dates AS (
        SELECT @FromDate AS d
        UNION ALL
        SELECT DATEADD(DAY, 1, d) FROM cal_dates WHERE d < @ToDate
    )
    SELECT e.EmployeeId, e.FullName, c.d AS WorkDate, b.BranchId
    FROM cal_dates c
    CROSS JOIN hr.EMPLOYEE e
    CROSS APPLY (SELECT hr.fn_EmployeeBranchOn(e.EmployeeId, c.d) AS BranchId) b
    WHERE e.IsDeleted = 0
      AND e.IsExempt = 0                                                  -- script 124: no roster, so never a gap
      AND e.HireDate <= c.d
      AND (e.TerminationDate IS NULL OR e.TerminationDate >= c.d)
      AND (@SeesAll = 1 OR e.EmployeeId = @CallerEmp
           OR EXISTS (SELECT 1 FROM hr.BRANCH mb WHERE mb.ManagerEmployeeId = @CallerEmp AND mb.BranchId = b.BranchId))
      AND (@BranchId IS NULL OR b.BranchId = @BranchId)
      AND core.fn_IsHoliday(c.d, b.BranchId) = 0
      AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                      WHERE sa.EmployeeId = e.EmployeeId AND sa.WorkDate = c.d)
    ORDER BY c.d, e.FullName
    OPTION (MAXRECURSION 400);
END;
GO

/* ---------------------------------------------------------------- 11c. the auto-roster's staff: never an exempt person (script 102's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_AutoRoster_GetContext
    @BranchId      INT,
    @MonthDate     DATE,                -- any day of the month; normalised to the 1st
    @LookbackWeeks INT = NULL,          -- NULL = the setting RosterFairnessLookbackWeeks
    @CallerUserId  INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @MonthDate IS NULL
    BEGIN RAISERROR('Give a real month.', 16, 1); RETURN 1; END
    SET @MonthDate = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);

    IF NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId)
    BEGIN RAISERROR('Branch not found.', 16, 1); RETURN 1; END
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    IF @SeesAll = 0 AND NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId AND ManagerEmployeeId = @CallerEmp)
    BEGIN RAISERROR('You can only plan rosters for the branches you manage.', 16, 1); RETURN 1; END

    IF @LookbackWeeks IS NULL
        SET @LookbackWeeks = TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'RosterFairnessLookbackWeeks') AS INT);
    SET @LookbackWeeks = ISNULL(@LookbackWeeks, 26);
    IF @LookbackWeeks < 0  SET @LookbackWeeks = 0;
    IF @LookbackWeeks > 52 SET @LookbackWeeks = 52;      -- a year of history is plenty, and keeps the reads small

    DECLARE @Today       DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @MonthTo     DATE = EOMONTH(@MonthDate);
    DECLARE @WindowFrom  DATE = DATEADD(DAY, -(DATEDIFF(DAY, '19000101', @MonthDate) % 7), @MonthDate);     -- 1 Jan 1900 was a Monday
    DECLARE @WindowTo    DATE = DATEADD(DAY, 6 - (DATEDIFF(DAY, '19000101', @MonthTo) % 7), @MonthTo);
    DECLARE @HistoryFrom DATE = DATEADD(DAY, -7 * @LookbackWeeks, @WindowFrom);
    /* the days after the window a run can join (the cap, clamped 1..31 like the API): rows and leave are read
       that far, so the cap and the 6/5 hold across the join with the next month */
    DECLARE @Cap INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'RosterMaxConsecutiveWorkDays') AS INT), 7);
    IF @Cap < 1  SET @Cap = 1;
    IF @Cap > 31 SET @Cap = 31;
    DECLARE @HorizonTo   DATE = DATEADD(DAY, @Cap, @WindowTo);
    /* holiday cover goes to whoever worked the fewest holidays in the last 12 months; the history needs the
       holidays too (a holiday off is not a weekend rested), so the list starts at the earlier of the two */
    DECLARE @YearBefore  DATE = DATEADD(MONTH, -12, @WindowFrom);
    DECLARE @HolidayFrom DATE = CASE WHEN @HistoryFrom < @YearBefore THEN @HistoryFrom ELSE @YearBefore END;

    DECLARE @MonthStatus VARCHAR(30), @OpenRid INT;
    SELECT TOP 1 @MonthStatus = rm.[Status]
    FROM attendance.ROSTER_MONTH rm
    WHERE rm.BranchId = @BranchId AND rm.MonthDate = @MonthDate
    ORDER BY rm.RosterMonthId DESC;
    SELECT TOP 1 @OpenRid = ri.RequestInstanceId
    FROM workflow.ROSTER_APPROVAL ra
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
    WHERE ra.BranchId = @BranchId AND ra.MonthDate = @MonthDate
      AND ri.[Status] IN ('Draft', 'Pending', 'OnHold')
    ORDER BY ri.RequestInstanceId DESC;

    /* every day from the history start to the window end: whole weeks, Monday first */
    CREATE TABLE #cal (d DATE NOT NULL PRIMARY KEY);
    ;WITH weeks AS (
        SELECT @HistoryFrom AS w
        UNION ALL
        SELECT DATEADD(DAY, 7, w) FROM weeks WHERE DATEADD(DAY, 7, w) <= @WindowTo
    )
    INSERT INTO #cal (d)
    SELECT DATEADD(DAY, o.n, wk.w)
    FROM weeks wk
    CROSS JOIN (VALUES (0), (1), (2), (3), (4), (5), (6)) o (n)
    OPTION (MAXRECURSION 400);

    /* fn_EmployeeBranchOn only ever answers a branch from the employee's history or the employee record, so
       nobody else can belong to this branch on any day: this keeps the per-day calls below to the few who can */
    CREATE TABLE #cand (EmployeeId INT NOT NULL PRIMARY KEY, HireDate DATE NOT NULL, TerminationDate DATE NULL);
    INSERT INTO #cand (EmployeeId, HireDate, TerminationDate)
    SELECT e.EmployeeId, e.HireDate, e.TerminationDate
    FROM hr.EMPLOYEE e
    WHERE e.IsDeleted = 0
      AND e.IsExempt = 0                                                  -- script 124: never planned, never shown
      AND e.HireDate <= @WindowTo
      AND (e.TerminationDate IS NULL OR e.TerminationDate >= @WindowFrom)
      AND (e.BranchId = @BranchId
           OR EXISTS (SELECT 1 FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = e.EmployeeId AND h.BranchId = @BranchId));

    /* employed days and the branch of each; the staff are those in this branch on at least one window day */
    CREATE TABLE #sd (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, BranchId INT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    INSERT INTO #sd (EmployeeId, WorkDate, BranchId)
    SELECT c.EmployeeId, k.d, hr.fn_EmployeeBranchOn(c.EmployeeId, k.d)
    FROM #cand c
    JOIN #cal k ON k.d >= c.HireDate AND (c.TerminationDate IS NULL OR k.d <= c.TerminationDate);

    CREATE TABLE #staff (EmployeeId INT NOT NULL PRIMARY KEY);
    INSERT INTO #staff (EmployeeId)
    SELECT DISTINCT sd.EmployeeId
    FROM #sd sd
    WHERE sd.WorkDate BETWEEN @WindowFrom AND @WindowTo AND sd.BranchId = @BranchId;

    DELETE sd FROM #sd sd WHERE NOT EXISTS (SELECT 1 FROM #staff s WHERE s.EmployeeId = sd.EmployeeId);

    /* 1. Header */
    SELECT b.BranchId, b.Name AS BranchName, @MonthDate AS MonthDate, @WindowFrom AS WindowFrom, @WindowTo AS WindowTo,
           @HistoryFrom AS HistoryFrom, @Today AS Today, @MonthStatus AS MonthStatus, @OpenRid AS OpenRequestId
    FROM hr.BRANCH b
    WHERE b.BranchId = @BranchId;

    /* 2. Settings */
    SELECT st.SettingKey, st.SettingValue
    FROM core.SETTING st
    WHERE st.SettingKey LIKE 'Roster%'
    ORDER BY st.SettingKey;

    /* 3. Staff - off-rotation people included: they are shown, never planned */
    SELECT e.EmployeeId, e.FullName, e.PositionId, p.Title AS Position, e.HireDate, e.TerminationDate
    FROM #staff s
    JOIN hr.EMPLOYEE e ON e.EmployeeId = s.EmployeeId
    LEFT JOIN hr.[POSITION] p ON p.PositionId = e.PositionId
    ORDER BY e.FullName, e.EmployeeId;

    /* 4. StaffDays - every employed day of the staff, history and window, with the branch of that day */
    SELECT sd.EmployeeId, sd.WorkDate, sd.BranchId
    FROM #sd sd
    ORDER BY sd.EmployeeId, sd.WorkDate;

    /* 5. Rows - in EVERY branch: a week is counted whole even when part of it was worked elsewhere, and the
          branch was authorised above. History, window and the days after it up to the horizon. */
    SELECT sa.EmployeeId, sa.WorkDate, sa.ShiftId, sa.IsRestDay
    FROM attendance.SHIFT_ASSIGNMENT sa
    JOIN #staff s ON s.EmployeeId = sa.EmployeeId
    WHERE sa.WorkDate BETWEEN @HistoryFrom AND @HorizonTo
    ORDER BY sa.EmployeeId, sa.WorkDate;

    /* 6. Locks - target-month days the planner never changes, in any month state: paid, already judged by
          attendance, or before today in Beirut (the guard alone locks the past only in an approved month) */
    SELECT x.EmployeeId, x.WorkDate, x.Reason
    FROM (
        SELECT sd.EmployeeId, sd.WorkDate,
               CASE WHEN payroll.fn_IsPeriodPaid(sd.EmployeeId, sd.WorkDate) = 1 THEN 'Paid'
                    WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD ar
                                 WHERE ar.EmployeeId = sd.EmployeeId AND ar.WorkDate = sd.WorkDate) THEN 'Recorded'
                    WHEN sd.WorkDate < @Today THEN 'Past' END AS Reason
        FROM #sd sd
        WHERE sd.WorkDate BETWEEN @MonthDate AND @MonthTo) x
    WHERE x.Reason IS NOT NULL
    ORDER BY x.EmployeeId, x.WorkDate;

    /* 7. Holidays - of every branch, or of this one */
    SELECT h.HolidayDate, h.BranchId, h.IsPaid, h.Name
    FROM core.HOLIDAY h
    WHERE h.HolidayDate BETWEEN @HolidayFrom AND @WindowTo
      AND (h.BranchId IS NULL OR h.BranchId = @BranchId)
    ORDER BY h.HolidayDate, h.BranchId;

    /* 8. HolidaysWorked - working rows on those holidays in the 12 months before the window. Set-based on
          purpose: a calendar over a year plus the window would pass MAXRECURSION 400. A date that is both an
          all-branch and a branch holiday counts once. */
    SELECT sa.EmployeeId, COUNT(*) AS Days
    FROM attendance.SHIFT_ASSIGNMENT sa
    JOIN #staff s ON s.EmployeeId = sa.EmployeeId
    WHERE sa.WorkDate >= @YearBefore AND sa.WorkDate < @WindowFrom
      AND sa.IsRestDay = 0 AND sa.ShiftId IS NOT NULL
      AND EXISTS (SELECT 1 FROM core.HOLIDAY h
                  WHERE h.HolidayDate = sa.WorkDate AND (h.BranchId IS NULL OR h.BranchId = @BranchId))
    GROUP BY sa.EmployeeId
    ORDER BY sa.EmployeeId;

    /* 9. Leaves - approved, pending and on hold: a leave still waiting is never planned as a rest day either.
       102 (QA3, after 99's partial approval): an APPROVED leave covers FromDate..ApprovedToDate only - the days past
       it are ordinary days again; a leave still waiting keeps its requested range */
    SELECT lr.EmployeeId, lr.FromDate, x.ToDate, lr.HalfDay, ri.[Status] AS [Status], lt.IsPaid
    FROM workflow.LEAVE_REQUEST lr
    JOIN #staff s ON s.EmployeeId = lr.EmployeeId
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
    JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId = lr.LeaveTypeId
    CROSS APPLY (SELECT CASE WHEN ri.[Status] = 'Approved' THEN ISNULL(lr.ApprovedToDate, lr.ToDate) ELSE lr.ToDate END AS ToDate) x
    WHERE ri.[Status] IN ('Approved', 'Pending', 'OnHold')
      AND lr.FromDate <= @HorizonTo AND x.ToDate >= @HistoryFrom AND x.ToDate >= lr.FromDate
    ORDER BY lr.EmployeeId, lr.FromDate;

    /* 10. Shifts - all of them: history rows can name a shift that is no longer active */
    SELECT sh.ShiftId, sh.Name, sh.StartTime, sh.EndTime, sh.CrossesMidnight, sh.BreakMinutes, sh.IsActive
    FROM attendance.SHIFT sh
    ORDER BY sh.ShiftId;

    /* 11. Patterns */
    SELECT p.EmployeeId, p.DayOfWeek, p.ShiftId, p.IsRestDay
    FROM attendance.EMPLOYEE_SHIFT_PATTERN p
    JOIN #staff s ON s.EmployeeId = p.EmployeeId
    WHERE p.IsActive = 1
    ORDER BY p.EmployeeId, p.DayOfWeek;

    /* 12. Rhythm - AnchorWeekStart / AnchorWorkDays NULL: only the on-rotation flag is stored, no rhythm yet */
    SELECT r.EmployeeId, r.AnchorWeekStart, r.AnchorWorkDays, r.OnRotation
    FROM attendance.ROSTER_RHYTHM r
    JOIN #staff s ON s.EmployeeId = r.EmployeeId
    ORDER BY r.EmployeeId;

    /* 13. Cells - as stored; whether a day is still AUTO is decided against Rows */
    SELECT c.EmployeeId, c.WorkDate, c.AutoState, c.AutoShiftId, c.ReasonCode, c.IsPinned
    FROM attendance.ROSTER_CELL c
    JOIN #staff s ON s.EmployeeId = c.EmployeeId
    WHERE c.WorkDate BETWEEN @WindowFrom AND @WindowTo
    ORDER BY c.EmployeeId, c.WorkDate;

    /* 14. Staffing */
    SELECT sr.DayOfWeek, sr.ShiftId, sr.MinOnDuty, sr.TargetOnDuty
    FROM attendance.STAFFING_REQUIREMENT sr
    WHERE sr.BranchId = @BranchId AND sr.IsActive = 1
    ORDER BY ISNULL(sr.DayOfWeek, 0), ISNULL(sr.ShiftId, 0);

    /* 15. LastRun - the branch's latest save, whatever the month: the drawer opens on those parameters */
    SELECT TOP 1 ar.RunId, ar.MonthDate, ar.Mode, ar.ParamsJson, ar.CreatedAt
    FROM attendance.ROSTER_AUTO_RUN ar
    WHERE ar.BranchId = @BranchId
    ORDER BY ar.RunId DESC;

    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 11d. the leave year opens no entitlement for an exempt person (script 99's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE [hr].[usp_LeaveYear_Open]
    @Year          INT,
    @ActedByUserId INT = NULL,
    @EmployeeId    INT = NULL,               -- script 84: open ONE employee (a new hire, a test) instead of everybody still unopened
    @CarryOverMaxDays DECIMAL(6,2) = NULL    -- script 84 (D4): NULL = the LeaveCarryOverMaxDays setting (empty = no cap)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Now INT = YEAR(CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE));
    IF @Year <> @Now
    BEGIN
        DECLARE @m nvarchar(200) = CONCAT(N'Only the current year (', @Now,
            N') can be opened. Next January, open ', @Now + 1, N'.');
        RAISERROR(@m, 16, 1); RETURN 1;
    END

    DECLARE @Jan1   DATE    = DATEFROMPARTS(@Year, 1, 1);
    DECLARE @NextJ1 DATE    = DATEADD(YEAR, 1, @Jan1);
    DECLARE @Period CHAR(7) = CONVERT(CHAR(7), @Jan1, 23);
    DECLARE @PrevYr INT     = @Year - 1;
    DECLARE @PrevDec CHAR(7) = CONCAT(@PrevYr, '-12');
    DECLARE @Dec31  DATE    = DATEFROMPARTS(@PrevYr, 12, 31);
    DECLARE @Cap DECIMAL(6,2) = COALESCE(@CarryOverMaxDays,
                                         TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'LeaveCarryOverMaxDays'))), '') AS DECIMAL(6,2)));
    IF @Cap IS NOT NULL AND @Cap < 0 SET @Cap = 0;

    SELECT
        e.EmployeeId, e.FullName, e.HireDate,
        lt.LeaveTypeId, lt.Name AS LeaveTypeName, lt.CarryOver,
        svc.Years AS ServiceYears,
        CAST(CASE WHEN t.AnnualDays IS NULL THEN 0
                  WHEN e.HireDate >= @Jan1 THEN ROUND(t.AnnualDays * (13 - MONTH(e.HireDate)) / 12.0 * 2, 0) / 2
                  ELSE t.AnnualDays END AS DECIMAL(6,2)) AS GrantDays,
        CAST(CASE WHEN e.HireDate >= @Jan1 AND t.AnnualDays IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS Prorated,
        CAST(CASE WHEN t.AnnualDays IS NULL THEN 0 ELSE 1 END AS BIT) AS HasTier,
        ISNULL(prev.Remaining, 0) AS PrevRemaining,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER c
                               WHERE c.EmployeeId = e.EmployeeId AND c.LeaveTypeId = lt.LeaveTypeId AND c.MovementType = 'Adjustment'
                                 AND c.LeaveRequestId IS NULL
                                 AND (   (c.SourceType = 'LeaveYear' AND c.SourceRef = @Year)
                                      OR c.Note LIKE CONCAT(N'Year close ', @PrevYr, N'%')
                                      OR c.Note LIKE CONCAT(N'Unused ', @PrevYr, N' days expired%')))
                  THEN 1 ELSE 0 END AS BIT) AS Closed,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER c
                               WHERE c.EmployeeId = e.EmployeeId AND c.LeaveTypeId = lt.LeaveTypeId AND c.MovementType = 'CarryOver'
                                 AND c.LeaveRequestId IS NULL
                                 AND (   (c.SourceType = 'LeaveYear' AND c.SourceRef = @Year)
                                      OR c.Note = CONCAT(N'Carried over from ', @PrevYr, N'.')))
                  THEN 1 ELSE 0 END AS BIT) AS Carried
    INTO #grant
    FROM hr.EMPLOYEE e
    CROSS JOIN hr.LEAVE_TYPE lt
    /* QA3 LEV-12: whole years of service at 1 January: months = DATEDIFF(MONTH) less one when the day of the month is not reached */
    CROSS APPLY (SELECT CASE WHEN e.HireDate >= @Jan1 THEN 0
                             ELSE (DATEDIFF(MONTH, e.HireDate, @Jan1) - CASE WHEN DAY(e.HireDate) > DAY(@Jan1) THEN 1 ELSE 0 END) / 12 END AS Years) svc
    OUTER APPLY (
        SELECT TOP 1 a.AnnualDays
        FROM hr.LEAVE_ACCRUAL_TIER a
        WHERE a.LeaveTypeId = lt.LeaveTypeId AND a.MinServiceYears <= svc.Years
        ORDER BY a.MinServiceYears DESC
    ) t
    OUTER APPLY (
        SELECT SUM(l.Days) AS Remaining
        FROM hr.LEAVE_LEDGER l
        WHERE l.EmployeeId = e.EmployeeId AND l.LeaveTypeId = lt.LeaveTypeId
          AND l.PeriodYearMonth < @Period
    ) prev
    WHERE e.IsDeleted = 0
      AND e.IsExempt = 0                                                            -- script 124: no entitlement
      AND (@EmployeeId IS NULL OR e.EmployeeId = @EmployeeId)
      AND e.HireDate < @NextJ1
      AND (e.TerminationDate IS NULL OR e.TerminationDate >= @Jan1)
      AND lt.IsActive = 1                                                           -- QA3 LEV-13
      AND EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER a2 WHERE a2.LeaveTypeId = lt.LeaveTypeId)
      AND NOT EXISTS (SELECT 1 FROM hr.LEAVE_LEDGER l2
                      WHERE l2.EmployeeId = e.EmployeeId AND l2.LeaveTypeId = lt.LeaveTypeId
                        AND l2.PeriodYearMonth = @Period
                        AND l2.MovementType = 'Accrual'
                        AND l2.Note LIKE N'Annual entitlement%');

    BEGIN TRAN;

    /* the close of the old year, in the old year (LEV-1), once (LEV-9) */
    INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType,
                                 Days, EffectiveDate, Note, CreatedBy, SourceType, SourceRef)
    SELECT EmployeeId, LeaveTypeId, @PrevDec, 'Adjustment',
           -PrevRemaining, @Dec31,
           CASE WHEN CarryOver = 1 AND @Cap IS NOT NULL AND PrevRemaining > @Cap
                THEN CONCAT(N'Year close ', @PrevYr, N' ', NCHAR(8212), N' ', FORMAT(@Cap, '0.##'), N' moved to carry-over; ', FORMAT(PrevRemaining - @Cap, '0.##'), N' beyond the cap lapsed.')
                WHEN CarryOver = 1
                THEN CONCAT(N'Year close ', @PrevYr, N' ', NCHAR(8212), N' moved to carry-over.')
                ELSE CONCAT(N'Unused ', @PrevYr, N' days expired (no carry-over).') END,
           @ActedByUserId, 'LeaveYear', @Year
    FROM #grant WHERE PrevRemaining > 0 AND Closed = 0;

    /* the carry into the new year, once (LEV-9) */
    INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType,
                                 Days, EffectiveDate, Note, CreatedBy, SourceType, SourceRef)
    SELECT EmployeeId, LeaveTypeId, @Period, 'CarryOver',
           CASE WHEN @Cap IS NOT NULL AND PrevRemaining > @Cap THEN @Cap ELSE PrevRemaining END, @Jan1,
           CONCAT(N'Carried over from ', @PrevYr, N'.'), @ActedByUserId, 'LeaveYear', @Year
    FROM #grant WHERE PrevRemaining > 0 AND CarryOver = 1 AND (@Cap IS NULL OR @Cap > 0) AND Carried = 0 AND Closed = 0;

    /* the entitlement -- written even at 0 days: it is what says the year is opened for the employee */
    INSERT INTO hr.LEAVE_LEDGER (EmployeeId, LeaveTypeId, PeriodYearMonth, MovementType,
                                 Days, EffectiveDate, Note, CreatedBy, SourceType, SourceRef)
    SELECT EmployeeId, LeaveTypeId, @Period, 'Accrual',
           GrantDays, @Jan1,
           CASE WHEN HasTier = 0
                THEN CONCAT(N'Annual entitlement ', @Year, N': no tier for ', ServiceYears, N' whole year(s) of service.')
                WHEN Prorated = 1
                THEN CONCAT(N'Annual entitlement ', @Year, N' (prorated from ', FORMAT(HireDate, 'MMM yyyy'), N').')
                ELSE CONCAT(N'Annual entitlement ', @Year, N'.') END,
           @ActedByUserId, 'LeaveYear', @Year
    FROM #grant;

    COMMIT;

    SELECT LeaveTypeName,
           COUNT(*)                                          AS EmployeesOpened,
           SUM(GrantDays)                                    AS DaysGranted,
           SUM(CASE WHEN Prorated = 1 THEN 1 ELSE 0 END)     AS ProratedEmployees,
           SUM(CASE WHEN CarryOver = 1 AND PrevRemaining > 0 AND Closed = 0
                    THEN CASE WHEN @Cap IS NOT NULL AND PrevRemaining > @Cap THEN @Cap ELSE PrevRemaining END ELSE 0 END) AS DaysCarriedOver,
           SUM(CASE WHEN Closed = 1 OR PrevRemaining <= 0 THEN 0
                    WHEN CarryOver = 0 THEN PrevRemaining
                    WHEN @Cap IS NOT NULL AND PrevRemaining > @Cap THEN PrevRemaining - @Cap
                    ELSE 0 END)                              AS DaysExpired
    FROM #grant
    GROUP BY LeaveTypeName ORDER BY LeaveTypeName;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 11e. the leave balance report leaves an exempt person out (script 99's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE report.usp_Report_LeaveBalance
    @AsOfYearMonth CHAR(7),            -- include all periods up to and incl. this one
    @EmployeeId    INT = NULL,
    @BranchId      INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        'Leave Balance Report' AS ReportTitle,
        @AsOfYearMonth         AS AsOfPeriod,
        CASE WHEN @BranchId IS NULL THEN 'All branches'
             ELSE (SELECT Name FROM hr.BRANCH WHERE BranchId = @BranchId) END AS BranchName,
        SYSUTCDATETIME()       AS GeneratedUtc;

    ;WITH bal AS (
        SELECT EmployeeId, LeaveTypeId,
               SUM(Accrued)     AS Accrued,
               SUM(CarriedOver) AS CarriedOver,
               SUM(Used)        AS Used,
               SUM(Adjusted)    AS Adjusted,
               SUM(Remaining)   AS Remaining
        FROM hr.vw_LEAVE_BALANCE
        WHERE PeriodYearMonth <= @AsOfYearMonth
        GROUP BY EmployeeId, LeaveTypeId
    )
    SELECT
        e.EmployeeId, e.FullName,
        b.Name  AS BranchName,
        lt.Name AS LeaveType,
        lt.IsPaid,
        ISNULL(bal.Accrued, 0)     AS Accrued,
        ISNULL(bal.CarriedOver, 0) AS CarriedOver,
        ISNULL(bal.Used, 0)        AS Used,
        ISNULL(bal.Adjusted, 0)    AS Adjusted,
        ISNULL(bal.Remaining, 0)   AS Remaining
    FROM hr.EMPLOYEE e
    JOIN hr.BRANCH b       ON b.BranchId = e.BranchId
    CROSS JOIN hr.LEAVE_TYPE lt
    LEFT JOIN bal          ON bal.EmployeeId = e.EmployeeId AND bal.LeaveTypeId = lt.LeaveTypeId
    WHERE e.IsDeleted = 0
      AND e.IsExempt = 0                                                  -- script 124
      AND (@EmployeeId IS NULL OR e.EmployeeId = @EmployeeId)
      AND (@BranchId  IS NULL OR e.BranchId  = @BranchId)
      -- skip irrelevant type/emp combos: a type with movements, or one the year opening grants by tenure. Production
      -- dropped LEAVE_TYPE.AccrualPerMonth with the monthly accrual (D7); the stale copy still read it (Msg 207).
      AND (bal.Remaining IS NOT NULL OR EXISTS (SELECT 1 FROM hr.LEAVE_ACCRUAL_TIER a WHERE a.LeaveTypeId = lt.LeaveTypeId))
    ORDER BY b.Name, e.FullName, lt.Name;
END;
GO

/* ---------------------------------------------------------------- 11f. Daily attendance (and the Today board built on it) leaves an exempt person out (script 87's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_GetByDateRange
    @FromDate DATE, @ToDate DATE, @EmployeeId INT = NULL, @BranchId INT = NULL,
    @CallerUserId INT = NULL      -- script 87 (BUG-04): the signed-in user; without EMP_VIEW_ALL they see their own rows and the branches they manage
AS BEGIN SET NOCOUNT ON;
    /* script 87 (BUG-04): what this caller may see. NULL caller = the system itself (jobs, other procedures): everything. */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    SELECT a.AttendanceId, a.EmployeeId, e.FullName, a.WorkDate,
           a.FirstInUtc, a.LastOutUtc, a.PunchPairs,
           a.WorkedMinutes, a.StandardMinutes, a.DayFraction, a.IsFullDay,
           a.LateMinutes, a.OvertimeMinutes, a.ShortfallMinutes,
           a.ExitActualMinutes, a.ExitApprovedMinutes, a.ExitVarianceMinutes,
           a.ExitLeaveMinutes, a.ExitVarianceDisposition,
           a.[Status], a.[Source], a.IsManual, a.HasAnomaly,
           a.BranchId, b.Name AS BranchName, a.HrNote,
           a.LateDeductMinutes, a.EarlyExitMinutes, a.CoveredMinutes, a.EarlyDeductMinutes,
           UndecidedAnomalies = (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId AND an.Decision IS NULL)
    FROM attendance.ATTENDANCE_RECORD a
    JOIN hr.EMPLOYEE e    ON e.EmployeeId = a.EmployeeId AND e.IsExempt = 0     -- script 124: a paid day of his stays stored, unshown
    LEFT JOIN hr.BRANCH b ON b.BranchId = a.BranchId
    WHERE a.WorkDate BETWEEN @FromDate AND @ToDate
      AND (@EmployeeId IS NULL OR a.EmployeeId = @EmployeeId)
      AND (@BranchId  IS NULL OR a.BranchId  = @BranchId)
      AND (@SeesAll = 1 OR a.EmployeeId = @CallerEmp OR EXISTS (SELECT 1 FROM hr.BRANCH mb WHERE mb.ManagerEmployeeId = @CallerEmp AND mb.BranchId = ISNULL(a.BranchId, e.BranchId)))   -- the record's branch: the employee's branch of THAT day
    ORDER BY a.WorkDate, e.FullName; END;
GO

/* ---------------------------------------------------------------- 11g. worked without roster (Anomalies page) leaves an exempt person out (script 87's body; the change is marked 'script 124') */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_GetWorkedWithoutRoster
    @FromDate DATE, @ToDate DATE, @BranchId INT = NULL,
    @CallerUserId INT = NULL      -- script 87 (BUG-04): the signed-in user; without EMP_VIEW_ALL they see their own rows and the branches they manage
AS
BEGIN
    SET NOCOUNT ON;
    /* script 87 (BUG-04): what this caller may see. NULL caller = the system itself (jobs, other procedures): everything. */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    ;WITH p AS (
        SELECT r.EmployeeId, attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc) AS WorkDate, r.PunchTimeUtc
        FROM attendance.RAW_DEVICE_LOG r
        WHERE r.EmployeeId IS NOT NULL
          AND r.PunchTimeUtc >= CAST(@FromDate AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @ToDate) AS DATETIME2)
    ), d AS (
        SELECT p.EmployeeId, p.WorkDate, MIN(p.PunchTimeUtc) AS FirstPunch, MAX(p.PunchTimeUtc) AS LastPunch, COUNT(*) AS PunchCount
        FROM p WHERE p.WorkDate BETWEEN @FromDate AND @ToDate
        GROUP BY p.EmployeeId, p.WorkDate
    )
    SELECT d.EmployeeId, e.FullName AS EmployeeName, x.BranchId, b.Name AS BranchName, d.WorkDate,
           d.FirstPunch, d.LastPunch, d.PunchCount,
           DATEDIFF(MINUTE, d.FirstPunch, d.LastPunch) AS WorkedMinutes
    FROM d
    JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId AND e.IsDeleted = 0 AND e.IsExempt = 0     -- script 124
    CROSS APPLY (SELECT hr.fn_EmployeeBranchOn(d.EmployeeId, d.WorkDate) AS BranchId) x
    JOIN hr.BRANCH b ON b.BranchId = x.BranchId
    WHERE (@BranchId IS NULL OR x.BranchId = @BranchId)
      AND (@SeesAll = 1 OR d.EmployeeId = @CallerEmp OR EXISTS (SELECT 1 FROM hr.BRANCH mb WHERE mb.ManagerEmployeeId = @CallerEmp AND mb.BranchId = x.BranchId))
      AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                  WHERE rm.BranchId = x.BranchId AND rm.MonthDate = DATEFROMPARTS(YEAR(d.WorkDate), MONTH(d.WorkDate), 1) AND rm.[Status] = 'Approved')
      AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = d.EmployeeId AND sa.WorkDate = d.WorkDate)
      AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate)
    ORDER BY d.WorkDate DESC, e.FullName;
END;
GO

/* ==================================== 12. the procedures of the setting ==================================== */
/* Who is set to "No salary, attendance or roster": the API leaves them out of the procedures it does not redefine
   (the stale unnumbered monthly summaries and reports, production's raw punch list, other scripts' markers). */
CREATE OR ALTER PROCEDURE hr.usp_Employee_GetExemptIds
AS
BEGIN
    SET NOCOUNT ON;
    /* script 124 */
    SELECT e.EmployeeId FROM hr.EMPLOYEE e WHERE e.IsExempt = 1 ORDER BY e.EmployeeId;
END;
GO

/* The device PINs enrolled for the exempt people: a punch on one of them that reached no employee is still theirs, so
   the API leaves it out of production's raw punch list too (the unresolved punches of Daily attendance's Punches view). */
CREATE OR ALTER PROCEDURE hr.usp_Employee_GetExemptPins
AS
BEGIN
    SET NOCOUNT ON;
    /* script 124 */
    SELECT ed.DeviceId, ed.EnrollPin
    FROM attendance.EMPLOYEE_DEVICE ed
    JOIN hr.EMPLOYEE e ON e.EmployeeId = ed.EmployeeId AND e.IsExempt = 1
    ORDER BY ed.DeviceId, ed.EnrollPin;
END;
GO

/* Every change of the setting for one employee, newest first: who, when, on or off, the note, what was removed. */
CREATE OR ALTER PROCEDURE hr.usp_Employee_GetExemptHistory
    @EmployeeId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 124 */
    SELECT l.ExemptLogId, l.EmployeeId, l.IsExempt, l.ChangedAtUtc, l.ChangedByUserId,
           COALESCE(ce.FullName, u.Username) AS ChangedByName,
           l.Note, l.RosterDaysRemoved, l.AttendanceDaysRemoved, l.RequestsClosed, l.PayslipsRemoved
    FROM hr.EMPLOYEE_EXEMPT_LOG l
    LEFT JOIN security.[USER] u ON u.UserId = l.ChangedByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = l.ChangedByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) ce
    WHERE l.EmployeeId = @EmployeeId
    ORDER BY l.ExemptLogId DESC;
END;
GO

/* THE SUPPLEMENTAL RUN pays whoever has an unpaid adjustment for its period. Its generator,
   payroll.usp_PayrollRun_GenerateSupplemental, is production's own (no numbered script defines it, the stand-in
   database has an approximation), so it is NOT redefined here (trap 13). Instead the API calls this right after it,
   in the same transaction: the payslips of people set to "No salary, attendance or roster" are taken out of the run
   (their lines and inputs go with them; an adjustment is not paid, it stays for later). A run that is no longer Draft
   or Review is left as it is. usp_PayrollRun_Approve refuses a run that still holds such a payslip.
   One row, as the generators answer: PayrollRunId, PayslipCount, PayslipsWithWarnings (counted as script 117 counts
   them), and PayslipsRemoved. */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_DropExemptPayslips
    @PayrollRunId  INT,
    @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    /* script 124 */
    DECLARE @Status VARCHAR(12) = (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId);
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.', 16, 1); RETURN 1; END

    DECLARE @Removed INT = 0;
    IF @Status IN ('Draft', 'Review')
    BEGIN
        DECLARE @slips TABLE (PayslipId INT NOT NULL PRIMARY KEY);
        BEGIN TRAN;
        INSERT INTO @slips (PayslipId)
        SELECT ps.PayslipId
        FROM payroll.PAYSLIP ps WITH (UPDLOCK, HOLDLOCK)
        JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId AND e.IsExempt = 1
        WHERE ps.PayrollRunId = @PayrollRunId;
        IF EXISTS (SELECT 1 FROM @slips)
        BEGIN
            UPDATE adj SET AppliedToPayslipId = NULL
            FROM payroll.PAYROLL_ADJUSTMENT adj JOIN @slips s ON s.PayslipId = adj.AppliedToPayslipId;
            DELETE ps FROM payroll.PAYSLIP ps JOIN @slips s ON s.PayslipId = ps.PayslipId;     -- lines and inputs cascade
            SET @Removed = @@ROWCOUNT;
            INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId, [Action], ActedByUserId, Detail)
            VALUES (@PayrollRunId, 'Generated', @ActedByUserId,
                    CONCAT(@Removed, N' payslip(s) left out: set to "No salary, attendance or roster"'));
        END
        COMMIT TRAN;
    END

    SELECT @PayrollRunId AS PayrollRunId,
           (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId) AS PayslipCount,
           (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId AND Notes IS NOT NULL AND Notes <> N'') AS PayslipsWithWarnings,
           @Removed AS PayslipsRemoved;
    RETURN 0;
END;
GO

/* Turns the setting on or off, logs it, and - turning it ON - removes in the same transaction what is not paid yet:
   roster rows and auto-roster cells, EVERY attendance day of an unpaid period with its anomalies and punch pairs, the
   correction requests on those days (pending or closed: the day they are about is gone), the person's open "wrong day"
   reports of unpaid periods (closed, with a note), the exit-permission leave posted for the days removed, and the
   person's payslip in a Draft or Review run (a primary run then reads out of date: Approve refuses it until it is
   regenerated). Raw punches are kept, marked processed. A paid period is never touched. Turning it OFF restores
   nothing. Setting the value it already has changes nothing and logs nothing (Changed = 0).
   It takes the punch processor's lock (usp_Attendance_ProcessRawLogs) for its transaction, so an hourly or nightly run
   cannot write a day for the person between the clean-up and the commit; a run in progress is waited for (15 s).
   WHO: EMP_EXEMPT_SET, read from the role tables now; the roles Owner and Admin always may. NULL caller = the system.
   One result row: what was done. */
CREATE OR ALTER PROCEDURE hr.usp_Employee_SetExempt
    @EmployeeId   INT,
    @IsExempt     BIT,
    @CallerUserId INT = NULL,
    @Note         NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    /* script 124 */
    IF @EmployeeId IS NULL OR @IsExempt IS NULL
    BEGIN RAISERROR('Choose the employee and whether the setting is on or off.', 16, 1); RETURN 1; END

    IF @CallerUserId IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM security.USER_ROLE ur
        JOIN security.[ROLE] r ON r.RoleId = ur.RoleId
        WHERE ur.UserId = @CallerUserId
          AND (r.Name IN (N'Owner', N'Admin')
               OR EXISTS (SELECT 1 FROM security.ROLE_PERMISSION rp
                          JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                          WHERE rp.RoleId = r.RoleId AND p.Code = 'EMP_EXEMPT_SET')))
    BEGIN RAISERROR('You do not have the permission to change "No salary, attendance or roster".', 16, 1); RETURN 1; END

    SET @Note = NULLIF(LTRIM(RTRIM(@Note)), N'');
    DECLARE @Name NVARCHAR(150), @Was BIT, @lock INT;
    DECLARE @Roster INT = 0, @Days INT = 0, @Requests INT = 0, @Payslips INT = 0, @Runs INT = 0, @Punches INT = 0;

    IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId)
    BEGIN RAISERROR('Employee not found.', 16, 1); RETURN 1; END

    BEGIN TRAN;
    /* the punch processor's lock first (the hourly run holds it while it derives days), then the employee row */
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN
        ROLLBACK TRAN;
        RAISERROR('Punches are being processed right now. Try again in a minute.', 16, 1);
        RETURN 1;
    END
    SELECT @Name = FullName, @Was = IsExempt FROM hr.EMPLOYEE WITH (UPDLOCK, HOLDLOCK) WHERE EmployeeId = @EmployeeId;

    IF @Was = @IsExempt
    BEGIN
        COMMIT;
        SELECT @EmployeeId AS EmployeeId, @IsExempt AS IsExempt, CAST(0 AS BIT) AS Changed,
               0 AS RosterDaysRemoved, 0 AS AttendanceDaysRemoved, 0 AS RequestsClosed, 0 AS PayslipsRemoved,
               0 AS RunsOutOfDate, 0 AS PunchesSetAside;
        RETURN 0;
    END

    UPDATE hr.EMPLOYEE SET IsExempt = @IsExempt, ModifiedAt = SYSUTCDATETIME(), ModifiedBy = @CallerUserId
    WHERE EmployeeId = @EmployeeId;

    IF @IsExempt = 1
    BEGIN
        /* the roster month headers the removal would mark "changed since approval" (the roster trigger stamps them):
           put back afterwards - the person simply has no roster, the branch's roster did not change */
        DECLARE @months TABLE (RosterMonthId INT NOT NULL PRIMARY KEY, LastChangedUtc DATETIME2 NULL);
        INSERT INTO @months (RosterMonthId, LastChangedUtc)
        SELECT rm.RosterMonthId, rm.LastChangedUtc
        FROM attendance.ROSTER_MONTH rm
        WHERE EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                      WHERE sa.EmployeeId = @EmployeeId
                        AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1)
                        AND rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate));

        /* every attendance day of an unpaid period */
        DECLARE @dayRows TABLE (AttendanceId BIGINT NOT NULL PRIMARY KEY, WorkDate DATE NOT NULL);
        INSERT INTO @dayRows (AttendanceId, WorkDate)
        SELECT a.AttendanceId, a.WorkDate
        FROM attendance.ATTENDANCE_RECORD a
        WHERE a.EmployeeId = @EmployeeId AND payroll.fn_IsPeriodPaid(a.EmployeeId, a.WorkDate) = 0;

        /* the correction requests on those days go first (they point at the day): a pending one can no longer be
           approved - the person has no attendance - and a closed one is the history of a day that is gone. Counted.
           A "wrong day" report answered by one of them no longer points at it (there is no foreign key to say so). */
        DECLARE @corr TABLE (CorrectionId INT NOT NULL PRIMARY KEY);
        INSERT INTO @corr (CorrectionId)
        SELECT c.CorrectionId FROM attendance.ATTENDANCE_CORRECTION c JOIN @dayRows d ON d.AttendanceId = c.AttendanceId;
        UPDATE r SET CorrectionId = NULL
        FROM attendance.DAY_REPORT r JOIN @corr x ON x.CorrectionId = r.CorrectionId;
        DELETE c FROM attendance.ATTENDANCE_CORRECTION c JOIN @corr x ON x.CorrectionId = c.CorrectionId;
        SET @Requests = @@ROWCOUNT;
        /* the person's open "wrong day" reports of unpaid periods are answered (nothing is left to correct) */
        UPDATE attendance.DAY_REPORT
        SET [Status] = 'Rejected', DecidedByUserId = @CallerUserId, DecidedAtUtc = SYSUTCDATETIME(),
            DecisionNote = N'Closed: the employee is set to "No salary, attendance or roster".'
        WHERE EmployeeId = @EmployeeId AND [Status] = 'Open' AND payroll.fn_IsPeriodPaid(EmployeeId, WorkDate) = 0;
        SET @Requests += @@ROWCOUNT;

        DELETE a FROM attendance.ATTENDANCE_RECORD a JOIN @dayRows d ON d.AttendanceId = a.AttendanceId;   -- anomalies and pairs cascade
        SET @Days = @@ROWCOUNT;
        DELETE an FROM attendance.ATTENDANCE_ANOMALY an
        WHERE an.EmployeeId = @EmployeeId AND payroll.fn_IsPeriodPaid(an.EmployeeId, an.WorkDate) = 0
          AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.AttendanceId = an.AttendanceId);

        /* the exit-permission leave posted for a removed day goes with it (as for a day outside the employment) */
        DECLARE @D DATE;
        DECLARE day_cur CURSOR LOCAL FAST_FORWARD FOR SELECT WorkDate FROM @dayRows ORDER BY WorkDate;
        OPEN day_cur; FETCH NEXT FROM day_cur INTO @D;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @D;
            FETCH NEXT FROM day_cur INTO @D;
        END
        CLOSE day_cur; DEALLOCATE day_cur;

        /* roster rows of unpaid periods (a row a stored day still points at - a paid one - stays) and the auto-roster's cells */
        DELETE sa FROM attendance.SHIFT_ASSIGNMENT sa
        WHERE sa.EmployeeId = @EmployeeId AND payroll.fn_IsPeriodPaid(sa.EmployeeId, sa.WorkDate) = 0
          AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.ShiftAssignmentId = sa.ShiftAssignmentId);
        SET @Roster = @@ROWCOUNT;
        DELETE c FROM attendance.ROSTER_CELL c
        WHERE c.EmployeeId = @EmployeeId AND payroll.fn_IsPeriodPaid(c.EmployeeId, c.WorkDate) = 0
          AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = c.EmployeeId AND sa.WorkDate = c.WorkDate);
        UPDATE rm SET LastChangedUtc = m.LastChangedUtc
        FROM attendance.ROSTER_MONTH rm JOIN @months m ON m.RosterMonthId = rm.RosterMonthId
        WHERE ISNULL(rm.LastChangedUtc, '19000101') <> ISNULL(m.LastChangedUtc, '19000101');

        /* the punches stay for audit, processed: they will never make a day */
        UPDATE attendance.RAW_DEVICE_LOG SET IsProcessed = 1 WHERE EmployeeId = @EmployeeId AND IsProcessed = 0;
        SET @Punches = @@ROWCOUNT;

        /* the payslip of an open run (lines and inputs cascade); a primary run reads out of date until it is regenerated */
        DECLARE @slips TABLE (PayslipId INT NOT NULL PRIMARY KEY, PayrollRunId INT NOT NULL);
        INSERT INTO @slips (PayslipId, PayrollRunId)
        SELECT ps.PayslipId, ps.PayrollRunId
        FROM payroll.PAYSLIP ps
        JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = ps.PayrollRunId
        WHERE ps.EmployeeId = @EmployeeId AND r.[Status] IN ('Draft', 'Review');
        UPDATE adj SET AppliedToPayslipId = NULL
        FROM payroll.PAYROLL_ADJUSTMENT adj JOIN @slips s ON s.PayslipId = adj.AppliedToPayslipId;
        DELETE ps FROM payroll.PAYSLIP ps JOIN @slips s ON s.PayslipId = ps.PayslipId;
        SET @Payslips = @@ROWCOUNT;
        UPDATE r SET InputsFingerprint = NULL
        FROM payroll.PAYROLL_RUN r
        WHERE r.PayrollRunId IN (SELECT PayrollRunId FROM @slips);
        SET @Runs = @@ROWCOUNT;
    END

    INSERT INTO hr.EMPLOYEE_EXEMPT_LOG (EmployeeId, IsExempt, ChangedByUserId, Note, RosterDaysRemoved, AttendanceDaysRemoved,
                                        RequestsClosed, PayslipsRemoved)
    VALUES (@EmployeeId, @IsExempt, @CallerUserId, @Note, @Roster, @Days, @Requests, @Payslips);
    COMMIT;

    SELECT @EmployeeId AS EmployeeId, @IsExempt AS IsExempt, CAST(1 AS BIT) AS Changed,
           @Roster AS RosterDaysRemoved, @Days AS AttendanceDaysRemoved, @Requests AS RequestsClosed, @Payslips AS PayslipsRemoved,
           @Runs AS RunsOutOfDate, @Punches AS PunchesSetAside;
    RETURN 0;
END;
GO

/* script 126 (numbered after this one) edits the live text of hr.usp_Employee_SetExempt and payroll.usp_PayrollRun_Create,
   which this script has just installed again from its own copy: on a database that already has 126 (this script applied
   again, a repair), its edits are made again here, so the Owner and Admin keep passing them and check-scripts does not
   show 126 missing (MOKACO_HANDOFF.md §11 trap 38). Before 126 there is nothing to do. */
IF OBJECT_ID('security.usp_FullAccess_Align') IS NOT NULL EXEC security.usp_FullAccess_Align;
GO

/* ==================================== 13. OWNER CHECK ==================================== */
/* who holds it as the roles grant it: since script 126 the Owner and Admin hold every code with no ticked row (its view
   security.vw_RolePermissionEffective); before it, the ticked rows */
DECLARE @roles NVARCHAR(400), @rolesSql NVARCHAR(MAX) = CONCAT(
    N'SELECT @r = STRING_AGG(r.Name, N'', '') WITHIN GROUP (ORDER BY r.Name) FROM security.[ROLE] r WHERE EXISTS (SELECT 1 FROM ',
    IIF(OBJECT_ID('security.vw_RolePermissionEffective') IS NOT NULL, N'security.vw_RolePermissionEffective', N'security.ROLE_PERMISSION'),
    N' rp JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId WHERE rp.RoleId = r.RoleId AND p.Code = ''EMP_EXEMPT_SET'')');
EXEC sp_executesql @rolesSql, N'@r NVARCHAR(400) OUTPUT', @r = @roles OUTPUT;
DECLARE @people NVARCHAR(MAX) = (SELECT STRING_AGG(e.FullName, N', ') WITHIN GROUP (ORDER BY e.FullName) FROM hr.EMPLOYEE e WHERE e.IsExempt = 1);
PRINT CONCAT('OWNER CHECK (124): "No salary, attendance or roster" can be changed by: ', ISNULL(@roles, N'(no role)'),
             '. Set on: ', ISNULL(@people, N'nobody yet'), '. Turn it on from the employee''s page (HR > Employees > the person).');
PRINT '124_owner_exemption.sql: "No salary, attendance or roster" is in place.';
GO

SET NOEXEC OFF;
GO
