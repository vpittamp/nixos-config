# Failure signals and rollout diagnosis


- `hub/build-<image>` and `hub/build-dev-images` are posted from the push
  lanes' `finally` on the merged commit. Failure there means the build broke on
  `main` — the run is kept 7 days.
- The BFF raises `build_failed` and `pin_drift` notifications from
  `tekton.pipelinerun` activity events (`src/lib/server/application/adapters/environment-image-builds.ts`,
  `gitops-activity-events.ts`).
- ArgoCD notifications: the **hub** `argocd-notifications-controller`
  (`packages/components/hub-management/manifests/argocd-notifications/`) posts
  through the in-cluster `gitops-event-relay` webhook service to the dev BFF
  (`POST /api/internal/gitops/events/ingest`). Rows land as activityType
  `argocd.application`; the bell
  renders them as `argocd_health` / `argocd_sync`. Subscription scope is the
  label **`notifications.stacks.io/spoke=dev`** on the hub-side `dev-*` child
  Applications and the two dev roots — those are the truthful objects, because
  the agent pushes spoke health into them and child health does not propagate to
  a root. Triggers: `on-health-degraded`, `on-sync-failed`,
  `on-sync-status-unknown`, `on-out-of-sync`, `on-deployed`.

The pipeline carrying those signals — `gitops_activity_events` ingest, the five
notification kinds, ArgoCD subscription-by-label and delivery, retention and the
conditional ArgoCD purge, Drasi continuous queries and the CDC replication-slot
failure mode, and the `/admin/gitops` and `/admin/drasi` surfaces — belongs to
**`platform-monitoring`**. Go there when a signal never arrived at all; what
follows is the delivery view.

**"My change is not on dev" — diagnose in this order:**

1. **Merged?** `git log origin/main` in the app repo, and confirm the queue
   actually merged rather than dropping the entry.
2. **Built?** `hub/image-build` on the merge SHA, then the PipelineRun. No run at
   all points at webhook loss (below), not at a build failure.
3. **Failed?** `hub/build-<image>` / `hub/build-dev-images` on the commit.
4. **Verified & pinned?** Push-lane runs end at Chains-signed GHCR images (a
   merge-queue run builds the image but never triggers a release). Confirm
   `hub/release-verifier` (ns `release-verifier`) verified the image with
   Conforma, wrote its VSA, and opened/updated `automation/artifact-release` on
   `stacks`; `hub/release-review` posted `release-verify` (App `5958359`);
   `artifact-authority-source-review` posted `pr-reviewer/verified`; and
   `merge-artifact-publication.yml` merged the PR once `Stacks CI Required` and
   `PR Reviewer Binding` passed.
5. **Promoted?** Hydrator status, Promoter CRs/PRs,
   `webrequestcommitstatus/workflow-builder-workloads-health`, current
   `env/spokes-dev`.
6. **Synced & admitted?** Target Application source/revision/health,
   `.status.operationState.message` (a failing sync hook parks the entire app
   sync while it reads `OutOfSync` + `Healthy`), and dev Kyverno admission
   (`ImageValidatingPolicy/hub-release-enforce` and `hub-release-vsa` deny
   unsigned or VSA-missing pods at admission).
7. **Pinned pointer?** If the change is under the preview platform, see
   *dev-preview-platform Pointer* — that app is pinned to an exact SHA and will
   report `Synced`/`Healthy` on old content.
8. **Live?** Deployment image and env, pod readiness, `daprd` state, then the
   authenticated user path.

## Active Child-Workload Promotion Gate (WebRequestCommitStatus)

`WebRequestCommitStatus/workflow-builder-workloads-health` (`workloads-health`,
`stacks#17983`) actively gates GitOps Promoter environment promotion against
live child-workload health:

- **Authority and transport:** polls the 2-replica HA
  `gitops-deployment-inventory` service (protected by a PDB) over cert-manager
  mTLS.
- **Fail-closed CEL contract:** reports `pending` whenever bindings are
  incomplete, a new `hydratedSha` has not yet converged, the HTTP status is
  non-200, or `observedAt` is stale.
- **Outage expiry (`120s`):** the WRCS CEL carries forward a prior ready state
  for at most **120 seconds** across an inventory outage, after which it fails
  closed to `pending` so stale inventory never green-lights a promotion.
- **Promoter v0.42.1 HTTP transport error nuance:** on a connection/TLS/timeout
  transport error (no HTTP response), Promoter v0.42.1 sets `Ready=False` /
  `WebRequestFailed` on the `WebRequestCommitStatus` CR rather than evaluating
  the CEL expression to a `pending` commit status. Inspect the CR conditions
  when a promotion stalls without an updated `workloads-health` status.
- **Dynamic PR labels:** Promoter also maintains best-effort PR labels
  (`gitops-promoter`, `env:<branch>`, `gate:ready|pending`). These labels are
  informational only and never override the commit status or CR conditions.
