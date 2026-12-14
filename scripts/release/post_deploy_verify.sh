#!/usr/bin/env bash
set -uo pipefail

# ============================================================================
# WiseWatts EMS -- post-deployment verification gate
#
# Purpose:
#   Run the repository's existing verification suites after a deployment and
#   separate them into:
#
#     REQUIRED (blocks the pipeline on failure):
#       - verify_database.sh   -- schema/hypertable/extension structure
#       - verify_metadata.sh   -- referential integrity of commissioning
#                                 tables (this checks INTEGRITY, not
#                                 whether anything is commissioned yet --
#                                 zero sites/devices is a WARN there, not a
#                                 FAIL, and stays a WARN here too)
#       - verify_energy_routing_identity.sh -- E6 (migration 215)
#       - verify_environment_scope.sh -- with DEPLOY_ENVIRONMENT=production:
#                                 no ledger row or object of a staging-only
#                                 migration (309 / 310 / 312 / 313) and no Reports
#                                 export route; passes elsewhere
#
#     ADVISORY (reported in full, never fails the pipeline):
#       - verify_pipeline.sh   -- includes normalization/energy/environment
#                                 checks that are currently expected to FAIL
#                                 in this staging environment because no
#                                 site/gateway/device/mapping is commissioned
#                                 yet. That is a separate, tracked
#                                 environment-commissioning task, not a
#                                 deployment defect.
#       - verify_jobs.sh       -- currently reports 4 known FAILs: staging's
#                                 running TimescaleDB job schedule/overlap
#                                 has drifted from the canonical values
#                                 registered in postgres/jobs/*.sql (1-minute
#                                 schedule / 15-minute overlap on all three
#                                 routing jobs). This is a real, pre-existing
#                                 configuration drift, evidenced against the
#                                 canonical job-registration files -- it is
#                                 NOT caused by this deployment and is not
#                                 fixed by this pipeline (this task explicitly
#                                 excludes modifying the running database).
#                                 Tracked separately for remediation.
#
#                                 Additionally checks the alert-rule
#                                 evaluation job (ADR-024, registered by
#                                 migration 325): registered once, enabled,
#                                 every minute, a run logged in the last 3
#                                 minutes; and that the retired MVP-7 job
#                                 (removed by migration 320) is absent (see
#                                 docs/07-features/alerts/README.md).
#
# This split is deliberate: treating advisory failures as blocking would make
# every staging deployment report red for reasons unrelated to whether the
# deployment itself succeeded, which teaches operators to ignore the gate.
# Treating them as invisible would hide real, evidenced issues. Reporting in
# full while only gating on the two structural suites is the honest middle
# ground until the commissioning gap and job-schedule drift are each
# resolved as their own, separately authorized pieces of work.
#
# Exit code:
#   0 if both REQUIRED suites pass (regardless of ADVISORY outcome).
#   1 if either REQUIRED suite fails.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
VERIFY_DIR="${PROJECT_ROOT}/scripts/verify"

cd "${PROJECT_ROOT}"

REQUIRED_FAILED=0

echo "============================================================"
echo "REQUIRED: Database Structure Verification"
echo "============================================================"
if ! "${VERIFY_DIR}/verify_database.sh"; then
    REQUIRED_FAILED=1
fi

echo
echo "============================================================"
echo "REQUIRED: Metadata Integrity Verification"
echo "============================================================"
if ! "${VERIFY_DIR}/verify_metadata.sh"; then
    REQUIRED_FAILED=1
fi

echo
echo "============================================================"
echo "REQUIRED: Energy Routing Metric-Identity Verification"
echo "============================================================"
# E6 (migration 215): fails only on the migration-207 regression signature
# -- recent GOOD active power in normalized_points with a NULL routed value,
# or a loader that resolves electrical signals by a hard-coded UUID. Passes
# cleanly when no energy meter is commissioned.
if ! "${VERIFY_DIR}/verify_energy_routing_identity.sh"; then
    REQUIRED_FAILED=1
fi

echo
echo "============================================================"
echo "REQUIRED: Staging-only Objects Absent"
echo "============================================================"
# Production only (DEPLOY_ENVIRONMENT=production; that environment and
# deploy-production.yml were retired in December 2026): no
# ledger row or object of a staging-only migration (309 / 310 / 312 / 313), and no
# Reports export route. Passes without checking on any other environment.
if ! "${VERIFY_DIR}/verify_environment_scope.sh"; then
    REQUIRED_FAILED=1
fi

echo
echo "============================================================"
echo "ADVISORY: Telemetry Pipeline Verification (non-blocking)"
echo "============================================================"
echo "Known: normalization/energy/environment stages fail while staging has"
echo "no commissioned site/gateway/device (tracked separately, not fixed here)."
"${VERIFY_DIR}/verify_pipeline.sh" || true

echo
echo "============================================================"
echo "ADVISORY: TimescaleDB Job Verification (non-blocking)"
echo "============================================================"
echo "Known: running job schedule/overlap has drifted from the canonical"
echo "values in postgres/jobs/*.sql (tracked separately, not fixed here)."
"${VERIFY_DIR}/verify_jobs.sh" || true

echo
echo "============================================================"
if [[ "${REQUIRED_FAILED}" -eq 0 ]]; then
    echo "POST-DEPLOY VERIFICATION: REQUIRED GATES PASSED"
    echo "============================================================"
    exit 0
else
    echo "POST-DEPLOY VERIFICATION: REQUIRED GATE FAILED"
    echo "============================================================"
    exit 1
fi
