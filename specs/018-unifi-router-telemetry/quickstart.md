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
