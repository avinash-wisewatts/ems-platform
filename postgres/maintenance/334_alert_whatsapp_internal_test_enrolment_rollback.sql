-- ============================================================================
-- Rollback of migration 334 (WhatsApp internal test enrolment, staging/test).
--
-- Restores the exact migration 333 bodies of analytics.alert_whatsapp_enqueue
-- and analytics.claim_whatsapp_deliveries (only Legal-APPROVED wording is
-- eligible again), removes the internal test recipient(s) recorded under
-- WA-INTERNAL-TEST-1 (any PENDING delivery is suppressed RECIPIENT_REMOVED by
-- the 333 trigger), switches WhatsApp off for a rule left without
-- recipients, deletes the WA-INTERNAL-TEST-1 wording row and drops the
-- enrolment register (incl. its audit-relevant rows -- the admin audit events
-- written by enrol/revoke are kept) and the 334 functions.
--
-- Delivery history is kept (rows keep their masked number and the version
-- text). Customer recipients, WA-OPTIN-1 and the send switches are not
-- touched. Run with explicit authorisation, BEFORE any rollback of 333.
-- ============================================================================

BEGIN;

-- Migration 335 (synthetic delivery test) redefines claim_whatsapp_deliveries
-- again: roll it back first (postgres/maintenance/335_alert_whatsapp_synthetic_test_rollback.sql).
DO $order$
BEGIN
    IF EXISTS (SELECT 1 FROM admin.schema_migrations WHERE migration_id = '335_alert_whatsapp_synthetic_test') THEN
        RAISE EXCEPTION 'Rollback 334 refused: migration 335 is applied; run its rollback first.';
    END IF;
END;
$order$;

DO $report$
BEGIN
    RAISE NOTICE 'Rollback 334: % enrolment(s) (% unrevoked), % internal test recipient(s) to remove.',
        (SELECT count(*) FROM analytics.alert_whatsapp_internal_test_enrolments),
        (SELECT count(*) FROM analytics.alert_whatsapp_internal_test_enrolments WHERE revoked_at IS NULL),
        (SELECT count(*) FROM analytics.alert_rule_whatsapp_recipients WHERE consent_statement_version = 'WA-INTERNAL-TEST-1');
END;
$report$;

-- 1. The 333 function bodies (verbatim).

CREATE OR REPLACE FUNCTION analytics.alert_whatsapp_enqueue(p_alert_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, metadata
AS $function$
#variable_conflict use_column
DECLARE
    c_quiet  CONSTANT INTERVAL := INTERVAL '60 minutes';
    v_alert  analytics.alerts;
    v_now    TIMESTAMPTZ;
    v_site   RECORD;
    v_queued INTEGER;
BEGIN
    SELECT * INTO v_alert FROM analytics.alerts AS a WHERE a.alert_id = p_alert_id;
    IF NOT FOUND OR v_alert.state <> 'ACTIVE' OR v_alert.rule_id IS NULL THEN
        RETURN 0;
    END IF;
    IF NOT COALESCE((SELECT c.sending_enabled FROM analytics.alert_whatsapp_delivery_control AS c WHERE c.id = 1), FALSE) THEN
        RETURN 0;
    END IF;
    -- WhatsApp on for this rule, and settings, rule and alert agree on the tenant.
    IF NOT EXISTS (
        SELECT 1
        FROM analytics.alert_rule_whatsapp_settings AS s
        JOIN analytics.alert_rules AS r ON r.rule_id = s.rule_id
        WHERE s.rule_id = v_alert.rule_id AND s.enabled
          AND s.site_id = v_alert.site_id AND s.organization_id = v_alert.organization_id
          AND r.site_id = v_alert.site_id AND r.organization_id = v_alert.organization_id
          AND r.deleted_at IS NULL AND r.enabled
    ) THEN
        RETURN 0;
    END IF;

    v_now := COALESCE(v_alert.last_evaluated_at, clock_timestamp());
    SELECT s.name, s.timezone INTO v_site FROM metadata.sites AS s WHERE s.id = v_alert.site_id;

    WITH candidates AS (
        SELECT r.recipient_id, r.phone_e164, r.consent_statement_version, r.consent_business_name,
               CASE
                   WHEN r.consent_state <> 'CONFIRMED' OR r.opted_out_at IS NOT NULL THEN 'OPTED_OUT'
                   WHEN st.legal_review_status IS DISTINCT FROM 'APPROVED' THEN 'CONSENT_NOT_APPROVED'
                   WHEN EXISTS (
                       SELECT 1 FROM analytics.alert_whatsapp_deliveries AS d
                       WHERE d.rule_id = v_alert.rule_id AND d.recipient_id = r.recipient_id
                         AND d.status IN ('PENDING', 'SUBMITTED', 'SENT', 'DELIVERED')
                         AND d.created_at > v_now - c_quiet
                   ) THEN 'QUIET_PERIOD'
               END AS suppress_reason
        FROM analytics.alert_rule_whatsapp_recipients AS r
        LEFT JOIN analytics.alert_whatsapp_consent_statements AS st ON st.version = r.consent_statement_version
        WHERE r.rule_id = v_alert.rule_id
    ), inserted AS (
        INSERT INTO analytics.alert_whatsapp_deliveries (
            alert_id, rule_id, recipient_id, organization_id, site_id, phone_e164, phone_masked,
            consent_statement_version, message, status, status_reason, next_attempt_at, created_at, updated_at
        )
        SELECT v_alert.alert_id, v_alert.rule_id, c.recipient_id, v_alert.organization_id, v_alert.site_id,
               CASE WHEN c.suppress_reason IS NULL THEN c.phone_e164 END,
               analytics.alert_whatsapp_mask_phone(c.phone_e164),
               c.consent_statement_version,
               jsonb_build_object(
                   'business_name', c.consent_business_name,
                   'site_name', v_site.name,
                   'site_timezone', v_site.timezone,
                   'rule_name', v_alert.rule_name,
                   'asset_name', v_alert.asset_name,
                   'parameter_name', v_alert.parameter_name,
                   'qualifier', v_alert.qualifier,
                   'unit_symbol', v_alert.unit_symbol,
                   'comparator', v_alert.comparator,
                   'threshold', v_alert.threshold,
                   'tolerance', v_alert.tolerance,
                   'trigger_value', v_alert.trigger_value,
                   'triggered_at', v_alert.triggered_at
               ),
               CASE WHEN c.suppress_reason IS NULL THEN 'PENDING' ELSE 'SUPPRESSED' END,
               c.suppress_reason,
               CASE WHEN c.suppress_reason IS NULL THEN v_now END,
               v_now, v_now
        FROM candidates AS c
        ON CONFLICT (alert_id, recipient_id) DO NOTHING
        RETURNING status
    )
    SELECT count(*) FILTER (WHERE status = 'PENDING') INTO v_queued FROM inserted;
    RETURN v_queued;
END;
$function$;

CREATE OR REPLACE FUNCTION analytics.claim_whatsapp_deliveries(
    p_worker_id TEXT,
    p_limit     INTEGER,
    p_lease     INTERVAL,
    p_now       TIMESTAMPTZ DEFAULT clock_timestamp()
)
RETURNS TABLE (delivery_id UUID, phone_e164 TEXT, message JSONB, attempts INTEGER, created_at TIMESTAMPTZ)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, metadata
AS $function$
#variable_conflict use_column
DECLARE
    c_window  CONSTANT INTERVAL := INTERVAL '60 minutes';
    v         analytics.alert_whatsapp_deliveries;
    v_enabled BOOLEAN;
    v_reason  TEXT;
BEGIN
    IF p_worker_id IS NULL OR btrim(p_worker_id) = '' OR length(p_worker_id) > 128
       OR p_limit IS NULL OR p_limit < 1 OR p_limit > 100
       OR p_lease IS NULL OR p_lease <= INTERVAL '0' OR p_lease > INTERVAL '10 minutes' OR p_now IS NULL THEN
        RAISE EXCEPTION 'claim_whatsapp_deliveries: invalid arguments' USING ERRCODE = '22023';
    END IF;
    v_enabled := COALESCE((SELECT c.sending_enabled FROM analytics.alert_whatsapp_delivery_control AS c WHERE c.id = 1), FALSE);

    FOR v IN
        SELECT d.*
        FROM analytics.alert_whatsapp_deliveries AS d
        WHERE d.status = 'PENDING' AND d.next_attempt_at <= p_now
          AND (d.lease_expires_at IS NULL OR d.lease_expires_at < p_now)
        ORDER BY d.next_attempt_at, d.created_at, d.delivery_id
        LIMIT p_limit
        FOR UPDATE SKIP LOCKED
    LOOP
        IF v.send_started_at IS NOT NULL THEN
            UPDATE analytics.alert_whatsapp_deliveries AS d
            SET status = 'FAILED', status_reason = 'SEND_UNCONFIRMED', last_error_code = 'LEASE_EXPIRED',
                failed_at = p_now, phone_e164 = NULL, next_attempt_at = NULL,
                lease_owner = NULL, lease_expires_at = NULL, send_started_at = NULL, updated_at = p_now
            WHERE d.delivery_id = v.delivery_id;
            CONTINUE;
        END IF;

        v_reason := CASE
            WHEN NOT v_enabled THEN 'SENDING_DISABLED'
            WHEN v.created_at < p_now - c_window THEN 'EXPIRED'
            WHEN NOT EXISTS (
                SELECT 1 FROM analytics.alerts AS a
                WHERE a.alert_id = v.alert_id AND a.state = 'ACTIVE'
                  AND a.site_id = v.site_id AND a.organization_id = v.organization_id
            ) THEN 'ALERT_NOT_ACTIVE'
            WHEN NOT EXISTS (
                SELECT 1
                FROM analytics.alert_rule_whatsapp_settings AS s
                JOIN analytics.alert_rules AS r ON r.rule_id = s.rule_id
                WHERE s.rule_id = v.rule_id AND s.enabled AND s.site_id = v.site_id
                  AND s.organization_id = v.organization_id AND r.deleted_at IS NULL AND r.enabled
            ) THEN 'WHATSAPP_OFF'
            WHEN NOT EXISTS (
                SELECT 1
                FROM analytics.alert_rule_whatsapp_recipients AS rc
                JOIN analytics.alert_whatsapp_consent_statements AS st ON st.version = rc.consent_statement_version
                WHERE rc.recipient_id = v.recipient_id AND rc.rule_id = v.rule_id AND rc.phone_e164 = v.phone_e164
                  AND rc.consent_state = 'CONFIRMED' AND rc.opted_out_at IS NULL
                  AND st.legal_review_status = 'APPROVED'
            ) THEN 'RECIPIENT_NOT_ELIGIBLE'
        END;

        IF v_reason IS NOT NULL THEN
            UPDATE analytics.alert_whatsapp_deliveries AS d
            SET status = CASE WHEN v_reason = 'EXPIRED' THEN 'FAILED' ELSE 'SUPPRESSED' END,
                status_reason = v_reason,
                failed_at = CASE WHEN v_reason = 'EXPIRED' THEN p_now END,
                phone_e164 = NULL, next_attempt_at = NULL, lease_owner = NULL, lease_expires_at = NULL,
                updated_at = p_now
            WHERE d.delivery_id = v.delivery_id;
            CONTINUE;
        END IF;

        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET lease_owner = p_worker_id, lease_expires_at = p_now + p_lease, attempts = d.attempts + 1, updated_at = p_now
        WHERE d.delivery_id = v.delivery_id;

        delivery_id := v.delivery_id;
        phone_e164 := v.phone_e164;
        message := v.message;
        attempts := v.attempts + 1;
        created_at := v.created_at;
        RETURN NEXT;
    END LOOP;
END;
$function$;

ALTER FUNCTION analytics.alert_whatsapp_enqueue(uuid) OWNER TO ems_admin;
REVOKE ALL ON FUNCTION analytics.alert_whatsapp_enqueue(uuid) FROM PUBLIC;
ALTER FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) OWNER TO ems_admin;
REVOKE ALL ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) TO ems_app;
COMMENT ON FUNCTION analytics.claim_whatsapp_deliveries(TEXT, INTEGER, INTERVAL, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): lease up to p_limit due PENDING deliveries, re-checking the kill switch, 60-minute window, Active alert, WhatsApp settings and recipient eligibility (Legal-APPROVED consent) first; non-qualifying rows become SUPPRESSED (or FAILED/EXPIRED) and are not returned.';

-- 2. Internal test configuration.

CREATE TEMP TABLE rollback_334_rules ON COMMIT DROP AS
SELECT DISTINCT rule_id FROM analytics.alert_rule_whatsapp_recipients WHERE consent_statement_version = 'WA-INTERNAL-TEST-1';

DELETE FROM analytics.alert_rule_whatsapp_recipients WHERE consent_statement_version = 'WA-INTERNAL-TEST-1';

UPDATE analytics.alert_rule_whatsapp_settings AS s
SET enabled = FALSE, revision = s.revision + 1, updated_at = clock_timestamp()
WHERE s.enabled
  AND s.rule_id IN (SELECT rule_id FROM rollback_334_rules)
  AND NOT EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_recipients AS x WHERE x.rule_id = s.rule_id);

DELETE FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-INTERNAL-TEST-1';

-- 3. 334 objects.

DROP FUNCTION IF EXISTS analytics.revoke_whatsapp_internal_test(BIGINT, TEXT);
DROP FUNCTION IF EXISTS analytics.enrol_whatsapp_internal_test_recipient(UUID, TEXT, BIGINT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN);
DROP FUNCTION IF EXISTS analytics.alert_whatsapp_internal_test_eligible(UUID, TEXT, TEXT);
DROP TABLE IF EXISTS analytics.alert_whatsapp_internal_test_enrolments;

DELETE FROM admin.schema_migrations WHERE migration_id = '334_alert_whatsapp_internal_test_enrolment';

COMMIT;
