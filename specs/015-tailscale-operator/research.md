# Research: Deploy Tailscale Operator to the minilab Cluster

**Feature**: `015-tailscale-operator` | **Date**: 2026-12-03

Primary source: `docs/tailscale-feasibility.md` (verified against tailscale source
at tag v1.104.7, 2026-12-02). This file records the additional lookups done during
planning, with fresh verification on 2026-12-03.

## R1. Chart version pin

- **Decision**: pin `tailscale-operator` chart **1.104.7** (appVersion v1.104.7),
  digest `55d1df3c16b2ac1871908b78f37b4c341b963b3bb626ab1c18ed48b69620ef8b`.
- **Rationale**: the feasibility doc's version-sensitive claims (annotation
  spellings, ProxyClass semantics, CRD sizes, privileged-by-default proxies,
  `operator-oauth` secret name) were all verified at exactly v1.104.7. The tgz was
  re-downloaded today and its sha256 matches the repo index digest.
- **Alternatives considered**: chart **1.106.3** was published this morning
  (2026-12-03T10:28Z, digest `580d522b…`). Rejected for this feature: hours old,
  none of the version-sensitive claims have been re-verified against it. An upgrade
  is a separate reviewed bump under the specs/007 digest-recording rule.
- **Verified**: `https://pkgs.tailscale.com/helmcharts/index.yaml` + direct tgz
  download + `shasum -a 256`.

## R2. Image mirrors and tag spelling

- **Decision**: set `operatorConfig.image.repository: ghcr.io/tailscale/k8s-operator`
  and `proxyConfig.image.repository: ghcr.io/tailscale/tailscale`, leave `tag` unset.
- **Rationale**: docker.io is unverified/rate-limited from this cluster; the ghcr
  mirrors are the verified pull path. ghcr tags are **`v`-prefixed** (`v1.104.7`
  returns 200, bare `1.104.7` returns 404), and the chart's default tag is empty →
  falls back to appVersion `v1.104.7`, so overriding only `repository` is correct.
- **Alternatives considered**: pinning explicit digests in values — deferred to the
  version-bump procedure (specs/007 rule 3) to keep one pin surface (the chart
  version) per the single-source-of-truth rule.
- **Verified**: anonymous ghcr token + manifest HEAD for both images at `v1.104.7`
  (200), and `tags/list` for the repository.

## R3. Chart values keys (confirmed against the pinned chart)

- **Decision**: the values file uses exactly these upstream keys:
  `operatorConfig.extraEnv` (list; `XDG_CONFIG_HOME=/tmp` — the #10638 workaround),
  `operatorConfig.resources.requests`, `proxyConfig.defaultProxyClass: openshift`,
  `apiServerProxyConfig.mode: noauth`; `oauth.*` intentionally **unset** so the
  operator mounts pre-created Secret `operator-oauth` (keys `client_id` /
  `client_secret`, mounted at `/oauth`).
- **Rationale / verified**: extracted from the pinned chart tgz:
  `values.yaml` (image repos/tags, `installCRDs: true` default, `operatorConfig.tags`
  default `tag:k8s-operator`, `proxyConfig.defaultTags` default `tag:k8s`,
  `apiServerProxyConfig.mode: "false"` default) and `templates/deployment.yaml`
  (secret volume → `/oauth/client_id|client_secret`, `extraEnv` passthrough, empty
  container securityContext, pod securityContext only from
  `operatorConfig.podSecurityContext`). Default tags already match the feasibility
  tag design — no tag overrides needed.
- **Alternatives considered**: setting `oauth.clientId/clientSecret` in values —
  rejected, would put credentials through Helm values instead of the ExternalSecret
  path.

## R4. Tun device plugin pin

- **Decision**: `docker.io/squat/generic-device-plugin:0ae0011@sha256:6fd8023741b24c0302a97153605ff77f4d55535a4b5a8b0c8502b208e8310525`
  (tag+index digest), with `--domain=squat.ai` and
  `--device '{"name":"tun","groups":[{"count":4,"paths":[{"path":"/dev/net/tun"}]}]}'`.
- **Rationale**: the repository publishes no semver tags — only `latest` and
  commit-sha tags. `0ae0011` is the current `latest` (2026-11-23, same index
  digest), so the sha tag gives an immutable, human-traceable pin. `count: 4`
  because the plugin defaults to 1, which would cap the cluster at one concurrent
  tun proxy.
- **Alternatives considered**: `:latest` — prohibited (unpinned source);
  rebuilding the plugin — rejected (extra supply chain for zero benefit).
- **Verified**: Docker Hub tags API (index + per-arch digests; amd64
  `sha256:c57b93a0…`).
- **Note**: docker.io is the only registry for this image; G0 verifies the pull
  from the node before commit B.

## R5. Pattern integration surface (verified on the live target cluster, read-only)

- Cluster context `default/api-sno-tokyo-brunch-com:6443/kube:admin` (node `sno`,
  OCP 5.0.1). ⚠️ The shell's *current* context is an unrelated sandbox cluster —
  every command must pass `--context` explicitly.
- Parent app `minilab-prod` (vp-gitops): `automated: {selfHeal: true}`, `retry:
  {limit: 20}`, **no prune** → pushing to `main` deploys; removals need an explicit
  `argocd app sync --prune`.
- ClusterSecretStore `vault-backend`: Valid / Ready. Vault `secret/hub` currently
  contains **no `tailscale-oauth` key** → G0 prerequisite (owner seeds
  `client-id` / `client-secret` at `secret/hub/tailscale-oauth`).
- No `tailscale` namespace exists yet; specs/007 external-chart contract requires
  a registry row + exact pin + digest-in-bump-commit for the new chart.

## R6. Open questions resolved by owner decision (plan-phase conversation)

- **Install scope**: full staged A+B (not A-only, not plugin-less).
- **API proxy topology**: in-process `noauth` (not a kube-apiserver ProxyGroup).
- **Egress interpretation**: Service-mediated only, accepted (feasibility open
  question 6).
- **Privilege ladder**: rung 1 start (device plugin + privileged <1 s init
  container), tighten to rung 2 if gate G2 proves a non-privileged init works;
  dropping the device plugin is a recorded owner fallback, not a silent one.
- Remaining external unknowns (NAS backup port, second negative-test client,
  tailnet plan tier) belong to G0 and the egress-usage phase, not to the install
  plan; the egress Service itself is future-phase (only its netpol pattern ships
  in this feature).
