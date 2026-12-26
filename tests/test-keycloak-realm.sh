#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Keycloak realm values guards (V-AUTH learnings, 2026-09-27):
#   - device flow is the headless fallback login path (realm-level and
#     client-level device-grant flags must stay on); the browser flow is live
#     (redirect_uri wildcard fix 2026-11-20) and guarded by the redirectUri
#     shape assertions below plus the live authorize-endpoint probe in
#     tests/test-openshell-auth-smoke.sh.
#   - Keycloak's hardcoded-role IdP mapper requires config key `role`;
#     `role.value` is silently ignored (observed on RHBK 26.6).
#   - openshell-admin must NEVER be granted via IdP mappers (any GitHub
#     account could log in) — operator assigns it manually post-first-login.
python3 - "$root" <<'EOF'
import os, sys, yaml, json

root = sys.argv[1]
fail = []
chk = lambda cond, msg: fail.append(msg) if not cond else None

# Realm JSON is nested YAML on the keycloak:* keys in overrides/values-keycloak.yaml.
kc = yaml.safe_load(open(os.path.join(root, "overrides/values-keycloak.yaml")))
realm = kc["keycloak"]["realms"][0]

chk(realm["realm"] == "openshell", "realm name must be 'openshell'")
chk(realm.get("enabled") is True, "realm must be enabled")
chk(realm.get("registrationAllowed") is False, "realm registrationAllowed must be false")
attrs = realm.get("attributes", {})
chk(attrs.get("oauth2DeviceAuthorizationGrantEnabled") == "true",
    "realm attributes.oauth2DeviceAuthorizationGrantEnabled must be 'true'")

# --- roles
role_names = [r["name"] for r in realm.get("roles", {}).get("realm", [])]
chk("openshell-admin" in role_names, "realm role openshell-admin missing")
chk("openshell-user" in role_names, "realm role openshell-user missing")

# --- client
client = next((c for c in realm.get("clients", []) if c.get("clientId") == "openshell-cli"), None)
chk(client is not None, "client openshell-cli missing")
if client:
    chk(client.get("publicClient") is True, "openshell-cli must be a public client")
    chk(client.get("standardFlowEnabled") is True, "openshell-cli standardFlowEnabled must be true")
    uris = client.get("redirectUris", [])
    chk(len(uris) >= 2, "openshell-cli redirectUris missing")
    for u in uris:
        chk(u.count("*") == 1 and u.endswith(":*"),
            f"openshell-cli redirectUri {u!r} must use exactly one trailing ':*' wildcard — "
            "RHBK 26.6 rejects mid-URI port wildcards (invalid_redirect_uri; root-caused 2026-11-20)")
        chk(u.startswith(("http://127.0.0.1:", "http://localhost:")),
            f"openshell-cli redirectUri {u!r} must be loopback-only (RFC 8252 native-app redirect)")
    chk(client.get("implicitFlowEnabled") is False, "openshell-cli implicitFlowEnabled must be false")
    chk(client.get("directAccessGrantsEnabled") is False,
        "openshell-cli directAccessGrantsEnabled must be false")
    cattrs = client.get("attributes", {})
    chk(cattrs.get("pkce.code.challenge.method") == "S256",
        "openshell-cli pkce.code.challenge.method must be S256")
    chk(cattrs.get("oauth2.device.authorization.grant.enabled") == "true",
        "openshell-cli oauth2.device.authorization.grant.enabled must be 'true' (device flow is the headless login path)")
    mappers = client.get("protocolMappers", [])
    aud = next((m for m in mappers if m.get("protocolMapper") == "oidc-audience-mapper"), None)
    chk(aud is not None, "openshell-cli audience protocol mapper missing")
    if aud:
        cfg = aud.get("config", {})
        chk(cfg.get("included.client.audience") == "openshell-cli",
            "audience mapper included.client.audience must be openshell-cli")
        chk(cfg.get("access.token.claim") == "true", "audience mapper must set access.token.claim")
        chk(cfg.get("id.token.claim") == "false", "audience mapper id.token.claim must be false")

# --- IdP federation
idps = realm.get("identityProviders", [])
gh = next((i for i in idps if i.get("alias") == "github"), None)
chk(gh is not None, "github identityProvider missing")
if gh:
    chk(gh.get("providerId") == "github", "github IdP providerId drifted")
    chk(gh.get("enabled") is True, "github IdP must be enabled")
    cfg = gh.get("config", {})
    cid, csec = cfg.get("clientId", ""), cfg.get("clientSecret", "")
    chk(cid == "${GITHUB_CLIENT_ID}", "github clientId must remain the ${GITHUB_CLIENT_ID} placeholder")
    chk(csec == "${GITHUB_CLIENT_SECRET}", "github clientSecret must remain the ${GITHUB_CLIENT_SECRET} placeholder")

# --- IdP role mappers (the silent-ignore trap: key must be `role`)
all_text = json.dumps(realm)
mappers = realm.get("identityProviderMappers", [])
chk(len(mappers) >= 1, "expected at least one identityProviderMapper")
for m in mappers:
    mcfg = m.get("config", {})
    if "role.value" in mcfg:
        fail.append("identityProviderMapper uses config key 'role.value' — Keycloak ignores it; use 'role'")
    if "role" in mcfg:
        chk(mcfg["role"] == "openshell-user",
            f"hardcoded IdP mapper '{m.get('name')}' must grant openshell-user, got {mcfg['role']!r}")
chk('"openshell-admin"' not in json.dumps(mappers),
    "openshell-admin must never appear in IdP mapper config (manual grant only)")

# --- gateway-side OIDC consistency (cross-file; 013 Commit B: issuer is dex)
gw = yaml.safe_load(open(os.path.join(root, "overrides/values-openshell-gateway.yaml")))
oidc = gw["server"]["oidc"]
chk(oidc["issuer"].startswith("https://dex."),
    f"gateway oidc.issuer must point at dex (013 Commit B), got {oidc['issuer']!r}")
dx = yaml.safe_load(open(os.path.join(root, "overrides/values-dex.yaml")))
chk(oidc["issuer"] == dx["config"]["issuer"],
    "gateway oidc.issuer must equal dex config issuer")
chk(oidc.get("audience") == "openshell-cli",
    "gateway oidc.audience must equal openshell-cli (dex staticClient id)")
chk(oidc.get("rolesClaim") == "groups",
    "gateway oidc.rolesClaim must be groups (dex github connector org:team)")
chk(oidc.get("adminRole") == "tempest-concorde:openshell-admins",
    f"gateway oidc.adminRole must be the dex group tempest-concorde:openshell-admins, got {oidc.get('adminRole')!r}")
chk(oidc.get("userRole") == "tempest-concorde:openshell-users",
    f"gateway oidc.userRole must be the dex group tempest-concorde:openshell-users, got {oidc.get('userRole')!r}")

if fail:
    for f in fail:
        print(f, file=sys.stderr)
    sys.exit(1)
print("keycloak realm guard validation passed")
EOF
