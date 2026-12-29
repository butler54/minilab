# Data Model: Selective workload and tailnet monitoring (016)

Entities and their validation rules, derived from the spec's FRs and the
research decisions. All entities are Git-declared configuration objects.

## TailnetTarget (values entity — `global.observability.tailnetTargets[]`)

One remote component to be monitored over the tailscale egress path.

| Field | Type | Rules (validation) |
|---|---|---|
| `name` | string | DNS-label-safe, unique in the list; becomes the ScrapeConfig name suffix and the default `target` label value (FR-003 isolation) |
| `serviceRef.name` | string | REQUIRED — the stable egress service name (e.g. `nas-metrics`); MUST NOT be a ts-* statefulset name or a raw tailnet IP (research D1) |
| `serviceRef.namespace` | string | REQUIRED — the consumer namespace hosting the egress service (e.g. `minilab`) |
| `scheme` | enum `http\|https` | REQUIRED |
| `port` | int | REQUIRED — the egress service port that fronts the metrics endpoint |
| `metricsPath` | string | default `/metrics` |
| `tls.serverName` | string | REQUIRED when `scheme: https` — the tailnet FQDN the remote cert is issued for |
| `tls.insecureSkipVerify` | bool | default `false`; `true` requires a recorded justification (research A10 — HA's expired cert) surfaced in the runbook |
| `labels` | map | static target labels; `target` is always set to `name` (merge order: entry labels win) |

**Relationships**: each entry renders exactly one `ScrapeConfig` in the stack
namespace; it references (by convention, not by owner ref) one egress service
from feature 015's `egress.targets[]`. The referenced egress target's netpol
allow-list MUST include the stack namespace (see the tailnet contract).

**Lifecycle**: add = one values entry (FR-010); remove = delete the entry;
both converge through the standard sync path. A future `donnager-linux` entry
is valid the moment its exporter exists on the remote host.

**State**: none beyond Git state — the rendered ScrapeConfig is a projection.

## ScrapeProfile (rendered resource — `monitoring.rhobs/v1alpha1 ScrapeConfig`)

The per-target collection definition owned by the monitoring stack.

| Attribute | Value / Rule |
|---|---|
| Name / namespace | `tailnet-<target.name>` in the stack namespace |
| Selection labels | `app.kubernetes.io/part-of: minilab-observability` (stack's `scrapeConfigSelector` — live-verified); namespace carries `monitoring.rhobs/stack: minilab` |
| staticConfigs | one target: `<serviceRef.name>.<serviceRef.namespace>.svc:<port>` (stable egress DNS, resolved at scrape time) |
| scheme / path / tls | from the TailnetTarget entry |
| interval | `global.observability.scrapeInterval` (60s dial, FR-012 / research A6) |
| isolation | one ScrapeConfig per target — a failing target's series stop without affecting any other target (FR-003) |

## OptInContract (in-cluster selection contract)

The single mechanism by which an in-cluster user workload is monitored
(FR-006/007, research D5).

| Attribute | Rule |
|---|---|
| Namespace gate | namespace labeled `monitoring.rhobs/stack: minilab` |
| Resource gate | a ServiceMonitor (or ScrapeConfig) labeled `app.kubernetes.io/part-of: minilab-observability`, shipped by the workload's own chart |
| Opt-in | one change: apply both gates (one change if the namespace is already labeled) |
| Opt-out | remove the resource gate (or the namespace gate) |
| Default | NOT opted in — no blanket monitoring (FR-006) |
| Visibility | opted-in workloads appear on the application dashboard's generic panels keyed by the namespace variable |

Validation rules: the contract must be unambiguous per workload (a resource
without the namespace gate produces nothing; a namespace gate alone produces
nothing). See `contracts/workload-optin-contract.md`.

## AvailabilityPanel (dashboard entity)

Per-target dashboard state derived from the `up` metric.

| Attribute | Rule |
|---|---|
| Up | `up{target="<name>"} == 1` within the last scrape interval |
| Down | series absent or 0 — a **normal state** for remote targets (research A9), rendered as availability percentage, never a dashboard error |
| Panels | availability stat per target; NAS: `node_*` CPU/memory/disk/filesystem; HA: `process_*`; all queries filtered by the `target` label |

## Validation-rule traceability

- FR-002/FR-010 → TailnetTarget shape is data-only (no chart surgery per entry).
- FR-003 → ScrapeProfile-per-target (no shared scrape config).
- FR-004 → the egress netpol `allowedNamespaces` list (per 015's egress target values) must contain both the consumer namespace and the stack namespace; enforced by the tailscale test suite.
- FR-006/007 → OptInContract gates; absence of gates = absence of collection (asserted by the observability tests via render assertions).
- FR-012 → ScrapeProfile interval is the global dial; no per-target overrides.
