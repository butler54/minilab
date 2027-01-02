# Implementation Plan: Tailscale tailnet telemetry into Prometheus

**Branch**: `019-tailscale-exporter` | **Date**: 2027-01-02 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/019-tailscale-exporter/spec.md`

## Summary

Deploy the upstream `adinhodovic/tailscale-exporter` (pinned release 0.8.0) as a single in-cluster pod/service so the existing monitoring stack's Prometheus gains tailnet-level Tailscale metrics (devices, users, DNS, keys, services, settings, API health) — with **zero machine-by-machine scraping** (client-side `tailscaled_*` metrics are excluded by construction and by test).

The container image is rebuilt under our control: a static Go binary compiled from the pinned upstream tag in `butler54/containers` (`standard-ghcr` category, scratch runtime + CA bundle — the trustee-bootstrap-helper precedent), published to `ghcr.io/butler54/tailscale-exporter` by that project's existing multi-arch workflow, and referenced by the pattern digest-pinned.

The upstream Helm chart is **vendored** into `charts/tailscale-exporter` with the deviations enumerated normatively in contract §2 (digest-pinned image reference, rhobs-flavor ServiceMonitor, NEW ExternalSecret, master-gate wrappers on the upstream-unconditionally-rendered templates, pod-level automount, Chart.yaml/values patches) and wired through `values-prod.yaml` per the house app conventions. Credentials are a **dedicated read-only OAuth client** delivered via the values-secrets → vault → ExternalSecret flow (fail-closed).

## Technical Context

**Language/Version**: Go (upstream exporter, built `CGO_ENABLED=0` static); pattern side is Helm/YAML only.

**Primary Dependencies**: upstream `tailscale-exporter` 0.8.0 (source-pinned); upstream chart `deploy/charts/tailscale-exporter` 0.6.0 (vendored); `butler54/containers` `standard-ghcr` build workflow; existing monitoring stack (COO/Prometheus/Perses, features 002/010/016); Tailscale cloud API (`api.tailscale.com`, read-only OAuth).

**Storage**: N/A (stateless exporter; metrics stored by the existing Prometheus).

**Testing**: `tests/test-tailscale-exporter.sh` (static render/negative suite, house style) + live gates in `quickstart.md` (`make test-static` includes the new suite).

**Target Platform**: single-node OpenShift (SNO), Validated Patterns framework, Argo CD-reconciled.

**Project Type**: GitOps pattern addition (one app chart + containers-repo image recipe + secret template + tests).

**Performance Goals**: scrape cadence 60s (house default); export response within the stack's scrape timeout; no performance-sensitive path (single small tailnet).

**Constraints**: pinned requests ≤100m CPU / ≤128Mi memory (FR-008); non-root, hardened securityContext; no alerting changes (FR-009); zero per-device scrape targets (FR-007); agent cannot push `.github/workflows/**` in butler54/containers (build handoff required).

**Scale/Scope**: one exporter replica; one tailnet (`story-beta.ts.net`); ~6–10 devices; no Headscale.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Verdict | Notes |
| --- | --- | --- |
| I. GitOps-First | PASS | Chart, values, secret template, and test suite all in Git, Argo-reconciled. Image recipe lives in butler54/containers Git with a GH Actions build — declarative. |
| II. Imperative Only Second | PASS | Two operator prerequisites are imperative by nature (OAuth client creation in the admin console; vault record seeding) — both recorded in `quickstart.md` G0 with the established seeding procedure. The containers workflow matrix edit is a maintainer handoff per that repo's documented boundary (agent emits a scanned diff, human applies). |
| III. Helm Only, No Kustomize | PASS | Upstream chart vendored as Helm; all variation through values files. |
| IV. Simplicity First | PASS | One pod, one service, one ServiceMonitor; no new operators/infra; image build reuses the existing category workflow; upstream chart's ingress/tests/serviceaccount extras stay disabled-by-default rather than stripped (smallest diff to track upstream). |

**Platform constraints**: version-pinned sources (upstream tag + image digest + builder image digest); no secret material in Git; SNO budget respected (pinned requests; single replica).

No violations → no complexity tracking entries.

## Project Structure

### Documentation (this feature)

```text
specs/019-tailscale-exporter/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/
│   └── tailscale-exporter-contract.md
└── tasks.md             # /speckit.tasks output (NOT created by this command)
```

### Source Code (repository root)

```text
charts/tailscale-exporter/          # VENDORED from upstream deploy/charts/tailscale-exporter @0.8.0
├── Chart.yaml                      # upstream 0.6.0, patched: description + provenance annotation
├── values.yaml                     # patched: gate key, digest-pinned image, env, securityContext, rhobs SM
└── templates/
    ├── deployment.yaml             # patched: digest-aware image reference
    ├── servicemonitor.yaml         # patched: monitoring.rhobs/v1 + stack label (018 lesson)
    ├── external-secret.yaml        # NEW: fail-closed OAuth credential sync (018 pattern)
    ├── network-policy.yaml         # NEW: ingress allow-list, TCP 9250 from monitoring ns only
    ├── (service.yaml, serviceaccount.yaml, ingress.yaml — upstream content + master-gate wrapper only)
    └── (_helpers.tpl, NOTES.txt — untouched upstream)

values-prod.yaml                    # namespace `tailscale-exporter` (stack-labeled) + application entry
values-secret.yaml.template         # `tailscale-exporter-oauth` record (client-id / client-secret, error mode)
tests/test-tailscale-exporter.sh    # static suite: render gates + negatives + contract assertions
```

Cross-repository (butler54/containers — separate repo, separate flow):

```text
standard-ghcr/tailscale-exporter/Containerfile   # pinned-tag build: golang builder -> scratch + CA bundle
.github/workflows/standard-ghcr.yml              # image matrix += 'tailscale-exporter' (MAINTAINER HANDOFF — agent must not push)
```

**Structure Decision**: vendor-don't-wrap: the pattern needs local-chart provenance for Argo (house posture since 015/018), and the upstream chart is small. The deviation surface — enumerated normatively in the contract §2 — covers the digest-aware deployment patch, the rhobs ServiceMonitor patch, the NEW ExternalSecret, master-gate wrappers on the unconditionally-rendered upstream templates, and Chart.yaml/values patches; every deviation carries a provenance comment so future upstream diffs stay reviewable. (Amended 2027-01-02: the original "three files" phrasing understated the delivered patch set — review-reconciled.)
