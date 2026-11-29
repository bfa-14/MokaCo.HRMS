/* ============================================================================
   128_pay_basis_and_line_edits.sql - FULL SALARY OR ATTENDANCE, AND PAYSLIP LINES EDITED BY HAND BEFORE THE OWNER APPROVES.

   THE OWNER'S WORDS (29 November 2026): a month can be paid on full salary instead of by attendance, for everybody or for
   some people; "make everything editable even if calculated but always saves the edited value"; "at all the time the
   admin and owner have the full access and permissions for everything"; the last approval of the salaries is the Owner's.

   1. PAY BASIS. A primary run has a pay basis: Attendance (the default - every run before this script) or Full salary
      (payroll.PAYROLL_RUN_BASIS; no row = Attendance). Each person can be set the other way in that run
      (payroll.PAYROLL_RUN_EMPLOYEE_BASIS); payroll.fn_PayBasis_ForRun holds the rule COALESCE(person, run, Attendance).
      Full salary switches off five parts of the generator: B (unpaid leave), C (sick-pay tiers), D (short days and
      absences), the unpaid public holiday line and D3 (exit permissions beyond the balance). Everything else stays:
      proration by hire and termination date, overtime, holiday work, tips, expenses, adjustments, settlements, the leave
      payout, NSSF, income tax and advances. The days of a full-salary month still count in the year's sick-pay bands.
      - A run can be created on full salary while attendance is not ready (payroll.usp_PayBasis_CreateRun wraps
        usp_PayrollRun_Create, whose body is not touched). Generate and Approve ask readiness PER RUN
        (attendance.fn_PayrollReadinessForRun, a copy of 124's fn_PayrollReadiness that leaves out people on full salary);
        Create, the create panel and the attendance pages still ask for the whole company.
      - A supplemental run has no pay basis (it pays signed adjustments only).
   2. LINES EDITED BY HAND. Any line of a Draft or Review run, primary or supplemental, can be edited, set to 0, taken
      back, or added. Edits live in payroll.PAYSLIP_LINE_EDIT, addressed by the line's stable key (run, employee,
      SourceType, SourceId, component type, currency) - never by PayslipLineId, which every generation renumbers.
      Generate re-applies them every time and writes the FINAL figure into PAYSLIP_LINE (script 127 posts what is there);
      for a supplemental, payroll.usp_LineEdit_ApplySupplemental applies them right after production's generator, in the
      API's transaction. NSSF and income tax are recomputed from the edited lines unless their own line was edited.
      - An edited value is never cut by the deduction cap and never recomputed; its unit rate is dropped. NO UPPER LIMIT
        (the owner's rule): a tip above what was distributed, an expense above what was approved, an advance instalment
        above what is still owed are paid as edited; approval repays an advance to 0 and no further (the rest is a plain
        deduction), stamps the expense reimbursed, and leaves the tips record as distributed. The Approve dialog marks
        each such line in red with its sentence. Approval keeps the record's figure as it stood then
        (PAYSLIP_LINE_EDIT.SourceLimitAtApproval): the record of changes still says how far above it a line went after
        the advance was repaid, and the cost sent to SIS (script 127's payroll.usp_SisPosting_Costs, redefined here)
        counts the part of a tip or an expense above its record as pay - company money no record covers - and the part
        of an instalment above what was still owed as a plain deduction.
      - An edit to 0 KEEPS a 0.00 line for a Salary, Adjustment or Separation line (their record is settled at approval as
        paid at 0: the adjustment cancelled for good, that part of the settlement waived, unused leave closed); it REMOVES
        every other line (an expense claim, an advance instalment, a leave payout then waits for the next run).
      - Lines added by hand are SourceType 'Manual' (SourceId = the edit's id), USD or LBP; the types paid from their own
        record (advance, expense, tips, leave payout and deduction, unused leave, indemnity) cannot be added. NSSF and
        income tax lines can be added on a primary only where none was computed (a statutory edit, never a second line).
      - An edit whose computed figure moves after it was made (a raise added later, days derived again...) reads 'Changed'
        and Approve refuses until HR keeps it (saves it again) or takes it back. ComputedAtEdit is the figure the editor
        decided against; for a capped deduction or a net-capped advance Save cannot know it, and the next Generate that
        applies the edit records it (the regenerate straight after the save, in the normal path).
      - An edit that no longer matches a line (the leave was withdrawn, the person was set to full salary) is kept, shown
        as not applied, never written into the payslip's notes, and never blocks approval.
   3. RULES FOR BOTH. Every change needs a reason (400 characters at most), is logged in payroll.PAYROLL_EDIT_LOG (insert
      only: a trigger refuses every change or delete while the run exists) and is allowed only while the run is a Draft
      or in Review. Who made it must be known (a NULL user is refused). Nobody changes their own pay - except the Owner and
      the Admin, who hold every permission (script 126); every change made by the person the payslip pays is marked red
      for the Owner. The permissions are PAYROLL_BASIS_SET and PAYROLL_LINE_EDIT (given to the HR role here; the Owner and
      the Admin hold them through 126), asked with security.fn_UserHasPermission. The API regenerates the run straight
      after each change; fingerprints ('Basis', 'LineEdits' in payroll.fn_PayslipInputs) make a change that was not
      regenerated read as out of date.
   4. APPROVE (still the Owner's alone) refuses a run regenerated after the Owner's list of changes was read
      (@ExpectedGeneratedAt, which the API sends as DATETIME2), a change saved after the last generation, and an edit to
      confirm. The employee's own payslip shows the final figures only, and one neutral sentence when the pay basis is not
      plain attendance.

   NOTES. The day rate still comes from the salary record, so an edited BASIC does not re-price the deductions, overtime or
   the leave payout. A leave payout line flips between LEAVE_PAYOUT and LEAVE_DEDUCTION when the balance changes sign: its
   edit then reads as not applied. The statutory report's wage base gets the manual lines in the base and the
   exit-permission deductions from payroll.usp_LineEdit_GetExtraBase (the API adds them; past runs included).

   ONE LOCK ORDER: every payroll writer locks the run row first, then its payslips. Production's supplemental generator is
   preceded by payroll.usp_LineEdit_LockRun in the API's transaction; script 124's hr.usp_Employee_SetExempt is EDITED IN
   PLACE (a block marked 'script 128 (lock order)' after its employee lock); both took the payslips first and could
   deadlock with a save or a Generate. That procedure holds two of script 126's checks, so the edit is followed by
   EXEC security.usp_FullAccess_Align, as 124 and 125 end (MOKACO_HANDOFF.md §11 trap 38). The run's full salary is red
   for the Owner only when the person who set it is paid by the run and gained from it (payroll.fn_PayBasis_FullWaives);
   otherwise a grey note says they are paid by it too.

   REDEFINED FROM THE LIVE TEXT (hash-guarded below; every change in them is marked 'script 128'):
   payroll.usp_PayrollRun_Generate (117), payroll.fn_PayslipInputs (103), payroll.usp_PayrollRun_AssertReady (108),
   payroll.usp_PayrollRun_Approve (124), payroll.usp_SisPosting_Costs (127; its text never carries 127's own words for its
   procedures, so running 127 again after this script stops with nothing applied instead of putting back its version
   without the split above). Read, not redefined:
   attendance.fn_PayrollReadiness (124, copied per run), payroll.usp_PayrollRun_GenerateSupplemental (production's, its
   totals copied), payroll.usp_PayrollRun_Create.
   A later script that redefines one of the five starts from THIS body (deploy/check-scripts.sql reads 'script 128' in
   them), and a change to attendance.fn_PayrollReadiness must be copied into attendance.fn_PayrollReadinessForRun.
   Running this script again accepts only the version it was written from or its OWN body of each of the five (two
   hashes each): a later script's version is never overwritten, even one that kept the words 'script 128'.

   MARKER for the deploy guard: payroll.usp_LineEdit_GetForPayslip - the last object the script creates.
   Needs 103, 108, 117, 124, 126 and 127 (they are applied before it, in number order). Idempotent.
   Apply: sqlcmd -C -I -b -d <database> -i docs/128_pay_basis_and_line_edits.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ------------------------- the scripts this one is built on ------------------------- */
IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NULL OR OBJECT_ID('security.fn_UserHasPermission') IS NULL
   OR OBJECT_ID('security.fn_UserHasFullAccess') IS NULL OR OBJECT_ID('report.usp_Report_WorkedTime_PunchDaysByShift') IS NULL
   OR OBJECT_ID('attendance.usp_PayrollReadiness_Get') IS NULL OR OBJECT_ID('payroll.fn_RunEmployees') IS NULL
   OR OBJECT_ID('payroll.usp_SisPosting_GetForRun') IS NULL
BEGIN
    RAISERROR('128 needs scripts 103, 108, 117, 124, 126 and 127 (payroll.fn_RunEmployees, attendance.usp_PayrollReadiness_Get, report.usp_Report_WorkedTime_PunchDaysByShift, hr.usp_Employee_SetExempt, security.fn_UserHasPermission, payroll.usp_SisPosting_GetForRun). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ------------------------- a new name that already exists must be this script's own (trap 24) ------------------------- */
DECLARE @foreign NVARCHAR(MAX) = NULL;
SELECT @foreign = STRING_AGG(n.Name, N', ')
FROM (VALUES (N'payroll.PAYROLL_RUN_BASIS', N'PayBasis'), (N'payroll.PAYROLL_RUN_EMPLOYEE_BASIS', N'Basis'),
             (N'payroll.PAYSLIP_LINE_EDIT', N'InStatutoryBase'), (N'payroll.PAYROLL_EDIT_LOG', N'OldBasis'),
             (N'payroll.tr_PAYROLL_EDIT_LOG_KeepForever', NULL), (N'payroll.fn_PayBasis_ForRun', NULL),
             (N'attendance.fn_PayrollReadinessForRun', NULL), (N'payroll.usp_PayBasis_CreateRun', NULL),
             (N'payroll.usp_PayBasis_SetRun', NULL), (N'payroll.usp_PayBasis_SetEmployee', NULL), (N'payroll.usp_PayBasis_GetForPayslip', NULL),
             (N'payroll.usp_LineEdit_Save', NULL), (N'payroll.usp_LineEdit_Add', NULL), (N'payroll.usp_LineEdit_Revert', NULL),
             (N'payroll.usp_LineEdit_ApplySupplemental', NULL), (N'payroll.usp_LineEdit_FindPayslip', NULL),
             (N'payroll.usp_LineEdit_GetMarks', NULL), (N'payroll.usp_LineEdit_GetExtraBase', NULL),
             (N'payroll.usp_LineEdit_GetForRun', NULL), (N'payroll.fn_LineEdit_ForRun', NULL), (N'payroll.fn_LineEdit_SourceLimit', NULL),
             (N'payroll.usp_LineEdit_LockRun', NULL), (N'payroll.fn_PayBasis_FullWaives', NULL), (N'payroll.usp_PayBasis_GetFullRuns', NULL),
             (N'payroll.usp_LineEdit_GetForPayslip', NULL)) n(Name, OwnColumn)
WHERE OBJECT_ID(n.Name) IS NOT NULL
  AND CASE WHEN n.OwnColumn IS NOT NULL
               THEN IIF(OBJECTPROPERTY(OBJECT_ID(n.Name), 'IsUserTable') = 1 AND COL_LENGTH(n.Name, n.OwnColumn) IS NOT NULL
                        AND COL_LENGTH(n.Name, N'PayrollRunId') IS NOT NULL, 0, 1)
           WHEN ISNULL(OBJECT_DEFINITION(OBJECT_ID(n.Name)), N'') LIKE N'%script 128%' THEN 0
           ELSE 1 END = 1;
IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('128_pay_basis_and_line_edits.sql: this database already has object(s) with a name this script uses, which it did not create: %s. Nothing was applied.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ------------------------- the redefined (and copied) objects are the versions this script was written from -------------------------
   Hashes: SHA-256 of the live text without carriage returns, measured on a copy of the stand-in after scripts 124-127
   (they equal the repository's bodies). On a re-run a redefined object may also hold THIS script's own body (Own128,
   measured on the same copy after this script): any other text - a later script's version that kept the words
   'script 128' included - stops the script, so running it again never overwrites a later change. The two objects only
   read (fn_PayrollReadiness, copied per run, and production's supplemental generator, whose totals are copied) have no
   such escape.
   The supplemental generator has two known versions: the repository's (the stand-in's, by its hash) and the one the live
   server really holds, an older one the repository never had (29 Nov 2026: same parameters, no employer-cost totals, a
   note on every payslip). The live one is recognised by two texts of its own (Alt1, Alt2); this script only adds lines
   to the payslips it makes and totals them again with the repository's statements, which give the same figures. */
DECLARE @stale NVARCHAR(MAX) = NULL;
DECLARE @g TABLE (Obj NVARCHAR(128) NOT NULL, FromScript VARCHAR(12) NOT NULL, Params NVARCHAR(400) NOT NULL,
                  Text1 NVARCHAR(200) NOT NULL, Text2 NVARCHAR(200) NULL, Hash VARBINARY(32) NULL, Redefined BIT NOT NULL,
                  Own128 VARBINARY(32) NULL, Alt1 NVARCHAR(200) NULL, Alt2 NVARCHAR(200) NULL);
INSERT INTO @g (Obj, FromScript, Params, Text1, Text2, Hash, Redefined) VALUES
 (N'payroll.usp_PayrollRun_Generate', '117', N'|@PayrollRunId|@ActedByUserId|@AsOfDate|',
     N'%script 117: THE HOURS OF A DAY COME FROM THE SHIFTS%', N'%QA3 PAY-5: what every payslip was computed from%',
     0xC5A6E8FAF0E3FB9BF44AE86F1BA29F5A9BC69BEBFB47626A0D933E001FA24A17, 1),
 (N'payroll.fn_PayslipInputs', '103', N'|@PayrollRunId|@EmployeeId|',
     N'%what a payslip was computed from%', N'%EMPLOYEE_SHIFT_PATTERN%',
     0xF979628DBB3154C22C36FCD0313C2F5523A2D004218575CABEC6988A38C371AF, 1),
 (N'payroll.usp_PayrollRun_AssertReady', '108', N'|@PeriodYearMonth|@AsOfDate|@PayrollRunId|',
     N'%undecided anomal%', N'%OffRosterBlocksPayrollFrom covers the period%',
     0x2ACE4DC97B7684315A55870F38EA818C285B83BBD0F7F5907A5FF47DE68A1A57, 1),
 (N'payroll.usp_PayrollRun_Approve', '124', N'|@PayrollRunId|@ActedByUserId|@AllowEarlyLock|@AsOfDate|@ExpectedGeneratedAt|',
     N'%script 124%', N'%AN ADJUSTMENT IS PAID ONCE%',
     0xA31106B544F78BEFE8C25EE9E8E04D6C99DB6F1494D17B160A4E3B7D7BFBAA8E, 1),
 (N'payroll.usp_SisPosting_Costs', '127', N'|@PayrollRunId|@Part|',
     N'%script 127%', N'%RefundsUsd%',
     0xC6567E7FEE781BF018789701CCD08699EB195EC2E2304527CF7F04289ECC83E6, 1),
 (N'attendance.fn_PayrollReadiness', '124', N'|@PeriodYearMonth|@AsOfDate|',
     N'%script 124%', N'%UndecidedUnrosteredDays%',
     0x5A1FCBAF6A7B057853684232307AC94B289273E02AE735B14121A5ED979ED33F, 0),
 (N'payroll.usp_PayrollRun_GenerateSupplemental', 'production', N'|@PayrollRunId|@ActedByUserId|',
     N'%totals per currency, comparable net, warnings%', N'%unconsumed adjustment targeting the period%',
     0xBA4E3AC6D9B8D2160B5B60D3513C1B4675516CBD28D88C2CDCA3338E3BD57657, 0),
 (N'payroll.usp_PayrollRun_Create', '124', N'|@PeriodYearMonth|@CreatedByUserId|@Notes|@RunType|@AsOfDate|',
     N'%usp_PayrollRun_AssertReady @PeriodYearMonth = @PeriodYearMonth%', N'%script 124%', NULL, 0);
/* this script's own bodies (the -- OWN128 -- values are measured after every change to one of them) */
/* the live server's own supplemental generator (see above) */
UPDATE @g SET Alt1 = N'%/* totals + comparable net (same shape as the primary) */%',
              Alt2 = N'%Off-cycle payment. Statutory contributions are not computed on supplemental runs.%'
WHERE Obj = N'payroll.usp_PayrollRun_GenerateSupplemental';
UPDATE g SET Own128 = o.H
FROM @g g JOIN (VALUES
 (N'payroll.usp_PayrollRun_Generate',     0xB024A47EC8952C6F01E3729D9673D769386DF968ED13DBFC2B5292420CCDAF51 /* OWN128 Generate */),
 (N'payroll.fn_PayslipInputs',            0x3EF1A8C0E527B05BB86A24CAF6B947EF5804AF698677EE5589E15B39E36BBF44 /* OWN128 fn_PayslipInputs */),
 (N'payroll.usp_PayrollRun_AssertReady',  0x10A4A3EEB31589FA37B1566FA1EA19CFBB1A5E7F98203264C6A2A4CD2BD775A4 /* OWN128 AssertReady */),
 (N'payroll.usp_PayrollRun_Approve',      0xAB163556260A3438E898AB4FA4BBC1124B614283F7EC69D0F56AB33C70FC0520 /* OWN128 Approve */),
 (N'payroll.usp_SisPosting_Costs',        0x096BF95225B772515810D97D3CCB9F1E39AAFAD142BE6148F32B7AD350ACFB15 /* OWN128 SisPosting_Costs */)) o(Obj, H) ON o.Obj = g.Obj;

/* this script's own body passes as it is (its cost reader no longer says "script 127", on purpose: running 127 again
   then refuses that procedure as somebody else's instead of putting back the version without 128's split) */
SELECT @stale = STRING_AGG(CONCAT(g.Obj, N' (script ', g.FromScript, N')'), N', ')
FROM @g g
WHERE OBJECT_ID(g.Obj) IS NULL
   OR EXISTS (SELECT 1 FROM sys.parameters p WHERE p.object_id = OBJECT_ID(g.Obj) AND p.parameter_id > 0
              AND CHARINDEX(N'|' + p.name + N'|', g.Params) = 0)
   OR (NOT (g.Redefined = 1 AND HASHBYTES('SHA2_256', REPLACE(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), NCHAR(13), N'')) = g.Own128)
       AND NOT (g.Alt1 IS NOT NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') LIKE g.Alt1
                AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') LIKE g.Alt2)
       AND (ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') NOT LIKE g.Text1
            OR (g.Text2 IS NOT NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), N'') NOT LIKE g.Text2)
            OR (g.Hash IS NOT NULL AND HASHBYTES('SHA2_256', REPLACE(OBJECT_DEFINITION(OBJECT_ID(g.Obj)), NCHAR(13), N'')) <> g.Hash)));

/* script 124's hr.usp_Employee_SetExempt is EDITED IN PLACE (section 10c): the statement its block goes after must be
   there exactly once, unless the block is already in (a re-run) */
IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL
   AND CHARINDEX(N'script 128 (lock order)', OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt'))) = 0
   AND (DATALENGTH(OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt')))
        - DATALENGTH(REPLACE(OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt')),
                             N'FROM hr.EMPLOYEE WITH (UPDLOCK, HOLDLOCK) WHERE EmployeeId = @EmployeeId;', N'')))
       / DATALENGTH(N'FROM hr.EMPLOYEE WITH (UPDLOCK, HOLDLOCK) WHERE EmployeeId = @EmployeeId;') <> 1
    SET @stale = CONCAT(@stale, CASE WHEN @stale IS NULL THEN N'' ELSE N', ' END,
                        N'hr.usp_Employee_SetExempt (script 124: the employee lock its block goes after)');

/* the two table functions return exactly the columns their readers select */
IF (SELECT COUNT(*) FROM sys.columns WHERE object_id = OBJECT_ID('payroll.fn_PayslipInputs')) <> 3
   OR EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('payroll.fn_PayslipInputs')
              AND name NOT IN (N'Source', N'RowsCount', N'Fingerprint'))
   OR (SELECT COUNT(*) FROM sys.columns WHERE object_id = OBJECT_ID('attendance.fn_PayrollReadiness')) <> 14
   OR EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('attendance.fn_PayrollReadiness')
              AND name NOT IN (N'PeriodYearMonth', N'PeriodStart', N'PeriodEnd', N'UnprocessedPunches', N'UnresolvedPinPunches',
                               N'OpenAnomalies', N'PendingCorrections', N'RosteredDaysWithNoRecord', N'UndecidedExitVariances',
                               N'UndecidedAnomalies', N'IsReady', N'CountedUpTo', N'UndecidedUnrosteredDays', N'UnrosteredDaysBlock'))
    SET @stale = CONCAT(@stale, CASE WHEN @stale IS NULL THEN N'' ELSE N', ' END,
                        N'a column of payroll.fn_PayslipInputs or attendance.fn_PayrollReadiness');

IF NULLIF(@stale, N'') IS NOT NULL
BEGIN
    RAISERROR('128_pay_basis_and_line_edits.sql: the live copy of %s is not the version this script was written from (a parameter it does not know, a text it looks for is missing, or the text differs): production holds a change the repository does not have. Merge by hand into this script; nothing was applied.', 16, 1, @stale);
    SET NOEXEC ON;
END
GO

/* ------------------------- the tables (nothing is added to a production table) -------------------------
   Every table cascades from its run: a test reset deletes runs, and run ids can be reused. EmployeeId and
   ComponentTypeId are soft references (no foreign key), so resetting employees is never blocked. */
IF OBJECT_ID('payroll.PAYROLL_RUN_BASIS') IS NULL
BEGIN
    CREATE TABLE payroll.PAYROLL_RUN_BASIS (                          -- no row = Attendance (every run before 128)
        PayrollRunId INT NOT NULL CONSTRAINT PK_PAYROLL_RUN_BASIS PRIMARY KEY
                     CONSTRAINT FK_PAYROLL_RUN_BASIS_Run REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
        PayBasis     VARCHAR(12)   NOT NULL CONSTRAINT CK_PAYROLL_RUN_BASIS_Basis CHECK (PayBasis IN ('Attendance','Full')),
        Reason       NVARCHAR(400) NOT NULL,
        SetByUserId  INT           NULL,
        SetAtUtc     DATETIME2(7)  NOT NULL CONSTRAINT DF_PAYROLL_RUN_BASIS_At DEFAULT SYSUTCDATETIME());
    PRINT 'payroll.PAYROLL_RUN_BASIS created';
END
GO
IF OBJECT_ID('payroll.PAYROLL_RUN_EMPLOYEE_BASIS') IS NULL
BEGIN
    CREATE TABLE payroll.PAYROLL_RUN_EMPLOYEE_BASIS (                 -- a person paid the other way in one run
        PayrollRunId INT NOT NULL CONSTRAINT FK_PAYROLL_RUN_EMPLOYEE_BASIS_Run REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
        EmployeeId   INT NOT NULL,
        Basis        VARCHAR(12)   NOT NULL CONSTRAINT CK_PAYROLL_RUN_EMPLOYEE_BASIS_Basis CHECK (Basis IN ('Attendance','Full')),
        Reason       NVARCHAR(400) NOT NULL,
        SetByUserId  INT           NULL,
        SetAtUtc     DATETIME2(7)  NOT NULL CONSTRAINT DF_PAYROLL_RUN_EMPLOYEE_BASIS_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_PAYROLL_RUN_EMPLOYEE_BASIS PRIMARY KEY (PayrollRunId, EmployeeId));
    PRINT 'payroll.PAYROLL_RUN_EMPLOYEE_BASIS created';
END
GO
IF OBJECT_ID('payroll.PAYSLIP_LINE_EDIT') IS NULL
BEGIN
    CREATE TABLE payroll.PAYSLIP_LINE_EDIT (                          -- the CURRENT edits; taking one back deletes its row
        LineEditId      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PAYSLIP_LINE_EDIT PRIMARY KEY,
        PayrollRunId    INT NOT NULL CONSTRAINT FK_PAYSLIP_LINE_EDIT_Run REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
        EmployeeId      INT NOT NULL,
        IsAdded         BIT NOT NULL,
        SourceType      VARCHAR(20) NOT NULL,          -- the computed line's; 'Manual' for an added line
        SourceId        INT NULL,                      -- the computed line's; NULL for an added line (its line carries LineEditId)
        ComponentTypeId INT NOT NULL,
        CurrencyCode    CHAR(3) NOT NULL,
        NewAmount       DECIMAL(18,2) NOT NULL CONSTRAINT CK_PAYSLIP_LINE_EDIT_Amount CHECK (NewAmount >= 0),
        InStatutoryBase BIT NULL,                      -- added lines only: the line counts for NSSF and income tax
        Label           NVARCHAR(200) NULL,            -- added lines only: the line's note (the employee reads it)
        Reason          NVARCHAR(400) NOT NULL,
        EditedByUserId  INT NULL,                      -- the procedures refuse a NULL user; NULL only for a user deleted later
        EditedAtUtc     DATETIME2(7) NOT NULL CONSTRAINT DF_PAYSLIP_LINE_EDIT_At DEFAULT SYSUTCDATETIME(),   -- set again by every save
        ComputedAtEdit  DECIMAL(18,2) NULL,            -- the computed figure the editor decided against (NULL = the next Generate sets it)
        ComputedAmount  DECIMAL(18,2) NULL,            -- written by Generate: what it computed under the edit (NULL = nothing computed)
        AppliedGeneratedAt DATETIME2(7) NULL,          -- written by Generate: = PAYROLL_RUN.GeneratedAt while the edit is applied
        SourceLimitAtApproval DECIMAL(18,2) NULL,      -- written by Approve: the record's own figure then (tips distributed,
                                                       -- expense approved, advance still owed), before approval repays it
        CONSTRAINT CK_PAYSLIP_LINE_EDIT_Kind CHECK (
            (IsAdded = 1 AND SourceType = 'Manual' AND SourceId IS NULL AND NewAmount > 0 AND InStatutoryBase IS NOT NULL)
         OR (IsAdded = 0 AND SourceType <> 'Manual' AND InStatutoryBase IS NULL AND Label IS NULL)));
    CREATE UNIQUE INDEX UX_PAYSLIP_LINE_EDIT_Key ON payroll.PAYSLIP_LINE_EDIT
        (PayrollRunId, EmployeeId, SourceType, SourceId, ComponentTypeId, CurrencyCode) WHERE IsAdded = 0;
    CREATE INDEX IX_PAYSLIP_LINE_EDIT_Run ON payroll.PAYSLIP_LINE_EDIT (PayrollRunId, EmployeeId);
    PRINT 'payroll.PAYSLIP_LINE_EDIT created';
END
GO
IF COL_LENGTH('payroll.PAYSLIP_LINE_EDIT', 'SourceLimitAtApproval') IS NULL      -- a test copy made by an earlier build of this script
    ALTER TABLE payroll.PAYSLIP_LINE_EDIT ADD SourceLimitAtApproval DECIMAL(18,2) NULL;
GO
IF OBJECT_ID('payroll.PAYROLL_EDIT_LOG') IS NULL
BEGIN
    CREATE TABLE payroll.PAYROLL_EDIT_LOG (                           -- insert-only: every pay basis change and line edit
        EditLogId       INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PAYROLL_EDIT_LOG PRIMARY KEY,
        PayrollRunId    INT NOT NULL CONSTRAINT FK_PAYROLL_EDIT_LOG_Run REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
        EmployeeId      INT NULL,                       -- NULL = the run itself (its pay basis)
        Kind            VARCHAR(12) NOT NULL CONSTRAINT CK_PAYROLL_EDIT_LOG_Kind CHECK (Kind IN ('RunBasis','EmpBasis','Line')),
        [Action]        VARCHAR(12) NOT NULL CONSTRAINT CK_PAYROLL_EDIT_LOG_Action
                        CHECK ([Action] IN ('Set','Cleared','Edited','Confirmed','Added','Changed','Removed','Reverted')),
        LineEditId      INT NULL,
        ComponentTypeId INT NULL,
        ComponentName   NVARCHAR(120) NULL,
        SourceType      VARCHAR(20) NULL,
        SourceId        INT NULL,
        CurrencyCode    CHAR(3) NULL,
        OldAmount       DECIMAL(18,2) NULL,
        NewAmount       DECIMAL(18,2) NULL,             -- NULL on a revert = back to the computed figure
        OldBasis        VARCHAR(12) NULL,
        NewBasis        VARCHAR(12) NULL,               -- NULL = back to the run's pay basis
        Reason          NVARCHAR(400) NOT NULL,
        ActedByUserId   INT NULL,
        ActedAtUtc      DATETIME2(7) NOT NULL CONSTRAINT DF_PAYROLL_EDIT_LOG_At DEFAULT SYSUTCDATETIME());   -- (7): compared with GeneratedAt
    CREATE INDEX IX_PAYROLL_EDIT_LOG_Run ON payroll.PAYROLL_EDIT_LOG (PayrollRunId, ActedAtUtc);
    PRINT 'payroll.PAYROLL_EDIT_LOG created';
END
GO
CREATE OR ALTER TRIGGER payroll.tr_PAYROLL_EDIT_LOG_KeepForever ON payroll.PAYROLL_EDIT_LOG AFTER UPDATE, DELETE AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: insert-only while its run exists. Deleting the run (a test reset) takes its log with it: the cascade
       fires this AFTER the run row is gone. (An INSTEAD OF trigger is not allowed on a table with a cascading key.) */
    IF NOT EXISTS (SELECT 1 FROM deleted) RETURN;
    IF EXISTS (SELECT 1 FROM inserted)
       OR EXISTS (SELECT 1 FROM deleted d JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = d.PayrollRunId)
        THROW 50128, N'The record of payroll changes is kept for good: its rows are never changed or deleted.', 1;
END;
GO

/* ------------------------- the two permissions -------------------------
   Given to the HR role in the run that creates the code (script 127's pattern), and only then: a role page edit made
   later is never undone by running the script again. The Owner and the Admin hold every permission through script 126.
   Done here, in a script batch, so no procedure of this script reads role grants (126's sweep reads module texts). */
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'PAYROLL_BASIS_SET')
BEGIN
    INSERT INTO security.PERMISSION (Code, Name, Module)
    VALUES ('PAYROLL_BASIS_SET', N'Choose attendance or full salary for a payroll run and for each employee', 'Payroll');
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r JOIN security.PERMISSION p ON p.Code = 'PAYROLL_BASIS_SET'
    WHERE r.Name = N'HR'
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('permission PAYROLL_BASIS_SET created, given to ', @@ROWCOUNT, ' role(s) (HR; the Owner and the Admin hold every permission)');
END
ELSE PRINT 'permission PAYROLL_BASIS_SET already there (who holds it is left as it is)';
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'PAYROLL_LINE_EDIT')
BEGIN
    INSERT INTO security.PERMISSION (Code, Name, Module)
    VALUES ('PAYROLL_LINE_EDIT', N'Edit, add and remove payslip lines before the Owner approves', 'Payroll');
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r JOIN security.PERMISSION p ON p.Code = 'PAYROLL_LINE_EDIT'
    WHERE r.Name = N'HR'
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('permission PAYROLL_LINE_EDIT created, given to ', @@ROWCOUNT, ' role(s) (HR; the Owner and the Admin hold every permission)');
END
ELSE PRINT 'permission PAYROLL_LINE_EDIT already there (who holds it is left as it is)';
GO

/* ------------------------- 1. the pay basis of every person in a run ------------------------- */
CREATE OR ALTER FUNCTION payroll.fn_PayBasis_ForRun (@PayrollRunId INT)
RETURNS TABLE
AS RETURN
    /* script 128: THE ONE RULE - the person's own basis in this run, else the run's, else Attendance (every run made before
       128, and every supplemental). IsOwn = 1 when the person has a row of their own. */
    SELECT e.EmployeeId,
           CAST(COALESCE(eb.Basis, rb.PayBasis, 'Attendance') AS VARCHAR(12)) AS Basis,
           CAST(IIF(eb.EmployeeId IS NULL, 0, 1) AS BIT) AS IsOwn
    FROM hr.EMPLOYEE e
    LEFT JOIN payroll.PAYROLL_RUN_BASIS rb ON rb.PayrollRunId = @PayrollRunId
    LEFT JOIN payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb ON eb.PayrollRunId = @PayrollRunId AND eb.EmployeeId = e.EmployeeId;
GO

/* ------------------------- 2. payroll readiness for ONE run: nobody on full salary in it counts ------------------------- */
/* script 128: a copy of attendance.fn_PayrollReadiness as script 124 left it - the same fourteen columns, the period taken
   from the run - in which every count leaves out the people whose pay basis in this run is Full (their attendance is
   not paid by it). The quarantined punches of a PIN still count unless the PIN belongs to such a person (or to somebody
   set to "No salary, attendance or roster"), and count 0 when nobody in the run is paid by attendance.
   A LATER SCRIPT THAT REDEFINES attendance.fn_PayrollReadiness MUST CHANGE THIS COPY TOO (128's guard and the qa3
   equality test hold the two together). Generate and Approve read this one through usp_PayrollRun_AssertReady. */
CREATE OR ALTER FUNCTION attendance.fn_PayrollReadinessForRun (@PayrollRunId INT, @AsOfDate DATE)
RETURNS TABLE
AS RETURN
WITH f AS (
    SELECT b.EmployeeId FROM payroll.fn_PayBasis_ForRun(@PayrollRunId) b WHERE b.Basis = 'Full'
), p AS (
    SELECT r.PeriodYearMonth, r.PeriodStart, r.PeriodEnd,
           DATEADD(DAY, -1, ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE))) AS Yesterday,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM payroll.fn_RunEmployees(@PayrollRunId) re
                                  WHERE NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = re.EmployeeId)) THEN 1 ELSE 0 END AS BIT) AS AnyByAttendance
    FROM payroll.PAYROLL_RUN r
    WHERE r.PayrollRunId = @PayrollRunId
), q AS (
    SELECT PeriodYearMonth, PeriodStart, PeriodEnd, CASE WHEN Yesterday < PeriodEnd THEN Yesterday ELSE PeriodEnd END AS UpTo, AnyByAttendance FROM p
), c AS (
    SELECT q.PeriodYearMonth, q.PeriodStart, q.PeriodEnd, q.UpTo,
        (SELECT COUNT(*) FROM attendance.RAW_DEVICE_LOG r
         WHERE r.IsProcessed = 0 AND r.EmployeeId IS NOT NULL AND CAST(r.PunchTimeUtc AS DATE) BETWEEN q.PeriodStart AND q.UpTo
           AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = r.EmployeeId AND x.IsExempt = 1)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = r.EmployeeId)) AS UnprocessedPunches,
        (SELECT COUNT(*) FROM attendance.DEVICE_PUNCH_QUARANTINE pq
         WHERE q.AnyByAttendance = 1
           AND CAST(pq.PunchTime AS DATE) BETWEEN q.PeriodStart AND q.UpTo
           AND NOT EXISTS (SELECT 1 FROM attendance.EMPLOYEE_DEVICE ed JOIN hr.EMPLOYEE x ON x.EmployeeId = ed.EmployeeId AND x.IsExempt = 1
                           WHERE ed.DeviceId = pq.DeviceId AND ed.EnrollPin = pq.EnrollPin)
           AND NOT EXISTS (SELECT 1 FROM attendance.EMPLOYEE_DEVICE ed JOIN f ON f.EmployeeId = ed.EmployeeId
                           WHERE ed.DeviceId = pq.DeviceId AND ed.EnrollPin = pq.EnrollPin)) AS UnresolvedPinPunches,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD a
         WHERE a.HasAnomaly = 1 AND a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = a.EmployeeId)) AS OpenAnomalies,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_CORRECTION cr
         JOIN attendance.ATTENDANCE_RECORD a ON a.AttendanceId = cr.AttendanceId
         WHERE cr.ApprovalStatus = 'Pending' AND a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = a.EmployeeId)) AS PendingCorrections,
        (SELECT COUNT(*) FROM attendance.SHIFT_ASSIGNMENT sa
         JOIN hr.EMPLOYEE e ON e.EmployeeId = sa.EmployeeId AND e.IsDeleted = 0 AND e.IsExempt = 0
         WHERE sa.WorkDate BETWEEN q.PeriodStart AND q.UpTo
           AND sa.WorkDate >= e.HireDate AND (e.TerminationDate IS NULL OR sa.WorkDate <= e.TerminationDate)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = sa.EmployeeId)
           AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                       WHERE rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate)
                         AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1)
                         AND rm.[Status] = 'Approved')
           AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                           WHERE a.EmployeeId = sa.EmployeeId AND a.WorkDate = sa.WorkDate)) AS RosteredDaysWithNoRecord,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_RECORD a
         WHERE a.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND a.ExitVarianceMinutes > 0 AND a.ExitVarianceDisposition IS NULL
           AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = a.EmployeeId AND x.IsExempt = 1)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = a.EmployeeId)) AS UndecidedExitVariances,
        (SELECT COUNT(*) FROM attendance.ATTENDANCE_ANOMALY an
         WHERE an.WorkDate BETWEEN q.PeriodStart AND q.UpTo AND an.Decision IS NULL AND NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = an.EmployeeId AND x.IsExempt = 1)
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = an.EmployeeId)) AS UndecidedAnomalies,
        (SELECT COUNT(*) FROM attendance.fn_UnrosteredDays(q.PeriodStart, q.UpTo) u
         WHERE u.IsDismissed = 0 AND payroll.fn_IsPeriodPaid(u.EmployeeId, u.WorkDate) = 0
           AND NOT EXISTS (SELECT 1 FROM f WHERE f.EmployeeId = u.EmployeeId)) AS UndecidedUnrosteredDays,
        CAST(CASE WHEN q.PeriodStart >= TRY_CAST(NULLIF(LTRIM(RTRIM((SELECT TOP 1 SettingValue FROM core.SETTING
                                                                    WHERE SettingKey = 'OffRosterBlocksPayrollFrom'))), N'') + N'-01' AS DATE)
                  THEN 1 ELSE 0 END AS BIT) AS UnrosteredDaysBlock
    FROM q
)
SELECT c.PeriodYearMonth, c.PeriodStart, c.PeriodEnd,
       c.UnprocessedPunches, c.UnresolvedPinPunches, c.OpenAnomalies, c.PendingCorrections,
       c.RosteredDaysWithNoRecord, c.UndecidedExitVariances, c.UndecidedAnomalies,
       CAST(CASE WHEN c.UnprocessedPunches = 0 AND c.UnresolvedPinPunches = 0 AND c.OpenAnomalies = 0 AND c.PendingCorrections = 0
                  AND c.RosteredDaysWithNoRecord = 0 AND c.UndecidedExitVariances = 0 AND c.UndecidedAnomalies = 0
                  AND (c.UndecidedUnrosteredDays = 0 OR c.UnrosteredDaysBlock = 0)
                 THEN 1 ELSE 0 END AS BIT) AS IsReady,
       c.UpTo AS CountedUpTo,
       c.UndecidedUnrosteredDays, c.UnrosteredDaysBlock
FROM c;
GO

/* ------------------------- 3. the readiness gate: per run for Generate and Approve ------------------------- */
/* The gate of Create, Generate and Approve (script 103): the two sentences it had, and between them the reason this
   script adds. The anomaly sentence stays first.
   script 128: with @PayrollRunId (Generate and Approve) the counts are the run's own - nobody on full salary in that
   run counts (attendance.fn_PayrollReadinessForRun); without it (Create) they are the company's, as before. */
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
    DECLARE @P CHAR(7) = @PeriodYearMonth, @UpToText VARCHAR(10) = CONVERT(VARCHAR(10), @UpTo, 23);
    IF @Undecided > 0
    BEGIN
        DECLARE @Plural VARCHAR(3) = CASE WHEN @Undecided = 1 THEN 'y' ELSE 'ies' END;
        RAISERROR('Attendance for %s has %d undecided anomal%s up to %s (late arrival, early departure or missing punch). Decide them in Attendance > Anomalies before running payroll.%s', 16, 1, @P, @Undecided, @Plural, @UpToText, @FullNote);
        RETURN 1;
    END
    /* 108: days somebody worked that the approved roster does not know, once setting OffRosterBlocksPayrollFrom covers the period */
    IF @Unrostered > 0 AND @UnrosteredBlock = 1
    BEGIN
        DECLARE @Days VARCHAR(4) = CASE WHEN @Unrostered = 1 THEN 'day' ELSE 'days' END;
        RAISERROR('Attendance for %s has %d %s with punches that the approved roster does not know and nobody has decided, up to %s. Decide them in Attendance > Daily attendance before running payroll.%s', 16, 1, @P, @Unrostered, @Days, @UpToText, @FullNote);
        RETURN 1;
    END
    IF @IsReady = 0
    BEGIN
        RAISERROR('Attendance for %s is not ready for payroll up to %s. Open the readiness check and clear the counts.%s', 16, 1, @P, @UpToText, @FullNote);
        RETURN 1;
    END
    RETURN 0;
END;

GO

/* ------------------------- 4. the fingerprints: the pay basis and the line edits ------------------------- */
/* ------------------------- 5. what a payslip was computed from (QA3 PAY-5 / REL-3 / ATT-11) -------------------------
   One fingerprint per SOURCE of one employee's payslip: a hash of the rows the generator reads, values only (a day that
   is reprocessed to the same figures does not count as a change; a row added, removed or changed does). Generate stores
   them; Approve and the run page compare them with the data as it stands. Pending requests are left out - they pay
   nothing - so only a change that can move money makes a run stale.
   script 128: two more sources, each present only when it says something - 'Basis' (the person's pay basis when it is
   not plain attendance, or the person has one of their own) and 'LineEdits' (HR's edits of this payslip). A run with
   neither has the same twelve rows as before, so applying 128 makes no open run stale. */
CREATE OR ALTER FUNCTION payroll.fn_PayslipInputs (@PayrollRunId INT, @EmployeeId INT)
RETURNS TABLE
AS RETURN
WITH r AS (SELECT PeriodStart, PeriodEnd, PeriodYearMonth, DATEFROMPARTS(YEAR(PeriodStart), 1, 1) AS YearStart
           FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId),
k AS (
    SELECT 'Employee' AS Source, CONCAT('E|', e.HireDate, '|', ISNULL(CONVERT(VARCHAR(10), e.TerminationDate, 23), '~'), '|', e.IsDeleted,
                                        '|', ISNULL(CONVERT(VARCHAR(12), e.PositionId), '~'), '|', ISNULL(CONVERT(VARCHAR(12), e.BranchId), '~')) AS K
    FROM hr.EMPLOYEE e WHERE e.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Employee', CONCAT('B|', h.EffectiveFrom, '|', h.BranchId) FROM hr.EMPLOYEE_BRANCH_HISTORY h WHERE h.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Salary', CONCAT(sc.SalaryComponentId, '|', sc.ComponentTypeId, '|', sc.Amount, '|', sc.CurrencyCode, '|', sc.EffectiveFrom,
                            '|', ISNULL(CONVERT(VARCHAR(10), sc.EffectiveTo, 23), '~'))
    FROM hr.SALARY_COMPONENT sc CROSS JOIN r WHERE sc.EmployeeId = @EmployeeId AND sc.EffectiveFrom <= r.PeriodEnd
    UNION ALL
    SELECT 'Attendance', CONCAT(a.WorkDate, '|', a.[Status], '|', ISNULL(CONVERT(VARCHAR(20), a.DayFraction), '~'), '|',
                                ISNULL(CONVERT(VARCHAR(20), a.ShortfallMinutes), '~'), '|', ISNULL(CONVERT(VARCHAR(20), a.StandardMinutes), '~'), '|',
                                ISNULL(CONVERT(VARCHAR(20), a.WorkedMinutes), '~'), '|', ISNULL(CONVERT(VARCHAR(20), a.OvertimeMinutes), '~'), '|',
                                ISNULL(CONVERT(VARCHAR(20), a.ExitUnpaidDays), '~'))
    FROM attendance.ATTENDANCE_RECORD a CROSS JOIN r WHERE a.EmployeeId = @EmployeeId AND a.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd
    UNION ALL
    SELECT 'Roster', CONCAT(sa.ShiftAssignmentId, '|', sa.WorkDate, '|', ISNULL(CONVERT(VARCHAR(12), sa.ShiftId), '~'), '|', sa.IsRestDay)
    FROM attendance.SHIFT_ASSIGNMENT sa CROSS JOIN r WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd
    UNION ALL
    /* the weekly pattern prices a leave day that has no roster row (script 99's hr.fn_LeaveDays) */
    SELECT 'Roster', CONCAT('P|', p.PatternId, '|', p.DayOfWeek, '|', p.IsRestDay, '|', p.IsActive)
    FROM attendance.EMPLOYEE_SHIFT_PATTERN p WHERE p.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Leave', CONCAT(lr.LeaveRequestId, '|', lr.LeaveTypeId, '|', lr.FromDate, '|', lr.ToDate, '|', ISNULL(CONVERT(VARCHAR(10), lr.ApprovedToDate, 23), '~'),
                           '|', ISNULL(CONVERT(VARCHAR(20), lr.DaysApproved), '~'), '|', ISNULL(CONVERT(VARCHAR(20), lr.DaysRequested), '~'),
                           '|', ISNULL(lr.HalfDay, '~'), '|', ISNULL(CONVERT(VARCHAR(1), lr.PaidSnapshot), '~'))
    FROM workflow.LEAVE_REQUEST lr
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId AND ri.[Status] = 'Approved'
    CROSS JOIN r
    WHERE lr.EmployeeId = @EmployeeId AND lr.FromDate <= r.PeriodEnd AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= r.YearStart
    UNION ALL
    SELECT 'Overtime', CONCAT(o.OvertimeRequestId, '|', o.WorkDate, '|', ISNULL(CONVERT(VARCHAR(12), o.ApprovedMinutes), '~'), '|', o.RateMultiplier)
    FROM workflow.OVERTIME_REQUEST o
    JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = o.RequestInstanceId AND ri.[Status] = 'Approved'
    CROSS JOIN r
    WHERE o.EmployeeId = @EmployeeId AND o.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd
    UNION ALL
    SELECT 'Tips', CONCAT(l.TipDistributionId, '|', l.CurrencyCode, '|', l.Amount)
    FROM workflow.TIP_DISTRIBUTION_LINE l
    JOIN workflow.TIP_DISTRIBUTION td ON td.TipDistributionId = l.TipDistributionId
    CROSS JOIN r
    WHERE l.EmployeeId = @EmployeeId AND td.FinalizedAt IS NOT NULL AND td.ShiftDate BETWEEN r.PeriodStart AND r.PeriodEnd
    UNION ALL
    SELECT 'Expenses', CONCAT(er.ExpenseReimbursementId, '|', er.Amount, '|', ISNULL(CONVERT(VARCHAR(30), er.ApprovedAmount), '~'), '|', er.CurrencyCode)
    FROM payroll.fn_RunExpenses(@PayrollRunId) x
    JOIN workflow.EXPENSE_REIMBURSEMENT er ON er.ExpenseReimbursementId = x.ExpenseReimbursementId
    WHERE x.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Adjustments', CONCAT(adj.PayrollAdjustmentId, '|', adj.ComponentTypeId, '|', adj.Amount, '|', adj.CurrencyCode)
    FROM payroll.fn_RunAdjustments(@PayrollRunId) x
    JOIN payroll.PAYROLL_ADJUSTMENT adj ON adj.PayrollAdjustmentId = x.PayrollAdjustmentId
    WHERE x.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Advances', CONCAT(a.SalaryAdvanceId, '|', a.RemainingAmount, '|', a.MonthlyDeduction, '|', a.CurrencyCode)
    FROM payroll.SALARY_ADVANCE a CROSS JOIN r
    WHERE a.EmployeeId = @EmployeeId AND a.IsSettled = 0 AND a.RemainingAmount > 0 AND a.FirstDeductionPeriod <= r.PeriodYearMonth
    UNION ALL
    SELECT 'Separation', CONCAT(s.SeparationId, '|', s.CurrencyCode, '|', s.LastWorkingDate, '|', ISNULL(CONVERT(VARCHAR(30), s.UnusedLeaveAmount), '~'),
                                '|', ISNULL(CONVERT(VARCHAR(30), s.IndemnityAmount), '~'), '|', ISNULL(CONVERT(VARCHAR(30), s.OtherDues), '~'),
                                '|', ISNULL(CONVERT(VARCHAR(30), s.Deductions), '~'), '|', ISNULL(CONVERT(VARCHAR(30), s.NoticePayAmount), '~'))
    FROM payroll.fn_RunSeparations(@PayrollRunId) x
    JOIN workflow.SEPARATION s ON s.SeparationId = x.SeparationId
    WHERE x.EmployeeId = @EmployeeId
    UNION ALL
    SELECT 'Payout', CONCAT(p.TerminationDate, '|', p.Balance) FROM payroll.fn_RunLeavePayouts(@PayrollRunId) p WHERE p.EmployeeId = @EmployeeId
    UNION ALL   /* script 128: the pay basis - only when it is not plain attendance, or the person has their own */
    SELECT 'Basis', CONCAT(ISNULL(pb.Basis, 'Attendance'), '|', CASE WHEN pb.IsOwn = 1 THEN 'own' ELSE 'run' END)
    FROM payroll.fn_PayBasis_ForRun(@PayrollRunId) pb
    WHERE pb.EmployeeId = @EmployeeId AND (pb.Basis <> 'Attendance' OR pb.IsOwn = 1)
    UNION ALL   /* script 128: HR's line edits (never the reason, nor what Generate writes back) - the label is hashed so K stays VARCHAR */
    SELECT 'LineEdits', CONCAT(le.LineEditId, '|', le.IsAdded, '|', le.SourceType, '|', ISNULL(CONVERT(VARCHAR(12), le.SourceId), '~'), '|',
                               le.ComponentTypeId, '|', le.CurrencyCode, '|', le.NewAmount, '|', ISNULL(CONVERT(VARCHAR(1), le.InStatutoryBase), '~'), '|',
                               CONVERT(VARCHAR(66), HASHBYTES('SHA2_256', ISNULL(le.Label, N'')), 1))
    FROM payroll.PAYSLIP_LINE_EDIT le WHERE le.PayrollRunId = @PayrollRunId AND le.EmployeeId = @EmployeeId
), g AS (
    SELECT k.Source, COUNT(*) AS RowsCount,
           HASHBYTES('SHA2_256', STRING_AGG(CAST(k.K AS NVARCHAR(MAX)), N';') WITHIN GROUP (ORDER BY k.K)) AS Fingerprint
    FROM k GROUP BY k.Source
)
SELECT CAST(s.Source AS VARCHAR(20)) AS Source, ISNULL(g.RowsCount, 0) AS RowsCount,
       CAST(ISNULL(g.Fingerprint, 0x00) AS VARBINARY(32)) AS Fingerprint
FROM (VALUES ('Employee'), ('Salary'), ('Attendance'), ('Roster'), ('Leave'), ('Overtime'), ('Tips'), ('Expenses'),
             ('Adjustments'), ('Advances'), ('Separation'), ('Payout')) s(Source)
LEFT JOIN g ON g.Source = s.Source
UNION ALL   /* script 128: the two optional sources, only when present */
SELECT CAST(g.Source AS VARCHAR(20)), g.RowsCount, CAST(g.Fingerprint AS VARBINARY(32)) FROM g WHERE g.Source IN ('Basis', 'LineEdits');

GO

/* ------------------------- 5. the generator: full salary and the edits (QUOTED_IDENTIFIER ON: it writes PAYSLIP_LINE_EDIT) ------------------------- */
/* ---------------------------------------------------------------- 128. payroll: full salary and HR's line edits (script 117's body; every change is marked 'script 128') */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_Generate
    @PayrollRunId INT, @ActedByUserId INT,
    @AsOfDate DATE = NULL      -- script 81: the clock. NULL = today in Beirut; a caller passes a date only to test the rule
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    DECLARE @Status VARCHAR(12), @Start DATE, @End DATE, @Primary CHAR(3), @Period CHAR(7), @RunType VARCHAR(12);
    SELECT @Status=[Status], @Start=PeriodStart, @End=PeriodEnd, @Primary=PrimaryCurrency, @Period=PeriodYearMonth, @RunType=RunType
    FROM payroll.PAYROLL_RUN WHERE PayrollRunId=@PayrollRunId;
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review')
    BEGIN RAISERROR('This run is locked. A locked run is never regenerated - corrections go to the next period.',16,1); RETURN 1; END
    IF @RunType = 'Supplemental'
    BEGIN RAISERROR('A supplemental run pays its signed adjustments only - it has its own generator (usp_PayrollRun_GenerateSupplemental).',16,1); RETURN 1; END

    /* QA3 ATT-11: COMPLETED days only - up to yesterday in Beirut, never past the period's end. Today and later days are
       paid as scheduled: their shifts are still running. */
    DECLARE @Today DATE = ISNULL(@AsOfDate, CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE));
    DECLARE @UpTo  DATE = CASE WHEN DATEADD(DAY, -1, @Today) < @End THEN DATEADD(DAY, -1, @Today) ELSE @End END;

    /* QA3 PAY-4: the readiness gate of Create, asked again for the days that are complete now. script 128: for this run -
       somebody on full salary in it does not count; asked once more under the run's lock below */
    DECLARE @rc INT;
    EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = @Period, @AsOfDate = @Today, @PayrollRunId = @PayrollRunId;
    IF @rc <> 0 RETURN 1;
    /* script 128: the moment this generation is stamped with (the edits it applied carry the same value), and its counts */
    DECLARE @GenAt DATETIME2 = NULL, @EditsApplied INT = 0, @EditsNot INT = 0, @EditsChanged INT = 0, @FullN INT = 0;

    /* QA3 PAY-10: the types payroll writes are found by their SYSTEM CODE - a rename on the Component types page no longer
       silently drops a line */
    SELECT SystemCode AS Code, ComponentTypeId, Name, Category, [Sign] INTO #CT FROM hr.COMPONENT_TYPE WHERE SystemCode IS NOT NULL;
    DECLARE @MissingCode VARCHAR(30) = (
        SELECT TOP 1 v.Code FROM (VALUES ('BASIC'),('OVERTIME'),('HOLIDAY_WORK'),('LATE'),('UNPAID_LEAVE'),('ABSENCE'),('TIPS'),('EXPENSE'),
                                         ('ADVANCE'),('UNUSED_LEAVE'),('INDEMNITY'),('LEAVE_PAYOUT'),('LEAVE_DEDUCTION'),
                                         ('NSSF_EMPLOYEE'),('NSSF_EMPLOYER'),('INCOME_TAX')) v(Code)
        WHERE NOT EXISTS (SELECT 1 FROM #CT c WHERE c.Code = v.Code) ORDER BY v.Code);
    IF @MissingCode IS NOT NULL
    BEGIN
        RAISERROR('Payroll needs the system component type %s and it is missing. Restore it on the Component types page (or re-apply script 103), then generate.',16,1,@MissingCode);
        RETURN 1;
    END

    DECLARE @DaysPerMonth DECIMAL(6,2) = ISNULL(NULLIF(TRY_CAST((SELECT SettingValue FROM core.SETTING
        WHERE SettingKey='StandardWorkingDaysPerMonth') AS DECIMAL(6,2)),0),26);
    /* script 117: THE HOURS OF A DAY COME FROM THE SHIFTS, not from a setting (StandardWorkDayHours is gone). An hour of
       overtime is the day rate over the hours of THAT day's shift (payroll.fn_DayStandardMinutes, section E); this
       figure - the default day - is only what #Rate.HourRate shows when no day is in question. */
    DECLARE @HoursPerDay DECIMAL(6,2) = CAST(core.fn_StandardDayMinutes() / 60.0 AS DECIMAL(6,2));
    DECLARE @Ceiling DECIMAL(18,2) = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING
        WHERE SettingKey='NssfCeilingUsd') AS DECIMAL(18,2)),999999);
    DECLARE @FamilyDed DECIMAL(18,2) = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING
        WHERE SettingKey='TaxFamilyDeductionAnnualUsd') AS DECIMAL(18,2)),0);
    DECLARE @HolidayRate DECIMAL(6,2) = ISNULL(TRY_CAST((SELECT SettingValue FROM core.SETTING WHERE SettingKey='HolidayWorkRate') AS DECIMAL(6,2)), 2.0);
    DECLARE @RateType VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey='PayrollRateType'),'Official');
    DECLARE @DaysInMonth INT = DAY(@End);
    DECLARE @YearStart DATE = DATEFROMPARTS(YEAR(@Start), 1, 1);
    /* QA3 PAY-9: ONE tax table per month - the version in force on the period's last day */
    DECLARE @TaxFrom DATE = (SELECT MAX(EffectiveFrom) FROM hr.TAX_BRACKET
                             WHERE EffectiveFrom <= @End AND (EffectiveTo IS NULL OR EffectiveTo >= @End));

    BEGIN TRAN;

    /* script 128: the run row is locked first and its status read again under the lock, so a pay basis change or a line
       edit (which take the same lock) is either wholly before this generation - applied, and in its fingerprints - or
       wholly after it, and the run then reads out of date */
    SET @Status = NULL;
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL OR @Status NOT IN ('Draft','Review')
    BEGIN ROLLBACK TRAN; RAISERROR('This run is locked. A locked run is never regenerated - corrections go to the next period.',16,1); RETURN 1; END

    /* script 128: readiness once more, under the lock - a pay basis change committed since the check above is seen */
    EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = @Period, @AsOfDate = @Today, @PayrollRunId = @PayrollRunId;
    IF @rc <> 0 BEGIN ROLLBACK TRAN; RETURN 1; END

    /* QA3 REL-11: while the run is a Draft its rates are re-read as of the period end (a rate corrected or a currency first
       used after Create is picked up); from Review on the snapshot is frozen (a currency missing from it is added below). */
    IF @Status = 'Draft'
    BEGIN
        DELETE FROM payroll.PAYROLL_RUN_RATE WHERE PayrollRunId=@PayrollRunId;
        INSERT INTO payroll.PAYROLL_RUN_RATE (PayrollRunId,FromCurrency,ToCurrency,Rate,RateType,SourceEffectiveDate)
        SELECT @PayrollRunId, c.CurrencyCode, @Primary, x.Rate, x.RateType, x.EffectiveDate
        FROM core.CURRENCY c
        CROSS APPLY (SELECT TOP 1 CAST(CASE WHEN er.FromCurrency=c.CurrencyCode THEN er.Rate ELSE 1.0/er.Rate END AS DECIMAL(28,12)) AS Rate,
                            er.RateType, er.EffectiveDate
                     FROM core.EXCHANGE_RATE er
                     WHERE ((er.FromCurrency=c.CurrencyCode AND er.ToCurrency=@Primary) OR (er.FromCurrency=@Primary AND er.ToCurrency=c.CurrencyCode))
                       AND er.RateType=@RateType AND er.EffectiveDate <= @End AND er.Rate > 0
                     ORDER BY er.EffectiveDate DESC, er.ExchangeRateId DESC) x
        WHERE c.CurrencyCode <> @Primary;
    END

    DELETE FROM payroll.PAYSLIP WHERE PayrollRunId=@PayrollRunId;   -- lines and fingerprints cascade

    /* -- payslip shells (QA3 REL-5 soft-deleted with activity, PAY-2 settlement-only leavers); the branch is the branch
          OF THE PERIOD - on the employee's last day in it (QA3 PAY-15); no position is no reason to drop a payslip -- */
    INSERT INTO payroll.PAYSLIP
        (PayrollRunId,EmployeeId,EmployeeName,PositionTitle,BranchName,NssfNumber,HireDate)
    SELECT @PayrollRunId, e.EmployeeId, e.FullName, p.Title, b.Name, e.NssfNumber, e.HireDate
    FROM payroll.fn_RunEmployees(@PayrollRunId) re
    JOIN hr.EMPLOYEE e ON e.EmployeeId=re.EmployeeId
    LEFT JOIN hr.[POSITION] p ON p.PositionId=e.PositionId
    LEFT JOIN hr.BRANCH b ON b.BranchId = hr.fn_EmployeeBranchOn(e.EmployeeId,
                               CASE WHEN e.TerminationDate IS NOT NULL AND e.TerminationDate < @End THEN e.TerminationDate ELSE @End END);

    /* the employment inside the period (QA3 REL-1): EmpFrom..EmpTo; attendance counts EmpFrom..AttTo (completed days).
       A settlement-only payslip has EmpTo < EmpFrom: nothing of the month is paid or deducted on it. */
    SELECT ps.PayslipId, ps.EmployeeId, e.HireDate, e.TerminationDate,
           CASE WHEN e.HireDate > @Start THEN e.HireDate ELSE @Start END AS EmpFrom,
           CASE WHEN e.TerminationDate IS NOT NULL AND e.TerminationDate < @End THEN e.TerminationDate ELSE @End END AS EmpTo,
           CASE WHEN e.TerminationDate IS NOT NULL AND e.TerminationDate < @UpTo THEN e.TerminationDate ELSE @UpTo END AS AttTo,
           /* QA3 PAY-13: WHOLE years of service at the period start (DATEDIFF(YEAR) counted calendar boundaries) */
           (DATEDIFF(MONTH, e.HireDate, @Start) - CASE WHEN DAY(e.HireDate) > DAY(@Start) THEN 1 ELSE 0 END) / 12 AS ServiceYears,
           /* script 128: this person's pay basis in this run - Full switches off B, C, D, the unpaid holiday and D3 */
           CAST(ISNULL(pb.Basis, 'Attendance') AS VARCHAR(12)) AS Basis
    INTO #Emp
    FROM payroll.PAYSLIP ps
    JOIN hr.EMPLOYEE e ON e.EmployeeId=ps.EmployeeId
    LEFT JOIN payroll.fn_PayBasis_ForRun(@PayrollRunId) pb ON pb.EmployeeId = ps.EmployeeId
    WHERE ps.PayrollRunId=@PayrollRunId;

    /* script 128: HR's line edits of this run (payroll.PAYSLIP_LINE_EDIT), applied in P1-P4 below. #g128_Applied records
       every line an edit was applied to and what the generator had computed for it (written back at the end) */
    SELECT le.LineEditId, x.PayslipId, le.IsAdded, le.SourceType, le.SourceId, le.ComponentTypeId, le.CurrencyCode, le.NewAmount,
           le.InStatutoryBase, le.Label
    INTO #g128_Edit
    FROM payroll.PAYSLIP_LINE_EDIT le
    JOIN #Emp x ON x.EmployeeId = le.EmployeeId
    WHERE le.PayrollRunId = @PayrollRunId;
    CREATE TABLE #g128_Applied (PayslipLineId INT NULL, LineEditId INT NOT NULL, ComputedAmount DECIMAL(18,2) NULL);

    /* -- A. standing components, prorated by the days EACH ONE was in force (script 86, QA2-20) --
          QA3 PAY-6 / REL-2: a row is SUPERSEDED from the day a later-starting row of the same employee, type and currency
          starts - so a raise added without closing the old row (the retired raw path) pays 15/30 + 15/30, never both in
          full. Two rows starting the same day: the later one (higher id) stands. -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(sc.Amount * w.CoverDays / @DaysInMonth, 2), sc.CurrencyCode,
           'Salary', sc.SalaryComponentId, NULL, NULL,
           CASE WHEN w.CoverDays < @DaysInMonth
                THEN CONCAT(N'Prorated ', CAST(w.CoverDays AS INT), N'/', @DaysInMonth, N' of the month (', FORMAT(CAST(w.CoverDays AS DECIMAL(9,4)) / @DaysInMonth, '0.00'),
                            N'): ', CONVERT(NVARCHAR(10), w.FromD, 23), N' to ', CONVERT(NVARCHAR(10), w.ToD, 23)) END,
           10
    FROM #Emp x
    JOIN hr.SALARY_COMPONENT sc ON sc.EmployeeId=x.EmployeeId
    JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId=sc.ComponentTypeId AND ct.IsStanding=1
    OUTER APPLY (SELECT MIN(s2.EffectiveFrom) AS NextFrom
                 FROM hr.SALARY_COMPONENT s2
                 WHERE s2.EmployeeId=sc.EmployeeId AND s2.ComponentTypeId=sc.ComponentTypeId AND s2.CurrencyCode=sc.CurrencyCode
                   AND (s2.EffectiveFrom > sc.EffectiveFrom OR (s2.EffectiveFrom = sc.EffectiveFrom AND s2.SalaryComponentId > sc.SalaryComponentId))) nx
    CROSS APPLY (SELECT FromD = (SELECT MAX(v) FROM (VALUES (@Start), (x.HireDate), (sc.EffectiveFrom)) f(v)),
                        ToD   = (SELECT MIN(v) FROM (VALUES (@End), (ISNULL(x.TerminationDate, @End)), (ISNULL(sc.EffectiveTo, @End)),
                                                            (ISNULL(DATEADD(DAY, -1, nx.NextFrom), @End))) t(v))) r0
    CROSS APPLY (SELECT r0.FromD, r0.ToD, CAST(DATEDIFF(DAY, r0.FromD, r0.ToD) + 1 AS DECIMAL(9,4)) AS CoverDays) w
    WHERE sc.EffectiveFrom <= @End AND (sc.EffectiveTo IS NULL OR sc.EffectiveTo >= @Start)
      AND w.CoverDays > 0;

    /* day and hour rates, per employee: ONE basic row (code BASIC) - the one in force on the employee's last day in the
       period (script 86); for a settlement-only payslip, the one in force on the termination date */
    SELECT x.PayslipId, x.EmployeeId, sc.CurrencyCode,
           CAST(sc.Amount / @DaysPerMonth AS DECIMAL(18,4)) AS DayRate,
           CAST(sc.Amount / @DaysPerMonth / @HoursPerDay AS DECIMAL(18,4)) AS HourRate
    INTO #Rate
    FROM #Emp x
    CROSS APPLY (SELECT TOP 1 s2.Amount, s2.CurrencyCode
                 FROM hr.SALARY_COMPONENT s2
                 JOIN #CT c ON c.ComponentTypeId=s2.ComponentTypeId AND c.Code='BASIC'
                 WHERE s2.EmployeeId=x.EmployeeId AND s2.EffectiveFrom <= x.EmpTo
                   AND (s2.EffectiveTo IS NULL OR s2.EffectiveTo >= CASE WHEN x.EmpTo < @Start THEN x.EmpTo ELSE @Start END)
                 ORDER BY CASE WHEN s2.EffectiveTo IS NULL OR s2.EffectiveTo >= x.EmpTo THEN 0 ELSE 1 END,
                          s2.EffectiveFrom DESC, s2.SalaryComponentId DESC) sc;

    /* -- B. unpaid leave: what the APPROVED leave costs on the days inside the period and the employment, day by day
          as script 99 allocates it (hr.fn_LeaveRequestDays: the working days of FromDate..ApprovedToDate - a partial
          approval keeps the first days, a fractional one costs its fraction on the last day, a half-day request 0.5,
          calendar days for a fixed-entitlement type), unpaid by the type AS APPROVED (QA3 PAY-8: ISNULL(PaidSnapshot,
          IsPaid) - flipping the type later never re-prices an approved leave) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(d.DaysInPeriod * r.DayRate, 2), r.CurrencyCode,
           'Leave', d.LeaveRequestId, d.DaysInPeriod, r.DayRate,
           CONCAT(d.DaysInPeriod, N' unpaid day(s)'), 20
    FROM #Rate r
    JOIN #Emp x ON x.PayslipId=r.PayslipId
    CROSS APPLY (
        SELECT lr.LeaveRequestId,
               CAST((SELECT ISNULL(SUM(ld.Part), 0) FROM hr.fn_LeaveRequestDays(lr.LeaveRequestId, 0) ld
                     WHERE ld.WorkDate BETWEEN w.F AND w.T) AS DECIMAL(6,2)) AS DaysInPeriod
        FROM workflow.LEAVE_REQUEST lr
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId=lr.RequestInstanceId AND ri.[Status]='Approved'
        JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId=lr.LeaveTypeId
        CROSS APPLY (SELECT CASE WHEN lr.FromDate > x.EmpFrom THEN lr.FromDate ELSE x.EmpFrom END AS F,
                            CASE WHEN ISNULL(lr.ApprovedToDate, lr.ToDate) < x.EmpTo THEN ISNULL(lr.ApprovedToDate, lr.ToDate) ELSE x.EmpTo END AS T) w
        WHERE lr.EmployeeId=r.EmployeeId AND ISNULL(lr.PaidSnapshot, lt.IsPaid)=0 AND w.F <= w.T
    ) d
    JOIN #CT ct ON ct.Code='UNPAID_LEAVE'
    WHERE d.DaysInPeriod > 0 AND x.Basis = 'Attendance';   -- script 128: nothing of this on full salary

    /* -- C. sick pay tiers (QA3 LEV-16 / LEV-13 / PAY-13): the counted days of the approved leaves of every TIERED type (a
          type with LEAVE_PAY_TIER rows - keyed on its id, not on the name 'Sick') are numbered DAY BY DAY across the year;
          a day inside the full-pay band costs nothing, inside the half-pay band half a day, beyond it a whole day. Each
          period pays for its own days, so a leave crossing a month end is split by day. Tier = whole years of service. -- */
    ;WITH sreq AS (
        SELECT lr.LeaveRequestId, lr.EmployeeId, lr.LeaveTypeId, lr.HalfDay,
               CASE WHEN lr.FromDate > @YearStart THEN lr.FromDate ELSE @YearStart END AS F,
               CASE WHEN ISNULL(lr.ApprovedToDate, lr.ToDate) < x.EmpTo THEN ISNULL(lr.ApprovedToDate, lr.ToDate) ELSE x.EmpTo END AS T
        FROM workflow.LEAVE_REQUEST lr
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId=lr.RequestInstanceId AND ri.[Status]='Approved'
        JOIN #Emp x ON x.EmployeeId=lr.EmployeeId
        WHERE EXISTS (SELECT 1 FROM hr.LEAVE_PAY_TIER pt WHERE pt.LeaveTypeId=lr.LeaveTypeId)
          AND lr.FromDate <= @End AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= @YearStart
          /* script 128: nothing of this on full salary - the days still count in the year's bands of a later month */
          AND x.Basis = 'Attendance'
    ), sday AS (
        /* what each day of the approved leave costs, as script 99 allocates it (half day 0.5, a fractional last day) */
        SELECT s.LeaveRequestId, s.EmployeeId, s.LeaveTypeId, ld.WorkDate, CAST(ld.Part AS DECIMAL(9,2)) AS U
        FROM sreq s
        CROSS APPLY hr.fn_LeaveRequestDays(s.LeaveRequestId, 0) ld
        WHERE s.F <= s.T AND ld.WorkDate BETWEEN s.F AND s.T AND ld.Part > 0
    ), numbered AS (
        SELECT d.LeaveRequestId, d.EmployeeId, d.LeaveTypeId, d.WorkDate, d.U,
               SUM(d.U) OVER (PARTITION BY d.EmployeeId, d.LeaveTypeId ORDER BY d.WorkDate, d.LeaveRequestId ROWS UNBOUNDED PRECEDING) - d.U AS Before
        FROM sday d
    ), costed AS (
        SELECT n.EmployeeId, n.LeaveRequestId,
               /* half-pay band [Full, Full+Half): 0.5 a day; beyond it: 1.0 a day - the overlap of [Before, Before+U) with each */
               0.5 * (CASE WHEN (CASE WHEN n.Before + n.U < t.FullPlusHalf THEN n.Before + n.U ELSE t.FullPlusHalf END)
                                - (CASE WHEN n.Before > t.FullPayDays THEN n.Before ELSE t.FullPayDays END) > 0
                           THEN (CASE WHEN n.Before + n.U < t.FullPlusHalf THEN n.Before + n.U ELSE t.FullPlusHalf END)
                                - (CASE WHEN n.Before > t.FullPayDays THEN n.Before ELSE t.FullPayDays END) ELSE 0 END)
             + 1.0 * (CASE WHEN n.Before + n.U - (CASE WHEN n.Before > t.FullPlusHalf THEN n.Before ELSE t.FullPlusHalf END) > 0
                           THEN n.Before + n.U - (CASE WHEN n.Before > t.FullPlusHalf THEN n.Before ELSE t.FullPlusHalf END) ELSE 0 END) AS CostDays
        FROM numbered n
        JOIN #Emp x ON x.EmployeeId=n.EmployeeId
        CROSS APPLY (SELECT TOP 1 pt.FullPayDays, pt.FullPayDays + pt.HalfPayDays AS FullPlusHalf
                     FROM hr.LEAVE_PAY_TIER pt
                     WHERE pt.LeaveTypeId=n.LeaveTypeId AND pt.MinServiceYears <= x.ServiceYears
                     ORDER BY pt.MinServiceYears DESC) t
        WHERE n.WorkDate BETWEEN @Start AND @End
    )
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(c.CostDays * r.DayRate, 2), r.CurrencyCode,
           'Leave', c.LeaveRequestId, c.CostDays, r.DayRate,
           CONCAT(N'Sick pay tiers: ',FORMAT(c.CostDays,'0.##'),N' day(s) unpaid portion'), 21
    FROM (SELECT EmployeeId, LeaveRequestId, CAST(SUM(CostDays) AS DECIMAL(6,2)) AS CostDays FROM costed GROUP BY EmployeeId, LeaveRequestId) c
    JOIN #Rate r ON r.EmployeeId=c.EmployeeId
    JOIN #CT ct ON ct.Code='ABSENCE'
    WHERE c.CostDays > 0;

    /* -- D. short days (script 78 BUG-06, script 86 QA2-22): a worked or absent day on a rostered shift of an approved
          roster month, not covered by an approved full-day leave (ISNULL(ApprovedToDate, ToDate), QA3 PAY-8), from the
          first day employed to the last COMPLETED day employed (QA3 REL-1, ATT-11) - payroll.fn_ShortDays (QA3 REL-15) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(sh.MissingDays * r.DayRate, 2), r.CurrencyCode,
           'Attendance', NULL, sh.MissingDays, r.DayRate,
           CONCAT(FORMAT(sh.MissingDays,'0.##'),N' day(s) short across ',sh.DaysAffected,N' date(s)'), 22
    FROM #Rate r
    /* the same function the attendance summaries read (QA3 REL-15): the completed days of the period; the employment
       window is the function's own (HireDate..TerminationDate) */
    JOIN (
        SELECT sd.EmployeeId, sd.MissingDays, sd.DaysAffected
        FROM payroll.fn_ShortDays(@Start, @UpTo) sd
        WHERE sd.MissingDays > 0.0005
    ) sh ON sh.EmployeeId=r.EmployeeId
    JOIN #Emp x ON x.PayslipId = r.PayslipId AND x.Basis = 'Attendance'   -- script 128: nothing of this on full salary
    JOIN #CT ct ON ct.Code='LATE';

    /* -- D2. HOLIDAY WORK (script 86, D1): worked minutes on a public holiday x (day rate / the day's standard) x
          (HolidayWorkRate - 1), inside the employment and the completed days (QA3 REL-1) -- */
    IF @HolidayRate > 1
        INSERT INTO payroll.PAYSLIP_LINE
            (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
             SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
        SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
               ROUND(hw.PaidShare * r.DayRate * (@HolidayRate - 1), 2), r.CurrencyCode,
               'Attendance', NULL, hw.Minutes, r.DayRate,
               CONCAT(hw.Minutes, N' min worked on ', hw.DaysWorked, N' public holiday(s), premium ', FORMAT(@HolidayRate - 1, '0.##'), N' ', NCHAR(215), N' the day rate'), 23
        FROM #Rate r
        JOIN (SELECT a.EmployeeId, SUM(a.WorkedMinutes) AS Minutes, COUNT(*) AS DaysWorked,
                     /* script 117: a holiday worked on a day with no standard of its own (a rest day) is a share of the
                        employee's own day - the shift rostered there, else their last working day - not of one figure for all */
                     SUM(CAST(a.WorkedMinutes AS DECIMAL(18,8)) / CASE WHEN a.StandardMinutes > 0 THEN a.StandardMinutes ELSE payroll.fn_DayStandardMinutes(a.EmployeeId, a.WorkDate) END) AS PaidShare
              FROM attendance.ATTENDANCE_RECORD a
              JOIN #Emp x ON x.EmployeeId=a.EmployeeId
              WHERE a.WorkDate BETWEEN x.EmpFrom AND x.AttTo AND a.[Status] = 'Holiday' AND a.WorkedMinutes > 0
              GROUP BY a.EmployeeId) hw ON hw.EmployeeId = r.EmployeeId
        JOIN #CT ct ON ct.Code='HOLIDAY_WORK';

    /* an UNPAID public holiday: whoever was rostered to work it - in an APPROVED roster month of the branch of the day
       (QA3: unapproved months no longer count), inside the employment and the completed days - loses the day */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(uh.Days * r.DayRate, 2), r.CurrencyCode, 'Attendance', NULL, uh.Days, r.DayRate,
           CONCAT(uh.Days, N' unpaid public holiday(s)'), 24
    FROM #Rate r
    JOIN (SELECT sa.EmployeeId, CAST(COUNT(*) AS DECIMAL(6,2)) AS Days
          FROM attendance.SHIFT_ASSIGNMENT sa
          JOIN #Emp x ON x.EmployeeId = sa.EmployeeId
          JOIN core.HOLIDAY h ON h.HolidayDate = sa.WorkDate AND h.IsPaid = 0
                             AND (h.BranchId IS NULL OR h.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate))
          WHERE sa.WorkDate BETWEEN x.EmpFrom AND x.AttTo AND sa.IsRestDay = 0 AND sa.ShiftId IS NOT NULL
            AND x.Basis = 'Attendance'   -- script 128: nothing of this on full salary
            AND EXISTS (SELECT 1 FROM attendance.ROSTER_MONTH rm
                        WHERE rm.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate)
                          AND rm.MonthDate = DATEFROMPARTS(YEAR(sa.WorkDate), MONTH(sa.WorkDate), 1) AND rm.[Status] = 'Approved')
            AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a WHERE a.EmployeeId = sa.EmployeeId AND a.WorkDate = sa.WorkDate AND a.WorkedMinutes > 0)
          GROUP BY sa.EmployeeId) uh ON uh.EmployeeId = r.EmployeeId
    JOIN #CT ct ON ct.Code='ABSENCE';

    /* -- D3. exit permissions beyond the leave balance (script 86), inside the employment -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(xu.Days * r.DayRate, 2), r.CurrencyCode, 'ExitPermission', NULL, xu.Days, r.DayRate,
           CONCAT(FORMAT(xu.Days, '0.##'), N' day(s) of exit permissions beyond the leave balance'), 25
    FROM #Rate r
    JOIN (SELECT a.EmployeeId, CAST(SUM(a.ExitUnpaidDays) AS DECIMAL(6,2)) AS Days
          FROM attendance.ATTENDANCE_RECORD a
          JOIN #Emp x ON x.EmployeeId = a.EmployeeId
          WHERE a.WorkDate BETWEEN x.EmpFrom AND x.EmpTo AND a.ExitUnpaidDays > 0
            AND x.Basis = 'Attendance'   -- script 128: nothing of this on full salary
          GROUP BY a.EmployeeId) xu ON xu.EmployeeId = r.EmployeeId
    JOIN #CT ct ON ct.Code='UNPAID_LEAVE'
    WHERE xu.Days > 0;

    /* script 128: P1 - HR's edit of a computed line WINS over the computed value, and its unit rate is dropped so that
       quantity x rate never contradicts the amount (an edited BASIC re-prices nothing: the day rate comes from the salary
       record). An edit to 0 of a Salary line KEEPS a 0.00 line - a basic at 0 is still the basic paid, and the cap below
       then reads 0; any other edit to 0 removes the line. These are the lines above (salary, leave, attendance, exit
       permissions), before the cap, which leaves an edited line as it is */
    UPDATE l SET Amount = ed.NewAmount, UnitAmount = NULL
    OUTPUT inserted.PayslipLineId, ed.LineEditId, deleted.Amount INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType IN ('Salary','Leave','Attendance','ExitPermission')
      AND (ed.NewAmount > 0 OR l.SourceType IN ('Salary','Adjustment','Separation'));
    DELETE l
    OUTPUT ed.LineEditId, deleted.Amount INTO #g128_Applied (LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType IN ('Salary','Leave','Attendance','ExitPermission')
      AND ed.NewAmount = 0 AND l.SourceType NOT IN ('Salary','Adjustment','Separation');

    /* -- the unpaid deductions never take more than the basic paid for the month (QA3 decision): a month with more
          working days than StandardWorkingDaysPerMonth would otherwise deduct more than it paid. The lines are cut in
          their order, the line says so. -- */
    ;WITH ded AS (
        SELECT l.PayslipLineId, l.Amount,
               cap.Basic,
               SUM(l.Amount) OVER (PARTITION BY l.PayslipId ORDER BY l.SortOrder, l.PayslipLineId ROWS UNBOUNDED PRECEDING) - l.Amount AS Before
        FROM payroll.PAYSLIP_LINE l
        JOIN #Rate r ON r.PayslipId = l.PayslipId AND r.CurrencyCode = l.CurrencyCode
        CROSS APPLY (SELECT ISNULL(SUM(b.Amount), 0) AS Basic
                     FROM payroll.PAYSLIP_LINE b JOIN #CT c ON c.ComponentTypeId = b.ComponentTypeId AND c.Code = 'BASIC'
                     WHERE b.PayslipId = l.PayslipId AND b.SourceType = 'Salary' AND b.CurrencyCode = l.CurrencyCode) cap
        WHERE l.SourceType IN ('Leave','Attendance','ExitPermission') AND l.Category = 'Deduction'
    )
    UPDATE l SET Amount = CASE WHEN d.Basic - d.Before > 0 THEN d.Basic - d.Before ELSE 0 END,
                 Note = LEFT(CONCAT(l.Note, N' - capped: the month''s unpaid deductions never exceed the basic paid for it'), 400)
    FROM payroll.PAYSLIP_LINE l
    JOIN ded d ON d.PayslipLineId = l.PayslipLineId
    WHERE d.Before + d.Amount > d.Basic
      AND NOT EXISTS (SELECT 1 FROM #g128_Applied a WHERE a.PayslipLineId = l.PayslipLineId);   -- script 128: an edited line stays as typed

    /* -- E. overtime: payable = LEAST(cap, detected), at the request's multiplier, inside the employment -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(ot.PayMinutes / 60.0 * dh.HourRate * ot.RateMultiplier, 2), r.CurrencyCode,
           'Overtime', ot.OvertimeRequestId, ot.PayMinutes, dh.HourRate,
           CONCAT(ot.PayMinutes, N' min at ', FORMAT(ot.RateMultiplier,'0.0#'), N'x, a ', FORMAT(dh.DayMinutes / 60.0, '0.##'), N' h day'), 30
    FROM #Rate r
    JOIN #Emp x ON x.PayslipId = r.PayslipId
    JOIN (
        SELECT o.EmployeeId, o.OvertimeRequestId, o.RateMultiplier, o.WorkDate,
               CASE WHEN ISNULL(a.OvertimeMinutes,0) < o.ApprovedMinutes
                    THEN ISNULL(a.OvertimeMinutes,0) ELSE o.ApprovedMinutes END AS PayMinutes
        FROM workflow.OVERTIME_REQUEST o
        JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId=o.RequestInstanceId
        LEFT JOIN attendance.ATTENDANCE_RECORD a
               ON a.EmployeeId=o.EmployeeId AND a.WorkDate=o.WorkDate
        WHERE ri.[Status]='Approved' AND o.ApprovedMinutes IS NOT NULL
          AND o.WorkDate BETWEEN @Start AND @End
    ) ot ON ot.EmployeeId=r.EmployeeId AND ot.WorkDate BETWEEN x.EmpFrom AND x.EmpTo
    /* script 117: the hour of that day = the day rate over the hours of the shift the day was measured against */
    CROSS APPLY (SELECT m.DayMinutes, CAST(r.DayRate * 60.0 / m.DayMinutes AS DECIMAL(18,4)) AS HourRate
                 FROM (SELECT payroll.fn_DayStandardMinutes(ot.EmployeeId, ot.WorkDate) AS DayMinutes) m) dh
    JOIN #CT ct ON ct.Code='OVERTIME'
    WHERE ot.PayMinutes > 0;

    /* -- F. tips: finalized distributions dated in the period - ONE LINE PER DISTRIBUTION and currency, so the line
          names the request that paid it (QA3: one line per currency carried only the lowest distribution id) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           t.Amount, t.CurrencyCode, 'Tip', t.TipDistributionId,
           NULL, NULL, CONCAT(N'Tips of ', CONVERT(NVARCHAR(10), t.ShiftDate, 23)), 40
    FROM #Emp x
    JOIN (
        SELECT l.EmployeeId, l.CurrencyCode, td.TipDistributionId, td.ShiftDate, SUM(l.Amount) AS Amount
        FROM workflow.TIP_DISTRIBUTION_LINE l
        JOIN workflow.TIP_DISTRIBUTION td ON td.TipDistributionId=l.TipDistributionId
        WHERE td.FinalizedAt IS NOT NULL AND td.ShiftDate BETWEEN @Start AND @End
        GROUP BY l.EmployeeId, l.CurrencyCode, td.TipDistributionId, td.ShiftDate
    ) t ON t.EmployeeId=x.EmployeeId
    JOIN #CT ct ON ct.Code='TIPS'
    WHERE t.Amount <> 0;

    /* -- G. expenses: approved and never reimbursed, not held by an earlier open primary (QA3 PAY-5) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ISNULL(er.ApprovedAmount, er.Amount), er.CurrencyCode,
           'Expense', er.ExpenseReimbursementId, NULL, NULL,
           CONCAT(er.Category, N' ', CONVERT(char(10),er.ExpenseDate,23)), 45
    FROM #Emp x
    JOIN payroll.fn_RunExpenses(@PayrollRunId) fx ON fx.EmployeeId=x.EmployeeId
    JOIN workflow.EXPENSE_REIMBURSEMENT er ON er.ExpenseReimbursementId=fx.ExpenseReimbursementId
    JOIN #CT ct ON ct.Code='EXPENSE';

    /* -- I. adjustments targeted at this period, not yet applied, not claimed by an open supplemental (script 81) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           adj.Amount, adj.CurrencyCode, 'Adjustment', adj.PayrollAdjustmentId,
           NULL, NULL, adj.Reason, 55
    FROM #Emp x
    JOIN payroll.fn_RunAdjustments(@PayrollRunId) fa ON fa.EmployeeId=x.EmployeeId
    JOIN payroll.PAYROLL_ADJUSTMENT adj ON adj.PayrollAdjustmentId=fa.PayrollAdjustmentId
    JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId=adj.ComponentTypeId;

    /* -- J. separation settlements this run pays (QA3 PAY-2: also one whose month was locked before it was prepared) -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           v.Amount, s.CurrencyCode, 'Separation', s.SeparationId,
           NULL, NULL, v.Note, 60
    FROM #Emp x
    JOIN payroll.fn_RunSeparations(@PayrollRunId) fs ON fs.EmployeeId=x.EmployeeId
    JOIN workflow.SEPARATION s ON s.SeparationId=fs.SeparationId
    CROSS APPLY (VALUES
        ('UNUSED_LEAVE', s.UnusedLeaveAmount, CONCAT(FORMAT(s.UnusedLeaveDays,'0.##'),N' day(s)')),
        ('INDEMNITY',    s.IndemnityAmount,   CONCAT(FORMAT(s.ServiceYears,'0.##'),N' year(s) of service')),
        ('EXPENSE',      s.OtherDues,         N'Other dues on separation'),
        ('ABSENCE',      s.Deductions,        N'Deductions on separation')
    ) v(Code, Amount, Note)
    JOIN #CT ct ON ct.Code=v.Code
    WHERE v.Amount IS NOT NULL AND v.Amount > 0;
    /* notice pay in lieu, its own line */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT x.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           s.NoticePayAmount, s.CurrencyCode, 'Separation', s.SeparationId,
           NULL, NULL, CONCAT(N'Pay in lieu of ',s.NoticeShortfallDays,N' notice day(s)'), 61
    FROM #Emp x
    JOIN payroll.fn_RunSeparations(@PayrollRunId) fs ON fs.EmployeeId=x.EmployeeId
    JOIN workflow.SEPARATION s ON s.SeparationId=fs.SeparationId
    JOIN #CT ct ON ct.Code='BASIC'
    WHERE ISNULL(s.NoticePayAmount,0) > 0;

    /* -- J2. the leave balance on termination (script 86 D5; QA3 PAY-2 / REL-14 / LEV-8): the balance as of the
          termination date, at the day rate in force then; paid by the leaving month or, when that month was locked
          first, by the next open primary. Approving the run posts the settlement to the ledger, so it is paid once. -- */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT r.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(ABS(lp.Balance) * r.DayRate, 2), r.CurrencyCode, 'LeavePayout', NULL, ABS(lp.Balance), r.DayRate,
           CONCAT(CASE WHEN lp.Balance > 0 THEN N'Unused leave on leaving (' ELSE N'Leave taken beyond the balance on leaving (' END,
                  FORMAT(ABS(lp.Balance), '0.##'), N' day(s) ', NCHAR(215), N' the day rate), last day ', CONVERT(NVARCHAR(10), lp.TerminationDate, 23)), 62
    FROM payroll.fn_RunLeavePayouts(@PayrollRunId) lp
    JOIN #Rate r ON r.EmployeeId = lp.EmployeeId
    JOIN #CT ct ON ct.Code = CASE WHEN lp.Balance > 0 THEN 'LEAVE_PAYOUT' ELSE 'LEAVE_DEDUCTION' END;

    /* script 128: P2 - HR's edits of the overtime, tips, expense, adjustment, separation and leave payout lines. An
       adjustment or a separation part edited to 0 KEEPS a 0.00 line, so approval settles its record as paid at 0 (the
       adjustment cancelled for good, that part of the settlement waived); any other edit to 0 removes the line, and its
       record is left for the next run (an expense claim, a leave payout) */
    UPDATE l SET Amount = ed.NewAmount, UnitAmount = NULL
    OUTPUT inserted.PayslipLineId, ed.LineEditId, deleted.Amount INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType IN ('Overtime','Tip','Expense','Adjustment','Separation','LeavePayout')
      AND (ed.NewAmount > 0 OR l.SourceType IN ('Salary','Adjustment','Separation'));
    DELETE l
    OUTPUT ed.LineEditId, deleted.Amount INTO #g128_Applied (LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType IN ('Overtime','Tip','Expense','Adjustment','Separation','LeavePayout')
      AND ed.NewAmount = 0 AND l.SourceType NOT IN ('Salary','Adjustment','Separation');
    /* script 128: the lines HR added (SourceType 'Manual', SourceId = the edit's id; the label is the line's note) -
       before the rate check, so an LBP line gets a rate or the run is refused */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    OUTPUT inserted.PayslipLineId, inserted.SourceId, NULL INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    SELECT ed.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign], ed.NewAmount, ed.CurrencyCode,
           'Manual', ed.LineEditId, NULL, NULL, ed.Label, 57
    FROM #g128_Edit ed
    JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = ed.ComponentTypeId
    WHERE ed.IsAdded = 1 AND ed.NewAmount > 0;

    /* QA3 REL-11: every line's currency must have a rate in the run. In Review the frozen snapshot is kept and only a
       currency missing from it is added (as of the period end); a currency with no rate on file at all is refused, never
       converted to NULL. */
    INSERT INTO payroll.PAYROLL_RUN_RATE (PayrollRunId,FromCurrency,ToCurrency,Rate,RateType,SourceEffectiveDate)
    SELECT @PayrollRunId, c.CurrencyCode, @Primary, x.Rate, x.RateType, x.EffectiveDate
    FROM (SELECT DISTINCT l.CurrencyCode FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
          WHERE ps.PayrollRunId=@PayrollRunId AND l.CurrencyCode <> @Primary) c
    CROSS APPLY (SELECT TOP 1 CAST(CASE WHEN er.FromCurrency=c.CurrencyCode THEN er.Rate ELSE 1.0/er.Rate END AS DECIMAL(28,12)) AS Rate,
                        er.RateType, er.EffectiveDate
                 FROM core.EXCHANGE_RATE er
                 WHERE ((er.FromCurrency=c.CurrencyCode AND er.ToCurrency=@Primary) OR (er.FromCurrency=@Primary AND er.ToCurrency=c.CurrencyCode))
                   AND er.RateType=@RateType AND er.EffectiveDate <= @End AND er.Rate > 0
                 ORDER BY er.EffectiveDate DESC, er.ExchangeRateId DESC) x
    WHERE payroll.fn_RunRate(@PayrollRunId, c.CurrencyCode, @Primary) IS NULL;
    DECLARE @NoRate CHAR(3) = (SELECT TOP 1 l.CurrencyCode FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
                               WHERE ps.PayrollRunId=@PayrollRunId AND l.CurrencyCode <> @Primary
                                 AND payroll.fn_RunRate(@PayrollRunId, l.CurrencyCode, @Primary) IS NULL);
    IF @NoRate IS NOT NULL
    BEGIN
        ROLLBACK TRAN;
        DECLARE @EndText VARCHAR(10) = CONVERT(VARCHAR(10), @End, 23);
        RAISERROR('No %s rate of type %s is on file for %s (on or before %s). Add it on Exchange rates, then generate the run again.',16,1,@NoRate,@RateType,@Period,@EndText);
        RETURN 1;
    END

    /* -- K. STATUTORY: NSSF then tax, on the wage-like base in primary (script 86).
          QA3 PAY-9: ONE version per scheme per month - the rows in force on the period's last day; one tax table. -- */
    SELECT l.PayslipId,
           SUM(payroll.fn_ToPrimary(@PayrollRunId, l.Amount, l.CurrencyCode) * l.[Sign]) AS BaseP
    INTO #NssfBase
    FROM payroll.PAYSLIP_LINE l
    JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId AND ps.PayrollRunId=@PayrollRunId
    WHERE (l.SourceType IN ('Salary','Overtime','Leave','Attendance','ExitPermission')
           /* script 128: a line HR added counts when its edit says so */
           OR (l.SourceType = 'Manual' AND EXISTS (SELECT 1 FROM #g128_Edit ed WHERE ed.LineEditId = l.SourceId AND ed.IsAdded = 1 AND ed.InStatutoryBase = 1)))
      AND l.Category IN ('Earning','Deduction')
    GROUP BY l.PayslipId;

    /* employee share, ceilinged schemes capped */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT nb.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(SUM(CASE WHEN nr.IsCeilinged=1 AND nb.BaseP > ISNULL(nr.CeilingAmount, @Ceiling)
                          THEN ISNULL(nr.CeilingAmount, @Ceiling) ELSE nb.BaseP END * nr.EmployeeRate), 2),
           @Primary, 'Statutory', NULL, NULL, NULL,
           N'NSSF employee share on the wage base', 70
    FROM #NssfBase nb
    JOIN hr.NSSF_RATE nr ON nr.EffectiveFrom <= @End AND (nr.EffectiveTo IS NULL OR nr.EffectiveTo >= @End)
    JOIN #CT ct ON ct.Code='NSSF_EMPLOYEE'
    WHERE nb.BaseP > 0
    GROUP BY nb.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign]
    HAVING SUM(CASE WHEN nr.IsCeilinged=1 AND nb.BaseP > ISNULL(nr.CeilingAmount, @Ceiling)
                    THEN ISNULL(nr.CeilingAmount, @Ceiling) ELSE nb.BaseP END * nr.EmployeeRate) > 0;

    /* script 128: P3a - HR's edit of the NSSF employee line: the typed figure, 0 removes it, and where nothing was
       computed the line is added. The income tax below reads this line */
    UPDATE l SET Amount = ed.NewAmount, UnitAmount = NULL
    OUTPUT inserted.PayslipLineId, ed.LineEditId, deleted.Amount INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #CT c ON c.ComponentTypeId = l.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYEE')
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType = 'Statutory' AND ed.NewAmount > 0;
    DELETE l
    OUTPUT ed.LineEditId, deleted.Amount INTO #g128_Applied (LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #CT c ON c.ComponentTypeId = l.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYEE')
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType = 'Statutory' AND ed.NewAmount = 0;
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT ed.PayslipId, c.ComponentTypeId, c.Name, c.Category, c.[Sign], ed.NewAmount, ed.CurrencyCode,
           'Statutory', NULL, NULL, NULL, N'NSSF employee share on the wage base', 70
    FROM #g128_Edit ed JOIN #CT c ON c.ComponentTypeId = ed.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYEE')
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Statutory' AND ed.NewAmount > 0
      AND NOT EXISTS (SELECT 1 FROM #g128_Applied a WHERE a.LineEditId = ed.LineEditId);
    /* the lines just added, and an edit to 0 where nothing is computed (the figure is 0 either way): applied, with
       nothing computed under them */
    INSERT INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    SELECT l.PayslipLineId, ed.LineEditId, NULL
    FROM #g128_Edit ed
    JOIN #CT c ON c.ComponentTypeId = ed.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYEE')
    LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ed.PayslipId AND l.SourceType = 'Statutory'
                                    AND l.ComponentTypeId = ed.ComponentTypeId AND l.CurrencyCode = ed.CurrencyCode
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Statutory'
      AND NOT EXISTS (SELECT 1 FROM #g128_Applied a WHERE a.LineEditId = ed.LineEditId);

    /* employer cost */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT nb.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(SUM(CASE WHEN nr.IsCeilinged=1 AND nb.BaseP > ISNULL(nr.CeilingAmount, @Ceiling)
                          THEN ISNULL(nr.CeilingAmount, @Ceiling) ELSE nb.BaseP END * nr.EmployerRate), 2),
           @Primary, 'Statutory', NULL, NULL, NULL,
           N'NSSF employer share (all schemes)', 71
    FROM #NssfBase nb
    JOIN hr.NSSF_RATE nr ON nr.EffectiveFrom <= @End AND (nr.EffectiveTo IS NULL OR nr.EffectiveTo >= @End)
    JOIN #CT ct ON ct.Code='NSSF_EMPLOYER'
    WHERE nb.BaseP > 0
    GROUP BY nb.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign]
    HAVING SUM(CASE WHEN nr.IsCeilinged=1 AND nb.BaseP > ISNULL(nr.CeilingAmount, @Ceiling)
                    THEN ISNULL(nr.CeilingAmount, @Ceiling) ELSE nb.BaseP END * nr.EmployerRate) > 0;

    /* income tax: (base - employee NSSF) x 12, family deduction, brackets of the ONE table in force, /12 */
    ;WITH taxable AS (
        SELECT nb.PayslipId,
               (nb.BaseP - ISNULL(nssf.Amt,0)) * 12 - @FamilyDed AS AnnualTaxable
        FROM #NssfBase nb
        OUTER APPLY (SELECT SUM(l.Amount) AS Amt FROM payroll.PAYSLIP_LINE l
                     JOIN #CT c2 ON c2.ComponentTypeId=l.ComponentTypeId AND c2.Code='NSSF_EMPLOYEE'
                     WHERE l.PayslipId=nb.PayslipId AND l.SourceType='Statutory') nssf
    )
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT t.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           ROUND(SUM(
               (CASE WHEN t.AnnualTaxable > ISNULL(b.MaxAnnual, t.AnnualTaxable)
                     THEN ISNULL(b.MaxAnnual, t.AnnualTaxable) ELSE t.AnnualTaxable END
                - b.MinAnnual) * b.Rate) / 12, 2),
           @Primary, 'Statutory', NULL, NULL, NULL,
           N'Income tax, annualised then divided by 12', 72
    FROM taxable t
    JOIN hr.TAX_BRACKET b ON b.MinAnnual < t.AnnualTaxable
                          AND b.EffectiveFrom = @TaxFrom
                          AND (b.EffectiveTo IS NULL OR b.EffectiveTo >= @End)
    JOIN #CT ct ON ct.Code='INCOME_TAX'
    WHERE t.AnnualTaxable > 0
    GROUP BY t.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign]
    HAVING SUM((CASE WHEN t.AnnualTaxable > ISNULL(b.MaxAnnual, t.AnnualTaxable)
                     THEN ISNULL(b.MaxAnnual, t.AnnualTaxable) ELSE t.AnnualTaxable END
                - b.MinAnnual) * b.Rate) / 12 >= 0.01;

    /* script 128: P3b - HR's edits of the NSSF employer line and the income tax line, the same way */
    UPDATE l SET Amount = ed.NewAmount, UnitAmount = NULL
    OUTPUT inserted.PayslipLineId, ed.LineEditId, deleted.Amount INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #CT c ON c.ComponentTypeId = l.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYER','INCOME_TAX')
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType = 'Statutory' AND ed.NewAmount > 0;
    DELETE l
    OUTPUT ed.LineEditId, deleted.Amount INTO #g128_Applied (LineEditId, ComputedAmount)
    FROM payroll.PAYSLIP_LINE l
    JOIN #CT c ON c.ComponentTypeId = l.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYER','INCOME_TAX')
    JOIN #g128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                      AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
    WHERE l.SourceType = 'Statutory' AND ed.NewAmount = 0;
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT ed.PayslipId, c.ComponentTypeId, c.Name, c.Category, c.[Sign], ed.NewAmount, ed.CurrencyCode,
           'Statutory', NULL, NULL, NULL, CASE c.Code WHEN 'NSSF_EMPLOYER' THEN N'NSSF employer share (all schemes)' ELSE N'Income tax, annualised then divided by 12' END, CASE c.Code WHEN 'NSSF_EMPLOYER' THEN 71 ELSE 72 END
    FROM #g128_Edit ed JOIN #CT c ON c.ComponentTypeId = ed.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYER','INCOME_TAX')
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Statutory' AND ed.NewAmount > 0
      AND NOT EXISTS (SELECT 1 FROM #g128_Applied a WHERE a.LineEditId = ed.LineEditId);
    /* the lines just added, and an edit to 0 where nothing is computed (the figure is 0 either way): applied, with
       nothing computed under them */
    INSERT INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    SELECT l.PayslipLineId, ed.LineEditId, NULL
    FROM #g128_Edit ed
    JOIN #CT c ON c.ComponentTypeId = ed.ComponentTypeId AND c.Code IN ('NSSF_EMPLOYER','INCOME_TAX')
    LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ed.PayslipId AND l.SourceType = 'Statutory'
                                    AND l.ComponentTypeId = ed.ComponentTypeId AND l.CurrencyCode = ed.CurrencyCode
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Statutory'
      AND NOT EXISTS (SELECT 1 FROM #g128_Applied a WHERE a.LineEditId = ed.LineEditId);

    /* script 128: P4 - an advance instalment HR edited is deducted as typed, before the other advances (which are then
       capped at the net that is left) and never capped itself: a negative net raises its own warning. Above what is
       still owed it is still deducted (the owner's rule: an edited figure is paid as edited); approval then repays the
       advance to 0 and no further - the rest is a plain deduction. 0 skips this month's instalment. What the generator
       would have taken is MIN(monthly, remaining), before the net cap */
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT ed.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign], ed.NewAmount, a.CurrencyCode, 'Advance', a.SalaryAdvanceId, NULL, NULL,
           CASE WHEN ed.NewAmount > a.RemainingAmount
                THEN CONCAT(N'Remaining after this: 0.00 (', FORMAT(ed.NewAmount - a.RemainingAmount, '0.00'), N' more than was still owed on the advance)')
                ELSE CONCAT(N'Remaining after this: ', FORMAT(a.RemainingAmount - ed.NewAmount, '0.00')) END, 75
    FROM #g128_Edit ed
    JOIN #Emp x ON x.PayslipId = ed.PayslipId
    JOIN payroll.SALARY_ADVANCE a ON a.SalaryAdvanceId = ed.SourceId AND a.EmployeeId = x.EmployeeId AND a.IsSettled = 0
                                 AND a.RemainingAmount > 0 AND a.FirstDeductionPeriod <= @Period AND a.CurrencyCode = ed.CurrencyCode
    JOIN #CT ct ON ct.Code = 'ADVANCE' AND ct.ComponentTypeId = ed.ComponentTypeId
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Advance' AND ed.NewAmount > 0;
    INSERT INTO #g128_Applied (PayslipLineId, LineEditId, ComputedAmount)
    SELECT l.PayslipLineId, ed.LineEditId, CASE WHEN a.MonthlyDeduction < a.RemainingAmount THEN a.MonthlyDeduction ELSE a.RemainingAmount END
    FROM #g128_Edit ed
    JOIN #Emp x ON x.PayslipId = ed.PayslipId
    JOIN payroll.SALARY_ADVANCE a ON a.SalaryAdvanceId = ed.SourceId AND a.EmployeeId = x.EmployeeId AND a.IsSettled = 0
                                 AND a.RemainingAmount > 0 AND a.FirstDeductionPeriod <= @Period AND a.CurrencyCode = ed.CurrencyCode
    JOIN #CT ct ON ct.Code = 'ADVANCE' AND ct.ComponentTypeId = ed.ComponentTypeId
    LEFT JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ed.PayslipId AND l.SourceType = 'Advance' AND l.SourceId = a.SalaryAdvanceId
    WHERE ed.IsAdded = 0 AND ed.SourceType = 'Advance';

    /* -- H. ADVANCES, LAST (script 86, D8): MIN(monthly, remaining) - and never more than the net -- */
    ;WITH net AS (
        SELECT l.PayslipId, l.CurrencyCode,
               SUM(CASE WHEN l.Category='Earning' THEN l.Amount WHEN l.Category='Deduction' THEN -l.Amount ELSE 0 END) AS NetBefore
        FROM payroll.PAYSLIP_LINE l
        JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId AND ps.PayrollRunId=@PayrollRunId
        GROUP BY l.PayslipId, l.CurrencyCode
    ), adv AS (
        SELECT x.PayslipId, a.SalaryAdvanceId, a.CurrencyCode, a.RemainingAmount,
               CASE WHEN a.MonthlyDeduction < a.RemainingAmount THEN a.MonthlyDeduction ELSE a.RemainingAmount END AS Wanted,
               ISNULL(SUM(CASE WHEN a.MonthlyDeduction < a.RemainingAmount THEN a.MonthlyDeduction ELSE a.RemainingAmount END)
                          OVER (PARTITION BY x.PayslipId, a.CurrencyCode ORDER BY a.SalaryAdvanceId ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS WantedBefore
        FROM #Emp x
        JOIN payroll.SALARY_ADVANCE a ON a.EmployeeId=x.EmployeeId
        WHERE a.IsSettled=0 AND a.RemainingAmount > 0 AND a.FirstDeductionPeriod <= @Period
          /* script 128: an instalment HR edited was deducted above */
          AND NOT EXISTS (SELECT 1 FROM #g128_Applied ap JOIN #g128_Edit ed ON ed.LineEditId = ap.LineEditId
                          WHERE ed.SourceType = 'Advance' AND ed.SourceId = a.SalaryAdvanceId AND ed.PayslipId = x.PayslipId)
    ), capped AS (
        SELECT v.*, n.NetBefore,
               CASE WHEN ISNULL(n.NetBefore,0) - v.WantedBefore <= 0 THEN CAST(0 AS DECIMAL(18,2))
                    WHEN v.Wanted <= ISNULL(n.NetBefore,0) - v.WantedBefore THEN v.Wanted
                    ELSE CAST(ISNULL(n.NetBefore,0) - v.WantedBefore AS DECIMAL(18,2)) END AS Taken
        FROM adv v LEFT JOIN net n ON n.PayslipId=v.PayslipId AND n.CurrencyCode=v.CurrencyCode
    )
    INSERT INTO payroll.PAYSLIP_LINE
        (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
         SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
    SELECT c.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign],
           c.Taken, c.CurrencyCode, 'Advance', c.SalaryAdvanceId, NULL, NULL,
           CASE WHEN c.Taken < c.Wanted
                THEN CONCAT(N'Instalment of ', FORMAT(c.Wanted,'0.00'), N' capped at the net: ', FORMAT(c.Wanted - c.Taken,'0.00'),
                            N' carried to the next run. Remaining after this: ', FORMAT(c.RemainingAmount - c.Taken,'0.00'))
                ELSE CONCAT(N'Remaining after this: ', FORMAT(c.RemainingAmount - c.Taken,'0.00')) END, 75
    FROM capped c
    JOIN #CT ct ON ct.Code='ADVANCE'
    WHERE c.Taken > 0;

    /* -- totals, attendance story, comparable net, warnings -- */
    UPDATE ps SET
        GrossUsd = ISNULL(t.GU,0), GrossLbp = ISNULL(t.GL,0),
        DeductionsUsd = ISNULL(t.DU,0), DeductionsLbp = ISNULL(t.DL,0),
        NetUsd = ISNULL(t.GU,0)-ISNULL(t.DU,0), NetLbp = ISNULL(t.GL,0)-ISNULL(t.DL,0),
        EmployerCostUsd = ISNULL(t.EU,0), EmployerCostLbp = ISNULL(t.EL,0)
    FROM payroll.PAYSLIP ps
    LEFT JOIN (
        SELECT l.PayslipId,
            SUM(IIF(l.Category='Earning'      AND l.CurrencyCode='USD', l.Amount,0)) AS GU,
            SUM(IIF(l.Category='Earning'      AND l.CurrencyCode='LBP', l.Amount,0)) AS GL,
            SUM(IIF(l.Category='Deduction'    AND l.CurrencyCode='USD', l.Amount,0)) AS DU,
            SUM(IIF(l.Category='Deduction'    AND l.CurrencyCode='LBP', l.Amount,0)) AS DL,
            SUM(IIF(l.Category='EmployerCost' AND l.CurrencyCode='USD', l.Amount,0)) AS EU,
            SUM(IIF(l.Category='EmployerCost' AND l.CurrencyCode='LBP', l.Amount,0)) AS EL
        FROM payroll.PAYSLIP_LINE l GROUP BY l.PayslipId
    ) t ON t.PayslipId=ps.PayslipId
    WHERE ps.PayrollRunId=@PayrollRunId;

    /* QA3 LEV-17: the payslip's leave days are what the approved leaves cost on the days inside the period and the
       employment (script 99's allocation: working days, half a day = 0.5), paid or unpaid by the type as approved */
    UPDATE ps SET
        NetPrimary = payroll.fn_ToPrimary(@PayrollRunId, ps.NetUsd, 'USD')
                   + CASE WHEN ps.NetLbp = 0 THEN 0 ELSE payroll.fn_ToPrimary(@PayrollRunId, ps.NetLbp, 'LBP') END,
        PaidDayFraction = att.Paid, UnpaidLeaveDays = lv.Unpaid,
        PaidLeaveDays = lv.Paid, OvertimeMinutes = ot.Mins
    FROM payroll.PAYSLIP ps
    JOIN #Emp x ON x.PayslipId = ps.PayslipId
    OUTER APPLY (SELECT CAST(SUM(a.DayFraction) AS DECIMAL(6,2)) AS Paid
                 FROM attendance.ATTENDANCE_RECORD a
                 WHERE a.EmployeeId=ps.EmployeeId AND a.WorkDate BETWEEN x.EmpFrom AND x.EmpTo) att
    OUTER APPLY (SELECT CAST(SUM(IIF(ISNULL(lr.PaidSnapshot, lt.IsPaid)=0, dd.D, 0)) AS DECIMAL(6,2)) AS Unpaid,
                        CAST(SUM(IIF(ISNULL(lr.PaidSnapshot, lt.IsPaid)=1, dd.D, 0)) AS DECIMAL(6,2)) AS Paid
                 FROM workflow.LEAVE_REQUEST lr
                 JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId=lr.RequestInstanceId AND ri.[Status]='Approved'
                 JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId=lr.LeaveTypeId
                 CROSS APPLY (SELECT CASE WHEN lr.FromDate > x.EmpFrom THEN lr.FromDate ELSE x.EmpFrom END AS F,
                                     CASE WHEN ISNULL(lr.ApprovedToDate, lr.ToDate) < x.EmpTo THEN ISNULL(lr.ApprovedToDate, lr.ToDate) ELSE x.EmpTo END AS T) w
                 CROSS APPLY (SELECT CAST(ISNULL(SUM(ld.Part), 0) AS DECIMAL(6,2)) AS D
                              FROM hr.fn_LeaveRequestDays(lr.LeaveRequestId, 0) ld WHERE ld.WorkDate BETWEEN w.F AND w.T) dd
                 WHERE lr.EmployeeId=ps.EmployeeId AND w.F <= w.T) lv
    OUTER APPLY (SELECT SUM(l.Quantity) AS Mins FROM payroll.PAYSLIP_LINE l
                 WHERE l.PayslipId=ps.PayslipId AND l.SourceType='Overtime') ot
    WHERE ps.PayrollRunId=@PayrollRunId;

    UPDATE ps SET Notes = NULLIF(LTRIM(CONCAT(
        CASE WHEN x.EmpTo < x.EmpFrom
             THEN CONCAT(N' Settlement only: left on ', CONVERT(NVARCHAR(10), x.TerminationDate, 23), N'.')
             WHEN NOT EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE l JOIN #CT c ON c.ComponentTypeId=l.ComponentTypeId AND c.Code='BASIC'
                              WHERE l.PayslipId=ps.PayslipId AND l.SourceType='Salary')
             THEN N' NO BASIC SALARY ON FILE.' ELSE N'' END,
        /* a component paid in two currencies over the same days is paid twice: say so (QA3 PAY-6) */
        IIF(EXISTS (SELECT 1 FROM hr.SALARY_COMPONENT s1
                    JOIN hr.SALARY_COMPONENT s2 ON s2.EmployeeId=s1.EmployeeId AND s2.ComponentTypeId=s1.ComponentTypeId
                                               AND s2.CurrencyCode<>s1.CurrencyCode AND s2.SalaryComponentId>s1.SalaryComponentId
                    WHERE s1.EmployeeId=ps.EmployeeId
                      AND s1.EffectiveFrom <= x.EmpTo AND ISNULL(s1.EffectiveTo, x.EmpTo) >= x.EmpFrom
                      AND s2.EffectiveFrom <= x.EmpTo AND ISNULL(s2.EffectiveTo, x.EmpTo) >= x.EmpFrom
                      AND s1.EffectiveFrom <= ISNULL(s2.EffectiveTo, x.EmpTo) AND s2.EffectiveFrom <= ISNULL(s1.EffectiveTo, x.EmpTo)),
            N' THE SAME SALARY COMPONENT RUNS IN TWO CURRENCIES OVER THE SAME DAYS - check the salary tab.', N''),
        IIF(ps.NetUsd < 0 OR ps.NetLbp < 0, N' NEGATIVE NET - review deductions.', N''))), N'')
    FROM payroll.PAYSLIP ps
    JOIN #Emp x ON x.PayslipId = ps.PayslipId
    WHERE ps.PayrollRunId=@PayrollRunId;

    /* script 128: what the generator computed under each edited line, and whether this generation applied it. The first
       generation that applies an edit whose ComputedAtEdit is unknown (a capped deduction, a net-capped advance) records
       it. An edit not applied (its line is no longer computed) is kept, shown as not applied, never written in the notes */
    SET @GenAt = SYSUTCDATETIME();
    UPDATE le SET ComputedAmount = a.ComputedAmount,
                  AppliedGeneratedAt = CASE WHEN a.LineEditId IS NULL THEN NULL ELSE @GenAt END,
                  ComputedAtEdit = CASE WHEN le.ComputedAtEdit IS NULL AND a.LineEditId IS NOT NULL AND le.IsAdded = 0
                                        THEN ISNULL(a.ComputedAmount, 0) ELSE le.ComputedAtEdit END
    FROM payroll.PAYSLIP_LINE_EDIT le
    LEFT JOIN (SELECT LineEditId, MAX(ComputedAmount) AS ComputedAmount FROM #g128_Applied GROUP BY LineEditId) a ON a.LineEditId = le.LineEditId
    WHERE le.PayrollRunId = @PayrollRunId;
    SELECT @EditsApplied = COUNT(DISTINCT LineEditId) FROM #g128_Applied;
    SELECT @EditsNot = COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @PayrollRunId AND AppliedGeneratedAt IS NULL;
    SELECT @EditsChanged = COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT
    WHERE PayrollRunId = @PayrollRunId AND AppliedGeneratedAt = @GenAt AND IsAdded = 0
      AND ComputedAtEdit IS NOT NULL AND ISNULL(ComputedAmount, 0) <> ComputedAtEdit;
    SELECT @FullN = COUNT(*) FROM #Emp WHERE Basis = 'Full';

    /* QA3 PAY-5: what every payslip was computed from, and the run-wide inputs - Approve compares them */
    INSERT INTO payroll.PAYSLIP_INPUT (PayslipId, Source, RowsCount, Fingerprint)
    SELECT ps.PayslipId, i.Source, i.RowsCount, i.Fingerprint
    FROM payroll.PAYSLIP ps
    CROSS APPLY payroll.fn_PayslipInputs(@PayrollRunId, ps.EmployeeId) i
    WHERE ps.PayrollRunId=@PayrollRunId;

    UPDATE payroll.PAYROLL_RUN
    SET GeneratedAt = @GenAt, GeneratedUpTo = @UpTo,   -- script 128: the value the applied edits carry
        InputsFingerprint = (SELECT c.Fingerprint FROM payroll.fn_RunConfig(@PayrollRunId) c)
    WHERE PayrollRunId=@PayrollRunId;

    DECLARE @Count INT=(SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId=@PayrollRunId);
    DECLARE @Warn INT=(SELECT COUNT(*) FROM payroll.PAYSLIP
                       WHERE PayrollRunId=@PayrollRunId AND Notes IS NOT NULL AND Notes<>N'');
    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId,[Action],ActedByUserId,Detail)
    VALUES (@PayrollRunId,'Generated',@ActedByUserId,
            LEFT(CONCAT(@Count,N' payslip(s), ',@Warn,N' with warnings',
                   CASE WHEN @UpTo < @End THEN CONCAT(N'; attendance counted up to ',CONVERT(NVARCHAR(10),@UpTo,23),N' (completed days), later days as scheduled') ELSE N'' END,
                   CASE WHEN @Status = 'Draft' THEN CONCAT(N'; rates read as of ', CONVERT(NVARCHAR(10), @End, 23)) ELSE N'; rates as frozen at review' END,
                   /* script 128 */
                   IIF(@EditsApplied + @EditsNot > 0,
                       CONCAT(N'; ', @EditsApplied, N' line edit(s) applied', IIF(@EditsNot > 0, CONCAT(N', ', @EditsNot, N' not applied'), N''),
                              IIF(@EditsChanged > 0, CONCAT(N', ', @EditsChanged, N' to confirm'), N'')), N''),
                   IIF(@FullN > 0, CONCAT(N'; ', @FullN, N' on full salary'), N'')), 500));
    COMMIT TRAN;

    SELECT @PayrollRunId AS PayrollRunId, @Count AS PayslipCount, @Warn AS PayslipsWithWarnings;
END;

GO

/* ------------------------- 6. approve: the Owner approves what the list of changes showed ------------------------- */
/* ---------------------------------------------------------------- 7c. a run that pays an exempt person is never locked (script 103's body; the change is marked 'script 124').
   script 128: the generation the Owner's list of changes showed, no change saved after the last generation, no edit
   to confirm, readiness for this run, and an advance never repaid below 0 (every change is marked 'script 128') */
CREATE OR ALTER PROCEDURE payroll.usp_PayrollRun_Approve
    @PayrollRunId INT, @ActedByUserId INT,
    @AllowEarlyLock BIT = 0,    -- QA3 PAY-3: the Owner explicitly locks a primary before its period is over
    @AsOfDate DATE = NULL,      -- the clock. NULL = today in Beirut; a caller passes a date only to test the rule
    @ExpectedGeneratedAt DATETIME2 = NULL   -- script 128: the generation the Owner's list of changes showed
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

    /* script 128: the Owner approves the figures the list of changes showed - a run regenerated after that (a line
       edited, a pay basis changed) is looked at again first */
    IF @ExpectedGeneratedAt IS NOT NULL AND @ExpectedGeneratedAt <> @Gen
    BEGIN RAISERROR('The run was regenerated after you opened it - a line was edited or a pay basis changed. Open it again, check it, then approve.',16,1); RETURN 1; END
    /* script 128: a pay basis change or a line edit saved after the last generation is not in the figures yet (both run types) */
    IF EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG g WHERE g.PayrollRunId = @PayrollRunId AND g.ActedAtUtc > @Gen)
    BEGIN RAISERROR('A change was saved after the run was last generated. Regenerate the run, check it, then approve.',16,1); RETURN 1; END
    /* script 128: an edited line whose computed figure moved after the edit was made (a raise recorded later, days derived
       again...) is never paid silently - HR keeps the edit (saves it again) or takes it back. Only Generate writes these
       columns, and it moves GeneratedAt: the claim below covers a generation in between */
    DECLARE @ChangedN INT, @ChangedWhat NVARCHAR(400);
    SELECT @ChangedN = COUNT(*),
           @ChangedWhat = LEFT(STRING_AGG(CAST(CONCAT(COALESCE(ps.EmployeeName, e.FullName, N'?'), N': ', COALESCE(ct.Name, N'a line')) AS NVARCHAR(MAX)), N', ')
                               WITHIN GROUP (ORDER BY COALESCE(ps.EmployeeName, e.FullName, N'?')), 300)
    FROM payroll.PAYSLIP_LINE_EDIT le
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = le.PayrollRunId AND ps.EmployeeId = le.EmployeeId
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = le.EmployeeId
    LEFT JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = le.ComponentTypeId
    WHERE le.PayrollRunId = @PayrollRunId AND le.AppliedGeneratedAt = @Gen AND le.IsAdded = 0
      AND le.ComputedAtEdit IS NOT NULL AND ISNULL(le.ComputedAmount, 0) <> le.ComputedAtEdit;
    IF @ChangedN > 0
    BEGIN
        RAISERROR(N'%d edited line(s) were computed differently after they were edited (%s). HR keeps each edit (saves it again) or takes it back, then approve.',16,1,@ChangedN,@ChangedWhat);
        RETURN 1;
    END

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
        EXEC @rc = payroll.usp_PayrollRun_AssertReady @PeriodYearMonth = @Period, @AsOfDate = @Today, @PayrollRunId = @PayrollRunId;   -- script 128: per run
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
    WHERE PayrollRunId=@PayrollRunId AND [Status]='Review' AND GeneratedAt=@Gen
      /* script 128: and no change saved since that generation (one committed between the checks above and here) */
      AND NOT EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG g WHERE g.PayrollRunId = @PayrollRunId AND g.ActedAtUtc > @Gen);
    IF @@ROWCOUNT <> 1
    BEGIN
        ROLLBACK TRAN;
        RAISERROR('This run changed while it was being approved - approved, regenerated or cancelled by someone else. Open it again.',16,1);
        RETURN 1;
    END

    /* script 128: the record's own figure behind each edited tip, expense and advance line, kept as it stands now - BEFORE
       the statements below repay the advances. From now on the record of changes says how far above its record a line
       went with this figure, and the cost sent to SIS (payroll.usp_SisPosting_Costs) counts the part above it. */
    UPDATE le SET SourceLimitAtApproval = lim.SourceLimit
    FROM payroll.PAYSLIP_LINE_EDIT le
    CROSS APPLY payroll.fn_LineEdit_SourceLimit(le.SourceType, le.SourceId, le.EmployeeId, le.CurrencyCode) lim
    WHERE le.PayrollRunId = @PayrollRunId AND le.IsAdded = 0 AND le.SourceType IN ('Tip','Expense','Advance');
    DECLARE @AboveN INT = (SELECT COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT le
                           WHERE le.PayrollRunId = @PayrollRunId AND le.AppliedGeneratedAt = @Gen AND le.IsAdded = 0
                             AND le.SourceType IN ('Tip','Expense','Advance') AND le.NewAmount > le.SourceLimitAtApproval);

    UPDATE er SET ReimbursedInPayrollAt=SYSUTCDATETIME()
    FROM workflow.EXPENSE_REIMBURSEMENT er
    WHERE er.ReimbursedInPayrollAt IS NULL
      AND EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE l
                  JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
                  WHERE ps.PayrollRunId=@PayrollRunId
                    AND l.SourceType='Expense' AND l.SourceId=er.ExpenseReimbursementId);

    /* script 128: an instalment HR raised above what was still owed repays the advance to 0, never below - the rest was a
       plain deduction */
    UPDATE a SET RemainingAmount = CASE WHEN a.RemainingAmount - d.Deducted < 0 THEN 0 ELSE a.RemainingAmount - d.Deducted END,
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

    /* script 128: what the approved figures hold of the changes made by hand */
    DECLARE @EditN INT = (SELECT COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @PayrollRunId AND AppliedGeneratedAt = @Gen),
            /* kept but matching no line now (the leave was withdrawn, the person set to full salary...): named too */
            @NotAppliedN INT = (SELECT COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @PayrollRunId
                                AND (AppliedGeneratedAt IS NULL OR AppliedGeneratedAt <> @Gen)),
            @FullN INT = (SELECT COUNT(*) FROM payroll.PAYSLIP ps
                          JOIN payroll.fn_PayBasis_ForRun(@PayrollRunId) b ON b.EmployeeId = ps.EmployeeId AND b.Basis = 'Full'
                          WHERE ps.PayrollRunId = @PayrollRunId);
    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId,[Action],ActedByUserId,Detail)
    VALUES (@PayrollRunId,'Approved',@ActedByUserId,
            LEFT(CONCAT(N'Locked by the Owner; expenses stamped, advances reduced, adjustments applied, settlements stamped, leave payouts settled in the ledger',
                   CASE WHEN @Early = 1
                        THEN CONCAT(N'; EARLY LOCK on ', CONVERT(NVARCHAR(10), @Today, 23), N': days after ',
                                    CONVERT(NVARCHAR(10), ISNULL(@GenUpTo, DATEADD(DAY, -1, @Today)), 23), N' paid as scheduled')
                        ELSE N'' END,
                   IIF(@EditN > 0, CONCAT(N'; ', @EditN, N' line edit(s)'), N''),            -- script 128
                   IIF(@AboveN > 0, CONCAT(N' (', @AboveN, N' above their record)'), N''),
                   IIF(@NotAppliedN > 0, CONCAT(N'; ', @NotAppliedN, N' line edit(s) not applied (they match no line)'), N''),
                   IIF(@FullN > 0, CONCAT(N'; ', @FullN, N' on full salary'), N'')), 500));
    COMMIT TRAN;

    SELECT @PayrollRunId AS PayrollRunId, 'Approved' AS [Status],
           (SELECT LockedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId=@PayrollRunId) AS LockedAt;
END;

GO

/* ------------------------- 7. the pay basis: create on full salary, change the run's, change a person's ------------------------- */
CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_CreateRun
    @PeriodYearMonth CHAR(7), @CreatedByUserId INT, @Notes NVARCHAR(500) = NULL, @Reason NVARCHAR(MAX) = NULL, @AsOfDate DATE = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: a primary run created ON FULL SALARY. usp_PayrollRun_Create does the creating (its body is not touched);
       the temporary table below tells its readiness gate that nobody's attendance is paid by this run, so attendance that
       is not ready yet does not stop it. Create's answer streams to the caller as it is. The basis is then written in a
       short transaction of its own: this is NOT one transaction - if that step fails, the run exists, paid by attendance,
       and the error comes after Create's answer (the API reads every result, then checks the basis row). */
    IF @CreatedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@CreatedByUserId, 'PAYROLL_BASIS_SET') = 0
    BEGIN RAISERROR('You may not change the pay basis of a payroll run.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END

    CREATE TABLE #pr128_CreateBasis (PayBasis VARCHAR(12) NOT NULL);
    INSERT INTO #pr128_CreateBasis (PayBasis) VALUES ('Full');
    DECLARE @rc INT;
    EXEC @rc = payroll.usp_PayrollRun_Create @PeriodYearMonth = @PeriodYearMonth, @CreatedByUserId = @CreatedByUserId,
                                              @Notes = @Notes, @RunType = 'Primary', @AsOfDate = @AsOfDate;
    DROP TABLE #pr128_CreateBasis;
    IF ISNULL(@rc, 1) <> 0 RETURN 1;      -- Create refused, in its own words: no basis, no record

    DECLARE @RunId INT;
    BEGIN TRAN;
    SELECT @RunId = PayrollRunId FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK)
    WHERE PeriodYearMonth = @PeriodYearMonth AND RunType = 'Primary' AND [Status] <> 'Cancelled';
    IF @RunId IS NULL
    BEGIN
        ROLLBACK TRAN;
        RAISERROR('The run was created by attendance; set it to full salary on its page.',16,1);
        RETURN 1;
    END
    INSERT INTO payroll.PAYROLL_RUN_BASIS (PayrollRunId, PayBasis, Reason, SetByUserId) VALUES (@RunId, 'Full', @Reason, @CreatedByUserId);
    INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, EmployeeId, Kind, [Action], OldBasis, NewBasis, Reason, ActedByUserId)
    VALUES (@RunId, NULL, 'RunBasis', 'Set', 'Attendance', 'Full', @Reason, @CreatedByUserId);
    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId, [Action], ActedByUserId, Detail)
    VALUES (@RunId, 'BasisChanged', @CreatedByUserId, LEFT(CONCAT(N'Pay basis: full salary from creation - ', @Reason), 500));
    COMMIT TRAN;
    RETURN 0;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_SetRun
    @PayrollRunId INT, @PayBasis VARCHAR(12) = NULL, @Reason NVARCHAR(MAX) = NULL, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: a primary run paid by attendance or on full salary, with a reason. The row is kept when the run goes back
       to attendance (it holds who and why); PAYROLL_EDIT_LOG keeps every change. The API regenerates the run right after. */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@ActedByUserId, 'PAYROLL_BASIS_SET') = 0
    BEGIN RAISERROR('You may not change the pay basis of a payroll run.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END
    SET @PayBasis = NULLIF(LTRIM(RTRIM(@PayBasis)), '');
    IF @PayBasis IS NULL OR @PayBasis NOT IN ('Attendance','Full') BEGIN RAISERROR('The pay basis is Attendance or Full.',16,1); RETURN 1; END
    SET @PayBasis = IIF(@PayBasis = 'Full', 'Full', 'Attendance');   -- its spelling, whatever the case typed

    /* the refusals come before this procedure opens its own transaction, then the run is locked and its status read again.
       (Under XACT_ABORT a refusal that a CALLER catches in TRY still leaves the caller's transaction uncommittable: trap
       21. The API opens no transaction around these procedures; the SQL tests keep refusals last.) */
    DECLARE @Status VARCHAR(12), @RunType VARCHAR(12), @Old VARCHAR(12);
    SELECT @Status = [Status], @RunType = RunType FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review') BEGIN RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    IF @RunType = 'Supplemental' BEGIN RAISERROR('A supplemental run pays signed adjustments only; it has no pay basis.',16,1); RETURN 1; END
    SET @Old = ISNULL((SELECT PayBasis FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @PayrollRunId), 'Attendance');
    IF @Old = @PayBasis
    BEGIN
        IF @PayBasis = 'Full' RAISERROR('The run is already on full salary.',16,1);
        ELSE RAISERROR('The run is already paid by attendance.',16,1);
        RETURN 1;
    END

    BEGIN TRAN;
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status NOT IN ('Draft','Review') BEGIN ROLLBACK TRAN; RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    SET @Old = ISNULL((SELECT PayBasis FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @PayrollRunId), 'Attendance');
    UPDATE payroll.PAYROLL_RUN_BASIS SET PayBasis = @PayBasis, Reason = @Reason, SetByUserId = @ActedByUserId, SetAtUtc = SYSUTCDATETIME()
    WHERE PayrollRunId = @PayrollRunId;
    IF @@ROWCOUNT = 0
        INSERT INTO payroll.PAYROLL_RUN_BASIS (PayrollRunId, PayBasis, Reason, SetByUserId) VALUES (@PayrollRunId, @PayBasis, @Reason, @ActedByUserId);
    INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, EmployeeId, Kind, [Action], OldBasis, NewBasis, Reason, ActedByUserId)
    VALUES (@PayrollRunId, NULL, 'RunBasis', 'Set', @Old, @PayBasis, @Reason, @ActedByUserId);
    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId, [Action], ActedByUserId, Detail)
    VALUES (@PayrollRunId, 'BasisChanged', @ActedByUserId,
            LEFT(CONCAT(N'Pay basis: ', IIF(@Old = 'Full', N'Full salary', N'Attendance'), N' -> ', IIF(@PayBasis = 'Full', N'Full salary', N'Attendance'),
                        N' (', @Reason, N')'), 500));
    COMMIT TRAN;
    SELECT @PayrollRunId AS PayrollRunId, CAST(NULL AS INT) AS EmployeeId, CAST(NULL AS INT) AS LineEditId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_SetEmployee
    @PayrollRunId INT, @EmployeeId INT, @Basis VARCHAR(12) = NULL, @Reason NVARCHAR(MAX) = NULL, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: one person paid the other way in one primary run (@Basis NULL: back to the run's pay basis), with a
       reason. Nobody sets their own, except the Owner and the Admin (they hold every permission; the Owner sees in red a
       change made by the person it pays). Taking a person's row away is allowed even when they left the run. */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@ActedByUserId, 'PAYROLL_BASIS_SET') = 0
    BEGIN RAISERROR('You may not change the pay basis of a payroll run.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END
    SET @Basis = NULLIF(LTRIM(RTRIM(@Basis)), '');
    IF @Basis IS NOT NULL AND @Basis NOT IN ('Attendance','Full') BEGIN RAISERROR('The pay basis is Attendance or Full.',16,1); RETURN 1; END
    IF @Basis IS NOT NULL SET @Basis = IIF(@Basis = 'Full', 'Full', 'Attendance');

    DECLARE @Status VARCHAR(12), @RunType VARCHAR(12), @Old VARCHAR(12), @Own VARCHAR(12),
            @Name NVARCHAR(150) = (SELECT FullName FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId);
    SET @Name = COALESCE(@Name, N'This employee');
    /* the refusals come before this procedure opens its own transaction (a caller that catches one in TRY under XACT_ABORT
       is still left with an uncommittable transaction: trap 21) */
    SELECT @Status = [Status], @RunType = RunType FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review') BEGIN RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    IF @RunType = 'Supplemental' BEGIN RAISERROR('A supplemental run pays signed adjustments only; it has no pay basis.',16,1); RETURN 1; END
    IF EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = @EmployeeId AND x.UserId = @ActedByUserId)
       AND security.fn_UserHasFullAccess(@ActedByUserId) = 0
    BEGIN RAISERROR('Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.',16,1); RETURN 1; END
    SELECT @Own = eb.Basis FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb WHERE eb.PayrollRunId = @PayrollRunId AND eb.EmployeeId = @EmployeeId;
    IF @Basis IS NULL AND @Own IS NULL BEGIN RAISERROR('%s already follows the pay basis of the run.',16,1,@Name); RETURN 1; END
    IF @Basis IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payroll.fn_RunEmployees(@PayrollRunId) re WHERE re.EmployeeId = @EmployeeId)
    BEGIN RAISERROR('%s is not in this run.',16,1,@Name); RETURN 1; END
    IF @Basis IS NOT NULL AND @Own = @Basis
    BEGIN
        IF @Basis = 'Full' RAISERROR('%s is already set to full salary in this run.',16,1,@Name);
        ELSE RAISERROR('%s is already set to attendance in this run.',16,1,@Name);
        RETURN 1;
    END

    BEGIN TRAN;
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status NOT IN ('Draft','Review') BEGIN ROLLBACK TRAN; RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    SET @Own = NULL;
    SELECT @Own = eb.Basis FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb WHERE eb.PayrollRunId = @PayrollRunId AND eb.EmployeeId = @EmployeeId;
    SET @Old = COALESCE(@Own, (SELECT PayBasis FROM payroll.PAYROLL_RUN_BASIS WHERE PayrollRunId = @PayrollRunId), 'Attendance');
    IF @Basis IS NULL
        DELETE FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS WHERE PayrollRunId = @PayrollRunId AND EmployeeId = @EmployeeId;
    ELSE
    BEGIN
        UPDATE payroll.PAYROLL_RUN_EMPLOYEE_BASIS SET Basis = @Basis, Reason = @Reason, SetByUserId = @ActedByUserId, SetAtUtc = SYSUTCDATETIME()
        WHERE PayrollRunId = @PayrollRunId AND EmployeeId = @EmployeeId;
        IF @@ROWCOUNT = 0
            INSERT INTO payroll.PAYROLL_RUN_EMPLOYEE_BASIS (PayrollRunId, EmployeeId, Basis, Reason, SetByUserId)
            VALUES (@PayrollRunId, @EmployeeId, @Basis, @Reason, @ActedByUserId);
    END
    INSERT INTO payroll.PAYROLL_EDIT_LOG (PayrollRunId, EmployeeId, Kind, [Action], OldBasis, NewBasis, Reason, ActedByUserId)
    VALUES (@PayrollRunId, @EmployeeId, 'EmpBasis', IIF(@Basis IS NULL, 'Cleared', 'Set'), @Old, @Basis, @Reason, @ActedByUserId);
    INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId, [Action], ActedByUserId, Detail)
    VALUES (@PayrollRunId, 'BasisChanged', @ActedByUserId,
            LEFT(CONCAT(@Name, N': pay basis ', IIF(@Old = 'Full', N'Full salary', N'Attendance'), N' -> ',
                        CASE WHEN @Basis IS NULL THEN N'the run''s' WHEN @Basis = 'Full' THEN N'Full salary' ELSE N'Attendance' END,
                        N' (', @Reason, N')'), 500));
    COMMIT TRAN;
    SELECT @PayrollRunId AS PayrollRunId, @EmployeeId AS EmployeeId, CAST(NULL AS INT) AS LineEditId;
END;
GO

/* ------------------------- 8. what a source record allows, for the warnings (no limit is enforced) ------------------------- */
CREATE OR ALTER FUNCTION payroll.fn_LineEdit_SourceLimit (@SourceType VARCHAR(20), @SourceId INT, @EmployeeId INT, @CurrencyCode CHAR(3))
RETURNS TABLE
AS RETURN
    /* script 128: the figure of the record behind a tip, expense or advance line - the tips distributed to the person, the
       expense claim as approved, what is still owed on the advance. Nothing refuses an edit above it (the owner's rule:
       an edited figure is paid as edited); the edit dialog and the Approve list say how far above it the line goes. */
    SELECT CAST(CASE @SourceType
                    WHEN 'Tip'     THEN (SELECT SUM(tl.Amount) FROM workflow.TIP_DISTRIBUTION_LINE tl
                                         WHERE tl.TipDistributionId = @SourceId AND tl.EmployeeId = @EmployeeId AND tl.CurrencyCode = @CurrencyCode)
                    WHEN 'Expense' THEN (SELECT ISNULL(er.ApprovedAmount, er.Amount) FROM workflow.EXPENSE_REIMBURSEMENT er
                                         WHERE er.ExpenseReimbursementId = @SourceId)
                    WHEN 'Advance' THEN (SELECT a.RemainingAmount FROM payroll.SALARY_ADVANCE a WHERE a.SalaryAdvanceId = @SourceId)
                END AS DECIMAL(18,2)) AS SourceLimit;
GO

/* ------------------------- 9. a line edited, set to 0, added, taken back ------------------------- */
CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_Save
    @PayrollRunId INT, @EmployeeId INT,
    @SourceType VARCHAR(20) = NULL, @SourceId INT = NULL, @ComponentTypeId INT = NULL, @CurrencyCode CHAR(3) = NULL,
    @LineEditId INT = NULL,                 -- a line added by hand: its edit (the key above is then not used)
    @SeenAmount DECIMAL(18,2) = NULL,       -- the figure the editor saw on the line
    @NewAmount DECIMAL(18,2) = NULL, @Reason NVARCHAR(MAX) = NULL, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: a payslip line edited by hand, found by its stable key (never by its id: every generation renumbers the
       lines). @SeenAmount must still be what the line reads, so a save never overwrites a figure the editor did not see -
       and while an edit of the line waits for the run to be regenerated, what the line reads is that edit's figure (the
       page shows it): a second editor who did not see it is refused instead of silently replacing it. 0 removes the line
       (a Salary, Adjustment or Separation line stays at 0.00). No upper limit (the owner's rule). The edit row remembers
       the computed figure it was decided against (ComputedAtEdit, D26); saving the same amount again confirms it
       ('Confirmed'). The API regenerates the run right after. */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@ActedByUserId, 'PAYROLL_LINE_EDIT') = 0
    BEGIN RAISERROR('You may not edit payslip lines.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END
    IF @NewAmount IS NULL BEGIN RAISERROR('Type the new amount (0 removes the line).',16,1); RETURN 1; END
    IF @NewAmount < 0 BEGIN RAISERROR('The amount cannot be negative. Type 0 to remove the line.',16,1); RETURN 1; END
    SET @SourceType = NULLIF(LTRIM(RTRIM(@SourceType)), '');
    SET @ComponentTypeId = NULLIF(@ComponentTypeId, 0);   -- a body without it reaches here as 0
    IF @LineEditId IS NULL AND (@SourceType IS NULL OR @SourceType = 'Manual' OR @ComponentTypeId IS NULL OR @CurrencyCode IS NULL)
    BEGIN RAISERROR('Say which line is edited: its kind, its record, its component and its currency.',16,1); RETURN 1; END

    DECLARE @Status VARCHAR(12), @Gen DATETIME2, @PayslipId INT, @Shown DECIMAL(18,2), @ShownText VARCHAR(30),
            @LineId INT, @LineAmount DECIMAL(18,2), @LineNote NVARCHAR(400), @LineName NVARCHAR(120),
            @EdId INT, @EdAmount DECIMAL(18,2), @EdApplied DATETIME2, @EdAtEdit DECIMAL(18,2), @EdComputed DECIMAL(18,2),
            @AtEdit DECIMAL(18,2), @Action VARCHAR(12), @ShownWaits BIT = 0;
    /* the refusals that need no lock come before this procedure opens its own transaction (a caller that catches one in
       TRY under XACT_ABORT is still left with an uncommittable transaction: trap 21) */
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review') BEGIN RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    IF EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = @EmployeeId AND x.UserId = @ActedByUserId)
       AND security.fn_UserHasFullAccess(@ActedByUserId) = 0
    BEGIN RAISERROR('Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.',16,1); RETURN 1; END

    BEGIN TRAN;
    SELECT @Status = [Status], @Gen = GeneratedAt FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status NOT IN ('Draft','Review') BEGIN ROLLBACK TRAN; RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    SET @PayslipId = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId AND EmployeeId = @EmployeeId);

    IF @LineEditId IS NOT NULL
    BEGIN
        /* a line added by hand: its own edit row */
        SELECT @EdId = le.LineEditId, @EdAmount = le.NewAmount, @EdApplied = le.AppliedGeneratedAt, @SourceType = le.SourceType,
               @SourceId = le.SourceId, @ComponentTypeId = le.ComponentTypeId, @CurrencyCode = le.CurrencyCode
        FROM payroll.PAYSLIP_LINE_EDIT le
        WHERE le.LineEditId = @LineEditId AND le.PayrollRunId = @PayrollRunId AND le.EmployeeId = @EmployeeId AND le.IsAdded = 1;
        IF @EdId IS NULL BEGIN ROLLBACK TRAN; RAISERROR('This added line was already removed. Open the payslip again.',16,1); RETURN 1; END
        SELECT TOP 1 @LineId = l.PayslipLineId, @LineAmount = l.Amount, @LineName = l.ComponentName
        FROM payroll.PAYSLIP_LINE l WHERE l.PayslipId = @PayslipId AND l.SourceType = 'Manual' AND l.SourceId = @LineEditId;
    END
    ELSE
    BEGIN
        SELECT TOP 1 @LineId = l.PayslipLineId, @LineAmount = l.Amount, @LineNote = l.Note, @LineName = l.ComponentName
        FROM payroll.PAYSLIP_LINE l
        WHERE l.PayslipId = @PayslipId AND l.SourceType = @SourceType AND ISNULL(l.SourceId, 0) = ISNULL(@SourceId, 0)
          AND l.ComponentTypeId = @ComponentTypeId AND l.CurrencyCode = @CurrencyCode
        ORDER BY l.PayslipLineId;
        SELECT @EdId = le.LineEditId, @EdAmount = le.NewAmount, @EdApplied = le.AppliedGeneratedAt, @EdAtEdit = le.ComputedAtEdit,
               @EdComputed = le.ComputedAmount
        FROM payroll.PAYSLIP_LINE_EDIT le
        WHERE le.PayrollRunId = @PayrollRunId AND le.EmployeeId = @EmployeeId AND le.IsAdded = 0 AND le.SourceType = @SourceType
          AND ISNULL(le.SourceId, 0) = ISNULL(@SourceId, 0) AND le.ComponentTypeId = @ComponentTypeId AND le.CurrencyCode = @CurrencyCode;
        IF @LineId IS NULL AND @EdId IS NULL
        BEGIN ROLLBACK TRAN; RAISERROR('This line is no longer on the payslip (the run was regenerated after you opened it). Open the payslip again.',16,1); RETURN 1; END
    END
    /* what the page shows for the line: the line as generated - or the edit's figure, for a line removed by an edit to 0
       (or no longer computed), and for an edit the current generation has not applied (saved since: it waits for the run
       to be regenerated) */
    IF @EdId IS NOT NULL AND (@LineId IS NULL OR @EdApplied IS NULL OR @Gen IS NULL OR @EdApplied <> @Gen)
        SELECT @Shown = @EdAmount, @ShownWaits = IIF(@LineId IS NOT NULL, 1, 0);
    ELSE
        SET @Shown = @LineAmount;
    IF @SeenAmount IS NULL OR @SeenAmount <> @Shown
    BEGIN
        SET @ShownText = FORMAT(@Shown, '0.00');
        ROLLBACK TRAN;
        IF @ShownWaits = 1
            RAISERROR('Somebody changed this line after you opened it: it now reads %s, waiting for the run to be regenerated. Open the payslip again.',16,1,@ShownText);
        ELSE
            RAISERROR('This line now reads %s (the run was regenerated after you opened it). Open the payslip again.',16,1,@ShownText);
        RETURN 1;
    END
    SET @LineName = COALESCE(@LineName, (SELECT Name FROM hr.COMPONENT_TYPE WHERE ComponentTypeId = @ComponentTypeId));

    IF @LineEditId IS NOT NULL
    BEGIN
        IF @NewAmount = 0
        BEGIN
            DELETE FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @EdId;
            SET @Action = 'Removed';
        END
        ELSE
        BEGIN
            UPDATE payroll.PAYSLIP_LINE_EDIT
            SET NewAmount = @NewAmount, Reason = @Reason, EditedByUserId = @ActedByUserId, EditedAtUtc = SYSUTCDATETIME(), AppliedGeneratedAt = NULL
            WHERE LineEditId = @EdId;
            SET @Action = 'Changed';
        END
    END
    ELSE
    BEGIN
        /* the computed figure this edit is decided against (D26): a saved edit applied in the current generation is
           confirmed against what was computed now; one not applied keeps its figure; a first edit takes the line as
           computed - unknown (NULL, the next generation records it) for a capped deduction or a net-capped advance */
        IF @EdId IS NOT NULL
            SET @AtEdit = CASE WHEN @Gen IS NOT NULL AND @EdApplied = @Gen THEN ISNULL(@EdComputed, 0) ELSE @EdAtEdit END;
        ELSE IF @SourceType IN ('Leave','Attendance','ExitPermission')
            SET @AtEdit = CASE WHEN CHARINDEX(N' - capped:', ISNULL(@LineNote, N'')) > 0 THEN NULL ELSE @LineAmount END;
        ELSE IF @SourceType = 'Advance'
            SET @AtEdit = (SELECT CASE WHEN @LineAmount = IIF(a.MonthlyDeduction < a.RemainingAmount, a.MonthlyDeduction, a.RemainingAmount)
                                       THEN @LineAmount END
                           FROM payroll.SALARY_ADVANCE a WHERE a.SalaryAdvanceId = @SourceId);
        ELSE
            SET @AtEdit = @LineAmount;
        SET @Action = CASE WHEN @EdId IS NOT NULL AND @EdAmount = @NewAmount THEN 'Confirmed' ELSE 'Edited' END;
        IF @EdId IS NULL
        BEGIN
            INSERT INTO payroll.PAYSLIP_LINE_EDIT
                (PayrollRunId, EmployeeId, IsAdded, SourceType, SourceId, ComponentTypeId, CurrencyCode, NewAmount, Reason, EditedByUserId, ComputedAtEdit)
            VALUES (@PayrollRunId, @EmployeeId, 0, @SourceType, @SourceId, @ComponentTypeId, @CurrencyCode, @NewAmount, @Reason, @ActedByUserId, @AtEdit);
            SET @EdId = SCOPE_IDENTITY();
        END
        ELSE
            UPDATE payroll.PAYSLIP_LINE_EDIT
            SET NewAmount = @NewAmount, Reason = @Reason, EditedByUserId = @ActedByUserId, EditedAtUtc = SYSUTCDATETIME(),
                AppliedGeneratedAt = NULL, ComputedAtEdit = @AtEdit
            WHERE LineEditId = @EdId;
    END
    INSERT INTO payroll.PAYROLL_EDIT_LOG
        (PayrollRunId, EmployeeId, Kind, [Action], LineEditId, ComponentTypeId, ComponentName, SourceType, SourceId, CurrencyCode,
         OldAmount, NewAmount, Reason, ActedByUserId)
    VALUES (@PayrollRunId, @EmployeeId, 'Line', @Action, @EdId, @ComponentTypeId, @LineName, @SourceType, @SourceId, @CurrencyCode,
            @Shown, @NewAmount, @Reason, @ActedByUserId);
    COMMIT TRAN;
    SELECT @PayrollRunId AS PayrollRunId, @EmployeeId AS EmployeeId, @EdId AS LineEditId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_Add
    @PayrollRunId INT, @EmployeeId INT, @ComponentTypeId INT = NULL, @Amount DECIMAL(18,2) = NULL, @CurrencyCode CHAR(3) = NULL,
    @InStatutoryBase BIT = NULL, @Label NVARCHAR(MAX) = NULL, @Reason NVARCHAR(MAX) = NULL, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: a line added by hand to one person's payslip (by run and employee: the payslip's id changes at every
       generation). SourceType 'Manual', USD or LBP (the payslip's totals have those two columns), its type's category and
       sign; the label is the line's note, which the employee reads (the reason never is). The types paid from their own
       record cannot be added. An NSSF or income tax line can be added on a primary run where none was computed: it is
       then an edit of that statutory line (never a second one), in the run's primary currency. */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@ActedByUserId, 'PAYROLL_LINE_EDIT') = 0
    BEGIN RAISERROR('You may not edit payslip lines.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END
    IF @Amount IS NULL OR @Amount <= 0 BEGIN RAISERROR('Type an amount above 0.',16,1); RETURN 1; END
    SET @Label = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Label, N'')), N'');
    IF LEN(@Label) > 200 BEGIN RAISERROR('The text shown on the payslip can be 200 characters at most.',16,1); RETURN 1; END
    SET @CurrencyCode = UPPER(NULLIF(LTRIM(RTRIM(@CurrencyCode)), ''));
    IF NULLIF(@ComponentTypeId, 0) IS NULL BEGIN RAISERROR('Choose the type of the line.',16,1); RETURN 1; END   -- a body without it reaches here as 0

    DECLARE @Code VARCHAR(30), @CtName NVARCHAR(120), @Active BIT, @Standing BIT;
    SELECT @Code = ct.SystemCode, @CtName = ct.Name, @Active = ct.IsActive, @Standing = ct.IsStanding
    FROM hr.COMPONENT_TYPE ct WHERE ct.ComponentTypeId = @ComponentTypeId;
    IF @CtName IS NULL BEGIN RAISERROR('There is no such component type.',16,1); RETURN 1; END
    IF @Active = 0 BEGIN RAISERROR('That component type is switched off.',16,1); RETURN 1; END
    IF @Code IN ('ADVANCE','EXPENSE','TIPS','LEAVE_PAYOUT','LEAVE_DEDUCTION','UNUSED_LEAVE','INDEMNITY')
    BEGIN
        RAISERROR('%s is paid from its own record (advances, expense claims, tips, leave and end-of-service settlements). Edit its line on the payslip instead, or pick another type.',16,1,@CtName);
        RETURN 1;
    END
    DECLARE @Statutory BIT = IIF(@Code IN ('NSSF_EMPLOYEE','NSSF_EMPLOYER','INCOME_TAX'), 1, 0);
    IF @Statutory = 0 AND (@CurrencyCode IS NULL OR @CurrencyCode NOT IN ('USD','LBP'))
    BEGIN RAISERROR('An added line is in USD or LBP.',16,1); RETURN 1; END

    DECLARE @Status VARCHAR(12), @RunType VARCHAR(12), @Primary CHAR(3), @PayslipId INT, @EdId INT,
            @Name NVARCHAR(150) = COALESCE((SELECT FullName FROM hr.EMPLOYEE WHERE EmployeeId = @EmployeeId), N'This employee');
    /* the refusals come before this procedure opens its own transaction (a caller that catches one in TRY under XACT_ABORT
       is still left with an uncommittable transaction: trap 21) */
    SELECT @Status = [Status], @RunType = RunType, @Primary = PrimaryCurrency FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL BEGIN RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review') BEGIN RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    IF EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = @EmployeeId AND x.UserId = @ActedByUserId)
       AND security.fn_UserHasFullAccess(@ActedByUserId) = 0
    BEGIN RAISERROR('Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.',16,1); RETURN 1; END
    SET @PayslipId = (SELECT PayslipId FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId AND EmployeeId = @EmployeeId);
    IF @PayslipId IS NULL BEGIN RAISERROR('%s has no payslip in this run.',16,1,@Name); RETURN 1; END
    IF @Statutory = 1
    BEGIN
        IF @RunType = 'Supplemental' BEGIN RAISERROR('A supplemental run computes no NSSF or income tax.',16,1); RETURN 1; END
        SET @CurrencyCode = @Primary;
        IF EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE l WHERE l.PayslipId = @PayslipId AND l.SourceType = 'Statutory' AND l.ComponentTypeId = @ComponentTypeId)
           OR EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE_EDIT le WHERE le.PayrollRunId = @PayrollRunId AND le.EmployeeId = @EmployeeId AND le.IsAdded = 0
                      AND le.SourceType = 'Statutory' AND le.SourceId IS NULL AND le.ComponentTypeId = @ComponentTypeId AND le.CurrencyCode = @CurrencyCode)
        BEGIN RAISERROR('This payslip already has a %s line. Edit that line instead.',16,1,@CtName); RETURN 1; END
    END

    BEGIN TRAN;
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status NOT IN ('Draft','Review') BEGIN ROLLBACK TRAN; RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    /* the statutory line again, under the lock: two adds at the same moment both passed the check above, and the second
       must get its sentence, not the unique index's error */
    IF @Statutory = 1
       AND (EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP ps ON ps.PayslipId = l.PayslipId
                    WHERE ps.PayrollRunId = @PayrollRunId AND ps.EmployeeId = @EmployeeId AND l.SourceType = 'Statutory' AND l.ComponentTypeId = @ComponentTypeId)
            OR EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE_EDIT le WHERE le.PayrollRunId = @PayrollRunId AND le.EmployeeId = @EmployeeId AND le.IsAdded = 0
                       AND le.SourceType = 'Statutory' AND le.SourceId IS NULL AND le.ComponentTypeId = @ComponentTypeId AND le.CurrencyCode = @CurrencyCode))
    BEGIN ROLLBACK TRAN; RAISERROR('This payslip already has a %s line. Edit that line instead.',16,1,@CtName); RETURN 1; END
    IF @Statutory = 1
    BEGIN
        /* nothing was computed: a statutory edit whose computed figure is 0, so it reads "computed differently" the day NSSF
           or tax is computed for this person */
        INSERT INTO payroll.PAYSLIP_LINE_EDIT
            (PayrollRunId, EmployeeId, IsAdded, SourceType, SourceId, ComponentTypeId, CurrencyCode, NewAmount, Reason, EditedByUserId, ComputedAtEdit)
        VALUES (@PayrollRunId, @EmployeeId, 0, 'Statutory', NULL, @ComponentTypeId, @CurrencyCode, @Amount, @Reason, @ActedByUserId, 0);
    END
    ELSE
    BEGIN
        /* counts for NSSF and income tax: as asked, else the way the generator counts that kind of line; nothing is computed
           on a supplemental */
        SET @InStatutoryBase = CASE WHEN @RunType = 'Supplemental' THEN 0
                                    WHEN @InStatutoryBase IS NOT NULL THEN @InStatutoryBase
                                    WHEN @Standing = 1 OR @Code IN ('BASIC','OVERTIME','HOLIDAY_WORK','LATE','UNPAID_LEAVE','ABSENCE') THEN 1
                                    ELSE 0 END;
        INSERT INTO payroll.PAYSLIP_LINE_EDIT
            (PayrollRunId, EmployeeId, IsAdded, SourceType, SourceId, ComponentTypeId, CurrencyCode, NewAmount, InStatutoryBase, Label, Reason, EditedByUserId)
        VALUES (@PayrollRunId, @EmployeeId, 1, 'Manual', NULL, @ComponentTypeId, @CurrencyCode, @Amount, @InStatutoryBase, @Label, @Reason, @ActedByUserId);
    END
    SET @EdId = SCOPE_IDENTITY();
    INSERT INTO payroll.PAYROLL_EDIT_LOG
        (PayrollRunId, EmployeeId, Kind, [Action], LineEditId, ComponentTypeId, ComponentName, SourceType, SourceId, CurrencyCode,
         OldAmount, NewAmount, Reason, ActedByUserId)
    VALUES (@PayrollRunId, @EmployeeId, 'Line', 'Added', @EdId, @ComponentTypeId, @CtName, IIF(@Statutory = 1, 'Statutory', 'Manual'), NULL, @CurrencyCode,
            NULL, @Amount, @Reason, @ActedByUserId);
    COMMIT TRAN;
    SELECT @PayrollRunId AS PayrollRunId, @EmployeeId AS EmployeeId, @EdId AS LineEditId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_Revert
    @LineEditId INT, @Reason NVARCHAR(MAX) = NULL, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: an edit taken back - the computed figure again (or, for a line added by hand, the line goes) */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    IF security.fn_UserHasPermission(@ActedByUserId, 'PAYROLL_LINE_EDIT') = 0
    BEGIN RAISERROR('You may not edit payslip lines.',16,1); RETURN 1; END
    SET @Reason = NULLIF(TRIM(NCHAR(32) + NCHAR(9) + NCHAR(10) + NCHAR(13) FROM ISNULL(@Reason, N'')), N'');
    IF @Reason IS NULL BEGIN RAISERROR('Give a reason: the Owner reads it before approving.',16,1); RETURN 1; END
    IF LEN(@Reason) > 400 BEGIN RAISERROR('The reason can be 400 characters at most.',16,1); RETURN 1; END

    DECLARE @Run INT, @Emp INT;
    SELECT @Run = PayrollRunId, @Emp = EmployeeId FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @LineEditId;
    IF @Run IS NULL BEGIN RAISERROR('This change was already taken back.',16,1); RETURN 1; END
    DECLARE @Status VARCHAR(12) = (SELECT [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @Run),
            @IsAdded BIT, @SourceType VARCHAR(20), @SourceId INT, @Ct INT, @Ccy CHAR(3), @Amount DECIMAL(18,2), @CtName NVARCHAR(120);
    /* the refusals that need no lock come before this procedure opens its own transaction (a caller that catches one in
       TRY under XACT_ABORT is still left with an uncommittable transaction: trap 21) */
    IF @Status NOT IN ('Draft','Review') BEGIN RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    IF EXISTS (SELECT 1 FROM hr.EMPLOYEE x WHERE x.EmployeeId = @Emp AND x.UserId = @ActedByUserId)
       AND security.fn_UserHasFullAccess(@ActedByUserId) = 0
    BEGIN RAISERROR('Nobody changes their own pay, except the Owner and the Admin. Ask another person who may edit payroll.',16,1); RETURN 1; END

    BEGIN TRAN;
    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @Run;
    SET @Emp = NULL;
    SELECT @Emp = le.EmployeeId, @IsAdded = le.IsAdded, @SourceType = le.SourceType, @SourceId = le.SourceId, @Ct = le.ComponentTypeId,
           @Ccy = le.CurrencyCode, @Amount = le.NewAmount, @CtName = ct.Name
    FROM payroll.PAYSLIP_LINE_EDIT le LEFT JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = le.ComponentTypeId
    WHERE le.LineEditId = @LineEditId;
    IF @Emp IS NULL BEGIN ROLLBACK TRAN; RAISERROR('This change was already taken back.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review') BEGIN ROLLBACK TRAN; RAISERROR('The pay basis and payslip lines can be changed only while the run is a Draft or in Review. An approved run is locked - corrections go to the next period.',16,1); RETURN 1; END
    DELETE FROM payroll.PAYSLIP_LINE_EDIT WHERE LineEditId = @LineEditId;
    INSERT INTO payroll.PAYROLL_EDIT_LOG
        (PayrollRunId, EmployeeId, Kind, [Action], LineEditId, ComponentTypeId, ComponentName, SourceType, SourceId, CurrencyCode,
         OldAmount, NewAmount, Reason, ActedByUserId)
    VALUES (@Run, @Emp, 'Line', IIF(@IsAdded = 1, 'Removed', 'Reverted'), @LineEditId, @Ct, @CtName, @SourceType, @SourceId, @Ccy,
            @Amount, NULL, @Reason, @ActedByUserId);
    COMMIT TRAN;
    SELECT @Run AS PayrollRunId, @Emp AS EmployeeId, @LineEditId AS LineEditId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_ApplySupplemental
    @PayrollRunId INT, @ActedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    /* script 128: the edits of a SUPPLEMENTAL run, applied right after production's generator (and 124's clean-up) in the
       API's transaction - that generator is production's own and is not redefined. Its adjustment lines take their edit
       (0.00 kept: the adjustment is then consumed at 0 when the run is approved), the lines added by hand are added, and
       the payslips' totals, comparable net and warning are recomputed with that generator's own statements. A run with no
       edit is left exactly as the generator made it. */
    IF @ActedByUserId IS NULL BEGIN RAISERROR('Who made the change must be known.',16,1); RETURN 1; END
    DECLARE @Status VARCHAR(12), @RunType VARCHAR(12), @Gen DATETIME2, @EditsApplied INT = 0, @EditsNot INT = 0;
    BEGIN TRAN;
    SELECT @Status = [Status], @RunType = RunType, @Gen = GeneratedAt FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL BEGIN ROLLBACK TRAN; RAISERROR('No such payroll run.',16,1); RETURN 1; END
    IF @RunType <> 'Supplemental' BEGIN ROLLBACK TRAN; RAISERROR('This is a primary run.',16,1); RETURN 1; END
    IF @Status NOT IN ('Draft','Review')
    BEGIN ROLLBACK TRAN; RAISERROR('This run is locked. A locked run is never regenerated - corrections go to the next period.',16,1); RETURN 1; END

    IF EXISTS (SELECT 1 FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @PayrollRunId)
    BEGIN
        SELECT le.LineEditId, ps.PayslipId, le.IsAdded, le.SourceType, le.SourceId, le.ComponentTypeId, le.CurrencyCode, le.NewAmount, le.Label
        INTO #s128_Edit
        FROM payroll.PAYSLIP_LINE_EDIT le
        JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = le.PayrollRunId AND ps.EmployeeId = le.EmployeeId
        WHERE le.PayrollRunId = @PayrollRunId;
        CREATE TABLE #s128_Applied (PayslipLineId INT NULL, LineEditId INT NOT NULL, ComputedAmount DECIMAL(18,2) NULL);

        /* the adjustment lines: the typed figure wins, 0.00 is kept */
        UPDATE l SET Amount = ed.NewAmount, UnitAmount = NULL
        OUTPUT inserted.PayslipLineId, ed.LineEditId, deleted.Amount INTO #s128_Applied (PayslipLineId, LineEditId, ComputedAmount)
        FROM payroll.PAYSLIP_LINE l
        JOIN #s128_Edit ed ON ed.PayslipId = l.PayslipId AND ed.IsAdded = 0 AND ed.SourceType = l.SourceType
                          AND ISNULL(ed.SourceId, 0) = ISNULL(l.SourceId, 0) AND ed.ComponentTypeId = l.ComponentTypeId AND ed.CurrencyCode = l.CurrencyCode
        WHERE l.SourceType = 'Adjustment';
        /* the lines added by hand */
        INSERT INTO payroll.PAYSLIP_LINE
            (PayslipId,ComponentTypeId,ComponentName,Category,[Sign],Amount,CurrencyCode,
             SourceType,SourceId,Quantity,UnitAmount,Note,SortOrder)
        OUTPUT inserted.PayslipLineId, inserted.SourceId, NULL INTO #s128_Applied (PayslipLineId, LineEditId, ComputedAmount)
        SELECT ed.PayslipId, ct.ComponentTypeId, ct.Name, ct.Category, ct.[Sign], ed.NewAmount, ed.CurrencyCode,
               'Manual', ed.LineEditId, NULL, NULL, ed.Label, 57
        FROM #s128_Edit ed
        JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = ed.ComponentTypeId
        WHERE ed.IsAdded = 1 AND ed.NewAmount > 0;

        /* every currency of the run's lines needs a rate in the run (a line added in LBP to a run whose snapshot has none):
           added as of the period end, as Generate does (QA3 REL-11); none on file refuses, never converted to 0 */
        DECLARE @Primary CHAR(3), @End DATE, @Period CHAR(7), @NoRate CHAR(3),
                @RateType VARCHAR(20) = ISNULL((SELECT SettingValue FROM core.SETTING WHERE SettingKey = 'PayrollRateType'), 'Official');
        SELECT @Primary = PrimaryCurrency, @End = PeriodEnd, @Period = PeriodYearMonth FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
        INSERT INTO payroll.PAYROLL_RUN_RATE (PayrollRunId,FromCurrency,ToCurrency,Rate,RateType,SourceEffectiveDate)
        SELECT @PayrollRunId, c.CurrencyCode, @Primary, x.Rate, x.RateType, x.EffectiveDate
        FROM (SELECT DISTINCT l.CurrencyCode FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
              WHERE ps.PayrollRunId=@PayrollRunId AND l.CurrencyCode <> @Primary) c
        CROSS APPLY (SELECT TOP 1 CAST(CASE WHEN er.FromCurrency=c.CurrencyCode THEN er.Rate ELSE 1.0/er.Rate END AS DECIMAL(28,12)) AS Rate,
                            er.RateType, er.EffectiveDate
                     FROM core.EXCHANGE_RATE er
                     WHERE ((er.FromCurrency=c.CurrencyCode AND er.ToCurrency=@Primary) OR (er.FromCurrency=@Primary AND er.ToCurrency=c.CurrencyCode))
                       AND er.RateType=@RateType AND er.EffectiveDate <= @End AND er.Rate > 0
                     ORDER BY er.EffectiveDate DESC, er.ExchangeRateId DESC) x
        WHERE payroll.fn_RunRate(@PayrollRunId, c.CurrencyCode, @Primary) IS NULL;
        SET @NoRate = (SELECT TOP 1 l.CurrencyCode FROM payroll.PAYSLIP_LINE l JOIN payroll.PAYSLIP ps ON ps.PayslipId=l.PayslipId
                       WHERE ps.PayrollRunId=@PayrollRunId AND l.CurrencyCode <> @Primary
                         AND payroll.fn_RunRate(@PayrollRunId, l.CurrencyCode, @Primary) IS NULL);
        IF @NoRate IS NOT NULL
        BEGIN
            ROLLBACK TRAN;
            DECLARE @EndText VARCHAR(10) = CONVERT(VARCHAR(10), @End, 23);
            RAISERROR('No %s rate of type %s is on file for %s (on or before %s). Add it on Exchange rates, then generate the run again.',16,1,@NoRate,@RateType,@Period,@EndText);
            RETURN 1;
        END

        /* totals per currency, comparable net, warnings: payroll.usp_PayrollRun_GenerateSupplemental's own statements (its
           text is hash-guarded at the top of this script) */
        UPDATE ps SET
            GrossUsd = ISNULL(t.GU,0), GrossLbp = ISNULL(t.GL,0),
            DeductionsUsd = ISNULL(t.DU,0), DeductionsLbp = ISNULL(t.DL,0),
            NetUsd = ISNULL(t.GU,0)-ISNULL(t.DU,0), NetLbp = ISNULL(t.GL,0)-ISNULL(t.DL,0),
            EmployerCostUsd = ISNULL(t.EU,0), EmployerCostLbp = ISNULL(t.EL,0)
        FROM payroll.PAYSLIP ps
        LEFT JOIN (
            SELECT l.PayslipId,
                SUM(IIF(l.Category='Earning'      AND l.CurrencyCode='USD', l.Amount,0)) AS GU,
                SUM(IIF(l.Category='Earning'      AND l.CurrencyCode='LBP', l.Amount,0)) AS GL,
                SUM(IIF(l.Category='Deduction'    AND l.CurrencyCode='USD', l.Amount,0)) AS DU,
                SUM(IIF(l.Category='Deduction'    AND l.CurrencyCode='LBP', l.Amount,0)) AS DL,
                SUM(IIF(l.Category='EmployerCost' AND l.CurrencyCode='USD', l.Amount,0)) AS EU,
                SUM(IIF(l.Category='EmployerCost' AND l.CurrencyCode='LBP', l.Amount,0)) AS EL
            FROM payroll.PAYSLIP_LINE l GROUP BY l.PayslipId
        ) t ON t.PayslipId=ps.PayslipId
        WHERE ps.PayrollRunId=@PayrollRunId;

        UPDATE ps SET
            NetPrimary = CASE WHEN ps.NetUsd = 0 THEN 0 ELSE ISNULL(payroll.fn_ToPrimary(@PayrollRunId, ps.NetUsd, 'USD'), 0) END
                       + CASE WHEN ps.NetLbp = 0 THEN 0 ELSE ISNULL(payroll.fn_ToPrimary(@PayrollRunId, ps.NetLbp, 'LBP'), 0) END,
            /* the warning as the repository's generator writes it; the live server's generator writes its own note on
               every payslip ("Off-cycle payment..."), which stays unless the net is now negative */
            Notes = CASE WHEN ps.NetUsd < 0 OR ps.NetLbp < 0 THEN N'NEGATIVE NET - review deductions.'
                         WHEN ps.Notes = N'NEGATIVE NET - review deductions.' THEN NULL
                         ELSE ps.Notes END
        FROM payroll.PAYSLIP ps
        WHERE ps.PayrollRunId=@PayrollRunId;

        /* what was computed under each edit, and whether this generation applied it (section 5's rule) */
        UPDATE le SET ComputedAmount = a.ComputedAmount,
                      AppliedGeneratedAt = CASE WHEN a.LineEditId IS NULL THEN NULL ELSE @Gen END,
                      ComputedAtEdit = CASE WHEN le.ComputedAtEdit IS NULL AND a.LineEditId IS NOT NULL AND le.IsAdded = 0
                                            THEN ISNULL(a.ComputedAmount, 0) ELSE le.ComputedAtEdit END
        FROM payroll.PAYSLIP_LINE_EDIT le
        LEFT JOIN (SELECT LineEditId, MAX(ComputedAmount) AS ComputedAmount FROM #s128_Applied GROUP BY LineEditId) a ON a.LineEditId = le.LineEditId
        WHERE le.PayrollRunId = @PayrollRunId;
        SELECT @EditsApplied = COUNT(DISTINCT LineEditId) FROM #s128_Applied;
        SELECT @EditsNot = COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT WHERE PayrollRunId = @PayrollRunId AND AppliedGeneratedAt IS NULL;
        INSERT INTO payroll.PAYROLL_RUN_EVENT (PayrollRunId, [Action], ActedByUserId, Detail)
        VALUES (@PayrollRunId, 'LineEditsApplied', @ActedByUserId,
                CONCAT(@EditsApplied, N' line edit(s) applied', IIF(@EditsNot > 0, CONCAT(N', ', @EditsNot, N' not applied'), N'')));
    END
    COMMIT TRAN;
    SELECT @PayrollRunId AS PayrollRunId,
           (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId) AS PayslipCount,
           (SELECT COUNT(*) FROM payroll.PAYSLIP WHERE PayrollRunId = @PayrollRunId AND Notes IS NOT NULL AND Notes <> N'') AS PayslipsWithWarnings,
           @EditsApplied AS EditsApplied;
END;
GO

/* ------------------------- 10. the readers ------------------------- */
CREATE OR ALTER FUNCTION payroll.fn_LineEdit_ForRun (@PayrollRunId INT)
RETURNS TABLE
AS RETURN
    /* script 128: the current edits of a run as the pages show them - the line each maps to now, who made it last, whether
       the person the payslip pays edited, added or kept it at any point (red for the Owner: another person saving the same
       figure again does not clear it), the record's own figure for the warnings (as it is now while the run is open; once
       approved, as it stood at approval - the advance is repaid by then), and its state:
       Exempt (the person is set to "No salary, attendance or roster": grey, never applied), Waiting (saved after the last
       generation), Changed (applied, but the computed figure moved after the edit was made: Approve refuses), Applied,
       NotApplied (its line is no longer computed: kept, never blocks). */
    SELECT le.LineEditId, le.PayrollRunId, le.EmployeeId,
           COALESCE(ps.EmployeeName, e.FullName) AS EmployeeName,
           ps.PayslipId, cur.PayslipLineId, cur.Amount AS LineAmount,
           le.IsAdded, le.SourceType, le.SourceId, le.ComponentTypeId,
           COALESCE(cur.ComponentName, ct.Name) AS ComponentName, ct.SystemCode AS ComponentCode, ct.Category,
           le.CurrencyCode, le.ComputedAtEdit, le.ComputedAmount, le.NewAmount, le.InStatutoryBase, le.Label, le.Reason,
           le.EditedByUserId, COALESCE(ue.FullName, u.Username) AS EditedByName, le.EditedAtUtc,
           CAST(CASE WHEN e.UserId IS NOT NULL
                      AND (e.UserId = le.EditedByUserId
                           OR EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG g
                                      WHERE g.PayrollRunId = le.PayrollRunId AND g.LineEditId = le.LineEditId AND g.ActedByUserId = e.UserId
                                        AND g.[Action] IN ('Edited','Added','Changed','Confirmed')))
                     THEN 1 ELSE 0 END AS BIT) AS ByPersonPaid,
           CAST(CASE WHEN e.IsExempt = 1 THEN 'Exempt'
                     WHEN r.GeneratedAt IS NULL OR le.EditedAtUtc > r.GeneratedAt THEN 'Waiting'
                     WHEN le.AppliedGeneratedAt = r.GeneratedAt
                          THEN CASE WHEN le.IsAdded = 0 AND le.ComputedAtEdit IS NOT NULL AND ISNULL(le.ComputedAmount, 0) <> le.ComputedAtEdit
                                    THEN 'Changed' ELSE 'Applied' END
                     ELSE 'NotApplied' END AS VARCHAR(12)) AS [State],
           CAST(CASE WHEN r.[Status] = 'Approved' THEN le.SourceLimitAtApproval ELSE lim.SourceLimit END AS DECIMAL(18,2)) AS SourceLimit
    FROM payroll.PAYSLIP_LINE_EDIT le
    JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = le.PayrollRunId
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = le.EmployeeId
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = le.PayrollRunId AND ps.EmployeeId = le.EmployeeId
    LEFT JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = le.ComponentTypeId
    LEFT JOIN security.[USER] u ON u.UserId = le.EditedByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = le.EditedByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) ue
    OUTER APPLY (SELECT TOP 1 l.PayslipLineId, l.Amount, l.ComponentName
                 FROM payroll.PAYSLIP_LINE l
                 WHERE l.PayslipId = ps.PayslipId
                   AND ((le.IsAdded = 1 AND l.SourceType = 'Manual' AND l.SourceId = le.LineEditId)
                     OR (le.IsAdded = 0 AND l.SourceType = le.SourceType AND ISNULL(l.SourceId, 0) = ISNULL(le.SourceId, 0)
                         AND l.ComponentTypeId = le.ComponentTypeId AND l.CurrencyCode = le.CurrencyCode))
                 ORDER BY l.PayslipLineId) cur
    OUTER APPLY payroll.fn_LineEdit_SourceLimit(le.SourceType, le.SourceId, le.EmployeeId, le.CurrencyCode) lim
    WHERE le.PayrollRunId = @PayrollRunId;
GO

CREATE OR ALTER FUNCTION payroll.fn_PayBasis_FullWaives (@PayrollRunId INT, @EmployeeId INT)
RETURNS TABLE
AS RETURN
    /* script 128: Waives = 1 when paying this person BY ATTENDANCE would have deducted something in the run's period -
       what full salary switches off (Generate B, C, D, the unpaid public holiday, D3): an approved unpaid leave, an
       approved leave of a type with sick-pay bands, a short or absent day (payroll.fn_ShortDays, the generator's own
       rule), a rostered unpaid public holiday with nothing worked, exit permissions beyond the leave balance. Asked as
       "is there any", never less than the generator would deduct (a sick day inside the full-pay band reads 1 too).
       The run's full salary is marked red for the Owner when the person who set it is paid by the run on full salary
       and this reads 1 for their own payslip: they gained from it. */
    SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM payroll.fn_ShortDays(r.PeriodStart, r.PeriodEnd) sd
                                  WHERE sd.EmployeeId = @EmployeeId AND sd.MissingDays > 0.0005)
                       OR EXISTS (SELECT 1 FROM workflow.LEAVE_REQUEST lr
                                  JOIN workflow.REQUEST_INSTANCE ri ON ri.RequestInstanceId = lr.RequestInstanceId AND ri.[Status] = 'Approved'
                                  JOIN hr.LEAVE_TYPE lt ON lt.LeaveTypeId = lr.LeaveTypeId
                                  WHERE lr.EmployeeId = @EmployeeId AND lr.FromDate <= r.PeriodEnd
                                    AND ISNULL(lr.ApprovedToDate, lr.ToDate) >= r.PeriodStart
                                    AND (ISNULL(lr.PaidSnapshot, lt.IsPaid) = 0
                                         OR EXISTS (SELECT 1 FROM hr.LEAVE_PAY_TIER pt WHERE pt.LeaveTypeId = lr.LeaveTypeId)))
                       OR EXISTS (SELECT 1 FROM attendance.SHIFT_ASSIGNMENT sa
                                  JOIN core.HOLIDAY h ON h.HolidayDate = sa.WorkDate AND h.IsPaid = 0
                                                     AND (h.BranchId IS NULL OR h.BranchId = hr.fn_EmployeeBranchOn(sa.EmployeeId, sa.WorkDate))
                                  WHERE sa.EmployeeId = @EmployeeId AND sa.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd
                                    AND sa.IsRestDay = 0 AND sa.ShiftId IS NOT NULL
                                    AND NOT EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                                                    WHERE a.EmployeeId = sa.EmployeeId AND a.WorkDate = sa.WorkDate AND a.WorkedMinutes > 0))
                       OR EXISTS (SELECT 1 FROM attendance.ATTENDANCE_RECORD a
                                  WHERE a.EmployeeId = @EmployeeId AND a.WorkDate BETWEEN r.PeriodStart AND r.PeriodEnd AND a.ExitUnpaidDays > 0)
                     THEN 1 ELSE 0 END AS BIT) AS Waives
    FROM payroll.PAYROLL_RUN r
    WHERE r.PayrollRunId = @PayrollRunId;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_GetForRun
    @PayrollRunId INT, @ViewerUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: everything changed by hand in a run, for the run page's card and the Owner's Approve dialog. Set 1 carries
       GeneratedAt: the dialog keeps it and sends it back with the approval. 1 the run, 2 the people paid the other way,
       3 the current line edits, 4 the record (newest first, 500 rows). */
    SELECT r.PayrollRunId, r.[Status], r.RunType, r.GeneratedAt,
           CAST(ISNULL(rb.PayBasis, 'Attendance') AS VARCHAR(12)) AS PayBasis,
           rb.Reason AS BasisReason, COALESCE(sbe.FullName, sbu.Username) AS BasisSetByName, rb.SetAtUtc AS BasisSetAtUtc,
           CAST(CASE WHEN rb.SetByUserId IS NOT NULL
                      AND EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId
                                  WHERE ps.PayrollRunId = r.PayrollRunId AND e.UserId = rb.SetByUserId) THEN 1 ELSE 0 END AS BIT) AS BasisSetByIsPaid,
           /* ... and gained from it: on full salary themselves, with something attendance would have deducted (red) */
           CAST(CASE WHEN rb.SetByUserId IS NOT NULL AND rb.PayBasis = 'Full'
                      AND EXISTS (SELECT 1 FROM payroll.PAYSLIP ps JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId
                                  JOIN payroll.fn_PayBasis_ForRun(r.PayrollRunId) b ON b.EmployeeId = ps.EmployeeId AND b.Basis = 'Full'
                                  CROSS APPLY payroll.fn_PayBasis_FullWaives(r.PayrollRunId, ps.EmployeeId) w
                                  WHERE ps.PayrollRunId = r.PayrollRunId AND e.UserId = rb.SetByUserId AND w.Waives = 1)
                     THEN 1 ELSE 0 END AS BIT) AS BasisSetByGains,
           (SELECT COUNT(*) FROM payroll.PAYSLIP ps JOIN payroll.fn_PayBasis_ForRun(r.PayrollRunId) b ON b.EmployeeId = ps.EmployeeId AND b.Basis = 'Full'
            WHERE ps.PayrollRunId = r.PayrollRunId) AS FullCount,
           (SELECT COUNT(*) FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb WHERE eb.PayrollRunId = r.PayrollRunId) AS OwnBasisCount,
           ISNULL(m.EditCount, 0) AS EditCount, ISNULL(m.WaitingCount, 0) AS WaitingCount, ISNULL(m.NotAppliedCount, 0) AS NotAppliedCount,
           ISNULL(m.ChangedCount, 0) AS ChangedCount, ISNULL(m.ExemptCount, 0) AS ExemptCount,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM payroll.PAYROLL_EDIT_LOG g WHERE g.PayrollRunId = r.PayrollRunId
                                  AND (r.GeneratedAt IS NULL OR g.ActedAtUtc > r.GeneratedAt)) THEN 1 ELSE 0 END AS BIT) AS ChangedSinceGenerated,
           CAST(security.fn_UserHasFullAccess(@ViewerUserId) AS BIT) AS ViewerHasFullAccess
    FROM payroll.PAYROLL_RUN r
    LEFT JOIN payroll.PAYROLL_RUN_BASIS rb ON rb.PayrollRunId = r.PayrollRunId
    LEFT JOIN security.[USER] sbu ON sbu.UserId = rb.SetByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = rb.SetByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) sbe
    OUTER APPLY (SELECT COUNT(*) AS EditCount, SUM(IIF(f.[State] = 'Waiting', 1, 0)) AS WaitingCount,
                        SUM(IIF(f.[State] = 'NotApplied', 1, 0)) AS NotAppliedCount, SUM(IIF(f.[State] = 'Changed', 1, 0)) AS ChangedCount,
                        SUM(IIF(f.[State] = 'Exempt', 1, 0)) AS ExemptCount
                 FROM payroll.fn_LineEdit_ForRun(r.PayrollRunId) f) m
    WHERE r.PayrollRunId = @PayrollRunId;

    SELECT eb.EmployeeId, COALESCE(ps.EmployeeName, e.FullName) AS EmployeeName, eb.Basis, eb.Reason,
           COALESCE(sbe.FullName, sbu.Username) AS SetByName, eb.SetAtUtc, ps.PayslipId,
           CAST(IIF(ps.PayslipId IS NULL, 0, 1) AS BIT) AS HasPayslip, CAST(ISNULL(e.IsExempt, 0) AS BIT) AS IsExempt,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = eb.SetByUserId THEN 1 ELSE 0 END AS BIT) AS ByPersonPaid
    FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = eb.EmployeeId
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = eb.PayrollRunId AND ps.EmployeeId = eb.EmployeeId
    LEFT JOIN security.[USER] sbu ON sbu.UserId = eb.SetByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = eb.SetByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) sbe
    WHERE eb.PayrollRunId = @PayrollRunId
    ORDER BY COALESCE(ps.EmployeeName, e.FullName), eb.EmployeeId;

    SELECT f.LineEditId, f.EmployeeId, f.EmployeeName, f.PayslipId, f.PayslipLineId, f.LineAmount, f.IsAdded, f.SourceType, f.SourceId,
           f.ComponentTypeId, f.ComponentName, f.ComponentCode, f.Category, f.CurrencyCode, f.ComputedAtEdit, f.ComputedAmount, f.NewAmount,
           f.InStatutoryBase, f.Label, f.Reason, f.EditedByName, f.EditedAtUtc, f.ByPersonPaid, f.[State], f.SourceLimit
    FROM payroll.fn_LineEdit_ForRun(@PayrollRunId) f
    ORDER BY f.EmployeeName, f.EmployeeId, f.LineEditId;

    SELECT TOP (500) g.EditLogId, g.EmployeeId, COALESCE(ps.EmployeeName, e.FullName) AS EmployeeName, g.Kind, g.[Action], g.LineEditId,
           g.ComponentName, g.SourceType, g.CurrencyCode, g.OldAmount, g.NewAmount, g.OldBasis, g.NewBasis, g.Reason,
           COALESCE(ae.FullName, au.Username) AS ActedByName, g.ActedAtUtc,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = g.ActedByUserId THEN 1 ELSE 0 END AS BIT) AS ByPersonPaid
    FROM payroll.PAYROLL_EDIT_LOG g
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = g.EmployeeId
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = g.PayrollRunId AND ps.EmployeeId = g.EmployeeId
    LEFT JOIN security.[USER] au ON au.UserId = g.ActedByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = g.ActedByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) ae
    WHERE g.PayrollRunId = @PayrollRunId
    ORDER BY g.ActedAtUtc DESC, g.EditLogId DESC;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_GetMarks
    @PayrollRunId INT, @ViewerUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: one row per payslip of the run for the grid - the pay basis (own or the run's) and the edits by state.
       IsViewerOwn: the payslip pays the person reading (the grid then offers no change unless they hold every permission). */
    SELECT ps.PayslipId, ps.EmployeeId, b.Basis, b.IsOwn AS BasisIsOwn, eb.Reason AS BasisReason,
           ISNULL(m.EditCount, 0) AS EditCount, ISNULL(m.WaitingCount, 0) AS WaitingCount,
           ISNULL(m.NotAppliedCount, 0) AS NotAppliedCount, ISNULL(m.ChangedCount, 0) AS ChangedCount,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = @ViewerUserId THEN 1 ELSE 0 END AS BIT) AS IsViewerOwn
    FROM payroll.PAYSLIP ps
    JOIN payroll.fn_PayBasis_ForRun(@PayrollRunId) b ON b.EmployeeId = ps.EmployeeId
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId
    LEFT JOIN payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb ON eb.PayrollRunId = ps.PayrollRunId AND eb.EmployeeId = ps.EmployeeId
    LEFT JOIN (SELECT f.EmployeeId, COUNT(*) AS EditCount, SUM(IIF(f.[State] = 'Waiting', 1, 0)) AS WaitingCount,
                      SUM(IIF(f.[State] = 'NotApplied', 1, 0)) AS NotAppliedCount, SUM(IIF(f.[State] = 'Changed', 1, 0)) AS ChangedCount
               FROM payroll.fn_LineEdit_ForRun(@PayrollRunId) f GROUP BY f.EmployeeId) m ON m.EmployeeId = ps.EmployeeId
    WHERE ps.PayrollRunId = @PayrollRunId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_GetForPayslip
    @PayslipId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: the pay basis of one payslip - safe for the employee reading their own (no reason, no name). NULL for a
       supplemental run (it has no pay basis). */
    SELECT ps.PayslipId,
           CASE WHEN r.RunType = 'Supplemental' THEN NULL ELSE CAST(ISNULL(b.Basis, 'Attendance') AS VARCHAR(12)) END AS PayBasis,
           CASE WHEN r.RunType = 'Supplemental' THEN NULL ELSE CAST(ISNULL(rb.PayBasis, 'Attendance') AS VARCHAR(12)) END AS RunBasis
    FROM payroll.PAYSLIP ps
    JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = ps.PayrollRunId
    LEFT JOIN payroll.PAYROLL_RUN_BASIS rb ON rb.PayrollRunId = ps.PayrollRunId
    OUTER APPLY (SELECT x.Basis FROM payroll.fn_PayBasis_ForRun(ps.PayrollRunId) x WHERE x.EmployeeId = ps.EmployeeId) b
    WHERE ps.PayslipId = @PayslipId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_PayBasis_GetFullRuns
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: the runs paid on full salary, for the "Full salary" mark of the runs list (production's list procedure is
       not redefined: the API adds the mark to its rows) */
    SELECT rb.PayrollRunId FROM payroll.PAYROLL_RUN_BASIS rb WHERE rb.PayBasis = 'Full';
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_FindPayslip
    @PayrollRunId INT, @EmployeeId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: a person's payslip in a run as it is now - every generation gives every payslip a new id, so a page
       follows the person, not the id */
    SELECT ps.PayslipId, r.GeneratedAt
    FROM payroll.PAYSLIP ps
    JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = ps.PayrollRunId
    WHERE ps.PayrollRunId = @PayrollRunId AND ps.EmployeeId = @EmployeeId;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_GetExtraBase
    @PayrollRunId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: what the statutory report's wage base leaves out and the generator counts - the lines added by hand that
       count for NSSF and income tax, and the exit-permission deductions (117 counts them; production's report never did) -
       per payslip, in the run's primary currency. The API adds them to WageBasePrimary. */
    SELECT ps.PayslipId, ps.EmployeeId,
           ISNULL(SUM(CASE WHEN l.SourceType = 'Manual' AND le.InStatutoryBase = 1
                           THEN payroll.fn_ToPrimary(@PayrollRunId, l.Amount, l.CurrencyCode) * l.[Sign] END), 0) AS ManualBasePrimary,
           ISNULL(SUM(CASE WHEN l.SourceType = 'ExitPermission'
                           THEN payroll.fn_ToPrimary(@PayrollRunId, l.Amount, l.CurrencyCode) * l.[Sign] END), 0) AS ExitBasePrimary
    FROM payroll.PAYSLIP ps
    JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId AND l.Category IN ('Earning','Deduction')
                               AND l.SourceType IN ('Manual','ExitPermission')
    LEFT JOIN payroll.PAYSLIP_LINE_EDIT le ON l.SourceType = 'Manual' AND le.LineEditId = l.SourceId AND le.IsAdded = 1
    WHERE ps.PayrollRunId = @PayrollRunId
    GROUP BY ps.PayslipId, ps.EmployeeId;
END;
GO

/* ------------------------- 10b. the cost sent to SIS: 127's procedure, with the parts above a record -------------------------
   Redefined from 127's text (hash-guarded above); every change is marked 'script 128'. A later script that redefines it
   starts from THIS body. This text never carries the words 127 looks for in its own procedures (the word "script", a
   space, then its number), on purpose: running 127 again after this script stops at its first check, naming this
   procedure, with nothing applied - instead of quietly putting back its version without the split described below. */
/* Two result sets.
   1. the run: its period, type, status, the day it was approved (Beirut), and MissingRate = a currency of its lines that
      has no frozen rate to USD (NULL when every line converts).
   2. one row per HRMS branch (the employee's branch on the period's last day; NULL = no branch), in USD:
        EarningsUsd      Earning lines, without tips (SourceType Tip) and expense refunds (SourceType Expense)
        DeductionsUsd    Deduction lines, without the employee's NSSF and income tax (SourceType Statutory) and advance
                         repayments (SourceType Advance)
        EmployerCostUsd  EmployerCost lines (the employer's NSSF and end of service)
        TotalUsd         EarningsUsd - DeductionsUsd + EmployerCostUsd: what the run costs the company for that branch
      and, for the page, what is NOT counted: TipsUsd, RefundsUsd, WithheldUsd, AdvancesUsd.
      script 128 (no upper limit on an edited line, the owner's rule): the part of a tip or an expense line edited ABOVE
      its record (the tips distributed, the claim as approved) is company money that no record covers - it counts in
      EarningsUsd and leaves TipsUsd / RefundsUsd; the part of an advance instalment edited above what was still owed is
      a plain deduction (approval repays the advance to 0 and no further) - it counts in DeductionsUsd and leaves
      AdvancesUsd. The record's figure is the one approval kept (PAYSLIP_LINE_EDIT.SourceLimitAtApproval) once the run is
      approved, the record as it is now before that.
   Every line is converted at the run's frozen rate and rounded to the cent BEFORE it is added, like payroll.fn_ToPrimary,
   so the rows add up to the total shown, cent for cent. A pure read: any status, nothing refused. */
CREATE OR ALTER PROCEDURE payroll.usp_SisPosting_Costs
    @PayrollRunId INT,
    @Part VARCHAR(10) = NULL        -- 'run' | 'branches': one result set only, for a SQL caller (INSERT ... EXEC reads one shape)
AS BEGIN /* 127's cost reader, redefined by script 128 */
    SET NOCOUNT ON;
    DECLARE @End DATE, @Status VARCHAR(12), @Gen DATETIME2;
    SELECT @End = PeriodEnd, @Status = [Status], @Gen = GeneratedAt FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;

    IF ISNULL(@Part, 'run') = 'run'
    SELECT r.PayrollRunId, r.PeriodYearMonth, r.PeriodStart, r.PeriodEnd, r.RunType, r.[Status], r.PrimaryCurrency,
           r.ApprovedAt AS ApprovedAtUtc,
           CAST(CAST(r.ApprovedAt AS DATETIMEOFFSET) AT TIME ZONE 'Middle East Standard Time' AS DATE) AS ApprovedOn,
           (SELECT COUNT(*) FROM payroll.PAYSLIP ps WHERE ps.PayrollRunId = r.PayrollRunId) AS PayslipCount,
           (SELECT TOP 1 l.CurrencyCode
            FROM payroll.PAYSLIP ps JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
            WHERE ps.PayrollRunId = r.PayrollRunId AND payroll.fn_RunRate(r.PayrollRunId, l.CurrencyCode, 'USD') IS NULL
            ORDER BY l.CurrencyCode) AS MissingRate
    FROM payroll.PAYROLL_RUN r
    WHERE r.PayrollRunId = @PayrollRunId;

    IF ISNULL(@Part, 'branches') <> 'branches' RETURN;

    ;WITH lines AS (
        SELECT hr.fn_EmployeeBranchOn(ps.EmployeeId, @End) AS BranchId, ps.EmployeeId, l.Category, l.SourceType,
               ROUND(l.Amount * CAST(payroll.fn_RunRate(@PayrollRunId, l.CurrencyCode, 'USD') AS DECIMAL(19,12)), 2) AS Usd,
               /* script 128: the part of the line above its record, converted the same way (0 for every line not edited) */
               ISNULL(ROUND(ab.Above * CAST(payroll.fn_RunRate(@PayrollRunId, l.CurrencyCode, 'USD') AS DECIMAL(19,12)), 2), 0) AS AboveUsd
        FROM payroll.PAYSLIP ps
        JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
        OUTER APPLY (SELECT TOP 1 CASE WHEN l.Amount > x.Limit THEN l.Amount - x.Limit ELSE 0 END AS Above
                     FROM payroll.PAYSLIP_LINE_EDIT le
                     CROSS APPLY (SELECT CASE WHEN @Status = 'Approved' THEN le.SourceLimitAtApproval
                                              ELSE (SELECT s.SourceLimit FROM payroll.fn_LineEdit_SourceLimit(le.SourceType, le.SourceId, le.EmployeeId, le.CurrencyCode) s)
                                         END AS Limit) x
                     WHERE l.SourceType IN ('Tip', 'Expense', 'Advance')
                       AND le.PayrollRunId = ps.PayrollRunId AND le.EmployeeId = ps.EmployeeId AND le.IsAdded = 0
                       AND le.SourceType = l.SourceType AND ISNULL(le.SourceId, 0) = ISNULL(l.SourceId, 0)
                       AND le.ComponentTypeId = l.ComponentTypeId AND le.CurrencyCode = l.CurrencyCode
                       AND le.AppliedGeneratedAt = @Gen) ab
        WHERE ps.PayrollRunId = @PayrollRunId
    ), sums AS (
        SELECT x.BranchId, COUNT(DISTINCT x.EmployeeId) AS EmployeeCount,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType NOT IN ('Tip', 'Expense') THEN x.Usd
                                    WHEN x.Category = 'Earning' THEN x.AboveUsd ELSE 0 END), 0) AS DECIMAL(18,2)) AS EarningsUsd,          -- script 128
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType NOT IN ('Statutory', 'Advance') THEN x.Usd
                                    WHEN x.Category = 'Deduction' AND x.SourceType = 'Advance' THEN x.AboveUsd ELSE 0 END), 0) AS DECIMAL(18,2)) AS DeductionsUsd,   -- script 128
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'EmployerCost' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS EmployerCostUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType = 'Tip' THEN x.Usd - x.AboveUsd ELSE 0 END), 0) AS DECIMAL(18,2)) AS TipsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType = 'Expense' THEN x.Usd - x.AboveUsd ELSE 0 END), 0) AS DECIMAL(18,2)) AS RefundsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType = 'Statutory' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS WithheldUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType = 'Advance' THEN x.Usd - x.AboveUsd ELSE 0 END), 0) AS DECIMAL(18,2)) AS AdvancesUsd
        FROM lines x
        GROUP BY x.BranchId
    )
    SELECT s.BranchId, b.Name AS BranchName, s.EmployeeCount, s.EarningsUsd, s.DeductionsUsd, s.EmployerCostUsd,
           CAST(s.EarningsUsd - s.DeductionsUsd + s.EmployerCostUsd AS DECIMAL(18,2)) AS TotalUsd,
           s.TipsUsd, s.RefundsUsd, s.WithheldUsd, s.AdvancesUsd
    FROM sums s
    LEFT JOIN hr.BRANCH b ON b.BranchId = s.BranchId
    ORDER BY CASE WHEN s.BranchId IS NULL THEN 1 ELSE 0 END, b.Name, s.BranchId;
END;
GO

/* ------------------------- 10c. one lock order for every payroll writer: the run row first, then its payslips -------------------------
   Generate, the pay basis and the line edits lock the run row (UPDLOCK, HOLDLOCK) before they read or write a payslip.
   Two writers outside this script took the payslips first and the run row last, which can deadlock with them (error
   1205, one side's work lost):
   - production's supplemental generator (DELETE FROM PAYSLIP, then UPDATE PAYROLL_RUN). It is not redefined (trap 13):
     the API calls payroll.usp_LineEdit_LockRun first, in the generator's own transaction.
   - script 124's hr.usp_Employee_SetExempt (the person's payslips in open runs deleted, then those runs updated). Its
     live text is EDITED IN PLACE: a block marked 'script 128 (lock order)' goes right after its employee lock and locks
     the open runs that hold the person's payslip before anything else changes. 124 run again over this script stops at
     its own guard with nothing applied (this script's Approve has a parameter it does not know); once 103 is run again,
     124 runs and puts back its copy without the block, and running this script again puts it back (deploy/check-scripts.sql
     reads it). */
CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_LockRun
    @PayrollRunId INT
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: inside the caller's transaction (it does nothing useful outside one) - the run row, as Generate and the
       line edits take it, so a supplemental's regenerate waits for a save in progress instead of deadlocking with it */
    DECLARE @x INT;
    SELECT @x = PayrollRunId FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @PayrollRunId;
END;
GO

DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt'));
DECLARE @anchor NVARCHAR(200) = N'FROM hr.EMPLOYEE WITH (UPDLOCK, HOLDLOCK) WHERE EmployeeId = @EmployeeId;';
IF CHARINDEX(N'script 128 (lock order)', @def) > 0
    PRINT 'hr.usp_Employee_SetExempt already carries the block "script 128 (lock order)"';
ELSE
BEGIN
    DECLARE @at INT = CHARINDEX(@anchor, @def) + DATALENGTH(@anchor) / 2;
    SET @def = STUFF(@def, @at, 0, N'
    /* script 128 (lock order): turning the setting ON, the open payroll runs that hold the person''s payslip are locked
       NOW, before anything of the person changes - every payroll writer takes the run row first, then its payslips
       (usp_PayrollRun_Generate, the pay basis, the line edits); deleting the payslip first and updating the run last
       could deadlock with a Generate of the same run */
    IF @IsExempt = 1 AND ISNULL(@Was, 0) = 0
    BEGIN
        DECLARE @lockRuns128 TABLE (PayrollRunId INT NOT NULL PRIMARY KEY);
        INSERT INTO @lockRuns128 (PayrollRunId)
        SELECT DISTINCT ps.PayrollRunId
        FROM payroll.PAYSLIP ps
        JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = ps.PayrollRunId
        WHERE ps.EmployeeId = @EmployeeId AND r.[Status] IN (''Draft'', ''Review'');
        DECLARE @lockRun128 INT = (SELECT MIN(PayrollRunId) FROM @lockRuns128), @lockSeen128 INT;
        WHILE @lockRun128 IS NOT NULL
        BEGIN
            SELECT @lockSeen128 = PayrollRunId FROM payroll.PAYROLL_RUN WITH (UPDLOCK, HOLDLOCK) WHERE PayrollRunId = @lockRun128;
            SET @lockRun128 = (SELECT MIN(PayrollRunId) FROM @lockRuns128 WHERE PayrollRunId > @lockRun128);
        END
    END');
    /* the module's own CREATE - the first word after the leading blanks and comments (block comments nest) - becomes ALTER */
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
    BEGIN RAISERROR('128: the text of hr.usp_Employee_SetExempt does not start with CREATE. Nothing more was applied; tell the developer.', 16, 1); SET NOEXEC ON; END
    ELSE
    BEGIN
        SET @def = STUFF(@def, @i, 6, N'ALTER');
        EXEC sp_executesql @def;
        PRINT 'hr.usp_Employee_SetExempt: the open runs of the person are locked before the clean-up (script 128 (lock order))';
    END
END
GO

/* script 126 edits the live text of hr.usp_Employee_SetExempt (its two Owner and Admin checks), which this script has just
   installed again with its block: its edits are made again here, so the Owner and Admin keep passing it whatever text
   the block was put into, and check-scripts does not show 126 missing (MOKACO_HANDOFF.md §11 trap 38). 128 needs 126, so
   the procedure is there; the guard keeps the rule of 124 and 125. */
IF OBJECT_ID('security.usp_FullAccess_Align') IS NOT NULL EXEC security.usp_FullAccess_Align;
GO

/* ------------------------- 11. one payslip's changes (the LAST object: the deploy guard's marker) ------------------------- */
CREATE OR ALTER PROCEDURE payroll.usp_LineEdit_GetForPayslip
    @PayslipId INT, @ViewerUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    /* script 128: the payslip page's changes, for whoever reads payroll (never the employee: the API serves it on the
       payroll controller only). 1 the pay basis (the person's own, else the run's, with who set it and why) and whether
       the payslip pays the reader; 2 this person's current edits; 3 the record (this person's and the run's basis);
       4 the line keys - each line's component type, its code and the record's own figure - which a save sends back. */
    DECLARE @Run INT, @Emp INT;
    SELECT @Run = PayrollRunId, @Emp = EmployeeId FROM payroll.PAYSLIP WHERE PayslipId = @PayslipId;

    SELECT ps.PayslipId, ps.PayrollRunId, ps.EmployeeId, r.[Status], r.RunType, r.GeneratedAt,
           CAST(ISNULL(rb.PayBasis, 'Attendance') AS VARCHAR(12)) AS RunBasis, eb.Basis AS OwnBasis,
           CAST(COALESCE(eb.Basis, rb.PayBasis, 'Attendance') AS VARCHAR(12)) AS EffectiveBasis,
           COALESCE(eb.Reason, rb.Reason) AS Reason,
           CASE WHEN eb.EmployeeId IS NOT NULL THEN COALESCE(oe.FullName, ou.Username) ELSE COALESCE(re.FullName, ru.Username) END AS SetByName,
           CASE WHEN eb.EmployeeId IS NOT NULL THEN eb.SetAtUtc ELSE rb.SetAtUtc END AS SetAtUtc,
           CAST(CASE WHEN eb.EmployeeId IS NOT NULL AND e.UserId IS NOT NULL AND e.UserId = eb.SetByUserId THEN 1 ELSE 0 END AS BIT) AS OwnBasisByPersonPaid,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = @ViewerUserId THEN 1 ELSE 0 END AS BIT) AS IsViewerOwn,
           security.fn_UserHasFullAccess(@ViewerUserId) AS ViewerHasFullAccess,
           CAST(ISNULL(e.IsExempt, 0) AS BIT) AS IsExempt
    FROM payroll.PAYSLIP ps
    JOIN payroll.PAYROLL_RUN r ON r.PayrollRunId = ps.PayrollRunId
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = ps.EmployeeId
    LEFT JOIN payroll.PAYROLL_RUN_BASIS rb ON rb.PayrollRunId = ps.PayrollRunId
    LEFT JOIN payroll.PAYROLL_RUN_EMPLOYEE_BASIS eb ON eb.PayrollRunId = ps.PayrollRunId AND eb.EmployeeId = ps.EmployeeId
    LEFT JOIN security.[USER] ou ON ou.UserId = eb.SetByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = eb.SetByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) oe
    LEFT JOIN security.[USER] ru ON ru.UserId = rb.SetByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = rb.SetByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) re
    WHERE ps.PayslipId = @PayslipId;

    SELECT f.LineEditId, f.EmployeeId, f.EmployeeName, f.PayslipId, f.PayslipLineId, f.LineAmount, f.IsAdded, f.SourceType, f.SourceId,
           f.ComponentTypeId, f.ComponentName, f.ComponentCode, f.Category, f.CurrencyCode, f.ComputedAtEdit, f.ComputedAmount, f.NewAmount,
           f.InStatutoryBase, f.Label, f.Reason, f.EditedByName, f.EditedAtUtc, f.ByPersonPaid, f.[State], f.SourceLimit
    FROM payroll.fn_LineEdit_ForRun(@Run) f
    WHERE f.EmployeeId = @Emp
    ORDER BY f.LineEditId;

    SELECT TOP (500) g.EditLogId, g.EmployeeId, COALESCE(ps.EmployeeName, e.FullName) AS EmployeeName, g.Kind, g.[Action], g.LineEditId,
           g.ComponentName, g.SourceType, g.CurrencyCode, g.OldAmount, g.NewAmount, g.OldBasis, g.NewBasis, g.Reason,
           COALESCE(ae.FullName, au.Username) AS ActedByName, g.ActedAtUtc,
           CAST(CASE WHEN e.UserId IS NOT NULL AND e.UserId = g.ActedByUserId THEN 1 ELSE 0 END AS BIT) AS ByPersonPaid
    FROM payroll.PAYROLL_EDIT_LOG g
    LEFT JOIN hr.EMPLOYEE e ON e.EmployeeId = g.EmployeeId
    LEFT JOIN payroll.PAYSLIP ps ON ps.PayrollRunId = g.PayrollRunId AND ps.EmployeeId = g.EmployeeId
    LEFT JOIN security.[USER] au ON au.UserId = g.ActedByUserId
    OUTER APPLY (SELECT TOP 1 x.FullName FROM hr.EMPLOYEE x WHERE x.UserId = g.ActedByUserId ORDER BY x.IsDeleted, x.EmployeeId DESC) ae
    WHERE g.PayrollRunId = @Run AND (g.EmployeeId = @Emp OR g.EmployeeId IS NULL)
    ORDER BY g.ActedAtUtc DESC, g.EditLogId DESC;

    SELECT l.PayslipLineId, l.ComponentTypeId, ct.SystemCode AS ComponentCode, lim.SourceLimit
    FROM payroll.PAYSLIP_LINE l
    LEFT JOIN hr.COMPONENT_TYPE ct ON ct.ComponentTypeId = l.ComponentTypeId
    OUTER APPLY payroll.fn_LineEdit_SourceLimit(l.SourceType, l.SourceId, @Emp, l.CurrencyCode) lim
    WHERE l.PayslipId = @PayslipId
    ORDER BY l.SortOrder, l.PayslipLineId;
END;
GO

/* ------------------------- OWNER CHECK ------------------------- */
DECLARE @open NVARCHAR(MAX) = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(r.PeriodYearMonth, N' (', r.[Status], N', run ', r.PayrollRunId, N')')), N', ')
                               WITHIN GROUP (ORDER BY r.PeriodYearMonth)
                               FROM payroll.PAYROLL_RUN r WHERE r.RunType = 'Primary' AND r.[Status] IN ('Draft','Review'));
DECLARE @full INT = (SELECT COUNT(*) FROM payroll.PAYROLL_RUN_BASIS WHERE PayBasis = 'Full')
                  + (SELECT COUNT(*) FROM payroll.PAYROLL_RUN_EMPLOYEE_BASIS),
        @edits INT = (SELECT COUNT(*) FROM payroll.PAYSLIP_LINE_EDIT),
        @holders NVARCHAR(MAX) = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), r.Name), N', ') WITHIN GROUP (ORDER BY r.Name)
                                  FROM security.[ROLE] r
                                  WHERE EXISTS (SELECT 1 FROM security.ROLE_PERMISSION rp JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                                                WHERE rp.RoleId = r.RoleId AND p.Code IN ('PAYROLL_BASIS_SET','PAYROLL_LINE_EDIT')));
/* which open runs read out of date NOW - measured, never assumed (Approve refuses such a run until it is regenerated; a run
   with no pay basis change and no line edit is not made out of date by this script) */
DECLARE @outOfDate NVARCHAR(MAX) = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(r.PeriodYearMonth, N' (run ', r.PayrollRunId, N', ', s.N, N' item(s))')), N', ')
                                    WITHIN GROUP (ORDER BY r.PeriodYearMonth)
                                    FROM payroll.PAYROLL_RUN r
                                    CROSS APPLY (SELECT COUNT(*) AS N FROM payroll.fn_RunStaleness(r.PayrollRunId)) s
                                    WHERE r.RunType = 'Primary' AND r.[Status] IN ('Draft','Review') AND r.GeneratedAt IS NOT NULL AND s.N > 0);
PRINT CONCAT(N'OWNER CHECK (128): open primary runs: ', ISNULL(@open, N'none'),
             N'. Reading out of date now: ', ISNULL(@outOfDate + N' - regenerate before approving', N'none'),
             N'. Runs or people on full salary: ', @full, N', line edits: ', @edits, N'.');
PRINT CONCAT(N'OWNER CHECK (128): the pay basis and payslip lines can be changed by: ', ISNULL(@holders + N', ', N''), N'the Owner and the Admin (always). ',
             N'Change it on Security > Role permissions (card Payroll).');
PRINT N'128_pay_basis_and_line_edits.sql: full salary or attendance per run and per person, and payslip lines edited by hand, are in place.';
GO
