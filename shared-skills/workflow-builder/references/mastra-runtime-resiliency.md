# Mastra Runtime Resiliency and Telemetry

Reference contract for the `dapr-mastra` / `dapr-mastra-local` harness runtime
(`dapr-mastra-harness`, `85s` graceful drain; see also
`docs/provider-retry-capacity.md`).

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
