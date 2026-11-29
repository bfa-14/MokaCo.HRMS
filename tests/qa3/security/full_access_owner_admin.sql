/* Script 126 scenario (docs/126_owner_admin_full_access.sql): the Owner and Admin roles hold every permission with NO
   row of security.ROLE_PERMISSION - a code added later and a code not even in security.PERMISSION included - in every
   function that reads permissions, and the rules that named "HR or Admin" admit the Owner; approving a payroll run and
   reopening a closed request keep their own people. Each phase runs in its own BEGIN TRAN ... ROLLBACK on a dev
   database (rows named 'QA3 fa ...'), RAISERRORs on a wrong result and prints 'ok <phase>'.
   sqlcmd -I -b -d <db> -i tests/qa3/security/full_access_owner_admin.sql */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('security.usp_Role_SavePermissions') IS NULL
    RAISERROR('full_access: script 126 is not applied to this database', 16, 1);
GO

/* The people of every phase: an Owner, an Admin and a "plain" user whose only role ticks REQUEST_RAISE_SELF. The Owner
   and Admin roles lose every ticked row first, and a code is added "later". Called inside each phase's transaction. */
CREATE OR ALTER PROCEDURE #fa_setup
    @uOwner INT OUTPUT, @uAdmin INT OUTPUT, @uPlain INT OUTPUT, @rPlain INT OUTPUT, @pLater INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA3 fa owner', N'x', 1); SET @uOwner = SCOPE_IDENTITY();
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA3 fa admin', N'x', 1); SET @uAdmin = SCOPE_IDENTITY();
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA3 fa plain', N'x', 1); SET @uPlain = SCOPE_IDENTITY();
    INSERT INTO security.[ROLE] (Name) VALUES (N'QA3 fa plain role'); SET @rPlain = SCOPE_IDENTITY();

    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @uOwner, RoleId FROM security.[ROLE] WHERE Name = N'Owner';
    IF @@ROWCOUNT <> 1 RAISERROR('full_access setup: no role named Owner', 16, 1);
    INSERT INTO security.USER_ROLE (UserId, RoleId) SELECT @uAdmin, RoleId FROM security.[ROLE] WHERE Name = N'Admin';
    IF @@ROWCOUNT <> 1 RAISERROR('full_access setup: no role named Admin', 16, 1);
    INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@uPlain, @rPlain);
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT @rPlain, PermissionId FROM security.PERMISSION WHERE Code = 'REQUEST_RAISE_SELF';

    DELETE rp FROM security.ROLE_PERMISSION rp WHERE rp.RoleId IN (SELECT RoleId FROM security.fn_FullAccessRoles());
    INSERT INTO security.PERMISSION (Code, Name, Module) VALUES ('QA3_FA_LATER', N'QA3 fa a code added later', N'QA3'); SET @pLater = SCOPE_IDENTITY();
END;
GO

/* ---------------------------------------------------------------- 1. every code, with no ticked row */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @n INT, @list NVARCHAR(2000);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;

IF EXISTS (SELECT 1 FROM security.ROLE_PERMISSION WHERE RoleId IN (SELECT RoleId FROM security.fn_FullAccessRoles()))
    RAISERROR('full_access 1: the Owner and Admin roles still have ticked rows', 16, 1);

SELECT @list = STRING_AGG(CONVERT(NVARCHAR(MAX), p.Code), ', ')
FROM security.PERMISSION p
WHERE security.fn_UserHasPermission(@uOwner, p.Code) = 0 OR security.fn_UserHasPermission(@uAdmin, p.Code) = 0;
IF @list IS NOT NULL RAISERROR('full_access 1: the Owner or the Admin lacks [%s]', 16, 1, @list);
IF security.fn_UserHasPermission(@uOwner, 'QA3_FA_NOT_SEEDED') = 0 OR security.fn_UserHasPermission(@uAdmin, 'QA3_FA_NOT_SEEDED') = 0
    RAISERROR('full_access 1: a code not in security.PERMISSION yet is not held by the Owner and the Admin', 16, 1);
IF security.fn_UserHasFullAccess(@uOwner) = 0 OR security.fn_UserHasFullAccess(@uAdmin) = 0 OR security.fn_UserHasFullAccess(@uPlain) = 1
    RAISERROR('full_access 1: fn_UserHasFullAccess is wrong', 16, 1);

/* the plain user: their ticked code, nothing else; nobody else gains anything */
IF security.fn_UserHasPermission(@uPlain, 'REQUEST_RAISE_SELF') = 0 OR security.fn_UserHasPermission(@uPlain, 'SYSTEM_RESET') = 1
   OR security.fn_UserHasPermission(@uPlain, 'QA3_FA_LATER') = 1
    RAISERROR('full_access 1: the plain user holds exactly their ticked code', 16, 1);
IF security.fn_UserHasPermission(NULL, 'SYSTEM_RESET') = 0
    RAISERROR('full_access 1: NULL is the system itself', 16, 1);

/* the effective view: every code for each of the two roles, once; the plain role's single row */
SET @n = (SELECT COUNT(*) FROM security.PERMISSION);
IF EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() f
           WHERE (SELECT COUNT(*) FROM security.vw_RolePermissionEffective v WHERE v.RoleId = f.RoleId) <> @n
              OR (SELECT COUNT(DISTINCT v.PermissionId) FROM security.vw_RolePermissionEffective v WHERE v.RoleId = f.RoleId) <> @n)
    RAISERROR('full_access 1: vw_RolePermissionEffective does not give the Owner and Admin every code once', 16, 1);
IF (SELECT COUNT(*) FROM security.vw_RolePermissionEffective WHERE RoleId = @rPlain) <> 1
    RAISERROR('full_access 1: vw_RolePermissionEffective changed the plain role', 16, 1);
ROLLBACK;
PRINT 'ok full_access_every_code';
GO

/* ---------------------------------------------------------------- 2. the functions and procedures that read permissions */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @n INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
DECLARE @today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);

/* EMP_VIEW_ALL: every branch */
IF (SELECT SeesAll FROM hr.fn_CallerScope(@uOwner)) = 0 OR (SELECT SeesAll FROM hr.fn_CallerScope(@uAdmin)) = 0
    RAISERROR('full_access 2: the Owner and the Admin must see every branch (hr.fn_CallerScope)', 16, 1);
IF (SELECT SeesAll FROM hr.fn_CallerScope(@uPlain)) = 1
    RAISERROR('full_access 2: the plain user must not see every branch', 16, 1);
DECLARE @scope TABLE (Kind CHAR(1), Id INT);
INSERT @scope EXEC hr.usp_Scope_CallerEmployees @CallerUserId = @uAdmin, @FromDate = '2026-08-01', @ToDate = '2026-08-31';
IF NOT EXISTS (SELECT 1 FROM @scope WHERE Kind = 'A')
    RAISERROR('full_access 2: the Admin''s scope for a period is not everybody (usp_Scope_CallerEmployees)', 16, 1);

/* OFFROSTER_TODAY / OFFROSTER_PAST */
IF attendance.fn_MayDecideUnrostered(@uOwner, @today) = 0 OR attendance.fn_MayDecideUnrostered(@uOwner, DATEADD(DAY, -3, @today)) = 0
   OR attendance.fn_MayDecideUnrostered(@uAdmin, @today) = 0 OR attendance.fn_MayDecideUnrostered(@uAdmin, DATEADD(DAY, -3, @today)) = 0
    RAISERROR('full_access 2: the Owner and the Admin decide days that are not on the roster, today and past', 16, 1);
IF attendance.fn_MayDecideUnrostered(@uPlain, @today) = 1
    RAISERROR('full_access 2: the plain user must not decide days that are not on the roster', 16, 1);

/* the codes in the sign-in token */
DECLARE @tok TABLE (Code VARCHAR(50), Module NVARCHAR(100));
INSERT @tok EXEC security.usp_User_GetPermissions @UserId = @uOwner;
SET @n = (SELECT COUNT(*) FROM security.PERMISSION);
IF (SELECT COUNT(DISTINCT Code) FROM @tok) <> @n OR NOT EXISTS (SELECT 1 FROM @tok WHERE Code = 'QA3_FA_LATER')
    RAISERROR('full_access 2: the Owner''s token must carry every code, the one added later included', 16, 1);
DELETE @tok;
INSERT @tok EXEC security.usp_User_GetPermissions @UserId = @uPlain;
IF (SELECT COUNT(*) FROM @tok) <> 1 RAISERROR('full_access 2: the plain user''s token must carry their one code', 16, 1);

/* who holds a code: the two roles, for a code nobody ticked */
DECLARE @holders TABLE (RoleId INT, RoleName NVARCHAR(200), ActiveUsers INT);
INSERT @holders EXEC security.usp_Permission_Holders @Code = 'QA3_FA_LATER';
IF (SELECT COUNT(*) FROM @holders h JOIN security.fn_FullAccessRoles() f ON f.RoleId = h.RoleId) <> (SELECT COUNT(*) FROM security.fn_FullAccessRoles())
   OR EXISTS (SELECT 1 FROM @holders WHERE RoleId = @rPlain)
    RAISERROR('full_access 2: usp_Permission_Holders must list exactly the Owner and Admin roles for a new code', 16, 1);

/* the align is idempotent: run again, every text stays as it is */
DECLARE @before INT = (SELECT CHECKSUM_AGG(CHECKSUM(m.definition)) FROM sys.sql_modules m
                       WHERE m.object_id IN (OBJECT_ID('hr.fn_CallerScope'), OBJECT_ID('attendance.fn_MayDecideUnrostered'),
                                             OBJECT_ID('payroll.usp_PayrollRun_Create'), OBJECT_ID('workflow.usp_Request_Cancel'),
                                             OBJECT_ID('security.usp_User_GetPermissions'), OBJECT_ID('hr.usp_SalaryComponent_Set')));
EXEC security.usp_FullAccess_Align;
IF @before <> (SELECT CHECKSUM_AGG(CHECKSUM(m.definition)) FROM sys.sql_modules m
               WHERE m.object_id IN (OBJECT_ID('hr.fn_CallerScope'), OBJECT_ID('attendance.fn_MayDecideUnrostered'),
                                     OBJECT_ID('payroll.usp_PayrollRun_Create'), OBJECT_ID('workflow.usp_Request_Cancel'),
                                     OBJECT_ID('security.usp_User_GetPermissions'), OBJECT_ID('hr.usp_SalaryComponent_Set')))
    RAISERROR('full_access 2: running usp_FullAccess_Align again changed a procedure', 16, 1);
ROLLBACK;
PRINT 'ok full_access_readers';
GO

/* ---------------------------------------------------------------- 3. the Owner cancels somebody's pending request */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @req INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], CurrentStepNo, Title)
SELECT TOP (1) d.RequestTypeId, d.WorkflowDefinitionId, (SELECT TOP (1) EmployeeId FROM hr.EMPLOYEE ORDER BY EmployeeId),
       @uPlain, 'Pending', 1, N'QA3 fa pending request'
FROM workflow.WORKFLOW_DEFINITION d ORDER BY d.WorkflowDefinitionId;
SET @req = SCOPE_IDENTITY();
DECLARE @res TABLE (RequestInstanceId INT, [Status] VARCHAR(20), ClosedReason NVARCHAR(300));
INSERT @res EXEC workflow.usp_Request_Cancel @RequestInstanceId = @req, @ActedByUserId = @uOwner, @Reason = N'QA3 fa the owner cancels';
IF (SELECT [Status] FROM workflow.REQUEST_INSTANCE WHERE RequestInstanceId = @req) <> 'Cancelled'
    RAISERROR('full_access 3: the Owner (no ticked rows) must be able to cancel somebody''s pending request', 16, 1);
ROLLBACK;
PRINT 'ok full_access_owner_cancels';
GO

/* ---------------------------------------------------------------- 4. ... and the plain user may not (refusal: own transaction) */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @req INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
INSERT INTO workflow.REQUEST_INSTANCE (RequestTypeId, WorkflowDefinitionId, EmployeeId, RaisedByUserId, [Status], CurrentStepNo, Title)
SELECT TOP (1) d.RequestTypeId, d.WorkflowDefinitionId, (SELECT TOP (1) EmployeeId FROM hr.EMPLOYEE ORDER BY EmployeeId),
       @uOwner, 'Pending', 1, N'QA3 fa pending request'
FROM workflow.WORKFLOW_DEFINITION d ORDER BY d.WorkflowDefinitionId;
SET @req = SCOPE_IDENTITY();
BEGIN TRY
    EXEC workflow.usp_Request_Cancel @RequestInstanceId = @req, @ActedByUserId = @uPlain, @Reason = N'QA3 fa not mine';
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Only the person who raised this request%'
    RAISERROR('full_access 4: the plain user must not cancel somebody else''s request, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_plain_cannot_cancel';
GO

/* ---------------------------------------------------------------- 5. the Owner prepares a payroll run (passes the role gate) */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = 'not-a-month', @CreatedByUserId = @uOwner;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'The period must look like%'
    RAISERROR('full_access 5: the Owner must pass "Payroll runs are prepared by HR" and reach the period check, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_owner_prepares_payroll';
GO

BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC payroll.usp_PayrollRun_Create @PeriodYearMonth = 'not-a-month', @CreatedByUserId = @uPlain;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Payroll runs are prepared by HR%'
    RAISERROR('full_access 5b: the plain user must be refused a payroll run, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_plain_cannot_prepare_payroll';
GO

/* ---------------------------------------------------------------- 6. the Owner changes a salary (passes the role gate) */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048), @ct INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ct = (SELECT TOP (1) ComponentTypeId FROM hr.COMPONENT_TYPE ORDER BY ComponentTypeId);
BEGIN TRY
    EXEC hr.usp_SalaryComponent_Set @EmployeeId = -1, @ComponentTypeId = @ct, @Amount = 100, @CurrencyCode = 'USD',
         @EffectiveFrom = '2026-12-01', @ActedByUserId = @uOwner;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Employee not found%'
    RAISERROR('full_access 6: the Owner must pass "Only HR can change a salary", got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_owner_changes_salary';
GO

BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC hr.usp_SalaryComponent_End @SalaryComponentId = -1, @EffectiveTo = '2026-12-31', @ActedByUserId = @uAdmin;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Salary component not found%'
    RAISERROR('full_access 6b: the Admin must pass "Only HR can change a salary" when ending one, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_admin_ends_salary';
GO

BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC hr.usp_SalaryComponent_End @SalaryComponentId = -1, @EffectiveTo = '2026-12-31', @ActedByUserId = @uPlain;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Only HR can change a salary%'
    RAISERROR('full_access 6c: the plain user must be refused a salary change, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_plain_cannot_change_salary';
GO

/* ---------------------------------------------------------------- 7. approving a payroll run stays the Owner's alone */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
IF security.fn_UserHasPermission(@uAdmin, 'PAYROLL_APPROVE') = 0
    RAISERROR('full_access 7: the Admin holds PAYROLL_APPROVE like every code', 16, 1);
BEGIN TRY
    EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = -1, @ActedByUserId = @uAdmin;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Only the Owner approves and locks a payroll run%'
    RAISERROR('full_access 7: the Admin must still be refused the payroll approval, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_approve_refuses_admin';
GO

BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC payroll.usp_PayrollRun_Approve @PayrollRunId = -1, @ActedByUserId = @uOwner;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'No such payroll run%'
    RAISERROR('full_access 7b: the Owner passes the approval''s role gate, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_approve_admits_owner';
GO

/* ---------------------------------------------------------------- 8. a reopen still needs the General Manager and the Owner */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
BEGIN TRY
    EXEC workflow.usp_Request_Reopen @RequestInstanceId = -1, @ActedByUserId = @uAdmin, @Reason = N'QA3 fa', @SignedWithPassword = 1;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Reopening a closed request needs the General Manager and the Owner%'
    RAISERROR('full_access 8: the Admin must not reopen a closed request, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_reopen_keeps_gm_and_owner';
GO

/* ---------------------------------------------------------------- 9. what a role grants: saved for others, refused for the two */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @keep INT, @add INT, @by INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @keep = (SELECT PermissionId FROM security.PERMISSION WHERE Code = 'REQUEST_RAISE_SELF');
SET @add = (SELECT PermissionId FROM security.PERMISSION WHERE Code = 'EMP_VIEW');
UPDATE security.ROLE_PERMISSION SET AssignedBy = @uOwner WHERE RoleId = @rPlain AND PermissionId = @keep;
DECLARE @ids NVARCHAR(100) = CONCAT(@keep, ',', @add, ', ', @add);
DECLARE @saved TABLE (PermissionId INT);
INSERT @saved EXEC security.usp_Role_SavePermissions @RoleId = @rPlain, @PermissionIds = @ids, @AssignedBy = @uAdmin;
IF (SELECT STRING_AGG(PermissionId, ',') WITHIN GROUP (ORDER BY PermissionId) FROM @saved)
   <> (SELECT STRING_AGG(PermissionId, ',') WITHIN GROUP (ORDER BY PermissionId) FROM security.PERMISSION WHERE PermissionId IN (@keep, @add))
    RAISERROR('full_access 9: the plain role must grant exactly the two codes saved', 16, 1);
SET @by = (SELECT AssignedBy FROM security.ROLE_PERMISSION WHERE RoleId = @rPlain AND PermissionId = @keep);
IF @by IS NULL OR @by <> @uOwner RAISERROR('full_access 9: a code the role keeps keeps who ticked it', 16, 1);
DELETE @saved;
INSERT @saved EXEC security.usp_Role_SavePermissions @RoleId = @rPlain, @PermissionIds = N'', @AssignedBy = @uAdmin;
IF EXISTS (SELECT 1 FROM security.ROLE_PERMISSION WHERE RoleId = @rPlain) RAISERROR('full_access 9: an empty list clears the role', 16, 1);
ROLLBACK;
PRINT 'ok full_access_role_save';
GO

BEGIN TRAN;
DECLARE @err NVARCHAR(2048), @owner INT = (SELECT RoleId FROM security.[ROLE] WHERE Name = N'Owner'), @before INT;
SET @before = (SELECT COUNT(*) FROM security.ROLE_PERMISSION WHERE RoleId = @owner);
BEGIN TRY
    EXEC security.usp_Role_SavePermissions @RoleId = @owner, @PermissionIds = N'', @AssignedBy = NULL;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Owner and Admin always have every permission. Their permissions cannot be changed.'
    RAISERROR('full_access 9b: emptying the Owner role must be refused, got [%s]', 16, 1, @err);
IF (SELECT COUNT(*) FROM security.ROLE_PERMISSION WHERE RoleId = @owner) <> @before
    RAISERROR('full_access 9b: the refusal must change nothing', 16, 1);
ROLLBACK;
PRINT 'ok full_access_role_save_refuses_owner';
GO

BEGIN TRAN;
DECLARE @err NVARCHAR(2048), @admin INT = (SELECT RoleId FROM security.[ROLE] WHERE Name = N'Admin');
BEGIN TRY
    EXEC security.usp_Role_SavePermissions @RoleId = @admin, @PermissionIds = N'1', @AssignedBy = NULL;
    SET @err = N'(no refusal)';
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Owner and Admin always have every permission%'
    RAISERROR('full_access 9c: trimming the Admin role must be refused, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_role_save_refuses_admin';
GO

DROP PROCEDURE IF EXISTS #fa_setup;
GO
PRINT 'ok full_access_owner_admin';
