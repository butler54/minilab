# Data Model: Deploy Tailscale Operator to the minilab Cluster

**Feature**: `015-tailscale-operator` | **Phase 1 artifact**

This feature adds no application code or storage; the "data" is a set of declared
Kubernetes/tailnet objects and their relationships. Fields below are logical; exact
YAML lives in `charts/tailscale-config` and `overrides/values-tailscale.yaml` (see
[contracts/tailscale-values-contract.md](contracts/tailscale-values-contract.md)).

## Entities

### TailnetIdentity (tag)

Pre-authorized non-user identity held by the OAuth client; the unit the tailnet
policy layer grants or denies.

| Field | Value / rule |
|---|---|
| `tag:k8s-operator` | operator device; tag owner = OAuth client; MUST exist in `tagOwners` before commit A |
| `tag:k8s` | default proxy tag (chart `proxyConfig.defaultTags`); owner `tag:k8s-operator` |
| `tag:k8s-nas-backup` | per-egress-target tag; owner `tag:k8s-operator`; future-phase usage |
| Validation | every tag used by an annotation MUST be owned by `tag:k8s-operator`, else device registration fails |

### OperatorCredential

| Field | Rule |
|---|---|
| Vault path | `secret/hub/tailscale-oauth` (KV v2) |
| Keys | `client-id`, `client-secret` — exact names; ExternalSecret maps them to `client_id`/`client_secret` |
| Secret name | `operator-oauth` in namespace `tailscale` (chart `<fullname>-oauth`, fullname defaults to `operator`) |
| Constraint | never in Git; presence is a commit-A pass criterion (pod waits, does not crash-loop, without it) |
| OAuth client scopes | Devices Core: write, Auth Keys: write; tagged `tag:k8s-operator` |

### ExposedServiceProxy (operator-managed, not Git-declared)

| Field | Rule |
|---|---|
| Parent | annotated Service (ingress) or ExternalName Service (egress) |
| Selector labels | `tailscale.com/parent-resource-type: svc`, `tailscale.com/parent-resource: <name>`, `tailscale.com/parent-resource-ns: <ns>` — the netpol selector basis |
| Security context | ProxyClass `openshift`: caps drop ALL + NET_ADMIN/NET_RAW, seccomp RuntimeDefault, `squat.ai/tun: "1"` limit |
| Admission | SCC `tailscale-proxy`, bound to SA `proxies` in ns `tailscale` only |
| Tun slot | consumes 1 of 4 concurrent slots; freed only when pod + state Secret + tailnet device are gone |
| Lifecycle | created/deleted by the operator reconciling the parent Service; removal of parent MUST be pruned (`argocd app sync --prune`) to trigger the finalizer |

### EgressService (Git-declared usage object — future phase, pattern established here)

| Field | Rule |
|---|---|
| Kind | ExternalName Service in the consumer namespace |
| Annotations | `tailscale.com/tailnet-fqdn: <target>`, `tailscale.com/tags: tag:<per-target>` |
| Constraint | one per tailnet target; consumers dial the Service DNS name only (no raw 100.x, no ts.net resolution) |
| Cluster-side guard | netpol selected by the parent-resource labels above, allow-list by consumer namespace + target port |

### TunDevicePlugin (node DaemonSet)

| Field | Rule |
|---|---|
| Image | `squat/generic-device-plugin:0ae0011@sha256:6fd80237…` |
| Args | `--domain=squat.ai`, tun device group `count: 4` |
| Security | its own minimal SCC (hostPath `/dev` + kubelet socket, no privileged), bound to its own SA only |

## Relationships

```text
Vault(secret/hub/tailscale-oauth) ──ExternalSecret──> Secret operator-oauth
                                                            │ mounted at /oauth
                                                            v
 annotated Service <──reconciles── operator ──creates──> proxy StatefulSet (SA proxies)
       │                                                      │ admitted by
       │ tags (per-target)                                    v
       └────────────> tailnet grants <────────────── SCC tailscale-proxy (+ClusterRole
                                                      by resourceNames, RoleBinding
                                                      to SA proxies only)
 device plugin DaemonSet ──advertises──> squat.ai/tun capacity ──limits──> proxy pods
```

## State transitions

- **Commit A → B**: `charts/tailscale-config` values flip
  `proxyClass.enabled`/`devicePlugin.enabled` false→true; B is applied only after
  A's pass criteria (operator Running under `restricted-v3`, `operator-oauth`
  present, CRDs installed, operator device registered).
- **Usage object → proxy**: annotation present + operator healthy → proxy
  StatefulSet/Pod/Secret created; annotation/parent removed **with prune** →
  `tailscale.com/finalizer` runs device de-registration → slot freed.
- **Removal (G7)**: usage objects first (operator up) → operator's own device
  deleted manually → pattern entries pruned; CRD deletion cascades accepted.
