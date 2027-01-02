# Feature Specification: Tailscale tailnet telemetry into Prometheus

**Feature Branch**: `019-tailscale-exporter`

**Created**: 2027-01-02

**Status**: Draft

**Input**: User description: "- https://github.com/adinhodovic/tailscale-exporter is an exporter for tailscale network data. Build a local deployment for this project as a pod/service in kubernetes. - Ensure that we control the build process by rebuiling a container image in butler54/containers to use rather than an unkonw base. - Use the exisiting helm chart as appropriate. - Do not include client side metrics which require machine-by-machine scraping."

## Clarifications

### Session 2027-01-02

- Q: Should this feature include dashboard panels for the tailnet metrics, or deployment and metrics collection only? → A: Metrics collection only; dashboards recorded as follow-up work.

## Scope Boundary

**In scope**: an in-cluster exporter that collects tailnet-level metrics from the Tailscale API (device inventory, users, DNS configuration, auth keys, services, tailnet settings, API health) and exposes them to the existing monitoring stack's Prometheus; a self-controlled container image rebuilt from pinned upstream source in the butler54/containers project (its established build-and-publish pipeline) instead of the upstream image with an unknown base; deployment via the upstream Helm chart adapted to the pattern's conventions; exporter credentials loaded from the pattern's secret store; static validation of the configuration.

**Out of scope**: client-side "machine" metrics that require scraping each tailnet device individually (explicitly excluded by the input; no per-device scrape configs, no machine dashboards/alerts, no `tailscale_machine` relabeling); Headscale support (the tailnet is official Tailscale cloud); dashboards and alerting design for tailnet metrics (the upstream mixin ships Grafana dashboards; the pattern's dashboard layer is Perses — conversion is recorded as follow-up work, not done here); any change to the tailnet beyond creating a read-only OAuth client in the admin console; modification of the existing tailscale operator, its credential, or its egress machinery.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Tailnet-level telemetry in Prometheus (Priority: P1)

As the operator, tailnet-level metrics (devices, users, DNS, keys, services, API health) are collected by a single in-cluster exporter and scraped by the existing monitoring stack's Prometheus. No device on the tailnet is scraped individually — the metrics come from the tailnet's management API, so a device that is offline does not create a monitoring hole in the collection path itself.

**Why this priority**: This is the entire point of the feature; the other stories harden or supply it.

**Independent Test**: After the change syncs (and the documented prerequisite — a read-only OAuth client — exists), the stack Prometheus carries the exporter's tailnet-level series within minutes, and no series exists that would require per-machine scraping.

**Acceptance Scenarios**:

1. **Given** the exporter deployment is running with valid credentials, **When** Prometheus scrapes it, **Then** the exporter target is up and tailnet-level series (device, user, DNS, key, service, API-health families) are present.
2. **Given** the exporter is running, **When** the metric set is inspected, **Then** it contains only tailnet-level (API-derived) series — zero machine-scoped series, and no per-device scrape target exists anywhere in the stack.
3. **Given** a device on the tailnet goes offline, **When** the exporter is scraped, **Then** collection continues (the API still answers) and the device's state is reflected in inventory series, not in a missing scrape.

---

### User Story 2 - Self-built, pinned image under our control (Priority: P1)

As the operator, the container image the exporter runs is one we build ourselves from pinned upstream source through the butler54/containers project's standard build pipeline, published to our own registry — never an upstream image with an unknown/uncontrolled base.

**Why this priority**: Explicit input requirement; supply-chain control is a house principle (constitution: trusted, version-pinned sources).

**Independent Test**: The running pod's image resolves to our registry namespace and a pinned immutable (digest-anchored) reference, and the Git history of butler54/containers shows the pinned source and build definition for it.

**Acceptance Scenarios**:

1. **Given** a pinned upstream release, **When** the image is built in butler54/containers, **Then** it is published to the project's registry under our namespace, built on a known/controlled base, and runs as non-root.
2. **Given** the image is published, **When** the pattern references it, **Then** the reference is immutable (digest-pinned) and no reference to the upstream registry/base exists in the pattern.
3. **Given** a later upstream release, **When** we choose to adopt it, **Then** adoption means re-pinning the source reference and rebuilding — a deliberate act, not an automatic drift.

---

### User Story 3 - GitOps-owned, secret-safe, resource-bounded (Priority: P2)

As the operator, the exporter is declared in Git and reconciled like every other workload; its OAuth credentials live only in the pattern's secret store; and it fits the single-node cluster budget.

**Why this priority**: House constitution plus the SNO's tight budget; this is what makes the feature safe to leave running.

**Independent Test**: Rebuild from Git after the documented prerequisites (OAuth client seeded in the secret store) and see identical collection; scan Git for secret material and find none; observe the node budget unchanged apart from the exporter's small pinned footprint.

**Acceptance Scenarios**:

1. **Given** the pattern is the only change surface, **When** the exporter's deployment is inspected, **Then** the upstream chart's shape is used, adapted through values only (image, credentials, monitoring wiring, security posture) — no fork of upstream application logic.
2. **Given** the exporter needs API credentials, **When** they are delivered, **Then** they arrive via the established secret-store flow (values-secret template → vault → cluster secret), and a missing record fails the deployment loudly rather than running unauthenticated.
3. **Given** the exporter runs, **When** the node budget is checked, **Then** its resource requests are pinned (≤100m CPU / ≤128Mi memory) and no alerting configuration changes (established deferred-work posture).

---

### Edge Cases

- **Tailscale API unreachable** (outage or egress failure): the exporter keeps serving its endpoint with an API-health metric reflecting the failure; the scrape itself stays up so the failure is visible as data, not as a hole.
- **Expired or revoked OAuth credential**: the exporter reports authentication failure through its health metrics; the deployment keeps running (restart does not help) and the failure is observable in metrics.
- **Exporter absent/not yet deployed**: the monitoring stack's dashboards and alert rules behave exactly as before (the feature adds a new target; nothing pre-existing depends on it).
- **Upstream chart expects its own monitoring wiring**: the pattern's stack uses a different monitoring API flavor than the upstream chart's default — the chart's monitoring block must be adapted or disabled to avoid a silently un-scraped exporter (live-learned from feature 018).
- **Upstream release cadence**: the upstream project releases frequently; the pinned source reference means updates are deliberate, and staleness is a recorded operator follow-up, not silent drift.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST run exactly one exporter instance (pod + cluster-internal service) in a dedicated namespace labeled into the existing monitoring stack, deployed and reconciled through the pattern's GitOps flow.
- **FR-002**: The exporter's metrics endpoint MUST be scraped by the existing stack's Prometheus through the established opt-in label contract, using the monitoring API flavor that stack actually watches.
- **FR-003**: The container image MUST be built from a pinned upstream source reference in the butler54/containers project's established build pipeline, published to that project's registry namespace, and referenced by the pattern as an immutable (digest-pinned) reference.
- **FR-004**: The deployment MUST reuse the upstream Helm chart's shape, adapted to pattern conventions through values/templates only; the application logic MUST NOT be forked.
- **FR-005**: Credentials MUST be delivered through the established secret-store flow and MUST NOT exist in Git; a missing credential record MUST fail the deployment (fail-closed).
- **FR-006**: The exporter MUST authenticate to the tailnet with a dedicated read-only OAuth client (least privilege); the existing tailscale operator's credential MUST NOT be reused or shared.
- **FR-007**: The deployment MUST NOT include any per-device (machine-by-machine) scraping, machine-scoped dashboards/alerts, or per-machine label injection.
- **FR-008**: The exporter's resource requests MUST be pinned within the single-node budget (≤100m CPU / ≤128Mi memory), and the pod MUST run as non-root with a hardened security context.
- **FR-009**: The feature MUST NOT change alerting configuration (inherited rules' coverage of the new target is recorded as an observation, per the established deferred-work posture).
- **FR-010**: The deployment MUST be statically validated by the pattern's test suite (rendering gates, negative tests, secret-template assertions) and remain reproducible: a rebuild from Git yields identical state.

### Key Entities

- **Tailnet**: the existing Tailscale network; the exporter reads its management API read-only. The tailnet name is a deployment configuration value.
- **Exporter**: the single in-cluster collector process; owns a metrics endpoint (tailnet-level families only) and an API-health self-report.
- **OAuth client**: a dedicated read-only credential pair (client id + secret) created in the tailnet admin console with read-only scopes; stored in the pattern's secret store; an operator prerequisite.
- **Self-built image**: the container image built from pinned upstream source in butler54/containers; identified by its registry namespace and immutable (digest-pinned) reference.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Within 10 minutes of the deployment syncing (with prerequisites in place), the exporter's target is up and tailnet-level series are queryable in the stack's Prometheus.
- **SC-002**: The metric inventory contains zero machine-scoped series and the monitoring configuration contains zero per-device scrape targets.
- **SC-003**: The running image's provenance is fully ours: the image reference resolves to a build defined in butler54/containers; no upstream-registry reference exists anywhere in the pattern.
- **SC-004**: No credential material exists in Git (secret scanning passes), and a deliberately unseeded credential record prevents the deployment from running (fail-closed verified).
- **SC-005**: The exporter's node footprint is within the pinned budget, and the node's overall allocation is otherwise unchanged.
- **SC-006**: The pattern's full static test suite passes, and deleting the exporter's namespace then re-syncing reproduces an identical working state.

## Dependencies

- **Operator prerequisite (blocking)**: a read-only OAuth client created in the tailnet admin console (read scopes for devices, users, DNS, keys, services, settings) and its two values seeded into the pattern's secret store before the deployment can authenticate.
- **butler54/containers build pipeline**: the image must exist (built and published) before the pattern can reference it; its build workflows are maintainer-owned (agent pushes to workflow files are prohibited by that project's rules).
- **Existing monitoring stack** (feature 002/010/016): the exporter joins an already-running Prometheus/Perses stack; no new monitoring infrastructure.
- **Existing tailnet**: official Tailscale cloud; the operator and egress machinery from feature 015 are untouched.

## Assumptions

- The tailnet is the existing one (`story-beta.ts.net`) — the exporter's tailnet configuration value defaults to it.
- The upstream Helm chart is vendored into the pattern's charts directory (the pattern deploys local charts through its values; a runtime dependency on the upstream repo would violate the house GitOps posture).
- The butler54/containers build lands in the established hardened/multi-arch category with its default registry namespace (`ghcr.io/butler54`), following that project's existing patterns for pinned-source Go binaries.
- Dashboards and alerting for tailnet metrics are explicitly out of scope here (confirmed in clarification, 2027-01-02; recorded as follow-up), consistent with the input's deployment focus and the established deferred-alerting posture.
- Upstream's Headscale mode is not used (the tailnet is official Tailscale cloud).
