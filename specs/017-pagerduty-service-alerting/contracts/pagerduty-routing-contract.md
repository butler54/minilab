# Contract: PagerDuty per-service routing

**Feature**: `017-pagerduty-service-alerting` | Phase 1 artifact

Defines the values surface, the rendered Alertmanager configuration, the
values-secrets records, and the integration-test alert contract. Extends the
002 observability contract; the alert-rule inventory is pinned unchanged.

## 1. Chart values — `charts/observability-config/values.yaml`

The `pagerduty` block is restructured (the dead `secretName` dial is
dropped — verified unreferenced by the template):

```yaml
pagerduty:
  refreshInterval: 2m0s
  minilab:
    remoteKey: secret/data/global/pagerduty-minilab
  nas:
    remoteKey: secret/data/global/pagerduty-nas
```

`alertmanager.configSecretName` (`alertmanager-minilab`) is unchanged. The
block stays un-schema'd (as today); the static tests pin the shape.

## 2. Values-secrets records — `values-secret.yaml.template`

The single legacy entry is replaced by two per-service entries:

```yaml
  - name: pagerduty-minilab
    vaultPrefixes:
    - global
    fields:
    - name: key
      value: ''
      onMissingValue: prompt
      vaultPolicy: validatedPatternDefaultPolicy
  - name: pagerduty-nas
    vaultPrefixes:
    - global
    fields:
    - name: key
      value: ''
      onMissingValue: prompt
      vaultPolicy: validatedPatternDefaultPolicy
```

## 3. Rendered Alertmanager config — `templates/external-secret.yaml`

The ExternalSecret (`alertmanager-minilab`) pulls both records
(`secretKey: minilab_key` / `nas_key`) and templates the config:

```yaml
global:
  resolve_timeout: 5m
route:
  receiver: pagerduty-minilab
  group_by: ['alertname', 'namespace']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  routes:
  - receiver: pagerduty-nas
    matchers: ['domain = "external"']
    continue: false
receivers:
- name: pagerduty-minilab
  pagerduty_configs:
  - routing_key: '{{ .minilab_key }}'
    send_resolved: true
- name: pagerduty-nas
  pagerduty_configs:
  - routing_key: '{{ .nas_key }}'
    send_resolved: true
inhibit_rules:   # unchanged from current
...
```

Grouping, timing, and inhibition rules are byte-for-byte unchanged.
Fail-closed (FR-006): both remoteRefs are in one ExternalSecret — a missing
record fails the whole sync; the previous Secret stays.

## 4. Routing semantics

| Alert carries | Delivers to | Why |
|---|---|---|
| `domain = "external"` | NAS service | child-route matcher |
| `domain` in {openshift-system, application} or absent or any other value | minilab service | root default — fail-safe direction |

The rule inventory is untouched (FR-009): `minilab-external-alerts`
(`ExternalTargetDown`/`ExternalTargetUnavailable`) is the only external-domain
source today; no rule changes accompany the restructure.

## 5. Integration-test alert contract

| Test | Mechanism | Identity | Assertion | Cleanup |
|---|---|---|---|---|
| `017-test-minilab-direct` | Events API v2 `trigger` with minilab key (from the synced Secret; never echoed) | dedup_key | HTTP 202; incident visible in the minilab service | `event_action: resolve` on the same key |
| `017-test-nas-direct` | same, nas key | dedup_key | 202; incident in the nas service | resolve |
| `017-test-fullpath-external` | POST to Alertmanager `/api/v2/alerts` (port-forward 9093 or amtool in-pod): `alertname=017IntegrationTest`, `domain="external"`, `[TEST] 017` summary, `endsAt` ≈ now+5m | alert fingerprint | lands ONLY in the nas service | auto-resolve at `endsAt` → `send_resolved` closes the PD incident |
| `017-test-fullpath-system` | same with `domain="openshift-system"` | alert fingerprint | lands ONLY in the minilab service | auto-resolve |

Keys are read via `oc get secret alertmanager-minilab …` into a shell
variable at run time — never printed into the transcript/logs.

## 6. Static test coverage — `tests/test-observability-alerts.sh`

| Assertion | Pins |
|---|---|
| Exactly two `pagerduty_configs` receivers, named `pagerduty-minilab`/`pagerduty-nas` | FR-001, FR-005 (no residue of the old single receiver) |
| Root route → minilab receiver; child matcher `domain = "external"` → nas receiver | FR-004 |
| Config templates `{{ .minilab_key }}` and `{{ .nas_key }}`; ExternalSecret data maps both remoteRefs (D2 paths) | FR-002 |
| No `routing_key: {{ .routing_key }}` legacy templating; no `pagerduty-routing-key` references anywhere | FR-003 |
| `values-secret.yaml.template` carries both per-service entries and not the legacy one | FR-003 |
| Existing three-PrometheusRule assertions unchanged | FR-009 / SC-006 |
| `send_resolved: true` on both receivers | FR-008 (test cleanup) |

## 7. External prerequisites (operator, before the cutover commit — G0)

1. Confirm/add the Prometheus (Events API v2) integration on each EXISTING
   PagerDuty service (minilab, nas) and obtain the keys.
2. Seed `secret/data/global/pagerduty-minilab` and
   `secret/data/global/pagerduty-nas` (field `key`) via the values-secrets
   flow (`~/values-secret-*.yaml` + `./pattern.sh make install` or vault CLI).
3. Confirm the legacy `pagerduty-routing-key` service association → re-seed
   as the minilab record if it already belongs there (research D6).

## 8. Explicit non-goals (asserted by absence)

- No PrometheusRule changes of any kind (FR-009).
- No new components; platform CMO Alertmanager untouched (FR-011/012).
- No PagerDuty-side changes beyond the per-service integrations (schedules,
  escalation policies untouched).
- No practical alerting decisions — the 016-deferred alerting-design work
  (rule scoping/severities) remains the future home.
