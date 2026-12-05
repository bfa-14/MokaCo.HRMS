/* ============================================================================
   hrms-live-figures.sql - the figures of the live HRMS database that the repository cannot show.
   READ ONLY: every statement is a SELECT (most of them behind an IF that only looks whether a table
   exists). It writes nothing, makes no temporary table and runs no procedure, so it is safe on production
   and on SQL Server Express.

   What comes out: counts, dates, codes and the names of tables, columns and setting keys. No name of a
   person, no contact detail, no amount of money, no setting value, no address, key or account.

   Run it on the VM against the database to read (the same -S value the other deploy scripts use, see
   the header of deploy/check-scripts.sql; MokaCo_HRMS is production, MokaCo_HRMS_Test the test copy):
     sqlcmd -S <server> -U <login> -C -d MokaCo_HRMS -W -s "|" -i hrms-live-figures.sql -o hrms-live-figures.txt
   sqlcmd asks for the password (no -P: never put it on the command line or in a chat).
   Run it WITHOUT -b, so a section that fails does not stop the others. A section whose table this
   database does not have prints one line "not in this database: ..."; a section that names a column
   this database does not have fails alone with "Invalid column name" (that is an answer too).
   "Warning: Null value is eliminated by an aggregate" lines are normal.

   It reads without taking locks (READ UNCOMMITTED), so it never waits for, and never blocks, the
   application; a count may be off by the rows being written at that moment.

   Tested on the repository's stand-in database only (SQL Server 2022 on Linux), never on production.

   What it prints:
     A  the server (version, edition), the database (options, size of its files, last backups)
     B  every table with its row count and size, the differences with the repository's stand-in,
        every column, the identity counters, the number of procedures / functions / views / triggers
     C  the first and the last date of the main dated tables
     D  counts per month for the last 24 months (bookings, booking payments, payroll, punches,
        attendance days, requests, e-mails, SIS postings)
     E  how many employees, users, roles, branches, departments, positions, devices, rooms ...
     F  the volume of uploaded files
     G  which switches are on (never a value)
   ============================================================================ */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
GO

/* ---------------------------------------------------------------------------
   A. The server and the database
   --------------------------------------------------------------------------- */

-- engine_edition 4 = Express (data files of one database limited to 10 GB by the product).
SELECT 'A1 server' AS section,
       CAST(SERVERPROPERTY('ProductVersion') AS VARCHAR(30)) AS product_version,
       CAST(SERVERPROPERTY('ProductLevel') AS VARCHAR(30)) AS product_level,
       CAST(SERVERPROPERTY('Edition') AS VARCHAR(80)) AS edition,
       CAST(SERVERPROPERTY('EngineEdition') AS INT) AS engine_edition,
       CAST(SERVERPROPERTY('Collation') AS VARCHAR(80)) AS server_collation;
GO

-- The operating system family and release (no machine name). Needs SQL Server 2017 or later.
SELECT 'A2 host' AS section, host_platform, host_distribution, host_release
FROM sys.dm_os_host_info;
GO

SELECT 'A3 database' AS section, DB_NAME() AS database_name, d.compatibility_level, d.collation_name,
       d.recovery_model_desc, d.is_read_committed_snapshot_on, d.is_auto_close_on, d.is_auto_shrink_on,
       CONVERT(CHAR(10), d.create_date, 120) AS created_or_restored
FROM sys.databases d
WHERE d.database_id = DB_ID();
GO

-- Script 93 switches IDENTITY_CACHE off (value 0) so ids do not jump after a restart.
SELECT 'A4 identity cache' AS section, c.name, CAST(c.value AS VARCHAR(20)) AS value
FROM sys.database_scoped_configurations c
WHERE c.name = 'IDENTITY_CACHE';
GO

-- The size of the database: its data and log files, and how much of them is used.
SELECT 'A5 files' AS section, f.type_desc, COUNT(*) AS files,
       CAST(SUM(CAST(f.size AS BIGINT)) * 8 / 1024.0 AS DECIMAL(12, 1)) AS size_mb,
       CAST(SUM(CAST(FILEPROPERTY(f.name, 'SpaceUsed') AS BIGINT)) * 8 / 1024.0 AS DECIMAL(12, 1)) AS used_mb
FROM sys.database_files f
GROUP BY f.type_desc;
GO

-- The backups of this database the server recorded in the last 30 days (D = full, I = differential, L = log).
SELECT 'A6 backups' AS section, b.type AS backup_type, COUNT(*) AS backups_last_30_days,
       CONVERT(CHAR(16), MAX(b.backup_finish_date), 120) AS last_finished,
       CAST(MAX(b.backup_size) / 1048576.0 AS DECIMAL(12, 1)) AS largest_mb
FROM msdb.dbo.backupset b
WHERE b.database_name = DB_NAME() AND b.backup_finish_date >= DATEADD(DAY, -30, GETDATE())
GROUP BY b.type;
GO

/* ---------------------------------------------------------------------------
   B. Tables, columns, counters (catalog only: no table is read)
   --------------------------------------------------------------------------- */

-- Every table: rows (from sys.partitions, nothing is scanned), columns, space reserved, space of large values
-- (files and long texts kept in the row's table).
SELECT 'B1 tables' AS section, s.name + '.' + t.name AS table_name,
       (SELECT SUM(p.rows) FROM sys.partitions p
         WHERE p.object_id = t.object_id AND p.index_id IN (0, 1)) AS row_count,
       (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = t.object_id) AS column_count,
       CAST(ISNULL((SELECT SUM(au.total_pages) FROM sys.partitions p
                      JOIN sys.allocation_units au
                        ON au.container_id = CASE WHEN au.type = 2 THEN p.partition_id ELSE p.hobt_id END
                     WHERE p.object_id = t.object_id), 0) * 8 / 1024.0 AS DECIMAL(12, 2)) AS reserved_mb,
       CAST(ISNULL((SELECT SUM(au.total_pages) FROM sys.partitions p
                      JOIN sys.allocation_units au ON au.container_id = p.partition_id AND au.type = 2
                     WHERE p.object_id = t.object_id), 0) * 8 / 1024.0 AS DECIMAL(12, 2)) AS large_values_mb,
       CONVERT(CHAR(10), t.create_date, 120) AS created, CONVERT(CHAR(10), t.modify_date, 120) AS changed
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
WHERE t.is_ms_shipped = 0
ORDER BY s.name, t.name;
GO

-- The 134 tables of the repository's stand-in (inferred base + numbered scripts up to 133) and their number of
-- columns, against this database. No row = same tables, same number of columns. Scripts 132 and 133 are on the
-- dev branch only: their 8 tables (booking.WEBSITE_FEEDBACK, booking.PAYMENT_WHISH, booking.ROOM_BRANCH,
-- booking.SIS_BOOKING, booking.SIS_BOOKING_PAYMENT, sis.PAYMENT_METHOD_MAP, sis.SEND_LOG, sis.SETTINGS) and the
-- columns 133 adds to payroll.SIS_BRANCH_MAP, payroll.SIS_LINK and payroll.SIS_POSTING_ROW are expected here.
SELECT 'B2 against the repository' AS section, COALESCE(r.t, l.t) AS table_name,
       CASE WHEN l.t IS NULL THEN 'not in this database'
            WHEN r.t IS NULL THEN 'in this database only'
            ELSE 'number of columns differs' END AS finding,
       r.n AS repository_columns, l.n AS columns_here
FROM (VALUES
        ('attendance.ATTENDANCE_ANOMALY', 16), ('attendance.ATTENDANCE_CORRECTION', 16), ('attendance.ATTENDANCE_IMPORT_BATCH', 8),
        ('attendance.ATTENDANCE_INTERVAL', 7), ('attendance.ATTENDANCE_RECORD', 41), ('attendance.DAY_REPORT', 13),
        ('attendance.DEVICE', 16), ('attendance.DEVICE_PUNCH_KEYS', 9), ('attendance.EMPLOYEE_DEVICE', 4),
        ('attendance.EMPLOYEE_SHIFT_PATTERN', 6), ('attendance.MANUAL_DAY_RELEASE', 13), ('attendance.PUNCH_CHECK', 9),
        ('attendance.PUNCH_PLACEMENT', 9), ('attendance.PUNCH_PLACEMENT_LOG', 14), ('attendance.RAW_DEVICE_LOG', 14),
        ('attendance.ROSTER_AUTO_RUN', 11), ('attendance.ROSTER_CELL', 11), ('attendance.ROSTER_MONTH', 9),
        ('attendance.ROSTER_REBUILD', 19), ('attendance.ROSTER_REBUILD_BRANCH', 8), ('attendance.ROSTER_REBUILD_CHECK', 6),
        ('attendance.ROSTER_REBUILD_DAY', 17), ('attendance.ROSTER_RHYTHM', 6), ('attendance.ROSTER_ROTATION', 6),
        ('attendance.ROSTER_ROTATION_MEMBER', 8), ('attendance.ROSTER_SHIFT_LEADER', 4), ('attendance.SHIFT', 8),
        ('attendance.SHIFT_ASSIGNMENT', 6), ('attendance.SHIFT_CHANGE', 21), ('attendance.SHIFT_HOURS', 11),
        ('attendance.STAFFING_REQUIREMENT', 7), ('attendance.UNROSTERED_DAY_DECISION', 15), ('booking.BOOKING', 41),
        ('booking.BOOKING_ADDON', 4), ('booking.BOOKING_BLOCK', 10), ('booking.BOOKING_PAYMENT', 11),
        ('booking.DEPOSIT_TIER', 3), ('booking.GATEWAY', 4), ('booking.GATEWAY_CONFIG', 5),
        ('booking.GATEWAY_TEST', 19), ('booking.PAYMENT_EVENT', 17), ('booking.PAYMENT_METHOD', 4),
        ('booking.PAYMENT_WHISH', 5), ('booking.ROOM', 17), ('booking.ROOM_ADDON', 6),
        ('booking.ROOM_BRANCH', 4), ('booking.ROOM_DISCOUNT', 5), ('booking.ROOM_HOURS', 7),
        ('booking.SIS_BOOKING', 25), ('booking.SIS_BOOKING_PAYMENT', 12), ('booking.WEBSITE_FEEDBACK', 7),
        ('core.CURRENCY', 3), ('core.EMAIL_OUTBOX', 20), ('core.EXCHANGE_RATE', 6),
        ('core.HOLIDAY', 10), ('core.NOTIFICATION', 8), ('core.PREP_BOOK', 6),
        ('core.PREP_BOOK_SCAN', 3), ('core.SETTING', 8), ('hr.APPROVAL_TIER', 6),
        ('hr.BRANCH', 4), ('hr.COMPONENT_TYPE', 8), ('hr.DEPARTMENT', 3),
        ('hr.DOCUMENT', 7), ('hr.EMPLOYEE', 22), ('hr.EMPLOYEE_BRANCH_HISTORY', 7),
        ('hr.EMPLOYEE_EXEMPT_LOG', 10), ('hr.EMPLOYEE_TERMINATION_EFFECT', 6), ('hr.LEAVE_ACCRUAL_TIER', 3),
        ('hr.LEAVE_LEDGER', 13), ('hr.LEAVE_PAY_TIER', 4), ('hr.LEAVE_RELATION_ENTITLEMENT', 3),
        ('hr.LEAVE_TYPE', 10), ('hr.NSSF_RATE', 9), ('hr.POSITION', 3),
        ('hr.SALARY_COMPONENT', 7), ('hr.TAX_BRACKET', 8), ('payroll.PAYROLL_ADJUSTMENT', 12),
        ('payroll.PAYROLL_EDIT_LOG', 18), ('payroll.PAYROLL_RUN', 19), ('payroll.PAYROLL_RUN_BASIS', 5),
        ('payroll.PAYROLL_RUN_EMPLOYEE_BASIS', 6), ('payroll.PAYROLL_RUN_EVENT', 6), ('payroll.PAYROLL_RUN_RATE', 6),
        ('payroll.PAYSLIP', 25), ('payroll.PAYSLIP_INPUT', 4), ('payroll.PAYSLIP_LINE', 14),
        ('payroll.PAYSLIP_LINE_EDIT', 18), ('payroll.SALARY_ADVANCE', 13), ('payroll.SIS_BRANCH_MAP', 7),
        ('payroll.SIS_LINK', 18), ('payroll.SIS_POSTING', 15), ('payroll.SIS_POSTING_ROW', 16),
        ('security.GATE_EXTRA_EMAIL', 9), ('security.GATE_SIGNIN_LOG', 9), ('security.PERMISSION', 4),
        ('security.REFRESH_TOKEN', 8), ('security.ROLE', 10), ('security.ROLE_PERMISSION', 4),
        ('security.USER', 15), ('security.USER_ROLE', 4), ('security.USER_SIGNATURE', 7),
        ('sis.PAYMENT_METHOD_MAP', 4), ('sis.SEND_LOG', 18), ('sis.SETTINGS', 8),
        ('workflow.AVAILABILITY_CHANGE', 7), ('workflow.AVAILABILITY_CHANGE_DAY', 4), ('workflow.DECISION_DETAIL', 7),
        ('workflow.DECISION_TYPE', 17), ('workflow.EXIT_PERMISSION', 12), ('workflow.EXPENSE_REIMBURSEMENT', 14),
        ('workflow.LEAVE_REQUEST', 16), ('workflow.ONBOARDING', 15), ('workflow.ONBOARDING_TASK', 9),
        ('workflow.ONBOARDING_TASK_TEMPLATE', 5), ('workflow.OVERTIME_REQUEST', 10), ('workflow.PAYROLL_ADJUSTMENT_REQUEST', 13),
        ('workflow.REQUEST_ATTACHMENT', 10), ('workflow.REQUEST_INSTANCE', 14), ('workflow.REQUEST_NOTE', 7),
        ('workflow.REQUEST_REVERSAL', 10), ('workflow.REQUEST_STEP_INSTANCE', 33), ('workflow.REQUEST_TYPE', 8),
        ('workflow.ROSTER_APPROVAL', 6), ('workflow.SALARY_ADVANCE_REQUEST', 13), ('workflow.SEPARATION', 25),
        ('workflow.SHIFT_SWAP', 9), ('workflow.TIP_DISTRIBUTION', 6), ('workflow.TIP_DISTRIBUTION_AMOUNT', 3),
        ('workflow.TIP_DISTRIBUTION_LINE', 5), ('workflow.WORKFLOW_DEFINITION', 10), ('workflow.WORKFLOW_SIGNATURE', 12),
        ('workflow.WORKFLOW_STEP', 13), ('workflow.WORKFLOW_STEP_DECISION', 2)
     ) r(t, n)
FULL OUTER JOIN
     (SELECT s.name + '.' + t.name AS t,
             (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = t.object_id) AS n
        FROM sys.tables t
        JOIN sys.schemas s ON s.schema_id = t.schema_id
       WHERE t.is_ms_shipped = 0) l
  ON l.t COLLATE DATABASE_DEFAULT = r.t COLLATE DATABASE_DEFAULT
WHERE l.t IS NULL OR r.t IS NULL OR l.n <> r.n
ORDER BY 2;
GO

-- Every column of every table (max_length is in bytes: an NVARCHAR(100) shows 200; -1 = MAX).
SELECT 'B3 columns' AS section, s.name + '.' + t.name AS table_name, c.column_id, c.name AS column_name,
       ty.name AS type_name, c.max_length, c.precision, c.scale, c.is_nullable, c.is_identity, c.is_computed,
       c.collation_name
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.columns c ON c.object_id = t.object_id
JOIN sys.types ty ON ty.user_type_id = c.user_type_id
WHERE t.is_ms_shipped = 0
ORDER BY s.name, t.name, c.column_id;
GO

-- The last id given out next to the number of rows: a last_value far above row_count means ids were skipped
-- (the jumps script 93 stopped) or rows were removed; equal values on an old table can mean it was renumbered
-- (admin procedures of scripts 91, 94, 95).
SELECT 'B4 identity counters' AS section, s.name + '.' + t.name AS table_name, ic.name AS column_name,
       ty.name AS type_name, CAST(ic.last_value AS BIGINT) AS last_value,
       (SELECT SUM(p.rows) FROM sys.partitions p
         WHERE p.object_id = t.object_id AND p.index_id IN (0, 1)) AS row_count
FROM sys.identity_columns ic
JOIN sys.tables t ON t.object_id = ic.object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.types ty ON ty.user_type_id = ic.user_type_id
WHERE t.is_ms_shipped = 0
ORDER BY s.name, t.name;
GO

-- Procedures, functions, views, triggers and constraints per schema, with the date of the last change.
-- deploy/compare-schema.sql compares two databases object by object; deploy/check-scripts.sql lists the numbered
-- scripts a database lacks.
SELECT 'B5 other objects' AS section, s.name AS schema_name, o.type_desc, COUNT(*) AS objects,
       CONVERT(CHAR(10), MAX(o.modify_date), 120) AS last_changed
FROM sys.objects o
JOIN sys.schemas s ON s.schema_id = o.schema_id
WHERE o.is_ms_shipped = 0
  AND o.type IN ('P', 'FN', 'IF', 'TF', 'V', 'TR', 'F', 'C', 'UQ', 'PK', 'D')
GROUP BY s.name, o.type_desc
ORDER BY s.name, o.type_desc;
GO

-- Every foreign key, one row per key column (the stand-in has 189 keys, 95 of them between two schemas).
-- is_not_trusted = 1: the key exists but the rows were not checked against it.
SELECT 'B6 foreign keys' AS section, cs.name + '.' + ct.name AS child_table, cc.name AS child_column,
       ps.name + '.' + pt.name AS parent_table, pc.name AS parent_column, fk.name AS key_name,
       fkc.constraint_column_id AS position, fk.delete_referential_action_desc AS on_removal,
       fk.is_disabled, fk.is_not_trusted
FROM sys.foreign_keys fk
JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id
JOIN sys.tables ct ON ct.object_id = fk.parent_object_id
JOIN sys.schemas cs ON cs.schema_id = ct.schema_id
JOIN sys.columns cc ON cc.object_id = fkc.parent_object_id AND cc.column_id = fkc.parent_column_id
JOIN sys.tables pt ON pt.object_id = fk.referenced_object_id
JOIN sys.schemas ps ON ps.schema_id = pt.schema_id
JOIN sys.columns pc ON pc.object_id = fkc.referenced_object_id AND pc.column_id = fkc.referenced_column_id
ORDER BY cs.name, ct.name, fk.name, fkc.constraint_column_id;
GO

-- Every table trigger, one row per kind of change that fires it (the stand-in has 19 triggers).
SELECT 'B7 triggers' AS section, s.name + '.' + t.name AS table_name, tr.name AS trigger_name,
       CASE WHEN tr.is_instead_of_trigger = 1 THEN 'instead of' ELSE 'after' END AS kind,
       te.type_desc AS fires_on, tr.is_disabled, CONVERT(CHAR(10), tr.modify_date, 120) AS changed
FROM sys.triggers tr
JOIN sys.tables t ON t.object_id = tr.parent_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.trigger_events te ON te.object_id = tr.object_id
WHERE tr.parent_class = 1
ORDER BY s.name, t.name, tr.name, te.type_desc;
GO

/* ---------------------------------------------------------------------------
   C. First and last date of the main dated tables (one row per date column)
   --------------------------------------------------------------------------- */

-- Columns named ...Utc in the attendance schema that hold punch or shift times (PunchTimeUtc, FirstInUtc, LastOutUtc)
-- are the terminal's wall clock, not UTC; the other ...Utc / ...AtUtc columns are UTC.

-- Punches as the terminals sent them.
IF OBJECT_ID(N'attendance.RAW_DEVICE_LOG', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.RAW_DEVICE_LOG' AS table_name, 'PunchTimeUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN PunchTimeUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(PunchTimeUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(PunchTimeUtc), 120) AS last_date
    FROM attendance.RAW_DEVICE_LOG
    UNION ALL
    SELECT 'C dates', 'attendance.RAW_DEVICE_LOG', 'CreatedUtc', COUNT(*), SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedUtc), 120), CONVERT(CHAR(10), MAX(CreatedUtc), 120)
    FROM attendance.RAW_DEVICE_LOG;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.RAW_DEVICE_LOG' AS note;
GO

-- Attendance days.
IF OBJECT_ID(N'attendance.ATTENDANCE_RECORD', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.ATTENDANCE_RECORD' AS table_name, 'WorkDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN WorkDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(WorkDate), 120) AS first_date, CONVERT(CHAR(10), MAX(WorkDate), 120) AS last_date
    FROM attendance.ATTENDANCE_RECORD
    UNION ALL
    SELECT 'C dates', 'attendance.ATTENDANCE_RECORD', 'ProcessedUtc', COUNT(*), SUM(CASE WHEN ProcessedUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ProcessedUtc), 120), CONVERT(CHAR(10), MAX(ProcessedUtc), 120)
    FROM attendance.ATTENDANCE_RECORD;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.ATTENDANCE_RECORD' AS note;
GO

IF OBJECT_ID(N'attendance.ATTENDANCE_ANOMALY', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.ATTENDANCE_ANOMALY' AS table_name, 'WorkDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN WorkDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(WorkDate), 120) AS first_date, CONVERT(CHAR(10), MAX(WorkDate), 120) AS last_date
    FROM attendance.ATTENDANCE_ANOMALY
    UNION ALL
    SELECT 'C dates', 'attendance.ATTENDANCE_ANOMALY', 'CreatedAt', COUNT(*), SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedAt), 120), CONVERT(CHAR(10), MAX(CreatedAt), 120)
    FROM attendance.ATTENDANCE_ANOMALY;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.ATTENDANCE_ANOMALY' AS note;
GO

IF OBJECT_ID(N'attendance.ATTENDANCE_CORRECTION', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.ATTENDANCE_CORRECTION' AS table_name, 'RequestedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN RequestedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(RequestedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(RequestedUtc), 120) AS last_date
    FROM attendance.ATTENDANCE_CORRECTION;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.ATTENDANCE_CORRECTION' AS note;
GO

IF OBJECT_ID(N'attendance.ATTENDANCE_IMPORT_BATCH', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.ATTENDANCE_IMPORT_BATCH' AS table_name, 'ImportedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ImportedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ImportedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(ImportedUtc), 120) AS last_date
    FROM attendance.ATTENDANCE_IMPORT_BATCH;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.ATTENDANCE_IMPORT_BATCH' AS note;
GO

-- The roster: one row per employee and day.
IF OBJECT_ID(N'attendance.SHIFT_ASSIGNMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.SHIFT_ASSIGNMENT' AS table_name, 'WorkDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN WorkDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(WorkDate), 120) AS first_date, CONVERT(CHAR(10), MAX(WorkDate), 120) AS last_date
    FROM attendance.SHIFT_ASSIGNMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.SHIFT_ASSIGNMENT' AS note;
GO

IF OBJECT_ID(N'attendance.ROSTER_MONTH', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.ROSTER_MONTH' AS table_name, 'MonthDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN MonthDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(MonthDate), 120) AS first_date, CONVERT(CHAR(10), MAX(MonthDate), 120) AS last_date
    FROM attendance.ROSTER_MONTH
    UNION ALL
    SELECT 'C dates', 'attendance.ROSTER_MONTH', 'ApprovedAt', COUNT(*), SUM(CASE WHEN ApprovedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ApprovedAt), 120), CONVERT(CHAR(10), MAX(ApprovedAt), 120)
    FROM attendance.ROSTER_MONTH;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.ROSTER_MONTH' AS note;
GO

-- Logs of the attendance area (scripts 108 to 131).
IF OBJECT_ID(N'attendance.PUNCH_PLACEMENT_LOG', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.PUNCH_PLACEMENT_LOG' AS table_name, 'AtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN AtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(AtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(AtUtc), 120) AS last_date
    FROM attendance.PUNCH_PLACEMENT_LOG;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.PUNCH_PLACEMENT_LOG' AS note;
GO

IF OBJECT_ID(N'attendance.MANUAL_DAY_RELEASE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.MANUAL_DAY_RELEASE' AS table_name, 'AtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN AtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(AtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(AtUtc), 120) AS last_date
    FROM attendance.MANUAL_DAY_RELEASE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.MANUAL_DAY_RELEASE' AS note;
GO

IF OBJECT_ID(N'attendance.SHIFT_CHANGE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.SHIFT_CHANGE' AS table_name, 'ChangedAtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ChangedAtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ChangedAtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(ChangedAtUtc), 120) AS last_date
    FROM attendance.SHIFT_CHANGE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.SHIFT_CHANGE' AS note;
GO

IF OBJECT_ID(N'attendance.UNROSTERED_DAY_DECISION', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.UNROSTERED_DAY_DECISION' AS table_name, 'WorkDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN WorkDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(WorkDate), 120) AS first_date, CONVERT(CHAR(10), MAX(WorkDate), 120) AS last_date
    FROM attendance.UNROSTERED_DAY_DECISION
    UNION ALL
    SELECT 'C dates', 'attendance.UNROSTERED_DAY_DECISION', 'DecidedAtUtc', COUNT(*), SUM(CASE WHEN DecidedAtUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(DecidedAtUtc), 120), CONVERT(CHAR(10), MAX(DecidedAtUtc), 120)
    FROM attendance.UNROSTERED_DAY_DECISION;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.UNROSTERED_DAY_DECISION' AS note;
GO

IF OBJECT_ID(N'attendance.DAY_REPORT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'attendance.DAY_REPORT' AS table_name, 'WorkDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN WorkDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(WorkDate), 120) AS first_date, CONVERT(CHAR(10), MAX(WorkDate), 120) AS last_date
    FROM attendance.DAY_REPORT
    UNION ALL
    SELECT 'C dates', 'attendance.DAY_REPORT', 'ReportedAtUtc', COUNT(*), SUM(CASE WHEN ReportedAtUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ReportedAtUtc), 120), CONVERT(CHAR(10), MAX(ReportedAtUtc), 120)
    FROM attendance.DAY_REPORT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: attendance.DAY_REPORT' AS note;
GO

-- Requests.
IF OBJECT_ID(N'workflow.REQUEST_INSTANCE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'workflow.REQUEST_INSTANCE' AS table_name, 'SubmittedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN SubmittedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(SubmittedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(SubmittedAt), 120) AS last_date
    FROM workflow.REQUEST_INSTANCE
    UNION ALL
    SELECT 'C dates', 'workflow.REQUEST_INSTANCE', 'ClosedAt', COUNT(*), SUM(CASE WHEN ClosedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ClosedAt), 120), CONVERT(CHAR(10), MAX(ClosedAt), 120)
    FROM workflow.REQUEST_INSTANCE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: workflow.REQUEST_INSTANCE' AS note;
GO

IF OBJECT_ID(N'workflow.REQUEST_STEP_INSTANCE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'workflow.REQUEST_STEP_INSTANCE' AS table_name, 'ActedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ActedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ActedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(ActedAt), 120) AS last_date
    FROM workflow.REQUEST_STEP_INSTANCE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: workflow.REQUEST_STEP_INSTANCE' AS note;
GO

IF OBJECT_ID(N'workflow.WORKFLOW_SIGNATURE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'workflow.WORKFLOW_SIGNATURE' AS table_name, 'ActedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ActedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ActedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(ActedAt), 120) AS last_date
    FROM workflow.WORKFLOW_SIGNATURE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: workflow.WORKFLOW_SIGNATURE' AS note;
GO

IF OBJECT_ID(N'workflow.REQUEST_ATTACHMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'workflow.REQUEST_ATTACHMENT' AS table_name, 'UploadedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN UploadedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(UploadedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(UploadedAt), 120) AS last_date
    FROM workflow.REQUEST_ATTACHMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: workflow.REQUEST_ATTACHMENT' AS note;
GO

IF OBJECT_ID(N'hr.LEAVE_LEDGER', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'hr.LEAVE_LEDGER' AS table_name, 'EffectiveDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN EffectiveDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(EffectiveDate), 120) AS first_date, CONVERT(CHAR(10), MAX(EffectiveDate), 120) AS last_date
    FROM hr.LEAVE_LEDGER
    UNION ALL
    SELECT 'C dates', 'hr.LEAVE_LEDGER', 'CreatedAt', COUNT(*), SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedAt), 120), CONVERT(CHAR(10), MAX(CreatedAt), 120)
    FROM hr.LEAVE_LEDGER;
ELSE
    SELECT 'C dates' AS section, 'not in this database: hr.LEAVE_LEDGER' AS note;
GO

IF OBJECT_ID(N'hr.EMPLOYEE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'hr.EMPLOYEE' AS table_name, 'HireDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN HireDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(HireDate), 120) AS first_date, CONVERT(CHAR(10), MAX(HireDate), 120) AS last_date
    FROM hr.EMPLOYEE
    UNION ALL
    SELECT 'C dates', 'hr.EMPLOYEE', 'TerminationDate', COUNT(*), SUM(CASE WHEN TerminationDate IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(TerminationDate), 120), CONVERT(CHAR(10), MAX(TerminationDate), 120)
    FROM hr.EMPLOYEE
    UNION ALL
    SELECT 'C dates', 'hr.EMPLOYEE', 'CreatedAt', COUNT(*), SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedAt), 120), CONVERT(CHAR(10), MAX(CreatedAt), 120)
    FROM hr.EMPLOYEE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: hr.EMPLOYEE' AS note;
GO

IF OBJECT_ID(N'hr.DOCUMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'hr.DOCUMENT' AS table_name, 'UploadedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN UploadedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(UploadedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(UploadedUtc), 120) AS last_date
    FROM hr.DOCUMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: hr.DOCUMENT' AS note;
GO

-- Payroll runs (PeriodYearMonth is text yyyy-MM).
IF OBJECT_ID(N'payroll.PAYROLL_RUN', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.PAYROLL_RUN' AS table_name, 'PeriodYearMonth' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN PeriodYearMonth IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CAST(MIN(PeriodYearMonth) AS CHAR(10)) AS first_date, CAST(MAX(PeriodYearMonth) AS CHAR(10)) AS last_date
    FROM payroll.PAYROLL_RUN
    UNION ALL
    SELECT 'C dates', 'payroll.PAYROLL_RUN', 'PeriodStart', COUNT(*), SUM(CASE WHEN PeriodStart IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(PeriodStart), 120), CONVERT(CHAR(10), MAX(PeriodStart), 120)
    FROM payroll.PAYROLL_RUN
    UNION ALL
    SELECT 'C dates', 'payroll.PAYROLL_RUN', 'PeriodEnd', COUNT(*), SUM(CASE WHEN PeriodEnd IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(PeriodEnd), 120), CONVERT(CHAR(10), MAX(PeriodEnd), 120)
    FROM payroll.PAYROLL_RUN
    UNION ALL
    SELECT 'C dates', 'payroll.PAYROLL_RUN', 'CreatedAt', COUNT(*), SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedAt), 120), CONVERT(CHAR(10), MAX(CreatedAt), 120)
    FROM payroll.PAYROLL_RUN
    UNION ALL
    SELECT 'C dates', 'payroll.PAYROLL_RUN', 'ApprovedAt', COUNT(*), SUM(CASE WHEN ApprovedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ApprovedAt), 120), CONVERT(CHAR(10), MAX(ApprovedAt), 120)
    FROM payroll.PAYROLL_RUN
    UNION ALL
    SELECT 'C dates', 'payroll.PAYROLL_RUN', 'LockedAt', COUNT(*), SUM(CASE WHEN LockedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(LockedAt), 120), CONVERT(CHAR(10), MAX(LockedAt), 120)
    FROM payroll.PAYROLL_RUN;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.PAYROLL_RUN' AS note;
GO

-- Payslips carry no date of their own but PaidAt; their period is the run (section D3).
IF OBJECT_ID(N'payroll.PAYSLIP', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.PAYSLIP' AS table_name, 'PaidAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN PaidAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(PaidAt), 120) AS first_date, CONVERT(CHAR(10), MAX(PaidAt), 120) AS last_date
    FROM payroll.PAYSLIP;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.PAYSLIP' AS note;
GO

IF OBJECT_ID(N'payroll.PAYROLL_RUN_EVENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.PAYROLL_RUN_EVENT' AS table_name, 'ActedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ActedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ActedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(ActedAt), 120) AS last_date
    FROM payroll.PAYROLL_RUN_EVENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.PAYROLL_RUN_EVENT' AS note;
GO

IF OBJECT_ID(N'payroll.PAYROLL_EDIT_LOG', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.PAYROLL_EDIT_LOG' AS table_name, 'ActedAtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN ActedAtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(ActedAtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(ActedAtUtc), 120) AS last_date
    FROM payroll.PAYROLL_EDIT_LOG;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.PAYROLL_EDIT_LOG' AS note;
GO

IF OBJECT_ID(N'payroll.SALARY_ADVANCE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.SALARY_ADVANCE' AS table_name, 'AdvanceDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN AdvanceDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(AdvanceDate), 120) AS first_date, CONVERT(CHAR(10), MAX(AdvanceDate), 120) AS last_date
    FROM payroll.SALARY_ADVANCE
    UNION ALL
    SELECT 'C dates', 'payroll.SALARY_ADVANCE', 'CreatedAt', COUNT(*), SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedAt), 120), CONVERT(CHAR(10), MAX(CreatedAt), 120)
    FROM payroll.SALARY_ADVANCE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.SALARY_ADVANCE' AS note;
GO

IF OBJECT_ID(N'payroll.PAYROLL_ADJUSTMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.PAYROLL_ADJUSTMENT' AS table_name, 'CreatedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAt), 120) AS last_date
    FROM payroll.PAYROLL_ADJUSTMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.PAYROLL_ADJUSTMENT' AS note;
GO

-- Payroll postings to SIS (script 127).
IF OBJECT_ID(N'payroll.SIS_POSTING', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'payroll.SIS_POSTING' AS table_name, 'StartedAtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN StartedAtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(StartedAtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(StartedAtUtc), 120) AS last_date
    FROM payroll.SIS_POSTING
    UNION ALL
    SELECT 'C dates', 'payroll.SIS_POSTING', 'FinishedAtUtc', COUNT(*), SUM(CASE WHEN FinishedAtUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(FinishedAtUtc), 120), CONVERT(CHAR(10), MAX(FinishedAtUtc), 120)
    FROM payroll.SIS_POSTING
    UNION ALL
    SELECT 'C dates', 'payroll.SIS_POSTING', 'ExpenseDate', COUNT(*), SUM(CASE WHEN ExpenseDate IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ExpenseDate), 120), CONVERT(CHAR(10), MAX(ExpenseDate), 120)
    FROM payroll.SIS_POSTING;
ELSE
    SELECT 'C dates' AS section, 'not in this database: payroll.SIS_POSTING' AS note;
GO

-- Bookings: the day booked and the moment the row was made.
IF OBJECT_ID(N'booking.BOOKING', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.BOOKING' AS table_name, 'BookDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN BookDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(BookDate), 120) AS first_date, CONVERT(CHAR(10), MAX(BookDate), 120) AS last_date
    FROM booking.BOOKING
    UNION ALL
    SELECT 'C dates', 'booking.BOOKING', 'CreatedUtc', COUNT(*), SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(CreatedUtc), 120), CONVERT(CHAR(10), MAX(CreatedUtc), 120)
    FROM booking.BOOKING;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.BOOKING' AS note;
GO

IF OBJECT_ID(N'booking.BOOKING_PAYMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.BOOKING_PAYMENT' AS table_name, 'PaidUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN PaidUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(PaidUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(PaidUtc), 120) AS last_date
    FROM booking.BOOKING_PAYMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.BOOKING_PAYMENT' AS note;
GO

IF OBJECT_ID(N'booking.BOOKING_BLOCK', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.BOOKING_BLOCK' AS table_name, 'BlockDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN BlockDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(BlockDate), 120) AS first_date, CONVERT(CHAR(10), MAX(BlockDate), 120) AS last_date
    FROM booking.BOOKING_BLOCK;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.BOOKING_BLOCK' AS note;
GO

-- The online payment log (script 119).
IF OBJECT_ID(N'booking.PAYMENT_EVENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.PAYMENT_EVENT' AS table_name, 'CreatedAtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAtUtc), 120) AS last_date
    FROM booking.PAYMENT_EVENT
    UNION ALL
    SELECT 'C dates', 'booking.PAYMENT_EVENT', 'LastAtUtc', COUNT(*), SUM(CASE WHEN LastAtUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(LastAtUtc), 120), CONVERT(CHAR(10), MAX(LastAtUtc), 120)
    FROM booking.PAYMENT_EVENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.PAYMENT_EVENT' AS note;
GO

IF OBJECT_ID(N'booking.GATEWAY_TEST', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.GATEWAY_TEST' AS table_name, 'CreatedAtUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAtUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAtUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAtUtc), 120) AS last_date
    FROM booking.GATEWAY_TEST;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.GATEWAY_TEST' AS note;
GO

-- Script 132 (dev branch only).
IF OBJECT_ID(N'booking.WEBSITE_FEEDBACK', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.WEBSITE_FEEDBACK' AS table_name, 'CreatedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedUtc), 120) AS last_date
    FROM booking.WEBSITE_FEEDBACK;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.WEBSITE_FEEDBACK' AS note;
GO

-- Script 133 (dev branch only): bookings sent to SIS.
IF OBJECT_ID(N'booking.SIS_BOOKING', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.SIS_BOOKING' AS table_name, 'CreatedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedUtc), 120) AS last_date
    FROM booking.SIS_BOOKING
    UNION ALL
    SELECT 'C dates', 'booking.SIS_BOOKING', 'PostedUtc', COUNT(*), SUM(CASE WHEN PostedUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(PostedUtc), 120), CONVERT(CHAR(10), MAX(PostedUtc), 120)
    FROM booking.SIS_BOOKING;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.SIS_BOOKING' AS note;
GO

IF OBJECT_ID(N'booking.SIS_BOOKING_PAYMENT', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'booking.SIS_BOOKING_PAYMENT' AS table_name, 'CreatedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedUtc), 120) AS last_date
    FROM booking.SIS_BOOKING_PAYMENT
    UNION ALL
    SELECT 'C dates', 'booking.SIS_BOOKING_PAYMENT', 'PostedUtc', COUNT(*), SUM(CASE WHEN PostedUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(PostedUtc), 120), CONVERT(CHAR(10), MAX(PostedUtc), 120)
    FROM booking.SIS_BOOKING_PAYMENT;
ELSE
    SELECT 'C dates' AS section, 'not in this database: booking.SIS_BOOKING_PAYMENT' AS note;
GO

-- Script 133 (dev branch only): every call to SIS.
IF OBJECT_ID(N'sis.SEND_LOG', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'sis.SEND_LOG' AS table_name, 'StartedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN StartedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(StartedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(StartedUtc), 120) AS last_date
    FROM sis.SEND_LOG;
ELSE
    SELECT 'C dates' AS section, 'not in this database: sis.SEND_LOG' AS note;
GO

-- The e-mail (and WhatsApp) outbox.
IF OBJECT_ID(N'core.EMAIL_OUTBOX', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'core.EMAIL_OUTBOX' AS table_name, 'CreatedUtc' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedUtc IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedUtc), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedUtc), 120) AS last_date
    FROM core.EMAIL_OUTBOX
    UNION ALL
    SELECT 'C dates', 'core.EMAIL_OUTBOX', 'SentUtc', COUNT(*), SUM(CASE WHEN SentUtc IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(SentUtc), 120), CONVERT(CHAR(10), MAX(SentUtc), 120)
    FROM core.EMAIL_OUTBOX;
ELSE
    SELECT 'C dates' AS section, 'not in this database: core.EMAIL_OUTBOX' AS note;
GO

IF OBJECT_ID(N'core.NOTIFICATION', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'core.NOTIFICATION' AS table_name, 'CreatedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAt), 120) AS last_date
    FROM core.NOTIFICATION
    UNION ALL
    SELECT 'C dates', 'core.NOTIFICATION', 'ReadAt', COUNT(*), SUM(CASE WHEN ReadAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ReadAt), 120), CONVERT(CHAR(10), MAX(ReadAt), 120)
    FROM core.NOTIFICATION;
ELSE
    SELECT 'C dates' AS section, 'not in this database: core.NOTIFICATION' AS note;
GO

IF OBJECT_ID(N'core.EXCHANGE_RATE', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'core.EXCHANGE_RATE' AS table_name, 'EffectiveDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN EffectiveDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(EffectiveDate), 120) AS first_date, CONVERT(CHAR(10), MAX(EffectiveDate), 120) AS last_date
    FROM core.EXCHANGE_RATE;
ELSE
    SELECT 'C dates' AS section, 'not in this database: core.EXCHANGE_RATE' AS note;
GO

IF OBJECT_ID(N'core.HOLIDAY', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'core.HOLIDAY' AS table_name, 'HolidayDate' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN HolidayDate IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(HolidayDate), 120) AS first_date, CONVERT(CHAR(10), MAX(HolidayDate), 120) AS last_date
    FROM core.HOLIDAY;
ELSE
    SELECT 'C dates' AS section, 'not in this database: core.HOLIDAY' AS note;
GO

IF OBJECT_ID(N'security.USER', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'security.USER' AS table_name, 'CreatedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAt), 120) AS last_date
    FROM security.[USER]
    UNION ALL
    SELECT 'C dates', 'security.USER', 'LastLoginAt', COUNT(*), SUM(CASE WHEN LastLoginAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(LastLoginAt), 120), CONVERT(CHAR(10), MAX(LastLoginAt), 120)
    FROM security.[USER]
    UNION ALL
    SELECT 'C dates', 'security.USER', 'PasswordChangedAt', COUNT(*), SUM(CASE WHEN PasswordChangedAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(PasswordChangedAt), 120), CONVERT(CHAR(10), MAX(PasswordChangedAt), 120)
    FROM security.[USER];
ELSE
    SELECT 'C dates' AS section, 'not in this database: security.USER' AS note;
GO

IF OBJECT_ID(N'security.REFRESH_TOKEN', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'security.REFRESH_TOKEN' AS table_name, 'CreatedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN CreatedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(CreatedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(CreatedAt), 120) AS last_date
    FROM security.REFRESH_TOKEN
    UNION ALL
    SELECT 'C dates', 'security.REFRESH_TOKEN', 'ExpiresAt', COUNT(*), SUM(CASE WHEN ExpiresAt IS NULL THEN 0 ELSE 1 END), CONVERT(CHAR(10), MIN(ExpiresAt), 120), CONVERT(CHAR(10), MAX(ExpiresAt), 120)
    FROM security.REFRESH_TOKEN;
ELSE
    SELECT 'C dates' AS section, 'not in this database: security.REFRESH_TOKEN' AS note;
GO

-- The Google sign-in gate log (script 97).
IF OBJECT_ID(N'security.GATE_SIGNIN_LOG', N'U') IS NOT NULL
    SELECT 'C dates' AS section, 'security.GATE_SIGNIN_LOG' AS table_name, 'AttemptedAt' AS column_name, COUNT(*) AS table_rows,
           SUM(CASE WHEN AttemptedAt IS NULL THEN 0 ELSE 1 END) AS rows_with_value, CONVERT(CHAR(10), MIN(AttemptedAt), 120) AS first_date, CONVERT(CHAR(10), MAX(AttemptedAt), 120) AS last_date
    FROM security.GATE_SIGNIN_LOG;
ELSE
    SELECT 'C dates' AS section, 'not in this database: security.GATE_SIGNIN_LOG' AS note;
GO

/* ---------------------------------------------------------------------------
   D. Counts per month, last 24 months (the month is taken from the stored value, no time zone shift)
   --------------------------------------------------------------------------- */

-- Bookings by the month of the day booked, by status and by where they were made.
IF OBJECT_ID(N'booking.BOOKING', N'U') IS NOT NULL
    SELECT 'D1 bookings' AS section, CONVERT(CHAR(7), b.BookDate, 126) AS month_booked, b.Status, b.Source,
           COUNT(*) AS bookings
    FROM booking.BOOKING b
    WHERE b.BookDate >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), b.BookDate, 126), b.Status, b.Source
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'D1 bookings' AS section, 'not in this database: booking.BOOKING' AS note;
GO

-- Payment lines of bookings by month paid, online or at the desk, payment or refund (no amounts).
IF OBJECT_ID(N'booking.BOOKING_PAYMENT', N'U') IS NOT NULL AND OBJECT_ID(N'booking.PAYMENT_METHOD', N'U') IS NOT NULL
    SELECT 'D2 booking payments' AS section, CONVERT(CHAR(7), p.PaidUtc, 126) AS month_paid,
           m.IsOnline AS online_method, p.IsRefund AS refund, COUNT(*) AS payment_lines,
           COUNT(DISTINCT p.BookingId) AS bookings
    FROM booking.BOOKING_PAYMENT p
    JOIN booking.PAYMENT_METHOD m ON m.PaymentMethodId = p.PaymentMethodId
    WHERE p.PaidUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), p.PaidUtc, 126), m.IsOnline, p.IsRefund
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'D2 booking payments' AS section, 'not in this database: booking.BOOKING_PAYMENT or booking.PAYMENT_METHOD' AS note;
GO

-- Payroll runs and their payslips by period, kind of run and status.
IF OBJECT_ID(N'payroll.PAYROLL_RUN', N'U') IS NOT NULL AND OBJECT_ID(N'payroll.PAYSLIP', N'U') IS NOT NULL
    SELECT 'D3 payroll' AS section, r.PeriodYearMonth AS period, r.RunType, r.Status,
           COUNT(DISTINCT r.PayrollRunId) AS runs, COUNT(s.PayslipId) AS payslips,
           SUM(CASE WHEN s.PaidAt IS NOT NULL THEN 1 ELSE 0 END) AS payslips_marked_paid
    FROM payroll.PAYROLL_RUN r
    LEFT JOIN payroll.PAYSLIP s ON s.PayrollRunId = r.PayrollRunId
    WHERE r.PeriodYearMonth >= CONVERT(CHAR(7), DATEADD(MONTH, -24, GETDATE()), 126)
    GROUP BY r.PeriodYearMonth, r.RunType, r.Status
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'D3 payroll' AS section, 'not in this database: payroll.PAYROLL_RUN or payroll.PAYSLIP' AS note;
GO

-- Punches by month and by the way they arrived.
IF OBJECT_ID(N'attendance.RAW_DEVICE_LOG', N'U') IS NOT NULL
    SELECT 'D4 punches' AS section, CONVERT(CHAR(7), l.PunchTimeUtc, 126) AS month_punched, l.Source,
           COUNT(*) AS punches, SUM(CASE WHEN l.EmployeeId IS NULL THEN 1 ELSE 0 END) AS without_employee,
           COUNT(DISTINCT l.DeviceId) AS devices, COUNT(DISTINCT l.EmployeeId) AS employees
    FROM attendance.RAW_DEVICE_LOG l
    WHERE l.PunchTimeUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), l.PunchTimeUtc, 126), l.Source
    ORDER BY 2, 3;
ELSE
    SELECT 'D4 punches' AS section, 'not in this database: attendance.RAW_DEVICE_LOG' AS note;
GO

-- Attendance days by month and status.
IF OBJECT_ID(N'attendance.ATTENDANCE_RECORD', N'U') IS NOT NULL
    SELECT 'D5 attendance days' AS section, CONVERT(CHAR(7), a.WorkDate, 126) AS month_worked, a.Status,
           COUNT(*) AS days, COUNT(DISTINCT a.EmployeeId) AS employees,
           SUM(CASE WHEN a.IsManual = 1 THEN 1 ELSE 0 END) AS manual_days
    FROM attendance.ATTENDANCE_RECORD a
    WHERE a.WorkDate >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), a.WorkDate, 126), a.Status
    ORDER BY 2, 3;
ELSE
    SELECT 'D5 attendance days' AS section, 'not in this database: attendance.ATTENDANCE_RECORD' AS note;
GO

-- Roster rows by month.
IF OBJECT_ID(N'attendance.SHIFT_ASSIGNMENT', N'U') IS NOT NULL
    SELECT 'D6 roster days' AS section, CONVERT(CHAR(7), r.WorkDate, 126) AS month_rostered, COUNT(*) AS roster_days,
           SUM(CASE WHEN r.IsRestDay = 1 THEN 1 ELSE 0 END) AS rest_days, COUNT(DISTINCT r.EmployeeId) AS employees
    FROM attendance.SHIFT_ASSIGNMENT r
    WHERE r.WorkDate >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), r.WorkDate, 126)
    ORDER BY 2;
ELSE
    SELECT 'D6 roster days' AS section, 'not in this database: attendance.SHIFT_ASSIGNMENT' AS note;
GO

-- Requests by month raised and by type (the type's code), with how they ended.
IF OBJECT_ID(N'workflow.REQUEST_INSTANCE', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.REQUEST_TYPE', N'U') IS NOT NULL
    SELECT 'D7 requests' AS section, CONVERT(CHAR(7), i.SubmittedAt, 126) AS month_raised, t.Code AS request_type,
           COUNT(*) AS requests,
           SUM(CASE WHEN i.Status = 'Approved' THEN 1 ELSE 0 END) AS approved,
           SUM(CASE WHEN i.Status = 'Rejected' THEN 1 ELSE 0 END) AS rejected,
           SUM(CASE WHEN i.Status = 'Cancelled' THEN 1 ELSE 0 END) AS cancelled,
           SUM(CASE WHEN i.Status IN ('Draft', 'Pending', 'OnHold') THEN 1 ELSE 0 END) AS still_open
    FROM workflow.REQUEST_INSTANCE i
    JOIN workflow.REQUEST_TYPE t ON t.RequestTypeId = i.RequestTypeId
    WHERE i.SubmittedAt >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), i.SubmittedAt, 126), t.Code
    ORDER BY 2, 3;
ELSE
    SELECT 'D7 requests' AS section, 'not in this database: workflow.REQUEST_INSTANCE or workflow.REQUEST_TYPE' AS note;
GO

-- Messages of the outbox by month and status.
IF OBJECT_ID(N'core.EMAIL_OUTBOX', N'U') IS NOT NULL
    SELECT 'D8 outbox' AS section, CONVERT(CHAR(7), o.CreatedUtc, 126) AS month_queued, o.Status, COUNT(*) AS messages
    FROM core.EMAIL_OUTBOX o
    WHERE o.CreatedUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), o.CreatedUtc, 126), o.Status
    ORDER BY 2, 3;
ELSE
    SELECT 'D8 outbox' AS section, 'not in this database: core.EMAIL_OUTBOX' AS note;
GO

-- The same by channel, kind and sending account (codes such as Email / WhatsApp, Booking). These three columns
-- are in no numbered script (the stand-in infers them from the code), so this section is the one most likely to
-- fail on production: then it says which column name is wrong.
IF OBJECT_ID(N'core.EMAIL_OUTBOX', N'U') IS NOT NULL
    SELECT 'D9 outbox by channel' AS section, CONVERT(CHAR(7), o.CreatedUtc, 126) AS month_queued, o.Channel, o.MailKind,
           o.SmtpAccount, COUNT(*) AS messages
    FROM core.EMAIL_OUTBOX o
    WHERE o.CreatedUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), o.CreatedUtc, 126), o.Channel, o.MailKind, o.SmtpAccount
    ORDER BY 2, 3, 4, 5;
ELSE
    SELECT 'D9 outbox by channel' AS section, 'not in this database: core.EMAIL_OUTBOX' AS note;
GO

-- Script 127: attempts to post a payroll run to SIS.
IF OBJECT_ID(N'payroll.SIS_POSTING', N'U') IS NOT NULL
    SELECT 'D10 payroll postings to SIS' AS section, CONVERT(CHAR(7), p.StartedAtUtc, 126) AS month_started, p.Status,
           p.[Trigger] AS started_by, COUNT(*) AS attempts, COUNT(DISTINCT p.PayrollRunId) AS runs
    FROM payroll.SIS_POSTING p
    WHERE p.StartedAtUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), p.StartedAtUtc, 126), p.Status, p.[Trigger]
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'D10 payroll postings to SIS' AS section, 'not in this database: payroll.SIS_POSTING' AS note;
GO

-- Script 133 (dev branch only): every call to SIS by kind and outcome.
IF OBJECT_ID(N'sis.SEND_LOG', N'U') IS NOT NULL
    SELECT 'D11 calls to SIS' AS section, CONVERT(CHAR(7), g.StartedUtc, 126) AS month_started, g.Kind, g.Outcome,
           g.DryRun, COUNT(*) AS calls
    FROM sis.SEND_LOG g
    WHERE g.StartedUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), g.StartedUtc, 126), g.Kind, g.Outcome, g.DryRun
    ORDER BY 2, 3, 4, 5;
ELSE
    SELECT 'D11 calls to SIS' AS section, 'not in this database: sis.SEND_LOG' AS note;
GO

-- Script 133 (dev branch only).
IF OBJECT_ID(N'booking.SIS_BOOKING', N'U') IS NOT NULL
    SELECT 'D12 bookings sent to SIS' AS section, CONVERT(CHAR(7), b.CreatedUtc, 126) AS month_queued, b.State,
           b.CancelState, COUNT(*) AS bookings
    FROM booking.SIS_BOOKING b
    WHERE b.CreatedUtc >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), b.CreatedUtc, 126), b.State, b.CancelState
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'D12 bookings sent to SIS' AS section, 'not in this database: booking.SIS_BOOKING' AS note;
GO

-- Script 97: attempts at the Google sign-in gate by outcome.
IF OBJECT_ID(N'security.GATE_SIGNIN_LOG', N'U') IS NOT NULL
    SELECT 'D13 sign-ins through the gate' AS section, CONVERT(CHAR(7), g.AttemptedAt, 126) AS month_tried, g.Outcome,
           COUNT(*) AS attempts
    FROM security.GATE_SIGNIN_LOG g
    WHERE g.AttemptedAt >= DATEADD(MONTH, DATEDIFF(MONTH, 0, GETDATE()) - 24, 0)
    GROUP BY CONVERT(CHAR(7), g.AttemptedAt, 126), g.Outcome
    ORDER BY 2, 3;
ELSE
    SELECT 'D13 sign-ins through the gate' AS section, 'not in this database: security.GATE_SIGNIN_LOG' AS note;
GO

/* ---------------------------------------------------------------------------
   E. How many of each thing
   --------------------------------------------------------------------------- */

-- Employees by state. There is no status column: deleted is the IsDeleted flag, left is a termination date.
IF OBJECT_ID(N'hr.EMPLOYEE', N'U') IS NOT NULL
    SELECT 'E1 employees' AS section, COUNT(*) AS all_rows,
           SUM(CASE WHEN e.IsDeleted = 1 THEN 1 ELSE 0 END) AS deleted,
           SUM(CASE WHEN e.IsDeleted = 0 AND e.TerminationDate IS NULL THEN 1 ELSE 0 END) AS active,
           SUM(CASE WHEN e.IsDeleted = 0 AND e.TerminationDate > CAST(GETDATE() AS DATE) THEN 1 ELSE 0 END) AS leaving_later,
           SUM(CASE WHEN e.IsDeleted = 0 AND e.TerminationDate <= CAST(GETDATE() AS DATE) THEN 1 ELSE 0 END) AS left_already,
           SUM(CASE WHEN e.UserId IS NOT NULL THEN 1 ELSE 0 END) AS with_a_user_account,
           SUM(CASE WHEN ISNULL(e.NationalId, '') <> '' THEN 1 ELSE 0 END) AS with_national_id,
           SUM(CASE WHEN ISNULL(e.NssfNumber, '') <> '' THEN 1 ELSE 0 END) AS with_nssf_number,
           COUNT(DISTINCT e.BranchId) AS branches_used, COUNT(DISTINCT e.DepartmentId) AS departments_used,
           COUNT(DISTINCT e.PositionId) AS positions_used
    FROM hr.EMPLOYEE e;
ELSE
    SELECT 'E1 employees' AS section, 'not in this database: hr.EMPLOYEE' AS note;
GO

-- Columns of scripts 51, 97 and 124 and two the stand-in infers (PreferredLanguage, ReportsToEmployeeId).
IF OBJECT_ID(N'hr.EMPLOYEE', N'U') IS NOT NULL
    SELECT 'E2 employees, newer columns' AS section,
           SUM(CASE WHEN ISNULL(e.Email, '') <> '' THEN 1 ELSE 0 END) AS with_email,
           SUM(CASE WHEN ISNULL(e.PhoneNumber, '') <> '' THEN 1 ELSE 0 END) AS with_phone,
           SUM(CASE WHEN e.GoogleSignInBlocked = 1 THEN 1 ELSE 0 END) AS google_sign_in_blocked,
           SUM(CASE WHEN e.IsExempt = 1 THEN 1 ELSE 0 END) AS exempt,
           SUM(CASE WHEN e.PreferredLanguage = 'ar' THEN 1 ELSE 0 END) AS prefer_arabic,
           SUM(CASE WHEN e.ReportsToEmployeeId IS NOT NULL THEN 1 ELSE 0 END) AS with_a_manager
    FROM hr.EMPLOYEE e
    WHERE e.IsDeleted = 0;
ELSE
    SELECT 'E2 employees, newer columns' AS section, 'not in this database: hr.EMPLOYEE' AS note;
GO

-- Active employees per branch id and approval tier (ids only, no names).
IF OBJECT_ID(N'hr.EMPLOYEE', N'U') IS NOT NULL
    SELECT 'E3 employees by branch and tier' AS section, e.BranchId, e.ApprovalTier, COUNT(*) AS employees
    FROM hr.EMPLOYEE e
    WHERE e.IsDeleted = 0 AND e.TerminationDate IS NULL
    GROUP BY e.BranchId, e.ApprovalTier
    ORDER BY 2, 3;
ELSE
    SELECT 'E3 employees by branch and tier' AS section, 'not in this database: hr.EMPLOYEE' AS note;
GO

-- User accounts.
IF OBJECT_ID(N'security.USER', N'U') IS NOT NULL AND OBJECT_ID(N'hr.EMPLOYEE', N'U') IS NOT NULL
    SELECT 'E4 users' AS section, COUNT(*) AS all_users,
           SUM(CASE WHEN u.IsActive = 1 THEN 1 ELSE 0 END) AS active,
           SUM(CASE WHEN u.IsActive = 0 THEN 1 ELSE 0 END) AS inactive,
           SUM(CASE WHEN u.LockoutEnd > SYSUTCDATETIME() THEN 1 ELSE 0 END) AS locked_now,
           SUM(CASE WHEN u.LastLoginAt IS NULL THEN 1 ELSE 0 END) AS never_signed_in,
           SUM(CASE WHEN u.LastLoginAt >= DATEADD(DAY, -30, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS signed_in_last_30_days,
           SUM(CASE WHEN u.LastLoginAt >= DATEADD(DAY, -90, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS signed_in_last_90_days,
           SUM(CASE WHEN e.UserId IS NULL THEN 1 ELSE 0 END) AS without_an_employee,
           MIN(u.UserId) AS lowest_id, MAX(u.UserId) AS highest_id
    FROM security.[USER] u
    LEFT JOIN (SELECT DISTINCT x.UserId FROM hr.EMPLOYEE x WHERE x.UserId IS NOT NULL) e ON e.UserId = u.UserId;
ELSE
    SELECT 'E4 users' AS section, 'not in this database: security.USER or hr.EMPLOYEE' AS note;
GO

-- Roles with their number of users and permissions. Only the role names the repository's scripts use are
-- printed; any other name is masked.
IF OBJECT_ID(N'security.ROLE', N'U') IS NOT NULL AND OBJECT_ID(N'security.USER_ROLE', N'U') IS NOT NULL AND OBJECT_ID(N'security.ROLE_PERMISSION', N'U') IS NOT NULL
    SELECT 'E5 roles' AS section, r.RoleId,
           CASE WHEN r.Name IN (N'Admin', N'Owner', N'HR', N'Manager', N'Employee', N'OperationsManager', N'General Manager')
                THEN r.Name ELSE N'(a role the scripts do not name)' END AS role_name,
           r.IsSystem,
           (SELECT COUNT(*) FROM security.USER_ROLE ur WHERE ur.RoleId = r.RoleId) AS users,
           (SELECT COUNT(*) FROM security.ROLE_PERMISSION rp WHERE rp.RoleId = r.RoleId) AS permissions
    FROM security.ROLE r
    ORDER BY r.RoleId;
ELSE
    SELECT 'E5 roles' AS section, 'not in this database: security.ROLE or security.USER_ROLE or security.ROLE_PERMISSION' AS note;
GO

-- Permission codes per module (the codes themselves are in area SECURITY).
IF OBJECT_ID(N'security.PERMISSION', N'U') IS NOT NULL
    SELECT 'E6 permissions' AS section, p.Module, COUNT(*) AS permission_codes
    FROM security.PERMISSION p
    GROUP BY p.Module
    ORDER BY 2;
ELSE
    SELECT 'E6 permissions' AS section, 'not in this database: security.PERMISSION' AS note;
GO

IF OBJECT_ID(N'hr.BRANCH', N'U') IS NOT NULL AND OBJECT_ID(N'hr.DEPARTMENT', N'U') IS NOT NULL AND OBJECT_ID(N'hr.POSITION', N'U') IS NOT NULL
    SELECT 'E7 branches' AS section, COUNT(*) AS all_rows, SUM(CASE WHEN b.IsActive = 1 THEN 1 ELSE 0 END) AS active,
           SUM(CASE WHEN b.ManagerEmployeeId IS NOT NULL THEN 1 ELSE 0 END) AS with_a_manager
    FROM hr.BRANCH b
    UNION ALL
    SELECT 'E7 departments', COUNT(*), SUM(CASE WHEN d.IsActive = 1 THEN 1 ELSE 0 END), NULL
    FROM hr.DEPARTMENT d
    UNION ALL
    SELECT 'E7 positions', COUNT(*), SUM(CASE WHEN p.IsActive = 1 THEN 1 ELSE 0 END), NULL
    FROM hr.POSITION p;
ELSE
    SELECT 'E7 branches, departments, positions' AS section, 'not in this database: hr.BRANCH or hr.DEPARTMENT or hr.POSITION' AS note;
GO

-- Fingerprint terminals per branch id (no serial numbers).
IF OBJECT_ID(N'attendance.DEVICE', N'U') IS NOT NULL
    SELECT 'E8 devices' AS section, d.BranchId, COUNT(*) AS devices,
           SUM(CASE WHEN d.IsActive = 1 THEN 1 ELSE 0 END) AS active,
           SUM(CASE WHEN d.ApiKeyHash IS NOT NULL THEN 1 ELSE 0 END) AS with_a_key,
           SUM(CASE WHEN d.LastSyncUtc >= DATEADD(DAY, -7, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS heard_from_last_7_days
    FROM attendance.DEVICE d
    GROUP BY d.BranchId
    ORDER BY 2;
ELSE
    SELECT 'E8 devices' AS section, 'not in this database: attendance.DEVICE' AS note;
GO

-- The pull columns are in no numbered script (the stand-in infers them from the code).
IF OBJECT_ID(N'attendance.DEVICE', N'U') IS NOT NULL
    SELECT 'E9 devices read by the server' AS section, COUNT(*) AS devices,
           SUM(CASE WHEN d.PullEnabled = 1 THEN 1 ELSE 0 END) AS pull_switched_on,
           SUM(CASE WHEN d.LastPullUtc >= DATEADD(DAY, -7, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS pulled_last_7_days,
           SUM(CASE WHEN d.LastPushUtc >= DATEADD(DAY, -7, SYSUTCDATETIME()) THEN 1 ELSE 0 END) AS pushed_last_7_days
    FROM attendance.DEVICE d;
ELSE
    SELECT 'E9 devices read by the server' AS section, 'not in this database: attendance.DEVICE' AS note;
GO

-- Device PINs: a PIN is unique per device only, so the last figure says whether one PIN means two people.
IF OBJECT_ID(N'attendance.EMPLOYEE_DEVICE', N'U') IS NOT NULL
    SELECT 'E10 enrolments' AS section, COUNT(*) AS enrolments, COUNT(DISTINCT x.EmployeeId) AS employees,
           COUNT(DISTINCT x.DeviceId) AS devices, COUNT(DISTINCT x.EnrollPin) AS different_pins,
           (SELECT COUNT(*) FROM (SELECT y.EnrollPin FROM attendance.EMPLOYEE_DEVICE y
                                   GROUP BY y.EnrollPin HAVING COUNT(DISTINCT y.EmployeeId) > 1) z) AS pins_used_by_more_than_one_employee
    FROM attendance.EMPLOYEE_DEVICE x;
ELSE
    SELECT 'E10 enrolments' AS section, 'not in this database: attendance.EMPLOYEE_DEVICE' AS note;
GO

-- Rooms by their code (the code is the room's key towards the website).
IF OBJECT_ID(N'booking.ROOM', N'U') IS NOT NULL AND OBJECT_ID(N'booking.BOOKING', N'U') IS NOT NULL
    SELECT 'E11 rooms' AS section, r.RoomId, r.Code, r.IsActive, r.CurrencyCode,
           (SELECT COUNT(*) FROM booking.BOOKING b WHERE b.RoomId = r.RoomId) AS bookings
    FROM booking.ROOM r
    ORDER BY r.RoomId;
ELSE
    SELECT 'E11 rooms' AS section, 'not in this database: booking.ROOM or booking.BOOKING' AS note;
GO

-- Payment methods of bookings. Only the names the code itself uses or gives as examples are printed.
IF OBJECT_ID(N'booking.PAYMENT_METHOD', N'U') IS NOT NULL AND OBJECT_ID(N'booking.BOOKING_PAYMENT', N'U') IS NOT NULL
    SELECT 'E12 payment methods' AS section, m.PaymentMethodId,
           CASE WHEN m.Name IN (N'Card (MPGS)', N'Whish', N'Cash', N'Card', N'OMT')
                THEN m.Name ELSE N'(another name)' END AS method_name,
           m.IsOnline, m.IsActive,
           (SELECT COUNT(*) FROM booking.BOOKING_PAYMENT p WHERE p.PaymentMethodId = m.PaymentMethodId) AS payment_lines
    FROM booking.PAYMENT_METHOD m
    ORDER BY m.PaymentMethodId;
ELSE
    SELECT 'E12 payment methods' AS section, 'not in this database: booking.PAYMENT_METHOD or booking.BOOKING_PAYMENT' AS note;
GO

-- Request types by code, with their workflow versions and the number of requests ever raised.
IF OBJECT_ID(N'workflow.REQUEST_TYPE', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.WORKFLOW_DEFINITION', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.REQUEST_INSTANCE', N'U') IS NOT NULL
    SELECT 'E13 request types' AS section, t.RequestTypeId, t.Code, t.IsActive,
           (SELECT COUNT(*) FROM workflow.WORKFLOW_DEFINITION d WHERE d.RequestTypeId = t.RequestTypeId) AS workflow_versions,
           (SELECT COUNT(*) FROM workflow.WORKFLOW_DEFINITION d
             WHERE d.RequestTypeId = t.RequestTypeId AND d.Status = 'Published') AS published,
           (SELECT COUNT(*) FROM workflow.REQUEST_INSTANCE i WHERE i.RequestTypeId = t.RequestTypeId) AS requests
    FROM workflow.REQUEST_TYPE t
    ORDER BY t.RequestTypeId;
ELSE
    SELECT 'E13 request types' AS section, 'not in this database: workflow.REQUEST_TYPE or workflow.WORKFLOW_DEFINITION or workflow.REQUEST_INSTANCE' AS note;
GO

IF OBJECT_ID(N'attendance.ROSTER_MONTH', N'U') IS NOT NULL
    SELECT 'E14 roster months' AS section, m.Status, COUNT(*) AS branch_months, COUNT(DISTINCT m.BranchId) AS branches,
           CONVERT(CHAR(7), MIN(m.MonthDate), 126) AS first_month, CONVERT(CHAR(7), MAX(m.MonthDate), 126) AS last_month
    FROM attendance.ROSTER_MONTH m
    GROUP BY m.Status
    ORDER BY 2;
ELSE
    SELECT 'E14 roster months' AS section, 'not in this database: attendance.ROSTER_MONTH' AS note;
GO

-- Salary component types by category and system code (no names, no amounts). SystemCode is from script 103.
IF OBJECT_ID(N'hr.COMPONENT_TYPE', N'U') IS NOT NULL AND OBJECT_ID(N'hr.SALARY_COMPONENT', N'U') IS NOT NULL
    SELECT 'E15 salary component types' AS section, c.ComponentTypeId, c.Category, c.Sign, c.IsActive, c.SystemCode,
           (SELECT COUNT(*) FROM hr.SALARY_COMPONENT s WHERE s.ComponentTypeId = c.ComponentTypeId) AS salary_rows
    FROM hr.COMPONENT_TYPE c
    ORDER BY c.ComponentTypeId;
ELSE
    SELECT 'E15 salary component types' AS section, 'not in this database: hr.COMPONENT_TYPE or hr.SALARY_COMPONENT' AS note;
GO

-- In which currencies salaries are kept (counts only).
IF OBJECT_ID(N'hr.SALARY_COMPONENT', N'U') IS NOT NULL
    SELECT 'E16 salary rows by currency' AS section, s.CurrencyCode, COUNT(*) AS salary_rows,
           COUNT(DISTINCT s.EmployeeId) AS employees,
           SUM(CASE WHEN s.EffectiveTo IS NULL THEN 1 ELSE 0 END) AS open_ended_rows
    FROM hr.SALARY_COMPONENT s
    GROUP BY s.CurrencyCode
    ORDER BY 2;
ELSE
    SELECT 'E16 salary rows by currency' AS section, 'not in this database: hr.SALARY_COMPONENT' AS note;
GO

-- Currency codes and how many exchange rates exist for each (no rate is printed).
IF OBJECT_ID(N'core.CURRENCY', N'U') IS NOT NULL AND OBJECT_ID(N'core.EXCHANGE_RATE', N'U') IS NOT NULL
    SELECT 'E17 currencies and rates' AS section, c.CurrencyCode, c.DecimalPlaces,
           (SELECT COUNT(*) FROM core.EXCHANGE_RATE x WHERE x.FromCurrency = c.CurrencyCode) AS rates_from,
           (SELECT COUNT(*) FROM core.EXCHANGE_RATE x WHERE x.ToCurrency = c.CurrencyCode) AS rates_to,
           (SELECT CONVERT(CHAR(10), MAX(x.EffectiveDate), 120) FROM core.EXCHANGE_RATE x
             WHERE x.FromCurrency = c.CurrencyCode OR x.ToCurrency = c.CurrencyCode) AS last_rate_date
    FROM core.CURRENCY c
    ORDER BY c.CurrencyCode;
ELSE
    SELECT 'E17 currencies and rates' AS section, 'not in this database: core.CURRENCY or core.EXCHANGE_RATE' AS note;
GO

IF OBJECT_ID(N'core.EXCHANGE_RATE', N'U') IS NOT NULL
    SELECT 'E18 rate types' AS section, x.FromCurrency, x.ToCurrency, x.RateType, COUNT(*) AS rates,
           CONVERT(CHAR(10), MIN(x.EffectiveDate), 120) AS first_date, CONVERT(CHAR(10), MAX(x.EffectiveDate), 120) AS last_date
    FROM core.EXCHANGE_RATE x
    GROUP BY x.FromCurrency, x.ToCurrency, x.RateType
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'E18 rate types' AS section, 'not in this database: core.EXCHANGE_RATE' AS note;
GO

-- Bookings by currency; how many guests there are at most (different phone numbers, the only key a guest has).
IF OBJECT_ID(N'booking.BOOKING', N'U') IS NOT NULL
    SELECT 'E19 bookings by currency and deposit' AS section, b.CurrencyCode, COUNT(*) AS bookings,
           SUM(CASE WHEN b.DepositDue > 0 THEN 1 ELSE 0 END) AS with_a_deposit,
           SUM(CASE WHEN ISNULL(b.GuestEmail, '') <> '' THEN 1 ELSE 0 END) AS with_guest_email,
           COUNT(DISTINCT b.GuestPhone) AS different_guest_phones,
           SUM(CASE WHEN b.BookingRef IS NULL THEN 1 ELSE 0 END) AS without_a_reference
    FROM booking.BOOKING b
    GROUP BY b.CurrencyCode
    ORDER BY 2;
ELSE
    SELECT 'E19 bookings by currency and deposit' AS section, 'not in this database: booking.BOOKING' AS note;
GO

-- Script 127: how many HRMS branches are mapped to a SIS branch.
IF OBJECT_ID(N'payroll.SIS_BRANCH_MAP', N'U') IS NOT NULL AND OBJECT_ID(N'hr.BRANCH', N'U') IS NOT NULL
    SELECT 'E20 SIS branch map' AS section, COUNT(*) AS branches,
           SUM(CASE WHEN m.BranchId IS NOT NULL THEN 1 ELSE 0 END) AS mapped_to_a_sis_branch,
           COUNT(DISTINCT m.SisBranchId) AS different_sis_branches
    FROM hr.BRANCH b
    LEFT JOIN payroll.SIS_BRANCH_MAP m ON m.BranchId = b.BranchId;
ELSE
    SELECT 'E20 SIS branch map' AS section, 'not in this database: payroll.SIS_BRANCH_MAP or hr.BRANCH' AS note;
GO

/* ---------------------------------------------------------------------------
   F. The volume of uploaded files
   --------------------------------------------------------------------------- */

-- Employee documents are FILES ON DISK (the folder of Storage:DocumentsPath); the database keeps a row per file
-- with the size the upload recorded. A row not in the upload form (<employee id>/<file>) points somewhere else.
-- The truth on disk is the folder's own size, measured on the VM.
IF OBJECT_ID(N'hr.DOCUMENT', N'U') IS NOT NULL
    SELECT 'F1 employee documents' AS section, COUNT(*) AS documents, COUNT(DISTINCT d.EmployeeId) AS employees,
           CAST(ISNULL(SUM(CAST(d.SizeBytes AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS recorded_mb,
           MAX(d.SizeBytes) AS largest_bytes,
           SUM(CASE WHEN d.StoragePath LIKE CAST(d.EmployeeId AS VARCHAR(12)) + '/%' THEN 0 ELSE 1 END) AS rows_not_in_the_upload_form
    FROM hr.DOCUMENT d;
ELSE
    SELECT 'F1 employee documents' AS section, 'not in this database: hr.DOCUMENT' AS note;
GO

IF OBJECT_ID(N'hr.DOCUMENT', N'U') IS NOT NULL
    SELECT 'F2 employee documents by type and year' AS section, YEAR(d.UploadedUtc) AS year_uploaded,
           LOWER(d.ContentType) AS content_type, COUNT(*) AS documents,
           CAST(ISNULL(SUM(CAST(d.SizeBytes AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS recorded_mb
    FROM hr.DOCUMENT d
    GROUP BY YEAR(d.UploadedUtc), LOWER(d.ContentType)
    ORDER BY 2, 3;
ELSE
    SELECT 'F2 employee documents by type and year' AS section, 'not in this database: hr.DOCUMENT' AS note;
GO

-- Attachments of requests are kept IN THE DATABASE (FileBytes); ByteSize is their recorded size.
IF OBJECT_ID(N'workflow.REQUEST_ATTACHMENT', N'U') IS NOT NULL
    SELECT 'F3 request attachments' AS section, COUNT(*) AS attachments,
           COUNT(DISTINCT a.RequestInstanceId) AS requests,
           CAST(ISNULL(SUM(CAST(a.ByteSize AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS mb,
           MAX(a.ByteSize) AS largest_bytes
    FROM workflow.REQUEST_ATTACHMENT a;
ELSE
    SELECT 'F3 request attachments' AS section, 'not in this database: workflow.REQUEST_ATTACHMENT' AS note;
GO

IF OBJECT_ID(N'workflow.REQUEST_ATTACHMENT', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.REQUEST_INSTANCE', N'U') IS NOT NULL AND OBJECT_ID(N'workflow.REQUEST_TYPE', N'U') IS NOT NULL
    SELECT 'F4 request attachments by type' AS section, YEAR(a.UploadedAt) AS year_uploaded, t.Code AS request_type,
           LOWER(a.ContentType) AS content_type, COUNT(*) AS attachments,
           CAST(ISNULL(SUM(CAST(a.ByteSize AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS mb
    FROM workflow.REQUEST_ATTACHMENT a
    JOIN workflow.REQUEST_INSTANCE i ON i.RequestInstanceId = a.RequestInstanceId
    JOIN workflow.REQUEST_TYPE t ON t.RequestTypeId = i.RequestTypeId
    GROUP BY YEAR(a.UploadedAt), t.Code, LOWER(a.ContentType)
    ORDER BY 2, 3, 4;
ELSE
    SELECT 'F4 request attachments by type, year and request type' AS section, 'not in this database: workflow.REQUEST_ATTACHMENT or workflow.REQUEST_INSTANCE or workflow.REQUEST_TYPE' AS note;
GO

-- One signature image per user, in the database.
IF OBJECT_ID(N'security.USER_SIGNATURE', N'U') IS NOT NULL
    SELECT 'F5 signature images of users' AS section, LOWER(s.ContentType) AS content_type, COUNT(*) AS signatures,
           CAST(ISNULL(SUM(CAST(s.ByteSize AS BIGINT)), 0) / 1024.0 AS DECIMAL(12, 1)) AS kb, MAX(s.ByteSize) AS largest_bytes
    FROM security.USER_SIGNATURE s
    GROUP BY LOWER(s.ContentType)
    ORDER BY 2;
ELSE
    SELECT 'F5 signature images of users' AS section, 'not in this database: security.USER_SIGNATURE' AS note;
GO

-- Every signed step keeps its own copy of the signature image (a column the stand-in infers from the code).
IF OBJECT_ID(N'workflow.WORKFLOW_SIGNATURE', N'U') IS NOT NULL
    SELECT 'F6 signature copies on signed steps' AS section, COUNT(*) AS signature_rows,
           SUM(CASE WHEN g.SignatureImage IS NOT NULL THEN 1 ELSE 0 END) AS with_an_image,
           CAST(ISNULL(SUM(CAST(DATALENGTH(g.SignatureImage) AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS mb
    FROM workflow.WORKFLOW_SIGNATURE g;
ELSE
    SELECT 'F6 signature copies on signed steps' AS section, 'not in this database: workflow.WORKFLOW_SIGNATURE' AS note;
GO

-- Script 115: the one recipe book (its text with small pictures inside) and its page / label scans.
IF OBJECT_ID(N'core.PREP_BOOK', N'U') IS NOT NULL AND OBJECT_ID(N'core.PREP_BOOK_SCAN', N'U') IS NOT NULL
    SELECT 'F7 recipe book' AS section, 'book' AS part, COUNT(*) AS pieces,
           CAST(ISNULL(SUM(CAST(DATALENGTH(b.Json) AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS mb,
           CONVERT(CHAR(10), MAX(b.UploadedAtUtc), 120) AS last_upload
    FROM core.PREP_BOOK b
    UNION ALL
    SELECT 'F7 recipe book', s.Kind, COUNT(*),
           CAST(ISNULL(SUM(CAST(DATALENGTH(s.Bytes) AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)), NULL
    FROM core.PREP_BOOK_SCAN s
    GROUP BY s.Kind;
ELSE
    SELECT 'F7 recipe book' AS section, 'not in this database: core.PREP_BOOK or core.PREP_BOOK_SCAN' AS note;
GO

-- The Excel file of an attendance import is not kept; its rows are (RawJson).
IF OBJECT_ID(N'attendance.ATTENDANCE_IMPORT_BATCH', N'U') IS NOT NULL
    SELECT 'F8 attendance imports' AS section, b.Status, COUNT(*) AS imports, SUM(b.[RowCount]) AS file_rows,
           CAST(ISNULL(SUM(CAST(DATALENGTH(b.RawJson) AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS kept_copy_mb
    FROM attendance.ATTENDANCE_IMPORT_BATCH b
    GROUP BY b.Status
    ORDER BY 2;
ELSE
    SELECT 'F8 attendance imports' AS section, 'not in this database: attendance.ATTENDANCE_IMPORT_BATCH' AS note;
GO

-- Not files, but the largest texts: message bodies and, with script 133, the calls to SIS.
IF OBJECT_ID(N'core.EMAIL_OUTBOX', N'U') IS NOT NULL
    SELECT 'F9 long texts: outbox' AS section, COUNT(*) AS messages,
           CAST(ISNULL(SUM(CAST(DATALENGTH(o.Body) AS BIGINT)), 0) / 1048576.0 AS DECIMAL(12, 2)) AS bodies_mb
    FROM core.EMAIL_OUTBOX o;
ELSE
    SELECT 'F9 long texts: outbox' AS section, 'not in this database: core.EMAIL_OUTBOX' AS note;
GO

-- Script 133 (dev branch only).
IF OBJECT_ID(N'sis.SEND_LOG', N'U') IS NOT NULL
    SELECT 'F10 long texts: calls to SIS' AS section, COUNT(*) AS calls,
           CAST(ISNULL(SUM(CAST(DATALENGTH(g.RequestJson) AS BIGINT) + CAST(ISNULL(DATALENGTH(g.ResponseJson), 0) AS BIGINT)), 0)
                / 1048576.0 AS DECIMAL(12, 2)) AS request_and_answer_mb
    FROM sis.SEND_LOG g;
ELSE
    SELECT 'F10 long texts: calls to SIS' AS section, 'not in this database: sis.SEND_LOG' AS note;
GO

/* ---------------------------------------------------------------------------
   G. Which switches are on (never a value)
   --------------------------------------------------------------------------- */

-- The on / off settings of core.SETTING (data type bool), read with the words the code accepts
-- (1 / true / yes / on, 0 / false / no / off). A key that is absent takes its reader's default.
IF OBJECT_ID(N'core.SETTING', N'U') IS NOT NULL
    SELECT 'G1 switches' AS section, s.SettingKey,
           CASE WHEN LOWER(LTRIM(RTRIM(s.SettingValue))) IN ('1', 'true', 'yes', 'on') THEN 'on'
                WHEN LOWER(LTRIM(RTRIM(s.SettingValue))) IN ('0', 'false', 'no', 'off') THEN 'off'
                ELSE 'neither on nor off' END AS switch,
           CONVERT(CHAR(10), s.ModifiedAt, 120) AS last_changed
    FROM core.SETTING s
    WHERE s.DataType = 'bool'
    ORDER BY s.SettingKey;
ELSE
    SELECT 'G1 switches' AS section, 'not in this database: core.SETTING' AS note;
GO

-- Every setting key with its data type and whether it is filled or empty. NO VALUE IS PRINTED.
IF OBJECT_ID(N'core.SETTING', N'U') IS NOT NULL
    SELECT 'G2 setting keys' AS section, s.SettingKey, s.DataType,
           CASE WHEN LTRIM(RTRIM(ISNULL(s.SettingValue, ''))) = '' THEN 'empty' ELSE 'filled' END AS state,
           CONVERT(CHAR(10), s.ModifiedAt, 120) AS last_changed
    FROM core.SETTING s
    ORDER BY s.SettingKey;
ELSE
    SELECT 'G2 setting keys' AS section, 'not in this database: core.SETTING' AS note;
GO

-- Script 127: the link to SIS. Only whether each part is filled, and two codes (payment type, date rule).
IF OBJECT_ID(N'payroll.SIS_LINK', N'U') IS NOT NULL
    SELECT 'G3 SIS link' AS section, l.Enabled AS link_switched_on,
           CASE WHEN ISNULL(l.BaseUrl, '') = '' THEN 'empty' ELSE 'filled' END AS address,
           CASE WHEN ISNULL(l.CompanyRef, '') = '' THEN 'empty' ELSE 'filled' END AS company,
           CASE WHEN l.CredentialsCipher IS NULL THEN 'none' ELSE 'saved' END AS sign_in,
           CASE WHEN ISNULL(l.DatabaseKey, '') = '' THEN 'empty' ELSE 'filled' END AS database_key,
           CASE WHEN l.SignInRefusedAtUtc IS NULL THEN 'no' ELSE 'yes' END AS sign_in_refused,
           l.PaymentType, l.DateRule, CONVERT(CHAR(10), l.ModifiedAtUtc, 120) AS last_changed
    FROM payroll.SIS_LINK l;
ELSE
    SELECT 'G3 SIS link' AS section, 'not in this database: payroll.SIS_LINK' AS note;
GO

-- Script 133 (dev branch only).
IF OBJECT_ID(N'sis.SETTINGS', N'U') IS NOT NULL
    SELECT 'G4 bookings to SIS' AS section, s.BookingsOn AS bookings_switched_on,
           CONVERT(CHAR(10), s.BookingsFromDate, 120) AS bookings_from_date,
           CASE WHEN s.BookingsBranchId IS NULL THEN 'none' ELSE 'chosen' END AS bookings_branch,
           CONVERT(CHAR(10), s.LinkSinceUtc, 120) AS link_since, CONVERT(CHAR(10), s.InstalledAtUtc, 120) AS installed
    FROM sis.SETTINGS s;
ELSE
    SELECT 'G4 bookings to SIS' AS section, 'not in this database: sis.SETTINGS' AS note;
GO

-- Script 119: each online payment gateway, the mode in use (test / live / none) and whether keys are saved.
-- The keys themselves are encrypted and are not read.
IF OBJECT_ID(N'booking.GATEWAY', N'U') IS NOT NULL AND OBJECT_ID(N'booking.GATEWAY_CONFIG', N'U') IS NOT NULL
    SELECT 'G5 payment gateways' AS section, g.Gateway, g.ActiveMode,
           (SELECT COUNT(*) FROM booking.GATEWAY_CONFIG c WHERE c.Gateway = g.Gateway AND c.Mode = 'test') AS test_keys_saved,
           (SELECT COUNT(*) FROM booking.GATEWAY_CONFIG c WHERE c.Gateway = g.Gateway AND c.Mode = 'live') AS live_keys_saved,
           CONVERT(CHAR(10), g.ModifiedAtUtc, 120) AS last_changed
    FROM booking.GATEWAY g
    ORDER BY g.Gateway;
ELSE
    SELECT 'G5 payment gateways' AS section, 'not in this database: booking.GATEWAY or booking.GATEWAY_CONFIG' AS note;
GO

-- Script 97: how many extra addresses the Google sign-in gate lets in (a count, no address).
IF OBJECT_ID(N'security.GATE_EXTRA_EMAIL', N'U') IS NOT NULL
    SELECT 'G6 sign-in gate' AS section, COUNT(*) AS extra_addresses,
           SUM(CASE WHEN x.IsActive = 1 THEN 1 ELSE 0 END) AS active
    FROM security.GATE_EXTRA_EMAIL x;
ELSE
    SELECT 'G6 sign-in gate' AS section, 'not in this database: security.GATE_EXTRA_EMAIL' AS note;
GO

-- Three role switches (columns the stand-in infers from the code).
IF OBJECT_ID(N'security.ROLE', N'U') IS NOT NULL
    SELECT 'G7 role options' AS section, COUNT(*) AS roles,
           SUM(CASE WHEN r.UsableAsApprover = 1 THEN 1 ELSE 0 END) AS usable_as_approver,
           SUM(CASE WHEN r.RejectionEndsRequest = 1 THEN 1 ELSE 0 END) AS rejection_ends_request,
           SUM(CASE WHEN r.RequiresSignaturePassword = 1 THEN 1 ELSE 0 END) AS requires_signature_password
    FROM security.ROLE r;
ELSE
    SELECT 'G7 role options' AS section, 'not in this database: security.ROLE' AS note;
GO
