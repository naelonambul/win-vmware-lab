function Read-LabArguments {
    param([string]$Command, [string[]]$Arguments)
    $options = @{
        names = @(); passthrough = @(); all = $false; dry_run = $false; allow_destroy = $false
        hard = $false; recreate = $false; lock = $false; image = $null; format = 'json'; confirm = $null; playbook = $null
    }
    $rules = @{
        describe = @{}; network = @{}; status = @{}; cleanup = @{}; check = @{}
        account = @{ '--lock' = 'lock' }
        setup = @{ '--image' = 'image'; '--recreate' = 'recreate' }
        up = @{ '--all' = 'all'; '--allow-destroy' = 'allow_destroy'; '--dry-run' = 'dry_run' }
        down = @{ '--all' = 'all'; '--hard' = 'hard'; '--dry-run' = 'dry_run' }
        destroy = @{ '--confirm' = 'confirm'; '--dry-run' = 'dry_run' }
        inventory = @{ '--format' = 'format' }
    }
    if ($Command -eq 'configure') {
        if ($Arguments.Count -and $Arguments[0] -notlike '-*') {
            $options.playbook = $Arguments[0]
            $options.passthrough = @($Arguments | Select-Object -Skip 1)
        } else { $options.passthrough = @($Arguments | Where-Object { $null -ne $_ }) }
        if ($options.passthrough.Count -and $options.passthrough[0] -eq '--') {
            $options.passthrough = @($options.passthrough | Select-Object -Skip 1)
        }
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
        if (-not $field -or $seen.ContainsKey($flag)) {
            Throw-LabError usage_error "Unsupported or repeated option for lab $Command." 'Run lab describe --json for the supported arguments.'
        }
        $seen[$flag] = $true
        if ($field -in 'image', 'format', 'confirm') {
            $value = $null
            if ($parts.Count -eq 2) { $value = $parts[1] }
            elseif ($index + 1 -lt $Arguments.Count -and $field -ne 'confirm') {
                $index++
                $value = $Arguments[$index]
            }
            if (-not $value -or $value -like '-*') {
                Throw-LabError usage_error "A value is required for $flag." 'Run lab describe --json for option syntax.'
            }
            $options[$field] = $value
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
