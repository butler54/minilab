# Tasks: UniFi router network telemetry into Prometheus

**Input**: Design documents from `/specs/018-unifi-router-telemetry/`

**Prerequisites**: plan.md, spec.md (FR-001..FR-013, SC-001..SC-007), research.md (A1–A8, D1–D5), data-model.md, contracts/unifi-poller-contract.md (§1–§7), quickstart.md (gates G0–G5)

**Tests**: House convention — static assertions in `tests/test-unifi-poller.sh` are first-class implementation work, auto-included in `make test-static`.

**Organization**: US1 = poller machinery + tokyo-brunch telemetry live (P1, MVP), US2 = somers subnet-route egress path live (P1), US3 = dashboards + guarantees + closure (P2).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallelizable (different files, no dependency on incomplete tasks)
- **[Story]**: US1 (poller + tokyo-brunch), US2 (somers egress), US3 (dashboard + guarantees)
- Exact file paths in every task

---

## Phase 1: Setup

- [X] T001 Baseline on branch `018-unifi-router-telemetry`: `make test-static` green before any edit; verify the live operator's ProxyClass `acceptRoutes` field (`oc get crd proxyclasses.tailscale.com ...`); snapshot the tun pool accounting (`oc describe node sno | grep squat.ai/tun`) for the G5 slot-count check

---

## Phase 2: Foundational (Blocking Prerequisites)

**⚠️ CRITICAL**: the chart skeleton, values-secrets entries, and app declaration gate both user stories.

- [X] T002 [P] Create `charts/unifi-poller/Chart.yaml` and `charts/unifi-poller/values.yaml` per contracts/unifi-poller-contract.md §1 — all dials (image tag+digest placeholders resolved at implementation, controllers with bare HTTPS URLs per research A5, resources ≤100m/128Mi, secretStore, oauth remoteKeys)
- [X] T003 [P] Add the `unifi-tokyo-brunch` and `unifi-somers` entries to `values-secret.yaml.template` (contract §2: `vaultPrefixes: [hub]`, field `api-key`, `onMissingValue: prompt`)
- [X] T004 Declare the app + namespace in `values-prod.yaml`: `unifi-poller` namespace with label `monitoring.rhobs/stack: minilab` (016 ns gate) + the `unifi-poller` application entry (path `charts/unifi-poller`)
- [X] T005 Scaffold `tests/test-unifi-poller.sh` with the gate assertions: nothing renders when `global.unifi.enabled=false`; values-prod ns-label assertion; then extend per contract §6 as later tasks land

**Checkpoint**: Foundation ready.

---

## Phase 3: User Story 1 - Both routers' telemetry via the poller (Priority: P1) 🎯 MVP

**Goal**: The unpoller workload renders, deploys, and collects tokyo-brunch telemetry end-to-end; both controllers configured.

**Independent Test**: quickstart G1 + G2 (poller up; `unpoller_*` series present for tokyo-brunch; somers series pending US2's egress — its absence is expected and recorded).

- [X] T006 [P] [US1] Create `charts/unifi-poller/templates/deployment.yaml` per contract §3: env-configured multi-controller unpoller (`UP_INFLUXDB_DISABLE=true`, `UP_PROMETHEUS_HTTP_LISTEN=0.0.0.0:<metricsPort>`, `UP_UNIFI_CONTROLLER_0_*` tokyo-brunch direct URL, `UP_UNIFI_CONTROLLER_1_*` somers egress DNS; API keys from the ExternalSecret's env refs; exact per-controller API-key env var name verified against the pinned version, config-file fallback per research D4); image tag+digest pinned; resources from the dials
- [X] T007 [P] [US1] Create `charts/unifi-poller/templates/external-secret.yaml`: pulls both vault records (contract §2 paths) into the Secret the Deployment env-references
- [X] T008 [P] [US1] Create `charts/unifi-poller/templates/service.yaml` (port `metrics` :9130) and `charts/unifi-poller/templates/servicemonitor.yaml` (labeled `app.kubernetes.io/part-of: minilab-observability`, endpoint port `metrics`, global dial — the 016 opt-in contract)
- [X] T009 [US1] Extend `tests/test-unifi-poller.sh` with the US1 assertions (contract §6): one Deployment with both controllers' env; bare controller URLs; `UP_INFLUXDB_DISABLE=true`; image tag AND digest; pinned resources; ServiceMonitor labels; ExternalSecret remoteKey mapping; both values-secret template entries
- [X] T010 [US1] Static gates green: `bash tests/test-unifi-poller.sh` + `make test-static`
- [x] T011 [US1] **LIVE** (quickstart G1 + G2a): G0 vault preflight (both `unifi-*` records present — ✍ operator has created the console API keys and seeded vault); merge to `main` per the house flow; hard-refresh; verify the app Syncs, the Deployment runs, the poller `up == 1`, and `unpoller_*` series exist for **tokyo-brunch** (per-controller labels); record somers' expected absence

**Checkpoint**: US1 live — tokyo-brunch telemetry flowing into the stack.

---

## Phase 4: User Story 2 - Somers reached securely over the tailnet (Priority: P1)

**Goal**: The official subnet-route egress path (ProxyClass `acceptRoutes` + `tailnet-ip` Service + netpol) delivers somers telemetry with explicit, minimal permissions.

**Independent Test**: quickstart G3 + G4 — egress Service `TailscaleEgressSvcReady`, somers series flowing, unauthorized namespace denied.

- [X] T012 [P] [US2] Create `charts/unifi-poller/templates/somers-egress.yaml` per contract §4: ProxyClass `unifi-accept-routes` (`spec.tailscale.acceptRoutes: true`, ns `tailscale`) + ExternalName Service `somers` (annotations `tailscale.com/tailnet-ip: "192.168.1.1"` + `tailscale.com/proxy-class: unifi-accept-routes`, port 443) + the proxy-pod ingress netpol allow-listing exactly the `unifi-poller` namespace (015 posture)
- [X] T013 [P] [US2] Update the tun-pool accounting note in `charts/tailscale-config/values.yaml` (4/6 slots after the somers proxy; comment-only change, no template change)
- [X] T014 [US2] Extend `tests/test-unifi-poller.sh` with the US2 assertions (contract §6): subnetRoute mode renders ProxyClass (acceptRoutes) + egress Service (tailnet-ip, proxy-class, port 443) + netpol with exactly the `unifi-poller` allow-list; the direct controller renders none of these; negative self-check (break the netpol peer, verify the suite fails, revert)
- [X] T015 [US2] Static gates green
- [x] T016 [US2] **LIVE** ✍ (quickstart G0-ACL + G3 + G4): operator adds the tailnet ACL grant for the cluster proxy to `192.168.1.0/24` (tag-scoped, 015 pattern — the blocking prerequisite); verify the egress Service reaches `TailscaleEgressSvcReady=true`; **G3**: somers `unpoller_*` series flow + per-router isolation (one router unreachable → only its series stop); **G4**: unauthorized-namespace probe denied; record tun slot 4/6 against the T001 snapshot

**Checkpoint**: Both routers' telemetry live; the somers path explicit and negative-tested.

---

## Phase 5: User Story 3 - Dashboards, guarantees, closure (Priority: P2)

**Goal**: Router health visible on Perses; the whole mechanism GitOps-reproducible, secret-safe, resource-bounded.

**Independent Test**: quickstart G5 — dashboards populated, budget unchanged, full static suite green, evidence recorded.

- [x] T017 [P] [US3] Extend `charts/observability-config/templates/perses-dashboards.yaml` (external-components) with per-router panels gated on `global.unifi.enabled`: availability stat (poller `up` + unpoller series presence, 016 A9 down-is-normal semantics), uptime (`unpoller_device_uptime_seconds`), site health (`unpoller_site_*`), client counts — filtered on unpoller's per-controller/site labels (verify exact series against the live poller first)
- [x] T018 [P] [US3] Add the poller's config-reference section to `charts/unifi-poller/README.md` (dials, both access paths, the G0 operator prerequisite chain, the image re-pin cadence note)
- [x] T019 [P] [US3] Extend `tests/test-unifi-poller.sh` with the dashboard assertions (panels render gated on `global.unifi.enabled`, datasource + target-label filtering)
- [x] T020 [US3] **LIVE** (quickstart G5): Perses external-components shows both routers populated; node budget check (poller requests pinned, budget otherwise unchanged); full `make test-static`; reproducibility check (hard-refresh + resync → identical state); record the inherited-`ExternalTargetDown` observation (FR-011)
- [x] T021 Final sweep: quickstart runlog appended with all gate evidence; spec checklist re-validated; all work committed and pushed on `main`; feature ready for closeout

---

## Dependencies & Execution Order

### Phase Dependencies
- **Phase 1**: none.
- **Phase 2**: after Phase 1; **BLOCKS all user stories** (the chart/app/values-secret skeleton gates everything).
- **Phase 3 (US1)**: after Phase 2; T011's merge requires the ✍ G0 vault preflight.
- **Phase 4 (US2)**: after Phase 2; T016's live gate requires US1's merge (the poller must exist to exercise the path) and the ✍ ACL grant.
- **Phase 5 (US3)**: after US1+US2 live (dashboard needs real series; G5 is the closure gate).

### Within-Story Order
- US1: T006/T007/T008 mutually parallel → T009 → T010 → T011.
- US2: T012/T013 parallel → T014 → T015 → T016.
- US3: T017/T018/T019 parallel → T020 → T021.

### Parallel Opportunities
- Phase 2: T002/T003 parallel.
- Phase 3: T006, T007, T008 fully parallel.
- Phase 4: T012/T013 parallel.
- Phase 5: T017/T018/T019 fully parallel.

---

## Parallel Example: Phase 3

```text
# Launch together (different files, no interdependency):
Task T006: "Create deployment.yaml in charts/unifi-poller/templates/"
Task T007: "Create external-secret.yaml in charts/unifi-poller/templates/"
Task T008: "Create service.yaml + servicemonitor.yaml in charts/unifi-poller/templates/"
```

---

## Implementation Strategy

### MVP First
Phase 1 → 2 → US1 (T011) → **STOP and VALIDATE**: tokyo-brunch telemetry
end-to-end is the demo-able increment. US2 completes the somers path; US3
closes out.

### Risk notes (from research.md)
- The ✍ G0 chain (console API keys, ACL grant, vault seeding) is the only
  operator-blocking work; without the ACL grant the somers path fails
  visibly (FR-004 by design).
- Image pin: unpoller releases ~2 days — pin deliberately at T006, never
  `latest` (FR-010).
- The per-controller API-key env var name and the dashboard series labels
  are verify-at-implementation items (D4/D5) — config-file and
  series-discovery fallbacks documented.

---

## Notes
- LIVE tasks need `oc` (kube:admin); they verify, never mutate outside Git.
- ✍ marks operator-external steps (PD console analog: UniFi console API keys, tailnet ACL grant, vault seeding).
- Commit after each task or logical group; the branch merges to `main` at T011.
