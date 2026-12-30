#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/observability-config"
values="$root/values-global.yaml"

rendered=$(helm template observability-config "$chart" -f "$values")

# The Alertmanager config Secret must carry the per-service PagerDuty
# structure (feature 017, contracts/pagerduty-routing-contract.md §3/§6).
amsec=$(echo "$rendered" | python3 -c "
import sys, yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get('kind') == 'ExternalSecret' and d.get('metadata',{}).get('name') == 'alertmanager-minilab':
        print(d['spec']['target']['template']['data']['alertmanager.yaml'])
")
# Exactly two receivers, per-service named, both Events-API-v2 with send_resolved.
n_recv=$(echo "$amsec" | yq e '.receivers | length' -)
[ "$n_recv" = "2" ] || { echo "expected exactly 2 receivers, got $n_recv"; exit 1; }
for r in pagerduty-minilab pagerduty-nas; do
  echo "$amsec" | yq e ".receivers[] | select(.name == \"$r\") | .pagerduty_configs[0].routing_key" - | grep -q . \
    || { echo "receiver $r missing its pagerduty_configs routing_key"; exit 1; }
  echo "$amsec" | yq e ".receivers[] | select(.name == \"$r\") | .pagerduty_configs[0].send_resolved" - | grep -qx 'true' \
    || { echo "receiver $r must set send_resolved: true (test-alert auto-resolve, FR-008)"; exit 1; }
done
# Root default route -> minilab; child route matcher domain=external -> nas.
echo "$amsec" | yq e '.route.receiver' - | grep -qx 'pagerduty-minilab' \
  || { echo "root route must default to pagerduty-minilab (fail-safe direction)"; exit 1; }
echo "$amsec" | yq e '.route.routes[0].receiver' - | grep -qx 'pagerduty-nas' \
  || { echo "child route must target pagerduty-nas"; exit 1; }
echo "$amsec" | yq e '.route.routes[0].matchers[0]' - | grep -q 'domain = "external"' \
  || { echo "child route must match domain = \"external\""; exit 1; }
# Both keys templated from per-service data refs.
echo "$amsec" | grep -q 'routing_key: {{ .minilab_key }}' \
  || { echo "minilab receiver must template {{ .minilab_key }}"; exit 1; }
echo "$amsec" | grep -q 'routing_key: {{ .nas_key }}' \
  || { echo "nas receiver must template {{ .nas_key }}"; exit 1; }
# NO legacy single-key residue.
echo "$amsec" | grep -q '{{ .routing_key }}' \
  && { echo "legacy {{ .routing_key }} templating still present"; exit 1; } || true
echo "$rendered" | grep -q 'pagerduty-routing-key' \
  && { echo "legacy pagerduty-routing-key reference still rendered"; exit 1; } || true
# The ExternalSecret data maps both per-service remoteRefs.
esdata=$(echo "$rendered" | python3 -c "
import sys, yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get('kind') == 'ExternalSecret' and d.get('metadata',{}).get('name') == 'alertmanager-minilab':
        print(yaml.dump(d['spec']['data'], default_flow_style=False))
")
echo "$esdata" | grep -q 'secret/data/global/pagerduty-minilab' \
  || { echo "ExternalSecret missing pagerduty-minilab remoteRef"; exit 1; }
echo "$esdata" | grep -q 'secret/data/global/pagerduty-nas' \
  || { echo "ExternalSecret missing pagerduty-nas remoteRef"; exit 1; }
# The values-secrets template declares both per-service records, not the legacy one.
vst="$root/values-secret.yaml.template"
grep -q 'name: pagerduty-minilab' "$vst" || { echo "values-secret template missing pagerduty-minilab entry"; exit 1; }
grep -q 'name: pagerduty-nas' "$vst" || { echo "values-secret template missing pagerduty-nas entry"; exit 1; }
grep -q 'name: pagerduty-routing-key' "$vst" && { echo "legacy pagerduty-routing-key entry still in values-secret template"; exit 1; } || true

# One PrometheusRule per domain, selected by the stack resourceSelector label.
for rule in minilab-system-alerts minilab-application-alerts minilab-external-alerts; do
  echo "$rendered" | yq e 'select(.kind == "PrometheusRule" and .metadata.name == "'"$rule"'") | .metadata.labels["app.kubernetes.io/part-of"]' - | grep -q 'minilab-observability' \
    || { echo "PrometheusRule $rule missing stack selector label"; exit 1; }
done

# Each domain rule must define at least one alert.
for rule in minilab-system-alerts minilab-application-alerts minilab-external-alerts; do
  count=$(echo "$rendered" | yq e 'select(.kind == "PrometheusRule" and .metadata.name == "'"$rule"'") | .spec.groups[].rules | length' - | tail -1)
  [ "$count" -ge 1 ] || { echo "PrometheusRule $rule has no rules"; exit 1; }
done

printf 'observability alerts validation passed\n'