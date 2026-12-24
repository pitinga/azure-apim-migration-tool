#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity','Private-Storage','Inventory-Output','Plan-Migration-APIm') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-TuiItemDisplayName {
    param($Item, [string[]] $LabelFields = @())
    if ($LabelFields) {
        $labels = @(foreach ($field in $LabelFields) {
            if ($Item.Metadata.Contains($field)) { [string]$Item.Metadata[$field] }
        })
        if ($labels.Count -eq 0) { return 'Name/email unavailable' }
        return ($labels -join ' ')
    }
    foreach ($field in 'properties.displayName','properties.name','name') {
        if ($Item.Metadata.Contains($field) -and -not [string]::IsNullOrWhiteSpace([string]$Item.Metadata[$field])) {
            return [string]$Item.Metadata[$field]
        }
    }
    return [string]$Item.LocalId
}

function Get-TuiQualifiedItemName {
    param($Item, $SourceIndex, [string[]] $LabelFields = @())
    $displayName = Get-TuiItemDisplayName $Item $LabelFields
    $parentId = $Item.ParentId
    for ($depth = 0; $depth -lt 4 -and $parentId -and $SourceIndex.ContainsKey($parentId); $depth++) {
        $parent = $SourceIndex[$parentId]
        $displayName = "$(Get-TuiItemDisplayName $parent) / $displayName"
        if ($parent.Type -ceq 'Api') { break }
        $parentId = $parent.ParentId
    }
    return $displayName
}

function Get-TuiExistingSelection {
    param([string] $Directory, $Settings, [string] $PairDigest)
    $selPath = [IO.Path]::Combine($Directory, $Settings.Files.Selection)
    $file = [IO.FileInfo]::new($selPath)
    if (-not $file.Exists -and $null -eq $file.LinkTarget) {
        return @{ include = @(); exclude = @(); Sha256 = '' }
    }
    try {
        return Read-ApimSelectionRequest -Directory $Directory -Settings $Settings -Digest $PairDigest -AllowEmpty
    } catch {
        throw 'Invalid existing selection.'
    }
}

function New-ApimTuiSelectionState {
    <#
    .SYNOPSIS
        Builds an offline interactive selection model from a verified private inventory pair.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $pair = $null
    if (-not (Test-ApimInventoryPair -Directory $Directory -Data ([ref]$pair))) { throw 'Invalid inventory.' }
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType] = $entry }
    $writeByType = @{}
    foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
    $sourceIndex = Get-ApimPlanningResourceIndex $pair.Source $entries
    $targetIndex = Get-ApimPlanningResourceIndex $pair.Target $entries
    $bundleIndex = Get-ApimApiBundleIndex $sourceIndex $entries $pair.Source.serviceIdentity $settings

    $dynamicIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($edge in $pair.Source.relationships) {
        if ($edge.Resolution -ceq 'DYNAMIC' -and -not [string]::IsNullOrWhiteSpace([string]$edge.From)) {
            [void]$dynamicIds.Add([string]$edge.From)
        }
    }

    $existing = Get-TuiExistingSelection -Directory $Directory -Settings $settings -PairDigest $pair.Digest
    foreach ($id in $existing.include + $existing.exclude) {
        if (-not $sourceIndex.ContainsKey($id)) { throw 'Invalid existing selection.' }
    }
    $selected = [Collections.Generic.HashSet[string]]::new([string[]]$existing.include, [StringComparer]::OrdinalIgnoreCase)
    $folded = 0
    foreach ($id in $existing.include) {
        if (-not $bundleIndex.Owners.ContainsKey($id)) { continue }
        if (-not $selected.Contains($bundleIndex.Owners[$id])) { throw 'API child selection requires reselection.' }
        $folded++
    }
    $excluded = [Collections.Generic.HashSet[string]]::new([string[]]$existing.exclude, [StringComparer]::OrdinalIgnoreCase)
    $items = [Collections.Generic.List[object]]::new()
    $keys = [Collections.Generic.List[string]]::new()
    $selectedMap = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
    $typeSet = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($res in $sourceIndex.psbase.Values) {
        if ($bundleIndex.Owners.ContainsKey($res.ArmId)) { continue }
        $mapped = $pair.Target.serviceIdentity + $res.ArmId.Substring($pair.Source.serviceIdentity.Length)
        $targetStatus = if (-not $pair.Target.collections[$res.Type].Completeness) { 'UNKNOWN' }
                        elseif ($targetIndex.ContainsKey($mapped)) { 'ID_OCCUPIED' }
                        else { 'NOT_OBSERVED' }
        $reason = ''
        if ($excluded.Contains($res.ArmId)) {
            $reason = 'EXPLICIT_EXCLUDE'
        } elseif (-not $writeByType.ContainsKey($res.Type)) {
            $reason = 'NO_WRITE_CONTRACT'
        } elseif ($writeByType[$res.Type].BlockedIdentifiers -contains $res.LocalId) {
            $reason = 'BLOCKED_ID'
        } elseif ($res.Type -ceq 'NamedValue' -and $res.FieldAvailability.Contains('properties.keyVault.secretIdentifier') -and $res.FieldAvailability['properties.keyVault.secretIdentifier'] -ceq 'PRESENT') {
            $reason = 'KEYVAULT_SECRET'
        } elseif ($res.Type -ceq 'Api' -and $res.Metadata.Contains('properties.type') -and $res.Metadata['properties.type'] -and ([string]$res.Metadata['properties.type'] -ine 'http')) {
            $reason = 'NON_HTTP_API'
        } elseif ($res.Type -ceq 'Subscription' -and $res.Metadata.Contains('properties.scope') -and ([string]$res.Metadata['properties.scope'] -ceq '/apis')) {
            $reason = 'ALL_APIS_SUBSCRIPTION'
        }
        $eligible = [string]::IsNullOrEmpty($reason)
        $displayName = Get-TuiQualifiedItemName $res $sourceIndex $entries[$res.Type]['SelectionLabelFields']
        $items.Add([pscustomobject]@{
            ArmId               = $res.ArmId
            Type                = $res.Type
            LocalId             = $res.LocalId
            DisplayName         = $displayName
            Eligible            = $eligible
            IneligibilityReason = $reason
            TargetStatus        = $targetStatus
            HasDynamicPolicy    = $dynamicIds.Contains($res.ArmId)
            BundleChildren      = if ($bundleIndex.Bundles.ContainsKey($res.ArmId)) { $bundleIndex.Bundles[$res.ArmId].Count } else { 0 }
        })
        $keys.Add("$($res.Type)|$displayName|$($res.LocalId)|$($res.ArmId)")
        $selectedMap[$res.ArmId] = $selected.Contains($res.ArmId)
        [void]$typeSet.Add($res.Type)
    }

    $itemArray = $items.ToArray()
    if ($itemArray.Length -gt 1) {
        $keyArray = $keys.ToArray()
        [Array]::Sort($keyArray, $itemArray, [StringComparer]::OrdinalIgnoreCase)
    }
    $availableTypes = @('ALL') + @($typeSet)

    return [pscustomobject]@{
        Directory       = $Directory
        PairSha256      = $pair.Digest
        SelectionSha256 = $existing.Sha256
        FoldedChildCount = $folded
        ExcludedIds     = [string[]]$existing.exclude
        SourceServiceId = $pair.Source.serviceIdentity
        TargetServiceId = $pair.Target.serviceIdentity
        InventoryStatus = $pair.Source.status
        Items           = $itemArray
        SelectedMap     = $selectedMap
        AvailableTypes  = $availableTypes
        FilterText      = ''
        TypeFilter      = 'ALL'
        EligibleOnly    = $false
        CursorIndex     = 0
        ScrollOffset    = 0
    }
}

function Get-ApimTuiVisibleItem {
    <#
    .SYNOPSIS
        Returns the items currently matching the active type, eligibility, and text filters.
    #>
    [OutputType([object[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $State)
    $list = [Collections.Generic.List[object]]::new()
    $hasType = -not [string]::IsNullOrWhiteSpace($State.TypeFilter) -and $State.TypeFilter -ine 'ALL'
    $hasText = -not [string]::IsNullOrWhiteSpace($State.FilterText)
    foreach ($item in $State.Items) {
        if ($hasType -and $item.Type -ine $State.TypeFilter) { continue }
        if ($State.EligibleOnly -and -not $item.Eligible) { continue }
        if ($hasText) {
            $match = $item.Type.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.LocalId.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.DisplayName.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.ArmId.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase)
            if (-not $match) { continue }
        }
        $list.Add($item)
    }
    return ,$list.ToArray()
}

function Set-ApimTuiFilter {
    <#
    .SYNOPSIS
        Updates filter fields on the TUI selection state and resets cursor position.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $State,
        [string] $FilterText,
        [string] $TypeFilter,
        [Nullable[bool]] $EligibleOnly
    )
    if ($PSBoundParameters.ContainsKey('FilterText')) { $State.FilterText = $FilterText }
    if ($PSBoundParameters.ContainsKey('TypeFilter')) {
        $State.TypeFilter = if ([string]::IsNullOrWhiteSpace($TypeFilter)) { 'ALL' } else { $TypeFilter }
    }
    if ($PSBoundParameters.ContainsKey('EligibleOnly') -and $null -ne $EligibleOnly) {
        $State.EligibleOnly = [bool]$EligibleOnly
    }
    $State.CursorIndex = 0
    $State.ScrollOffset = 0
    return $State
}

function Switch-ApimTuiSelection {
    <#
    .SYNOPSIS
        Toggles the selection state of a resource by ARM ID and returns the new boolean state.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string] $ArmId
    )
    if (-not $State.SelectedMap.ContainsKey($ArmId)) { throw 'Unknown resource.' }
    $next = -not $State.SelectedMap[$ArmId]
    if ($next) {
        $item = $State.Items | Where-Object { $_.ArmId -eq $ArmId } | Select-Object -First 1
        if ($null -eq $item -or -not $item.Eligible) { throw 'Resource is not eligible.' }
    }
    $State.SelectedMap[$ArmId] = $next
    return $next
}

function Select-ApimTuiEligible {
    <#
    .SYNOPSIS
        Marks all eligible items (or visible eligible items) as selected and returns the count newly selected.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] $State,
        [switch] $VisibleOnly
    )
    $pool = if ($VisibleOnly) { Get-ApimTuiVisibleItem -State $State } else { $State.Items }
    $added = 0
    foreach ($item in $pool) {
        if ($item.Eligible -and -not $State.SelectedMap[$item.ArmId]) {
            $State.SelectedMap[$item.ArmId] = $true
            $added++
        }
    }
    return $added
}

function Clear-ApimTuiSelection {
    <#
    .SYNOPSIS
        Clears selection on all items (or visible items) and returns the count cleared.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] $State,
        [switch] $VisibleOnly
    )
    $pool = if ($VisibleOnly) { Get-ApimTuiVisibleItem -State $State } else { $State.Items }
    $cleared = 0
    foreach ($item in $pool) {
        if ($State.SelectedMap[$item.ArmId]) {
            $State.SelectedMap[$item.ArmId] = $false
            $cleared++
        }
    }
    return $cleared
}

function Get-TuiSelectedArmId {
    param($State)
    $ids = [Collections.Generic.List[string]]::new()
    foreach ($item in $State.Items) {
        if ($State.SelectedMap[$item.ArmId]) { $ids.Add($item.ArmId) }
    }
    return ,$ids.ToArray()
}

function Get-ApimTuiPreview {
    <#
    .SYNOPSIS
        Computes an offline dependency-closure and target-evidence preview for the current selection.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $State)
    $ids = Get-TuiSelectedArmId -State $State
    if ($ids.Length -eq 0) {
        return [pscustomobject]@{
            GraphClear        = $false
            Executable        = $false
            Selected          = 0
            Dependencies      = 0
            Total             = 0
            Issues            = 0
            TargetOccupied    = 0
            TargetNotObserved = 0
            TargetUnknown     = 0
            HasCycle          = $false
        }
    }
    $reviewData = $null
    $summary = Get-ApimSelectionReview -Directory $State.Directory -Data ([ref]$reviewData) -SelectionOverride @{ include = $ids; exclude = $State.ExcludedIds }
    return [pscustomobject]@{
        GraphClear        = (-not $summary.HasCycle -and $summary.Issues -eq 0)
        Executable        = $false
        Selected          = $summary.Selected
        Dependencies      = $summary.Dependencies
        Total             = ($summary.Selected + $summary.Dependencies)
        Issues            = $summary.Issues
        TargetOccupied    = $summary.TargetOccupied
        TargetNotObserved = $summary.TargetNotObserved
        TargetUnknown     = $summary.TargetUnknown
        HasCycle          = $summary.HasCycle
    }
}

function Save-ApimTuiSelection {
    <#
    .SYNOPSIS
        Writes the current selection to selection.json bound to the inventory pair SHA-256.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $State,
        [object] $Overrides = @{}
    )
    $ids = Get-TuiSelectedArmId -State $State
    if ($ids.Length -eq 0) { throw 'Empty selection.' }
    foreach ($item in $State.Items) {
        if ($State.SelectedMap[$item.ArmId] -and -not $item.Eligible) { throw 'Selection contains ineligible resources.' }
    }
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $pair = $null
    if (-not (Test-ApimInventoryPair -Directory $State.Directory -Data ([ref]$pair)) -or $pair.Digest -cne $State.PairSha256) {
        throw 'Inventory changed; reopen the TUI.'
    }
    $current = Get-TuiExistingSelection -Directory $State.Directory -Settings $settings -PairDigest $State.PairSha256
    if ($current.Sha256 -cne $State.SelectionSha256) { throw 'Selection changed; reopen the TUI.' }
    $selPath = [IO.Path]::Combine($State.Directory, $settings.Files.Selection)
    $planPath = [IO.Path]::Combine($State.Directory, $settings.Files.Plan)
    $payload = [ordered]@{
        pairSha256 = $State.PairSha256
        include    = @($ids)
        exclude    = @($State.ExcludedIds)
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 6 -WarningAction Stop -ErrorAction Stop
    Write-ApimPrivateFile -Path $selPath -Content $json -ExpectedDigest $State.SelectionSha256
    return [pscustomobject]@{
        Saved           = $true
        SelectionPath   = $selPath
        IncludedCount   = $ids.Length
        PairSha256      = $State.PairSha256
        HasExistingPlan = [IO.File]::Exists($planPath)
    }
}

Export-ModuleMember -Function New-ApimTuiSelectionState,Get-ApimTuiVisibleItem,Set-ApimTuiFilter,Switch-ApimTuiSelection,Select-ApimTuiEligible,Clear-ApimTuiSelection,Get-ApimTuiPreview,Save-ApimTuiSelection