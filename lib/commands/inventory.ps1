function Get-LabRunningWorkloads {
    param($Envelope, $Config, $Credentials, $Managed, [string[]]$Names)
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    $rows = @(foreach ($name in $Names) {
        $vm = $Managed[$name]
        $null = Get-LabMatchedRegistration $registered $vm
        $power = Get-LabVmrestPower $Config.vmrest_url $Credentials $vm.id
        if ($power -ne 'poweredOn') { continue }
        $ip = Resolve-LabVmIp $Config $Credentials $vm
        if (-not $ip) {
            $Envelope.warnings += @{ code = 'ip_unresolved'; message = 'The running guest address could not be resolved.'; vm = $name }
        }
        $groups = @((@('lab') + @($vm.groups)) | Sort-Object -Unique)
        [ordered]@{ name = $name; ip = $ip; user = 'lab'; groups = $groups; image = $vm.image; network = $vm.network }
    })
    return ,$rows
}

function ConvertTo-LabAnsibleInventory {
    param([object[]]$Hosts, [string]$IdentityFile, [string]$KnownHostsFile)
    $inventory = @{ all = @{ children = @('lab') }; lab = @{ hosts = @() }; _meta = @{ hostvars = @{} } }
    foreach ($vm in $Hosts) {
        if (-not $vm.ip) { continue }
        $argsForSsh = '-o BatchMode=yes -o StrictHostKeyChecking=yes -o GlobalKnownHostsFile=none ' +
            '-o IdentitiesOnly=yes -o HostKeyAlgorithms=ssh-ed25519 -o HostKeyAlias=' + $vm.name +
            ' -o UserKnownHostsFile="' + $KnownHostsFile + '"'
        $inventory._meta.hostvars[$vm.name] = @{
            ansible_host = $vm.ip
            ansible_user = 'lab'
            ansible_ssh_private_key_file = $IdentityFile
            ansible_ssh_common_args = $argsForSsh
        }
        foreach ($group in $vm.groups) {
            if (-not $inventory.ContainsKey($group)) {
                $inventory[$group] = @{ hosts = @() }
                $inventory.all.children += $group
            }
            $inventory[$group].hosts += $vm.name
        }
    }
    return $inventory
}

function Invoke-LabInventory {
    param($Envelope, $Config, $Options)
    $managed = Get-LabManagedVms $Config
    $rows = @()
    if ($managed.psbase.Count) {
        $credentials = Get-LabCredentials $Config
        $rows = Get-LabRunningWorkloads $Envelope $Config $credentials $managed @($managed.psbase.Keys | Sort-Object)
    }
    $Envelope.data = @{ hosts = $rows }
    if ($Options.format -eq 'ansible') {
        $Envelope.data.ansible = ConvertTo-LabAnsibleInventory $rows (Join-Path $Config.private_dir 'id_ed25519') (Join-Path $Config.private_dir 'known_hosts')
    }
    return $null
}
