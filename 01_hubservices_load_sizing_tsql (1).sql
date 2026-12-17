-- =============================================================================
-- 01_hubservices_load_sizing_tsql.sql   (T-SQL for SQL Server)
-- Database : hubservices_repl on the analytics SQL Server. Read-only.
-- Converted from 01_hubservices_load_sizing.sql (PostgreSQL). Same scope, same
-- queries H0 to H9b, same column meanings. Counts only: no patient values.
--
-- HOW TO RUN
--   1. Run 00_preflight_hubservices_repl.sql first and fix anything it lists.
--   2. Open this file in ONE query window connected to hubservices_repl.
--   3. Run SECTION S first (it builds temp tables that the other sections use).
--      Then run each section (H0, H1, ...) on its own or run the whole file.
--      Temp tables live as long as the window (session) stays open.
--   4. Heavy sections (H1, H2, H3, H3c, H6, H7, H9) scan the big tables
--      (service_requests ~77 M, activities ~39 M). Run out of hours.
--   5. If a client query timeout stops a section, raise the timeout in the client.
--   6. Export each result grid to CSV (one file per section) and share the counts.
--
-- WHAT CHANGED FROM THE POSTGRESQL FILE
--   FILTER (WHERE ..)        -> SUM(CASE WHEN .. THEN 1 ELSE 0 END)
--   DISTINCT ON              -> ROW_NUMBER() OVER (PARTITION BY ..)
--   now() - interval         -> DATEADD(MONTH, -24, SYSUTCDATETIME())
--   regex (~, !~)            -> LIKE patterns (case-sensitive ones use a BIN2 collation)
--   bool_or / count(DISTINCT (a,b)) -> MAX(CAST(..)) / DISTINCT derived table
--   pg_class estimates       -> sys.dm_db_partition_stats
--   boolean columns          -> bit (is_test_case = 0 means "not a test case")
--   every large CTE that was used more than once is a #temp table with an index,
--   so SQL Server does not re-scan 77 M rows for each use.
--
-- SCOPE (change it in SECTION S only)
--   FRM program   = a brand group with at least one user of case assignment type
--                   'Field Reimbursement Manager'
--   in-scope case = not deleted, not a test case (is_test_case = 0), brand in an FRM program
--                   (a NULL is_test_case is treated as a test case, as in the PostgreSQL default)
--   window        = the case, or one of its service requests, was updated in the
--                   last 24 months (proposed history window)
--   migrated services = PA, Medical PA, Hub Enrollment
--
-- TROUBLESHOOTING
--   'Cannot resolve the collation conflict' : add COLLATE DATABASE_DEFAULT after the
--                                            string column on one side of the comparison.
--   'Invalid object name'                  : a table is missing; run 00_preflight first.
--   'Invalid column name'                  : the column is missing; run 00_preflight P3.
--
-- NOT RUN: written without access to your server. If a section errors, send the
-- message and the section name.
-- =============================================================================
USE [hubservices_repl];
GO
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;   -- counts only; do not block the replica

-- =============================================================================
-- SECTION S. Scope and temp tables (run first, once per window)
-- =============================================================================
IF OBJECT_ID('tempdb..#cfg')            IS NOT NULL DROP TABLE #cfg;
IF OBJECT_ID('tempdb..#cfg_phone_types') IS NOT NULL DROP TABLE #cfg_phone_types;
IF OBJECT_ID('tempdb..#cfg_services')   IS NOT NULL DROP TABLE #cfg_services;
IF OBJECT_ID('tempdb..#frm_program')    IS NOT NULL DROP TABLE #frm_program;
IF OBJECT_ID('tempdb..#sr_recent')      IS NOT NULL DROP TABLE #sr_recent;
IF OBJECT_ID('tempdb..#scope_case')     IS NOT NULL DROP TABLE #scope_case;
IF OBJECT_ID('tempdb..#scope_patient')  IS NOT NULL DROP TABLE #scope_patient;
IF OBJECT_ID('tempdb..#scope_sr')       IS NOT NULL DROP TABLE #scope_sr;
IF OBJECT_ID('tempdb..#scope_act')      IS NOT NULL DROP TABLE #scope_act;
IF OBJECT_ID('tempdb..#scope_attempt')  IS NOT NULL DROP TABLE #scope_attempt;
IF OBJECT_ID('tempdb..#frm_upload')     IS NOT NULL DROP TABLE #frm_upload;
IF OBJECT_ID('tempdb..#zip_territory')  IS NOT NULL DROP TABLE #zip_territory;
IF OBJECT_ID('tempdb..#npi_assignment') IS NOT NULL DROP TABLE #npi_assignment;
IF OBJECT_ID('tempdb..#counts')         IS NOT NULL DROP TABLE #counts;

-- S1. Parameters (single row)
SELECT CAST(DATEADD(MONTH, -24, SYSUTCDATETIME()) AS datetime2(0)) AS window_start,   -- HubServices times are UTC
       CAST(N'Field Reimbursement Manager' AS nvarchar(100))        AS frm_assignment_type,
       CAST(N'patient' AS nvarchar(50))                             AS patient_person_type
INTO #cfg;

-- S2. Phone type names that map to PATIENT_CONTACT (check the real names with 00_preflight P4 or H4)
SELECT v.name INTO #cfg_phone_types FROM (VALUES (N'home'), (N'work'), (N'cell')) v(name);

-- S3. Services that are migrated
SELECT v.name INTO #cfg_services FROM (VALUES (N'PA'), (N'Medical PA'), (N'Hub Enrollment')) v(name);

-- S4. FRM programs
SELECT DISTINCT bgu.brand_group_id
INTO #frm_program
FROM dbo.brand_groups_users bgu
JOIN dbo.case_assignment_types cat ON cat.id = bgu.case_assignment_type_id
CROSS JOIN #cfg k
WHERE cat.name = k.frm_assignment_type;
CREATE UNIQUE CLUSTERED INDEX ix_frm_program ON #frm_program (brand_group_id);

-- S5. Cases that have a service request updated inside the window
SELECT DISTINCT sr.case_id
INTO #sr_recent
FROM dbo.service_requests sr
CROSS JOIN #cfg k
WHERE sr.updated_at >= k.window_start
  AND sr.case_id IS NOT NULL;
CREATE UNIQUE CLUSTERED INDEX ix_sr_recent ON #sr_recent (case_id);

-- S6. In-scope cases (all) and whether each is inside the window
SELECT c.id                       AS case_id,
       b.brand_group_id           AS brand_group_id,
       CAST(CASE WHEN c.updated_at >= k.window_start OR r.case_id IS NOT NULL THEN 1 ELSE 0 END AS bit) AS in_window
INTO #scope_case
FROM dbo.cases c
JOIN dbo.brands b       ON b.id = c.brand_id
JOIN #frm_program fp    ON fp.brand_group_id = b.brand_group_id
CROSS JOIN #cfg k
LEFT JOIN #sr_recent r  ON r.case_id = c.id
WHERE c.deleted_at IS NULL
  AND c.is_test_case = 0;
CREATE UNIQUE CLUSTERED INDEX ix_scope_case ON #scope_case (case_id);

-- S7. Patients of in-scope cases
SELECT cp.person_id,
       MAX(CAST(sc.in_window AS int)) AS in_window
INTO #scope_patient
FROM dbo.case_people cp
JOIN dbo.person_types pt ON pt.id = cp.person_type_id
JOIN #scope_case sc      ON sc.case_id = cp.case_id
JOIN dbo.people pe       ON pe.id = cp.person_id AND pe.deleted_at IS NULL
CROSS JOIN #cfg k
WHERE pt.name = k.patient_person_type
GROUP BY cp.person_id;
CREATE UNIQUE CLUSTERED INDEX ix_scope_patient ON #scope_patient (person_id);

-- S8. Service requests of the migrated service types
SELECT sr.id,
       sc.brand_group_id,
       sc.in_window
INTO #scope_sr
FROM dbo.service_requests sr
JOIN #scope_case sc ON sc.case_id = sr.case_id
JOIN dbo.services s ON s.id = sr.service_id
JOIN #cfg_services ms ON ms.name = s.name
WHERE sr.deleted_at IS NULL;
CREATE UNIQUE CLUSTERED INDEX ix_scope_sr ON #scope_sr (id);

-- S9. Activities and attempts
SELECT a.id, s.brand_group_id, s.in_window
INTO #scope_act
FROM dbo.service_request_activities a
JOIN #scope_sr s ON s.id = a.service_request_id
WHERE a.deleted_at IS NULL;
CREATE UNIQUE CLUSTERED INDEX ix_scope_act ON #scope_act (id);

SELECT t.id, sa.in_window
INTO #scope_attempt
FROM dbo.service_request_activity_attempts t
JOIN #scope_act sa ON sa.id = t.service_request_activity_id
WHERE t.deleted_at IS NULL;
CREATE UNIQUE CLUSTERED INDEX ix_scope_attempt ON #scope_attempt (id);

-- S10. Territories: latest FRM ZIP upload per brand (persona_type 1 = Field Reimbursement Manager)
SELECT x.id, x.brand_id, x.created_at
INTO #frm_upload
FROM (
  SELECT u.id, u.brand_id, u.created_at,
         ROW_NUMBER() OVER (PARTITION BY u.brand_id ORDER BY u.created_at DESC, u.id DESC) AS rn
  FROM dbo.zip_to_terr_uploads u
  JOIN dbo.brands b    ON b.id = u.brand_id
  JOIN #frm_program fp ON fp.brand_group_id = b.brand_group_id
  WHERE u.persona_type = 1
) x
WHERE x.rn = 1;
CREATE UNIQUE CLUSTERED INDEX ix_frm_upload ON #frm_upload (id);

SELECT t.id
INTO #zip_territory
FROM dbo.territories t
JOIN #frm_upload fu ON fu.id = t.zip_to_terr_upload_id
WHERE t.deleted_at IS NULL;
CREATE UNIQUE CLUSTERED INDEX ix_zip_territory ON #zip_territory (id);

SELECT bguai.id, bguai.brand_group_user_id, bgu.brand_group_id, bgut.territory_id
INTO #npi_assignment
FROM dbo.brand_groups_users_assignment_identifiers bguai
JOIN dbo.brand_groups_users bgu          ON bgu.id = bguai.brand_group_user_id
JOIN #frm_program fp                     ON fp.brand_group_id = bgu.brand_group_id
JOIN dbo.assignment_identifiers ai       ON ai.id = bguai.assignment_identifier_id
JOIN dbo.assignment_identifier_types ait ON ait.id = ai.assignment_identifier_type_id AND ait.name = N'npi'
LEFT JOIN dbo.brand_group_user_assignment_identifier_territories bgut
       ON bgut.brand_group_user_assignment_identifier_id = bguai.id;

SELECT 'Section S done' AS status,
       (SELECT COUNT(*) FROM #frm_program)    AS frm_programs,
       (SELECT COUNT(*) FROM #scope_case)     AS scope_cases,
       (SELECT COUNT(*) FROM #scope_patient)  AS scope_patients,
       (SELECT COUNT(*) FROM #scope_sr)       AS scope_service_requests,
       (SELECT COUNT(*) FROM #scope_act)      AS scope_activities,
       (SELECT COUNT(*) FROM #scope_attempt)  AS scope_attempts;
GO


-- =============================================================================
-- H0. Size of every source table read by the migration (catalogue only, cheap)
--     Second result: tables in the list that do not exist in dbo.
-- =============================================================================
SELECT t.name AS source_table,
       SUM(CASE WHEN p.index_id IN (0, 1) THEN p.row_count ELSE 0 END)   AS est_rows,
       CAST(SUM(p.reserved_page_count) * 8 / 1024.0 AS decimal(18, 1))   AS reserved_mb
FROM sys.dm_db_partition_stats p
JOIN sys.tables t ON t.object_id = p.object_id
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN (
    'users','brands','brand_groups','brand_groups_users','case_assignment_types',
    'cases','case_people','person_types','people','people_identifiers',
    'people_identifiers_people','people_identifier_types','person_addresses',
    'person_phones','phone_types','person_emails','services','service_requests',
    'service_request_status_updates','service_request_status_reasons',
    'service_request_status_types','service_request_activities',
    'service_request_activity_attempts','service_request_activity_reasons',
    'service_activity_types','activity_outcomes','activity_completion_systems',
    'activity_notes','service_request_notes','escalations','escalation_notes',
    'adverse_events','provider_offices','person_provider_offices',
    'provider_office_contacts','provider_office_notes','zip_to_terr_uploads',
    'territories','territory_zip_codes','user_territories','assignment_identifiers',
    'assignment_identifier_types','brand_groups_users_assignment_identifiers',
    'brand_group_user_assignment_identifier_territories','persona_types',
    'documents','potential_case_matches','potential_case_match_match_statuses')
GROUP BY t.name
ORDER BY reserved_mb DESC;
GO


-- =============================================================================
-- H1. CRITICAL. Rows per target table (all in scope, and inside the window),
--     with the expected MIGRATION_XREF volume.
--       xref_rows_row_level   = one row per target row
--       xref_rows_field_level = rows x (mapped columns + 1), the 3 Dec field-level estimate
--     Needs SECTION S. Adverse events are counted only if the table exists.
-- =============================================================================
IF OBJECT_ID('tempdb..#counts') IS NOT NULL DROP TABLE #counts;
CREATE TABLE #counts (
  target_db    varchar(20)  NOT NULL,
  target_table varchar(120) NOT NULL,
  mapped_cols  int          NOT NULL,
  rows_all     bigint       NULL,
  rows_window  bigint       NULL
);

DECLARE @ae_all bigint = 0, @ae_win bigint = 0, @ae_note varchar(60) = 'adverse_events included';
IF OBJECT_ID('dbo.adverse_events') IS NOT NULL
BEGIN
  EXEC sp_executesql
       N'SELECT @a = COUNT_BIG(*), @w = ISNULL(SUM(CAST(s.in_window AS bigint)), 0)
         FROM dbo.adverse_events ae JOIN #scope_sr s ON s.id = ae.service_request_id',
       N'@a bigint OUTPUT, @w bigint OUTPUT', @a = @ae_all OUTPUT, @w = @ae_win OUTPUT;
END
ELSE
BEGIN
  SET @ae_note = 'adverse_events table not found: counted as 0';
END

INSERT #counts SELECT 'Vestra DB', 'APP_USER', 5, COUNT_BIG(*), COUNT_BIG(*) FROM dbo.users;

INSERT #counts SELECT 'Vestra DB', 'PATIENT', 5, COUNT_BIG(*), SUM(CAST(in_window AS bigint)) FROM #scope_patient;

INSERT #counts
SELECT 'Vestra DB', 'PATIENT_ADDRESS', 10, COUNT_BIG(*), SUM(CAST(sp.in_window AS bigint))
FROM dbo.person_addresses pa
JOIN #scope_patient sp ON sp.person_id = pa.person_id
WHERE pa.deleted_at IS NULL;

INSERT #counts
SELECT 'Vestra DB', 'PATIENT_CONTACT', 4,
       (SELECT COUNT_BIG(*) FROM dbo.person_phones ph
          JOIN #scope_patient sp ON sp.person_id = ph.person_id
          JOIN dbo.phone_types pt ON pt.id = ph.phone_type_id
          JOIN #cfg_phone_types cpt ON cpt.name = pt.name
         WHERE ph.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM dbo.person_emails pe
          JOIN #scope_patient sp ON sp.person_id = pe.person_id
         WHERE pe.deleted_at IS NULL),
       (SELECT COUNT_BIG(*) FROM dbo.person_phones ph
          JOIN #scope_patient sp ON sp.person_id = ph.person_id
          JOIN dbo.phone_types pt ON pt.id = ph.phone_type_id
          JOIN #cfg_phone_types cpt ON cpt.name = pt.name
         WHERE ph.deleted_at IS NULL AND sp.in_window = 1)
     + (SELECT COUNT_BIG(*) FROM dbo.person_emails pe
          JOIN #scope_patient sp ON sp.person_id = pe.person_id
         WHERE pe.deleted_at IS NULL AND sp.in_window = 1);

INSERT #counts
SELECT 'Vestra DB', 'ATTRIBUTE_VALUE', 6, COUNT_BIG(*), SUM(CAST(sp.in_window AS bigint))
FROM dbo.people_identifiers_people pip
JOIN #scope_patient sp ON sp.person_id = pip.person_id;

INSERT #counts SELECT 'Vestra DB', 'PATIENT_CASE', 9, COUNT_BIG(*), SUM(CAST(in_window AS bigint)) FROM #scope_case;

INSERT #counts SELECT 'Vestra DB', 'SERVICE', 8, COUNT_BIG(*), SUM(CAST(in_window AS bigint)) FROM #scope_sr;

INSERT #counts
SELECT 'Vestra DB', 'ACTIVITY (+ ACTIVITY_DETAIL, one each)', 10,
       (SELECT COUNT_BIG(*) FROM #scope_act)
     + (SELECT COUNT_BIG(*) FROM dbo.service_request_notes n JOIN #scope_sr s ON s.id = n.service_request_id WHERE n.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM dbo.escalations e JOIN #scope_sr s ON s.id = e.service_request_id)
     + @ae_all,
       (SELECT ISNULL(SUM(CAST(in_window AS bigint)), 0) FROM #scope_act)
     + (SELECT COUNT_BIG(*) FROM dbo.service_request_notes n JOIN #scope_sr s ON s.id = n.service_request_id WHERE n.deleted_at IS NULL AND s.in_window = 1)
     + (SELECT COUNT_BIG(*) FROM dbo.escalations e JOIN #scope_sr s ON s.id = e.service_request_id WHERE s.in_window = 1)
     + @ae_win;

INSERT #counts SELECT 'Vestra DB', 'ACTIVITY_STATUS_REASON', 3, COUNT_BIG(*), SUM(CAST(in_window AS bigint)) FROM #scope_attempt;

INSERT #counts
SELECT 'Vestra DB', 'ACTIVITY_NOTE', 2,
       (SELECT COUNT_BIG(*) FROM dbo.activity_notes an JOIN #scope_attempt t ON t.id = an.service_request_activity_attempt_id WHERE an.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM dbo.service_request_notes n JOIN #scope_sr s ON s.id = n.service_request_id WHERE n.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM dbo.escalation_notes en JOIN dbo.escalations e ON e.id = en.escalation_id JOIN #scope_sr s ON s.id = e.service_request_id),
       (SELECT COUNT_BIG(*) FROM dbo.activity_notes an JOIN #scope_attempt t ON t.id = an.service_request_activity_attempt_id WHERE an.deleted_at IS NULL AND t.in_window = 1)
     + (SELECT COUNT_BIG(*) FROM dbo.service_request_notes n JOIN #scope_sr s ON s.id = n.service_request_id WHERE n.deleted_at IS NULL AND s.in_window = 1)
     + (SELECT COUNT_BIG(*) FROM dbo.escalation_notes en JOIN dbo.escalations e ON e.id = en.escalation_id JOIN #scope_sr s ON s.id = e.service_request_id WHERE s.in_window = 1);

INSERT #counts
SELECT 'Vestra DB', 'PATIENT_CASE_PROVIDER_LOCATION (upper bound, before the MDM match)', 4,
       COUNT_BIG(*), SUM(CAST(sc.in_window AS bigint))
FROM dbo.person_provider_offices ppo
JOIN dbo.case_people cp  ON cp.person_id = ppo.person_id
JOIN dbo.person_types pt ON pt.id = cp.person_type_id
JOIN #scope_case sc      ON sc.case_id = cp.case_id
CROSS JOIN #cfg k
WHERE pt.name = k.patient_person_type;

INSERT #counts SELECT 'Vestra DB', 'PROVIDER_CONTACT', 7, COUNT_BIG(*), COUNT_BIG(*) FROM dbo.provider_office_contacts;

INSERT #counts
SELECT 'Vestra DB', 'PROVIDER_ENTITY_NOTE', 4,
       (SELECT COUNT_BIG(*) FROM dbo.provider_office_notes WHERE deleted_at IS NULL AND ISNULL(LTRIM(RTRIM(content)), N'') <> N'')
     + (SELECT COUNT_BIG(*) FROM dbo.provider_office_contacts WHERE ISNULL(LTRIM(RTRIM(notes)), N'') <> N''),
       NULL;

INSERT #counts
SELECT 'Vestra DB', 'PROVIDER_LOCATION (phone and fax update only)', 2, COUNT_BIG(*), COUNT_BIG(*)
FROM dbo.provider_offices WHERE deleted_at IS NULL;

INSERT #counts
SELECT 'Vestra DB', 'SERVICE_METADATA + SERVICE_METADATA_ATTRIBUTE (only option B or C)', 29,
       COUNT_BIG(*), SUM(CAST(s.in_window AS bigint))
FROM #scope_sr s
JOIN dbo.service_requests sr ON sr.id = s.id
JOIN dbo.services sv         ON sv.id = sr.service_id AND sv.name IN (N'PA', N'Medical PA');

INSERT #counts
SELECT 'FRM DB', 'TERRITORY', 3,
       (SELECT COUNT_BIG(*) FROM #zip_territory)
     + (SELECT COUNT_BIG(*) FROM (SELECT DISTINCT brand_group_id, territory_id FROM #npi_assignment WHERE territory_id IS NOT NULL) d)
     + (SELECT COUNT_BIG(DISTINCT brand_group_user_id) FROM #npi_assignment WHERE territory_id IS NULL),   -- synthetic
       NULL;

INSERT #counts
SELECT 'FRM DB', 'USER_TERRITORY', 6,
       (SELECT COUNT_BIG(*) FROM dbo.user_territories ut JOIN #zip_territory zt ON zt.id = ut.territory_id WHERE ut.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM (SELECT DISTINCT brand_group_user_id, ISNULL(territory_id, N'#synthetic') AS territory_key FROM #npi_assignment) d),
       NULL;

INSERT #counts
SELECT 'FRM DB', 'TERRITORY_MAPPING', 4,
       (SELECT COUNT_BIG(*) FROM dbo.territory_zip_codes tz JOIN #zip_territory zt ON zt.id = tz.territory_id WHERE tz.deleted_at IS NULL)
     + (SELECT COUNT_BIG(*) FROM #npi_assignment),
       NULL;

INSERT #counts
SELECT 'FRM DB', 'TERRITORY_MAPPING_LOAD_BATCH (placeholders)', 13,
       (SELECT 2 * COUNT_BIG(*) FROM #frm_program), NULL;

SELECT target_db, target_table, rows_all, rows_window, mapped_cols,
       rows_all                     AS xref_rows_row_level,
       rows_all * (mapped_cols + 1) AS xref_rows_field_level,
       CASE WHEN target_table LIKE 'ACTIVITY (%' THEN @ae_note ELSE '' END AS note
FROM #counts
ORDER BY target_db DESC, rows_all DESC;
GO


-- =============================================================================
-- H2. Programs: cases per FRM program (all, test, deleted, in scope, window)
--     and cases with no brand (PATIENT_CASE.program_code is NOT NULL)
-- =============================================================================
SELECT ISNULL(bg.name, N'(no brand)')                                         AS program,
       CASE WHEN fp.brand_group_id IS NOT NULL THEN 1 ELSE 0 END               AS is_frm_program,
       COUNT_BIG(*)                                                            AS cases_total,
       SUM(CASE WHEN c.is_test_case = 1 THEN 1 ELSE 0 END)                     AS test_cases,
       SUM(CASE WHEN c.is_test_case IS NULL THEN 1 ELSE 0 END)                 AS test_flag_null,
       SUM(CASE WHEN c.deleted_at IS NOT NULL THEN 1 ELSE 0 END)               AS deleted_cases,
       SUM(CASE WHEN c.is_test_case = 0 AND c.deleted_at IS NULL THEN 1 ELSE 0 END) AS live_cases,
       SUM(CASE WHEN c.is_test_case = 0 AND c.deleted_at IS NULL AND c.updated_at >= k.window_start THEN 1 ELSE 0 END) AS live_cases_updated_in_window,
       MIN(c.created_at)                                                       AS oldest_case,
       MAX(LEN(c.case_key))                                                    AS max_case_key_length
FROM dbo.cases c
CROSS JOIN #cfg k
LEFT JOIN dbo.brands b        ON b.id = c.brand_id
LEFT JOIN dbo.brand_groups bg ON bg.id = b.brand_group_id
LEFT JOIN #frm_program fp     ON fp.brand_group_id = b.brand_group_id
GROUP BY bg.name, fp.brand_group_id
ORDER BY cases_total DESC;
GO


-- =============================================================================
-- H3. CRITICAL. Patients of in-scope cases and the PATIENT constraints
--     date_of_birth NOT NULL, first name + middle name > 100,
--     patients on more than one case
-- =============================================================================
SELECT COUNT_BIG(*)                                                          AS patients,
       SUM(CASE WHEN pe.date_of_birth IS NULL THEN 1 ELSE 0 END)             AS dob_null,
       SUM(CASE WHEN pe.gender IS NULL THEN 1 ELSE 0 END)                    AS gender_null,
       SUM(CASE WHEN LEN(LTRIM(RTRIM(pe.first_name)) + ISNULL(N' ' + LTRIM(RTRIM(pe.middle_name)), N'')) > 100 THEN 1 ELSE 0 END) AS first_plus_middle_over_100,
       SUM(CASE WHEN pc.n_cases > 1 THEN 1 ELSE 0 END)                       AS patients_on_more_than_one_case
FROM #scope_patient sp
JOIN dbo.people pe ON pe.id = sp.person_id
LEFT JOIN (
  SELECT cp2.person_id, COUNT_BIG(*) AS n_cases
  FROM dbo.case_people cp2
  JOIN dbo.person_types pt2 ON pt2.id = cp2.person_type_id
  JOIN #scope_patient sp2   ON sp2.person_id = cp2.person_id
  CROSS JOIN #cfg k
  WHERE pt2.name = k.patient_person_type
  GROUP BY cp2.person_id
) pc ON pc.person_id = sp.person_id;

-- H3b. Identifiers of in-scope patients, by type (which type is the MDM ID?)
SELECT pit.name                                              AS identifier_type,
       COUNT_BIG(*)                                          AS identifiers,
       COUNT(DISTINCT pip.person_id)                         AS patients_with_one,
       MAX(LEN(idf.identifier))                              AS max_length,
       SUM(CASE WHEN LEN(idf.identifier) > 30 THEN 1 ELSE 0 END) AS over_30
FROM dbo.people_identifiers_people pip
JOIN #scope_patient sp            ON sp.person_id = pip.person_id
JOIN dbo.people_identifiers idf   ON idf.id = pip.people_identifier_id
JOIN dbo.people_identifier_types pit ON pit.id = idf.people_identifier_type_id
GROUP BY pit.name
ORDER BY identifiers DESC;
GO


-- =============================================================================
-- H3c. CRITICAL. PATIENT.patient_key (planned, VARCHAR(12), NOT NULL, unique)
--      from the HubServices identifier of type 'patient_key'. Counts people with
--      no key, several keys, and keys shared by several people.
-- =============================================================================
WITH person_key AS (
  SELECT sp.person_id,
         COUNT(DISTINCT UPPER(LTRIM(RTRIM(idf.identifier)))) AS keys,
         MIN(UPPER(LTRIM(RTRIM(idf.identifier))))            AS patient_key
  FROM #scope_patient sp
  JOIN dbo.people_identifiers_people pip ON pip.person_id = sp.person_id
  JOIN dbo.people_identifiers idf        ON idf.id = pip.people_identifier_id
  JOIN dbo.people_identifier_types pit   ON pit.id = idf.people_identifier_type_id AND pit.name = N'patient_key'
  GROUP BY sp.person_id
)
SELECT (SELECT COUNT(*) FROM #scope_patient)                                   AS patients_in_scope,
       SUM(CASE WHEN keys = 1 THEN 1 ELSE 0 END)                               AS with_one_key,
       SUM(CASE WHEN keys > 1 THEN 1 ELSE 0 END)                               AS with_several_keys,
       (SELECT COUNT(*) FROM #scope_patient) - COUNT(*)                        AS without_key,
       COUNT(DISTINCT CASE WHEN keys = 1 THEN patient_key END)                 AS distinct_keys,
       SUM(CASE WHEN keys = 1 THEN 1 ELSE 0 END)
         - COUNT(DISTINCT CASE WHEN keys = 1 THEN patient_key END)             AS people_merged_by_shared_key,
       SUM(CASE WHEN LEN(patient_key) > 12 THEN 1 ELSE 0 END)                  AS key_over_12,
       SUM(CASE WHEN patient_key COLLATE Latin1_General_100_BIN2
                     NOT LIKE 'P-[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]' THEN 1 ELSE 0 END) AS key_not_p_plus_6
FROM person_key;
GO


-- =============================================================================
-- H4. Patient addresses and contacts: value lists and lengths
--     PATIENT_CONTACT.contact_type allows PHONE_MOBILE, PHONE_HOME, PHONE_WORK,
--     EMAIL only: fax and sms phones have no target value.
--     Columns: check_failing = rows failing the check named in 'item';
--              extra_count   = see the note in each row.
-- =============================================================================
SELECT N'phone: ' + pt.name                                              AS item,
       COUNT_BIG(*)                                                      AS live_rows,
       SUM(CASE WHEN ph.phone_number NOT LIKE REPLICATE('[0-9]', 10) THEN 1 ELSE 0 END) AS check_failing,      -- not exactly 10 digits
       SUM(CASE WHEN ISNULL(ph.extension, '') <> '' THEN 1 ELSE 0 END)   AS extra_count                         -- with extension (dropped)
FROM dbo.person_phones ph
JOIN dbo.phone_types pt ON pt.id = ph.phone_type_id
WHERE ph.deleted_at IS NULL
GROUP BY pt.name
UNION ALL
SELECT N'email', COUNT_BIG(*),
       SUM(CASE WHEN email_address NOT LIKE '%_@_%._%' OR email_address LIKE '% %' THEN 1 ELSE 0 END),       -- not a valid-looking address
       CAST(NULL AS int)
FROM dbo.person_emails
WHERE deleted_at IS NULL
UNION ALL
SELECT N'address', COUNT_BIG(*),
       SUM(CASE WHEN LEN(address_1) > 250 OR LEN(address_2) > 250 THEN 1 ELSE 0 END),                        -- over 250
       SUM(CASE WHEN is_primary = 1 THEN 1 ELSE 0 END)                                                       -- is_primary (becomes PRIMARY)
FROM dbo.person_addresses
WHERE deleted_at IS NULL;
GO


-- =============================================================================
-- H5. Users: APP_USER constraints (first and last name NOT NULL, e-mail merge)
-- =============================================================================
SELECT COUNT_BIG(*)                                                          AS users,
       SUM(CASE WHEN deleted_at IS NOT NULL THEN 1 ELSE 0 END)               AS deleted_users,
       SUM(CASE WHEN full_name IS NULL THEN 1 ELSE 0 END)                    AS full_name_null,
       SUM(CASE WHEN CHARINDEX(N' ', LTRIM(RTRIM(full_name))) = 0 THEN 1 ELSE 0 END) AS one_word_name,
       SUM(CASE WHEN LEN(cmm_user_email) > 255 THEN 1 ELSE 0 END)            AS email_over_255,
       COUNT_BIG(*) - COUNT(DISTINCT LOWER(LTRIM(RTRIM(cmm_user_email))))    AS repeated_emails,
       (SELECT COUNT(DISTINCT bgu.user_id)
          FROM dbo.brand_groups_users bgu
          JOIN dbo.case_assignment_types cat ON cat.id = bgu.case_assignment_type_id
          CROSS JOIN #cfg k
         WHERE cat.name = k.frm_assignment_type)                            AS frm_users
FROM dbo.users;
GO


-- =============================================================================
-- H6. CRITICAL. Services per service name and program (confirm the service
--     names used in SECTION S), and the SERVICE constraints
--     case_id NOT NULL, source_service_id 30
-- =============================================================================
SELECT s.name                                                                 AS service_name,
       ISNULL(bg.name, N'(no case or brand)')                                 AS program,
       COUNT_BIG(*)                                                           AS service_requests,
       SUM(CASE WHEN sr.case_id IS NULL THEN 1 ELSE 0 END)                    AS no_case,
       SUM(CASE WHEN LEN(sr.source_identifier) > 30 THEN 1 ELSE 0 END)        AS source_identifier_over_30,
       SUM(CASE WHEN sr.source_identifier IS NULL THEN 1 ELSE 0 END)          AS source_identifier_null,
       SUM(CASE WHEN sr.updated_at >= k.window_start THEN 1 ELSE 0 END)       AS updated_in_window
FROM dbo.service_requests sr
CROSS JOIN #cfg k
JOIN dbo.services s           ON s.id = sr.service_id
LEFT JOIN dbo.cases c         ON c.id = sr.case_id
LEFT JOIN dbo.brands b        ON b.id = c.brand_id
LEFT JOIN dbo.brand_groups bg ON bg.id = b.brand_group_id
WHERE sr.deleted_at IS NULL
GROUP BY s.name, bg.name
ORDER BY service_requests DESC;

-- H6b. Growth: new service requests per week, last 12 weeks (sizes the deltas)
SELECT CAST(DATEADD(WEEK, DATEDIFF(WEEK, 0, created_at), 0) AS date) AS week_start,
       COUNT_BIG(*)                                                   AS new_service_requests
FROM dbo.service_requests
WHERE created_at >= DATEADD(WEEK, -12, SYSUTCDATETIME())
GROUP BY DATEADD(WEEK, DATEDIFF(WEEK, 0, created_at), 0)
ORDER BY week_start;
GO


-- =============================================================================
-- H7. CRITICAL. Activities per program and the activity-related constraints
--     (needs SECTION S; persona_types must exist)
-- =============================================================================
SELECT ISNULL(bg.name, N'(no program)')                                        AS program,
       COUNT_BIG(*)                                                            AS activities,
       SUM(CASE WHEN pt.name = N'field_reimbursement_manager' THEN 1 ELSE 0 END) AS activities_of_frm_types,
       COUNT(DISTINCT a.service_activity_type_id)                              AS activity_types_used
FROM dbo.service_request_activities a
JOIN #scope_sr s                       ON s.id = a.service_request_id
JOIN dbo.service_activity_types t      ON t.id = a.service_activity_type_id
LEFT JOIN dbo.persona_types pt         ON pt.id = t.persona_type_id
LEFT JOIN dbo.brand_groups bg          ON bg.id = s.brand_group_id
WHERE a.deleted_at IS NULL
GROUP BY bg.name
ORDER BY activities DESC;

-- H7b. Lengths that do not fit the activity targets (whole table, live rows)
SELECT 'service_request_activity_reasons.reason_text > 500' AS check_item,
       SUM(CASE WHEN LEN(reason_text) > 500 THEN 1 ELSE 0 END) AS failing, COUNT_BIG(*) AS live_rows
FROM dbo.service_request_activity_reasons WHERE deleted_at IS NULL
UNION ALL
SELECT 'activity_outcomes.name > 50 (needs a UniCon short code)',
       SUM(CASE WHEN LEN(name) > 50 THEN 1 ELSE 0 END), COUNT_BIG(*)
FROM dbo.activity_outcomes WHERE deleted_at IS NULL
UNION ALL
SELECT 'service_activity_types in use (UniCon activity type map)',
       CAST(NULL AS int), COUNT_BIG(*)
FROM dbo.service_activity_types WHERE deleted_at IS NULL;
GO

-- H7c. Adverse events by creator: FRM users only are proposed for loading.
--      Skipped with a message if the adverse_events table is not in this database.
IF OBJECT_ID('dbo.adverse_events') IS NULL
BEGIN
  SELECT 'adverse_events table not found in this database: H7c skipped' AS note;
END
ELSE
BEGIN
  EXEC sp_executesql N'
    SELECT x.creator,
           COUNT_BIG(*)        AS adverse_events,
           MAX(x.desc_len)     AS max_description_length
    FROM (
      SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.brand_groups_users bgu
                                JOIN dbo.case_assignment_types cat ON cat.id = bgu.case_assignment_type_id
                               WHERE bgu.user_id = ae.user_id AND cat.name = N''Field Reimbursement Manager'')
                  THEN ''created by an FRM user'' ELSE ''created by another persona or unknown'' END AS creator,
             LEN(ae.adverse_event_description) AS desc_len
      FROM dbo.adverse_events ae
    ) x
    GROUP BY x.creator;';
END
GO


-- =============================================================================
-- H8. Providers: offices, contacts and notes, and the case-to-office coverage
--     PROVIDER_ENTITY_NOTE.note_text NOT NULL and 1000
-- =============================================================================
SELECT (SELECT COUNT(*) FROM dbo.provider_offices WHERE deleted_at IS NULL)                         AS live_offices,
       (SELECT COUNT(*) FROM dbo.provider_office_contacts)                                           AS contacts,
       (SELECT COUNT(*) FROM dbo.provider_office_contacts WHERE deleted_at IS NOT NULL)              AS contacts_archived,
       (SELECT COUNT(*) FROM dbo.provider_office_contacts WHERE LEN(notes) > 1000)                   AS contact_notes_over_1000,
       (SELECT COUNT(*) FROM dbo.provider_office_notes WHERE deleted_at IS NULL)                     AS live_office_notes,
       (SELECT COUNT(*) FROM dbo.provider_office_notes WHERE deleted_at IS NULL AND ISNULL(LTRIM(RTRIM(content)), N'') = N'') AS office_notes_empty,
       (SELECT COUNT(*) FROM dbo.provider_office_notes WHERE deleted_at IS NULL AND LEN(content) > 1000) AS office_notes_over_1000,
       (SELECT COUNT(DISTINCT person_id) FROM dbo.person_provider_offices)                           AS patients_with_an_office;
GO


-- =============================================================================
-- H9. CRITICAL. Territories for the FRM DB: ZIP uploads and NPI assignments
--     per program; NPI rows without a territory need a synthetic one.
--     Columns: invalid_zip_or_npi = ZIP rows not 5 or 5+4 digits / NPI not 10 digits
--              user_territories    = ZIP: user_territories on the upload / NPI: distinct FRM users
-- =============================================================================
SELECT 'ZIP' AS match_type, bg.name AS program,
       COUNT(DISTINCT t.id)                                                    AS territories,
       COUNT_BIG(tz.id)                                                        AS mapping_rows,
       SUM(CASE WHEN tz.id IS NOT NULL
                 AND tz.zip_code NOT LIKE '[0-9][0-9][0-9][0-9][0-9]'
                 AND tz.zip_code NOT LIKE '[0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9]'
                THEN 1 ELSE 0 END)                                             AS invalid_zip_or_npi,
       MAX(uc.n)                                                               AS user_territories,
       CAST(NULL AS bigint)                                                    AS npi_rows_without_territory,
       MAX(fu.created_at)                                                      AS latest_upload
FROM #frm_upload fu
JOIN dbo.brands b        ON b.id = fu.brand_id
JOIN dbo.brand_groups bg ON bg.id = b.brand_group_id
JOIN dbo.territories t   ON t.zip_to_terr_upload_id = fu.id AND t.deleted_at IS NULL
LEFT JOIN dbo.territory_zip_codes tz ON tz.territory_id = t.id AND tz.deleted_at IS NULL
LEFT JOIN (
  SELECT t2.zip_to_terr_upload_id AS upload_id, COUNT_BIG(*) AS n
  FROM dbo.user_territories ut
  JOIN dbo.territories t2 ON t2.id = ut.territory_id
  WHERE ut.deleted_at IS NULL
  GROUP BY t2.zip_to_terr_upload_id
) uc ON uc.upload_id = fu.id
GROUP BY bg.name, fu.id
UNION ALL
SELECT 'NPI', bg.name,
       COUNT(DISTINCT bgut.territory_id),
       COUNT_BIG(*),
       SUM(CASE WHEN ai.identifier LIKE '%[^0-9]%' OR LEN(ai.identifier) <> 10 THEN 1 ELSE 0 END),
       COUNT(DISTINCT bgu.user_id),
       SUM(CASE WHEN bgut.id IS NULL THEN CAST(1 AS bigint) ELSE CAST(0 AS bigint) END),
       CAST(NULL AS datetime2)
FROM dbo.brand_groups_users_assignment_identifiers bguai
JOIN dbo.brand_groups_users bgu          ON bgu.id = bguai.brand_group_user_id
JOIN dbo.case_assignment_types cat       ON cat.id = bgu.case_assignment_type_id AND cat.name = N'Field Reimbursement Manager'
JOIN dbo.brand_groups bg                 ON bg.id = bgu.brand_group_id
JOIN dbo.assignment_identifiers ai       ON ai.id = bguai.assignment_identifier_id
JOIN dbo.assignment_identifier_types ait ON ait.id = ai.assignment_identifier_type_id AND ait.name = N'npi'
LEFT JOIN dbo.brand_group_user_assignment_identifier_territories bgut
       ON bgut.brand_group_user_assignment_identifier_id = bguai.id
GROUP BY bg.name
ORDER BY match_type, program;

-- H9b. NPI territory names that do not fit TERRITORY.territory_name 250
SELECT COUNT_BIG(*)                                                   AS npi_territories,
       SUM(CASE WHEN LEN(territory_name) > 250 THEN 1 ELSE 0 END)    AS name_over_250,
       SUM(CASE WHEN LEN(territory_id) > 50 THEN 1 ELSE 0 END)       AS code_over_50
FROM dbo.brand_group_user_assignment_identifier_territories;
GO

-- Optional clean-up when finished (temp tables also disappear when the window closes)
-- DROP TABLE #cfg, #cfg_phone_types, #cfg_services, #frm_program, #sr_recent, #scope_case,
--            #scope_patient, #scope_sr, #scope_act, #scope_attempt, #frm_upload,
--            #zip_territory, #npi_assignment, #counts;
