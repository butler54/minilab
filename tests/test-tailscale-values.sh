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
#   e) staged flags are self-consistent with the rendered chart: the commit
#      stage is DERIVED from charts/tailscale-config/values.yaml (both false
#      = commit A; both true = commit B); $STAGE optionally pins the expected
#      stage and fails on mismatch
STAGE="${STAGE:-auto}" python3 - "$root" <<'EOF'
import os, sys, yaml, base64

root = sys.argv[1]
stage = os.environ.get("STAGE", "auto")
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

# --- stage derivation (from the committed flags) ---------------------------
cv = yaml.safe_load(open(f"{root}/charts/tailscale-config/values.yaml"))
pe = (cv.get("proxyClass") or {}).get("enabled")
de = (cv.get("devicePlugin") or {}).get("enabled")
chk(pe is not None and de is not None, "proxyClass.enabled and devicePlugin.enabled must both be set")
chk(pe == de, "staging flags must move together (mixed state is not a valid commit stage)")
derived = "B" if pe else "A"
if stage == "auto":
    stage = derived
else:
    chk(stage == derived,
        f"STAGE={stage} pinned but values.yaml encodes stage {derived} (flags must match the commit being validated)")

# --- c) pattern chart (rendered like test-dex-values.sh) ------------------
for tpl in ("proxyclass.yaml", "device-plugin.yaml", "egress.yaml", "machineconfig-tun.yaml"):
    chk(os.path.isfile(f"{root}/charts/tailscale-config/templates/{tpl}"),
        f"charts/tailscale-config/templates/{tpl} must exist (commit B templates)")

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

if stage == "A":
    chk("ProxyClass" not in by_kind, "STAGE=A: ProxyClass must NOT render (commit A — gated off)")
    chk("DaemonSet" not in by_kind, "STAGE=A: device-plugin DaemonSet must NOT render (commit A — gated off)")
else:
    pcs = by_kind.get("ProxyClass") or []
    chk(len(pcs) == 1 and pcs[0]["metadata"]["name"] == "openshift",
        "STAGE=B: exactly one ProxyClass named 'openshift' must render")
    if pcs:
        ts = (((pcs[0].get("spec") or {}).get("statefulSet") or {}).get("pod") or {}).get("tailscaleContainer") or {}
        scx = ts.get("securityContext") or {}
        chk(sorted(scx.get("capabilities", {}).get("add") or []) == ["NET_ADMIN", "NET_RAW"],
            "ProxyClass must add exactly [NET_ADMIN, NET_RAW]")
        chk(scx.get("capabilities", {}).get("drop") == ["ALL"], "ProxyClass must drop ALL caps")
        chk(scx.get("allowPrivilegeEscalation") is False, "ProxyClass must set allowPrivilegeEscalation false")
        chk(scx.get("seccompProfile", {}).get("type") == "RuntimeDefault", "ProxyClass must set RuntimeDefault seccomp")
        chk((ts.get("resources") or {}).get("limits", {}).get("squat.ai/tun") == "1",
            "ProxyClass must limit squat.ai/tun to 1 (device slot)")
        chk("privileged" not in scx, "ProxyClass main container must NOT be privileged")

    dss = by_kind.get("DaemonSet") or []
    chk(len(dss) == 1, "STAGE=B: exactly one device-plugin DaemonSet must render")
    if dss:
        c = dss[0]["spec"]["template"]["spec"]["containers"][0]
        chk("sha256:6fd8023741b24c0302a97153605ff77f4d55535a4b5a8b0c8502b208e8310525" in c.get("image", ""),
            "device plugin image must carry the pinned index digest")
        chk("--domain=squat.ai" in c.get("args", []), "device plugin must run with --domain=squat.ai (not the devic.es default)")
        chk(any(f'"count":{cv.get("devicePlugin", {}).get("tunCount", 0)}' in a for a in c.get("args", [])),
            "device plugin tun group count must match devicePlugin.tunCount")
        chk(c.get("securityContext", {}).get("capabilities", {}).get("drop") == ["ALL"],
            "device plugin container must drop ALL caps")
    dsc = by_kind.get("SecurityContextConstraints") or []
    dp_scc = [s for s in dsc if s["metadata"]["name"] == "tailscale-device-plugin"]
    chk(len(dp_scc) == 1, "STAGE=B: SCC tailscale-device-plugin must render")
    if dp_scc:
        chk(dp_scc[0].get("allowPrivilegedContainer") is False, "device-plugin SCC must NOT allow privileged containers")
        chk(dp_scc[0].get("allowHostDirVolumePlugin") is True,
            "device-plugin SCC must set allowHostDirVolumePlugin true (OCP 5.0 strips hostPath from .volumes otherwise — G2 live-learned)")
        chk((((dp_scc[0].get("seLinuxContext") or {}).get("seLinuxOptions")) or {}).get("type") == "spc_t",
            "device-plugin SCC must use SELinux type spc_t (kubelet socket dial needs it; privileged-free — G2 live-learned)")
        chk("hostPath" in (dp_scc[0].get("volumes") or []), "device-plugin SCC must allow hostPath volumes")

scc_obj = [s for s in by_kind.get("SecurityContextConstraints") or [] if s["metadata"]["name"] == "tailscale-proxy"]
chk(len(scc_obj) == 1, "SCC tailscale-proxy must render in both stages")
scc_obj = scc_obj[0] if scc_obj else {}
chk(scc_obj.get("allowedCapabilities") and sorted(scc_obj.get("allowedCapabilities")) == ["NET_ADMIN", "NET_RAW"],
    "SCC allowedCapabilities must be exactly [NET_ADMIN, NET_RAW]")
chk("hostPath" not in (scc_obj.get("volumes") or []), "SCC volumes must NOT include hostPath")
chk(scc_obj.get("seccompProfiles") == ["runtime/default"], "SCC seccompProfiles must be [runtime/default]")

roles = [r for r in by_kind.get("ClusterRole") or [] if r["metadata"]["name"] == "tailscale-proxy-scc"]
rules = roles[0].get("rules") or [] if roles else []
chk(len(rules) == 1 and rules[0].get("resourceNames") == ["tailscale-proxy"] and rules[0].get("verbs") == ["use"],
    "ClusterRole must grant exactly 'use' on SCC tailscale-proxy by resourceNames")

rbs = [r for r in by_kind.get("RoleBinding") or [] if r["metadata"]["name"] == "tailscale-proxy-scc"]
chk(len(rbs) == 1, "RoleBinding tailscale-proxy-scc must render in both stages")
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
dp = cv.get("devicePlugin") or {}
chk(dp.get("image", {}).get("digest", "").startswith("sha256:"),
    "devicePlugin.image.digest must be pinned (docker.io only, no semver tags — research.md R4)")
chk(dp.get("tunCount", 0) >= 4, "devicePlugin.tunCount must be >= 4 (upstream default 1 would cap concurrent proxies)")

# --- g) egress usage objects (one entry per tailnet target) ---------------
egress = [e for e in by_kind.get("Service") or [] if e.get("spec", {}).get("type") == "ExternalName"]
for e in egress:
    ann = e["metadata"].get("annotations") or {}
    chk(ann.get("tailscale.com/tailnet-fqdn"), f"egress Service {e['metadata']['name']} must set tailscale.com/tailnet-fqdn")
    chk(ann.get("tailscale.com/tags", "").startswith("tag:"), f"egress Service {e['metadata']['name']} must carry a per-target tag")
ev = cv.get("egress") or {}
chk(len(ev.get("targets") or []) <= 6, "egress targets must stay within the tun pool budget (capacity review required beyond 6)")
for t in ev.get("targets") or []:
    match = [e for e in egress if e["metadata"]["name"] == t["name"] and e["metadata"]["namespace"] == t["namespace"]]
    chk(len(match) == 1, f"egress target {t['name']} must render exactly one ExternalName Service in ns {t['namespace']}")
    if match:
        sports = match[0]["spec"].get("ports") or []
        chk(sorted(p["port"] for p in sports) == sorted(t.get("ports") or []), f"egress Service {t['name']} ports must be {t.get('ports')}")
        chk(all(p.get("name") for p in sports), f"egress Service {t['name']} ports must be named (k8s requires names for multi-port Services)")
    nps = [n for n in by_kind.get("NetworkPolicy") or [] if n["metadata"]["name"] == f"egress-proxy-{t['name']}"]
    chk(len(nps) == 1, f"egress target {t['name']} must render its netpol egress-proxy-{t['name']}")
    if nps:
        sel = (nps[0]["spec"].get("podSelector") or {}).get("matchLabels") or {}
        chk(sel.get("tailscale.com/parent-resource") == t["name"] and sel.get("tailscale.com/parent-resource-ns") == t["namespace"],
            f"netpol for {t['name']} must select the proxy by parent-resource labels")
        chk("ports" not in nps[0]["spec"]["ingress"][0],
            f"netpol for {t['name']} must not restrict ports (owner decision 2026-12-04: all ports, refine later)")
        # Feature 016: explicit namespace allow-list (was a single
        # allowedNamespace string; list since the monitoring stack scrapes
        # through the egress path). The rendered peer set must match the
        # values list EXACTLY — no extra peers, none missing.
        peers = sorted((p.get("namespaceSelector") or {}).get("matchLabels", {}).get("kubernetes.io/metadata.name")
                       for p in nps[0]["spec"]["ingress"][0]["from"])
        chk(peers == sorted(t["allowedNamespaces"]),
            f"netpol for {t['name']} must allow-list exactly {sorted(t['allowedNamespaces'])}, got {peers}")
        chk(all(p.get("namespaceSelector") for p in nps[0]["spec"]["ingress"][0]["from"]),
            f"netpol for {t['name']} peers must all be namespaceSelectors (no pod/IP peers)")

# --- g.5) cross-contract pairing (feature 016, contracts §3): every committed
# tailnetTargets entry must reference an egress target whose netpol
# allow-list includes the monitoring stack namespace. Runtime failure mode
# if violated: the ScrapeConfig renders but every scrape times out.
try:
    obs = yaml.safe_load(open(f"{root}/overrides/values-observability.yaml"))["global"]["observability"]
    stack_ns = obs.get("stackNamespace", "minilab-observability")
    eg_by_svc = {t["name"]: t for t in ev.get("targets") or []}
    for tt in obs.get("tailnetTargets") or []:
        svc = (tt.get("serviceRef") or {}).get("name")
        ns = (tt.get("serviceRef") or {}).get("namespace")
        chk(svc in eg_by_svc,
            f"tailnetTarget {tt.get('name')!r} references egress service {svc!r} which has no egress target")
        if svc in eg_by_svc:
            chk(stack_ns in (eg_by_svc[svc].get("allowedNamespaces") or []),
                f"tailnetTarget {tt.get('name')!r}: egress target {svc!r} must allow-list the stack namespace {stack_ns!r}")
            chk(eg_by_svc[svc].get("namespace") == ns,
                f"tailnetTarget {tt.get('name')!r}: serviceRef.namespace {ns!r} != egress consumer ns {eg_by_svc[svc].get('namespace')!r}")
            chk(int(tt.get("port", 0)) in (eg_by_svc[svc].get("ports") or []),
                f"tailnetTarget {tt.get('name')!r}: port {tt.get('port')} is not exposed by egress service {svc!r}")
except FileNotFoundError:
    chk(False, "overrides/values-observability.yaml missing — cannot check tailnetTargets/egress pairing")

# --- h) host kernel-module MachineConfig (tun reboot-persistence fix) ------
mcs = by_kind.get("MachineConfig") or []
if stage == "A":
    chk(not mcs, "STAGE=A: host kernel-module MachineConfig must NOT render (devicePlugin-gated)")
else:
    chk(len(mcs) == 1, "STAGE=B: exactly one host kernel-module MachineConfig must render")
    if mcs:
        mc = mcs[0]
        chk(mc["metadata"]["name"] == "99-minilab-tailscale-modules",
            "MachineConfig must be named 99-minilab-tailscale-modules")
        chk((mc["metadata"].get("labels") or {}).get("machineconfiguration.openshift.io/role") == "master",
            "MachineConfig must target the master pool (the SNO)")
        storage = ((mc.get("spec") or {}).get("config") or {}).get("storage") or {}
        chk(not storage.get("directories"), "MachineConfig must not declare ignition directories (MCO irreconcilable)")
        files = storage.get("files") or []
        match = [f for f in files if f.get("path") == "/etc/modules-load.d/tailscale.conf"]
        chk(len(match) == 1, "MachineConfig must write exactly one /etc/modules-load.d/tailscale.conf file")
        if match:
            f = match[0]
            chk(f.get("mode") in (420, "420", 0o644, "0644"), "modules-load file mode must be 0644")
            chk(f.get("overwrite") is True, "modules-load file must set overwrite: true")
            src = (f.get("contents") or {}).get("source") or ""
            chk(src.startswith("data:text/plain;charset=utf-8;base64,"),
                "modules-load contents must be a base64 data URI")
            mods = []
            try:
                mods = base64.b64decode(src.split(",", 1)[1]).decode().split()
            except Exception:
                pass
            want = ["tun", "ip_tables", "iptable_filter", "iptable_nat",
                    "ip6_tables", "ip6table_filter", "ip6table_nat"]
            for m in want:
                chk(m in mods, f"modules-load config must include {m}")
            chk(all(m in want for m in mods), "modules-load config must contain only the intended modules")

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
