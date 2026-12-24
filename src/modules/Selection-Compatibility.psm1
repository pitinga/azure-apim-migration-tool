#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-FeatureEvidence {
    param($Item,$Body,$Rules,$Unknown,$Unsupported)
    $rule = $null
    if ($Item.Type -in $Rules.DeveloperAccountTypes) { $rule = $Rules.DeveloperAccounts }
    elseif ($Item.Type -eq 'Api') { $rule = $Rules.ApiKinds[[string]$Item.Metadata['properties.type']] }
    if ($rule) {
        $sku = $Body.capabilities.Sku
        if ($sku -cin $rule.UnsupportedSkus) { return $Unsupported }
        if ($sku -cin $rule.SupportedSkus) { return 'SUPPORTED' }
        return $Unknown
    }
    return $Body.capabilities.Collections[$Item.Type].Documented
}

function Get-RelativeIdentity {
    param($Value,[string] $Base)
    if ($null -ne $Value -and $Value.StartsWith("$Base/",[StringComparison]::OrdinalIgnoreCase)) {
        return $Value.Substring($Base.Length)
    }
    if ($Value -eq $Base) { return '' }
    return $Value
}

function Test-ProjectionMatch {
    param($Left,$Right,$Pair,$Availability,[string[]]$SelectionLabelFields = @())
    if ($Left.ParentId -and $Right.ParentId) {
        if ((Get-RelativeIdentity $Left.ParentId $Pair.Source.serviceIdentity) -ne
            (Get-RelativeIdentity $Right.ParentId $Pair.Target.serviceIdentity)) { return $false }
    } elseif ($Left.ParentId -ne $Right.ParentId) { return $false }
    foreach ($field in $Left.FieldAvailability.psbase.Keys) {
        # UI labels do not prove reuse; the existing live user equivalence gate still applies.
        if ($field -in $SelectionLabelFields) { continue }
        if ($Left.FieldAvailability[$field] -cne $Right.FieldAvailability[$field]) { return $false }
        if ($Left.FieldAvailability[$field] -ne $Availability.Present) { continue }
        if ($Left.References.Contains($field)) {
            if ((Get-RelativeIdentity $Left.References[$field] $Pair.Source.serviceIdentity) -ne
                (Get-RelativeIdentity $Right.References[$field] $Pair.Target.serviceIdentity)) { return $false }
        } elseif ($Left.Type -eq 'Subscription' -and $field -eq 'properties.scope') {
            if ((Get-RelativeIdentity $Left.Metadata[$field] $Pair.Source.serviceIdentity) -ne
                (Get-RelativeIdentity $Right.Metadata[$field] $Pair.Target.serviceIdentity)) { return $false }
        } elseif ($Left.Metadata[$field] -cne $Right.Metadata[$field]) { return $false }
    }
    return $true
}

function Get-CollisionKey {
    param($Item,$Base,$Rules)
    if (-not $Rules.CollisionFields.Contains($Item.Type)) { return $null }
    $parts = [Collections.Generic.List[string]]::new()
    $parts.Add($Item.Type)
    if ($Item.Type -eq 'Operation') { $parts.Add((Get-RelativeIdentity $Item.ParentId $Base)) }
    foreach ($field in $Rules.CollisionFields[$Item.Type]) {
        $value = $Item.Metadata[$field]
        if ($value -isnot [string]) { return $null }
        $parts.Add($value)
    }
    return ConvertTo-Json -InputObject $parts.ToArray() -Compress
}

function Add-CollisionObservation {
    param($Index,$Key,$Id)
    if ($null -eq $Key) { return }
    if (-not $Index.ContainsKey($Key)) { $Index.Add($Key,[Collections.Generic.List[string]]::new()) }
    $Index[$Key].Add($Id)
}

function Get-QuotaObservation {
    param($Items,$Target,$Settings)
    $result = @{}
    $unknown = $Settings.CollectionStates.Unknown
    foreach ($item in $Items) {
        if (-not $result.ContainsKey($item.Type)) {
            $type = $item.Type
            $result[$type] = @{
                SelectedCount=0; TargetCount=$Target.capabilities.Collections[$type].Count
                PublishedLimit=$Target.capabilities.PublishedLimits[$type]
                AdditiveEstimate=$null; State=$unknown; EffectiveQuota=$unknown
            }
        }
        $result[$item.Type].SelectedCount++
    }
    foreach ($quota in $result.Values) {
        if ($null -eq $quota.TargetCount) { continue }
        $quota.AdditiveEstimate = [long]$quota.TargetCount + $quota.SelectedCount
        if ($null -ne $quota.PublishedLimit) {
            $quota.State = if ($quota.AdditiveEstimate -gt $quota.PublishedLimit) { 'ABOVE' }
                           elseif ($quota.AdditiveEstimate -eq $quota.PublishedLimit) { 'AT' }
                           else { 'BELOW' }
        }
    }
    return $result
}

function Add-ScopeBlocker {
    param($Review,$Rows,$Settings,$Globals)
    $codes = $Settings.Planning.Compatibility
    foreach ($issue in $Review.Issues) { [void]$Rows[$issue.From].Reasons.Add($codes.DependencyGap) }
    if ($Review.HasCycle) { [void]$Globals.Add($codes.Cycle) }
    foreach ($role in 'Source','Target') {
        $side = $Review.Scope[$role]
        $byId = @{}
        foreach ($row in $Rows.Values) { $byId[$row.("${role}Id")] = $row }
        foreach ($child in $side.Children) {
            if ($child.OutsideClosure.Count -or $child.CollectionState -ne $Settings.CollectionStates.Complete) {
                [void]$Globals.Add($codes.ChildGap)
                if ($byId.ContainsKey($child.ParentId)) { [void]$byId[$child.ParentId].Reasons.Add($codes.ChildGap) }
            }
        }
        foreach ($edge in $side.Associations) {
            if ($edge.Evidence -notin 'VIEW_ONLY','LINK_ONLY','INCONSISTENT','UNRESOLVED','MISSING_EDGE') { continue }
            [void]$Globals.Add($codes.AssociationGap)
            foreach ($id in @($edge.From) + @($edge.To) + @($edge.LinkIds)) {
                if ($id -and $byId.ContainsKey($id)) { [void]$byId[$id].Reasons.Add($codes.AssociationGap) }
            }
        }
        if ($side.Policies.Count) { [void]$Globals.Add($codes.PolicyGap) }
        if ($side.Access.Items.Count -or $side.Access.Collections.Count) { [void]$Globals.Add($codes.AccessGap) }
    }
}

function Resolve-DependencyBlocker {
    param($Rows,$Items)
    $reverse = @{}
    $blocked = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($item in $Items) {
        $id = $item.SourceId
        if ($Rows[$id].Reasons.Count -and $blocked.Add($id)) { $queue.Enqueue($id) }
        foreach ($dep in $item.Dependencies) {
            if (-not $reverse.ContainsKey($dep)) { $reverse[$dep]=[Collections.Generic.List[string]]::new() }
            $reverse[$dep].Add($id)
        }
    }
    while ($queue.Count) {
        $id = $queue.Dequeue()
        if (-not $reverse.ContainsKey($id)) { continue }
        foreach ($dependent in $reverse[$id]) {
            if ($blocked.Add($dependent)) { $queue.Enqueue($dependent) }
        }
    }
    foreach ($item in $Items) {
        $row = $Rows[$item.SourceId]
        $row.DependencyBlockers = @(foreach ($dep in $item.Dependencies) { if ($blocked.Contains($dep)) { $dep } })
        $row.Reasons = @($row.Reasons)
    }
}

function Get-ApimCompatibilityReview {
    <#
    .SYNOPSIS
        Assesses selected resource projections, published limits and blocking dependencies offline.
    .DESCRIPTION
        A match is not equivalence, absence is not permission to create, and a
        published limit is not effective quota. Details remain private.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)]$Pair,[Parameter(Mandatory)]$Review)
    $settings = Get-ApimConfiguration
    $catalog = Get-ApimResourceCatalog
    $rules = $catalog.PlanningEvidence
    $codes = $settings.Planning.Compatibility
    $capability = $settings.CapabilityIssues
    $unknown = $settings.CollectionStates.Unknown
    $unsupported = $settings.CollectionStates.Unsupported
    $entries = @{}
    foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType]=$entry }
    $source = Get-ApimPlanningResourceIndex $Pair.Source $entries
    $target = Get-ApimPlanningResourceIndex $Pair.Target $entries
    $targetKeys = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $sourceKeys = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $missingKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $target.Values) {
        $key = Get-CollisionKey -Item $item -Base $Pair.Target.serviceIdentity -Rules $rules
        if ($null -eq $key -and $rules.CollisionFields.Contains($item.Type)) { [void]$missingKeys.Add($item.Type) }
        Add-CollisionObservation -Index $targetKeys -Key $key -Id $item.ArmId
    }
    foreach ($item in $Review.Items) {
        $key = Get-CollisionKey -Item $source[$item.SourceId] -Base $Pair.Source.serviceIdentity -Rules $rules
        if ($null -eq $key -and $rules.CollisionFields.Contains($item.Type)) { [void]$missingKeys.Add($item.Type) }
        Add-CollisionObservation -Index $sourceKeys -Key $key -Id $item.SourceId
    }
    $quotas = Get-QuotaObservation -Items $Review.Items -Target $Pair.Target -Settings $settings
    $rows = @{}
    $globals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Pair.Source.relationshipState -ne $settings.CollectionStates.Complete -or
        $Pair.Target.relationshipState -ne $settings.CollectionStates.Complete) { [void]$globals.Add($capability.Relationships) }
    if ($Pair.Target.comparison.WorkspaceCoverageGap) { [void]$globals.Add($capability.WorkspaceCoverage) }
    foreach ($item in $Review.Items) {
        $left = $source[$item.SourceId]
        $row = [pscustomobject]@{
            SourceId=$item.SourceId; TargetId=$item.TargetId; Type=$item.Type
            SourceFeature=Get-FeatureEvidence -Item $left -Body $Pair.Source -Rules $rules -Unknown $unknown -Unsupported $unsupported
            TargetFeature=Get-FeatureEvidence -Item $left -Body $Pair.Target -Rules $rules -Unknown $unknown -Unsupported $unsupported
            Projection=$item.TargetEvidence; CollisionIds=@(); DependencyBlockers=@()
            Reasons=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            ReuseAuthorized=$false; WriteSupport=$unknown
        }
        $rows[$item.SourceId]=$row
        if ($null -eq $Pair.Source.capabilities.Collections[$item.Type].Count) { [void]$row.Reasons.Add($capability.Incomplete) }
        if ($row.SourceFeature -eq $unsupported) { [void]$row.Reasons.Add($capability.Conflict) }
        elseif ($row.SourceFeature -eq $unknown) { [void]$row.Reasons.Add($capability.Unmapped) }
        if ($row.TargetFeature -eq $unsupported) { [void]$row.Reasons.Add($capability.TargetUnsupported) }
        elseif ($row.TargetFeature -eq $unknown) { [void]$row.Reasons.Add($capability.TargetUnknown) }
        if ($item.TargetEvidence -eq 'UNKNOWN') { [void]$row.Reasons.Add($codes.UnknownTarget) }
        elseif ($item.TargetEvidence -eq 'ID_OCCUPIED') {
            [void]$row.Reasons.Add($codes.Occupied)
            $right = $target[$item.TargetId]
            $row.Projection = if ($right.Type -ne $left.Type) { $codes.TypeMismatch }
                              elseif (Test-ProjectionMatch -Left $left -Right $right -Pair $Pair -Availability $settings.Availability -SelectionLabelFields $entries[$left.Type]['SelectionLabelFields']) { $codes.Match }
                              else { $codes.Different }
        }
        if ($rules.CollisionFields.Contains($item.Type)) {
            $key = Get-CollisionKey -Item $left -Base $Pair.Source.serviceIdentity -Rules $rules
            if ($missingKeys.Contains($item.Type)) { [void]$row.Reasons.Add($codes.MissingKey) }
            if ($null -ne $key) {
                $row.CollisionIds = @(
                    foreach ($id in $sourceKeys[$key]) { if ($id -ne $item.SourceId) { $id } }
                    if ($targetKeys.ContainsKey($key)) { foreach ($id in $targetKeys[$key]) { if ($id -ne $item.TargetId) { $id } } }
                )
                if ($row.CollisionIds.Count) { [void]$row.Reasons.Add($codes.Collision) }
            }
        }
        $quotaReason = switch ($quotas[$item.Type].State) {
            ABOVE { $capability.LimitExceeded }
            AT { $capability.LimitReached }
            UNKNOWN { $capability.LimitUnknown }
        }
        if ($quotaReason) { [void]$row.Reasons.Add($quotaReason) }
        $needsLoggerMap = $item.Type -in 'Logger','ApiDiagnostic','ServiceDiagnostic'
        if (-not $needsLoggerMap) {
            foreach ($dep in $item.Dependencies) {
                if ($source.ContainsKey($dep) -and $source[$dep].Type -ceq 'Logger') {
                    $needsLoggerMap = $true
                    break
                }
            }
        }
        if ($needsLoggerMap) { [void]$row.Reasons.Add($codes.LoggerMapping) }
        if ($item.Type -ceq 'ApiRelease') { [void]$row.Reasons.Add($codes.ReleaseActivation) }
    }
    Add-ScopeBlocker -Review $Review -Rows $rows -Settings $settings -Globals $globals
    Resolve-DependencyBlocker -Rows $rows -Items $Review.Items
    $items = @($rows.Values)
    return @{
        Items=$items; Quotas=$quotas; GlobalBlockers=@($globals); LimitScope='SERVICE_ONLY'
        EffectiveQuota=$unknown; WriteSupport=$unknown; Executable=$false
        Summary=[pscustomobject]@{
            Unsupported=@($items | Where-Object TargetFeature -eq $unsupported).Count
            FeatureUnknown=@($items | Where-Object TargetFeature -eq $unknown).Count
            ProjectionMatches=@($items | Where-Object Projection -eq $codes.Match).Count
            ProjectionDifferences=@($items | Where-Object Projection -in $codes.Different,$codes.TypeMismatch).Count
            PotentialCollisions=@($items | Where-Object { $_.CollisionIds.Count }).Count
            DirectBlockers=@($items | Where-Object { $_.Reasons.Count }).Count
            DependencyBlocked=@($items | Where-Object { $_.DependencyBlockers.Count }).Count
            GlobalBlockers=$globals.Count; LimitAtOrAbove=@($quotas.Values | Where-Object State -in 'AT','ABOVE').Count
            LimitUnknown=@($quotas.Values | Where-Object State -eq $unknown).Count
        }
    }
}

Export-ModuleMember -Function Get-ApimCompatibilityReview
