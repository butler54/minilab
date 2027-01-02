# Contract: tailscale-exporter deployment

**Branch**: `019-tailscale-exporter` | **Date**: 2027-01-02

What the feature must render and how each element is identified. Test assertions reference § numbers. House context: 016 opt-in monitoring contract, 018 secrets remediation and rhobs-SM lesson.

## §1 Master gate

`global.tailscaleExporter.enabled: false` ⇒ the chart renders **zero** objects. Default in the vendored chart's `values.yaml`: `true` (mirrors unifi-poller's `global.unifi.enabled`).

## §2 Provenance

- Vendored from `adinhodovic/tailscale-exporter` tag **0.8.0**, chart dir `deploy/charts/tailscale-exporter` (chart version 0.6.0).
- Deviations from upstream, each marked with a provenance comment (amended 2027-01-02 after the review cycle reconciled the recorded patch set with the delivered chart):
  - `deployment.yaml`: master-gate wrapper + digest-aware image reference (digest takes precedence over tag) + pod-level `automountServiceAccountToken: false` (review finding: the ServiceAccount-level setting alone fails open when `serviceAccount.create=false`).
  - `servicemonitor.yaml`: master-gate wrapper (inside the upstream `serviceMonitor.enabled` gate) + `monitoring.rhobs/v1` apiVersion + `app.kubernetes.io/part-of: minilab-observability` label.
  - `external-secret.yaml`: NEW (fail-closed credential sync).
  - `tests/test-connection.yaml`: master-gate wrapper + NEW `tests.enabled` gate (default false; upstream renders the test pod unconditionally) + pod-level `automountServiceAccountToken` + restricted securityContext (house patch — upstream's busybox pod is unconfined).
  - `network-policy.yaml`: NEW (ingress allow-list; see §7).
  - `Chart.yaml` provenance header + values patches (gate default, digest, env, resources, securityContext, serviceMonitor, tests, networkPolicy settings).
- Master-gate wrappers on `service.yaml` (upstream: unconditional), `serviceaccount.yaml` (upstream: conditional on `serviceAccount.create`), and `ingress.yaml` (upstream: conditional on `ingress.enabled`) are those templates' ONLY change; `_helpers.tpl` and `NOTES.txt` are untouched.

## §3 Image

- `ghcr.io/butler54/tailscale-exporter@sha256:<digest>` — digest takes precedence; no `docker.io`/`adinhodovic` reference anywhere in the chart.
- Runtime = `scratch` + CA bundle; built from pinned tag 0.8.0 by the containers repo's `standard-ghcr` workflow; recipe at `standard-ghcr/tailscale-exporter/Containerfile`.
- The pattern MUST NOT reference the image before it exists (A4 handoff ordering).

## §4 Credentials (fail-closed)

- Vault: `secret/data/hub/tailscale-exporter-oauth`, fields `client-id`, `client-secret`. Dedicated **read-only** OAuth client (scopes in research A5); the 015 `tailscale-oauth` record is untouched.
- values-secret template entry `tailscale-exporter-oauth`, `onMissingValue: error` (017 remediation; prompt mode banned).
- ExternalSecret `tailscale-exporter-oauth-es` → Secret `tailscale-exporter-oauth`; Deployment env `TAILSCALE_OAUTH_CLIENT_ID`/`TAILSCALE_OAUTH_CLIENT_SECRET` via `secretKeyRef` to that Secret; `TAILSCALE_TAILNET: story-beta.ts.net` as a plain env value.
- Missing vault record ⇒ Secret never materializes ⇒ pod blocked (fail-closed, FR-005).

## §5 Monitoring wiring

- Namespace `tailscale-exporter` with label `monitoring.rhobs/stack: minilab` (declared in `values-prod.yaml`).
- ServiceMonitor: `apiVersion: monitoring.rhobs/v1`; labels carry `app.kubernetes.io/part-of: minilab-observability`; endpoint port `http`; interval 60s. **No** `monitoring.coreos.com` flavor object may render.
- Selector match on the chart's own service labels (`app.kubernetes.io/name: tailscale-exporter`).

## §6 Machine-metrics exclusion (FR-007)

Rendered output contains **zero** occurrences of: `tailscaled_` (any form), `tailscale_machine`, per-device ScrapeConfigs, or Headscale env (`HEADSCALE_*`). Live corollary: zero `tailscaled_*`/`headscale_*` series in the stack Prometheus.

## §7 Footprint

- Requests pinned `cpu: 100m`, `memory: 128Mi`; no limits (house pattern).
- `securityContext`: `runAsNonRoot: true`, `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `readOnlyRootFilesystem: true`; ServiceAccount `automount: false`; the (default-off) helm test pod carries the same restricted profile.
- Ingress NetworkPolicy: exporter pods accept TCP 9250 from the monitoring namespace (`minilab-observability`) only — the metrics endpoint carries tailnet inventory (device names/IPs) and must not be readable cluster-wide.
- Ingress and helm-test templates: disabled by default via values.
- No alerting objects render (FR-009).

## §8 Test surface

`tests/test-tailscale-exporter.sh` (house style, self-negative):
- §1 gate-off renders nothing; §2 patches present + no upstream-registry refs; §3 digest pinning (tag override ignored when digest set); §4 secret chain (template entry, error mode, ExternalSecret → env refs); §5 rhobs SM + stack label + namespace label in values-prod; §6 exclusion greps; §7 resources + securityContext + automount; plus values-prod namespace/application wiring assertions.
- All assertions have a negative control (the suite fails if any element goes missing) and run under `make test-static`.
