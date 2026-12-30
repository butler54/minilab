# Tasks: Per-service PagerDuty alerting structure

**Input**: Design documents from `/specs/017-pagerduty-service-alerting/`

**Prerequisites**: plan.md, spec.md, research.md (D1–D6), data-model.md, contracts/pagerduty-routing-contract.md (§1–§8), quickstart.md (gates G0–G5)

**Tests**: House convention — static test assertions are first-class implementation work, live gates verify against the real stack.

**Organization**: Tasks grouped by user story. US1 = per-service structure live, US2 = integration test alerts, US3 = clean cutover + closure.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallelizable (different files, no dependency on incomplete tasks)
- **[Story]**: US1 (structure, P1), US2 (test alerts, P1), US3 (cutover, P2)
- Exact file paths in every task

---

## Phase 1: Setup

- [X] T001 Baseline on branch `017-pagerduty-service-alerting`: run `make validate-observability` + `make test-static` (green before any edit); snapshot the live Alertmanager config and the rules SHA for the G4 no-change diff per quickstart G0 (`/tmp/am-before.yaml`, `git rev-parse HEAD`)

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: the values-secrets records and chart dials gate the AM template work and the operator's vault seeding.

- [X] T002 [P] Restructure `values-secret.yaml.template`: replace the single `pagerduty-routing-key` entry with `pagerduty-minilab` and `pagerduty-nas` (each `vaultPrefixes: [global]`, field `key`, `onMissingValue: prompt`, `validatedPatternDefaultPolicy` — contract §2)
- [X] T003 [P] Restructure `charts/observability-config/values.yaml` `pagerduty` block: `refreshInterval: 2m0s` + `minilab.remoteKey: secret/data/global/pagerduty-minilab` + `nas.remoteKey: secret/data/global/pagerduty-nas`; drop the dead `secretName` dial (research D2)
- [X] T004 [P] Rewrite `charts/observability-config/templates/external-secret.yaml` AM config template per contract §3: two receivers (`pagerduty-minilab`/`pagerduty-nas`, each `routing_key: {{ .minilab_key }}`/`{{ .nas_key }}` + `send_resolved: true`), root route default→minilab, child route matcher `domain = "external"`→nas (`continue: false`); ExternalSecret `data` maps both per-service remoteRefs; grouping/timing/inhibition byte-for-byte unchanged
- [X] T005 Update `tests/test-observability-alerts.sh` per contract §6: exactly two receivers with the per-service names; root→minilab + external-matcher→nas route assertions; both `{{ .minilab_key }}`/`{{ .nas_key }}` templating refs + both data remoteRefs; NO legacy `{{ .routing_key }}`/`pagerduty-routing-key` residue anywhere in the render; both values-secret template entries present and legacy entry absent; existing three-PrometheusRule assertions untouched; negative self-check (temporarily break one assertion, verify the suite fails, revert)
- [X] T006 Checkpoint: `make validate-observability` + `make test-static` green with all foundational changes

---

## Phase 3: User Story 1 - Two PagerDuty services, declaratively (Priority: P1) 🎯 MVP (with US2)

**Goal**: The per-service structure is live: two vault-backed keys, two receivers, domain routing, synced and serving.

**Independent Test**: quickstart G0+G1 — vault preflight green, merge+sync lands, ESO `SecretSynced`, live config carries both receivers/routes, Alertmanager reloads cleanly.

- [X] T007 [US1] **LIVE G0** ✍ (operator prerequisites, quickstart G0): confirm the Prometheus (Events API v2) integration exists on each PagerDuty service and obtain both keys; seed `secret/data/global/pagerduty-minilab` and `secret/data/global/pagerduty-nas` (field `key`) via the values-secrets flow; confirm the legacy key's service association (research D6); then verify both records are readable in-cluster
- [X] T008 [US1] **LIVE G1** (quickstart G1): merge to `main` per the house flow, hard-refresh `observability-config`, verify: app Synced; the ExternalSecret shows `SecretSynced`; the live `alertmanager-minilab` Secret carries two receivers + the domain routes; the Alertmanager pod reloads cleanly (Running, config-reloaded, no errors)

**Checkpoint**: US1 live — the structure exists and serves.

---

## Phase 4: User Story 2 - Test alerts prove each path (Priority: P1)

**Goal**: Both services proven end-to-end with clearly synthetic, self-resolving test events.

**Independent Test**: quickstart G2+G3 — direct 202s per key, full-path synthetic alerts landing ONLY on their own service, everything resolved with no residue.

- [X] T009 [US2] **LIVE G2** (quickstart G2): direct Events-API-v2 validation per key (dedup keys `017-test-minilab-direct`/`017-test-nas-direct`, `[TEST] 017` summaries, keys read from the synced Secret into shell vars — never echoed); expect 202 both; resolve both via `event_action: resolve`
- [X] T010 [US2] **LIVE G3** (quickstart G3): full-path routing tests through the real Alertmanager (port-forward 9093): one synthetic alert with `domain="external"` + one with `domain="openshift-system"` (`alertname=017IntegrationTest`, `endsAt` ≈ now+5m so both auto-resolve and prove `send_resolved`); verify each lands ONLY on its own service and both PD incidents close at expiry
- [X] T011 [US2] Record the test-alert evidence (HTTP codes, routing confirmations, resolve confirmations) in `specs/017-pagerduty-service-alerting/quickstart.md` as the G2/G3 runlog entry

**Checkpoint**: US1+US2 complete — the feature's acceptance (integration testing) is demonstrated.

---

## Phase 5: User Story 3 - Clean cutover, no practical changes (Priority: P2)

**Goal**: The migration is provably structure-only and fully recorded.

**Independent Test**: quickstart G4+G5 — rule inventory byte-for-byte unchanged, no legacy residue, closure evidence complete.

- [X] T012 [US3] **LIVE G4** (quickstart G4): structure verification (two receivers, two routes, no legacy templating in the live config) + the no-practical-change diff: `git diff --stat <T001 SHA>..HEAD -- charts/observability-config/templates/prometheus-rules.yaml` is empty; `make validate-observability` + `make test-static` green
- [X] T013 [US3] **LIVE G5** (quickstart G5): confirm no open test incident remains on either PD service; record the legacy vault-record retirement (`secret/data/global/pagerduty-routing-key`) as the operator imperative follow-up with its disposition (research D6); append the closure runlog
- [X] T014 Final sweep: spec checklist re-validated, all work committed and pushed on `main`; feature ready for closeout

---

## Dependencies & Execution Order

### Phase Dependencies
- **Phase 1**: none — start immediately.
- **Phase 2**: after Phase 1; **BLOCKS all user stories** (T005 asserts T002–T004; T007's seeding needs T002's record names).
- **Phase 3 (US1)**: T007 (operator G0) BEFORE T008's merge (fail-closed ordering, FR-006); strictly sequential.
- **Phase 4 (US2)**: after T008 (structure must be live); T009/T010 sequential (both need port-forward/access); T011 after both.
- **Phase 5 (US3)**: after US2's evidence exists; T012→T013→T014 sequential.

### Parallel Opportunities
- Phase 2: T002, T003, T004 are mutually parallel (different files); T005 depends on all three.

### User Story Dependencies
- US2 depends on US1 (structure live before test alerts).
- US3 depends on US2 (evidence to close out). The feature is one linear pipeline — single-implementer friendly.

---

## Parallel Example: Phase 2

```text
# Launch together (different files, no interdependency):
Task T002: "Restructure values-secret.yaml.template per-service entries"
Task T003: "Restructure chart values.yaml pagerduty dials"
Task T004: "Rewrite external-secret.yaml AM config template"
```

---

## Implementation Strategy

### MVP First
Phase 1 → Phase 2 → US1 (T007–T008) → **STOP** — the structure is live but unproven. US2 (T009–T010) IS the feature's acceptance, so the practical MVP boundary is US1+US2; US3 is verification/closure and takes minutes.

### Risk notes (from research.md)
- T007 is the only operator-blocking step; everything else is repo + live verification. If the vault records aren't seeded, T008's sync fails closed by design (FR-006) — do not merge before G0 passes.
- T010's routing assertions catch a mis-routed config at integration time; a wrong route = the external test landing on the minilab service (visible, reversible).
- Keys are secrets: read at runtime, never echoed into transcripts or the runlog (contract §5).

---

## Notes
- LIVE tasks need `oc` (kube:admin) + laptop access to `events.pagerduty.com`; they verify, never mutate outside Git.
- ✍ T007 marks the operator-external step (PD console + vault seeding), house convention.
- Commit after each task or logical group; merge to `main` happens once, at T008.

---

## Phase 6: Convergence

- [X] T015 Update the stale PagerDuty docs to the shipped per-service structure — `charts/observability-config/README.md` (the "Alertmanager to PagerDuty" component bullet still says "single PagerDuty receiver and default route" / "the routing key", and the `pagerduty.*` configuration-table row still says "the PagerDuty routing key") and root `README.md` (the "Alerting" bullet still says "The PagerDuty routing key is loaded from Vault" in the singular) — to describe two receivers (`pagerduty-minilab`/`pagerduty-nas`), the `domain`-label routes (external→nas, everything else→minilab), and the two per-service vault records per FR-001, FR-005 (partial)
