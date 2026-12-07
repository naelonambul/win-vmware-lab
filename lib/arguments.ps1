function ConvertTo-LabPeerTarget {
    param([string]$Target)
    $targetMatch = [regex]::Match($Target, '\A(?:\[(?<ipv6>[0-9a-fA-F:.]+(?:%[0-9]+)?)\]|(?<host>[a-zA-Z0-9.-]+)):(?<port>[0-9]+)\z')
    $peerHost = $targetMatch.Groups['host'].Value
    [Net.IPAddress]$address = $null
    $port = 0
    $validHost = $false
    if ($targetMatch.Groups['ipv6'].Success) {
        $peerHost = $targetMatch.Groups['ipv6'].Value
        $validHost = [Net.IPAddress]::TryParse($peerHost, [ref]$address) -and
            $address.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6
    } elseif ($peerHost -match '\A[0-9.]+\z') {
        $validHost = $peerHost -match '\A(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}\z' -and
            [Net.IPAddress]::TryParse($peerHost, [ref]$address)
    } else {
        $dnsName = $peerHost.TrimEnd('.')
        $label = '[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
        $validHost = $dnsName.Length -le 253 -and $peerHost -match ('\A' + $label + '(?:\.' + $label + ')*\.?\z')
    }
    if (-not $validHost -or -not [int]::TryParse($targetMatch.Groups['port'].Value, [ref]$port) -or
        $port -lt 1 -or $port -gt 65535) {
        Throw-LabError usage_error "Invalid peer endpoint '$Target'." 'Use host:port or [IPv6]:port with a port from 1 to 65535.'
    }
    @{ target = $Target; host = $peerHost; port = $port }
}

function Read-LabArguments {
    param([string]$Command, [string[]]$Arguments)
    $options = @{
        names = @(); passthrough = @(); all = $false; dry_run = $false; allow_destroy = $false
        hard = $false; recreate = $false; lock = $false; image = $null; format = 'json'; confirm = $null; playbook = $null
        peers = @(); wait_seconds = 0
    }
    $rules = @{
        describe = @{}; network = @{}; status = @{}; cleanup = @{}
        check = @{ '--peer' = 'peers'; '--wait' = 'wait_seconds' }
        account = @{ '--lock' = 'lock' }
        setup = @{ '--image' = 'image'; '--recreate' = 'recreate' }
        up = @{ '--all' = 'all'; '--allow-destroy' = 'allow_destroy'; '--dry-run' = 'dry_run' }
        down = @{ '--all' = 'all'; '--hard' = 'hard'; '--dry-run' = 'dry_run' }
        destroy = @{ '--confirm' = 'confirm'; '--dry-run' = 'dry_run' }
        inventory = @{ '--format' = 'format' }
    }
    if ($Command -eq 'configure') {
        $options.context = $null
        if ($Arguments.Count -and $Arguments[0] -notlike '-*') {
            $options.playbook = $Arguments[0]
            $options.passthrough = @($Arguments | Select-Object -Skip 1)
        } else { $options.passthrough = @($Arguments | Where-Object { $null -ne $_ }) }
        $index = 0
        while ($index -lt $options.passthrough.Count) {
            $parts = $options.passthrough[$index] -split '=', 2
            if ($parts[0] -eq '--') {
                if ($parts.Count -eq 1) { $index++ }
                break
            }
            if ($parts[0] -ne '--context') { break }
            if ($null -ne $options.context) {
                Throw-LabError usage_error 'Repeated --context option.' 'Supply one staging directory.'
            }
            $index++
            $value = $null
            if ($parts.Count -eq 2) { $value = $parts[1] }
            elseif ($index -lt $options.passthrough.Count) {
                $value = $options.passthrough[$index]
                $index++
            }
            if ([string]::IsNullOrWhiteSpace($value) -or $value -like '-*') {
                Throw-LabError usage_error 'A directory is required for --context.' 'Use --context <dir> or --context=<dir>.'
            }
            $options.context = $value
        }
        $options.passthrough = @($options.passthrough | Select-Object -Skip $index)
        return $options
    }
    $seen = @{}
    for ($index = 0; $index -lt $Arguments.Count; $index++) {
        $argument = $Arguments[$index]
        if ($argument -ceq '--json') { continue }
        if ($argument -notlike '-*' -and $Command -in 'up', 'down', 'check') {
            $options.names += $argument
            continue
        }
        $parts = $argument -split '=', 2
        $flag = $parts[0]
        $field = $rules[$Command][$flag]
        if (-not $field -or ($field -ne 'peers' -and $seen.ContainsKey($flag))) {
            Throw-LabError usage_error "Unsupported or repeated option for lab $Command." 'Run lab describe --json for the supported arguments.'
        }
        $seen[$flag] = $true
        if ($field -in 'image', 'format', 'confirm', 'peers', 'wait_seconds') {
            $value = $null
            if ($parts.Count -eq 2) { $value = $parts[1] }
            elseif ($index + 1 -lt $Arguments.Count -and $field -ne 'confirm') {
                $index++
                $value = $Arguments[$index]
            }
            if (-not $value -or $value -like '-*') {
                Throw-LabError usage_error "A value is required for $flag." 'Run lab describe --json for option syntax.'
            }
            switch ($field) {
                'peers' {
                    foreach ($target in ($value -split ',')) {
                        $options.peers += ConvertTo-LabPeerTarget ($target.Trim())
                    }
                }
                'wait_seconds' {
                    $seconds = 0
                    if ($value -notmatch '\A[0-9]+\z' -or -not [int]::TryParse($value, [ref]$seconds) -or $seconds -gt 3600) {
                        Throw-LabError usage_error 'Invalid --wait duration.' 'Use a whole number of seconds from 0 to 3600.'
                    }
                    $options.wait_seconds = $seconds
                }
                default { $options[$field] = $value }
            }
        } else {
            if ($parts.Count -ne 1) { Throw-LabError usage_error "Unexpected value for $flag." 'Pass this option without a value.' }
            $options[$field] = $true
        }
    }
    if ($options.all -and $options.names.Count) {
        Throw-LabError usage_error 'Choose VM names or --all.' 'Run lab describe --json for selection syntax.'
    }
    if ($Command -eq 'down' -and -not $options.all -and -not $options.names.Count) {
        Throw-LabError usage_error 'Down requires explicit VM selection.' 'Pass VM names or --all.'
    }
    if ($options.format -notin 'json', 'ansible') {
        Throw-LabError usage_error 'Unknown inventory format.' 'Use --format json or --format ansible.'
    }
    return $options
}
