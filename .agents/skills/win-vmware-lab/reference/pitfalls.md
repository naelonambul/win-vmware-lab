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
| `Host key verification failed` / `REMOTE HOST IDENTIFICATION HAS CHANGED` | Address answered with a key different from the pre-generated clone key pinned in `<private_dir>\known_hosts` (e.g., IP collision on Bridged LAN) | Check `.\lab.cmd status`, static IP plan, and ARP table (`Get-NetNeighbor`). Never disable `StrictHostKeyChecking` or overwrite the pin blindly |
| `ip_unresolved` right after `up` | Guest is still finishing boot/DHCP | Wait a few seconds or use `.\lab.cmd check --peer <static-ip>:22 --wait 90` before `.\lab.cmd check` |
| `vmnet0_bridge_ambiguous` warning in `.\lab.cmd network` | `VMnet0` is in `Automatic` mode (`VMnet = -1`) with multiple active adapters (VPN/virtual NICs) | Pin `VMnet0` to the physical LAN NIC in VMware Virtual Network Editor (`VMnet = 0`) and rerun `.\lab.cmd network` |
| `config_change_requires_off` (exit 5) | Hardware edit or VM replacement attempted while VM is powered on | Run `.\lab.cmd down <vm>`, verify `poweredOff`, then rerun `.\lab.cmd up` |
| `plan_destroy_refused` (exit 5) | Plan deletes or replaces a workload VM without `--allow-destroy` | Review `.\lab.cmd up --allow-destroy --dry-run` first and confirm with the user before applying |
| `destroy` or `cleanup` refuses to delete a directory | Directory lacks the `.lab-guest` bootstrap marker (may have been repurposed) | Inspect the folder manually before removing anything |
