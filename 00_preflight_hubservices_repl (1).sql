-- =============================================================================
-- 00_preflight_hubservices_repl.sql   (T-SQL, SQL Server)
-- Run this FIRST, in a query window connected to hubservices_repl.
-- Read-only. Returns small result sets only. No patient values.
--
-- Why this exists: the original 01_hubservices_load_sizing.sql is PostgreSQL syntax
-- (FILTER, ::, DISTINCT ON, interval, ~). hubservices_repl runs on SQL Server, so
-- that file fails with syntax errors. 01_hubservices_load_sizing_tsql.sql is the
-- SQL Server version. This script checks that every table and column it reads exists.
-- =============================================================================
USE [hubservices_repl];
GO
SET NOCOUNT ON;

-- P1. Where am I? (expect hubservices_repl on the analytics SQL Server)
SELECT @@SERVERNAME AS server_name, DB_NAME() AS database_name, @@VERSION AS sql_server_version;

-- P2. Tables the load-sizing script reads that do NOT exist in dbo (expect none)
SELECT v.table_name AS missing_table
FROM (VALUES
  ('users'),
  ('brands'),
  ('brand_groups'),
  ('brand_groups_users'),
  ('case_assignment_types'),
  ('cases'),
  ('case_people'),
  ('person_types'),
  ('people'),
  ('people_identifiers'),
  ('people_identifiers_people'),
  ('people_identifier_types'),
  ('person_addresses'),
  ('person_phones'),
  ('phone_types'),
  ('person_emails'),
  ('services'),
  ('service_requests'),
  ('service_request_activities'),
  ('service_request_activity_attempts'),
  ('service_request_activity_reasons'),
  ('service_activity_types'),
  ('activity_outcomes'),
  ('activity_notes'),
  ('service_request_notes'),
  ('escalations'),
  ('escalation_notes'),
  ('adverse_events'),
  ('provider_offices'),
  ('person_provider_offices'),
  ('provider_office_contacts'),
  ('provider_office_notes'),
  ('zip_to_terr_uploads'),
  ('territories'),
  ('territory_zip_codes'),
  ('user_territories'),
  ('assignment_identifiers'),
  ('assignment_identifier_types'),
  ('brand_groups_users_assignment_identifiers'),
  ('brand_group_user_assignment_identifier_territories'),
  ('persona_types')
) v(table_name)
LEFT JOIN sys.tables t ON t.name = v.table_name AND t.schema_id = SCHEMA_ID('dbo')
WHERE t.object_id IS NULL
ORDER BY v.table_name;

-- P3. Columns the load-sizing script reads that do NOT exist (expect none).
--     Tables already missing in P2 are not repeated here.
SELECT v.table_name, v.column_name AS missing_column
FROM (VALUES
  ('users','id'),
  ('users','full_name'),
  ('users','cmm_user_email'),
  ('users','deleted_at'),
  ('brands','id'),
  ('brands','brand_group_id'),
  ('brand_groups','id'),
  ('brand_groups','name'),
  ('brand_groups_users','id'),
  ('brand_groups_users','brand_group_id'),
  ('brand_groups_users','user_id'),
  ('brand_groups_users','case_assignment_type_id'),
  ('case_assignment_types','id'),
  ('case_assignment_types','name'),
  ('cases','id'),
  ('cases','brand_id'),
  ('cases','case_key'),
  ('cases','deleted_at'),
  ('cases','is_test_case'),
  ('cases','created_at'),
  ('cases','updated_at'),
  ('case_people','case_id'),
  ('case_people','person_id'),
  ('case_people','person_type_id'),
  ('person_types','id'),
  ('person_types','name'),
  ('people','id'),
  ('people','first_name'),
  ('people','middle_name'),
  ('people','date_of_birth'),
  ('people','gender'),
  ('people','deleted_at'),
  ('people_identifiers','id'),
  ('people_identifiers','identifier'),
  ('people_identifiers','people_identifier_type_id'),
  ('people_identifiers_people','person_id'),
  ('people_identifiers_people','people_identifier_id'),
  ('people_identifier_types','id'),
  ('people_identifier_types','name'),
  ('person_addresses','person_id'),
  ('person_addresses','address_1'),
  ('person_addresses','address_2'),
  ('person_addresses','is_primary'),
  ('person_addresses','deleted_at'),
  ('person_phones','person_id'),
  ('person_phones','phone_type_id'),
  ('person_phones','phone_number'),
  ('person_phones','extension'),
  ('person_phones','deleted_at'),
  ('phone_types','id'),
  ('phone_types','name'),
  ('person_emails','person_id'),
  ('person_emails','email_address'),
  ('person_emails','deleted_at'),
  ('services','id'),
  ('services','name'),
  ('service_requests','id'),
  ('service_requests','case_id'),
  ('service_requests','service_id'),
  ('service_requests','source_identifier'),
  ('service_requests','created_at'),
  ('service_requests','updated_at'),
  ('service_requests','deleted_at'),
  ('service_request_activities','id'),
  ('service_request_activities','service_request_id'),
  ('service_request_activities','service_activity_type_id'),
  ('service_request_activities','deleted_at'),
  ('service_request_activity_attempts','id'),
  ('service_request_activity_attempts','service_request_activity_id'),
  ('service_request_activity_attempts','deleted_at'),
  ('service_request_activity_reasons','reason_text'),
  ('service_request_activity_reasons','deleted_at'),
  ('service_activity_types','id'),
  ('service_activity_types','persona_type_id'),
  ('service_activity_types','deleted_at'),
  ('activity_outcomes','name'),
  ('activity_outcomes','deleted_at'),
  ('activity_notes','service_request_activity_attempt_id'),
  ('activity_notes','deleted_at'),
  ('service_request_notes','service_request_id'),
  ('service_request_notes','deleted_at'),
  ('escalations','id'),
  ('escalations','service_request_id'),
  ('escalation_notes','escalation_id'),
  ('adverse_events','service_request_id'),
  ('adverse_events','user_id'),
  ('adverse_events','adverse_event_description'),
  ('provider_offices','deleted_at'),
  ('person_provider_offices','person_id'),
  ('provider_office_contacts','notes'),
  ('provider_office_contacts','deleted_at'),
  ('provider_office_notes','content'),
  ('provider_office_notes','deleted_at'),
  ('zip_to_terr_uploads','id'),
  ('zip_to_terr_uploads','brand_id'),
  ('zip_to_terr_uploads','persona_type'),
  ('zip_to_terr_uploads','created_at'),
  ('territories','id'),
  ('territories','zip_to_terr_upload_id'),
  ('territories','deleted_at'),
  ('territory_zip_codes','id'),
  ('territory_zip_codes','territory_id'),
  ('territory_zip_codes','zip_code'),
  ('territory_zip_codes','deleted_at'),
  ('user_territories','territory_id'),
  ('user_territories','user_id'),
  ('user_territories','deleted_at'),
  ('assignment_identifiers','id'),
  ('assignment_identifiers','assignment_identifier_type_id'),
  ('assignment_identifiers','identifier'),
  ('assignment_identifier_types','id'),
  ('assignment_identifier_types','name'),
  ('brand_groups_users_assignment_identifiers','id'),
  ('brand_groups_users_assignment_identifiers','brand_group_user_id'),
  ('brand_groups_users_assignment_identifiers','assignment_identifier_id'),
  ('brand_group_user_assignment_identifier_territories','id'),
  ('brand_group_user_assignment_identifier_territories','brand_group_user_assignment_identifier_id'),
  ('brand_group_user_assignment_identifier_territories','territory_id'),
  ('brand_group_user_assignment_identifier_territories','territory_name'),
  ('persona_types','id'),
  ('persona_types','name')
) v(table_name, column_name)
JOIN sys.tables t  ON t.name = v.table_name AND t.schema_id = SCHEMA_ID('dbo')
LEFT JOIN sys.columns c ON c.object_id = t.object_id AND c.name = v.column_name
WHERE c.column_id IS NULL
ORDER BY v.table_name, v.column_name;

-- P4. Lookup values the script filters on. Check these names match the script:
--       person_types            : 'patient'
--       case_assignment_types   : 'Field Reimbursement Manager'
--       assignment_identifier_types : 'npi'
--       people_identifier_types : 'patient_key'
--       services                : 'PA', 'Medical PA', 'Hub Enrollment'
--       persona_types           : 'field_reimbursement_manager'
--       phone_types             : the script assumes 'home', 'work', 'cell' (edit in section S of 01 if different)
DECLARE @sql nvarchar(max) = N'';
SELECT @sql = @sql + CASE WHEN @sql = N'' THEN N'' ELSE N' UNION ALL ' END
       + N'SELECT ''' + t.name + N''' AS lookup_table, CAST(id AS bigint) AS id, CAST(name AS nvarchar(200)) AS name FROM dbo.' + QUOTENAME(t.name)
FROM sys.tables t
WHERE t.schema_id = SCHEMA_ID('dbo')
  AND t.name IN ('person_types','phone_types','case_assignment_types','assignment_identifier_types',
                 'persona_types','people_identifier_types','services');
IF @sql <> N''
BEGIN
  SET @sql = N'SELECT * FROM (' + @sql + N') u ORDER BY lookup_table, id';
  EXEC sp_executesql @sql;
END
GO

-- P5. Flag columns that the PostgreSQL schema says are NOT NULL but the replica may allow NULL
SELECT COUNT_BIG(*)                                              AS cases_total,
       SUM(CASE WHEN is_test_case IS NULL THEN 1 ELSE 0 END)     AS cases_is_test_case_null,
       SUM(CASE WHEN brand_id IS NULL THEN 1 ELSE 0 END)         AS cases_brand_id_null
FROM dbo.cases;

-- P6. Can I create a temp table? (01 builds its scope in temp tables)
CREATE TABLE #can_create (x int);
DROP TABLE #can_create;
SELECT 'OK: temp tables can be created' AS temp_table_check;
