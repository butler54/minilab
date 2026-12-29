# Quickstart: Selective workload and tailnet monitoring (016)

Phase 1 validation guide. Proves the feature end-to-end against the live
cluster. Prerequisites, gates with exact commands, expected outcomes. Design
references: [research.md](./research.md), [contracts](./contracts/).

## Prerequisites

- Pattern synced and healthy (all apps Synced except the documented tailscale
  `externalName` drift).
- Remote endpoints up (verified 2026-12-29, re-verify if stale):
  - NAS exporter: `curl -s http://nas.story-beta.ts.net:9100/metrics | head -1` → `# HELP ...`
  - HA endpoint: `curl -ks https://homeassistant.story-beta.ts.net/api/prometheus | head -1` → `# HELP ...`
- Operator access: `oc` (kube:admin), laptop on the tailnet.
- Known posture going in: HA cert expired (research A10) — scrapes use
  `insecureSkipVerify` until it renews.

## G0 — Pre-change baseline

```sh
# Monitoring namespace is BLOCKED from the egress path today (live negative proof):
oc run g0 -n minilab-observability --image=curlimages/curl:latest --restart=Never --command -- \
  sh -c 'curl -sS --max-time 8 -o /dev/null -w "%{http_code}" http://nas-metrics.minilab.svc:9100/metrics; echo " exit=$?"'
# EXPECT: 000 / exit=28 (timeout) — netpol blocks; this is the FR-004 before-state.
oc delete pod g0 -n minilab-observability --wait=false
```

## G1 — Deploy (GitOps)

Commit the contract changes (values + templates + tests per
[tailnet-monitoring-contract.md](./contracts/tailnet-monitoring-contract.md)),
push to the feature branch, merge to `main`, hard-refresh the two apps:

```sh
oc annotate application observability-config -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
oc annotate application tailscale-config   -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
```

**EXPECT**: both apps Synced/Healthy; two ScrapeConfigs exist:

```sh
oc get scrapeconfig -n minilab-observability
# tailnet-nas, tailnet-homeassistant — each labeled app.kubernetes.io/part-of=minilab-observability
```

## G2 — Scrape evidence (the design-validation gate)

```sh
# From the stack Prometheus, both targets up within two intervals (~2 min):
oc exec -n minilab-observability prometheus-minilab-0 -c prometheus -- \
  promtool query instant http://localhost:9090 'up{target=~"nas|homeassistant"}'
# or via the service:
curl -s "http://minilab-prometheus.minilab-observability.svc:9090/api/v1/query?query=up{target=~\"nas|homeassistant\"}" | python3 -m json.tool
```

**EXPECT**: `up == 1` for both targets (this proves the ExternalName DNS
chain resolves at scrape time — the one unverified step flagged in research).
Then confirm real series:

```sh
curl -s "http://minilab-prometheus.../api/v1/query?query=node_os_info{target=\"nas\"}"      # NAS host info
curl -s "http://minilab-prometheus.../api/v1/query?query=process_start_time_seconds{target=\"homeassistant\"}"  # HA process start (uptime = time() - start)
```

Also re-run the G0 probe from `minilab-observability` — **EXPECT 200 now**
(netpol widening live).

## G3 — Dashboards (Perses)

Open Observe → Dashboards (Perses) → External Components:
- per-target availability stats for `nas` and `homeassistant` near 100%;
- NAS CPU/memory/disk/filesystem panels populated;
- HA process panels populated.

Application Overview: openshell-gateway (the existing opted-in workload)
remains visible alongside the generic opt-in panels.

## G4 — Isolation & failure behavior (spec SC-002)

1. Negative netpol (SC-005): run the G0 probe from an unauthorized namespace
   (e.g. `default`): **EXPECT timeout**.
2. Target-down: stop/restart Home Assistant (or wait for an update window);
   within two intervals its availability stat reads down, panels empty, and
   the NAS target keeps reporting `up == 1` — no cascading effect.
3. Tailnet proxy restart: `oc delete pod -n tailscale -l tailscale.com/parent-resource=homeassistant`;
   expect a one-interval scrape gap then automatic recovery.

## G5 — Opt-in round-trip (spec SC-003/SC-004)

```sh
# Opt in: label a throwaway ServiceMonitor's namespace + resource per contracts/workload-optin-contract.md
# (or reuse a test workload in an already-labeled namespace), push, sync.
# EXPECT: its `up` series appears within two intervals on application-overview.
# Opt out: remove the resource gate, push, sync.
# EXPECT: series gone within two intervals; dashboards unaffected.
```

## G6 — Static gates & closure

```sh
make validate-observability   # incl. new tailnet rendering + dashboard assertions
make validate-tailscale       # netpol list assertion
make test-static              # full suite green
```

## Operator follow-ups (recorded, not blocking)

- HA cert renewal (tailnet LE) → then set `insecureSkipVerify: false` and
  remove the justification comment (one-line values change + runbook note).
- Alerting design for remote targets: explicitly future work (FR-011). The
  inherited `ExternalTargetDown` rule now covers the tailnet targets
  (accepted posture — see the README security-posture section); scoping it
  belongs to that future feature.
- donnager-linux: add a `tailnetTargets` entry when its exporter exists.
  The values-only addition is reproducibly dry-run-verified by the
  future-target assertion in `tests/test-observability-dashboards.sh`
  (a donnager entry renders its availability stat and nothing else).

---

## Runlog 2026-12-29 — feature executed (all gates)

| Gate | Result | Evidence |
|---|---|---|
| G0 baseline | timeout from `minilab-observability` (pre-change, netpol blocked) | `CODE=000 EXIT=28` |
| G1 deploy | both apps Synced; `tailnet-nas` + `tailnet-homeassistant` live in <1 min after refresh | `oc get scrapeconfig` |
| G2 scrape (design-validation) | `up=1` for BOTH targets — ExternalName DNS chain resolves at scrape time; `node_os_info=1` (NAS), HA RSS 691 MB; G0 re-probe from the stack ns → **200** | Prometheus instant queries |
| G3 dashboards | live external-components carries all 12 panels; panel queries return live data (NAS CPU 35.2%, HA uptime ~2.9 d) | PersesDashboard live object + queries |
| G4 isolation | unauthorized ns (`default`) still blocked; homeassistant proxy outage → `up=0` for exactly one interval (10:15:03) with auto-recovery while nas stayed 1 | Prometheus range query |
| G5 opt-in round-trip | throwaway ServiceMonitor in the labeled stack ns collected (~2 min, `up=1`); deleted → series vanish; nuance: collection stops at once, instant-query visibility is bounded by Prometheus's ~5 min lookback | fixture lifecycle |
| G6 gates | `make test-static` 28/28; validate-cluster compatible; **argo-healthcheck ALL PASS — first time since 015** (permanent tailscale externalName OutOfSync ended via app-level `ignoreDifferences`; jqPath is CRD-pruned — jsonPointers is the working form, live-learned) | pattern gates |

**US3 guarantees**: stack resources unchanged live (prometheus 100m/256Mi;
node budget flat 63% CPU / 67% memory requests); committed ScrapeConfigs pin
the 60s dial with no per-target overrides; cross-contract pairing
(tailnetTarget ↔ egress allow-list) static-asserted with a negative test.

**Operator follow-ups (unchanged)**: HA tailnet cert renewal → flip
`insecureSkipVerify: false`; alerting design is future work; donnager-linux
is a values-only entry when its exporter exists (dry-run verified: an
availability stat renders with zero template changes).
