---
description: "Task list for feature 015-tailscale-operator implementation"
---

# Tasks: Deploy Tailscale Operator to the minilab Cluster

**Input**: Design documents from `/specs/015-tailscale-operator/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/tailscale-values-contract.md, quickstart.md — all present.

**Tests**: Static validation test `tests/test-tailscale-values.sh` is REQUIRED (spec FR-015). Live cluster gates (G1–G7) are the stories' independent tests and are tasks themselves.

**Organization**: Tasks grouped by user story (spec.md P1–P5). Deployment happens by pushing to `main`; the two-commit staging (A then B) is mandatory.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1–US5)
- All cluster commands use `oc --context default/api-sno-tokyo-brunch-com:6443/kube:admin` (the shell's default context is a different cluster)

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Chart skeleton and the feasibility doc on-branch

- [ ] T001 Commit `docs/tailscale-feasibility.md` (currently untracked; cited by the spec) on branch `015-tailscale-operator`
- [ ] T002 [P] Create `charts/tailscale-config/Chart.yaml` (name `tailscale-config`, version `0.1.0`, description per plan.md; mirror `charts/dex-config/Chart.yaml` style)
- [ ] T003 [P] Create `charts/tailscale-config/values.yaml` with `proxyClass.enabled: false`, `devicePlugin.enabled: false`, `netpol.targets: []` (commit-A staging flags per contracts/tailscale-values-contract.md)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Every Git-declared object for commit A; static test harness

**⚠️ CRITICAL**: Nothing deploys until this phase + US1 are complete and G0 prerequisites hold.

- [ ] T004 Add `tailscale` namespace and the `tailscale` + `tailscale-config` application entries to `values-prod.yaml` exactly per contracts/tailscale-values-contract.md (chart pin `"1.104.7"` + digest comment, `extraValueFiles`, sync-wave comments)
- [ ] T005 [P] Create `overrides/values-tailscale.yaml` per contracts/tailscale-values-contract.md (ghcr mirrors, `XDG_CONFIG_HOME=/tmp`, requests `50m/192Mi`, `defaultProxyClass: openshift`, `apiServerProxyConfig.mode: noauth`, `oauth.*` unset)
- [ ] T006 [P] Create `charts/tailscale-config/templates/oauth-es.yaml` — ExternalSecret syncing Vault `secret/hub/tailscale-oauth` (keys `client-id`/`client-secret`) to Secret `operator-oauth` (keys `client_id`/`client_secret`) via ClusterSecretStore `vault-backend`; mirror `charts/dex-config/templates/dex-github-oauth-es.yaml`
- [ ] T007 [P] Create `charts/tailscale-config/templates/scc.yaml` — SCC `tailscale-proxy` (allowPrivilegedContainer true, caps NET_ADMIN/NET_RAW, RunAsAny user, MustRunAs SELinux, RunAsAny fsGroup, seccomp runtime/default, no hostPath, no groups) + ClusterRole `tailscale-proxy-scc` (`use` by resourceNames) + RoleBinding in ns `tailscale` with the single subject `system:serviceaccount:tailscale:proxies`, per plan.md §scc and docs/tailscale-feasibility.md §4.1
- [ ] T008 [P] Add the `tailscale-oauth` entry to `values-secret.yaml.template` (fields `client-id`/`client-secret`, `onMissingValue: prompt`, vaultPrefixes [hub], `vaultPolicy: validatedPatternDefaultPolicy`)
- [ ] T009 Create `tests/test-tailscale-values.sh` in house bash style + a `make` target in `Makefile`: asserts chart pin `1.104.7` exactly once with digest recorded, no vendored chart content under `charts/`, SCC RoleBinding subject is exactly `system:serviceaccount:tailscale:proxies`, `XDG_CONFIG_HOME` env present, `apiServerProxyConfig.mode: noauth`, secret-template entry present, staged flags consistent with `STAGE` env (default `A`); device-plugin digest pin asserted at `STAGE=B`
- [ ] T010 Run the full static suite: new test with `STAGE=A`, plus `make validate-schema`, `make validate-cluster`, `make argo-healthcheck` — all green before any merge

**Checkpoint**: Commit A is fully declared in Git and statically validated.

---

## Phase 3: User Story 1 — Cluster Joins the Tailnet, GitOps-Only (Priority: P1) 🎯 MVP

**Goal**: Operator running unprivileged, authenticated from Vault, device registered — commit A live.

**Independent Test**: Gate G1 checks in `specs/015-tailscale-operator/quickstart.md` (operator Running under `restricted-v3`, `operator-oauth` Secret present, CRDs installed, `tailscale-operator` device in the tailnet).

- [ ] T011 [US1] Confirm G0 prerequisites with the owner (checklist in `specs/015-tailscale-operator/quickstart.md`): tagOwners, OAuth client, MagicDNS+HTTPS, grant-overlap audit, and `vault kv get secret/hub/tailscale-oauth` non-empty via `oc --context ... -n vault exec vault-0`
- [ ] T012 [US1] Merge Phase 1+2 work as commit A to `main` (staged flags false), then watch `minilab-prod` and the child `tailscale`/`tailscale-config` Applications sync to Healthy via `oc --context ... -n vp-gitops get application`
- [ ] T013 [US1] Run gate G1 per quickstart.md (pod Running, `openshift.io/scc: restricted-v3` annotation, Secret, CRD, `oc auth can-i use securitycontextconstraints/tailscale-proxy --as=system:serviceaccount:tailscale:operator` → no, device visible with `tag:k8s-operator`); if a CRD sync fails with `Too long`, apply the documented ServerSideApply escape hatch (restate `automated: {}`) from contracts/tailscale-values-contract.md
- [ ] T014 [US1] Record G1 evidence (commands + results) in `specs/015-tailscale-operator/quickstart.md` under a "Run log" heading and mark the story complete

**Checkpoint**: MVP — the cluster is on the tailnet; nothing else depends on live state beyond this point.

---

## Phase 4: User Story 2 — Kubernetes API Over the Tailnet (Priority: P2)

**Goal**: Token-authenticated API access via `https://tailscale-operator.story-beta.ts.net`.

**Independent Test**: Gate G4 (positive login + both negative tests) per quickstart.md.

- [ ] T015 [US2] Run gate G4 positive: from a tailnet client `oc login --server=https://tailscale-operator.story-beta.ts.net --token=<token>` then `oc get nodes`; verify token auth passes through (no impersonation)
- [ ] T016 [US2] Run gate G4 negative tests per quickstart.md: a non-granted tailnet identity is refused, AND the granted identity's `tcp/443` grant to `tag:k8s-operator` is temporarily removed → refused → restored → re-verified; record results in the quickstart.md run log

**Checkpoint**: API access over the tailnet works and is provably grant-gated. (Char value `apiServerProxyConfig.mode: noauth` shipped in T005 — no further Git change.)

---

## Phase 5: User Story 3 — In-Cluster Services Exposed (Priority: P3)

**Goal**: Commit B — hardened proxy path live (ProxyClass + custom SCC + tun device plugin).

**Independent Test**: Gate G2 (admission) then gate G3 (exposed Service + negative grant test) per quickstart.md.

- [ ] T017 [P] [US3] Create `charts/tailscale-config/templates/proxyclass.yaml` — ProxyClass `openshift` gated on `.Values.proxyClass.enabled`: main container caps drop ALL + NET_ADMIN/NET_RAW, seccomp RuntimeDefault, allowPrivilegeEscalation false, requests `20m/64Mi`, limits `squat.ai/tun: "1"`, commented rung-2 init-container override per docs/tailscale-feasibility.md §4.2
- [ ] T018 [P] [US3] Create `charts/tailscale-config/templates/device-plugin.yaml` — gated on `.Values.devicePlugin.enabled`: DaemonSet with image `squat/generic-device-plugin:0ae0011@sha256:6fd8023741b24c0302a97153605ff77f4d55535a4b5a8b0c8502b208e8310525`, args `--domain=squat.ai` + tun group count 4, unprivileged securityContext, plus its own minimal SCC `tailscale-device-plugin` and RoleBinding to its own SA only (docs/tailscale-feasibility.md §4.1)
- [ ] T019 [P] [US3] Create `charts/tailscale-config/templates/netpol.yaml` — gated per-target ingress NetworkPolicy selected by `tailscale.com/parent-resource{,-type,-ns}` labels, allow-list by consumer namespace + port (shape per docs/tailscale-feasibility.md §4.3)
- [ ] T020 [US3] Extend `tests/test-tailscale-values.sh` `STAGE=B` assertions (device-plugin digest pin present, ProxyClass cap set exact, both flags true) and verify the test fails against the un-flipped values
- [ ] T021 [US3] Commit B: flip `proxyClass.enabled`/`devicePlugin.enabled` to true in `charts/tailscale-config/values.yaml`, run the full static suite with `STAGE=B`, merge to `main`, watch sync
- [ ] T022 [US3] Run gate G2 per quickstart.md: ProxyClass Ready, plugin pod unprivileged, node `squat.ai/tun` capacity 4, two throwaway annotated Services proving concurrent proxies (admission + `ip_forward`=1 + `tailscale status`), fixture cleanup with finalizer verification, and the rung-2 probe (non-privileged init + NET_ADMIN) — tighten the SCC if it succeeds and record the decision
- [ ] T023 [US3] Run gate G3 per quickstart.md: disposable ClusterIP Service annotated `tailscale.com/expose=true` reachable from a tailnet client via MagicDNS name, same-identity negative grant test, proxy caps exactly NET_ADMIN+NET_RAW, fixture cleanup

**Checkpoint**: Annotated Services are exposed with hardened, narrowly-granted proxies.

---

## Phase 6: User Story 4 — Controlled Egress to Tailnet Targets (Priority: P4)

**Goal**: Egress Service pattern proven with both negative tests (usage objects are future work; only the pattern + enforcement are in scope).

**Independent Test**: Gate G5 per quickstart.md (reachability + same-identity different-target refusal + namespace isolation + pod-IP check).

- [ ] T024 [US4] Run gate G5 per quickstart.md: apply a throwaway egress ExternalName Service (real `nas-backup` if the owner supplies the port, else a fixture target) with `tailscale.com/tags`, verify a permitted-namespace workload connects via the Service DNS name; run both required negative tests (with/without-grant on a second target; out-of-allow-list namespace blocked; proxy sees pod IP not node IP — stop if node IP); apply the matching `netpol.targets` entry in `charts/tailscale-config/values.yaml` if the real Service ships; clean up fixtures and free the tun slots

**Checkpoint**: Egress is per-target, grant-gated, and cluster-side isolated.

---

## Phase 7: User Story 5 — Fully Reversible Integration (Priority: P5)

**Goal**: Ordered removal runbook in Git, drilled once with zero residue.

**Independent Test**: Gate G7 pass condition (no `ts-*` resources, no devices, no CRDs, no SCC residue, CPU at baseline).

- [ ] T025 [US5] Verify the ordered rollback runbook is complete in `specs/015-tailscale-operator/quickstart.md` (G7 section) and cross-linked from `charts/tailscale-config/README.md` (create the README if absent) so it is discoverable next to the install
- [ ] T026 [US5] On owner approval (this uninstalls everything), execute gate G7 per quickstart.md: usage objects pruned while the operator runs, devices deleted, CRs removed, pattern entries pruned from `values-prod.yaml`, CRD cascade accepted, zero-residue verification — then re-apply from Git to prove the rebuild path if the feature is to stay installed

**Checkpoint**: The integration is provably reversible.

---

## Phase 8: Polish & Cross-Cutting Concerns

- [ ] T027 Run gate G6 CPU soak (1 h idle, `oc adm top node`): sustained delta ≤ ~200m and node idle < 70%; record numbers in the quickstart.md run log
- [ ] T028 [P] Final validation: full static suite (`STAGE=A` and `STAGE=B`), `make validate-schema`, `make validate-cluster`, `make argo-healthcheck`; update `specs/015-tailscale-operator/` docs with any deviations from plan.md; confirm every task in this file is marked `[X]`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: no dependencies — start immediately
- **Foundational (Phase 2)**: after Phase 1; T004 and T009–T010 depend on T002–T008 existing
- **US1 (Phase 3)**: after Phase 2 — **blocks US2–US5** (nothing works without a running operator)
- **US2 (Phase 4)**: after US1's gate G1 (needs the operator's in-process proxy live); no Git changes
- **US3 (Phase 5)**: after US1 (commit B needs the CRDs and a working operator); T021 depends on T017–T020
- **US4 (Phase 6)**: after US3 (egress proxies need the hardened proxy path + netpol)
- **US5 (Phase 7)**: after US3 (drilling removal needs the full stack deployed); T026 is owner-gated
- **Polish (Phase 8)**: after all desired stories

### Within Each User Story

- Templates before value flips; static test extension before the flip commit (T020 before T021)
- Live gates are sequential and use `--context` for every `oc` command
- Commit after each task or logical group; never push to `main` without the corresponding static suite green

### Parallel Opportunities

- T002, T003 (Phase 1) and T005–T008 (Phase 2) touch different files — all parallelizable
- T017, T018, T019 (US3 templates) — parallelizable
- T028's sub-checks — parallelizable

---

## Parallel Example: User Story 3

```bash
# Launch the three gated templates together (different files):
Task: "Create charts/tailscale-config/templates/proxyclass.yaml"
Task: "Create charts/tailscale-config/templates/device-plugin.yaml"
Task: "Create charts/tailscale-config/templates/netpol.yaml"
# Then sequentially: extend test (T020) -> flip + merge (T021) -> gates (T022, T023)
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Phase 1 + Phase 2 → commit A declared and statically validated
2. G0 prerequisites confirmed (T011) → merge commit A (T012) → gate G1 (T013)
3. **STOP and VALIDATE**: the cluster is on the tailnet, GitOps-only, unprivileged

### Incremental Delivery

1. MVP (US1) → 2. API over tailnet (US2, zero Git change) → 3. commit B + hardened exposure (US3) → 4. egress pattern (US4) → 5. reversibility drill (US5) → 6. soak + final validation

Each story is independently verifiable via its gate; a failure at any gate stops that story without affecting earlier ones.

---

## Notes

- [P] tasks = different files, no dependencies
- Merging to `main` deploys immediately (parent app auto-syncs, no prune) — the A/B staging is a hard rule
- Gates G2–G5 have destructive-free negative tests; G7 (T026) is destructive and owner-gated
- Tun slot budget is 4 — every fixture added during gates consumes a slot and MUST be cleaned up (finalizer cleared) before the next gate
- Do not widen any netpol to the node CIDR; if a proxy reports node-source IPs, stop and investigate (spec edge case)
