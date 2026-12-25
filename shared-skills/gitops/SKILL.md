---
name: gitops
description: "Operate PittampalliOrg/stacks delivery and recovery, with dev as the default shared target. Use for ArgoCD or argocd-agent health, Source Hydrator and GitOps Promoter, hub Tekton builds (git-pinned Tasks, Tekton Chains v0.29.0), the Option B artifact release lane (release-verifier VSA, release-review release-verify, exact-head merger, automatic code re-pin, dev Kyverno 3-namespace VSA enforcement), agent-substrate v1.1.0 & CronJob/substrate-gc delivery, claude-executor-harness 2/2 HA, release and runtime image pins, generated overlays, deployment inventory, secrets, Tailscale exposure, Dapr workload readiness, Workflow MCP deployment/auth wiring, and live rollout proof. Use agent-substrate for gVisor actor/tag/GC operations, kubernetes-capacity for shared capacity policy, preview-environments for PreviewEnvironment lifecycles, platform-monitoring for the signal pipeline and Drasi/CDC health, cluster-desired-state for full cluster recreation, and software-factory for the Delivery Board issue-to-merged-PR lane."
---

# GitOps

Hub owns management and delivery; `dev` is the sole active workload and
verification spoke (the `ryzen` spoke was decommissioned 2026-11-26). Scope any
destructive Hub recovery to the user's explicit task and current operational
authorization.

## Authority And Worktrees

```bash
STACKS_ROOT=/home/vpittamp/repos/PittampalliOrg/stacks/main
WFB_ROOT=/home/vpittamp/repos/PittampalliOrg/workflow-builder/main
git -C "$STACKS_ROOT" fetch origin
git -C "$WFB_ROOT" fetch origin
```

Use fresh worktrees from `origin/main` for edits. Never reset a dirty shared
checkout. Resolve disagreements in this order:

1. Current manifests, renderers, validators, and controller code.
2. Rendered desired state and live controller status.
3. Focused repository docs.
4. This skill.

Avoid copying live image tags, versions, app counts, or one-time incident IDs
into skill text. Discover them from source and the target cluster.

## Delivery Model

| Target  | Source and writer                                                                                     | Reconciliation                                                             |
| ------- | ----------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| `dev`   | App merge to GitHub; hub Tekton builds signed GHCR images; `release-verifier` opens release-pin PRs   | Source Hydrator -> GitOps Promoter -> `env/spokes-dev` -> managed dev agent |
| `hub`   | `stacks/main` dry source and generated hub state                                                      | Source Hydrator -> Promoter -> `env/hub` -> hub ArgoCD                      |

The hub is the build and fleet-observation plane. Reconciliation operations run
on the target's local ArgoCD under argocd-agent. A hub status mirror may not
carry local operation history; use the target-local controller when that detail
matters.

## Build Lanes

All lanes live in `packages/components/hub-tekton/manifests/outer-loop-builds/`,
are started by the `github-outer-loop` EventListener, and are boxed in by a
per-lane `ValidatingAdmissionPolicy` (`*-image-build-boundary`) that pins the
run name, creating identity, labels, workspaces, and executor contract. Each
lane resolves an existing image before it builds.

| Lane        | Trigger                                                                       | PipelineRun                              | Status posted                                     |
| ----------- | ------------------------------------------------------------------------------- | ------------------------------------------ | --------------------------------------------------- |
| PR head     | `pull_request` — open, **non-draft**, base `main`, **same-repo head**          | `pr-build-workflow-builder-<head sha12>` | `hub/image-build` on the HEAD, pending -> final    |
| Merge queue | `merge_group` — base `refs/heads/main`, head `refs/heads/gh-readonly-queue/...` | `mq-build-workflow-builder-<sha12>`      | `hub/image-build` on the queue commit             |
| Push (main) | `push` to `main`, per-image path CEL                                          | `outer-loop-<image>-<sha12>`             | `hub/build-<image>` from `finally`                |
| Repair      | `repository_dispatch`, `action: factory-build-repair`, one artifact per call  | `outer-loop-<image>-r<5>` (generateName) | `hub/build-<image>` from `finally`                |
| Dev images  | `push` to `main`, dev-image inputs                                            | `outer-loop-dev-images-*`                | `hub/build-dev-images` from `finally`             |

- **PR head.** Every non-draft, same-repository PR push builds the exact head and
  pushes `ghcr.io/pittampalliorg/<image>:git-<head sha>` **plus**
  `:tree-<tree sha>`, labelled `io.stacks.source-tree`, `io.stacks.build-lane`,
  `io.stacks.source-revision`, `io.stacks.build-run`. The run name is fixed (not
  `generateName`), so a webhook redelivery for the same head is an
  `AlreadyExists` no-op. Drafts never build; `ready_for_review` starts the first
  build. A real hub build failure on a PR head blocks enqueue until a new push.
- **Cancel-on-push.** The `supersede` task cancels other in-flight `pr-head` runs
  for the same PR and image and posts
  `hub/image-build=error "superseded by <head>"` on the stale head, so a burst of
  pushes costs one build. It first asks GitHub for the PR's *current* head and
  fails fast if this run is the stale one, so an out-of-order delivery cannot
  cancel the real head.
- **Reuse resolution.** PR-head and merge-queue lanes run `resolve-tree-image`
  (`present` | `reuse-tree` | `build`; pure decision in `outer-loop-tree-reuse.py`).
  PR CI also reuses verified Hub Tekton `hub/image-build` receipts (`wfb#5371`).
  The push lane runs `resolve-preview-accepted-image`: **`reuse-exact`** (exact
  `git-<sha>` tag with merge-queue lineage labels) > **`reuse`** (content-equivalent
  `preview/immutable-acceptance` receipt) > **`build`**. Because GitHub fast-forwards
  `main` to the queue commit, the push lane normally lands on `reuse-exact`.
- **Repair lane.** The push lane's run name is **fixed** (`outer-loop-<image>-<sha12>`),
  so a webhook redelivery is an `AlreadyExists` no-op — but that also means a
  *failed* push build can never be retried under the same name. The repair lane
  exists for exactly that: `TriggerTemplate-outer-loop-repair.yaml` uses
  `generateName: <run_prefix>-r`, so repairs are `outer-loop-<image>-r<5 chars>`
  and repeatable. It is driven by `repository_dispatch` with
  `action: factory-build-repair` and **one artifact per dispatch**.
  Two traps, both paid for in outages:
  - The dispatch payload must carry a nested `body.repository`. Splatting
    `**repository_payload()` at the top level produces a payload no trigger
    matches: the EventListener answers **202 and starts nothing**.
  - Admission stamps `triggers.tekton.dev/trigger` with the *trigger's own* name,
    so a repair run is labelled `<image>-repair`, not `<image>`. The
    `ValidatingAdmissionPolicy` must admit both. Express that as a **disjunction**
    (`x == a || x == b`), never a list literal: `variables.imageName` is `dyn`
    and `variables.imageName + '-repair'` is `string`, so a list of the two fails
    API-server CEL compilation and wedges the Argo sync. **`kubectl apply
    --dry-run=server` is the authority** — a Go native-CEL unit test passes on the
    broken form because it binds `variables` as `cel.DynType`.
- **Git-pinned Tasks, Chains provenance, and no release build cache.** Release
  and preview Pipelines fetch Tekton Tasks via `resolver: git` pinned to a
  first-parent `stacks` `main` SHA (`has_cache=False`, no shared registry build
  cache on release lanes). Tekton Chains v0.29.0 signs PipelineRuns only
  (`artifacts.pipelinerun.storage: oci`, `enable-deep-inspection: "true"`,
  `artifacts.taskrun.storage: ""`, `artifacts.oci.storage: ""`) using the
  rotated x509 key from the dedicated `tekton-chains-signer` 1Password vault
  (`TEKTON-CHAINS-SIGNER-X509`, namespaced `SecretStore/chains-signer`).
- **Measured end to end (post-Option B / `F1` / `stacks#18836`).** Real
  workflow-builder merges land live on `dev` at **p50 ~13.5 min / p90 ~14.7 min**
  (build or reuse -> Chains sign -> `release-verifier` VSA + PR -> `release-verify`
  + `stacks-ci-required` -> `merge-artifact-publication` -> Source Hydrator ->
  Promoter -> dev ArgoCD). Build lanes carry `retries: 1`; failed PipelineRuns
  are kept **7 days**; Tekton Results keeps **45 days** of history.

## Protected source landing and factory automation

Read current native repository rules and exact-head required checks instead of a
remembered ruleset. Workflow Builder uses GitHub's native merge queue; stacks
uses its protected reconciler/release lane. Respect workstation-writer handover
to Hub source-publisher, binding, and queue-signing roles; never self-attest,
direct-merge, sign a queue group, or hand-pin to finish an automated test. A
`factory:bypass` repair still requires independent review and protected landing.

Keep independent review/attestation, keyless binding refresh, enqueue,
merge-group signing, protected merge, and release deployment distinct. Read the
PR's native `mergeQueueEntry` head/base plus same-group runs and checks (never a
temporary PR merge SHA or synthetic group); a null group head is formation, not
permission to re-enqueue, and source green is not group green. On stacks, the
required-CI aggregator requires every declared applicable workflow for the
immutable merge checkout/base/head with no quiet window; distinguish missing,
pending, and failed receipts before retrying.

Read checks and commit statuses at their exact subject: reconcile older binding
failures against the latest qualified attestation, treat advisory preview
statuses as non-required observations, and read back unknown write effects
instead of resending. Keep one watcher owner, honor rate budgets, preserve
qualified immutable evidence until a material change invalidates it, and trace
deployment end-to-end (merged source -> build/digest -> committed release ->
promotion -> named native Application sync -> owned workload readiness -> user
path). Ready signer pods or staged source never prove App-authenticated effects.

## Failure signals

For a missing delivery or unexpected deployed revision, read
[Failure signals and rollout diagnosis](references/failure-signals.md).
Use `platform-monitoring` when the signal or incident pipeline itself is missing.

## Webhook Delivery Loss

The Funnel edge drops roughly **15% of webhook deliveries with HTTP 502, and
GitHub never retries** — so a `main` push can silently never build, and a lost
`merge_group` delivery stalls a queue entry until GitHub's 60-minute check
timeout.

- The hub CronJob **`outer-loop-webhook-catchup`** (`*/5`, `GRACE_SECONDS=180`)
  covers both classes: each tick it compares `main` HEAD and the open queue refs
  against the PipelineRuns and `hub/image-build` statuses the hub actually has,
  synthesizes the missing `push` or `merge_group` payload, signs it with the
  EventListener's own `github-webhook-secret`, and POSTs it to the EL Service
  in-cluster. **A lost delivery is re-driven within ~8 min.** State lives in the
  ConfigMap `outer-loop-webhook-catchup-ledger` (separate `mergeGroupHistory`
  keys) so a SHA is never replayed twice; results post as `hub/webhook-catchup`.
- Manual remedy when you cannot wait: replay the signed delivery to the
  EventListener yourself (HMAC `X-Hub-Signature-256` from
  `github-webhook-secret`; from the tailnet the EL answers 202 in ~0.2 s).
- Inspect deliveries with `gh api repos/<r>/hooks/<id>/deliveries` and **parse
  with python — `jq` mangles the delivery IDs** (float precision).
- The EventListener answers 202 and logs nothing at info when a trigger overlay
  errors. Read the `tekton-triggers-core-interceptors` pod logs instead of
  editing `config-logging-triggers` (GitOps selfHeal reverts it in seconds).
  Tekton CEL `truncate` is a **receiver method**: `body.x.truncate(12)`.

## Image Pins Have Exactly One Writer

- `scripts/gitops/render-workflow-builder-release-overlays.sh` is the only writer
  of release pins, dev-image env, and execution classes. `--list-outputs` is the
  live inventory — never keep a second copy of that file list.
- The BFF and the sandbox-execution API **read the mounted
  `workflow-builder-image-pins` ConfigMap** (preview vClusters:
  `workflow-builder-image-pins-preview`). Their Deployments carry **no inline
  `*_DEV_IMAGE`, `*_DEFAULT_IMAGE`, `SANDBOX_EXECUTION_CLASSES_JSON`, or
  `SANDBOX_TEMPLATE_IMAGES_JSON` env**. A dev-image bump is therefore a
  ConfigMap-only change and **does not roll the BFF**.
- `scripts/gitops/validate-image-pin-single-writer.sh` proves it four ways:
  inventory from the renderer, freshness against a fresh render, no hand copies
  in any workload manifest or kustomization, and marker ownership (a
  `# renderer:<key>` marker pasted onto a hand-pinned line still fails). It exits
  1 on any hand copy.
- **Resolve rebase conflicts in generated files by re-running the renderer on top
  of `main`, never by hand-merging.** Never hand-edit a generated image-pin
  ConfigMap or kustomization.

## Artifact Release Lane (Option B)

Release authority uses **Conforma (`ec`) verification + SLSA VSA + dev Kyverno
enforcement**. The legacy admission epoch (`factory-build-epoch`,
`declare/probe/activate`), `artifact-publisher-observer`, legacy
`deploy/artifact-authority`, and `review-artifact-publication.yml` are retired.

| Actor | Where | Does |
| --- | --- | --- |
| Release Verifier | hub Deployment `release-verifier`, ns `release-verifier` | Verifies Chains provenance with Conforma (`ec`), writes verifier-signed SLSA VSAs to GHCR, opens/updates `automation/artifact-release` PR on `stacks` |
| Release Review | hub Deployment `release-review`, ns `release-review` | Posts required `release-verify` check (App `5958359`, `stacks` ruleset `21822720`) on every stacks PR head; verifies changed first-party digests + `PASSED` VSA |
| Source Review & Queue Signer | hub ns `artifact-authority` (`artifact-authority-source-review`, `artifact-authority-queue-signer`) | Posts `pr-reviewer/verified` (App `4850685`, standing lane for `automation/artifact-release` once `release-verify` succeeds) and report-only `owner-gate`; signs workflow-builder merge groups |
| Merger | `.github/workflows/merge-artifact-publication.yml` | Re-verifies exact-head CI, `release-verify`, `pr-reviewer/verified`, `pr-reviewer/binding`, ruleset; wakes on `check_run` + `workflow_run` (`PR Reviewer Binding`, `Stacks CI Required`) + `*/5` cron; submits exact-SHA `--merge` |

- **Code-pin automation (`code_pins.py` / `code-repin.yml`).** Moves
  `CODE_REVISION` for `release-verifier` (`Deployment.yaml`), `release-review`
  (`release-review.env`), `source-review` (+ admission), `queue-signer`, and
  `targetRevision` in `apps/artifact-publisher.yaml` together in a two-commit PR
  merged with **`--merge` (never `--squash`)**. Note: `release-review` reads
  `CODE_REVISION` from `ConfigMap/release-review-settings` via `envFrom` — if a
  re-pin updates the ConfigMap without rolling the Pod, restart
  `deploy/release-review` so the new revision takes effect.
- **Atomic cohorts & `review_refs` exclusions.** `policy.cohorts(selected)`
  groups `<name>` and `<name>-dev`; a cohort publishes whole or not at all.
  `release-review` excludes `exemptions.yaml` and
  `ConfigMap-release-policy-allow-lists.yaml` from `review_refs.changed()`, and
  never put literal `ghcr.io/pittampalliorg/<name>@sha256:<64hex>` examples in
  `stacks` docs without checking `review_refs.changed()`.
- **Dev Kyverno VSA Enforcement (`F1`).** Two `ImageValidatingPolicy` resources
  enforce on `dev` (`Deny`/`Fail`, guarded by
  `ValidatingAdmissionPolicy/kyverno-enforcement-guard`, with CEL `podImages`
  deduplication):
  - `hub-release-enforce` — enforces rotated `hubChains` provenance (for
    `agent-overrides` and `ap-piece-*`) plus the third-party allow-list
    (covering `ate-system` and `podcertificate-controller-system` for all 10
    digest-pinned `ghcr.io/agent-substrate/substrate/*:v1.1.0` images plus
    `busybox:1.36.1-uclibc`).
  - `hub-release-vsa` — enforces `releaseVerifier`-signed `PASSED` VSA on the
    **3** hub-Tekton first-party namespaces: `workflow-builder`, `dapr-system`,
    and `preview-control-system` (`openshell` namespace is retired).
- **Agent Substrate `v1.1.0` & retired build targets.** `dev-agent-substrate-crds`
  (wave `-90`), `dev-agent-substrate-podcert` (wave `-80`), and
  `dev-agent-substrate` (wave `-70`) deliver Agent Substrate `v1.1.0`
  (`WorkerPool/gvisor-dev` warm workers configured by `spec.replicas` — `10/10`
  on `dev` — `SandboxConfig/gvisor-default` `v9`, `atenet-router`,
  `atenet-egress` `wfb` `:50051`, `atelet` OTLP relay `#4364`).
  `CronJob/substrate-gc` (ns `workflow-builder`, sync wave `70`, every 15m,
  `curlimages/curl:8.10.1`, Bearer `INTERNAL_API_TOKEN`) drives
  `POST /api/internal/substrate/gc`. The legacy `openshell`,
  `openshell-agent-runtime`, and `cli-agent-py-sandbox` builds/overlays are
  **RETIRED** (use `agent-substrate` for Substrate operations).
- **CI checkout & rollout-only catalog hygiene.** Slow GitHub checkouts retry
  after a minute across `stacks` workflows (`stacks#24125`). Dev
  `argo-tracking-audit` (`packages/overlays/dev/argo-tracking-audit/` and
  `apps/argo-tracking-audit.yaml`) is classified as rollout-only in
  `manifest-candidate-surface.json` (`stacks#24174`).
- **Canonical Kubernetes `resource.Quantity` (`D662`).** Always write exact
  binary/SI multiples in canonical form (e.g. `4Gi`, never `4096Mi`) so ArgoCD
  Server-Side Diff matches API-server normalized state instead of looping in
  selective self-heal `OutOfSync`.

## Sync Latency Facts

- **dev is effectively webhook-driven.** The hub argocd-server's GitHub webhook
  stamps `argocd.argoproj.io/refresh` on the hub-side managed Application and
  argocd-agent carries it to the spoke; dev syncs start **~12 s** after a stacks
  `main` commit. The `timeout.reconciliation` 60 s + 15 s jitter poll is only the
  fallback — and the backstop for the Funnel-502 loss class.
- **A spoke cannot have an ArgoCD webhook at all.** The agent bundle installs
  controller, repo-server, and redis and deliberately no argocd-server, so there
  is no `/api/webhook` to expose. Do not propose one.
- Dev sets `controller.sync.wave.delay.seconds: "0"`
  (`packages/overlays/dev/kustomization.yaml`). The old ~85 s "hook wait" was 27
  sync waves times a 2 s delay, **not** the `db-migrate` hook, which is ~4 s.
- Do not blame polling before checking hooks: a failing hook Job still blocks
  every unrelated resource in that app, image pins included.

## dev-preview-platform Pointer

`packages/overlays/dev/apps/dev-preview-platform.yaml` pins an **exact commit
SHA on purpose** — promotion of that pointer is when dev adopts platform content,
and `validate-preview-live.sh` plus the runner-freshness and managed-agent tests
assert exact-revision equality. **Do not propose tracking `HEAD`.** Contrast
`dev-workflow-builder`, which targets `HEAD`: a change spanning both delivers half
on merge. The app reports `Synced`/`Healthy` the whole time it serves old
content, so read `.spec.source.targetRevision` on the `dev-preview-platform`
Application and test it with `git merge-base --is-ancestor <your-commit> <that
SHA>`.

Protected artifact publication (`hub/release-verifier` opening
`automation/artifact-release` and `merge-artifact-publication.yml` landing it)
is the sole writer advancing `dev-preview-platform`'s pinned `targetRevision`;
the older `Task-update-stacks-image` and standalone pointer workflow are retired.

## Credentials

- Tekton's `github-clone-credentials` is a short-lived **GitHub App installation
  token** minted by the ESO `GithubAccessToken` generator `github-clone` (App
  **2970091**), narrowed to `stacks` + `workflow-builder` with `contents: read`
  and `pull_requests`/`statuses: write` (Tekton never pushes source or pins;
  `stacks` `main` ruleset `21822720` has zero bypass actors).
- Tekton Chains signs with the rotated x509 key from the dedicated
  `tekton-chains-signer` 1Password vault (`TEKTON-CHAINS-SIGNER-X509`), isolated
  from `hub-eso`.
- Never expose tokens, kubeconfigs, decrypted secrets, or OAuth payloads. Rotate
  by tracing ExternalSecret -> SecretStore/ClusterSecretStore -> remote key ->
  consuming pod; verify sync before restart and never print values.

## Choose The Path

| Task                                                     | Start here                                                                                                                                                      |
| -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Understand branch and promotion ownership                | `docs/gitops-architecture-overview.md` and current hub-management manifests                                                                                     |
| Review ArgoCD drift                                      | Compare desired render, Application source/revision, diff, operation state, and live owner mutations                                                            |
| Repair a stuck promotion                                 | Inspect hydrator status, Promoter CRs/PRs/checks, then target Application health before retrying an operation                                                   |
| Diagnose a `1/2` Dapr workload                           | Check app container, `daprd` health/logs, placement/scheduler/control plane, Components, then recycle only the affected pod after proving control-plane health  |
| Diagnose Workflow MCP auth                               | Use the `workflow-builder` skill and `docs/workflow-mcp-server.md`; separate workspace keys, optional session context, and internal assertions                  |
| Deliver or recover durable execution evidence            | Inspect `docs/execution-evidence.md`, object-store config, archive reconciler env, ClickHouse evidence tables, release pins, and the live query surface          |
| Roll the `dapr-mastra` or `dapr-agent-py-sandbox` pin    | `dapr-mastra` feeds `dapr-mastra-harness` (85 s graceful drain) separately from `dapr-agent-py-sandbox`, which feeds `dapr-agent-harness` and the BFF executor image; wait for `rollout status` on the affected harness, `workflow-orchestrator`, and `workflow-builder` before a live proof |
| Roll the `*-executor-py-sandbox` pins                    | `{claude,codex,google}-executor-py-sandbox` feed both the Tier A warm shared executor harnesses (`claude-executor-harness` `2/2` HA + PDB on dev, `codex-executor-harness`, `google-executor-harness`, configured with 16 MiB gRPC message limits per `stacks#19205`) and the BFF `AGENT_RUNTIME_*_EXECUTOR_DEFAULT_IMAGE` per-session/team defaults; wait for `rollout status` on the affected `*-executor-harness`, `workflow-orchestrator`, and `workflow-builder` before a live proof |
| Operate Agent Substrate `v1.1.0` hands, tags, or GC      | Use `agent-substrate` (`ate-system`, `WorkerPool/gvisor-dev`, `CronJob/substrate-gc`) |
| Deliver a Kiota generated action                         | Use `generated-actions` for package authoring and promotion; then prove the reviewed Workflow Builder package, seed hook, `kiota-mcp` / `generated-action-runtime` image pins, hydration/promotion, live catalog row, and one credential-reference execution |
| Triage a run start refused `409 instance_conflict_live`  | Compare the owning service’s instance and child states with the terminal row. Preserve replay history and confirm closure through the owning control before reusing an ID. See `agent-session-recovery`. |
| Diagnose Tailscale exposure                              | Read the owning Ingress/LoadBalancer/ProxyGroup manifests, `docs/tailscale-naming.md`, and `policy.hujson`; identify device versus service-host ownership first |
| Recreate a cluster                                       | Use `cluster-desired-state`                                                                                                                                     |
| Operate a preview vCluster                               | Use `preview-environments`                                                                                                                                     |
| Audit or tune shared capacity                            | Use `kubernetes-capacity`; deliver its reviewed manifests and controller changes through this skill                                                            |
| Deliver a verified DevelopmentRun                        | Start from its linked delivery receipts, then prove review/merge -> Tekton build/digest -> image/config pins -> hydration/promotion -> ArgoCD reconciliation -> live user/runtime path; do not create another source writer |
| Deliver a `system-live` platform/runtime change          | Validate the compiled contract and pre-admission boundaries, rebuild any image-baked runner/runtime, render pins, advance the exact dev-preview-platform pointer, finish with one admitted runner digest, then prove a fresh generation, session, evidence receipt, and teardown |

## Rollout Proof

Follow the complete causality chain. A green PR or a running pod alone is not
proof that the requested behavior is live.

1. **Source:** identify the merged app and stacks revisions.
2. **Build:** prove the expected hub PipelineRun produced the expected image from
   that SHA and pushed the recorded digest — or that a lane legitimately resolved
   `reuse-exact` / `reuse-tree` and name the run it reused.
3. **Pin/render:** inspect release metadata and regenerate any derived overlay
   with its owning script.
4. **Hydrate/promote:** verify dry and hydrated revisions, Promoter gates, PR
   state, and current environment branch.
5. **Reconcile:** verify the target Application source, sync, health, and diff.
6. **Runtime:** read the live Deployment/Job image, relevant env, pod readiness,
   Dapr sidecar state, and logs.
7. **User path:** exercise the authenticated API, UI route, or workflow the
   change was intended to affect.

Use `/admin/gitops/system` as an observation surface, but treat repository,
controller, inventory, and live runtime evidence as authoritative.

Build and promotion state live on the hub (`--kubeconfig ~/.kube/hub-config`):
`pipelineruns -n tekton-pipelines --sort-by=.metadata.creationTimestamp` and
`promotionstrategy,pullrequest,timedcommitstatus,webrequestcommitstatus -A`.
`WebRequestCommitStatus/workflow-builder-workloads-health` (`workloads-health`)
gates promotion over cert-manager mTLS to HA `gitops-deployment-inventory` and
maintains best-effort PR labels (`gitops-promoter`, `env:<branch>`,
`gate:ready|pending`, `stacks#17983`); see
[Failure signals](references/failure-signals.md) for the outage-expiry and
Promoter v0.42.1 transport-error contract. Application and workload state live
on the target (`--context dev`). Inspect one failing owner at a time; do not
bulk-sync or restart unrelated controllers to hide the first causal error.

## Stable Invariants

- Every generated pin/overlay has exactly one writer — run its renderer and
  validator in the same change (see *Image Pins Have Exactly One Writer*).
- `workflowstatestore` is the sole Dapr actor/workflow store, enforced by
  `scripts/gitops/validate-dapr-actor-store-uniqueness.sh`: it rejects dead
  `state.*` Components no sibling kustomization references, same-name Component
  drift within one scope, and any namespace where an unscoped
  `actorStateStore: "true"` store is not the only true store. Preview vClusters
  count as their own cluster scope. No aggregate sweep runs it — run it yourself
  when a change touches Components. Agent application state stays separate and
  must never become a second actor state store.
- The orchestrator reaches product data only through the BFF's internal
  workflow-data HTTP API; `WORKFLOW_DATA_API_MODE` is strict `http` everywhere. A
  DB-fallback mode makes it a second direct-Postgres writer that bypasses the
  projection fence. Environments that set nothing inherit the base ConfigMap, so
  the base value is the one that matters.
- Read `docs/dapr-runtime-invariants.md` and the target sidecars. The host
  control plane, patched workflow worker image and preview vCluster chart
  have separate pins. Check the allowlist in Workflow Builder’s
  `src/lib/server/application/adapters/call-contract-dapr.ts` for each
  caller image. Keep `scripts/gitops/validate-preview-vcluster-surface.sh`
  aligned with any preview chart change.
- Runtime selection comes from the workflow-builder runtime registry and live
  deployment env, not from a remembered pod label.
- On dev, `CronJob/substrate-gc` (sync wave `70`, every 15m -> `POST
  /api/internal/substrate/gc`) reaps orphaned Agent Substrate actors and excess
  snapshot tags in `s3://ate-snapshots` (replacing retired OpenShell sandbox
  retention), and Tier A `*-executor-harness` Deployments (`claude-executor-harness`
  at `2/2` HA + PDB) require 16 MiB gRPC message limits (`stacks#19205`) for
  durable executor transcript/state traffic.
- `system-live` is one immutable preview generation across stacks candidate paths
  and Workflow Builder services. Cataloged Deployments and the registered
  `development-module` hot-reload; `dapr-agent-py` is a session runtime needing a
  built/pinned image plus a fresh session. Do not direct-patch a running durable
  agent. Cleanup releases application adoption first and restores the baseline
  before ArgoCD resumes.
- DevelopmentRun `submit` is the only preview-development delivery entry point.
  Its linked receipts are inputs to the ordinary GitOps chain, not permission for
  an agent to choose branches, repositories, commits, PRs, pins, or ArgoCD
  operations.
- Preview admission is physical-dev authority: the compiled contract binds runner,
  policies, catalog, Dapr/runtime registry, agent/APM snapshot, database
  journal/template, seed set, capacity plan, and ResourceQuota before any
  lifecycle resource exists. Admitting old and new runner digests together is a
  bounded transition only; remove the old digest after proof.
- ActivePieces credentials are reference-forwarded; plaintext credentials must not
  enter workflow JSON, agent prompts, KService env, logs, or PRs.
- Workflow MCP authenticates a workspace principal. Session context supplies
  lineage. It cannot grant a provider account. For external agent tools, use
  `workflow-builder` and the authenticated Studio connection ID. Personal
  accounts remain private even when an agent is shared.
- Read `packages/components/addons/toolhive-dev/CONTRACT.md` for ToolHive.
  GitOps owns platform infrastructure and reviewed releases. The application
  reconciles installations. Verify catalog visibility for the caller, a
  permitted tool call and a denied selection separately. Never patch a
  generated workload or put a provider credential in a manifest.
- The `piece-mcp-server` image serves Activepieces action execution and options.
  Keep its action builds separate from ToolHive releases. The browser MCP
  preset and built-in autofill remain separate from those app accounts.
- Device-backed Tailscale hostnames and service-host VIPs have different ownership
  and cleanup paths. Identify the model before changing ACLs or deleting devices.
- Dev durability: CNPG backs up to in-cluster MinIO; the `offsite-backup-mirror`
  CronJob (workflow-builder ns, 04:15 UTC) rclone-syncs `cnpg-backups` +
  `wfb-run-archives` to Azure `mlflowhub/dev-offsite-backups`.
- Preview product data is one logical `preview_<name>` database on the host
  `preview-db` CNPG cluster through `preview-db-pooler`; the vCluster has no CNPG
  operator, cluster, or PVC. Terminal preview run evidence is sealed into the host
  catalog, `wfb-run-archives`, and `obs.execution_evidence_{spans,logs}` before
  normal teardown.
- `WFB_RUN_ARCHIVE_ENABLED`, evidence retention/grace/quota, and
  `PREVIEW_ARCHIVE_ON_TEARDOWN` are active delivery contracts on dev. Preserve
  prompt/tool content and mask credentials only.
- A direct live patch is diagnostic only. Encode the durable fix in source and
  prove reconciliation restores it.
- Kueue quota, exact preview shapes, physical headroom, observed PSI, public
  origins, and lifecycle limits are separate controls. Use the current capacity
  profiles and `docs/capacity-management.md`; do not tune from one live number.

## Safety Rules

- Do not trigger ArgoCD syncs or roll workflow-builder control-plane pods while a
  preview, benchmark, or durable workflow proof is executing. The orchestrator is
  exempt: rolling `workflow-orchestrator` mid fan-out is proven safe (any replica
  resumes from durable state; the in-band repoll lane recovers lost child
  completions as `customStatus.repolled > 0`) and is verified with
  workflow-builder `scripts/probes/orchestrator-roll-proof.sh`.
- Touching a governed workflow-builder env key or its delivery surfaces requires
  `scripts/gitops/validate-wfb-env-contract.sh` green: every governed key must be
  declared with its required and forbidden surfaces, in both directions. Read the
  current surface map in
  `packages/components/workloads/workflow-builder-preview-vcluster/catalog/wfb-env-delivery-contract.json`
  rather than a remembered one. A mechanism needing opt-in config is not shipped
  until the config is.
- A NEW reconciler lane ships with its OWN dry-run gate, delivered on every
  required surface and defaulted observe-only. The shared
  `SESSION_RECONCILER_DRY_RUN` is already `false` on host and preview, so a lane
  that inherits only the global flag goes live on deploy with no soak. Flipping a
  lane's own gate is a separate change that carries soak evidence.
- Migrations that relabel or replace pods (e.g. a Service repointed at CNPG) must
  sweep NetworkPolicy podSelectors for the OLD labels — a label-pinned egress rule
  is a hidden consumer and fails as silent connect timeouts.
- Do not bypass Promoter for a normal dev rollout.
- Do not delete stale Tailscale devices, Jobs, PVCs, or workflow state until
  ownership and inactivity are proven.
- Do not use direct SQL to author workflows or force product lifecycle state.

## Canonical Sources

`PittampalliOrg/stacks`: `AGENTS.md`; `docs/gitops-architecture-overview.md`,
`docs/outer-loop-promotion.md`, `docs/capacity-management.md`,
`docs/release-verify.md`, `docs/hub-release-authority.md`,
`docs/release-path-reconciliation.md`;
`packages/components/addons/image-provenance-audit-dev/CONTRACT.md`;
`packages/components/hub-tekton/manifests/tekton-chains/README.md`;
`packages/components/hub-management/manifests/{release-verifier,release-review,artifact-authority}/`;
`.github/scripts/release-lane/code_pins.py`;
`.github/workflows/{merge-artifact-publication,code-repin,release-lane-alarms,ci-required}.yml`;
`packages/components/hub-tekton/manifests/outer-loop-builds/`;
`packages/components/{hub-management,hub-spoke-appsets,workloads}/`;
`scripts/gitops/{render-workflow-builder-release-overlays,validate-image-pin-single-writer,validate-workflow-builder-release-pins}.sh`;
`deployment/scripts/tailscale/`; `policy.hujson`.

`PittampalliOrg/workflow-builder`: `docs/workflow-mcp-server.md`,
`docs/durable-session-runtime-contract.md`, `docs/execution-evidence.md`;
`services/shared/runtime-registry.json`; `src/lib/server/gitops/`,
`src/lib/server/lifecycle/`,
`src/lib/server/application/gitops-activity-events.ts`.
