function Invoke-LabUp {
    param($Envelope, $Config, $Options)
    if (-not $Options.dry_run -and (Read-LabCleanupJournal $Config)) {
        Throw-LabError runtime_error 'A previous operation has pending cleanup.' 'Run lab cleanup before applying further changes.'
    }
    $vms = Get-LabVmDeclarations $Config
    $selected = @(Get-LabVmSelection $vms $Options.names -All:$Options.all)
    $Envelope.data = [ordered]@{ selected = $selected }
    $credentials = Get-LabCredentials $Config
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $credentials | Where-Object { $_ })
    $managed = Get-LabManagedVms $Config
    $bases = @{}
    $states = @{}
    $live = @{}
    $powerMap = @{ poweredOff = 'off'; poweredOn = 'on'; suspended = 'suspend'; paused = 'pause' }
    $networks = @(foreach ($name in $vms.psbase.Keys) {
        $vm = $vms[$name]
        $image = $vm.image
        if (-not $image) { $image = $Config.default_image }
        if (-not $bases.ContainsKey($image)) {
            $bases[$image] = Get-LabBaseRegistration $Config $registered $image
            $null = Assert-LabVmOff $Config $credentials $bases[$image].id $bases[$image].name
        }
        if (-not $managed.ContainsKey($name)) {
            $path = Get-LabExpectedVmx $Config $name
            $conflict = @($registered | Where-Object {
                (Test-LabSamePath $_.path $path) -or [IO.Path]::GetFileNameWithoutExtension($_.path) -eq $name
            })
            if ($conflict.Count -or [IO.Directory]::Exists([IO.Path]::GetDirectoryName($path))) {
                Throw-LabError config_error "An unmanaged VM or directory uses '$name'." 'Inspect existing VM registrations and files before retrying.'
            }
        }
        $vm.network
    })
    $null = Assert-LabNetwork $Envelope $networks
    foreach ($name in $managed.psbase.Keys) {
        $vm = $managed[$name]
        $registration = Get-LabMatchedRegistration $registered $vm -AllowMissing
        if (-not $registration) {
            if ([IO.Directory]::Exists([IO.Path]::GetDirectoryName($vm.path)) -and $vms.ContainsKey($name)) {
                Throw-LabError config_error "Workload $name has files without a matching registration." 'Inspect the VMX and vmrest before retrying.'
            }
            continue
        }
        try { $power = Get-LabVmrestPower $Config.vmrest_url $credentials $vm.id } catch {
            Throw-LabError vm_power_unknown "Cannot verify power for $name." 'Run lab status and correct the VM registration or power state.'
        }
        $live[$name] = $power
        $states[$name] = $powerMap[$power]
        if ($vms.ContainsKey($name)) {
            Assert-LabSecretsPath $vm.path
            $vmx = Read-LabVmx $vm.path
            if ($power -ne 'poweredOff' -and
                (($vmx['numvcpus'] -and [int]$vmx['numvcpus'] -ne $vms[$name].processors) -or
                ($vmx['memsize'] -and [int]$vmx['memsize'] -ne $vms[$name].memory_mb))) {
                Throw-LabError config_change_requires_off "Hardware changes require $name to be off." 'Run lab down for the affected VM before retrying.'
            }
            $nic = Get-LabVmxNetworkSummary $vm.path
            $expected = $vms[$name].network
            $type = 'custom'
            if ($expected -eq 'VMnet0') { $type = 'bridged' }
            if (-not $nic.present -or $nic.vnet -ne $expected -or $nic.connection_type -ne $type) {
                $Envelope.data.mismatch = @{ vm = $name; expected = $expected; actual = $nic }
                Throw-LabError network_vnet_mismatch "VM $name has a different VMX network." 'Power it off and correct the offline VMX to match the declaration.'
            }
        }
    }

    $scratch = New-LabPrivateScratch $Config.private_dir
    try {
        $variables = Get-LabTerraformVariables $Config $vms $bases $states @()
        $plan = Invoke-LabUpTerraformPlan $Config $credentials $variables $scratch
        $offlineReplacements = @($plan.summary.replace | Where-Object { $states[$_] -and $states[$_] -ne 'off' })
        if ($offlineReplacements.Count) {
            foreach ($name in $offlineReplacements) { $states[$name] = 'off' }
            $plan = Invoke-LabUpTerraformPlan $Config $credentials $variables $scratch
        }
        $Envelope.data.plan = $plan.summary
        $Envelope.data.power_on = @($selected | Where-Object { $live[$_] -ne 'poweredOn' -or $_ -in $plan.summary.replace })
        foreach ($change in $plan.document.resource_changes) {
            $action = $change.change.actions -join ','
            if ($action -eq 'no-op') { continue }
            $name = $change.index
            if ($name -notin (@($managed.psbase.Keys) + @($vms.psbase.Keys)) -or $change.module_address -or
                ($change.type -eq 'vmworkstation_vm' -and $change.name -ne 'workload') -or
                ($change.type -eq 'terraform_data' -and $change.name -notin 'base', 'bootstrap') -or
                $change.type -notin 'vmworkstation_vm', 'terraform_data') {
                Throw-LabError plan_destroy_refused 'Terraform would change a resource outside managed workloads.' 'Inspect the Terraform state and plan.'
            }
            if ($live[$name] -and $live[$name] -ne 'poweredOff' -and
                $name -notin $plan.summary.delete -and $name -notin $plan.summary.replace) {
                Throw-LabError config_change_requires_off "Planned configuration changes require $name to be off." 'Run lab down for the affected VM and review the plan again.'
            }
        }
        if (($plan.summary.delete.Count -or $plan.summary.replace.Count) -and -not $Options.allow_destroy) {
            Throw-LabError plan_destroy_refused 'The plan would delete or replace a workload VM.' 'Review the plan, then use --allow-destroy to approve the change.'
        }
        if ($Options.dry_run) { return $null }
        foreach ($name in $live.psbase.Keys) {
            if ((Get-LabVmrestPower $Config.vmrest_url $credentials $managed[$name].id) -ne $live[$name]) {
                Throw-LabError vm_power_unknown "Power changed during planning for $name." 'Inspect live state and rerun the command.'
            }
        }
        foreach ($change in $plan.document.resource_changes) {
            if ($change.type -ne 'vmworkstation_vm' -or ($change.change.actions -join ',') -ne 'update') { continue }
            $before = $change.change.before
            $after = $change.change.after
            if ($before.processors -eq $after.processors -and $before.memory -eq $after.memory) { continue }
            # The 1.x provider starts a VM after an in-place hardware update. Apply the
            # approved hardware values offline before it reconciles the saved plan.
            $Envelope.changed = $true
            $null = Set-LabVmrestHardware $Config $credentials $managed[$change.index] $after.processors $after.memory
        }
        $deleted = @(foreach ($name in $plan.summary.delete) { $managed[$name] })
        $apply = @($plan.document.resource_changes | Where-Object { ($_.change.actions -join ',') -ne 'no-op' })
        $outputChange = ($plan.document.output_changes.vms.actions -join ',') -notin '', 'no-op'
        if ($apply.Count -or $outputChange) {
            if ($plan.summary.create.Count -or $plan.summary.replace.Count) {
                if (-not [IO.File]::Exists((Join-Path $Config.private_dir 'id_ed25519.pub'))) {
                    Throw-LabError config_error 'The lab SSH keypair is missing.' 'Run lab setup before creating workload VMs.'
                }
            }
            if ($deleted.Count) { $null = Write-LabCleanupJournal $Config $deleted 'up' }
            $Envelope.changed = $true
            $statePath = Get-LabTerraformStatePath $Config
            $null = Invoke-LabTerraform $Config $credentials @('apply', '-no-color', '-input=false', '-parallelism=1', "-state=$statePath", $plan.path)
            if ($deleted.Count) { $null = Complete-LabCleanup $Envelope $Config $credentials }
        }
        $current = Get-LabManagedVms $Config
        $states = @{}
        $registered = @(Get-LabVmrestVms $Config.vmrest_url $credentials | Where-Object { $_ })
        foreach ($vm in $current.psbase.Values) {
            $null = Get-LabMatchedRegistration $registered $vm
            $states[$vm.name] = $powerMap[(Get-LabVmrestPower $Config.vmrest_url $credentials $vm.id)]
            $public = [IO.Path]::Combine([IO.Path]::GetDirectoryName($vm.path), '.lab-guest', 'host.pub')
            if (-not [IO.File]::Exists($public)) {
                Throw-LabError runtime_error "VM $($vm.name) has no published host key." 'Inspect the failed bootstrap before starting workloads.'
            }
            $key = (Read-LabUtf8File $public).Trim()
            $pin = "$($vm.name) " + (($key -split '\s+')[0..1] -join ' ')
            $known = Join-Path $Config.private_dir 'known_hosts'
            if (-not [IO.File]::Exists($known) -or -not ([IO.File]::ReadAllLines($known) -ccontains $pin)) {
                $Envelope.changed = $true
                $null = Update-LabKnownHosts $Config $vm.name $key
            }
        }
        foreach ($name in $selected) {
            if ($states[$name] -ne 'pause') { continue }
            $Envelope.changed = $true
            $null = Set-LabVmrestPower $Config.vmrest_url $credentials $current[$name].id 'unpause'
            if ((Get-LabVmrestPower $Config.vmrest_url $credentials $current[$name].id) -ne 'poweredOn') {
                Throw-LabError runtime_error "VM $name did not unpause." 'Inspect the VM in Workstation.'
            }
            $states[$name] = 'on'
        }
        $start = @($selected | Where-Object { $states[$_] -ne 'on' })
        if ($start.Count) {
            $variables = Get-LabTerraformVariables $Config $vms $bases $states $start
            $powerPlan = Invoke-LabUpTerraformPlan $Config $credentials $variables $scratch
            foreach ($change in $powerPlan.document.resource_changes) {
                $action = $change.change.actions -join ','
                if ($action -eq 'no-op') { continue }
                $before = $change.change.before
                $after = $change.change.after
                if ($change.type -ne 'vmworkstation_vm' -or $change.index -notin $start -or $action -ne 'update' -or
                    $after.state -ne 'on' -or $before.processors -ne $after.processors -or $before.memory -ne $after.memory -or
                    $before.sourceid -ne $after.sourceid -or $before.denomination -ne $after.denomination -or $before.path -ne $after.path -or
                    $before.description -ne $after.description) {
                    Throw-LabError config_change_requires_off 'The startup plan contains a change beyond the selected power operations.' 'Inspect live state and run lab up --dry-run again.'
                }
            }
            $Envelope.changed = $true
            $statePath = Get-LabTerraformStatePath $Config
            $null = Invoke-LabTerraform $Config $credentials @('apply', '-no-color', '-input=false', '-parallelism=1', "-state=$statePath", $powerPlan.path)
            foreach ($name in $start) {
                if ((Get-LabVmrestPower $Config.vmrest_url $credentials $current[$name].id) -ne 'poweredOn') {
                    Throw-LabError runtime_error "VM $name did not power on." 'Inspect the VM in Workstation.'
                }
            }
        }
    } finally { [IO.Directory]::Delete($scratch, $true) }
    return $null
}
