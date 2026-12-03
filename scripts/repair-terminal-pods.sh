#!/usr/bin/env bash
# repair-terminal-pods.sh — CPU-optimization run, Area 2 item 1
#
# One-time, Git-recorded imperative repair (constitution Principle II): delete
# the 6 known terminal-phase debris pods left behind by past rollout churn.
# Kubelet pod-GC only reaps terminal pods whose owner is gone; pods owned by a
# still-existing ReplicaSet linger indefinitely as API objects and health-view
# noise. Pods are not Git-tracked, so no GitOps seam exists — recorded
# imperative action per the repair-runbook contract pattern
# (specs/010-reduce-cpu-usage/contracts/repair-runbook-contract.md, D1
# precedent). Evidence lands in docs/cpu-optimization-run.md.
#
# Preconditions per pod — deleted ONLY if ALL hold (else skipped, left in
# place, script exits non-zero at the end):
#   1. phase ∈ {Failed, Succeeded} (terminal)
#   2. no metadata.deletionTimestamp (not already terminating)
#   3. controller owner is a ReplicaSet (or Deployment) whose controlling
#      Deployment exists and serves desired capacity
#      (status.readyReplicas >= spec.replicas) — replacement-running proof
#
# Scope guard: the target list below is fixed. etcd/apiserver installer pods,
# marketplace job pods, insights, image-pruner, unsealvault and sno-debug pods
# are not in the list and can never be touched by this script.
#
# Idempotent: re-running on an already-clean cluster prints per-pod "GONE"
# and exits 0.
#
# Usage: scripts/repair-terminal-pods.sh
set -euo pipefail

# namespace/pod — the 6 approved debris targets
TARGETS=(
  "vp-gitops/vp-gitops-redis-c447b4cf-jwd9p"                                              # Failed/OutOfcpu, healthy sibling running
  "vp-gitops/vp-gitops-server-57c98df66c-7n768"                                           # Succeeded, old RS scaled to 0
  "vp-gitops/vp-gitops-server-57c98df66c-lgmh6"                                           # Succeeded, old RS scaled to 0
  "openshift-gitops/cluster-5bbffd6474-gwvl7"                                             # Failed/Preempting, old RS 0/0
  "openshift-cluster-observability-operator/obo-prometheus-operator-admission-webhook-7c956459ff-p7d6x" # Succeeded, healthy siblings running
  "openshift-cluster-observability-operator/obo-prometheus-operator-admission-webhook-7c956459ff-sgnfr" # Succeeded, healthy siblings running
)

log() { printf '[repair-terminal-pods %s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "ERROR: $*"; exit 1; }

command -v oc >/dev/null 2>&1 || die "oc not found"
oc get --raw /healthz >/dev/null 2>&1 || die "cluster unreachable"

age_of() { # creationTimestamp -> "8d5h"
  python3 - "$1" <<'PY'
import sys, datetime
t = datetime.datetime.fromisoformat(sys.argv[1].replace("Z", "+00:00"))
d = datetime.datetime.now(datetime.timezone.utc) - t
print(f"{d.days}d{d.seconds // 3600}h")
PY
}

deleted=0 skipped=0 gone=0

for target in "${TARGETS[@]}"; do
  ns="${target%/*}"; pod="${target#*/}"
  if ! oc get pod "$pod" -n "$ns" >/dev/null 2>&1; then
    log "GONE (already clean): $target"
    gone=$((gone + 1)); continue
  fi

  phase=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.status.phase}')
  delts=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.deletionTimestamp}')
  reason=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.status.reason}')
  created=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.creationTimestamp}')
  owner_kind=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.ownerReferences[?(@.controller)].kind}')
  owner_name=$(oc get pod "$pod" -n "$ns" -o jsonpath='{.metadata.ownerReferences[?(@.controller)].name}')

  # Precondition 1: terminal phase
  if [ "$phase" != "Failed" ] && [ "$phase" != "Succeeded" ]; then
    log "SKIP $target: phase=$phase is not terminal"
    skipped=$((skipped + 1)); continue
  fi
  # Precondition 2: not already terminating
  if [ -n "$delts" ]; then
    log "SKIP $target: deletionTimestamp=$delts (already terminating)"
    skipped=$((skipped + 1)); continue
  fi
  # Precondition 3: RS/Deployment owner chain resolves to a Deployment at desired
  deploy=""
  case "$owner_kind" in
    ReplicaSet)
      deploy=$(oc get rs "$owner_name" -n "$ns" \
        -o jsonpath='{.metadata.ownerReferences[?(@.controller)].name}' 2>/dev/null || true) ;;
    Deployment) deploy="$owner_name"; owner_name="(direct)" ;;
  esac
  if [ -z "$deploy" ]; then
    log "SKIP $target: owner $owner_kind/$owner_name has no controlling Deployment (job/static/unowned — out of scope)"
    skipped=$((skipped + 1)); continue
  fi
  spec=$(oc get deploy "$deploy" -n "$ns" -o jsonpath='{.spec.replicas}'); spec=${spec:-1}
  ready=$(oc get deploy "$deploy" -n "$ns" -o jsonpath='{.status.readyReplicas}'); ready=${ready:-0}
  if [ "$ready" -lt "$spec" ]; then
    log "SKIP $target: deployment $ns/$deploy below desired (${ready}/${spec}) — no proven running replacement"
    skipped=$((skipped + 1)); continue
  fi

  log "DELETE $target: phase=$phase reason=${reason:-none} age=$(age_of "$created") owner=$owner_kind/$owner_name -> deploy/$deploy (${ready}/${spec} ready)"
  oc delete pod "$pod" -n "$ns" --wait=true --timeout=120s

  # Postconditions: pod gone + deployment still at desired (replacement-running proof)
  oc get pod "$pod" -n "$ns" >/dev/null 2>&1 && die "pod $target still present after delete"
  sleep 5  # let any controller reaction surface before re-reading deployment status
  ready2=$(oc get deploy "$deploy" -n "$ns" -o jsonpath='{.status.readyReplicas}'); ready2=${ready2:-0}
  [ "$ready2" -ge "$spec" ] || die "deployment $ns/$deploy lost capacity after delete (${ready2}/${spec})"
  log "  OK: pod gone; deploy/$deploy still ${ready2}/${spec} ready"
  deleted=$((deleted + 1))
done

log "SUMMARY: deleted=$deleted already-gone=$gone skipped=$skipped (targets=${#TARGETS[@]})"
[ "$skipped" -eq 0 ] || exit 1
exit 0
