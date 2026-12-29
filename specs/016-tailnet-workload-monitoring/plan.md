# Implementation Plan: Selective workload and tailnet monitoring

**Branch**: `016-tailnet-workload-monitoring` | **Date**: 2026-12-29 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/016-tailnet-workload-monitoring/spec.md`

## Summary

Extend the existing COO MonitoringStack (`minilab`) Prometheus + Perses with
(a) metrics collection from two remote components over the tailscale egress
path — NAS (node exporter) and Home Assistant (native Prometheus endpoint) —
via per-target ScrapeConfig CRDs, and (b) a formalized selective opt-in
contract for in-cluster user workloads. All inherited observability
assumptions were challenged first (spec FR-015); every verdict and the
resulting design decisions are in [research.md](./research.md).

## Technical Context

**Language/Version**: Helm 3 chart templates (Go templating) + YAML; shell-based static tests (bash + python3/yaml).

**Primary Dependencies**: COO MonitoringStack (`monitoring.rhobs` API group — MonitoringStack, ScrapeConfig, ServiceMonitor CRDs); Perses (dashboards as code); tailscale k8s operator 1.104.7 egress path (feature 015); Argo CD multi-source apps.

**Storage**: N/A — no new state; remote series ride the existing stack PVC (10Gi, lvms-loopback, 30d retention).

**Testing**: `make validate-observability` + `make validate-tailscale` + `make test-static`; new assertions in the existing observability and tailscale test suites (auto-picked-up by test-static).

**Target Platform**: Single-node OpenShift 5.0.1 (8 CPU) — the minilab SNO.

**Project Type**: Validated-pattern config (Helm charts + values), no application code.

**Performance Goals**: Negligible — two remote scrapes at 60s cadence (~4 KB/s aggregate over WireGuard); no new standing workloads.

**Constraints**: SNO resource budget (monitoring stack requests unchanged — FR-012); egress netpol must stay explicit per-target (FR-004); HA TLS cert currently expired → scrape with `insecureSkipVerify` (bounded, recorded — research A10).

**Scale/Scope**: 2 remote targets; in-cluster opt-in contract formalization + generic dashboard panels; donnager deferred (values-only future addition).

**Key facts (live-verified 2026-12-29, see research.md evidence index)**:
- The generated Prometheus selects `scrapeconfigs.monitoring.rhobs` via `scrapeConfigSelector: {app.kubernetes.io/part-of: minilab-observability}` + `scrapeConfigNamespaceSelector: {monitoring.rhobs/stack: minilab}` — same contract as ServiceMonitors.
- `externalTargets` (002) requires IP-literal Endpoints; ExternalName and portless services are not ServiceMonitor-scrapable → ScrapeConfig is the only viable mechanism (research A1/A2/A4).
- Egress netpol currently blocks ns `minilab-observability` (live negative test) → `allowedNamespace` → `allowedNamespaces` list change required (research A3, D2).
- HA endpoint: 200 unauthenticated, real exposition; cert expired Aug 2026.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Verdict | Notes |
|---|---|---|
| I. GitOps-First | PASS | All changes are chart templates/values reconciled by Argo CD; the netpol widening and ScrapeConfigs are Git-declared. No imperative cluster steps in steady state (the quickstart's live gates are verification probes only). |
| II. Imperative Only Second | PASS | No imperative steps required. Remote-side prerequisites (exporters, HA integration) already exist and are untouched. |
| III. Helm Only, No Kustomize | PASS | Helm templates in the two existing pattern charts; no kustomization. |
| IV. Simplicity First | PASS | No new components: reuses the stack, Perses, and the 015 egress path. ScrapeConfig-per-target is the minimal mechanism the live stack supports. The expired-cert `insecureSkipVerify` is a recorded, bounded exception (research A10), not added machinery. |

**Post-Phase-1 re-check**: design unchanged in constitution posture after
data-model/contracts; the only security-relevant additions (netpol widening,
TLS skip-verify) are explicit, minimal, and documented in the contracts.

## Project Structure

### Documentation (this feature)

```text
specs/016-tailnet-workload-monitoring/
├── plan.md              # This file
├── research.md          # Phase 0: assumption challenge + design decisions
├── data-model.md        # Phase 1: entities
├── quickstart.md        # Phase 1: validation gates
├── contracts/
│   ├── tailnet-monitoring-contract.md   # values surface + rendering contract
│   └── workload-optin-contract.md       # in-cluster opt-in contract
└── tasks.md             # Phase 2 output (/speckit.tasks — created and executed 2026-12-29)
```

### Source Code (repository root)

```text
charts/observability-config/
├── values.schema.json                 # + tailnetTargets schema
├── values.yaml                        # + tailnetTargets: []
└── templates/
    ├── scrape-configs.yaml            # unchanged (externalTargets model kept as-is)
    ├── tailnet-scrape-configs.yaml    # NEW: one ScrapeConfig per tailnetTargets entry
    └── perses-dashboards.yaml         # extended: external-components target panels
                                      # + application-overview generic opt-in panels

charts/tailscale-config/
├── values.yaml                        # egress.targets[].allowedNamespace → allowedNamespaces
└── templates/egress.yaml              # netpol from: ranges over allowedNamespaces

overrides/values-observability.yaml    # tailnetTargets: nas + homeassistant entries
values-prod.yaml                       # unchanged (no new apps/namespaces)

tests/
├── test-observability-configurability.sh  # + tailnetTargets rendering assertions
├── test-observability-dashboards.sh       # + new panel assertions
├── test-tailscale-values.sh               # netpol assertion evolves to the list
└── validate-pattern-config.sh             # unchanged (picks up new template via helm lint/template)
```

**Structure Decision**: extend the two existing pattern charts; no new chart,
application, or app-of-apps entry — observability owns collection,
tailscale-config owns the egress policy.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

No violations. The two deliberate exceptions are recorded where they belong:
the netpol namespace-list widening (research A3) and the HA TLS skip-verify
(research A10) — both are scope-relevant security postures documented in the
contracts and runbook, not complexity additions.
