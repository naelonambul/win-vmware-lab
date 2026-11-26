function Invoke-LabTerraform {
    param($Config, $Credentials, [string[]]$Arguments, [switch]$CaptureJson)
    $directory = Join-Path $Config.repo_dir 'terraform'
    $environment = @{
        TF_VAR_vmrest_user = $Credentials.username
        TF_VAR_vmrest_password = $Credentials.password
        TF_DATA_DIR = Join-Path $Config.private_dir 'terraform-data'
        TF_IN_AUTOMATION = '1'
        TF_INPUT = '0'
        TF_LOG = 'OFF'
        TF_LOG_CORE = 'OFF'
        TF_LOG_PROVIDER = 'OFF'
        TF_LOG_PATH = $null
    }
    foreach ($name in [Environment]::GetEnvironmentVariables().Keys) {
        if ($name -like 'TF_CLI_ARGS*') { $environment[$name] = $null }
    }
    try {
        $result = Invoke-LabProcess (Get-LabExecutable 'terraform.exe') $Arguments -WorkingDirectory $directory -Environment $environment
    } finally {
        $environment.Clear()
    }
    $messages = @($result.stderr)
    if (-not $CaptureJson) { $messages += $result.stdout }
    foreach ($message in $messages) {
        if (-not $message.Trim()) { continue }
        # Filter fields emitted by provider diagnostics before forwarding tool output.
        $safe = ($message -split '\r?\n' | Where-Object { $_ -notmatch '\[(?:DEBUG|TRACE)\]|Authorization:' }) -join "`n"
        if (-not $safe.Trim()) { continue }
        $pair = $Credentials.username + ':' + $Credentials.password
        $base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
        foreach ($value in @($base64, $Credentials.password, $Credentials.username)) {
            if (-not $value) { continue }
            $escaped = ConvertTo-LabJson -Value $value
            $escaped = $escaped.Substring(1, $escaped.Length - 2)
            foreach ($form in @($escaped, $value, [uri]::EscapeDataString($value))) {
                $safe = $safe.Replace($form, '[redacted]')
            }
        }
        Write-LabLog $safe.Trim()
    }
    if ($result.exit_code -ne 0) {
        Throw-LabError runtime_error "Terraform $($Arguments[0]) exited with code $($result.exit_code)." 'Review diagnostic stderr and inspect the workload state before retrying.'
    }
    if ($CaptureJson) { return (ConvertFrom-Json -InputObject $result.stdout) }
    return $null
}

function Get-LabTerraformStatePath {
    param($Config)
    return Join-Path $Config.private_dir 'terraform.tfstate'
}

function Initialize-LabTerraform {
    param($Config, $Credentials)
    $null = Invoke-LabTerraform $Config $Credentials @('init', '-input=false', '-no-color')
    return $null
}

function Get-LabManagedVms {
    param($Config)
    $path = Get-LabTerraformStatePath $Config
    if (-not [IO.File]::Exists($path)) { return @{} }
    Assert-LabSecretsPath $path
    $state = ConvertFrom-Json -InputObject (Read-LabUtf8File $path)
    if ($state.version -ne 4) {
        Throw-LabError config_error 'Unexpected Terraform state format.' 'Check that private_dir selects the lab Terraform state.'
    }
    $vms = @{}
    $metadata = $state.outputs.vms.value
    foreach ($resource in $state.resources) {
        if ($resource.mode -ne 'managed' -or $resource.type -ne 'vmworkstation_vm' -or $resource.name -ne 'workload' -or $resource.module) { continue }
        foreach ($instance in $resource.instances) {
            $name = [string]$instance.index_key
            $null = Assert-LabName $name
            $attrs = $instance.attributes
            if ($instance.deposed -or -not $attrs.id -or $vms.ContainsKey($name) -or
                -not (Test-LabSamePath $attrs.path (Get-LabExpectedVmx $Config $name))) {
                Throw-LabError config_error 'A workload has ambiguous Terraform ownership or an unexpected VMX path.' 'Inspect the local state and registrations before continuing.'
            }
            $output = $null
            if ($metadata) {
                $property = $metadata.PSObject.Properties[$name]
                if ($property -and $property.Value.id -eq $attrs.id) { $output = $property.Value }
            }
            $vms[$name] = [ordered]@{
                name = $name; id = $attrs.id; path = $attrs.path; image = $output.image
                ip = $output.ip; network = $output.network; groups = @($output.groups | Where-Object { $_ })
            }
        }
    }
    return $vms
}

function Get-LabTerraformPlanSummary {
    param($Plan)
    $summary = [ordered]@{ create = @(); update = @(); replace = @(); delete = @(); no_op = @() }
    foreach ($change in $Plan.resource_changes) {
        if ($change.type -ne 'vmworkstation_vm' -or $change.name -ne 'workload') { continue }
        $action = $change.change.actions -join ','
        switch ($action) {
            'create' { $summary.create += $change.index }
            'update' { $summary.update += $change.index }
            'delete' { $summary.delete += $change.index }
            'delete,create' { $summary.replace += $change.index }
            'create,delete' { $summary.replace += $change.index }
            'no-op' { $summary.no_op += $change.index }
            default { Throw-LabError runtime_error 'Unexpected Terraform workload action.' 'Inspect the Terraform plan.' }
        }
    }
    foreach ($name in @($summary.no_op)) {
        $bootstrap = @($Plan.resource_changes | Where-Object {
            $_.type -eq 'terraform_data' -and $_.name -eq 'bootstrap' -and $_.index -eq $name -and
            ($_.change.actions -join ',') -ne 'no-op'
        })
        if ($bootstrap.Count) {
            $summary.no_op = @($summary.no_op | Where-Object { $_ -ne $name })
            $summary.update += $name
        }
    }
    return $summary
}

function Invoke-LabTerraformPlan {
    param($Config, $Credentials, $Variables, [string]$Scratch, [switch]$Destroy, [string[]]$Targets)
    $module = Join-Path $Config.repo_dir 'terraform'
    $provider = [IO.Path]::Combine($Config.private_dir, 'terraform-data', 'providers')
    if (-not [IO.Directory]::Exists($provider) -or -not [IO.File]::Exists((Join-Path $module '.terraform.lock.hcl'))) {
        $null = Initialize-LabTerraform $Config $Credentials
    }
    $variablesPath = Join-Path $Scratch 'input.tfvars.json'
    $planPath = Join-Path $Scratch 'workload.tfplan'
    Write-LabUtf8File $variablesPath (ConvertTo-LabJson -Value $Variables)
    $state = Get-LabTerraformStatePath $Config
    $planArgs = @('plan', '-no-color', '-input=false', '-parallelism=1', "-state=$state", "-var-file=$variablesPath", "-out=$planPath")
    if ($Destroy) { $planArgs += '-destroy' }
    foreach ($target in $Targets) { $planArgs += "-target=$target" }
    $null = Invoke-LabTerraform $Config $Credentials $planArgs
    $plan = Invoke-LabTerraform $Config $Credentials @('show', '-json', $planPath) -CaptureJson
    $summary = Get-LabTerraformPlanSummary $plan
    return @{ path = $planPath; document = $plan; summary = $summary }
}

function Get-LabTerraformVariables {
    param($Config, $Vms, $Bases, $LiveStates, [string[]]$PowerOn)
    $generations = @{}
    foreach ($image in $Bases.Keys) {
        $marker = Join-Path ([IO.Path]::GetDirectoryName($Bases[$image].path)) '.lab-base'
        if ([IO.File]::Exists($marker)) { $generations[$image] = (Read-LabUtf8File $marker).Trim() }
    }
    return @{
        vm_root = $Config.vm_root.Replace('\', '/').TrimEnd('/')
        repo_dir = $Config.repo_dir.Replace('\', '/')
        private_dir = $Config.private_dir
        vmrest_url = $Config.vmrest_url
        default_image = $Config.default_image
        default_network = $Config.default_network
        default_gateway = $Config.default_gateway
        default_dns = @($Config.default_dns)
        base_vms = $Bases
        base_generations = $generations
        live_power_states = $LiveStates
        power_on_vms = @($PowerOn | Where-Object { $_ })
        vms = $Vms
    }
}

function Get-LabVmDeclarations {
    param($Config)
    $path = Join-Path $Config.repo_dir 'vms.tfvars.json'
    try {
        $document = ConvertFrom-Json -InputObject (Read-LabUtf8File $path)
        if ($document -isnot [pscustomobject] -or $document.vms -isnot [pscustomobject]) { throw [FormatException]::new() }
        $vms = @{}
        $ips = @{}
        foreach ($property in $document.vms.PSObject.Properties) {
            $name = $property.Name
            $null = Assert-LabName $name
            $vm = $property.Value
            if ($vm -isnot [pscustomobject]) { throw [FormatException]::new() }
            foreach ($field in $vm.PSObject.Properties.Name) {
                if (-not (@('image', 'processors', 'memory_mb', 'disk_gb', 'groups', 'ip', 'gateway', 'dns', 'network') -ccontains $field)) { throw [FormatException]::new() }
            }
            foreach ($field in 'processors', 'memory_mb', 'disk_gb') {
                $value = $vm.$field
                if ($null -eq $value -and $field -eq 'disk_gb') { continue }
                if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt 1 -or $value -gt [int]::MaxValue) { throw [FormatException]::new() }
            }
            foreach ($field in 'image', 'ip', 'gateway', 'network') {
                if ($null -ne $vm.$field -and ($vm.$field -isnot [string] -or -not $vm.$field.Trim())) { throw [FormatException]::new() }
            }
            foreach ($field in 'dns', 'groups') {
                if ($null -ne $vm.$field -and $vm.$field -isnot [array]) { throw [FormatException]::new() }
            }
            foreach ($group in $vm.groups) {
                if ($group -isnot [string] -or $group -cnotmatch '^[A-Za-z_][A-Za-z0-9_-]*$' -or $group -in 'all', 'ungrouped', '_meta') { throw [FormatException]::new() }
            }
            $image = $vm.image
            if (-not $image) { $image = $Config.default_image }
            $null = Get-LabImageProfile $image
            $network = $vm.network
            if (-not $network) { $network = $Config.default_network }
            if ($network -notmatch '^VMnet(?:0|[1-9][0-9]?)$') { throw [FormatException]::new() }
            $vm.PSObject.Properties.Remove('network')
            $vm | Add-Member -NotePropertyName network -NotePropertyValue ('VMnet' + $network.Substring(5))
            if ($vm.ip) {
                $address = $null
                if ($vm.ip -notmatch '^([^/]+)/([0-9]{1,3})$' -or -not [Net.IPAddress]::TryParse($Matches[1], [ref]$address) -or
                    ($address.AddressFamily -eq 'InterNetworkV6' -and $address.ScopeId -gt 0)) { throw [FormatException]::new() }
                $prefix = [int]$Matches[2]
                if ($prefix -gt $address.GetAddressBytes().Length * 8 -or $ips.ContainsKey($address.ToString())) { throw [FormatException]::new() }
                $ips[$address.ToString()] = $true
                $gateway = $vm.gateway
                if (-not $gateway) { $gateway = $Config.default_gateway }
                if ($gateway) {
                    $parsedGateway = $null
                    if (-not [Net.IPAddress]::TryParse($gateway, [ref]$parsedGateway) -or $parsedGateway.AddressFamily -ne $address.AddressFamily) { throw [FormatException]::new() }
                }
            }
            $dns = $vm.dns
            if ($null -eq $dns) { $dns = $Config.default_dns }
            foreach ($server in $dns) {
                $parsed = $null
                if ($server -isnot [string] -or -not [Net.IPAddress]::TryParse($server, [ref]$parsed)) { throw [FormatException]::new() }
            }
            $vms[$name] = $vm
        }
        return $vms
    } catch {
        Throw-LabError config_error 'Could not load valid VM declarations from vms.tfvars.json.' 'Check VM names, images, CPU and memory, networks, addresses, and groups against the example.'
    }
}

function Get-LabVmSelection {
    param($Vms, [string[]]$Names, [switch]$All)
    if ($All) { return @($Vms.psbase.Keys | Sort-Object) }
    $selection = @(foreach ($name in $Names) {
        if (-not $Vms.ContainsKey($name)) { Throw-LabError unknown_vm "Unknown VM '$name'." 'Check the workload VM names.' }
        $name.ToLowerInvariant()
    })
    return @($selection | Sort-Object -Unique)
}

function Get-LabMatchedRegistration {
    param([object[]]$Registered, $Vm, [switch]$AllowMissing)
    $matching = @($Registered | Where-Object { $_.id -eq $Vm.id -or (Test-LabSamePath $_.path $Vm.path) })
    if ($matching.Count -eq 0 -and $AllowMissing) { return $null }
    if ($matching.Count -ne 1 -or $matching[0].id -ne $Vm.id -or -not (Test-LabSamePath $matching[0].path $Vm.path)) {
        Throw-LabError config_error "VM $($Vm.name) has a missing or conflicting registration." 'Compare Terraform state with lab status.'
    }
    return $matching[0]
}

function Invoke-LabUpTerraformPlan {
    param($Config, $Credentials, $Variables, [string]$Scratch)
    $plan = Invoke-LabTerraformPlan $Config $Credentials $Variables $Scratch
    $stateNames = @{
        on = 'on'; poweredOn = 'on'; off = 'off'; poweredOff = 'off'
        pause = 'pause'; paused = 'pause'; suspend = 'suspend'; suspended = 'suspend'
    }
    $replan = $false
    foreach ($change in $plan.document.resource_changes) {
        $name = $change.index
        if ($change.type -ne 'vmworkstation_vm' -or $change.name -ne 'workload' -or -not $name -or
            $name -in $Variables.power_on_vms -or -not $Variables.live_power_states.ContainsKey($name)) { continue }
        $live = $Variables.live_power_states[$name]
        $before = $change.change.before.state
        if ($before -and $before -ne $live -and $stateNames[$before] -and $stateNames[$before] -eq $stateNames[$live]) {
            $Variables.live_power_states[$name] = $before
            $replan = $true
        }
    }
    if ($replan) { $plan = Invoke-LabTerraformPlan $Config $Credentials $Variables $Scratch }
    return $plan
}
