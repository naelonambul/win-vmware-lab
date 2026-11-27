function Invoke-LabReadinessChecks {
    param($Envelope, $Config, [object[]]$Rows, [switch]$CollectOnly, [string[]]$NonRunningNames)
    $results = @(
        foreach ($row in $Rows) { Test-LabGuestReady $Config $row.name $row.ip }
        foreach ($name in $NonRunningNames) { @{ name = $name; ready = $false; reason = 'vm_not_running'; ip = $null } }
    )
    $Envelope.data.vms = $results
    if (-not $CollectOnly -and @($results | Where-Object { -not $_.ready }).Count) {
        Throw-LabError guest_not_ready 'One or more guests are not ready.' 'Review the per-VM results and inspect guest networking, host keys, cloud-init, and sudo.'
    }
}

function Invoke-LabPeerProbeRound {
    param([object[]]$Peers, [int]$TimeoutMs, [Diagnostics.Stopwatch]$Clock)
    $deadline = $Clock.ElapsedMilliseconds + $TimeoutMs
    $attempts = [Collections.Generic.List[hashtable]]::new()
    $pending = [Collections.Generic.List[hashtable]]::new()
    try {
        foreach ($peer in $Peers) {
            $attempt = @{ peer = $peer; started = $Clock.ElapsedMilliseconds; client = $null; task = $null }
            $attempts.Add($attempt)
            try {
                # The parameterless client is IPv4-only on .NET Framework.
                if ($peer.host.Contains(':') -or
                    ($peer.host -notmatch '\A[0-9.]+\z' -and [Net.Sockets.Socket]::OSSupportsIPv6)) {
                    $attempt.client = [Net.Sockets.TcpClient]::new([Net.Sockets.AddressFamily]::InterNetworkV6)
                    $attempt.client.Client.DualMode = $true
                } else {
                    $attempt.client = [Net.Sockets.TcpClient]::new()
                }
                $attempt.task = $attempt.client.ConnectAsync($peer.host, $peer.port)
                $pending.Add($attempt)
            } catch [Net.Sockets.SocketException], [NotSupportedException] {
                $peer.elapsed_ms = [int]($Clock.ElapsedMilliseconds - $attempt.started)
            }
        }
        while ($pending.Count) {
            $tasks = [Threading.Tasks.Task[]]@($pending | ForEach-Object { $_.task })
            $remaining = [int][Math]::Max([long]0, $deadline - $Clock.ElapsedMilliseconds)
            $index = [Threading.Tasks.Task]::WaitAny($tasks, $remaining)
            if ($index -lt 0) { break }
            $attempt = $pending[$index]
            $pending.RemoveAt($index)
            $peer = $attempt.peer
            $peer.elapsed_ms = [int]($Clock.ElapsedMilliseconds - $attempt.started)
            if ($attempt.task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {
                $peer.ready = $true
                $peer.reason = $null
            } else {
                $null = $attempt.task.Exception
            }
        }
        foreach ($attempt in $pending) {
            $attempt.peer.elapsed_ms = [int]($Clock.ElapsedMilliseconds - $attempt.started)
        }
    } finally {
        foreach ($attempt in $attempts) {
            if ($null -ne $attempt.client) { $attempt.client.Dispose() }
        }
    }
}

function Invoke-LabPeerChecks {
    param([object[]]$Peers, [int]$WaitSeconds)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $waitMs = [long]$WaitSeconds * 1000
    $pending = $Peers
    do {
        $roundStart = $clock.ElapsedMilliseconds
        $timeout = 3000
        if ($WaitSeconds) { $timeout = [Math]::Min([long]2000, $waitMs - $roundStart) }
        if ($timeout -le 0) { break }
        Invoke-LabPeerProbeRound $pending $timeout $clock
        $pending = @($pending | Where-Object { -not $_.ready })
        if (-not $WaitSeconds -or -not $pending.Count) { break }
        $delay = [int]([Math]::Min($roundStart + 2000, $waitMs) - $clock.ElapsedMilliseconds)
        if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
    } while ($clock.ElapsedMilliseconds -lt $waitMs)
    return ($pending.Count -eq 0)
}

function Invoke-LabLocalChecks {
    param($Envelope, $Config, $Options, [switch]$CollectOnly)
    $managed = Get-LabManagedVms $Config
    $names = @(Get-LabVmSelection $managed $Options.names -All:($Options.names.Count -eq 0))
    $rows = @()
    if ($names.Count) {
        $credentials = Get-LabCredentials $Config
        $rows = Get-LabRunningWorkloads $Envelope $Config $credentials $managed $names
    }
    $running = @($rows | ForEach-Object { $_.name })
    $nonRunning = @($names | Where-Object { $_ -notin $running })
    $Envelope.data.vms = @()
    $Envelope.data.skipped = @()
    if (-not $Options.names.Count) {
        $Envelope.data.skipped = $nonRunning
        $nonRunning = @()
    }
    Invoke-LabReadinessChecks $Envelope $Config $rows -CollectOnly:$CollectOnly -NonRunningNames $nonRunning
}

function Invoke-LabCheck {
    param($Envelope, [string]$Repository, $Options)
    $peerFailed = $false
    if ($Options.peers.Count) {
        $Envelope.data = @{ vms = @(); skipped = @() }
        $Envelope.data.peers = @(foreach ($peer in $Options.peers) {
            @{
                target = $peer.target; host = $peer.host; port = $peer.port
                ready = $false; reason = 'tcp_unreachable'; elapsed_ms = 0
            }
        })
        $peerFailed = -not (Invoke-LabPeerChecks $Envelope.data.peers $Options.wait_seconds)
    }
    if ($Options.names.Count -or -not $Options.peers.Count) {
        $config = Get-LabConfig $Repository
        $config.repo_dir = $Repository
        Invoke-LabLocalChecks $Envelope $config $Options -CollectOnly:$peerFailed
    }
    if ($peerFailed) {
        Throw-LabError guest_not_ready 'One or more peers are not ready.' 'Inspect remote peer power state, firewall, and service port on the Bridged LAN.'
    }
}
