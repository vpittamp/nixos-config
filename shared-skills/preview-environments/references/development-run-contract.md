# DevelopmentRun Contract

Use this reference when operating or changing the canonical preview development
path. Source types and live receipts remain authoritative.

## Public Operations

| Operation | Purpose |
| --- | --- |
| `development_run_list` | List DevelopmentRuns in the authenticated workspace. |
| `development_run_start` | Compile and persist immutable run authority. |
| `development_run_get` | Read the plan, phase, gates, receipts and available actions. Use `view: "summary"` with `runId`. For `waitFor` choose a state, `"isFinal"` for the outcome or `"settled"` for terminal obligations. Inspect `wait.reached` before proceeding. |
| `development_run_apply` | **Recovery-only** apply for runs without an interactive source-delivery session (rejected with `development_run_apply_supervised` when a supervised builder/watcher owns apply). |
| `development_run_follow_output` | Read bounded exact-generation signals. |
| `development_run_submit` | Preflight and create policy-owned linked delivery. |
| `development_run_cancel` | Stop the run and execute compiler-owned cleanup. |
| `development_run_checkpoint` | Persist a point on the same run. |
| `development_run_fork` | Create a new run with explicit parent provenance. |
| `development_run_handoff` | Attach an authorized persistent session to the run. |
| `development_run_reproduce` | Start from sealed evidence and declared baselines. |

There is **no `development_run_verify`** tool: verification executes
automatically after validation inside the workflow. Every mutation requires an
idempotency key. A duplicate returns the original receipt. The server owns
environment tuple, repositories, revisions, adapters, runtime identities,
workspace, credentials, delivery coordinates, and policy.

## Internal Workflow Boundary And Shared Primitives (`#5790`)

The seeded `preview-host-development` workflow is not a launch surface. It
accepts only:

- `development/workspace-seed`
- `development/execute-phase` with `prepare`, `apply`, `observe`, `verify`,
  `deliver`, or `cleanup`

Post-`#5790`, `DevelopmentRun` delegates receiver ownership, syncing,
verification, and delivery to the same shared preview primitives used by
interactive/CLI workspace attach ([Preview Workspace Attach contract](preview-workspace-attach-contract.md)):

- **`PreviewWriteLease`:** acquires a non-expiring `holderKind: "development_run"`
  lease (single-writer exclusive against `session`, `cli_worktree`, and
  `head_seed`; released on terminal cleanup or admin force-takeover).
- **`PreviewSourceSync` & `preview_source_state`:** computes `appliedDigest`
  from post-sync live `hostReceiver.manifest()` `treeSha256` across all synced
  services (failing closed on evicted leases) and persists durable MinIO
  overlays under `sourceKind: "development_run"`.
- **`PreviewVerificationSuite`:** brackets validate/verify phases with
  `reversible-prepare` (never `commit-on-pass` during verify, so capture,
  repair rounds, and terminal delivery never deadlock on frozen receivers) and
  persists `status: "blocked"` (`source-mutated-during-verify`) on mid-verify
  source edits.
- **`PreviewDelivery`:** verifies the live digest against the passing receipt,
  preserves `branch-head` `baseRevisionPolicy` for seeded runs, and commits
  receiver freeze only on terminal delivery after source bundle promotion.

Receiver routes, SEA adoption, and dev-sync scripts are internal adapters.
Adding a target extends the catalog/adapter registry, not the public schema.

## Factory placement and GitHub operations

Read the recorded attempt lane, plan, generation, target IDs and exposure.
The builder's runtime, its workspace, and the services under test are separate
choices. The factory normally requests an ephemeral `app-live` generation
at the pinned baseline. Its service adoption uses the same routing adapter
as interactive attach. Check actual hybrid bindings for each service.

Check the recorded attempt placement before launch, including a capacity
wait. The builder, the service receiver and verification can run in three
different places. A supported, policy-authorized first build can use an
isolated service and a separate software-build worker. Keep fixtures,
browser runs, runtime targets, rework and unqualified dependencies on the
vCluster. Preserve existing bindings on resume. Keep namespaced
infrastructure development on `system-live`.

The default Workflow Builder actor has 4 GiB shared with Vite. Its full
`check` declares 5120 MiB and 300 seconds. Dev's vCluster receiver has
an 8 GiB limit. For an isolated check verify the 12 GiB worker's image,
lock, command, catalog and applied source digests. Match the run, writer,
generation and cleanup receipt. An inline smoke test cannot replace that
check. Never attach a second writer to repeat a factory validation.

When a GitHub step fails, distinguish these operations.

- PR or branch inspection uses the preview's source loader. See
  [Placement and source loading](preview-workspace-attach-contract.md#placement-and-source-loading).
- DevelopmentRun source materialization uses the dedicated preview workspace
  seed endpoint. Check the pinned baseline and any bound rework head.
- Factory publication uses a short-lived command grant for the author
  helper, scoped to the session and expected branch head. Check expiry,
  helper startup, the returned commit and the publication effect ledger. Verify the branch
  and PR before retrying any ambiguous result. A successful checkout does
  not demonstrate publication authority.

## Durable Identity

Every receipt and output cursor binds at least:

- DevelopmentRun ID and workflow execution ID
- PreviewEnvironment UID, request ID, platform SHA, source SHA, and catalog
  digest
- ChangeSet and Generation
- DevelopmentPlan and adapter provenance
- selected target and builder profile
- idempotency key and command sequence

Never correlate by display name alone. Recreating a preview name creates a new
generation and invalidates old cursors and capability leaves.

## Output Contract

Signals are `process-log`, `compiler-diagnostic`, `health`, `trace`,
`prompt-content`, `tool-content`, `metric`, `browser-console`,
`browser-network`, and `deployment`. Reads use opaque cursors, maximum item and
byte bounds, and exact signal selection. A cursor cannot cross generation or
signal selection.

Expected prompt and tool content remains visible. Redaction is limited to
credential-shaped fields and embedded credential values. Missing output should
be fixed at the adapter or telemetry boundary, not normalized into unbounded
pod-log access.

For supervised delivery, one composite content digest covers the primary
checkout and every imported repository. The watcher writes the same membership
and verdict into each checkout. `await-sync` from the edited checkout must prove
that exact digest before observation; it is read-only and never creates another
apply path.

Policy, scope, and admission failures are permanent verdicts for the digest.
Command-gate transitions and responses explicitly marked `retryable` defer the
same digest and use a fresh operation identity on the next bounded watcher
attempt. The Dapr activity layer does not independently replay a persisted
privileged-preview verdict. Returning from a rejected tree to the prior
successful digest requires exactly one recovery apply before `applied` is
published.

Browser screenshots and named observations are persisted and deduplicated while
an interactive CLI remains active, and Dapr Agent / durable executor browser
tools persist their evidence after tool calls (shell-free executor browser
critic and capture agents route to Tier A shared `*-executor-harness`
Deployments under `runtimeIsolation: "auto"`, `#5612`). Direct runs also expose
caller verification-route observation (`#5439`) through the canonical
observation boundary. Terminal video flush and package sealing (`run-archive`
60s sweep / 30s telemetry grace, `#5377`; `v3` `wfb_cuse_v1` redaction,
`#5366`) complete the record but are not the first capture boundary.

Choose one of the five public builder profiles. New runs default to
`codex-executor-py`. The other durable executors are `claude-executor-py`
and `google-executor-py`. The two shared harness profiles are `dapr-mastra`
and `dapr-agent-py`. Check the stamped runtime of an existing run.

For the optional Google workspace trial, use a manual `development_run_start`
with `builderProfile: "google-executor-py"` and
`builderAgent: "google-executor-py-substrate-development-v1"`. Check that the
platform builder is published and the deployed executor supports
`google-development-hand/v1`. The host pins its ID, version and workspace
protocol. The user's linked Google account stays on the harness. The isolated
actor owns `/sandbox/work/repo`. Only the platform builder can opt in.
Leave the five default builders and factory profile unchanged.

In **Development runs**, an admin can open **New run**, choose **Google
Executor**, then select **Agent Substrate**. The default is **Dedicated pod**.
Switching builders resets the workspace selection. **Targets** shows the
preview service locations. Expand a run for its session workspace, pinned
builder and verification receipts. Use the current builder session for sync.
Handoffs of a pinned run keep that version. Start a new run to change it.

Read `builder.workspaceKind` from the current `development_run_get` summary.
For `actor`, use `DevelopmentReadySync`, `DevelopmentAwaitSync` and
`DevelopmentFollowOutput` in that builder session. Hand off to validation
with `DevelopmentCompleteSource`. For `pod`, use the dedicated builder's
supervised CLI. If the observation is missing or stale, refresh the run
before choosing a command. A profile alone cannot identify a workspace.

Read the service locations independently in `generation.serviceReceivers`.
If `generation.receiversOmitted` is positive, read the full run. Use a fresh
`get_preview_environment` for live routing. The optional `checkPlan` is a
reservation. Confirm execution from the validation receipt, applied digest,
worker identity and cleanup proof.

When `waitFor` is `validation-repair`, finish the edits and end the turn.
The workflow sends a repair message to this session. Ordinary pending or
deferred delivery can resume with `DevelopmentAwaitSync`. An automatic
recovery copy (`awaiting-ready`) still needs `DevelopmentReadySync`.

For a successful Google delivery, check the final `session.development_delivery`
event for `delivered` or `nothing-to-deliver` with a verified explicit
declaration. The host's `currentSourceDigest` binds the latest delivered apply to the
full checkout scan. A newer queued apply invalidates the old operation.
All `source-sync.v1` targets must agree on a single `appliedDigest` for the
current run, execution and generation. That digest covers projected files,
so it can differ from the checkout scan. A missing receipt blocks success.

The application runs in the preview. The host session owns the checkout
and source delivery. For an actor-backed session check the
assigned `substrate://<atespace>/<actor>` reference, delivery of the requested
checkout before the first turn, activation and exact-generation sync.
For a dedicated pod check its generation and readiness. A shared harness can
be healthy while the session actor is missing. Stop if the actor changed
between preparation and activation. Use the run's recovery controls and
inspect its source receipt before proceeding. Never substitute the harness
address for a workspace or start a second watcher inside a preview.

Inside a PreviewEnvironment (`PREVIEW_RUNTIME_EGRESS_URL`), those headless
durable executors automatically default omitted or `"user_subscription"`
`authMode` to `"preview_broker"` (inert key `preview-broker-inert` over
multi-protocol `preview-runtime-egress:7000`, with `google-executor-py` running
a pure-Python native Gemini runner under Restricted PSS without spawning `agy`,
`#5781`/`#5792`/`#5795`); physical-dev host builders keep `cliAuth` OAuth.

Deterministic intent scoping resolves explicit paths, parameterized routes,
nearest tests, and repository boundary files (`development-intent-scope/v1`),
and workspace seeding attaches the deterministic per-main-SHA cached repo graph
built by `scripts/code-graph/build-graph.py` at
`<work_dir>/.code-graph/{graph,manifest}.json` (`#5375`). Broad requested
scopes are fallback bounds; only a named unresolved dependency authorizes
expansion.

## Terminal Contract

Success means required gates and delivery receipts passed, persistent changes
were built and reconciled when applicable, runtime behavior was verified on a
fresh generation/session, terminal evidence sealed, and cleanup completed.
`COMPLETED` workflow status, a green pod, or a created PR is insufficient alone.

An infrastructure no-op does not acquire ownership or run readiness. Cleanup
orders application adoption release before infrastructure restoration and must
restore the exact baseline before ArgoCD resumes.

Current-generation verification persists a generation-fenced accepted-source
candidate before optional demo capture or delivery. General run writes preserve
it, execution rebind clears it explicitly, and a downstream artifact failure
may retry against the accepted SHA without recapturing or releasing source.

An attached interactive session is owned by its active DevelopmentRun.
Independent stop is refused with 409 `active_development_run_session`; cancel
through the parent. Direct stop is allowed after the run is `delivered`,
`submission-ready`, `failed`, or `cancelled`.

Cancellation is persisted by the host before a runtime-specific local
preemption is attempted. Closing provider I/O and emitting
`agent.turn_preempted` can shorten the active turn, but neither is terminal
authority; the DevelopmentRun remains pending until durable runtime closure,
physical restoration, and the evidence seal converge.

After cancellation, read the same run with `waitFor: "settled"`. Check
`progress.builderClosureComplete`, `progress.previewCleanupComplete`, and
`progress.evidence` separately. A settled run can have abandoned evidence.
Require `sealed` for proof. Retry an uncertain command with its original
idempotency key. Use the host's current actions and `progress.recoveryOwner`
to decide who can resume it. When `previewTeardown` is `verified` the run
retains history and checkpoints, but a new lease cannot reuse that preview.
If the teardown evidence is unavailable, resolve the generation first.
Verify the signed teardown ticket independently of the run's cleanup status.

In **Show history**, expand the run to read **Run cleanup**. A recorded
path is historical. Open it only when the live inventory confirms the
same ready generation and public address. Wake can change the address,
and a different generation can reuse the old slot.

For a Factory-managed preview, locate the same attempt in `get_factory_item`.
A successful delivery records `output.deliveryEvidence.preview.teardown.ticket`.
A later release, including one after cancellation, records
`lifecycle.previewCleanup.ticket`. Match the name, request ID and source
revision before calling `get_preview_teardown_status`. Require all six
standalone checks or all twelve vCluster checks. Keep the signed ticket
private. After deletion, another teardown request may have no current
owner to authorize it.

A checkpoint continuation from a terminal source is an independent recovery
session, not a DevelopmentRun command. It retains read-only lineage but carries
no preview tuple, adapter, receiver, delivery, or `wfb-development` authority.

`development_run_fork` is different: it creates a lifecycle-owned run and
atomically restores the selected durable checkpoint before its first model
turn. The receipt binds the expected base SHA, restored SHA, immutable target
scope, checkpoint id, and parent lineage; restore or scope failure rejects the
fork instead of starting from a clean checkout.

## Retired Interactive CLI Builders

`services/cli-agent-py` (`claude-code-cli`, `codex-cli`, `agy-cli`, plus
earlier `kimi-code-cli` and `claude-code-cli-glm`) is **RETIRED**
(`#6223`/`#6232`/`#6235`). Use the conformance-verified durable executors
(`codex-executor-py`, `claude-executor-py`, `google-executor-py`) instead; they
keep the `wfb-development` identity env contract (`DAPR_AGENT_SESSION_ID`,
`DAPR_AGENT_SESSION_HOST_INSTANCE_ID`, `WORKFLOW_BUILDER_URL`,
`INTERNAL_API_TOKEN`) without provider API keys crossing into untrusted
subprocesses.
