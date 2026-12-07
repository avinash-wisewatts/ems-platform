-- ============================================================================
-- 335 -- WhatsApp synthetic delivery test (ADR-026 Phase 2). STAGING / TEST ONLY.
--
-- Product Owner authorisation (2026-12-07): ONE controlled end-to-end staging
-- delivery to the WiseWatts-owned, Meta-verified test handset, using a
-- clearly labelled SYNTHETIC message instead of a real alert occurrence
-- (Coimbatore telemetry is down, so the AHU-2 rule of 334 cannot fire).
--
-- Nothing here creates, changes or reads as an alert: no row is written to
-- analytics.alerts, analytics.alert_rules, analytics.alert_rule_whatsapp_settings
-- or analytics.alert_rule_whatsapp_recipients. The synthetic message goes
-- through the SAME outbox, sender, provider client, at-most-once in-flight
-- marker, allowlist and receipt webhook as an alert message, so the whole
-- delivery path is exercised without touching customer alert processing.
--
-- This is NOT a Legal approval and records none: WA-OPTIN-1 stays PENDING.
-- The synthetic delivery is recorded under its own wording version
-- WA-INTERNAL-SYNTHETIC-1 (truthful text; legal_review_status 'PENDING';
-- retired at creation, so it is never current and never shown).
--
-- What this adds:
--   1. analytics.alert_whatsapp_synthetic_tests -- the auditable authorisation:
--      number (held only while the test is open), Product Owner name and
--      reference, WiseWatts-owned + Meta-verified attestations, expiry (at
--      most 2 hours), state AUTHORISED -> ENQUEUED -> CLOSED. At most ONE open
--      test in the database. Single use.
--   2. analytics.alert_whatsapp_deliveries gains synthetic_test_id (UNIQUE: one
--      delivery per test). alert_id, rule_id, recipient_id, organization_id
--      and site_id become nullable, and a CHECK keeps an alert delivery exactly
--      as strict as before (all five present) while a synthetic delivery has
--      all five NULL -- no tenant, site, rule or recipient, so it never appears
--      in a portal rule history. Only a synthetic delivery may use
--      WA-INTERNAL-SYNTHETIC-1, and it may use nothing else.
--   3. claim_whatsapp_deliveries: ONE added branch for synthetic deliveries
--      (switch on, 60-minute window, attempts = 0, test ENQUEUED and unexpired,
--      same number, no WhatsApp configuration or internal enrolment in force).
--      Alert deliveries keep the 334 body byte for byte.
--   4. record_whatsapp_send_result: a RETRY outcome of a synthetic delivery is
--      FAILED / RETRY_NOT_ALLOWED -- it is never sent a second time. Otherwise
--      the 333 body byte for byte.
--   5. Operator-only functions (psql as ems_admin / superuser; no grant to
--      ems_app, ems_customer_api or any other role), each audited with the
--      masked number only:
--        analytics.authorise_whatsapp_synthetic_test(...)
--        analytics.enqueue_whatsapp_synthetic_test(...)
--        analytics.close_whatsapp_synthetic_test(...)
--        analytics.get_whatsapp_synthetic_test(...)
--
-- Unchanged: the enqueue trigger and alert_whatsapp_enqueue (334), both send
-- switches (env + analytics.alert_whatsapp_delivery_control, still FALSE),
-- the sender's allowlist, the receipt functions, masked history, retention.
-- No application code changes: the sender reads delivery_id, phone_e164,
-- message and attempts only; receipts match by provider message id.
-- Production: scoped staging|test (postgres/migration_environment_scope.csv);
-- production deploys refuse it.
--
-- Rollback: postgres/maintenance/335_alert_whatsapp_synthetic_test_rollback.sql
-- (restores the 334 / 333 bodies; run it BEFORE the 334 rollback).
-- ============================================================================

DO $pre$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM admin.schema_migrations WHERE migration_id = '334_alert_whatsapp_internal_test_enrolment') THEN
        RAISE EXCEPTION 'Migration 335 precondition failed: migration 334 (WhatsApp internal test enrolment) is not applied.';
    END IF;
    IF to_regclass('analytics.alert_whatsapp_deliveries') IS NULL
       OR to_regclass('analytics.alert_whatsapp_internal_test_enrolments') IS NULL
       OR to_regprocedure('analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)') IS NULL
       OR to_regprocedure('analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz)') IS NULL THEN
        RAISE EXCEPTION 'Migration 335 precondition failed: the WhatsApp delivery objects of 333 / 334 are missing.';
    END IF;
END;
$pre$;


-- ----------------------------------------------------------------------------
-- 1. Synthetic test register.
-- ----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS analytics.alert_whatsapp_synthetic_tests
(
    synthetic_test_id          UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    phone_e164                 TEXT,
    phone_masked               TEXT        NOT NULL,
    authorised_by_name         TEXT        NOT NULL,
    authorised_by_role         TEXT        NOT NULL,
    authorisation_reference    TEXT        NOT NULL,
    wisewatts_owned_attested   BOOLEAN     NOT NULL,
    meta_verified_attested     BOOLEAN     NOT NULL,
    recorded_by                BIGINT      NOT NULL REFERENCES admin.portal_users (portal_user_id),
    authorised_at              TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at                 TIMESTAMPTZ NOT NULL,
    state                      TEXT        NOT NULL DEFAULT 'AUTHORISED',
    delivery_id                UUID,
    enqueued_at                TIMESTAMPTZ,
    enqueued_by                BIGINT      REFERENCES admin.portal_users (portal_user_id),
    closed_at                  TIMESTAMPTZ,
    closed_by                  BIGINT      REFERENCES admin.portal_users (portal_user_id),
    closed_reason              TEXT,

    CONSTRAINT alert_whatsapp_synthetic_tests_state_chk CHECK (state IN ('AUTHORISED', 'ENQUEUED', 'CLOSED')),
    CONSTRAINT alert_whatsapp_synthetic_tests_phone_chk
        CHECK (phone_e164 IS NULL OR phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
    CONSTRAINT alert_whatsapp_synthetic_tests_role_chk CHECK (authorised_by_role = 'Product Owner'),
    CONSTRAINT alert_whatsapp_synthetic_tests_names_chk CHECK (
        btrim(authorised_by_name) <> '' AND char_length(authorised_by_name) <= 200
        AND btrim(authorisation_reference) <> '' AND char_length(authorisation_reference) <= 500
    ),
    CONSTRAINT alert_whatsapp_synthetic_tests_attested_chk
        CHECK (wisewatts_owned_attested AND meta_verified_attested),
    -- At most two hours.
    CONSTRAINT alert_whatsapp_synthetic_tests_expiry_chk
        CHECK (expires_at > authorised_at AND expires_at <= authorised_at + INTERVAL '2 hours'),
    -- Queued at most once (single use).
    CONSTRAINT alert_whatsapp_synthetic_tests_enqueued_chk CHECK (
        (delivery_id IS NULL) = (enqueued_at IS NULL) AND (delivery_id IS NULL) = (enqueued_by IS NULL)
        AND (state <> 'ENQUEUED' OR delivery_id IS NOT NULL)
        AND (state <> 'AUTHORISED' OR delivery_id IS NULL)
    ),
    -- The full number is held only while the test is open.
    CONSTRAINT alert_whatsapp_synthetic_tests_closed_chk CHECK (
        (state <> 'CLOSED' AND closed_at IS NULL AND closed_by IS NULL AND closed_reason IS NULL AND phone_e164 IS NOT NULL)
        OR (state = 'CLOSED' AND closed_at IS NOT NULL AND closed_by IS NOT NULL AND btrim(closed_reason) <> ''
            AND phone_e164 IS NULL AND closed_at >= authorised_at)
    )
);

-- At most ONE open (not CLOSED) synthetic test in the database.
CREATE UNIQUE INDEX IF NOT EXISTS alert_whatsapp_synthetic_tests_one_open_uq
    ON analytics.alert_whatsapp_synthetic_tests ((TRUE)) WHERE state <> 'CLOSED';

DO $tables$
DECLARE
    v_role RECORD;
BEGIN
    ALTER TABLE analytics.alert_whatsapp_synthetic_tests OWNER TO ems_admin;
    REVOKE ALL ON analytics.alert_whatsapp_synthetic_tests FROM PUBLIC;
    FOR v_role IN
        SELECT DISTINCT r.rolname
        FROM pg_class AS c
        CROSS JOIN LATERAL aclexplode(c.relacl) AS a
        JOIN pg_roles AS r ON r.oid = a.grantee
        WHERE c.oid = 'analytics.alert_whatsapp_synthetic_tests'::regclass
          AND c.relacl IS NOT NULL AND r.rolname <> 'ems_admin'
    LOOP
        EXECUTE format('REVOKE ALL ON analytics.alert_whatsapp_synthetic_tests FROM %I', v_role.rolname);
    END LOOP;
END;
$tables$;

COMMENT ON TABLE analytics.alert_whatsapp_synthetic_tests IS
'WhatsApp synthetic delivery test (migration 335, staging/test only): Product Owner-authorised, single-use test of the delivery path with a labelled synthetic message to ONE WiseWatts-owned, Meta-verified number; at most 2 hours, at most one open test. No alert, rule, tenant or customer recipient is involved. Not a Legal approval. Written only by the operator functions (psql). Full number kept only while open.';


-- ----------------------------------------------------------------------------
-- 2. Synthetic wording (never current, never shown, not Legal-reviewed).
-- ----------------------------------------------------------------------------

INSERT INTO analytics.alert_whatsapp_consent_statements
    (version, statement_text, approved_by_name, approved_at, retired_at, legal_review_status)
SELECT 'WA-INTERNAL-SYNTHETIC-1',
       'WiseWatts internal staging test: this WiseWatts-owned test handset, verified as a test recipient in Meta, '
       || 'is authorised by the Product Owner to receive ONE synthetic test message that checks WhatsApp delivery, '
       || 'sent in the name of {business_name} (for this test: WiseWatts, internal test). The message is not about '
       || 'any customer, site, asset or alert. It is not a customer recipient and this wording has not been '
       || 'reviewed by Legal.',
       'Product Owner (internal staging synthetic test authorisation, migration 335; not a Legal review)',
       now(), now(), 'PENDING'
WHERE NOT EXISTS (SELECT 1 FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-INTERNAL-SYNTHETIC-1');


-- ----------------------------------------------------------------------------
-- 3. The outbox: one synthetic delivery per test, alert deliveries unchanged.
-- ----------------------------------------------------------------------------

ALTER TABLE analytics.alert_whatsapp_deliveries
    ADD COLUMN IF NOT EXISTS synthetic_test_id UUID;

DO $outbox$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'alert_whatsapp_deliveries_synthetic_uq'
                   AND conrelid = 'analytics.alert_whatsapp_deliveries'::regclass) THEN
        ALTER TABLE analytics.alert_whatsapp_deliveries
            ADD CONSTRAINT alert_whatsapp_deliveries_synthetic_uq UNIQUE (synthetic_test_id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'alert_whatsapp_deliveries_synthetic_fk'
                   AND conrelid = 'analytics.alert_whatsapp_deliveries'::regclass) THEN
        ALTER TABLE analytics.alert_whatsapp_deliveries
            ADD CONSTRAINT alert_whatsapp_deliveries_synthetic_fk
            FOREIGN KEY (synthetic_test_id) REFERENCES analytics.alert_whatsapp_synthetic_tests (synthetic_test_id);
    END IF;
END;
$outbox$;

ALTER TABLE analytics.alert_whatsapp_deliveries
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_kind_chk,
    DROP CONSTRAINT IF EXISTS alert_whatsapp_deliveries_synthetic_version_chk;
-- Validated against every existing row (all are alert deliveries).
ALTER TABLE analytics.alert_whatsapp_deliveries
    ADD CONSTRAINT alert_whatsapp_deliveries_kind_chk CHECK (
        (synthetic_test_id IS NULL
         AND alert_id IS NOT NULL AND rule_id IS NOT NULL AND recipient_id IS NOT NULL
         AND organization_id IS NOT NULL AND site_id IS NOT NULL)
        OR
        (synthetic_test_id IS NOT NULL
         AND alert_id IS NULL AND rule_id IS NULL AND recipient_id IS NULL
         AND organization_id IS NULL AND site_id IS NULL)
    ),
    ADD CONSTRAINT alert_whatsapp_deliveries_synthetic_version_chk
        CHECK ((synthetic_test_id IS NOT NULL) = (consent_statement_version = 'WA-INTERNAL-SYNTHETIC-1'));

-- Only after the CHECK holds the same guarantee for alert deliveries.
ALTER TABLE analytics.alert_whatsapp_deliveries
    ALTER COLUMN alert_id DROP NOT NULL,
    ALTER COLUMN rule_id DROP NOT NULL,
    ALTER COLUMN recipient_id DROP NOT NULL,
    ALTER COLUMN organization_id DROP NOT NULL,
    ALTER COLUMN site_id DROP NOT NULL;

COMMENT ON COLUMN analytics.alert_whatsapp_deliveries.synthetic_test_id IS
'Migration 335 (staging/test): set only for the single delivery of an operator-authorised synthetic test (then alert_id, rule_id, recipient_id, organization_id and site_id are NULL -- CHECK alert_whatsapp_deliveries_kind_chk). NULL for every alert delivery.';


-- ----------------------------------------------------------------------------
-- 4. Claim-time checks of a synthetic delivery.
-- ----------------------------------------------------------------------------

-- NULL when the synthetic delivery may be sent now; otherwise the reason it
-- may not (SUPPRESSED, or FAILED for EXPIRED -- the claim maps it).
CREATE OR REPLACE FUNCTION analytics.alert_whatsapp_synthetic_claim_reason(
    p_synthetic_test_id UUID,
    p_phone             TEXT,
    p_attempts          INTEGER,
    p_created_at        TIMESTAMPTZ,
    p_enabled           BOOLEAN,
    p_now               TIMESTAMPTZ
)
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics
AS $function$
    SELECT CASE
        WHEN NOT COALESCE(p_enabled, FALSE) THEN 'SENDING_DISABLED'
        WHEN p_created_at < p_now - INTERVAL '60 minutes' THEN 'EXPIRED'
        -- Never a second attempt, even when the first one provably sent nothing.
        WHEN COALESCE(p_attempts, 0) > 0 THEN 'RETRY_NOT_ALLOWED'
        WHEN NOT EXISTS (
            SELECT 1 FROM analytics.alert_whatsapp_synthetic_tests AS t
            WHERE t.synthetic_test_id = p_synthetic_test_id
              AND t.state = 'ENQUEUED'
              AND t.phone_e164 = p_phone
              AND clock_timestamp() < t.expires_at
        ) THEN 'RECIPIENT_NOT_ELIGIBLE'
        -- Isolation: nothing customer-facing may be live alongside the test.
        WHEN EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_settings AS s WHERE s.enabled)
          OR EXISTS (SELECT 1 FROM analytics.alert_whatsapp_internal_test_enrolments AS e WHERE e.revoked_at IS NULL)
            THEN 'NOT_ISOLATED'
    END;
$function$;


-- ----------------------------------------------------------------------------
-- 5. Claim and send result: one added branch each (bodies otherwise 334 / 333).
-- ----------------------------------------------------------------------------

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
            -- 335: a synthetic test delivery has its own checks (it has no alert, rule or recipient).
            WHEN v.synthetic_test_id IS NOT NULL THEN analytics.alert_whatsapp_synthetic_claim_reason(
                v.synthetic_test_id, v.phone_e164, v.attempts, v.created_at, v_enabled, p_now)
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
    ELSIF p_outcome = 'RETRY' AND v.attempts < c_max_attempts AND p_retry_at <= v.created_at + c_window
          -- 335: a synthetic test delivery is never retried.
          AND v.synthetic_test_id IS NULL THEN
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET next_attempt_at = p_retry_at, lease_owner = NULL, lease_expires_at = NULL, send_started_at = NULL,
            last_error_code = p_error_code, updated_at = p_now
        WHERE d.delivery_id = p_delivery_id;
    ELSE
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET status = 'FAILED',
            status_reason = CASE WHEN p_outcome = 'RETRY' AND v.synthetic_test_id IS NOT NULL THEN 'RETRY_NOT_ALLOWED'  -- 335
                                 WHEN p_outcome = 'RETRY' THEN 'RETRIES_EXHAUSTED'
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


-- ----------------------------------------------------------------------------
-- 6. Operator functions (no application role may call them).
-- ----------------------------------------------------------------------------

-- The recording user of authorise / enqueue: an active WiseWatts staff
-- administrator (GLOBAL scope), never an automation account.
CREATE OR REPLACE FUNCTION analytics.alert_whatsapp_synthetic_operator_ok(p_portal_user_id BIGINT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, admin
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM admin.portal_users AS u
        WHERE u.portal_user_id = p_portal_user_id AND u.is_active
          AND u.access_scope_mode = 'GLOBAL' AND u.role_code = 'ADMIN'
    ) AND NOT analytics.alert_whatsapp_actor_is_automation(p_portal_user_id);
$function$;

CREATE OR REPLACE FUNCTION analytics.authorise_whatsapp_synthetic_test(
    p_phone_e164              TEXT,
    p_recorded_by             BIGINT,
    p_authorised_by_name      TEXT,
    p_authorisation_reference TEXT,
    p_expires_at              TIMESTAMPTZ,
    p_wisewatts_owned         BOOLEAN,
    p_meta_verified           BOOLEAN
)
RETURNS TABLE (synthetic_test_id UUID, phone_masked TEXT, expires_at TIMESTAMPTZ)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, admin
AS $function$
#variable_conflict use_column
DECLARE
    v_now    TIMESTAMPTZ := clock_timestamp();
    v_masked TEXT;
    v_id     UUID;
BEGIN
    -- Error messages never contain the number.
    IF p_phone_e164 IS NULL OR p_phone_e164 !~ '^\+[1-9][0-9]{7,14}$' THEN
        RAISE EXCEPTION 'Synthetic test refused: the number is not in E.164 form.' USING ERRCODE = '22023';
    END IF;
    IF p_wisewatts_owned IS DISTINCT FROM TRUE OR p_meta_verified IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Synthetic test refused: the number must be attested WiseWatts-owned and Meta-verified.'
            USING ERRCODE = '22023';
    END IF;
    IF p_expires_at IS NULL OR p_expires_at <= v_now OR p_expires_at > v_now + INTERVAL '2 hours' THEN
        RAISE EXCEPTION 'Synthetic test refused: expiry must be in the future and at most 2 hours away.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT analytics.alert_whatsapp_synthetic_operator_ok(p_recorded_by) THEN
        RAISE EXCEPTION 'Synthetic test refused: the recording user must be an active WiseWatts staff administrator (GLOBAL scope), not an automation account.'
            USING ERRCODE = '42501';
    END IF;

    LOCK TABLE analytics.alert_whatsapp_synthetic_tests IN SHARE ROW EXCLUSIVE MODE;
    IF EXISTS (SELECT 1 FROM analytics.alert_whatsapp_synthetic_tests AS t WHERE t.state <> 'CLOSED') THEN
        RAISE EXCEPTION 'Synthetic test refused: another synthetic test is open (close it first).' USING ERRCODE = '23505';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.alert_whatsapp_internal_test_enrolments AS e WHERE e.revoked_at IS NULL) THEN
        RAISE EXCEPTION 'Synthetic test refused: an internal test enrolment (migration 334) is in force.' USING ERRCODE = '22023';
    END IF;

    v_masked := analytics.alert_whatsapp_mask_phone(p_phone_e164);
    INSERT INTO analytics.alert_whatsapp_synthetic_tests
        (phone_e164, phone_masked, authorised_by_name, authorised_by_role, authorisation_reference,
         wisewatts_owned_attested, meta_verified_attested, recorded_by, authorised_at, expires_at)
    VALUES (p_phone_e164, v_masked, btrim(p_authorised_by_name), 'Product Owner', btrim(p_authorisation_reference),
            TRUE, TRUE, p_recorded_by, v_now, p_expires_at)
    RETURNING alert_whatsapp_synthetic_tests.synthetic_test_id INTO v_id;

    PERFORM admin.write_audit_event(
        gen_random_uuid(), p_recorded_by, 'ALERT_WHATSAPP_SYNTHETIC_TEST_AUTHORISED', 'ALERT_WHATSAPP_SYNTHETIC_TEST', v_id,
        NULL, NULL, '{}'::jsonb,
        jsonb_build_object(
            'synthetic_test_id', v_id,
            'phone_masked', v_masked,
            'consent_statement_version', 'WA-INTERNAL-SYNTHETIC-1',
            'authorised_by_name', btrim(p_authorised_by_name),
            'authorised_by_role', 'Product Owner',
            'authorisation_reference', btrim(p_authorisation_reference),
            'expires_at', p_expires_at,
            'legal_approval', FALSE
        )
    );

    synthetic_test_id := v_id;
    phone_masked := v_masked;
    expires_at := p_expires_at;
    RETURN NEXT;
END;
$function$;

-- Queues the ONE synthetic delivery of an AUTHORISED test. Refuses unless the
-- database send switch is already on (arm first, then send) and nothing
-- customer-facing is live: no rule with WhatsApp on, no recipient at all, no
-- internal enrolment, no pending delivery. The message is fixed here, not
-- taken from the caller.
CREATE OR REPLACE FUNCTION analytics.enqueue_whatsapp_synthetic_test(
    p_synthetic_test_id UUID,
    p_recorded_by       BIGINT
)
RETURNS TABLE (delivery_id UUID, phone_masked TEXT)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, admin
AS $function$
#variable_conflict use_column
DECLARE
    v_now      TIMESTAMPTZ := clock_timestamp();
    v_t        analytics.alert_whatsapp_synthetic_tests;
    v_delivery UUID;
BEGIN
    IF NOT analytics.alert_whatsapp_synthetic_operator_ok(p_recorded_by) THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: the recording user must be an active WiseWatts staff administrator (GLOBAL scope), not an automation account.'
            USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_t FROM analytics.alert_whatsapp_synthetic_tests AS t
    WHERE t.synthetic_test_id = p_synthetic_test_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: unknown synthetic test.' USING ERRCODE = '22023';
    END IF;
    IF v_t.state <> 'AUTHORISED' THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: the test is % (a test is queued at most once).', v_t.state
            USING ERRCODE = '22023';
    END IF;
    IF v_now >= v_t.expires_at THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: the authorisation has expired.' USING ERRCODE = '22023';
    END IF;
    IF NOT COALESCE((SELECT c.sending_enabled FROM analytics.alert_whatsapp_delivery_control AS c WHERE c.id = 1), FALSE) THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: the database send switch is off (arm first).' USING ERRCODE = '22023';
    END IF;

    -- Isolation from customer alert delivery.
    LOCK TABLE analytics.alert_whatsapp_deliveries IN SHARE ROW EXCLUSIVE MODE;
    IF EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_settings AS s WHERE s.enabled) THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: a rule has WhatsApp switched on.' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_recipients) THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: WhatsApp recipients are configured.' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.alert_whatsapp_internal_test_enrolments AS e WHERE e.revoked_at IS NULL) THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: an internal test enrolment (migration 334) is in force.' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.alert_whatsapp_deliveries AS d WHERE d.status = 'PENDING') THEN
        RAISE EXCEPTION 'Synthetic enqueue refused: a delivery is pending.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO analytics.alert_whatsapp_deliveries (
        synthetic_test_id, alert_id, rule_id, recipient_id, organization_id, site_id, phone_e164, phone_masked,
        consent_statement_version, message, status, status_reason, next_attempt_at, created_at, updated_at
    )
    VALUES (
        v_t.synthetic_test_id, NULL, NULL, NULL, NULL, NULL, v_t.phone_e164, v_t.phone_masked,
        'WA-INTERNAL-SYNTHETIC-1',
        -- The six template variables ({{1}}..{{6}}) are derived from these by the
        -- sender exactly as for an alert: business, alert name, asset,
        -- condition ("Test value greater than 0"), value ("1"), time.
        jsonb_build_object(
            'synthetic_test', TRUE,
            'business_name', 'WiseWatts (internal test)',
            'site_name', NULL,
            'site_timezone', 'Asia/Kolkata',
            'rule_name', 'TEST ONLY: synthetic WhatsApp delivery check',
            'asset_name', 'No real asset (synthetic)',
            'parameter_name', 'Test value',
            'qualifier', NULL,
            'unit_symbol', NULL,
            'comparator', 'GT',
            'threshold', 0,
            'tolerance', NULL,
            'trigger_value', 1,
            'triggered_at', v_now
        ),
        'PENDING', NULL, v_now, v_now, v_now
    )
    RETURNING alert_whatsapp_deliveries.delivery_id INTO v_delivery;

    UPDATE analytics.alert_whatsapp_synthetic_tests AS t
    SET state = 'ENQUEUED', delivery_id = v_delivery, enqueued_at = v_now, enqueued_by = p_recorded_by
    WHERE t.synthetic_test_id = v_t.synthetic_test_id;

    PERFORM admin.write_audit_event(
        gen_random_uuid(), p_recorded_by, 'ALERT_WHATSAPP_SYNTHETIC_TEST_ENQUEUED', 'ALERT_WHATSAPP_SYNTHETIC_TEST',
        v_t.synthetic_test_id, NULL, NULL,
        jsonb_build_object('state', 'AUTHORISED'),
        jsonb_build_object('state', 'ENQUEUED', 'delivery_id', v_delivery, 'phone_masked', v_t.phone_masked)
    );

    delivery_id := v_delivery;
    phone_masked := v_t.phone_masked;
    RETURN NEXT;
END;
$function$;

-- Ends the open synthetic test (AUTHORISED or ENQUEUED, also when expired):
-- a delivery still PENDING is SUPPRESSED / SYNTHETIC_TEST_CLOSED, and the full
-- number is cleared from the register. Never blocked by the recording user's
-- role, so close-out is always possible.
CREATE OR REPLACE FUNCTION analytics.close_whatsapp_synthetic_test(
    p_closed_by BIGINT,
    p_reason    TEXT
)
RETURNS TABLE (synthetic_test_id UUID, delivery_id UUID, delivery_status TEXT)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, admin
AS $function$
#variable_conflict use_column
DECLARE
    v_now    TIMESTAMPTZ := clock_timestamp();
    v_t      analytics.alert_whatsapp_synthetic_tests;
    v_status TEXT;
BEGIN
    IF p_reason IS NULL OR btrim(p_reason) = '' OR char_length(p_reason) > 500 THEN
        RAISE EXCEPTION 'Synthetic close refused: a reason is required.' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM admin.portal_users AS u WHERE u.portal_user_id = p_closed_by) THEN
        RAISE EXCEPTION 'Synthetic close refused: unknown recording user.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_t FROM analytics.alert_whatsapp_synthetic_tests AS t WHERE t.state <> 'CLOSED' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Synthetic close refused: no synthetic test is open.' USING ERRCODE = '22023';
    END IF;

    IF v_t.delivery_id IS NOT NULL THEN
        UPDATE analytics.alert_whatsapp_deliveries AS d
        SET status = 'SUPPRESSED', status_reason = 'SYNTHETIC_TEST_CLOSED', phone_e164 = NULL, next_attempt_at = NULL,
            lease_owner = NULL, lease_expires_at = NULL, send_started_at = NULL, updated_at = v_now
        WHERE d.delivery_id = v_t.delivery_id AND d.status = 'PENDING'
          -- A send in flight is left to the sender (its outcome is still recorded).
          AND d.send_started_at IS NULL;
        SELECT d.status INTO v_status FROM analytics.alert_whatsapp_deliveries AS d WHERE d.delivery_id = v_t.delivery_id;
    END IF;

    UPDATE analytics.alert_whatsapp_synthetic_tests AS t
    SET state = 'CLOSED', closed_at = v_now, closed_by = p_closed_by, closed_reason = btrim(p_reason), phone_e164 = NULL
    WHERE t.synthetic_test_id = v_t.synthetic_test_id;

    PERFORM admin.write_audit_event(
        gen_random_uuid(), p_closed_by, 'ALERT_WHATSAPP_SYNTHETIC_TEST_CLOSED', 'ALERT_WHATSAPP_SYNTHETIC_TEST',
        v_t.synthetic_test_id, NULL, NULL,
        jsonb_build_object('state', v_t.state, 'phone_masked', v_t.phone_masked, 'expires_at', v_t.expires_at),
        jsonb_build_object('state', 'CLOSED', 'delivery_id', v_t.delivery_id, 'delivery_status', v_status,
                           'reason', btrim(p_reason))
    );

    synthetic_test_id := v_t.synthetic_test_id;
    delivery_id := v_t.delivery_id;
    delivery_status := v_status;
    RETURN NEXT;
END;
$function$;

-- Verification read for the operator: the test and its delivery, masked number only.
CREATE OR REPLACE FUNCTION analytics.get_whatsapp_synthetic_test(p_synthetic_test_id UUID)
RETURNS TABLE (
    synthetic_test_id   UUID,
    state               TEXT,
    phone_masked        TEXT,
    authorised_at       TIMESTAMPTZ,
    expires_at          TIMESTAMPTZ,
    enqueued_at         TIMESTAMPTZ,
    closed_at           TIMESTAMPTZ,
    delivery_id         UUID,
    delivery_status     TEXT,
    status_reason       TEXT,
    attempts            INTEGER,
    provider_message_id TEXT,
    last_error_code     TEXT,
    submitted_at        TIMESTAMPTZ,
    sent_at             TIMESTAMPTZ,
    delivered_at        TIMESTAMPTZ,
    read_at             TIMESTAMPTZ,
    failed_at           TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics
AS $function$
    SELECT t.synthetic_test_id, t.state, t.phone_masked, t.authorised_at, t.expires_at, t.enqueued_at, t.closed_at,
           d.delivery_id, d.status, d.status_reason, d.attempts, d.provider_message_id, d.last_error_code,
           d.submitted_at, d.sent_at, d.delivered_at, d.read_at, d.failed_at
    FROM analytics.alert_whatsapp_synthetic_tests AS t
    LEFT JOIN analytics.alert_whatsapp_deliveries AS d ON d.synthetic_test_id = t.synthetic_test_id
    WHERE t.synthetic_test_id = p_synthetic_test_id;
$function$;


-- ----------------------------------------------------------------------------
-- 7. Ownership and grants.
-- ----------------------------------------------------------------------------

DO $grants$
DECLARE
    v_sig TEXT;
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'analytics.alert_whatsapp_synthetic_claim_reason(uuid, text, integer, timestamptz, boolean, timestamptz)',
        'analytics.alert_whatsapp_synthetic_operator_ok(bigint)',
        'analytics.authorise_whatsapp_synthetic_test(text, bigint, text, text, timestamptz, boolean, boolean)',
        'analytics.enqueue_whatsapp_synthetic_test(uuid, bigint)',
        'analytics.close_whatsapp_synthetic_test(bigint, text)',
        'analytics.get_whatsapp_synthetic_test(uuid)',
        'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)',
        'analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz)'
    ] LOOP
        EXECUTE format('ALTER FUNCTION %s OWNER TO ems_admin', v_sig);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', v_sig);
    END LOOP;
    -- Unchanged from 333: the sender may claim and record results. Nothing new is granted.
    GRANT EXECUTE ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) TO ems_app;
    GRANT EXECUTE ON FUNCTION analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz) TO ems_app;
END;
$grants$;

COMMENT ON FUNCTION analytics.authorise_whatsapp_synthetic_test(TEXT, BIGINT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN) IS
'Migration 335 (staging/test), operator only: Product Owner-authorised synthetic delivery test to ONE WiseWatts-owned, Meta-verified number, at most 2 hours, at most one open test, refused while a 334 enrolment is in force. Queues nothing. Audited (masked number). Not a Legal approval.';
COMMENT ON FUNCTION analytics.enqueue_whatsapp_synthetic_test(UUID, BIGINT) IS
'Migration 335 (staging/test), operator only: queue the ONE labelled synthetic delivery of an AUTHORISED, unexpired test. Refused unless the database send switch is on and no rule has WhatsApp on, no recipient or 334 enrolment exists and no delivery is pending. Never writes an alert, rule or WhatsApp configuration. Audited.';
COMMENT ON FUNCTION analytics.close_whatsapp_synthetic_test(BIGINT, TEXT) IS
'Migration 335 (staging/test), operator only: close the open synthetic test (also when expired); a still-PENDING delivery that has not started sending is SUPPRESSED / SYNTHETIC_TEST_CLOSED; clears the full number. Audited.';
COMMENT ON FUNCTION analytics.get_whatsapp_synthetic_test(UUID) IS
'Migration 335 (staging/test), operator only: the synthetic test and its delivery outcome (masked number only).';
COMMENT ON FUNCTION analytics.claim_whatsapp_deliveries(TEXT, INTEGER, INTERVAL, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): lease up to p_limit due PENDING deliveries, re-checking the kill switch, 60-minute window, Active alert, WhatsApp settings and recipient eligibility (Legal-APPROVED consent, or the migration 334 internal test enrolment) first; a migration 335 synthetic delivery is checked instead against its open test (first attempt only, isolation). Non-qualifying rows become SUPPRESSED (or FAILED/EXPIRED) and are not returned.';
COMMENT ON FUNCTION analytics.record_whatsapp_send_result(UUID, TEXT, TEXT, TEXT, TEXT, TIMESTAMPTZ, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): outcome SUBMITTED | RETRY | FAILED of a leased delivery. Returns the new status, or NULL if the lease was lost. Clears the full number once nothing more will be sent. A migration 335 synthetic delivery is never retried (RETRY -> FAILED / RETRY_NOT_ALLOWED).';


-- ----------------------------------------------------------------------------
-- 8. Postconditions.
-- ----------------------------------------------------------------------------

DO $post$
DECLARE
    v_sig  TEXT;
    v_role TEXT;
BEGIN
    IF (SELECT sending_enabled FROM analytics.alert_whatsapp_delivery_control WHERE id = 1) IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: WhatsApp sending must be off.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM analytics.alert_whatsapp_consent_statements
        WHERE version = 'WA-INTERNAL-SYNTHETIC-1' AND retired_at IS NOT NULL AND legal_review_status = 'PENDING'
          AND legal_reviewed_by_name IS NULL AND legal_reviewed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: WA-INTERNAL-SYNTHETIC-1 must exist, be retired and carry no Legal approval.';
    END IF;
    IF analytics.alert_whatsapp_current_statement_version() IS NOT DISTINCT FROM 'WA-INTERNAL-SYNTHETIC-1' THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: the synthetic wording must never be the current wording.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'alert_whatsapp_deliveries_kind_chk'
                   AND conrelid = 'analytics.alert_whatsapp_deliveries'::regclass AND convalidated) THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: the delivery kind CHECK is missing or not validated.';
    END IF;
    FOREACH v_sig IN ARRAY ARRAY[
        'analytics.alert_whatsapp_synthetic_claim_reason(uuid, text, integer, timestamptz, boolean, timestamptz)',
        'analytics.alert_whatsapp_synthetic_operator_ok(bigint)',
        'analytics.authorise_whatsapp_synthetic_test(text, bigint, text, text, timestamptz, boolean, boolean)',
        'analytics.enqueue_whatsapp_synthetic_test(uuid, bigint)',
        'analytics.close_whatsapp_synthetic_test(bigint, text)',
        'analytics.get_whatsapp_synthetic_test(uuid)',
        'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)',
        'analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz)'
    ] LOOP
        IF NOT EXISTS (
            SELECT 1 FROM pg_proc AS p JOIN pg_roles AS r ON r.oid = p.proowner
            WHERE p.oid = v_sig::regprocedure AND p.prosecdef AND r.rolname = 'ems_admin' AND p.proconfig IS NOT NULL
        ) THEN
            RAISE EXCEPTION 'Migration 335 postcondition failed: % is not SECURITY DEFINER / ems_admin / pinned search_path.', v_sig;
        END IF;
        IF has_function_privilege('public', v_sig, 'EXECUTE') THEN
            RAISE EXCEPTION 'Migration 335 postcondition failed: PUBLIC can execute %.', v_sig;
        END IF;
    END LOOP;
    FOREACH v_role IN ARRAY ARRAY['ems_app', 'ems_customer_api', 'grafana_reader', 'ems_readonly'] LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_role) THEN
            FOREACH v_sig IN ARRAY ARRAY[
                'analytics.alert_whatsapp_synthetic_claim_reason(uuid, text, integer, timestamptz, boolean, timestamptz)',
                'analytics.alert_whatsapp_synthetic_operator_ok(bigint)',
                'analytics.authorise_whatsapp_synthetic_test(text, bigint, text, text, timestamptz, boolean, boolean)',
                'analytics.enqueue_whatsapp_synthetic_test(uuid, bigint)',
                'analytics.close_whatsapp_synthetic_test(bigint, text)',
                'analytics.get_whatsapp_synthetic_test(uuid)'
            ] LOOP
                IF has_function_privilege(v_role, v_sig, 'EXECUTE') THEN
                    RAISE EXCEPTION 'Migration 335 postcondition failed: % can execute %.', v_role, v_sig;
                END IF;
            END LOOP;
            IF has_table_privilege(v_role, 'analytics.alert_whatsapp_synthetic_tests', 'SELECT') THEN
                RAISE EXCEPTION 'Migration 335 postcondition failed: % can read the synthetic test register.', v_role;
            END IF;
        END IF;
    END LOOP;
    IF NOT has_function_privilege('ems_app', 'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)', 'EXECUTE')
       OR NOT has_function_privilege('ems_app', 'analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: the sender lost EXECUTE on its functions.';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ems_customer_api')
       AND has_function_privilege('ems_customer_api', 'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration 335 postcondition failed: the customer API can claim deliveries.';
    END IF;
END;
$post$;
