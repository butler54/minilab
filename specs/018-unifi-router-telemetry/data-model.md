# Data Model: UniFi router telemetry (018)

Entities and validation rules from the spec's FRs and the research decisions.

## RouterTarget (chart values entity)

One UniFi controller to poll. Two committed: `tokyo-brunch`, `somers`.

| Field | Type | Rules |
|---|---|---|
| name | string | DNS-label-safe, unique; used in resource names and labels |
| url | string | Bare HTTPS URL (no `:8443` — research A5); direct IP for tokyo-brunch, in-cluster egress Service DNS for somers |
| credential | object | vault record reference (`unifi-<name>`); local API key auth (user/pass is the FR-013 contingency, not primary) |
| accessPath | enum `direct` \| `subnetRoute` | `direct` needs no extra machinery; `subnetRoute` renders the egress Service + ProxyClass + netpol |

Validation: exactly two committed targets; the `subnetRoute` target renders
its egress objects; the direct target renders none.

## ControllerCredential (secret entity)

| Attribute | Rule |
|---|---|
| Vault records | `secret/data/hub/unifi-tokyo-brunch`, `secret/data/hub/unifi-somers` — field `api-key` |
| Delivery | ExternalSecret → poller env per controller; never in Git (FR-005) |
| Rotation | vault-only change; no manifest edit |
| Failure mode | missing record → poller fails visibly for THAT controller (auth error in logs); the other router unaffected (FR-007) |

## PollerInstance (workload entity)

| Attribute | Rule |
|---|---|
| Count | exactly ONE unpoller workload (FR-001) |
| Image | pinned exact tag + digest (FR-010) |
| Config | env-based multi-controller: controller 0 = tokyo-brunch (direct), controller 1 = somers (egress DNS); `UP_INFLUXDB_DISABLE=true`; Prometheus output `:9130` (FR-006) |
| Resources | pinned requests ≤100m CPU / ≤128Mi (FR-012, SC-007) |
| Namespace | `unifi-poller`, labeled `monitoring.rhobs/stack: minilab` (016 opt-in contract) |
| Scrape | ServiceMonitor labeled `app.kubernetes.io/part-of: minilab-observability`, port `metrics`, global dial |
| Isolation | per-controller auth/poll failures isolated (FR-007); poller-down state visible via its own `up` series |

## EgressPath (somers subnet-route entity)

| Attribute | Rule |
|---|---|
| ProxyClass | `unifi-accept-routes` — `spec.tailscale.acceptRoutes: true` (live-verified field on operator 1.104.7) |
| Egress Service | ExternalName `somers` in the poller namespace, annotated `tailscale.com/tailnet-ip: "192.168.1.1"` + `tailscale.com/proxy-class: unifi-accept-routes`, port 443 |
| Netpol | ingress allow-list on the proxy pod: `unifi-poller` namespace only (015 posture; negative-testable, FR-003/SC-003) |
| Pool accounting | consumes tun slot 4/6 (research A2) |
| Prerequisite chain (G0) | subnet route advertised+approved (exists, owner-confirmed) → tailnet ACL grant for the cluster proxy to 192.168.1.0/24 (operator) → poller reachability |
| Failure mode | grant missing → visible denial, no fallback path (FR-004) |

## RouterPanel (dashboard entity)

| Attribute | Rule |
|---|---|
| Availability | the poller's `up` series + per-controller unpoller series presence; down is a normal state (016 A9 semantics) |
| Panels | per-router uptime (`unpoller_device_uptime_seconds`), site health (`unpoller_site_*`), client counts — exact series verified at implementation (research D5) |
| Surface | `external-components` dashboard (stack datasource), behind cluster OAuth |

## Validation-rule traceability

- FR-001 → PollerInstance count = 1, multi-controller config asserted by the static suite.
- FR-002/FR-003 → RouterTarget accessPath renders (or does not render) the egress objects; netpol allow-list asserted.
- FR-005 → ControllerCredential vault mapping asserted in values-secret template + ExternalSecret render.
- FR-006 → ServiceMonitor labels + port + dial asserted; Influx disabled asserted.
- FR-007 → per-controller isolation documented + live-gated (SC-002).
- FR-010 → image pin asserted (no floating tags).
- FR-012 → pinned requests asserted.
