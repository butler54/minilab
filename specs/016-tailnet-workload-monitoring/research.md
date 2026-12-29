# Research: Selective workload and tailnet monitoring (016)

Phase 0 output. Every inherited observability assumption is challenged first
(spec FR-015); the design decisions below are only valid with those verdicts
recorded. Evidence gathered live on 2026-12-29 plus repo research
(subagent-assisted, file:line citations).

## Assumption challenge (FR-015) — inherited observability positions

| # | Inherited assumption | Origin | Challenge | Verdict |
|---|---|---|---|---|
| A1 | External targets are static-IP HTTP exporters (`externalTargets` renders Service + manual Endpoints + ServiceMonitor) | 002 design (scrape-configs.yaml) | Endpoints `addresses[].ip` requires an IP literal (Kubernetes API validation; tests only exercise IP literals — test-observability-configurability.sh:8, test-monitoring-config.sh:60). Tailnet targets are DNS-named, proxied, and in HA's case HTTPS with SNI. | **SUPERSEDED for tailnet targets.** `externalTargets` remains valid for true static-IP exporters; 016 must not bend it to DNS targets. |
| A2 | ScrapeConfig CRD was evaluated and rejected in favor of Service+Endpoints+ServiceMonitor | 002 research.md:44 | Live: `scrapeconfigs.monitoring.rhobs` CRD exists; the generated Prometheus (from MonitoringStack `minilab`) selects ScrapeConfigs with `scrapeConfigSelector: {app.kubernetes.io/part-of: minilab-observability}` + `scrapeConfigNamespaceSelector: {monitoring.rhobs/stack: minilab}` — the exact same contract as ServiceMonitors (live-verified 2026-12-29). Schema carries `staticConfigs`, `tlsConfig`, `scheme`, `metricsPath`, `scrapeInterval`, `relabelings`. | **SUPERSEDED.** 002's rejection was sound for its constraint set (static IPs); it does not hold for DNS-based tailnet targets. 016 adopts ScrapeConfig. |
| A3 | Egress proxy netpol allows exactly one consumer namespace (`allowedNamespace: minilab`) | 015 egress design (egress.yaml:43-47, asserted test-tailscale-values.sh:207-208) | Live negative test 2026-12-29: from ns `minilab-observability`, `curl ts-nas-metrics-g94k4.tailscale.svc:9100` times out (netpol blocks; only `minilab` allowed). The scraper lives in `minilab-observability`. | **SUPERSEDED (evolved).** The single-namespace model cannot host a monitoring consumer. Evolve to an explicit `allowedNamespaces` list; the ports-open posture (owner decision 2026-12-04) is separately upheld. |
| A4 | ServiceMonitor can scrape the tailnet path | Implicit in "monitor through the egress services" | prometheus-operator skips ExternalName services when generating targets; the ts-* headless services are portless (`ports: <none>`), so a ServiceMonitor endpoint cannot select a port. | **REJECTED.** Neither the ExternalName consumer service nor the ts-* headless service is ServiceMonitor-scrapable. Confirms A2's ScrapeConfig choice. |
| A5 | external-components dashboard discovers targets implicitly (panels query raw `up`; every job becomes a series) | 002 dashboard (perses-dashboards.yaml:275-355) | With per-target ScrapeConfigs the `up` series carry job/instance labels; per-target panels need explicit label keys, and remote targets go down by design (HA reboots) so availability must read as a percentage, not an error state. | **UPHELD with amendment.** Keep the implicit-`up` panels; add explicit per-target labels at scrape time and per-target availability/resource panels alongside. |
| A6 | 60s scrape cadence is the pattern-owned dial | 010 (values-observability scrapeInterval: 60s) | Cost check: node_exporter ~220 KB per scrape ≈ 3.7 KB/s over WireGuard; HA payload smaller. Negligible vs the SNO budget. | **UPHELD.** ScrapeConfigs ride the same dial; no per-target cadence overrides. |
| A7 | User-workload monitoring rides the COO MonitoringStack; platform UWM stays off | 002 + 010 (UWM never enabled; 010 contract forbids enabling it) | Re-challenged for this feature: would platform UWM be better for in-cluster user workloads? No — 010's CPU rationale stands, the COO stack already exists with the label contract, and Perses queries it. | **UPHELD.** COO stack remains the only user-workload surface. |
| A8 | 30d retention on lvms-loopback covers everything the stack scrapes | 002/003 | Remote-target series add ~2 targets × modest cardinality; storage delta negligible. | **UPHELD.** |
| A9 | Remote targets are always-up infrastructure | 002 availability semantics (`avg_over_time(up[30d])`) | HA reboots for updates; NAS is mostly-up; targets are intermittently unreachable by nature (and the spec's own edge cases say so). | **SUPERSEDED.** Availability panels report percentage availability; down is a normal state, never a dashboard error. |
| A10 | TLS on the HA endpoint verifies with its tailnet name | Spec assumption "verified reachable" (016 specify research) | Live 2026-12-29: HA serves `CN=homeassistant.story-beta.ts.net`, Let's Encrypt, **expired Aug 23 2026** (the device was offline 98 days; renewal pending). Strict verification fails today. | **AMENDED.** Scrape with `tlsConfig.serverName` set AND `insecureSkipVerify: true`, recorded as bounded posture (closed tailnet path + netpol + ACL); cert renewal is an operator follow-up — tighten when renewed. |
| A11 | Only stack-labeled namespaces can host scrape resources | MonitoringStack namespaceSelector (monitoring-stack.yaml:27-29) | The ScrapeConfigs render in `minilab-observability`, which carries the stack label (values-prod.yaml:24-29). The consumer ns `minilab` is NOT stack-labeled — irrelevant to this design (no scrape resources live there). | **UPHELD.** Note recorded for future in-cluster ServiceMonitors in ns `minilab`. |
| A12 | Dashboards render unconditionally from the chart template; values dashboards are the extension surface | 002 (perses-dashboards.yaml gated only by observability.enabled) | Per-target resource panels (node_exporter, HA process metrics) exceed the values-dashboard schema (name/title/panels/query); they belong in the template next to the existing 002 dashboards. | **UPHEDED → template extension.** Extend `external-components` in-template; values dashboards remain for user-added simple panels. |

## Design decisions (post-challenge)

### D1 — Scrape mechanism: ScrapeConfig CRD, one per target

**Decision**: render `monitoring.rhobs/v1alpha1 ScrapeConfig` per tailnet target
in the stack namespace, labeled `app.kubernetes.io/part-of: minilab-observability`,
with `staticConfigs` targeting the **stable egress service DNS name** (e.g.
`nas-metrics.minilab.svc:9100`), never the ts-* statefulset name (which embeds
a hash) and never a raw tailnet IP.

**Rationale**: A1/A2/A4 — the only mechanism the live stack selects that can
express DNS targets; the egress service name is 015's documented stable
contract (kube-dns resolves the ExternalName chain at scrape time).

**Alternatives rejected**: `externalTargets` static-IP model (A1);
ServiceMonitor against ts-* or ExternalName services (A4); PodMonitor on the
proxy pods (scrapes the proxy, not the target).

### D2 — Netpol: explicit multi-namespace allow-list

**Decision**: `egress.targets[].allowedNamespace` (string) → `allowedNamespaces`
(list) in charts/tailscale-config values; template ranges over the list
(NetworkPolicy `from:` entries are OR'd); values carry
`[minilab, minilab-observability]` per target; the test assertion at
test-tailscale-values.sh:207-208 evolves to assert the list.

**Rationale**: A3 — explicit, minimal, per-target; no label-selector widening
(a cluster-wide ns label would be broader than an explicit list).

### D3 — Values surface: `global.observability.tailnetTargets[]`

**Decision**: new schema'd key on the observability surface:
`{name, serviceRef {name, namespace}, scheme, port, metricsPath, tls {serverName, insecureSkipVerify}, labels}`.
Renders exactly one ScrapeConfig per entry in the stack namespace. donnager
(FR-010) and any future target = one values entry (its egress service already
exists for all three 015 targets).

**Alternatives rejected**: reusing `externalTargets` (A1 — wrong model);
putting ScrapeConfigs in tailscale-config (couples the egress chart to the
monitoring stack; observability owns collection).

### D4 — Target profiles

- **nas**: `nas-metrics.minilab.svc:9100`, http, `/metrics`, labels
  `{target: nas}`. Verified 200/218 KB via the proxy path (015 G5) and over
  the tailnet.
- **homeassistant**: `homeassistant.minilab.svc:443`, https,
  `/api/prometheus`, `tls {serverName: homeassistant.story-beta.ts.net,
  insecureSkipVerify: true}` (A10), labels `{target: homeassistant}`.
  Verified 200 with real exposition (process_*, python_gc, HA metrics),
  unauthenticated.

### D5 — Opt-in contract for in-cluster user workloads

**Decision**: keep the existing label-based contract as THE single mechanism
(namespace label `monitoring.rhobs/stack: minilab` + resource label
`app.kubernetes.io/part-of: minilab-observability` on a ServiceMonitor the
workload's own chart ships), formalized in a contract doc + runbook.

**Rationale**: examination per FR-008 —
- *label-based (kept)*: per-workload, owner-shipped, GitOps-native, already
  live (openshell-gateway); opt-in is one change in an already-labeled
  namespace (two if the namespace is new — acceptable, explicit).
- *values-listed targets (rejected)*: centralizes other charts' resources into
  observability values; couples charts; drifts from the owner-shipped pattern.
- *annotation-based (rejected)*: Prometheus selection needs ServiceMonitor
  objects regardless; annotations add nothing.
- Blanket namespace-include (rejected): violates the owner's
  "not everything" requirement (FR-006).

Application dashboard: add generic panels keyed on the existing namespace
variable so any opted-in workload appears without per-workload dashboard work.

### D6 — Dashboards

Extend `external-components` (template): per-target availability stat
(`up` keyed on the `target` label), NAS node panels (CPU/memory/disk/
filesystem from `node_*`), HA process panels (`process_*`), keeping the
interval variable and the implicit `up` series panel. Availability reads as a
percentage (A9). Extend `application-overview` with the generic opt-in
resource row (D5).

## Live evidence index (2026-12-29)

- Prometheus scrape selectors incl. `scrapeConfigSelector` — `oc get prometheuses.monitoring.rhobs -n minilab-observability minilab`.
- ScrapeConfig CRD schema (`staticConfigs`, `tlsConfig`, …) — `oc get crd scrapeconfigs.monitoring.rhobs`.
- Netpol negative test: `minilab-observability` → ts-* :9100 = timeout (blocked); `minilab` → 200 (015 G5).
- HA endpoint: 200 unauthenticated, real exposition; cert CN=homeassistant.story-beta.ts.net, LE E7, **expired 2026-08-23**.
- NAS exporter: 200 / 218 KB over tailnet and via proxy path.
- No ScrapeConfigs exist in-cluster yet; no repo template renders them.

## Open items for implementation (not blockers)

- HA cert renewal (operator; tighten `insecureSkipVerify` afterwards).
- Prometheus resolving the ExternalName chain: kube-dns handles CNAME chains;
  the implementation gate must prove the first successful scrape end-to-end
  (quickstart G2) before the design is considered validated.
