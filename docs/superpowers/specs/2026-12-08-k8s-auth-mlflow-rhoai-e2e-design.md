# k8s_auth e2e test with the MLflow of RHOAI

Story: TRACING-7064 (epic TRACING-6994). Date: 2026-12-08. Status: approved by the user on 2026-12-08.

Related: [the extension design](2026-11-26-identity-aware-ingestion-k8s-auth-design.md) ("Findings from the MLflow run"), `.ai/spec/what/identity-aware-ingestion.md` ("MLflow run"), QE PR [openshift/distributed-tracing-qe#184](https://github.com/openshift/distributed-tracing-qe/pull/184).

## Intent

PR 184 runs MLflow from the RHOAI image as a plain Deployment, with roles that the test makes up. A customer runs the MLflow that the RHOAI operator deploys and grants access with the roles that RHOAI adds to OpenShift. The test must run the gateway against exactly that, so that it shows the use case as customers have it. There is one test; the CI job installs the RHOAI operator.

## Decisions of the user

- One test only, in PR 184 (`k8sauthextension-mlflow`), which replaces the plain Deployment.
- The CI job installs the RHOAI operator (`rhods-operator`).
- The test creates the MLflow of RHOAI itself in every run, and deletes it at the end.

## Goals

1. MLflow as RHOAI deploys it: the `MLflow` resource (cluster scoped, the name must be `mlflow`) in `redhat-ods-applications`, with the certificate of the OpenShift service CA.
2. Access granted only with the roles of RHOAI and OpenShift, plus one Role that names an experiment.
3. Every scenario in the table below, over HTTP and gRPC where the table says so.
4. The checks of PR 184 stay: the denials reach the sender, no request that the gateway rejected reaches MLflow, no token in any log.
5. A fresh MLflow in every run on CI; a dev cluster that already has the RHOAI MLflow still works.

## Non-goals

- No change to the OpenShift CI jobs in this PR. No job has `k8s_auth` yet; adding RHOAI to the operator list of the 3.13 jobs is a follow-up (see "CI").
- No RHOAI dashboard, route or workbench. The senders are pods in the cluster.
- No change to the extension.

## Anti-goals

- A test that changes or deletes RHOAI resources that it did not create.
- A test that turns on RHOAI monitoring, which would create collectors on the OpenTelemetry operator under test.
- A pass that depends on data of an earlier run.

## Approaches (decided)

- **The test creates MLflow (picked).** CI only installs the operator. Each run starts with an empty MLflow and the test also works on a dev cluster with the operator. Costs about 2 to 4 minutes per run.
- CI sets MLflow up: a simpler test, but a new CI step, and the MLflow data is shared between runs.

## Setup

1. Fail early with a clear message when the RHOAI operator is not installed (no `DataScienceCluster` CRD).
2. A script creates what is missing, and labels everything it creates with `chainsaw-k8sauth-mlflow/created: "true"`:
   - `DSCInitialization` with monitoring `Removed` and the trusted CA bundle `Managed`, as in the spike;
   - `DataScienceCluster` with only `mlflowoperator` `Managed`;
   - the `MLflow` resource as the RHOAI 3.5 docs show it for tests (SQLite on a 10 GiB volume), plus `serveArtifacts: true`, which the validation needs.

   An existing `DataScienceCluster` with MLflow not `Managed` fails the test; the test does not change it. So does an existing `DSCInitialization` whose applications namespace is not `redhat-ods-applications`, and any existing resource that is being deleted. An existing `MLflow` is used as it is.
3. A cleanup script deletes only the resources with that label: `MLflow`, then `DataScienceCluster`, then `DSCInitialization`.
4. All RBAC is created before the first request of any sender, because MLflow keeps each access decision for 300 seconds.
5. The experiment names are fixed, because the Role of one sender names an experiment. Each run gets a random run ID instead, which every trace of the run carries in its `test.case` tag, so a reused MLflow cannot mix in the traces of an earlier run. A test namespace that an interrupted run left behind fails the test at the gateway step, because its collectors would keep the IDs of that run; delete it before running again.
6. The gateway trusts MLflow through a ConfigMap that OpenShift fills with the service CA (`service.beta.openshift.io/inject-cabundle`). The gateway keeps the certificate that the test makes for its own receivers.

RHOAI treats every namespace as an MLflow workspace, so the workspace namespaces need no label.

## Scenarios

Senders are service accounts in the test namespace. The workspaces are `team-a` and `team-b`. "Fixed" is the pipeline that only authenticates and sets the workspace and experiment of team-a; "forward" checks the workspace that the sender names and forwards both MLflow headers.

| Sender, grant | Pipeline | Expected | Over |
|---|---|---|---|
| `edit` in team-a | fixed, forward to team-a | stored in the experiment of team-a | HTTP, gRPC |
| `admin` in team-b | forward to team-b | stored in the experiment of team-b | HTTP |
| `mlflow-operator-mlflow-integration` in team-a (what RHOAI binds for workbenches) | forward to team-a | stored | HTTP |
| `view` in team-a | fixed | 403 from MLflow | HTTP |
| `view` in team-a | forward to team-a | denied by the gateway | HTTP |
| no binding | fixed | 403 from MLflow | HTTP, gRPC |
| no binding | forward | denied by the gateway | HTTP |
| Role with `update` on the experiment of team-a by name | fixed | stored (MLflow checks the name) | HTTP |
| same | forward | denied by the gateway (it cannot know the name) | HTTP |
| `edit` in team-a | forward to team-b | denied by the gateway | HTTP, gRPC |
| `edit` in team-a | forward to a workspace that does not exist | denied by the gateway | HTTP |
| `edit` in team-a | forward, experiment of team-b in the workspace of team-a | 404 from MLflow | HTTP |
| `edit` in team-a | forward, no workspace header / the header twice | rejected by the gateway | HTTP |

Also checked: an answer to a request that the gateway rejected comes from the gateway, not MLflow; the access log of MLflow shows none of those requests; no line of the logs of the gateway, MLflow and the sender collectors has a token.

Tried and dropped: a sender that uses MLflow's own Python library to send its traces with OTLP to the gateway. The MLflow 3.14.0 image of RHOAI has the OpenTelemetry SDK but no OTLP exporter package, so the library cannot send OTLP from that image.

## CI

- The Konflux integration tests need no change: they run the tests of the product branch.
- The optional upstream jobs `e2e-ocp-4-22`, `e2e-ocp-4-23` and `e2e-ocp-5-0` in openshift/release run all of `tests/e2e-otel`. Before they are triggered after the merge, they must skip the test, or install RHOAI where it ships (4.22).
- Follow-up, not in this PR: add RHOAI to the operator list of the 3.13 jobs, with `DISABLE_DSC_CONFIG=true` so that RHOAI creates no `DSCInitialization` with monitoring:
  `{"name": "rhods-operator", "source": "redhat-operators", "channel": "stable-3.x", "install_namespace": "redhat-ods-operator", "target_namespaces": "", "operator_group": "rhods-operator", "config": "{\"env\": [{\"name\": \"DISABLE_DSC_CONFIG\", \"value\": \"true\"}]}"}`
- RHOAI 3.x (channel `stable-3.x`, 3.3.0 to 3.5.4) is in the catalogs of OCP 4.19 to 4.22 only (Pyxis, 2026-12-08). OCP 4.18 and older have only older channels, and 4.23 and 5.0 have no RHOAI yet. Of the OCP versions of the current jobs (4.12, 4.18, 4.20 and 4.22), only 4.20 and 4.22 can run the test; jobs on the other versions must not install RHOAI and must skip the test.

## Left to the builder (decided)

- How to wait for MLflow: setup waits until the `MLflowOperator` of its `DataScienceCluster` is ready, then until the `MLflow` resource is `Available`. It does not probe the server-info endpoint; the experiment script retries its first REST call instead.
- The access log of the RHOAI MLflow has the same request lines as the plain Deployment (`"POST /v1/traces HTTP/1.1"`), so the request count works unchanged.
- Timeouts: 25 minutes for the setup step, 25 minutes for the cleanup step and 10 minutes for the step that creates the experiments.

## Finding: deleting the DataScienceCluster can leave MLflow stuck (RHOAI 3.5.4)

When the `DataScienceCluster` is deleted directly, the cluster-scoped `MLflowOperator` component can stay in `Terminating` for good: its finalizer `mlflow.opendatahub.io/mlflow-operator-protection` belongs to the MLflow operator, which is removed before it drops the finalizer. The next run then hangs when it creates the `MLflow` resource before the new MLflow operator has cleared the old component, because the operator keeps the finalizer while any `MLflow` exists.

The test handles this:
- Cleanup first sets `mlflowoperator` to `Removed` in the `DataScienceCluster` that it created and waits until the component is gone. Only then does it delete the `DataScienceCluster`. In every run this let the operator drop its own finalizer.
- As a last resort, cleanup removes that one finalizer. It does so only from a component owned by a `DataScienceCluster` that the test created, and only when no `MLflow` resource is left. Cleanup fails the run if the component is still there at the end, or if it cannot check.
- Setup waits until the component of its own `DataScienceCluster` is ready before it creates the `MLflow` resource.

The race is a bug of RHOAI and worth reporting to the RHOAI team.

## Before the first run on the dev cluster

The cluster had the spike's RHOAI resources (not labeled by the test) and the spike's namespaces `mlflow-gateway`, `mlflow-standalone`, `mlflow-team-a` and `mlflow-team-b`. With the user's approval, they were deleted on 2026-12-08 before the first run, so that the runs tested the create and delete path.
