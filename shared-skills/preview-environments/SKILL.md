---
name: preview-environments
description: "Operate and prove Workflow Builder PreviewEnvironment lifecycles, live preview workspace attach (PreviewWriteLease, attach_preview_workspace, pnpm preview:attach), unified RefSeed for PR numbers and branch names, and canonical DevelopmentRuns on dev. Use for Previews inventory, app-live (including hybrid Agent Substrate adoption), app-actor-live, system-live and candidate profiles, delta hot-reload sync, durable MinIO overlay rehydration, reversible-prepare verify, digest-bound deliver, zero-credential preview_broker egress, server-side waitFor, sleep/wake, sealed evidence, and signed 12-check teardown. Use workflow-builder for ordinary workflows, gitops for persistent delivery, and software-factory for Delivery Board cards."
---

# Preview Environments

`PreviewEnvironment` is the only user-facing isolated development environment.
Two peer development paths operate on a Ready user-owned preview under one
unified **`PreviewWriteLease`** single-writer ledger (`preview_write_leases`,
monotonic `leaseEpoch`, holder kinds `session | cli_worktree | development_run |
head_seed`):

1. **Live Preview Workspace Attach** — interactive MCP tools
   (`attach_preview_workspace`, `sync_preview_workspace`, `run_preview_command`,
   `verify_preview_workspace`, `deliver_preview_workspace`,
   `detach_preview_workspace`, `restore_preview_baseline`) and local CLI
   (`pnpm preview:attach <preview> [--watch]`) for fast (~1s) delta hot-reload,
   warm detach, reversible-prepare verify, and digest-bound delivery.
2. **Canonical `DevelopmentRun`** (`development_run_*`) — the host-owned
   autonomous/evaluated build workflow, which itself runs on the same shared
   `PreviewWriteLease`, `PreviewSourceSync`, `PreviewVerificationSuite`, and
   `PreviewDelivery` primitives (`#5790`).

The host owns orchestration and credentials. Receivers can run in a vCluster
or on Agent Substrate. Use the leased sync path for interactive edits.

## Start From Current Sources

Read current docs and contracts before acting:
- Workflow Builder: `docs/{preview-environments,preview-environment-agent-development,host-preview-development-lifecycle,dev-sync-normalization,credential-boundary,execution-evidence}.md`
- stacks: `docs/{preview-environment-architecture,preview-environment-runbook,capacity-management}.md`
- References: [Preview Workspace Attach & Egress contract](references/preview-workspace-attach-contract.md) and [DevelopmentRun contract](references/development-run-contract.md)

Inspect current service catalogs, runtime registry, effective APM packages,
adapters, CRD, policy, pins, and live receipts. Do not rely on remembered
services, digests, versions, capacity, run IDs, or timings.

## Authority Model

- Check the exact preview generation and placement. SEA handles vCluster
  provisioning with Kueue admission. The host manages Substrate actors.
- Workflow Builder compiles and persists immutable ChangeSet, Generation,
  DevelopmentPlan, and coordinate-free DevelopmentExecution; the compiler
  selects `prepare`, `apply`, `observe`, `verify`, `deliver`, and `cleanup`
  adapters (callers never name adapters or arbitrary commands).
- The host derives repos, full revisions, workspace, identities, credentials,
  policy, agent/APM config, and delivery coordinates; the broker re-reads the
  live immutable tuple before every boundary crossing and the preview validates
  the minted leaf independently.
- Dapr owns durable workflow state; receivers own source-generation and health
  receipts; the delivery adapter owns GitHub writes; Tekton and ArgoCD own
  persistent build and deployment.
- Presentation and agents never receive namespaces, pod addresses, DB URLs,
  NATS subjects, preview credentials, kubeconfigs, GitHub write targets, or
  provider secrets.

## Choose source and placement

For `launch_preview_environment` omit `profile` for **Automatic**.
Choose `services` for the preview and `adopt` for the subset you want
to edit. Include published peers in `services` when your change needs
them. One eligible service without peers can start on a standalone actor.
Automatic PR, branch and fixture launches keep vCluster pod receivers.
In the UI start from **Published image**, **Local edits**, **Branch** or
**Pull request**. Local edits require attaching a writer after launch.

Use `podsOnly: true` if even later adoptions must stay on vCluster pods.
Check `serviceReceivers` and the active lease before editing. A live
receiver can be `vcluster-pod`, `standalone-actor` or `hybrid-actor`.
Recheck `unknown` against the current request. The profile and the
observed service placement answer different questions. Check the measured
`bootSeconds` and current step before diagnosing a slow start.

| Need                                                             | Profile              |
| ---------------------------------------------------------------- | -------------------- |
| Namespaced stacks and application changes in one generation      | `system-live`        |
| Application HMR, hybrid actor adoption, or vCluster PR preview   | `app-live`           |
| Actor-only preview of supported applications                     | `app-actor-live`     |
| Immutable namespaced stacks validation                           | `manifest-candidate` |
| Talos, CNI/CSI, host network/storage, Tailscale, or argocd-agent | `host-candidate`     |

`host-candidate` uses a disposable physical cluster; hub management, Source
Hydrator, and GitOps Promoter changes have no vCluster preview lane. Public
origins and compute capacity are independent: a public preview consumes one
origin from the pool while headless consumes none, and origin availability
never proves Kubernetes capacity exists.

### Adaptive capacity

SEA compiles an immutable plan from profile, services, concurrency, and margin;
one synthetic Kueue Workload reserves that shape on physical dev, and
provisioning starts only after Kueue admission plus a forced-fresh
capacity-observer headroom check. Inspect `/workspaces/<slug>/capacity/debug`
for reservations, queue arithmetic, headroom, PSI, and timers (use
`kubernetes-capacity` for cluster quota/policy). Pressure may accelerate
evidence-gated sleep of idle previews, never terminate active or protected work;
observer failure is never permission to reclaim. Preview vClusters are not an
evaluation lane: canonical evaluation campaigns execute on physical dev under
`benchmark-eval` (use `evaluations`).

### Source-baseline clamp & Golden Tag convergence

Hot-reload receivers seed from `workflow-builder-dev`'s baked source (converged
with Agent Substrate Golden Repo-Service Tags + cold-seed Vite deferral /
`--single-branch` clones, `wfb#6436`/`#6437`, so `workflow-builder-dev` only
rebuilds on dependency/toolchain edits). Default launches clamp `sourceRevision`
to `WORKFLOW_BUILDER_DEV_IMAGE_SOURCE_REVISION` (in image-pins ConfigMap and
broker); non-RefSeed mismatches refuse with `source-baseline-mismatch` (SEA
backstop `dev-image-source-revision-mismatch`). Treat that refusal as correct:
rebuild/repin `workflow-builder-dev` or use RefSeed below instead of relaunching.

### Unified RefSeed (PR & Branch Previews) and the Warm Pool

Choose [placement and source loading](references/preview-workspace-attach-contract.md#placement-and-source-loading)
separately. For a local worktree, omit `sourceRef`, then attach and sync.
For a published branch or PR, use **RefSeed**.
- **At launch**, pass `sourceRef: "pr/<n>"` (or `"pull/<n>"` for an open
  same-repo PR) or `"branch/<name>"`. The host resolves the published head.
- **Switch refs** with `seed_preview_environment` (`name`, `sourceRef`) on a
  Ready user-owned preview. The host checks the immutable generation and
  takes a `head_seed` lease. The physical broker owns vCluster updates.
  Standalone actors keep this lease until the update settles. A post-boot
  switch replaces the selected source, including on return to the baked
  revision. Fixture selection stays with that generation.
- **Pick up new commits** with `reseed_preview_environment`. Wait for the
  requested head and `seed.runtime.matchesHead`. An active writer, a stale
  generation, a sleeping preview or a missing seed blocks a re-seed.
- Readiness requires `seed.state === "seeded"` (and `seed.fixture.state ===
  "prepared"` when `acceptanceFixture` is set). `acceptanceFixture` works on
  both `pr/<n>` and `branch/<name>` launches (must include `workflow-builder`).
- User-owned `pr/<n>` and `branch/<name>` previews CAN attach a
  `PreviewWriteLease` or `DevelopmentRun` (branching delivery from the seeded
  head `baseSha`). Reserved automation `pr-<N>` previews and `mode:
  "reconciled"` previews remain strictly immutable (`403
  preview_reserved_pr_immutable` / `preview_reconciled_immutable`). Bare SHAs or
  non-RefSeed refs stay clamped (`source-baseline-mismatch`). Omit
  `sourceRevision` when supplying a PR or branch ref.

A zero `PREVIEW_WARM_POOL_SIZE` disables vCluster prewarming. For a warm
adoption wait on `adoption.member` and verify the new generation after
the ownership transfer. Hybrid service placement is independent.

## Canonical Flow

1. Inspect `list_preview_services` and `list_preview_environments` (which
   project `receiverMode: baked | adopted-active | adopted-dirty`,
   `activeWriteLease`, and `idle` owners including `lease`).
2. Launch an application with `launch_preview_environment` or use
   `launch_system_preview_environment` for infrastructure. Confirm the
   selected services, ref and placement. The host resolves revisions and policy.
3. Wait server-side with `get_preview_environment` + **`waitFor: "ready"`**
   (or `seeded`, `fixture-prepared`, `failed`, `terminal`; `waitSeconds` 1–30s,
   5s interval; `wait.reached: false` is never success) instead of manual
   polling. For cold starts, inspect `bootSeconds` and `preview-boot-telemetry/v1`.
4. **Choose one lease-exclusive development lane** (never both concurrently):
   - **Live Workspace Attach (interactive/CLI inner loop):**
     - Attach via `attach_preview_workspace` (`session` | `cli_worktree`; admin
       `forceTakeover: true` + `takeoverReason` on `409 lease-held`) or locally
       `pnpm preview:attach <preview> [--services ...] [--watch]` (`WFB_HOST_URL`
       / `WFB_API_TOKEN`, short-lived `wfb_plse_v1` lease tokens on
       `/api/preview-leases/*`, 150ms watch debounce, 10m renew).
     - Sync via `sync_preview_workspace` (`files` or `session_workspace`,
       default `mode: "merge"`): unified `PreviewSourceSync` delta sync
       (`.dev-sync-delta-v1.json`, CAS `expectedTreeSha256` with 1-retry on
       `409 tree-digest-mismatch`, 64 MiB compressed / 256 MiB expanded ceilings
       `#5803`, verify-artifact exclusion `#5800`, auto `deps` reconcile).
       Every sync persists a cumulative SHA-256-verified tarball in MinIO
       (`preview_source_state`, `#5789`/`#5791`) that auto-rehydrates across
       sleep/wake and receiver restarts (`GET /api/internal/preview-control/source-overlay`,
       `/healthz` `rehydrationState`).
     - Run catalog-allowlisted commands (`deps`, `migrate`, `test`,
       `seed-catalog`) via `run_preview_command`.
     - Verify via `verify_preview_workspace` (default `freezePolicy:
       "reversible-prepare"` aborts prepare lock before running checks so
       receivers stay writable; mid-verify edits persist `status: "blocked"` /
       `source-mutated-during-verify`; `preview_verify_no_checks_configured`
       returns `allowedCommands` per service `#5797`).
     - Deliver via `deliver_preview_workspace` (`expectedAppliedDigest`,
       `target.kind: "new-branch" | "pull-request" | "bound-branch"`, explicit
       `baseSha`, default `freezeOnDeliver: "abort"` vs `"commit"`; re-verifies
       live tree under prepare lock — `409 preview_delivery_verification_required`
       / `409 preview_delivery_source_drifted`).
     - Detach via `detach_preview_workspace` (default `restoreBaseline: false`
       keeps receivers warm in `adopted-dirty`). Explicit
       `restore_preview_baseline` returns receivers to `baked` and clears
       durable overlays — allowed on unseeded, `branch/<name>`, and failed-seed
       user previews (`#5797`), refused `409 preview_baseline_pr_seeded` on
       active `pr/<n>` / reserved `pr-<N>` (use `reseed_preview_environment`),
       and refused `400 preview_baseline_partial_restore_unsupported` on a
       partial `services` subset (omit `services` or pass all deployed services).
   - **Canonical `DevelopmentRun` (autonomous/evaluated host run):**
     - Call `development_run_start` (deterministic `development-intent-scope/v1`
       and cached repo graph `<work_dir>/.code-graph/{graph,manifest}.json`,
       `#5375`).
     - Follow with `development_run_get` using **`view: "summary"`** (<4 KB) and
       **`waitFor`** (run state or `"isFinal"`, max 30s) plus
       `development_run_follow_output`. Use `development_run_{submit,cancel,checkpoint,fork,handoff,reproduce}`
       as needed (`development_run_apply` is recovery-only; there is no
       `development_run_verify`). Fork atomically restores the pushed checkpoint
       before turn 1.
5. After terminal telemetry grace (`run-archive` 60s sweep / 30s grace `#5377`,
   `v3` `wfb_cuse_v1` redaction `#5366`), verify sealed evidence via
   `list_execution_evidence`, `get_execution_evidence`, and one bounded part or
   telemetry query.
6. Release active leases/runs, re-read the preview generation, call
   `teardown_preview_environment`, and wait server-side with
   `get_preview_teardown_status` with **`waitFor: "complete"`** until the
   signed generation passes every check for its placement.

Honor server-issued next actions, typed failures, refresh delays, cursors, and
generation fences. Generic workflow start, continuation, and promotion tools
are not preview-development alternatives.

Cancellation is host-owned and durable. The runtime may preempt a process-local
provider stream only after persisting the request; `agent.turn_preempted` proves
that fast path but not terminal cleanup. Cross-pod delivery still converges
through Dapr state and the parent DevelopmentRun.

After current-generation verification, the workflow persists a monotonic
accepted-source candidate before optional demo capture or delivery. A later
artifact failure is retryable against that immutable candidate and must not
release it. An attached builder session remains parent-owned while the run is
active: `stop_interactive_session` returns 409
`active_development_run_session`; use `development_run_cancel` and allow the
parent to order evidence and cleanup. Direct session stop is valid after the
run is terminal, including `delivered`, `submission-ready`, `failed`, or
`cancelled`. `submission-ready` is a no-delivery terminal outcome, not a merged
or deployed change; cleanup and session ownership readers must recognize it.

A generic checkpoint continuation is intentionally outside the active
DevelopmentRun. It is permitted only after the source execution is terminal,
materializes a detached tree that may have no `.git`, and has no
`wfb-development`, receiver, preview synchronization, or submission authority.
Use `development_run_handoff` or `development_run_reproduce` to remain inside
the canonical preview-development lifecycle.

## Acceptance data and completion evidence

Use the signed-in preview's own workspace and supported seed data. Host workspace
slugs or registered board fixtures are not proof that a different preview page
contains the data a browser criterion needs. Browser statements must describe
behavior the critic can observe; internal ordering/timing and missing live data
cases belong in meaningful source/component controls. On a source requirement
failure, return feedback to the same implementation item and require fresh
judgment of its changed candidate. Missing environment/proof remains incomplete.

Keep real browser/source acceptance, accepted candidate, demo capture, source
delivery, protected merge, persistent deployment and physical teardown separate.
Retain valid qualified evidence at its exact tuple and recheck only a materially
changed boundary. A review or image build is not a user-path proof; a terminal
session projection is not hands absence. Standing shared harness Deployments
(`dapr-mastra-harness`, `dapr-agent-harness`, and Tier A
`{claude,codex,google}-executor-harness`) are intentional; only run-owned
resources belong in cleanup. Complete each paginated metadata inventory at one
revision and combine pre/post CR observations; do not require unrelated cluster
revisions to stop changing between separate complete reads.

## Targets And Builders

Target kinds are `deployment-service`, `greenfield-module`, `session-runtime`,
`infrastructure`, and `agent-configuration`. A new target requires a catalog
descriptor and, only when necessary, one versioned adapter. It must not add a
new page, workflow, MCP schema, or transport.

Public builder profiles are:

- `codex-executor-py` (default for new DevelopmentRuns post-M12 `#5630`; existing runs keep their stamped runtime)
- `claude-executor-py`, `google-executor-py` (conformance-verified durable executors)
- `dapr-mastra`, `dapr-agent-py` (harness-backed runtimes using Agent Substrate gVisor hands on dev)

Fixture-local `*-host` identifiers are internal mappings, not caller input.
`adk-agent-py`, `kimi-code-cli`, `claude-code-cli-glm`, `claude-code-cli`,
`codex-cli`, `agy-cli`, `dapr-agent-py-local`, and `dapr-mastra-local` are
retired. Do not restore them or a Pydantic preview runtime. General Pydantic AI
skills remain valid for unrelated upstream applications; they are not Workflow
Builder runtime authority.

### Preview services, agent hands and `preview_broker` egress

- **Preview services** run in vCluster pods or dedicated Substrate actors.
  Hybrid adoption keeps the vCluster Dapr sidecar and peers, with an
  `actor-bridge` pod forwarding traffic to the adopted service. MinIO
  overlays (`preview_source_state`) retain synced edits.
- **Agent Substrate `v1.1.0` gVisor Actor Hands (`ate-system`, `agent-substrate`)**
  host isolated tool/workspace execution for `dapr-mastra`, `dapr-agent-py`, and
  `shared-harness-substrate` executor sessions on physical dev (OpenShell is
  retired).

Durable executor and preview-egress rules:

- Default Claude, Codex and Google builders supervise `wfb-development watch`
  in dedicated pods and capture turn and final checkpoints. The optional
  [manual Google builder](references/development-run-contract.md) uses an actor
  with harness delivery tools. Never start a second watcher.
- Shell-free browser critic and baseline-capture agents route onto standing
  Tier A warm shared harnesses (`claude-executor-harness` `2/2` HA,
  `codex-executor-harness`, `google-executor-harness`) via
  `runtimeIsolation: "auto"` (`#5612`, 0-Sandbox dispatch).
- **Zero-credential preview egress (`authMode: "preview_broker"`, `#5781`/`#5792`/`#5795`):**
  inside a preview (`PREVIEW_RUNTIME_EGRESS_URL`), headless durable executors
  auto-default omitted/`user_subscription` authMode to `"preview_broker"`,
  receiving inert key `preview-broker-inert` and
  `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
  (stripping OAuth/API keys; fail-closed 403 outside preview).
  `google-executor-py` runs a pure-Python native Gemini `/v1beta/models/*`
  runner under Restricted PSS without the `agy` binary (`#5795`). `dapr-mastra`,
  `dapr-agent-py` and `cua-agent-py` also route natively
  over `preview-runtime-egress:7000` (`#5793`/`#5794`/`#5795`).
- **Brain-only sessions in previews:** when `PREVIEW_HOST_RUNTIMES_DISABLED=true`,
  brain-only `dapr-mastra` and `dapr-agent-py` sessions (`builtinTools: []`, no
  repo/sandbox/skill/attachment/checkpoint workspace) remain zero-pod/zero-actor
  directly on their harnesses (`dapr-mastra-local`, `dapr-agent-py-local`, and
  `sandbox-executor` are retired `#6218`).

Executor pods, OAuth files, transcripts and MCP sessions stay on physical dev.
The preview cannot mint host ToolHive capabilities. A preview library showing
`mcp_platform_unavailable` is expected. Check account access on dev with
`workflow-builder`. Never forward host provider credentials into a preview.
Persistent builder sessions edit the host checkout and invoke `wfb-development
apply`, `observe`, or `verify`. Submission and cleanup remain parent
DevelopmentRun commands. (`services/cli-agent-py` interactive-CLI builders
`claude-code-cli`, `codex-cli`, and `agy-cli` are retired `#6235`.)

For `system-live`, watch mode covers the primary checkout plus every imported
ChangeSet repository under `/sandbox/work/repositories` and coalesces one burst
into one ordered content generation. Infrastructure edits must remain under the
generation's immutable `candidatePaths`. Agents edit source only; they never
receive Kubernetes credentials or apply rendered manifests.

The watcher publishes the same composite-digest verdict ledger into every
member checkout. After editing any repository, run `wfb-development await-sync`
with `--wait --repo <edited-checkout>` and require `applied` before inspecting
the environment. `failed`, `unwatched`, and `timeout` are not success. A busy
durable phase defers the batch; do not start a second apply authority.

Policy, scope, and admission rejections are permanent for that composite
digest. Only command-gate transitions and responses explicitly marked
`retryable` may defer the same tree. The watcher owns the bounded retry and uses
a fresh operation identity; the Dapr action activity must not replay a
persisted privileged-preview verdict. Removing a rejected edit must trigger
exactly one recovery apply, even when the tree returns to the prior successful
digest.

Dapr workflow history is immutable. A `session-runtime` target verifies one
fixed source canary, then requires a built and pinned image plus a fresh session
for deployed proof. Never hot-patch an existing durable workflow.

## Output And Evidence

Start diagnosis with `development_run_get` (`view: "summary"`) and
`development_run_follow_output`, not Kubernetes. Signals: `process-log`,
`compiler-diagnostic`, `health`, `trace`, `prompt-content`, `tool-content`,
`metric`, `browser-console`, `browser-network`, `deployment` (plus
`runtime-config`, `browser-visual`, `browser-accessibility`, `api-proof`,
`delivery`). Reads are bounded and cursor-fenced to generation/signals; mask
only credentials (`v3` `wfb_cuse_v1`, `#5366`). Direct runs expose caller
verification-route observation (`#5439`). For browser work, verify screenshots/observations
appear while active (CLI supervisors upload/deduplicate; Dapr Agents persist
after tool calls; `run-archive` 60s sweep / 30s grace `#5377` seals
`wfb.execution-evidence/v2`). Use pod/SEA/receiver logs only after product
evidence shows a gap. Evidence is durable; preview runtime state, logical
product data, NATS state, and mutable workspaces are disposable.

## Apply, Verify, And Deliver

- One logical apply uses one generation across the full service set; require one
  `APPLIED` receipt per service plus global convergence. Source-only HMR keeps
  adopted pod UIDs stable (replacement is rollout evidence, not HMR). Receiver
  compile, diff-scope, generation, and health decisions are authoritative.
- Infrastructure apply renders exact stacks baseline and candidate in trusted
  trees, sends a digest-bound delta under one run-generation Lease, pauses only
  that preview's ArgoCD Application, uses one SSA field manager, and rolls back
  failed generations to the prior good generation. An admitted stacks tree with
  no rendered delta is a no-op (no ownership or readiness work). Cleanup
  releases app adoption before infra ownership, retries transient receiver
  transport errors, and resumes ArgoCD only after exact baseline restoration.
- Verification is impact-derived from catalog gates. In
  `preview-host-development.js`, `CONTROL_PROGRESS_LEASED_STAGES.validation = true`
  (`D676a`) leases progress up to 30m, `continueFactoryRegressionContext`
  (`D676b`) supersedes prior `completed-known` epochs on unchanged continuations,
  unstaged runtime leases expire after 90s (`D679c`), unattached sessions
  release directly to cleanup (`D679d`/`D680c`), and refused pre-run handoffs
  classify as `closed-unstarted` (`D680a`/`D680b`).
- `submit` performs current-base preflight and returns idempotent delivery
  receipts (the agent never chooses branch/PR/CI coordinates); persistent
  delivery flows through review, merge, Tekton build/pin, Hydrator/Promoter,
  and ArgoCD.

## Acceptance

For a changed development boundary, require fresh dev-cluster proof:
- invalid/no-op launches create zero lifecycle resources with typed reasons;
- source-only HMR converges within 10s; infrastructure detect <1s, render/policy
  <5s, admitted resources <10s, Deployment/Job readiness <60s;
- unsupported scope/authority rejects with zero mutation; rollback <30s and
  release restores exact baseline;
- combined app + stacks edits coalesce into one generation; controlled restart
  causes no duplicate apply; permanent rejection avoids retry loops; transient
  retry rotates operation identity; removing rejection triggers one recovery;
- command receipts <2s; delivery receipt/typed failure <120s; GitHub checks <30s;
  duplicate idempotency keys create no duplicate delivery;
- all runtimes expose full prompt/tool evidence and structured OTEL spans/metrics
  (`#5798`); UI, REST, MCP, and CLI agree on plan, gates, receipts, output, and
  next actions. Teardown passes the signed checks for that placement.

Keep exact run IDs, SHAs, digests, signatures, and timings in machine-readable
proof, not this skill.

## Teardown

Read [cleanup evidence](references/preview-workspace-attach-contract.md#cleanup-evidence)
for the six standalone actor or twelve vCluster checks. Keep the signed
ticket. A null ticket or a missing resource cannot prove cleanup.

Cancel the DevelopmentRun first. A legacy preview-local active-use refusal must
be handled through its owning legacy surface, then sealed or explicitly
quarantined. Do not launch another. `forceFailed` is only for failed or aged
generations and records evidence loss. Never remove finalizers to bypass owners.

## Readiness Stalls

For a standalone actor, inspect the host record, receiver and seed status.
For vCluster previews, `PreviewEnvironment` on the hub owns readiness. The controller
flips `Ready` only when the preview's Argo CD Application is Synced, Healthy,
at the expected revision, AND its last sync `operationState.phase` is
`Succeeded`. A sync that FAILS transiently and then self-heals leaves the app
Synced+Healthy with a `Failed` operation, and the controller's hard refresh
advances `reconciledAt` without creating a new operation — so the CR waits
forever and every `development_run_start` is refused as not Ready.

Diagnose in this order, not with kubectl guesses: CR
`status.conditions[Ready].reason` (`WaitingForApplication`), then the
Application's `operationState.phase`. When that phase is `Failed` while sync
and health are good, request one fresh sync operation so a `Succeeded` lands.
A preview whose up-Job succeeded and whose origin serves traffic is healthy —
the stall is projection, not provisioning.

## Broker Surface

In broker mode `src/hooks.server.ts` serves a minimal allowlisted HTTP surface —
any unlisted path returns a plain 404 "Not found" (making a missing allowlist
entry look like a routing typo). That allowlist covers:
- `/api/internal/preview-control/*` (including `GET
  /api/internal/preview-control/source-overlay` for receiver boot rehydration);
- Multi-protocol `preview-runtime-egress:7000` LLM routes:
  `POST /api/internal/preview-runtime/v1/{chat/completions,messages,responses}`
  (`PREVIEW_CONTROL_BROKER_ROUTES`) and dynamic
  `POST /api/internal/preview-runtime/v1beta/models/<model>:(generateContent|streamGenerateContent)`
  (`PREVIEW_CONTROL_BROKER_DYNAMIC_ROUTES`), enforcing allowlisted models,
  inline-only content blocks, zero provider server tools, and atomic
  `preview_runtime_budgets`.

When a broker-driven lane or egress route returns 404 while deployed, check the
allowlist first; shipping a new broker route requires its allowlist entry and
test in the same PR.

## Validation

Run focused Workflow Builder domain, adapter, route, fixture, catalog, and MCP
tests. For stacks, select the changed boundary from the runbook and include:

```bash
scripts/gitops/validate-preview-vcluster-surface.sh
scripts/gitops/validate-dev-preview-service-catalog.sh
scripts/gitops/validate-preview-application-policy.sh
scripts/gitops/validate-preview-vcluster-sync-contract.sh
deployment/scripts/tests/test-preview-job-launch-boundary.sh
```

Run the Dapr actor-store validator for Component changes. Image-baked runner or
runtime changes require a rebuild, rendered pins, bounded admission transition,
fresh generation, user-path proof, evidence proof, and teardown proof.

## Skill Boundaries

- Use `agent-substrate` for Agent Substrate `v1.1.0` gVisor agent hands,
  Golden Repo Tags, native checkpoints, and `CronJob/substrate-gc` (distinct
  from preview vClusters and MinIO overlays).
- Use `workflow-builder` for ordinary dynamic-script workflows, sessions,
  traces, and evidence outside preview lifecycle.
- Use `gitops` after DevelopmentRun delivery for builds, pins, promotion, ArgoCD,
  and live deployment proof.
- Use `kubernetes-capacity` for shared quota, cohorts, PSI, physical headroom,
  exact-plan tuning, pressure policy, and dynamic concurrency.
- The ryzen Skaffold loop is retired; dev is the only test and deploy target.
- PR previews (`preview` label) are for interactive review of a change, not a
  merge gate; the `preview/*` commit statuses are advisory (see `gitops`).
- Use `dapr-agents-workflow` for standalone upstream Dapr Agents Python apps.
- Do not create another DevelopmentRun skill; it would duplicate this authority.

## Safety

- Dev only. Do not redirect a preview proof to ryzen.
- Use fresh worktrees from current `origin/main`; preserve unrelated dirty work.
- Do not roll the response path during an active proof.
- Do not expose workspace keys, preview credentials, kubeconfigs, broker leaves,
  OAuth files, provider secrets, or decrypted values.
- Do not merge a proof artifact unless a reviewed delivery task owns that step.
