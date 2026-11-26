function Move-LabFileIntoPlace {
    param([string]$Source, [string]$Destination)
    if ([IO.File]::Exists($Destination)) {
        [IO.File]::Replace($Source, $Destination, [NullString]::Value)
    } else {
        [IO.File]::Move($Source, $Destination)
    }
    return
}

function Write-LabAtomicFile {
    param([string]$Path, [AllowEmptyString()][string]$Content, [switch]$Private)
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        Write-LabUtf8File $temporary $Content
        if ($Private) { Set-LabSecretsAcl $temporary }
        Move-LabFileIntoPlace $temporary $Path
    } finally { [IO.File]::Delete($temporary) }
    return
}

function Initialize-LabPrivateDirectory {
    param([string]$Path)
    Assert-LabSecretsPath $Path
    $null = [IO.Directory]::CreateDirectory($Path)
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $acl.RemoveAccessRuleSpecific($rule)
    }
    $acl.SetOwner([Security.Principal.WindowsIdentity]::GetCurrent().User)
    foreach ($sid in (Get-LabTrustedFileSids | Select-Object -Unique)) {
        $identity = [Security.Principal.SecurityIdentifier]::new($sid)
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl',
            'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    $null = Set-Acl -LiteralPath $Path -AclObject $acl
    return
}

function New-LabPrivateScratch {
    param([string]$PrivateDirectory)
    $path = Join-Path $PrivateDirectory ('tmp-' + [guid]::NewGuid().ToString('N'))
    $null = Initialize-LabPrivateDirectory $path
    return $path
}

function Get-LabExecutable {
    param([string]$Name, [switch]$InWorkstation)
    $path = Find-LabHostExecutable $Name -InWorkstation:$InWorkstation
    if (-not $path) {
        Throw-LabError runtime_error "Required executable $Name was not found." 'Verify the installation and PATH.'
    }
    return $path
}

function ConvertTo-LabNativeArgument {
    param([AllowEmptyString()][string]$Value)
    # Windows C runtime argv rules for quotes and runs of backslashes.
    return '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-LabProcess {
    param([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
        [hashtable]$Environment, [int]$TimeoutSeconds = 900)
    $exeName = [IO.Path]::GetFileName($Executable).ToLowerInvariant()
    if ($exeName -in 'ssh.exe', 'scp.exe' -and ($null -eq $Environment -or $Environment.Count -eq 0)) {
        $argStr = ($Arguments | ForEach-Object { ConvertTo-LabNativeArgument $_ }) -join ' '
        $tag = [guid]::NewGuid().ToString('N')
        $outFile = Join-Path ([IO.Path]::GetTempPath()) ("lab-out-$tag.tmp")
        $errFile = Join-Path ([IO.Path]::GetTempPath()) ("lab-err-$tag.tmp")
        $process = $null
        try {
            $spArgs = @{
                FilePath = $Executable
                ArgumentList = $argStr
                NoNewWindow = $true
                PassThru = $true
                RedirectStandardOutput = $outFile
                RedirectStandardError = $errFile
            }
            if ($WorkingDirectory) { $spArgs.WorkingDirectory = $WorkingDirectory }
            $process = Start-Process @spArgs
            $null = $process.Handle
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $nextReport = 30
            $timedOut = $false
            while (-not $process.WaitForExit(1000)) {
                if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                    $timedOut = $true
                    Write-LabLog ('{0} reached its time limit.' -f [IO.Path]::GetFileName($Executable))
                    $kill = Join-Path $env:SystemRoot 'System32/taskkill.exe'
                    if ([IO.File]::Exists($kill)) {
                        $null = Invoke-LabProcess $kill @('/PID', [string]$process.Id, '/T', '/F') -TimeoutSeconds 10
                    }
                    if (-not $process.HasExited) { $process.Kill() }
                    break
                }
                if ($clock.Elapsed.TotalSeconds -ge $nextReport) {
                    Write-LabLog ('{0} is still running ({1}s).' -f [IO.Path]::GetFileName($Executable), $nextReport)
                    $nextReport += 30
                }
            }
            if ($timedOut) { return @{ exit_code = 124; stdout = ''; stderr = 'Process timed out.' } }
            $process.WaitForExit()
            $outText = ''
            $errText = ''
            if ([IO.File]::Exists($outFile)) { $outText = [IO.File]::ReadAllText($outFile, [Text.UTF8Encoding]::new($false)) }
            if ([IO.File]::Exists($errFile)) { $errText = [IO.File]::ReadAllText($errFile, [Text.UTF8Encoding]::new($false)) }
            return @{ exit_code = [int]$process.ExitCode; stdout = $outText; stderr = $errText }
        } finally {
            if ($null -ne $process) {
                if (-not $process.HasExited) {
                    try { $process.Kill() } catch {}
                }
                $process.Dispose()
            }
            [IO.File]::Delete($outFile)
            [IO.File]::Delete($errFile)
        }
    }
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Executable
    $info.Arguments = ($Arguments | ForEach-Object { ConvertTo-LabNativeArgument $_ }) -join ' '
    if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    $info.CreateNoWindow = $true
    foreach ($name in $Environment.Keys) {
        if ($null -eq $Environment[$name]) { $info.EnvironmentVariables.Remove($name) }
        else { $info.EnvironmentVariables[$name] = $Environment[$name] }
    }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    $started = $false
    try {
        $started = $process.Start()
        foreach ($name in $Environment.Keys) { $info.EnvironmentVariables.Remove($name) }
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $nextReport = 30
        $timedOut = $false
        while (-not $process.WaitForExit(1000)) {
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                $timedOut = $true
                Write-LabLog ('{0} reached its time limit.' -f [IO.Path]::GetFileName($Executable))
                # Terminate descendants that can keep the redirected handles open.
                $kill = Join-Path $env:SystemRoot 'System32/taskkill.exe'
                if ([IO.File]::Exists($kill) -and $Executable -ne $kill) {
                    $null = Invoke-LabProcess $kill @('/PID', [string]$process.Id, '/T', '/F') -TimeoutSeconds 10
                }
                if (-not $process.HasExited) { $process.Kill() }
                break
            }
            if ($clock.Elapsed.TotalSeconds -ge $nextReport) {
                Write-LabLog ('{0} is still running ({1}s).' -f [IO.Path]::GetFileName($Executable), $nextReport)
                $nextReport += 30
            }
        }
        if ($timedOut) { return @{ exit_code = 124; stdout = ''; stderr = 'Process timed out.' } }
        if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout, $stderr), 5000)) {
            return @{ exit_code = 124; stdout = ''; stderr = 'Process output did not close.' }
        }
        return @{ exit_code = $process.ExitCode; stdout = $stdout.Result; stderr = $stderr.Result }
    } finally {
        foreach ($name in $Environment.Keys) { $info.EnvironmentVariables.Remove($name) }
        if ($started -and -not $process.HasExited) {
            $kill = Join-Path $env:SystemRoot 'System32/taskkill.exe'
            if ([IO.File]::Exists($kill) -and $Executable -ne $kill) {
                $null = Invoke-LabProcess $kill @('/PID', [string]$process.Id, '/T', '/F') -TimeoutSeconds 10
            }
            if (-not $process.HasExited) { $process.Kill() }
        }
        $process.Dispose()
    }
}

function Invoke-LabTool {
    param([string]$Executable, [string[]]$Arguments, [int]$TimeoutSeconds = 1800)
    $result = Invoke-LabProcess $Executable $Arguments -TimeoutSeconds $TimeoutSeconds
    foreach ($message in @($result.stdout.Trim(), $result.stderr.Trim())) {
        if ($message) { Write-LabLog $message }
    }
    if ($result.exit_code -ne 0) {
        $name = [IO.Path]::GetFileName($Executable)
        Throw-LabError runtime_error "$name exited with code $($result.exit_code)." 'Review diagnostic stderr and the host state.'
    }
    return $null
}

function Get-LabCredentials {
    param($Config)
    $credentials = Read-LabCredentials $Config.secrets_file
    if (-not $credentials.username -or -not $credentials.password) {
        Throw-LabError secrets_missing 'The vmrest credentials are missing or unreadable.' 'Run lab account in an interactive terminal.'
    }
    $null = Test-LabVmrestAuthChallenge $Config.vmrest_url
    return $credentials
}

function Get-LabExpectedVmx {
    param($Config, [string]$Name)
    return [IO.Path]::Combine($Config.vm_root, $Name, "$Name.vmx")
}

function Test-LabSamePath {
    param([string]$A, [string]$B)
    if (-not $A -or -not $B) { return $false }
    return [IO.Path]::GetFullPath($A) -eq [IO.Path]::GetFullPath($B)
}

function Assert-LabVmOff {
    param($Config, $Credentials, [string]$Id, [string]$Name)
    if ((Get-LabVmrestPower $Config.vmrest_url $Credentials $Id) -ne 'poweredOff') {
        Throw-LabError config_change_requires_off "VM $Name must be powered off." 'Shut down the VM and retry.'
    }
    return $null
}

function Assert-LabName {
    param([string]$Name)
    if ($Name -cnotmatch '^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$' -or
        $Name -match '^(?:base|lab-controller|con|prn|aux|nul|com[1-9]|lpt[1-9])$|(?:-base)$') {
        Throw-LabError config_error 'A workload VM has an invalid or reserved name.' 'Use a lowercase DNS label that is available for workloads.'
    }
    return $null
}

function Assert-LabNetwork {
    param($Envelope, [string[]]$Networks)
    $evidence = Get-LabNetworkEvidence
    $Envelope.warnings += $evidence.warnings
    foreach ($network in ($Networks | Sort-Object -Unique)) {
        if ($network -eq 'VMnet0') {
            $resolved = $evidence.vmnet0_bridge.resolved
        } else {
            $sources = @($evidence.configuration_sources | Where-Object { $network -in $_.vmnets })
            $resolved = $false
            foreach ($source in $sources) {
                if ($source.kind -ne 'registry' -or $source.settings.DhcpEnabled -or $source.settings.NatEnabled) { continue }
                $target = $source.settings.BridgeAdapter
                if (-not $target) { $target = $source.settings.BridgedTo }
                $matchesTarget = @($evidence.vmnet0_bridge.candidates | Where-Object {
                    $_.physical -and $target -and ($target -eq $_.name -or $target -eq $_.description -or
                        ([string]$target).Trim('{}') -eq $_.guid.Trim('{}'))
                })
                if ($matchesTarget.Count -eq 1) { $resolved = $true }
            }
        }
        if (-not $resolved) {
            $Envelope.data.network = $evidence
            Throw-LabError network_vnet_mismatch "Could not verify a physical bridge for $network." 'Run lab network and inspect the VMware bridge configuration.'
        }
    }
    return $null
}
