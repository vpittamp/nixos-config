---
name: workflow-builder
description: "Author, save, run, inspect, or debug Workflow Builder dynamic-script workflows and durable agent sessions. Use for Workflow MCP workspace auth, host and preview runs, live traces, sealed evidence, script primitives, saved agents, runtime-registry routing and host modes (harness + agent-substrate, per-session-pod), event-log context strategy, runtime admission (conformanceVerified, 409 override), structured output, AI Author, Ask the trace, action catalog, credential stores, API credentials, MCP Studio, ToolHive, personal and workspace accounts, explicit MCP connection IDs, Chat tool selection, goals, artifacts, lifecycle stop/purge, and failed executions. Use agent-substrate for gVisor Substrate actor hands/tags/GC, runtime-conformance to verify a runtime, agent-session-recovery for run recovery, preview-environments for previews, and software-factory for the Delivery Board issue-to-merged-PR lane."
---

# Workflow Builder

New workflow authoring uses the `dynamic-script` engine. Treat SW 1.0 graph and
Serverless Workflow definitions as frozen compatibility formats: inspect or
migrate them when required, but do not use them for new work.

## Product Boundary

A saved dynamic workflow contains script source plus metadata. The durable
script pump evaluates deterministic primitives, journals dispatched work, and
replays from recorded results. Agent calls cross the runtime-registry port;
every runtime declares an explicit `hostMode`. The architecture is harness-first
brains-from-hands (`docs/agent-runtime-comparison.md`): `defaultRuntimeId` for
interactive drafts and Chat configuration remains `dapr-mastra` (replicated
`dapr-mastra-harness` brain), while SDLC factory and DevelopmentRun defaults
use the three CNCF Apache-2.0 Dapr durable executor runtimes
(`claude-executor-py`, `codex-executor-py`, `google-executor-py`, M12 `#5630`);
explicit Python work also uses `dapr-agent-harness`. Hands run on **Agent
Substrate `v1.1.0`** gVisor actor microVMs (`ate-system` `WorkerPool/gvisor-dev`,
`spec.replicas` in `stacks` — `10/10` on `dev` — reached over SPIFFE mTLS via
`atenet-router:443`) for `dapr-mastra`, `dapr-agent-py`, and
`shared-harness-substrate` executor runs (such as Claude and Gemini Neon
reviews on `claude-executor-harness` `2/2` HA and `google-executor-harness`),
or pod-local workspaces
on dedicated executors. For writable DevelopmentRuns, inspect the saved
session to identify its workspace actor or dedicated executor. CUA and browser adapters that cannot separate their
loop from their tools are `per-session-pod` capability exceptions, never a
fallback. OpenShell (`openshell-shared`), `sandbox-executor` (`dapr-agent-py-local`,
`dapr-mastra-local`), and `services/cli-agent-py` (`claude-code-cli`, `codex-cli`,
`agy-cli`) are **RETIRED** (tombstoned in `runtime-registry.json`). Use
`agent-substrate` for gVisor actor/tag/GC operations, and `dapr-agents-workflow`
for standalone upstream Python `dapr-agents` applications.

Creating a new versioned action from OpenAPI is a separate authoring workflow;
use `generated-actions`. This skill remains the owner for discovering and
calling an action that is already in the catalog.

## Start From Source

```bash
WFB_ROOT=/home/vpittamp/repos/PittampalliOrg/workflow-builder/main
STACKS_ROOT=/home/vpittamp/repos/PittampalliOrg/stacks/main
git -C "$WFB_ROOT" fetch origin
git -C "$WFB_ROOT" status --short --branch
```

Verify HEAD and origin/main separately after fetching; an old main checkout
may not have moved. Use a clean worktree for edits. Resolve details from current docs, types, tests,
runtime registry, and live target instead of hard-coding a remembered model,
runtime, action slug, or user/project ID.

## Agent MCP connections

For setup, account selection or missing tools, read
[Choose and verify a connection](references/mcp-connections.md).
Call `get_workflow_context`, then `chat_catalog` with `{"view":"mcp"}`.
The workspace maps to the owning project. Choose an explicit ID for the
execution user. Personal accounts stay private even on shared agents.
Use `allowedTools` on create and `tools` in Chat. An empty list grants nothing.

For repository secrets, generated actions or a rotation, read
[Credential stores and API credentials](references/credentials.md). Use
**Integrations** for app accounts used by workflow actions.

## Author a workflow

Read [script authoring](references/script-authoring.md) for **AI Author**,
**Review in editor**, **Ask the trace**, and direct workflow saves. Start
with `get_workflow_context` and `get_workflow_script_spec`. Call a published
package with `await agent(prompt, { agent: slug })` and look up workflow
actions with `list_available_actions`. Validate before saving. Run when
requested and inspect the result.

## Preview changes

Use `list_preview_services` and `launch_preview_environment`. Omit `profile`
for Automatic, select `services` and name the live subset in `adopt`.
Request `podsOnly: true` to keep receivers on pods across edits. Use
`launch_system_preview_environment` for admitted infrastructure changes.
Wait for Ready, then verify the request ID, seed and `serviceReceivers`.

Choose one writer. Use `attach_preview_workspace` for interactive edits or
`development_run_start` for a canonical DevelopmentRun. Follow the
`preview-environments` skill for source refs, sync, verification and cleanup.
The internal `preview-host-development` workflow rejects generic starts.

Prefer Workflow MCP or the UI. The bundled
`scripts/upsert-workflow.py <workflow.json>` is a secondary authenticated BFF
path for an access JWT or cookie; it intentionally rejects workspace keys and
has no Postgres fallback.

## Kimi K3 Contract

Resolve the current model route from source and live runtime evidence before
making a claim. When a call resolves to `kimi/kimi-k3`, require the complete
platform contract:

- `contextWindowTokens` is `1048576` and `reasoningEffort` is `max`; a lower
  per-call effort must not downgrade K3.
- Schema-bearing dynamic-script calls use K3 as the default structured-output
  route and retain the resolved structured-output mode and schema validation.
- Authentication comes only from `KIMI_API_KEY` through the owning secret and
  deployment path. Never copy the key into workflow input, agent config, logs,
  fixtures, or a preview.
- Multimodal messages keep native content arrays. Images must reach K3 as
  structured image objects containing supported base64 data URIs or uploaded
  file references, not JSON-stringified screenshot metadata.

Vision is not browser control. Use the current browser runtime or catalog
actions to navigate and capture pixels, then pass the resulting image content
to K3. Remove model-specific text-only browser workarounds only after proving
the supported control and capture path still covers the workflow.

For routine `dapr-agent-py` development and conformance canaries, prefer a
published APM test agent whose effective model resolves to GLM 5.3 Flash or
Kimi K3 unless the test targets provider-specific behavior. The script must
name that published agent directly; do not restore inline `model`, `effort`,
`agentType`, aliases, spreads, or computed agent authority.

## Host Modes and Where Tools Run

Read [the executor contract](references/native-cli-runtime-contract.md) for
model authentication, preview egress and source delivery.

`hostMode` in `services/shared/runtime-registry.json` fixes where the loop and
the tools run (`docs/harness-host.md`):

| `hostMode` | Loop runs on | Tools run in | Transport | Credentials |
| --- | --- | --- | --- | --- |
| `harness` + `agent-substrate` (`dapr-mastra`, `defaultRuntimeId` for interactive drafts/Chat configuration) | replicated `dapr-mastra-harness` (`85s` drain) | per-session gVisor Agent Substrate actor microVM (`ate-system` `WorkerPool/gvisor-dev`; brain-only sessions stay zero-actor) | Dapr invoke to harness; SPIFFE mTLS via `atenet-router:443` | provider/platform keys stay with harness; zero-secret GitHub egress via `atenet-egress` `wfb` `:50051` mTLS `FetchSecret`; previews route over `preview-runtime-egress:7000` (`#5794`) |
| `harness` + `agent-substrate` (`dapr-agent-py`, `legacyDefaultRuntimeId`) | static-app-id `dapr-agent-harness` Deployment (2 replicas, PDB) | per-session gVisor Agent Substrate actor microVM (Golden Repo Tag CoW `~8.65s` boot) | Dapr invoke to harness; SPIFFE mTLS via `atenet-router:443` | actors hold zero platform/provider keys; GitHub egress via `atenet-egress` `wfb` `:50051`; previews route over `preview-runtime-egress:7000` (`#5793`) |
| Durable executors (`{claude,codex,google}-executor-py`) | Tier A `*-executor-harness`, dedicated `agent-host-<gen>` or Tier B team pod | Agent Substrate actor with `shared-harness-substrate`, Tier A without shell, or a checkout local to the pod | Dapr invoke on the harness, SPIFFE mTLS via `atenet-router:443` for the actor, pod IP at port 8002 for dedicated sessions | Shared harnesses fetch user OAuth per turn via `executor-auth`. Dedicated pods can opt into `api_key`. Previews default to `preview_broker`. |
| `per-session-pod` (`cua-agent-py`, `cua-browser-agent-py`) | `agent-host-<gen>` Sandbox pod | same pod | dedicated `agent-session-*` app-id by pod IP `:8002` | loop and tools share pod secrets (`cua-agent-py` & `browser-use-agent` route over `preview-runtime-egress:7000` in previews, `#5793`/`#5795`) |

### Durable Executor Runtimes & Substrate Integration

Built on CNCF Apache-2.0 `dapr-agents==1.1.1` (`AgentExecutorBase`) +
`dapr[workflow]==1.19.0` + shared `services/shared/executor_host/`:

- **Auth & preview egress:** dev defaults to `authMode: "user_subscription"`
  (`cliAuth`, API keys stripped). Dedicated pods can opt into `"api_key"`. Inside previews
  (`PREVIEW_RUNTIME_EGRESS_URL`), durable executors auto-default to
  **`authMode: "preview_broker"`** (`#5781`/`#5792`/`#5795`): inert
  `preview-broker-inert` -> `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
  (fail-closed 403 outside previews); `google-executor-py` runs a pure-Python
  Gemini runner under Restricted PSS without `agy`.
- **Placement tiers & Substrate Hands:** Tier A `*-executor-harness`
  (`claude-executor-harness` `2/2` HA + PDB, 16 MiB gRPC `stacks#19205`,
  ephemeral `executor-auth`) serves 0-Sandbox shell-free turns and
  `shared-harness-substrate` sessions paired with gVisor Agent Substrate Actor
  Hands (`#6222`/`#6239`); Tier B `podSharing: "team"`/`"execution"` co-locates
  teammates. Writable DevelopmentRuns can also use a workspace actor on a
  shared harness. Match the saved session to its actor or dedicated pod before
  inspecting the checkout.
  Brain-only preview `dapr-mastra`/`dapr-agent-py` sessions stay zero-pod.
- **Continuity & guardrails:** `DaprSessionStore` (`agent_py_state`, atomic A/B
  slot swap `#5633`, 14-day TTL `EXECUTOR_TRANSCRIPT_TTL_SECONDS`, `#5637`),
  `continue_as_new()` rollover (`#5634`), second-strike `max_approval_rounds`
  (`#5637`), native Substrate checkpoints (`SyncSuspendActor` + `CreateTag`,
  `#6225`/`#6229`/`#6237`) or S3 checkpoints (`#5608`), and allowlisted `Skill`.
- **Transport** (`session-host-transport.ts`). Linked `agent-session-*`, `agent-team-*`
  and `agent-exec-*` hosts use the current pod IP on port 8002. Harnesses use
  Dapr invoke. Substrate hands use SPIFFE mTLS through `atenet-router:443`. `call_llm` spans
  attribute to the harness; tool spans stitch across 8 services (`ate-api-server`,
  `atenet-router`, `atenet-egress`, `atelet` Unix-socket OTLP relay `#4364`,
  `sandbox_executor`, `#6224`). Use `agent-substrate` for Golden Repo Tags
  (`#6234`), `RESOURCE_EXHAUSTED` backoff (`#6240`), and `CronJob/substrate-gc`
  (`#6242`), and `agent-session-recovery` for post-loss forensics.
- `dapr-mastra` newly served models (`zai/glm-5.4`, `openai/gpt-6.2-sol`,
  `googleai/gemini-4-neon`, `anthropic/claude-haiku-5-5`) are declared via
  `capabilities.modelServability`; read [Mastra runtime resiliency](references/mastra-runtime-resiliency.md)
  for concurrency limiting, 429/529 backoff, usage hygiene, and preview egress.

## Error feedback and evidence size

Separate a completed tool failure from an unknown effect. A returned command
failure or deterministic tool refusal carries its actual cause to the model so
it can change arguments/approach; it does not by itself fail the harness or
retry that same completed effect. Transient transport/activity failures use
the admitted durable retry path. Lost acknowledgements and ambiguous mutations
remain journal/reconciliation problems, never permission to repeat a write.
Model authentication/schema refusals and prompt-window errors have their own
classification; do not classify every HTTP400 as infrastructure or every
sandbox error as a terminal workflow failure. Read the current Mastra domain
and activity adapters before changing these rules.

For large output use bounded projections/cursors or sealed artifact references
and fetch only the relevant segment. Clamped trace output is not the complete
artifact. Do not raise transport/state ceilings indiscriminately or turn an
old configured budget into a permanent recommendation. Preserve full scoped
evidence through the existing archive contract without printing credentials.

Recent platform invariants worth keeping in mind:

- `list_chat_sessions` (`#6844`) filters to the caller's chats before paging
  and enforces a 4-second DB `statement_timeout`, returning `504`
  (`chat_search_timeout`) with guidance to narrow by `agentId` or `statusGroup`
  rather than leaking SQL or returning empty pages crowded out by non-chat runs.
- Workflow editor saves (`#6862`) enforce optimistic concurrency (`409
  workflow_changed`) with load/overwrite recovery; environment, agent, and
  prompt saves preserve in-flight unsaved edits (`#6861`); Runs page polls do
  not self-abort slow reads at 10s (`#6860`).
- Removed workspace members lose access through running sessions immediately
  (`#6859`); concurrent member demotion/removal cannot leave a workspace with
  zero admins (`#6842`); Attention surfaces actionable waiting sessions and
  suppresses stale `needs-approval` badges on ended sessions (`#6863`).

## Context Strategy

- `capabilities.contextStrategy` (`docs/context-strategy.md`) defaults to
  `event_log` for the dapr-agent-py family (env mirror
  `DAPR_AGENT_PY_DEFAULT_CONTEXT_STRATEGY`); CLI runtimes keep vendor
  autocompaction.
- Compaction is a read-time PROJECTION: the checkpoint lives under Dapr state
  key `{prefix}_compaction:{instance}`, `entry.messages` is never mutated, and
  deleting the checkpoint restores the verbatim transcript. Projection byte
  ceiling `DAPR_AGENT_PY_PROJECTION_MAX_BYTES` defaults to 12 MiB, clamped
  under the 16 MiB Dapr limit.
- `ReadSessionEvents` is visible by default and exempt from `tools` /
  `builtinTools` narrowing under `event_log`; it is hidden only when a call opts
  into `contextStrategy: compaction`. After compaction the summary hint says
  "call read_session_events(after_sequence=<cursor>)".
- Trap: a per-agent `compaction.autoCompactWindow` below summary_reserve
  (20000) + `bufferTokens` clamps the threshold to 0: compaction every iteration.

## Runtime Admission

- A retired runtime must be replaced and republished. Overrides cannot restore it.
- Registry `conformanceVerified` (distinct from `capabilitiesVerified`) gates
  dispatch. An unverified target is swap-safety severity `error`: the
  internal dispatch bridge and direct spawn return HTTP 409 `Runtime "<id>" is not
  conformance-verified (...); set AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true or
  agentConfig.allowUnverifiedRuntime=true to override`; the override degrades
  the check to `warn` and emits `runtime.swap_degraded`.
- `agentConfig.runtimeImageRef` exists for testing an UNRELEASED runtime image
  on dev: a digest-pinned `ghcr.io/pittampalliorg/<repo>@sha256:<64 hex>` in the
  runtime's own registry `imageRepository` family, replacing the image of THIS
  agent's per-session host only (its Agent Substrate actor image for
  `dapr-mastra`/`dapr-agent-py` in `dapr-agent-py-sandbox`, or its per-session
  sandbox pod for `*-executor-py`/`cua-*`) — never a shared harness Deployment.
  Two invariants an author must not violate: it is honoured only with
  `allowUnverifiedRuntime` on the same agent (else 409), and it is never valid
  on a published evaluation subject (422 `subject_runtime_image_override` at
  publish, refused again at campaign launch). Shape, per-runtime support, and
  the proof recipe: `runtime-conformance`.
- Both conformance lanes, the results file (the authority for which runtimes are
  verified), and the GENERATED `## Current runtimes` table in
  `docs/durable-session-runtime-contract.md` are owned by `runtime-conformance`;
  recovery and forensics belong to `agent-session-recovery`.

## Task Map

| Task                             | Read or inspect                                                                        |
| -------------------------------- | -------------------------------------------------------------------------------------- |
| Author a script                  | `docs/dynamic-script-authoring-guide.md`                                               |
| Create or promote a generated action | Use `generated-actions`; source contract is `docs/generated-actions.md`            |
| Understand execution/replay      | `docs/dynamic-script-workflows.md` and script-engine code/tests                        |
| Connect an external MCP client   | `docs/workflow-mcp-server.md`                                                          |
| Attach tools to spawned agents   | [Workspace MCP connections](references/mcp-connections.md), then `get_agent_effective_config` |
| Select or swap an agent runtime  | `docs/durable-session-runtime-contract.md` and `services/shared/runtime-registry.json` |
| Operate Agent Substrate hands/tags/GC | Use `agent-substrate` (`ate-system`, `WorkerPool/gvisor-dev`, Golden Repo Tags, `CronJob/substrate-gc`) |
| Verify or admit a runtime        | Use `runtime-conformance`; `conformanceVerified` needs static=PASS and live=PASS |
| Recover a run after a pod/orchestrator loss or do run forensics | Use `agent-session-recovery` |
| Stop, terminate, purge, or reset | `docs/workflow-lifecycle-termination.md` and `src/lib/server/lifecycle/`               |
| Set or debug a persistent goal   | `docs/goal-loop.md` and goal application adapters                                      |
| Produce typed run artifacts      | `docs/workflow-artifacts.md`                                                           |
| Query terminal/post-teardown evidence | `docs/execution-evidence.md` and Workflow MCP execution-evidence tools            |
| Inspect or restore code / checkpoints | MCP: `list_code_versions`, `chat_list_code_checkpoints`, `restore_session_checkpoint`, `promote_session_checkpoint_to_pr`, `rewind_session_context` (per-tool execution checkpoints/diffs are UI/API) |
| Resume or fork a run             | UI/API resume-after-edit surface (`docs/dynamic-script-workflows.md`; not an MCP tool); `development_run_fork` for DevelopmentRuns |
| Promote a run's code to a PR     | `promote_run_to_pr`                                                                     |
| Edit prompts or presets          | Prompt Workbench components, prompt APIs, and current prompt docs                      |
| Diagnose a rollout               | Use `gitops`                                                                           |
| Develop or inspect runs inside a preview | Use `preview-environments`: live attach (`attach_preview_workspace` / `pnpm preview:attach`), RefSeed (`pr/<n>` & `branch/<name>`), or `development_run_*` via `/previews` and host `/runs` |
| Explain capacity or admission    | Start at `/workspaces/<slug>/capacity/debug`; use `kubernetes-capacity` for queue, observer, PSI, or policy work |
| Run or compare SWE-bench, Harbor, or evals | Use `evaluations`; campaign detail owns score, duration, token/tool, cost, and trial-trace analytics; execution is dev-only |

## Stable Invariants

- Script workflow bodies must be deterministic. Put network, clock, random,
  filesystem, and other side effects behind supported dispatched primitives.
- `args` is the validated runtime input. Keep `meta` literal and compatible with
  the current script spec.
- Use `list_available_actions` before calling a workflow action.
  [Migrate old workspace and browser calls](references/script-authoring.md#migrate-saved-scripts).
  Use `generated-actions` for new `gen/*` actions. Never insert an action
  directly into the database or function registry.
- Use schema-constrained agent output when downstream script code needs a stable
  object. Preserve actual image parts for vision; stringified screenshot
  metadata is not image input.
- Runtime identity and capabilities come from the runtime registry and resolved
  saved-agent configuration, not a pod label or sandbox template name.
- Credential boundary: Agent Substrate actor microVMs never hold provider keys,
  `DATABASE_URL`, or `INTERNAL_API_TOKEN`; GitHub egress credentials inject at
  `atenet-egress` via `wfb` `:50051` mTLS `FetchSecret`, and harness -> actor
  calls authenticate over SPIFFE mTLS via `atenet-router:443`.
- Compaction never rewrites the durable log: it is a projection checkpoint over
  an immutable `entry.messages`; deleting the checkpoint restores the transcript.
- `/workspaces/<slug>/runs` is the canonical run entry point. A host-owned
  DevelopmentRun uses the ordinary run detail and its Live tab. Legacy
  preview-local activity and sealed evidence enter only through federated,
  read-only application ports. Presentation code must not know preview database
  credentials, namespaces, broker URLs, or Kubernetes clients.
- Preview workspaces share `PreviewWriteLease` single-writer exclusivity across
  live attach (`attach_preview_workspace` / `pnpm preview:attach`), RefSeed,
  and `DevelopmentRun` (`development_run_get` with `view: "summary"`/`waitFor`,
  `development_run_follow_output`, `development_run_{checkpoint,fork,handoff,reproduce}`).
  Generic continuation is not a preview path; fork restores a durable checkpoint
  atomically before turn 1; active builder sessions refuse direct stop (409
  `active_development_run_session` -> `development_run_cancel`). A `system-live`
  tree with no rendered delta is a no-op; cancel restores baseline before ArgoCD
  resumes.
- OAuth and ActivePieces credentials are reference-forwarded. Plaintext must not
  enter scripts, prompts, runtime env, logs, or PRs.
- Durable evidence retains prompt text and tool inputs/outputs. Its sanitizer
  masks credential-shaped fields and embedded credential values; do not
  implement or describe a blanket prompt/tool-content redaction policy.
- `workflowstatestore` is the sole actor/workflow store. Agent application state
  is separate and must remain non-actor state.
- Nix-managed Codex runs Workflow MCP through a local STDIO proxy. Codex must
  explicitly forward the available 1Password authentication path
  (`OP_SERVICE_ACCOUNT_TOKEN` or `OP_BIOMETRIC_UNLOCK_ENABLED`) and the
  desktop IPC/display variables needed by biometric unlock, plus the supported
  `WFB_*` overrides, to that launcher. On NixOS the launcher must prefer
  `/run/wrappers/bin/op` so 1Password desktop integration sees the security
  wrapper; the direct store binary is only the headless fallback. The launcher
  resolves the narrower workspace key and unsets the 1Password, desktop
  IPC/display, and raw `WFB_API_KEY` variables before starting `mcp-remote`.
  `Auth: Unsupported` is expected for this STDIO entry;
  `Tools: (none)` together with a pre-initialize exit means launcher startup
  failed, not that the Workflow MCP server has no tools.
- Start with `get_workflow_context` and match the workspace and owner.
  For an independent workflow, `stop_workflow_execution` takes `executionId`
  and an optional mode. It defaults to `terminate`, requires `workflow:execute`
  and is hidden from script-spawned sessions. Reconnect a client that cached
  a previous release’s tool list. Check access before assuming a tool is absent.
- Stop only a turn with `interrupt_interactive_session`. For an independent
  session, `stop_interactive_session` takes only `sessionId` and preserves
  durable history. Confirm through `get_interactive_session_stop_status`.
- HTTP 202 or `stopping` means the request is pending. For a workflow, poll
  `get_execution_status`. Check `terminalOutcome` separately. A workflow
  closure can leave a retained workspace.
- Follow the owning parent for workflow children. An active DevelopmentRun
  requires `development_run_cancel` and confirmation via `development_run_get`.
  For a campaign-owned trial, use `cancel_evaluation_campaign` and inspect
  `get_evaluation_campaign`. See `docs/dapr-workflow-purge-runbook.md` and
  the `agent-session-recovery` skill for the lifecycle controls.
- If start returns HTTP 409 `instance_conflict_live`, inspect the owning
  application and surviving children. Keep the history intact until their
  closure is clear. A terminal row alone cannot authorize ID reuse.
- An active provider stream may be preempted only through the runtime's
  cancellation port after the request is durably persisted. Treat
  `agent.turn_preempted` as fast-path evidence, not terminal authority; cross-pod
  convergence still comes from durable state and the Lifecycle Controller.
- Usage and goal-budget calculations depend on the normalized
  `agent.llm_usage` event contract. Diagnose raw events before changing budget
  logic.

## Diagnosis Ladder

For a failed or silent run, inspect in order:

1. Call `get_workflow_context`, then use `list_workflow_executions` only when
   the exact execution ID is unknown.
2. Call `debug_workflow_execution` for the bounded overview and server-issued
   `nextActions`, followed by `trace_get_digest` for phases, usage, critical
   path, and evidence coverage. Use the tracing hardening surfaces —
   `trace_get_execution_graph`, `trace_get_ranked_anomalies`,
   `trace_get_entity_slice`, `trace_follow_execution`, `trace_get_evidence`,
   and `trace_sdlc_journey` (anchored by `sdlc_work_item`) — backed by OTLP
   `/v1/logs`, BFF semantic spans, and the full journal window hull (`#5383`).
3. While the run is active, drill down narrowly with `trace_search_spans`,
   `trace_get_span` and `trace_get_logs`. For `trace_search_spans` reuse the
   same filters and limit with each returned cursor. On `invalid_cursor`,
   use the suggested restart arguments. Check access before retrying a
   missing trace.
4. For a terminal or post-teardown run, allow the telemetry grace (`run-archive`
   sweeps every **60s** with a **30s** telemetry grace, `#5377`, applying `v3`
   `wfb_cuse_v1` redaction, `#5366`) and use
   `list_execution_evidence` -> `get_execution_evidence` -> one bounded
   `get_execution_evidence_part` or
   `query_execution_evidence_telemetry`. A stable evidence key, not a preview
   name, is the durable identity.
5. For model evidence, call `trace_get_llm_turn` with exactly one of `spanId`
   or `sessionId`. For browser evidence, call
   `trace_get_browser_screenshot` with an execution-bound storage reference;
   it returns native MCP image content for vision analysis.
6. Compare the MCP evidence with the saved workflow engine, script, metadata,
   validation result, durable instance, current node, and replay journal.
7. Verify saved-agent version, runtime-registry resolution, effective model
   config, MCP/tool config, session events, usage, artifacts, and terminal
   status.
8. Only then inspect Kueue Workload, Sandbox, pod scheduling, init containers,
   orchestrator/runtime logs, and both app and `daprd` containers when the
   bounded product evidence identifies a runtime gap. Use
   `/workspaces/<slug>/capacity/debug` and `kubernetes-capacity` when the failure
   is admission or physical headroom rather than session behavior.
9. Confirm the same result through the user-facing API/UI state.

A `running` execution row is a PROJECTION, not the authority — the durable
runtime is. When a row looks stuck, compare it against the orchestrator's
`/api/v2/workflows/<instanceId>/status`: `FAILED`/`COMPLETED`/`UNKNOWN` there
with `running` in the row means the terminal-status write was lost, and the
reconciler's execution-liveness lane repairs it within a tick (watch
`executionLivenessScanned`/`executionLivenessRepaired` in the
`[session-reconciler] tick:` log line). A row with a stop intent is owned by
the stop lane and is deliberately not touched.

`runtimeStatus` alone is NOT the outcome. A workflow that RETURNS a failure
payload is `COMPLETED` to Dapr, so any repair keyed on the Dapr status writes
`success` over a real failure. The orchestrator therefore stamps a terminal
outcome envelope — `customStatus.terminal` = `{outcome, error, source}`, outcome
one of `success`/`error`/`cancelled` — before the terminal persist, and mirrors
it as `terminalOutcome` in the return value. The status endpoint passes
`customStatus` through, and both the reconciler and the read-model refresh
consult the envelope before any legacy mapping. Read the envelope, not the
status, when judging whether a run succeeded. A COMPLETED repair logged as
`unaudited-legacy` means NO envelope was found and the recorded outcome is
unproven — treat it as a finding, not a repair.

Terminal projection writes are at-least-once: the persist activity re-raises
under a retry policy, and a write still failing after retries is logged loudly
and never flips the workflow itself FAILED. So a lost projection surfaces in
orchestrator logs plus a divergent row, not as a failed workflow.

A row with a NULL `dapr_instance_id` was never scheduled. The start-orphan
sub-lane brands those `error` / `start_orphaned` past
`EXECUTION_START_ORPHANED_STALE_SECONDS` (default 900, floor 600), but only
after probing the deterministic candidate instance id — an instance the runtime
knows means a lost attach write, so the row is skipped (`skip_unverified`).
`team-run` and `host` dispatch-backend rows hold NULL BY DESIGN; never brand or
hand-fix one. The lane's own `EXECUTION_START_ORPHANED_DRY_RUN` defaults TRUE,
and an observe-only decision still increments `executionLivenessRepaired` —
check `decisions[].outcome` for `repaired_start_orphaned` with `executed: false`
before believing a repair happened.

Normal replay messages are not proof of a hang. Prove lack of progress with
durable state, timestamps, queue admission, and runtime logs before intervening.

For a fan-out that stalls after an orchestrator roll, read
`customStatus.repolled` / `repollProbes`: `repolled > 0` means the in-band
repoll lane recovered a lost child completion, not a hang — the lane itself
belongs to `agent-session-recovery`. For a dapr-agent-py session the harness
turn-start line `[context] instance=… strategy=event_log
readSessionEvents=visible roster=[…]` evidences the effective context strategy
and tool roster.

To inspect what code a run produced over MCP, use `list_code_versions` (and
`chat_list_code_checkpoints` for chat sessions); per-tool execution checkpoints
and patch diffs are UI/API surfaces (`list_code_checkpoints`,
`get_checkpoint_diff`, `restore_checkpoint`, `continue_checkpoint`, and
`resume_workflow_execution` are NOT registered by `workflow-mcp-server`).

## Code Checkpoints, Replay, and Promotion

- Registered Workflow MCP code/checkpoint/lifecycle tools are
  `list_code_versions`, `promote_run_to_pr`, `chat_list_code_checkpoints`,
  `restore_session_checkpoint`, `promote_session_checkpoint_to_pr`,
  `rewind_session_context`, and `stop_workflow_execution`.
- Restore only durable checkpoints (`remoteStatus: pushed`). `fileCount` is
  the delta from the parent. A snapshot with zero changes can retain earlier
  edits. `restore_session_checkpoint` resets the target workspace to that
  commit. `rewind_session_context` rewinds the conversation.
- Generic dynamic-script resume-after-edit, per-tool execution checkpoints, and
  terminal checkpoint continuations are UI/API surfaces (not MCP tools). Resume
  starts a NEW run from a terminal source, replaying unchanged calls from the
  done-call journal and re-dispatching only changed calls. A recovery workspace
  is a detached tree that may lack `.git` (`.wfb-diff-git` is excluded) and is
  never an active DevelopmentRun — use `development_run_handoff` /
  `development_run_fork` inside previews.
- `promote_run_to_pr` opens a real GitHub PR (or pushes a branch) for a run's
  unpromoted code version (pass `artifactId` when ambiguous); chat sessions use
  `promote_session_checkpoint_to_pr`, and DevelopmentRuns use
  `development_run_submit`. Checkpoint reads need `workflow:read`; mutating
  restore/promote/stop operations need `workflow:execute`.

## Verification

A workflow change is complete when:

- Validation passes against the current script spec.
- Save and read-back return the intended engine, source, and metadata in the
  authenticated workspace.
- A fresh execution reaches the expected terminal state.
- Structured output/artifacts match their declared schemas.
- Runtime, model, MCP/tool, and workspace identity are evidenced from resolved
  state and events.
- Stop or cleanup behavior is verified when the change touches lifecycle code.
- Terminal preview runs have a complete or explicit lost durable evidence
  receipt before teardown is treated as finished.
- The result appears correctly in the product surface.

## Safety Rules

- Never write workflow definitions or lifecycle state directly to Postgres.
- Never direct-patch action routing, runtime registry, Dapr Components, or MCP
  services on the cluster; deliver durable changes through source and GitOps.
  A merged change reaches dev through the `main` merge queue, whose build reuses
  the PR-head image instead of rebuilding it — see `gitops`.
- Orchestrator rolls are safe mid fan-out: any replica resumes from durable
  state alone and the in-band repoll lane recovers lost child completions.
  Verify with `scripts/probes/orchestrator-roll-proof.sh` (saved workflow
  `orchestrator-roll-proof`); a lost completion shows as `repolled > 0`.
- Do not create per-agent or per-session actor state stores.
- Do not expose workspace keys, session assertions, OAuth tokens, or decrypted
  connection data.
- Do not use a local dev server as proof for a dev-cluster rollout.

## Canonical Sources

- Docs: `docs/{dynamic-script-authoring-guide,dynamic-script-workflows,workflow-mcp-server,durable-session-runtime-contract,workflow-lifecycle-termination,goal-loop,mcp-agent-workflows,workflow-artifacts,execution-evidence,session-resource-metrics-and-kueue-admission,harness-host,context-strategy,provider-retry-capacity,preview-environments,credential-boundary}.md`
- Registry & conformance: `services/shared/runtime-registry.json`, `services/shared/runtime_conformance/`, `services/shared/executor_host/`, `scripts/runtime-conformance/`, `scripts/probes/orchestrator-roll-proof.sh`
- Services & server: `services/{workflow-orchestrator,workflow-mcp-server,dapr-mastra,claude-executor-py,codex-executor-py,google-executor-py}/`, `src/lib/server/{application,lifecycle,agents,goals}/`, `src/lib/server/mcp-connections.ts`
