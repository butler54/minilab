#!/usr/bin/env bash
# EXEC C1: gitops-config chart renders GitopsService/cluster with suppressed
# console-plugin resources (the change is GitOps-reconciled, not live-only).
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

rendered=$(helm template gitops-config "$root/charts/gitops-config")
name=$(echo "$rendered" | yq e 'select(.kind == "GitopsService") | .metadata.name' -)
[ "$name" = "cluster" ] || { echo "expected GitopsService/cluster, got '$name'"; exit 1; }

# Both console-plugin Deployments get pinned requests/limits (GITOPS-7491).
check() {
  got=$(echo "$rendered" | yq e "select(.kind == \"GitopsService\") | .spec.consolePlugin.$1.resources.$2.$3" -)
  [ "$got" = "$4" ] || { echo "consolePlugin.$1.resources.$2.$3=$got (expect $4)"; exit 1; }
}
check backend requests cpu 10m
check backend requests memory 64Mi
check backend limits cpu 100m
check backend limits memory 256Mi
check gitopsPlugin requests cpu 10m
check gitopsPlugin requests memory 64Mi
check gitopsPlugin limits cpu 100m
check gitopsPlugin limits memory 256Mi

python3 - "$root/values-prod.yaml" <<'PY'
import sys, yaml

apps = (yaml.safe_load(open(sys.argv[1])).get("clusterGroup") or {}).get("applications") or {}
app = apps.get("gitops-config")
if not app:
    sys.exit("clusterGroup.applications['gitops-config'] missing from values-prod.yaml")
PY

echo "gitops config validation passed"
