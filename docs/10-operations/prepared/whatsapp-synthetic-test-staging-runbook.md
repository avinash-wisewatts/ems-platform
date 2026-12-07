# Runbook — One synthetic WhatsApp delivery test (STAGING ONLY)

Status: **PREPARED, NOT EXECUTED.** Prepared 2026-12-07 from `origin/staging` (916a328) and a read-only staging inspection
the same day. Requires migration 335 (`staging|test`), which is **not merged or deployed** at the time of writing.
Scope: ADR-026 Phase 2, staging. **Production: out of scope; no step here may be run against production.**

Objective: send **exactly one** WhatsApp message with template `ems_operational_alert` (`en_US`, six body variables) from the
Meta sender (Phone Number ID `1514902371705928`) to the **one** WiseWatts-owned, Meta-verified test handset, using a clearly
labelled **synthetic** message, and prove: queueing → eligibility → sender claim → Meta acceptance → delivery webhook →
delivery record and audit trail.

Why synthetic (Product Owner, 2026-12-07): the natural route of the
[first-controlled-send runbook](whatsapp-first-controlled-send-staging-runbook.md) (migration 334, a new AHU-2 occurrence)
cannot run while Coimbatore telemetry is down (no MQTT since 03 Dec 21:24 IST), and the WhatsApp test must not wait for it.
Migration 335 queues one synthetic message on the **same** outbox, without any alert occurrence, rule, tenant, WhatsApp
configuration or customer recipient. Nothing in this runbook writes to `analytics.alerts`, `analytics.alert_rules`,
`analytics.alert_rule_whatsapp_settings` or `analytics.alert_rule_whatsapp_recipients`. AHU-1 and AHU-2 stay untouched.

It is **not** a Legal approval: `WA-OPTIN-1` stays `PENDING` and customer opt-ins stay closed. The delivery is recorded
under the retired, Legal-`PENDING` wording `WA-INTERNAL-SYNTHETIC-1`.

---

## 0. Approval gates (every row is a separate, explicit approval; none is standing)

| Gate | Action | Kind | Who |
|---|---|---|---|
| **S1** | Merge the migration 335 PR (every merge to `staging` runs `deploy-staging.yml`, which applies 335) | Merge + staging deploy | User |
| **S2** | Allowlist the one test number in `app/whatsapp.env`, `EMS_WHATSAPP_BATCH_SIZE=1`, and authorise the synthetic test (`authorise_whatsapp_synthetic_test`) (§3) | Staging env + DB write, personal data | User enters the number |
| **S3** | `EMS_WHATSAPP_SENDING_ENABLED=true` and start the sender with the pinned image (§4) | Staging env + container start | User |
| **S4** | Database send switch ON (§5.1) | Staging DB write | User |
| **S5** | `enqueue_whatsapp_synthetic_test` — **the single send** (§5.2) | Staging DB write; sends one WhatsApp message | User |
| **S6** | Close-out: switch off, sender removed, env restored, test closed (§7) | Staging DB + env + container | User |
| **R** | Any abort step in §8 | as listed | User (or user personally) |

Read-only checks (§1, §2, §6) are standing pre-authorised staging diagnostics (CLAUDE.md §4, §19).
Target: S3 → S6 within **15 minutes**; the authorisation expires after at most **2 hours** whatever happens.

## Conventions (run on the staging host)

Use the `ssh ems-staging`, `cd /opt/ems-platform`, `COMPOSE_PROJECT_NAME=ems-platform-prod`, `q`, `show_env` and
`set_env_key` helpers exactly as defined in the
[first-controlled-send runbook, Conventions](whatsapp-first-controlled-send-staging-runbook.md#conventions-run-on-the-staging-host).
`<TEST_E164>` is never typed into a command line: it is read with `read -r` and passed over stdin.
`<STAFF>` = `(SELECT portal_user_id FROM admin.portal_users WHERE username = 'admin_avinash')` — the active GLOBAL ADMIN
(WiseWatts staff) required by the operator functions.

---

## 1. Pre-flight (read-only, immediately before S2)

```bash
git -C /opt/ems-platform log -1 --format='%h %s'          # a commit that contains migration 335
docker ps --format '{{.Names}}|{{.Image}}|{{.Status}}'   # all healthy, NO ems-whatsapp-sender
show_env                                                   # SENDING_ENABLED=false, no allowlist, no ALLOWLIST_DISABLED
curl -sS -o /dev/null -w '%{http_code}\n' 'https://hooks-staging.wisewatts.in/api/v1/webhooks/whatsapp?hub.mode=subscribe&hub.verify_token=wrong&hub.challenge=1'   # 403
q <<'SQL'
SET statement_timeout = 5000; BEGIN READ ONLY;
SELECT 'ledger', migration_id FROM admin.schema_migrations WHERE migration_id LIKE '33%' ORDER BY 2;
SELECT 'switch', sending_enabled FROM analytics.alert_whatsapp_delivery_control;
SELECT 'settings_on', count(*) FROM analytics.alert_rule_whatsapp_settings WHERE enabled;
SELECT 'recipients', count(*) FROM analytics.alert_rule_whatsapp_recipients;
SELECT 'enrolments_open', count(*) FROM analytics.alert_whatsapp_internal_test_enrolments WHERE revoked_at IS NULL;
SELECT 'synthetic_open', count(*) FROM analytics.alert_whatsapp_synthetic_tests WHERE state <> 'CLOSED';
SELECT 'pending', count(*) FROM analytics.alert_whatsapp_deliveries WHERE status = 'PENDING';
SELECT 'deliveries', count(*) FROM analytics.alert_whatsapp_deliveries;
SELECT 'wording', version, legal_review_status, retired_at IS NOT NULL FROM analytics.alert_whatsapp_consent_statements ORDER BY 2;
-- "before" snapshot of the two AHU rules and their occurrences (compare in §6)
SELECT 'ahu', md5(to_jsonb(r)::text), (SELECT md5(string_agg(to_jsonb(a)::text, '|' ORDER BY a.alert_id))
       FROM analytics.alerts a WHERE a.rule_id = r.rule_id)
FROM analytics.alert_rules r
WHERE r.rule_id IN ('9b26d8b4-623e-4d91-84ad-7cf6cc3651cb', 'd8bc1522-6a34-4d10-b080-6b871d8e70c8') ORDER BY r.rule_id;
ROLLBACK;
SQL
```
Expected: ledger includes 331–335; switch `f`; settings_on 0; recipients 0; enrolments_open 0; synthetic_open 0; pending 0;
wording rows `WA-INTERNAL-SYNTHETIC-1 | PENDING | t`, `WA-INTERNAL-TEST-1 | PENDING | t`, `WA-OPTIN-1 | PENDING | f`.
**Record the two `ahu` hash pairs.** Note: an AHU alert row changes when the evaluator updates `last_evaluated_at` /
`last_value`; compare in §6 with the same query and treat a difference as a finding to explain (not as an automatic abort)
only for those evaluator-maintained columns.

## 2. Sender image (read-only)

```bash
SENDER_IMAGE=$(docker inspect -f '{{.Config.Image}}' ems-admin-portal)@$(docker image inspect -f '{{index .RepoDigests 0}}' "$(docker inspect -f '{{.Image}}' ems-admin-portal)" | cut -d@ -f2)
echo "$SENDER_IMAGE"
APP_IMAGE="$SENDER_IMAGE" docker compose --profile whatsapp up --dry-run -d --no-deps --no-build --pull never whatsapp-sender
```
Expected: the same immutable image admin-portal runs (any image from `83a3fad` on contains the sender; 335 needs **no**
application change); the dry-run plan creates/starts **only** `ems-whatsapp-sender`.

## 3. Allowlist and authorisation — **S2**

The number is read once from the terminal and used for both gates; it must be identical in both (the sender refuses a
number not on the allowlist, and the claim refuses a number not on the authorisation).
```bash
read -r -p 'Test number (E.164): ' N
read -r -p 'Authorising Product Owner name: ' W
[[ "$N" =~ ^\+[1-9][0-9]{7,14}$ ]] || { echo "not E.164; nothing done"; unset N; }
{ [ -n "$W" ] && [[ "$W" != *"'"* && "$W" != *'\'* ]]; } || { echo "name must be non-empty, without quotes or backslashes"; unset N; }
if [ -n "${N:-}" ]; then
  set_env_key EMS_WHATSAPP_RECIPIENT_ALLOWLIST "$N" allowlist
  set_env_key EMS_WHATSAPP_BATCH_SIZE 1 batch-size
  q <<SQL
SET statement_timeout = 5000;
BEGIN;
-- Staging logs the text of a FAILED statement (log_min_error_statement=error); this statement carries the number,
-- so suppress that for this transaction only (superuser, SET LOCAL: nothing in the server configuration changes).
SET LOCAL log_min_error_statement = 'panic';
SELECT * FROM analytics.authorise_whatsapp_synthetic_test(
  '$N', (SELECT portal_user_id FROM admin.portal_users WHERE username = 'admin_avinash'),
  '$W', 'Product Owner authorisation 2026-12-07: one synthetic staging WhatsApp delivery test (ADR-026, migration 335)',
  clock_timestamp() + interval '2 hours', TRUE, TRUE);
COMMIT;
SQL
fi
unset N W
show_env
```
Expected: two backup paths; allowlist `<N chars, ends NNNN>` (exactly one number, no comma), `EMS_WHATSAPP_BATCH_SIZE=1`,
`SENDING_ENABLED=false`, no `ALLOWLIST_DISABLED`; one row `synthetic_test_id | •••• NNNN | <expiry>` with the same last four
digits. **Record `synthetic_test_id`.** Any `Synthetic test refused: …` → nothing was written in the database: STOP.
Nothing is queued by this step.

## 4. Env switch and sender start — **S3**

```bash
set_env_key EMS_WHATSAPP_SENDING_ENABLED true sending-on
show_env
APP_IMAGE="$SENDER_IMAGE" docker compose --profile whatsapp up -d --no-deps --no-build --pull never whatsapp-sender
docker logs --since 2m ems-whatsapp-sender 2>&1 | tail -20
docker ps --format '{{.Names}}|{{.Status}}'
```
Expected: `WhatsApp sender started (1 allowlisted number(s)).` (**not** `idle`); no other container restarted. With the DB
switch still off the sender claims nothing (there is nothing to claim). Never omit `APP_IMAGE`; never `down`.

## 5. Arm and send

### 5.1 Database switch — **S4**
```bash
q <<'SQL'
SET statement_timeout = 5000;
BEGIN;
UPDATE analytics.alert_whatsapp_delivery_control
   SET sending_enabled = TRUE, changed_at = clock_timestamp(),
       changed_by_name = 'Staging synthetic WhatsApp test (S4, <approver>, <date>)'
 WHERE id = 1 AND sending_enabled = FALSE
RETURNING 'switch', sending_enabled;
COMMIT;
SELECT 'settings_on', count(*) FROM analytics.alert_rule_whatsapp_settings WHERE enabled;
SELECT 'pending', count(*) FROM analytics.alert_whatsapp_deliveries WHERE status = 'PENDING';
SQL
```
Expected: one row `t`; settings_on 0, pending 0. With no rule having WhatsApp on, **no alert can queue anything** (the
enqueue trigger also only runs for newly inserted occurrences; the two existing ACTIVE AHU occurrences never queue).

### 5.2 Send the one synthetic message — **S5**
```bash
q <<'SQL'
SET statement_timeout = 5000;
BEGIN;
SELECT * FROM analytics.enqueue_whatsapp_synthetic_test('<synthetic_test_id>',
  (SELECT portal_user_id FROM admin.portal_users WHERE username = 'admin_avinash'));
COMMIT;
SQL
sleep 15; docker logs --since 1m ems-whatsapp-sender 2>&1 | tail -10
```
Expected: one row `delivery_id | •••• NNNN`; within ~5 s a sender log line `delivery <delivery_id>: submitted -> SUBMITTED`.
The function refuses (and queues nothing) unless the DB switch is on, the test is AUTHORISED and unexpired, no rule has
WhatsApp on, no recipient or 334 enrolment exists and nothing is pending. **It can succeed only once per authorisation.**

The six template variables are fixed by migration 335:

| # | Variable | Value |
|---|---|---|
| 1 | Business | `WiseWatts (internal test)` |
| 2 | Alert name | `TEST ONLY: synthetic WhatsApp delivery check` |
| 3 | Asset | `No real asset (synthetic)` |
| 4 | Condition | `Test value greater than 0` |
| 5 | Value | `1` |
| 6 | Time | enqueue time, Asia/Kolkata (e.g. `07 Dec 2026, 21:05 IST`) |

## 6. Verification (read-only)

```bash
q <<'SQL'
SET statement_timeout = 5000; BEGIN READ ONLY;
SELECT * FROM analytics.get_whatsapp_synthetic_test('<synthetic_test_id>');
SELECT 'deliveries', count(*), count(*) FILTER (WHERE synthetic_test_id IS NOT NULL) FROM analytics.alert_whatsapp_deliveries;
SELECT 'pending', count(*) FROM analytics.alert_whatsapp_deliveries WHERE status = 'PENDING';
SELECT 'enqueue_errors', count(*) FROM analytics.alert_whatsapp_enqueue_errors;
SELECT 'audit', action, actor_type, new_values ->> 'phone_masked' FROM admin.audit_events
 WHERE action LIKE 'ALERT_WHATSAPP_SYNTHETIC_TEST_%' ORDER BY occurred_at;
-- repeat the §1 "ahu" query and compare
ROLLBACK;
SQL
docker logs --since 30m ems-whatsapp-sender 2>&1 | grep -cE '\+[0-9]{8,}|EAA'      # expect 0 (no number, no token)
docker logs --since 30m ems-customer-api 2>&1 | grep -c 'WhatsApp webhook statuses'  # >= 1
```
Expected: state `ENQUEUED`, delivery status `SENT` then `DELIVERED` (`read` if opened), attempts **1**, a `wamid.…` id;
deliveries total 1 / synthetic 1; pending 0; enqueue_errors 0; audit `…_AUTHORISED` and `…_ENQUEUED` (WISEWATTS_STAFF,
masked number only); AHU hashes as in §1; the handset shows the message once.

## 7. Close-out — **S6** (immediately after §6, target ≤ 15 minutes after S3)

1. DB switch off (R1 of the first-controlled-send runbook, `changed_by_name = 'Staging synthetic WhatsApp test close-out'`).
2. Stop and remove the sender (R2 there).
3. Restore `app/whatsapp.env` from the newest `*.pre-allowlist` backup (state before S2: `SENDING_ENABLED=false`, no
   allowlist, no batch size), in place (`cat "$B" > /opt/ems-platform/app/whatsapp.env`), then `show_env`.
4. Close the test (clears the stored number; suppresses the delivery if it was still pending and not in flight):
```bash
q <<'SQL'
SET statement_timeout = 5000;
BEGIN;
SELECT * FROM analytics.close_whatsapp_synthetic_test(
  (SELECT portal_user_id FROM admin.portal_users WHERE username = 'admin_avinash'),
  'Staging synthetic WhatsApp test close-out (<approver>, <date>)');
COMMIT;
SQL
```
Expected: one row `synthetic_test_id | delivery_id | DELIVERED`. Then repeat §1 (expect: switch `f`, synthetic_open 0,
pending 0, no `ems-whatsapp-sender`, settings_on 0, recipients 0) and record the outcome in the docs.

## 8. Abort conditions and rollback

Abort (R1 switch off → R2 stop sender → close the test → restore env) immediately if:
- any delivery other than the one synthetic delivery appears, or the sender claims more than one row;
- `analytics.alert_whatsapp_enqueue_errors` grows; any rule shows WhatsApp settings enabled;
- the sender logs `idle`, a number or a token;
- the outcome is `FAILED` or ambiguous (`TIMEOUT_UNCONFIRMED`, `SEND_UNCONFIRMED`, `NO_MESSAGE_ID`).

A failed or ambiguous test is **not** retried: the delivery is single-use and a RETRY outcome is recorded as
`FAILED / RETRY_NOT_ALLOWED`. A second attempt needs a fresh S2 authorisation and fresh S3–S5 approvals.

Removing the capability (separately approved): `postgres/maintenance/335_alert_whatsapp_synthetic_test_rollback.sql`
(restores the 334 claim and 333 send-result bodies verbatim, deletes the synthetic delivery records, restores the NOT NULL
alert columns, drops the register and functions, deletes `WA-INTERNAL-SYNTHETIC-1`; audit events kept). Run it before any
334 rollback.
