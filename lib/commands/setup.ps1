function Initialize-LabBase {
    param($Envelope, $Config, $Credentials, [string]$Image, [switch]$Recreate)
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    $base = Get-LabBaseRegistration $Config $registered $Image -Optional
    $name = "$Image-base"
    $root = Join-Path $Config.vm_root 'base'
    $directory = Join-Path $root $Image
    $path = Join-Path $directory 'base.vmx'
    $marker = Join-Path $directory '.lab-base'
    Assert-LabSecretsPath $directory
    if ($base) {
        $null = Assert-LabVmOff $Config $Credentials $base.id $name
        if (-not $Recreate) { return $base }
        if (-not [IO.File]::Exists($marker)) {
            Throw-LabError config_error 'The existing base has no lab ownership marker.' 'Inspect the base directory before recreating it.'
        }
    } elseif ([IO.Directory]::Exists($directory) -and -not [IO.File]::Exists($marker)) {
        Throw-LabError config_error "An untracked directory uses the $Image base path." 'Inspect the directory before retrying setup.'
    }

    # Stage the verified replacement before removing an existing base.
    if ($base -or -not [IO.File]::Exists($path) -or -not [IO.File]::Exists((Join-Path $directory 'disk.vmdk'))) {
        $staging = Join-Path $root ('.image-' + [guid]::NewGuid().ToString('N'))
        $Envelope.changed = $true
        $null = [IO.Directory]::CreateDirectory($staging)
        try {
            $null = Initialize-LabBaseFiles $Config $Image $staging
            Write-LabUtf8File (Join-Path $staging '.lab-base') ([guid]::NewGuid().ToString('N'))
            if ($base) {
                $null = Assert-LabVmOff $Config $Credentials $base.id $name
                $null = Remove-LabVmrestVm $Config.vmrest_url $Credentials $base.id
                $survivor = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object {
                    $_.id -eq $base.id -or (Test-LabSamePath $_.path $path)
                })
                if ($survivor.Count) {
                    Throw-LabError runtime_error 'The old base is still registered.' 'Inspect vmrest before retrying setup.'
                }
            }
            $null = Remove-LabVmDirectory $path
            [IO.Directory]::Move($staging, $directory)
        } finally {
            if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
        }
    }
    $Envelope.changed = $true
    $null = Register-LabVmrestVm $Config.vmrest_url $Credentials $name $path
    $registered = @(Get-LabVmrestVms $Config.vmrest_url $Credentials | Where-Object { $_ })
    $base = Get-LabBaseRegistration $Config $registered $Image
    $null = Assert-LabVmOff $Config $Credentials $base.id $name
    return $base
}

function Invoke-LabSetup {
    param($Envelope, $Config, $Options)
    $image = $Options.image
    if (-not $image) { $image = $Config.default_image }
    $null = Get-LabImageProfile $image
    $null = Get-LabImageProfile $Config.default_image
    if ($Config.default_network -notmatch '^VMnet(?:0|[1-9][0-9]?)$') {
        Throw-LabError config_error 'The default network must be a VMnet name.' 'Check lab.json and lab network.'
    }
    $credentials = Get-LabCredentials $Config
    $null = Get-LabVmrestVms $Config.vmrest_url $credentials
    $null = Assert-LabNetwork $Envelope @($Config.default_network)
    $null = Initialize-LabPrivateDirectory $Config.private_dir
    if (-not [IO.File]::Exists((Join-Path $Config.private_dir 'id_ed25519'))) { $Envelope.changed = $true }
    $null = Ensure-LabSshKeypair $Config

    $base = Initialize-LabBase $Envelope $Config $credentials $image -Recreate:$Options.recreate
    $Envelope.data.base = $base
    $controller = Get-LabControllerRecord $Config
    $controllerBase = $base
    if (($Options.recreate -or -not $controller -or $controller.stage -ne 'prepared') -and $image -ne $Config.default_image) {
        $controllerBase = Initialize-LabBase $Envelope $Config $credentials $Config.default_image
    }
    $controllerBase.image = $Config.default_image
    if ($controller -and $controller.stage -eq 'prepared' -and -not $Options.recreate) {
        $registered = @(Get-LabVmrestVms $Config.vmrest_url $credentials | Where-Object { $_ })
        $null = Get-LabMatchedRegistration $registered $controller
        $Envelope.data.controller = @{ name = $controller.name; id = $controller.id; path = $controller.path; prepared = $true }
    } else {
        $Envelope.data.controller = Initialize-LabController $Envelope $Config $credentials $controllerBase -Recreate:$Options.recreate
    }
    return $null
}
