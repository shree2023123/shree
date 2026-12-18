/*
===============================================================================
FRM LOOKUP DATA EXTRACTION QUERIES
Source: hubservices-master repository db/schema.rb
Dialect: PostgreSQL
Purpose: Extract FRM lookup/configuration values and their relationships.

Notes:
- These are SELECT-only queries; they do not modify data.
- The repository schema defines table/column structure, not the current
  production lookup values. Run against the target database to retrieve values.
- "Active" filtering is applied only where the schema has deleted_at.
===============================================================================
*/

-- 00. Confirm database and schema context
SELECT current_database() AS database_name,
       current_schema()   AS schema_name,
       current_timestamp  AS extracted_at;


/* ---------------------------------------------------------------------------
   01. CASE ASSIGNMENT TYPES
   Purpose: Assignment category used by brand_groups_users and case_assignments.
--------------------------------------------------------------------------- */
SELECT
    cat.id,
    cat.name,
    cat.created_at,
    cat.updated_at
FROM case_assignment_types AS cat
ORDER BY cat.name;


/* ---------------------------------------------------------------------------
   02. ASSIGNMENT IDENTIFIER TYPES
   Purpose: Classifies assignment identifiers (for example, NPI if configured).
--------------------------------------------------------------------------- */
SELECT
    ait.id,
    ait.name,
    ait.created_at,
    ait.updated_at
FROM assignment_identifier_types AS ait
ORDER BY ait.name;


/* ---------------------------------------------------------------------------
   03. PERSONA TYPES
   Purpose: Persona classification used by FRM and activity/queue configuration.
--------------------------------------------------------------------------- */
SELECT
    pt.id,
    pt.name,
    pt.created_at,
    pt.updated_at
FROM persona_types AS pt
ORDER BY pt.name;


/* ---------------------------------------------------------------------------
   04. SERVICE ACTIVITY TYPES
   Purpose: Defines service activity classification and scheduling behavior.
   Includes persona association and activity outcome group association.
--------------------------------------------------------------------------- */
SELECT
    sat.id,
    sat.name,
    sat.display_name,
    sat.persona_type_id,
    pt.name AS persona_type_name,
    sat.activity_outcome_group_id,
    sat.frequency,
    sat.initial_delay,
    sat.dispatch_time_of_day,
    sat.is_automated,
    sat.is_singleton,
    sat.manually_scheduleable,
    sat.deleted_at,
    CASE WHEN sat.deleted_at IS NULL THEN 'ACTIVE' ELSE 'INACTIVE' END AS record_status,
    sat.created_at,
    sat.updated_at
FROM service_activity_types AS sat
LEFT JOIN persona_types AS pt
       ON pt.id = sat.persona_type_id
ORDER BY sat.name;


/* Active service activity types only */
SELECT
    sat.id,
    sat.name,
    sat.display_name,
    sat.persona_type_id,
    pt.name AS persona_type_name,
    sat.activity_outcome_group_id,
    sat.frequency,
    sat.initial_delay,
    sat.dispatch_time_of_day,
    sat.is_automated,
    sat.is_singleton,
    sat.manually_scheduleable
FROM service_activity_types AS sat
LEFT JOIN persona_types AS pt
       ON pt.id = sat.persona_type_id
WHERE sat.deleted_at IS NULL
ORDER BY sat.name;


/* ---------------------------------------------------------------------------
   05. USER TERRITORY CRITERIA TYPES
   Purpose: Defines the criterion categories used by user_territory_criteria.
--------------------------------------------------------------------------- */
SELECT
    uct.id,
    uct.name,
    uct.created_at,
    uct.updated_at
FROM user_territory_criteria_types AS uct
ORDER BY uct.name;


/* Show criteria type usage in FRM user territory criteria */
SELECT
    uct.id AS criteria_type_id,
    uct.name AS criteria_type_name,
    COUNT(utc.id) AS criteria_record_count
FROM user_territory_criteria_types AS uct
LEFT JOIN user_territory_criteria AS utc
       ON utc.user_territory_criteria_type_id = uct.id
GROUP BY uct.id, uct.name
ORDER BY uct.name;


/* ---------------------------------------------------------------------------
   06. CASE ASSIGNMENT METHODS
   Purpose: Describes how a case assignment was made.
--------------------------------------------------------------------------- */
SELECT
    cam.id,
    cam.name,
    cam.created_at,
    cam.updated_at
FROM case_assignment_methods AS cam
ORDER BY cam.name;


/* Show case assignment method usage */
SELECT
    cam.id AS assignment_method_id,
    cam.name AS assignment_method_name,
    COUNT(ca.id) AS case_assignment_count
FROM case_assignment_methods AS cam
LEFT JOIN case_assignments AS ca
       ON ca.case_assignment_method_id = cam.id
GROUP BY cam.id, cam.name
ORDER BY cam.name;


/* ---------------------------------------------------------------------------
   07. BRANDS / PROGRAM CONFIGURATION
   Purpose: Brand values associated with brand groups and territory uploads.
--------------------------------------------------------------------------- */
SELECT
    b.id,
    b.name AS brand_name,
    b.brand_group_id,
    bg.name AS brand_group_name,
    b.created_at,
    b.updated_at,
    b.deleted_at,
    CASE WHEN b.deleted_at IS NULL THEN 'ACTIVE' ELSE 'INACTIVE' END AS record_status
FROM brands AS b
LEFT JOIN brand_groups AS bg
       ON bg.id = b.brand_group_id
ORDER BY bg.name, b.name;


/* Active brands only */
SELECT
    b.id,
    b.name AS brand_name,
    b.brand_group_id,
    bg.name AS brand_group_name
FROM brands AS b
LEFT JOIN brand_groups AS bg
       ON bg.id = b.brand_group_id
WHERE b.deleted_at IS NULL
ORDER BY bg.name, b.name;


/* ---------------------------------------------------------------------------
   08. FRM LOOKUP RELATIONSHIP / FOREIGN-KEY VALUE CHECKS
   These queries show the lookup IDs and names used by operational records.
--------------------------------------------------------------------------- */

-- Case assignment type usage
SELECT
    cat.id AS case_assignment_type_id,
    cat.name AS case_assignment_type_name,
    COUNT(DISTINCT bgu.id) AS brand_group_user_count,
    COUNT(DISTINCT ca.id) AS case_assignment_count
FROM case_assignment_types AS cat
LEFT JOIN brand_groups_users AS bgu
       ON bgu.case_assignment_type_id = cat.id
LEFT JOIN case_assignments AS ca
       ON ca.case_assignment_type_id = cat.id
GROUP BY cat.id, cat.name
ORDER BY cat.name;


-- Assignment identifier type usage
SELECT
    ait.id AS assignment_identifier_type_id,
    ait.name AS assignment_identifier_type_name,
    COUNT(ai.id) AS assignment_identifier_count
FROM assignment_identifier_types AS ait
LEFT JOIN assignment_identifiers AS ai
       ON ai.assignment_identifier_type_id = ait.id
GROUP BY ait.id, ait.name
ORDER BY ait.name;


-- Persona usage in service activity types
SELECT
    pt.id AS persona_type_id,
    pt.name AS persona_type_name,
    COUNT(sat.id) AS service_activity_type_count
FROM persona_types AS pt
LEFT JOIN service_activity_types AS sat
       ON sat.persona_type_id = pt.id
GROUP BY pt.id, pt.name
ORDER BY pt.name;


-- Persona usage in activity queues
SELECT
    pt.id AS persona_type_id,
    pt.name AS persona_type_name,
    COUNT(q.id) AS activity_queue_count
FROM persona_types AS pt
LEFT JOIN service_request_activity_queues AS q
       ON q.persona_type_id = pt.id
GROUP BY pt.id, pt.name
ORDER BY pt.name;


/* ---------------------------------------------------------------------------
   09. ADDITIONAL FRM-RELATED CONFIGURATION: SERVICE REQUEST ACTIVITY QUEUES
   Included because it is persona-driven configuration, although it was not
   one of the seven primary lookup entries in the inventory.
--------------------------------------------------------------------------- */
SELECT
    q.id,
    q.name,
    q.description,
    q.persona_type_id,
    pt.name AS persona_type_name,
    q.display_limit,
    q.deleted_at,
    CASE WHEN q.deleted_at IS NULL THEN 'ACTIVE' ELSE 'INACTIVE' END AS record_status,
    q.created_at,
    q.updated_at
FROM service_request_activity_queues AS q
LEFT JOIN persona_types AS pt
       ON pt.id = q.persona_type_id
ORDER BY pt.name, q.name;


/* ---------------------------------------------------------------------------
   10. LOOKUP TABLE ROW COUNTS
   Quick inventory of configured values in the seven primary lookup tables.
--------------------------------------------------------------------------- */
SELECT 'case_assignment_types' AS table_name, COUNT(*) AS row_count
FROM case_assignment_types
UNION ALL
SELECT 'assignment_identifier_types', COUNT(*)
FROM assignment_identifier_types
UNION ALL
SELECT 'persona_types', COUNT(*)
FROM persona_types
UNION ALL
SELECT 'service_activity_types', COUNT(*)
FROM service_activity_types
UNION ALL
SELECT 'user_territory_criteria_types', COUNT(*)
FROM user_territory_criteria_types
UNION ALL
SELECT 'case_assignment_methods', COUNT(*)
FROM case_assignment_methods
UNION ALL
SELECT 'brands', COUNT(*)
FROM brands
ORDER BY table_name;


/* ---------------------------------------------------------------------------
   11. OPTIONAL: FIND DISTINCT VALUES USED BY FRM
   Useful for validating whether configured lookup rows are actually referenced.
--------------------------------------------------------------------------- */

-- Distinct assignment identifier types currently used
SELECT DISTINCT
    ait.id,
    ait.name
FROM assignment_identifiers AS ai
JOIN assignment_identifier_types AS ait
  ON ait.id = ai.assignment_identifier_type_id
ORDER BY ait.name;

-- Distinct service activity types currently used by service request activities
SELECT DISTINCT
    sat.id,
    sat.name,
    sat.display_name
FROM service_request_activities AS sra
JOIN service_activity_types AS sat
  ON sat.id = sra.service_activity_type_id
ORDER BY sat.name;


/*
===============================================================================
END OF SCRIPT

Important:
- The schema confirms the columns and relationships, but does not establish
  the actual configured lookup rows or their business meanings in production.
- Validate the target schema/search_path before running.
- If your deployment uses a schema other than the current search_path, qualify
  table names, for example: public.case_assignment_types.
===============================================================================
*/
