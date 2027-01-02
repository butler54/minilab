# tailscale-exporter

Tailscale **tailnet-level** telemetry for the pattern (spec 019). A single
in-cluster exporter pod (`adinhodovic/tailscale-exporter`, vendored chart,
self-built image) polls the Tailscale management API and exposes Prometheus
metrics on `:9250`; the stack Prometheus scrapes it through the rhobs-flavor
ServiceMonitor (`app.kubernetes.io/part-of: minilab-observability`).

**Machine metrics are excluded by construction** (FR-007): this feature never
scrapes a device — no `tailscaled_*` families, no `tailscale_machine`
relabeling, no per-device scrape objects (test-asserted, contract §6). No
Headscale: cloud tailnet only, zero `HEADSCALE_*` env.

Vendored from `adinhodovic/tailscale-exporter` tag **0.8.0** (upstream chart
`deploy/charts/tailscale-exporter`, version 0.6.0). Deviations from upstream
are marked with provenance comments: digest-aware image reference and
pod-level token-automount hardening (`deployment.yaml`),
`monitoring.rhobs/v1` + stack label (`servicemonitor.yaml`), the NEW
`external-secret.yaml` and `network-policy.yaml` (ingress on TCP 9250 only
from the `minilab-observability` monitoring namespace), master-gate wrappers
so `global.tailscaleExporter.enabled: false` renders zero objects, and the
helm-test pod's `automountServiceAccountToken: false` plus restricted
pod/container securityContexts (numeric UID/GID 65532).

## Dials (`values.yaml`)

| Key | Default | Notes |
| --- | --- | --- |
| `global.tailscaleExporter.enabled` | `true` | Master gate — off renders zero objects (contract §1). |
| `image.digest` | `sha256:PLACEHOLDER_FILL_AFTER_IMAGE_BUILD` | Digest-pinned reference; **digest takes precedence over the tag**. The operator replaces the placeholder at go-live (see below). |
| `image.tag` | `""` | Only used when `image.digest` is empty. |
| `env` | tailnet + OAuth refs | `TAILSCALE_TAILNET: story-beta.ts.net` (plain); `TAILSCALE_OAUTH_CLIENT_ID`/`_SECRET` via `secretKeyRef` to Secret `tailscale-exporter-oauth`. |
| `securityContext` | restricted | `runAsNonRoot`, no privilege escalation, `capabilities.drop: [ALL]`, read-only rootfs, `RuntimeDefault` seccomp (contract §7). |
| `resources.requests` | `100m` / `128Mi` | Pinned requests, no limits (house footprint pattern). |
| `serviceAccount.automount` | `false` | The exporter never talks to the Kubernetes API. Enforced on the ServiceAccount and at pod level, so `serviceAccount.create=false` cannot fall back to an automounted `default` ServiceAccount token; the helm-test pod is covered too. |
| `serviceMonitor.enabled` | `true` | Rendered as `monitoring.rhobs/v1` with the stack label; interval 60s. |
| `ingress.enabled` / `tests.enabled` | `false` / `false` | Ingress and the helm-test pod stay unrendered (contract §7). The test pod, when enabled, runs with a restricted securityContext and no ServiceAccount token. |
| `oauth.remoteKey` | `secret/data/hub/tailscale-exporter-oauth` | Vault record the ExternalSecret syncs from (018 pattern). |

## Required OAuth scopes (research A5)

A **dedicated read-only** OAuth client (Settings → OAuth clients in the
Tailscale admin console) — deliberately NOT the operator's write-scoped 015
`tailscale-oauth` client (least privilege, FR-006):

`devices:core:read`, `devices:posture_attributes:read`,
`devices:routes:read`, `services:read`, `users:read`, `dns:read`,
`auth_keys:read`, `feature_settings:read`, `policy_file:read`

## Tailnet name

`TAILSCALE_TAILNET=story-beta.ts.net` (research A8) — the only
environment-specific value; it already exists in the pattern
(`homeassistant.story-beta.ts.net`, `overrides/values-observability.yaml`).

## Operator prerequisite chain (in order)

1. **Image build handoff**: the image does not exist yet — the digest value
   is a literal placeholder. The containers repo
   (`butler54/containers/standard-ghcr/tailscale-exporter/Containerfile`,
   pinned tag 0.8.0, scratch + CA bundle) builds it via the
   `standard-ghcr` workflow; the maintainer applies the workflow matrix
   diff (agent pushes to `.github/workflows/**` are prohibited there).
2. **Digest fill**: once `ghcr.io/butler54/tailscale-exporter` exists,
   capture the manifest digest (`skopeo inspect --format '{{.Digest}}'
   docker://ghcr.io/butler54/tailscale-exporter:latest`) and replace
   `image.digest` in `values.yaml`. The pattern must not be applied before
   this step.
3. **Vault seeding**: create the OAuth client, put `client-id` /
   `client-secret` into `~/values-secret-minilab.yaml` under
   `tailscale-exporter-oauth`, and seed via `./pattern.sh make load-secrets`
   (error mode — `prompt` is banned repo-wide). Fail-closed: no record ⇒ no
   Secret ⇒ no pod (contract §4).

## Image re-pin cadence (deliberate, two-step — research D2)

Upstream releases ~2/week (dependabot-driven). The pin is the build-time tag,
so re-pinning is always two explicit steps — bump `EXPORTER_TAG` in the
containers `Containerfile` → rebuild → update `image.digest` here. There is
no silent drift: the pattern references the digest, not a floating tag.
