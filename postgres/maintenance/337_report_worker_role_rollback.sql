-- Rollback of migration 337 (ems_report_worker, ADR-025 A92).
-- Run only with the report worker stopped, or moved back to another role.
-- Removes the role and its grants; no data or other role changes. The ledger
-- row admin.schema_migrations '337_report_worker_role' is the operator's to
-- remove if the migration is to be applied again.
BEGIN;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_stat_activity WHERE usename = 'ems_report_worker') THEN
        RAISE EXCEPTION 'ems_report_worker is connected: stop the report worker first.';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ems_report_worker') THEN
        REVOKE ALL ON ALL FUNCTIONS IN SCHEMA analytics FROM ems_report_worker;
        REVOKE USAGE ON SCHEMA analytics FROM ems_report_worker;
        DROP ROLE ems_report_worker;
    END IF;
END
$$;
COMMIT;
