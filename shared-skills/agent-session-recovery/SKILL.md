---
name: agent-session-recovery
description: "Recover and do forensics on Workflow Builder durable agent sessions and runs after a harness replica, orchestrator, Agent Substrate actor hand, or completion-event loss on dev. Use for a stuck or divergent execution row, a lost child completion, the in-band repoll lane and workflow_script_calls journal, session_events and agent_py_state and wfstate_state forensics, host status probes, kubectl-ate Substrate actor/tag inspection (SyncSuspendActor, RevertActor, CreateTag, POST /api/internal/substrate/gc), compaction checkpoints, and stop/purge/reset/resume lifecycle choices. Use agent-substrate for gVisor Substrate operations, workflow-builder for ordinary run debugging, and runtime-conformance for runtime admission."
---

# Agent Session Recovery

Durable state is the authority; the execution row, the pod, and the Dapr
`runtimeStatus` are projections or transports. Read the durable state first,
judge outcome only by the terminal envelope, and intervene only through the
Lifecycle Controller.

## Scope the owner and the failure

New interactive drafts default to the registry's `dapr-mastra`, while post-M12
(`#5630`) SDLC factory and DevelopmentRun lanes default to the durable Python
executors (`codex-executor-py`, `claude-executor-py`, plus
`google-executor-py`); older Python histories stay pinned to their own runtime.
Read the actual runtime app-id and history stamp before applying a recipe. The
table below describes earlier Python/executor observations, not a guarantee for
every Mastra protocol/hands generation. Never infer real Dapr replay from
restarting a generator.

A completed sandbox/command refusal is tool feedback so the model can change
approach. Transient activity failures retry durably; unknown mutation outcomes
must reconcile with their owner receipt before another effect. A sandbox failure
does not automatically imply brain failure. Preserve the cause in events and
terminal outcomes instead of replacing it with a generic recovery label.

Cancel an active DevelopmentRun through its parent lifecycle command, not only
its agent session. Confirm exact-current execution/generation cleanup receipts,
then verify task-owned physical resources. A terminated session or empty DB
workspace rows alone is insufficient; standing `dapr-mastra-harness`,
`dapr-agent-harness`, and Tier A `*-executor-harness` Deployments are
intentional services. `submission-ready` is terminal without source delivery.

For DevelopmentRun cancellation, wait for `development_run_get` with
`waitFor: "settled"`. Check the execution, lease, command ID, evidence
status and durable recovery checkpoint. Repeating a request uses the same
idempotency key. Allow telemetry to settle after session termination.

`fileCount` and `changedFiles` on a code checkpoint describe the delta
from `beforeSha` to `afterSha`. A turn checkpoint can already contain the
edit when cancellation captures another snapshot. Zero changes can be
correct. Check the parent chain and remote status. For an authorized
recovery, hand off the exact durable checkpoint, read the file first
and compare its content and hash before allowing edits. For the Google
actor builder also match `session.development_delivery` to the applied
generation, digest and operation before `session.status_idle`.

Reuse qualified checkpoint/closure evidence at its recorded subject; a fresh
start is valid when requested or the old history cannot be safely continued.
Do not treat this skill as authority for a fault injection, runtime-state edit
or broad private-history/log/SQL read. Honor current scope and existing user
authorization; prefer typed runtime/trace/lifecycle tools before bounded forensics.

## Start From Source

```bash
WFB_ROOT=/home/vpittamp/repos/PittampalliOrg/workflow-builder/main
git -C "$WFB_ROOT" fetch origin
git -C "$WFB_ROOT" show origin/main:docs/workflow-lifecycle-termination.md
git -C "$WFB_ROOT" show origin/main:docs/dapr-workflow-purge-runbook.md
```

Canonical: `docs/workflow-lifecycle-termination.md` (lifecycle SSOT),
`docs/dapr-workflow-purge-runbook.md` (stop and cleanup), `docs/harness-host.md`
(harness and executor roles), `docs/context-strategy.md` (event log and
compaction projection), `docs/dynamic-script-workflows.md` ("lost child
completions").

## Recovery Classes (historical scoped Python proofs on dev)

| Loss                                   | What happens                                                                                                                                             | Evidence of a clean recovery                                                                                                                                                                                                       |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| (a) harness replica deleted mid-turn   | The same workflow instance resumes on another `dapr-agent-harness` replica within ~1s.                                                                    | `session_events.source_event_id` prefix changes pod (`dapr-agent-harness-<pod>:<epoch>:<n>`); `agent.iteration` count == `agent.llm_usage` count (no duplicate `call_llm`); a `compaction_error` from the dying pod is fenced and harmless. |
| (b) orchestrator rolled mid fan-out    | Execution id unchanged; children keep running on their own hosts; lost completion events are recovered in-band by the repoll lane.                         | `customStatus.repolled` / `repollProbes`; every `workflow_script_calls` row ends `done`, none `skipped`; parent `customStatus.terminal.outcome = success`; no stop/resume used.                                                     |
| (c) Agent Substrate actor / hand disruption | That one tool call errors (or `CreateActor`/`ResumeActor` backs off on `RESOURCE_EXHAUSTED` `#6240`); the harness brain keeps running and can retry or revert via `RevertActor` / CoW `source_tag`. (Legacy `sandbox-executor` / `openshell` recovery is retired.) | `kubectl-ate --context dev get actors,tags -a workflow-builder` shows healthy actor state; `agent.tool_result` recovers on subsequent turns; 8-service OTel trace stitches through `atenet-router` -> `atelet` -> `sandbox_executor`; same execution reaches terminal. |
| (d) lost terminal projection           | Execution row `running` while Dapr says terminal; the reconciler execution-liveness lane repairs it within a tick.                                        | `[session-reconciler] tick:` log shows `executionLivenessScanned`/`executionLivenessRepaired`; the row flips to the envelope's outcome, never to Dapr `COMPLETED` blindly.                                                          |

Judge outcome ONLY by `customStatus.terminal` (`{outcome, error, source}`) or
its mirror `terminalOutcome` (Workflow MCP `get_execution_status`). A
workflow that returns a failure payload is `COMPLETED` to Dapr; a repair
logged `unaudited-legacy` found no envelope and is a finding, not a repair.

Repoll lane (class b): while a cross-app `agent()` call is outstanding the
pump also waits on a durable timer `DYNAMIC_SCRIPT_CHILD_REPOLL_SECONDS`
(default 120); when it wins, one bounded activity `probe_outstanding_children`
invokes each child's `GET /api/v2/agent-runs/{childInstanceId}/status?summary=true&includeOutput=true`.
`COMPLETED` with output (or `FAILED`/`TERMINATED`) resolves the call;
`unknown` (404, transport error, `COMPLETED` without output) never does. The
lane is behind the Dapr patch marker `dynamic-script-child-repoll-v1`, so
histories recorded before it keep the legacy remediation
(stop `{mode:'terminate'}` + resume, or per-call skip).

Live proof: `scripts/probes/orchestrator-roll-proof.sh` (needs
`WFB_BASE_URL` and `WFB_API_KEY`; `--no-roll` is the control run;
`--execution-id` adopts a run launched elsewhere), or the saved workflow
`orchestrator-roll-proof` plus a manual
`kubectl --context dev -n workflow-builder rollout restart deploy/workflow-orchestrator`.
PASS = execution `success`, all journal rows `done`, none `skipped`, no
resume.

## Decision Table

| Symptom                                                            | Check first                                                                                                   | Action                                                                                                                                                              |
| ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Row `running`, no new `session_events` for minutes                 | Host status probe (`runtimeStatus`), last event `source_event_id` pod, harness/executor pod state              | If host says terminal: wait one reconciler tick (class d). If host RUNNING: it is progressing; do nothing.                                                            |
| Row `running`, host 404 `Agent run not found`                      | Parent `wfstate_state` history for the child's completion row; `workflow_script_calls` status                 | Dynamic-script with repoll marker: wait for `repolled` to increment. Pre-marker history: stop `terminate` + UI/API resume-after-edit (re-runs only lost calls; not an MCP tool). |
| Fan-out `customStatus` frozen at stale `outstanding` after a roll  | `customStatus.repolled`/`repollProbes`, journal rows                                                          | Wait for the repoll timer (120s default); never relaunch.                                                                                                            |
| Tool result reports Substrate actor error or `RESOURCE_EXHAUSTED`  | `kubectl-ate --context dev get actors,tags -a workflow-builder`; `kubectl --context dev -n ate-system get workerpool gvisor-dev` | Transient `RESOURCE_EXHAUSTED` backs off automatically (`SUBSTRATE_WORKERPOOL_BACKOFF_MAX_WAIT_MS`, `#6240`); verify `CronJob/substrate-gc` or use `POST /api/internal/substrate/gc` (`agent-substrate` skill) rather than deleting actors by hand. |
| `compaction_error` event, then turn continues on another pod       | `agent.iteration` vs `agent.llm_usage` counts; `_compaction:` key in `agent_py_state`                          | None; fenced by class (a). Duplicate `call_llm` would be the real finding.                                                                                           |
| Start returns 409 `instance_conflict_live`                         | Dapr says RUNNING/PENDING/SUSPENDED for a deterministic id whose row reads terminal                            | Identify the live owner and outstanding children. Preserve replay history until closure is confirmed. Do not enable destructive ID reuse.              |
| Agent lost context after compaction                                | `compaction_complete` (`mode: "projection"`, `eventSequenceCursor`), `ReadSessionEvents` in the roster line    | Under `event_log` the agent calls `read_session_events(after_sequence=…)` itself; verify the durable entry still holds pre-compaction messages.                       |
| Need verbatim tool output from a session                           | `session_events` shows capped output                                                                          | Use `trace_get_tool_calls` (DB view caps at 500 chars; tool clamp is 12,288 chars).                                                                                 |
| `session.status_rescheduled` (`reason=continue_as_new`) on an executor | Interactive turn count vs `continueAsNewTurnThreshold` (default 10) | Normal interactive idle rollover (`#5634`); workflow carries state into the next generation and preserves `session.control.stop`. |
| Executor ended with `terminationReason="approval_round_limit"` | `agent.error` + `session.status_terminated` after repeated approval pauses | Expected second-strike termination (`max_approval_rounds`, `#5637`); inspect why the tool call kept pausing rather than blind-retrying. |
| Row has NULL `dapr_instance_id`                                    | Age vs `EXECUTION_START_ORPHANED_STALE_SECONDS`; engine (`team-run`/`host` rows hold NULL by design)          | Leave it to the start-orphan sub-lane (dry-run by default); never brand or hand-fix.                                                                                 |

## Durable Executor Runtimes (`*-executor-py` / `*-executor-harness`) Forensics

For `claude-executor-py`, `codex-executor-py`, and `google-executor-py`
(built on `dapr-agents==1.1.1` `AgentExecutorBase` + `dapr[workflow]==1.19.0` +
shared `services/shared/executor_host/`):

- **Durable transcript & atomic A/B native state (`agent_py_state`):**
  owner-scoped `DaprSessionStore` stores checkpoints and chunked native session
  state (Codex JSONL rollouts, AGY SQLite snapshots) via an atomic A/B slot
  swap (`native_state` ↔ `native_state_alt`, `#5633`), verifying read-back of
  the new generation before deleting the prior slot. Persist/restore errors on
  the native-state subkey fail loud as best-effort warnings with
  `metadata.continuityDegraded` instead of clobbering a completed/paused turn.
  Manifests and chunks carry a 14-day sliding TTL by default
  (`EXECUTOR_TRANSCRIPT_TTL_SECONDS`, default `1_209_600`s; `"0"` disables,
  `#5637`).
- **Interactive `continue_as_new()` rollover (`#5634`):** long-lived
  interactive sessions roll over workflow history via
  `ctx.continue_as_new(..., save_events=True)` at the idle wake boundary once
  turns reach the threshold (default 10, `EXECUTOR_CONTINUE_AS_NEW_TURN_THRESHOLD`
  or `agentConfig.continueAsNewTurnThreshold`), emitting
  `session.status_rescheduled` (`reason=continue_as_new`) while preserving
  in-flight/same-batch `session.control.stop` signals.
- **`max_approval_rounds` second-strike termination (`#5637`):** the first
  strike (`approval_round == max_approval_rounds`) auto-rejects so the executor
  can wrap up; a second pause (`approval_round > max_approval_rounds`)
  terminates cleanly behind patch `executor-approval-round-limit-terminate-v1`,
  emitting `agent.error` + `session.status_terminated`
  (`terminationReason="approval_round_limit"`).
- **Tier A harnesses, Substrate Hands & Tier B team pods:** shell-free sessions
  under `runtimeIsolation: "auto"` and `shared-harness-substrate` sessions
  (such as Opus 5.5 reviews paired with gVisor Agent Substrate Actor Hands,
  `#6239`) run on standing Tier A warm shared harnesses
  (`claude-executor-harness` `2/2` HA + PDB on dev, `codex-executor-harness`,
  `google-executor-harness`, 16 MiB gRPC limits `stacks#19205`, ephemeral
  `executor-auth` broker) reached via Dapr invoke; Tier B `podSharing: "team"`
  co-locates same-runtime teammates on one Sandbox pod reached on pod IP
  `:8002`.
- **Native Substrate & S3 code checkpoints (`#6225`/`#6229`/`#6237`/`#5608`):**
  Agent Substrate workspaces capture native overlay checkpoints via
  `SyncSuspendActor` -> `CreateTag` (`wfb-ck-*`), restore in place via
  `RevertActor`, or branch via CoW `CreateActor(source_tag)` (with compensating
  resume and orphan tag cleanup on failure). Writable per-session/team pod
  workspaces capture best-effort durable S3 code checkpoints at turn idle and
  finalize (`forceSnapshot=True` retry at finalize if `remoteStatus != "pushed"`).

## Agent Substrate (`v1.1.0`) Actor Forensics & GC

OpenShell (`openshell-shared`), `sandbox-executor` (`dapr-agent-py-local`,
`dapr-mastra-local`), and `cli-agent-py` recovery paths are **RETIRED**. For
`dapr-mastra`, `dapr-agent-py`, and `shared-harness-substrate` executor hands
on `dev` (see `agent-substrate` for full topology):

- **Inspect actors, tags, and templates (read-only):**
  ```bash
  kubectl-ate --context dev get actors,tags,templates -a workflow-builder
  kubectl --context dev -n ate-system get pods,workerpools
  ```
- **Orphaned actor & snapshot-tag reclamation:** `POST /api/internal/substrate/gc`
  (`#6242`, triggered every 15m by `CronJob/substrate-gc` in `workflow-builder`,
  sync wave `70`) reaps terminal/orphaned actors past `orphanActorGraceSeconds`
  (900s), excess `wfb-ck-*` checkpoint tags, superseded Golden Repo Tags, and
  warm browser tags while failing closed on active sessions,
  uncleaned `workflow_workspace_sessions` rows, borrowed tags and
  unknown prefixes. Prefer triggering/inspecting GC over manual `kubectl-ate`
  deletes.
- **Checkpoint recovery:** prefer `RevertActor` (in-place rollback) or CoW
  `CreateActor(source_tag)` (fork) through the product checkpoint APIs rather
  than mutating `ate-snapshots` objects directly.

## Mastra Harness (`dapr-mastra-harness`) Forensics

For `dapr-mastra` sessions (`dapr-mastra-local` is retired), read
Mastra-specific resiliency and telemetry before treating a quiet run as wedged:

- **Graceful drain (`85s`):** `dapr-mastra-harness` uses an `85s` graceful
  drain window on pod termination so in-flight activities settle cleanly.
- **Durable 429/529 backoff (`555s`):** HTTP `429`/`529` provider refusals
  retry up to 8 attempts over durable Dapr timers (`[15, 30, 60, 90, 120, 120,
  120]`s = `555s` total). A multi-minute pause under rate limiting can be an
  active durable timer rather than a lost turn.
- **Per-replica queuing (`ProviderConcurrencyLimiter`):** concurrent calls per
  replica are capped (`zai=2`, `googleai=3`). Inspect OTEL `llm.concurrency.*`
  attributes to separate concurrency queuing from provider stalls.
- **Usage, streaming deltas, and logs:** `agent.llm_usage` emits canonical
  `provider`, `modelSpec`, and `providerModel` fields (`#5438`); transient
  `agent.message_delta` notifications intentionally omit `traceparent` and
  per-delta spans (`#5391`); runtime logs ship over OTLP `/v1/logs`. Prefer the
  bounded trace tools (`trace_get_execution_graph`,
  `trace_get_ranked_anomalies`, `trace_get_entity_slice`,
  `trace_follow_execution`, `trace_get_evidence`, `trace_get_logs`) before
  reading raw pod logs.

## Forensics Recipes (dev)

For each read, resolve exactly one CNPG primary. Substitute the verified
IDs in the queries below. Pass one query at a time to `read_session_query`.

```bash
read_session_query() {
  local primary
  primary=$(kubectl --context dev -n workflow-builder get pod \
    -l cnpg.io/cluster=postgresql-cnpg,role=primary \
    -o jsonpath='{.items[*].metadata.name}') || return 1
  [[ $primary =~ ^postgresql-cnpg-[0-9]+$ ]] || return 1
  kubectl --context dev -n workflow-builder exec "$primary" -c postgres -- \
    psql -X -q -v ON_ERROR_STOP=1 -U postgres -d workflow_builder \
    -Atc "BEGIN READ ONLY; SET LOCAL statement_timeout='10s'; $1; COMMIT"
}
```

Session for an execution:

```sql
select s.id, a.runtime, s.runtime_app_id, s.runtime_sandbox_name
  from sessions s join agents a on a.id=s.agent_id
 where s.workflow_execution_id='<execId>' or s.parent_execution_id='<execId>';
```

Timeline (which pod emitted each event):

```sql
select sequence, type, created_at, split_part(source_event_id, ':', 1)
  from session_events where session_id = '<sessionId>' order by sequence;
```

Types to expect: `session.status_rescheduled/running/idle/terminated`,
`session.instructions_applied`, `agent.tool_use/tool_result/message`,
`agent.llm_usage`, `agent.iteration`, `compaction_start/complete/error`,
`state_size`.

Fan-out journal (class b):

```sql
select call_id, seq, status, label, retries
  from workflow_script_calls where workflow_execution_id = '<execId>' order by seq;
```

Durable agent state (`agent_py_state`, keys are LOWERCASED, values bytea):

```sql
select key, convert_from(value, 'UTF8')
  from agent_py_state where key ilike '%_workflow_compaction:%<instance lower>%';   -- compaction checkpoint
select key, length(value)
  from agent_py_state where key ilike '%_workflow_<instance lower>%';               -- durable entry (append-only)
```

A compaction checkpoint is a projection over the retained transcript. Use
supported event and continuation reads. Keep checkpoint state intact.

Orchestrator history (`wfstate_state`), key
`workflow-orchestrator||dapr.internal.workflow-builder.workflow-orchestrator.workflow||<parentInstance>||history-N`:

```sql
select key, encode(value, 'escape')
  from wfstate_state where key like 'workflow-orchestrator||%<parentInstance>%history-%';
```

The child's raw return dict sits in the SubOrchestration completion row; the
`track_agent_run_completed` row carries `result`. `escape` renders `\` as
`\\` and non-printables as `\ooo`; undo both before parsing JSON.

Host status probe (from the BFF pod's daprd; shared harness and testing hosts):

```bash
BFF=$(kubectl --context dev -n workflow-builder get pod -l app=workflow-builder -o jsonpath='{.items[0].metadata.name}')
kubectl --context dev -n workflow-builder exec "$BFF" -c workflow-builder -- node -e \
  "fetch('http://localhost:3500/v1.0/invoke/<app-id>/method/api/v2/agent-runs/<instance>/status?summary=true&includeOutput=true').then(async r=>console.log(r.status, await r.text()))"
```

For a direct host (`agent-session-*`, `agent-team-*` or `agent-exec-*`),
match the session's recorded Sandbox to `agent-host-<app-id>`. Resolve
that pod's current IP on port 8002 for each read. A recycled IP can reach
a different session. Probe while the host is running. Once reaped, use
the parent's `wfstate_state` and require the exact child `sessionId`.
An actor workspace on a shared harness keeps the Dapr route above.

## Lifecycle tools in Workflow MCP

Start with `get_workflow_context`. Match the workspace, authenticated user
and resource before acting. Choose the command that owns the work.

| Intent | Command | Confirmation |
| --- | --- | --- |
| End the current turn and keep the session | `interrupt_interactive_session` | Read `get_interactive_session` for an idle or terminal state. |
| End an independent interactive session | `stop_interactive_session` with `sessionId` only | Use `get_interactive_session_stop_status`. This retains durable history. |
| Reopen an ended interactive session in place | `resume_interactive_session` (`sessionId`, optional `message`, `restoreWorkspace`) or `POST /api/v1/sessions/[id]/resume` | Read `get_interactive_session` for `session.resumed` and a new monotonic `daprInstanceId`; requires unattached workspace API key (`workflow:execute`). |
| Stop an independent workflow and its children | `stop_workflow_execution` with `executionId` and the intended mode | Poll `get_execution_status`. Check `terminalOutcome` separately for the verdict. |
| Cancel a builder with an active DevelopmentRun | `development_run_cancel` with `runId` | Use `development_run_get` and inspect source, evidence and receiver cleanup. |
| Cancel an evaluation campaign | `cancel_evaluation_campaign` with `campaignId` | Inspect `get_evaluation_campaign` for a terminal outcome and child cleanup. |

### First-Class In-Place User Session Resume (`wfb#6438`, `#6439`, `#6441`)

- **Eligibility & atomic CAS reopen (`src/lib/domain/session-resume.ts`, `src/lib/server/application/session-resume.ts`):**
  9 fail-closed guards admit only non-archived, non-coordinator-owned,
  non-teammate, non-development-terminal, non-workspace-orchestrator ended
  (`terminated`/`failed`) sessions (including synthetic `team-run` Chat Team
  leads). `reopenSessionForUserResume` atomically clears stop/completion/lease
  fields, stamps pre-resume `user.*` events with `processed_at = NOW()` (so
  resuming with no initial message enters `idle` without replaying prior
  prompts), reactivates `teams`/`team_members` + the synthetic `team-run`
  `workflow_executions` row (with `rollbackFailedTeamLeadResume` on spawn
  failure), and appends durable `session.resumed`.
- **5-runtime `resumeTranscriptSeed` v1 fallback:** when native runtime state
  (`DaprSessionStore` / `MastraCheckpoint` / `agent_py_state`) is absent or
  expired, each runtime hydrates bounded prior turns plus an explicit workspace
  notice when `workspaceRestored: false` (`role: 'user'` in `dapr-mastra`;
  `is_initial_resumed_turn_scope` matches both `t0:r0` and empty-initial-prompt
  `t1:r0` in `services/shared/executor_host/`).
- **UI SSE cache invalidation:** `invalidateSessionStream()` in
  `src/lib/stores/session-stream.svelte.ts` evicts terminal cached SSE stores
  before reconnect (and `dispose()` immediately evicts terminal entries instead
  of holding them for `KEEP_ALIVE_MS`). Legacy `cli-agent-py` / `autoResume` /
  `resumeFromSessionId` paths are deleted.

- A workflow stop defaults to `terminate`. `interrupt` asks for a cooperative
  pause. `purge` also requests removal of runtime history. `reset` can remove
  state without terminal confirmation. Reserve destructive recovery for a
  known owner and scope whose history can be discarded.
- HTTP 202 or `stopping` means the request was accepted. Wait for confirmation
  before reporting closure. Verify workspace retention and run outcome
  separately. A 404 can mean a missing scoped resource or a reaped host.
- Follow the parent execution for workflow children. On
  `active_development_run_session` or `coordinator_owned`, inspect the
  indicated owner and use its control. The independent stop is available
  after a DevelopmentRun releases the session.
- For an eligible terminal dynamic script, resume after editing in the UI
  or API. Unchanged calls reuse completed journal entries. Changed or lost
  calls can run again. Workflow MCP has no `resume_workflow_execution` tool.
- Tool availability depends on the caller. A workflow stop requires
  `workflow:execute` and is suppressed in script-spawned sessions. If a
  deployment changed the tool list, reconnect the client and recheck scope.
- When paging `trace_search_spans`, keep filters and limit fixed. If the
  server rejects a cursor, follow its suggested restart without that cursor.
  Check access before retrying a missing or inaccessible trace.

## Traps

- Check the target sidecar and `stacks/docs/dapr-runtime-invariants.md`.
  The injector default, workflow worker image and preview version have
  separate owners. For Dapr `1.19+`, Python workflow workers must set
  `disable_stateful_history=True` or Dapr's stateful-history cache can diverge
  across replays/restarts. Verify that flag on any Python worker exhibiting
  unexpected replay or history-cache failures after a Dapr sidecar bump.
- `session_events` tool_result output is capped (500 chars in the DB view;
  12,288-char tool clamp). Verbatim evidence comes from `trace_get_tool_calls`.
- Dynamic-script `sleep()` takes SECONDS.
- Per-session hosts are reaped at terminal; a 404 after terminal is normal.
- A harness session persists an executor Sandbox name but that pod runs no
  workflow worker; its lifecycle goes through Dapr on the harness app-id, and
  a closed executor never means "session closed".
- `read_session_events` (event_log strategy, exempt from tool narrowing) lets
  the agent recover pre-compaction context itself; under `compaction` it is
  hidden and denied.
- Preserve the execution and child IDs, timestamps and trace if cleanup
  stalls. Follow `docs/dapr-workflow-purge-runbook.md` through the owning
  control. Avoid direct Dapr deletes, database edits and Scheduler resets.

## Never Do

- Never hand-edit `workflow_executions`, `sessions`, `workflow_script_calls`,
  or `agent_runs` rows to a terminal status; the reconciler and the envelope
  own that write.
- Do not relaunch merely to recover a known journaled lost call; use the
  supported resume/repoll path when the source is eligible. This does not forbid
  a user-authorized fresh run when continuation is unsafe or unnecessary.
- Never delete a working harness replica, orchestrator pod, or executor
  sandbox to "fix" a stuck turn before reading the durable state (session
  timeline, journal, `wfstate_state` history, host status).
- Never restart the orchestrator while durable workflows are active unless the
  goal is a roll proof; replay order can diverge from persisted history on
  pre-marker runs.
- Never judge a run by Dapr `runtimeStatus`.
- Confirm the parent and every descendant have closed before reusing a
  deterministic instance ID. Resolve conflicting evidence through the owner.

## Canonical Sources

- `docs/workflow-lifecycle-termination.md`
- `docs/dapr-workflow-purge-runbook.md`
- `docs/harness-host.md`
- `docs/context-strategy.md`
- `docs/dynamic-script-workflows.md`
- `scripts/probes/orchestrator-roll-proof.sh`
- `services/workflow-orchestrator/workflows/dynamic_script_workflow.py`
- `services/shared/executor_host/` (`application/session_workflow.py`, `adapters/scoped_session_store.py`)
- `services/{claude,codex,google}-executor-py/`
- `src/lib/server/lifecycle/`
- `src/lib/server/application/session-host-transport.ts`
