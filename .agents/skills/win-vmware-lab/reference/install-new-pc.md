# New Windows PC Setup Playbook (win-vmware-lab)

Use this playbook to prepare a new headless Windows PC/laptop as a `win-vmware-lab` host (Windows PowerShell 5.1 + Windows OpenSSH Server + VMware Workstation Pro + `vmrest` + Terraform `1.10+` + dedicated Linux Ansible controller VM `lab-controller`). Read the full document before making host changes.

## Execution Rules

- **Inspect first, preserve existing state.** Reuse compatible installations. Never reset VMware networks, overwrite Terraform state, or delete unrelated VMs.
- **Ask before host mutations.** `windows\setup.cmd Status` and `Network` are read-only (no elevation). `windows\setup.cmd Install` and `Remove` mutate host services, firewall, boot tasks, and power policy — require elevation and explicit user approval.
- **Secrets stay private.** Never print, log, or commit `lab.json`, `vms.tfvars.json`, `secrets.env`/`.env`, SSH private keys, or Terraform state. Users enter `vmrest` credentials interactively in their own terminal.
- **Restart handling.** If `OpenSSH.Server` or VMware Workstation installation requires a Windows restart, reboot cleanly and rerun `.\windows\setup.cmd Install` after reconnecting.

## Installation Order (and Why It Matters)

Follow this order on a new Windows PC:
1. **VMware Workstation Pro** — manual install required (Broadcom portal login & trade-compliance screening). Must exist on disk before `windows\setup.cmd Install` because `Install` verifies local `vmrest.exe` to register the S4U boot task.
2. **Bridged network check (`.\lab.cmd network`)** — confirm `VMnet0` resolves to the active physical LAN NIC before creating any bases or VMs.
3. **OpenSSH Server, firewall, `vmrest` boot task, AC power (`.\windows\setup.cmd Install`, elevated)** — `setup.cmd` wraps `setup.ps1` with `-ExecutionPolicy Bypass` for that run only.
4. **`vmrest` account (`vmrest.exe -C` + `.\lab.cmd account`)** — keep the API credentials in the restricted secrets file (or run `.\lab.cmd account --lock` if `secrets_acl_broad` warns).
5. **Terraform (`1.10+`)** — install into Machine `PATH`.
6. **Base VM & `lab-controller` (`.\lab.cmd setup`)** — supported images: `ubuntu-24.04` (default, OVA + SHA256), `ubuntu-22.04` (OVA + SHA256), `debian-13` (tar.xz + SHA512 over HTTPS, unsigned), `oraclelinux-8` (pinned SHA256 VMDK + `kernel-uek-modules` RPM for `vmxnet3`), `oraclelinux-9` (pinned SHA256 VMDK with built-in UEK R8 `vmxnet3`). Guests only need `cloud-init`, SSH, `sudo`, and `python3` (fixed user `lab`; VMware Tools optional).

---

## 1. Discover the Machine (Read-Only)

In Windows PowerShell 5.1:

```powershell
Get-ComputerInfo | Select-Object WindowsProductName,WindowsVersion,OsBuildNumber,OsArchitecture,CsTotalPhysicalMemory
Get-CimInstance Win32_Processor | Select-Object Name,VirtualizationFirmwareEnabled
Get-NetIPAddress -AddressFamily IPv4
Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 22,8697
```

Confirm:
- **Architecture**: x64 Windows host (target Linux cloud images are `amd64`).
- **Disk & VM root**: Check VMware Workstation's default VM location (`Edit > Preferences > Workspace`, stored as `prefvmx.defaultVMPath` in `%APPDATA%\VMware\preferences.ini`, default `%USERPROFILE%\Documents\Virtual Machines`). `vmrest` clones into Workstation's default VM location, so `lab.json`'s `vm_root` **must match it**.
- **Antivirus / Controlled folder access**: If antivirus blocks git/downloads under `%USERPROFILE%`, place the repository outside the profile (for example `C:\win-vmware-lab`) and point Workstation's default VM location + `lab.json` `vm_root` to a non-blocked folder, then restart `vmrest`.

---

## 2. Install VMware Workstation Pro & Check Bridged Network

Install VMware Workstation **before** `windows\setup.cmd Install` (`Install` requires a local `vmrest.exe`):
1. Download VMware Workstation Pro from the official Broadcom portal (user completes Broadcom login/terms), verify the installer's Authenticode signature, and install while keeping existing VMs and networks intact.
2. Clone the repository and run read-only network inspection:
   ```powershell
   git clone https://github.com/naelonambul/win-vmware-lab.git
   cd win-vmware-lab
   .\lab.cmd network
   ```
3. See [network.md](network.md) for the full evidence checklist. Confirm `vmnet0_bridge.resolved` is `true` and maps to the active physical NIC. If `VMnet0` is `Automatic` with multiple active adapters (e.g., VPN/virtual NICs), pin `VMnet0` to the physical NIC in VMware Virtual Network Editor (view/pin only; never reset VMware networks).

---

## 3. Windows OpenSSH Server, Firewall, `vmrest` Boot Task & AC Power (`windows\setup.cmd Install`)

Run the read-only host check first:

```powershell
.\windows\setup.cmd Status -Json
```

With user authorization, run in an **elevated** PowerShell terminal **under the Windows account that owns VMware / `vmrest -C`**:

```powershell
.\windows\setup.cmd Install
# Optional flags: -AllowedRemoteAddress <management-subnet-cidr> -VmrestPath "..." -IncludeBattery -SkipPower
```

What `Install` configures (`Remove` removes only the managed task and managed firewall rule, restoring the stock SSH rule if disabled):
1. **OpenSSH Server**: Installs `OpenSSH.Server~~~~0.0.1.0` if missing (if a restart is needed, reboot and rerun `Install`), sets `sshd` startup to `Automatic`, and starts `sshd`.
2. **SSH Firewall**: Creates `WinVmwareLab-OpenSSH-In-TCP` scoped to the default-route LAN subnet (or `-AllowedRemoteAddress`) and disables the broad stock `OpenSSH-Server-In-TCP` rule.
3. **SSH Public Keys**:
   - If the target Windows user is in the **Administrators** group (typical on personal Windows PCs), Windows OpenSSH reads **`%ProgramData%\ssh\administrators_authorized_keys`** (ignoring `%USERPROFILE%\.ssh\authorized_keys` under default `sshd_config`).
   - Create the file (elevated), then rerun `.\windows\setup.cmd Install` so it clears all explicit/inherited ACEs, grants Full Control only to `SYSTEM` and `Administrators` by SID, and sets `Administrators` as owner. (Avoid plain `icacls /inheritance:r /grant`, which leaves existing explicit ACEs intact.)
   - For standard (non-admin) accounts, place the key in `%USERPROFILE%\.ssh\authorized_keys`.
4. **Recommended SSH Default Shell (PowerShell 5.1)**:
   ```powershell
   New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force
   Restart-Service sshd
   ```
5. **Keep the PC Awake**: Disables AC sleep and hibernate timeouts (display-off is harmless; use `-IncludeBattery` for laptops on battery or `-SkipPower` to skip).
6. **`vmrest` Boot Task**: Registers `VMware vmrest API` (`AtStartup`, `S4U` no-logon execution, no time limit, restart 5×1 min). Start the task (`Start-ScheduledTask -TaskName 'VMware vmrest API'`) or reboot before verifying `vmrest` reachability.
7. **External SSH Verification**: From another PC on the LAN, verify key-based SSH login (`ssh -o BatchMode=yes <user>@<host> "hostname; whoami"`), comparing the ED25519 host key fingerprint before accepting.

---

## 4. Configure `vmrest` API & Boot-Time Auto-Start (No Logon)

`vmrest` has its own HTTP Basic Auth account, separate from Windows and Linux guest accounts:
1. In an interactive terminal as the target Windows user, run `vmrest.exe -C` to set the `vmrest` API username and password (stored in `vmrest.cfg` in that user's profile; password is not stored readably).
2. If using a custom `secrets_file` (such as `%USERPROFILE%\.env`), set it in `lab.json` first. Then store the scripts' copy of the account by having the user run:
   ```powershell
   .\lab.cmd account
   ```
   - Never type credentials on the user's behalf.
   - Windows Credential Manager does **not** work here: it stays locked in no-logon S4U boot sessions.
   - If `.\lab.cmd status` warns `secrets_acl_broad` (inherited or extra principals can read the secrets file), tighten the ACL without touching file contents via:
     ```powershell
     .\lab.cmd account --lock
     ```
3. `windows\setup.cmd Install` registers Scheduled Task **`VMware vmrest API`** with a **Boot trigger** (`AtStartup`), **S4U** (runs without any user logged on), no execution time limit, and restart 5 times at 1-minute intervals. A logon-only trigger is not acceptable for unattended operation.
4. Keep `vmrest` bound to loopback (`http://127.0.0.1:8697/api`). Never expose Basic-auth HTTP `vmrest` to the LAN.

---

## 5. Install Windows Native Terraform (`1.10+`)

Download the official HashiCorp Windows `amd64` release ZIP and `SHA256SUMS`, verify the SHA256 hash, extract `terraform.exe` to `C:\Program Files\Terraform\`, and append `C:\Program Files\Terraform` to the **Machine** `PATH` (so non-interactive SSH sessions find it):

```powershell
terraform.exe version
```

Other required tools (`tar.exe`, `curl.exe`, `ssh.exe`, `ssh-keygen.exe`, `scp.exe`, `IMAPI2FS` COM for Seed ISO creation, and VMware's `vmware-vdiskmanager.exe`) are already built into Windows 11 and VMware Workstation.

---

## 6. Initialize `lab.json`, Base VM, and `lab-controller`

1. Copy `lab.example.json` to `lab.json` (gitignored) and adjust `vm_root`, `secrets_file`, `default_network`, or `default_image` if needed.
2. Run preflight checks and require exit `0`:
   ```powershell
   .\lab.cmd network
   .\lab.cmd status
   ```
3. Prepare the unbooted Linux base VM (`ubuntu-24.04-base`) and dedicated Ansible controller VM (`lab-controller`):
   ```powershell
   .\lab.cmd setup
   ```
   Do not boot or manually customize the base VM.

---

## 7. Acceptance Checklist (Fresh Evidence Required)

- [ ] `.\lab.cmd network` exits `0` with `vmnet0_bridge.resolved: true` on the intended physical NIC
- [ ] `.\windows\setup.cmd Status -Json` exits `0` (`sshd` Running/Automatic, `VMware vmrest API` S4U Boot task Running, AC sleep/hibernate `0`)
- [ ] `.\lab.cmd status` exits `0` (`vmrest` unauthenticated `401`, authenticated `200`, `terraform` found)
- [ ] `.\lab.cmd setup` exits `0` (`ubuntu-24.04-base` + `lab-controller` ready with `ansible-playbook`)
- [ ] Disposable test VM (create `vms.tfvars.json` in the checkout root with an isolated `private_dir` for Terraform state): `up --dry-run` → `up --all` → `check` → `configure` (run 1 & run 2 idempotent `changed=0 failed=0`) → `down --all` (`poweredOff` via API) → `destroy --confirm=<all-managed-names>` (VMX/VMDK/ISO/dir removed; base, `lab-controller`, unrelated VMs untouched) → `status` exit `0`
- [ ] **No-logon reboot check**: After a real Windows reboot with nobody logged on (`quser` reports no users), remote SSH login succeeds and `.\lab.cmd status` exits `0`
