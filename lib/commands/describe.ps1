function Get-LabCommands {
    $commands = [ordered]@{
        describe = @{ description = 'Describe the CLI contract.'; usage = 'lab describe --json'; implemented = $true; lock = $false; dry_run = $false }
        network = @{ description = 'Inspect VMware networks and bridge evidence.'; usage = 'lab network'; implemented = $true; lock = $false; dry_run = $false }
        status = @{ description = 'Check host tools, credentials, vmrest, and registered VM power.'; usage = 'lab status'; implemented = $true; lock = $false; dry_run = $false }
        account = @{ description = 'Save vmrest credentials interactively or restrict the secrets file ACL.'; usage = 'lab account [--lock]'; implemented = $true; lock = $false; dry_run = $false }
        setup = @{ description = 'Prepare the Linux base image and lab-controller.'; usage = 'lab setup [--image <id>] [--recreate]'; implemented = $true; lock = $true; dry_run = $false }
        up = @{ description = 'Create declared VMs and power on the requested selection.'; usage = 'lab up [<vm>...] [--all] [--allow-destroy] [--dry-run]'; implemented = $true; lock = $true; dry_run = $true }
        configure = @{ description = 'Run ansible-playbook through lab-controller.'; usage = 'lab configure [PLAYBOOK] [--context <dir>] [--] [options]'; implemented = $true; lock = $true; dry_run = $false }
        down = @{ description = 'Shut down selected VMs and verify power off.'; usage = 'lab down (<vm>... | --all) [--hard] [--dry-run]'; implemented = $true; lock = $true; dry_run = $true }
        destroy = @{ description = 'Destroy the confirmed VM set and clean up registrations and directories.'; usage = 'lab destroy --confirm=<names> [--dry-run]'; implemented = $true; lock = $true; dry_run = $true }
        cleanup = @{ description = 'Retry unfinished VM deletion cleanup.'; usage = 'lab cleanup'; implemented = $true; lock = $true; dry_run = $false }
        inventory = @{ description = 'Report connection information and groups for running VMs.'; usage = 'lab inventory [--format json|ansible]'; implemented = $true; lock = $false; dry_run = $false }
        check = @{ description = 'Check readiness of running local VMs and TCP ports on remote peers.'; usage = 'lab check [<vm>...] [--peer <host:port>...] [--wait <seconds>]'; implemented = $true; lock = $false; dry_run = $false }
    }
    $commands.account.options = @{ '--lock' = 'Restrict the ACL of the existing secrets file without prompting.' }
    $commands.setup.options = @{ '--image <id>' = 'Choose the base image.'; '--recreate' = 'Rebuild the selected base image and lab controller.' }
    $commands.up.options = @{ '--all' = 'Power on all declared VMs.'; '--allow-destroy' = 'Allow a plan containing deletion or replacement.' }
    $commands.configure.options = @{
        '--context <dir>' = 'Stage a directory containing the playbook, excluding .git, and set lab_context_dir on the controller. Also accepts --context=<dir>.'
        '[options]' = 'Options for ansible-playbook. Place them after the playbook and any --context option.'
    }
    $commands.down.options = @{ '--all' = 'Select all managed VMs.'; '--hard' = 'Force power off.' }
    $commands.destroy.options = @{ '--confirm=<names>' = 'Comma-separated names matching the complete managed VM set.' }
    $commands.inventory.options = @{ '--format json|ansible' = 'Select the inventory format.' }
    $commands.check.options = @{
        '--peer <host:port>' = 'Check a TCP endpoint. Repeat the option or separate endpoints with commas. Enclose IPv6 addresses in brackets. With no VM names, check peers only.'
        '--wait <sec>' = 'Retry unreachable peers every 2 seconds for up to this many seconds (0 to 3600, default 0 for a single attempt).'
    }
    foreach ($name in $commands.Keys) {
        if (-not $commands[$name].ContainsKey('options')) { $commands[$name].options = @{} }
    }
    foreach ($name in 'up', 'down', 'destroy') {
        $commands[$name].options['--dry-run'] = 'Preview the selected operation.'
    }
    return $commands
}

function Invoke-LabDescribe {
    param($Envelope, $Commands)
    $Envelope.data = [ordered]@{
        commands = $Commands
        global_options = [ordered]@{
            '--json' = 'Request JSON output. All commands always emit JSON.'
            '--dry-run' = 'Preview changes for up, down, or destroy.'
            '--help' = 'Print this command reference.'
        }
        environment = @{
            LAB_CONFIG_FILE = 'Override the lab.json path.'
            LAB_DOWN_WAIT_SECONDS = 'Set the graceful shutdown timeout in seconds (default 120).'
        }
        images = @((Get-LabImageCatalog).Keys | Sort-Object)
        envelope_schema = [ordered]@{
            ok = @{ type = 'boolean'; meaning = 'True exactly when error is null.' }
            command = @{ type = 'string'; meaning = 'The recognized subcommand, or an empty string.' }
            changed = @{ type = 'boolean'; meaning = 'A state change was attempted, including partial changes.' }
            data = @{ type = 'object'; meaning = 'Command-specific data.' }
            warnings = @{ type = 'array'; items = @{ code = 'string'; message = 'string'; vm = 'optional string' } }
            error = @{ type = 'object or null'; fields = @{ code = 'string'; message = 'string'; hint = 'string' } }
        }
        output = @{ stdout = 'One JSON object per invocation.'; stderr = 'Diagnostic and progress messages.' }
        exit_codes = [ordered]@{
            '0' = 'Success'
            '1' = 'Runtime or guest readiness failure'
            '2' = 'Usage or configuration error'
            '3' = 'Credentials, authorization, or user interaction required'
            '4' = 'Temporary lock or vmrest connectivity failure'
            '5' = 'Safety guard refused the operation'
            '130' = 'Interrupted (runtime_error)'
            '143' = 'Terminated (runtime_error)'
        }
        error_codes = Get-LabErrorCodes
        error_guidance = [ordered]@{
            guest_not_ready = 'Inspect guest SSH and cloud-init readiness or remote peer power, firewall, and service ports.'
            runtime_error = 'Inspect the error hint and use lab status to collect host evidence.'
            usage_error = 'Review the supported command arguments.'
            config_error = 'Correct the configuration or file paths.'
            unknown_vm = 'Check the requested names against the declared VM set.'
            secrets_missing = 'Store the existing vmrest account with lab account.'
            vmrest_auth = 'Check the vmrest account and that the server requires authentication.'
            needs_user = 'Follow the hint for interactive entry, permissions, or a user decision.'
            lock_held = 'Wait for the active lab operation to finish.'
            vmrest_unreachable = 'Check the vmrest task, process, and endpoint.'
            plan_destroy_refused = 'Review the dry-run plan before authorizing deletion or replacement.'
            config_change_requires_off = 'Power off the affected VM before editing its configuration.'
            network_vnet_mismatch = 'Inspect the configured VMnet and correct the VM configuration while it is off.'
            vm_power_unknown = 'Verify the VM power state before attempting a change.'
        }
        safety = @(
            'Review the identical command with --dry-run before a destructive up, down, or destroy.'
            'Preview destructive work, require explicit confirmation, and keep VMware network evidence read-only.'
        )
    }
}
