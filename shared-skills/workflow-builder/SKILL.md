---
name: workflow-builder
description: "Author, save, run, inspect, or debug Workflow Builder dynamic-script workflows and durable agent sessions. Use for Workflow MCP workspace auth, host and preview runs, live traces, sealed evidence, script primitives, saved agents, runtime-registry routing and host modes (per-session-pod, harness), event-log context strategy, runtime admission (conformanceVerified, 409 override), structured output, action catalog, MCP connections, goals, artifacts, lifecycle stop/purge, and failed executions. Use runtime-conformance to verify a runtime, agent-session-recovery for run recovery, preview-environments for previews, and software-factory for the Delivery Board issue-to-merged-PR lane."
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
interactive drafts and Agent Lab remains `dapr-mastra` (replicated
`dapr-mastra-harness` brain), while SDLC factory and DevelopmentRun defaults
use the three CNCF Apache-2.0 Dapr durable executor runtimes
(`claude-executor-py`, `codex-executor-py`, `google-executor-py`, M12 `#5630`);
explicit Python work also uses `dapr-agent-harness`. Hands are replaceable — an
OpenShell shared workspace, a credential-free SEA sandbox executor, or a
pod-local executor sandbox (with Tier A shared harnesses for shell-free turns).
CLI, CUA, and browser adapters that cannot separate their loop from their tools
are `per-session-pod` capability exceptions, never a fallback. Standalone Python
`dapr-agents` applications are a different thing; use `dapr-agents-workflow`
for those.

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

## Authoring Workflow

For external Workflow MCP, follow: `get_workflow_context` ->
`get_workflow_script_spec` -> draft exported literal `meta` + script ->
`validate_workflow_script` -> `save_workflow_script` -> `run_workflow_script`
-> inspect execution and user-visible result.

Workflow operations use the workspace authenticated by the `wfb_...` key. Do
not pass a session ID as workflow ownership; optional session attachment is
verified goal, trace, and lineage context only.

Preview development uses an `app-live` or `system-live` PreviewEnvironment
(wait server-side via `get_preview_environment` `waitFor: "ready"`). Two
`PreviewWriteLease`-exclusive paths operate on a Ready user-owned preview:
1) **Live Workspace Attach** (`attach_preview_workspace`, `sync_preview_workspace`,
`run_preview_command`, `verify_preview_workspace`, `deliver_preview_workspace`,
`detach_preview_workspace`, `restore_preview_baseline`, or local
`pnpm preview:attach <preview> [--watch]`) for fast delta hot-reload; or
2) **Canonical `DevelopmentRun`** (`development_run_start`, compiling immutable
plan/execution over the internal `preview-host-development` workflow, which
generic workflow start tools reject). Use `preview-environments` for the full
lifecycle (including RefSeed `pr/<n>`/`branch/<name>`, durable overlays, and
teardown).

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

## Native CLI Runtime Contract

Interactive CLI runtimes execute the official vendor binary through the
registry-owned adapter. Read `references/native-cli-runtime-contract.md` before
changing execution modes, OAuth delivery, transcript ingestion, lifecycle
events, or persistent preview behavior.

## Host Modes and Where Tools Run

`hostMode` in `services/shared/runtime-registry.json` fixes where the loop and
the tools run (`docs/harness-host.md`):

| `hostMode` | Loop runs on | Tools run in | Transport | Credentials |
| --- | --- | --- | --- | --- |
| `harness` + `openshell-shared` (`dapr-mastra`, `defaultRuntimeId` for interactive drafts/Agent Lab) | replicated `dapr-mastra-harness` | owner-authenticated per-run OpenShell workspace (in previews, brain-only sessions stay zero-pod) | Dapr invoke to the Mastra harness | provider/platform credentials stay with the harness; previews route natively over `preview-runtime-egress:7000` (`#5794`); hands receive no platform credentials |
| `harness` + `sandbox-executor` (`dapr-mastra-local`, explicit or auto preview workspace cutover `#5794`) | Mastra harness | scoped `sandbox-executor` (`executionClass: "dapr-agent-py-local"`) | Dapr invoke plus owner-scoped executor transport | executor holds only its execution credential; preview harness uses `preview-runtime-egress:7000` |
| `per-session-pod` / Tier A warm harness / Tier B `team` (`claude-executor-py`, `codex-executor-py`, `google-executor-py`) | per-session or team `agent-host-<gen>` Sandbox pod, or Tier A `*-executor-harness` Deployment (0-Sandbox when shell-free under `runtimeIsolation: "auto"`) | pod-local workspace (or MCP/browser tools only on Tier A; companion OpenShell Hand for `RegressionProof`) | pod IP `:8002` for `agent-session-*` pods; Dapr invoke (`sharedHarnessAppIdConfigKey`) for Tier A harnesses | physical dev: default `authMode: "user_subscription"` via `cliAuth` (Tier A uses ephemeral `executor-auth` broker) or opt-in `"api_key"`; preview: auto-defaults to zero-credential `authMode: "preview_broker"` (`preview-broker-inert` -> `preview-runtime-egress:7000`, `#5781`/`#5792`) |
| `per-session-pod` (CLI, browser, and `cua-*` adapters) | the `agent-host-<gen>` Sandbox pod | the same pod | dedicated `agent-session-*` app-id reached by pod IP on port 8002 | loop and tools share pod secrets (`cua-agent-py` & `browser-use-agent` route over `preview-runtime-egress:7000` in previews, `#5793`/`#5795`) |
| `harness` + `openshell-shared` (`dapr-agent-py`, explicitly selectable; legacy default) | static-app-id `dapr-agent-harness` Deployment (2 replicas, PDB) | per-run OpenShell workspace (`childInput.sandboxName`; NO per-session host; in previews, brain-only stays zero-pod) | Dapr invoke to the harness | OpenShell receives no platform credentials; previews route natively over `preview-runtime-egress:7000` (`#5793`) |
| `harness` + `sandbox-executor` (`dapr-agent-py-local`, explicit or auto preview workspace cutover `#5794`) | the same harness Deployment | per-session pod as `sandbox-executor` via `POST /executor/exec` | Dapr invoke to harness; harness -> executor with executor token | executor pod: no daprd, no provider keys, no `DATABASE_URL`, no `INTERNAL_API_TOKEN`; only per-session `SANDBOX_EXECUTOR_TOKEN` from Secret `agent-host-cred-<gen>` |

### Durable Executor Runtimes & Preview Egress / Workspace Cutover

Built on CNCF Apache-2.0 `dapr-agents==1.1.1` (`AgentExecutorBase`) +
`dapr[workflow]==1.19.0` + shared `services/shared/executor_host/`:

- **Auth & preview egress:** physical dev defaults to `authMode:
  "user_subscription"` (`cliAuth`, API keys stripped) with explicit opt-in
  `"api_key"`. Inside previews (`PREVIEW_RUNTIME_EGRESS_URL`), headless durable
  executors (`claude-executor-py`, `codex-executor-py`, `google-executor-py` —
  never `interactiveTerminal` CLIs) auto-default omitted/`user_subscription` to
  **`authMode: "preview_broker"`** (`#5781`/`#5792`/`#5795`): inert
  `preview-broker-inert` key routed to multi-protocol
  `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
  (`/v1/{chat/completions,messages,responses}`, `/v1beta/models/*`), OAuth/API
  keys stripped, fail-closed 403 outside previews. `google-executor-py` runs a
  pure-Python native Gemini runner under Restricted PSS without `agy` (`#5795`).
- **Placement tiers & preview workspace cutover:** Tier A warm harnesses
  (`*-executor-harness` via `sharedHarnessAppIdConfigKey`, 0-Sandbox under
  `runtimeIsolation: "auto"`, ephemeral `/api/internal/sessions/{id}/executor-auth`,
  16 MiB gRPC `stacks#19205`); Tier B `podSharing: "team"`; writable runs use
  per-session `*-executor-py-sandbox`. Inside previews
  (`PREVIEW_HOST_RUNTIMES_DISABLED=true`, `src/lib/domain/preview-workspace-runtime.ts`,
  `#5794`), workspace-needing `dapr-mastra` -> `dapr-mastra-local` and
  `dapr-agent-py` -> `dapr-agent-py-local` cut over onto `sandbox-executor`
  while brain-only sessions (`builtinTools: []`, no repo/sandbox/skill/attachment/checkpoint
  workspace) stay zero-pod.
- **Durable continuity & guardrails:** owner-scoped `DaprSessionStore`
  (`agent_py_state`) persists native state via atomic A/B slot swap (`#5633`)
  with 14-day sliding TTL (`EXECUTOR_TRANSCRIPT_TTL_SECONDS`, default
  `1_209_600`s, `0` disables, `#5637`), interactive `continue_as_new()`
  rollover (`#5634`), second-strike approval termination (`max_approval_rounds`,
  `terminationReason: "approval_round_limit"`, `#5637`), S3 code checkpoints on
  turn/finalize (`#5608`), and allowlisted `Skill` tool on Claude/Codex
  (`#5627`/`#5631`).

- The `shared-pool` host mode, `agent-runtime-pool-*` workloads, the standing
  `dapr-agent-py` Deployment, and the `dapr-agent-py-harness` alias are RETIRED
  (wfb #1970): state naming them is rejected, never adapted.
- Transport rule (`src/lib/server/application/session-host-transport.ts`): only
  a dedicated `agent-session-*` app-id is reached by pod IP; harness hosts go
  through Dapr invoke. SEA takes `hostRole: agent-loop |
  sandbox-executor`.
- The harness resolves the executor token from SEA
  `GET /api/v1/agent-workflow-hosts/{gen}/executor-credential`;
  `childInput.sandboxHost` carries the non-secret executor descriptor only.
- `call_llm` spans attribute to the harness, tool spans to the executor sandbox.
  `/executor/healthz` reports `workspaceRoot`/`workspaceReady`; the BFF
  readiness probe gates on `ok`.
- Resilience proven live (executor pod and harness replica each deleted
  mid-turn; same execution finishes): `agent-session-recovery`.
- `dapr-mastra` newly served models (`zai/glm-5.4`, `openai/gpt-6.2-sol`,
  `googleai/gemini-4-neon`, `anthropic/claude-haiku-5-5`) are declared via
  `capabilities.modelServability`. For Mastra concurrency limiting, durable
  429/529 retry backoff, `agent.llm_usage` fields, delta-span suppression,
  workspace size errors, native multi-protocol preview egress (`#5794`), and
  preview workspace cutover, read
  [Mastra runtime resiliency](references/mastra-runtime-resiliency.md).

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

- Registry `conformanceVerified` (distinct from `capabilitiesVerified`) gates
  dispatch. An unverified target is swap-safety severity `error`: the
  durable/run bridge and direct spawn return HTTP 409 `Runtime "<id>" is not
  conformance-verified (...); set AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true or
  agentConfig.allowUnverifiedRuntime=true to override`; the override degrades
  the check to `warn` and emits `runtime.swap_degraded`.
- `agentConfig.runtimeImageRef` exists for testing an UNRELEASED runtime image
  on dev: a digest-pinned `ghcr.io/pittampalliorg/<repo>@sha256:<64 hex>` in the
  runtime's own registry `imageRepository` family, replacing the image of THIS
  agent's per-session sandbox/executor pod only — never a shared Deployment, and
  refused outright by runtimes that build no per-session host (the canonical
  `dapr-agent-py` among them, `imageRepository: null`). Two invariants an author
  must not violate: it is honoured only with `allowUnverifiedRuntime` on the same
  agent (else 409), and it is never valid on a published evaluation subject (422
  `subject_runtime_image_override` at publish, refused again at campaign launch).
  Shape, per-runtime support, and the proof recipe: `runtime-conformance`.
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
| Attach tools to spawned agents   | `docs/mcp-agent-workflows.md`, MCP resolution code, and piece-runtime manifests        |
| Select or swap an agent runtime  | `docs/durable-session-runtime-contract.md` and `services/shared/runtime-registry.json` |
| Verify or admit a runtime        | Use `runtime-conformance`; `conformanceVerified` needs static=PASS and live=PASS |
| Recover a run after a pod/orchestrator loss or do run forensics | Use `agent-session-recovery` |
| Stop, terminate, purge, or reset | `docs/workflow-lifecycle-termination.md` and `src/lib/server/lifecycle/`               |
| Set or debug a persistent goal   | `docs/goal-loop.md` and goal application adapters                                      |
| Produce typed run artifacts      | `docs/workflow-artifacts.md`                                                           |
| Query terminal/post-teardown evidence | `docs/execution-evidence.md` and Workflow MCP execution-evidence tools            |
| Inspect or restore code / checkpoints | MCP: `list_code_versions`, `lab_list_code_checkpoints`, `restore_session_checkpoint`, `promote_session_checkpoint_to_pr`, `rewind_session_context` (per-tool execution checkpoints/diffs are UI/API) |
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
- Discover action slugs through the action catalog. Do not guess or restore a
  removed action type. Use `generated-actions` to add a new `gen/*` action;
  never insert one directly into the database or function registry.
- Use schema-constrained agent output when downstream script code needs a stable
  object. Preserve actual image parts for vision; stringified screenshot
  metadata is not image input.
- Runtime identity and capabilities come from the runtime registry and resolved
  saved-agent configuration, not a pod label or sandbox template name.
- Credential boundary: executor pods never hold provider keys, `DATABASE_URL`,
  or `INTERNAL_API_TOKEN`; the executor token reaches the harness only through
  SEA `executor-credential`, and `childInput` never carries it.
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
- Agent MCP configuration is resolved at session launch. Project access is the
  ceiling; per-agent allowed tools can only narrow it.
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
- `stop_workflow_execution` exists on the Workflow MCP server (request/confirm,
  fail-closed 409 when unconfirmed). If a session's tool list lacks a tool the
  server should have, RECONNECT the MCP client — a list fetched before an image
  roll reads as "tool missing" and has twice sent operators to the UI needlessly.
- A terminal execution row is NOT permission to reuse its durable instance id.
  When Dapr reports the instance `RUNNING`/`PENDING`/`SUSPENDED` while the row
  reads terminal, the orchestrator refuses terminate+purge-for-reuse and the
  start returns HTTP 409 `instance_conflict_live` (the row is left alone, not
  marked start-failed). Investigate the divergence;
  `WORKFLOW_ALLOW_DESTRUCTIVE_ID_REUSE=true` restores the legacy destructive
  self-heal and exists as a roll-back lever, not as a way past the error.
- All user stop paths use the Lifecycle Controller and request/confirm semantics.
  Coordinator-owned eval or benchmark instances are stopped through their run.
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
   `trace_get_span`, and
   `trace_get_logs`. Use returned cursors rather than requesting an unbounded
   trace.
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
`lab_list_code_checkpoints` for lab sessions); per-tool execution checkpoints
and patch diffs are UI/API surfaces (`list_code_checkpoints`,
`get_checkpoint_diff`, `restore_checkpoint`, `continue_checkpoint`, and
`resume_workflow_execution` are NOT registered by `workflow-mcp-server`).

## Code Checkpoints, Replay, and Promotion

- Registered Workflow MCP code/checkpoint/lifecycle tools are
  `list_code_versions`, `promote_run_to_pr`, `lab_list_code_checkpoints`,
  `restore_session_checkpoint`, `promote_session_checkpoint_to_pr`,
  `rewind_session_context`, and `stop_workflow_execution`.
- A checkpoint is `durable` only once pushed to the in-cluster checkpoint remote
  (`remoteStatus: pushed`). Only durable checkpoints can be restored;
  `restore_session_checkpoint` hard-resets the target session workspace to that
  commit, and `rewind_session_context` rewinds session conversation context.
- Generic dynamic-script resume-after-edit, per-tool execution checkpoints, and
  terminal checkpoint continuations are UI/API surfaces (not MCP tools). Resume
  starts a NEW run from a terminal source, replaying unchanged calls from the
  done-call journal and re-dispatching only changed calls. A recovery workspace
  is a detached tree that may lack `.git` (`.wfb-diff-git` is excluded) and is
  never an active DevelopmentRun — use `development_run_handoff` /
  `development_run_fork` inside previews.
- `promote_run_to_pr` opens a real GitHub PR (or pushes a branch) for a run's
  unpromoted code version (pass `artifactId` when ambiguous); lab sessions use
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
