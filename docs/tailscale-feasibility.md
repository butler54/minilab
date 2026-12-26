# Tailscale / minilab integration — feasibility analysis

Date: 2026-12-02. Scope: join the SNO to tailnet `story-beta.ts.net` (existing
nodes: `donnager-linux`, `nas`) via the upstream Tailscale Kubernetes operator,
installed GitOps-only. Nothing in this doc has been applied to the cluster; all
proposals are subsequent-phase work.

## 1. Verdict

| Requirement | Verdict | Basis |
|---|---|---|
| **1a** API server (6443) reachable via a tailscale address | **Feasible** | Operator's in-process API server proxy (`apiServerProxyConfig.mode: noauth`) is a plain tsnet (userspace) HTTP/TCP forwarder inside the operator pod — no tun, no capabilities, no SCC exception. Chart value only. |
| **1b** Any annotated ClusterIP Service gets a tailscale IP:port (L4 TCP) | **Feasible with exceptions** | Mechanism is a first-class operator feature (`tailscale.com/expose=true`), but every Service-proxy pod is privileged-by-default upstream (tun + sysctl init container). Needs a custom SCC bound to the single `proxies` SA + tun device plugin + ProxyClass (§4). OpenShift is still not an officially supported install target (issue [#10638] open; [operator 1.102 blog] lists OpenShift install support as in progress). |
| **2** Egress from pods to tailscale IPs (nas.story-beta.ts.net etc.) | **Feasible with exceptions, Service-mediated only** | Annotated ExternalName Service (per-target) → egress proxy pod with iptables/nftables DNAT ([egress docs]). Same proxy privilege exceptions as 1b. **Scope limit:** consumers reach the tailnet only by dialling the generated Service DNS name (`nas-backup.minilab.svc`); this design does not route arbitrary pod traffic to raw `100.x` addresses and does not make `*.ts.net` names resolvable from pods. Tailnet ACL grants are the primary enforcement layer and can be scoped per-target via per-service tags; workload-level identity is *not* visible to tailnet ACLs (only the proxy tag is). Owner acceptance of this interpretation is open question 6. |

Both exceptions are contained in one new namespace (`tailscale`): a custom SCC
bound to the single `proxies` service account, and one node DaemonSet (the tun
device plugin) with its own narrowly-scoped SCC. The operator pod needs **no**
SCC grant.

## 2. Current-state evidence

### 2.1 Cluster (verified, read-only)

| Fact | Command / source |
|---|---|
| OCP 5.0.1 (k8s v1.36), SNO `sno`, amd64, 8 CPU | `oc get clusterversion version` → `5.0.1`; node facts per task brief |
| `/dev/net/tun` exists on node, mode `0666` root:root (maj 10,200) | `oc debug node/sno` (ephemeral, auto-cleaned) |
| `user.max_user_namespaces = 119671` (userns available) | same debug session; `kernel.unprivileged_userns_clone` is not a RHEL sysctl |
| Kernel `5.14.0-687.65.1.el9_8.x86_64` (`tun` is a **loadable module**, not built in — `/dev/net/tun` presence alone proves nothing; corrected 2026-12-26 when a reboot left the module unloaded and proxies crashlooped with `tstun.New: no such device`) | same; `modinfo tun` → `/lib/modules/$(uname -r)/kernel/drivers/net/tun.ko.xz`, `grep ^tun /proc/modules` empty |
| `nft`/`iptables` binaries absent from the debug *container* PATH — proxies must rely on their own image tooling (tailscale image ships iptables-legacy) | same; unverified on host chroot, not needed: DNAT happens inside the proxy pod netns |
| Multi-source app pattern: `$patternref` git source + chart source (`repoURL: https://charts.dexidp.io`, chart, exact `targetRevision`, `valueFiles: [$patternref/...]`) | `oc get application dex -n vp-gitops -o jsonpath='{.spec.sources}'` |
| Pattern ArgoCD can create cluster-scoped objects incl. SCCs | `oc auth can-i create securitycontextconstraints --as=system:serviceaccount:vp-gitops:vp-gitops-argocd-application-controller` → yes |
| Custom-SCC ClusterRoles are NOT auto-created here (`system:openshift:scc:lvms-vgmanager` absent; built-in `system:openshift:scc:nonroot-v2` exists) | `oc get clusterrole system:openshift:scc:{nonroot-v2,lvms-vgmanager}` — only the built-in SCCs get a `system:openshift:scc:<name>` ClusterRole, so the pattern must create its own ClusterRole (`use` on the SCC by `resourceNames`) + a RoleBinding in ns `tailscale` (§4.1) |
| Precedent for custom privileged-ish SCC on this cluster: `lvms-vgmanager` (allowPrivilegedContainer=true, caps=null) | `oc get scc lvms-vgmanager` |
| NetworkPolicies: `openshell` has deny-by-default sandbox policies; `minilab` and a future `tailscale` ns have none | `oc get networkpolicy -n {openshell,minilab,vp-gitops}` |
| No HTTP proxy; outbound 443 + ghcr.io/quay.io pulls work | task brief (verified cluster facts) |
| SCC-binding RoleBinding precedent in pattern charts | `charts/openshell-platform/templates/scc-rolebinding.yaml` |

### 2.2 Tailscale upstream (verified in source, 2026-12-02, main ≈ v1.104.x)

| Fact | Source |
|---|---|
| Latest chart `1.104.7` (appVersion v1.104.7, 2026-11-12), classic Helm repo `https://pkgs.tailscale.com/helmcharts` | repo `index.yaml` |
| Operator chart sets **no** securityContext by default; exposes `operatorConfig.securityContext/podSecurityContext/extraEnv`, `proxyConfig.defaultProxyClass`, `apiServerProxyConfig.{mode,allowImpersonation}`, `oauth.{clientId,clientSecret}` | `cmd/k8s-operator/deploy/chart/values.yaml`, `templates/deployment.yaml` |
| If `oauth.clientId` is unset, the operator mounts pre-created Secret `<fullname>-oauth` (default name **`operator-oauth`**) with keys `client_id`/`client_secret` | chart `values.yaml` header comment, `templates/oauth-secret.yaml`, `templates/deployment.yaml`, `_helpers.tpl` |
| **All tun-mode proxies are privileged by default** (sysctler init container `privileged: true` writing `ip_forward`, main container `privileged: true`, `TS_USERSPACE=false`); default requests `1m CPU / 1Mi`. Applies to per-Service ingress/egress proxies, Connectors, and ingress/egress ProxyGroups | `cmd/k8s-operator/deploy/manifests/proxy.yaml` (embedded via `sts.go` reconcileSTS / `proxygroup_specs.go` pgStatefulSet) |
| Ingress-resource (L7) proxies use a separate **userspace** manifest with no securityContext — not usable for L4 | `deploy/manifests/userspace-proxy.yaml`, `sts.go` |
| ProxyClass replaces container securityContext wholesale and can override env, image, resources (no general probe overrides); pod-level fields incl. securityContext; can also override the init container. `proxyConfig.defaultProxyClass` applies one ProxyClass to **all** proxies — per-Service/Ingress proxies (unless the `tailscale.com/proxy-class` label overrides) **and ProxyGroups**, whose `spec.proxyClass` overrides it per group | `cmd/k8s-operator/sts.go` (applyProxyClassToStatefulSet), chart values, `k8s-operator/apis/v1alpha1/types_proxyclass.go`, `k8s-operator/api.md` (ProxyGroupSpec.proxyClass) |
| **kube-apiserver ProxyGroup pods have no securityContext at all** — `k8s-proxy` is a tsnet userspace TCP proxy (TLS terminate on 443, TCPForward to localhost:80), state in a kube Secret | `cmd/k8s-operator/proxygroup_specs.go` (kubeAPIServerStatefulSet), `cmd/k8s-proxy/k8s-proxy.go` |
| In-process API server proxy runs inside the operator process via the operator's tsnet server (no tun/caps); noauth mode forwards client credentials untouched; auth mode requires `allowImpersonation` ClusterRole | `cmd/k8s-operator/operator.go` (initTSNet, apiproxy.NewAPIServerProxy), chart `apiserverproxy-rbac.yaml` |
| Egress = ExternalName Service annotated `tailscale.com/tailnet-fqdn` (or `tailscale.com/tailnet-ip` — that is the spelling at the pinned v1.104.7; the docs page still says `tailnet-target-ip`); standalone = 1 proxy pod per service (per-service tags via `tailscale.com/tags`); HA = ProxyGroup with `tailscale.com/proxy-group` annotation. Proxy resolves the FQDN from the netmap — workloads never resolve ts.net names, so no DNSConfig/stub-zone needed. Consumers therefore only ever dial the *Service* name; there is no transparent route to tailnet IPs or ts.net names | tailscale.com/docs/kubernetes-operator/egress; `sts.go` (`AnnotationTailnetTargetIP = "tailscale.com/tailnet-ip"`), [egress docs] |
| Operator's tsnet requires a writable config dir: with no `Dir` set it `MkdirAll`s `$XDG_CONFIG_HOME`/`$HOME/.config`/`tsnet-<prog>` even when state is in a kube Secret | `tsnet/tsnet.go` start() — this is the root cause of the OpenShift `/.config` failure |
| ProxyGroupPolicy CRD can restrict which ProxyGroups a namespace may use | `k8s-operator/api.md` |
| CRDs installed as regular chart resources (`installCRDs: true`) — ArgoCD-compatible. Largest CRD at 1.104.7 is `proxyclasses` (~174 KiB; next `recorders` ~128 KiB), under the 256 KiB client-side-apply annotation limit but not by much. vp-gitops 1.21.x does **not** default to server-side apply — no Application there sets `syncOptions` (the live `dex` app has none) | chart values.yaml; `cmd/k8s-operator/deploy/crds/` file sizes; `oc get application -n vp-gitops -o jsonpath` (2026-12-02) |
| No `ClusterEgressGateway` (or equivalent cluster-wide egress steering) exists at 1.104.x — the 8 CRDs are Connector, DNSConfig, PeerRelay, ProxyClass, ProxyGroup, ProxyGroupPolicy, Recorder, Tailnet; cluster-wide steering is announced *future* CNI work | `k8s-operator/apis/v1alpha1/` listing; [operator 1.102 blog] "What's next" |
| k8s 1.36 `corev1.SecurityContext` has **no** `devices` field (the tun-via-securityContext idea does not exist at our k8s version) | `kubernetes/release-1.36 staging/src/k8s.io/api/core/v1/types.go` |

### 2.3 The 2024 blog's two OpenShift blockers, re-checked

Blocker 1 — *operator image not OpenShift-nonroot-compatible* (`mkdir /.config:
permission denied`, [#10638]): **still present**. Issue is open (Backlog,
pulled from the 1.102 milestone); image still built via mkctr on
`tailscale/alpine-base` with no `USER` (runs as root). Workarounds reported:
image rebuild, or `anyuid` SCC (Jul 2025 comment). **New finding:** because
tsnet's config dir comes from `os.UserConfigDir()`, setting
`operatorConfig.extraEnv: XDG_CONFIG_HOME=/tmp` should let the operator run
under the default `restricted-v3` SCC with a random UID and **no** SCC grant —
verified against `tsnet/tsnet.go` logic but not live-tested (gate G1). Fallback:
`anyuid` for the `operator` SA only (single stateless pod).

Blocker 2 — *proxy pods can't open tun, workaround = privileged ProxyClass +
`privileged` SCC for proxies* ([#10814], closed): **changed, not fixed**. Since
1.78 upstream made tun-mode proxies privileged **by default** (PR #14262),
because runc ≥1.2 / containerd ≥1.7.24 stopped exposing `/dev/net/tun` to
unprivileged containers (kubernetes/kubernetes#129157). The
narrower upstream-documented alternative survives: run a
[squat/generic-device-plugin] DaemonSet exposing `squat.ai/tun` (the plugin
itself runs unprivileged upstream, §4.1), then a
ProxyClass with `resources.limits: squat.ai/tun: "1"` +
`capabilities: drop [ALL], add [NET_ADMIN]` (upstream-tested on Talos, [#10814
comment]). On OpenShift this is unverified (gates G2/G3). `securityContext.devices`
would have been the clean fix but does not exist in k8s 1.36 (§2.2).

## 3. Design — minimal GitOps install

Follows the specs/007 external-chart contract: **zero upstream chart content in
repo**, exact version pin, one values file, pattern-owned chart only for
config/SCC/secret wiring. Mirrors the `dex` (external chart) + `dex-config`
(pattern chart) pairing.

### 3.1 Tailnet prerequisites (manual, admin console)

1. ACL `tagOwners` (story-beta.ts.net):
   `"tag:k8s-operator": []` (held by the OAuth client),
   `"tag:k8s"`, `"tag:k8s-nas-backup"`, `"tag:k8s-apiserver"` → owned by
   `tag:k8s-operator` (pattern-based tag ownership is future upstream work).
2. OAuth client: scopes *Devices Core: write*, *Auth Keys: write*, tagged
   `tag:k8s-operator`. Client ID/secret go to Vault (§3.4).
3. MagicDNS + HTTPS certificates enabled (needed for the API proxy's
   `*.story-beta.ts.net` cert; Let's Encrypt-issued per node).
4. Grants (the tailnet is the primary enforcement layer — §4.3 for the full set).

### 3.2 Application entries (values-prod.yaml, ~31 lines)

```yaml
# clusterGroup.namespaces:
    tailscale:                       # operator + all proxy pods live here

# clusterGroup.applications:
    tailscale:
      name: tailscale
      namespace: tailscale
      project: default
      # External chart (specs/007 contract): upstream operator, exact pin.
      # src: https://github.com/tailscale/tailscale (cmd/k8s-operator/deploy/chart)
      repoURL: https://pkgs.tailscale.com/helmcharts
      chart: tailscale-operator
      chartVersion: "1.104.7"        # digest 55d1df3c16b2ac1871908b78f37b4c341b963b3bb626ab1c18ed48b69620ef8b
      extraValueFiles:
      - '/overrides/values-tailscale.yaml'
      # escape hatch, not set — see note below (a top-level syncOptions key is NOT rendered):
      # syncPolicy:
      #   automated: {}
      #   syncOptions: [ServerSideApply=true]
      annotations:
        argocd.argoproj.io/sync-wave: "-5"
    tailscale-config:
      name: tailscale-config
      namespace: tailscale
      project: default
      # Pattern-owned config: SCC+RBAC, ProxyClass, OAuth ExternalSecret,
      # tun device plugin, egress-proxy netpol
      path: charts/tailscale-config
      annotations:
        argocd.argoproj.io/sync-wave: "-4"
```

Ordering: wave numbers are **cosmetic** here. They only order creation of the
child `Application` objects; this ArgoCD has no custom health check for
`Application`, so a wave never waits for CRDs or for pods — and a real
dependency gate would deadlock, because the operator (wave -5) cannot become
healthy until the OAuth Secret created by the later app (-4) exists. First
install is therefore staged by two commits:

1. **A** — namespace + both apps, with `tailscale-config` values
   `proxyClass.enabled=false`, `devicePlugin.enabled=false` (SCC + RBAC + OAuth
   ExternalSecret + netpol only). Wait for: Secret `operator-oauth` present in
   ns `tailscale`, operator pod Running, `oc get crd proxyclasses.tailscale.com`
   succeeds. The ExternalSecret needs only the namespace and the
   `ClusterSecretStore` — no operator, so there is no cycle.
2. **B** — flip both flags on. ProxyClass and the device plugin need the CRDs
   and a working operator, which only exist after A.

A missing Secret does not crashloop: the kubelet cannot start the container
until the Secret volume mounts, so the pod sits in `ContainerCreating` (or
`Pending`) until the ExternalSecret reconciles — seconds, but it means
`oc get pod` alone is not a pass signal for A. If the first sync of the CRDs
fails with `metadata.annotations: Too long` (client-side apply stores each
object in an annotation; largest CRD ~174 KiB), set the escape hatch on the
`tailscale` app entry:

```yaml
      syncPolicy:
        automated: {}
        syncOptions: ["ServerSideApply=true"]
```

The clustergroup chart renders `.syncPolicy` verbatim
(`templates/plumbing/applications.yaml`: `syncPolicy: {{ .syncPolicy |
toPrettyJson }}`), so that map **replaces** the chart's default
`{automated: {}, retry: {limit: 20}}`. `automated: {}` must therefore be
restated or the app silently becomes manual and stops auto-syncing; the retry
policy is dropped unless spelled out too.

### 3.3 Chart values (overrides/values-tailscale.yaml, ~20 lines)

```yaml
operatorConfig:
  image:
    repository: ghcr.io/tailscale/k8s-operator   # ghcr mirror; docker.io pulls unverified here
  # OpenShift non-root fix (issue #10638): tsnet writes $XDG_CONFIG_HOME/tsnet-operator
  extraEnv:
  - name: XDG_CONFIG_HOME
    value: /tmp
  resources:
    requests: {cpu: 50m, memory: 192Mi}
  # oauth.* intentionally unset -> operator mounts pre-created Secret 'operator-oauth'
proxyConfig:
  image:
    repository: ghcr.io/tailscale/tailscale
  defaultProxyClass: openshift      # pattern-owned ProxyClass for ALL proxies, incl. ProxyGroups;
                                    # a kube-apiserver ProxyGroup must set spec.proxyClass (§4.2)
apiServerProxyConfig:
  mode: noauth                       # kube:admin tokens pass through; no impersonation RBAC
```

### 3.4 Pattern chart charts/tailscale-config (~195 lines)

`Chart.yaml` + `values.yaml` + five templates:

- **scc.yaml** — custom SCC `tailscale-proxy` (§4.1) plus a pattern-owned
  ClusterRole granting `use` on it by `resourceNames` and a RoleBinding in ns
  `tailscale` to **`system:serviceaccount:tailscale:proxies` only** (§2.1: no
  auto-created ClusterRole exists for a custom SCC, and the built-in
  `system:openshift:scc:privileged` ClusterRole pattern from
  `openshell-platform` cannot be narrowed that way).
- **proxyclass.yaml** — ProxyClass `openshift` (§4.2): de-privileges the main
  proxy container (drop ALL, add NET_ADMIN/NET_RAW, `squat.ai/tun: 1`, seccomp
  RuntimeDefault, allowPrivilegeEscalation false, modest requests).
- **oauth-es.yaml** — ExternalSecret (house pattern: `charts/dex-config`) →
  Secret `operator-oauth` in ns `tailscale`, keys `client_id`/`client_secret`,
  from Vault `secret/data/hub/tailscale-oauth` via ClusterSecretStore
  `vault-backend`. No secret ever enters Git.
- **device-plugin.yaml** — squat/generic-device-plugin DaemonSet **pinned by
  digest**, discovered with `--domain=squat.ai` (the plugin's default domain is
  `devic.es`) and a tun-only device group with an explicit `count` (the plugin
  defaults `count` to 1, which would allow only one concurrent proxy), i.e.
  `--device '{"name":"tun","groups":[{"count":4,"paths":[{"path":"/dev/net/tun"}]}]}'`.
  **`count: 4` is a concurrent-pod ceiling**, not a per-Service allowance: a
  fifth tun-mode proxy pod stays `Pending` until a slot frees. Adding any
  exposed Service (including test fixtures) needs a capacity review — raise
  `count` or budget a slot.
  Ships its own minimal SCC (`hostPath` volumes, `RunAsAny`, **no**
  `allowPrivilegedContainer`) bound to its own SA — the upstream manifest runs
  unprivileged with all caps dropped (§4.1).
- **netpol.yaml** — ingress NetworkPolicy on the egress proxy pods (selected by
  the Service's parent labels), allow-list by consumer namespace (§4.3).
- **values-secret.yaml.template** addition (~7 lines):
  `tailscale-oauth` / fields `client-id`, `client-secret` (prompt),
  vaultPrefixes [hub], validatedPatternDefaultPolicy.

Steady-state *usage* objects (deployed later, with the future backup feature —
not part of the install):

```yaml
# Egress to the NAS (requirement 2): one block per tailnet target
apiVersion: v1
kind: Service
metadata:
  name: nas-backup
  namespace: minilab                 # where backup pods run
  annotations:
    tailscale.com/tailnet-fqdn: nas.story-beta.ts.net
    tailscale.com/tags: tag:k8s-nas-backup   # per-target tailnet identity
spec:
  type: ExternalName
  externalName: placeholder
  ports: [{port: <nas-backup-port>}]
```

Requirement 1b is one annotation on any ClusterIP Service
(`tailscale.com/expose=true`, optional `tailscale.com/hostname` /
`tailscale.com/tags`); the operator creates the proxy StatefulSet in ns
`tailscale` and the Service's MagicDNS name resolves to the proxy's tailscale
IP. Requirement 1a is the chart value already shown (§3.3); the API URL becomes
`https://tailscale-operator.story-beta.ts.net` (operator device MagicDNS name).

Naming: without `tailscale.com/hostname` the proxy device is named
`<namespace>-<service>` (`nameForService` in `sts.go`), so the example above
appears in the tailnet as `minilab-nas-backup.story-beta.ts.net`. Pods never use
that name — they dial `nas-backup.minilab.svc`; the tailnet name matters only
for grants (§4.3) and debugging.

Scope: this is the only supported path for requirement 2. Pods cannot reach
`nas.story-beta.ts.net` or a raw `100.x.y.z` address directly — there is no
route to a tailnet target and no ts.net resolution in-cluster (no `DNSConfig`,
no stub zone). Anything that bypasses the generated Service is unmet by this
design.

### 3.5 Estimated pattern-owned LOC

| Piece | Lines |
|---|---|
| values-prod.yaml (namespace + 2 apps, incl. commented escape hatch) | ~31 |
| overrides/values-tailscale.yaml | ~20 |
| charts/tailscale-config (Chart, values, scc, proxyclass, oauth-es) | ~105 |
| SCC ClusterRole + RoleBinding (same template) | ~12 |
| netpol.yaml (ingress to the egress proxy pods) | ~15 |
| charts/tailscale-config device-plugin template (+ its own SCC) | ~62 |
| values-secret.yaml.template entry | ~7 |
| **Total** | **~252** (~190 if the device plugin is skipped, see §4.1) |

## 4. Security exceptions

### 4.1 SCC ladder (narrowest first)

**Rung 1 — proposed: custom SCC `tailscale-proxy`** (pattern-owned,
applied by ArgoCD — verified permitted, §2.1):

```yaml
apiVersion: security.openshift.io/v1
kind: SecurityContextConstraints
metadata: {name: tailscale-proxy}
allowPrivilegedContainer: true        # ONLY the sysctler init container uses it (see below)
allowedCapabilities: [NET_ADMIN, NET_RAW]
runAsUser: {type: RunAsAny}           # proxy images run as root
seLinuxContext: {type: MustRunAs}
fsGroup: {type: RunAsAny}             # no shared group ownership needed
seccompProfiles: [runtime/default]    # ProxyClass selects it explicitly; an empty list rejects the selection
volumes: [configMap, downwardAPI, emptyDir, projected, secret]   # no hostPath
# hostNetwork/hostPID/hostIPC/hostPorts: all false
# no `groups:` — an SCC groups field would grant every SA in the namespace
---
# No auto-created ClusterRole exists for a custom SCC (§2.1), so the pattern
# creates one and binds it to the single SA the operator puts on proxy pods
# (deploy/manifests/proxy.yaml: serviceAccountName: proxies, static for all
# per-Service/Connector proxies — there are no dynamic per-proxy SAs).
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: tailscale-proxy-scc}
rules:
- apiGroups: [security.openshift.io]
  resources: [securitycontextconstraints]
  resourceNames: [tailscale-proxy]
  verbs: [use]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: tailscale-proxy-scc, namespace: tailscale}
roleRef: {kind: ClusterRole, name: tailscale-proxy-scc}
subjects: [{kind: ServiceAccount, name: proxies, namespace: tailscale}]
```

What each grant is for and its blast radius:

| Grant | Why | Blast radius |
|---|---|---|
| `allowPrivilegedContainer: true` | The embedded proxy spec runs a `sysctler` init container (`privileged: true`) that writes `net.ipv4.ip_forward=1` and, if present, `net.ipv6.conf.all.forwarding=1` in the pod netns; ProxyClass can override its securityContext but not remove it, and a non-privileged `/proc/sys` write is unverified under OCP SELinux (gate G2). | Only pods admitted under this SCC — pods running as SA `proxies` in ns `tailscale`. **Blast radius is potential node compromise, not "no host access":** privileged means the full capability set and all node devices under `/dev`, and the image is upstream's. It runs <1 s, but for that lifetime the privilege is real. Rung 2 removes it; that is the owner's target shape. |
| `allowedCapabilities: NET_ADMIN, NET_RAW` | tailscaled in tun mode: TUNSETIFF ioctl, iptables/nftables DNAT rules in the pod's own netns. NET_RAW is kept for tailscaled's raw-socket paths; whether NET_ADMIN alone suffices is unverified (gate G3 drops it and retests). | Scoped to containers that explicitly request them via the ProxyClass. |
| `runAsUser: RunAsAny` | Proxy image has no `USER`; tailscaled needs root DAC for tun/netfilter (device-plugin-provided tun node). | Proxies run as UID 0 in their own netns/UTS/IPC; no host namespaces, no hostPath, seccomp RuntimeDefault via ProxyClass. |
| `seccompProfiles: [runtime/default]` | The ProxyClass selects `RuntimeDefault` explicitly; candidate SCCs whose seccomp allow-list is empty reject an explicit selection, and `allowPrivilegedContainer` does not bypass that check. | Confines the main container to the runtime default profile; no way to request `unconfined` under this SCC. |

**Rung 2 (same SCC, tightened):** if gate G2 proves a non-privileged container
with NET_ADMIN can write the sysctl on RHCOS/SELinux, override
`tailscaleInitContainer.securityContext` in the ProxyClass and flip
`allowPrivilegedContainer: false`. The SCC then grants NET_ADMIN (+ NET_RAW if
G3 keeps it) and the device-plugin tun only — the owner's stated target shape.

**Rung 3 — last resort, documented only:** bind the platform `privileged` SCC
to the proxies SA (cszevaco's original workaround; identical shape to the
existing `openshell-sandbox` precedent in
`charts/openshell-platform/templates/scc-rolebinding.yaml`). Only if the
device-plugin/tun shape fails on OCP.

**Operator pod: no SCC grant — and now actually true.** The operator runs as SA
`operator`, which nothing binds to `tailscale-proxy`; the grant above names the
SCC by `resourceNames` and the subject is `serviceaccount:tailscale:proxies`, so
`operator`, `default` and every other SA in the namespace are unaffected. The
operator keeps the default `restricted-v3` + the `XDG_CONFIG_HOME` chart value
(§2.3). In-process API proxy: no extra grant (same pod). `k8s-proxy` ProxyGroup
pods (alternative for 1a): plain tsnet userspace pods, also no SCC grant, but
they need their own ProxyClass (§4.2) for the `XDG_CONFIG_HOME` env.

**Device plugin (component of rungs 1–2):** squat/generic-device-plugin
DaemonSet — a small third-party binary from docker.io (pin by digest), running
as root (the manifest sets no `runAsNonRoot`) with hostPath `/dev` and the
kubelet device-plugin socket. Upstream's
own manifest runs it **without** `privileged` (all caps dropped, RuntimeDefault
seccomp, `readOnlyRootFilesystem`), so the proposed shape is a second minimal
SCC — `volumes: [configMap, downwardAPI, hostPath, projected, secret]`,
`runAsUser: {type: RunAsAny}`, `seccompProfiles: [runtime/default]`, **no**
`allowPrivilegedContainer` — bound to that DaemonSet's own SA. This is
unproven on OCP: SELinux may block reading `/dev/net/tun` through a hostPath
from a container carrying a container MCS label. Gate G2 tests the narrow shape
first and only falls back to the platform `privileged` SCC for that one SA if it
fails.

Trade-off, not an unconditional improvement: rung 1/2 replaces one <1 s
privileged init container with a **continuously running, root, node-level
component** in the dependency chain. That is a supply-chain and standing-access
trade-off — and if the narrow SCC fails, privileged for the plugin means
standing host-device access on the node. Either shape needs owner acceptance
(open question 4). If the dependency is unacceptable, drop rungs 1–2, keep the
main proxy container privileged (delete the ProxyClass caps/tun overrides),
accept rung-3 semantics with the custom SCC (-62 LOC).

### 4.2 ProxyClass `openshift` (the de-privileging seam)

```yaml
apiVersion: tailscale.com/v1alpha1
kind: ProxyClass
metadata: {name: openshift}
spec:
  statefulSet:
    pod:
      tailscaleContainer:
        securityContext:
          allowPrivilegeEscalation: false
          seccompProfile: {type: RuntimeDefault}
          capabilities: {drop: [ALL], add: [NET_ADMIN, NET_RAW]}
        resources:
          requests: {cpu: 20m, memory: 64Mi}
          limits:   {squat.ai/tun: "1"}
      # tier-2 (gate G2): tailscaleInitContainer.securityContext ->
      #   {privileged: false, capabilities: {add: [NET_ADMIN]}}
```

`defaultProxyClass` also covers **ProxyGroups**: `ProxyGroupSpec.proxyClass` is
optional and "if unset, and there is no default ProxyClass configured, the
operator will create resources with the default configuration" (`api.md`). A
`kube-apiserver` ProxyGroup is a userspace tsnet pod — it has no init container
(`tailscaleInitContainer` is documented as not valid for that type) and cannot
use `NET_ADMIN` or tun, so this ProxyClass would hand it caps it does not need
plus a `squat.ai/tun: 1` limit it never uses, consuming a device-plugin slot
and shrinking the pool for real proxies. If the PG variant of 1a is chosen, add
ProxyClass `openshift-k8s-proxy` carrying only `env: XDG_CONFIG_HOME=/tmp` (no
caps, no tun limit) and set `spec.proxyClass: openshift-k8s-proxy` on the
ProxyGroup (+~8 LOC, only in that branch).

### 4.3 Tailnet-side controls (primary enforcement layer)

Grants (HuJSON) — the tailnet is where access is *denied by default*:

```jsonc
"hosts": {
  // grant selectors accept tags, IPs/CIDRs and host aliases — not arbitrary
  // MagicDNS FQDNs. Fill in the NAS's tailscale IPv4 from the admin console.
  "nas": "100.x.y.z"
},
"grants": [
  // who may reach the exposed Kubernetes API proxy (operator device, in-process mode)
  {"src": ["<owner-login>"], "dst": ["tag:k8s-operator"], "ip": ["tcp:443"]},
  // who may reach generically exposed Services (default proxy tag); prefer
  // per-service tags (tailscale.com/tags) + per-service grants for anything sensitive
  {"src": ["<owner-login>"], "dst": ["tag:k8s"], "ip": ["tcp:<svc-port>"]},
  // the ONLY thing cluster egress may touch: the NAS backup port.
  // Alternative to the host alias: tag the NAS device itself and use that tag.
  {"src": ["tag:k8s-nas-backup"], "dst": ["nas"], "ip": ["tcp:<nas-backup-port>"]}
]
```

- **Grants only enforce where nothing broader overlaps.** Grants are additive to
  the existing policy: if a legacy `acls` rule or grant in story-beta.ts.net
  already lets this source tag reach the NAS (or anything → `*`), appending the
  narrow grant restricts nothing. G0 audits, narrows or removes overlaps, and
  only the policy-level negative tests in G3/G5 demonstrate enforcement. If no
  second identity exists to run them, security acceptance is blocked, not
  waved through (open question 2).
- **Tags**: every proxy identity is a tag, not a user; tags are pre-authorized
  via the OAuth client, so no interactive node approvals. Per-target
  `tailscale.com/tags` on egress Services gives per-target grants (chosen over
  a shared egress ProxyGroup precisely for this granularity; a shared
  ProxyGroup is the scale-up path if many targets appear, at the cost of one
  shared identity).
- **Limit to state honestly**: tailnet ACLs see the *proxy*, not the pod — any
  pod that can reach the egress proxy can use that grant (upstream
  acknowledges this; workload identity is future CNI work per the
  [operator 1.102 blog]). **Namespace placement isolates nothing**: DNS is
  cluster-wide, so any pod in any namespace can resolve
  `nas-backup.minilab.svc`, and any pod can dial the proxy pod address if
  nothing blocks it. The cluster-side control is a NetworkPolicy on the proxy
  pods (pattern-owned, in the same chart) plus whatever egress default-deny the
  consumer namespace already has:

  ```yaml
  # ingress only — the proxy's own control-plane/DERP/WireGuard egress stays open
  apiVersion: networking.k8s.io/v1
  kind: NetworkPolicy
  metadata: {name: egress-proxy-ingress, namespace: tailscale}
  spec:
    # v1.104.7 svc.go labels every standalone Service proxy — ingress AND
    # egress — parent-resource-type: svc (sts.go constants). Name+namespace
    # narrow it to this one egress proxy.
    podSelector:
      matchLabels:
        tailscale.com/parent-resource-type: svc
        tailscale.com/parent-resource: nas-backup
        tailscale.com/parent-resource-ns: minilab
    policyTypes: [Ingress]
    ingress:
    - from:
      - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: minilab}}
      ports: [{protocol: TCP, port: <nas-backup-port>}]
  ```

  `parent-resource-type` alone would also select ingress Service proxies.
  (Alternative: a dedicated egress ProxyClass with `statefulSet.pod.labels` —
  one extra object for no gain here.) **Prove the selector before trusting it:**
  `oc get pods -n tailscale -l tailscale.com/parent-resource=nas-backup,tailscale.com/parent-resource-ns=minilab`
  must return the NAS proxy pod and only it.

  **Acceptance condition — the proxy must see the consumer pod IP.** The
  ExternalName Service resolves through the headless Service to the proxy pod
  IPs, so traffic is expected to arrive from the consumer pod IP with no
  hairpin SNAT — that is the prediction G5 confirms. If the proxy sees the node
  IP instead, namespace isolation is gone: **stop and investigate the
  datapath.** Widening the policy to the node CIDR is *not* an equivalent fix —
  after SNAT it re-opens the NAS to every namespace on the SNO. Proceeding on a
  weaker boundary requires explicit owner sign-off recorded as such.
- **Device posture**: grants carry posture conditions as `srcPosture` (not
  `devicePosture`) on plans that include posture; story-beta's plan is unknown
  (open question 3). If unavailable, tags + grants remain the enforcement layer.
- **noauth vs auth (1a)**: noauth keeps the proxy credential-transparent (your
  `oc` token authenticates to OpenShift as you; tailnet grant gates who reaches
  the proxy). auth mode would add an impersonation ClusterRole
  (`apiServerProxyConfig.allowImpersonation`) mapping tailnet identity → k8s
  user — a larger RBAC exception with no payoff for a single-admin lab.

## 5. Risks

| Risk | Assessment |
|---|---|
| **CPU vs feature 010 budget** (8-CPU SNO, idle target <70%) | Steady-state adds 4 small pods: operator (controller-runtime + tsnet, est. 30–80m), 1 egress proxy (~10–30m), device plugin (50m requested), plus a per-Service ingress proxy only when annotated (~10m each; default request is 1m). Estimate **~100–200m total** (<2.5% of node) — small vs the 010 wins, but the operator adds cluster-wide Service/Ingress watchers that tick the API server, the exact churn 010 minimized. Mitigation: pinned requests (§3.3/§4.2), no metrics/ServiceMonitor enabled, and gate G6 measures idle delta against the 010 baseline before/after. |
| **DERP relay dependency** | Control plane (login.tailscale.com) and, if NAT traversal fails, DERP relays are external. Outbound 443 works; tailnet peers `donnager-linux`/`nas` are LAN-adjacent to 192.168.5.162 so direct WireGuard peerings are expected; DERP is fallback only. Outage mode: existing WireGuard sessions keep flowing; new sessions/API access degrade. |
| **OVN-Kubernetes interaction** | Low: operator docs state proxy forwarding/firewall rules live only in the proxy pod's own network namespace (known CNI exception is Cilium socket-LB, not OVN-K). The `sysctler` writes per-netns `ip_forward`, invisible to the host. Remaining unknowns are SCC/SELinux, not CNI (gates G2/G3). |
| **Image pull source** | docker.io (default) is unverified from this cluster and rate-limited unauthenticated; use the ghcr.io/tailscale mirrors for operator+proxies (verified pull path). The device plugin and `k8s-proxy` image (only needed for the PG variant of 1a) are docker.io-only — pin by digest and verify pulls in G0. |
| **Single-node blast radius** | Everything (operator, proxies, API proxy) runs on `sno`. In-process API proxy binds API access to operator pod uptime; an operator crashloop takes tailnet API access with it (cluster API on the LAN is unaffected). The PG kube-apiserver variant decouples this at +1 pod if it matters. |
| **Let's Encrypt / MagicDNS certs** | API proxy and exposed HTTPS endpoints need tailnet HTTPS certs (LE, per-node `*.ts.net`); LE rate limits are the 1.102+ backoff improvements' whole theme. Tailnet is small (≤6 devices) — nowhere near the 50-certs/week domain limit. noauth mode passes client tokens, but **client-certificate auth cannot traverse the TLS-terminating proxy** — token/`oc login --web` only. |
| **Upgrade path** | No redhat-operators catalog presence; upgrades = chart version bumps in Git (specs/007 digest-recording rule). Operator supports proxies up to 4 minors older; chart pins operator+proxy images to the same appVersion by default, so a bump moves both together. CRDs ship as chart resources and are applied client-side by default (nothing in vp-gitops sets `syncOptions`); the largest at 1.104.7 is ~174 KiB against a 256 KiB apply-annotation limit, so the first oversized bump needs `syncPolicy: {automated: {}, syncOptions: [ServerSideApply=true]}` on the `tailscale` app entry (§3.2 — a top-level `syncOptions` key is not rendered by the clustergroup chart). Upstream is mid-architecture-change (CNI-based future operator) — expect a bigger migration in the 1.10x+ timeframe; the pattern-owned surface (§3) is small enough to absorb it. |
| **Upstream OpenShift support gap** | #10638 still open; our XDG_CONFIG_HOME workaround and device-plugin SCC shape are reasonable-but-unpublished configurations. If both gates fail, fall back to anyuid (operator) + privileged (proxies) as documented last resorts — i.e. the cszevaco 2024 status quo, which does work. |

## 6. Subsequent-phase test plan (ordered gates, no cluster breakage)

Each gate is a GitOps commit + observation. Reverting is **not** "delete both
Applications": proxy cleanup is driven by the operator reconciling deletion (or
de-annotation) of the *parent* Service/Ingress — `Cleanup` in `sts.go` deletes
the proxy StatefulSet with foreground cascading, reads the device ID out of the
proxy state Secret, deletes that device through the API, then the Service and
Secret. That is not an uninstall finalizer on the operator Deployment or on the
ArgoCD Application: operator-created objects are not ArgoCD-tracked, and the
operator's own device is not covered at all. Ordered uninstall:

1. Remove the usage objects (annotated Services, ExternalName Services) from Git
   **while the operator and its OAuth credentials are still running**, then sync
   the owning Application **with pruning** (`argocd app sync --prune` — auto-sync
   never prunes, so an unsynced removal changes nothing and runs no finalizer).
   Wait until the `tailscale.com/finalizer` on those Services is gone and their
   `ts-*` StatefulSets/Pods/Secrets are gone.
2. Admin console: confirm every proxy device is gone, then delete the operator's
   own device (`tailscale-operator`) manually — nothing in the cluster will.
3. Delete leftover tailscale CRs while the operator still runs — `oc get
   proxyclass,proxygroup,proxygrouppolicy,connector,dnsconfig,peerrelay,recorder,tailnet -A`,
   remove anything that is not the pattern's ProxyClass. Deleting CRDs before
   their instances finish cleanup can leave CRs/CRDs terminating after the
   operator disappears — the CRD cleanup controller deletes instances and waits
   for them to go; it does not skip their finalizers.
4. Remove the `tailscale-config`, `tailscale` and namespace entries from
   `clusterGroup` in `values-prod.yaml`, then run an **explicit, reviewed sync
   with pruning** of the parent (`argocd app sync --prune`, or the console/`oc`
   equivalent). The live parent is `selfHeal: true` + `retry`, with **no**
   `automated.prune`: a Git removal deletes nothing by itself, and deleting a
   child `Application` by hand only gets recreated by auto-sync. Delete the
   namespace once empty.
5. **Accept CRD deletion.** The CRDs are ordinary chart resources in the
   `tailscale` Application (`installCRDs: true`, §2.2), so the prune above
   deletes them — and each CRD deletion cascades to any CR still present. "Leave
   the CRDs" is not available: retaining them needs a separate mechanism (e.g. a
   `argocd.argoproj.io/sync-options: Delete=false` copy outside the chart),
   which this design does not add. Reinstall re-creates them from the chart.

G7 drills exactly this order.

**Negative-test rule (G3–G5):** a denial only counts if (1) the same identity
and path were proven working first, and (2) cluster-side filtering (netpol,
DNAT, DNS, a closed port) is ruled out as the cause — otherwise the test proves
the listener was closed, not the tailnet grant.

- **G0 — preflight (read-only)**: tailnet admin console: MagicDNS + HTTPS
  certificates on; `tagOwners` and OAuth client created; **audit the existing
  `acls` rules and grants for anything that already lets `tag:k8s-nas-backup`
  (or a wildcard) reach the NAS or the cluster, and narrow or delete those
  overlaps** — otherwise §4.3 restricts nothing; record the NAS's tailscale IPv4
  for the `hosts` alias; Vault path `secret/data/hub/tailscale-oauth` seeded.
  From the node (or a debug pod): pull `ghcr.io/tailscale/k8s-operator:1.104.7`
  and the digest-pinned `squat/generic-device-plugin`. *Pass:* pulls succeed and
  the only rules able to reach the NAS are the ones in §4.3.
- **G1 — operator runs unprivileged**: commit A (§3.2) — no SCC, no ProxyClass,
  no device plugin. *Pass:* operator pod Running (no `/.config` crash) and
  `oc get pod -n tailscale -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}'`
  prints `restricted-v3` — that annotation is the admission record; the pod's
  `securityContext` proves nothing. Also
  `oc auth can-i use securitycontextconstraints/tailscale-proxy --as=system:serviceaccount:tailscale:operator`
  → no; device `tailscale-operator` in the admin console with `tag:k8s-operator`;
  `oc get crd proxyclasses.tailscale.com` succeeds.
- **G2 — SCC + ProxyClass + tun (admission and plumbing, not reachability)**:
  merge scc.yaml, proxyclass.yaml, device-plugin.yaml (commit B). *Pass:*
  ProxyClass `openshift` Ready; plugin pod Running with **no** `privileged` in
  its effective securityContext and `oc describe node sno` showing `squat.ai/tun`
  capacity. Then apply **two** throwaway annotated Services (one `expose=true`,
  one egress to the NAS on an unused port — refused is fine) so two proxy pods
  run **concurrently**, proving the device `count` covers ingress + egress; for
  each proxy pod check: admitted, `openshift.io/scc: tailscale-proxy`, init
  container privileged as templated, main container `NET_ADMIN`+`NET_RAW` with
  `seccompProfile: RuntimeDefault` and a `squat.ai/tun` limit,
  `oc exec … -- cat /proc/sys/net/ipv4/ip_forward` → `1`, and `tailscale status`
  inside the pod shows Running. **Cleanup before G3 (device slots):** delete
  both throwaway Services, wait for their `tailscale.com/finalizer` to clear and
  their `ts-*` StatefulSets/Pods/Secrets to go, and confirm both tailnet devices
  are gone — a slot only frees when its pod is gone, and G5 needs three
  concurrent proxies against `count: 4`. *Also decides rung 2:* patch a throwaway pod
  with the init container's command, `privileged: false` and `NET_ADMIN` only;
  if both the IPv4 and the conditional IPv6 write succeed, flip the
  init-container override and `allowPrivilegedContainer: false`. *Also decides
  the plugin's SCC:* if the narrow (non-privileged) plugin cannot enumerate
  `/dev/net/tun`, either accept `privileged` for that one SA or drop the plugin
  (open question 4) — record which.
- **G3 — requirement 1b (forwarding + policy)**: disposable ClusterIP Service
  (e.g. a one-pod httpd in `minilab`) annotated `tailscale.com/expose=true`,
  hostname `ts-test`. *Pass:* proxy pod main-container caps exactly
  `NET_ADMIN`+`NET_RAW` (`oc get pod -o jsonpath='{.spec.containers[0].securityContext}'`);
  from a tailnet client (`donnager-linux` or laptop)
  `curl http://ts-test.story-beta.ts.net` → 200; **policy negative test with the
  same identity**: the same client against the same URL while the grant is
  narrowed (or from a non-granted identity for the same destination) is refused
  — a different source identity proves nothing if the hole is elsewhere in the
  policy. **Cleanup:** delete test Service, verify proxy StatefulSet + tailnet
  device removed.
- **G4 — requirement 1a (API server)**: chart value `apiServerProxyConfig.mode:
  noauth` (already in §3.3; operator restarts). From a tailnet client:
  `oc login --server=https://tailscale-operator.story-beta.ts.net
  --token=<kube:admin-token>` then `oc get nodes`. *Pass:* API works over the
  tailnet address with token auth; **policy negative tests required** — a
  non-granted tailnet identity cannot connect, *and* the tested identity's grant
  to the known-working listener is temporarily revoked (drop `tcp:443` from its
  `dst: ["tag:k8s-operator"]` grant, retry → refused), then restored and
  re-verified to connect. A port nothing listens on proves nothing. *Note:* client-cert auth
  expected to fail through the proxy (TLS termination) — token only.
- **G5 — requirement 2 (egress to NAS + isolation)**: apply the `nas-backup`
  ExternalName Service (§3.4) with the real backup port. From a pod in
  `minilab`: `oc -n minilab run r --rm -it --image=quay.io/... -- nc -vz
  nas-backup <port>` (or curl if HTTP). *Pass:* the NAS port answers via
  `nas-backup.minilab.svc`. **Two negative tests, both required:**
  (a) *same identity, different target* — a second ExternalName Service in
  `minilab` with the **same** `tailscale.com/tags: tag:k8s-nas-backup`, aimed at
  a different known-reachable tailnet host on the **same permitted port**, must
  be refused. Two preconditions or the denial proves nothing: the fixture proxy
  needs its own ingress netpol (the §4.3 selector is `nas-backup`-specific), and
  the path must be shown working **first** by temporarily adding a grant
  `tag:k8s-nas-backup → that host:port` (traffic flows), then removing it
  (refused), then restoring the §4.3 grant. Only that with/without-grant
  difference is evidence; a different tag proves nothing either (the block could
  be that tag's absence);
  (b) *isolation* — a pod in a namespace outside the netpol allow-list cannot
  reach the proxy pod (`nc -vz <proxy-pod-ip> <port>` times out), and the proxy
  sees the consumer **pod** IP (§4.3). If it sees the node IP, stop and
  investigate the datapath — do not widen the policy to the node CIDR; only a
  documented owner acceptance of the weaker boundary continues. Run this with
  the G3 test Service re-applied so one ingress and one egress proxy are
  scheduled **concurrently** — the real test of the device `count`. G2's two
  fixtures must already be deleted (§3.4: 4 concurrent slots); (a) adds a third
  proxy — three total, leaving one spare slot — delete every fixture afterwards.
- **G6 — CPU soak**: 1 h at idle with the full stack vs the pre-install
  baseline (`oc adm top node` / MonitoringStack dashboard). *Pass:* sustained
  node CPU delta ≤ ~200m and stays under the 010 idle target (<70% of 8 CPU).
- **G7 — rollback drill (ordered uninstall, §6 intro)**: (1) remove the usage
  objects from Git with the operator still up, sync that app with `--prune`,
  and wait for the `tailscale.com/finalizer` and the
  `ts-*` StatefulSets/Pods/Secrets to go;
  (2) admin console: proxy devices gone, then delete the operator's own device
  by hand; (3) delete leftover tailscale CRs while the operator is up;
  (4) remove the `tailscale-config`/`tailscale`/namespace entries from
  values-prod.yaml and sync the parent **with pruning** — it is `selfHeal` only,
  no `automated.prune`, so nothing is deleted until an explicit reviewed
  `argocd app sync --prune`; (5) confirm the *`tailscale`* CRDs go with the
  pruned `tailscale` Application — that is the accepted consequence, not a
  failure; (6) the SCC and ClusterRole are cluster-scoped, the RoleBinding is
  namespaced, all three tracked via `tailscale-config`: confirm the child
  Application's cascading-deletion finalizer removes its tracked SCC,
  ClusterRole and RoleBinding. *Pass:* no `ts-*` resources, no `operator-oauth`
  Secret, no proxy device left in the console, no `*.tailscale.com` CRDs left,
  no `tailscale` entries left in values-prod.yaml (a later sync must not
  resurrect the apps), CPU back to the pre-install baseline (G6).
  Deleting both Applications and stopping there is **not** a pass: it strands
  the proxies of annotated Services and leaves the operator device.

## 7. Open questions

1. **NAS backup port/protocol** (tcp only? rsync 873 / NFS 2049 / HTTPS 443?)
   — needed to write the exact grant and Service port.
2. **Is `donnager-linux` (or another tailnet device) usable as a negative-test
   client** for G3/G4/G5, or is the owner's laptop the only tailnet client? All
   three gates now require a same-identity negative test; without a second
   reachable target the policy tests cannot prove anything.
3. **story-beta plan tier** — posture conditions (`srcPosture`) in grants require
   a plan with posture; if Personal, tags+grants are the ceiling (acceptable).
4. **Standing-privilege preference**: privileged init container only (rung 1,
   recommended) vs dropping the device plugin and keeping the main container
   privileged (fewer moving parts, larger standing privilege)? Whichever shape
   G2 proves also needs explicit acceptance, including privileged for the device
   plugin if its narrow SCC fails.
5. **API proxy topology**: in-process (proposed, minimal) vs kube-apiserver
   ProxyGroup (+1 pod, decouples API access from operator restarts, needs the
   docker.io `k8s-proxy` image and its own ProxyClass §4.2) — worth the extra pod
   on an SNO?
6. **Accept Service-mediated egress as requirement 2?** This design exposes
   tailnet targets only as Kubernetes Services (`nas-backup.minilab.svc`). Pods
   cannot dial `nas.story-beta.ts.net` or a raw `100.x` address, and ts.net names
   do not resolve in-cluster (no `DNSConfig`). If the backup tooling cannot be
   pointed at a Service DNS name, requirement 2 is unmet and needs a different
   design (stub zone + routing), not a tweak here.

## References

- Operator blog 1.102 (Sep 2026): https://tailscale.com/blog/kubernetes-operator-1102
- cszevaco OpenShift walkthrough (2024, operator 1.70): https://blog.cszevaco.com/blog/tailscale
- Tailscale source (checked 2026-12-02; version-sensitive claims re-checked at tag
  v1.104.7): `cmd/k8s-operator/deploy/chart/{values.yaml,templates/{deployment,oauth-secret,_helpers.tpl}.yaml}`,
  `cmd/k8s-operator/deploy/manifests/{proxy,userspace-proxy}.yaml`,
  `cmd/k8s-operator/deploy/crds/*.yaml` (sizes),
  `cmd/k8s-operator/{sts.go,svc.go,proxygroup_specs.go,operator.go}` — parent
  labels (`tailscale.com/parent-resource{,-type,-ns}`, value `svc` for ingress
  *and* egress Service proxies) are `sts.go` constants set by
  `childResourceLabels`/`maybeProvision` in `svc.go`,
  `cmd/k8s-proxy/k8s-proxy.go`, `tsnet/tsnet.go`,
  `k8s-operator/apis/v1alpha1/types_proxyclass.go`,
  `k8s-operator/api.md` — repo https://github.com/tailscale/tailscale
- Chart repo/pin: https://pkgs.tailscale.com/helmcharts/index.yaml (1.104.7)
- Egress docs: https://tailscale.com/docs/kubernetes-operator/egress
- Tun device plugin: https://github.com/squat/generic-device-plugin —
  `manifests/generic-device-plugin.yaml` (unprivileged: caps dropped, RuntimeDefault,
  hostPath `/dev` + `/var/lib/kubelet/device-plugins`) and the flag help
  (`--domain` defaults to `devic.es`, `--device` `count` defaults to 1)
- Issues: #10638 (OpenShift operator startup, open),
  #10814 (tun/privileged, closed; device-plugin workaround
  https://github.com/tailscale/tailscale/issues/10814#issuecomment-2479977752),
  kubernetes/kubernetes#129157 (runc tun break)
- k8s 1.36 SecurityContext (no `devices` field):
  https://github.com/kubernetes/kubernetes/blob/release-1.36/staging/src/k8s.io/api/core/v1/types.go
- Clustergroup chart application rendering (`.syncPolicy` verbatim, default
  `automated: {}` + `retry.limit: 20`): https://github.com/validatedpatterns/clustergroup-chart/blob/main/templates/plumbing/applications.yaml
- Repo: specs/007-openshell-external-charts/contracts/external-chart-contract.md,
  charts/openshell-platform/templates/scc-rolebinding.yaml,
  charts/dex-config (ExternalSecret pattern), values-secret.yaml.template,
  specs/010-reduce-cpu-usage/ (CPU budget)
