# Contract: Tailscale Values & Usage Surface

**Feature**: `015-tailscale-operator` | **Phase 1 artifact**

Extends the specs/007 external-chart contract with the tailscale rows and defines
the pattern-owned surface `tests/test-tailscale-values.sh` pins.

## External chart registry (additions)

| Chart (logical) | Source kind | Source URL | Path/Chart | Pinned version | Application key | Values file |
|-----------------|-------------|------------|------------|----------------|-----------------|-------------|
| Tailscale operator | Helm repo | `https://pkgs.tailscale.com/helmcharts` | `tailscale-operator` | `1.104.7` (digest `55d1df3c…`, recorded in bump commits per specs/007 rule 3) | `tailscale` | `overrides/values-tailscale.yaml` |

Rules inherited from specs/007: exact pin, version stated in exactly one place
(the `values-prod.yaml` application entry), no vendored chart content in this repo.

## Application entries (values-prod.yaml, clusterGroup)

```yaml
namespaces:
  tailscale: {}
applications:
  tailscale:
    name: tailscale
    namespace: tailscale
    project: default
    repoURL: https://pkgs.tailscale.com/helmcharts
    chart: tailscale-operator
    chartVersion: "1.104.7"
    extraValueFiles: ['/overrides/values-tailscale.yaml']
    annotations: {argocd.argoproj.io/sync-wave: "-5"}
  tailscale-config:
    name: tailscale-config
    namespace: tailscale
    project: default
    path: charts/tailscale-config
    annotations: {argocd.argoproj.io/sync-wave: "-4"}
```

Sync waves are cosmetic (no ArgoCD health check for Application); real staging is
the two-commit sequence, not the waves. The `syncPolicy` escape hatch (if the
`Too long` CRD annotation error appears) MUST restate `automated: {}` when used —
see quickstart.md.

## Upstream chart values (overrides/values-tailscale.yaml) — full key surface

| Key | Value | Why |
|-----|-------|-----|
| `operatorConfig.image.repository` | `ghcr.io/tailscale/k8s-operator` | verified pull path (docker.io unverified) |
| `operatorConfig.extraEnv` | `[{name: XDG_CONFIG_HOME, value: /tmp}]` | upstream #10638 workaround; keeps operator under `restricted-v3` |
| `operatorConfig.resources.requests` | `{cpu: 50m, memory: 192Mi}` | CPU budget (SC-004) |
| `oauth.*` | **unset** | operator mounts pre-created Secret `operator-oauth` (keys `client_id`/`client_secret`) from the ExternalSecret |
| `proxyConfig.image.repository` | `ghcr.io/tailscale/tailscale` | same mirror rationale |
| `proxyConfig.defaultProxyClass` | `openshift` | pattern-owned ProxyClass for ALL proxies |
| `apiServerProxyConfig.mode` | `noauth` | in-process, credential-transparent API proxy |

No other upstream keys are set. Tag values stay at chart defaults (appVersion).

## Pattern chart (charts/tailscale-config) — values contract

| Key | Type | Commit A | Commit B | Effect |
|-----|------|----------|----------|--------|
| `proxyClass.enabled` | bool | `false` | `true` | renders `proxyclass.yaml` |
| `devicePlugin.enabled` | bool | `false` | `true` | renders `device-plugin.yaml` |
| `egress.targets[]` | list | `[]` | one entry per tailnet target | renders `egress.yaml`: ExternalName Service in the consumer namespace **and** its proxy netpol |

Each `egress.targets` entry: `name` (Service name), `namespace` (consumer ns), `fqdn` (tailnet target), `tag` (per-target identity, must have a matching tailnet grant), `port`, `allowedNamespace` (netpol allow-list). Current target: `nas-metrics` (minilab → nas.story-beta.ts.net:9100, `tag:k8s-nas-backup`).

`scc.yaml` and `oauth-es.yaml` render unconditionally (commit A needs both; the
SCC grant is inert while no proxy pod exists).

## Object naming contract

| Object | Name | Namespace |
|---|---|---|
| Operator OAuth Secret / ExternalSecret | `operator-oauth` | `tailscale` |
| Custom SCC | `tailscale-proxy` | cluster-scoped |
| SCC ClusterRole / RoleBinding | `tailscale-proxy-scc` | cluster / `tailscale` |
| SCC grant subject | `system:serviceaccount:tailscale:proxies` — exactly one subject | — |
| ProxyClass | `openshift` | `tailscale` |
| Device plugin SCC / SA | `tailscale-device-plugin` | cluster / `tailscale` |
| Device plugin image | `squat/generic-device-plugin:0ae0011@sha256:6fd80237…` | — |

## Usage-object API (steady state, future phases)

- Expose a Service: annotate a ClusterIP Service with `tailscale.com/expose: "true"`
  (optional `tailscale.com/hostname`, `tailscale.com/tags`).
- Egress to a tailnet target: ExternalName Service annotated
  `tailscale.com/tailnet-fqdn: <fqdn>` + `tailscale.com/tags: tag:<per-target>`.
- Every new usage object consumes a tun slot (pool 4) — capacity review required
  before merge (edge case in spec).
