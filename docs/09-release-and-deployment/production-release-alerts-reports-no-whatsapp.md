# Production release: Alerts and Create report, without WhatsApp — plan and runbook

> **Production retired (recorded 2026-12-14).** The production EC2 host was
> terminated and its EBS volume, security group and key pair removed. The GitHub
> `production` environment, the `PRODUCTION_*` secrets and the
> `PRODUCTION_APPROVED_OPERATORS` variable were deleted, and
> `.github/workflows/deploy-production.yml` was removed; `rollback.yml` now
> targets staging only. Production content in this document is kept as a
> historical record and is no longer an operable procedure.

Status: PREPARED 2026-12-11 — **not approved, not run. NOT READY: blockers
below.** Supersedes the sequence in
[production-release-alerts-adr-024.md](production-release-alerts-adr-024.md).

## Scope

| Item | Value |
|---|---|
| Production (read 2026-12-11; re-read before the release) | `8abd023`, ledger 186, head 319 |
| Candidate | branch `release/production-alerts-reports`, from `origin/staging` `cfbe128`. The promotable SHA and digest exist only after it is merged to `staging` and `deploy-staging.yml` succeeds |
| `expected_migrations` | `320,321,322,323,324,325,326,327,328,329,330,336,337` (13; ledger 186 -> 199) |
| Absent from the tree, not disabled | WhatsApp routes, worker, webhook, settings page, dependencies and migrations 331–335 |
| Present but never applied on production | 309, 310, 312, 313, 314 (staging/test scope) |
| Not delivered | EMS Web App (no production web deployment; separate approval) |

What remains that contains the word "WhatsApp": the alert rule's stored
preference (`alert_rules.whatsapp_requested`, default false, migration 321) and
the Alerts form's disabled "Coming Soon" option. Neither can send anything.
WhatsApp documentation (ADR-026, runbooks) is kept: it describes the code the
restore branch brings back.
PR #199's compatibility fix is not in the tree: the calls it guards are gone.

## How it is promoted

`deploy-production.yml` accepts only a commit in `staging`'s history whose
staging deployment succeeded, and promotes that image by digest.

1. The candidate is merged to `staging`. **WhatsApp code then leaves the
   staging application and web app**; its migrations, data and settings stay in
   the staging database. `customer-api` keeps its own older image, so the
   customer host's API is unaffected until its next deployment. **Do not
   restart the staging `edge` in this interval**: the checked-out `Caddyfile`
   has no webhook host until step 3.
2. Staging is verified; SHA and digest are recorded.
3. The restore branch (`restore/whatsapp-after-release`, the exact revert of the
   removal) returns WhatsApp to staging. Production then uses mode
   `staging-milestone`; without the restore it uses `staging-head`.

## Migrations

| # | Does | Risk |
|---|---|---|
| 320 | Drops the legacy alert evaluator and read functions, deletes legacy alert rows | **Irreversible.** Production had 0 alerts and no legacy job on 2026-12-11; re-count before the release. Verified backup required |
| 321–325 | Rule schema, audit actor type, functions, evaluator | One new job every minute |
| 326 | Customer API grants | No-op: that role does not exist on production |
| 327 | Timing grace, rule-wide history | Function replacement |
| 328–330 | Report configuration, reports (PDFs in the database), baseline | New objects only |
| 336 | 1-minute measurement read (migration 312's function, verbatim) | One read-only function. Same definition on staging |
| 337 | `ems_report_worker`: NOLOGIN, EXECUTE on 15 named functions, no table access | New role only |

## Blockers

| # | Blocker | Who clears it |
|---|---|---|
| R1 | No production backup exists; one must be taken and restore-tested (no waiver) | Approval of the host access and of where the copy is restored |
| R2 | ADR-025 A106: reporting not approved for production. Must not merge before | Product Owner (ADR-025 Amendment 2, proposed) |
| R3 | The candidate is not on `staging`; merging removes WhatsApp from staging until step 3 above | Merge approval |

Cleared: A92 (migration 337; the worker refuses any other role on production);
dormant WhatsApp code (removed).

## Conditions (do not block deploying; they limit use)

- Production has no web app: alert rules are API-only there. Create report has
  staff pages in the Administration App.
- Email alerts do not exist ("Coming Soon").
- Coimbatore devices sent nothing from 2026-12-03 21:24 IST to the last check on
  2026-12-11; alerts and reports there need that data back.
- The worker peaked at 306 MB for one weekly report; the production host has
  1.9 GB RAM. Check free memory before activation.

## Runbook

Every step other than the read-only ones needs its own approval.

1. Merge the candidate to `staging` (expected staging migrations `336,337`).
   Verify; record SHA and digest. Deploy the restore branch.
2. Backup: free space >= 35 % of the database size + 10 GiB and no other
   `pg_dump` running. Run the reviewed v2 script
   ([backups-and-recovery.md](../10-operations/backups-and-recovery.md)):
   `cd /opt/ems-platform && ./scripts/safe_production_backup.sh --detach`.
   Then `sha256sum -c <dump>.sha256`.
3. Restore test on a separate machine, same image
   (PostgreSQL 16, TimescaleDB as on production):
   `SELECT timescaledb_pre_restore();`, `pg_restore -d ems <dump>`,
   `SELECT timescaledb_post_restore();`. Compare ledger, row counts and newest
   telemetry with the source, then **apply the 13 migrations to the restored
   copy** with `DEPLOY_ENVIRONMENT=production` and run
   `verify_environment_scope.sh`.
4. Precheck (read-only): `8abd023`, ledger 186 / head 319, alert counts, lock
   waiters, long transactions, job failures, disk, memory, Docker Compose >= 2.24
   (`compose.yaml` uses an optional `env_file`).
5. `gh workflow run deploy-production.yml --ref staging` with `release_git_sha`
   = `confirm_release_git_sha` = the recorded SHA, the promotion mode above and
   `expected_migrations` above.
6. Postcheck (read-only): digest equals the recorded one; ledger 199 / head
   337; no 331–335 and no 309–314; alert evaluation job succeeding every
   minute; ingestion lag and other jobs unchanged; `/health` 200; sign-in and
   Administration pages; Grafana.
7. Smoke test: list alert rules for a site as staff (empty list, 200).
8. Reporting activation (separate approval): set a password and LOGIN on
   `ems_report_worker`; create `app/report-worker.env` (mode 600) from the
   example; `EMS_SITE_REPORTS_ENABLED=true` in `app/.env`; recreate
   `admin-portal`; start `report-worker` from the same digest; enrol the site;
   generate one report.

Protected jobs and backfills are never touched.

## Rollback and recovery

- **A migration fails:** its transaction rolls back and the deploy stops before
  any container changes. Earlier migrations of the batch stay; the old
  application runs on them, except its Alerts endpoints after 320.
- **Application:** `rollback.yml`, production, `8abd023`, digest
  `sha256:aea25940…`, `expected_migrations=none`. **Expect a red verification**:
  `8abd023`'s own scope check forbids `get_portal_asset_measurements_1m`, which
  336 creates (reproduced 2026-12-11). Judge it by digest and health.
- **Alert evaluator only:** `alter_job(<id>, scheduled => false)`.
- **Reporting only:** unset the flag, stop the worker. Schema removal, in order:
  `337_…_rollback.sql`, `330_…_rollback.sql`, `328_329_…_rollback.sql` (both
  destroy stored reports), then drop the 336 function and its ledger row.
  Rehearsed, including re-applying the migrations.
- **Data:** restore the backup from step 2.

## Test results (local, 2026-12-11)

| Test | Result |
|---|---|
| Upgrade rehearsal: database at `8abd023` in production scope (186 / 319), then this tree | exactly the 13 migrations, 199 / 337, no WhatsApp table or function |
| Scope check on that database | every database item passes (its portal-route item needs a running portal) |
| Alert rules end to end (login, create, edit, evaluate, acknowledge, resolve, other tenant, viewer) | 0 failed |
| Reports end to end, worker connected as `ems_report_worker` (telemetry -> PDF -> download, other tenant 404) | 0 failed |
| Alert, report, portal, analytics and role suites on that database | 982 passed, 16 failed: 15 need the role `ems_customer_api`, absent on production by design; 1 test expected migration 335 in the manifest (corrected) |
| Old application (`8abd023`) on the upgraded database | 850 passed, 5 failed: the same 5 fail without any database (test order) |
| Web: type check, lint, build, 966 tests | passed |
| Staging upgrade rehearsal: database at `cfbe128` (207 / 335, WhatsApp schema present), then this tree | exactly 336 and 337 applied; alert rules end to end 0 failed; alert, report and role suites 260 passed |
| CI on PR #202 | all checks passed |
