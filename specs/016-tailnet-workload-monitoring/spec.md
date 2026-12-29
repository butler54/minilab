# Feature Specification: Selective workload and tailnet monitoring

**Feature Branch**: `016-tailnet-workload-monitoring`

**Created**: 2026-12-29

**Status**: Implemented (closed 2026-12-29 — remote tailnet targets + selective opt-in live, all gates green; post-implementation audit remediated same-day)

**Input**: User description: "Design a monitoring using prometheus and either grafana or preferably Perses that allows monitoring of user workloads in openshift. We want to extend this to allow it to monitor workloads over the tailscale network specifically from NAS, home assistant and donnager linux (the last occurring when it is up)"

## Clarifications

### Session 2026-12-29

- Q: What is the monitoring contract for donnager-linux (currently no metrics listener on 9100; SSH up when the host is)? → A: **Skip donnager for now** — it is excluded from this feature; the design must make adding a future target a values-only change.
- Q: What does "monitoring of user workloads in OpenShift" mean concretely? → A: **Examine the best selective opt-in mechanism** — it must be easily selectable per workload; blanket monitoring of everything is explicitly unwanted.
- Q: Should remote-target outages alert (the stack routes to PagerDuty)? → A: **Alerting is future work** — out of scope for this feature entirely.
- Q (2026-12-29, plan-phase): What is the process for prior observability assumptions? → A: **Explicitly challenge them before converging on a design.** The monitoring design inherited from earlier features (static-IP external targets, the ServiceMonitor-only model, single-consumer-namespace egress policy, implicit dashboard target discovery, always-up external components) must be enumerated, challenged against live evidence, and each verdict recorded — before the design is settled.

## Scope Boundary

**In scope**: selective, per-workload metrics collection for in-cluster user workloads through the existing cluster monitoring stack (Prometheus + Perses); metrics collection from two remote components over the tailscale network (NAS via its node metrics exporter, Home Assistant via its native Prometheus endpoint); Perses dashboard presentation; the network-permission changes the scrape path requires; tests and runbook documentation.

**Out of scope**: donnager-linux (deferred by owner decision); alerting/alert-routing of any kind (future work); Grafana (Perses is preferred and already deployed); any new monitoring stack, operator, or agent; changes to the remote components beyond what is already running on them.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Remote tailnet components on the dashboard (Priority: P1)

As the lab operator, I want the health and resource metrics of the NAS and Home Assistant visible on the existing external-components dashboard, collected through the tailscale egress path, so that I can see how the home infrastructure is doing from the same single access point I already use for cluster monitoring.

**Why this priority**: These are the only two remote targets in scope, and the tailnet egress path to both is already proven; this is the headline capability of the feature.

**Independent Test**: After the change syncs, the external-components dashboard shows both targets as up, with the NAS exposing host resource panels (CPU, memory, disk, filesystem) and Home Assistant exposing its process and integration metrics, within five minutes.

**Acceptance Scenarios**:

1. **Given** the NAS and Home Assistant are running, **When** the monitoring configuration syncs, **Then** both targets appear as up on the dashboard with live metric panels within 5 minutes.
2. **Given** a remote component is restarted (e.g. a Home Assistant update), **When** it goes unreachable, **Then** the dashboard shows that target as down, its panels go empty rather than erroring, and every other target and dashboard keeps working.
3. **Given** the scrape path, **When** collection runs, **Then** traffic reaches the remote components only through the tailscale egress services — never via raw tailnet addresses — and is permitted by an explicit, minimal network rule in Git.
4. **Given** Home Assistant's metrics endpoint is unauthenticated, **When** the design is reviewed, **Then** the reachable blast radius is documented (network policy + tailnet access grants bound the endpoint) and accepted as a recorded security posture.

---

### User Story 2 - Opt in a user workload, selectively (Priority: P1)

As a developer, I want to choose exactly which of my in-cluster workloads get monitored — by making one small declarative change per workload — so that monitoring is a deliberate selection, never an automatic blanket, and I am never surprised by what is being collected.

**Why this priority**: The owner explicitly does not want monitoring for everything; the selection mechanism is the core design constraint of the in-cluster half of this feature.

**Independent Test**: A workload that opts in via the documented one-change contract appears on the application dashboard within two scrape intervals; a workload that does not opt in remains completely unmonitored; removing the opt-in removes its metrics.

**Acceptance Scenarios**:

1. **Given** an unmonitored workload exposing a metrics endpoint, **When** the one-change opt-in is applied and synced, **Then** the workload's metrics appear on the application dashboard within two scrape intervals.
2. **Given** any workload that has not opted in, **When** the stack reconciles, **Then** no metrics are collected from it and nothing about it appears on dashboards.
3. **Given** an opted-in workload, **When** the opt-in is removed, **Then** collection stops and its panels disappear on the next dashboard refresh.
4. **Given** the design, **When** documented, **Then** the opt-in contract states exactly one mechanism (examined against the alternatives) and the runbook shows the minimal change for both opting in and opting out.

---

### User Story 3 - GitOps-owned, failure-isolated, resource-bounded (Priority: P2)

As the lab operator, I want all of this monitoring declared in Git on the existing observability configuration surface with per-target isolation and a bounded resource footprint, so that a rebuild reproduces it, one bad target cannot degrade the rest, and the single-node budget is respected.

**Why this priority**: House constitution (GitOps-first) plus the fragility of remote targets — isolation and budget discipline are what make the feature safe to leave running unattended.

**Independent Test**: Reapply from Git after the documented prerequisites and see both remote targets and the opted-in workload monitored again; take one target down and verify nothing else degrades; confirm the stack's resource envelope is unchanged apart from negligible scrape traffic (~4 KB/s aggregate at the 60s dial).

**Acceptance Scenarios**:

1. **Given** the Git state, **When** the pattern is re-applied, **Then** the same monitoring is reproduced with no manual cluster steps.
2. **Given** one remote target is unreachable, **When** scrapes fail, **Then** only that target's series stop; the other target's collection, all dashboards, and cluster monitoring are unaffected.
3. **Given** the single-node CPU/memory budget, **When** the feature runs, **Then** no new long-running workload is added and the monitoring stack's resource requests are unchanged.
4. **Given** the configuration surface, **When** a future remote target (e.g. donnager-linux) needs adding, **Then** it is a values-file change only — no template or chart surgery.

---

### Edge Cases

- **Remote target down or rebooting** (expected for Home Assistant updates): target reads as down; panels empty; no cascading failures; recovery is automatic within one or two scrape intervals.
- **Tailscale egress proxy pod restarts**: brief scrape gap for that target only; the proxy's forwarding rules reinstall and scraping resumes.
- **Scrape traffic from an unauthorized namespace**: the egress network policy must deny it (negative test) — only the explicitly allow-listed monitoring namespace may reach the proxy.
- **Home Assistant endpoint returns an error or non-metrics body**: target marked down; no partial/corrupt data on dashboards.
- **Opt-in label present but no metrics endpoint exists**: the workload simply produces no series; the contract must not require the monitoring stack to guess.
- **Opt-in drift**: a workload labeled for selection but whose ServiceMonitor shape is wrong must surface as an absent panel, not a broken dashboard.
- **Two workloads claiming the same selection identity**: the contract must make selection unambiguous per workload.
- **Future target addition**: must not require touching anything but values.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST provide all new monitoring through the existing cluster monitoring stack (its Prometheus and the deployed Perses); it MUST NOT deploy Grafana, a second monitoring stack, or any new operator or agent.
- **FR-002**: The system MUST collect metrics from the NAS node-metrics exporter and from the Home Assistant native Prometheus endpoint, over HTTPS for Home Assistant, using the existing tailscale egress services as the only path to those components.
- **FR-003**: The system MUST express each remote target as an isolated scrape configuration so that one target's failure has no effect on any other target or on in-cluster collection.
- **FR-004**: The network policy guarding each remote target's egress proxy MUST allow scrape traffic from exactly one named namespace (the monitoring stack's) in addition to the existing consumer namespace, and MUST deny all others; the change MUST be declared in Git.
- **FR-005**: The system MUST present remote-target health and metrics on the existing external-components dashboard: per-target availability plus resource panels for the NAS and process/integration panels for Home Assistant. (Amended at closeout, audit F3: Home Assistant's integration/entity series were evaluated and deferred — high cardinality, sensor noise; availability + process panels deliver the monitoring need. Integration panels are future dashboard work if wanted.)
- **FR-006**: The system MUST support selective per-workload monitoring in-cluster through exactly one documented opt-in mechanism; collection MUST require an explicit per-workload declaration and MUST NOT occur for any workload that has not opted in.
- **FR-007**: Opting a workload in or out MUST each be achievable with a single minimal, declarative change, and opted-in workloads MUST appear on the application dashboard.
- **FR-008**: The opt-in mechanism MUST be selected after examining the alternatives (label-based selection, explicit values-listing, annotation-based selection) with the trade-off recorded in the plan; the chosen mechanism MUST be asserted by the static tests.
- **FR-009**: All collection configuration MUST live on the existing observability values surface and be reconciled by the platform's standard sync path; the static validation suite MUST assert the new configuration contract. (Amended at closeout, audit F2: the egress network policy change lives on the tailscale-config surface per FR-004 — observability owns collection, tailscale-config owns the egress policy.)
- **FR-010**: Remote target definitions MUST be data-driven (values entries), such that adding a future target — including the deferred donnager-linux — requires no chart or template changes.
- **FR-011**: The feature MUST NOT change alerting or alert routing in any way.
- **FR-012**: The feature MUST NOT increase the monitoring stack's resource requests or add standing workloads beyond the existing stack components; scrape cadence MUST follow the existing observability dial.
- **FR-013**: donnager-linux MUST NOT be scraped by this feature; its future addition MUST be possible via FR-010's mechanism alone.
- **FR-014**: The security posture of the unauthenticated Home Assistant endpoint MUST be documented in the runbook, including the bounding controls (network policy namespace allow-list and tailnet access grants).
- **FR-015**: The design MUST explicitly challenge every inherited observability assumption (from earlier features) before converging: each assumption, its origin, the challenge, and the verdict MUST be recorded in the plan's research artifact; a design may only be adopted after the affected assumptions are either upheld with evidence or superseded with rationale.

### Key Entities

- **Remote target**: a component outside the cluster exposing metrics over the tailnet (NAS, Home Assistant); defined declaratively per target with a name, egress path, scheme, port, and metrics path.
- **Egress service**: the existing named in-cluster service that fronts a remote target through its tailscale proxy; the only permitted scrape path.
- **Scrape profile**: the per-target collection definition (endpoint, cadence, labels) owned by the monitoring stack.
- **Opt-in contract**: the single documented mechanism by which an in-cluster workload is selected for monitoring.
- **Availability panel**: the dashboard element distinguishing "target up" from "target down" for each remote target.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Within 5 minutes of the enabling change syncing, both remote targets show as up on the external-components dashboard with populated panels.
- **SC-002**: With a remote target deliberately unreachable (e.g. during a Home Assistant restart), its panels show down/empty while every other target, dashboard, and cluster monitoring function remains unaffected, verified live.
- **SC-003**: A workload opts in with one change and its metrics appear on the application dashboard within two scrape intervals; a non-opted-in workload produces no collected metrics (verified by absence).
- **SC-004**: Opting out reverses SC-003 within two scrape intervals.
- **SC-005**: Scrape traffic from any namespace other than the one allow-listed in Git is denied by the egress network policy (negative test).
- **SC-006**: The static validation suite passes with the new contract asserted, and the whole configuration reconciles from Git with no manual cluster steps.
- **SC-007**: Adding a hypothetical third remote target requires only a values-file entry (dry-run verified), and no new standing workload or resource request exists after the feature is live.

## Dependencies

- Existing cluster monitoring stack: MonitoringStack `minilab` (Prometheus + Alertmanager) and the deployed Perses with its dashboards, including the external-components dashboard.
- Tailscale egress path and per-target proxies (feature 015) with their ExternalName services in the consumer namespace.
- The observability values surface and its static validation suite.
- On the remote components (already present, no changes required by this feature): the NAS node-metrics exporter on its existing port, and the Home Assistant Prometheus integration endpoint (verified reachable and serving metrics without authentication).

## Assumptions

- Perses is the dashboard layer (owner preference; already deployed) — Grafana is not introduced.
- The NAS node-metrics exporter and the Home Assistant Prometheus integration remain enabled and reachable as verified on 2026-12-29; neither requires modification.
- Home Assistant's unauthenticated metrics endpoint is accepted as a recorded security posture for now, bounded by the egress network policy and tailnet access grants; tightening it is future work if desired.
- donnager-linux is deferred per owner decision; the design must not preclude adding it later via values only.
- Alerting design (including which remote-target outages should page) is future work, explicitly out of scope.
- Scrape cadence rides the existing observability interval dial (60s); no per-target cadence overrides are introduced unless the plan finds them necessary.
- Remote-target metrics retention follows the stack's existing retention setting.
- (Recorded at closeout, audit E1): the inherited selectorless `ExternalTargetDown` rule (`up == 0`, `for: 5m`, critical → PagerDuty) now covers the tailnet targets — routine reboots under ~5 minutes stay quiet, longer outages page. Accepted as the deliberate posture; scoping belongs to the future alerting-design feature. See `charts/observability-config/README.md` → "Tailnet remote targets — security posture".
