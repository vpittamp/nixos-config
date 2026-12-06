# DevelopmentRun Contract

Use this reference when operating or changing the canonical preview development
path. Source types and live receipts remain authoritative.

## Public Operations

| Operation | Purpose |
| --- | --- |
| `development_run_list` | List DevelopmentRuns in the authenticated workspace. |
| `development_run_start` | Compile and persist immutable run authority. |
| `development_run_get` | Return plan, phase, gates, receipts, and next actions. Pass `view: "summary"` (<4 KB; `full` can exceed 60 KB) and `waitFor` (any run state or `"isFinal"`, up to `waitSeconds` 1–30s, 5s interval; `wait.reached: false` is never success). |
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

Post-M12 (`#5630`), new DevelopmentRuns default to `codex-executor-py`
(`claude-executor-py` and `google-executor-py` are also first-class durable
executor builder profiles). Per-session executor pods supervise
`wfb-development watch` in their FastAPI lifespan (`#5598`), capture durable S3
code checkpoints on turn/finalize (`#5608`), and invoke `RegressionProof`
through a companion OpenShell Hand (`#5601`). Inside a PreviewEnvironment
(`PREVIEW_RUNTIME_EGRESS_URL`), those headless durable executors automatically
default omitted or `"user_subscription"` `authMode` to `"preview_broker"`
(inert key `preview-broker-inert` over multi-protocol `preview-runtime-egress:7000`,
with `google-executor-py` running a pure-Python native Gemini runner under
Restricted PSS without spawning `agy`, `#5781`/`#5792`/`#5795`); physical-dev
host builders keep `cliAuth` OAuth.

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

A checkpoint continuation from a terminal source is an independent recovery
session, not a DevelopmentRun command. It retains read-only lineage but carries
no preview tuple, adapter, receiver, delivery, or `wfb-development` authority.

`development_run_fork` is different: it creates a lifecycle-owned run and
atomically restores the selected durable checkpoint before its first model
turn. The receipt binds the expected base SHA, restored SHA, immutable target
scope, checkpoint id, and parent lineage; restore or scope failure rejects the
fork instead of starting from a clean checkout.

## CLI Execution Mode: Headless Print Turns

A CLI builder runs in one of two execution modes, and the mode is a runtime
property — never a caller input:

- `native-tui`: the CLI runs as a herdr pane and prompts are injected into its
  pty. This remains the preview-local baseline for `claude-code-cli` and
  `codex-cli` when no headless gate is delivered (`kimi-code-cli` is retired).
- `headless-print`: each turn is its own subprocess speaking the CLI's
  structured stdio protocol (`agy -p --output-format stream-json
  --conversation`, `claude -p --output-format stream-json --verbose --resume`,
  `codex exec [resume <id>] --json`). Default and only supported mode for
  `agy-cli`, whose TUI wedges under pty injection; selected physical-dev
  runtimes opt in via `CLI_AGENT_{CLAUDE,CODEX}_HEADLESS=1`.

Read the current host and preview ConfigMaps before asserting a mode. The
physical-dev runtime is the bounded headless testbed for Claude and Codex,
while the preview-local runtime policy deliberately omits those gates and
retains native TUI. That difference is classified in
`preview-runtime-config-policy.json`; do not copy the gates into previews or
change the classification as incidental drift cleanup.

For the legacy `interactive-cli` adapters, print mode is the structured-transport
equivalent (`google-executor-py` uses Antigravity/Gemini ACP natively, while
`claude-executor-py` and `codex-executor-py` use their respective durable SDK/RPC
executors). Subscription auth is unaffected — headless inherits the same OAuth
token env the pane uses.

Headless invariants (each traces to a live dev failure):

- The `wfb-development` CLI resolves identity from the process environment. A
  headless turn is a direct subprocess with an EXPLICIT env, so the runtime
  widens the curated pane env with `DAPR_AGENT_SESSION_ID`,
  `DAPR_AGENT_SESSION_HOST_INSTANCE_ID`, `WORKFLOW_BUILDER_URL`, and
  `INTERNAL_API_TOKEN` — and nothing else. Provider API keys never cross.
  Without this every stage transition fails
  `interactive session identity is unavailable` while transport looks healthy.
- A headless turn ENDS its subprocess, so a per-turn CLI hook is a turn edge,
  not a session edge. `SessionEnd` is suppressed while a headless runner is
  active; otherwise the durable session dies after turn one.
- Turn continuity is the CLI's own resume handle (conversation / session /
  thread id) captured from the first turn's events. Resume argv is NOT the
  fresh argv: `codex exec resume` accepts only bare flags (`--cd`/`--model`/
  `-c` are a usage error).
- Tool governance still runs through the wfb hook relay. For codex that
  requires `--dangerously-bypass-hook-trust` in the rebuilt `exec` argv;
  without it codex runs with NO hooks and emits no tool events at all while
  still reporting successful turns.
