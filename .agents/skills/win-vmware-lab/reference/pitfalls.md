# Pitfalls: Symptom → Cause → Fix

Match the symptom, confirm the cause with a read-only check, then apply only the scoped fix.

## Host SSH & Unattended Boot

| Symptom | Cause | Fix |
|---|---|---|
| Remote SSH key login fails for a Windows Administrator account even though `%USERPROFILE%\.ssh\authorized_keys` has the key | Default `sshd_config` routes `Administrators` group members to `%ProgramData%\ssh\administrators_authorized_keys` | Put the public key in `%ProgramData%\ssh\administrators_authorized_keys` (elevated) and rerun `.\windows\setup.cmd Install` to clear explicit/inherited ACEs and grant access only to `SYSTEM` and `Administrators` |
| External SSH times out after the laptop sits idle | Windows entered sleep or hibernation on AC (or battery) | Wake the host; run `.\windows\setup.cmd Status -Json` to inspect `power`; run `.\windows\setup.cmd Install` (or `-IncludeBattery`) to disable sleep/hibernate |
| `lab.cmd` not found in PowerShell | PowerShell does not load executables from `.` without a path prefix | Use `.\lab.cmd ...` and `.\windows\setup.cmd ...` |
| `ssh` or `vmrest` unreachable after reboot before anyone logs on | Old Scheduled Task uses a logon trigger instead of boot + S4U | Run elevated `.\windows\setup.cmd Install` (registers `VMware vmrest API` with `AtStartup` + `S4U`, and `sshd` service `Automatic`) |
| `vmrun -T ws start ... nogui` hangs or leaves `.lck` over OpenSSH | Windows Session 0 Isolation blocks VIX desktop hooks | Always manage VM power/clones via `vmrest` (`.\lab.cmd`), never raw `vmrun` over headless SSH |
| Remote UTF-8 SSH callers fail with `UnicodeDecodeError` or garbled output on localized Windows (e.g. Korean CP949) | PowerShell 5.1 defaults console stdout to the host OEM code page (e.g. CP949) | Set `[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)` (BOM-less UTF-8) at the top of remote PowerShell scripts (and `$OutputEncoding = [Text.UTF8Encoding]::new($false)` when piping to native commands) |
| Nested `ssh` inside PowerShell `Start-Job` hangs over remote SSH, or non-interactive Windows OpenSSH `scp` stalls on large files (~100 MB–1 GB) | Nested stdin/pipe inheritance in `Start-Job` and Windows OpenSSH SFTP-mode `scp` stalls | Pass `ssh -T -n -o BatchMode=yes -o ConnectTimeout=10`; avoid `Start-Job` + nested `ssh` (prefer direct `ssh -T -n` or `.\lab.cmd configure`); for large files prefer guest-side `curl` / Ansible `get_url` or `scp -O -B` (legacy protocol fallback) instead of bundling large tarballs into the playbook directory |

## `vmrest` API & Secrets

| Symptom | Cause | Fix |
|---|---|---|
| `vmrest_unreachable` (exit 4) | `vmrest.exe` stopped or boot task not running | Run `.\windows\setup.cmd Status -Json` to inspect task/process/port 8697 before starting the task |
| Unauthenticated `401` works, authenticated request also returns `401` (`vmrest_auth`, exit 3) | Stored secrets file differs from `vmrest.exe -C` (`vmrest.cfg`), or `vmrest` runs under a different Windows user | Verify task principal user; have the user run `.\lab.cmd account` in an interactive terminal. Never print secret values |
| `secrets_acl_broad` warning in `.\lab.cmd status` | Inherited or extra principals (e.g. `Users`) can read `%USERPROFILE%\.env` or `secrets.env` | Run `.\lab.cmd account --lock` (tightens ACL to current user, `SYSTEM`, `Administrators` without modifying contents) |
| `vmrest` returns HTTP 500 `No PCIe slot available for Ethernet0` | Hand-edited `.vmx` has `vmxnet3` without PCIe root ports (`pciBridge0`, `pciBridge4`) | Ensure `pciBridge0.present = "TRUE"` and `pciBridge4` (`pcieRootPort`) exist and clear stale `ethernet0.pciSlotNumber` while VM is OFF |
| `Provider produced inconsistent result ... path` or clones land in the wrong folder | `vmrest` clones into VMware Workstation's default VM directory (`prefvmx.defaultVMPath` in `%APPDATA%\VMware\preferences.ini`) | Set `lab.json` `vm_root` to match Workstation's default VM location (or change Workstation's setting and restart `vmrest`) |
| Downloads/VM writes blocked under `C:\Users\...` | Antivirus or Windows Defender Controlled Folder Access | Check `Get-MpPreference \| Select EnableControlledFolderAccess`; move repo and `vm_root` outside protected profile folders if needed |

## Guest Boot, `cloud-init`, SSH, and Ansible

| Symptom | Cause | Fix |
|---|---|---|
| `cloud_init_failed` on Ubuntu 24.04 even though guest booted | `cloud-init` 24.x returns exit `2` (`degraded done`) on schema warnings (e.g. `ssh_genkeytypes: []`) | Inspect `sudo cloud-init schema --system` on the guest; keep `ssh_genkeytypes: [ed25519]` in `lib/cloudinit.ps1` |
| `cloud_init_failed` on `oraclelinux-8` (`module 'cloudinit.util' has no attribute 'load_text_file'`) | Upstream OL 8.10 `cloud-init` 23.4 errors in `init-local` even though `DataSourceNoCloud` completes `init-network`/`final` and writes `/var/lib/cloud/instance/boot-finished` | `Test-LabGuestReady` (`lib/ssh.ps1`) accepts `boot-finished` + `sudo -n true` after `cloud-init status --wait` |
| `oraclelinux-8` or `oraclelinux-9` boots on DHCP instead of its configured static IP (`System labnic` unbound) | RHEL/OL `sysconfig` renderer creates `ifcfg-labnic` (`DEVICE=labnic`) when `network-config` uses `labnic`, leaving baked-in `System eth0` (DHCP) active | Use interface name `eth0` in `network-config` for `oraclelinux-*` images (`lib/cloudinit.ps1` + `lib/bootstrap-clone.ps1`) |
| `Host key verification failed` / `REMOTE HOST IDENTIFICATION HAS CHANGED` | Address answered with a key different from the pre-generated clone key pinned in `<private_dir>\known_hosts` (e.g., IP collision on Bridged LAN) | Check `.\lab.cmd status`, static IP plan, and ARP table (`Get-NetNeighbor`). Never disable `StrictHostKeyChecking` or overwrite the pin blindly |
| Direct guest `ssh` fails with `Identity file %USERPROFILE%\... not accessible` or `No ED25519 host key is known for <ip>` | Raw `lab.json` `private_dir` contains unexpanded `%USERPROFILE%` (or a relative path), and `known_hosts` pins Ed25519 host keys by **VM name**, not IP | Expand `private_dir` with `[Environment]::ExpandEnvironmentVariables(...)` and pass `-i <private_dir>\id_ed25519 -o HostKeyAlias=<vm-name> -o UserKnownHostsFile=<kh> -o StrictHostKeyChecking=yes` |
| `ip_unresolved` right after `up` | Guest is still booting or discovery has yet to confirm its DHCP address | Check that the named guest is powered on and the bridge is resolved. Retry named `lab.cmd check` within a bounded interval for transient discovery failures. Use `check --peer` only with a known current address. |
| `vmnet0_bridge_ambiguous` warning in `.\lab.cmd network` | `VMnet0` is in `Automatic` mode (`VMnet = -1`) with multiple active adapters (VPN/virtual NICs) | Pin `VMnet0` to the physical LAN NIC in VMware Virtual Network Editor (`VMnet = 0`) and rerun `.\lab.cmd network` |
| `config_change_requires_off` (exit 5) | Hardware edit or VM replacement attempted while VM is powered on | Run `.\lab.cmd down <vm>`, verify `poweredOff`, then rerun `.\lab.cmd up` |
| `plan_destroy_refused` (exit 5) | Plan deletes or replaces a workload VM without `--allow-destroy` | Review `.\lab.cmd up --allow-destroy --dry-run` first and confirm with the user before applying |
| `.\lab.cmd destroy --confirm=<single-vm>` fails with `usage_error` (`Confirmation must match the complete managed VM name set`) | `destroy` tears down the **entire** managed workload set (exact, case-sensitive comma-separated list from `.\lab.cmd destroy --dry-run`) | To remove a **single** VM: optionally run `.\lab.cmd down <vm>`, delete it from `vms.tfvars.json`, preview with `.\lab.cmd up --allow-destroy --dry-run`, verify the plan, then apply `.\lab.cmd up --allow-destroy` |
| `destroy` or `cleanup` refuses to delete a directory | Directory lacks the `.lab-guest` bootstrap marker (may have been repurposed) | Inspect the folder manually before removing anything |

## Recover a partially provisioned clone

If Terraform reports a clone bootstrap failure, capture its stderr and run `lab.cmd status` before retrying. Compare the registration, VMX path, and `seed.iso` for the affected guest. A failed new clone can retain the base image's `displayName`, making the valid base appear to have duplicate registrations.

Identify the real base by its prepared path. If the failure is confined to a newly created, powered-off workload VM, preserve a copy of its VMX and correct its display name. If bootstrap reports a missing VMDK, compare the VMX disk entry to the files in that clone directory. Correct the reference only when the actual disk is an independently verified match for that guest, with its descriptor and backing files intact. A failed fresh clone can have a self-contained disk with a generated suffix while the VMX still points at the original name.

Run `lab.cmd up --dry-run` after the repair. Check that the plan covers the affected bootstrap and preserves the base, controller and other workloads. Retry, then confirm the guest has a seed ISO and passes strict SSH, cloud-init, and sudo checks after boot.

## Check power and inventory after partial results

- If `down` returns a VMware API error after requesting a graceful shutdown, inspect live power with `lab.cmd status`. A guest can finish shutting down after the API call fails. Wait for the transition and retry only for guests still on after diagnosing the failure.
- After DHCP guests boot, inspect the inventory warnings and required groups even if `inventory` returns success. Require a current address and a successful named `check` for every required guest before `configure`. An inventory row alone does not prove readiness.
- If `configure` returns a failure with an empty recap, run an Ansible syntax check on a complete staged bundle. Include imported playbooks, task files, templates, and local assets relative to the entry point. Empty recap can indicate a parse or startup error before any guest tasks ran.

## Distributed Systems Playbook Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Ansible `become_user: postgres` fails on Ubuntu 24.04 (`Failed to set permissions on temporary files`) | Minimal Ubuntu 24.04 cloud image omits the `acl` package needed for unprivileged `become_user` | Use `become: true` with `sudo -u <service_user> ...` (or install `acl` first) |
| MySQL 8.0 Replica `Last_IO_Errno: 2003` (`Connection refused` to Primary `:3306`) despite `60-replication.cnf` setting `bind-address = 0.0.0.0` | `/etc/mysql/mysql.conf.d/` loads alphabetically; `mysqld.cnf` (`m > 6`) overrides `60-replication.cnf` back to `127.0.0.1` | Name the drop-in `zz-replication.cnf` (`z > m`) so it loads after `mysqld.cnf` |
| Apache tarball download stalls (>5 min) from `archive.apache.org` | `archive.apache.org` throttles large binary downloads (Hadoop/Spark/Kafka) | Use `https://dlcdn.apache.org/...` for current releases |
| Ansible `wait_for` (`8088`, `7077`, `8080`) or `uri` times out while YARN RM / Spark Master is running | Daemons bound to the Bridged LAN IP/hostname do not listen on `127.0.0.1` (`wait_for` default) | Set `host: "{{ ansible_host }}"` in `wait_for` and use `http://{{ ansible_host }}:...` in `uri` |
| Hadoop `configure` 2nd run reports `changed=1` on Worker | DataNode tightens `/data/hdfs/datanode` permissions to `0700` on start, drifting from `mode: "0755"` | Omit `mode` on `/data/hdfs/datanode` in the directory task |
| Kafka 4.x `kafka-storage.sh format --standalone` fails with `You cannot specify controller.quorum.voters and format the node with --standalone` | `--standalone` is for dynamic quorum (`controller.quorum.bootstrap.servers`) and conflicts with static `controller.quorum.voters` | Drop `--standalone` when `controller.quorum.voters` is set |
| Oracle 19c Data Guard RMAN duplication fails with `ORA-19602` (`NOARCHIVELOG`) or `ORA-01012`, or `sqlplus` fails with `SP2-0158` | `log_archive_dest_1` set before `SPFILE` restart for `db_unique_name`; `SHUTDOWN IMMEDIATE` on a `MOUNTED` DB triggers `ORA-01109` under `WHENEVER SQLERROR EXIT`; YAML `>-` folds `sqlplus` lines together | Restart to `MOUNT` with `WHENEVER SQLERROR CONTINUE` around `SHUTDOWN` before `ARCHIVELOG`/`log_archive_dest_*`, use `set -euo pipefail`, and use YAML literal `|` for `sqlplus` heredocs |
