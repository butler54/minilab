# Contract: Tailnet monitoring values & rendering

**Feature**: `016-tailnet-workload-monitoring` | Phase 1 artifact

Defines the configuration surface, the rendered objects, and the assertions
that pin them. Extends the 002 observability values contract and the 015
egress values contract.

## 1. Values surface — `global.observability.tailnetTargets[]`

New schema'd key on `charts/observability-config/values.schema.json`
(sibling of `externalTargets`, which is **unchanged** — see research A1):

| Key | Type | Required | Notes |
|-----|------|----------|-------|
| `name` | string (DNS-label) | yes | unique; suffix of the rendered ScrapeConfig name |
| `serviceRef.name` | string | yes | stable egress service (015 contract name) |
| `serviceRef.namespace` | string | yes | consumer namespace of the egress service |
| `scheme` | `http` \| `https` | yes | |
| `port` | int | yes | egress service port fronting the metrics endpoint |
| `metricsPath` | string | no | default `/metrics` |
| `tls.serverName` | string | iff `scheme: https` | tailnet FQDN the remote cert is issued for |
| `tls.insecureSkipVerify` | bool | no | default `false`; `true` requires a recorded justification in the values comment (runbook-linked) |
| `labels` | object | no | static target labels; `target` is force-set to `name` |

Committed entries (overrides/values-observability.yaml):

```yaml
tailnetTargets:
- name: nas
  serviceRef: {name: nas-metrics, namespace: minilab}
  scheme: http
  port: 9100
  metricsPath: /metrics
- name: homeassistant
  serviceRef: {name: homeassistant, namespace: minilab}
  scheme: https
  port: 443
  metricsPath: /api/prometheus
  tls:
    serverName: homeassistant.story-beta.ts.net
    # research A10: tailnet-issued LE cert expired 2026-08-23 while the device
    # was offline; skip-verify is bounded by the closed egress path + netpol +
    # tailnet ACL. Tighten after the cert renews (runbook follow-up).
    insecureSkipVerify: true
```

## 2. Rendered objects — `templates/tailnet-scrape-configs.yaml`

Per entry, in `global.observability.stackNamespace`:

- One `monitoring.rhobs/v1alpha1 ScrapeConfig` named `tailnet-<name>`,
  labeled `app.kubernetes.io/part-of: minilab-observability`
  (`$stack.selectorLabel`), sync-wave "1":
  - `staticConfigs: [{targets: ["<serviceRef.name>.<serviceRef.namespace>.svc:<port>"], labels: {target: <name>, <entry labels>}}]`
  - `scheme`, `metricsPath` from the entry
  - `scrapeInterval: <global.observability.scrapeInterval>`
  - `tlsConfig: {serverName, insecureSkipVerify}` when scheme is https
- **No Service, Endpoints, or ServiceMonitor is rendered for tailnet
  targets** (research A1/A4 — the 002 model is deliberately not bent).

Selection precondition (live-verified): the stack namespace
(`minilab-observability`) carries `monitoring.rhobs/stack: minilab` and the
generated Prometheus's `scrapeConfigSelector` matches the part-of label.

## 3. Egress netpol contract change — charts/tailscale-config

`egress.targets[].allowedNamespace` (string) → **`allowedNamespaces`** (list):

```yaml
# values.yaml (per target)
- name: nas-metrics
  ...
  allowedNamespaces: [minilab, minilab-observability]
```

- Template: `ingress[].from` ranges over the list (independent OR'd
  namespaceSelector peers); all other netpol properties unchanged
  (proxy-pod selector by parent-resource labels; ports deliberately
  unrestricted per owner decision 2026-12-04).
- Every existing target migrates to the list with BOTH namespaces.
- `tests/test-tailscale-values.sh` line ~207: the single-namespace assertion
  becomes: netpol `from` contains a namespaceSelector peer for EVERY entry
  of the target's `allowedNamespaces`, and no others.
- Cross-contract rule (enforced by tests): every `tailnetTargets[].serviceRef`
  MUST resolve to an egress target whose `allowedNamespaces` includes the
  stack namespace. (Static test asserts the committed pairing; runtime
  failure mode if violated is a scrape timeout — the netpol negative test.)

## 4. Dashboard rendering — charts/observability-config/templates/perses-dashboards.yaml

`external-components` (stack namespace, `minilab-stack` datasource):
- keeps the existing implicit `up` series panel and interval variable;
- adds, per committed `tailnetTargets` entry (templated range):
  - StatChart availability: `avg_over_time(up{target="<name>"}[$interval]) * 100` — **true availability** (healthy ≈ 100; audit F1 inverted the original 002-derived unavailability idiom). Down is a normal state (research A9), never an error;
  - NAS: node panels — CPU (`rate(node_cpu_seconds_total{target="nas",mode!="idle"}[$interval])`), memory (`node_memory_*`), disk (`node_disk_*`), filesystem (`node_filesystem_*`);
  - HA: process panels — CPU (`rate(process_cpu_seconds_total{target="homeassistant"}[$interval])`), resident memory (`process_resident_memory_bytes{target="homeassistant"}`), uptime (`process_start_time_seconds`).

`application-overview` (COO namespace): adds a generic opted-in-workload
panel row (up / resource usage) keyed on the existing `namespace` variable so
any OptInContract workload appears without per-workload dashboard work.

## 5. Test coverage (auto-included in `make test-static`)

| Suite | New assertions |
|---|---|
| `test-observability-configurability.sh` | `--set` a tailnetTarget → exactly one ScrapeConfig renders with static target FQDN `name.namespace.svc:port`, part-of label, `target` label, interval == global dial; https entry renders tlsConfig; `--set` with https and no serverName is rejected by schema |
| `test-observability-dashboards.sh` | committed entries render per-target availability stats + NAS/HA panels; panels reference the `minilab-stack` datasource; queries filtered by `target` label |
| `test-tailscale-values.sh` | netpol from-list == `allowedNamespaces` exactly; every committed tailnetTarget's serviceRef maps to an egress target allow-listing the stack namespace |
| `validate-pattern-config.sh` | unchanged — helm lint/template picks up the new template and schema |

## 6. Explicit non-goals (now test-asserted)

- No ServiceMonitor/PodMonitor/Service/Endpoints rendered for tailnet targets.
- No new app-of-apps entry, namespace, or subscription.
- No alerting resources of any kind (FR-011).
- No per-target scrape interval overrides (FR-012).
- donnager-linux appears nowhere (FR-013) — the committed-set assertion in
  `tests/test-observability-configurability.sh` pins the rendered
  ScrapeConfig set to exactly the declared tailnetTargets. Its future entry
  is valid the moment its exporter exists; nothing else may need to change.
