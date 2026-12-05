/* ============================================================================
   hrms-live-structure.sql - the STRUCTURE of the live HRMS database as one SQL script, for the ERP merge
   (docs/HRMS_FOR_ERP_PLAN.md: 83 of the 134 tables, and many procedures, exist only in production).
   READ ONLY: one SELECT over the catalog views (sys.*). No table row is read: no data comes out.

   What it writes: schemas, user types, sequences, every table (columns, identity, computed columns,
   defaults, primary keys, unique keys), indexes, check constraints, foreign keys, and the full text of
   every view, function, procedure and trigger, each followed by GO, in an order that builds on an empty
   database (scalar functions, tables, views and inline functions by dependency, procedures, triggers).
   Not written: users, logins, permissions, database options, index options (fill factor, compression), extended properties.

   Run it ON THE VM (deploy/erp/README.md has the full command):
     /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -d MokaCo_HRMS -y 0 -f o:65001 \
         -i hrms-live-structure.sql -o hrms-live-structure-prod.sql
   -y 0: long procedure texts are not cut (and no column header); -f o:65001: UTF-8 (Arabic words in
   procedures stay readable). sqlcmd asks for the password (no -P: never on the command line or in a chat).
   It reads the catalog without locks; it takes seconds.

   Tested on the repository's stand-in database only (SQL Server 2022 on Linux): its output, run on an
   empty database, rebuilt every table, column, key, index, check, foreign key and object text the same
   (compared with deploy/compare-schema.sql; keys SQL Server had named itself keep their names). The only
   objects that did not build were two procedures that no longer compile in the stand-in itself (they name
   a column that is gone): the output is faithful, and such objects show up when it is run.
   Never run on production before.
   ============================================================================ */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

WITH late AS (      -- views, inline functions and schema-bound functions: built after the tables, in dependency order
    SELECT o.object_id FROM sys.objects o
    WHERE o.is_ms_shipped = 0
      AND (o.type IN ('V', 'IF') OR (o.type IN ('FN', 'TF') AND OBJECTPROPERTY(o.object_id, 'IsSchemaBound') = 1))
), edges AS (
    SELECT DISTINCT d.referencing_id AS child, d.referenced_id AS parent
    FROM sys.sql_expression_dependencies d
    JOIN late a ON a.object_id = d.referencing_id
    JOIN late b ON b.object_id = d.referenced_id
    WHERE d.referencing_id <> d.referenced_id
), lvl AS (
    SELECT l.object_id, 0 AS n FROM late l
    UNION ALL
    SELECT e.child, v.n + 1 FROM lvl v JOIN edges e ON e.parent = v.object_id WHERE v.n < 50
), depth AS (
    SELECT object_id, MAX(n) AS n FROM lvl GROUP BY object_id
), mods AS (
    SELECT o.object_id,
           CASE WHEN o.type IN ('FN', 'TF') AND dp.object_id IS NULL THEN 2.7 ELSE 7 END AS part,
           CONCAT(CASE WHEN dp.object_id IS NOT NULL THEN CONCAT(N'1', RIGHT(CONCAT(N'00', dp.n), 3))
                       WHEN o.type IN ('FN', 'TF') THEN N'0' WHEN o.type = 'P' THEN N'3' ELSE N'4' END,
                  CONVERT(NVARCHAR(30), o.create_date, 126), SCHEMA_NAME(o.schema_id), N'.', o.name) AS k1
    FROM sys.sql_modules m
    JOIN sys.objects o ON o.object_id = m.object_id
    LEFT JOIN depth dp ON dp.object_id = o.object_id
    WHERE o.is_ms_shipped = 0 AND o.type IN ('FN', 'IF', 'TF', 'V', 'P', 'TR')
)
SELECT x.line
FROM (
    -- 0. header ------------------------------------------------------------------------------------------
    SELECT 0 AS part, N'' AS k1, 0 AS k2, 0 AS k3,
           CONCAT(N'/* Structure of ', DB_NAME(), N', read ', CONVERT(VARCHAR(16), SYSUTCDATETIME(), 120), N' UTC from ',
                  CONVERT(NVARCHAR(128), SERVERPROPERTY('ProductVersion')), N' (', CONVERT(NVARCHAR(128), SERVERPROPERTY('Edition')),
                  N'). No data. Database collation: ', CONVERT(NVARCHAR(128), DATABASEPROPERTYEX(DB_NAME(), 'Collation')),
                  N'. Made by deploy/erp/hrms-live-structure.sql. */') AS line
    UNION ALL SELECT 0, N'', 1, 0, N'SET ANSI_NULLS ON;'
    UNION ALL SELECT 0, N'', 2, 0, N'SET QUOTED_IDENTIFIER ON;'
    UNION ALL SELECT 0, N'', 3, 0, N'GO'

    -- 1. schemas -----------------------------------------------------------------------------------------
    UNION ALL
    SELECT 1, s.name, 0, 0, CONCAT(N'CREATE SCHEMA ', QUOTENAME(s.name), N';')
    FROM sys.schemas s
    WHERE s.schema_id BETWEEN 5 AND 16383 AND s.principal_id < 16384 AND s.name NOT IN (N'guest', N'INFORMATION_SCHEMA', N'sys')
    UNION ALL
    SELECT 1, s.name, 1, 0, N'GO'
    FROM sys.schemas s
    WHERE s.schema_id BETWEEN 5 AND 16383 AND s.principal_id < 16384 AND s.name NOT IN (N'guest', N'INFORMATION_SCHEMA', N'sys')

    -- 2. alias types and sequences (table types: a comment, their columns are not written) ------------------
    UNION ALL
    SELECT 2, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 0, 0,
           CASE WHEN t.is_table_type = 1
                THEN CONCAT(N'-- table type ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name), N' exists (columns not written)')
                ELSE CONCAT(N'CREATE TYPE ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name), N' FROM ',
                            UPPER(b.name),
                            CASE WHEN b.name IN (N'varchar', N'char', N'varbinary', N'binary')
                                      THEN CONCAT(N'(', CASE WHEN t.max_length = -1 THEN N'MAX' ELSE CONVERT(NVARCHAR(10), t.max_length) END, N')')
                                 WHEN b.name IN (N'nvarchar', N'nchar')
                                      THEN CONCAT(N'(', CASE WHEN t.max_length = -1 THEN N'MAX' ELSE CONVERT(NVARCHAR(10), t.max_length / 2) END, N')')
                                 WHEN b.name IN (N'decimal', N'numeric') THEN CONCAT(N'(', t.precision, N',', t.scale, N')')
                                 ELSE N'' END,
                            CASE WHEN t.is_nullable = 1 THEN N' NULL;' ELSE N' NOT NULL;' END) END
    FROM sys.types t
    JOIN sys.types b ON b.user_type_id = t.system_type_id
    WHERE t.is_user_defined = 1
    UNION ALL
    SELECT 2, CONCAT(N'seq.', SCHEMA_NAME(q.schema_id), N'.', q.name), 0, 0,
           CONCAT(N'CREATE SEQUENCE ', QUOTENAME(SCHEMA_NAME(q.schema_id)), N'.', QUOTENAME(q.name), N' AS ', TYPE_NAME(q.user_type_id),
                  N' START WITH ', CONVERT(NVARCHAR(40), q.start_value), N' INCREMENT BY ', CONVERT(NVARCHAR(40), q.increment),
                  N'; -- current value ', CONVERT(NVARCHAR(40), q.current_value))
    FROM sys.sequences q
    UNION ALL
    SELECT 2.5, N'', 0, 0, N'GO'
    WHERE EXISTS (SELECT 1 FROM sys.types WHERE is_user_defined = 1) OR EXISTS (SELECT 1 FROM sys.sequences)

    -- 3. tables: CREATE TABLE with columns, defaults, primary and unique keys -------------------------------
    UNION ALL
    SELECT 3, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 0, 0,
           CONCAT(N'CREATE TABLE ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name), N' (')
    FROM sys.tables t
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams'
    UNION ALL
    SELECT 3, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 1, c.column_id,
           CONCAT(CASE WHEN c.column_id = (SELECT MIN(c2.column_id) FROM sys.columns c2 WHERE c2.object_id = c.object_id)
                       THEN N'    ' ELSE N'  , ' END,
                  QUOTENAME(c.name), N' ',
                  CASE WHEN cc.object_id IS NOT NULL
                       THEN CONCAT(N'AS ', cc.definition, CASE WHEN cc.is_persisted = 1 THEN N' PERSISTED' ELSE N'' END)
                       ELSE CONCAT(
                            CASE WHEN ty.is_user_defined = 1 THEN CONCAT(QUOTENAME(SCHEMA_NAME(ty.schema_id)), N'.', QUOTENAME(ty.name))
                                 ELSE UPPER(ty.name) END,
                            CASE WHEN ty.is_user_defined = 1 THEN N''
                                 WHEN ty.name IN (N'varchar', N'char', N'varbinary', N'binary')
                                      THEN CONCAT(N'(', CASE WHEN c.max_length = -1 THEN N'MAX' ELSE CONVERT(NVARCHAR(10), c.max_length) END, N')')
                                 WHEN ty.name IN (N'nvarchar', N'nchar')
                                      THEN CONCAT(N'(', CASE WHEN c.max_length = -1 THEN N'MAX' ELSE CONVERT(NVARCHAR(10), c.max_length / 2) END, N')')
                                 WHEN ty.name IN (N'decimal', N'numeric') THEN CONCAT(N'(', c.precision, N',', c.scale, N')')
                                 WHEN ty.name IN (N'datetime2', N'time', N'datetimeoffset') THEN CONCAT(N'(', c.scale, N')')
                                 ELSE N'' END,
                            CASE WHEN c.collation_name IS NOT NULL
                                      AND c.collation_name <> CONVERT(NVARCHAR(128), DATABASEPROPERTYEX(DB_NAME(), 'Collation'))
                                 THEN CONCAT(N' COLLATE ', c.collation_name) ELSE N'' END,
                            CASE WHEN ic.object_id IS NOT NULL
                                 THEN CONCAT(N' IDENTITY(', CONVERT(NVARCHAR(40), ic.seed_value), N',', CONVERT(NVARCHAR(40), ic.increment_value), N')')
                                 ELSE N'' END,
                            CASE WHEN c.is_rowguidcol = 1 THEN N' ROWGUIDCOL' ELSE N'' END,
                            CASE WHEN c.is_nullable = 1 THEN N' NULL' ELSE N' NOT NULL' END,
                            CASE WHEN dc.object_id IS NOT NULL
                                 THEN CONCAT(N' CONSTRAINT ', QUOTENAME(dc.name), N' DEFAULT ', dc.definition) ELSE N'' END)
                  END)
    FROM sys.tables t
    JOIN sys.columns c ON c.object_id = t.object_id
    JOIN sys.types ty ON ty.user_type_id = c.user_type_id
    LEFT JOIN sys.computed_columns cc ON cc.object_id = c.object_id AND cc.column_id = c.column_id
    LEFT JOIN sys.identity_columns ic ON ic.object_id = c.object_id AND ic.column_id = c.column_id
    LEFT JOIN sys.default_constraints dc ON dc.object_id = c.default_object_id
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams'
    UNION ALL
    SELECT 3, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 2, i.index_id,
           CONCAT(N'  , CONSTRAINT ', QUOTENAME(i.name), CASE WHEN i.is_primary_key = 1 THEN N' PRIMARY KEY ' ELSE N' UNIQUE ' END,
                  i.type_desc COLLATE DATABASE_DEFAULT, N' (',
                  (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(QUOTENAME(c.name), CASE WHEN k.is_descending_key = 1 THEN N' DESC' ELSE N' ASC' END)), N', ')
                          WITHIN GROUP (ORDER BY k.key_ordinal)
                   FROM sys.index_columns k JOIN sys.columns c ON c.object_id = k.object_id AND c.column_id = k.column_id
                   WHERE k.object_id = i.object_id AND k.index_id = i.index_id AND k.is_included_column = 0),
                  N')')
    FROM sys.tables t
    JOIN sys.indexes i ON i.object_id = t.object_id
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams' AND (i.is_primary_key = 1 OR i.is_unique_constraint = 1)
    UNION ALL
    SELECT 3, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 3, 0, N');'
    FROM sys.tables t
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams'
    UNION ALL
    SELECT 3, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), 4, 0, N'GO'
    FROM sys.tables t
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams'

    -- 4. other indexes ---------------------------------------------------------------------------------------
    UNION ALL
    SELECT 4, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name), i.index_id, 0,
           CASE WHEN i.type IN (1, 2)
                THEN CONCAT(N'CREATE ', CASE WHEN i.is_unique = 1 THEN N'UNIQUE ' ELSE N'' END, i.type_desc COLLATE DATABASE_DEFAULT, N' INDEX ', QUOTENAME(i.name),
                            N' ON ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name), N' (',
                            (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), CONCAT(QUOTENAME(c.name), CASE WHEN k.is_descending_key = 1 THEN N' DESC' ELSE N' ASC' END)), N', ')
                                    WITHIN GROUP (ORDER BY k.key_ordinal)
                             FROM sys.index_columns k JOIN sys.columns c ON c.object_id = k.object_id AND c.column_id = k.column_id
                             WHERE k.object_id = i.object_id AND k.index_id = i.index_id AND k.is_included_column = 0),
                            N')',
                            ISNULL(N' INCLUDE (' +
                                   (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), QUOTENAME(c.name)), N', ') WITHIN GROUP (ORDER BY k.index_column_id)
                                    FROM sys.index_columns k JOIN sys.columns c ON c.object_id = k.object_id AND c.column_id = k.column_id
                                    WHERE k.object_id = i.object_id AND k.index_id = i.index_id AND k.is_included_column = 1) + N')', N''),
                            CASE WHEN i.has_filter = 1 THEN CONCAT(N' WHERE ', i.filter_definition) ELSE N'' END,
                            N';', CASE WHEN i.is_disabled = 1 THEN N' -- disabled' ELSE N'' END)
                ELSE CONCAT(N'-- index ', QUOTENAME(i.name), N' on ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name),
                            N' is of type ', i.type_desc COLLATE DATABASE_DEFAULT, N' (not written)') END
    FROM sys.tables t
    JOIN sys.indexes i ON i.object_id = t.object_id
    WHERE t.is_ms_shipped = 0 AND t.name <> N'sysdiagrams' AND i.type > 0
      AND i.is_primary_key = 0 AND i.is_unique_constraint = 0 AND i.is_hypothetical = 0
    UNION ALL
    SELECT 4.5, N'', 0, 0, N'GO'

    -- 5. check constraints -------------------------------------------------------------------------------------
    UNION ALL
    SELECT 5, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name, N'.', ck.name), 0, 0,
           CONCAT(N'ALTER TABLE ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name),
                  CASE WHEN ck.is_not_trusted = 1 THEN N' WITH NOCHECK' ELSE N' WITH CHECK' END,
                  N' ADD CONSTRAINT ', QUOTENAME(ck.name), N' CHECK ', ck.definition, N';',
                  CASE WHEN ck.is_disabled = 1 THEN N' -- disabled' ELSE N'' END)
    FROM sys.check_constraints ck
    JOIN sys.tables t ON t.object_id = ck.parent_object_id
    WHERE t.is_ms_shipped = 0
    UNION ALL
    SELECT 5.5, N'', 0, 0, N'GO'

    -- 6. foreign keys --------------------------------------------------------------------------------------------
    UNION ALL
    SELECT 6, CONCAT(SCHEMA_NAME(t.schema_id), N'.', t.name, N'.', fk.name), 0, 0,
           CONCAT(N'ALTER TABLE ', QUOTENAME(SCHEMA_NAME(t.schema_id)), N'.', QUOTENAME(t.name),
                  CASE WHEN fk.is_not_trusted = 1 THEN N' WITH NOCHECK' ELSE N' WITH CHECK' END,
                  N' ADD CONSTRAINT ', QUOTENAME(fk.name), N' FOREIGN KEY (',
                  (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), QUOTENAME(c.name)), N', ') WITHIN GROUP (ORDER BY fc.constraint_column_id)
                   FROM sys.foreign_key_columns fc JOIN sys.columns c ON c.object_id = fc.parent_object_id AND c.column_id = fc.parent_column_id
                   WHERE fc.constraint_object_id = fk.object_id),
                  N') REFERENCES ', QUOTENAME(SCHEMA_NAME(rt.schema_id)), N'.', QUOTENAME(rt.name), N' (',
                  (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), QUOTENAME(c.name)), N', ') WITHIN GROUP (ORDER BY fc.constraint_column_id)
                   FROM sys.foreign_key_columns fc JOIN sys.columns c ON c.object_id = fc.referenced_object_id AND c.column_id = fc.referenced_column_id
                   WHERE fc.constraint_object_id = fk.object_id),
                  N')',
                  CASE fk.delete_referential_action WHEN 1 THEN N' ON DELETE CASCADE' WHEN 2 THEN N' ON DELETE SET NULL' WHEN 3 THEN N' ON DELETE SET DEFAULT' ELSE N'' END,
                  CASE fk.update_referential_action WHEN 1 THEN N' ON UPDATE CASCADE' WHEN 2 THEN N' ON UPDATE SET NULL' WHEN 3 THEN N' ON UPDATE SET DEFAULT' ELSE N'' END,
                  N';', CASE WHEN fk.is_disabled = 1 THEN N' -- disabled' ELSE N'' END)
    FROM sys.foreign_keys fk
    JOIN sys.tables t ON t.object_id = fk.parent_object_id
    JOIN sys.tables rt ON rt.object_id = fk.referenced_object_id
    WHERE t.is_ms_shipped = 0
    UNION ALL
    SELECT 6.5, N'', 0, 0, N'GO'

    -- 7. module texts, each followed by GO. Scalar and multi-statement functions come before the tables (a
    --    default or computed column may call one; they may name tables that do not exist yet); views, inline
    --    functions and schema-bound functions come after the tables, each after the ones it reads; then
    --    procedures, then triggers.
    UNION ALL
    SELECT md.part, md.k1, 0, 0,
           CONCAT(N'-- ', o.type_desc COLLATE DATABASE_DEFAULT, N' ', QUOTENAME(SCHEMA_NAME(o.schema_id)), N'.', QUOTENAME(o.name),
                  N' (created ', CONVERT(VARCHAR(16), o.create_date, 120), N', changed ', CONVERT(VARCHAR(16), o.modify_date, 120), N')',
                  CASE WHEN m.uses_ansi_nulls = 0 THEN N' -- written with ANSI_NULLS OFF' ELSE N'' END,
                  CASE WHEN m.uses_quoted_identifier = 0 THEN N' -- written with QUOTED_IDENTIFIER OFF' ELSE N'' END)
    FROM mods md
    JOIN sys.sql_modules m ON m.object_id = md.object_id
    JOIN sys.objects o ON o.object_id = md.object_id
    UNION ALL
    SELECT md.part, md.k1, 1, 0, N'GO'          -- the comment above is its own batch, so it is not stored in the object
    FROM mods md
    UNION ALL
    SELECT md.part, md.k1, 2, 0,
           CASE WHEN m.definition IS NULL THEN N'-- (text not readable: encrypted or no permission)' ELSE m.definition END
    FROM mods md
    JOIN sys.sql_modules m ON m.object_id = md.object_id
    UNION ALL
    SELECT md.part, md.k1, 3, 0, N'GO'
    FROM mods md
    UNION ALL
    SELECT 7, N'5', 0, tr.object_id,
           CONCAT(N'DISABLE TRIGGER ', QUOTENAME(SCHEMA_NAME(o.schema_id)), N'.', QUOTENAME(tr.name), N' ON ',
                  QUOTENAME(SCHEMA_NAME(o.schema_id)), N'.', QUOTENAME(OBJECT_NAME(tr.parent_id)), N';')
    FROM sys.triggers tr
    JOIN sys.objects o ON o.object_id = tr.object_id
    WHERE tr.is_disabled = 1 AND tr.parent_class = 1 AND tr.is_ms_shipped = 0
    UNION ALL
    SELECT 8, N'', 0, 0,
           CONCAT(N'/* End: ', (SELECT COUNT(*) FROM sys.tables WHERE is_ms_shipped = 0 AND name <> N'sysdiagrams'), N' tables, ',
                  (SELECT COUNT(*) FROM sys.foreign_keys), N' foreign keys, ',
                  (SELECT COUNT(*) FROM sys.check_constraints), N' check constraints, ',
                  (SELECT COUNT(*) FROM sys.sql_modules m JOIN sys.objects o ON o.object_id = m.object_id
                   WHERE o.is_ms_shipped = 0 AND o.type = 'P'), N' procedures, ',
                  (SELECT COUNT(*) FROM sys.sql_modules m JOIN sys.objects o ON o.object_id = m.object_id
                   WHERE o.is_ms_shipped = 0 AND o.type IN ('FN', 'IF', 'TF')), N' functions, ',
                  (SELECT COUNT(*) FROM sys.views WHERE is_ms_shipped = 0), N' views, ',
                  (SELECT COUNT(*) FROM sys.triggers WHERE is_ms_shipped = 0), N' triggers. */')
) x
ORDER BY x.part, x.k1, x.k2, x.k3;
