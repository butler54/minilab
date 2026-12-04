#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Feature 015 static gate: tailscale operator install contract (FR-015).
#   a) values-prod.yaml: namespace + both applications, exact chart pin
#      stated once, digest recorded alongside
#   b) overrides/values-tailscale.yaml: ghcr mirrors, XDG_CONFIG_HOME fix,
#      pinned requests, defaultProxyClass, noauth API proxy, oauth unset
#   c) charts/tailscale-config: SCC subject is EXACTLY the proxies SA,
#      caps/volume allow-list, ExternalSecret key mapping
#   d) no vendored upstream chart content
#   e) staged flags match $STAGE (A: both false — commit A; B: both true +
#      device-plugin digest pin — commit B)
STAGE="${STAGE:-A}" python3 - "$root" <<'EOF'
import os, sys, yaml

root = sys.argv[1]
stage = os.environ.get("STAGE", "A")
fail = []

def chk(cond, msg):
    if not cond:
        fail.append(msg)

raw_prod = open(f"{root}/values-prod.yaml").read()
prod = yaml.safe_load(raw_prod)["clusterGroup"]

# --- a) values-prod.yaml -------------------------------------------------
apps = prod["applications"]
ns = prod["namespaces"]
chk("tailscale" in ns, "clusterGroup.namespaces must contain 'tailscale'")

ts = apps.get("tailscale") or {}
chk(ts.get("repoURL") == "https://pkgs.tailscale.com/helmcharts", "tailscale app repoURL must be the upstream helm repo")
chk(ts.get("chart") == "tailscale-operator", "tailscale app chart must be tailscale-operator")
chk(ts.get("chartVersion") == "1.104.7", "tailscale app chartVersion must be exactly 1.104.7 (research.md R1)")
chk(ts.get("namespace") == "tailscale", "tailscale app namespace must be tailscale")
chk(ts.get("extraValueFiles") == ["/overrides/values-tailscale.yaml"], "tailscale app extraValueFiles must be [overrides/values-tailscale.yaml]")
chk(raw_prod.count("1.104.7") == 1, "chart version 1.104.7 must appear exactly once in values-prod.yaml (specs/007 single source of truth)")
chk("55d1df3c16b2ac1871908b78f37b4c341b963b3bb626ab1c18ed48b69620ef8b" in raw_prod,
    "chart digest 55d1df3c... must be recorded next to the tailscale app entry (specs/007 rule 3)")

tsc = apps.get("tailscale-config") or {}
chk(tsc.get("path") == "charts/tailscale-config", "tailscale-config app path must be charts/tailscale-config")
chk(tsc.get("namespace") == "tailscale", "tailscale-config app namespace must be tailscale")

# --- b) overrides/values-tailscale.yaml ----------------------------------
ov = yaml.safe_load(open(f"{root}/overrides/values-tailscale.yaml"))
oc = ov.get("operatorConfig") or {}
chk(oc.get("image", {}).get("repository") == "ghcr.io/tailscale/k8s-operator",
    "operatorConfig.image.repository must be the ghcr mirror")
env = {e.get("name"): e.get("value") for e in oc.get("extraEnv") or []}
chk(env.get("XDG_CONFIG_HOME") == "/tmp",
    "operatorConfig.extraEnv must set XDG_CONFIG_HOME=/tmp (upstream #10638 fix — keeps operator under restricted-v3)")
chk(oc.get("resources", {}).get("requests") == {"cpu": "50m", "memory": "192Mi"},
    "operatorConfig.resources.requests must be pinned to 50m/192Mi (SC-004 CPU budget)")
chk("oauth" not in oc, "operatorConfig.oauth must stay unset (Secret operator-oauth via ExternalSecret, never Helm values)")
pc = ov.get("proxyConfig") or {}
chk(pc.get("image", {}).get("repository") == "ghcr.io/tailscale/tailscale", "proxyConfig.image.repository must be the ghcr mirror")
chk(pc.get("defaultProxyClass") == "openshift", "proxyConfig.defaultProxyClass must be 'openshift' (pattern-owned ProxyClass)")
chk(ov.get("apiServerProxyConfig", {}).get("mode") == "noauth", "apiServerProxyConfig.mode must be noauth (credential-transparent proxy)")

# --- c) pattern chart (rendered like test-dex-values.sh) ------------------
cv = yaml.safe_load(open(f"{root}/charts/tailscale-config/values.yaml"))
import subprocess
cmd = ["helm", "template", "tailscale-config", os.path.join(root, "charts", "tailscale-config"),
       "--namespace", "tailscale"]
try:
    out = subprocess.run(cmd, capture_output=True, text=True, check=True)
    rendered = out.stdout
except subprocess.CalledProcessError as e:
    rendered = ""
    chk(False, f"helm template tailscale-config failed: {e.stderr.strip()[:400]}")

docs = [d for d in yaml.safe_load_all(rendered) if d]
by_kind = {}
for d in docs:
    by_kind.setdefault(d["kind"], []).append(d)

scc_obj = (by_kind.get("SecurityContextConstraints") or [{}])[0]
chk(scc_obj.get("metadata", {}).get("name") == "tailscale-proxy", "SCC name must be tailscale-proxy")
chk(sorted(scc_obj.get("allowedCapabilities") or []) == ["NET_ADMIN", "NET_RAW"],
    "SCC allowedCapabilities must be exactly [NET_ADMIN, NET_RAW]")
chk("hostPath" not in (scc_obj.get("volumes") or []), "SCC volumes must NOT include hostPath")
chk(scc_obj.get("seccompProfiles") == ["runtime/default"], "SCC seccompProfiles must be [runtime/default]")

role = (by_kind.get("ClusterRole") or [{}])[0]
rules = role.get("rules") or []
chk(len(rules) == 1 and rules[0].get("resourceNames") == ["tailscale-proxy"] and rules[0].get("verbs") == ["use"],
    "ClusterRole must grant exactly 'use' on SCC tailscale-proxy by resourceNames")

rbs = by_kind.get("RoleBinding") or []
chk(len(rbs) == 1, "exactly one RoleBinding must render (SCC grant)")
if rbs:
    subjects = rbs[0].get("subjects") or []
    chk(len(subjects) == 1 and subjects[0].get("kind") == "ServiceAccount"
        and subjects[0].get("name") == "proxies" and subjects[0].get("namespace") == "tailscale",
        "SCC RoleBinding subject must be EXACTLY one ServiceAccount 'proxies' in ns 'tailscale' (no other SA may use the SCC)")

es_docs = by_kind.get("ExternalSecret") or []
chk(len(es_docs) == 1, "exactly one ExternalSecret must render (operator-oauth)")
if es_docs:
    es_yaml = es_docs[0]
    data = {d["secretKey"]: d["remoteRef"]["property"] for d in es_yaml["spec"]["data"]}
    chk(es_yaml["spec"]["target"]["name"] == "operator-oauth", "ExternalSecret target Secret must be named operator-oauth (chart default)")
    chk(data == {"client_id": "client-id", "client_secret": "client-secret"},
        "ExternalSecret must map client-id->client_id and client-secret->client_secret (chart reads /oauth/*)")
    chk(es_yaml["spec"]["data"][0]["remoteRef"]["key"] == "secret/data/hub/tailscale-oauth",
        "ExternalSecret remoteRef key must be secret/data/hub/tailscale-oauth")

# --- d) no vendored upstream chart content --------------------------------
chk(not os.path.isdir(f"{root}/charts/tailscale-operator"),
    "no vendored upstream chart dir charts/tailscale-operator (specs/007 FR-001)")
for dirpath, dirnames, filenames in os.walk(f"{root}/charts"):
    chk(not any(f.endswith(".tgz") for f in filenames), f"no packaged chart archives under {dirpath} (specs/007 FR-001)")

# --- e) staged flags ------------------------------------------------------
pe = (cv.get("proxyClass") or {}).get("enabled")
de = (cv.get("devicePlugin") or {}).get("enabled")
if stage == "A":
    chk(pe is False and de is False, "STAGE=A: proxyClass.enabled and devicePlugin.enabled must both be false (commit A)")
else:
    chk(pe is True and de is True, "STAGE=B: proxyClass.enabled and devicePlugin.enabled must both be true (commit B)")
dp = cv.get("devicePlugin") or {}
chk(dp.get("image", {}).get("digest", "").startswith("sha256:"),
    "devicePlugin.image.digest must be pinned (docker.io only, no semver tags — research.md R4)")
chk(dp.get("tunCount", 0) >= 4, "devicePlugin.tunCount must be >= 4 (upstream default 1 would cap concurrent proxies)")

# --- f) secret template entry ---------------------------------------------
tmpl = open(f"{root}/values-secret.yaml.template").read()
chk("name: tailscale-oauth" in tmpl and "client-id" in tmpl and "client-secret" in tmpl,
    "values-secret.yaml.template must carry the tailscale-oauth entry with client-id/client-secret fields")

if fail:
    print(f"FAIL ({stage}):")
    for f in fail:
        print(f"  - {f}")
    sys.exit(1)
print(f"OK: tailscale values contract holds (STAGE={stage})")
EOF
