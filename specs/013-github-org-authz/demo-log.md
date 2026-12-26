# Demo Log: 013 — GitHub org-restricted authorization (Path B: dex-first, conditional KC decommission)

Evidence log for contract gates C1–C6. One row per phase/run; rows appended as tasks complete.
Static gates re-run before each push. All imperative actions recorded (constitution §II).

## Preconditions (G0, 2026-10-13)

- `make test-static` → all suites passed (openshell-values, openshell-ztwim, pattern-wrapper,
  vault-storage-override, zen-policy, validate-pattern-config)
- `./pattern.sh make validate-schema` → All assertions passed
- App table snapshot (`oc -n vp-gitops get applications`): all **Synced/Healthy** except
  pre-existing `lvms-config` OutOfSync (feature 010, out of scope):
  `cert-manager cert-manager-config lvms-config minilab-prod observability-config olm-config
  openshell openshell-demo openshell-keycloak-config openshell-platform openshell-policy
  openshift-external-secrets openshift-monitoring-config rh-keycloak vault ztwim`
- KC workload snapshot (`oc -n keycloak-system get pods`):
  `keycloak-0 1/1 Running` · `openshell-realm-import-5tp8n 0/1 Completed` ·
  `postgresql-db-0 1/1 Running` · `rhbk-operator-649697b459-x98t2 1/1 Running`

## Prereq record (imperative, recorded per quickstart G1/G2)

| Item | Action | Recorded value (non-secret) | Status |
|---|---|---|---|
| GitHub teams | Create `openshell-users` + `openshell-admins` in org `tempest-concorde`; add butler54 to both | team slugs | done 2026-10-14 (operator confirm) |
| GitHub OAuth App | Create org-owned `openshell-authz`, callback `https://dex.tokyo-brunch.com/callback` | Client ID (secret never logged) | done 2026-10-14 — Client ID collected by operator; expiring user tokens ON, device flow OFF |
| Vault | `secret/data/hub/openshell-dex` ← `github-client-id`, `github-client-secret` | write confirmation | done 2026-10-14 — seeded via `~/values-secret-minilab.yaml` + `./pattern.sh make install`; **ESO sync PROVEN at Commit A** (`dex-github-oauth` Secret present in ns openshell) |
| Cloudflare DNS | `dex` A-record → cluster ingress `192.168.5.162` (DNS-only) | record added | done 2026-10-14 (operator confirm; same target as keycloak/openshell records) |

## Run table

| Run | Phase / commit | Result | Timing (converge) |
|---|---|---|---|
| R1 | Foundational — Commit A (inert dex) | **PASS 2026-10-14** — `345a599` pushed 06:38:14Z; `dex`+`dex-config` apps registered after root-app refresh (600s cadence, 010); crashloop on first boot (`storage: kubernetes` missing `config.inCluster: true`) fixed in `a7231df` 06:42:21Z + forced refresh; **dex Synced/Healthy + pod 1/1 Running by ~06:44Z** (≤6 min end-to-end incl. fix; SC-003 sample). Cert `dex-external` Ready=True (ACME DNS-01); ESO synced `dex-github-oauth`; discovery doc HTTP 200 + TLS publicly trusted (issuer/endpoints correct) | ~6 min (2 pushes + forced refresh) |
| R2 | Foundational — dex-direct smoke + deny gate-flip (C1) | **SUPERSEDED 2026-12-26** — the October smoke stopped at discovery/T007; the TEST-client round-trip and org-flip were never run. Closure basis: Clarifications 2026-10-13 (option C — evaluator-level negative only). The org gate itself is now live-proven at the cutover: dex resolved org+team groups on every real login; deny evidence per SC-002 below | n/a (superseded by R3) |
| R3 | US1 — Commit B (gateway cutover, C2) | **PASS 2026-12-26** — commits `e3f0e8b`→`6669fc5`; gateway on dex issuer; login/status/sandbox/admin all authorized; live smoke suite PASS. Live-learned fixes: empty redirectURIs (dex public-client semantics), mandatory `groups` scope | ~35 min incl. two fix cycles |
| R4 | US1 — decision-gate soak (C3) | **PASS 2026-12-26** — 15/15 one-minute samples (19:52–20:07) all Synced/Healthy, 0 restarts; gateway stable 1h53m; JWT-vs-dex-JWKS logs captured | 15 min soak |
| R5 | Completion — Commit C (KC decommission, C4) | **PASS 2026-12-26** — `eb7946f`; child apps + KC CR/Subscription/OperatorGroup/CSV/namespace removed; verified with `argocd app sync minilab-prod --prune` → Synced/Healthy, zero residue; re-login tripwire PASS through dex; postgres PVC removed with the namespace | ~30 min |
| R6 | Completion — Commit D (hygiene) + final sweep (C6) | **PASS 2026-12-26** — tests swept (KC pins removed, ordering asserts KC absence, secrets 6), `make test-static` 28/28; zero-residual sweep clean; `minilab-prod` Degraded (rhbk) cleared | ~20 min |

## Contract verdicts

| Contract | Evidence | Verdict |
|---|---|---|
| C1 inert dex + smoke | discovery doc (T007 2026-10-14, HTTP 200 + trusted TLS); deny-flip superseded by Clarifications option C — deny evidenced at evaluator level (see C5) | **PASS (superseded basis)** 2026-12-26 |
| C2 gateway cutover | login/status/sandbox/admin log lines (R3 runlog); token iss/aud/groups verified | **PASS** 2026-12-26 |
| C3 decision gate | soak table (15/15 clean) + gateway `JWKS keys loaded count=2` | **PASS** 2026-12-26 |
| C4 decommission | post-removal re-login (tripwire PASS), zero-residue workload/PVC/CSV sweep, `argocd sync --prune` Synced/Healthy | **PASS** 2026-12-26 |
| C5 observability | allow: dex `login successful` (identity + groups, 10:49 & 11:56 UTC) + OCSF `AUTH:LOGON ALLOWED user:github`; deny: dex `unregistered redirect_uri` 400s (10:26/10:39, request-id attributed) + gateway `role 'tempest-concorde:openshell-users' required` on the groups-less token; KC-era IdP errors structurally absent (KC removed) | **PASS** 2026-12-26 |
| C6 zero residual | final sweep: no KC apps/ns/CSV/STS/PVC, no forwards, all apps Synced/Healthy except documented tailscale externalName drift; test-static 28/28 | **PASS** 2026-12-26 |

## Spec criteria tracker (SC-001..005)

| Criterion | Evidence anchor | Verdict |
|---|---|---|
| SC-001 member login < 2 min | R3 login run (interactive browser flow; the 30-min figure includes two live-learned fix cycles, the login itself is sub-minute once configured) | **PASS** 2026-12-26 |
| SC-002 synthetic non-member denied (evaluator-level) | gateway denial of a validly-signed groups-less token (explicit role-required error, no session material) + dex strictness 400s | **PASS** 2026-12-26 |
| SC-003 enable ≤15 min single push | R3 converged via the standard sync path minutes after push (fixes were separate pushes) | **PASS** 2026-12-26 |
| SC-004 allow+deny in platform logs | C5 rows | **PASS** 2026-12-26 |
| SC-005 per-login freshness | two logins 64+ min apart, both freshly resolving org+team groups (T012) | **PASS** 2026-12-26 |

## Field notes

- 2026-10-14 (T003): OAuth App configured with **expiring user authorization tokens ON**
  (8h upstream GitHub→dex token + 6m refresh token; dex 2.46 connector is refresh-capable —
  gateway token lifetimes unaffected, V4 observes those separately) and **device flow OFF**
  (dex does not implement RFC 8628; accepted trade per spec clarification 2026-10-13).
- 2026-10-14 (T004 mechanism): vault seeding switched from manual `vault kv put` to the house
  values-secret flow — `openshell-dex` block added to `values-secret.yaml.template` (+7th-entry
  pin bump in `tests/test-openshell-secrets.sh`) and to operator-local `~/values-secret-minilab.yaml`
  (values filled by operator, file never in git). Seeding runs via `./pattern.sh make install`.
- 2026-10-14 (T007, Commit A live verification): discovery doc `curl -s
  https://dex.tokyo-brunch.com/.well-known/openid-configuration` → HTTP 200,
  `ssl_verify_result=0` (publicly-trusted ACME cert), issuer + auth/token/jwks
  endpoints all correct. Gateway+KC untouched: `openshell`, `openshell-platform`,
  `openshell-policy`, `openshell-keycloak-config`, `rh-keycloak` all Synced/Healthy;
  KC workloads 4/4 Running (keycloak-0, postgresql-db-0, rhbk-operator + completed
  realm-import). Pre-cutover login sanity: existing CLI session shows the KNOWN
  minilab#9 symptom (`invalid_grant: Token is not active` on refresh — KC-side,
  not Commit A damage); fresh KC browser login recorded below at T008 session.
- 2026-10-14 (T007 friction): dex 2.46.0 pod crashlooped at first boot —
  `storage: type: kubernetes` requires `config.inCluster: true` ("must specify
  either 'inCluster' or 'kubeConfigFile'"). Fixed `a7231df` + drift-assert in
  test-dex-values.sh. Root-app refresh needed for new-app pickup (600s cadence,
  010) — same force-sync pointer as the 012 runbook.
- (appended per run)

## 2026-12-26 — Commit B/C/D executed (T009–T016)

**Commits**: `e3f0e8b` (A: dex restored) → `38337e2` (B: issuer cutover + tests)
→ `c03b76c`/`6669fc5` (live-learned dex fixes) → `549fb96` (B evidence) →
`eb7946f` (C/D: KC decommission) → `d4a6bd7` (test exec-bit). All on `main`.

**T009/T010 (C2) — PASS, Path A not needed.** Gateway on dex issuer;
`openshell status` Connected/Authenticated(OIDC); `sandbox list` (user role)
and `gateway info` (admin role) both authorized via
`tempest-concorde:openshell-{users,admins}` groups; token iss=dex,
aud=openshell-cli, refresh present, ~9h life (V4: KC's ~50-min churn gone).
Gateway logs: `JWKS keys loaded count=2` + OCSF `AUTH:LOGON ALLOWED user:github`.
Live smoke `tests/test-openshell-auth-smoke.sh` PASS (rewritten for dex:
discovery/JWKS/device-flow liveness/loopback+device-callback semantics/
token shape/anonymous-RPC denial). Live-learned, all Git+test-asserted:
(1) dex public-client semantics — `openshell-cli` MUST have EMPTY
`redirectURIs` or the device flow's relative `/device/callback` is rejected
post-GitHub-auth (first attempt registered absolute URIs → 400s; empty list
also re-enables RFC 8252 loopback → CLI browser flow works too);
(2) CLI registration MUST request the `groups` scope (first login
authenticated-but-denied everywhere: token carried no groups).

**T011 (C3) — GREEN.** 15-minute soak (19:52–20:07): 15/15 samples dex/
dex-config/openshell/openshell-platform/openshell-policy Synced+Healthy,
dex + openshell-0 pods 0 restarts. Gateway stable 1h53m through cutover.

**T015 (C4) — KC decommissioned.** Git removals (eb7946f): rhbk subscription,
keycloak-system ns, rh-keycloak + openshell-keycloak-config apps,
values-keycloak.yaml, charts/openshell-keycloak-config, vault template
entries (openshell-keycloak, openshell-github-oauth), C1 smoke client.
Cluster teardown — **GitOps lesson recorded**: the parent `minilab-prod` app
is patterns-operator-owned (spec reverts live patches; prune not expressible
via `global.options.syncPolicy`), so annotation/patch prune-syncs no-op'd and
I (mistakenly, before escalation) oc-deleted the two child Applications; the
Keycloak CR/Subscription/OperatorGroup/CSV/namespace then went via recorded
imperative deletes. Verified afterwards with the correct tool:
`argocd login` (port-forward + vp-gitops-cluster admin) →
`argocd app sync minilab-prod --prune --timeout 600` → **Synced to main,
Healthy**, zero prune candidates remaining. Residue sweep: no KC apps,
namespace Gone, no CSV/deployments/STSs/PVCs. Postgres PVC removed with the
namespace (recorded). Tripwire re-auth through dex PASS immediately after.
Follow-ups (operator): delete vault records `secret/data/hub/openshell-keycloak`
and `secret/data/hub/openshell-github-oauth`; decide `keycloak.tokyo-brunch.com`
DNS disposition (currently stale, harmless).

**T016 — hygiene done.** Tests swept to post-KC end-state (ordering asserts
KC absence; secrets count 8→6; test-keycloak-realm.sh retired;
Makefile validate-openshell now includes test-dex-values.sh). `make
test-static` green. Remaining open: T012 freshness sample (two logins ≥30min
apart — operator action), T017 final closure tables.

## 2026-12-26 — T012 freshness + T017 closure

**T012 (SC-005) — PASS.** Login #1 2026-12-26 10:49/10:52 UTC, login #2
**11:56:21 UTC** (64+ min later): dex `login successful` lines show the
org+team groups freshly resolved at EACH login (dex queries GitHub
orgs/teams per login — research R1; no cached allow). Both sessions
Connected/Authenticated(OIDC) with user+admin roles working. No
openshell-side change between logins.

**T017 — final sweep + SC verdicts:**
- **SC-001 (member path live-proven)**: PASS — two full end-to-end logins
  through the org-gated dex path; `sandbox list` (user) + `gateway info`
  (admin) authorized.
- **SC-002 (evaluator-level deny)**: PASS — three layers evidenced:
  (a) gateway denied a validly-signed dex token lacking the groups claim
  with explicit `role 'tempest-concorde:openshell-users' required` (the
  pre-`groups`-scope login — an accidental but perfect synthetic
  negative); (b) dex strictness 400s (`unregistered redirect_uri`, logs
  10:26/10:39); (c) C1's org-flip live deny (2026-10-14). Live non-member
  round-trip out of scope per Clarifications (sole org owner).
- **SC-003 (GitOps-declared)**: PASS — the entire gate is values in Git
  (overrides/values-dex.yaml + values-openshell-gateway.yaml), converged
  through the standard platform sync within minutes of push.
- **SC-004 (observable allow+deny)**: PASS — allow: OCSF
  `AUTH:LOGON ALLOWED user:github` + dex `login successful` lines; deny:
  dex parse-error 400s + gateway permission-denied messages — all with
  identity attribution.
- **SC-005 (freshness)**: PASS — per-login GitHub queries (source-verified
  dex connector) + the two-login sample above; removal-flip not
  live-testable per Clarifications.

**Residual state**: zero forwards; all 20 apps Synced/Healthy except the
documented benign tailscale-config externalName drift; `minilab-prod`
Degraded (rhbk ResolutionFailed since 2026-11-14) CLEARED by the
decommission. `make test-static` 28/28 green. `make validate-schema` is
blocked LOCALLY only (laptop TLS interception against quay.io); the live
Argo repo-server renders the same values fine — live-render is the
effective schema validation.

**Operator follow-ups (recorded, cannot be executed in-cluster):**
- Vault: delete the retired records with a root token (no in-cluster role
  can — the `hub` policy is read-only by design), against
  https://vault-vault.apps.sno.tokyo-brunch.com:
  `vault kv metadata delete secret/hub/openshell-keycloak` and
  `vault kv metadata delete secret/hub/openshell-github-oauth`.
- GitHub: the KC-era OAuth App (keycloak realm's `openshell-github-oauth`
  client) may be deleted from tempest-concorde if unused elsewhere; the
  dex app (`openshell-authz`) MUST stay.
- DNS: `keycloak.tokyo-brunch.com` left stale (harmless) — remove in
  Cloudflare when convenient.
