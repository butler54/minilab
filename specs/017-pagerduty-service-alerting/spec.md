# Feature Specification: Per-service PagerDuty alerting structure

**Feature Branch**: `017-pagerduty-service-alerting`

**Created**: 2026-12-30

**Status**: Implemented (closed 2026-12-30 — per-service structure live, all integration gates PASS; values-secrets flow remediation recorded as follow-up)

**Input**: User description: "Create a structure for pager duty alerting for both minilab itself (e.g. the openshift) and the NAS with pager duty. Also create a structure loading the required secrets using the validated patterns 'values-secrets' approach (e.g. treat each as a service). Perform test alerts. Scope does not include practical alerts. scope only includes integration testing"

## Clarifications

### Session 2026-12-30

- Q: Which PagerDuty service integration pattern — "Prometheus" vs "Events API v2" (vs legacy Events v1)? → A: **PagerDuty's "Prometheus" integration type for both services, which is Events API v2 on the wire.** In PagerDuty, the "Prometheus" integration is a prepackaged Events API v2 integration: it issues the same integration/routing key, accepts events at the same events-API v2 endpoint, and merely ships an Alertmanager-shaped config snippet and event-display conventions. The cluster side already speaks this protocol — the live Alertmanager config uses `pagerduty_configs.routing_key`, which posts Events API v2 (the legacy v1 protocol used a now-deprecated `service_key` field, rejected). Consequences: (a) each service gets a standard integration key; (b) the Alertmanager receiver shape is unchanged from today (`routing_key`, `send_resolved`); (c) direct key-validation test alerts post to the events-API v2 intake with the same key. No protocol change — the feature is structure-only on the wire.
- Q (2026-12-30): Do the PagerDuty services need to be created? → A: **The two PagerDuty services already exist** (owner-confirmed). Service creation is NOT a prerequisite. The remaining external steps are: confirm/add the Prometheus (Events API v2) integration on each existing service to obtain its key, and seed the two vault records via the values-secrets flow. The existing single key's service association is confirmed by the operator at implementation time — if it already belongs to the minilab service it may be re-seeded as that service's per-service record; otherwise it is retired per FR-003 (disposition recorded in the runbook either way).
- Q (2026-12-30, implementation): The "Prometheus" and "Events API v2" integration types issue DIFFERENT keys — pick one? → A: **One integration per service; either type's key is valid — do not create both.** Both types accept identical Events API v2 payloads at the same intake endpoint, so a single key serves both the Alertmanager receiver and the direct key-validation test alerts. Preference for NEW integrations: the "Prometheus" type (Alertmanager-shaped snippet/display); an EXISTING "Events API v2" integration key (possibly the legacy key) is equally valid and preferred over creating a redundant second integration.

## Scope Boundary

**In scope**: a per-service PagerDuty alerting structure with exactly two services — **minilab** (the OpenShift cluster) and **nas** — each with its own integration key loaded through the validated-patterns values-secrets/vault flow; Alertmanager routing that directs each alert domain to its service; and **integration test alerts** that prove every path end-to-end (key validity and routing correctness) with clearly identifiable, self-resolving synthetic events.

**Out of scope**: practical alerting — any change to alert rules, severities, thresholds, or which real conditions page (the existing rule inventory is untouched); the platform cluster-monitoring Alertmanager (the observability stack's Alertmanager remains the only PagerDuty path, per feature 002); PagerDuty-side configuration beyond creating the two services (escalation policies, schedules); the deferred remote-target alerting-design decisions recorded in feature 016.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Two PagerDuty services, declaratively (Priority: P1)

As the lab operator, I want PagerDuty alerting structured as two named services — one for the cluster, one for the NAS — with each service's integration key loaded from the pattern's secret store via the values-secrets flow, so that each domain of the lab pages into its own PagerDuty service and the key material never enters Git.

**Why this priority**: "Treat each as a service" is the core structural request; everything else (routing, testing) hangs off it.

**Independent Test**: After the change syncs, the Alertmanager configuration carries two receivers and two routes, each key synced from its own vault record, and the static validation suite asserts the structure.

**Acceptance Scenarios**:

1. **Given** the two vault records are seeded, **When** the change syncs, **Then** the Alertmanager configuration declares a receiver per PagerDuty service, each with its own key from its own vault record, and no key material exists in Git.
2. **Given** the routing structure, **When** an alert carries the external-domain label, **Then** it is routed to the NAS service; any other domain routes to the minilab service.
3. **Given** the retired single-key path, **When** the change lands, **Then** no orphaned receiver, route, or vault-record reference remains.
4. **Given** a missing or partially-seeded vault record, **When** the configuration reconciles, **Then** it fails closed rather than paging with placeholder or empty keys.

---

### User Story 2 - Test alerts prove each path end-to-end (Priority: P1)

As the lab operator, I want integration test alerts that exercise both services through the real delivery path, so that I know the keys are valid, the routing is correct, and PagerDuty receives events — without waiting for a real incident and without building the practical alerting that is explicitly out of scope.

**Why this priority**: The user asked for test alerts as the feature's proof; integration testing is the only acceptance this feature needs.

**Independent Test**: Fire a synthetic alert per service — one through the full delivery path per domain — and observe each arrive in its own PagerDuty service, clearly labelled as a test, then resolve.

**Acceptance Scenarios**:

1. **Given** both keys, **When** each is validated directly against PagerDuty's events intake, **Then** the service accepts the event and the operator can confirm the corresponding test incident.
2. **Given** the routed structure, **When** a synthetic alert carrying the external domain is injected into the real delivery path, **Then** it appears only in the NAS service; a synthetic cluster-domain alert appears only in the minilab service.
3. **Given** a completed test round, **When** the test alerts are resolved, **Then** no lingering open test incident remains in either service.
4. **Given** any test alert, **When** PagerDuty renders it, **Then** it is unmistakably a synthetic integration test (naming/summary convention) so it can never be confused with a real event.

---

### User Story 3 - Clean cutover, no practical changes (Priority: P2)

As the lab operator, I want the migration from the single-key setup to the per-service structure to be a single reviewed Git change that keeps existing alert delivery working, so that the lab is never without a paging path and the practical alerting behavior is byte-for-byte unchanged.

**Why this priority**: The existing single PagerDuty path is live; the restructure must not break it or silently alter what pages.

**Independent Test**: Before/after the cutover, the rule inventory is unchanged; the static suite passes; and a test alert through the new minilab service confirms the cluster paging path is live.

**Acceptance Scenarios**:

1. **Given** the merged change, **When** diffing the alert rules before and after, **Then** they are identical (structure-only feature).
2. **Given** the cutover, **When** any pre-existing alert would fire, **Then** it still reaches PagerDuty (now via the service matching its domain).
3. **Given** the vault, **When** the old single-key record is retired, **Then** the retirement is recorded as an operator follow-up in the runbook (record deletion itself is imperative, as established in prior features).

---

### Edge Cases

- **Vault seeded for one service but not the other**: the configuration must fail closed on the missing record — no half-migrated state that pages one service and silently drops the other.
- **Test alerts firing into production on-call**: every test event must be unmistakably synthetic (summary convention) and auto-resolvable; the runbook performs resolve-on-completion.
- **A real incident occurring during the test window**: the test alerts' distinct correlation/dedup identities must never collide with real events.
- **Routing regression** (an external alert landing on the minilab service): the per-domain test assertions must catch it at integration time.
- **Alertmanager config rejected at sync** (bad template render): the sync must fail visibly, not leave the old single-key config in place while claiming success.
- **Old PagerDuty service retains open incidents at cutover**: noted as an operator transition step (acknowledge/resolve before retiring the old integration).

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST structure PagerDuty alerting as exactly two named services: one for the cluster (minilab) and one for the NAS.
- **FR-002**: Each service's integration key MUST be loaded through the validated-patterns values-secrets flow — one vault record per service, seeded by the operator via the documented flow, referenced by the pattern's ExternalSecret machinery, and never committed to Git. Both services use PagerDuty's Prometheus integration type (Events API v2 key — Clarifications 2026-12-30); the Alertmanager receiver shape stays `routing_key`-based as today.
- **FR-003**: The values-secrets template MUST declare both per-service records and the single legacy record MUST be removed from the template in the same change.
- **FR-004**: The alert routing configuration MUST deliver external-domain alerts to the NAS service and all other domains to the cluster service, using the existing domain labels already carried by the alert rules.
- **FR-005**: The retired single-key receiver, route, and vault reference MUST leave no residue in the rendered configuration.
- **FR-006**: The configuration MUST fail closed when a per-service key is missing from the secret store (no placeholder, empty, or partially-rendered key may reach the alerting path).
- **FR-007**: Integration test alerts MUST prove, per service: (a) the key is accepted by PagerDuty's event intake directly, and (b) a synthetic alert injected through the real delivery path lands on the correct service.
- **FR-008**: Test alerts MUST be clearly identified as synthetic (naming convention), carry distinct correlation identities, and be resolved on completion so no test incident lingers.
- **FR-009**: The feature MUST NOT alter any alert rule, severity, threshold, or expression — the practical alerting inventory is byte-for-byte unchanged.
- **FR-010**: All structural changes MUST be declarative in Git on the existing observability configuration surface and asserted by the static validation suite (two receivers, two routes, per-service key mapping, legacy-key absence).
- **FR-011**: The feature MUST NOT add components: the existing stack Alertmanager is the routing plane; no new operator, agent, or monitoring stack.
- **FR-012**: The platform cluster-monitoring Alertmanager remains out of scope; only the observability stack's Alertmanager routes to PagerDuty.

### Key Entities

- **PagerDuty service**: a named destination (minilab | nas) created in the PagerDuty console by the operator (external prerequisite), using PagerDuty's **"Prometheus" integration type** — an Events API v2 integration key on the wire (see Clarifications 2026-12-30).
- **Secret record**: one vault entry per service holding that service's integration key, declared in the values-secrets template and synced by the pattern's secret machinery.
- **Alert route**: a routing rule matching an alert's domain label to one PagerDuty service.
- **Test alert**: a synthetic event (direct-to-intake or full-path) with a test naming convention, a distinct correlation identity, and a resolve step.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Within one sync cycle of the enabling commit, the Alertmanager configuration carries both receivers and both domain routes, and the static suite asserts the structure.
- **SC-002**: A direct key-validation event per service is accepted by PagerDuty's intake and confirmed by the operator in each service's incident list.
- **SC-003**: A full-path synthetic alert fired per domain arrives on exactly its own service — the external test lands only on the NAS service, the cluster test only on the minilab service — within minutes of firing.
- **SC-004**: After the test round completes, no open test incident remains on either service.
- **SC-005**: No integration key or secret material exists in Git; the values-secrets template declares both records and drops the legacy one.
- **SC-006**: The alert-rule inventory is byte-for-byte identical before and after the change (verified by the static suite and a git diff).
- **SC-007**: The whole structure reproduces from Git after the documented vault seeding, with no manual cluster steps.

## Dependencies

- The existing observability stack Alertmanager and its ExternalSecret-rendered configuration (feature 002).
- The alert rules' existing `domain` labels (`openshift-system`, `application`, `external`) — the routing discriminator; no rule changes are made.
- The validated-patterns values-secrets flow and the pattern's vault/external-secrets machinery.
- **The two PagerDuty services already exist** (owner-confirmed 2026-12-30 — not a prerequisite of this feature). The operator confirms/adds the Prometheus (Events API v2) integration on each service and seeds the two vault records before the cutover commit; the existing single key's service association is confirmed at implementation (re-used as the minilab record if it already belongs there, else retired per FR-003).

## Assumptions

- The two PagerDuty services already exist (owner-confirmed 2026-12-30); the only external steps are confirming/adding the Prometheus (Events API v2) integration on each service to obtain its key, and seeding the two vault records via the values-secrets flow.
- The domain mapping is structural, not practical: `external` → NAS service, everything else → minilab service. Refining which conditions alert, at what severity, is the future alerting-design work (explicitly out of scope here and in 016's recorded follow-up).
- The retired legacy key's vault record deletion is an operator imperative (recorded in the runbook), consistent with the established values-secrets retirement pattern.
- The full-path test alerts are injected through the stack Alertmanager's own API from inside the cluster (tooling verified available in the Alertmanager pod), not through the platform Alertmanager.
- PagerDuty-side service configuration beyond the two integrations (schedules, escalation) is untouched.
