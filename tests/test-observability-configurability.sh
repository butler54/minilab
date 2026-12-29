#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/observability-config"
values="$root/values-global.yaml"

rendered=$(helm template observability-config "$chart" -f "$values" \
  --set 'global.observability.externalTargets[0].url=http://192.168.1.50:9100/metrics' \
  --set 'global.observability.dashboards[0].name=my-app' \
  --set 'global.observability.dashboards[0].title=My App' \
  --set 'global.observability.dashboards[0].panels[0].name=reqRate' \
  --set 'global.observability.dashboards[0].panels[0].title=Request Rate' \
  --set 'global.observability.dashboards[0].panels[0].query=rate(http_requests_total[5m])' \
  --set 'global.observability.alertRules[0].name=my-rules' \
  --set 'global.observability.alertRules[0].rules[0].name=HighErrors' \
  --set 'global.observability.alertRules[0].rules[0].expr=rate(errors_total[5m]) > 10')

# Values-added external target produces a ServiceMonitor + Endpoints without chart edits.
echo "$rendered" | yq e 'select(.kind == "Endpoints" and .metadata.name == "external-0") | .subsets[0].addresses[0].ip' - | grep -q '192.168.1.50' \
  || { echo "external target not rendered"; exit 1; }
echo "$rendered" | yq e 'select(.kind == "ServiceMonitor" and .metadata.name == "external-0") | .spec.selector.matchLabels["external-target"]' - | grep -q '0' \
  || { echo "external ServiceMonitor not rendered"; exit 1; }

# Values-added dashboard appears in the rendered set.
echo "$rendered" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "my-app")' - >/dev/null \
  || { echo "values-added dashboard not rendered"; exit 1; }

# Values-added alert rule is active.
echo "$rendered" | yq e 'select(.kind == "PrometheusRule" and .metadata.name == "my-rules") | .spec.groups[].rules[] | select(.alert == "HighErrors") | .expr' - | grep -q 'errors_total' \
  || { echo "values-added alert rule not rendered"; exit 1; }

# Invalid dashboard name must be rejected by the chart schema.
if helm template observability-config "$chart" -f "$values" \
    --set 'global.observability.dashboards[0].name=Bad Name!' \
    --set 'global.observability.dashboards[0].title=x' \
    --set 'global.observability.dashboards[0].panels[0].name=p' \
    --set 'global.observability.dashboards[0].panels[0].title=t' \
    --set 'global.observability.dashboards[0].panels[0].query=q' >/dev/null 2>&1; then
  echo "invalid dashboard name was not rejected"; exit 1
fi

# --- Feature 016: tailnetTargets → ScrapeConfig rendering -------------------
tt_rendered=$(helm template observability-config "$chart" -f "$values" \
  --set 'global.observability.tailnetTargets[0].name=probe' \
  --set 'global.observability.tailnetTargets[0].serviceRef.name=nas-metrics' \
  --set 'global.observability.tailnetTargets[0].serviceRef.namespace=minilab' \
  --set 'global.observability.tailnetTargets[0].scheme=http' \
  --set 'global.observability.tailnetTargets[0].port=9100' \
  --set 'global.observability.tailnetTargets[1].name=probe-tls' \
  --set 'global.observability.tailnetTargets[1].serviceRef.name=homeassistant' \
  --set 'global.observability.tailnetTargets[1].serviceRef.namespace=minilab' \
  --set 'global.observability.tailnetTargets[1].scheme=https' \
  --set 'global.observability.tailnetTargets[1].port=443' \
  --set 'global.observability.tailnetTargets[1].metricsPath=/api/prometheus' \
  --set 'global.observability.tailnetTargets[1].tls.serverName=homeassistant.story-beta.ts.net' \
  --set 'global.observability.tailnetTargets[1].tls.insecureSkipVerify=true')

# Exactly one ScrapeConfig per entry; stable egress FQDN + part-of label + target label.
n_sc=$(echo "$tt_rendered" | yq e 'select(.kind == "ScrapeConfig") | .metadata.name' - | grep -c '^tailnet-')
[ "$n_sc" = "2" ] || { echo "expected 2 ScrapeConfigs, got $n_sc"; exit 1; }
echo "$tt_rendered" | yq e 'select(.kind == "ScrapeConfig" and .metadata.name == "tailnet-probe") | .spec.staticConfigs[0].targets[0]' - | grep -q '^nas-metrics\.minilab\.svc:9100$' \
  || { echo "tailnet-probe target must be the stable egress FQDN"; exit 1; }
echo "$tt_rendered" | yq e 'select(.kind == "ScrapeConfig" and .metadata.name == "tailnet-probe") | .metadata.labels["app.kubernetes.io/part-of"]' - | grep -q 'minilab-observability' \
  || { echo "ScrapeConfig must carry the stack part-of label (scrapeConfigSelector)"; exit 1; }
echo "$tt_rendered" | yq e 'select(.kind == "ScrapeConfig" and .metadata.name == "tailnet-probe") | .spec.staticConfigs[0].labels.target' - | grep -q '^probe$' \
  || { echo "ScrapeConfig must carry the target label"; exit 1; }

# NO Service/Endpoints/ServiceMonitor is rendered for tailnet targets (research A1/A4).
echo "$tt_rendered" | yq e 'select(.kind == "Service" and .metadata.name == "tailnet-probe")' - | grep -q . \
  && { echo "tailnet target must NOT render a Service"; exit 1; } || true

# https entry renders tlsConfig; interval always equals the global dial (no per-target override, FR-012).
echo "$tt_rendered" | yq e 'select(.kind == "ScrapeConfig" and .metadata.name == "tailnet-probe-tls") | .spec.tlsConfig.serverName' - | grep -q 'homeassistant.story-beta.ts.net' \
  || { echo "https tailnet target must render tlsConfig.serverName"; exit 1; }
for sc in tailnet-probe tailnet-probe-tls; do
  iv=$(echo "$tt_rendered" | yq e "select(.kind == \"ScrapeConfig\" and .metadata.name == \"$sc\") | .spec.scrapeInterval" -)
  [ "$iv" = '"30s"' ] || [ "$iv" = "30s" ] || { echo "ScrapeConfig $sc interval must equal the global dial, got $iv"; exit 1; }
done

# Schema gates: https without serverName rejected; missing serviceRef rejected; bad name rejected.
if helm template observability-config "$chart" -f "$values" \
    --set 'global.observability.tailnetTargets[0].name=x' \
    --set 'global.observability.tailnetTargets[0].serviceRef.name=a' \
    --set 'global.observability.tailnetTargets[0].serviceRef.namespace=b' \
    --set 'global.observability.tailnetTargets[0].scheme=https' \
    --set 'global.observability.tailnetTargets[0].port=443' >/dev/null 2>&1; then
  echo "https tailnet target without tls.serverName was not rejected"; exit 1
fi
if helm template observability-config "$chart" -f "$values" \
    --set 'global.observability.tailnetTargets[0].name=x' \
    --set 'global.observability.tailnetTargets[0].scheme=http' \
    --set 'global.observability.tailnetTargets[0].port=9100' >/dev/null 2>&1; then
  echo "tailnet target without serviceRef was not rejected"; exit 1
fi
if helm template observability-config "$chart" -f "$values" \
    --set 'global.observability.tailnetTargets[0].name=Bad Name!' \
    --set 'global.observability.tailnetTargets[0].serviceRef.name=a' \
    --set 'global.observability.tailnetTargets[0].serviceRef.namespace=b' \
    --set 'global.observability.tailnetTargets[0].scheme=http' \
    --set 'global.observability.tailnetTargets[0].port=9100' >/dev/null 2>&1; then
  echo "invalid tailnet target name was not rejected"; exit 1
fi

# --- Feature 016 (US3): committed-overlay cadence — no per-target overrides ---
committed=$(helm template observability-config "$chart" -f "$values" -f "$root/overrides/values-observability.yaml")
for sc_name in tailnet-nas tailnet-homeassistant; do
  iv=$(echo "$committed" | yq e "select(.kind == \"ScrapeConfig\" and .metadata.name == \"$sc_name\") | .spec.scrapeInterval" -)
  [ "$iv" = '"60s"' ] || [ "$iv" = "60s" ] \
    || { echo "committed ScrapeConfig $sc_name interval must be the overlay dial 60s, got $iv"; exit 1; }
  echo "$committed" | yq e "select(.kind == \"ScrapeConfig\" and .metadata.name == \"$sc_name\") | .spec | has(\"scrapeTimeout\")" - | grep -qx 'false' \
    || { echo "committed ScrapeConfig $sc_name must not override scrapeTimeout"; exit 1; }
done
n_sc=$(echo "$committed" | yq e 'select(.kind == "ScrapeConfig") | .metadata.name' - | grep -c '^tailnet-')
[ "$n_sc" = "2" ] || { echo "committed overlay must render exactly 2 tailnet ScrapeConfigs, got $n_sc"; exit 1; }

# FR-013 (audit E2): the committed set is EXACTLY the declared targets —
# nothing else (donnager-linux appears nowhere) may sneak into a render.
sc_names=$(echo "$committed" | yq e 'select(.kind == "ScrapeConfig") | .metadata.name' - | grep '^tailnet-' | sort | tr '\n' ' ')
[ "$sc_names" = "tailnet-homeassistant tailnet-nas " ] \
  || { echo "rendered tailnet ScrapeConfig set must be exactly tailnet-nas + tailnet-homeassistant, got: $sc_names"; exit 1; }
echo "$sc_names" | grep -q "donnager" \
  && { echo "FR-013 violated: donnager-linux rendered"; exit 1; } || true

printf 'observability configurability validation passed\n'