# Implementation Plan: Per-service PagerDuty alerting structure

**Branch**: `017-pagerduty-service-alerting` | **Date**: 2026-12-30 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/017-pagerduty-service-alerting/spec.md`

## Summary

Restructure the observability stack's Alertmanager→PagerDuty path from one
generic key to two named services — **minilab** (OpenShift cluster) and
**nas** — with per-service integration keys loaded through the
validated-patterns values-secrets flow, routing driven by the existing
`domain` alert labels, and integration test alerts proving both the direct
key path and the full Alertmanager routing path per service. The alert-rule
inventory is pinned byte-for-byte unchanged; practical alerting design stays
future work.

## Technical Context

**Language/Version**: Helm 3 chart templates (Go templating) + YAML; shell-based static tests (bash + python3/yaml + yq).

**Primary Dependencies**: COO MonitoringStack Alertmanager (config delivered via the operator-native `alertmanager-<stack>` Secret rendered by an ExternalSecret — the only supported mechanism, see chart values comment); external-secrets + vault (values-secrets flow); PagerDuty Events API v2 (both services use PD's "Prometheus" integration type — an Events API v2 key; spec Clarifications 2026-12-30).

**Storage**: N/A — no new state; the Alertmanager config Secret is re-rendered.

**Testing**: `make validate-observability` + `make test-static`; assertions live in `tests/test-observability-alerts.sh`. Live integration gates per quickstart.

**Target Platform**: Single-node OpenShift 5.0.1 (minilab SNO).

**Project Type**: Validated-pattern config (Helm chart + values), no application code.

**Performance Goals**: N/A — zero standing resource change; the only work is a re-rendered Secret.

**Constraints**:

- FR-006 fail-closed: a missing vault record must never yield a partially-rendered key (ESO sync is atomic — a missing remoteRef fails the whole ExternalSecret sync, leaving the previous config in place; the runbook gates vault seeding BEFORE the cutover commit).
- FR-009/SC-006: alert rules byte-for-byte unchanged.
- FR-011/012: no new components; the platform CMO Alertmanager stays untouched.
- The two PagerDuty services already exist (owner-confirmed); only per-service integration-key confirmation/creation + vault seeding are external steps.

**Key live facts (verified 2026-12-30)**:

- Live Alertmanager config: single receiver `pagerduty` (Events API v2 `routing_key`), default route only; rendered by `charts/observability-config/templates/external-secret.yaml` from one vault record (`secret/data/global/pagerduty-routing-key`).
- Alert rules carry `domain` labels: `openshift-system`, `application` (minilab side), `external` (NAS side) — the routing discriminator already exists.
- `amtool` is present in the Alertmanager pod; the Alertmanager API serves on 9093 (services `minilab-alertmanager` / `alertmanager-operated`).
- Chart dials: `pagerduty: {secretName, remoteKey, refreshInterval}` (`secretName` is dead — unreferenced by the template) + `alertmanager: {configSecretName}`; the `pagerduty` block has **no values.schema.json entry** (schema covers `global.observability` only).
- No test outside `test-observability-alerts.sh` references the PagerDuty dials or the values-secret template entry.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Verdict | Notes |
|---|---|---|
| I. GitOps-First | PASS | All changes are chart templates/values reconciled by Argo CD; the AM config Secret is ESO-rendered from Git; no manual cluster steps (test alerts are verification probes through the real path, and the direct PD probes are external-API tests). |
| II. Imperative Only Second | PASS | The only imperative-adjacent steps are external (PD console integration keys, vault seeding via the values-secrets flow, legacy vault-record deletion) — all recorded operator steps, consistent with the established pattern. |
| III. Helm Only, No Kustomize | PASS | Helm template edits in one existing chart; no kustomization. |
| IV. Simplicity First | PASS | No new components: one re-rendered Secret, two vault records, one template restructure. Route reuse of existing labels is the minimal discriminator. |

**Post-Phase-1 re-check**: design unchanged in constitution posture. The
two-service split is user-mandated structure, not added machinery; the
fail-closed property rides ESO's existing atomic sync.

## Project Structure

### Documentation (this feature)

```text
specs/017-pagerduty-service-alerting/
├── plan.md              # This file
├── research.md          # Phase 0: decisions + live facts
├── data-model.md        # Phase 1: entities
├── quickstart.md        # Phase 1: integration-test gates (G0–G5)
├── contracts/
│   └── pagerduty-routing-contract.md   # values surface + AM config + test-alert contract
└── tasks.md             # Phase 2 (/speckit.tasks — not created here)
```

### Source Code (repository root)

```text
charts/observability-config/
├── values.yaml                        # pagerduty block: per-service remoteKeys (+drop dead secretName)
└── templates/
    └── external-secret.yaml           # two receivers + two routes + two key refs

values-secret.yaml.template            # pagerduty-routing-key → pagerduty-minilab + pagerduty-nas entries

tests/
└── test-observability-alerts.sh       # two-receiver/two-route assertions, key templating,
                                       # legacy-key absence, values-secret template entries,
                                       # rule-inventory-unchanged pin
```

**Structure Decision**: single existing chart, single template touched; no
schema change needed (the `pagerduty` block is un-schema'd today; the plan
keeps it un-schema'd rather than expanding schema scope — the static test
assertions pin the shape instead, matching the house pattern for this dial).

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

No violations.
