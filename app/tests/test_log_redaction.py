"""Credentials in a query string never reach the request log. The end-to-end
tests run the customer API under a real uvicorn process and read everything
it writes: the access log is uvicorn's, so an in-process client proves
nothing about it. Fictional credentials only."""

from __future__ import annotations

import logging
import os
import socket
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import quote

import httpx
import pytest

from src.log_redaction import (
    REDACTED,
    REQUEST_LOGGERS,
    RedactCredentialsFilter,
    install_request_log_redaction,
    redact_query,
)

APP_DIR = Path(__file__).resolve().parents[1]
WEBHOOK = "/api/v1/webhooks/whatsapp"
VERIFY = "fictional-verify-token-5f1c9a"
WRONG = "fictional-wrong-token-77aa01"
SECRET = "fictional-app-secret-0b2d4e"
BODY_MARK = "fictional-body-credential-9e1"


@pytest.mark.parametrize("target, expected", [
    ("/p?hub.mode=subscribe&hub.verify_token=abc&hub.challenge=42", f"/p?hub.mode=subscribe&hub.verify_token={REDACTED}&hub.challenge=42"),
    # What Meta really sends: the token twice, under both spellings.
    ("/p?hub.verify_token=abc&hub_mode=subscribe&hub_verify_token=abc", f"/p?hub.verify_token={REDACTED}&hub_mode=subscribe&hub_verify_token={REDACTED}"),
    ("/p?HUB.VERIFY_TOKEN=abc", f"/p?HUB.VERIFY_TOKEN={REDACTED}"),
    ("/p?hub%2Everify%5Ftoken=abc", f"/p?hub%2Everify%5Ftoken={REDACTED}"),
    ("/p?%74oken=abc", f"/p?%74oken={REDACTED}"),
    ("/p?token=a=b?c", f"/p?token={REDACTED}"),
    ("/p?token=one&token=two", f"/p?token={REDACTED}&token={REDACTED}"),
    ("/p?api_key=abc&password=x&client_secret=y", f"/p?api_key={REDACTED}&password={REDACTED}&client_secret={REDACTED}"),
    ("/alerts?state=ACTIVE&limit=50", "/alerts?state=ACTIVE&limit=50"),
    ("/p?token", "/p?token"),
    ("/p", "/p"),
])
def test_only_credential_values_are_replaced(target, expected):
    assert redact_query(target) == expected


def test_install_is_idempotent():
    install_request_log_redaction()
    install_request_log_redaction()
    for name in REQUEST_LOGGERS:
        assert sum(isinstance(f, RedactCredentialsFilter) for f in logging.getLogger(name).filters) == 1


def _serve(tmp_path, *uvicorn_args):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    env = {
        **os.environ,
        "EMS_WHATSAPP_ENABLED": "true",
        "EMS_WHATSAPP_WEBHOOK_VERIFY_TOKEN": VERIFY,
        "EMS_WHATSAPP_APP_SECRET": SECRET,
        "PYTHONUNBUFFERED": "1",
    }
    log = tmp_path / "server.log"
    handle = log.open("wb")
    # --lifespan off: the webhook check needs no database.
    process = subprocess.Popen(
        [sys.executable, "-m", "uvicorn", "src.customer_main:app", "--host", "127.0.0.1", "--port", str(port),
         "--lifespan", "off", *uvicorn_args],
        cwd=APP_DIR, env=env, stdout=handle, stderr=subprocess.STDOUT)
    return process, handle, log, f"http://127.0.0.1:{port}"


@pytest.mark.parametrize("uvicorn_args", [(), ("--log-level", "debug")], ids=["default", "debug"])
def test_the_running_server_never_logs_the_verify_token(tmp_path, uvicorn_args):
    process, handle, log, base = _serve(tmp_path, *uvicorn_args)
    try:
        with httpx.Client(base_url=base, timeout=10) as client:
            for _ in range(150):
                try:
                    client.get(WEBHOOK)
                    break
                except httpx.TransportError:
                    assert process.poll() is None, log.read_text(errors="replace")
                    time.sleep(0.2)
            check = {"hub.mode": "subscribe", "hub.challenge": "424242"}
            accepted = client.get(WEBHOOK, params={**check, "hub.verify_token": VERIFY, "hub_verify_token": VERIFY})
            assert (accepted.status_code, accepted.text) == (200, "424242")
            assert client.get(WEBHOOK, params={**check, "hub.verify_token": WRONG}).status_code == 403
            # Not ASCII: refused like any other wrong token, not a 500 with a traceback.
            assert client.get(WEBHOOK, params={**check, "hub.verify_token": f"é{WRONG}"}).status_code == 403
            assert client.get(f"{WEBHOOK}/unknown", params={"hub.verify_token": VERIFY}).status_code in (401, 404)
            # A credential in a header or a body is not logged either.
            refused = client.post(WEBHOOK, content=f'{{"t": "{BODY_MARK}"}}',
                                  headers={"X-Hub-Signature-256": f"sha256={BODY_MARK}"})
            assert refused.status_code == 401
            assert client.post(WEBHOOK, content=b"{}", headers={"X-Hub-Signature-256": b"sha256=\xe9"}).status_code == 401
    finally:
        process.terminate()
        process.wait(timeout=20)
        handle.close()

    written = log.read_text(encoding="utf-8", errors="replace")
    for value in (VERIFY, WRONG, SECRET, BODY_MARK):
        assert value not in written and quote(value) not in written
    assert "Traceback" not in written
    # The rest of the diagnostics is still there.
    assert f"hub.verify_token={REDACTED}" in written
    assert "hub.challenge=424242" in written
    assert f'GET {WEBHOOK}?hub.mode=subscribe' in written and '" 200' in written and '" 403' in written
    assert "WhatsApp webhook: signature check failed" in written


def test_the_edge_proxy_redacts_the_verify_token_in_its_error_log():
    """Caddy logs the whole request URI when an upstream is unreachable."""
    caddyfile = (APP_DIR.parent / "edge" / "Caddyfile").read_text(encoding="utf-8")
    global_options = caddyfile.split("\n(security_headers)")[0]
    assert "request>uri query {" in global_options
    assert "replace hub.verify_token REDACTED" in global_options
    assert "replace hub_verify_token REDACTED" in global_options
