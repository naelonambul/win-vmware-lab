function Read-LabUtf8File {
    param([string]$Path)
    [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false))
}

function Write-LabUtf8File {
    param([string]$Path, [AllowEmptyString()][string]$Content)
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function ConvertTo-LabJson {
    param([AllowNull()][AllowEmptyCollection()]$Value)
    # InputObject preserves the collection as a single argument.
    ConvertTo-Json -InputObject $Value -Depth 20 -Compress
}

function New-LabEnvelope {
    param([string]$Command)
    [ordered]@{
        ok = $true
        command = $Command
        changed = $false
        data = [ordered]@{}
        warnings = @()
        error = $null
    }
}

function Write-LabEnvelope {
    param($Envelope)
    [Console]::Out.WriteLine((ConvertTo-LabJson -Value $Envelope))
}

function Write-LabLog {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}

function Get-LabErrorCodes {
    [ordered]@{
        guest_not_ready = 1
        runtime_error = 1
        usage_error = 2
        config_error = 2
        unknown_vm = 2
        secrets_missing = 3
        vmrest_auth = 3
        needs_user = 3
        lock_held = 4
        vmrest_unreachable = 4
        plan_destroy_refused = 5
        config_change_requires_off = 5
        network_vnet_mismatch = 5
        vm_power_unknown = 5
    }
}

function Get-LabExitCode {
    param([string]$Code, [int]$Interrupted = 0)
    if ($Interrupted -in 130, 143) { return $Interrupted }
    if (-not $Code) { return 0 }
    $codes = Get-LabErrorCodes
    if ($codes.Contains($Code)) { return $codes[$Code] }
    return 1
}

function Throw-LabError {
    param([string]$Code, [string]$Message, [string]$Hint, [int]$Interrupted = 0)
    $exception = [InvalidOperationException]::new($Message)
    $exception.Data['LabCode'] = $Code
    $exception.Data['LabHint'] = $Hint
    $exception.Data['LabInterrupted'] = $Interrupted
    throw $exception
}

function Set-LabEnvelopeError {
    param($Envelope, [Exception]$Exception)
    $original = $Exception
    while ($null -ne $Exception -and -not $Exception.Data.Contains('LabCode')) {
        $Exception = $Exception.InnerException
    }
    $Envelope.ok = $false
    if ($null -eq $Exception) {
        if ($null -ne $original) {
            Write-LabLog ('Unexpected ' + $original.GetType().FullName + ': ' + $original.Message)
        }
        # Exceptions from external systems can contain credentials or raw input.
        $Envelope.error = [ordered]@{
            code = 'runtime_error'
            message = 'The command failed unexpectedly.'
            hint = 'Check the host and run lab status for diagnostic evidence.'
        }
        return 1
    }
    $Envelope.error = [ordered]@{
        code = $Exception.Data['LabCode']
        message = $Exception.Message
        hint = $Exception.Data['LabHint']
    }
    Get-LabExitCode -Code $Envelope.error.code -Interrupted $Exception.Data['LabInterrupted']
}
