# Data Model: Tailscale tailnet telemetry

**Branch**: `019-tailscale-exporter` | **Date**: 2027-01-02

Two groups: (1) the observability data the exporter emits (informational — owned upstream, consumed by our gates), and (2) the deployment entities the feature creates (owned by this pattern, validated by the contract).

## Observability data (upstream-owned, 0.8.0)

The exporter's series are **tailnet-level, API-derived**. Every family below comes from the Tailscale management API — none requires touching a device.

| Entity | Key series | Key labels | Validation rule |
| --- | --- | --- | --- |
| **API health** | `tailscale_up`, `tailscale_scrape_collector_{success,duration_seconds}` | `collector` | `tailscale_up == 1` when creds valid and API reachable; `== 0` surfaces the outage as data (edge case: API unreachable) |
| **Device** | `tailscale_devices_{info,last_seen_timestamp,expires_timestamp,created_timestamp,latency_ms,routes_advertised,routes_enabled,online,authorized,external,update_available,key_expiry_disabled,blocks_incoming,ephemeral,ssh_enabled,tailnet_lock_error}` | `id`, `name`, `hostname`, `os`, `client_version`, `user`, `tailscale_ip`, `tailscale_ipv6` | one series per device per family; device offline ⇒ `*_online` 0 + stale `last_seen`, **not** a missing scrape (SC-002 boundary) |
| **User** | `tailscale_users_{info,currently_logged_in,last_seen_timestamp,created_timestamp}` | `id`, `login_name`, `display_name`, `role`, `status`, `type` | at least the operator's account exists |
| **DNS** | `tailscale_dns_nameserver`, `tailscale_dns_magic_dns` | `nameserver` | matches tailnet DNS configuration |
| **Auth key** | `tailscale_keys_{info,created_timestamp,expires_timestamp}` | `id`, `key_type`, `user_id` | the OAuth client's own key appears; expiry timestamps monotonic |
| **Service** | `tailscale_services_{info,address,port}` | `name`, `comment`, `tags`, `service_type` | reflects configured Tailscale Services |
| **Tailnet settings** | `tailscale_tailnet_settings_info`, `tailscale_tailnet_settings_devices_key_duration_days` | settings-as-labels | read-only snapshot |

**Excluded by construction** (FR-007): `tailscaled_serve_*` and all client-side families — they exist only on each device's own `/metrics` endpoint, which this feature never scrapes. Headscale families (`headscale_*`) never emit (mode unused).

**State transitions**: exporter-internal only — `tailscale_up` 1→0 (API outage), collector success 1→0 (per-collector failure), device online 1→0 (stale-by-5-minutes). No lifecycle state machine is owned here.

## Deployment entities (pattern-owned)

| Entity | Attributes | Validation rule |
| --- | --- | --- |
| **App chart** `charts/tailscale-exporter` | vendored upstream 0.6.0 @ tag 0.8.0; gate key `global.tailscaleExporter.enabled`; every deviation provenance-commented (see contract §2 for the enumerated list) | gate off ⇒ renders nothing (test); the deviation surface matches contract §2 exactly |
| **Namespace** `tailscale-exporter` | label `monitoring.rhobs/stack: minilab` | Argo-created via `values-prod.yaml` namespaces block |
| **Deployment** (1 replica) | digest-pinned image `ghcr.io/butler54/tailscale-exporter@sha256:…`; requests ≤100m/128Mi; non-root restricted securityContext; env: `TAILSCALE_TAILNET`, `TAILSCALE_OAUTH_CLIENT_ID/SECRET` (secretKeyRef) | image reference contains no upstream registry; secret refs point at the synced Secret |
| **Service** | ClusterIP, port 9250 (`http`) | selector matches the chart's labels |
| **ServiceMonitor** | `monitoring.rhobs/v1`; stack label `app.kubernetes.io/part-of: minilab-observability`; port `http`; interval 60s | the stack Prometheus selects it (018 lesson); no per-device targets, no `tailscale_machine` relabeling |
| **Secret** `tailscale-exporter-oauth` | fields `client-id`, `client-secret` | created only by the ExternalSecret from vault; **fail-closed**: missing vault record ⇒ Secret absent ⇒ pod blocked (FR-005) |
| **Vault record** `secret/data/hub/tailscale-exporter-oauth` | fields `client-id` (k8s `client-id`), `client-secret` | seeded via values-secrets flow (017 remediation: `onMissingValue: error`) |
| **Image recipe** `standard-ghcr/tailscale-exporter/Containerfile` | pinned builder digest; `EXPORTER_TAG=0.8.0` with `rev-parse` assertion; scratch runtime + CA bundle | built by the existing `standard-ghcr` workflow (multi-arch); requires the one-line matrix handoff (A4) |

## Relationships

`values-prod app entry` → renders chart → Deployment/Service/ServiceMonitor/ExternalSecret; `values-secret template` → vault record → ExternalSecret → Secret → Deployment env; `containers recipe` → GH Actions → `ghcr.io/butler54/tailscale-exporter` → digest referenced by chart values. One directional chain per concern; no cross-links.
