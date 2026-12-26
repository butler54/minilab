# Quickstart: 013 (Path B) validation gates

Sequential. ✍ marks recorded imperative actions (constitution §II). Evidence goes to `specs/013-github-org-authz/demo-log.md` (created at G0; one row per Commit phase).

**Batching:** LIVE steps after Commit B share the token-lifetime hazard (minilab#9 symptom is KC-side; post-cutover observe V4) — run within one login window where possible.

---

## G0 — baseline (static + live inventory)

`make test-static`; `./pattern.sh make validate-schema`; snapshot app table (`oc -n vp-gitops get applications`) and KC workloads into evidence log.

## G1 — GitHub-side prerequisites ✍ (user actions)

1. Org `tempest-concorde` teams (imperative; spec-assumption authorized): create **openshell-users** and **openshell-admins**; add butler54 to both.
2. GitHub OAuth App **`openshell-authz`** (org-owned): homepage `https://dex.tokyo-brunch.com`, callback `https://dex.tokyo-brunch.com/callback`; capture Client ID + new Client Secret.

## G2 — vault writes ✍ (recorded commands)

New record `secret/data/hub/openshell-dex`: `github-client-id`, `github-client-secret` (G1). (No KC-client secrets needed — dex staticClients' secret for the CLI public client is `null`/public; verify static client secret needs at implementation.)

## G3 — Commit A (inert dex)

Edits: `values-prod.yaml` (dex app), NEW `overrides/values-dex.yaml` (issuer, github connector orgs:[tempest-concorde + teams], staticClients incl. a throwaway TEST client), `tests/test-external-refs.sh` dex pin. Push; confirm app Synced+Healthy, pod Running, discovery doc 200. Record C1-able discovery evidence.

## G4 — dex-direct smoke (LIVE, no cluster commits)

Browser login via TEST staticClient from laptop (gateway untouched): confirm GitHub consent incl. **org authorization prompt** (one-time callback consent — record occurrence), dex token with groups claim `tempest-concorde:openshell-users` (+ admins), dex log allow-line. Then gate-flip proof ✍C1: commit orgs:`tempest-concorde-x` → login DENIED (record dex deny log + failure UX) → revert commit. (This flip is the primary deny-proof, same as plan A design.)

## G5 — Commit B (gateway cutover)

`overrides/values-openshell-gateway.yaml`: issuer→dex, rolesClaim→groups, userRole/adminRole→team claims, audience→`openshell-cli` (confirm V2 audience mapping). Push; sync; verify charts healthy.

## G6 — LIVE cutover proof (LIVE, ≤1 token-window cohort)

`openshell gateway logout k8s` (clear KC session) then:
1. `openshell gateway login k8s` (DEFAULT browser flow — **V1 checkpoint**: redirect must resolve via dex; wildcard-localhost-detect failure = STOP → revert G5, fall back to Path A residue per plan).
2. `openshell status -g k8s` Connected/Authenticated; `openshell sandbox list`; `openshell gateway info` (admin role path).
3. 15-min soak: no app drift/restarts; capture gateway JWT-validation logs.
Record everything → contracts C2/C3.

## G7 — decision gate + Commit C (KC decommission)

Only if C1–C3 all green: commit removal of `rh-keycloak`/`openshell-keycloak-config` app blocks (and any KC realm leftovers), push, sync; verify `keycloak-system` workloads terminate; delete postgres PVC ✍ (recorded); post-removal RE-LOGIN via gateway (this is the irreversibility tripwire — run immediately); note `keycloak.tokyo-brunch.com` DNS/ingress disposition ✍ (remove or leave-stale note). If anything fails: **stop; do not force**; record; recover via history (operator reinstall) before retrying.

## G8 — Commit D (hygiene+close)

Retire vault record `secret/data/hub/openshell-github-oauth` references (and record itself once nothing reads it ✍); update `docs/openshell-demo-opencode.md` (new login topology, dex gates, teams-as-roles, browser flow primary; device flow gone); zero-residual sweep (C6); evidence log closure table; close spec.

---

## Runlog 2026-12-26 — Commit B executed (T009/T010 PASS, Path A not needed)

**Commits** (direct to `main`, 013 delivery model): `e3f0e8b` (Commit A: dex
replicaCount 0→1), `38337e2` (Commit B: gateway issuer cutover + tests),
`c03b76c` + `6669fc5` (live-learned dex fixes, see below).

**C2 evidence (gateway cutover):**
- Live `openshell-config`: `issuer=https://dex.tokyo-brunch.com`,
  `roles_claim=groups`, `user_role=tempest-concorde:openshell-users`,
  `admin_role=tempest-concorde:openshell-admins`.
- Gateway pod restarted once to load the ConfigMap (chart has no config
  checksums — recorded imperative), came back Running/Ready.
- `openshell status -g minilab`: Connected / **Authenticated (OIDC)**.
- `openshell sandbox list -g minilab` (user role) OK; `openshell gateway
  info -g minilab` (admin role) OK — both team roles carried through.
- Token: `iss=https://dex.tokyo-brunch.com`, `aud=openshell-cli`,
  `groups=[tempest-concorde:openshell-admins tempest-concorde:openshell-users]`,
  refresh token present, ~9h access-token life (V4: vs KC's ~50-min churn).
- Gateway logs: `JWKS keys loaded count=2` (dex keys), OCSF
  `AUTH:LOGON ALLOWED user:github` on GetGatewayInfo.

**Live-learned fixes (all in Git + test-asserted):**
1. **Dex public-client redirect semantics** (the V1 risk, resolved): dex
   submits the device flow's redirect_uri as the RELATIVE `/device/callback`,
   and `validateRedirectURI` accepts it only for a public client with NO
   registered redirects. First attempt registered
   `https://dex.tokyo-brunch.com/device/callback` → exact-match-only mode →
   "Unregistered redirect_uri" AFTER GitHub auth succeeded. Fix: `redirectURIs: []`
   on `openshell-cli` — which ALSO re-enables RFC 8252 loopback callbacks, so
   the CLI browser flow works directly (the original wildcard-localhost fear
   never materialized). The speculative gateway-callback entry was removed
   (CLI binds localhost; the gateway hosts no OAuth callback — source-verified
   against openshell CLI `auth.rs`/`oidc_auth.rs`).
2. **The `groups` scope is mandatory**: first successful login authenticated
   but was denied everywhere — dex only queries GitHub teams (read:org) and
   attaches the org:team groups when the client requests the `groups` scope.
   CLI registration now: `--oidc-scopes "openid profile email offline_access
   groups"` (client-side metadata; noted in the gateway values comment).

**C1/C3 evidence:** dex strictness observed live — dex 400 "Unregistered
redirect_uri" on the pre-fix device attempts (logs 10:26/10:39), and the
anonymous probe suite in `tests/test-openshell-auth-smoke.sh` PASSes
(discovery/JWKS/device-flow liveness/loopback+device-callback acceptance/
token shape/anonymous-RPC denial). Org gate: dex `login successful` line
carries the team groups (deny path per C1's 2026-10-14 org-flip evidence —
same connector config, unchanged).

**Remaining:** T011 soak verdict, T012 freshness sample, G7/G8 (KC
decommission + hygiene) — gated on C3 GREEN.
