function New-LabEd25519Keypair {
    param([string]$Path)
    $result = Invoke-LabProcess (Get-LabExecutable 'ssh-keygen.exe') @('-q', '-t', 'ed25519', '-N', '', '-f', $Path)
    if ($result.exit_code -ne 0) {
        Throw-LabError runtime_error 'Could not generate an Ed25519 keypair.' 'Check OpenSSH installation and key directory permissions.'
    }
    Set-LabSecretsAcl $Path
    return
}

function Ensure-LabSshKeypair {
    param($Config)
    $path = Join-Path $Config.private_dir 'id_ed25519'
    $public = $path + '.pub'
    Assert-LabSecretsPath $path
    Assert-LabSecretsPath $public
    if ([IO.File]::Exists($path)) {
        if (-not [IO.File]::Exists($public) -or (Get-LabSecretsAcl $path).overly_broad) {
            Throw-LabError config_error 'The lab SSH identity is incomplete or has a broad ACL.' 'Restore the matching public key and restrict the private key ACL.'
        }
        return $false
    }
    if ([IO.File]::Exists($public)) {
        Throw-LabError config_error 'The lab SSH public key exists without its private key.' 'Restore the matching private key.'
    }
    $temporary = New-LabPrivateScratch $Config.private_dir
    try {
        $staged = Join-Path $temporary 'id_ed25519'
        New-LabEd25519Keypair $staged
        [IO.File]::Move($staged, $path)
        try { [IO.File]::Move($staged + '.pub', $public) } catch {
            [IO.File]::Delete($path)
            throw
        }
    } finally { [IO.Directory]::Delete($temporary, $true) }
    return $true
}

function Update-LabKnownHosts {
    param($Config, [string]$Name, [AllowEmptyString()][string]$PublicKey)
    $path = Join-Path $Config.private_dir 'known_hosts'
    Assert-LabSecretsPath $path
    $records = @()
    if ([IO.File]::Exists($path)) { $records = @([IO.File]::ReadAllLines($path)) }
    $prefix = [regex]::Escape($Name) + '\s'
    $next = @($records | Where-Object { $_ -notmatch "^$prefix" })
    if ($PublicKey) {
        if ($PublicKey.Trim() -notmatch '^(ssh-ed25519 [A-Za-z0-9+/]+={0,2})(?: [^\r\n]*)?$') {
            Throw-LabError runtime_error 'Invalid Ed25519 host public key.' 'Inspect the guest bootstrap files.'
        }
        $next += "$Name $($Matches[1])"
    }
    if (($records -join "`n") -cne ($next -join "`n")) {
        $content = ''
        if ($next.Count) { $content = ($next -join "`n") + "`n" }
        Write-LabAtomicFile $path $content -Private
    }
    return $null
}

function Remove-LabKnownHosts {
    param($Config, [string]$Name)
    Update-LabKnownHosts $Config $Name ''
    return $null
}

function Resolve-LabVmIp {
    param($Config, $Credentials, $Vm)
    if ($Vm.ip) { return ($Vm.ip -split '/', 2)[0] }
    $id = [uri]::EscapeDataString($Vm.id)
    $response = Invoke-LabVmrest -Url "$($Config.vmrest_url)/vms/$id/ip" -Credentials $Credentials
    if ($response.status -eq 200) {
        try {
            $value = (ConvertFrom-Json -InputObject $response.body).ip
            $address = $null
            if ([Net.IPAddress]::TryParse($value, [ref]$address) -and
                -not $address.IsIPv6LinkLocal -and -not [Net.IPAddress]::IsLoopback($address) -and
                $value -notmatch '^(?:0\.0\.0\.0$|::$|169\.254\.)') { return $address.ToString() }
        } catch {
            # VMware Tools may be unavailable during first boot.
        }
    } elseif ($response.status -in 401, 403) { $null = Assert-LabVmrestResponse $response 200 }
    $mac = (Get-LabVmxNetworkSummary $Vm.path).mac
    if (-not $mac) { return $null }
    $evidence = Get-LabNetworkEvidence
    $indexes = @($evidence.physical_adapters | Where-Object {
        $_.name -eq $evidence.vmnet0_bridge.target -and ($Vm.network -eq 'VMnet0' -or -not $Vm.network)
    } | ForEach-Object { $_.index })
    if (-not $indexes.Count) {
        # Explicit bridges can have a different physical adapter than VMnet0.
        $indexes = @($evidence.vmnet0_bridge.candidates | Where-Object physical | ForEach-Object { $_.index })
    }
    if (-not $indexes.Count) { return $null }
    $address = @(
        Get-NetNeighbor -InterfaceIndex $indexes -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { ($_.LinkLayerAddress -replace '[:-]') -eq ($mac -replace '[:-]') -and
                $_.State -in 'Reachable', 'Stale', 'Delay', 'Probe', 'Permanent' -and $_.IPAddress -notmatch '^169\.254\.' } |
            Select-Object -ExpandProperty IPAddress -Unique
    )
    if ($address.Count -eq 1) { return $address[0] }
    return $null
}

function Get-LabSshOptions {
    param($Config, [string]$Name)
    $knownHosts = (Join-Path $Config.private_dir 'known_hosts') -replace '\\', '/'
    $identity = Join-Path $Config.private_dir 'id_ed25519'
    return @('-F', 'NUL', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', "UserKnownHostsFile=$knownHosts",
        '-o', 'GlobalKnownHostsFile=none', '-o', 'IdentitiesOnly=yes', '-o', 'HostKeyAlgorithms=ssh-ed25519',
        '-o', "HostKeyAlias=$Name", '-o', 'ConnectTimeout=5', '-o', 'ServerAliveInterval=10',
        '-o', 'ServerAliveCountMax=3', '-i', $identity)
}

function Invoke-LabSsh {
    param($Config, [string]$Name, [string]$Ip, [string]$Command, [int]$TimeoutSeconds = 180)
    $options = @(Get-LabSshOptions $Config $Name)
    return Invoke-LabProcess (Get-LabExecutable 'ssh.exe') ($options + @('-T', '-n', "lab@$Ip", $Command)) -TimeoutSeconds $TimeoutSeconds
}

function Test-LabGuestReady {
    param($Config, [string]$Name, [string]$Ip, [int]$TimeoutSeconds = 180)
    if (-not $Ip) { return @{ name = $Name; ready = $false; reason = 'ip_unresolved'; ip = $null } }
    $result = Invoke-LabSsh $Config $Name $Ip 'cloud-init status --wait; rc=$?; if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ] && [ ! -f /var/lib/cloud/instance/boot-finished ]; then exit 41; fi; if ! sudo -n true; then exit 42; fi' -TimeoutSeconds $TimeoutSeconds
    $reason = 'ssh_failed'
    switch ($result.exit_code) {
        0 { $reason = $null }
        41 { $reason = 'cloud_init_failed' }
        42 { $reason = 'sudo_failed' }
        124 { $reason = 'readiness_timeout' }
    }
    if ($result.stderr -match 'Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED') { $reason = 'host_key_verification_failed' }
    return @{ name = $Name; ready = $null -eq $reason; reason = $reason; ip = $Ip }
}
