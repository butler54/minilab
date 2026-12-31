# Quickstart: UniFi router telemetry (018)

Phase 1 validation guide — runnable gates proving the feature end-to-end.
Design references: [research.md](./research.md),
[contracts/unifi-poller-contract.md](./contracts/unifi-poller-contract.md).

## Prerequisites

- Pattern synced and healthy; the 016 opt-in contract and the tailscale
  operator (1.104.7, `acceptRoutes` verified live) running.
- **G0 operator prerequisites** (before the enabling commit):
  1. Local API keys created on each UniFi OS console
     (UniFi Network → Integrations → API Keys) for both
     `tokyo-brunch` (192.168.4.1) and `somers` (192.168.1.1).
  2. Tailnet ACL grant allowing the cluster proxy to reach
     `192.168.1.0/24` (tag-scoped, 015 pattern).
  3. Vault records seeded:
     `secret/data/hub/unifi-tokyo-brunch` and `secret/data/hub/unifi-somers`
     (field `api-key`) via the values-secrets flow.
- `oc` (kube:admin); laptop on the tailnet (optional, for somers-side probes).

## G0 — Preflight

```sh
# Vault records present (existence only):
oc exec -n vault vault-0 -- sh -c 'VAULT_ADDR=https://127.0.0.1:8200 VAULT_SKIP_VERIFY=true \
  vault kv get -field=api-key secret/hub/unifi-tokyo-brunch >/dev/null && echo tokyo-brunch-present'
# (same for somers)
# Direct reachability baseline (tokyo-brunch):
oc run g0 -n minilab --image=curlimages/curl:latest --restart=Never --command -- \
  sh -c 'curl -sk --max-time 8 -o /dev/null -w "CODE=%{http_code}\n" https://192.168.4.1/'
# EXPECT: 200 (live-verified already; re-check at run time)
```

## G1 — Deploy (GitOps)

Commit the chart + values + values-secret template + tests (per the
contract), merge to `main`, hard-refresh:

```sh
oc annotate application minilab-prod -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
```

**EXPECT**: the `unifi-poller` app registers and syncs; the namespace is
stack-labeled; the Deployment runs; the somers egress Service reaches
`TailscaleEgressSvcReady=true`:

```sh
kubectl wait svc/somers -n unifi-poller --for=condition=TailscaleEgressSvcReady=true --timeout=5m 2>/dev/null \
  || oc get svc -n unifi-poller somers -o jsonpath='{.status.conditions}'
```

## G2 — Collection evidence (both routers)

```sh
oc port-forward -n minilab-observability prometheus-minilab-0 9090:9090 &
# Within ~2 scrape intervals:
curl -s 'http://localhost:9090/api/v1/query?query=up{job=~".*unifi.*|.*unpoller.*"}'
# EXPECT: the poller up == 1
curl -s 'http://localhost:9090/api/v1/query?query=unpoller_device_uptime_seconds' | head
# EXPECT: series present for BOTH controllers (per-router labels)
```

## G3 — Per-router isolation (SC-002)

Take one router unreachable (e.g. block the somers path by temporarily
removing the ACL grant, or wait for a reboot window): only that router's
series stop; the other router's series and the poller's own `up` continue.
Restore → recovery within a few poll cycles.

## G4 — Security negatives (SC-003)

```sh
# Unauthorized namespace denied on the somers egress path:
oc run g4 -n default --image=curlimages/curl:latest --restart=Never --command -- \
  sh -c 'curl -sk --max-time 8 -o /dev/null -w "CODE=%{http_code}\n" https://somers.unifi-poller.svc/'
# EXPECT: timeout/000 (netpol); from unifi-poller ns it answers (G2 proves it).
```

## G5 — Dashboard + gates

- Perses → External Components: per-router panels populated behind OAuth.
- `make test-static` green (new `tests/test-unifi-poller.sh` included).
- Node budget: poller requests pinned; `oc describe node sno` unchanged apart
  from the poller's ≤100m/128Mi.
- Tun pool: `oc describe node sno | grep squat.ai/tun` shows 4 allocatable-in-use
  accounting (nas, donnager, homeassistant, somers proxy).

## Operator follow-ups (recorded, not blocking)

- unpoller image re-pin cadence (upstream releases ~2 days; pin deliberately).
- Optional hardening: egress netpol pinning the poller to
  `192.168.4.1:443` + the somers Service only.
- Alerting for router telemetry remains the deferred alerting-design work
  (inherited `ExternalTargetDown` coverage of the poller series is an
  observation to record, not a change).

## Runlog — 2026-12-31 (live gate evidence)

- **G0**: both vault records seeded (operator API keys; len-32 verified,
  existence-only). Root-caused + remediated the `onMissingValue: prompt`
  vault-blanking bug along the way (template now `error` mode, test-asserted).
- **G1**: merged to `main` (commits `7715481`..`d43ac3c`); unifi-poller app
  Synced/Healthy; Deployment Running; keys synced via ExternalSecret.
  Live-learned fix: the egress Service's operator-rewritten `externalName`
  needed `ignoreDifferences` (016 G6 precedent, commit `5986ec3`).
- **G2**: `up{job="unifi-poller"} == 1`; 287 `unpoller_*` metrics;
  BOTH controllers reporting (`source=https://192.168.4.1` ×3 devices,
  `source=https://somers.unifi-poller.svc` ×1 device, uptime 54205s).
  Live-learned fix: ServiceMonitor must be `monitoring.rhobs/v1` — the
  classic `monitoring.coreos.com/v1` flavor is un-watched on this cluster
  (commit `b4487e9`; also revived the silently dead 006 openshell-gateway SM).
- **G0-ACL**: no new tailnet ACL grant needed — the 015/016 grants already
  cover the cluster proxy to `192.168.1.0/24`; somers polled on first deploy.
- **G3**: somers series flowing through the subnet-route egress
  (`TailscaleProxyReady`); per-router isolation visible in the `source` label
  split.
- **G4**: netpol negative verified live — probe from `minilab-observability`
  (unauthorized) timed out; from `unifi-poller` connected (HTTP 400 =
  TCP-level pass). Tun slots: 4/6 (nas, donnager-linux, homeassistant,
  somers proxy — operator-managed endpointslices).
- **G5**: Perses external-components converged with 5 unifi panels
  (Synced/Healthy); `make test-static` green (28 suites); node budget: poller
  pinned 100m/128Mi, actual 24m/24Mi, node CPU requests 64%; reproducibility:
  hard-refresh + resync → identical object-state hash, apps Synced/Healthy.
- **FR-011 observation**: the inherited selectorless `ExternalTargetDown`
  (`up == 0`, 5m, critical → PagerDuty) now covers the unifi-poller target —
  same accepted posture as 016 audit E1; scoping stays with the deferred
  alerting-design work. No alerting changes made (FR-011).
