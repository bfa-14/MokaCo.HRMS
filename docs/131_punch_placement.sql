/* ============================================================================
   131_punch_placement.sql - punches on the right day: a punch can be placed on its own day or the day before and read
   as an IN, an OUT or not at all; an automatic rule places the certain cases; "Check the punches" holds the overtime of
   the rest until HR decides.

   WHY (30 Nov 2026, the owner's case and an evening employee's November): three rules met.
     1. attendance.fn_AttributedWorkDate moves a punch back to the day before only when that day has a ROSTERED shift
        crossing midnight;
     2. in 'Alternate' mode the day rule reads In or Out from the punch's position in the day only;
     3. nothing could say "this punch is the time out of the day before": RAW_DEVICE_LOG has no override and the
        correction / day-report rule refused a time on the next day.
   So an evening's after-midnight OUT became the next day's first IN, paired with that day's real IN into a 14-hour day
   with silent overtime, while the evening stayed a silent 'Absent' or had no record.

   WHAT (all inert until a setting is filled: with PunchAutoFrom empty and no placement, every record is exactly what
   it was, in 'Alternate' and in 'Device' mode - proved by re-deriving a month before and after):
     attendance.PUNCH_PLACEMENT          one row: this punch (employee + time) counts on day X, read as IN, OUT, not at
                                         all (SKIP) or as it comes (NULL = kept on that day). Raw punches are never
                                         edited (their type and time are in DedupHash).
     fn_AttributedWorkDate               a marked block inserted IN PLACE after the first BEGIN of the database's own
                                         text: a placement answers first. Its twelve callers follow.
     attendance.fn_DayPunchRoles         the one place the kept punches of a day and the role of each are decided (the
                                         day rule, the drawer, the automatic rule, the report).
     usp_PunchPlacement_Auto             from PunchAutoFrom only: an evening's or a night's out after midnight goes back
                                         to the day before when the case is certain (rules T1, T2, A, B; a repeat press
                                         set aside, R). Trusted check-out keys (terminals measured as reliable) count.
     PunchCheck                          a new anomaly type (CK_AttAnomaly_Type re-created): a day far longer than its
                                         shift, worked outside the rostered shift, or whose first punch in the small
                                         hours may be the day before's out. Its overtime is held at 0 until decided;
                                         it blocks payroll readiness through the existing undecided-anomaly counts.
     HR tools                            place / keep / read as / set aside / take back a punch, with a preview of both
                                         days and "the same for the following days"; give a manual day back to the
                                         machine; decide a check. A time out the next morning is accepted by a
                                         correction when no punch is counted there, and by an employee's day report
                                         as it is (HR places such a punch before accepting it).
     usp_Attendance_ProcessPunches       the API's processor: production's usp_Attendance_ProcessRawLogs, unchanged,
                                         wrapped (the rule first, the changed days and the day after re-derived).

   LIVE TEXTS (trap 50). Edited IN PLACE (a block inserted, the rest kept byte for byte, each edited text tried in a
   transaction that is rolled back before anything is applied): attendance.fn_AttributedWorkDate (production's own
   text: the block goes after its first BEGIN following RETURNS, found outside comments and strings, with the
   function's own parameter names), attendance.usp_Anomaly_Decide, attendance.usp_Correction_Create,
   attendance.usp_DayReport_Create, attendance.fn_RosterRebuild_Plan, attendance.fn_RosterRebuild_AttributionGaps (a
   punch set aside counts on no day there either, so a rebuild finish finds no day to check). REDEFINED from the body a
   database with scripts 124..130 holds (recognised by its SHA-256): attendance.usp_Attendance_SyncAnomalies,
   usp_Attendance_ComputeDay.
   A text this script does not recognise prints a line starting "OWNER CHECK (131):" naming it and NOTHING is applied;
   sqlcmd ends without an error. deploy/update-prod.sh (and update-test.sh) then read 131 as still missing and stop
   before the API is deployed: the database stays as it was and the running API keeps calling the old procedures (a new
   API run against such a database falls back to them too). Send the line and the object's text. A name this script
   creates that already belongs to another object (a table without this script's columns, a module without its words)
   is an OWNER CHECK line too, followed by an error that stops sqlcmd -b at once (nothing applied).

   SWITCHING ON: run usp_PunchPlacement_AutoRange @DryRun = 1 for the month (Daily attendance, "Check a month before
   switching on") on a fresh test copy, read it, then set PunchAutoFrom (Settings, Attendance).

   MARKER for the deploy guard (Scripts.Required, deploy/check-scripts.sql): attendance.usp_PunchCheck_Decide, created
   LAST. Needs 124, 125, 126 and 128. Idempotent: a second run changes nothing and fails nothing. Pure ASCII.
   Apply: sqlcmd -S <server> -U <login> -C -I -b -d <database> -i docs/131_punch_placement.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ==================================== 0. prerequisites ==================================== */
IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NULL OR OBJECT_ID('attendance.usp_RosterRebuild_GetDaysToCheck') IS NULL
   OR OBJECT_ID('security.fn_UserHasFullAccess') IS NULL OR OBJECT_ID('security.fn_FullAccess_HeaderAt') IS NULL
   OR OBJECT_ID('payroll.usp_LineEdit_GetForPayslip') IS NULL OR OBJECT_ID('attendance.usp_Attendance_ReprocessDay') IS NULL
   OR OBJECT_ID('report.usp_Report_WorkedTime_PunchDaysByShift') IS NULL OR OBJECT_ID('attendance.fn_ShiftHoursOn') IS NULL
   OR OBJECT_ID('hr.fn_CallerScope') IS NULL OR OBJECT_ID('payroll.fn_IsPeriodPaid') IS NULL
BEGIN
    RAISERROR('131_punch_placement.sql needs scripts 124, 125, 126 and 128 (hr.usp_Employee_SetExempt, attendance.usp_RosterRebuild_GetDaysToCheck, security.fn_UserHasFullAccess, payroll.usp_LineEdit_GetForPayslip). Apply them first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* a name this script creates that already exists must be its own (a table with a column of ours, a module whose text
   says "script 131"): anything else is named in an OWNER CHECK line and the script stops with an error, nothing applied
   (Kind 'name': the later batches could not even compile against another table of that name) */
IF OBJECT_ID('tempdb..#s131_owner') IS NOT NULL DROP TABLE #s131_owner;
CREATE TABLE #s131_owner (Seq INT IDENTITY(1,1) PRIMARY KEY, Line NVARCHAR(2000) NOT NULL, Kind VARCHAR(4) NOT NULL DEFAULT ('text'));
DECLARE @own TABLE (Name NVARCHAR(128) NOT NULL, OwnColumn NVARCHAR(128) NULL);
INSERT INTO @own (Name, OwnColumn) VALUES
    (N'attendance.PUNCH_PLACEMENT', N'CreatedByUserId'), (N'attendance.PUNCH_PLACEMENT_LOG', N'RunId'),
    (N'attendance.PUNCH_CHECK', N'DayBeforeWhy'), (N'attendance.DEVICE_PUNCH_KEYS', N'OutOnLastPct'),
    (N'attendance.MANUAL_DAY_RELEASE', N'ReleaseId'),
    (N'attendance.tr_PunchPlacementLog_KeepForever', NULL), (N'attendance.tr_ManualDayRelease_KeepForever', NULL),
    (N'attendance.fn_PunchConst', NULL), (N'attendance.fn_PunchAutoFrom', NULL), (N'attendance.fn_PunchLimit', NULL),
    (N'attendance.fn_PunchCutoff', NULL), (N'attendance.fn_DeviceOutKeyTrusted', NULL), (N'attendance.fn_DayPunchRoles', NULL),
    (N'attendance.fn_PunchDayFigures', NULL), (N'attendance.fn_PunchCallerMay', NULL), (N'attendance.fn_PunchCheckRows', NULL),
    (N'attendance.usp_PunchPlacement_Auto', NULL), (N'attendance.usp_PunchPlacement_Put', NULL),
    (N'attendance.usp_PunchPlacement_RederiveDay', NULL), (N'attendance.usp_PunchPlacement_RederiveDays', NULL),
    (N'attendance.usp_PunchPlacement_RederiveRun', NULL), (N'attendance.usp_Attendance_GiveBackApply', NULL),
    (N'attendance.usp_PunchPlacement_Place', NULL), (N'attendance.usp_PunchPlacement_TakeBack', NULL),
    (N'attendance.usp_Attendance_GiveBackDay', NULL), (N'attendance.usp_PunchPlacement_GetDay', NULL),
    (N'attendance.usp_PunchPlacement_GetLog', NULL), (N'attendance.usp_PunchPlacement_AutoRange', NULL),
    (N'attendance.usp_PunchPlacement_RemoveAuto', NULL), (N'attendance.usp_PunchPlacement_Sweep', NULL),
    (N'attendance.usp_PunchCheck_GetList', NULL), (N'attendance.usp_DevicePunchKeys_Measure', NULL),
    (N'attendance.usp_DevicePunchKeys_Set', NULL), (N'attendance.usp_DevicePunchKeys_Get', NULL),
    (N'attendance.usp_Attendance_ProcessPunches', NULL), (N'attendance.usp_Attendance_ReprocessDays', NULL),
    (N'report.usp_Report_WorkedTime_PunchDaysRead', NULL), (N'attendance.usp_PunchCheck_Decide', NULL);
INSERT INTO #s131_owner (Line, Kind)
SELECT CONCAT(N'OWNER CHECK (131): ', o.Name, N' already exists and is not this script''s (',
              CASE WHEN o.OwnColumn IS NOT NULL THEN CONCAT(N'no column ', o.OwnColumn) ELSE N'its text does not say script 131' END,
              N'). Nothing was applied; send its definition.'), 'name'
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND COL_LENGTH(o.Name, o.OwnColumn) IS NULL)
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 131%'));
GO
/* ==================================== 1. the guards: every object this script edits or redefines, recognised before
   anything is written ==================================== */
/* #s131_body: after the header of a function's own text, the position just after the first word BEGIN that follows
   the first word RETURNS - both found outside comments (-- and /* */, which nest), strings, [names] and "names" (the
   scanner idea of trap 41). 0 when either is not there. */
IF OBJECT_ID('tempdb..#s131_body') IS NOT NULL DROP PROCEDURE #s131_body;
IF OBJECT_ID('tempdb..#s131_find') IS NOT NULL DROP PROCEDURE #s131_find;
IF OBJECT_ID('tempdb..#s131_edit') IS NOT NULL DROP TABLE #s131_edit;
GO
CREATE PROCEDURE #s131_body
    @Def  NVARCHAR(MAX),
    @Head INT,
    @At   INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Len INT = DATALENGTH(@Def) / 2, @i INT = @Head, @c NCHAR(1), @n NCHAR(1), @Depth INT = 0,
            @InLine BIT = 0, @InStr BIT = 0, @InBr BIT = 0, @InQ BIT = 0, @Seen BIT = 0;
    SET @At = 0;
    IF @Def IS NULL OR @Head IS NULL OR @Head < 1 RETURN 0;
    WHILE @i <= @Len
    BEGIN
        SET @c = SUBSTRING(@Def, @i, 1);
        SET @n = SUBSTRING(@Def, @i + 1, 1);
        IF @InLine = 1 BEGIN IF @c = NCHAR(10) SET @InLine = 0; SET @i += 1; CONTINUE; END
        IF @Depth > 0
        BEGIN
            IF @c = N'/' AND @n = N'*' BEGIN SET @Depth += 1; SET @i += 2; CONTINUE; END
            IF @c = N'*' AND @n = N'/' BEGIN SET @Depth -= 1; SET @i += 2; CONTINUE; END
            SET @i += 1; CONTINUE;
        END
        IF @InStr = 1 BEGIN IF @c = N'''' SET @InStr = 0; SET @i += 1; CONTINUE; END     -- '' closes and opens again
        IF @InBr = 1  BEGIN IF @c = N']' SET @InBr = 0;  SET @i += 1; CONTINUE; END
        IF @InQ = 1   BEGIN IF @c = N'"' SET @InQ = 0;   SET @i += 1; CONTINUE; END
        IF @c = N'-' AND @n = N'-' BEGIN SET @InLine = 1; SET @i += 2; CONTINUE; END
        IF @c = N'/' AND @n = N'*' BEGIN SET @Depth = 1;  SET @i += 2; CONTINUE; END
        IF @c = N'''' BEGIN SET @InStr = 1; SET @i += 1; CONTINUE; END
        IF @c = N'['  BEGIN SET @InBr = 1;  SET @i += 1; CONTINUE; END
        IF @c = N'"'  BEGIN SET @InQ = 1;   SET @i += 1; CONTINUE; END
        IF @i = 1 OR SUBSTRING(@Def, @i - 1, 1) NOT LIKE N'[A-Za-z0-9_@#$]'
        BEGIN
            IF @Seen = 0 AND UPPER(SUBSTRING(@Def, @i, 7)) = N'RETURNS' AND SUBSTRING(@Def, @i + 7, 1) NOT LIKE N'[A-Za-z0-9_@#$]'
            BEGIN SET @Seen = 1; SET @i += 7; CONTINUE; END
            IF @Seen = 1 AND UPPER(SUBSTRING(@Def, @i, 5)) = N'BEGIN' AND SUBSTRING(@Def, @i + 5, 1) NOT LIKE N'[A-Za-z0-9_@#$]'
            BEGIN SET @At = @i + 5; RETURN 0; END
        END
        SET @i += 1;
    END
    RETURN 0;
END;
GO

/* #s131_find: how many times a statement starts in the code of a text - outside comments (-- and /* */, nested),
   strings, [names] and "names", the same scanner - and where the first such one starts (0 when none). A copy of the
   statement quoted in a comment (a history note) or in a string is not counted, so a block never lands inside one. */
CREATE PROCEDURE #s131_find
    @Def    NVARCHAR(MAX),
    @Anchor NVARCHAR(400),
    @Count  INT OUTPUT,
    @At     INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Count = 0, @At = 0;
    IF @Def IS NULL OR @Anchor IS NULL OR @Anchor = N'' RETURN 0;
    DECLARE @hits TABLE (Pos INT NOT NULL PRIMARY KEY);
    DECLARE @p INT = CHARINDEX(@Anchor, @Def);
    WHILE @p > 0
    BEGIN
        INSERT INTO @hits (Pos) VALUES (@p);
        SET @p = CHARINDEX(@Anchor, @Def, @p + 1);
    END
    IF NOT EXISTS (SELECT 1 FROM @hits) RETURN 0;
    DECLARE @Last INT = (SELECT MAX(Pos) FROM @hits), @Next INT = (SELECT MIN(Pos) FROM @hits);
    DECLARE @i INT = 1, @c NCHAR(1), @n NCHAR(1), @Depth INT = 0, @InLine BIT = 0, @InStr BIT = 0, @InBr BIT = 0, @InQ BIT = 0;
    WHILE @i <= @Last AND @Next IS NOT NULL
    BEGIN
        /* a statement whose start was passed inside the two characters that open a comment starts in no code */
        WHILE @Next IS NOT NULL AND @Next < @i SET @Next = (SELECT MIN(Pos) FROM @hits WHERE Pos > @Next);
        IF @Next = @i
        BEGIN
            IF @InLine = 0 AND @Depth = 0 AND @InStr = 0 AND @InBr = 0 AND @InQ = 0
            BEGIN
                SET @Count += 1;
                IF @At = 0 SET @At = @i;
            END
            SET @Next = (SELECT MIN(Pos) FROM @hits WHERE Pos > @Next);
        END
        SET @c = SUBSTRING(@Def, @i, 1);
        SET @n = SUBSTRING(@Def, @i + 1, 1);
        IF @InLine = 1 BEGIN IF @c = NCHAR(10) SET @InLine = 0; SET @i += 1; CONTINUE; END
        IF @Depth > 0
        BEGIN
            IF @c = N'/' AND @n = N'*' BEGIN SET @Depth += 1; SET @i += 2; CONTINUE; END
            IF @c = N'*' AND @n = N'/' BEGIN SET @Depth -= 1; SET @i += 2; CONTINUE; END
            SET @i += 1; CONTINUE;
        END
        IF @InStr = 1 BEGIN IF @c = N'''' SET @InStr = 0; SET @i += 1; CONTINUE; END     -- '' closes and opens again
        IF @InBr = 1  BEGIN IF @c = N']' SET @InBr = 0;  SET @i += 1; CONTINUE; END
        IF @InQ = 1   BEGIN IF @c = N'"' SET @InQ = 0;   SET @i += 1; CONTINUE; END
        IF @c = N'-' AND @n = N'-' BEGIN SET @InLine = 1; SET @i += 2; CONTINUE; END
        IF @c = N'/' AND @n = N'*' BEGIN SET @Depth = 1;  SET @i += 2; CONTINUE; END
        IF @c = N'''' BEGIN SET @InStr = 1; SET @i += 1; CONTINUE; END
        IF @c = N'['  BEGIN SET @InBr = 1;  SET @i += 1; CONTINUE; END
        IF @c = N'"'  BEGIN SET @InQ = 1;   SET @i += 1; CONTINUE; END
        SET @i += 1;
    END
    RETURN 0;
END;
GO

/* The edits, decided here and kept in #s131_edit for section 4 (the in-place blocks) - NewText is the object's whole
   text with the block in it and CREATE made ALTER, NULL when the block is already there. */
CREATE TABLE #s131_edit (Seq INT NOT NULL PRIMARY KEY, Name NVARCHAR(128) NOT NULL, Marker NVARCHAR(80) NOT NULL,
                         NewText NVARCHAR(MAX) NULL);
DECLARE @nl NCHAR(1) = NCHAR(10);
DECLARE @Name NVARCHAR(128), @Def NVARCHAR(MAX), @Head INT, @At INT, @Anchor NVARCHAR(400), @Block NVARCHAR(MAX),
        @Marker NVARCHAR(80), @Seq INT, @Count INT, @P1 SYSNAME, @P2 SYSNAME, @T1 SYSNAME, @T2 SYSNAME;

/* ---- 1a. attendance.fn_AttributedWorkDate: production's own text; the block after its first BEGIN ---- */
SELECT @Name = N'attendance.fn_AttributedWorkDate', @Marker = N'script 131 (punch placement)';
SET @Def = OBJECT_DEFINITION(OBJECT_ID(@Name));
IF @Def IS NULL
    INSERT INTO #s131_owner (Line) VALUES (CONCAT(N'OWNER CHECK (131): ', @Name, N' does not exist here. Nothing was applied.'));
ELSE IF CHARINDEX(@Marker, @Def) > 0
    INSERT INTO #s131_edit (Seq, Name, Marker, NewText) VALUES (1, @Name, @Marker, NULL);
ELSE
BEGIN
    SELECT @P1 = p.name, @T1 = TYPE_NAME(p.user_type_id) FROM sys.parameters p WHERE p.object_id = OBJECT_ID(@Name) AND p.parameter_id = 1;
    SELECT @P2 = p.name, @T2 = TYPE_NAME(p.user_type_id) FROM sys.parameters p WHERE p.object_id = OBJECT_ID(@Name) AND p.parameter_id = 2;
    SET @Count = (SELECT COUNT(*) FROM sys.parameters p WHERE p.object_id = OBJECT_ID(@Name) AND p.parameter_id > 0);
    SET @Head = security.fn_FullAccess_HeaderAt(@Def, @Name);
    SET @At = 0;
    IF @Head > 0 EXEC #s131_body @Def = @Def, @Head = @Head, @At = @At OUTPUT;
    IF ISNULL((SELECT type FROM sys.objects WHERE object_id = OBJECT_ID(@Name)), '') <> 'FN'
       OR ISNULL(@Count, 0) <> 2
       OR ISNULL((SELECT TYPE_NAME(p.user_type_id) FROM sys.parameters p WHERE p.object_id = OBJECT_ID(@Name) AND p.parameter_id = 0), N'') <> N'date'
       OR ISNULL((SELECT m.is_schema_bound FROM sys.sql_modules m WHERE m.object_id = OBJECT_ID(@Name)), 1) <> 0
       OR @T1 NOT IN (N'int', N'bigint') OR @T2 NOT IN (N'datetime2', N'datetime', N'smalldatetime')
       OR @Head = 0 OR @At = 0
        INSERT INTO #s131_owner (Line) VALUES (CONCAT(N'OWNER CHECK (131): ', @Name,
            N' is not the function this script edits (a scalar function of an employee and a punch time returning a date, not schema-bound, whose body starts with BEGIN after RETURNS: found ',
            ISNULL((SELECT type_desc FROM sys.objects WHERE object_id = OBJECT_ID(@Name)), N'?'), N' returning ',
            ISNULL((SELECT TYPE_NAME(p.user_type_id) FROM sys.parameters p WHERE p.object_id = OBJECT_ID(@Name) AND p.parameter_id = 0), N'a table'),
            N', ', ISNULL(@Count, 0), N' parameter(s) (', ISNULL(@T1, N'-'), N', ', ISNULL(@T2, N'-'), N')',
            CASE WHEN (SELECT m.is_schema_bound FROM sys.sql_modules m WHERE m.object_id = OBJECT_ID(@Name)) = 1 THEN N', schema-bound' ELSE N'' END,
            CASE WHEN @Head = 0 THEN N', no CREATE header of its own' WHEN @At = 0 THEN N', no BEGIN after RETURNS' ELSE N'' END,
            N'). Nothing was applied; send its text.'));
    ELSE
    BEGIN
        SET @Block = CONCAT(@nl,
            N'    /* script 131 (punch placement): a punch placed by HR or by the automatic rule (attendance.PUNCH_PLACEMENT) belongs', @nl,
            N'       to that day; a punch set aside keeps its day too (attendance.fn_DayPunchRoles leaves it out) */', @nl,
            N'    DECLARE @s131Day DATE = (SELECT pp.WorkDate FROM attendance.PUNCH_PLACEMENT pp', @nl,
            N'                             WHERE pp.EmployeeId = ', @P1, N' AND pp.PunchTimeUtc = ', @P2, N');', @nl,
            N'    IF @s131Day IS NOT NULL RETURN @s131Day;');
        SET @Def = STUFF(@Def, @At, 0, @Block);
        SET @Def = STUFF(@Def, @Head, 6, N'ALTER');
        INSERT INTO #s131_edit (Seq, Name, Marker, NewText) VALUES (1, @Name, @Marker, @Def);
    END
END

/* ---- 1b. the three procedures, the rebuild plan and its attribution check: the block after a statement found exactly
   once in the code (#s131_find: a copy in a comment or a string is not counted) ---- */
DECLARE @blocks TABLE (Seq INT PRIMARY KEY, Name NVARCHAR(128), Anchor NVARCHAR(400), Marker NVARCHAR(80), Block NVARCHAR(MAX));
INSERT INTO @blocks (Seq, Name, Anchor, Marker, Block) VALUES
 (2, N'attendance.usp_Anomaly_Decide',
     N'BEGIN RAISERROR(''A missing punch has no minutes to excuse or deduct: enter the missing time (Correct).'', 16, 1); RETURN 1; END',
     N'script 131 (punch check)',
     CONCAT(@nl,
     N'    /* script 131 (punch check): a punch check is decided with its own buttons (attendance.usp_PunchCheck_Decide, or a', @nl,
     N'       placement): no time is entered here, and a day worked outside its rostered shift is never excused */', @nl,
     N'    IF @Type = ''PunchCheck'' AND @Decision = ''Correct''', @nl,
     N'    BEGIN RAISERROR(''A punch check is decided with its own buttons: count the overtime, count the shift only, or change how a punch is read.'', 16, 1); RETURN 1; END', @nl,
     N'    IF @Type = ''PunchCheck'' AND @Decision = ''Excuse''', @nl,
     N'       AND EXISTS (SELECT 1 FROM attendance.PUNCH_CHECK pc WHERE pc.AnomalyId = @AnomalyId AND CHARINDEX(''OffShift'', pc.Reasons) > 0)', @nl,
     N'    BEGIN RAISERROR(''A day worked outside its rostered shift cannot be excused: keep the roster, enter the day by hand or change the roster.'', 16, 1); RETURN 1; END')),
 (3, N'attendance.usp_Correction_Create',
     N'DECLARE @LastDay DATE = CASE WHEN @Overnight = 1 THEN DATEADD(DAY, 1, @PaidDate) ELSE @PaidDate END;',
     N'script 131 (out the next morning)',
     CONCAT(@nl,
     N'    /* script 131 (out the next morning): a time out the next morning (before 12:00) is accepted for a day whose shift does', @nl,
     N'       not cross midnight, or that has no roster row, when no punch at or before it is counted on the next day; a punch', @nl,
     N'       counted there is placed on this day instead (Daily attendance, the day, Punches) */', @nl,
     N'    IF @Overnight = 0 AND @NewLastOutUtc IS NOT NULL AND CAST(@NewLastOutUtc AS DATE) = DATEADD(DAY, 1, @PaidDate)', @nl,
     N'       AND CAST(@NewLastOutUtc AS TIME) < ''12:00'' AND (@NewFirstInUtc IS NULL OR CAST(@NewFirstInUtc AS DATE) = @PaidDate)', @nl,
     N'    BEGIN', @nl,
     N'        DECLARE @s131Counted DATETIME2 = (SELECT MIN(k.PunchTimeUtc) FROM attendance.fn_DayPunchRoles(@PaidEmp, DATEADD(DAY, 1, @PaidDate)) k', @nl,
     N'                                          WHERE CAST(k.PunchTimeUtc AS DATE) = DATEADD(DAY, 1, @PaidDate) AND k.PunchTimeUtc <= @NewLastOutUtc);', @nl,
     N'        IF @s131Counted IS NOT NULL', @nl,
     N'        BEGIN', @nl,
     N'            DECLARE @s131Msg NVARCHAR(400) = CONCAT(FORMAT(@s131Counted, ''HH:mm'', ''en-US''), N'' on '', FORMAT(@s131Counted, ''d MMM'', ''en-US''),', @nl,
     N'                N'' is counted on '', FORMAT(@s131Counted, ''d MMM'', ''en-US''), N'': make that punch the time out of '', FORMAT(@PaidDate, ''d MMM'', ''en-US''),', @nl,
     N'                N'' instead (Daily attendance, the day, Punches).'');', @nl,
     N'            RAISERROR(''%s'', 16, 1, @s131Msg); RETURN 1;', @nl,
     N'        END', @nl,
     N'        SET @LastDay = DATEADD(DAY, 1, @PaidDate);', @nl,
     N'    END')),
 (4, N'attendance.usp_DayReport_Create',
     N'DECLARE @LastDay DATE = CASE WHEN @Overnight = 1 THEN DATEADD(DAY, 1, @WorkDate) ELSE @WorkDate END;',
     N'script 131 (report: out the next morning)',
     CONCAT(@nl,
     N'    /* script 131 (report: out the next morning): a time out the next morning (before 12:00) is accepted for a day whose', @nl,
     N'       shift does not cross midnight, or that has no roster row. The employee''s report goes to HR as it is: a punch counted', @nl,
     N'       on the next day is HR''s to place on this day before accepting it (the correction refuses that time until then) */', @nl,
     N'    IF @Overnight = 0 AND @ClaimedOut IS NOT NULL AND CAST(@ClaimedOut AS DATE) = DATEADD(DAY, 1, @WorkDate)', @nl,
     N'       AND CAST(@ClaimedOut AS TIME) < ''12:00'' AND (@ClaimedIn IS NULL OR CAST(@ClaimedIn AS DATE) = @WorkDate)', @nl,
     N'        SET @LastDay = DATEADD(DAY, 1, @WorkDate);')),
 (5, N'attendance.fn_RosterRebuild_Plan',
     N'ON x.EmployeeId = p.EmployeeId AND x.RawLogId = p.RawLogId AND x.T = p.T;',
     N'script 131 (punch placement)',
     CONCAT(@nl, @nl,
     N'    /* script 131 (punch placement): a punch placed by HR or by the automatic rule (attendance.PUNCH_PLACEMENT) belongs to', @nl,
     N'       the day it was placed on - the loops below give a day only the punches still free - and a punch set aside is not', @nl,
     N'       counted; attendance.fn_RosterRebuild_AttributionGaps asks attendance.fn_AttributedWorkDate, which agrees */', @nl,
     N'    UPDATE p SET Assigned = pp.WorkDate, Kept = CASE WHEN pp.[Role] = ''SKIP'' THEN 0 ELSE p.Kept END', @nl,
     N'    FROM @p p', @nl,
     N'    JOIN attendance.PUNCH_PLACEMENT pp ON pp.EmployeeId = p.EmployeeId AND pp.PunchTimeUtc = p.T;')),
 (6, N'attendance.fn_RosterRebuild_AttributionGaps',
     N'UPDATE @p SET WorkDate = attendance.fn_AttributedWorkDate(EmployeeId, T) WHERE Kept = 1;',
     N'script 131 (punch placement)',
     CONCAT(@nl,
     N'    /* script 131 (punch placement): a punch set aside (a SKIP placement) counts on no day, as the plan and', @nl,
     N'       attendance.fn_DayPunchRoles leave it out - its day stays its own, so the function above still gives it one */', @nl,
     N'    UPDATE p SET WorkDate = NULL', @nl,
     N'    FROM @p p', @nl,
     N'    JOIN attendance.PUNCH_PLACEMENT pp ON pp.EmployeeId = p.EmployeeId AND pp.PunchTimeUtc = p.T AND pp.[Role] = ''SKIP'';'));

/* block 4 replaces the earlier block of this script (its first text, on a database that already holds it): that block,
   found exactly once in the code, is what the new one takes the place of - the anchor stays where it was */
DECLARE @earlier TABLE (Seq INT PRIMARY KEY, Marker NVARCHAR(80), Block NVARCHAR(MAX));
INSERT INTO @earlier (Seq, Marker, Block) VALUES
 (4, N'script 131 (out the next morning)',
     CONCAT(@nl,
     N'    /* script 131 (out the next morning): a time out the next morning (before 12:00) is accepted for a day whose shift does', @nl,
     N'       not cross midnight, or that has no roster row, when no punch at or before it is counted on the next day; a punch', @nl,
     N'       counted there is placed on this day instead (Daily attendance, the day, Punches) */', @nl,
     N'    IF @Overnight = 0 AND @ClaimedOut IS NOT NULL AND CAST(@ClaimedOut AS DATE) = DATEADD(DAY, 1, @WorkDate)', @nl,
     N'       AND CAST(@ClaimedOut AS TIME) < ''12:00'' AND (@ClaimedIn IS NULL OR CAST(@ClaimedIn AS DATE) = @WorkDate)', @nl,
     N'    BEGIN', @nl,
     N'        DECLARE @s131Counted DATETIME2 = (SELECT MIN(k.PunchTimeUtc) FROM attendance.fn_DayPunchRoles(@EmployeeId, DATEADD(DAY, 1, @WorkDate)) k', @nl,
     N'                                          WHERE CAST(k.PunchTimeUtc AS DATE) = DATEADD(DAY, 1, @WorkDate) AND k.PunchTimeUtc <= @ClaimedOut);', @nl,
     N'        IF @s131Counted IS NOT NULL', @nl,
     N'        BEGIN', @nl,
     N'            DECLARE @s131Msg NVARCHAR(400) = CONCAT(FORMAT(@s131Counted, ''HH:mm'', ''en-US''), N'' on '', FORMAT(@s131Counted, ''d MMM'', ''en-US''),', @nl,
     N'                N'' is counted on '', FORMAT(@s131Counted, ''d MMM'', ''en-US''), N'': make that punch the time out of '', FORMAT(@WorkDate, ''d MMM'', ''en-US''),', @nl,
     N'                N'' instead (Daily attendance, the day, Punches).'');', @nl,
     N'            RAISERROR(''%s'', 16, 1, @s131Msg); RETURN 1;', @nl,
     N'        END', @nl,
     N'        SET @LastDay = DATEADD(DAY, 1, @WorkDate);', @nl,
     N'    END'));
DECLARE @OldMarker NVARCHAR(80), @OldBlock NVARCHAR(MAX), @OldAt INT;

DECLARE b_cur CURSOR LOCAL STATIC FOR SELECT Seq, Name, Anchor, Marker, Block FROM @blocks ORDER BY Seq;
OPEN b_cur; FETCH NEXT FROM b_cur INTO @Seq, @Name, @Anchor, @Marker, @Block;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @Def = OBJECT_DEFINITION(OBJECT_ID(@Name));
    SELECT @Count = 0, @At = 0, @OldMarker = NULL, @OldBlock = NULL, @OldAt = 0;
    SELECT @OldMarker = Marker, @OldBlock = Block FROM @earlier WHERE Seq = @Seq;
    IF @Def IS NOT NULL AND CHARINDEX(@Marker, @Def) = 0 AND @OldMarker IS NOT NULL AND CHARINDEX(@OldMarker, @Def) > 0
    BEGIN
        /* the earlier block is there: found exactly once after the anchor, it is replaced (a copy anywhere else, or an
           edited one, is an OWNER CHECK) */
        EXEC #s131_find @Def = @Def, @Anchor = @Anchor, @Count = @Count OUTPUT, @At = @At OUTPUT;
        SET @OldAt = CASE WHEN @Count = 1 AND SUBSTRING(@Def, @At + DATALENGTH(@Anchor) / 2, DATALENGTH(@OldBlock) / 2) = @OldBlock
                               AND (DATALENGTH(@Def) - DATALENGTH(REPLACE(@Def, @OldBlock, N''))) = DATALENGTH(@OldBlock)
                          THEN @At + DATALENGTH(@Anchor) / 2 ELSE 0 END;
        IF @OldAt = 0 SET @Count = 0;
    END
    ELSE IF @Def IS NOT NULL AND CHARINDEX(@Marker, @Def) = 0
        EXEC #s131_find @Def = @Def, @Anchor = @Anchor, @Count = @Count OUTPUT, @At = @At OUTPUT;
    SET @Head = CASE WHEN @Def IS NULL THEN 0 ELSE security.fn_FullAccess_HeaderAt(@Def, @Name) END;
    IF @Def IS NOT NULL AND CHARINDEX(@Marker, @Def) > 0
        INSERT INTO #s131_edit (Seq, Name, Marker, NewText) VALUES (@Seq, @Name, @Marker, NULL);
    ELSE IF @OldAt > 0 AND @Head > 0
    BEGIN
        SET @Def = STUFF(@Def, @OldAt, DATALENGTH(@OldBlock) / 2, @Block);
        SET @Def = STUFF(@Def, @Head, 6, N'ALTER');
        INSERT INTO #s131_edit (Seq, Name, Marker, NewText) VALUES (@Seq, @Name, @Marker, @Def);
    END
    ELSE IF @Def IS NULL OR @Count <> 1 OR @Head = 0
        INSERT INTO #s131_owner (Line) VALUES (CONCAT(N'OWNER CHECK (131): ', @Name,
            CASE WHEN @Def IS NULL THEN N' does not exist here'
                 WHEN @Head = 0 THEN N' has no CREATE header of its own'
                 ELSE CONCAT(N' is not the version this script knows: the statement its block goes after is in its code ', @Count, N' time(s), not once') END,
            N'. Nothing was applied; send its text.'));
    ELSE
    BEGIN
        SET @At = @At + DATALENGTH(@Anchor) / 2;
        SET @Def = STUFF(@Def, @At, 0, @Block);
        SET @Def = STUFF(@Def, @Head, 6, N'ALTER');
        INSERT INTO #s131_edit (Seq, Name, Marker, NewText) VALUES (@Seq, @Name, @Marker, @Def);
    END
    FETCH NEXT FROM b_cur INTO @Seq, @Name, @Anchor, @Marker, @Block;
END
CLOSE b_cur; DEALLOCATE b_cur;

/* ---- 1c. the two redefined procedures, recognised by the SHA-256 of their text (carriage returns left out), never by
   words in it (trap 49): the body a database with scripts 124..130 holds (before), this script's own (own131 - the
   section 5 bodies, measured on the stand-in after this script), or an earlier text of this script that never reached
   production (earlier131, replaced: the first one, and the one of the first review a test server may hold). Anything
   else - a later script's version too - is an OWNER CHECK. ---- */
DECLARE @known TABLE (Name NVARCHAR(128), Sha VARBINARY(32));
INSERT INTO @known (Name, Sha) VALUES
 (N'attendance.usp_Attendance_ComputeDay',    0x85BC619660C73AFDA52E93D1DD37AF0C055AA8CE173EE7ED0B06AC47FCF9876E /* before (124) */),
 (N'attendance.usp_Attendance_ComputeDay',    0x8DC631D5EE1CE7C9FA39A07600A235F58CF57041E6BEAA1181403369D554707B /* own131 */),
 (N'attendance.usp_Attendance_ComputeDay',    0x7507F40F6454364FD1435C8CF96F888F57FA82CE42481A08509CF730D414BE04 /* earlier131 */),
 (N'attendance.usp_Attendance_ComputeDay',    0xE2B5E10F397CF55D9CE8C53A1D970C6FD29FF4075FBDE92078FEDA089D216F00 /* earlier131 (first review) */),
 (N'attendance.usp_Attendance_SyncAnomalies', 0x0F87FD37275CAC620465D3E28692EBB044D46359AB2734E1C35EEBE8F762D298 /* before (83) */),
 (N'attendance.usp_Attendance_SyncAnomalies', 0x11CC1EEB4BC5DEB19F4EE029683B1264574581BC912DA57770E3BA086B32BDB1 /* own131 (unchanged since the earlier text) */);
INSERT INTO #s131_owner (Line)
SELECT CONCAT(N'OWNER CHECK (131): ', k.Name, N' is not the body this script knows (a database with scripts 124 to 130, or this script''s own): its SHA-256 is ',
              ISNULL(CONVERT(VARCHAR(66), HASHBYTES('SHA2_256', REPLACE(CAST(OBJECT_DEFINITION(OBJECT_ID(k.Name)) AS NVARCHAR(MAX)), NCHAR(13), N'')), 2), 'missing'),
              N'. Nothing was applied; send its text.')
FROM (SELECT DISTINCT Name FROM @known) k
WHERE ISNULL(HASHBYTES('SHA2_256', REPLACE(CAST(OBJECT_DEFINITION(OBJECT_ID(k.Name)) AS NVARCHAR(MAX)), NCHAR(13), N'')), 0x00)
      NOT IN (SELECT x.Sha FROM @known x WHERE x.Name = k.Name);

/* ---- 1d. the procedures this script calls (never edits) take the parameters it passes ---- */
DECLARE @called TABLE (Name NVARCHAR(128), Params NVARCHAR(400));
INSERT INTO @called (Name, Params) VALUES
 (N'attendance.usp_Attendance_ProcessRawLogs', N'@WorkDate,@Quiet,@DaysOut,@LateDaysOut'),
 (N'attendance.usp_Attendance_ReprocessDay', N'@WorkDate,@EmployeeId,@Quiet,@DaysOut'),
 (N'report.usp_Report_WorkedTime_PunchDaysByShift', N'@From,@To,@EmployeeId'),
 (N'attendance.usp_Attendance_RecomputeManualDay', N'@AttendanceId');
INSERT INTO #s131_owner (Line)
SELECT CONCAT(N'OWNER CHECK (131): ', c.Name, N' does not take the parameters this script passes (', c.Params, N'; found ',
              ISNULL((SELECT STRING_AGG(p.name, N',') WITHIN GROUP (ORDER BY p.parameter_id) FROM sys.parameters p
                      WHERE p.object_id = OBJECT_ID(c.Name) AND p.parameter_id > 0), N'nothing'), N'). Nothing was applied.')
FROM @called c
WHERE ISNULL((SELECT STRING_AGG(p.name, N',') WITHIN GROUP (ORDER BY p.parameter_id) FROM sys.parameters p
              WHERE p.object_id = OBJECT_ID(c.Name) AND p.parameter_id > 0), N'') NOT LIKE c.Params + N'%';

/* ---- 1e. CK_AttAnomaly_Type: exactly the four types (in any order), or already with PunchCheck ---- */
DECLARE @ck NVARCHAR(MAX) = (SELECT definition FROM sys.check_constraints
                             WHERE name = N'CK_AttAnomaly_Type' AND parent_object_id = OBJECT_ID('attendance.ATTENDANCE_ANOMALY'));
IF @ck IS NULL
   OR (CHARINDEX(N'''PunchCheck''', @ck) = 0
       AND (REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@ck,
                N'[Type]=''HalfDayAbsence''', N''), N'[Type]=''LateArrival''', N''), N'[Type]=''EarlyDeparture''', N''),
                N'[Type]=''MissingPunch''', N''), N' OR ', N''), N'(', N''), N')', N''), N' ', N'') <> N''
            OR CHARINDEX(N'[Type]=''HalfDayAbsence''', @ck) = 0 OR CHARINDEX(N'[Type]=''LateArrival''', @ck) = 0
            OR CHARINDEX(N'[Type]=''EarlyDeparture''', @ck) = 0 OR CHARINDEX(N'[Type]=''MissingPunch''', @ck) = 0))
    INSERT INTO #s131_owner (Line) VALUES (CONCAT(N'OWNER CHECK (131): the constraint CK_AttAnomaly_Type of attendance.ATTENDANCE_ANOMALY is not the four anomaly types this script knows (',
                                                  ISNULL(@ck, N'missing'), N'). Nothing was applied.'));

/* ---- 1f. each edit TRIED, in a transaction that is rolled back: its text must compile here with the block in it.
   What the blocks read but this script creates later gets a stand-in, rolled back with it. ---- */
IF NOT EXISTS (SELECT 1 FROM #s131_owner)
BEGIN
    DECLARE @Try NVARCHAR(MAX), @why NVARCHAR(2048);
    DECLARE @Stand NVARCHAR(MAX) = N'
IF OBJECT_ID(''attendance.PUNCH_PLACEMENT'') IS NULL
    CREATE TABLE attendance.PUNCH_PLACEMENT (EmployeeId INT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, RawLogId BIGINT NULL,
        WorkDate DATE NOT NULL, [Role] VARCHAR(4) NULL, [Source] VARCHAR(4) NOT NULL);
IF OBJECT_ID(''attendance.PUNCH_CHECK'') IS NULL
    CREATE TABLE attendance.PUNCH_CHECK (AnomalyId BIGINT NOT NULL, Reasons VARCHAR(60) NOT NULL);
IF OBJECT_ID(''attendance.fn_DayPunchRoles'') IS NULL
    EXEC (N''CREATE FUNCTION attendance.fn_DayPunchRoles (@EmployeeId INT, @WorkDate DATE)
           RETURNS @out TABLE (Seq INT, RawLogId BIGINT, PunchTimeUtc DATETIME2, PunchType SMALLINT, [Source] VARCHAR(20), DeviceId INT,
                               EffType SMALLINT, Forced VARCHAR(5)) AS BEGIN RETURN; END'');';
    DECLARE t_cur CURSOR LOCAL STATIC FOR SELECT Name, NewText FROM #s131_edit WHERE NewText IS NOT NULL ORDER BY Seq;
    OPEN t_cur; FETCH NEXT FROM t_cur INTO @Name, @Try;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            BEGIN TRAN;
            EXEC sys.sp_executesql @Stand;
            EXEC sys.sp_executesql @Try;
            ROLLBACK;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK;
            SET @why = ERROR_MESSAGE();
            INSERT INTO #s131_owner (Line) VALUES (CONCAT(N'OWNER CHECK (131): ', @Name, N', with this script''s block inserted, does not compile here (',
                                                          @why, N'). Nothing was applied; send its text.'));
        END CATCH;
        FETCH NEXT FROM t_cur INTO @Name, @Try;
    END
    CLOSE t_cur; DEALLOCATE t_cur;
END

IF EXISTS (SELECT 1 FROM #s131_owner)
BEGIN
    DECLARE @line NVARCHAR(2000);
    DECLARE o_cur CURSOR LOCAL STATIC FOR SELECT Line FROM #s131_owner ORDER BY Seq;
    OPEN o_cur; FETCH NEXT FROM o_cur INTO @line;
    WHILE @@FETCH_STATUS = 0 BEGIN PRINT @line; FETCH NEXT FROM o_cur INTO @line; END
    CLOSE o_cur; DEALLOCATE o_cur;
    PRINT N'131: nothing was applied (see the OWNER CHECK lines above). The database stays as it was; deploy/update-prod.sh reads 131 as still missing and stops before deploying the API, so the API that runs keeps its processing.';
    IF EXISTS (SELECT 1 FROM #s131_owner WHERE Kind = 'name')
        RAISERROR('131_punch_placement.sql: a name this script creates already belongs to another object (the OWNER CHECK line above). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO
/* ==================================== 2. tables, the anomaly type, the settings ==================================== */
/* One row per placed punch, keyed by (employee, punch time) - not RawLogId, so a duplicate raw row of the same moment
   (another key, a re-pull) follows too. WorkDate is the punch's own date or the day before. [Role] NULL = kept on that
   day as it comes. No foreign key to RAW_DEVICE_LOG (production's writers stay untouched): a row whose punch was
   deleted is harmless and the nightly sweep removes it. */
IF OBJECT_ID('attendance.PUNCH_PLACEMENT') IS NULL
BEGIN
    CREATE TABLE attendance.PUNCH_PLACEMENT (
        EmployeeId      INT           NOT NULL,
        PunchTimeUtc    DATETIME2     NOT NULL,
        RawLogId        BIGINT        NULL,          -- the raw row picked (reference only)
        WorkDate        DATE          NOT NULL,
        [Role]          VARCHAR(4)    NULL CONSTRAINT CK_PunchPlacement_Role CHECK ([Role] IN ('IN', 'OUT', 'SKIP')),
        [Source]        VARCHAR(4)    NOT NULL CONSTRAINT DF_PunchPlacement_Source DEFAULT ('HR')
                                      CONSTRAINT CK_PunchPlacement_Source CHECK ([Source] IN ('HR', 'Auto')),   -- HR's rows take the default
        Reason          NVARCHAR(400) NULL,          -- Auto: the rule ("T1: ..."); HR: the note
        CreatedUtc      DATETIME2     NOT NULL CONSTRAINT DF_PunchPlacement_Created DEFAULT SYSUTCDATETIME(),
        CreatedByUserId INT           NULL,
        CONSTRAINT PK_PunchPlacement PRIMARY KEY (EmployeeId, PunchTimeUtc),
        CONSTRAINT CK_PunchPlacement_Day CHECK (WorkDate = CAST(PunchTimeUtc AS DATE) OR WorkDate = DATEADD(DAY, -1, CAST(PunchTimeUtc AS DATE)))
    );
    PRINT 'table attendance.PUNCH_PLACEMENT created';
END
GO

/* every change of a placement, kept for good (the trigger below refuses UPDATE and DELETE, like SHIFT_CHANGE) */
IF OBJECT_ID('attendance.PUNCH_PLACEMENT_LOG') IS NULL
BEGIN
    CREATE TABLE attendance.PUNCH_PLACEMENT_LOG (
        LogId        BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PunchPlacementLog PRIMARY KEY,
        EmployeeId   INT              NOT NULL,
        PunchTimeUtc DATETIME2        NOT NULL,
        RawLogId     BIGINT           NULL,
        [Action]     VARCHAR(8)       NOT NULL CONSTRAINT CK_PunchPlacementLog_Action CHECK ([Action] IN ('Placed', 'Removed', 'Replaced')),
        OldWorkDate  DATE             NULL,
        NewWorkDate  DATE             NULL,
        OldRole      VARCHAR(4)       NULL,
        NewRole      VARCHAR(4)       NULL,
        [Source]     VARCHAR(4)       NOT NULL CONSTRAINT DF_PunchPlacementLog_Source DEFAULT ('HR'),   -- HR's rows take the default
        Reason       NVARCHAR(400)    NULL,
        RunId        UNIQUEIDENTIFIER NULL,          -- the call that made it: its days are re-derived from these rows
        ByUserId     INT              NULL,
        AtUtc        DATETIME2        NOT NULL CONSTRAINT DF_PunchPlacementLog_At DEFAULT SYSUTCDATETIME()
    );
    CREATE INDEX IX_PunchPlacementLog_Run ON attendance.PUNCH_PLACEMENT_LOG (RunId) WHERE RunId IS NOT NULL;
    CREATE INDEX IX_PunchPlacementLog_Employee ON attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc);
    PRINT 'table attendance.PUNCH_PLACEMENT_LOG created';
END
GO
/* (dynamic SQL: a trigger compiles against its table, which a database stopped at the guard does not have) */
IF OBJECT_ID('attendance.PUNCH_PLACEMENT_LOG') IS NOT NULL
    EXEC (N'CREATE OR ALTER TRIGGER attendance.tr_PunchPlacementLog_KeepForever
ON attendance.PUNCH_PLACEMENT_LOG
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    /* script 131 */
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR(''The record of punch placements is kept for good: its rows are never changed or deleted.'', 16, 1);
END;');
GO

/* the detail of a PunchCheck anomaly (no column is added to ATTENDANCE_ANOMALY) */
IF OBJECT_ID('attendance.PUNCH_CHECK') IS NULL
BEGIN
    CREATE TABLE attendance.PUNCH_CHECK (
        AnomalyId       BIGINT      NOT NULL CONSTRAINT PK_PunchCheck PRIMARY KEY
                                    CONSTRAINT FK_PunchCheck_Anomaly REFERENCES attendance.ATTENDANCE_ANOMALY (AnomalyId) ON DELETE CASCADE,
        Reasons         VARCHAR(60) NOT NULL,        -- LongDay, OffShift, DayBefore (comma list, in that order)
        HeldMinutes     INT         NOT NULL,        -- the overtime held (on a holiday: the worked minutes beyond the standard)
        SuggestPunchUtc DATETIME2   NULL,            -- DayBefore: the punch that may be the day before's time out
        SuggestWorkDate DATE        NULL,            -- ... and that day
        SpanMinutes     INT         NULL,            -- the shift span a stretch was compared with (start to end)
        SpanShiftId     INT         NULL,            -- ... the shift (NULL: the longest active shift)
        DayBeforeWhy    VARCHAR(12) NULL,            -- 'NoPunch' | 'OpenIn' | 'NoShiftNear'
        DayBeforeInUtc  DATETIME2   NULL             -- OpenIn: the day before's last IN
    );
    PRINT 'table attendance.PUNCH_CHECK created';
END
GO

/* how a terminal's keys are read: a table of its own, so production's DEVICE procedures stay untouched (trap 13) */
IF OBJECT_ID('attendance.DEVICE_PUNCH_KEYS') IS NULL
BEGIN
    CREATE TABLE attendance.DEVICE_PUNCH_KEYS (
        DeviceId      INT          NOT NULL CONSTRAINT PK_DevicePunchKeys PRIMARY KEY
                                   CONSTRAINT FK_DevicePunchKeys_Device REFERENCES attendance.DEVICE (DeviceId) ON DELETE CASCADE,
        KeyUse        VARCHAR(6)   NOT NULL CONSTRAINT DF_DevicePunchKeys_Use DEFAULT 'Auto'
                                   CONSTRAINT CK_DevicePunchKeys_Use CHECK (KeyUse IN ('Auto', 'Trust', 'Ignore')),
        CleanDays     INT          NULL,
        OutOnLastPct  DECIMAL(5,2) NULL,
        OutOnFirstPct DECIMAL(5,2) NULL,
        Trusted       BIT          NULL,
        MeasuredUtc   DATETIME2    NULL,
        SetByUserId   INT          NULL,
        SetUtc        DATETIME2    NULL
    );
    PRINT 'table attendance.DEVICE_PUNCH_KEYS created';
END
GO

/* a manual day given back to the machine: its figures as they were, kept for good */
IF OBJECT_ID('attendance.MANUAL_DAY_RELEASE') IS NULL
BEGIN
    CREATE TABLE attendance.MANUAL_DAY_RELEASE (
        ReleaseId       BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ManualDayRelease PRIMARY KEY,
        AttendanceId    BIGINT        NOT NULL,
        EmployeeId      INT           NOT NULL,
        WorkDate        DATE          NOT NULL,
        FirstInUtc      DATETIME2     NULL,
        LastOutUtc      DATETIME2     NULL,
        WorkedMinutes   INT           NULL,
        OvertimeMinutes INT           NULL,
        [Status]        VARCHAR(20)   NULL,
        HrNote          NVARCHAR(300) NULL,
        ByUserId        INT           NULL,
        AtUtc           DATETIME2     NOT NULL CONSTRAINT DF_ManualDayRelease_At DEFAULT SYSUTCDATETIME(),
        Note            NVARCHAR(400) NULL
    );
    CREATE INDEX IX_ManualDayRelease_Day ON attendance.MANUAL_DAY_RELEASE (EmployeeId, WorkDate);
    PRINT 'table attendance.MANUAL_DAY_RELEASE created';
END
GO
IF OBJECT_ID('attendance.MANUAL_DAY_RELEASE') IS NOT NULL
    EXEC (N'CREATE OR ALTER TRIGGER attendance.tr_ManualDayRelease_KeepForever
ON attendance.MANUAL_DAY_RELEASE
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    /* script 131 */
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    RAISERROR(''The record of days given back to the machine is kept for good: its rows are never changed or deleted.'', 16, 1);
END;');
GO

/* the new anomaly type, as script 83 added HalfDayAbsence (the guard above checked the four types) */
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_AttAnomaly_Type' AND parent_object_id = OBJECT_ID('attendance.ATTENDANCE_ANOMALY')
           AND definition NOT LIKE N'%''PunchCheck''%')
BEGIN
    ALTER TABLE attendance.ATTENDANCE_ANOMALY DROP CONSTRAINT CK_AttAnomaly_Type;
    ALTER TABLE attendance.ATTENDANCE_ANOMALY ADD CONSTRAINT CK_AttAnomaly_Type
        CHECK ([Type] IN ('MissingPunch', 'EarlyDeparture', 'LateArrival', 'HalfDayAbsence', 'PunchCheck'));
    PRINT 'CK_AttAnomaly_Type: PunchCheck added';
END
GO

/* the settings - inserted only when missing (a re-run never overwrites them) */
DECLARE @sort INT = ISNULL((SELECT MAX(SortOrder) FROM core.SETTING WHERE Section = 'Attendance'), 0);
INSERT INTO core.SETTING (SettingKey, SettingValue, DataType, [Description], Section, SortOrder, ModifiedAt)
SELECT s.K, s.V, s.T, s.D, 'Attendance', @sort + s.N, SYSUTCDATETIME()
FROM (VALUES
  (1, 'PunchAutoFrom', N'', 'date',
      N'Place and check punches automatically from this work date (empty = off). Read the month''s dry run first; HR''s own placements work on any open day.'),
  (2, 'PunchAutoBefore', N'04:00', 'string',
      N'A first punch before this time (HH:mm) may be the day before''s time out (earlier when a shift starts before 05:00).'),
  (3, 'PunchLongDayHours', N'4', 'int',
      N'A day longer than its shift by more than this many hours is checked; its overtime waits for a decision.'),
  (4, 'PunchRepeatMinutes', N'10', 'int',
      N'A second press within this many minutes is not counted when it leaves a punch unpaired (0 = off).')) s(N, K, V, T, D)
WHERE NOT EXISTS (SELECT 1 FROM core.SETTING x WHERE x.SettingKey = s.K);
IF @@ROWCOUNT > 0 PRINT 'settings PunchAutoFrom (empty: off), PunchAutoBefore, PunchLongDayHours, PunchRepeatMinutes added';
GO
/* ==================================== 3. functions ==================================== */
/* the rule's constants, in one place (minutes, days, per cent) */
CREATE OR ALTER FUNCTION attendance.fn_PunchConst ()
RETURNS TABLE
AS RETURN
    /* script 131 */
    SELECT CAST(1200 AS INT) AS MaxStretch,          -- the longest single stretch one person works (20 h)
           CAST(90 AS INT)   AS NightInWindow,       -- a night's IN within this of a crossing shift's start
           CAST(120 AS INT)  AS NightOutWindow,      -- a night's OUT within this of its end
           CAST(14 AS INT)   AS ChainDays,           -- "the same for the following days": at most this many
           CAST(60 AS INT)   AS KeyWindowDays,       -- a terminal's keys are measured over these last days
           CAST(20 AS INT)   AS KeyCleanDays,        -- ... trusted with at least this many clean days
           CAST(80.00 AS DECIMAL(5,2)) AS KeyOutOnLastMin,   -- ... a check-out key on at least this share of time outs
           CAST(5.00 AS DECIMAL(5,2))  AS KeyOutOnFirstMax;  -- ... and on at most this share of time ins
GO

/* the first work date the automatic rule, the trusted keys, the lone-punch reading and the punch checks apply to
   (PunchAutoFrom; NULL = off). A dry run of usp_PunchPlacement_AutoRange answers "as if it were" for its own
   transaction only (SESSION_CONTEXT tied to CURRENT_TRANSACTION_ID, so a value left behind is never read again). */
CREATE OR ALTER FUNCTION attendance.fn_PunchAutoFrom ()
RETURNS DATE
AS
BEGIN
    /* script 131 */
    DECLARE @Assumed DATE = CASE WHEN TRY_CAST(CAST(SESSION_CONTEXT(N'mokaco.s131.tran') AS NVARCHAR(40)) AS BIGINT) = CURRENT_TRANSACTION_ID()
                                 THEN TRY_CAST(CAST(SESSION_CONTEXT(N'mokaco.s131.from') AS NVARCHAR(40)) AS DATE) END;
    RETURN COALESCE(@Assumed,
                    TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoFrom'))), N'') AS DATE));
END;
GO

/* Limit(D): the longest stretch one shift can explain on a day - the longest active shift in force that day (start to
   end, break included) + PunchLongDayHours. With no active shift: 480 minutes + those hours. */
CREATE OR ALTER FUNCTION attendance.fn_PunchLimit (@WorkDate DATE)
RETURNS INT
AS
BEGIN
    /* script 131 */
    RETURN 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchLongDayHours') AS INT), 4)
         + ISNULL((SELECT MAX(h.StandardMinutes + h.BreakMinutes)
                   FROM attendance.SHIFT s
                   CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @WorkDate) h
                   WHERE s.IsActive = 1), 480);
END;
GO

/* a first punch of the day before this time may be the day before's time out: the earlier of PunchAutoBefore and the
   earliest start of the active shifts starting before 12:00 minus an hour; 00:00 (nothing moves) when a shift starts
   before 01:00 */
CREATE OR ALTER FUNCTION attendance.fn_PunchCutoff (@WorkDate DATE)
RETURNS TIME
AS
BEGIN
    /* script 131 */
    DECLARE @Before TIME = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoBefore') AS TIME), '04:00');
    DECLARE @Earliest TIME = (SELECT MIN(h.StartTime) FROM attendance.SHIFT s
                              CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @WorkDate) h
                              WHERE s.IsActive = 1 AND h.StartTime < '12:00');
    IF @Earliest IS NOT NULL AND @Earliest < '01:00' RETURN '00:00';
    IF @Earliest IS NOT NULL AND DATEADD(MINUTE, -60, @Earliest) < @Before RETURN DATEADD(MINUTE, -60, @Earliest);
    RETURN @Before;
END;
GO

/* does this terminal's check-out key count (an owner's Trust, or Auto and measured as reliable)? */
CREATE OR ALTER FUNCTION attendance.fn_DeviceOutKeyTrusted (@DeviceId INT)
RETURNS BIT
AS
BEGIN
    /* script 131 */
    RETURN ISNULL((SELECT CASE k.KeyUse WHEN 'Trust' THEN 1 WHEN 'Ignore' THEN 0 ELSE ISNULL(k.Trusted, 0) END
                   FROM attendance.DEVICE_PUNCH_KEYS k WHERE k.DeviceId = @DeviceId), 0);
END;
GO

/* may this caller change (or see) this person's punches of that day? The system (NULL), the Owner and the Admin
   (security.fn_UserHasFullAccess), EMP_VIEW_ALL (hr.fn_CallerScope), or the manager of the person's branch that day */
CREATE OR ALTER FUNCTION attendance.fn_PunchCallerMay (@CallerUserId INT, @EmployeeId INT, @WorkDate DATE)
RETURNS BIT
AS
BEGIN
    /* script 131 */
    IF @CallerUserId IS NULL RETURN 1;
    IF security.fn_UserHasFullAccess(@CallerUserId) = 1 RETURN 1;
    RETURN CASE WHEN EXISTS (SELECT 1 FROM hr.fn_CallerScope(@CallerUserId) sc
                             WHERE sc.SeesAll = 1
                                OR EXISTS (SELECT 1 FROM hr.BRANCH b
                                           WHERE b.BranchId = hr.fn_EmployeeBranchOn(@EmployeeId, @WorkDate)
                                             AND b.ManagerEmployeeId = sc.CallerEmployeeId)) THEN 1 ELSE 0 END;
END;
GO

/* THE KEPT PUNCHES OF A WORK DATE AND THE ROLE OF EACH (EffType 0 = IN, 1 = OUT): the one place the direction is decided -
   the day rule, the drawer, the automatic rule and the report read it. A function with statements, not an inline one
   (trap 36).
     1. the punches of the employee in [D, D+2) that attendance.fn_AttributedWorkDate gives to D, minus a punch set
        aside (a SKIP placement);
     2. the debounce of the day rule exactly: only the first press of each group is kept;
     3. forced roles, in order: a placed role IN / OUT (always; Forced 'Place'); from PunchAutoFrom, a key 1, 2 or 5
        (check-out, break-out, overtime-out) of a terminal whose out keys are trusted (Forced 'Key' - keys 0, 3 and 4
        never force anything: check-in is what a terminal stores when nobody presses a key); from PunchAutoFrom, the ONE
        punch of a rostered working day (approved month) after the shift's start, nearer its end than its start and no
        later than its end + OvernightAttributionHours (Forced 'Lone': the night or evening whose IN was forgotten);
     4. every other punch alternates around the forced ones, and backwards before the first ('Alternate'), or keeps its
        key ('Device'). With nothing forced this is exactly (Seq - 1) % 2, the old rule.
   A trusted key that would put an OUT before the day's IN with nothing paired is followed only where it can be the day
   before's time out (the small hours of its date, or near the end of a night - where the automatic rule moves it there);
   anywhere else it is a check-out key pressed at arrival, which a trusted terminal still shows on a few days, and the day
   is read again without it. */
IF OBJECTPROPERTY(OBJECT_ID('attendance.fn_DayPunchRoles'), 'IsInlineFunction') = 1
    DROP FUNCTION attendance.fn_DayPunchRoles;
GO
CREATE OR ALTER FUNCTION attendance.fn_DayPunchRoles (@EmployeeId INT, @WorkDate DATE)
RETURNS @out TABLE (Seq INT NOT NULL PRIMARY KEY, RawLogId BIGINT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, PunchType SMALLINT NULL,
                    [Source] VARCHAR(20) NULL, DeviceId INT NULL, EffType SMALLINT NOT NULL, Forced VARCHAR(5) NULL)
AS
BEGIN
    /* script 131 */
    DECLARE @From DATE = attendance.fn_PunchAutoFrom();
    DECLARE @On BIT = CASE WHEN @From IS NOT NULL AND @WorkDate >= @From THEN 1 ELSE 0 END;
    DECLARE @Mode VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDirectionMode'), 'Device');
    DECLARE @DebounceSec INT = 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes') AS INT), 0);

    DECLARE @src TABLE (RawLogId BIGINT NOT NULL PRIMARY KEY, PunchTimeUtc DATETIME2 NOT NULL, PunchType SMALLINT NULL, [Source] VARCHAR(20) NULL,
                        DeviceId INT NULL, PlacedRole VARCHAR(4) NULL);
    INSERT INTO @src (RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, PlacedRole)
    SELECT r.RawLogId, r.PunchTimeUtc, r.PunchType, r.[Source], r.DeviceId, pp.[Role]
    FROM attendance.RAW_DEVICE_LOG r
    LEFT JOIN attendance.PUNCH_PLACEMENT pp ON pp.EmployeeId = r.EmployeeId AND pp.PunchTimeUtc = r.PunchTimeUtc
    WHERE r.EmployeeId = @EmployeeId
      AND r.PunchTimeUtc >= CAST(@WorkDate AS DATETIME2)
      AND r.PunchTimeUtc <  CAST(DATEADD(DAY, 2, @WorkDate) AS DATETIME2)
      AND attendance.fn_AttributedWorkDate(@EmployeeId, r.PunchTimeUtc) = @WorkDate
      AND ISNULL(pp.[Role], '') <> 'SKIP';

    /* the terminals whose check-out key counts (read only when the rule is on) */
    DECLARE @trusted TABLE (DeviceId INT NOT NULL PRIMARY KEY);
    IF @On = 1
        INSERT INTO @trusted (DeviceId)
        SELECT DISTINCT s.DeviceId FROM @src s
        WHERE s.DeviceId IS NOT NULL AND s.PunchType IN (1, 2, 5) AND attendance.fn_DeviceOutKeyTrusted(s.DeviceId) = 1;

    DECLARE @k TABLE (Seq INT NOT NULL PRIMARY KEY, RawLogId BIGINT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, PunchType SMALLINT NULL,
                      [Source] VARCHAR(20) NULL, DeviceId INT NULL, Forced SMALLINT NULL, Why VARCHAR(5) NULL);
    INSERT INTO @k (Seq, RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, Forced, Why)
    SELECT ROW_NUMBER() OVER (ORDER BY k.PunchTimeUtc, k.RawLogId), k.RawLogId, k.PunchTimeUtc, k.PunchType, k.[Source], k.DeviceId,
           CASE k.PlacedRole WHEN 'IN' THEN 0 WHEN 'OUT' THEN 1
                ELSE CASE WHEN k.PunchType IN (1, 2, 5) AND EXISTS (SELECT 1 FROM @trusted t WHERE t.DeviceId = k.DeviceId) THEN 1 END END,
           CASE WHEN k.PlacedRole IN ('IN', 'OUT') THEN 'Place'
                WHEN k.PunchType IN (1, 2, 5) AND EXISTS (SELECT 1 FROM @trusted t WHERE t.DeviceId = k.DeviceId) THEN 'Key' END
    FROM (SELECT g.*, ROW_NUMBER() OVER (PARTITION BY g.GrpNo ORDER BY g.PunchTimeUtc, g.RawLogId) AS RnInGrp
          FROM (SELECT x.*, SUM(x.NewGrp) OVER (ORDER BY x.PunchTimeUtc, x.RawLogId ROWS UNBOUNDED PRECEDING) AS GrpNo
                FROM (SELECT s.*,
                             CASE WHEN LAG(s.PunchTimeUtc) OVER (ORDER BY s.PunchTimeUtc, s.RawLogId) IS NULL
                                    OR DATEDIFF(SECOND, LAG(s.PunchTimeUtc) OVER (ORDER BY s.PunchTimeUtc, s.RawLogId), s.PunchTimeUtc) > @DebounceSec
                                  THEN 1 ELSE 0 END AS NewGrp
                      FROM @src s) x) g) k
    WHERE k.RnInGrp = 1;

    /* the one punch of a rostered working day (approved month), nearer the shift's end than its start: its OUT */
    IF @On = 1 AND (SELECT COUNT(*) FROM @k) = 1 AND NOT EXISTS (SELECT 1 FROM @k WHERE Forced IS NOT NULL)
    BEGIN
        DECLARE @S DATETIME2, @E DATETIME2;
        SELECT TOP (1) @S = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(@WorkDate AS DATETIME2)),
                       @E = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime) + CASE WHEN h.CrossesMidnight = 1 THEN 1440 ELSE 0 END, CAST(@WorkDate AS DATETIME2))
        FROM attendance.SHIFT_ASSIGNMENT sa
        CROSS APPLY attendance.fn_ShiftHoursOn(sa.ShiftId, sa.WorkDate) h
        WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @WorkDate AND ISNULL(sa.IsRestDay, 0) = 0
          AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                      WHERE rm.BranchId = hr.fn_EmployeeBranchOn(@EmployeeId, @WorkDate)
                        AND rm.MonthDate = DATEFROMPARTS(YEAR(@WorkDate), MONTH(@WorkDate), 1) AND rm.[Status] = 'Approved');
        IF @S IS NOT NULL
            UPDATE @k SET Forced = 1, Why = 'Lone'
            WHERE ABS(DATEDIFF(MINUTE, PunchTimeUtc, @E)) < ABS(DATEDIFF(MINUTE, PunchTimeUtc, @S))
              AND PunchTimeUtc > @S
              AND PunchTimeUtc <= DATEADD(HOUR, ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING
                                                                   WHERE SettingKey = 'OvernightAttributionHours') AS INT), 4), @E);
    END

    DECLARE @F INT, @Pass INT = 1;
    DECLARE @eff TABLE (Seq INT NOT NULL PRIMARY KEY, EffType SMALLINT NOT NULL);
    WHILE @Pass <= 2
    BEGIN
        SET @F = (SELECT MIN(Seq) FROM @k WHERE Forced IS NOT NULL);
        DELETE FROM @eff;
        INSERT INTO @eff (Seq, EffType)
        SELECT k.Seq,
               CAST(CASE WHEN k.Forced IS NOT NULL THEN k.Forced
                         WHEN @Mode <> 'Alternate' THEN k.PunchType
                         WHEN @F IS NULL THEN (k.Seq - 1) % 2
                         WHEN k.Seq < @F THEN CASE WHEN (@F - k.Seq) % 2 = 0 THEN f.Forced ELSE 1 - f.Forced END
                         ELSE CASE WHEN (k.Seq - l.Seq) % 2 = 0 THEN l.Forced ELSE 1 - l.Forced END END AS SMALLINT)
        FROM @k k
        JOIN @k f ON f.Seq = ISNULL(@F, 1)
        OUTER APPLY (SELECT TOP (1) x.Seq, x.Forced FROM @k x WHERE x.Forced IS NOT NULL AND x.Seq <= k.Seq ORDER BY x.Seq DESC) l;
        /* a trusted key's OUT before an IN, and no IN followed by an OUT anywhere: that key is not followed unless it can be
           the day before's out */
        IF @Pass = 1
           AND EXISTS (SELECT 1 FROM @k kk JOIN @eff i ON i.Seq > kk.Seq AND i.EffType = 0 WHERE kk.Why = 'Key')
           AND NOT EXISTS (SELECT 1 FROM @eff i JOIN @eff o ON o.Seq > i.Seq AND o.EffType = 1 WHERE i.EffType = 0)
        BEGIN
            DECLARE @Cut TIME = attendance.fn_PunchCutoff(@WorkDate), @NightOut INT = (SELECT NightOutWindow FROM attendance.fn_PunchConst());
            UPDATE kk SET Forced = NULL, Why = NULL
            FROM @k kk
            WHERE kk.Why = 'Key'
              AND EXISTS (SELECT 1 FROM @eff i WHERE i.Seq > kk.Seq AND i.EffType = 0)
              AND NOT (CAST(kk.PunchTimeUtc AS DATE) = @WorkDate AND CAST(kk.PunchTimeUtc AS TIME) < @Cut)
              AND NOT EXISTS (SELECT 1 FROM attendance.SHIFT s
                              CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, CAST(kk.PunchTimeUtc AS DATE)) h
                              WHERE s.IsActive = 1 AND h.CrossesMidnight = 1
                                AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime), CAST(CAST(kk.PunchTimeUtc AS DATE) AS DATETIME2)),
                                                 kk.PunchTimeUtc)) <= @NightOut);
            SET @Pass = CASE WHEN @@ROWCOUNT > 0 THEN 2 ELSE 3 END;
        END
        ELSE SET @Pass = 3;
    END
    INSERT INTO @out (Seq, RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, EffType, Forced)
    SELECT k.Seq, k.RawLogId, k.PunchTimeUtc, k.PunchType, k.[Source], k.DeviceId, e.EffType, k.Why
    FROM @k k
    JOIN @eff e ON e.Seq = k.Seq;
    RETURN;
END;
GO

/* one day of a person as the records hold it - the before and after of every change (DayChange in the contract) */
/* (dynamic SQL: an inline function compiles against its tables, which a database stopped at the guard does not have) */
IF OBJECT_ID('attendance.PUNCH_CHECK') IS NOT NULL
    EXEC (N'CREATE OR ALTER FUNCTION attendance.fn_PunchDayFigures (@EmployeeId INT, @WorkDate DATE)
RETURNS TABLE
AS RETURN
    /* script 131 */
    SELECT a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc,
           ISNULL(a.WorkedMinutes, 0) AS WorkedMinutes, ISNULL(a.OvertimeMinutes, 0) AS OvertimeMinutes,
           ISNULL((SELECT TOP (1) pc.HeldMinutes FROM attendance.ATTENDANCE_ANOMALY an
                   JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                   WHERE an.AttendanceId = a.AttendanceId AND an.[Type] = ''PunchCheck'' AND ISNULL(an.Decision, ''Deducted'') = ''Deducted''), 0) AS HeldMinutes,
           CAST(ISNULL((SELECT STRING_AGG(an.[Type], '','') WITHIN GROUP (ORDER BY an.[Type]) FROM attendance.ATTENDANCE_ANOMALY an
                        WHERE an.AttendanceId = a.AttendanceId AND an.Decision IS NULL), '''') AS VARCHAR(200)) AS Anomalies,
           CAST(ISNULL((SELECT TOP (1) pc.Reasons FROM attendance.ATTENDANCE_ANOMALY an
                        JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                        WHERE an.AttendanceId = a.AttendanceId AND an.[Type] = ''PunchCheck''), '''') AS VARCHAR(60)) AS CheckReasons,
           CAST(ISNULL(a.IsManual, 0) AS BIT) AS IsManual,
           payroll.fn_IsPeriodPaid(@EmployeeId, @WorkDate) AS IsPaid
    FROM (SELECT 1 AS One) o
    LEFT JOIN attendance.ATTENDANCE_RECORD a ON a.EmployeeId = @EmployeeId AND a.WorkDate = @WorkDate;');
GO

/* the punch checks of a period with what each card shows (GetList, the day drawer) */
/* (dynamic SQL: an inline function compiles against its tables, which a database stopped at the guard does not have) */
IF OBJECT_ID('attendance.PUNCH_CHECK') IS NOT NULL
    EXEC (N'CREATE OR ALTER FUNCTION attendance.fn_PunchCheckRows (@From DATE, @To DATE)
RETURNS TABLE
AS RETURN
    /* script 131 */
    SELECT an.AnomalyId, an.AttendanceId, an.EmployeeId, e.FullName, an.WorkDate, a.BranchId, b.[Name] AS BranchName,
           ISNULL(pc.Reasons, '''') AS Reasons, ISNULL(pc.HeldMinutes, an.[Minutes]) AS HeldMinutes, an.Decision,
           COALESCE(de.FullName, du.Username) AS DecidedBy, an.DecidedAt, an.Note,
           lp.InTimeUtc AS PairInUtc, lp.OutTimeUtc AS PairOutUtc, lp.[Minutes] AS PairMinutes,
           pc.SpanMinutes AS ShiftMinutes, s.[Name] AS ShiftName,
           CASE WHEN h.StartTime IS NOT NULL THEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(an.WorkDate AS DATETIME2)) END AS ShiftStartUtc,
           CASE WHEN h.EndTime IS NOT NULL THEN DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime) + CASE WHEN h.CrossesMidnight = 1 THEN 1440 ELSE 0 END,
                                                        CAST(an.WorkDate AS DATETIME2)) END AS ShiftEndUtc,
           sr.RawLogId AS SuggestRawLogId, pc.SuggestPunchUtc, pc.SuggestWorkDate, pc.DayBeforeWhy, pc.DayBeforeInUtc
    FROM attendance.ATTENDANCE_ANOMALY an
    JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
    JOIN hr.EMPLOYEE e ON e.EmployeeId = an.EmployeeId
    LEFT JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
    LEFT JOIN hr.BRANCH b ON b.BranchId = a.BranchId
    LEFT JOIN security.[USER] du ON du.UserId = an.DecidedByUserId
    OUTER APPLY (SELECT TOP (1) x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = an.DecidedByUserId AND x.IsDeleted = 0 ORDER BY x.EmployeeId) de
    OUTER APPLY (SELECT TOP (1) i.InTimeUtc, i.OutTimeUtc, i.[Minutes] FROM attendance.ATTENDANCE_INTERVAL i
                 WHERE i.AttendanceId = an.AttendanceId ORDER BY i.[Minutes] DESC, i.SeqNo) lp
    LEFT JOIN attendance.SHIFT s ON s.ShiftId = pc.SpanShiftId
    OUTER APPLY attendance.fn_ShiftHoursOn(pc.SpanShiftId, an.WorkDate) h
    OUTER APPLY (SELECT TOP (1) r.RawLogId FROM attendance.RAW_DEVICE_LOG r
                 WHERE r.EmployeeId = an.EmployeeId AND r.PunchTimeUtc = pc.SuggestPunchUtc ORDER BY r.RawLogId) sr
    WHERE an.[Type] = ''PunchCheck'' AND an.WorkDate BETWEEN @From AND @To;');
GO
/* ==================================== 4. the in-place blocks (decided and tried in section 1) ====================================
   Each object keeps its own text; a marked block is inserted only when its marker is missing - the old body is never
   replaced (trap 34). */
DECLARE @Name NVARCHAR(128), @Marker NVARCHAR(80), @Text NVARCHAR(MAX);
DECLARE e_cur CURSOR LOCAL STATIC FOR SELECT Name, Marker, NewText FROM #s131_edit ORDER BY Seq;
OPEN e_cur; FETCH NEXT FROM e_cur INTO @Name, @Marker, @Text;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF @Text IS NULL
        PRINT CONCAT(@Name, N' already carries the block "', @Marker, N'"');
    ELSE IF CHARINDEX(@Marker, OBJECT_DEFINITION(OBJECT_ID(@Name))) = 0
    BEGIN
        EXEC sys.sp_executesql @Text;
        PRINT CONCAT(@Name, N': the block "', @Marker, N'" inserted');
    END
    FETCH NEXT FROM e_cur INTO @Name, @Marker, @Text;
END
CLOSE e_cur; DEALLOCATE e_cur;
GO
/* ==================================== 5. the anomaly rows, then the day rule (redefined from the bodies recognised in section 1) ==================================== */
/* ---------------------------------------------------------------- 5a. the anomaly rows of one day (script 83's body; the
   changes are marked 'script 131'): the day rule alone speaks for the punch check (@PunchCheckOwned = 1); every other
   caller - the manual entry, a correction's approval, Adjust day - leaves it in place, and on a day entered by hand marks
   an undecided check 'Corrected' (the day was entered by hand). Every existing call is unchanged. */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_SyncAnomalies
    @AttendanceId     BIGINT,
    @EmployeeId       INT,
    @WorkDate         DATE,
    @LateMinutes      INT,
    @EarlyExitMinutes INT,
    @HasAnomaly       BIT,
    @ShiftStartUtc    DATETIME2 = NULL,
    @ShiftEndUtc      DATETIME2 = NULL,
    @FirstInUtc       DATETIME2 = NULL,
    @LastOutUtc       DATETIME2 = NULL,
    @AutoExcuseEarly  BIT = 0,                 -- HR's own exit approval covers the early departure
    @AutoExcuseNote   NVARCHAR(300) = NULL,
    @HalfDayAbsenceMinutes INT = 0,            -- script 83 (D3): no punch in the measured half of a half-day-leave day
    @PunchCheckMinutes INT = NULL,             -- script 131: the overtime the day's punch check holds
    @PunchCheckReasons VARCHAR(60) = NULL,     -- script 131: LongDay, OffShift, DayBefore (comma list; NULL = no check)
    @PunchCheckOwned   BIT = 0                 -- script 131: 1 = the day rule speaks for the check; other callers leave it
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @want TABLE ([Type] VARCHAR(20) PRIMARY KEY, [Minutes] INT);
    IF ISNULL(@LateMinutes, 0) > 0           INSERT INTO @want VALUES ('LateArrival',    @LateMinutes);
    IF ISNULL(@EarlyExitMinutes, 0) > 0      INSERT INTO @want VALUES ('EarlyDeparture', @EarlyExitMinutes);
    IF ISNULL(@HasAnomaly, 0) = 1            INSERT INTO @want VALUES ('MissingPunch',   0);
    IF ISNULL(@HalfDayAbsenceMinutes, 0) > 0 INSERT INTO @want VALUES ('HalfDayAbsence', @HalfDayAbsenceMinutes);
    IF @PunchCheckOwned = 1 AND @PunchCheckReasons IS NOT NULL
                                             INSERT INTO @want VALUES ('PunchCheck',     ISNULL(@PunchCheckMinutes, 0));   -- script 131

    /* gone: the condition no longer holds (a 'Corrected' row stays as the record of the correction) */
    DELETE FROM attendance.ATTENDANCE_ANOMALY
    WHERE AttendanceId = @AttendanceId
      AND [Type] NOT IN (SELECT [Type] FROM @want)
      AND ISNULL(Decision, '') <> 'Corrected'
      AND ([Type] <> 'PunchCheck' OR @PunchCheckOwned = 1);              -- script 131: only the day rule removes a check

    /* script 131 (punch check): a day entered by hand answers its punch check */
    IF @PunchCheckOwned = 0
        UPDATE an
        SET Decision = 'Corrected', DecidedAt = SYSUTCDATETIME(), Note = ISNULL(an.Note, N'The day was entered by hand.'),
            UpdatedAt = SYSUTCDATETIME()
        FROM attendance.ATTENDANCE_ANOMALY an
        JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
        WHERE an.AttendanceId = @AttendanceId AND an.[Type] = 'PunchCheck' AND an.Decision IS NULL AND a.IsManual = 1;

    /* still there: the minutes and the times move; the decision does not (usp_Anomaly_ClearIfPunchChanged is the one
       place a decision is withdrawn, and it runs before the rule so the figures are derived without it) */
    UPDATE a
    SET a.[Minutes] = w.[Minutes], a.EmployeeId = @EmployeeId, a.WorkDate = @WorkDate,
        a.ShiftStartUtc = @ShiftStartUtc, a.ShiftEndUtc = @ShiftEndUtc,
        a.PunchInUtc = @FirstInUtc, a.PunchOutUtc = @LastOutUtc,
        a.UpdatedAt = SYSUTCDATETIME()
    FROM attendance.ATTENDANCE_ANOMALY a
    JOIN @want w ON w.[Type] = a.[Type]
    WHERE a.AttendanceId = @AttendanceId;

    /* new */
    INSERT INTO attendance.ATTENDANCE_ANOMALY (AttendanceId, EmployeeId, WorkDate, [Type], [Minutes], ShiftStartUtc, ShiftEndUtc, PunchInUtc, PunchOutUtc)
    SELECT @AttendanceId, @EmployeeId, @WorkDate, w.[Type], w.[Minutes], @ShiftStartUtc, @ShiftEndUtc, @FirstInUtc, @LastOutUtc
    FROM @want w
    WHERE NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY a WHERE a.AttendanceId = @AttendanceId AND a.[Type] = w.[Type]);

    IF @AutoExcuseEarly = 1
        UPDATE attendance.ATTENDANCE_ANOMALY
        SET Decision = 'Excused', DecidedAt = SYSUTCDATETIME(), DecidedByUserId = NULL,
            Note = ISNULL(@AutoExcuseNote, N'Covered by an approved exit permission.'), UpdatedAt = SYSUTCDATETIME()
        WHERE AttendanceId = @AttendanceId AND [Type] = 'EarlyDeparture' AND Decision IS NULL;
END;
GO
/* ---------------------------------------------------------------- 5b. the day rule: punches placed and read in one place.
   The body this database held (script 124's, built on script 117's; their changes keep their own marks), with the
   changes of this script marked 'script 131'. */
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
    /* script 117: the shift's hours valid on the work date (attendance.SHIFT_HOURS), not the hours it has now. script 131:
       reworded, so that script 124 run again no longer takes this body for the one it replaces (trap 49) */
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

    /* ---- the punches attributed to this day ---- */
    /* script 131 (punch placement): the kept punches of the day and the role of each come from
       attendance.fn_DayPunchRoles - the one place they are decided, for this rule, the day drawer, the automatic rule
       and the report alike: the punches attributed to the day (a placement first), the debounce, a punch set aside left
       out, then In / Out. With PunchAutoFrom empty and nothing placed it is exactly the old reading. */
    DECLARE @kept TABLE (RawLogId BIGINT, PunchTimeUtc DATETIME2, PunchType SMALLINT, [Source] VARCHAR(20), DeviceId INT, Seq INT,
                         EffType SMALLINT, Forced VARCHAR(5));
    INSERT INTO @kept (Seq, RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, EffType, Forced)
    SELECT Seq, RawLogId, PunchTimeUtc, PunchType, [Source], DeviceId, EffType, Forced
    FROM attendance.fn_DayPunchRoles(@EmployeeId, @WorkDate);

    DECLARE @HasPunches BIT = CASE WHEN EXISTS (SELECT 1 FROM @kept) THEN 1 ELSE 0 END;
    /* script 131 (punch placement): the readings only a placed or a forced punch can need (a day that starts with an OUT,
       an OUT left out of every pair) apply from PunchAutoFrom, or on a day a placement touches (a punch placed on it, or
       a punch of its own date placed, kept or set aside). Otherwise the day is read exactly as before - in 'Device' mode
       too, where a punch keeps its key and a day can start with an OUT without anything placed. */
    DECLARE @s131Reads BIT = CASE WHEN attendance.fn_PunchAutoFrom() <= @WorkDate
                                    OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp
                                               WHERE pp.EmployeeId = @EmployeeId
                                                 AND (pp.WorkDate = @WorkDate
                                                      OR (pp.PunchTimeUtc >= CAST(@WorkDate AS DATETIME2)
                                                          AND pp.PunchTimeUtc < CAST(DATEADD(DAY, 1, @WorkDate) AS DATETIME2))))
                                  THEN 1 ELSE 0 END;

    /* nothing rostered, nothing punched, nothing recorded -> nothing to say (no absence) */
    IF @HasPunches = 0 AND @Sa IS NULL AND @AttId IS NULL RETURN;

    /* script 83: an unrostered day of an APPROVED roster has no attendance record (listed as worked without roster) */
    IF @MonthApproved = 1 AND @Sa IS NULL AND @AttId IS NULL RETURN;

    /* script 131: the debounce and the direction (In, Out, In, Out... in 'Alternate'; the key in 'Device'; placed roles
       and trusted keys first) were decided by attendance.fn_DayPunchRoles above */
    DECLARE @punch TABLE (Seq INT, PunchTimeUtc DATETIME2, PunchType SMALLINT, PrevType SMALLINT);
    INSERT INTO @punch (Seq, PunchTimeUtc, PunchType, PrevType)
    SELECT Seq, PunchTimeUtc, EffType, LAG(EffType) OVER (ORDER BY Seq) FROM @kept;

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
    /* script 131 (punch placement): with a placed role or a trusted key a punch can be left out of every pair (an OUT
       whose IN was forgotten, after a pair): the day runs from its first paired IN to its last paired OUT, so such a
       punch never stretches it (it stays a missing punch). With no pair the lone punches stay as they are. In
       'Alternate' with nothing placed every OUT and the first IN are paired: nothing changes. */
    IF @Pairs > 0 AND @s131Reads = 1
        SELECT @FirstIn = MIN(InTimeUtc), @LastOut = MAX(OutTimeUtc) FROM @ivl;

    /* script 117: A DAY WITHOUT A ROSTERED SHIFT IS MEASURED AGAINST THE SHIFT ITS FIRST PUNCH FITS - the active shift
       whose start (its hours in force that day) is nearest to the first in. That shift gives the day its LENGTH and
       its break, nothing more: with no roster there is still no late or early rule. No punch, or no active shift:
       the default day (core.fn_StandardDayMinutes - a shift's length too, no longer a setting). */
    DECLARE @RelatedShiftId INT;
    IF @IsRest = 0 AND @ShiftStart IS NULL
        SELECT @RelatedShiftId = rs.ShiftId, @Standard = rs.StandardMinutes, @Break = rs.BreakMinutes
        FROM attendance.fn_ShiftByPunch(@WorkDate, @FirstIn) rs;
    /* script 131 (punch check): the span a stretch of the day is compared with - the rostered shift, else the shift the
       first punch fits, else (below) the longest active shift; start to end, break included */
    DECLARE @s131SpanShiftId INT = CASE WHEN @ShiftStartUtc IS NOT NULL
                                        THEN (SELECT sa.ShiftId FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.ShiftAssignmentId = @Sa)
                                        ELSE @RelatedShiftId END;
    DECLARE @s131Span INT = CASE WHEN @ShiftStartUtc IS NOT NULL THEN DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc)
                                 WHEN @RelatedShiftId IS NOT NULL THEN @Standard + @Break END;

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

    /* script 131 (punch placement): a day whose IN is missing (its punches start with an OUT) is measured from the
       rostered shift's start while the missing punch waits - no lateness, no silent deduction, and its overtime is 0
       (below); with no shift there is nothing to measure (worked 0). A day whose only OUT comes before its only IN,
       nothing paired (a placed role the punches do not bear out), measures nothing either - no lateness, no early
       departure, nothing worked - and waits as a missing punch. */
    DECLARE @s131Inverted BIT = CASE WHEN @s131Reads = 1 AND @Pairs = 0 AND @FirstIn IS NOT NULL AND @LastOut IS NOT NULL
                                          AND @LastOut < @FirstIn THEN 1 ELSE 0 END;
    DECLARE @s131RuleIn DATETIME2 = CASE WHEN @s131Inverted = 1 THEN NULL
                                         WHEN @s131Reads = 1 AND @FirstIn IS NULL AND @LastOut IS NOT NULL AND @ShiftStartUtc IS NOT NULL
                                              AND @ShiftStartUtc < @LastOut THEN @ShiftStartUtc ELSE @FirstIn END;
    DECLARE @s131RuleOut DATETIME2 = CASE WHEN @s131Inverted = 1 THEN NULL ELSE @LastOut END;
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
                                         @s131RuleIn, @s131RuleOut, @Gap, @Approved, @Disposition, @OtApproved, -- script 131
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

    /* script 131 (punch placement): punches with no IN (a punch read as the day's OUT whose IN was forgotten), or with
       nothing paired the right way round, are a day at work with a missing punch, never 'Absent', and nothing is
       measured as overtime */
    IF @s131Reads = 1 AND @HasPunches = 1 AND (@FirstIn IS NULL OR @s131Inverted = 1) AND @LastOut IS NOT NULL
        UPDATE @r SET [Status] = CASE WHEN [Status] = 'Absent' THEN 'Present' ELSE [Status] END, OvertimeMinutes = 0;

    /* script 131 (punch check): from PunchAutoFrom, a day whose punches need a person -
         LongDay    a pair longer than the day's span (@s131Span: the rostered shift, else the shift the first punch fits,
                    else the longest active shift) + PunchLongDayHours + the overtime approved for the day (none on a
                    public holiday: overtime is not paid there, the holiday premium follows the worked minutes);
         OffShift   an approved working roster day whose pairs (120 minutes or more) cover less than half the shift;
         DayBefore  its first punch, on its own date and before the cutoff, not placed by HR, may be the time out of the
                    day before: that day has no punch, or ends on an IN at most 20 h before it, or no active shift starts
                    within 90 minutes of it (nobody starts work then).
       Its overtime is held at 0 (on a holiday the worked minutes are capped at the standard) until the check is decided
       'Excused' (It was worked). A decision answers the day's first in and last out: it is withdrawn, with a note, when
       either changed since. */
    DECLARE @s131From DATE = attendance.fn_PunchAutoFrom();
    DECLARE @s131Reasons VARCHAR(60) = NULL, @s131Held INT = NULL, @s131SugT DATETIME2 = NULL, @s131SugD DATE = NULL,
            @s131Dec VARCHAR(10) = NULL, @s131SpanUsed INT = NULL, @s131Why VARCHAR(12) = NULL, @s131WhyIn DATETIME2 = NULL;
    IF @s131From <= @WorkDate AND @HasPunches = 1
    BEGIN
        DECLARE @s131Hours INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchLongDayHours') AS INT), 4);
        DECLARE @s131Max INT = (SELECT MaxStretch FROM attendance.fn_PunchConst());
        SET @s131SpanUsed = COALESCE(@s131Span, attendance.fn_PunchLimit(@WorkDate) - 60 * @s131Hours);
        IF EXISTS (SELECT 1 FROM @ivl WHERE [Minutes] > @s131SpanUsed + 60 * @s131Hours + CASE WHEN @Holiday = 1 THEN 0 ELSE @OtApproved END)
            SET @s131Reasons = 'LongDay';
        IF @ShiftStartUtc IS NOT NULL AND @IsRest = 0 AND @OnLeave = 0 AND @Holiday = 0 AND @Pairs > 0 AND @Gross >= 120
           AND 2 * ISNULL((SELECT SUM(CASE WHEN o.e > o.s THEN DATEDIFF(MINUTE, o.s, o.e) ELSE 0 END)
                           FROM @ivl i
                           CROSS APPLY (SELECT s = CASE WHEN i.InTimeUtc > @ShiftStartUtc THEN i.InTimeUtc ELSE @ShiftStartUtc END,
                                               e = CASE WHEN i.OutTimeUtc < @ShiftEndUtc THEN i.OutTimeUtc ELSE @ShiftEndUtc END) o), 0)
               < DATEDIFF(MINUTE, @ShiftStartUtc, @ShiftEndUtc)
            SET @s131Reasons = CONCAT(@s131Reasons + ',', 'OffShift');
        DECLARE @s131P DATETIME2 = (SELECT PunchTimeUtc FROM @kept WHERE Seq = 1);
        IF CAST(@s131P AS DATE) = @WorkDate AND CAST(@s131P AS TIME) < attendance.fn_PunchCutoff(@WorkDate)
           AND DATEADD(DAY, -1, @WorkDate) >= @s131From
           AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp
                           WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc = @s131P AND pp.[Source] <> 'Auto')
        BEGIN
            DECLARE @s131Prev TABLE (Seq INT PRIMARY KEY, PunchTimeUtc DATETIME2, EffType SMALLINT);
            INSERT INTO @s131Prev (Seq, PunchTimeUtc, EffType)
            SELECT Seq, PunchTimeUtc, EffType FROM attendance.fn_DayPunchRoles(@EmployeeId, DATEADD(DAY, -1, @WorkDate));
            IF NOT EXISTS (SELECT 1 FROM @s131Prev)
                SET @s131Why = 'NoPunch';
            ELSE IF EXISTS (SELECT 1 FROM (SELECT TOP (1) PunchTimeUtc, EffType FROM @s131Prev ORDER BY Seq DESC) l
                            WHERE l.EffType = 0 AND DATEDIFF(MINUTE, l.PunchTimeUtc, @s131P) <= @s131Max)
                SELECT @s131Why = 'OpenIn', @s131WhyIn = (SELECT TOP (1) PunchTimeUtc FROM @s131Prev ORDER BY Seq DESC);
            /* or nobody starts work at that time: no active shift starts within 90 minutes of it */
            ELSE IF NOT EXISTS (SELECT 1 FROM attendance.SHIFT s
                                CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @WorkDate) h
                                CROSS APPLY (VALUES (-1), (0), (1)) dd(n)
                                WHERE s.IsActive = 1
                                  AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime),
                                                                   CAST(DATEADD(DAY, dd.n, @WorkDate) AS DATETIME2)), @s131P)) <= 90)
                SET @s131Why = 'NoShiftNear';
            IF @s131Why IS NOT NULL
                SELECT @s131Reasons = CONCAT(@s131Reasons + ',', 'DayBefore'), @s131SugT = @s131P, @s131SugD = DATEADD(DAY, -1, @WorkDate);
        END
        IF @s131Reasons IS NOT NULL
        BEGIN
            /* what is held: the overtime measured; on a holiday (no overtime there) the worked minutes beyond the standard */
            SET @s131Held = (SELECT CASE WHEN @Holiday = 1 THEN CASE WHEN WorkedMinutes > StandardMinutes AND StandardMinutes > 0
                                                                    THEN WorkedMinutes - StandardMinutes ELSE 0 END
                                         ELSE OvertimeMinutes END FROM @r);
            UPDATE attendance.ATTENDANCE_ANOMALY
            SET Note = LEFT(CONCAT(N'The punches changed after this was decided (was ', Decision, N') ', NCHAR(8212), N' decide again.',
                                   CASE WHEN Note IS NULL THEN N'' ELSE CONCAT(N' Earlier note: ', Note) END), 300),
                Decision = NULL, DecidedByUserId = NULL, DecidedAt = NULL, UpdatedAt = SYSUTCDATETIME()
            WHERE AttendanceId = @AttId AND [Type] = 'PunchCheck' AND Decision IN ('Excused', 'Deducted')
              AND (ISNULL(PunchInUtc, '19000101') <> ISNULL(@FirstIn, '19000101') OR ISNULL(PunchOutUtc, '19000101') <> ISNULL(@LastOut, '19000101'));
            SET @s131Dec = (SELECT Decision FROM attendance.ATTENDANCE_ANOMALY WHERE AttendanceId = @AttId AND [Type] = 'PunchCheck');
            IF ISNULL(@s131Dec, '') <> 'Excused'
            BEGIN
                UPDATE @r SET OvertimeMinutes = 0;
                IF @Holiday = 1
                    UPDATE @r SET WorkedMinutes = CASE WHEN StandardMinutes > 0 AND WorkedMinutes > StandardMinutes THEN StandardMinutes
                                                       ELSE WorkedMinutes END;
            END
        END
    END
    DECLARE @Status VARCHAR(20) = (SELECT [Status] FROM @r);
    /* QA3: a public holiday worked with a lost punch is a missing punch too (the holiday-work premium is paid on the
       worked minutes, which a lost out-punch leaves at 0) */
    DECLARE @HasAnomaly BIT = CASE WHEN @HasPunches = 1 AND @Status IN ('Present', 'RestDay', 'Holiday')
                                    AND (@InCount <> @OutCount OR @FirstIn IS NULL OR @LastOut IS NULL
                                         OR (@s131Reads = 1 AND @InCount + @OutCount > 2 * @Pairs)) THEN 1 ELSE 0 END;   -- script 131: any punch left out of a pair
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
        @AutoExcuseEarly = 0, @AutoExcuseNote = @AutoNote, @HalfDayAbsenceMinutes = @HalfAbsMinutes,
        @PunchCheckMinutes = @s131Held, @PunchCheckReasons = @s131Reasons, @PunchCheckOwned = 1;          -- script 131
    /* script 131 (punch check): the check's detail, written again with the day */
    DELETE pc FROM attendance.PUNCH_CHECK pc
    JOIN attendance.ATTENDANCE_ANOMALY an ON an.AnomalyId = pc.AnomalyId
    WHERE an.AttendanceId = @AttId;
    INSERT INTO attendance.PUNCH_CHECK (AnomalyId, Reasons, HeldMinutes, SuggestPunchUtc, SuggestWorkDate, SpanMinutes, SpanShiftId,
                                        DayBeforeWhy, DayBeforeInUtc)
    SELECT an.AnomalyId, @s131Reasons, ISNULL(@s131Held, 0), @s131SugT, @s131SugD, @s131SpanUsed, @s131SpanShiftId, @s131Why, @s131WhyIn
    FROM attendance.ATTENDANCE_ANOMALY an
    WHERE an.AttendanceId = @AttId AND an.[Type] = 'PunchCheck' AND @s131Reasons IS NOT NULL;

    /* QA3 (REL-13): the leave minutes moved - a posting made at the period close follows them. script 117: so does a
       day whose LENGTH moved (its shift's hours changed): the same minutes are another share of the day. RepostDay
       changes nothing when the posting already says what the day says. */
    IF ISNULL(@OldExitLeave, 0) <> ISNULL(@ExitLeave, 0) OR ISNULL(@ExitLeave, 0) > 0
        EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;

    COMMIT TRAN;
END;
GO
/* ==================================== 6. the new procedures ==================================== */
/* ---------------------------------------------------------------- 6a. one placement written (and logged when it changes anything) */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_Put
    @EmployeeId   INT,
    @PunchTimeUtc DATETIME2,
    @RawLogId     BIGINT,
    @WorkDate     DATE,
    @Role         VARCHAR(4),
    @Reason       NVARCHAR(400),
    @ByUserId     INT,
    @RunId        UNIQUEIDENTIFIER
AS
BEGIN
    /* script 131: internal (the callers checked everything); HR's placement of one punch - its row inserted or replaced,
       [Source] the columns' default (HR's; never written as a quoted role-like name, which script 126's scan would flag) */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @had BIT = 0, @oW DATE, @oR VARCHAR(4), @oAuto BIT;
    SELECT @had = 1, @oW = WorkDate, @oR = [Role], @oAuto = CASE WHEN [Source] = 'Auto' THEN 1 ELSE 0 END
    FROM attendance.PUNCH_PLACEMENT WITH (UPDLOCK, HOLDLOCK)
    WHERE EmployeeId = @EmployeeId AND PunchTimeUtc = @PunchTimeUtc;
    IF @had = 1
        UPDATE attendance.PUNCH_PLACEMENT
        SET RawLogId = @RawLogId, WorkDate = @WorkDate, [Role] = @Role, [Source] = DEFAULT, Reason = @Reason,
            CreatedUtc = SYSUTCDATETIME(), CreatedByUserId = @ByUserId
        WHERE EmployeeId = @EmployeeId AND PunchTimeUtc = @PunchTimeUtc;
    ELSE
        INSERT INTO attendance.PUNCH_PLACEMENT (EmployeeId, PunchTimeUtc, RawLogId, WorkDate, [Role], Reason, CreatedByUserId)
        VALUES (@EmployeeId, @PunchTimeUtc, @RawLogId, @WorkDate, @Role, @Reason, @ByUserId);
    IF @had = 0 OR @oW <> @WorkDate OR ISNULL(@oR, '') <> ISNULL(@Role, '') OR @oAuto = 1
        INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole,
                                                    Reason, RunId, ByUserId)
        VALUES (@EmployeeId, @PunchTimeUtc, @RawLogId, CASE WHEN @had = 1 THEN 'Replaced' ELSE 'Placed' END, @oW, @WorkDate, @oR, @Role,
                @Reason, @RunId, @ByUserId);
END;
GO

/* ---------------------------------------------------------------- 6b. THE AUTOMATIC RULE
   For one person: the automatic rows of the punches dated From+1 .. To+1 are worked out again. Each day C of that span
   (D = C - 1), only from PunchAutoFrom (D on or after it; R: C on or after it), takes the first kept punch P of C dated
   C, unless P is placed already, D or C is paid or entered by hand, the person is exempt or D is outside the employment:
     T1  P carries a trusted check-out key, D ends on an IN, P at most 20 h after it                     -> D's OUT
     T2  P carries a trusted check-out key, D has no punch, P in the small hours or near a night's end   -> D's OUT
     A   (not G1, not G2) D ends on an IN at most Limit(D) before P, and P in the small hours or D's IN
         near a night's start with P near its end (Night A)                                              -> D's OUT
     B   (not G1, not G2) D has no punch and no approved full-day leave, P in the small hours or near a night's end
         with C's next punch near its start for a night worker (Night B), C reads wrong with P and right without it
                                                                                                         -> D's OUT
     R   then, on C: an odd count of 3 or more, two kept punches less than PunchRepeatMinutes apart (neither placed
         by HR), dropping the second leaves every pair within Limit                                      -> SKIP
   G1: D's own (non-crossing) rostered shift ended more than OvernightAttributionHours before P. G2: C's own rostered
   shift keeps P (P at or after its start, or nearer its start than D's end). A trusted key beats the guards.
   Each decision is written at once, so a decision on D feeds C (a chain resolves itself). Only real differences are
   logged, under @RunId. Nothing at all happens while PunchAutoFrom is empty and the window has no automatic row.
   An automatic row whose day or whose punch's own day is paid or entered by hand stays exactly as it is (trap 43): the
   paid or manual figures were made with it, so taking it away would count its punch twice. It is worked out again only
   once both days are open (a manual day given back to the machine). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_Auto
    @EmployeeId INT,
    @From       DATE,
    @To         DATE,
    @RunId      UNIQUEIDENTIFIER = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @EmployeeId IS NULL OR @From IS NULL OR @To IS NULL OR @To < @From RETURN 0;
    DECLARE @AutoFrom DATE = attendance.fn_PunchAutoFrom();
    DECLARE @WinFrom DATETIME2 = CAST(DATEADD(DAY, 1, @From) AS DATETIME2), @WinTo DATETIME2 = CAST(DATEADD(DAY, 2, @To) AS DATETIME2);
    IF @AutoFrom IS NULL
       AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @EmployeeId AND [Source] = 'Auto'
                         AND PunchTimeUtc >= @WinFrom AND PunchTimeUtc < @WinTo)
        RETURN 0;

    DECLARE @NightH INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'OvernightAttributionHours') AS INT), 4);
    DECLARE @Repeat INT = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchRepeatMinutes') AS INT), 10);
    DECLARE @Max INT, @NightIn INT, @NightOut INT;
    SELECT @Max = MaxStretch, @NightIn = NightInWindow, @NightOut = NightOutWindow FROM attendance.fn_PunchConst();
    DECLARE @Hire DATE, @Term DATE, @Exempt BIT;
    SELECT @Hire = HireDate, @Term = TerminationDate, @Exempt = IsExempt FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId;

    DECLARE @old TABLE (PunchTimeUtc DATETIME2 PRIMARY KEY, RawLogId BIGINT, WorkDate DATE, [Role] VARCHAR(4), Reason NVARCHAR(400), CreatedUtc DATETIME2,
                        Frozen BIT NOT NULL);
    DECLARE @cp TABLE (Seq INT PRIMARY KEY, PunchTimeUtc DATETIME2, RawLogId BIGINT, EffType SMALLINT, Forced VARCHAR(5));
    DECLARE @dp TABLE (Seq INT PRIMARY KEY, PunchTimeUtc DATETIME2, RawLogId BIGINT, EffType SMALLINT, Forced VARCHAR(5));
    DECLARE @bp TABLE (Seq INT PRIMARY KEY, PunchTimeUtc DATETIME2, EffType SMALLINT);

    BEGIN TRAN;
    /* the rule's rows of the window are worked out again - except those on a paid or manual day (Frozen), kept as they are */
    INSERT INTO @old (PunchTimeUtc, RawLogId, WorkDate, [Role], Reason, CreatedUtc, Frozen)
    SELECT pp.PunchTimeUtc, pp.RawLogId, pp.WorkDate, pp.[Role], pp.Reason, pp.CreatedUtc,
           CASE WHEN payroll.fn_IsPeriodPaid(@EmployeeId, pp.WorkDate) = 1
                  OR payroll.fn_IsPeriodPaid(@EmployeeId, CAST(pp.PunchTimeUtc AS DATE)) = 1
                  OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                             WHERE a.EmployeeId = @EmployeeId AND a.IsManual = 1 AND a.WorkDate IN (pp.WorkDate, CAST(pp.PunchTimeUtc AS DATE)))
                THEN 1 ELSE 0 END
    FROM attendance.PUNCH_PLACEMENT pp
    WHERE pp.EmployeeId = @EmployeeId AND pp.[Source] = 'Auto' AND pp.PunchTimeUtc >= @WinFrom AND pp.PunchTimeUtc < @WinTo;
    DELETE pp FROM attendance.PUNCH_PLACEMENT pp
    JOIN @old o ON o.PunchTimeUtc = pp.PunchTimeUtc AND o.Frozen = 0
    WHERE pp.EmployeeId = @EmployeeId AND pp.[Source] = 'Auto';

    IF @AutoFrom IS NOT NULL AND ISNULL(@Exempt, 1) = 0
    BEGIN
        DECLARE @C DATE = CASE WHEN DATEADD(DAY, 1, @From) > @AutoFrom THEN DATEADD(DAY, 1, @From) ELSE @AutoFrom END,
                @D DATE, @P DATETIME2, @PRaw BIGINT, @PKey BIT, @Limit INT, @Small BIT, @DCount INT, @DLast DATETIME2, @DLastIn BIT,
                @DEnd DATETIME2, @DCross BIT, @CStart DATETIME2, @G1 BIT, @G2 BIT, @NightA BIT, @NightB BIT, @NightT BIT,
                @Why NVARCHAR(400), @Next DATETIME2, @n INT, @b DATETIME2, @bRaw BIGINT, @bPrev DATETIME2, @Open BIT;
        WHILE @C <= DATEADD(DAY, 1, @To)
        BEGIN
            SET @D = DATEADD(DAY, -1, @C);
            DELETE FROM @cp; DELETE FROM @dp;
            INSERT INTO @cp (Seq, PunchTimeUtc, RawLogId, EffType, Forced)
            SELECT Seq, PunchTimeUtc, RawLogId, EffType, Forced FROM attendance.fn_DayPunchRoles(@EmployeeId, @C);
            SELECT @P = NULL, @PRaw = NULL, @PKey = 0, @Why = NULL;
            SELECT @P = PunchTimeUtc, @PRaw = RawLogId, @PKey = CASE WHEN Forced = 'Key' THEN 1 ELSE 0 END FROM @cp WHERE Seq = 1;
            IF @P IS NOT NULL AND CAST(@P AS DATE) = @C AND @D >= @AutoFrom
               AND @D >= @Hire AND (@Term IS NULL OR @D <= @Term)
               AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc = @P)
               AND payroll.fn_IsPeriodPaid(@EmployeeId, @D) = 0 AND payroll.fn_IsPeriodPaid(@EmployeeId, @C) = 0
               AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = @EmployeeId AND a.WorkDate IN (@D, @C) AND a.IsManual = 1)
            BEGIN
                INSERT INTO @dp (Seq, PunchTimeUtc, RawLogId, EffType, Forced)
                SELECT Seq, PunchTimeUtc, RawLogId, EffType, Forced FROM attendance.fn_DayPunchRoles(@EmployeeId, @D);
                SET @DCount = (SELECT COUNT(*) FROM @dp);
                SELECT @DLast = NULL, @DLastIn = 0;
                SELECT TOP (1) @DLast = PunchTimeUtc, @DLastIn = CASE WHEN EffType = 0 THEN 1 ELSE 0 END FROM @dp ORDER BY Seq DESC;
                SET @Limit = attendance.fn_PunchLimit(@D);
                SET @Small = CASE WHEN CAST(@P AS TIME) < attendance.fn_PunchCutoff(@C) THEN 1 ELSE 0 END;
                SELECT @DEnd = NULL, @DCross = NULL, @CStart = NULL;
                SELECT TOP (1) @DCross = h.CrossesMidnight,
                       @DEnd = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime) + CASE WHEN h.CrossesMidnight = 1 THEN 1440 ELSE 0 END, CAST(@D AS DATETIME2))
                FROM attendance.SHIFT_ASSIGNMENT sa
                CROSS APPLY attendance.fn_ShiftHoursOn(sa.ShiftId, sa.WorkDate) h
                WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @D AND ISNULL(sa.IsRestDay, 0) = 0;
                SELECT TOP (1) @CStart = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(@C AS DATETIME2))
                FROM attendance.SHIFT_ASSIGNMENT sa
                CROSS APPLY attendance.fn_ShiftHoursOn(sa.ShiftId, sa.WorkDate) h
                WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @C AND ISNULL(sa.IsRestDay, 0) = 0;
                SET @G1 = CASE WHEN @DEnd IS NOT NULL AND @DCross = 0 AND @P > DATEADD(HOUR, @NightH, @DEnd) THEN 1 ELSE 0 END;
                SET @G2 = CASE WHEN @CStart IS NOT NULL
                                    AND (@P >= @CStart OR DATEDIFF(MINUTE, @P, @CStart) < DATEDIFF(MINUTE, COALESCE(@DEnd, CAST(@C AS DATETIME2)), @P))
                               THEN 1 ELSE 0 END;
                SET @Next = (SELECT PunchTimeUtc FROM @cp WHERE Seq = 2);
                /* the nights (active shifts crossing midnight): T - P near a night's end; A - D's last IN near a night's
                   start and P near its end */
                SET @NightT = CASE WHEN EXISTS (SELECT 1 FROM attendance.SHIFT s CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @C) h
                                                WHERE s.IsActive = 1 AND h.CrossesMidnight = 1
                                                  AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime), CAST(@C AS DATETIME2)), @P)) <= @NightOut)
                                   THEN 1 ELSE 0 END;
                SET @NightA = CASE WHEN @DLastIn = 1 AND EXISTS (
                                        SELECT 1 FROM attendance.SHIFT s CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @D) h
                                        WHERE s.IsActive = 1 AND h.CrossesMidnight = 1
                                          AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(@D AS DATETIME2)), @DLast)) <= @NightIn
                                          AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime), CAST(@C AS DATETIME2)), @P)) <= @NightOut)
                                   THEN 1 ELSE 0 END;
                /* B - P near a night's end and C's next punch near its start, for a night worker: C's own roster row is that
                   night, or the day before D was that night (an IN near its start, then an OUT near its end) */
                SET @NightB = 0;
                IF @DCount = 0 AND @Small = 0 AND @PKey = 0 AND @NightT = 1 AND @Next IS NOT NULL
                BEGIN
                    DELETE FROM @bp;
                    INSERT INTO @bp (Seq, PunchTimeUtc, EffType)
                    SELECT Seq, PunchTimeUtc, EffType FROM attendance.fn_DayPunchRoles(@EmployeeId, DATEADD(DAY, -1, @D));
                    SET @NightB = CASE WHEN EXISTS (
                        SELECT 1 FROM attendance.SHIFT s CROSS APPLY attendance.fn_ShiftHoursOn(s.ShiftId, @C) h
                        WHERE s.IsActive = 1 AND h.CrossesMidnight = 1
                          AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime), CAST(@C AS DATETIME2)), @P)) <= @NightOut
                          AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(@C AS DATETIME2)), @Next)) <= @NightIn
                          AND (EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @C
                                         AND sa.ShiftId = s.ShiftId AND ISNULL(sa.IsRestDay, 0) = 0)
                               OR EXISTS (SELECT 1 FROM @bp i JOIN @bp o ON o.Seq = i.Seq + 1
                                          WHERE i.EffType = 0 AND o.EffType = 1
                                            AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.StartTime), CAST(DATEADD(DAY, -1, @D) AS DATETIME2)), i.PunchTimeUtc)) <= @NightIn
                                            AND ABS(DATEDIFF(MINUTE, DATEADD(MINUTE, DATEDIFF(MINUTE, 0, h.EndTime), CAST(@D AS DATETIME2)), o.PunchTimeUtc)) <= @NightOut)))
                        THEN 1 ELSE 0 END;
                END
                IF @PKey = 1
                BEGIN
                    IF @DCount > 0 AND @DLastIn = 1 AND DATEDIFF(MINUTE, @DLast, @P) <= @Max
                        SET @Why = CONCAT(N'T1: A check-out key; ', FORMAT(@D, 'd MMM', 'en-US'), N' ends on an IN at ', FORMAT(@DLast, 'HH:mm', 'en-US'),
                                          N' (', DATEDIFF(MINUTE, @DLast, @P), N' min before).');
                    ELSE IF @DCount = 0 AND (@Small = 1 OR @NightT = 1)
                        SET @Why = CONCAT(N'T2: A check-out key in the small hours; ', FORMAT(@D, 'd MMM', 'en-US'), N' has no punch.');
                END
                ELSE IF @G1 = 0 AND @G2 = 0
                BEGIN
                    IF @DCount > 0 AND @DLastIn = 1 AND DATEDIFF(MINUTE, @DLast, @P) <= @Limit AND (@Small = 1 OR @NightA = 1)
                        SET @Why = CONCAT(N'A: ', FORMAT(@D, 'd MMM', 'en-US'), N' ends on an IN at ', FORMAT(@DLast, 'HH:mm', 'en-US'),
                                          N' with no out (', DATEDIFF(MINUTE, @DLast, @P), N' min before).');
                    ELSE IF @DCount = 0 AND (@Small = 1 OR @NightB = 1)
                         AND NOT EXISTS (SELECT 1 FROM workflow.LEAVE_REQUEST lr
                                         JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId
                                         WHERE lr.EmployeeId = @EmployeeId AND ri.[Status] = 'Approved' AND lr.HalfDay IS NULL
                                           AND @D BETWEEN lr.FromDate AND ISNULL(lr.ApprovedToDate, lr.ToDate))
                    BEGIN
                        /* C with P reads wrong (P alone, an odd count of 3 or more, or a pair longer than the limit) and C
                           without P reads right (every alternate pair within the limit; a trailing IN is allowed) */
                        SET @n = (SELECT COUNT(*) FROM @cp);
                        IF (@n = 1 OR (@n >= 3 AND @n % 2 = 1)
                            OR EXISTS (SELECT 1 FROM (SELECT Seq, PunchTimeUtc, LEAD(PunchTimeUtc) OVER (ORDER BY Seq) AS Nx FROM @cp) z
                                       WHERE z.Seq % 2 = 1 AND z.Nx IS NOT NULL AND DATEDIFF(MINUTE, z.PunchTimeUtc, z.Nx) > @Limit))
                           AND NOT EXISTS (SELECT 1 FROM (SELECT Seq, PunchTimeUtc, LEAD(PunchTimeUtc) OVER (ORDER BY Seq) AS Nx FROM @cp WHERE Seq > 1) z
                                           WHERE z.Seq % 2 = 0 AND z.Nx IS NOT NULL AND DATEDIFF(MINUTE, z.PunchTimeUtc, z.Nx) > @Limit)
                            SET @Why = CONCAT(N'B: ', FORMAT(@D, 'd MMM', 'en-US'), N' has no punch; ', FORMAT(@C, 'd MMM', 'en-US'),
                                              N' reads right only without this punch.');
                    END
                END
                IF @Why IS NOT NULL
                    INSERT INTO attendance.PUNCH_PLACEMENT (EmployeeId, PunchTimeUtc, RawLogId, WorkDate, [Role], [Source], Reason)
                    VALUES (@EmployeeId, @P, @PRaw, @D, 'OUT', 'Auto', @Why);
            END

            /* R: a repeat press on C */
            IF @Repeat > 0 AND @C >= @AutoFrom AND @C >= @Hire AND (@Term IS NULL OR @C <= @Term)
               AND payroll.fn_IsPeriodPaid(@EmployeeId, @C) = 0
               AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = @EmployeeId AND a.WorkDate = @C AND a.IsManual = 1)
            BEGIN
                DELETE FROM @cp;
                INSERT INTO @cp (Seq, PunchTimeUtc, RawLogId, EffType, Forced)
                SELECT Seq, PunchTimeUtc, RawLogId, EffType, Forced FROM attendance.fn_DayPunchRoles(@EmployeeId, @C);
                SET @n = (SELECT COUNT(*) FROM @cp);
                IF @n >= 3 AND @n % 2 = 1
                BEGIN
                    SELECT @b = NULL, @bRaw = NULL, @bPrev = NULL;
                    SELECT TOP (1) @b = y.PunchTimeUtc, @bRaw = y.RawLogId, @bPrev = x.PunchTimeUtc
                    FROM @cp x JOIN @cp y ON y.Seq = x.Seq + 1
                    WHERE DATEDIFF(MINUTE, x.PunchTimeUtc, y.PunchTimeUtc) < @Repeat
                      AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp
                                      WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc IN (x.PunchTimeUtc, y.PunchTimeUtc))
                    ORDER BY x.Seq;
                    IF @b IS NOT NULL AND NOT EXISTS (
                        SELECT 1 FROM (SELECT PunchTimeUtc, ROW_NUMBER() OVER (ORDER BY Seq) AS Rn, LEAD(PunchTimeUtc) OVER (ORDER BY Seq) AS Nx
                                       FROM @cp WHERE PunchTimeUtc <> @b) z
                        WHERE z.Rn % 2 = 1 AND z.Nx IS NOT NULL AND DATEDIFF(MINUTE, z.PunchTimeUtc, z.Nx) > attendance.fn_PunchLimit(@C))
                        INSERT INTO attendance.PUNCH_PLACEMENT (EmployeeId, PunchTimeUtc, RawLogId, WorkDate, [Role], [Source], Reason)
                        VALUES (@EmployeeId, @b, @bRaw, @C, 'SKIP', 'Auto',
                                CONCAT(N'R: Pressed again ', DATEDIFF(MINUTE, @bPrev, @b), N' min after ', FORMAT(@bPrev, 'HH:mm', 'en-US'), N'; not counted.'));
                END
            END
            SET @C = DATEADD(DAY, 1, @C);
        END
    END

    /* an unchanged row keeps the time it was first placed */
    UPDATE pp SET CreatedUtc = o.CreatedUtc
    FROM attendance.PUNCH_PLACEMENT pp
    JOIN @old o ON o.PunchTimeUtc = pp.PunchTimeUtc AND o.WorkDate = pp.WorkDate AND ISNULL(o.[Role], '') = ISNULL(pp.[Role], '')
    WHERE pp.EmployeeId = @EmployeeId AND pp.[Source] = 'Auto';

    /* only real differences are logged */
    INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole,
                                                [Source], Reason, RunId, ByUserId)
    SELECT @EmployeeId, COALESCE(n.PunchTimeUtc, o.PunchTimeUtc), COALESCE(n.RawLogId, o.RawLogId),
           CASE WHEN o.PunchTimeUtc IS NULL THEN 'Placed' WHEN n.PunchTimeUtc IS NULL THEN 'Removed' ELSE 'Replaced' END,
           o.WorkDate, n.WorkDate, o.[Role], n.[Role], 'Auto', COALESCE(n.Reason, o.Reason), @RunId, NULL
    FROM (SELECT PunchTimeUtc, RawLogId, WorkDate, [Role], Reason FROM attendance.PUNCH_PLACEMENT
          WHERE EmployeeId = @EmployeeId AND [Source] = 'Auto' AND PunchTimeUtc >= @WinFrom AND PunchTimeUtc < @WinTo) n
    FULL JOIN @old o ON o.PunchTimeUtc = n.PunchTimeUtc
    WHERE o.PunchTimeUtc IS NULL OR n.PunchTimeUtc IS NULL OR o.WorkDate <> n.WorkDate OR ISNULL(o.[Role], '') <> ISNULL(n.[Role], '');
    COMMIT TRAN;
END;
GO

/* ---------------------------------------------------------------- 6c. re-deriving days, and removing a record left with nothing */
/* One day: a record left with no punch, no row of an approved roster, not manual, Present or Absent, without a
   correction request, without a decided anomaly and not paid is removed (trap 37); then the day rule. A day still to
   come (today or later, Beirut) with no punch gets no record at all: a night's out placed on the day before must not
   leave "Absent" on today's board before the person arrives (the nightly MarkAbsentees judges a day once it is over). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_RederiveDay
    @EmployeeId INT,
    @WorkDate   DATE
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @EmployeeId IS NULL OR @WorkDate IS NULL RETURN 0;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @NoPunch BIT = CASE WHEN EXISTS (SELECT 1 FROM attendance.fn_DayPunchRoles(@EmployeeId, @WorkDate)) THEN 0 ELSE 1 END;
    IF @NoPunch = 1
       AND payroll.fn_IsPeriodPaid(@EmployeeId, @WorkDate) = 0
       AND (@WorkDate >= @Today
            OR NOT EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                           JOIN attendance.ROSTER_MONTH rm ON rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate)
                                                          AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1)
                                                          AND rm.[Status] = 'Approved'
                           WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate = @WorkDate))
    BEGIN
        BEGIN TRAN;
        DELETE a FROM attendance.ATTENDANCE_RECORD a
        WHERE a.EmployeeId = @EmployeeId AND a.WorkDate = @WorkDate AND a.IsManual = 0 AND a.[Status] IN ('Present', 'Absent')
          AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c WHERE c.AttendanceId = a.AttendanceId)
          AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId AND an.Decision IS NOT NULL);
        IF @@ROWCOUNT > 0
            EXEC workflow.usp_ExitPermission_RepostDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;
        COMMIT TRAN;
    END
    IF @NoPunch = 1 AND @WorkDate >= @Today
       AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate)
        RETURN 0;
    EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @EmployeeId, @WorkDate = @WorkDate;
END;
GO

CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_RederiveDays
    @EmployeeId INT,
    @From       DATE,
    @To         DATE
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @d DATE = @From;
    WHILE @d <= @To
    BEGIN
        EXEC attendance.usp_PunchPlacement_RederiveDay @EmployeeId = @EmployeeId, @WorkDate = @d;
        SET @d = DATEADD(DAY, 1, @d);
    END
END;
GO

/* the days a call moved punches on (its log rows: the day before each punch, its own day, the day after - the old day,
   the new day and the day after each; only that person's when @EmployeeId is given, for a run shared by several people),
   plus a span of one person; each day once, in date order. No INSERT ... EXEC: the days are read back from
   PUNCH_PLACEMENT_LOG (traps 14, 33). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_RederiveRun
    @RunId      UNIQUEIDENTIFIER,
    @EmployeeId INT  = NULL,
    @From       DATE = NULL,
    @To         DATE = NULL,
    @DaysOut    INT  = NULL OUTPUT
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @DaysOut = 0;
    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    IF @RunId IS NOT NULL
        INSERT INTO @days (EmployeeId, WorkDate)
        SELECT DISTINCT l.EmployeeId, DATEADD(DAY, n.n, CAST(l.PunchTimeUtc AS DATE))
        FROM attendance.PUNCH_PLACEMENT_LOG l
        CROSS JOIN (VALUES (-1), (0), (1)) n(n)
        WHERE l.RunId = @RunId AND (@EmployeeId IS NULL OR l.EmployeeId = @EmployeeId);
    IF @EmployeeId IS NOT NULL AND @From IS NOT NULL
    BEGIN
        DECLARE @x DATE = @From;
        WHILE @x <= ISNULL(@To, @From)
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM @days WHERE EmployeeId = @EmployeeId AND WorkDate = @x)
                INSERT INTO @days (EmployeeId, WorkDate) VALUES (@EmployeeId, @x);
            SET @x = DATEADD(DAY, 1, @x);
        END
    END
    DECLARE @e INT, @d DATE;
    DECLARE d_cur CURSOR LOCAL FAST_FORWARD FOR SELECT EmployeeId, WorkDate FROM @days ORDER BY EmployeeId, WorkDate;
    OPEN d_cur; FETCH NEXT FROM d_cur INTO @e, @d;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC attendance.usp_PunchPlacement_RederiveDay @EmployeeId = @e, @WorkDate = @d;
        SET @DaysOut += 1;
        FETCH NEXT FROM d_cur INTO @e, @d;
    END
    CLOSE d_cur; DEALLOCATE d_cur;
END;
GO

/* a manual day given back to the machine (internal: the callers checked it): its figures kept, IsManual = 0, the
   anomalies the manual path marked Corrected open again */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_GiveBackApply
    @AttendanceId BIGINT,
    @Note         NVARCHAR(400) = NULL,
    @ByUserId     INT = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    INSERT INTO attendance.MANUAL_DAY_RELEASE (AttendanceId, EmployeeId, WorkDate, FirstInUtc, LastOutUtc, WorkedMinutes, OvertimeMinutes,
                                               [Status], HrNote, ByUserId, Note)
    SELECT a.AttendanceId, a.EmployeeId, a.WorkDate, a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes, a.[Status], a.HrNote, @ByUserId, @Note
    FROM attendance.ATTENDANCE_RECORD a WHERE a.AttendanceId = @AttendanceId AND a.IsManual = 1;
    IF @@ROWCOUNT > 0
    BEGIN
        UPDATE attendance.ATTENDANCE_RECORD SET IsManual = 0 WHERE AttendanceId = @AttendanceId;
        UPDATE attendance.ATTENDANCE_ANOMALY
        SET Decision = NULL, DecidedByUserId = NULL, DecidedAt = NULL, UpdatedAt = SYSUTCDATETIME(),
            Note = LEFT(CONCAT(N'The day was given back to the machine.', CASE WHEN Note IS NULL THEN N'' ELSE CONCAT(N' Earlier note: ', Note) END), 300)
        WHERE AttendanceId = @AttendanceId AND Decision = 'Corrected';
    END
    COMMIT TRAN;
END;
GO
/* ---------------------------------------------------------------- 6d. HR places a punch (the drawer's menu, the check card)
   @Role NULL = keep it on @WorkDate as it comes. The checks come first and write nothing (no XACT_ABORT while refusing,
   traps 45 and 51); then, under the processor's application lock, one transaction: the give-back when asked, the
   placement (and the following days when asked), the rule for the days around them, every changed day and the day after
   re-derived. A dry run does the same and rolls it back. Five result sets (SQL_CONTRACT 1.2). The caller must manage
   every day the call writes: the punch's own date, the day it counts on now and the day it joins (a day given back
   with it included); the following days stop at the first one of a branch the caller does not manage. */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_Place
    @CallerUserId     INT,
    @EmployeeId       INT,
    @RawLogId         BIGINT,
    @WorkDate         DATE,
    @Role             VARCHAR(4) = NULL,
    @Note             NVARCHAR(400) = NULL,
    @ApplyToFollowing BIT = 0,
    @GiveBackManualDay BIT = 0,
    @DryRun           BIT = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    DECLARE @msg NVARCHAR(600), @T DATETIME2, @RawEmp INT, @Own DATE, @Cur DATE, @TargetAtt BIGINT, @TargetManual BIT = 0, @CurManual BIT = 0;
    SET @Role = NULLIF(LTRIM(RTRIM(@Role)), '');
    SET @Note = NULLIF(LTRIM(RTRIM(@Note)), N'');
    SET @ApplyToFollowing = ISNULL(@ApplyToFollowing, 0); SET @GiveBackManualDay = ISNULL(@GiveBackManualDay, 0); SET @DryRun = ISNULL(@DryRun, 0);
    IF @Role IS NOT NULL AND @Role NOT IN ('IN', 'OUT', 'SKIP')
    BEGIN RAISERROR('Role must be IN, OUT, SKIP or empty.', 16, 1); RETURN 1; END
    IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId)
    BEGIN RAISERROR('Employee not found.', 16, 1); RETURN 1; END
    SELECT @T = PunchTimeUtc, @RawEmp = EmployeeId FROM attendance.RAW_DEVICE_LOG WHERE RawLogId = @RawLogId;
    IF @T IS NULL OR ISNULL(@RawEmp, -1) <> @EmployeeId
    BEGIN RAISERROR('This punch is not this person''s.', 16, 1); RETURN 1; END
    SET @Own = CAST(@T AS DATE);
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @Own) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    IF @WorkDate IS NULL OR (@WorkDate <> @Own AND @WorkDate <> DATEADD(DAY, -1, @Own))
    BEGIN RAISERROR('This punch can count only on its own day or the day before.', 16, 1); RETURN 1; END
    SET @Cur = attendance.fn_AttributedWorkDate(@EmployeeId, @T);
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @WorkDate) = 0 OR attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @Cur) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    IF payroll.fn_IsPeriodPaid(@EmployeeId, @Cur) = 1
    BEGIN
        SET @msg = CONCAT(FORMAT(@Cur, 'ddd d MMM', 'en-US'), N' is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    SELECT @TargetAtt = AttendanceId, @TargetManual = IsManual FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EmployeeId AND WorkDate = @WorkDate;
    SET @CurManual = CASE WHEN @Cur <> @WorkDate AND EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD
                                                             WHERE EmployeeId = @EmployeeId AND WorkDate = @Cur AND IsManual = 1) THEN 1 ELSE 0 END;
    IF @CurManual = 1
    BEGIN
        SET @msg = CONCAT(FORMAT(@Cur, 'ddd d MMM', 'en-US'), N' was entered by hand. Give it back to the machine first.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    IF ISNULL(@TargetManual, 0) = 1 AND @GiveBackManualDay = 0
    BEGIN
        SET @msg = CONCAT(FORMAT(@WorkDate, 'ddd d MMM', 'en-US'), N' was entered by hand. Give it back to the machine first',
                          CASE WHEN @Role = 'OUT' THEN CONCAT(N' ', NCHAR(8212), N' or choose ''Give ', FORMAT(@WorkDate, 'd MMM', 'en-US'),
                                                              N' back and make ', FORMAT(@T, 'HH:mm', 'en-US'), N' its time out''') ELSE N'' END, N'.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    IF ISNULL(@TargetManual, 0) = 1 AND payroll.fn_IsPeriodPaid(@EmployeeId, @WorkDate) = 1
    BEGIN
        SET @msg = CONCAT(FORMAT(@WorkDate, 'ddd d MMM', 'en-US'), N' is paid: it cannot be given back to the machine. Raise a payroll adjustment instead.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    IF ISNULL(@TargetManual, 0) = 1
       AND EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c WHERE c.AttendanceId = @TargetAtt AND c.ApprovalStatus = 'Pending')
    BEGIN RAISERROR('A correction request for this day is waiting: decide it first.', 16, 1); RETURN 1; END

    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    SET XACT_ABORT ON;
    DECLARE @RunId UNIQUEIDENTIFIER = NEWID(), @Applied INT = 0;
    DECLARE @fol TABLE (K INT PRIMARY KEY, RawLogId BIGINT, PunchTimeUtc DATETIME2, WorkDate DATE);
    DECLARE @placed TABLE (Seq INT IDENTITY(1,1) PRIMARY KEY, RawLogId BIGINT, PunchTimeUtc DATETIME2, WorkDate DATE, [Role] VARCHAR(4), IsFollowing BIT);
    DECLARE @notes TABLE (Seq INT IDENTITY(1,1) PRIMARY KEY, Note NVARCHAR(400));
    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, Named BIT NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    DECLARE @snap TABLE (Phase CHAR(1) NOT NULL, EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, AttendanceId BIGINT NULL, [Status] VARCHAR(20) NULL,
                         FirstInUtc DATETIME2 NULL, LastOutUtc DATETIME2 NULL, WorkedMinutes INT NOT NULL, OvertimeMinutes INT NOT NULL,
                         HeldMinutes INT NOT NULL, Anomalies VARCHAR(200) NOT NULL, CheckReasons VARCHAR(60) NOT NULL, IsManual BIT NOT NULL,
                         IsPaid BIT NOT NULL, PRIMARY KEY (Phase, EmployeeId, WorkDate));
    BEGIN TRY
        BEGIN TRAN;
        SAVE TRAN s131_place;

        /* "the same for the following days" (DESIGN 6.1), only where the pattern can be checked - matching a time of day
           alone would take each next day's genuine punch:
             Out   the time out of the day before: each next date's first punch, within 120 minutes of P's time of day,
                   whose day before has no punch or ends on an IN with no out once the punches before it in the chain are
                   placed (tried in a savepoint rolled back at once) - a night's out again;
             Keep  kept on its own day, for a first punch the rule placed on the day before or an open "Check the punches"
                   (DayBefore) suggests: each next date's first punch, within 120 minutes, in the same situation.
           Every other choice (read as an IN or an OUT, set aside, keep a punch nobody moved) has none. Not placed by HR, its
           days open, not entered by hand and of a branch the caller manages; at most ChainDays, stopping at the first date
           without one. */
        DECLARE @Tod INT = DATEDIFF(MINUTE, CAST(@Own AS DATETIME2), @T), @Off INT = DATEDIFF(DAY, @Own, @WorkDate),
                @Chain INT = (SELECT ChainDays FROM attendance.fn_PunchConst()), @k INT = 1, @X DATE, @Q DATETIME2, @QRaw BIGINT,
                @QDay DATE, @QCur DATE, @Hire DATE, @Term DATE, @Pattern VARCHAR(4) = NULL;
        SELECT @Hire = HireDate, @Term = TerminationDate FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId;
        IF @Role = 'OUT' AND @Off = -1
            SET @Pattern = 'Out';
        ELSE IF @Role IS NULL AND @Off = 0
                AND (EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc = @T
                               AND pp.[Source] = 'Auto' AND pp.WorkDate = DATEADD(DAY, -1, @Own))
                     OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                                WHERE an.EmployeeId = @EmployeeId AND an.WorkDate = @Own AND an.[Type] = 'PunchCheck' AND an.Decision IS NULL
                                  AND CHARINDEX('DayBefore', pc.Reasons) > 0 AND pc.SuggestPunchUtc = @T))
            SET @Pattern = 'Keep';
        IF @Pattern = 'Out'
        BEGIN
            SAVE TRAN s131_chain;
            EXEC attendance.usp_PunchPlacement_Put @EmployeeId = @EmployeeId, @PunchTimeUtc = @T, @RawLogId = @RawLogId, @WorkDate = @WorkDate,
                 @Role = @Role, @Reason = NULL, @ByUserId = @CallerUserId, @RunId = @RunId;
        END
        WHILE @Pattern IS NOT NULL AND @k <= @Chain
        BEGIN
            SET @X = DATEADD(DAY, @k, @Own);
            SELECT @Q = NULL, @QRaw = NULL;
            SELECT TOP (1) @Q = r.PunchTimeUtc, @QRaw = r.RawLogId
            FROM attendance.RAW_DEVICE_LOG r
            WHERE r.EmployeeId = @EmployeeId AND r.PunchTimeUtc >= CAST(@X AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 1, @X) AS DATETIME2)
              AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT s WHERE s.EmployeeId = r.EmployeeId AND s.PunchTimeUtc = r.PunchTimeUtc
                                AND s.[Role] = 'SKIP' AND s.[Source] <> 'Auto')
            ORDER BY r.PunchTimeUtc, r.RawLogId;
            IF @Q IS NULL OR ABS(DATEDIFF(MINUTE, CAST(@X AS DATETIME2), @Q) - @Tod) > 120 BREAK;
            IF EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc = @Q AND pp.[Source] <> 'Auto') BREAK;
            SELECT @QDay = DATEADD(DAY, @Off, @X), @QCur = attendance.fn_AttributedWorkDate(@EmployeeId, @Q);
            IF payroll.fn_IsPeriodPaid(@EmployeeId, @QCur) = 1 OR payroll.fn_IsPeriodPaid(@EmployeeId, @QDay) = 1
               OR @QDay < @Hire OR @QDay > @Term
               OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = @EmployeeId AND a.WorkDate IN (@QDay, @QCur) AND a.IsManual = 1)
               OR attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @X) = 0 OR attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @QDay) = 0
               OR attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @QCur) = 0
                BREAK;
            IF @Pattern = 'Out'
               AND EXISTS (SELECT 1 FROM (SELECT TOP (1) l.EffType FROM attendance.fn_DayPunchRoles(@EmployeeId, DATEADD(DAY, -1, @X)) l
                                          WHERE l.PunchTimeUtc <> @Q ORDER BY l.Seq DESC) z WHERE z.EffType = 1)
                BREAK;
            IF @Pattern = 'Keep'
               AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp WHERE pp.EmployeeId = @EmployeeId AND pp.PunchTimeUtc = @Q
                                 AND pp.[Source] = 'Auto' AND pp.WorkDate = DATEADD(DAY, -1, @X))
               AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
                               WHERE an.EmployeeId = @EmployeeId AND an.WorkDate = @X AND an.[Type] = 'PunchCheck' AND an.Decision IS NULL
                                 AND CHARINDEX('DayBefore', pc.Reasons) > 0 AND pc.SuggestPunchUtc = @Q)
                BREAK;
            INSERT INTO @fol (K, RawLogId, PunchTimeUtc, WorkDate) VALUES (@k, @QRaw, @Q, @QDay);
            IF @Pattern = 'Out'
                EXEC attendance.usp_PunchPlacement_Put @EmployeeId = @EmployeeId, @PunchTimeUtc = @Q, @RawLogId = @QRaw, @WorkDate = @QDay,
                     @Role = @Role, @Reason = NULL, @ByUserId = @CallerUserId, @RunId = @RunId;
            SET @k += 1;
        END
        IF @Pattern = 'Out' ROLLBACK TRAN s131_chain;

        /* the days: around P (and the following punches when applied), wide enough for what the rule may move */
        DECLARE @Last DATE = CASE WHEN @ApplyToFollowing = 1 AND EXISTS (SELECT 1 FROM @fol)
                                  THEN (SELECT MAX(CAST(PunchTimeUtc AS DATE)) FROM @fol) ELSE @Own END;
        DECLARE @dd DATE = DATEADD(DAY, -2, @Own);
        WHILE @dd <= DATEADD(DAY, 3, @Last)
        BEGIN
            INSERT INTO @days (EmployeeId, WorkDate, Named) VALUES (@EmployeeId, @dd, 0);
            SET @dd = DATEADD(DAY, 1, @dd);
        END
        UPDATE d SET Named = 1 FROM @days d
        WHERE d.WorkDate BETWEEN DATEADD(DAY, -1, @Own) AND DATEADD(DAY, 1, @Own)
           OR (@ApplyToFollowing = 1 AND EXISTS (SELECT 1 FROM @fol f WHERE d.WorkDate BETWEEN DATEADD(DAY, -1, CAST(f.PunchTimeUtc AS DATE))
                                                                                         AND DATEADD(DAY, 1, CAST(f.PunchTimeUtc AS DATE))));
        INSERT INTO @snap SELECT 'B', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;

        IF ISNULL(@TargetManual, 0) = 1 AND @GiveBackManualDay = 1
            EXEC attendance.usp_Attendance_GiveBackApply @AttendanceId = @TargetAtt, @Note = @Note, @ByUserId = @CallerUserId;

        EXEC attendance.usp_PunchPlacement_Put @EmployeeId = @EmployeeId, @PunchTimeUtc = @T, @RawLogId = @RawLogId, @WorkDate = @WorkDate,
             @Role = @Role, @Reason = @Note, @ByUserId = @CallerUserId, @RunId = @RunId;
        INSERT INTO @placed (RawLogId, PunchTimeUtc, WorkDate, [Role], IsFollowing) VALUES (@RawLogId, @T, @WorkDate, @Role, 0);
        IF @ApplyToFollowing = 1
        BEGIN
            DECLARE @fRaw BIGINT, @fT DATETIME2, @fD DATE;
            DECLARE f_cur CURSOR LOCAL STATIC FOR SELECT RawLogId, PunchTimeUtc, WorkDate FROM @fol ORDER BY K;
            OPEN f_cur; FETCH NEXT FROM f_cur INTO @fRaw, @fT, @fD;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC attendance.usp_PunchPlacement_Put @EmployeeId = @EmployeeId, @PunchTimeUtc = @fT, @RawLogId = @fRaw, @WorkDate = @fD,
                     @Role = @Role, @Reason = @Note, @ByUserId = @CallerUserId, @RunId = @RunId;
                INSERT INTO @placed (RawLogId, PunchTimeUtc, WorkDate, [Role], IsFollowing) VALUES (@fRaw, @fT, @fD, @Role, 1);
                SET @Applied += 1;
                FETCH NEXT FROM f_cur INTO @fRaw, @fT, @fD;
            END
            CLOSE f_cur; DEALLOCATE f_cur;
        END

        /* the rule for the days around them (D-1 .. C+1), then every changed day and the day after */
        DECLARE @AF DATE = DATEADD(DAY, -2, @Own), @AT DATE = DATEADD(DAY, 1, @Last);
        EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @EmployeeId, @From = @AF, @To = @AT, @RunId = @RunId;
        DECLARE @RF DATE = DATEADD(DAY, -1, @Own), @RT DATE = DATEADD(DAY, 1, @Last);
        EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId, @EmployeeId = @EmployeeId, @From = @RF, @To = @RT;

        INSERT INTO @snap SELECT 'A', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;

        IF @DryRun = 1 ROLLBACK TRAN s131_place;
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';

    IF payroll.fn_IsPeriodPaid(@EmployeeId, @WorkDate) = 1 AND @Cur <> @WorkDate
        INSERT INTO @notes (Note) VALUES (CONCAT(FORMAT(@WorkDate, 'd MMM', 'en-US'), N' is paid: its figures stay as they were paid. ',
                                                 FORMAT(@Cur, 'd MMM', 'en-US'), N' stops counting this punch.'));
    IF @Applied > 0
        INSERT INTO @notes (Note) VALUES (CONCAT(@Applied, N' following day', CASE WHEN @Applied = 1 THEN N'' ELSE N's' END,
                                                 CASE WHEN @DryRun = 1 THEN N' would be' WHEN @Applied = 1 THEN N' was' ELSE N' were' END,
                                                 N' placed the same way.'));

    SELECT @DryRun AS DryRun, @RunId AS RunId, @Applied AS FollowingApplied;
    SELECT RawLogId, PunchTimeUtc, WorkDate, [Role], IsFollowing FROM @placed ORDER BY Seq;
    SELECT RawLogId, PunchTimeUtc, WorkDate FROM @fol ORDER BY K;
    SELECT d.EmployeeId, e.FullName, d.WorkDate,
           b.AttendanceId AS BeforeAttendanceId, b.[Status] AS BeforeStatus, b.FirstInUtc AS BeforeFirstInUtc, b.LastOutUtc AS BeforeLastOutUtc,
           b.WorkedMinutes AS BeforeWorkedMinutes, b.OvertimeMinutes AS BeforeOvertimeMinutes, b.HeldMinutes AS BeforeHeldMinutes,
           b.Anomalies AS BeforeAnomalies, b.CheckReasons AS BeforeCheckReasons, b.IsManual AS BeforeIsManual, b.IsPaid AS BeforeIsPaid,
           a.AttendanceId AS AfterAttendanceId, a.[Status] AS AfterStatus, a.FirstInUtc AS AfterFirstInUtc, a.LastOutUtc AS AfterLastOutUtc,
           a.WorkedMinutes AS AfterWorkedMinutes, a.OvertimeMinutes AS AfterOvertimeMinutes, a.HeldMinutes AS AfterHeldMinutes,
           a.Anomalies AS AfterAnomalies, a.CheckReasons AS AfterCheckReasons, a.IsManual AS AfterIsManual, a.IsPaid AS AfterIsPaid
    FROM @days d
    JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId
    JOIN @snap b ON b.Phase = 'B' AND b.EmployeeId = d.EmployeeId AND b.WorkDate = d.WorkDate
    JOIN @snap a ON a.Phase = 'A' AND a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate
    WHERE d.Named = 1
       OR EXISTS (SELECT b.AttendanceId, b.[Status], b.FirstInUtc, b.LastOutUtc, b.WorkedMinutes, b.OvertimeMinutes, b.HeldMinutes, b.Anomalies, b.CheckReasons, b.IsManual
                  EXCEPT
                  SELECT a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes, a.HeldMinutes, a.Anomalies, a.CheckReasons, a.IsManual)
    ORDER BY d.WorkDate, e.FullName;
    SELECT Note FROM @notes ORDER BY Seq;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6e. HR takes a placement back (HR's or the rule's)
   The punch goes back to the day attendance.fn_AttributedWorkDate gives it without the placement (its own day, or the day
   before for a rostered night crossing midnight), read under the lock with the row taken away and put back at once,
   before anything is written. Refused, as a placement is, when either day - the one it counts on now and the one it
   would go back to - is of a branch the caller does not manage, entered by hand (a manual day's figures were made with or
   without this punch: taking it away would count it twice or nowhere) or paid; a refusal after the lock releases it
   first, still without XACT_ABORT (trap 51). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_TakeBack
    @CallerUserId INT,
    @EmployeeId   INT,
    @RawLogId     BIGINT,
    @DryRun       BIT = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    DECLARE @msg NVARCHAR(600), @T DATETIME2, @RawEmp INT, @Own DATE, @PW DATE, @PS VARCHAR(4), @PR VARCHAR(4), @Back DATE;
    SET @DryRun = ISNULL(@DryRun, 0);
    SELECT @T = PunchTimeUtc, @RawEmp = EmployeeId FROM attendance.RAW_DEVICE_LOG WHERE RawLogId = @RawLogId;
    IF @T IS NULL OR ISNULL(@RawEmp, -1) <> @EmployeeId
    BEGIN RAISERROR('This punch is not this person''s.', 16, 1); RETURN 1; END
    SET @Own = CAST(@T AS DATE);
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @Own) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    SELECT @PW = WorkDate, @PS = [Source], @PR = [Role] FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @EmployeeId AND PunchTimeUtc = @T;
    IF @PW IS NULL
    BEGIN RAISERROR('This punch has no placement to take back.', 16, 1); RETURN 1; END
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @PW) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    IF payroll.fn_IsPeriodPaid(@EmployeeId, @PW) = 1
    BEGIN
        SET @msg = CONCAT(FORMAT(@PW, 'ddd d MMM', 'en-US'), N' is paid: a punch cannot be taken off a paid day. Raise a payroll adjustment instead.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EmployeeId AND WorkDate = @PW AND IsManual = 1)
    BEGIN
        SET @msg = CONCAT(FORMAT(@PW, 'ddd d MMM', 'en-US'), N' was entered by hand. Give it back to the machine first.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END

    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    /* the day it would go back to */
    BEGIN TRAN;
    SAVE TRAN s131_back;
    DELETE FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @EmployeeId AND PunchTimeUtc = @T;
    SET @Back = attendance.fn_AttributedWorkDate(@EmployeeId, @T);
    ROLLBACK TRAN s131_back;
    COMMIT TRAN;
    SET @msg = CASE WHEN @Back = @PW THEN NULL
                    WHEN attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @Back) = 0
                        THEN N'You can only change the punches of the branches you manage.'
                    WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD WHERE EmployeeId = @EmployeeId AND WorkDate = @Back AND IsManual = 1)
                        THEN CONCAT(FORMAT(@Back, 'ddd d MMM', 'en-US'), N' was entered by hand. Give it back to the machine first.')
                    WHEN payroll.fn_IsPeriodPaid(@EmployeeId, @Back) = 1
                        THEN CONCAT(FORMAT(@Back, 'ddd d MMM', 'en-US'), N' is paid: a punch cannot be put back on a paid day. Raise a payroll adjustment instead.')
               END;
    IF @msg IS NOT NULL
    BEGIN
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END

    SET XACT_ABORT ON;
    DECLARE @RunId UNIQUEIDENTIFIER = NEWID();
    DECLARE @notes TABLE (Seq INT IDENTITY(1,1) PRIMARY KEY, Note NVARCHAR(400));
    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, Named BIT NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    DECLARE @snap TABLE (Phase CHAR(1) NOT NULL, EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, AttendanceId BIGINT NULL, [Status] VARCHAR(20) NULL,
                         FirstInUtc DATETIME2 NULL, LastOutUtc DATETIME2 NULL, WorkedMinutes INT NOT NULL, OvertimeMinutes INT NOT NULL,
                         HeldMinutes INT NOT NULL, Anomalies VARCHAR(200) NOT NULL, CheckReasons VARCHAR(60) NOT NULL, IsManual BIT NOT NULL,
                         IsPaid BIT NOT NULL, PRIMARY KEY (Phase, EmployeeId, WorkDate));
    BEGIN TRY
        BEGIN TRAN;
        SAVE TRAN s131_takeback;
        DECLARE @dd DATE = DATEADD(DAY, -2, @Own);
        WHILE @dd <= DATEADD(DAY, 3, @Own)
        BEGIN
            INSERT INTO @days (EmployeeId, WorkDate, Named)
            VALUES (@EmployeeId, @dd, CASE WHEN @dd BETWEEN DATEADD(DAY, -1, @Own) AND DATEADD(DAY, 1, @Own) THEN 1 ELSE 0 END);
            SET @dd = DATEADD(DAY, 1, @dd);
        END
        INSERT INTO @snap SELECT 'B', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;

        DELETE FROM attendance.PUNCH_PLACEMENT WHERE EmployeeId = @EmployeeId AND PunchTimeUtc = @T;
        INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole,
                                                    Reason, RunId, ByUserId)                          -- [Source]: HR's (the default)
        VALUES (@EmployeeId, @T, @RawLogId, 'Removed', @PW, NULL, @PR, NULL, N'Taken back.', @RunId, @CallerUserId);

        DECLARE @AF DATE = DATEADD(DAY, -2, @Own), @AT DATE = DATEADD(DAY, 1, @Own);
        EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @EmployeeId, @From = @AF, @To = @AT, @RunId = @RunId;
        DECLARE @RF DATE = DATEADD(DAY, -1, @Own), @RT DATE = DATEADD(DAY, 1, @Own);
        EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId, @EmployeeId = @EmployeeId, @From = @RF, @To = @RT;

        INSERT INTO @snap SELECT 'A', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;
        IF @DryRun = 1 ROLLBACK TRAN s131_takeback;
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';

    IF @PS = 'Auto'
        INSERT INTO @notes (Note) VALUES (N'The rule may place it again; choose Keep it on this day to stop it.');

    SELECT @DryRun AS DryRun, @RunId AS RunId, 0 AS FollowingApplied;
    SELECT CAST(NULL AS BIGINT) AS RawLogId, CAST(NULL AS DATETIME2) AS PunchTimeUtc, CAST(NULL AS DATE) AS WorkDate, CAST(NULL AS VARCHAR(4)) AS [Role],
           CAST(NULL AS BIT) AS IsFollowing WHERE 1 = 0;
    SELECT CAST(NULL AS BIGINT) AS RawLogId, CAST(NULL AS DATETIME2) AS PunchTimeUtc, CAST(NULL AS DATE) AS WorkDate WHERE 1 = 0;
    SELECT d.EmployeeId, e.FullName, d.WorkDate,
           b.AttendanceId AS BeforeAttendanceId, b.[Status] AS BeforeStatus, b.FirstInUtc AS BeforeFirstInUtc, b.LastOutUtc AS BeforeLastOutUtc,
           b.WorkedMinutes AS BeforeWorkedMinutes, b.OvertimeMinutes AS BeforeOvertimeMinutes, b.HeldMinutes AS BeforeHeldMinutes,
           b.Anomalies AS BeforeAnomalies, b.CheckReasons AS BeforeCheckReasons, b.IsManual AS BeforeIsManual, b.IsPaid AS BeforeIsPaid,
           a.AttendanceId AS AfterAttendanceId, a.[Status] AS AfterStatus, a.FirstInUtc AS AfterFirstInUtc, a.LastOutUtc AS AfterLastOutUtc,
           a.WorkedMinutes AS AfterWorkedMinutes, a.OvertimeMinutes AS AfterOvertimeMinutes, a.HeldMinutes AS AfterHeldMinutes,
           a.Anomalies AS AfterAnomalies, a.CheckReasons AS AfterCheckReasons, a.IsManual AS AfterIsManual, a.IsPaid AS AfterIsPaid
    FROM @days d
    JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId
    JOIN @snap b ON b.Phase = 'B' AND b.EmployeeId = d.EmployeeId AND b.WorkDate = d.WorkDate
    JOIN @snap a ON a.Phase = 'A' AND a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate
    WHERE d.Named = 1
       OR EXISTS (SELECT b.AttendanceId, b.[Status], b.FirstInUtc, b.LastOutUtc, b.WorkedMinutes, b.OvertimeMinutes, b.HeldMinutes, b.Anomalies, b.CheckReasons, b.IsManual
                  EXCEPT
                  SELECT a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes, a.HeldMinutes, a.Anomalies, a.CheckReasons, a.IsManual)
    ORDER BY d.WorkDate, e.FullName;
    SELECT Note FROM @notes ORDER BY Seq;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6f. a manual day given back to the machine */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_GiveBackDay
    @CallerUserId INT,
    @AttendanceId BIGINT,
    @Note         NVARCHAR(400) = NULL,
    @DryRun       BIT = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    DECLARE @msg NVARCHAR(600), @E INT, @D DATE, @Manual BIT;
    SET @DryRun = ISNULL(@DryRun, 0);
    SET @Note = NULLIF(LTRIM(RTRIM(@Note)), N'');
    SELECT @E = EmployeeId, @D = WorkDate, @Manual = IsManual FROM attendance.ATTENDANCE_RECORD WHERE AttendanceId = @AttendanceId;
    IF @E IS NULL
    BEGIN RAISERROR('Attendance record not found.', 16, 1); RETURN 1; END
    IF attendance.fn_PunchCallerMay(@CallerUserId, @E, @D) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    IF @Manual = 0
    BEGIN RAISERROR('This day was not entered by hand: the machine already reads its punches.', 16, 1); RETURN 1; END
    IF payroll.fn_IsPeriodPaid(@E, @D) = 1
    BEGIN
        SET @msg = CONCAT(FORMAT(@D, 'ddd d MMM', 'en-US'), N' is paid: it cannot be given back to the machine. Raise a payroll adjustment instead.');
        RAISERROR('%s', 16, 1, @msg); RETURN 1;
    END
    IF EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION c WHERE c.AttendanceId = @AttendanceId AND c.ApprovalStatus = 'Pending')
    BEGIN RAISERROR('A correction request for this day is waiting: decide it first.', 16, 1); RETURN 1; END

    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    SET XACT_ABORT ON;
    DECLARE @RunId UNIQUEIDENTIFIER = NEWID();
    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, Named BIT NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    DECLARE @snap TABLE (Phase CHAR(1) NOT NULL, EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, AttendanceId BIGINT NULL, [Status] VARCHAR(20) NULL,
                         FirstInUtc DATETIME2 NULL, LastOutUtc DATETIME2 NULL, WorkedMinutes INT NOT NULL, OvertimeMinutes INT NOT NULL,
                         HeldMinutes INT NOT NULL, Anomalies VARCHAR(200) NOT NULL, CheckReasons VARCHAR(60) NOT NULL, IsManual BIT NOT NULL,
                         IsPaid BIT NOT NULL, PRIMARY KEY (Phase, EmployeeId, WorkDate));
    BEGIN TRY
        BEGIN TRAN;
        SAVE TRAN s131_giveback;
        DECLARE @dd DATE = DATEADD(DAY, -2, @D);
        WHILE @dd <= DATEADD(DAY, 3, @D)
        BEGIN
            INSERT INTO @days (EmployeeId, WorkDate, Named)
            VALUES (@E, @dd, CASE WHEN @dd BETWEEN DATEADD(DAY, -1, @D) AND DATEADD(DAY, 1, @D) THEN 1 ELSE 0 END);
            SET @dd = DATEADD(DAY, 1, @dd);
        END
        INSERT INTO @snap SELECT 'B', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;

        EXEC attendance.usp_Attendance_GiveBackApply @AttendanceId = @AttendanceId, @Note = @Note, @ByUserId = @CallerUserId;
        DECLARE @AF DATE = DATEADD(DAY, -2, @D), @AT DATE = DATEADD(DAY, 1, @D);
        EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @E, @From = @AF, @To = @AT, @RunId = @RunId;
        DECLARE @RF DATE = DATEADD(DAY, -1, @D), @RT DATE = DATEADD(DAY, 2, @D);
        EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId, @EmployeeId = @E, @From = @RF, @To = @RT;

        INSERT INTO @snap SELECT 'A', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                 f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
        FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f;
        IF @DryRun = 1 ROLLBACK TRAN s131_giveback;
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';

    SELECT @DryRun AS DryRun, @RunId AS RunId, 0 AS FollowingApplied;
    SELECT CAST(NULL AS BIGINT) AS RawLogId, CAST(NULL AS DATETIME2) AS PunchTimeUtc, CAST(NULL AS DATE) AS WorkDate, CAST(NULL AS VARCHAR(4)) AS [Role],
           CAST(NULL AS BIT) AS IsFollowing WHERE 1 = 0;
    SELECT CAST(NULL AS BIGINT) AS RawLogId, CAST(NULL AS DATETIME2) AS PunchTimeUtc, CAST(NULL AS DATE) AS WorkDate WHERE 1 = 0;
    SELECT d.EmployeeId, e.FullName, d.WorkDate,
           b.AttendanceId AS BeforeAttendanceId, b.[Status] AS BeforeStatus, b.FirstInUtc AS BeforeFirstInUtc, b.LastOutUtc AS BeforeLastOutUtc,
           b.WorkedMinutes AS BeforeWorkedMinutes, b.OvertimeMinutes AS BeforeOvertimeMinutes, b.HeldMinutes AS BeforeHeldMinutes,
           b.Anomalies AS BeforeAnomalies, b.CheckReasons AS BeforeCheckReasons, b.IsManual AS BeforeIsManual, b.IsPaid AS BeforeIsPaid,
           a.AttendanceId AS AfterAttendanceId, a.[Status] AS AfterStatus, a.FirstInUtc AS AfterFirstInUtc, a.LastOutUtc AS AfterLastOutUtc,
           a.WorkedMinutes AS AfterWorkedMinutes, a.OvertimeMinutes AS AfterOvertimeMinutes, a.HeldMinutes AS AfterHeldMinutes,
           a.Anomalies AS AfterAnomalies, a.CheckReasons AS AfterCheckReasons, a.IsManual AS AfterIsManual, a.IsPaid AS AfterIsPaid
    FROM @days d
    JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId
    JOIN @snap b ON b.Phase = 'B' AND b.EmployeeId = d.EmployeeId AND b.WorkDate = d.WorkDate
    JOIN @snap a ON a.Phase = 'A' AND a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate
    WHERE d.Named = 1
       OR EXISTS (SELECT b.AttendanceId, b.[Status], b.FirstInUtc, b.LastOutUtc, b.WorkedMinutes, b.OvertimeMinutes, b.HeldMinutes, b.Anomalies, b.CheckReasons, b.IsManual
                  EXCEPT
                  SELECT a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes, a.HeldMinutes, a.Anomalies, a.CheckReasons, a.IsManual)
    ORDER BY d.WorkDate, e.FullName;
    SELECT CAST(NULL AS NVARCHAR(400)) AS Note WHERE 1 = 0;
    RETURN 0;
END;
GO
/* ---------------------------------------------------------------- 6g. the day drawer's Punches section */
/* Every punch from the day before to noon of the next day: the day it counts on, how it is read and why, its
   placement; the three days with their manual / paid / check state; the day's punch check. A caller who manages the
   person's branch on the day but not on the day before or after (a transfer) gets that day's row without its figures
   and none of the punches that are only that day's (neither dated nor counted on a day the caller may see). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_GetDay
    @EmployeeId   INT,
    @WorkDate     DATE,
    @CallerUserId INT = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @WorkDate IS NULL OR NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId)
    BEGIN RAISERROR('Employee not found.', 16, 1); RETURN 1; END
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @WorkDate) = 0
    BEGIN RAISERROR('You can only see the punches of the branches you manage.', 16, 1); RETURN 1; END

    SELECT e.EmployeeId, e.FullName, @WorkDate AS WorkDate,
           TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoFrom'))), N'') AS DATE) AS AutoFrom
    FROM hr.EMPLOYEE e WHERE e.EmployeeId = @EmployeeId;

    SELECT d.WorkDate, a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes,
           CAST(ISNULL(a.IsManual, 0) AS BIT) AS IsManual,
           CASE WHEN a.IsManual = 1 THEN COALESCE(c.AtUtc, a.ProcessedUtc) END AS ManualAtUtc,
           CASE WHEN a.IsManual = 1 THEN COALESCE(ce.FullName, cu.Username) END AS ManualBy,
           a.HrNote, CAST(CASE WHEN attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, d.WorkDate) = 1
                               THEN payroll.fn_IsPeriodPaid(@EmployeeId, d.WorkDate) ELSE 0 END AS BIT) AS IsPaid,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_CORRECTION x WHERE x.AttendanceId = a.AttendanceId AND x.ApprovalStatus = 'Pending')
                     THEN 1 ELSE 0 END AS BIT) AS PendingCorrection,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM attendance.ATTENDANCE_ANOMALY an WHERE an.AttendanceId = a.AttendanceId AND an.[Type] = 'PunchCheck'
                                    AND an.Decision IS NULL) THEN 1 ELSE 0 END AS BIT) AS HasOpenCheck,
           CASE WHEN a.AttendanceId IS NULL THEN 0 ELSE f.HeldMinutes END AS HeldMinutes
    FROM (VALUES (DATEADD(DAY, -1, @WorkDate)), (@WorkDate), (DATEADD(DAY, 1, @WorkDate))) d(WorkDate)
    LEFT JOIN attendance.ATTENDANCE_RECORD a ON a.EmployeeId = @EmployeeId AND a.WorkDate = d.WorkDate
                                              AND attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, d.WorkDate) = 1
    /* who entered the day by hand, when the database says it: the latest approved correction, or the latest anomaly
       decided by entering its time (Correct); an entry through Edit day records no author (ManualBy NULL, ManualAtUtc the
       time the day was last saved) */
    OUTER APPLY (SELECT TOP (1) m.AtUtc, m.ByUserId
                 FROM (SELECT x.ActedUtc AS AtUtc, x.ApprovedBy AS ByUserId FROM attendance.ATTENDANCE_CORRECTION x
                       WHERE x.AttendanceId = a.AttendanceId AND x.ApprovalStatus = 'Approved'
                       UNION ALL
                       SELECT an.DecidedAt, an.DecidedByUserId FROM attendance.ATTENDANCE_ANOMALY an
                       WHERE an.AttendanceId = a.AttendanceId AND an.Decision = 'Corrected' AND an.DecidedByUserId IS NOT NULL) m
                 WHERE m.AtUtc IS NOT NULL
                 ORDER BY m.AtUtc DESC) c
    LEFT JOIN security.[USER] cu ON cu.UserId = c.ByUserId
    OUTER APPLY (SELECT TOP (1) y.FullName FROM hr.EMPLOYEE y WHERE y.UserId = c.ByUserId AND y.IsDeleted = 0 ORDER BY y.EmployeeId) ce
    CROSS APPLY attendance.fn_PunchDayFigures(@EmployeeId, d.WorkDate) f
    ORDER BY d.WorkDate;

    /* how each punch is read: the kept punches of every day the window's punches can count on */
    DECLARE @roles TABLE (RawLogId BIGINT NOT NULL PRIMARY KEY, WorkDate DATE NOT NULL, EffType SMALLINT NOT NULL, Forced VARCHAR(5) NULL);
    INSERT INTO @roles (RawLogId, WorkDate, EffType, Forced)
    SELECT k.RawLogId, d.D, k.EffType, k.Forced
    FROM (VALUES (DATEADD(DAY, -2, @WorkDate)), (DATEADD(DAY, -1, @WorkDate)), (@WorkDate), (DATEADD(DAY, 1, @WorkDate))) d(D)
    CROSS APPLY attendance.fn_DayPunchRoles(@EmployeeId, d.D) k;

    SELECT r.RawLogId, r.PunchTimeUtc, r.PunchType, r.[Source], r.DeviceId, dv.[Name] AS DeviceName, dv.SerialNumber,
           attendance.fn_AttributedWorkDate(@EmployeeId, r.PunchTimeUtc) AS CountsOn,
           CAST(CASE ro.EffType WHEN 0 THEN 'IN' WHEN 1 THEN 'OUT' END AS VARCHAR(3)) AS ReadAs,
           CAST(CASE WHEN ro.RawLogId IS NULL THEN CASE WHEN pp.[Role] = 'SKIP' THEN 'SetAside' ELSE 'Repeat' END END AS VARCHAR(8)) AS NotCounted,
           CAST(CASE ro.Forced WHEN 'Place' THEN 'Placement' WHEN 'Key' THEN 'Key' WHEN 'Lone' THEN 'LonePunch' END AS VARCHAR(9)) AS ForcedBy,
           pp.[Source] AS PlacementSource, pp.WorkDate AS PlacementWorkDate, pp.[Role] AS PlacementRole,
           CAST(CASE WHEN pp.[Source] = 'Auto' AND CHARINDEX(':', pp.Reason) IN (2, 3)
                          AND LEFT(pp.Reason, CHARINDEX(':', pp.Reason) - 1) IN ('T1', 'T2', 'A', 'B', 'R')
                     THEN LEFT(pp.Reason, CHARINDEX(':', pp.Reason) - 1) END AS VARCHAR(2)) AS ReasonCode,
           pp.Reason, pp.CreatedByUserId AS ByUserId, COALESCE(pe.FullName, pu.Username) AS ByName, pp.CreatedUtc AS AtUtc
    FROM attendance.RAW_DEVICE_LOG r
    LEFT JOIN attendance.DEVICE dv ON dv.DeviceId = r.DeviceId
    LEFT JOIN attendance.PUNCH_PLACEMENT pp ON pp.EmployeeId = r.EmployeeId AND pp.PunchTimeUtc = r.PunchTimeUtc
    LEFT JOIN @roles ro ON ro.RawLogId = r.RawLogId
    LEFT JOIN security.[USER] pu ON pu.UserId = pp.CreatedByUserId
    OUTER APPLY (SELECT TOP (1) y.FullName FROM hr.EMPLOYEE y WHERE y.UserId = pp.CreatedByUserId AND y.IsDeleted = 0 ORDER BY y.EmployeeId) pe
    WHERE r.EmployeeId = @EmployeeId
      AND r.PunchTimeUtc >= CAST(DATEADD(DAY, -1, @WorkDate) AS DATETIME2)
      AND r.PunchTimeUtc <  DATEADD(HOUR, 12, CAST(DATEADD(DAY, 1, @WorkDate) AS DATETIME2))
      AND (attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, CAST(r.PunchTimeUtc AS DATE)) = 1
           OR attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, attendance.fn_AttributedWorkDate(@EmployeeId, r.PunchTimeUtc)) = 1)
    ORDER BY r.PunchTimeUtc, r.RawLogId;

    SELECT c.AnomalyId, c.AttendanceId, c.EmployeeId, c.FullName, c.WorkDate, c.BranchId, c.BranchName, c.Reasons, c.HeldMinutes, c.Decision,
           c.DecidedBy, c.DecidedAt, c.Note, c.PairInUtc, c.PairOutUtc, c.PairMinutes, c.ShiftMinutes, c.ShiftName, c.ShiftStartUtc, c.ShiftEndUtc,
           c.SuggestRawLogId, c.SuggestPunchUtc, c.SuggestWorkDate, c.DayBeforeWhy, c.DayBeforeInUtc
    FROM attendance.fn_PunchCheckRows(@WorkDate, @WorkDate) c
    WHERE c.EmployeeId = @EmployeeId;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6h. the placement log of a person */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_GetLog
    @CallerUserId INT = NULL,
    @EmployeeId   INT,
    @From         DATE,
    @To           DATE
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @From IS NULL OR @To IS NULL OR @To < @From
    BEGIN RAISERROR('Choose the first and the last day of the period (the last on or after the first).', 16, 1); RETURN 1; END
    IF attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, @To) = 0
    BEGIN RAISERROR('You can only see the punches of the branches you manage.', 16, 1); RETURN 1; END
    /* a punch of a day the caller may not see (before a transfer) is left out */
    SELECT l.LogId, l.EmployeeId, l.PunchTimeUtc, l.RawLogId, l.[Action], l.OldWorkDate, l.NewWorkDate, l.OldRole, l.NewRole, l.[Source], l.Reason,
           l.ByUserId, COALESCE(ue.FullName, u.Username) AS ByName, l.AtUtc
    FROM attendance.PUNCH_PLACEMENT_LOG l
    LEFT JOIN security.[USER] u ON u.UserId = l.ByUserId
    OUTER APPLY (SELECT TOP (1) y.FullName FROM hr.EMPLOYEE y WHERE y.UserId = l.ByUserId AND y.IsDeleted = 0 ORDER BY y.EmployeeId) ue
    WHERE l.EmployeeId = @EmployeeId
      AND l.PunchTimeUtc >= CAST(@From AS DATETIME2) AND l.PunchTimeUtc < DATEADD(HOUR, 12, CAST(DATEADD(DAY, 1, @To) AS DATETIME2))
      AND attendance.fn_PunchCallerMay(@CallerUserId, @EmployeeId, CAST(l.PunchTimeUtc AS DATE)) = 1
    ORDER BY l.AtUtc DESC, l.LogId DESC;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6i. the punch checks of a period (decided or not) */
CREATE OR ALTER PROCEDURE attendance.usp_PunchCheck_GetList
    @CallerUserId INT = NULL,
    @From         DATE,
    @To           DATE,
    @BranchId     INT = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @From IS NULL OR @To IS NULL OR @To < @From
    BEGIN RAISERROR('Choose the first and the last day of the period (the last on or after the first).', 16, 1); RETURN 1; END
    SELECT c.AnomalyId, c.AttendanceId, c.EmployeeId, c.FullName, c.WorkDate, c.BranchId, c.BranchName, c.Reasons, c.HeldMinutes, c.Decision,
           c.DecidedBy, c.DecidedAt, c.Note, c.PairInUtc, c.PairOutUtc, c.PairMinutes, c.ShiftMinutes, c.ShiftName, c.ShiftStartUtc, c.ShiftEndUtc,
           c.SuggestRawLogId, c.SuggestPunchUtc, c.SuggestWorkDate, c.DayBeforeWhy, c.DayBeforeInUtc
    FROM attendance.fn_PunchCheckRows(@From, @To) c
    WHERE (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND attendance.fn_PunchCallerMay(@CallerUserId, c.EmployeeId, c.WorkDate) = 1
    ORDER BY c.WorkDate, c.FullName, c.AnomalyId;
    RETURN 0;
END;
GO
/* ---------------------------------------------------------------- 6j. the rule over a span: the month's dry run, and the run
   after a roster rebuild, a month's re-derive or a terminal key change. Every person in scope with punches or records in
   the span: the rule, then every day From .. To+1 re-derived. One person at a time, each in its own transaction under
   the processor's application lock, taken again for each person: the hourly processing and the readers of the records
   wait for one person at most, never for the whole month (a real run keeps each person's work as it goes - running it
   again gives the same). The rule looks at From's first punch as the possible out of the day before, so that day is
   re-derived too, with every day the run moved a punch on (and its neighbours), as every other caller of the rule does.
   A dry run with PunchAutoFrom empty (or later than @From) runs as if it were @From, for each person's own transaction
   only, and rolls each person back as soon as their figures are read. "Moves" lists the placements the run makes or
   changes, and the ones it takes away (the punch back on the day it counts on without them), not the ones that would
   stay as they are. */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_AutoRange
    @From         DATE,
    @To           DATE,
    @EmployeeId   INT  = NULL,
    @BranchId     INT  = NULL,
    @DeviceId     INT  = NULL,
    @DryRun       BIT  = 0,
    @CallerUserId INT  = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @From IS NULL OR @To IS NULL OR @To < @From
    BEGIN RAISERROR('Choose the first and the last day of the period (the last on or after the first).', 16, 1); RETURN 1; END
    SET @DryRun = ISNULL(@DryRun, 0);
    DECLARE @Setting DATE = TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoFrom'))), N'') AS DATE);
    DECLARE @Assumed DATE = CASE WHEN @DryRun = 1 AND (@Setting IS NULL OR @Setting > @From) THEN @From ELSE @Setting END;
    DECLARE @F2 DATETIME2 = CAST(DATEADD(DAY, -1, @From) AS DATETIME2), @T2 DATETIME2 = CAST(DATEADD(DAY, 2, @To) AS DATETIME2);

    DECLARE @people TABLE (EmployeeId INT NOT NULL PRIMARY KEY);
    INSERT INTO @people (EmployeeId)
    SELECT e.EmployeeId FROM hr.EMPLOYEE e
    WHERE e.IsDeleted = 0 AND e.IsExempt = 0
      AND (@EmployeeId IS NULL OR e.EmployeeId = @EmployeeId)
      AND (@BranchId IS NULL OR hr.fn_EmployeeBranchOn(e.EmployeeId, @From) = @BranchId OR hr.fn_EmployeeBranchOn(e.EmployeeId, @To) = @BranchId)
      AND (@DeviceId IS NULL OR EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r WHERE r.EmployeeId = e.EmployeeId AND r.DeviceId = @DeviceId
                                          AND r.PunchTimeUtc >= @F2 AND r.PunchTimeUtc < @T2))
      AND (EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r WHERE r.EmployeeId = e.EmployeeId AND r.PunchTimeUtc >= @F2 AND r.PunchTimeUtc < @T2)
           OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = e.EmployeeId AND a.WorkDate BETWEEN @From AND DATEADD(DAY, 1, @To)))
      AND attendance.fn_PunchCallerMay(@CallerUserId, e.EmployeeId, @From) = 1;

    /* the processor busy now: refused before anything is done */
    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    SET XACT_ABORT ON;
    DECLARE @RunId UNIQUEIDENTIFIER = NEWID(), @e INT, @AF DATE = DATEADD(DAY, -1, @From), @RT DATE = DATEADD(DAY, 1, @To), @tran NVARCHAR(40);
    DECLARE @before TABLE (EmployeeId INT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, WorkDate DATE NULL, PRIMARY KEY (EmployeeId, PunchTimeUtc));
    DECLARE @prior TABLE (EmployeeId INT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, WorkDate DATE NOT NULL, [Role] VARCHAR(4) NULL,
                          RawLogId BIGINT NULL, PRIMARY KEY (EmployeeId, PunchTimeUtc));
    DECLARE @moves TABLE (EmployeeId INT, RawLogId BIGINT, PunchTimeUtc DATETIME2, ToWorkDate DATE, [Role] VARCHAR(4), Reason NVARCHAR(400));
    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    DECLARE @snap TABLE (Phase CHAR(1) NOT NULL, EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, AttendanceId BIGINT NULL, [Status] VARCHAR(20) NULL,
                         FirstInUtc DATETIME2 NULL, LastOutUtc DATETIME2 NULL, WorkedMinutes INT NOT NULL, OvertimeMinutes INT NOT NULL,
                         HeldMinutes INT NOT NULL, Anomalies VARCHAR(200) NOT NULL, CheckReasons VARCHAR(60) NOT NULL, IsManual BIT NOT NULL,
                         IsPaid BIT NOT NULL, PRIMARY KEY (Phase, EmployeeId, WorkDate));
    INSERT INTO @days (EmployeeId, WorkDate)
    SELECT p.EmployeeId, DATEADD(DAY, n.n, @AF)
    FROM @people p
    CROSS JOIN (SELECT TOP (DATEDIFF(DAY, @AF, @To) + 2) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n FROM sys.all_objects) n;
    BEGIN TRY
        DECLARE p_cur CURSOR LOCAL STATIC FOR SELECT EmployeeId FROM @people ORDER BY EmployeeId;
        OPEN p_cur; FETCH NEXT FROM p_cur INTO @e;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF @lock IS NULL
            BEGIN
                EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                                           @LockOwner = 'Session', @LockTimeout = 15000;
                IF @lock < 0 RAISERROR('Attendance is being processed; try again in a moment.', 16, 1);
            END
            BEGIN TRAN;
            SAVE TRAN s131_autorange;
            IF @DryRun = 1 AND @Assumed IS NOT NULL AND (@Setting IS NULL OR @Assumed <> @Setting)
            BEGIN
                SET @tran = CAST(CURRENT_TRANSACTION_ID() AS NVARCHAR(40));
                EXEC sys.sp_set_session_context @key = N'mokaco.s131.tran', @value = @tran;
                EXEC sys.sp_set_session_context @key = N'mokaco.s131.from', @value = @Assumed;
            END
            INSERT INTO @before (EmployeeId, PunchTimeUtc, WorkDate)
            SELECT r.EmployeeId, r.PunchTimeUtc, MIN(attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc))
            FROM attendance.RAW_DEVICE_LOG r
            WHERE r.EmployeeId = @e AND r.PunchTimeUtc >= CAST(@From AS DATETIME2) AND r.PunchTimeUtc < @T2
            GROUP BY r.EmployeeId, r.PunchTimeUtc;
            INSERT INTO @prior (EmployeeId, PunchTimeUtc, WorkDate, [Role], RawLogId)
            SELECT pp.EmployeeId, pp.PunchTimeUtc, pp.WorkDate, pp.[Role], pp.RawLogId
            FROM attendance.PUNCH_PLACEMENT pp
            WHERE pp.EmployeeId = @e AND pp.[Source] = 'Auto' AND pp.PunchTimeUtc >= CAST(@From AS DATETIME2) AND pp.PunchTimeUtc < @T2;
            INSERT INTO @snap SELECT 'B', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                     f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
            FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f
            WHERE d.EmployeeId = @e;

            EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @e, @From = @AF, @To = @To, @RunId = @RunId;
            /* the day before From .. To+1, and every day this person's punches moved on and its neighbours */
            EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId, @EmployeeId = @e, @From = @AF, @To = @RT;

            /* the placements made or changed (a row the run left exactly as it was is no move), and the ones taken away:
               the punch back on the day it counts on without them (no code, no role) */
            INSERT INTO @moves (EmployeeId, RawLogId, PunchTimeUtc, ToWorkDate, [Role], Reason)
            SELECT pp.EmployeeId, pp.RawLogId, pp.PunchTimeUtc, pp.WorkDate, pp.[Role], pp.Reason
            FROM attendance.PUNCH_PLACEMENT pp
            WHERE pp.EmployeeId = @e AND pp.[Source] = 'Auto' AND pp.PunchTimeUtc >= CAST(@From AS DATETIME2) AND pp.PunchTimeUtc < @T2
              AND NOT EXISTS (SELECT 1 FROM @prior o WHERE o.EmployeeId = pp.EmployeeId AND o.PunchTimeUtc = pp.PunchTimeUtc
                                AND o.WorkDate = pp.WorkDate AND ISNULL(o.[Role], '') = ISNULL(pp.[Role], ''));
            INSERT INTO @moves (EmployeeId, RawLogId, PunchTimeUtc, ToWorkDate, [Role], Reason)
            SELECT o.EmployeeId, o.RawLogId, o.PunchTimeUtc, attendance.fn_AttributedWorkDate(o.EmployeeId, o.PunchTimeUtc), NULL,
                   N'The rule no longer places it.'
            FROM @prior o
            WHERE o.EmployeeId = @e
              AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT pp WHERE pp.EmployeeId = o.EmployeeId AND pp.PunchTimeUtc = o.PunchTimeUtc
                                AND pp.[Source] = 'Auto');
            INSERT INTO @snap SELECT 'A', d.EmployeeId, d.WorkDate, f.AttendanceId, f.[Status], f.FirstInUtc, f.LastOutUtc, f.WorkedMinutes, f.OvertimeMinutes,
                                     f.HeldMinutes, f.Anomalies, f.CheckReasons, f.IsManual, f.IsPaid
            FROM @days d CROSS APPLY attendance.fn_PunchDayFigures(d.EmployeeId, d.WorkDate) f
            WHERE d.EmployeeId = @e;

            EXEC sys.sp_set_session_context @key = N'mokaco.s131.tran', @value = NULL;
            EXEC sys.sp_set_session_context @key = N'mokaco.s131.from', @value = NULL;
            IF @DryRun = 1 ROLLBACK TRAN s131_autorange;
            COMMIT TRAN;
            EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
            SET @lock = NULL;
            FETCH NEXT FROM p_cur INTO @e;
        END
        CLOSE p_cur; DEALLOCATE p_cur;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sys.sp_set_session_context @key = N'mokaco.s131.tran', @value = NULL;
        EXEC sys.sp_set_session_context @key = N'mokaco.s131.from', @value = NULL;
        IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';

    DECLARE @changed TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    INSERT INTO @changed (EmployeeId, WorkDate)
    SELECT d.EmployeeId, d.WorkDate
    FROM @days d
    JOIN @snap b ON b.Phase = 'B' AND b.EmployeeId = d.EmployeeId AND b.WorkDate = d.WorkDate
    JOIN @snap a ON a.Phase = 'A' AND a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate
    WHERE a.CheckReasons <> ''
       OR EXISTS (SELECT b.AttendanceId, b.[Status], b.FirstInUtc, b.LastOutUtc, b.WorkedMinutes, b.OvertimeMinutes, b.HeldMinutes, b.Anomalies, b.CheckReasons, b.IsManual
                  EXCEPT
                  SELECT a.AttendanceId, a.[Status], a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.OvertimeMinutes, a.HeldMinutes, a.Anomalies, a.CheckReasons, a.IsManual);

    SELECT @From AS [From], @To AS [To], @BranchId AS BranchId, @Setting AS AutoFrom, @Assumed AS AssumedFrom,
           (SELECT COUNT(*) FROM @people) AS People, (SELECT COUNT(*) FROM @moves) AS Moves, (SELECT COUNT(*) FROM @changed) AS DaysChanged, @DryRun AS DryRun;
    SELECT m.EmployeeId, e.FullName, b.[Name] AS BranchName, m.RawLogId, m.PunchTimeUtc, bf.WorkDate AS FromWorkDate, m.ToWorkDate, m.[Role],
           CAST(CASE WHEN CHARINDEX(':', m.Reason) IN (2, 3) AND LEFT(m.Reason, CHARINDEX(':', m.Reason) - 1) IN ('T1', 'T2', 'A', 'B', 'R')
                     THEN LEFT(m.Reason, CHARINDEX(':', m.Reason) - 1) END AS VARCHAR(2)) AS ReasonCode,
           m.Reason
    FROM @moves m
    JOIN hr.EMPLOYEE e ON e.EmployeeId = m.EmployeeId
    LEFT JOIN hr.BRANCH b ON b.BranchId = hr.fn_EmployeeBranchOn(m.EmployeeId, m.ToWorkDate)
    LEFT JOIN @before bf ON bf.EmployeeId = m.EmployeeId AND bf.PunchTimeUtc = m.PunchTimeUtc
    ORDER BY m.PunchTimeUtc, e.FullName;
    SELECT d.EmployeeId, e.FullName, d.WorkDate,
           b.AttendanceId AS BeforeAttendanceId, b.[Status] AS BeforeStatus, b.FirstInUtc AS BeforeFirstInUtc, b.LastOutUtc AS BeforeLastOutUtc,
           b.WorkedMinutes AS BeforeWorkedMinutes, b.OvertimeMinutes AS BeforeOvertimeMinutes, b.HeldMinutes AS BeforeHeldMinutes,
           b.Anomalies AS BeforeAnomalies, b.CheckReasons AS BeforeCheckReasons, b.IsManual AS BeforeIsManual, b.IsPaid AS BeforeIsPaid,
           a.AttendanceId AS AfterAttendanceId, a.[Status] AS AfterStatus, a.FirstInUtc AS AfterFirstInUtc, a.LastOutUtc AS AfterLastOutUtc,
           a.WorkedMinutes AS AfterWorkedMinutes, a.OvertimeMinutes AS AfterOvertimeMinutes, a.HeldMinutes AS AfterHeldMinutes,
           a.Anomalies AS AfterAnomalies, a.CheckReasons AS AfterCheckReasons, a.IsManual AS AfterIsManual, a.IsPaid AS AfterIsPaid
    FROM @changed d
    JOIN hr.EMPLOYEE e ON e.EmployeeId = d.EmployeeId
    JOIN @snap b ON b.Phase = 'B' AND b.EmployeeId = d.EmployeeId AND b.WorkDate = d.WorkDate
    JOIN @snap a ON a.Phase = 'A' AND a.EmployeeId = d.EmployeeId AND a.WorkDate = d.WorkDate
    ORDER BY d.WorkDate, e.FullName;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6k. switching off: the automatic placements removed */
/* Empty PunchAutoFrom first. Removes the rule's rows whose punch is dated From .. To+1 (every one when no span is given)
   and re-derives every day of the span for everybody with a punch in it: the days the rule moved punches on, the checks
   and the trusted keys' readings all go back to the old reading. HR's own placements stay, and so does a rule's row
   whose day or whose punch's own day is paid or entered by hand (trap 43: its figures were made with it; KeptRows
   counts them - take one back from the day drawer once its day is open). The processor's lock is taken again for each
   person's days, as in usp_PunchPlacement_AutoRange (the API runs this in the background when PunchAutoFrom is
   emptied or moved later). */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_RemoveAuto
    @From       DATE = NULL,
    @To         DATE = NULL,
    @EmployeeId INT  = NULL,
    @Quiet      BIT  = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @From IS NULL
        SELECT @From = MIN(x.D) FROM (SELECT DATEADD(DAY, -1, CAST(MIN(PunchTimeUtc) AS DATE)) AS D FROM attendance.PUNCH_PLACEMENT
                                      WHERE [Source] = 'Auto' AND (@EmployeeId IS NULL OR EmployeeId = @EmployeeId)
                                      UNION ALL
                                      SELECT MIN(WorkDate) FROM attendance.ATTENDANCE_ANOMALY
                                      WHERE [Type] = 'PunchCheck' AND (@EmployeeId IS NULL OR EmployeeId = @EmployeeId)) x;
    IF @To IS NULL
        SELECT @To = MAX(x.D) FROM (SELECT CAST(MAX(PunchTimeUtc) AS DATE) AS D FROM attendance.PUNCH_PLACEMENT
                                    WHERE [Source] = 'Auto' AND (@EmployeeId IS NULL OR EmployeeId = @EmployeeId)
                                    UNION ALL
                                    SELECT MAX(WorkDate) FROM attendance.ATTENDANCE_ANOMALY
                                    WHERE [Type] = 'PunchCheck' AND (@EmployeeId IS NULL OR EmployeeId = @EmployeeId)) x;
    IF @From IS NULL OR @To IS NULL OR @To < @From
    BEGIN
        IF ISNULL(@Quiet, 0) = 0 SELECT 0 AS RemovedRows, 0 AS DaysRederived, 0 AS KeptRows;
        RETURN 0;
    END

    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    SET XACT_ABORT ON;
    DECLARE @RunId UNIQUEIDENTIFIER = NEWID(), @Removed INT = 0, @Kept INT = 0, @Days INT = 0, @e INT, @RT DATE = DATEADD(DAY, 1, @To);
    DECLARE @people TABLE (EmployeeId INT NOT NULL PRIMARY KEY);
    DECLARE @gone TABLE (EmployeeId INT NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, Frozen BIT NOT NULL, PRIMARY KEY (EmployeeId, PunchTimeUtc));
    BEGIN TRY
        INSERT INTO @people (EmployeeId)
        SELECT DISTINCT r.EmployeeId FROM attendance.RAW_DEVICE_LOG r
        WHERE r.EmployeeId IS NOT NULL AND (@EmployeeId IS NULL OR r.EmployeeId = @EmployeeId)
          AND r.PunchTimeUtc >= CAST(@From AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @To) AS DATETIME2);
        BEGIN TRAN;
        INSERT INTO @gone (EmployeeId, PunchTimeUtc, Frozen)
        SELECT pp.EmployeeId, pp.PunchTimeUtc,
               CASE WHEN payroll.fn_IsPeriodPaid(pp.EmployeeId, pp.WorkDate) = 1
                      OR payroll.fn_IsPeriodPaid(pp.EmployeeId, CAST(pp.PunchTimeUtc AS DATE)) = 1
                      OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                                 WHERE a.EmployeeId = pp.EmployeeId AND a.IsManual = 1 AND a.WorkDate IN (pp.WorkDate, CAST(pp.PunchTimeUtc AS DATE)))
                    THEN 1 ELSE 0 END
        FROM attendance.PUNCH_PLACEMENT pp WITH (UPDLOCK, HOLDLOCK)
        WHERE pp.[Source] = 'Auto' AND (@EmployeeId IS NULL OR pp.EmployeeId = @EmployeeId)
          AND pp.PunchTimeUtc >= CAST(@From AS DATETIME2) AND pp.PunchTimeUtc < CAST(DATEADD(DAY, 2, @To) AS DATETIME2);
        INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole,
                                                    [Source], Reason, RunId, ByUserId)
        SELECT pp.EmployeeId, pp.PunchTimeUtc, pp.RawLogId, 'Removed', pp.WorkDate, NULL, pp.[Role], NULL, 'Auto',
               N'The automatic rule was switched off.', @RunId, NULL
        FROM attendance.PUNCH_PLACEMENT pp
        JOIN @gone g ON g.EmployeeId = pp.EmployeeId AND g.PunchTimeUtc = pp.PunchTimeUtc AND g.Frozen = 0;
        DELETE pp FROM attendance.PUNCH_PLACEMENT pp
        JOIN @gone g ON g.EmployeeId = pp.EmployeeId AND g.PunchTimeUtc = pp.PunchTimeUtc AND g.Frozen = 0;
        SET @Removed = @@ROWCOUNT;
        SET @Kept = (SELECT COUNT(*) FROM @gone WHERE Frozen = 1);
        COMMIT TRAN;
        DECLARE p_cur CURSOR LOCAL STATIC FOR SELECT EmployeeId FROM @people ORDER BY EmployeeId;
        OPEN p_cur; FETCH NEXT FROM p_cur INTO @e;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF @lock IS NULL
            BEGIN
                EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                                           @LockOwner = 'Session', @LockTimeout = 15000;
                IF @lock < 0 RAISERROR('Attendance is being processed; try again in a moment.', 16, 1);
            END
            EXEC attendance.usp_PunchPlacement_RederiveDays @EmployeeId = @e, @From = @From, @To = @RT;
            SET @Days += DATEDIFF(DAY, @From, @RT) + 1;
            EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
            SET @lock = NULL;
            FETCH NEXT FROM p_cur INTO @e;
        END
        CLOSE p_cur; DEALLOCATE p_cur;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
    IF ISNULL(@Quiet, 0) = 0 SELECT @Removed AS RemovedRows, @Days AS DaysRederived, @Kept AS KeptRows;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6l. the nightly sweep: placements whose punch is gone */
CREATE OR ALTER PROCEDURE attendance.usp_PunchPlacement_Sweep
    @Quiet BIT = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @n INT;
    BEGIN TRAN;
    INSERT INTO attendance.PUNCH_PLACEMENT_LOG (EmployeeId, PunchTimeUtc, RawLogId, [Action], OldWorkDate, NewWorkDate, OldRole, NewRole,
                                                [Source], Reason, RunId, ByUserId)
    SELECT pp.EmployeeId, pp.PunchTimeUtc, pp.RawLogId, 'Removed', pp.WorkDate, NULL, pp.[Role], NULL, pp.[Source],
           N'The punch no longer exists.', NULL, NULL
    FROM attendance.PUNCH_PLACEMENT pp
    WHERE NOT EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r WHERE r.EmployeeId = pp.EmployeeId AND r.PunchTimeUtc = pp.PunchTimeUtc);
    DELETE pp FROM attendance.PUNCH_PLACEMENT pp
    WHERE NOT EXISTS (SELECT 1 FROM attendance.RAW_DEVICE_LOG r WHERE r.EmployeeId = pp.EmployeeId AND r.PunchTimeUtc = pp.PunchTimeUtc);
    SET @n = @@ROWCOUNT;
    COMMIT TRAN;
    IF ISNULL(@Quiet, 0) = 0 SELECT @n AS RemovedRows;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6m. terminal keys */
CREATE OR ALTER PROCEDURE attendance.usp_DevicePunchKeys_Get
    @DeviceId INT = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SELECT dv.DeviceId, dv.SerialNumber, dv.[Name] AS DeviceName, dv.BranchId, ISNULL(k.KeyUse, 'Auto') AS KeyUse,
           k.CleanDays, k.OutOnLastPct, k.OutOnFirstPct, k.Trusted, attendance.fn_DeviceOutKeyTrusted(dv.DeviceId) AS Followed,
           k.MeasuredUtc, COALESCE(se.FullName, su.Username) AS SetBy, k.SetUtc
    FROM attendance.DEVICE dv
    LEFT JOIN attendance.DEVICE_PUNCH_KEYS k ON k.DeviceId = dv.DeviceId
    LEFT JOIN security.[USER] su ON su.UserId = k.SetByUserId
    OUTER APPLY (SELECT TOP (1) y.FullName FROM hr.EMPLOYEE y WHERE y.UserId = k.SetByUserId AND y.IsDeleted = 0 ORDER BY y.EmployeeId) se
    WHERE @DeviceId IS NULL OR dv.DeviceId = @DeviceId
    ORDER BY dv.DeviceId;
    RETURN 0;
END;
GO

/* Clean days: over the last KeyWindowDays (today left out), a person's work date with exactly two kept punches on the
   same terminal, 4 to 14 hours apart. OutOnLast = the share of second punches carrying key 1, 2 or 5; OutOnFirst = the
   same for first punches (a clock-switched terminal marks evening arrivals as check-out). Trusted = KeyCleanDays or
   more, OutOnLast >= KeyOutOnLastMin, OutOnFirst <= KeyOutOnFirstMax. A terminal that always sends 0 is never trusted.
   KeyUse (the owner's Trust / Ignore) is kept. */
CREATE OR ALTER PROCEDURE attendance.usp_DevicePunchKeys_Measure
    @DeviceId INT = NULL,
    @Quiet    BIT = 0
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Window INT, @Clean INT, @MinLast DECIMAL(5,2), @MaxFirst DECIMAL(5,2);
    SELECT @Window = KeyWindowDays, @Clean = KeyCleanDays, @MinLast = KeyOutOnLastMin, @MaxFirst = KeyOutOnFirstMax FROM attendance.fn_PunchConst();
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    DECLARE @Since DATE = DATEADD(DAY, -@Window, @Today);
    DECLARE @DebounceSec INT = 60 * ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchDebounceMinutes') AS INT), 0);

    DECLARE @p TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, PunchTimeUtc DATETIME2 NOT NULL, RawLogId BIGINT NOT NULL,
                      PunchType SMALLINT NULL, DeviceId INT NULL, PRIMARY KEY (EmployeeId, WorkDate, PunchTimeUtc, RawLogId));
    INSERT INTO @p (EmployeeId, WorkDate, PunchTimeUtc, RawLogId, PunchType, DeviceId)
    SELECT r.EmployeeId, attendance.fn_AttributedWorkDate(r.EmployeeId, r.PunchTimeUtc), r.PunchTimeUtc, r.RawLogId, r.PunchType, r.DeviceId
    FROM attendance.RAW_DEVICE_LOG r
    WHERE r.EmployeeId IS NOT NULL AND r.PunchTimeUtc >= CAST(@Since AS DATETIME2) AND r.PunchTimeUtc < CAST(@Today AS DATETIME2)
      AND NOT EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT s WHERE s.EmployeeId = r.EmployeeId AND s.PunchTimeUtc = r.PunchTimeUtc AND s.[Role] = 'SKIP');

    DECLARE @m TABLE (DeviceId INT NOT NULL PRIMARY KEY, CleanDays INT NOT NULL, OutOnLast DECIMAL(5,2) NULL, OutOnFirst DECIMAL(5,2) NULL);
    WITH k AS (
        SELECT p.*, LAG(p.PunchTimeUtc) OVER (PARTITION BY p.EmployeeId, p.WorkDate ORDER BY p.PunchTimeUtc, p.RawLogId) AS Prev
        FROM @p p
    ), kept AS (
        SELECT k.*, ROW_NUMBER() OVER (PARTITION BY k.EmployeeId, k.WorkDate ORDER BY k.PunchTimeUtc, k.RawLogId) AS Seq,
               COUNT(*) OVER (PARTITION BY k.EmployeeId, k.WorkDate) AS N
        FROM k WHERE k.Prev IS NULL OR DATEDIFF(SECOND, k.Prev, k.PunchTimeUtc) > @DebounceSec
    ), clean AS (
        SELECT f.DeviceId, f.PunchType AS FirstKey, l.PunchType AS LastKey
        FROM kept f
        JOIN kept l ON l.EmployeeId = f.EmployeeId AND l.WorkDate = f.WorkDate AND l.Seq = 2
        WHERE f.Seq = 1 AND f.N = 2 AND f.DeviceId = l.DeviceId
          AND DATEDIFF(MINUTE, f.PunchTimeUtc, l.PunchTimeUtc) BETWEEN 240 AND 840
    )
    INSERT INTO @m (DeviceId, CleanDays, OutOnLast, OutOnFirst)
    SELECT c.DeviceId, COUNT(*),
           CAST(100.0 * SUM(CASE WHEN c.LastKey IN (1, 2, 5) THEN 1 ELSE 0 END) / COUNT(*) AS DECIMAL(5,2)),
           CAST(100.0 * SUM(CASE WHEN c.FirstKey IN (1, 2, 5) THEN 1 ELSE 0 END) / COUNT(*) AS DECIMAL(5,2))
    FROM clean c WHERE c.DeviceId IS NOT NULL
    GROUP BY c.DeviceId;

    BEGIN TRAN;
    UPDATE k SET CleanDays = ISNULL(m.CleanDays, 0), OutOnLastPct = m.OutOnLast, OutOnFirstPct = m.OutOnFirst,
                 Trusted = CASE WHEN ISNULL(m.CleanDays, 0) >= @Clean AND m.OutOnLast >= @MinLast AND m.OutOnFirst <= @MaxFirst THEN 1 ELSE 0 END,
                 MeasuredUtc = SYSUTCDATETIME()
    FROM attendance.DEVICE_PUNCH_KEYS k
    LEFT JOIN @m m ON m.DeviceId = k.DeviceId
    WHERE @DeviceId IS NULL OR k.DeviceId = @DeviceId;
    INSERT INTO attendance.DEVICE_PUNCH_KEYS (DeviceId, KeyUse, CleanDays, OutOnLastPct, OutOnFirstPct, Trusted, MeasuredUtc)
    SELECT dv.DeviceId, 'Auto', ISNULL(m.CleanDays, 0), m.OutOnLast, m.OutOnFirst,
           CASE WHEN ISNULL(m.CleanDays, 0) >= @Clean AND m.OutOnLast >= @MinLast AND m.OutOnFirst <= @MaxFirst THEN 1 ELSE 0 END, SYSUTCDATETIME()
    FROM attendance.DEVICE dv
    LEFT JOIN @m m ON m.DeviceId = dv.DeviceId
    WHERE (@DeviceId IS NULL OR dv.DeviceId = @DeviceId)
      AND NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS k WHERE k.DeviceId = dv.DeviceId);
    COMMIT TRAN;
    IF ISNULL(@Quiet, 0) = 0 EXEC attendance.usp_DevicePunchKeys_Get @DeviceId = @DeviceId;
    RETURN 0;
END;
GO

CREATE OR ALTER PROCEDURE attendance.usp_DevicePunchKeys_Set
    @CallerUserId INT,
    @DeviceId     INT,
    @KeyUse       VARCHAR(6)
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @KeyUse IS NULL OR @KeyUse NOT IN ('Auto', 'Trust', 'Ignore')
    BEGIN RAISERROR('Key use must be Auto, Trust or Ignore.', 16, 1); RETURN 1; END
    IF NOT EXISTS (SELECT 1 FROM attendance.DEVICE WHERE DeviceId = @DeviceId)
    BEGIN RAISERROR('Device not found.', 16, 1); RETURN 1; END
    SET XACT_ABORT ON;
    BEGIN TRAN;
    UPDATE attendance.DEVICE_PUNCH_KEYS SET KeyUse = @KeyUse, SetByUserId = @CallerUserId, SetUtc = SYSUTCDATETIME() WHERE DeviceId = @DeviceId;
    IF @@ROWCOUNT = 0
        INSERT INTO attendance.DEVICE_PUNCH_KEYS (DeviceId, KeyUse, SetByUserId, SetUtc) VALUES (@DeviceId, @KeyUse, @CallerUserId, SYSUTCDATETIME());
    COMMIT TRAN;
    EXEC attendance.usp_DevicePunchKeys_Get @DeviceId = @DeviceId;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6n. processing: production's processor, wrapped */
/* The parameters and the result of attendance.usp_Attendance_ProcessRawLogs exactly; the API calls this one. Under the
   processor's own application lock (re-entrant for this session, so the processor takes it again at once): the rule for
   every person with unprocessed punches (from the day before their first to the day after their last), production's
   processor unchanged, then every day a placement moved on and the day after each re-derived. With PunchAutoFrom empty
   and no automatic row it is the processor alone. */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_ProcessPunches
    @WorkDate    DATE = NULL,
    @Quiet       BIT  = 0,
    @DaysOut     INT  = NULL OUTPUT,
    @LateDaysOut INT  = NULL OUTPUT
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET @DaysOut = 0; SET @LateDaysOut = 0;
    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN
        /* another run holds it: what is unprocessed now is processed by it or by the next run (as the processor) */
        IF ISNULL(@Quiet, 0) = 0 SELECT 0 AS EmployeeDaysProcessed;
        RETURN 0;
    END
    SET XACT_ABORT ON;
    BEGIN TRY
        DECLARE @RunId UNIQUEIDENTIFIER = NEWID(), @e INT, @f DATE, @t DATE;
        IF attendance.fn_PunchAutoFrom() IS NOT NULL OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE [Source] = 'Auto')
        BEGIN
            DECLARE @w TABLE (EmployeeId INT NOT NULL PRIMARY KEY, F DATE NOT NULL, T DATE NOT NULL);
            INSERT INTO @w (EmployeeId, F, T)
            SELECT r.EmployeeId, DATEADD(DAY, -1, MIN(CAST(r.PunchTimeUtc AS DATE))), DATEADD(DAY, 1, MAX(CAST(r.PunchTimeUtc AS DATE)))
            FROM attendance.RAW_DEVICE_LOG r
            WHERE r.IsProcessed = 0 AND r.EmployeeId IS NOT NULL
              AND (@WorkDate IS NULL OR (r.PunchTimeUtc >= CAST(@WorkDate AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 2, @WorkDate) AS DATETIME2)))
            GROUP BY r.EmployeeId;
            DECLARE w_cur CURSOR LOCAL STATIC FOR SELECT EmployeeId, F, T FROM @w ORDER BY EmployeeId;
            OPEN w_cur; FETCH NEXT FROM w_cur INTO @e, @f, @t;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @e, @From = @f, @To = @t, @RunId = @RunId;
                FETCH NEXT FROM w_cur INTO @e, @f, @t;
            END
            CLOSE w_cur; DEALLOCATE w_cur;
        END
        EXEC attendance.usp_Attendance_ProcessRawLogs @WorkDate = @WorkDate, @Quiet = 1, @DaysOut = @DaysOut OUTPUT, @LateDaysOut = @LateDaysOut OUTPUT;
        EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
    IF ISNULL(@Quiet, 0) = 0 SELECT @DaysOut AS EmployeeDaysProcessed;
    RETURN 0;
END;
GO

/* HR's Re-process button and the nightly job: the rule for the span and a day either side, script 76's
   usp_Attendance_ReprocessDay for each day (called, never re-created: it is 76's marker, trap 19), then every day a
   placement moved on and the day after each re-derived. @WorkDate is the one parameter of the old call. The processor's
   lock is taken for each person's rule, each day and the re-derive in turn, never for the whole span (a month for every
   person would hold HR's placements and the terminals' pushes for its whole length); taken again within 15 s or the
   same refusal - what is done stays, and running it again gives the same. */
CREATE OR ALTER PROCEDURE attendance.usp_Attendance_ReprocessDays
    @From       DATE = NULL,
    @To         DATE = NULL,
    @EmployeeId INT  = NULL,
    @Quiet      BIT  = 0,
    @DaysOut    INT  = NULL OUTPUT,
    @WorkDate   DATE = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    SET @DaysOut = 0;
    SET @From = COALESCE(@From, @WorkDate);
    SET @To = COALESCE(@To, @From);
    IF @From IS NULL BEGIN RAISERROR('WorkDate is required.', 16, 1); RETURN 1; END
    IF @To < @From
    BEGIN RAISERROR('Choose the first and the last day of the period (the last on or after the first).', 16, 1); RETURN 1; END
    /* the processor busy now: refused before anything is done */
    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END
    SET XACT_ABORT ON;
    BEGIN TRY
        DECLARE @RunId UNIQUEIDENTIFIER = NEWID(), @e INT, @d DATE, @n INT, @AF DATE = DATEADD(DAY, -2, @From), @AT DATE = DATEADD(DAY, 1, @To);
        /* the steps in order, each under the lock on its own: each person's rule, each day, then the re-derive */
        DECLARE @steps TABLE (Step INT IDENTITY(1,1) PRIMARY KEY, EmployeeId INT NULL, WorkDate DATE NULL);
        IF attendance.fn_PunchAutoFrom() IS NOT NULL OR EXISTS (SELECT 1 FROM attendance.PUNCH_PLACEMENT WHERE [Source] = 'Auto')
            INSERT INTO @steps (EmployeeId)
            SELECT DISTINCT r.EmployeeId FROM attendance.RAW_DEVICE_LOG r
            WHERE r.EmployeeId IS NOT NULL AND (@EmployeeId IS NULL OR r.EmployeeId = @EmployeeId)
              AND r.PunchTimeUtc >= CAST(DATEADD(DAY, -1, @From) AS DATETIME2) AND r.PunchTimeUtc < CAST(DATEADD(DAY, 3, @To) AS DATETIME2)
            ORDER BY r.EmployeeId;
        SET @d = @From;
        WHILE @d <= @To
        BEGIN
            INSERT INTO @steps (WorkDate) VALUES (@d);
            SET @d = DATEADD(DAY, 1, @d);
        END
        INSERT INTO @steps (EmployeeId, WorkDate) VALUES (NULL, NULL);          -- the re-derive, last
        DECLARE s_cur CURSOR LOCAL STATIC FOR SELECT EmployeeId, WorkDate FROM @steps ORDER BY Step;
        OPEN s_cur; FETCH NEXT FROM s_cur INTO @e, @d;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF @lock IS NULL
            BEGIN
                EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                                           @LockOwner = 'Session', @LockTimeout = 15000;
                IF @lock < 0 RAISERROR('Attendance is being processed; try again in a moment.', 16, 1);
            END
            IF @e IS NOT NULL
                EXEC attendance.usp_PunchPlacement_Auto @EmployeeId = @e, @From = @AF, @To = @AT, @RunId = @RunId;
            ELSE IF @d IS NOT NULL
            BEGIN
                SET @n = 0;
                EXEC attendance.usp_Attendance_ReprocessDay @WorkDate = @d, @EmployeeId = @EmployeeId, @Quiet = 1, @DaysOut = @n OUTPUT;
                SET @DaysOut += ISNULL(@n, 0);
            END
            ELSE
                EXEC attendance.usp_PunchPlacement_RederiveRun @RunId = @RunId;
            EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
            SET @lock = NULL;
            FETCH NEXT FROM s_cur INTO @e, @d;
        END
        CLOSE s_cur; DEALLOCATE s_cur;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    IF @lock >= 0 EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
    IF ISNULL(@Quiet, 0) = 0 SELECT @DaysOut AS EmployeeDaysProcessed;
    RETURN 0;
END;
GO

/* ---------------------------------------------------------------- 6o. worked time: a punched day missing from the roster, its
   punches read by attendance.fn_DayPunchRoles (script 117's report under a new name: usp_Report_WorkedTime_PunchDaysByShift
   is 117's marker and stays as it is, trap 19). The same parameters and columns; the day runs from its first paired IN to
   its last paired OUT when it has a pair, and a punch left out of every pair is a missing punch, as in the day rule. */
CREATE OR ALTER PROCEDURE report.usp_Report_WorkedTime_PunchDaysRead
    @From       DATE,
    @To         DATE,
    @EmployeeId INT = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    IF @From IS NULL OR @To IS NULL OR @To < @From
    BEGIN RAISERROR('Choose the first and the last day of the period (the last on or after the first).', 16, 1); RETURN; END

    DECLARE @days TABLE (EmployeeId INT NOT NULL, WorkDate DATE NOT NULL, BranchId INT NULL, PRIMARY KEY (EmployeeId, WorkDate));
    INSERT INTO @days (EmployeeId, WorkDate, BranchId)
    SELECT u.EmployeeId, u.WorkDate, u.BranchId
    FROM attendance.fn_UnrosteredDays(@From, @To) u
    WHERE u.IsDismissed = 0
      AND (@EmployeeId IS NULL OR u.EmployeeId = @EmployeeId);

    DECLARE @punch TABLE (EmployeeId INT, WorkDate DATE, Seq INT, PunchTimeUtc DATETIME2, EffType SMALLINT, PrevType SMALLINT);
    INSERT INTO @punch (EmployeeId, WorkDate, Seq, PunchTimeUtc, EffType, PrevType)
    SELECT d.EmployeeId, d.WorkDate, k.Seq, k.PunchTimeUtc, k.EffType, LAG(k.EffType) OVER (PARTITION BY d.EmployeeId, d.WorkDate ORDER BY k.Seq)
    FROM @days d
    CROSS APPLY attendance.fn_DayPunchRoles(d.EmployeeId, d.WorkDate) k;

    DECLARE @ivl TABLE (EmployeeId INT, WorkDate DATE, InTimeUtc DATETIME2, OutTimeUtc DATETIME2, GapAfterMins INT);
    INSERT INTO @ivl (EmployeeId, WorkDate, InTimeUtc, OutTimeUtc, GapAfterMins)
    SELECT p.EmployeeId, p.WorkDate, p.InTimeUtc, p.OutTimeUtc,
           ISNULL(DATEDIFF(MINUTE, p.OutTimeUtc, LEAD(p.InTimeUtc) OVER (PARTITION BY p.EmployeeId, p.WorkDate ORDER BY p.InTimeUtc)), 0)
    FROM (
        SELECT i.EmployeeId, i.WorkDate, i.PunchTimeUtc AS InTimeUtc,
               (SELECT MIN(o.PunchTimeUtc) FROM @punch o
                WHERE o.EmployeeId = i.EmployeeId AND o.WorkDate = i.WorkDate AND o.EffType = 1 AND o.PunchTimeUtc > i.PunchTimeUtc) AS OutTimeUtc
        FROM @punch i
        WHERE i.EffType = 0 AND (i.PrevType IS NULL OR i.PrevType = 1)
    ) p
    WHERE p.OutTimeUtc IS NOT NULL;

    SELECT d.EmployeeId, d.WorkDate, d.BranchId, x.FirstIn, x.LastOut, ISNULL(a.PunchCount, 0) AS PunchCount,
           CASE WHEN x.FirstIn IS NULL OR x.LastOut IS NULL THEN 0
                WHEN DATEDIFF(MINUTE, x.FirstIn, x.LastOut) - w.BreakMinutes - w.MidDay > 0 THEN DATEDIFF(MINUTE, x.FirstIn, x.LastOut) - w.BreakMinutes - w.MidDay
                ELSE 0 END AS WorkedMinutes,
           CAST(CASE WHEN a.InCount <> a.OutCount OR x.FirstIn IS NULL OR x.LastOut IS NULL
                          OR a.InCount + a.OutCount > 2 * ISNULL(pr.Pairs, 0) THEN 1 ELSE 0 END AS BIT) AS MissingPunch,
           ISNULL(rs.StandardMinutes, core.fn_StandardDayMinutes()) AS StandardMinutes, rs.ShiftId AS RelatedShiftId
    FROM @days d
    OUTER APPLY (SELECT MIN(CASE WHEN p.EffType = 0 THEN p.PunchTimeUtc END) AS FirstIn,
                        MAX(CASE WHEN p.EffType = 1 THEN p.PunchTimeUtc END) AS LastOut,
                        SUM(CASE WHEN p.EffType = 0 THEN 1 ELSE 0 END) AS InCount,
                        SUM(CASE WHEN p.EffType = 1 THEN 1 ELSE 0 END) AS OutCount,
                        COUNT(*) AS PunchCount
                 FROM @punch p WHERE p.EmployeeId = d.EmployeeId AND p.WorkDate = d.WorkDate) a
    OUTER APPLY (SELECT COUNT(*) AS Pairs, MIN(v.InTimeUtc) AS PairIn, MAX(v.OutTimeUtc) AS PairOut, SUM(v.GapAfterMins) AS Gap
                 FROM @ivl v WHERE v.EmployeeId = d.EmployeeId AND v.WorkDate = d.WorkDate) pr
    CROSS APPLY (SELECT CASE WHEN pr.Pairs > 0 THEN pr.PairIn ELSE a.FirstIn END AS FirstIn,
                        CASE WHEN pr.Pairs > 0 THEN pr.PairOut ELSE a.LastOut END AS LastOut) x
    OUTER APPLY attendance.fn_ShiftByPunch(d.WorkDate, x.FirstIn) rs
    CROSS APPLY (SELECT ISNULL(rs.BreakMinutes, 0) AS BreakMinutes,
                        CASE WHEN ISNULL(pr.Gap, 0) - ISNULL(rs.BreakMinutes, 0) > 0 THEN ISNULL(pr.Gap, 0) - ISNULL(rs.BreakMinutes, 0) ELSE 0 END AS MidDay) w
    ORDER BY d.EmployeeId, d.WorkDate;
END;
GO
/* ==================================== 7. deciding a punch check - created LAST: the marker ==================================== */
/* 'Worked' (It was worked: count the overtime) is stored Excused and releases the held overtime; 'ShiftOnly' (Count the
   shift only / Keep the roster) is stored Deducted and keeps it at 0. A check that includes OffShift is never excused
   (overtime measured against the wrong shift means nothing). A DayBefore check is answered by a placement
   (usp_PunchPlacement_Place). Under the processor's application lock; the day is derived again in the same
   transaction. The answer has the shape of usp_Anomaly_Decide's. */
CREATE OR ALTER PROCEDURE attendance.usp_PunchCheck_Decide
    @CallerUserId INT,
    @AnomalyId    BIGINT,
    @Decision     VARCHAR(10),
    @Note         NVARCHAR(300) = NULL
AS
BEGIN
    /* script 131 */
    SET NOCOUNT ON;
    DECLARE @msg NVARCHAR(600), @AttId BIGINT, @E INT, @D DATE, @Current VARCHAR(10), @Reasons VARCHAR(60), @Manual BIT, @rc INT;
    SET @Note = NULLIF(LTRIM(RTRIM(@Note)), N'');
    IF @Decision IS NULL OR @Decision NOT IN ('Worked', 'ShiftOnly')
    BEGIN RAISERROR('Decision must be Worked or ShiftOnly.', 16, 1); RETURN 1; END
    SELECT @AttId = an.AttendanceId, @E = an.EmployeeId, @D = an.WorkDate, @Current = an.Decision, @Reasons = ISNULL(pc.Reasons, ''), @Manual = a.IsManual
    FROM attendance.ATTENDANCE_ANOMALY an
    JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
    LEFT JOIN attendance.PUNCH_CHECK pc ON pc.AnomalyId = an.AnomalyId
    WHERE an.AnomalyId = @AnomalyId AND an.[Type] = 'PunchCheck';
    IF @AttId IS NULL
    BEGIN RAISERROR('Punch check not found.', 16, 1); RETURN 1; END
    IF attendance.fn_PunchCallerMay(@CallerUserId, @E, @D) = 0
    BEGIN RAISERROR('You can only change the punches of the branches you manage.', 16, 1); RETURN 1; END
    EXEC @rc = payroll.usp_AssertPeriodOpen @E, @D;
    IF @rc <> 0 RETURN 1;
    IF @Current = 'Corrected' OR @Manual = 1
    BEGIN RAISERROR('This check was answered when the day was entered by hand.', 16, 1); RETURN 1; END
    IF @Decision = 'Worked' AND CHARINDEX('OffShift', @Reasons) > 0
    BEGIN RAISERROR('A day worked outside its rostered shift cannot be excused: keep the roster, enter the day by hand or change the roster.', 16, 1); RETURN 1; END

    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockMode = 'Exclusive',
                               @LockOwner = 'Session', @LockTimeout = 15000;
    IF @lock < 0
    BEGIN RAISERROR('Attendance is being processed; try again in a moment.', 16, 1); RETURN 1; END

    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRAN;
        UPDATE attendance.ATTENDANCE_ANOMALY
        SET Decision = CASE @Decision WHEN 'Worked' THEN 'Excused' ELSE 'Deducted' END,
            DecidedByUserId = @CallerUserId, DecidedAt = SYSUTCDATETIME(), Note = COALESCE(@Note, Note), UpdatedAt = SYSUTCDATETIME()
        WHERE AnomalyId = @AnomalyId;
        EXEC attendance.usp_Attendance_ComputeDay @EmployeeId = @E, @WorkDate = @D;
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRAN;
        EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';
        THROW;
    END CATCH;
    EXEC sp_releaseapplock @Resource = N'attendance.usp_Attendance_ProcessRawLogs', @LockOwner = 'Session';

    SELECT an.AnomalyId, an.AttendanceId, an.EmployeeId, an.WorkDate, an.[Type], an.[Minutes],
           an.Decision, an.DecidedByUserId, an.DecidedAt, an.Note,
           a.FirstInUtc, a.LastOutUtc, a.WorkedMinutes, a.CoveredMinutes, a.StandardMinutes, a.DayFraction, a.IsFullDay,
           a.LateMinutes, a.LateDeductMinutes, a.EarlyExitMinutes, a.EarlyDeductMinutes, a.IsManual, a.HasAnomaly, a.[Status]
    FROM attendance.ATTENDANCE_ANOMALY an
    JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = an.AttendanceId
    WHERE an.AnomalyId = @AnomalyId;
    RETURN 0;
END;
GO

/* ==================================== 8. closing ==================================== */
/* the terminals' keys measured once at install (what the rule would follow; nothing reads it while PunchAutoFrom is empty) */
IF NOT EXISTS (SELECT 1 FROM attendance.DEVICE_PUNCH_KEYS WHERE MeasuredUtc IS NOT NULL)
    EXEC attendance.usp_DevicePunchKeys_Measure @Quiet = 1;
DECLARE @from NVARCHAR(200) = NULLIF(LTRIM(RTRIM((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PunchAutoFrom'))), N'');
IF @from IS NULL
    PRINT N'131_punch_placement.sql: punch placement is in place; switched off until PunchAutoFrom is set (now: empty).';
ELSE
    PRINT CONCAT(N'131_punch_placement.sql: punch placement is in place; the automatic rule is on from PunchAutoFrom = ', @from, N'.');
GO
SET NOEXEC OFF;
GO
