# Tasks: Selective workload and tailnet monitoring

**Input**: Design documents from `/specs/016-tailnet-workload-monitoring/`

**Prerequisites**: plan.md, spec.md, research.md (assumption verdicts + design decisions D1–D6), data-model.md, contracts/tailnet-monitoring-contract.md, contracts/workload-optin-contract.md, quickstart.md (gates G0–G6)

**Tests**: This repo's convention is config-as-code with static test assertions — test tasks are first-class implementation work, not optional.

**Organization**: Tasks grouped by user story; each story is an independently testable increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallelizable (different files, no dependency on incomplete tasks)
- **[Story]**: US1 = remote tailnet components (P1), US2 = selective opt-in (P1), US3 = GitOps/isolation/resources (P2)
- Exact file paths in every task

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish a green baseline on the feature branch before any change.

- [ ] T001 Verify baseline gates on branch `016-tailnet-workload-monitoring`: run `make validate-observability`, `make validate-tailscale`, `make test-static` — all green before any edit; record output in the feature demo notes (specs/016-tailnet-workload-monitoring/)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: The two cross-chart contract changes every user story depends on — the `tailnetTargets` values surface and the egress netpol namespace list.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [ ] T002 [P] Add the `tailnetTargets` schema to `charts/observability-config/values.schema.json` as a sibling of `externalTargets` (contracts/tailnet-monitoring-contract.md §1): `name` (DNS-label pattern, required), `serviceRef.name`/`serviceRef.namespace` (required), `scheme` (enum http|https, required), `port` (int, required), `metricsPath` (default /metrics), `tls.serverName` (required iff scheme=https — express via JSON-schema if/then), `tls.insecureSkipVerify` (bool, default false), `labels` (object)
- [ ] T003 [P] Add the `tailnetTargets: []` default to `charts/observability-config/values.yaml` (global.observability block)
- [ ] T004 Migrate `egress.targets[].allowedNamespace` (string) → `allowedNamespaces` (list) for all three targets in `charts/tailscale-config/values.yaml`, each carrying `[minilab, minilab-observability]` (research A3/D2)
- [ ] T005 Update `charts/tailscale-config/templates/egress.yaml`: netpol `ingress[].from` ranges over `allowedNamespaces` as independent namespaceSelector peers; proxy-pod selector labels and the ports-unrestricted posture stay EXACTLY as-is (owner decision 2026-12-04)
- [ ] T006 Update the netpol assertion in `tests/test-tailscale-values.sh` (~line 207, single-namespace check): the rendered `from:` peer set equals the target's `allowedNamespaces` exactly — no extra peers, no missing ones
- [ ] T007 Checkpoint: `make validate-tailscale` and `make validate-observability` green with the foundational changes (schema + empty list + netpol migration render clean)

**Checkpoint**: Foundation ready — user story work can begin.

---

## Phase 3: User Story 1 - Remote tailnet components on the dashboard (Priority: P1) 🎯 MVP

**Goal**: NAS and Home Assistant metrics collected via per-target ScrapeConfigs over the egress path and shown on the external-components dashboard.

**Independent Test**: quickstart G1–G4: two ScrapeConfigs live, `up == 1` for both targets within two intervals, dashboard populated, isolation verified.

### Implementation for User Story 1

- [ ] T008 [P] [US1] Create `charts/observability-config/templates/tailnet-scrape-configs.yaml`: one `monitoring.rhobs/v1alpha1 ScrapeConfig` per `global.observability.tailnetTargets[]` entry in the stack namespace (contracts/tailnet-monitoring-contract.md §2): name `tailnet-<name>`, label `app.kubernetes.io/part-of: minilab-observability`, sync-wave "1", `staticConfigs` target `<serviceRef.name>.<serviceRef.namespace>.svc:<port>` with labels `{target: <name>, <entry labels>}`, `scheme`/`metricsPath`/`tlsConfig` from the entry, `scrapeInterval` from `global.observability.scrapeInterval` — NO Service/Endpoints/ServiceMonitor rendered
- [ ] T009 [P] [US1] Add the two committed targets to `overrides/values-observability.yaml` (`tailnetTargets:`): `nas` (http, nas-metrics.minilab:9100, /metrics) and `homeassistant` (https, homeassistant.minilab:443, /api/prometheus, `tls.serverName: homeassistant.story-beta.ts.net`, `tls.insecureSkipVerify: true` with the research-A10 expired-cert justification comment)
- [ ] T010 [P] [US1] Extend `tests/test-observability-configurability.sh`: `--set` a tailnetTarget → exactly one ScrapeConfig renders with the egress-service FQDN target, part-of label, `target` label, and interval == the global dial; an https entry renders `tlsConfig`; the schema REJECTS https without `serverName` and rejects a missing `serviceRef`
- [ ] T011 [US1] Extend the `external-components` dashboard in `charts/observability-config/templates/perses-dashboards.yaml`: keep the existing implicit-`up` panel and interval variable; add per-target availability StatCharts (`(1 - avg_over_time(up{target="<name>"}[$interval])) * 100` — down is a normal state, research A9), NAS node panels (CPU `node_cpu_seconds_total`, memory `node_memory_*`, disk `node_disk_*`, filesystem `node_filesystem_*`, all filtered `target="nas"`), and HA process panels (`process_cpu_seconds_total`, `process_resident_memory_bytes`, `process_start_time_seconds`, filtered `target="homeassistant"`), all on the `minilab-stack` datasource (depends on T008/T009 for the rendering values)
- [ ] T012 [P] [US1] Extend `tests/test-observability-dashboards.sh`: committed entries render their availability stats and NAS/HA panels; every new panel references the `minilab-stack` datasource and filters by the `target` label; the availability query averages `up` over the interval variable
- [ ] T013 [US1] Static gates green: `make validate-observability` + `make test-static` with all US1 changes
- [ ] T014 [US1] **LIVE G1** (quickstart G1): commit/push the branch and merge to `main` per the house flow; hard-refresh `observability-config` and `tailscale-config` apps; verify both Synced/Healthy and `oc get scrapeconfig -n minilab-observability` shows `tailnet-nas` + `tailnet-homeassistant`
- [ ] T015 [US1] **LIVE G2** (quickstart G2 — the design-validation gate): query the stack Prometheus for `up{target=~"nas|homeassistant"}` → both == 1 within two intervals (proves the ExternalName DNS chain resolves at scrape time); confirm real series (`node_os_info{target="nas"}`, `process_*` for HA); re-run the G0 probe from ns `minilab-observability` → now HTTP 200
- [ ] T016 [US1] **LIVE G3** (quickstart G3): Perses → External Components shows both availability stats ≈100% and populated NAS/HA panels; capture screenshots/log excerpts for the evidence log
- [ ] T017 [US1] **LIVE G4** (quickstart G4): isolation probes — unauthorized namespace (e.g. `default`) still times out against the egress path; HA down (restart window) shows down/empty panels while NAS keeps `up == 1`; delete the homeassistant proxy pod → one-interval gap then automatic recovery

**Checkpoint**: US1 independently functional — the MVP delivers remote-tailnet monitoring.

---

## Phase 4: User Story 2 - Opt in a user workload, selectively (Priority: P1)

**Goal**: The label-pair opt-in contract formalized and visible: any opted-in workload appears on the application dashboard; nothing else is ever collected.

**Independent Test**: quickstart G5: a throwaway workload opts in with one change, appears within two intervals, and disappears on opt-out.

### Implementation for User Story 2

- [ ] T018 [P] [US2] Extend the `application-overview` dashboard in `charts/observability-config/templates/perses-dashboards.yaml` with a generic opted-in-workload panel row keyed on the existing `namespace` variable (up + resource panels driven by that variable so any OptInContract workload appears without per-workload dashboard work). NOTE: same file as T011 — serialize or coordinate edits.
- [ ] T019 [P] [US2] Document the opt-in contract in `charts/observability-config/README.md`: both gates (namespace `monitoring.rhobs/stack: minilab` + resource `app.kubernetes.io/part-of: minilab-observability`), the reference ServiceMonitor shape, current gated namespaces (`openshell`, `minilab-observability`), opt-in/opt-out procedures, and failure modes — from contracts/workload-optin-contract.md
- [ ] T020 [P] [US2] Extend `tests/test-observability-dashboards.sh`: generic panels render on application-overview keyed by the namespace variable; assert the stack's selectors carry NO wildcard/blanket-include (research D5 blanket rejection, FR-006)
- [ ] T021 [US2] **LIVE G5** (quickstart G5): opt-in round-trip — apply both gates to a throwaway ServiceMonitor (in an already-labeled namespace or label a test namespace via values-prod), verify it appears on application-overview within two intervals; remove the resource gate, verify it disappears; static gates re-run green

**Checkpoint**: US1 and US2 both independently functional.

---

## Phase 5: User Story 3 - GitOps-owned, failure-isolated, resource-bounded (Priority: P2)

**Goal**: Cross-cutting guarantees proven: GitOps reproducibility, per-target isolation, bounded resource envelope.

**Independent Test**: quickstart G6 + the cross-contract and resource assertions all green after a resync.

- [ ] T022 [US3] Add the cross-contract static assertion (contracts/tailnet-monitoring-contract.md §3) to `tests/test-tailscale-values.sh`: every committed `tailnetTargets[].serviceRef` in overrides/values-observability.yaml maps to an `egress.targets[]` entry whose `allowedNamespaces` includes the stack namespace (`minilab-observability`)
- [ ] T023 [US3] Add cadence/resource assertions to `tests/test-observability-configurability.sh`: rendered ScrapeConfigs carry NO per-target `scrapeInterval` override (global dial only); then LIVE: `oc get monitoringstack minilab -n minilab-observability` resource requests unchanged vs the T001 baseline
- [ ] T024 [US3] **LIVE G6** (quickstart G6): full `make test-static` + `./pattern.sh make validate-cluster` + `./pattern.sh make argo-healthcheck`; hard-refresh + resync both apps from Git and confirm identical state (GitOps reproducibility); record the evidence-log entries

**Checkpoint**: All three user stories complete and independently verified.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Documentation surface, evidence closure, and feature readiness.

- [ ] T025 [P] Add the `tailnetTargets` row to the configuration-reference table in `charts/observability-config/README.md` (fields, defaults, the insecureSkipVerify justification convention, donnager as the worked future example)
- [ ] T026 Record closure evidence in `specs/016-tailnet-workload-monitoring/`: append G0–G6 results to quickstart.md, note the operator follow-ups (HA cert renewal → flip `insecureSkipVerify: false` + remove the justification comment; alerting = future work; donnager entry when its exporter exists)
- [ ] T027 Final sweep: `make test-static` green, spec checklist re-validated, all work committed and pushed on `main`; feature ready for closeout

---

## Dependencies & Execution Order

### Phase Dependencies
- **Phase 1**: none — start immediately.
- **Phase 2**: after Phase 1; **BLOCKS all user stories** (schema + netpol are prerequisites for every story).
- **Phase 3 (US1)**: after Phase 2. MVP.
- **Phase 4 (US2)**: after Phase 2; independent of US1 except the shared `perses-dashboards.yaml` file (T011 vs T018 — serialize those two edits).
- **Phase 5 (US3)**: after US1's live gates (isolation/cadence evidence depends on the targets running).
- **Phase 6**: after all stories.

### Within-Story Order
- US1: T008/T009/T010 parallel → T011 → T012 → T013 → live gates T014→T017 strictly sequential.
- US2: T018/T019/T020 parallel → T021 live.

### Parallel Opportunities
- Phase 2: T002+T003 (observability schema/values) run parallel to T004→T006 (tailscale migration chain).
- Phase 3: T008, T009, T010 are mutually parallel; T012 parallel to T011 only after T011's queries exist — keep sequential.
- Phase 4: T018, T019, T020 fully parallel (T018 coordinated with T011's file).

---

## Parallel Example: User Story 1

```text
# After Phase 2 — launch together (different files, no interdependency):
Task T008: "Create tailnet-scrape-configs.yaml in charts/observability-config/templates/"
Task T009: "Add nas + homeassistant entries to overrides/values-observability.yaml"
Task T010: "Extend test-observability-configurability.sh with tailnetTargets assertions"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)
1. Phase 1 baseline → Phase 2 foundation (schema + netpol).
2. Phase 3 US1 → **STOP and VALIDATE** at T017 (live gates G1–G4).
3. Remote-tailnet monitoring is demonstrable on the dashboard — deploy/demo ready.

### Incremental Delivery
1. Foundation → US1 (MVP) → US2 (opt-in surface) → US3 (guarantees) → Polish.
2. Each story adds value without touching the previous story's behavior
   (isolation is itself a US3 verification).

### Risk Notes (from research.md)
- The one unverified design step — ExternalName DNS-chain resolution at scrape
  time — is gated FIRST at T015/G2; if it fails, stop and revisit D1 (fallback:
  scrape the ts-* service DNS names via an explicit stable Service, decided
  then) before proceeding.
- HA's expired cert makes `insecureSkipVerify` load-bearing until renewal;
  T026 records the tightening step as an operator follow-up.

---

## Notes
- [P] = different files, no dependencies. [Story] labels map to spec user stories.
- LIVE tasks need `oc` (kube:admin) and the laptop on the tailnet; they verify, never mutate outside Git.
- Commit after each task or logical group; the branch merges to `main` only at the T014 gate point per the house flow.
