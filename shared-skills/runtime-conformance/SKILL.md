---
name: runtime-conformance
description: "Verify, admit, and swap DurableSessionRuntime agent runtimes in Workflow Builder. Use for the runtime conformance suite (static pytest lane, live dev-cluster lane, gate.py, results file, generated contract table), flipping conformanceVerified in the runtime registry, the swap-safety `conformance` error and its AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME override, running an unreleased/branch runtime image on host dev through the scoped `agentConfig.runtimeImageRef` per-session override, the runtime-conformance-gate CI job, and adding a new runtime to the registry. Use workflow-builder for ordinary runs and agent-session-recovery for post-loss forensics."
---

# Runtime Conformance

The DurableSessionRuntime contract (`docs/durable-session-runtime-contract.md`
§1-5) is proven per runtime by a two-lane suite. `conformanceVerified: true` in
`services/shared/runtime-registry.json` is the swap-safety admission bit and is
flipped ONLY on gate-checked `static=PASS` AND `live=PASS`.

## Defaults and proof scope

`defaultRuntimeId` currently selects `dapr-mastra` for interactive drafts and
Chat configuration; M12 (`#5630`) defaults new SDLC factory and DevelopmentRun lanes to
the conformance-verified durable executors (`codex-executor-py` builder,
`claude-executor-py` host phases). Existing records retain their runtime, with
`legacyDefaultRuntimeId` resolving old unstamped Python records. Default
selection, capability admission and conformance are different claims. Preserve
existing Python histories and explicitly selectable Python agents. A source-only
Dapr upgrade candidate is not an adopted runtime.

Credit a static/live result only for its recorded subject and protocol/hands
scope. In particular, historical pod-local loss controls do not establish
every Agent Substrate (`agent-substrate`) or newer history/ContinueAsNew case.
Ordinary workflow completion, a synthetic generator restart, and actual Dapr
history replay are different evidence. Do not repeat an unaffected complete
matrix for a new goal. Recheck the affected contract boundary when its subject
changes. A dedicated Google session cannot qualify the optional DevelopmentRun
workspace actor. Verify the published builder, the credential-scoped loopback
tools, checkpoint restoration before the first tool call and the
`google-development-delivery-v1` replay marker. Require the final delivery
receipt before success. Inspect the `session.development_delivery` event.
The scan digest must match the current apply's full workspace digest and
every source-sync target must agree on the receiver's projected digest.
Test cancellation separately and check physical cleanup.

## Start From Source

```bash
WFB_ROOT=/home/vpittamp/repos/PittampalliOrg/workflow-builder/main
git -C "$WFB_ROOT" fetch origin
git -C "$WFB_ROOT" show origin/main:docs/durable-session-runtime-contract.md
```

Read `docs/durable-session-runtime-contract.md` ("Conformance suite",
"Unverified-runtime refusal") and `services/shared/runtime_conformance/`
before touching a check. Never restate the contract from memory.

## Contract As Code

`services/shared/runtime_conformance/` (stdlib only; each host service reaches
it via `sys.path`, no service imports another):

- `contract.py` — `DISPATCH_WORKFLOW_NAME = "session_workflow"` (dispatched)
  and `BRIDGE_GATE_TOKEN = "agent_workflow"` (bridge-eligibility sentinel).
  Two different strings with two roles; conflating them deadlocks
  `CreateWorkflowInstance`. Runtime-owned return keys are
  `success`/`sessionId` plus `output|content`; `agentRuntime` is stamped by the
  orchestrator bridge, so the suite checks it on the bridge-resolved result,
  never on the raw runtime return. Mandatory event vocabulary:
  `session.status_running`, a terminal `session.status_*`, `agent.message`,
  `agent.tool_use`, `agent.tool_result`. Lifecycle: `GET
  /api/v2/agent-runs/{id}/status?summary=true` returns `runtimeStatus` +
  `runtime_status`; a missing id is 404 with detail exactly
  `Agent run not found`; `?includeOutput=true` adds `output` for TERMINAL runs
  only. Repeat terminate on a confirmed missing id. Executor hosts return 2xx
  for repeat deletion of an absent id and delegate pause and resume to Dapr.
  A native Python host must confirm `alreadyGone` and `isComplete` for that id.
  Mastra requires a Lifecycle Controller manifest for deletion. Expect HTTP
  409 with `agent history purge requires a Lifecycle Controller manifest` on
  both unmanifested attempts. The native Python and Mastra hosts require
  `checkpoint-retention-authority-http-409` on resume of the missing id.
  Reject other conflicts and any response from an unintended host.
- `results.py` — `ResultsFile` / `CheckResult`, lanes `static` and `live`.
  Verdict: PASS iff every check PASS; SKIPPED iff any SKIPPED and none FAIL;
  otherwise FAIL; MISSING with no results.

Resolve disagreements against the canonical contract, current registry and
gate-checked evidence. Update stale prose or a proven incorrect constant with
its rationale; do not loosen enforcement merely to match an old document.

## Static Lane

One pytest adapter per host service exercises that service's real code with
only the Dapr sidecar stubbed:

| Host service                   | Runtimes served                                                         |
| ------------------------------ | ----------------------------------------------------------------------- |
| `services/dapr-agent-py`       | `dapr-agent-py`, `cua-agent-py`, `cua-browser-agent-py`                 |
| `services/claude-executor-py`  | `claude-executor-py`                                                    |
| `services/codex-executor-py`   | `codex-executor-py`                                                     |
| `services/google-executor-py`  | `google-executor-py`                                                    |
| `services/dapr-mastra`         | `dapr-mastra`; Node runtime exercised by `tests/conformance/run.py`     |

Retired (tombstoned in `runtime-registry.json`, removed from conformance):
`services/cli-agent-py` (`claude-code-cli`, `codex-cli`, `agy-cli`, `#6223`/`#6235`),
`dapr-agent-py-local` and `dapr-mastra-local` (`#6208`/`#6218`), `openshell-shared`
(`#6238`), `kimi-code-cli`, and `claude-code-cli-glm` (`#3804`).

The Python hosts use `tests/conformance/test_runtime_contract.py`; Mastra uses
`pnpm conformance` in `services/dapr-mastra` via its Python/Node bridge. All write
the file named by `RUNTIME_CONFORMANCE_RESULTS`; the current static runner
collects all six active services. Read that runner before assuming every host is Python.

```bash
cd "$WFB_ROOT"
# NixOS host only: the dapr/grpc wheels need libstdc++ on the loader path.
# Without it a Python host falls back to its dapr stub, records
# dispatch.workflow_registered as SKIPPED, and the gate reports drift.
export LD_LIBRARY_PATH=/nix/store/0iv8glcslgfcgn371lbjr5jjw5a6cqir-gcc-15.3.0-lib/lib
pnpm conformance:static   # == bash scripts/runtime-conformance/run-static.sh
pnpm conformance:gate
```

`run-static.sh` runs every service in its own uv environment (it owns the
per-service `uv run` extras), merges the fresh files into
`services/shared/runtime-conformance-results.json` with `merge.py --lane
static`, then runs the gate with `--write-doc`. A FAIL is recorded and shown by
the gate; pytest itself only exits non-zero on a harness error or a regression
of a runtime already marked `conformanceVerified`.

## Gate

```bash
python3 scripts/runtime-conformance/gate.py \
  --results services/shared/runtime-conformance-results.json \
  --registry services/shared/runtime-registry.json \
  --static-dir <fresh dir of per-service static jsons> \
  --doc docs/durable-session-runtime-contract.md [--write-doc]
```

Always prints the per-runtime table (every canonical registry id with
static/live verdict), then fails on:

1. with `--static-dir`: a fresh static verdict differs from the committed
   static section (fix: rerun `pnpm conformance:static`, commit the file);
2. any `conformanceVerified: true` runtime whose committed verdicts are not
   `static=PASS` AND `live=PASS` (SKIPPED/FAIL/MISSING never count);
3. the doc's generated table between `<!-- runtime-conformance:begin -->` /
   `<!-- runtime-conformance:end -->` differs from the rendered one
   (`--write-doc` rewrites it instead of failing). Never hand-edit the table.

CI: `.github/workflows/pr-checks.yml` runs `mastra-runtime-tests` across 2
shards (including the sidecar image allowlist in `call-contract-dapr.ts`), `agent-runtime-tests` using isolated `setup-uv` `v3`
caches plus `pytest-xdist` installed separately via
`scripts/ci/xdist-requirements.txt` (keeping conformance runs serial and
leaving protected `services/shared/factory-regression-pytest-requirements.lock`
and `services/dapr-agent-py/uv.lock` untouched), and `runtime-conformance-gate`
(`needs: agent-runtime-tests` + `mastra-runtime-tests`) which downloads the
`runtime-conformance-<service>` artifacts and runs the gate. It is a HARD gate:
`ci-required` — the aggregator job the `main` merge queue requires alongside
`hub/image-build` — fails unless every job it needs, this one included,
succeeded. The `preview/gate` context is red by design on trust-root paths
(`.github/workflows`, unmatched paths) and is advisory, not a gate failure.

## Live Lane (dev)

The script calls `agent()` with a published agent. The internal `durable/run`
bridge dispatches the child. Direct `action("durable/run", ...)` calls are
rejected. `scripts/runtime-conformance/live.py` inspects one real child per
runtime in dev and records the same check IDs from live evidence
(status route on the host, bogus-id lifecycle probes, parent terminal status,
`includeOutput` or orchestrator history for the return dict, `session_events`
for vocabulary and childInput acceptance).

1. Launch one run per runtime with Workflow MCP `run_workflow_script` on the
   saved workflow (`workflowName: "runtime-conformance-live"`, with
   `args` containing `agent`, `label` and `holdSeconds`). First use
   `get_workflow_context` and verify the owner, project and saved agent
   version. Pick a probe agent with a shell. Give each run a distinct label
   of 1–96 letters, digits, underscores or hyphens. Use a hold time of 1–180
   whole seconds. A 90-second hold worked on dev. One foreground command
   prints `CONFORMANCE-<label>-START`, waits and prints the matching end
   marker. Its successful result must match the call ID and show both
   markers in order. The last reply line must be `DONE <label>`.
   The two native runtimes use a shared harness and actor. Executor sessions
   can use a dedicated pod, a team or execution pod, or a shared harness.
   Verify the recorded runtime and host for this execution before interpreting
   the result. The two CUA runtimes use dedicated pods.
2. Run ONE PROCESS PER EXERCISED RUNTIME, IN PARALLEL, each into its own
   scratch results file. Per-session hosts are reaped at terminal, so a serial
   runner arrives after the pod is gone.

   ```bash
   python3 scripts/runtime-conformance/live.py \
     --registry services/shared/runtime-registry.json \
     --results "$SCRATCH/live-<runtimeId>.json" --commit "$(git rev-parse HEAD)" \
     --execution <runtimeId>=<workflowExecutionId> \
     --skip <otherRuntimeId>="<reason>" ...
   ```

   The runner writes a `live.exercised` SKIPPED entry for EVERY registry
   runtime it was not given, so pointing `--results` at the committed file
   from several processes clobbers each other's rows.
3. Merge only the exercised runtime's `live` entries into the committed file
   through the `ResultsFile` API (`load`, `lane("live")[rid]`, `save(path,
   commit=...)`), then run the gate with `--write-doc`.

Use one isolated execution per runtime. The runner reads the current
CNPG primary in a read-only transaction. It requires exactly one child
linked by `workflow_execution_id` or `parent_execution_id` and checks
the recorded runtime. An ambiguous child or missing primary leaves a
gap in the evidence. Rerun that check after resolving the cause.

Confirm `get_execution_status.terminalOutcome` for each execution. A
successful parent cannot cover a child error, an unrelated return or a
missing tool result. A terminal host must return the matching child's
successful output. If no in-flight status was observed, the output timing
check stays unexercised.

Follow `session-host-transport.ts`. A shared harness uses its BFF sidecar
route `http://localhost:3500/v1.0/invoke/<app-id>/method/...` even with an
actor workspace. A linked `agent-session-*`, `agent-team-*` or `agent-exec-*`
host uses the current `agent-host-<app-id>` pod IP on port 8002. Resolve
the address on every call. A missing or mismatched link stops the direct
probe. Never send control requests until the missing id returns the exact
404 detail. After a pod is reaped, recover the child return from
`wfstate_state` (`encode(value,'escape')`, then unescape). A transport loss
mid-probe records SKIPPED, never a verdict. Every individual HTTP fetch has a
five-second `AbortSignal` deadline inside the larger command timeout, so a
wedged host cannot stall the runtime matrix.

## Flipping `conformanceVerified`

Only when the committed file shows `static=PASS` AND `live=PASS` for that id:

1. Set `conformanceVerified: true` in `services/shared/runtime-registry.json`
   (the canonical file; the copies are generated).
2. `node scripts/sync-runtime-registry.mjs`.
3. Run the gate with `--write-doc`.
4. Commit registry + generated copies + results file + doc together.

A SKIPPED or FAIL runtime is never verified. The unflip is the same commit set.

## Admission (swap safety)

`src/lib/server/agents/swap-safety.ts`: a target runtime without
`conformanceVerified` is a drop with `capability: "conformance"` and severity
`error` (a third severity beside `reject` and `warn`; a missing field reads as
`false`). The `durable/run` bridge answers HTTP 409 and the direct-spawn gate
throws the same text:

```
Runtime "<id>" is not conformance-verified (services/shared/runtime-conformance-results.json); set AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true or agentConfig.allowUnverifiedRuntime=true to override
```

- Overrides: operator-wide env `AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true`
  or per-dispatch `agentConfig.allowUnverifiedRuntime: true` (literal boolean;
  the string `"true"` does not count).
- An override never hides the drop: the verdict degrades to `warn`, the drop
  stays recorded at severity `error`, and a `runtime.swap_degraded` session
  event is emitted.
- `AGENT_RUNTIME_REJECT_LOSSY_SWAP` does not gate `error`; a `reject` (lossy
  swap with rejection enabled) still outranks it.
- Model servability (`capabilities.modelServability`, `D93`, `#5379`, `#5382`,
  `#5419`, `#5420`): each runtime declares explicit `served` vs `refused`
  model coverage in the registry so incompatible model-to-runtime pairings are
  classified deterministically at admission instead of failing mid-turn.

## Unreleased Runtime Image On Host Dev (`agentConfig.runtimeImageRef`)

The suite verifies the RELEASE-PINNED image. To exercise an UNRELEASED runtime
image on the shared dev cluster — without a preview and without moving the pins
every other agent runs on — pin it on one agent
(`docs/durable-session-runtime-contract.md` "Runtime image override";
`docs/runtime-conformance.md` "Branch image on host dev"):

- Shape (`src/lib/agents/runtime-image-ref.ts`): exactly
  `ghcr.io/pittampalliorg/<repo>@sha256:<64 hex>`. Tags, other registries/orgs
  and un-digested refs are a 400 — campaign and lineage digests must be
  immutable. Validated at save time too (agent-definition compiler, MCP
  `create_agent`), so a bad ref is a definition error, not a launch surprise.
- Family: `<repo>` MUST equal the runtime's registry `imageRepository` — the
  field naming that runtime's DEFAULT per-session image family. The RESOLVED
  default (pin file first, then `AGENT_RUNTIME_*_DEFAULT_IMAGE`) is cross-checked
  at launch as well. A foreign repository is a runtime swap, not an image pin,
  and is a 400.
- Scope: the honoured ref becomes the `agentImage` of THAT ONE per-session host
  request (SEA: `image = request.agentImage or class_config.agentHostImage`) and
  nothing else. It never replaces a shared Deployment: the selected shared
  Mastra or Python harness is untouched. (The `runtime-image-ref.ts` header still
  says "the runtime pools" — stale since wfb #1970 retired them.)
- Switch: the SAME one as the unverified-runtime refusal, not a second flag.
  Without `agentConfig.allowUnverifiedRuntime: true` (literal boolean) or
  `AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true` on the same agent, swap-safety
  records an `error`-class drop `{capability: "runtimeImage"}` and the dispatch
  is refused **409**:

  ```
  Runtime "<id>" per-session image override refused: <detail>; set AGENT_RUNTIME_ALLOW_UNVERIFIED_RUNTIME=true or agentConfig.allowUnverifiedRuntime=true to honour agentConfig.runtimeImageRef
  ```

  With the switch the drop degrades to `warn` naming the ref. An unverified
  TARGET runtime keeps its own 409 text — conformance outranks the image drop.
- Evaluation subjects: publishing a definition for an agent version that sets
  `runtimeImageRef` fails **422** `subject_runtime_image_override`, and campaign
  launch refuses it again defensively (same code, same 422), so campaign digests
  never depend on an unverified pin. Use a canary agent no subject references.

### Which runtimes accept it

| Runtime | Override |
| --- | --- |
| `dapr-mastra` | yes — per-session Agent Substrate actor image (`dapr-agent-py-sandbox`); the shared `dapr-mastra-harness` Deployment is untouched |
| `dapr-agent-py` | yes — per-session Agent Substrate actor image (`dapr-agent-py-sandbox`); the shared `dapr-agent-harness` Deployment is untouched |
| `claude-executor-py` | yes — `claude-executor-py-sandbox` per-session pod; the Tier A shared `claude-executor-harness` (`2/2` HA) Deployment is untouched |
| `codex-executor-py` | yes — `codex-executor-py-sandbox` per-session pod; the Tier A shared `codex-executor-harness` Deployment is untouched |
| `google-executor-py` | yes — `google-executor-py-sandbox` per-session pod; the Tier A shared `google-executor-harness` Deployment is untouched |
| `cua-agent-py`, `cua-browser-agent-py` | yes — `cua-agent-py-sandbox` (unexercised on dev) |

A runtime with no per-session image refuses LOUDLY rather than silently running
the default — `maybeProvisionAgentWorkflowHost` throws 400:

```
Runtime "<id>" provisions no per-session runtime image for this session (<why>), so agentConfig.runtimeImageRef cannot apply; the override never changes a shared Deployment
```

### Recipe

1. Get a digest for that image family. The `*-sandbox` families are built by the
   hub outer-loop lane on pushes to `main` as
   `ghcr.io/pittampalliorg/<repo>:git-<sha>` (path-gated per image; the legacy
   `cli-agent-py-sandbox` build is retired). The PR-head lane
   (`pr-build-workflow-builder`) builds only the root `workflow-builder` image,
   which is NOT an override family. Build lanes and their statuses: `gitops`.

   ```bash
   docker buildx imagetools inspect \
     ghcr.io/pittampalliorg/dapr-agent-py-sandbox:git-<sha>   # read `Digest:`
   ```

2. Put BOTH on ONE canary agent — never one an evaluation subject references.
   MCP `create_agent` takes `allowUnverifiedRuntime: true` and
   `runtimeImageRef: "<digest ref>"` as flat inputs.
3. Exercise it: the live lane against that agent (`live.py --execution
   <runtimeId>=<workflowExecutionId>`) or a canary workflow.
4. Prove which image the run's hands used — never infer it from the pin:
   the `runtime.image_override` session event (deduped by digest, landing beside
   `runtime.swap_degraded`), the session's `runtimeHostLaunchSpec.runtimeImage`
   `{ref, repository, digest, defaultImage}` (`defaultImage` names the pin it
   replaced), and `runtimeImage`/`runtimeImageRef` in the bridge response,
   `childInput`, and the run/session status beside `agentRuntime`. The
   swap-safety report carries the drop at severity `warn`.
5. Remove `runtimeImageRef` (or the canary) when done. Promotion still goes
   through the release pins — this is a test lane, never a delivery path.

## Active and retired runtimes

Read `services/shared/runtime-registry.json` and the generated **Current
runtimes** table in `docs/durable-session-runtime-contract.md`. The seven
active entries currently have both lanes verified. Confirm the entry and
the deployed image before a run.

| Active family | IDs |
| --- | --- |
| Shared harness | `dapr-mastra`, `dapr-agent-py` |
| Durable executor | `claude-executor-py`, `codex-executor-py`, `google-executor-py` |
| CUA | `cua-agent-py`, `cua-browser-agent-py` |

A `retiredRuntimes` entry has no dispatch target. For example,
`browser-use-agent` cannot be enabled by a conformance override. Keep
the history and republish the agent with the fixed browser helper or a
suitable CUA runtime. Check exact HTTPS origins for the browser-only runtime.

## Add A New Runtime

1. Registry entry in `services/shared/runtime-registry.json` with
   `conformanceVerified: false`, `dispatchWorkflowName`/`bridgeGateToken`, the
   `appIdConfigKey`, family, host mode, and honest capability flags.
2. `node scripts/sync-runtime-registry.mjs` (drift tests assert the copies).
3. Static suite: add the runtime to the `tests/conformance/` adapter of the
   host service that serves it (new service: new adapter + `conftest.py`
   wired to `services/shared/runtime_conformance`, and add it to
   `run-static.sh` and the `agent-runtime-tests` CI matrix so a
   `runtime-conformance-<service>` artifact exists).
4. `pnpm conformance:static`; commit the results file and regenerated doc.
   The new row must show `static=PASS`, `live=MISSING/SKIPPED`, verified `no`.
5. CI green: `ci-required` covers `runtime-conformance-gate` and the rest.
6. Live lane on dev: a proof agent for the runtime, one `runtime-conformance-live`
   run, one `live.py` process, merge, gate.
7. Flip `conformanceVerified` per the section above.

## Rules

- Never change runtime behavior to pass a check unless the contract already
  requires it; a real deviation is recorded as FAIL with the code-level reason
  in `evidence`.
- Amend contract text only with a stated rationale, and update `contract.py`
  in the same change.
- A skipped or failing runtime is never verified; SKIPPED is "not exercised",
  not "passed".
- `conformanceVerified` is distinct from `capabilitiesVerified` (capability
  flag honesty, `core/conformance.py`); do not flip one on evidence for the
  other.
- Never hand-edit `runtime-conformance-results.json` or the generated table.
- Never direct-patch the registry on the cluster; registry changes ship
  through source and GitOps.
- `runtimeImageRef` is a scoped test lane: never on a shared Deployment, never
  on an evaluation subject, never a substitute for advancing the release pins.

## Canonical Sources

- `docs/durable-session-runtime-contract.md`
- `services/shared/runtime_conformance/` (`contract.py`, `results.py`)
- `services/shared/runtime-registry.json`,
  `services/shared/runtime-conformance-results.json`
- `scripts/runtime-conformance/{run-static.sh,merge.py,gate.py,live.py}`
- `services/{dapr-agent-py,claude-executor-py,codex-executor-py,google-executor-py,dapr-mastra}/tests/conformance/`
- `src/lib/server/agents/swap-safety.ts`
- `src/lib/agents/runtime-image-ref.ts`,
  `src/lib/server/agents/runtime-image-override.ts`,
  `src/lib/server/sessions/agent-workflow-host.ts`
  (`maybeProvisionAgentWorkflowHost`)
- `src/lib/server/application/domain/evaluations/subject-immutability.ts`
- `docs/runtime-conformance.md` ("Branch image on host dev")
- `.github/workflows/pr-checks.yml` (`agent-runtime-tests`,
  `runtime-conformance-gate`, `ci-required`)
