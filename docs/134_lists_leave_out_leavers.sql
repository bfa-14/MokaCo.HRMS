/* ============================================================================
   134_lists_leave_out_leavers.sql - PEOPLE WHO LEFT, PEOPLE REMOVED AND THE OWNER LEFT OUT OF THE LISTS.

   What the owner asked (8 Dec 2026): removed employees and employees who have left must not appear in the rosters, the
   employee dropdowns and payroll; the owner (somebody set to "No salary, attendance or roster", script 124) must not
   appear in attendance, the rosters and payroll; both as settings that can show them again.

   Already so before this script (nothing changed here): the employee list (hr.usp_Employee_GetAll) never returns a
   removed person; payroll pays only the days a person was employed in the month (fn_RunEmployees: a leaver within the
   month, the settlement of one who left before it, a removed person with days still to pay) and never an exempt
   person; the auto-roster's staff are the people employed in its weeks. The rest is the web app's (it filters the list
   it already has by the dates on screen, with the two settings below) and these server parts:

   1. THE SETTINGS (Settings > Preferences; bool; created 'false' when missing, a re-run never changes the value; the API
      gives them to every signed-in user in GET /api/settings/ui):
        ListsShowLeavers   true = the roster, Daily attendance and the employee dropdowns list people who have left again
                           (as before this script). false = a person is listed only for the dates they are employed.
        ListsShowExempt    true = the same lists show people set to "No salary, attendance or roster" again. They still
                           get no roster, attendance day or payslip (script 124 refuses those whatever this says).

   2. hr.usp_Employee_GetGoneIds: the ids of the people removed (IsDeleted) or whose last day is before today in Beirut.
      The API leaves them, and the exempt people, out of the branch's shift leaders on the roster's "Shift leaders"
      card (attendance.usp_AutoRoster_GetLeaders is script 123's own, trap 19): a stored leader who was removed was sent
      back by the page and refused by usp_AutoRoster_SaveLeaders ("Somebody on the shift leaders list was not found"),
      so the card could not be saved at all. The planner's own read of the leaders is not changed.

   3. "Add for all employees" (POST /api/payroll/adjustments/bulk) calls production's payroll.usp_Adjustment_CreateBulk,
      which gives the owner a row too (never paid: no payslip). The API now runs, in ONE transaction:
        payroll.usp_Adjustment_GetLastId     the highest adjustment id before the call;
        payroll.usp_Adjustment_CreateBulk    production's, unchanged;
        payroll.usp_Adjustment_DropExemptBulk the rows that call made for exempt people (id after that one, the same
                                             component, period, reason and creator, not applied, no request, no run
                                             corrected) are deleted; it answers how many, and the count the page shows
                                             is lowered by them.

   SWAPS: GET /api/employees/{id}/swap-counterparts leaves exempt people out in the API (hr.usp_Employee_GetSwapCounterparts
   is script 106's marker, trap 19).

   A name this script creates that already exists and is not its own (its text does not say "script 134") is named in an
   OWNER CHECK line and the script stops with an error: nothing applied.

   MARKER for the deploy guard (Scripts.Required, deploy/check-scripts.sql): payroll.usp_Adjustment_DropExemptBulk, created
   LAST. Needs script 124 (hr.EMPLOYEE.IsExempt). Idempotent: a second run changes nothing. Pure ASCII.
   Apply: sqlcmd -S <server> -U <login> -C -I -b -d <database> -i docs/134_lists_leave_out_leavers.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ==================================== 0. prerequisites ==================================== */
IF OBJECT_ID('core.SETTING') IS NULL OR COL_LENGTH('core.SETTING', 'Section') IS NULL OR COL_LENGTH('core.SETTING', 'SortOrder') IS NULL
   OR COL_LENGTH('hr.EMPLOYEE', 'IsExempt') IS NULL
   OR COL_LENGTH('payroll.PAYROLL_ADJUSTMENT', 'RequestInstanceId') IS NULL
   OR COL_LENGTH('payroll.PAYROLL_ADJUSTMENT', 'AppliedToPayslipId') IS NULL
BEGIN
    RAISERROR('134_lists_leave_out_leavers.sql needs hr.EMPLOYEE.IsExempt (script 124) and the settings and adjustment columns of the earlier scripts. Apply the earlier numbered scripts first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 1. names: every one this script creates must be its own ==================================== */
DECLARE @lines NVARCHAR(MAX) = NULL;
SELECT @lines = STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(N'OWNER CHECK (134): ', n.Name,
                    N' already exists and its text does not say script 134. Nothing was applied; send its definition.')), NCHAR(13) + NCHAR(10))
FROM (VALUES (N'hr.usp_Employee_GetGoneIds'), (N'payroll.usp_Adjustment_GetLastId'), (N'payroll.usp_Adjustment_DropExemptBulk')) n(Name)
WHERE OBJECT_ID(n.Name) IS NOT NULL
  AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(n.Name)), N'') NOT LIKE N'%script 134%';
IF @lines IS NOT NULL
BEGIN
    PRINT @lines;
    RAISERROR('134_lists_leave_out_leavers.sql: a name it creates belongs to something else (see the OWNER CHECK lines). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ==================================== 2. the settings ==================================== */
/* inserted only when missing (a re-run never overwrites the value); the type, text, section and place are kept up to date */
DECLARE @s TABLE (N INT NOT NULL, K VARCHAR(60) NOT NULL, D NVARCHAR(300) NOT NULL);
INSERT INTO @s (N, K, D) VALUES
  (1, 'ListsShowLeavers',
      N'Show people who have left in the roster, Daily attendance and the employee dropdowns. Off: a person is listed only for the dates they are employed; their past days, payslips and records stay.'),
  (2, 'ListsShowExempt',
      N'Show people set to "No salary, attendance or roster" (the owner) in the roster, Daily attendance and the employee dropdowns. They still get no roster, attendance day or payslip.');

DECLARE @sort INT = ISNULL((SELECT MAX(SortOrder) FROM core.SETTING WHERE Section = 'Preferences'
                            AND SettingKey NOT IN (SELECT K FROM @s)), 0);
INSERT INTO core.SETTING (SettingKey, SettingValue, DataType, [Description], Section, SortOrder, ModifiedAt)
SELECT s.K, N'false', 'bool', s.D, 'Preferences', @sort + s.N, SYSUTCDATETIME()
FROM @s s
WHERE NOT EXISTS (SELECT 1 FROM core.SETTING x WHERE x.SettingKey = s.K);
IF @@ROWCOUNT > 0 PRINT 'settings ListsShowLeavers and ListsShowExempt added (false: left out)';

UPDATE x SET x.DataType = 'bool', x.[Description] = s.D, x.Section = 'Preferences'
FROM core.SETTING x
JOIN @s s ON s.K = x.SettingKey
WHERE x.DataType <> 'bool' OR ISNULL(x.[Description], N'') <> s.D OR ISNULL(x.Section, '') <> 'Preferences';
GO

/* ==================================== 3. who is gone ==================================== */
CREATE OR ALTER PROCEDURE hr.usp_Employee_GetGoneIds
AS
BEGIN
    /* script 134: the people removed from the employee list (IsDeleted) or whose last day (TerminationDate) is before
       today in Beirut. A person whose last day is today is still here. */
    SET NOCOUNT ON;
    DECLARE @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
    SELECT e.EmployeeId
    FROM hr.EMPLOYEE e
    WHERE e.IsDeleted = 1 OR e.TerminationDate < @Today
    ORDER BY e.EmployeeId;
END;
GO

/* ==================================== 4. "Add for all employees" without the owner ==================================== */
CREATE OR ALTER PROCEDURE payroll.usp_Adjustment_GetLastId
AS
BEGIN
    /* script 134: the highest adjustment id (0 when there is none), read just before production's
       payroll.usp_Adjustment_CreateBulk in the same transaction: payroll.usp_Adjustment_DropExemptBulk looks only after it. */
    SET NOCOUNT ON;
    SELECT ISNULL(MAX(PayrollAdjustmentId), 0) AS LastId FROM payroll.PAYROLL_ADJUSTMENT;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_Adjustment_DropExemptBulk
    @AfterId         INT,
    @ComponentTypeId INT,
    @TargetPeriod    CHAR(7),
    @Reason          NVARCHAR(300),
    @CreatedByUserId INT
AS
BEGIN
    /* script 134: deletes the rows "Add for all employees" just made for people set to "No salary, attendance or roster"
       (hr.EMPLOYEE.IsExempt): created after @AfterId, with the call's component, period, reason and creator, never applied
       to a payslip, not from a request, correcting no run. No payroll run would ever pay them (script 124). Answers how
       many were deleted. The API calls it in the bulk call's own transaction. */
    SET NOCOUNT ON;
    IF @AfterId IS NULL OR @ComponentTypeId IS NULL OR @TargetPeriod IS NULL OR @CreatedByUserId IS NULL
    BEGIN RAISERROR('The adjustments to tidy up were not named.', 16, 1); RETURN 1; END

    DELETE a
    FROM payroll.PAYROLL_ADJUSTMENT a
    JOIN hr.EMPLOYEE e ON e.EmployeeId = a.EmployeeId
    WHERE a.PayrollAdjustmentId > @AfterId
      AND e.IsExempt = 1
      AND a.ComponentTypeId = @ComponentTypeId
      AND a.TargetPeriod = @TargetPeriod
      AND a.CreatedByUserId = @CreatedByUserId
      AND a.Reason = ISNULL(@Reason, N'')
      AND a.AppliedToPayslipId IS NULL
      AND a.RequestInstanceId IS NULL
      AND a.CorrectsRunId IS NULL;

    SELECT @@ROWCOUNT AS Dropped;
END;
GO

PRINT '134_lists_leave_out_leavers.sql applied';
GO
SET NOEXEC OFF;
GO
