# Preview Workspace Attach, RefSeed, and Brokered Egress Contract

Reference contract for Permanent Preview Attach, unified RefSeed, durable overlay
rehydration, reversible-prepare verification, digest-bound delivery, and
multi-protocol zero-credential brokered LLM egress (`#5779`–`#5806`). Source
modules under `src/lib/domain/preview-*.ts` and
`src/lib/server/application/preview-*.ts` remain authoritative.

## PreviewWriteLease Exclusivity (`preview_write_leases`)

One single-writer lease fences every mutating surface per
`(previewName, environmentRequestId)` with a monotonic `leaseEpoch`:

- **Holder kinds:** `session`, `cli_worktree`, `development_run`, `head_seed`.
- **TTL:** 60s–24h (default 30m / 1800s) for interactive and `head_seed` leases;
  `development_run` leases never auto-expire by idle TTL (released on terminal
  run cleanup or admin force-takeover).
- **Receiver modes** (projected on `list_preview_environments` and
  `get_preview_environment` alongside `activeWriteLease`):
  - `baked`: never adopted, or confirmed restored to baked Deployments.
  - `adopted-active`: an active write lease currently owns the receivers.
  - `adopted-dirty`: no active lease, but adopted receivers remain warm serving
    synced edits (e.g., after default warm detach).
- **Mutability & refusal rules:**
  - Reserved automation `pr-<N>` previews and `ownerKind: "automation"` refuse
    interactive leases with `403 preview_reserved_pr_immutable`.
  - `mode: "reconciled"` previews refuse with `403 preview_reconciled_immutable`.
  - Slept or non-Ready previews refuse with `409 preview_not_ready` (except
    explicit baseline restoration on `seed-failed` / `seed-unavailable`).
  - Contention returns `409 lease-held` (single-active-writer) unless a platform
    admin passes `forceTakeover: true` with a non-empty `takeoverReason`, which
    revokes the prior lease and allocates a higher `leaseEpoch`.
  - Active leases hold idle-sleep (`lease` owner) and block `reseed` (`write-lease-held`).

## Placement and source loading

| Goal | Launch and source | Evidence to check |
| --- | --- | --- |
| Iterate on a local Chat change with vCluster peers | Launch `app-live` with `services: ["workflow-builder"]` and omit `sourceRef`. After readiness, attach and sync the local files. | Confirm hybrid adoption from `get_preview_service_logs` reporting `container: "substrate-actor"`. A live lease alone does not identify placement. |
| Load a published PR or branch into a vCluster | `app-live` with `sourceRef`, or the seed action after boot, uses the broker's PR/branch loader. | Check the applied head and seed state. Enabling hybrid adoption does not replace the GitHub checkout helper. |
| Test an eligible service on an actor alone | Launch `app-actor-live` without `sourceRef` for the baked baseline and local sync. For a PR or branch, supply `sourceRef`. The host reads a GitHub archive when the target differs from the baked revision. | Check actor bootstrap, source sync, migration and catalog results separately. A catalog error can follow a successful download. |

Hybrid is a service placement within `app-live`. Check the host's
`VCLUSTER_SUBSTRATE_ADOPTION_ENABLED` and `VCLUSTER_SUBSTRATE_ADOPTABLE_SERVICES`.
The default adoptable list contains only `workflow-builder`. Other services
continue in the vCluster. Check current eligibility before actor-only launches.

For a local worktree, use `pnpm preview:attach` or acquire a `cli_worktree`
lease with `attach_preview_workspace` and a unique `holderId`. For inline
`sync_preview_workspace`, send the changes against the lease's `baseSha`
within the service's sync roots, including deletions. Verify the returned
paths and generation. Run any required cataloged commands against that same
generation. Probe both new and retired routes. A 401 proves no authenticated
access, even when the request specified `authMode: "preview_user"`. Verify a
successful signed-in request before claiming the UI works. Detach the lease
and tear down a disposable preview using its original generation identifiers.

Sync before running commands, even on a ready actor. Match the command's
generation to the sync receipt. For Workflow Builder, `preview-toolchain`
and `test-unit` give a quick smoke test. The full `check` exceeds the
4 GiB actor budget and is blocked on `app-actor-live`. Use a sufficiently
sized coding workspace for it. For factory verification see the
[DevelopmentRun contract](development-run-contract.md#factory-placement-and-github-operations).

If the checkout helper reports `no_github_token`, check the handoff from the
preview broker to the helper command. Agent MCP connections have separate
credentials. Keep secrets out of ordinary workspace commands. A leased local
sync can test a change while checkout is unavailable. It does not validate
the PR loader.

## MCP Workspace & RefSeed Tools

| Tool | Purpose & Key Semantics |
| --- | --- |
| `seed_preview_environment` | Post-boot RefSeed on a running user-owned preview (`pr/<n>`, `pull/<n>`, or `branch/<name>`). Acquires `head_seed` lease, hands over idle `host-dev` adoption (`#5797`), delta-syncs from GitHub, releases lease. |
| `reseed_preview_environment` | Re-sync a running `pr/<n>` or `branch/<name>` preview to its ref's current GitHub head (`started \| queued \| unchanged`). Refused if slept, unseeded, wrong generation, or `write-lease-held`. |
| `attach_preview_workspace` | Acquire `session` (default) or `cli_worktree` write lease and idempotently adopt hot-reload receivers. Admin-only; supports `forceTakeover` + `takeoverReason`, `ttlSeconds` (60–86400). |
| `sync_preview_workspace` | Push `source: { kind: "files", files }` or `{ kind: "session_workspace", sessionId? }` to one leased service. Default `mode: "merge"`; also `"replace"`. Persists durable overlay to MinIO. |
| `run_preview_command` | Run a catalog-allowlisted command (`deps`, `migrate`, `test`, `seed-catalog`, etc.) inside an adopted preview service under the active lease. |
| `verify_preview_workspace` | Run catalog or explicit `checks` under `freezePolicy: "reversible-prepare"` (default) or `"commit-on-pass"` and persist a digest-bound receipt (`preview_verification_receipts`). |
| `deliver_preview_workspace` | Capture immutable tar-overlay-set and promote to GitHub (`new-branch`, `pull-request`, or `bound-branch`) branching from explicit `baseSha`. Requires matching passing receipt (`expectedAppliedDigest`). |
| `detach_preview_workspace` | Release the active write lease. Defaults to `restoreBaseline: false` (keeps receivers warm in `adopted-dirty`); set `restoreBaseline: true` to restore baked Deployments. |
| `restore_preview_baseline` | Explicitly tear down adopted receivers to `receiverMode: "baked"` and clear durable `preview_source_state` overlays. |

### Baseline Restore Rules (`#5797`)

- **Allowed:** unseeded previews, user-owned `branch/<name>` previews, and
  user-owned previews whose seed is in `state: "failed"` (tears down both
  `pr-adopt-<requestId>` and `host-dev-<requestId>`, records a `restored`
  tombstone when immutable `provenance.seed` exists, and clears durable overlays).
- **Refused (`409 preview_baseline_pr_seeded`):** active/seeded `pr/<n>` and
  reserved `pr-<N>` previews are PR-lifecycle-owned; use
  `reseed_preview_environment` instead.
- **Refused (`400 preview_baseline_partial_restore_unsupported`):** supplying a
  partial `services` subset is not supported; omit `services` or pass every
  deployed preview service.
- **Refused (`409 preview_write_lease_conflict`):** when another holder owns an
  active lease unless `forceReleaseActiveLease: true`.

## Local CLI (`pnpm preview:attach`) & Lease Tokens

Run from a local `workflow-builder` worktree (`scripts/preview-attach.ts`):

```bash
pnpm preview:attach <preview> [--services s1,s2] [--watch] \
  [--force-takeover --takeover-reason "..."] [--restore-on-exit]
```

- **Auth & URL:** `--url` (`WFB_HOST_URL` / `WORKFLOW_BUILDER_URL`, default
  `https://workflow-builder-dev.tail286401.ts.net`) and `--token`
  (`WFB_API_TOKEN` / `WORKFLOW_BUILDER_API_KEY`, platform-admin key).
- **Public HTTP surface:** `POST /api/preview-leases/attach` mints a short-lived
  lease-scoped HMAC token (`wfb_plse_v1.<payload>.<sig>`, max TTL **900s** / 15m,
  live-fenced against Postgres lease state, `leaseEpoch`, expiry, service list,
  and admin membership so detach/expiry/takeover revokes instantly). Subsequent
  calls use `/api/preview-leases/[leaseId]/{manifest,sync,run,renew,detach}`.
- **Watch loop:** **150ms** filesystem debounce; automatically renews the lease
  token every **10 minutes**; defaults to warm detach (`--restore-on-exit` is
  off by default).

## Unified Content-Addressed Delta Sync (`PreviewSourceSync`)

Shared across `attach_preview_workspace`, `pnpm preview:attach`, RefSeed, and
`DevelopmentRun`:

- Computes canonical receiver-relative `treeSha256` manifests over catalog
  `allowedRoots`, excluding generated verify/build artifacts (`__pycache__`,
  `.pytest_cache`, `.vitest`, `.svelte-kit`, `node_modules`, `*.pyc`,
  `*.tsbuildinfo`, `scripts/*.bundle.js`; `#5800`).
- Plans `noop`, `delta` (with `.dev-sync-delta-v1.json` deletion manifest, max
  3,000 delete paths), or `replace` fallback.
- Delta merges pass `expectedTreeSha256` CAS fencing; a `409 tree-digest-mismatch`
  automatically re-reads the fresh receiver manifest and retries **once**.
- Archive ceilings: **64 MiB compressed** / **256 MiB expanded** (`#5803`).
- Changing a dependency manifest (`.npmrc`, `package.json`, `pnpm-lock.yaml`,
  `pyproject.toml`, `requirements.txt`, `uv.lock`) triggers allowlisted `deps`
  reconciliation when supported by the service catalog.

## Durable Overlay Rehydration (`preview_source_state`)

- Every successful sync (`sourceKind: "lease_sync" | "ref_seed" | "development_run"`)
  persists a cumulative compressed tarball in MinIO at
  `v1/<previewName>/<environmentRequestId>/<service>/<sha256Hex>.tar.gz` (up to
  64 MiB compressed / 256 MiB expanded, SHA-256 verified) and records its digest
  and generation in `preview_source_state` (`#5789`, `#5791`).
- Across sleep/wake and receiver pod restarts, receivers fetch and rehydrate the
  durable overlay at boot via broker
  `GET /api/internal/preview-control/source-overlay` (reported as
  `rehydrationState` on `/healthz`).
- Permanent failures (`overlay-integrity-mismatch`, `overlay-missing`,
  `receiver-frozen`, `receiver-prepared`) fail closed; transient transport or
  startup failures retry cleanly on hot-wake. `restore_preview_baseline` clears
  durable overlays for the generation.

## Reversible-Prepare Verification & Digest-Bound Delivery

- **`verify_preview_workspace` (`PreviewVerificationSuite`):**
  - Default `freezePolicy: "reversible-prepare"` runs `prepare` lock -> captures
    pre-check canonical `appliedDigest` -> immediately `abort`s the lock so
    receivers stay writable -> runs catalog/explicit checks -> compares
    post-check manifest digest. Any mid-verify edit yields `status: "blocked"`
    with `blockedReason: "source-mutated-during-verify"`.
  - If a target service has no default verification checks configured,
    `preview_verify_no_checks_configured` returns `allowedCommands` per service
    so callers know which explicit `checks` are valid (`#5797`).
- **`deliver_preview_workspace` (`PreviewDelivery`):**
  - Requires a passing `preview_verification_receipts` row matching the exact
    `expectedAppliedDigest` (`409 preview_delivery_verification_required`
    otherwise) and re-verifies live receiver `treeSha256` under a prepare lock
    (`409 preview_delivery_source_drifted` on TOCTOU drift).
  - Targets: `new-branch`, `pull-request` (accepts optional `pullRequestNumber`
    and `expectedHeadSha`), or `bound-branch` (requires `branchName`;
    `pullRequestNumber` is valid only on `pull-request`; protected `main`/`master`
    direct push is rejected).
  - Branches from explicit `baseSha` (lease `baseSha` -> verified `seeded` head
    SHA -> baked `environmentSourceRevision`; failed seeds never poison `baseSha`).
  - `freezeOnDeliver` defaults to `"abort"` (receivers remain writable after
    capture); pass `"commit"` only for terminal immutable freeze.

## Multi-Protocol Brokered LLM Egress & Preview Workspace Cutover

- **Brokered egress (`PreviewBrokerEgress`, `#5781`–`#5806`):**
  - Cluster-internal endpoint:
    `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
    backed by `preview-control-broker` allowlisted routes in `src/hooks.server.ts`:
    - `POST /api/internal/preview-runtime/v1/chat/completions` (`openai_chat`)
    - `POST /api/internal/preview-runtime/v1/messages` (`anthropic_messages`)
    - `POST /api/internal/preview-runtime/v1/responses` (`openai_responses`)
    - `POST /api/internal/preview-runtime/v1beta/models/<model>:(generateContent|streamGenerateContent)` (`google_gemini`, in `PREVIEW_CONTROL_BROKER_DYNAMIC_ROUTES`)
  - Enforces 5-part tuple auth, active generation check, per-protocol model
    allowlists, atomic `preview_runtime_budgets` token reservation, inline-only
    content blocks (no external URLs, `file_id`, `fileUri`, `cachedContent`, or
    `previous_response_id`), and fail-closed rejection of provider-executed
    server tools (`web_search`, `mcp_servers`, `googleSearch`, `code_execution`,
    etc.).
- **Zero-credential `authMode: "preview_broker"` (`#5781`, `#5792`, `#5795`):**
  - Inside previews (`PREVIEW_RUNTIME_EGRESS_URL` set in preview scope), headless
    durable executors (`claude-executor-py`, `codex-executor-py`,
    `google-executor-py`) automatically default omitted or `"user_subscription"`
    `authMode` to `"preview_broker"`.
  - Synthesizes inert key `preview-broker-inert` + egress base URL, strips OAuth
    and real provider API keys, and fails closed (`403`) outside preview scope.
  - `google-executor-py` runs a pure-Python native Gemini `/v1beta/models/*`
    runner (`preview_broker_runner.py`) under Restricted PSS without spawning the
    `agy` binary (`#5795`).
  - `dapr-mastra`, `dapr-agent-py` and `cua-agent-py` also
    route zero-credential over multi-protocol `preview-runtime-egress:7000`
    (`#5793`, `#5794`, `#5795`).
- **Brain-only sessions in previews (post-Substrate cutover `#6218`):**
  - `dapr-mastra-local`, `dapr-agent-py-local`, and the `sandbox-executor`
    backend are **RETIRED** (`PREVIEW_EXECUTOR_RUNTIME_MAP` is empty).
  - When `PREVIEW_HOST_RUNTIMES_DISABLED=true`, brain-only `dapr-mastra` and
    `dapr-agent-py` sessions (`builtinTools: []`, no repo/sandbox/skill/attachment/
    checkpoint workspace) stay zero-pod/zero-actor on their harnesses. On physical
    dev, workspace-bearing sessions use Agent Substrate gVisor actor hands
    (`agent-substrate`), distinct from preview vCluster MinIO overlays.
- **Observability (`#5798`):** structured OTEL spans and low-cardinality metrics
  cover preview write-lease, sync, verify, deliver, overlay rehydration, and
  multi-protocol broker egress lifecycles with credential redaction.
