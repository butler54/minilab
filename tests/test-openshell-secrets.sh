#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Contract: specs/006-openshell-gitops-install/contracts/secrets-contract.md
# 1. Every ExternalSecret remoteRef key must be derived from the vaultPrefix
#    declared for that secret in values-secret.yaml.template (hub|global —
#    alignment is what makes the path valid, per PR review).
# 2. No secret literals anywhere in charts/ or values files.
python3 - "$root" <<'EOF'
import os, re, sys, yaml

root = sys.argv[1]
fail = []

# Derive expected vault paths from the seed template (single source of truth).
seed = yaml.safe_load(open(os.path.join(root, "values-secret.yaml.template")))
raw_seed = open(os.path.join(root, "values-secret.yaml.template")).read()
expected_key = {}
for entry in seed.get("secrets", []):
    name = entry.get("name", "")
    prefixes = entry.get("vaultPrefixes", [])
    if prefixes and name.startswith("openshell"):
        expected_key[name] = prefixes[0]
assert len(expected_key) == 6, f"expected 6 openshell vault entries (KC pair retired at 013 Commit C), got {len(expected_key)}"

# Remediated 2026-12-31 (017 blanking incident root cause): vault_utils
# "prompt" mode ALWAYS getpass-prompts (even with the value set) and a bare
# Enter blanks the record. Operator-issued keys use "error" mode (silent
# load, loud failure on empty). Prompt mode is banned in this template.
assert "onMissingValue: prompt" not in raw_seed, "values-secret template contains onMissingValue: prompt (banned — see template header comment)"

# (ExternalSecret template -> its openshell-<name> secret)
expected = {
    "openshell-platform/templates/openshell-kek-es.yaml": {
        "vault_name": "openshell-gateway-kek",
        "property": "kek",
        "secretKey": "key-encryption-key",
        "target": "openshell-kek",
        "namespace": "openshell",
        "chart": "openshell-platform",
        "extra_sets": [],
    },
    "cert-manager-config/templates/cloudflare-token-es.yaml": {
        "vault_name": "openshell-cloudflare",
        "property": "api-token",
        "secretKey": "api-token",
        "target": "cloudflare-api-token",
        "namespace": "cert-manager",
        "chart": "cert-manager-config",
        "extra_sets": [],
    },
    "openshell-demo/templates/demo-assets.yaml": {
        "vault_name": "openshell-openai",
        "property": "api-key",
        "secretKey": "api-key",
        "target": "openai-api-key",
        "namespace": "openshell",
        "chart": "openshell-demo",
        "extra_sets": ["global.openshell.demo.enabled=true"],
    },
    "dex-config/templates/dex-github-oauth-es.yaml": {
        "vault_name": "openshell-dex",
        "property": "github-client-id",
        "secretKey": "github-client-id",
        "target": "dex-github-oauth",
        "namespace": "openshell",
        "chart": "dex-config",
        "extra_sets": [],
    },
}

def chart_values(chart):
    path = os.path.join(root, "charts", chart, "values.yaml")
    return yaml.safe_load(open(path))

def render(chart, extra_sets=None):
    import subprocess
    base = root
    cmd = ["helm", "template", chart, os.path.join(base, "charts", chart),
           "-f", os.path.join(base, "values-global.yaml"),
           "-f", os.path.join(base, "overrides/values-openshell.yaml"),
           "--set", "global.openshell.enabled=true"]
    for s in (extra_sets or []):
        cmd += ["--set", s]
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        fail.append(f"helm template {chart} failed: {out.stderr.strip()[:400]}")
        return []
    return [d for d in yaml.safe_load_all(out.stdout) if d]

for rel, want in expected.items():
    docs = render(want["chart"], want.get("extra_sets"))
    es = [d for d in docs if d and d.get("kind") == "ExternalSecret"]
    if not es:
        fail.append(f"{rel}: no ExternalSecret rendered")
        continue
    found = False
    for d in es:
        meta = d.get("metadata", {})
        spec = d.get("spec", {})
        if meta.get("namespace") != want["namespace"]:
            fail.append(f"{rel}: wrong namespace {meta.get('namespace')}")
            continue
        if spec.get("target", {}).get("name") != want["target"]:
            fail.append(f"{rel}: wrong target {spec.get('target',{}).get('name')}")
            continue
        for entry in spec.get("data", []):
            rr = entry.get("remoteRef", {})
            key = rr.get("key", "")
            prefix = expected_key.get(want["vault_name"])
            expected_path = f"secret/data/{prefix}/{want['vault_name']}"
            if key != expected_path:
                fail.append(f"{rel}: remoteRef key {key!r} != derived path {expected_path!r} "
                            f"(vaultPrefix={prefix!r} from values-secret.yaml.template)")
                continue
            if rr.get("property") == want["property"] and entry.get("secretKey") == want["secretKey"]:
                found = True
    if not found:
        fail.append(f"{rel}: ExternalSecret data for {want['vault_name']} (property {want['property']}, secretKey {want['secretKey']}) not found")

# Keycloak vault-drift checks retired at 013 Commit C (2026-12-26) — the
# rhbk chart, values-keycloak.yaml and its vault records are gone.

# dex (013): the chart must sync BOTH github keys (id + secret) — the dex
# deployment env wiring fails closed if either is missing.
dex_docs = render("dex-config")
dex_keys = set()
for d in dex_docs:
    if not (d and d.get("kind") == "ExternalSecret"):
        continue
    if d.get("spec", {}).get("target", {}).get("name") != "dex-github-oauth":
        continue
    for entry in d.get("spec", {}).get("data", []):
        rr = entry.get("remoteRef", {})
        if rr.get("key") == f"secret/data/{expected_key.get('openshell-dex')}/openshell-dex":
            dex_keys.add(entry.get("secretKey"))
if not {"github-client-id", "github-client-secret"} <= dex_keys:
    fail.append(f"dex ExternalSecret must sync github-client-id AND github-client-secret "
                f"from secret/data/hub/openshell-dex, got {sorted(dex_keys)}")

# hermes (S2): the chart must sync BOTH slack keys (bot + app) when enabled —
# deploy-hermes.sh fails closed if either is missing (inject_config asserts
# both tokens non-empty before assembling the sandbox .env).
hermes_docs = render("hermes-agent", ["global.openshell.hermes.slack.enabled=true"])
hermes_keys = set()
for d in hermes_docs:
    if not (d and d.get("kind") == "ExternalSecret"):
        continue
    if d.get("spec", {}).get("target", {}).get("name") != "hermes-slack-tokens":
        continue
    for entry in d.get("spec", {}).get("data", []):
        rr = entry.get("remoteRef", {})
        if rr.get("key") == f"secret/data/{expected_key.get('openshell-slack')}/openshell-slack":
            hermes_keys.add(entry.get("secretKey"))
if not {"bot-token", "app-token"} <= hermes_keys:
    fail.append(f"hermes ExternalSecret must sync bot-token AND app-token "
                f"from secret/data/hub/openshell-slack, got {sorted(hermes_keys)}")

# No secret material in Git: block stringData and obvious literals outside the
# seed template (values-secret.yaml.template, which documents vault inputs).
pat = re.compile(r"stringData:|BEGIN [A-Z ]*PRIVATE KEY|api[_-]?token:\s*\S|api[_-]?key:\s*\S|password:\s*\S", re.I)
skip_dirs = {".git", ".specify", "specs", "tests", ".claude", ".opencode"}
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in skip_dirs]
    for fn in filenames:
        if not fn.endswith((".yaml", ".yml", ".tpl")) or fn == "values-secret.yaml.template":
            continue
        p = os.path.join(dirpath, fn)
        try:
            text = open(p, errors="ignore").read()
        except OSError:
            continue
        for m in pat.finditer(text):
            line = text[: m.start()].count("\n") + 1
            # Allow key NAMES in ExternalSecret/charts (e.g. `api-token` as a
            # referenced key) — flag only literal assignments with values.
            snippet = text.splitlines()[line - 1]
            if re.search(r"(stringData:|PRIVATE KEY|:\s*[\"']?[A-Za-z0-9+/=_\-]{16,})", snippet):
                fail.append(f"{os.path.relpath(p, root)}:{line}: possible secret literal: {snippet.strip()[:80]}")

if fail:
    for f in fail:
        print(f, file=sys.stderr)
    sys.exit(1)
print("openshell secrets contract validation passed")
EOF
