/* ============================================================================
   tests/qa3/roster/rebuild_from_attendance.sql -- script 125 (docs/125_roster_rebuild_from_attendance.sql).
   REBUILD A PAST MONTH'S ROSTER FROM ATTENDANCE.
   Phase 1, a month that is NOT approved (the opening month): a day punched on another shift, a rest day that was
   worked, a rostered day with no punch, a one-punch day changed by a person (to a rest day) and one confirmed as
   suggested, a full-day leave on a rest day, a public holiday without punches, a manual day, a pinned day, a night
   worked against a day shift (the morning's punch belongs to the night), a day with no row that was worked. After the
   commit: the rows, the log, the month Approved without a request and not "changed since approval"; after the
   finish: the records derived against the new shifts, the late arrival excused, the missing punches counted; a
   second preview changes nothing and a second commit approves nothing.
   Phase 2, an APPROVED month (a request approved it): the rebuild approves it again by the owner, files the decision
   of the "not on roster" day it adds, leaves alone a day a person decided and a day dismissed as not work, the banner
   does not say "changed since approval", taking back the older request leaves the owner's approval; a later change
   reads "changed since approval", and the month can be submitted again.
   Then that request is approved and taken back: the month stays Approved on the owner's approval (the reversal
   used to leave it PendingApproval). A day the rebuild added is worked out again on a second plan, not read as a
   person's decision.
   Phase 3: an unchanged rebuilt month cannot be submitted again ("has not changed since").
   Phase 4, the refusals: an open roster request (withdraw it), a plan that moved since the preview, a choice on a day
   that has not one punch, a caller without the permission, a month that has not started, a row changed or added
   while the commit was writing (simulated by a trigger), a chosen shift that is not active.
   Phase 5, nights: a night left 70 minutes late before an evening (the morning punch is the night's, the next day is
   the evening); a night then a morning the same day (the night does not take the morning's first punch); a pinned
   morning worked as a night (the kept row, not the suggestion, decides: the morning punch stays on the next day, to
   confirm); the night before the 1st (outside the month) keeps a late checkout. After the commit and the finish,
   attendance.fn_AttributedWorkDate agrees with the plan on every day (DaysToCheck = 0).
   Phase 6, trap 14: the finish excuses even when decide-all itself captures a procedure (INSERT...EXEC inside it).
   Phase 7, script 124: somebody set to "No salary, attendance or roster" who punched all month (his roster removed by
   the setting, his punches kept) is never in the plan the preview lists, the commit succeeds (the roster trigger would
   refuse the whole month for one row of his), the others are rebuilt, he gets no roster or log row, the finish writes
   no day for him and the attribution check lists nothing; a choice for one of his days is refused.
   Phase 8: a working row without a shift (IsRestDay 0, ShiftId NULL) is rewritten by the commit, not refused as a row
   "changed since the preview" (the NULL-safe check of what the plan read).
   Phase 9: the branch's shifts are every source together (a staffing row for one shift keeps the roster's other one) and
   the shifts the punches fit when no listed one does: a branch with no staffing requirements whose roster knew only the
   morning gets the night and the evening its people worked (the list used to be the roster's alone: every night became
   a morning and an evening); a shift that is not the branch's may be chosen for a one-punch day; nothing to check after.
   Phase 10: a night whose IN punch is missing (once, and twice in a row) is a night with one punch to confirm instead of
   a 16-hour "morning" and every night after it the same; nights that end as the morning starts keep their out punch; a
   double shift after a rest day (somebody who works no nights) is a day too long to confirm; after the commit nothing
   is to check; a roster row changed afterwards makes a finish name the day to check, which only a holder of the
   permission may read.
   Phase 11, after the commit (PunchDirectionMode Alternate, production's): the night whose IN punch is missing keeps its
   one punch as the IN with a missing punch; the excuse-all excuses a real late arrival but not that night's "lateness"
   (the missing IN); HR enters the missing IN BEFORE the punch and the day becomes the night as worked (that was refused:
   "the corrected time leaves the out time at or before the in time"); HR corrects the night's LATE ARRIVAL instead, with
   the same time, and gets the same night (it replaced the punch: no time out, nothing worked, both anomalies closed).
   The day after the rebuilt days (the 1st of this month), built before the rebuild from the last night's out punch, is
   a day to check until the finish works it out again; then the punch counts once, nothing is left to check, and the
   1st has NO record left - neither for J, whose month is a draft with a rest day on the 1st, nor for K, in a branch whose
   month is approved without a row for him on the 1st (the day rule alone rewrote the record as 'Absent').
   Phase 12 (script 124): a shift only somebody set to "No salary, attendance or roster" was rostered on or worked, in
   the months the sources look back on (rows a paid month keeps), is not one of the branch's shifts.
   Phase 13: the 1st's one punch early in the morning, of a night worker whose night of the month before's last day is not
   saved as a night (that month not rebuilt): a day to confirm with a rest day suggested (PrevNightOut), not a morning
   he never worked; a morning worker's lone punch on the 1st stays a one-punch day on the morning; once saved, nothing
   is to check, the 1st's missing punch carries a note saying the day is a rest day to enter on Daily attendance, and a
   second plan keeps the choice.
   Phase 14: "Correct time" on a late arrival of a day with one punch and a missing punch: an evening whose one punch is
   its end (nearer the shift's end than its start) becomes the evening as worked, as its missing punch's Correct would
   make it; a morning whose one punch is a late IN keeps the time entered as its IN (the punch was the IN).
   Phase 15: a night worker who worked the last night of the month before (saved as a morning there) AND the night of the
   1st: the 1st's first punch is set aside as that night's out and the 1st is a night to confirm (PrevNightOutWorked),
   not a 16-hour day - and neither are the nights after it up to his rest day (they were, every one, until the rest day
   became a one-punch morning); a night worker's morning on the 1st is not touched; with a night saved on the day before,
   nothing is set aside. After the commit and the finish (excuse all): the 1st, whose record still holds the set-aside
   punch, is the day to check, its "early departure" is not excused and its rows carry the note; an evening whose one
   punch is its end has its "late arrival" left undecided with a note (it was excused), a real late arrival is excused;
   a second plan keeps the 1st.
   Runs on a dev database: each phase in a transaction that is rolled back; seeded rows start with 'QA3 '. Uses the
   PREVIOUS month (every day of it is in the past). Prints 'ok rebuild_from_attendance', or raises the first wrong
   result. Needs 124 and 125.
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @n INT, @h VARCHAR(64), @rid INT;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    IF OBJECT_ID('attendance.usp_RosterRebuild_Finish') IS NULL
        RAISERROR('FAIL rebuild_from_attendance: script 125 is not applied on this database.', 16, 1);

    /* the owner, signed in */
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    IF attendance.fn_RosterRebuild_May(@Owner) = 0 RAISERROR('FAIL rebuild_from_attendance: the Owner role may not rebuild (setup).', 16, 1);

    /* a branch with its three shifts (its staffing requirements name them) and one person */
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Branch', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB Night', '22:00', '06:00', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1), (@B, NULL, @Nig, 0, 1);
    IF (SELECT COUNT(*) FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM)) <> 3
        RAISERROR('FAIL rebuild_from_attendance: the branch''s shifts should be its three staffing shifts.', 16, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Rebuild E1', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL
    BEGIN
        INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0001', @B);
        SET @Dev = SCOPE_IDENTITY();
    END

    /* the days of the scenario */
    DECLARE @dA DATE = DATEADD(DAY, 1, @PM),  @dB DATE = DATEADD(DAY, 2, @PM),  @dC DATE = DATEADD(DAY, 3, @PM),
            @dD DATE = DATEADD(DAY, 4, @PM),  @dE DATE = DATEADD(DAY, 5, @PM),  @dF DATE = DATEADD(DAY, 6, @PM),
            @dG DATE = DATEADD(DAY, 7, @PM),  @dH DATE = DATEADD(DAY, 8, @PM),  @dH2 DATE = DATEADD(DAY, 9, @PM),
            @dI DATE = DATEADD(DAY, 11, @PM), @dJ DATE = DATEADD(DAY, 12, @PM), @dK DATE = DATEADD(DAY, 13, @PM),
            @dL DATE = DATEADD(DAY, 15, @PM);

    /* the opening month's roster (a draft): the morning every day, a rest day on B and E, no row on H2 and I */
    DECLARE @d DATE = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        IF @d NOT IN (@dH2, @dI)
            INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
            VALUES (@E, CASE WHEN @d IN (@dB, @dE) THEN NULL ELSE @Mor END, @d, CASE WHEN @d IN (@dB, @dE) THEN 1 ELSE 0 END);
        SET @d = DATEADD(DAY, 1, @d);
    END
    UPDATE attendance.SHIFT_ASSIGNMENT SET ModifiedUtc = DATEADD(DAY, -40, SYSUTCDATETIME()) WHERE EmployeeId = @E;

    /* the punches: 08:00-16:00 on the ordinary days, and the exceptions */
    DECLARE @p TABLE (T DATETIME2 NOT NULL);
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        IF @d NOT IN (@dA, @dB, @dC, @dD, @dE, @dF, @dG, @dH, @dH2, @dI, @dJ, @dK, @dL)
            INSERT INTO @p (T) VALUES (DATEADD(MINUTE, 8 * 60, CAST(@d AS DATETIME2))), (DATEADD(MINUTE, 16 * 60, CAST(@d AS DATETIME2)));
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO @p (T) VALUES
        (DATEADD(MINUTE, 15 * 60 + 2,  CAST(@dA AS DATETIME2))), (DATEADD(MINUTE, 23 * 60 + 1, CAST(@dA AS DATETIME2))),   -- A: the evening
        (DATEADD(MINUTE, 8 * 60 + 5,   CAST(@dB AS DATETIME2))), (DATEADD(MINUTE, 16 * 60,     CAST(@dB AS DATETIME2))),   -- B: a rest day worked
        (DATEADD(MINUTE, 15 * 60 + 10, CAST(@dD AS DATETIME2))),                                                           -- D: one punch
        (DATEADD(MINUTE, 15 * 60,      CAST(@dG AS DATETIME2))), (DATEADD(MINUTE, 23 * 60,     CAST(@dG AS DATETIME2))),   -- G: manual day
        (DATEADD(MINUTE, 22 * 60 + 3,  CAST(@dH AS DATETIME2))), (DATEADD(MINUTE, 6 * 60 + 2,  CAST(@dH2 AS DATETIME2))),  -- H: a night
        (DATEADD(MINUTE, 8 * 60,       CAST(@dI AS DATETIME2))), (DATEADD(MINUTE, 16 * 60 + 2, CAST(@dI AS DATETIME2))),   -- I: no row
        (DATEADD(MINUTE, 8 * 60 + 30,  CAST(@dJ AS DATETIME2))), (DATEADD(MINUTE, 16 * 60,     CAST(@dJ AS DATETIME2))),   -- J: 30 min late
        (DATEADD(MINUTE, 15 * 60,      CAST(@dK AS DATETIME2))), (DATEADD(MINUTE, 23 * 60,     CAST(@dK AS DATETIME2))),   -- K: pinned
        (DATEADD(MINUTE, 8 * 60 + 2,   CAST(@dL AS DATETIME2)));                                                           -- L: one punch
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB', @E, T, 0, 'Device', CONCAT('QA3-RB-', NEWID()), 0 FROM @p;

    /* E: a full day of approved leave; F: a public holiday of the branch; G: a manual day; K: pinned */
    DECLARE @LT INT = (SELECT RequestTypeId FROM workflow.REQUEST_TYPE WHERE Code = 'LEAVE_REQUEST');
    DECLARE @LDef INT = (SELECT TOP 1 WorkflowDefinitionId FROM workflow.WORKFLOW_DEFINITION WHERE RequestTypeId = @LT
                         ORDER BY CASE WHEN [Status] = 'Active' THEN 0 ELSE 1 END, WorkflowDefinitionId DESC);
    DECLARE @Annual INT = (SELECT TOP 1 LeaveTypeId FROM hr.LEAVE_TYPE ORDER BY CASE WHEN Name = N'Annual' THEN 0 ELSE 1 END, LeaveTypeId);
    IF @LT IS NULL OR @LDef IS NULL OR @Annual IS NULL RAISERROR('FAIL rebuild_from_attendance: no LEAVE_REQUEST workflow (setup).', 16, 1);
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title, ClosedAt)
    VALUES (@LT, @LDef, @E, @Owner, 'Approved', N'QA3 rebuild leave', DATEADD(DAY, -45, SYSUTCDATETIME()));
    INSERT INTO workflow.LEAVE_REQUEST (RequestInstanceId, EmployeeId, LeaveTypeId, FromDate, ToDate, DaysRequested, IsDiscretionary)
    VALUES (SCOPE_IDENTITY(), @E, @Annual, @dE, @dE, 1, 0);
    INSERT INTO core.HOLIDAY (HolidayDate, Name, BranchId) VALUES (@dF, N'QA3 Rebuild Holiday', @B);
    INSERT INTO attendance.ATTENDANCE_RECORD (EmployeeId, WorkDate, FirstInUtc, LastOutUtc, [Status], [Source], IsManual, BranchId)
    VALUES (@E, @dG, DATEADD(MINUTE, 8 * 60, CAST(@dG AS DATETIME2)), DATEADD(MINUTE, 16 * 60, CAST(@dG AS DATETIME2)), 'Present', 'Manual', 1, @B);
    INSERT INTO attendance.ROSTER_CELL (EmployeeId, WorkDate, IsPinned, PinnedBy, PinnedAt) VALUES (@E, @dK, 1, @Owner, SYSUTCDATETIME());

    /* the nightly job processed the month while its roster was a draft */
    SET @d = @PM;
    WHILE @d <= @PMEnd BEGIN EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @d; SET @d = DATEADD(DAY, 1, @d); END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @dH2 AND FirstInUtc IS NOT NULL)
        RAISERROR('FAIL rebuild_from_attendance: the night''s morning punch should sit on the next day before the rebuild (setup).', 16, 1);

    /* ---- the plan ---- */
    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    DECLARE @want TABLE (WorkDate DATE PRIMARY KEY, Reason VARCHAR(20), NewShiftId INT NULL, NewIsRestDay BIT, Changed BIT, NeedsConfirm BIT, Punches INT);
    INSERT INTO @want VALUES
        (@dA, 'OtherShift', @Eve, 0, 1, 0, 2),     (@dB, 'WorkedRestDay', @Mor, 0, 1, 0, 2), (@dC, 'NoPunches', NULL, 1, 1, 0, 0),
        (@dD, 'OnePunch', @Eve, 0, 1, 1, 1),       (@dE, 'Leave', @Mor, 0, 1, 0, 0),         (@dF, 'Holiday', @Mor, 0, 0, 0, 0),
        (@dG, 'Manual', @Mor, 0, 0, 0, 2),         (@dH, 'OtherShift', @Nig, 0, 1, 0, 2),    (@dH2, 'NoPunches', NULL, 1, 1, 0, 0),
        (@dI, 'WorkedNoRow', @Mor, 0, 1, 0, 2),    (@dJ, 'Worked', @Mor, 0, 0, 0, 2),        (@dK, 'Pinned', @Mor, 0, 0, 0, 2),
        (@dL, 'OnePunch', @Mor, 0, 0, 1, 1),       (@PM, 'Worked', @Mor, 0, 0, 0, 2);
    SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (plan): ', CONVERT(CHAR(10), w.WorkDate, 120), ' expected ', w.Reason, '/',
                               ISNULL(CAST(w.NewShiftId AS VARCHAR(10)), 'rest'), '/changed ', w.Changed, '/confirm ', w.NeedsConfirm, '/', w.Punches,
                               ' punch(es), got ', ISNULL(p.Reason, 'no row'), '/', ISNULL(CAST(p.NewShiftId AS VARCHAR(10)), 'rest'), '/changed ', p.Changed,
                               '/confirm ', p.NeedsConfirm, '/', p.PunchCount, ' punch(es)')
    FROM @want w LEFT JOIN #plan p ON p.WorkDate = w.WorkDate
    WHERE p.WorkDate IS NULL OR p.Reason <> w.Reason OR ISNULL(p.NewShiftId, -1) <> ISNULL(w.NewShiftId, -1)
       OR p.NewIsRestDay <> w.NewIsRestDay OR p.Changed <> w.Changed OR p.NeedsConfirm <> w.NeedsConfirm OR p.PunchCount <> w.Punches
    ORDER BY w.WorkDate;
    IF @@ROWCOUNT > 0 RAISERROR(@msg, 16, 1);
    IF (SELECT COUNT(*) FROM #plan) <> DAY(@PMEnd) RAISERROR('FAIL rebuild_from_attendance (plan): one row per day of the month expected.', 16, 1);
    IF EXISTS (SELECT 1 FROM #plan WHERE WorkDate NOT IN (SELECT WorkDate FROM @want) AND (Reason <> 'Worked' OR Changed = 1))
        RAISERROR('FAIL rebuild_from_attendance (plan): an ordinary worked day should stay as it is.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;

    /* ---- the commit: D is turned into a rest day by the person (not the suggestion), L is confirmed as suggested ---- */
    DECLARE @choices NVARCHAR(MAX) = CONCAT(N'[{"employeeId":', @E, N',"workDate":"', CONVERT(CHAR(10), @dD, 120), N'","shiftId":null,"isRestDay":true}]');
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h,
                                                            @ChoicesJson = @choices, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    IF @rid IS NULL OR (SELECT DaysChanged FROM @c) <> 8 OR (SELECT DaysChosen FROM @c) <> 1 OR (SELECT BranchesApproved FROM @c) <> 1
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (commit): expected 8 days changed, 1 chosen, 1 month approved; got ',
                             (SELECT CONCAT(DaysChanged, ' / ', DaysChosen, ' / ', BranchesApproved) FROM @c));
        RAISERROR(@msg, 16, 1);
    END

    /* the rows */
    SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (rows): ', CONVERT(CHAR(10), x.d, 120), ' should be ', ISNULL(CAST(x.s AS VARCHAR(10)), 'a rest day'),
                               ', is ', ISNULL(CAST(sa.ShiftId AS VARCHAR(10)), CASE WHEN sa.IsRestDay = 1 THEN 'a rest day' ELSE 'no row' END))
    FROM (VALUES (@dA, @Eve), (@dB, @Mor), (@dC, NULL), (@dD, NULL), (@dE, @Mor), (@dF, @Mor), (@dG, @Mor), (@dH, @Nig), (@dH2, NULL),
                 (@dI, @Mor), (@dJ, @Mor), (@dK, @Mor), (@dL, @Mor)) x(d, s)
    LEFT JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.EmployeeId = @E AND sa.WorkDate = x.d
    WHERE sa.ShiftAssignmentId IS NULL OR ISNULL(sa.ShiftId, -1) <> ISNULL(x.s, -1) OR sa.IsRestDay <> CASE WHEN x.s IS NULL THEN 1 ELSE 0 END;
    IF @@ROWCOUNT > 0 RAISERROR(@msg, 16, 1);

    /* the log: the 8 changed days and the confirmed one-punch day, who and why */
    IF (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid) <> 9
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND WorkDate = @dD AND ChosenByUser = 1 AND Changed = 1
                      AND AfterIsRestDay = 1 AND BeforeShiftId = @Mor AND Reason = 'OnePunch' AND ChangedByUserId = @Owner)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND WorkDate = @dL AND ChosenByUser = 0 AND Changed = 0)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND WorkDate = @dH2 AND BeforeExists = 0 AND AfterIsRestDay = 1)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND WorkDate = @dB AND BeforeIsRestDay = 1 AND AfterShiftId = @Mor AND Reason = 'WorkedRestDay')
        RAISERROR('FAIL rebuild_from_attendance (log): the rebuild log does not hold the days as expected.', 16, 1);

    /* the month: approved by the owner, without a request, and not "changed since approval" */
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM AND [Status] = 'Approved'
                   AND ApprovedAt IS NOT NULL AND RequestInstanceId IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (month): the month should be Approved, without a request.', 16, 1);
    DECLARE @mg TABLE (RosterMonthId INT, BranchId INT, MonthDate DATE, [Status] VARCHAR(20), ApprovedAt DATETIME2, RequestInstanceId INT,
                       RequestStatus VARCHAR(20), OpenRequestId INT, OpenRequestStatus VARCHAR(20), LastApprovedAt DATETIME2,
                       ChangedSinceApproval BIT, LastChangedUtc DATETIME2, RederivedAt DATETIME2);
    INSERT INTO @mg EXEC attendance.usp_RosterMonth_Get @BranchId = @B, @MonthDate = @PM, @CallerUserId = @Owner;
    IF (SELECT ChangedSinceApproval FROM @mg) <> 0
        RAISERROR('FAIL rebuild_from_attendance (month): the rebuilt month reads "changed since approval".', 16, 1);

    /* ---- the finish: derived against the new shifts, late arrivals excused, missing punches counted ---- */
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    DECLARE @f TABLE (DaysRederived INT, AnomaliesExcused INT, LateEarlyLeft INT, MissingPunchesLeft INT);
    INSERT INTO @f SELECT DaysRederived, AnomaliesExcused, LateEarlyLeft, MissingPunchesLeft FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid;
    IF (SELECT DaysRederived FROM @f) < DAY(@PMEnd) - 2 OR (SELECT AnomaliesExcused FROM @f) < 1
       OR (SELECT LateEarlyLeft FROM @f) <> 0 OR (SELECT MissingPunchesLeft FROM @f) < 2
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (finish): got ', (SELECT CONCAT(DaysRederived, ' days derived, ', AnomaliesExcused, ' excused, ',
                             LateEarlyLeft, ' late/early left, ', MissingPunchesLeft, ' missing punches left') FROM @f));
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD ar JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.ShiftAssignmentId = ar.ShiftAssignmentId
                   WHERE ar.EmployeeId = @E AND ar.WorkDate = @dA AND sa.ShiftId = @Eve AND ar.StandardMinutes = 480 AND ar.DayFraction = 1.00)
        RAISERROR('FAIL rebuild_from_attendance (finish): the evening worked on A should be a full day on the evening shift.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @dH
                   AND FirstInUtc = DATEADD(MINUTE, 22 * 60 + 3, CAST(@dH AS DATETIME2)) AND LastOutUtc = DATEADD(MINUTE, 6 * 60 + 2, CAST(@dH2 AS DATETIME2)))
        RAISERROR('FAIL rebuild_from_attendance (finish): the night should hold both its punches, the morning one included.', 16, 1);
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @dH2 AND (FirstInUtc IS NOT NULL OR [Status] <> 'RestDay'))
        RAISERROR('FAIL rebuild_from_attendance (finish): the day after the night should be a rest day without punches.', 16, 1);
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate BETWEEN @PM AND @PMEnd AND [Status] = 'Absent')
        RAISERROR('FAIL rebuild_from_attendance (finish): no day of the rebuilt month should be an absence.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @dE AND [Status] = 'Leave')
        RAISERROR('FAIL rebuild_from_attendance (finish): the leave day should read Leave.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @dJ AND [Type] = 'LateArrival' AND Decision = 'Excused')
        RAISERROR('FAIL rebuild_from_attendance (finish): the late arrival on J should be excused.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @dL AND [Type] = 'MissingPunch' AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (finish): the one-punch day L should keep its missing punch to decide.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @dG AND IsManual = 1)
        RAISERROR('FAIL rebuild_from_attendance (finish): the manual day should stay manual.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND FinishError IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (finish): the run should be stamped as finished.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND DaysToCheck = 0)
       OR EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_AttributionGaps(@PM, @B))
        RAISERROR('FAIL rebuild_from_attendance (finish): the attendance should place every punch on the day the plan did.', 16, 1);
    IF (SELECT AnomaliesExcused FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid)
       <> (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND Decision = 'Excused'
           AND Note = CONCAT(N'Excused when the roster was rebuilt from attendance (#', @rid, N').'))
        RAISERROR('FAIL rebuild_from_attendance (finish): the count of excused anomalies should be what the note marks.', 16, 1);

    /* ---- a second run changes nothing ---- */
    TRUNCATE TABLE #plan;
    INSERT INTO #plan SELECT * FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT @n = COUNT(*) FROM #plan WHERE Changed = 1;
    IF @n <> 0
    BEGIN
        SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (again): ', @n, ' day(s) would change again, first ', CONVERT(CHAR(10), WorkDate, 120), ' (', Reason, ')')
        FROM #plan WHERE Changed = 1 ORDER BY WorkDate;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @dD AND NeedsConfirm = 1 AND PrevChoice = 1 AND NewIsRestDay = 1)
        RAISERROR('FAIL rebuild_from_attendance (again): the person''s choice on D should be kept.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DELETE FROM @c;
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h,
                                                            @ChoicesJson = NULL, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    IF (SELECT DaysChanged FROM @c) <> 0 OR (SELECT BranchesApproved FROM @c) <> 0
        RAISERROR('FAIL rebuild_from_attendance (again): a second commit should change and approve nothing.', 16, 1);

    /* the log cannot be deleted (last: a refusal raised by a trigger dooms the transaction) */
    DECLARE @logErr NVARCHAR(2000) = NULL;
    BEGIN TRY
        DELETE FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid;
    END TRY
    BEGIN CATCH SET @logErr = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@logErr, N'') NOT LIKE N'%kept for good%'
       OR (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid) <> 9
        RAISERROR('FAIL rebuild_from_attendance (log): deleting the rebuild log should be refused and change nothing.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 2: a month a request approved; a "not on roster" day; a later change; submitting again ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner2', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Approved', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB2 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB2 Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1);
    INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@Owner, @B, @Dep, @Pos, N'QA3 Rebuild E2', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0002', @B); SET @Dev = SCOPE_IDENTITY(); END

    /* the morning on the 1st to the 5th; worked: the 1st, the 2nd on the evening, the 6th with no row */
    DECLARE @d1 DATE = @PM, @d2 DATE = DATEADD(DAY, 1, @PM), @d6 DATE = DATEADD(DAY, 5, @PM);
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
    SELECT @E, @Mor, DATEADD(DAY, v.n, @PM), 0 FROM (VALUES (0), (1), (2), (3), (4)) v(n);
    UPDATE attendance.SHIFT_ASSIGNMENT SET ModifiedUtc = DATEADD(DAY, -40, SYSUTCDATETIME()) WHERE EmployeeId = @E;
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB2', @E, x.T, 0, 'Device', CONCAT('QA3-RB2-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 8 * 60, CAST(@d1 AS DATETIME2))), (DATEADD(MINUTE, 16 * 60, CAST(@d1 AS DATETIME2))),
                 (DATEADD(MINUTE, 15 * 60, CAST(@d2 AS DATETIME2))), (DATEADD(MINUTE, 23 * 60, CAST(@d2 AS DATETIME2))),
                 (DATEADD(MINUTE, 8 * 60, CAST(@d6 AS DATETIME2))), (DATEADD(MINUTE, 16 * 60, CAST(@d6 AS DATETIME2)))) x(T);

    /* approved by a request 30 days ago */
    DECLARE @RT INT = (SELECT RequestTypeId FROM workflow.REQUEST_TYPE WHERE Code = 'ROSTER_APPROVAL');
    DECLARE @RDef INT = (SELECT TOP 1 WorkflowDefinitionId FROM workflow.WORKFLOW_DEFINITION WHERE RequestTypeId = @RT
                         ORDER BY CASE WHEN [Status] = 'Active' THEN 0 ELSE 1 END, WorkflowDefinitionId DESC);
    IF @RT IS NULL OR @RDef IS NULL RAISERROR('FAIL rebuild_from_attendance (approved): no ROSTER_APPROVAL workflow (setup).', 16, 1);
    INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title, ClosedAt)
    VALUES (@RT, @RDef, @E, @Owner, 'Approved', N'QA3 rebuild approved roster', DATEADD(DAY, -30, SYSUTCDATETIME()));
    DECLARE @R0 INT = SCOPE_IDENTITY();
    INSERT INTO workflow.ROSTER_APPROVAL (RequestInstanceId, BranchId, MonthDate) VALUES (@R0, @B, @PM);
    EXEC workflow.usp_Request_ApplyApprovalEffects @RequestInstanceId = @R0;
    IF NOT EXISTS (SELECT 1 FROM attendance.fn_UnrosteredDays(@d6, @d6) WHERE EmployeeId = @E)
        RAISERROR('FAIL rebuild_from_attendance (approved): the 6th should be a "not on roster" day before the rebuild (setup).', 16, 1);

    /* days a person decided are left alone: the 5th was kept on the morning by hand although punched on the evening,
       the 7th (no row, punched) was dismissed as not work */
    DECLARE @d5 DATE = DATEADD(DAY, 4, @PM), @d7 DATE = DATEADD(DAY, 6, @PM);
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB2', @E, x.T, 0, 'Device', CONCAT('QA3-RB2-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 15 * 60, CAST(@d5 AS DATETIME2))), (DATEADD(MINUTE, 23 * 60, CAST(@d5 AS DATETIME2))),
                 (DATEADD(MINUTE, 9 * 60, CAST(@d7 AS DATETIME2))), (DATEADD(MINUTE, 10 * 60, CAST(@d7 AS DATETIME2)))) x(T);
    INSERT INTO attendance.UNROSTERED_DAY_DECISION (EmployeeId, WorkDate, Decision, ShiftId, ShiftAssignmentId, PunchCount, FirstPunch, LastPunch, DecidedByUserId)
    SELECT @E, @d5, 'Shift', @Mor, sa.ShiftAssignmentId, 2, DATEADD(MINUTE, 15 * 60, CAST(@d5 AS DATETIME2)), DATEADD(MINUTE, 23 * 60, CAST(@d5 AS DATETIME2)), @Owner
    FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = @E AND sa.WorkDate = @d5;
    INSERT INTO attendance.UNROSTERED_DAY_DECISION (EmployeeId, WorkDate, Decision, Note, PunchCount, FirstPunch, LastPunch, DecidedByUserId)
    VALUES (@E, @d7, 'Dismissed', N'QA3 came to sign a paper', 2, DATEADD(MINUTE, 9 * 60, CAST(@d7 AS DATETIME2)), DATEADD(MINUTE, 10 * 60, CAST(@d7 AS DATETIME2)), @Owner);

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @d5 AND Reason = 'Decided' AND LeftAlone = 1 AND Changed = 0)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @d7 AND Reason = 'Dismissed' AND LeftAlone = 1 AND NewExists = 0 AND Changed = 0)
        RAISERROR('FAIL rebuild_from_attendance (approved): a day decided by hand and a dismissed day should be left alone.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = @d5 AND ShiftId = @Mor)
       OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = @d7)
        RAISERROR('FAIL rebuild_from_attendance (approved): the commit changed a day a person had decided.', 16, 1);

    IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = @d2 AND ShiftId = @Eve)
       OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = DATEADD(DAY, 2, @PM) AND IsRestDay = 1)
        RAISERROR('FAIL rebuild_from_attendance (approved): the past days of an approved month should be rebuilt too.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.UNROSTERED_DAY_DECISION d
                   JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.ShiftAssignmentId = d.ShiftAssignmentId AND sa.ShiftId = @Mor
                   WHERE d.EmployeeId = @E AND d.WorkDate = @d6 AND d.IsCurrent = 1 AND d.Decision = 'Shift' AND d.ShiftId = @Mor
                     AND d.DecidedByUserId = @Owner AND d.PunchCount = 2 AND d.Note LIKE N'Roster rebuilt from attendance (#%')
        RAISERROR('FAIL rebuild_from_attendance (approved): adding the "not on roster" day should file its decision.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                   JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = @R0
                   WHERE rm.BranchId = @B AND rm.MonthDate = @PM AND rm.[Status] = 'Approved' AND rm.RequestInstanceId IS NULL AND rm.ApprovedAt > ri.ClosedAt)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @rid AND BranchId = @B AND StatusBefore = 'Approved'
                      AND RequestBefore = @R0 AND Approved = 1)
        RAISERROR('FAIL rebuild_from_attendance (approved): the owner''s approval should replace the request''s, and say what was before.', 16, 1);

    DECLARE @mg TABLE (RosterMonthId INT, BranchId INT, MonthDate DATE, [Status] VARCHAR(20), ApprovedAt DATETIME2, RequestInstanceId INT,
                       RequestStatus VARCHAR(20), OpenRequestId INT, OpenRequestStatus VARCHAR(20), LastApprovedAt DATETIME2,
                       ChangedSinceApproval BIT, LastChangedUtc DATETIME2, RederivedAt DATETIME2);
    INSERT INTO @mg EXEC attendance.usp_RosterMonth_Get @BranchId = @B, @MonthDate = @PM, @CallerUserId = @Owner;
    IF (SELECT ChangedSinceApproval FROM @mg) <> 0
       OR (SELECT LastApprovedAt FROM @mg) <> (SELECT ApprovedAt FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM)
        RAISERROR('FAIL rebuild_from_attendance (approved): a month the owner approved after a request should not read "changed since approval".', 16, 1);

    /* the old request taken back: the owner's approval stands */
    EXEC workflow.usp_Reversal_UndoEffects @RequestInstanceId = @R0;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM AND [Status] = 'Approved' AND RequestInstanceId IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (approved): taking back the older request should leave the owner''s approval as it is.', 16, 1);

    /* a later change: the month reads "changed since approval" and can be submitted again */
    WAITFOR DELAY '00:00:00.020';
    UPDATE attendance.SHIFT_ASSIGNMENT SET ShiftId = @Eve WHERE EmployeeId = @E AND WorkDate = DATEADD(DAY, 3, @PM);
    DELETE FROM @mg;
    INSERT INTO @mg EXEC attendance.usp_RosterMonth_Get @BranchId = @B, @MonthDate = @PM, @CallerUserId = @Owner;
    IF (SELECT ChangedSinceApproval FROM @mg) <> 1
        RAISERROR('FAIL rebuild_from_attendance (approved): a change after the owner''s approval should read "changed since approval".', 16, 1);
    EXEC workflow.usp_RosterApproval_Create @EmployeeId = @E, @RaisedByUserId = @Owner, @BranchId = @B, @MonthDate = @PM;   -- (it captures the submit: not capturable)
    IF NOT EXISTS (SELECT 1 FROM workflow.ROSTER_APPROVAL WHERE BranchId = @B AND MonthDate = @PM AND RequestInstanceId <> @R0)
        RAISERROR('FAIL rebuild_from_attendance (approved): the changed month should be submitted again.', 16, 1);

    /* that LATER request approved, then taken back: the month goes back to the owner's approval, not to PendingApproval */
    DECLARE @R2 INT = (SELECT MAX(RequestInstanceId) FROM workflow.ROSTER_APPROVAL WHERE BranchId = @B AND MonthDate = @PM);
    DECLARE @OwnerAt DATETIME2 = (SELECT ApprovedAtUtc FROM attendance.ROSTER_REBUILD_BRANCH WHERE RebuildId = @rid AND BranchId = @B);
    IF (SELECT [Status] FROM workflow.REQUEST_INSTANCE WHERE RequestInstanceId = @R2) <> 'Approved'
    BEGIN
        UPDATE workflow.REQUEST_INSTANCE SET [Status] = 'Approved', ClosedAt = SYSUTCDATETIME(), CurrentStepNo = NULL WHERE RequestInstanceId = @R2;
        EXEC workflow.usp_Request_ApplyApprovalEffects @RequestInstanceId = @R2;
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM AND [Status] = 'Approved'
                   AND RequestInstanceId = @R2 AND ApprovedAt > @OwnerAt)
        RAISERROR('FAIL rebuild_from_attendance (approved): the later request should approve the month (setup).', 16, 1);
    EXEC workflow.usp_Reversal_UndoEffects @RequestInstanceId = @R2;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM AND [Status] = 'Approved' AND ApprovedAt = @OwnerAt)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (approved): taking back a request approved after the rebuild should leave the month Approved on the owner''s approval; it reads ',
                             (SELECT CONCAT([Status], ' / ', ISNULL(CONVERT(VARCHAR(27), ApprovedAt, 126), 'no approval date')) FROM attendance.ROSTER_MONTH WHERE BranchId = @B AND MonthDate = @PM));
        RAISERROR(@msg, 16, 1);
    END

    /* the day the rebuild added (and filed the decision of) is worked out again from its punches, not read as a person's decision */
    TRUNCATE TABLE #plan;
    INSERT INTO #plan SELECT * FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @d6 AND Reason = 'Worked' AND Decided = 0 AND Changed = 0)
        RAISERROR('FAIL rebuild_from_attendance (approved): a day the rebuild added should not read as decided by a person.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 3: an unchanged rebuilt month cannot be submitted again (the submit refuses with ROLLBACK: last) ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @err NVARCHAR(2000) = NULL;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner3', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Unchanged', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@Owner, @B, @Dep, @Pos, N'QA3 Rebuild E3', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    IF (SELECT DaysChanged FROM @c) <> DAY(EOMONTH(@PM)) OR (SELECT BranchesApproved FROM @c) <> 1
        RAISERROR('FAIL rebuild_from_attendance (unchanged): a month with no punch should become rest days, approved.', 16, 1);
    BEGIN TRY
        EXEC workflow.usp_RosterApproval_Create @EmployeeId = @E, @RaisedByUserId = @Owner, @BranchId = @B, @MonthDate = @PM;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@err, N'') NOT LIKE N'This roster was approved on % and has not changed since.'
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (unchanged): submitting the rebuilt month again should be refused; got ', ISNULL(@err, 'no refusal'));
        RAISERROR(@msg, 16, 1);
    END
    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 4: the refusals, each in a transaction of its own (the procedures run with XACT_ABORT ON) ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
DECLARE @case INT = 1;
WHILE @case <= 8
BEGIN
    BEGIN TRAN;
    BEGIN TRY
        DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @err NVARCHAR(2000) = NULL, @expect NVARCHAR(400), @choices NVARCHAR(MAX) = NULL;
        DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
        DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
        DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
        DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
        INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner4', N'x', 1), (N'qa3.rb.nobody', N'x', 1);
        DECLARE @Owner INT = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.rb.owner4');
        DECLARE @Nobody INT = (SELECT UserId FROM security.[USER] WHERE Username = N'qa3.rb.nobody');
        INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
        INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Refusals', 1);
        DECLARE @B INT = SCOPE_IDENTITY();
        INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@Owner, @B, @Dep, @Pos, N'QA3 Rebuild E4', '2020-01-01');
        DECLARE @E INT = SCOPE_IDENTITY();
        DECLARE @Mor INT = (SELECT TOP 1 ShiftId FROM attendance.SHIFT WHERE IsActive = 1 ORDER BY ShiftId);
        INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
        VALUES (N'QA3 RB4 Other', '10:00', '18:00', NULL, 0, 0, 1);
        DECLARE @Other INT = SCOPE_IDENTITY();
        /* the 1st: rostered, one punch (to confirm); the 3rd: rostered, no punch (becomes a rest day); other days: no row */
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, @Mor, @PM, 0), (@E, @Mor, DATEADD(DAY, 2, @PM), 0);
        DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
        IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0004', @B); SET @Dev = SCOPE_IDENTITY(); END
        INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
        SELECT @Dev, 'QA3RB4', @E, DATEADD(MINUTE, 8 * 60, CAST(@PM AS DATETIME2)), 0, 'Device', CONCAT('QA3-RB4-', NEWID()), 0;
        SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
        IF NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @PM AND NeedsConfirm = 1)
           OR NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = DATEADD(DAY, 2, @PM) AND CurExists = 1 AND Changed = 1)
            RAISERROR('FAIL rebuild_from_attendance (refusals): setup - the 1st should have one punch, the 3rd should change.', 16, 1);
        SELECT TOP 1 @h = PlanHash FROM #plan;
        DROP TABLE #plan;

        IF @case = 1      /* an open roster request on the branch-month */
        BEGIN
            DECLARE @RT INT = (SELECT RequestTypeId FROM workflow.REQUEST_TYPE WHERE Code = 'ROSTER_APPROVAL');
            DECLARE @RDef INT = (SELECT TOP 1 WorkflowDefinitionId FROM workflow.WORKFLOW_DEFINITION WHERE RequestTypeId = @RT
                                 ORDER BY CASE WHEN [Status] = 'Active' THEN 0 ELSE 1 END, WorkflowDefinitionId DESC);
            INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], Title)
            VALUES (@RT, @RDef, @E, @Owner, 'Pending', N'QA3 rebuild open roster');
            DECLARE @Ro INT = SCOPE_IDENTITY();
            INSERT INTO workflow.ROSTER_APPROVAL (RequestInstanceId, BranchId, MonthDate) VALUES (@Ro, @B, @PM);
            SET @expect = CONCAT(N'The roster of QA3 Rebuild Refusals for ', DATENAME(MONTH, @PM), N' ', YEAR(@PM), N' is waiting for approval (request #', @Ro,
                                 N'). Withdraw that request, then rebuild.');
        END
        ELSE IF @case = 2 /* the plan moved since the preview */
        BEGIN
            UPDATE attendance.SHIFT_ASSIGNMENT SET IsRestDay = 1, ShiftId = NULL WHERE EmployeeId = @E AND WorkDate = @PM;
            INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, @Mor, DATEADD(DAY, 1, @PM), 0);
            SET @expect = N'The roster or the attendance changed since the preview was opened. Open the preview again.';
        END
        ELSE IF @case = 3 /* a choice on a day that has no single punch */
        BEGIN
            SET @choices = CONCAT(N'[{"employeeId":', @E, N',"workDate":"', CONVERT(CHAR(10), DATEADD(DAY, 1, @PM), 120), N'","shiftId":', @Mor, N',"isRestDay":false}]');
            SET @expect = N'A shift can only be chosen for a day the preview asks to confirm.';
        END
        ELSE IF @case = 4 /* nobody's permission */
            SET @expect = N'You do not have the permission to rebuild a roster from attendance.';
        ELSE IF @case = 5 /* a month that has not started */
            SET @expect = N'Choose a month that has started: only days up to yesterday can be rebuilt from attendance.';
        ELSE IF @case IN (6, 7)
        BEGIN
            /* somebody edits the roster while the commit is writing: a trigger on the run row (inserted after the plan was
               read, before the rows are written) changes the 3rd (6) or adds a row on the 4th, which the plan saw empty (7) */
            DECLARE @trg NVARCHAR(MAX) = CONCAT(N'CREATE TRIGGER attendance.tr_QA3_RB_Race ON attendance.ROSTER_REBUILD AFTER INSERT AS BEGIN SET NOCOUNT ON; ',
                CASE WHEN @case = 6
                     THEN CONCAT(N'UPDATE attendance.SHIFT_ASSIGNMENT SET ShiftId = ', @Other, N', ModifiedUtc = SYSUTCDATETIME() WHERE EmployeeId = ', @E,
                                 N' AND WorkDate = ''', CONVERT(CHAR(10), DATEADD(DAY, 2, @PM), 120), N''';')
                     ELSE CONCAT(N'INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (', @E, N', ', @Other,
                                 N', ''', CONVERT(CHAR(10), DATEADD(DAY, 3, @PM), 120), N''', 0);') END,
                N' END;');
            EXEC (@trg);
            SET @expect = N'The roster or the attendance changed since the preview was opened. Open the preview again.';
        END
        ELSE              /* a chosen shift that is not active (any ACTIVE shift may be chosen, the branch's or not: phase 9) */
        BEGIN
            UPDATE attendance.SHIFT SET IsActive = 0 WHERE ShiftId = @Other;
            SET @choices = CONCAT(N'[{"employeeId":', @E, N',"workDate":"', CONVERT(CHAR(10), @PM, 120), N'","shiftId":', @Other, N',"isRestDay":false}]');
            SET @expect = N'Choose an active shift or a rest day for each day to confirm.';
        END

        DECLARE @Month DATE = CASE WHEN @case = 5 THEN DATEADD(MONTH, 2, @PM) ELSE @PM END;
        DECLARE @Caller INT = CASE WHEN @case = 4 THEN @Nobody ELSE @Owner END;
        DECLARE @before INT = (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD);
        BEGIN TRY
            EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @Month, @BranchId = @B, @PlanHash = @h, @ChoicesJson = @choices,
                                                     @ExcuseLateEarly = 1, @CallerUserId = @Caller;
        END TRY
        BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
        IF ISNULL(@err, N'') <> @expect
        BEGIN
            SET @msg = CONCAT('FAIL rebuild_from_attendance (refusal ', @case, '): expected "', @expect, '", got ', ISNULL(@err, 'no refusal'));
            RAISERROR(@msg, 16, 1);
        END
        IF XACT_STATE() = 1 AND (SELECT COUNT(*) FROM attendance.ROSTER_REBUILD) <> @before
            RAISERROR('FAIL rebuild_from_attendance (refusal): a refused commit wrote a rebuild.', 16, 1);
        IF @case = 6 AND XACT_STATE() = 1
           AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = DATEADD(DAY, 2, @PM) AND ShiftId = @Mor AND IsRestDay = 0)
            RAISERROR('FAIL rebuild_from_attendance (refusal 6): the refused commit should leave the roster as it was.', 16, 1);
        IF @@TRANCOUNT > 0 ROLLBACK;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
        RAISERROR(@failure, 16, 1);
        RETURN;
    END CATCH;
    SET @case = @case + 1;
END
GO

/* ---- Phase 5: nights - the punch in the small hours goes where attendance.fn_AttributedWorkDate will put it ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner5', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Nights', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB5 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB5 Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB5 Night', '22:00', '06:00', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1), (@B, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 Night N1', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Night N2', '2020-01-01'),
           (@B, @Dep, @Pos, N'QA3 Night N3', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Night N4', '2020-01-01');
    DECLARE @N1 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Night N1' AND BranchId = @B),
            @N2 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Night N2' AND BranchId = @B),
            @N3 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Night N3' AND BranchId = @B),
            @N4 INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Night N4' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0005', @B); SET @Dev = SCOPE_IDENTITY(); END

    /* the draft: the morning every day for everybody; the night before the 1st for N4 (the month before, outside the plan) */
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
        SELECT e.Id, @Mor, @d, 0 FROM (VALUES (@N1), (@N2), (@N3), (@N4)) e(Id);
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@N4, @Nig, DATEADD(DAY, -1, @PM), 0);
    DECLARE @d10 DATE = DATEADD(DAY, 9, @PM), @d11 DATE = DATEADD(DAY, 10, @PM);
    /* N3's 10th is pinned on the morning (kept when regenerating) - but N3 worked a night */
    INSERT INTO attendance.ROSTER_CELL (EmployeeId, WorkDate, IsPinned, PinnedBy, PinnedAt) VALUES (@N3, @d10, 1, @Owner, SYSUTCDATETIME());

    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB5', x.E, x.T, 0, 'Device', CONCAT('QA3-RB5-', NEWID()), 0
    FROM (VALUES
        /* N1: a night on the 10th left at 07:10 (70 minutes late), then the evening of the 11th */
        (@N1, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))), (@N1, DATEADD(MINUTE, 7 * 60 + 10, CAST(@d11 AS DATETIME2))),
        (@N1, DATEADD(MINUTE, 15 * 60, CAST(@d11 AS DATETIME2))), (@N1, DATEADD(MINUTE, 23 * 60, CAST(@d11 AS DATETIME2))),
        /* N2: a night on the 10th left at 06:00, then the morning of the 11th from 07:55 */
        (@N2, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))), (@N2, DATEADD(MINUTE, 6 * 60, CAST(@d11 AS DATETIME2))),
        (@N2, DATEADD(MINUTE, 7 * 60 + 55, CAST(@d11 AS DATETIME2))), (@N2, DATEADD(MINUTE, 16 * 60, CAST(@d11 AS DATETIME2))),
        /* N3: a night on the pinned morning of the 10th, out at 06:05 */
        (@N3, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))), (@N3, DATEADD(MINUTE, 6 * 60 + 5, CAST(@d11 AS DATETIME2))),
        /* N4: the night before the 1st left at 07:10, then the evening of the 1st */
        (@N4, DATEADD(MINUTE, 22 * 60, CAST(DATEADD(DAY, -1, @PM) AS DATETIME2))), (@N4, DATEADD(MINUTE, 7 * 60 + 10, CAST(@PM AS DATETIME2))),
        (@N4, DATEADD(MINUTE, 15 * 60, CAST(@PM AS DATETIME2))), (@N4, DATEADD(MINUTE, 23 * 60, CAST(@PM AS DATETIME2)))) x(E, T);

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    DECLARE @want TABLE (EmployeeId INT, WorkDate DATE, Reason VARCHAR(20), NewShiftId INT NULL, NeedsConfirm BIT, Punches INT, FirstPunch DATETIME2);
    INSERT INTO @want VALUES
        (@N1, @d10, 'OtherShift', @Nig, 0, 2, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))),
        (@N1, @d11, 'OtherShift', @Eve, 0, 2, DATEADD(MINUTE, 15 * 60, CAST(@d11 AS DATETIME2))),
        (@N2, @d10, 'OtherShift', @Nig, 0, 2, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))),
        (@N2, @d11, 'Worked',     @Mor, 0, 2, DATEADD(MINUTE, 7 * 60 + 55, CAST(@d11 AS DATETIME2))),
        (@N3, @d10, 'Pinned',     @Mor, 0, 1, DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2))),
        (@N3, @d11, 'OnePunch',   @Mor, 1, 1, DATEADD(MINUTE, 6 * 60 + 5, CAST(@d11 AS DATETIME2))),
        (@N4, @PM,  'OtherShift', @Eve, 0, 2, DATEADD(MINUTE, 15 * 60, CAST(@PM AS DATETIME2)));
    SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (nights): employee ', w.EmployeeId, ' on ', CONVERT(CHAR(10), w.WorkDate, 120), ' expected ',
                               w.Reason, '/', w.NewShiftId, '/confirm ', w.NeedsConfirm, '/', w.Punches, ' punch(es) from ', CONVERT(CHAR(16), w.FirstPunch, 120),
                               ', got ', ISNULL(p.Reason, 'no row'), '/', p.NewShiftId, '/confirm ', p.NeedsConfirm, '/', p.PunchCount,
                               ' punch(es) from ', CONVERT(CHAR(16), p.FirstPunch, 120))
    FROM @want w LEFT JOIN #plan p ON p.EmployeeId = w.EmployeeId AND p.WorkDate = w.WorkDate
    WHERE p.WorkDate IS NULL OR p.Reason <> w.Reason OR ISNULL(p.NewShiftId, -1) <> ISNULL(w.NewShiftId, -1) OR p.NeedsConfirm <> w.NeedsConfirm
       OR p.PunchCount <> w.Punches OR p.FirstPunch <> w.FirstPunch
    ORDER BY w.EmployeeId, w.WorkDate;
    IF @@ROWCOUNT > 0 RAISERROR(@msg, 16, 1);

    /* the commit (the one-punch day confirmed as suggested), the finish: the function agrees with the plan everywhere */
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 0)
    BEGIN
        SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (nights): the attendance places punches elsewhere than the plan, first employee ',
                                   g.EmployeeId, ' on ', CONVERT(CHAR(10), g.WorkDate, 120), ': plan ', g.PlanPunches, ', attendance ', g.SavedPunches)
        FROM attendance.fn_RosterRebuild_AttributionGaps(@PM, @B) g ORDER BY g.WorkDate;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @N1 AND WorkDate = @d10
                   AND FirstInUtc = DATEADD(MINUTE, 22 * 60, CAST(@d10 AS DATETIME2)) AND LastOutUtc = DATEADD(MINUTE, 7 * 60 + 10, CAST(@d11 AS DATETIME2)))
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @N1 AND WorkDate = @d11
                      AND FirstInUtc = DATEADD(MINUTE, 15 * 60, CAST(@d11 AS DATETIME2)) AND LastOutUtc = DATEADD(MINUTE, 23 * 60, CAST(@d11 AS DATETIME2)))
        RAISERROR('FAIL rebuild_from_attendance (nights): N1''s night should end at 07:10 and the 11th should be the evening.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @N4 AND WorkDate = @PM
                   AND FirstInUtc = DATEADD(MINUTE, 15 * 60, CAST(@PM AS DATETIME2)))
        RAISERROR('FAIL rebuild_from_attendance (nights): N4''s 1st should start with the evening, its 07:10 belonging to the night before.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 6 (trap 14): excusing works even when decide-all itself captures a procedure ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @err NVARCHAR(2000) = NULL;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner6', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Nesting', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB6 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Rebuild E6', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0006', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d3 DATE = DATEADD(DAY, 2, @PM);
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, @Mor, @d3, 0);
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB6', @E, x.T, 0, 'Device', CONCAT('QA3-RB6-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 8 * 60 + 40, CAST(@d3 AS DATETIME2))), (DATEADD(MINUTE, 16 * 60, CAST(@d3 AS DATETIME2)))) x(T);   -- 40 min late

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;

    /* decide-all as production might hold it: capturing a procedure inside (an INSERT...EXEC around it would now fail) */
    EXEC sp_rename N'attendance.usp_Anomaly_DecideAll', N'usp_Anomaly_DecideAll_QA3';
    EXEC (N'CREATE PROCEDURE attendance.usp_Anomaly_DecideAll @PeriodYearMonth CHAR(7), @Decision VARCHAR(10), @BranchId INT = NULL,
              @Note NVARCHAR(300) = NULL, @DecidedByUserId INT = NULL
          AS BEGIN
              SET NOCOUNT ON;
              DECLARE @x TABLE (n INT); INSERT INTO @x EXEC (''SELECT 1'');
              EXEC attendance.usp_Anomaly_DecideAll_QA3 @PeriodYearMonth = @PeriodYearMonth, @Decision = @Decision, @BranchId = @BranchId,
                   @Note = @Note, @DecidedByUserId = @DecidedByUserId;
          END');
    BEGIN TRY
        EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF @err IS NOT NULL
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (trap 14): the finish failed when decide-all captures a procedure: ', @err);
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'LateArrival' AND Decision = 'Excused')
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND AnomaliesExcused = 1 AND LateEarlyLeft = 0 AND FinishedAtUtc IS NOT NULL)
        RAISERROR('FAIL rebuild_from_attendance (trap 14): the late arrival should be excused and counted.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 7 (script 124): somebody set to "No salary, attendance or roster" who punched all month is never rebuilt ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE, @err NVARCHAR(2000) = NULL, @raw INT;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    IF COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NULL OR OBJECT_ID('hr.usp_Employee_SetExempt') IS NULL
        RAISERROR('FAIL rebuild_from_attendance (exempt): script 124 is not applied on this database.', 16, 1);
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner7', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Exempt', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB7 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB7 Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 Rebuild Exempt X', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Rebuild Worker W', '2020-01-01');
    DECLARE @Ex INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Rebuild Exempt X' AND BranchId = @B),
            @W INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Rebuild Worker W' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0007', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d3 DATE = DATEADD(DAY, 2, @PM), @d5 DATE = DATEADD(DAY, 4, @PM), @d7 DATE = DATEADD(DAY, 6, @PM);

    /* the draft: the morning every day for both; both punched the whole month (X only once on the 5th; W the evening
       of the 3rd and nothing on the 7th) */
    DECLARE @p TABLE (E INT NOT NULL, T DATETIME2 NOT NULL);
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@Ex, @Mor, @d, 0), (@W, @Mor, @d, 0);
        IF @d = @d5 INSERT INTO @p (E, T) VALUES (@Ex, DATEADD(MINUTE, 10 * 60, CAST(@d AS DATETIME2)));
        ELSE INSERT INTO @p (E, T) VALUES (@Ex, DATEADD(MINUTE, 8 * 60, CAST(@d AS DATETIME2))), (@Ex, DATEADD(MINUTE, 16 * 60, CAST(@d AS DATETIME2)));
        IF @d = @d3 INSERT INTO @p (E, T) VALUES (@W, DATEADD(MINUTE, 15 * 60, CAST(@d AS DATETIME2))), (@W, DATEADD(MINUTE, 23 * 60, CAST(@d AS DATETIME2)));
        ELSE IF @d <> @d7 INSERT INTO @p (E, T) VALUES (@W, DATEADD(MINUTE, 8 * 60, CAST(@d AS DATETIME2))), (@W, DATEADD(MINUTE, 16 * 60, CAST(@d AS DATETIME2)));
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, CASE WHEN E = @Ex THEN 'QA3RB7X' ELSE 'QA3RB7W' END, E, T, 0, 'Device', CONCAT('QA3-RB7-', NEWID()), 0 FROM @p;
    SET @raw = (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @Ex);

    /* X is set to "No salary, attendance or roster": his roster goes, his punches stay */
    DECLARE @set TABLE (EmployeeId INT, IsExempt BIT, Changed BIT, RosterDaysRemoved INT, AttendanceDaysRemoved INT, RequestsClosed INT,
                      PayslipsRemoved INT, RunsOutOfDate INT, PunchesSetAside INT);
    INSERT INTO @set EXEC hr.usp_Employee_SetExempt @EmployeeId = @Ex, @IsExempt = 1, @CallerUserId = NULL, @Note = N'QA3 rebuild exempt';
    IF (SELECT RosterDaysRemoved FROM @set) <> DAY(@PMEnd) OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @Ex)
       OR (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG WHERE EmployeeId = @Ex) <> @raw
        RAISERROR('FAIL rebuild_from_attendance (exempt): setup - X should have no roster left and keep his punches.', 16, 1);

    /* the plan (what the preview, the commit and the attribution check read): W only */
    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @Ex)
        RAISERROR('FAIL rebuild_from_attendance (exempt): X is in the plan, so the preview would list him.', 16, 1);
    IF (SELECT COUNT(*) FROM #plan WHERE EmployeeId = @W) <> DAY(@PMEnd)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @W AND WorkDate = @d3 AND Reason = 'OtherShift' AND NewShiftId = @Eve AND Changed = 1)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @W AND WorkDate = @d7 AND Reason = 'NoPunches' AND NewIsRestDay = 1 AND Changed = 1)
       OR (SELECT COUNT(*) FROM #plan WHERE Changed = 1) <> 2
        RAISERROR('FAIL rebuild_from_attendance (exempt): W''s plan should change the 3rd (evening) and the 7th (rest day) only.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;

    /* the commit succeeds (the roster trigger would refuse the whole month for one row of his), W is rebuilt, X has nothing */
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    BEGIN TRY
        INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF @err IS NOT NULL
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (exempt): the commit was refused: ', @err);
        RAISERROR(@msg, 16, 1);
    END
    SELECT @rid = RebuildId FROM @c;
    IF @rid IS NULL OR (SELECT DaysChanged FROM @c) <> 2 OR (SELECT BranchesApproved FROM @c) <> 1
        RAISERROR('FAIL rebuild_from_attendance (exempt): the commit should change 2 days and approve the month.', 16, 1);
    IF EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @Ex)
       OR EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND EmployeeId = @Ex)
        RAISERROR('FAIL rebuild_from_attendance (exempt): X got a roster row or a log row.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @W AND WorkDate = @d3 AND ShiftId = @Eve AND IsRestDay = 0)
       OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @W AND WorkDate = @d7 AND IsRestDay = 1)
       OR (SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @W AND WorkDate BETWEEN @PM AND @PMEnd) <> DAY(@PMEnd)
        RAISERROR('FAIL rebuild_from_attendance (exempt): W''s roster should be rebuilt (the evening on the 3rd, a rest day on the 7th).', 16, 1);

    /* the finish works the month out again: nothing for X, nothing to check */
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND FinishError IS NULL AND DaysToCheck = 0)
        RAISERROR('FAIL rebuild_from_attendance (exempt): the finish should complete with no day to check.', 16, 1);
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @Ex)
        RAISERROR('FAIL rebuild_from_attendance (exempt): working the month out again wrote a day for X.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD ar JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.ShiftAssignmentId = ar.ShiftAssignmentId
                   WHERE ar.EmployeeId = @W AND ar.WorkDate = @d3 AND sa.ShiftId = @Eve)
        RAISERROR('FAIL rebuild_from_attendance (exempt): W''s 3rd should be worked out on the evening.', 16, 1);
    DECLARE @ca TABLE (EmployeeId INT, FullName NVARCHAR(150), BranchId INT, WorkDate DATE, PlanPunches INT, SavedPunches INT);
    INSERT INTO @ca EXEC attendance.usp_RosterRebuild_CheckAttribution @MonthDate = @PM, @BranchId = @B;
    IF EXISTS (SELECT 1 FROM @ca)
        RAISERROR('FAIL rebuild_from_attendance (exempt): the attribution check should list no day (X''s punches are never read).', 16, 1);

    /* a choice for one of his days is refused like any day that is not a one-punch day of the plan (last: a refusal) */
    TRUNCATE TABLE #plan;
    INSERT INTO #plan SELECT * FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @choices NVARCHAR(MAX) = CONCAT(N'[{"employeeId":', @Ex, N',"workDate":"', CONVERT(CHAR(10), @d5, 120), N'","shiftId":', @Mor, N',"isRestDay":false}]');
    SET @err = NULL;
    BEGIN TRY
        EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ChoicesJson = @choices,
                                                 @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@err, N'') <> N'A shift can only be chosen for a day the preview asks to confirm.'
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (exempt): a choice for X should be refused, got ', ISNULL(@err, 'no refusal'));
        RAISERROR(@msg, 16, 1);
    END
    IF XACT_STATE() = 1 AND EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @Ex)
        RAISERROR('FAIL rebuild_from_attendance (exempt): the refused choice wrote a row for X.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 8: a working row without a shift (IsRestDay 0, ShiftId NULL) is rewritten, not read as "changed meanwhile" ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @err NVARCHAR(2000) = NULL, @want INT;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner8', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild No Shift', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB8 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 Rebuild E8', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0008', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d2 DATE = DATEADD(DAY, 1, @PM), @d4 DATE = DATEADD(DAY, 3, @PM);
    /* two working rows with no shift (an old or out-of-band row): the 2nd was worked, the 4th was not */
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, NULL, @d2, 0), (@E, NULL, @d4, 0);
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB8', @E, x.T, 0, 'Device', CONCAT('QA3-RB8-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 8 * 60, CAST(@d2 AS DATETIME2))), (DATEADD(MINUTE, 16 * 60, CAST(@d2 AS DATETIME2)))) x(T);

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @d2 AND CurExists = 1 AND CurIsRestDay = 0 AND CurShiftId IS NULL
                   AND Reason = 'OtherShift' AND NewShiftId = @Mor AND Changed = 1)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE WorkDate = @d4 AND CurExists = 1 AND CurIsRestDay = 0 AND CurShiftId IS NULL
                      AND Reason = 'NoPunches' AND NewIsRestDay = 1 AND Changed = 1)
        RAISERROR('FAIL rebuild_from_attendance (no shift): the 2nd should become the morning and the 4th a rest day.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    SET @want = (SELECT COUNT(*) FROM #plan WHERE Changed = 1);

    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    BEGIN TRY
        INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF @err IS NOT NULL
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (no shift): the commit was refused: ', @err);
        RAISERROR(@msg, 16, 1);
    END
    SELECT @rid = RebuildId FROM @c;
    IF (SELECT DaysChanged FROM @c) <> @want
       OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = @d2 AND ShiftId = @Mor AND IsRestDay = 0)
       OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @E AND WorkDate = @d4 AND ShiftId IS NULL AND IsRestDay = 1)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND WorkDate = @d2 AND BeforeExists = 1
                      AND BeforeShiftId IS NULL AND BeforeIsRestDay = 0 AND AfterShiftId = @Mor)
        RAISERROR('FAIL rebuild_from_attendance (no shift): the rows without a shift should be rewritten and logged.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO
/* ---- Phase 9: the branch's shifts are every source together, and the shifts the punches fit when no listed one does ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE, @err NVARCHAR(2000) = NULL;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner9', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Lists', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    /* hours no other shift of the database has, so the punches fit these and nothing else */
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB9 Morning', '07:10', '15:10', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB9 Evening', '15:10', '23:10', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB9 Night', '23:10', '07:10', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB9 Split', '11:40', '19:40', NULL, 0, 0, 1);
    DECLARE @Spl INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB9 Other', '10:40', '18:40', NULL, 0, 0, 1);
    DECLARE @Oth INT = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 Lists J', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Lists R', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 Lists L', '2020-01-01');
    DECLARE @J INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Lists J' AND BranchId = @B),
            @R INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Lists R' AND BranchId = @B),
            @L INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 Lists L' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0009', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d9 DATE = DATEADD(DAY, 8, @PM);

    /* the opening month's roster knew only the morning (every 7th day a rest day); J worked nights, R evenings, L mornings;
       J's night of the 9th has no out punch (one punch, to confirm) */
    DECLARE @p TABLE (E INT NOT NULL, T DATETIME2 NOT NULL);
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
        SELECT e.Id, CASE WHEN DATEDIFF(DAY, @PM, @d) % 7 = 6 THEN NULL ELSE @Mor END, @d, CASE WHEN DATEDIFF(DAY, @PM, @d) % 7 = 6 THEN 1 ELSE 0 END
        FROM (VALUES (@J), (@R), (@L)) e(Id);
        IF DATEDIFF(DAY, @PM, @d) % 7 <> 6
        BEGIN
            INSERT INTO @p VALUES (@J, DATEADD(MINUTE, 23 * 60 + 5, CAST(@d AS DATETIME2))),
                                  (@R, DATEADD(MINUTE, 15 * 60 + 5, CAST(@d AS DATETIME2))), (@R, DATEADD(MINUTE, 23 * 60 + 15, CAST(@d AS DATETIME2))),
                                  (@L, DATEADD(MINUTE, 7 * 60 + 5, CAST(@d AS DATETIME2))), (@L, DATEADD(MINUTE, 15 * 60 + 15, CAST(@d AS DATETIME2)));
            IF @d <> @d9 INSERT INTO @p VALUES (@J, DATEADD(MINUTE, 7 * 60 + 15, CAST(DATEADD(DAY, 1, @d) AS DATETIME2)));
        END
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB9', E, T, 0, 'Device', CONCAT('QA3-RB9-', NEWID()), 0 FROM @p;

    /* the branch's shifts: the morning from its roster, the night and the evening because the punches fit them (a list
       from the roster alone gave every night as a morning and an evening) */
    DECLARE @bs TABLE (ShiftId INT, Source VARCHAR(10));
    INSERT INTO @bs SELECT ShiftId, Source FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM);
    IF (SELECT COUNT(*) FROM @bs) <> 3
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Mor AND Source = 'Roster')
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Nig AND Source = 'Punches')
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Eve AND Source = 'Punches')
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lists): the branch''s shifts should be the morning (Roster), the night and the evening (Punches), got ',
                             STRING_AGG(CONCAT(s.Name, ' (', b.Source, ')'), ', '))
        FROM @bs b JOIN attendance.SHIFT s ON s.ShiftId = b.ShiftId;
        RAISERROR(@msg, 16, 1);
    END

    /* J's working days are nights with both punches, R's evenings, L's mornings; nothing is too long */
    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (lists): ', e.FullName, ' on ', CONVERT(CHAR(10), p.WorkDate, 120), ' got ', p.Reason, '/',
                               ISNULL(s.Name, 'no shift'), '/', p.PunchCount, ' punch(es)')
    FROM #plan p JOIN hr.EMPLOYEE e ON e.EmployeeId = p.EmployeeId LEFT JOIN attendance.SHIFT s ON s.ShiftId = p.NewShiftId
    WHERE DATEDIFF(DAY, @PM, p.WorkDate) % 7 <> 6
      AND NOT (p.EmployeeId = @J AND p.WorkDate = @d9)
      AND NOT (p.EmployeeId = @J AND p.WorkDate = @PMEnd AND p.Reason IN ('OtherShift', 'OnePunch') AND p.NewShiftId = @Nig)
      AND (p.PunchCount <> 2 OR p.Reason = 'LongDay'
           OR p.NewShiftId <> CASE p.EmployeeId WHEN @J THEN @Nig WHEN @R THEN @Eve ELSE @Mor END)
    ORDER BY p.EmployeeId, p.WorkDate;
    IF @@ROWCOUNT > 0 RAISERROR(@msg, 16, 1);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @d9 AND Reason = 'OnePunch' AND NeedsConfirm = 1 AND NewShiftId = @Nig)
        RAISERROR('FAIL rebuild_from_attendance (lists): J''s 9th (one punch) should be to confirm, suggested the night.', 16, 1);

    /* every source together: a staffing row for the morning and a roster row on the split shift keep the others listed */
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1);
    UPDATE attendance.SHIFT_ASSIGNMENT SET ShiftId = @Spl WHERE EmployeeId = @L AND WorkDate = DATEADD(DAY, 1, @PM);
    DELETE FROM @bs;
    INSERT INTO @bs SELECT ShiftId, Source FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM);
    IF (SELECT COUNT(*) FROM @bs) <> 4
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Mor AND Source = 'Staffing')
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Spl AND Source = 'Roster')
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Nig AND Source = 'Punches')
       OR NOT EXISTS (SELECT 1 FROM @bs WHERE ShiftId = @Eve AND Source = 'Punches')
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lists): with a staffing row the list should still hold every source, got ',
                             STRING_AGG(CONCAT(s.Name, ' (', b.Source, ')'), ', '))
        FROM @bs b JOIN attendance.SHIFT s ON s.ShiftId = b.ShiftId;
        RAISERROR(@msg, 16, 1);
    END

    /* a shift that is not the branch's may be chosen for a day to confirm (the picker offers it after the branch's) */
    TRUNCATE TABLE #plan;
    INSERT INTO #plan SELECT * FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @choices NVARCHAR(MAX) = CONCAT(N'[{"employeeId":', @J, N',"workDate":"', CONVERT(CHAR(10), @d9, 120), N'","shiftId":', @Oth, N',"isRestDay":false}]');
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    BEGIN TRY
        INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ChoicesJson = @choices,
                                                                @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF @err IS NOT NULL
    BEGIN
        SET @msg = CONCAT('FAIL rebuild_from_attendance (lists): the commit with a shift that is not the branch''s was refused: ', @err);
        RAISERROR(@msg, 16, 1);
    END
    SELECT @rid = RebuildId FROM @c;
    IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @J AND WorkDate = @d9 AND ShiftId = @Oth AND IsRestDay = 0)
       OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @J AND WorkDate BETWEEN @PM AND @PMEnd AND WorkDate <> @d9
                  AND DATEDIFF(DAY, @PM, WorkDate) % 7 <> 6 AND ISNULL(ShiftId, -1) <> @Nig)
        RAISERROR('FAIL rebuild_from_attendance (lists): J should be on the night every working day but the 9th (the shift chosen).', 16, 1);
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 0)
       OR EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @rid)
        RAISERROR('FAIL rebuild_from_attendance (lists): after the finish the attendance should agree with the plan (no day to check).', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 10: a night whose IN punch is missing, a night that ends as the morning starts, a day too long; the days to check named ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE, @err NVARCHAR(2000) = NULL;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner10', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Missing In', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    /* three shifts end to end (the night ends as the morning starts), on hours no other shift of the database has */
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB10 Morning', '07:10', '15:10', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB10 Evening', '15:10', '23:10', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB10 Night', '23:10', '07:10', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1), (@B, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 MissingIn J', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 MissingIn D', '2020-01-01');
    DECLARE @J INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 MissingIn J' AND BranchId = @B),
            @Db INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 MissingIn D' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0010', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d7 DATE = DATEADD(DAY, 7, @PM), @d12 DATE = DATEADD(DAY, 11, @PM), @d13 DATE = DATEADD(DAY, 12, @PM),
            @d16 DATE = DATEADD(DAY, 15, @PM), @d17 DATE = DATEADD(DAY, 16, @PM), @d18 DATE = DATEADD(DAY, 17, @PM);

    /* the draft: the morning for both (every 7th day a rest day). J works nights - 23:05 to 07:15 the next morning - and
       forgot the IN of the 12th (only its 07:15 out on the 13th), and the INs of the 16th and the 17th, two nights in a
       row. D works mornings and, after the rest day of the 7th (index 6), a double shift on the 8th from 07:05 to 23:15. */
    DECLARE @p TABLE (E INT NOT NULL, T DATETIME2 NOT NULL);
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
        SELECT e.Id, CASE WHEN DATEDIFF(DAY, @PM, @d) % 7 = 6 THEN NULL ELSE @Mor END, @d, CASE WHEN DATEDIFF(DAY, @PM, @d) % 7 = 6 THEN 1 ELSE 0 END
        FROM (VALUES (@J), (@Db)) e(Id);
        IF DATEDIFF(DAY, @PM, @d) % 7 <> 6
        BEGIN
            IF @d NOT IN (@d12, @d16, @d17) INSERT INTO @p VALUES (@J, DATEADD(MINUTE, 23 * 60 + 5, CAST(@d AS DATETIME2)));
            INSERT INTO @p VALUES (@J, DATEADD(MINUTE, 7 * 60 + 15, CAST(DATEADD(DAY, 1, @d) AS DATETIME2))),
                                  (@Db, DATEADD(MINUTE, 7 * 60 + 5, CAST(@d AS DATETIME2))),
                                  (@Db, DATEADD(MINUTE, CASE WHEN @d = @d7 THEN 23 * 60 + 15 ELSE 15 * 60 + 15 END, CAST(@d AS DATETIME2)));
        END
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB10', E, T, 0, 'Device', CONCAT('QA3-RB10-', NEWID()), 0 FROM @p;

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    /* J: every working day a night with its two punches (the out at 07:15, after the morning's start, still the night's:
       a 16-hour "morning" from 07:15 to 23:05 is the split that does not agree); the 12th one punch to confirm, the
       night whose IN is missing, its punch the 13th's 07:15; the 13th a night again */
    SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (missing in): J on ', CONVERT(CHAR(10), p.WorkDate, 120), ' got ', p.Reason, '/',
                               ISNULL(s.Name, 'no shift'), '/', p.PunchCount, ' punch(es) from ', CONVERT(CHAR(16), p.FirstPunch, 120))
    FROM #plan p LEFT JOIN attendance.SHIFT s ON s.ShiftId = p.NewShiftId
    WHERE p.EmployeeId = @J AND DATEDIFF(DAY, @PM, p.WorkDate) % 7 <> 6 AND p.WorkDate NOT IN (@d12, @d16, @d17)
      AND (p.PunchCount <> 2 OR p.NewShiftId <> @Nig OR p.NeedsConfirm = 1
           OR p.FirstPunch <> DATEADD(MINUTE, 23 * 60 + 5, CAST(p.WorkDate AS DATETIME2)))
    ORDER BY p.WorkDate;
    IF @@ROWCOUNT > 0 RAISERROR(@msg, 16, 1);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @d12 AND Reason = 'NightNoIn' AND NightNoIn = 1 AND NeedsConfirm = 1
                   AND NewShiftId = @Nig AND PunchCount = 1 AND FirstPunch = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d13 AS DATETIME2)))
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (missing in): J''s 12th should be a night whose IN is missing (to confirm), got ',
                             p.Reason, '/', s.Name, '/', p.PunchCount, ' punch(es) from ', CONVERT(CHAR(16), p.FirstPunch, 120))
        FROM #plan p LEFT JOIN attendance.SHIFT s ON s.ShiftId = p.NewShiftId WHERE p.EmployeeId = @J AND p.WorkDate = @d12;
        RAISERROR(@msg, 16, 1);
    END
    /* two INs missing in a row: two nights to confirm, each with the next morning's punch */
    IF (SELECT COUNT(*) FROM #plan WHERE EmployeeId = @J AND Reason = 'NightNoIn' AND NeedsConfirm = 1 AND NewShiftId = @Nig AND PunchCount = 1
          AND ((WorkDate = @d16 AND FirstPunch = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d17 AS DATETIME2)))
            OR (WorkDate = @d17 AND FirstPunch = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d18 AS DATETIME2))))) <> 2
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (missing in): J''s 16th and 17th should be nights whose IN is missing, got ',
                             STRING_AGG(CONCAT(CONVERT(CHAR(10), p.WorkDate, 120), ' ', p.Reason, '/', s.Name, '/', p.PunchCount), '; '))
        FROM #plan p LEFT JOIN attendance.SHIFT s ON s.ShiftId = p.NewShiftId WHERE p.EmployeeId = @J AND p.WorkDate IN (@d16, @d17);
        RAISERROR(@msg, 16, 1);
    END
    /* D: the rest day stays one (D works no nights), the double shift is a day too long, to confirm, on the morning */
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @Db AND WorkDate = DATEADD(DAY, -1, @d7) AND PunchCount = 0 AND NewIsRestDay = 1)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @Db AND WorkDate = @d7 AND Reason = 'LongDay' AND NeedsConfirm = 1
                      AND NewShiftId = @Mor AND PunchCount = 2)
        RAISERROR('FAIL rebuild_from_attendance (missing in): D''s double shift should be a day too long to confirm, the rest day before it a rest day.', 16, 1);
    IF EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @Db AND WorkDate <> @d7 AND (Reason IN ('LongDay', 'NightNoIn') OR NeedsConfirm = 1))
        RAISERROR('FAIL rebuild_from_attendance (missing in): only D''s double shift is to confirm.', 16, 1);

    /* confirmed as suggested: saved, worked out again, and the attendance agrees with the plan everywhere */
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 0, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND EmployeeId = @J AND WorkDate = @d12 AND Reason = 'NightNoIn' AND AfterShiftId = @Nig)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND EmployeeId = @Db AND WorkDate = @d7 AND Reason = 'LongDay' AND Changed = 0)
        RAISERROR('FAIL rebuild_from_attendance (missing in): the two days to confirm should be logged.', 16, 1);
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 0)
       OR EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @rid)
    BEGIN
        SELECT TOP 1 @msg = CONCAT('FAIL rebuild_from_attendance (missing in): the attendance places punches elsewhere than the plan, first employee ',
                                   g.EmployeeId, ' on ', CONVERT(CHAR(10), g.WorkDate, 120), ': plan ', g.PlanPunches, ', attendance ', g.SavedPunches)
        FROM attendance.fn_RosterRebuild_AttributionGaps(@PM, @B) g ORDER BY g.WorkDate;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @d13
                   AND FirstInUtc = DATEADD(MINUTE, 23 * 60 + 5, CAST(@d13 AS DATETIME2))
                   AND LastOutUtc = DATEADD(MINUTE, 7 * 60 + 15, CAST(DATEADD(DAY, 1, @d13) AS DATETIME2)))
        RAISERROR('FAIL rebuild_from_attendance (missing in): J''s 13th should be the night from 23:05 to 07:15.', 16, 1);

    /* the days to check are named: a roster row changed by hand afterwards (the 13th a morning) moves the 13th's 07:15
       off the 12th, and a finish run again names the 12th (the 13th keeps two punches, 07:15 and 23:05) */
    UPDATE attendance.SHIFT_ASSIGNMENT SET ShiftId = @Mor WHERE EmployeeId = @J AND WorkDate = @d13;
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    DECLARE @named TABLE (EmployeeId INT, FullName NVARCHAR(200), BranchId INT, WorkDate DATE, PlanPunches INT, SavedPunches INT,
                          NextToConfirmed BIT, PrevNightOut BIT);
    INSERT INTO @named EXEC attendance.usp_RosterRebuild_GetDaysToCheck @RebuildId = @rid, @CallerUserId = @Owner;
    IF (SELECT DaysToCheck FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid) <> (SELECT COUNT(*) FROM @named)
       OR NOT EXISTS (SELECT 1 FROM @named WHERE EmployeeId = @J AND FullName = N'QA3 MissingIn J' AND WorkDate = @d12 AND BranchId = @B
                      AND PlanPunches = 1 AND SavedPunches = 0
                      AND NextToConfirmed = 1)       -- the 12th was a day to confirm: the result says it may need nothing
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (missing in): the days to check should name J''s 12th (plan 1, saved 0); count ',
                             (SELECT DaysToCheck FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid), ', named: ',
                             (SELECT STRING_AGG(CONCAT(FullName, ' ', CONVERT(CHAR(10), WorkDate, 120), ' ', PlanPunches, '/', SavedPunches), '; ') FROM @named));
        RAISERROR(@msg, 16, 1);
    END
    /* somebody without the permission reads nothing (the refusal comes last: trap 21) */
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.nobody10', N'x', 1);
    DECLARE @Nobody INT = SCOPE_IDENTITY();
    BEGIN TRY
        EXEC attendance.usp_RosterRebuild_GetDaysToCheck @RebuildId = @rid, @CallerUserId = @Nobody;
    END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH;
    IF ISNULL(@err, N'') <> N'You do not have the permission to rebuild a roster from attendance.'
        RAISERROR('FAIL rebuild_from_attendance (missing in): the days to check should be refused without the permission.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 11: a night whose IN punch is missing, after the commit (Alternate mode); the day after the rebuilt days ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE, @err NVARCHAR(2000) = NULL;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PMEnd DATE = EOMONTH(@PM);
    DECLARE @Next DATE = DATEADD(DAY, 1, @PMEnd);           -- the 1st of this month: the day after the rebuilt days
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode')
        INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDirectionMode', 'Alternate', 'string');
    UPDATE core.SETTING SET SettingValue = 'Alternate' WHERE SettingKey = 'PunchDirectionMode';     -- production's (handoff §6)
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner11', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Lone Punch', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB11 Morning', '07:10', '15:10', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB11 Evening', '15:10', '23:10', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB11 Night', '23:10', '07:10', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1), (@B, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 LonePunch J', '2020-01-01');
    DECLARE @J INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0011', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d5 DATE = DATEADD(DAY, 4, @PM), @d12 DATE = DATEADD(DAY, 11, @PM), @d13 DATE = DATEADD(DAY, 12, @PM);
    DECLARE @In12 DATETIME2 = DATEADD(MINUTE, 23 * 60 + 5, CAST(@d12 AS DATETIME2));

    /* the draft: the morning every day (every 7th day a rest day, never the last). J works nights, 23:05 to 07:15 the
       next morning, 30 minutes late on the 5th, forgot the IN of the 12th (only its 07:15 out on the 13th), and worked
       the night of the last day too: its 07:15 out is on the 1st of this month */
    DECLARE @p TABLE (T DATETIME2 NOT NULL);
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        DECLARE @rest BIT = CASE WHEN DATEDIFF(DAY, @PM, @d) % 7 = 6 AND @d <> @PMEnd THEN 1 ELSE 0 END;
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay)
        VALUES (@J, CASE WHEN @rest = 1 THEN NULL ELSE @Mor END, @d, @rest);
        IF @rest = 0
        BEGIN
            IF @d <> @d12 INSERT INTO @p VALUES (DATEADD(MINUTE, CASE WHEN @d = @d5 THEN 23 * 60 + 40 ELSE 23 * 60 + 5 END, CAST(@d AS DATETIME2)));
            INSERT INTO @p VALUES (DATEADD(MINUTE, 7 * 60 + 15, CAST(DATEADD(DAY, 1, @d) AS DATETIME2)));
        END
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB11', @J, T, 0, 'Device', CONCAT('QA3-RB11-', NEWID()), 0 FROM @p;
    /* this month is a draft, with J resting on the 1st (a draft is not read by the day rule) */
    INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status]) VALUES (@B, @Next, 'Draft');
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@J, NULL, @Next, 1);

    /* K, in a branch of its own whose month is APPROVED with no row for him on the 1st: the morning drafted every day of
       the month before, and only the night of its last day worked (23:05 to 07:15 on the 1st) */
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Lone Punch K', 1);
    DECLARE @B2 INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B2, NULL, @Mor, 1, 1), (@B2, NULL, @Eve, 1, 1), (@B2, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B2, @Dep, @Pos, N'QA3 LonePunch K', '2020-01-01');
    DECLARE @K INT = SCOPE_IDENTITY();
    SET @d = @PM;
    WHILE @d <= @PMEnd
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@K, @Mor, @d, 0);
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB11K', @K, x.T, 0, 'Device', CONCAT('QA3-RB11K-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 23 * 60 + 5, CAST(@PMEnd AS DATETIME2))), (DATEADD(MINUTE, 7 * 60 + 15, CAST(@Next AS DATETIME2)))) x(T);

    /* before the rebuild, the hourly processing built the 1st's day from the last night's out punch (the draft says the
       last day is a morning, so 07:15 counted as the 1st's lone IN) - K's while his month was still a draft */
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @J, @WorkDate = @Next;
    INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status]) VALUES (@B2, @Next, 'Draft');
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @K, @WorkDate = @Next;
    UPDATE attendance.ROSTER_MONTH SET [Status] = 'Approved', ApprovedAt = SYSUTCDATETIME() WHERE BranchId = @B2 AND MonthDate = @Next;
    DECLARE @LastOut DATETIME2 = DATEADD(MINUTE, 7 * 60 + 15, CAST(@Next AS DATETIME2));
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @Next AND FirstInUtc = @LastOut)
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @K AND WorkDate = @Next AND FirstInUtc = @LastOut)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): setup - the 1st should hold the last night''s 07:15 before the rebuild.', 16, 1);

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @d12 AND Reason = 'NightNoIn' AND NewShiftId = @Nig AND PunchCount = 1)
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @PMEnd AND NewShiftId = @Nig AND PunchCount = 2)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): setup - the 12th should be a night whose IN is missing, the last day a night.', 16, 1);
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;

    /* the saved month checked before the finish: the 1st still holds the 07:15 the last night now owns - a day to check */
    IF NOT EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_AttributionGaps(@PM, @B) WHERE EmployeeId = @J AND WorkDate = @Next)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the day after the rebuilt days, holding the last night''s out punch, should be a day to check.', 16, 1);

    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;

    /* the day after: worked out again by the finish - the last night's out punch is no longer counted twice */
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @Next AND (FirstInUtc = @LastOut OR LastOutUtc = @LastOut))
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @Next AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the 1st still holds the last night''s out punch (and its missing punch) after the finish.', 16, 1);
    /* ... and nothing is left for that day (no punch, a draft month's rest day): no record, as a day worked out from
       nothing has none - not an 'Absent' one */
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @Next)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lone punch): the 1st should have no record left after the finish, got ', [Status],
                             ' (', ISNULL(CONVERT(CHAR(16), FirstInUtc, 120), 'no in'), ').')
        FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @Next;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @PMEnd
                   AND FirstInUtc = DATEADD(MINUTE, 23 * 60 + 5, CAST(@PMEnd AS DATETIME2)) AND LastOutUtc = @LastOut)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the last day should be the night from 23:05 to 07:15.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 0)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lone punch): nothing should be left to check after the finish, named: ',
                             (SELECT STRING_AGG(CONCAT(CONVERT(CHAR(10), WorkDate, 120), ' ', PlanPunches, '/', SavedPunches), '; ')
                              FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @rid));
        RAISERROR(@msg, 16, 1);
    END

    /* K's branch rebuilt too: his month on the 1st is approved and has no row for him - the record goes as well */
    DECLARE @h2 VARCHAR(64), @rid2 INT;
    SELECT TOP 1 @h2 = PlanHash FROM attendance.fn_RosterRebuild_Plan(@PM, @B2, @Owner);
    DELETE FROM @c;
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B2, @PlanHash = @h2, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid2 = RebuildId FROM @c;
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid2, @CallerUserId = @Owner, @Quiet = 1;
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @K AND WorkDate = @Next)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lone punch): the 1st of an approved month without a row for K should have no record left, got ', [Status], '.')
        FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @K AND WorkDate = @Next;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @K AND WorkDate = @PMEnd
                   AND FirstInUtc = DATEADD(MINUTE, 23 * 60 + 5, CAST(@PMEnd AS DATETIME2)) AND LastOutUtc = @LastOut)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid2 AND DaysToCheck = 0)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): K''s last day should be the night from 23:05 to 07:15, nothing to check.', 16, 1);

    /* the excuse-all: a real late arrival (the 5th) is excused; the night whose IN is missing is not - its "lateness"
       (the next morning's out punch read as the IN) is the missing IN, left with its missing punch for HR */
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d5 AND [Type] = 'LateArrival'
                   AND Decision = 'Excused' AND Note = CONCAT(N'Excused when the roster was rebuilt from attendance (#', @rid, N').'))
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the late arrival of the 5th should be excused.', 16, 1);
    DECLARE @Att12 BIGINT, @Miss BIGINT;
    SELECT @Att12 = AttendanceId FROM attendance.ATTENDANCE_RECORD
    WHERE EmployeeId = @J AND WorkDate = @d12 AND LastOutUtc IS NULL AND FirstInUtc = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d13 AS DATETIME2));
    SELECT @Miss = AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND [Type] = 'MissingPunch' AND Decision IS NULL;
    IF @Att12 IS NULL OR @Miss IS NULL
        RAISERROR('FAIL rebuild_from_attendance (lone punch): setup - the 12th should hold the 13th''s 07:15 as its lone IN, with a missing punch.', 16, 1);
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND Decision = 'Excused')
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND [Type] = 'LateArrival' AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the night whose IN is missing should not have its "lateness" excused.', 16, 1);
    IF (SELECT LateEarlyLeft FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid) < 1
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the lateness left for HR should be counted.', 16, 1);

    /* HR clicks "Correct time" on the night's LATE ARRIVAL instead, with the real IN: the same as the missing punch's
       Correct - the time is the IN, the punch the OUT, the missing punch corrected, nothing left to decide, the night
       worked (it replaced the punch with the time: no time out, 0 minutes worked, both anomalies closed). Rolled back to
       try the missing punch's own Correct next. */
    DECLARE @Late BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND [Type] = 'LateArrival' AND Decision IS NULL);
    SAVE TRAN rb11_late;
    EXEC attendance.usp_Anomaly_Decide @AnomalyId = @Late, @Decision = 'Correct',
         @CorrectedTimeUtc = @In12, @Note = NULL, @DecidedByUserId = @Owner;
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @Att12 AND IsManual = 1 AND FirstInUtc = @In12
                   AND LastOutUtc = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d13 AS DATETIME2)) AND LateMinutes = 0
                   AND WorkedMinutes >= 480 AND DayFraction = 1.00)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lone punch): a late arrival corrected to the missing IN should make the punch the OUT, got ',
                             CONVERT(CHAR(16), FirstInUtc, 120), ' - ', ISNULL(CONVERT(CHAR(16), LastOutUtc, 120), 'no out'),
                             ', worked ', WorkedMinutes, ', day ', DayFraction)
        FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @Att12;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @Miss AND Decision = 'Corrected')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): correcting the late arrival should correct the missing punch and leave nothing to decide.', 16, 1);
    ROLLBACK TRAN rb11_late;

    /* HR enters the missing IN, 23:05 on the 12th - BEFORE the lone punch: the entered time is the IN and the punch the
       OUT (it was refused: "the corrected time leaves the out time at or before the in time") */
    EXEC attendance.usp_Anomaly_Decide @AnomalyId = @Miss, @Decision = 'Correct',
         @CorrectedTimeUtc = @In12, @Note = NULL, @DecidedByUserId = @Owner;
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @Att12 AND IsManual = 1 AND FirstInUtc = @In12
                   AND LastOutUtc = DATEADD(MINUTE, 7 * 60 + 15, CAST(@d13 AS DATETIME2)) AND LateMinutes = 0)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (lone punch): a missing IN entered before the lone punch should make the punch the OUT, got ',
                             CONVERT(CHAR(16), FirstInUtc, 120), ' - ', ISNULL(CONVERT(CHAR(16), LastOutUtc, 120), 'no out'), ', late ', LateMinutes)
        FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @Att12;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @Miss AND Decision = 'Corrected')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @Att12 AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (lone punch): the missing punch should be corrected and nothing left to decide on the 12th.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 12 (script 124): a shift only somebody set to "No salary, attendance or roster" worked is not the branch's ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @d DATE;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @Before DATE = DATEADD(MONTH, -1, @PM);           -- inside the two months the sources look back on
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild Owner Shift', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB12 Morning', '07:20', '15:20', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB12 Office', '09:23', '21:23', NULL, 0, 0, 1);
    DECLARE @Off INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive) VALUES (@B, NULL, @Mor, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 OwnerShift W', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 OwnerShift O', '2020-01-01');
    DECLARE @W INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 OwnerShift W' AND BranchId = @B),
            @O INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 OwnerShift O' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0012', @B); SET @Dev = SCOPE_IDENTITY(); END

    /* the month before: the worker on the morning; the owner, before he was set to "No salary, attendance or roster",
       rostered on the office shift and punching 09:23-21:23 (a 12-hour day, longer than any shift of the branch) - the
       rows of a paid month, which the setting keeps */
    SET @d = @Before;
    WHILE @d <= EOMONTH(@Before)
    BEGIN
        INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@W, @Mor, @d, 0), (@O, @Off, @d, 0);
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB12', @O, x.T, 0, 'Device', CONCAT('QA3-RB12-', NEWID()), 1
    FROM (VALUES (DATEADD(MINUTE, 9 * 60 + 23, CAST(@Before AS DATETIME2))), (DATEADD(MINUTE, 21 * 60 + 23, CAST(@Before AS DATETIME2)))) x(T);
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @O, @WorkDate = @Before;
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @O AND WorkDate = @Before AND RelatedShiftId = @Off AND BranchId = @B)
        RAISERROR('FAIL rebuild_from_attendance (owner''s shift): setup - the owner''s day should be measured against the office shift.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM) WHERE ShiftId = @Off)
        RAISERROR('FAIL rebuild_from_attendance (owner''s shift): setup - before the setting, the office shift is the branch''s.', 16, 1);

    UPDATE hr.EMPLOYEE SET IsExempt = 1 WHERE EmployeeId = @O;     -- his rows of that month kept, as for a paid month
    IF EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM) WHERE ShiftId = @Off)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (owner''s shift): a shift only the exempt owner was rostered on or worked is listed (source ',
                             Source, ').')
        FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM) WHERE ShiftId = @Off;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_BranchShifts(@B, @PM) WHERE ShiftId = @Mor)
        RAISERROR('FAIL rebuild_from_attendance (owner''s shift): the worker''s morning should still be the branch''s.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO
/* ---- Phase 13: the 1st's one punch early in the morning, of a night worker whose last night of the month before is not saved as a night ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PPEnd DATE = DATEADD(DAY, -1, @PM);                -- the last day of the month before: not rebuilt
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner13', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild First Day', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB13 Morning', '07:30', '15:30', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB13 Night', '21:50', '05:50', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 FirstDay N', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 FirstDay M', '2020-01-01');
    DECLARE @N INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 FirstDay N' AND BranchId = @B),
            @M INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 FirstDay M' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0013', @B); SET @Dev = SCOPE_IDENTITY(); END

    /* the month before was not rebuilt: its draft has N on the morning on its last day, although he worked its night
       (21:45 to 05:55 on the 1st). He rests the night of the 1st and works nights from the 2nd to the 10th; M works
       mornings and has one punch on the 1st, 07:25 (a morning IN, the out forgotten) */
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@N, @Mor, @PPEnd, 0), (@M, @Mor, @PPEnd, 0);
    DECLARE @p TABLE (E INT NOT NULL, T DATETIME2 NOT NULL);
    INSERT INTO @p VALUES (@N, DATEADD(MINUTE, 21 * 60 + 45, CAST(@PPEnd AS DATETIME2))), (@N, DATEADD(MINUTE, 5 * 60 + 55, CAST(@PM AS DATETIME2))),
                          (@M, DATEADD(MINUTE, 7 * 60 + 25, CAST(@PM AS DATETIME2)));
    SET @d = DATEADD(DAY, 1, @PM);
    WHILE @d <= DATEADD(DAY, 9, @PM)
    BEGIN
        INSERT INTO @p VALUES (@N, DATEADD(MINUTE, 21 * 60 + 45, CAST(@d AS DATETIME2))), (@N, DATEADD(MINUTE, 5 * 60 + 55, CAST(DATEADD(DAY, 1, @d) AS DATETIME2))),
                              (@M, DATEADD(MINUTE, 7 * 60 + 25, CAST(@d AS DATETIME2))), (@M, DATEADD(MINUTE, 15 * 60 + 35, CAST(@d AS DATETIME2)));
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB13', E, T, 0, 'Device', CONCAT('QA3-RB13-', NEWID()), 0 FROM @p;

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    /* N's 1st: the out of the night before, which this month cannot change - a rest day suggested, to confirm (it was a
       morning he never worked); M's lone morning punch stays a one-punch day on the morning */
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @N AND WorkDate = @PM AND Reason = 'PrevNightOut' AND NeedsConfirm = 1
                   AND NewIsRestDay = 1 AND NewShiftId IS NULL AND PunchCount = 1 AND SuggestedShiftId = @Mor)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st): the night worker''s lone early punch on the 1st should be PrevNightOut with a rest day, got ',
                             Reason, ' rest ', NewIsRestDay, ' shift ', NewShiftId, ' punches ', PunchCount)
        FROM #plan WHERE EmployeeId = @N AND WorkDate = @PM;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @M AND WorkDate = @PM AND Reason = 'OnePunch' AND NeedsConfirm = 1 AND NewShiftId = @Mor)
        RAISERROR('FAIL rebuild_from_attendance (the 1st): a morning worker''s lone punch on the 1st should stay a one-punch day on the morning.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @N AND WorkDate = DATEADD(DAY, 1, @PM) AND NewShiftId = @Nig AND PunchCount = 2)
       OR EXISTS (SELECT 1 FROM #plan WHERE Reason = 'PrevNightOut' AND NOT (EmployeeId = @N AND WorkDate = @PM))
        RAISERROR('FAIL rebuild_from_attendance (the 1st): setup - N works the night of the 2nd, and only his 1st is PrevNightOut.', 16, 1);

    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT WHERE EmployeeId = @N AND WorkDate = @PM AND IsRestDay = 1)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND EmployeeId = @N AND WorkDate = @PM
                      AND Reason = 'PrevNightOut' AND AfterIsRestDay = 1 AND ChosenByUser = 0)
        RAISERROR('FAIL rebuild_from_attendance (the 1st): the 1st should be saved as a rest day and logged as PrevNightOut.', 16, 1);
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 0)
        RAISERROR('FAIL rebuild_from_attendance (the 1st): nothing should be left to check after the finish.', 16, 1);
    /* the rest day keeps its punch and a missing punch with no shift, which blocks payroll: its note says what to do
       (the Anomalies page offered only "Correct time", which made the rest day a worked day) */
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an
                   JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId AND a.IsManual = 0
                   WHERE an.EmployeeId = @N AND an.WorkDate = @PM AND an.[Type] = 'MissingPunch' AND an.Decision IS NULL
                     AND an.Note = CONCAT(N'Roster rebuilt from attendance (#', @rid, N'): this day''s one punch, 05:55, is the end of last month''s last night. Enter this day as a rest day on Daily attendance.'))
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st): the rest day''s missing punch should carry the rest-day note, got ',
                             ISNULL((SELECT TOP 1 CONCAT([Type], ' ', ISNULL(Decision, 'undecided'), ' ', ISNULL(Note, 'no note'))
                                     FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @N AND WorkDate = @PM), 'no anomaly'));
        RAISERROR(@msg, 16, 1);
    END

    /* a second plan keeps the choice: the same punch, the rest day saved */
    SELECT * INTO #plan2 FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    IF NOT EXISTS (SELECT 1 FROM #plan2 WHERE EmployeeId = @N AND WorkDate = @PM AND Reason = 'PrevNightOut' AND PrevChoice = 1
                   AND NewIsRestDay = 1 AND Changed = 0)
        RAISERROR('FAIL rebuild_from_attendance (the 1st): a second plan should keep the 1st as a rest day.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO

/* ---- Phase 14: "Correct time" on the late arrival of a day with one punch and a missing punch ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000);
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode')
        INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDirectionMode', 'Alternate', 'string');
    UPDATE core.SETTING SET SettingValue = 'Alternate' WHERE SettingKey = 'PunchDirectionMode';     -- production's (handoff §6)
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Late Arrival Lone Punch', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 LA14 Morning', '08:00', '16:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 LA14 Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate) VALUES (@B, @Dep, @Pos, N'QA3 LateLone E', '2020-01-01');
    DECLARE @E INT = SCOPE_IDENTITY();
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-LA-0014', @B); SET @Dev = SCOPE_IDENTITY(); END
    INSERT INTO attendance.ROSTER_MONTH (BranchId, MonthDate, [Status], ApprovedAt) VALUES (@B, @PM, 'Approved', SYSUTCDATETIME());
    DECLARE @d3 DATE = DATEADD(DAY, 2, @PM), @d5 DATE = DATEADD(DAY, 4, @PM);
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@E, @Mor, @d3, 0), (@E, @Eve, @d5, 0);
    /* the 3rd: one punch, 08:40 - a late IN, the out forgotten; the 5th: one punch, 22:55 - the evening's END (read as
       its IN, "late" by 7h55m), the in forgotten */
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3LA14', @E, x.T, 0, 'Device', CONCAT('QA3-LA14-', NEWID()), 0
    FROM (VALUES (DATEADD(MINUTE, 8 * 60 + 40, CAST(@d3 AS DATETIME2))), (DATEADD(MINUTE, 22 * 60 + 55, CAST(@d5 AS DATETIME2)))) x(T);
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @d3;
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @d5;
    DECLARE @L3 BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'LateArrival' AND Decision IS NULL),
            @M3 BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'MissingPunch' AND Decision IS NULL),
            @L5 BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d5 AND [Type] = 'LateArrival' AND Decision IS NULL),
            @M5 BIGINT = (SELECT AnomalyId FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d5 AND [Type] = 'MissingPunch' AND Decision IS NULL);
    IF @L3 IS NULL OR @M3 IS NULL OR @L5 IS NULL OR @M5 IS NULL
        RAISERROR('FAIL late arrival on a lone punch: setup - both days should have a late arrival and a missing punch.', 16, 1);

    /* the evening's late arrival corrected to 15:00: its one punch is the evening's end, so the time is the IN, the punch
       the OUT - the evening as worked, the missing punch corrected, nothing left to decide */
    DECLARE @t5 DATETIME2 = DATEADD(MINUTE, 15 * 60, CAST(@d5 AS DATETIME2));
    EXEC attendance.usp_Anomaly_Decide @AnomalyId = @L5, @Decision = 'Correct', @CorrectedTimeUtc = @t5, @Note = NULL, @DecidedByUserId = NULL;
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @d5 AND IsManual = 1 AND FirstInUtc = @t5
                   AND LastOutUtc = DATEADD(MINUTE, 22 * 60 + 55, CAST(@d5 AS DATETIME2)) AND WorkedMinutes = 475 AND DayFraction = 1.00)
    BEGIN
        SELECT @msg = CONCAT('FAIL late arrival on a lone punch: the evening should be 15:00-22:55, 475 minutes, got ',
                             CONVERT(CHAR(16), FirstInUtc, 120), ' - ', ISNULL(CONVERT(CHAR(16), LastOutUtc, 120), 'no out'), ', worked ', WorkedMinutes)
        FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @d5;
        RAISERROR(@msg, 16, 1);
    END
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @M5 AND Decision = 'Corrected')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d5 AND Decision IS NULL)
        RAISERROR('FAIL late arrival on a lone punch: the evening''s missing punch should be the one corrected, nothing left to decide.', 16, 1);

    /* the morning's late arrival corrected to 08:00: its one punch is a late IN (nearer the shift's start), so the time
       replaces the IN as before - not the missing punch's Correct */
    DECLARE @t3 DATETIME2 = DATEADD(MINUTE, 8 * 60, CAST(@d3 AS DATETIME2));
    EXEC attendance.usp_Anomaly_Decide @AnomalyId = @L3, @Decision = 'Correct', @CorrectedTimeUtc = @t3, @Note = NULL, @DecidedByUserId = NULL;
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @E AND WorkDate = @d3 AND FirstInUtc = @t3)
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @L3 AND Decision = 'Corrected')
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE AnomalyId = @M3 AND Decision = 'Corrected')
        RAISERROR('FAIL late arrival on a lone punch: a late IN corrected should stay the late arrival''s own Correct (the time is the IN).', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO
/* ---- Phase 15: the 1st worked by a night worker whose last night of the month before is not saved as a night ---- */
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
BEGIN TRAN;
BEGIN TRY
    DECLARE @msg NVARCHAR(2000), @h VARCHAR(64), @rid INT, @d DATE;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @PM DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
    DECLARE @PPEnd DATE = DATEADD(DAY, -1, @PM);                -- the last day of the month before: not rebuilt
    DECLARE @Dep INT = (SELECT TOP 1 DepartmentId FROM hr.DEPARTMENT ORDER BY DepartmentId);
    DECLARE @Pos INT = (SELECT TOP 1 PositionId FROM hr.[POSITION] ORDER BY PositionId);
    UPDATE core.SETTING SET SettingValue = '4' WHERE SettingKey = 'OvernightAttributionHours';
    IF NOT EXISTS (SELECT 1 FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode')
        INSERT INTO core.SETTING (SettingKey, SettingValue, DataType) VALUES ('PunchDirectionMode', 'Alternate', 'string');
    UPDATE core.SETTING SET SettingValue = 'Alternate' WHERE SettingKey = 'PunchDirectionMode';     -- production's (handoff §6)
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'qa3.rb.owner15', N'x', 1);
    DECLARE @Owner INT = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @Owner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 Rebuild First Night', 1);
    DECLARE @B INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB15 Morning', '06:00', '14:00', NULL, 0, 0, 1);
    DECLARE @Mor INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB15 Evening', '15:00', '23:00', NULL, 0, 0, 1);
    DECLARE @Eve INT = SCOPE_IDENTITY();
    INSERT INTO attendance.SHIFT (Name, StartTime, EndTime, GraceMinutes, CrossesMidnight, BreakMinutes, IsActive)
    VALUES (N'QA3 RB15 Night', '22:00', '06:00', NULL, 1, 0, 1);
    DECLARE @Nig INT = SCOPE_IDENTITY();
    INSERT INTO attendance.STAFFING_REQUIREMENT (BranchId, DayOfWeek, ShiftId, MinOnDuty, IsActive)
    VALUES (@B, NULL, @Mor, 1, 1), (@B, NULL, @Eve, 1, 1), (@B, NULL, @Nig, 1, 1);
    INSERT INTO hr.EMPLOYEE (BranchId, DepartmentId, PositionId, FullName, HireDate)
    VALUES (@B, @Dep, @Pos, N'QA3 FirstNight J', '2020-01-01'), (@B, @Dep, @Pos, N'QA3 FirstNight Q', '2020-01-01'),
           (@B, @Dep, @Pos, N'QA3 FirstNight E', '2020-01-01');
    DECLARE @J INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 FirstNight J' AND BranchId = @B),
            @Q INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 FirstNight Q' AND BranchId = @B),
            @E INT = (SELECT EmployeeId FROM hr.EMPLOYEE WHERE FullName = N'QA3 FirstNight E' AND BranchId = @B);
    DECLARE @Dev INT = (SELECT TOP 1 DeviceId FROM attendance.DEVICE ORDER BY DeviceId);
    IF @Dev IS NULL BEGIN INSERT INTO attendance.DEVICE (SerialNumber, BranchId) VALUES ('QA3-RB-0015', @B); SET @Dev = SCOPE_IDENTITY(); END
    DECLARE @d1 DATE = @PM, @d2 DATE = DATEADD(DAY, 1, @PM), @d3 DATE = DATEADD(DAY, 2, @PM), @d4 DATE = DATEADD(DAY, 3, @PM),
            @d5 DATE = DATEADD(DAY, 4, @PM), @d10 DATE = DATEADD(DAY, 9, @PM);
    DECLARE @Stray DATETIME2 = DATEADD(MINUTE, 6 * 60 + 5, CAST(@d1 AS DATETIME2));      -- J's out of last month's last night

    /* the month before was not rebuilt: its draft has J and Q on the morning on its last day. J worked its night (21:55
       to 06:05 on the 1st) and works nights from the 1st to the 3rd, rests on the 4th (nothing that day but the 3rd's
       06:05 out), and works nights again from the 5th to the 10th. Q also works nights from the 2nd, but worked a MORNING
       on the 1st (06:05 to 14:05) after resting the night before. E works evenings, 15:00 to 23:00, a quarter of an hour
       late on the 2nd, and on the 3rd has one punch, 22:55 - the evening's end, the IN forgotten */
    INSERT INTO attendance.SHIFT_ASSIGNMENT (EmployeeId, ShiftId, WorkDate, IsRestDay) VALUES (@J, @Mor, @PPEnd, 0), (@Q, @Mor, @PPEnd, 0);
    DECLARE @p TABLE (E INT NOT NULL, T DATETIME2 NOT NULL);
    SET @d = @PPEnd;
    WHILE @d <= @d10
    BEGIN
        IF @d <> @d4
            INSERT INTO @p VALUES (@J, DATEADD(MINUTE, 21 * 60 + 55, CAST(@d AS DATETIME2))), (@J, DATEADD(MINUTE, 6 * 60 + 5, CAST(DATEADD(DAY, 1, @d) AS DATETIME2)));
        IF @d >= @d2
            INSERT INTO @p VALUES (@Q, DATEADD(MINUTE, 21 * 60 + 55, CAST(@d AS DATETIME2))), (@Q, DATEADD(MINUTE, 6 * 60 + 5, CAST(DATEADD(DAY, 1, @d) AS DATETIME2)));
        IF @d >= @d1 AND @d <> @d3
            INSERT INTO @p VALUES (@E, DATEADD(MINUTE, CASE WHEN @d = @d2 THEN 15 * 60 + 15 ELSE 15 * 60 END, CAST(@d AS DATETIME2))),
                                  (@E, DATEADD(MINUTE, 23 * 60, CAST(@d AS DATETIME2)));
        SET @d = DATEADD(DAY, 1, @d);
    END
    INSERT INTO @p VALUES (@Q, DATEADD(MINUTE, 6 * 60 + 5, CAST(@d1 AS DATETIME2))), (@Q, DATEADD(MINUTE, 14 * 60 + 5, CAST(@d1 AS DATETIME2))),
                          (@E, DATEADD(MINUTE, 22 * 60 + 55, CAST(@d3 AS DATETIME2)));
    INSERT INTO attendance.RAW_DEVICE_LOG (DeviceId, EnrollPin, EmployeeId, PunchTimeUtc, PunchType, [Source], DedupHash, IsProcessed)
    SELECT @Dev, 'QA3RB15', E, T, 0, 'Device', CONCAT('QA3-RB15-', NEWID()), 0 FROM @p;

    SELECT * INTO #plan FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner);
    /* J's 1st: its 06:05 set aside as last month's night's out, the night 21:55 to 06:05 the next morning, to confirm */
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @d1 AND Reason = 'PrevNightOutWorked' AND NeedsConfirm = 1
                   AND NewShiftId = @Nig AND NewIsRestDay = 0 AND PunchCount = 2 AND PrevNightOutPunch = @Stray
                   AND FirstPunch = DATEADD(MINUTE, 21 * 60 + 55, CAST(@d1 AS DATETIME2))
                   AND LastPunch = DATEADD(MINUTE, 6 * 60 + 5, CAST(@d2 AS DATETIME2)))
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st worked): J''s 1st should be a night to confirm with its first punch set aside, got ',
                             Reason, ' shift ', NewShiftId, ' punches ', PunchCount, ' ', CONVERT(CHAR(16), FirstPunch, 120), '..',
                             CONVERT(CHAR(16), LastPunch, 120), ' set aside ', ISNULL(CONVERT(CHAR(16), PrevNightOutPunch, 120), 'none'))
        FROM #plan WHERE EmployeeId = @J AND WorkDate = @d1;
        RAISERROR(@msg, 16, 1);
    END
    /* ... and the nights after it are nights, not 16-hour mornings, up to the rest day, which is a rest day */
    IF (SELECT COUNT(*) FROM #plan WHERE EmployeeId = @J AND WorkDate IN (@d2, @d3, @d5) AND NewShiftId = @Nig AND PunchCount = 2 AND NeedsConfirm = 0) <> 3
       OR NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND WorkDate = @d4 AND NewIsRestDay = 1 AND PunchCount = 0)
       OR EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @J AND Reason IN ('LongDay', 'OnePunch', 'PrevNightOut'))
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st worked): J''s nights from the 2nd should be nights and the 4th a rest day, got ',
                             (SELECT STRING_AGG(CONCAT(CONVERT(CHAR(5), WorkDate, 110), ' ', Reason, ' ', PunchCount), '; ') WITHIN GROUP (ORDER BY WorkDate)
                              FROM #plan WHERE EmployeeId = @J AND WorkDate <= @d5));
        RAISERROR(@msg, 16, 1);
    END
    /* Q's morning on the 1st (a night worker) keeps both its punches: its second is no night's start */
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @Q AND WorkDate = @d1 AND NewShiftId = @Mor AND PunchCount = 2
                   AND PrevNightOutPunch IS NULL AND NeedsConfirm = 0)
       OR EXISTS (SELECT 1 FROM #plan WHERE PrevNightOutPunch IS NOT NULL AND NOT (EmployeeId = @J AND WorkDate = @d1))
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): a night worker''s morning on the 1st should keep its punches, and only J''s 1st sets one aside.', 16, 1);

    /* with the night saved on the day before (a draft row is enough), the night takes the 06:05: nothing is set aside */
    SAVE TRAN rb15_night;
    UPDATE attendance.SHIFT_ASSIGNMENT SET ShiftId = @Nig WHERE EmployeeId = @J AND WorkDate = @PPEnd;
    IF EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner) WHERE EmployeeId = @J AND (PrevNightOutPunch IS NOT NULL OR NeedsConfirm = 1))
       OR NOT EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner)
                      WHERE EmployeeId = @J AND WorkDate = @d1 AND NewShiftId = @Nig AND PunchCount = 2)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): with a night saved on the day before, J''s 1st should be a plain night.', 16, 1);
    ROLLBACK TRAN rb15_night;

    /* E's 3rd, one punch at 22:55, is a day to confirm (the night starts nearest it): the person knows it was her evening */
    IF NOT EXISTS (SELECT 1 FROM #plan WHERE EmployeeId = @E AND WorkDate = @d3 AND NeedsConfirm = 1 AND PunchCount = 1)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): setup - E''s 3rd should be a one-punch day to confirm.', 16, 1);
    DECLARE @choices NVARCHAR(MAX) = CONCAT(N'[{"employeeId":', @E, N',"workDate":"', CONVERT(CHAR(10), @d3, 120), N'","shiftId":', @Eve, N',"isRestDay":false}]');
    SELECT TOP 1 @h = PlanHash FROM #plan;
    DECLARE @c TABLE (RebuildId INT, MonthDate DATE, FromDate DATE, ToDate DATE, DaysChanged INT, DaysChosen INT, BranchesApproved INT, Branches INT, ExcuseLateEarly BIT);
    INSERT INTO @c EXEC attendance.usp_RosterRebuild_Commit @MonthDate = @PM, @BranchId = @B, @PlanHash = @h, @ChoicesJson = @choices,
                                                            @ExcuseLateEarly = 1, @CallerUserId = @Owner;
    SELECT @rid = RebuildId FROM @c;
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_DAY WHERE RebuildId = @rid AND EmployeeId = @J AND WorkDate = @d1
                   AND Reason = 'PrevNightOutWorked' AND AfterShiftId = @Nig AND PunchCount = 2)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): the 1st should be saved as the night and logged as PrevNightOutWorked.', 16, 1);
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;

    /* the 1st's record still holds the 06:05 (the day before is not a night): the one day to check, 2 punches planned, 3 saved */
    IF NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD WHERE RebuildId = @rid AND FinishedAtUtc IS NOT NULL AND DaysToCheck = 1)
       OR NOT EXISTS (SELECT 1 FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @rid AND EmployeeId = @J AND WorkDate = @d1
                      AND PlanPunches = 2 AND SavedPunches = 3)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st worked): the 1st should be the one day to check, named: ',
                             (SELECT STRING_AGG(CONCAT(EmployeeId, ' ', CONVERT(CHAR(10), WorkDate, 120), ' ', PlanPunches, '/', SavedPunches), '; ')
                              FROM attendance.ROSTER_REBUILD_CHECK WHERE RebuildId = @rid));
        RAISERROR(@msg, 16, 1);
    END
    /* ... named so by the result (the days to check say which one is the 1st with a punch set aside) */
    DECLARE @named TABLE (EmployeeId INT, FullName NVARCHAR(200), BranchId INT, WorkDate DATE, PlanPunches INT, SavedPunches INT,
                          NextToConfirmed BIT, PrevNightOut BIT);
    INSERT INTO @named EXEC attendance.usp_RosterRebuild_GetDaysToCheck @RebuildId = @rid, @CallerUserId = @Owner;
    IF NOT EXISTS (SELECT 1 FROM @named WHERE EmployeeId = @J AND WorkDate = @d1 AND PrevNightOut = 1 AND NextToConfirmed = 0)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): the day to check should be named as the 1st with a punch set aside.', 16, 1);
    /* ... measured from that punch, its "early departure" is not excused, and every undecided row of the day says why */
    DECLARE @PrevNote NVARCHAR(300) = CONCAT(N'Roster rebuilt from attendance (#', @rid,
        N'): the first punch of this day, 06:05, is the end of last month''s last night. Enter this day on Daily attendance with its own times.');
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d1 AND Decision IS NOT NULL)
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @J AND WorkDate = @d1 AND FirstInUtc = @Stray)
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d1 AND [Type] = 'MissingPunch' AND Note = @PrevNote)
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d1 AND ISNULL(Note, N'') <> @PrevNote)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st worked): the 1st''s rows should be undecided with the note, got ',
                             (SELECT STRING_AGG(CONCAT([Type], ' ', [Minutes], ' ', ISNULL(Decision, 'undecided'), ' ', ISNULL(Note, 'no note')), '; ')
                              FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d1));
        RAISERROR(@msg, 16, 1);
    END
    /* the nights after it worked out as nights, the rest day with nothing to decide */
    IF (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD
        WHERE EmployeeId = @J AND WorkDate IN (@d2, @d3, @d5) AND WorkedMinutes = 480
          AND FirstInUtc = DATEADD(MINUTE, 21 * 60 + 55, CAST(WorkDate AS DATETIME2))
          AND LastOutUtc = DATEADD(MINUTE, 6 * 60 + 5, CAST(DATEADD(DAY, 1, WorkDate) AS DATETIME2))) <> 3
       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate BETWEEN @d2 AND @d5)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): J''s nights from the 2nd should be 21:55 to 06:05, 480 minutes, with nothing to decide.', 16, 1);

    /* E: the real lateness of the 2nd is excused; the 3rd's one punch is the evening's end - its "late arrival" (7h55m)
       is the missing IN, left undecided with a note (it was excused, while a night of the same shape was not) */
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d2 AND [Type] = 'LateArrival'
                   AND Decision = 'Excused' AND Note = CONCAT(N'Excused when the roster was rebuilt from attendance (#', @rid, N').'))
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): E''s late arrival of the 2nd should be excused.', 16, 1);
    IF NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'LateArrival' AND Decision IS NULL
                   AND Note = CONCAT(N'Not excused when the roster was rebuilt from attendance (#', @rid,
                                     N'): the day''s one punch is nearer the shift''s end than its start - it is the time out, and the time in is missing. Enter the missing IN.'))
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'MissingPunch' AND Decision IS NULL)
    BEGIN
        SELECT @msg = CONCAT('FAIL rebuild_from_attendance (the 1st worked): E''s lone evening punch should leave its late arrival undecided with the note, got ',
                             (SELECT STRING_AGG(CONCAT([Type], ' ', [Minutes], ' ', ISNULL(Decision, 'undecided'), ' ', ISNULL(Note, 'no note')), '; ')
                              FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3));
        RAISERROR(@msg, 16, 1);
    END

    /* a finish run again (Try again, the nightly net) leaves it the same: excused again by the excuse-all, taken back again */
    UPDATE attendance.ROSTER_MONTH SET RederivedAt = NULL WHERE BranchId = @B AND MonthDate = @PM;
    EXEC attendance.usp_RosterRebuild_Finish @RebuildId = @rid, @CallerUserId = @Owner, @Quiet = 1;
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @J AND WorkDate = @d1 AND (Decision IS NOT NULL OR ISNULL(Note, N'') <> @PrevNote))
       OR NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY WHERE EmployeeId = @E AND WorkDate = @d3 AND [Type] = 'LateArrival' AND Decision IS NULL)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): a second finish should leave the 1st and E''s 3rd undecided with their notes.', 16, 1);

    /* a second plan keeps the 1st: the same punches, the night saved */
    IF NOT EXISTS (SELECT 1 FROM attendance.fn_RosterRebuild_Plan(@PM, @B, @Owner)
                   WHERE EmployeeId = @J AND WorkDate = @d1 AND Reason = 'PrevNightOutWorked' AND PrevChoice = 1 AND NewShiftId = @Nig AND Changed = 0)
        RAISERROR('FAIL rebuild_from_attendance (the 1st worked): a second plan should keep the 1st as the night.', 16, 1);

    IF @@TRANCOUNT > 0 ROLLBACK;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    DECLARE @failure NVARCHAR(4000) = ERROR_MESSAGE();
    RAISERROR(@failure, 16, 1);
END CATCH;
GO
PRINT 'ok rebuild_from_attendance';
