"""Migration 337 -- ems_report_worker, the report worker's least-privilege
role (ADR-025 A92), against the disposable ems_test database.

The functions the worker calls are read from its code, so a new call without
a grant fails here, and so does a grant nothing uses.
"""

from __future__ import annotations

import ast
import os
import re
from pathlib import Path
from types import SimpleNamespace

import psycopg
import pytest
from psycopg import errors

from src.report_worker_main import RESTRICTED_ROLE, idle_reason

CONNINFO = (
    f"host={os.environ['EMS_APP_DB_HOST']} "
    f"port={os.environ['EMS_APP_DB_PORT']} "
    f"dbname={os.environ['EMS_APP_DB_NAME']} "
    f"user={os.environ['EMS_APP_DB_USER']} "
    f"password={os.environ['EMS_APP_DB_PASSWORD']}"
)
ROLE = "ems_report_worker"
ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "app" / "src"


def _functions_by_def(path: Path) -> dict[str, set[str]]:
    """Python function -> the database functions its SQL calls."""
    text = path.read_text(encoding="utf-8")
    return {
        node.name: set(re.findall(r"\b((?:analytics|admin|metadata|telemetry)\.[a-z0-9_]+)\(",
                                  ast.get_source_segment(text, node) or ""))
        for node in ast.walk(ast.parse(text)) if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
    }


def _called_by_the_worker() -> set[str]:
    worker = (SRC / "site_report_worker.py").read_text(encoding="utf-8")
    loader = (SRC / "report_engine" / "ems_loader.py").read_text(encoding="utf-8")
    service = _functions_by_def(SRC / "site_report_service.py")
    reads = _functions_by_def(SRC / "analytics_trends_service.py") | {
        k: v for k, v in _functions_by_def(SRC / "report_export_service.py").items() if k == "fetch_asset_measurements_1m"}
    found: set[str] = set()
    for name in set(re.findall(r"\bsvc\.([a-z_]+)\(", worker)):
        found |= service[name]
    for name in set(re.findall(r"\b(fetch_[a-z0-9_]+)\(", worker + loader)):
        found |= reads[name]
    return found


@pytest.fixture
def db():
    with psycopg.connect(CONNINFO) as connection:
        try:
            yield connection
        finally:
            connection.rollback()


def _granted(db) -> set[str]:
    return {r[0] for r in db.execute(
        """SELECT DISTINCT n.nspname || '.' || p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           CROSS JOIN LATERAL aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
           WHERE r.rolname = %s AND a.privilege_type = 'EXECUTE'""", (ROLE,))}


def test_the_role_can_run_exactly_what_the_worker_calls(db):
    called = _called_by_the_worker()
    assert len(called) == 15
    assert _granted(db) == called


def test_the_role_is_unprivileged_and_cannot_log_in_until_enabled(db):
    row = db.execute(
        "SELECT rolcanlogin, rolsuper, rolcreatedb, rolcreaterole, rolreplication, rolbypassrls, rolinherit,"
        " (SELECT count(*) FROM pg_auth_members m WHERE m.member = r.oid) FROM pg_roles r WHERE rolname = %s", (ROLE,)).fetchone()
    assert row == (False, False, False, False, False, False, False, 0)


def test_the_role_has_no_table_view_or_sequence_privilege(db):
    assert db.execute(
        """SELECT c.oid::regclass::text FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname IN ('admin','analytics','config','metadata','telemetry') AND c.relkind IN ('r','p','v','m','f')
             AND has_table_privilege(%s, c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE')""", (ROLE,)).fetchall() == []
    assert db.execute("SELECT has_schema_privilege(%(r)s,'admin','USAGE'), has_schema_privilege(%(r)s,'telemetry','USAGE'),"
                      " has_schema_privilege(%(r)s,'analytics','CREATE')", {"r": ROLE}).fetchone() == (False, False, False)


@pytest.mark.parametrize("statement", [
    "SELECT * FROM analytics.site_report_files",
    "SELECT * FROM analytics.site_reports",
    "SELECT analytics.delete_site_report(1, gen_random_uuid())",
    "SELECT * FROM analytics.enrol_site_report_profile(1, gen_random_uuid())",
    "SELECT * FROM analytics.list_portal_alert_rules(1, gen_random_uuid())",
    "SELECT * FROM admin.portal_users",
])
def test_everything_else_is_refused(db, statement):
    db.execute(f"SET LOCAL ROLE {ROLE}")
    with pytest.raises(errors.InsufficientPrivilege):
        db.execute(statement)


def test_the_queue_works_through_the_role(db):
    db.execute(f"SET LOCAL ROLE {ROLE}")
    db.execute("SELECT analytics.schedule_due_site_reports(now())")
    db.execute("SELECT * FROM analytics.purge_site_reports(now())")
    db.execute("SELECT * FROM analytics.claim_site_report_attempt('role-test', interval '1 minute')")
    db.execute("SELECT * FROM analytics.get_analytics_point_resolution_floors(now())")


def test_the_rollback_removes_the_role(db):
    sql = (ROOT / "postgres/maintenance/337_report_worker_role_rollback.sql").read_text(encoding="utf-8")
    body = re.sub(r"(?m)^(BEGIN|COMMIT);$", "", sql)
    # Same statements, in a transaction the fixture rolls back.
    db.execute(body)
    assert db.execute("SELECT count(*) FROM pg_roles WHERE rolname = %s", (ROLE,)).fetchone() == (0,)


@pytest.mark.parametrize("create, export, user, idle", [
    (False, False, RESTRICTED_ROLE, "Create report is off"),
    (True, False, "ems_app", RESTRICTED_ROLE),       # production-style: refuses the broad login
    (True, False, RESTRICTED_ROLE, None),
    (True, True, "ems_app", None),                   # staging (A91)
])
def test_without_the_export_the_worker_runs_only_as_the_restricted_role(create, export, user, idle):
    reason = idle_reason(SimpleNamespace(create_report_enabled=create, reports_enabled=export, db_user=user))
    assert reason is None if idle is None else idle in reason
