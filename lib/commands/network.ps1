function Invoke-LabNetwork {
    param($Envelope)
    $evidence = Get-LabNetworkEvidence
    $Envelope.warnings = $evidence.warnings
    $null = $evidence.Remove('warnings')
    $Envelope.data = $evidence
}
