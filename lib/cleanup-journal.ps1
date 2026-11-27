function Get-LabCleanupJournalPath {
    param($Config)
    return Join-Path $Config.private_dir 'cleanup-journal.json'
}

function Read-LabCleanupJournal {
    param($Config)
    $path = Get-LabCleanupJournalPath $Config
    Assert-LabSecretsPath $path
    if (-not [IO.File]::Exists($path)) { return $null }
    $journal = ConvertFrom-Json -InputObject (Read-LabUtf8File $path)
    if ($journal.version -ne 1 -or $journal.operation -notin 'destroy', 'up' -or $journal.vms -isnot [array]) {
        Throw-LabError config_error 'The cleanup journal is invalid.' 'Inspect cleanup-journal.json before retrying.'
    }
    foreach ($vm in $journal.vms) {
        $null = Assert-LabName $vm.name
        if (-not $vm.id -or -not (Test-LabSamePath $vm.path (Get-LabExpectedVmx $Config $vm.name))) {
            Throw-LabError config_error 'A journal entry points outside its expected workload location.' 'Inspect cleanup-journal.json and vm_root.'
        }
    }
    return $journal
}

function Write-LabCleanupJournal {
    param($Config, [object[]]$Vms, [string]$Operation)
    $journal = @{ version = 1; operation = $Operation; vms = @($Vms) }
    $null = Write-LabAtomicFile (Get-LabCleanupJournalPath $Config) (ConvertTo-LabJson -Value $journal) -Private
    return $null
}

function Remove-LabVmDirectory {
    param([string]$VmxPath)
    $directory = [IO.Path]::GetDirectoryName($VmxPath)
    Assert-LabSecretsPath $directory
    if ([IO.Directory]::Exists($directory)) {
        # Walk without recursing through junctions, then allow the directory deletion.
        $pending = [Collections.Generic.Stack[string]]::new()
        $pending.Push($directory)
        while ($pending.psbase.Count) {
            foreach ($item in Get-ChildItem -LiteralPath $pending.Pop() -Force) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    Throw-LabError config_error 'The VM directory contains a filesystem link.' 'Inspect the directory before cleanup.'
                }
                if ($item.PSIsContainer) { $pending.Push($item.FullName) }
            }
        }
        [IO.Directory]::Delete($directory, $true)
    }
    return $null
}

function Complete-LabCleanup {
    param($Envelope, $Config, $Credentials)
    $journal = Read-LabCleanupJournal $Config
    if (-not $journal) { return $null }
    $managed = Get-LabManagedVms $Config
    $remaining = @($journal.vms)
    $Envelope.data.cleaned = @()
    foreach ($vm in $journal.vms) {
        if ($managed.ContainsKey($vm.name) -or $vm.id -in @($managed.psbase.Values | ForEach-Object { $_.id })) {
            Throw-LabError runtime_error "Cleanup is pending for $($vm.name), which Terraform still owns." 'Resolve the incomplete Terraform deletion and retry cleanup.'
        }
        $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
        $leftover = Get-LabMatchedRegistration $registered $vm -AllowMissing
        if ($leftover) {
            Assert-LabSecretsPath $vm.path
            $Envelope.changed = $true
            if ((Get-LabVmrestPower $Config.vmrest_url $Credentials $vm.id) -ne 'poweredOff') {
                $null = Set-LabVmrestPower $Config.vmrest_url $Credentials $vm.id 'off'
                $null = Assert-LabVmOff $Config $Credentials $vm.id $vm.name
            }
            $null = Remove-LabVmrestVm $Config.vmrest_url $Credentials $vm.id
            $afterDelete = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object {
                $_.id -eq $vm.id -or (Test-LabSamePath $_.path $vm.path)
            })
            if ($afterDelete.Count) { Throw-LabError runtime_error 'A deleted VM is still registered.' 'Check vmrest and retry lab cleanup.' }
        }
        $directory = [IO.Path]::GetDirectoryName($vm.path)
        if ([IO.Directory]::Exists($directory) -and -not [IO.Directory]::Exists((Join-Path $directory '.lab-guest'))) {
            Throw-LabError config_error "Clone directory '$directory' is missing its .lab-guest marker." 'Inspect the directory manually before retrying cleanup.'
        }
        $Envelope.changed = $true
        $null = Remove-LabVmDirectory $vm.path
        $null = Remove-LabKnownHosts $Config $vm.name
        $remaining = @($remaining | Where-Object { $_.name -ne $vm.name })
        $null = Write-LabCleanupJournal $Config $remaining $journal.operation
        $Envelope.data.cleaned += $vm.name
    }
    $Envelope.changed = $true
    [IO.File]::Delete((Get-LabCleanupJournalPath $Config))
    return $null
}
