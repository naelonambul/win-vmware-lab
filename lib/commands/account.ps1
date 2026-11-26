function Set-LabSecretsAcl {
    param([string]$Path)
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $acl.RemoveAccessRuleSpecific($rule)
    }
    Add-LabPrivateFileRules $acl
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]) -ne $owner) {
        $acl.SetOwner($owner)
    }
    $null = Set-Acl -LiteralPath $Path -AclObject $acl
}

function Add-LabPrivateFileRules {
    param([Security.AccessControl.FileSecurity]$Acl)
    foreach ($sid in (Get-LabTrustedFileSids | Select-Object -Unique)) {
        $identity = [Security.Principal.SecurityIdentifier]::new($sid)
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl', 'Allow')
        $Acl.AddAccessRule($rule)
    }
}

function Read-LabAccountInput {
    param([string]$Prompt)
    $value = [Text.StringBuilder]::new()
    $previous = [Console]::TreatControlCAsInput
    try {
        [Console]::TreatControlCAsInput = $true
        Write-LabLog $Prompt
        while ($true) {
            try {
                $key = [Console]::ReadKey($true)
            } catch {
                Throw-LabError needs_user 'Credential entry requires an interactive terminal.' 'Run lab account in a console with a TTY.'
            }
            if ($key.Key -eq 'C' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                Throw-LabError runtime_error 'Account entry was interrupted.' 'Rerun lab account when ready.' -Interrupted 130
            }
            if ($key.Key -eq 'Enter') { return $value.ToString() }
            if ($key.Key -eq 'Backspace') {
                if ($value.Length -gt 0) {
                    $value.Length--
                }
            } elseif (-not [char]::IsControl($key.KeyChar)) {
                [void]$value.Append($key.KeyChar)
            }
        }
    } finally {
        [void]$value.Clear()
        [Console]::TreatControlCAsInput = $previous
    }
}

function Write-LabCredentials {
    param([string]$Path, [string]$Username, [string]$Password)
    $directory = [IO.Path]::GetDirectoryName($Path)
    $exists = [IO.File]::Exists($Path)
    $lines = @()
    if ($exists) {
        $lines = @([IO.File]::ReadAllLines($Path, [Text.UTF8Encoding]::new($false)) |
            Where-Object { $_ -notmatch '^\s*(VMWS_USERNAME|VMWS_USER|VMWS_PASSWORD)\s*=' })
        Set-LabSecretsAcl $Path
    }
    $lines += "VMWS_USERNAME=$Username", "VMWS_PASSWORD=$Password"
    $null = [IO.Directory]::CreateDirectory($directory)
    $temporary = [IO.Path]::Combine($directory, '.lab-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $acl = [Security.AccessControl.FileSecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    Add-LabPrivateFileRules $acl
    $stream = [IO.FileStream]::new($temporary, [IO.FileMode]::CreateNew,
        [Security.AccessControl.FileSystemRights]::Write, [IO.FileShare]::None, 4096,
        [IO.FileOptions]::None, $acl)
    try {
        try {
            $content = ($lines -join [Environment]::NewLine) + [Environment]::NewLine
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
        if ($exists) {
            [IO.File]::Replace($temporary, $Path, [NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $Path)
        }
    } finally {
        [IO.File]::Delete($temporary)
    }
}

function Invoke-LabAccount {
    param($Envelope, $Config, [switch]$Lock)
    $path = $Config.secrets_file
    if (-not $Lock -and ([Console]::IsInputRedirected -or [Console]::IsErrorRedirected)) {
        Throw-LabError needs_user 'Credential entry requires an interactive terminal.' 'Run lab account in a console with a TTY.'
    }
    Assert-LabSecretsPath $path

    if ($Lock) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            Throw-LabError secrets_missing 'The secrets file does not exist.' 'Run lab account in an interactive terminal to create it.'
        }
        $Envelope.changed = $true
        Set-LabSecretsAcl $path
    } else {
        $username = Read-LabAccountInput 'Enter the vmrest username (hidden).'
        $password = Read-LabAccountInput 'Enter the vmrest password (hidden).'
        if ([string]::IsNullOrWhiteSpace($username) -or $username.Contains(':') -or -not $password) {
            Throw-LabError needs_user 'Enter a valid username and a nonempty password.' 'Run lab account again and enter the existing vmrest credentials.'
        }
        $Envelope.changed = $true
        Write-LabCredentials -Path $path -Username $username -Password $password
    }
    $Envelope.data.secrets = (Read-LabCredentials $path).metadata
}
