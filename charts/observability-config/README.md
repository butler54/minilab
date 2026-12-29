# observability-config

Configures the Cluster Observability Operator (COO) dashboarding and alerting for the Minilab pattern.

## Components

- **Monitoring `UIPlugin`**: enables the Red Hat build of Perses in the OpenShift console under `Observe > Dashboards (Perses)`. Disabled by default (`uiPlugin.enabled: false`) — the plugin Deployment and Perses are usage-only on this SNO and COO garbage-collects both while the plugin is absent. Re-enable with `uiPlugin.enabled: true` (e.g. in `overrides/values-observability.yaml`).
- **`MonitoringStack`**: one lightweight Prometheus (plus Thanos and Alertmanager) used to scrape external Prometheus exporters and evaluate alert rules; 30-day retention, persistent storage on the pattern's LVMS class.
- **Perses datasources and dashboards**: COO's operator-managed `accelerators-thanos-querier-datasource` supplies authenticated platform metrics in the COO project; this chart supplies the pattern-local Prometheus datasource for external components. `PersesDashboard` resources are managed as code in this chart.
- **Alertmanager to PagerDuty**: single PagerDuty receiver and default route delivered through the operator-native config Secret (`alertmanager-<stack>` with `alertmanager.yaml`, rendered by the ExternalSecret with the routing key templated from Vault — never in Git).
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
| `pagerduty.*` | External-secret mapping for the PagerDuty routing key |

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

## Notes

- Requires the COO subscription (declared in the cluster values) and the pattern's vault/external-secrets and storage prerequisites.
- Exact COO channel/CSV and CRD API versions must be verified against the target OpenShift release; see `specs/002-deploy-dashboarding/research.md`.
