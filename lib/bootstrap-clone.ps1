param([switch]$LibraryOnly)

function Initialize-LabClone {
    param($Config, $Credentials, $Vm, [switch]$InstallAnsible)
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_.id -eq $Vm.id })
    if ($registered.Count -ne 1 -or -not (Test-LabSamePath $registered[0].path $Vm.path)) {
        Throw-LabError config_error "The registered VMX for $($Vm.name) is outside its expected location." 'Match vm_root to the Workstation default VM location and inspect the registration.'
    }
    $null = Assert-LabVmOff $Config $Credentials $Vm.id $Vm.name
    Assert-LabSecretsPath $Vm.path
    $entries = Read-LabVmx $Vm.path
    $directory = [IO.Path]::GetDirectoryName($Vm.path)
    $scratch = New-LabPrivateScratch $Config.private_dir
    $keyDirectory = Join-Path $directory '.lab-guest'
    try {
        $null = Initialize-LabPrivateDirectory $keyDirectory
        $hostKey = Join-Path $keyDirectory 'ssh_host_ed25519_key'
        if (-not [IO.File]::Exists($hostKey)) {
            $tempKey = Join-Path $scratch 'host-key'
            $null = New-LabEd25519Keypair $tempKey
            [IO.File]::Move($tempKey, $hostKey)
        }
        # Derive the public key from the persistent private key on each retry.
        $keyResult = Invoke-LabProcess (Get-LabExecutable 'ssh-keygen.exe') @('-y', '-f', $hostKey)
        if ($keyResult.exit_code -ne 0 -or $keyResult.stdout.Trim() -notmatch '^ssh-ed25519 ') {
            Throw-LabError runtime_error 'Could not read the clone host public key.' 'Inspect the private guest key directory.'
        }
        $hostPublic = $keyResult.stdout.Trim()
        $public = (Read-LabUtf8File (Join-Path $Config.private_dir 'id_ed25519.pub')).Trim()
        $source = Join-Path $scratch 'seed'
        $null = [IO.Directory]::CreateDirectory($source)
        $oracle = $Vm.image -eq 'oraclelinux-8'
        if ($oracle) {
            $modules = [IO.Path]::Combine($Config.vm_root, 'base', $Vm.image, 'kernel-uek-modules.rpm')
            if (-not [IO.File]::Exists($modules)) {
                Throw-LabError config_error 'The Oracle Linux base is missing its offline network driver package.' 'Prepare the Oracle Linux base with lab setup.'
            }
            [IO.File]::Copy($modules, (Join-Path $source 'kernel-uek-modules.rpm'))
        }
        # A new network configuration is a new NoCloud instance. The host key remains pinned.
        $instance = ConvertTo-LabJson -Value @($Vm.id, $Vm.network, $Vm.ip, $Vm.gateway, @($Vm.dns))
        $hasher = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($instance))).Replace('-', '').ToLowerInvariant() }
        finally { $hasher.Dispose() }
        $ifaceName = if ($Vm.image -like 'oraclelinux-*') { 'eth0' } else { 'labnic' }
        $null = Write-LabCloudInit -Directory $source -Name $Vm.name -InstanceId "lab-$digest" -PublicKey $public `
            -HostPrivateKey (Read-LabUtf8File $hostKey) -HostPublicKey $hostPublic -Ip $Vm.ip -Gateway $Vm.gateway `
            -Dns $Vm.dns -InstallAnsible:$InstallAnsible -OracleModules:$oracle -InterfaceName $ifaceName

        $updates = Get-LabCloneNetworkEntries $Vm.network
        $updates['ide1:0.present'] = 'TRUE'
        $updates['ide1:0.startConnected'] = 'TRUE'
        $updates['ide1:0.deviceType'] = 'cdrom-image'
        $updates['ide1:0.fileName'] = 'seed.iso'
        if ($entries['ide1:0.present'] -eq 'TRUE' -and $entries['ide1:0.fileName'] -ne 'seed.iso') {
            Throw-LabError config_change_requires_off 'The seed ISO slot is occupied.' 'Detach the existing media from ide1:0 while the VM is off.'
        }
        if ($Vm.disk_gb) {
            $disks = @($entries.Keys | Where-Object { $_ -match '^(?:scsi|sata|ide|nvme)\d+:\d+\.fileName$' -and $entries[$_] -like '*.vmdk' })
            if ($disks.Count -ne 1 -or [IO.Path]::GetFileName($entries[$disks[0]]) -ne $entries[$disks[0]]) {
                Throw-LabError config_error 'Expected one local boot disk for expansion.' 'Inspect the VMX disk entries and snapshots.'
            }
            $disk = Join-Path $directory $entries[$disks[0]]
            Assert-LabSecretsPath $disk
            $capacity = Get-LabDiskCapacity $disk
            $requested = [long]$Vm.disk_gb * 1073741824
            if ($requested -lt $capacity) {
                Throw-LabError config_error 'The declared disk size is smaller than the current disk.' 'Set disk_gb to the current capacity or a larger size.'
            }
            if ($requested -gt $capacity) {
                $null = Invoke-LabTool (Get-LabExecutable 'vmware-vdiskmanager.exe' -InWorkstation) @('-x', "$($Vm.disk_gb)GB", $disk)
            }
        }
        $null = New-LabSeedIso -SourceDirectory $source -OutputPath (Join-Path $directory 'seed.iso')
        $null = Set-LabVmxEntries $Vm.path $updates
        # Publish the key beside the clone, then let the serialized caller update known_hosts.
        $null = Write-LabAtomicFile (Join-Path $keyDirectory 'host.pub') ($hostPublic + "`n") -Private
    } finally { [IO.Directory]::Delete($scratch, $true) }
    return $null
}

if (-not $LibraryOnly) {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    try {
        foreach ($library in 'json', 'config', 'vmrest', 'commands/account', 'commands/status', 'runtime', 'ssh', 'vmx', 'iso', 'cloudinit') {
            . (Join-Path $PSScriptRoot "$library.ps1")
        }
        $Vm = ConvertFrom-Json -InputObject $env:LAB_BOOTSTRAP_JSON
        $Config = @{ vmrest_url = $Vm.vmrest_url; private_dir = $Vm.private_dir; vm_root = $Vm.vm_root }
        $Credentials = @{ username = $env:TF_VAR_vmrest_user; password = $env:TF_VAR_vmrest_password }
        [Environment]::SetEnvironmentVariable('TF_VAR_vmrest_user', $null, 'Process')
        [Environment]::SetEnvironmentVariable('TF_VAR_vmrest_password', $null, 'Process')
        $null = Initialize-LabClone $Config $Credentials $Vm
    } catch {
        $failure = New-LabEnvelope 'bootstrap'
        $null = Set-LabEnvelopeError $failure $_.Exception
        Write-LabLog ("Bootstrap failed: {0} {1}" -f $failure.error.message, $failure.error.hint)
        exit 1
    }
}
