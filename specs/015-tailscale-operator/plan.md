# Implementation Plan: Deploy Tailscale Operator to the minilab Cluster

**Branch**: `015-tailscale-operator` | **Date**: 2026-12-03 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/015-tailscale-operator/spec.md`; feasibility
assessment `docs/tailscale-feasibility.md` (2026-12-02).

## Summary

Join the SNO to tailnet `story-beta.ts.net` via the upstream Tailscale Kubernetes
operator, GitOps-only, in two staged commits: **A** (operator + OAuth ExternalSecret +
namespace, proxy path disabled) and **B** (custom SCC + ProxyClass + tun device plugin
enabled). The operator runs unprivileged under `restricted-v3` using the
`XDG_CONFIG_HOME` workaround for upstream issue #10638; proxy pods are de-privileged
via a pattern-owned ProxyClass and a narrowly-scoped custom SCC bound to the single
`proxies` service account. API-server access uses the in-process noauth proxy;
egress to tailnet targets is Service-mediated only. All rollout verification follows
the feasibility doc's gate plan (G0–G7).

## Technical Context

**Language/Version**: YAML (Helm values/templates) + bash test scripts; no application code.

**Primary Dependencies**:
- `tailscale-operator` Helm chart **1.104.7** (appVersion v1.104.7) from
  `https://pkgs.tailscale.com/helmcharts` — tgz sha256 `55d1df3c16b2ac1871908b78f37b4c341b963b3bb626ab1c18ed48b69620ef8b` (re-verified 2026-12-03 by download)
- `ghcr.io/tailscale/k8s-operator:v1.104.7` and `ghcr.io/tailscale/tailscale:v1.104.7`
  (verified pullable 2026-12-03; ghcr tags are `v`-prefixed — chart default tag is
  empty → appVersion `v1.104.7`, so only `repository` needs overriding)
- `docker.io/squat/generic-device-plugin` — no semver tags; pin sha tag `0ae0011`
  (image-index digest `sha256:6fd8023741b24c0302a97153605ff77f4d55535a4b5a8b0c8502b208e8310525`, == `latest` as of 2026-12-03; amd64 manifests `sha256:c57b93a0…`)
- Existing: clustergroup chart 0.9.x, ClusterSecretStore `vault-backend` (Valid/Ready),
  external-secrets operator, Vault (`secret/hub` KV v2)

**Storage**: N/A (operator state in Secrets; no persistent volumes).

**Testing**: `tests/test-tailscale-values.sh` (house bash style, run via a new
`make` target) + live cluster gates G0–G7 from `docs/tailscale-feasibility.md` §6.

**Target Platform**: OpenShift 5.0.1 (k8s 1.36) SNO `sno`, amd64, 8 CPU, context
`default/api-sno-tokyo-brunch-com:6443/kube:admin`. ⚠️ The shell's current context is a
different cluster — every cluster command must pass `--context` explicitly.

**Project Type**: Validated Patterns GitOps configuration (no compiled code).

**Performance Goals**: Steady-state added idle CPU ≤ ~200m total; node idle stays
under the feature-010 target (<70% of 8 CPU).

**Constraints**: Single ArgoCD (`minilab-prod`, `automated.selfHeal`, **no prune** —
pushing to `main` deploys; removals need explicit `argocd app sync --prune`);
tun device pool count 4 (concurrent proxy ceiling); no secrets in Git; CRDs applied
client-side (largest ~174 KiB vs 256 KiB annotation limit — ServerSideApply escape
hatch documented).

**Scale/Scope**: 1 operator pod, 1 node DaemonSet, 1 proxy per annotated Service
(egress `nas-backup` + transient test fixtures), ≤4 concurrent tun proxies.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Verdict | Notes |
|---|---|---|
| I. GitOps-first | **Pass** | Every cluster resource (namespace, both Applications, SCC, ClusterRole, RoleBinding, ProxyClass, ExternalSecret, DaemonSet, netpol) is chart-rendered and Argo CD-reconciled. G0 tailnet prerequisites are external to the cluster (admin console + Vault seeding), documented as a checklist (FR-014) — not cluster mutations. |
| II. Imperative only second | **Pass** | Gate verification is read-only `oc` inspection plus `argocd app sync --prune`, which acts *through* Argo CD. The rollback runbook (FR-013) is recorded in Git before any removal is performed. |
| III. Helm only, no kustomize | **Pass** | Upstream chart referenced from its registry (specs/007 contract); pattern-owned wiring in a new Helm chart `charts/tailscale-config`. No overlays. |
| IV. Simplicity first | **Pass with justification** | Adds 2 pods steady-state (operator + device plugin) + 1 pod per usage object, and two narrowly-scoped SCCs. The device plugin is a third-party standing dependency accepted to *remove* standing privileged proxy containers; justified in Complexity Tracking below. |
| Secrets via vault/external-secrets | **Pass** | OAuth client credentials flow Vault `secret/hub/tailscale-oauth` → ExternalSecret → `operator-oauth` Secret; `values-secret.yaml.template` gains the prompt entry. Nothing secret in Git. |
| Pinned, trusted sources | **Pass** | Chart pinned to exact version with recorded digest; images from ghcr.io/tailscale mirrors (docker.io unverified from cluster); device plugin pinned by digest. |
| Validation gates | **Pass** | New static test wired into `make`; existing `make validate-schema`/`validate-cluster`/`argo-healthcheck` must keep passing. |

**Post-Phase-1 re-check**: unchanged — the design adds no new components beyond those
assessed above, and `contracts/` records the values-file surface that the static test
pins.

## Project Structure

### Documentation (this feature)

```text
specs/015-tailscale-operator/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output (gate run guide)
├── contracts/           # Phase 1 output
│   └── tailscale-values-contract.md
└── tasks.md             # Phase 2 output (/speckit.tasks - NOT created by /speckit.plan)
```

### Source Code (repository root)

```text
values-prod.yaml                      # + tailscale namespace, tailscale + tailscale-config apps
overrides/values-tailscale.yaml       # new — upstream chart values (ghcr mirrors, XDG, noauth)
charts/tailscale-config/
├── Chart.yaml                        # new pattern-owned chart (mirrors dex-config shape)
├── values.yaml                       # proxyClass.enabled / devicePlugin.enabled flags (staging)
└── templates/
    ├── scc.yaml                      # SCC tailscale-proxy + ClusterRole + RoleBinding (proxies SA only)
    ├── proxyclass.yaml               # ProxyClass "openshift" (gated)
    ├── oauth-es.yaml                 # ExternalSecret -> Secret operator-oauth
    ├── device-plugin.yaml            # squat/generic-device-plugin DS + its own SCC (gated)
    └── netpol.yaml                   # egress-proxy ingress netpol (gated, per-target)
values-secret.yaml.template           # + tailscale-oauth entry (client-id / client-secret)
tests/test-tailscale-values.sh        # static validation (pins, SCC subjects, staged flags)
Makefile                              # + test target
docs/tailscale-feasibility.md         # committed with this branch (cited by spec)
```

**Structure Decision**: Follows the existing dex/dex-config pairing and the specs/007
external-chart contract: zero upstream chart content in-repo, one values file, one
pattern-owned config chart. No new top-level directories.

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Custom SCC + ClusterRole + RoleBinding (3 objects) | Upstream ships tun-mode proxies privileged-by-default; admission under `restricted-v3`/`anyuid` is either impossible or over-broad. | Binding the platform `privileged` SCC to the proxies SA is fewer objects but grants standing full privilege to every proxy container — strictly larger blast radius than a capabilities-limited, seccomp-confined custom SCC. |
| Third-party root node DaemonSet (tun device plugin) | runc ≥1.2 no longer exposes `/dev/net/tun` to unprivileged containers; the plugin is the upstream-documented way to hand tun devices to de-privileged proxies. | Keeping main proxy containers privileged removes the DaemonSet but trades a bounded <1 s privileged init + hardened main container for continuously privileged proxy pods — worse standing privilege, and rejected by the owner. |
