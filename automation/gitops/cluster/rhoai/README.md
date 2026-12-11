# rhoai

Red Hat OpenShift AI, trimmed to **one** thing: the MLflow tracking server
that receives the OpenCode agents' traces.

## What this adds, and what it deliberately does not

| Resource | Why |
|---|---|
| `Subscription rhods-operator` (`stable-3.x` → 3.5.5) | The `mlflowoperator` DSC component and the `mlflow.opendatahub.io` API only exist on 3.x. |
| `DataScienceCluster default-dsc` | `mlflowoperator: Managed`, `dashboard: Managed`, **the other 15 components explicitly `Removed`**. |
| `lightwell-mlflow-db` (Secret/PVC/Deployment/Service) | The MLflow operator does not provision a backend store; `backendStoreUriFrom` is required. |
| `MLflow mlflow` (cluster-scoped singleton) | The tracking server itself. |
| PostSync hook Job | Creates the MLflow experiment and patches its id into the shared collector. |

It does **not** install a collector, Tempo, or any UI plugin — those are
[`../lightwell-observability`](../lightwell-observability). It does not touch
the tenant chart at all.

## How a span gets from OpenCode to MLflow

Nothing in the agent configuration changes. OpenCode and the adapt-plan
sandbox already set `OTEL_EXPORTER_OTLP_ENDPOINT` to the shared collector, so
the fan-out happens one hop later:

```
OpenCode Sandbox ─┐
                  ├─OTLP/http→ lightwell-collector ─┬─OTLP/grpc→ Tempo gateway
adapt-plan pod   ─┘   (lightwell-observability)     └─OTLP/http→ MLflow Service
                                                                 (this chart)
```

Tempo keeps the cluster-wide span view the Perses dashboard reads. MLflow
renders the same spans as agent sessions. Both exporters authenticate with the
collector's own ServiceAccount token; each has its own queue, so MLflow being
absent or unhealthy never costs Tempo a span.

## The five things that actually bite

All of these were paid for on cluster `chwvl` against rhods-operator 3.5.5.

1. **The namespace label is the whole ballgame.** MLflow is workspace-scoped
   and a workspace *is* a namespace. Without
   `mlflow.opendatahub.io/workspace=true` on the collector's namespace, every
   single call — ingest, experiment create, experiment lookup — returns
   `404 RESOURCE_DOES_NOT_EXIST, Workspace '<ns>' not found`. That label is set
   by the `lightwell-observability` chart, not this one, which makes the
   failure look like it belongs to a chart that is perfectly healthy.

2. **404 here does not mean "wrong path".** Because of (1), a missing label
   404s *every* route, so probing paths to find the API tells you nothing until
   the label is on. The paths are not symmetric, and both are right:

   | Purpose | URL |
   |---|---|
   | Span ingest | `https://mlflow.<apps-ns>.svc:8443/v1/traces` — **no** prefix |
   | REST API | `https://mlflow.<apps-ns>.svc:8443/mlflow/api/2.0/mlflow/...` — **with** prefix |

3. **`experiments/search` is POST-only.** A `GET` returns a 404 *HTML* page, so
   a readiness probe written as a GET never goes ready and the hook spins to
   `backoffLimit` against a healthy server. The hook retries the real
   create-or-find call instead of probing.

4. **The MLflow CR is cluster-scoped** (`oc get crd mlflows.mlflow.opendatahub.io
   -o jsonpath='{.spec.scope}'`), a singleton, and must be named literally
   `mlflow`. That is why `backendStoreUriFrom` is a name/key reference with no
   namespace: the operator resolves it in the RHOAI applications namespace.

5. **`?sslmode=disable` in the backend-store URI is load-bearing.** The
   operator requires SSL by default and the stock OpenShift postgresql image
   does not serve it, so the migration Job dies with *"server does not support
   SSL, but SSL was required"*.

## Why the experiment id is patched, not templated

MLflow assigns experiment ids at creation time and they are **per workspace**,
so there is no correct value to template. The PostSync hook looks the real id
up and patches the collector's exporter header.

Keeping that patch alive took two mechanisms, and the obvious one is not
enough on its own:

1. **The chart does not render the header at all.** This is what actually
   works. Three-way merge only deletes a live field that appears in
   `last-applied`, so once the template stops declaring
   `x-mlflow-experiment-id`, the hook's value survives later syncs.

2. **`ignoreDifferences` on that JSON pointer**, so the now-undeclared live
   field does not read as `OutOfSync`.

> **`ignoreDifferences` + `RespectIgnoreDifferences` alone DO NOT work here.**
> Measured on `chwvl`, not assumed: with both set on the Application and the
> pointer correctly escaped (`otlphttp~1mlflow`), a sync still reset a patched
> id of `1` back to the templated value. `RespectIgnoreDifferences` does not
> protect a field that the desired manifest itself declares.

Rendering the header *empty* is not a safe middle ground either: MLflow treats
an empty value as missing and 422s the batch (`Field required`). That is still
far better than `"0"`, which would be **accepted** — a wrong-but-valid id
returns `200`, so spans would be filed under the Default experiment while every
counter reported success and the UI stayed empty. There is no
`x-mlflow-experiment-name` alternative; the id header is strictly required.

## Not needed on this cluster: the DSCI monitoring patch

The upstream openclaw chart patches `DSCInitialization.spec.monitoring` from a
hook Job, because RHOAI's precondition reports
`ClusterObservability operator must be installed` when COO is installed
cluster-wide in `openshift-operators`.

That did **not** reproduce here. The operator auto-created `default-dsci` with
`monitoring: {managementState: Managed, metrics: {}}` and it went
`Ready=True` on its own, with COO in `openshift-operators`. So this chart ships
no DSCI patch. If a future OCP/RHOAI combination does land in
`Ready=False/MissingOperator`, that is the thing to add back — and the
condition to judge by is `MonitoringStackAvailable`, never `MonitoringReady`.

## Checking it

```bash
# 1. The operator and the component
oc get dsc default-dsc -o jsonpath='{range .status.conditions[?(@.type=="MLflowOperatorReady")]}{.status} {.message}{"\n"}{end}'

# 2. The server
oc get mlflow mlflow -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'

# 3. The label that everything depends on
oc get ns -l mlflow.opendatahub.io/workspace=true

# 4. The id the hook wrote. EMPTY means the hook has not succeeded.
oc get otelcol lightwell -n lightwell-observability \
  -o jsonpath='{.spec.config.exporters.otlphttp/mlflow.headers.x-mlflow-experiment-id}{"\n"}'

# 5. Per-exporter span counters. The cheapest proof the fan-out works:
#    otlp/tempo and otlphttp/mlflow should both be climbing.
oc exec -n lightwell-observability deploy/lightwell-collector -- \
  curl -s localhost:8888/metrics | grep -E '^otelcol_exporter_(sent|send_failed)_spans'

# 6. Export errors, if any
oc logs -n lightwell-observability deploy/lightwell-collector | grep -i mlflow
```

### Reading the traces back over the API

Three traps, in the order they will catch you. A pod with a ServiceAccount
bound to `mlflow-operator-mlflow-integration` can run all of these.

**The trace search is a 3.0 API and `locations` must be objects.** The plain
form returns `{}` — not an error, just silently nothing — so it looks exactly
like "no traces arrived":

```bash
# WRONG: always returns {} even when traces exist
-d '{"locations":["1"],"max_results":20}'

# RIGHT
-d '{"locations":[{"type":"MLFLOW_EXPERIMENT",
                   "mlflow_experiment":{"experiment_id":"1"}}],"max_results":20}'
```

```bash
curl -s --cacert /var/run/secrets/kubernetes.io/serviceaccount/service-ca.crt \
  -H "Authorization: Bearer $(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" \
  -H 'X-MLflow-Workspace: lightwell-observability' -H 'Content-Type: application/json' \
  -X POST -d '{"locations":[{"type":"MLFLOW_EXPERIMENT","mlflow_experiment":{"experiment_id":"1"}}],"max_results":50}' \
  https://mlflow.redhat-ods-applications.svc:8443/mlflow/api/3.0/mlflow/traces/search
```

**`UNAUTHENTICATED` usually means your debug pod is stale, not that RBAC is
wrong.** A long-lived `sleep`-ing pod's projected token stops being accepted
(`Authentication with the Kubernetes API failed`) well before you expect.
Recreate the pod and re-run rather than re-grading the bindings.

**Check for an `error` key before trusting a count.** Both of the above return
HTTP 200 with a body that has no `traces` key, so a script doing
`d.get('traces', [])` reports `0` for an auth failure and for a bad query
shape alike. That is three different causes presenting as "the traces are not
arriving" while ingest is perfectly healthy.
