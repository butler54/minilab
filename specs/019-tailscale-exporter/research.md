# Research: Tailscale tailnet telemetry into Prometheus

**Branch**: `019-tailscale-exporter` | **Date**: 2027-01-02

All findings live-verified or source-verified during planning. Format: Decision → Rationale → Alternatives.

## A1 — Upstream exporter at a pinned release

**Decision**: Pin upstream release **0.8.0** (published 2026-12-20, the latest at planning time).

**Rationale**: Release carries the newest Tailscale API field exports; releases are tag-built (assets `tailscale-exporter-linux-{amd64,arm64}`). The build pins the **tag/commit**, so upstream release cadence cannot cause drift.

**Alternatives**: floating `main` (rejected — no reproducibility); Docker Hub `adinhodovic/tailscale-exporter:latest` (rejected — unknown base, uncontrolled, violates the input).

## A2 — Upstream Helm chart shape and required patches

**Decision**: Vendor `deploy/charts/tailscale-exporter` (chart 0.6.0, appVersion "0.7.0" — stale vs release; irrelevant since we digest-pin) and apply the deviation set enumerated normatively in contract §2:

1. `deployment.yaml`: image reference must be digest-aware — upstream renders `{{repository}}:{{tag|default appVersion}}`, which cannot express `@sha256:…` (018's unifi-poller chart already solved this: digest wins over tag).
2. `servicemonitor.yaml`: upstream renders `monitoring.coreos.com/v1` — the **dead flavor** on this cluster; the stack Prometheus selects `monitoring.rhobs/v1` only (live-verified in 018; nothing watches the coreos flavor). Patch the apiVersion and add the stack label.
3. NEW `external-secret.yaml`: upstream has no secret mechanism (its `env` values block is a plain list). Upstream's `env` DOES accept full env objects incl. `valueFrom.secretKeyRef` — so no deployment patch is needed for credential delivery; the ExternalSecret template + env values complete the chain.

**Rationale**: `Use the existing helm chart as appropriate` (input) — vendoring keeps upstream's shape; every patch is forced by a live-learned or structural fact (digest pinning, the rhobs flavor, fail-closed secrets, and the §1 zero-render gate, which upstream's unconditionally-rendered templates cannot satisfy). (Amended 2027-01-02: the original "three minimal patches, everything else via values" phrasing understated the delivered set — the enumerated deviation list lives in contract §2, review-reconciled.)

**Alternatives**: helm-chart dependency on upstream repo (rejected — runtime dependency on a third-party source, violates house GitOps posture); hand-written minimal chart (rejected — the input explicitly asks to reuse the upstream chart; a 016/018-style hand chart would duplicate it).

## A3 — Self-built image: build recipe and base

**Decision**: `butler54/containers/standard-ghcr/tailscale-exporter/Containerfile`, following the **trustee-bootstrap-helper precedent**: pinned `golang:<version>-alpine@sha256:…` builder stage (`CGO_ENABLED=0`, `-trimpath`, `-ldflags='-s -w -buildid='`), clone upstream at tag `0.8.0` with a `rev-parse` assertion; runtime stage `FROM scratch`, plus `ca-certificates.crt` copied from the builder (the exporter calls `https://api.tailscale.com`). No shell, no userland, no package manager.

**Rationale**: "rather than an unknown base" (input) — scratch is maximally known (empty). The exporter's only runtime dependency is TLS roots; upstream's own Dockerfile adds only ca-certificates to alpine. Non-root UID source: the image sets `USER 65532:65532` (verified in the merged `butler54/containers` PR #112 `standard-ghcr/tailscale-exporter/Containerfile` — external to this repo, so cross-checked at the source; numeric because scratch has no /etc/passwd). The pod's `runAsNonRoot: true` is the admission-level boolean check; the live go-live gate (T017) additionally confirms the running UID.

**Alternatives**: Red Hat Hardened Image (`hi/*`) base (rejected — no generic minimal hi image fits a static binary; the qmp pattern uses hi/python, wrong fit); `ubi9/ubi-minimal` (rejected — larger surface than scratch for zero added capability).

## A4 — Build pipeline and the maintainer handoff

**Decision**: The `standard-ghcr.yml` workflow has a **hardcoded image matrix** (`['qmp','trustee-bootstrap-helper']` × `['amd64','arm64']`). Adding `tailscale-exporter` requires the agent to **emit a scanned one-line workflow diff for manual application** by the maintainer (per `containers/AGENTS.md` + `docs/agent-workflow-handoff.md` — agent pushes to `.github/workflows/**` are prohibited and rejected at push time). The pattern-side work must NOT merge before the image exists.

**Rationale**: Verified by reading the workflow; the containers repo's agent boundary is explicit. Multi-arch (amd64+arm64) follows the category convention even though the SNO is amd64-only — free with native runners, and the manifest is assembled by the workflow already.

**Alternatives**: agent pushes the workflow change (prohibited — security boundary); build/push from the agent's laptop with podman (rejected — containers repo principle 1: builds happen in GitHub Actions).

## A5 — Credentials: dedicated read-only OAuth client

**Decision**: Create a **new OAuth client** in the tailnet admin console (Settings → OAuth clients) with the read-only scopes the exporter documents: `devices:core:read`, `devices:posture_attributes:read`, `devices:routes:read`, `services:read`, `users:read`, `dns:read`, `auth_keys:read`, `feature_settings:read`, `policy_file:read`. Vault record `secret/data/hub/tailscale-exporter-oauth` with fields `client-id` / `client-secret` (mirrors the 015 `tailscale-oauth` record shape, which holds the operator's write-scoped client — deliberately NOT reused, FR-006 least privilege).

**Rationale**: Reusing the operator's credential would grant the exporter write access it never needs and couple two failure domains; a read-only client is free to create.

**Alternatives**: reuse `tailscale-oauth` (rejected — violates least privilege); API key auth (upstream's Tailscale mode uses OAuth client; API keys expire and are user-scoped).

## A6 — Monitoring wiring (the 018 lessons, applied up front)

**Decision**: Namespace `tailscale-exporter` labeled `monitoring.rhobs/stack: minilab` (016 ns gate); ServiceMonitor rendered as `monitoring.rhobs/v1` with the stack label `app.kubernetes.io/part-of: minilab-observability` and job identity from the chart's own labels; scrape interval 60s (house default, stack overlay).

**Rationale**: Both the namespace-label gate and the rhobs-flavor SM are live-verified cluster facts (016/018); baking them in now avoids the 018 live-debugging cycle. The upstream chart's `serviceMonitor.additionalLabels` block could carry the stack label, but the apiVersion itself must be patched anyway (A2).

**Alternatives**: ScrapeConfig instead of ServiceMonitor (rejected — the exporter is in-cluster; ServiceMonitor is the natural fit and matches the unifi-poller precedent).

## A7 — Machine-metrics exclusion boundary (testable)

**Decision**: The exclusion (input; FR-007/SC-002) is enforced at three points: (1) the exporter's API-derived metric set contains no `tailscaled_*` families (verified against upstream `docs/METRICS.md` at 0.8.0 — `tailscaled_serve_*` appear only in the client-side section, explicitly "must be scraped from each device"); (2) the deployment renders **no** per-device ScrapeConfigs/monitors and no `tailscale_machine` relabeling; (3) the static test asserts the rendered chart contains zero references to `tailscaled_` or `tailscale_machine`, and the live gate asserts zero such series in Prometheus.

**Rationale**: Makes the negative requirement mechanically checkable instead of aspirational.

**Alternatives**: none needed.

## A8 — Tailnet identity and exporter configuration

**Decision**: `TAILSCALE_TAILNET=story-beta.ts.net` (confirmed from house config: HA's tailnet-issued cert `homeassistant.story-beta.ts.net` in `overrides/values-observability.yaml`); listen port `:9250`, metrics path `/metrics` (upstream defaults, kept); `TAILSCALE_OAUTH_CLIENT_ID`/`SECRET` via env-from-secret; no Headscale env (cloud tailnet only).

**Rationale**: Defaults documented upstream; tailnet name is the only environment-specific value and it already exists in the pattern.

**Alternatives**: none.

## D1 — Success-metric families for live gates

From upstream METRICS.md (0.8.0), the gate queries are: `tailscale_up` (API health), `tailscale_devices_info` (inventory, per-device labels), `tailscale_users_info`, `tailscale_dns_nameserver`/`tailscale_dns_magic_dns`, `tailscale_keys_info`, `tailscale_services_info`, `tailscale_tailnet_settings_info`. Absence assertions: `tailscaled_*` (client-side) and any `headscaled_*`/`headscale_*` (unused mode).

## D2 — Reproducibility / re-pin cadence note

Upstream releases ~2/week (dependabot-driven). Our pin is the build-time tag; the image digest is what the pattern references, so re-pinning is: bump `EXPORTER_TAG` in the Containerfile → rebuild → update the pattern's digest. Deliberate, two-step, no silent drift. Recorded as an operator follow-up in the quickstart.
