# Multi-Host Distributed Systems Operating Guide

Use this checklist whenever deploying or operating a distributed system (MariaDB cluster/replication, Hadoop HDFS/YARN, Spark, load balancers, quorum/coordination services) across one or more Windows hosts running `win-vmware-lab`.

## 1. Mandatory Pre-Flight Research (No Assumed Order)

Use [Ansible and Terraform deployment](ansible-terraform.md) to turn the runbook into plays, regenerate inventory after boot, and resume services after shutdown.

Before creating playbooks, booting services, or running cluster initialization:
1. Identify the **exact software version** being installed on the Linux guest image.
2. Check **official documentation** and **community operational guidance** for that exact version:
   - **Config before start vs. start before config**: Does installing the package auto-start a standalone node with default config/data that breaks clustering? If yes, suppress auto-start during package install (e.g., `policy-rc.d` on Debian/Ubuntu or `systemctl mask` before install) and write the cluster configuration before the first start.
   - **Role startup & initialization order**: Does a primary/master start first, a journal/quorum majority start simultaneously, or a specific bootstrap node initialize first? Never hardcode "master then slave" without verifying.
   - **Irreversible initialization guards**: Identify one-time operations (e.g., `hdfs namenode -format`, Galera initial bootstrap `--wsrep-new-cluster`, replication slot/user bootstrap) and guard them with idempotent sentinel checks so re-running a playbook never wipes data or splits the cluster.
   - **Full shutdown order**: Which role must stop first (typically clients/load-balancers → workers/replicas → primary/quorum) and which node must stop last (e.g., last-stopped node for safe Galera recovery)?
   - **Restart order**: Document how a full cluster restart differs from initial bootstrap.
   - **Readiness verification**: Exact TCP ports and service-level queries (e.g., `SHOW STATUS LIKE 'wsrep_cluster_size'`, `hdfs dfsadmin -report`, Spark master RPC port `7077` / REST `6066` if enabled).
3. Write the findings into **`docs/runbooks/<system>.md`** using `docs/runbooks/TEMPLATE.md` before executing any cluster startup.

## 2. Multi-Laptop Bridged LAN Topology

- **One checkout per laptop = one Terraform state.** Each Windows host manages only its own `vms.tfvars.json` and local VMs.
- **Bridged addresses**: For DHCP, omit `ip` and build fresh inventory on each host. For static addressing, assign non-overlapping `ip`, `gateway`, and `dns` on the shared LAN and record the mapping in the runbook.
- **Network evidence on every host**: Run `.\lab.cmd network` on each laptop and confirm `VMnet0` resolves unambiguously to the active physical NIC connected to the shared LAN.

## 3. Cross-Host Execution Pattern

1. **Offline preparation on all hosts**:
   - Run `.\lab.cmd up` (without `--all`) on every laptop so newly created clones receive pinned SSH host keys and the declared network configuration and remain `poweredOff`. Existing VMs retain their live power state.
2. **Follow the documented runbook order (`docs/runbooks/<system>.md`)**:
   - Start each role group in separate invocations (`.\lab.cmd up <vm>...`) in the runbook's verified order (VM name lists are sorted internally).
   - Wait for local readiness: `.\lab.cmd check <vm>...`
   - From dependent hosts, run `lab.cmd check --peer <peer-ip:port> --wait <seconds>` against the relevant live guest address. Verify service readiness from the actual consumer before proceeding.
   - Configure via `.\lab.cmd configure <playbook> [options]` and run the runbook's readiness queries.
3. **Graceful shutdown in the runbook's verified order**:
   - Stop application services cleanly first, then run separate `.\lab.cmd down <vm>...` calls in the runbook's documented shutdown order. Never use `--hard` on stateful cluster nodes without explicit user approval.
