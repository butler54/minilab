# Research: UniFi router network telemetry (018)

Phase 0 output. House style (per the 016 FR-015 precedent): inherited
assumptions are challenged explicitly before the design converges; decisions
follow the verdicts. Live facts verified 2026-12-30; upstream facts from
official tailscale/unpoller documentation.

## Assumption challenge

| # | Inherited assumption | Origin | Challenge | Verdict |
|---|---|---|---|---|
| A1 | Tailscale egress targets are tailnet devices (FQDN/100.x IPs) — the 015 `tailnet-fqdn` model | 015 egress design | An IP behind a subnet router is NOT a tailnet IP. Official operator docs (validated Jun 2026) add a first-class mechanism: ProxyClass `spec.tailscale.acceptRoutes: true` + ExternalName Service annotated `tailscale.com/tailnet-ip: <ip-behind-subnet-router>` (+ optional `tailscale.com/proxy-class`). Live-verified: our operator 1.104.7's ProxyClass CRD carries `acceptRoutes` (boolean). | **EXTENDED.** The 015 model gains a second targeting mode; the fqdn mode is untouched. |
| A2 | Egress proxies consume a tun slot each | 015 device-plugin pool (6 slots, 3 used) | The subnet-egress proxy is a standalone operator proxy StatefulSet like the others — it runs tun-mode under the same ProxyClass/SCC machinery. | **UPHELD.** The somers proxy consumes slot 4/6; record against the pool (FR-acceptance in spec US2/AC4). |
| A3 | Accepted routes may hijack the cluster's own return traffic | tailscale issue #20620 (return traffic follows accepted Pod CIDR via tailscale0) | The bug triggers when an accepted route COVERS the cluster's Pod/Service CIDR. Our route is 192.168.1.0/24; the cluster CIDR is 10.128.0.0/23-range (OVN) — no overlap. | **NOT AFFECTED.** Recorded as the known upstream caveat; re-check if the advertised routes ever grow to overlap cluster CIDRs. |
| A4 | unpoller needs a local user/pass (the classic recipe) | unpoller docs "controller login" | unpoller supports LOCAL API keys on newer UniFi OS consoles: `api_key` per controller stanza / `UP_UNIFI_*_API_KEY` env, exclusive of user/pass; the underlying library sends `X-API-Key`. | **UPHELD (owner's choice).** Local API keys are the primary auth; the user/pass fallback (spec FR-013) is demoted to a contingency if a console's Network Server is too old to mint keys. |
| A5 | Controller URLs need the `:8443` suffix | unpoller legacy examples | UniFi OS consoles are picky: the docs and a 2026 field report both say use the bare HTTPS URL (no port). tokyo-brunch verified live at `https://192.168.4.1` (API 401 unauthenticated). | **CORRECTED.** Bare HTTPS URLs for both controllers. |
| A6 | The tailnet is flat — any node reaches any target | tailnet default posture | Our tailnet uses ACL grants (015 per-target tags; the somers path needs a grant for the cluster proxy to reach 192.168.1.0/24). Owner flagged this ("may need network ACL"). | **UPHELD.** The ACL grant is a G0 operator prerequisite (FR-004); before it, the failure is a visible denial. |
| A7 | The stack scrapes only stack-labeled namespaces via the opt-in contract | 016 contract | The poller is a NEW workload in a NEW namespace — the contract applies directly: label the namespace `monitoring.rhobs/stack: minilab`, ship a part-of ServiceMonitor. | **UPHELD.** The poller opts in exactly like openshell-gateway did. |
| A8 | New monitoring components are heavyweight | 010-era SNO frugality | unpoller is a single small Go container; upstream default env-config; no DB required (Influx disabled); requests pinned. | **UPHELD.** One workload ≤100m/128Mi fits the node budget with ~3 CPU / ~5 Gi of request headroom. |

## Design decisions (post-challenge)

### D1 — Poller: single unpoller, new pattern chart

**Decision**: one `charts/unifi-poller` chart rendering: namespace
(`unifi-poller`, stack-labeled), Deployment (env-configured multi-controller
unpoller, `UP_INFLUXDB_DISABLE=true`, `UP_PROMETHEUS_HTTP_LISTEN=:9130`,
`UP_UNIFI_CONTROLLER_0_*` = tokyo-brunch, `_1_*` = somers via the egress
Service DNS name), ExternalSecret (per-router API keys), metrics Service
(:9130), ServiceMonitor (part-of `minilab-observability`).

**Rationale**: A1/A7/A8 + spec FR-001/FR-006. Multi-controller env config is
upstream-supported; one workload polls both routers; the chart owns its
blast radius (namespace, netpol) without touching observability-config's
collection surface.

**Alternatives rejected**: two poller deployments (isolation without
benefit — FR-007 isolation comes from per-controller failure handling inside
unpoller); folding into observability-config (couples a workload into a
config-only chart); a generic exporter (none matches unpoller's maturity).

### D2 — tokyo-brunch access: direct LAN

**Decision**: controller URL `https://192.168.4.1` (bare URL, A5); the
poller namespace has no restrictive netpol initially (cluster default-allow
egress); an optional egress netpol allowing only `192.168.4.1:443` is
recorded as future hardening.

**Rationale**: live-verified cluster reachability (HTTP 200 from a pod in ns
`minilab`); no extra machinery.

### D3 — somers access: official subnet-route egress

**Decision**: new ProxyClass `unifi-accept-routes`
(`spec.tailscale.acceptRoutes: true`) + ExternalName Service
`somers.unifi-poller.svc` annotated `tailscale.com/tailnet-ip: "192.168.1.1"`
+ `tailscale.com/proxy-class: unifi-accept-routes`, ports `[443]`; the
poller's controller URL becomes
`https://somers.unifi-poller.svc` (bare, per A5). An ingress netpol on the
operator proxy pod allow-lists the `unifi-poller` namespace only (015
pattern; negative-testable).

**Rationale**: A1/A2/A3/A6 — the official mechanism, live-supported by our
operator; the proxy consumes tun slot 4/6; the ACL grant is the G0
prerequisite; the netpol keeps the 015 posture (explicit namespace
allow-list).

**Alternatives rejected**: `tailnet-fqdn` targeting (no somers device
exists); running tailscale inside the poller pod (new component, ad-hoc
auth-key management — violates the operator-first posture); a subnet-router
Connector (exposes the CLUSTER to the tailnet — wrong direction).

### D4 — Credentials: per-router local API keys via values-secrets

**Decision**: vault records `unifi-tokyo-brunch` and `unifi-somers`
(`vaultPrefixes: [hub]`, field `api-key`, `onMissingValue: prompt`), wired
into the poller's env per controller. The per-controller env var name for
API keys is verified at implementation against the pinned unpoller version
(upstream documents `UP_UNIFI_DEFAULT_API_KEY`; the per-controller analogue
follows the `_CONTROLLER_n_` scheme; the config-file fallback covers any
gap).

**Rationale**: A4 + spec FR-005/FR-013. Rotation is a vault-only change.

### D5 — Scrape & dashboard

**Decision**: ServiceMonitor (port `metrics` :9130, global dial) via the
016 opt-in contract; dashboard panels added to `external-components`
keyed on unpoller's per-controller/site labels (availability stat +
uptime/WAN/client panels; exact series verified at implementation —
`unpoller_device_uptime_seconds`, `unpoller_site_*` are the documented
anchors).

**Rationale**: A7 + FR-008. The poller's own `up` series is the availability
anchor; per-router distinction comes from unpoller's controller/site labels
(verify at implementation; the dashboards filter on `site_name` upstream).

## Live facts index (2026-12-30)

- Cluster pod in ns `minilab` → `https://192.168.4.1`: HTTP 200 (direct LAN
  reachability, spec US1/AC2). UniFi OS API: 401 unauthenticated at
  `/proxy/network/integration/v1/` (controller alive, credentials needed).
- `oc get crd proxyclasses.tailscale.com`:
  `spec.tailscale.acceptRoutes: boolean` present (operator 1.104.7).
- Tailnet device list (24 devices): no "somers"; no visible subnet-route
  adverts from the operator's Mac client; owner confirms 192.168.1.0/24 is
  a subnet route and flags the ACL grant (FR-004 prerequisite).
- Tun pool: 3 of 6 slots used (nas, donnager-linux, homeassistant proxies);
  somers takes 4/6.

## Open items for implementation

- Pin the unpoller image (exact tag + digest from ghcr.io at implementation
  time; upstream releases ~2-day cadence — v5.x line).
- Verify the per-controller API-key env var name on the pinned version
  (config-file fallback documented in D4).
- Verify unpoller's per-controller metric labels for the dashboard queries
  (D5).
- G0 operator prerequisites: local API keys on both consoles; tailnet ACL
  grant for the cluster proxy to 192.168.1.0/24 (tag-scoped, 015 pattern);
  vault seeding of both records.
