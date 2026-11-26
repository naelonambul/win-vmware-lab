function Find-LabHostExecutable {
    param([string]$Name, [switch]$InWorkstation)
    if ($InWorkstation) {
        $directories = @(foreach ($key in @(
            'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation'
            'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMware Workstation'
        )) {
            if (Test-Path -LiteralPath $key) {
                (Get-ItemProperty -LiteralPath $key).InstallPath
            }
        })
        foreach ($root in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
            if ($root) { $directories += Join-Path $root 'VMware\VMware Workstation' }
        }
        foreach ($directory in $directories) {
            if (-not $directory) { continue }
            $candidate = Join-Path $directory $Name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    if ($Name -in 'ssh.exe', 'sshd.exe', 'ssh-keygen.exe', 'scp.exe' -and $env:SystemRoot) {
        $candidate = Join-Path $env:SystemRoot "System32\OpenSSH\$Name"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    if ($Name -eq 'vmrest.exe') {
        $procPath = Get-Process -Name vmrest -ErrorAction SilentlyContinue | ForEach-Object { $_.Path } |
            Where-Object { $_ } | Select-Object -First 1
        if ($procPath) { return $procPath }
    }
    return $null
}

function Get-LabHostTools {
    [ordered]@{
        vmware_workstation = Find-LabHostExecutable 'vmware.exe' -InWorkstation
        vmrest = Find-LabHostExecutable 'vmrest.exe' -InWorkstation
        terraform = Find-LabHostExecutable 'terraform.exe'
        ssh = Find-LabHostExecutable 'ssh.exe'
    }
}

function Invoke-LabStatus {
    param($Envelope, $Config)
    $tools = Get-LabHostTools
    $api = [ordered]@{
        reachable = $false
        authenticated = $false
        unauthenticated_status = $null
        authenticated_status = $null
    }
    $Envelope.data = [ordered]@{
        tools = $tools
        secrets = $null
        vmrest = $api
        bases = @{ managed_base_checks_available = $false; prepared = @() }
        controller = $null
        vms = @()
    }
    foreach ($name in $tools.Keys) {
        if (-not $tools[$name]) {
            $Envelope.warnings += @{ code = 'host_tool_missing'; message = "Host tool $name was not found."; tool = $name }
        }
    }

    $credentials = Read-LabCredentials $Config.secrets_file
    $Envelope.data.secrets = $credentials.metadata
    if ($credentials.metadata.acl.overly_broad) {
        $Envelope.warnings += @{ code = 'secrets_acl_broad'; message = 'Additional principals can read or control the secrets file. Run lab account --lock.' }
    } elseif ($credentials.metadata.exists -and -not $credentials.metadata.acl.checked) {
        $Envelope.warnings += @{ code = 'secrets_acl_unknown'; message = 'The secrets file ACL could not be inspected.' }
    }

    $null = Test-LabVmrestAuthChallenge -Url $Config.vmrest_url -Evidence $api
    if (-not $credentials.username -or -not $credentials.password) {
        Throw-LabError secrets_missing 'The vmrest credentials are missing or unreadable.' 'Run lab account in an interactive terminal to store the vmrest account.'
    }
    $registered = @(Get-LabVmrestVms -Url $Config.vmrest_url -Credentials $credentials -Evidence $api | Where-Object { $_ })
    $api.authenticated = $true
    $Envelope.data.bases.managed_base_checks_available = $true
    foreach ($image in ((Get-LabImageCatalog).Keys | Sort-Object)) {
        try {
            $base = Get-LabBaseRegistration $Config $registered $image -Optional
            if ($base) { $Envelope.data.bases.prepared += $base }
        } catch {
            $Envelope.warnings += @{ code = 'base_registration_invalid'; message = 'Inspect the base registration and files.'; vm = "$image-base" }
        }
    }
    try { $Envelope.data.controller = Get-LabControllerRecord $Config } catch {
        $Envelope.warnings += @{ code = 'controller_record_invalid'; message = 'The controller record could not be read.' }
    }
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($registeredVm in $registered) {
        $name = [IO.Path]::GetFileNameWithoutExtension($registeredVm.path)
        $power = $null
        try {
            $power = Get-LabVmrestPower -Url $Config.vmrest_url -Credentials $credentials -Id $registeredVm.id
        } catch {
            $Envelope.warnings += @{ code = 'vm_power_unknown'; message = 'vmrest could not confirm the power state.'; vm = $name }
        }
        $rows.Add([ordered]@{ id = $registeredVm.id; path = $registeredVm.path; name = $name; power_state = $power })
    }
    $Envelope.data.vms = $rows.ToArray()
    if ($Envelope.warnings | Where-Object code -eq 'host_tool_missing') {
        Throw-LabError runtime_error 'One or more required host tools are missing.' 'Review data.tools and install or locate the missing executables.'
    }
    return $null
}
