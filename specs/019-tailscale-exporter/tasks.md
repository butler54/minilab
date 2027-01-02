---
description: "Task list for feature 019 — tailscale-exporter telemetry"
---

# Tasks: Tailscale tailnet telemetry into Prometheus

**Input**: Design documents from `/specs/019-tailscale-exporter/` (plan.md, spec.md, research.md, data-model.md, contracts/tailscale-exporter-contract.md, quickstart.md)

## Execution-context tags (per task)

Which tasks can run as **pure code, remotely** (fullsend agents on the respective repos) vs which need **interaction with the system**:

| Tag | Meaning | Fullsend-able? |
| --- | --- | --- |
| `[R:mlab]` | Pure code in **butler54/minilab** — no cluster access needed; verifiable by `helm template` + `make test-static` | Yes — agent PRs to the feature branch |
| `[R:ctr]` | Pure code in **butler54/containers** — no cluster access needed | Yes — agent PRs (Containerfile/README only; **never** `.github/workflows/**`) |
| `[HUMAN]` | Operator action in a UI / prohibited agent surface (Tailscale admin console; workflow push boundary) | No — blocking handoff |
| `[LIVE]` | Local interaction with the running system (cluster `oc`, vault seeding, registry/digest, live gates) | No — operator or local agent with cluster creds |

---

## Phase 1: Setup (chart skeleton + pattern wiring — all remote code)

**Purpose**: Get every pure-code artifact into Git before any system interaction.

- [ ] T001 [R:mlab] Vendor upstream chart @0.8.0 into `charts/tailscale-exporter/` (Chart.yaml, values.yaml, all templates from `deploy/charts/tailscale-exporter`, tag 0.8.0) with a provenance header comment (upstream repo/tag/chart-version) — templates byte-identical to upstream at vendoring time
- [ ] T002 [P] [R:mlab] Add the `tailscale-exporter-oauth` record to `values-secret.yaml.template` (fields `client-id`, `client-secret`, `vaultPrefixes: [hub]`, `onMissingValue: error` — 017 remediation, prompt banned)
- [ ] T003 [P] [R:mlab] Add the `tailscale-exporter` namespace (`monitoring.rhobs/stack: minilab` label) and the application entry (path `charts/tailscale-exporter`, house sync-wave) to `values-prod.yaml`

**Checkpoint**: chart vendored + pattern wiring in Git; static renders succeed.

---

## Phase 2: Foundational (image supply chain — blocks US1's live gates)

**Purpose**: The self-built image must exist before the pattern can reference it (contract §3, research A4).

- [ ] T004 [R:ctr] Create `standard-ghcr/tailscale-exporter/Containerfile` in butler54/containers: pinned `golang:<ver>-alpine@sha256:…` builder, `EXPORTER_TAG=0.8.0` with `git rev-parse` assertion, `CGO_ENABLED=0 -trimpath -ldflags='-s -w -buildid='`, runtime `FROM scratch` + `ca-certificates.crt` copied from builder (trustee-bootstrap-helper precedent, research A3)
- [ ] T005 [P] [R:ctr] Emit the scanned `.github/workflows/standard-ghcr.yml` matrix diff per `docs/agent-workflow-handoff.md` (add `'tailscale-exporter'` to both matrices) — **apply locally unstaged only, never push**; mark the emitted diff as untrusted-data per the handoff procedure
- [ ] T006 [HUMAN] Maintainer applies + pushes the workflow diff; confirm the `standard-ghcr` GitHub Actions run completes and publishes the multi-arch manifest `ghcr.io/butler54/tailscale-exporter:latest`
- [ ] T007 [LIVE] Capture the manifest digest: `skopeo inspect --format '{{.Digest}}' docker://ghcr.io/butler54/tailscale-exporter:latest` (record for T008)

**Checkpoint**: image exists and is provenance-ours; digest recorded.

---

## Phase 3: User Story 1 — Tailnet-level telemetry in Prometheus (Priority: P1) 🎯 MVP

**Goal**: The exporter renders correctly, is scraped by the stack's Prometheus, and carries tailnet-level series with zero machine-scoped series.

**Independent Test**: `bash tests/test-tailscale-exporter.sh` green + `make test-static` green (code half); quickstart G1–G3 evidence (live half).

### Implementation for User Story 1

- [ ] T008 [US1] [R:mlab] Patch `charts/tailscale-exporter/templates/deployment.yaml`: digest-aware image reference (digest takes precedence over tag, 018 pattern); set values.yaml `image.digest` from T007, env (`TAILSCALE_TAILNET: story-beta.ts.net` plain; `TAILSCALE_OAUTH_CLIENT_ID`/`_SECRET` via `secretKeyRef`), resources `100m`/`128Mi`, restricted securityContext (`runAsNonRoot`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `readOnlyRootFilesystem: true`, `seccompProfile: RuntimeDefault`), ServiceAccount `automount: false`
- [ ] T009 [P] [US1] [R:mlab] Patch `charts/tailscale-exporter/templates/servicemonitor.yaml`: `apiVersion: monitoring.rhobs/v1` + `app.kubernetes.io/part-of: minilab-observability` label (contract §5, 018 lesson); disable ingress + helm tests via values
- [ ] T010 [P] [US1] [R:mlab] Add `charts/tailscale-exporter/templates/external-secret.yaml`: ExternalSecret `tailscale-exporter-oauth-es` → Secret `tailscale-exporter-oauth` (fields client-id/client-secret from `secret/data/hub/tailscale-exporter-oauth`), fail-closed (contract §4)
- [ ] T011 [US1] [R:mlab] Write `tests/test-tailscale-exporter.sh` asserting every contract section: §1 gate-off renders nothing; §3 digest pin + zero upstream-registry refs; §4 secret chain + error mode; §5 rhobs SM + stack label + namespace label; §6 zero `tailscaled_`/`tailscale_machine`/`HEADSCALE_*`; §7 resources/securityContext/automount; §8 wire into `make test-static`; suite must be self-negative
- [ ] T012 [HUMAN] Create the read-only OAuth client in the Tailscale admin console (research A5 scopes) and put both values into `~/values-secret-minilab.yaml` under `tailscale-exporter-oauth`
- [ ] T013 [US1] [LIVE] Seed and verify the vault record `secret/hub/tailscale-exporter-oauth` via the 017-proven seeding path (`load-secrets` or direct `vault kv put`; verify both field lengths non-zero, never echo)
- [ ] T014 [US1] [LIVE] Quickstart G1: merge to `main` per the house flow, hard-refresh, verify app Synced/Healthy, pod 1/1 Running, ExternalSecret `SecretSynced`
- [ ] T015 [US1] [LIVE] Quickstart G2+G3: `up{job=~".*tailscale-exporter.*"} == 1`; `tailscale_up == 1`; devices/users/DNS/keys/settings families ≥1 series; zero `tailscaled_*`/`headscale_*` series; exactly one ServiceMonitor

**Checkpoint**: telemetry flowing; exclusion proven live.

---

## Phase 4: User Story 2 — Self-built, pinned image under our control (Priority: P1)

**Goal**: The image is fully provenance-ours and documented (its build substance landed in Phase 2).

**Independent Test**: SC-003 — image reference resolves to a butler54/containers build; no upstream-registry reference in the pattern (asserted in T011).

### Implementation for User Story 2

- [ ] T016 [US2] [R:ctr] Add the `tailscale-exporter` row to the `standard-ghcr` table in butler54/containers `README.md` (published tag, notes: pinned-tag Go build on scratch + CA bundle)
- [ ] T017 [US2] [LIVE] Provenance smoke: `podman run --rm ghcr.io/butler54/tailscale-exporter@<digest> --help` exits 0 locally, and the running pod's `imageID` digest matches T007 (no `docker.io`/`adinhodovic` anywhere)

**Checkpoint**: SC-003/SC-004 satisfied and recorded.

---

## Phase 5: User Story 3 — GitOps-owned, secret-safe, resource-bounded (Priority: P2)

**Goal**: Reproducibility, fail-closed behavior, and budget compliance proven live; config documented.

**Independent Test**: Quickstart G4+G5 evidence + `make test-static` green.

### Implementation for User Story 3

- [ ] T018 [US3] [R:mlab] Write `charts/tailscale-exporter/README.md` config reference (dials, required OAuth scopes, access to tailnet name, the workflow-handoff prerequisite chain, the deliberate two-step re-pin cadence — research D2)
- [ ] T019 [US3] [LIVE] Quickstart G4+G5: fail-closed negative (unseeded record blocks the chain), budget check (`resources` pinned, node allocation otherwise unchanged), reproducibility (delete namespace → resync → identical working state)
- [ ] T020 [US3] [LIVE] Record the FR-011 observation: inherited `ExternalTargetDown` (`up == 0`, 5m) covers the new target; no alerting changes made; note in the runlog

**Checkpoint**: SC-005/SC-006 satisfied.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [ ] T021 Run `quickstart.md` end-to-end; append the runlog with all gate evidence; re-validate the spec quality checklist; ensure all work committed and pushed on the feature branch; feature ready for closeout

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: no dependencies — pure remote code, fully fullsend-able on minilab.
- **Phase 2 (Foundational)**: T004/T005 parallel pure code on containers; **T006 is a human gate**; T007 depends on T006. Blocks only the *live* half of US1 — US1's code tasks (T008–T011) can proceed with the digest slot left as a placeholder and filled at T008 only if T007 is done; otherwise T008 waits on T007.
- **US1**: code tasks T008–T011 depend on T001; live tasks T013–T015 depend on T002/T003/T012/T007. T012 is a human gate (console).
- **US2**: T016 depends on T004/T006; T017 depends on T014.
- **US3**: T019/T020 depend on T015; T018 is pure code, parallelizable anytime after T008.
- **Polish**: last.

### Parallel Opportunities

- T001 ∥ T002 ∥ T003 (all pure minilab code)
- T004 ∥ T005 (containers code)
- T009 ∥ T010 ∥ T008 (different files, one chart)
- T016 ∥ T018 (different repos/files)

### Fullsend split (per the user's request)

- **Pure-code remote, fullsend-able**: T001–T005, T008–T011, T016, T018 (12 of 21) — minilab tasks verifiable via `helm template`/`make test-static`; containers tasks verifiable via local podman build.
- **Human gates**: T006 (workflow push boundary), T012 (admin console).
- **Local/live system interaction**: T007, T013, T014, T015, T017, T019, T020, T021.

---

## Implementation Strategy

### MVP First (User Story 1 code + Foundational)

1. Phase 1 (T001–T003) → Phase 2 code half (T004–T005) → hand off T006/T012 to the operator early (they are the long poles).
2. T008–T011 with the test suite green = **code-complete MVP**, reviewable before anything touches the cluster.
3. Live chain: T007 → T013 → T014 → T015.
4. US2/US3 close the provenance and hardening evidence; T021 sweeps.

### Notes

- [P] tasks = different files, no dependencies.
- Commit after each task or logical group; house conventional-commit style.
- T005's workflow diff is untrusted data until the maintainer authors it — never execute or stage it.
- Stop at any checkpoint to validate independently.
