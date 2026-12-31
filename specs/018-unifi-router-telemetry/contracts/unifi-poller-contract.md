# Contract: UniFi poller values, rendering, and egress

**Feature**: `018-unifi-router-telemetry` | Phase 1 artifact

Defines the new chart's values surface, the rendered objects, the somers
egress path, the values-secrets records, and the static test coverage.
Extends the 015 egress contract (subnet-route targeting mode) and the 016
opt-in scrape contract.

## 1. Chart values — `charts/unifi-poller/values.yaml`

```yaml
global:
  unifi:
    enabled: true            # master gate; renders nothing when false

poller:
  image:
    repository: ghcr.io/unpoller/unpoller
    tag: "<exact version>"   # pinned at implementation
    digest: sha256:...       # digest pin (precedence over tag)
  resources:
    requests: {cpu: 100m, memory: 128Mi}
  metricsPort: 9130

controllers:
  tokyo-brunch:
    url: https://192.168.4.1        # bare URL (research A5); direct LAN
    accessPath: direct
  somers:
    url: https://somers.{{ .Release.Namespace }}.svc   # egress Service DNS
    accessPath: subnetRoute
    tailnetIp: 192.168.1.1
    proxyPorts: [443]

secretStore:
  name: vault-backend
  kind: ClusterSecretStore

oauth:                            # per-controller API keys (FR-005)
  refreshInterval: 5m0s
  remoteKeys:
    tokyo-brunch: secret/data/hub/unifi-tokyo-brunch
    somers: secret/data/hub/unifi-somers
```

## 2. Values-secrets records — `values-secret.yaml.template`

```yaml
  - name: unifi-tokyo-brunch
    vaultPrefixes: [hub]
    fields:
    - name: api-key
      value: ''
      onMissingValue: prompt
      vaultPolicy: validatedPatternDefaultPolicy
  - name: unifi-somers
    vaultPrefixes: [hub]
    fields:
    - name: api-key
      value: ''
      onMissingValue: prompt
      vaultPolicy: validatedPatternDefaultPolicy
```

## 3. Rendered objects (all in ns `unifi-poller`, gated on `global.unifi.enabled`)

- **Deployment**: env-configured unpoller — `UP_INFLUXDB_DISABLE=true`,
  `UP_PROMETHEUS_HTTP_LISTEN=0.0.0.0:<metricsPort>`,
  `UP_UNIFI_CONTROLLER_0_URL/_API_KEY` (tokyo-brunch),
  `UP_UNIFI_CONTROLLER_1_URL/_API_KEY` (somers via egress DNS); image
  tag+digest pinned; resources from the dials. (Exact per-controller
  API-key env var name verified at implementation against the pinned
  version; config-file fallback per research D4.)
- **ExternalSecret** `unifi-api-keys`: pulls both vault records into env-ready
  Secret keys.
- **Service** `<release>-metrics`: port `metrics` :9130.
- **ServiceMonitor**: labeled `app.kubernetes.io/part-of: minilab-observability`
  (016 opt-in contract); endpoint port `metrics`, global scrape dial.
- **Namespace** (`unifi-poller`) is declared in `values-prod.yaml`
  `clusterGroup.namespaces` with label `monitoring.rhobs/stack: minilab` —
  not rendered by this chart (single-owner rule).

## 4. Somers egress path (subnet-route mode — research D1/A1)

```yaml
apiVersion: tailscale.com/v1alpha1
kind: ProxyClass
metadata:
  name: unifi-accept-routes
  namespace: tailscale          # operator watches its own namespace
spec:
  tailscale:
    acceptRoutes: true
---
apiVersion: v1
kind: Service
metadata:
  name: somers
  namespace: unifi-poller
  annotations:
    tailscale.com/tailnet-ip: "192.168.1.1"
    tailscale.com/proxy-class: unifi-accept-routes
spec:
  type: ExternalName
  externalName: placeholder
  ports:
  - name: https
    port: 443
---
# Netpol on the operator proxy pod: ingress allow-list = unifi-poller ns
# (015 posture). Selector labels set by the operator; template follows the
# egress.yaml netpol shape keyed on the somers proxy's parent-resource labels.
```

Notes:
- ProxyClass lives in the `tailscale` namespace (015 house pattern).
- The proxy consumes tun slot 4/6 — `charts/tailscale-config/values.yaml`
  comment updated (accounting note only; no template change).
- Prerequisite chain (G0): subnet route (exists) + tailnet ACL grant
  (operator) + API keys (operator) + vault seeding.

## 5. Dashboard — `charts/observability-config/templates/perses-dashboards.yaml`

`external-components` gains per-router panels when `global.unifi.enabled`:
availability stat (poller `up` + unpoller series presence), uptime
(`unpoller_device_uptime_seconds`), site health (`unpoller_site_*`),
client counts — filtered on unpoller's per-controller/site labels (exact
series verified at implementation; research D5). Down = normal state (016
A9 semantics).

## 6. Static test coverage — `tests/test-unifi-poller.sh` (auto-in test-static)

| Assertion | Pins |
|---|---|
| Gate off → nothing renders; gate on → exactly one Deployment with both controllers' env | FR-001 |
| tokyo-brunch controller URL = `https://192.168.4.1` (bare); somers URL = the egress Service DNS | FR-002/FR-003, A5 |
| `UP_INFLUXDB_DISABLE=true`; metrics port 9130 | FR-006 |
| Image has tag AND digest (no floating/latest) | FR-010 |
| Resources == pinned dials (≤100m/128Mi) | FR-012 |
| ServiceMonitor carries both opt-in labels (ns gate via values-prod assertion; resource gate in render) | FR-006, 016 contract |
| ExternalSecret maps both remoteKeys to `unifi-<name>` vault paths | FR-005 |
| values-secret template has both `unifi-*` entries | FR-005 |
| Subnet-route mode renders ProxyClass (acceptRoutes) + egress Service (tailnet-ip 192.168.1.1, proxy-class, port 443) + netpol allow-listing exactly `unifi-poller`; direct mode renders none of these | FR-003 |
| Dashboard panels render gated on `global.unifi.enabled` | FR-008 |
| `values-prod.yaml`: `unifi-poller` namespace carries the stack label | 016 contract |

## 7. Explicit non-goals (asserted by absence)

- No alerting resources (FR-011); no router modification manifests.
- No InfluxDB/Loki outputs; no second database.
- No `tailnet-fqdn` targeting for somers (no such device); no Connector/subnet-router for the cluster (wrong direction).
- No user/pass auth as primary (FR-013 contingency only).
