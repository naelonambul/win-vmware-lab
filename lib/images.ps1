function Get-LabImageCatalog {
    $noble = 'https://cloud-images.ubuntu.com/noble/current'
    $jammy = 'https://cloud-images.ubuntu.com/jammy/current'
    $debian = 'https://cdimage.debian.org/cdimage/cloud/trixie/latest'
    return @{
        'ubuntu-24.04' = @{
            url = "$noble/noble-server-cloudimg-amd64.ova"; checksum_url = "$noble/SHA256SUMS"
            algorithm = 'SHA256'; guest_os = 'ubuntu-64'; format = 'ova'; firmware = 'efi'
        }
        'ubuntu-22.04' = @{
            url = "$jammy/jammy-server-cloudimg-amd64.ova"; checksum_url = "$jammy/SHA256SUMS"
            algorithm = 'SHA256'; guest_os = 'ubuntu-64'; format = 'ova'; firmware = 'efi'
        }
        'debian-13' = @{
            url = "$debian/debian-13-generic-amd64.tar.xz"; checksum_url = "$debian/SHA512SUMS"
            algorithm = 'SHA512'; guest_os = 'debian12-64'; format = 'raw-archive'; firmware = 'efi'
        }
        'oraclelinux-8' = @{
            url = 'https://yum.oracle.com/templates/OracleLinux/OL8/u10/x86_64/OL8U10_x86_64-aws-b288.vmdk'
            checksum_url = 'https://yum.oracle.com/oracle-linux-templates.html'
            sha256 = '6ae69f742ab3e88bf0ce2039c7c7f0a3aed14b080b9931e3c3fd9269fd2dead7'
            modules_url = 'https://yum.oracle.com/repo/OracleLinux/OL8/UEKR7/x86_64/getPackage/kernel-uek-modules-5.15.0-320.202.8.5.el8uek.x86_64.rpm'
            modules_sha256 = 'c51b2181df065f85601a441fe9567831246ee206f9e2781d379657d2b5be500c'
            algorithm = 'SHA256'; guest_os = 'oraclelinux8-64'; format = 'vmdk'; firmware = 'bios'
        }
        'oraclelinux-9' = @{
            url = 'https://yum.oracle.com/templates/OracleLinux/OL9/u8/x86_64/OL9U8_x86_64-aws-b294.vmdk'
            checksum_url = 'https://yum.oracle.com/oracle-linux-templates.html'
            sha256 = '803f0554c4b5308404e522deb3e1d607f8390c265333c426773bca7c1ea8a07d'
            algorithm = 'SHA256'; guest_os = 'oraclelinux9-64'; format = 'vmdk'; firmware = 'bios'
        }
    }
}

function Get-LabImageProfile {
    param([string]$Image)
    $catalog = Get-LabImageCatalog
    if (-not ($catalog.Keys -ccontains $Image)) { Throw-LabError config_error "Unknown lab image '$Image'." 'Choose an image from lab describe.' }
    return $catalog[$Image]
}

function Save-LabImageDownload {
    param([string]$Url, [string]$Destination)
    $null = Invoke-LabTool (Get-LabExecutable 'curl.exe') @('--fail', '--location', '--proto', '=https',
        '--proto-redir', '=https', '--silent', '--show-error', '--retry', '2', '--output', $Destination, $Url)
    return
}

function Initialize-LabBaseFiles {
    param($Config, [string]$Image, [string]$Directory)
    $profile = Get-LabImageProfile $Image
    $scratch = New-LabPrivateScratch $Config.private_dir
    try {
        $fileName = [IO.Path]::GetFileName($profile.url)
        $archive = Join-Path $scratch $fileName
        $expected = $profile.sha256
        if (-not $expected) {
            $checksums = Join-Path $scratch 'checksums'
            $null = Save-LabImageDownload $profile.checksum_url $checksums
            $checkPattern = '^([a-fA-F0-9]+)\s+\*?(?:\./)?' + [regex]::Escape($fileName) + '$'
            $rows = @([IO.File]::ReadAllLines($checksums) | Where-Object { $_ -match $checkPattern })
            if ($rows.Count -ne 1) {
                Throw-LabError runtime_error 'The image checksum list has no unique entry.' 'Check the upstream image catalog.'
            }
            $expected = [regex]::Match($rows[0], $checkPattern).Groups[1].Value
        }
        Write-LabLog "Downloading and verifying $Image."
        $null = Save-LabImageDownload $profile.url $archive
        if ((Get-FileHash -LiteralPath $archive -Algorithm $profile.algorithm).Hash -ne $expected) {
            Throw-LabError runtime_error "Checksum verification failed for $Image." 'Retry after verifying the upstream image and checksum.'
        }

        $source = $archive
        if ($profile.format -ne 'vmdk') {
            $tar = Get-LabExecutable 'tar.exe'
            $listing = Invoke-LabProcess $tar @('-tf', $archive)
            if ($listing.exit_code -ne 0) { Throw-LabError runtime_error 'Could not list the cloud image archive.' 'Check the native tar installation and archive format.' }
            $members = @($listing.stdout -split '\r?\n')
            $pattern = '^(?:\./)?[A-Za-z0-9_.-]+\.vmdk$'
            if ($profile.format -eq 'raw-archive') { $pattern = '^(?:\./)?disk\.raw$' }
            $disks = @($members | Where-Object { $_ -match $pattern })
            if ($disks.Count -ne 1) { Throw-LabError runtime_error 'Expected one supported disk in the cloud image archive.' 'Inspect the upstream image format.' }
            $null = Invoke-LabTool $tar @('-xf', $archive, '-C', $scratch, '--', $disks[0])
            $source = Join-Path $scratch ([IO.Path]::GetFileName($disks[0]))
            Assert-LabSecretsPath $source
        }
        if ($profile.format -eq 'raw-archive') {
            # Describe the raw disk as a flat extent, then convert it to a growable VMDK.
            $length = (Get-Item -LiteralPath $source).Length
            if ($length -le 0 -or $length % 512) {
                Throw-LabError runtime_error 'The raw image size is not sector aligned.' 'Inspect the upstream archive.'
            }
            $sectors = [long]($length / 512)
            $source = Join-Path $scratch 'raw.vmdk'
            Write-LabUtf8File $source @"
# Disk DescriptorFile
version=1
CID=fffffffe
parentCID=ffffffff
createType="monolithicFlat"

RW $sectors FLAT "disk.raw" 0

ddb.adapterType = "lsilogic"
"@
        }

        $null = Invoke-LabTool (Get-LabExecutable 'vmware-vdiskmanager.exe' -InWorkstation) @('-r', $source, '-t', '0', (Join-Path $Directory 'disk.vmdk'))
        $vmx = Join-Path $Directory 'base.vmx'
        Write-LabUtf8File $vmx @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "19"
displayName = "$Image-base"
guestOS = "$($profile.guest_os)"
annotation = ""
firmware = "$($profile.firmware)"
uefi.secureBoot.enabled = "FALSE"
numvcpus = "2"
memsize = "2048"
scsi0.present = "TRUE"
scsi0.virtualDev = "lsilogic"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "disk.vmdk"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
ethernet0.addressType = "generated"
"@
        $null = Set-LabVmxEntries $vmx (Get-LabCloneNetworkEntries 'VMnet0')
        if ($profile.modules_url) {
            $modules = Join-Path $Directory 'kernel-uek-modules.rpm'
            $null = Save-LabImageDownload $profile.modules_url $modules
            if ((Get-FileHash -LiteralPath $modules -Algorithm SHA256).Hash -ne $profile.modules_sha256) {
                Throw-LabError runtime_error 'Oracle Linux driver package checksum verification failed.' 'Verify the matching kernel modules package in the Oracle catalog.'
            }
        }
    } finally { [IO.Directory]::Delete($scratch, $true) }
    return $null
}

function Get-LabBaseRegistration {
    param($Config, [object[]]$Registered, [string]$Image, [switch]$Optional)
    $path = [IO.Path]::Combine($Config.vm_root, 'base', $Image, 'base.vmx')
    $name = "$Image-base"
    $matches = @(foreach ($vm in $Registered) {
        $samePath = Test-LabSamePath $vm.path $path
        $sameName = [IO.Path]::GetFileNameWithoutExtension($vm.path) -eq $name
        if (-not $sameName -and [IO.File]::Exists($vm.path)) {
            try { $sameName = (Read-LabVmx $vm.path)['displayName'] -eq $name } catch {
                # Some unrelated registrations may be inaccessible to this user.
            }
        }
        if ($sameName -or $samePath) { $vm }
    })
    if ($Optional -and $matches.Count -eq 0) { return $null }
    if ($matches.Count -ne 1 -or -not (Test-LabSamePath $matches[0].path $path) -or
        -not [IO.File]::Exists($path) -or (Read-LabVmx $path)['displayName'] -ne $name) {
        Throw-LabError config_error "Expected one $name registration at its prepared VMX path." 'Inspect duplicate or misplaced registrations, then run lab setup for the image.'
    }
    return @{ id = $matches[0].id; name = $name; path = $path }
}
