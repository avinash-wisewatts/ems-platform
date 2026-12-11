-- ============================================================================
-- Migration 337
-- Least-privilege database role for the report worker (ADR-025 A92)
--
-- The report worker (src.report_worker_main) schedules, generates and stores
-- the Create report PDFs. Every database call it makes is one of the 15
-- SECURITY DEFINER functions below (owner ems_admin, pinned search_path): the
-- worker's own queue functions (migrations 329 / 330) and the portal-scoped
-- reads, which re-derive tenant scope from the portal user id they are given
-- (the site's automation account or the requesting administrator, checked by
-- analytics.site_report_read_identity_problem before each attempt). It reads
-- and writes no table or view directly.
--
-- This migration creates ems_report_worker with exactly that: USAGE on schema
-- analytics and EXECUTE on those functions. No table, view, sequence or other
-- routine privilege; no membership in any role. It replaces ems_app (which
-- also holds the administration writes) for the report worker only; ems_app
-- and every other role, function body, owner, table, job and row are
-- unchanged.
--
-- The role is created NOLOGIN, so it cannot connect until an operator enables
-- it (a separately approved step; no secret in the repository):
--     ALTER ROLE ems_report_worker LOGIN PASSWORD '<from the secret store>';
--
-- Every environment: required on production (A92); on staging the worker may
-- stay on ems_app (A91).
--
-- Rollback: postgres/maintenance/337_report_worker_role_rollback.sql
-- ============================================================================

CREATE TEMP TABLE migration_337_functions (signature text PRIMARY KEY) ON COMMIT DROP;

INSERT INTO migration_337_functions (signature)
SELECT format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
FROM pg_proc AS p
JOIN pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'analytics'
  AND p.proname IN (
    -- queue (src.site_report_worker; migrations 329 / 330)
    'schedule_due_site_reports',
    'claim_site_report_attempt',
    'extend_site_report_lease',
    'defer_site_report_attempt',
    'complete_site_report_attempt',
    'fail_site_report_attempt',
    'purge_site_reports',
    'site_report_read_identity_problem',
    'get_site_report_worker_settings',
    'get_site_report_retrospective_baselines',
    -- report data (src.report_engine.ems_loader)
    'get_portal_analytics_catalog',
    'get_portal_asset_energy_series',
    'get_portal_asset_measurements_1m',
    'get_analytics_energy_resolution_floors',
    'get_analytics_point_resolution_floors'
  );

DO $pre$
DECLARE
    v_names integer;
    v_problem text;
BEGIN
    SELECT count(DISTINCT split_part(signature, '(', 1)) INTO v_names FROM migration_337_functions;
    IF v_names <> 15 THEN
        RAISE EXCEPTION 'Migration 337 precondition failed: % of 15 report worker functions exist.', v_names;
    END IF;
    SELECT string_agg(DISTINCT p.oid::regprocedure::text, ', ') INTO v_problem
    FROM pg_proc AS p
    JOIN pg_namespace AS n ON n.oid = p.pronamespace
    JOIN migration_337_functions AS f
      ON f.signature = format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
    WHERE NOT p.prosecdef;
    IF v_problem IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 337 precondition failed: not SECURITY DEFINER: %', v_problem;
    END IF;
END
$pre$;

DO $role$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ems_report_worker') THEN
        CREATE ROLE ems_report_worker
            NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
    END IF;
END
$role$;

COMMENT ON ROLE ems_report_worker IS
'ADR-025 A92 / migration 337: report worker (src.report_worker_main). USAGE on schema analytics and EXECUTE on the 15 SECURITY DEFINER functions the worker calls; nothing else. Created NOLOGIN; an operator enables LOGIN with a password from the secret store.';

GRANT USAGE ON SCHEMA analytics TO ems_report_worker;

DO $grant$
DECLARE
    v_signature regprocedure;
BEGIN
    FOR v_signature IN
        SELECT p.oid::regprocedure
        FROM pg_proc AS p
        JOIN pg_namespace AS n ON n.oid = p.pronamespace
        JOIN migration_337_functions AS f
          ON f.signature = format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
        ORDER BY 1::text
    LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO ems_report_worker', v_signature);
    END LOOP;
END
$grant$;

DO $post$
DECLARE
    v_role pg_roles%ROWTYPE;
    v_extra text;
BEGIN
    SELECT * INTO v_role FROM pg_roles WHERE rolname = 'ems_report_worker';
    IF v_role.rolsuper OR v_role.rolbypassrls OR v_role.rolcreaterole OR v_role.rolcreatedb
       OR EXISTS (SELECT 1 FROM pg_auth_members WHERE member = v_role.oid) THEN
        RAISE EXCEPTION 'Migration 337 postcondition failed: ems_report_worker has elevated attributes or a role membership.';
    END IF;

    -- Nothing granted to the role itself beyond the list above.
    SELECT string_agg(x.object, ', ' ORDER BY x.object) INTO v_extra
    FROM (
        SELECT c.oid::regclass::text AS object
        FROM pg_class AS c CROSS JOIN LATERAL aclexplode(c.relacl) AS a
        WHERE a.grantee = v_role.oid
        UNION ALL
        SELECT p.oid::regprocedure::text
        FROM pg_proc AS p CROSS JOIN LATERAL aclexplode(p.proacl) AS a
        JOIN pg_namespace AS n ON n.oid = p.pronamespace
        WHERE a.grantee = v_role.oid
          AND format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))
              NOT IN (SELECT signature FROM migration_337_functions)
    ) AS x;
    IF v_extra IS NOT NULL THEN
        RAISE EXCEPTION 'Migration 337 postcondition failed: unexpected privileges: %', v_extra;
    END IF;
END
$post$;
