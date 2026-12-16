"""Keep credentials in URLs out of the server's own request log.

uvicorn writes every request's full query string to its access log, and some
callers must put a credential there: Meta's webhook subscription check sends
``hub.verify_token`` as a query parameter. The filter replaces only the
VALUES of credential-like parameters; the client, method, path, other
parameters and status code stay in the log.
"""

from __future__ import annotations

import logging
import re
from urllib.parse import unquote_plus

REDACTED = "[REDACTED]"
# uvicorn.error also logs WebSocket request paths.
REQUEST_LOGGERS = ("uvicorn.access", "uvicorn.error")

_SENSITIVE_NAME = re.compile(r"token|secret|passw|signature|credential|authorization|api[-_]?key", re.IGNORECASE)


def redact_query(target: str) -> str:
    """"/path?hub.verify_token=abc&x=1" -> "/path?hub.verify_token=[REDACTED]&x=1"."""
    path, mark, query = target.partition("?")
    if not mark:
        return target
    parts = []
    for part in query.split("&"):
        name, equals, _ = part.partition("=")
        # Names are matched decoded, as the application will read them.
        parts.append(f"{name}={REDACTED}" if equals and _SENSITIVE_NAME.search(unquote_plus(name)) else part)
    return f"{path}?{'&'.join(parts)}"


class RedactCredentialsFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.args, tuple):
            record.args = tuple(redact_query(a) if isinstance(a, str) and "?" in a else a for a in record.args)
        return True


def install_request_log_redaction() -> None:
    """Idempotent. Runs when the application module is imported, which is
    after uvicorn has configured its loggers and before it serves a request."""
    for name in REQUEST_LOGGERS:
        target = logging.getLogger(name)
        if not any(isinstance(f, RedactCredentialsFilter) for f in target.filters):
            target.addFilter(RedactCredentialsFilter())
