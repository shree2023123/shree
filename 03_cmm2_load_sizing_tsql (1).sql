-- =============================================================================
-- 03_cmm2_load_sizing_tsql.sql   (T-SQL for SQL Server)
-- Database : cmm_repl (CMM2 replica, a separate database on the analytics SQL Server).
--            Connect to cmm_repl first. Read-only, counts only. Run out of hours.
-- Needed   : only if Product picks option B or C for PAs created before cutover
--            (option A loads open PAs from the CMM Graph query and closed PAs as
--            SERVICE only). See the 'PA content' open item on the mapping review page.
--
-- WHY THE ORIGINAL FILE FAILED
--   Table and column names in 03_cmm2_load_sizing.sql came from the CMM2 ERD and were
--   never run. The ones I could check against the mapping review page (section 3.3) show:
--     * M2 joined T_WorkflowCategory through T_RequestCurrentWorkflow.workflowcategory_id,
--       but the page lists T_RequestCurrentWorkflow with only request_id and
--       requestworkflow_id. The category is on T_RequestWorkflow. Fixed below.
--     * M4 used T_Requests.form_name, which is not in the page's column list. Removed.
--   Any other wrong name cannot be known without your replica.
--
-- HOW THIS FILE WORKS
--   P1 lists the real columns of the CMM2 tables, so names can be fixed in one pass.
--   P2 lists which names this script expects but cannot find.
--   Each query M0 to M4 then runs inside TRY/CATCH: if one fails you get a row that
--   names the query and the error, and the others still run.
--
-- NOT RUN: written without access to cmm_repl.
-- =============================================================================
USE [cmm_repl];
GO
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;   -- counts only; avoid blocking the replica

-- -----------------------------------------------------------------------------
-- P1. Real columns of the CMM2 tables this script reads (send this result if names differ)
-- -----------------------------------------------------------------------------
SELECT t.name AS table_name, c.column_id, c.name AS column_name, ty.name AS data_type,
       CASE WHEN ty.name IN ('nvarchar','nchar') AND c.max_length > 0 THEN c.max_length / 2 ELSE c.max_length END AS max_length,
       c.is_nullable
FROM sys.tables t
JOIN sys.columns c ON c.object_id = t.object_id
JOIN sys.types ty  ON ty.user_type_id = c.user_type_id
WHERE t.name IN ('T_Requests','T_RequestCurrentWorkflow','T_RequestWorkflow','T_WorkflowAction',
                 'T_WorkflowCategory','T_WorkflowCriteria','T_RequestOutcome','T_ePA_Status','T_Plan')
ORDER BY t.name, c.column_id;

-- -----------------------------------------------------------------------------
-- P2. Names this script expects that are missing (expect none)
-- -----------------------------------------------------------------------------
SELECT v.table_name, v.column_name AS missing_column
FROM (VALUES
  ('T_Requests','id'),('T_Requests','created'),('T_Requests','deleted'),('T_Requests','is_test'),
  ('T_Requests','drug_DDID_text'),('T_Requests','plan_id_text'),('T_Requests','prescriber_zip'),
  ('T_Requests','npi'),('T_Requests','line_of_business'),
  ('T_RequestCurrentWorkflow','request_id'),('T_RequestCurrentWorkflow','requestworkflow_id'),
  ('T_RequestWorkflow','id'),('T_RequestWorkflow','request_id'),('T_RequestWorkflow','created_on'),('T_RequestWorkflow','workflowcategory_id'),
  ('T_WorkflowCategory','id'),('T_WorkflowCategory','category_name')
) v(table_name, column_name)
LEFT JOIN sys.tables t  ON t.name = v.table_name
LEFT JOIN sys.columns c ON c.object_id = t.object_id AND c.name = v.column_name
WHERE t.object_id IS NULL OR c.column_id IS NULL
ORDER BY v.table_name, v.column_name;
GO


-- =============================================================================
-- Queries M0 to M4 (each in TRY/CATCH; a failure returns one row naming the query)
-- =============================================================================
DECLARE @window_start datetime = DATEADD(MONTH, -24, GETDATE());
DECLARE @sql nvarchar(max);

-- -----------------------------------------------------------------------------
-- M0. Size of the CMM2 tables read by the migration (catalogue only)
-- -----------------------------------------------------------------------------
SET @sql = N'
SELECT t.name AS source_table,
       SUM(CASE WHEN p.index_id IN (0, 1) THEN p.row_count ELSE 0 END) AS est_rows,
       CAST(SUM(p.reserved_page_count) * 8 / 1024.0 AS decimal(18, 1)) AS reserved_mb
FROM sys.dm_db_partition_stats p
JOIN sys.tables t ON t.object_id = p.object_id
WHERE t.name IN (''T_Requests'', ''T_RequestCurrentWorkflow'', ''T_RequestWorkflow'',
                 ''T_WorkflowCategory'', ''T_RequestOutcome'')
GROUP BY t.name
ORDER BY reserved_mb DESC;';
BEGIN TRY EXEC sp_executesql @sql; END TRY
BEGIN CATCH SELECT 'M0 FAILED' AS query_name, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message; END CATCH;

-- -----------------------------------------------------------------------------
-- M1. CRITICAL. What the 24-month data reduction has left, by year,
--     with the filters the load would apply (deleted = 0, is_test = 0).
--     If 'deleted' or 'is_test' is not a bit/int flag (for example a date), P1 shows
--     the type and the filter must change.
-- -----------------------------------------------------------------------------
SET @sql = N'
SELECT YEAR(r.created)                                                      AS created_year,
       COUNT(*)                                                             AS requests,
       SUM(CASE WHEN r.deleted = 0 AND r.is_test = 0 THEN 1 ELSE 0 END)     AS loadable,
       SUM(CASE WHEN r.deleted <> 0 THEN 1 ELSE 0 END)                      AS deleted,
       SUM(CASE WHEN r.is_test <> 0 THEN 1 ELSE 0 END)                      AS test,
       MIN(r.created)                                                       AS oldest,
       MAX(r.created)                                                       AS newest
FROM dbo.T_Requests r
GROUP BY YEAR(r.created)
ORDER BY YEAR(r.created);';
BEGIN TRY EXEC sp_executesql @sql; END TRY
BEGIN CATCH SELECT 'M1 FAILED' AS query_name, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message; END CATCH;

-- -----------------------------------------------------------------------------
-- M2. CRITICAL. Current status of loadable PAs inside the window: which categories
--     are terminal decides is_open and the size of option B (open PAs only).
--     Path: request -> T_RequestCurrentWorkflow -> T_RequestWorkflow -> T_WorkflowCategory
--     (the page says to confirm whether the category is before or after the action).
-- -----------------------------------------------------------------------------
SET @sql = N'
SELECT wc.category_name,
       COUNT(*)                         AS requests_in_window,
       MAX(LEN(wc.category_name))       AS name_length          -- SERVICE_METADATA.status is 50
FROM dbo.T_Requests r
JOIN dbo.T_RequestCurrentWorkflow cw ON cw.request_id = r.id
JOIN dbo.T_RequestWorkflow rw        ON rw.id = cw.requestworkflow_id
JOIN dbo.T_WorkflowCategory wc       ON wc.id = rw.workflowcategory_id
WHERE r.deleted = 0 AND r.is_test = 0
  AND r.created >= @window_start
GROUP BY wc.category_name
ORDER BY requests_in_window DESC;';
BEGIN TRY EXEC sp_executesql @sql, N'@window_start datetime', @window_start = @window_start; END TRY
BEGIN CATCH SELECT 'M2 FAILED' AS query_name, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message; END CATCH;

-- -----------------------------------------------------------------------------
-- M3. Status history volume (SERVICE_STATUS_HISTORY is temporary in v1.4 and is
--     proposed not to be loaded; this sizes it in case it is)
-- -----------------------------------------------------------------------------
SET @sql = N'
SELECT COUNT_BIG(*)                    AS workflow_rows_in_window,
       COUNT(DISTINCT rw.request_id)   AS requests_with_history,
       MIN(rw.created_on)              AS oldest_step
FROM dbo.T_RequestWorkflow rw
JOIN dbo.T_Requests r ON r.id = rw.request_id
WHERE r.deleted = 0 AND r.is_test = 0
  AND r.created >= @window_start;';
BEGIN TRY EXEC sp_executesql @sql, N'@window_start datetime', @window_start = @window_start; END TRY
BEGIN CATCH SELECT 'M3 FAILED' AS query_name, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message; END CATCH;

-- -----------------------------------------------------------------------------
-- M4. Values that do not fit SERVICE_METADATA, loadable PAs in the window.
--     (pa_form_over_100 was removed: T_Requests.form_name is not in the page's column list.)
-- -----------------------------------------------------------------------------
SET @sql = N'
SELECT COUNT_BIG(*)                                                                    AS requests,
       SUM(CASE WHEN LEN(r.drug_DDID_text)   > 250 THEN 1 ELSE 0 END)                  AS drug_name_over_250,
       SUM(CASE WHEN LEN(r.plan_id_text)     > 250 THEN 1 ELSE 0 END)                  AS payer_name_over_250,
       SUM(CASE WHEN LEN(r.prescriber_zip)   > 10  THEN 1 ELSE 0 END)                  AS zip_over_10,
       SUM(CASE WHEN r.npi IS NOT NULL AND (LEN(r.npi) <> 10 OR r.npi LIKE ''%[^0-9]%'') THEN 1 ELSE 0 END) AS npi_not_10_digits,
       SUM(CASE WHEN LEN(r.line_of_business) > 20  THEN 1 ELSE 0 END)                  AS line_of_business_over_20,
       SUM(CASE WHEN LEN(r.id)               > 30  THEN 1 ELSE 0 END)                  AS key_over_30,
       COUNT(DISTINCT UPPER(LTRIM(RTRIM(r.id))))                                       AS distinct_keys_case_insensitive
FROM dbo.T_Requests r
WHERE r.deleted = 0 AND r.is_test = 0
  AND r.created >= @window_start;';
BEGIN TRY EXEC sp_executesql @sql, N'@window_start datetime', @window_start = @window_start; END TRY
BEGIN CATCH SELECT 'M4 FAILED' AS query_name, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message; END CATCH;
GO


-- -----------------------------------------------------------------------------
-- M5. Key match with HubServices. The two systems are separate databases:
--     1) In hubservices_repl run (a PA key list, no patient data):
--          SELECT UPPER(LTRIM(RTRIM(sr.source_identifier))) AS source_key
--          FROM dbo.service_requests sr JOIN dbo.services s ON s.id = sr.service_id
--          WHERE s.name IN (N'PA', N'Medical PA') AND sr.deleted_at IS NULL;
--     2) Load that list into a scratch table on this server (ask the DBA for a scratch
--        schema; do NOT create tables in cmm_repl itself), then:
-- -----------------------------------------------------------------------------
-- SELECT COUNT(*)                                          AS hubservices_pa_keys,
--        SUM(CASE WHEN r.id IS NOT NULL THEN 1 ELSE 0 END)  AS found_in_cmm2,
--        SUM(CASE WHEN r.id IS NULL     THEN 1 ELSE 0 END)  AS not_found
-- FROM <scratch_schema>.hs_pa_keys k
-- LEFT JOIN dbo.T_Requests r ON UPPER(LTRIM(RTRIM(r.id))) = k.source_key;
