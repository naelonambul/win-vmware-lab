function Write-LabCloudInit {
    param([string]$Directory, [string]$Name, [string]$InstanceId, [string]$PublicKey,
        [string]$HostPrivateKey, [string]$HostPublicKey, [string]$Ip, [string]$Gateway,
        [string[]]$Dns, [string]$Mac, [switch]$InstallAnsible, [switch]$OracleModules)

    $privateLines = ($HostPrivateKey.Trim() -split '\r?\n' | ForEach-Object { '    ' + $_ }) -join "`n"
    # JSON strings and arrays are valid scalars and flow collections in YAML.
    $userData = @"
#cloud-config
hostname: $Name
preserve_hostname: false
users:
  - name: lab
    shell: /bin/bash
    lock_passwd: true
    sudo: 'ALL=(ALL) NOPASSWD:ALL'
    ssh_authorized_keys:
      - $(ConvertTo-LabJson -Value $PublicKey)
ssh_pwauth: false
ssh_deletekeys: true
ssh_genkeytypes:
  - ed25519
ssh_keys:
  ed25519_private: |
$privateLines
  ed25519_public: $(ConvertTo-LabJson -Value $HostPublicKey)
"@
    if ($InstallAnsible) {
        $userData += "`npackage_update: true`npackages:`n  - python3`n  - ansible-core"
    }
    if ($OracleModules) {
        # The pinned Oracle image omits vmxnet3 from its minimal kernel package.
        $userData += "`n" + @'
bootcmd:
  - |
    set -eu
    if ! modinfo vmxnet3 >/dev/null 2>&1; then
      mnt=$(mktemp -d /run/lab-seed.XXXXXX)
      trap 'umount "$mnt"; rmdir "$mnt"' EXIT
      mount -o ro LABEL=cidata "$mnt"
      rpm -ivh "$mnt/kernel-uek-modules.rpm"
    fi
    modprobe vmxnet3
    udevadm settle
    nmcli connection reload
'@
    }
    $match = 'name: "e*"'
    if ($Mac) { $match = "macaddress: $(ConvertTo-LabJson -Value $Mac.ToLowerInvariant())" }
    $network = "version: 2`nethernets:`n  labnic:`n    match:`n      $match`n"
    if ($Ip) {
        $network += "    dhcp4: false`n    dhcp6: false`n    addresses: $(ConvertTo-LabJson -Value @($Ip))`n"
        if ($Gateway) {
            $route = '0.0.0.0/0'
            if ($Gateway.Contains(':')) { $route = '::/0' }
            $network += "    routes:`n      - to: $(ConvertTo-LabJson -Value $route)`n        via: $(ConvertTo-LabJson -Value $Gateway)`n"
        }
        if ($Dns.Count) { $network += "    nameservers:`n      addresses: $(ConvertTo-LabJson -Value @($Dns))`n" }
    } else {
        $network += "    dhcp4: true`n"
    }

    Write-LabUtf8File (Join-Path $Directory 'user-data') ($userData + "`n")
    Write-LabUtf8File (Join-Path $Directory 'meta-data') "instance-id: $InstanceId`nlocal-hostname: $Name`n"
    Write-LabUtf8File (Join-Path $Directory 'network-config') $network
    return
}
