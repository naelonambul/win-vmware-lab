function Get-LabNetworkEvidence {
    $warnings = [Collections.Generic.List[object]]::new()
    $adapters = @()
    $addresses = @()
    $bindings = @()
    try { $adapters = @(Get-NetAdapter -IncludeHidden) } catch {
        $warnings.Add(@{ code = 'network_adapters_unavailable'; message = 'Host network adapters could not be read.' })
    }
    try { $addresses = @(Get-NetIPAddress) } catch {
        $warnings.Add(@{ code = 'network_addresses_unavailable'; message = 'Host interface addresses could not be read.' })
    }
    $bindingsChecked = $false
    try {
        $bindings = @(Get-NetAdapterBinding -Name '*' -AllBindings -IncludeHidden | Where-Object {
            $_.ComponentID -eq 'vmware_bridge' -or $_.DisplayName -eq 'VMware Bridge Protocol'
        } | Select-Object -Property @('Name', 'InterfaceDescription', 'ComponentID', 'Enabled'))
        $bindingsChecked = $true
    } catch {
        $warnings.Add(@{ code = 'network_bindings_unavailable'; message = 'VMware Bridge Protocol bindings could not be read.' })
    }

    $hostAdapters = @(foreach ($adapter in $adapters) {
        [ordered]@{
            name = $adapter.Name
            description = $adapter.InterfaceDescription
            index = $adapter.ifIndex
            guid = [string]$adapter.InterfaceGuid
            physical = [bool]$adapter.HardwareInterface
            status = [string]$adapter.Status
            addresses = @($addresses | Where-Object InterfaceIndex -eq $adapter.ifIndex |
                Select-Object -Property @('IPAddress', 'PrefixLength', @{Name = 'AddressFamily'; Expression = { [string]$_.AddressFamily }}))
        }
    })

    $sources = [Collections.Generic.List[object]]::new()
    $networkIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $explicitTargets = [Collections.Generic.List[object]]::new()
    $registryChecked = $true
    $bridgeConfiguration = $false
    $serviceRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services'
    $registryRoots = @(
        'HKLM:\SOFTWARE\VMware, Inc.\VMnetLib'
        'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMnetLib'
        "$serviceRoot\VMnetBridge\Parameters"
        "$serviceRoot\VMnetDHCP\Parameters"
        "$serviceRoot\VMnetNat\Parameters"
    )
    foreach ($root in $registryRoots) {
        try {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            $keys = @(Get-Item -LiteralPath $root) + @(Get-ChildItem -LiteralPath $root -Recurse)
            foreach ($key in $keys) {
                $values = [ordered]@{}
                $ids = [Collections.Generic.List[string]]::new()
                if ($key.PSChildName -match '^VMnet\d+$') { $ids.Add($key.PSChildName.ToUpperInvariant()) }
                foreach ($name in $key.GetValueNames()) {
                    if ($name -notmatch '^(VMnet\d+|VMnet|VmnetName|VirtualNetwork|Bind|BridgeAdapter|BridgedTo|Subnet|SubnetMask|Netmask|IPAddress|Gateway|DhcpEnabled|NatEnabled|Type|HostAdapter|StartAddress|EndAddress)$') { continue }
                    $value = $key.GetValue($name)
                    if ($null -eq $value -or $value -is [byte[]]) { continue }
                    $values[$name] = $value
                    foreach ($match in [regex]::Matches(("$name " + ($value -join ' ')), '(?i)\bVMnet\d+\b')) {
                        $ids.Add($match.Value.ToUpperInvariant())
                    }
                }
                $keyPath = $key.Name
                if ($keyPath -match '(?i)\\VMnetBridge(?:\\|$)') { $bridgeConfiguration = $true }
                if ($keyPath -match '(?i)\\VMnetBridge\\Parameters\\Adapters\\(\{[a-f0-9-]+\})$') {
                    $adapterGuid = $Matches[1]
                    $vmnetValue = $values['VMnet']
                    if (($null -ne $vmnetValue -and [int]$vmnetValue -eq 0) -or
                        @($key.GetValueNames() | Where-Object { $_ -eq 'VMnet0' }).Count -gt 0) {
                        $explicitTargets.Add($adapterGuid)
                        $ids.Add('VMNET0')
                    }
                }
                if ('VMNET0' -in $ids) {
                    foreach ($field in 'BridgeAdapter', 'BridgedTo') {
                        if ($values[$field] -and $values[$field] -ne 'Automatic') { $explicitTargets.Add($values[$field]) }
                    }
                }
                foreach ($id in $ids) { [void]$networkIds.Add($id) }
                if ($ids.Count -gt 0 -or $values.Count -gt 0 -or $keyPath -match '\\VMnetBridge(?:\\|$)') {
                    $sources.Add([ordered]@{ kind = 'registry'; path = $keyPath; vmnets = @($ids.ToArray() | Sort-Object -Unique); settings = $values })
                }
            }
        } catch {
            $registryChecked = $false
            $warnings.Add(@{ code = 'network_registry_unavailable'; message = 'Some VMware network registry settings could not be read.' })
        }
    }

    if ($env:ProgramData) {
        $directory = Join-Path $env:ProgramData 'VMware'
        try {
            if (Test-Path -LiteralPath $directory -PathType Container) {
                foreach ($file in Get-ChildItem -LiteralPath $directory -File) {
                    if ($file.Name -notmatch '^(networking|netmap\.conf|vmnet[\w-]*\.conf)$') { continue }
                    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                    $settings = @(foreach ($line in [IO.File]::ReadLines($file.FullName)) {
                        if ($line -match '^\s*(?:answer\s+VNET_|VNET_|network\d+\.|\[host\]|device\s*=|subnet\s+|range\s+|option\s+(?:routers|domain-name-servers)\s+|(?:ip|netmask|gateway)\s*=|[#;]\s*(?:Virtual ethernet segment |.*\bVMnet\d+\b))') {
                            foreach ($match in [regex]::Matches($line, '(?i)\bV(?:MNET|NET_)(\d+)\b|\bVNET_(\d+)_')) {
                                $number = $match.Groups[1].Value + $match.Groups[2].Value
                                [void]$ids.Add("VMNET$number")
                            }
                            if ($line -notmatch '^\s*[#;]') { $line.Trim() }
                        }
                    })
                    if ($file.BaseName -match '(?i)^vmnet(?:nat|dhcp)?[-_]?(\d+)$') { [void]$ids.Add("VMNET$($Matches[1])") }
                    foreach ($id in $ids) { [void]$networkIds.Add($id) }
                    $component = 'network'
                    if ($file.Name -like 'vmnetnat*') { $component = 'nat' }
                    if ($file.Name -like 'vmnetdhcp*') { $component = 'dhcp' }
                    $sources.Add([ordered]@{
                        kind = 'file'; component = $component; path = $file.FullName
                        vmnets = @($ids | Sort-Object)
                        settings = $settings
                    })
                }
            }
        } catch {
            $warnings.Add(@{ code = 'network_files_unavailable'; message = 'Some VMware network configuration files could not be read.' })
        }
    }

    $vmnetAdapters = @($hostAdapters | Where-Object { "$($_.name) $($_.description)" -match '\bVMnet\d+\b' })
    foreach ($adapter in $vmnetAdapters) {
        if ("$($adapter.name) $($adapter.description)" -match '\bVMnet\d+\b') {
            [void]$networkIds.Add($Matches[0].ToUpperInvariant())
        }
    }
    if ($bridgeConfiguration -or $bindings.Count -gt 0) { [void]$networkIds.Add('VMNET0') }

    $candidates = @($hostAdapters | Where-Object {
        $adapter = $_
        $adapter.status -eq 'Up' -and @($bindings | Where-Object { $_.Enabled -and $_.Name -eq $adapter.name }).Count -gt 0
    })
    $targets = @($explicitTargets.ToArray() | Sort-Object -Unique)
    $mode = 'unknown'
    $target = $null
    $basis = $null
    if ($targets.Count -gt 0) {
        $mode = 'explicit'
        if ($registryChecked -and $bindingsChecked -and $targets.Count -eq 1) {
            $matching = @($candidates | Where-Object { $_.physical -and
                ($_.guid.Trim('{}') -eq ([string]$targets[0]).Trim('{}') -or $_.name -eq $targets[0] -or $_.description -eq $targets[0]) })
            if ($matching.Count -eq 1) {
                $target = $matching[0].name
                $basis = 'A configured target matches an active physical adapter with VMware Bridge Protocol enabled.'
            }
        }
    } elseif ($bridgeConfiguration -and $registryChecked) {
        $mode = 'automatic'
        if ($bindingsChecked -and $candidates.Count -eq 1 -and $candidates[0].physical) {
            $target = $candidates[0].name
            $basis = 'Inferred from the only active adapter with VMware Bridge Protocol enabled.'
        }
    }
    if (-not $target) {
        $warnings.Add(@{
            code = 'vmnet0_bridge_ambiguous'
            message = 'VMnet0 has no unambiguous active physical bridge target. Confirm the target in VMware Virtual Network Editor.'
        })
    }

    [ordered]@{
        vmnets = @(foreach ($id in ($networkIds | Sort-Object { [long]($_ -replace '^VMNET', '') })) {
            [ordered]@{
                name = 'VMnet' + $id.Substring(5)
                sources = @($sources | Where-Object { $id -in $_.vmnets } | ForEach-Object { $_.path })
                host_adapters = @($vmnetAdapters | Where-Object { "$($_.name) $($_.description)" -match "\b$id\b" })
            }
        })
        physical_adapters = @($hostAdapters | Where-Object physical)
        vmnet_adapters = $vmnetAdapters
        bridge_bindings = $bindings
        vmnet0_bridge = [ordered]@{
            mode = $mode
            resolved = [bool]$target
            target = $target
            basis = $basis
            configured_targets = $targets
            candidates = $candidates
        }
        configuration_sources = $sources.ToArray()
        warnings = $warnings.ToArray()
    }
}
