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
      the Owner and the Admin, case and spaces ignored, with the spellings "Administrator" and "System Admin". The API
      keeps the same list (FullAccessRoles, MokaCo.HRMS.Model); a database test holds the two together.
   2. security.fn_UserHasFullAccess(@UserId) -> 1 when the user holds such a role.
   3. security.vw_RolePermissionEffective (RoleId, PermissionId): what a role grants - its ticked rows, and EVERY
      permission for the Owner and Admin roles, codes added later included. No row of ROLE_PERMISSION is needed for
      them (none is added or removed here).
   4. security.fn_UserHasPermission(@UserId, @Code) -> 1 when the user holds the code (the Owner and Admin: always,
      even a code not in security.PERMISSION yet). NULL user = the system itself: 1, as every @CallerUserId here.
      A new procedure checks a permission with this, never by joining ROLE_PERMISSION.
   5. security.usp_FullAccess_Align: edits the LIVE text of the checks that read permissions or role names, and only
      where each holds the fragment exactly as the repo wrote it. The rest of each object is left exactly as it is
      live (production holds procedures newer than the repo: CON-7, MOKACO_HANDOFF.md §11 trap 13). Anything else is
      left alone and printed as an OWNER CHECK with the lines to change by hand. Idempotent; a later script that
      redefines one of these objects from a copy runs EXEC security.usp_FullAccess_Align at its end.
        reads permissions (ROLE_PERMISSION -> vw_RolePermissionEffective):
          hr.fn_CallerScope (EMP_VIEW_ALL: every branch), attendance.fn_MayDecideUnrostered (OFFROSTER_TODAY / _PAST),
          hr.usp_Employee_GetSwapCounterparts (REQUEST_RAISE_OTHERS), hr.usp_Employee_ApplyDueTerminations (the last
          active account that can manage users), security.usp_Permission_Holders (who holds a code),
          security.usp_User_GetPermissions (the codes in the sign-in token);
        tests role names (now HR, or the Owner / Admin):
          hr.usp_SalaryComponent_Set and _End (change a salary), workflow.usp_Request_Cancel (cancel a pending request
          for somebody), payroll.usp_PayrollRun_Create (prepare a payroll run).
   6. security.usp_Role_SavePermissions @RoleId, @PermissionIds ('3,5,8'), @AssignedBy -> the role's PermissionIds:
      replaces what a role grants (rows kept keep who ticked them). Refuses the Owner and Admin roles: "Owner and Admin
      always have every permission. Their permissions cannot be changed." The API calls it (Roles & permissions page).

   LEFT AS THEY ARE, ON PURPOSE
   - payroll.usp_PayrollRun_Approve: approving and locking a run stays the Owner's alone ("the last approval on the
     salaries must be by the owner"). The Admin now holds PAYROLL_APPROVE like every code; the procedure still refuses it.
   - workflow.usp_Request_Reopen: the General Manager and the Owner, two different people.
   - Who signs a step of a chain (a role step, fn_CanUserActOnStep) and "never your own request": approval routing,
     not a permission. Making the Admin a signer of every step would let one person sign a whole chain.
   - security.usp_User_SetRoles keeps "at least one active user must keep the Admin role".
   - core.usp_Dashboard_Get already counts the Owner and the Admin as managerial.

   MARKER for the deploy guard: security.usp_Role_SavePermissions - the LAST object the script creates, after the
   live texts were aligned, so a run that stopped half-way still reads as missing.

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
             (N'security.fn_UserHasPermission'), (N'security.usp_FullAccess_Align'), (N'security.usp_Role_SavePermissions')) o (Name)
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
    /* script 126: the Owner and the Admin, under the spellings in use (case and spaces ignored). The API's
       FullAccessRoles (MokaCo.HRMS.Model/Security) is the same list: change both or neither. */
    SELECT r.RoleId, r.Name
    FROM security.[ROLE] r
    WHERE UPPER(REPLACE(r.Name, N' ', N'')) IN (N'OWNER', N'ADMIN', N'ADMINISTRATOR', N'SYSTEMADMIN');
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
CREATE OR ALTER VIEW security.vw_RolePermissionEffective
AS
/* script 126: a role's ticked rows, and every permission for the Owner and Admin roles - one row per role and code.
   The permission checks read this, never ROLE_PERMISSION, so a code added later is held by the two at once. */
SELECT rp.RoleId, rp.PermissionId
FROM security.ROLE_PERMISSION rp
WHERE NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() f WHERE f.RoleId = rp.RoleId)
UNION ALL
SELECT f.RoleId, p.PermissionId
FROM security.fn_FullAccessRoles() f
CROSS JOIN security.PERMISSION p;
GO

/* ==================================== 4. does this user hold this permission? ==================================== */
CREATE OR ALTER FUNCTION security.fn_UserHasPermission (@UserId INT, @Code VARCHAR(50))
RETURNS BIT
AS
BEGIN
    /* script 126: the Owner and Admin roles hold every code, even one not in security.PERMISSION yet; anybody else
       through the ticked rows of their roles. NULL = the system itself (jobs, procedure-to-procedure calls): yes. */
    IF @UserId IS NULL RETURN 1;
    IF security.fn_UserHasFullAccess(@UserId) = 1 RETURN 1;
    RETURN CASE WHEN EXISTS (SELECT 1
                             FROM security.USER_ROLE ur
                             JOIN security.ROLE_PERMISSION rp ON rp.RoleId = ur.RoleId
                             JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
                             WHERE ur.UserId = @UserId AND p.Code = @Code) THEN 1 ELSE 0 END;
END;
GO

/* ==================================== 5. the live checks read the full access ==================================== */
CREATE OR ALTER PROCEDURE security.usp_FullAccess_Align
AS
BEGIN
    /* script 126. Edits the LIVE text of each object below, and only where it holds the old fragment as the repo wrote
       it; the rest of the object stays exactly as it is live. Done already (the new fragment, no old one left): nothing.
       Missing from this database: nothing. Neither: an OWNER CHECK with the lines to change by hand. All edits in one
       transaction: one that fails to compile undoes them all and stops the caller. */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Perm  NVARCHAR(100) = N'security.ROLE_PERMISSION rp ON rp.RoleId',
            @PermN NVARCHAR(100) = N'security.vw_RolePermissionEffective rp ON rp.RoleId',
            @Hr    NVARCHAR(100) = N'r.Name IN (N''HR'', N''Admin'')',
            @HrN   NVARCHAR(200) = N'(r.Name = N''HR'' OR r.RoleId IN (SELECT f.RoleId FROM security.fn_FullAccessRoles() f))';

    DECLARE @Patch TABLE (Seq INT IDENTITY PRIMARY KEY, Name SYSNAME NOT NULL, Old NVARCHAR(200) NOT NULL,
                          New NVARCHAR(200) NOT NULL, Purpose NVARCHAR(200) NOT NULL, Hint NVARCHAR(60) NOT NULL);
    INSERT INTO @Patch (Name, Old, New, Purpose, Hint) VALUES
        (N'hr.fn_CallerScope',                     @Perm, @PermN, N'EMP_VIEW_ALL sees every branch', N'ROLE_PERMISSION'),
        (N'attendance.fn_MayDecideUnrostered',     @Perm, @PermN, N'OFFROSTER_TODAY / OFFROSTER_PAST', N'ROLE_PERMISSION'),
        (N'hr.usp_Employee_GetSwapCounterparts',   @Perm, @PermN, N'REQUEST_RAISE_OTHERS', N'ROLE_PERMISSION'),
        (N'hr.usp_Employee_ApplyDueTerminations',  @Perm, @PermN, N'the last active account that can manage users', N'ROLE_PERMISSION'),
        (N'security.usp_Permission_Holders',       @Perm, @PermN, N'who holds a permission', N'ROLE_PERMISSION'),
        (N'security.usp_User_GetPermissions',      @Perm, @PermN, N'the permissions in the sign-in token', N'ROLE_PERMISSION'),
        (N'hr.usp_SalaryComponent_Set',            @Hr, @HrN, N'HR, the Owner or the Admin changes a salary', N'r.Name'),
        (N'hr.usp_SalaryComponent_End',            @Hr, @HrN, N'HR, the Owner or the Admin changes a salary', N'r.Name'),
        (N'workflow.usp_Request_Cancel',           @Hr, @HrN, N'HR, the Owner or the Admin cancels a request for somebody', N'r.Name'),
        (N'payroll.usp_PayrollRun_Create',
            N'AND payroll.fn_UserHasRole(@CreatedByUserId, N''Admin'') = 0',
            N'AND security.fn_UserHasFullAccess(@CreatedByUserId) = 0  -- script 126: HR, the Owner or the Admin',
            N'HR, the Owner or the Admin prepares a payroll run', N'fn_UserHasRole');

    DECLARE @Edits TABLE (Name SYSNAME PRIMARY KEY, NewText NVARCHAR(MAX) NOT NULL, Msg NVARCHAR(400) NOT NULL);
    DECLARE @Seq INT = 0, @Name SYSNAME, @Old NVARCHAR(200), @New NVARCHAR(200), @Rule NVARCHAR(200), @Hint NVARCHAR(60),
            @Text NVARCHAR(MAX), @Len INT, @nOld INT, @Pos INT, @K INT, @J INT, @Head INT, @HeadEnd INT, @Schema SYSNAME,
            @Line NVARCHAR(MAX), @Rest NVARCHAR(MAX), @Nl INT;

    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @Seq = Seq, @Name = Name, @Old = Old, @New = New, @Rule = Purpose, @Hint = Hint
        FROM @Patch WHERE Seq > @Seq ORDER BY Seq;
        IF @@ROWCOUNT = 0 BREAK;

        SET @Text = OBJECT_DEFINITION(OBJECT_ID(@Name));
        IF @Text IS NULL
        BEGIN
            PRINT CONCAT('126: ', @Name, ' is not in this database - nothing to change.');
            CONTINUE;
        END
        SET @nOld = (DATALENGTH(@Text) - DATALENGTH(REPLACE(@Text, @Old, N''))) / DATALENGTH(@Old);
        IF @nOld = 0 AND CHARINDEX(@New, @Text) > 0
            CONTINUE;                                                   -- aligned already

        /* the header: "CREATE <spaces> PROC|FUNCTION <schema>." (CREATE OR ALTER is stored as "CREATE   PROCEDURE");
           the object's own schema after the keyword, so a comment that mentions a procedure is never taken for it */
        SET @Schema = PARSENAME(@Name, 2);
        SET @Len = DATALENGTH(@Text) / 2;
        SET @Head = 0; SET @Pos = 1;
        WHILE @Head = 0
        BEGIN
            SET @Pos = CHARINDEX(N'CREATE', @Text, @Pos);
            IF @Pos = 0 BREAK;
            SET @K = @Pos + 6;
            WHILE @K <= @Len AND SUBSTRING(@Text, @K, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @K += 1;
            IF @K > @Pos + 6 AND SUBSTRING(@Text, @K, 4) IN (N'PROC', N'FUNC')
            BEGIN
                SET @J = @K;
                WHILE @J <= @Len AND SUBSTRING(@Text, @J, 1) LIKE N'[A-Z]' SET @J += 1;
                WHILE @J <= @Len AND SUBSTRING(@Text, @J, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @J += 1;
                IF SUBSTRING(@Text, @J, LEN(@Schema) + 1) = @Schema + N'.' OR SUBSTRING(@Text, @J, LEN(@Schema) + 2) = N'[' + @Schema + N']'
                BEGIN
                    SET @Head = @Pos; SET @HeadEnd = @K;
                END
            END
            SET @Pos += 6;
        END

        IF @nOld > 0 AND @Head > 0
        BEGIN
            SET @Text = STUFF(@Text, @Head, @HeadEnd - @Head, N'CREATE OR ALTER ');
            INSERT INTO @Edits (Name, NewText, Msg)
            VALUES (@Name, REPLACE(@Text, @Old, @New),
                    CONCAT('126: ', @Name, ' - ', @Rule, ': the Owner and Admin always pass (', @nOld, ' place', IIF(@nOld = 1, '', 's'), ').'));
        END
        ELSE
        BEGIN
            PRINT CONCAT('126 OWNER CHECK: ', @Name, ' was NOT changed - its text does not hold "', @Old, '" as the repo wrote it',
                         IIF(@Head = 0, ' (or its header was not found)', ''), '. Rule: ', @Rule,
                         '. Make the Owner and Admin pass it by hand (security.vw_RolePermissionEffective in place of ',
                         'ROLE_PERMISSION, security.fn_FullAccessRoles() beside a role name). Its lines that mention ', @Hint, ':');
            SET @Rest = @Text;
            WHILE LEN(@Rest) > 0
            BEGIN
                SET @Nl = CHARINDEX(NCHAR(10), @Rest);
                SET @Line = CASE WHEN @Nl = 0 THEN @Rest ELSE LEFT(@Rest, @Nl - 1) END;
                SET @Rest = CASE WHEN @Nl = 0 THEN N'' ELSE SUBSTRING(@Rest, @Nl + 1, LEN(@Rest)) END;
                IF CHARINDEX(@Hint, @Line) > 0
                    PRINT CONCAT(N'    ', LTRIM(RTRIM(REPLACE(@Line, NCHAR(13), N''))));
            END
        END
    END

    IF NOT EXISTS (SELECT 1 FROM @Edits)
        RETURN 0;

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

    DECLARE @Msg NVARCHAR(400);
    DECLARE m CURSOR LOCAL FAST_FORWARD FOR SELECT Msg FROM @Edits ORDER BY Name;
    OPEN m; FETCH NEXT FROM m INTO @Msg;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        PRINT @Msg;
        FETCH NEXT FROM m INTO @Msg;
    END
    CLOSE m; DEALLOCATE m;
    RETURN 0;
END;
GO

EXEC security.usp_FullAccess_Align;
GO

/* ==================================== 6. save what a role grants (the MARKER) ==================================== */
CREATE OR ALTER PROCEDURE security.usp_Role_SavePermissions
    @RoleId INT, @PermissionIds NVARCHAR(MAX), @AssignedBy INT = NULL
AS
BEGIN
    /* script 126: replaces the permissions a role grants with @PermissionIds ('3,5,8'; empty = none). A row the role
       keeps keeps who ticked it and when. The Owner and Admin roles always hold every permission: refused. */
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

    BEGIN TRAN;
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
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE UPPER(REPLACE(Name, N' ', N'')) = N'OWNER')
   OR NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE UPPER(REPLACE(Name, N' ', N'')) <> N'OWNER')
    PRINT CONCAT('126 OWNER CHECK: the roles that hold every permission are: ', ISNULL(@full, N'(none)'),
                 '. A role named Owner and one named Admin are expected - check the role names on Security, Roles.');
ELSE
    PRINT CONCAT('126: every permission, now and later, is held by: ', @full, '.');
GO
