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
   while the commit was writing (simulated by a trigger), a chosen shift that is not one of the branch's.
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
            SET @expect = N'A shift can only be chosen for a day with one punch.';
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
        ELSE              /* a chosen shift that is not one of the branch's (an active shift nobody works there) */
        BEGIN
            SET @choices = CONCAT(N'[{"employeeId":', @E, N',"workDate":"', CONVERT(CHAR(10), @PM, 120), N'","shiftId":', @Other, N',"isRestDay":false}]');
            SET @expect = N'Choose one of the branch''s shifts or a rest day for each day with one punch.';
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
    IF ISNULL(@err, N'') <> N'A shift can only be chosen for a day with one punch.'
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
PRINT 'ok rebuild_from_attendance';
