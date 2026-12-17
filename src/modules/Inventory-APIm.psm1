#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Arm-Client','Resource-Identity','Logging') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-InventoryLeaf {
    param($Record, [string] $Path)
    $node = $Record
    foreach ($segment in $Path.Split('.')) {
        if ($null -eq $node) { return $null }
        if ($node -isnot [Collections.IDictionary]) { throw 'Invalid object.' }
        foreach ($key in $node.psbase.Keys) {
            if ($key -ieq $segment -and -not [string]::Equals($key,$segment,[StringComparison]::Ordinal)) {
                throw 'Ambiguous property.'
            }
        }
        $node = $node[$segment]
    }
    # Never let the pipeline unwrap single-element arrays into scalar fields.
    return ,$node
}

function Test-ResourceIdentity {
    param($Record, $Entry, [string] $ServiceId)
    $id = Get-InventoryLeaf $Record 'id'
    $name = Get-InventoryLeaf $Record 'name'
    $type = Get-InventoryLeaf $Record 'type'
    if ($id -isnot [string] -or $type -isnot [string] -or
        -not (Test-ApimResourceSegment -Value $name -AllowRevision:($Entry.ResourceType -eq 'Api'))) { return $false }
    $suffix = $Entry.Discovery.Path
    $expected = $ServiceId
    if ($suffix) {
        $expected += "$suffix/$name"
        if ($Entry.ResourceType -eq 'ServicePolicy' -and $name -cne 'policy') { return $false }
    } elseif (-not $ServiceId.EndsWith("/$name",[StringComparison]::OrdinalIgnoreCase)) { return $false }
    return [string]::Equals($id,$expected,[StringComparison]::OrdinalIgnoreCase) -and
        [string]::Equals($type,"Microsoft.ApiManagement/service$suffix",[StringComparison]::OrdinalIgnoreCase)
}

function Test-InventoryScalar {
    param([string] $Path, $Value, [string] $ServiceId)
    if ($Path -in 'properties.secret','properties.subscriptionRequired','properties.approvalRequired','properties.isCurrent') {
        return $Value -is [bool]
    }
    if ($Path -in 'sku.capacity','properties.subscriptionsLimit') {
        return ($Value -is [int] -or $Value -is [long]) -and $Value -ge 0
    }
    if ($Value -isnot [string]) { return $false }
    if ($Path -eq 'properties.value') { return -not [string]::IsNullOrWhiteSpace($Value) }
    if ($Value.Length -gt 4096 -or $Value -match '[\p{Cc}\p{Cf}]' -or
        ([string]::IsNullOrWhiteSpace($Value) -and -not ($Path -eq 'properties.path' -and $Value.Length -eq 0))) { return $false }
    if ($Path -eq 'properties.apiRevision') { return $Value -cmatch '\A[0-9]+\z' }
    if ($Path -eq 'properties.keyVault.secretIdentifier') {
        return $Value -match '\Ahttps://[a-z0-9-]+\.vault\.azure\.net/secrets/[a-z0-9-]+(/[a-z0-9-]+)?\z'
    }
    if ($Path -eq 'properties.keyVault.identityClientId') {
        return $Value -match '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z'
    }
    $route = switch ($Path) {
        'properties.ownerId' { 'users' }
        'properties.apiVersionSetId' { 'apiVersionSets' }
        'properties.loggerId' { 'loggers' }
        'properties.scope' { 'apis|products' }
    }
    if ($route) {
        $relative = $Value
        if ($Value.StartsWith("$ServiceId/",[StringComparison]::OrdinalIgnoreCase)) {
            $relative = $Value.Substring($ServiceId.Length)
        }
        if ($Path -eq 'properties.scope' -and $relative -eq '/apis') { return $true }
        return $relative -match "\A/($route)/(?!\.{1,2}\z)[a-z0-9_~@.-]+\z"
    }
    return $true
}

function ConvertTo-InventoryResource {
    param($Entry, $Records, $ServiceId, $Settings, [ref] $Failure)
    $metadata = [ordered]@{}
    $references = [ordered]@{}
    $availability = [ordered]@{}
    # A schema stub alone cannot establish that the detail body was available.
    if ($Entry.ResourceType -eq 'ServiceSchema') {
        $Failure.Value = $Settings.Errors.MissingField
        $document = Get-InventoryLeaf $Records[-1] 'properties.document'
        if ($document -is [Collections.IDictionary]) {
            if ($document.psbase.Count -eq 0) { return }
            if ($document.Contains('value') -and ($document['value'] -isnot [string] -or
                [string]::IsNullOrWhiteSpace($document['value']))) { return }
        } elseif ($document -isnot [string] -or [string]::IsNullOrWhiteSpace($document)) { return }
        $availability['properties.document'] = $Settings.Availability.MemoryOnly
    }
    $fields = @($Entry.MetadataFields) + @($Entry.ReferenceFields.psbase.Keys)
    foreach ($required in $Entry.RequiredFields) {
        if ($required -notin $fields) { $fields += $required }
    }
    foreach ($path in $fields) {
        $value = $null
        foreach ($record in $Records) {
            $Failure.Value = $Settings.Errors.InvalidField
            $candidate = Get-InventoryLeaf $record $path
            if ($null -eq $candidate) { continue }
            if (-not (Test-InventoryScalar -Path $path -Value $candidate -ServiceId $ServiceId)) { return }
            if ($null -ne $value -and -not [object]::Equals($candidate,$value)) {
                $Failure.Value = $Settings.Errors.ConflictingField
                return
            }
            $value = $candidate
        }
        if ($null -eq $value) {
            if ($path -in $Entry.RequiredFields) {
                $Failure.Value = $Settings.Errors.MissingField
                return
            }
            $availability[$path] = $Settings.Availability.Missing
            continue
        }
        if ($path -in $Entry.MemoryOnlyFields) {
            $availability[$path] = $Settings.Availability.MemoryOnly
            continue
        }
        $availability[$path] = $Settings.Availability.Present
        if ($Entry.ReferenceFields.Contains($path)) { $references[$path] = $value }
        elseif ($path -in $Entry.MetadataFields) { $metadata[$path] = $value }
        else { return }
    }
    $name = $Records[0]['name']
    if ($name -cmatch ';rev=([0-9]+)\z' -and $metadata['properties.apiRevision'] -cne $Matches[1]) {
        $Failure.Value = $Settings.Errors.IdentityMismatch
        return
    }
    $Failure.Value = $null
    return [pscustomobject]@{
        Type=$Entry.ResourceType; LocalId=$name; ArmId=$Records[0]['id']
        ParentId=if ($Entry.ParentType) { $ServiceId } else { $null }
        Scope=$Entry.Scope; Metadata=$metadata; References=$references; FieldAvailability=$availability
    }
}

function Invoke-ApimInventoryCollection {
    <#
    .SYNOPSIS
        Collects one service or top-level inventory type for one role.
    .DESCRIPTION
        Returns a collection outcome. Data is private and set only on complete projection.
        Never pipe Data to diagnostics or a public destination.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $SourceResourceId,
        [Parameter(Mandatory)][string] $TargetResourceId,
        [Parameter(Mandatory)][string] $Role,
        [Parameter(Mandatory)][string] $ResourceType,
        [Parameter(Mandatory)][ref] $Data,
        [object] $Overrides = @{}
    )
    $Data.Value = $null
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $states = $settings.CollectionStates
    $errors = $settings.Errors
    $result = [pscustomobject]@{
        Type=$null; Scope=$null; State=$states.NotImplemented; Code=$errors.UnverifiedOperation
        PageCount=0; ItemCount=$null; Completeness=$false
    }
    $catalog = Get-ApimResourceCatalog
    foreach ($candidate in $catalog.Resources) {
        if ([string]::Equals($candidate.ResourceType,$ResourceType,[StringComparison]::Ordinal)) {
            $entry = $candidate
            $result.Type = $entry.ResourceType
            $result.Scope = $entry.Scope
            break
        }
    }
    if (-not $result.Type -or $entry.ContractStatus -ne 'Documented') { return $result }
    if ($entry.AssessmentOnly -or ($entry.ParentType -and $entry.ParentType -ne 'Service')) {
        $result.Code = $errors.DeferredScope
        return $result
    }
    $read = @{
        SourceResourceId=$SourceResourceId; TargetResourceId=$TargetResourceId
        Role=$Role; ResourceType=$ResourceType; Overrides=$Overrides
    }
    $serviceId = if ($Role -eq 'Source') { $SourceResourceId.TrimEnd('/') } else { $TargetResourceId.TrimEnd('/') }
    $result.State = $states.Error
    $result.Code = $errors.TransportFailed
    try {
        $items = $null
        $response = Invoke-ApimInventoryRead @read -Operation Discovery -Data ([ref]$items)
        $result.PageCount = $response.Pages
        if ($response.Status -ne $states.Complete) {
            $result.State = $response.Status
            $result.Code = $response.Code
            return $result
        }
        $result.State = $states.Partial
        $result.Code = $errors.InvalidResponse
        if ($items -isnot [array] -or ($entry.Discovery.Shape -eq 'Singleton' -and $items.Count -ne 1)) { return $result }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $projected = [Collections.Generic.List[object]]::new()
        foreach ($item in $items) {
            $result.Code = $errors.IdentityMismatch
            if (-not (Test-ResourceIdentity -Record $item -Entry $entry -ServiceId $serviceId)) { return $result }
            if (-not $seen.Add($item['id'])) {
                $result.Code = $errors.DuplicateIdentity
                return $result
            }
            $records = @($item)
            if ($null -ne $entry.Detail) {
                $bindings = @{}
                if ($entry.Detail.Path -match '\{(\w+)\}') { $bindings[$Matches[1]] = $item['name'] }
                $detail = $null
                $result.Code = $errors.TransportFailed
                $lookup = Invoke-ApimInventoryRead @read -Operation Detail -Identifiers $bindings -Data ([ref]$detail)
                if ($lookup.Status -ne $states.Complete) {
                    $result.Code = $lookup.Code
                    return $result
                }
                $result.Code = $errors.IdentityMismatch
                if ($detail -isnot [array] -or $detail.Count -ne 1 -or
                    -not (Test-ResourceIdentity -Record $detail[0] -Entry $entry -ServiceId $serviceId) -or
                    -not [string]::Equals($detail[0]['id'],$item['id'],[StringComparison]::OrdinalIgnoreCase)) { return $result }
                $records += $detail
            }
            $failure = $null
            $result.Code = $errors.InvalidField
            $resource = ConvertTo-InventoryResource -Entry $entry -Records $records -ServiceId $serviceId -Settings $settings -Failure ([ref]$failure)
            if ($null -eq $resource) {
                $result.Code = $failure
                return $result
            }
            $projected.Add($resource)
        }
        $Data.Value = $projected.ToArray()
        $result.ItemCount = $projected.Count
        $result.State = $states.Complete
        $result.Completeness = $true
        $result.Code = $null
        return $result
    } catch { return $result }
}

function Invoke-ApimInventory {
    <#
    .SYNOPSIS
        Runs both service inventories and writes the two private diagnostic streams.
    .DESCRIPTION
        Directory must be private and outside Git. Data receives private in-memory
        collections only after logging succeeds. Deferred types prevent overall success.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $SourceResourceId,
        [Parameter(Mandatory)][string] $TargetResourceId,
        [Parameter(Mandatory)][string] $Directory,
        [Parameter(Mandatory)][ref] $Data,
        [object] $Overrides = @{}
    )
    $Data.Value = $null
    $config = Get-ApimConfiguration -Overrides $Overrides
    try {
        $source = Resolve-ApimServiceIdentity $SourceResourceId
        $target = Resolve-ApimServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path) { throw 'Identical services.' }
    } catch { throw $config.Errors.InvalidInput }
    $request = @{SourceResourceId=$source.Path;TargetResourceId=$target.Path;Overrides=$Overrides}
    $catalog = Get-ApimResourceCatalog
    $inventory = [ordered]@{Status=$config.CollectionStates.Complete}
    & {
        @{Event=$config.Events.InventoryStarted}
        foreach ($role in 'Source','Target') {
            $side = [ordered]@{Collections=[ordered]@{};Resources=[ordered]@{}}
            $inventory[$role] = $side
            foreach ($entry in $catalog.Resources) {
                $type = $entry.ResourceType
                $items = $null
                $outcome = Invoke-ApimInventoryCollection @request -Role $role -ResourceType $type -Data ([ref]$items)
                $side.Collections[$type] = $outcome
                if ($outcome.Completeness) { $side.Resources[$type] = $items }
                else { $inventory.Status = $config.CollectionStates.Partial }
                $eventRecord = @{
                    Event=$config.Events.CollectionFinished; Role=$role; ResourceType=$type
                    Identity=$request["${role}ResourceId"]; Status=$outcome.State
                }
                if ($outcome.Code) { $eventRecord.Code = $outcome.Code }
                $eventRecord
            }
        }
        @{Event=$config.Events.InventoryFinished; Status=$inventory.Status}
    } | Write-ApimDiagnosticLog -Directory $Directory -Overrides $Overrides
    $Data.Value = $inventory
    return $inventory.Status
}

Export-ModuleMember -Function Invoke-ApimInventoryCollection,Invoke-ApimInventory
