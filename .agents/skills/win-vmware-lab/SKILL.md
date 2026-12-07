---
name: win-vmware-lab
description: Set up and operate Windows-native VMware Workstation labs over SSH using PowerShell, Terraform via vmrest, and a Linux Ansible controller. Use for host setup, bridged DHCP or static networking, VM power and inventory, and writing Ansible playbooks or runbooks for distributed data platforms from ingestion through storage, compute, catalogs, query, and recovery.
---

# win-vmware-lab (Windows-Native VMware Workstation Lab)

**Purpose.** Build, test, and operate Linux VM systems on one or more headless Windows PCs/laptops running VMware Workstation Pro, using Windows PowerShell 5.1 (`lab.cmd` / `windows\setup.cmd`), Terraform (`elsudano/vmworkstation` via `vmrest`), and a dedicated host-local Linux Ansible controller VM (`lab-controller`) over a Bridged LAN (`VMnet0` by default).

Host name, Windows user, repository path, LAN subnet, and VM set differ on every machine. Discover them fresh on each host; never reuse values from examples or earlier sessions.

## 0. Reference Guides

- **Preparing a new Windows PC** (OpenSSH Server, `administrators_authorized_keys`, `vmrest` S4U boot task, secrets ACL, Terraform 1.10+, acceptance checklist) → Read [reference/install-new-pc.md](reference/install-new-pc.md) before changing anything.
- **Inspecting VMware Bridged networks** (`VMnet0` Automatic vs Explicit `VMnet=0`, read-only fallback, offline VMX repair) → Read [reference/network.md](reference/network.md).
- **Deploying multi-laptop distributed clusters** (MariaDB, Hadoop, Spark, runbooks under `docs/runbooks/`) → Read [reference/distributed-systems.md](reference/distributed-systems.md).
- **Troubleshooting failures** (SSH ACL, UTF-8/CP949 & `ssh`/`scp` hangs, `HostKeyAlias`, `vmrest` 401/500, `secrets_acl_broad`, PCIe `vmxnet3`, `cloud-init`, single-VM removal, cleanup) → Read [reference/pitfalls.md](reference/pitfalls.md).
- **Writing Ansible for a distributed platform** → Read [Ansible and Terraform deployment](reference/ansible-terraform.md) for live inventory handoff, play ordering, shutdown, and restart. Use [Topology and explicit configuration](reference/topology.md) for host groups, service addresses, and sizing, and [Deployment and validation](reference/deployment.md) for dependencies, readiness, and recovery.

## 1. CLI Contract & Error Recovery

Every `.\lab.cmd` command emits **exactly one JSON object on stdout**; logs and tool output go to **stderr**. Run `.\lab.cmd describe --json` for the live command/error reference. Always inspect `ok`, `changed`, `warnings`, `error.code`, and `error.hint`.

| Exit | Error code | Next action |
|---|---|---|
| `0` | `null` | Success (for `status`, also inspect `data.vms` and `warnings`). |
| `1` | `guest_not_ready` | Inspect per-VM/per-peer `reason` (`vm_not_running`, `ip_unresolved`, `ssh_failed`, `cloud_init_failed`, `sudo_failed`, `readiness_timeout`, `tcp_unreachable`, `host_key_verification_failed`; `down` may also return `guest_not_ready` without per-target reasons); no blind retry. |
| `1` | `runtime_error` (130 interrupted) | Read stderr and run `.\lab.cmd status`; ask the user before recovering partial mutations. |
| `2` | `usage_error`, `config_error`, `unknown_vm` | Fix arguments, `lab.json`, or `vms.tfvars.json`; ask the user if ambiguous. |
| `3` | `secrets_missing`, `vmrest_auth`, `needs_user` | Never read/print secrets. Ask the user to run `.\lab.cmd account` in an interactive terminal or run elevated `windows\setup.cmd`. |
| `4` | `lock_held`, `vmrest_unreachable` | Never delete `.lab.lock`; wait and retry. For unreachable `vmrest`, check the boot task/process (`windows\setup.cmd Status`) before retrying. |
| `5` | `plan_destroy_refused`, `config_change_requires_off`, `network_vnet_mismatch`, `vm_power_unknown` | Safety gate blocked the action. Review `--dry-run` or offline wiring and get explicit user confirmation before proceeding. |

## 2. Preflight & Bridged Network First

Before `setup` or **any** `up` on a host:
1. Run `.\lab.cmd network` (read-only, no lock, no `vmrest` needed). Confirm `vmnet0_bridge.resolved` is `true` and points to the intended active physical NIC. If `mode` is `automatic` and `resolved` is `false`, show the evidence and ask the user before proceeding. Never reset VMware networks.
2. Run `.\windows\setup.cmd Status -Json` (read-only, no elevation). Verify `sshd` (`Running`/`Automatic`), `VMware vmrest API` boot task (`S4U`, `startup_trigger: true`), `loopback_8697_reachable: true`, and AC power settings.
   - `windows\setup.cmd Install` is a host mutation requiring Administrator elevation and explicit user approval.
3. Run `.\lab.cmd status` and require exit `0` before any lifecycle mutation.
4. Before powering on guests, measure installed and Windows-visible RAM, current use, and available physical memory on that host. Compare available RAM with the next VM batch plus VMware and workload headroom. Follow [Windows host memory](reference/topology.md#windows-host-memory) and measure again after each batch.

## 3. Multi-Laptop Distributed Systems (Research & Runbook First)

When deploying any distributed system across one or more Windows laptops (e.g., MariaDB cluster/replication, Hadoop, Spark, quorum/load-balancing services):
- **Never assume boot or configuration order.** Read [reference/distributed-systems.md](reference/distributed-systems.md) first.
- Before configuring or starting services, research the **exact installed version's official documentation and community guidance** to determine:
  1. Whether configuration must happen **before** first start (with package auto-start suppressed) or **after** start.
  2. Which role boots/initializes first (master, replica/worker, journal/quorum majority, or simultaneous start) and what irreversible init guards are required.
  3. Exact full-shutdown order, restart order, and readiness queries/ports.
- Record the verified procedure in **`docs/runbooks/<system>.md`** (using `docs/runbooks/TEMPLATE.md`) so future initial boots, restarts, and rebuilds reuse the documented runbook.
- **One checkout per host = one Terraform state.** Omit `ip` for Bridged LAN DHCP. For static addresses, declare non-overlapping `ip`, `gateway`, and `dns` values in each host's `vms.tfvars.json`.
- After boot, run `check` and build inventory from live guest addresses before configuring services. Refresh inventory after power cycles or lease changes.
- Create VMs offline first (`.\lab.cmd up`), then start/stop roles in the documented order (`.\lab.cmd up <vm>...`, `.\lab.cmd down <vm>...`) and verify remote hosts' readiness across the Bridged LAN with `.\lab.cmd check --peer <ip:port>... --wait <sec>`.

## 4. Routine Command Set (PowerShell 5.1 on each Windows host)

```powershell
.\lab.cmd describe --json                          # live CLI/error contract
.\lab.cmd network                                  # read-only VMnet & Bridged NIC evidence
.\windows\setup.cmd Status -Json                   # read-only host sshd/vmrest/power check
.\lab.cmd status                                   # tools, secrets ACL, vmrest, bases, VMs
.\lab.cmd setup [--image <id>] [--recreate]        # prepare Linux base VM + lab-controller
.\lab.cmd up                                       # create/bootstrap new VMs OFF; preserve live power
.\lab.cmd up <vm>... [--allow-destroy] [--dry-run] # start selected role(s) only
.\lab.cmd up --all [--allow-destroy] [--dry-run]   # start all declared VMs
.\lab.cmd check [<vm>...]                          # verify local VM SSH, cloud-init, sudo
.\lab.cmd check --peer <ip:port>[,<ip:port>...] [--wait <sec>] # verify remote host peer ports on Bridged LAN (or repeat --peer)
.\lab.cmd inventory --format ansible               # powered-on VM inventory + groups
.\lab.cmd configure [PLAYBOOK] [--context <dir>] [--] [options] # run ansible-playbook via lab-controller (--context stages parent dir excl. .git & sets lab_context_dir)
.\lab.cmd down (<vm>... | --all) [--hard] [--dry-run]
.\lab.cmd destroy --confirm=<names> [--dry-run]    # all managed workload names, comma-separated (for 1 VM, edit vms.tfvars.json + up --allow-destroy)
.\lab.cmd cleanup                                  # retry pending delete cleanup
```

## 5. Rules That Always Apply

1. **Preview destructive commands first.** Before `up --allow-destroy`, `down --hard`, or `destroy --confirm=<names>`, run the identical command with `--dry-run`, review the output, and get user confirmation.
2. **Secrets.** Never print, log, or commit `lab.json`, `vms.tfvars.json`, `secrets.env`/`.env`, SSH private keys, or Terraform state. Users run `.\lab.cmd account` in their own terminal; `.\lab.cmd account --lock` tightens ACLs.
3. **Strict SSH host keys.** Never disable host key checking globally; clones pin pre-generated Ed25519 host keys by VM name in `<private_dir>\known_hosts` (for direct guest `ssh`, expand `%USERPROFILE%` and pass `-o HostKeyAlias=<vm-name>`; see `reference/pitfalls.md`).
4. **Preserve unrelated VMs and bases.** Never delete base VMs, `lab-controller`, or unrelated Workstation VMs unless explicitly asked.
5. **Fresh verification.** Report steps as complete only with the actual command and output from this session.
