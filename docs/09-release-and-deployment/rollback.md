# Rollback

> **Production retired (recorded 2026-12-14).** The production EC2 host was
> terminated and its EBS volume, security group and key pair removed. The GitHub
> `production` environment, the `PRODUCTION_*` secrets and the
> `PRODUCTION_APPROVED_OPERATORS` variable were deleted, and
> `.github/workflows/deploy-production.yml` was removed; `rollback.yml` now
> targets staging only. Production content in this document is kept as a
> historical record and is no longer an operable procedure.

Status: CURRENT · Last reviewed: 2026-08-30 · Owner: Engineering

## Application rollback — implemented

`.github/workflows/rollback.yml` redeploys, to staging only, an older, previously-pushed
image tag via the identical deploy path (`deploy_release.sh`). The EMS Web
Application specifically is designed to be independently rollbackable
without affecting the Administration App, Grafana, the database, or the
energy subsystem — see
[../00-governance/decisions/ADR-006-ems-web-app-vs-admin-portal.md](../00-governance/decisions/ADR-006-ems-web-app-vs-admin-portal.md).

**EMS Web App container (on staging since 2026-10-26; rollback/roll-forward
verified).** Rolling the `ems-web` container back is the same operation as
deploying it: dispatch `.github/workflows/deploy-web.yml` (staging only)
with the previous `-web` Git SHA, or on the host run
`EMS_WEB_IMAGE=<previous ref@digest> PROJECT_PATH=<path> ENVIRONMENT_NAME=staging scripts/release/deploy_web.sh`.
Only `ems-web` is recreated; no migration, no `admin-portal` restart. The
previous reference is printed by the script and recorded in
`<PROJECT_PATH>/.deploy-history/<env>-web-container.log`. An unhealthy new
image is replaced by the previously running one automatically. Since ADR-023 Amendment 3 admin-portal serves no `/app` in container
mode (staging: the web app is on the customer host only). Reverting
from container mode to the bind-mounted bundle (which also brings `/app`
back on `:8080`) is a host `.env` change
(unset `EMS_WEB_UPSTREAM`) plus an `admin-portal` recreate with `APP_IMAGE`
pinned to its running image (the root `.env` has no `APP_IMAGE`; a bare
`docker compose up` would resolve `ems-platform-prod-app:local`) — see
[../operations/PHASE8_FRONTEND_DEPLOYMENT.md](../operations/PHASE8_FRONTEND_DEPLOYMENT.md).

A rollback declares `expected_migrations` (normally `none`) and passes the
same pending-migration precheck as a production release before anything
changes: the target commit's runner may not apply any migration other than
the declared ones, and never a staging-only one
([ci-cd.md](ci-cd.md#environment-scoped-migrations)).

## Database rollback — deliberately not implemented

The migration system (`scripts/apply_migrations.sh`) is **forward-only,
checksum-verified, with no reverse-migration mechanism.** Undoing a
migration requires writing a new forward migration that reverses its
effect, or a database restore. This is a stated, deliberate choice — an
incorrect reverse migration is considered more dangerous than no rollback
mechanism, not an oversight.

**Migration 315 stays applied (decision 2026-11-04).** 315 holds security
rules (no self-change of role, scope or status; the target of a scope change
must be inside the actor's scope; only staff reset another administrator's
password). It has no reverse migration on purpose: reverting it would reopen a
cross-tenant hole, and the previous application images run on it unchanged
(same function signatures, owner and grants). Recovery from a bad release is
an **application image rollback only**, with `expected_migrations=none`; see
[production-release-311-315-to-318.md](production-release-311-315-to-318.md#rollback-application-image-only--315318-stay-applied).
The same applies to **316, 317 and 318** (`ems_readonly` loses EXECUTE on every
`admin` function and on the ten write-capable routines outside `admin`, and all
access to `admin.portal_users`): reverting them would let any `ems_readonly`
login manage portal users, onboard, read password hashes or rewrite persisted
energy tiers again, and the previous images connect as `ems_app`, so they run
on them.
A defect in 315, 316, 317 or 318 is fixed by a new forward migration. None of them may ever be
put back into `postgres/migration_environment_scope.csv`: production's ledger
would then hold a "scoped-away" migration and every precheck would refuse.

## Backup/recovery — status largely unknown

See [../10-operations/backups-and-recovery.md](../10-operations/backups-and-recovery.md).
No backup automation was found in the repository as of the last
verification pass; treat data loss on either environment as
**unrecoverable** for planning purposes until this is independently
confirmed with whoever manages the hosts.
