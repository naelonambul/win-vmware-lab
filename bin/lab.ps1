$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$InformationPreference = 'SilentlyContinue'

$repository = Split-Path -Parent $PSScriptRoot
. (Join-Path $repository 'lib/json.ps1')
$envelope = New-LabEnvelope ''
$exitCode = 0
$completed = $false

try {
    foreach ($library in @('config', 'lock', 'vmrest', 'network', 'runtime', 'arguments', 'iso', 'vmx',
            'cloudinit', 'ssh', 'terraform', 'images', 'controller', 'cleanup-journal',
            'commands/describe', 'commands/network', 'commands/status', 'commands/account',
            'commands/setup', 'commands/up', 'commands/down', 'commands/destroy', 'commands/cleanup',
            'commands/inventory', 'commands/check', 'commands/configure')) {
        . (Join-Path $repository "lib/$library.ps1")
    }

    . (Join-Path $repository 'lib/bootstrap-clone.ps1') -LibraryOnly

    $commands = Get-LabCommands
    $command = ''
    $helpRequested = $false
    $arguments = [Collections.Generic.List[string]]::new()
    foreach ($argument in $args) {
        if (-not $command) {
            if ($argument -ceq '--json') { continue }
            if ($argument -ceq '--help') { $helpRequested = $true; continue }
            if (-not $commands.Contains($argument)) {
                Throw-LabError usage_error 'Unknown lab command.' 'Run lab describe --json for the command reference.'
            }
            $command = $argument.ToLowerInvariant()
            $envelope.command = $command
        } else {
            $arguments.Add($argument)
        }
    }
    if ($helpRequested -or ($arguments.Count -eq 1 -and $arguments[0] -ceq '--help')) {
        $command = 'describe'
        $envelope.command = $command
        $arguments.Clear()
    }
    if (-not $command) {
        Throw-LabError usage_error 'A lab command is required.' 'Run lab describe --json for the command reference.'
    }
    $options = Read-LabArguments $command $arguments.ToArray()
    if ($command -eq 'describe') {
        $null = Invoke-LabDescribe $envelope $commands
    } elseif ($command -eq 'network') {
        $null = Invoke-LabNetwork $envelope
    } elseif ($command -eq 'check') {
        $null = Invoke-LabCheck $envelope $repository $options
    } else {
        $config = Get-LabConfig $repository
        $config.repo_dir = $repository
        $lock = $null
        try {
            if ($commands[$command].lock -and -not $options.dry_run) {
                Assert-LabSecretsPath $config.private_dir
                $null = [IO.Directory]::CreateDirectory($config.private_dir)
                $lock = Enter-LabLock $config.private_dir
            }
            switch ($command) {
                'status' { $null = Invoke-LabStatus $envelope $config }
                'account' { $null = Invoke-LabAccount $envelope $config -Lock:$options.lock }
                'setup' { $null = Invoke-LabSetup $envelope $config $options }
                'up' { $null = Invoke-LabUp $envelope $config $options }
                'down' { $null = Invoke-LabDown $envelope $config $options }
                'destroy' { $null = Invoke-LabDestroy $envelope $config $options }
                'cleanup' { $null = Invoke-LabCleanup $envelope $config }
                'inventory' { $null = Invoke-LabInventory $envelope $config $options }
                'configure' { $null = Invoke-LabConfigure $envelope $config $options }
            }
        } finally {
            if ($lock) { $null = Exit-LabLock $lock }
        }
    }
    $completed = $true
} catch [System.Management.Automation.PipelineStoppedException] {
    # The finally block can still write directly to the console.
} catch {
    $exitCode = Set-LabEnvelopeError $envelope $_.Exception
    $completed = $true
} finally {
    if ($completed) {
        Write-LabEnvelope $envelope
    } else {
        # Cmdlet output is discarded when the pipeline has been stopped.
        $changed = $envelope.changed.ToString().ToLowerInvariant()
        [Console]::Out.WriteLine('{"ok":false,"command":"' + $envelope.command + '","changed":' + $changed +
            ',"data":{},"warnings":[],"error":{"code":"runtime_error","message":"The command was interrupted.","hint":"Run lab status to inspect the host before retrying."}}')
        exit 130
    }
}
exit $exitCode
