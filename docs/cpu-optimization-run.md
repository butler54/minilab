# CPU Optimization Run Log

Run record for the post-014 CPU-optimization pass (2026-12-03). GitOps-first
per constitution Principle I; items with no GitOps seam are recorded
imperative actions per Principle II, following the repair-runbook contract
pattern (`specs/010-reduce-cpu-usage/contracts/repair-runbook-contract.md`).
This is a run log, not a spec.

## Area 1 — GitOps resource cuts (requests 97%→91%, −470m)

- Commits: `beb33ed` (suppress default gitops stack console-plugin resources),
  `9fad333` (disable COO console UIPlugin + Perses). Stuck rollouts cleared.
- Note: deletion-only Git diffs do not converge on their own — the pattern's
  apps sync automated without prune, so they need a manual prune sync.
- GitOps-impossible blockers (C2/C4), left in place: patterns-operator re-adds
  the plugin Deployment on every Pattern reconcile (no values seam); CNO
  renders networking-console unconditionally.
- COO MonitoringStack kept by owner decision.

## Area 2 — Item 1: terminal-pod debris cleanup (recorded imperative)

Script: `scripts/repair-terminal-pods.sh`. Pods are not Git-tracked (no GitOps
seam), so per the repair-runbook contract this is a one-time recorded
imperative repair. Precondition per pod: phase ∈ {Failed, Succeeded} ∧ no
deletionTimestamp ∧ owning RS/Deployment at desired replicas. Excluded
categories (etcd/apiserver installers, marketplace jobs, insights,
image-pruner, unsealvault, sno-debug) are outside the fixed target list.

Run 2026-12-03T00:03Z — all 6 targets deleted, 0 skipped:

```text
DELETE vp-gitops/vp-gitops-redis-c447b4cf-jwd9p: phase=Failed reason=OutOfcpu age=9d4h owner=ReplicaSet/vp-gitops-redis-c447b4cf -> deploy/vp-gitops-redis (1/1 ready)
  OK: pod gone; deploy/vp-gitops-redis still 1/1 ready
DELETE vp-gitops/vp-gitops-server-57c98df66c-7n768: phase=Succeeded reason=none age=6d17h owner=ReplicaSet/vp-gitops-server-57c98df66c -> deploy/vp-gitops-server (1/1 ready)
  OK: pod gone; deploy/vp-gitops-server still 1/1 ready
DELETE vp-gitops/vp-gitops-server-57c98df66c-lgmh6: phase=Succeeded reason=none age=9d4h owner=ReplicaSet/vp-gitops-server-57c98df66c -> deploy/vp-gitops-server (1/1 ready)
  OK: pod gone; deploy/vp-gitops-server still 1/1 ready
DELETE openshift-gitops/cluster-5bbffd6474-gwvl7: phase=Failed reason=Preempting age=9d4h owner=ReplicaSet/cluster-5bbffd6474 -> deploy/cluster (1/1 ready)
  OK: pod gone; deploy/cluster still 1/1 ready
DELETE openshift-cluster-observability-operator/obo-prometheus-operator-admission-webhook-7c956459ff-p7d6x: phase=Succeeded reason=none age=17d14h owner=ReplicaSet/obo-prometheus-operator-admission-webhook-7c956459ff -> deploy/obo-prometheus-operator-admission-webhook (2/2 ready)
  OK: pod gone; deploy/obo-prometheus-operator-admission-webhook still 2/2 ready
DELETE openshift-cluster-observability-operator/obo-prometheus-operator-admission-webhook-7c956459ff-sgnfr: phase=Succeeded reason=none age=17d14h owner=ReplicaSet/obo-prometheus-operator-admission-webhook-7c956459ff -> deploy/obo-prometheus-operator-admission-webhook (2/2 ready)
  OK: pod gone; deploy/obo-prometheus-operator-admission-webhook still 2/2 ready
SUMMARY: deleted=6 already-gone=0 skipped=0 (targets=6)
```

Idempotence: immediate re-run printed `GONE (already clean)` for all 6,
`deleted=0 already-gone=6 skipped=0`, exit 0.

## Area 2 — Item 2: COO admission webhook 2→1 (recorded imperative)

No GitOps seam (COO CSV owns the Deployment; hash-label drift detection means
OLM does not revert spec-only scale), verified-safe imperative action:

```sh
oc scale deploy/obo-prometheus-operator-admission-webhook -n openshift-cluster-observability-operator --replicas=1
```

Verification (post-scale): deployment **1/1**; surviving pod
`obo-prometheus-operator-admission-webhook-7c956459ff-k5zcq` Running 1/1;
scaled-down pod `p76g2` gone (`SuccessfulDelete` on the RS); only expected
scale-down events (Killing / SuccessfulDelete / ScalingReplicaSet), no new
warnings. Saves 1 × 50m webhook replica.

**Caveat (reverts on upgrade)**: OLM does not detect the spec-only scale, so
it persists through steady-state reconciliation — but any COO CSV upgrade
(channel `stable`, `installPlanApproval: Automatic` per feature 014) reinstalls
the bundle and restores `replicas=2`; the 50m comes back on upgrade.

## Area 3 — openshell trio 500m→200m (gateway, hermes sandbox, supervisor)

Baseline 6786m (90% of the 8-CPU SNO node). The openshell namespace carried
three 500m-request pods: the gateway STS (LimitRange-injected because chart
0.1.9's gateway template renders `resources: {}`), the hermes agent sandbox
pod, and its supervisor sidecar pod. All three idle near-zero CPU (hermes
~200MB RSS at idle; measured feature 010).

Mechanisms (GitOps-first):

- `overrides/values-openshell-gateway.yaml`: top-level
  `resources.requests.cpu: 200m` — chart 0.1.9 `_gateway-workload.tpl`
  renders `.Values.resources` into the gateway STS container, displacing the
  LimitRange-injected 500m request. Memory and limits untouched (LimitRange
  defaults still apply).
- `charts/openshell-platform/templates/capacity.yaml`: LimitRange
  `openshell-defaults` `defaultRequest.cpu` 500m → 200m (memory 1Gi
  unchanged). Floors future sandbox + supervisor pods at 200m.
- `deploy/openshell/hermes/deploy-hermes.sh`: `HERMES_CPU` default 500m →
  200m (the create-flag sets request AND limit, so the hermes agent stays
  Guaranteed QoS at 200m).

Imperative tail (no GitOps path — the Sandbox CR is runtime-created by the
openshell gateway, not rendered from Git; recorded per Principle II): the
live `Sandbox/default--hermes` agent container was edited 500m→200m
(request+limit cpu, memory untouched) and the sandbox restarted with
`openshell sandbox stop/start -g minilab` (state-preserving: PVC kept,
~15s Slack disconnect, owner-approved). Sequenced AFTER the commit+push and
the openshell-platform ArgoCD app sync of the new LimitRange, so both the
hermes pod and the supervisor pod come back at 200m.

