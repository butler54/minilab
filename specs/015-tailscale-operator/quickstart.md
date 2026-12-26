# Quickstart: Tailscale Operator Rollout & Validation

**Feature**: `015-tailscale-operator` | **Phase 1 artifact**

Run guide for the staged rollout. Commands use
`OC="oc --context default/api-sno-tokyo-brunch-com:6443/kube:admin"` — the shell's
default context points at a different cluster. Deployment happens by pushing to
`main` (parent app `minilab-prod` auto-syncs; it never prunes).

## Prerequisites (G0 — owner, external, before commit A is merged)

1. Tailnet `story-beta.ts.net`: MagicDNS **on**, HTTPS certificates **on**.
2. `tagOwners`: `"tag:k8s-operator": []`; `tag:k8s`, `tag:k8s-nas-backup`,
   `tag:k8s-apiserver` owned by `tag:k8s-operator`.
3. OAuth client: scopes *Devices Core: write*, *Auth Keys: write*, tagged
   `tag:k8s-operator`.
4. Audit existing `acls`/grants for overlaps that already let the proxy tags (or a
   wildcard) reach the NAS/cluster; narrow them.
5. Seed Vault: `vault kv put secret/hub/tailscale-oauth client-id=… client-secret=…`
   (keys exactly `client-id` / `client-secret`).
6. From the node (or a debug pod): `podman pull` the pinned images —
   `ghcr.io/tailscale/k8s-operator:v1.104.7`, `ghcr.io/tailscale/tailscale:v1.104.7`,
   and the digest-pinned device plugin.
7. Confirm a second tailnet client for the negative tests (or accept
   sequential same-client tests with temporary grant toggles).

## Commit A — install only

Merge: `values-prod.yaml` entries, `overrides/values-tailscale.yaml`,
`charts/tailscale-config` (with `proxyClass.enabled=false`,
`devicePlugin.enabled=false`), `values-secret.yaml.template` entry, static test,
and `docs/tailscale-feasibility.md`. Then push to `main`.

Pass criteria (all must hold before commit B):

```bash
$OC get pod -n tailscale -l app.kubernetes.io/name=tailscale-operator   # Running
$OC get pod -n tailscale -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}'  # restricted-v3
$OC get secret operator-oauth -n tailscale                               # exists
$OC get crd proxyclasses.tailscale.com                                   # exists
```

Plus: device `tailscale-operator` visible in the admin console with
`tag:k8s-operator`, and `oc auth can-i use securitycontextconstraints/tailscale-proxy
--as=system:serviceaccount:tailscale:operator` → no.

If the first sync fails with `metadata.annotations: Too long` on a CRD, add the
documented escape hatch to the `tailscale` app entry (must restate `automated: {}`):

```yaml
    syncPolicy:
      automated: {}
      syncOptions: ["ServerSideApply=true"]
```

## Commit B — proxy path on

Flip `proxyClass.enabled` and `devicePlugin.enabled` to `true`, push.

Gate G2 (admission, not reachability):

```bash
$OC get proxyclass openshift -n tailscale            # Ready
$OC get pod -n tailscale -l app=tailscale-device-plugin   # Running, not privileged
$OC describe node sno | grep -i squat.ai/tun         # capacity 4
```

Then two throwaway annotated Services (one `expose=true`, one egress to an unused
NAS port) to prove two concurrent proxies, checking per proxy pod: admitted under
`openshift.io/scc: tailscale-proxy`, main container caps exactly
`NET_ADMIN`+`NET_RAW` with `RuntimeDefault` seccomp and a `squat.ai/tun` limit,
`cat /proc/sys/net/ipv4/ip_forward` → 1. **Delete both fixtures and wait for their
`tailscale.com/finalizer` and `ts-*` resources to clear before continuing** (slot
budget). Also run the rung-2 probe: patch a throwaway pod with the init command,
`privileged: false`, `NET_ADMIN` only — if the sysctl writes succeed, flip the
init override and `allowPrivilegedContainer: false`.

Gates G3–G5 (functional + negative tests, exact procedures in
`docs/tailscale-feasibility.md` §6): exposed Service via tailnet DNS; API login via
`https://tailscale-operator.story-beta.ts.net` (token auth only — client certs
cannot traverse the proxy); egress + isolation with the with/without-grant rule and
the pod-IP-not-node-IP check (if the proxy sees the node IP: **stop**).

Gate G6 (CPU soak): 1 h idle, `oc adm top node`; pass = sustained delta ≤ ~200m
and node idle < 70%.

## Static validation (repo-side, every run)

```bash
make test-tailscale   # or the target name chosen in tasks.md; bash, no cluster
```

Asserts: chart pin `1.104.7` exactly once, no vendored chart content under
`charts/`, SCC RoleBinding subject is exactly `system:serviceaccount:tailscale:proxies`,
staged flags match the commit under test, secret template entry present, device
plugin digest pinned.

## Rollback (G7 — ordered, drill once)

1. Remove usage objects from Git **while the operator runs**; `argocd app sync
   --prune` the owning app; wait for finalizers and `ts-*` resources to clear.
2. Admin console: proxy devices gone; delete `tailscale-operator` device by hand.
3. Delete leftover tailscale CRs while the operator is still up.
4. Remove `tailscale-config`/`tailscale`/namespace entries; explicit pruned sync of
   `minilab-prod`. CRD deletion cascades — accepted.
5. Verify: no `ts-*` resources, no `operator-oauth`, no `*.tailscale.com` CRDs, no
   SCC/ClusterRole/RoleBinding residue, CPU back to baseline.

Deleting both Applications without this order strands devices and proxy state —
that is not a pass.

## Run log

### 2026-12-04 — commit A deployed, G1 + G4-positive PASS

- **Deploy (T012)**: commit A merged to `main` (9857f46), auto-synced by
  `minilab-prod`. Both child Applications `tailscale` + `tailscale-config`
  Synced/Healthy. Parent `minilab-prod` Degraded = pre-existing
  `rhbk-operator` Subscription (since 2026-11-14), unrelated.
- **G1 (T013) PASS**: operator pod Running (1/1); admitted under
  `openshift.io/scc: restricted-v2` (OCP 5.0 default restricted profile —
  same no-grant outcome the doc predicted for restricted-v3), non-root UID
  1000920000, all caps dropped; `operator-oauth` Secret synced from Vault
  (ExternalSecret SecretSynced); `proxyclasses.tailscale.com` CRD
  Established=True; `oc auth can-i use scc/tailscale-proxy
  --as=system:serviceaccount:tailscale:operator` → no; operator log:
  tsnet auth OK, `API server proxy in noauth mode is listening on :443`.
- **Incident (resolved)**: first login joined the WRONG tailnet
  (`tailf4c4b.ts.net`) — the OAuth client had been generated while the
  admin console was switched to that tailnet. Fix: new OAuth client +
  policy in `story-beta.ts.net`, Vault re-seeded (forced ExternalSecret
  sync via `reconcile.external-secrets.io/forced-sync` annotation),
  deleted the operator's tsnet state Secret `operator` + rollout
  restart — fresh registration into story-beta (NodeID n3WS7XBoHD21CNTRL
  superseded; device `tailscale-operator`, `tag:k8s-operator`,
  100.97.248.118). Stray device deleted from tailf4c4b by owner.
- **Policy syntax corrections (live-learned)**: grants `ip` uses COLON
  syntax (`tcp:443`, `*`), not the ACL-style slash form — the slash form
  fails console validation ("port range tcp/443: invalid first
  integer"). Feasibility doc §4.3 fixed accordingly (a77cd1f).
- **G4 positive (T015) PASS**: from tailnet client (Mac,
  `butler54@github`):
  `oc login --server=https://tailscale-operator.story-beta.ts.net --token=<kube:admin>`
  → `oc whoami` = kube:admin; `oc get nodes` = sno v1.36.5. TLS verified
  against the tailnet-issued cert (no --insecure). WireGuard path direct
  via the SNO LAN IP (disco ping 1ms).
- **Pending**: G4 negative tests (T016) — grant-toggle with/without test
  on `tcp:443`; then commit B (T017–T023).

### 2026-12-04 — commit B deployed, G2 PASS + G5-positive preview

- **Deploy (T021)**: commit B merged (88bcf68); child app needed a manual
  refresh annotation to pick up the revision beyond the 3-min poll.
- **G2 admission PASS**: ProxyClass `openshift` ProxyClassValid; device
  plugin registered (`squat.ai/tun: 4` allocatable); two concurrent proxy
  pods (ingress fixture + egress fixture) admitted under
  `openshift.io/scc: tailscale-proxy` with caps exactly NET_ADMIN+NET_RAW
  (drop ALL), RuntimeDefault seccomp, `squat.ai/tun: 1` limits,
  `ip_forward=1`; init container privileged as templated (rung 1).
- **G2 live-learned fixes (both now in Git, f0dc36f + test guards)**:
  1. OCP 5.0 API server strips `hostPath` from SCC `.volumes` unless the
     legacy `allowHostDirVolumePlugin: true` is also set — caused permanent
     ArgoCD OutOfSync + pod admission failure.
  2. The container MCS label cannot dial the kubelet device-plugin socket;
     fixed with SELinux type `spc_t` (device-plugin-standard, still
     non-privileged, caps dropped, no host namespaces). Narrower than the
     documented privileged fallback; privileged-for-one-SA not needed.
- **Rung-2 probe: NOT achievable** — a non-privileged NET_ADMIN container
  gets EROFS writing `/proc/sys/net/ipv4/ip_forward` (runtimes mount
  /proc/sys read-only for non-privileged containers). The privileged <1s
  sysctler init container is the permanent shape; SCC stays
  `allowPrivilegedContainer: true`.
- **Startup race (self-healed)**: proxy pods crashlooped ~4 restarts with
  `tstun.New: no such device` while the kubelet device allocations settled
  after plugin registration; recovered at restart 5 (chart retry policy).
  A standalone test pod (same SA/SCC/caps/limit) opened /dev/net/tun fine,
  confirming the platform path.
- **G5-positive preview (fixtures)**: egress proxy installed forwarding
  rules to 100.102.229.31 (nas). From a minilab pod:
  `http://ts-g2-nas.minilab.svc:9100/metrics` → 200, 217 KB (DNS path) and
  direct proxy-pod-IP:9100 → 200 (IP path). Tailnet grant
  `tag:k8s-nas-backup → nas` enforced working. Negative tests (G5a/b) and
  netpol entry still pending.

### 2026-12-04 — egress promoted to Git, fixtures cleaned, G5-positive + isolation PASS

- **Egress usage objects**: `egress.targets` in charts/tailscale-config now
  renders, per tailnet target, the ExternalName Service in the consumer
  namespace AND its proxy netpol (netpol.yaml folded into egress.yaml).
  First target: `nas-metrics` (minilab → nas.story-beta.ts.net:9100,
  tag:k8s-nas-backup). Test-asserted (Service shape, tag, netpol
  selector/port). Merged ca1dd6f.
- **Live**: proxy ts-nas-metrics-g94k4-0 Running (0 restarts), forwarding
  rules installed. From a minilab pod:
  `http://nas-metrics.minilab.svc:9100/metrics` → 200, 217 KB.
- **G5b isolation negative PASS**: from ns `default` (outside the netpol
  allow-list) the same URL times out — namespace isolation enforced.
- **Fixture cleanup PASS**: ts-g2-ingress + ts-g2-nas deleted; their ts-*
  StatefulSets/Pods/Secrets and tailnet devices gone (no residue on the
  Mac's peer list); 1 of 4 tun slots in use (nas-metrics only).
- **Pending in G5**: (a) same-identity different-target refusal
  (with/without-grant on a second target) — needs a temporary second
  egress fixture + grant toggle; also G4 negative (T016) and G3 (T023).

### 2026-12-26 — reboot regression: `tun` module missing at boot → MachineConfig fix

- **Symptom**: all three egress proxies (nas-metrics, homeassistant,
  donnager-linux) crashlooping ~1800 restarts since the node rebooted
  2026-12-18 07:24 into RHCOS 9.8.20261214-1 / kernel 5.14.0-687.75.1.
  `tstun.New("tailscale0"): no such device` in every proxy log.
- **Root cause**: `tun` is a loadable kernel module and nothing loads it at
  boot (`/etc/modules-load.d/` only had the base `iptables.conf` loading
  `ip_tables`). `/dev/net/tun` exists as a static node with no driver —
  open(2) returns ENODEV — while the device plugin still advertises
  `squat.ai/tun` capacity because the *path* exists. The 2026-12-04
  "startup race" note above was the same symptom masked by a node that had
  the module loaded from earlier activity; reboot persistence was never
  gated. The feasibility doc's "CONFIG_TUN built in" claim was wrong
  (corrected in docs/tailscale-feasibility.md).
- **NNCP rejected**: nmstate/NNCP is not installed and expresses network
  state (interfaces/routes/DNS), not kernel modules; installing an operator
  could not fix this and violates Simplicity First.
- **Fix (GitOps)**: `charts/tailscale-config/templates/machineconfig-tun.yaml`
  renders `MachineConfig/99-minilab-tailscale-modules` (master pool) writing
  `/etc/modules-load.d/tailscale.conf` with `tun` plus the legacy netfilter
  table modules (`ip_tables`, `iptable_filter`, `iptable_nat`, `ip6_tables`,
  `ip6table_filter`, `ip6table_nat` — only `ip_tables` was previously
  force-loaded). Gated on `devicePlugin.enabled`; test-asserted in
  `tests/test-tailscale-values.sh` (stage A renders none; stage B asserts
  name/role/path/mode/module list; no `storage.directories`).
- **Reboot gate (permanent)**: after any node reboot, verify
  `oc debug node/sno -- chroot /host sh -c 'grep ^tun /proc/modules'`
  BEFORE trusting proxy health; `/dev/net/tun` existing is NOT evidence
  (static node without driver). MCO rollout applies the MachineConfig and
  reboots the SNO; the module loads before kubelet starts.
- **Rollout evidence (2026-12-26, commit `c040b2b`)**: child app
  `tailscale-config` picked up the revision after a hard refresh annotation
  (600s reconciliation cadence otherwise) and auto-sync created
  `MachineConfig/99-minilab-tailscale-modules`; MCO rolled the SNO
  (rendered-master-51dec5cd…, API outage ~5 min), node converged
  `Updated=True/Degraded=False`. Post-boot host check: `tun` Live in
  `/proc/modules`, all six netfilter table modules loaded,
  `/etc/modules-load.d/tailscale.conf` present. All three proxies Running
  with **0 restarts** (were ~1818 crashloop restarts); startup logs show
  netfilter in nftables mode with forwarding rules installed.
- **Egress verification**: `nas-metrics` HTTP 200 (218 KB) from a minilab
  pod; `donnager-linux:22` connects and holds (SSH listening — ports
  80/443/9100 refused on the remote host, a host-side service state, not
  the proxy); `homeassistant` proxy healthy but the target device has been
  offline 98d — remote-side, out of scope. Netpol isolation negative PASS:
  same URL from ns `default` times out. tun pool: 3/6 slots in use,
  device plugin healthy.
- **Post-reboot gate result**: the MCO rollout reboot IS the persistence
  proof — module loaded from the new modules-load.d at boot, before
  kubelet, with no manual `modprobe` anywhere in the path.
