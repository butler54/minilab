# Feature Specification: UniFi router network telemetry into Prometheus

**Feature Branch**: `018-unifi-router-telemetry`

**Created**: 2026-12-30

**Status**: Draft

**Input**: User description: "There are two unifi routers - one at 192.168.4.1 also known as 'tokyo-brunch' reachable directly from the minilab. The other at 192.168.1.1 also known as 'somers' reachable over tailscale. Create a mechanism for retrieving network telemetry (and integrating into prometheus) from those endpoints. This will likely require api integration and a 3rd party poller or simialr"

## Clarifications

### Session 2026-12-30

- Q: How does the cluster reach somers (192.168.1.1) over tailscale — no tailnet device named "somers" exists and no subnet routes were visible from the operator's client? → A: **192.168.1.0/24 is already a subnet route** on the tailnet (owner-confirmed); the tailnet **network ACL may need a new grant** to permit the cluster's access to it — recorded as an operator-side prerequisite in the same class as the existing per-target grants.
- Q: Which poller mechanism? → A: **A single unpoller (UniFi Poller v2) instance** in-cluster polling BOTH controllers (multi-controller configuration), Prometheus-only output, scraped by the existing monitoring stack.
- Q: How does the poller authenticate to each router's controller API? → A: **Local API keys** per router (UniFi OS console-local API keys), seeded through the validated-patterns values-secrets/vault flow.

## Scope Boundary

**In scope**: an in-cluster third-party poller that authenticates to both UniFi controllers via their APIs and exports network telemetry to the existing monitoring stack's Prometheus; per-controller credentials loaded from the pattern's secret store; the somers access path over the tailscale egress machinery (subnet-route targeting, its network permissions, and the tailnet ACL prerequisite); dashboard visibility of router health; static validation of the configuration; the routers themselves are polled, never modified.

**Out of scope**: changes on the routers beyond creating local API keys (firmware, configuration, SNMP); alerting design for router telemetry (the established deferred work — inherited rules' behavior is recorded, not redesigned); a second database (InfluxDB/Loki output stays disabled); new monitoring stacks or Grafana (Perses is the dashboard layer);UniFi Protect/door/access telemetry (network telemetry only); client-device-level DPI exports beyond the poller's defaults unless free.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Both routers' telemetry in Prometheus (Priority: P1)

As the lab operator, I want network telemetry from both UniFi routers — tokyo-brunch over the direct LAN path and somers over the tailscale subnet route — collected by a single poller and stored in the existing Prometheus, so that router health is observable in the same place as the rest of the lab.

**Why this priority**: This is the entire point of the feature; every other story depends on it.

**Independent Test**: After the change syncs (and the documented prerequisites exist), the stack Prometheus carries telemetry series for BOTH routers within minutes, distinguishable per router.

**Acceptance Scenarios**:

1. **Given** the poller is configured with both controllers, **When** it syncs, **Then** series from both routers appear in the stack Prometheus, each labeled by its controller.
2. **Given** tokyo-brunch's direct LAN reachability (live-verified from the cluster), **When** the poller polls it, **Then** collection works with no network-permission changes beyond the poller's own namespace egress.
3. **Given** one router is unreachable (reboot/firmware/site down), **When** collection runs, **Then** only that router's series stop; the other router's collection and all other monitoring are unaffected, and the failed router's state is visible as a down/partial state, never a silent gap.
4. **Given** the poller itself is down, **When** Prometheus scrapes it, **Then** the poller's down state is visible and no other monitoring is affected.

---

### User Story 2 - Somers reached securely over the tailnet (Priority: P1)

As the lab operator, I want the somers subnet (192.168.1.0/24) reached through the tailscale egress machinery with explicit, minimal network permissions, so that router telemetry crosses the tailnet only through a reviewed, declarative path — never through an ad-hoc route.

**Why this priority**: Somers is the only piece requiring new network plumbing; the security boundary must be explicit, and the tailnet ACL grant is a blocking external prerequisite.

**Independent Test**: From the poller's namespace (and only from explicitly allow-listed namespaces), the somers router's API endpoint answers through the egress path; from unauthorized namespaces it does not.

**Acceptance Scenarios**:

1. **Given** the existing subnet route for 192.168.1.0/24, **When** the egress path is declared in Git, **Then** the poller reaches the somers controller through it and collection succeeds.
2. **Given** the tailnet ACL does not yet grant the cluster access to the subnet, **When** the operator adds the grant (documented prerequisite), **Then** collection succeeds; before the grant, the failure is visible and bounded (denied connection, no fallback to other paths).
3. **Given** any namespace not explicitly allow-listed in Git, **When** it attempts the somers path, **Then** it is denied (negative test).
4. **Given** the egress path consumes cluster-side resources (a proxy/tun slot where applicable), **When** designed, **Then** the consumption is counted against the documented pool and recorded.

---

### User Story 3 - GitOps-owned, secret-safe, resource-bounded (Priority: P2)

As the lab operator, I want the whole mechanism declared in Git — poller, credentials wiring, egress path, dashboard — with no secret material committed and a bounded resource footprint, so that a rebuild reproduces it and the single-node budget is respected.

**Why this priority**: House constitution plus the SNO's tight budget; this is what makes the feature safe to leave running.

**Independent Test**: Rebuild from Git after the documented prerequisites (API keys in vault, tailnet ACL grant) and see identical telemetry collection; scan Git for secret material and find none; observe the node budget unchanged apart from the poller's small pinned footprint.

**Acceptance Scenarios**:

1. **Given** the Git state, **When** the pattern is re-applied, **Then** the same collection is reproduced with no manual cluster steps.
2. **Given** the two controller API keys, **When** wired, **Then** each is delivered from the pattern's secret store per router, never in Git, and rotation is a vault change with no manifest edit.
3. **Given** the single-node budget, **When** the poller runs, **Then** its resource requests are pinned and the node budget growth is negligible.
4. **Given** router telemetry, **When** viewed, **Then** a dashboard shows per-router health (uptime, WAN health, client counts, device status) in the existing dashboard surface, behind cluster OAuth.

---

### Edge Cases

- **Router reboot/firmware update** (expected for UniFi OS): the affected router's series gap; recovery is automatic within a few poll cycles; no cascade.
- **API key revoked or expired**: the affected controller's collection fails visibly (poller logs expose auth failure per controller); the other router is unaffected; rotation is a vault change.
- **Subnet route withdrawn** (somers site down or route disabled): somers collection fails as a visible network error; tokyo-brunch unaffected.
- **Tailnet ACL grant missing or too narrow**: connection denied (visible), no silent fallback to any alternate path.
- **Poller image unpinned/floating**: prohibited — the image must be pinned (digest or exact tag) from a trusted registry.
- **One controller returns partial data** (API endpoint changes with firmware): poller isolates per-controller failures; the other router's telemetry and the poller's own liveness remain healthy.
- **Scrape-side failure** (Prometheus can't reach the poller): the poller's up state drops in the stack; other targets unaffected.
- **Poller polls both controllers but one URL is wrong**: per-controller isolation means one router's absence is diagnosable from the poller's own telemetry/logs.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST run exactly one third-party poller instance (unpoller) in-cluster that polls BOTH UniFi controllers via their APIs using a multi-controller configuration.
- **FR-002**: The tokyo-brunch controller (192.168.4.1) MUST be polled over the direct LAN path from the cluster (live-verified reachable), with no network-permission change beyond the poller's namespace egress.
- **FR-003**: The somers controller (192.168.1.1) MUST be polled through the tailscale egress machinery over the existing 192.168.1.0/24 subnet route; the cluster-side path MUST be declared in Git and its network permissions explicit and minimal.
- **FR-004**: The tailnet ACL grant permitting the cluster to reach the somers subnet MUST be documented as an operator prerequisite (same class as the existing per-target grants), with the failure mode before the grant being a visible denial.
- **FR-005**: Each controller's credentials (local API keys) MUST be loaded through the validated-patterns values-secrets flow — one vault record per router, referenced by the pattern's secret machinery, never committed to Git; rotation MUST require no manifest change.
- **FR-006**: The poller MUST export telemetry in Prometheus format on its standard metrics port with database outputs other than Prometheus disabled, and MUST be scraped by the existing monitoring stack's Prometheus through the established opt-in label contract.
- **FR-007**: Telemetry MUST be distinguishable per router (per-controller labeling), and per-controller failures MUST be isolated — one router's outage MUST NOT affect the other router's collection or any other monitoring.
- **FR-008**: Router health MUST be visible on the existing dashboard surface (per-router availability plus the poller's standard health panels), behind cluster OAuth.
- **FR-009**: All configuration MUST be declarative in Git on the pattern's values surfaces and asserted by the static validation suite (poller config shape, secret mapping, egress-path declaration, scrape labels).
- **FR-010**: The poller image MUST be pinned (digest or exact tag) from a trusted registry.
- **FR-011**: The feature MUST NOT modify the routers beyond creating local API keys, and MUST NOT change alerting (the inherited rules' coverage of the new series is recorded as an observation, not redesigned).
- **FR-012**: The feature MUST NOT add monitoring components beyond the single poller workload; the poller's resource requests MUST be pinned and its footprint negligible on the single-node budget.
- **FR-013**: The unpoller's local-API-key support MUST be verified at plan time against the deployed poller version; if unsupported, the fallback (local user/pass credentials, same vault flow) MUST be designed in and the decision recorded.

### Key Entities

- **RouterTarget**: a UniFi router to poll — name (tokyo-brunch | somers), controller address, access path (direct-LAN | tailscale-subnet-route), credential reference.
- **ControllerCredential**: per-router local API key held in the pattern's secret store; lifecycle: operator seeds → poller consumes → rotation is a vault change.
- **PollerInstance**: the single unpoller workload; config includes both RouterTargets, the metrics port, and Prometheus-only output.
- **EgressPath**: the somers network path — subnet-route targeting through the tailscale operator's proxy machinery plus its network permissions (namespace allow-list, tailnet ACL grant).
- **RouterPanel**: per-router dashboard panels (availability, uptime, WAN health, client counts).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Within 10 minutes of the enabling change syncing (with prerequisites in place), telemetry series from BOTH routers are queryable in the stack Prometheus, each labeled per router.
- **SC-002**: With one router deliberately unreachable (e.g. a somers-site outage window or a tokyo-brunch reboot), its series stop while the other router's series and all other monitoring continue unaffected — verified live.
- **SC-003**: From any namespace not explicitly allow-listed in Git, the somers path is denied (negative test); from the poller's namespace it answers.
- **SC-004**: No API key or credential exists in Git; the values-secrets template declares both per-router records; rotation is demonstrated (or dry-run verified) as a vault-only change.
- **SC-005**: The dashboard shows both routers with populated health panels behind cluster OAuth.
- **SC-006**: The static validation suite passes with the new contract asserted, and the whole configuration reconciles from Git with no manual cluster steps.
- **SC-007**: The poller runs with pinned requests within a negligible budget (target: ≤100m CPU / ≤128Mi requests), and the node budget is otherwise unchanged.

## Dependencies

- The existing monitoring stack (Prometheus, Perses) and its opt-in scrape contract (feature 016).
- The tailscale operator egress machinery and its per-target permission model (feature 015), extended for subnet-route targeting at plan time.
- The validated-patterns values-secrets flow and the pattern's vault/external-secrets machinery.
- The existing 192.168.1.0/24 tailnet subnet route (owner-confirmed) and a tailnet ACL grant for the cluster's access to it (operator prerequisite).
- Local API keys created on each UniFi OS console (operator prerequisite).

## Assumptions

- Both routers run UniFi OS with the controller API at their HTTPS endpoints (tokyo-brunch verified live: API answers 401 unauthenticated at https://192.168.4.1; somers assumed same at https://192.168.1.1 via the subnet route).
- unpoller (UniFi Poller v2) is the poller — Go container, multi-controller env config, Prometheus output on port 9130, InfluxDB output disable-able, `unpoller_` metric namespace (verified from upstream docs 2026-12-30).
- Local API keys are supported by the consoles (UniFi OS 4.x capability) and by the deployed unpoller version — FR-013 gates this with a local user/pass fallback.
- The somers egress path consumes the tailscale operator's proxy machinery; whether it consumes a tun slot from the existing pool (3/6 used) is resolved at plan time and recorded against the pool budget.
- Perses is the dashboard layer (already deployed, feature 016 re-enabled the console plugin).
- Alerting for router telemetry remains the deferred alerting-design work; any inherited-rule coverage of the new series is recorded as an observation only.
- Poll cadence rides the existing scrape interval dial unless the plan finds a reason to diverge.
