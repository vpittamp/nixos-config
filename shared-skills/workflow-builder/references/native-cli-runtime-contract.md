# Durable Executor & Retired CLI Runtime Contract

> **Retirement notice (`#6223`/`#6232`/`#6235`):** `services/cli-agent-py` and
> all `interactive-cli` runtimes (`claude-code-cli`, `codex-cli`, `agy-cli`,
> plus earlier `kimi-code-cli` and `claude-code-cli-glm`) are **RETIRED** and
> tombstoned in `services/shared/runtime-registry.json`. Do not schedule,
> restore, or reference them for new work; use the conformance-verified CNCF
> Apache-2.0 Dapr durable executors below instead.

## Active Durable Executors

- `claude-executor-py` (replaces `claude-code-cli`): runs on standing Tier A
  `claude-executor-harness` (`2/2` HA + PDB on dev) for shell-free turns or
  with a gVisor Agent Substrate Actor Hand (`shared-harness-substrate`, e.g.,
  Opus 5.5 reviews), Tier B `team`/`execution` pods, or dedicated per-session
  `claude-executor-py-sandbox` pods.
- `codex-executor-py` (replaces `codex-cli`; default builder for SDLC
  DevelopmentRuns post-M12 `#5630`): Tier A `codex-executor-harness`, Tier B
  `team`/`execution`, a shared harness with a workspace actor, or a dedicated
  `codex-executor-py-sandbox`.
- `google-executor-py` (replaces `agy-cli`): native Antigravity/Gemini ACP on
  physical dev, or pure-Python native Gemini `/v1beta/models/*` runner under
  Restricted PSS inside previews (`#5795`).

## Invariants

- **Auth & `preview_broker` egress (`#5781`/`#5792`/`#5795`):** on physical dev,
  durable `*-executor-py` runtimes default to `authMode: "user_subscription"`
  via `cliAuth` (stripping provider API keys; Tier A harnesses fetch ephemeral
  auth via `/api/internal/sessions/{id}/executor-auth`). Only a dedicated
  executor can opt into `authMode: "api_key"`. Inside a PreviewEnvironment (`PREVIEW_RUNTIME_EGRESS_URL`),
  omitted or `"user_subscription"` authMode automatically defaults to
  **`authMode: "preview_broker"`**: OAuth and real provider keys are stripped,
  inert `preview-broker-inert` credentials point at
  `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
  (fail-closed `403` outside preview scope), and `google-executor-py` runs its
  pure-Python native Gemini runner without spawning `agy`.
- **Public `app-live` and `system-live` DevelopmentRun builder profiles:**
  `codex-executor-py` (default), `claude-executor-py`, `google-executor-py`,
  `dapr-mastra`, and `dapr-agent-py`. Fixture-local `*-host` values are internal
  adapter mappings and must not be caller input. `adk-agent-py`,
  `kimi-code-cli`, `claude-code-cli-glm`, `claude-code-cli`, `codex-cli`,
  `agy-cli`, `dapr-agent-py-local`, and `dapr-mastra-local` are retired.
- **DevelopmentRun sync & watch:** confirm the session's workspace before
  editing. Executor builders use dedicated pods by default. The optional
  `google-executor-py-substrate-development-v1` platform builder requires
  the Google profile and an isolated actor. Check that the session owns the
  actor. Use `DevelopmentReadySync`, `DevelopmentAwaitSync`,
  `DevelopmentFollowOutput` and `DevelopmentCompleteSource` through the harness.
  A missing or mismatched actor blocks delivery. Dedicated pods supervise `wfb-development watch` (`#5598`; skipped on Tier A harnesses
  or when `CLI_DEV_WATCH=0`), edit the seeded host checkout, and run
  `wfb-development await-sync --wait --repo <edited-checkout>` requiring
  `applied` before inspection across the primary checkout and every imported
  repository. For direct interactive/CLI hot-reload without a `DevelopmentRun`,
  use `PreviewWriteLease`-fenced `attach_preview_workspace` or
  `pnpm preview:attach <preview> [--watch]` (see `preview-environments`).
- **Transcript & boundary invariants:** inspect through Playwright MCP; never
  copy OAuth Secrets into preview vClusters; persist native transcripts with
  prompt, response, and tool content intact (mask credentials only, never
  blanket-redact); never introduce a second lifecycle, scheduling, or
  durable-state authority beside Dapr, Kueue, the BFF, and Agent Substrate.
