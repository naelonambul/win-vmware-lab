function Invoke-LabVmrest {
    param([string]$Url, [string]$Method = 'GET', $Credentials, [string]$Body, [int]$TimeoutMilliseconds = 5000)
    $response = $null
    $oldTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Url)
        $request.Method = $Method
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.Timeout = $TimeoutMilliseconds
        $request.ReadWriteTimeout = $TimeoutMilliseconds
        $request.Accept = 'application/vnd.vmware.vmw.rest-v1+json'
        if ($null -ne $Credentials) {
            $authBytes = [Text.Encoding]::UTF8.GetBytes(('{0}:{1}' -f $Credentials.username, $Credentials.password))
            $request.Headers['Authorization'] = 'Basic ' + [Convert]::ToBase64String($authBytes)
        }
        if ($PSBoundParameters.ContainsKey('Body')) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
            $request.ContentType = 'application/vnd.vmware.vmw.rest-v1+json'
            $request.ContentLength = $bytes.Length
            $stream = $request.GetRequestStream()
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        }
        $response = $request.GetResponse()
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8)
        try {
            return @{ status = [int]$response.StatusCode; body = $reader.ReadToEnd() }
        } finally {
            $reader.Dispose()
        }
    } catch {
        $failure = $_.Exception
        while ($null -ne $failure -and $failure -isnot [Net.WebException]) {
            $failure = $failure.InnerException
        }
        if ($null -ne $failure) {
            if ($null -ne $failure.Response) {
                $response = $failure.Response
                return @{ status = [int]$response.StatusCode; body = $null }
            }
            Throw-LabError vmrest_unreachable 'Could not reach vmrest.' 'Check its startup task, process, endpoint, and TLS configuration.'
        }
        if ($_.Exception.GetBaseException() -is [IO.IOException] -and $null -ne $response) {
            Throw-LabError vmrest_unreachable 'The vmrest response could not be read.' 'Check the vmrest process and retry.'
        }
        Throw-LabError runtime_error 'The vmrest request failed.' 'Check the vmrest endpoint and service configuration.'
    } finally {
        if ($null -ne $response) { $response.Close() }
        [Net.ServicePointManager]::SecurityProtocol = $oldTls
    }
}

function Assert-LabVmrestResponse {
    param($Response, [int]$Expected)
    if ($Response.status -eq $Expected) { return $null }
    if ($Response.status -in 401, 403) {
        Throw-LabError vmrest_auth 'vmrest rejected authorization.' 'Check the configured vmrest account and update the local copy with lab account.'
    }
    if ($Expected -eq 401 -and $Response.status -eq 200) {
        Throw-LabError vmrest_auth 'vmrest accepted an unauthenticated request.' 'Configure authentication in vmrest before using this endpoint.'
    }
    Throw-LabError runtime_error ('vmrest returned unexpected HTTP status {0}.' -f $Response.status) 'Check the vmrest URL and API version.'
}

function Test-LabVmrestAuthChallenge {
    param([string]$Url, $Evidence)
    $response = Invoke-LabVmrest -Url "$Url/vms"
    if ($null -ne $Evidence) {
        $Evidence.reachable = $true
        $Evidence.unauthenticated_status = $response.status
    }
    $null = Assert-LabVmrestResponse $response 401
    return $response.status
}

function Get-LabVmrestVms {
    param([string]$Url, $Credentials, $Evidence)
    $response = Invoke-LabVmrest -Url "$Url/vms" -Credentials $Credentials
    if ($null -ne $Evidence) { $Evidence.authenticated_status = $response.status }
    $null = Assert-LabVmrestResponse $response 200
    try {
        if ($response.body -notmatch '^\s*\[') { throw [FormatException]::new() }
        $document = ConvertFrom-Json -InputObject ('{"vms":' + $response.body + '}')
        $vms = $document.vms
        foreach ($vm in $vms) {
            if ($vm.id -isnot [string] -or -not $vm.id -or $vm.path -isnot [string] -or -not $vm.path) {
                throw [FormatException]::new()
            }
        }
        if ($vms.Count -eq 0) { return $null }
        return $vms
    } catch {
        Throw-LabError runtime_error 'vmrest returned an invalid VM list.' 'Check the vmrest API version and response format.'
    }
}

function Get-LabVmrestPower {
    param([string]$Url, $Credentials, [string]$Id)
    $vmId = [uri]::EscapeDataString($Id)
    $response = Invoke-LabVmrest -Url "$Url/vms/$vmId/power" -Credentials $Credentials
    $null = Assert-LabVmrestResponse $response 200
    try {
        $power = (ConvertFrom-Json -InputObject $response.body).power_state
        if ($power -in 'poweredOn', 'poweredOff', 'suspended', 'paused') { return $power }
    } catch {
        # A malformed response is treated as unknown power.
    }
    Throw-LabError runtime_error 'vmrest returned an unknown power state.' 'Inspect the VM in VMware Workstation.'
}

function Set-LabVmrestPower {
    param([string]$Url, $Credentials, [string]$Id, [ValidateSet('on', 'off', 'unpause')][string]$Operation)
    $vmId = [uri]::EscapeDataString($Id)
    $response = Invoke-LabVmrest -Url "$Url/vms/$vmId/power" -Method PUT -Credentials $Credentials -Body $Operation
    $null = Assert-LabVmrestResponse $response 200
    return $null
}

function Remove-LabVmrestVm {
    param([string]$Url, $Credentials, [string]$Id)
    $vmId = [uri]::EscapeDataString($Id)
    $response = Invoke-LabVmrest -Url "$Url/vms/$vmId" -Method DELETE -Credentials $Credentials
    if ($response.status -notin 200, 204, 404) { $null = Assert-LabVmrestResponse $response 204 }
    return $null
}

function Register-LabVmrestVm {
    param([string]$Url, $Credentials, [string]$Name, [string]$Path)
    $body = ConvertTo-LabJson -Value @{ name = $Name; path = $Path }
    $response = Invoke-LabVmrest -Url "$Url/vms/registration" -Method POST -Credentials $Credentials -Body $body
    if ($response.status -notin 200, 201) { $null = Assert-LabVmrestResponse $response 201 }
    return $null
}

function Copy-LabVmrestVm {
    param([string]$Url, $Credentials, [string]$Name, [string]$ParentId)
    $body = ConvertTo-LabJson -Value @{ name = $Name; parentId = $ParentId }
    $response = Invoke-LabVmrest -Url "$Url/vms" -Method POST -Credentials $Credentials -Body $body -TimeoutMilliseconds 900000
    if ($response.status -notin 200, 201) { $null = Assert-LabVmrestResponse $response 201 }
    $vm = ConvertFrom-Json -InputObject $response.body
    if (-not $vm.id) { Throw-LabError runtime_error 'The clone response did not contain a VM ID.' 'Inspect vmrest registrations before retrying.' }
    return $vm.id
}

function Set-LabVmrestHardware {
    param($Config, $Credentials, $Vm, [int]$Processors, [int]$Memory)
    $null = Assert-LabVmOff $Config $Credentials $Vm.id $Vm.name
    $id = [uri]::EscapeDataString($Vm.id)
    $body = ConvertTo-LabJson -Value @{ processors = $Processors; memory = $Memory }
    $response = Invoke-LabVmrest -Url "$($Config.vmrest_url)/vms/$id" -Method PUT -Credentials $Credentials -Body $body
    $null = Assert-LabVmrestResponse $response 200
    $null = Assert-LabVmOff $Config $Credentials $Vm.id $Vm.name
    return $null
}
