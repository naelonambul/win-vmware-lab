function Get-LabControllerRecord {
    param($Config)
    $path = Join-Path $Config.private_dir 'controller.json'
    Assert-LabSecretsPath $path
    if (-not [IO.File]::Exists($path)) { return $null }
    $record = ConvertFrom-Json -InputObject (Read-LabUtf8File $path)
    if ($record.name -ne 'lab-controller' -or -not (Test-LabSamePath $record.path (Get-LabExpectedVmx $Config 'lab-controller')) -or
        $record.stage -notin 'cloning', 'bootstrap', 'booting', 'prepared' -or ($record.stage -ne 'cloning' -and -not $record.id)) {
        Throw-LabError config_error 'The controller record does not match its managed location or stage.' 'Inspect controller.json and vmrest registrations.'
    }
    return $record
}

function Save-LabControllerRecord {
    param($Config, $Vm)
    $null = Write-LabAtomicFile (Join-Path $Config.private_dir 'controller.json') (ConvertTo-LabJson -Value $Vm) -Private
    return $null
}

function Wait-LabControllerReady {
    param($Envelope, $Config, $Credentials, $Vm)
    if ((Get-LabVmrestPower $Config.vmrest_url $Credentials $Vm.id) -eq 'poweredOff') {
        $Envelope.changed = $true
        $null = Set-LabVmrestPower $Config.vmrest_url $Credentials $Vm.id 'on'
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $readiness = $null
    do {
        $power = Get-LabVmrestPower $Config.vmrest_url $Credentials $Vm.id
        if ($power -in 'suspended', 'paused') {
            Throw-LabError vm_power_unknown "The controller is $power." 'Resume the controller in Workstation.'
        }
        $ip = $null
        if ($power -eq 'poweredOn') { $ip = Resolve-LabVmIp $Config $Credentials $Vm }
        $budget = [int][Math]::Max(1, 600 - $watch.Elapsed.TotalSeconds)
        $readiness = Test-LabGuestReady $Config $Vm.name $ip -TimeoutSeconds $budget
        if ($readiness.ready) {
            $ansible = Invoke-LabSsh $Config $Vm.name $ip 'command -v ansible-playbook >/dev/null' -TimeoutSeconds 15
            if ($ansible.exit_code -eq 0) { return $ip }
            $readiness.ready = $false
            $readiness.reason = 'ansible_unavailable'
        }
        if ($readiness.reason -notin 'ip_unresolved', 'ssh_failed') { break }
        if ($watch.Elapsed.TotalSeconds -lt 600) { Start-Sleep -Seconds 5 }
    } while ($watch.Elapsed.TotalSeconds -lt 600)
    $Envelope.data.controller_readiness = $readiness
    Throw-LabError guest_not_ready 'The Ansible controller did not become ready.' 'Inspect its address, pinned SSH host key, and cloud-init result.'
}

function Initialize-LabController {
    param($Envelope, $Config, $Credentials, $Base, [switch]$Recreate)
    $vm = Get-LabControllerRecord $Config
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    $path = Get-LabExpectedVmx $Config 'lab-controller'
    $conflicts = @($registered | Where-Object {
        (Test-LabSamePath $_.path $path) -or [IO.Path]::GetFileNameWithoutExtension($_.path) -eq 'lab-controller'
    })
    if ($Recreate -and $vm -and $vm.id) {
        $old = Get-LabMatchedRegistration $registered $vm -AllowMissing
        if ($old) {
            $power = Get-LabVmrestPower $Config.vmrest_url $Credentials $vm.id
            if ($power -eq 'poweredOn') {
                $Envelope.changed = $true
                $null = Stop-LabVm $Config $Credentials $vm -TimeoutSeconds (Get-LabDownTimeout)
            }
            $null = Assert-LabVmOff $Config $Credentials $vm.id $vm.name
            $Envelope.changed = $true
            $null = Remove-LabVmrestVm $Config.vmrest_url $Credentials $vm.id
        }
        $survivor = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { Test-LabSamePath $_.path $path })
        if ($survivor.Count) { Throw-LabError runtime_error 'The old controller is still registered.' 'Check vmrest before retrying setup.' }
        $Envelope.changed = $true
        $null = Remove-LabVmDirectory $vm.path
        $null = Remove-LabKnownHosts $Config $vm.name
        [IO.File]::Delete((Join-Path $Config.private_dir 'controller.json'))
        $vm = $null
        $conflicts = @()
    }

    if (-not $vm) {
        if ($conflicts.Count -or [IO.Directory]::Exists([IO.Path]::GetDirectoryName($path))) {
            Throw-LabError config_error 'An unmanaged VM or directory uses the controller name.' 'Inspect the existing controller registration and files.'
        }
        $vm = [pscustomobject]@{
            name = 'lab-controller'; id = $null; path = $path; image = $Base.image
            network = $Config.default_network; ip = $null; stage = 'cloning'
        }
        $Envelope.changed = $true
        $null = Save-LabControllerRecord $Config $vm
    }

    if ($vm.stage -eq 'cloning') {
        if ($conflicts.Count -gt 1 -or ($conflicts.Count -eq 1 -and -not (Test-LabSamePath $conflicts[0].path $path))) {
            Throw-LabError config_error 'The controller clone is misplaced or ambiguous.' 'Check the Workstation default VM location and controller registration.'
        }
        $Envelope.changed = $true
        if ($conflicts.Count -eq 1) {
            $vm.id = $conflicts[0].id
        } else {
            if ([IO.Directory]::Exists([IO.Path]::GetDirectoryName($path))) {
                Throw-LabError config_error 'Controller files exist without a registration.' 'Inspect the files left by the interrupted clone.'
            }
            $vm.id = Copy-LabVmrestVm $Config.vmrest_url $Credentials $vm.name $Base.id
        }
        $vm.stage = 'bootstrap'
        $null = Save-LabControllerRecord $Config $vm
    }

    if ($vm.stage -eq 'bootstrap') {
        $Envelope.changed = $true
        $null = Initialize-LabClone $Config $Credentials $vm -InstallAnsible
        $public = [IO.Path]::Combine([IO.Path]::GetDirectoryName($vm.path), '.lab-guest', 'host.pub')
        $null = Update-LabKnownHosts $Config $vm.name ((Read-LabUtf8File $public).Trim())
        $vm.stage = 'booting'
        $null = Save-LabControllerRecord $Config $vm
    }
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    $null = Get-LabMatchedRegistration $registered $vm
    $ip = Wait-LabControllerReady $Envelope $Config $Credentials $vm
    if ($vm.stage -ne 'prepared') {
        $vm.stage = 'prepared'
        $null = Save-LabControllerRecord $Config $vm
    }
    return @{ name = $vm.name; id = $vm.id; path = $vm.path; ip = $ip; network = $vm.network }
}

function ConvertTo-LabShellArgument {
    param([AllowEmptyString()][string]$Value)
    $escape = "'" + '"' + "'" + '"' + "'"
    return "'" + $Value.Replace("'", $escape) + "'"
}

function Invoke-LabControllerAnsible {
    param($Config, $Controller, [object[]]$Hosts, [string]$Playbook, [string[]]$Options,
        [string]$Context, [string]$ContextPlaybook)
    $remote = '.lab-run-' + [guid]::NewGuid().ToString('N')
    $ip = $Controller.ip
    $local = New-LabPrivateScratch $Config.private_dir
    $controllerName = $Controller.name
    $created = $false
    try {
        $mkdir = Invoke-LabSsh $Config $controllerName $ip "cd /home/lab && rm -rf -- .lab-run-* && umask 077 && mkdir -p -- $remote/project"
        if ($mkdir.exit_code -ne 0) { Throw-LabError guest_not_ready 'Could not create the controller run directory.' 'Check controller SSH and available disk space.' }
        $created = $true
        $project = [IO.Path]::GetDirectoryName($Playbook)
        $relativePlaybook = [IO.Path]::GetFileName($Playbook)
        $remoteProject = "/home/lab/$remote/project"
        if ($Context) {
            $project = $Context
            $relativePlaybook = $ContextPlaybook
            $Options = @('-e', "lab_context_dir=$remoteProject") + @($Options | Where-Object { $null -ne $_ })
        }
        $archive = Join-Path $local 'project.tar'
        $scratchName = [IO.Path]::GetFileName($local)
        $null = Invoke-LabTool (Get-LabExecutable 'tar.exe') @('-cf', $archive, '--exclude=.git', "--exclude=$scratchName", '-C', $project, '.')
        $inventory = ConvertTo-LabAnsibleInventory $Hosts "/home/lab/$remote/id_ed25519" "/home/lab/$remote/known_hosts"
        # An executable inventory emits the hostvars from the generated JSON.
        Write-LabUtf8File (Join-Path $local 'inventory.sh') "#!/bin/sh`nset -e`ncd /home/lab/$remote `ncat inventory.json`n"
        Write-LabUtf8File (Join-Path $local 'inventory.json') (ConvertTo-LabJson -Value $inventory)
        foreach ($file in 'id_ed25519', 'known_hosts') {
            [IO.File]::Copy((Join-Path $Config.private_dir $file), (Join-Path $local $file))
        }
        $destination = $ip
        if ($ip.Contains(':')) { $destination = "[$ip]" }
        $optionsForScp = @(Get-LabSshOptions $Config $controllerName)
        $paths = @('id_ed25519', 'known_hosts', 'inventory.json', 'inventory.sh', 'project.tar' |
            ForEach-Object { Join-Path $local $_ })
        $copy = Invoke-LabProcess (Get-LabExecutable 'scp.exe') ($optionsForScp + @('-B') + $paths + @("lab@${destination}:/home/lab/$remote/"))
        if ($copy.exit_code -ne 0) { Throw-LabError runtime_error 'Could not transfer the Ansible run files.' 'Check controller SSH, SCP, and disk space.' }

        $arguments = ($Options | ForEach-Object { ConvertTo-LabShellArgument $_ }) -join ' '
        $playbookPath = ConvertTo-LabShellArgument "$remoteProject/$relativePlaybook"
        $run = "set -e; cd /home/lab/$remote; chmod 600 id_ed25519 known_hosts; chmod 700 inventory.sh; " +
            'tar -xf project.tar -C project; cd project; ' +
            "ANSIBLE_HOST_KEY_CHECKING=True ANSIBLE_NOCOLOR=1 ANSIBLE_STDOUT_CALLBACK=default ANSIBLE_TIMEOUT=60 " +
            "ansible-playbook -i ../inventory.sh $playbookPath $arguments"
        $result = Invoke-LabSsh $Config $controllerName $ip $run -TimeoutSeconds 1800
        $stats = @{}
        $recap = $false
        foreach ($line in ($result.stdout -split '\r?\n')) {
            if ($line -match '^PLAY RECAP\s+\*+') { $recap = $true; continue }
            if (-not $recap -or $line -notmatch '^\s*([a-z0-9-]+)\s*:\s+(ok=\d+.*)$') { continue }
            $name = $Matches[1]
            $values = @{}
            foreach ($match in [regex]::Matches($Matches[2], '(\w+)=(\d+)')) {
                $values[$match.Groups[1].Value] = [int]$match.Groups[2].Value
            }
            $stats[$name] = $values
        }
        Write-LabLog "ansible-playbook exited with code $($result.exit_code)."
        return @{ exit_code = $result.exit_code; recap = $stats }
    } finally {
        try {
            if ($created) {
                $removed = Invoke-LabSsh $Config $controllerName $ip "rm -rf -- /home/lab/$remote"
                if ($removed.exit_code -ne 0) {
                    Throw-LabError runtime_error 'The controller run directory could not be removed.' "Remove $remote from the controller after restoring SSH."
                }
            }
        } finally { [IO.Directory]::Delete($local, $true) }
    }
}
