param(
    [ValidateSet('Status', 'Network', 'Install', 'Remove')][string]$Command = 'Status',
    [string[]]$AllowedRemoteAddress,
    [string]$VmrestPath,
    [switch]$IncludeBattery,
    [switch]$SkipPower,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$InformationPreference = 'SilentlyContinue'
$repository = Split-Path -Parent $PSScriptRoot
foreach ($library in 'json', 'network', 'commands/status', 'commands/network') {
    . (Join-Path $repository "lib/$library.ps1")
}

$taskName = 'VMware vmrest API'
$managedDescription = 'Managed by win-vmware-lab host bootstrap.'
$firewallName = 'WinVmwareLab-OpenSSH-In-TCP'
$stockFirewallName = 'OpenSSH-Server-In-TCP'
$sleepSetting = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'
$hibernateSetting = '9d7815a6-7ee4-497e-8888-515a05f02364'
$powercfg = Join-Path $env:SystemRoot 'System32/powercfg.exe'

function Assert-SetupAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Throw-LabError needs_user 'Host changes require an elevated terminal.' 'Run this command as Administrator.'
    }
}

function Get-SetupFirewallRule {
    param([string]$Name)
    Get-NetFirewallRule -PolicyStore PersistentStore | Where-Object Name -eq $Name
}

function Get-SetupTask {
    Get-ScheduledTask | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -eq $taskName }
}

function Get-SetupPower {
    $result = [ordered]@{ ac_sleep_seconds = $null; ac_hibernate_seconds = $null }
    $lines = @(& $powercfg /query SCHEME_CURRENT SUB_SLEEP 2>$null)
    if ($LASTEXITCODE -ne 0) { return $result }
    $field = $null
    $indices = [Collections.Generic.List[long]]::new()
    foreach ($line in $lines + '00000000-0000-0000-0000-000000000000') {
        if ($line -match '\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b') {
            if ($field -and $indices.Count -ge 2) { $result[$field] = $indices[$indices.Count - 2] }
            $field = $null
            $indices.Clear()
            if ($line -match $sleepSetting) { $field = 'ac_sleep_seconds' }
            if ($line -match $hibernateSetting) { $field = 'ac_hibernate_seconds' }
        } elseif ($field -and $line -match '0x([0-9a-f]+)\s*$') {
            $indices.Add([Convert]::ToInt64($Matches[1], 16))
        }
    }
    $result
}

function Test-SetupVmrestPort {
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $connection = $client.ConnectAsync([Net.IPAddress]::Loopback, 8697)
        return ($connection.Wait(1500) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

function Get-SetupStatus {
    param($Envelope)
    $service = Get-Service -Name sshd -ErrorAction SilentlyContinue
    $firewalls = @(try {
        Get-NetFirewallRule -PolicyStore ActiveStore | Where-Object { $_.Name -in $firewallName, $stockFirewallName } |
            ForEach-Object {
                $remote = $_ | Get-NetFirewallAddressFilter
                $port = $_ | Get-NetFirewallPortFilter
                [ordered]@{
                    name = $_.Name
                    enabled = [string]$_.Enabled
                    direction = [string]$_.Direction
                    action = [string]$_.Action
                    protocol = [string]$port.Protocol
                    local_port = @($port.LocalPort)
                    remote_address = @($remote.RemoteAddress)
                }
            }
    } catch {
        $Envelope.warnings += @{ code = 'firewall_unavailable'; message = 'The effective SSH firewall rules could not be read.' }
    })
    $taskData = $null
    try {
        $task = Get-SetupTask
        if ($task) {
            $taskData = [ordered]@{
                name = $task.TaskName
                state = [string]$task.State
                logon_type = [string]$task.Principal.LogonType
                startup_trigger = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger' -and $_.Enabled }).Count -gt 0
                execution_time_limit = $task.Settings.ExecutionTimeLimit
                restart_count = $task.Settings.RestartCount
                restart_interval = $task.Settings.RestartInterval
            }
        }
    } catch {
        $Envelope.warnings += @{ code = 'task_unavailable'; message = 'The vmrest startup task could not be inspected.' }
    }
    $processes = @(Get-Process -Name vmrest -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    try { $power = Get-SetupPower } catch { $power = $null }
    if ($null -eq $power.ac_sleep_seconds -or $null -eq $power.ac_hibernate_seconds) {
        $Envelope.warnings += @{ code = 'power_unavailable'; message = 'Some AC sleep settings could not be read.' }
    }
    $tools = Get-LabHostTools
    if ($taskData -and -not $tools.vmrest) {
        $actionPath = @($task.Actions)[0].Execute
        if ($actionPath -and (Test-Path -LiteralPath $actionPath -PathType Leaf)) { $tools.vmrest = $actionPath }
    }
    $sshdState = $null
    $sshdStartupType = $null
    if ($service) {
        $sshdState = [string]$service.Status
        $sshdStartupType = [string]$service.StartType
    }
    $Envelope.data = [ordered]@{
        sshd = [ordered]@{
            installed = $null -ne $service
            state = $sshdState
            startup_type = $sshdStartupType
            firewall_rules = $firewalls
        }
        vmrest = [ordered]@{ task = $taskData; process_ids = $processes; loopback_8697_reachable = Test-SetupVmrestPort }
        tools = $tools
        power = $power
    }
}

function Get-SetupDefaultRemoteAddress {
    $physical = @(Get-NetAdapter -Physical | Where-Object Status -eq 'Up')
    $routes = @(foreach ($route in Get-NetRoute -DestinationPrefix '0.0.0.0/0', '::/0' -ErrorAction SilentlyContinue) {
        if ($route.InterfaceIndex -notin $physical.ifIndex -or $route.NextHop -in '0.0.0.0', '::') { continue }
        $family = [string]$route.AddressFamily
        $interface = Get-NetIPInterface -InterfaceIndex $route.InterfaceIndex -AddressFamily $family
        [pscustomobject]@{ route = $route; family = $family; metric = $route.RouteMetric + $interface.InterfaceMetric }
    })
    foreach ($family in 'IPv4', 'IPv6') {
        $preferred = @($routes | Where-Object family -eq $family | Sort-Object metric)
        if ($preferred.Count -eq 0) { continue }
        $best = @($preferred | Where-Object metric -eq $preferred[0].metric)
        if (@($best.route.InterfaceIndex | Sort-Object -Unique).Count -ne 1) { break }
        $index = $best[0].route.InterfaceIndex
        $gateway = [Net.IPAddress]::Parse($best[0].route.NextHop)
        $subnets = @(foreach ($address in Get-NetIPAddress -InterfaceIndex $index -AddressFamily $family) {
            if ($address.SkipAsSource -or $address.AddressState -ne 'Preferred') { continue }
            $ip = [Net.IPAddress]::Parse($address.IPAddress)
            if ($ip.IsIPv6LinkLocal -or $address.IPAddress -match '^169\.254\.') { continue }
            $prefix = $address.PrefixLength
            $bytes = $ip.GetAddressBytes()
            if ($prefix -le 0 -or $prefix -ge ($bytes.Length * 8)) { continue }
            $gatewayBytes = $gateway.GetAddressBytes()
            $matchesGateway = $true
            for ($i = 0; $i -lt $bytes.Length; $i++) {
                $bits = [Math]::Max(0, [Math]::Min(8, $prefix - 8 * $i))
                $mask = 255 -band (255 -shl (8 - $bits))
                $bytes[$i] = $bytes[$i] -band $mask
                if ($bytes[$i] -ne ($gatewayBytes[$i] -band $mask)) { $matchesGateway = $false }
            }
            if ($matchesGateway -or $gateway.IsIPv6LinkLocal) { '{0}/{1}' -f [Net.IPAddress]::new($bytes), $prefix }
        })
        $uniqueSubnets = @($subnets | Sort-Object -Unique)
        if ($uniqueSubnets.Count -eq 1) { return $uniqueSubnets[0] }
        if ($uniqueSubnets.Count -gt 1) { break }
    }
    Throw-LabError needs_user 'The default-route LAN subnet could not be determined unambiguously.' 'Pass the intended subnet with -AllowedRemoteAddress.'
}

function Set-SetupPowerTimeouts {
    param([switch]$Battery)
    $modes = @('/setacvalueindex')
    if ($Battery) { $modes += '/setdcvalueindex' }
    foreach ($mode in $modes) {
        foreach ($setting in $sleepSetting, $hibernateSetting) {
            $null = & $powercfg $mode SCHEME_CURRENT SUB_SLEEP $setting 0 2>$null
            if ($LASTEXITCODE -ne 0) {
                Throw-LabError runtime_error 'Could not update a sleep timeout.' 'Run setup Status to inspect the current power settings.'
            }
        }
    }
    $null = & $powercfg /setactive SCHEME_CURRENT 2>$null
    if ($LASTEXITCODE -ne 0) {
        Throw-LabError runtime_error 'Could not activate the updated power settings.' 'Run setup Status to inspect the current power settings.'
    }
}

function Initialize-SetupSshKeys {
    param($Envelope)
    $adminKeys = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    $userKeys = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    $sshd = Join-Path $env:SystemRoot 'System32/OpenSSH/sshd.exe'
    $verified = $false
    if (Test-Path -LiteralPath $sshd -PathType Leaf) {
        try {
            $configuration = @(& $sshd -T -C "user=$env:USERNAME,host=localhost,addr=127.0.0.1" 2>$null)
            $verified = $LASTEXITCODE -eq 0 -and $configuration -contains 'pubkeyauthentication yes'
        } catch {
            # Preserve the server configuration and report limited evidence.
        }
    }
    if (-not $verified) {
        $Envelope.warnings += @{ code = 'ssh_pubkey_unverified'; message = 'Could not verify public-key authentication for this account. Check the OpenSSH server configuration.' }
    }
    if (Test-Path -LiteralPath $adminKeys -PathType Leaf) {
        $item = Get-Item -LiteralPath $adminKeys -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Throw-LabError needs_user 'The administrator authorized keys file uses a filesystem link.' 'Review the OpenSSH key file and its permissions manually.'
        }
        $acl = Get-Acl -LiteralPath $adminKeys
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
            $acl.RemoveAccessRuleSpecific($rule)
        }
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
            $identity = [Security.Principal.SecurityIdentifier]::new($sid)
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl', 'Allow'))
        }
        $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        $null = Set-Acl -LiteralPath $adminKeys -AclObject $acl
    } else {
        $Envelope.warnings += @{ code = 'ssh_authorized_keys_missing'; message = 'Place the intended administrator public key in ProgramData\ssh\administrators_authorized_keys, or use the intended standard account and its .ssh\authorized_keys file.' }
    }
    if (-not (Test-Path -LiteralPath $userKeys -PathType Leaf)) {
        $Envelope.warnings += @{ code = 'ssh_user_keys_missing'; message = 'The current profile has no per-user authorized_keys file. Standard user accounts need their own key file.' }
    }
}

function Invoke-SetupInstall {
    param($Envelope)
    Assert-SetupAdministrator
    $path = $VmrestPath
    if ($path) {
        $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path)
    } else {
        $path = Find-LabHostExecutable 'vmrest.exe' -InWorkstation
    }
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf) -or
        [IO.Path]::GetFileName($path) -ne 'vmrest.exe' -or $path.StartsWith('\\')) {
        Throw-LabError needs_user 'A local vmrest.exe was not found.' 'Install VMware Workstation or pass the local executable with -VmrestPath.'
    }
    $scope = $AllowedRemoteAddress
    if (-not $scope) { $scope = @(Get-SetupDefaultRemoteAddress) }
    $task = Get-SetupTask
    $rule = Get-SetupFirewallRule $firewallName
    if (($task -and $task.Description -ne $managedDescription) -or ($rule -and $rule.Description -ne $managedDescription)) {
        Throw-LabError needs_user 'An existing task or firewall rule uses a managed name.' 'Inspect the existing resource before adopting or replacing it.'
    }

    $Envelope.changed = $true
    Write-LabLog 'Ensuring OpenSSH Server is installed.'
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        $installed = Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
        if ($installed.RestartNeeded) {
            Throw-LabError needs_user 'OpenSSH Server installation requires a restart.' 'Restart the host and rerun setup Install.'
        }
    }

    Write-LabLog 'Applying the SSH firewall scope.'
    $ruleSettings = @{
        Enabled = 'True'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'
        Protocol = 'TCP'; LocalPort = '22'; RemoteAddress = $scope
    }
    if ($rule) {
        $null = Set-NetFirewallRule -InputObject $rule @ruleSettings
    } else {
        $ruleSettings.Name = $firewallName
        $ruleSettings.DisplayName = 'Lab OpenSSH Server (SSH)'
        $ruleSettings.Description = $managedDescription
        $ruleSettings.PolicyStore = 'PersistentStore'
        $null = New-NetFirewallRule @ruleSettings
    }
    $effective = Get-NetFirewallRule -PolicyStore ActiveStore -Name $firewallName -ErrorAction SilentlyContinue
    if (-not $effective -or $effective.Enabled -ne 'True') {
        Throw-LabError needs_user 'The scoped SSH rule is absent from effective firewall policy.' 'Check whether firewall policy allows the local SSH rule.'
    }
    $stock = Get-SetupFirewallRule $stockFirewallName
    if ($stock -and $stock.Enabled -eq 'True') {
        $null = Disable-NetFirewallRule -InputObject $stock
    }
    $null = Set-Service -Name sshd -StartupType Automatic
    $null = Start-Service -Name sshd
    Initialize-SetupSshKeys $Envelope

    Write-LabLog 'Registering the vmrest startup task.'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $action = New-ScheduledTaskAction -Execute $path -WorkingDirectory ([IO.Path]::GetDirectoryName($path))
    $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType S4U
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $taskSettings = @{
        ExecutionTimeLimit = [TimeSpan]::Zero
        RestartCount = 5
        RestartInterval = [TimeSpan]::FromMinutes(1)
        AllowStartIfOnBatteries = $true
        DontStopIfGoingOnBatteries = $true
    }
    $registration = @{
        TaskPath = '\'; TaskName = $taskName; Description = $managedDescription
        Action = $action; Principal = $principal; Trigger = $trigger
        Settings = New-ScheduledTaskSettingsSet @taskSettings
    }
    $null = Register-ScheduledTask @registration -Force

    if (-not $SkipPower) {
        Write-LabLog 'Disabling sleep and hibernate timeouts.'
        Set-SetupPowerTimeouts -Battery:$IncludeBattery
    }
    $Envelope.data = [ordered]@{ task = $taskName; ssh_remote_address = @($scope); power_updated = -not $SkipPower }
}

function Invoke-SetupRemove {
    param($Envelope)
    Assert-SetupAdministrator
    $task = Get-SetupTask
    $rule = Get-SetupFirewallRule $firewallName
    if (($task -and $task.Description -ne $managedDescription) -or ($rule -and $rule.Description -ne $managedDescription)) {
        Throw-LabError needs_user 'An existing task or firewall rule uses a managed name.' 'Inspect the existing resource before removing it.'
    }
    if ($task) {
        $Envelope.changed = $true
        $null = Unregister-ScheduledTask -InputObject $task -Confirm:$false
    }
    if ($rule) {
        $Envelope.changed = $true
        $stock = Get-SetupFirewallRule $stockFirewallName
        if ($stock -and $stock.Enabled -eq 'False') {
            $null = Enable-NetFirewallRule -InputObject $stock
        }
        $null = Remove-NetFirewallRule -InputObject $rule
    }
    $Envelope.data = @{ task_removed = [bool]$task; firewall_rule_removed = [bool]$rule }
}

$envelope = New-LabEnvelope $Command.ToLowerInvariant()
$exitCode = 0
try {
    switch ($Command) {
        'Status' { Get-SetupStatus $envelope }
        'Network' { Invoke-LabNetwork $envelope }
        'Install' { Invoke-SetupInstall $envelope }
        'Remove' { Invoke-SetupRemove $envelope }
    }
} catch {
    $exitCode = Set-LabEnvelopeError $envelope $_.Exception
    if ($envelope.changed) { Write-LabLog 'Host changes may be partial. Run setup Status to check them.' }
}
if ($Json) {
    Write-LabEnvelope $envelope
} else {
    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $envelope -Depth 20))
}
exit $exitCode
