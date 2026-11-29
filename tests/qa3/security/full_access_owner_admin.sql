/* Script 126 scenario (docs/126_owner_admin_full_access.sql): the Owner and Admin roles hold every permission with NO
   row of security.ROLE_PERMISSION - a code added later and a code not even in security.PERMISSION included - in every
   function that reads permissions, and the rules that named "HR or Admin" admit the Owner (and say so); approving a payroll
   run and reopening a closed request keep their own people; only the Owner gives or takes the Owner role; and the drift
   checks: a check put back from an older copy reads as pending (Fixable) until usp_FullAccess_Align runs again, other
   procedures that read ROLE_PERMISSION or compare role names are named (a lower-case "role_permission" in a comment is
   not), a header quoted in a comment is not taken for the real one, a refusal is reworded only once its check is changed,
   and the checks of scripts 124 and 125 (rebuild a roster, "No salary, attendance or roster") follow the rule. Each phase runs in its own BEGIN TRAN ... ROLLBACK on a dev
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
IF @err <> N'Only the person who raised this request, the employee it concerns, HR, the Owner or the Admin may cancel it.'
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
IF @err <> N'Payroll runs are prepared by HR, the Owner or the Admin.'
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
IF @err <> N'Only HR, the Owner or the Admin can change a salary.'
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

/* ---------------------------------------------------------------- 10. the Owner and the Admin list anybody's swap partners */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @e INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @e = (SELECT TOP (1) e.EmployeeId FROM hr.EMPLOYEE e WHERE e.IsDeleted = 0 ORDER BY e.EmployeeId);
DECLARE @list TABLE (EmployeeId INT, FullName NVARCHAR(150), Position NVARCHAR(100), Branch NVARCHAR(100), TerminationDate DATE, IsRequester BIT);
INSERT @list EXEC hr.usp_Employee_GetSwapCounterparts @EmployeeId = @e, @CallerUserId = @uOwner;
INSERT @list EXEC hr.usp_Employee_GetSwapCounterparts @EmployeeId = @e, @CallerUserId = @uAdmin;
IF (SELECT COUNT(*) FROM @list WHERE IsRequester = 1 AND EmployeeId = @e) <> 2
    RAISERROR('full_access 10: the Owner and the Admin (no REQUEST_RAISE_OTHERS ticked) must list anybody''s swap partners', 16, 1);
ROLLBACK;
PRINT 'ok full_access_swap_partners';
GO

/* ---------------------------------------------------------------- 11. an Owner with no ticked row is the last account that can manage users */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @B INT, @D INT, @P INT,
        @Today DATE = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Middle East Standard Time' AS DATE);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
UPDATE security.[USER] SET IsActive = 0 WHERE UserId <> @uOwner AND IsActive = 1;
INSERT INTO hr.BRANCH (Name, IsActive) VALUES (N'QA3 fa branch', 1);          SET @B = SCOPE_IDENTITY();
INSERT INTO hr.DEPARTMENT (Name, IsActive) VALUES (N'QA3 fa department', 1);  SET @D = SCOPE_IDENTITY();
INSERT INTO hr.[POSITION] (Title, IsActive) VALUES (N'QA3 fa position', 1);   SET @P = SCOPE_IDENTITY();
INSERT INTO hr.EMPLOYEE (UserId, BranchId, DepartmentId, PositionId, FullName, HireDate, TerminationDate, ApprovalTier, PreferredLanguage)
VALUES (@uOwner, @B, @D, @P, N'QA3 fa the owner left', '2024-01-01', DATEADD(DAY, -1, @Today), 5, 'en');
DECLARE @r TABLE (EmployeesApplied INT, UsersDisabled INT, UsersKept INT, BranchManagersCleared INT, PinMappingsRemoved INT,
                  StepsWaiting INT, OpenRequests INT, Summary NVARCHAR(MAX));
INSERT @r EXEC hr.usp_Employee_ApplyDueTerminations;
IF NOT EXISTS (SELECT 1 FROM security.[USER] WHERE UserId = @uOwner AND IsActive = 1)
    RAISERROR('full_access 11: the Owner (no ticked USER_MANAGE) is the last active account that can manage users and must be kept', 16, 1);
IF NOT EXISTS (SELECT 1 FROM hr.EMPLOYEE_TERMINATION_EFFECT x JOIN hr.EMPLOYEE e ON e.EmployeeId = x.EmployeeId
               WHERE e.UserId = @uOwner AND x.Effect = 'UserKept')
    RAISERROR('full_access 11: the kept login must be logged as UserKept', 16, 1);
ROLLBACK;
PRINT 'ok full_access_last_user_manager';
GO

/* ---------------------------------------------------------------- 12. only the Owner gives or takes the Owner role */
/* 12a. the Admin cannot make himself the Owner (usp_User_SetRoles stops: each refusal in its own transaction) */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048) = N'(no refusal)', @ids NVARCHAR(100);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ids = (SELECT STRING_AGG(CONVERT(NVARCHAR(20), RoleId), ',') FROM security.[ROLE] WHERE Name IN (N'Admin', N'Owner'));
DECLARE @roles TABLE (RoleId INT, Name NVARCHAR(200));
BEGIN TRY
    INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uAdmin, @RoleIds = @ids, @AssignedBy = @uAdmin;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
IF @err <> N'You cannot give yourself the Owner role.'
    RAISERROR('full_access 12a: the Admin must not give himself the Owner role, got [%s]', 16, 1, @err);
PRINT 'ok full_access_admin_cannot_make_himself_owner';
GO

/* 12b. ... nor give it to somebody else while there is an Owner */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048) = N'(no refusal)', @ids NVARCHAR(100);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ids = CONCAT(@rPlain, N',', (SELECT RoleId FROM security.[ROLE] WHERE Name = N'Owner'));
DECLARE @roles TABLE (RoleId INT, Name NVARCHAR(200));
BEGIN TRY
    INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uPlain, @RoleIds = @ids, @AssignedBy = @uAdmin;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
IF @err <> N'Only the Owner can give or take the Owner role.'
    RAISERROR('full_access 12b: the Admin must not give the Owner role away, got [%s]', 16, 1, @err);
PRINT 'ok full_access_admin_cannot_give_owner';
GO

/* 12c. ... nor take it from the Owner */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048) = N'(no refusal)', @ids NVARCHAR(100);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ids = CONVERT(NVARCHAR(20), @rPlain);
DECLARE @roles TABLE (RoleId INT, Name NVARCHAR(200));
BEGIN TRY
    INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uOwner, @RoleIds = @ids, @AssignedBy = @uAdmin;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
IF @err <> N'Only the Owner can give or take the Owner role.'
    RAISERROR('full_access 12c: the Admin must not take the Owner role away, got [%s]', 16, 1, @err);
PRINT 'ok full_access_admin_cannot_take_owner';
GO

/* 12d. the Owner gives it; the Admin still changes every other role, the Owner's own included; a script (NULL) may */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @ids NVARCHAR(100), @owner INT, @hr INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @owner = (SELECT RoleId FROM security.[ROLE] WHERE Name = N'Owner');
SET @hr = (SELECT RoleId FROM security.[ROLE] WHERE Name = N'HR');
DECLARE @roles TABLE (RoleId INT, Name NVARCHAR(200));
SET @ids = CONCAT(@rPlain, N',', @owner);
INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uPlain, @RoleIds = @ids, @AssignedBy = @uOwner;
IF payroll.fn_UserHasRole(@uPlain, N'Owner') = 0 RAISERROR('full_access 12d: the Owner must be able to give the Owner role', 16, 1);
SET @ids = CONCAT(@rPlain, N',', @owner, N',', @hr);
INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uPlain, @RoleIds = @ids, @AssignedBy = @uAdmin;
IF payroll.fn_UserHasRole(@uPlain, N'HR') = 0 RAISERROR('full_access 12d: the Admin must still change the other roles of an Owner', 16, 1);
SET @ids = CONCAT(@owner, N',', @hr);
INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uOwner, @RoleIds = @ids, @AssignedBy = @uAdmin;
INSERT @roles EXEC security.usp_User_SetRoles @UserId = @uAdmin, @RoleIds = @ids, @AssignedBy = NULL;
IF payroll.fn_UserHasRole(@uAdmin, N'Owner') = 0 RAISERROR('full_access 12d: a script (no caller) may give the Owner role', 16, 1);
ROLLBACK;
PRINT 'ok full_access_owner_gives_owner';
GO

/* 12e. a new account; and while nobody is the Owner, setting the system up names one (never yourself) */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @ids NVARCHAR(100), @err NVARCHAR(2048);
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ids = (SELECT CONVERT(NVARCHAR(20), RoleId) FROM security.[ROLE] WHERE Name = N'Owner');
SET @err = N'(no refusal)';
BEGIN TRY EXEC security.usp_User_AssertOwnerRoleChange @UserId = NULL, @RoleIds = @ids, @ActedBy = @uAdmin; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err <> N'Only the Owner can give or take the Owner role.'
    RAISERROR('full_access 12e: the Admin must not create an account with the Owner role, got [%s]', 16, 1, @err);
EXEC security.usp_User_AssertOwnerRoleChange @UserId = NULL, @RoleIds = @ids, @ActedBy = @uOwner;   -- the Owner may
EXEC security.usp_User_AssertOwnerRoleChange @UserId = @uPlain, @RoleIds = N'', @ActedBy = @uAdmin; -- no Owner role in it

DELETE ur FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId WHERE r.Name = N'Owner';
EXEC security.usp_User_AssertOwnerRoleChange @UserId = @uPlain, @RoleIds = @ids, @ActedBy = @uAdmin;    -- nobody is the Owner yet
SET @err = N'(no refusal)';
BEGIN TRY EXEC security.usp_User_AssertOwnerRoleChange @UserId = @uAdmin, @RoleIds = @ids, @ActedBy = @uAdmin; END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err <> N'You cannot give yourself the Owner role.'
    RAISERROR('full_access 12e: nobody gives himself the Owner role, even while there is no Owner, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_owner_role_new_account_and_first_owner';
GO

/* ---------------------------------------------------------------- 13. names that only look like Owner or Admin */
BEGIN TRAN;
INSERT INTO security.[ROLE] (Name) VALUES (N'ＡＤＭＩＮＩＳＴＲＡＴＯＲ'), (N'admınıstrator'), (N'System' + NCHAR(12288) + N'Admin');
IF EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() f
           WHERE f.Name IN (N'ＡＤＭＩＮＩＳＴＲＡＴＯＲ' COLLATE Latin1_General_BIN2, N'admınıstrator' COLLATE Latin1_General_BIN2,
                            (N'System' + NCHAR(12288) + N'Admin') COLLATE Latin1_General_BIN2))
    RAISERROR('full_access 13: a full-width letter, a dotless i or an ideographic space must not make a role full access (the API and the web would not agree)', 16, 1);
ROLLBACK;
BEGIN TRAN;
INSERT INTO security.[ROLE] (Name) VALUES (N'system admin');
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccessRoles() WHERE Name = N'system admin')
    RAISERROR('full_access 13: "system admin" (case and spaces ignored) is full access', 16, 1);
ROLLBACK;
PRINT 'ok full_access_look_alike_names';
GO

/* ---------------------------------------------------------------- 14. a check put back from an older copy is pending until aligned again */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048), @ct INT, @t NVARCHAR(MAX),
        @Old NVARCHAR(400), @New NVARCHAR(800), @h INT, @k INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @ct = (SELECT TOP (1) ComponentTypeId FROM hr.COMPONENT_TYPE ORDER BY ComponentTypeId);
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Fixable = 1)
    RAISERROR('full_access 14: nothing may be pending before the test', 16, 1);

/* what a later script copying the repo's text would write: every edit of 126 undone */
SET @t = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_Set'));
DECLARE u CURSOR LOCAL FAST_FORWARD FOR SELECT Old, New FROM security.fn_FullAccess_Patches() WHERE Name = N'hr.usp_SalaryComponent_Set';
OPEN u; FETCH NEXT FROM u INTO @Old, @New;
WHILE @@FETCH_STATUS = 0 BEGIN SET @t = REPLACE(@t, @New, @Old); FETCH NEXT FROM u INTO @Old, @New; END
CLOSE u; DEALLOCATE u;
SET @h = security.fn_FullAccess_HeaderAt(@t, N'hr.usp_SalaryComponent_Set'); SET @k = @h + 6;
WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
SET @t = STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
EXEC (@t);

IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'hr.usp_SalaryComponent_Set' AND Fixable = 1 AND Kind = 'role')
    RAISERROR('full_access 14: the reverted salary check must read as pending and fixable', 16, 1);
/* deploy/check-scripts.sql's condition for 126 */
IF IIF(OBJECT_ID('security.usp_Role_SavePermissions') IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Fixable = 1), 1, 0) <> 0
    RAISERROR('full_access 14: check-scripts must show 126 missing while a check is reverted', 16, 1);
SET @err = N'(no refusal)';
BEGIN TRY
    EXEC hr.usp_SalaryComponent_Set @EmployeeId = -1, @ComponentTypeId = @ct, @Amount = 100, @CurrencyCode = 'USD',
         @EffectiveFrom = '2026-12-01', @ActedByUserId = @uOwner;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err <> N'Only HR can change a salary.'
    RAISERROR('full_access 14: the reverted copy refuses the Owner (the drift the check guards against), got [%s]', 16, 1, @err);

EXEC security.usp_FullAccess_Align;
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Fixable = 1)
    RAISERROR('full_access 14: running the align again must leave nothing pending', 16, 1);
SET @err = N'(no refusal)';
BEGIN TRY
    EXEC hr.usp_SalaryComponent_Set @EmployeeId = -1, @ComponentTypeId = @ct, @Amount = 100, @CurrencyCode = 'USD',
         @EffectiveFrom = '2026-12-01', @ActedByUserId = @uOwner;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Employee not found%'
    RAISERROR('full_access 14: after the align the Owner passes the salary check again, got [%s]', 16, 1, @err);
ROLLBACK;
PRINT 'ok full_access_drift_is_pending_until_aligned';
GO

/* ---------------------------------------------------------------- 15. other procedures that read ROLE_PERMISSION or name roles are named */
BEGIN TRAN;
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_reads_rp @u INT AS SELECT 1 FROM security.USER_ROLE ur JOIN security.ROLE_PERMISSION rp ON rp.RoleId = ur.RoleId WHERE ur.UserId = @u;');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_hr_only @u INT AS SELECT 1 FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId WHERE ur.UserId = @u AND r.Name = N''HR'';');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_admin_only @u INT AS SELECT payroll.fn_UserHasRole(@u, N''Admin'');');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_all_named @u INT AS SELECT 1 FROM security.USER_ROLE ur JOIN security.[ROLE] r ON r.RoleId = ur.RoleId WHERE ur.UserId = @u AND r.Name IN (N''Owner'', N''Admin'', N''HR'');');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_plain AS /* Role permissions are listed on the page */ SELECT name FROM sys.schemas WHERE name = ''hr'';');
/* a real reference in another case of the letters (the collation accepts it) is found through SQL Server's dependency list;
   the same words in a comment are not */
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_reads_lower @u INT AS SELECT 1 FROM security.USER_ROLE ur JOIN security.role_permission rp ON rp.RoleId = ur.RoleId WHERE ur.UserId = @u;');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_comment_lower AS /* reads security.role_permission elsewhere */ SELECT 1;');
IF (SELECT COUNT(*) FROM security.fn_FullAccess_Pending()
    WHERE Kind = 'other' AND Fixable = 0 AND Name IN (N'dbo.qa3_fa_reads_rp', N'dbo.qa3_fa_hr_only', N'dbo.qa3_fa_admin_only', N'dbo.qa3_fa_reads_lower')) <> 4
    RAISERROR('full_access 15: a procedure that reads ROLE_PERMISSION (in any case), or names HR or Admin alone, must be named as an OWNER CHECK', 16, 1);
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name IN (N'dbo.qa3_fa_all_named', N'dbo.qa3_fa_plain', N'dbo.qa3_fa_comment_lower'))
    RAISERROR('full_access 15: a check naming the Owner and the Admin, or a comment about role permissions, is not an OWNER CHECK', 16, 1);
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name LIKE N'security.%FullAccess%' OR Name = N'security.usp_Role_SavePermissions'
                                                             OR Name = N'core.usp_Dashboard_Get')
    RAISERROR('full_access 15: 126''s own objects and the dashboard are not OWNER CHECKs', 16, 1);
ROLLBACK;
PRINT 'ok full_access_other_checks_are_named';
GO

/* ---------------------------------------------------------------- 16. a differently written join left in an edited check is not "done" */
BEGIN TRAN;
DECLARE @t NVARCHAR(MAX), @h INT, @k INT;
SET @t = REPLACE(OBJECT_DEFINITION(OBJECT_ID('security.usp_Permission_Holders')),
                 N'security.vw_RolePermissionEffective rp ON rp.RoleId', N'security.ROLE_PERMISSION rp ON rp.RoleId')
         + NCHAR(10) + N'/* QA3 fa: a second read, written another way */' + NCHAR(10)
         + N'IF 1 = 0 SELECT x.PermissionId FROM security.ROLE_PERMISSION AS x WHERE x.RoleId = 0;';
SET @h = security.fn_FullAccess_HeaderAt(@t, N'security.usp_Permission_Holders'); SET @k = @h + 6;
WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
SET @t = STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
EXEC (@t);
EXEC security.usp_FullAccess_Align;
IF CHARINDEX(N'security.vw_RolePermissionEffective rp ON rp.RoleId', OBJECT_DEFINITION(OBJECT_ID('security.usp_Permission_Holders'))) = 0
    RAISERROR('full_access 16: the fragment written as the repo wrote it must still be edited', 16, 1);
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'security.usp_Permission_Holders' AND Kind = 'perm' AND Fixable = 0)
    RAISERROR('full_access 16: the ROLE_PERMISSION left in it must be an OWNER CHECK', 16, 1);
ROLLBACK;
PRINT 'ok full_access_partial_edit_is_an_owner_check';
GO

/* ---------------------------------------------------------------- 17. a header quoted in a comment is not taken for the real one */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048), @t NVARCHAR(MAX),
        @Old NVARCHAR(400), @New NVARCHAR(800), @h INT, @k INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
SET @t = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_End'));
DECLARE u CURSOR LOCAL FAST_FORWARD FOR SELECT Old, New FROM security.fn_FullAccess_Patches() WHERE Name = N'hr.usp_SalaryComponent_End';
OPEN u; FETCH NEXT FROM u INTO @Old, @New;
WHILE @@FETCH_STATUS = 0 BEGIN SET @t = REPLACE(@t, @New, @Old); FETCH NEXT FROM u INTO @Old, @New; END
CLOSE u; DEALLOCATE u;
SET @h = security.fn_FullAccess_HeaderAt(@t, N'hr.usp_SalaryComponent_End'); SET @k = @h + 6;
WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
SET @t = N'/* history: CREATE PROCEDURE hr.usp_SalaryComponent_End was first written in 2025; script 61 had
   CREATE PROCEDURE hr.usp_SalaryComponent_Old /* nested: CREATE FUNCTION hr.usp_SalaryComponent_End */ */
-- CREATE   PROCEDURE [hr].[usp_SalaryComponent_End] (an old header kept in a comment)
' + STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
EXEC (@t);
IF security.fn_FullAccess_HeaderAt(OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_End')), N'hr.usp_SalaryComponent_End') < 200
    RAISERROR('full_access 17: the header must be found after the comments', 16, 1);
EXEC security.usp_FullAccess_Align;                    -- before the fix: "There is already an object named ..."
SET @err = N'(no refusal)';
BEGIN TRY
    EXEC hr.usp_SalaryComponent_End @SalaryComponentId = -1, @EffectiveTo = '2026-12-31', @ActedByUserId = @uOwner;
END TRY
BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
IF @err NOT LIKE N'Salary component not found%'
    RAISERROR('full_access 17: after the align the Owner passes the salary check, got [%s]', 16, 1, @err);
IF CHARINDEX(N'/* history: CREATE PROCEDURE hr.usp_SalaryComponent_End', OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_End'))) <> 1
    RAISERROR('full_access 17: the comments must be kept as they were', 16, 1);
IF security.fn_FullAccess_HeaderAt(N'CREATE PROCEDURE hr.usp_SalaryComponent_EndX AS SELECT 1', N'hr.usp_SalaryComponent_End') <> 0
   OR security.fn_FullAccess_HeaderAt(N'SELECT ''CREATE PROCEDURE hr.x'' x; CREATE PROCEDURE [hr].x AS SELECT 1', N'hr.x') <> 35
    RAISERROR('full_access 17: the header must carry the object''s whole name, outside strings', 16, 1);
ROLLBACK;
PRINT 'ok full_access_header_outside_comments';
GO

/* ---------------------------------------------------------------- 18. the checks of scripts 124 and 125 follow the rule */
/* attendance.fn_RosterRebuild_May (ROSTER_REBUILD) and hr.usp_Employee_SetExempt (EMP_EXEMPT_SET) read ROLE_PERMISSION and
   named 'Owner' and 'Admin' exactly before 126 edited them: a role spelt "System Admin" with no ticked row did not pass. */
IF OBJECT_ID('attendance.fn_RosterRebuild_May') IS NOT NULL AND OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL
BEGIN
    BEGIN TRAN;
    DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @uSys INT, @rSys INT;
    EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
    INSERT INTO security.[ROLE] (Name) VALUES (N'System Admin'); SET @rSys = SCOPE_IDENTITY();
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA3 fa system admin', N'x', 1); SET @uSys = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@uSys, @rSys);
    DELETE rp FROM security.ROLE_PERMISSION rp WHERE rp.RoleId = @rSys;

    IF attendance.fn_RosterRebuild_May(@uOwner) = 0 OR attendance.fn_RosterRebuild_May(@uAdmin) = 0 OR attendance.fn_RosterRebuild_May(@uSys) = 0
        RAISERROR('full_access 18: the Owner, the Admin and a "System Admin" role with no ticked row may rebuild a roster', 16, 1);
    IF attendance.fn_RosterRebuild_May(@uPlain) = 1
        RAISERROR('full_access 18: the plain user may not rebuild a roster', 16, 1);
    /* a role given ROSTER_REBUILD on the page still may */
    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId) SELECT @rPlain, PermissionId FROM security.PERMISSION WHERE Code = 'ROSTER_REBUILD';
    IF attendance.fn_RosterRebuild_May(@uPlain) = 0
        RAISERROR('full_access 18: a role given ROSTER_REBUILD may rebuild a roster', 16, 1);
    IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name IN (N'attendance.fn_RosterRebuild_May', N'hr.usp_Employee_SetExempt'))
        RAISERROR('full_access 18: the checks of 124 and 125 must not be OWNER CHECKs once 126 is applied', 16, 1);
    IF CHARINDEX(N'ROLE_PERMISSION' COLLATE Latin1_General_CS_AS, OBJECT_DEFINITION(OBJECT_ID('attendance.fn_RosterRebuild_May')) COLLATE Latin1_General_CS_AS) > 0
       OR CHARINDEX(N'ROLE_PERMISSION' COLLATE Latin1_General_CS_AS, OBJECT_DEFINITION(OBJECT_ID('hr.usp_Employee_SetExempt')) COLLATE Latin1_General_CS_AS) > 0
        RAISERROR('full_access 18: the checks of 124 and 125 must read the effective permissions', 16, 1);
    ROLLBACK;
END
PRINT 'ok full_access_rebuild_roster_follows_the_rule';
GO

/* 18b-18d. "No salary, attendance or roster": one call a phase (the procedure sets XACT_ABORT ON, so a refusal caught
   here leaves the transaction unable to write: trap 21). Passing the permission check reads "Employee not found." */
IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL
BEGIN
    BEGIN TRAN;
    DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048) = N'(no refusal)';
    EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
    BEGIN TRY EXEC hr.usp_Employee_SetExempt @EmployeeId = -1, @IsExempt = 1, @CallerUserId = @uOwner; END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
    IF @err NOT LIKE N'Employee not found%'
        RAISERROR('full_access 18b: the Owner with no ticked row passes the EMP_EXEMPT_SET check, got [%s]', 16, 1, @err);
    ROLLBACK;
END
PRINT 'ok full_access_owner_sets_exempt';
GO

IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL
BEGIN
    BEGIN TRAN;
    DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @uSys INT, @rSys INT, @err NVARCHAR(2048) = N'(no refusal)';
    EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
    INSERT INTO security.[ROLE] (Name) VALUES (N'Administrator'); SET @rSys = SCOPE_IDENTITY();
    INSERT INTO security.[USER] (Username, PasswordHash, IsActive) VALUES (N'QA3 fa administrator', N'x', 1); SET @uSys = SCOPE_IDENTITY();
    INSERT INTO security.USER_ROLE (UserId, RoleId) VALUES (@uSys, @rSys);
    BEGIN TRY EXEC hr.usp_Employee_SetExempt @EmployeeId = -1, @IsExempt = 1, @CallerUserId = @uSys; END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
    IF @err NOT LIKE N'Employee not found%'
        RAISERROR('full_access 18c: a role spelt "Administrator" with no ticked row passes the EMP_EXEMPT_SET check, got [%s]', 16, 1, @err);
    ROLLBACK;
END
PRINT 'ok full_access_administrator_sets_exempt';
GO

IF OBJECT_ID('hr.usp_Employee_SetExempt') IS NOT NULL
BEGIN
    BEGIN TRAN;
    DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @err NVARCHAR(2048) = N'(no refusal)';
    EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
    BEGIN TRY EXEC hr.usp_Employee_SetExempt @EmployeeId = -1, @IsExempt = 1, @CallerUserId = @uPlain; END TRY
    BEGIN CATCH SET @err = ERROR_MESSAGE(); END CATCH
    IF @err NOT LIKE N'You do not have the permission to change%'
        RAISERROR('full_access 18d: the plain user is refused the EMP_EXEMPT_SET check, got [%s]', 16, 1, @err);
    ROLLBACK;
END
PRINT 'ok full_access_plain_cannot_set_exempt';
GO

/* ---------------------------------------------------------------- 19. a lower-case "role_permission" in a comment is no OWNER CHECK */
BEGIN TRAN;
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_comment_case AS /* see the role_permission page, and the Role_Permission notes */ SELECT 1;');
EXEC (N'CREATE PROCEDURE dbo.qa3_fa_reads_rp_upper @u INT AS SELECT 1 FROM security.USER_ROLE ur JOIN security.ROLE_PERMISSION rp ON rp.RoleId = ur.RoleId WHERE ur.UserId = @u;');
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'dbo.qa3_fa_comment_case')
    RAISERROR('full_access 19: a comment that says role_permission in another case is not an OWNER CHECK', 16, 1);
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'dbo.qa3_fa_reads_rp_upper' AND Kind = 'other' AND Fixable = 0)
    RAISERROR('full_access 19: a real read of ROLE_PERMISSION is still an OWNER CHECK', 16, 1);
ROLLBACK;
PRINT 'ok full_access_sweep_reads_the_case';
GO

/* ---------------------------------------------------------------- 20. a refusal is reworded only once its check is changed */
BEGIN TRAN;
DECLARE @uOwner INT, @uAdmin INT, @uPlain INT, @rPlain INT, @pLater INT, @t NVARCHAR(MAX), @Old NVARCHAR(400), @New NVARCHAR(800), @h INT, @k INT;
EXEC #fa_setup @uOwner OUTPUT, @uAdmin OUTPUT, @uPlain OUTPUT, @rPlain OUTPUT, @pLater OUTPUT;
/* the salary check as an older copy, with its role test written another way (as production might) */
SET @t = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_Set'));
DECLARE u CURSOR LOCAL FAST_FORWARD FOR SELECT Old, New FROM security.fn_FullAccess_Patches() WHERE Name = N'hr.usp_SalaryComponent_Set';
OPEN u; FETCH NEXT FROM u INTO @Old, @New;
WHILE @@FETCH_STATUS = 0 BEGIN SET @t = REPLACE(@t, @New, @Old); FETCH NEXT FROM u INTO @Old, @New; END
CLOSE u; DEALLOCATE u;
SET @t = REPLACE(@t, N'r.Name IN (N''HR'', N''Admin'')', N'r.Name IN (N''HR'',N''Admin'')');
SET @h = security.fn_FullAccess_HeaderAt(@t, N'hr.usp_SalaryComponent_Set'); SET @k = @h + 6;
WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
SET @t = STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
EXEC (@t);
EXEC security.usp_FullAccess_Align;
SET @t = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_Set'));
IF CHARINDEX(N'''Only HR can change a salary.''', @t) = 0 OR CHARINDEX(N'the Owner or the Admin can change a salary', @t) > 0
    RAISERROR('full_access 20: the refusal must keep naming HR alone while its check still admits HR and Admin only', 16, 1);
IF NOT EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'hr.usp_SalaryComponent_Set' AND Kind = 'role' AND Fixable = 0)
    RAISERROR('full_access 20: the check written another way is an OWNER CHECK', 16, 1);
/* written as the repo wrote it again: the check is changed, and then its refusal */
SET @t = REPLACE(@t, N'r.Name IN (N''HR'',N''Admin'')', N'r.Name IN (N''HR'', N''Admin'')');
SET @h = security.fn_FullAccess_HeaderAt(@t, N'hr.usp_SalaryComponent_Set'); SET @k = @h + 6;
WHILE SUBSTRING(@t, @k, 1) IN (N' ', NCHAR(9), NCHAR(13), NCHAR(10)) SET @k += 1;
SET @t = STUFF(@t, @h, @k - @h, N'CREATE OR ALTER ');
EXEC (@t);
EXEC security.usp_FullAccess_Align;
SET @t = OBJECT_DEFINITION(OBJECT_ID('hr.usp_SalaryComponent_Set'));
IF CHARINDEX(N'''Only HR, the Owner or the Admin can change a salary.''', @t) = 0 OR CHARINDEX(N'fn_FullAccessRoles', @t) = 0
    RAISERROR('full_access 20: once the check is changed, its refusal names the Owner and the Admin too', 16, 1);
IF EXISTS (SELECT 1 FROM security.fn_FullAccess_Pending() WHERE Name = N'hr.usp_SalaryComponent_Set')
    RAISERROR('full_access 20: nothing is left pending for the salary check', 16, 1);
ROLLBACK;
PRINT 'ok full_access_refusal_follows_its_check';
GO

DROP PROCEDURE IF EXISTS #fa_setup;
GO
PRINT 'ok full_access_owner_admin';
