function Invoke-LabDestroyPlan {
    param($Envelope, $Config, $Credentials, $Managed, [switch]$DryRun, [switch]$Targeted, [switch]$WriteJournal)
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    foreach ($vm in $Managed.psbase.Values) {
        $null = Get-LabMatchedRegistration $registered $vm -AllowMissing
        Assert-LabSecretsPath $vm.path
    }
    $targets = @(if ($Targeted) {
        foreach ($name in $Managed.psbase.Keys) {
            foreach ($address in 'vmworkstation_vm.workload', 'terraform_data.base', 'terraform_data.bootstrap') {
                '{0}["{1}"]' -f $address, $name
            }
        }
    })
    $scratch = New-LabPrivateScratch $Config.private_dir
    try {
        $variables = Get-LabTerraformVariables $Config @{} @{} @{} @()
        $plan = Invoke-LabTerraformPlan $Config $Credentials $variables $scratch -Destroy -Targets $targets
        $Envelope.data.plan = $plan.summary
        foreach ($change in $plan.document.resource_changes) {
            $action = $change.change.actions -join ','
            if ($action -eq 'no-op') { continue }
            if ($action -ne 'delete' -or $change.index -notin @($Managed.psbase.Keys) -or $change.module_address -or
                ($change.type -eq 'vmworkstation_vm' -and ($change.name -ne 'workload' -or $change.change.before.id -ne $Managed[$change.index].id)) -or
                ($change.type -eq 'terraform_data' -and $change.name -notin 'base', 'bootstrap') -or
                $change.type -notin 'vmworkstation_vm', 'terraform_data') {
                Throw-LabError plan_destroy_refused 'Terraform would change a resource outside the authorized workload set.' 'Inspect the Terraform state and deletion plan.'
            }
        }
        if ($DryRun) { return $null }
        $Envelope.changed = $true
        if ($WriteJournal) { $null = Write-LabCleanupJournal $Config @($Managed.psbase.Values) 'destroy' }
        $path = Get-LabTerraformStatePath $Config
        $null = Invoke-LabTerraform $Config $Credentials @('apply', '-no-color', '-input=false', '-parallelism=1', "-state=$path", $plan.path)
    } finally { [IO.Directory]::Delete($scratch, $true) }
    return $null
}

function Invoke-LabDestroy {
    param($Envelope, $Config, $Options)
    $managed = Get-LabManagedVms $Config
    $names = @($managed.psbase.Keys | Sort-Object)
    $Envelope.data = [ordered]@{ vms = $names }
    if ($null -ne $Options.confirm) {
        $supplied = @($Options.confirm.Split(','))
        $difference = @($supplied | Where-Object { -not $_ -or -not ($names -ccontains $_) })
        if ($difference.Count -or $names.Count -ne $supplied.Count -or
            @($supplied | Sort-Object -Unique).Count -ne $supplied.Count) {
            Throw-LabError usage_error 'Confirmation must match the complete managed VM name set.' 'Use the exact comma-separated names from lab destroy --dry-run.'
        }
    } elseif ($names.Count -and -not $Options.dry_run) {
        Throw-LabError usage_error 'Destroy requires --confirm=<names>.' 'Review lab destroy --dry-run and include the complete VM name set.'
    }
    if (-not $names.Count) { return $null }
    $credentials = Get-LabCredentials $Config
    if (-not $Options.dry_run -and (Read-LabCleanupJournal $Config)) {
        Throw-LabError runtime_error 'A previous operation has pending cleanup.' 'Run lab cleanup first.'
    }
    $null = Invoke-LabDestroyPlan $Envelope $Config $credentials $managed -DryRun:$Options.dry_run -WriteJournal:(-not $Options.dry_run)
    if (-not $Options.dry_run) { $null = Complete-LabCleanup $Envelope $Config $credentials }
    return $null
}
