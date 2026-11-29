/* ============================================================================
   125_roster_rebuild_from_attendance.sql - REBUILD A PAST MONTH'S ROSTER FROM ATTENDANCE (29 Nov 2026).

   THE OWNER'S REQUEST: "The roster for this month was not correct because it was the opening month of the business,
   so I want the roster to be edited according to the attendance in this month." November 2026 is the opening month:
   no branch's roster month is approved and no payroll run exists for it. The tool works for any month that has
   started (the days from the 1st to yesterday, Beirut), approved or not.

   WHAT EACH EMPLOYEE-DAY BECOMES (the people employed that day in that branch, branch of the day =
   hr.fn_EmployeeBranchOn; removed employees are left out, and so is anybody set to "No salary, attendance or roster",
   script 124 - see below):
     2 or more punches       a WORKING row on the branch's shift whose start (its hours in force that day,
                             attendance.fn_ShiftHoursOn) is nearest the first punch. A rest day that was worked, a
                             day with no row and a worked public holiday become working days the same way.
     exactly 1 punch         the same suggestion, listed for a person to confirm or change (any active shift - the
                             branch's are offered first - or a rest day). A choice made by an earlier rebuild is kept while
                             the day still has the same punch.
     the 1st's lone punch    early in the morning of the 1st, of a person who works nights, within OvernightAttributionHours
     from last month's night of the end of one of the branch's nights: probably the OUT of the night of the last day of
                             the month before, which this month cannot change (the night before the 1st keeps its row).
                             To confirm with a REST DAY suggested (PrevNightOut): the shift starting nearest the punch was a
                             morning the person never worked. The finish notes on the day's missing punch that it is a rest
                             day to enter on Daily attendance.
     the 1st worked, its     the same, and the 1st's next punch is within an hour of the start of one of the branch's nights:
     first punch from        the first punch is set aside as that night's OUT (as a night saved on the day before would take
     last month's night      it) and the 1st is read from its other punches, to confirm (PrevNightOutWorked). Left with the
                             1st, it made the 1st a 16-hour day and every night after it the same until a rest day. Once
                             saved, the 1st's record still holds the punch (the day before is not a night): the finish names
                             the day to check, leaves its excuses undone and notes it for HR.
     a night without its IN  a day with no punch of its own, of a person who works nights, before a day that begins
                             within an hour of the end of one of the branch's nights and either runs longer than the
                             branch's limit or holds that one punch alone: the punch is the night's OUT, the day a night
                             with one punch, to confirm (NightNoIn). Left alone, a forgotten IN turned the next day into a
                             16-hour morning, and every night after it the same until a rest day.
     a day too long          2 or more punches running longer than the branch's longest shift by more than 4 hours: to
                             confirm, like a one-punch day (LongDay: a double shift, or a night split the wrong way).
     no punch                a REST DAY (in the opening month: no absence, no deduction).
     left alone              days in a paid period, days with a manual attendance record, pinned days (auto-roster
                             "keep when regenerating"), days somebody decided by hand ("not on roster": dismissed as
                             not work, or added on a shift / as a rest day; a decision an earlier rebuild filed is not
                             one), public holidays without punches (no row, as the generators do), days outside the
                             employment.
     approved leave          a full-day leave (and a half-day leave without punches) keeps or gets a WORKING row
                             (rule D5): its own working shift, else the shift the person worked most that month, else
                             the branch's first shift. A half-day leave with punches is a working day on its shift.

   WHICH PUNCHES MAKE A DAY. Every punch of the device for the person (repeats inside PunchDebounceMinutes count once),
   given to a day by the rule attendance.fn_AttributedWorkDate applies to the SAVED roster - worked out here against
   the roster as it will be saved: a punch in the small hours belongs to the day before when that day's row (the
   suggestion, or the row a day left alone keeps) is a shift running past midnight, the punch is within
   OvernightAttributionHours of its end, and the person's OWN shift that morning does not keep it (a punch at or after
   its start, or nearer its start than the night's end, stays with the morning). That morning's shift depends on which
   punches stay with it, so every split is tried and only one that agrees with itself is kept (fewest one-punch days,
   then the morning's first punch nearest its shift start). DIFFERENT FROM THE SPEC, ON PURPOSE: the spec said to reuse
   the work date each attendance record carries; those dates were attributed with the roster being corrected (a night
   worked against a day shift was split into two one-punch days), so the punches are attributed again here. The
   production text of fn_AttributedWorkDate is not in the repository (the stand-in's is inferred), so after the finish
   attendance.fn_RosterRebuild_AttributionGaps asks the function itself, on the saved month: ROSTER_REBUILD.DaysToCheck
   counts the days that differ (0 expected), attendance.usp_RosterRebuild_CheckAttribution lists them.
   Two splits that both agree with themselves (a night that ends as the morning starts: 23:00-07:00, 07:00-15:00) are
   told apart first by the one that leaves no day too long.
   The branch's shifts: ALL of its staffing requirements (STAFFING_REQUIREMENT), the shifts rostered in it (this month
   and the two before) and the shifts its staff worked (ATTENDANCE_RECORD.RelatedShiftId) - a list from the first of
   these alone missed a shift people worked (a roster with no night made every night a morning and an evening) - and the
   active shifts the punches fit when no listed shift does ('Punches'); with none of those, every active shift. The
   preview names each shift's source.

   NEW OBJECTS
     permission ROSTER_REBUILD    "Rebuild a month's roster from attendance" (card Attendance), granted once, on
                                  creation, to Owner and Admin. Owner and Admin may always (the procedures also let
                                  them through by role).
     attendance.ROSTER_REBUILD          one row per commit: month, branch (NULL = every branch the caller sees), who,
                                        when, the plan's fingerprint, days changed, the choices, the excuse option,
                                        and what the finish did (DaysToCheck included). Never deleted.
     attendance.ROSTER_REBUILD_BRANCH   per commit and branch: the month's state before, whether this commit
                                        approved it (and when), days changed. Append-only.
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
                                        (PlanHash) or a row changed while it was being written; writes
                                        attendance.SHIFT_ASSIGNMENT directly (the paid-day and branch-scope checks
                                        kept; the open-request and approved-past locks of usp_Roster_AssertEditable
                                        are the ones this owner action skips); logs every day; files the decision of a
                                        "not on roster" day it adds (as the Roster page does); APPROVES the branch-month.
     attendance.usp_RosterRebuild_KeepApproval  @BranchId, @MonthDate -> the owner's approval stands after a reversal.
     attendance.fn_RosterRebuild_AttributionGaps / usp_RosterRebuild_CheckAttribution   the saved month checked
                                        against attendance.fn_AttributedWorkDate (read-only).
     attendance.usp_RosterRebuild_Finish   @RebuildId, @CallerUserId -> derives the months again
                                        (attendance.usp_Roster_RederiveMonth) and, when asked, excuses every late
                                        arrival, early departure and half-day absence of the month
                                        (attendance.usp_Anomaly_DecideAll, RUN not captured - trap 14; missing punches
                                        are not excused: they are counted); checks the attribution. Re-runnable: the
                                        API's "Try again" (POST api/roster/rebuild/{id}/finish) and the nightly net.
     attendance.usp_RosterRebuild_FinishPending   the nightly net: finishes every recent run whose finish never completed.
     attendance.ROSTER_REBUILD_CHECK    the days to check of a run, as its last finish found them (written again by each
                                        finish of the run).
     attendance.usp_RosterRebuild_GetDaysToCheck  @RebuildId, @CallerUserId -> those days named (who, which day, the
                                        punches before and now): the result lists them, each a link to Daily attendance.
   The Owner and Admin roles also get, ONCE per database and only where they lack them, the view permissions the two
   pages need: EMP_VIEW (the employee's page, where script 124's setting is), ATTENDANCE_VIEW (the Roster page, where the
   button is; the stand-in's Owner role had neither) and REPORT_VIEW, which every role holding ATTENDANCE_VIEW holds
   (script 103, QA3 PAY-12). Done when attendance.ROSTER_REBUILD_CHECK is created, and recorded on that table (the
   extended property MokaCo125ViewGrants), so a database that ran an earlier copy of 124 and 125 (which granted them
   only when each script's permission was first created) gets them once too, and a later run never undoes an
   administrator's removal.

   HOW THE MONTH IS APPROVED, AND WHY THIS WAY. Without a workflow request: ROSTER_MONTH.Status = 'Approved',
   ApprovedAt = the commit's moment (never earlier than the last row it wrote), RequestInstanceId = NULL; the commit
   and its branch rows (ROSTER_REBUILD_BRANCH.Approved, ApprovedAtUtc) say who approved and when. A request was not used
   because a request needs an employee to be filed against and the owner's and the admin's logins usually have none
   (the roster banner says so), a request approved with every step skipped would read as "approved automatically" in
   the requests hub, mail its outcome and could itself be retracted. What reads a month approved without a request
   keeps working: the day rule, the payroll short-day rule, the gaps, "not on roster" days and the nightly re-derive
   read ROSTER_MONTH.Status / ApprovedAt only. FOUR PROCEDURES ARE EDITED IN PLACE (section 12; their live text is kept,
   a block marked "script 125 (rebuild approval)" - or "script 125 (lone punch)" - is inserted - trap 13 / CON-7; the
   guard tries each edited text, rolled back, before anything is applied):
     attendance.usp_RosterMonth_Get (the banner) and workflow.usp_RosterApproval_Create (submitting again) measured
     "changed since approval" against the latest approved REQUEST and read the month's own approval only when no
     request ever approved it: a month approved by a request before the rebuild would have read "changed". They now
     take the later of the two while the month is Approved. A later change still marks the month changed and lets it
     be submitted again.
     workflow.usp_Reversal_UndoEffects (retract, reopen, withdraw of an approved request): a reversal of a request the
     month points at sets the month back to the approval still standing among the REQUESTS, else PendingApproval - it
     could not see the owner's approval, so taking back a roster request approved AFTER the rebuild left the month
     unapproved (the roster then ignored). It now calls attendance.usp_RosterRebuild_KeepApproval: the owner's latest
     approval stands like an approved request. A reversal of a request older than the rebuild never touches the month
     (the month no longer points at it).
     attendance.usp_Anomaly_Decide (a Correct ruling, script 100's body): a missing punch on a day with ONE punch takes
     a time entered before that punch as the IN and the punch as the OUT. A night whose IN punch is missing (NightNoIn,
     which the rebuild proposes) has its one punch, the next morning's, read as the IN (PunchDirectionMode Alternate):
     every out time HR could enter was refused, and only entering the whole day by hand fixed it. A second block, marked
     "script 125 (late arrival on a lone punch)" and inserted BEFORE that one, makes a Correct of such a day's LATE
     ARRIVAL (its one punch nearer the shift's end than its start, its missing punch undecided) the missing punch's
     Correct: the "late" IN is the missing IN. It replaced the punch with the time: no time out, nothing worked, both
     anomalies closed and nothing left to block payroll.

   The deploy guard (Scripts.Required): attendance.usp_RosterRebuild_GetDaysToCheck, the LAST object this script creates
   (an earlier copy of 125, from before the merge or before the review of 29 Nov, lacks it and reads as missing).
   PEOPLE SET TO "NO SALARY, ATTENDANCE OR ROSTER" (script 124, hr.EMPLOYEE.IsExempt) ARE NEVER REBUILT: the plan leaves
   them out, so the preview never lists them (their punches stay in RAW_DEVICE_LOG), a choice for one of their days is
   refused like any day that is not a one-punch day of the plan, the commit writes and logs nothing for them, and the
   attribution check never reads them. It has to: script 124's trigger attendance.trg_ShiftAssignment_NoExempt refuses
   a whole statement that adds a roster row for such a person, so one row of theirs would refuse the month.
   A later script that redefines one of the four edited procedures must keep its "script 125 (rebuild approval)" /
   "script 125 (lone punch)" / "script 125 (late arrival on a lone punch)" block, in that order in usp_Anomaly_Decide:
   the late arrival's block first (deploy/check-scripts.sql reads them; applying 125 again only re-inserts a missing
   block, it never replaces a body: a database with the copy of 125 from before the late arrival's block reads 125 as
   missing, and applying it again adds that block).

   Needs 96 (ROSTER_CELL), 101, 102, 108 (fn_UnrosteredDays), 117 (fn_ShiftHoursOn), 124 (IsExempt). Idempotent.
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
   OR OBJECT_ID('workflow.usp_Reversal_UndoEffects') IS NULL OR OBJECT_ID('attendance.fn_AttributedWorkDate') IS NULL
   OR COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NULL OR OBJECT_ID('attendance.trg_ShiftAssignment_NoExempt') IS NULL
BEGIN
    RAISERROR('125_roster_rebuild_from_attendance.sql: an earlier numbered script is missing here (96, 101, 102, 108, 117 or 124). Apply them first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* THE IN-PLACE EDITS (section 12), defined here so that the guard below can TRY each one first: the block inserted after
   the statement it is known by, CREATE made ALTER, and the text run inside a transaction that is rolled back. A text
   that would not compile here stops the script before anything is applied (a failure in section 12 used to leave the
   permission, the tables and the procedures saved without the marker). */
IF OBJECT_ID('tempdb..#rb125_patch') IS NOT NULL DROP PROCEDURE #rb125_patch;
IF OBJECT_ID('tempdb..#rb125_edit') IS NOT NULL DROP TABLE #rb125_edit;
GO
CREATE PROCEDURE #rb125_patch
    @Object NVARCHAR(256),
    @Anchor NVARCHAR(400),
    @Insert NVARCHAR(MAX),
    @Marker NVARCHAR(60),
    @Try    BIT = 0,           -- 1 = run the edited text in a transaction that is rolled back (the guard), 0 = apply it
    @TryFirst NVARCHAR(MAX) = NULL   -- with @Try = 1: run first in that transaction (a stand-in for what the block calls)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(@Object));
    IF @def IS NULL BEGIN RAISERROR('125: %s is missing. Nothing more was applied.', 16, 1, @Object); RETURN 1; END
    IF CHARINDEX(@Marker, @def) > 0
    BEGIN
        IF @Try = 0 PRINT CONCAT(@Object, ' already carries the block "', @Marker, '"');
        RETURN 0;
    END
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @Anchor, N''))) / DATALENGTH(@Anchor) <> 1
    BEGIN RAISERROR('125: the statement script 125 edits in %s is not there exactly once. Nothing more was applied; tell the developer.', 16, 1, @Object); RETURN 1; END

    DECLARE @at INT = CHARINDEX(@Anchor, @def) + DATALENGTH(@Anchor) / 2;
    SET @def = STUFF(@def, @at, 0, @Insert);

    /* the module's own CREATE: the first word after the leading blanks and comments (block comments nest) */
    DECLARE @i INT = 1, @len INT = DATALENGTH(@def) / 2, @depth INT;
    WHILE @i <= @len
    BEGIN
        IF SUBSTRING(@def, @i, 1) IN (NCHAR(32), NCHAR(9), NCHAR(10), NCHAR(13)) SET @i += 1;
        ELSE IF SUBSTRING(@def, @i, 2) = N'--'
        BEGIN
            SET @i = CHARINDEX(NCHAR(10), @def, @i);
            IF @i = 0 SET @i = @len + 1;
        END
        ELSE IF SUBSTRING(@def, @i, 2) = N'/*'
        BEGIN
            SELECT @depth = 1, @i += 2;
            WHILE @depth > 0 AND @i <= @len
            BEGIN
                IF SUBSTRING(@def, @i, 2) = N'/*' SELECT @depth += 1, @i += 2;
                ELSE IF SUBSTRING(@def, @i, 2) = N'*/' SELECT @depth -= 1, @i += 2;
                ELSE SET @i += 1;
            END
        END
        ELSE BREAK;
    END
    IF UPPER(SUBSTRING(@def, @i, 6)) <> N'CREATE' OR SUBSTRING(@def, @i + 6, 1) NOT IN (NCHAR(32), NCHAR(9), NCHAR(10), NCHAR(13))
    BEGIN RAISERROR('125: the text of %s does not start with CREATE. Nothing more was applied; tell the developer.', 16, 1, @Object); RETURN 1; END
    SET @def = STUFF(@def, @i, 6, N'ALTER');
    IF @Try = 1
    BEGIN
        DECLARE @why NVARCHAR(2048);
        BEGIN TRY
            BEGIN TRAN;
            IF @TryFirst IS NOT NULL EXEC sp_executesql @TryFirst;
            EXEC sp_executesql @def;
            ROLLBACK;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK;
            SET @why = ERROR_MESSAGE();
            RAISERROR('125: %s, with script 125''s block inserted, does not compile here (%s). Nothing was applied; tell the developer.', 16, 1, @Object, @why);
            RETURN 1;
        END CATCH;
        RETURN 0;
    END
    EXEC sp_executesql @def;
    PRINT CONCAT(@Object, ': the block "', @Marker, '" inserted');
    RETURN 0;
END;
GO

/* PRODUCTION HOLDS OBJECTS THE REPOSITORY NEVER HAD. An object that already carries one of this script's names must be
   this script's own (a table with a column of ours, a module whose text says "script 125"). The four procedures it
   edits in place (section 12) must hold, exactly once, the statement its block goes after - or already carry the
   block. Anything else stops the script here, naming it, with nothing applied. */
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
    (N'attendance.usp_RosterRebuild_KeepApproval', NULL),
    (N'attendance.fn_RosterRebuild_AttributionGaps', NULL),
    (N'attendance.usp_RosterRebuild_CheckAttribution', NULL),
    (N'attendance.usp_RosterRebuild_Finish', NULL),
    (N'attendance.usp_RosterRebuild_FinishPending', NULL),
    (N'attendance.ROSTER_REBUILD_CHECK', N'SavedPunches'),
    (N'attendance.usp_RosterRebuild_GetDaysToCheck', NULL);
SELECT @foreign = STRING_AGG(o.Name, N', ')
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND COL_LENGTH(o.Name, o.OwnColumn) IS NULL)
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 125%'));

/* the edits of section 12: the procedure, the statement the block goes after, what the block reads, its parameters,
   the block's marker and the block itself (kept in #rb125_edit for section 12) */
DECLARE @nl NCHAR(1) = NCHAR(10);
CREATE TABLE #rb125_edit (Seq INT NOT NULL PRIMARY KEY, Name NVARCHAR(128) NOT NULL, Anchor NVARCHAR(400) NOT NULL, Needs NVARCHAR(200) NOT NULL,
                          Params NVARCHAR(400) NOT NULL, Marker NVARCHAR(60) NOT NULL, InsertText NVARCHAR(MAX) NOT NULL,
                          TryFirst NVARCHAR(MAX) NULL);
DECLARE @Measure NVARCHAR(MAX) = CONCAT(@nl,
    N'    /* script 125 (rebuild approval): the month''s own approval counts when it is the later one (the owner''s, recorded', @nl,
    N'       without a request when the roster was rebuilt from attendance) */', @nl,
    N'    DECLARE @rb125MonthAt DATETIME2 = (SELECT ApprovedAt FROM attendance.ROSTER_MONTH', @nl,
    N'                                       WHERE BranchId = @BranchId AND MonthDate = @MonthDate AND [Status] = ''Approved'');', @nl,
    N'    IF @rb125MonthAt > @ApprovedAt SET @ApprovedAt = @rb125MonthAt;');
DECLARE @Keep NVARCHAR(MAX) = CONCAT(@nl,
    N'            /* script 125 (rebuild approval): the owner''s approval recorded when the roster was rebuilt from attendance', @nl,
    N'               stands like an approved request */', @nl,
    N'            EXEC attendance.usp_RosterRebuild_KeepApproval @BranchId = @RaBranch, @MonthDate = @RaMonth;');
DECLARE @Lone NVARCHAR(MAX) = CONCAT(@nl,
    N'        /* script 125 (lone punch): a missing punch on a day with ONE punch takes the time entered on the side the time', @nl,
    N'           order gives it - before that punch it is the IN and the punch the OUT. A night whose IN punch is missing has', @nl,
    N'           its one punch, the next morning''s, read as the IN; every out time HR could enter was refused. */', @nl,
    N'        IF @Type = ''MissingPunch'' AND (@In IS NULL OR @Out IS NULL) AND COALESCE(@In, @Out) IS NOT NULL', @nl,
    N'            SELECT @NewIn  = CASE WHEN @CorrectedTimeUtc < COALESCE(@In, @Out) THEN @CorrectedTimeUtc ELSE COALESCE(@In, @Out) END,', @nl,
    N'                   @NewOut = CASE WHEN @CorrectedTimeUtc < COALESCE(@In, @Out) THEN COALESCE(@In, @Out) ELSE @CorrectedTimeUtc END;');
/* inserted right after the same statement as @Lone, AFTER it is applied: so it runs before @Lone, which then takes the
   time as the IN and the punch as the OUT. The shift and the side are read as the Anomalies page reads them (its
   loneSide): the one punch nearer the shift's end than its start is the day's OUT. */
DECLARE @LateLone NVARCHAR(MAX) = CONCAT(@nl,
    N'        /* script 125 (late arrival on a lone punch): a LATE ARRIVAL corrected on a day with ONE punch, nearer the shift''s', @nl,
    N'           end than its start, and an undecided missing punch: the punch is the day''s OUT (a night whose IN punch is', @nl,
    N'           missing has its one punch, the next morning''s, read as the IN, "late" by the whole night), so the time is the', @nl,
    N'           missing IN and the ruling is the missing punch''s Correct, exactly (the next block takes the time as the IN and', @nl,
    N'           the punch as the OUT). It replaced the punch with the time: no time out, nothing worked, both closed. */', @nl,
    N'        IF @Type = ''LateArrival'' AND (@In IS NULL OR @Out IS NULL) AND COALESCE(@In, @Out) IS NOT NULL', @nl,
    N'        BEGIN', @nl,
    N'            DECLARE @rb125Missing BIGINT = NULL, @rb125Start DATETIME2 = NULL, @rb125End DATETIME2 = NULL;', @nl,
    N'            SELECT TOP (1) @rb125Missing = m.AnomalyId,', @nl,
    N'                   @rb125Start = COALESCE(m.ShiftStartUtc, la.ShiftStartUtc), @rb125End = COALESCE(m.ShiftEndUtc, la.ShiftEndUtc)', @nl,
    N'            FROM attendance.ATTENDANCE_ANOMALY m', @nl,
    N'            JOIN attendance.ATTENDANCE_ANOMALY la ON la.AnomalyId = @AnomalyId', @nl,
    N'            WHERE m.AttendanceId = @AttId AND m.[Type] = ''MissingPunch'' AND m.Decision IS NULL', @nl,
    N'            ORDER BY m.AnomalyId;', @nl,
    N'            IF @rb125Missing IS NOT NULL', @nl,
    N'               AND ABS(DATEDIFF(SECOND, COALESCE(@In, @Out), @rb125End)) < ABS(DATEDIFF(SECOND, COALESCE(@In, @Out), @rb125Start))', @nl,
    N'                SELECT @AnomalyId = @rb125Missing, @Type = ''MissingPunch'';', @nl,
    N'        END');
INSERT INTO #rb125_edit (Seq, Name, Anchor, Needs, Params, Marker, InsertText, TryFirst) VALUES
    (1, N'attendance.usp_RosterMonth_Get', N'ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC);', N'DECLARE @ApprovedAt DATETIME2',
     N'@BranchId,@MonthDate,@CallerUserId', N'script 125 (rebuild approval)', @Measure, NULL),
    (2, N'workflow.usp_RosterApproval_Create', N'ORDER BY ri.ClosedAt DESC, ri.RequestInstanceId DESC);', N'DECLARE @ApprovedAt DATETIME2',
     N'@EmployeeId,@RaisedByUserId,@BranchId,@MonthDate,@Title', N'script 125 (rebuild approval)', @Measure, NULL),
    (3, N'workflow.usp_Reversal_UndoEffects', N'WHERE BranchId = @RaBranch AND MonthDate = @RaMonth;', N'UPDATE attendance.ROSTER_MONTH',
     N'@RequestInstanceId', N'script 125 (rebuild approval)', @Keep,
     /* the procedure its block calls is created later (section 9): a stand-in for the trial, rolled back with it */
     N'IF OBJECT_ID(''attendance.usp_RosterRebuild_KeepApproval'') IS NULL
           EXEC (N''CREATE PROCEDURE attendance.usp_RosterRebuild_KeepApproval @BranchId INT, @MonthDate DATE AS RETURN 0;'');'),
    (4, N'attendance.usp_Anomaly_Decide', N'ELSE SET @NewOut = @CorrectedTimeUtc;', N'DECLARE @NewIn DATETIME2 = @In, @NewOut DATETIME2 = @Out;',
     N'@AnomalyId,@Decision,@CorrectedTimeUtc,@Note,@DecidedByUserId', N'script 125 (lone punch)', @Lone, NULL),
    (5, N'attendance.usp_Anomaly_Decide', N'ELSE SET @NewOut = @CorrectedTimeUtc;', N'DECLARE @NewIn DATETIME2 = @In, @NewOut DATETIME2 = @Out;',
     N'@AnomalyId,@Decision,@CorrectedTimeUtc,@Note,@DecidedByUserId', N'script 125 (late arrival on a lone punch)', @LateLone, NULL);
SELECT @foreign = CONCAT(@foreign, CASE WHEN @foreign IS NULL THEN N'' ELSE N', ' END,
                         STRING_AGG(CONCAT(x.Name, N' (not the version script 125 knows)'), N', '))
FROM (SELECT e.Name
      FROM #rb125_edit e
      CROSS APPLY (SELECT ISNULL(OBJECT_DEFINITION(OBJECT_ID(e.Name)), N'') AS Def) d
      WHERE CHARINDEX(e.Marker, d.Def) = 0
        AND (   (DATALENGTH(d.Def) - DATALENGTH(REPLACE(d.Def, e.Anchor, N''))) / DATALENGTH(e.Anchor) <> 1
             OR CHARINDEX(e.Needs, d.Def) = 0
             OR CHARINDEX(e.Needs, d.Def) > CHARINDEX(e.Anchor, d.Def)
             OR ISNULL((SELECT STRING_AGG(name, N',') WITHIN GROUP (ORDER BY parameter_id) FROM sys.parameters
                        WHERE object_id = OBJECT_ID(e.Name)), N'') <> e.Params)) x
HAVING COUNT(*) > 0;

/* each edit tried before anything is applied (rolled back): its text must compile with the block in it */
IF NULLIF(@foreign, N'') IS NULL
BEGIN
    DECLARE @rc INT = 0, @Name NVARCHAR(128), @Anchor NVARCHAR(400), @Insert NVARCHAR(MAX), @Marker NVARCHAR(60), @TryFirst NVARCHAR(MAX);
    DECLARE t_cur CURSOR LOCAL STATIC FOR SELECT Name, Anchor, InsertText, Marker, TryFirst FROM #rb125_edit ORDER BY Seq;
    OPEN t_cur; FETCH NEXT FROM t_cur INTO @Name, @Anchor, @Insert, @Marker, @TryFirst;
    WHILE @@FETCH_STATUS = 0 AND @rc = 0
    BEGIN
        EXEC @rc = #rb125_patch @Object = @Name, @Anchor = @Anchor, @Insert = @Insert, @Marker = @Marker, @Try = 1, @TryFirst = @TryFirst;
        FETCH NEXT FROM t_cur INTO @Name, @Anchor, @Insert, @Marker, @TryFirst;
    END
    CLOSE t_cur; DEALLOCATE t_cur;
    IF @rc <> 0 SET NOEXEC ON;
END

IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('125_roster_rebuild_from_attendance.sql: this database has object(s) this script would replace or edit that are not the ones it knows: %s. Nothing was applied; tell the developer.', 16, 1, @foreign);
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
    /* the view permissions the two pages need are granted with the days-to-check table (section 2), once */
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
        FinishError        NVARCHAR(400) NULL,
        DaysToCheck        INT           NULL                   -- days the attendance places punches on differently from the plan
    );
    PRINT 'table attendance.ROSTER_REBUILD created';
END
IF COL_LENGTH('attendance.ROSTER_REBUILD', 'DaysToCheck') IS NULL
BEGIN
    ALTER TABLE attendance.ROSTER_REBUILD ADD DaysToCheck INT NULL;
    PRINT 'column attendance.ROSTER_REBUILD.DaysToCheck added';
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
/* the days to check of a run, as its last finish found them (attendance.fn_RosterRebuild_AttributionGaps): written
   again by each finish of the run, so not append-only - the result names them, a count alone did not say which */
IF OBJECT_ID('attendance.ROSTER_REBUILD_CHECK') IS NULL
BEGIN
    CREATE TABLE attendance.ROSTER_REBUILD_CHECK (
        RebuildId    INT  NOT NULL,
        EmployeeId   INT  NOT NULL,
        WorkDate     DATE NOT NULL,
        BranchId     INT  NOT NULL,
        PlanPunches  INT  NOT NULL,      -- the punches the preview gave the day
        SavedPunches INT  NOT NULL,      -- the punches the attendance gives it on the saved roster
        CONSTRAINT PK_ROSTER_REBUILD_CHECK PRIMARY KEY (RebuildId, EmployeeId, WorkDate)
    );
    PRINT 'table attendance.ROSTER_REBUILD_CHECK created';
END
/* THE VIEW PERMISSIONS THE TWO PAGES NEED, granted ONCE to the Owner and Admin roles where they lack them: EMP_VIEW (the
   employee's page, where script 124's setting is - the stand-in's Owner role had EMP_VIEW_ALL but not EMP_VIEW),
   ATTENDANCE_VIEW (the Roster page, where the rebuild's button is) and REPORT_VIEW, which every role holding
   ATTENDANCE_VIEW holds (script 103, QA3 PAY-12). Earlier copies of 124 and 125 granted them only when each script's
   permission was first created, so a database that ran one of those copies never got them; done now with the newest
   table and recorded on it (the extended property MokaCo125ViewGrants): never again, so an administrator's removal
   stands. */
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties
               WHERE class = 1 AND major_id = OBJECT_ID('attendance.ROSTER_REBUILD_CHECK') AND minor_id = 0 AND name = N'MokaCo125ViewGrants')
BEGIN
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r
    JOIN security.PERMISSION p ON p.Code IN ('EMP_VIEW', 'ATTENDANCE_VIEW', 'REPORT_VIEW')
    WHERE r.Name IN (N'Owner', N'Admin')
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('EMP_VIEW, ATTENDANCE_VIEW and REPORT_VIEW (the employee''s page, the Roster page): ', @@ROWCOUNT,
                 ' grant(s) made now to the roles Owner and Admin that lacked them (once per database)');
    EXEC sys.sp_addextendedproperty @name = N'MokaCo125ViewGrants', @value = N'the view grants of script 125 were made',
         @level0type = N'SCHEMA', @level0name = N'attendance', @level1type = N'TABLE', @level1name = N'ROSTER_REBUILD_CHECK';
END
ELSE PRINT 'the view permissions of the two pages were granted once already (left as they are)';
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
/* A table function with statements of its own (an inline one recomputed the lists for every pair of punches: 40 s for
   60 people). An earlier copy of this script made it inline, and an inline function cannot be altered into another
   kind: that copy is dropped first (nothing refers to it WITH SCHEMABINDING). */
IF OBJECTPROPERTY(OBJECT_ID('attendance.fn_RosterRebuild_BranchShifts'), 'IsInlineFunction') = 1
    DROP FUNCTION attendance.fn_RosterRebuild_BranchShifts;
GO
CREATE OR ALTER FUNCTION attendance.fn_RosterRebuild_BranchShifts (@BranchId INT, @MonthDate DATE)
RETURNS @out TABLE (ShiftId INT NOT NULL PRIMARY KEY, Source VARCHAR(10) NOT NULL)
AS
BEGIN
    /* script 125: the shifts a rebuilt day of the branch may get, active ones only. ALL of: the branch's staffing
       requirements, the shifts rostered in it (the month and the two before, branch of the day) and the shifts its
       staff worked (ATTENDANCE_RECORD.RelatedShiftId, same months) - Source names the first of these that lists the
       shift. A list from one source only missed a shift people really worked (a roster with no night: every night was
       rebuilt as a morning and an evening). To these come the active shifts the punches fit when no listed shift does
       ('Punches'): at least two pairs of consecutive punches of the branch's staff that month, in within an hour of the
       shift's start and out within two hours of its end, that fit none of the listed shifts so (a night nobody ever
       rostered). With nothing listed at all: every active shift ('Active'). Somebody set to "No salary, attendance or
       roster" (script 124) counts in none of the sources: the rows of his paid months, which the setting keeps, would
       otherwise add a shift only he worked (offered first, suggested, the longest shift of the day-too-long limit). */
    DECLARE @From DATE = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @MonthEnd DATE = EOMONTH(@From);
    DECLARE @Back DATE = DATEADD(MONTH, -2, @From);

    DECLARE @lst TABLE (ShiftId INT PRIMARY KEY, Rk INT NOT NULL);
    INSERT INTO @lst (ShiftId, Rk)
    SELECT x.ShiftId, MIN(x.Rk)
    FROM (SELECT sr.ShiftId, 1 AS Rk
          FROM attendance.STAFFING_REQUIREMENT sr
          WHERE sr.BranchId = @BranchId AND sr.IsActive = 1
          UNION ALL
          SELECT sa.ShiftId, 2
          FROM attendance.SHIFT_ASSIGNMENT sa
          WHERE sa.IsRestDay = 0 AND sa.ShiftId IS NOT NULL AND sa.WorkDate >= @Back AND sa.WorkDate <= @MonthEnd
            AND hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate) = @BranchId
            AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE e WHERE e.EmployeeId = sa.EmployeeId AND e.IsExempt = 1)   -- script 124
          UNION ALL
          SELECT ar.RelatedShiftId, 3
          FROM attendance.ATTENDANCE_RECORD ar
          WHERE ar.BranchId = @BranchId AND ar.RelatedShiftId IS NOT NULL AND ar.WorkDate >= @Back AND ar.WorkDate <= @MonthEnd
            AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE e WHERE e.EmployeeId = ar.EmployeeId AND e.IsExempt = 1)) x
    JOIN attendance.SHIFT s ON s.ShiftId = x.ShiftId AND s.IsActive = 1
    GROUP BY x.ShiftId;

    IF NOT EXISTS (SELECT 1 FROM @lst)
    BEGIN
        INSERT INTO @out (ShiftId, Source) SELECT ShiftId, 'Active' FROM attendance.SHIFT WHERE IsActive = 1;
        RETURN;
    END
    INSERT INTO @out (ShiftId, Source)
    SELECT ShiftId, CASE Rk WHEN 1 THEN 'Staffing' WHEN 2 THEN 'Roster' ELSE 'Worked' END FROM @lst;

    /* the pairs: each punch of the branch's staff that month (and the two mornings after it) with the person's next one */
    DECLARE @pair TABLE (EmployeeId INT NOT NULL, T1 DATETIME2 NOT NULL, T2 DATETIME2 NOT NULL, PRIMARY KEY (EmployeeId, T1, T2));
    INSERT INTO @pair (EmployeeId, T1, T2)
    SELECT DISTINCT x.EmployeeId, x.T1, x.T2
    FROM (SELECT r.EmployeeId, r.PunchTimeUtc AS T1,
                 LEAD(r.PunchTimeUtc) OVER (PARTITION BY r.EmployeeId ORDER BY r.PunchTimeUtc, r.RawLogId) AS T2
          FROM attendance.RAW_DEVICE_LOG r
          JOIN hr.EMPLOYEE e ON e.EmployeeId = r.EmployeeId AND e.IsDeleted = 0 AND ISNULL(e.IsExempt, 0) = 0
          WHERE r.PunchTimeUtc >= CAST(@From AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @MonthEnd) AS DATETIME2)) x
    WHERE x.T2 IS NOT NULL AND hr.fn_EmployeeBranchOn(x.EmployeeId, CAST(x.T1 AS DATE)) = @BranchId;
    IF NOT EXISTS (SELECT 1 FROM @pair) RETURN;

    /* every active shift's start and end on each day of the month (its hours in force that day) */
    DECLARE @sh TABLE (ShiftId INT NOT NULL, D DATE NOT NULL, S DATETIME2 NOT NULL, E DATETIME2 NOT NULL, Listed BIT NOT NULL,
                       PRIMARY KEY (D, ShiftId));
    DECLARE @D DATE = @From;
    WHILE @D <= DATEADD(DAY, 1, @MonthEnd)
    BEGIN
        INSERT INTO @sh (ShiftId, D, S, E, Listed)
        SELECT s.ShiftId, @D, x.S,
               DATEADD(MINUTE, DATEDIFF(MINUTE, h.StartTime, h.EndTime)
                               + CASE WHEN h.CrossesMidnight = 1 OR h.EndTime <= h.StartTime THEN 1440 ELSE 0 END, x.S),
               CASE WHEN EXISTS (SELECT 1 FROM @lst l WHERE l.ShiftId = s.ShiftId) THEN 1 ELSE 0 END
        FROM attendance.SHIFT s
        CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @D) h
        CROSS APPLY (SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.StartTime), CAST(@D AS DATETIME2)) AS S) x
        WHERE s.IsActive = 1 AND h.StandardMinutes > 0;
        SET @D = DATEADD(DAY, 1, @D);
    END

    /* a pair fits a shift: in within 60 minutes of its start, out within 120 of its end. The shifts that fit best the
       pairs no listed shift fits, twice or more, are the branch's too */
    INSERT INTO @out (ShiftId, Source)
    SELECT f.ShiftId, 'Punches'
    FROM (SELECT p.EmployeeId, p.T1, sh.ShiftId,
                 MAX(CAST(sh.Listed AS INT)) OVER (PARTITION BY p.EmployeeId, p.T1) AS AnyListed,
                 ROW_NUMBER() OVER (PARTITION BY p.EmployeeId, p.T1
                                    ORDER BY ABS(DATEDIFF(MINUTE, sh.S, p.T1)) + ABS(DATEDIFF(MINUTE, sh.E, p.T2)), sh.ShiftId) AS rn
          FROM @pair p
          JOIN @sh sh ON sh.D = CAST(p.T1 AS DATE)
          WHERE ABS(DATEDIFF(MINUTE, sh.S, p.T1)) <= 60 AND ABS(DATEDIFF(MINUTE, sh.E, p.T2)) <= 120) f
    WHERE f.rn = 1 AND f.AnyListed = 0
    GROUP BY f.ShiftId
    HAVING COUNT(*) >= 2;
    RETURN;
END;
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
    NightNoIn        BIT          NOT NULL DEFAULT 0,    -- a night whose IN punch is missing: its one punch is the next morning's
    PrevNightOutPunch DATETIME2   NULL,                  -- the 1st only: its first punch, set aside as last month's night's out
    PlanHash         VARCHAR(64)  NULL,                  -- the same on every row: the fingerprint of the whole plan
    PRIMARY KEY (EmployeeId, WorkDate)
)
AS
BEGIN
    /* script 125. Read-only. The days from the 1st of @MonthDate's month to min(yesterday in Beirut, its last day), of
       the branch @BranchId (NULL = every active branch the caller may see: EMP_VIEW_ALL, or the branches they manage).
       Reasons: Paid, Manual, Pinned, Dismissed, Decided, Holiday, NoShift (left alone); Leave, HalfDayLeave;
       Worked, OtherShift, WorkedRestDay, WorkedNoRow, WorkedHoliday (2+ punches); to confirm: OnePunch, NightNoIn (one
       punch, early the next morning: a night whose IN is missing), PrevNightOut (the 1st's one punch, early in the
       morning, of a night worker: the out of last month's last night, a rest day suggested), PrevNightOutWorked (the 1st
       worked too: its first punch is that out, set aside - PrevNightOutPunch - and the day read from the others) and
       LongDay (punches running
       longer than any of the branch's shifts by more than 4 hours - a double shift, or a night split the wrong way);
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

    /* the branch's shifts; Rk 1 = only the punches fit it (two shifts starting as near: the listed one) */
    DECLARE @bs TABLE (BranchId INT NOT NULL, ShiftId INT NOT NULL, Rk INT NOT NULL, PRIMARY KEY (BranchId, ShiftId));
    INSERT INTO @bs (BranchId, ShiftId, Rk)
    SELECT b.BranchId, s.ShiftId, MIN(CASE WHEN s.Source = 'Punches' THEN 1 ELSE 0 END)
    FROM @br b CROSS APPLY attendance.fn_RosterRebuild_BranchShifts(b.BranchId, @From) s
    GROUP BY b.BranchId, s.ShiftId;

    /* a day longer than this is to confirm (LongDay): the branch's longest shift (break included) and 4 hours more */
    DECLARE @lim TABLE (BranchId INT PRIMARY KEY, LimitMin INT NOT NULL);
    INSERT INTO @lim (BranchId, LimitMin)
    SELECT bs.BranchId, MAX(h.StandardMinutes + h.BreakMinutes) + 240
    FROM @bs bs CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @From) h
    GROUP BY bs.BranchId;

    /* rule D5's last fallback: the branch's first shift (its earliest start) */
    DECLARE @bf TABLE (BranchId INT PRIMARY KEY, ShiftId INT NOT NULL);
    INSERT INTO @bf (BranchId, ShiftId)
    SELECT x.BranchId, x.ShiftId
    FROM (SELECT bs.BranchId, bs.ShiftId, ROW_NUMBER() OVER (PARTITION BY bs.BranchId ORDER BY h.StartTime, bs.ShiftId) AS rn
          FROM @bs bs CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @From) h) x
    WHERE x.rn = 1;

    DECLARE @days TABLE (D DATE PRIMARY KEY);
    DECLARE @Cal DATE = @From;
    WHILE @Cal <= @To BEGIN INSERT INTO @days (D) VALUES (@Cal); SET @Cal = DATEADD(DAY, 1, @Cal); END

    /* the employee-days: employed that day, not removed, not set to "No salary, attendance or roster" (script 124: no
       roster at all - the preview, the commit and the attribution check all read this plan, and the roster trigger
       would refuse the whole commit for one row of theirs), in a branch of the plan that day */
    INSERT INTO @plan (EmployeeId, WorkDate, BranchId)
    SELECT e.EmployeeId, d.D, x.BranchId
    FROM hr.EMPLOYEE e
    JOIN @days d ON d.D >= e.HireDate AND d.D <= ISNULL(e.TerminationDate, '99991231')
    CROSS APPLY (SELECT hr.fn_EmployeeBranchOn(e.EmployeeId, d.D) AS BranchId) x
    WHERE e.IsDeleted = 0
      AND ISNULL(e.IsExempt, 0) = 0                                    -- script 124: exempt people are never rebuilt
      AND x.BranchId IN (SELECT BranchId FROM @br);
    IF NOT EXISTS (SELECT 1 FROM @plan) RETURN;

    /* ---- the day as it stands, and what keeps a day as it is (read BEFORE the punches: a day left alone keeps its
            row, and that row - not a suggestion - is what the overnight rule reads once the roster is saved) ---- */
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
        /* a person's own decision; a decision an earlier rebuild filed for a day it added is not one (the day is
           simply worked out again from its punches) */
        Decided = CASE WHEN pl.CurExists = 1 AND EXISTS (
                           SELECT 1 FROM attendance.UNROSTERED_DAY_DECISION u
                           WHERE u.EmployeeId = pl.EmployeeId AND u.WorkDate = pl.WorkDate AND u.IsCurrent = 1
                             AND ISNULL(u.Note, N'') NOT LIKE N'Roster rebuilt from attendance (#%'
                             AND ((u.Decision = 'Shift' AND pl.CurIsRestDay = 0 AND u.ShiftId = pl.CurShiftId)
                                  OR (u.Decision = 'RestDay' AND pl.CurIsRestDay = 1))) THEN 1 ELSE 0 END
    FROM @plan pl;

    /* a "not on roster" day dismissed as not work (and still answering the same punches) - only an approved month has them */
    IF EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
               WHERE rm.MonthDate = @From AND rm.[Status] = 'Approved' AND rm.BranchId IN (SELECT BranchId FROM @br))
        UPDATE pl SET Dismissed = 1
        FROM @plan pl
        JOIN attendance.fn_UnrosteredDays(@From, @To) u ON u.EmployeeId = pl.EmployeeId AND u.WorkDate = pl.WorkDate AND u.IsDismissed = 1;

    /* ---- the punches: every device punch of these people from the day before the 1st to the morning after the last day ---- */
    DECLARE @p TABLE (EmployeeId INT NOT NULL, RawLogId BIGINT NOT NULL, T DATETIME2 NOT NULL, CalDay DATE NOT NULL,
                      Kept BIT NOT NULL DEFAULT 1, Assigned DATE NULL, PRIMARY KEY (EmployeeId, T, RawLogId));
    INSERT INTO @p (EmployeeId, RawLogId, T, CalDay)
    SELECT r.EmployeeId, r.RawLogId, r.PunchTimeUtc, CAST(r.PunchTimeUtc AS DATE)
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId IN (SELECT DISTINCT EmployeeId FROM @plan)
      AND r.PunchTimeUtc >= CAST(DATEADD(DAY, -1, @From) AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @To) AS DATETIME2);

    /* a repeat inside the debounce window counts once (as the day rule keeps only the first press of a group) */
    UPDATE p SET Kept = CASE WHEN x.Prev IS NULL OR DATEDIFF(SECOND, x.Prev, p.T) > @DebounceSec THEN 1 ELSE 0 END
    FROM @p p
    JOIN (SELECT EmployeeId, RawLogId, T, LAG(T) OVER (PARTITION BY EmployeeId ORDER BY T, RawLogId) AS Prev FROM @p) x
      ON x.EmployeeId = p.EmployeeId AND x.RawLogId = p.RawLogId AND x.T = p.T;

    /* ---- which day each punch belongs to: attendance.fn_AttributedWorkDate's rule, applied to the roster AS REBUILT.
       A punch of day N belongs to day N-1 when N-1's saved row is a shift that runs past midnight (attendance.SHIFT's
       hours, as that function reads them), the punch is within @Hours of that shift's end, and N's own saved shift
       does not keep it (a punch at or after N's start is N's; before it, N keeps a punch nearer its start than the
       night's end). Every person of the plan has a row here for every day from the day before the 1st to the day
       after the last. What the saved row will be:
         Kept = 1        the row does not follow the punches: a day left alone keeps its row (paid, manual, pinned,
                         dismissed, decided), approved leave keeps or gets a working row (its own, else the branch's
                         first shift), a day outside the plan (another branch, before the hire, the day before the 1st,
                         the day after the last) keeps its row - PunchedShiftId (with punches), EmptyShiftId (without);
         Kept = 0        with punches: the branch's shift starting nearest the day's first punch (the suggestion);
                         without: EmptyShiftId (a holiday keeps its row, a half-day leave gets a working row, any
                         other day becomes a rest day: none).
       N's own shift depends on which of the small-hours punches stay with it, so every split is tried (the night takes
       the first K of them) and only a split that agrees with itself is kept: the rule, run against the shift N gets
       with that split, gives the night exactly those K punches. Among those: the fewest one-punch days, then N's first
       punch nearest its shift's start, then the smallest K. (Approved leave reads its own shift or the branch's first
       one here; rule D5 may give it the shift the person worked most - attendance.fn_RosterRebuild_AttributionGaps
       checks the saved month against the function itself afterwards.) ---- */
    DECLARE @w TABLE (WorkDate DATE NOT NULL, EmployeeId INT NOT NULL, BranchId INT NULL, Kept BIT NOT NULL,
                      PunchedShiftId INT NULL, EmptyShiftId INT NULL, FirstCand DATETIME2 NULL, SugShiftId INT NULL,
                      AttrShiftId INT NULL, AttrEnd DATETIME2 NULL,
                      MayRest BIT NOT NULL DEFAULT 0,       -- without a punch the day becomes a rest day
                      Hyp TINYINT NOT NULL DEFAULT 0,       -- tried as a night whose IN punch is missing (1, 2: see below)
                      NightNoIn BIT NOT NULL DEFAULT 0,     -- ... and kept as one
                      PRIMARY KEY (WorkDate, EmployeeId));
    INSERT INTO @w (WorkDate, EmployeeId, BranchId, Kept, PunchedShiftId, EmptyShiftId, MayRest)
    SELECT pl.WorkDate, pl.EmployeeId, pl.BranchId,
           CASE WHEN pl.Paid = 1 OR pl.IsManual = 1 OR pl.Pinned = 1 OR pl.Dismissed = 1 OR pl.Decided = 1 OR pl.OnLeave = 1 THEN 1 ELSE 0 END,
           CASE WHEN pl.Paid = 1 OR pl.IsManual = 1 OR pl.Pinned = 1 OR pl.Dismissed = 1 OR pl.Decided = 1 THEN c.Cur
                WHEN pl.OnLeave = 1 THEN COALESCE(c.Cur, bf.ShiftId) END,
           CASE WHEN pl.Paid = 1 OR pl.IsManual = 1 OR pl.Pinned = 1 OR pl.Dismissed = 1 OR pl.Decided = 1 OR pl.Holiday = 1 THEN c.Cur
                WHEN pl.OnLeave = 1 OR pl.HalfDayLeave = 1 THEN COALESCE(c.Cur, bf.ShiftId) END,
           CASE WHEN pl.Paid = 1 OR pl.IsManual = 1 OR pl.Pinned = 1 OR pl.Dismissed = 1 OR pl.Decided = 1 OR pl.OnLeave = 1
                     OR pl.Holiday = 1 OR pl.HalfDayLeave = 1 THEN 0 ELSE 1 END
    FROM @plan pl
    LEFT JOIN @bf bf ON bf.BranchId = pl.BranchId
    CROSS APPLY (SELECT CASE WHEN pl.CurExists = 1 AND pl.CurIsRestDay = 0 THEN pl.CurShiftId END AS Cur) c;

    INSERT INTO @w (WorkDate, EmployeeId, BranchId, Kept, PunchedShiftId, EmptyShiftId)
    SELECT d.D, e.EmployeeId, NULL, 1, s.ShiftId, s.ShiftId
    FROM (SELECT DISTINCT EmployeeId FROM @plan) e
    CROSS JOIN (SELECT DATEADD(DAY, -1, @From) AS D UNION SELECT D FROM @days UNION SELECT DATEADD(DAY, 1, @To)) d
    OUTER APPLY (SELECT CASE WHEN sa.IsRestDay = 0 THEN sa.ShiftId END AS ShiftId FROM attendance.SHIFT_ASSIGNMENT sa
                 WHERE sa.EmployeeId = e.EmployeeId AND sa.WorkDate = d.D) s
    WHERE NOT EXISTS (SELECT 1 FROM @plan pl WHERE pl.EmployeeId = e.EmployeeId AND pl.WorkDate = d.D);

    /* the people who work nights: two or more pairs of punches that month, in within an hour of one of the branch's
       nights' start and out within two hours of its end the next morning (only their days are tried for a missing IN:
       a double shift from 07:00 to 23:00 after a rest day looks like a night's out and the next night's in) */
    DECLARE @nw TABLE (EmployeeId INT PRIMARY KEY);
    INSERT INTO @nw (EmployeeId)
    SELECT x.EmployeeId
    FROM (SELECT p.EmployeeId, p.T, LEAD(p.T) OVER (PARTITION BY p.EmployeeId ORDER BY p.T, p.RawLogId) AS T2
          FROM @p p WHERE p.Kept = 1) x
    WHERE x.T2 IS NOT NULL
      AND EXISTS (SELECT 1 FROM @plan pl
                  JOIN @bs bs ON bs.BranchId = pl.BranchId
                  JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId AND s.CrossesMidnight = 1
                  WHERE pl.EmployeeId = x.EmployeeId AND pl.WorkDate = CAST(x.T AS DATE)
                    AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.StartTime), CAST(CAST(x.T AS DATE) AS DATETIME2)), x.T)) <= 60
                    AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.EndTime),
                                                     CAST(DATEADD(DAY, 1, CAST(x.T AS DATE)) AS DATETIME2)), x.T2)) <= 120)
    GROUP BY x.EmployeeId
    HAVING COUNT(*) >= 2;

    DECLARE @wp TABLE (EmployeeId INT NOT NULL, Seq INT NOT NULL, T DATETIME2 NOT NULL, PRIMARY KEY (EmployeeId, Seq));
    DECLARE @k TABLE (EmployeeId INT NOT NULL, K INT NOT NULL, N INT NOT NULL, F DATETIME2 NULL, R INT NOT NULL, Own INT NOT NULL,
                      ShiftId INT NULL, TS DATETIME2 NULL, Ok BIT NOT NULL DEFAULT 0, Ones INT NOT NULL DEFAULT 0,
                      Dist INT NOT NULL DEFAULT 0, Long INT NOT NULL DEFAULT 0, NextNight BIT NOT NULL DEFAULT 0,
                      PRIMARY KEY (EmployeeId, K));
    DECLARE @ch TABLE (EmployeeId INT PRIMARY KEY, K INT NOT NULL);
    DECLARE @pn TABLE (EmployeeId INT PRIMARY KEY, T DATETIME2 NOT NULL, NextT DATETIME2 NOT NULL);   -- the 1st's punch set aside

    DECLARE @D DATE = DATEADD(DAY, -1, @From), @Next DATE;
    WHILE @D <= @To
    BEGIN
        SET @Next = DATEADD(DAY, 1, @D);

        /* the day's first punch still free, and the branch's shift that starts nearest it (as near: the listed one) */
        UPDATE w SET FirstCand = (SELECT MIN(p.T) FROM @p p
                                  WHERE p.EmployeeId = w.EmployeeId AND p.CalDay = @D AND p.Assigned IS NULL AND p.Kept = 1)
        FROM @w w WHERE w.WorkDate = @D;

        UPDATE w SET SugShiftId = s.ShiftId
        FROM @w w
        CROSS APPLY (SELECT TOP 1 bs.ShiftId
                     FROM @bs bs
                     CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @D) h
                     WHERE bs.BranchId = w.BranchId AND h.StandardMinutes > 0
                     ORDER BY ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.StartTime), CAST(@D AS DATETIME2)), w.FirstCand)),
                              bs.Rk, h.StandardMinutes DESC, bs.ShiftId) s
        WHERE w.WorkDate = @D AND w.FirstCand IS NOT NULL AND w.BranchId IS NOT NULL;

        /* the day keeps the punches still free on its own date */
        UPDATE p SET Assigned = @D FROM @p p WHERE p.CalDay = @D AND p.Assigned IS NULL;

        /* the row the day will be saved with, and the end of its shift when that runs past midnight */
        UPDATE w SET AttrShiftId = CASE WHEN w.FirstCand IS NULL THEN w.EmptyShiftId
                                        WHEN w.Kept = 1 THEN w.PunchedShiftId ELSE w.SugShiftId END
        FROM @w w WHERE w.WorkDate = @D;
        UPDATE w SET AttrEnd = DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.EndTime), CAST(@Next AS DATETIME2))
        FROM @w w JOIN attendance.SHIFT s ON s.ShiftId = w.AttrShiftId AND s.CrossesMidnight = 1
        WHERE w.WorkDate = @D;

        /* THE 1st'S FIRST PUNCH FROM LAST MONTH'S NIGHT, THE 1st WORKED TOO: the day before the 1st is not saved as a night
           (that month is not rebuilt here), the person works nights (@nw), the 1st is a day the plan works out, its first
           punch is within @Hours of the end of one of the branch's nights (as PrevNightOut's, below) and its next punch
           within an hour of the start of one of them: the out of last month's last night, then the IN of the 1st's own
           night. Left with the 1st, that punch made the 1st a day from 06:05 to 21:55, the next morning's out went to the
           2nd, and every night after it was read the same way round until a rest day (verification of 29 Nov: on
           1 December every night worker who worked both 31 October and 1 November, unless October's roster has that
           night). The punch (and its repeats) is set aside as the day before's - as a night saved there would take it -
           and the 1st is read from its other punches, to confirm (PrevNightOutWorked). The 1st's lone punch (nothing
           after it that day) stays the 1st's: PrevNightOut, below. */
        IF @D = DATEADD(DAY, -1, @From)
        BEGIN
            INSERT INTO @pn (EmployeeId, T, NextT)
            SELECT w.EmployeeId, a.F1, b.F2
            FROM @w w
            JOIN @w f ON f.WorkDate = @Next AND f.EmployeeId = w.EmployeeId AND f.Kept = 0 AND f.BranchId IS NOT NULL
            CROSS APPLY (SELECT MIN(q.T) AS F1 FROM @p q WHERE q.EmployeeId = w.EmployeeId AND q.CalDay = @Next AND q.Kept = 1) a
            CROSS APPLY (SELECT MIN(q.T) AS F2 FROM @p q WHERE q.EmployeeId = w.EmployeeId AND q.CalDay = @Next AND q.Kept = 1 AND q.T > a.F1) b
            WHERE w.WorkDate = @D AND w.AttrEnd IS NULL AND b.F2 IS NOT NULL
              AND w.EmployeeId IN (SELECT EmployeeId FROM @nw)
              AND EXISTS (SELECT 1 FROM @bs bs
                          JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId AND s.CrossesMidnight = 1
                          WHERE bs.BranchId = f.BranchId
                            AND a.F1 <= DATEADD(HOUR, @Hours, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.EndTime), CAST(@Next AS DATETIME2))))
              AND EXISTS (SELECT 1 FROM @bs bs
                          JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId AND s.CrossesMidnight = 1
                          WHERE bs.BranchId = f.BranchId
                            AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.StartTime), CAST(@Next AS DATETIME2)), b.F2)) <= 60);
            UPDATE p SET Assigned = @D
            FROM @p p JOIN @pn n ON n.EmployeeId = p.EmployeeId
            WHERE p.CalDay = @Next AND p.Assigned IS NULL AND p.T >= n.T AND p.T < n.NextT;
        END

        /* A NIGHT WHOSE IN PUNCH IS MISSING: a day without a punch of its own that would become a rest day, of a person
           who works nights (@nw), before a day whose first punch is within an hour of the end of one of the branch's
           nights - that punch may be the night's OUT - and whose punches either (1) run longer than the branch's limit
           (left alone, the next day became a 16-hour morning, and every night after it the same until a rest day) or (2)
           are that one punch alone (two INs missing in a row, or the night before a rest day). The night is tried like a
           saved one below and kept only when the split agrees with itself, the night takes nothing but punches within an
           hour of its end, and the next day then either (1) starts within an hour of a night's start (out in the morning,
           in again at night) or (2) has no punch left. The day is then one punch to confirm. */
        UPDATE w SET Hyp = CASE WHEN nx.C = 1 THEN 2 ELSE 1 END, AttrShiftId = n.ShiftId, AttrEnd = n.EndAt
        FROM @w w
        JOIN @lim lm ON lm.BranchId = w.BranchId
        CROSS APPLY (SELECT MIN(p.T) AS F, MAX(p.T) AS L, COUNT(*) AS C FROM @p p
                     WHERE p.EmployeeId = w.EmployeeId AND p.CalDay = @Next AND p.Assigned IS NULL AND p.Kept = 1) nx
        CROSS APPLY (SELECT TOP 1 s.ShiftId, e.EndAt
                     FROM @bs bs
                     JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId AND s.CrossesMidnight = 1
                     CROSS APPLY (SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.EndTime), CAST(@Next AS DATETIME2)) AS EndAt) e
                     WHERE bs.BranchId = w.BranchId AND ABS(DATEDIFF(MINUTE, e.EndAt, nx.F)) <= 60
                     ORDER BY ABS(DATEDIFF(MINUTE, e.EndAt, nx.F)), bs.Rk, s.ShiftId) n
        WHERE w.WorkDate = @D AND w.FirstCand IS NULL AND w.Kept = 0 AND w.MayRest = 1 AND w.AttrEnd IS NULL
          AND w.EmployeeId IN (SELECT EmployeeId FROM @nw)
          AND nx.F IS NOT NULL AND (nx.C = 1 OR DATEDIFF(MINUTE, nx.F, nx.L) > lm.LimitMin);

        /* a night: the small hours of the next day it may take (kept punches within @Hours of its end) */
        DELETE FROM @wp;
        INSERT INTO @wp (EmployeeId, Seq, T)
        SELECT p.EmployeeId, ROW_NUMBER() OVER (PARTITION BY p.EmployeeId ORDER BY p.T, p.RawLogId), p.T
        FROM @p p
        JOIN @w w ON w.WorkDate = @D AND w.EmployeeId = p.EmployeeId AND w.AttrEnd IS NOT NULL
        WHERE p.CalDay = @Next AND p.Assigned IS NULL AND p.Kept = 1 AND p.T <= DATEADD(HOUR, @Hours, w.AttrEnd);

        IF EXISTS (SELECT 1 FROM @wp)
        BEGIN
            /* each split K (the night takes the first K): the next day's first punch, its punches left, the night's own */
            DELETE FROM @k;
            INSERT INTO @k (EmployeeId, K, N, F, R, Own)
            SELECT w.EmployeeId, v.K, c.N,
                   CASE WHEN v.K < c.N THEN (SELECT x.T FROM @wp x WHERE x.EmployeeId = w.EmployeeId AND x.Seq = v.K + 1) ELSE r.FirstAfter END,
                   r.Cnt, o.Cnt
            FROM @w w
            CROSS APPLY (SELECT COUNT(*) AS N FROM @wp x WHERE x.EmployeeId = w.EmployeeId) c
            CROSS APPLY (SELECT 0 AS K UNION ALL SELECT x.Seq FROM @wp x WHERE x.EmployeeId = w.EmployeeId) v
            CROSS APPLY (SELECT MIN(p.T) AS FirstAfter, COUNT(*) AS Cnt FROM @p p
                         WHERE p.EmployeeId = w.EmployeeId AND p.CalDay = @Next AND p.Assigned IS NULL AND p.Kept = 1
                           AND p.T > DATEADD(HOUR, @Hours, w.AttrEnd)) r
            CROSS APPLY (SELECT COUNT(*) AS Cnt FROM @p p WHERE p.EmployeeId = w.EmployeeId AND p.Assigned = @D AND p.Kept = 1) o
            WHERE w.WorkDate = @D AND c.N > 0;

            /* the shift the next day is saved with under that split, and its start (attendance.SHIFT, as the function reads it) */
            UPDATE k SET ShiftId = CASE WHEN k.F IS NULL THEN nx.EmptyShiftId WHEN nx.Kept = 1 THEN nx.PunchedShiftId ELSE sg.ShiftId END
            FROM @k k
            JOIN @w nx ON nx.WorkDate = @Next AND nx.EmployeeId = k.EmployeeId
            OUTER APPLY (SELECT TOP 1 bs.ShiftId
                         FROM @bs bs
                         CROSS APPLY attendance.fn_ShiftHoursOn(bs.ShiftId, @Next) h
                         WHERE k.F IS NOT NULL AND nx.Kept = 0 AND bs.BranchId = nx.BranchId AND h.StandardMinutes > 0
                         ORDER BY ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), h.StartTime), CAST(@Next AS DATETIME2)), k.F)),
                                  bs.Rk, h.StandardMinutes DESC, bs.ShiftId) sg;
            UPDATE k SET TS = DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.StartTime), CAST(@Next AS DATETIME2)),
                         NextNight = ISNULL(s.CrossesMidnight, 0)
            FROM @k k JOIN attendance.SHIFT s ON s.ShiftId = k.ShiftId;

            /* the split agrees with itself when the rule, against that shift, takes punch K and leaves punch K+1. Long: a
               day of the split (the next day with the punches it keeps, or the night up to its last punch) that runs longer
               than the branch's limit - two splits that both agree with themselves are told apart by it first (a night
               that ends as the morning starts: 23:00-07:00 then 07:00-15:00) */
            UPDATE k SET
                Ok = CASE WHEN (k.K = 0 OR k.TS IS NULL
                                OR (a.T < k.TS AND (a.T <= w.AttrEnd OR DATEDIFF(SECOND, a.T, k.TS) >= DATEDIFF(SECOND, w.AttrEnd, a.T))))
                           AND (k.K = k.N OR NOT (k.TS IS NULL
                                OR (b.T < k.TS AND (b.T <= w.AttrEnd OR DATEDIFF(SECOND, b.T, k.TS) >= DATEDIFF(SECOND, w.AttrEnd, b.T)))))
                          THEN 1 ELSE 0 END,
                Ones = CASE WHEN k.Own + k.K = 1 THEN 1 ELSE 0 END + CASE WHEN k.N - k.K + k.R = 1 THEN 1 ELSE 0 END,
                Dist = CASE WHEN k.F IS NULL OR k.TS IS NULL THEN 0 ELSE ABS(DATEDIFF(MINUTE, k.F, k.TS)) END,
                Long = CASE WHEN lm.LimitMin IS NOT NULL AND k.N - k.K + k.R >= 2 AND DATEDIFF(MINUTE, k.F, nl.L) > lm.LimitMin THEN 1 ELSE 0 END
                     + CASE WHEN lm.LimitMin IS NOT NULL AND k.K > 0 AND DATEDIFF(MINUTE, ow.F, a.T) > lm.LimitMin THEN 1 ELSE 0 END
            FROM @k k
            JOIN @w w ON w.WorkDate = @D AND w.EmployeeId = k.EmployeeId
            LEFT JOIN @w nw ON nw.WorkDate = @Next AND nw.EmployeeId = k.EmployeeId
            LEFT JOIN @lim lm ON lm.BranchId = COALESCE(w.BranchId, nw.BranchId)
            LEFT JOIN @wp a ON a.EmployeeId = k.EmployeeId AND a.Seq = k.K
            LEFT JOIN @wp b ON b.EmployeeId = k.EmployeeId AND b.Seq = k.K + 1
            OUTER APPLY (SELECT MAX(p.T) AS L FROM @p p
                         WHERE p.EmployeeId = k.EmployeeId AND p.CalDay = @Next AND p.Assigned IS NULL AND p.Kept = 1) nl
            OUTER APPLY (SELECT MIN(p.T) AS F FROM @p p WHERE p.EmployeeId = k.EmployeeId AND p.Assigned = @D AND p.Kept = 1) ow;

            /* the split chosen for each person: one that agrees with itself - no day too long, the fewest one-punch days,
               the next day's first punch nearest its shift's start, the smallest K */
            DELETE FROM @ch;
            INSERT INTO @ch (EmployeeId, K)
            SELECT x.EmployeeId, x.K
            FROM (SELECT EmployeeId, K, ROW_NUMBER() OVER (PARTITION BY EmployeeId ORDER BY Long, Ones, Dist, K) AS rn
                  FROM @k WHERE Ok = 1) x
            WHERE x.rn = 1;

            /* a night tried for a missing IN stays one only as described above; otherwise the day is left as it was */
            DELETE ch
            FROM @ch ch
            JOIN @w w ON w.WorkDate = @D AND w.EmployeeId = ch.EmployeeId AND w.Hyp > 0
            LEFT JOIN @k k ON k.EmployeeId = ch.EmployeeId AND k.K = ch.K
            LEFT JOIN @wp a1 ON a1.EmployeeId = ch.EmployeeId AND a1.Seq = 1
            LEFT JOIN @wp ak ON ak.EmployeeId = ch.EmployeeId AND ak.Seq = ch.K
            WHERE ch.K = 0
               OR DATEDIFF(MINUTE, w.AttrEnd, a1.T) < -60 OR DATEDIFF(MINUTE, w.AttrEnd, ak.T) > 60
               OR (w.Hyp = 1 AND (k.NextNight = 0 OR k.TS IS NULL OR k.F IS NULL OR ABS(DATEDIFF(MINUTE, k.F, k.TS)) > 60))
               OR (w.Hyp = 2 AND k.F IS NOT NULL);
            UPDATE w SET NightNoIn = 1, SugShiftId = w.AttrShiftId
            FROM @w w JOIN @ch ch ON ch.EmployeeId = w.EmployeeId
            WHERE w.WorkDate = @D AND w.Hyp > 0;

            /* the night takes its punches (the repeats of the last one too); no split agreeing with itself: none */
            UPDATE p SET Assigned = @D
            FROM @p p
            JOIN @ch ch ON ch.EmployeeId = p.EmployeeId AND ch.K > 0
            JOIN @w w ON w.WorkDate = @D AND w.EmployeeId = p.EmployeeId
            LEFT JOIN @wp b ON b.EmployeeId = ch.EmployeeId AND b.Seq = ch.K + 1
            WHERE p.CalDay = @Next AND p.Assigned IS NULL AND p.T <= DATEADD(HOUR, @Hours, w.AttrEnd)
              AND (b.T IS NULL OR p.T < b.T);
        END

        /* a night tried for a missing IN that was not kept leaves no trace */
        UPDATE @w SET AttrShiftId = NULL, AttrEnd = NULL WHERE WorkDate = @D AND Hyp > 0 AND NightNoIn = 0;

        SET @D = @Next;
    END

    UPDATE pl SET PunchCount = x.C, FirstPunch = x.F, LastPunch = x.L, SuggestedShiftId = w.SugShiftId, NightNoIn = w.NightNoIn
    FROM @plan pl
    JOIN @w w ON w.WorkDate = pl.WorkDate AND w.EmployeeId = pl.EmployeeId
    CROSS APPLY (SELECT COUNT(*) AS C, MIN(p.T) AS F, MAX(p.T) AS L FROM @p p
                 WHERE p.EmployeeId = pl.EmployeeId AND p.Assigned = pl.WorkDate AND p.Kept = 1) x;
    UPDATE pl SET PrevNightOutPunch = n.T
    FROM @plan pl JOIN @pn n ON n.EmployeeId = pl.EmployeeId
    WHERE pl.WorkDate = @From;

    /* a day to confirm keeps what an earlier rebuild set for it, while nothing moved since (same punches, same row) */
    UPDATE pl SET PrevChoice = 1
    FROM @plan pl
    CROSS APPLY (SELECT TOP 1 rd.Reason, rd.PunchCount, rd.FirstPunch, rd.AfterShiftId, rd.AfterIsRestDay
                 FROM attendance.ROSTER_REBUILD_DAY rd
                 WHERE rd.EmployeeId = pl.EmployeeId AND rd.WorkDate = pl.WorkDate
                 ORDER BY rd.RebuildDayId DESC) rd
    WHERE pl.PunchCount >= 1 AND pl.CurExists = 1
      AND rd.Reason IN ('OnePunch', 'NightNoIn', 'PrevNightOut', 'PrevNightOutWorked', 'LongDay')
      AND rd.PunchCount = pl.PunchCount AND rd.FirstPunch = pl.FirstPunch
      AND rd.AfterIsRestDay = pl.CurIsRestDay AND ISNULL(rd.AfterShiftId, -1) = ISNULL(pl.CurShiftId, -1);

    /* rule D5's other fallback: the shift the person worked most that month */
    DECLARE @mw TABLE (EmployeeId INT PRIMARY KEY, ShiftId INT NOT NULL);
    INSERT INTO @mw (EmployeeId, ShiftId)
    SELECT x.EmployeeId, x.ShiftId
    FROM (SELECT EmployeeId, SuggestedShiftId AS ShiftId,
                 ROW_NUMBER() OVER (PARTITION BY EmployeeId ORDER BY COUNT(*) DESC, SuggestedShiftId) AS rn
          FROM @plan WHERE PunchCount >= 2 AND SuggestedShiftId IS NOT NULL
          GROUP BY EmployeeId, SuggestedShiftId) x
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

    /* the 1st worked, its first punch set aside as last month's night's out (above): to confirm, the shift its other
       punches fit suggested (PrevNightOutWorked). Once saved, the 1st's record still holds that punch - the day before
       is not a night - so the finish names the day to check and notes it for HR (or last month's last day is saved as a
       night first, and the month rebuilt again) */
    UPDATE @plan SET Reason = 'PrevNightOutWorked', NeedsConfirm = 1, NewExists = 1,
        NewShiftId = CASE WHEN PrevChoice = 1 THEN CurShiftId ELSE SuggestedShiftId END,
        NewIsRestDay = CASE WHEN PrevChoice = 1 THEN CurIsRestDay ELSE 0 END
    WHERE Reason = '' AND PrevNightOutPunch IS NOT NULL AND PunchCount >= 1 AND SuggestedShiftId IS NOT NULL;

    /* punches running longer than any of the branch's shifts by more than 4 hours: to confirm (a double shift, or a
       night split the wrong way - the person knows) */
    UPDATE pl SET Reason = 'LongDay', NeedsConfirm = 1, NewExists = 1,
        NewShiftId = CASE WHEN pl.PrevChoice = 1 THEN pl.CurShiftId ELSE pl.SuggestedShiftId END,
        NewIsRestDay = CASE WHEN pl.PrevChoice = 1 THEN pl.CurIsRestDay ELSE 0 END
    FROM @plan pl
    JOIN @lim lm ON lm.BranchId = pl.BranchId
    WHERE pl.Reason = '' AND pl.PunchCount >= 2 AND pl.SuggestedShiftId IS NOT NULL
      AND DATEDIFF(MINUTE, pl.FirstPunch, pl.LastPunch) > lm.LimitMin;

    UPDATE @plan SET NewExists = 1, NewIsRestDay = 0, NewShiftId = SuggestedShiftId,
        Reason = CASE WHEN Holiday = 1 THEN 'WorkedHoliday'
                      WHEN CurExists = 0 THEN 'WorkedNoRow'
                      WHEN CurIsRestDay = 1 THEN 'WorkedRestDay'
                      WHEN CurShiftId = SuggestedShiftId THEN 'Worked'
                      ELSE 'OtherShift' END
    WHERE Reason = '' AND PunchCount >= 2 AND SuggestedShiftId IS NOT NULL;

    /* THE 1st'S ONE PUNCH, EARLY IN THE MORNING, OF A PERSON WHO WORKS NIGHTS (@nw), within @Hours of the end of one of
       the branch's nights: probably the OUT of the night of the last day of the month before, which this plan cannot
       change (the night before the 1st keeps its row; saved as a night, it would have taken the punch). To confirm with
       a REST DAY suggested (PrevNightOut): the shift starting nearest the punch is a morning the person never worked,
       and keeping it gave a working day with a missing punch. Like any rest day picked for a day with a punch, the
       punch stays: the day is then entered as a rest day on Daily attendance (or the month before is rebuilt first). */
    UPDATE pl SET Reason = 'PrevNightOut', NeedsConfirm = 1, NewExists = 1,
        NewShiftId = CASE WHEN pl.PrevChoice = 1 THEN pl.CurShiftId END,
        NewIsRestDay = CASE WHEN pl.PrevChoice = 1 THEN pl.CurIsRestDay ELSE 1 END
    FROM @plan pl
    WHERE pl.Reason = '' AND pl.WorkDate = @From AND pl.PunchCount = 1 AND pl.NightNoIn = 0
      AND CAST(pl.FirstPunch AS DATE) = @From
      AND pl.EmployeeId IN (SELECT EmployeeId FROM @nw)
      AND EXISTS (SELECT 1 FROM @bs bs
                  JOIN attendance.SHIFT s ON s.ShiftId = bs.ShiftId AND s.CrossesMidnight = 1
                  WHERE bs.BranchId = pl.BranchId
                    AND pl.FirstPunch <= DATEADD(HOUR, @Hours, DATEADD(MINUTE, DATEDIFF(MINUTE, CAST('00:00' AS TIME), s.EndTime),
                                                                       CAST(@From AS DATETIME2))));

    UPDATE @plan SET Reason = CASE WHEN NightNoIn = 1 THEN 'NightNoIn' ELSE 'OnePunch' END, NeedsConfirm = 1, NewExists = 1,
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
                                          CONVERT(VARCHAR(27), FirstPunch, 126), ',', CONVERT(VARCHAR(27), LastPunch, 126), ',', Reason, ',',
                                          CONVERT(VARCHAR(27), PrevNightOutPunch, 126)) AS NVARCHAR(MAX)), N'|')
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
    /* script 125. Five result sets: 1 the summary (PlanHash goes back with the commit), 2 the branches, 3 the employees
       (PunchedDays 0 = no punch all month: not on the fingerprint device?), 4 the days, 5 per branch every active shift
       with its Source: the branch's shifts (Staffing, Roster, Worked, Punches or Active - what a day may be given) and
       the others ('Other': the picker of a day to confirm offers them after the branch's). */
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
           SUM(CASE WHEN p.CurExists = 0 AND p.Changed = 1 THEN 1 ELSE 0 END) AS DaysAdded,
           SUM(CASE WHEN p.PunchCount > 0 THEN 1 ELSE 0 END) AS PunchedDays
    FROM #rb125_plan p
    JOIN hr.EMPLOYEE e ON e.EmployeeId = p.EmployeeId
    GROUP BY p.EmployeeId, e.FullName, p.BranchId
    ORDER BY e.FullName, p.EmployeeId, p.BranchId;

    /* 4. the days */
    SELECT EmployeeId, BranchId, WorkDate,
           CurExists, CurShiftId, CurIsRestDay, RecStatus,
           PunchCount, FirstPunch, LastPunch, SuggestedShiftId,
           NewExists, NewShiftId, NewIsRestDay,
           Reason, Changed, NeedsConfirm, LeftAlone, PrevNightOutPunch
    FROM #rb125_plan
    ORDER BY EmployeeId, WorkDate;

    /* 5. per branch, the shifts its days may take and then every other active shift, with their hours on the 1st */
    SELECT b.BranchId, bs.ShiftId, bs.Source
    INTO #rb125_bs
    FROM (SELECT DISTINCT BranchId FROM #rb125_plan) b
    CROSS APPLY attendance.fn_RosterRebuild_BranchShifts(b.BranchId, @MonthDate) bs;
    SELECT b.BranchId, s.ShiftId, s.Name, h.StartTime, h.EndTime, h.CrossesMidnight, ISNULL(bs.Source, 'Other') AS Source
    FROM (SELECT DISTINCT BranchId FROM #rb125_plan) b
    CROSS JOIN attendance.SHIFT s
    LEFT JOIN #rb125_bs bs ON bs.BranchId = b.BranchId AND bs.ShiftId = s.ShiftId
    CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @MonthDate) h
    WHERE s.IsActive = 1 OR bs.ShiftId IS NOT NULL
    ORDER BY b.BranchId, CASE WHEN bs.ShiftId IS NULL THEN 1 ELSE 0 END, h.StartTime, s.ShiftId;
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
    /* script 125. Writes the plan (with the choices made for the days to confirm), logs every day, files the decision
       of each "not on roster" day it adds, and approves the branch-months. A refusal writes nothing, but it runs with
       XACT_ABORT ON and refuses with RAISERROR: inside a caller's transaction, once the refusal is caught, that
       transaction can no longer be committed (trap 21) - a SQL caller puts refusals last. (The API calls it outside any
       transaction.) One result row. The months are derived again by attendance.usp_RosterRebuild_Finish, outside this
       transaction. */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @rc INT, @msg NVARCHAR(400);
    EXEC @rc = attendance.usp_RosterRebuild_Check @MonthDate = @MonthDate OUTPUT, @BranchId = @BranchId, @CallerUserId = @CallerUserId;
    IF @rc <> 0 RETURN 1;

    DECLARE @MonthEnd DATE = EOMONTH(@MonthDate);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @To DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @MonthEnd THEN DATEADD(DAY, -1, @Today) ELSE @MonthEnd END;
    DECLARE @MonthText VARCHAR(20) = CONCAT(DATENAME(MONTH, @MonthDate), ' ', YEAR(@MonthDate));

    /* the choices for the days to confirm (one punch, a night without its IN, a day too long), read before anything is
       locked. Any active shift may be chosen: the picker offers the branch's shifts first, then the others - the person
       knows a shift the branch's list may lack. */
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
        BEGIN RAISERROR('Choose an active shift or a rest day for each day to confirm.', 16, 1); RETURN 1; END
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
        SET @Refusal = N'A shift can only be chosen for a day the preview asks to confirm.';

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
       what this owner action skips; the branch scope, the paid days and the open requests are checked above). The
       other roster writers do not take the app locks above, so a row is written only while it still holds what the
       plan read, and a day the plan saw empty only while it still is: an edit made meanwhile refuses the commit (as a
       plan that moved does) instead of being overwritten, or failing on the unique key. */
    DECLARE @WantUpd INT = (SELECT COUNT(*) FROM #rb125_plan WHERE Changed = 1 AND CurExists = 1);
    DECLARE @WantIns INT = (SELECT COUNT(*) FROM #rb125_plan WHERE Changed = 1 AND CurExists = 0);
    DECLARE @Upd INT, @Ins INT;
    UPDATE sa SET ShiftId = p.NewShiftId, IsRestDay = p.NewIsRestDay, ModifiedUtc = SYSUTCDATETIME()
    FROM attendance.SHIFT_ASSIGNMENT sa
    JOIN #rb125_plan p ON p.EmployeeId = sa.EmployeeId AND p.WorkDate = sa.WorkDate
    WHERE p.Changed = 1 AND p.CurExists = 1
      AND ISNULL(sa.IsRestDay, 0) = ISNULL(p.CurIsRestDay, 0)          -- NULL-safe: a working row without a shift matches itself
      AND (ISNULL(p.CurIsRestDay, 0) = 1 OR ISNULL(sa.ShiftId, -1) = ISNULL(p.CurShiftId, -1));
    SET @Upd = @@ROWCOUNT;

    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay, ModifiedUtc)
    SELECT p.EmployeeId, p.NewShiftId, p.WorkDate, p.NewIsRestDay, SYSUTCDATETIME()
    FROM #rb125_plan p
    WHERE p.Changed = 1 AND p.CurExists = 0
      AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT x WITH (UPDLOCK, HOLDLOCK)
                      WHERE x.EmployeeId = p.EmployeeId AND x.WorkDate = p.WorkDate);
    SET @Ins = @@ROWCOUNT;

    IF @Upd <> @WantUpd OR @Ins <> @WantIns
    BEGIN
        IF @OuterTran > 0 AND XACT_STATE() = 1 BEGIN ROLLBACK TRAN rb125_commit; COMMIT TRAN; END
        ELSE IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        RAISERROR('The roster or the attendance changed since the preview was opened. Open the preview again.', 16, 1);
        RETURN 1;
    END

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
/* ---------------------------------------------------------------- 9. the owner's approval survives a reversal */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_KeepApproval
    @BranchId  INT,
    @MonthDate DATE
AS
BEGIN
    /* script 125. Called by workflow.usp_Reversal_UndoEffects (its roster arm, patched by this script) right after it
       set a month back to the approval that still stands among the REQUESTS, or to PendingApproval when none does.
       The owner's approval recorded when the roster was rebuilt from attendance (attendance.ROSTER_REBUILD_BRANCH,
       Approved = 1) stands like an approved request: when it is later than what the month now reads, or the month
       no longer reads Approved, the month is Approved on it again. The header keeps pointing at the request taken back
       (in flight again), as the reversal leaves it. No result set. */
    SET NOCOUNT ON;
    SET @MonthDate = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @At DATETIME2 = (SELECT MAX(rb.ApprovedAtUtc)
                             FROM attendance.ROSTER_REBUILD_BRANCH rb
                             JOIN attendance.ROSTER_REBUILD r ON r.RebuildId = rb.RebuildId
                             WHERE rb.BranchId = @BranchId AND r.MonthDate = @MonthDate AND rb.Approved = 1);
    IF @At IS NULL RETURN 0;
    UPDATE attendance.ROSTER_MONTH
    SET [Status] = 'Approved', ApprovedAt = @At
    WHERE BranchId = @BranchId AND MonthDate = @MonthDate
      AND ([Status] <> 'Approved' OR ApprovedAt IS NULL OR ApprovedAt < @At);
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 10. the plan checked against the saved month */
CREATE OR ALTER FUNCTION attendance.fn_RosterRebuild_AttributionGaps (@MonthDate DATE, @BranchId INT)
RETURNS @gap TABLE (
    EmployeeId   INT  NOT NULL,
    WorkDate     DATE NOT NULL,
    BranchId     INT  NOT NULL,
    PlanPunches  INT  NOT NULL,     -- the punches the plan gives the day
    SavedPunches INT  NOT NULL,     -- the punches attendance.fn_AttributedWorkDate gives it on the roster as saved now
    PRIMARY KEY (EmployeeId, WorkDate)
)
AS
BEGIN
    /* script 125. Read-only. The plan re-implements the overnight rule of attendance.fn_AttributedWorkDate, whose
       production text is not in the repository; this asks the function itself. Run after a rebuild was saved: every day
       of the month (@BranchId NULL = every active branch) whose punch count in the plan differs from the punches the
       function gives it (repeats inside PunchDebounceMinutes counted once, as both read them). And the day after the
       plan's last day, once it has begun (today, or the 1st of the next month): a record of a person of the plan there
       must not hold a punch the function gives another day - built before the rebuild, against the roster as it was,
       it held the last night's out punch, which then counted twice (the out of the rebuilt night and the lone in of
       that day, with a missing punch to decide); PlanPunches = the punches the function gives that day, SavedPunches =
       those plus the ones the record holds of another day. Empty = the rebuilt roster and the attendance worked out
       from it agree. */
    DECLARE @From DATE = DATEFROMPARTS(YEAR(@MonthDate), MONTH(@MonthDate), 1);
    DECLARE @DebounceSec INT = 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes') AS INT), 0);
    IF @DebounceSec < 0 SET @DebounceSec = 0;

    DECLARE @pl TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, BranchId INT NOT NULL, PunchCount INT NOT NULL,
                       PRIMARY KEY (EmployeeId, WorkDate));
    INSERT INTO @pl (EmployeeId, WorkDate, BranchId, PunchCount)
    SELECT EmployeeId, WorkDate, BranchId, PunchCount FROM attendance.fn_RosterRebuild_Plan(@From, @BranchId, NULL);
    IF NOT EXISTS (SELECT 1 FROM @pl) RETURN;
    DECLARE @To DATE = (SELECT MAX(WorkDate) FROM @pl);

    DECLARE @p TABLE (EmployeeId INT NOT NULL, RawLogId BIGINT NOT NULL, T DATETIME2 NOT NULL, Kept BIT NOT NULL DEFAULT 1,
                      WorkDate DATE NULL, PRIMARY KEY (EmployeeId, T, RawLogId));
    INSERT INTO @p (EmployeeId, RawLogId, T)
    SELECT r.EmployeeId, r.RawLogId, r.PunchTimeUtc
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId IN (SELECT DISTINCT EmployeeId FROM @pl)
      AND r.PunchTimeUtc >= CAST(DATEADD(DAY, -1, @From) AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @To) AS DATETIME2);
    UPDATE p SET Kept = CASE WHEN x.Prev IS NULL OR DATEDIFF(SECOND, x.Prev, p.T) > @DebounceSec THEN 1 ELSE 0 END
    FROM @p p
    JOIN (SELECT EmployeeId, RawLogId, T, LAG(T) OVER (PARTITION BY EmployeeId ORDER BY T, RawLogId) AS Prev FROM @p) x
      ON x.EmployeeId = p.EmployeeId AND x.RawLogId = p.RawLogId AND x.T = p.T;
    UPDATE @p SET WorkDate = attendance.fn_AttributedWorkDate(EmployeeId, T) WHERE Kept = 1;

    INSERT INTO @gap (EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches)
    SELECT pl.EmployeeId, pl.WorkDate, pl.BranchId, pl.PunchCount, c.Cnt
    FROM @pl pl
    CROSS APPLY (SELECT COUNT(*) AS Cnt FROM @p p WHERE p.EmployeeId = pl.EmployeeId AND p.WorkDate = pl.WorkDate AND p.Kept = 1) c
    WHERE pl.PunchCount <> c.Cnt;

    /* the day after the plan's last day, when it has begun: a record holding a punch of another day */
    DECLARE @Next DATE = DATEADD(DAY, 1, @To);
    IF @Next <= CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE)
        INSERT INTO @gap (EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches)
        SELECT pl.EmployeeId, @Next, pl.BranchId, c.Cnt, c.Cnt + f.Other
        FROM @pl pl
        JOIN attendance.ATTENDANCE_RECORD a ON a.EmployeeId = pl.EmployeeId AND a.WorkDate = @Next
        CROSS APPLY (SELECT COUNT(*) AS Cnt FROM @p p WHERE p.EmployeeId = pl.EmployeeId AND p.WorkDate = @Next AND p.Kept = 1) c
        CROSS APPLY (SELECT COUNT(*) AS Other FROM @p p
                     WHERE p.EmployeeId = pl.EmployeeId AND p.Kept = 1 AND p.WorkDate <> @Next
                       AND (p.T = a.FirstInUtc OR p.T = a.LastOutUtc)) f
        WHERE pl.WorkDate = @To AND f.Other > 0;
    RETURN;
END;
GO

CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_CheckAttribution
    @MonthDate DATE,
    @BranchId  INT = NULL
AS
BEGIN
    /* script 125. Read-only, for the test VM and for support: the days of a rebuilt month where the plan and the
       attendance place punches on different days (attendance.fn_RosterRebuild_AttributionGaps). No row = aligned. */
    SET NOCOUNT ON;
    SELECT g.EmployeeId, e.FullName, g.BranchId, g.WorkDate, g.PlanPunches, g.SavedPunches
    FROM attendance.fn_RosterRebuild_AttributionGaps(@MonthDate, @BranchId) g
    JOIN hr.EMPLOYEE e ON e.EmployeeId = g.EmployeeId
    ORDER BY g.WorkDate, e.FullName, g.EmployeeId;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 11. the finish: derive again, excuse, check */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_Finish
    @RebuildId    INT,
    @CallerUserId INT = NULL,       -- NULL = the system (the nightly net): the excuses are filed under who asked for the rebuild
    @Quiet        BIT = 0           -- 1 = no result set of its own
AS
BEGIN
    /* script 125. For each branch-month the commit approved: attendance.usp_Roster_RederiveMonth (the days up to
       yesterday measured against the new roster; paid and manual days are skipped there) - unless the month was
       already derived since that approval (a finish run again, or the nightly safety net first). When the commit asked
       for it: attendance.usp_Anomaly_DecideAll 'Excuse' for each branch-month - every undecided late arrival, early
       departure and half-day absence of the month; missing punches have no minutes to excuse and are counted instead.
       A night whose IN punch is missing (the plan's NightNoIn) that still holds its one punch alone is taken back out
       of the excuse: the next morning's out punch is read as its IN, so its "late arrival" is the missing IN, not
       lateness - it waits with the missing punch for HR, who enters the IN (the missing punch's Correct takes a time
       before the punch as the IN, section 12). The day after the rebuilt days (today, or the 1st of the next month)
       is worked out again for the people of the run's branches, as attendance.usp_Attendance_ReprocessDay does for
       one day: a record built there before the rebuild may hold the last night's out punch. When nothing is left for
       that day - no punch attributed to it and no roster row of an approved month - its record is removed (unless HR
       touched it: manual, a decided anomaly, a correction request), as a day worked out from nothing has none: the day
       rule alone rewrote it as 'Absent' (it returns early only when no record exists), shown on Daily attendance and
       My attendance for a night worker resting on the 1st.
       DecideAll is RUN, not captured: its result set goes through to the caller (trap 14 - an INSERT...EXEC around it
       breaks as soon as anything it calls captures a procedure, and production holds bodies the repository has not);
       what it excused is counted by the note it files. Then the saved month is checked against
       attendance.fn_AttributedWorkDate (DaysToCheck). Stamps the run and returns its row (none with @Quiet = 1;
       read attendance.ROSTER_REBUILD). Safe to run again: the API's "Try again" and the nightly net
       (attendance.usp_RosterRebuild_FinishPending) run it for a run whose finish never completed. Do not capture it. */
    SET NOCOUNT ON;
    DECLARE @Month DATE, @Excuse BIT, @AskedBy INT, @RunBranch INT, @MonthEnd DATE, @Ym CHAR(7), @Y INT, @Mo INT;
    DECLARE @RunTo DATE, @Next DATE, @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    SELECT @Month = MonthDate, @Excuse = ExcuseLateEarly, @AskedBy = RequestedByUserId, @RunBranch = BranchId, @RunTo = ToDate
    FROM attendance.ROSTER_REBUILD WHERE RebuildId = @RebuildId;
    IF @Month IS NULL
    BEGIN RAISERROR('That roster rebuild was not found.', 16, 1); RETURN 1; END
    IF attendance.fn_RosterRebuild_May(@CallerUserId) = 0
    BEGIN RAISERROR('You do not have the permission to rebuild a roster from attendance.', 16, 1); RETURN 1; END
    SELECT @MonthEnd = EOMONTH(@Month), @Ym = CONVERT(CHAR(7), @Month, 120), @Y = YEAR(@Month), @Mo = MONTH(@Month);
    DECLARE @DecidedBy INT = ISNULL(@CallerUserId, @AskedBy);

    DECLARE @Note NVARCHAR(300) = CONCAT(N'Excused when the roster was rebuilt from attendance (#', @RebuildId, N').');
    DECLARE @Rederived INT = 0, @n INT, @rc INT, @B INT, @Rederive BIT;
    DECLARE @NxEmp INT, @NxDay DATE, @NxAtt BIGINT;
    DECLARE @nx TABLE (EmployeeId INT NOT NULL PRIMARY KEY);
    DECLARE @nn TABLE (AttendanceId BIGINT NOT NULL PRIMARY KEY, EmployeeId INT NOT NULL, WorkDate DATE NOT NULL,
                       Why CHAR(1) NOT NULL, Note NVARCHAR(300) NULL);       -- N night, L lone punch, P the 1st's punch set aside
    SET @Next = DATEADD(DAY, 1, @RunTo);

    BEGIN TRY
        /* the day after the rebuilt days, once it has begun: a record built there before the rebuild, against the roster
           as it was, may hold the last night's out punch (it counted twice: the out of the rebuilt night and the lone in
           of that day, with a missing punch blocking the next payroll). Its people's day is worked out again - the
           records of that day that are not manual and the punches attributed to it, as a reprocess of the day does */
        IF @Next <= @Today
        BEGIN
            INSERT INTO @nx (EmployeeId)
            SELECT e.EmployeeId
            FROM hr.EMPLOYEE e
            WHERE hr.fn_EmployeeBranchOn(e.EmployeeId, @RunTo) IN (SELECT BranchId FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId)
              AND (   EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = e.EmployeeId AND a.WorkDate = @Next AND a.IsManual = 0)
                   OR EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r
                              WHERE r.EmployeeId = e.EmployeeId AND r.PunchTimeUtc >= CAST(@Next AS DATETIME2)
                                AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @Next) AS DATETIME2)
                                AND attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc) = @Next));
            WHILE EXISTS (SELECT 1 FROM @nx)
            BEGIN
                SELECT TOP 1 @NxEmp = EmployeeId FROM @nx ORDER BY EmployeeId;
                /* nothing left for that day - no punch attributed to it, no roster row of an approved month (the day rule:
                   "nothing rostered, nothing punched, nothing to say", no absence): the record built there before goes,
                   unless HR touched it (manual, a decided anomaly, a correction request) or the day is paid. Its punch
                   pairs and undecided anomalies go with it (cascade), and the exit leave posted for it is posted again,
                   as for a day outside the employment (script 124's day rule) */
                SET @NxAtt = NULL;
                IF NOT EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r
                               WHERE r.EmployeeId = @NxEmp AND r.PunchTimeUtc >= CAST(@Next AS DATETIME2)
                                 AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @Next) AS DATETIME2)
                                 AND attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc) = @Next)
                   AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                                   JOIN attendance.ROSTER_MONTH rm ON rm.BranchId = hr.fn_EmployeeBranchOn(@NxEmp, @Next)
                                                                  AND rm.MonthDate = DATEFROMPARTS(YEAR(@Next), MONTH(@Next), 1)
                                                                  AND rm.[Status] = 'Approved'
                                   WHERE sa.EmployeeId = @NxEmp AND sa.WorkDate = @Next)
                   AND payroll.fn_IsPeriodPaid(@NxEmp, @Next) = 0
                    SELECT @NxAtt = a.AttendanceId
                    FROM attendance.ATTENDANCE_RECORD a
                    WHERE a.EmployeeId = @NxEmp AND a.WorkDate = @Next AND a.IsManual = 0
                      AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId AND an.Decision IS NOT NULL)
                      AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c WHERE c.AttendanceId = a.AttendanceId);
                IF @NxAtt IS NOT NULL
                BEGIN
                    BEGIN TRAN;
                    DELETE FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @NxAtt AND IsManual = 0;   -- pairs and anomalies cascade
                    EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @NxEmp, @WorkDate = @Next;
                    COMMIT TRAN;
                END
                ELSE EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @NxEmp, @WorkDate = @Next;
                SET @Rederived += 1;
                DELETE FROM @nx WHERE EmployeeId = @NxEmp;
            END
        END

        DECLARE b_cur CURSOR LOCAL FAST_FORWARD FOR
            SELECT rb.BranchId,
                   CASE WHEN (rb.Approved = 1 OR rb.DaysChanged > 0)
                             AND NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                                             WHERE rm.BranchId = rb.BranchId AND rm.MonthDate = @Month
                                               AND rm.RederivedAt >= rb.ApprovedAtUtc) THEN 1 ELSE 0 END
            FROM attendance.ROSTER_REBUILD_BRANCH rb WHERE rb.RebuildId = @RebuildId ORDER BY rb.BranchId;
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
                EXEC @rc = attendance.usp_Anomaly_DecideAll @PeriodYearMonth = @Ym, @Decision = 'Excuse', @BranchId = @B,
                                                            @Note = @Note, @DecidedByUserId = @DecidedBy;
                IF ISNULL(@rc, 0) <> 0 RAISERROR('The late arrivals and early departures could not be excused.', 16, 1);
            END
            FETCH NEXT FROM b_cur INTO @B, @Rederive;
        END
        CLOSE b_cur; DEALLOCATE b_cur;

        /* WHAT THE EXCUSE-ALL MUST NOT EXCUSE is taken back - as a changed punch takes a decision back - with a note saying
           why, and the day worked out again:
           - a LATE ARRIVAL ON A LONE PUNCH: a day with ONE punch, nearer the shift's end than its start, its missing punch
             undecided (the test of usp_Anomaly_Decide's block "script 125 (late arrival on a lone punch)"): the punch is
             the day's OUT, so the "late arrival" is the missing IN, not lateness. A night whose IN punch is missing (this
             run's NightNoIn: the next morning's out read as its IN) is one, with its own note; an evening or a morning
             whose IN was forgotten is another (verification of 29 Nov: an evening's lone 22:55 had its 7h55m "late
             arrival" excused, while a night of the same shape was left for HR).
           - THE 1st WHOSE FIRST PUNCH THE PLAN SET ASIDE as last month's night's out (this run's PrevNightOutWorked) while
             its record still holds it - the day before is not a night, so the punch still counts with the 1st: the day is
             measured from it (an "early departure" of the whole shift, a missing punch). Every undecided row of that day
             gets the note, the missing punch too.
           And without an excuse to take back: the 1st saved as a rest day from its lone punch (this run's PrevNightOut)
           keeps that punch and an undecided missing punch with no shift - the note says it is a rest day to enter on
           Daily attendance, where the page offers nothing else for it. */
        INSERT INTO @nn (AttendanceId, EmployeeId, WorkDate, Why, Note)
        SELECT a.AttendanceId, a.EmployeeId, a.WorkDate, 'P',
               CONCAT(N'Roster rebuilt from attendance (#', @RebuildId, N'): the first punch of this day, ',
                      CONVERT(VARCHAR(5), a.FirstInUtc, 108), N', is the end of last month''s last night. Enter this day on Daily attendance with its own times.')
        FROM attendance.ROSTER_REBUILD_DAY d
        JOIN attendance.ATTENDANCE_RECORD a ON a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate AND a.IsManual = 0
        WHERE d.RebuildId = @RebuildId AND d.Reason = 'PrevNightOutWorked' AND a.FirstInUtc < d.FirstPunch;
        INSERT INTO @nn (AttendanceId, EmployeeId, WorkDate, Why, Note)
        SELECT a.AttendanceId, a.EmployeeId, a.WorkDate, 'R',
               CONCAT(N'Roster rebuilt from attendance (#', @RebuildId, N'): this day''s one punch, ',
                      CONVERT(VARCHAR(5), COALESCE(a.FirstInUtc, a.LastOutUtc), 108), N', is the end of last month''s last night. Enter this day as a rest day on Daily attendance.')
        FROM attendance.ROSTER_REBUILD_DAY d
        JOIN attendance.ATTENDANCE_RECORD a ON a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate AND a.IsManual = 0
        WHERE d.RebuildId = @RebuildId AND d.Reason = 'PrevNightOut' AND d.AfterIsRestDay = 1
          AND COALESCE(a.FirstInUtc, a.LastOutUtc) IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM @nn x WHERE x.AttendanceId = a.AttendanceId);
        IF @Excuse = 1
            INSERT INTO @nn (AttendanceId, EmployeeId, WorkDate, Why, Note)
            SELECT DISTINCT a.AttendanceId, a.EmployeeId, a.WorkDate,
                   CASE WHEN n.IsNight = 1 THEN 'N' ELSE 'L' END,
                   CASE WHEN n.IsNight = 1
                        THEN CONCAT(N'Not excused when the roster was rebuilt from attendance (#', @RebuildId,
                                    N'): the night''s IN punch is missing - its one punch is the next morning''s. Enter the missing IN.')
                        ELSE CONCAT(N'Not excused when the roster was rebuilt from attendance (#', @RebuildId,
                                    N'): the day''s one punch is nearer the shift''s end than its start - it is the time out, and the time in is missing. Enter the missing IN.') END
            FROM attendance.ATTENDANCE_ANOMALY an
            JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId AND a.IsManual = 0
            JOIN attendance.ATTENDANCE_ANOMALY m ON m.AttendanceId = a.AttendanceId AND m.[Type] = 'MissingPunch' AND m.Decision IS NULL
            CROSS APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY d
                                                  WHERE d.RebuildId = @RebuildId AND d.EmployeeId = a.EmployeeId AND d.WorkDate = a.WorkDate
                                                    AND d.Reason = 'NightNoIn') THEN 1 ELSE 0 END AS IsNight) n
            WHERE an.WorkDate BETWEEN @Month AND @MonthEnd AND an.Decision = 'Excused' AND an.Note = @Note
              AND NOT EXISTS (SELECT 1 FROM @nn x WHERE x.AttendanceId = a.AttendanceId)
              AND (n.IsNight = 1
                   OR (an.[Type] = 'LateArrival' AND (a.FirstInUtc IS NULL OR a.LastOutUtc IS NULL)
                       AND ABS(DATEDIFF(SECOND, COALESCE(a.FirstInUtc, a.LastOutUtc), COALESCE(m.ShiftEndUtc, an.ShiftEndUtc)))
                         < ABS(DATEDIFF(SECOND, COALESCE(a.FirstInUtc, a.LastOutUtc), COALESCE(m.ShiftStartUtc, an.ShiftStartUtc)))));
        /* the excuses taken back (this run's, by its note: a night's and the 1st's every one, a lone punch's late arrival),
           and the note on every undecided row of the 1st's two kinds that has none */
        UPDATE an
        SET an.Decision = NULL, an.DecidedByUserId = NULL, an.DecidedAt = NULL, an.UpdatedAt = SYSUTCDATETIME(), an.Note = x.Note
        FROM attendance.ATTENDANCE_ANOMALY an
        JOIN @nn x ON x.AttendanceId = an.AttendanceId
        WHERE (an.Decision = 'Excused' AND an.Note = @Note AND (x.Why IN ('N', 'P') OR an.[Type] = 'LateArrival'))
           OR (an.Decision IS NULL AND an.Note IS NULL AND x.Why IN ('P', 'R'));
        DELETE FROM @nn WHERE Why = 'R';                 -- nothing of theirs was excused: nothing to work out again
        WHILE EXISTS (SELECT 1 FROM @nn)
        BEGIN
            SELECT TOP 1 @NxEmp = EmployeeId, @NxDay = WorkDate FROM @nn ORDER BY WorkDate, EmployeeId;
            EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @NxEmp, @WorkDate = @NxDay;
            DELETE FROM @nn WHERE EmployeeId = @NxEmp AND WorkDate = @NxDay;
        END
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        IF CURSOR_STATUS('local', 'b_cur') >= 0 BEGIN CLOSE b_cur; DEALLOCATE b_cur; END
        ELSE IF CURSOR_STATUS('local', 'b_cur') = -1 DEALLOCATE b_cur;
        UPDATE attendance.ROSTER_REBUILD SET FinishError = LEFT(ERROR_MESSAGE(), 400) WHERE RebuildId = @RebuildId;
        THROW;
    END CATCH;

    /* what this rebuild excused (by its note), and what is left for a person on its branch-months (the branch of the
       day, as decide-all reads it) */
    DECLARE @Excused INT, @LateEarlyLeft INT, @MissingLeft INT, @ToCheck INT;
    SELECT @Excused = COUNT(*)
    FROM attendance.ATTENDANCE_ANOMALY an
    WHERE an.WorkDate BETWEEN @Month AND @MonthEnd AND an.Decision = 'Excused' AND an.Note = @Note;
    SELECT @LateEarlyLeft = SUM(CASE WHEN an.[Type] IN ('LateArrival', 'EarlyDeparture', 'HalfDayAbsence') THEN 1 ELSE 0 END),
           @MissingLeft   = SUM(CASE WHEN an.[Type] = 'MissingPunch' THEN 1 ELSE 0 END)
    FROM attendance.ATTENDANCE_ANOMALY an
    JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
    JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId AND e.IsExempt = 0     -- script 124: nothing of theirs is to decide
    WHERE an.WorkDate BETWEEN @Month AND @MonthEnd AND an.Decision IS NULL
      AND ISNULL(a.BranchId, e.BranchId) IN (SELECT BranchId FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId);

    /* the saved month against the function that attributes punches (a failure here never fails the finish); the days
       are kept for the result to name (attendance.usp_RosterRebuild_GetDaysToCheck) */
    DECLARE @gap TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, BranchId INT NOT NULL, PlanPunches INT NOT NULL,
                        SavedPunches INT NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    BEGIN TRY
        INSERT INTO @gap (EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches)
        SELECT g.EmployeeId, g.WorkDate, g.BranchId, g.PlanPunches, g.SavedPunches
        FROM attendance.fn_RosterRebuild_AttributionGaps(@Month, @RunBranch) g
        WHERE g.BranchId IN (SELECT BranchId FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @RebuildId);
        SET @ToCheck = (SELECT COUNT(*) FROM @gap);
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        DELETE FROM @gap;
        SET @ToCheck = NULL;
    END CATCH;
    DELETE FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @RebuildId;
    INSERT INTO attendance.ROSTER_REBUILD_CHECK (RebuildId, EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches)
    SELECT @RebuildId, EmployeeId, WorkDate, BranchId, PlanPunches, SavedPunches FROM @gap;

    UPDATE attendance.ROSTER_REBUILD
    SET FinishedAtUtc = SYSUTCDATETIME(), DaysRederived = ISNULL(DaysRederived, 0) + @Rederived, AnomaliesExcused = @Excused,
        LateEarlyLeft = ISNULL(@LateEarlyLeft, 0), MissingPunchesLeft = ISNULL(@MissingLeft, 0), DaysToCheck = @ToCheck,
        FinishError = NULL
    WHERE RebuildId = @RebuildId;

    IF ISNULL(@Quiet, 0) = 0
        SELECT r.RebuildId, r.MonthDate, r.FromDate, r.ToDate, r.DaysChanged, r.DaysChosen, r.BranchesApproved,
               (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = r.RebuildId) AS Branches,
               r.ExcuseLateEarly, r.DaysRederived, r.AnomaliesExcused, r.LateEarlyLeft, r.MissingPunchesLeft, r.DaysToCheck
        FROM attendance.ROSTER_REBUILD r WHERE r.RebuildId = @RebuildId;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 12. four procedures patched in place */
/* THE LIVE TEXT IS EDITED, NOT REPLACED (trap 13 / CON-7): each procedure keeps whatever production holds; a short block
   marked "script 125 (rebuild approval)" (or "script 125 (lone punch)", "script 125 (late arrival on a lone punch)") is
   inserted right after one statement it is known by, which the guard at the top found exactly once and tried
   (#rb125_patch, #rb125_edit). Then CREATE becomes ALTER and the text is run. Each block is inserted only where it is
   missing, so a database that already carries the others gets the missing one alone.
   - attendance.usp_RosterMonth_Get (the banner) and workflow.usp_RosterApproval_Create (submitting again) measure
     "changed since approval" against the later of the latest approved request and the month's own approval while the
     month is Approved (they read the month's own only when no request ever approved it): a rebuilt month does not read
     changed, and a later change still does.
   - workflow.usp_Reversal_UndoEffects (retract, reopen, withdraw of an approved request): after its roster arm set the
     month back to the approval that still stands among the requests, attendance.usp_RosterRebuild_KeepApproval lets the
     owner's approval stand too.
   - attendance.usp_Anomaly_Decide (script 100's body: a Correct ruling): a missing punch on a day with one punch takes
     the time entered BEFORE that punch as the IN and the punch as the OUT (it refused: "the corrected time leaves the
     out time at or before the in time"). A night whose IN punch is missing - the rebuild proposes them (NightNoIn) -
     has its one punch, the next morning's, read as the IN; HR could only enter the whole day by hand. Then the late
     arrival's block, inserted after the same statement, so before that one: a Correct of such a day's LATE ARRIVAL (its
     one punch nearer the shift's end than its start, its missing punch undecided) is the missing punch's Correct. */
DECLARE @rc INT = 0, @Name NVARCHAR(128), @Anchor NVARCHAR(400), @Insert NVARCHAR(MAX), @Marker NVARCHAR(60);
DECLARE e_cur CURSOR LOCAL STATIC FOR SELECT Name, Anchor, InsertText, Marker FROM #rb125_edit ORDER BY Seq;
OPEN e_cur; FETCH NEXT FROM e_cur INTO @Name, @Anchor, @Insert, @Marker;
WHILE @@FETCH_STATUS = 0 AND @rc = 0
BEGIN
    EXEC @rc = #rb125_patch @Object = @Name, @Anchor = @Anchor, @Insert = @Insert, @Marker = @Marker, @Try = 0;
    FETCH NEXT FROM e_cur INTO @Name, @Anchor, @Insert, @Marker;
END
CLOSE e_cur; DEALLOCATE e_cur;
IF @rc <> 0 SET NOEXEC ON;
GO
DROP PROCEDURE #rb125_patch;
DROP TABLE #rb125_edit;
GO

/* ---------------------------------------------------------------- 13. the nightly net */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_FinishPending
AS
BEGIN
    /* script 125. Run by the nightly job after the roster safety net: every rebuild of the last 62 days (older than half
       an hour) whose finish never completed - the month derived again if it was not since, the late arrivals, early
       departures and half-day absences excused when the owner asked for it. Each run on its own; a failure is counted
       and left for the next night. The result sets of attendance.usp_Anomaly_DecideAll come first; the last one is
       RunsFinished, RunsFailed, FirstError. */
    SET NOCOUNT ON;
    DECLARE @Done INT = 0, @Failed INT = 0, @FirstError NVARCHAR(400) = NULL, @Id INT;
    DECLARE r_cur CURSOR LOCAL STATIC FOR
        SELECT RebuildId FROM attendance.ROSTER_REBUILD
        WHERE FinishedAtUtc IS NULL
          AND CreatedAtUtc >= DATEADD(DAY, -62, SYSUTCDATETIME()) AND CreatedAtUtc < DATEADD(MINUTE, -30, SYSUTCDATETIME())
        ORDER BY RebuildId;
    OPEN r_cur; FETCH NEXT FROM r_cur INTO @Id;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @Id, @CallerUserId = NULL, @Quiet = 1;
            SET @Done += 1;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK;
            SET @Failed += 1;
            IF @FirstError IS NULL SET @FirstError = LEFT(CONCAT(N'#', @Id, N': ', ERROR_MESSAGE()), 400);
        END CATCH;
        FETCH NEXT FROM r_cur INTO @Id;
    END
    CLOSE r_cur; DEALLOCATE r_cur;
    SELECT @Done AS RunsFinished, @Failed AS RunsFailed, @FirstError AS FirstError;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 14. the days to check, named (the marker: the LAST object) */
CREATE OR ALTER PROCEDURE attendance.usp_RosterRebuild_GetDaysToCheck
    @RebuildId    INT,
    @CallerUserId INT = NULL
AS
BEGIN
    /* script 125. The days of a run whose punches the attendance places differently from the preview, as its last finish
       found them (attendance.ROSTER_REBUILD_CHECK): who, which day, the branch, the punches the preview gave the day
       and the punches it has now - the result names them, each a link to Daily attendance; NextToConfirmed: the day or
       the day before or after it was one of the run's days to confirm (one punch, a night whose IN is missing, a day
       too long), whose shift - chosen, kept from an earlier rebuild or as proposed - can move a punch to the day before
       or after: the result then says the day may need nothing. PrevNightOut: the day is the 1st whose first punch the
       plan set aside as last month's night's out (PrevNightOutWorked) - it still counts with the 1st, so the day is
       entered by hand with its own times (the result says so). Only the branches the caller sees. Read-only. */
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @RebuildId)
    BEGIN RAISERROR('That roster rebuild was not found.', 16, 1); RETURN 1; END
    IF attendance.fn_RosterRebuild_May(@CallerUserId) = 0
    BEGIN RAISERROR('You do not have the permission to rebuild a roster from attendance.', 16, 1); RETURN 1; END
    DECLARE @SeesAll BIT = 1, @CallerEmp INT = NULL;
    IF @CallerUserId IS NOT NULL
        SELECT @SeesAll = SeesAll, @CallerEmp = CallerEmployeeId FROM hr.fn_CallerScope(@CallerUserId);
    SELECT c.EmployeeId, e.FullName, c.BranchId, c.WorkDate, c.PlanPunches, c.SavedPunches,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY d
                                  WHERE d.RebuildId = c.RebuildId AND d.EmployeeId = c.EmployeeId
                                    AND d.WorkDate BETWEEN DATEADD(DAY, -1, c.WorkDate) AND DATEADD(DAY, 1, c.WorkDate)
                                    AND d.Reason IN ('OnePunch', 'NightNoIn', 'PrevNightOut', 'LongDay')) THEN 1 ELSE 0 END AS BIT) AS NextToConfirmed,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY d
                                  WHERE d.RebuildId = c.RebuildId AND d.EmployeeId = c.EmployeeId AND d.WorkDate = c.WorkDate
                                    AND d.Reason = 'PrevNightOutWorked') THEN 1 ELSE 0 END AS BIT) AS PrevNightOut
    FROM attendance.ROSTER_REBUILD_CHECK c
    JOIN hr.EMPLOYEE e ON e.EmployeeId = c.EmployeeId
    WHERE c.RebuildId = @RebuildId
      AND (@SeesAll = 1 OR EXISTS (SELECT 1 FROM hr.BRANCH b WHERE b.BranchId = c.BranchId AND b.ManagerEmployeeId = @CallerEmp))
    ORDER BY c.WorkDate, e.FullName, c.EmployeeId;
    RETURN 0;
END;
GO

/* script 126 (numbered after this one) edits the live text of attendance.fn_RosterRebuild_May, which this script has just
   installed again from its own copy: on a database that already has 126 (this script applied again, a repair or a newer
   copy), its edits are made again here, so the Owner and Admin keep passing it and check-scripts does not show 126
   missing (MOKACO_HANDOFF.md §11 trap 38). Before 126 there is nothing to do. */
IF OBJECT_ID('security.usp_FullAccess_Align') IS NOT NULL EXEC security.usp_FullAccess_Align;
GO

/* who holds it as the roles grant it: since script 126 the Owner and Admin hold every code with no ticked row (its view
   security.vw_RolePermissionEffective); before it, the ticked rows */
DECLARE @who NVARCHAR(MAX), @whoSql NVARCHAR(MAX) = CONCAT(
    N'SELECT @w = STRING_AGG(r.Name, N'', '') WITHIN GROUP (ORDER BY r.Name) FROM security.[ROLE] r JOIN ',
    IIF(OBJECT_ID('security.vw_RolePermissionEffective') IS NOT NULL, N'security.vw_RolePermissionEffective', N'security.ROLE_PERMISSION'),
    N' rp ON rp.RoleId = r.RoleId JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId WHERE p.Code = ''ROSTER_REBUILD''');
EXEC sp_executesql @whoSql, N'@w NVARCHAR(MAX) OUTPUT', @w = @who OUTPUT;
PRINT CONCAT('125_roster_rebuild_from_attendance.sql applied. Who may rebuild a month''s roster from attendance: ', ISNULL(@who, N'nobody yet'),
             ' (and Owner and Admin always). Change it on Security > Role permissions (card Attendance).');
GO
