# Contract: In-cluster workload opt-in for monitoring

**Feature**: `016-tailnet-workload-monitoring` | Phase 1 artifact

The single mechanism by which an in-cluster user workload is selected for
metrics collection (spec FR-006/FR-007; examined alternatives in research D5).
This contract is the user-facing surface; it is deliberately the existing
stack-selection contract, formalized.

## Selection gates (BOTH required)

1. **Namespace gate**: the workload's namespace carries
   `monitoring.rhobs/stack: minilab`.
2. **Resource gate**: a ServiceMonitor (or ScrapeConfig) for the workload,
   shipped by the workload's own chart, carries
   `app.kubernetes.io/part-of: minilab-observability`.

The stack's Prometheus selects resources by exactly these two labels
(live-verified on the generated Prometheus: serviceMonitorSelector /
scrapeConfigSelector + their namespace selectors).

## Semantics

- **Opt in** = apply both gates. One change when the namespace is already
  labeled (current labeled namespaces: `openshell`, `minilab-observability`);
  two changes for a new namespace (add the namespace label in
  `values-prod.yaml` `clusterGroup.namespaces`, then the resource gate).
- **Opt out** = remove either gate. Collection stops; panels disappear on the
  next dashboard refresh.
- **Default** = NOT monitored. Nothing is collected from a workload that has
  not opted in; there is no blanket-include mechanism.
- **Visibility**: opted-in workloads appear on the application dashboard's
  generic panels (keyed by the existing namespace variable) with no
  per-workload dashboard work.

## Reference shape (workload chart template)

```yaml
apiVersion: monitoring.coreos.com/v1        # or monitoring.rhobs/v1 for the rhobs flavor
kind: ServiceMonitor
metadata:
  name: <workload>
  namespace: <workload-ns>
  labels:
    app.kubernetes.io/part-of: minilab-observability   # resource gate
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: <workload>               # selects the workload Service
  endpoints:
  - port: metrics                                      # a named port on that Service
    interval: <global dial is the default; omit unless required>
```

Existing example: `charts/openshell-platform/templates/servicemonitor.yaml`.

## Rules and failure modes

- Resource gate without namespace gate → nothing collected (namespace not
  selected). Namespace gate alone → nothing collected (no resource selected).
- A labeled ServiceMonitor selecting a Service with no matching named port →
  no series; the stack never guesses.
- Duplicate selection identities (two ServiceMonitors matching the same
  Service with the same port) → duplicate series; workload charts must own
  exactly one ServiceMonitor per metrics endpoint. (Accepted convention,
  audit C2: enforced by workload-chart discipline, not a test — the one
  shipped in-cluster example is openshell-gateway.)
- Namespace-gate removal is a monitoring outage for every workload in that
  namespace — the runbook lists currently-gated namespaces before any such
  change (today: `openshell`, `minilab-observability`).

## Test pinning

- The observability test suite asserts the two gate labels on every rendered
  ServiceMonitor/ScrapeConfig the pattern ships (existing pattern:
  test-observability-alerts.sh selector assertions).
- No assertion may introduce a blanket-include path (no wildcard selectors on
  the stack's resourceSelector/namespaceSelector).
