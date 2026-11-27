# Read VMware Networks Before `setup` or `up`

Run `.\lab.cmd network` on each Windows host before `setup` or **any** `up`. It is strictly read-only and requires no `vmrest`, credentials, lock, elevation, or Terraform init. Keep host-specific evidence in private notes, never in this public repository.

## What to Verify

1. **Bridged `VMnet0` target (`vmnet0_bridge`)**:
   - Inspect `HKLM\SYSTEM\CurrentControlSet\Services\VMnetBridge\Parameters\Adapters\{GUID}` (as well as `VMnet0`-named values and `BridgeAdapter`/`BridgedTo` settings):
     - An explicit target (such as `VMnet = 0` on an adapter subkey) sets `mode: "explicit"`, and `resolved: true` when it matches a single active physical NIC with `vmware_bridge` enabled.
     - Readable bridge configuration with no explicit targets sets `mode: "automatic"`. When multiple active adapters have `vmware_bridge` enabled (e.g., VPN TAP/DCO, virtual Ethernet, Wi-Fi + Ethernet), `resolved` is `false` and `vmnet0_bridge_ambiguous` is emitted.
   - Bridge bindings (`vmware_bridge`) identify **candidates**, not proof of which adapter Automatic will pick. Never toggle bindings or reset VMware networks to guess.
   - If `vmnet0_bridge.resolved` is `false`, `setup` and `up` block whenever `VMnet0` is requested; show the fresh evidence to the user and ask them to explicitly bind `VMnet0` to the physical LAN NIC in VMware Virtual Network Editor before retrying.
2. **All VMnets (`VMnet0`..`VMnet19`)**:
   - Record `C:\ProgramData\VMware\netmap.conf`, `vmnetdhcp.conf`, `vmnetnat.conf`, registry keys under `HKLM\SOFTWARE\VMware, Inc.\VMnetLib\VMnetConfig`, and host `VMnet` adapters via `Get-NetAdapter` / `Get-NetIPAddress`.
   - A VMnet number does not guarantee its role on a customized host; always verify from fresh evidence.

## Read-Only Fallback Commands (When `lab.cmd` Cannot Run)

```powershell
.\windows\setup.cmd Network
```

Or collect directly without elevation:

```powershell
Get-Content "$env:ProgramData\VMware\netmap.conf"
reg.exe query "HKLM\SOFTWARE\VMware, Inc.\VMnetLib\VMnetConfig" /s /reg:64
reg.exe query "HKLM\SYSTEM\CurrentControlSet\Services\VMnetBridge\Parameters\Adapters" /s /reg:64
Get-NetAdapter -IncludeHidden | Select-Object Name,InterfaceDescription,Status,HardwareInterface
Get-NetIPAddress -AddressFamily IPv4
Get-NetAdapterBinding -Name '*' -AllBindings -IncludeHidden | Where-Object ComponentID -eq 'vmware_bridge'
```

## Network Mismatch Handling (`network_vnet_mismatch`, exit 5)

- `VMnet0` maps to `ethernet0.connectionType = "bridged"` (no `ethernet0.vnet`). `VMnet1`–`VMnet19` map to `ethernet0.connectionType = "custom"` + `ethernet0.vnet = "VMnetN"`.
- If an existing workload clone's `.vmx` is missing `ethernet0.present = "TRUE"` or its wiring disagrees with its declared network, `lab up` refuses with `network_vnet_mismatch` (exit 5). `down`, `status`, `network`, and `destroy` remain available.
- Never bypass the gate or edit a running VM's `.vmx`:
  1. Power the VM off via `.\lab.cmd down <vm>` and verify `poweredOff` in `.\lab.cmd status`.
  2. Back up the `.vmx` outside git, ensure `ethernet0.present = "TRUE"`, update only `ethernet0.connectionType` / `ethernet0.vnet` (or revert `lab.json`/`vms.tfvars.json`), and preserve MAC/UUID entries.
  3. Recheck with `.\lab.cmd status` and `.\lab.cmd network` before booting.
