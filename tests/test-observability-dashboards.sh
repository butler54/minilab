#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/observability-config"
values="$root/values-global.yaml"

rendered=$(helm template observability-config "$chart" -f "$values")

# Three PersesDashboards must render in the configured stack namespace.
for dashboard in openshift-system-overview application-overview external-components; do
  echo "$rendered" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "'"$dashboard"'")' - >/dev/null \
    || { echo "missing dashboard: $dashboard"; exit 1; }
done

# The external dashboard must reference the stack datasource.
external_datasources=$(echo "$rendered" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "external-components") | .. | select(.kind? == "PrometheusTimeSeriesQuery") | .spec.datasource' -)
[[ "$external_datasources" == *"minilab-stack"* ]] \
  || { echo "external dashboard does not reference stack datasource"; exit 1; }

# UIPlugin is gated off by default (usage-only console plugin + Perses; COO
# garbage-collects both while the plugin is absent). Dashboards and the stack
# datasource still render, inert until the plugin is re-enabled.
if echo "$rendered" | yq e 'select(.kind == "UIPlugin") | .metadata.name' - | grep -qx monitoring; then
  echo "UIPlugin renders despite uiPlugin.enabled=false"; exit 1
fi
echo "$rendered" | yq e 'select(.kind == "PersesDatasource" and .metadata.name == "minilab-stack")' - >/dev/null \
  || { echo "stack PersesDatasource missing"; exit 1; }

# Opting back in renders the UIPlugin with Perses enabled.
optin=$(helm template observability-config "$chart" -f "$values" --set uiPlugin.enabled=true)
echo "$optin" | yq e 'select(.kind == "UIPlugin") | .spec.monitoring.perses.enabled' - | grep -qx 'true' \
  || { echo "UIPlugin does not enable Perses when uiPlugin.enabled=true"; exit 1; }

# Platform-backed dashboards live in COO's project and use its operator-managed
# authenticated default Thanos datasource rather than a duplicate custom proxy.
for dashboard in openshift-system-overview application-overview; do
  echo "$rendered" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "'"$dashboard"'") | .metadata.namespace' - \
    | grep -qx 'openshift-cluster-observability-operator' \
    || { echo "platform dashboard $dashboard is not in the COO project"; exit 1; }
done
application_variable=$(echo "$rendered" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "application-overview") | .spec.config.variables[0].spec.plugin.spec' -)
echo "$application_variable" | yq e 'has("metricName")' - | grep -qx 'false' \
  || { echo "application namespace variable uses unsupported metricName"; exit 1; }

# --- Feature 016: tailnet target panels (rendered with the committed overlay) ---
tt=$(helm template observability-config "$chart" -f "$values" -f "$root/overrides/values-observability.yaml")
ext=$(echo "$tt" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "external-components")' -)

# Per-target availability stats for both committed entries, averaged over the
# interval variable and filtered by the target label (research A9 semantics).
# Audit F1 fix: the stat must be TRUE availability (healthy ~100) — assert the
# 002-era inverted idiom ((1 - avg_over_time) * 100 = unavailability) is gone.
for tgt in nas homeassistant; do
  q=$(echo "$ext" | yq e ".spec.config.panels[\"avail-$tgt\"].spec.queries[0].spec.plugin.spec.query" -)
  [[ "$q" == *"up{target=\"$tgt\"}"* && "$q" == *"[\$interval]"* ]] \
    || { echo "avail-$tgt availability query wrong: $q"; exit 1; }
  [[ "$q" == *"avg_over_time(up{target=\"$tgt\"}"* ]] \
    || { echo "avail-$tgt must be TRUE availability (avg_over_time * 100): $q"; exit 1; }
  [[ "$q" != *"(1 - avg_over_time"* ]] \
    || { echo "avail-$tgt still uses the inverted unavailability idiom: $q"; exit 1; }
done

# NAS node panels + HA process panels exist and filter by the target label.
for panel in nasCpu nasMemory nasDisk nasFilesystem; do
  q=$(echo "$ext" | yq e ".spec.config.panels[\"$panel\"].spec.queries[0].spec.plugin.spec.query" -)
  [[ "$q" == *'target="nas"'* ]] || { echo "$panel must filter by target=\"nas\": $q"; exit 1; }
done
for panel in haCpu haMemory haUptime; do
  q=$(echo "$ext" | yq e ".spec.config.panels[\"$panel\"].spec.queries[0].spec.plugin.spec.query" -)
  [[ "$q" == *'target="homeassistant"'* ]] || { echo "$panel must filter by target=\"homeassistant\": $q"; exit 1; }
done

# Every new panel references the stack datasource (like the 002 panels).
n_new=$(echo "$ext" | yq e '[.spec.config.panels | to_entries[] | select(.key | test("^avail-|^nas|^ha"))] | length' -)
n_ds=$(echo "$ext" | yq e '[.spec.config.panels | to_entries[] | select(.key | test("^avail-|^nas|^ha")) | select(.value.spec.queries[0].spec.plugin.spec.datasource.name == "minilab-stack")] | length' -)
[ "$n_new" = "$n_ds" ] && [ "$n_new" -gt 0 ] \
  || { echo "new panels must all use the minilab-stack datasource ($n_ds/$n_new)"; exit 1; }

# Every panel has a layout item — no orphaned panels.
n_items=$(echo "$ext" | yq e '.spec.config.layouts[0].spec.items | length' -)
n_refs=$(echo "$ext" | yq e '[.spec.config.layouts[0].spec.items[].content["$ref"]] | length' -)
[ "$n_items" = "$n_refs" ] || { echo "layout items missing refs"; exit 1; }

# A values-only future target (donnager) gets its availability stat with NO
# other panels — FR-010 (dry-run the quickstart's future-addition case).
future=$(helm template observability-config "$chart" -f "$values" \
  --set 'global.observability.tailnetTargets[0].name=donnager-linux' \
  --set 'global.observability.tailnetTargets[0].serviceRef.name=donnager-linux' \
  --set 'global.observability.tailnetTargets[0].serviceRef.namespace=minilab' \
  --set 'global.observability.tailnetTargets[0].scheme=http' \
  --set 'global.observability.tailnetTargets[0].port=9100' \
  | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "external-components")' -)
echo "$future" | yq e '.spec.config.panels["avail-donnager-linux"].spec.queries[0].spec.plugin.spec.query' - | grep -q 'target="donnager-linux"' \
  || { echo "future target did not get an availability stat"; exit 1; }
n_future=$(echo "$future" | yq e '.spec.config.panets // .spec.config.panels | keys | map(select(test("^nas|^ha")))| length' - 2>/dev/null || echo "$future" | yq e '.spec.config.panels | keys | map(select(test("^nas|^ha"))) | length' -)
[ "$n_future" = "0" ] || { echo "future target must not add nas/ha panels, got $n_future"; exit 1; }

# --- Feature 016 (US2): generic opt-in panel on application-overview ------
app=$(echo "$tt" | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "application-overview")' -)
q=$(echo "$app" | yq e '.spec.config.panels["optedInUp"].spec.queries[0].spec.plugin.spec.query' -)
[[ "$q" == *'namespace=~"$namespace"'* ]] \
  || { echo "optedInUp must key on the namespace variable: $q"; exit 1; }
echo "$app" | yq e '.spec.config.panels["optedInUp"].spec.queries[0].spec.plugin.spec.datasource.name' - | grep -qx 'minilab-stack' \
  || { echo "optedInUp must pin the stack datasource"; exit 1; }
n_opt=$(echo "$app" | yq e '[.spec.config.layouts[0].spec.items[].content["$ref"]] | map(. == "#/spec/panels/optedInUp") | map(select(. == true)) | length' -)
[ "$n_opt" = "1" ] || { echo "optedInUp missing a layout item"; exit 1; }

# FR-006: no blanket-include anywhere — the stack selectors must stay label-
# matched (no wildcard/empty matchLabels on resourceSelector/namespaceSelector).
ms=$(echo "$tt" | yq e 'select(.kind == "MonitoringStack" and .metadata.name == "minilab")' -)
echo "$ms" | yq e '.spec.resourceSelector.matchLabels["app.kubernetes.io/part-of"]' - | grep -qx 'minilab-observability' \
  || { echo "stack resourceSelector must stay label-matched (no blanket include)"; exit 1; }
echo "$ms" | yq e '.spec.namespaceSelector.matchLabels["monitoring.rhobs/stack"]' - | grep -qx 'minilab' \
  || { echo "stack namespaceSelector must stay label-matched (no blanket include)"; exit 1; }

# FR-008 (audit C1): the opt-in contract's NAMESPACE gate is pinned here —
# the committed gated namespaces must carry the stack label in values-prod.
prod="$root/values-prod.yaml"
for gated_ns in openshell minilab-observability; do
  labels=$(yq e ".clusterGroup.namespaces.$gated_ns.labels[\"monitoring.rhobs/stack\"] // \"\"" "$prod" 2>/dev/null)
  [ "$labels" = "minilab" ] || { echo "namespace $gated_ns must carry the monitoring.rhobs/stack=minilab gate label (values-prod)"; exit 1; }
done

printf 'observability dashboards validation passed\n'
