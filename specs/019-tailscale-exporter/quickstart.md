# Quickstart: Tailscale tailnet telemetry

**Branch**: `019-tailscale-exporter` | **Date**: 2027-01-02

Runnable validation for the whole feature. Gates are executed in order; each lists expected evidence. Contracts: [tailscale-exporter-contract.md](./contracts/tailscale-exporter-contract.md); entities: [data-model.md](./data-model.md).

## Prerequisites (operator, once)

- `oc` logged in to the minilab cluster; checkout on branch `019-tailscale-exporter`.
- The `butler54/containers` maintainer handoff applied: `tailscale-exporter` added to the `standard-ghcr.yml` image matrix and the workflow run green (image exists at `ghcr.io/butler54/tailscale-exporter`, multi-arch manifest pushed). Capture the amd64 digest:

```sh
skopeo inspect --format '{{.Digest}}' docker://ghcr.io/butler54/tailscale-exporter:latest
```

## G0 — OAuth client + vault preflight (blocking)

1. Tailscale admin console → Settings → OAuth clients → generate a client with the read-only scopes (research A5). Copy the client ID and secret (shown once).
2. Put both values into `~/values-secret-minilab.yaml` under the `tailscale-exporter-oauth` entry (`client-id`, `client-secret`), then seed:

```sh
./pattern.sh make load-secrets        # prompt mode banned (017); error mode fails loudly on empty
# verify (existence/length only, never echo):
oc exec -n vault vault-0 -- sh -c 'export VAULT_ADDR=https://127.0.0.1:8200 VAULT_SKIP_VERIFY=true; \
  vault kv get -field=client-id secret/hub/tailscale-exporter-oauth | wc -c; \
  vault kv get -field=client-secret secret/hub/tailscale-exporter-oauth | wc -c'
# EXPECT: two non-zero lengths
```

**Gate**: both fields seeded. No seed ⇒ the ExternalSecret never syncs ⇒ pod blocked (fail-closed, contract §4).

## G1 — Deploy (GitOps)

```sh
bash tests/test-tailscale-exporter.sh    # EXPECT: "tailscale exporter validation passed"
make test-static                          # EXPECT: green incl. the new suite
# merge to main per the house flow, then:
oc annotate application minilab-prod -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
oc get app -n vp-gitops tailscale-exporter -w
# EXPECT: Synced/Healthy
oc get pods -n tailscale-exporter --no-headers
# EXPECT: 1/1 Running
oc get externalsecret -n tailscale-exporter tailscale-exporter-oauth-es \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].reason}{"\n"}'
# EXPECT: SecretSynced (or "Ready" reason per ESO version)
```

## G2 — Collection evidence (both routers' worth of tailnet data)

```sh
oc port-forward -n minilab-observability prometheus-minilab-0 9090:9090 &
curl -s http://localhost:9090/api/v1/query \
  --data-urlencode 'query=up{job=~".*tailscale-exporter.*"}' | jq -r '.data.result[].value[1]'
# EXPECT: 1
for q in tailscale_up tailscale_devices_info tailscale_users_info tailscale_dns_magic_dns \
         tailscale_keys_info tailscale_tailnet_settings_info; do
  curl -s http://localhost:9090/api/v1/query --data-urlencode "query=$q" \
    | jq -r '.data.result | length' | xargs -I{} echo "$q: {} series"
done
# EXPECT: tailscale_up >= 1 (==1); every other family >= 1 series
```

## G3 — Machine-metrics exclusion (SC-002, contract §6)

```sh
curl -s http://localhost:9090/api/v1/query --data-urlencode \
  'query=count({__name__=~"tailscaled_.*|tailscale_machine.*"}) or vector(0)' \
  | jq -r '.data.result[0].value[1]'
# EXPECT: 0
oc get servicemonitor -A --no-headers | grep -c tailscale
# EXPECT: exactly 1 (the exporter's own; no per-device targets)
```

## G4 — Fail-closed negative (FR-005)

```sh
# delete the Secret only (vault record intact) — pod recovers on next sync (proves the chain)
# real negative: point a scratch render at a missing record name:
helm template t charts/tailscale-exporter -f values-global.yaml -n tailscale-exporter \
  --set oauth.remoteKey=secret/data/hub/nonexistent >/dev/null && \
  oc get secret -n tailscale-exporter tailscale-exporter-oauth >/dev/null 2>&1 || echo "chain OK"
# Static side is already asserted by the test suite (§4); live: the pod's env
# secretKeyRef references only the synced Secret name.
```

## G5 — Budget + reproducibility

```sh
oc get deploy -n tailscale-exporter -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
# EXPECT: requests {cpu:100m, memory:128Mi}, no limits
oc describe node sno | grep -A4 "Allocated resources"   # EXPECT: budget otherwise unchanged
oc delete ns tailscale-exporter
oc annotate application minilab-prod -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
# EXPECT: namespace recreated; identical working state (SC-006)
```

## FR-011-adjacent observation (record, do not change)

The inherited selectorless `ExternalTargetDown` rule (`up == 0`, 5m, critical → PagerDuty) covers the exporter target; scoping stays with the deferred alerting-design work. Record in the runlog at closeout.

## Operator follow-ups (recorded, not blocking)

- Upstream re-pin cadence (~2/week): bump `EXPORTER_TAG` → rebuild → update the pattern digest. Deliberate two-step (research D2).
- Mixin dashboards/alerts → Perses conversion: recorded follow-up (clarification 2027-01-02, option A).
