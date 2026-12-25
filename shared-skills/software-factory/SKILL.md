---
name: software-factory
description: "Operate the Workflow Builder Delivery Board on dev from issue intake through verified delivery and cleanup. Use for autonomous phase policy, delegated approvals, preview builds, evaluator repair, independent review, automated attestation/binding and live board state. Use gitops for the protected release/promotion lane and preview-environments for lifecycle operations."
---

# Software Factory

Operate the workspace Delivery Board from issue intake through protected source
delivery, verified deployment and cleanup. Prefer the typed Workflow MCP tools;
the factory's durable owner advances each item. This skill describes current
operations, not permission to start or mutate unrelated work.

## Read the current contract

Start with Workflow Builder `docs/delivery-board.md` and
`docs/software-factory.md`; use `docs/factory-runtime-completion.md` for host
review publication and Hub signing. Verify fresh repository revisions before
source claims. Resolve disagreements using live scoped evidence and current
application/domain code, then documentation, then this skill.

Call `get_workflow_context`, then `get_software_factory` before proposing a
repair. The authenticated workspace owns these operations; an MCP transport
session ID is not workflow authority. Inspect `get_factory_item({cardId})` for
the current attempt, owner decision, findings, review evidence and transitions.
Use the read-only inspection tools `factory_card_timeline`,
`factory_commit_live_on_dev`, `factory_board_health`, `factory_human_gate_state`
(`#5397`), and `factory_model_selection_explain` to audit card history, live dev
deployment status, board health, open human gates, and resolved model routing;
use `start_factory_phase_lab` and `get_factory_phase_lab` for isolated phase
lab experiments.

## Normal autonomous lane

Work cards follow intake → triage → assessed → planning → planned → building →
review → completing → done. Review cards follow reviewing/rereviewing →
reviewed → merged or changes_requested. A failed card is resting and repairable;
it is not the same as canceled. Read the attempt's terminal outcome envelope,
not Dapr COMPLETED, to decide whether its work succeeded.

Intake requires a repository subscription with the work/review lanes enabled.
An authenticated webhook alone does not establish that subscription. Source
reconciliation ensures one durable item owner; it does not dispatch a second
owner. Before diagnosing missing intake, verify the selected repository/lane,
source readability and actual last reconciliation time. The declared reconcile
schedule and the received ticks are separate evidence.

Inspect the complete policy with `get_software_factory`. To change it, preserve
the current row and use `set_factory_policy`; do not invent fields from an old
example or write SQL. Separate switches authorize separate effects:

- `phases`: automatic/manual/disabled for each working phase. A single manual
  triage or planning phase can intentionally leave downstream work waiting.
- `acceptWork`: delegates acceptance of code tasks, including features and docs.
- `approvePlans`: delegates plan approval.
- `mergePullRequests`: lets the factory request protected merge admission after
  required evidence. It does not bypass independent review or GitHub rules.
- `resolveIssues`: governs supported non-code dispositions separately.
- `completionEvidence`: deployment for code that changes a running service;
  documentation uses its explicit reviewed-merge/no-runtime-change contract.
- `verification`: required or advisory evidence according to the selected plan.
- `planningMode`: `triage` (triage-led) vs `phase` (explicit planning phase),
  and `maxAutoResumes` governing bounded automatic continuation.
- `modelSelection` (tiers, rules, default, `reviewIndependence`): `builder`,
  `reviewing`, and `rereviewing` are **ordered lists of 1–4 models**
  (`drizzle/0269` full cutover; single-object `builder` is refused on read and
  write, `#5436`). `builderCooldownSeconds` (60–86400s, defaults to
  `reviewerCooldownSeconds`) bounds cooldown rotation, and only builder
  provider failures advance the builder list. Docs-lane builds honor
  `modelSelection.builder` (`#5432`, `#5435`). Dev runs cross-provider Dapr
  durable executors across all 8 SDLC stages plus direct PRs (for example
  `codex-executor-py` building paired with `claude-executor-py` or
  `google-executor-py` / `googleai/gemini-4-neon` reviewing via portable
  `StructuredOutput` wire schemas, `#6824`) — always inspect live routing via
  `get_software_factory` and `factory_model_selection_explain`.

Check other resting items before changing workspace-wide policy. Honor existing
user approval delegation; do not repeatedly request approval already granted.
For an unattended test, record any manual phase start, approval, retry or source
write as an intervention instead of labeling the assisted sequence autonomous.

## Runtime and implementation

Post-M12 (`#5630`), new SDLC policies and DevelopmentRuns default to the
conformance-verified CNCF Apache-2.0 Dapr durable executors with cross-provider
separation: `DEFAULT_FACTORY_BUILDER_PROFILE = "codex-executor-py"`,
`DEFAULT_FACTORY_PHASE_RUNTIME = "claude-executor-py"`, and
`DEFAULT_DEVELOPMENT_BUILDER_PROFILE = "codex-executor-py"`. The registry's
`defaultRuntimeId` for interactive drafts and Chat configuration remains `dapr-mastra`
(`legacyDefaultRuntimeId` preserves old unstamped Python records), and stored
policies keep their recorded runtimes. Read `builderProfile`, `phaseRuntime`,
published role packages and effective agent configuration for the particular
attempt. Do not switch an existing durable history by changing a default or
treat a pod label as runtime identity.

Check the building attempt's recorded lane (`development-run`, `sandbox-code`,
`sandbox`, or `documentation`). A `development-run` attempt owns a
PreviewEnvironment and canonical DevelopmentRun (used when the plan requires a
live preview check, browser proof, or pre-PR approval). Eligible
`sandbox-code`, `sandbox`, and `documentation` attempts run directly in an Agent
Substrate workspace without booting a PreviewEnvironment. When a light
(`sandbox-code`) build saves a `freshRead` commit via `publish` before hitting
its time limit, it hands that change over to the next build when `main` has not
modified its files and the commit is readable (`#6774`). For `stacks` builds,
the workspace selects and runs the workflows CI will require via
`.github/scripts/required_ci.py` `expected_workflows()` and records any listed
check that cannot run in-sandbox rather than blocking publication (`#6826`).
Respect the existing attempt's binding. For preview placement or GitHub delivery
failures, use the `preview-environments` skill's DevelopmentRun contract and
check the specific source operation before changing credentials or retrying a
publication.

For an eligible live attempt, inspect its stored preview placement,
`serviceReceivers` and verification receipts separately. A standalone
service does not change the builder runtime. The workspace policy can
authorize one trial using `previewServicePilot` with a `cardId` and
`placement` of `standalone` or `hybrid`. Use this only on a host that
supports the field. Read back the policy and preserve all other fields.
Removing a trial only affects future decisions. A trial never forces a
source-only plan onto the live lane.

The initial trial requires a fresh, single-service Workflow Builder issue,
a dedicated Google builder, a public preview and a typed GET of `/api/health`.
Only TypeScript changes under `src/routes/api/health/` qualify. Additional
peers, browser work, fixture data, runtime canaries or a linked head keep
the standard path. Require the pinned full check on an isolated worker,
exact source and branch read-back, sealed evidence and the signed cleanup
ticket. A missing proof stops expansion. The typed proof must record
`requestAuthentication: "anonymous"` for public readiness. A signed-in target
can still serve a separate anonymous GET. Inspect the response artifact.

Cold provisioning can outlast the owner's 90-second request deadline. The
host can still be deciding that tick. It records a slow first binding before
asking the owner to read again. A missed wake leaves the owner's timer intact.
Check the claim, saved decision, request ID and active attempt before recovery.
Never start a second writer to shorten the wait.

A checker can also outlast a single CLI wait. For the same in-flight digest,
repeat the bounded wait and inspect the verdict. An edit can invalidate the
initial capture. Require a successful explicit sync for the finished tree.
On a trial with an isolated full check, compare `details.preflightWorker` on
the successful apply with `details.isolatedCheck` on validation. Match the
receiver generation, applied digest and archive digest. Verify each worker's
own operation ID and cleanup. A failed preflight can also retain its worker
receipt and exit code. Changing the recipe requires a fresh reservation.

When a checkpoint resumes a build, compare the preview name, request ID and
source revision with the earlier reservation. The board and `get_factory_item`
show the original placement for a confirmed resume. A new build reserves
placement again and cannot inherit an actor or verification worker grant.
An updated base may trigger a new verification and a new PR head. Recheck
both the accepted source and the exact commit before reading review status.
Use `development_run_get` with `waitFor: "settled"` for terminal cleanup.
Factory-owned recovery stays with `repair_factory_item`.

Independent reviews (including Claude Opus/Sonnet and Gemini Neon via portable
`StructuredOutput` wire schemas, `#6824`) run natively on standing Tier A
executor harnesses (**`claude-executor-harness` `2/2` HA + PDB**,
**`google-executor-harness`**) paired with **Agent Substrate `v1.1.0` gVisor
Actor Hands** (`shared-harness-substrate`, `#6222`/`#6239`) using **Golden Repo
Tag CoW boot (`~8.65s`)** + incremental `git fetch` preserving
`node_modules`/`.svelte-kit` (`#6234`/`#6236`). Dapr workflow review
control inputs compact `reviewCoverageManifest` and `reviewHostDelivery`
(`#6241`) to stay well within Dapr gRPC payload limits. Browser capture runs
non-blocking, boot lease waits cancel when the calling harness disconnects
(`callerIsGone`), and triage/review sign-in infrastructure retries use 120/240s
backoff (`#6827`); adopted-head checks clone fresh with read-only egress
credentials and retain exact failure diagnostics in their receipt (`#6821`).
Read the build's exact generation and readiness on the lifecycle authority
before calling a pending attempt stalled. Capacity admission, preview boot,
application sync, auth/exposure and execution progress are different waits. A
successful launch request or Ready pod does not prove all of them. Follow the
current owner reason and server refresh interval; do not launch another build
while this one waits.

During review completion, while review hand cleanup stamps, the card projects as
`"Waiting: cleanup"` (`convergence-wait`, `#5636`) — not a failed run or human
gate. On dev, `CronJob/substrate-gc` (every 15m -> `POST /api/internal/substrate/gc`,
`wfb#6242`/`stacks#21931`) reaps orphaned Agent Substrate actors and excess
snapshot tags fail-closed (OpenShell review sandboxes are retired; use
`agent-substrate` for Substrate hand/tag forensics).

For browser acceptance, the route and data must belong to the signed-in preview
workspace. Registered factory-board fixtures exercise only their documented
routes and capabilities. For another UI, use its actual page and supported
preview-owned data with `fixture:null`; do not freeze criteria requiring rows,
runs or events that the fixture cannot produce. Keep internal state/timing and
absent data edge cases in meaningful unit/component controls. A critic's source
requirement failure returns to implementation for the same item; environment or
missing-proof failures remain incomplete with their actual cause.

## Regression acceptance

Before calling `accept_factory_regression`, read `references/regression-acceptance.md`. It covers plan versus direct-PR authority, `expectedHeadSha: null` for plans, the D339-only edit, the 32-case and D298 rules, repo-root control paths, which recipes can collect which tests, the R1 `factory-regression-proof` required check on `workflow-builder` `main` (ruleset `21820326`), `.factory/regressions/<64-hex>.json` materialization, and the Two-Key Procedure (`D-L181`) for `FACTORY_REGRESSION_CI_PROTECTED_FILES`.

## Independent review, attestation and delivery

Normal factory review supplies a typed verdict, exact reviewed head and retained
evidence. The admitted Hub source publisher (`artifact-authority-source-review`)
posts `pr-reviewer/verified` (App `4850685`) and requests binding refresh. The
normal owner handles queue admission (`workflow-builder`) or `stacksTurnTaking`
serialized landing (`stacks`); `artifact-authority-queue-signer` propagates
eligible source verdicts to the exact native merge group. Under Option B,
`hub/release-verifier` (Conforma + VSA), `hub/release-review` (`release-verify`
App `5958359`), `merge-artifact-publication.yml`, and dev Kyverno
(`hub-release-enforce` + `hub-release-vsa`) own image verification and release
delivery; `FactoryPolicy.devDeploymentRecords` enables dev deployment tracking.
These are separate authorities and separately observable effects.

Do not run workstation attestation, manual binding refresh or queue signing for
a normal factory subject that has handed those writers to the Hub. Respect the
current writer interlock and subject-bound recovery authorization. Never
self-attest or turn a local source review into merge or deployment permission.
`factory:bypass` excludes factory intake for an authorized factory repair; it
does not waive independent review, required CI or protected landing.

Read current exact-head checks and current native queue membership. A source
SHA, temporary PR merge SHA and native queue group SHA are different subjects.
Reconcile historical pre-attestation binding failures against the actual latest
qualified check; do not resend an already successful write. Unknown write
effects require readback, not another write.

For deployment completion, join merged source → immutable build/digest →
committed release/promotion → named native application sync → owned workload
readiness/runtime image → the changed user path. Use the item's `releaseLane`
and the workspace `releaseChain` for diagnosis, keeping their exact subjects
and missing stages distinct. A merge, green build, advanced pin or healthy
parent application alone is insufficient. Use `gitops` for this boundary.

Current delivery, CI, and archive timings:

- `factory-landing` active fallback poll runs every **2m** (holds 30m,
  `#5389`/`#5398`). `run-archive` sweeps every **60s** with a **30s**
  telemetry grace (`#5377`). Regression assessment skips unreferenced optional
  original archives (`#5390`).
- On factory-ordered bases, direct PRs whose files are untouched by base can
  review before a base update when policy carries approvals, required checks
  are not running/failed, and the regression decision stands; work-card landing
  (not direct-PR autofix) gives unknown CI errors and 1–2 unowned `proof-tests`
  failures one rerun before repair (`#6828`). Slow GitHub checkouts retry after
  a minute across `workflow-builder` and `stacks` workflows (`#6825`,
  `stacks#24125`).
- `trace_sdlc_journey` reports a timed-out deployment-progress source as
  `unobserved` (never `stalled` or `missed`); the workspace Audit page
  (`listJournal({ includeCard: true })`) projects and renders `{repo}#{number}`
  and current card title (`#6845`); Attention surfaces actionable waiting
  sessions and suppresses stale `needs-approval` badges on ended sessions
  (`#6863`).
- CI triage classifies pre-pytest `uv` install timeouts as
  `uv-dependency-install-timeout` (strict positive allowlist, rerun cap 1,
  `#5431`). `pr-checks.yml` runs `unit-tests` shards, 2
  `mastra-runtime-tests` shards, 4-vCPU `component-tests`, isolated `setup-uv`
  `v2`/`v3` caches, and `pytest-xdist -n 4` on `orchestrator-tests` +
  `dapr-agent-py` (`#5433`, `#5437`).

## Recovery and terminal cleanup

`repair_factory_item` is attempt-scoped: retry a failed latest attempt, reconcile
existing owner/delivery facts, or cancel through canonical lifecycle cleanup.
Choose the narrow supported action after reading the actual owner finding.
`start_factory_phase(planning)` is admitted on `failed` delivered work cards
after a plan-class or `regression-source-budget-exhausted` rework failure
(`#5405`/`#5412`). External GitHub issue closure auto-cancels parked
block-gated cards and withdraws open human gates (`D1008`, `#5368`).
Do not force board or execution rows terminal, reset history or blanket retry
semantic refusals. Budgets are ceilings for specific work, not instructions to
repeat a failed prefix; inspect the effective limits before tuning them.

An active DevelopmentRun owns its builder session. Cancel the parent through
`development_run_cancel`; stopping one session is not canceling the workflow.
Do not reuse a deterministic instance ID until canonical closure is confirmed.
Credit valid checkpoint/recovery evidence where its source, protocol and
generation remain applicable; use the controller's typed handoff/reproduce
lane rather than claiming a generic restart restored a checkpoint.

Done and session-terminated projections do not prove physical resource absence.
Confirm current task-owned runtime/hands cleanup with canonical provider or
complete scoped native metadata. List snapshots must be complete and maintain
one revision within pagination; combine pre/post CR inventories and validate
native ownership. revisions to stop changing between separate complete reads is not itself a task
resource. Preserve evidence and archives. Standing shared harness Deployments —
`dapr-mastra-harness`, `dapr-agent-harness`, and the Tier A warm shared executor
harnesses (`claude-executor-harness` `2/2` HA, `codex-executor-harness`,
`google-executor-harness`) — plus Hub/dev controllers and `ate-system`
`WorkerPool/gvisor-dev` (`spec.replicas` in `stacks`; `10/10` on `dev`) are
intentional services, not per-run cleanup
targets. Use `agent-substrate` for Substrate actor/tag cleanup,
`preview-environments` for signed preview teardown, and `agent-session-recovery`
for durable run forensics.

## Evidence and targets

Maintain a stage ledger with exact source/review/build/generation/digest
subjects, outcomes, observation times, interventions and remaining gaps.
Reuse qualified evidence until a material change invalidates its claim; recheck
only the affected boundary. Preserve failed attempts and setup failures with
their real classifications. One successful observed chain establishes that
chain, not statistical reliability or every replay/fault guarantee.

Dev is the sole active workload target and Hub owns management/delivery (the
ryzen spoke was decommissioned 2026-11-26). Do not introduce a local workstation
writer to make an automated test appear successful.
