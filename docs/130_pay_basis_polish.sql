/* ============================================================================
   130_pay_basis_polish.sql - SCRIPT 128 POLISHED: WHO HOLDS A RUN BACK, A RUN SENT TO REVIEW OUT OF DATE, ONE SENTENCE.

   Script 128 (full salary or attendance per run and per person, payslip lines edited by hand) and script 129 (the live
   server's own send-to-review, salary and cancel checks let the Owner and the Admin pass) are on production as they are;
   this script changes nothing they decided and touches none of the live server's own procedures (MOKACO_HANDOFF.md trap
   50): production's payroll.usp_PayrollRun_SendToReview - the live text, or the stand-in's - is CALLED, never redefined
   or edited. What it adds:

   1. WHO HOLDS A RUN BACK. attendance.fn_PayrollReadinessByPerson (new): for every person a primary run pays
      (payroll.fn_RunEmployees), their pay basis in it and the readiness counts of their own month - the counts of
      attendance.fn_PayrollReadinessForRun (script 128), one row per person, whatever their basis: "what would hold this
      run back if this person were paid by attendance". The quarantined punches of a PIN with no employee belong to
      nobody and are not in it. payroll.usp_PayBasis_GetPeople (new) reads it for the run page: the run's people before
      the first Generate, each with a Basis choice (128's payroll.usp_PayBasis_SetEmployee already takes a person who is
      in the run before any payslip exists), and the Change dialog's warning before somebody whose month is not ready is
      set to attendance (their Generate would be refused from then on). It marks the row that pays the reader (IsViewerOwn),
      so the page offers no change of one's own basis, except to the Owner and the Admin, with the red note of their own pay.
      A LATER SCRIPT THAT CHANGES attendance.fn_PayrollReadiness (and so 128's copy for a run) MUST CHANGE THIS ONE TOO.
   2. payroll.usp_PayrollRun_AssertReady (128's body; the change is marked 'script 130'): a refusal FOR A RUN (Generate,
      Approve) names the people paid by attendance whose month carries the counts - "Paid by attendance and not ready:
      Rami Haddad (2), Lina Saab (1)." - before 128's last sentence ("People on full salary in this run are not
      counted."). The number is that person's count of what the sentence is about (undecided anomalies, days not on the
      roster, or every count). Create (no run) says what it said.
   3. payroll.usp_PayrollRun_SendToReviewChecked (new): a draft that reads out of date - a pay basis or a line changed after
      the last generation (both run types), what a primary's payslips were computed from (payroll.fn_RunStaleness, the
      comparison Approve makes), a supplemental's adjustment gone or paid by another run - is not sent to review: "This
      run is out of date: ... Regenerate the run, check it, then send it to review." The Owner used to learn it only at
      Approve. The list names at most ten people (about 900 characters, cut only between two of them), then "and N
      more". Otherwise it calls production's payroll.usp_PayrollRun_SendToReview, untouched, whichever text it holds
      (the live server's older one with 129's line, or the stand-in's): its role check, its refusals, its answer and its
      event stay its own - and its role check comes first: where production's text checks a role, a user it would refuse
      (not HR, not the Admin, not the Owner) is sent straight to it and hears its sentence, not who changed what. The API
      calls this procedure (production's when this script is missing).
   4. payroll.usp_PayrollRun_Approve: EDITED IN PLACE, one sentence. "The run was regenerated after you opened it - a line
      was edited or a pay basis changed." claimed a reason whenever the generation moved (a plain Regenerate moves it
      too); it now says "The run was regenerated after you opened it. Open it again, check it, then approve." (the line
      carries 'script 130'). Nothing else in it changes.

   GUARDED like 128: a new name that exists must hold this script's own text (its OWN130 hash below, or the hash of the
   earlier text of this script, which never reached production); payroll.usp_PayrollRun_AssertReady and
   payroll.usp_PayrollRun_Approve must hold 128's own body (128's OWN128 hashes) or THIS script's (OWN130), anything else
   - a later script's version - stops the script with nothing applied, and the sentence names the body it expected.
   attendance.fn_PayrollReadinessForRun must be 128's (this script copies its counts per person).
   Neither redefined procedure carries one of script 126's checks (security.fn_FullAccess_Patches), so no alignment runs.
   Running 128 again after this script stops at 128's guard with nothing applied (its OWN128 hashes no longer match):
   128's sentence then names the redefined procedure by the script 128 was written from ("(script 108)", "(script 124)"),
   which 128's text, not to be edited, cannot say otherwise; deploy/check-scripts.sql still reads 128 as applied, so the
   update scripts never run it again. Running 108 or 124 again after this script stops at their own guards with nothing
   applied. Running 103 again puts back its older AssertReady and Approve (and more): check-scripts.sql then lists 124,
   126, 128 and 130 as missing, but 124 and 128 refuse to run over what 103 left, so deploy/update-prod.sh stops at 124.
   Do not count on 124, 128 and 130 running again: restore the backup update-prod.sh takes before it applies anything (its step 2).

   MARKER for the deploy guard: payroll.usp_PayBasis_GetPeople - the last object the script creates.
   Needs 128 (applied before it; 129 too, in number order, though nothing here depends on it). Idempotent.
   Apply: sqlcmd -C -I -b -d <database> -i docs/130_pay_basis_polish.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ------------------------- the script this one is built on ------------------------- */
IF OBJECT_ID('payroll.usp_LineEdit_GetForPayslip') IS NULL OR OBJECT_ID('payroll.fn_PayBasis_ForRun') IS NULL
   OR OBJECT_ID('attendance.fn_PayrollReadinessForRun') IS NULL OR OBJECT_ID('payroll.fn_RunStaleness') IS NULL
   OR OBJECT_ID('payroll.usp_PayrollRun_SendToReview') IS NULL
BEGIN
    RAISERROR('130 needs script 128 (payroll.usp_LineEdit_GetForPayslip, payroll.fn_PayBasis_ForRun, attendance.fn_PayrollReadinessForRun) and production''s payroll.usp_PayrollRun_SendToReview. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ------------------------- a new name that already exists must be this script's own -------------------------
   Its own text, by hash (SHA-256 of the live text without carriage returns), not by the words 'script 130' in it: a later
   script that copies one of these objects and keeps those words is not overwritten by running this one again (trap 49).
   OWN130: this script's text, measured on the stand-in after scripts 124-130. Earlier: the earlier text of this script
   (before its review), which never reached production; it is replaced. */
DECLARE @foreign NVARCHAR(MAX) = NULL;
SELECT @foreign = STRING_AGG(n.Name, N', ')
FROM (VALUES (N'attendance.fn_PayrollReadinessByPerson',
                 0x955C1161524E05583D19F64DF81ED28CF6CC30FFC5726A032B0BBD90DCDFD683 /* OWN130 */, NULL),
             (N'payroll.usp_PayrollRun_SendToReviewChecked',
                 0x1D7DB24295CC007CF140629BEA8788879881E9991DE114C0DD537CA07541BAB0 /* OWN130 */, 0x806DDBD9FEBD0DBD721115D878D82BB1E888D943F7E0BB5ED78BF5FC3F7F2DD8 /* earlier */),
             (N'payroll.usp_PayBasis_GetPeople',
                 0x82FEBA4A5486C6658A22B8277299697297FA4B4B0501D8662823023D2BC5786E /* OWN130 */, 0xBEB5B907D73ED2F53826AEA5F446E8E71C4C908E830C683E984DD267156B2B09 /* earlier */)
     ) n(Name, Own130, Earlier)
WHERE OBJECT_ID(n.Name) IS NOT NULL
  AND ISNULL(HASHBYTES('SHA2_256', REPLACE(OBJECT_DEFINITION(OBJECT_ID(n.Name)), NCHAR(13), N'')), 0x)
      NOT IN (n.Own130, ISNULL(n.Earlier, n.Own130));
IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('130_pay_basis_polish.sql: this database already has object(s) with a name this script uses whose text is not this script''s (one it did not create, or a later script''s version): %s. Nothing was applied.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ------------------------- the objects it changes are 128's, or its own -------------------------
   Hashes: SHA-256 of the live text without carriage returns. The 128 values are 128's own OWN128 hashes (measured on the
   stand-in after scripts 124-128); the OWN130 values are measured on the same copy after this script. */
DECLARE @stale NVARCHAR(MAX) = NULL;
DECLARE @g TABLE (Obj NVARCHAR(128) NOT NULL, Expected NVARCHAR(200) NOT NULL, Params NVARCHAR(400) NOT NULL,
                  Own128 VARBINARY(32) NOT NULL, Own130 VARBINARY(32) NULL);
INSERT INTO @g (Obj, Expected, Params, Own128, Own130) VALUES
 (N'payroll.usp_PayrollRun_AssertReady', N'script 128''s body or this script''s own', N'|@PeriodYearMonth|@AsOfDate|@PayrollRunId|',
     0x10A4A3EEB31589FA37B1566FA1EA19CFBB1A5E7F98203264C6A2A4CD2BD775A4,
     0xB6C4E116A44CD14E60F0A15E7851E0DFEE74AF3AA506EDF77633E1F05D48F5B4 /* OWN130 AssertReady */),
 (N'payroll.usp_PayrollRun_Approve', N'script 128''s body or this script''s own', N'|@PayrollRunId|@ActedByUserId|@AllowEarlyLock|@AsOfDate|@ExpectedGeneratedAt|',
     0xAB163556260A3438E898AB4FA4BBC1124B614283F7EC69D0F56AB33C70FC0520,
     0x19CA22CF6A20AA4FF8FC0DD7916046F40CD6EDF89E3DDAED8A86A24047031AE7 /* OWN130 Approve */),
 (N'attendance.fn_PayrollReadinessForRun', N'script 128''s body (this script copies its counts per person)', N'|@PayrollRunId|@AsOfDate|',
     0xD91D6A46CAAD3AF399452E0471C1BF55F479BFD0AC9A333194C148AB3D9FD80C, NULL);
SELECT @stale = STRING_AGG(CONCAT(g.Obj, N' (expected: ', g.Expected, N')'), N', ')
FROM @g g
WHERE OBJECT_ID(g.Obj) IS NULL
   OR EXISTS (SELECT 1 FROM sys.parameters p WHERE p.object_id = OBJECT_ID(g.Obj) AND p.parameter_id > 0
              AND CHARINDEX(N'|' + p.name + N'|', g.Params) = 0)
   OR HASHBYTES('SHA2_256', REPLACE(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), NCHAR(13), N'')) NOT IN (g.Own128, ISNULL(g.Own130, g.Own128));
/* production's send to review: the two parameters this script passes */
IF EXISTS (SELECT 1 FROM sys.parameters p WHERE p.object_id = OBJECT_ID('payroll.usp_PayrollRun_SendToReview') AND p.parameter_id > 0
           AND p.name NOT IN (N'@PayrollRunId', N'@ActedByUserId'))
   OR (SELECT COUNT(*) FROM sys.parameters p WHERE p.object_id = OBJECT_ID('payroll.usp_PayrollRun_SendToReview')
       AND p.name IN (N'@PayrollRunId', N'@ActedByUserId')) <> 2
    SET @stale = CONCAT(@stale, CASE WHEN @stale IS NULL THEN N'' ELSE N', ' END,
                        N'payroll.usp_PayrollRun_SendToReview (expected: production''s, with @PayrollRunId and @ActedByUserId only)');
IF NULLIF(@stale, N'') IS NOT NULL
BEGIN
    RAISERROR('130_pay_basis_polish.sql: the live copy of %s is something else (a later script''s version, or a change the repository does not have). Merge by hand into this script; nothing was applied.', 16, 1, @stale);
    SET NOEXEC ON;
END
GO

/* ------------------------- 1. the readiness counts of each person a run pays ------------------------- */
/* script 130: attendance.fn_PayrollReadinessForRun's counts (script 128, itself a copy of 124's
   attendance.fn_PayrollReadiness), one row per person the run pays, whatever their pay basis in it. The same conditions
   per count; the period and "up to" are the run's. A PIN's quarantined punches belong to nobody and are not here.
   IsReady: every count 0, the days not on the roster only while they block (setting OffRosterBlocksPayrollFrom).
   A LATER CHANGE TO attendance.fn_PayrollReadiness IS COPIED HERE TOO (and into fn_PayrollReadinessForRun). */
CREATE OR ALTER FUNCTION attendance.fn_PayrollReadinessByPerson (@PayrollRunId INT, @AsOfDate DATE)
RETURNS TABLE
AS RETURN
WITH p AS (
    SELECT r.PeriodYearMonth, r.PeriodStart, r.PeriodEnd,
           DATEADD(DAY, -1, ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE))) AS Yesterday,
           CAST(CASE WHEN r.PeriodStart >= TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT TOP 1 SettingValue FROM core.SETTING
                                                                       WHERE SettingKey = 'OffRosterBlocksPayrollFrom'))), N'') + N'-01' AS DATE)
                     THEN 1 ELSE 0 END AS BIT) AS UnrosteredDaysBlock
    FROM payroll.PAYROLL_RUN r
    WHERE r.PayrollRunId = @PayrollRunId AND r.RunType = 'Primary'
), q AS (
    SELECT PeriodYearMonth, PeriodStart, PeriodEnd, CASE WHEN Yesterday < PeriodEnd THEN Yesterday ELSE PeriodEnd END AS UpTo, UnrosteredDaysBlock
    FROM p
), who AS (
    SELECT re.EmployeeId, e.FullName, b.Basis, b.IsOwn
    FROM payroll.fn_RunEmployees(@PayrollRunId) re
    JOIN hr.EMPLOYEE e ON e.EmployeeId = re.EmployeeId AND e.IsExempt = 0
    JOIN payroll.fn_PayBasis_ForRun(@PayrollRunId) b ON b.EmployeeId = re.EmployeeId
), up AS (
    SELECT r.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.RAW_DEVICE_LOG r ON CAST(r.PunchTimeUtc AS DATE) BETWEEN q.PeriodStart AND q.UpTo
    WHERE r.IsProcessed = 0 AND r.EmployeeId IS NOT NULL
    GROUP BY r.EmployeeId
), oa AS (
    SELECT a.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.ATTENDANCE_RECORD a ON a.WorkDate BETWEEN q.PeriodStart AND q.UpTo
    WHERE a.HasAnomaly = 1
    GROUP BY a.EmployeeId
), pc AS (
    SELECT a.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.ATTENDANCE_RECORD a ON a.WorkDate BETWEEN q.PeriodStart AND q.UpTo
    JOIN attendance.ATTENDANCE_CORRECTION cr ON cr.AttendanceId = a.AttendanceId
    WHERE cr.ApprovalStatus = 'Pending'
    GROUP BY a.EmployeeId
), rn AS (
    SELECT sa.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.SHIFT_ASSIGNMENT sa ON sa.WorkDate BETWEEN q.PeriodStart AND q.UpTo
    JOIN hr.EMPLOYEE e ON e.EmployeeId = sa.EmployeeId AND e.IsDeleted = 0 AND e.IsExempt = 0
    WHERE sa.WorkDate >= e.HireDate AND (e.TerminationDate IS NULL OR sa.WorkDate <= e.TerminationDate)
      AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                  WHERE rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate)
                    AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1)
                    AND rm.[Status] = 'Approved')
      AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = sa.EmployeeId AND a.WorkDate = sa.WorkDate)
    GROUP BY sa.EmployeeId
), ev AS (
    SELECT a.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.ATTENDANCE_RECORD a ON a.WorkDate BETWEEN q.PeriodStart AND q.UpTo
    WHERE a.ExitVarianceMinutes > 0 AND a.ExitVarianceDisposition IS NULL
    GROUP BY a.EmployeeId
), ua AS (
    SELECT an.EmployeeId, COUNT(*) AS N
    FROM q JOIN attendance.ATTENDANCE_ANOMALY an ON an.WorkDate BETWEEN q.PeriodStart AND q.UpTo
    WHERE an.Decision IS NULL
    GROUP BY an.EmployeeId
), uu AS (
    SELECT u.EmployeeId, COUNT(*) AS N
    FROM q CROSS APPLY attendance.fn_UnrosteredDays(q.PeriodStart, q.UpTo) u
    WHERE u.IsDismissed = 0 AND payroll.fn_IsPeriodPaid(u.EmployeeId, u.WorkDate) = 0
    GROUP BY u.EmployeeId
)
SELECT w.EmployeeId, w.FullName AS EmployeeName, w.Basis, w.IsOwn, q.PeriodYearMonth, q.UpTo AS CountedUpTo,
       ISNULL(up.N, 0) AS UnprocessedPunches, ISNULL(oa.N, 0) AS OpenAnomalies, ISNULL(pc.N, 0) AS PendingCorrections,
       ISNULL(rn.N, 0) AS RosteredDaysWithNoRecord, ISNULL(ev.N, 0) AS UndecidedExitVariances, ISNULL(ua.N, 0) AS UndecidedAnomalies,
       ISNULL(uu.N, 0) AS UndecidedUnrosteredDays, q.UnrosteredDaysBlock,
       CAST(CASE WHEN ISNULL(up.N, 0) = 0 AND ISNULL(oa.N, 0) = 0 AND ISNULL(pc.N, 0) = 0 AND ISNULL(rn.N, 0) = 0
                  AND ISNULL(ev.N, 0) = 0 AND ISNULL(ua.N, 0) = 0 AND (ISNULL(uu.N, 0) = 0 OR q.UnrosteredDaysBlock = 0)
                 THEN 1 ELSE 0 END AS BIT) AS IsReady
FROM q
CROSS JOIN who w
LEFT JOIN up ON up.EmployeeId = w.EmployeeId
LEFT JOIN oa ON oa.EmployeeId = w.EmployeeId
LEFT JOIN pc ON pc.EmployeeId = w.EmployeeId
LEFT JOIN rn ON rn.EmployeeId = w.EmployeeId
LEFT JOIN ev ON ev.EmployeeId = w.EmployeeId
LEFT JOIN ua ON ua.EmployeeId = w.EmployeeId
LEFT JOIN uu ON uu.EmployeeId = w.EmployeeId;
GO

/* ------------------------- 2. the readiness gate: a refusal for a run names who holds it back ------------------------- */
/* The gate of Create, Generate and Approve (script 103): the two sentences it had, and between them the reason script 108
   adds. The anomaly sentence stays first.
   script 128: with @PayrollRunId (Generate and Approve) the counts are the run's own - nobody on full salary in that
   run counts (attendance.fn_PayrollReadinessForRun); without it (Create) they are the company's, as before.
   script 130: a refusal for a run names the people paid by attendance whose month carries the counts (at most five, then
   "and N more"), before 128's sentence about the people on full salary. */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_AssertReady
    @PeriodYearMonth CHAR(7), @AsOfDate DATE = NULL,
    @PayrollRunId INT = NULL      -- script 128: the run asking (Generate, Approve); NULL = the company (Create)
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: a primary created on FULL SALARY (payroll.usp_PayBasis_CreateRun): nobody's attendance is paid by it,
       so nothing blocks its creation; Generate and Approve then ask per run. The temporary table is the wrapper's own
       (this statement is compiled only when it exists). */
    IF @PayrollRunId IS NULL AND OBJECT_ID('tempdb..#pr128_CreateBasis') IS NOT NULL
    BEGIN
        IF EXISTS (SELECT 1 FROM #pr128_CreateBasis WHERE PayBasis = 'Full') RETURN 0;
    END
    DECLARE @Undecided INT, @IsReady BIT, @UpTo DATE, @Unrostered INT, @UnrosteredBlock BIT;
    IF @PayrollRunId IS NULL
        SELECT @Undecided = UndecidedAnomalies, @IsReady = IsReady, @UpTo = CountedUpTo,
               @Unrostered = UndecidedUnrosteredDays, @UnrosteredBlock = UnrosteredDaysBlock
        FROM attendance.fn_PayrollReadiness(@PeriodYearMonth, @AsOfDate);
    ELSE
        SELECT @Undecided = UndecidedAnomalies, @IsReady = IsReady, @UpTo = CountedUpTo,
               @Unrostered = UndecidedUnrosteredDays, @UnrosteredBlock = UnrosteredDaysBlock
        FROM attendance.fn_PayrollReadinessForRun(@PayrollRunId, @AsOfDate);
    /* script 128: the sentences say so when somebody in the run is on full salary */
    DECLARE @FullNote VARCHAR(60) = CASE WHEN @PayrollRunId IS NOT NULL
                                          AND EXISTS (SELECT 1 FROM payroll.fn_PayBasis_ForRun(@PayrollRunId) b
                                                      JOIN payroll.fn_RunEmployees(@PayrollRunId) re ON re.EmployeeId = b.EmployeeId
                                                      WHERE b.Basis = 'Full')
                                         THEN ' People on full salary in this run are not counted.' ELSE '' END;
    /* script 130: who holds the run back - the people paid by attendance whose month carries what the sentence is about */
    DECLARE @Who NVARCHAR(600) = N'';
    IF @PayrollRunId IS NOT NULL AND (@IsReady = 0 OR @Undecided > 0 OR (@Unrostered > 0 AND @UnrosteredBlock = 1))
    BEGIN
        DECLARE @About VARCHAR(10) = CASE WHEN @Undecided > 0 THEN 'anomalies' WHEN @Unrostered > 0 AND @UnrosteredBlock = 1 THEN 'unrostered' ELSE 'all' END;
        ;WITH w AS (
            SELECT p.EmployeeName,
                   CASE @About WHEN 'anomalies' THEN p.UndecidedAnomalies
                               WHEN 'unrostered' THEN p.UndecidedUnrosteredDays
                               ELSE p.UnprocessedPunches + p.OpenAnomalies + p.PendingCorrections + p.RosteredDaysWithNoRecord
                                    + p.UndecidedExitVariances + p.UndecidedAnomalies
                                    + IIF(p.UnrosteredDaysBlock = 1, p.UndecidedUnrosteredDays, 0) END AS N
            FROM attendance.fn_PayrollReadinessByPerson(@PayrollRunId, @AsOfDate) p
            WHERE p.Basis = 'Attendance'
        ), n AS (
            SELECT EmployeeName, N, ROW_NUMBER() OVER (ORDER BY EmployeeName) AS Rn, COUNT(*) OVER () AS Total FROM w WHERE N > 0
        )
        SELECT @Who = CONCAT(N' Paid by attendance and not ready: ',
                             STRING_AGG(CAST(CONCAT(EmployeeName, N' (', N, N')') AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY EmployeeName),
                             IIF(MAX(Total) > 5, CONCAT(N' and ', MAX(Total) - 5, N' more'), N''), N'.')
        FROM n
        WHERE Rn <= 5
        HAVING COUNT(*) > 0;
        SET @Who = ISNULL(@Who, N'');
    END
    DECLARE @P CHAR(7) = @PeriodYearMonth, @UpToText VARCHAR(10) = CONVERT(VARCHAR(10), @UpTo, 23);
    IF @Undecided > 0
    BEGIN
        DECLARE @Plural VARCHAR(3) = CASE WHEN @Undecided = 1 THEN 'y' ELSE 'ies' END;
        RAISERROR(N'Attendance for %s has %d undecided anomal%s up to %s (late arrival, early departure or missing punch). Decide them in Attendance > Anomalies before running payroll.%s%s', 16, 1, @P, @Undecided, @Plural, @UpToText, @Who, @FullNote);
        RETURN 1;
    END
    /* 108: days somebody worked that the approved roster does not know, once setting OffRosterBlocksPayrollFrom covers the period */
    IF @Unrostered > 0 AND @UnrosteredBlock = 1
    BEGIN
        DECLARE @Days VARCHAR(4) = CASE WHEN @Unrostered = 1 THEN 'day' ELSE 'days' END;
        RAISERROR(N'Attendance for %s has %d %s with punches that the approved roster does not know and nobody has decided, up to %s. Decide them in Attendance > Daily attendance before running payroll.%s%s', 16, 1, @P, @Unrostered, @Days, @UpToText, @Who, @FullNote);
        RETURN 1;
    END
    IF @IsReady = 0
    BEGIN
        RAISERROR(N'Attendance for %s is not ready for payroll up to %s. Open the readiness check and clear the counts.%s%s', 16, 1, @P, @UpToText, @Who, @FullNote);
        RETURN 1;
    END
    RETURN 0;
END;
GO

/* ------------------------- 3. a run that reads out of date is not sent to review ------------------------- */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_SendToReviewChecked
    @PayrollRunId INT, @ActedByUserId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 130: the comparisons Approve makes, asked before the run goes to review, so the Owner does not learn at
       Approve what HR could have fixed with one Regenerate: a pay basis or a line changed after the last generation (both
       run types); for a primary, what its payslips were computed from (payroll.fn_RunStaleness); for a supplemental, an
       adjustment it pays that is gone or was paid by another run (what the run page's banner reads for it). Then
       production's payroll.usp_PayrollRun_SendToReview, untouched: it refuses a run that is not a draft or not generated,
       and answers the run and its status. Nothing here opens a transaction or writes, so no XACT_ABORT: a SQL caller that
       catches a refusal keeps a transaction it can still commit (trap 21), as with the readiness gate. */
    DECLARE @S VARCHAR(12), @Gen DATETIME2, @Type VARCHAR(12);
    SELECT @S = [Status], @Gen = GeneratedAt, @Type = RunType FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    /* production's own role check comes first: where its text checks a role (the live server's: HR or the Admin, and since
       script 129 the Owner and the Admin through security.fn_UserHasFullAccess), a user it would refuse is not told who
       changed what - it refuses in its own words. The stand-in's text checks no role, so the checks run for everybody. */
    DECLARE @Checks BIT = 1;
    IF CHARINDEX(N'fn_UserHasRole', ISNULL(OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_SendToReview')), N'')) > 0
       AND security.fn_UserHasFullAccess(@ActedByUserId) = 0 AND payroll.fn_UserHasRole(@ActedByUserId, N'Owner') = 0
       AND payroll.fn_UserHasRole(@ActedByUserId, N'HR') = 0
       AND payroll.fn_UserHasRole(@ActedByUserId, N'Admin') = 0
        SET @Checks = 0;
    IF @Checks = 1 AND @S = 'Draft' AND @Gen IS NOT NULL
    BEGIN
        IF EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG g WHERE g.PayrollRunId = @PayrollRunId AND g.ActedAtUtc > @Gen)
        BEGIN RAISERROR('A change was saved after the run was last generated. Regenerate the run, check it, then send it to review.',16,1); RETURN 1; END
        DECLARE @Stale TABLE (EmployeeId INT NULL, EmployeeName NVARCHAR(200) NULL, Sources NVARCHAR(MAX) NOT NULL);
        IF @Type = 'Primary'
        BEGIN
            ;WITH st AS (SELECT DISTINCT EmployeeId, EmployeeName, Source FROM payroll.fn_RunStaleness(@PayrollRunId))
            INSERT INTO @Stale (EmployeeId, EmployeeName, Sources)
            SELECT EmployeeId, EmployeeName, STRING_AGG(CAST(Source AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY Source)
            FROM st GROUP BY EmployeeId, EmployeeName;
        END
        ELSE
            INSERT INTO @Stale (EmployeeId, EmployeeName, Sources)
            SELECT DISTINCT ps.EmployeeId, ps.EmployeeName, N'Adjustments'
            FROM payroll.PAYSLIP_LINE l
            JOIN payroll.PAYSLIP ps ON ps.PayslipId = l.PayslipId AND ps.PayrollRunId = @PayrollRunId
            LEFT JOIN payroll.PAYROLL_ADJUSTMENT adj ON adj.PayrollAdjustmentId = l.SourceId
            WHERE l.SourceType = 'Adjustment'
              AND (adj.PayrollAdjustmentId IS NULL
                   OR EXISTS (SELECT 1 FROM payroll.PAYSLIP paid WHERE paid.PayslipId = adj.AppliedToPayslipId AND paid.PayrollRunId <> @PayrollRunId));
        DECLARE @StaleN INT = (SELECT COUNT(*) FROM @Stale), @StaleWhat NVARCHAR(1800);
        IF @StaleN > 0
        BEGIN
            /* "Name: Source, Source; ..." - at most ten people and about 900 characters of them, cut only between two of
               them, then "and N more": the web page reads the list back to translate it, which a name cut in half defeats */
            ;WITH e AS (SELECT CONCAT(ISNULL(EmployeeName, N'the run'), N': ', Sources) AS Entry,
                               ROW_NUMBER() OVER (ORDER BY EmployeeName, EmployeeId) AS Rn
                        FROM @Stale),
                  c AS (SELECT Entry, Rn, SUM(LEN(Entry) + 2) OVER (ORDER BY Rn ROWS UNBOUNDED PRECEDING) AS Upto FROM e)
            SELECT @StaleWhat = CONCAT(STRING_AGG(CAST(Entry AS NVARCHAR(MAX)), N'; ') WITHIN GROUP (ORDER BY Rn),
                                       IIF(@StaleN > COUNT(*), CONCAT(N' and ', @StaleN - COUNT(*), N' more'), N''))
            FROM c
            WHERE Rn = 1 OR (Rn <= 10 AND Upto <= 902);
            RAISERROR(N'This run is out of date: what %d payslip(s) were computed from changed after it was generated (%s). Regenerate the run, check it, then send it to review.',16,1,@StaleN,@StaleWhat);
            RETURN 1;
        END
    END
    DECLARE @rc INT;
    EXEC @rc = payroll.usp_PayrollRun_SendToReview @PayrollRunId = @PayrollRunId, @ActedByUserId = @ActedByUserId;
    RETURN ISNULL(@rc, 0);
END;
GO

/* ------------------------- 4. Approve: the snapshot refusal says only what is known (edited in place) ------------------------- */
/* 128's body, hash-checked above: one statement is replaced. A text that already carries 'script 130' is this script's own. */
DECLARE @d NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('payroll.usp_PayrollRun_Approve'));
DECLARE @old NVARCHAR(400) = N'BEGIN RAISERROR(''The run was regenerated after you opened it - a line was edited or a pay basis changed. Open it again, check it, then approve.'',16,1); RETURN 1; END';
DECLARE @new NVARCHAR(400) = N'BEGIN RAISERROR(''The run was regenerated after you opened it. Open it again, check it, then approve.'',16,1); RETURN 1; END   /* script 130: no reason claimed */';
IF CHARINDEX(N'script 130', @d) = 0
BEGIN
    /* the module's own header (126's finder skips comments and strings), "CREATE <spaces> PROCEDURE", becomes ALTER */
    DECLARE @at INT = security.fn_FullAccess_HeaderAt(@d, N'payroll.usp_PayrollRun_Approve');
    IF @at = 0 OR (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @old, N''))) / DATALENGTH(@old) <> 1
    BEGIN
        RAISERROR('130_pay_basis_polish.sql: payroll.usp_PayrollRun_Approve has no header of its own, or does not hold the sentence to replace exactly once. Nothing more was applied.', 16, 1);
        SET NOEXEC ON;
    END
    ELSE
    BEGIN
        SET @d = STUFF(REPLACE(@d, @old, @new), @at, 6, N'ALTER');
        EXEC sys.sp_executesql @d;
        PRINT 'payroll.usp_PayrollRun_Approve: the sentence of a run regenerated after the list was read, edited in place';
    END
END
ELSE PRINT 'payroll.usp_PayrollRun_Approve: already edited by this script';
GO

/* ------------------------- 5. the run's people, their pay basis and what would hold them back ------------------------- */
CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_GetPeople
    @PayrollRunId INT, @AsOfDate DATE = NULL,
    @ViewerUserId INT = NULL      -- the reader: IsViewerOwn marks the row that pays them
AS
BEGIN
    SET NOCOUNT ON;
    /* script 130: one row per person a PRIMARY run pays (none for a supplemental): their branch at the period's end, their
       pay basis in the run (their own or the run's) with the reason of their own, their payslip once generated, and the
       readiness counts of their month (attendance.fn_PayrollReadinessByPerson) - what would refuse Generate if they were
       paid by attendance. The run page lists them before the first Generate, and the Change dialog warns from it.
       IsViewerOwn, last: the row pays the person reading, so the page offers no change of it unless they hold every
       permission (the Owner and the Admin, who then see the red note of their own pay), as on the payslips. */
    DECLARE @End DATE = (SELECT PeriodEnd FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId AND RunType = 'Primary');
    SELECT p.EmployeeId, p.EmployeeName, b.Name AS BranchName, p.Basis, p.IsOwn, eb.Reason AS OwnReason, ps.PayslipId,
           p.CountedUpTo, p.UnprocessedPunches, p.OpenAnomalies, p.PendingCorrections, p.RosteredDaysWithNoRecord,
           p.UndecidedExitVariances, p.UndecidedAnomalies, p.UndecidedUnrosteredDays, p.UnrosteredDaysBlock, p.IsReady,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = @ViewerUserId THEN 1 ELSE 0 END AS BIT) AS IsViewerOwn
    FROM attendance.fn_PayrollReadinessByPerson(@PayrollRunId, @AsOfDate) p
    JOIN hr.EMPLOYEE e ON e.EmployeeId = p.EmployeeId
    LEFT JOIN hr.BRANCH b ON b.BranchId = hr.fn_EmployeeBranchOn(p.EmployeeId, @End)
    LEFT JOIN payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb ON eb.PayrollRunId = @PayrollRunId AND eb.EmployeeId = p.EmployeeId
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = @PayrollRunId AND ps.EmployeeId = p.EmployeeId
    ORDER BY p.EmployeeName, p.EmployeeId;
END;
GO

PRINT N'130_pay_basis_polish.sql: who holds a run back named, a run out of date not sent to review, the snapshot sentence of Approve, the run''s people before Generate.';
GO
