#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
chart="$root/charts/tailscale-exporter"
values="$root/values-global.yaml"

render() { helm template tailscale-exporter "$chart" -f "$values" -n tailscale-exporter "$@"; }

# --- §1: master gate ---------------------------------------------------------
# Gate off => the chart renders ZERO objects (FR-001 master switch), even
# when the individually gated ingress and helm-test objects are enabled.
# Capture first and fail on the render itself: a failed render must never
# turn into a false pass by counting zero objects in empty error output.
if ! off_rendered=$(render --set global.tailscaleExporter.enabled=false \
    --set ingress.enabled=true --set tests.enabled=true 2>&1); then
  echo "gate-off render failed: $off_rendered"; exit 1
fi
n_off=$(printf '%s\n' "$off_rendered" | grep -c "^kind:" || true)
[ "$n_off" = "0" ] || { echo "gate off must render nothing, got $n_off objects"; exit 1; }

rendered=$(render)

# --- §2: provenance ----------------------------------------------------------
# Vendored from the pinned upstream tag with the provenance header intact.
grep -q 'adinhodovic/tailscale-exporter' "$chart/Chart.yaml" \
  || { echo "Chart.yaml missing the upstream repo provenance header"; exit 1; }
grep -q 'tag 0.8.0' "$chart/Chart.yaml" \
  || { echo "Chart.yaml missing the upstream tag provenance"; exit 1; }
grep -q '^version: 0.6.0' "$chart/Chart.yaml" \
  || { echo "Chart.yaml must carry the upstream chart version 0.6.0"; exit 1; }

# --- §3: image pin -----------------------------------------------------------
# Default render: digest-pinned ghcr reference. Accept either the pre-build
# placeholder or a real 64-hex sha256 digest so the documented digest-fill and
# re-pin steps do not break the suite (the pattern never references the
# upstream registry).
dep=$(echo "$rendered" | yq e 'select(.kind == "Deployment" and .metadata.name == "tailscale-exporter")' -)
[ -n "$dep" ] || { echo "Deployment tailscale-exporter missing"; exit 1; }
img=$(echo "$dep" | yq e '.spec.template.spec.containers[0].image' -)
[[ "$img" =~ ^ghcr\.io/butler54/tailscale-exporter@sha256:(PLACEHOLDER_FILL_AFTER_IMAGE_BUILD|[0-9a-f]{64})$ ]] \
  || { echo "image must be the digest-pinned ghcr reference with the operator placeholder or a sha256 digest, got: $img"; exit 1; }
# Digest takes precedence: an overriding tag is ignored while digest is set.
dighash=$(printf 'a%.0s' {1..64})
prec=$(render --set image.digest="sha256:${dighash}" --set image.tag=9.9.9)
pimg=$(echo "$prec" | yq e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' -)
[ "$pimg" = "ghcr.io/butler54/tailscale-exporter@sha256:${dighash}" ] \
  || { echo "digest must take precedence over the tag, got: $pimg"; exit 1; }
# No digest => the tag path renders (upstream behavior preserved).
tagr=$(render --set image.digest="" --set image.tag=0.8.0)
timg=$(echo "$tagr" | yq e 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' -)
[ "$timg" = "ghcr.io/butler54/tailscale-exporter:0.8.0" ] \
  || { echo "empty digest must fall back to the tag reference, got: $timg"; exit 1; }
# Zero upstream-registry references anywhere in the render.
n_bad=$(echo "$rendered" | grep -ciE 'docker\.io|adinhodovic' || true)
[ "$n_bad" = "0" ] || { echo "render must contain zero docker.io/adinhodovic references, got $n_bad"; exit 1; }

# --- §4: credentials (fail-closed chain) -------------------------------------
# values-secret template carries the dedicated OAuth record in error mode
# (prompt mode is banned repo-wide) — FR-005/FR-006.
vst="$root/values-secret.yaml.template"
vst_err=$(python3 -c '
import sys, yaml
recs = yaml.safe_load(open(sys.argv[1]))["secrets"]
r = next((s for s in recs if s["name"] == "tailscale-exporter-oauth"), None)
if r is None:
    sys.exit("record missing")
prefixes = r.get("vaultPrefixes")
modes = sorted(f.get("onMissingValue") for f in r["fields"])
names = sorted(f["name"] for f in r["fields"])
sys.exit(0 if prefixes == ["hub"] and modes == ["error", "error"] and names == ["client-id", "client-secret"] else 1)' "$vst" 2>/dev/null) \
  || { echo "values-secret template must carry tailscale-exporter-oauth (vaultPrefixes: [hub], client-id/client-secret, onMissingValue: error)"; exit 1; }
prompt=$(python3 -c '
import sys, yaml
recs = yaml.safe_load(open(sys.argv[1]))["secrets"]
print(any(f.get("onMissingValue") == "prompt" for s in recs for f in s["fields"]))' "$vst" 2>/dev/null) \
  || { echo "values-secret template prompt-mode scan failed"; exit 1; }
[ "$prompt" = "False" ] || { echo "onMissingValue: prompt is banned (017 remediation)"; exit 1; }
# ExternalSecret -> Secret -> Deployment env secretKeyRef names must match.
es=$(echo "$rendered" | yq e 'select(.kind == "ExternalSecret" and .metadata.name == "tailscale-exporter-oauth-es")' -)
[ -n "$es" ] || { echo "ExternalSecret tailscale-exporter-oauth-es missing"; exit 1; }
echo "$es" | yq e '.metadata.namespace' - | grep -qx 'tailscale-exporter' \
  || { echo "ExternalSecret must render in the tailscale-exporter namespace"; exit 1; }
echo "$es" | yq e '.spec.secretStoreRef.name' - | grep -qx 'vault-backend' \
  || { echo "ExternalSecret must use the vault-backend secret store"; exit 1; }
echo "$es" | yq e '.spec.secretStoreRef.kind' - | grep -qx 'ClusterSecretStore' \
  || { echo "ExternalSecret secretStoreRef.kind must be ClusterSecretStore"; exit 1; }
echo "$es" | yq e '.spec.target.name' - | grep -qx 'tailscale-exporter-oauth' \
  || { echo "ExternalSecret must target Secret tailscale-exporter-oauth"; exit 1; }
echo "$es" | yq e '.spec.data[] | select(.secretKey == "client-id") | .remoteRef.key' - | grep -qx 'secret/data/hub/tailscale-exporter-oauth' \
  || { echo "client-id remoteRef key must be secret/data/hub/tailscale-exporter-oauth"; exit 1; }
echo "$es" | yq e '.spec.data[] | select(.secretKey == "client-id") | .remoteRef.property' - | grep -qx 'client-id' \
  || { echo "client-id remoteRef property must be client-id"; exit 1; }
echo "$es" | yq e '.spec.data[] | select(.secretKey == "client-secret") | .remoteRef.key' - | grep -qx 'secret/data/hub/tailscale-exporter-oauth' \
  || { echo "client-secret remoteRef key must be secret/data/hub/tailscale-exporter-oauth"; exit 1; }
echo "$es" | yq e '.spec.data[] | select(.secretKey == "client-secret") | .remoteRef.property' - | grep -qx 'client-secret' \
  || { echo "client-secret remoteRef property must be client-secret"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].env[] | select(.name == "TAILSCALE_TAILNET") | .value' - | grep -qx 'story-beta.ts.net' \
  || { echo "TAILSCALE_TAILNET must be the plain tailnet name story-beta.ts.net"; exit 1; }
for f in TAILSCALE_OAUTH_CLIENT_ID:client-id TAILSCALE_OAUTH_CLIENT_SECRET:client-secret; do
  env_name=${f%%:*}; key=${f##*:}
  ref=$(echo "$dep" | yq e ".spec.template.spec.containers[0].env[] | select(.name == \"$env_name\") | .valueFrom.secretKeyRef" -)
  echo "$ref" | grep -q . || { echo "$env_name must come from the synced Secret (secretKeyRef)"; exit 1; }
  echo "$ref" | yq e '.name' - | grep -qx 'tailscale-exporter-oauth' \
    || { echo "$env_name secretKeyRef must name Secret tailscale-exporter-oauth"; exit 1; }
  echo "$ref" | yq e '.key' - | grep -qx "$key" \
    || { echo "$env_name secretKeyRef key must be $key (matching the ExternalSecret secretKey)"; exit 1; }
done

# --- §5: monitoring wiring (rhobs flavor, 018 lesson) ------------------------
svc=$(echo "$rendered" | yq e 'select(.kind == "Service" and .metadata.name == "tailscale-exporter")' -)
[ -n "$svc" ] || { echo "Service tailscale-exporter missing"; exit 1; }
svc_port=$(echo "$svc" | yq e '.spec.ports[0].port' -)
svc_port_name=$(echo "$svc" | yq e '.spec.ports[0].name' -)
svc_target_port=$(echo "$svc" | yq e '.spec.ports[0].targetPort' -)
[ "$svc_port" = "9250" ] || { echo "Service port must be 9250, got: $svc_port"; exit 1; }
[ "$svc_port_name" = "http" ] || { echo "Service port name must be http, got: $svc_port_name"; exit 1; }
[ "$svc_target_port" = "http" ] || { echo "Service targetPort must reference the named http container port, got: $svc_target_port"; exit 1; }
sm=$(echo "$rendered" | yq e 'select(.kind == "ServiceMonitor")' -)
[ -n "$sm" ] || { echo "ServiceMonitor missing"; exit 1; }
echo "$sm" | yq e '.apiVersion' - | grep -qx 'monitoring.rhobs/v1' \
  || { echo "ServiceMonitor must be the monitoring.rhobs/v1 flavor (stack Prometheus selects rhobs only)"; exit 1; }
echo "$sm" | yq e '.metadata.labels["app.kubernetes.io/part-of"]' - | grep -qx 'minilab-observability' \
  || { echo "ServiceMonitor missing the stack label app.kubernetes.io/part-of: minilab-observability"; exit 1; }
echo "$sm" | yq e '.spec.endpoints[0].port' - | grep -qx 'http' \
  || { echo "ServiceMonitor endpoint must target the http port"; exit 1; }
echo "$sm" | yq e '.spec.endpoints[0].interval' - | grep -qx '60s' \
  || { echo "ServiceMonitor scrape interval must be the house 60s cadence"; exit 1; }
echo "$sm" | yq e '.spec.selector.matchLabels["app.kubernetes.io/name"]' - | grep -qx 'tailscale-exporter' \
  || { echo "ServiceMonitor selector must match the chart's own service labels"; exit 1; }
sm_port=$(echo "$sm" | yq e '.spec.endpoints[0].port' -)
[ "$sm_port" = "$svc_port_name" ] \
  || { echo "ServiceMonitor endpoint port must match the Service port name ($svc_port_name), got: $sm_port"; exit 1; }
# The Service must select the Deployment's pods, and the ServiceMonitor must
# select the Service, on every selector key (not just app.kubernetes.io/name).
for key in app.kubernetes.io/name app.kubernetes.io/instance; do
  svc_selector=$(echo "$svc" | yq e ".spec.selector[\"$key\"]" -)
  pod_label=$(echo "$dep" | yq e ".spec.template.metadata.labels[\"$key\"]" -)
  { [ -n "$svc_selector" ] && [ "$svc_selector" = "$pod_label" ]; } \
    || { echo "Service selector $key must match Deployment pod labels (service=$svc_selector, pod=$pod_label)"; exit 1; }
  sm_selector=$(echo "$sm" | yq e ".spec.selector.matchLabels[\"$key\"]" -)
  svc_label=$(echo "$svc" | yq e ".metadata.labels[\"$key\"]" -)
  { [ -n "$sm_selector" ] && [ "$sm_selector" = "$svc_label" ]; } \
    || { echo "ServiceMonitor selector $key must match Service labels (servicemonitor=$sm_selector, service=$svc_label)"; exit 1; }
done
# The named Service targetPort must resolve to a named Deployment container port.
dep_port_name=$(echo "$dep" | yq e '.spec.template.spec.containers[0].ports[0].name' -)
dep_port=$(echo "$dep" | yq e '.spec.template.spec.containers[0].ports[0].containerPort' -)
{ [ "$svc_target_port" = "$dep_port_name" ] && [ "$svc_port" = "$dep_port" ]; } \
  || { echo "Service port/targetPort must match the Deployment container port ($dep_port_name/$dep_port), got $svc_port_name/$svc_target_port"; exit 1; }
n_coreos=$(echo "$rendered" | grep -c 'monitoring\.coreos\.com' || true)
[ "$n_coreos" = "0" ] || { echo "no monitoring.coreos.com object may render, got $n_coreos references"; exit 1; }
# Ingress NetworkPolicy: the unauthenticated metrics endpoint is reachable
# only from the monitoring namespace on TCP 9250 (one peer, one port).
np=$(echo "$rendered" | yq e 'select(.kind == "NetworkPolicy" and .metadata.name == "tailscale-exporter")' -)
[ -n "$np" ] || { echo "NetworkPolicy tailscale-exporter missing"; exit 1; }
echo "$np" | yq e '.spec.policyTypes | join(",")' - | grep -qx 'Ingress' \
  || { echo "NetworkPolicy must be Ingress-only"; exit 1; }
for key in app.kubernetes.io/name app.kubernetes.io/instance; do
  np_selector=$(echo "$np" | yq e ".spec.podSelector.matchLabels[\"$key\"]" -)
  pod_label=$(echo "$dep" | yq e ".spec.template.metadata.labels[\"$key\"]" -)
  { [ -n "$np_selector" ] && [ "$np_selector" = "$pod_label" ]; } \
    || { echo "NetworkPolicy pod selector $key must match Deployment pod labels (netpol=$np_selector, pod=$pod_label)"; exit 1; }
done
np_rules=$(echo "$np" | yq e '.spec.ingress | length' -)
[ "$np_rules" = "1" ] || { echo "NetworkPolicy must carry exactly one ingress rule, got: $np_rules"; exit 1; }
np_peer_count=$(echo "$np" | yq e '.spec.ingress[0].from | length' -)
[ "$np_peer_count" = "1" ] || { echo "NetworkPolicy must have exactly one ingress peer, got: $np_peer_count"; exit 1; }
np_peers=$(echo "$np" | yq e '[.spec.ingress[0].from[].namespaceSelector.matchLabels["kubernetes.io/metadata.name"]] | join(",")' -)
[ "$np_peers" = "minilab-observability" ] || { echo "NetworkPolicy must allow-list exactly minilab-observability, got: $np_peers"; exit 1; }
np_ports=$(echo "$np" | yq e '[.spec.ingress[0].ports[] | .protocol + "/" + (.port | tostring)] | join(",")' -)
[ "$np_ports" = "TCP/9250" ] || { echo "NetworkPolicy must allow only TCP 9250, got: $np_ports"; exit 1; }

# --- §6: machine-metrics exclusion (FR-007) ----------------------------------
if echo "$rendered" | grep -qE 'tailscaled_|tailscale_machine|HEADSCALE_'; then
  echo "render must contain zero tailscaled_/tailscale_machine/HEADSCALE_ references"; exit 1
fi
n_sm=$(echo "$rendered" | grep -c '^kind: ServiceMonitor$' || true)
[ "$n_sm" = "1" ] || { echo "exactly one ServiceMonitor expected, got $n_sm"; exit 1; }
n_scrape=$(echo "$rendered" | grep -cE '^kind: (ScrapeConfig|PodMonitor)$' || true)
[ "$n_scrape" = "0" ] || { echo "no per-device scrape objects (ScrapeConfig/PodMonitor) may render, got $n_scrape"; exit 1; }

# --- §7: footprint -----------------------------------------------------------
echo "$dep" | yq e '.spec.template.spec.containers[0].resources.requests.cpu' - | grep -qx '100m' \
  || { echo "exporter CPU request must be 100m"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].resources.requests.memory' - | grep -qx '128Mi' \
  || { echo "exporter memory request must be 128Mi"; exit 1; }
echo "$dep" | yq e '.spec.template.spec.containers[0].resources | has("limits")' - | grep -qx 'false' \
  || { echo "exporter resources must carry pinned requests and NO limits (house pattern)"; exit 1; }
sc_path='.spec.template.spec.containers[0].securityContext'
echo "$dep" | yq e "${sc_path}.runAsNonRoot" - | grep -qx 'true' || { echo "securityContext must set runAsNonRoot: true"; exit 1; }
echo "$dep" | yq e "${sc_path}.allowPrivilegeEscalation" - | grep -qx 'false' || { echo "securityContext must set allowPrivilegeEscalation: false"; exit 1; }
echo "$dep" | yq e "${sc_path}.readOnlyRootFilesystem" - | grep -qx 'true' || { echo "securityContext must set readOnlyRootFilesystem: true"; exit 1; }
echo "$dep" | yq e "${sc_path}.seccompProfile.type" - | grep -qx 'RuntimeDefault' || { echo "securityContext must set seccompProfile RuntimeDefault"; exit 1; }
echo "$dep" | yq e "${sc_path}.capabilities.drop[] | select(. == \"ALL\")" - | grep -qx 'ALL' || { echo "securityContext must drop ALL capabilities"; exit 1; }
sa=$(echo "$rendered" | yq e 'select(.kind == "ServiceAccount" and .metadata.name == "tailscale-exporter")' -)
[ -n "$sa" ] || { echo "ServiceAccount tailscale-exporter missing"; exit 1; }
echo "$sa" | yq e '.automountServiceAccountToken' - | grep -qx 'false' \
  || { echo "ServiceAccount must set automountServiceAccountToken: false"; exit 1; }
# Enforce the same value at pod level: with serviceAccount.create=false the
# helper falls back to the namespace default ServiceAccount, whose token
# would otherwise be automounted regardless of the ServiceAccount template.
echo "$dep" | yq e '.spec.template.spec.automountServiceAccountToken' - | grep -qx 'false' \
  || { echo "Deployment pod spec must set automountServiceAccountToken: false"; exit 1; }
hardened=$(render --set serviceAccount.create=false --set tests.enabled=true)
hardened_dep=$(echo "$hardened" | yq e 'select(.kind == "Deployment")' -)
[ -n "$hardened_dep" ] || { echo "Deployment missing in create=false render"; exit 1; }
echo "$hardened_dep" | yq e '.spec.template.spec.serviceAccountName' - | grep -qx 'default' \
  || { echo "serviceAccount.create=false must use the namespace default ServiceAccount"; exit 1; }
echo "$hardened_dep" | yq e '.spec.template.spec.automountServiceAccountToken' - | grep -qx 'false' \
  || { echo "serviceAccount.create=false must still disable token automount at pod level"; exit 1; }
test_pod=$(echo "$hardened" | yq e 'select(.kind == "Pod" and .metadata.name == "tailscale-exporter-test-connection")' -)
[ -n "$test_pod" ] || { echo "helm test pod missing when tests.enabled=true"; exit 1; }
echo "$test_pod" | yq e '.spec.automountServiceAccountToken' - | grep -qx 'false' \
  || { echo "helm test pod must set automountServiceAccountToken: false"; exit 1; }
# The optional test pod carries the restricted profile too: numeric non-root
# UID/GID at pod and container level, no privilege escalation, no
# capabilities, read-only rootfs, and RuntimeDefault seccomp.
echo "$test_pod" | yq e '.spec.securityContext.runAsNonRoot' - | grep -qx 'true' \
  || { echo "helm test pod securityContext must set runAsNonRoot: true"; exit 1; }
echo "$test_pod" | yq e '.spec.securityContext.runAsUser' - | grep -qx '65532' \
  || { echo "helm test pod securityContext must set runAsUser: 65532"; exit 1; }
echo "$test_pod" | yq e '.spec.securityContext.runAsGroup' - | grep -qx '65532' \
  || { echo "helm test pod securityContext must set runAsGroup: 65532"; exit 1; }
echo "$test_pod" | yq e '.spec.securityContext.seccompProfile.type' - | grep -qx 'RuntimeDefault' \
  || { echo "helm test pod securityContext must set seccompProfile RuntimeDefault"; exit 1; }
test_sc='.spec.containers[0].securityContext'
echo "$test_pod" | yq e "${test_sc}.runAsNonRoot" - | grep -qx 'true' \
  || { echo "helm test container securityContext must set runAsNonRoot: true"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.runAsUser" - | grep -qx '65532' \
  || { echo "helm test container securityContext must set runAsUser: 65532"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.runAsGroup" - | grep -qx '65532' \
  || { echo "helm test container securityContext must set runAsGroup: 65532"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.allowPrivilegeEscalation" - | grep -qx 'false' \
  || { echo "helm test container securityContext must set allowPrivilegeEscalation: false"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.readOnlyRootFilesystem" - | grep -qx 'true' \
  || { echo "helm test container securityContext must set readOnlyRootFilesystem: true"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.seccompProfile.type" - | grep -qx 'RuntimeDefault' \
  || { echo "helm test container securityContext must set seccompProfile RuntimeDefault"; exit 1; }
echo "$test_pod" | yq e "${test_sc}.capabilities.drop[] | select(. == \"ALL\")" - | grep -qx 'ALL' \
  || { echo "helm test container securityContext must drop ALL capabilities"; exit 1; }
n_ing=$(echo "$rendered" | grep -c '^kind: Ingress$' || true)
[ "$n_ing" = "0" ] || { echo "ingress must be disabled/unrendered via values, got $n_ing"; exit 1; }
if echo "$rendered" | grep -q 'test-connection'; then
  echo "helm test templates must be disabled/unrendered via values"; exit 1
fi
n_alert=$(echo "$rendered" | grep -cE '^kind: (Alertmanager|PrometheusRule|AlertRule)$' || true)
[ "$n_alert" = "0" ] || { echo "no alerting objects may render (FR-009), got $n_alert"; exit 1; }

printf 'tailscale exporter validation passed\n'
