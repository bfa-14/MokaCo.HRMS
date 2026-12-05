/* ============================================================================
   restore-check.sql - READ ONLY: after a backup was restored as a copy, compare the copy's tables with the
   live database, row count by row count. Proves the backup holds the whole database.

   /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa -C -W -s "|" \
       -v LIVE=MokaCo_HRMS COPY=MokaCo_HRMS_Test -i restore-check.sql
   (both names are required). sqlcmd asks for the password.

   Prints one line per table whose row count differs, or that exists on one side only, then a summary.
   Normal differences: rows written since the backup was taken; the two tables the test copy's safety step
   empties (deploy/test-env/neutralise-test-db.sql: security.REFRESH_TOKEN, booking.GATEWAY_CONFIG);
   tables of scripts the copy got after the restore (deploy/test-env/update-test.sh). A table that is much
   smaller in the copy, or missing from it, is not normal.
   Counts come from sys.partitions: no table is scanned, nothing is locked.
   ============================================================================ */
SET NOCOUNT ON;

IF DB_ID(N'$(LIVE)') IS NULL OR DB_ID(N'$(COPY)') IS NULL
BEGIN RAISERROR('restore-check.sql: database $(LIVE) or $(COPY) not found on this server.', 16, 1); RETURN; END;

WITH l AS (
    SELECT CONVERT(NVARCHAR(300), s.name + N'.' + t.name) COLLATE DATABASE_DEFAULT AS tbl, SUM(p.rows) AS n
    FROM [$(LIVE)].sys.tables t
    JOIN [$(LIVE)].sys.schemas s ON s.schema_id = t.schema_id
    JOIN [$(LIVE)].sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
    WHERE t.is_ms_shipped = 0
    GROUP BY s.name, t.name
), c AS (
    SELECT CONVERT(NVARCHAR(300), s.name + N'.' + t.name) COLLATE DATABASE_DEFAULT AS tbl, SUM(p.rows) AS n
    FROM [$(COPY)].sys.tables t
    JOIN [$(COPY)].sys.schemas s ON s.schema_id = t.schema_id
    JOIN [$(COPY)].sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
    WHERE t.is_ms_shipped = 0
    GROUP BY s.name, t.name
), d AS (
    SELECT COALESCE(l.tbl, c.tbl) AS table_name, l.n AS live_rows, c.n AS copy_rows
    FROM l FULL JOIN c ON c.tbl = l.tbl
)
SELECT table_name, live_rows, copy_rows,
       CASE WHEN live_rows IS NULL THEN 'only in the copy'
            WHEN copy_rows IS NULL THEN 'MISSING FROM THE COPY'
            WHEN copy_rows < live_rows THEN CONCAT(live_rows - copy_rows, ' fewer in the copy')
            ELSE CONCAT(copy_rows - live_rows, ' more in the copy') END AS difference
FROM d
WHERE ISNULL(live_rows, -1) <> ISNULL(copy_rows, -1)
ORDER BY table_name;

SELECT CONCAT('restore-check: ',
              (SELECT COUNT(*) FROM [$(LIVE)].sys.tables WHERE is_ms_shipped = 0), ' tables in $(LIVE), ',
              (SELECT COUNT(*) FROM [$(COPY)].sys.tables WHERE is_ms_shipped = 0), ' in $(COPY); the lines above are the differences.')
       AS summary;
