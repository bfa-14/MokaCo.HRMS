/* ============================================================================
   hrms-live-setup.sql - the live set-up of the HRMS, for the ERP merge (docs/HRMS_FOR_ERP_PLAN.md).
   READ ONLY: every statement is a SELECT, most of them behind an IF that only looks whether a table
   exists. It writes nothing, makes no temporary table and runs no procedure.

   What comes out: the settings, the roles and their permissions, the leave types and their tiers,
   the approval tiers, the NSSF and tax tables, the payroll component types, the request types with
   their approval chains, the public holidays and the SIS link's branch matching.
   What stays out:
     - no password, key, token, secret or encrypted value: a setting whose name says secret, key,
       token, password or cipher prints "(secret: filled)" or "(empty)";
     - no address or contact: a setting about e-mail, phone, host, user, URL or address, and any text
       value with an @, a web address, an IP-like address or 6 digits in a row, prints
       "(contact or address: filled)"; a text value longer than 80 characters prints its length only;
     - no person: approvers who are a named person appear as a user id, never a name; users per role
       are counts. No employee, salary, payslip, booking or guest row is read.
   It does print company policy figures: approval tier salary bands, NSSF rates and ceilings, tax
   brackets, leave days. Read the output once before you pass it on.

   Run it ON THE VM (deploy/erp/README.md has the full command), WITHOUT -b, so a section that fails does
   not stop the others:
     /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS -W -s "|" \
         -i hrms-live-setup.sql -o hrms-live-setup.txt
   sqlcmd asks for the password (no -P: never put it on the command line, in a file or in a chat).
   A section whose table is missing prints "not in this database: ..."; a section that names a column
   this database does not have fails alone with "Invalid column name" (that is an answer too: most of
   these tables were described from the code, not from production).

   It reads without taking locks (READ UNCOMMITTED), so it never waits for, or blocks, the application.
   Tested on the repository's stand-in database only (SQL Server 2022 on Linux), never on production.

   Sections:
     S1 settings (values masked as above)      S7  NSSF rates
     S2 roles, users per role                  S8  income tax brackets
     S3 permissions                            S9  payroll component types
     S4 permissions of each role               S10 request types, decision types, onboarding tasks
     S5 leave types and their tiers            S11 approval chains (every version, every step)
     S6 approval tiers                         S12 public holidays
                                               S13 the SIS link: settings and branch matching
   ============================================================================ */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
GO

SELECT 'S0 run' AS section, DB_NAME() AS database_name, CONVERT(VARCHAR(19), SYSUTCDATETIME(), 120) AS read_at_utc,
       CONVERT(VARCHAR(128), SERVERPROPERTY('ProductVersion')) AS sql_version;
GO

/* ---- S1 settings ------------------------------------------------------------------------------- */
IF OBJECT_ID(N'core.SETTING', N'U') IS NOT NULL
    SELECT 'S1 settings' AS section, s.SettingKey AS setting, s.DataType AS data_type,
           CASE
             WHEN s.SettingValue IS NULL OR LTRIM(RTRIM(s.SettingValue)) = N'' THEN N'(empty)'
             WHEN s.DataType = 'bool' THEN s.SettingValue
             WHEN s.SettingKey LIKE '%password%' OR s.SettingKey LIKE '%secret%' OR s.SettingKey LIKE '%token%'
               OR s.SettingKey LIKE '%key%' OR s.SettingKey LIKE '%cipher%' OR s.SettingKey LIKE '%clientid%'
               OR s.SettingKey LIKE '%merchant%' OR s.SettingKey LIKE '%account%' OR s.SettingKey LIKE '%iban%'
               THEN N'(secret: filled)'
             WHEN s.DataType IN ('int', 'decimal') AND s.SettingKey NOT LIKE '%phone%' AND s.SettingKey NOT LIKE '%mobile%'
               THEN s.SettingValue
             WHEN s.DataType IN ('month', 'date') OR s.DataType LIKE 'enum:%' THEN s.SettingValue
             WHEN s.SettingKey LIKE '%mail%' OR s.SettingKey LIKE '%phone%' OR s.SettingKey LIKE '%mobile%'
               OR s.SettingKey LIKE '%host%' OR s.SettingKey LIKE '%user%' OR s.SettingKey LIKE '%url%'
               OR s.SettingKey LIKE '%address%' OR s.SettingKey LIKE '%domain%' OR s.SettingKey LIKE '%origin%'
               OR (s.SettingKey LIKE '%name' AND s.SettingKey NOT LIKE '%templatename')
               THEN N'(contact or address: filled)'
             WHEN s.SettingValue LIKE N'%@%' OR s.SettingValue LIKE N'%://%' OR s.SettingValue LIKE N'www.%'
               OR s.SettingValue LIKE N'%[0-9][0-9][0-9][0-9][0-9][0-9]%'
               OR s.SettingValue LIKE N'%[0-9].[0-9]%.[0-9]%.[0-9]%'
               THEN N'(contact or address: filled)'
             WHEN LEN(s.SettingValue) > 80 THEN CONCAT(N'(text, ', LEN(s.SettingValue), N' characters)')
             ELSE s.SettingValue
           END AS value_shown
    FROM core.SETTING s
    ORDER BY s.SettingKey;
ELSE
    SELECT 'S1 settings' AS section, 'not in this database: core.SETTING' AS note;
GO

/* ---- S2 roles ---------------------------------------------------------------------------------- */
IF OBJECT_ID(N'security.ROLE', N'U') IS NOT NULL
    SELECT 'S2 roles' AS section, r.* FROM security.ROLE r ORDER BY 2;
ELSE
    SELECT 'S2 roles' AS section, 'not in this database: security.ROLE' AS note;
GO
IF OBJECT_ID(N'security.ROLE', N'U') IS NOT NULL AND OBJECT_ID(N'security.USER_ROLE', N'U') IS NOT NULL
    SELECT 'S2 users per role' AS section, r.RoleId AS role_id, r.Name AS role_name, COUNT(ur.RoleId) AS users
    FROM security.ROLE r
    LEFT JOIN security.USER_ROLE ur ON ur.RoleId = r.RoleId
    GROUP BY r.RoleId, r.Name
    ORDER BY r.RoleId;
ELSE
    SELECT 'S2 users per role' AS section, 'not in this database: security.ROLE or security.USER_ROLE' AS note;
GO

/* ---- S3 permissions ---------------------------------------------------------------------------- */
IF OBJECT_ID(N'security.PERMISSION', N'U') IS NOT NULL
    SELECT 'S3 permissions' AS section, p.* FROM security.PERMISSION p ORDER BY 2;
ELSE
    SELECT 'S3 permissions' AS section, 'not in this database: security.PERMISSION' AS note;
GO

/* ---- S4 permissions of each role (script 126: Owner and Admin have every code whatever is listed) -- */
IF OBJECT_ID(N'security.ROLE_PERMISSION', N'U') IS NOT NULL
    SELECT 'S4 role permissions' AS section, r.RoleId AS role_id, r.Name AS role_name, p.Code AS permission
    FROM security.ROLE_PERMISSION rp
    JOIN security.ROLE r ON r.RoleId = rp.RoleId
    JOIN security.PERMISSION p ON p.PermissionId = rp.PermissionId
    ORDER BY r.RoleId, p.Code;
ELSE
    SELECT 'S4 role permissions' AS section, 'not in this database: security.ROLE_PERMISSION' AS note;
GO

/* ---- S5 leave ------------------------------------------------------------------------------------ */
IF OBJECT_ID(N'hr.LEAVE_TYPE', N'U') IS NOT NULL
    SELECT 'S5 leave types' AS section, t.* FROM hr.LEAVE_TYPE t ORDER BY 2;
ELSE
    SELECT 'S5 leave types' AS section, 'not in this database: hr.LEAVE_TYPE' AS note;
GO
IF OBJECT_ID(N'hr.LEAVE_ACCRUAL_TIER', N'U') IS NOT NULL
    SELECT 'S5 leave days by years of service' AS section, t.* FROM hr.LEAVE_ACCRUAL_TIER t ORDER BY 2, 3;
ELSE
    SELECT 'S5 leave days by years of service' AS section, 'not in this database: hr.LEAVE_ACCRUAL_TIER' AS note;
GO
IF OBJECT_ID(N'hr.LEAVE_PAY_TIER', N'U') IS NOT NULL
    SELECT 'S5 leave pay by years of service' AS section, t.* FROM hr.LEAVE_PAY_TIER t ORDER BY 2, 3;
ELSE
    SELECT 'S5 leave pay by years of service' AS section, 'not in this database: hr.LEAVE_PAY_TIER' AS note;
GO
IF OBJECT_ID(N'hr.LEAVE_RELATION_ENTITLEMENT', N'U') IS NOT NULL
    SELECT 'S5 leave days by relation' AS section, t.* FROM hr.LEAVE_RELATION_ENTITLEMENT t ORDER BY 2, 3;
ELSE
    SELECT 'S5 leave days by relation' AS section, 'not in this database: hr.LEAVE_RELATION_ENTITLEMENT' AS note;
GO

/* ---- S6 approval tiers ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'hr.APPROVAL_TIER', N'U') IS NOT NULL
    SELECT 'S6 approval tiers' AS section, t.* FROM hr.APPROVAL_TIER t ORDER BY 2;
ELSE
    SELECT 'S6 approval tiers' AS section, 'not in this database: hr.APPROVAL_TIER' AS note;
GO

/* ---- S7, S8 NSSF and income tax ---------------------------------------------------------------------- */
IF OBJECT_ID(N'hr.NSSF_RATE', N'U') IS NOT NULL
    SELECT 'S7 NSSF rates' AS section, t.* FROM hr.NSSF_RATE t ORDER BY 2;
ELSE
    SELECT 'S7 NSSF rates' AS section, 'not in this database: hr.NSSF_RATE' AS note;
GO
IF OBJECT_ID(N'hr.TAX_BRACKET', N'U') IS NOT NULL
    SELECT 'S8 tax brackets' AS section, t.* FROM hr.TAX_BRACKET t ORDER BY 2;
ELSE
    SELECT 'S8 tax brackets' AS section, 'not in this database: hr.TAX_BRACKET' AS note;
GO

/* ---- S9 payroll component types --------------------------------------------------------------------- */
IF OBJECT_ID(N'hr.COMPONENT_TYPE', N'U') IS NOT NULL
    SELECT 'S9 component types' AS section, t.* FROM hr.COMPONENT_TYPE t ORDER BY 2;
ELSE
    SELECT 'S9 component types' AS section, 'not in this database: hr.COMPONENT_TYPE' AS note;
GO

/* ---- S10 request types, decision types, onboarding tasks ----------------------------------------------- */
IF OBJECT_ID(N'workflow.REQUEST_TYPE', N'U') IS NOT NULL
    SELECT 'S10 request types' AS section, t.* FROM workflow.REQUEST_TYPE t ORDER BY 2;
ELSE
    SELECT 'S10 request types' AS section, 'not in this database: workflow.REQUEST_TYPE' AS note;
GO
IF OBJECT_ID(N'workflow.DECISION_TYPE', N'U') IS NOT NULL
    SELECT 'S10 decision types' AS section, t.* FROM workflow.DECISION_TYPE t ORDER BY 2;
ELSE
    SELECT 'S10 decision types' AS section, 'not in this database: workflow.DECISION_TYPE' AS note;
GO
IF OBJECT_ID(N'workflow.ONBOARDING_TASK_TEMPLATE', N'U') IS NOT NULL
    SELECT 'S10 onboarding tasks' AS section, t.* FROM workflow.ONBOARDING_TASK_TEMPLATE t ORDER BY 2;
ELSE
    SELECT 'S10 onboarding tasks' AS section, 'not in this database: workflow.ONBOARDING_TASK_TEMPLATE' AS note;
GO

/* ---- S11 approval chains: every version of every request type, one row per step ------------------------ */
IF OBJECT_ID(N'workflow.WORKFLOW_DEFINITION', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.WORKFLOW_STEP', N'U') IS NOT NULL
    SELECT 'S11 chain steps' AS section,
           rt.Code AS request_type, d.WorkflowDefinitionId AS chain_id, d.Version AS version, d.Status AS status,
           CONVERT(VARCHAR(16), d.PublishedAt, 120) AS published_at,
           s.StepNo AS step_no, s.Name AS step_name, s.ApproverType AS approver_type,
           ar.Name AS approver_role, s.ApproverUserId AS approver_user_id, fr.Name AS fallback_role,
           s.IsMandatory AS mandatory, s.CanAdjust AS can_adjust, s.RequiresComment AS requires_comment,
           s.RequiresSignature AS requires_signature, s.EscalationLevels AS escalation_levels
    FROM workflow.WORKFLOW_DEFINITION d
    JOIN workflow.REQUEST_TYPE rt ON rt.RequestTypeId = d.RequestTypeId
    LEFT JOIN workflow.WORKFLOW_STEP s ON s.WorkflowDefinitionId = d.WorkflowDefinitionId
    LEFT JOIN security.ROLE ar ON ar.RoleId = s.ApproverRoleId
    LEFT JOIN security.ROLE fr ON fr.RoleId = s.FallbackRoleId
    ORDER BY rt.Code, d.Version, s.StepNo;
ELSE
    SELECT 'S11 chain steps' AS section, 'not in this database: workflow.WORKFLOW_DEFINITION or workflow.WORKFLOW_STEP' AS note;
GO
IF OBJECT_ID(N'workflow.WORKFLOW_DEFINITION', N'U') IS NOT NULL
    SELECT 'S11 chain options' AS section, d.WorkflowDefinitionId AS chain_id, d.MinRequesterTier AS min_requester_tier
    FROM workflow.WORKFLOW_DEFINITION d
    ORDER BY d.WorkflowDefinitionId;
ELSE
    SELECT 'S11 chain options' AS section, 'not in this database: workflow.WORKFLOW_DEFINITION' AS note;
GO
IF OBJECT_ID(N'workflow.WORKFLOW_STEP_DECISION', N'U') IS NOT NULL
    SELECT 'S11 decisions allowed per step' AS section, sd.WorkflowStepId AS step_id, s.WorkflowDefinitionId AS chain_id,
           s.StepNo AS step_no, dt.Code AS decision
    FROM workflow.WORKFLOW_STEP_DECISION sd
    JOIN workflow.WORKFLOW_STEP s ON s.WorkflowStepId = sd.WorkflowStepId
    JOIN workflow.DECISION_TYPE dt ON dt.DecisionTypeId = sd.DecisionTypeId
    ORDER BY s.WorkflowDefinitionId, s.StepNo, dt.Code;
ELSE
    SELECT 'S11 decisions allowed per step' AS section, 'not in this database: workflow.WORKFLOW_STEP_DECISION' AS note;
GO

/* ---- S12 public holidays --------------------------------------------------------------------------- */
IF OBJECT_ID(N'core.HOLIDAY', N'U') IS NOT NULL
    SELECT 'S12 public holidays' AS section, h.HolidayDate AS holiday_date, h.Name AS name, h.NameAr AS name_ar,
           h.IsPaid AS paid, h.BranchId AS branch_id
    FROM core.HOLIDAY h
    ORDER BY h.HolidayDate;
ELSE
    SELECT 'S12 public holidays' AS section, 'not in this database: core.HOLIDAY' AS note;
GO

/* ---- S13 the SIS link (no address, company reference or credentials: only whether they are filled) ---- */
IF OBJECT_ID(N'payroll.SIS_LINK', N'U') IS NOT NULL
    SELECT 'S13 SIS payroll link' AS section, l.Enabled AS enabled,
           CASE WHEN NULLIF(l.BaseUrl, N'') IS NULL THEN 'empty' ELSE 'filled' END AS sis_address,
           CASE WHEN NULLIF(l.CompanyRef, N'') IS NULL THEN 'empty' ELSE 'filled' END AS company_ref,
           CASE WHEN l.CredentialsCipher IS NULL THEN 'none' ELSE 'saved' END AS credentials,
           CONVERT(VARCHAR(16), l.CredentialsAtUtc, 120) AS credentials_saved_utc,
           l.CategoryName AS expense_category, l.PaymentType AS payment_type, l.DateRule AS date_rule,
           l.DefaultSisBranchId AS no_branch_goes_to_sis_branch_id, l.DefaultSisBranchName AS no_branch_goes_to,
           CONVERT(VARCHAR(16), l.SignInRefusedAtUtc, 120) AS sign_in_refused_utc,
           CONVERT(VARCHAR(16), l.ModifiedAtUtc, 120) AS changed_utc
    FROM payroll.SIS_LINK l;
ELSE
    SELECT 'S13 SIS payroll link' AS section, 'not in this database: payroll.SIS_LINK (script 127)' AS note;
GO
IF OBJECT_ID(N'hr.BRANCH', N'U') IS NOT NULL AND OBJECT_ID(N'payroll.SIS_BRANCH_MAP', N'U') IS NOT NULL
    SELECT 'S13 branch matching' AS section, b.BranchId AS hrms_branch_id, b.Name AS hrms_branch, b.IsActive AS active,
           m.SisBranchId AS sis_branch_id, m.SisBranchName AS sis_branch,
           CONVERT(VARCHAR(16), m.ModifiedAtUtc, 120) AS matched_utc
    FROM hr.BRANCH b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId
    ORDER BY b.BranchId;
ELSE
    SELECT 'S13 branch matching' AS section, 'not in this database: hr.BRANCH or payroll.SIS_BRANCH_MAP' AS note;
GO
-- Script 133 (on dev, not yet on main): SIS's branch codes and head office. Fails alone with
-- "Invalid column name" on a database without 133.
IF OBJECT_ID(N'payroll.SIS_BRANCH_MAP', N'U') IS NOT NULL
    SELECT 'S13 branch matching (133)' AS section, m.BranchId AS hrms_branch_id, m.SisBranchCode AS sis_branch_code,
           m.SisIsHeadOffice AS sis_head_office
    FROM payroll.SIS_BRANCH_MAP m
    ORDER BY m.BranchId;
ELSE
    SELECT 'S13 branch matching (133)' AS section, 'not in this database: payroll.SIS_BRANCH_MAP' AS note;
GO
IF OBJECT_ID(N'sis.SETTINGS', N'U') IS NOT NULL
    SELECT 'S13 SIS bookings link (133)' AS section, s.* FROM sis.SETTINGS s;
ELSE
    SELECT 'S13 SIS bookings link (133)' AS section, 'not in this database: sis.SETTINGS (script 133)' AS note;
GO
IF OBJECT_ID(N'booking.PAYMENT_METHOD', N'U') IS NOT NULL
    SELECT 'S13 booking payment methods' AS section, pm.* FROM booking.PAYMENT_METHOD pm ORDER BY 2;
ELSE
    SELECT 'S13 booking payment methods' AS section, 'not in this database: booking.PAYMENT_METHOD' AS note;
GO
