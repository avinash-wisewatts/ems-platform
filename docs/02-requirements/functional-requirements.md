# Functional Requirements Catalogue

Status: CURRENT · Last reviewed: 2026-09-13 · Owner: Product
Source of truth: `ems-customer-requirements.md` v0.1 (archived), consolidated here.

> This is an initial catalogue. Priorities are a starting hypothesis. Items
> marked `PO-REVIEW` need product-owner confirmation. See
> [requirements-traceability.md](requirements-traceability.md) for the
> live-verified, MVP-authoritative status of every requirement below —
> several `PLANNED (Phase N)` references here predate the roadmap's v0.2
> re-sequencing into MVP-1..MVP-8 (see [../01-product/roadmap.md](../01-product/roadmap.md)).

See [README.md](README.md) for conventions (`Priority`, `Status`, `Source`).

## Foundation & platform boundary

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-001 | **Separate customer application.** Distinct from the Administration App. | — (product principle) | MUST | PRODUCT_OWNER, ARCHITECTURE | 8 | READY-FOR-DESIGN | PR #44 | See [ADR-006](../00-governance/decisions/ADR-006-ems-web-app-vs-admin-portal.md). |
| EMS-REQ-002 | **Analytics-API-only data access.** Never DB / TimescaleDB / Grafana / internal objects. | — | MUST | ARCHITECTURE | 7–8 | READY-FOR-DESIGN | Phase 7 | See [ADR-007](../00-governance/decisions/ADR-007-analytics-api-boundary.md). |
| EMS-REQ-003 | **No implementation identifiers exposed.** No device IDs, logical-point IDs, raw field names, table/column/SQL. | "What am I looking at?" | MUST | PRODUCT_OWNER, ARCHITECTURE | 8+ | READY-FOR-DESIGN | EMS-REQ-002 | Deep-link URLs may use opaque semantic IDs already surfaced by the API. |
| EMS-REQ-004 | **Shared authentication.** Reuse the existing signed session; no parallel auth system. | "Log me in once." | MUST | ARCHITECTURE | 8 | READY-FOR-DESIGN | — | Same-origin delivery so the cookie flows to `/api/v1`. |
| EMS-REQ-005 | **Server-side authorisation is authoritative.** Frontend checks gate UX only. | "Only show me what I'm allowed to see." | MUST | ARCHITECTURE | 7–8 | READY-FOR-DESIGN | — | 404-no-leak for inaccessible resources. |
| EMS-REQ-006 | **Independently deployable & rollbackable.** Without changing the Administration App, Grafana, DB, or energy. | — | MUST | PRODUCT_OWNER, ARCHITECTURE | 8 | READY-FOR-DESIGN | — | `/app` is a routing detail. |
| EMS-REQ-007 | **Grafana stays OPS/engineering.** Migrates only via Phase 17 per-workflow parity. | — | MUST | ARCHITECTURE, ROADMAP | 10–17 | READY-FOR-DESIGN | Phase 10 parity, Phase 17 | See [ADR-008](../00-governance/decisions/ADR-008-grafana-ops-role.md). |
| EMS-REQ-008 | **No Phase 7 contract change without an explicit architecture decision.** | — | MUST | ARCHITECTURE | 7+ | READY-FOR-DESIGN | — | |

## Navigation & context

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-010 | **Organisation / portfolio context.** Top of navigation. | "Which of my facilities?" | MUST | PRODUCT_OWNER, ROADMAP | 8–9 | READY-FOR-DESIGN | `GET /api/v1/sites` (LIVE) | Grouping/region open. |
| EMS-REQ-011 | **Site context & selection.** All site-scoped screens follow the selection. | "Take me to Radisson Blu." | MUST | PRODUCT_OWNER | 8–9 | PO-REVIEW | EMS-REQ-010 | Multi-site selection pattern still open. |
| EMS-REQ-012 | **Portfolio vs. site landing.** Multi-site users land at portfolio or a site; single-site users skip portfolio. | "Where do I start?" | MUST | PRODUCT_OWNER | 9 | Resolved — see Workshop Q61/Q62 | EMS-REQ-010 | Design supports both. |
| EMS-REQ-013 | **Semantic breadcrumb.** `Organisation ▸ Site ▸ Space/Asset ▸ Parameter`, clickable, no IDs. | "Where am I?" | MUST | ZEROWATT_TECHNICAL_REFERENCE, INFERENCE | 8–9 | READY-FOR-DESIGN | EMS-REQ-003 | The "no raw-tag overload" principle. |
| EMS-REQ-014 | **Spaces navigation.** Browse a site's spaces; open a space's environmental detail. | "What's the temperature in Banquet Hall 2?" | MUST | PRODUCT_OWNER, ARCHITECTURE | 9 | READY-FOR-DESIGN | "spaces for a site" endpoint (MVP-1); `/spaces/{id}/measurements` (LIVE) | Resolved: drill-down, not primary nav (Q51/Q99). |
| EMS-REQ-015 | **Assets navigation.** Browse a site's assets/systems; open an asset. | "Show me my chillers." | MUST | PRODUCT_OWNER, ARCHITECTURE | 9 | READY-FOR-DESIGN | "assets for a site" endpoint (MVP-1) | |
| EMS-REQ-016 | **Asset component tree.** Navigate `AHU-01 → Fan → Motor` via `asset_relationships`. | "What's this made of?" | SHOULD | ARCHITECTURE, ZEROWATT_TECHNICAL_REFERENCE | 9 | READY-FOR-DESIGN | Phases 2/9; asset-relationship read object | Deferred — see [ADR-013](../00-governance/decisions/ADR-013-deferred-asset-component-tree.md). |
| EMS-REQ-017 | **Spaces served by an asset / assets serving a space.** Bidirectional `asset_space_relationships`. | "What conditions this room?" | SHOULD | ARCHITECTURE | 9 | READY-FOR-DESIGN | Phases 2/9 | |
| EMS-REQ-018 | **Functional categories in navigation.** Group meters/assets (HVAC, Lighting, Process). | "Show me HVAC vs. Process." | SHOULD | ZEROWATT_TECHNICAL_REFERENCE, PRODUCT_OWNER | 10 | BLOCKED | PA-2 (still genuinely open) | No clean home in the frozen model yet. |
| EMS-REQ-019 | **Deep-linkable screens.** URLs encode semantic context for sharing/bookmarking. | "Send my colleague this exact view." | SHOULD | INFERENCE | 9+ | DRAFT | EMS-REQ-003 | Opaque semantic IDs only. |

## MONITOR — "How are we doing?"

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-020 | **Site Overview.** A single MONITOR screen per site with headline KPIs + a path to "why". | "How is this facility doing?" | MUST | PRODUCT_OWNER | MVP-3 | Resolved — see Workshop Q61/Q70 | EMS-REQ-021..025 | Landing page — see [ADR-004](../00-governance/decisions/ADR-004-site-overview-primary-destination.md). |
| EMS-REQ-021 | **Energy vs. expected/baseline.** Comparison to previous period; baseline once it exists. | "Is today's consumption normal?" | MUST | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-2 | READY-FOR-DESIGN | `energy/consumption` (LIVE); comparison (MVP-2) | |
| EMS-REQ-022 | **Current & peak demand vs. contracted.** Demand now, peak in period, contracted limit. | "Are we near our demand limit?" | MUST | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-2 | BLOCKED→MVP-2 | demand series via Phase 7 (planned) | Analytics layer verified LIVE; API+UI missing. |
| EMS-REQ-023 | **Environmental status roll-up.** Count/list of spaces in vs. out of comfort band. | "Are any rooms uncomfortable?" | MUST | PRODUCT_OWNER | MVP-1/3 | READY-FOR-DESIGN | `/spaces/{id}/measurements` (LIVE); site roll-up (planned) | |
| EMS-REQ-024 | **Data-quality / connectivity health.** A single honest signal: is the data trustworthy and current? | "Can I trust these numbers?" | MUST | PRODUCT_OWNER, ARCHITECTURE | MVP-4 | READY-FOR-DESIGN | `device_telemetry_state` via Phase 7 (planned) | Quality scaffolding exists. |
| EMS-REQ-025 | **Cost-to-date vs. budget.** Money view on the overview. | "What has this cost so far?" | SHOULD | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | Financial track | BLOCKED | PA-3; `config.tariffs` (verified: does not exist) | Only if tariffs are built. |
| EMS-REQ-026 | **Portfolio Overview.** Multi-site health tiles + "sites needing attention". | "Which site should I worry about?" | SHOULD | PRODUCT_OWNER | MVP-8 | Resolved (lowest priority) — Q63/Q64 | PA-6 | Cross-site aggregation surface undefined. |
| EMS-REQ-027 | **Period comparison.** Any headline metric shown against the equivalent prior period. | "Better or worse than last month?" | MUST | PRODUCT_OWNER | MVP-2 | READY-FOR-DESIGN | EMS-REQ-021 | |
| EMS-REQ-028 | **Notable-events strip.** Short list of period highlights. | "What happened today?" | SHOULD | INFERENCE, ZEROWATT_DEMO | MVP-2/3 | DRAFT | EMS-REQ-022, EMS-REQ-023 | Not "insights"; deterministic period facts. |

## INVESTIGATE — "Why is this happening?"

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-030 | **Progressive drill-down.** Time → system → asset → space → underlying measurement. | "Why did this number move?" | MUST | PRODUCT_OWNER | MVP-1..3 | PO-REVIEW | EMS-REQ-016/017 | The core INVESTIGATE loop. |
| EMS-REQ-031 | **Energy consumption trend + spike inspection.** Click a spike to zoom to its window. | "When did consumption deviate, and by how much?" | MUST | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-2 | READY-FOR-DESIGN | `energy/consumption` (LIVE) | Resolution ladder 1min–daily as supported. |
| EMS-REQ-032 | **Demand peak investigation.** Zoom to a peak; see contributing assets/systems. | "Why did demand peak, and what was running?" | SHOULD | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-2/Post-MVP | BLOCKED | demand series; contributing-equipment attribution | |
| EMS-REQ-033 | **Energy breakdown.** Split by functional category/system/meter role. | "Where is the energy going?" | SHOULD | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | 10 | BLOCKED | PA-2 | |
| EMS-REQ-034 | **Space environmental trend with comfort band.** Per-parameter trend; target overlay where present. | "Was the room too hot, and for how long?" | MUST | PRODUCT_OWNER, ARCHITECTURE | MVP-1 | READY-FOR-DESIGN | `/spaces/{id}/measurements` (LIVE); comfort targets (planned) | Dew point from persisted tier only. |
| EMS-REQ-035 | **Asset measurements (leaf view).** Contextual list/trend of an asset's parameters with attribution. | "Show me the actual readings." | SHOULD | ARCHITECTURE, ZEROWATT_TECHNICAL_REFERENCE | MVP-1/Post-MVP | DRAFT | asset-scoped measurements (planned) | Semantic attribution, not device IDs. |
| EMS-REQ-036 | **Curated correlations.** Pre-defined pairs (energy vs. outside temp; HVAC power vs. space temp). | "Does my energy track the weather?" | SHOULD | ZEROWATT_TECHNICAL_REFERENCE, INFERENCE | Post-MVP | DRAFT | PA-5 | **Curated only** — never free-form. |
| EMS-REQ-037 | **Trends (curated multi-series).** Several named semantic series on aligned timelines. | "How have these moved together?" | MUST | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-2 | READY-FOR-DESIGN | curated series catalogue | No tag browser. |
| EMS-REQ-038 | **Comparisons (like-for-like).** Periods, sites, spaces, or same-type assets. | "Is this better or worse than X?" | SHOULD | PRODUCT_OWNER | Post-MVP | DRAFT | cross-asset comparison views | Fairness rule: only within one `asset_type_id`. |

## Energy detail

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-040 | **Energy consumption workflow (parity with Grafana).** Numerically identical to existing dashboards. | "How much energy did we use?" | MUST | ROADMAP | MVP-2 | READY-FOR-DESIGN | Phase 10 parity gate | Grafana remains system of record until Phase 17 acceptance. |
| EMS-REQ-041 | **Demand workflow (parity).** Trend, peak, load-duration. | "What was our demand profile?" | MUST/SHOULD | ROADMAP | MVP-2 | BLOCKED→MVP-2 | demand via Phase 7 (planned) | |
| EMS-REQ-042 | **Multi-utility monitoring.** Energy plus water/gas/thermal on aligned timelines. | "Show energy and water together." | SHOULD | ZEROWATT_TECHNICAL_REFERENCE | Post-MVP | DRAFT | `water_measurements` wired to loaders (DDS Phase 3+) | |
| EMS-REQ-043 | **Power-quality analysis.** Voltage, current, PF, harmonics; imbalance highlighting. | "Is my supply healthy?" | SHOULD | ZEROWATT_TECHNICAL_REFERENCE | MVP-2 | DRAFT | high-res electrical params via Phase 7 | Phase labels shown as friendly `L1/L2/L3`. |
| EMS-REQ-044 | **Exact tariff costing.** Rate × consumption incl. time-of-day rates and demand charges. | "What did that cost, exactly?" | SHOULD/LATER | ZEROWATT_TECHNICAL_REFERENCE, PRODUCT_OWNER | Financial track | BLOCKED | PA-3; `config.tariffs`/`analytics.cost_values` | Rate model, not a billing engine. |
| EMS-REQ-045 | **Custom process KPIs.** e.g. energy per unit of production. | "What's our kWh per tonne?" | LATER | ZEROWATT_TECHNICAL_REFERENCE | Post-MVP | DRAFT | production data source (none today) | |
| EMS-REQ-046 | **Automatic running hours.** Computed from telemetry. | "How long did the compressor run?" | LATER | ZEROWATT_TECHNICAL_REFERENCE | — | DRAFT | derived-parameter calc; not scheduled | |
| EMS-REQ-047 | **Start-up detection.** Identify equipment starts and abnormal behaviour. | "Did the chiller short-cycle?" | LATER | ZEROWATT_TECHNICAL_REFERENCE | — | DRAFT | detection logic; not scheduled | |
| EMS-REQ-048 | **Shift-wise views.** Energy/production framed by shift context. | "How did the night shift do?" | LATER | ZEROWATT_TECHNICAL_REFERENCE | — | DRAFT | no shift-context model exists | |
| EMS-REQ-049 | **Live single-line / energy-flow view.** Visualise power flow and energy balance. | "Show power flowing through my site." | LATER | ZEROWATT_TECHNICAL_REFERENCE | — | DRAFT | real-time model | Significant; deferred. |

## Environment

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-050 | **Environmental measurements per space.** Temperature, humidity, dew point with quality. | "What are the conditions in this space?" | MUST | PRODUCT_OWNER, ARCHITECTURE | MVP-1 | READY-FOR-DESIGN | `/spaces/{id}/measurements` (LIVE) | DEW_POINT = persisted tier. |
| EMS-REQ-051 | **Site-wide environmental grid/map.** All spaces' current value for a parameter; in/out of band. | "Which rooms are out of comfort?" | MUST | PRODUCT_OWNER | MVP-1 | READY-FOR-DESIGN | site environmental roll-up (planned) | |
| EMS-REQ-052 | **Comfort band overlay.** Target/tolerance band on environmental trends. | "Was it within target?" | SHOULD | ARCHITECTURE | MVP-1/Post-MVP | DRAFT | `direction_of_good`/target metadata | |
| EMS-REQ-053 | **Additional environmental parameters.** CO₂, occupancy, pressure as wired. | "What about air quality?" | COULD | ARCHITECTURE, ZEROWATT_TECHNICAL_REFERENCE | Post-MVP | DRAFT | `space_points` for those parameters | |
| EMS-REQ-054 | **Environment ↔ energy correlation (curated).** e.g. HVAC energy vs. space temperature. | "Is HVAC working harder than it should?" | SHOULD | ZEROWATT_TECHNICAL_REFERENCE, INFERENCE | Post-MVP | DRAFT | PA-5 | |

## Assets & performance

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-060 | **Asset Overview.** Status, key parameters, component tree, spaces served, recent events. | "How is this chiller doing?" | MUST | PRODUCT_OWNER, ARCHITECTURE | MVP-1/Post-MVP | READY-FOR-DESIGN | EMS-REQ-015/016/017 | |
| EMS-REQ-061 | **Asset Performance / condition monitoring.** Runtime, vibration, temperatures, per-asset efficiency. | "Is this equipment degrading?" | SHOULD | ROADMAP, ZEROWATT_TECHNICAL_REFERENCE | Post-MVP | DRAFT | `asset_health` + derived params via Phase 7 | Motor domain first (DDS Phase 11). |
| EMS-REQ-062 | **Derived efficiency parameters (e.g. COP).** Consumed, never computed in-browser. | "What's the plant efficiency?" | SHOULD | ARCHITECTURE | Post-MVP | DRAFT | `parameter_calculations`/`derived_parameter_values` | |
| EMS-REQ-063 | **Baseline / expected-performance overlays.** "Compared to what?" bands. | "Is this normal for these conditions?" | SHOULD | ROADMAP | Post-MVP | DRAFT | baseline as `parameter_calculations` specialization | Probabilistic; bake-in before exposure. |
| EMS-REQ-064 | **Cross-asset comparison.** Assets sharing an `asset_type_id`. | "Which of my 5 AHUs is worst?" | SHOULD | ROADMAP, ARCHITECTURE | Post-MVP | DRAFT | cross-asset comparison views | Fairness rule enforced. |
| EMS-REQ-065 | **Operating envelope view.** Asset's operation against its normal envelope. | "Is it operating outside its normal range?" | COULD | ROADMAP | Post-MVP | DRAFT | EMS-REQ-063 | |

## Data quality & real-time

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-070 | **Consistent quality indicators.** `GOOD/GAP/ESTIMATED/INVALID/PARTIAL`; `null` renders nothing. | "How good is this reading?" | MUST | ARCHITECTURE, PRODUCT_OWNER | 8/MVP-4 | READY-FOR-DESIGN | — | Never invent a quality value the API didn't return. |
| EMS-REQ-071 | **No-data as a normal state.** Never an error. | "Why is this empty?" | MUST | ARCHITECTURE | 8 | READY-FOR-DESIGN | — | See [ADR-011](../00-governance/decisions/ADR-011-insufficient-data-not-healthy.md). |
| EMS-REQ-072 | **Graceful resolution degradation.** Fall back to a coarser tier with a note. | "Why only hourly here?" | SHOULD | INFERENCE, ARCHITECTURE | MVP-2/4 | DRAFT | — | Known staging commissioning gap. |
| EMS-REQ-073 | **Customer-facing connectivity / freshness view.** Live status, last-seen, communication health. | "Is anything offline?" | SHOULD | ROADMAP, ZEROWATT_TECHNICAL_REFERENCE | MVP-4 | DRAFT | `device_telemetry_state` via Phase 7 | Not the ops SQL playbook. |
| EMS-REQ-074 | **High-resolution + aggregated views.** Detailed and hourly/daily/weekly/monthly aggregation. | "Zoom into the second; zoom out to the month." | MUST | ZEROWATT_TECHNICAL_REFERENCE | MVP-1/2 | READY-FOR-DESIGN | resolution ladder; API resolution params | Clamped to API-supported resolutions. |

## Alerts

Fully specified at the product/UX level by the Q77/MVP-7 Product Decision
handoff (2026-09-14) — see
[ADR-016](../00-governance/decisions/ADR-016-q77-mvp7-basic-alerts.md).
Architecture decided 2026-09-14 — see
[ADR-017](../00-governance/decisions/ADR-017-mvp7-alert-architecture.md)
(evaluation mechanism, `Alert` domain model, single-source-of-truth
arrangement for the materiality rule). **`READY-FOR-DESIGN` where noted,
implemented 2026-09-14, staging validation pending** — see
[requirements-traceability.md §10](requirements-traceability.md) and
[docs/07-features/alerts/README.md](../07-features/alerts/README.md) for
exact status; Site-level Energy Attention only, Space/Asset alerts await a
separate condition decision. **2026-11-18: this MVP-7 Energy Attention
alert product is SUPERSEDED and to be retired** — see below.

**Customer-configurable alert rules (decided and implemented
2026-11-18; on staging, not production)** — [ADR-024](../00-governance/decisions/ADR-024-customer-configurable-alert-rules.md):
customer site administrators and WiseWatts `GLOBAL` `ADMIN` staff define
asset-level alert rules in the EMS Web App; those administrators,
customer operators and WiseWatts `GLOBAL` `OPERATOR` staff acknowledge
alerts; every authorised site user views
them; Email/WhatsApp are "Coming Soon" placeholders only. The new
experience **replaces MVP-7 Basic Alerts entirely**: the Energy Attention
alert UI, evaluator and job are retired and all legacy Energy Attention
alert records are deleted by the replacement release (`EMS-REQ-151`); no
legacy Alerts experience is retained. `EMS-REQ-082` is unblocked and
detailed by `EMS-REQ-140`–`EMS-REQ-152`; `EMS-REQ-117` and `-119` are
superseded; `EMS-REQ-084`, `-118`, `-120`–`-127` carry dated notes.
Rule-based alerts re-adopt the lifecycle, states, resilience,
immutability and recurrence rules of `EMS-REQ-118`, `-120`–`-124`
(retention: see `EMS-REQ-122`'s note).

> **2026-11-23 — WhatsApp notifications PRD (Draft 0.1), Proposed.** The
> Product Owner's PRD for real WhatsApp delivery to per-rule recipients is
> recorded in [alerts/whatsapp-notifications/](../07-features/alerts/whatsapp-notifications/README.md)
> and proposed as [ADR-026](../00-governance/decisions/ADR-026-whatsapp-alert-notifications.md).
> Not decided: `EMS-REQ-084`, `-145` and `-146` are unchanged until it is, and
> new requirement IDs will be allocated then. *2026-11-23:* Phase 1
> (configuration only) requirements `EMS-REQ-153`–`EMS-REQ-159` were allocated by
> the Product Owner (R11); delivery requirements stay unallocated until
> ADR-026 is Decided. **Note:** the planned Phase 1
> (staging-only configuration) would remove the WhatsApp "Coming Soon"
> option of `EMS-REQ-146` (decision D20). It must not be implemented until an
> authorising record amends `EMS-REQ-146` and ADR-024 §8–§9 (PR #186 review
> finding B1). That record is ADR-024 Amendment 2, **Decided 2026-11-23**. The
> WhatsApp part of `EMS-REQ-146` is superseded **once an approved Phase 1
> implementation is deployed to staging**; until then the deployed behaviour
> is unchanged.

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-080 | **View active & historical alerts.** Semantic subject, value vs. threshold, time, status. | "What's wrong right now?" | SHOULD | PRODUCT_OWNER, ZEROWATT_TECHNICAL_REFERENCE | MVP-7 | READY-FOR-DESIGN | no alert model/endpoint defined; ADR-016 | Alerts ≠ insights conceptually. "Severity" removed from this row's description 2026-09-14 — see the contradiction record below. Full lifecycle/state/content detail: `EMS-REQ-117`–`127`. 2026-11-18 (ADR-024 §11): met for rule-based alerts by the Active Alerts view and the Resolved/Ended history view (`EMS-REQ-152`). |
| EMS-REQ-081 | **Alert list/detail (no analytical deep link in MVP-7).** Alert detail shows full context (hierarchy, values, threshold) in place; it does not jump to the metric's own analytical screen. | "Show me what triggered this." | SHOULD | INFERENCE | MVP-7 | READY-FOR-DESIGN | EMS-REQ-080, EMS-REQ-124 | 2026-09-14: narrowed from the original "jump to the metric's screen" framing — ADR-016 decision 12 explicitly excludes analytical deep links from MVP-7 alerts. See the contradiction record below. |
| EMS-REQ-082 | **Self-configurable alert rules.** Customer site administrators (and WiseWatts `GLOBAL` `ADMIN` staff) define alert rules in the EMS Web App (Alerts → Create Alert). | "Alert me if the freezer goes above −18 °C." | SHOULD | ZEROWATT_TECHNICAL_REFERENCE, PRODUCT_OWNER | Alerts rules release (ADR-024) | READY-FOR-DESIGN | ADR-024; EMS-REQ-140–152 | 2026-11-18: **unblocked** — previously `LATER` / Post-MVP / `BLOCKED` on PA-4 with "config stays in Administration App per Q67". The Product Owner approved customer configuration in the EMS (ADR-024), superseding Q67 for alert configuration; PA-4 is resolved by audited server-side write functions (ADR-006 Amendment 2, ADR-007 Amendment 1). Automatic Attention alerts (ADR-016 decision 2) are unchanged. |
| EMS-REQ-083 | **Demand-approaching alerts.** Warn when demand nears the contracted limit. | "Are we about to exceed contracted demand?" | COULD | ZEROWATT_TECHNICAL_REFERENCE, INFERENCE | MVP-7 | BLOCKED | EMS-REQ-022, EMS-REQ-080; no contracted-demand threshold exists anywhere in the schema | Unaffected by ADR-016 — MVP-7 alerts fire only from Attention conditions that already exist (currently Energy only, ADR-010); a demand-proximity condition would need its own threshold/materiality decision first, then would flow through the same ADR-016 lifecycle. |
| EMS-REQ-084 | **Multi-channel notification.** Mobile / messaging / email delivery. | "Text me when it happens." | LATER | ZEROWATT_TECHNICAL_REFERENCE | Post-MVP | DRAFT | ADR-016 (email removed from MVP-7) | 2026-09-14: **email is no longer MVP scope** — ADR-016 supersedes the archived Q78 "email is turned on for MVP" statement; all channels (email included) are now deferred alongside SMS/WhatsApp/sharing, not partially landed. See the contradiction record below. 2026-11-18 (ADR-024 §9): Email and WhatsApp may be shown as **Coming Soon** options with stored preferences; still no outbound message, no integration, no delivery status — this requirement stays deferred. |
| EMS-REQ-117 | **Alert generation from Attention conditions.** Every qualifying Attention condition auto-generates an alert per affected context; no separate rule-selection layer; qualifies after 5 minutes continuously true, timed from first true observation, reset by any evaluation/data gap. | "Tell me when something needs attention, automatically." | SHOULD | PRODUCT_OWNER | MVP-7 | SUPERSEDED (ADR-024) | ADR-016 decision 2; depends on Architecture Question A (no evaluation mechanism exists) | No customer-visible pending state before qualification. **2026-11-18: superseded** — Attention-generated alerts are retired (ADR-024 §17, `EMS-REQ-151`); customer-defined rules (`EMS-REQ-140`) are the only source of alerts and re-adopt the 5-minute qualification. Formerly `READY-FOR-DESIGN` (implemented 2026-09-14). |
| EMS-REQ-118 | **Alert lifecycle states.** Active (condition true) → Resolved (continuously false for 1 minute, gap-reset) or Ended (two causes: configuration disabled/changed, or the condition was still true when data recovered from an unavailable-data gap — added 2026-09-15, see EMS-REQ-119) — Ended is never presented as Resolved. | "Is this still a problem?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-117, EMS-REQ-119; ADR-016 decisions 3, 4, 7 | 2026-11-18 (ADR-024 §4A, §8): rule-based alerts have only one Ended cause, `CONFIGURATION_CHANGED`; a data gap never ends them (`EMS-REQ-150`). The second cause (data gap) belonged only to the retired Energy Attention alerts. Acknowledgement is not a state. |
| EMS-REQ-119 | **Data-gap handling.** An Active alert whose data becomes unavailable stays Active ("Unable to evaluate — data unavailable"), not auto-resolved; on data recovery, a still-true condition requires a fresh 5-minute qualification before a new alert is generated. | "What happens if the sensor drops out?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-118; ADR-016 decision 4 | **2026-11-18: superseded** — described only the retired Energy Attention alerts ([ADR-024](../00-governance/decisions/ADR-024-customer-configurable-alert-rules.md) §17); replaced by `EMS-REQ-150` (§4A). Formerly `READY-FOR-DESIGN`. For rule-based alerts the Active occurrence stays Active **and keeps its acknowledgement** through a data gap; evaluation resumes on valid data; the same occurrence continues if still true and is Resolved only when confirmed clear — never Ended `DATA_UNAVAILABLE` (`EMS-REQ-150`). |
| EMS-REQ-120 | **Configuration-change transitions.** Disabling a condition Ends its Active alert; changing threshold/scope Ends the existing alert and requires fresh 5-minute qualification under the new configuration with a new alert identity; simultaneous clear+change classifies as Ended, not Resolved; a change with no Active alert takes effect immediately with no transition record. | "What happens to an active alert if the admin changes the rule?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-118; ADR-016 decision 8; ADR-024 §8 | 2026-11-18: the former dependency "config stays in Administration App per Q67" is superseded for alert rules — customer site administrators and WiseWatts `GLOBAL` `ADMIN` staff edit, disable and soft-delete rules in the EMS (ADR-024); each ends an Active occurrence `CONFIGURATION_CHANGED` and never erases history. |
| EMS-REQ-121 | **Restart and persistence-failure resilience.** Active/Resolved/Ended records survive restart/deployment without loss or duplication (in-progress timers reset); a persistence failure at qualification retries for up to 30 minutes preserving original trigger info, then discards with an operational record if still unsuccessful — never exposed as a customer-visible alert. | "Will I lose alert history if the system restarts?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-117; ADR-016 decisions 5-6; ADR-017 (evaluation mechanism) | 2026-09-14: mechanism decided (TimescaleDB background job, ADR-017) — restart-survival follows from the job pattern's own persistence. Exact candidate-tracking design and how the 30-minute per-occurrence retry composes with the job's own retry semantics remain implementation-design questions (ADR-017 "Remaining unresolved"). |
| EMS-REQ-122 | **Historical immutability and retention.** Historical alert records never change after the fact; Resolved/Ended alerts remain customer-visible for 90 days from resolution/ending; Active alerts remain visible indefinitely while true. | "How long can I see past alerts?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-118; ADR-016 decision 9; depends on Architecture Question B (no Alert entity exists) | 2026-11-18 (ADR-024): immutability is re-adopted for rule-based alerts, whose history must be preserved (including after a rule's soft deletion). **Retention decided 2026-11-18: 90 days** for Resolved/Ended rule-based occurrences (ADR-024 §8); Active occurrences are kept while Active. Legacy Energy Attention records are deleted outright by the replacement release (`EMS-REQ-151`), not aged out. |
| EMS-REQ-123 | **Recurrence tracking.** A recurrence shares exact context + condition/metric + threshold/reference identity (a configuration change creates a new identity); alert detail shows "Previous occurrences: N" / "Most recent: <time>" (by triggered time), limited to the 90-day retained window, unvaried by status, no per-occurrence list. | "Has this happened before?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-122; ADR-016 decision 10 | 2026-11-18: for **rule-based** alerts (ADR-024 Amendment 1, D-2) recurrence identity is the rule (stable rule ID, all versions) — a configuration change no longer starts a new identity. |
| EMS-REQ-124 | **Alert content and detail view.** Existing EMS terminology/number formatting only; list shows condition + context + triggered time; detail adds hierarchy context, current state, trigger/latest/resolution values, threshold/reference, previous occurrences (Ended alerts add ended time + reason); never exposes device IDs, point IDs, or other internal identifiers. | "What exactly triggered, and where?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-118, EMS-REQ-123; ADR-016 decision 11 | |
| EMS-REQ-125 | **Alert navigation and delivery — in-product only.** Header indicator shows the count of currently Active alerts scoped to the selected Site/context (visible with no number at zero; no count with no context selected); dedicated Alerts area lists Active/Resolved/Ended; no email/SMS/WhatsApp/sharing; no analytical deep links. | "Where do I see my alerts?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-080; ADR-016 decisions 1, 12 | Supersedes the archived Q78 "in-product + email" statement — see the contradiction record below. 2026-11-18 (ADR-024 §9): delivery is still in-product only; the rule form may show Email/WhatsApp as **Coming Soon** placeholders (`EMS-REQ-146`), which send nothing. The header indicator and Alerts area are reused for rule-based alerts only (ADR-024 §11). |
| EMS-REQ-126 | **Filtering and ordering.** Cascading Site→Space→Asset filters; single-select Condition/Metric filter; date filter keyed to the status-appropriate timestamp with 90-day defaults; explicit "Apply filters"/"Clear filters"; infinite scroll; ordering by existing Attention materiality then recency, unchanged by filters, never exposed as a new severity taxonomy. | "Can I find the alert I'm looking for?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | EMS-REQ-080; ADR-016 decision 13 | 2026-11-18: the Attention-condition filter and materiality ordering are retired with the Energy Attention alerts (ADR-024 §17); filtering for the replacement Alerts UI is to be specified with it. |
| EMS-REQ-127 | **Authorization.** Alert visibility follows existing EMS authorization; no alert-specific recipient configuration or new Admin role. ~~Configuration remains exclusively in the Administration App.~~ **Superseded 2026-11-18 (ADR-024):** rule configuration is in the EMS Web App for customer site administrators and WiseWatts `GLOBAL` `ADMIN` staff; acknowledgement for those administrators, customer operators and WiseWatts `GLOBAL` `OPERATOR` staff — see `EMS-REQ-147`. | "Who can see or configure alerts?" | SHOULD | PRODUCT_OWNER | MVP-7 | READY-FOR-DESIGN | ~~Q67~~ (superseded for alerts); ADR-016 decision 14 (superseded by ADR-024 §1–§2); ADR-017 (verified against `_require_portal_user`/three-role scope model) | Space/Asset-level Attention is product-specified (Q99/Q100, "where supported") but not yet built — MVP-3 explicitly narrowed its own increment to Site-level Energy only (commit `19c09d7`). A sequencing dependency, not a contradiction: MVP-7 alerts are Site-level-Energy-only until that extension is built. See `requirements-traceability.md` §3/§9. |
| EMS-REQ-140 | **Alert rule list.** Alerts → Create Alert subtab lists the selected site's non-deleted rules: Name, Asset, Parameter, Value/condition, Enabled/disabled toggle, Edit and Delete; plus a Create New Alert action. | "Which alerts have we set up for this site?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-082, EMS-REQ-147; ADR-024 §1–§3 | Every authorised site user may view; toggle/Edit/Delete/Create are shown only to users who may configure (customer site administrators, WiseWatts `GLOBAL` `ADMIN` staff) — UX only, enforced server-side. At most 25 active rules per site (`EMS-REQ-149`). |
| EMS-REQ-141 | **Rule definition — asset and parameter.** Select an asset of the site, then a parameter dynamically limited to the parameters available for that asset; every rule has a name. | "Alert me about this machine's temperature." | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-140; Analytics catalogue (`analytics.get_portal_analytics_catalog`, ADR-018 `asset_points`); ADR-024 §3 | The server validates that the asset belongs to the site and the parameter is available for that asset; no internal identifiers shown. |
| EMS-REQ-142 | **Rule condition and comparison.** Greater than, less than, or equal to; compared against a fixed value (first increment) or the mean over a configurable time window (later increment). "Equal to" requires an explicitly entered tolerance (≥ 0) in the selected parameter's unit — no default, silent or pre-filled; "equal to" is not offered for cumulative counters (energy registers, pulse counts) in the initial release. | "Tell me when frequency is 50 Hz ± 0.1." | SHOULD | PRODUCT_OWNER | Alerts rules release (fixed value); later increment (mean) | READY-FOR-DESIGN | EMS-REQ-141; ADR-024 §3, §5, §12, "Equality tolerance" | Decided 2026-11-18 (resolves former T-2). Exact cumulative-counter eligibility source is a Phase 1 detail. |
| EMS-REQ-143 | **Rule schedule.** A daily time range plus every day or selected weekdays, in the site's timezone. Outside the schedule no new occurrence is created; when the schedule closes, an Active occurrence stays Active until its condition resolves. | "Only watch the cold room during opening hours." | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-141; `metadata.sites.timezone`; ADR-024 §3, §6 | Schedule close never resolves or ends an alert. |
| EMS-REQ-144 | **Acknowledgement.** Customer site administrators, customer operators and WiseWatts `GLOBAL` `ADMIN` and `GLOBAL` `OPERATOR` staff may acknowledge an Active alert from the Active Alerts list or detail; who and when are recorded and shown. Acknowledgement is not resolution — the alert stays Active until its condition resolves (Resolved) or a rule configuration change ends it (Ended); telemetry unavailability never removes it from a rule-based alert (`EMS-REQ-150`). | "Has someone already seen this?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-118, EMS-REQ-147, EMS-REQ-148, EMS-REQ-150; ADR-024 §7 | Supersedes ADR-016 decision 15. Applies to every Active alert — all alerts are rule-based once the Energy Attention alerts are retired (`EMS-REQ-151`). No snooze/dismiss/assign. |
| EMS-REQ-145 | **Reminder frequency.** A rule may carry a reminder frequency; reminders would repeat while an occurrence is Active and unacknowledged, and acknowledgement stops them. In this release no reminder is delivered; the UI must not imply that reminders are being sent. | "Keep reminding us until someone looks." | SHOULD | PRODUCT_OWNER | Alerts rules release (stored only); reminder delivery later | READY-FOR-DESIGN | EMS-REQ-144, EMS-REQ-146, EMS-REQ-084; ADR-024 §10 | Reminder generation depends on a delivery channel (later phase). |
| EMS-REQ-146 | **Delivery options — Coming Soon.** Email and WhatsApp appear in the rule form marked **Coming Soon**; the selection may be stored. No outbound message, integration, delivery status or success indication. | "Can I get this by WhatsApp?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-084, EMS-REQ-125; ADR-024 §9 | Actual delivery remains `EMS-REQ-084` (deferred). 2026-11-23: ADR-024 Amendment 2 (Decided) removes the WhatsApp Coming Soon option and retires its stored preference when the approved Phase 1 is deployed (staging only); Email is unchanged. |
| EMS-REQ-147 | **Rule and acknowledgement permissions.** Configure (create, edit, enable/disable, delete) = customer site administrators (`ADMIN` with site access) and WiseWatts `GLOBAL` `ADMIN` staff (any customer site, no additional support authorisation for now), via a new dedicated permission; acknowledge = those administrators, customer operators and WiseWatts `GLOBAL` `OPERATOR` staff (`alert.acknowledge`) — operators cannot configure; view rules and alerts = every authorised site user. Enforced at the API route and in the database function; `dashboard.view` alone is never sufficient for a write. | "Who can change our alerts?" | MUST (of this release) | PRODUCT_OWNER, ARCHITECTURE | Alerts rules release | READY-FOR-DESIGN | ADR-024 §2, §14–§15; ADR-007 Amendment 1; ADR-023 decision 4 | Frontend checks are UX-only. A WiseWatts `GLOBAL` `VIEWER` is read-only (view only); a `GLOBAL` `OPERATOR` acknowledges on any customer site but cannot configure (decided 2026-11-18). |
| EMS-REQ-148 | **Audited, transactional writes.** Rule create, edit, enable, disable, delete and every acknowledgement write one `admin.audit_events` row (actual acting user, role, **actor type — customer user or WiseWatts staff**, organisation, site, entity, action, previous/new values, result) in the same transaction as the change, through SECURITY DEFINER functions only — never a direct frontend database write. Actor type is derived server-side from the actor's access scope. | "Who changed this rule, and was it us or WiseWatts?" | MUST (of this release) | PRODUCT_OWNER, ARCHITECTURE | Alerts rules release | READY-FOR-DESIGN | ADR-024 §14, §16; `admin.write_audit_event` | Unlike the Reports-export precedent, no alert write may skip auditing. Column vs. required field for actor type is a Phase 1 detail. |
| EMS-REQ-149 | **Rule lifecycle, history and evaluator limits.** Edit, disable or delete ends an Active occurrence with `CONFIGURATION_CHANGED`; disable stops new occurrences; delete is soft — the rule leaves configuration and evaluation, its historical occurrences remain (name, asset, parameter, condition, values) for the normal 90-day retention. At most **25 active (enabled, non-deleted) rules per site**, enforced server-side, subject to staging performance validation. Evaluation is bounded, set-based and monitored, and passes staging performance checks before release. | "If I delete a rule, do I lose its history?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-120, EMS-REQ-122; ADR-024 §8, §13 | Limit decided 2026-11-18 (resolves former T-4 in part). 2026-11-18 ADR-024 Amendment 1: 5-minute qualification / 1-minute resolution carry a 2-second run-jitter grace (D-1); previous occurrences count the same rule across all versions, unaffected by edit / disable / re-enable / delete (D-2) — migration 327. |
| EMS-REQ-150 | **Telemetry unavailable (rule-based alerts).** An Active rule-based alert whose telemetry becomes unavailable stays Active, keeps its acknowledgement and shows "Unable to evaluate — data unavailable"; evaluation resumes when valid data returns; the same occurrence continues if the condition is still true; it is Resolved only when the condition is confirmed clear (continuously false for 1 minute on valid data). Never Ended `DATA_UNAVAILABLE`. | "If the sensor drops out, do we lose the acknowledgement?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-119, EMS-REQ-144; ADR-024 §4A | Resolves former T-1. Supersedes `EMS-REQ-119`. |
| EMS-REQ-152 | **Resolved/Ended history view.** The Alerts area includes a read-only Resolved/Ended history for the selected site alongside Active Alerts and Create Alert: rule-based occurrences Resolved or Ended within the last 90 days, with name, asset, parameter, condition, threshold/value, triggered and resolved/ended times, Ended reason and acknowledgement (who, when). Occurrences of soft-deleted rules remain listed with their recorded name and condition. No legacy Energy Attention alerts appear. | "What alerted last week, and who saw it?" | SHOULD | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-080, EMS-REQ-122, EMS-REQ-149; ADR-024 §8, §11 | Decided 2026-11-18. Visible to every authorised site user. Filtering for this view is a Phase 1 UX detail. |
| EMS-REQ-153 | **WhatsApp configuration per rule.** Each alert rule has its own WhatsApp on/off setting and 1–10 recipient phone numbers (E.164), stored separately from the rule. Off by default. | "Send this alert to these numbers." | SHOULD | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-1, -2, -3, -5. |
| EMS-REQ-154 | **Per-number opt-in confirmation.** Each new or changed number needs an explicit administrator confirmation that the recipient opted in, recording the confirmer, the time and the approved wording version (versioned register, R6). | "Has this person agreed?" | SHOULD | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-5, -17. |
| EMS-REQ-155 | **Configurer-only visibility.** Only `alert.configure` holders (customer site ADMIN, GLOBAL ADMIN) see or edit WhatsApp configuration; other roles see no number, count or indicator; designated report automation accounts are refused (R5). | "Who can see these numbers?" | MUST (of this phase) | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-4, -16. |
| EMS-REQ-156 | **Lifecycle isolation.** WhatsApp saves never alter alert occurrences, timers, acknowledgements or rule versions; operational rule edits still behave as ADR-024 §8. | "Will changing recipients reset my alert?" | MUST (of this phase) | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-7, -8, -9, -14. |
| EMS-REQ-157 | **Legacy Coming Soon WhatsApp option retired.** The option is removed from the rule form and its stored preference is forced false and never sends; Email stays Coming Soon. | — | SHOULD | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-9, -11. |
| EMS-REQ-158 | **Audited configuration changes.** Every effective configuration and consent change writes one audit row in the same transaction, with no phone number (subject to legal review L-2). | "Who changed the recipients?" | MUST (of this phase) | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-6, -12. |
| EMS-REQ-159 | **No sending in Phase 1; test numbers on staging.** No WhatsApp message is sent; on staging only WiseWatts-controlled test numbers are entered (procedural; the allow-list R8 is out of Phase 1). | — | MUST (of this phase) | PRODUCT_OWNER | WhatsApp Phase 1 (staging only) | READY-FOR-DESIGN | ADR-024 Amendment 2; ADR-026 (Proposed) | Allocated 2026-11-23 by the Product Owner (R11). Phase 1 configuration only; sends nothing. Plan: alerts/whatsapp-notifications/phase-1-plan.md. Acceptance: P1-AC-10, -15. |
| EMS-REQ-151 | **Legacy Energy Attention alert retirement.** The replacement release retires the MVP-7 Alerts UI, the ±15% Energy Attention alert evaluator and its scheduled job, and deletes all legacy Energy Attention alert records (and their evaluation candidates); no legacy Alerts experience is retained. One migration, explicitly scoped `staging|production|test`, retires the evaluator first (so nothing can recreate the records), deletes legacy rows only (never a rule-based alert; aborts on any row it cannot classify), prevents legacy-shaped rows from reappearing, and records the outcome and per-table/per-state deletion counts durably and in each environment's release record. Staging: in the replacement release. Production: automatically within the separately approved production deployment of the replacement, never ahead of it. | "What happens to our old alerts?" | MUST (of this release) | PRODUCT_OWNER | Alerts rules release | READY-FOR-DESIGN | EMS-REQ-140–150; ADR-024 §17–§20 | Not executed. The ADR-010 Energy Attention display (Site Overview, Main Dashboard, Site Performance Report) is not retired. Deletion is irreversible. |

> **Contradiction resolved (2026-11-18)** — Alerts configuration,
> acknowledgement and delivery, per
> [source-of-truth.md](../00-governance/source-of-truth.md)'s recording
> format and [ADR-024](../00-governance/decisions/ADR-024-customer-configurable-alert-rules.md):
>
> **CURRENT IMPLEMENTATION:** MVP-7 automatic Energy Attention alerts are
> implemented and running on staging; no rule, acknowledgement or
> delivery-placeholder code exists.
>
> **HISTORICAL / DOCUMENTED EXPECTATION:** `EMS-REQ-082` `BLOCKED` with
> "config stays in Administration App per Q67"; `EMS-REQ-120` / `-127`
> "configuration remains exclusively in the Administration App"; ADR-016
> decision 15 "no acknowledgement"; `EMS-REQ-125` "no email/SMS/WhatsApp".
>
> **CHANGE:** Product Owner decision 2026-11-18 (ADR-024), including the
> final scope amendment that **replaces MVP-7 Basic Alerts entirely**
> (`EMS-REQ-117`/`-119` superseded, legacy retirement `EMS-REQ-151`): rule
> configuration moves into the EMS Web App for customer site administrators and
> WiseWatts `GLOBAL` `ADMIN` staff; acknowledgement is added for those
> administrators, customer operators and WiseWatts `GLOBAL` `OPERATOR` staff and is distinct from resolution; Email/WhatsApp appear only as Coming Soon
> placeholders. The Alerts UI has Active Alerts, Create Alert and
> Resolved/Ended history (90-day retention). Rows updated in place with
> dated notes; new rows `EMS-REQ-140`–`EMS-REQ-152`.
>
> **VERIFICATION:** documents and code inspected on `origin/staging`
> `8abd023`, 2026-11-18; staging state verified read-only the same day
> ([alerts/README.md](../07-features/alerts/README.md#staging-baseline-2026-11-18)).

> **Contradiction resolved (2026-09-14)** — three Alerts rows corrected per
> [source-of-truth.md](../00-governance/source-of-truth.md)'s recording
> format, following the Q77/MVP-7 discovery handoff and
> [ADR-016](../00-governance/decisions/ADR-016-q77-mvp7-basic-alerts.md):
>
> **CURRENT IMPLEMENTATION:** no code exists for any Alerts row; this is a
> documentation-only correction of decided scope.
>
> **HISTORICAL / DOCUMENTED EXPECTATION:**
> 1. `EMS-REQ-080` described alerts as showing "severity."
> 2. `EMS-REQ-081` described "alert → context navigation... jump to the
>    metric's screen at the relevant time."
> 3. `EMS-REQ-084`'s Notes read "Email is MVP (Q78); other channels
>    deferred."
>
> **CHANGE:** (1) ADR-016 decision 13 uses Attention materiality for
> ordering only and explicitly rejects exposing it as a new
> High/Medium/Low severity taxonomy — "severity" removed from
> `EMS-REQ-080`'s description. (2) ADR-016 decision 12 explicitly excludes
> analytical deep links from an alert to other screens in MVP-7 —
> `EMS-REQ-081` retitled to describe in-place detail content instead of
> navigation to the metric's own screen. (3) ADR-016's source-of-truth
> correction supersedes the archived Q78 "email notifications are turned on
> for MVP" statement — email is now fully out of MVP-7 scope, not partially
> landed; `EMS-REQ-084`'s Notes corrected accordingly.
>
> **VERIFICATION:** confirmed directly against the Q77/MVP-7 discovery
> handoff text (§1, §12/§36, §48 in ADR-016's Decision section) transferred
> into this session 2026-09-14; no inference was required.

## Reporting

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-090 | **Report catalogue + viewer.** Templated reports with preview. | "Give me the monthly energy report." | SHOULD | ROADMAP, ZEROWATT_TECHNICAL_REFERENCE | MVP-6 | READY-FOR-DESIGN | report-definition storage; reads only via Phase 7 | 2026-09-14: catalogue decided as exactly one report type (Site Performance Report) — see [EMS-REQ-110](#site-performance-report)/[ADR-015](../00-governance/decisions/ADR-015-q76-site-performance-report.md). "Report-definition storage" dependency does not apply to this report — it is composed live from existing endpoints, not stored. |
| EMS-REQ-091 | **Familiar report formats.** PDF and Excel. | "In the format finance expects." | SHOULD | ZEROWATT_TECHNICAL_REFERENCE, PRODUCT_OWNER | MVP-6 | PARTIALLY READY-FOR-DESIGN | PDF decided 2026-09-14 for the Site Performance Report ([EMS-REQ-114](#site-performance-report)); Excel remains undecided | Report (Q76) output format. PDF is now decided, for this one report type only — see [ADR-015](../00-governance/decisions/ADR-015-q76-site-performance-report.md). Excel is not addressed by that decision and stays `BLOCKED`. See the contradiction record below for why this row's title changed, and `EMS-REQ-096`/[ADR-014](../00-governance/decisions/ADR-014-q75-export-scope-and-behavior.md) for the distinct Export (Q75) format (CSV). |
| EMS-REQ-092 | **Scheduled report generation & delivery.** Runs unattended on a schedule. | "Send it automatically every month." | SHOULD | ROADMAP | MVP-6/Post-MVP | DRAFT | existing job-scheduling conventions | Not MVP per Q76 (no scheduling in MVP). Confirmed unaffected 2026-09-14 — the Site Performance Report has no scheduling/email/history ([EMS-REQ-115](#site-performance-report)). |
| EMS-REQ-093 | **Report figures traceable to on-screen numbers.** Matches Phase 10 parity. | "Does the report match the dashboard?" | MUST (of reporting) | ROADMAP | MVP-6 | READY-FOR-DESIGN | Phase 10 parity | 2026-09-14: satisfied by construction for the Site Performance Report — it reuses `SiteOverview.tsx`'s own data-fetching functions rather than a second computation path. See [ADR-015](../00-governance/decisions/ADR-015-q76-site-performance-report.md) Rationale. |

> **Contradiction resolved (2026-09-14)** — `EMS-REQ-091`'s title, per
> [source-of-truth.md](../00-governance/source-of-truth.md)'s recording
> format:
>
> **CURRENT IMPLEMENTATION:** `EMS-REQ-091`'s title reads "Familiar report
> formats" and its row describes Q76's (Reporting) output format only,
> which remains `BLOCKED`/undecided.
>
> **HISTORICAL / DOCUMENTED EXPECTATION:** this row was originally titled
> "Familiar export formats" — wording that, read on its own, could be
> mistaken for specifying Q75's (Export) raw-data file format, even though
> the row's own Notes column already said "Q76 gives shape only" and the
> row sits under the "Reporting" heading, not a separate Export one (which
> did not yet exist).
>
> **CHANGE:** the MVP-6 Product Decision Workshop (2026-09-14) decided
> Q75's Export format is CSV (`EMS-REQ-096`,
> [ADR-014](../00-governance/decisions/ADR-014-q75-export-scope-and-behavior.md)).
> Because that is a different, now-decided format from Q76's still-open
> Report format, `EMS-REQ-091`'s title was corrected from "export" to
> "report" so it no longer reads as if it named the Export format. No
> status, priority, or decision content in the row changed — only the two
> words in its title.
>
> **VERIFICATION:** confirmed by re-reading `EMS-REQ-091`'s own
> pre-existing Notes column ("specific formats undecided (Q76 gives shape
> only)") and Workshop baseline §108
> (`docs/99-archive/superseded-product/ems-product-owner-workshop-baseline.md`):
> *"Report = communicate the important story; Export = provide the
> underlying data"* — both already establish this row was always about
> Reporting, not Export; the title alone was misleading.

## Export

Decided by the MVP-6 Product Decision Workshop (2026-09-14) — see
[ADR-014](../00-governance/decisions/ADR-014-q75-export-scope-and-behavior.md)
for full context, rationale, and evidence. Distinct from Reporting above
per Q76's own framing: *"Report = communicate the important story; Export
= provide the underlying data."* **`READY-FOR-DESIGN`** — per this
document's own Status convention (`READY-FOR-DESIGN` = "agreed enough to
design against", [README.md](README.md#conventions)); this Status column
tracks decision readiness, not implementation, per
[requirements-traceability.md](requirements-traceability.md) (the
implementation-status-authoritative view).
>
> **Implementation note (2026-09-15):** a first increment had code — a
> contextual CSV export of the Energy Consumption figure
> (`web/src/energy/energyExportCsv.ts`, wired into `EnergyOverview.tsx`),
> covering `EMS-REQ-094`/`095`/`096`/`099` for the Energy screen only. No
> other row below has any implementation: Demand/Power Quality export,
> the dedicated Export area (`EMS-REQ-098`), and size-tiered/background
> delivery (`EMS-REQ-097`) remain uncoded. See
> [requirements-traceability.md §11](requirements-traceability.md#11-status-update-2026-09-15--q75-increment-1-energy-contextual-csv-export-implemented-not-deployed)
> for the full record. Not deployed to staging or production.
>
> **Correction (2026-09-15, later the same day):** the increment note
> above described a single period-summary row per export. This
> interpretation of `EMS-REQ-094` is **superseded** by a Product Owner
> decision recorded in
> [ADR-014's dated amendment](../00-governance/decisions/ADR-014-q75-export-scope-and-behavior.md#amendment-2026-09-15--decision-1-narrowed-energy-chart-series-now-in-scope):
> for the Energy contextual export, "the on-screen aggregated analytical
> figure" in `EMS-REQ-094`'s own description below includes the Energy
> Trend chart's own already-displayed, already-aggregated per-bucket
> series (`current.series` — `bucket_start`/`import_kwh`, at the
> response-level resolution) — this is distinct from, and `EMS-REQ-094`'s
> exclusion of "the underlying raw time-series" still means, genuinely raw
> sub-interval telemetry, which remains out of scope. `EMS-REQ-094`'s
> table text below is intentionally left unedited (historical record of
> the 2026-09-14 decision); this note is the correction. See
> [requirements-traceability.md §12](requirements-traceability.md#12-status-update-2026-09-15--q75-energy-chart-data-export-decided-correcting-increment-1)
> for the full record.

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-094 | **Export content — aggregated figures, not raw series.** The on-screen aggregated analytical figure (e.g. period total, peak demand, PF/THD summary), not the underlying raw time-series. | "Give me the numbers I'm looking at." | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decision 1 | Narrows Q75's original "relevant measurements" wording — see ADR-014 Rationale. |
| EMS-REQ-095 | **Export context fields.** Site/hierarchy context, selected time range, comparison/baseline basis (where the metric has one), metric name and unit, and data-quality/freshness information where relevant to interpreting the figure. | "What am I looking at, and can I trust it?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decisions 2-3, 8 | Comparison/baseline fields mirror exactly what's shown on-screen, including any displayed difference — not a separately-computed comparison. |
| EMS-REQ-096 | **Export format — CSV.** | "What file do I get?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decision 4 | Distinct from Report format (EMS-REQ-091), which remains `BLOCKED`/undecided. |
| EMS-REQ-097 | **Export delivery — size-tiered.** Immediate download for smaller exports; background generation for larger exports. | "How do I get a big export?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decision 5 | The two-tier delivery *model* is agreed enough to design against; the specific size/row/byte threshold between the tiers is not decided — deliberately not invented (see ADR-014 decision 5). |
| EMS-REQ-098 | **Export availability — contextual and dedicated.** Available from relevant analytical screens (Energy, Demand, Power Quality, etc.) in context, and through a dedicated Export area. The dedicated area supports multi-metric export across Energy, Demand, and Power Quality together; the contextual path is single-screen. | "Where do I export from?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decisions 6-7 | |
| EMS-REQ-099 | **Export time range, hierarchy scoping, and data completeness.** Selectable time range is bounded by the site's actual min/max data-available dates. Contextual export follows the hierarchy level currently being viewed (Site/Space/Asset); the dedicated Export area lets the customer select the desired hierarchy level. Data gaps within the range retain their applicable data-quality/freshness state rather than being omitted; a metric with no usable data is still represented, with its applicable data-quality state and no fabricated value. | "Can I trust the range, and what happens with gaps?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q75; ADR-014 decisions 9-12; ADR-011 (no-data ≠ fabricated value, same discipline extended here) | |

## Site Performance Report

Decided and implemented, not yet deployed, per the Q76 Product Decision
Workshop (2026-09-14) — see
[ADR-015](../00-governance/decisions/ADR-015-q76-site-performance-report.md)
for full context, rationale, gap resolutions, and evidence. IDs start at
`110`, not `100`, because `100`–`109` belong to
[non-functional-requirements.md](non-functional-requirements.md) in this
shared `EMS-REQ` numbering space.

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-110 | **Report catalogue — one type.** Exactly one report type for MVP-6: the Site Performance Report. Reports area only — no contextual generation from other screens. | "What reports can I generate?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (catalogue, access) | |
| EMS-REQ-111 | **Report configuration.** Hierarchy context (Site/Space/Asset) and reporting period: predefined current-calendar Weekly/Monthly/Quarterly/Yearly, or Custom (any dates). | "Which site/space/asset, and what period?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (configuration inputs); ADR-015 gap resolutions 1-3 | Custom period does not enforce a data-availability bound — no such API exists (ADR-015 gap resolution 2). Predefined periods are a new calendar-aligned concept, distinct from the existing `TimeRangePicker` rolling-window presets (ADR-015 gap resolution 3). |
| EMS-REQ-112 | **In-app generation.** Generated on demand, in-app. Title: "Performance Report — [context name]". | "Show me the report." | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (generation, title) | |
| EMS-REQ-113 | **Report structure.** Overall Site Health/Status → Attention/Exceptions → Energy Performance → Maximum Demand → Power Quality → Investigation paths, in that order — the same structure and order as `SiteOverview.tsx` (ADR-003/ADR-004). Only existing EMS metrics, comparisons/baselines, and deterministic rules — no new analytics, thresholds, metrics, or AI/LLM narrative reasoning. Per-domain `Data unavailable` states are preserved; one domain's absence never blocks the others. No overall report status beyond the existing three-state Site Health signal. | "What does the report contain, and can I trust it?" | MUST (of this report) | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (report structure, data rules, no overall status); ADR-015 gap resolutions 1, 6 | Report content is always the selected Site's own data — Space/Asset hierarchy selection changes the title and Investigation-section target only, never the Health/Attention/Energy/Demand/PQ figures, because no Space/Asset-scoped equivalent of those analytics exists anywhere in the platform (ADR-015 gap resolution 1). Site Health/Attention require the Slice C typical-reference endpoint's exact whole-day window (1/7/30/90/365 days) and so are legitimately unavailable for most calendar-to-date periods (ADR-015 gap resolution 6) — Energy's current value and Previous-Period comparison remain available regardless. Structure is the **implemented baseline, not frozen** — a later UX/design refinement may change presentation without a new product decision, provided the six-section composition and existing-metrics-only rule are preserved. |
| EMS-REQ-114 | **Optional PDF.** Generated from the already-rendered in-app report; same underlying content, PDF-specific layout. Immediate where practical; background-generated for larger reports (no size/row/byte threshold invented). | "Can I get a PDF?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (PDF); ADR-015 gap resolutions 4-5 | No server-side report-generation job/queue exists anywhere in the repository and none is invented here; PDF is generated client-side. "Background-generated for larger reports" is therefore approximated (never blocks the in-app report), not a literal separate job state — see ADR-015 gap resolutions 4-5 for the full, explicit limitation. |
| EMS-REQ-115 | **No history, email, or sharing.** No report history is retained; no email delivery; no share links. "Change" (return to configuration) and "Generate another report" controls exist. | "Can I go back and try a different report?" | SHOULD | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (controls, non-goals) | |
| EMS-REQ-116 | **Error handling.** A clear generation-error state with retry. A PDF-generation failure leaves the already-generated in-app report intact — it is never discarded or invalidated by a failed PDF attempt. | "What happens if generation fails?" | MUST (of this report) | PRODUCT_OWNER | MVP-6 | READY-FOR-DESIGN | Q76; ADR-015 Decision (error handling); ADR-011 (no-data/error discipline extended here) | |

## Analytics v1 (ADR-022)

Refines EMS-REQ-037 (Trends) for the EMS Web App Analytics page. Origin of
each item (Product Owner decision, committed ADR, or the uncommitted
Analytics reference PDF confirmed by ADR-022) is recorded per requirement in
[../07-features/analytics/README.md](../07-features/analytics/README.md#requirements).

| ID | Title / description | Customer question | Priority | Source | Phase | Status | Dependencies | Notes |
|---|---|---|---|---|---|---|---|---|
| EMS-REQ-129 | **Analytics page.** Site-scoped curated, semantic Trends explorer — not a raw-tag browser or query builder; no site-name page header (the global site selector gives the site); the navigation entry opens Trends directly. | "How have these measurements moved together?" | MUST | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | EMS-REQ-037; ADR-022 decisions 1-2, Amendment 5 (D32, D81) | EMS-REQ-901/903 unchanged. Supersedes the "&lt;site name&gt; Analytics" header. |
| EMS-REQ-130 | **Asset selection.** ACTIVE assets with at least one catalogue data point; search; Select All / Clear All; group by Space (default; "Unassigned" group at the bottom) or Asset Type ("Other" group); group checkbox; groups collapsed; selected count; max 10, filled in the current visual order when a group or Select All would exceed it. | "Which equipment do I want to look at?" | MUST | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-022 decisions 5-7, Amendment 5 (D37, D38, D44, D65, D71, D72) | Multi-type selection allowed (ADR-022 decision 5). Supersedes "group by asset type (default) or area". |
| EMS-REQ-131 | **Data point selection.** Semantic data points from confirmed `metadata.asset_points` only, independent of the selected assets; organizational groups (Frequently Used, Power, Input/Output, Environmental, Conversion, Misc/Other), collapsed, **without** group checkboxes; search; Select All / Clear All; max 5 distinct; "Energy" and "Energy Export" separate. | "Which measurements?" | MUST | PRODUCT_OWNER, ARCHITECTURE | Analytics v1 | READY-FOR-DESIGN | ADR-018 decision 1; ADR-022 decisions 2, 7, 8, Amendment 5 (D39, D42, D59, D66, D67, D73, D75) | v1 registry is Energy / Energy Export; further entries are an open PO question. |
| EMS-REQ-132 | **Phase selection.** System (default) or 3 Phase, functional in v1. 3 Phase expands a data point into phase series (P1–P3, I1–I3, V1–V3, PF1–PF3, E1–E3, Ex1–Ex3); without per-phase values the System value is shown under the normal name and disclosed in Data quality; qualifiers are never shown. | "Per phase or overall?" | SHOULD | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-022 Amendment 5 (D53–D58, D63, D74, D83) | Per-phase values need per-phase assignments (ADR-018 Amendments 5-8); none exist yet, so every v1 series is shown as System. |
| EMS-REQ-133 | **Shared date/time range.** Two-month calendar; quick ranges Today, 7 Days, 30 Days, 3 Months, 1 Year, calendar-based in the site timezone and shared application-wide (month-end rule; Sunday week start); date-first with optional time-of-day, reset by a quick range; Apply/Cancel; reload on Update only; bounded by data availability; site-local and DST-correct. Initial range: site-local Today. | "For which period?" | MUST | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-019 time basis; ADR-022 Amendments 2, 5 (D8, D10–D15, D60–D62, D76) | Applies to the shared time-range control on every screen (D61). |
| EMS-REQ-134 | **Resolution.** Auto (default), 1m, 15m, 30m, 1h, 1d; Auto rule and maximum windows per ADR-019; 30m and 1h on the site-local grid (D24; supersedes "1h on the UTC grid", ADR-022 Amendment 4); 1d = site-local calendar day; Auto is floor-aware: when its window-based choice starts before that resolution's retention floor, the next coarser resolution that can serve it is used (1d as the last resort); an explicit resolution is never changed. | "At what detail?" | MUST | PRODUCT_OWNER, ARCHITECTURE | Analytics v1 | READY-FOR-DESIGN | ADR-019; ADR-022 decisions 9, 13 | 1d requires ADR-019 D2 and the persisted `point_telemetry_1d` tier. |
| EMS-REQ-135 | **Chart.** Energy grouped bars, other data points lines; one Y axis per unit; visual-only drag-zoom and two-handle range slider with Show all / Reset; legend per rendered series, each entry a visual-only show / hide toggle; Y-axis labels with only the decimals the scale needs; validated series colours that stay with their series across Updates; no-data series omitted from chart and legend; max 25 series after phase expansion. | "What does it look like over time?" | MUST | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-022 decisions 7, 12, Amendment 5 (D6, D22–D27) | Range slider kept (2026-09-29); like zoom it never changes the applied range, Statistics or CSV. Chart UX (PO, 2026-10-10): axis precision, interactive legend (visual only, like zoom), colours, icon toolbar. |
| EMS-REQ-136 | **Per-series statistics.** One compact table below the chart, one row per rendered series: Total (Energy only), Average, Minimum, Maximum (values only, no data-quality notes); ordered by data point without group headings, Energy first then alphabetical, assets in natural name order; full applied range; no cross-asset aggregates. | "What were the totals and extremes?" | MUST | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-022 decision 11, Amendment 5 (D19–D21, D26) | PO 2026-10-10: Min/Max times and data-quality notes removed (supersedes D21's times and Amendment 7 decision 2's note); rows ordered by data point, no group headings. |
| EMS-REQ-137 | **CSV download.** Full applied range; wide format: one row per timestamp with site-local and UTC timestamps and one column per rendered series; missing values and no-data series blank; filename with the site name; client-side. | "Give me the numbers." | SHOULD | PRODUCT_OWNER | Analytics v1 | READY-FOR-DESIGN | ADR-014 pattern; ADR-022 Amendment 5 (D28–D31, D77) | Supersedes "one row per series per bucket". No quality or coverage columns in v1 (PO, 2026-10-10). |
| EMS-REQ-138 | **Coverage and quality.** Per-bucket interval counts, bucket and data state, and evidence flags; series data bounds and stale (ADR-022 Amendment 4). A Data quality section below Statistics lists conditions in seven groups in a fixed order; series without data are omitted from the chart and listed under "Series not shown", never dropped; the section is absent when no condition applies. | "Can I trust this?" | MUST | PRODUCT_OWNER, ARCHITECTURE | Analytics v1 | READY-FOR-DESIGN | ADR-011; ADR-022 Amendments 4, 6 | Supersedes "shown inline". "Series not shown" wording approved 2026-09-29 (feature document). |
| EMS-REQ-139 | **Chart options.** CSV download and collapse only; no Administration App function (no "+ Add Meter"). | — | MUST | PRODUCT_OWNER, ARCHITECTURE | Analytics v1 | READY-FOR-DESIGN | ADR-006 | |

## Priority summary

**MUST (near-term):** 001–008, 010–015, 020–024, 027, 030, 031, 034, 037,
040, 050, 051, 060, 070, 071, 074, 129–131, 133–136, 138, 139. (+ 041/022 as MUST/SHOULD depending on the
demand-endpoint schedule.) See
[non-functional-requirements.md](non-functional-requirements.md) for the
cross-cutting MUST set (100–105, 109).

**SHOULD:** 016–019, 025, 026, 028, 032, 033, 035, 036, 038, 041–043, 052,
054, 061–064, 072, 073, 080, 081, 090–093, 094–099, 110–116, 132, 137.

**COULD:** 053, 065, 083, 106 (see non-functional).

**LATER:** 044–049, 082, 084 — see also
[scope-and-deferred-functionality.md](scope-and-deferred-functionality.md)
for the later-intelligence and NOT-IN-SCOPE catalogues.

## Reference-product cross-check (context, not a requirements source)

Of a reference competitive product's 25 observed capabilities, this
catalogue classifies roughly 4 as MUST-adjacent (unified monitoring,
high-res+aggregated, context-aware, role-based), ~9 as SHOULD, and ~12 as
LATER. **Observing a capability in a reference product does not make it a
WiseWatts requirement** — every `ZEROWATT_TECHNICAL_REFERENCE`/
`ZEROWATT_DEMO`-sourced row above is a WiseWatts draft classification, not
an accepted commitment.
