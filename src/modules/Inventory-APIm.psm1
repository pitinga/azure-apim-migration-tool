#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Azure-Authentication','Arm-Client','Resource-Identity','Logging','Relationships','Capabilities','Inventory-Fields','Inventory-Output') {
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
    param($Record, $Entry, [string] $ServiceId, $Bindings)
    $id = Get-InventoryLeaf $Record 'id'
    $name = Get-InventoryLeaf $Record 'name'
    $type = Get-InventoryLeaf $Record 'type'
    if ($id -isnot [string] -or $type -isnot [string] -or
        -not (Test-ApimResourceSegment -Value $name -AllowRevision:($Entry.ResourceType -eq 'Api'))) { return $false }
    # Reserved managed gateway identity is never a self-hosted gateway.
    if ($Entry.ResourceType -eq 'Gateway' -and $name -eq 'managed') { return $false }
    $suffix = $Entry.Discovery.Path
    $typeSuffix = $suffix -replace '/\{\w+\}', ''
    $encodedSuffix = $suffix
    foreach ($slot in $Bindings.Keys) {
        $suffix = $suffix.Replace("{$slot}", $Bindings[$slot])
        $encodedSuffix = $encodedSuffix.Replace("{$slot}", [uri]::EscapeDataString([string] $Bindings[$slot]))
    }
    $expected = $ServiceId
    $expectedEncoded = $ServiceId
    if ($suffix) {
        $expected += "$suffix/$name"
        $expectedEncoded += "$encodedSuffix/$([uri]::EscapeDataString([string] $name))"
        if ($Entry.Detail -and $Entry.Detail.Path.EndsWith('/policies/policy') -and $name -cne 'policy') { return $false }
    } elseif (-not $ServiceId.EndsWith("/$name", [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $idMatches = [string]::Equals($id, $expected, [StringComparison]::OrdinalIgnoreCase) -or
        [string]::Equals($id, $expectedEncoded, [StringComparison]::OrdinalIgnoreCase)
    return $idMatches -and
        [string]::Equals($type, "Microsoft.ApiManagement/service$typeSuffix", [StringComparison]::OrdinalIgnoreCase)
}

function ConvertTo-InventoryResource {
    param($Entry, $Records, $ServiceId, $Settings, [ref] $Failure, $Hints, $FailureField = $null)
    $metadata = [ordered]@{}
    $references = [ordered]@{}
    $availability = [ordered]@{}
    # A schema stub alone cannot establish that the detail body was available.
    if ($Entry.ResourceType -in 'ServiceSchema','ApiSchema') {
        $Failure.Value = $Settings.Errors.MissingField
        if ($null -ne $FailureField) { $FailureField.Value = 'properties.document' }
        $document = Get-InventoryLeaf $Records[-1] 'properties.document'
        if ($Entry.ResourceType -eq 'ApiSchema' -and $null -eq $document) {
            $document = Get-InventoryLeaf $Records[-1] 'properties.value'
        }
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
        $allowDetailOverride = ($Records.Count -gt 1) -and (
            ($path -in $Entry.MemoryOnlyFields) -or
            ($Entry.ResourceType -like '*Policy' -and $path -eq 'properties.format')
        )
        foreach ($record in $Records) {
            $Failure.Value = $Settings.Errors.InvalidField
            $candidate = Get-InventoryLeaf $record $path
            if ($null -eq $candidate) { continue }
            # Optional display labels may be empty; never synthesize an identity.
            if ($path -in $Entry['SelectionLabelFields'] -and $candidate -is [string] -and [string]::IsNullOrWhiteSpace($candidate)) { continue }
            if (-not (Test-InventoryScalar -Path $path -Value $candidate -ServiceId $ServiceId)) {
                if ($null -ne $FailureField) { $FailureField.Value = $path }
                return
            }
            if ($null -ne $value -and -not [object]::Equals($candidate,$value)) {
                if (-not $allowDetailOverride) {
                    $Failure.Value = $Settings.Errors.ConflictingField
                    if ($null -ne $FailureField) { $FailureField.Value = $path }
                    return
                }
            }
            $value = $candidate
        }
        if ($null -eq $value) {
            if ($path -in $Entry.RequiredFields) {
                $Failure.Value = $Settings.Errors.MissingField
                if ($null -ne $FailureField) { $FailureField.Value = $path }
                return
            }
            $availability[$path] = $Settings.Availability.Missing
            continue
        }
        if ($path -in $Entry.MemoryOnlyFields) {
            if ($path -eq 'properties.value') {
                $Failure.Value = $Settings.Errors.InvalidPolicy
                if ($null -ne $FailureField) { $FailureField.Value = $path }
                foreach ($hint in Get-ApimPolicyReference -Xml $value) {
                    $hint.From = $Records[0]['id']
                    $hint.Evidence = 'Policy'
                    $Hints.Add($hint)
                }
            }
            $availability[$path] = $Settings.Availability.MemoryOnly
            continue
        }
        $availability[$path] = $Settings.Availability.Present
        if ($Entry.ReferenceFields.Contains($path)) { $references[$path] = $value }
        elseif ($path -in $Entry.MetadataFields) { $metadata[$path] = $value }
        else { return }
    }
    if ($Entry.ResourceType -eq 'Backend') {
        foreach ($record in $Records) {
            foreach ($hint in Get-ApimBackendReference -Properties $record['properties']) {
                $hint.From = $record['id']
                $hint.Evidence = 'Backend'
                $Hints.Add($hint)
            }
        }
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
    $read = @{SourceResourceId=$SourceResourceId;TargetResourceId=$TargetResourceId;Role=$Role;Overrides=$Overrides}
    $entries = @{}
    foreach ($definition in $catalog.Resources) { $entries[$definition.ResourceType] = $definition }
    $context = @{Read=$read;Settings=$settings;Entries=$entries;Hints=[Collections.Generic.List[object]]::new()}
    return Read-InventoryScope -Context $context -Entry $entry -Data $Data
}

function Read-InventoryScope {
    param($Context, $Entry, $Parent, [ref] $Data)
    $read = $Context.Read.Clone()
    $read.ResourceType = $Entry.ResourceType
    $settings = $Context.Settings
    $states = $settings.CollectionStates
    $errors = $settings.Errors
    $serviceId = $read["$($read.Role)ResourceId"].TrimEnd('/')
    $result = [pscustomobject]@{
        Type=$Entry.ResourceType; Scope=$Entry.Scope; State=$null; Code=$null
        PageCount=0; ItemCount=$null; Completeness=$false
    }
    $Data.Value = $null
    $route = @{}
    $identityEntry = $Entry
    if ($Entry.IdentityKind -eq 'RelatedResource') { $identityEntry = $Context.Entries[$Entry.RelatedResourceType] }
    $result.State = $states.Error
    $result.Code = $errors.TransportFailed
    $failure = $null
    try {
        if ($Parent) {
            $result.Code = $errors.IdentityMismatch
            $parts = $Parent.ArmId.Substring($serviceId.Length).Split('/')
            $template = $Entry.Discovery.Path.Split('/')
            if ($template.Count -ne $parts.Count + 1) { return $result }
            for ($i = 1; $i -lt $parts.Count; $i++) {
                if ($template[$i] -match '^\{(\w+)\}$') { $route[$Matches[1]] = $parts[$i] }
                elseif ($template[$i] -ne $parts[$i]) { return $result }
            }
        }
        $result.Code = $errors.TransportFailed
        $items = $null
        $response = Invoke-ApimInventoryRead @read -Operation Discovery -Identifiers $route -Data ([ref]$items)
        $result.PageCount = $response.Pages
        if ($response.Status -ne $states.Complete) {
            $result.State = $response.Status
            $result.Code = $response.Code
            if ($Context.ContainsKey('OnProgress') -and $null -ne $Context['OnProgress']) {
                $Context['OnProgress'].Invoke('DEBUG', "[$($Context.Read.Role)] $($Entry.ResourceType) http=$($response.HttpStatus) code=$($response.Code)")
            }
            return $result
        }
        $result.State = $states.Partial
        $result.Code = $errors.InvalidResponse
        if ($items -isnot [array] -or ($entry.Discovery.Shape -eq 'Singleton' -and $items.Count -ne 1)) { return $result }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $projected = [Collections.Generic.List[object]]::new()
        $prefetched = [Collections.Generic.Queue[object]]::new()
        for ($index=0; $index -lt $items.Count; $index++) {
            $item = $items[$index]
            $result.Code = $errors.IdentityMismatch
            if ($Entry.IdentityKind -eq 'Revision') {
                $failure = $errors.IdentityMismatch
                $revision = Read-ApiRevision -Record $item -Parent $Parent -Context $Context -Failure ([ref]$failure)
                $result.Code = $failure
                if (-not $revision) { return $result }
                if (-not $seen.Add($revision.ArmId)) { $result.Code = $errors.DuplicateIdentity; return $result }
                $projected.Add($revision)
                continue
            }
            $canonicalId = $item['id']
            if ($Entry.IdentityKind -eq 'RelatedResource') {
                $matchedTop = Test-ResourceIdentity -Record $item -Entry $identityEntry -ServiceId $serviceId -Bindings @{}
                $matchedParent = if (-not $matchedTop) { Test-ResourceIdentity -Record $item -Entry $Entry -ServiceId $serviceId -Bindings $route } else { $false }
                if (-not ($matchedTop -or $matchedParent)) { return $result }
                $canonicalId = "$serviceId$($identityEntry.Discovery.Path)/$($item['name'])"
            } elseif (-not (Test-ResourceIdentity -Record $item -Entry $identityEntry -ServiceId $serviceId -Bindings $route)) {
                if ($Context.ContainsKey('OnProgress') -and $null -ne $Context['OnProgress']) {
                    $expectedType = "Microsoft.ApiManagement/service$($identityEntry.Discovery.Path -replace '/\{\w+\}', '')"
                    $reason = if (-not (Test-ApimResourceSegment -Value $item['name'] -AllowRevision:($identityEntry.ResourceType -eq 'Api'))) { 'segment' }
                        elseif (-not [string]::Equals([string] $item['type'], $expectedType, [StringComparison]::OrdinalIgnoreCase)) { 'type' }
                        else { 'id' }
                    $Context['OnProgress'].Invoke('DEBUG', "[$($Context.Read.Role)] $($Entry.ResourceType) identity-mismatch reason=$reason")
                }
                return $result
            } elseif ($item['id'].Contains('%') -and $identityEntry.Discovery.Path) {
                $suffix = $identityEntry.Discovery.Path
                foreach ($slot in $route.Keys) { $suffix = $suffix.Replace("{$slot}", $route[$slot]) }
                $canonicalId = "$serviceId$suffix/$($item['name'])"
            }
            if (-not $seen.Add($canonicalId)) {
                $result.Code = $errors.DuplicateIdentity
                return $result
            }
            $records = @($item)
            if ($null -ne $entry.Detail) {
                if ($prefetched.Count) {
                    $detail = @($prefetched.Dequeue())
                } else {
                    $bindings = $route.Clone()
                    $pair = @{}
                    if ($entry.Detail.Path -match '/\{(\w+)\}$') {
                        $slot = $Matches[1]
                        $bindings[$slot] = $item['name']
                        if ($read.ContainsKey('ReadSession') -and $settings.Limits.MaxDetailConcurrency -gt 1 -and
                            $entry.Detail.Shape -ceq 'Singleton') {
                            $limit = [Math]::Min($settings.Limits.MaxDetailConcurrency,$settings.Limits.MaxPagesPerCollection)
                            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                            [void]$names.Add($item['name'])
                            $additional = [Collections.Generic.List[hashtable]]::new()
                            for ($j=$index+1; $j -lt $items.Count -and $j -lt $index+$limit; $j++) {
                                $next = $items[$j]
                                if (-not (Test-ResourceIdentity -Record $next -Entry $entry -ServiceId $serviceId -Bindings $route) -or
                                    $seen.Contains($next['id']) -or -not $names.Add($next['name'])) { break }
                                $nextBindings = $route.Clone()
                                $nextBindings[$slot] = $next['name']
                                if (-not $pair.Count) { $pair.SecondIdentifiers = $nextBindings }
                                else { $additional.Add($nextBindings) }
                            }
                            if ($additional.Count) { $pair.AdditionalIdentifiers = $additional.ToArray() }
                        }
                    }
                    $detail = $null
                    $result.Code = $errors.TransportFailed
                    $lookup = Invoke-ApimInventoryRead @read @pair -Operation Detail -Identifiers $bindings -Data ([ref]$detail)
                    if ($lookup.Status -ne $states.Complete) {
                        $result.Code = $lookup.Code
                        return $result
                    }
                    if ($pair.Count) {
                        $expected = 2
                        if ($pair.ContainsKey('AdditionalIdentifiers')) { $expected += $pair.AdditionalIdentifiers.Count }
                        if ($detail -isnot [array] -or $detail.Count -ne $expected) { return $result }
                        for ($j=1; $j -lt $detail.Count; $j++) { $prefetched.Enqueue($detail[$j]) }
                        $detail = @($detail[0])
                    }
                }
                $result.Code = $errors.IdentityMismatch
                if ($detail -isnot [array] -or $detail.Count -ne 1 -or
                    -not (Test-ResourceIdentity -Record $detail[0] -Entry $entry -ServiceId $serviceId -Bindings $route) -or
                    -not [string]::Equals($detail[0]['id'],$item['id'],[StringComparison]::OrdinalIgnoreCase)) { return $result }
                $records += $detail
            }
            $failure = $null
            $failureField = $null
            $result.Code = $errors.InvalidField
            $resource = ConvertTo-InventoryResource -Entry $entry -Records $records -ServiceId $serviceId -Settings $settings -Failure ([ref]$failure) -Hints $Context.Hints -FailureField ([ref]$failureField)
            if ($null -eq $resource) {
                $result.Code = $failure
                if ($Context.ContainsKey('OnProgress') -and $null -ne $Context['OnProgress']) {
                    $Context['OnProgress'].Invoke('DEBUG', "[$($Context.Read.Role)] $($Entry.ResourceType) projection=$failure field=$failureField")
                }
                return $result
            }
            if ($Parent) { $resource.ParentId = $Parent.ArmId }
            if ($Entry.IdentityKind -eq 'RelatedResource' -or $canonicalId -cne $item['id']) { $resource.ArmId = $canonicalId }
            $projected.Add($resource)
        }
        $Data.Value = $projected.ToArray()
        $result.ItemCount = $projected.Count
        $result.State = $states.Complete
        $result.Completeness = $true
        $result.Code = $null
        return $result
    } catch { if ($failure) { $result.Code = $failure }; return $result }
}

function Read-ApiRevision {
    param($Record, $Parent, $Context, [ref] $Failure)
    $id = Get-InventoryLeaf $Record 'apiId'
    $number = Get-InventoryLeaf $Record 'apiRevision'
    $current = Get-InventoryLeaf $Record 'isCurrent'
    $online = Get-InventoryLeaf $Record 'isOnline'
    $expectedFullId = "$($Parent.ArmId);rev=$number"
    $expectedRelId = "/apis/$($Parent.LocalId);rev=$number"
    if ($id -isnot [string] -or $number -isnot [string] -or $number -cnotmatch '\A[0-9]+\z' -or
        $current -isnot [bool] -or ($null -ne $online -and $online -isnot [bool]) -or
        (-not [string]::Equals($id,$expectedFullId,[StringComparison]::OrdinalIgnoreCase) -and
         -not [string]::Equals($id,$expectedRelId,[StringComparison]::OrdinalIgnoreCase))) { return }
    $version = $Parent.Metadata['properties.apiRevision']
    if ($version -and ($version -eq $number) -ne $current) { return }
    $local = "$($Parent.LocalId);rev=$number"
    $read = $Context.Read
    $service = $read["$($read.Role)ResourceId"].TrimEnd('/')
    $detail = $null
    $response = Invoke-ApimInventoryRead @read -ResourceType Api -Operation Detail -Identifiers @{apiId=$local} -Data ([ref]$detail)
    if ($response.Status -ne $Context.Settings.CollectionStates.Complete) { $Failure.Value=$response.Code; return }
    if ($detail -isnot [array] -or $detail.Count -ne 1 -or
        -not (Test-ResourceIdentity -Record $detail[0] -Entry $Context.Entries.Api -ServiceId $service -Bindings @{}) -or
        (-not [string]::Equals($detail[0]['id'],$expectedFullId,[StringComparison]::OrdinalIgnoreCase) -and
         -not ($current -and [string]::Equals($detail[0]['id'],$Parent.ArmId,[StringComparison]::OrdinalIgnoreCase)))) { return }
    $revision = Get-InventoryLeaf $detail[0] 'properties.apiRevision'
    $flag = Get-InventoryLeaf $detail[0] 'properties.isCurrent'
    if ($revision -isnot [string] -or $revision -cne $number -or
        ($null -ne $flag -and ($flag -isnot [bool] -or $flag -ne $current))) { return }
    $metadata = [ordered]@{apiRevision=$number;isCurrent=$current}
    $available = $Context.Settings.Availability
    $fields = [ordered]@{apiRevision=$available.Present;isCurrent=$available.Present;isOnline=$available.Missing}
    if ($null -ne $online) { $metadata.isOnline = $online; $fields.isOnline = $available.Present }
    $Failure.Value = $null
    return [pscustomobject]@{
        Type='ApiRevision'; LocalId=$local; ArmId=$expectedFullId; ParentId=$Parent.ArmId
        Scope=$Context.Entries.ApiRevision.Scope; Metadata=$metadata; References=@{}; FieldAvailability=$fields
    }
}

function Read-InventoryType {
    param($Context, $Entry, $Side, [ref] $Data)
    $states = $Context.Settings.CollectionStates
    $errors = $Context.Settings.Errors
    $result = [pscustomobject]@{
        Type=$Entry.ResourceType; Scope=$Entry.Scope; State=$states.NotImplemented
        Code=$errors.DeferredScope; PageCount=0; ItemCount=$null; Completeness=$false
    }
    $Data.Value = $null
    if ($Entry.ContractStatus -ne 'Documented') { $result.Code=$errors.UnverifiedOperation; return $result }
    if ($Entry.AssessmentOnly) { return $result }
    if ($Context.ContainsKey('OnProgress') -and $null -ne $Context['OnProgress']) {
        $Context['OnProgress'].Invoke('INFO', "[$($Context.Read.Role)] Listing $($Entry.ResourceType)...")
    }
    if (-not $Entry.ParentType -or $Entry.ParentType -eq 'Service') {
        $scopeRes = Read-InventoryScope -Context $Context -Entry $Entry -Data $Data
        if ($Entry.Feature -and $scopeRes.Code -ceq $errors.HttpFailed -and $Side.Resources.Contains('Service')) {
            $sku = $Side.Resources['Service'][0].Metadata['sku.name']
            $features = (Get-ApimResourceCatalog).Features
            if ($features.ContainsKey($Entry.Feature) -and $sku -cin $features[$Entry.Feature].UnsupportedSkus) {
                $Data.Value = @()
                $scopeRes.State = $states.Complete
                $scopeRes.Code = $null
                $scopeRes.ItemCount = 0
                $scopeRes.Completeness = $true
            }
        }
        return $scopeRes
    }
    $result.State = $states.Partial
    $result.Code = $errors.ParentIncomplete
    if (-not $Side.Resources.Contains($Entry.ParentType)) { return $result }
    $parents = $Side.Resources[$Entry.ParentType]
    if ($Entry.ResourceType -eq 'GroupMember') {
        $parents = @($parents | Where-Object { $_.Metadata['properties.type'] -cne 'external' })
    }
    if ($Entry.ParentType -eq 'Api') {
        if ($Entry.ResourceType -eq 'ApiRevision') {
            $parents = @($parents | Where-Object { $_.LocalId -notlike '*;rev=*' })
            if (-not $parents.Count -and $Side.Resources.Api.Count) { return $result }
        } else {
            if (-not $Side.Resources.Contains('ApiRevision')) { return $result }
            $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($api in $parents) { [void]$known.Add($api.ArmId) }
            $parents = @($parents) + @($Side.Resources.ApiRevision | Where-Object {
                -not $_.Metadata.isCurrent -and $known.Add($_.ArmId)
            })
        }
    }
    $combined = [Collections.Generic.List[object]]::new()
    foreach ($parent in $parents) {
        $children = $null
        $part = Read-InventoryScope -Context $Context -Entry $Entry -Parent $parent -Data ([ref]$children)
        $result.PageCount += $part.PageCount
        if (-not $part.Completeness) { $result.Code=$part.Code; return $result }
        if ($Entry.ResourceType -eq 'ApiRevision' -and @($children | Where-Object { $_.Metadata.isCurrent }).Count -ne 1) {
            $result.Code = $errors.IdentityMismatch
            return $result
        }
        $combined.AddRange([object[]]$children)
    }
    $Data.Value = $combined.ToArray()
    $result.ItemCount = $combined.Count
    $result.State = $states.Complete
    $result.Completeness = $true
    $result.Code = $null
    return $result
}

function Invoke-ApimInventory {
    <#
    .SYNOPSIS
        Runs both service inventories and publishes the private inventory pair and diagnostics.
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
        [object] $Overrides = @{},
        [scriptblock] $OnProgress = $null
    )
    $Data.Value = $null
    $config = Get-ApimConfiguration -Overrides $Overrides
    try {
        $source = Resolve-ApimServiceIdentity $SourceResourceId
        $target = Resolve-ApimServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path) { throw 'Identical services.' }
    } catch { throw $config.Errors.InvalidInput }
    Assert-ApimInventoryDestination -Directory $Directory
    $tokenCache = @{}
    $request = @{SourceResourceId=$source.Path;TargetResourceId=$target.Path;Overrides=$Overrides;TokenCache=$tokenCache}
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType] = $entry }
    # Read root collections first, then revisions before any revision-scoped descendants.
    $ordered = @($catalog.Resources | Where-Object { -not $_.ParentType -or $_.ParentType -eq 'Service' })
    $ordered += $entries.ApiRevision
    $ordered += @($catalog.Resources | Where-Object {
        $_.ParentType -and $_.ParentType -ne 'Service' -and $_.ResourceType -ne 'ApiRevision'
    })
    $progressCallback = $OnProgress
    $inventory = [ordered]@{Status=$config.CollectionStates.Complete}
    $readSession = $null
    try {
        $readSession = Get-ApimInventoryReadSession -Overrides $Overrides
        $request.ReadSession = $readSession
        & {
            $unresolved = $false
            @{Event=$config.Events.InventoryStarted}
            foreach ($role in 'Source','Target') {
                $side = [ordered]@{Collections=[ordered]@{};Resources=[ordered]@{};Relationships=@()}
                $inventory[$role] = $side
                $read = $request.Clone()
                $read.Role = $role
                $context = @{Read=$read;Settings=$config;Entries=$entries;OnProgress=$progressCallback}
                $hints = [Collections.Generic.List[object]]::new()
                foreach ($entry in $ordered) {
                    $type = $entry.ResourceType
                    $items = $null
                    $context.Hints = [Collections.Generic.List[object]]::new()
                    $outcome = Read-InventoryType -Context $context -Entry $entry -Side $side -Data ([ref]$items)
                    $side.Collections[$type] = $outcome
                    if ($null -ne $progressCallback) {
                        if ($outcome.State -ceq $config.CollectionStates.Complete) {
                            $progressCallback.Invoke('OK', "[$role] $type ($($outcome.ItemCount) item(s))")
                        } elseif ($outcome.State -cne $config.CollectionStates.NotImplemented) {
                            $progressCallback.Invoke('WARN', "[$role] $type -> $($outcome.State): $($outcome.Code)")
                        } elseif ($outcome.Code -cne $config.Errors.DeferredScope) {
                            $progressCallback.Invoke('DEBUG', "[$role] $type -> $($outcome.State): $($outcome.Code)")
                        }
                    }
                    $eventRecord = @{
                        Event=$config.Events.CollectionFinished; Role=$role; ResourceType=$type
                        Identity=$request["${role}ResourceId"]; Status=$outcome.State
                    }
                    if ($outcome.Code) { $eventRecord.Code = $outcome.Code }
                    $eventRecord
                    if ($outcome.Completeness) {
                        $side.Resources[$type] = $items
                        $hints.AddRange($context.Hints)
                    } elseif ($outcome.State -cne $config.CollectionStates.NotImplemented) {
                        $inventory.Status = $config.CollectionStates.Partial
                    }
                }
                $side.Relationships = @(Resolve-ApimRelationship -Resources $side.Resources -Entries $entries -Hints $hints -ServiceId $request["${role}ResourceId"])
                $side.RelationshipState = $config.CollectionStates.Complete
                foreach ($summary in $side.Collections.psbase.Values) {
                    if (-not $summary.Completeness -and $summary.State -ne $config.CollectionStates.NotImplemented) {
                        $side.RelationshipState = $config.CollectionStates.Partial
                        break
                    }
                }
                $dynamicCount = 0
                foreach ($edge in $side.Relationships) {
                    if ($edge.Resolution -ceq 'DYNAMIC') {
                        $dynamicCount++
                    } elseif ($edge.Resolution -cne 'RESOLVED') {
                        $unresolved = $true
                        $side.RelationshipState = $config.CollectionStates.Partial
                        $inventory.Status = $config.CollectionStates.Partial
                    }
                }
                if ($dynamicCount -gt 0 -and $null -ne $progressCallback) {
                    $progressCallback.Invoke('WARN', "[$role] Found $dynamicCount dynamic policy expression(s) that cannot be statically resolved (review affected policies if selected).")
                }
            }
            $assessment = Get-ApimCapabilityAssessment -Source $inventory.Source -Target $inventory.Target
            foreach ($role in 'Source','Target') {
                $inventory[$role].Capabilities = $assessment[$role].Capabilities
                $inventory[$role].Issues = $assessment[$role].Issues
            }
            $inventory.Comparison = $assessment.Comparison
            if ($assessment.Comparison.HasGaps) { $inventory.Status = $config.CollectionStates.Partial }
            $onOutputError = if ($null -ne $progressCallback) {
                { $progressCallback.Invoke('ERROR', "Output validation failed: $($config.Errors.OutputFailed)") }
            } else { $null }
            try {
                Write-ApimInventoryPair -Inventory $inventory -Directory $Directory -SourceId $source.Path -TargetId $target.Path -OnErrorDetail $onOutputError
            } catch {
                $inventory.Status = $config.CollectionStates.Error
                @{Event=$config.Events.InventoryFinished; Status=$inventory.Status; Code=$config.Errors.OutputFailed}
                return
            }
            $finish = @{Event=$config.Events.InventoryFinished; Status=$inventory.Status}
            if ($unresolved) {
                $finish.Code = $config.Errors.UnresolvedReference
            }
            $finish
        } | Write-ApimDiagnosticLog -Directory $Directory -Overrides $Overrides
    } finally {
        if ($null -ne $readSession) { $readSession.Dispose() }
        Clear-ApimTokenCache -TokenCache $tokenCache
    }
    if ($inventory.Status -eq $config.CollectionStates.Error) { throw $config.Errors.OutputFailed }
    $Data.Value = $inventory
    return $inventory.Status
}

Export-ModuleMember -Function Invoke-ApimInventoryCollection,Invoke-ApimInventory
