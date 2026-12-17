-- =============================================================================
-- 02_casemanager_load_sizing_tsql.sql   (T-SQL for SQL Server)
-- Database : casemanager_repl (a separate database on the same analytics SQL Server).
--            It is NOT part of hubservices_repl. Connect to casemanager_repl first.
-- Converted from 02_casemanager_load_sizing.sql (PostgreSQL). Read-only, counts only.
-- Purpose  : Case Manager supplies PATIENT_CASE.case_status and closed_at (one
--            lookup per case by case_key), the date-of-birth fallback, and, only if
--            Product brings them into release 1, merges and the preferred PA.
--
-- HOW TO RUN
--   1. Connect to casemanager_repl (if you cannot see it or get a permission error,
--      ask the DBA for read access; it is DBA request 4 on the DBA page).
--   2. Run section P0 first. It lists any table or column this script needs that is
--      missing, so you know before the real queries run.
--   3. Run C0 to C4 one at a time. Export each grid to CSV.
--
-- WHAT CHANGED FROM THE POSTGRESQL FILE
--   FILTER (WHERE ..) -> SUM(CASE ..), DISTINCT ON -> ROW_NUMBER(), now() -> SYSUTCDATETIME(),
--   regex !~ -> LIKE with a BIN2 collation, boolean -> bit, pg_class -> sys.dm_db_partition_stats.
--   Case Manager times are UTC (mapping review page).
--
-- NOT RUN: table and column names come from the Case Manager schema listed on the
-- mapping review page (section 3.2), not from your replica. Run P0 to check.
-- =============================================================================
USE [casemanager_repl];
GO
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

-- -----------------------------------------------------------------------------
-- P0. Check names. Both results should be empty.
-- -----------------------------------------------------------------------------
SELECT v.table_name AS missing_table
FROM (VALUES ('cases'),('case_closures'),('case_closure_reasons'),('case_closure_sub_reasons'),
             ('case_delays'),('case_delay_types'),('case_delay_reasons'),('case_delay_sub_reasons'),
             ('case_duplicates'),('case_items'),('case_item_preferredness_overrides'),
             ('source_types'),('patients'),('patient_details')) v(table_name)
LEFT JOIN sys.tables t ON t.name = v.table_name AND t.schema_id = SCHEMA_ID('dbo')
WHERE t.object_id IS NULL;

SELECT v.table_name, v.column_name AS missing_column
FROM (VALUES
  ('cases','id'),('cases','case_key'),('cases','is_test_case'),('cases','archived_at'),('cases','restart_of_id'),
  ('case_closures','case_id'),('case_closures','created_at'),('case_closures','deleted_at'),('case_closures','case_closure_reason_id'),
  ('case_closure_reasons','id'),('case_closure_reasons','reason'),
  ('case_delays','case_id'),('case_delays','started_at'),('case_delays','resumed_at'),
  ('case_duplicates','duplicate_case_id'),('case_duplicates','preferred_case_id'),
  ('case_items','is_preferred'),('case_items','removed_at'),('case_items','source_type_id'),('case_items','source_identifier'),
  ('case_item_preferredness_overrides','case_item_id'),
  ('source_types','id'),('source_types','source'),
  ('patients','id'),('patients','deleted_at'),('patients','merged_into_id'),('patients','cmm_patient_id'),('patients','patient_key'),
  ('patient_details','id'),('patient_details','patient_id'),('patient_details','date_of_birth'),('patient_details','created_at')
) v(table_name, column_name)
JOIN sys.tables t  ON t.name = v.table_name AND t.schema_id = SCHEMA_ID('dbo')
LEFT JOIN sys.columns c ON c.object_id = t.object_id AND c.name = v.column_name
WHERE c.column_id IS NULL;
GO


-- -----------------------------------------------------------------------------
-- C0. Size of the Case Manager tables read by the migration (catalogue only)
-- -----------------------------------------------------------------------------
SELECT t.name AS source_table,
       SUM(CASE WHEN p.index_id IN (0, 1) THEN p.row_count ELSE 0 END) AS est_rows,
       CAST(SUM(p.reserved_page_count) * 8 / 1024.0 AS decimal(18, 1)) AS reserved_mb
FROM sys.dm_db_partition_stats p
JOIN sys.tables t ON t.object_id = p.object_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN ('cases','case_closures','case_closure_reasons','case_closure_sub_reasons',
                 'case_delays','case_delay_types','case_delay_reasons','case_delay_sub_reasons',
                 'case_duplicates','case_items','case_item_preferredness_overrides',
                 'source_types','patients','patient_details')
GROUP BY t.name
ORDER BY reserved_mb DESC;
GO


-- -----------------------------------------------------------------------------
-- C1. CRITICAL. Case status as the migration will derive it
--     closed   = a non-deleted case_closures row
--     archived = archived_at set (counted as CLOSED when there is no closure)
--     delayed  = an active delay (started, not resumed); stays OPEN
--     A NULL is_test_case is treated as a test case (as in the PostgreSQL file).
-- -----------------------------------------------------------------------------
WITH closure AS (
  SELECT case_id, MIN(created_at) AS closed_at
  FROM dbo.case_closures
  WHERE deleted_at IS NULL
  GROUP BY case_id
),
delay AS (
  SELECT DISTINCT case_id
  FROM dbo.case_delays
  WHERE started_at <= SYSUTCDATETIME() AND resumed_at IS NULL
)
SELECT COUNT_BIG(*)                                                                    AS cases,
       SUM(CASE WHEN c.is_test_case = 1 THEN 1 ELSE 0 END)                             AS test_cases,
       SUM(CASE WHEN c.is_test_case IS NULL THEN 1 ELSE 0 END)                         AS test_flag_null,
       SUM(CASE WHEN ISNULL(c.is_test_case, 1) = 0 AND cl.case_id IS NOT NULL THEN 1 ELSE 0 END) AS closed,
       SUM(CASE WHEN ISNULL(c.is_test_case, 1) = 0 AND cl.case_id IS NULL AND c.archived_at IS NOT NULL THEN 1 ELSE 0 END) AS archived_without_closure,
       SUM(CASE WHEN ISNULL(c.is_test_case, 1) = 0 AND cl.case_id IS NULL AND c.archived_at IS NULL THEN 1 ELSE 0 END)     AS open_cases,
       SUM(CASE WHEN ISNULL(c.is_test_case, 1) = 0 AND cl.case_id IS NULL AND c.archived_at IS NULL AND d.case_id IS NOT NULL THEN 1 ELSE 0 END) AS open_and_delayed,
       SUM(CASE WHEN c.restart_of_id IS NOT NULL THEN 1 ELSE 0 END)                    AS restarts
FROM dbo.cases c
LEFT JOIN closure cl ON cl.case_id = c.id
LEFT JOIN delay d    ON d.case_id = c.id;

-- C1b. Closures per reason (feeds the UniCon close-reason map, if the model adds it)
SELECT r.reason, COUNT_BIG(*) AS live_closures
FROM dbo.case_closures cc
JOIN dbo.case_closure_reasons r ON r.id = cc.case_closure_reason_id
WHERE cc.deleted_at IS NULL
GROUP BY r.reason
ORDER BY live_closures DESC;
GO


-- -----------------------------------------------------------------------------
-- C2. CRITICAL. Case key profile, to compare with HubServices cases.case_key
--     The two databases are separate. For the overlap test export the key list
--     from each (SELECT UPPER(LTRIM(RTRIM(case_key))) FROM dbo.cases WHERE is_test_case = 0)
--     and compare the two files outside the database.
-- -----------------------------------------------------------------------------
SELECT COUNT_BIG(*)                                                  AS cases,
       COUNT(DISTINCT UPPER(LTRIM(RTRIM(case_key))))                 AS distinct_keys_case_insensitive,
       SUM(CASE WHEN case_key COLLATE Latin1_General_100_BIN2
                     NOT LIKE 'C-[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]' THEN 1 ELSE 0 END) AS keys_not_c_plus_6,
       MIN(LEN(case_key))                                            AS min_length,
       MAX(LEN(case_key))                                            AS max_length
FROM dbo.cases
WHERE ISNULL(is_test_case, 1) = 0;
GO


-- -----------------------------------------------------------------------------
-- C3. Patients: the date-of-birth fallback (PATIENT.date_of_birth is NOT NULL)
--     and merged patients. PATIENT.patient_key itself comes from HubServices;
--     merged_into_id only maps a retired key to the survivor.
-- -----------------------------------------------------------------------------
WITH latest_detail AS (
  SELECT patient_id, date_of_birth,
         ROW_NUMBER() OVER (PARTITION BY patient_id ORDER BY created_at DESC, id DESC) AS rn
  FROM dbo.patient_details
)
SELECT COUNT_BIG(*)                                                                    AS patients,
       SUM(CASE WHEN p.deleted_at IS NOT NULL THEN 1 ELSE 0 END)                       AS deleted,
       SUM(CASE WHEN p.merged_into_id IS NOT NULL THEN 1 ELSE 0 END)                   AS merged_into_another,
       SUM(CASE WHEN p.cmm_patient_id IS NOT NULL THEN 1 ELSE 0 END)                   AS with_cmm_patient_id,
       SUM(CASE WHEN ld.date_of_birth IS NULL THEN 1 ELSE 0 END)                       AS latest_detail_dob_null,
       MAX(LEN(p.patient_key))                                                         AS max_patient_key_length
FROM dbo.patients p
LEFT JOIN latest_detail ld ON ld.patient_id = p.id AND ld.rn = 1;
GO


-- -----------------------------------------------------------------------------
-- C4. Only if Product brings them into release 1: past merges and the preferred PA
-- -----------------------------------------------------------------------------
SELECT 'case_duplicates (merges)' AS item, COUNT_BIG(*) AS row_count
FROM dbo.case_duplicates
UNION ALL
SELECT 'case_items, preferred and not removed (by source type: ' + st.source + ')', COUNT_BIG(*)
FROM dbo.case_items ci
JOIN dbo.source_types st ON st.id = ci.source_type_id
WHERE ci.is_preferred = 1 AND ci.removed_at IS NULL
GROUP BY st.source
UNION ALL
SELECT 'case_item_preferredness_overrides', COUNT_BIG(*)
FROM dbo.case_item_preferredness_overrides
UNION ALL
SELECT 'case_items with source_identifier over 30 (SERVICE.source_service_id is 30)', COUNT_BIG(*)
FROM dbo.case_items
WHERE LEN(source_identifier) > 30;
GO
