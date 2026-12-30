# Data Model: Per-service PagerDuty alerting (017)

Entities and validation rules from the spec's FRs and the research decisions.

## PagerDutyService (values entity)

A named PagerDuty destination. Two exist: `minilab`, `nas`.

| Field | Type | Rules |
|---|---|---|
| name | `minilab` \| `nas` | fixed set (FR-001); maps 1:1 to a values-secret record and an Alertmanager receiver |
| remoteKey | string | vault path `secret/data/global/pagerduty-<name>` (research D2); templated into the ExternalSecret |
| integration key | string (secret) | Events API v2 routing key (PD "Prometheus" integration type); lives ONLY in vault — never in Git (FR-002) |

**Lifecycle**: seeded by the operator via the values-secrets flow before the
cutover commit (fail-closed, FR-006); retired only by feature removal.

## AlertRoute (rendered configuration)

| Attribute | Rule |
|---|---|
| Default route | every alert → `pagerduty-minilab` receiver (grouping/timing unchanged) |
| Child route | matcher `domain = "external"` → `pagerduty-nas` receiver, `continue: false` |
| Discriminator | the existing `domain` alert label — no rule changes (FR-004/FR-009) |
| Receivers | exactly two, each a `pagerduty_configs` entry with its own `routing_key` (v2) and `send_resolved: true` |
| Inhibition | unchanged from the current config |

**Validation**: a domain that is neither `external` nor a known cluster
domain still routes to minilab (fail-safe default). A missing `domain` label
routes to minilab.

## SecretRecord (values-secrets entity)

| Attribute | Rule |
|---|---|
| Names | `pagerduty-minilab`, `pagerduty-nas` (template entry name == vault record name == service name) |
| Prefix / field | `vaultPrefixes: [global]`, field `key`, `onMissingValue: prompt` |
| Sync | one ExternalSecret pulls both records into the `alertmanager-minilab` Secret's `alertmanager.yaml` template as `.minilab_key` / `.nas_key` |
| Fail-closed | a missing record fails the whole ExternalSecret sync (atomic) — the previous config stays (FR-006, research D3) |
| Legacy | `pagerduty-routing-key` template entry removed in the same change (FR-003); vault-record deletion is a recorded operator imperative (research D6) |

## TestAlert (integration-test entity)

| Attribute | Rule |
|---|---|
| Kind | `direct` (Events API v2 intake) or `fullpath` (through Alertmanager) |
| Identity | distinct dedup/correlation keys per test: `017-test-<service>-direct`, `017-test-<service>-fullpath` (never collide with real events — FR-008) |
| Labelling | summary prefix `[TEST] 017 …`; fullpath alerts carry `alertname="017IntegrationTest"` + the routed `domain` label |
| Lifecycle | direct: trigger → 202 → resolve via `event_action: resolve`; fullpath: `endsAt` ≈ now+5m → auto-resolve exercises `send_resolved` (research D4) |
| Assertion | each fullpath alert lands ONLY on its domain's service (routing correctness, FR-007b); no open test incident remains after the round (SC-004) |

## Rule-inventory invariant (FR-009 / SC-006)

The three PrometheusRules (`minilab-system-alerts`, `minilab-application-alerts`,
`minilab-external-alerts`) and their rule content are byte-for-byte unchanged
by this feature; the static suite's existing rule assertions continue to
pass untouched, and the live gate diffs the rendered rules before/after.
