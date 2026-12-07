-- ============================================================================
-- Rollback of migration 335 (WhatsApp synthetic delivery test, staging/test).
--
-- Restores the exact migration 334 body of analytics.claim_whatsapp_deliveries
-- and the exact migration 333 body of analytics.record_whatsapp_send_result,
-- deletes the synthetic delivery record(s) (they belong to no alert, rule,
-- tenant or customer recipient, so nothing else refers to them), restores the
-- NOT NULL alert columns of analytics.alert_whatsapp_deliveries, drops the
-- synthetic test register and the 335 functions, and deletes the
-- WA-INTERNAL-SYNTHETIC-1 wording row. The admin audit events written by the
-- operator functions are kept.
--
-- Alert deliveries, customer recipients, the 334 enrolment register,
-- WA-OPTIN-1 and the send switches are not touched. Run with explicit
-- authorisation, BEFORE any rollback of 334.
-- ============================================================================

BEGIN;

DO $report$
BEGIN
    RAISE NOTICE 'Rollback 335: % synthetic test(s) (% open), % synthetic delivery record(s) to delete.',
        (SELECT count(*) FROM analytics.alert_whatsapp_synthetic_tests),
        (SELECT count(*) FROM analytics.alert_whatsapp_synthetic_tests WHERE state <> 'CLOSED'),
        (SELECT count(*) FROM analytics.alert_whatsapp_deliveries WHERE synthetic_test_id IS NOT NULL);
END;
$report$;

-- 1. The 334 / 333 function bodies (verbatim).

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
                  -- 334: Legal-approved wording, or the enrolled internal test recipient.
                  AND (st.legal_review_status = 'APPROVED'
                       OR analytics.alert_whatsapp_internal_test_eligible(rc.rule_id, rc.phone_e164, rc.consent_statement_version))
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

CREATE OR REPLACE FUNCTION analytics.record_whatsapp_send_result(
    p_delivery_id         UUID,
    p_worker_id           TEXT,
    p_outcome             TEXT,
    p_provider_message_id TEXT,
    p_error_code          TEXT,
    p_retry_at            TIMESTAMPTZ,
    p_now                 TIMESTAMPTZ DEFAULT clock_timestamp()
)
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics
AS $function$
#variable_conflict use_column
DECLARE
    c_window       CONSTANT INTERVAL := INTERVAL '60 minutes';
    c_max_attempts CONSTANT INTEGER := 6;
    v              analytics.alert_whatsapp_deliveries;
    v_event        RECORD;
BEGIN
    IF p_outcome IS NULL OR p_outcome NOT IN ('SUBMITTED', 'RETRY', 'FAILED')
       OR (p_outcome = 'SUBMITTED' AND (p_provider_message_id IS NULL OR p_provider_message_id !~ '^[A-Za-z0-9_.=:+/-]{1,128}$'))
       OR (p_outcome = 'RETRY' AND p_retry_at IS NULL)
       OR (p_error_code IS NOT NULL AND p_error_code !~ '^[A-Za-z0-9_.:-]{1,64}$') THEN
        RAISE EXCEPTION 'record_whatsapp_send_result: invalid arguments' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v FROM analytics.alert_whatsapp_deliveries AS d
    WHERE d.delivery_id = p_delivery_id
      AND ((d.status = 'PENDING' AND d.lease_owner = p_worker_id)
           -- A late acceptance of a send whose lease lapsed: only the worker
           -- that started it can hold a provider id for it, so record it.
           OR (p_outcome = 'SUBMITTED' AND d.status = 'FAILED' AND d.status_reason = 'SEND_UNCONFIRMED'
               AND d.provider_message_id IS NULL))
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    IF p_outcome = 'SUBMITTED' THEN
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET status = 'SUBMITTED', status_reason = NULL, failed_at = NULL,
            provider_message_id = p_provider_message_id, submitted_at = p_now,
            phone_e164 = NULL, next_attempt_at = NULL, lease_owner = NULL, lease_expires_at = NULL,
            send_started_at = NULL, last_error_code = NULL, updated_at = p_now
        WHERE d.delivery_id = p_delivery_id;
        -- Receipts that overtook this result.
        FOR v_event IN
            SELECT e.status, e.status_at, e.error_code
            FROM analytics.alert_whatsapp_status_events AS e
            WHERE e.provider_message_id = p_provider_message_id
            ORDER BY CASE e.status WHEN 'sent' THEN 1 WHEN 'delivered' THEN 2 WHEN 'read' THEN 3 ELSE 4 END
        LOOP
            PERFORM analytics.alert_whatsapp_apply_status(p_delivery_id, v_event.status, v_event.status_at, v_event.error_code);
        END LOOP;
        DELETE FROM analytics.alert_whatsapp_status_events AS e WHERE e.provider_message_id = p_provider_message_id;
    ELSIF p_outcome = 'RETRY' AND v.attempts < c_max_attempts AND p_retry_at <= v.created_at + c_window THEN
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET next_attempt_at = p_retry_at, lease_owner = NULL, lease_expires_at = NULL, send_started_at = NULL,
            last_error_code = p_error_code, updated_at = p_now
        WHERE d.delivery_id = p_delivery_id;
    ELSE
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET status = 'FAILED',
            status_reason = CASE WHEN p_outcome = 'RETRY' THEN 'RETRIES_EXHAUSTED'
                                 WHEN p_error_code = 'NOT_ALLOWLISTED' THEN 'NOT_ALLOWLISTED'
                                 ELSE 'PROVIDER_REJECTED' END,
            failed_at = p_now, last_error_code = p_error_code,
            phone_e164 = NULL, next_attempt_at = NULL, lease_owner = NULL, lease_expires_at = NULL,
            send_started_at = NULL, updated_at = p_now
        WHERE d.delivery_id = p_delivery_id;
    END IF;
    RETURN (SELECT d.status FROM analytics.alert_whatsapp_deliveries AS d WHERE d.delivery_id = p_delivery_id);
END;
$function$;

ALTER FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) OWNER TO ems_admin;
REVOKE ALL ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) TO ems_app;
ALTER FUNCTION analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz) OWNER TO ems_admin;
REVOKE ALL ON FUNCTION analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz) TO ems_app;
COMMENT ON FUNCTION analytics.claim_whatsapp_deliveries(TEXT, INTEGER, INTERVAL, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): lease up to p_limit due PENDING deliveries, re-checking the kill switch, 60-minute window, Active alert, WhatsApp settings and recipient eligibility (Legal-APPROVED consent, or the migration 334 internal test enrolment) first; non-qualifying rows become SUPPRESSED (or FAILED/EXPIRED) and are not returned.';
COMMENT ON FUNCTION analytics.record_whatsapp_send_result(UUID, TEXT, TEXT, TEXT, TEXT, TIMESTAMPTZ, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): outcome SUBMITTED | RETRY | FAILED of a leased delivery. Returns the new status, or NULL if the lease was lost. Clears the full number once nothing more will be sent.';

-- 2. The outbox: synthetic records out, alert columns NOT NULL again.

DELETE FROM analytics.alert_whatsapp_deliveries WHERE synthetic_test_id IS NOT NULL;

ALTER TABLE analytics.alert_whatsapp_deliveries
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_kind_chk,
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_synthetic_version_chk,
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_synthetic_fk,
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_synthetic_uq;
ALTER TABLE analytics.alert_whatsapp_deliveries DROP COLUMN IF EXISTS synthetic_test_id;
ALTER TABLE analytics.alert_whatsapp_deliveries
    ALTER COLUMN alert_id SET NOT NULL,
    ALTER COLUMN rule_id SET NOT NULL,
    ALTER COLUMN recipient_id SET NOT NULL,
    ALTER COLUMN organization_id SET NOT NULL,
    ALTER COLUMN site_id SET NOT NULL;

-- 3. 335 objects.

DROP FUNCTION IF EXISTS analytics.get_whatsapp_synthetic_test(UUID);
DROP FUNCTION IF EXISTS analytics.close_whatsapp_synthetic_test(BIGINT, TEXT);
DROP FUNCTION IF EXISTS analytics.enqueue_whatsapp_synthetic_test(UUID, BIGINT);
DROP FUNCTION IF EXISTS analytics.authorise_whatsapp_synthetic_test(TEXT, BIGINT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN);
DROP FUNCTION IF EXISTS analytics.alert_whatsapp_synthetic_operator_ok(BIGINT);
DROP FUNCTION IF EXISTS analytics.alert_whatsapp_synthetic_claim_reason(UUID, TEXT, INTEGER, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ);
DROP TABLE IF EXISTS analytics.alert_whatsapp_synthetic_tests;

DELETE FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-INTERNAL-SYNTHETIC-1';

DELETE FROM admin.schema_migrations WHERE migration_id = '335_alert_whatsapp_synthetic_test';

COMMIT;
