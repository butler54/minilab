#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/unifi-poller"
values="$root/values-global.yaml"

render() { helm template unifi-poller "$chart" -f "$values" -n unifi-poller "$@"; }

# Gate off → nothing renders (FR-001 master switch).
n_off=$(render --set global.unifi.enabled=false 2>/dev/null | grep -c "^kind:" || true)
[ "$n_off" = "0" ] || { echo "gate off must render nothing, got $n_off objects"; exit 1; }

rendered=$(render)

# --- US1: poller machinery --------------------------------------------------
# Exactly one Deployment, both controllers' env, bare URLs (research A5).
dep=$(echo "$rendered" | yq e 'select(.kind == "Deployment" and .metadata.name == "unifi-poller")' -)
[ -n "$dep" ] || { echo "Deployment unifi-poller missing"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "UP_UNIFI_CONTROLLER_0_URL") | .value' - | grep -qx 'https://192.168.4.1' \
  || { echo "controller 0 URL must be the bare https://192.168.4.1"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "UP_UNIFI_CONTROLLER_1_URL") | .value' - | grep -qx 'https://somers.unifi-poller.svc' \
  || { echo "controller 1 URL must be the somers egress Service DNS"; exit 1; }
for i in 0 1; do
  echo "$dep" | yq e ".spec.template.spec.containers[0].env[] | select(.name == \"UP_UNIFI_CONTROLLER_${i}_API_KEY\") | .valueFrom.secretKeyRef" - | grep -q . \
    || { echo "controller $i API key must come from the unifi-api-keys Secret"; exit 1; }
done
echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "UP_INFLUXDB_DISABLE") | .value' - | grep -qx 'true' \
  || { echo "UP_INFLUXDB_DISABLE must be true (Prometheus-only, FR-006)"; exit 1; }
# Image pin: tag AND digest, no floating.
img=$(echo "$dep" | yq e '.spec.template.spec.containers[0].image' -)
echo "$img" | grep -qE '^ghcr.io/unpoller/unpoller:v[0-9][^@]*@sha256:[0-9a-f]{64}$' \
  || { echo "image must be exact tag + sha256 digest, got: $img"; exit 1; }
# Resources pinned (FR-012/SC-007).
echo "$dep" | yq e '.spec.template.spec.containers[0].resources.requests.cpu' - | grep -qx '100m' \
  || { echo "poller CPU request must be 100m"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].resources.requests.memory' - | grep -qx '128Mi' \
  || { echo "poller memory request must be 128Mi"; exit 1; }

# Service + ServiceMonitor (016 opt-in resource gate).
svc=$(echo "$rendered" | yq e 'select(.kind == "Service" and .metadata.name == "unifi-poller")' -)
echo "$svc" | yq e '.spec.ports[0].port' - | grep -qx '9130' \
  || { echo "metrics port must be 9130"; exit 1; }
sm=$(echo "$rendered" | yq e 'select(.kind == "ServiceMonitor" and .metadata.name == "unifi-poller")' -)
echo "$sm" | yq e '.metadata.labels["app.kubernetes.io/part-of"]' - | grep -qx 'minilab-observability' \
  || { echo "ServiceMonitor missing the part-of resource gate (016 contract)"; exit 1; }
echo "$sm" | yq e '.spec.endpoints[0].port' - | grep -qx 'metrics' \
  || { echo "ServiceMonitor endpoint must target the metrics port"; exit 1; }

# ExternalSecret maps both per-router remoteKeys (FR-005).
es=$(echo "$rendered" | yq e 'select(.kind == "ExternalSecret" and .metadata.name == "unifi-api-keys")' -)
echo "$es" | yq e '.spec.data[] | select(.secretKey == "tokyo-brunch") | .remoteRef.key' - | grep -qx 'secret/data/hub/unifi-tokyo-brunch' \
  || { echo "tokyo-brunch remoteKey wrong"; exit 1; }
echo "$es" | yq e '.spec.data[] | select(.secretKey == "somers") | .remoteRef.key' - | grep -qx 'secret/data/hub/unifi-somers' \
  || { echo "somers remoteKey wrong"; exit 1; }
echo "$es" | yq e '.spec.data[0].remoteRef.property' - | grep -qx 'api-key' \
  || { echo "remoteRef property must be api-key"; exit 1; }

# values-secret template carries both unifi entries (FR-005).
vst="$root/values-secret.yaml.template"
grep -q 'name: unifi-tokyo-brunch' "$vst" || { echo "values-secret template missing unifi-tokyo-brunch"; exit 1; }
grep -q 'name: unifi-somers' "$vst" || { echo "values-secret template missing unifi-somers"; exit 1; }

# --- US2: somers subnet-route egress ----------------------------------------
pc=$(echo "$rendered" | yq e 'select(.kind == "ProxyClass" and .metadata.name == "unifi-accept-routes")' -)
echo "$pc" | yq e '.spec.tailscale.acceptRoutes' - | grep -qx 'true' \
  || { echo "ProxyClass must set acceptRoutes: true"; exit 1; }
echo "$pc" | yq e '.metadata.namespace' - | grep -qx 'tailscale' \
  || { echo "ProxyClass must live in the tailscale namespace (015 house pattern)"; exit 1; }
esvc=$(echo "$rendered" | yq e 'select(.kind == "Service" and .metadata.name == "somers")' -)
echo "$esvc" | yq e '.metadata.annotations["tailscale.com/tailnet-ip"]' - | grep -qx '192.168.1.1' \
  || { echo "somers egress Service must target tailnet-ip 192.168.1.1"; exit 1; }
echo "$esvc" | yq e '.metadata.annotations["tailscale.com/proxy-class"]' - | grep -qx 'unifi-accept-routes' \
  || { echo "somers egress Service must reference the accept-routes ProxyClass"; exit 1; }
echo "$esvc" | yq e '.spec.type' - | grep -qx 'ExternalName' \
  || { echo "somers egress Service must be ExternalName"; exit 1; }
echo "$esvc" | yq e '.spec.ports[0].port' - | grep -qx '443' \
  || { echo "somers egress Service must expose 443"; exit 1; }
np=$(echo "$rendered" | yq e 'select(.kind == "NetworkPolicy" and .metadata.name == "egress-proxy-somers")' -)
sel=$(echo "$np" | yq e '.spec.podSelector.matchLabels["tailscale.com/parent-resource"]' -)
[ "$sel" = "somers" ] || { echo "netpol must select the somers proxy pod"; exit 1; }
peers=$(echo "$np" | yq e '[.spec.ingress[0].from[].namespaceSelector.matchLabels["kubernetes.io/metadata.name"]] | join(",")' -)
[ "$peers" = "unifi-poller" ] || { echo "netpol must allow-list exactly unifi-poller, got: $peers"; exit 1; }

# Direct mode (hypothetical) renders NO egress objects — accessPath gating.
alt=$(render --set 'controllers.somers.accessPath=direct')
n_alt=$(echo "$alt" | grep -c "unifi-accept-routes" || true)
[ "$n_alt" = "0" ] || { echo "direct mode must not render the subnet-route egress objects"; exit 1; }

# --- values-prod wiring -------------------------------------------------------
prod=$(python3 -c '
import yaml, sys
p = yaml.safe_load(open(sys.argv[1]))["clusterGroup"]
ns = p["namespaces"].get("unifi-poller", {})
print(ns.get("labels", {}).get("monitoring.rhobs/stack", ""))
print("app" if "unifi-poller" in p.get("applications", {}) else "noapp")' "$root/values-prod.yaml")
echo "$prod" | head -1 | grep -qx 'minilab' || { echo "values-prod unifi-poller namespace must carry the stack label (016 ns gate)"; exit 1; }
echo "$prod" | tail -1 | grep -qx 'app' || { echo "values-prod must declare the unifi-poller application"; exit 1; }

# --- US3: dashboard panels (external-components, T017) -----------------------
obs="$root/charts/observability-config"
obsvals="$root/overrides/values-observability.yaml"
obs_render() { helm template obs-config "$obs" -f "$root/values-global.yaml" -f "$obsvals" -n minilab-observability "$@"; }
# Gate off (chart default) → no unifi panels render.
off=$(helm template obs-config "$obs" -f "$root/values-global.yaml" -n minilab-observability 2>/dev/null | grep -c "unifiPollerAvailability" || true)
[ "$off" = "0" ] || { echo "unifi panels must not render when global.observability.unifi.enabled is default(false)"; exit 1; }
# Gate on (committed override) → panels + layout refs render on external-components.
dash=$(obs_render | yq e 'select(.kind == "PersesDashboard" and .metadata.name == "external-components")' -)
[ -n "$dash" ] || { echo "external-components dashboard missing from observability-config render"; exit 1; }
for p in unifiPollerAvailability unifiControllers unifiDeviceUptime unifiClients unifiSiteHealth; do
  echo "$dash" | yq e ".spec.config.panels | has(\"$p\")" - | grep -qx 'true' \
    || { echo "dashboard missing panel: $p"; exit 1; }
  refs=$(echo "$dash" | yq e '[.spec.config.layouts[].spec.items[].content."$ref"] | join(",")' -)
  echo "$refs" | grep -q "#/spec/panels/$p" \
    || { echo "dashboard layout missing \$ref for panel: $p"; exit 1; }
done
# Datasource + target filtering: every unifi query uses the external datasource
# and the unpoller/up series (no unfiltered `up`).
nq=$(echo "$dash" | yq e '[.spec.config.panels.unifiPollerAvailability.spec.queries[], .spec.config.panels.unifiControllers.spec.queries[]] | length' -)
nds=$(echo "$dash" | yq e '([.spec.config.panels.unifiPollerAvailability.spec.queries[]] + [.spec.config.panels.unifiControllers.spec.queries[]]) | map(.spec.plugin.spec.datasource.name) | map(select(. == "minilab-stack")) | length' -)
[ "$nq" = "$nds" ] || { echo "unifi panels must use the minilab-stack (external) datasource, got $nds/$nq"; exit 1; }
echo "$dash" | yq e '.spec.config.panels.unifiPollerAvailability.spec.queries[0].spec.plugin.spec.query' - | grep -q 'up{job="unifi-poller"}' \
  || { echo "availability panel must filter on job=unifi-poller"; exit 1; }

printf 'unifi poller validation passed\n'
