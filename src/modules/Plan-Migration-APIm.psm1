#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity','Private-Storage','Inventory-Output','Selection-Scope','Selection-Compatibility') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Read-ApimSelectionRequest {
    <#
    .SYNOPSIS
        Reads the validated, pair-bound private selection envelope.
    #>
    param($Directory,$Settings,$Digest,[switch] $AllowEmpty)
    $path = [IO.Path]::Combine($Directory,$Settings.Files.Selection)
    $bytes = Read-ApimPrivateSnapshot -Path $path -Limit $Settings.Planning.SelectionLimitBytes
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $doc = [Text.Json.JsonDocument]::Parse($text,$options)
    try {
        $root = $doc.RootElement
        if ($root.GetPropertyCount() -ne 3 -or
            -not [string]::Equals($root.GetProperty('pairSha256').GetString(),$Digest,[StringComparison]::Ordinal)) {
            throw 'Wrong selection envelope.'
        }
        $request = @{}
        $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($field in 'include','exclude') {
            $ids = [Collections.Generic.List[string]]::new()
            foreach ($element in $root.GetProperty($field).EnumerateArray()) {
                $id = $element.GetString()
                if ([string]::IsNullOrWhiteSpace($id) -or -not $unique.Add($id)) { throw 'Invalid selection.' }
                $ids.Add($id)
            }
            $request[$field] = $ids.ToArray()
        }
        if (-not $AllowEmpty -and -not $request.include.Count) { throw 'Empty selection.' }
        $request.Sha256 = Get-ApimByteDigest $bytes
        return $request
    } finally { $doc.Dispose() }
}

function Get-DependencyReview {
    param($Pair,$Request,$Settings)
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType] = $entry }
    $source = Get-ApimPlanningResourceIndex $Pair.Source $entries
    $target = Get-ApimPlanningResourceIndex $Pair.Target $entries
    $bundleIndex = Get-ApimApiBundleIndex $source $entries $Pair.Source.serviceIdentity $Settings
    $productBundleIndex = Get-ApimProductBundleIndex $source $entries $Pair.Source.serviceIdentity $Settings
    $writeTypes = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($contract in $catalog.WriteContracts) { [void]$writeTypes.Add($contract.ResourceType) }
    $queue = [Collections.Generic.Queue[string]]::new()
    $selected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $excluded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $Request.include + $Request.exclude) {
        if (-not $source.ContainsKey($id)) { throw 'Unknown selection.' }
    }
    foreach ($id in $Request.exclude) { [void]$excluded.Add($id) }
    foreach ($id in $Request.include) {
        [void]$selected.Add($id)
        $queue.Enqueue($id)
    }
    $edges = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($edge in $Pair.Source.relationships) {
        if (-not $edges.ContainsKey($edge.From)) { $edges.Add($edge.From,[Collections.Generic.List[object]]::new()) }
        $edges[$edge.From].Add($edge)
    }
    $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $issues = [Collections.Generic.List[object]]::new()
    $hasApi = $false
    $releaseHistoryCount = 0
    while ($queue.Count) {
        $id = $queue.Dequeue()
        if ($rows.ContainsKey($id)) { continue }
        $item = $source[$id]
        $mapped = $Pair.Target.serviceIdentity + $item.ArmId.Substring($Pair.Source.serviceIdentity.Length)
        $observation = if (-not $Pair.Target.collections[$item.Type].Completeness) { 'UNKNOWN' }
                       elseif ($target.ContainsKey($mapped)) { 'ID_OCCUPIED' }
                       else { 'NOT_OBSERVED' }
        $row = [pscustomobject]@{
            SourceId=$item.ArmId; TargetId=$mapped; Type=$item.Type; Explicit=$selected.Contains($id)
            TargetEvidence=$observation; Dependencies=[Collections.Generic.List[string]]::new()
        }
        $rows.Add($id,$row)
        if ($bundleIndex.Bundles.ContainsKey($id)) {
            $hasApi = $true
            if (-not $selected.Contains($id)) {
                $issues.Add([pscustomobject]@{From=$id;Kind='Api';Reason='API_ROOT_NOT_SELECTED'})
                continue
            }
            foreach ($child in $bundleIndex.Bundles[$id]) {
                # Release history is inventory evidence only; never replay or activate releases automatically.
                if ($child.Type -ceq 'ApiRelease') {
                    $releaseHistoryCount++
                    continue
                }
                if ($excluded.Contains($child.ArmId)) {
                    $issues.Add([pscustomobject]@{From=$id;Kind=$child.Type;Reason='EXCLUDED'})
                    continue
                }
                # Current revision is a verified alias of the API, not a second write.
                if ($child.Type -ceq 'ApiRevision' -and $child.Metadata.isCurrent -eq $true) { continue }
                # Membership is not a dependency edge; the actual child -> parent
                # execution dependency remains intact and does not form a cycle.
                $queue.Enqueue($child.ArmId)
            }
        }
        if ($productBundleIndex.Bundles.ContainsKey($id) -and $selected.Contains($id)) {
            $hasApi = $true
            foreach ($child in $productBundleIndex.Bundles[$id]) {
                if ($excluded.Contains($child.ArmId)) {
                    $issues.Add([pscustomobject]@{From=$id;Kind=$child.Type;Reason='EXCLUDED'})
                    continue
                }
                $queue.Enqueue($child.ArmId)
            }
        }
        if ($item.Type -ceq 'ApiRelease') {
            $issues.Add([pscustomobject]@{From=$item.ArmId;Kind='ApiRelease';Reason='RELEASE_ACTIVATION_EXCLUDED'})
        }
        $outgoing = @(if ($edges.ContainsKey($id)) { foreach ($edge in $edges[$id]) { $edge } })
        if ($item.Type -in $Settings.Planning.LinkTypes.Values) {
            # The inventory graph represents links as logical endpoint-to-endpoint edges.
            # When the physical link itself is selected, review its parent and referenced endpoint too.
            $outgoing += @{Kind='Parent';To=$item.ParentId;Resolution='RESOLVED'}
            foreach ($field in $entries[$item.Type].ReferenceFields.psbase.Keys) {
                $endpoint = $item.References[$field]
                if (-not $endpoint) {
                    $outgoing += @{Kind=$field;To=$null;Resolution='MISSING'}
                    continue
                }
                if (-not $endpoint.StartsWith("$($Pair.Source.serviceIdentity)/",[StringComparison]::OrdinalIgnoreCase)) {
                    $endpoint = $Pair.Source.serviceIdentity + $endpoint
                }
                $outgoing += @{Kind=$field;To=$endpoint;Resolution='RESOLVED'}
            }
        }
        foreach ($edge in $outgoing) {
            if ($edge.Kind -eq 'Parent' -and $edge.To -eq $Pair.Source.serviceIdentity -and $edge.Resolution -eq 'RESOLVED') { continue }
            $reason = if ($edge.Resolution -ne 'RESOLVED') { $edge.Resolution }
                      elseif ($edge.Kind -eq 'AllApis') { 'BROAD_SCOPE' }
                      elseif ($excluded.Contains($edge.To)) { 'EXCLUDED' }
                      elseif (-not $source.ContainsKey($edge.To)) { 'UNAVAILABLE' }
                      else { $null }
            if ($reason) {
                $issues.Add([pscustomobject]@{From=$item.ArmId;Kind=$edge.Kind;Reason=$reason})
                continue
            }
            $row.Dependencies.Add($source[$edge.To].ArmId)
            $queue.Enqueue($edge.To)
        }
    }
    if ($hasApi) {
        foreach ($item in $rows.Values) {
            if (-not $writeTypes.Contains($item.Type)) {
                $issues.Add([pscustomobject]@{From=$item.SourceId;Kind=$item.Type;Reason='NO_WRITE_CONTRACT'})
            }
        }
    }
    # Count incoming edges in the reachable subgraph. Shared dependencies are not cycles.
    $degree = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $rows.Keys) { $degree.Add($id,0) }
    foreach ($row in $rows.Values) {
        foreach ($to in $row.Dependencies) { $degree[$to]++ }
    }
    foreach ($id in $degree.Keys) { if ($degree[$id] -eq 0) { $queue.Enqueue($id) } }
    $visited = 0
    while ($queue.Count) {
        $visited++
        foreach ($to in $rows[$queue.Dequeue()].Dependencies) {
            $degree[$to]--
            if ($degree[$to] -eq 0) { $queue.Enqueue($to) }
        }
    }
    return [pscustomobject]@{
        Status=$Settings.Planning.Blocked; Executable=$false; PairSha256=$Pair.Digest
        InventoryStatus=$Pair.Source.status; RelationshipState=$Pair.Source.relationshipState
        Selection=$Request; CapturedAtUtc=$null; SourceServiceId=$Pair.Source.serviceIdentity; TargetServiceId=$Pair.Target.serviceIdentity
        HasCycle=($visited -ne $rows.Count); ReleaseHistoryCount=$releaseHistoryCount
        Items=@($rows.Values); Issues=$issues.ToArray(); Scope=$null; Compatibility=$null
    }
}

function Get-ApiBundleEvidenceIssue {
    param($Review,$Pair,$Scope,$Settings)
    $issues = [Collections.Generic.List[object]]::new()
    $apiIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Review.Items) {
        if ($item.Type -ceq 'Api') { [void]$apiIds.Add($item.SourceId) }
    }
    if ($apiIds.Count -eq 0) { return ,$issues.ToArray() }
    foreach ($child in $Scope.Source.Children) {
        if ($child.CollectionState -ceq $Settings.CollectionStates.Complete) { continue }
        # Scope observations are constructed from verified identities. Restrict
        # required evidence to API ownership, not optional subscriptions/product access.
        $relativeId = $child.ParentId.Substring($Pair.Source.serviceIdentity.Length)
        if ($relativeId -notmatch '^/apis/([^/;]+)(?:;rev=[0-9]+)?(?:/|$)') { continue }
        $owner = "$($Pair.Source.serviceIdentity)/apis/$($Matches[1])"
        if ($apiIds.Contains($owner)) {
            $issues.Add([pscustomobject]@{From=$owner;Kind=$child.Type;Reason='INCOMPLETE_CHILD_COLLECTION'})
        }
    }
    foreach ($association in $Scope.Source.Associations) {
        if ($association.Kind -notin 'ApiTag','OperationTag' -or $association.Evidence -ceq 'BOTH_OBSERVED') { continue }
        $relativeId = $association.From.Substring($Pair.Source.serviceIdentity.Length)
        if ($relativeId -notmatch '^/apis/([^/;]+)(?:;rev=[0-9]+)?(?:/|$)') { continue }
        $owner = "$($Pair.Source.serviceIdentity)/apis/$($Matches[1])"
        if ($apiIds.Contains($owner)) {
            $issues.Add([pscustomobject]@{From=$owner;Kind=$association.Kind;Reason='INCOMPLETE_TAG_ASSOCIATION'})
        }
    }
    # Reverse tag links can be absent when the collection failed even if a related view exists.
    foreach ($type in $Settings.Planning.LinkTypes.ApiTag,$Settings.Planning.LinkTypes.OperationTag) {
        if ($Pair.Source.collections[$type].Completeness) { continue }
        foreach ($apiId in $apiIds) {
            $issues.Add([pscustomobject]@{From=$apiId;Kind=$type;Reason='INCOMPLETE_CHILD_COLLECTION'})
        }
    }
    return ,$issues.ToArray()
}

function Get-ApimSelectionReview {
    <#
    .SYNOPSIS
        Reviews explicit selections and their outgoing dependencies locally without authorizing execution.
    .DESCRIPTION
        Data receives private review details only on success. Pipeline output contains aggregate counts only.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Directory,[Parameter(Mandatory)][ref] $Data,[hashtable] $SelectionOverride = $null)
    $Data.Value = $null
    $settings = Get-ApimConfiguration
    try {
        $pair = $null
        if (-not (Test-ApimInventoryPair -Directory $Directory -Data ([ref]$pair))) { throw 'Invalid inventory.' }
        $request = if ($null -ne $SelectionOverride) {
            $req = @{}
            $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($field in 'include','exclude') {
                $ids = [Collections.Generic.List[string]]::new()
                if ($SelectionOverride.ContainsKey($field) -and $null -ne $SelectionOverride[$field]) {
                    foreach ($id in $SelectionOverride[$field]) {
                        if ([string]::IsNullOrWhiteSpace([string]$id) -or -not $unique.Add([string]$id)) { throw 'Invalid selection.' }
                        $ids.Add([string]$id)
                    }
                }
                $req[$field] = $ids.ToArray()
            }
            if (-not $req.include.Count) { throw 'Empty selection.' }
            $req.Sha256 = ''
            $req
        } else {
            Read-ApimSelectionRequest -Directory $Directory -Settings $settings -Digest $pair.Digest
        }
        $review = Get-DependencyReview -Pair $pair -Request $request -Settings $settings
        $counts = @{UNKNOWN=0;ID_OCCUPIED=0;NOT_OBSERVED=0}
        foreach ($item in $review.Items) { $counts[$item.TargetEvidence]++ }
        $scope = Get-ApimScopeReview -Pair $pair -Review $review -Request $request
        $bundleIssues = Get-ApiBundleEvidenceIssue -Review $review -Pair $pair -Scope $scope -Settings $settings
        $review.Issues = @($review.Issues) + @($bundleIssues)
        $scopeCounts = @{}
        foreach ($role in 'Source','Target') {
            $side = $scope[$role]
            $scopeCounts[$role] = [pscustomobject]@{
                ChildrenOutsideClosure=0; IncompleteChildCollections=0; Associations=$side.Associations.Count
                PolicyScopes=$side.Policies.Count; AccessReviews=$side.Access.Items.Count
                AssociationGaps=@($side.Associations | Where-Object Evidence -in 'VIEW_ONLY','LINK_ONLY','INCONSISTENT','UNRESOLVED','MISSING_EDGE').Count
                PolicyCollectionGaps=@($side.Policies | Where-Object CollectionState -ne $settings.CollectionStates.Complete).Count
                AccessCollectionGaps=@($side.Access.Collections.psbase.Values | Where-Object { $_ -ne $settings.CollectionStates.Complete }).Count
            }
            foreach ($child in $side.Children) {
                $scopeCounts[$role].ChildrenOutsideClosure += $child.OutsideClosure.Count
                if ($child.CollectionState -ne $settings.CollectionStates.Complete) { $scopeCounts[$role].IncompleteChildCollections++ }
            }
        }
        $review.CapturedAtUtc = $pair.Source.capturedAtUtc
        $review.Scope = $scope
        $review.Compatibility = Get-ApimCompatibilityReview -Pair $pair -Review $review
        $optionalAccessCount = @($review.Items | Where-Object { $_.Type -in $settings.Planning.OptionalAccessTypes }).Count
        $Data.Value = $review
        return [pscustomobject]@{
            Status=$review.Status; Executable=$false; Selected=$request.include.Count
            Dependencies=($review.Items.Count - $request.include.Count); HasCycle=$review.HasCycle
            OptionalAccess=$optionalAccessCount; ReleaseHistory=$review.ReleaseHistoryCount
            Issues=$review.Issues.Count; InventoryStatus=$review.InventoryStatus
            TargetUnknown=$counts.UNKNOWN; TargetOccupied=$counts.ID_OCCUPIED; TargetNotObserved=$counts.NOT_OBSERVED
            SourceScope=$scopeCounts.Source; TargetScope=$scopeCounts.Target
            Compatibility=$review.Compatibility.Summary
        }
    } catch { throw $settings.Planning.Failed }
}

Export-ModuleMember -Function Get-ApimSelectionReview,Read-ApimSelectionRequest
