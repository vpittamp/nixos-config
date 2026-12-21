---
name: agent-substrate
description: "Operate, inspect, and troubleshoot Agent Substrate v1.1.0 gVisor agent hands on dev (ate-system, WorkerPool/gvisor-dev, SandboxConfig v9, atenet-router, atenet-egress wfb :50051 mTLS FetchSecret, atelet Unix-socket OTLP relay #4364). Use for Golden Repo Tags (POST /api/internal/substrate/golden-tags, CoW ~8.65s boot), native Substrate checkpointing (SyncSuspendActor, CreateTag, RevertActor, CoW source_tag), MinIO s3://ate-snapshots sizing and GC (POST /api/internal/substrate/gc, CronJob/substrate-gc), kubectl-ate forensics, 8-service stitched OTel traces, and WorkerPool RESOURCE_EXHAUSTED saturation backoff. Use workflow-builder for ordinary workflows, agent-session-recovery for durable Dapr session forensics, kubernetes-capacity for cluster quota, and gitops for stacks rollout."
---

# Agent Substrate (`v1.1.0`)

Agent Substrate (`v1.1.0`) is the sole isolated agent-hand substrate on `dev`
(replacing the retired `openshell` / `openshell-agent-runtime` / `sandbox-executor`
backends). Harness brains (`dapr-mastra-harness`, `dapr-agent-harness`, and Tier A
`*-executor-harness` including `claude-executor-harness` `2/2` HA) execute tools
inside gVisor Agent Substrate actor microVMs over SPIFFE mTLS via `atenet-router:443`.

## Start From Source

```bash
STACKS_ROOT=/home/vpittamp/repos/PittampalliOrg/stacks/main
WFB_ROOT=/home/vpittamp/repos/PittampalliOrg/workflow-builder/main
git -C "$STACKS_ROOT" fetch origin
git -C "$WFB_ROOT" fetch origin
```

Read `stacks` `packages/components/addons/agent-substrate-dev/CONTRACT.md` and
`workflow-builder` `src/lib/domain/substrate-*.ts` before changing policy, pins,
or GC limits. Never hand-edit live CRDs, Secrets, or generated image pins.

## Live `dev` Topology

Reconciled declaratively by hub Source Hydrator -> GitOps Promoter -> `argocd-agent`:

| Argo CD App | Wave | Namespace | Core Resources |
| --- | :---: | --- | --- |
| `dev-agent-substrate-crds` | `-90` | `ate-system` | `ate-system` (`pod-security.kubernetes.io/enforce=privileged`), `podcertificate-controller-system`, `ate.dev/v1` CRDs (`WorkerPool`, `SandboxConfig`, plus `CSIDriverConfig` through `v1.1`), controller RBAC |
| `dev-agent-substrate-podcert` | `-80` | `podcertificate-controller-system` | Digest-pinned `podcertificate-controller` (`v1.1.0`) issuing `servicedns.podcert.ate.dev`, `podidentity.podcert.ate.dev`, and `postgres.podcert.ate.dev` projected certs & `ClusterTrustBundle`s |
| `dev-agent-substrate` | `-70` | `ate-system` | `ate-api-server` (BYO CNPG `agent_substrate`/`substrate`, `s3://ate-snapshots/`), `ate-idp-server` (`--issuer=https://idp.ate-system.svc`), `ate-controller`, Talos-patched `atelet` DaemonSet (`/var/lib/atelet`), `atenet-router` (`:443` SPIFFE allowlist), `atenet-egress` (`Envoy 1.38` + `ext-proc`), namespaced `k8s-credential-provider`, `SandboxConfig/gvisor-default`, `WorkerPool/gvisor-dev` |

Key runtime parameters on `dev`:

- **`WorkerPool/gvisor-dev`:** `5/5` warm gVisor workers (`ateworker-gvisor:v1.1.0`,
  `nodeSelector: stacks.io/gvisor=true`), `2 CPU / 4Gi` requests, `6 CPU / 16Gi`
  limits each (accounted in `dev` Kueue `platformBaseline: 28.9 CPU / 72Gi`).
- **`SandboxConfig/gvisor-default`:** `v9` (`20261207.3`), mirrored and SHA-256
  verified at `s3://ate-assets/gvisor/20261207.3/x86_64/gvisor.tar.zstd`.
- **`atenet-router`:** SPIFFE mTLS ingress allowlist for `workflow-builder`,
  `dapr-agent-py`, `agent-browser-mcp-router`, and `atenet-client`, preserving
  authenticated `x-substrate-*` target headers (`wfb#6231`).
- **`atenet-egress` (`wfb` credential provider):** Envoy `1.38` + `ext-proc`
  registers both `k8s.io` and `--credential-provider-name=wfb` targeting
  `workflow-builder.workflow-builder.svc.cluster.local:50051` (SNI
  `workflow-builder.workflow-builder.svc`) for mTLS gRPC `FetchSecret` zero-secret
  GitHub egress injection (`wfb#6221`/`#6226`). All `ate-secret://wfb/...` URIs
  comply with `v1.1.0` `#4210` strict URI validation (lowercase scheme, no `?`/`#`,
  no `.`/`..` segments, `<= 1024` chars).
- **`atelet` Unix-socket OTLP relay (`v1.1.0` `#4364`):** `ate-controller` enforces
  `WorkerPool` `NetworkPolicy` allowing worker pod egress ONLY to `atenet-egress`
  (TCP `443`/`8443`) and DNS (`53`). `ateworker-gvisor` exports OTLP telemetry over
  `atelet`'s Unix socket `/var/lib/ate/atelet-otlp.sock` (mounted via `ate-base`
  `/var/lib/ate`), which relays to `http://otel-collector.observability.svc.cluster.local:4317`
  with zero worker NetworkPolicy exceptions.
- **Hardened admission boundary:** All 10 `ghcr.io/agent-substrate/substrate/*:v1.1.0`
  images plus `busybox:1.36.1-uclibc` are digest-pinned and allowlisted under
  Kyverno `ImageValidatingPolicy/hub-release-enforce` (`Deny`/`Fail`) covering
  `ate-system` and `podcertificate-controller-system`. First-party VSA policy
  `hub-release-vsa` remains scoped to `workflow-builder`, `dapr-system`, and
  `preview-control-system`. Because `atelet` pulls actor images directly outside
  kubelet/Kyverno, `workflow-builder` BFF is the sole `ActorTemplate` writer
  (`--authz-bootstrap-owners`) and enforces digest/VSA pins at template creation.
- **Post-sync atespace bootstrap:** `workflow-builder` actors require the
  `workflow-builder` atespace (absent atespace fails actor/template creation with
  `FailedPrecondition`). Bootstrap idempotently via
  `bash deployment/scripts/agent-substrate/bootstrap-dev-atespace.sh` (or
  `kubectl-ate --context dev create atespace workflow-builder`).

## Preview actors and factory validation

Identify the resource owner before debugging. A service actor serves live
code, a builder edits a repository, and a software-build worker checks an
exact snapshot. They have different lifetimes and credentials. Check
`get_preview_environment` for the service binding. A hybrid receiver uses
the vCluster network while a standalone service uses its own database.
Verify worker capacity, source digest and cleanup separately in the
DevelopmentRun. See the `preview-environments` and `software-factory` skills.

A manual Google workspace trial uses a shared executor paired with its own
session actor. Confirm the pinned platform builder, owner, first-turn checkout,
and `substrate://` binding. Check the scanned checkout and projected service
digest against the same delivery operation. Require `builtinTools: []` on
the shared builder. Run workspace commands through the assigned actor.
A pending operation keeps the session available for a repair turn. Check the
explicit delivery receipt before claiming success. Never copy a Google credential
or a session token into the actor. Preserve the factory's separate builder
and one-writer lease when testing a service receiver.

The offline verification worker runs the check under a Linux child subreaper.
If the checker reports unconfirmed process-group cleanup, keep the verdict
failed even if the compiler printed zero errors. Match the worker UID, recipe,
image and dependency digests, then verify physical teardown.

## Golden Repo Tags (`~8.65s` CoW Boot)

`POST /api/internal/substrate/golden-tags` (`wfb#6234`, `#6236`, Bearer
`INTERNAL_API_TOKEN`) ensures a shared immutable executor `ActorTemplate` and
builds/reuses a Golden Repo Tag named `<repoSlug>-deps-<lock12>-<img12>`:

- Setup actors (`seed-*` / `wfb-golden-*`) are authorized for read-only
  `git-basic` egress via the `wfb` credential provider and fall back to the
  mounted `WORKFLOW_BUILDER_IMAGE_PINS_FILE` when `AGENT_RUNTIME_DEFAULT_IMAGE`
  is unset (`wfb#6236`).
- Shared executor `ActorTemplate`s enforce strict sizing parity
  (`SUBSTRATE_WORKSPACE_RESOURCE_SIZING[runtimeClass]`; no `poolName`,
  `cpuMillicores`, or `memoryMiB` overrides).
- Session provisioning resolves the matching Ready Golden Repo Tag and spawns
  via CoW `CreateActor(source_tag)`, cutting workspace boot to **`~8.65s`**
  followed by an incremental `--single-branch` `git fetch` that preserves warm
  `node_modules` and `.svelte-kit` caches (converged with preview
  `workflow-builder-dev` via cold-seed Vite deferral, `wfb#6436`/`#6437`).

## Native Checkpointing, Snapshot Sizing, and GC

### Native Substrate Checkpoints (`wfb#6225`, `#6229`, `#6237`)

- **Capture:** `SyncSuspendActor` -> `CreateTag` (`wfb-ck-*`) captures the actor
  overlay cleanly, with compensating resume on failure and orphan tag cleanup.
- **Restore / Fork:** `RevertActor` rolls the actor back in place to a
  checkpoint tag; CoW `CreateActor(source_tag)` forks a new actor from a tag.

### MinIO `s3://ate-snapshots` Sizing & Garbage Collection (`wfb#6242`, `stacks#21931`)

Every `CreateTag` (`CopySnapshot`) writes a **full Zstd copy** of the writable
upper layer without cross-tag deduplication:

- `ROOTFS` workspace Tag: **`~300-450 MiB`** each.
- `MEMORY` browser Tag (`wfb-browser-*`): **`~15-35 MiB`** each.
- Dev MinIO `checkpoint-objects` bucket `ate-snapshots` is **`48 GiB`** (with
  `ate-assets` at `4 GiB`).

The dev `workflow-builder` namespace owns `CronJob/substrate-gc`.
It calls `POST /api/internal/substrate/gc` once per scheduled Job, every
15 minutes. Previews omit this CronJob. Check `concurrencyPolicy: Forbid`,
`backoffLimit: 0` and `activeDeadlineSeconds: 300`. The handler has 105
seconds and curl has 120 seconds. Do not retry a timed-out POST by hand.

On HTTP 503 with `aborted` or `deadline_exceeded`, inspect the Job result,
live tags and checkpoint references. Cleanup stops issuing deletes. A
confirmed success or missing-tag result may still arrive and clear only
the matching checkpoint ID and tag reference. A lost reply leaves the
checkpoint unchanged. A later inventory alone cannot confirm its deletion.
Verify the tag before attempting a restore or fork.

Default GC policy (`DEFAULT_SUBSTRATE_GC_POLICY`, fail-closed):

- `orphanActorGraceSeconds: 900` (min 60) — reaps only inactive/resting states
  (`SUSPENDED`, `CRASHED`, `STOPPED`, `FAILED`) when terminal or missing past grace.
- `maxTagsPerSession: 5` (min 1) for active sessions; `terminatedTagRetentionSeconds: 86400`
  for `terminated`/`archived`/`completed` sessions.
- `maxGoldenTagsPerRepo: 2` (floor `1` Ready Golden Tag per repo).
- `maxBrowserTags: 2` (floor `2` Ready warm Chromium `wfb-browser-*` tags).
- `maxDeletesPerSweep: 50` (max 500).

**Fail-closed safety invariants (never bypassed):**
- Protect actors referenced by nonterminal sessions and uncleaned
  `workflow_workspace_sessions` rows. Check evaluation trial ownership through
  the campaign and its ordinary child workflow.
- Never deletes an actor or tag younger than the grace window or with a
  missing/unparseable timestamp.
- Never deletes a tag borrowed by an un-suspended actor, carrying a non-atespace
  scope, or having an unknown/unparseable prefix (`unknown-prefix-preserved`).

## Troubleshooting & Forensics

### Read-Only Cluster & Actor Inspection

```bash
kubectl --context dev get clustertrustbundles,sandboxconfigs
kubectl --context dev -n podcertificate-controller-system get pods
kubectl --context dev -n ate-system get pods,workerpools,networkpolicies
kubectl-ate --context dev get atespace workflow-builder
kubectl-ate --context dev get actors,tags,templates -a workflow-builder
```

Check `CronJob/substrate-gc` runs and last sweep status:

```bash
kubectl --context dev -n workflow-builder get cronjob substrate-gc
kubectl --context dev -n workflow-builder get jobs -l app=substrate-gc --sort-by=.metadata.creationTimestamp
```

### 8-Service Stitched OTel Traces (`wfb#6224`, `v1.1.0` `#4364`)

W3C `traceparent` propagates end-to-end across all 8 services into ClickHouse
(`ate-system` is admitted in `observability-clickhouse-forwarder`
`tail_sampling/workflow` and 4s cAdvisor capacity scraping):

1. `workflow-builder` (BFF)
2. `workflow-orchestrator`
3. Harness (`dapr-mastra-harness`, `dapr-agent-harness`, or `*-executor-harness`)
4. `ate-api-server`
5. `atenet-router`
6. `atenet-egress` (`ext-proc` / `wfb` `FetchSecret`)
7. `atelet` (Unix socket `/var/lib/ate/atelet-otlp.sock` relay)
8. `sandbox_executor` (inside the gVisor actor microVM)

Control-plane components (`ate-api-server`, `ate-controller`, `atelet`) pin
`parentbased_always_on`; `atenet-router` and `atenet-egress` pin
`parentbased_traceidratio` (`0.1`) so parent-sampled workflow traces stitch 100%
without flooding 2s `ListActors` polls. Start from `trace_get_digest` /
`trace_search_spans` before reading pod logs.

### `WorkerPool` Saturation Backoff (`RESOURCE_EXHAUSTED`, `wfb#6240`)

When `WorkerPool/gvisor-dev` (`5/5` warm workers) is momentarily saturated,
`ate-api-server` returns gRPC status code `8` (`RESOURCE_EXHAUSTED`).
`GrpcSubstrateControlClient` handles `CreateActor` and `ResumeActor` with bounded
exponential backoff (`src/lib/domain/substrate-workerpool-backoff.ts`):

- Configured via `SUBSTRATE_WORKERPOOL_BACKOFF_MAX_WAIT_MS` (clamped `0..120_000` ms).
- Emits `substrate.workerpool.saturation_retry` OTel span events during retries.
- Raises typed `SubstrateWorkerPoolSaturationError` (preserving gRPC code `8`) if
  the wait budget expires.

When you see `SubstrateWorkerPoolSaturationError`:
1. Check `kubectl --context dev -n ate-system get workerpool gvisor-dev -o wide`
   and `kubectl-ate --context dev get actors -a workflow-builder` for leaked or
   stuck actors.
2. Verify `CronJob/substrate-gc` is succeeding and not blocked on `Forbid` overlap.
3. Inspect `dev` physical headroom via `kubernetes-capacity` before proposing any
   `WorkerPool/gvisor-dev` replica change (increasing replicas changes
   `platformBaseline` in `kueue-capacity-profiles.yaml`).

## Skill Boundaries & Safety Rules

- Use `workflow-builder` for ordinary workflows, runtime registry routing, and MCP.
- Use `agent-session-recovery` for Dapr durable workflow/session recovery and
  `wfstate_state` / `agent_py_state` forensics.
- Use `kubernetes-capacity` for Kueue `platformBaseline`, `budget`, and physical
  headroom audits.
- Use `gitops` for image pins, Kyverno allowlists, and stacks rollout proof.
- Never delete `ate-system` CA/JWT Secrets, CNPG `agent_substrate` data, or
  borrowed Substrate tags by hand; never bypass `POST /api/internal/substrate/gc`
  safety gates; never resize or reprovision Hetzner servers.

## Canonical Sources

- `PittampalliOrg/stacks`: `packages/components/addons/agent-substrate-dev/{CONTRACT.md,manifests/}`,
  `deployment/scripts/agent-substrate/{bootstrap-dev-secrets,bootstrap-dev-atespace}.sh`,
  `packages/components/active-development/manifests/workflow-builder/manifests/CronJob-substrate-gc.yaml`
- `PittampalliOrg/workflow-builder`: `src/lib/domain/substrate-{gc-reconciler,golden-seeder,workerpool-backoff,checkpoint,actor-lifecycle,credential-provider}.ts`,
  `src/lib/server/application/substrate-{gc-reconciler,golden-seeder,checkpoint-service}.ts`,
  `src/routes/api/internal/substrate/{gc,golden-tags}/+server.ts`
