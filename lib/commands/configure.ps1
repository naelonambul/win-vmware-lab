function Invoke-LabConfigure {
    param($Envelope, $Config, $Options)
    $playbook = Join-Path $Config.repo_dir 'ansible/check-lab.yml'
    if ($Options.playbook) { $playbook = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Options.playbook) }
    if (-not [IO.File]::Exists($playbook)) {
        Throw-LabError config_error 'The requested playbook file does not exist.' 'Supply a readable playbook path.'
    }
    $context = $null
    $contextPlaybook = $null
    if ($Options.context) {
        $context = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Options.context)
        if (-not [IO.Directory]::Exists($context)) {
            Throw-LabError config_error 'The --context directory does not exist.' 'Supply an existing directory containing the playbook.'
        }
        $separators = [char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
        $prefix = $context.TrimEnd($separators) + [IO.Path]::DirectorySeparatorChar
        if (-not $playbook.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Throw-LabError config_error 'The requested playbook is outside the --context directory.' 'Choose a context directory that contains the playbook.'
        }
        $contextPlaybook = $playbook.Substring($prefix.Length) -replace '\\', '/'
    }
    $Envelope.data = [ordered]@{ playbook = $playbook; vms = @(); controller = $null; ansible = $null }
    $credentials = Get-LabCredentials $Config
    $controller = Get-LabControllerRecord $Config
    if (-not $controller -or $controller.stage -ne 'prepared') {
        Throw-LabError config_error 'The Ansible controller has not been prepared.' 'Run lab setup before configuring workloads.'
    }
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $credentials | Where-Object { $_ })
    $null = Get-LabMatchedRegistration $registered $controller
    $controllerIp = Wait-LabControllerReady $Envelope $Config $credentials $controller
    $Envelope.data.controller = @{ name = $controller.name; ip = $controllerIp }
    $managed = Get-LabManagedVms $Config
    $rows = Get-LabRunningWorkloads $Envelope $Config $credentials $managed @($managed.psbase.Keys | Sort-Object)
    $null = Invoke-LabReadinessChecks $Envelope $Config $rows
    if (-not $rows.Count) { return $null }
    $Envelope.changed = $true
    $Envelope.data.ansible = Invoke-LabControllerAnsible $Config $Envelope.data.controller $rows $playbook $Options.passthrough -Context $context -ContextPlaybook $contextPlaybook
    if ($Envelope.data.ansible.exit_code -ne 0) {
        Throw-LabError runtime_error 'ansible-playbook failed on the controller.' 'Review the recap, playbook, and controller state.'
    }
    return $null
}
