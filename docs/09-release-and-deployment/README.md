# 09 — Release and Deployment

> **Production retired (recorded 2026-12-14).** The production EC2 host was
> terminated and its EBS volume, security group and key pair removed. The GitHub
> `production` environment, the `PRODUCTION_*` secrets and the
> `PRODUCTION_APPROVED_OPERATORS` variable were deleted, and
> `.github/workflows/deploy-production.yml` was removed; `rollback.yml` now
> targets staging only. Production content in this document is kept as a
> historical record and is no longer an operable procedure.

Status: CURRENT · Last reviewed: 2026-08-30 · Owner: Engineering

Canonical source for **how the platform gets released.** Consolidated from
platform manual chapters 17–18 (archived) and `docs/operations/CICD_PIPELINE.md`
(kept in place — see [ci-cd.md](ci-cd.md)).

| Document | Purpose |
|---|---|
| [environments.md](environments.md) | The six env-file boundaries and why they're split. |
| [ci-cd.md](ci-cd.md) | The build-once/promote-the-same-artifact pipeline. |
| [release-process.md](release-process.md) | The staging → production promotion procedure and authorization model. |
| [deployment-process.md](deployment-process.md) | What `deploy_release.sh` actually does, service by service. |
| [production-release-plan-266-301.md](production-release-plan-266-301.md) | Proposed production releases A/B/C for migrations 266–301: gates, prechecks, stop conditions, open product-owner decisions. |
| [production-release-311-315-to-318.md](production-release-311-315-to-318.md) | Prepared (blocked) production release of migrations 311 and 315-318: blockers, privilege exposure and remaining sensitive reads, expected migrations, pre/post checks, risks, image-only rollback with 315-318 retained. |
| [rollback.md](rollback.md) | Application rollback (implemented) vs. database rollback (deliberately not implemented). |
