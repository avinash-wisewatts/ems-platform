-- ============================================================================
-- 334 -- WhatsApp internal test enrolment (ADR-026 Phase 2). STAGING / TEST ONLY.
--
-- Product Owner authorisation (2026-12-03): one controlled delivery test to a
-- single WiseWatts-owned, Meta-verified test handset, on the existing
-- Coimbatore rule "Seasons Restaurant AHU-2 Out of Hours Operation"
-- (rule d8bc1522-6a34-4d10-b080-6b871d8e70c8), BEFORE Legal has reviewed the
-- customer opt-in wording WA-OPTIN-1.
--
-- This is NOT a Legal approval and records none:
--   * WA-OPTIN-1 is not touched; it stays legal_review_status = 'PENDING'.
--   * The customer path is unchanged: the portal save/read functions (332),
--     the API and the web panel still refuse every new number while
--     WA-OPTIN-1 is PENDING.
--   * The test recipient is recorded under its own wording version
--     WA-INTERNAL-TEST-1 (truthful text; legal_review_status 'PENDING';
--     retired at creation, so it is never the current wording and no
--     administrator can ever be shown or confirm it).
--
-- What this adds:
--   1. analytics.alert_whatsapp_internal_test_enrolments -- the auditable
--      record of the exception: rule, number, who authorised it (role
--      Product Owner), reference, WiseWatts-owned + Meta-verified
--      attestations, expiry (at most 7 days), revocation.
--      Hard limits (constraints): rule_id may only be the AHU-2 rule; at most
--      ONE unrevoked enrolment in the database; expiry <= 7 days.
--   2. Consent wording row WA-INTERNAL-TEST-1 (retired, PENDING).
--   3. analytics.alert_whatsapp_internal_test_eligible(rule, phone, version):
--      TRUE only for a recipient recorded under WA-INTERNAL-TEST-1 whose rule
--      and number match an unrevoked, unexpired enrolment (wall-clock time).
--   4. Operator-only functions (psql as ems_admin / superuser; no grant to
--      ems_app, ems_customer_api or any other role):
--        analytics.enrol_whatsapp_internal_test_recipient(...)
--        analytics.revoke_whatsapp_internal_test(...)
--      Enrol turns WhatsApp on for the AHU-2 rule and adds the ONE recipient;
--      it never touches analytics.alert_rules, analytics.alerts or any
--      evaluator timer. Both write an admin audit event (masked number only).
--   5. analytics.alert_whatsapp_enqueue and analytics.claim_whatsapp_deliveries
--      (333, same signatures) gain ONE alternative in their consent check:
--          Legal-APPROVED wording  OR  alert_whatsapp_internal_test_eligible(...)
--      Everything else in both functions is byte-for-byte the 333 body.
--
-- Unchanged safeguards: both send switches (env + analytics.
-- alert_whatsapp_delivery_control, still FALSE), the sender's recipient
-- allowlist, tenant/site isolation, D7 once-per-occurrence, D14 60-minute
-- quiet period, 60-minute expiry, masked history, 90-day retention.
-- Production: scoped staging|test (postgres/migration_environment_scope.csv);
-- production deploys refuse it.
--
-- Rollback: postgres/maintenance/334_alert_whatsapp_internal_test_enrolment_rollback.sql
-- (restores the 333 function bodies; run it BEFORE the 333 rollback).
-- ============================================================================

DO $pre$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM admin.schema_migrations WHERE migration_id = '333_alert_whatsapp_delivery') THEN
        RAISE EXCEPTION 'Migration 334 precondition failed: migration 333 (WhatsApp delivery) is not applied.';
    END IF;
    IF to_regclass('analytics.alert_whatsapp_deliveries') IS NULL
       OR to_regclass('analytics.alert_whatsapp_consent_statements') IS NULL
       OR to_regprocedure('analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)') IS NULL
       OR to_regprocedure('analytics.alert_whatsapp_enqueue(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Migration 334 precondition failed: the WhatsApp delivery objects of 333 are missing.';
    END IF;
END;
$pre$;


-- ----------------------------------------------------------------------------
-- 1. Enrolment register.
-- ----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS analytics.alert_whatsapp_internal_test_enrolments
(
    enrolment_id               UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
    rule_id                    UUID        NOT NULL REFERENCES analytics.alert_rules (rule_id),
    phone_e164                 TEXT,
    phone_masked               TEXT        NOT NULL,
    authorised_by_name         TEXT        NOT NULL,
    authorised_by_role         TEXT        NOT NULL,
    authorisation_reference    TEXT        NOT NULL,
    wisewatts_owned_attested   BOOLEAN     NOT NULL,
    meta_verified_attested     BOOLEAN     NOT NULL,
    enrolled_by                BIGINT      NOT NULL REFERENCES admin.portal_users (portal_user_id),
    authorised_at              TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at                 TIMESTAMPTZ NOT NULL,
    revoked_at                 TIMESTAMPTZ,
    revoked_by                 BIGINT      REFERENCES admin.portal_users (portal_user_id),
    revoked_reason             TEXT,

    -- The only rule this exception may ever cover (Coimbatore AHU-2).
    CONSTRAINT alert_whatsapp_internal_test_rule_chk
        CHECK (rule_id = 'd8bc1522-6a34-4d10-b080-6b871d8e70c8'::uuid),
    CONSTRAINT alert_whatsapp_internal_test_phone_chk
        CHECK (phone_e164 IS NULL OR phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
    CONSTRAINT alert_whatsapp_internal_test_role_chk CHECK (authorised_by_role = 'Product Owner'),
    CONSTRAINT alert_whatsapp_internal_test_names_chk CHECK (
        btrim(authorised_by_name) <> '' AND char_length(authorised_by_name) <= 200
        AND btrim(authorisation_reference) <> '' AND char_length(authorisation_reference) <= 500
    ),
    CONSTRAINT alert_whatsapp_internal_test_attested_chk
        CHECK (wisewatts_owned_attested AND meta_verified_attested),
    -- At most seven days.
    CONSTRAINT alert_whatsapp_internal_test_expiry_chk
        CHECK (expires_at > authorised_at AND expires_at <= authorised_at + INTERVAL '7 days'),
    -- The full number is held only while the enrolment is in force.
    CONSTRAINT alert_whatsapp_internal_test_revoked_chk CHECK (
        (revoked_at IS NULL AND revoked_by IS NULL AND revoked_reason IS NULL AND phone_e164 IS NOT NULL)
        OR (revoked_at IS NOT NULL AND revoked_by IS NOT NULL AND btrim(revoked_reason) <> ''
            AND phone_e164 IS NULL AND revoked_at >= authorised_at)
    )
);

-- At most ONE unrevoked enrolment (one number, one rule) in the database.
-- An expired enrolment must be revoked explicitly before another is made.
CREATE UNIQUE INDEX IF NOT EXISTS alert_whatsapp_internal_test_one_active_uq
    ON analytics.alert_whatsapp_internal_test_enrolments ((TRUE)) WHERE revoked_at IS NULL;

DO $tables$
DECLARE
    v_role RECORD;
BEGIN
    ALTER TABLE analytics.alert_whatsapp_internal_test_enrolments OWNER TO ems_admin;
    REVOKE ALL ON analytics.alert_whatsapp_internal_test_enrolments FROM PUBLIC;
    FOR v_role IN
        SELECT DISTINCT r.rolname
        FROM pg_class AS c
        CROSS JOIN LATERAL aclexplode(c.relacl) AS a
        JOIN pg_roles AS r ON r.oid = a.grantee
        WHERE c.oid = 'analytics.alert_whatsapp_internal_test_enrolments'::regclass
          AND c.relacl IS NOT NULL AND r.rolname <> 'ems_admin'
    LOOP
        EXECUTE format('REVOKE ALL ON analytics.alert_whatsapp_internal_test_enrolments FROM %I', v_role.rolname);
    END LOOP;
END;
$tables$;

COMMENT ON TABLE analytics.alert_whatsapp_internal_test_enrolments IS
'WhatsApp internal test enrolment (migration 334, staging/test only): Product Owner-authorised exception for ONE WiseWatts-owned, Meta-verified test number on the Coimbatore AHU-2 rule only, at most 7 days, at most one unrevoked enrolment. Not a Legal approval: WA-OPTIN-1 stays PENDING and customer opt-ins stay closed. Written only by enrol_/revoke_whatsapp_internal_test (operator, psql). Full number kept only while in force.';


-- ----------------------------------------------------------------------------
-- 2. Internal test wording (never current, never shown, not Legal-reviewed).
-- ----------------------------------------------------------------------------

INSERT INTO analytics.alert_whatsapp_consent_statements
    (version, statement_text, approved_by_name, approved_at, retired_at, legal_review_status)
SELECT 'WA-INTERNAL-TEST-1',
       'WiseWatts internal staging test: this WiseWatts-owned test handset, verified as a test recipient in Meta, '
       || 'is enrolled by the Product Owner to receive test copies of {business_name} operational alert notifications '
       || 'on WhatsApp. It is not a customer recipient and this wording has not been reviewed by Legal.',
       'Product Owner (internal staging test authorisation, migration 334; not a Legal review)',
       now(), now(), 'PENDING'
WHERE NOT EXISTS (SELECT 1 FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-INTERNAL-TEST-1');


-- ----------------------------------------------------------------------------
-- 3. Eligibility helper.
-- ----------------------------------------------------------------------------

-- TRUE only for a recipient recorded under WA-INTERNAL-TEST-1 whose rule and
-- number match an unrevoked enrolment in force NOW (wall clock, not the
-- caller's evaluation time). Customer recipients are always recorded under
-- the current customer wording by the portal save, so they can never match.
CREATE OR REPLACE FUNCTION analytics.alert_whatsapp_internal_test_eligible(
    p_rule_id UUID,
    p_phone   TEXT,
    p_version TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics
AS $function$
    SELECT p_version = 'WA-INTERNAL-TEST-1'
       AND EXISTS (
           SELECT 1
           FROM analytics.alert_whatsapp_internal_test_enrolments AS e
           WHERE e.rule_id = p_rule_id
             AND e.phone_e164 = p_phone
             AND e.revoked_at IS NULL
             AND clock_timestamp() >= e.authorised_at
             AND clock_timestamp() < e.expires_at
       );
$function$;


-- ----------------------------------------------------------------------------
-- 4. Operator functions (no application role may call them).
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION analytics.enrol_whatsapp_internal_test_recipient(
    p_rule_id                 UUID,
    p_phone_e164              TEXT,
    p_enrolled_by             BIGINT,
    p_authorised_by_name      TEXT,
    p_authorisation_reference TEXT,
    p_expires_at              TIMESTAMPTZ,
    p_wisewatts_owned         BOOLEAN,
    p_meta_verified           BOOLEAN
)
RETURNS TABLE (enrolment_id UUID, recipient_id UUID, phone_masked TEXT, expires_at TIMESTAMPTZ)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, metadata, admin
AS $function$
#variable_conflict use_column
DECLARE
    c_version   CONSTANT TEXT := 'WA-INTERNAL-TEST-1';
    v_now       TIMESTAMPTZ := clock_timestamp();
    v_rule      analytics.alert_rules;
    v_set       analytics.alert_rule_whatsapp_settings;
    v_business  TEXT;
    v_masked    TEXT;
    v_enrolment UUID;
    v_recipient UUID;
    v_previous  JSONB;
BEGIN
    -- Error messages never contain the number.
    IF p_phone_e164 IS NULL OR p_phone_e164 !~ '^\+[1-9][0-9]{7,14}$' THEN
        RAISE EXCEPTION 'Internal test enrolment refused: the number is not in E.164 form.' USING ERRCODE = '22023';
    END IF;
    IF p_wisewatts_owned IS DISTINCT FROM TRUE OR p_meta_verified IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Internal test enrolment refused: the number must be attested WiseWatts-owned and Meta-verified.'
            USING ERRCODE = '22023';
    END IF;
    IF p_expires_at IS NULL OR p_expires_at <= v_now OR p_expires_at > v_now + INTERVAL '7 days' THEN
        RAISE EXCEPTION 'Internal test enrolment refused: expiry must be in the future and at most 7 days away.'
            USING ERRCODE = '22023';
    END IF;

    -- Serialise enrolments (the one-active index is the backstop).
    LOCK TABLE analytics.alert_whatsapp_internal_test_enrolments IN SHARE ROW EXCLUSIVE MODE;
    IF EXISTS (SELECT 1 FROM analytics.alert_whatsapp_internal_test_enrolments AS e WHERE e.revoked_at IS NULL) THEN
        RAISE EXCEPTION 'Internal test enrolment refused: another enrolment is not revoked (revoke it first).'
            USING ERRCODE = '23505';
    END IF;

    SELECT * INTO v_rule FROM analytics.alert_rules AS r WHERE r.rule_id = p_rule_id;
    IF NOT FOUND OR v_rule.deleted_at IS NOT NULL OR NOT v_rule.enabled
       OR p_rule_id <> 'd8bc1522-6a34-4d10-b080-6b871d8e70c8'::uuid THEN
        RAISE EXCEPTION 'Internal test enrolment refused: only the enabled Coimbatore AHU-2 rule can be used.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM admin.portal_users AS u WHERE u.portal_user_id = p_enrolled_by AND u.is_active)
       OR NOT admin.portal_user_has_permission(p_enrolled_by, 'alert.configure')
       OR NOT admin.portal_user_can_access_site(p_enrolled_by, v_rule.site_id)
       OR analytics.alert_whatsapp_actor_is_automation(p_enrolled_by) THEN
        RAISE EXCEPTION 'Internal test enrolment refused: the recording user must be an active alert configurer of the site, not an automation account.'
            USING ERRCODE = '42501';
    END IF;
    v_business := analytics.alert_whatsapp_business_name(v_rule.organization_id);
    IF v_business IS NULL THEN
        RAISE EXCEPTION 'Internal test enrolment refused: the organisation has no legal name recorded.' USING ERRCODE = '22023';
    END IF;
    -- The test rule must be the only rule with WhatsApp on, and must have no
    -- other recipients.
    IF EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_settings AS s WHERE s.enabled AND s.rule_id <> p_rule_id) THEN
        RAISE EXCEPTION 'Internal test enrolment refused: another rule has WhatsApp switched on.' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_recipients AS x WHERE x.rule_id = p_rule_id) THEN
        RAISE EXCEPTION 'Internal test enrolment refused: the rule already has WhatsApp recipients.' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM analytics.alert_whatsapp_consent_statements AS st WHERE st.version = c_version) THEN
        RAISE EXCEPTION 'Internal test enrolment refused: wording % is missing.', c_version USING ERRCODE = '22023';
    END IF;

    v_masked := analytics.alert_whatsapp_mask_phone(p_phone_e164);

    -- WhatsApp settings only: the rule, its occurrences and timers are never touched.
    SELECT * INTO v_set FROM analytics.alert_rule_whatsapp_settings AS s WHERE s.rule_id = p_rule_id FOR UPDATE;
    v_previous := jsonb_build_object('enabled', COALESCE(v_set.enabled, FALSE), 'revision', COALESCE(v_set.revision, 0),
                                     'recipients', '[]'::jsonb);
    IF FOUND THEN
        UPDATE analytics.alert_rule_whatsapp_settings AS s
        SET enabled = TRUE, revision = s.revision + 1, updated_at = v_now, updated_by = p_enrolled_by
        WHERE s.rule_id = p_rule_id;
    ELSE
        INSERT INTO analytics.alert_rule_whatsapp_settings
            (rule_id, organization_id, site_id, enabled, revision, created_at, created_by, updated_at, updated_by)
        VALUES (p_rule_id, v_rule.organization_id, v_rule.site_id, TRUE, 1, v_now, p_enrolled_by, v_now, p_enrolled_by);
    END IF;

    INSERT INTO analytics.alert_rule_whatsapp_recipients
        (rule_id, phone_e164, consent_state, consent_confirmed_at, consent_confirmed_by,
         consent_statement_version, consent_business_name, created_at, created_by)
    VALUES (p_rule_id, p_phone_e164, 'CONFIRMED', v_now, p_enrolled_by, c_version, v_business, v_now, p_enrolled_by)
    RETURNING alert_rule_whatsapp_recipients.recipient_id INTO v_recipient;

    INSERT INTO analytics.alert_whatsapp_internal_test_enrolments
        (rule_id, phone_e164, phone_masked, authorised_by_name, authorised_by_role, authorisation_reference,
         wisewatts_owned_attested, meta_verified_attested, enrolled_by, authorised_at, expires_at)
    VALUES (p_rule_id, p_phone_e164, v_masked, btrim(p_authorised_by_name), 'Product Owner',
            btrim(p_authorisation_reference), TRUE, TRUE, p_enrolled_by, v_now, p_expires_at)
    RETURNING alert_whatsapp_internal_test_enrolments.enrolment_id INTO v_enrolment;

    PERFORM admin.write_audit_event(
        gen_random_uuid(), p_enrolled_by, 'ALERT_RULE_WHATSAPP_INTERNAL_TEST_ENROLLED', 'ALERT_RULE_WHATSAPP', p_rule_id,
        v_rule.organization_id, v_rule.site_id,
        v_previous,
        jsonb_build_object(
            'enabled', TRUE,
            'enrolment_id', v_enrolment,
            'recipient_id', v_recipient,
            'phone_masked', v_masked,
            'consent_statement_version', c_version,
            'authorised_by_name', btrim(p_authorised_by_name),
            'authorised_by_role', 'Product Owner',
            'authorisation_reference', btrim(p_authorisation_reference),
            'expires_at', p_expires_at,
            'legal_approval', FALSE
        )
    );

    enrolment_id := v_enrolment;
    recipient_id := v_recipient;
    phone_masked := v_masked;
    expires_at := p_expires_at;
    RETURN NEXT;
END;
$function$;

-- Ends the enrolment: removes the internal recipient (pending deliveries are
-- suppressed RECIPIENT_REMOVED by the 333 trigger), switches WhatsApp off for
-- the rule if no recipient is left, clears the full number from the register.
-- Works for an expired enrolment too. Never touches the rule or its alerts.
CREATE OR REPLACE FUNCTION analytics.revoke_whatsapp_internal_test(
    p_revoked_by BIGINT,
    p_reason     TEXT
)
RETURNS TABLE (enrolment_id UUID, removed_recipients INTEGER, whatsapp_enabled BOOLEAN)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, analytics, metadata, admin
AS $function$
#variable_conflict use_column
DECLARE
    v_now     TIMESTAMPTZ := clock_timestamp();
    v_e       analytics.alert_whatsapp_internal_test_enrolments;
    v_rule    analytics.alert_rules;
    v_removed INTEGER;
    v_enabled BOOLEAN;
BEGIN
    IF p_reason IS NULL OR btrim(p_reason) = '' OR char_length(p_reason) > 500 THEN
        RAISE EXCEPTION 'Internal test revocation refused: a reason is required.' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM admin.portal_users AS u WHERE u.portal_user_id = p_revoked_by) THEN
        RAISE EXCEPTION 'Internal test revocation refused: unknown recording user.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_e FROM analytics.alert_whatsapp_internal_test_enrolments AS e
    WHERE e.revoked_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Internal test revocation refused: no enrolment is in force.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_rule FROM analytics.alert_rules AS r WHERE r.rule_id = v_e.rule_id;

    DELETE FROM analytics.alert_rule_whatsapp_recipients AS x
    WHERE x.rule_id = v_e.rule_id AND x.phone_e164 = v_e.phone_e164 AND x.consent_statement_version = 'WA-INTERNAL-TEST-1';
    GET DIAGNOSTICS v_removed = ROW_COUNT;

    UPDATE analytics.alert_rule_whatsapp_settings AS s
    SET enabled = FALSE, revision = s.revision + 1, updated_at = v_now, updated_by = p_revoked_by
    WHERE s.rule_id = v_e.rule_id AND s.enabled
      AND NOT EXISTS (SELECT 1 FROM analytics.alert_rule_whatsapp_recipients AS x WHERE x.rule_id = v_e.rule_id);
    SELECT COALESCE((SELECT s.enabled FROM analytics.alert_rule_whatsapp_settings AS s WHERE s.rule_id = v_e.rule_id), FALSE)
    INTO v_enabled;

    UPDATE analytics.alert_whatsapp_internal_test_enrolments AS e
    SET revoked_at = v_now, revoked_by = p_revoked_by, revoked_reason = btrim(p_reason), phone_e164 = NULL
    WHERE e.enrolment_id = v_e.enrolment_id;

    PERFORM admin.write_audit_event(
        gen_random_uuid(), p_revoked_by, 'ALERT_RULE_WHATSAPP_INTERNAL_TEST_REVOKED', 'ALERT_RULE_WHATSAPP', v_e.rule_id,
        v_rule.organization_id, v_rule.site_id,
        jsonb_build_object('enrolment_id', v_e.enrolment_id, 'phone_masked', v_e.phone_masked, 'expires_at', v_e.expires_at),
        jsonb_build_object('enrolment_id', v_e.enrolment_id, 'removed_recipients', v_removed,
                           'whatsapp_enabled', v_enabled, 'reason', btrim(p_reason))
    );

    enrolment_id := v_e.enrolment_id;
    removed_recipients := v_removed;
    whatsapp_enabled := v_enabled;
    RETURN NEXT;
END;
$function$;


-- ----------------------------------------------------------------------------
-- 5. Enqueue and claim: one alternative added to the consent check.
--    Bodies otherwise identical to migration 333.
-- ----------------------------------------------------------------------------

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
                   -- 334: Legal-approved wording, or the enrolled internal test recipient.
                   WHEN st.legal_review_status IS DISTINCT FROM 'APPROVED'
                        AND NOT analytics.alert_whatsapp_internal_test_eligible(r.rule_id, r.phone_e164, r.consent_statement_version)
                        THEN 'CONSENT_NOT_APPROVED'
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


-- ----------------------------------------------------------------------------
-- 6. Ownership and grants.
-- ----------------------------------------------------------------------------

DO $grants$
DECLARE
    v_sig TEXT;
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'analytics.alert_whatsapp_internal_test_eligible(uuid, text, text)',
        'analytics.enrol_whatsapp_internal_test_recipient(uuid, text, bigint, text, text, timestamptz, boolean, boolean)',
        'analytics.revoke_whatsapp_internal_test(bigint, text)',
        'analytics.alert_whatsapp_enqueue(uuid)',
        'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)'
    ] LOOP
        EXECUTE format('ALTER FUNCTION %s OWNER TO ems_admin', v_sig);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', v_sig);
    END LOOP;
    -- Unchanged from 333: the sender may claim. Nothing new is granted.
    GRANT EXECUTE ON FUNCTION analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz) TO ems_app;
END;
$grants$;

COMMENT ON FUNCTION analytics.alert_whatsapp_internal_test_eligible(UUID, TEXT, TEXT) IS
'Migration 334 (staging/test): TRUE only for a recipient recorded under WA-INTERNAL-TEST-1 whose rule and number match an unrevoked, unexpired (wall clock) internal test enrolment. Internal: not executable by any application role.';
COMMENT ON FUNCTION analytics.enrol_whatsapp_internal_test_recipient(UUID, TEXT, BIGINT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN) IS
'Migration 334 (staging/test), operator only: Product Owner-authorised enrolment of ONE WiseWatts-owned, Meta-verified test number on the Coimbatore AHU-2 rule for at most 7 days. Turns WhatsApp on for that rule and adds the one recipient under WA-INTERNAL-TEST-1; never touches the rule, its alerts or timers. Audited (masked number). Not a Legal approval.';
COMMENT ON FUNCTION analytics.revoke_whatsapp_internal_test(BIGINT, TEXT) IS
'Migration 334 (staging/test), operator only: ends the internal test enrolment (also when expired), removes the internal recipient (pending deliveries suppressed), switches WhatsApp off for the rule when no recipient is left, clears the full number. Audited.';
COMMENT ON FUNCTION analytics.claim_whatsapp_deliveries(TEXT, INTEGER, INTERVAL, TIMESTAMPTZ) IS
'WhatsApp sender (ems_app): lease up to p_limit due PENDING deliveries, re-checking the kill switch, 60-minute window, Active alert, WhatsApp settings and recipient eligibility (Legal-APPROVED consent, or the migration 334 internal test enrolment) first; non-qualifying rows become SUPPRESSED (or FAILED/EXPIRED) and are not returned.';


-- ----------------------------------------------------------------------------
-- 7. Postconditions.
-- ----------------------------------------------------------------------------

DO $post$
DECLARE
    v_sig  TEXT;
    v_role TEXT;
BEGIN
    IF (SELECT sending_enabled FROM analytics.alert_whatsapp_delivery_control WHERE id = 1) IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Migration 334 postcondition failed: WhatsApp sending must be off.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM analytics.alert_whatsapp_consent_statements
        WHERE version = 'WA-INTERNAL-TEST-1' AND retired_at IS NOT NULL AND legal_review_status = 'PENDING'
          AND legal_reviewed_by_name IS NULL AND legal_reviewed_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration 334 postcondition failed: WA-INTERNAL-TEST-1 must exist, be retired and carry no Legal approval.';
    END IF;
    IF analytics.alert_whatsapp_current_statement_version() IS NOT DISTINCT FROM 'WA-INTERNAL-TEST-1' THEN
        RAISE EXCEPTION 'Migration 334 postcondition failed: the internal test wording must never be the current wording.';
    END IF;
    FOREACH v_sig IN ARRAY ARRAY[
        'analytics.alert_whatsapp_internal_test_eligible(uuid, text, text)',
        'analytics.enrol_whatsapp_internal_test_recipient(uuid, text, bigint, text, text, timestamptz, boolean, boolean)',
        'analytics.revoke_whatsapp_internal_test(bigint, text)',
        'analytics.alert_whatsapp_enqueue(uuid)',
        'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)'
    ] LOOP
        IF NOT EXISTS (
            SELECT 1 FROM pg_proc AS p JOIN pg_roles AS r ON r.oid = p.proowner
            WHERE p.oid = v_sig::regprocedure AND p.prosecdef AND r.rolname = 'ems_admin' AND p.proconfig IS NOT NULL
        ) THEN
            RAISE EXCEPTION 'Migration 334 postcondition failed: % is not SECURITY DEFINER / ems_admin / pinned search_path.', v_sig;
        END IF;
        IF has_function_privilege('public', v_sig, 'EXECUTE') THEN
            RAISE EXCEPTION 'Migration 334 postcondition failed: PUBLIC can execute %.', v_sig;
        END IF;
    END LOOP;
    FOREACH v_role IN ARRAY ARRAY['ems_app', 'ems_customer_api', 'grafana_reader', 'ems_readonly'] LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_role) THEN
            FOREACH v_sig IN ARRAY ARRAY[
                'analytics.alert_whatsapp_internal_test_eligible(uuid, text, text)',
                'analytics.enrol_whatsapp_internal_test_recipient(uuid, text, bigint, text, text, timestamptz, boolean, boolean)',
                'analytics.revoke_whatsapp_internal_test(bigint, text)'
            ] LOOP
                IF has_function_privilege(v_role, v_sig, 'EXECUTE') THEN
                    RAISE EXCEPTION 'Migration 334 postcondition failed: % can execute %.', v_role, v_sig;
                END IF;
            END LOOP;
            IF has_table_privilege(v_role, 'analytics.alert_whatsapp_internal_test_enrolments', 'SELECT') THEN
                RAISE EXCEPTION 'Migration 334 postcondition failed: % can read the enrolment register.', v_role;
            END IF;
        END IF;
    END LOOP;
    IF NOT has_function_privilege('ems_app', 'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration 334 postcondition failed: the sender lost EXECUTE on claim_whatsapp_deliveries.';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ems_customer_api')
       AND has_function_privilege('ems_customer_api', 'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration 334 postcondition failed: the customer API can claim deliveries.';
    END IF;
END;
$post$;
