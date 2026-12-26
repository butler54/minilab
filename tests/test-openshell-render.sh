#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Facile prova: after the 007 refactor, upstream charts render at values root
# from external sources, so render-based asserts become merged-values asserts
# over the dial file + per-app override files (contracts/values-layout-contract.md).
python3 - "$root" <<'EOF'
import os, sys, yaml

root = sys.argv[1]
fail = []
load = lambda rel: yaml.safe_load(open(os.path.join(root, rel)))

wg  = load("values-global.yaml")["global"]
dials = load("overrides/values-openshell.yaml")["global"]["openshell"]
gw  = load("overrides/values-openshell-gateway.yaml")
zt  = load("overrides/values-ztwim.yaml")
cm  = load("overrides/values-certmanager.yaml")

zone = wg.get("dnsZone")
host = dials.get("gatewayHostname")
issuer = dials.get("issuer")
trust = dials.get("trustDomain") or zone
ztwim_on = bool(dials.get("ztwim", {}).get("enabled", False))

chk = lambda cond, msg: fail.append(msg) if not cond else None

# dial ⇄ override consistency (contract map)
chk(gw["openshiftRoute"]["host"] == host, "gateway override openshiftRoute.host != gatewayHostname")
chk(gw["certManager"]["serverDnsNames"][0] == host, "serverDnsNames[0] != gatewayHostname")
chk(gw["certManager"]["serverIssuerRef"]["name"] == "acme", "serverIssuerRef.name must be constant 'acme' (007 D5)")

acme = cm["certmgrOperator"]["issuers"][0]["acme"]
expected_server = "https://acme-staging-v02.api.letsencrypt.org/directory" if issuer == "staging" else "https://acme-v02.api.letsencrypt.org/directory"
chk(acme["server"] == expected_server, f"acme.server must track issuer={issuer}: expected {expected_server}")
chk(acme["privateKeySecretRef"]["name"] == f"letsencrypt-{issuer}-account-key", "acme account-key secret must track issuer dial")
chk(acme["email"] == wg.get("acmeEmail"), "acme.email != global.acmeEmail")
chk(acme["solvers"][0]["selector"]["dnsZones"][0] == zone, "acme dnsZones[0] != global.dnsZone")
api_ref = acme["solvers"][0]["dns01"]["cloudflare"]["apiTokenSecretRef"]
chk(api_ref.get("name") == "cloudflare-api-token" and api_ref.get("key") == "api-token", "cloudflare apiTokenSecretRef wrong")

spiffe = gw["server"]["providerTokenGrants"]["spiffe"]["enabled"]
chk(spiffe == ztwim_on, f"spiffe.enabled ({spiffe}) must track ztwim.enabled ({ztwim_on})")

chk(zt["spire"]["trustDomain"] == trust, "spire.trustDomain != openshell.trustDomain-or-dnsZone")

# NVIDIA static pins (carried from 006 D4/D10, migrated to 0.1.x schema)
server = gw["server"]
OSC_VER = "0.1.9"
chk(server.get("telemetryEnabled") is False, "telemetry must be off")
chk(server.get("disableTls") is False, "disableTls required false for passthrough Route")
chk((server.get("credentialStorage") or {}).get("existingSecret") == "openshell-kek", "KEK existingSecret name drifted")
theirs = gw.get("sandbox", {}).get("image", {})
chk(str(theirs.get("digest", "")).startswith("sha256:"), "sandbox.image.digest must be digest-pinned")
for comp in ("gateway", "supervisor", "sandboxRuntime"):
    chk((gw.get(comp) or {}).get("image", {}).get("tag") == OSC_VER, f"{comp}.image.tag must equal {OSC_VER}")
chk((server.get("tls") or {}).get("enableMtls") is False, "tls.enableMtls must be false for OIDC-bearer-only listeners")
oidc = server.get("oidc", {})
# 013 Commit B (2026-12-26): gateway issuer is dex (org-gated), not Keycloak.
_ov = yaml.safe_load(open(f"{root}/overrides/values-openshell-gateway.yaml"))
_oidc = _ov.get("server", {}).get("oidc", {})
chk(oidc.get("issuer") == _oidc.get("issuer"), "rendered oidc.issuer must equal the gateway override issuer (dex)")
chk(oidc.get("issuer", "").startswith("https://dex."), "oidc.issuer must point at the dex IdP (013 Commit B)")
chk(oidc.get("audience") == "openshell-cli", "oidc.audience drifted")
chk(oidc.get("rolesClaim") == "groups", "oidc.rolesClaim must be groups (dex github connector emits org:team)")
chk(oidc.get("userRole") == "tempest-concorde:openshell-users", "oidc.userRole must be tempest-concorde:openshell-users")
chk(oidc.get("adminRole") == "tempest-concorde:openshell-admins", "oidc.adminRole must be tempest-concorde:openshell-admins")
# dex consistency with gateway issuer (replaces the KC realm check; KC is
# decommissioned after the C3 gate — see specs/013-github-org-authz/)
_dx = yaml.safe_load(open(f"{root}/overrides/values-dex.yaml"))
chk(_dx.get("config", {}).get("issuer") == oidc.get("issuer"), "dex issuer must match gateway oidc.issuer")
chk(_dx.get("replicaCount", 0) >= 1, "dex must run (replicaCount >= 1) once the gateway depends on it")
chk(gw.get("agentSandbox", {}).get("preflight", {}).get("enabled") is False, "agentSandbox preflight must be disabled for GitOps rendering")
chk(isinstance(gw.get("podSecurityContext"), dict) and gw["podSecurityContext"].get("fsGroup") is None, "fsGroup must be explicitly null")
chk(isinstance(gw.get("securityContext"), dict) and gw["securityContext"].get("runAsUser") is None, "runAsUser must be explicitly null")
chk(gw.get("openshiftRoute", {}).get("enabled") is True, "openshiftRoute.enabled required")
chk(gw.get("certManager", {}).get("enabled") is True, "certManager.enabled required")

# agent-sandbox: downstream Red Hat build via OLM subscription (upstream helm
# chart retired — see docs/openshell-fence-delete-investigation.md appendix)
prod = load("values-prod.yaml")["clusterGroup"]
asub = (prod.get("subscriptions") or {}).get("agent-sandbox", {})
chk(asub.get("name") == "agent-sandbox-operator", "subscriptions.agent-sandbox.name must be agent-sandbox-operator")
chk(asub.get("namespace") == "agent-sandbox-system", "subscriptions.agent-sandbox.namespace must be agent-sandbox-system")
chk(asub.get("channel") == "preview-0.9", "subscriptions.agent-sandbox.channel must be preview-0.9")
chk(asub.get("installPlanApproval") == "Automatic", "subscriptions.agent-sandbox.installPlanApproval must be Automatic")
chk((prod.get("namespaces") or {}).get("agent-sandbox-system", {}).get("operatorGroup") is True, "namespaces.agent-sandbox-system must declare operatorGroup")
chk("agent-sandbox" not in (prod.get("applications") or {}), "applications.agent-sandbox (upstream helm) must be gone")

# Demo assets drift guards (008-opencode-sandbox-demo)
import json as _json
demo_cfg_path = os.path.join(root, "deploy/openshell/demo/opencode-matilda.json")
if os.path.exists(demo_cfg_path):
    demo_cfg = _json.load(open(demo_cfg_path))
    prov = demo_cfg.get("provider", {}).get("matilda", {})
    chk(prov.get("options", {}).get("apiKey") == "{env:MATILDA_API_KEY}",
        "demo config apiKey must remain the {env:MATILDA_API_KEY} placeholder")
    hosts = set()
    for p in demo_cfg.get("provider", {}).values():
        bu = (p.get("options") or {}).get("baseURL", "")
        if bu:
            hosts.add(bu.split("/")[2])
    chk(hosts <= {"matilda.maincode.com"}, f"demo config must only reference matilda.maincode.com, got {hosts}")
else:
    fail.append("deploy/openshell/demo/opencode-matilda.json missing (008 feature asset)")
pol = load("charts/openshell-policy/policies/sample-matilda-demo.yaml")
nps = pol.get("network_policies") or {}
for rl, rule in nps.items():
    chk(bool(rule.get("binaries")), f"matilda policy rule {rl} must list binaries (require_binary_identity)")
    for ep in rule.get("endpoints", []):
        chk(ep.get("protocol") == "rest", f"matilda policy rule {rl} endpoint must set protocol: rest (credentialed)")

# Default-ingress wildcard plumbing (root cause 2026-09-27: IngressController
# had no defaultCertificate → *.apps served the operator self-signed cert)
aw = open(os.path.join(root, "charts/cert-manager-config/templates/apps-wildcard-certificate.yaml")).read()
awv = load("charts/cert-manager-config/values.yaml")["appsWildcard"]
ic = open(os.path.join(root, "charts/cert-manager-config/templates/ingresscontroller-default-cert.yaml")).read()
zone = wg.get("dnsZone")
chk("namespace: openshift-ingress" in aw, "apps-wildcard Certificate must land in openshift-ingress")
chk(awv["domain"].endswith(zone) and awv["domain"].startswith("apps."), "appsWildcard.domain must be apps.*.<dnsZone>")
chk('printf "*.%s"' in aw, "apps-wildcard Certificate must wildcard the configured apps domain")
chk('name: acme' in aw or "issuerRef" in aw, "apps-wildcard Certificate must reference the acme ClusterIssuer")
chk("ServerSideApply=true" in ic, "IngressController manifest must be ServerSideApply (partial spec management)")
chk("defaultCertificate" in ic, "IngressController manifest must set spec.defaultCertificate")

if fail:
    for f in fail:
        print(f, file=sys.stderr)
    sys.exit(1)
print("openshell render (merged-values) validation passed")
EOF
