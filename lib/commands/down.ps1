function Get-LabDownTimeout {
    $seconds = 120
    if ($env:LAB_DOWN_WAIT_SECONDS -and (-not [int]::TryParse($env:LAB_DOWN_WAIT_SECONDS, [ref]$seconds) -or $seconds -lt 1)) {
        Throw-LabError config_error 'LAB_DOWN_WAIT_SECONDS must be a positive integer.' 'Set a valid shutdown timeout.'
    }
    return $seconds
}

function Stop-LabVm {
    param($Config, $Credentials, $Vm, [switch]$Hard, [int]$TimeoutSeconds)
    if ($Hard) {
        $null = Set-LabVmrestPower $Config.vmrest_url $Credentials $Vm.id 'off'
    } else {
        $ip = Resolve-LabVmIp $Config $Credentials $Vm
        if (-not $ip) {
            Throw-LabError guest_not_ready "VM $($Vm.name) has no resolved address." 'Inspect the guest IP and SSH or review a hard shutdown preview.'
        }
        $null = Invoke-LabSsh $Config $Vm.name $ip 'sudo -n poweroff' -TimeoutSeconds 15
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ((Get-LabVmrestPower $Config.vmrest_url $Credentials $Vm.id) -eq 'poweredOff') { return $null }
        $remaining = $TimeoutSeconds - $watch.Elapsed.TotalSeconds
        if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int](1000 * [Math]::Min(5, $remaining))) }
    } while ($remaining -gt 0)
    Throw-LabError guest_not_ready "VM $($Vm.name) did not power off within the timeout." 'Inspect the guest and confirm its live power state.'
}

function Invoke-LabDown {
    param($Envelope, $Config, $Options)
    $vms = Get-LabManagedVms $Config
    $names = @(Get-LabVmSelection $vms $Options.names -All:$Options.all)
    $timeout = Get-LabDownTimeout
    $Envelope.data = @{ vms = @(); hard = $Options.hard }
    if (-not $names.Count) { return $null }
    $credentials = Get-LabCredentials $Config
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $credentials | Where-Object { $_ })
    foreach ($name in $names) {
        $vm = $vms[$name]
        $null = Get-LabMatchedRegistration $registered $vm
        $power = Get-LabVmrestPower $Config.vmrest_url $credentials $vm.id
        if ($power -notin 'poweredOn', 'poweredOff' -and -not $Options.hard) {
            Throw-LabError vm_power_unknown "VM $name is $power." 'Resume the guest or review a hard shutdown preview.'
        }
        $Envelope.data.vms += @{ name = $name; before = $power; power_state = $power }
    }
    if ($Options.dry_run) { return $null }
    foreach ($row in $Envelope.data.vms) {
        if ($row.before -eq 'poweredOff') { continue }
        $Envelope.changed = $true
        $null = Stop-LabVm $Config $credentials $vms[$row.name] -Hard:$Options.hard -TimeoutSeconds $timeout
        $row.power_state = 'poweredOff'
    }
    return $null
}
