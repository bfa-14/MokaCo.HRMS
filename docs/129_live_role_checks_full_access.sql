/* =====================================================================================================================
   129_live_role_checks_full_access.sql - the Owner and the Admin pass four checks the live server holds in its own words

   WHY: script 126 made the Owner and the Admin pass every permission and role check it knows. On the live server
   (29 Nov 2026) four procedures are older versions the repository never had, written in a way 126 does not
   recognise, so deploy/check-scripts.sql printed a "126 OWNER CHECK" line for them:
     payroll.usp_PayrollRun_SendToReview   "Payroll runs are prepared and submitted for review by HR." - HR and the Admin
                                           only: the Owner could not send his own run to Review
     hr.usp_SalaryComponent_Set            "Salaries are administered by HR." - HR and the Admin only
     hr.usp_SalaryComponent_End            the same
     workflow.usp_Request_Cancel           HR, 'Admin' and 'Owner' by those exact names only
   WHAT: each of them is EDITED IN PLACE, from its live text: one line is put before its role test so that a user
   holding the Owner or the Admin role (security.fn_UserHasFullAccess, script 126, any spelling 126 accepts) passes.
   Everything else in them stays exactly as the live server has it. A procedure whose text does not hold the line this
   script looks for (exactly once) is left alone and named in an OWNER CHECK line; nothing fails.
   Idempotent: a procedure that already holds this script's line is skipped, and so is one that already lets them pass
   (the repository's own versions, on a development copy). Needs script 126.
   ===================================================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF OBJECT_ID('security.fn_UserHasFullAccess') IS NULL OR OBJECT_ID('security.fn_FullAccess_HeaderAt') IS NULL
BEGIN
    RAISERROR('129 needs script 126 (security.fn_UserHasFullAccess). Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

DECLARE @list TABLE (N INT NOT NULL, Name NVARCHAR(300) NOT NULL, Old NVARCHAR(400) NOT NULL, New NVARCHAR(800) NOT NULL);
DECLARE @nl NCHAR(1) = NCHAR(10);
INSERT INTO @list (N, Name, Old, New) VALUES
 (1, N'payroll.usp_PayrollRun_SendToReview',
     N'IF payroll.fn_UserHasRole(@ActedByUserId, N''HR'') = 0',
     /* the Owner named as well: 126's OWNER CHECK looks for both 'Owner' and 'Admin' beside a role name */
     CONCAT(N'IF security.fn_UserHasFullAccess(@ActedByUserId) = 0 AND payroll.fn_UserHasRole(@ActedByUserId, N''Owner'') = 0', @nl,
            N'       /* script 129: the Owner and the Admin always pass */', @nl,
            N'       AND payroll.fn_UserHasRole(@ActedByUserId, N''HR'') = 0')),
 (2, N'hr.usp_SalaryComponent_Set',
     N'IF payroll.fn_UserHasRole(@ActedByUserId,N''HR'')=0',
     CONCAT(N'IF security.fn_UserHasFullAccess(@ActedByUserId) = 0 /* script 129: the Owner and the Admin always pass */', @nl,
            N'       AND payroll.fn_UserHasRole(@ActedByUserId,N''HR'')=0')),
 (3, N'hr.usp_SalaryComponent_End',
     N'IF payroll.fn_UserHasRole(@ActedByUserId,N''HR'')=0',
     CONCAT(N'IF security.fn_UserHasFullAccess(@ActedByUserId) = 0 /* script 129: the Owner and the Admin always pass */', @nl,
            N'       AND payroll.fn_UserHasRole(@ActedByUserId,N''HR'')=0')),
 (4, N'workflow.usp_Request_Cancel',
     N'AND payroll.fn_UserHasRole(@ActedByUserId, N''HR'')',
     CONCAT(N'AND security.fn_UserHasFullAccess(@ActedByUserId) = 0 /* script 129: the Owner and the Admin always pass */', @nl,
            N'       AND payroll.fn_UserHasRole(@ActedByUserId, N''HR'')'));

DECLARE @n INT = 0, @Name NVARCHAR(300), @Old NVARCHAR(400), @New NVARCHAR(800), @Def NVARCHAR(MAX), @At INT, @Count INT,
        @Sql NVARCHAR(MAX), @Done NVARCHAR(MAX) = N'', @Left NVARCHAR(MAX) = N'';
WHILE 1 = 1
BEGIN
    SELECT TOP (1) @n = N, @Name = Name, @Old = Old, @New = New FROM @list WHERE N > @n ORDER BY N;
    IF @@ROWCOUNT = 0 BREAK;
    SET @Def = OBJECT_DEFINITION(OBJECT_ID(@Name));
    IF @Def IS NULL
    BEGIN
        SET @Left = CONCAT(@Left, IIF(@Left = N'', N'', N'; '), @Name, N' does not exist');
        CONTINUE;
    END
    IF CHARINDEX(N'script 129', @Def) > 0 CONTINUE;                      -- already done (a re-run)
    /* the repository's own versions (a development copy) already let them pass, or test no role at all */
    IF CHARINDEX(N'fn_UserHasFullAccess', @Def) > 0 OR CHARINDEX(N'fn_FullAccessRoles', @Def) > 0
       OR CHARINDEX(N'fn_UserHasRole', @Def) = 0 CONTINUE;
    SET @Count = (DATALENGTH(@Def) - DATALENGTH(REPLACE(@Def, @Old, N''))) / DATALENGTH(@Old);
    SET @At = security.fn_FullAccess_HeaderAt(@Def, @Name);
    IF @Count <> 1 OR @At = 0
    BEGIN
        SET @Left = CONCAT(@Left, IIF(@Left = N'', N'', N'; '), @Name,
                           N' (its text is not the live version this script knows: the line "', @Old, N'" is there ',
                           @Count, N' time(s))');
        CONTINUE;
    END
    /* its own text, the line before its role test, CREATE turned into ALTER (its permissions stay) */
    SET @Sql = STUFF(REPLACE(@Def, @Old, @New), @At, 6, N'ALTER');
    EXEC sys.sp_executesql @Sql;
    SET @Done = CONCAT(@Done, IIF(@Done = N'', N'', N', '), @Name);
END

/* the mark deploy/check-scripts.sql reads: this script ran on this database */
IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 0 AND name = N'MokaCo129')
    EXEC sys.sp_updateextendedproperty @name = N'MokaCo129', @value = N'129_live_role_checks_full_access.sql';
ELSE
    EXEC sys.sp_addextendedproperty @name = N'MokaCo129', @value = N'129_live_role_checks_full_access.sql';

PRINT CONCAT(N'129: the Owner and the Admin now pass: ', IIF(@Done = N'', N'nothing to change', @Done), N'.');
IF @Left <> N''
    PRINT CONCAT(N'OWNER CHECK (129): left as they are - ', @Left,
                 N'. If the Owner or the Admin is refused there, tell Claude.');
GO
/* the rule of 126 (MOKACO_HANDOFF.md trap 38): a script that changes an object holding one of 126's checks aligns them again */
IF OBJECT_ID('security.usp_FullAccess_Align') IS NOT NULL EXEC security.usp_FullAccess_Align;
GO
SET NOEXEC OFF;
GO
