---
name: evaluations
description: "Publish, run, inspect, compare or debug Workflow Builder evaluation campaigns on dev. Use for Harbor task packages including SWE-bench, subject versions, scorers, provenance, DSPy offline inputs, timeouts and cancellation. Use kubernetes-capacity for admission policy and gitops for image delivery."
---

# Evaluations

Use Evaluations on `dev` for all new campaigns. Publish SWE-bench tasks
through Harbor. Preserve historical suites, instances, environment build
records, artifacts and execution history. Keep the old benchmark launcher,
coordinator, evaluator builds and standalone image pipelines retired.

Resolve the current workflow-builder/stacks source, runtime registry, desired
images, rendered manifests, and live capacity before using a model, version,
run ID, limit, or image reference.

## Architecture boundary

Keep the evaluation bounded context hexagonal:

- application services own campaign creation, admission, cancellation, cleanup,
  and read models;
- ports describe catalog, campaign persistence, Dapr orchestration, capacity,
  OCI environments, scorers, lineage, and cleanup;
- Postgres, Dapr, capacity-observer, registries, Harbor, Hugging Face,
  Tekton/Kueue, and lifecycle control are adapters;
- domain/application code must not import Kubernetes, registry, Dapr SDK, or
  database clients;
- Python orchestrator domain/ports stay separate from Dapr and HTTP adapters.

The durable tree is campaign -> shard -> trial -> ordinary dynamic-script
workflow -> scorer workflow. Subject execution must reuse the normal workflow
engine. Reference answers, expected patches, and verifier scripts are
scorer-only; never place them in subject input.

Read first:

- workflow-builder `docs/evaluation-control-plane.md`
- workflow-builder `docs/agent-runtime-comparison.md`
- stacks `docs/evaluation-control-plane.md`
- workflow-builder `src/lib/server/application/domain/evaluations/`
- workflow-builder `src/lib/server/application/ports/evaluation-control-plane.ts`
- workflow-builder `services/evaluation-orchestrator/`
- stacks `packages/components/workloads/evaluation-control-plane/`

## Runtime topology

A subject's execution topology is a registry fact, resolved once at publish and
frozen into the immutable subject version as its `executionProfile`
(`wfb.evaluation-subject-execution/v1`). Domain and application code consume
that frozen value through ports and never read the runtime registry,
Kubernetes, or the environment; only the subject-runtime adapter resolves it.
`evaluation-runtime-topology-boundary.test.ts` enforces that split. A subject
predating the frozen contract is rejected outright — there is no inference
fallback and no migration.

Read `services/shared/runtime-registry.json` for the live set rather than
trusting a remembered list. Current runtime topologies:

- `dapr-mastra` — platform `defaultRuntimeId` (`hostMode: harness`,
  `workspaceBackend: agent-substrate`). The LLM loop runs on the replicated
  `dapr-mastra-harness` Deployment and tools run in a per-session gVisor Agent
  Substrate actor microVM (`ate-system` `WorkerPool/gvisor-dev`).
- `dapr-agent-py` — `legacyDefaultRuntimeId`
  (`hostMode: harness`, `workspaceBackend: agent-substrate`). The LLM loop runs
  on the replicated `dapr-agent-harness` Deployment and tools run in a
  per-session gVisor Agent Substrate actor microVM, with no per-session Kueue
  pod.
- `claude-executor-py`, `codex-executor-py`, `google-executor-py` —
  durable executors with per-session pods and shared harness routes. Confirm
  each route and isolation choice against the deployed registry and receipt.
- `cua-agent-py` and `cua-browser-agent-py` declare device or browser
  requirements. Check subject eligibility before promising an evaluation.

The current registry maps evaluation subjects to
`pod-local-with-output-sync` and `retained-patch`. Those fields describe the
patch handoff. Read actual placement from runtime and admission receipts.
A runtime entry alone does not make a workflow available.
The retired Browser Use service is separate from CUA and browser MCP.

Check the following when publishing.

- The provider-budget observer app-id is derived from the runtime's `hostMode`
  and `mainContainerName` (`dapr-agent-py` harness descriptors resolve
  `harnessAppIdForRuntime`, default `dapr-agent-harness`; other runtimes resolve
  to null) and is frozen with the profile. Changing a subject's topology
  requires a republish; editing a live runtime never re-points an
  already-published subject.
- To compare topologies, vary the subject and keep the dataset, task,
  budgets, repetition count and scorer versions fixed. Check differences
  in execution receipts before attributing a score change.

## Choose a saved coding workflow

Use the authenticated project from `get_workflow_context`. Inspect
`list_evaluation_definitions` before selecting or publishing a definition.

- For a new publication, choose an ID from the returned `workflows` list.
  Names can repeat. The UI and Workflow MCP use the same catalog.
- If the list is empty, stop before publication. You can still inspect a
  dataset, read campaign results and check capacity. The old built-in
  coding template depended on a retired workspace service.
- A project workflow must use the dynamic script engine and declare
  `meta.evaluationSubjectContract=coding-task-v1` and
  `meta.agentContractProfile=thin`. Its script needs one exact
  `agentContractProfile: "thin"` marker and supported actions. Metadata
  alone cannot establish that it isolates task inputs or transfers a patch.
  Qualify both with a control task and a withheld scorer.
- For an existing definition, read
  `subjectReadiness.staleSubjectVersionIds`. A missing or edited workflow,
  a script that cannot be parsed or a retired action can block a new run.
  Preserve the previous subject, campaign and results. Publish a new version
  against the supported workflow after verifying its saved digest.
- Keep graph tooling, planner scoring and old campaign evidence separate
  from workflow provisioning. Replaying an archived template cannot
  restore the workspace or its runtime.

## Campaign workflow

1. Call `get_workflow_context` and verify the intended workspace and scopes.
   Check workflow and subject readiness as described above. Reuse a
   matching definition only when its subject version is still available.
2. Call `inspect_harbor_evaluation_dataset` with a registry reference, the
   selected task window and `executionNetworkMode`. Choose `preserve` for
   upstream bytes. `sealed` derives a new package with a public environment,
   no-network agent and public verifier. Review required capabilities.
3. With `workflow:write`, call `publish_harbor_evaluation_definition` with
   the same input, `workflowId`, `agentId` and the exact `agentVersion`.
   Confirm `deadlinePolicy` and record the new IDs and digests.
4. Check linux/amd64 image digests, validation receipts and
   `/workspaces/<slug>/capacity/debug`. Requested concurrency is a ceiling.
   Admission requires fresh quota and physical headroom. A deferred start
   is durable intent. Do not launch a duplicate.
5. With `workflow:execute`, call `launch_evaluation_campaign` with the
   definition ID, subject version IDs and a bounded concurrency ceiling.
   Use `list_evaluation_campaigns` and `get_evaluation_campaign` to follow
   the ordinary workflow, trial, scorer, evidence and cleanup.
6. Use `cancel_evaluation_campaign` for the whole tree. Confirm terminal
   outcome and cleanup. `retry_evaluation_failures` creates a fresh campaign
   for retryable infrastructure failures. Never rewrite a score or edit rows.
   Read tools require `workflow:read`. Script-spawned sessions suppress the
   write and execute tools.

A session count in Capacity is an upper bound for one execution class. To
size a campaign, match its queue and class and inspect the campaign's capacity
decision. It uses the peak request for each resource across subject and harness
stages. The verifier can limit trial concurrency even with idle agent hosts.

Campaigns also appear in unified Runs. Use the campaign detail for frozen
snapshot, capacity arithmetic, campaign score/performance analytics,
environment artifacts, and lineage; use Runs for the common activity and trace
lens.

UI ownership is deliberate:

- Dashboard and Runs show the campaign parent and its ordinary workflow child
  once a trial reaches subject execution.
- Workflows is the reusable-definition catalog. It shows `Evaluation coding
  subject` and its recent ordinary child executions, but must not duplicate the
  campaign parent.
- A campaign parked on environment preparation or capacity has no ordinary
  workflow child yet, so it belongs only in Dashboard/Runs and Evaluations.

## Publishing and immutable identity

Publishing is content-addressed, so most publish failures are identity
failures. Check these before debugging a 422 or a prepare-time digest error:

- `HARBOR_EXECUTION_PROFILE_VERSION` (in `domain/evaluations/harbor.ts`) is
  part of the derivation identity. Bump it in the same change that alters the
  derivation output; otherwise publishing the changed derivation collides with
  the stored version and fails `already exists with different content`.
  Datasets derived under an older profile keep their immutable identity — only
  new publishes take the fresh version key.
- `provenance.requestedReference` is excluded from the dataset content digest
  by `evaluationDatasetContentIdentity`. The caller's spelling of a registry
  reference (`name` versus `name@sha256:...`) is provenance, not content, so a
  second publish of the same resolved package attaches a new subject to the
  existing dataset instead of tripping the duplicate guard. Never fold that
  field back into the digest.
- The catalog checks the selected workflow before resolving a package
  and again when publishing. A retired action makes even a digest-matched
  version stale. Never change a stored subject or pin in place.

## Environment artifacts and readiness

An artifact row advances `importing -> building -> validating -> ready` only
while something polls the compatibility adapter for it. A cancelled campaign, a
failed launch, or a BFF restart leaves nothing polling.

- The `*/2` lifecycle reconciler (stacks
  `CronJob-evaluation-lifecycle-reconciler.yaml` posting to
  `/api/internal/evaluation-control/reconcile`) reconciles stale in-flight
  artifacts alongside cancellation, harness failures, and preparation. A stale
  build is re-requested a bounded number of times and then set `failed` with an
  error, so readiness stops waiting instead of parking forever. Retry
  bookkeeping lives in `provenance.reconciliation` (`retryCount`,
  `lastRequeueAt`, `lastRequeueReason`); an absent key means never requeued.
- That route returns 503 while any lane still has pending durable intent, and
  the CronJob uses `curl --fail`. A red reconciler Job is visible unconverged
  intent, not necessarily a broken lane; read the per-lane `pending` arrays.
- Readiness surfaces the waiting set per task as `waitingTaskCases`
  (`taskCaseId`, `stage`, `retryCount`, `lastRequeueAt`). A campaign parked on
  environment preparation with a climbing `retryCount` is a build problem; a
  flat `retryCount` with no reconciler activity is a lane problem.
- Compatibility-validation TaskRuns and their pods are garbage-collected one
  hour after completion (stacks `CronJob-evaluation-taskrun-cleanup.yaml`). The
  validation receipt is persisted on the environment row before the TaskRun
  goes terminal, so the TaskRun is a short forensic window and never the
  record. A missing TaskRun is not a lost validation.

## SWE-bench and other Harbor tasks

- Freeze the registry reference, window, network mode, content digests,
  source revision and environment receipt. Confirm the official SWE-bench
  harness and image when comparing against official results.
- Follow the evaluation artifact manager's readiness receipts for source
  validation, optional hub `evaluation-environment-compatibility-build`
  and dev validation. Preserve ignored image-baked dependencies.
- Check actual egress evidence before declaring a sealed run hermetic.
  Treat a successful public-source lookup by the subject as contamination.
  Preserve the evidence, exclude the result and investigate before rerunning.
- Keep tests, verifier commands, solutions and credentials behind the scorer
  boundary. Inspect `verifier.execution`, logs, reward files and provenance.
  Current subjects use patch replay. A shared image alone does not transfer
  installed packages or the whole filesystem. A missing or malformed reward
  differs from a valid zero reward.
- The default `verify-partial` attempts capture before scoring a timeout.
  The production capture port still uses the retired OpenShell adapter.
  Check for a real capture receipt. Failed capture produces a subject
  timeout error. Choose `terminate` at publication for cleanup without scoring.
- Confirm execution-scoped cleanup, Kueue release and retained results.
  For actor collection see `agent-substrate`. The old benchmark tables no
  longer protect actors. Never remove a live session or a pinned checkpoint.

## DSPy

DSPy is an optional offline optimizer adapter. It may propose versioned
instructions, demonstrations, plans, or dynamic scripts, but it must not call
`action()`, save workflows, access credentials/Kubernetes, or own Dapr
execution. Publish each candidate as an immutable subject and compare it in a
canonical campaign. Select/promote from canonical scores only.

For dynamic-script authoring, keep the reviewed platform contract fixed and
optimize `SelectActions -> DraftScript -> RepairScript`. Apply deterministic
validation/action-schema gates before semantic scoring. Start with a baseline
and BootstrapFewShot, then GEPA for feedback-rich failures; compare MIPROv2 only
when joint instruction/demo search is justified. DSPy `compile()` remains an
offline batch activity, not a Dapr workflow scheduler.

## Cancellation and terminal truth

Use the campaign owner for cancellation. The lifecycle adapter handles the
ordinary child, and the harness cleanup port handles verifier work. Check
the terminal trial, campaign and lineage receipts after the resources are
released. The reconciler retries abandoned cleanup. A reset of execution
state must preserve stored results and evidence. Never emulate it with SQL.

Dapr `COMPLETED` does not prove product success: a workflow can return an error
envelope. Require the explicit terminal outcome and scorer evidence. Never
infer terminal rows from a missing Dapr instance or edit them to unblock the UI.
Cancellation of an already terminal campaign is an idempotent no-op. If a
terminal row moves back to `cancelling`, treat that as a lifecycle defect; both
the application service and persistence adapter must protect the terminal
outcome boundary against a late-write race.

## Campaign analytics

Campaign detail consumes the canonical analytics application port with the
exact project and campaign ID. It must not query Postgres, ClickHouse, Kueue,
or trace storage from presentation code. Use the authenticated
`/api/evaluation-analytics?range=all&campaign=<campaign-id>` projection when a
machine-readable view is needed.

Interpret the page precisely:

- campaign wall duration and summed trial duration are different; their ratio
  makes parallel overlap visible;
- the headline token count is input plus output, while cache read and cache
  creation remain separate provider-accounting facts;
- canonical session events own LLM calls, tool calls/errors, first-LLM and
  first-tool latency, and per-trial trace links;
- observed peak CPU/memory is not a Kubernetes request, Kueue reservation, or
  capacity decision;
- direct API cost is shown only from the campaign's frozen rate-card basis;
  subscription and unknown subjects remain explicitly unpriced; and
- compare one exact scorer-version and metric at a time. Never average values
  across scorer versions or scales.

Use the interactive metric bars and outcome filter to find outliers, then open
the selected ordinary workflow trace. Missing usage or duration on a terminal
trial is a data-quality fault, not a zero observation.

## Diagnosis order

1. Campaign snapshot, status, cancellation intent, and lineage.
2. Environment artifact discovery/resolution/build/validation receipt, plus
   `waitingTaskCases` and `provenance.reconciliation` for anything in flight.
3. Fresh capacity decision and Kueue admission condition.
4. Trial ordinary workflow execution, session, workspace, frozen
   `executionProfile`, runtime image, and Dapr sidecar/workflow worker
   readiness.
5. Subject output/patch and scorer plan.
6. Harness TaskRun, `verifier.execution` mode, verifier logs, callback/event,
   and score provenance.
7. Cleanup receipt and reconciler result.

This order separates build waiting, capacity parking, runtime failure, subject
failure, scorer failure, and cleanup convergence without mutating evidence.

For a Dapr multi-app error saying an orchestrator was not registered, verify in
this order: the target worker calls `register_workflow(..., name=<exact
versioned public name>)`; the parent uses that same name with the target
`app_id`; both apps are in the same namespace and share the same actor state
store; then inspect `WorkflowAccessPolicy`. A Python bound-method name is an
implementation detail and must never become the cross-app durable identity.

Upstream provider errors (for example repeated HTTP 500s tripping the circuit
breaker) surface as trial `error`, not as a topology or scorer fault. Rerun the
campaign rather than republishing definitions.

## Safety and delivery

- Do not roll workflow, evaluation, scorer, harness, or runtime images during a
  proof campaign whose replay depends on them.
- Do not expose provider keys, dataset secrets, expected answers, patches from
  private data, internal tokens, or kubeconfigs.
- Use `kubernetes-capacity` for quota/cohort/PSI tuning, `gitops` for builds and
  Argo delivery, `runtime-conformance` to verify a runtime before a subject
  depends on it, and `workflow-builder` for non-evaluation workflow behavior.
- Never resize, reprovision, replace, or delete Hetzner servers. Software
  upgrades use separately authorized in-place Talos procedures.

Completion evidence must link source SHA -> hub PipelineRun -> GHCR digest ->
release pin/render -> Argo sync/health -> live image/env -> canonical campaign.
Record task coverage, subject/runtime/topology/model identity, effective
concurrency, environment digests, scores/provenance including
`verifier.execution`, terminal lineage, and final absence of TaskRuns,
Workloads, Sandboxes, leases, and active workflow resources.
