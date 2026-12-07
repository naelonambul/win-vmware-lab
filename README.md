# win-vmware-lab

A Windows-native, unattended, headless VMware Workstation lab host and CLI for provisioning and operating single-host or multi-laptop distributed Linux VM clusters over a Bridged LAN (`VMnet0`).

---

## Overview & Key Principles

`win-vmware-lab` turns one or more Windows PCs or laptops into reproducible headless Linux hypervisors controllable locally or over SSH by humans and AI agents:

1. **Windows-Native First**: Built entirely on Windows PowerShell 5.1, Windows OpenSSH Server, Scheduled Tasks, native Windows tools (`curl.exe`, `tar.exe`, `ssh.exe`, `scp.exe`, `ssh-keygen.exe`, `IMAPI2FS`), VMware Workstation Pro (`vmrest.exe`, `vmware-vdiskmanager.exe`), and `terraform.exe`. Zero extra language runtimes or intermediate layers required on the Windows host.
2. **Unattended & Headless First**: Boots into a ready state with **nobody logged on**. `windows\setup.cmd` configures Windows OpenSSH Server (`Automatic`) and registers the `VMware vmrest API` Scheduled Task with an `AtStartup` trigger and `S4U` non-interactive logon while disabling AC sleep/hibernation.
3. **Declarative Linux Guest Lifecycle**: Official Linux cloud images are checksum-verified and converted into unbooted base VMs (`<image>-base`). Terraform (`elsudano/vmworkstation` via `vmrest`) manages VM clones, CPU/RAM, and power states, while `cloud-init` (`NoCloud` seed ISO) configures the `lab` user, SSH keys, pre-generated pinned Ed25519 host keys (`StrictHostKeyChecking=yes`), and Bridged LAN DHCP or static IPs.
4. **Dedicated On-Host Ansible Controller (`lab-controller`)**: `.\lab.cmd setup` provisions a dedicated Linux `lab-controller` VM on the same Bridged network (kept separate from workload Terraform state and protected from `lab destroy`). `.\lab.cmd configure` transfers the generated inventory, pinned `known_hosts`, SSH key, and playbook to `lab-controller` and runs `ansible-playbook` directly against running Linux guests.
5. **AI-Agent-First CLI Contract & Safety Guards**: Every command emits **one structured JSON envelope on `stdout`** and sends diagnostic logs to `stderr`. Mutating lifecycle commands (`setup`, `up`, `configure`, `down`, `destroy`, `cleanup`) acquire an exclusive file lock (`.lab.lock`; `--dry-run` previews and `account` do not), `setup` and `up` enforce read-only VMnet bridge verification before mutations, `up` blocks live hardware edits while VMs are powered on (`config_change_requires_off`) and requires `--allow-destroy` for replacements/deletions, `destroy` requires `--confirm=<names>` matching the full managed workload set (preview first with `--dry-run`), and host `vmrest` credentials and lab SSH private keys stay outside Git with restricted Windows ACLs.

---

## Architecture

```text
[External Client / Operator / AI Agent]
        │
        │  SSH (Windows Native OpenSSH Server, Key Auth)
        ▼
[Windows Lab Host (Headless / Unattended)]
  ├── windows\setup.cmd (windows\setup.ps1 — Host Bootstrap)
  │     ├── Windows OpenSSH Server (Automatic startup + LAN-scoped firewall rule)
  │     ├── "VMware vmrest API" Scheduled Task (AtStartup + S4U no-logon execution)
  │     └── AC Power Policy (sleep/hibernate timeouts disabled) & VMnet inspection
  │
  ├── lab.cmd (bin\lab.ps1 + lib\*.ps1 — Windows PowerShell 5.1 CLI)
  │     ├── Config, Secrets ACL & Lock Loader (lab.json, vms.tfvars.json, .lab.lock)
  │     ├── Read-Only Network Inspector (VMnet0 physical bridge resolution & VMnet1..19)
  │     ├── Terraform Control Plane (terraform.exe + elsudano/vmworkstation = 1.1.6 → vmrest)
  │     ├── Offline Clone Bootstrapper (cloud-init NoCloud seed.iso + pinned SSH host keys)
  │     └── Ansible Runner (lab configure → executes ansible-playbook via lab-controller)
  │
  └── VMware Workstation Pro
        ├── Unbooted Base VMs (<vm_root>\base\<image>\base.vmx)
        ├── System VM: lab-controller (Dedicated Linux Ansible controller on Bridged LAN)
        └── Workload VMs (Linux guests declared in vms.tfvars.json)
              └── NIC 0: Bridged LAN (VMnet0 by default — DHCP or static IP)
                  or custom VMnet (VMnet1..VMnet19)
```

---

## Repository Layout

| Path | Description |
|---|---|
| `lab.cmd` / `bin/lab.ps1` | Main JSON-contract CLI entrypoint for VM lifecycle, inventory, readiness checks, and Ansible execution |
| `windows/setup.cmd` / `windows/setup.ps1` | Windows host bootstrap and read-only inspection (`Status`, `Network`, `Install`, `Remove`) |
| `lab.example.json` | Example host configuration (`copy` to `lab.json`, gitignored) |
| `vms.tfvars.example.json` | Example workload VM declarations (`copy` to `vms.tfvars.json`, gitignored) |
| `lib/` | PowerShell 5.1 modules for config, lock, `vmrest`, VMX, `cloud-init` seed ISOs, image catalog, Terraform, SSH, and subcommands |
| `terraform/` | Terraform configuration pinning `elsudano/vmworkstation` (`= 1.1.6`, Terraform `>= 1.10`) |
| `ansible/` | Default guest verification playbook (`ansible/check-lab.yml`) and 9 distributed-system playbooks |
| `docs/runbooks/` | Runbook template (`docs/runbooks/TEMPLATE.md`) and 9 verified distributed-system runbooks |
| `.agents/skills/win-vmware-lab/` | AI agent operational skill (`SKILL.md`) and reference guides (`reference/*.md`) |
| `intent.md` / `spec.md` | Project design intent and technical specification |

---

## Prerequisites

On each Windows lab host (64-bit x86_64 Windows with hardware virtualization enabled):

1. **VMware Workstation Pro**: Installed before running `windows\setup.cmd Install` so `vmrest.exe` and `vmware-vdiskmanager.exe` are present on disk.
   - Ensure VMware Workstation's default VM directory (`prefvmx.defaultVMPath` in `%APPDATA%\VMware\preferences.ini`, typically `%USERPROFILE%\Documents\Virtual Machines`) matches `vm_root` in `lab.json`.
   - Ensure `VMnet0` (Bridged) resolves unambiguously to the active physical LAN adapter (if multiple active adapters or virtual/VPN NICs exist, pin `VMnet0` to the physical NIC in VMware Virtual Network Editor).
2. **Terraform (`>= 1.10`)**: Windows `amd64` `terraform.exe` installed and available in the Machine `PATH` (for example `C:\Program Files\Terraform`).
3. **Built-in Windows Utilities**: Windows PowerShell 5.1, Windows OpenSSH Client (`ssh.exe`, `scp.exe`, `ssh-keygen.exe`), `curl.exe`, `tar.exe`, and the Windows `IMAPI2FS` COM component (used to generate `cloud-init` `seed.iso` images).

---

## Quickstart

### 1. Inspect the Host and Bridged Network (Read-Only)

From a PowerShell 5.1 prompt in the repository root:

```powershell
.\lab.cmd network
.\windows\setup.cmd Status -Json
```

Verify that `data.vmnet0_bridge.resolved` is `true` on your active physical NIC.

### 2. Bootstrap the Windows Host (`windows\setup.cmd Install`)

Run in an **elevated (Administrator)** PowerShell prompt under the Windows user account that owns VMware Workstation:

```powershell
.\windows\setup.cmd Install
# Optional parameters:
#   -AllowedRemoteAddress 192.168.0.0/24
#   -VmrestPath "C:\Program Files (x86)\VMware\VMware Workstation\vmrest.exe"
#   -IncludeBattery
#   -SkipPower
```

This installs and starts `sshd` (`Automatic`), creates the LAN-scoped firewall rule (`WinVmwareLab-OpenSSH-In-TCP`), tightens ACLs on `%ProgramData%\ssh\administrators_authorized_keys` if present, registers the `VMware vmrest API` S4U boot task, and disables AC sleep/hibernate timeouts.

To enable key-based SSH login from another LAN machine, place your operator public key in `%ProgramData%\ssh\administrators_authorized_keys` (for accounts in `Administrators`, then re-run `.\windows\setup.cmd Install` to enforce `SYSTEM`/`Administrators`-only ACLs) or `%USERPROFILE%\.ssh\authorized_keys` (for standard users), and verify remote SSH login.

Start the scheduled task immediately (or reboot the host to verify unattended startup):

```powershell
Start-ScheduledTask -TaskName 'VMware vmrest API'
.\windows\setup.cmd Status -Json
```

### 3. Configure `lab.json` and `vmrest` Credentials

Copy the example configuration files:

```powershell
Copy-Item .\lab.example.json .\lab.json
Copy-Item .\vms.tfvars.example.json .\vms.tfvars.json
```

`lab.json` fields:

```json
{
  "vm_root": "%USERPROFILE%\\Documents\\Virtual Machines",
  "private_dir": "%USERPROFILE%\\.config\\win-vmware-lab",
  "secrets_file": "%USERPROFILE%\\.config\\win-vmware-lab\\secrets.env",
  "vmrest_url": "http://127.0.0.1:8697/api",
  "default_network": "VMnet0",
  "default_gateway": null,
  "default_dns": [],
  "default_image": "ubuntu-24.04"
}
```

> **Note:** `secrets_file` must reside **outside** the repository checkout and use a direct filesystem path (no symlinks/junctions). `vmrest_url` must use loopback HTTP (`http://127.0.0.1:8697/api`) or HTTPS.

In an interactive terminal as the target Windows user, initialize the `vmrest` Basic Auth account and save the lab credentials file with restricted Windows ACLs:

```powershell
vmrest.exe -C
.\lab.cmd account
```

If `.\lab.cmd status` ever reports a `secrets_acl_broad` warning, tighten the secrets file ACL without re-entering credentials:

```powershell
.\lab.cmd account --lock
```

Verify host readiness:

```powershell
.\lab.cmd status
```

### 4. Prepare the Base Image and `lab-controller`

Download and verify the default cloud image (`ubuntu-24.04` unless `--image <id>` is specified), create the unbooted base VM (`<image>-base`), generate the lab Ed25519 SSH keypair in `private_dir`, and provision the dedicated `lab-controller` Ansible VM:

```powershell
.\lab.cmd setup
# Prepare any additional image referenced in vms.tfvars.json (e.g., debian-13 for the example below):
.\lab.cmd setup --image debian-13
```

### 5. Declare Workload VMs (`vms.tfvars.json`)

Edit `vms.tfvars.json` to declare your Linux VMs (omit `ip` for Bridged LAN DHCP, or set `ip`, `gateway`, and `dns` for static Bridged LAN addressing):

```json
{
  "vms": {
    "ubuntu-app": {
      "image": "ubuntu-24.04",
      "processors": 2,
      "memory_mb": 4096,
      "disk_gb": 30,
      "groups": ["app"]
    },
    "debian-db": {
      "image": "debian-13",
      "processors": 4,
      "memory_mb": 8192,
      "disk_gb": 60,
      "groups": ["db"],
      "ip": "192.168.1.50/24",
      "gateway": "192.168.1.1",
      "dns": ["1.1.1.1"]
    }
  }
}
```

Supported per-VM fields in `vms.tfvars.json`:
- `image` (optional; defaults to `default_image` in `lab.json`)
- `processors` (required; vCPU count)
- `memory_mb` (required; RAM in MiB)
- `disk_gb` (optional; root disk size in GiB, expanded if larger than base disk)
- `groups` (optional; list of Ansible inventory group names)
- `ip` (optional; CIDR notation such as `"192.168.1.50/24"` for static IP, or omit for DHCP)
- `gateway` (optional; overrides `default_gateway` in `lab.json`)
- `dns` (optional; list of DNS servers, overrides `default_dns` in `lab.json`)
- `network` (optional; overrides `default_network` in `lab.json`, e.g., `"VMnet0"`, or a custom bridged `"VMnet1"`..`"VMnet19"` pinned to one physical NIC with NAT and DHCP disabled)

### 6. Run the VM Lifecycle (`up` → `check` → `configure` → `down` → `destroy`)

```powershell
# 1. Preview creation plan
.\lab.cmd up --all --dry-run

# 2. Create/bootstrap new VMs in poweredOff state (preserves live power of existing VMs)
.\lab.cmd up

# 3. Power on specific VMs (role-by-role) or all declared VMs
.\lab.cmd up ubuntu-app
.\lab.cmd up --all

# 4. Verify guest SSH, pinned host keys, cloud-init completion, and passwordless sudo
.\lab.cmd check
.\lab.cmd inventory --format ansible

# 5. Run Ansible playbooks via lab-controller (defaults to ansible/check-lab.yml)
.\lab.cmd configure
# Stage a parent repository root when a playbook references files outside its own directory:
.\lab.cmd configure "<repo>\infra\lab\ansible\site.yml" --context "<repo>" -- --limit app
# For distributed-system playbooks (e.g., ansible/mariadb/site.yml), declare matching groups in vms.tfvars.json per docs/runbooks/

# 6. Gracefully shut down selected VMs or all managed VMs
.\lab.cmd down ubuntu-app
.\lab.cmd down --all

# 7. Preview and destroy all managed workload VMs (base VMs and lab-controller are preserved)
.\lab.cmd destroy --confirm=debian-db,ubuntu-app --dry-run
.\lab.cmd destroy --confirm=debian-db,ubuntu-app
```

---

## CLI Command Reference

### `lab.cmd` Commands

Every `.\lab.cmd` invocation outputs a single JSON object on `stdout`:

```json
{
  "ok": true,
  "command": "status",
  "changed": false,
  "data": {},
  "warnings": [],
  "error": null
}
```

| Command | Lock | Dry-Run | Description |
|---|---|---|---|
| `.\lab.cmd describe [--json]` | No | No | Output the live CLI contract, options, supported images, exit codes, and error schema |
| `.\lab.cmd network` | No | No | Read-only inspection of `VMnet0` physical bridge resolution and `VMnet0`..`VMnet19` configurations |
| `.\lab.cmd status` | No | No | Check host tools, secrets file ACL, `vmrest` auth/reachability, base VMs, `lab-controller`, and workload VMs |
| `.\lab.cmd account [--lock]` | No | No | Interactively save `vmrest` credentials to `secrets_file`, or pass `--lock` to tighten file ACLs without prompting |
| `.\lab.cmd setup [--image <id>] [--recreate]` | Yes | No | Download/verify the Linux cloud image, register `<image>-base`, and create/prepare `lab-controller` |
| `.\lab.cmd up [<vm>...] [--all] [--allow-destroy] [--dry-run]` | Yes | Yes | Clone and bootstrap declared VMs (kept `poweredOff` when no target is selected), and power on selected VMs or `--all` |
| `.\lab.cmd check [<vm>...] [--peer <host:port>...] [--wait <seconds>]` | No | No | Verify local VM SSH, `cloud-init`, and `sudo` readiness, and/or probe remote TCP endpoints (`--peer` accepts repeated flags or comma-separated targets; `--wait` `0`–`3600` retries peer probes only, default single attempt) |
| `.\lab.cmd inventory [--format json\|ansible]` | No | No | Output connection details and group memberships for currently running workload VMs |
| `.\lab.cmd configure [PLAYBOOK] [--context <dir>] [--] [options]` | Yes | No | Execute `ansible-playbook` on `lab-controller` against running workload VMs (defaults to `ansible/check-lab.yml`). Pass `--context <dir>` (or `--context=<dir>`) after the playbook to stage an enclosing directory (excluding `.git`) and expose `lab_context_dir` on the controller |
| `.\lab.cmd down (<vm>... \| --all) [--hard] [--dry-run]` | Yes | Yes | Gracefully shut down selected VMs (or `--all`) and verify `poweredOff` via `vmrest`; `--hard` forces power off |
| `.\lab.cmd destroy [--confirm=<names>] [--dry-run]` | Yes | Yes | Destroy **all** managed workload VMs; `--confirm` must match the complete, case-sensitive managed VM set (run `.\lab.cmd destroy --dry-run` first to inspect it) |
| `.\lab.cmd cleanup` | Yes | No | Retry pending VM directory and registration cleanup from an interrupted delete or destroy operation |

**Environment Variables:**
- `LAB_CONFIG_FILE`: Override the path to `lab.json`.
- `LAB_DOWN_WAIT_SECONDS`: Override the graceful guest shutdown timeout in seconds (default `120`).

### `windows\setup.cmd` Commands

| Command | Elevation | Description |
|---|---|---|
| `.\windows\setup.cmd Status [-Json]` | No | Read-only check of `sshd`, SSH firewall rules, `VMware vmrest API` task, port `8697`, host tools, and AC power settings |
| `.\windows\setup.cmd Network [-Json]` | No | Read-only inspection of VMware networks and `VMnet0` bridge bindings (same engine as `.\lab.cmd network`) |
| `.\windows\setup.cmd Install [-AllowedRemoteAddress <cidr>...] [-VmrestPath <path>] [-IncludeBattery] [-SkipPower] [-Json]` | **Yes (Admin)** | Configure OpenSSH Server, LAN-scoped SSH firewall rule, `administrators_authorized_keys` ACL, `VMware vmrest API` S4U startup task, and sleep/hibernate timeouts |
| `.\windows\setup.cmd Remove [-Json]` | **Yes (Admin)** | Remove the managed `VMware vmrest API` scheduled task and managed SSH firewall rule (restoring the stock rule if disabled) |

### Exit Codes & Error Codes

| Exit Code | Error Codes | Meaning |
|---|---|---|
| `0` | `null` | Command succeeded (`ok: true`) |
| `1` | `guest_not_ready`, `runtime_error` | Guest readiness check failed, remote peer TCP port unreachable, or tool execution failed |
| `2` | `usage_error`, `config_error`, `unknown_vm` | Invalid CLI arguments, malformed `lab.json` / `vms.tfvars.json`, or undeclared VM name |
| `3` | `secrets_missing`, `vmrest_auth`, `needs_user` | Interactive credential setup, Administrator elevation, or explicit user action required |
| `4` | `lock_held`, `vmrest_unreachable` | Another `lab` command holds `.lab.lock` or `vmrest` is not reachable on port `8697` |
| `5` | `plan_destroy_refused`, `config_change_requires_off`, `network_vnet_mismatch`, `vm_power_unknown` | Blocked by a safety guard (review `--dry-run`, power off the VM before changing hardware/VMX, or pass `--allow-destroy`) |
| `130` (`143` reserved) | `runtime_error` | Command interrupted (`SIGINT` emits `130`; `143` is reserved in the `describe` schema for `SIGTERM`) |

---

## Supported Linux Cloud Images

Defined in `lib/images.ps1` and prepared via `.\lab.cmd setup [--image <id>]`:

| Image ID | Upstream Distribution | Format & Verification | VMware `guestOS` | Firmware | Guest User & Notes |
|---|---|---|---|---|---|
| `ubuntu-24.04` *(default)* | Ubuntu 24.04 LTS (Noble) Cloud Image | `ova` (`SHA256SUMS`) | `ubuntu-64` | `efi` | User `lab`, passwordless `sudo`, `cloud-init` NoCloud |
| `ubuntu-22.04` | Ubuntu 22.04 LTS (Jammy) Cloud Image | `ova` (`SHA256SUMS`) | `ubuntu-64` | `efi` | User `lab`, passwordless `sudo`, `cloud-init` NoCloud |
| `debian-13` | Debian 13 (Trixie) Generic Cloud Image | `tar.xz` / `raw-archive` (`SHA512SUMS` over HTTPS, unsigned) | `debian12-64` | `efi` | User `lab`, passwordless `sudo`, flat extent converted to growable VMDK |
| `oraclelinux-8` | Oracle Linux 8 Update 10 Template | `vmdk` (Pinned `SHA256`) | `oraclelinux8-64` | `bios` | User `lab`; stages and injects verified `kernel-uek-modules` RPM for `vmxnet3` support |
| `oraclelinux-9` | Oracle Linux 9 Update 8 Template | `vmdk` (Pinned `SHA256`) | `oraclelinux9-64` | `bios` | User `lab`; built-in UEK R8 `vmxnet3` driver |

---

## Distributed-Systems Runbooks & Playbooks

The repository includes 9 distributed-system runbooks under [`docs/runbooks/`](docs/runbooks/) paired with idempotent Ansible playbooks under [`ansible/`](ansible/) (plus [`docs/runbooks/TEMPLATE.md`](docs/runbooks/TEMPLATE.md) and [`ansible/check-lab.yml`](ansible/check-lab.yml)). Each playbook uses sentinel guards for irreversible initialization steps and defines acceptance checks for idempotent reruns (`changed=0`) and clean full-cluster shutdown/restart recovery.

| System | Runbook | Ansible Playbook | Guest Image | Roles / Topology & Key Ports |
|---|---|---|---|---|
| **MariaDB 10.11 LTS** (GTID Primary/Replica Replication) | [`mariadb-replication.md`](docs/runbooks/mariadb-replication.md) | [`ansible/mariadb/site.yml`](ansible/mariadb/site.yml) | `ubuntu-24.04` | `mariadb-primary` (`mariadb_primary`), `mariadb-replica` (`mariadb_replica`, `read_only=ON`) — TCP `22, 3306` |
| **PostgreSQL 16** (WAL Streaming Replication + Physical Slot) | [`postgresql-replication.md`](docs/runbooks/postgresql-replication.md) | [`ansible/postgresql/site.yml`](ansible/postgresql/site.yml) | `ubuntu-24.04` | `pg-primary` (`pg_primary`), `pg-standby` (`pg_standby`, `pg_basebackup -R`) — TCP `22, 5432` |
| **MySQL 8.0** (GTID Primary/Replica Replication) | [`mysql-replication.md`](docs/runbooks/mysql-replication.md) | [`ansible/mysql/site.yml`](ansible/mysql/site.yml) | `ubuntu-24.04` | `mysql-primary` (`mysql_primary`), `mysql-replica` (`mysql_replica`, `super_read_only=ON`) — TCP `22, 3306` |
| **Apache Hadoop 3.4.1** (HDFS + YARN Cluster) | [`hadoop.md`](docs/runbooks/hadoop.md) | [`ansible/hadoop/site.yml`](ansible/hadoop/site.yml) | `ubuntu-24.04` | `hadoop-master` (`hadoop_master`: NameNode + ResourceManager, TCP `22, 9000, 9870, 8032, 8088`), `hadoop-worker` (`hadoop_worker`: DataNode + NodeManager, TCP `22, 9864, 9866, 8042`) |
| **Apache Spark 3.5.10** (Standalone Cluster) | [`spark-standalone.md`](docs/runbooks/spark-standalone.md) | [`ansible/spark/site.yml`](ansible/spark/site.yml) | `ubuntu-24.04` | `spark-master` (`spark_master`, TCP `22, 7077, 8080`), `spark-worker` (`spark_worker`, TCP `22, 8081`) |
| **Hadoop 3.4.1 + Spark 3.5.10** (Spark on YARN) | [`hadoop-spark-yarn.md`](docs/runbooks/hadoop-spark-yarn.md) | [`ansible/hadoop-spark/site.yml`](ansible/hadoop-spark/site.yml) | `ubuntu-24.04` | `hadoop-master` (`hadoop_master`: NameNode + ResourceManager + Spark Client, TCP `22, 9000, 9870, 8032, 8088`), `hadoop-worker` (`hadoop_worker`: DataNode + NodeManager, TCP `22, 9864, 9866, 8042`) |
| **Apache Kafka 4.1.2** (KRaft Mode Broker + Remote Client) | [`kafka-kraft.md`](docs/runbooks/kafka-kraft.md) | [`ansible/kafka/site.yml`](ansible/kafka/site.yml) | `ubuntu-24.04` | `kafka-broker` (`kafka_broker`: combined KRaft controller/broker on OpenJDK 17, TCP `22, 9092, 9093`), `kafka-client` (`kafka_client`, TCP `22`) |
| **Hadoop 3.4.1 + Spark 3.5.10 + Kafka 4.1.2** (Structured Streaming on YARN + HDFS Checkpoint) | [`hadoop-spark-kafka.md`](docs/runbooks/hadoop-spark-kafka.md) | [`ansible/hadoop-spark-kafka/site.yml`](ansible/hadoop-spark-kafka/site.yml) | `ubuntu-24.04` | `hsk-master` (`hsk_master`: NameNode + ResourceManager + Kafka KRaft + Spark Client, TCP `22, 9000, 9870, 8032, 8088, 9092, 9093`), `hsk-worker` (`hsk_worker`: DataNode + NodeManager, TCP `22, 9864, 9866, 8042`) |
| **Oracle Database 19c EE** (Physical Standby Data Guard via RMAN Active Duplication) | [`oracle19c-dataguard.md`](docs/runbooks/oracle19c-dataguard.md) | [`ansible/oracle19c/site.yml`](ansible/oracle19c/site.yml) | `oraclelinux-8` | `oracle-primary` (`oracle_primary`: `ORCL_PRIM`), `oracle-standby` (`oracle_standby`: `ORCL_STBY`) — TCP `22, 1521` (requires staging `oracle-database-ee-19c-1.0-1.x86_64.rpm` at `/tmp/` on each guest) |

---

## Multi-Laptop Bridged LAN Workflow

When deploying a distributed cluster across two or more Windows laptops connected to the same physical LAN:

1. **Research & Runbook First**: Before booting or configuring any distributed service, consult the runbook in `docs/runbooks/<system>.md` (or create one from `docs/runbooks/TEMPLATE.md` based on official version documentation and community operational guidance) to confirm whether configuration must precede first service startup, which role initializes first, what sentinel guards protect one-time formatting/bootstrapping, and the exact shutdown/restart order.
2. **One Checkout & State per Host**: Each Windows laptop maintains its own repository checkout, `lab.json`, `vms.tfvars.json`, `lab-controller`, and Terraform state. Assign non-overlapping static Bridged LAN IPs (`ip`, `gateway`, `dns`) on `VMnet0` across all participating hosts.
3. **Verify Bridged Network on Each Host**: Run `.\lab.cmd network` on every laptop and ensure `data.vmnet0_bridge.resolved` is `true` on the physical NIC attached to the shared LAN.
4. **Offline Creation First**: Run `.\lab.cmd up` (without VM names or `--all`) on each host to clone and bootstrap new VMs in the `poweredOff` state with pre-generated SSH host keys and static Bridged IP configs.
5. **Role-Ordered Startup & Cross-Host Peer Verification**:
   - Start the prerequisite role on Host A:
     ```powershell
     .\lab.cmd up mariadb-primary
     .\lab.cmd check mariadb-primary
     ```
   - From Host B, verify that Host A's node is reachable over the Bridged LAN (probe SSH port `22` on initial boot, or service port `3306` after configuration / on restart) before starting the dependent role:
     ```powershell
     .\lab.cmd check --peer 192.168.0.215:22 --wait 120
     .\lab.cmd up mariadb-replica
     .\lab.cmd check mariadb-replica
     ```
   - **Cross-host Ansible note**: Each host's `.\lab.cmd configure` builds inventory and pinned `known_hosts` only from its own local Terraform state and `private_dir`. When roles are split across multiple laptops and a playbook references peer groups on another host (for example `groups['mariadb_primary'][0]`), supply a combined inventory and SSH/host-key setup on a single controller or run per-host playbooks with explicit peer IP variables.
6. **Role-Ordered Graceful Shutdown**: Stop services and power down dependent/worker/replica VMs first (`.\lab.cmd down <replica-or-worker>`), then stop primary/master VMs (`.\lab.cmd down <primary-or-master>`) as documented in the system's runbook. Avoid `--hard` on stateful nodes unless explicitly required.

---

## AI Agent Skill Usage (`.agents/skills/win-vmware-lab/`)

This repository ships with a dedicated AI agent skill at `.agents/skills/win-vmware-lab/SKILL.md` and reference playbooks under `.agents/skills/win-vmware-lab/reference/`:

- `.agents/skills/win-vmware-lab/SKILL.md`: Entrypoint instructions for AI coding and operations agents covering the JSON CLI contract, exit/error code recovery table, mandatory preflight checks, multi-laptop runbook workflow, and safety rules.
- `.agents/skills/win-vmware-lab/reference/install-new-pc.md`: Step-by-step runbook and acceptance checklist for bootstrapping a new Windows PC.
- `.agents/skills/win-vmware-lab/reference/network.md`: Deep dive into `VMnet0` Automatic vs. Explicit bridge resolution, read-only registry/config evidence, and offline `.vmx` repair for `network_vnet_mismatch`.
- `.agents/skills/win-vmware-lab/reference/distributed-systems.md`: Pre-flight research rules and cross-host execution pattern for multi-laptop clusters.
- `.agents/skills/win-vmware-lab/reference/pitfalls.md`: Symptom-to-cause-to-fix lookup tables for host SSH, `vmrest`, `cloud-init`, and distributed-system playbooks.

Agents operating in this repository should read `.agents/skills/win-vmware-lab/SKILL.md` first and use `.\lab.cmd describe --json` to inspect the live CLI schema.

---

## Troubleshooting

For symptom-by-symptom diagnostics and fixes—including Windows OpenSSH `administrators_authorized_keys` ACLs, unattended S4U `vmrest` startup after reboot, `secrets_acl_broad` warnings, `vmnet0_bridge_ambiguous` / `network_vnet_mismatch` resolution, `vm_root` matching VMware Workstation's default VM directory, `cloud-init` readiness on Ubuntu/Debian/Oracle Linux, and distributed-system playbook edge cases—see:

- [`.agents/skills/win-vmware-lab/reference/pitfalls.md`](.agents/skills/win-vmware-lab/reference/pitfalls.md)
- [`.agents/skills/win-vmware-lab/reference/network.md`](.agents/skills/win-vmware-lab/reference/network.md)
- [`.agents/skills/win-vmware-lab/reference/install-new-pc.md`](.agents/skills/win-vmware-lab/reference/install-new-pc.md)
