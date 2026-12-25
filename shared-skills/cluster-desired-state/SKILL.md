---
name: cluster-desired-state
description: "Audit, repair and verify the PittampalliOrg hub and dev clusters in place. Use for fleet desired state, agent enrollment, GitOps ownership, Tailscale secret transport and recovery checks. Use talos-clusters for node health, kubernetes-capacity for workload admission and gitops for delivery."
---

# Cluster Desired State

Use this skill for the ordered path from infrastructure to a healthy fleet. Do
not treat this skill as a snapshot of live versions or resource counts. `hub`
and `dev` are the complete active fleet (the `ryzen` spoke was decommissioned
2026-11-26 and its overlays and bootstrap scripts were removed).

## Authority

Work from fresh repository state:

```bash
STACKS_ROOT=/home/vpittamp/repos/PittampalliOrg/stacks/main
git -C "$STACKS_ROOT" fetch origin
git -C "$STACKS_ROOT" status --short --branch
```

If the checkout is dirty or on unrelated work, create a worktree from
`origin/main`. Never reset or overwrite another user's changes.

Read the protected pricing rule in `stacks/AGENTS.md` first. Preserve
Hetzner identities, types, locations and prices. Verify that an intervention
is in place and pricing-neutral. Stop if that cannot be established.
For desired configuration, compare sources in this order.

1. Provisioning, enrollment, render, and verification scripts.
2. Current manifests and executable tests on `origin/main`.
3. Focused repository docs.
4. This skill.

Historical Crossplane, local-Gitea, Azure-root-secret, and direct hub-to-spoke
ArgoCD procedures are not operating instructions. Confirm every named flag and
resource against current source before using it.

## Fleet Model

| Cluster | Role                                                      | Reconciliation authority                                     | Delivery branch                        |
| ------- | --------------------------------------------------------- | ------------------------------------------------------------ | -------------------------------------- |
| `hub`   | Management plane, principal, build and promotion services | Hub ArgoCD                                                   | Hydrated `env/hub`                     |
| `dev`   | Sole active shared workload spoke                         | Managed argocd-agent; applications are authored from the hub | Hydrated and promoted `env/spokes-dev` |

The hub secret root is 1Password-backed. Spokes consume hub-mirrored secrets
through the Tailscale transport contract. Verify the current ExternalSecret and
ClusterSecretStore manifests instead of reintroducing an older Azure Workload
Identity path on a spoke.

## Choose The Entrypoint

| Operation                            | Canonical entrypoint                                                             |
| ------------------------------------ | -------------------------------------------------------------------------------- |
| Verify the hub | `deployment/scripts/hub-verify-gate.sh` |
| Verify dev | The dev manifests and the convergence checks below |
| Enroll or repair dev agent mapping   | `deployment/scripts/argocd-agent/enroll-dev-agent.sh`                            |
| In-place Talos upgrade | Use `talos-clusters` |
| Shared quota or dynamic concurrency  | Use the `kubernetes-capacity` skill                                              |
| Application drift or image delivery  | Use the `gitops` skill                                                           |

Use historical provisioning scripts as references only. They are not
authorization to run them, including during recovery or a capacity shortage.

## In-place recovery

1. Confirm the cluster, source revision, active workloads and fault.
   Distinguish application delivery, capacity and machine health.
2. Verify backups and identify active evaluation campaigns, workflows,
   previews and builds through their owners. Protect saved evaluation
   suites, instances, build history and artifacts. Do not infer consent to
   cancel work from an application cutover.
3. Check access and controller ownership without printing secrets. Inspect
   the rendered overlay, agent enrollment, secret mirrors and verification
   gate at the same revision.
4. Reconcile through the owning GitOps path on existing machines. For
   capacity, use `kubernetes-capacity`. Stop if the next operation could
   change provider pricing. Verify every layer below.

## Convergence Gate

Collect evidence for each layer before reporting recovery.

- Nodes, CNI, DNS, storage, and required capacity labels are healthy.
- The argocd-agent principal and target agent agree on identity and mode.
- The hub cluster mapping is an agent mapping where expected, not a stale
  bearer-token cluster credential.
- External Secrets and the spoke transport store are Ready without exposing
  secret values.
- Root and child Applications use the expected source branch and are
  `Synced`/`Healthy` or have an explicitly understood exception.
- Tailscale API, service, and user-facing routes resolve through the intended
  device or service-host ownership model.
- Workflow Builder and one representative durable workflow path are healthy
  when that workload belongs on the target.
- On `dev`, **Agent Substrate `v1.1.0`** (`dev-agent-substrate-crds`,
  `dev-agent-substrate-podcert`, `dev-agent-substrate`) is healthy across
  `ate-system` (`WorkerPool/gvisor-dev` warm workers per `spec.replicas` in
  `stacks` — `10/10` on `dev` — `SandboxConfig/gvisor-default` `v9`,
  `atenet-router`, `atenet-egress`, `atelet`) and
  `podcertificate-controller-system` (Talos feature gates `ClusterTrustBundle`,
  `ClusterTrustBundleProjection`, `PodCertificateRequest` and
  `siderolabs/gvisor` baked via `provision-spoke.sh`; one-time secrets/DB/MinIO
  bootstrap + post-sync `workflow-builder` atespace bootstrap via
  `agent-substrate`). The legacy `openshell` namespace is **RETIRED** and must
  not be recreated.
- Control-plane component versions (Dapr in particular) are pinned per target
  and per profile — the shared base and the preview vCluster provisioner each
  carry their own. Verify the rebuilt target's own pin; do not assert or expect
  fleet parity.
- Temporary admin kubeconfigs, bootstrap Jobs, active leases, and failed
  operations are cleaned up.

## Safety Rules

- Never resize, reprovision, rebuild, reset, replace or delete Hetzner
  servers. Do not attach installation media or run recreation scripts.
  Application and data cleanup permissions do not change this limit.
- Never infer a spoke's authority from a legacy Secret name. Inspect its current
  argocd-agent mode and local Applications.
- Never delete a Tailscale device or service reservation until the current
  owner, hostname, and replacement are proven.
- Keep generated overlays generated. Run their owning renderer and validation
  script; do not hand-edit generated output.
- Keep admin kubeconfigs mode `0600`, outside git, and remove temporary copies
  after recovery.

## Source Map

Start with these current sources in `PittampalliOrg/stacks`:

- `AGENTS.md`
- `deployment/scripts/hub-verify-gate.sh`
- `deployment/scripts/argocd-agent/`
- `deployment/scripts/lib/spoke-transport-bootstrap.sh`
- `packages/overlays/{hub,dev}/`
- `packages/components/hub-management/`
- `packages/components/spoke-tailscale-secrets/CONTRACT.md`
- `packages/components/addons/agent-substrate-dev/CONTRACT.md`
- `packages/components/hub-onepassword/README.md`

Use `docs/gitops-architecture-overview.md` and `docs/cluster-operations.md` as
orientation only where they agree with the executable sources above.
