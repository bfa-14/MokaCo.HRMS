/* ============================================================================
   125_roster_rebuild_from_attendance.sql - REBUILD A PAST MONTH'S ROSTER FROM ATTENDANCE (29 Nov 2026).

   THE OWNER'S REQUEST: "The roster for this month was not correct because it was the opening month of the business,
   so I want the roster to be edited according to the attendance in this month." November 2026 is the opening month:
   no branch's roster month is approved and no payroll run exists for it. The tool works for any month that has
   started (the days from the 1st to yesterday, Beirut), approved or not.

   WHAT EACH EMPLOYEE-DAY BECOMES (the people employed that day in that branch, branch of the day =
   hr.fn_EmployeeBranchOn; removed employees are left out):
     2 or more punches       a WORKING row on the branch's shift whose start (its hours in force that day,
                             attendance.fn_ShiftHoursOn) is nearest the first punch. A rest day that was worked, a
                             day with no row and a worked public holiday become working days the same way.
     exactly 1 punch         the same suggestion, listed for a person to confirm or change (another shift, or a rest
                             day). A choice made by an earlier rebuild is kept while the day still has the same punch.
     no punch                a REST DAY (in the opening month: no absence, no deduction).
     left alone              days in a paid period, days with a manual attendance record, pinned days (auto-roster
                             "keep when regenerating"), days somebody decided by hand ("not on roster": dismissed as
                             not work, or added on a shift / as a rest day), public holidays without punches (no row,
                             as the generators do), days outside the employment.
     approved leave          a full-day leave (and a half-day leave without punches) keeps or gets a WORKING row
                             (rule D5): its own working shift, else the shift the person worked most that month, else
                             the branch's first shift. A half-day leave with punches is a working day on its shift.
   Which punches make a day: every punch of the device for the person (repeats inside PunchDebounceMinutes count
   once). The small hours belong to the day before when that day's shift (as rebuilt) runs past midnight and the
   punch is within OvernightAttributionHours of its end and nearer that end than any shift start of the morning -
   the rule attendance.fn_AttributedWorkDate applies once the roster is saved. The records' own work dates are NOT
   reused: they were attributed with the roster being corrected, so a night worked against a day shift is split.
   The branch's shifts: its staffing requirements (STAFFING_REQUIREMENT), else the shifts rostered in it (this month
   and the two before), else the shifts its staff worked (ATTENDANCE_RECORD.RelatedShiftId), else every active shift.

   NEW OBJECTS
     permission ROSTER_REBUILD    "Rebuild a month's roster from attendance" (card Attendance), granted once, on
                                  creation, to Owner and Admin. Owner and Admin may always (the procedures also let
                                  them through by role).
     attendance.ROSTER_REBUILD          one row per commit: month, branch (NULL = every branch the caller sees), who,
                                        when, the plan's fingerprint, days changed, the choices, the excuse option,
                                        and what the finish did. Never deleted.
     attendance.ROSTER_REBUILD_BRANCH   per commit and branch: the month's state before, whether this commit
                                        approved it, days changed. Append-only.
     attendance.ROSTER_REBUILD_DAY      every day the commit changed (and every one-punch day confirmed): before,
                                        after, reason, punches, chosen by a person or not, who, when. Append-only:
                                        triggers refuse UPDATE and DELETE (as attendance.SHIFT_CHANGE, trap 29).
     attendance.fn_RosterRebuild_May (@CallerUserId)           ROSTER_REBUILD, or the Owner / Admin role. NULL = system.
     attendance.fn_RosterRebuild_BranchShifts (@BranchId, @MonthDate)   the branch's shifts (the order above).
     attendance.fn_RosterRebuild_Plan (@MonthDate, @BranchId, @CallerUserId)   one row per employee-day: the row now,
                                        the punches, the row proposed, the reason, and the plan's fingerprint
                                        (PlanHash, SHA-256 of all its rows). Read-only; the one definition.
     attendance.usp_RosterRebuild_Check    the refusals both calls share (month, permission, branch scope).
     attendance.usp_RosterRebuild_Preview  @MonthDate, @BranchId, @CallerUserId -> 5 result sets: the summary (with
                                        PlanHash), the branches, the employees, the days, the branches' shifts.
     attendance.usp_RosterRebuild_Commit   @MonthDate, @BranchId, @PlanHash, @ChoicesJson, @ExcuseLateEarly,
                                        @CallerUserId -> one transaction: refuses while a roster request of a
                                        branch-month is open ("withdraw it") or when the plan moved since the preview
                                        (PlanHash); writes attendance.SHIFT_ASSIGNMENT directly (the paid-day and
                                        branch-scope checks kept; the open-request and approved-past locks of
                                        usp_Roster_AssertEditable are the ones this owner action skips); logs every
                                        day; files the decision of a "not on roster" day it adds (as the Roster page
                                        does); APPROVES the branch-month.
     attendance.usp_RosterRebuild_Finish   @RebuildId, @CallerUserId -> derives the months again
                                        (attendance.usp_Roster_RederiveMonth) and, when asked, excuses every late
                                        arrival and early departure of the month (attendance.usp_Anomaly_DecideAll;
                                        missing punches are not excused: they are counted). Re-runnable.

   HOW THE MONTH IS APPROVED, AND WHY THIS WAY. Without a workflow request: ROSTER_MONTH.Status = 'Approved',
   ApprovedAt = the commit's moment (never earlier than the last row it wrote), RequestInstanceId = NULL. The commit
   and its branch rows say who approved and when. A request was not used because a request needs an employee to be
   filed against and the owner's and the admin's logins usually have none (the roster banner says so), and a request
   approved with every step skipped would read as "approved automatically" in the requests hub. What already reads a
   month approved without a request keeps working: the day rule, the payroll short-day rule, the gaps, "not on
   roster" days and the nightly re-derive read ROSTER_MONTH.Status / ApprovedAt only; a reversal of an older roster
   request touches the month only while the month points at that request (it no longer does), so the owner's approval
   stands. TWO READS ARE CHANGED for one case - a month that already had an approved request before the rebuild:
   attendance.usp_RosterMonth_Get (the banner) and workflow.usp_RosterApproval_Create (submitting again) measured
   "changed since approval" against the latest approved REQUEST only, and would have said the rebuilt month changed
   after its approval. They now take the later of that request and the month's own approval while the month is
   Approved (both are script 102's bodies with that one change, marked "script 125"). A later change to the roster
   still marks the month "changed since approval" and lets it be submitted again; Reopen and reversals are untouched.

   The deploy guard (Scripts.Required): attendance.usp_RosterRebuild_Finish, the LAST object this script creates.
   The exemption of script 124 (hr.EMPLOYEE.IsExempt) is a one-line addition in fn_RosterRebuild_Plan, marked there.

   Needs 96 (ROSTER_CELL), 102, 108 (fn_UnrosteredDays), 117 (fn_ShiftHoursOn). Idempotent.
   Apply: sqlcmd -C -I -b -d <database> -i docs/125_roster_rebuild_from_attendance.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('attendance.ROSTER_CELL') IS NULL OR OBJECT_ID('attendance.fn_UnrosteredDays') IS NULL
   OR OBJECT_ID('attendance.UNROSTERED_DAY_DECISION') IS NULL OR OBJECT_ID('attendance.fn_ShiftHoursOn') IS NULL
   OR OBJECT_ID('attendance.usp_Roster_RederiveMonth') IS NULL OR OBJECT_ID('attendance.usp_Anomaly_DecideAll') IS NULL
   OR OBJECT_ID('hr.fn_CallerScope') IS NULL OR OBJECT_ID('payroll.fn_IsPeriodPaid') IS NULL
BEGIN
    RAISERROR('125_roster_rebuild_from_attendance.sql: an earlier numbered script is missing here (96, 102, 108 or 117). Apply them first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* PRODUCTION HOLDS OBJECTS THE REPOSITORY NEVER HAD. An object that already carries one of this script's names must be
   this script's own (a table with a column of ours, a module whose text says "script 125"); the two script-102
   procedures it changes must still be script 102's (or already this script's), with the parameters it knows. Anything
   else stops the script here, naming it, with nothing applied. */
DECLARE @foreign NVARCHAR(MAX) = NULL;
DECLARE @own TABLE (Name NVARCHAR(128) NOT NULL, OwnColumn NVARCHAR(128) NULL);
INSERT INTO @own (Name, OwnColumn) VALUES
    (N'attendance.ROSTER_REBUILD', N'ExcuseLateEarly'),
    (N'attendance.ROSTER_REBUILD_BRANCH', N'StatusBefore'),
    (N'attendance.ROSTER_REBUILD_DAY', N'ChosenByUser'),
    (N'attendance.tr_ROSTER_REBUILD_KeepForever', NULL),
    (N'attendance.tr_ROSTER_REBUILD_BRANCH_KeepForever', NULL),
    (N'attendance.tr_ROSTER_REBUILD_DAY_KeepForever', NULL),
    (N'attendance.fn_RosterRebuild_May', NULL),
    (N'attendance.fn_RosterRebuild_BranchShifts', NULL),
    (N'attendance.fn_RosterRebuild_Plan', NULL),
    (N'attendance.usp_RosterRebuild_Check', NULL),
    (N'attendance.usp_RosterRebuild_Preview', NULL),
    (N'attendance.usp_RosterRebuild_Commit', NULL),
    (N'attendance.usp_RosterRebuild_Finish', NULL);
SELECT @foreign = STRING_AGG(o.Name, N', ')
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND COL_LENGTH(o.Name, o.OwnColumn) IS NULL)
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 125%'));

DECLARE @MonthGet NVARCHAR(MAX) = ISNULL(OBJECT_DEFINITION(OBJECT_ID('attendance.usp_RosterMonth_Get')), N'');
DECLARE @Create   NVARCHAR(MAX) = ISNULL(OBJECT_DEFINITION(OBJECT_ID('workflow.usp_RosterApproval_Create')), N'');
/* script 102's bodies are known by words inside them (a header comment may not have travelled with them) */
IF NOT (@MonthGet LIKE N'%script 125%'
        OR (@MonthGet LIKE N'%LastApprovedAt%' AND @MonthGet LIKE N'%ChangedSinceApproval%' AND @MonthGet LIKE N'%rm.RederivedAt%'
            AND @MonthGet LIKE N'%ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC%'))
   OR (SELECT STRING_AGG(name, N',') WITHIN GROUP (ORDER BY parameter_id) FROM sys.parameters
       WHERE object_id = OBJECT_ID('attendance.usp_RosterMonth_Get')) <> N'@BranchId,@MonthDate,@CallerUserId'
    SET @foreign = CONCAT(@foreign, CASE WHEN @foreign IS NULL THEN N'' ELSE N', ' END,
                          N'attendance.usp_RosterMonth_Get (not script 102''s version)');
IF NOT (@Create LIKE N'%script 125%'
        OR (@Create LIKE N'%102 (WF-7)%' AND @Create LIKE N'%sp_getapplock%'
            AND @Create LIKE N'%ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC%'))
   OR (SELECT STRING_AGG(name, N',') WITHIN GROUP (ORDER BY parameter_id) FROM sys.parameters
       WHERE object_id = OBJECT_ID('workflow.usp_RosterApproval_Create')) <> N'@EmployeeId,@RaisedByUserId,@BranchId,@MonthDate,@Title'
    SET @foreign = CONCAT(@foreign, CASE WHEN @foreign IS NULL THEN N'' ELSE N', ' END,
                          N'workflow.usp_RosterApproval_Create (not script 102''s version)');

IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('125_roster_rebuild_from_attendance.sql: this database has object(s) this script would replace that are not the ones it knows: %s. Nothing was applied; tell the developer.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ---------------------------------------------------------------- 1. the permission, granted once */
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'ROSTER_REBUILD')
BEGIN
    INSERT INTO security.PERMISSION (Code, Name, Module)
    VALUES ('ROSTER_REBUILD', N'Rebuild a month''s roster from attendance', 'Attendance');
    PRINT 'permission ROSTER_REBUILD created';

    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r
    CROSS JOIN security.PERMISSION p
    WHERE p.Code = 'ROSTER_REBUILD' AND r.Name IN (N'Owner', N'Admin')
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('ROSTER_REBUILD: default role grants made now: ', @@ROWCOUNT);
END
ELSE PRINT 'permission ROSTER_REBUILD already there (its role grants are left as they are)';
GO

/* ---------------------------------------------------------------- 2. the log */
IF OBJECT_ID('attendance.ROSTER_REBUILD') IS NULL
BEGIN
    CREATE TABLE attendance.ROSTER_REBUILD (
        RebuildId          INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_ROSTER_REBUILD PRIMARY KEY,
        MonthDate          DATE          NOT NULL,              -- the 1st
        BranchId           INT           NULL,                  -- NULL = every branch the caller could see
        FromDate           DATE          NOT NULL,
        ToDate             DATE          NOT NULL,
        RequestedByUserId  INT           NULL,
        CreatedAtUtc       DATETIME2(3)  NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Created DEFAULT SYSUTCDATETIME(),
        PlanHash           VARCHAR(64)   NULL,
        DaysChanged        INT           NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Changed DEFAULT 0,
        DaysChosen         INT           NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Chosen DEFAULT 0,
        BranchesApproved   INT           NOT NULL CONSTRAINT DF_ROSTER_REBUILD_Approved DEFAULT 0,
        ExcuseLateEarly    BIT           NOT NULL,
        FinishedAtUtc      DATETIME2(3)  NULL,
        DaysRederived      INT           NULL,
        AnomaliesExcused   INT           NULL,
        LateEarlyLeft      INT           NULL,
        MissingPunchesLeft INT           NULL,
        FinishError        NVARCHAR(400) NULL
    );
    PRINT 'table attendance.ROSTER_REBUILD created';
END
IF OBJECT_ID('attendance.ROSTER_REBUILD_BRANCH') IS NULL
BEGIN
    CREATE TABLE attendance.ROSTER_REBUILD_BRANCH (
        RebuildId        INT          NOT NULL,
        BranchId         INT          NOT NULL,
        StatusBefore     VARCHAR(20)  NULL,                     -- NULL = the month had no header yet
        RequestBefore    INT          NULL,
        ApprovedAtBefore DATETIME2    NULL,
        Approved         BIT          NOT NULL,                 -- 1 = this commit approved the month
        ApprovedAtUtc    DATETIME2    NULL,
        DaysChanged      INT          NOT NULL,
        CONSTRAINT PK_ROSTER_REBUILD_BRANCH PRIMARY KEY (RebuildId, BranchId)
    );
    PRINT 'table attendance.ROSTER_REBUILD_BRANCH created';
END
IF OBJECT_ID('attendance.ROSTER_REBUILD_DAY') IS NULL
BEGIN
    CREATE TABLE attendance.ROSTER_REBUILD_DAY (
        RebuildDayId     BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_ROSTER_REBUILD_DAY PRIMARY KEY,
        RebuildId        INT          NOT NULL,
        EmployeeId       INT          NOT NULL,
        WorkDate         DATE         NOT NULL,
        BranchId         INT          NOT NULL,
        BeforeExists     BIT          NOT NULL,
        BeforeShiftId    INT          NULL,
        BeforeIsRestDay  BIT          NULL,
        AfterShiftId     INT          NULL,
        AfterIsRestDay   BIT          NOT NULL,
        Changed          BIT          NOT NULL,                 -- 0 = a one-punch day confirmed as it was
        Reason           VARCHAR(20)  NOT NULL,
        ChosenByUser     BIT          NOT NULL,
        PunchCount       INT          NOT NULL,
        FirstPunch       DATETIME2    NULL,
        ChangedByUserId  INT          NULL,
        ChangedAtUtc     DATETIME2(3) NOT NULL CONSTRAINT DF_ROSTER_REBUILD_DAY_At DEFAULT SYSUTCDATETIME()
    );
    CREATE INDEX IX_ROSTER_REBUILD_DAY_Day ON attendance.ROSTER_REBUILD_DAY (EmployeeId, WorkDate, RebuildDayId);
    CREATE INDEX IX_ROSTER_REBUILD_DAY_Run ON attendance.ROSTER_REBUILD_DAY (RebuildId);
    PRINT 'table attendance.ROSTER_REBUILD_DAY created';
END
GO

/* Append-only (as attendance.SHIFT_CHANGE): the run row may only be completed by the finish, never deleted; the branch
   and day rows never change. Tests run in a transaction and roll back. */
CREATE OR ALTER TRIGGER attendance.tr_ROSTER_REBUILD_KeepForever
ON attendance.ROSTER_REBUILD
INSTEAD OF DELETE
AS
BEGIN
    /* script 125 */
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR('The roster rebuild log is kept for good: its rows cannot be deleted.', 16, 1);
END;
GO
CREATE OR ALTER TRIGGER attendance.tr_ROSTER_REBUILD_BRANCH_KeepForever
ON attendance.ROSTER_REBUILD_BRANCH
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    /* script 125 */
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR('The roster rebuild log is kept for good: its rows cannot be changed or deleted.', 16, 1);
END;
GO
CREATE OR ALTER TRIGGER attendance.tr_ROSTER_REBUILD_DAY_KeepForever
ON attendance.ROSTER_REBUILD_DAY
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    /* script 125 */
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR('The roster rebuild log is kept for good: its rows cannot be changed or deleted.', 16, 1);
END;
GO

/* ---------------------------------------------------------------- 3. who may */
CREATE OR ALTER FUNCTION attendance.fn_RosterRebuild_May (@CallerUserId INT)
RETURNS BIT
AS
BEGIN
    /* script 125: the permission ROSTER_REBUILD, read from the role tables at the moment of the call - or the Owner or
       Admin role, which always may (the owner's rule). NULL = the system itself. */
    IF @CallerUserId IS NULL RETURN 1;
    RETURN CASE WHEN EXISTS (SELECT 1
                             FROM security.USER_ROLE ur
                             JOIN security.ROLE_PERMISSION rp ON rp.RoleId = ur.RoleId
                             JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                             WHERE ur.UserId = @CallerUserId AND p.Code = 'ROSTER_REBUILD')
                  OR EXISTS (SELECT 1
                             FROM security.USER_ROLE ur
                             JOIN security.[ROLE] r ON r.RoleId = ur.RoleId
                             WHERE ur.UserId = @CallerUserId AND r.Name IN (N'Owner', N'Admin'))
                THEN 1 ELSE 0 END;
END;
GO

/* ---------------------------------------------------------------- 4. the branch's shifts */
CREATE OR ALTER FUNCTION attendance.fn_RosterRebuild_BranchShifts (@BranchId INT, @MonthDate DATE)
RETURNS TABLE
AS RETURN
/* script 125: the shifts a rebuilt day of the branch may get, active ones only, from the first source that has any:
   the branch's staffing requirements; else the shifts rostered in it (the month and the two before, branch of the
   day); else the shifts its staff worked (ATTENDANCE_RECORD.RelatedShiftId, same months); else every active shift. */
WITH req AS (
    SELECT DISTINCT sr.ShiftId
    FROM attendance.STAFFING_REQUIREMENT sr
    JOIN attendance.SHIFT s ON s.ShiftId = sr.ShiftId AND s.IsActive = 1
    WHERE sr.BranchId = @BranchId AND sr.IsActive = 1
), ros AS (
    SELECT DISTINCT sa.ShiftId
    FROM attendance.SHIFT_ASSIGNMENT sa
    JOIN attendance.SHIFT s ON s.ShiftId = sa.ShiftId AND s.IsActive = 1
    WHERE sa.IsRestDay = 0
      AND sa.WorkDate >= DATEADD(MONTH, -2, @MonthDate) AND sa.WorkDate <= EOMONTH(@MonthDate)
      AND hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate) = @BranchId
), wrk AS (
    SELECT DISTINCT ar.RelatedShiftId AS ShiftId
    FROM attendance.ATTENDANCE_RECORD ar
    JOIN attendance.SHIFT s ON s.ShiftId = ar.RelatedShiftId AND s.IsActive = 1
    WHERE ar.BranchId = @BranchId
      AND ar.WorkDate >= DATEADD(MONTH, -2, @MonthDate) AND ar.WorkDate <= EOMONTH(@MonthDate)
)
SELECT req.ShiftId, CAST('Staffing' AS VARCHAR(10)) AS Source FROM req
UNION ALL
SELECT ros.ShiftId, CAST('Roster' AS VARCHAR(10)) FROM ros WHERE NOT EXISTS (SELECT 1 FROM req)
UNION ALL
SELECT wrk.ShiftId, CAST('Worked' AS VARCHAR(10)) FROM wrk
WHERE NOT EXISTS (SELECT 1 FROM req) AND NOT EXISTS (SELECT 1 FROM ros)
UNION ALL
SELECT s.ShiftId, CAST('Active' AS VARCHAR(10)) FROM attendance.SHIFT s
WHERE s.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM req) AND NOT EXISTS (SELECT 1 FROM ros) AND NOT EXISTS (SELECT 1 FROM wrk);
GO

/* ---------------------------------------------------------------- 5. the plan: one row per employee-day */
CREATE OR ALTER FUNCTION attendance.fn_RosterRebuild_Plan (@MonthDate DATE, @BranchId INT, @CallerUserId INT)
RETURNS @plan TABLE (
    EmployeeId       INT          NOT NULL,
    WorkDate         DATE         NOT NULL,
    BranchId         INT          NOT NULL,
    CurExists        BIT          NOT NULL DEFAULT 0,
    CurShiftId       INT          NULL,                  -- NULL on a rest day
    CurIsRestDay     BIT          NULL,
    RecStatus        VARCHAR(20)  NULL,                  -- the attendance record's status now
    IsManual         BIT          NOT NULL DEFAULT 0,
    PunchCount       INT          NOT NULL DEFAULT 0,
    FirstPunch       DATETIME2    NULL,
    LastPunch        DATETIME2    NULL,
    SuggestedShiftId INT          NULL,                  -- the branch's shift starting nearest the first punch
    OnLeave          BIT          NOT NULL DEFAULT 0,
    HalfDayLeave     BIT          NOT NULL DEFAULT 0,
    Holiday          BIT          NOT NULL DEFAULT 0,
    Paid             BIT          NOT NULL DEFAULT 0,
    Pinned           BIT          NOT NULL DEFAULT 0,
    Dismissed        BIT          NOT NULL DEFAULT 0,
    Decided          BIT          NOT NULL DEFAULT 0,
    PrevChoice       BIT          NOT NULL DEFAULT 0,
    NewExists        BIT          NOT NULL DEFAULT 0,
    NewShiftId       INT          NULL,
    NewIsRestDay     BIT          NULL,
    Reason           VARCHAR(20)  NOT NULL DEFAULT '',
    NeedsConfirm     BIT          NOT NULL DEFAULT 0,
    LeftAlone        BIT          NOT NULL DEFAULT 0,
    Changed          BIT          NOT NULL DEFAULT 0,
    PlanHash         VARCHAR(64)  NULL,                  -- the same on every row: the fingerprint of the whole plan
    PRIMARY KEY (EmployeeId, WorkDate)
)
AS
BEGIN
    /* script 125. Read-only. The days from the 1st of @MonthDate's month to min(yesterday in Beirut, its last day), of
       the branch @BranchId (NULL = every active branch the caller may see: EMP_VIEW_ALL, or the branches they manage).
       Reasons: Paid, Manual, Pinned, Dismissed, Decided, Holiday, NoShift (left alone); Leave, HalfDayLeave;
       Worked, OtherShift, WorkedRestDay, WorkedNoRow, WorkedHoliday (2+ punches); OnePunch (to confirm);
       NoPunches, Rest (no punch: a rest day). */
    DECLARE @From DATE = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @MonthEnd DATE = EOMONTH(@From);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @To DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @MonthEnd THEN DATEADD(DAY, -1, @Today) ELSE @MonthEnd END;
    IF @MonthDate IS NULL OR @To < @From RETURN;

    DECLARE @Hours INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'OvernightAttributionHours') AS INT), 4);
    IF @Hours < 0 SET @Hours = 0;
    DECLARE @DebounceSec INT = 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes') AS INT), 0);
    IF @DebounceSec < 0 SET @DebounceSec = 0;

    /* the branches: one, or every active one the caller sees */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    DECLARE @br TABLE (BranchId INT PRIMARY KEY);
    INSERT INTO @br (BranchId)
    SELECT b.BranchId FROM hr.BRANCH b
    WHERE (@BranchId IS NULL AND b.IsActive = 1 OR b.BranchId = @BranchId)
      AND (@SeesAll = 1 OR b.ManagerEmployeeId = @CallerEmp);

    DECLARE @bs TABLE (BranchId INT NOT NULL, ShiftId INT NOT NULL, PRIMARY KEY (BranchId, ShiftId));
    INSERT INTO @bs (BranchId, ShiftId)
    SELECT DISTINCT b.BranchId, s.ShiftId FROM @br b CROSS APPLY attendance.fn_RosterRebuild_BranchShifts(b.BranchId, @From) s;

    DECLARE @days TABLE (D DATE PRIMARY KEY);
    DECLARE @Cal DATE = @From;
    WHILE @Cal <= @To BEGIN INSERT INTO @days (D) VALUES (@Cal); SET @Cal = DATEADD(DAY, 1, @Cal); END

    /* the employee-days: employed that day, not removed, in a branch of the plan that day */
    INSERT INTO @plan (EmployeeId, WorkDate, BranchId)
    SELECT e.EmployeeId, d.D, x.BranchId
    FROM hr.EMPLOYEE e
    JOIN @days d ON d.D >= e.HireDate AND d.D <= ISNULL(e.TerminationDate, '99991231')
    CROSS APPLY (SELECT hr.fn_EmployeeBranchOn(e.EmployeeId, d.D) AS BranchId) x
    WHERE e.IsDeleted = 0
      -- script 124 (owner exemption): add the next line once hr.EMPLOYEE.IsExempt exists - exempt people are never rebuilt
      -- AND ISNULL(e.IsExempt, 0) = 0
      AND x.BranchId IN (SELECT BranchId FROM @br);
    IF NOT EXISTS (SELECT 1 FROM @plan) RETURN;

    /* the punches: every device punch of these people from the 1st to the morning after the last day */
    DECLARE @p TABLE (EmployeeId INT NOT NULL, RawLogId BIGINT NOT NULL, T DATETIME2 NOT NULL, CalDay DATE NOT NULL,
                      Kept BIT NOT NULL DEFAULT 1, Assigned DATE NULL, PRIMARY KEY (EmployeeId, T, RawLogId));
    INSERT INTO @p (EmployeeId, RawLogId, T, CalDay)
    SELECT r.EmployeeId, r.RawLogId, r.PunchTimeUtc, CAST(r.PunchTimeUtc AS DATE)
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId IN (SELECT DISTINCT EmployeeId FROM @plan)
      AND r.PunchTimeUtc >= CAST(@From AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @To) AS DATETIME2);

    /* a repeat inside the debounce window counts once (as the day rule keeps only the first press of a group) */
    UPDATE p SET Kept = CASE WHEN x.Prev IS NULL OR DATEDIFF(SECOND, x.Prev, p.T) > @DebounceSec THEN 1 ELSE 0 END
    FROM @p p
    JOIN (SELECT EmployeeId, RawLogId, T, LAG(T) OVER (PARTITION BY EmployeeId ORDER BY T, RawLogId) AS Prev FROM @p) x
      ON x.EmployeeId = p.EmployeeId AND x.RawLogId = p.RawLogId AND x.T = p.T;

    /* the small hours of the 1st that belong to the last night of the month before (outside the plan) */
    UPDATE @p SET Assigned = DATEADD(DAY, -1, @From)
    WHERE CalDay = @From AND attendance.fn_AttributedWorkDate(EmployeeId, T) < @From;

    /* day by day: the day's first free punch picks its shift; an overnight shift takes the small hours of the next day */
    DECLARE @w TABLE (WorkDate DATE NOT NULL, EmployeeId INT NOT NULL, BranchId INT NOT NULL, FirstCand DATETIME2 NULL,
                      SugShiftId INT NULL, SugEnd DATETIME2 NULL, SugCrosses BIT NULL, PRIMARY KEY (WorkDate, EmployeeId));
    INSERT INTO @w (WorkDate, EmployeeId, BranchId) SELECT WorkDate, EmployeeId, BranchId FROM @plan;

    DECLARE @D DATE = @From, @Next DATE;
    WHILE @D <= @To
    BEGIN
        SET @Next = DATEADD(DAY, 1, @D);

        UPDATE w SET FirstCand = (SELECT MIN(p.T) FROM @p p
                                  WHERE p.EmployeeId = w.EmployeeId AND p.CalDay = @D AND p.Assigned IS NULL AND p.Kept = 1)
        FROM @w w WHERE w.WorkDate = @D;

        UPDATE w SET SugShiftId = s.ShiftId, SugEnd = s.EndAt, SugCrosses = s.Crosses
        FROM @w w
        CROSS APPLY (SELECT TOP 1 bs.ShiftId, h.CrossesMidnight AS Crosses,
                            DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.EndTime)
                                            + CASE WHEN h.CrossesMidnight = 1 THEN 1440 ELSE 0 END, CAST(@D AS DATETIME2)) AS EndAt
                     FROM @bs bs
                     CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @D) h
                     WHERE bs.BranchId = w.BranchId AND h.StandardMinutes > 0
                     ORDER BY ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.StartTime), CAST(@D AS DATETIME2)), w.FirstCand)),
                              h.StandardMinutes DESC, bs.ShiftId) s
        WHERE w.WorkDate = @D AND w.FirstCand IS NOT NULL;

        UPDATE p SET Assigned = @D
        FROM @p p
        WHERE p.CalDay = @D AND p.Assigned IS NULL
          AND EXISTS (SELECT 1 FROM @w w WHERE w.WorkDate = @D AND w.EmployeeId = p.EmployeeId);

        UPDATE p SET Assigned = @D
        FROM @p p
        JOIN @w w ON w.WorkDate = @D AND w.EmployeeId = p.EmployeeId AND w.SugCrosses = 1
        WHERE p.CalDay = @Next AND p.Assigned IS NULL
          AND p.T <= DATEADD(HOUR, @Hours, w.SugEnd)
          AND (p.T <= w.SugEnd
               OR DATEDIFF(MINUTE, w.SugEnd, p.T) <= ISNULL((
                      SELECT TOP 1 x.Dist
                      FROM (SELECT ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.StartTime), CAST(@Next AS DATETIME2)), p.T)) AS Dist
                            FROM @bs bs CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @Next) h
                            WHERE bs.BranchId = w.BranchId) x
                      ORDER BY x.Dist), 2147483647));

        SET @D = @Next;
    END

    UPDATE pl SET PunchCount = x.C, FirstPunch = x.F, LastPunch = x.L, SuggestedShiftId = w.SugShiftId
    FROM @plan pl
    JOIN @w w ON w.WorkDate = pl.WorkDate AND w.EmployeeId = pl.EmployeeId
    CROSS APPLY (SELECT COUNT(*) AS C, MIN(p.T) AS F, MAX(p.T) AS L FROM @p p
                 WHERE p.EmployeeId = pl.EmployeeId AND p.Assigned = pl.WorkDate AND p.Kept = 1) x;

    /* the day as it stands */
    UPDATE pl SET CurExists = 1, CurIsRestDay = sa.IsRestDay, CurShiftId = CASE WHEN sa.IsRestDay = 1 THEN NULL ELSE sa.ShiftId END
    FROM @plan pl JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.EmployeeId = pl.EmployeeId AND sa.WorkDate = pl.WorkDate;

    UPDATE pl SET RecStatus = ar.[Status], IsManual = ar.IsManual
    FROM @plan pl JOIN attendance.ATTENDANCE_RECORD ar ON ar.EmployeeId = pl.EmployeeId AND ar.WorkDate = pl.WorkDate;

    UPDATE pl SET
        OnLeave = CASE WHEN EXISTS (SELECT 1 FROM workflow.LEAVE_REQUEST lr
                                    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId AND ri.[Status] = 'Approved'
                                    WHERE lr.EmployeeId = pl.EmployeeId AND lr.HalfDay IS NULL
                                      AND pl.WorkDate BETWEEN lr.FromDate AND ISNULL(lr.ApprovedToDate, lr.ToDate)) THEN 1 ELSE 0 END,
        HalfDayLeave = CASE WHEN EXISTS (SELECT 1 FROM workflow.LEAVE_REQUEST lr
                                         JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId AND ri.[Status] = 'Approved'
                                         WHERE lr.EmployeeId = pl.EmployeeId AND lr.HalfDay IS NOT NULL
                                           AND lr.FromDate = pl.WorkDate AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= pl.WorkDate) THEN 1 ELSE 0 END,
        Holiday = core.fn_IsHoliday(pl.WorkDate, pl.BranchId),
        Paid = payroll.fn_IsPeriodPaid(pl.EmployeeId, pl.WorkDate),
        Pinned = CASE WHEN EXISTS (SELECT 1 FROM attendance.ROSTER_CELL c
                                   WHERE c.EmployeeId = pl.EmployeeId AND c.WorkDate = pl.WorkDate AND c.IsPinned = 1) THEN 1 ELSE 0 END,
        Decided = CASE WHEN pl.CurExists = 1 AND EXISTS (
                           SELECT 1 FROM attendance.UNROSTERED_DAY_DECISION u
                           WHERE u.EmployeeId = pl.EmployeeId AND u.WorkDate = pl.WorkDate AND u.IsCurrent = 1
                             AND ((u.Decision = 'Shift' AND pl.CurIsRestDay = 0 AND u.ShiftId = pl.CurShiftId)
                                  OR (u.Decision = 'RestDay' AND pl.CurIsRestDay = 1))) THEN 1 ELSE 0 END
    FROM @plan pl;

    /* a "not on roster" day dismissed as not work (and still answering the same punches) - only an approved month has them */
    IF EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
               WHERE rm.MonthDate = @From AND rm.[Status] = 'Approved' AND rm.BranchId IN (SELECT BranchId FROM @br))
        UPDATE pl SET Dismissed = 1
        FROM @plan pl
        JOIN attendance.fn_UnrosteredDays(@From, @To) u ON u.EmployeeId = pl.EmployeeId AND u.WorkDate = pl.WorkDate AND u.IsDismissed = 1;

    /* a one-punch day keeps what an earlier rebuild set for it, while nothing moved since (same punch, same row) */
    UPDATE pl SET PrevChoice = 1
    FROM @plan pl
    CROSS APPLY (SELECT TOP 1 rd.Reason, rd.PunchCount, rd.FirstPunch, rd.AfterShiftId, rd.AfterIsRestDay
                 FROM attendance.ROSTER_REBUILD_DAY rd
                 WHERE rd.EmployeeId = pl.EmployeeId AND rd.WorkDate = pl.WorkDate
                 ORDER BY rd.RebuildDayId DESC) rd
    WHERE pl.PunchCount = 1 AND pl.CurExists = 1
      AND rd.Reason = 'OnePunch' AND rd.PunchCount = 1 AND rd.FirstPunch = pl.FirstPunch
      AND rd.AfterIsRestDay = pl.CurIsRestDay AND ISNULL(rd.AfterShiftId, -1) = ISNULL(pl.CurShiftId, -1);

    /* rule D5's fallbacks: the shift the person worked most that month, then the branch's first shift */
    DECLARE @mw TABLE (EmployeeId INT PRIMARY KEY, ShiftId INT NOT NULL);
    INSERT INTO @mw (EmployeeId, ShiftId)
    SELECT x.EmployeeId, x.ShiftId
    FROM (SELECT EmployeeId, SuggestedShiftId AS ShiftId,
                 ROW_NUMBER() OVER (PARTITION BY EmployeeId ORDER BY COUNT(*) DESC, SuggestedShiftId) AS rn
          FROM @plan WHERE PunchCount >= 2 AND SuggestedShiftId IS NOT NULL
          GROUP BY EmployeeId, SuggestedShiftId) x
    WHERE x.rn = 1;
    DECLARE @bf TABLE (BranchId INT PRIMARY KEY, ShiftId INT NOT NULL);
    INSERT INTO @bf (BranchId, ShiftId)
    SELECT x.BranchId, x.ShiftId
    FROM (SELECT bs.BranchId, bs.ShiftId, ROW_NUMBER() OVER (PARTITION BY bs.BranchId ORDER BY h.StartTime, bs.ShiftId) AS rn
          FROM @bs bs CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @From) h) x
    WHERE x.rn = 1;

    /* ---- what each day becomes, in this order ---- */
    UPDATE @plan SET LeftAlone = 1,
        Reason = CASE WHEN Paid = 1 THEN 'Paid' WHEN IsManual = 1 THEN 'Manual' WHEN Pinned = 1 THEN 'Pinned'
                      WHEN Dismissed = 1 THEN 'Dismissed' ELSE 'Decided' END
    WHERE Paid = 1 OR IsManual = 1 OR Pinned = 1 OR Dismissed = 1 OR Decided = 1;

    UPDATE @plan SET LeftAlone = 1, Reason = 'Holiday'
    WHERE Reason = '' AND Holiday = 1 AND PunchCount = 0;

    UPDATE pl SET Reason = CASE WHEN pl.OnLeave = 1 THEN 'Leave' ELSE 'HalfDayLeave' END,
        NewExists = 1, NewIsRestDay = 0,
        NewShiftId = COALESCE(CASE WHEN pl.CurExists = 1 AND pl.CurIsRestDay = 0 THEN pl.CurShiftId END, mw.ShiftId, bf.ShiftId)
    FROM @plan pl
    LEFT JOIN @mw mw ON mw.EmployeeId = pl.EmployeeId
    LEFT JOIN @bf bf ON bf.BranchId = pl.BranchId
    WHERE pl.Reason = '' AND (pl.OnLeave = 1 OR (pl.HalfDayLeave = 1 AND pl.PunchCount = 0));

    UPDATE @plan SET Reason = 'HalfDayLeave', NewExists = 1, NewIsRestDay = 0, NewShiftId = SuggestedShiftId
    WHERE Reason = '' AND HalfDayLeave = 1 AND PunchCount >= 1 AND SuggestedShiftId IS NOT NULL;

    UPDATE @plan SET NewExists = 1, NewIsRestDay = 0, NewShiftId = SuggestedShiftId,
        Reason = CASE WHEN Holiday = 1 THEN 'WorkedHoliday'
                      WHEN CurExists = 0 THEN 'WorkedNoRow'
                      WHEN CurIsRestDay = 1 THEN 'WorkedRestDay'
                      WHEN CurShiftId = SuggestedShiftId THEN 'Worked'
                      ELSE 'OtherShift' END
    WHERE Reason = '' AND PunchCount >= 2 AND SuggestedShiftId IS NOT NULL;

    UPDATE @plan SET Reason = 'OnePunch', NeedsConfirm = 1, NewExists = 1,
        NewShiftId = CASE WHEN PrevChoice = 1 THEN CurShiftId ELSE SuggestedShiftId END,
        NewIsRestDay = CASE WHEN PrevChoice = 1 THEN CurIsRestDay ELSE 0 END
    WHERE Reason = '' AND PunchCount = 1 AND SuggestedShiftId IS NOT NULL;

    UPDATE @plan SET NewExists = 1, NewIsRestDay = 1, NewShiftId = NULL,
        Reason = CASE WHEN CurExists = 1 AND CurIsRestDay = 1 THEN 'Rest' ELSE 'NoPunches' END
    WHERE Reason = '' AND PunchCount = 0;

    /* no shift to give (no active shift at all): the day stays as it is */
    UPDATE @plan SET Reason = 'NoShift' WHERE Reason = '';
    UPDATE @plan SET LeftAlone = 1, NeedsConfirm = 0, NewExists = CurExists, NewShiftId = CurShiftId, NewIsRestDay = CurIsRestDay
    WHERE Reason = 'NoShift' OR LeftAlone = 1 OR (NewExists = 1 AND NewIsRestDay = 0 AND NewShiftId IS NULL);

    UPDATE @plan SET Changed = CASE WHEN NewExists = 1
                                     AND (CurExists = 0 OR ISNULL(CurIsRestDay, 0) <> ISNULL(NewIsRestDay, 0)
                                          OR ISNULL(CurShiftId, -1) <> ISNULL(NewShiftId, -1)) THEN 1 ELSE 0 END;

    /* the fingerprint: the preview hands it out, the commit refuses a plan whose fingerprint is not the same any more */
    DECLARE @Hash VARCHAR(64) = (
        SELECT CONVERT(VARCHAR(64), HASHBYTES('SHA2_256',
                   STRING_AGG(CAST(CONCAT(EmployeeId, ',', WorkDate, ',', BranchId, ',', CurExists, ',', CurShiftId, ',', CurIsRestDay, ',',
                                          NewShiftId, ',', NewIsRestDay, ',', NeedsConfirm, ',', PunchCount, ',',
                                          CONVERT(VARCHAR(27), FirstPunch, 126), ',', CONVERT(VARCHAR(27), LastPunch, 126), ',', Reason) AS NVARCHAR(MAX)), N'|')
                   WITHIN GROUP (ORDER BY EmployeeId, WorkDate)), 2)
        FROM @plan);
    UPDATE @plan SET PlanHash = @Hash;
    RETURN;
END;
GO

/* ---------------------------------------------------------------- 6. the refusals both calls share */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_Check
    @MonthDate    DATE OUTPUT,      -- any day; returned as the 1st
    @BranchId     INT = NULL,
    @CallerUserId INT = NULL
AS
BEGIN
    /* script 125. RETURN 1 after the refusal; nothing is written. */
    SET NOCOUNT ON;
    IF @MonthDate IS NULL
    BEGIN RAISERROR('Choose a month.', 16, 1); RETURN 1; END
    SET @MonthDate = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    IF @MonthDate > DATEADD(DAY, -1, @Today)
    BEGIN RAISERROR('Choose a month that has started: only days up to yesterday can be rebuilt from attendance.', 16, 1); RETURN 1; END
    IF attendance.fn_RosterRebuild_May(@CallerUserId) = 0
    BEGIN RAISERROR('You do not have the permission to rebuild a roster from attendance.', 16, 1); RETURN 1; END
    IF @BranchId IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId)
        BEGIN RAISERROR('Branch not found.', 16, 1); RETURN 1; END
        DECLARE @SeesAll BIT, @CallerEmp INT;
        SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
        IF @SeesAll = 0 AND NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId AND ManagerEmployeeId = @CallerEmp)
        BEGIN RAISERROR('You can only plan rosters for the branches you manage.', 16, 1); RETURN 1; END
    END
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 7. the preview (writes nothing) */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_Preview
    @MonthDate    DATE,
    @BranchId     INT = NULL,
    @CallerUserId INT = NULL
AS
BEGIN
    /* script 125. Five result sets: 1 the summary (PlanHash goes back with the commit), 2 the branches, 3 the employees,
       4 the days, 5 the shifts each branch's days may take (the one-punch picker). */
    SET NOCOUNT ON;
    DECLARE @rc INT;
    EXEC @rc = attendance.usp_RosterRebuild_Check @MonthDate = @MonthDate OUTPUT, @BranchId = @BranchId, @CallerUserId = @CallerUserId;
    IF @rc <> 0 RETURN 1;

    DECLARE @MonthEnd DATE = EOMONTH(@MonthDate);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @To DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @MonthEnd THEN DATEADD(DAY, -1, @Today) ELSE @MonthEnd END;

    SELECT * INTO #rb125_plan FROM attendance.fn_RosterRebuild_Plan(@MonthDate, @BranchId, @CallerUserId);
    DECLARE @Hash VARCHAR(64) = ISNULL((SELECT TOP 1 PlanHash FROM #rb125_plan), '');

    /* 1. the summary */
    SELECT @MonthDate AS MonthDate, @MonthDate AS FromDate, @To AS ToDate,
           (SELECT COUNT(DISTINCT EmployeeId) FROM #rb125_plan) AS Employees,
           (SELECT COUNT(*) FROM #rb125_plan) AS [Days],
           (SELECT COUNT(*) FROM #rb125_plan WHERE Changed = 1) AS ChangedDays,
           (SELECT COUNT(*) FROM #rb125_plan WHERE NeedsConfirm = 1) AS ToConfirm,
           (SELECT COUNT(*) FROM #rb125_plan WHERE LeftAlone = 1) AS LeftAloneDays,
           @Hash AS PlanHash,
           (SELECT TOP 1 pr.[Status] FROM payroll.PAYROLL_RUN pr
            WHERE pr.PeriodYearMonth = CONVERT(CHAR(7), @MonthDate, 120) AND pr.[Status] <> 'Cancelled'
            ORDER BY pr.PayrollRunId DESC) AS PayrollRunStatus;

    /* 2. the branches */
    SELECT b.BranchId, b.Name AS BranchName,
           ISNULL(rm.[Status], 'Draft') AS MonthStatus,
           (SELECT TOP 1 ri.RequestInstanceId
            FROM workflow.ROSTER_APPROVAL ra
            JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
            WHERE ra.BranchId = b.BranchId AND ra.MonthDate = @MonthDate AND ri.[Status] IN ('Draft', 'Pending', 'OnHold')
            ORDER BY ri.RequestInstanceId DESC) AS OpenRequestId,
           COUNT(DISTINCT p.EmployeeId) AS Employees,
           SUM(CAST(p.Changed AS INT)) AS ChangedDays,
           SUM(CAST(p.NeedsConfirm AS INT)) AS ToConfirm
    FROM #rb125_plan p
    JOIN hr.BRANCH b ON b.BranchId = p.BranchId
    LEFT JOIN attendance.ROSTER_MONTH rm ON rm.BranchId = b.BranchId AND rm.MonthDate = @MonthDate
    GROUP BY b.BranchId, b.Name, rm.[Status]
    ORDER BY b.Name, b.BranchId;

    /* 3. the employees (one row per branch they belonged to in the month) */
    SELECT p.EmployeeId, e.FullName, p.BranchId,
           COUNT(*) AS [Days],
           SUM(CASE WHEN p.CurExists = 1 AND p.CurIsRestDay = 0 THEN 1 ELSE 0 END) AS WorkingBefore,
           SUM(CASE WHEN p.CurExists = 1 AND p.CurIsRestDay = 1 THEN 1 ELSE 0 END) AS RestBefore,
           SUM(CASE WHEN p.NewExists = 1 AND p.NewIsRestDay = 0 THEN 1 ELSE 0 END) AS WorkingAfter,
           SUM(CASE WHEN p.NewExists = 1 AND p.NewIsRestDay = 1 THEN 1 ELSE 0 END) AS RestAfter,
           SUM(CAST(p.Changed AS INT)) AS ChangedDays,
           SUM(CAST(p.NeedsConfirm AS INT)) AS ToConfirm,
           SUM(CASE WHEN p.RecStatus = 'Absent' AND p.Changed = 1 AND p.NewIsRestDay = 1 THEN 1 ELSE 0 END) AS AbsencesCleared,
           SUM(CASE WHEN p.CurExists = 1 AND p.CurIsRestDay = 1 AND p.NewIsRestDay = 0 AND p.Changed = 1 THEN 1 ELSE 0 END) AS RestDaysWorked,
           SUM(CASE WHEN p.CurExists = 0 AND p.Changed = 1 THEN 1 ELSE 0 END) AS DaysAdded
    FROM #rb125_plan p
    JOIN hr.EMPLOYEE e ON e.EmployeeId = p.EmployeeId
    GROUP BY p.EmployeeId, e.FullName, p.BranchId
    ORDER BY e.FullName, p.EmployeeId, p.BranchId;

    /* 4. the days */
    SELECT EmployeeId, BranchId, WorkDate,
           CurExists, CurShiftId, CurIsRestDay, RecStatus,
           PunchCount, FirstPunch, LastPunch, SuggestedShiftId,
           NewExists, NewShiftId, NewIsRestDay,
           Reason, Changed, NeedsConfirm, LeftAlone
    FROM #rb125_plan
    ORDER BY EmployeeId, WorkDate;

    /* 5. the shifts each branch's days may take, with their hours on the 1st */
    SELECT b.BranchId, s.ShiftId, s.Name, h.StartTime, h.EndTime, h.CrossesMidnight, bs.Source
    FROM (SELECT DISTINCT BranchId FROM #rb125_plan) b
    CROSS APPLY attendance.fn_RosterRebuild_BranchShifts(b.BranchId, @MonthDate) bs
    JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId
    CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @MonthDate) h
    ORDER BY b.BranchId, h.StartTime, s.ShiftId;
    RETURN 0;
END;
GO
/* ---------------------------------------------------------------- 8. the commit (one transaction) */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_Commit
    @MonthDate       DATE,
    @BranchId        INT = NULL,
    @PlanHash        VARCHAR(64) = NULL,       -- the preview's: the plan must not have moved since
    @ChoicesJson     NVARCHAR(MAX) = NULL,     -- [{"employeeId":1,"workDate":"2026-11-03","shiftId":2,"isRestDay":false}]
    @ExcuseLateEarly BIT = 1,                  -- what usp_RosterRebuild_Finish does next
    @CallerUserId    INT = NULL
AS
BEGIN
    /* script 125. Writes the plan (with the choices made for the one-punch days), logs every day, files the decision
       of each "not on roster" day it adds, and approves the branch-months. A refusal changes nothing (inside a
       caller's transaction it rolls back to its own savepoint). One result row. The months are derived again by
       attendance.usp_RosterRebuild_Finish, outside this transaction. */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @rc INT, @msg NVARCHAR(400);
    EXEC @rc = attendance.usp_RosterRebuild_Check @MonthDate = @MonthDate OUTPUT, @BranchId = @BranchId, @CallerUserId = @CallerUserId;
    IF @rc <> 0 RETURN 1;

    DECLARE @MonthEnd DATE = EOMONTH(@MonthDate);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @To DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @MonthEnd THEN DATEADD(DAY, -1, @Today) ELSE @MonthEnd END;
    DECLARE @MonthText VARCHAR(20) = CONCAT(DATENAME(MONTH, @MonthDate), ' ', YEAR(@MonthDate));

    /* the choices for the one-punch days, read before anything is locked */
    CREATE TABLE #choice (EmployeeId INT NULL, WorkDate DATE NULL, ShiftId INT NULL, IsRestDay BIT NULL);
    IF NULLIF(LTRIM(@ChoicesJson), N'') IS NOT NULL
    BEGIN
        IF ISJSON(@ChoicesJson) <> 1
        BEGIN RAISERROR('The chosen shifts could not be read.', 16, 1); RETURN 1; END
        INSERT INTO #choice (EmployeeId, WorkDate, ShiftId, IsRestDay)
        SELECT j.employeeId, j.workDate, j.shiftId, ISNULL(j.isRestDay, 0)
        FROM OPENJSON(@ChoicesJson) WITH (employeeId INT '$.employeeId', workDate DATE '$.workDate',
                                          shiftId INT '$.shiftId', isRestDay BIT '$.isRestDay') j;
        IF EXISTS (SELECT 1 FROM #choice WHERE EmployeeId IS NULL OR WorkDate IS NULL)
        BEGIN RAISERROR('The chosen shifts could not be read.', 16, 1); RETURN 1; END
        IF EXISTS (SELECT 1 FROM #choice GROUP BY EmployeeId, WorkDate HAVING COUNT(*) > 1)
        BEGIN RAISERROR('The same day was chosen twice.', 16, 1); RETURN 1; END
        IF EXISTS (SELECT 1 FROM #choice c
                   WHERE c.IsRestDay = 0 AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT s WHERE s.ShiftId = c.ShiftId AND s.IsActive = 1))
        BEGIN RAISERROR('Choose an active shift or a rest day for each day with one punch.', 16, 1); RETURN 1; END
        UPDATE #choice SET ShiftId = NULL WHERE IsRestDay = 1;
    END

    /* the branches of the plan, locked as a roster submission locks them: no request can be raised meanwhile */
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    DECLARE @lockList TABLE (BranchId INT PRIMARY KEY);
    INSERT INTO @lockList (BranchId)
    SELECT b.BranchId FROM hr.BRANCH b
    WHERE (@BranchId IS NULL AND b.IsActive = 1 OR b.BranchId = @BranchId)
      AND (@SeesAll = 1 OR b.ManagerEmployeeId = @CallerEmp);

    DECLARE @OuterTran INT = @@TRANCOUNT;
    BEGIN TRAN;
    SAVE TRAN rb125_commit;

    DECLARE @LockB INT, @lk INT, @LockName NVARCHAR(255), @Refusal NVARCHAR(400) = NULL;
    DECLARE lk_cur CURSOR LOCAL FAST_FORWARD FOR SELECT BranchId FROM @lockList ORDER BY BranchId;
    OPEN lk_cur; FETCH NEXT FROM lk_cur INTO @LockB;
    WHILE @@FETCH_STATUS = 0 AND @Refusal IS NULL
    BEGIN
        SET @LockName = CONCAT(N'workflow.roster-approval:', @LockB, N':', CONVERT(CHAR(7), @MonthDate, 120));
        EXEC @lk = sp_getapplock @Resource = @LockName, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @lk < 0 SET @Refusal = N'Somebody is submitting or rebuilding this roster right now. Try again in a moment.';
        FETCH NEXT FROM lk_cur INTO @LockB;
    END
    CLOSE lk_cur; DEALLOCATE lk_cur;

    IF @Refusal IS NOT NULL
    BEGIN
        IF @OuterTran > 0 AND XACT_STATE() = 1 BEGIN ROLLBACK TRAN rb125_commit; COMMIT TRAN; END
        ELSE IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        RAISERROR(@Refusal, 16, 1);
        RETURN 1;
    END

    SELECT *, CAST(0 AS BIT) AS ChosenByUser INTO #rb125_plan FROM attendance.fn_RosterRebuild_Plan(@MonthDate, @BranchId, @CallerUserId);

    /* a roster request still open on a branch-month: the owner withdraws it first */
    SELECT TOP 1 @Refusal = CONCAT(N'The roster of ', b.Name, N' for ', @MonthText, N' is waiting for approval (request #',
                                   ri.RequestInstanceId, N'). Withdraw that request, then rebuild.')
    FROM (SELECT DISTINCT BranchId FROM #rb125_plan) p
    JOIN hr.BRANCH b ON b.BranchId = p.BranchId
    JOIN workflow.ROSTER_APPROVAL ra ON ra.BranchId = p.BranchId AND ra.MonthDate = @MonthDate
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId AND ri.[Status] IN ('Draft', 'Pending', 'OnHold')
    ORDER BY b.Name, ri.RequestInstanceId DESC;

    IF @Refusal IS NULL AND NOT EXISTS (SELECT 1 FROM #rb125_plan)
        SET @Refusal = N'Nobody worked in that branch that month: there is nothing to rebuild.';

    /* the plan must be the one the preview showed */
    DECLARE @Hash VARCHAR(64) = NULL;
    IF @Refusal IS NULL
    BEGIN
        SET @Hash = ISNULL((SELECT TOP 1 PlanHash FROM #rb125_plan), '');
        IF ISNULL(@PlanHash, '') <> ISNULL(@Hash, '')
            SET @Refusal = N'The roster or the attendance changed since the preview was opened. Open the preview again.';
    END

    IF @Refusal IS NULL AND EXISTS (SELECT 1 FROM #choice c
                                    WHERE NOT EXISTS (SELECT 1 FROM #rb125_plan p WHERE p.EmployeeId = c.EmployeeId AND p.WorkDate = c.WorkDate AND p.NeedsConfirm = 1))
        SET @Refusal = N'A shift can only be chosen for a day with one punch.';

    IF @Refusal IS NOT NULL
    BEGIN
        IF @OuterTran > 0 AND XACT_STATE() = 1 BEGIN ROLLBACK TRAN rb125_commit; COMMIT TRAN; END
        ELSE IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        RAISERROR(@Refusal, 16, 1);
        RETURN 1;
    END

    /* the choices */
    UPDATE p SET NewShiftId = c.ShiftId, NewIsRestDay = c.IsRestDay, NewExists = 1, ChosenByUser = 1
    FROM #rb125_plan p JOIN #choice c ON c.EmployeeId = p.EmployeeId AND c.WorkDate = p.WorkDate
    WHERE p.NeedsConfirm = 1;
    UPDATE #rb125_plan SET Changed = CASE WHEN NewExists = 1
                                     AND (CurExists = 0 OR ISNULL(CurIsRestDay, 0) <> ISNULL(NewIsRestDay, 0)
                                          OR ISNULL(CurShiftId, -1) <> ISNULL(NewShiftId, -1)) THEN 1 ELSE 0 END;

    /* the paid-day check of every roster writer, once more at the write (a payroll locked since the plan was read) */
    IF EXISTS (SELECT 1 FROM #rb125_plan WHERE Changed = 1 AND payroll.fn_IsPeriodPaid(EmployeeId, WorkDate) = 1)
    BEGIN
        IF @OuterTran > 0 AND XACT_STATE() = 1 BEGIN ROLLBACK TRAN rb125_commit; COMMIT TRAN; END
        ELSE IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SET @msg = N'This period is paid ' + NCHAR(8212) + N' raise a payroll adjustment instead.';
        RAISERROR(@msg, 16, 1);
        RETURN 1;
    END

    DECLARE @RebuildId INT;
    INSERT INTO attendance.ROSTER_REBUILD (MonthDate, BranchId, FromDate, ToDate, RequestedByUserId, PlanHash, ExcuseLateEarly)
    VALUES (@MonthDate, @BranchId, @MonthDate, @To, @CallerUserId, @Hash, ISNULL(@ExcuseLateEarly, 0));
    SET @RebuildId = SCOPE_IDENTITY();

    /* the "not on roster" days (an approved month, punches, no row, no record) this commit adds: their facts are read
       before the write, because the write is what takes them off that list */
    DECLARE @un TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, PunchCount INT NOT NULL, FirstPunch DATETIME2 NOT NULL,
                       LastPunch DATETIME2 NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    INSERT INTO @un (EmployeeId, WorkDate, PunchCount, FirstPunch, LastPunch)
    SELECT u.EmployeeId, u.WorkDate, u.PunchCount, u.FirstPunch, u.LastPunch
    FROM attendance.fn_UnrosteredDays(@MonthDate, @To) u
    JOIN #rb125_plan p ON p.EmployeeId = u.EmployeeId AND p.WorkDate = u.WorkDate AND p.Changed = 1 AND p.CurExists = 0;

    /* the roster rows (the guard of the roster writers is not called: the open-request and approved-past locks are
       what this owner action skips; the branch scope, the paid days and the open requests are checked above) */
    UPDATE sa SET ShiftId = p.NewShiftId, IsRestDay = p.NewIsRestDay, ModifiedUtc = SYSUTCDATETIME()
    FROM attendance.SHIFT_ASSIGNMENT sa
    JOIN #rb125_plan p ON p.EmployeeId = sa.EmployeeId AND p.WorkDate = sa.WorkDate
    WHERE p.Changed = 1 AND p.CurExists = 1;

    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay, ModifiedUtc)
    SELECT p.EmployeeId, p.NewShiftId, p.WorkDate, p.NewIsRestDay, SYSUTCDATETIME()
    FROM #rb125_plan p
    WHERE p.Changed = 1 AND p.CurExists = 0;

    /* the log: every day changed, and every one-punch day a person confirmed */
    INSERT INTO attendance.ROSTER_REBUILD_DAY
        (RebuildId, EmployeeId, WorkDate, BranchId, BeforeExists, BeforeShiftId, BeforeIsRestDay, AfterShiftId, AfterIsRestDay,
         Changed, Reason, ChosenByUser, PunchCount, FirstPunch, ChangedByUserId)
    SELECT @RebuildId, p.EmployeeId, p.WorkDate, p.BranchId, p.CurExists, p.CurShiftId, p.CurIsRestDay, p.NewShiftId, p.NewIsRestDay,
           p.Changed, p.Reason, p.ChosenByUser, p.PunchCount, p.FirstPunch, @CallerUserId
    FROM #rb125_plan p
    WHERE p.Changed = 1 OR p.NeedsConfirm = 1;

    /* adding the row of a "not on roster" day IS the decision on it (as on the Roster page, script 108) */
    UPDATE d SET IsCurrent = 0
    FROM attendance.UNROSTERED_DAY_DECISION d
    JOIN @un u ON u.EmployeeId = d.EmployeeId AND u.WorkDate = d.WorkDate
    WHERE d.IsCurrent = 1;
    INSERT INTO attendance.UNROSTERED_DAY_DECISION
        (EmployeeId, WorkDate, Decision, ShiftId, ShiftAssignmentId, Note, PunchCount, FirstPunch, LastPunch, DecidedByUserId)
    SELECT u.EmployeeId, u.WorkDate, CASE WHEN p.NewIsRestDay = 1 THEN 'RestDay' ELSE 'Shift' END, p.NewShiftId, sa.ShiftAssignmentId,
           CONCAT(N'Roster rebuilt from attendance (#', @RebuildId, N').'), u.PunchCount, u.FirstPunch, u.LastPunch, @CallerUserId
    FROM @un u
    JOIN #rb125_plan p ON p.EmployeeId = u.EmployeeId AND p.WorkDate = u.WorkDate
    JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.EmployeeId = u.EmployeeId AND sa.WorkDate = u.WorkDate;

    /* THE OWNER'S APPROVAL of each branch-month: no workflow request (see the header). Its moment is never earlier than
       the last change this commit stamped, so the month does not read "changed since approval". A month already
       approved that this commit did not change keeps its approval as it was. */
    DECLARE @ApprovedAt DATETIME2 = SYSUTCDATETIME();
    DECLARE @LastStamp DATETIME2 = (
        SELECT MAX(x.Utc) FROM (
            SELECT sa.ModifiedUtc AS Utc FROM attendance.SHIFT_ASSIGNMENT sa
            JOIN #rb125_plan p ON p.EmployeeId = sa.EmployeeId AND p.WorkDate = sa.WorkDate
            UNION ALL
            SELECT rm.LastChangedUtc FROM attendance.ROSTER_MONTH rm
            WHERE rm.MonthDate = @MonthDate AND rm.BranchId IN (SELECT BranchId FROM #rb125_plan) AND rm.LastChangedUtc IS NOT NULL) x);
    IF @LastStamp > @ApprovedAt SET @ApprovedAt = @LastStamp;

    INSERT INTO attendance.ROSTER_REBUILD_BRANCH (RebuildId, BranchId, StatusBefore, RequestBefore, ApprovedAtBefore, Approved, ApprovedAtUtc, DaysChanged)
    SELECT @RebuildId, g.BranchId, rm.[Status], rm.RequestInstanceId, rm.ApprovedAt,
           CASE WHEN ISNULL(rm.[Status], '') <> 'Approved' OR g.DaysChanged > 0 THEN 1 ELSE 0 END,
           CASE WHEN ISNULL(rm.[Status], '') <> 'Approved' OR g.DaysChanged > 0 THEN @ApprovedAt ELSE rm.ApprovedAt END,
           g.DaysChanged
    FROM (SELECT BranchId, SUM(CAST(Changed AS INT)) AS DaysChanged FROM #rb125_plan GROUP BY BranchId) g
    LEFT JOIN attendance.ROSTER_MONTH rm ON rm.BranchId = g.BranchId AND rm.MonthDate = @MonthDate;

    UPDATE rm SET [Status] = 'Approved', ApprovedAt = @ApprovedAt, RequestInstanceId = NULL
    FROM attendance.ROSTER_MONTH rm
    JOIN attendance.ROSTER_REBUILD_BRANCH rb ON rb.RebuildId = @RebuildId AND rb.BranchId = rm.BranchId AND rb.Approved = 1
    WHERE rm.MonthDate = @MonthDate;
    INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], RequestInstanceId, ApprovedAt)
    SELECT rb.BranchId, @MonthDate, 'Approved', NULL, @ApprovedAt
    FROM attendance.ROSTER_REBUILD_BRANCH rb
    WHERE rb.RebuildId = @RebuildId AND rb.Approved = 1
      AND NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm WHERE rm.BranchId = rb.BranchId AND rm.MonthDate = @MonthDate);

    UPDATE attendance.ROSTER_REBUILD
    SET DaysChanged = (SELECT COUNT(*) FROM #rb125_plan WHERE Changed = 1),
        DaysChosen = (SELECT COUNT(*) FROM #rb125_plan WHERE ChosenByUser = 1),
        BranchesApproved = (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId AND Approved = 1)
    WHERE RebuildId = @RebuildId;

    COMMIT TRAN;

    SELECT r.RebuildId, r.MonthDate, r.FromDate, r.ToDate, r.DaysChanged, r.DaysChosen, r.BranchesApproved,
           (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = r.RebuildId) AS Branches,
           r.ExcuseLateEarly
    FROM attendance.ROSTER_REBUILD r WHERE r.RebuildId = @RebuildId;
    RETURN 0;
END;
GO
/* ---------------------------------------------------------------- 9. two reads of "changed since approval" */
/* Script 102's bodies, word for word, with one change each, marked "script 125": the approval a month is measured
   against is the LATER of the latest approved roster request and the month's own approval (ROSTER_MONTH.ApprovedAt
   while the month is Approved). They are equal whenever a request approved the month; the month's own is later only
   after an approval recorded without a request (the owner's, when the roster was rebuilt from attendance). Before,
   the month's own approval was read only when no request had ever approved the month. */

/* ---------------------------------------------------------------- 7. where a month stands */
/* 102 (ROS-14): @CallerUserId - EMP_VIEW_ALL or the branch's manager.
   102 (ROS-7): the approval the month is measured against is the latest APPROVED request's (ROSTER_MONTH.ApprovedAt
   only for a month approved without a request). It used to be the LATEST request's: once a re-submission was
   rejected the month read "not changed since approval" while it still differed from what was signed, and Submit
   stayed off for good.
   - script 125: the approval measured against is the later of that request and the month's own approval. */
CREATE OR ALTER PROCEDURE [attendance].[usp_RosterMonth_Get]
    @BranchId INT, @MonthDate DATE,
    @CallerUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    IF @SeesAll = 0 AND NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId AND ManagerEmployeeId = @CallerEmp)
    BEGIN RAISERROR('You can only plan rosters for the branches you manage.', 16, 1); RETURN 1; END

    SET @MonthDate = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @NextMonth DATE = DATEADD(MONTH, 1, @MonthDate);

    DECLARE @OpenRid INT, @OpenStatus VARCHAR(20);
    SELECT TOP 1 @OpenRid = ri.RequestInstanceId, @OpenStatus = ri.[Status]
    FROM workflow.ROSTER_APPROVAL ra
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
    WHERE ra.BranchId = @BranchId AND ra.MonthDate = @MonthDate
      AND ri.[Status] IN ('Draft', 'Pending', 'OnHold')
    ORDER BY ri.RequestInstanceId DESC;

    DECLARE @ApprovedAt DATETIME2 = (
        SELECT TOP 1 ri.ClosedAt
        FROM workflow.ROSTER_APPROVAL ra
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
        WHERE ra.BranchId = @BranchId AND ra.MonthDate = @MonthDate AND ri.[Status] = 'Approved'
        ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC);
    /* script 125: the month's own approval counts when it is the later one (an approval recorded without a request) */
    DECLARE @MonthApprovedAt DATETIME2 = (SELECT ApprovedAt FROM attendance.ROSTER_MONTH
                                          WHERE BranchId = @BranchId AND MonthDate = @MonthDate AND [Status] = 'Approved');
    IF @ApprovedAt IS NULL OR @MonthApprovedAt > @ApprovedAt
        SET @ApprovedAt = @MonthApprovedAt;

    DECLARE @LastChanged DATETIME2 = (
        SELECT MAX(x.Utc) FROM (
            SELECT MAX(sa.ModifiedUtc) AS Utc
            FROM attendance.SHIFT_ASSIGNMENT sa
            WHERE hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate) = @BranchId      -- script 85 (D7): the branch of the DAY
              AND sa.WorkDate >= @MonthDate AND sa.WorkDate < @NextMonth
            UNION ALL
            SELECT LastChangedUtc FROM attendance.ROSTER_MONTH
            WHERE BranchId = @BranchId AND MonthDate = @MonthDate) x
        WHERE x.Utc IS NOT NULL);

    SELECT rm.RosterMonthId, rm.BranchId, rm.MonthDate, rm.[Status], rm.ApprovedAt,
           rm.RequestInstanceId, ri.[Status] AS RequestStatus,
           @OpenRid     AS OpenRequestId,
           @OpenStatus  AS OpenRequestStatus,
           @ApprovedAt  AS LastApprovedAt,
           CAST(CASE WHEN @ApprovedAt IS NULL THEN 0
                     WHEN @LastChanged > @ApprovedAt THEN 1 ELSE 0 END AS BIT) AS ChangedSinceApproval,
           @LastChanged AS LastChangedUtc,
           rm.RederivedAt                                   -- 102: when attendance was last derived again for the month
    FROM attendance.ROSTER_MONTH rm
    LEFT JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = rm.RequestInstanceId
    WHERE rm.BranchId = @BranchId AND rm.MonthDate = @MonthDate;
    RETURN 0;
END;
GO


/* ---------------------------------------------------------------- 8. putting a month up for approval */
/* Unchanged from 85 except:
   - 102 (WF-7 / ROS-14): the submitter must hold EMP_VIEW_ALL or manage the branch;
   - 102 (WF-7): the request stays filed against the submitter (RaisedBy = the caller, as before), but its
     BranchManager steps are resolved against the ROSTER'S branch. The engine resolves "branch manager" from the
     requester's own branch, so HR (or anybody based elsewhere) submitting a branch's month had it signed by the
     manager of their own branch. A step the engine resolved to somebody else is pointed at the roster branch's
     manager - pending, or skipped with the engine's own reasons when that post is vacant or is the requester - and
     the request moves to its first step still needing a signature (approved automatically when none is left).
     When the submitter belongs to the branch nothing changes: the engine already resolved it that way.
   - the one-open-request rule and the changed-since check run inside the transaction, under an application lock
     on the branch-month: two submissions at the same moment cannot both pass them;
   - 102 (ROS-7): the approval measured against is the latest APPROVED request's.
   - script 125: the approval measured against is the later of that request and the month's own approval. */
CREATE OR ALTER PROCEDURE [workflow].[usp_RosterApproval_Create]
    @EmployeeId     INT,
    @RaisedByUserId INT,
    @BranchId       INT,
    @MonthDate      DATE,           -- any day; normalised to the 1st
    @Title          NVARCHAR(150) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @msg NVARCHAR(400);
    SET @MonthDate = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @NextMonth DATE = DATEADD(MONTH, 1, @MonthDate);

    IF NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId)
    BEGIN RAISERROR('Branch not found.', 16, 1); RETURN 1; END

    DECLARE @SeesAll BIT, @CallerEmp INT;
    SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@RaisedByUserId);
    IF @SeesAll = 0 AND NOT EXISTS (SELECT 1 FROM hr.BRANCH WHERE BranchId = @BranchId AND ManagerEmployeeId = @CallerEmp)
    BEGIN RAISERROR('You can only plan rosters for the branches you manage.', 16, 1); RETURN 1; END

    IF NOT EXISTS (SELECT 1
                   FROM attendance.SHIFT_ASSIGNMENT sa
                   JOIN hr.EMPLOYEE e ON e.EmployeeId = sa.EmployeeId AND e.IsDeleted = 0
                   WHERE hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate) = @BranchId      -- script 85 (D7): the branch of the DAY
                     AND sa.WorkDate >= @MonthDate AND sa.WorkDate < @NextMonth)
    BEGIN
        SET @msg = N'No roster rows exist for that branch and month ' + NCHAR(8212) + N' build the roster first.';
        RAISERROR(@msg, 16, 1); RETURN 1;
    END

    BEGIN TRAN;

    DECLARE @lk INT, @LockName NVARCHAR(255) = CONCAT(N'workflow.roster-approval:', @BranchId, N':', CONVERT(CHAR(7), @MonthDate, 120));
    EXEC @lk = sp_getapplock @Resource = @LockName, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @lk < 0
    BEGIN ROLLBACK; RAISERROR('Another submission of this roster is in progress. Try again in a moment.', 16, 1); RETURN 1; END

    /* (a) one open request at a time */
    DECLARE @OpenRid INT = (
        SELECT TOP 1 ri.RequestInstanceId
        FROM workflow.ROSTER_APPROVAL ra WITH (UPDLOCK, HOLDLOCK)
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
        WHERE ra.BranchId = @BranchId AND ra.MonthDate = @MonthDate
          AND ri.[Status] IN ('Draft', 'Pending', 'OnHold')
        ORDER BY ri.RequestInstanceId DESC);
    IF @OpenRid IS NOT NULL
    BEGIN ROLLBACK; RAISERROR('This roster is already waiting for approval (request #%d).', 16, 1, @OpenRid); RETURN 1; END

    /* (b) after an approval, only a CHANGED roster may go up again (102, ROS-7: the latest APPROVED request) */
    DECLARE @ApprovedAt DATETIME2 = (
        SELECT TOP 1 ri.ClosedAt
        FROM workflow.ROSTER_APPROVAL ra
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = ra.RequestInstanceId
        WHERE ra.BranchId = @BranchId AND ra.MonthDate = @MonthDate AND ri.[Status] = 'Approved'
        ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC);
    /* script 125: the month's own approval counts when it is the later one (an approval recorded without a request) */
    DECLARE @MonthApprovedAt DATETIME2 = (SELECT ApprovedAt FROM attendance.ROSTER_MONTH
                                          WHERE BranchId = @BranchId AND MonthDate = @MonthDate AND [Status] = 'Approved');
    IF @ApprovedAt IS NULL OR @MonthApprovedAt > @ApprovedAt
        SET @ApprovedAt = @MonthApprovedAt;

    IF @ApprovedAt IS NOT NULL
    BEGIN
        DECLARE @Changed BIT = CASE WHEN EXISTS (
                SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                WHERE hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate) = @BranchId
                  AND sa.WorkDate >= @MonthDate AND sa.WorkDate < @NextMonth
                  AND sa.ModifiedUtc > @ApprovedAt)
            OR EXISTS (
                SELECT 1 FROM attendance.ROSTER_MONTH rm
                WHERE rm.BranchId = @BranchId AND rm.MonthDate = @MonthDate
                  AND rm.LastChangedUtc > @ApprovedAt)
            THEN 1 ELSE 0 END;
        IF @Changed = 0
        BEGIN
            ROLLBACK;
            DECLARE @When VARCHAR(20) = CONVERT(VARCHAR(11), @ApprovedAt, 106);   -- '19 Aug 2026'
            RAISERROR('This roster was approved on %s and has not changed since.', 16, 1, @When);
            RETURN 1;
        END
    END

    /* usp_Request_Submit returns SIX columns - the capture table must match. */
    DECLARE @T TABLE (RequestInstanceId    INT,
                      [Status]             VARCHAR(20),
                      CurrentStepNo        INT,
                      WorkflowDefinitionId INT,
                      WorkflowVersion      INT,
                      MinRequesterTier     INT);
    INSERT INTO @T
    EXEC workflow.usp_Request_Submit
         @RequestTypeCode = 'ROSTER_APPROVAL',
         @EmployeeId      = @EmployeeId,
         @RaisedByUserId  = @RaisedByUserId,
         @Title           = @Title;

    DECLARE @Rid INT = (SELECT TOP 1 RequestInstanceId FROM @T);
    IF @Rid IS NULL
    BEGIN ROLLBACK; RAISERROR('The workflow engine refused the submission.', 16, 1); RETURN 1; END

    INSERT INTO workflow.ROSTER_APPROVAL (RequestInstanceId, BranchId, MonthDate)
    VALUES (@Rid, @BranchId, @MonthDate);

    /* 102 (WF-7): the branch manager who signs is the ROSTER branch's */
    DECLARE @SubjectUser INT = (SELECT UserId FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId);
    DECLARE @MgrUser INT = (SELECT m.UserId
                            FROM hr.BRANCH b
                            JOIN hr.EMPLOYEE m ON m.EmployeeId = b.ManagerEmployeeId AND m.IsDeleted = 0
                            WHERE b.BranchId = @BranchId);
    DECLARE @fix TABLE (StepNo INT PRIMARY KEY, NewStatus VARCHAR(20) NOT NULL, NewReason NVARCHAR(300) NULL, WasStatus VARCHAR(20) NOT NULL);
    INSERT INTO @fix (StepNo, NewStatus, NewReason, WasStatus)
    SELECT si.StepNo,
           CASE WHEN @MgrUser IS NOT NULL AND @MgrUser <> ISNULL(@SubjectUser, -1) THEN 'Pending'
                WHEN si.FallbackRoleId IS NOT NULL THEN 'Pending'                      -- a deputy covers the step
                ELSE 'Skipped' END,
           CASE WHEN @MgrUser IS NOT NULL AND @MgrUser <> ISNULL(@SubjectUser, -1) THEN NULL
                WHEN si.FallbackRoleId IS NOT NULL THEN NULL
                WHEN @MgrUser IS NULL THEN N'No approver could be resolved (post vacant or no login).'
                ELSE N'Approver is the requester - nobody approves their own request.' END,
           si.[Status]
    FROM workflow.REQUEST_STEP_INSTANCE si
    WHERE si.RequestInstanceId = @Rid
      AND si.ApproverType = 'BranchManager'
      AND si.[Status] IN ('Pending', 'Skipped')
      AND ISNULL(si.ResolvedUserId, -1) <> ISNULL(@MgrUser, -1);
    IF EXISTS (SELECT 1 FROM @fix)
    BEGIN
        UPDATE si
        SET ResolvedUserId = @MgrUser, [Status] = f.NewStatus, SkipReason = f.NewReason
        FROM workflow.REQUEST_STEP_INSTANCE si
        JOIN @fix f ON f.StepNo = si.StepNo
        WHERE si.RequestInstanceId = @Rid;

        DELETE s
        FROM workflow.WORKFLOW_SIGNATURE s
        JOIN @fix f ON f.StepNo = s.StepNo
        WHERE s.RequestInstanceId = @Rid AND s.[Action] = 'Skipped' AND f.NewStatus <> 'Skipped';

        INSERT INTO workflow.WORKFLOW_SIGNATURE (RequestInstanceId, StepNo, [Action], ActedByUserId, Comment)
        SELECT @Rid, f.StepNo, 'Skipped', NULL, f.NewReason
        FROM @fix f
        WHERE f.NewStatus = 'Skipped' AND f.WasStatus <> 'Skipped';

        DECLARE @Next INT = (SELECT MIN(StepNo) FROM workflow.REQUEST_STEP_INSTANCE
                             WHERE RequestInstanceId = @Rid AND [Status] = 'Pending');
        IF @Next IS NULL
            UPDATE workflow.REQUEST_INSTANCE
            SET [Status] = 'Approved', CurrentStepNo = NULL, ClosedAt = ISNULL(ClosedAt, SYSUTCDATETIME()),
                ClosedReason = ISNULL(ClosedReason, 'Approved automatically: every step was skipped.')
            WHERE RequestInstanceId = @Rid;
        ELSE
            UPDATE workflow.REQUEST_INSTANCE
            SET [Status] = 'Pending', CurrentStepNo = @Next, ClosedAt = NULL, ClosedReason = NULL
            WHERE RequestInstanceId = @Rid;
    END

    /* month state, pointing at the live request. An APPROVED month stays Approved while the
       re-approval is open (75); anything else becomes PendingApproval. */
    MERGE attendance.ROSTER_MONTH AS t
    USING (SELECT @BranchId AS BranchId, @MonthDate AS MonthDate) AS s
       ON t.BranchId = s.BranchId AND t.MonthDate = s.MonthDate
    WHEN MATCHED THEN UPDATE SET [Status] = CASE WHEN t.[Status] = 'Approved' THEN 'Approved' ELSE 'PendingApproval' END,
                                 RequestInstanceId = @Rid
    WHEN NOT MATCHED THEN INSERT (BranchId, MonthDate, [Status], RequestInstanceId)
                          VALUES (s.BranchId, s.MonthDate, 'PendingApproval', @Rid);

    /* auto-approve path: effects again now that the payload exists (idempotent). The API re-derives the month
       afterwards (attendance.usp_Roster_RederiveForRequest), outside this transaction. */
    IF (SELECT [Status] FROM workflow.REQUEST_INSTANCE WHERE RequestInstanceId = @Rid) = 'Approved'
        EXEC workflow.usp_Request_ApplyApprovalEffects @RequestInstanceId = @Rid;

    COMMIT;

    SELECT ri.RequestInstanceId, ri.[Status], ri.CurrentStepNo
    FROM workflow.REQUEST_INSTANCE ri WHERE ri.RequestInstanceId = @Rid;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 10. the finish: derive again, excuse (the marker) */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_Finish
    @RebuildId    INT,
    @CallerUserId INT = NULL,
    @Quiet        BIT = 0          -- 1 = no result set (it captures attendance.usp_Anomaly_DecideAll with INSERT...EXEC, so
                                   -- it cannot itself be captured: trap 14 - read attendance.ROSTER_REBUILD instead)
AS
BEGIN
    /* script 125. For each branch-month of the commit that it approved or changed: attendance.usp_Roster_RederiveMonth
       (the days up to yesterday measured against the new roster; paid and manual days are skipped there). When the
       commit asked for it: attendance.usp_Anomaly_DecideAll 'Excuse' for each branch-month - every undecided late
       arrival, early departure and half-day absence of the month; missing punches have no minutes to excuse and are
       counted instead. Stamps the run and returns one row (none with @Quiet = 1). Safe to run again (the nightly safety net re-derives an
       approved month that was not derived since its approval). */
    SET NOCOUNT ON;
    DECLARE @Month DATE, @Excuse BIT, @MonthEnd DATE, @Ym CHAR(7), @Y INT, @Mo INT;
    SELECT @Month = MonthDate, @Excuse = ExcuseLateEarly FROM attendance.ROSTER_REBUILD WHERE RebuildId = @RebuildId;
    IF @Month IS NULL
    BEGIN RAISERROR('That roster rebuild was not found.', 16, 1); RETURN 1; END
    IF attendance.fn_RosterRebuild_May(@CallerUserId) = 0
    BEGIN RAISERROR('You do not have the permission to rebuild a roster from attendance.', 16, 1); RETURN 1; END
    SELECT @MonthEnd = EOMONTH(@Month), @Ym = CONVERT(CHAR(7), @Month, 120), @Y = YEAR(@Month), @Mo = MONTH(@Month);

    DECLARE @Note NVARCHAR(300) = CONCAT(N'Excused when the roster was rebuilt from attendance (#', @RebuildId, N').');
    DECLARE @Rederived INT = 0, @Excused INT = 0, @n INT, @rc INT, @B INT, @Rederive BIT;
    DECLARE @dec TABLE (Decided INT, Skipped INT, DaysRecomputed INT);

    BEGIN TRY
        DECLARE b_cur CURSOR LOCAL FAST_FORWARD FOR
            SELECT BranchId, CASE WHEN Approved = 1 OR DaysChanged > 0 THEN 1 ELSE 0 END
            FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId ORDER BY BranchId;
        OPEN b_cur; FETCH NEXT FROM b_cur INTO @B, @Rederive;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF @Rederive = 1
            BEGIN
                SET @n = 0;
                /* as the system (NULL): the commit checked the caller's branches; this only works out its own months */
                EXEC @rc = attendance.usp_Roster_RederiveMonth @BranchId = @B, @Year = @Y, @Month = @Mo,
                                                               @CallerUserId = NULL, @DaysRederived = @n OUTPUT;
                IF ISNULL(@rc, 0) <> 0 RAISERROR('The month could not be worked out again.', 16, 1);
                SET @Rederived += ISNULL(@n, 0);
            END
            IF @Excuse = 1
            BEGIN
                DELETE FROM @dec;
                INSERT INTO @dec (Decided, Skipped, DaysRecomputed)
                EXEC attendance.usp_Anomaly_DecideAll @PeriodYearMonth = @Ym, @Decision = 'Excuse', @BranchId = @B,
                                                      @Note = @Note, @DecidedByUserId = @CallerUserId;
                SET @Excused += ISNULL((SELECT SUM(Decided) FROM @dec), 0);
            END
            FETCH NEXT FROM b_cur INTO @B, @Rederive;
        END
        CLOSE b_cur; DEALLOCATE b_cur;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        IF CURSOR_STATUS('local', 'b_cur') >= 0 BEGIN CLOSE b_cur; DEALLOCATE b_cur; END
        ELSE IF CURSOR_STATUS('local', 'b_cur') = -1 DEALLOCATE b_cur;
        UPDATE attendance.ROSTER_REBUILD SET FinishError = LEFT(ERROR_MESSAGE(), 400) WHERE RebuildId = @RebuildId;
        THROW;
    END CATCH;

    /* what is left for a person on the branch-months of the commit (the branch of the day, as decide-all reads it) */
    DECLARE @LateEarlyLeft INT, @MissingLeft INT;
    SELECT @LateEarlyLeft = SUM(CASE WHEN an.[Type] IN ('LateArrival', 'EarlyDeparture', 'HalfDayAbsence') THEN 1 ELSE 0 END),
           @MissingLeft   = SUM(CASE WHEN an.[Type] = 'MissingPunch' THEN 1 ELSE 0 END)
    FROM attendance.ATTENDANCE_ANOMALY an
    JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
    JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId
    WHERE an.WorkDate BETWEEN @Month AND @MonthEnd AND an.Decision IS NULL
      AND ISNULL(a.BranchId, e.BranchId) IN (SELECT BranchId FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId);

    UPDATE attendance.ROSTER_REBUILD
    SET FinishedAtUtc = SYSUTCDATETIME(), DaysRederived = @Rederived, AnomaliesExcused = @Excused,
        LateEarlyLeft = ISNULL(@LateEarlyLeft, 0), MissingPunchesLeft = ISNULL(@MissingLeft, 0), FinishError = NULL
    WHERE RebuildId = @RebuildId;

    IF ISNULL(@Quiet, 0) = 0
        SELECT r.RebuildId, r.MonthDate, r.DaysChanged, r.DaysChosen, r.BranchesApproved, r.ExcuseLateEarly,
               r.DaysRederived, r.AnomaliesExcused, r.LateEarlyLeft, r.MissingPunchesLeft
        FROM attendance.ROSTER_REBUILD r WHERE r.RebuildId = @RebuildId;
    RETURN 0;
END;
GO

DECLARE @who NVARCHAR(MAX) = (SELECT STRING_AGG(r.Name, N', ') FROM security.[ROLE] r
                              JOIN security.ROLE_PERMISSION rp ON rp.RoleId = r.RoleId
                              JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId WHERE p.Code = 'ROSTER_REBUILD');
PRINT CONCAT('125_roster_rebuild_from_attendance.sql applied. Who may rebuild a month''s roster from attendance: ', ISNULL(@who, N'nobody yet'),
             ' (and Owner and Admin always). Change it on Security > Role permissions (card Attendance).');
GO
