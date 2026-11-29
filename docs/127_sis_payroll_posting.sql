/* ============================================================================
   127_sis_payroll_posting.sql - EACH APPROVED PAYROLL RUN IS POSTED TO THE SIS EXPENSES.

   The owner asked that, once a payroll run is approved, its total reaches the expenses of SIS (the company's
   invoicing and stock system, on the same server). SIS keeps its own database inside Docker and is reached only
   through its web API, so the HRMS posts there as a SIS user of its own. NOTHING IN SIS IS CHANGED BY THIS SCRIPT:
   it only adds, on the HRMS side, what the posting needs.

   1. THE LINK (Settings > SIS link, permission SIS_LINK_ADMIN)
        payroll.SIS_LINK          one row: on/off (OFF until an admin turns it on), the SIS address (blank = this
                                  server's default: the live SIS on production, the test SIS elsewhere), the SIS
                                  company (its id or code), the category (Salaries), the payment type (Bank), which
                                  day the expense is dated, a default SIS branch, and the SIS user's e-mail and
                                  password ENCRYPTED BY THE API (the same AES-256-GCM protection as the payment
                                  gateways' keys, script 119): this table holds no readable secret.
                                  Also the key of one of SIS's testing-site databases (the X-SIS-Database header;
                                  blank for production), and when SIS last REFUSED the saved SIS user's password: from
                                  then on nothing signs in to SIS with it (5 wrong passwords in a row lock the SIS
                                  account for 15 minutes) until the SIS user or the settings are saved again.
        payroll.SIS_BRANCH_MAP    HRMS branch -> SIS branch.

   2. WHAT IS POSTED
        payroll.usp_SisPosting_Costs   the run's employment cost per HRMS branch, in USD: earnings without tips and
                                       expense refunds, minus deductions without the employee's NSSF, income tax and
                                       advance repayments, plus the employer's cost (NSSF and end of service). LBP
                                       lines are converted at the run's frozen rate, line by line, to the cent.

   3. THE POSTING LOG (shown on the payroll run page)
        payroll.SIS_POSTING       one row per attempt: Pending -> Posted | Failed | Skipped, who, when, what SIS said
        payroll.SIS_POSTING_ROW   the expense rows of an attempt: SIS branch, amount, reference, the expense number
      A run is posted ONCE: a run with a Posted attempt refuses another (and a unique index says the same), and only
      one attempt of a run can be Pending at a time. The API also looks in SIS for the run's references before it
      sends anything (SIS has no "send once" key of its own). When the answer to the real import was lost, SIS may
      still be saving it: the attempt carries RetryAfterUtc, and no new attempt starts before then.
      The log goes with its run (ON DELETE CASCADE): a reset that deletes payroll runs is never stopped by it.
      The branch map has NO foreign key to hr.BRANCH: an unused branch that is mapped can still be deleted (the map's
      readers start from hr.BRANCH, and the next save of the map drops the leftover row).

   ONE PERMISSION, granted once - on the run that creates it - to the roles Owner and Admin:
     SIS_LINK_ADMIN   the SIS link's settings, and posting a run to SIS (the payroll run page also lets PAYROLL_APPROVE retry)

   The MARKER of this script for the deploy guard is payroll.usp_SisLink_SignInRefused, the last procedure it creates and
   one no earlier copy of the script had (those had payroll.usp_SisPosting_GetForRun last: a database with such a copy
   reads as missing 127, and applying it again brings it up to date).

   Idempotent. Apply: sqlcmd -C -I -b -d <database> -i docs/127_sis_payroll_posting.sql
   ============================================================================ */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('payroll.PAYROLL_RUN') IS NULL OR OBJECT_ID('payroll.PAYSLIP_LINE') IS NULL OR OBJECT_ID('payroll.fn_RunRate') IS NULL
   OR OBJECT_ID('hr.fn_EmployeeBranchOn') IS NULL OR OBJECT_ID('security.PERMISSION') IS NULL OR OBJECT_ID('security.ROLE_PERMISSION') IS NULL
BEGIN
    RAISERROR('127_sis_payroll_posting.sql: the payroll and branch history scripts are not in this database. Apply the earlier numbered scripts first. Nothing was applied.', 16, 1);
    SET NOEXEC ON;
END
GO

/* PRODUCTION HOLDS OBJECTS THE REPOSITORY NEVER HAD (trap 13, 24). An object that already carries one of this script's
   names must be this script's own - a table with this script's column, a procedure whose text says "script 127".
   Anything else stops the script here, naming it, with nothing applied. */
DECLARE @foreign NVARCHAR(MAX) = NULL;
DECLARE @own TABLE (Name NVARCHAR(128) NOT NULL, OwnColumn NVARCHAR(128) NULL);
INSERT INTO @own (Name, OwnColumn) VALUES
    (N'payroll.SIS_LINK', N'CompanyRef'), (N'payroll.SIS_BRANCH_MAP', N'SisBranchId'),
    (N'payroll.SIS_POSTING', N'ExpenseNumbers'), (N'payroll.SIS_POSTING_ROW', N'SisExpenseId'),
    (N'payroll.usp_SisLink_Get', NULL), (N'payroll.usp_SisLink_Save', NULL), (N'payroll.usp_SisLink_SaveCredentials', NULL),
    (N'payroll.usp_SisLink_DeleteCredentials', NULL), (N'payroll.usp_SisLink_SaveBranchMap', NULL),
    (N'payroll.usp_SisPosting_Costs', NULL), (N'payroll.usp_SisPosting_Start', NULL), (N'payroll.usp_SisPosting_Finish', NULL),
    (N'payroll.usp_SisPosting_GetForRun', NULL), (N'payroll.usp_SisLink_SignInRefused', NULL);

SELECT @foreign = STRING_AGG(o.Name, N', ')
FROM @own o
WHERE OBJECT_ID(o.Name) IS NOT NULL
  AND (   (o.OwnColumn IS NOT NULL AND COL_LENGTH(o.Name, o.OwnColumn) IS NULL)
       OR (o.OwnColumn IS NULL AND ISNULL(OBJECT_DEFINITION(OBJECT_ID(o.Name)), N'') NOT LIKE N'%script 127%'));

IF NULLIF(@foreign, N'') IS NOT NULL
BEGIN
    RAISERROR('127_sis_payroll_posting.sql: this database already has object(s) with a name this script uses, which it did not create: %s. Nothing was applied; the script must be renamed around them first.', 16, 1, @foreign);
    SET NOEXEC ON;
END
GO

/* ---------------------------------------------------------------- 1. the tables */
IF OBJECT_ID('payroll.SIS_LINK') IS NULL
BEGIN
    CREATE TABLE payroll.SIS_LINK
    (
        LinkId               TINYINT         NOT NULL CONSTRAINT PK_SIS_LINK PRIMARY KEY CONSTRAINT CK_SIS_LINK_One CHECK (LinkId = 1),
        [Enabled]            BIT             NOT NULL CONSTRAINT DF_SIS_LINK_Enabled DEFAULT 0,
        BaseUrl              NVARCHAR(200)   NULL,       -- NULL = this server's default address
        CompanyRef           NVARCHAR(100)   NULL,       -- the SIS company: its id, or its code
        CategoryName         NVARCHAR(100)   NOT NULL CONSTRAINT DF_SIS_LINK_Category DEFAULT N'Salaries',
        PaymentType          VARCHAR(10)     NOT NULL CONSTRAINT DF_SIS_LINK_Payment DEFAULT 'Bank',
        DateRule             VARCHAR(10)     NOT NULL CONSTRAINT DF_SIS_LINK_DateRule DEFAULT 'PeriodEnd',
        DefaultSisBranchId   INT             NULL,       -- for HRMS branches with no SIS branch, and employees with no branch
        DefaultSisBranchName NVARCHAR(200)   NULL,       -- its name in SIS when it was chosen (for the page)
        CredentialsCipher    VARBINARY(4000) NULL,       -- the SIS user's e-mail and password, encrypted by the API
        CredentialsByUserId  INT             NULL,
        CredentialsAtUtc     DATETIME2       NULL,
        ModifiedByUserId     INT             NULL,
        ModifiedAtUtc        DATETIME2       NOT NULL CONSTRAINT DF_SIS_LINK_Modified DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_SIS_LINK_Payment CHECK (PaymentType IN ('Bank', 'Cash')),
        CONSTRAINT CK_SIS_LINK_DateRule CHECK (DateRule IN ('PeriodEnd', 'SendDay'))
    );
    PRINT 'payroll.SIS_LINK created';
END
GO

IF NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1)
BEGIN
    INSERT INTO payroll.SIS_LINK (LinkId) VALUES (1);        -- off, with the defaults
    PRINT 'payroll.SIS_LINK: the link is off until an admin turns it on';
END
GO

IF OBJECT_ID('payroll.SIS_BRANCH_MAP') IS NULL
BEGIN
    CREATE TABLE payroll.SIS_BRANCH_MAP
    (
        BranchId         INT           NOT NULL CONSTRAINT PK_SIS_BRANCH_MAP PRIMARY KEY,   -- hr.BRANCH, without a foreign key (see the header)
        SisBranchId      INT           NOT NULL,
        SisBranchName    NVARCHAR(200) NULL,         -- its name in SIS when it was chosen (for the page)
        ModifiedByUserId INT           NULL,
        ModifiedAtUtc    DATETIME2     NOT NULL CONSTRAINT DF_SIS_BRANCH_MAP_Modified DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_SIS_BRANCH_MAP_Sis CHECK (SisBranchId > 0)
    );
    PRINT 'payroll.SIS_BRANCH_MAP created';
END
GO

/* An earlier copy of this script gave the map a foreign key, which made deleting a mapped branch refuse with "it is used
   by 1 sis branch map". */
IF OBJECT_ID('payroll.FK_SIS_BRANCH_MAP_Branch', 'F') IS NOT NULL
BEGIN
    ALTER TABLE payroll.SIS_BRANCH_MAP DROP CONSTRAINT FK_SIS_BRANCH_MAP_Branch;
    PRINT 'payroll.SIS_BRANCH_MAP: its foreign key to hr.BRANCH removed';
END
GO

IF OBJECT_ID('payroll.SIS_POSTING') IS NULL
BEGIN
    CREATE TABLE payroll.SIS_POSTING
    (
        SisPostingId   INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SIS_POSTING PRIMARY KEY,
        PayrollRunId   INT            NOT NULL CONSTRAINT FK_SIS_POSTING_Run REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE,
        Attempt        INT            NOT NULL,
        [Status]       VARCHAR(10)    NOT NULL CONSTRAINT DF_SIS_POSTING_Status DEFAULT 'Pending',
        [Trigger]      VARCHAR(10)    NOT NULL,      -- Approve (right after the run was approved) | Manual (Post / Retry)
        BaseUrl        NVARCHAR(200)  NULL,          -- where it was sent
        CompanyRef     NVARCHAR(100)  NULL,
        ExpenseDate    DATE           NULL,
        TotalUsd       DECIMAL(18,2)  NULL,          -- what was sent (the rows above 0)
        ExpenseNumbers NVARCHAR(1000) NULL,          -- what SIS numbered them: EXP-2026-00012, ...
        [Message]      NVARCHAR(2000) NULL,          -- what happened, in a sentence; SIS's own words when it refused. Never a secret.
        UserId         INT            NULL,
        StartedAtUtc   DATETIME2      NOT NULL CONSTRAINT DF_SIS_POSTING_Started DEFAULT SYSUTCDATETIME(),
        FinishedAtUtc  DATETIME2      NULL,
        RetryAfterUtc  DATETIME2      NULL,          -- the real import's answer was lost: no new attempt before this
        CONSTRAINT UQ_SIS_POSTING_Attempt UNIQUE (PayrollRunId, Attempt),
        CONSTRAINT CK_SIS_POSTING_Status CHECK ([Status] IN ('Pending', 'Posted', 'Failed', 'Skipped')),
        CONSTRAINT CK_SIS_POSTING_Trigger CHECK ([Trigger] IN ('Approve', 'Manual'))
    );
    -- A run is posted once, and is sent by one attempt at a time: the database says so too, not only the procedures.
    CREATE UNIQUE NONCLUSTERED INDEX UX_SIS_POSTING_Posted ON payroll.SIS_POSTING (PayrollRunId) WHERE [Status] = 'Posted';
    CREATE UNIQUE NONCLUSTERED INDEX UX_SIS_POSTING_Pending ON payroll.SIS_POSTING (PayrollRunId) WHERE [Status] = 'Pending';
    PRINT 'payroll.SIS_POSTING created';
END
GO

IF OBJECT_ID('payroll.SIS_POSTING_ROW') IS NULL
BEGIN
    CREATE TABLE payroll.SIS_POSTING_ROW
    (
        SisPostingId  INT            NOT NULL CONSTRAINT FK_SIS_POSTING_ROW_Posting REFERENCES payroll.SIS_POSTING (SisPostingId) ON DELETE CASCADE,
        RowNo         INT            NOT NULL,
        SisBranchId   INT            NULL,
        SisBranchName NVARCHAR(200)  NULL,
        HrmsBranches  NVARCHAR(1000) NULL,           -- the HRMS branches it adds up
        EmployeeCount INT            NULL,
        Amount        DECIMAL(18,2)  NOT NULL,       -- USD
        Reference     VARCHAR(100)   NULL,           -- HRMS-RUN-<run>-<yyyyMM>-<SIS branch>: how the run is found in SIS again
        [Description] NVARCHAR(300)  NULL,
        Sent          BIT            NOT NULL CONSTRAINT DF_SIS_POSTING_ROW_Sent DEFAULT 1,   -- 0: not sent (0 or less)
        Note          NVARCHAR(400)  NULL,
        ExpenseNumber NVARCHAR(40)   NULL,
        SisExpenseId  INT            NULL,
        CONSTRAINT PK_SIS_POSTING_ROW PRIMARY KEY (SisPostingId, RowNo)
    );
    PRINT 'payroll.SIS_POSTING_ROW created';
END
GO

/* What an earlier copy of this script lacked: the testing site's database key, the refused password, the wait after a
   lost answer, and the log going with its run. */
IF COL_LENGTH('payroll.SIS_LINK', 'DatabaseKey') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_LINK ADD DatabaseKey VARCHAR(20) NULL;            -- X-SIS-Database: one of SIS's testing-site databases
    PRINT 'payroll.SIS_LINK.DatabaseKey added';
END
GO

IF COL_LENGTH('payroll.SIS_LINK', 'SignInRefusedAtUtc') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_LINK ADD SignInRefusedAtUtc DATETIME2 NULL;       -- SIS refused the saved password: no sign-in until saved again
    PRINT 'payroll.SIS_LINK.SignInRefusedAtUtc added';
END
GO

IF COL_LENGTH('payroll.SIS_POSTING', 'RetryAfterUtc') IS NULL
BEGIN
    ALTER TABLE payroll.SIS_POSTING ADD RetryAfterUtc DATETIME2 NULL;
    PRINT 'payroll.SIS_POSTING.RetryAfterUtc added';
END
GO

IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_SIS_POSTING_Run' AND parent_object_id = OBJECT_ID('payroll.SIS_POSTING')
                                            AND delete_referential_action_desc <> 'CASCADE')
BEGIN
    ALTER TABLE payroll.SIS_POSTING DROP CONSTRAINT FK_SIS_POSTING_Run;
    ALTER TABLE payroll.SIS_POSTING ADD CONSTRAINT FK_SIS_POSTING_Run FOREIGN KEY (PayrollRunId)
        REFERENCES payroll.PAYROLL_RUN (PayrollRunId) ON DELETE CASCADE;
    PRINT 'payroll.SIS_POSTING: deleting a payroll run deletes its posting log';
END
GO

IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_SIS_POSTING_ROW_Posting' AND parent_object_id = OBJECT_ID('payroll.SIS_POSTING_ROW')
                                            AND delete_referential_action_desc <> 'CASCADE')
BEGIN
    ALTER TABLE payroll.SIS_POSTING_ROW DROP CONSTRAINT FK_SIS_POSTING_ROW_Posting;
    ALTER TABLE payroll.SIS_POSTING_ROW ADD CONSTRAINT FK_SIS_POSTING_ROW_Posting FOREIGN KEY (SisPostingId)
        REFERENCES payroll.SIS_POSTING (SisPostingId) ON DELETE CASCADE;
    PRINT 'payroll.SIS_POSTING_ROW: deleting an attempt deletes its rows';
END
GO

/* ---------------------------------------------------------------- 2. the permission, granted once */
IF NOT EXISTS (SELECT 1 FROM security.PERMISSION WHERE Code = 'SIS_LINK_ADMIN')
BEGIN
    INSERT INTO security.PERMISSION (Code, Name, Module)
    VALUES ('SIS_LINK_ADMIN', N'SIS link: its settings, and posting approved payroll to the SIS expenses (admin)', 'Payroll');

    INSERT INTO security.ROLE_PERMISSION (RoleId, PermissionId)
    SELECT r.RoleId, p.PermissionId
    FROM security.[ROLE] r
    JOIN security.PERMISSION p ON p.Code = 'SIS_LINK_ADMIN'
    WHERE r.Name IN (N'Owner', N'Admin')
      AND NOT EXISTS (SELECT 1 FROM security.ROLE_PERMISSION x WHERE x.RoleId = r.RoleId AND x.PermissionId = p.PermissionId);
    PRINT CONCAT('permission SIS_LINK_ADMIN created, granted to ', @@ROWCOUNT, ' role(s) (Owner, Admin)');
END
ELSE PRINT 'permission SIS_LINK_ADMIN already there (its role grants are left as they are)';
GO

/* ---------------------------------------------------------------- 3. the link */
/* Two result sets: the link (one row), then every HRMS branch with the SIS branch it is posted to (NULL = none). The
   cipher is returned for the API to open; nothing else can read it. */
CREATE OR ALTER PROCEDURE payroll.usp_SisLink_Get
    @Part VARCHAR(10) = NULL        -- 'link' | 'branches': one result set only, for a SQL caller
AS BEGIN /* script 127 */
    SET NOCOUNT ON;
    IF ISNULL(@Part, 'link') = 'link'
    SELECT l.[Enabled], l.BaseUrl, l.CompanyRef, l.CategoryName, l.PaymentType, l.DateRule,
           l.DefaultSisBranchId, l.DefaultSisBranchName, l.CredentialsCipher,
           l.CredentialsAtUtc, cu.Username AS CredentialsBy, l.ModifiedAtUtc, mu.Username AS ModifiedBy,
           l.DatabaseKey, l.SignInRefusedAtUtc
    FROM payroll.SIS_LINK l
    LEFT JOIN security.[USER] cu ON cu.UserId = l.CredentialsByUserId
    LEFT JOIN security.[USER] mu ON mu.UserId = l.ModifiedByUserId
    WHERE l.LinkId = 1;

    IF ISNULL(@Part, 'branches') = 'branches'
    SELECT b.BranchId, b.Name AS BranchName, CAST(ISNULL(b.IsActive, 1) AS BIT) AS BranchIsActive,
           m.SisBranchId, m.SisBranchName
    FROM hr.BRANCH b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
    ORDER BY CASE WHEN ISNULL(b.IsActive, 1) = 1 THEN 0 ELSE 1 END, b.Name, b.BranchId;
END;
GO

/* Everything but the SIS user (which has its own procedures). Turning the link ON needs the company and a saved SIS
   user: an "on" link that cannot sign in would only fail every approval. Saving lifts a refused password's block (the
   address, the company or the database key may have been what was wrong). */
CREATE OR ALTER PROCEDURE payroll.usp_SisLink_Save
    @Enabled              BIT,
    @BaseUrl              NVARCHAR(200) = NULL,
    @CompanyRef           NVARCHAR(100) = NULL,
    @CategoryName         NVARCHAR(100) = NULL,
    @PaymentType          VARCHAR(10)   = NULL,
    @DateRule             VARCHAR(10)   = NULL,
    @DefaultSisBranchId   INT           = NULL,
    @DefaultSisBranchName NVARCHAR(200) = NULL,
    @UserId               INT           = NULL,
    @DatabaseKey          VARCHAR(20)   = NULL      -- one of SIS's testing-site databases; NULL = none (production)
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @BaseUrl = NULLIF(LTRIM(RTRIM(@BaseUrl)), N'');
    SET @CompanyRef = NULLIF(LTRIM(RTRIM(@CompanyRef)), N'');
    SET @CategoryName = NULLIF(LTRIM(RTRIM(@CategoryName)), N'');
    SET @PaymentType = ISNULL(NULLIF(LTRIM(RTRIM(@PaymentType)), ''), 'Bank');
    SET @DateRule = ISNULL(NULLIF(LTRIM(RTRIM(@DateRule)), ''), 'PeriodEnd');
    SET @DefaultSisBranchName = NULLIF(LTRIM(RTRIM(@DefaultSisBranchName)), N'');
    IF @DefaultSisBranchId IS NULL SET @DefaultSisBranchName = NULL;
    SET @DatabaseKey = NULLIF(LOWER(LTRIM(RTRIM(@DatabaseKey))), '');

    IF @DatabaseKey IS NOT NULL AND (@DatabaseKey COLLATE Latin1_General_BIN2 LIKE '%[^a-z0-9-]%' OR LEFT(@DatabaseKey, 1) = '-')
    BEGIN RAISERROR('The SIS database key is a short name of letters, digits and hyphens, as SIS''s testing site gives it.', 16, 1); RETURN; END

    IF @CategoryName IS NULL
    BEGIN RAISERROR('Enter the SIS expense category (for example Salaries).', 16, 1); RETURN; END
    IF @PaymentType NOT IN ('Bank', 'Cash')
    BEGIN RAISERROR('The payment type is Bank or Cash.', 16, 1); RETURN; END
    IF @DateRule NOT IN ('PeriodEnd', 'SendDay')
    BEGIN RAISERROR('Choose which day the expense is dated: the last day of the payroll month, or the day it is sent.', 16, 1); RETURN; END
    IF @DefaultSisBranchId IS NOT NULL AND @DefaultSisBranchId <= 0
    BEGIN RAISERROR('The default SIS branch is not a SIS branch.', 16, 1); RETURN; END
    IF @Enabled = 1 AND @CompanyRef IS NULL
    BEGIN RAISERROR('Enter the SIS company before turning the link on.', 16, 1); RETURN; END
    IF @Enabled = 1 AND NOT EXISTS (SELECT 1 FROM payroll.SIS_LINK WHERE LinkId = 1 AND CredentialsCipher IS NOT NULL)
    BEGIN RAISERROR('Save the SIS user''s e-mail and password before turning the link on.', 16, 1); RETURN; END

    UPDATE payroll.SIS_LINK
    SET [Enabled] = @Enabled, BaseUrl = @BaseUrl, CompanyRef = @CompanyRef, CategoryName = @CategoryName,
        PaymentType = @PaymentType, DateRule = @DateRule,
        DefaultSisBranchId = @DefaultSisBranchId, DefaultSisBranchName = @DefaultSisBranchName,
        DatabaseKey = @DatabaseKey, SignInRefusedAtUtc = NULL,
        ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
    WHERE LinkId = 1;
END;
GO

CREATE OR ALTER PROCEDURE payroll.usp_SisLink_SaveCredentials
    @CredentialsCipher VARBINARY(4000), @UserId INT = NULL
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @CredentialsCipher IS NULL OR DATALENGTH(@CredentialsCipher) < 30
    BEGIN RAISERROR('The SIS user''s e-mail and password are required.', 16, 1); RETURN; END

    UPDATE payroll.SIS_LINK
    SET CredentialsCipher = @CredentialsCipher, CredentialsByUserId = @UserId, CredentialsAtUtc = SYSUTCDATETIME(),
        SignInRefusedAtUtc = NULL                     -- a new password: SIS may be asked again
    WHERE LinkId = 1;
END;
GO

/* Removing the SIS user also turns the link off: nothing could sign in to SIS any more. */
CREATE OR ALTER PROCEDURE payroll.usp_SisLink_DeleteCredentials
    @UserId INT = NULL
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    UPDATE payroll.SIS_LINK
    SET CredentialsCipher = NULL, CredentialsByUserId = @UserId, CredentialsAtUtc = SYSUTCDATETIME(), SignInRefusedAtUtc = NULL,
        [Enabled] = 0, ModifiedByUserId = CASE WHEN [Enabled] = 1 THEN @UserId ELSE ModifiedByUserId END,
        ModifiedAtUtc = CASE WHEN [Enabled] = 1 THEN SYSUTCDATETIME() ELSE ModifiedAtUtc END
    WHERE LinkId = 1;
END;
GO

/* The whole map at once: [{ "branchId": 1, "sisBranchId": 3, "sisBranchName": "Hamra" }, ...]. A branch left out, or
   given no SIS branch, is not mapped (its staff go to the default SIS branch, if there is one). */
CREATE OR ALTER PROCEDURE payroll.usp_SisLink_SaveBranchMap
    @MapJson NVARCHAR(MAX), @UserId INT = NULL
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @MapJson IS NULL OR ISJSON(@MapJson) = 0
    BEGIN RAISERROR('The branch map could not be read.', 16, 1); RETURN; END

    DECLARE @map TABLE (BranchId INT NOT NULL PRIMARY KEY, SisBranchId INT NOT NULL, SisBranchName NVARCHAR(200) NULL);
    DECLARE @bad NVARCHAR(400);

    BEGIN TRY
        INSERT INTO @map (BranchId, SisBranchId, SisBranchName)
        SELECT j.branchId, j.sisBranchId, NULLIF(LTRIM(RTRIM(j.sisBranchName)), N'')
        FROM OPENJSON(@MapJson) WITH (branchId INT '$.branchId', sisBranchId INT '$.sisBranchId', sisBranchName NVARCHAR(200) '$.sisBranchName') j
        WHERE j.sisBranchId IS NOT NULL AND j.branchId IS NOT NULL;
    END TRY
    BEGIN CATCH
        RAISERROR('Each HRMS branch can be given one SIS branch only.', 16, 1); RETURN;
    END CATCH

    SELECT @bad = STRING_AGG(CAST(m.BranchId AS NVARCHAR(20)), N', ') FROM @map m
    WHERE NOT EXISTS (SELECT 1 FROM hr.BRANCH b WHERE b.BranchId = m.BranchId);
    IF @bad IS NOT NULL
    BEGIN RAISERROR('These HRMS branches do not exist: %s. Reload the page.', 16, 1, @bad); RETURN; END
    IF EXISTS (SELECT 1 FROM @map WHERE SisBranchId <= 0)
    BEGIN RAISERROR('A SIS branch in the map is not a SIS branch. Load the SIS branches again.', 16, 1); RETURN; END

    BEGIN TRAN;
    DELETE m FROM payroll.SIS_BRANCH_MAP m WHERE NOT EXISTS (SELECT 1 FROM @map x WHERE x.BranchId = m.BranchId);
    UPDATE m SET SisBranchId = x.SisBranchId, SisBranchName = x.SisBranchName, ModifiedByUserId = @UserId, ModifiedAtUtc = SYSUTCDATETIME()
    FROM payroll.SIS_BRANCH_MAP m JOIN @map x ON x.BranchId = m.BranchId
    WHERE m.SisBranchId <> x.SisBranchId OR ISNULL(m.SisBranchName, N'') <> ISNULL(x.SisBranchName, N'');
    INSERT INTO payroll.SIS_BRANCH_MAP (BranchId, SisBranchId, SisBranchName, ModifiedByUserId)
    SELECT x.BranchId, x.SisBranchId, x.SisBranchName, @UserId FROM @map x
    WHERE NOT EXISTS (SELECT 1 FROM payroll.SIS_BRANCH_MAP m WHERE m.BranchId = x.BranchId);
    COMMIT;
END;
GO

/* ---------------------------------------------------------------- 4. what a run costs, per HRMS branch */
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
   Every line is converted at the run's frozen rate and rounded to the cent BEFORE it is added, like payroll.fn_ToPrimary,
   so the rows add up to the total shown, cent for cent. A pure read: any status, nothing refused. */
CREATE OR ALTER PROCEDURE payroll.usp_SisPosting_Costs
    @PayrollRunId INT,
    @Part VARCHAR(10) = NULL        -- 'run' | 'branches': one result set only, for a SQL caller (INSERT ... EXEC reads one shape)
AS BEGIN /* script 127 */
    SET NOCOUNT ON;
    DECLARE @End DATE = (SELECT PeriodEnd FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId);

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
               ROUND(l.Amount * CAST(payroll.fn_RunRate(@PayrollRunId, l.CurrencyCode, 'USD') AS DECIMAL(19,12)), 2) AS Usd
        FROM payroll.PAYSLIP ps
        JOIN payroll.PAYSLIP_LINE l ON l.PayslipId = ps.PayslipId
        WHERE ps.PayrollRunId = @PayrollRunId
    ), sums AS (
        SELECT x.BranchId, COUNT(DISTINCT x.EmployeeId) AS EmployeeCount,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType NOT IN ('Tip', 'Expense') THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS EarningsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType NOT IN ('Statutory', 'Advance') THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS DeductionsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'EmployerCost' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS EmployerCostUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType = 'Tip' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS TipsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Earning' AND x.SourceType = 'Expense' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS RefundsUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType = 'Statutory' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS WithheldUsd,
               CAST(ISNULL(SUM(CASE WHEN x.Category = 'Deduction' AND x.SourceType = 'Advance' THEN x.Usd ELSE 0 END), 0) AS DECIMAL(18,2)) AS AdvancesUsd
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

/* ---------------------------------------------------------------- 5. the posting log */
/* Claims a run for one attempt: refused for a run that is not approved, that is already posted, that another attempt
   is sending right now, or whose last attempt lost SIS's answer to the real import less than a few minutes ago (SIS may
   still be saving it, and a search would not see it yet). An attempt left Pending for longer than @StaleMinutes (the
   API stopped half-way) is closed as Failed first - the next attempt looks in SIS before it sends anything. Returns the
   new attempt (Pending). */
CREATE OR ALTER PROCEDURE payroll.usp_SisPosting_Start
    @PayrollRunId INT,
    @Trigger      VARCHAR(10),
    @UserId       INT           = NULL,
    @BaseUrl      NVARCHAR(200) = NULL,
    @CompanyRef   NVARCHAR(100) = NULL,
    @StaleMinutes INT           = 15,
    @SisPostingId INT           = NULL OUTPUT,
    @Attempt      INT           = NULL OUTPUT,
    @Quiet        BIT           = 0     -- 1: no result set (a SQL caller reads the OUTPUT parameters)
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Status VARCHAR(12), @Numbers NVARCHAR(1000), @Id INT, @Wait INT;
    SELECT @SisPostingId = NULL, @Attempt = NULL;

    IF @Trigger NOT IN ('Approve', 'Manual')
    BEGIN RAISERROR('The posting must say what started it (Approve or Manual).', 16, 1); RETURN; END

    SELECT @Status = [Status] FROM payroll.PAYROLL_RUN WHERE PayrollRunId = @PayrollRunId;
    IF @Status IS NULL
    BEGIN RAISERROR('This payroll run does not exist.', 16, 1); RETURN; END
    IF @Status <> 'Approved'
    BEGIN RAISERROR('Only an approved payroll run is posted to SIS. This run is %s.', 16, 1, @Status); RETURN; END

    -- Inside a caller's transaction (the SQL tests) a refusal undoes only this procedure's work: a savepoint.
    DECLARE @Outer INT = @@TRANCOUNT;
    IF @Outer = 0 BEGIN TRAN; ELSE SAVE TRAN SisPostingStart;
    -- every attempt of this run is locked for the check, so two clicks cannot both start one
    SELECT @Numbers = MAX(CASE WHEN [Status] = 'Posted' THEN ISNULL(ExpenseNumbers, N'') END)
    FROM payroll.SIS_POSTING WITH (UPDLOCK, HOLDLOCK)
    WHERE PayrollRunId = @PayrollRunId;

    IF @Numbers IS NOT NULL
    BEGIN
        IF @Outer = 0 ROLLBACK; ELSE ROLLBACK TRAN SisPostingStart;
        SET @Numbers = ISNULL(NULLIF(@Numbers, N''), N'see the log');
        RAISERROR('This run is already posted to SIS (%s). A run is posted once.', 16, 1, @Numbers);
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM payroll.SIS_POSTING WHERE PayrollRunId = @PayrollRunId AND [Status] = 'Pending'
                                                   AND StartedAtUtc > DATEADD(MINUTE, -@StaleMinutes, SYSUTCDATETIME()))
    BEGIN
        IF @Outer = 0 ROLLBACK; ELSE ROLLBACK TRAN SisPostingStart;
        RAISERROR('This run is being sent to SIS right now. Wait a moment and look again.', 16, 1);
        RETURN;
    END

    SELECT @Wait = MAX(CEILING(DATEDIFF(SECOND, SYSUTCDATETIME(), RetryAfterUtc) / 60.0))
    FROM payroll.SIS_POSTING
    WHERE PayrollRunId = @PayrollRunId AND RetryAfterUtc > SYSUTCDATETIME();
    IF @Wait IS NOT NULL
    BEGIN
        IF @Outer = 0 ROLLBACK; ELSE ROLLBACK TRAN SisPostingStart;
        IF @Wait < 1 SET @Wait = 1;
        RAISERROR('SIS may still be saving the last attempt. Retry in %d min: it looks in SIS first, so nothing is posted twice.', 16, 1, @Wait);
        RETURN;
    END

    UPDATE payroll.SIS_POSTING
    SET [Status] = 'Failed', FinishedAtUtc = SYSUTCDATETIME(),
        [Message] = N'This attempt stopped before SIS answered. The next attempt looks in SIS first, so nothing is posted twice.'
    WHERE PayrollRunId = @PayrollRunId AND [Status] = 'Pending';

    SET @Attempt = ISNULL((SELECT MAX(Attempt) FROM payroll.SIS_POSTING WHERE PayrollRunId = @PayrollRunId), 0) + 1;
    INSERT INTO payroll.SIS_POSTING (PayrollRunId, Attempt, [Status], [Trigger], BaseUrl, CompanyRef, UserId)
    VALUES (@PayrollRunId, @Attempt, 'Pending', @Trigger, NULLIF(LTRIM(RTRIM(@BaseUrl)), N''), NULLIF(LTRIM(RTRIM(@CompanyRef)), N''), @UserId);
    SET @Id = SCOPE_IDENTITY();
    IF @Outer = 0 COMMIT;

    SET @SisPostingId = @Id;
    IF @Quiet = 0
        SELECT @Id AS SisPostingId, @PayrollRunId AS PayrollRunId, @Attempt AS Attempt;
END;
GO

/* Closes a Pending attempt as Posted, Failed or Skipped, with the rows it sent (or would have sent):
   @RowsJson = [{ "rowNo": 1, "sisBranchId": 3, "sisBranchName": "Hamra", "hrmsBranches": "Hamra", "employeeCount": 12,
                  "amount": 1234.50, "reference": "HRMS-RUN-7-202611-3", "description": "...", "sent": true, "note": null,
                  "expenseNumber": "EXP-2026-00012", "sisExpenseId": 41 }, ...] */
CREATE OR ALTER PROCEDURE payroll.usp_SisPosting_Finish
    @SisPostingId   INT,
    @Status         VARCHAR(10),
    @Message        NVARCHAR(2000) = NULL,
    @ExpenseDate    DATE           = NULL,
    @TotalUsd       DECIMAL(18,2)  = NULL,
    @ExpenseNumbers NVARCHAR(1000) = NULL,
    @RowsJson       NVARCHAR(MAX)  = NULL,
    @RetryAfterSeconds INT         = NULL      -- the real import's answer was lost: no new attempt for this long
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Status NOT IN ('Posted', 'Failed', 'Skipped')
    BEGIN RAISERROR('A posting ends as Posted, Failed or Skipped.', 16, 1); RETURN; END
    IF @RowsJson IS NOT NULL AND ISJSON(@RowsJson) = 0
    BEGIN RAISERROR('The rows of the posting could not be read.', 16, 1); RETURN; END

    DECLARE @Outer INT = @@TRANCOUNT;
    IF @Outer = 0 BEGIN TRAN; ELSE SAVE TRAN SisPostingFinish;
    IF NOT EXISTS (SELECT 1 FROM payroll.SIS_POSTING WITH (UPDLOCK, HOLDLOCK) WHERE SisPostingId = @SisPostingId AND [Status] = 'Pending')
    BEGIN
        IF @Outer = 0 ROLLBACK; ELSE ROLLBACK TRAN SisPostingFinish;
        RAISERROR('This posting attempt is already finished.', 16, 1);
        RETURN;
    END

    UPDATE payroll.SIS_POSTING
    SET [Status] = @Status, [Message] = LEFT(@Message, 2000), ExpenseDate = @ExpenseDate, TotalUsd = @TotalUsd,
        ExpenseNumbers = LEFT(NULLIF(LTRIM(RTRIM(@ExpenseNumbers)), N''), 1000), FinishedAtUtc = SYSUTCDATETIME(),
        RetryAfterUtc = CASE WHEN @Status = 'Failed' AND @RetryAfterSeconds > 0
                             THEN DATEADD(SECOND, @RetryAfterSeconds, SYSUTCDATETIME()) END
    WHERE SisPostingId = @SisPostingId;

    IF @RowsJson IS NOT NULL
    BEGIN
        DELETE FROM payroll.SIS_POSTING_ROW WHERE SisPostingId = @SisPostingId;
        INSERT INTO payroll.SIS_POSTING_ROW (SisPostingId, RowNo, SisBranchId, SisBranchName, HrmsBranches, EmployeeCount, Amount,
                                             Reference, [Description], Sent, Note, ExpenseNumber, SisExpenseId)
        SELECT @SisPostingId, ISNULL(j.rowNo, ROW_NUMBER() OVER (ORDER BY (SELECT NULL))), j.sisBranchId, LEFT(j.sisBranchName, 200),
               LEFT(j.hrmsBranches, 1000), j.employeeCount, ISNULL(j.amount, 0), LEFT(j.reference, 100), LEFT(j.[description], 300),
               ISNULL(j.sent, 1), LEFT(j.note, 400), LEFT(j.expenseNumber, 40), j.sisExpenseId
        FROM OPENJSON(@RowsJson) WITH (
            rowNo INT '$.rowNo', sisBranchId INT '$.sisBranchId', sisBranchName NVARCHAR(400) '$.sisBranchName',
            hrmsBranches NVARCHAR(2000) '$.hrmsBranches', employeeCount INT '$.employeeCount', amount DECIMAL(18,2) '$.amount',
            reference NVARCHAR(200) '$.reference', [description] NVARCHAR(600) '$.description', sent BIT '$.sent',
            note NVARCHAR(800) '$.note', expenseNumber NVARCHAR(80) '$.expenseNumber', sisExpenseId INT '$.sisExpenseId') j;
    END
    IF @Outer = 0 COMMIT;
END;
GO

/* A run's attempts, newest first, then their rows. The run page's "SIS" card reads this. */
CREATE OR ALTER PROCEDURE payroll.usp_SisPosting_GetForRun
    @PayrollRunId INT,
    @Part VARCHAR(10) = NULL        -- 'attempts' | 'rows': one result set only, for a SQL caller
AS BEGIN /* script 127 */
    SET NOCOUNT ON;
    IF ISNULL(@Part, 'attempts') = 'attempts'
    SELECT p.SisPostingId, p.PayrollRunId, p.Attempt, p.[Status], p.[Trigger], p.BaseUrl, p.CompanyRef, p.ExpenseDate, p.TotalUsd,
           p.ExpenseNumbers, p.[Message], p.UserId, u.Username AS UserName, p.StartedAtUtc, p.FinishedAtUtc, p.RetryAfterUtc
    FROM payroll.SIS_POSTING p
    LEFT JOIN security.[USER] u ON u.UserId = p.UserId
    WHERE p.PayrollRunId = @PayrollRunId
    ORDER BY p.Attempt DESC;

    IF ISNULL(@Part, 'rows') = 'rows'
    SELECT r.SisPostingId, r.RowNo, r.SisBranchId, r.SisBranchName, r.HrmsBranches, r.EmployeeCount, r.Amount, r.Reference,
           r.[Description], r.Sent, r.Note, r.ExpenseNumber, r.SisExpenseId
    FROM payroll.SIS_POSTING_ROW r
    JOIN payroll.SIS_POSTING p ON p.SisPostingId = r.SisPostingId
    WHERE p.PayrollRunId = @PayrollRunId
    ORDER BY p.Attempt DESC, r.RowNo;
END;
GO

/* ---------------------------------------------------------------- 6. a refused password (the MARKER: the last procedure) */
/* SIS answered 401 to the sign-in with the saved SIS user: a wrong e-mail or password. Nothing signs in to SIS with it
   again until the SIS user or the link's settings are saved again (each of those procedures clears the mark): 5 wrong
   passwords in a row lock the SIS account for 15 minutes, and a retry would only count towards that. Marked only while
   the link is still as it was read before that sign-in (the same encrypted SIS user, the same settings): a SIS user saved
   in between is a new one. @Marked = 1 when the mark was set. */
CREATE OR ALTER PROCEDURE payroll.usp_SisLink_SignInRefused
    @CredentialsCipher VARBINARY(4000),
    @ModifiedAtUtc     DATETIME2,
    @Marked            BIT = NULL OUTPUT
AS BEGIN /* script 127 */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    UPDATE payroll.SIS_LINK
    SET SignInRefusedAtUtc = SYSUTCDATETIME()
    WHERE LinkId = 1 AND CredentialsCipher = @CredentialsCipher AND ModifiedAtUtc = @ModifiedAtUtc
      AND SignInRefusedAtUtc IS NULL;
    SET @Marked = IIF(@@ROWCOUNT = 1, 1, 0);
END;
GO

PRINT '127_sis_payroll_posting.sql applied: the SIS link (off), the branch map, the posting log, permission SIS_LINK_ADMIN.';
GO
