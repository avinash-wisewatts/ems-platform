"""EMS_WHATSAPP_ENABLED gates WhatsApp (routes, webhook, rule summaries).

WhatsApp's database objects (migrations 331-335) are staging-only
(postgres/migration_environment_scope.csv). Where they are absent the flag is
never set, so with the default (off) neither API process may expose a WhatsApp
route and the alert rules API must never call a WhatsApp function: before this
gate, listing or saving a rule as an ADMIN failed with 500 there (and a create
failed after it had committed). Routes are mounted at import, so each mounting
case imports the app in a fresh interpreter.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

from src.config import get_settings
from tests.test_alerts_api_routes import JSON, RULE_BODY, RULE_ID, SITE_ID, _login, data  # noqa: F401  (fixture)

APP_DIR = Path(__file__).resolve().parents[1]

PROBE = (
    "import json, importlib, sys; m = importlib.import_module(sys.argv[1]); "
    "p = [getattr(r, 'path', '') for r in m.app.routes]; "
    "print(json.dumps({'whatsapp': sorted({x for x in p if 'whatsapp' in x}), "
    "'alerts': sorted({x for x in p if 'alert' in x and 'whatsapp' not in x})}))"
)
RULE_ROUTES = ["/api/v1/alert-rules/{rule_id}/whatsapp", "/api/v1/alert-rules/{rule_id}/whatsapp/deliveries"]
WEBHOOK = "/api/v1/webhooks/whatsapp"


def _probe(module: str, value: str | None) -> dict:
    env = {k: v for k, v in os.environ.items() if k != "EMS_WHATSAPP_ENABLED"}
    if value is not None:
        env["EMS_WHATSAPP_ENABLED"] = value
    env["PYTHONPATH"] = str(APP_DIR)
    result = subprocess.run([sys.executable, "-c", PROBE, module], cwd=APP_DIR, env=env, capture_output=True,
                            text=True, timeout=120)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout.strip().splitlines()[-1])


@pytest.mark.parametrize("module", ["src.main", "src.customer_main"])
@pytest.mark.parametrize("value", [None, "false", "0"])
def test_off_exposes_no_whatsapp_route_and_keeps_every_alert_route(module, value) -> None:
    off = _probe(module, value)
    assert off["whatsapp"] == []
    assert off["alerts"] == _probe(module, "true")["alerts"]
    assert "/api/v1/sites/{site_id}/alert-rules" in off["alerts"]


def test_on_mounts_the_rule_routes_in_both_apps_and_the_webhook_on_the_customer_api_only() -> None:
    assert _probe("src.main", "true")["whatsapp"] == RULE_ROUTES
    assert _probe("src.customer_main", "true")["whatsapp"] == [*RULE_ROUTES, WEBHOOK]


@pytest.mark.parametrize("method,path,body,status", [
    ("GET", f"/api/v1/sites/{SITE_ID}/alert-rules", None, 200),
    ("POST", f"/api/v1/sites/{SITE_ID}/alert-rules", RULE_BODY, 201),
    ("GET", f"/api/v1/alert-rules/{RULE_ID}", None, 200),
    ("PATCH", f"/api/v1/alert-rules/{RULE_ID}", {**RULE_BODY, "version": 1}, 200),
    ("POST", f"/api/v1/alert-rules/{RULE_ID}/enable", None, 200),
    ("POST", f"/api/v1/alert-rules/{RULE_ID}/disable", None, 200),
    ("DELETE", f"/api/v1/alert-rules/{RULE_ID}", None, 204),
])
def test_off_alert_rules_work_for_an_admin_without_any_whatsapp_call(
    portal_client, monkeypatch, data, method, path, body, status  # noqa: F811
) -> None:
    _login(portal_client, monkeypatch, "ADMIN", "GLOBAL")
    monkeypatch.setattr(get_settings(), "whatsapp_enabled", False)

    async def absent(*_args, **_kwargs):
        raise AssertionError("a WhatsApp database function was called with WhatsApp off")

    monkeypatch.setattr("src.alert_whatsapp_service._execute", absent)
    monkeypatch.setattr("src.routers.alerts_api.fetch_summaries", absent)
    response = portal_client.request(method, path, json=body, headers=JSON if body is not None else None)
    assert response.status_code == status, response.text
    if status != 204:
        rules = response.json().get("rules") or [response.json()]
        assert all(rule["whatsapp"] is None for rule in rules)


def test_on_a_whatsapp_database_failure_is_not_swallowed(portal_client, monkeypatch, data) -> None:  # noqa: F811
    _login(portal_client, monkeypatch, "ADMIN", "GLOBAL")
    monkeypatch.setattr(get_settings(), "whatsapp_enabled", True)

    async def broken(*_args):
        raise RuntimeError("WhatsApp configuration database call failed.")

    monkeypatch.setattr("src.routers.alerts_api.fetch_summaries", broken)
    with pytest.raises(RuntimeError):
        portal_client.get(f"/api/v1/sites/{SITE_ID}/alert-rules")
