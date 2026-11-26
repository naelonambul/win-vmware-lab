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
    foreach ($library in @('config', 'lock', 'vmrest', 'network', 'commands/describe',
            'commands/network', 'commands/status', 'commands/account')) {
        . (Join-Path $repository "lib/$library.ps1")
    }

    $commands = Get-LabCommands
    $command = ''
    $helpRequested = $false
    $options = [Collections.Generic.List[string]]::new()
    foreach ($argument in $args) {
        if ($argument -ceq '--json') { continue }
        if ($argument -ceq '--help' -and -not $command) { $helpRequested = $true; continue }
        if (-not $command -and $argument -notlike '-*') {
            if (-not $commands.Contains($argument)) {
                Throw-LabError usage_error 'Unknown lab command.' 'Run lab describe --json for the command reference.'
            }
            $command = $argument.ToLowerInvariant()
            $envelope.command = $command
        } else {
            $options.Add($argument)
        }
    }
    if ($options.Count -eq 1 -and $options[0] -ceq '--help') {
        $helpRequested = $true
        $options.Clear()
    }
    if ($helpRequested -and $options.Count -eq 0) {
        $envelope.command = 'describe'
        Invoke-LabDescribe $envelope $commands
    } elseif (-not $command) {
        Throw-LabError usage_error 'A lab command is required.' 'Run lab describe --json for the command reference.'
    } elseif (-not $commands[$command].implemented) {
        Throw-LabError runtime_error 'This command is not implemented in Phase 1.' 'Use lab describe --json to see the available commands. This command is scheduled for Phase 2.'
    } else {
        $lockOnly = $command -eq 'account' -and $options.Count -eq 1 -and $options[0] -ceq '--lock'
        if ($options.Count -gt 0 -and -not $lockOnly) {
            Throw-LabError usage_error 'Unsupported arguments for this command.' 'Run lab describe --json for supported options.'
        }
        switch ($command) {
            'describe' { Invoke-LabDescribe $envelope $commands }
            'network' { Invoke-LabNetwork $envelope }
            'status' { Invoke-LabStatus $envelope (Get-LabConfig $repository) }
            'account' { Invoke-LabAccount $envelope (Get-LabConfig $repository) -Lock:$lockOnly }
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
