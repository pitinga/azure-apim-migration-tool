#Requires -Version 7.6
Set-StrictMode -Version Latest

function Get-RandomAlias {
    return [Convert]::ToHexStringLower([Security.Cryptography.RandomNumberGenerator]::GetBytes(16))
}

function Resolve-ResourceAlias {
    param($Context, [string] $Key)
    if ($Context.Map.ContainsKey($Key)) { return $Context.Map[$Key] }
    for ($i = 0; $i -lt 8; $i++) {
        $alias = Get-RandomAlias
        if ($alias -isnot [string] -or $alias -cnotmatch '\A[0-9a-f]{32}\z') { break }
        if ($Context.Used.Add($alias)) {
            $Context.Map.Add($Key, $alias)
            return $alias
        }
    }
    throw 'Alias allocation failed.'
}

function Get-AllowedString {
    param($Value, $Allowed)
    if ($Value -is [string]) {
        foreach ($candidate in $Allowed) {
            if ([string]::Equals($candidate,$Value,[StringComparison]::Ordinal)) { return $candidate }
        }
    }
    throw 'Invalid category.'
}

function ConvertTo-ApimDiagnostic {
    <#
    .SYNOPSIS
        Validates one event and builds an allowlisted diagnostic for the local logger.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([object] $Record, [object] $Context)
    $config = $Context.Settings
    $events = $config.Events
    $phase = if ($Context.ContainsKey('Phase')) { [string]$Context.Phase } else { $config.Mode }
    if ($Record -isnot [Collections.IDictionary]) { throw 'Expected event dictionary.' }
    $fields = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($pair in $Record.psbase.GetEnumerator()) {
        if ($pair.Key -isnot [string]) { throw 'Invalid field.' }
        $fields.Add($pair.Key, $pair.Value)
    }
    $kind = Get-AllowedString $fields['Event'] $events.Values
    $row = [ordered]@{schemaVersion=$config.Schemas.AiLog; phase=$phase; event=$kind}
    $resourceEvents = @($events.RetryScheduled,$events.CollectionFinished,$events.WriteStarted,$events.ResourceCreated)
    $statusEvents = @($events.CollectionFinished,$events.InventoryFinished,$events.PreflightFinished,$events.ResourceCreated,$events.ExecutionStopped,$events.ExecutionFinished,$events.ValidationFinished)
    $required = @('Event')
    if ($kind -in $resourceEvents) { $required += 'Role','ResourceType','Identity' }
    if ($kind -eq $events.RetryScheduled) { $required += 'Retry' }
    if ($kind -in $statusEvents) {
        $required += 'Status'
        if ($fields.ContainsKey('Code')) { $required += 'Code' }
    }
    if ($fields.Count -ne $required.Count) { throw 'Unexpected field count.' }
    foreach ($key in $required) {
        if (-not $fields.ContainsKey($key)) { throw 'Missing field.' }
    }
    $role = $null
    if ($kind -in $resourceEvents) {
        $role = Get-AllowedString $fields['Role'] @('Source','Target')
        $type = Get-AllowedString $fields['ResourceType'] $Context.Types
        $identity = $fields['Identity']
        if ($identity -isnot [string] -or [string]::IsNullOrWhiteSpace($identity) -or $identity.Length -gt 4096) {
            throw 'Invalid resource identity.'
        }
        $row.resourceType = $type
        $row.alias = Resolve-ResourceAlias $Context "$role/$type/$identity"
    }
    if ($kind -eq $events.RetryScheduled) {
        $retry = $fields['Retry']
        if ($retry -isnot [int] -or $retry -lt 1 -or $retry -gt $config.Limits.MaxRetries) {
            throw 'Invalid retry.'
        }
        $row.retry = [Convert]::ToInt32($retry)
    }
    if ($kind -in $statusEvents) {
        $allowedStates = if ($kind -in $events.CollectionFinished,$events.InventoryFinished) {
            @($config.CollectionStates.Values)
        } else {
            @($config.CollectionStates.Values) + @($config.Execution.States.Values) + @('READY','MATCH','DRIFT','INCOMPLETE')
        }
        $row.status = Get-AllowedString $fields['Status'] $allowedStates
        if ($fields.ContainsKey('Code')) {
            $row.code = Get-AllowedString $fields['Code'] $config.Errors.Values
            if ($row.status -in $config.CollectionStates.Complete,'READY','MATCH') { throw 'Contradictory status.' }
        }
    }
    # Only validated scalars reach the serializer. Role stays private.
    return @{Row=$row; Role=$role}
}

Export-ModuleMember -Function ConvertTo-ApimDiagnostic
