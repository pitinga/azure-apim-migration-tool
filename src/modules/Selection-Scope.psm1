#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-ScopeCollectionState {
    param($Body,[string] $Type)
    return $Body.collections[$Type].State
}

function Get-ScopeIndex {
    param($Body,$Entries)
    $index = @{
        Items=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        Children=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    }
    foreach ($type in $Body.resources.psbase.Keys) {
        foreach ($item in $Body.resources[$type]) {
            if ($Entries[$type].IdentityKind -ne 'RelatedResource') { $index.Items.Add($item.ArmId,$item) }
            if ($item.ParentId) {
                $key = "$($item.ParentId)|$type"
                if (-not $index.Children.ContainsKey($key)) { $index.Children.Add($key,[Collections.Generic.List[object]]::new()) }
                $index.Children[$key].Add($item)
            }
        }
    }
    return $index
}

function Get-ChildObservation {
    param($Body,$Index,$Entries,$Candidates,$Excluded)
    $context = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $queue = [Collections.Generic.Queue[object]]::new()
    foreach ($item in $Candidates.Values) { $queue.Enqueue($item) }
    $result = [Collections.Generic.List[object]]::new()
    while ($queue.Count) {
        $item = $queue.Dequeue()
        if ($context.ContainsKey($item.ArmId)) { continue }
        $context.Add($item.ArmId,$item)
        $parentType = if ($item.Type -eq 'ApiRevision') { 'Api' } else { $item.Type }
        foreach ($entry in $Entries.Values) {
            if ($entry.ParentType -ne $parentType -or ($item.Type -eq 'ApiRevision' -and $entry.ResourceType -eq 'ApiRevision')) { continue }
            $type = $entry.ResourceType
            $key = "$($item.ArmId)|$type"
            $ids = [Collections.Generic.List[string]]::new()
            $outside = [Collections.Generic.List[string]]::new()
            $denied = [Collections.Generic.List[string]]::new()
            if ($Index.Children.ContainsKey($key)) {
                foreach ($child in $Index.Children[$key]) {
                    $ids.Add($child.ArmId)
                    # Related views represent associations, not physical children.
                    if ($entry.IdentityKind -ne 'RelatedResource') {
                        if (-not $Candidates.ContainsKey($child.ArmId)) { $outside.Add($child.ArmId) }
                        $queue.Enqueue($child)
                    }
                    if ($Excluded.Contains($child.ArmId)) { $denied.Add($child.ArmId) }
                }
            }
            $result.Add([pscustomobject]@{
                ParentId=$item.ArmId; Type=$type; CollectionState=Get-ScopeCollectionState $Body $type
                Observed=$ids.ToArray(); OutsideClosure=$outside.ToArray(); Excluded=$denied.ToArray()
            })
        }
    }
    return @{Context=$context;Rows=$result.ToArray()}
}

function Get-AssociationObservation {
    param($Body,$Index,$Context,$Explicit,$Settings)
    $rules = $Settings.Planning
    $relevant = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $apiImpact = $false
    foreach ($item in $Context.Values) {
        [void]$relevant.Add($item.ArmId)
        if ($item.Type -in 'Api','ApiRevision','Product','ServicePolicy','PolicyFragment') { $apiImpact = $true }
        if ($item.Type -eq 'ApiRevision') { [void]$relevant.Add(($item.ArmId -replace ';rev=[0-9]+$','')) }
    }
    # Access review follows the observed connected access relationships in both directions.
    # Never use an all-APIs subscription as a shortcut to every API.
    $adjacent = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($edge in $Body.relationships) {
        if ($edge.Kind -notin $rules.AccessEdgeKinds -or $edge.Kind -eq 'AllApis') { continue }
        $endpoints = @($edge.From) + @($edge.To) + @($edge.LinkIds)
        foreach ($id in $endpoints) {
            if (-not $id) { continue }
            if (-not $adjacent.ContainsKey($id)) { $adjacent.Add($id,[Collections.Generic.List[object]]::new()) }
            $adjacent[$id].Add($edge)
        }
    }
    $visit = [Collections.Generic.Queue[string]]::new()
    foreach ($id in $relevant) { $visit.Enqueue($id) }
    while ($visit.Count) {
        $id = $visit.Dequeue()
        if (-not $adjacent.ContainsKey($id)) { continue }
        foreach ($edge in $adjacent[$id]) {
            foreach ($endpoint in @($edge.From) + @($edge.To) + @($edge.LinkIds)) {
                if ($endpoint -and $relevant.Add($endpoint)) { $visit.Enqueue($endpoint) }
            }
        }
    }
    foreach ($id in $relevant) {
        if ($Index.Items.ContainsKey($id) -and $Index.Items[$id].Type -in 'Api','ApiRevision','Product') { $apiImpact = $true }
    }
    $represented = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $result = [Collections.Generic.List[object]]::new()
    foreach ($edge in $Body.relationships) {
        if ($edge.Kind -notin $rules.AccessEdgeKinds -and -not $rules.LinkTypes.ContainsKey($edge.Kind)) { continue }
        $linked = $false
        foreach ($id in $edge.LinkIds) { if ($relevant.Contains($id)) { $linked = $true } }
        if (-not ($relevant.Contains($edge.From) -or ($edge.To -and $relevant.Contains($edge.To)) -or
            $linked -or ($apiImpact -and $edge.Kind -eq 'AllApis'))) { continue }
        $evidence = 'REVIEW_REQUIRED'
        if ($edge.Resolution -ne 'RESOLVED') { $evidence = 'UNRESOLVED' }
        elseif ($rules.LinkTypes.ContainsKey($edge.Kind)) {
            $evidence = if ($edge.LinkIds.Count -eq 0) { 'VIEW_ONLY' }
                        elseif ('View' -notin $edge.Provenance) { 'LINK_ONLY' }
                        else { 'BOTH_OBSERVED' }
            if ($edge.LinkIds.Count -gt 1) { $evidence = 'INCONSISTENT' }
        }
        foreach ($id in $edge.LinkIds) {
            [void]$represented.Add($id)
            if (-not $rules.LinkTypes.ContainsKey($edge.Kind) -or -not $Index.Items.ContainsKey($id)) {
                $evidence = 'INCONSISTENT'
                continue
            }
            $item = $Index.Items[$id]
            $expected = $rules.LinkTypes[$edge.Kind]
            $expectedParent = if ($expected -like 'Tag*') { $edge.To } else { $edge.From }
            $endpoint = if ($expected -like 'Tag*') { $edge.From } else { $edge.To }
            $reference = @($item.References.psbase.Values)
            if ($reference.Count -eq 1 -and -not $reference[0].StartsWith("$($Body.serviceIdentity)/",[StringComparison]::OrdinalIgnoreCase)) {
                $reference[0] = $Body.serviceIdentity + $reference[0]
            }
            if ($item.Type -ne $expected -or $item.ParentId -ne $expectedParent -or
                $reference.Count -ne 1 -or $reference[0] -ne $endpoint) { $evidence = 'INCONSISTENT' }
        }
        $result.Add([pscustomobject]@{
            From=$edge.From; To=$edge.To; Kind=$edge.Kind; LinkIds=$edge.LinkIds; Evidence=$evidence
            ExplicitLinks=@(foreach ($id in $edge.LinkIds) { if ($Explicit.Contains($id)) { $id } })
        })
    }
    foreach ($item in $Context.Values) {
        if ($item.Type -in $rules.LinkTypes.Values -and -not $represented.Contains($item.ArmId)) {
            $result.Add([pscustomobject]@{
                From=$item.ParentId; To=$null; Kind=$item.Type; LinkIds=@($item.ArmId); Evidence='MISSING_EDGE'
                ExplicitLinks=@(if ($Explicit.Contains($item.ArmId)) { $item.ArmId })
            })
        }
    }
    return ,$result.ToArray()
}

function Add-PolicyScope {
    param($Scopes,$Rules,[string] $Id,[string] $Type)
    if ($Rules.ContainsKey($Type)) { $Scopes[$Id]=$Type }
}

function Get-PolicyScopeIndex {
    param($Body,$Index,$Context,$Associations,$Entries,$Settings)
    $rules = $Settings.Planning.PolicyScopes
    $scopes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Context.Values) {
        $node = $item
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        while ($seen.Add($node.ArmId)) {
            Add-PolicyScope -Scopes $scopes -Rules $rules -Id $node.ArmId -Type $node.Type
            if ($node.Type -eq 'ApiRevision') {
                Add-PolicyScope -Scopes $scopes -Rules $rules -Id ($node.ArmId -replace ';rev=[0-9]+$','') -Type Api
            }
            if ($node.Type -eq 'PolicyFragment') { Add-PolicyScope -Scopes $scopes -Rules $rules -Id $Body.serviceIdentity -Type Service }
            if (-not $node.ParentId) { break }
            $type = $Entries[$node.Type].ParentType
            if ($type -eq 'Service' -and -not ($rules.ContainsKey($node.Type) -or $node.Type -in $rules.Values)) { break }
            Add-PolicyScope -Scopes $scopes -Rules $rules -Id $node.ParentId -Type $type
            if (-not $Index.Items.ContainsKey($node.ParentId)) { break }
            $node = $Index.Items[$node.ParentId]
        }
    }
    foreach ($edge in $Associations) {
        if ($edge.Kind -eq 'ProductApi') {
            Add-PolicyScope -Scopes $scopes -Rules $rules -Id $edge.From -Type Product
            if ($edge.To) { Add-PolicyScope -Scopes $scopes -Rules $rules -Id $edge.To -Type Api }
        }
    }
    if ($scopes.Count) { Add-PolicyScope -Scopes $scopes -Rules $rules -Id $Body.serviceIdentity -Type Service }
    return $scopes
}

function Get-AccessObservation {
    param($Body,$Index,$Context,$Associations,$Settings)
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Context.Values) { [void]$ids.Add($item.ArmId) }
    foreach ($edge in $Associations) {
        [void]$ids.Add($edge.From)
        if ($edge.To) { [void]$ids.Add($edge.To) }
    }
    $result = [Collections.Generic.List[object]]::new()
    foreach ($id in $ids) {
        if (-not $Index.Items.ContainsKey($id)) { continue }
        $item = $Index.Items[$id]
        $reason = switch ($item.Type) {
            { $_ -in 'Api','Product' } {
                $required = $item.Metadata['properties.subscriptionRequired']
                if ($required -isnot [bool]) { 'SUBSCRIPTION_REQUIREMENT_UNKNOWN' }
                elseif ($required) { 'SUBSCRIPTION_REQUIRED_REVIEW' }
                else { 'SUBSCRIPTION_OPTIONAL_REVIEW' }
            }
            Group {
                if ($item.Metadata['properties.type'] -eq 'custom') { 'CUSTOM_GROUP_REVIEW' }
                else { 'SYSTEM_EXTERNAL_OR_UNKNOWN_GROUP' }
            }
            Subscription {
                $scope = $item.Metadata['properties.scope']
                if ($scope -in '/apis',"$($Body.serviceIdentity)/apis") { 'ALL_APIS_SCOPE_REVIEW' }
                else { 'SUBSCRIPTION_SCOPE_AND_KEYS_REVIEW' }
            }
            User { 'USER_IDENTITY_REVIEW' }
            CredentialAccessPolicy { 'CREDENTIAL_ACCESS_REVIEW' }
        }
        if ($reason) { $result.Add([pscustomobject]@{Id=$item.ArmId;Type=$item.Type;Reason=$reason}) }
    }
    $collections = [ordered]@{}
    $needsEvidence = @($Context.Values | Where-Object { $_.Type -in $Settings.Planning.AccessEvidenceTypes -or $_.Type -in $Settings.Planning.PolicyScopes.Values -or $_.Type -in 'ApiRevision','CredentialAccessPolicy','PolicyFragment' }).Count -gt 0
    if ($needsEvidence -or $result.Count -or $Associations.Count) {
        foreach ($type in $Settings.Planning.AccessEvidenceTypes) { $collections[$type]=Get-ScopeCollectionState $Body $type }
    }
    return @{Items=$result.ToArray();Collections=$collections}
}

function Get-ApimScopeReview {
    <#
    .SYNOPSIS
        Reviews observable children, associations, policy scopes and access risks without expanding the selection.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)]$Pair,[Parameter(Mandatory)]$Review,[Parameter(Mandatory)]$Request)
    $settings = Get-ApimConfiguration
    $entries = @{}
    foreach ($entry in (Get-ApimResourceCatalog).Resources) { $entries[$entry.ResourceType]=$entry }
    $sides = @{}
    $indexes = @{}
    $policyUnion = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($role in 'Source','Target') {
        $body = $Pair[$role]
        $index = Get-ScopeIndex $body $entries
        $indexes[$role] = $index
        $candidates = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
        $explicit = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $excluded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($role -eq 'Source') {
            foreach ($id in $Request.include) { [void]$explicit.Add($id) }
            foreach ($id in $Request.exclude) { [void]$excluded.Add($id) }
        }
        foreach ($row in $Review.Items) {
            $id = $row.("${role}Id")
            if ($index.Items.ContainsKey($id)) { $item = $index.Items[$id] }
            else { $item = @{ArmId=$id;Type=$row.Type;ParentId=$null} }
            $candidates.Add($id,$item)
        }
        $children = Get-ChildObservation -Body $body -Index $index -Entries $entries -Candidates $candidates -Excluded $excluded
        $links = Get-AssociationObservation -Body $body -Index $index -Context $children.Context -Explicit $explicit -Settings $settings
        $scopes = Get-PolicyScopeIndex -Body $body -Index $index -Context $children.Context -Associations $links -Entries $entries -Settings $settings
        foreach ($id in $scopes.Keys) { $policyUnion[$id.Substring($body.serviceIdentity.Length)]=$scopes[$id] }
        $sides[$role] = @{
            Children=$children.Rows; Associations=$links
            Access=Get-AccessObservation -Body $body -Index $index -Context $children.Context -Associations $links -Settings $settings
        }
    }
    foreach ($role in 'Source','Target') {
        $body = $Pair[$role]
        $side = $sides[$role]
        $side.Policies = @(foreach ($suffix in $policyUnion.Keys) {
            $id = $body.serviceIdentity + $suffix
            $type = $settings.Planning.PolicyScopes[$policyUnion[$suffix]]
            $key = "$id|$type"
            $policies = @(if ($indexes[$role].Children.ContainsKey($key)) { foreach ($item in $indexes[$role].Children[$key]) { $item.ArmId } })
            [pscustomobject]@{
                ScopeId=$id; Type=$type; CollectionState=Get-ScopeCollectionState $body $type
                Observed=$policies; Conditional=($type -eq 'ProductPolicy'); EffectiveState='UNKNOWN'
            }
        })
    }
    return $sides
}

Export-ModuleMember -Function Get-ApimScopeReview
