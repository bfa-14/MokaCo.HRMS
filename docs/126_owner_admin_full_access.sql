/* ============================================================================
   126_owner_admin_full_access.sql - THE OWNER AND ADMIN ROLES ALWAYS HOLD EVERY PERMISSION.

   THE OWNER'S DECISION (29 November 2026): "make this in the roles and permissions page, and at all the time the admin
   and owner have the full access and permissions for everything".

   WHAT WAS WRONG
   - A permission was held only through a ticked row of security.ROLE_PERMISSION. On the stand-in the Owner role had
     16 of the 39 codes: it could approve payroll but not open the employee list, and every code added by a later
     script had to be ticked for it by hand (or was forgotten).
   - A few rules tested a role NAME instead of a permission and left one of the two out: preparing a payroll run,
     changing a salary and cancelling somebody's request admitted "HR or Admin", never the Owner.

   WHAT THIS SCRIPT ADDS
   1. security.fn_FullAccessRoles()  -> RoleId, Name: THE ONE LIST of the roles that always hold every permission -
      the Owner and the Admin, with the spellings "Administrator" and "System Admin". Spaces and the case of the letters
      are ignored; any other character (an accented or full-width letter, another kind of space) makes it another role.
      The API keeps the same rule (FullAccessRoles, MokaCo.HRMS.Model) and so does the web (src/auth/fullAccess.ts); a
      database test holds the API and the database together.
   2. security.fn_UserHasFullAccess(@UserId) -> 1 when the user holds such a role.
   3. security.vw_RolePermissionEffective (RoleId, PermissionId, and AssignedAt / AssignedBy where the table has them):
      what a role grants - its ticked rows, and EVERY permission for the Owner and Admin roles, codes added later
      included. No row of ROLE_PERMISSION is needed for them (none is added or removed here).
   4. security.fn_UserHasPermission(@UserId, @Code) -> 1 when the user holds the code (the Owner and Admin: always,
      even a code not in security.PERMISSION yet). NULL user = the system itself (jobs, procedure-to-procedure calls):
      1, as every @CallerUserId here. A public or anonymous path must never pass NULL for "nobody".
      A new procedure checks a permission with this, never by joining ROLE_PERMISSION.
   5. security.usp_User_AssertOwnerRoleChange @UserId (NULL = a new account), @RoleIds, @ActedBy: only the Owner gives
      or takes the Owner role (the owner's rule "the last approval on the salaries must be by the owner": the Admin
      holds USER_MANAGE for good, so he could otherwise make himself the Owner and approve payroll). Nobody gives it to
      himself. While NOBODY holds the Owner role yet, whoever manages users may give it to somebody else (setting a
      system up). NULL caller = the system itself. The API calls it before every change of a user's roles, and
      security.usp_User_SetRoles calls it too.
   6. security.fn_FullAccess_Patches(): THE LIST of the live checks this script edits, with the fragment as the repo
      wrote it and its replacement:
        reads permissions (ROLE_PERMISSION -> vw_RolePermissionEffective):
          hr.fn_CallerScope (EMP_VIEW_ALL: every branch), attendance.fn_MayDecideUnrostered (OFFROSTER_TODAY / _PAST),
          hr.usp_Employee_GetSwapCounterparts (REQUEST_RAISE_OTHERS), hr.usp_Employee_ApplyDueTerminations (the last
          active account that can manage users), security.usp_Permission_Holders (who holds a code),
          security.usp_User_GetPermissions (the codes in the sign-in token);
        tests role names (now HR, or the Owner / Admin), and its refusal now says so:
          hr.usp_SalaryComponent_Set and _End (change a salary), workflow.usp_Request_Cancel (cancel a pending request
          for somebody), payroll.usp_PayrollRun_Create (prepare a payroll run);
        security.usp_User_SetRoles: calls usp_User_AssertOwnerRoleChange (point 5);
        the checks of scripts 124 and 125, applied before this one (they read ROLE_PERMISSION and named 'Owner' and
          'Admin' exactly, so "Administrator" or "System Admin" did not pass): attendance.fn_RosterRebuild_May
          (ROSTER_REBUILD) and hr.usp_Employee_SetExempt (EMP_EXEMPT_SET) read the effective permissions and admit the
          full-access roles - the same rule as security.fn_UserHasPermission.
      A refusal is reworded only once the check beside it lets the two through.
   7. security.fn_FullAccess_Pending() -> Name, Kind, Fixable, Reason: what still does not follow the rule.
        Fixable = 1: one of the checks above holds its old fragment again (a later script redefined it from an older
          copy). deploy/check-scripts.sql then shows 126 MISSING, and the update scripts run it again, which fixes it.
        Fixable = 0: needs a person - a check above written in a way this script does not recognise, or ANY other
          procedure or function that reads security.ROLE_PERMISSION (SQL Server's dependency list, in any case of the
          letters; or the name in capitals in its text, for dynamic SQL), or compares
          role names ('HR', 'Admin') without both the Owner and the Admin (production holds procedures the repo never had, MOKACO_HANDOFF.md §11 trap 13).
          Printed as an OWNER CHECK, with the lines to change, here and by deploy/check-scripts.sql.
   8. security.usp_FullAccess_Align: edits the LIVE text of each check above, and only where it holds the fragment
      exactly as the repo wrote it (the object's header is found outside comments and strings, under its own name);
      the rest of each object stays exactly as it is live (CON-7). All edits in one transaction: one that fails to
      compile undoes them all and stops the script. Then it prints an OWNER CHECK for every row of point 7.
      Idempotent; a later script that redefines one of these objects from a copy runs EXEC security.usp_FullAccess_Align
      at its end (and if it forgets, check-scripts shows 126 missing again).
   9. security.usp_Role_SavePermissions @RoleId, @PermissionIds ('3,5,8'), @AssignedBy -> the role's PermissionIds:
      replaces what a role grants (rows kept keep who ticked them), one save of a role at a time. Refuses the Owner and
      Admin roles: "Owner and Admin always have every permission. Their permissions cannot be changed." The API calls it
      (Roles & permissions page).

   LEFT AS THEY ARE, ON PURPOSE
   - payroll.usp_PayrollRun_Approve: approving and locking a run stays the Owner's alone ("the last approval on the
     salaries must be by the owner"). The Admin now holds PAYROLL_APPROVE like every code; the procedure still refuses it.
   - workflow.usp_Request_Reopen: the General Manager and the Owner, two different people.
   - Who signs a step of a chain (a role step, fn_CanUserActOnStep) and "never your own request": approval routing,
     not a permission. Making the Admin a signer of every step would let one person sign a whole chain.
   - security.usp_User_SetRoles keeps "at least one active user must keep the Admin role".
   - core.usp_Dashboard_Get already counts the Owner and the Admin as managerial.

   MARKER for the deploy guard: security.usp_Role_SavePermissions - the LAST object the script creates, after the
   live texts were aligned, so a run that stopped half-way still reads as missing. deploy/check-scripts.sql also asks
   security.fn_FullAccess_Pending() for Fixable rows.

   Idempotent. Apply: sqlcmd -C -I -b -d <database> -i docs/126_owner_admin_full_access.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('security.ROLE_PERMISSION') IS NULL OR OBJECT_ID('security.USER_ROLE') IS NULL
   OR OBJECT_ID('security.PERMISSION') IS NULL OR OBJECT_ID('security.[ROLE]') IS NULL
   OR OBJECT_ID('hr.fn_CallerScope') IS NULL
BEGIN
    RAISERROR('126_owner_admin_full_access.sql: the security tables or hr.fn_CallerScope (scripts 87 and 105) are not in this database. Apply the earlier numbered scripts first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* PRODUCTION HOLDS OBJECTS THE REPOSITORY NEVER HAD. An object that already carries one of this script's names must be
   this script's own (its text says "script 126"); anything else stops the script here, naming it, with nothing applied. */
DECLARE @foreign NVARCHAR(MAX) = NULL;
SELECT @foreign = STRING_AGG(o.Name, N', ')
FROM (VALUES (N'security.fn_FullAccessRoles'), (N'security.fn_UserHasFullAccess'), (N'security.vw_RolePermissionEffective'),
             (N'security.fn_UserHasPermission'), (N'security.usp_User_AssertOwnerRoleChange'), (N'security.fn_FullAccess_Patches'),
             (N'security.fn_FullAccess_HeaderAt'), (N'security.fn_FullAccess_Pending'), (N'security.usp_FullAccess_Align'),
             (N'security.usp_Role_SavePermissions')) o (Name)
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 126%';

IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('126_owner_admin_full_access.sql: this database already has object(s) with a name this script uses, which it did not create: %s. Nothing was applied; the script must be renamed around them first.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ==================================== 1. the roles that hold every permission ==================================== */
CREATE OR ALTER FUNCTION security.fn_FullAccessRoles ()
RETURNS TABLE
AS RETURN
    /* script 126: the Owner and the Admin, under the spellings in use. Spaces and the case of the letters are ignored,
       nothing else: compared in a binary collation, and only plain letters A-Z count, so a full-width or accented
       letter, or another kind of space, is another role (the database's own collation would treat "ＡＤＭＩＮ" or
       "Owner" + an ideographic space as the same). The API's FullAccessRoles (MokaCo.HRMS.Model/Security) and the
       web's src/auth/fullAccess.ts apply the same rule: change all three or none. */
    SELECT r.RoleId, r.Name
    FROM security.[ROLE] r
    CROSS APPLY (SELECT REPLACE(r.Name COLLATE Latin1_General_BIN2, N' ', N'') AS [Key]) k
    WHERE k.[Key] NOT LIKE N'%[^A-Za-z]%'
      AND UPPER(k.[Key]) IN (N'OWNER', N'ADMIN', N'ADMINISTRATOR', N'SYSTEMADMIN');
GO

/* ==================================== 2. does this user hold one of them? ==================================== */
CREATE OR ALTER FUNCTION security.fn_UserHasFullAccess (@UserId INT)
RETURNS BIT
AS
BEGIN
    /* script 126 */
    RETURN CASE WHEN EXISTS (SELECT 1
                             FROM security.USER_ROLE ur
                             JOIN security.fn_FullAccessRoles() f ON f.RoleId = ur.RoleId
                             WHERE ur.UserId = @UserId) THEN 1 ELSE 0 END;
END;
GO

/* ==================================== 3. what a role grants ==================================== */
/* AssignedAt / AssignedBy only where this database's table has them (a production procedure that reads one of them
   still compiles against the view); NULL for the rows given to the Owner and Admin. */
DECLARE @cols NVARCHAR(200) = N'', @nulls NVARCHAR(200) = N'', @sql NVARCHAR(MAX);
IF COL_LENGTH('security.ROLE_PERMISSION', 'AssignedAt') IS NOT NULL
    SELECT @cols += N', rp.AssignedAt', @nulls += N', CAST(NULL AS DATETIME2) AS AssignedAt';
IF COL_LENGTH('security.ROLE_PERMISSION', 'AssignedBy') IS NOT NULL
    SELECT @cols += N', rp.AssignedBy', @nulls += N', CAST(NULL AS INT) AS AssignedBy';
SET @sql = N'CREATE OR ALTER VIEW security.vw_RolePermissionEffective
AS
/* script 126: a role''s ticked rows, and every permission for the Owner and Admin roles - one row per role and code.
   The permission checks read this, never ROLE_PERMISSION, so a code added later is held by the two at once. */
SELECT rp.RoleId, rp.PermissionId' + @cols + N'
FROM security.ROLE_PERMISSION rp
WHERE NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() f WHERE f.RoleId = rp.RoleId)
UNION ALL
SELECT f.RoleId, p.PermissionId' + @nulls + N'
FROM security.fn_FullAccessRoles() f
CROSS JOIN security.PERMISSION p;';
EXEC (@sql);
GO

/* ==================================== 4. does this user hold this permission? ==================================== */
CREATE OR ALTER FUNCTION security.fn_UserHasPermission (@UserId INT, @Code VARCHAR(50))
RETURNS BIT
AS
BEGIN
    /* script 126: the Owner and Admin roles hold every code, even one not in security.PERMISSION yet; anybody else
       through the ticked rows of their roles. NULL = the system itself (jobs, procedure-to-procedure calls): yes - so a
       public or anonymous path must never pass NULL for "nobody". */
    IF @UserId IS NULL RETURN 1;
    IF security.fn_UserHasFullAccess(@UserId) = 1 RETURN 1;
    RETURN CASE WHEN EXISTS (SELECT 1
                             FROM security.USER_ROLE ur
                             JOIN security.ROLE_PERMISSION rp ON rp.RoleId = ur.RoleId
                             JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                             WHERE ur.UserId = @UserId AND p.Code = @Code) THEN 1 ELSE 0 END;
END;
GO

/* ==================================== 5. only the Owner gives or takes the Owner role ==================================== */
CREATE OR ALTER PROCEDURE security.usp_User_AssertOwnerRoleChange
    @UserId  INT = NULL,              -- whose roles change; NULL = an account being created
    @RoleIds NVARCHAR(MAX) = NULL,    -- the roles they will hold ('3,5,8'), as security.usp_User_SetRoles takes them
    @ActedBy INT = NULL               -- who asks; NULL = the system itself (a script)
AS
BEGIN
    /* script 126. The owner's rule: "the last approval on the salaries must be by the owner" (payroll.usp_PayrollRun_Approve
       admits the Owner role alone). The Admin holds USER_MANAGE for good, so without this he could give himself the
       Owner role, or give it to an account he made, and approve payroll. Refuses with THROW, so a calling procedure
       stops too. Nothing to say when the Owner role is neither added nor removed. */
    SET NOCOUNT ON;
    IF @ActedBy IS NULL RETURN 0;

    /* the Owner role: what the approval tests (r.Name = 'Owner', the database's collation), and the full-access rule's
       spelling */
    DECLARE @Owner TABLE (RoleId INT PRIMARY KEY);
    INSERT INTO @Owner (RoleId)
    SELECT r.RoleId FROM security.[ROLE] r WHERE r.Name = N'Owner'
    UNION
    SELECT f.RoleId FROM security.fn_FullAccessRoles() f WHERE UPPER(REPLACE(f.Name COLLATE Latin1_General_BIN2, N' ', N'')) = N'OWNER';
    IF NOT EXISTS (SELECT 1 FROM @Owner) RETURN 0;

    DECLARE @Wanted TABLE (RoleId INT PRIMARY KEY);
    INSERT INTO @Wanted (RoleId)
    SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(value)) AS INT)
    FROM STRING_SPLIT(ISNULL(@RoleIds, N''), ',')
    WHERE LTRIM(RTRIM(value)) <> N'' AND TRY_CAST(LTRIM(RTRIM(value)) AS INT) IS NOT NULL;

    DECLARE @Adds BIT = CASE WHEN EXISTS (SELECT 1 FROM @Wanted w JOIN @Owner o ON o.RoleId = w.RoleId
                                          WHERE NOT EXISTS (SELECT 1 FROM security.USER_ROLE ur
                                                            WHERE ur.UserId = @UserId AND ur.RoleId = w.RoleId)) THEN 1 ELSE 0 END,
            @Removes BIT = CASE WHEN EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN @Owner o ON o.RoleId = ur.RoleId
                                             WHERE ur.UserId = @UserId
                                               AND NOT EXISTS (SELECT 1 FROM @Wanted w WHERE w.RoleId = ur.RoleId)) THEN 1 ELSE 0 END;
    IF @Adds = 0 AND @Removes = 0 RETURN 0;

    IF EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN @Owner o ON o.RoleId = ur.RoleId WHERE ur.UserId = @ActedBy)
        RETURN 0;                                                       -- the Owner
    IF @Adds = 1 AND @UserId = @ActedBy
        THROW 50000, 'You cannot give yourself the Owner role.', 1;
    IF EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN @Owner o ON o.RoleId = ur.RoleId)
        THROW 50000, 'Only the Owner can give or take the Owner role.', 1;
    RETURN 0;                                                           -- nobody is the Owner yet: setting the system up
END;
GO

/* ==================================== 6. the live checks this script edits ==================================== */
CREATE OR ALTER FUNCTION security.fn_FullAccess_Patches ()
RETURNS TABLE
AS RETURN
    /* script 126: one row per edit. Kind: 'perm' reads permissions, 'role' tests role names, 'guard' adds the Owner-role
       check, 'message' only rewords a refusal (never pending). Old = the fragment as the repo wrote it, New = what
       replaces it (a guard's New ends with its Old: it is inserted before it). Needs = parameters the object must have.
       A note inside New is a /* */ comment, never --: the live text may go on after Old on the same line, and a line
       comment would swallow it (a refusal that still compiles). */
    SELECT p.Seq, p.Name, p.Kind, CAST(p.Old AS NVARCHAR(400)) AS Old, CAST(p.New AS NVARCHAR(800)) AS New, p.Purpose, p.Hint, p.Needs
    FROM (VALUES
        (1,  N'hr.fn_CallerScope',                    'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'EMP_VIEW_ALL sees every branch', N'ROLE_PERMISSION', CAST(NULL AS NVARCHAR(200))),
        (2,  N'attendance.fn_MayDecideUnrostered',    'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'OFFROSTER_TODAY / OFFROSTER_PAST', N'ROLE_PERMISSION', NULL),
        (3,  N'hr.usp_Employee_GetSwapCounterparts',  'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'REQUEST_RAISE_OTHERS', N'ROLE_PERMISSION', NULL),
        (4,  N'hr.usp_Employee_ApplyDueTerminations', 'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'the last active account that can manage users', N'ROLE_PERMISSION', NULL),
        (5,  N'security.usp_Permission_Holders',      'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'who holds a permission', N'ROLE_PERMISSION', NULL),
        (6,  N'security.usp_User_GetPermissions',     'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'the permissions in the sign-in token', N'ROLE_PERMISSION', NULL),
        (7,  N'hr.usp_SalaryComponent_Set',           'role', N'r.Name IN (N''HR'', N''Admin'')',
             N'(r.Name = N''HR'' OR r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f))',
             N'HR, the Owner or the Admin changes a salary', N'r.Name', NULL),
        (8,  N'hr.usp_SalaryComponent_End',           'role', N'r.Name IN (N''HR'', N''Admin'')',
             N'(r.Name = N''HR'' OR r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f))',
             N'HR, the Owner or the Admin changes a salary', N'r.Name', NULL),
        (9,  N'workflow.usp_Request_Cancel',          'role', N'r.Name IN (N''HR'', N''Admin'')',
             N'(r.Name = N''HR'' OR r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f))',
             N'HR, the Owner or the Admin cancels a request for somebody', N'r.Name', NULL),
        (10, N'payroll.usp_PayrollRun_Create',        'role', N'AND payroll.fn_UserHasRole(@CreatedByUserId, N''Admin'') = 0',
             N'AND security.fn_UserHasFullAccess(@CreatedByUserId) = 0  /* script 126: HR, the Owner or the Admin */',
             N'HR, the Owner or the Admin prepares a payroll run', N'fn_UserHasRole', NULL),
        (11, N'security.usp_User_SetRoles',           'guard', N'/* never leave the system without an active administrator */',
             N'/* script 126: only the Owner gives or takes the Owner role (the last approval on the salaries is the Owner''s) */'
               + NCHAR(10) + N'    EXEC security.usp_User_AssertOwnerRoleChange @UserId = @UserId, @RoleIds = @RoleIds, @ActedBy = @AssignedBy;'
               + NCHAR(10) + NCHAR(10) + N'    /* never leave the system without an active administrator */',
             N'only the Owner gives or takes the Owner role', N'USER_ROLE', N'@UserId,@RoleIds,@AssignedBy'),
        (12, N'hr.usp_SalaryComponent_Set',           'message', N'''Only HR can change a salary.''', N'''Only HR, the Owner or the Admin can change a salary.''',
             N'its refusal names HR, the Owner and the Admin', N'RAISERROR', NULL),
        (13, N'hr.usp_SalaryComponent_End',           'message', N'''Only HR can change a salary.''', N'''Only HR, the Owner or the Admin can change a salary.''',
             N'its refusal names HR, the Owner and the Admin', N'RAISERROR', NULL),
        (14, N'payroll.usp_PayrollRun_Create',        'message', N'''Payroll runs are prepared by HR.''', N'''Payroll runs are prepared by HR, the Owner or the Admin.''',
             N'its refusal names HR, the Owner and the Admin', N'RAISERROR', NULL),
        (15, N'workflow.usp_Request_Cancel',          'message', N'the employee it concerns, or HR may cancel it.''',
             N'the employee it concerns, HR, the Owner or the Admin may cancel it.''',
             N'its refusal names HR, the Owner and the Admin', N'RAISERROR', NULL),
        /* scripts 124 and 125 (applied before this one): their own checks read ROLE_PERMISSION and name the roles
           'Owner' and 'Admin' exactly - so a role spelt "Administrator" or "System Admin" did not pass, and the
           ticked rows were read where the effective ones belong. */
        (16, N'attendance.fn_RosterRebuild_May',      'perm', N'security.ROLE_PERMISSION rp ON rp.RoleId', N'security.vw_RolePermissionEffective rp ON rp.RoleId',
             N'ROSTER_REBUILD (rebuild a month''s roster, script 125)', N'ROLE_PERMISSION', NULL),
        (17, N'attendance.fn_RosterRebuild_May',      'role', N'r.Name IN (N''Owner'', N''Admin'')',
             N'r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f)',
             N'the Owner and Admin roles rebuild a roster (script 125)', N'r.Name', NULL),
        (18, N'hr.usp_Employee_SetExempt',            'perm', N'OR EXISTS (SELECT 1 FROM security.ROLE_PERMISSION rp',
             N'OR EXISTS (SELECT 1 FROM security.vw_RolePermissionEffective rp',
             N'EMP_EXEMPT_SET ("No salary, attendance or roster", script 124)', N'ROLE_PERMISSION', NULL),
        (19, N'hr.usp_Employee_SetExempt',            'role', N'r.Name IN (N''Owner'', N''Admin'')',
             N'r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f)',
             N'the Owner and Admin roles change "No salary, attendance or roster" (script 124)', N'r.Name', NULL)
    ) p (Seq, Name, Kind, Old, New, Purpose, Hint, Needs);
GO

/* ==================================== 7a. where an object's own header starts ==================================== */
CREATE OR ALTER FUNCTION security.fn_FullAccess_HeaderAt (@Text NVARCHAR(MAX), @Name NVARCHAR(300))
RETURNS INT
AS
BEGIN
    /* script 126: the position of "CREATE" in the object's own header, "CREATE <spaces> PROC|FUNCTION <its name>", or 0.
       Comments (--, and /* */ which nest) and strings are skipped, and the name after the keyword must be the object's
       own (schema.name, [schema].[name] or a mix), so a comment that mentions it, or another procedure's header, is
       never taken for it. */
    DECLARE @S SYSNAME = PARSENAME(@Name, 2), @O SYSNAME = PARSENAME(@Name, 1);
    DECLARE @Len INT = DATALENGTH(@Text) / 2, @i INT = 1, @c NCHAR(1), @n NCHAR(1), @Depth INT = 0, @InLine BIT = 0, @InStr BIT = 0,
            @K INT, @J INT, @M INT;
    IF @S IS NULL OR @O IS NULL OR @Text IS NULL RETURN 0;

    WHILE @i <= @Len
    BEGIN
        SET @c = SUBSTRING(@Text, @i, 1);
        SET @n = SUBSTRING(@Text, @i + 1, 1);
        IF @InLine = 1
        BEGIN
            IF @c = NCHAR(10) SET @InLine = 0;
            SET @i += 1; CONTINUE;
        END
        IF @Depth > 0
        BEGIN
            IF @c = N'/' AND @n = N'*' BEGIN SET @Depth += 1; SET @i += 2; CONTINUE; END
            IF @c = N'*' AND @n = N'/' BEGIN SET @Depth -= 1; SET @i += 2; CONTINUE; END
            SET @i += 1; CONTINUE;
        END
        IF @InStr = 1
        BEGIN
            IF @c = N'''' SET @InStr = 0;                               -- '' inside a string closes and opens again
            SET @i += 1; CONTINUE;
        END
        IF @c = N'-' AND @n = N'-' BEGIN SET @InLine = 1; SET @i += 2; CONTINUE; END
        IF @c = N'/' AND @n = N'*' BEGIN SET @Depth = 1; SET @i += 2; CONTINUE; END
        IF @c = N'''' BEGIN SET @InStr = 1; SET @i += 1; CONTINUE; END

        IF @c IN (N'C', N'c') AND SUBSTRING(@Text, @i, 6) = N'CREATE'
           AND (@i = 1 OR SUBSTRING(@Text, @i - 1, 1) NOT LIKE N'[A-Za-z0-9_@#$]')
        BEGIN
            SET @K = @i + 6;
            WHILE @K <= @Len AND SUBSTRING(@Text, @K, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @K += 1;
            IF @K > @i + 6 AND SUBSTRING(@Text, @K, 4) IN (N'PROC', N'FUNC')
            BEGIN
                SET @J = @K;
                WHILE @J <= @Len AND SUBSTRING(@Text, @J, 1) LIKE N'[A-Za-z]' SET @J += 1;
                WHILE @J <= @Len AND SUBSTRING(@Text, @J, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @J += 1;
                SET @M = CASE
                    WHEN SUBSTRING(@Text, @J, LEN(@S) + LEN(@O) + 1) = @S + N'.' + @O THEN LEN(@S) + LEN(@O) + 1
                    WHEN SUBSTRING(@Text, @J, LEN(@S) + LEN(@O) + 5) = N'[' + @S + N'].[' + @O + N']' THEN LEN(@S) + LEN(@O) + 5
                    WHEN SUBSTRING(@Text, @J, LEN(@S) + LEN(@O) + 3) = N'[' + @S + N'].' + @O THEN LEN(@S) + LEN(@O) + 3
                    WHEN SUBSTRING(@Text, @J, LEN(@S) + LEN(@O) + 3) = @S + N'.[' + @O + N']' THEN LEN(@S) + LEN(@O) + 3
                    ELSE 0 END;
                IF @M > 0 AND (@J + @M > @Len OR SUBSTRING(@Text, @J + @M, 1) NOT LIKE N'[A-Za-z0-9_@#$]')
                    RETURN @i;
            END
        END
        SET @i += 1;
    END
    RETURN 0;
END;
GO

/* ==================================== 7b. what still does not follow the rule ==================================== */
CREATE OR ALTER FUNCTION security.fn_FullAccess_Pending ()
RETURNS TABLE
AS RETURN
    /* script 126. Fixable = 1: a check of fn_FullAccess_Patches holds its old fragment again - running 126 again fixes
       it (deploy/check-scripts.sql shows 126 MISSING while one is left). Fixable = 0: needs a person (an OWNER CHECK) -
       a check of the list written in a way 126 does not recognise, or another procedure or function that reads
       security.ROLE_PERMISSION or compares role names without both the Owner and the Admin. "Reads ROLE_PERMISSION":
       SQL Server's own dependency list says so (sys.sql_expression_dependencies: a reference in any case of the letters,
       never one in a comment), or the text holds the name in capitals (dynamic SQL has no dependency). Searched with
       CHARINDEX, never LIKE (in LIKE the _ of ROLE_PERMISSION would match "Role permissions" in a comment), and with the
       case of the letters (a lower-case "role_permission" in a comment is no OWNER CHECK). */
    WITH P AS (
        SELECT p.Name, p.Kind, p.Old, p.New, p.Purpose, p.Needs, OBJECT_DEFINITION(OBJECT_ID(p.Name)) AS T
        FROM security.fn_FullAccess_Patches() p
        WHERE p.Kind <> 'message'
    ), S AS (
        SELECT P.Name, P.Kind, P.Purpose, P.T, rt.ReadsTable,
               CASE WHEN CHARINDEX(P.New, P.T) > 0 AND (CHARINDEX(P.Old, P.New) > 0 OR CHARINDEX(P.Old, P.T) = 0)
                    THEN 1 ELSE 0 END AS Done,
               CASE WHEN CHARINDEX(P.Old, P.T) > 0
                     AND (P.Kind <> 'guard' OR (DATALENGTH(P.T) - DATALENGTH(REPLACE(P.T, P.Old, N''))) / DATALENGTH(P.Old) = 1)
                     AND (P.Needs IS NULL OR NOT EXISTS (SELECT 1 FROM STRING_SPLIT(P.Needs, ',') s
                                                         WHERE NOT EXISTS (SELECT 1 FROM sys.parameters sp
                                                                           WHERE sp.object_id = OBJECT_ID(P.Name) AND sp.name = s.value)))
                     AND security.fn_FullAccess_HeaderAt(P.T, P.Name) > 0
                    THEN 1 ELSE 0 END AS CanFix,
               /* the rule is met in another way (changed by hand) */
               CASE P.Kind
                    WHEN 'perm'  THEN CASE WHEN rt.ReadsTable = 0
                                            AND (CHARINDEX(N'vw_RolePermissionEffective', P.T) > 0 OR CHARINDEX(N'fn_UserHasPermission', P.T) > 0)
                                           THEN 1 ELSE 0 END
                    WHEN 'role'  THEN CASE WHEN CHARINDEX(N'fn_FullAccessRoles', P.T) > 0 OR CHARINDEX(N'fn_UserHasFullAccess', P.T) > 0
                                           THEN 1 ELSE 0 END
                    WHEN 'guard' THEN CASE WHEN CHARINDEX(N'usp_User_AssertOwnerRoleChange', P.T) > 0 THEN 1 ELSE 0 END
                    ELSE 0 END AS MetOtherwise
        FROM P
        CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'ROLE_PERMISSION' COLLATE Latin1_General_CS_AS, P.T COLLATE Latin1_General_CS_AS) > 0
                                   OR EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d
                                              WHERE d.referencing_id = OBJECT_ID(P.Name)
                                                AND (d.referenced_id = OBJECT_ID(N'security.ROLE_PERMISSION')
                                                     OR (d.referenced_schema_name = N'security' AND d.referenced_entity_name = N'ROLE_PERMISSION')))
                                 THEN 1 ELSE 0 END AS ReadsTable) rt
        WHERE P.T IS NOT NULL
    )
    SELECT S.Name, S.Kind, CAST(1 AS BIT) AS Fixable,
           CAST(CONCAT(N'holds its old text again (', S.Purpose, N'), so the Owner and Admin do not pass it: a later script put back an older copy. ',
                       N'Run docs/126_owner_admin_full_access.sql again.') AS NVARCHAR(600)) AS Reason
    FROM S
    WHERE S.Done = 0 AND S.CanFix = 1
    UNION ALL
    SELECT S.Name, S.Kind, CAST(0 AS BIT),
           CAST(CASE WHEN S.Kind = 'perm' AND S.Done = 1
                     THEN CONCAT(N'still reads security.ROLE_PERMISSION in another place (', S.Purpose, N'). Make that place read ',
                                 N'security.vw_RolePermissionEffective (or ask security.fn_UserHasPermission) by hand.')
                     WHEN S.Kind = 'perm'
                     THEN CONCAT(N'reads permissions in a way 126 does not recognise (', S.Purpose, N'), so the Owner and Admin may not pass it. ',
                                 N'Make it read security.vw_RolePermissionEffective (or ask security.fn_UserHasPermission) by hand.')
                     WHEN S.Kind = 'role'
                     THEN CONCAT(N'names roles in a way 126 does not recognise (', S.Purpose, N'). ',
                                 N'Let the Owner and Admin pass by hand: security.fn_FullAccessRoles() beside the role name.')
                     ELSE CONCAT(N'was not given the Owner-role check (', S.Purpose, N'): its text does not hold the line 126 looks for. ',
                                 N'Add EXEC security.usp_User_AssertOwnerRoleChange before it changes the roles; the API checks it either way.')
                END AS NVARCHAR(600))
    FROM S
    WHERE NOT (S.Done = 0 AND S.CanFix = 1)
      AND ((S.Done = 0 AND S.MetOtherwise = 0)
           OR (S.Kind = 'perm' AND S.ReadsTable = 1))
    UNION ALL
    SELECT CONCAT(OBJECT_SCHEMA_NAME(m.object_id), N'.', OBJECT_NAME(m.object_id)), 'other', CAST(0 AS BIT),
           CAST(CASE WHEN rd.ReadsTable = 1
                     THEN N'reads security.ROLE_PERMISSION directly, so the Owner and Admin (who have no ticked rows) do not pass it. Ask security.fn_UserHasPermission(@UserId, ''CODE''), or read security.vw_RolePermissionEffective.'
                     ELSE N'compares role names (''HR'' or ''Admin'') without both the Owner and the Admin. Check whether they should pass: security.fn_FullAccessRoles() beside the role name.'
                END AS NVARCHAR(600))
    FROM sys.sql_modules m
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'ROLE_PERMISSION' COLLATE Latin1_General_CS_AS, m.definition COLLATE Latin1_General_CS_AS) > 0
                               OR EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d
                                          WHERE d.referencing_id = m.object_id
                                            AND (d.referenced_id = OBJECT_ID(N'security.ROLE_PERMISSION')
                                                 OR (d.referenced_schema_name = N'security' AND d.referenced_entity_name = N'ROLE_PERMISSION')))
                             THEN 1 ELSE 0 END AS ReadsTable) rd
    WHERE m.object_id NOT IN (SELECT OBJECT_ID(x.Name)
                              FROM (VALUES (N'security.fn_FullAccessRoles'), (N'security.fn_UserHasFullAccess'), (N'security.vw_RolePermissionEffective'),
                                           (N'security.fn_UserHasPermission'), (N'security.usp_User_AssertOwnerRoleChange'),
                                           (N'security.fn_FullAccess_Patches'), (N'security.fn_FullAccess_HeaderAt'), (N'security.fn_FullAccess_Pending'),
                                           (N'security.usp_FullAccess_Align'), (N'security.usp_Role_SavePermissions'),
                                           (N'core.usp_Dashboard_Get')) x (Name)          -- already counts the Owner and the Admin
                              WHERE OBJECT_ID(x.Name) IS NOT NULL
                              UNION
                              SELECT OBJECT_ID(p.Name) FROM security.fn_FullAccess_Patches() p WHERE OBJECT_ID(p.Name) IS NOT NULL)
      AND (rd.ReadsTable = 1
           OR ((CHARINDEX(N'''HR''' COLLATE Latin1_General_CS_AS, m.definition COLLATE Latin1_General_CS_AS) > 0
                OR CHARINDEX(N'''Admin''' COLLATE Latin1_General_CS_AS, m.definition COLLATE Latin1_General_CS_AS) > 0)
               AND NOT (CHARINDEX(N'''Owner''' COLLATE Latin1_General_CS_AS, m.definition COLLATE Latin1_General_CS_AS) > 0
                        AND CHARINDEX(N'''Admin''' COLLATE Latin1_General_CS_AS, m.definition COLLATE Latin1_General_CS_AS) > 0)));
GO

/* ==================================== 8. the live checks read the full access ==================================== */
CREATE OR ALTER PROCEDURE security.usp_FullAccess_Align
AS
BEGIN
    /* script 126. Edits the LIVE text of each object of security.fn_FullAccess_Patches(), and only where it holds the
       old fragment as the repo wrote it; the rest of the object stays exactly as it is live. Done already: nothing.
       Missing from this database: nothing. All edits in one transaction: one that fails to compile undoes them all and
       stops the caller. Then an OWNER CHECK, with the lines to change, for every row of security.fn_FullAccess_Pending(). */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Edits TABLE (Name SYSNAME PRIMARY KEY, NewText NVARCHAR(MAX) NOT NULL);
    DECLARE @Said TABLE (Seq INT PRIMARY KEY, Name SYSNAME NOT NULL, Msg NVARCHAR(600) NOT NULL);
    DECLARE @Name SYSNAME, @Text NVARCHAR(MAX), @Orig NVARCHAR(MAX), @Seq INT, @Kind VARCHAR(10), @Old NVARCHAR(400),
            @New NVARCHAR(800), @Purpose NVARCHAR(200), @Needs NVARCHAR(200), @nOld INT, @Head INT, @K INT, @Len INT;

    DECLARE o CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT Name FROM security.fn_FullAccess_Patches() ORDER BY Name;
    OPEN o; FETCH NEXT FROM o INTO @Name;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Orig = OBJECT_DEFINITION(OBJECT_ID(@Name));
        SET @Text = @Orig;
        IF @Text IS NULL
            PRINT CONCAT('126: ', @Name, ' is not in this database - nothing to change.');
        ELSE
        BEGIN
            DECLARE p CURSOR LOCAL FAST_FORWARD FOR
                SELECT Seq, Kind, Old, New, Purpose, Needs FROM security.fn_FullAccess_Patches() WHERE Name = @Name ORDER BY Seq;
            OPEN p; FETCH NEXT FROM p INTO @Seq, @Kind, @Old, @New, @Purpose, @Needs;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @nOld = (DATALENGTH(@Text) - DATALENGTH(REPLACE(@Text, @Old, N''))) / DATALENGTH(@Old);
                IF NOT (CHARINDEX(@New, @Text) > 0 AND (CHARINDEX(@Old, @New) > 0 OR @nOld = 0))         -- not done already
                   AND @nOld > 0
                   AND (@Kind <> 'guard' OR @nOld = 1)
                   /* a refusal is reworded only once the check beside it lets the Owner and Admin through (its patch done
                      above, in this run or an earlier one, or met by hand): otherwise the sentence would name people the
                      check still refuses */
                   AND (@Kind <> 'message' OR NOT EXISTS (
                        SELECT 1 FROM security.fn_FullAccess_Patches() q
                        WHERE q.Name = @Name AND q.Kind <> 'message'
                          AND NOT (CHARINDEX(q.New, @Text) > 0 AND (CHARINDEX(q.Old, q.New) > 0 OR CHARINDEX(q.Old, @Text) = 0))
                          AND NOT (q.Kind = 'role' AND (CHARINDEX(N'fn_FullAccessRoles', @Text) > 0 OR CHARINDEX(N'fn_UserHasFullAccess', @Text) > 0))))
                   AND (@Needs IS NULL OR NOT EXISTS (SELECT 1 FROM STRING_SPLIT(@Needs, ',') s
                                                      WHERE NOT EXISTS (SELECT 1 FROM sys.parameters sp
                                                                        WHERE sp.object_id = OBJECT_ID(@Name) AND sp.name = s.value)))
                BEGIN
                    SET @Text = REPLACE(@Text, @Old, @New);
                    INSERT INTO @Said (Seq, Name, Msg)
                    VALUES (@Seq, @Name, CONCAT('126: ', @Name, ' - ', @Purpose,
                                                CASE @Kind WHEN 'message' THEN N''
                                                           WHEN 'guard' THEN N': added'
                                                           ELSE CONCAT(N': the Owner and Admin always pass (', @nOld, N' place', IIF(@nOld = 1, N'', N's'), N')') END,
                                                '.'));
                END
                FETCH NEXT FROM p INTO @Seq, @Kind, @Old, @New, @Purpose, @Needs;
            END
            CLOSE p; DEALLOCATE p;

            IF @Text COLLATE Latin1_General_BIN2 <> @Orig COLLATE Latin1_General_BIN2
            BEGIN
                SET @Head = security.fn_FullAccess_HeaderAt(@Text, @Name);
                IF @Head = 0
                BEGIN
                    DELETE FROM @Said WHERE Name = @Name;
                    PRINT CONCAT('126 OWNER CHECK: ', @Name, ' was NOT changed - its header ("CREATE PROCEDURE / FUNCTION ', @Name,
                                 '") was not found outside its comments.');
                END
                ELSE
                BEGIN
                    SET @Len = DATALENGTH(@Text) / 2;
                    SET @K = @Head + 6;
                    WHILE @K <= @Len AND SUBSTRING(@Text, @K, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @K += 1;
                    INSERT INTO @Edits (Name, NewText) VALUES (@Name, STUFF(@Text, @Head, @K - @Head, N'CREATE OR ALTER '));
                END
            END
        END
        FETCH NEXT FROM o INTO @Name;
    END
    CLOSE o; DEALLOCATE o;

    IF EXISTS (SELECT 1 FROM @Edits)
    BEGIN
        BEGIN TRAN;
        BEGIN TRY
            DECLARE e CURSOR LOCAL FAST_FORWARD FOR SELECT Name, NewText FROM @Edits ORDER BY Name;
            OPEN e; FETCH NEXT FROM e INTO @Name, @Text;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC (@Text);
                FETCH NEXT FROM e INTO @Name, @Text;
            END
            CLOSE e; DEALLOCATE e;
            COMMIT;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK;
            DECLARE @Err NVARCHAR(2000) = CONCAT(N'126: changing ', @Name, N' failed, so no object was changed: ', ERROR_MESSAGE());
            THROW 50000, @Err, 1;
        END CATCH

        DECLARE @Msg NVARCHAR(600);
        DECLARE m CURSOR LOCAL FAST_FORWARD FOR SELECT Msg FROM @Said ORDER BY Seq;
        OPEN m; FETCH NEXT FROM m INTO @Msg;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            PRINT @Msg;
            FETCH NEXT FROM m INTO @Msg;
        END
        CLOSE m; DEALLOCATE m;
    END

    /* what still does not follow the rule, with the lines to look at (at most 8 an object) */
    DECLARE @PName NVARCHAR(300), @PKind VARCHAR(10), @PFix BIT, @Reason NVARCHAR(600), @Hints NVARCHAR(200),
            @Rest NVARCHAR(MAX), @Line NVARCHAR(MAX), @Nl INT, @Shown INT;
    DECLARE r CURSOR LOCAL FAST_FORWARD FOR
        SELECT Name, Kind, Fixable, Reason FROM security.fn_FullAccess_Pending()
        ORDER BY Fixable DESC, CASE Kind WHEN 'other' THEN 1 ELSE 0 END, Name;
    OPEN r; FETCH NEXT FROM r INTO @PName, @PKind, @PFix, @Reason;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        PRINT CONCAT('126 OWNER CHECK: ', @PName, ' ', @Reason, ' Its lines:');
        SET @Hints = CASE @PKind WHEN 'other' THEN N'ROLE_PERMISSION|''HR''|''Admin'''
                                 ELSE (SELECT TOP (1) Hint FROM security.fn_FullAccess_Patches() WHERE Name = @PName AND Kind <> 'message') END;
        SET @Rest = OBJECT_DEFINITION(OBJECT_ID(@PName));
        SET @Shown = 0;
        WHILE LEN(@Rest) > 0 AND @Shown < 8
        BEGIN
            SET @Nl = CHARINDEX(NCHAR(10), @Rest);
            SET @Line = CASE WHEN @Nl = 0 THEN @Rest ELSE LEFT(@Rest, @Nl - 1) END;
            SET @Rest = CASE WHEN @Nl = 0 THEN N'' ELSE SUBSTRING(@Rest, @Nl + 1, DATALENGTH(@Rest) / 2) END;
            IF EXISTS (SELECT 1 FROM STRING_SPLIT(@Hints, '|') h WHERE h.value <> N'' AND CHARINDEX(h.value, @Line) > 0)
            BEGIN
                PRINT CONCAT(N'    ', LTRIM(RTRIM(REPLACE(@Line, NCHAR(13), N''))));
                SET @Shown += 1;
            END
        END
        FETCH NEXT FROM r INTO @PName, @PKind, @PFix, @Reason;
    END
    CLOSE r; DEALLOCATE r;
    RETURN 0;
END;
GO

EXEC security.usp_FullAccess_Align;
GO

/* ==================================== 9. save what a role grants (the MARKER) ==================================== */
CREATE OR ALTER PROCEDURE security.usp_Role_SavePermissions
    @RoleId INT, @PermissionIds NVARCHAR(MAX), @AssignedBy INT = NULL
AS
BEGIN
    /* script 126: replaces the permissions a role grants with @PermissionIds ('3,5,8'; empty = none). A row the role
       keeps keeps who ticked it and when. One save of a role at a time (two at the same moment would both insert the
       same row). The Owner and Admin roles always hold every permission: refused. */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM security.[ROLE] WHERE RoleId = @RoleId)
    BEGIN RAISERROR('Role not found.', 16, 1); RETURN 1; END
    IF EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE RoleId = @RoleId)
    BEGIN RAISERROR('Owner and Admin always have every permission. Their permissions cannot be changed.', 16, 1); RETURN 1; END

    DECLARE @Wanted TABLE (PermissionId INT PRIMARY KEY);
    INSERT INTO @Wanted (PermissionId)
    SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(value)) AS INT)
    FROM STRING_SPLIT(ISNULL(@PermissionIds, N''), ',')
    WHERE LTRIM(RTRIM(value)) <> N'' AND TRY_CAST(LTRIM(RTRIM(value)) AS INT) IS NOT NULL;

    DECLARE @Unknown INT = (SELECT TOP (1) w.PermissionId FROM @Wanted w
                            WHERE NOT EXISTS (SELECT 1 FROM security.PERMISSION p WHERE p.PermissionId = w.PermissionId)
                            ORDER BY w.PermissionId);
    IF @Unknown IS NOT NULL
    BEGIN RAISERROR('Permission #%d does not exist. Reload the page.', 16, 1, @Unknown); RETURN 1; END

    DECLARE @Lock NVARCHAR(255) = CONCAT(N'role-permissions:', @RoleId), @Got INT;
    BEGIN TRAN;
        EXEC @Got = sp_getapplock @Resource = @Lock, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Got < 0
        BEGIN
            ROLLBACK;
            RAISERROR('Someone else is saving this role right now. Try again in a moment.', 16, 1);
            RETURN 1;
        END

        DELETE rp FROM security.ROLE_PERMISSION rp
        WHERE rp.RoleId = @RoleId AND NOT EXISTS (SELECT 1 FROM @Wanted w WHERE w.PermissionId = rp.PermissionId);

        INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId, AssignedBy)
        SELECT @RoleId, w.PermissionId, @AssignedBy
        FROM @Wanted w
        WHERE NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION rp WHERE rp.RoleId = @RoleId AND rp.PermissionId = w.PermissionId);
    COMMIT;

    SELECT PermissionId FROM security.ROLE_PERMISSION WHERE RoleId = @RoleId ORDER BY PermissionId;
    RETURN 0;
END;
GO

/* ==================================== OWNER CHECK: who holds every permission ==================================== */
DECLARE @full NVARCHAR(MAX) = (
    SELECT STRING_AGG(CONCAT(x.Name, ' (', x.Active, ' active user', IIF(x.Active = 1, '', 's'), ')'), ', ')
    FROM (SELECT f.Name, COUNT(u.UserId) AS Active
          FROM security.fn_FullAccessRoles() f
          LEFT JOIN security.USER_ROLE ur ON ur.RoleId = f.RoleId
          LEFT JOIN security.[USER] u ON u.UserId = ur.UserId AND u.IsActive = 1
          GROUP BY f.RoleId, f.Name) x);
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE UPPER(REPLACE(Name COLLATE Latin1_General_BIN2, N' ', N'')) = N'OWNER')
   OR NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE UPPER(REPLACE(Name COLLATE Latin1_General_BIN2, N' ', N'')) <> N'OWNER')
    PRINT CONCAT('126 OWNER CHECK: the roles that hold every permission are: ', ISNULL(@full, N'(none)'),
                 '. A role named Owner and one named Admin are expected - check the role names on Security, Roles.');
ELSE
    PRINT CONCAT('126: every permission, now and later, is held by: ', @full, '.');

/* the Owner role (as security.usp_User_AssertOwnerRoleChange reads it) with no active user: nobody can approve payroll,
   and while NOBODY holds it, whoever manages users (the Admin holds USER_MANAGE for good) may give it to an account of
   his choice - the "first Owner" rule */
DECLARE @OwnerRoles TABLE (RoleId INT PRIMARY KEY);
INSERT INTO @OwnerRoles (RoleId)
SELECT r.RoleId FROM security.[ROLE] r WHERE r.Name = N'Owner'
UNION
SELECT f.RoleId FROM security.fn_FullAccessRoles() f WHERE UPPER(REPLACE(f.Name COLLATE Latin1_General_BIN2, N' ', N'')) = N'OWNER';
IF EXISTS (SELECT 1 FROM @OwnerRoles)
   AND NOT EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN @OwnerRoles o ON o.RoleId = ur.RoleId
                   JOIN security.[USER] u ON u.UserId = ur.UserId WHERE u.IsActive = 1)
BEGIN
    IF NOT EXISTS (SELECT 1 FROM security.USER_ROLE ur JOIN @OwnerRoles o ON o.RoleId = ur.RoleId)
        PRINT '126 OWNER CHECK: nobody holds the Owner role - whoever manages users can name the Owner (and so approve payroll). Give the Owner role to the owner now (Security, Users).';
    ELSE
        PRINT '126 OWNER CHECK: the Owner role is held only by disabled accounts - nobody can approve payroll. Enable the owner''s account (Security, Users).';
END
GO
