"""scripts/release/check_pending_migrations.sh: the release precheck that
refuses a deploy unless the target runner would apply exactly the declared
migrations and nothing scoped away from the environment.

Pure file inputs: no database. The real repository manifest and scope file are
used where it matters (309 / 310 / 312 / 313 / 314 staging-only; 311 and 315-326 the next
production migrations after 308 -- 320-327 are the ADR-024 Alerts release, 320
explicitly scoped staging|production|test).
"""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "release" / "check_pending_migrations.sh"
MANIFEST = REPO / "postgres" / "restructure_manifest.csv"
SCOPE = REPO / "postgres" / "migration_environment_scope.csv"


def _ids_through(last: str) -> list[str]:
    ids = []
    for line in MANIFEST.read_text(encoding="utf-8").splitlines()[1:]:
        source_file, category = line.split(",")[:2]
        if category == "migration":
            ids.append(source_file[: -len(".sql")])
            if source_file.startswith(last):
                break
    return ids


def _run(tmp_path, *, environment="production", manifest=MANIFEST, scope=SCOPE, scope_aware="yes",
         deny=SCOPE, ledger_ids=(), expected="311,315,316,317,318,319,320,321,322,323,324,325,326,327,328,329,330,336,337"):
    ledger = tmp_path / "ledger.txt"
    ledger.write_text("\n".join(ledger_ids) + "\n", encoding="utf-8")
    result = subprocess.run(
        ["bash", str(SCRIPT), "--environment", environment, "--manifest", str(manifest),
         "--scope", str(scope), "--scope-aware", scope_aware, "--deny-scope", str(deny),
         "--ledger", str(ledger), "--expected", expected],
        capture_output=True, text=True, timeout=60,
    )
    return result.returncode, result.stdout + result.stderr


PRODUCTION_LEDGER = _ids_through("308_")          # production today: head 308


def test_production_from_308_applies_exactly_311_315_to_330_336_and_337(tmp_path):
    # 320-327 (ADR-024 Alerts; 327 = D-1/D-2 refinements) are production-applicable:
    # the next production release must declare them; 320 deletes the legacy
    # Energy Attention alerts.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER)
    assert code == 0, out
    assert ("Would apply (19): 311_recovery_lookup_event_time_bound 315_portal_user_management_hardening"
            " 316_portal_user_functions_revoke_ems_readonly 317_ems_readonly_admin_least_privilege"
            " 318_ems_readonly_write_routines_revoke 319_portal_user_audit_history_read"
            " 320_alert_legacy_retirement 321_alert_rules_schema 322_audit_actor_type 323_alert_rule_write_functions 324_alert_read_functions 325_alert_rule_evaluator 326_alert_customer_api_grants 327_alert_timing_grace_rule_wide_history"
            " 328_site_report_settings 329_site_reports 330_site_report_retrospective_baseline_and_portal_generation"
            " 336_site_report_measurement_read 337_report_worker_role") in out


def test_production_at_319_applies_exactly_alerts_and_create_report_without_whatsapp(tmp_path):
    # Production's ledger since 2026-11-07 (release 8abd023): 311 and 315-319
    # applied, nothing staging-only.
    scoped_away = {l.split(",")[0] for l in SCOPE.read_text(encoding="utf-8").splitlines()[1:]
                   if l and "production" not in l.split(",")[1].split("|")}
    ledger = [i for i in _ids_through("319_") if i not in scoped_away]
    code, out = _run(tmp_path, ledger_ids=ledger, expected="320,321,322,323,324,325,326,327,328,329,330,336,337")
    assert code == 0, out
    assert "Would apply (13):" in out
    for whatsapp in ("331_", "332_", "333_", "334_", "335_"):
        code, refused = _run(tmp_path, ledger_ids=ledger,
                             expected=f"320,321,322,323,324,325,326,327,328,329,330,{whatsapp[:3]},336,337")
        assert code == 1 and f"declared '{whatsapp[:3]}' matches 0 pending" in refused


def test_production_release_must_declare_315(tmp_path):
    # 315 is production-scoped (cross-tenant user-management fix): a release
    # that declares only 311 is refused because 315 would also apply.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311")
    assert code == 1, out
    assert "315_portal_user_management_hardening" in out


def test_production_release_must_declare_316(tmp_path):
    # 316 (ems_readonly loses EXECUTE on the portal-user functions) is
    # production-scoped: declaring only 311 and 315 is refused.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311,315,317,318,319")
    assert code == 1, out
    assert "316_portal_user_functions_revoke_ems_readonly would be applied but was not declared" in out


def test_production_release_must_declare_317(tmp_path):
    # 317 (ems_readonly least privilege on admin) is production-scoped:
    # declaring only 311, 315 and 316 is refused.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311,315,316,318,319")
    assert code == 1, out
    assert "317_ems_readonly_admin_least_privilege would be applied but was not declared" in out


def test_production_release_must_declare_318(tmp_path):
    # 318 (ems_readonly loses the write-capable routines outside admin) is
    # production-scoped: declaring only 311 and 315-317 (and 319) is refused.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311,315,316,317,319")
    assert code == 1, out
    assert "318_ems_readonly_write_routines_revoke would be applied but was not declared" in out


def test_production_release_must_declare_319(tmp_path):
    # 319 (Administration App user audit history read function) is
    # production-applicable: the earlier 311,315-318 release set is refused.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311,315,316,317,318")
    assert code == 1, out
    assert "319_portal_user_audit_history_read would be applied but was not declared" in out


def test_an_undeclared_pending_migration_is_refused(tmp_path):
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="none")
    assert code == 1 and "311_recovery_lookup_event_time_bound would be applied but was not declared" in out


def test_a_declared_but_absent_migration_is_refused(tmp_path):
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="311,313")
    assert code == 1 and "declared '313' matches 0 pending" in out


def test_declaring_a_staging_only_migration_does_not_make_it_deployable(tmp_path):
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER, expected="309,311")
    assert code == 1 and "declared '309' matches 0 pending" in out


def test_rollback_to_a_scope_unaware_runner_with_staging_only_rows_is_refused(tmp_path):
    # An old commit: same manifest rows 309 / 310 / 312 pending, but its runner
    # ignores the scope file (and has none). The staging-HEAD scope denies them.
    code, out = _run(tmp_path, scope="none", scope_aware="no", ledger_ids=PRODUCTION_LEDGER,
                     expected="309,310,312,311")
    assert code == 1
    for staging_only in ("309_report_export_jobs", "310_preserved_rtdata_backfill",
                         "312_report_export_asset_selection_1m"):
        assert f"REFUSED: {staging_only} is scoped away from production" in out


def test_rollback_to_an_older_production_commit_with_nothing_pending_is_allowed(tmp_path):
    manifest = tmp_path / "manifest_308.csv"
    lines = MANIFEST.read_text(encoding="utf-8").splitlines()
    keep = [lines[0]] + [l for l in lines[1:] if l.split(",")[1] != "migration" or l.split(",")[0][:-4] in PRODUCTION_LEDGER]
    manifest.write_text("\n".join(keep) + "\n", encoding="utf-8")
    code, out = _run(tmp_path, manifest=manifest, scope="none", scope_aware="no",
                     ledger_ids=PRODUCTION_LEDGER, expected="none")
    assert code == 0, out


def test_rollback_to_7e3da57_after_the_311_and_315_to_319_release_is_allowed(tmp_path):
    # The documented recovery: image rollback to production's previous commit
    # (manifest ends at 308) while 311 and 315-319 stay applied. Their ledger
    # rows are not scoped away, so the precheck allows it with nothing pending.
    manifest = tmp_path / "manifest_308.csv"
    lines = MANIFEST.read_text(encoding="utf-8").splitlines()
    keep = [lines[0]] + [l for l in lines[1:] if l.split(",")[1] != "migration" or l.split(",")[0][:-4] in PRODUCTION_LEDGER]
    manifest.write_text("\n".join(keep) + "\n", encoding="utf-8")
    after_release = PRODUCTION_LEDGER + ["311_recovery_lookup_event_time_bound",
                                         "315_portal_user_management_hardening",
                                         "316_portal_user_functions_revoke_ems_readonly",
                                         "317_ems_readonly_admin_least_privilege",
                                         "318_ems_readonly_write_routines_revoke",
                                         "319_portal_user_audit_history_read"]
    code, out = _run(tmp_path, manifest=manifest, scope="none", scope_aware="no",
                     ledger_ids=after_release, expected="none")
    assert code == 0, out


def test_a_staging_only_migration_already_in_the_production_ledger_is_refused_up_front(tmp_path):
    # The scope-aware runner would stop at 309 in manifest order, after
    # applying anything pending before it; the precheck refuses first.
    code, out = _run(tmp_path, ledger_ids=PRODUCTION_LEDGER + ["309_report_export_jobs"])
    assert code == 1
    assert "REFUSED: 309_report_export_jobs is scoped away from production but is already recorded in its ledger." in out


def test_staging_applies_staging_only_migrations(tmp_path):
    code, out = _run(tmp_path, environment="staging", ledger_ids=_ids_through("308_"),
                     expected="309,310,312,311,313,314,315,316,317,318,319,320,321,322,323,324,325,326,327,328,329,330,331,332,333,334,335,336,337")
    assert code == 0, out


@pytest.mark.parametrize("args", [
    ["--environment", "test"],
    ["--scope-aware", "maybe"],
])
def test_usage_errors_exit_2(tmp_path, args):
    ledger = tmp_path / "ledger.txt"
    ledger.write_text("", encoding="utf-8")
    base = {"--environment": "production", "--manifest": str(MANIFEST), "--scope": str(SCOPE),
            "--scope-aware": "yes", "--deny-scope": str(SCOPE), "--ledger": str(ledger), "--expected": "none"}
    base[args[0]] = args[1]
    argv = [x for kv in base.items() for x in kv]
    assert subprocess.run(["bash", str(SCRIPT), *argv], capture_output=True, timeout=60).returncode == 2


def test_scope_file_contract():
    rows = [l.split(",", 2) for l in SCOPE.read_text(encoding="utf-8").splitlines()[1:] if l]
    scoped = {r[0]: r[1] for r in rows}
    assert scoped == {
        "309_report_export_jobs": "staging|test",
        "310_preserved_rtdata_backfill": "staging|test",
        "312_report_export_asset_selection_1m": "staging|test",
        "313_customer_api_role": "staging|test",
        "314_customer_session_revocation": "staging|test",
        # ADR-024 §18: explicitly every environment (deletes legacy alerts).
        "320_alert_legacy_retirement": "staging|production|test",
        # ADR-025 Create report: production schema (needs the Product Owner approval superseding A106).
        "328_site_report_settings": "staging|production|test",
        "329_site_reports": "staging|production|test",
        "330_site_report_retrospective_baseline_and_portal_generation": "staging|production|test",
        # ADR-024 Amendment 2 / ADR-026 (Proposed): WhatsApp configuration, staging/test only.
        "331_alert_whatsapp_configuration": "staging|test",
        # WhatsApp opt-in wording WA-OPTIN-1 (R9, D21): staging/test only.
        "332_alert_whatsapp_consent_wording": "staging|test",
        "333_alert_whatsapp_delivery": "staging|test",
        # WhatsApp internal test enrolment (Product Owner 2026-12-03): staging/test only.
        "334_alert_whatsapp_internal_test_enrolment": "staging|test",
        # WhatsApp synthetic delivery test (Product Owner 2026-12-07): staging/test only.
        "335_alert_whatsapp_synthetic_test": "staging|test",
    }
    manifest_ids = set(_ids_through("~never~"))
    assert set(scoped) <= manifest_ids
    assert b"\r" not in SCOPE.read_bytes()


def test_scope_objects_are_created_by_their_migrations():
    objects = REPO / "postgres" / "migration_environment_scope_objects.csv"
    # Only migrations scoped AWAY from production list objects (they must be
    # absent there); a production-scoped migration such as 320 lists none.
    scoped = {
        l.split(",")[0] for l in SCOPE.read_text(encoding="utf-8").splitlines()[1:]
        if l and "production" not in l.split(",")[1].split("|")
    }
    listed = set()
    for line in objects.read_text(encoding="utf-8").splitlines()[1:]:
        migration_id, object_type, name = line.split(",")
        assert migration_id in scoped
        listed.add(migration_id)
        sql = (REPO / "postgres" / "migrations" / f"{migration_id}.sql").read_text(encoding="utf-8").lower()
        keyword = {"table": "table", "function": "function", "role": "role"}[object_type]
        assert f"{keyword} {name}" in sql.replace("if not exists ", "").replace("or replace ", ""), name
    assert listed == scoped
