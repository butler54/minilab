# unifi-poller

UniFi router telemetry for the pattern (spec 018). One unpoller instance polls
BOTH controllers and exposes Prometheus metrics on :9130; Influx output is
disabled. Scraped through the stack's opt-in ServiceMonitor label contract
(`app.kubernetes.io/part-of: minilab-observability`).

## Dials (`values.yaml`)

| Key | Default | Notes |
| --- | --- | --- |
| `global.unifi.enabled` | `true` | Master switch — off renders nothing. |
| `poller.image.tag` / `poller.image.digest` | `v5.15.1` + digest | Pinned tag AND digest; digest wins. |
| `poller.resources` | `100m` / `128Mi` requests | No limits (pinned requests, FR budget). |
| `controllers.<name>.url` | see values | Bare HTTPS — UniFi OS rejects the `:8443` suffix (research A5). |
| `controllers.<name>.accessPath` | `direct` / `subnetRoute` | `direct` = LAN-reachable, no egress objects. `subnetRoute` = the operator egress path below. |
| `oauth.remoteKeys` | per-router vault paths | Local API keys, one vault record per router. |

Controller URLs are **not Helm-templated**: somers' value is the bare service
name (`https://somers`); the template appends `.<ns>.svc`.

## Access paths

- **tokyo-brunch** (`direct`): reachable on the LAN at `192.168.4.1`.
- **somers** (`subnetRoute`): the official operator egress path — a
  `ProxyClass` (`tailscale/acceptRoutes: true`) plus an ExternalName Service
  annotated with `tailscale.com/tailnet-ip: 192.168.1.1` (the IP behind the
  subnet route) and `tailscale.com/proxy-class: unifi-accept-routes`. A
  NetworkPolicy on the operator proxy pod allows ingress from the
  `unifi-poller` namespace only.

## Operator prerequisites (G0 chain, in order)

1. Create a **local API key** per controller in each UniFi console
   (Settings → System → Local API Keys / Integrations).
2. Seed the vault records (`secret/data/hub/unifi-tokyo-brunch`,
   `secret/data/hub/unifi-somers`, field `api-key`) — via
   `./pattern.sh make load-secrets` or directly. The ExternalSecret is
   fail-closed: no record → no Secret → no Deployment secret.
3. Tailnet ACLs must grant the cluster proxy access to `192.168.1.0/24`
   (tag-scoped, 015 pattern) — already satisfied by the 015/016 grants.

The operator rewrites the egress Service's `spec.externalName` at runtime
(`placeholder` → `ts-*.svc`); Argo ignores that field
(`ignoreDifferences` in values-prod, 016 G6 precedent).

## Image re-pin cadence

Upstream releases roughly every two days. Re-pin `tag` + `digest`
deliberately (both, never a floating tag): check
https://github.com/unpoller/unpoller/releases, then pull the manifest digest
for the pinned tag. Bumping the tag without the digest silently falls back to
the old digest.
