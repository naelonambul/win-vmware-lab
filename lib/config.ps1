function Resolve-LabPath {
    param([string]$Value, [string]$BaseDirectory)
    $path = [Environment]::ExpandEnvironmentVariables($Value)
    if ($path -match '%[^%]+%') { throw [ArgumentException]::new('Unresolved environment variable.') }
    if (-not [IO.Path]::IsPathRooted($path)) {
        $path = [IO.Path]::Combine($BaseDirectory, $path)
    }
    [IO.Path]::GetFullPath($path)
}

function Get-LabConfig {
    param([string]$Repository)
    try {
        $userProfile = [Environment]::GetFolderPath('UserProfile')
        if ($env:USERPROFILE) { $userProfile = $env:USERPROFILE }
        $config = [ordered]@{
            vm_root = [IO.Path]::Combine($userProfile, 'Documents', 'Virtual Machines')
            private_dir = [IO.Path]::Combine($userProfile, '.config', 'win-vmware-lab')
            secrets_file = $null
            vmrest_url = 'http://127.0.0.1:8697/api'
            default_network = 'VMnet0'
            default_gateway = $null
            default_dns = @()
            default_image = 'ubuntu-24.04'
        }
        $path = Join-Path $Repository 'lab.json'
        if ($env:LAB_CONFIG_FILE) { $path = Resolve-LabPath $env:LAB_CONFIG_FILE $Repository }
        if (Test-Path -LiteralPath $path) {
            $raw = Read-LabUtf8File $path
            $values = ConvertFrom-Json -InputObject $raw
            if ($raw -notmatch '^\s*\{' -or $values -isnot [pscustomobject]) {
                throw [ArgumentException]::new('Expected a JSON object.')
            }
            foreach ($field in @($config.Keys)) {
                if ($null -eq $values.PSObject.Properties[$field]) { continue }
                $value = $values.$field
                if ($field -eq 'default_dns') {
                    if ($value -isnot [array]) { throw [ArgumentException]::new('Expected an array.') }
                    foreach ($entry in $value) {
                        if ($entry -isnot [string] -or [string]::IsNullOrWhiteSpace($entry)) {
                            throw [ArgumentException]::new('Expected DNS strings.')
                        }
                    }
                } elseif ($field -ne 'default_gateway' -or $null -ne $value) {
                    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
                        throw [ArgumentException]::new('Expected a string.')
                    }
                    $value = [Environment]::ExpandEnvironmentVariables($value)
                }
                $config[$field] = $value
            }
        } elseif ($env:LAB_CONFIG_FILE) {
            throw [IO.FileNotFoundException]::new()
        }
        $base = [IO.Path]::GetDirectoryName($path)
        $config.vm_root = Resolve-LabPath $config.vm_root $base
        $config.private_dir = Resolve-LabPath $config.private_dir $base
        if (-not $config.secrets_file) { $config.secrets_file = Join-Path $config.private_dir 'secrets.env' }
        $config.secrets_file = Resolve-LabPath $config.secrets_file $base

        $repositoryPrefix = $Repository.TrimEnd([char[]]@('\', '/')) + [IO.Path]::DirectorySeparatorChar
        if ($config.secrets_file.StartsWith('\\') -or $config.secrets_file.StartsWith($repositoryPrefix, [StringComparison]::OrdinalIgnoreCase) -or
            $config.secrets_file -eq $Repository) {
            throw [ArgumentException]::new('Secrets must be stored outside the repository.')
        }
        [uri]$uri = $null
        if (-not [uri]::TryCreate($config.vmrest_url, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -notin 'http', 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            ($uri.Scheme -eq 'http' -and -not $uri.IsLoopback)) {
            throw [ArgumentException]::new('Invalid API URL.')
        }
        $config.vmrest_url = $uri.AbsoluteUri.TrimEnd('/')
        $config
    } catch {
        Throw-LabError config_error 'Could not load the lab configuration.' 'Check lab.json or LAB_CONFIG_FILE, field types, and paths. Keep secrets outside the repository and use loopback HTTP or HTTPS for vmrest.'
    }
}

function Get-LabTrustedFileSids {
    @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544')
}

function Get-LabSecretsAcl {
    param([string]$Path)
    $acl = Get-Acl -LiteralPath $Path
    $trusted = Get-LabTrustedFileSids
    $readRights = [Security.AccessControl.FileSystemRights]::ReadData -bor
        [Security.AccessControl.FileSystemRights]::ChangePermissions -bor
        [Security.AccessControl.FileSystemRights]::TakeOwnership
    $broad = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted
    foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and ($rule.FileSystemRights -band $readRights) -and
            $rule.IdentityReference.Value -notin $trusted) {
            $broad = $true
        }
    }
    [ordered]@{ checked = $true; overly_broad = $broad }
}

function Assert-LabSecretsPath {
    param([string]$Path)
    # Do not follow a junction or symbolic link into an unintended secrets location.
    $candidate = $Path
    while ($candidate) {
        $item = Get-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue
        if ($null -ne $item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Throw-LabError config_error 'The secrets path uses a filesystem link.' 'Set secrets_file to a direct path outside the repository.'
        }
        $candidate = [IO.Path]::GetDirectoryName($candidate)
    }
}

function Read-LabCredentials {
    param([string]$Path)
    $result = @{
        username = $null
        password = $null
        metadata = [ordered]@{
            exists = $false
            readable = $false
            variables = [ordered]@{ VMWS_USERNAME = $false; VMWS_USER = $false; VMWS_PASSWORD = $false }
            acl = [ordered]@{ checked = $false; overly_broad = $null }
        }
    }
    Assert-LabSecretsPath $Path
    $result.metadata.exists = Test-Path -LiteralPath $Path -PathType Leaf
    if (-not $result.metadata.exists) { return $result }
    try {
        $result.metadata.acl = Get-LabSecretsAcl $Path
    } catch {
        # Access to ACL metadata may be restricted independently of file contents.
    }
    try {
        $entries = @{}
        foreach ($line in [IO.File]::ReadAllLines($Path, [Text.UTF8Encoding]::new($false))) {
            if ($line -match '^\s*(VMWS_USERNAME|VMWS_USER|VMWS_PASSWORD)\s*=(.*)$') {
                $entries[$Matches[1]] = $Matches[2]
            }
        }
        foreach ($name in @($result.metadata.variables.Keys)) {
            $result.metadata.variables[$name] = -not [string]::IsNullOrEmpty($entries[$name])
        }
        $result.username = $entries['VMWS_USERNAME']
        if (-not $result.username) { $result.username = $entries['VMWS_USER'] }
        $result.password = $entries['VMWS_PASSWORD']
        $result.metadata.readable = $true
    } catch {
        # Only presence and readability are reported.
    }
    $result
}
