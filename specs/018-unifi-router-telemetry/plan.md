# Implementation Plan: UniFi router network telemetry into Prometheus

**Branch**: `018-unifi-router-telemetry` | **Date**: 2026-12-30 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/018-unifi-router-telemetry/spec.md`

## Summary

Deploy a single pinned unpoller (UniFi Poller) workload in-cluster that polls
both UniFi controllers — tokyo-brunch (192.168.4.1) over the direct LAN path
and somers (192.168.1.1) through a new tailscale egress path that targets the
IP behind the existing 192.168.1.0/24 subnet route (ProxyClass `acceptRoutes`
+ `tailscale.com/tailnet-ip` ExternalName Service) — authenticated with
per-router local API keys from vault, exporting Prometheus metrics scraped by
the existing stack through the 016 opt-in contract, with router health on
Perses. All inherited assumptions were challenged per spec FR-015-analog
(house style): see research.md.

## Technical Context

**Language/Version**: Helm 3 chart templates (Go templating) + YAML; shell-based static tests (bash + python3/yaml + yq).

**Primary Dependencies**: unpoller (UniFi Poller) container image `ghcr.io/unpoller/unpoller` — exact tag + digest pinned at implementation (upstream releases ~every 2 days; v5.x line as of 2026-12); tailscale operator 1.104.7 (ProxyClass `spec.tailscale.acceptRoutes` — live-verified on the cluster CRD); the COO MonitoringStack Prometheus (016 opt-in scrape contract); Perses (console plugin re-enabled, feature 016); external-secrets + vault (values-secrets flow).

**Storage**: N/A — no new state; metrics ride the existing stack PVC.

**Testing**: new static test assertions (house convention: auto-picked-up by `make test-static`); live gates per quickstart.

**Target Platform**: Single-node OpenShift 5.0.1 (minilab SNO).

**Project Type**: Validated-pattern config — one new pattern-owned chart + values; no application code.

**Performance Goals**: negligible — one poller workload (target ≤100m CPU / ≤128Mi requests per FR-012), 30s-scale poll cadence, small series volume.

**Constraints**:

- SNO node budget (currently ~63% CPU / 67% memory requests) — pinned poller requests only.
- The tun proxy pool: the somers egress proxy consumes the 4th of 6 slots (015 pool accounting).
- Secrets: API keys only via vault/values-secrets; never in Git.
- FR-011: no alerting changes; no router modifications beyond API-key creation.
- The subnet route must be advertised + approved + ACL-granted before the somers path works (operator prerequisites, gated at G0).

**Key live facts (2026-12-30)**:

- tokyo-brunch (192.168.4.1): reachable directly FROM THE CLUSTER (HTTP 200 from a cluster pod); UniFi OS API answers 401 unauthenticated at `https://192.168.4.1` (no port suffix — UniFi OS convention).
- The live operator's ProxyClass CRD carries `spec.tailscale.acceptRoutes: boolean` — the official subnet-egress mechanism (tailscale docs, validated Jun 2026): ProxyClass `acceptRoutes: true` + ExternalName Service annotated `tailscale.com/tailnet-ip: 192.168.1.1` (+ `tailscale.com/proxy-class`).
- unpoller supports LOCAL API keys per controller (`UP_UNIFI_*_API_KEY` / `api_key` in the controller stanza — exclusive of user/pass; FR-013's fallback not needed as primary), multi-controller env config (`UP_UNIFI_CONTROLLER_0_*`, `_1_*`), Prometheus output on 9130, InfluxDB disable-able (`UP_INFLUXDB_DISABLE=true`).
- No tailnet device named "somers"; the 192.168.1.0/24 subnet route is owner-confirmed; the tailnet ACL grant for the cluster is the likely missing permission (operator prerequisite).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Verdict | Notes |
|---|---|---|
| I. GitOps-First | PASS | New chart + values + values-secret template entries, all Argo-reconciled; the egress Service/ProxyClass are Git-declared; live gates are verification probes only. |
| II. Imperative Only Second | PASS | External prerequisites recorded as operator imperatives: UniFi OS local API keys per console; tailnet ACL grant for the cluster proxy to 192.168.1.0/24; vault seeding. |
| III. Helm Only, No Kustomize | PASS | One new Helm chart (`charts/unifi-poller`); no kustomization. |
| IV. Simplicity First | PASS | One new workload (the poller) + operator-created proxy (existing machinery); reuses the stack, Perses, and the 015 egress model. The subnet-route path is the official operator mechanism, not custom routing. |

**Post-Phase-1 re-check**: design unchanged in constitution posture. The one
new component is the user-requested poller; the somers path adds one proxy
(tun slot 4/6) through existing operator machinery.

## Project Structure

### Documentation (this feature)

```text
specs/018-unifi-router-telemetry/
├── plan.md              # This file
├── research.md          # Phase 0: assumption challenge + decisions
├── data-model.md        # Phase 1: entities
├── quickstart.md        # Phase 1: integration gates (G0–G5)
├── contracts/
│   └── unifi-poller-contract.md   # values surface + rendering + egress contract
└── tasks.md             # Phase 2 (/speckit.tasks — not created here)
```

### Source Code (repository root)

```text
charts/unifi-poller/                 # NEW pattern-owned chart
├── Chart.yaml
├── values.yaml                      # poller dials: image pin, controllers, resources
└── templates/
    ├── namespace.yaml               # (or declared via values-prod namespaces — plan decides)
    ├── external-secret.yaml         # per-router API keys from vault
    ├── deployment.yaml              # unpoller (env-configured, multi-controller)
    ├── service.yaml                 # metrics :9130
    ├── servicemonitor.yaml          # part-of minilab-observability (016 opt-in)
    └── somers-egress.yaml           # ProxyClass (acceptRoutes) + ExternalName Service (tailnet-ip)
                                      #   + netpol allow-list for the proxy pod

charts/tailscale-config/values.yaml  # tunCount accounting note (4/6) — no template change
values-prod.yaml                     # unifi-poller app + namespace (stack-labeled)
values-secret.yaml.template          # unifi-tokyo-brunch + unifi-somers entries
charts/observability-config/templates/perses-dashboards.yaml   # per-router panels
tests/test-unifi-poller.sh           # NEW static suite (auto-included in test-static)
```

**Structure Decision**: a dedicated chart keeps the poller's blast radius
(its egress netpol, its namespace) separate from the observability chart;
the dashboard panels extend the existing external-components template where
the series live.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

No violations.
