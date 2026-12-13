# Production release: Alerts and Create report, without WhatsApp — plan and runbook

Status: **candidate on staging, production NOT authorised; restore test PASSED
2026-12-13; production blocked on PO approval of A106 (ADR-025 Amendment 2) and
production deployment approval** (record 2026-12-13 below). Supersedes the sequence in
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

## Record, 2026-12-11 to 2026-12-13

| Step | Result |
|---|---|
| PR #202 | squash-merged `4bbe69a88fd519cc50cca0889e69bbb016bf1fe7` (tree = reviewed `82246cb`); CI 14/14 |
| Staging deploy | run 48818545810 success; 336 and 337 APPLIED; ledger 209 / head 337; app `sha256:0fa598800216cd9428bb0191e44fb793ea54bd67897de57fdf8bb27d3d162c98`, web `sha256:eb4f31d375442d4453c88d7a5bfdbfe844a5cef0abfd7f5be1cb9d96b4ca8e51` |
| **Production candidate** | `4bbe69a` (promote with `staging-milestone`), app digest above, `expected_migrations=320,321,322,323,324,325,326,327,328,329,330,336,337` |
| Staging: alert rules | as test Site Admin (uid 18), rolled-back transaction: list, create, get, edit (version 2), disable, enable, delete pass; viewer / operator create and operator delete `forbidden`; other tenant `not_found` / empty; nothing left behind |
| Staging: reports | real request as uid 18: week 15 Nov published by the worker in 64 s (10 pages, 1,329,715 bytes); week 29 Nov `insufficient_data`, no PDF; viewer request refused; viewer, operator and staff can download; the only non-Radisson user (inactive) gets nothing |
| Staging: `ems_report_worker` | NOLOGIN, no attributes or memberships; EXECUTE on the 15 functions (16 signatures: one overload); no table privilege; table read, alert function and report request refused. Also inherits PUBLIC EXECUTE on 36 pre-existing functions like every role: 34 SECURITY INVOKER (useless without table rights); `telemetry.resolve_primary_asset_id` and `admin.list_accessible_asset_device_relationships` are SECURITY DEFINER reads open to PUBLIC — pre-existing finding, unchanged |
| Staging: WhatsApp absent | no routes, no sender, no WhatsApp code except the stored "Coming Soon" preference |
| WhatsApp restore | PR #203 squash-merged `2910dec`; run 48934265635 success; no migration applied; routes back; sending switch off; WA-OPTIN-1 and both test wordings `PENDING`; sender not started; edge file equals host file |
| Production preflight (read-only, 2026-12-11 15:53 and 2026-12-12 05:52 UTC) | `8abd023` @ `sha256:aea25940…`; ledger 186 / head 319; nothing out of scope; 0 legacy alerts, no alert job (320 deletes nothing); 90 scheduled jobs, 0 failing; 0 lock waits, long transactions, invalid indexes; DB 33 GB; disk 45 GB free; RAM 1.9 GB; Docker 29.9.3 / Compose 5.7.0; TimescaleDB 2.28.2 / PG 16.15; `/health` 200 |
| Backup | `scripts/maintenance/encrypted-backup/encrypted_backup.sh`, 05:52–06:48 UTC 2026-12-12 (lock-free window); `ems_20261212T055242Z.dump.gpg` 6,604,272,765 bytes; ciphertext sha256 `1a43c00d7f31f8459a9f0514cc79859aa01de34fca5fb328310feaefe0a44f44`; plaintext sha256 `a154d25d0b52cd719fb595775df3a79a5b9077a20666d35792c0c0ae22df8431`; GPG recipient `D3868811D0B0088145A2371C88A5524805BA394E` (RSA-4096, AES-256); roles without passwords in `ems_20261212T055242Z.globals.sql.gpg`; 130-line manifest; ingestion lag <= 9 s, no job failure |
| Copies | production `/opt/ems-platform/postgres/backups/encrypted-20261212/` (700/600; host cannot decrypt); workstation `C:\Users\avina\ems-secure-backup\2026-12-12` (BitLocker on; ACL owner + SYSTEM; checksums OK) |
| Restore test | test-database rehearsal: pass (0 errors, plaintext checksum, 151/151 manifest lines). **Production dump: PASSED 2026-12-13 (attempt 3).** Attempt 1 failed safely (bind-mount read error caught by gpg's tag check; TimescaleDB 2.29.2 picked instead of 2.28.2) — both fixed. Attempt 2 (ciphertext checksum inside the volume matched) restored 12 GB, then stalled on this workstation (one COPY 20 h 51 min; one checkpoint 20 h; Docker VM I/O stalls; Windows RAM low). Stopped and destroyed 2026-12-13 04:35 UTC (LUKS closed, key and image deleted) |
| Restore test, attempt 3 | 2026-12-13 14:27–14:47 UTC on this workstation, isolated container (no network, LUKS2, key in tmpfs). Ciphertext sha256 `1a43c00d…0a44f44` and plaintext sha256 `a154d25d…df8431` both match the backup record. Four-step restore (catalog data serial, rest 4 parallel jobs): 18 min, pg_restore rc 0, **0 errors**. Manifest: all 128 backup lines match (ledger 186 / head 319 and its md5, 269 function bodies md5, 102 jobs / 90 scheduled, 519 objects, 30 hypertable chunk lines, 18 one-day hypertable counts, 74 table counts); one extra line in the copy, `telemetry.device_live_point_state` 3,181 rows, because the manifest skips tables of 256 MB or more and the restored table is 1.5 MB (a bloated live-state table on production is the likely reason it was skipped there; production size not re-checked). Two earlier parallel runs that day rejected TimescaleDB catalog rows (FK order) and were discarded. Copy destroyed 14:47 UTC: LUKS closed, image and key deleted, container and volume removed |
