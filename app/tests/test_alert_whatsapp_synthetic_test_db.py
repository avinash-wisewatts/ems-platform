"""WhatsApp synthetic delivery test -- migration 335 against the disposable
ems_test database (ADR-026 Phase 2; Product Owner authorisation 2026-12-07).

ONE labelled synthetic message to ONE WiseWatts-owned, Meta-verified number,
through the same outbox, sender, provider client and receipt webhook as an
alert message -- without any alert occurrence, rule, tenant, WhatsApp
configuration or customer recipient. Single use, never retried, at most two
hours, one open test, isolated from customer alert delivery, while
WA-OPTIN-1 stays PENDING.

Every test runs in one rolled-back transaction on the ADR-024 fixtures.
Nothing is sent: only the HTTP transport to Meta is simulated. Fictional
numbers only (+1 202-555-01xx).
"""

from __future__ import annotations

import re
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone

import psycopg
import pytest

from tests.test_alert_rules_db import CONNINFO, create, evaluate, tx, world  # noqa: F401  (fixtures)
from tests.test_alert_whatsapp_config_db import (  # noqa: F401  (wa is a fixture)
    ROLLBACK_334,
    ROLLBACK_335,
    ROOT,
    _sql_without_transaction_control,
    automation,
    new,
    save,
    wa,
)
from tests.test_alert_whatsapp_delivery_db import T0, claim, deliveries, feeder, result, run, sending
from tests.test_alert_whatsapp_internal_test_db import AHU2, clone_rule, enrol, function_body, pend_optin

MIGRATION = ROOT / "postgres" / "migrations" / "335_alert_whatsapp_synthetic_test.sql"
MIGRATION_334 = ROOT / "postgres" / "migrations" / "334_alert_whatsapp_internal_test_enrolment.sql"
MIGRATION_333 = ROOT / "postgres" / "migrations" / "333_alert_whatsapp_delivery.sql"
PHONE, OTHER = "+12025550160", "+12025550161"  # fictional
SYN = "WA-INTERNAL-SYNTHETIC-1"
WORKER = "synthetic-test-worker"

AUTHORISE = "analytics.authorise_whatsapp_synthetic_test(text, bigint, text, text, timestamptz, boolean, boolean)"
ENQUEUE = "analytics.enqueue_whatsapp_synthetic_test(uuid, bigint)"
CLOSE = "analytics.close_whatsapp_synthetic_test(bigint, text)"
GET = "analytics.get_whatsapp_synthetic_test(uuid)"
REASON = "analytics.alert_whatsapp_synthetic_claim_reason(uuid, text, integer, timestamptz, boolean, timestamptz)"
OPERATOR_OK = "analytics.alert_whatsapp_synthetic_operator_ok(bigint)"
OPERATOR_FUNCS = [AUTHORISE, ENQUEUE, CLOSE, GET, REASON, OPERATOR_OK]
CLAIM = "analytics.claim_whatsapp_deliveries(text, integer, interval, timestamptz)"
RESULT = "analytics.record_whatsapp_send_result(uuid, text, text, text, text, timestamptz, timestamptz)"
TABLE = "analytics.alert_whatsapp_synthetic_tests"

# The six template variables of ems_operational_alert, in order:
# business, alert name, asset, condition, value, time.
EXPECTED_VARIABLES = ["WiseWatts (internal test)", "TEST ONLY: synthetic WhatsApp delivery check",
                      "No real asset (synthetic)", "Test value greater than 0", "1"]
TIME_VARIABLE = re.compile(r"^\d{2} [A-Z][a-z]{2} \d{4}, \d{2}:\d{2} IST$")


# --- helpers --------------------------------------------------------------------------

@contextmanager
def refused(cur, exc, match=None):
    """Expect a refusal and keep the test transaction usable afterwards."""
    cur.execute("SAVEPOINT refused")
    with pytest.raises(exc, match=match):
        yield
    cur.execute("ROLLBACK TO SAVEPOINT refused")


def authorise(cur, user, *, phone=PHONE, expires="90 minutes", owned=True, verified=True,
              who="Test Product Owner", ref="PO authorisation (test)"):
    cur.execute(
        "SELECT * FROM analytics.authorise_whatsapp_synthetic_test(%s, %s, %s, %s, clock_timestamp() + %s::interval, %s, %s)",
        (phone, user, who, ref, expires, owned, verified),
    )
    return cur.fetchone()


def enqueue(cur, test_id, user):
    cur.execute("SELECT * FROM analytics.enqueue_whatsapp_synthetic_test(%s, %s)", (test_id, user))
    return cur.fetchone()


def close(cur, user, reason="test over"):
    cur.execute("SELECT * FROM analytics.close_whatsapp_synthetic_test(%s, %s)", (user, reason))
    return cur.fetchone()


def synthetic(cur) -> list[dict]:
    cur.execute("SELECT * FROM analytics.alert_whatsapp_deliveries WHERE synthetic_test_id IS NOT NULL ORDER BY created_at")
    cols = [c.name for c in cur.description]
    return [dict(zip(cols, r)) for r in cur.fetchall()]


def register_row(cur, test_id) -> dict:
    cur.execute(f"SELECT * FROM {TABLE} WHERE synthetic_test_id = %s", (test_id,))
    cols = [c.name for c in cur.description]
    return dict(zip(cols, cur.fetchone()))


def claim_now(cur, *, worker=WORKER, lease="5 minutes", at_offset="0 seconds") -> list[tuple]:
    cur.execute(
        "SELECT delivery_id, phone_e164, message, attempts FROM analytics.claim_whatsapp_deliveries("
        "%s, 10, %s::interval, clock_timestamp() + %s::interval)",
        (worker, lease, at_offset),
    )
    return cur.fetchall()


def begin_now(cur, delivery, *, worker=WORKER) -> bool:
    cur.execute("SELECT analytics.begin_whatsapp_send(%s, %s, interval '15 seconds')", (delivery, worker))
    return cur.fetchone()[0]


def result_now(cur, delivery, outcome, *, worker=WORKER, message_id=None, code=None, retry_at=None):
    cur.execute("SELECT analytics.record_whatsapp_send_result(%s, %s, %s, %s, %s, %s)",
                (delivery, worker, outcome, message_id, code, retry_at))
    return cur.fetchone()[0]


def audit(cur, action):
    cur.execute("SELECT entity_id, organization_id, site_id, previous_values, new_values, actor_portal_user_id, actor_type "
                "FROM admin.audit_events WHERE action = %s ORDER BY occurred_at", (action,))
    return cur.fetchall()


def customer_state(cur):
    """Everything customer-facing the synthetic test must never touch."""
    cur.execute("""
        SELECT (SELECT jsonb_agg(to_jsonb(r) ORDER BY r.rule_id) FROM analytics.alert_rules r),
               (SELECT jsonb_agg(to_jsonb(a) ORDER BY a.alert_id) FROM analytics.alerts a),
               (SELECT jsonb_agg(to_jsonb(s) ORDER BY s.rule_id) FROM analytics.alert_rule_whatsapp_settings s),
               (SELECT jsonb_agg(to_jsonb(x) ORDER BY x.recipient_id) FROM analytics.alert_rule_whatsapp_recipients x),
               (SELECT jsonb_agg(to_jsonb(e) ORDER BY e.enrolment_id) FROM analytics.alert_whatsapp_internal_test_enrolments e),
               (SELECT jsonb_agg(to_jsonb(c) ORDER BY c.version) FROM analytics.alert_whatsapp_consent_statements c)
    """)
    return cur.fetchone()


def expire_test(cur):
    cur.execute(f"UPDATE {TABLE} SET authorised_at = now() - interval '3 hours', expires_at = now() - interval '1 hour'")


def settings_on(cur, sy, rule=None):
    cur.execute(
        "INSERT INTO analytics.alert_rule_whatsapp_settings (rule_id, organization_id, site_id, enabled, created_by, updated_by) "
        "VALUES (%s, %s, %s, TRUE, %s, %s)", (rule or sy["rule"], sy["org"], sy["site"], sy["u"]["admin"], sy["u"]["admin"]))


def customer_recipient(cur, sy, enabled=False):
    cur.execute(
        "INSERT INTO analytics.alert_rule_whatsapp_settings (rule_id, organization_id, site_id, enabled, created_by, updated_by) "
        "VALUES (%s, %s, %s, %s, %s, %s)", (sy["rule2"], sy["org"], sy["site"], enabled, sy["u"]["admin"], sy["u"]["admin"]))
    cur.execute(
        "INSERT INTO analytics.alert_rule_whatsapp_recipients (rule_id, phone_e164, consent_confirmed_at, consent_confirmed_by, "
        "consent_statement_version, consent_business_name, created_by) "
        "VALUES (%s, %s, clock_timestamp(), %s, 'WA-OPTIN-1', 'Fictional A Hotels Pvt Ltd', %s)",
        (sy["rule2"], OTHER, sy["u"]["admin"], sy["u"]["admin"]))


def pending_alert_delivery(cur, sy):
    cur.execute(
        "INSERT INTO analytics.alert_whatsapp_deliveries (alert_id, rule_id, recipient_id, organization_id, site_id, "
        "phone_e164, phone_masked, consent_statement_version, message, status, next_attempt_at, created_at, updated_at) "
        "VALUES (gen_random_uuid(), %s, gen_random_uuid(), %s, %s, %s, '•••• 0161', 'WA-OPTIN-1', '{}', 'PENDING', "
        "clock_timestamp(), clock_timestamp(), clock_timestamp())", (sy["rule"], sy["org"], sy["site"], OTHER))


def enrol_ahu2(cur, sy):
    clone_rule(cur, sy["rule"], AHU2, "Seasons Restaurant AHU-2 Out of Hours Operation (test clone)")
    enrol(cur, sy["u"]["admin"])


@pytest.fixture
def sy(wa):
    """The real staging state: WA-OPTIN-1 PENDING, no WhatsApp configuration,
    sending off. 'staff' is an active GLOBAL ADMIN (WiseWatts staff)."""
    cur = wa["cur"]
    pend_optin(cur)
    return dict(wa, staff=wa["u"]["g_admin"])


def armed(sy):
    """Authorised, switch on, enqueued: returns (test_id, delivery_id)."""
    cur = sy["cur"]
    test_id = authorise(cur, sy["staff"])[0]
    sending(cur)
    delivery_id = enqueue(cur, test_id, sy["staff"])[0]
    return test_id, delivery_id


# --- the whole path, once --------------------------------------------------------------

def test_end_to_end_one_synthetic_message_through_the_real_sender_client_and_webhook(sy, monkeypatch):
    """A real ACTIVE alert occurrence exists (WhatsApp off for its rule) and
    stays byte-identical. The synthetic message is queued by the operator
    function, claimed and sent by the real sender (real service module, real
    Meta client over httpx.MockTransport), and a signed callback through the
    real customer app marks it DELIVERED. Exactly one provider request."""
    import asyncio
    import hashlib
    import hmac
    import json

    import httpx
    from fastapi.testclient import TestClient

    import src.config as config
    import src.customer_main as customer_main
    import src.routers.whatsapp_webhook as wh
    from src import whatsapp_delivery_service
    from src.whatsapp_config import WhatsAppSettings
    from src.whatsapp_provider import MetaWhatsAppClient
    from src.whatsapp_sender import WhatsAppSender

    cur = sy["cur"]

    async def on_test_transaction(sql, params):
        cur.execute(sql, params)
        if cur.description is None:
            return []
        cols = [c.name for c in cur.description]
        return [dict(zip(cols, r)) for r in cur.fetchall()]

    monkeypatch.setattr(whatsapp_delivery_service, "_call", on_test_transaction)

    feed = feeder(sy)
    run(cur, feed, range(0, 6), 70)                    # a real occurrence, ACTIVE, WhatsApp off
    cur.execute("SELECT count(*) FROM analytics.alerts WHERE rule_id = %s AND state = 'ACTIVE'", (sy["rule"],))
    assert cur.fetchone() == (1,)
    before = customer_state(cur)

    test_id, masked, _ = authorise(cur, sy["staff"])
    assert masked == "•••• 0160"
    sending(cur)
    delivery_id, _ = enqueue(cur, test_id, sy["staff"])
    assert deliveries(cur, sy["rule"]) == []           # the real occurrence queued nothing

    secret, verify = "e2e-app-secret-not-real", "e2e-verify-not-real"
    settings = WhatsAppSettings(
        EMS_WHATSAPP_SENDING_ENABLED=True, EMS_WHATSAPP_ACCESS_TOKEN="e2e-token-not-real",
        EMS_WHATSAPP_PHONE_NUMBER_ID="1234567890", EMS_WHATSAPP_TEMPLATE_NAME="ems_operational_alert",
        EMS_WHATSAPP_TEMPLATE_LANGUAGE="en_US", EMS_WHATSAPP_RECIPIENT_ALLOWLIST=PHONE, EMS_WHATSAPP_BATCH_SIZE=1,
        EMS_WHATSAPP_APP_SECRET=secret, EMS_WHATSAPP_WEBHOOK_VERIFY_TOKEN=verify)
    requests: list[dict] = []

    def meta(request: httpx.Request) -> httpx.Response:
        requests.append(json.loads(request.content))
        return httpx.Response(200, json={"messaging_product": "whatsapp", "contacts": [{"wa_id": "12025550160"}],
                                         "messages": [{"id": "wamid.SYN1"}]})

    client = MetaWhatsAppClient(settings, httpx.AsyncClient(transport=httpx.MockTransport(meta)))
    sender = WhatsAppSender(settings, client, worker_id="e2e-synthetic-worker")
    asyncio.run(sender.run_once())
    asyncio.run(sender.run_once())                     # nothing left: never twice
    asyncio.run(sender.run_once())

    assert len(requests) == 1
    sent = requests[0]
    assert sent["to"] == "12025550160"
    assert (sent["type"], sent["template"]["name"], sent["template"]["language"]["code"]) == (
        "template", "ems_operational_alert", "en_US")
    variables = [p["text"] for p in sent["template"]["components"][0]["parameters"]]
    assert len(variables) == 6
    assert variables[:5] == EXPECTED_VARIABLES
    assert TIME_VARIABLE.match(variables[5]), variables[5]

    (row,) = synthetic(cur)
    assert (row["delivery_id"], row["status"], row["provider_message_id"], row["phone_e164"], row["attempts"]) == (
        delivery_id, "SUBMITTED", "wamid.SYN1", None, 1)

    config.use_core_settings(customer_main.settings)
    monkeypatch.setattr(wh, "_settings", lambda: settings)
    try:
        web = TestClient(customer_main.app, follow_redirects=False)
        ts = int(datetime.now(timezone.utc).timestamp())
        for status, offset in (("sent", 1), ("delivered", 2)):
            raw = json.dumps({"object": "whatsapp_business_account", "entry": [{"id": "1", "changes": [{
                "field": "messages", "value": {"statuses": [
                    {"id": "wamid.SYN1", "status": status, "timestamp": str(ts + offset),
                     "recipient_id": "12025550160"}]}}]}]}).encode()
            signature = "sha256=" + hmac.new(secret.encode(), raw, hashlib.sha256).hexdigest()
            response = web.post(wh.WEBHOOK_PATH, content=raw,
                                headers={"X-Hub-Signature-256": signature, "Content-Type": "application/json"})
            assert response.status_code == 200 and response.json()["applied"] == 1
    finally:
        config._core_settings = None

    cur.execute(f"SELECT state, phone_masked, delivery_id, delivery_status, attempts, sent_at, delivered_at FROM {GET[:GET.index('(')]}(%s)",
                (test_id,))
    assert cur.fetchone() == ("ENQUEUED", "•••• 0160", delivery_id, "DELIVERED", 1,
                              datetime.fromtimestamp(ts + 1, timezone.utc), datetime.fromtimestamp(ts + 2, timezone.utc))
    assert close(cur, sy["staff"])[2] == "DELIVERED"
    assert register_row(cur, test_id)["phone_e164"] is None
    assert customer_state(cur) == before               # rules, occurrences, configuration, wording untouched
    # Not in any portal rule history; counted in the operational overview.
    cur.execute("SELECT count(*) FROM analytics.get_portal_alert_rule_whatsapp_deliveries(%s, %s) WHERE result = 'ok' "
                "AND delivery_id IS NOT NULL", (sy["u"]["admin"], sy["rule"]))
    assert cur.fetchone() == (0,)
    cur.execute("SELECT delivered_24h FROM analytics.get_whatsapp_delivery_overview()")
    assert cur.fetchone() == (1,)


def test_authorisation_queues_nothing_and_is_audited_with_the_masked_number_only(sy):
    cur = sy["cur"]
    before = customer_state(cur)
    test_id, masked, expires_at = authorise(cur, sy["staff"])
    row = register_row(cur, test_id)
    assert (row["state"], row["phone_e164"], row["phone_masked"], row["authorised_by_role"], row["delivery_id"]) == (
        "AUTHORISED", PHONE, "•••• 0160", "Product Owner", None)
    assert synthetic(cur) == []
    assert customer_state(cur) == before
    ((entity, org, site, prev, new_values, actor, actor_type),) = audit(cur, "ALERT_WHATSAPP_SYNTHETIC_TEST_AUTHORISED")
    assert (entity, org, site, actor, actor_type) == (test_id, None, None, sy["staff"], "WISEWATTS_STAFF")
    assert new_values["legal_approval"] is False and new_values["phone_masked"] == "•••• 0160"
    assert new_values["consent_statement_version"] == SYN
    assert "2025550160" not in str(prev) + str(new_values)


def test_enqueue_creates_exactly_one_tenantless_delivery_and_is_single_use(sy):
    cur = sy["cur"]
    test_id, delivery_id = armed(sy)
    (row,) = synthetic(cur)
    assert row["delivery_id"] == delivery_id
    assert [row[k] for k in ("alert_id", "rule_id", "recipient_id", "organization_id", "site_id")] == [None] * 5
    assert (row["status"], row["phone_e164"], row["consent_statement_version"], row["attempts"]) == (
        "PENDING", PHONE, SYN, 0)
    assert row["message"]["synthetic_test"] is True
    assert row["message"]["rule_name"] == "TEST ONLY: synthetic WhatsApp delivery check"
    t = register_row(cur, test_id)
    assert (t["state"], t["delivery_id"], t["enqueued_by"]) == ("ENQUEUED", delivery_id, sy["staff"])
    assert len(audit(cur, "ALERT_WHATSAPP_SYNTHETIC_TEST_ENQUEUED")) == 1
    with refused(cur, psycopg.errors.InvalidParameterValue, "the test is ENQUEUED"):
        enqueue(cur, test_id, sy["staff"])
    assert len(synthetic(cur)) == 1


# --- never a second send ---------------------------------------------------------------

def test_a_transient_provider_failure_is_never_retried(sy):
    cur = sy["cur"]
    _, delivery_id = armed(sy)
    ((claimed_id, phone, _, attempts),) = claim_now(cur)
    assert (claimed_id, phone, attempts) == (delivery_id, PHONE, 1)
    assert begin_now(cur, delivery_id)
    retry_at = datetime.now(timezone.utc) + timedelta(seconds=30)
    assert result_now(cur, delivery_id, "RETRY", code="HTTP_503", retry_at=retry_at) == "FAILED"
    (row,) = synthetic(cur)
    assert (row["status_reason"], row["last_error_code"], row["phone_e164"]) == ("RETRY_NOT_ALLOWED", "HTTP_503", None)
    assert claim_now(cur, at_offset="10 minutes") == []


def test_a_lapsed_lease_is_never_claimed_again_even_if_nothing_was_sent(sy):
    cur = sy["cur"]
    _, delivery_id = armed(sy)
    assert len(claim_now(cur, lease="1 minute")) == 1  # claimed, worker dies before begin_send
    assert claim_now(cur, worker="other-worker", at_offset="2 minutes") == []
    (row,) = synthetic(cur)
    assert (row["status"], row["status_reason"], row["phone_e164"]) == ("SUPPRESSED", "RETRY_NOT_ALLOWED", None)


def test_a_lapsed_in_flight_send_is_send_unconfirmed_and_a_late_acceptance_is_still_recorded(sy):
    cur = sy["cur"]
    _, delivery_id = armed(sy)
    claim_now(cur, lease="1 minute")
    assert begin_now(cur, delivery_id)
    assert claim_now(cur, worker="other-worker", at_offset="2 minutes") == []
    assert [(r["status"], r["status_reason"]) for r in synthetic(cur)] == [("FAILED", "SEND_UNCONFIRMED")]
    assert result_now(cur, delivery_id, "SUBMITTED", message_id="wamid.LATE") == "SUBMITTED"


def test_a_permanent_failure_and_the_allowlist_refusal_end_it(sy):
    cur = sy["cur"]
    _, delivery_id = armed(sy)
    claim_now(cur)
    assert result_now(cur, delivery_id, "FAILED", code="NOT_ALLOWLISTED") == "FAILED"
    assert [(r["status_reason"], r["phone_e164"]) for r in synthetic(cur)] == [("NOT_ALLOWLISTED", None)]
    assert claim_now(cur, at_offset="10 minutes") == []


# --- claim-time checks ---------------------------------------------------------------------

def _switch_off(cur, sy):
    sending(cur, False)


def _expire(cur, sy):
    expire_test(cur)


def _other_number(cur, sy):
    cur.execute(f"UPDATE {TABLE} SET phone_e164 = %s", (OTHER,))


def _too_old(cur, sy):
    cur.execute("UPDATE analytics.alert_whatsapp_deliveries SET created_at = clock_timestamp() - interval '61 minutes', "
                "next_attempt_at = clock_timestamp() - interval '61 minutes' WHERE synthetic_test_id IS NOT NULL")


def _settings(cur, sy):
    settings_on(cur, sy)


def _enrolment(cur, sy):
    enrol_ahu2(cur, sy)


@pytest.mark.parametrize("change,status,reason", [
    (_switch_off, "SUPPRESSED", "SENDING_DISABLED"),
    (_expire, "SUPPRESSED", "RECIPIENT_NOT_ELIGIBLE"),
    (_other_number, "SUPPRESSED", "RECIPIENT_NOT_ELIGIBLE"),
    (_too_old, "FAILED", "EXPIRED"),
    (_settings, "SUPPRESSED", "NOT_ISOLATED"),
    (_enrolment, "SUPPRESSED", "NOT_ISOLATED"),
])
def test_claim_suppresses_a_synthetic_delivery_that_no_longer_qualifies(sy, change, status, reason):
    cur = sy["cur"]
    armed(sy)
    change(cur, sy)
    assert claim_now(cur) == []
    assert [(r["status"], r["status_reason"], r["phone_e164"]) for r in synthetic(cur)] == [(status, reason, None)]


# --- refusals ---------------------------------------------------------------------------------

@pytest.mark.parametrize("kwargs,match", [
    ({"phone": "12025550160"}, "E.164"),
    ({"owned": False}, "WiseWatts-owned and Meta-verified"),
    ({"verified": False}, "WiseWatts-owned and Meta-verified"),
    ({"expires": "2 hours 1 minute"}, "at most 2 hours"),
    ({"expires": "-1 minute"}, "at most 2 hours"),
    ({"who": "  "}, None),
    ({"ref": ""}, None),
])
def test_invalid_authorisations_are_refused(sy, kwargs, match):
    with pytest.raises(psycopg.Error, match=match):
        authorise(sy["cur"], sy["staff"], **kwargs)


@pytest.mark.parametrize("who", ["admin", "operator", "viewer", "g_operator", "g_viewer", "automation", "inactive"])
def test_only_an_active_wisewatts_staff_administrator_may_authorise(sy, who):
    cur = sy["cur"]
    user = sy["u"].get(who, sy["staff"])
    if who == "automation":
        automation(cur, user, sy["site"], sy["org"])
    if who == "inactive":
        cur.execute("UPDATE admin.portal_users SET is_active = FALSE WHERE portal_user_id = %s", (user,))
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        authorise(cur, user)


def test_only_one_synthetic_test_can_be_open_and_closing_allows_the_next(sy):
    cur = sy["cur"]
    authorise(cur, sy["staff"])
    with refused(cur, psycopg.errors.UniqueViolation, "another synthetic test is open"):
        authorise(cur, sy["staff"], phone=OTHER)
    close(cur, sy["staff"])
    authorise(cur, sy["staff"], phone=OTHER)


def test_authorisation_is_refused_while_an_internal_enrolment_is_in_force(sy):
    cur = sy["cur"]
    enrol_ahu2(cur, sy)
    with pytest.raises(psycopg.errors.InvalidParameterValue, match="internal test enrolment"):
        authorise(cur, sy["staff"])


def _e_switch_off(cur, sy):
    sending(cur, False)


def _e_settings(cur, sy):
    settings_on(cur, sy)


def _e_recipient(cur, sy):
    customer_recipient(cur, sy, enabled=False)


def _e_enrolment(cur, sy):
    enrol_ahu2(cur, sy)


def _e_pending(cur, sy):
    pending_alert_delivery(cur, sy)


def _e_expired(cur, sy):
    expire_test(cur)


@pytest.mark.parametrize("change,match", [
    (_e_switch_off, "send switch is off"),
    (_e_settings, "a rule has WhatsApp switched on"),
    (_e_recipient, "WhatsApp recipients are configured"),
    (_e_enrolment, "a rule has WhatsApp switched on|internal test enrolment"),
    (_e_pending, "a delivery is pending"),
    (_e_expired, "the authorisation has expired"),
])
def test_enqueue_is_refused_unless_armed_isolated_and_in_time(sy, change, match):
    cur = sy["cur"]
    test_id = authorise(cur, sy["staff"])[0]
    sending(cur)
    change(cur, sy)
    with refused(cur, psycopg.errors.InvalidParameterValue, match):
        enqueue(cur, test_id, sy["staff"])
    assert synthetic(cur) == []
    assert register_row(cur, test_id)["state"] == "AUTHORISED"


def test_enqueue_needs_a_staff_administrator_too(sy):
    cur = sy["cur"]
    test_id = authorise(cur, sy["staff"])[0]
    sending(cur)
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        enqueue(cur, test_id, sy["u"]["admin"])


# --- close-out ----------------------------------------------------------------------------------

def test_close_before_the_claim_suppresses_the_delivery_and_clears_every_full_number(sy):
    cur = sy["cur"]
    test_id, delivery_id = armed(sy)
    assert close(cur, sy["staff"]) == (test_id, delivery_id, "SUPPRESSED")
    assert [(r["status_reason"], r["phone_e164"]) for r in synthetic(cur)] == [("SYNTHETIC_TEST_CLOSED", None)]
    t = register_row(cur, test_id)
    assert (t["state"], t["phone_e164"], t["phone_masked"], t["closed_reason"]) == ("CLOSED", None, "•••• 0160", "test over")
    assert claim_now(cur) == []
    ((_, _, _, prev, new_values, _, _),) = audit(cur, "ALERT_WHATSAPP_SYNTHETIC_TEST_CLOSED")
    assert "2025550160" not in str(prev) + str(new_values)


def test_close_leaves_a_send_in_flight_to_the_sender(sy):
    cur = sy["cur"]
    test_id, delivery_id = armed(sy)
    claim_now(cur)
    assert begin_now(cur, delivery_id)
    assert close(cur, sy["staff"])[2] == "PENDING"
    assert result_now(cur, delivery_id, "SUBMITTED", message_id="wamid.INFLIGHT") == "SUBMITTED"
    assert register_row(cur, test_id)["phone_e164"] is None


def test_close_without_an_open_test_is_refused_and_an_unqueued_test_closes(sy):
    cur = sy["cur"]
    with refused(cur, psycopg.errors.InvalidParameterValue, "no synthetic test is open"):
        close(cur, sy["staff"])
    test_id = authorise(cur, sy["staff"])[0]
    expire_test(cur)                                   # an expired test still closes
    assert close(cur, sy["staff"]) == (test_id, None, None)


# --- constraints hold for direct writes --------------------------------------------------------

@pytest.mark.parametrize("change,constraint", [
    ("expires_at = authorised_at + interval '3 hours'", "alert_whatsapp_synthetic_tests_expiry_chk"),
    ("authorised_by_role = 'Legal'", "alert_whatsapp_synthetic_tests_role_chk"),
    ("phone_e164 = NULL", "alert_whatsapp_synthetic_tests_closed_chk"),
    ("state = 'ENQUEUED'", "alert_whatsapp_synthetic_tests_enqueued_chk"),
    ("wisewatts_owned_attested = FALSE", "alert_whatsapp_synthetic_tests_attested_chk"),
])
def test_register_constraints_hold_for_direct_writes(sy, change, constraint):
    cur = sy["cur"]
    authorise(cur, sy["staff"])
    with pytest.raises(psycopg.errors.IntegrityError, match=constraint):
        cur.execute(f"UPDATE {TABLE} SET {change}")


def test_a_second_open_test_is_refused_by_the_index_too(sy):
    cur = sy["cur"]
    authorise(cur, sy["staff"])
    with pytest.raises(psycopg.errors.UniqueViolation, match="alert_whatsapp_synthetic_tests_one_open_uq"):
        cur.execute(f"INSERT INTO {TABLE} (phone_e164, phone_masked, authorised_by_name, authorised_by_role, "
                    "authorisation_reference, wisewatts_owned_attested, meta_verified_attested, recorded_by, expires_at) "
                    "SELECT %s, 'x', 'n', 'Product Owner', 'r', TRUE, TRUE, recorded_by, clock_timestamp() + interval '1 hour' "
                    f"FROM {TABLE}", (OTHER,))


@pytest.mark.parametrize("change,constraint", [
    # An alert delivery still needs all five alert columns.
    ("UPDATE analytics.alert_whatsapp_deliveries SET rule_id = NULL WHERE synthetic_test_id IS NULL",
     "alert_whatsapp_deliveries_kind_chk"),
    ("UPDATE analytics.alert_whatsapp_deliveries SET site_id = NULL WHERE synthetic_test_id IS NULL",
     "alert_whatsapp_deliveries_kind_chk"),
    # A synthetic delivery may carry none of them.
    ("UPDATE analytics.alert_whatsapp_deliveries SET organization_id = '00000000-0000-0000-0000-000000000001' "
     "WHERE synthetic_test_id IS NOT NULL", "alert_whatsapp_deliveries_kind_chk"),
    # Only a synthetic delivery may use the synthetic wording, and only that.
    ("UPDATE analytics.alert_whatsapp_deliveries SET consent_statement_version = 'WA-INTERNAL-SYNTHETIC-1' "
     "WHERE synthetic_test_id IS NULL", "alert_whatsapp_deliveries_synthetic_version_chk"),
    ("UPDATE analytics.alert_whatsapp_deliveries SET consent_statement_version = 'WA-OPTIN-1' "
     "WHERE synthetic_test_id IS NOT NULL", "alert_whatsapp_deliveries_synthetic_version_chk"),
])
def test_outbox_kind_constraints_hold_for_direct_writes(sy, change, constraint):
    cur = sy["cur"]
    pending_alert_delivery(cur, sy)
    cur.execute("UPDATE analytics.alert_whatsapp_deliveries SET status = 'FAILED', phone_e164 = NULL, next_attempt_at = NULL")
    armed(sy)
    with pytest.raises(psycopg.errors.IntegrityError, match=constraint):
        cur.execute(change)


def test_one_delivery_per_test_even_for_a_direct_insert(sy):
    cur = sy["cur"]
    test_id, _ = armed(sy)
    with pytest.raises(psycopg.errors.UniqueViolation, match="alert_whatsapp_deliveries_synthetic_uq"):
        cur.execute(
            "INSERT INTO analytics.alert_whatsapp_deliveries (synthetic_test_id, phone_e164, phone_masked, "
            "consent_statement_version, message, status, status_reason, created_at, updated_at) "
            "VALUES (%s, NULL, 'x', %s, '{}', 'SUPPRESSED', 'TEST', clock_timestamp(), clock_timestamp())", (test_id, SYN))


# --- the wording ---------------------------------------------------------------------------------

def test_the_synthetic_wording_is_retired_pending_never_current_and_unusable_by_customers(sy):
    cur = sy["cur"]
    cur.execute("SELECT retired_at IS NOT NULL, legal_review_status, legal_reviewed_by_name, legal_reviewed_at "
                "FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (SYN,))
    assert cur.fetchone() == (True, "PENDING", None, None)
    cur.execute("SELECT analytics.alert_whatsapp_current_statement_version()")
    assert cur.fetchone() == ("WA-OPTIN-1",)
    cur.execute("SELECT legal_review_status FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-OPTIN-1'")
    assert cur.fetchone() == ("PENDING",)
    assert save(cur, sy["u"]["admin"], sy["rule2"], True, [new(OTHER)], 0, version=SYN)[0] in (
        "whatsapp_consent_legal_review_pending", "whatsapp_consent_statement_changed")


# --- alert delivery is unchanged -----------------------------------------------------------------

def _without_the_335_claim_branch(body: str) -> str:
    return body.replace(
        "            -- 335: a synthetic test delivery has its own checks (it has no alert, rule or recipient).\n"
        "            WHEN v.synthetic_test_id IS NOT NULL THEN analytics.alert_whatsapp_synthetic_claim_reason(\n"
        "                v.synthetic_test_id, v.phone_e164, v.attempts, v.created_at, v_enabled, p_now)\n", "")


def _without_the_335_retry_rule(body: str) -> str:
    body = body.replace(
        "    ELSIF p_outcome = 'RETRY' AND v.attempts < c_max_attempts AND p_retry_at <= v.created_at + c_window\n"
        "          -- 335: a synthetic test delivery is never retried.\n"
        "          AND v.synthetic_test_id IS NULL THEN\n",
        "    ELSIF p_outcome = 'RETRY' AND v.attempts < c_max_attempts AND p_retry_at <= v.created_at + c_window THEN\n")
    return body.replace(
        "            status_reason = CASE WHEN p_outcome = 'RETRY' AND v.synthetic_test_id IS NOT NULL THEN 'RETRY_NOT_ALLOWED'  -- 335\n"
        "                                 WHEN p_outcome = 'RETRY' THEN 'RETRIES_EXHAUSTED'\n",
        "            status_reason = CASE WHEN p_outcome = 'RETRY' THEN 'RETRIES_EXHAUSTED'\n")


def test_335_changes_only_the_synthetic_branch_of_the_334_claim():
    sig = "CREATE OR REPLACE FUNCTION analytics.claim_whatsapp_deliveries("
    new_body = function_body(MIGRATION, sig)
    assert new_body != function_body(MIGRATION_334, sig)
    assert _without_the_335_claim_branch(new_body) == function_body(MIGRATION_334, sig)


def test_335_changes_only_the_synthetic_retry_rule_of_the_333_send_result():
    sig = "CREATE OR REPLACE FUNCTION analytics.record_whatsapp_send_result("
    new_body = function_body(MIGRATION, sig)
    assert new_body != function_body(MIGRATION_333, sig)
    assert _without_the_335_retry_rule(new_body) == function_body(MIGRATION_333, sig)


def test_an_alert_delivery_still_queues_claims_and_retries_exactly_as_before(wa):
    """Legal approval of WA-OPTIN-1 here is test-only (the wa fixture)."""
    cur = wa["cur"]
    assert save(cur, wa["u"]["admin"], wa["rule"], True, [new(OTHER)], 0)[0] == "ok"
    sending(cur)
    run(cur, feeder(wa), range(0, 6), 70)
    (row,) = deliveries(cur, wa["rule"])
    assert (row["status"], row["synthetic_test_id"], row["consent_statement_version"]) == ("PENDING", None, "WA-OPTIN-1")
    at = T0 + timedelta(minutes=5, seconds=10)
    ((delivery_id, phone, _, attempts),) = claim(cur, at)
    assert (phone, attempts) == (OTHER, 1)
    assert result(cur, delivery_id, "RETRY", at, code="HTTP_503", retry_at=at + timedelta(seconds=30)) == "PENDING"


# --- grants -----------------------------------------------------------------------------------------

@pytest.mark.parametrize("sig", OPERATOR_FUNCS)
@pytest.mark.parametrize("role", ["public", "ems_app", "ems_customer_api", "grafana_reader", "ems_readonly"])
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


@pytest.mark.parametrize("role", ["public", "ems_app", "ems_customer_api", "grafana_reader", "ems_readonly"])
def test_no_application_role_reads_the_register(role):
    with psycopg.connect(CONNINFO) as c:
        if not c.execute("SELECT 1 FROM pg_roles WHERE rolname = %s OR %s = 'public'", (role, role)).fetchone():
            pytest.skip(f"{role} not present")
        assert c.execute("SELECT has_table_privilege(%s, %s, 'SELECT')", (role, TABLE)).fetchone() == (False,)


def test_the_sender_keeps_its_functions_and_the_customer_api_cannot_claim():
    with psycopg.connect(CONNINFO) as c:
        for sig in (CLAIM, RESULT):
            assert c.execute("SELECT has_function_privilege('ems_app', %s, 'EXECUTE')", (sig,)).fetchone() == (True,)
        if c.execute("SELECT 1 FROM pg_roles WHERE rolname = 'ems_customer_api'").fetchone():
            assert c.execute("SELECT has_function_privilege('ems_customer_api', %s, 'EXECUTE')", (CLAIM,)).fetchone() == (False,)


def test_sending_is_off_and_no_synthetic_test_exists_after_the_migration():
    with psycopg.connect(CONNINFO) as c:
        assert c.execute("SELECT sending_enabled FROM analytics.alert_whatsapp_delivery_control").fetchall() == [(False,)]
        assert c.execute(f"SELECT count(*) FROM {TABLE}").fetchone() == (0,)
        assert c.execute("SELECT count(*) FROM admin.schema_migrations WHERE migration_id = '335_alert_whatsapp_synthetic_test'"
                         ).fetchone() == (1,)


# --- migration re-apply and rollback ---------------------------------------------------------------

def test_migration_reapplies_idempotently_and_keeps_an_open_test(sy):
    cur = sy["cur"]
    test_id, delivery_id = armed(sy)
    sending(cur, False)                                # the postcondition requires sending off
    cur.execute(MIGRATION.read_text(encoding="utf-8"))
    cur.execute(MIGRATION.read_text(encoding="utf-8"))
    assert register_row(cur, test_id)["state"] == "ENQUEUED"
    assert [r["delivery_id"] for r in synthetic(cur)] == [delivery_id]
    cur.execute("SELECT count(*) FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (SYN,))
    assert cur.fetchone() == (1,)


def test_rollback_order_and_rollback_restore_the_334_and_333_functions(sy):
    cur = sy["cur"]
    pending_alert_delivery(cur, sy)                    # an alert delivery record that must survive
    cur.execute("UPDATE analytics.alert_whatsapp_deliveries SET status = 'FAILED', phone_e164 = NULL, next_attempt_at = NULL")
    armed(sy)
    sending(cur, False)

    cur.execute("SAVEPOINT order_check")
    with pytest.raises(psycopg.errors.RaiseException, match="migration 335 is applied"):
        cur.execute(_sql_without_transaction_control(ROLLBACK_334))
    cur.execute("ROLLBACK TO SAVEPOINT order_check")

    notices: list[str] = []
    cur.connection.add_notice_handler(lambda n: notices.append(n.message_primary))
    cur.execute(_sql_without_transaction_control(ROLLBACK_335))
    assert any("1 synthetic test(s) (1 open), 1 synthetic delivery record(s)" in n for n in notices), notices

    for sig, source in ((CLAIM, MIGRATION_334), (RESULT, MIGRATION_333)):
        cur.execute("SELECT prosrc FROM pg_proc WHERE oid = %s::regprocedure", (sig,))
        name = sig[:sig.index("(") + 1]
        assert cur.fetchone()[0] == function_body(source, f"CREATE OR REPLACE FUNCTION {name}")
        cur.execute("SELECT has_function_privilege('ems_app', %s, 'EXECUTE')", (sig,))
        assert cur.fetchone() == (True,)
    cur.execute("SELECT to_regclass(%s)", (TABLE,))
    assert cur.fetchone() == (None,)
    for sig in OPERATOR_FUNCS:
        cur.execute("SELECT to_regprocedure(%s)", (sig,))
        assert cur.fetchone() == (None,)
    cur.execute("SELECT column_name, is_nullable FROM information_schema.columns WHERE table_schema = 'analytics' "
                "AND table_name = 'alert_whatsapp_deliveries' AND column_name IN "
                "('alert_id', 'rule_id', 'recipient_id', 'organization_id', 'site_id', 'synthetic_test_id') ORDER BY 1")
    assert cur.fetchall() == [("alert_id", "NO"), ("organization_id", "NO"), ("recipient_id", "NO"),
                              ("rule_id", "NO"), ("site_id", "NO")]
    cur.execute("SELECT count(*), count(*) FILTER (WHERE consent_statement_version = 'WA-OPTIN-1') "
                "FROM analytics.alert_whatsapp_deliveries")
    assert cur.fetchone() == (1, 1)                    # the alert delivery record is kept
    cur.execute("SELECT count(*) FROM analytics.alert_whatsapp_consent_statements WHERE version = %s", (SYN,))
    assert cur.fetchone() == (0,)
    cur.execute("SELECT count(*) FROM admin.schema_migrations WHERE migration_id = '335_alert_whatsapp_synthetic_test'")
    assert cur.fetchone() == (0,)
    assert len(audit(cur, "ALERT_WHATSAPP_SYNTHETIC_TEST_ENQUEUED")) == 1   # audit trail kept
    cur.execute("SELECT legal_review_status FROM analytics.alert_whatsapp_consent_statements WHERE version = 'WA-OPTIN-1'")
    assert cur.fetchone() == ("PENDING",)
    cur.execute(MIGRATION.read_text(encoding="utf-8"))  # and 335 re-applies after its rollback
