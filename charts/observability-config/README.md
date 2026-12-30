# observability-config

Configures the Cluster Observability Operator (COO) dashboarding and alerting for the Minilab pattern.

## Components

- **Monitoring `UIPlugin`**: enables the Red Hat build of Perses in the OpenShift console under `Observe > Dashboards (Perses)`. Disabled by default (`uiPlugin.enabled: false`) — the plugin Deployment and Perses are usage-only on this SNO and COO garbage-collects both while the plugin is absent. Re-enable with `uiPlugin.enabled: true` (e.g. in `overrides/values-observability.yaml`).
- **`MonitoringStack`**: one lightweight Prometheus (plus Thanos and Alertmanager) used to scrape external Prometheus exporters and evaluate alert rules; 30-day retention, persistent storage on the pattern's LVMS class.
- **Perses datasources and dashboards**: COO's operator-managed `accelerators-thanos-querier-datasource` supplies authenticated platform metrics in the COO project; this chart supplies the pattern-local Prometheus datasource for external components. `PersesDashboard` resources are managed as code in this chart.
- **Alertmanager to PagerDuty**: per-service receivers and domain routing (feature 017) delivered through the operator-native config Secret (`alertmanager-<stack>` with `alertmanager.yaml`, rendered by the ExternalSecret with each service's routing key templated from Vault — never in Git). `domain="external"` alerts route to the NAS service; everything else to the minilab service.
- **RBAC**: Perses viewer/editor role bindings to OpenShift groups for controlled access.

## Configuration Surface

| Value | Purpose |
|-------|---------|
| `global.observability.enabled` | Enable/disable the whole observability configuration |
| `uiPlugin.enabled` | Console `UIPlugin` (Perses) gate, default `false`; dashboards/datasources still render and stay inert until Perses is re-enabled |
| `global.observability.stackNamespace` | Namespace hosting the stack, dashboards, and alert resources |
| `global.observability.retention` | Time-series retention for the stack (default `30d`) |
| `global.observability.storageClass` | PVC class for stack persistence (default `lvms-loopback`) |
| `global.observability.externalTargets` | List of external HTTP/HTTPS Prometheus exporter endpoints (static-IP model) |
| `global.observability.tailnetTargets` | Remote components monitored over the tailscale egress path (feature 016): one `ScrapeConfig` per entry, targeting the **stable egress service DNS name**. Fields: `name`, `serviceRef.{name,namespace}`, `scheme`, `port`, `metricsPath` (default `/metrics`), `tls.{serverName,insecureSkipVerify}` (serverName required for https), `labels` (`target` is always set to `name`). A future target (e.g. donnager-linux) is a values-only addition — it gets an availability stat automatically. |
| `global.observability.dashboards` | Additional `PersesDashboard` definitions (Dashboards-as-Code) |
| `global.observability.alertRules` | Additional `PrometheusRule` definitions |
| `global.observability.rbac.viewerGroup` / `editorGroup` | OpenShift groups granted Perses viewer/editor roles |
| `pagerduty.*` | Per-service PagerDuty dials: `minilab.remoteKey` / `nas.remoteKey` vault paths + `refreshInterval` (feature 017) |

## In-cluster workload opt-in contract (feature 016)

Selective, per-workload monitoring — **nothing is collected without an explicit
opt-in**. Both gates are required:

1. **Namespace gate**: the workload's namespace is labeled
   `monitoring.rhobs/stack: minilab` (declare the label in
   `values-prod.yaml` → `clusterGroup.namespaces`). Currently gated:
   `openshell`, `minilab-observability`.
2. **Resource gate**: a ServiceMonitor (or ScrapeConfig) shipped by the
   workload's own chart, labeled
   `app.kubernetes.io/part-of: minilab-observability`.

Reference ServiceMonitor shape and failure modes:
`specs/016-tailnet-workload-monitoring/contracts/workload-optin-contract.md`.
Opted-in workloads appear on the **Application Overview** dashboard's
"Opted-in Workload Health (stack)" panel (keyed by the namespace variable)
with no per-workload dashboard work.

## Tailnet remote targets — security posture (feature 016)

- **Home Assistant's metrics endpoint is unauthenticated**
  (`/api/prometheus` over HTTPS). Blast-radius bounding controls:
  the per-target egress netpol allow-lists exactly
  `[minilab, minilab-observability]` (FR-004) and the tailnet access grant
  is tag-scoped per target in the Tailscale admin console — nothing outside
  the cluster's two namespaces (or the tailnet grant holders) can reach it.
  Accepted posture; tightening is future work if desired.
- **TLS skip-verify on the HA scrape**: the tailnet-issued Let's Encrypt
  cert expired 2026-08-23 while the device was offline (research A10). The
  scrape pins `serverName` and skips verification, bounded by the same
  closed path. **Tighten after the cert renews** (flip
  `insecureSkipVerify: false` in `overrides/values-observability.yaml` and
  drop the justification comment).
- **Alerting side effect (recorded, accepted)**: the inherited
  `ExternalTargetDown` rule (`up == 0`, `for: 5m`, severity critical →
  PagerDuty) is selectorless and now covers the tailnet targets. Routine HA
  reboots under ~5 minutes stay quiet; longer outages (real NAS/HA
  incidents) page. Owner decision: accepted as-is; scoping the rule (e.g.
  excluding `target=~"nas|homeassistant"`) belongs to the future
  alerting-design feature (016 FR-011 deferred alerting entirely).

## Notes

- Requires the COO subscription (declared in the cluster values) and the pattern's vault/external-secrets and storage prerequisites.
- Exact COO channel/CSV and CRD API versions must be verified against the target OpenShift release; see `specs/002-deploy-dashboarding/research.md`.
