function Invoke-LabVmrest {
    param([string]$Url, [string]$Method = 'GET', $Credentials, [string]$Body)
    $response = $null
    $oldTls = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Url)
        $request.Method = $Method
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.Timeout = 5000
        $request.ReadWriteTimeout = 5000
        $request.Accept = 'application/vnd.vmware.vmw.rest-v1+json'
        if ($null -ne $Credentials) {
            $authBytes = [Text.Encoding]::UTF8.GetBytes(('{0}:{1}' -f $Credentials.username, $Credentials.password))
            $request.Headers['Authorization'] = 'Basic ' + [Convert]::ToBase64String($authBytes)
        }
        if ($PSBoundParameters.ContainsKey('Body')) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
            $request.ContentType = 'application/vnd.vmware.vmw.rest-v1+json; charset=utf-8'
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
    if ($Response.status -eq $Expected) { return }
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
    Assert-LabVmrestResponse $response 401
    return $response.status
}

function Get-LabVmrestVms {
    param([string]$Url, $Credentials, $Evidence)
    $response = Invoke-LabVmrest -Url "$Url/vms" -Credentials $Credentials
    if ($null -ne $Evidence) { $Evidence.authenticated_status = $response.status }
    Assert-LabVmrestResponse $response 200
    try {
        if ($response.body -notmatch '^\s*\[') { throw [FormatException]::new() }
        $document = ConvertFrom-Json -InputObject ('{"vms":' + $response.body + '}')
        $vms = $document.vms
        foreach ($vm in $vms) {
            if ($vm.id -isnot [string] -or -not $vm.id -or $vm.path -isnot [string] -or -not $vm.path) {
                throw [FormatException]::new()
            }
        }
        $vms
    } catch {
        Throw-LabError runtime_error 'vmrest returned an invalid VM list.' 'Check the vmrest API version and response format.'
    }
}

function Get-LabVmrestPower {
    param([string]$Url, $Credentials, [string]$Id)
    $vmId = [uri]::EscapeDataString($Id)
    $response = Invoke-LabVmrest -Url "$Url/vms/$vmId/power" -Credentials $Credentials
    Assert-LabVmrestResponse $response 200
    try {
        $power = (ConvertFrom-Json -InputObject $response.body).power_state
        if ($power -in 'poweredOn', 'poweredOff', 'suspended', 'paused') { return $power }
    } catch {
        # A malformed response is treated as unknown power.
    }
    Throw-LabError runtime_error 'vmrest returned an unknown power state.' 'Inspect the VM in VMware Workstation.'
}
