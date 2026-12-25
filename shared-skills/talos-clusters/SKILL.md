---
name: talos-clusters
description: "Operate PittampalliOrg Talos nodes in place. Use for machine configuration, Kubernetes or Talos upgrades, HCloud issues, evaluation capacity validation and node health. Keep all existing Hetzner server identities and prices. Use cluster-desired-state for fleet health and gitops for application reconciliation."
---

# Talos Clusters

Preserve existing Hetzner server identities, types, locations and preferred
pricing. Verify that an intervention is in place and pricing-neutral before
proceeding. Stop if you cannot establish both. Read the current `stacks`
`AGENTS.md` and `docs/cluster-operations.md` first.

## Source First

Use current source from both repositories:

```bash
STACKS_ROOT=/home/vpittamp/repos/PittampalliOrg/stacks/main
TALOS_ROOT=/home/vpittamp/repos/PittampalliOrg/talos-cluster/main
git -C "$STACKS_ROOT" status --short --branch
git -C "$TALOS_ROOT" status --short --branch
```

Create clean worktrees from `origin/main` for edits. Read the current script,
patches, Talos version pins, and `--help` before running a remembered command.
Crossplane claims and compositions are retired and are not a control surface.

## Decide The Operation

| Request                            | Owning path                                                                                              |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------- |
| Review hub or dev recovery | Use `cluster-desired-state` and verify the existing machines |
| Need more workers for evaluations or builds | Measure admission and workload capacity with `kubernetes-capacity` on the existing fleet |
| Upgrade Kubernetes only            | Use a Talos-supported in-place Kubernetes upgrade after health and etcd backup checks                     |
| Upgrade Talos                      | Use an in-place Talos image upgrade; verify compatibility before Kubernetes changes                       |
| Add a system extension (gVisor)    | In-place `talosctl upgrade` to an Image Factory schematic; see "In-place system extension upgrade"        |
| Validate evaluation capacity | Use `evaluations` for campaign shape and `kubernetes-capacity` for Kueue, observer freshness, PSI and physical headroom |

## Change Workflow

1. **Inspect health before mutation.** Capture nodes, Talos health, etcd health,
   pod placement, storage, Kueue queues, and active workloads.
2. **Classify the change.** Separate Talos and Kubernetes upgrades from
   workload tuning. Document an in-place rollback point.
3. **Back up state.** Take an etcd snapshot for control-plane work. Verify
   product backups can be read without initiating a recreate.
4. **Edit desired inputs.** Change scripts, patches, or checked-in config in a
   clean worktree. Keep credentials and generated machine secrets out of git.
5. **Validate configuration.** Run the repository's render/config validation
   and review the resulting machine and Kubernetes version changes.
6. **Apply in bounded order.** Preserve quorum, wait for each node to recover,
   and stop if health regresses.
7. **Hand back to GitOps.** Once nodes and core services are healthy, use
   `cluster-desired-state` or `gitops` to verify agent and workload convergence.

### In-place Hetzner upgrade contract

Talos and Kubernetes upgrades on existing hub/dev Hetzner servers must preserve
the HCloud server objects and IDs. Use Talos-supported rolling upgrade APIs and
wait for each node to recover. Never call the provision, recreate, resize,
replace, or delete paths as an upgrade fallback: doing so can reprice servers
that currently have preferred pricing. If in-place upgrade cannot proceed,
stop and report the blocker rather than reprovisioning.

After each bounded upgrade, verify Kueue controllers/webhooks, capacity-observer
freshness, eligible-node PSI coverage, queue admission, and one representative
workload in addition to ordinary node/CNI/storage health.

### In-place system extension upgrade (gVisor)

Dev workers run the `siderolabs/gvisor` Talos extension from Image Factory
schematic `d9ff89777e246792e7642abd3220a616afb4e49822382e4213a2e528ab826fe5`.
It was installed by an in-place `talosctl upgrade` to that schematic's installer
image, one worker at a time — no Hetzner reprovision, resize, or replace, which
would reprice the servers. The desired state is codified in stacks
`deployment/scripts/talos-hetzner/provision-spoke.sh` (`WORKER_EXT_SCHEMATIC`,
`WORKER_GVISOR_EXT`) and `RuntimeClass-secure-gvisor.yaml`; edit those, never
only the live nodes.

| Step | Recipe |
| --- | --- |
| Address nodes | Use the talosctl endpoint from the talosconfig with `-n <node>`; do not pass `-e 10.0.1.1` |
| Sysctl | Set `user.max_user_namespaces=15000` in the machine config; the Talos default of 0 makes the runsc gofer fail with ENOSPC |
| Drain | PDB-protected pods block the built-in drain: `kubectl drain --disable-eviction <node>`, then `talosctl upgrade --drain=false -n <node>` |
| CNPG primary | Before draining the primary's node, move it with `kubectl patch cluster <name> --subresource=status` on `targetPrimary`; do not wait for the drain to trigger a failover |
| Label and RuntimeClass | Nodes carry `stacks.io/gvisor=true`; RuntimeClass `secure-gvisor` uses that nodeSelector |
| Prove | Agent Substrate `v1.1.0` (`agent-substrate` skill): `WorkerPool/gvisor-dev` (warm gVisor workers configured by `spec.replicas` in `stacks` — `10/10` on `dev` — in `ate-system`, `SandboxConfig/gvisor-default` `v9` `20261207.3`, `stacks.io/gvisor=true`) runs isolated gVisor actor microVMs for `dapr-mastra`, `dapr-agent-py`, and `shared-harness-substrate` executor hands (`services/cli-agent-py` runtimes `claude-code-cli`/`codex-cli`/`agy-cli` and `openshell` are retired). Harness Deployments (`dapr-mastra-harness`, `dapr-agent-harness`, `*-executor-harness`) and writable `*-executor-py-sandbox` pods stay on `runc`. |

Repeat the drain/upgrade/uncordon cycle per worker and confirm the node reports
the extension and the `stacks.io/gvisor=true` label before moving on.

## Capacity Checks

Use `kubernetes-capacity` for workload-level tuning. At this infrastructure
boundary, do not infer safe concurrency from node count or a UI slider. Before
raising a limit, verify:

- Node allocatable CPU, memory, ephemeral storage, and current requests.
- Kueue ClusterQueue and LocalQueue quota and admitted workloads.
- Sandbox plus agent-host composite request size.
- Dapr workflow worker and sidecar readiness.
- Campaign concurrency and exact-ready image coverage.
- Provider rate limits, active evaluation trials and resource leases.

Use a small clean cohort first, prove cleanup returns active leases and
workloads to zero, then increase one layer at a time. Record current evidence in
the task or canonical product docs, not as a permanent number in this skill.

## Verification

At minimum, prove:

```bash
talosctl health --talosconfig <target-config>
kubectl --context <target> get nodes -o wide
kubectl --context <target> get pods -A
kubectl --context <target> get storageclass,pv,pvc -A
kubectl --context <target> get clusterqueue,localqueue,workload -A
```

Then run `deployment/scripts/cluster-readiness.sh` or the target-specific
verification gate and confirm the target agent/Application view converges.

## Safety Rules

- Do not resize, rebuild, reprovision, replace, delete or reset Hetzner
  servers, attach installation ISOs or use recreate paths. Permission to
  retire application data or build caches does not change this boundary.
- Preserve etcd quorum and never upgrade all control-plane nodes together.
- Do not mix Talos ISO replacement with an in-place Kubernetes upgrade.
- Do not expose generated kubeconfig, talosconfig, machine secrets, or HCloud
  credentials in logs or commits.
- Treat live patches as diagnostics; encode durable fixes in source.

## Canonical Sources

- `PittampalliOrg/stacks/deployment/scripts/talos-hetzner/`
- `PittampalliOrg/stacks/deployment/scripts/{cluster-readiness.sh,cluster-health-check.sh}`
- `PittampalliOrg/talos-cluster/scripts/`
- `PittampalliOrg/talos-cluster/patches/`
- Current Talos and Kubernetes compatibility documentation
