# Research: Per-service PagerDuty alerting structure (017)

Phase 0 output. All decisions resolve the Technical Context unknowns; live
facts verified 2026-12-30 against the running stack and repo.

## D1 — Alertmanager route structure

**Decision**: two receivers (`pagerduty-minilab`, `pagerduty-nas`) and a
two-level route tree in the rendered `alertmanager.yaml`:

```yaml
route:
  receiver: pagerduty-minilab          # default: openshift-system + application + anything unmatched
  group_by: ['alertname', 'namespace']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  routes:
  - receiver: pagerduty-nas
    matchers: ['domain = "external"']
    continue: false
```

Inhibition rules and grouping stay byte-for-byte as today.

**Rationale**: the `domain` label is the existing discriminator (all three
PrometheusRules carry it); a child matcher on `domain="external"` is the
minimal route; default-at-root keeps every non-external domain (and any
future unmatched domain) on the cluster service — fail-safe direction.

**Alternatives rejected**: per-severity routing (orthogonal — severities
cross domains); a separate Alertmanager per service (new component, violates
FR-011); matching on job/instance labels (fragile, rule-shape-dependent).

## D2 — Values/secrets surface (per-service records)

**Decision**: vault records named after the services, seeded via the
values-secrets flow:

- `values-secret.yaml.template`: replace the single `pagerduty-routing-key`
  entry with `pagerduty-minilab` and `pagerduty-nas` (each
  `vaultPrefixes: [global]`, field `key`, `onMissingValue: prompt` — same
  shape as the entry it replaces, prefix unchanged for consistency).
- Vault paths: `secret/data/global/pagerduty-minilab` and
  `secret/data/global/pagerduty-nas`, property `key`.
- Chart dials restructure (`charts/observability-config/values.yaml`):

```yaml
pagerduty:
  refreshInterval: 2m0s
  minilab:
    remoteKey: secret/data/global/pagerduty-minilab
  nas:
    remoteKey: secret/data/global/pagerduty-nas
```

  The dead `secretName` dial is dropped (unreferenced by the template —
  verified live; the config secret name comes from `alertmanager.configSecretName`).

**Rationale**: "treat each as a service" maps the record name 1:1 to the
PagerDuty service; the `global` prefix matches the record it replaces so the
operator's seeding flow is unchanged apart from the two names.

**Alternatives rejected**: one record with two fields (couples both services
to one vault entry — a missing field breaks both; FR-006 wants per-service
independence); `hub` prefix (the PD record has always been `global`).

## D3 — Fail-closed semantics (FR-006)

**Decision**: rely on ESO's atomic sync. The ExternalSecret template's
`data` lists BOTH remote refs; if either record is missing the whole sync
fails (`SecretSynced=False`) and the previous `alertmanager-minilab` Secret
stays — no partial config ever reaches Alertmanager. The runbook gates vault
seeding BEFORE the cutover commit (quickstart G0).

**Rationale**: verified behavior of the existing ESO wiring (the same
mechanism that fails closed on other pattern secrets); no new machinery.

**Live-check at implementation**: `oc get externalsecret <name>` shows
`SecretSynced` and the condition reason; the gate asserts it before
proceeding to the test alerts.

## D4 — Test-alert mechanism (FR-007/008)

**Decision**: two levels, both clearly synthetic and self-resolving:

1. **Direct key validation** — POST to the PagerDuty Events API v2 intake
   (`https://events.pagerduty.com/v2/enqueue`) with each service's key:
   `event_action: trigger`, `dedup_key: 017-test-<service>-direct`, payload
   summary `[TEST] 017 direct key validation — <service>`; expect HTTP 202.
   Resolve with `event_action: resolve` on the same dedup_key.
   Run from the operator's laptop (external API; the key is read from the
   synced Secret via `oc` — never echoed).
2. **Full-path routing test** — inject synthetic alerts through the REAL
   Alertmanager (port-forward `svc/minilab-alertmanager` 9093, or exec
   `amtool` in the pod — both verified available):
   - one with `domain="external"` labels → must land ONLY on the NAS service;
   - one with `domain="openshift-system"` labels → ONLY on the minilab service.
   Each carries `alertname="017IntegrationTest"`, a `[TEST] 017 ...`
   summary annotation, and `endsAt` ~5 minutes in the future so the alert
   **auto-resolves**, exercising `send_resolved: true` and closing the PD
   incident without manual cleanup.

**Rationale**: the two levels separately prove key validity (FR-007a) and
routing correctness (FR-007b); `endsAt`-based auto-resolve is deterministic
and proves the resolve path; distinct dedup/correlation identities can never
collide with real events (FR-008, spec edge cases).

**Alternatives rejected**: firing real rule expressions (practical alerting
— out of scope, FR-009); amtool-only (no endsAt control — a curl POST to
`/api/v2/alerts` gives exact startsAt/endsAt; amtool remains the alternate
injection path).

## D5 — Static test coverage

**Decision**: extend `tests/test-observability-alerts.sh`:

- rendered AM config: exactly two receivers; default route → minilab
  receiver; child route matcher `domain = "external"` → nas receiver;
  key templating references both ESO data keys (`.minilab_key`, `.nas_key`);
  NO legacy `routing_key`/single-receiver residue;
- ExternalSecret `data`: two entries mapping per-service remoteRefs;
- `values-secret.yaml.template`: both per-service entries present, legacy
  entry absent;
- rule inventory unchanged: the existing three-PrometheusRule assertions
  stay, and a committed-render diff pin asserts no rule content changed
  (simplest form: the rule blocks in the template are untouched — asserted
  by the existing per-rule checks plus a grep that the template's rule
  section is unchanged; final enforcement via review + the live G4 diff).

**Rationale**: all existing checks keep passing; new assertions pin the
restructure (FR-010) and SC-006.

## D6 — Legacy key disposition

**Decision**: implementation-time operator step, recorded in the runbook:
confirm which PD service the existing `pagerduty-routing-key` belongs to. If
it is the minilab service's key, re-seed it as the `pagerduty-minilab`
record; otherwise seed the minilab service's own integration key. Either way
the legacy vault record and its template entry are retired; vault-record
deletion is the established imperative follow-up (consistent with 013/016
retirement pattern).

## Live facts index (2026-12-30)

- Current AM config (from the live Secret): single receiver, Events API v2
  `routing_key`, `send_resolved: true`; grouping + inhibit rules as above.
- `amtool` present in `alertmanager-minilab-0`; AM API on 9093
  (`minilab-alertmanager` + `alertmanager-operated` services).
- Rules/domains: `minilab-system-alerts` (openshift-system),
  `minilab-application-alerts` (application), `minilab-external-alerts`
  (external).
- Chart dials + dead `secretName` verified; `pagerduty` block has no schema
  entry; no test outside test-observability-alerts.sh touches these dials.

## Open items for implementation

- None blocking. The operator's PD-console step (confirm/create the
  Prometheus integration per existing service) and vault seeding are
  external prerequisites gated at G0; the legacy-key disposition (D6) is
  confirmed at G0.
