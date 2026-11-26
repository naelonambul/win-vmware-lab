function Invoke-LabReadinessChecks {
    param($Envelope, $Config, [object[]]$Rows)
    $results = @(foreach ($row in $Rows) { Test-LabGuestReady $Config $row.name $row.ip })
    $Envelope.data.vms = $results
    if (@($results | Where-Object { -not $_.ready }).Count) {
        Throw-LabError guest_not_ready 'One or more guests are not ready.' 'Review the per-VM results and inspect guest networking, host keys, cloud-init, and sudo.'
    }
    return $null
}

function Invoke-LabCheck {
    param($Envelope, $Config, $Options)
    $managed = Get-LabManagedVms $Config
    $names = @(Get-LabVmSelection $managed $Options.names -All:($Options.names.Count -eq 0))
    $rows = @()
    if ($names.Count) {
        $credentials = Get-LabCredentials $Config
        $rows = Get-LabRunningWorkloads $Envelope $Config $credentials $managed $names
    }
    $Envelope.data = @{ vms = @(); skipped = @($names | Where-Object { $_ -notin @($rows | ForEach-Object { $_.name }) }) }
    $null = Invoke-LabReadinessChecks $Envelope $Config $rows
    return $null
}
