#!/usr/bin/env bash
# Live-auth smoke test for the OpenShell OIDC chain (dex + github org gate).
# Hostnames/issuer are derived from the repo values files, so drift between
# Git state and this test fails loudly.
#
#   make validate-openshell-live        (requires oc access + DNS to cluster)
#
# 013 Commit B (2026-12-26): the gateway issuer is dex. Keycloak-era probes
# are replaced. openshell-cli is a public client with an EMPTY redirect list
# (dex public-client semantics): dex MUST advertise the device flow and accept
# RFC 8252 loopback callbacks (CLI browser + device flows both work — T010
# live-learned). Final redirect validation fires after the GitHub leg, so
# non-registered URIs cannot be probed anonymously; those rejections are
# evidenced in dex logs + source (see NOTE below).
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GATEWAY_NAME="${OPENSHELL_GATEWAY_NAME:-minilab}"

read -r DEX_HOST ISSUER GW_HOST AUDIENCE USER_ROLE ADMIN_ROLE < <(python3 - "$root" <<'EOF'
import sys, yaml
root = sys.argv[1]
dx = yaml.safe_load(open(f"{root}/overrides/values-dex.yaml"))
gw = yaml.safe_load(open(f"{root}/overrides/values-openshell-gateway.yaml"))
oidc = gw["server"]["oidc"]
print(dx["config"]["issuer"].split("//", 1)[1], oidc["issuer"],
      gw["openshiftRoute"]["host"], oidc["audience"], oidc["userRole"], oidc["adminRole"])
EOF
) || { echo "failed to derive config from values files"; exit 1; }

fail=()
chk() { # chk <condition-result-0/1> <message>
  if [ "$1" -ne 0 ]; then fail+=("$2"); fi
}

# --- 1. discovery (dex)
DISC=$(curl -fsS --max-time 10 "https://${DEX_HOST}/.well-known/openid-configuration") \
  || fail+=("dex discovery endpoint unreachable")
if [ -n "${DISC:-}" ]; then
  python3 - "$DISC" "$ISSUER" <<'EOF' || fail+=("discovery doc issuer/device-endpoint assertion failed")
import sys, json
d = json.loads(sys.argv[1])
assert d["issuer"] == sys.argv[2], f"issuer {d['issuer']} != {sys.argv[2]}"
assert "device_authorization_endpoint" in d, "device_authorization_endpoint not advertised (CLI device flow would break)"
assert d.get("authorization_endpoint", "").startswith(sys.argv[2]), "authorization_endpoint not on the issuer origin"
EOF
fi

# --- 2. JWKS
JWKS_N=$(curl -fsS --max-time 10 "https://${DEX_HOST}/keys" | python3 -c "import sys,json;print(len(json.load(sys.stdin)['keys']))" 2>/dev/null || echo 0)
[ "$JWKS_N" -ge 1 ] || fail+=("JWKS endpoint returned no keys")

# --- 3. device-flow HTTP liveness (anonymous; the ONLY working CLI login path)
CC=$(python3 -c "import hashlib,base64;print(base64.urlsafe_b64encode(hashlib.sha256(b'regression-probe').digest()).decode().rstrip('='))")
DEV=$(curl -fsS --max-time 10 -X POST "https://${DEX_HOST}/device/code" \
      -d "client_id=openshell-cli" -d "scope=openid" -d "code_challenge=$CC" -d "code_challenge_method=S256" 2>/dev/null) \
  || fail+=("device authorization POST failed")
if [ -n "${DEV:-}" ]; then
  python3 - "$DEV" <<'EOF' || fail+=("device authorization response missing device_code/user_code/verification_uri")
import sys, json
d = json.loads(sys.argv[1])
for k in ("device_code", "user_code", "verification_uri"):
    assert k in d, f"missing {k}"
EOF
fi

# --- 4. redirect_uri semantics (T010 live-learned): openshell-cli is a public
# native client with an EMPTY redirect list, so dex allows RFC 8252 loopback
# callbacks (CLI browser flow) and the device flow's relative /device/callback,
# and REJECTS everything else (exact-match-only once any URI is registered).
RL_CODE=$(curl -s -o /dev/null -w "%{http_code}" --get "https://${DEX_HOST}/auth" \
  --data-urlencode response_type=code --data-urlencode client_id=openshell-cli \
  --data-urlencode "redirect_uri=http://localhost:54321/callback" \
  --data-urlencode scope=openid -d "code_challenge=$CC" -d "code_challenge_method=S256")
case "$RL_CODE" in
  302|303|200) echo "PASS: dex accepts loopback redirect_uri (RFC 8252 native client)" ;;
  *) fail+=("dex rejected loopback redirect_uri (HTTP $RL_CODE) — CLI browser flow broken") ;;
esac
RL_REL=$(curl -s -o /dev/null -w "%{http_code}" --get "https://${DEX_HOST}/auth" \
  --data-urlencode response_type=code --data-urlencode client_id=openshell-cli \
  --data-urlencode "redirect_uri=/device/callback" \
  --data-urlencode scope=openid -d "code_challenge=$CC" -d "code_challenge_method=S256")
case "$RL_REL" in
  302|303|200) echo "PASS: dex accepts the relative device-callback redirect_uri" ;;
  *) fail+=("dex rejected /device/callback (HTTP $RL_REL) — device flow broken") ;;
esac
# NOTE: a non-registered https redirect_uri cannot be probed anonymously —
# dex's 302 only forwards to the connector; final validation fires after the
# GitHub leg (observed live 2026-12-26: "unregistered redirect_uri" 400s in
# dex logs, requests 6fb52388/b3f7d36f). Source: server/authflow/request.go
# validateRedirectURI (public + empty list → loopback + device callback only).

# --- 5. TLS: publicly-trusted chain on both hosts, h2 on the gateway
for h in "$DEX_HOST" "$GW_HOST"; do
  ISS=$(echo | openssl s_client -connect "$h:443" -servername "$h" 2>/dev/null | openssl x509 -noout -issuer 2>/dev/null)
  echo "$ISS" | grep -q "Let's Encrypt" || fail+=("$h cert issuer not Let's Encrypt: ${ISS:-none}")
done
ALPN=$(echo | openssl s_client -alpn h2 -connect "$GW_HOST:443" -servername "$GW_HOST" 2>/dev/null | grep -i "alpn protocol" )
echo "$ALPN" | grep -qi "h2" || fail+=("gateway endpoint did not negotiate ALPN h2 (gRPC): $ALPN")

# --- 6. negative: protected RPC without token must be denied (Health is anonymous by design)
GC=$(curl -s --http2-prior-knowledge -X POST "https://${GW_HOST}/openshell.v1.OpenShell/GetGatewayInfo" \
     -H "content-type: application/grpc" -o /dev/null -w "%{http_code}|%{header_json}" 2>/dev/null || echo "000|")
case "$GC" in
  401*|*grpc-status\":\[\"7\"]*|*grpc-status\":\[\"16\"]*|*grpc-status\":\ \"7*|*grpc-status\":\ \"16*) : ;;
  000*) fail+=("GetGatewayInfo negative probe failed to connect") ;;
  *) fail+=("GetGatewayInfo without token was NOT denied: $GC") ;;
esac

# --- 7. stored-token shape (skip gracefully when not logged in)
TOK_FILE="$HOME/.config/openshell/gateways/${GATEWAY_NAME}/oidc_token.json"
if [ -f "$TOK_FILE" ]; then
  python3 - "$TOK_FILE" "$ISSUER" "$AUDIENCE" "$USER_ROLE" "$ADMIN_ROLE" <<'EOF' || fail+=("stored token shape assertion failed (see above)")
import sys, json, base64, time
d = json.load(open(sys.argv[1]))
p = d["access_token"].split('.')[1]; p += '=' * (-len(p) % 4)
pl = json.loads(base64.urlsafe_b64decode(p))
assert pl["iss"] == sys.argv[2], f"iss {pl['iss']} != {sys.argv[2]}"
aud = pl.get("aud", []); aud = [aud] if isinstance(aud, str) else aud
assert sys.argv[3] in aud, f"aud {aud} missing {sys.argv[3]}"
groups = pl.get("groups", [])
assert sys.argv[4] in groups, f"groups {groups} missing {sys.argv[4]} — org/team gate regression?"
if sys.argv[5] in groups:
    print("note: token carries the admin team group", file=sys.stderr)
if pl.get("exp", 0) < time.time():
    print("warning: stored token is expired (refresh with: openshell gateway login)", file=sys.stderr)
EOF
else
  echo "skip: no stored token at $TOK_FILE (login with: OPENSHELL_NO_BROWSER=1 openshell gateway login ${GATEWAY_NAME})"
fi

if [ "${#fail[@]}" -gt 0 ]; then
  printf 'FAIL: %s\n' "${fail[@]}" >&2
  exit 1
fi
echo "openshell live-auth smoke validation passed"
