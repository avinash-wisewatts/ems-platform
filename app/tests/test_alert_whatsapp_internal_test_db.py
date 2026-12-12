"""WhatsApp internal test enrolment -- migration 334 against the disposable
ems_test database (ADR-026 Phase 2; Product Owner authorisation 2026-12-03).

The exception: ONE WiseWatts-owned, Meta-verified number on the Coimbatore
AHU-2 rule only, at most 7 days, recorded under the retired, Legal-PENDING
wording WA-INTERNAL-TEST-1, while WA-OPTIN-1 stays PENDING and every customer
protection stays as it was.

Every test runs in one rolled-back transaction on the ADR-024 fixtures; the
real evaluator drives occurrences. The AHU-2 rule id is fixed by 334's
constraint, so the fixture clones a fixture rule under that id. Nothing is
sent. Fictional numbers only (+1 202-555-01xx).
"""

from __future__ import annotations

import re
from datetime import timedelta

import psycopg
import pytest
from psycopg.types.json import Jsonb

from tests.test_alert_rules_db import CONNINFO, create, evaluate, tx, world  # noqa: F401  (fixtures)
from tests.test_alert_whatsapp_config_db import (  # noqa: F401  (wa is a fixture)
    ROLLBACK_333,
    ROLLBACK_334,
    ROLLBACK_335,
    ROOT,
    _sql_without_transaction_control,
    automation,
    new,
    save,
    wa,
)
from tests.test_alert_whatsapp_delivery_db import T0, claim, deliveries, feeder, run, sending

MIGRATION = ROOT / "postgres" / "migrations" / "334_alert_whatsapp_internal_test_enrolment.sql"
MIGRATION_333 = ROOT / "postgres" / "migrations" / "333_alert_whatsapp_delivery.sql"
AHU2 = "d8bc1522-6a34-4d10-b080-6b871d8e70c8"
TEST_PHONE, OTHER = "+12025550150", "+12025550151"  # fictional
INTERNAL = "WA-INTERNAL-TEST-1"

ENROL = "analytics.enrol_whatsapp_internal_test_recipient(uuid, text, bigint, text, text, timestamptz, boolean, boolean)"
REVOKE = "analytics.revoke_whatsapp_internal_test(bigint, text)"
ELIGIBLE = "analytics.alert_whatsapp_internal_test_eligible(uuid, text, text)"
TABLE = "analytics.alert_whatsapp_internal_test_enrolments"


# --- helpers --------------------------------------------------------------------------

def pend_optin(cur) -> None:
    """The real staging state: WA-OPTIN-1 Legal review PENDING (the wa fixture
    approves it inside the transaction; undo that)."""
    cur.execute("UPDATE analytics.alert_whatsapp_consent_statements SET legal_review_status = 'PENDING', "
                "legal_reviewed_by_name = NULL, legal_reviewed_at = NULL WHERE version = 'WA-OPTIN-1'")


def clone_rule(cur, source, rule_id, name) -> None:
    cur.execute(
        "INSERT INTO analytics.alert_rules SELECT (jsonb_populate_record(NULL::analytics.alert_rules, "
        "to_jsonb(r) || jsonb_build_object('rule_id', %s::text, 'name', %s::text))).* "
        "FROM analytics.alert_rules r WHERE r.rule_id = %s",
        (rule_id, name, source),
    )


def enrol(cur, user, *, rule=AHU2, phone=TEST_PHONE, expires="7 days", owned=True, verified=True,
          who="Test Product Owner", ref="PO authorisation (test)"):
    cur.execute(
        f"SELECT * FROM {ENROL[:ENROL.index('(')]}(%s, %s, %s, %s, %s, clock_timestamp() + %s::interval, %s, %s)",
        (rule, phone, user, who, ref, expires, owned, verified),
    )
    return cur.fetchone()


def revoke(cur, user, reason="test over"):
    cur.execute("SELECT * FROM analytics.revoke_whatsapp_internal_test(%s, %s)", (user, reason))
    return cur.fetchone()


def rule_row(cur, rule):
    cur.execute("SELECT to_jsonb(r) FROM analytics.alert_rules r WHERE r.rule_id = %s", (rule,))
    return cur.fetchone()[0]


def alert_rows(cur, rule):
    cur.execute("SELECT to_jsonb(a) - 'last_value' - 'last_value_at' - 'last_evaluated_at' - 'data_unavailable' "
                "FROM analytics.alerts a WHERE a.rule_id = %s ORDER BY triggered_at", (rule,))
    return [r[0] for r in cur.fetchall()]


def audit(cur, action):
    cur.execute("SELECT previous_values, new_values, actor_portal_user_id FROM admin.audit_events "
                "WHERE action = %s AND entity_id = %s ORDER BY occurred_at", (action, AHU2))
    return cur.fetchall()


def function_body(path, signature_start) -> str:
    text = path.read_text(encoding="utf-8")
    start = text.index(signature_start)
    body_start = text.index("AS $function$", start) + len("AS $function$")
    return text[body_start:text.index("$function$;", body_start)]


@pytest.fixture
def it(wa):
    cur = wa["cur"]
    pend_optin(cur)
    clone_rule(cur, wa["rule"], AHU2, "Seasons Restaurant AHU-2 Out of Hours Operation (test clone)")
    return dict(wa, ahu2=AHU2, feed=feeder(wa))


def activate(it, start=0):
    run(it["cur"], it["feed"], range(start, start + 6), 70)


def resolve(it, start):
    run(it["cur"], it["feed"], range(start, start + 2), 10)


# --- the exception works, for exactly what it covers ---------------------------------

def test_enrolment_adds_one_internal_recipient_and_never_touches_the_rule_or_its_occurrence(it):
    cur = it["cur"]
    activate(it)                                       # AHU-2 already ACTIVE (WhatsApp off)
    before_rule, before_alerts = rule_row(cur, AHU2), alert_rows(cur, AHU2)
    cur.execute("SELECT count(*) FROM analytics.alert_evaluation_candidates WHERE rule_id = %s", (AHU2,))
    before_candidates = cur.fetchone()

    enrolment_id, recipient_id, masked, _ = enrol(cur, it["u"]["admin"])

    assert masked == "•••• 0150"
    assert rule_row(cur, AHU2) == before_rule          # definition, version, timestamps unchanged
    assert alert_rows(cur, AHU2) == before_alerts      # the Active occurrence is not ended or restarted
    cur.execute("SELECT count(*) FROM analytics.alert_evaluation_candidates WHERE rule_id = %s", (AHU2,))
    assert cur.fetchone() == before_candidates
    cur.execute("SELECT enabled FROM analytics.alert_rule_whatsapp_settings WHERE rule_id = %s", (AHU2,))
    assert cur.fetchone() == (True,)
    cur.execute("SELECT recipient_id, phone_e164, consent_statement_version, consent_state "
                "FROM analytics.alert_rule_whatsapp_recipients WHERE rule_id = %s", (AHU2,))
    assert cur.fetchall() == [(recipient_id, TEST_PHONE, INTERNAL, "CONFIRMED")]
    cur.execute(f"SELECT enrolment_id, authorised_by_role, expires_at - authorised_at <= interval '7 days' FROM {TABLE}")
    assert cur.fetchall() == [(enrolment_id, "Product Owner", True)]
    # WA-OPTIN-1 untouched: still PENDING, no reviewer.
    cur.execute("SELECT legal_review_status, legal_reviewed_by_name FROM analytics.alert_whatsapp_consent_statements "
                "WHERE version = 'WA-OPTIN-1'")
    assert cur.fetchone() == ("PENDING", None)
    # Audit: masked number only, explicitly not a Legal approval.
    (prev, new_values, actor), = audit(cur, "ALERT_RULE_WHATSAPP_INTERNAL_TEST_ENROLLED")
    assert actor == it["u"]["admin"]
    assert new_values["legal_approval"] is False and new_values["phone_masked"] == "•••• 0150"
    assert "2025550150" not in str(prev) + str(new_values)


def test_the_occurrence_active_at_enrolment_never_sends_a_new_one_does_once(it):
    cur = it["cur"]
    activate(it)                                       # Active before WhatsApp existed
    enrol(cur, it["u"]["admin"])
    sending(cur)
    run(cur, it["feed"], range(6, 12), 70)             # still the same occurrence
    assert deliveries(cur, AHU2) == []
    resolve(it, 12)
    activate(it, 14)                                   # a NEW occurrence
    rows = deliveries(cur, AHU2)
    assert [(r["status"], r["phone_e164"], r["consent_statement_version"]) for r in rows] == [
        ("PENDING", TEST_PHONE, INTERNAL)]
    claimed = claim(cur, T0 + timedelta(minutes=19, seconds=10))
    assert [(c[1], c[3]) for c in claimed] == [(TEST_PHONE, 1)]


def test_quiet_period_and_once_per_occurrence_still_apply(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    sending(cur)
    activate(it)
    run(cur, it["feed"], range(6, 10), 70)
    resolve(it, 10)
    activate(it, 12)                                   # second occurrence within 60 minutes
    assert [(r["status"], r["status_reason"]) for r in deliveries(cur, AHU2)] == [
        ("PENDING", None), ("SUPPRESSED", "QUIET_PERIOD")]


# --- customer protections are unchanged ----------------------------------------------

def test_customer_opt_ins_stay_closed_while_wa_optin_1_is_pending(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    assert save(cur, it["u"]["admin"], it["rule2"], True, [new(OTHER)], 0)[0] == "whatsapp_consent_legal_review_pending"
    cur.execute("SELECT consent_statement ->> 'unavailable_reason' FROM analytics.get_portal_alert_rule_whatsapp(%s, %s)",
                (it["u"]["admin"], it["rule2"]))
    assert cur.fetchone() == ("legal_review_pending",)


def _customer_recipient(cur, rule, phone, user, org, site):
    cur.execute(
        "INSERT INTO analytics.alert_rule_whatsapp_settings (rule_id, organization_id, site_id, enabled, created_by, updated_by) "
        "VALUES (%s, %s, %s, TRUE, %s, %s) ON CONFLICT (rule_id) DO UPDATE SET enabled = TRUE", (rule, org, site, user, user))
    cur.execute(
        "INSERT INTO analytics.alert_rule_whatsapp_recipients (rule_id, phone_e164, consent_confirmed_at, consent_confirmed_by, "
        "consent_statement_version, consent_business_name, created_by) "
        "VALUES (%s, %s, clock_timestamp(), %s, 'WA-OPTIN-1', 'Fictional A Hotels Pvt Ltd', %s)", (rule, phone, user, user))


@pytest.mark.parametrize("same_number_other_rule", [False, True])
def test_a_wa_optin_1_recipient_is_never_eligible_even_beside_or_with_the_enrolled_number(it, same_number_other_rule):
    """Customer consents are recorded under WA-OPTIN-1: the exception never
    applies to them -- neither a different number on the AHU-2 rule nor the
    enrolled number itself on another rule."""
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    org = it["org"]
    if same_number_other_rule:
        clone_rule(cur, it["rule"], "11111111-2222-3333-4444-555555555555", "Other rule clone")
        _customer_recipient(cur, "11111111-2222-3333-4444-555555555555", TEST_PHONE, it["u"]["admin"], org, it["site"])
        target = "11111111-2222-3333-4444-555555555555"
    else:
        _customer_recipient(cur, AHU2, OTHER, it["u"]["admin"], org, it["site"])
        target = AHU2
    sending(cur)
    activate(it)
    rows = [r for r in deliveries(cur, target) if r["consent_statement_version"] == "WA-OPTIN-1"]
    assert [(r["status"], r["status_reason"]) for r in rows] == [("SUPPRESSED", "CONSENT_NOT_APPROVED")]


def test_the_internal_wording_is_retired_pending_and_never_current(it):
    cur = it["cur"]
    cur.execute("SELECT retired_at IS NOT NULL, legal_review_status, legal_reviewed_by_name, legal_reviewed_at "
                "FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (INTERNAL,))
    assert cur.fetchone() == (True, "PENDING", None, None)
    cur.execute("SELECT analytics.alert_whatsapp_current_statement_version()")
    assert cur.fetchone() == ("WA-OPTIN-1",)
    # An administrator can never confirm it through the portal.
    assert save(cur, it["u"]["admin"], it["rule2"], True, [new(OTHER)], 0, version=INTERNAL)[0] in (
        "whatsapp_consent_legal_review_pending", "whatsapp_consent_statement_changed")


# --- expiry, revocation ---------------------------------------------------------------

def _expire(cur):
    cur.execute(f"UPDATE {TABLE} SET authorised_at = now() - interval '7 days', "
                "expires_at = now() - interval '1 day'")


def test_an_expired_enrolment_is_not_eligible_at_enqueue(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    _expire(cur)
    sending(cur)
    activate(it)
    assert [(r["status"], r["status_reason"]) for r in deliveries(cur, AHU2)] == [("SUPPRESSED", "CONSENT_NOT_APPROVED")]


def test_expiry_between_queueing_and_claim_suppresses_at_claim(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    sending(cur)
    activate(it)
    assert deliveries(cur, AHU2)[0]["status"] == "PENDING"
    _expire(cur)
    assert claim(cur, T0 + timedelta(minutes=5, seconds=10)) == []
    assert [(r["status"], r["status_reason"]) for r in deliveries(cur, AHU2)] == [("SUPPRESSED", "RECIPIENT_NOT_ELIGIBLE")]


def test_revocation_removes_the_recipient_suppresses_pending_and_clears_the_number(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    sending(cur)
    activate(it)
    before_rule, before_alerts = rule_row(cur, AHU2), alert_rows(cur, AHU2)
    _, removed, enabled = revoke(cur, it["u"]["admin"])
    assert (removed, enabled) == (1, False)
    assert [(r["status"], r["status_reason"], r["phone_e164"]) for r in deliveries(cur, AHU2)] == [
        ("SUPPRESSED", "RECIPIENT_REMOVED", None)]
    cur.execute(f"SELECT phone_e164, phone_masked, revoked_reason FROM {TABLE}")
    assert cur.fetchall() == [(None, "•••• 0150", "test over")]
    assert rule_row(cur, AHU2) == before_rule and alert_rows(cur, AHU2) == before_alerts
    assert len(audit(cur, "ALERT_RULE_WHATSAPP_INTERNAL_TEST_REVOKED")) == 1
    enrol(cur, it["u"]["admin"])                       # a new enrolment is possible after revocation


def test_revocation_also_ends_an_expired_enrolment_and_refuses_when_none_is_in_force(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    _expire(cur)
    assert revoke(cur, it["u"]["admin"])[1] == 1
    with pytest.raises(psycopg.errors.InvalidParameterValue, match="no enrolment is in force"):
        revoke(cur, it["u"]["admin"])


# --- refusals and hard limits -----------------------------------------------------------

@pytest.mark.parametrize("kwargs,match", [
    ({"phone": "12025550150"}, "E.164"),
    ({"owned": False}, "WiseWatts-owned and Meta-verified"),
    ({"verified": False}, "WiseWatts-owned and Meta-verified"),
    ({"expires": "7 days 1 minute"}, "at most 7 days"),
    ({"expires": "-1 minute"}, "at most 7 days"),
    ({"who": "  "}, None),
])
def test_invalid_enrolments_are_refused(it, kwargs, match):
    cur = it["cur"]
    with pytest.raises(psycopg.Error, match=match):
        enrol(cur, it["u"]["admin"], **kwargs)


def test_only_the_ahu2_rule_can_be_enrolled(it):
    with pytest.raises(psycopg.errors.InvalidParameterValue, match="only the enabled Coimbatore AHU-2 rule"):
        enrol(it["cur"], it["u"]["admin"], rule=it["rule"])


def test_a_disabled_ahu2_rule_is_refused(it):
    cur = it["cur"]
    cur.execute("UPDATE analytics.alert_rules SET enabled = FALSE WHERE rule_id = %s", (AHU2,))
    with pytest.raises(psycopg.errors.InvalidParameterValue, match="only the enabled Coimbatore AHU-2 rule"):
        enrol(cur, it["u"]["admin"])


def test_only_one_enrolment_can_be_in_force(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    with pytest.raises(psycopg.errors.UniqueViolation, match="another enrolment is not revoked"):
        enrol(cur, it["u"]["admin"], phone=OTHER)


def test_another_rule_with_whatsapp_on_blocks_enrolment(it):
    cur = it["cur"]
    pend = it["u"]["admin"]
    _customer_recipient(cur, it["rule2"], OTHER, pend, it["org"], it["site"])
    with pytest.raises(psycopg.errors.InvalidParameterValue, match="another rule has WhatsApp switched on"):
        enrol(cur, pend)


@pytest.mark.parametrize("user", ["viewer", "operator", "admin_b", "automation"])
def test_the_recording_user_must_be_an_alert_configurer_of_the_site(it, user):
    cur = it["cur"]
    if user == "automation":
        automation(cur, it["u"]["admin"], it["site"], it["org"])
        user_id = it["u"]["admin"]
    else:
        user_id = it["u"][user]
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        enrol(cur, user_id)


@pytest.mark.parametrize("change,constraint", [
    ("rule_id = '11111111-2222-3333-4444-555555555555'", "alert_whatsapp_internal_test_rule_chk"),
    ("expires_at = authorised_at + interval '8 days'", "alert_whatsapp_internal_test_expiry_chk"),
    ("authorised_by_role = 'Legal'", "alert_whatsapp_internal_test_role_chk"),
    ("phone_e164 = NULL", "alert_whatsapp_internal_test_revoked_chk"),
])
def test_table_constraints_hold_even_for_direct_writes(it, change, constraint):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    with pytest.raises(psycopg.errors.IntegrityError, match=constraint):
        cur.execute(f"UPDATE {TABLE} SET {change}")


# --- grants -------------------------------------------------------------------------------

@pytest.mark.parametrize("sig", [ENROL, REVOKE, ELIGIBLE])
@pytest.mark.parametrize("role", ["public", "ems_app", "ems_customer_api", "grafana_reader"])
def test_no_application_role_can_call_the_operator_functions(sig, role):
    with psycopg.connect(CONNINFO) as c:
        if not c.execute("SELECT 1 FROM pg_roles WHERE rolname = %s OR %s = 'public'", (role, role)).fetchone():
            pytest.skip(f"{role} not present")
        row = c.execute(
            "SELECT p.prosecdef, r.rolname, p.proconfig IS NOT NULL, has_function_privilege(%s, p.oid, 'EXECUTE') "
            "FROM pg_proc p JOIN pg_roles r ON r.oid = p.proowner WHERE p.oid = %s::regprocedure",
            (role, sig),
        ).fetchone()
    assert row == (True, "ems_admin", True, False)


@pytest.mark.parametrize("role", ["public", "ems_app", "ems_customer_api", "grafana_reader"])
def test_no_application_role_reads_the_register(role):
    with psycopg.connect(CONNINFO) as c:
        if not c.execute("SELECT 1 FROM pg_roles WHERE rolname = %s OR %s = 'public'", (role, role)).fetchone():
            pytest.skip(f"{role} not present")
        assert c.execute("SELECT has_table_privilege(%s, %s, 'SELECT')", (role, TABLE)).fetchone() == (False,)


def test_the_sender_can_still_claim_and_the_customer_api_cannot():
    with psycopg.connect(CONNINFO) as c:
        sig = "analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)"
        assert c.execute("SELECT has_function_privilege('ems_app', %s, 'EXECUTE')", (sig,)).fetchone() == (True,)
        if c.execute("SELECT 1 FROM pg_roles WHERE rolname = 'ems_customer_api'").fetchone():
            assert c.execute("SELECT has_function_privilege('ems_customer_api', %s, 'EXECUTE')", (sig,)).fetchone() == (False,)


# --- migration body, re-apply, rollback ------------------------------------------------------

def _without_the_334_alternatives(body: str) -> str:
    body = re.sub(r"\n *-- 334: [^\n]*", "", body)
    body = body.replace(
        "WHEN st.legal_review_status IS DISTINCT FROM 'APPROVED'\n"
        "                        AND NOT analytics.alert_whatsapp_internal_test_eligible(r.rule_id, r.phone_e164, r.consent_statement_version)\n"
        "                        THEN 'CONSENT_NOT_APPROVED'",
        "WHEN st.legal_review_status IS DISTINCT FROM 'APPROVED' THEN 'CONSENT_NOT_APPROVED'")
    body = body.replace(
        "AND (st.legal_review_status = 'APPROVED'\n"
        "                       OR analytics.alert_whatsapp_internal_test_eligible(rc.rule_id, rc.phone_e164, rc.consent_statement_version))",
        "AND st.legal_review_status = 'APPROVED'")
    return body


@pytest.mark.parametrize("signature", [
    "CREATE OR REPLACE FUNCTION analytics.alert_whatsapp_enqueue(",
    "CREATE OR REPLACE FUNCTION analytics.claim_whatsapp_deliveries(",
])
def test_334_changes_only_the_consent_alternative_in_the_333_functions(signature):
    assert _without_the_334_alternatives(function_body(MIGRATION, signature)) == function_body(MIGRATION_333, signature)


def test_migration_reapplies_idempotently_and_keeps_an_enrolment(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    cur.execute(MIGRATION.read_text(encoding="utf-8"))
    cur.execute(MIGRATION.read_text(encoding="utf-8"))
    cur.execute(f"SELECT count(*) FROM {TABLE} WHERE revoked_at IS NULL")
    assert cur.fetchone() == (1,)
    cur.execute("SELECT count(*) FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (INTERNAL,))
    assert cur.fetchone() == (1,)


def test_rollback_order_and_rollback_restore_the_333_functions(it):
    cur = it["cur"]
    enrol(cur, it["u"]["admin"])
    _customer_recipient(cur, it["rule2"], OTHER, it["u"]["admin"], it["org"], it["site"])
    sending(cur)
    activate(it)
    cur.execute("SAVEPOINT order_check")
    with pytest.raises(psycopg.errors.RaiseException, match="migration 334 is applied"):
        cur.execute(_sql_without_transaction_control(ROLLBACK_333))
    cur.execute("ROLLBACK TO SAVEPOINT order_check")

    notices: list[str] = []
    cur.connection.add_notice_handler(lambda n: notices.append(n.message_primary))
    cur.execute(_sql_without_transaction_control(ROLLBACK_335))  # 335 builds on 334
    cur.execute(_sql_without_transaction_control(ROLLBACK_334))
    assert any("1 enrolment(s) (1 unrevoked), 1 internal test recipient(s)" in n for n in notices), notices

    for sig in ("analytics.alert_whatsapp_enqueue(uuid)", "analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)"):
        cur.execute("SELECT prosrc FROM pg_proc WHERE oid = %s::regprocedure", (sig,))
        name = sig[:sig.index("(") + 1]
        assert cur.fetchone()[0] == function_body(MIGRATION_333, f"CREATE OR REPLACE FUNCTION {name}")
    cur.execute("SELECT has_function_privilege('ems_app', 'analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)', 'EXECUTE')")
    assert cur.fetchone() == (True,)
    for obj in (TABLE,):
        cur.execute("SELECT to_regclass(%s)", (obj,))
        assert cur.fetchone() == (None,)
    for sig in (ENROL, REVOKE, ELIGIBLE):
        cur.execute("SELECT to_regprocedure(%s)", (sig,))
        assert cur.fetchone() == (None,)
    cur.execute("SELECT count(*) FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (INTERNAL,))
    assert cur.fetchone() == (0,)
    cur.execute("SELECT rule_id, consent_statement_version FROM analytics.alert_rule_whatsapp_recipients ORDER BY rule_id")
    assert cur.fetchall() == [(it["rule2"], "WA-OPTIN-1")]   # customer configuration untouched
    cur.execute("SELECT enabled FROM analytics.alert_rule_whatsapp_settings WHERE rule_id = %s", (AHU2,))
    assert cur.fetchone() == (False,)
    cur.execute("SELECT status, status_reason, phone_e164 FROM analytics.alert_whatsapp_deliveries WHERE rule_id = %s", (AHU2,))
    assert cur.fetchall() == [("SUPPRESSED", "RECIPIENT_REMOVED", None)]
    cur.execute("SELECT legal_review_status FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-OPTIN-1'")
    assert cur.fetchone() == ("PENDING",)
    cur.execute("SELECT count(*) FROM admin.schema_migrations WHERE migration_id = '334_alert_whatsapp_internal_test_enrolment'")
    assert cur.fetchone() == (0,)
    activate(it, 20)                                   # evaluator and 333 enqueue still work
    sending(cur, False)
    cur.execute(MIGRATION.read_text(encoding="utf-8"))  # and 334 re-applies after its rollback
