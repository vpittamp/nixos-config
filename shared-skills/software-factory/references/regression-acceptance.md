# Regression acceptance: operator rules on dev

Use `get_factory_regression_authority(cardId)` then `accept_factory_regression` with the
snapshot's exact `revision`, `sourceRequestSha256`, `rootOriginInventorySha256`,
`verificationSpecSha256`, and one stable `idempotencyKey`. On a lost reply, read back the
authority before resending; never resend a changed request under the same key.

## Authoring helpers

- Workflow Builder: use `scripts/factory/write-regression-manifest.ts` (`--baseline`,
  `--prune-branch`, with the `D820` waiver guard enforced, `#5376`) rather than hand-crafting
  declarations.
- `stacks`: use the parity helper `scripts/gitops/write_regression_manifest.py`
  (`stacks#17921`).

## Which card, which head

- Direct PR (review card, `authoritySource.kind = direct-pull-request`): `expectedHeadSha` is the
  PR head. The baseline is the snapshot's `baselineSha`, not the decision author's main.
  Under `D1029` (`#5378`), a contained direct-PR merge-base is preserved rather than drifted
  when `main` moves outside the candidate scope.
- Approved plan (work card, `kind = approved-plan`): `expectedHeadSha` must be `null`
  (`regression-plan-owner-mismatch` otherwise). The decision must equal the plan's proposal
  byte-for-byte. The one admitted difference (D339) is a person qualifying the plan's bare
  selectors with its single control path. Anything else, including re-rooting control paths,
  dropping an obligation, or `not-required`, is refused `regression-approved-criteria-differ-from-plan`.
  Plan admission also refuses `regression-cause-selects-unchanged-baseline-test` when a cause
  case targets a test file that is unchanged from baseline (`#5404`). A wrong or uncollectable
  plan contract is fixed only by re-planning (`start_factory_phase planning`), which rebuilds.
- A review card whose contract lives on its work card answers
  `regression-contract-on-linked-work-card`; accept on the work card.

## Shape rules (each was a real refusal)

- At most 32 cases + preservationCases, summed over all obligations. `caseId` ≤32 chars.
- D298: for vitest, every `controlPath` must be selected by a cause case and by a preservation case
  **when the obligation has a preservation role** (an empty `preservationCases` array is allowed).
  Pytest may include unselected support controls such as `conftest.py`; unittest uses native test IDs
  rather than path prefixes. Do not apply vitest's per-control selection rule to those recipes.
- Committed manifest v2 schema (`FactoryRegressionCommittedManifest`): inside `decision.obligations[i]`,
  valid keys are `id`, `criterionId`, `target` (never `"claim"`, which fails
  `regression-committed-manifest-invalid: Unrecognized key: "claim"`). In `stacks`, prefer
  `python3 scripts/gitops/write_regression_manifest.py` so SHA-256 filenames and bounds match.
- A `not-required` `reason` is ≤400 characters and must be substantive (contentless waivers fail D820).
- Control paths are REPO-ROOT relative for EVERY recipe. `pytest-9.1.1-sandbox-execution-api/v1`
  also takes repo-root controls (`services/sandbox-execution-api/...`); it only adds that
  service's import root. Since D397 (#4142), acceptance refuses a control that is neither a
  planned changePath nor present at the baseline.
- `vitest-4.1.2-structured/v1` runs with `config:false` on the ROOT node graph. A test that
  imports a package installed only in a service's `package.json` cannot be collected. Use a
  root-collectable control, or cite the CI job that runs it.
- `pytest-9.0.3-structured/v1` has no service import root. Orchestrator tests work because
  `services/workflow-orchestrator/tests/conftest.py` inserts its own paths; `dapr-agent-py`
  `from src...` tests do not collect.
- `regression-invocation-custody-unknown` / `regression-prior-invocation-custody-unknown`: an
  ambiguous RegressionProof effect. `repair_factory_item reconcile` does NOT cover regression
  custody (it handles publication and delivery projections).
  - Since D609 (wfb #4333), a NEW head lets `factory-policy:regressionSourceAdvanceSupersession` supersede the
    old invocation automatically, given positive closure evidence.
  - Otherwise the supported path is the native-ack import (`wfb-factory operator
    import-regression-native-read`), then an internal `reconcile-regression-invocation` disposition by a
    different principal, then `admit_factory_regression_profile_recovery`.
  - Capture the node's CRI shutdown acks before log rotation, roughly within an hour.
- A card stalled on review: read its OWNER REASON (`factory_card_timeline`), never GitHub's
  `pr-reviewer/binding` text (`awaiting-regression-acceptance` looks like "awaiting reviewer").
- `regression-committed-baseline-overlaps-candidate`: main moved over the declaration's baseline.
  - Since D613 (wfb #4344), it re-baselines automatically when no control or selector file moved.
  - Otherwise merge main and regenerate the declaration right before marking ready.
- Risk tiers (D625, wfb #4355): required for factory-built work items and behavior/service/
  container-build/`CLAUDE.md`/`AGENTS.md` paths; advisory (delegated `not-required`) for docs,
  tests, and CI workflows.
- Prove red-before with the REAL runner `services/shared/factory-regression-vitest-runner.mjs`, not a
  plain `vitest run`. Where the pinned toolchain is absent, point it at the worktree's vitest.
- Budgets: default ceilings are `sourceAdvances: 6` / `environmentRetries: 2` (D643/D659). Raise
  via `budgetCeilings` only when spent ≥ ceiling (`regression-approval-budget-below-spent`).
  When rework exhausts source advances (`regression-source-budget-exhausted`, `#5367`),
  operators may admit a fresh planning pass via `start_factory_phase(planning)` on the
  failed delivered work card (`#5405`).
- Settled pre-run failed attempts remain quiescent: `readFactoryPreRunCustody` treats
  `closed-unstarted` attempts as settled (`#5418`, `#5427`) rather than re-dispatching
  or stranding custody.
- Regression assessment skips unreferenced optional original archives (`#5390`).

## R1 CI-gated regression proof and Two-Key Procedure

- `.github/workflows/factory-regression-proof.yml` (`pull_request_target` + `merge_group` checking
  out `github.workflow_sha` on `arc-wfb-pr` runners) runs `node scripts/factory-regression-ci.mjs --enforce`
  and is a required check (`factory-regression-proof`, App `15368`) on `workflow-builder` `main`
  (ruleset `21820326`).
- Factory builds automatically materialize the approved plan's `FactoryRegressionDecision` at
  `.factory/regressions/<64-hex-sha256>.json`. Direct PRs commit that file via
  `node scripts/compute-regression-manifest-path.mjs <file>` (exact JSON bytes, no trailing newline)
  for `factory-policy:regressionCommitted` auto-acceptance.
- **Two-Key Procedure (`D-L181`):** any PR modifying `FACTORY_REGRESSION_CI_PROTECTED_FILES`
  (`scripts/factory-regression-ci.mjs`, `.github/workflows/factory-regression-proof.yml`,
  `services/shared/factory-regression-{vitest-runner.mjs,pytest-runner.py}`,
  `src/lib/domain/factory-regression-ci.ts`,
  `src/lib/server/application/adapters/github-factory-regression-ci-proof.ts`) cannot self-certify
  via CI and requires explicit operator `accept_factory_regression` plus isolated host
  `RegressionProof` execution (OpenShell is retired; host hands run on Agent Substrate `v1.1.0`).
- **Baseline-safe authoring (`D668`/`D679a`):** cause cases on baseline must fail by `AssertionError`,
  never module-load or `TypeError`. Never top-level statically import a newly created module or
  export in a cause-only test file; use dynamic `await import(...).catch(() => ({}))` inside the test.

## Proving a decision before accepting

Run the real runners (`services/shared/factory-regression-{vitest,pytest}-runner.*`) on a
baseline tree (baseline + control files from head) and the head tree, with the lock-pinned
toolchain (root `pnpm-lock.yaml`,
`services/shared/factory-regression-pytest-requirements.lock`) under `env -i ... -I -B`.
Cause cases must fail by assertion on baseline and pass on head. Preservation cases must
pass on both.

> **Protected regression-profile lockfile warning:**
> `services/shared/factory-regression-pytest-requirements.lock` is a protected
> regression-profile lockfile. **Never** add CI-only packages (such as `pytest-xdist`)
> to it or to `services/dapr-agent-py/uv.lock` — CI installs `scripts/ci/xdist-requirements.txt`
> separately (`#5437`).
