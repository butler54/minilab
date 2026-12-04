# Feature Specification: Deploy Tailscale Operator to the minilab Cluster

**Feature Branch**: `015-tailscale-operator`

**Created**: 2026-12-03

**Status**: Draft

**Input**: User description: "Deploy and configure tailscale operator to the minilab cluster after first reading docs/tailscale-feasibility.md which contains a full feasibility assessment of doing so."

**Reference**: `docs/tailscale-feasibility.md` (2026-12-02) is the authoritative
feasibility assessment for this feature; every requirement below traces to its
verdicts (§1), design (§3), security exceptions (§4) and gate plan (§6). The
scope decisions recorded here resolve that document's open questions 1, 4, 5
and 6 as follows: full staged install (commit A + commit B), rung-1 privilege
ladder, in-process API-server proxy, Service-mediated egress accepted.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Cluster Joins the Tailnet, GitOps-Only (Priority: P1)

As the cluster owner, I want the single-node lab cluster to become a member of
my existing tailnet, declared entirely in Git and reconciled by the pattern's
Argo CD, so that cluster membership is auditable, reproducible and recoverable
like every other workload in the lab — with no manual on-cluster mutation and
no secret material ever entering Git.

**Why this priority**: Nothing else in this feature is possible until the
operator authenticates to the tailnet and runs; this story is the MVP slice.
It also carries the constitution's core constraint (GitOps-first, secrets via
vault/external-secrets) and the upstream OpenShift incompatibility that the
feasibility assessment worked around (operator must run under the default
restricted security context, not a loosened one).

**Independent Test**: After the first staged commit is merged and synced, the
operator pod is Running under the default restricted security context (verifiable
via the pod's admission annotation), its credential secret exists in the
operator namespace and was populated from the vault-backed store (no secret in
Git), and the operator's device appears in the tailnet admin console with the
expected tag.

**Acceptance Scenarios**:

1. **Given** the cluster has no tailscale components, **When** the first staged
   commit is merged and Argo CD syncs it, **Then** a dedicated namespace holds
   the operator, the operator pod reaches Running without any
   cluster-admin-granted security-context exception, and its device is
   registered in the tailnet.
2. **Given** the operator's authentication credentials are required, **When**
   the deployment reconciles, **Then** the credentials are delivered from the
   existing vault-backed secret store (never committed to Git) and the operator
   authenticates without interactive node approval (pre-authorized tagged
   identity).
3. **Given** a rebuild-from-scratch of the cluster from Git, **When** the
   pattern is re-applied, **Then** the same join is reproduced with no manual
   cluster-side steps beyond the documented external tailnet prerequisites.

---

### User Story 2 - Kubernetes API Reachable Over the Tailnet (Priority: P2)

As the cluster owner working from a machine that is only on the tailnet, I want
to reach the cluster's API endpoint through a tailnet address, so that I can
administer the lab from anywhere on my tailnet without a VPN concentrator or
exposing the API to my home LAN or the internet.

**Why this priority**: This is requirement 1a of the feasibility assessment and
the operator's cheapest high-value capability — a chart-level setting using the
operator's own in-process userspace proxy, with no additional pods and no
additional security exceptions. It builds directly on story 1.

**Independent Test**: From a tailnet-connected client, authenticate against the
cluster using the tailnet-resolved API address with existing token credentials
and perform basic read operations; a tailnet identity that is not granted
access is refused.

**Acceptance Scenarios**:

1. **Given** the operator is running, **When** a tailnet client connects to the
   tailnet API address with a valid token, **Then** authentication succeeds and
   normal cluster operations work, with the client's own credentials passed
   through unchanged (no impersonation layer).
2. **Given** a tailnet identity without an explicit grant to the cluster's API
   proxy, **When** it attempts the same connection, **Then** the connection is
   refused by the tailnet policy layer (proven by first showing the granted
   identity works, then removing the grant and showing refusal, then restoring
   it — not by testing against a closed port).
3. **Given** the operator pod restarts, **When** it returns to Running, **Then**
   tailnet API access recovers automatically (accepted single-pod coupling on a
   single-node lab; LAN API access is unaffected at all times).

---

### User Story 3 - In-Cluster Services Exposed to the Tailnet (Priority: P3)

As the cluster owner, I want any selected in-cluster service to be reachable
from the tailnet by adding an annotation to its Service definition in Git, so
that tailnet devices can consume selected lab services without opening LAN
firewall ports or adding ingress infrastructure.

**Why this priority**: This is requirement 1b of the feasibility assessment. It
carries the feature's only genuine security exceptions (proxy pods that
upstream ships privileged), so it is staged after the base install and gated by
admission and negative tests rather than shipped optimistically.

**Independent Test**: Annotate a disposable in-cluster service, sync, and from
a tailnet client reach it by its tailnet DNS name; verify the proxy pod that
was created runs with a hardened security context (minimal capabilities,
runtime-default seccomp, device-slot limited) and that an ungranted tailnet
identity is refused.

**Acceptance Scenarios**:

1. **Given** the proxy path is enabled (second staged commit), **When** a
   Service is annotated for exposure and synced, **Then** a proxy is created in
   the tailscale namespace, admitted under the feature's dedicated
   narrowly-scoped security context, and the service answers on its tailnet DNS
   name from granted tailnet identities.
2. **Given** upstream proxy defaults are privileged-by-default, **When** the
   proxy pod is admitted, **Then** its main container runs with all capabilities
   dropped except the two networking capabilities it needs, runtime-default
   seccomp, and no privilege escalation — and the security-context exception
   that remains (a sub-second privileged init step) is documented with its
   blast radius and a tested path to tighten it.
3. **Given** the security-context exception is bound by role, **When** any other
   service account in the cluster attempts to use it, **Then** admission is
   refused — the grant names exactly one service account in one namespace.
4. **Given** an exposed service is removed from Git and the owning application
   is synced with pruning, **When** the operator reconciles, **Then** the proxy
   workload, its state and its tailnet device are all cleaned up (a device slot
   is only freed when its pod is gone).

---

### User Story 4 - Controlled Egress From Pods to Tailnet Targets (Priority: P4)

As the cluster owner, I want workloads in the lab to reach specific tailnet
targets (initially the NAS, for a future backup feature) through a
Kubernetes-mediated path, so that outbound tailnet access is explicit,
per-target, and deny-by-default rather than transparent cluster-wide routing.

**Why this priority**: Requirement 2 of the feasibility assessment, and the
stated motivation for the whole integration. It is last because it needs the
proxy path from story 3 and the strictest policy testing (both tailnet-side
grant enforcement and cluster-side network isolation), and its consumers (the
backup feature) do not exist yet.

**Independent Test**: Create an egress Service definition in Git pointing at
the NAS tailnet target; from a permitted namespace a workload connects through
the service's cluster DNS name and the NAS port answers; from namespaces
outside the allow-list the connection is refused; the NAS is unreachable via
any path other than the defined service.

**Acceptance Scenarios**:

1. **Given** an egress Service exists for a tailnet target, **When** a workload
   in a permitted namespace dials the service's cluster DNS name, **Then** the
   tailnet target's port answers.
2. **Given** the egress path is per-target by design, **When** the same proxy
   identity is pointed at a different tailnet target it has no grant for,
   **Then** the connection is refused by the tailnet policy layer — proven by
   showing traffic flows with a temporary grant, then is refused without it,
   then is restored (with/without-grant evidence, not a different-identity
   test).
3. **Given** cluster-side isolation, **When** a workload in a namespace outside
   the allow-list attempts to reach the egress proxy pod directly, **Then** the
   connection is refused; and the proxy observes traffic arriving from the
   consumer pod's own address (not a node address) — if it observes the node
   address, isolation is broken and the feature stops for investigation rather
   than widening the allow-list.
4. **Given** the tailnet policy is the primary enforcement layer, **When**
   grants are added, **Then** pre-existing broader policy rules that already
   permit the proxy identity to reach the target have been audited and narrowed
   first — otherwise the narrow grant restricts nothing.

---

### User Story 5 - The Integration Is Fully Reversible (Priority: P5)

As the cluster owner, I want a documented, ordered removal procedure that
leaves no residue in the cluster or the tailnet, so that a failed experiment or
an upstream change can be cleanly undone on a cluster I rebuild often.

**Why this priority**: The feasibility assessment's rollback section shows that
naive removal (deleting the applications) strands tailnet devices and proxy
state; on a single-admin lab, an unrecoverable residue is the worst failure
mode. It is P5 only because it is exercised after the feature works.

**Independent Test**: Execute the ordered removal runbook (usage objects first
while the operator still runs, then the operator, then the tailnet-side
cleanup); afterwards no tailscale custom resources, workloads, secrets,
security-context exceptions or tailnet devices remain, and cluster CPU returns
to the pre-install baseline.

**Acceptance Scenarios**:

1. **Given** the full stack is deployed, **When** the ordered removal runbook
   is executed, **Then** all annotated/egress usage objects are removed first
   with the operator still running so it cleans up its own proxies and devices.
2. **Given** removal is complete, **When** the tailnet admin console and the
   cluster are inspected, **Then** no operator or proxy devices, no custom
   resource definitions, no credential secret and no security-context
   exceptions remain, and a later Git sync does not resurrect the applications.

---

### Edge Cases

- **Missing credential secret at first start**: the operator pod waits in a
  non-running container state (it does not crash-loop) until the vault-backed
  secret reconciles; "pod not Running" alone is not a failure signal for the
  first sync — the secret's existence is checked too.
- **Oversized custom-resource definitions on first apply**: if the chart's
  resource definitions exceed client-side-apply limits, the documented escape
  hatch (server-side apply on that application, with auto-sync explicitly
  restated) is applied — not a silent switch to manual sync.
- **Device-slot exhaustion**: the tun device pool is a fixed count (4
  concurrent proxy pods); a fifth tun-mode proxy stays unschedulable until a
  slot frees. Every new exposed service consumes a slot; capacity is reviewed
  before adding annotated services, including test fixtures.
- **API access coupled to the operator pod** (single-node, in-process proxy):
  an operator crash-loop suspends tailnet API access while LAN access is
  unaffected; accepted for a single-admin lab, revisited if it bites.
- **Proxy sees node-source addresses instead of pod addresses**: cluster-side
  namespace isolation would be void; the feature stops for datapath
  investigation — widening the allow-list to the node network is explicitly
  rejected as an equivalent fix.
- **Pre-existing broad tailnet policy rules**: additive grants restrict nothing
  if an overlapping broad rule exists; the pre-install audit is a gate, not a
  suggestion.
- **Client-certificate authentication cannot traverse the TLS-terminating API
  proxy**: token-based authentication only; documented, not worked around.
- **Fifth-generation upstream change**: the operator is mid-architecture-change
  upstream (CNI-based future); the pattern-owned surface is kept small enough
  to absorb a larger migration at a version bump.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: All tailscale components MUST be declared in Git and reconciled
  by the pattern's Argo CD — a dedicated namespace, the upstream operator
  referenced from its authoritative chart source at an exact pinned version,
  and a pattern-owned chart carrying only configuration, security wiring and
  secret wiring. No upstream chart content may be vendored into this
  repository (specs/007 external-chart contract).
- **FR-002**: The operator MUST run under the default restricted security
  context of the platform with no security-context grant, using the documented
  upstream-incompatibility workaround (a writable configuration directory via
  environment), validated by the pod's admission annotation.
- **FR-003**: Operator authentication credentials MUST be delivered from the
  existing vault-backed external secret store into the cluster, keyed exactly
  as the operator's chart expects, with the corresponding secret-template
  entry (prompt-on-missing) added to the repository. No credential material
  may enter Git.
- **FR-004**: The install MUST be staged as two sequenced commits: (A) operator
  + credential + namespace wiring only, with the proxy hardening path disabled;
  (B) the proxy path (proxy class, security context, tun device provider)
  enabled only after A's pass criteria hold. Pass criteria for A: operator pod
  Running under the default restricted context, credential secret present,
  operator's custom resource definitions installed, operator device registered
  in the tailnet.
- **FR-005**: The Kubernetes API MUST be reachable from the tailnet via the
  operator's in-process proxy in credential-transparent mode (client tokens
  pass through; no impersonation role added), with access gated by a
  tailnet-side grant and enforced for unauthorized identities (negative test
  per story 2).
- **FR-006**: Exposed-service proxies MUST run hardened: all capabilities
  dropped except the two networking capabilities required for tun-mode
  operation, runtime-default seccomp, no privilege escalation, resource
  requests set, and a tun device-slot limit — applied as the default proxy
  class for all proxies.
- **FR-007**: The security-context exception that remains (a sub-second
  privileged init step writing per-network-namespace sysctls) MUST be granted
  via a feature-owned, narrowly-scoped security context constraint bound to
  exactly one service account in the tailscale namespace (the one the operator
  puts on proxy pods), with the pattern creating its own cluster role granting
  `use` of that constraint by name. No other service account in the cluster
  may use it. The tested path to removing the privileged step (non-privileged
  init with the networking capability) MUST be exercised during rollout, and
  the constraint tightened if it succeeds.
- **FR-008**: The tun device provider (a third-party node-level daemon, pinned
  by digest) MUST itself run without the privileged flag, with its own minimal
  feature-owned security context constraint (host device directories, no
  privileged containers) bound only to its own service account; if the narrow
  shape fails on this platform, either privileged-for-that-one-service-account
  or dropping the device provider entirely is an explicit recorded owner
  decision, not a silent fallback.
- **FR-009**: Egress to tailnet targets MUST be Service-mediated and
  per-target: one egress Service definition per target, carrying a per-target
  tailnet tag, with no transparent routing of arbitrary pod traffic to tailnet
  addresses and no in-cluster resolution of tailnet DNS names. Workloads reach
  tailnet targets only by dialing the defined service's cluster DNS name.
- **FR-010**: Egress proxy pods MUST be isolated cluster-side by an ingress
  network policy scoped to the specific proxy (selected by its parent-resource
  labels), allowing only consumer namespaces and the target port; and
  tailnet-side by per-target grants, with a pre-install audit that narrows any
  pre-existing broader policy rule that already covers the target.
- **FR-011**: Policy enforcement MUST be demonstrated by negative tests, each
  of which counts only when (a) the same identity and path were proven working
  first, and (b) cluster-side filtering (network policy, DNS, closed port) is
  ruled out as the cause — per the feasibility assessment's negative-test rule.
- **FR-012**: The steady-state resource footprint MUST fit the single-node
  budget: pinned modest requests for the operator and proxies, no optional
  telemetry enabled, and a measured idle CPU delta within the feature-010
  idle-CPU target (sustained delta ≤ ~200m on the 8-CPU node).
- **FR-013**: The ordered removal procedure MUST be documented in Git (usage
  objects removed first with the operator running and the owning applications
  synced with pruning; then tailnet-side device cleanup; then pattern entry
  removal with an explicit pruned sync) and drilled once, with zero residue in
  cluster and tailnet as its pass condition.
- **FR-014**: Tailnet-side prerequisites (tag ownership, tagged OAuth client
  with device/auth-key write scopes, MagicDNS and HTTPS certificates, grants,
  credential seeding at the agreed vault path, policy-overlap audit, and
  identification of a second tailnet client for negative tests) are external
  prerequisites owned by the tailnet administrator and MUST be captured as a
  documented checklist in the repository, completed before the first staged
  commit is merged.
- **FR-015**: A static validation test MUST be added in the repository's
  existing test style, asserting at minimum: the exact chart pin and digest
  recording, no vendored upstream chart content, the security-context
  constraint's subject set is exactly the single proxy service account, and
  the staged flags' expected values per commit.

### Key Entities

- **Tailnet identity (tag)**: a pre-authorized, non-user identity held by the
  OAuth client and attached to proxy devices; the unit the tailnet policy
  layer grants or denies. One tag per exposed purpose (operator, generic
  exposure, per-egress-target).
- **Exposed-service proxy**: an operator-created workload that joins the
  tailnet and forwards traffic between a tailnet address and an in-cluster
  Service; consumes one tun device slot; named after its parent Service's
  namespace and name.
- **Egress Service**: a Git-declared ExternalName Service annotated with a
  tailnet target FQDN and a per-target tag; the only supported path from pods
  to a tailnet target.
- **Operator credential**: an OAuth client ID/secret pair, stored in the
  vault-backed secret store and delivered into the operator namespace; never
  in Git.
- **Tun device slot**: one of a fixed count of concurrent tun-mode proxy
  placements provided by the node-level device provider; a capacity budget,
  not a per-service allowance.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: From a tailnet-only client, the cluster owner can authenticate
  to the cluster API via its tailnet address and complete routine
  administration within seconds of connecting — the same operations, at LAN-
  comparable speed, with no additional credentials.
- **SC-002**: From a tailnet client, a selected in-cluster service answers on
  its tailnet DNS name; a tailnet identity without a grant to it is refused
  (with/without-grant evidence), and a workload in a non-allowed namespace
  cannot reach an egress proxy.
- **SC-003**: Cluster egress reaches exactly the granted tailnet target port
  and nothing else: same-identity different-target connections are refused
  under the negative-test rule, and no path exists to tailnet addresses or
  names other than via the defined Services.
- **SC-004**: Steady-state cost fits the lab budget: total added idle CPU
  ≤ ~200m sustained over a one-hour soak (under 2.5% of the node), keeping the
  node within the feature-010 idle target, with the added control-plane churn
  (cluster-wide service watching) not regressing the node's idle profile.
- **SC-005**: Rebuild and removal both hold: a from-scratch Git re-application
  reproduces the join with no manual cluster-side steps, and the drilled
  removal leaves zero tailscale devices, custom resources, workloads, secrets
  and security-context exceptions in cluster or tailnet, with CPU back at the
  pre-install baseline.
- **SC-006**: Standing privilege is bounded and evidenced: the operator runs
  under the default restricted context; the proxy security-context exception
  is usable by exactly one service account (verified by admission refusal for
  another); the remaining privileged init step, its sub-second lifetime and
  the tested tighter alternative are recorded, with the tighter shape adopted
  when the gate proves it.

## Assumptions

- Tailnet-side prerequisites (FR-014 checklist) are completed by the cluster
  owner, who is also the tailnet administrator, before the first staged commit
  is merged; the operator cannot authenticate without them.
- The in-process API-server proxy (credential-transparent, no impersonation)
  is the chosen topology for API access; a separate decoupled proxy pod is a
  documented future option if operator-restart coupling becomes a problem.
- Service-mediated egress (workloads dial a Service DNS name; no raw tailnet
  addressing or in-cluster tailnet DNS) is accepted as the interpretation of
  the egress requirement — feasibility doc open question 6, resolved in favor
  of this design.
- Rung-1 privilege ladder is the starting shape (device provider + hardened
  main container + sub-second privileged init step), with rung 2 (non-
  privileged init) adopted if the gate proves it works on this platform's
  SELinux; dropping the device provider entirely is the documented fallback,
  requiring an explicit owner decision.
- The tailnet plan tier does not include device posture; tags and grants are
  the enforcement ceiling, which is acceptable for a single-admin lab.
- A second tailnet client exists (or the owner's laptop plays both roles
  sequentially) to run the required same-identity negative tests.
- Cluster-side pod-to-tailnet-target traffic arrives with pod source addresses
  (no hairpin source-NAT); if the platform violates this, isolation testing
  stops rather than widening policies.
- The NAS backup consumer feature is future work; only the egress Service
  pattern and its enforcement are in scope here, not the backup workload.
