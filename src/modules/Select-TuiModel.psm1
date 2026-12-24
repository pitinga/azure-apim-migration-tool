#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity','Private-Storage','Inventory-Output','Plan-Migration-APIm') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-TuiRelativeId {
    param($Value, [string] $Base)
    if ($null -ne $Value -and ([string]$Value).StartsWith("$Base/", [StringComparison]::OrdinalIgnoreCase)) {
        return ([string]$Value).Substring($Base.Length)
    }
    if ($Value -eq $Base) { return '' }
    return $Value
}

function Resolve-TuiServiceScopedId {
    param([AllowNull()][string] $Reference, [string] $ServiceId)
    if ([string]::IsNullOrWhiteSpace($Reference)) { return $null }
    $trimmed = $Reference.TrimEnd('/')
    if ($trimmed.StartsWith("$ServiceId/", [StringComparison]::OrdinalIgnoreCase)) { return $trimmed }
    if ($trimmed.StartsWith('/', [StringComparison]::Ordinal)) { return "$ServiceId$trimmed" }
    return "$ServiceId/$trimmed"
}

function Test-TuiProjectionEquivalent {
    param($Left, $Right, [string] $SourceBase, [string] $TargetBase, $Availability, [string[]] $LabelFields = @())
    if ($Right.Type -cne $Left.Type) { return $false }
    if (($Left.Type -ceq 'Group' -and $Left.LocalId -cin 'administrators','developers','guests') -or
        ($Left.Type -ceq 'User' -and $Left.LocalId -ceq '1')) {
        return $true
    }
    if ($Left.ParentId -and $Right.ParentId) {
        if ((Get-TuiRelativeId $Left.ParentId $SourceBase) -ne (Get-TuiRelativeId $Right.ParentId $TargetBase)) { return $false }
    } elseif ($Left.ParentId -ne $Right.ParentId) { return $false }

    foreach ($field in $Left.FieldAvailability.psbase.Keys) {
        if ($LabelFields -and ($field -in $LabelFields)) { continue }
        if ($Left.FieldAvailability[$field] -cne $Right.FieldAvailability[$field]) { return $false }
        if ($Left.FieldAvailability[$field] -cne $Availability.Present) { continue }
        if ($Left.References.Contains($field)) {
            if ((Get-TuiRelativeId $Left.References[$field] $SourceBase) -ne (Get-TuiRelativeId $Right.References[$field] $TargetBase)) { return $false }
        } elseif ($Left.Type -ceq 'Subscription' -and $field -ceq 'properties.scope') {
            if ((Get-TuiRelativeId $Left.Metadata[$field] $SourceBase) -ne (Get-TuiRelativeId $Right.Metadata[$field] $TargetBase)) { return $false }
        } elseif ($Left.Metadata[$field] -cne $Right.Metadata[$field]) { return $false }
    }
    return $true
}

function Get-TuiCollisionKey {
    param($Item, [string] $Base, $CollisionFields)
    if (-not $CollisionFields.Contains($Item.Type)) { return $null }
    $parts = [Collections.Generic.List[string]]::new()
    $parts.Add($Item.Type)
    if ($Item.Type -ceq 'Operation') { $parts.Add([string](Get-TuiRelativeId $Item.ParentId $Base)) }
    foreach ($field in $CollisionFields[$Item.Type]) {
        $value = $Item.Metadata[$field]
        if ($value -isnot [string]) { return $null }
        $parts.Add($value)
    }
    return (ConvertTo-Json -InputObject $parts.ToArray() -Compress)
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
        if ($parent.Type -ceq 'Api' -or $parent.Type -ceq 'Product') { break }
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

function Format-TuiBaseBlockReason {
    param([string] $Reason, [string] $Detail = '')
    $msg = switch ($Reason) {
        'EXPLICIT_EXCLUDE'      { 'Blocked: explicitly excluded in selection.json.' }
        'NO_WRITE_CONTRACT'     { 'Blocked: write contract is disabled under P0 safety rules.' }
        'BLOCKED_ID'            { 'Blocked: built-in system identifier (reused automatically when needed).' }
        'KEYVAULT_SECRET'       { 'Blocked: Key Vault-backed Named Value requires manual target setup.' }
        'NON_HTTP_API'          { 'Blocked: only HTTP APIs are supported by active write contracts.' }
        'ALL_APIS_SUBSCRIPTION' { 'Blocked: global all-APIs (/apis) subscriptions are excluded.' }
        'UNSUPPORTED_CHILD'     { "Blocked: contains unsupported child resource ($Detail)." }
        'TARGET_CONFLICT'       { 'Blocked: target already has a different configuration with the same ID.' }
        'TARGET_COLLISION'      { 'Blocked: target already has another resource using the same route or key.' }
        default                 { "Blocked: $Reason." }
    }
    return $msg
}

function Format-TuiNameSummary {
    param([string[]] $Ids, $ItemById)
    $names = [Collections.Generic.List[string]]::new()
    foreach ($id in $Ids) {
        if ($ItemById.ContainsKey($id)) {
            $it = $ItemById[$id]
            $names.Add($(if ($it.DisplayName -and $it.DisplayName -ine $it.LocalId) { "$($it.DisplayName) ($($it.LocalId))" } else { $it.LocalId }))
        } else {
            $names.Add(($id.Split('/'))[-1])
        }
        if ($names.Count -ge 3) { break }
    }
    $suffix = if ($Ids.Count -gt 3) { " (+$($Ids.Count - 3) more)" } else { '' }
    return (($names -join ', ') + $suffix)
}

function Add-TuiUniqueLink {
    param($Map, [string] $Key, [string] $TargetId)
    if (-not $Map.ContainsKey($Key)) {
        $Map[$Key] = [Collections.Generic.List[string]]::new()
    }
    if (-not $Map[$Key].Contains($TargetId)) {
        $Map[$Key].Add($TargetId)
    }
}

function Update-ApimTuiWizardState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param($State)
    $g = $State.Graph
    $itemById = $g.ItemById

    # 1. APIs (root selection)
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'Api') { continue }
        $item.Locked = $false
        if (-not $item.BaseEligible) {
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } else {
            $item.Eligible = $true
            $item.IneligibilityReason = ''
            $isSel = $State.SelectedApis.ContainsKey($item.ArmId) -and $State.SelectedApis[$item.ArmId]
            $State.SelectedMap[$item.ArmId] = $isSel
            $targetNote = if ($item.TargetMode -ceq 'EQUIVALENT') { 'already equivalent on target' } else { 'new on target' }
            $item.ReasonText = if ($isSel) {
                "Selected ($targetNote): includes $($item.BundleChildren) child item(s) ($($item.ReusedChildren) already equivalent on target)."
            } else {
                "Optional API root ($targetNote): select to include its $($item.BundleChildren) child item(s)."
            }
        }
    }

    # 2. Products (depend on Step 1 APIs)
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'Product') { continue }
        $item.Locked = $false
        $apis = @(if ($g.ProductApis.ContainsKey($item.ArmId)) { $g.ProductApis[$item.ArmId] })
        if (-not $item.BaseEligible) {
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($g.BadProductDep.ContainsKey($item.ArmId) -and $g.BadProductDep[$item.ArmId]) {
            $item.Eligible = $false
            $item.IneligibilityReason = 'BLOCKED_DEPENDENCY'
            $item.ReasonText = 'Blocked: product has an unresolved link or blocked custom group dependency.'
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($apis.Count -eq 0) {
            $item.Eligible = $false
            $item.IneligibilityReason = 'NO_LINKED_APIS'
            $item.ReasonText = 'Blocked: standalone product has no linked APIs.'
            $State.SelectedMap[$item.ArmId] = $false
        } else {
            $missingApis = @(foreach ($aid in $apis) { if (-not ($State.SelectedMap.ContainsKey($aid) -and $State.SelectedMap[$aid])) { $aid } })
            if ($missingApis.Count -gt 0) {
                $item.Eligible = $false
                $item.IneligibilityReason = 'UNSELECTED_API'
                $item.ReasonText = "Blocked: contains unselected API(s): $(Format-TuiNameSummary $missingApis $itemById)."
                $State.SelectedMap[$item.ArmId] = $false
            } else {
                $item.Eligible = $true
                $item.IneligibilityReason = ''
                $optedOut = $State.UserOptedOut.ContainsKey($item.ArmId) -and $State.UserOptedOut[$item.ArmId]
                $State.SelectedMap[$item.ArmId] = (-not $optedOut)
                $item.ReasonText = "Linked to selected API(s): $(Format-TuiNameSummary $apis $itemById) (Space to toggle)."
            }
        }
    }

    # 3. Subscriptions (depend on Steps 1-2 APIs and Products)
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'Subscription') { continue }
        $item.Locked = $false
        $scopeTarget = if ($g.SubScope.ContainsKey($item.ArmId)) { $g.SubScope[$item.ArmId] } else { $null }
        if (-not $item.BaseEligible) {
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($g.BadSubDep.ContainsKey($item.ArmId) -and $g.BadSubDep[$item.ArmId]) {
            $item.Eligible = $false
            $item.IneligibilityReason = 'BLOCKED_DEPENDENCY'
            $item.ReasonText = 'Blocked: assigned owner user has a conflict or cannot be migrated.'
            $State.SelectedMap[$item.ArmId] = $false
        } elseif (-not $scopeTarget -or -not ($State.SelectedMap.ContainsKey($scopeTarget) -and $State.SelectedMap[$scopeTarget])) {
            $item.Eligible = $false
            $item.IneligibilityReason = 'UNSELECTED_SCOPE'
            $scopeLabel = if ($scopeTarget) { Format-TuiNameSummary @($scopeTarget) $itemById } else { 'unknown scope' }
            $item.ReasonText = "Blocked: scope targets unselected resource ($scopeLabel)."
            $State.SelectedMap[$item.ArmId] = $false
        } else {
            $item.Eligible = $true
            $item.IneligibilityReason = ''
            $optedOut = $State.UserOptedOut.ContainsKey($item.ArmId) -and $State.UserOptedOut[$item.ArmId]
            $State.SelectedMap[$item.ArmId] = (-not $optedOut)
            $item.ReasonText = "Scoped to selected $(Format-TuiNameSummary @($scopeTarget) $itemById) (Space to toggle)."
        }
    }

    # 4. Groups (depend on Step 2 Products)
    $reqProdsByGroup = @{}
    foreach ($prodId in $g.ProductCustomGroups.Keys) {
        if (-not ($State.SelectedMap.ContainsKey($prodId) -and $State.SelectedMap[$prodId])) { continue }
        foreach ($grpId in $g.ProductCustomGroups[$prodId]) {
            Add-TuiUniqueLink -Map $reqProdsByGroup -Key $grpId -TargetId $prodId
        }
    }
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'Group') { continue }
        if (-not $item.BaseEligible) {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($reqProdsByGroup.ContainsKey($item.ArmId)) {
            $prods = $reqProdsByGroup[$item.ArmId].ToArray()
            $item.Eligible = $true
            $item.Locked = $true
            $item.IneligibilityReason = ''
            $State.SelectedMap[$item.ArmId] = $true
            $item.ReasonText = "[FIXED] Required by selected Product(s): $(Format-TuiNameSummary $prods $itemById). Deselect Product in Step 2 to remove."
        } else {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = 'UNLINKED_GROUP'
            $item.ReasonText = 'Blocked: group is not linked to any selected Product.'
            $State.SelectedMap[$item.ArmId] = $false
        }
    }

    # 5. Users (depend on Step 3 Subscriptions and Step 4 Groups)
    $reqSubsByUser = @{}
    foreach ($subId in $g.SubOwner.Keys) {
        if (-not ($State.SelectedMap.ContainsKey($subId) -and $State.SelectedMap[$subId])) { continue }
        $ownerId = $g.SubOwner[$subId]
        Add-TuiUniqueLink -Map $reqSubsByUser -Key $ownerId -TargetId $subId
    }
    $linkedGroupsByUser = @{}
    foreach ($grpId in $g.GroupUsers.Keys) {
        if (-not ($State.SelectedMap.ContainsKey($grpId) -and $State.SelectedMap[$grpId])) { continue }
        foreach ($uid in $g.GroupUsers[$grpId]) {
            Add-TuiUniqueLink -Map $linkedGroupsByUser -Key $uid -TargetId $grpId
        }
    }
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'User') { continue }
        if (-not $item.BaseEligible) {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($reqSubsByUser.ContainsKey($item.ArmId)) {
            $subs = $reqSubsByUser[$item.ArmId].ToArray()
            $item.Eligible = $true
            $item.Locked = $true
            $item.IneligibilityReason = ''
            $State.SelectedMap[$item.ArmId] = $true
            $item.ReasonText = "[FIXED] Assigned owner of selected Subscription(s): $(Format-TuiNameSummary $subs $itemById). Deselect Subscription in Step 3 to remove."
        } elseif ($linkedGroupsByUser.ContainsKey($item.ArmId)) {
            $grps = $linkedGroupsByUser[$item.ArmId].ToArray()
            $item.Eligible = $true
            $item.Locked = $false
            $item.IneligibilityReason = ''
            $optedOut = $State.UserOptedOut.ContainsKey($item.ArmId) -and $State.UserOptedOut[$item.ArmId]
            $State.SelectedMap[$item.ArmId] = (-not $optedOut)
            $item.ReasonText = "Member of selected Group(s): $(Format-TuiNameSummary $grps $itemById) (optional, Space to toggle)."
        } else {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = 'UNLINKED_USER'
            $item.ReasonText = 'Blocked: user has no selected Subscription or Group.'
            $State.SelectedMap[$item.ArmId] = $false
        }
    }

    # 6. Named Values & Auto-Tags (depend on selected APIs & Products)
    $reqOwnersByNv = @{}
    $reqOwnersByTag = @{}
    $anyDynamicSelected = $false
    foreach ($rootId in $g.BundleRoots) {
        if (-not ($State.SelectedMap.ContainsKey($rootId) -and $State.SelectedMap[$rootId])) { continue }
        if ($g.OwnerHasDynamic.ContainsKey($rootId) -and $g.OwnerHasDynamic[$rootId]) {
            $anyDynamicSelected = $true
        }
        if ($g.OwnerNamedValues.ContainsKey($rootId)) {
            foreach ($nvId in $g.OwnerNamedValues[$rootId]) {
                Add-TuiUniqueLink -Map $reqOwnersByNv -Key $nvId -TargetId $rootId
            }
        }
        if ($g.OwnerTags.ContainsKey($rootId)) {
            foreach ($tagId in $g.OwnerTags[$rootId]) {
                Add-TuiUniqueLink -Map $reqOwnersByTag -Key $tagId -TargetId $rootId
            }
        }
    }
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'NamedValue') { continue }
        if (-not $item.BaseEligible) {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $baseMsg = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            if ($reqOwnersByNv.ContainsKey($item.ArmId)) {
                $owners = $reqOwnersByNv[$item.ArmId].ToArray()
                $baseMsg += " Referenced by selected $(Format-TuiNameSummary $owners $itemById) (plan will block)."
            }
            $item.ReasonText = $baseMsg
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($reqOwnersByNv.ContainsKey($item.ArmId)) {
            $owners = $reqOwnersByNv[$item.ArmId].ToArray()
            $item.Eligible = $true
            $item.Locked = $true
            $item.IneligibilityReason = ''
            $State.SelectedMap[$item.ArmId] = $true
            $item.ReasonText = "[FIXED] Referenced by policy in: $(Format-TuiNameSummary $owners $itemById). Deselect parent API/Product to remove."
        } elseif ($anyDynamicSelected) {
            $item.Eligible = $true
            $item.Locked = $false
            $item.IneligibilityReason = ''
            $optedIn = $State.UserOptedIn.ContainsKey($item.ArmId) -and $State.UserOptedIn[$item.ArmId]
            $State.SelectedMap[$item.ArmId] = $optedIn
            $item.ReasonText = 'Optional: dynamic policy expression detected in selection; select if needed at runtime.'
        } else {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = 'UNREFERENCED_NAMED_VALUE'
            $item.ReasonText = 'Blocked: not referenced by any selected API or Product policy.'
            $State.SelectedMap[$item.ArmId] = $false
        }
    }
    foreach ($item in $State.Items) {
        if ($item.Type -cne 'Tag') { continue }
        if (-not $item.BaseEligible) {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = $item.BaseReason
            $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.BaseReason -Detail $item.BaseDetail
            $State.SelectedMap[$item.ArmId] = $false
        } elseif ($reqOwnersByTag.ContainsKey($item.ArmId)) {
            $owners = $reqOwnersByTag[$item.ArmId].ToArray()
            $item.Eligible = $true
            $item.Locked = $true
            $item.IneligibilityReason = ''
            $State.SelectedMap[$item.ArmId] = $true
            $item.ReasonText = "[FIXED] Automatically included for: $(Format-TuiNameSummary $owners $itemById)."
        } else {
            $item.Locked = $false
            $item.Eligible = $false
            $item.IneligibilityReason = 'UNREFERENCED_TAG'
            $item.ReasonText = 'Blocked: tag is not associated with any selected API or Product.'
            $State.SelectedMap[$item.ArmId] = $false
        }
    }

    # 7. Remaining non-wizard resource types & legacy invalid selections
    foreach ($item in $State.Items) {
        if ($item.Type -cin 'Api','Product','Subscription','Group','User','NamedValue','Tag') { continue }
        $item.Locked = $false
        $item.Eligible = $false
        $item.IneligibilityReason = $item.BaseReason
        $item.ReasonText = Format-TuiBaseBlockReason -Reason $item.IneligibilityReason -Detail $item.BaseDetail
        $State.SelectedMap[$item.ArmId] = $false
    }
    foreach ($item in $State.Items) {
        if (-not $item.Eligible -and $State.LegacyIneligibleSelected.ContainsKey($item.ArmId) -and $State.LegacyIneligibleSelected[$item.ArmId]) {
            $State.SelectedMap[$item.ArmId] = $true
        }
    }
}

function Sync-TuiIneligibleOptOut {
    param($State)
    foreach ($item in $State.Items) {
        if (-not $item.Eligible -and $State.UserOptedOut.ContainsKey($item.ArmId)) {
            $State.UserOptedOut[$item.ArmId] = $false
        }
    }
}

function New-ApimTuiSelectionState {
    <#
    .SYNOPSIS
        Builds a 7-step guided offline interactive selection model from a verified private inventory pair.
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
    $sourceSvc = $pair.Source.serviceIdentity
    $targetSvc = $pair.Target.serviceIdentity
    $sourceIndex = Get-ApimPlanningResourceIndex $pair.Source $entries
    $targetIndex = Get-ApimPlanningResourceIndex $pair.Target $entries
    $apiBundleIndex = Get-ApimApiBundleIndex $sourceIndex $entries $sourceSvc $settings
    $productBundleIndex = Get-ApimProductBundleIndex $sourceIndex $entries $sourceSvc $settings

    $existing = Get-TuiExistingSelection -Directory $Directory -Settings $settings -PairDigest $pair.Digest
    foreach ($id in $existing.include + $existing.exclude) {
        if (-not $sourceIndex.ContainsKey($id)) { throw 'Invalid existing selection.' }
    }
    $existingSet = [Collections.Generic.HashSet[string]]::new([string[]]$existing.include, [StringComparer]::OrdinalIgnoreCase)
    $folded = 0
    foreach ($id in $existing.include) {
        if ($apiBundleIndex.Owners.ContainsKey($id)) {
            if (-not $existingSet.Contains($apiBundleIndex.Owners[$id])) { throw 'API child selection requires reselection.' }
            $folded++
        } elseif ($productBundleIndex.Owners.ContainsKey($id)) {
            if (-not $existingSet.Contains($productBundleIndex.Owners[$id])) { throw 'Invalid existing selection.' }
            $folded++
        }
    }
    $excluded = [Collections.Generic.HashSet[string]]::new([string[]]$existing.exclude, [StringComparer]::OrdinalIgnoreCase)

    # Target equivalence & alternate-key collision lookup
    $collisionFields = $catalog.PlanningEvidence.CollisionFields
    $targetCollisions = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($tRes in $targetIndex.psbase.Values) {
        $cKey = Get-TuiCollisionKey -Item $tRes -Base $targetSvc -CollisionFields $collisionFields
        if ($null -ne $cKey) {
            if (-not $targetCollisions.ContainsKey($cKey)) { $targetCollisions[$cKey] = [Collections.Generic.List[string]]::new() }
            $targetCollisions[$cKey].Add($tRes.ArmId)
        }
    }
    $targetStatusById = @{}
    $targetModeById = @{}
    $collisionById = @{}
    foreach ($sRes in $sourceIndex.psbase.Values) {
        $mapped = $targetSvc + $sRes.ArmId.Substring($sourceSvc.Length)
        if (-not $pair.Target.collections[$sRes.Type].Completeness) {
            $targetStatusById[$sRes.ArmId] = 'UNKNOWN'
            $targetModeById[$sRes.ArmId] = 'UNKNOWN'
        } elseif ($targetIndex.ContainsKey($mapped)) {
            $targetStatusById[$sRes.ArmId] = 'ID_OCCUPIED'
            $eq = Test-TuiProjectionEquivalent -Left $sRes -Right $targetIndex[$mapped] -SourceBase $sourceSvc -TargetBase $targetSvc -Availability $settings.Availability -LabelFields $entries[$sRes.Type]['SelectionLabelFields']
            $targetModeById[$sRes.ArmId] = if ($eq) { 'EQUIVALENT' } else { 'CONFLICT' }
        } else {
            $targetStatusById[$sRes.ArmId] = 'NOT_OBSERVED'
            $targetModeById[$sRes.ArmId] = 'NEW'
        }
        $hasCol = $false
        $sKey = Get-TuiCollisionKey -Item $sRes -Base $sourceSvc -CollisionFields $collisionFields
        if ($null -ne $sKey -and $targetCollisions.ContainsKey($sKey)) {
            foreach ($tid in $targetCollisions[$sKey]) {
                if ($tid -ine $mapped) { $hasCol = $true; break }
            }
        }
        $collisionById[$sRes.ArmId] = $hasCol
    }

    $childToRoot = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $apiBundleIndex.Owners.Keys) { $childToRoot[$k] = $apiBundleIndex.Owners[$k] }
    foreach ($k in $productBundleIndex.Owners.Keys) { $childToRoot[$k] = $productBundleIndex.Owners[$k] }

    # Base eligibility per non-child item
    $baseReasonById = @{}
    $baseDetailById = @{}
    $bundleChildCountById = @{}
    $reusedChildCountById = @{}
    foreach ($res in $sourceIndex.psbase.Values) {
        if ($childToRoot.ContainsKey($res.ArmId)) { continue }
        $reason = ''
        $detail = ''
        $bundleList = if ($apiBundleIndex.Bundles.ContainsKey($res.ArmId)) { $apiBundleIndex.Bundles[$res.ArmId] }
                      elseif ($productBundleIndex.Bundles.ContainsKey($res.ArmId)) { $productBundleIndex.Bundles[$res.ArmId] }
                      else { $null }
        $bCount = 0
        $rCount = 0
        $badChildType = ''
        $childConflict = $false
        $childCollision = $false
        if ($null -ne $bundleList) {
            foreach ($ch in $bundleList) {
                if ($ch.Type -ceq 'ApiRelease') { continue }
                $bCount++
                if ($targetModeById[$ch.ArmId] -ceq 'EQUIVALENT') { $rCount++ }
                if ($ch.Type -ceq 'ApiRevision' -and $ch.Metadata.isCurrent -eq $true) { continue }
                if (-not $badChildType -and -not $writeByType.ContainsKey($ch.Type)) { $badChildType = $ch.Type }
                if ($targetModeById[$ch.ArmId] -ceq 'CONFLICT') { $childConflict = $true }
                if ($collisionById[$ch.ArmId]) { $childCollision = $true }
            }
        }
        $bundleChildCountById[$res.ArmId] = $bCount
        $reusedChildCountById[$res.ArmId] = $rCount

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
        } elseif ($res.Type -ceq 'Subscription' -and $res.Metadata.Contains('properties.scope') -and ([string]$res.Metadata['properties.scope'] -in '/apis',"$sourceSvc/apis")) {
            $reason = 'ALL_APIS_SUBSCRIPTION'
        } elseif ($badChildType) {
            $reason = 'UNSUPPORTED_CHILD'
            $detail = $badChildType
        } elseif ($targetModeById[$res.ArmId] -ceq 'CONFLICT' -or $childConflict) {
            $reason = 'TARGET_CONFLICT'
        } elseif ($collisionById[$res.ArmId] -or $childCollision) {
            $reason = 'TARGET_COLLISION'
        }
        $baseReasonById[$res.ArmId] = $reason
        $baseDetailById[$res.ArmId] = $detail
    }

    # Domain graph pre-indexing
    $bundleRoots = [Collections.Generic.List[string]]::new()
    $ownerOfNode = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($aid in $apiBundleIndex.Bundles.Keys) { $bundleRoots.Add($aid); $ownerOfNode[$aid] = $aid }
    foreach ($pidKey in $productBundleIndex.Bundles.Keys) { $bundleRoots.Add($pidKey); $ownerOfNode[$pidKey] = $pidKey }
    foreach ($cid in $childToRoot.Keys) { $ownerOfNode[$cid] = $childToRoot[$cid] }

    $productApis = @{}
    $productCustomGroups = @{}
    $badProductDep = @{}
    $groupUsers = @{}
    $ownerNamedValues = @{}
    $ownerTags = @{}
    $ownerHasDynamic = @{}
    $dynamicIds = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($rootId in $bundleRoots) {
        $bList = if ($apiBundleIndex.Bundles.ContainsKey($rootId)) { $apiBundleIndex.Bundles[$rootId] } else { $productBundleIndex.Bundles[$rootId] }
        foreach ($ch in $bList) {
            if ($ch.Type -in 'TagApiLink','TagOperationLink','TagProductLink' -and $ch.ParentId -and $sourceIndex.ContainsKey($ch.ParentId)) {
                Add-TuiUniqueLink -Map $ownerTags -Key $rootId -TargetId $ch.ParentId
            }
        }
    }

    foreach ($edge in $pair.Source.relationships) {
        $from = [string]$edge.From
        $to = [string]$edge.To
        $root = if ($from -and $ownerOfNode.ContainsKey($from)) { $ownerOfNode[$from] } else { $null }
        if ($edge.Resolution -ceq 'DYNAMIC' -and -not [string]::IsNullOrWhiteSpace($from)) {
            $dynamicIds[$from] = $true
            if ($root) {
                $dynamicIds[$root] = $true
                $ownerHasDynamic[$root] = $true
            }
        }
        if ($edge.Kind -ceq 'ProductApi' -and $from) {
            if ($edge.Resolution -cne 'RESOLVED' -or -not $to -or -not $sourceIndex.ContainsKey($to)) {
                $badProductDep[$from] = $true
            } else {
                Add-TuiUniqueLink -Map $productApis -Key $from -TargetId $to
            }
        } elseif ($edge.Kind -ceq 'ProductGroup' -and $from) {
            $isBadGroup = ($edge.Resolution -cne 'RESOLVED' -or -not $to -or -not $sourceIndex.ContainsKey($to))
            if (-not $isBadGroup) {
                $grp = $sourceIndex[$to]
                if ($grp.LocalId -cin 'administrators','developers','guests') {
                    $isBadGroup = ($targetStatusById[$to] -cne 'ID_OCCUPIED')
                } else {
                    Add-TuiUniqueLink -Map $productCustomGroups -Key $from -TargetId $to
                    $isBadGroup = ($baseReasonById[$to] -ne '')
                }
            }
            if ($isBadGroup) { $badProductDep[$from] = $true }
        } elseif ($edge.Kind -ceq 'GroupMember' -and $edge.Resolution -ceq 'RESOLVED' -and $from -and $to -and $sourceIndex.ContainsKey($to)) {
            Add-TuiUniqueLink -Map $groupUsers -Key $from -TargetId $to
        }
        if ($root -and $edge.Resolution -ceq 'RESOLVED' -and $to -and $sourceIndex.ContainsKey($to)) {
            if ($edge.Kind -ceq 'NamedValue') {
                Add-TuiUniqueLink -Map $ownerNamedValues -Key $root -TargetId $to
            } elseif ($sourceIndex[$to].Type -ceq 'Tag') {
                Add-TuiUniqueLink -Map $ownerTags -Key $root -TargetId $to
            }
        }
    }

    $subScope = @{}
    $subOwner = @{}
    $badSubDep = @{}
    foreach ($res in $sourceIndex.psbase.Values) {
        if ($res.Type -cne 'Subscription') { continue }
        $normScope = Resolve-TuiServiceScopedId -Reference ([string]$res.Metadata['properties.scope']) -ServiceId $sourceSvc
        if ($normScope -and $sourceIndex.ContainsKey($normScope) -and $sourceIndex[$normScope].Type -in 'Api','Product') {
            $subScope[$res.ArmId] = $normScope
        }
        if ($res.References.Contains('properties.ownerId') -and -not [string]::IsNullOrWhiteSpace([string]$res.References['properties.ownerId'])) {
            $normOwner = Resolve-TuiServiceScopedId -Reference ([string]$res.References['properties.ownerId']) -ServiceId $sourceSvc
            $ownerValid = ($null -ne $normOwner -and $sourceIndex.ContainsKey($normOwner))
            $isBuiltInOwner = ($ownerValid -and $sourceIndex[$normOwner].LocalId -ceq '1')
            if ($ownerValid -and -not $isBuiltInOwner) { $subOwner[$res.ArmId] = $normOwner }
            if (-not $ownerValid -or ($isBuiltInOwner -and $targetStatusById[$normOwner] -cne 'ID_OCCUPIED') -or (-not $isBuiltInOwner -and $baseReasonById[$normOwner] -ne '')) {
                $badSubDep[$res.ArmId] = $true
            }
        }
    }

    $items = [Collections.Generic.List[object]]::new()
    $keys = [Collections.Generic.List[string]]::new()
    $itemById = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $selectedMap = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
    $typeSet = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($res in $sourceIndex.psbase.Values) {
        if ($childToRoot.ContainsKey($res.ArmId)) { continue }
        $baseReason = $baseReasonById[$res.ArmId]
        $baseEligible = [string]::IsNullOrEmpty($baseReason)
        $displayName = Get-TuiQualifiedItemName $res $sourceIndex $entries[$res.Type]['SelectionLabelFields']
        $itemObj = [pscustomobject]@{
            ArmId               = $res.ArmId
            Type                = $res.Type
            LocalId             = $res.LocalId
            DisplayName         = $displayName
            BaseEligible        = $baseEligible
            BaseReason          = $baseReason
            BaseDetail          = $baseDetailById[$res.ArmId]
            Eligible            = $baseEligible
            Locked              = $false
            IneligibilityReason = $baseReason
            ReasonText          = ''
            TargetStatus        = $targetStatusById[$res.ArmId]
            TargetMode          = $targetModeById[$res.ArmId]
            HasDynamicPolicy    = ($dynamicIds.ContainsKey($res.ArmId) -and $dynamicIds[$res.ArmId])
            OptionalAccess      = ($res.Type -in $settings.Planning.OptionalAccessTypes)
            BundleChildren      = $bundleChildCountById[$res.ArmId]
            ReusedChildren      = $reusedChildCountById[$res.ArmId]
        }
        $items.Add($itemObj)
        $itemById[$res.ArmId] = $itemObj
        $keys.Add("$($res.Type)|$displayName|$($res.LocalId)|$($res.ArmId)")
        $selectedMap[$res.ArmId] = $false
        [void]$typeSet.Add($res.Type)
    }

    $itemArray = $items.ToArray()
    if ($itemArray.Length -gt 1) {
        $keyArray = $keys.ToArray()
        [Array]::Sort($keyArray, $itemArray, [StringComparer]::OrdinalIgnoreCase)
    }
    $availableTypes = @('ALL') + @($typeSet)
    $steps = @(
        [pscustomobject]@{ Key = 'Api';          Number = 1; Label = 'APIs';          ResourceType = 'Api' }
        [pscustomobject]@{ Key = 'Product';      Number = 2; Label = 'Products';      ResourceType = 'Product' }
        [pscustomobject]@{ Key = 'Subscription'; Number = 3; Label = 'Subscriptions'; ResourceType = 'Subscription' }
        [pscustomobject]@{ Key = 'Group';        Number = 4; Label = 'Groups';        ResourceType = 'Group' }
        [pscustomobject]@{ Key = 'User';         Number = 5; Label = 'Users';         ResourceType = 'User' }
        [pscustomobject]@{ Key = 'NamedValue';   Number = 6; Label = 'NamedValues';   ResourceType = 'NamedValue' }
        [pscustomobject]@{ Key = 'Review';       Number = 7; Label = 'Review';        ResourceType = 'REVIEW' }
    )

    $state = [pscustomobject]@{
        Directory                = $Directory
        PairSha256               = $pair.Digest
        SelectionSha256          = $existing.Sha256
        FoldedChildCount         = $folded
        ExcludedIds              = [string[]]$existing.exclude
        SourceServiceId          = $sourceSvc
        TargetServiceId          = $targetSvc
        InventoryStatus          = $pair.Source.status
        Items                    = $itemArray
        SelectedMap              = $selectedMap
        SelectedApis             = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
        UserOptedOut             = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
        UserOptedIn              = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
        LegacyIneligibleSelected = [Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
        AvailableTypes           = $availableTypes
        Steps                    = $steps
        CurrentStepIndex         = 0
        CustomTypeFilter         = $false
        FilterText               = ''
        TypeFilter               = 'Api'
        EligibleOnly             = $false
        CursorIndex              = 0
        ScrollOffset             = 0
        Graph                    = @{
            ItemById            = $itemById
            BundleRoots         = $bundleRoots.ToArray()
            ProductApis         = $productApis
            ProductCustomGroups = $productCustomGroups
            BadProductDep       = $badProductDep
            SubScope            = $subScope
            SubOwner            = $subOwner
            BadSubDep           = $badSubDep
            GroupUsers          = $groupUsers
            OwnerNamedValues    = $ownerNamedValues
            OwnerTags           = $ownerTags
            OwnerHasDynamic     = $ownerHasDynamic
        }
    }

    if ($existing.include.Count -gt 0) {
        foreach ($id in $existing.include) {
            if ($childToRoot.ContainsKey($id)) { continue }
            $it = $itemById[$id]
            if ($it.Type -ceq 'Api' -and $it.BaseEligible) {
                $state.SelectedApis[$id] = $true
            } elseif ($it.Type -ceq 'NamedValue' -and $it.BaseEligible) {
                $state.UserOptedIn[$id] = $true
            }
        }
        Update-ApimTuiWizardState -State $state
        foreach ($it in $state.Items) {
            if ($state.SelectedMap[$it.ArmId] -and -not $it.Locked -and -not $existingSet.Contains($it.ArmId)) {
                $state.UserOptedOut[$it.ArmId] = $true
            }
        }
        Update-ApimTuiWizardState -State $state
        foreach ($id in $existing.include) {
            if ($childToRoot.ContainsKey($id)) { continue }
            if (-not $state.SelectedMap[$id]) {
                $state.LegacyIneligibleSelected[$id] = $true
            }
        }
    }
    Update-ApimTuiWizardState -State $state
    return $state
}

function Set-ApimTuiStep {
    <#
    .SYNOPSIS
        Moves the TUI wizard to one of the 7 ordered selection steps.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][int] $StepIndex
    )
    $clamped = [Math]::Max(0, [Math]::Min($State.Steps.Count - 1, $StepIndex))
    $State.CurrentStepIndex = $clamped
    $State.CustomTypeFilter = $false
    $State.TypeFilter = $State.Steps[$clamped].ResourceType
    $State.FilterText = ''
    $State.CursorIndex = 0
    $State.ScrollOffset = 0
    return $State
}

function Get-ApimTuiVisibleItem {
    <#
    .SYNOPSIS
        Returns the items currently matching the active wizard step or type, eligibility, and text filters.
    #>
    [OutputType([object[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $State)
    $list = [Collections.Generic.List[object]]::new()
    $isReview = $State.TypeFilter -ieq 'REVIEW'
    $hasType = -not $isReview -and -not [string]::IsNullOrWhiteSpace($State.TypeFilter) -and $State.TypeFilter -ine 'ALL'
    $hasText = -not [string]::IsNullOrWhiteSpace($State.FilterText)
    foreach ($item in $State.Items) {
        if ($isReview) {
            if (-not $State.SelectedMap[$item.ArmId]) { continue }
        } else {
            if ($hasType -and $item.Type -ine $State.TypeFilter) { continue }
            if ($State.EligibleOnly -and -not $item.Eligible) { continue }
        }
        if ($hasText) {
            $match = $item.Type.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.LocalId.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.DisplayName.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.ArmId.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase) -or
                     $item.ReasonText.Contains($State.FilterText, [StringComparison]::OrdinalIgnoreCase)
            if (-not $match) { continue }
        }
        $list.Add($item)
    }
    return ,$list.ToArray()
}

function Set-ApimTuiFilter {
    <#
    .SYNOPSIS
        Updates filter fields on the TUI selection state and syncs wizard step when matching.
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
        $resolved = if ([string]::IsNullOrWhiteSpace($TypeFilter)) { 'ALL' } else { $TypeFilter }
        $State.TypeFilter = $resolved
        $matchedStep = -1
        for ($i = 0; $i -lt $State.Steps.Count; $i++) {
            if ($State.Steps[$i].ResourceType -ieq $resolved) { $matchedStep = $i; break }
        }
        if ($matchedStep -ge 0) {
            $State.CurrentStepIndex = $matchedStep
            $State.CustomTypeFilter = $false
        } else {
            $State.CustomTypeFilter = $true
        }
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
        Toggles the selection state of an unlocked eligible resource and cascades dependent wizard state.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] $State,
        [Parameter(Mandatory)][string] $ArmId
    )
    if (-not $State.SelectedMap.ContainsKey($ArmId)) { throw 'Unknown resource.' }
    $item = $State.Graph.ItemById[$ArmId]
    if ($item.Locked) { throw 'Resource is required by current selection.' }
    $current = $State.SelectedMap[$ArmId]
    if ($current -and -not $item.Eligible) {
        $State.LegacyIneligibleSelected[$ArmId] = $false
        Update-ApimTuiWizardState -State $State
        return $false
    }
    if (-not $item.Eligible) { throw 'Resource is not eligible.' }
    $next = -not $current
    if ($item.Type -ceq 'Api') {
        $State.SelectedApis[$ArmId] = $next
    } elseif ($item.Type -ceq 'NamedValue') {
        $State.UserOptedIn[$ArmId] = $next
    } else {
        $State.UserOptedOut[$ArmId] = (-not $next)
    }
    Update-ApimTuiWizardState -State $State
    Sync-TuiIneligibleOptOut -State $State
    return $State.SelectedMap[$ArmId]
}

function Select-ApimTuiEligible {
    <#
    .SYNOPSIS
        Marks eligible optional items in the current scope and returns the count newly selected in that scope.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] $State,
        [switch] $VisibleOnly,
        [switch] $IncludeOptionalAccess
    )
    $pool = if ($VisibleOnly) { Get-ApimTuiVisibleItem -State $State } else { $State.Items }
    $before = @{}
    foreach ($it in $pool) { $before[$it.ArmId] = $State.SelectedMap[$it.ArmId] }

    if ($VisibleOnly) {
        $skipOpt = -not $IncludeOptionalAccess -and $State.TypeFilter -ieq 'ALL'
        foreach ($it in $pool) {
            if ($it.Locked -or -not $it.Eligible) { continue }
            if ($skipOpt -and $it.OptionalAccess) { continue }
            if ($it.Type -ceq 'Api') { $State.SelectedApis[$it.ArmId] = $true }
            elseif ($it.Type -ceq 'NamedValue') { $State.UserOptedIn[$it.ArmId] = $true }
            else { $State.UserOptedOut[$it.ArmId] = $false }
        }
        Update-ApimTuiWizardState -State $State
    } else {
        foreach ($it in $State.Items) {
            if ($it.Type -ceq 'Api' -and $it.Eligible) { $State.SelectedApis[$it.ArmId] = $true }
        }
        Update-ApimTuiWizardState -State $State
        foreach ($it in $State.Items) {
            if ($it.Locked -or -not $it.Eligible -or $it.Type -ceq 'Api') { continue }
            if (-not $IncludeOptionalAccess -and $it.OptionalAccess) {
                $State.UserOptedOut[$it.ArmId] = $true
            } elseif ($it.Type -ceq 'NamedValue') {
                $State.UserOptedIn[$it.ArmId] = $true
            } else {
                $State.UserOptedOut[$it.ArmId] = $false
            }
        }
        Update-ApimTuiWizardState -State $State
    }

    $added = 0
    foreach ($it in $pool) {
        if (-not $before[$it.ArmId] -and $State.SelectedMap[$it.ArmId]) { $added++ }
    }
    return $added
}

function Clear-ApimTuiSelection {
    <#
    .SYNOPSIS
        Clears unlocked selected items in the current scope while keeping fixed dependencies locked.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] $State,
        [switch] $VisibleOnly
    )
    $pool = if ($VisibleOnly) { Get-ApimTuiVisibleItem -State $State } else { $State.Items }
    $before = @{}
    foreach ($it in $pool) { $before[$it.ArmId] = $State.SelectedMap[$it.ArmId] }

    if ($VisibleOnly) {
        foreach ($it in $pool) {
            if ($it.Locked -or -not $State.SelectedMap[$it.ArmId]) { continue }
            if (-not $it.Eligible) { $State.LegacyIneligibleSelected[$it.ArmId] = $false; continue }
            if ($it.Type -ceq 'Api') { $State.SelectedApis[$it.ArmId] = $false }
            elseif ($it.Type -ceq 'NamedValue') { $State.UserOptedIn[$it.ArmId] = $false }
            else { $State.UserOptedOut[$it.ArmId] = $true }
        }
    } else {
        foreach ($it in $State.Items) {
            $State.SelectedApis[$it.ArmId] = $false
            $State.UserOptedIn[$it.ArmId] = $false
            $State.UserOptedOut[$it.ArmId] = $false
            $State.LegacyIneligibleSelected[$it.ArmId] = $false
        }
    }
    Update-ApimTuiWizardState -State $State
    Sync-TuiIneligibleOptOut -State $State

    $cleared = 0
    foreach ($it in $pool) {
        if ($before[$it.ArmId] -and -not $State.SelectedMap[$it.ArmId]) { $cleared++ }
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
            OptionalAccess    = 0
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
        OptionalAccess    = $summary.OptionalAccess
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

Export-ModuleMember -Function New-ApimTuiSelectionState,Get-ApimTuiVisibleItem,Set-ApimTuiFilter,Set-ApimTuiStep,Switch-ApimTuiSelection,Select-ApimTuiEligible,Clear-ApimTuiSelection,Get-ApimTuiPreview,Save-ApimTuiSelection
