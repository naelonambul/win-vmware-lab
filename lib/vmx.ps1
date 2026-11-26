function Read-LabVmx {
    param([string]$Path)
    $entries = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.UTF8Encoding]::new($false, $true))) {
        if ($line -match '^\s*([^\s#=]+)\s*=\s*"(.*)"\s*$') { $entries[$Matches[1]] = $Matches[2] }
    }
    return $entries
}

function Set-LabVmxEntries {
    param([string]$Path, [System.Collections.IDictionary]$Entries)
    $lines = [Collections.Generic.List[string]]::new()
    $written = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.UTF8Encoding]::new($false, $true))) {
        if ($line -match '^\s*([^\s#=]+)\s*=' -and $Entries.Contains($Matches[1])) {
            $key = $Matches[1]
            if ($written.ContainsKey($key) -or $null -eq $Entries[$key]) { continue }
            $line = '{0} = "{1}"' -f $key, $Entries[$key]
            $written[$key] = $true
        }
        $lines.Add($line)
    }
    foreach ($key in $Entries.Keys) {
        if (-not $written.ContainsKey($key) -and $null -ne $Entries[$key]) {
            $lines.Add(('{0} = "{1}"' -f $key, $Entries[$key]))
        }
    }
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllLines($temporary, $lines.ToArray(), [Text.UTF8Encoding]::new($false))
        Move-LabFileIntoPlace $temporary $Path
    } finally { [IO.File]::Delete($temporary) }
    return $null
}

function Get-LabVmxNetworkSummary {
    param([string]$Path)
    $entries = Read-LabVmx $Path
    $type = $entries['ethernet0.connectionType']
    $vnet = $entries['ethernet0.vnet']
    if ($type -eq 'bridged' -and -not $vnet) { $vnet = 'VMnet0' }
    $mac = $entries['ethernet0.address']
    if (-not $mac) { $mac = $entries['ethernet0.generatedAddress'] }
    return @{ connection_type = $type; vnet = $vnet; mac = $mac; present = $entries['ethernet0.present'] -eq 'TRUE' }
}

function Get-LabCloneNetworkEntries {
    param([string]$Network)
    $type = 'bridged'
    $vnet = $null
    if ($Network -ne 'VMnet0') { $type = 'custom'; $vnet = $Network }
    return @{
        'pciBridge0.present' = 'TRUE'
        'pciBridge4.present' = 'TRUE'
        'pciBridge4.virtualDev' = 'pcieRootPort'
        'pciBridge4.functions' = '8'
        'ethernet0.present' = 'TRUE'
        'ethernet0.startConnected' = 'TRUE'
        'ethernet0.virtualDev' = 'vmxnet3'
        'ethernet0.connectionType' = $type
        'ethernet0.vnet' = $vnet
    }
}

function Get-LabDiskCapacity {
    param([string]$Path)
    $stream = [IO.File]::OpenRead($Path)
    $reader = [IO.BinaryReader]::new($stream)
    try {
        if ($reader.ReadUInt32() -eq 0x564d444b) {
            $stream.Position = 12
            return ([long]$reader.ReadUInt64() * 512)
        }
        if ($stream.Length -le 1048576) {
            $descriptor = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path))
            $extents = [regex]::Matches($descriptor, '(?m)^RW\s+(\d+)\s+')
            if ($extents.Count) {
                $sectors = [long]0
                foreach ($extent in $extents) { $sectors += [long]$extent.Groups[1].Value }
                return ($sectors * 512)
            }
        }
    } finally { $reader.Dispose() }
    Throw-LabError config_error 'Could not determine the VMDK capacity.' 'Inspect the disk descriptor before changing disk_gb.'
}
