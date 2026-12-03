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

Run evidence (2026-12-03, commit `99bdc5c`): apps picked up the change on
the 600s reconciliation cadence (~10.5 min); post-restart pods —
`default--hermes` 200m req/200m lim (Guaranteed QoS kept, memory 2Gi
untouched), supervisor `os-supervisor-bf64fda5-…` 200m req (new LimitRange
floor), gateway `openshell-0` 200m req. PVC `workspace-default--hermes`
stayed Bound (same UID, 9d old), `.seeded` intact (no re-seed), Slack
Socket Mode reconnected 54s after pod start. (Signal adapter remains
disconnected — never connected in the persistent log; S3 QR-linking still
pending, not a restart regression. CLI auth needed a fresh device-flow
login — token had expired between runs.)

## Area 3 — vp-gitops ArgoCD components (customArgoYaml seam)

The VP ArgoCD instance's component deployments (redis 250m, repo 250m,
server 125m, sso.dex 250m, applicationSet 250m) are sized by the ArgoCD CR
`.spec`, which is owned by the patterns-operator — NOT ArgoCD-tracked, so
the Git seam is `main.gitops.customArgoYaml` in values-global.yaml, applied
by `make operator-deploy` (writes the patterns-operator-config ConfigMap;
the patterns-operator deep-merges it into the ArgoCD CR `.spec`). CPU-only
request leaves added (memory and limits untouched — mergo merges per-leaf):

- `redis.resources.requests.cpu: 50m`, `repo`/`server`/`sso.dex`/
  `applicationSet` `resources.requests.cpu: 100m` each.
- The feature-010 invariant `extraConfig.timeout.reconciliation: 600s` is
  kept (drift-asserted by tests/test-argocd-cadence.sh).
- Verification gate after operator-deploy: `oc get argocd vp-gitops -n
  vp-gitops -o yaml` showed all five CPU leaves merged and 600s intact;
  the gitops-operator rolled the component deployments (brief restarts,
  expected).

## Area 3 — rhbk-operator 300m→100m (Subscription config seam)

The rhbk Subscription is rendered from Git by the clustergroup chart
(`clusterGroup.subscriptions.rhbk` in values-prod.yaml; ArgoCD tracking-id
`minilab-prod`), and the chart templates `spec.config`. OLM Subscription
`config.resources` REPLACES the operator Deployment's entire
ResourceRequirements (full-replacement, not a merge), so the CSV's memory
and limits are replicated: requests `{cpu: 100m, memory: 450Mi}`, limits
`{cpu: 700m, memory: 450Mi}` (CSV rhbk-operator.v26.6.9-opr.1 install
deployments verified live: req 300m/450Mi, lim 700m/450Mi). Applied via
Git → minilab-prod sync → OLM rolled the operator pod to 100m.

## Area 3 — skipped items (owner decisions / no clean seam)

- **agent-sandbox operator** (config seam exists but skipped): the
  SubscriptionConfig `config` applies to EVERY deployment the CSV owns —
  for agent-sandbox that would over-apply resources onto pods sized
  deliberately at 5m/50m, and would change QoS. Optional +150m upside if a
  per-deployment seam ever appears.
- **COO (255m)**: no clean seam — the COO SubscriptionConfig would
  over-apply and RAISE the 5m/50m monitoring pods; dead end recorded.
- **perses-operator**: idle (~5m) but not removable via a values seam;
  left running.

Expected landing after all three areas: node CPU requests 6786m (90%) →
~5011m (66.8%) — openshell trio −900m, vp-gitops components −675m, rhbk
−200m.

**Measured landing (2026-12-03, after `7e2ab61`)**: node sno CPU requests
**5011m (66%)** — exactly on target (6786m − 1775m). vp-gitops component
pods rolled at 01:06Z (redis 50m; repo/server/dex/applicationSet 100m; all
memory/limits unchanged); rhbk-operator pod rolled at 01:10Z54 to
req 100m/450Mi, lim 700m/450Mi (full CSV values replicated). ArgoCD CR
verification gate: all five CPU leaves merged, `timeout.reconciliation:
600s` intact. Note: the `minilab-prod` app reports Degraded from the
rhbk Subscription's pre-existing `ResolutionFailed`/`AtLatestKnown`
condition (since 2026-11-14, OLM catalog re-resolution quirk; present
before this run — installed CSV is unaffected).

## Outcome — final measurement (2026-12-03, run closed)

| Metric | Run start | Run end |
| --- | --- | --- |
| Node CPU requests | 7216m (97%) | **5011m (66%)** — exact −1775m landing |
| Node memory requests | ~83% (CPU-only run) | 24162Mi (83%) — flat by design |
| Node CPU usage | — | 2850–3164m (38–42%), under the <70% target |

Stuck rollouts cleared (A1); 6 terminal-pod debris removed (A2); COO
admission webhook 2→1. Per area:

- **A1 — GitOps cuts** (−470m, 97%→91%): GitopsService console-plugin
  suppression `beb33ed`; COO UIPlugin + Perses off `9fad333`.
- **A2 — recorded imperatives** (−50m + debris): terminal-pod repair script +
  COO webhook scale evidence `36f0687`.
- **A3 — request cuts** (−1775m): openshell trio 500m→200m `99bdc5c`;
  vp-gitops components + rhbk-operator `7e2ab61`; measured landing `229b82a`.

Stability (final check): **0 restarts** since roll on every cut pod —
openshell-0 / default--hermes / os-supervisor (200m), vp-gitops redis (50m),
dex / repo-server / server / applicationset (100m), rhbk-operator
(100m/450Mi). Usage fits the new requests with huge margin (worst offenders
redis 3m/50m and hermes 11m/200m, all ≤6% of request). hermes Running, Slack
Socket Mode connected 01:02:39Z (54s post-start) with no disconnects since;
Signal still unlinked (pre-existing, S3 pending). No CrashLoopBackOff
cluster-wide. ArgoCD: 20/20 apps Synced, all Healthy except the pre-existing
minilab-prod Degraded (rhbk Subscription ResolutionFailed/AtLatestKnown since
2026-11-14 — unchanged; installed CSV v26.6.9-opr.1 serving). gitops-config
Synced/Healthy, GitopsService 10m/64Mi values enforced on both
openshift-gitops deployments (no operator revert). `make test-static`: all
pass. Cosmetic leftover: one Succeeded gitops-plugin pod (250m request,
terminal since the Dec-2 roll) — not counted in node allocation.

Watch item: vp-gitops application-controller (untouched by this run, 250m
request) bursts to ~1.1–1.3 cores in reconciliation windows and drives node
usage; Burstable and pre-existing, no limit was cut.

Follow-ups (carried forward): agent-sandbox Subscription config +150m
optional (over-application risk); COO 255m no clean seam; COO webhook scale
reverts to 2 on any COO CSV upgrade; rhbk Subscription `config.resources` is
full-replacement — re-verify memory/limit values on any CSV bump; C2/C4
plugin blockers (patterns-operator re-adds the plugin Deployment; CNO renders
networking-console unconditionally).

Loop accounting: A1 1/3, A2 1/3, A3 1/3 — every area closed on its first
MEASURE loop, well under the 3-loop budget.


