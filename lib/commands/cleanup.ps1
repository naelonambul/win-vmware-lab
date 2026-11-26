function Invoke-LabCleanup {
    param($Envelope, $Config)
    $journal = Read-LabCleanupJournal $Config
    $Envelope.data = @{ cleaned = @() }
    if (-not $journal) { return $null }
    $credentials = Get-LabCredentials $Config
    $managed = Get-LabManagedVms $Config
    $pending = @{}
    foreach ($vm in $managed.psbase.Values) {
        $matches = @($journal.vms | Where-Object { $_.name -eq $vm.name })
        if (-not $matches.Count -and $journal.operation -eq 'up') { continue }
        if ($matches.Count -ne 1 -or $matches[0].id -ne $vm.id -or -not (Test-LabSamePath $matches[0].path $vm.path)) {
            Throw-LabError plan_destroy_refused 'The remaining state differs from the confirmed cleanup journal.' 'Inspect state and the cleanup journal before making further changes.'
        }
        $pending[$vm.name] = $vm
    }
    if ($pending.psbase.Count) {
        $null = Invoke-LabDestroyPlan $Envelope $Config $credentials $pending -Targeted:($journal.operation -eq 'up')
    }
    $null = Complete-LabCleanup $Envelope $Config $credentials
    return $null
}
