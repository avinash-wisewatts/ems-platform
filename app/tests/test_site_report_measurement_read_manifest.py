"""Migration 336 (Create report measurement read): registered once, after 328-330, in
every environment, and its function text is migration 312's, verbatim."""

from __future__ import annotations

import csv
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MIGRATIONS = REPO / "postgres" / "migrations"
M336 = MIGRATIONS / "336_site_report_measurement_read.sql"


def _function(path: Path) -> str:
    text = path.read_text(encoding="utf-8")
    start = text.index("CREATE OR REPLACE FUNCTION analytics.get_portal_asset_measurements_1m")
    return text[start:text.index("$function$;", start)]


def test_the_function_is_the_migration_312_definition_verbatim() -> None:
    assert _function(M336) == _function(MIGRATIONS / "312_report_export_asset_selection_1m.sql")


def test_it_creates_nothing_of_the_unapproved_export() -> None:
    sql = M336.read_text(encoding="utf-8")
    body = "\n".join(line for line in sql.splitlines() if not line.startswith("--"))
    assert "report_export" not in body and "CREATE TABLE" not in body.upper()
    assert b"\r\n" not in M336.read_bytes()


def test_manifest_and_scope() -> None:
    rows = list(csv.DictReader((REPO / "postgres" / "restructure_manifest.csv").read_text(encoding="utf-8").splitlines()))
    files = [r["source_file"] for r in rows if r["target_category"] == "migration"]
    assert files.count(M336.name) == 1
    # After everything it depends on (the reports schema, 328-330).
    assert files.index(M336.name) > files.index("330_site_report_retrospective_baseline_and_portal_generation.sql")
    scope = (REPO / "postgres" / "migration_environment_scope.csv").read_text(encoding="utf-8")
    assert "336_" not in scope   # every environment
