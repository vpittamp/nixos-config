# Mastra Runtime Resiliency and Telemetry

Reference contract for the `dapr-mastra` harness runtime
(`dapr-mastra-harness`, `85s` graceful drain, `workspaceBackend: "agent-substrate"`;
`dapr-mastra-local` is retired `#6208`/`#6218`; see also `docs/provider-retry-capacity.md`
and the `agent-substrate` skill).

## Model Servability

`services/shared/runtime-registry.json` declares per-runtime model admission in
`capabilities.modelServability` (`served` vs `refused`). Newly served
`dapr-mastra` models include `zai/glm-5.4`, `openai/gpt-6.2-sol`,
`googleai/gemini-4-neon`, and `anthropic/claude-haiku-5-5`. Verify the current
registry and effective agent config before assuming a model is admitted on a
given runtime.

## Per-Replica Provider Concurrency Limiting

`ProviderConcurrencyLimiter` (`#5417`, `#5426`) caps concurrent in-flight LLM
calls per harness replica to avoid saturating rate-limited providers:

- Default per-replica limits: **`zai=2`**, **`googleai=3`**.
- Queued turns wait inside the harness process rather than burning provider
  retries.
- Observability: OTEL attributes under `llm.concurrency.*` record permit
  acquisition, wait duration, and active occupancy so queuing delay is
  distinguishable from provider latency or a wedged workflow.

## Durable 429 / 529 Retry Backoff

Transient provider capacity refusals (HTTP `429` and `529`) use a durable
8-attempt retry schedule backed by Dapr workflow timers (`#5403`, `#5411`):

- Backoff intervals between attempts: **`[15, 30, 60, 90, 120, 120, 120]`**
  seconds (**`555s`** total backoff budget across 8 attempts).
- Because backoff uses durable workflow timers, replica rolls or pod evictions
  during retry wait do not drop the attempt or duplicate the prior `call_llm`.
- Non-retryable model authentication, schema, or prompt-window errors fail with
  their own classification rather than consuming the retry schedule.

## Telemetry and Event Hygiene

- **Canonical usage events (`#5438`):** `agent.llm_usage` always emits
  canonical `provider`, `modelSpec`, and `providerModel` fields so goal
  budgets, cost attribution, and campaign analytics stay aligned across
  providers and fallback chains.
- **Transient delta span suppression (`#5391`):** transient
  `agent.message_delta` streaming notifications intentionally omit
  `traceparent` and per-delta OTEL spans so long streaming turns do not flood
  trace storage or distort execution graphs.
- **Structured logs:** `dapr-mastra-harness` ships structured runtime logs over
  OTLP `/v1/logs`, queryable via `trace_get_logs`, `trace_get_evidence`, and
  bounded trace inspection tools.

## Workspace Payload Guards

- **16 MiB bulk payload refusal (`#5385`):** workspace bulk transfers that
  exceed the 16 MiB Dapr payload ceiling fail cleanly and report the exact
  offending file path and size in MiB so callers and builders can exclude
  oversized artifacts instead of guessing from a generic transport error.

## Multi-Protocol Preview Egress (`#5794`)

- When `PREVIEW_RUNTIME_EGRESS_URL` (or `MASTRA_PREVIEW_LLM_GATEWAY=true`) is
  active, `services/dapr-mastra/src/domain/preview-egress.ts` routes all five
  brokered providers (`anthropic`, `openai`, `googleai`, `kimi`, `zai`) natively
  through `http://preview-runtime-egress.workflow-builder.svc.cluster.local:7000`
  (`<egressBase>/v1` for Anthropic, OpenAI, Kimi, and ZAI; `<egressBase>/v1beta`
  for Google Gemini) with inert `preview-broker-inert` credentials when no local
  provider key is present — real provider keys never enter previews.
- Fails closed with `TerminalModelFailure` on unbrokered providers
  (`preview-egress-provider-unbrokered`) or invalid/non-root egress base URLs.
- Hot-reload drain hardening (`#5784`/`#5770`) prevents drain deadlocks during
  preview source sync and verifies applied generations cleanly on stop/dispatch.

## Preview Workspace Routing (`#5794`, post-Substrate cutover `#6218`)

- `dapr-mastra-local`, `dapr-agent-py-local`, and the `sandbox-executor` backend
  are **RETIRED** (`PREVIEW_EXECUTOR_RUNTIME_MAP` is empty in
  `src/lib/domain/preview-workspace-runtime.ts`).
- On `dev`, `dapr-mastra` executes tools inside per-session gVisor Agent
  Substrate actor microVMs (`ate-system`, `agent-substrate`) over SPIFFE mTLS
  via `atenet-router:443`.
- Inside previews (`PREVIEW_HOST_RUNTIMES_DISABLED=true`), brain-only
  `dapr-mastra` sessions (`builtinTools: []` with no repositories, development
  workspace, factory repo context, sandbox/workspaceRef, enabled skills, context
  attachments, or checkpoint restore) remain zero-pod / zero-actor directly on
  `dapr-mastra-harness`.
