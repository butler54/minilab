# Quickstart: Per-service PagerDuty alerting (017)

Phase 1 validation guide — the feature's acceptance IS the integration test
round. Design references: [research.md](./research.md),
[contracts/pagerduty-routing-contract.md](./contracts/pagerduty-routing-contract.md).

## Prerequisites

- Pattern synced and healthy; observability stack Alertmanager running
  (`alertmanager-minilab-0` in `minilab-observability`, API on 9093).
- `oc` (kube:admin) and a laptop with outbound access to
  `events.pagerduty.com`.
- **External steps done by the operator (contract §7) BEFORE the cutover
  commit** — this is the fail-closed gate.

## G0 — Preflight (external prerequisites + baseline)

```sh
# 1. PD console: confirm/add the Prometheus (Events API v2) integration on
#    each existing service (minilab, nas); obtain both keys.
# 2. Seed both vault records via the values-secrets flow, then verify:
oc exec -n vault vault-0 -- sh -c 'VAULT_ADDR=http://127.0.0.1:8200 vault kv get -field=key secret/global/pagerduty-minilab >/dev/null && echo minilab-key-present'
oc exec -n vault vault-0 -- sh -c 'VAULT_ADDR=http://127.0.0.1:8200 vault kv get -field=key secret/global/pagerduty-nas >/dev/null && echo nas-key-present'
# 3. Confirm the legacy key's service association (research D6) and note it.
# 4. Baseline: current single-receiver config + rule inventory snapshot for the G4 diff:
oc get secret -n minilab-observability alertmanager-minilab -o jsonpath='{.data.alertmanager\.yaml}' | base64 -d > /tmp/am-before.yaml
git rev-parse HEAD > /tmp/rules-before-sha
```

## G1 — Deploy (GitOps)

Commit the contract changes (values + template + values-secret template +
tests), merge to `main`, hard-refresh:

```sh
oc annotate application observability-config -n vp-gitops argocd.argoproj.io/refresh=hard --overwrite
```

**EXPECT**: app Synced; the ExternalSecret syncs (verify
`oc get externalsecret -n minilab-observability <name>` shows
`SecretSynced`); the live config carries two receivers and the
domain-routes; Alertmanager reloads it cleanly (pod stays Running).

## G2 — Direct key validation (per service)

Run from the laptop; the key is read from the synced Secret into a shell
variable and never echoed:

```sh
for svc in minilab nas; do
  KEY=$(oc get secret -n minilab-observability alertmanager-minilab -o jsonpath="{.data.alertmanager\\.yaml}" \
        | base64 -d | awk "/pagerduty-$svc/{f=1} f&&/routing_key/{print \$3; exit}")
  curl -s -o /dev/null -w "$svc direct: %{http_code}\n" -X POST https://events.pagerduty.com/v2/enqueue \
    -H 'Content-Type: application/json' \
    -d "{\"routing_key\":\"$KEY\",\"event_action\":\"trigger\",\"dedup_key\":\"017-test-$svc-direct\",\"payload\":{\"summary\":\"[TEST] 017 direct key validation — $svc\",\"source\":\"minilab-cluster\",\"severity\":\"critical\"}}"
done
```

**EXPECT**: `202` for both. Operator confirms each test incident appears in
its own PD service, then resolves them (same POST with
`"event_action":"resolve"` on each dedup_key).

## G3 — Full-path routing test (per domain)

Inject through the REAL Alertmanager; `endsAt` ≈ +5 minutes auto-resolves and
proves `send_resolved`:

```sh
oc port-forward -n minilab-observability svc/minilab-alertmanager 9093:9093 &
END=$(date -u -v+5M +%Y-%m-%dT%H:%M:%SZ)   # macOS; GNU date: -d '+5 minutes'
post() { curl -s -o /dev/null -w "%{http_code}\n" -X POST http://localhost:9093/api/v2/alerts -H 'Content-Type: application/json' -d "$1"; }

post "[{\"labels\":{\"alertname\":\"017IntegrationTest\",\"domain\":\"external\",\"severity\":\"warning\"},\"annotations\":{\"summary\":\"[TEST] 017 fullpath — external domain\"},\"startsAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"endsAt\":\"$END\"}]"
post "[{\"labels\":{\"alertname\":\"017IntegrationTest\",\"domain\":\"openshift-system\",\"severity\":\"warning\"},\"annotations\":{\"summary\":\"[TEST] 017 fullpath — system domain\"},\"startsAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"endsAt\":\"$END\"}]"
```

**EXPECT**: `200` for both posts. Within the group_wait window the operator
sees the **external** test incident ONLY in the nas service and the
**system** test incident ONLY in the minilab service. After `endsAt` both
auto-resolve and the PD incidents close (send_resolved). Verify routing
locally if desired: `curl -s localhost:9093/api/v2/alerts | jq` shows both
synthetic alerts (and only those) while active.

## G4 — Structure + no-practical-change verification

```sh
# Two receivers, two routes, no legacy residue:
oc get secret -n minilab-observability alertmanager-minilab -o jsonpath='{.data.alertmanager\.yaml}' | base64 -d | grep -cE "pagerduty-minilab|pagerduty-nas"   # expect >2 hits
# Rule inventory byte-for-byte unchanged (SC-006):
git diff --stat $((cat /tmp/rules-before-sha))..HEAD -- charts/observability-config/templates/prometheus-rules.yaml   # expect no diff
# Static gates:
make validate-observability && make test-static
```

## G5 — Closure

- No open test incident remains on either PD service (SC-004).
- Legacy vault record retirement recorded as the operator imperative
  follow-up (research D6).
- Evidence (HTTP codes, PD confirmations, before/after diff) appended to
  this runbook's runlog.

---

## Runlog 2026-12-30 — feature executed (all gates)

| Gate | Result | Evidence |
|---|---|---|
| G0 vault preflight | **PASS after remediation** — both records seeded; note: the house `load-secrets` container flow stalled (halted by owner) and a later re-run of the flow **wrote empty values over the seeded keys** (the `onMissingValue: prompt` misbehavior — see Remediation); records restored via direct root-token `vault kv put` (values transferred via stdin, never echoed; temp files destroyed) | vault presence checks: `pagerduty-minilab` len=32, `pagerduty-nas` len=32 |
| G1 deploy | **PASS** — merged `a994b95`; app Synced; ESO `SecretSynced`; live AM config: receivers `[pagerduty-minilab, pagerduty-nas]`, root default → minilab, child matcher `domain = "external"` → nas, `send_resolved` on both; AM pod healthy | live config inspection |
| G2 direct key validation | **PASS** — per key: trigger 202 `success` + resolve 202 `success` (dedup keys `017-test-minilab-direct`, `017-test-nas-direct`). One transient window of `Invalid routing key` 400s traced to the G0 vault-blanking (ESO synced empty keys); clean after re-seed + forced ESO refresh | PD API responses |
| G3 full-path routing | **PASS** — two synthetic alerts POSTed to the real AM API (`domain=external`, `domain=openshift-system`, `endsAt` +5m): operator confirmed **both incidents occurred on their correct services** (external→nas, system→minilab) and were resolved; AM shows zero 017 test alerts after the window (auto-resolve + send_resolved proven; user also resolved in-console) | operator confirmation + AM API |
| G4 structure + no-practical-change | **PASS** — `git diff 81d885d..HEAD -- prometheus-rules.yaml` EMPTY (rule inventory byte-for-byte unchanged); live structure verified; `validate-observability` 7/7, `test-static` 28/28 | gates + diff |
| G5 closure | **PASS** — no open test incidents (operator-confirmed); legacy `pagerduty-routing-key` vault record PRESENT with retirement recorded as the operator imperative follow-up | this runlog |

### Remediation (owner-flagged, recorded)

**The values-secrets flow prompted despite the YAML values being set, and a
subsequent run wrote EMPTY values over correctly-seeded vault records.**
Observed behavior chain: (1) `./pattern.sh make load-secrets` with
`VALUES_SECRET=~/values-secret-minilab.yaml` stalled >15 min (halted);
(2) the owner's re-run hit interactive prompts for entries whose YAML values
were populated — the VP `vault_utils` role's `onMissingValue: prompt` appears
to key off the missing VAULT record, not the missing YAML value;
(3) that run blanked `pagerduty-minilab`/`pagerduty-nas` in vault, which the
ESO synced into the AM config — producing literal `Invalid routing key`
rejections until re-seeded. **Follow-up:** investigate the vault_utils
`onMissingValue` semantics vs the values-secret v2 format; interim workaround
is direct seeding + ESO verification (the path this runlog used).
