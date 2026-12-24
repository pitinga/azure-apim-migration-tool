#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity','Private-Storage','Inventory-Output','Plan-Migration-APIm','Arm-Client') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-PlanClock {
    return [datetime]::UtcNow
}

function Assert-InventoryFreshness {
    param([string] $CapturedAtUtc,[datetime] $Now,$Settings)
    $captured = [datetime]::ParseExact($CapturedAtUtc,'O',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind)
    if ($captured.Kind -ne [DateTimeKind]::Utc -or $captured -gt $Now -or
        $captured.AddMinutes($Settings.Planning.InventoryMaxAgeMinutes) -le $Now) {
        throw 'Stale inventory.'
    }
}

function Get-SafePlanFailureDetail {
    param([string] $Message,[string] $Code,$Settings)
    # Only a recognized, exact internal message maps to a fixed operator hint.
    if ($Message -ceq 'Stale inventory.') {
        return "Inventory expired (older than $($Settings.Planning.InventoryMaxAgeMinutes) min - run -Mode Inventory again)."
    }
    return $Code
}

function ConvertTo-CanonicalReviewJson {
    param([Text.Json.JsonElement] $Element)
    # Review arrays are observation sets, not a proposed execution order.
    switch ($Element.ValueKind) {
        Object {
            [string[]]$names = @(foreach ($property in $Element.EnumerateObject()) { $property.Name })
            [Array]::Sort($names,[StringComparer]::Ordinal)
            $members = @(foreach ($name in $names) {
                [Text.Json.JsonSerializer]::Serialize[string]($name) + ':' +
                    (ConvertTo-CanonicalReviewJson $Element.GetProperty($name))
            })
            return '{' + ($members -join ',') + '}'
        }
        Array {
            [string[]]$members = @(foreach ($child in $Element.EnumerateArray()) { ConvertTo-CanonicalReviewJson $child })
            [Array]::Sort($members,[StringComparer]::Ordinal)
            return '[' + ($members -join ',') + ']'
        }
        default { return $Element.GetRawText() }
    }
}

function Get-PlanSnapshot {
    param([string] $Directory,$Settings,$ReviewData = $null)
    $review = $ReviewData
    if ($null -eq $review) {
        $null = Get-ApimSelectionReview -Directory $Directory -Data ([ref]$review)
    }
    Assert-InventoryFreshness -CapturedAtUtc $review.CapturedAtUtc -Now (Get-PlanClock) -Settings $Settings
    $envelope = [ordered]@{
        SchemaVersion=$Settings.Schemas.Plan; ApprovalScope=$Settings.Planning.ApprovalScope
        InventoryMaxAgeMinutes=$Settings.Planning.InventoryMaxAgeMinutes
        Review=$review
    }
    $json = ConvertTo-Json -InputObject $envelope -Depth 32 -Compress -WarningAction Stop -ErrorAction Stop
    $doc = [Text.Json.JsonDocument]::Parse($json)
    try {
        $canonical = ConvertTo-CanonicalReviewJson $doc.RootElement
    } finally { $doc.Dispose() }
    $value = ConvertFrom-Json -InputObject $canonical -AsHashtable -DateKind String -NoEnumerate -ErrorAction Stop
    $text = (ConvertTo-Json -InputObject $value -Depth 32 -WarningAction Stop -ErrorAction Stop).Replace("`r`n","`n") + "`n"
    $bytes = [Text.UTF8Encoding]::new($false,$true).GetBytes($text)
    if ($bytes.Length -gt $Settings.Planning.PlanLimitBytes) { throw 'Oversized plan.' }
    return @{Text=$text;Digest=Get-ApimByteDigest $bytes;CapturedAtUtc=$review.CapturedAtUtc}
}

function Assert-UnoccupiedPlanPath {
    param([string] $Path)
    if ([IO.Path]::Exists($Path) -or [IO.FileInfo]::new($Path).LinkTarget) { throw 'Occupied plan path.' }
}

function Read-ApprovalEnvelope {
    param([string] $Directory, [string] $FileName, [int] $ExpectedSchema, [string] $ExpectedDecision, [int] $LimitBytes)
    $path = [IO.Path]::Combine($Directory,$FileName)
    $bytes = Read-ApimPrivateSnapshot -Path $path -Limit $LimitBytes
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $doc = [Text.Json.JsonDocument]::Parse($text,$options)
    try {
        $root = $doc.RootElement
        if ($root.GetPropertyCount() -ne 3 -or
            $root.GetProperty('schemaVersion').GetInt32() -ne $ExpectedSchema -or
            $root.GetProperty('decision').GetString() -cne $ExpectedDecision) { throw 'Invalid approval.' }
        $digest = $root.GetProperty('planSha256').GetString()
        if ($digest -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Invalid approval digest.' }
        return $digest
    } finally { $doc.Dispose() }
}

function Read-ReviewApproval {
    param([string] $Directory,$Settings)
    return Read-ApprovalEnvelope -Directory $Directory -FileName $Settings.Files.Approval -ExpectedSchema $Settings.Schemas.Approval -ExpectedDecision $Settings.Planning.ApprovalDecision -LimitBytes $Settings.Planning.ApprovalLimitBytes
}

function Resolve-ContractIdentifier {
    param([string] $Template, [string] $RelativePath)
    $tplParts = $Template.TrimStart('/').Split('/')
    $relParts = $RelativePath.TrimStart('/').Split('/')
    if ($tplParts.Length -ne $relParts.Length) { throw 'Path mismatch.' }
    $ids = @{}
    for ($i = 0; $i -lt $tplParts.Length; $i++) {
        $t = $tplParts[$i]
        $r = $relParts[$i]
        if ($t -cmatch '\A\{(\w+)\}\z') {
            $ids[$Matches[1]] = $r
        } elseif (-not [string]::Equals($t, $r, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Path literal mismatch.'
        }
    }
    return $ids
}

function Export-ApimReviewPlan {
    <#
    .SYNOPSIS
        Publishes a non-executable review plan in the private inventory directory without overwriting.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [scriptblock] $OnProgress = $null
    )
    $settings = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.Plan)
        $pending = $path + $settings.Files.PendingSuffix
        $approval = [IO.Path]::Combine($Directory,$settings.Files.Approval)
        foreach ($candidate in $path,$pending,$approval,($approval + $settings.Files.PendingSuffix)) {
            Assert-UnoccupiedPlanPath $candidate
        }
        $snapshot = Get-PlanSnapshot -Directory $Directory -Settings $settings
        $published = $false
        if ($PSCmdlet.ShouldProcess('private review plan','Publish new blocked plan')) {
            Assert-InventoryFreshness -CapturedAtUtc $snapshot.CapturedAtUtc -Now (Get-PlanClock) -Settings $settings
            $writer = Open-ApimPrivateWriter $pending
            try {
                $writer.Write($snapshot.Text)
                $writer.Flush()
                $writer.BaseStream.Flush($true)
            } finally { $writer.Dispose() }
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $pending -Digest $snapshot.Digest
            [IO.File]::Move($pending,$path,$false)
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $path -Digest $snapshot.Digest
            Assert-UnoccupiedPlanPath $pending
            $published = $true
        }
        return [pscustomobject]@{Status=$settings.Planning.Blocked;Executable=$false;PlanCreated=$published;ReviewApproved=$false}
    } catch {
        if ($null -ne $OnProgress) {
            $reason = Get-SafePlanFailureDetail -Message $_.Exception.Message -Code $settings.Planning.PlanFailed -Settings $settings
            $OnProgress.Invoke('ERROR', "[Plan] Failed: $reason")
        }
        throw $settings.Planning.PlanFailed
    }
}

function Test-ApimReviewApproval {
    <#
    .SYNOPSIS
        Verifies an explicit local review-only decision against current private inputs.
    .DESCRIPTION
        No execution token, Azure approval, signer identity or live freshness proof is produced.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Directory)
    $settings = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.Plan)
        foreach ($name in $settings.Files.Plan,$settings.Files.Approval) {
            Assert-UnoccupiedPlanPath ([IO.Path]::Combine($Directory,$name + $settings.Files.PendingSuffix))
        }
        $approval = Read-ReviewApproval -Directory $Directory -Settings $settings
        $plan = Read-ApimPrivateSnapshot -Path $path -Limit $settings.Planning.PlanLimitBytes
        $digest = Get-ApimByteDigest $plan
        if ($digest -cne $approval) { throw 'Approval mismatch.' }
        $expected = Get-PlanSnapshot -Directory $Directory -Settings $settings
        if ($digest -cne $expected.Digest) { throw 'Plan mismatch.' }
        Assert-InventoryFreshness -CapturedAtUtc $expected.CapturedAtUtc -Now (Get-PlanClock) -Settings $settings
        return [pscustomobject]@{Status=$settings.Planning.Blocked;Executable=$false;ReviewApproved=$true}
    } catch { throw $settings.Planning.ApprovalFailed }
}

function Resolve-ApimExecutionIdentifier {
    <#
    .SYNOPSIS
        Resolves canonical REST path identifiers for an M3 resource item.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param($WriteContract, $Item, $SourceIndex, [string] $SourceServiceId)
    if ($WriteContract.EmptyBodyRequired -and $WriteContract.ResourceType -cne 'GroupMember') {
        $src = $SourceIndex[$Item.SourceId]
        $parentSeg = ($src.ParentId.Split('/'))[-1]
        switch ($WriteContract.ResourceType) {
            'ProductGroupLink' {
                return @{ productId = $parentSeg; groupId = ($src.References['properties.groupId'].Split('/'))[-1] }
            }
            'ProductApiLink' {
                return @{ productId = $parentSeg; apiId = ($src.References['properties.apiId'].Split('/'))[-1] }
            }
            'TagApiLink' {
                return @{ tagId = $parentSeg; apiId = ($src.References['properties.apiId'].Split('/'))[-1] }
            }
            'TagProductLink' {
                return @{ tagId = $parentSeg; productId = ($src.References['properties.productId'].Split('/'))[-1] }
            }
            'TagOperationLink' {
                $parts = ([string]$src.References['properties.operationId']).Split('/')
                return @{ tagId = $parentSeg; apiId = $parts[-3]; operationId = $parts[-1] }
            }
        }
    }
    $rel = $Item.SourceId.Substring($SourceServiceId.Length)
    return Resolve-ContractIdentifier -Template $WriteContract.Path -RelativePath $rel
}

function Get-ApimDerivedGroupMember {
    <#
    .SYNOPSIS
        Derives canonical GroupMember execution items for selected groups and users.
    #>
    param($Pair, $Review)
    $selectedGroups = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $selectedUsers = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Review.Items) {
        if ($item.Type -ceq 'Group') { [void]$selectedGroups.Add($item.SourceId) }
        elseif ($item.Type -ceq 'User') { [void]$selectedUsers.Add($item.SourceId) }
    }
    $targetGm = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($edge in @($Pair.Target.relationships)) {
        if ($edge.Kind -ceq 'GroupMember') { [void]$targetGm.Add("$($edge.From)|$($edge.To)") }
    }
    $derived = [Collections.Generic.List[object]]::new()
    foreach ($edge in @($Pair.Source.relationships)) {
        if ($edge.Kind -cne 'GroupMember' -or $edge.Resolution -cne 'RESOLVED') { continue }
        if (-not $selectedGroups.Contains($edge.From) -or -not $selectedUsers.Contains($edge.To)) { continue }
        $groupId = ($edge.From.Split('/'))[-1]
        $userId = ($edge.To.Split('/'))[-1]
        $tgtGroup = "$($Review.TargetServiceId)/groups/$groupId"
        $tgtUser = "$($Review.TargetServiceId)/users/$userId"
        $evidence = if (-not $Pair.Target.collections['GroupMember'].Completeness) { 'UNKNOWN' }
                    elseif ($targetGm.Contains("$tgtGroup|$tgtUser")) { 'ID_OCCUPIED' }
                    else { 'NOT_OBSERVED' }
        $derived.Add([pscustomobject]@{
            SourceId = "$($Review.SourceServiceId)/groups/$groupId/users/$userId"
            TargetId = "$($Review.TargetServiceId)/groups/$groupId/users/$userId"
            Type = 'GroupMember'
            TargetEvidence = $evidence
        })
    }
    return $derived.ToArray()
}

function Format-WriteRelativePath {
    param([string] $Template, [hashtable] $Identifiers)
    $path = $Template
    foreach ($entry in $Identifiers.psbase.GetEnumerator()) {
        $path = $path.Replace("{$($entry.Key)}", [uri]::EscapeDataString([string]$entry.Value))
    }
    return $path
}

function Test-ApimExecutionApproval {
    <#
    .SYNOPSIS
        Verifies an explicit execution-only local approval without granting write authority until preflight passes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [ref] $Context,
        [scriptblock] $OnProgress = $null
    )
    if ($null -ne $Context) { $Context.Value = $null }
    $settings = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.Plan)
        foreach ($name in $settings.Files.Plan,$settings.Files.ExecutionApproval) {
            Assert-UnoccupiedPlanPath ([IO.Path]::Combine($Directory,$name + $settings.Files.PendingSuffix))
        }
        $approval = Read-ApprovalEnvelope -Directory $Directory -FileName $settings.Files.ExecutionApproval -ExpectedSchema $settings.Schemas.ExecutionApproval -ExpectedDecision $settings.Execution.ApprovalDecision -LimitBytes $settings.Execution.ApprovalLimitBytes
        $plan = Read-ApimPrivateSnapshot -Path $path -Limit $settings.Planning.PlanLimitBytes
        $digest = Get-ApimByteDigest $plan
        if ($digest -cne $approval) { throw 'Approval mismatch.' }
        $review = $null
        $null = Get-ApimSelectionReview -Directory $Directory -Data ([ref]$review)
        $expected = Get-PlanSnapshot -Directory $Directory -Settings $settings -ReviewData $review
        if ($digest -cne $expected.Digest) { throw 'Plan mismatch.' }
        if ($review.Issues.Count -gt 0 -or $review.HasCycle) { throw "Blocked review ($($review.Issues.Count) issue(s), cycle=$($review.HasCycle) - edit selection.json to exclude blocked/dynamic items)." }
        $pair = $null
        $null = Test-ApimInventoryPair -Directory $Directory -Data ([ref]$pair)
        $catalog = Get-ApimResourceCatalog
        $entries = @{}
        foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType] = $entry }
        $sourceIndex = Get-ApimPlanningResourceIndex $pair.Source $entries
        $writeByType = @{}
        foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
        $compat = $settings.Planning.Compatibility
        $cap = $settings.CapabilityIssues
        $hardBlockers = @(
            $cap.Incomplete,$cap.Conflict,$cap.TargetUnsupported,
            $cap.LimitReached,$cap.LimitExceeded,$compat.UnknownTarget,$compat.Collision,
            $compat.MissingKey,$compat.DependencyGap,$compat.LoggerMapping,$compat.ReleaseActivation
        )
        $globalBlockers = @($compat.Cycle,$cap.WorkspaceCoverage)
        foreach ($gb in @($review.Compatibility.GlobalBlockers)) {
            if ($gb -in $globalBlockers) { throw 'Global blocker.' }
        }
        foreach ($child in @($review.Scope.Source.Children)) {
            if ($child.OutsideClosure.Count -eq 0) { continue }
            if ($child.Type -ceq 'ApiRelease') { continue }
            if ($child.Type -ceq 'ApiRevision') {
                foreach ($revId in @($child.OutsideClosure)) {
                    if (-not $sourceIndex.ContainsKey($revId) -or ($sourceIndex[$revId].Metadata['isCurrent'] -ne $true)) {
                        throw 'Child scope gap (unselected child resources outside M3 scope - edit selection.json).'
                    }
                }
                continue
            }
            throw 'Child scope gap (unselected child resources outside M3 scope - edit selection.json).'
        }
        foreach ($assoc in @($review.Scope.Source.Associations)) {
            if ($assoc.Evidence -cin 'INCONSISTENT','UNRESOLVED','MISSING_EDGE') { throw 'Association gap.' }
        }
        foreach ($ci in $review.Compatibility.Items) {
            if ($ci.Projection -cin $compat.Different,$compat.TypeMismatch) { throw 'Projection conflict.' }
            foreach ($reason in $ci.Reasons) {
                if ($reason -in $hardBlockers) { throw 'Compatibility blocker.' }
            }
        }
        $execItems = @($review.Items) + @(Get-ApimDerivedGroupMember -Pair $pair -Review $review)
        foreach ($item in $execItems) {
            if (-not $writeByType.ContainsKey($item.Type)) { throw 'Unsupported execution type.' }
            if ($item.Type -ceq 'Api') {
                $srcApiSnap = $sourceIndex[$item.SourceId]
                $apiTypeVal = [string]$srcApiSnap.Metadata['properties.type']
                if ($apiTypeVal -and $apiTypeVal -ine 'http') { throw 'Unsupported API type.' }
            }
            $wc = $writeByType[$item.Type]
            $ids = Resolve-ApimExecutionIdentifier -WriteContract $wc -Item $item -SourceIndex $sourceIndex -SourceServiceId $review.SourceServiceId
            if ($item.TargetEvidence -cne 'ID_OCCUPIED') {
                foreach ($idVal in $ids.psbase.Values) {
                    if ($wc.BlockedIdentifiers -contains $idVal) { throw 'Blocked identifier.' }
                }
            }
        }
        if ($null -ne $Context) {
            $Context.Value = @{
                Decision = $settings.Execution.ApprovalDecision
                PlanSha256 = $digest
                SourceServiceId = $review.SourceServiceId
                TargetServiceId = $review.TargetServiceId
                Review = $review
                Pair = $pair
                ExecutionItems = $execItems
                SourceIndex = $sourceIndex
                PreflightPassed = $false
            }
        }
        return [pscustomobject]@{ Status = 'APPROVED_PREFLIGHT_REQUIRED'; Executable = $false; ExecutionApproved = $true }
    } catch {
        if ($null -ne $OnProgress) {
            $reason = Get-SafePlanFailureDetail -Message $_.Exception.Message -Code $settings.Planning.ApprovalFailed -Settings $settings
            $OnProgress.Invoke('ERROR', "[Approval] Rejected: $reason")
        }
        throw $settings.Planning.ApprovalFailed
    }
}

function Invoke-ApimLiveResourceCheck {
    <#
    .SYNOPSIS
        Executes a live GET-only Detail or Discovery check and matches link endpoints safely.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string] $SourceId, [string] $TargetId, [string] $Role, $Entry, [string] $ExpectedArmId, [hashtable] $WriteIds, [hashtable] $TokenCache = $null, [object] $Overrides)
    $data = $null
    if ($null -ne $Entry.Detail) {
        $detailIds = @{}
        foreach ($m in [regex]::Matches($Entry.Detail.Path, '\{(\w+)\}')) {
            $k = $m.Groups[1].Value
            $detailIds[$k] = $WriteIds[$k]
        }
        $read = Invoke-ApimInventoryRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role $Role -ResourceType $Entry.ResourceType -Operation 'Detail' -Identifiers $detailIds -Data ([ref]$data) -TokenCache $TokenCache -Overrides $Overrides
        $rec = if ($read.Status -ceq 'COMPLETE' -and @($data).Count -gt 0) { @($data)[-1] } else { $null }
        return @{ Read = $read; Exists = ($null -ne $rec); Record = $rec }
    }
    $discIds = @{}
    foreach ($m in [regex]::Matches($Entry.Discovery.Path, '\{(\w+)\}')) {
        $k = $m.Groups[1].Value
        $discIds[$k] = $WriteIds[$k]
    }
    $read = Invoke-ApimInventoryRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role $Role -ResourceType $Entry.ResourceType -Operation 'Discovery' -Identifiers $discIds -Data ([ref]$data) -TokenCache $TokenCache -Overrides $Overrides
    $matched = $null
    if ($read.Status -ceq 'COMPLETE') {
        $linkSpec = switch ($Entry.ResourceType) {
            'GroupMember'      { @{ Leaf = [string]$WriteIds['userId']; Prop = $null } }
            'ProductGroupLink' { @{ Leaf = [string]$WriteIds['groupId']; Prop = 'groupId' } }
            'ProductApiLink'   { @{ Leaf = [string]$WriteIds['apiId']; Prop = 'apiId' } }
            'TagApiLink'       { @{ Leaf = [string]$WriteIds['apiId']; Prop = 'apiId' } }
            'TagProductLink'   { @{ Leaf = [string]$WriteIds['productId']; Prop = 'productId' } }
            'TagOperationLink' { @{ Leaf = [string]$WriteIds['operationId']; Prop = 'operationId'; ApiId = [string]$WriteIds['apiId'] } }
            default            { $null }
        }
        foreach ($candidate in @($data)) {
            $isMatch = [string]::Equals([string]$candidate['id'], $ExpectedArmId, [StringComparison]::OrdinalIgnoreCase)
            if (-not $isMatch -and $null -ne $linkSpec) {
                $candId = if ($candidate.ContainsKey('id')) { [string]$candidate['id'] } else { '' }
                $propVal = if ($linkSpec.Prop -and $candidate.ContainsKey('properties') -and $candidate['properties'].ContainsKey($linkSpec.Prop)) { [string]$candidate['properties'][$linkSpec.Prop] } else { '' }
                if ($linkSpec.ContainsKey('ApiId') -and $propVal) {
                    $isMatch = $propVal.EndsWith("/apis/$($linkSpec.ApiId)/operations/$($linkSpec.Leaf)", [StringComparison]::OrdinalIgnoreCase)
                } else {
                    $targetLeaf = if ($propVal) { $propVal.Split('/')[-1] } elseif ($candId) { $candId.Split('/')[-1] } else { '' }
                    $isMatch = [string]::Equals($targetLeaf, $linkSpec.Leaf, [StringComparison]::OrdinalIgnoreCase)
                }
            }
            if ($isMatch) {
                $matched = $candidate
                break
            }
        }
    }
    return @{ Read = $read; Exists = ($null -ne $matched); Record = $matched }
}

function ConvertTo-CanonicalEquivalenceValue {
    param([object] $Value, [string] $PropertyName, [string] $ResourceType, [string] $SourceServiceId, [string] $TargetServiceId)
    $isServiceRelativeRef = ($ResourceType -ceq 'Subscription' -and ($PropertyName -cin 'scope','ownerId'))
    if ($isServiceRelativeRef -and $Value -is [string]) {
        foreach ($prefix in $SourceServiceId,$TargetServiceId) {
            if ($Value.StartsWith("$prefix/", [StringComparison]::OrdinalIgnoreCase)) {
                $Value = $Value.Substring($prefix.Length)
                break
            }
        }
    }
    $raw = ConvertTo-Json -InputObject $Value -Compress -Depth 32 -WarningAction Stop -ErrorAction Stop
    $doc = [Text.Json.JsonDocument]::Parse($raw)
    try {
        return ConvertTo-CanonicalReviewJson $doc.RootElement
    } finally { $doc.Dispose() }
}

function Test-ApimRecordEquivalence {
    <#
    .SYNOPSIS
        Compares canonical non-secret properties of two live APIM records.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [hashtable] $SourceRecord,
        [hashtable] $TargetRecord,
        $Contract,
        [string] $SourceServiceId,
        [string] $TargetServiceId,
        [switch] $IncludeApiType
    )
    if ($Contract.EmptyBodyRequired) { return $true }
    $srcProps = $SourceRecord['properties']
    $tgtProps = $TargetRecord['properties']
    $isSecretNv = ($Contract.ResourceType -ceq 'NamedValue') -and $srcProps.ContainsKey('secret') -and ($srcProps['secret'] -eq $true)
    $keys = @($Contract.AllowedProperties)
    if ($IncludeApiType -and $Contract.ResourceType -ceq 'Api' -and ($keys -cnotcontains 'type')) { $keys += 'type' }
    foreach ($key in $keys) {
        if ($isSecretNv -and $key -ceq 'value') { continue }
        if ($key -cin 'primaryKey','secondaryKey') { continue }
        $srcHas = $srcProps.ContainsKey($key) -and $null -ne $srcProps[$key]
        $tgtHas = $tgtProps.ContainsKey($key) -and $null -ne $tgtProps[$key]
        if ($Contract.ResourceType -ceq 'Subscription' -and $key -ceq 'displayName' -and (-not $srcHas -or [string]::IsNullOrWhiteSpace([string]$srcProps[$key]))) { continue }
        if (-not $srcHas -and -not $tgtHas) { continue }
        if ($srcHas -ne $tgtHas) { return $false }
        $sNorm = ConvertTo-CanonicalEquivalenceValue -Value $srcProps[$key] -PropertyName $key -ResourceType $Contract.ResourceType -SourceServiceId $SourceServiceId -TargetServiceId $TargetServiceId
        $tNorm = ConvertTo-CanonicalEquivalenceValue -Value $tgtProps[$key] -PropertyName $key -ResourceType $Contract.ResourceType -SourceServiceId $SourceServiceId -TargetServiceId $TargetServiceId
        if ($sNorm -cne $tNorm) {
            if ($Contract.ResourceType -ceq 'User' -and $key -ceq 'identities') {
                $srcHasBasic = @($srcProps[$key] | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_['provider'] -ceq 'Basic' }).Count -gt 0
                if (-not $srcHasBasic) {
                    $tgtNonBasic = @($tgtProps[$key] | Where-Object { -not ($_ -is [System.Collections.IDictionary] -and [string]$_['provider'] -ceq 'Basic') })
                    if ($tgtNonBasic.Count -gt 0) {
                        $tNonBasicNorm = ConvertTo-CanonicalEquivalenceValue -Value $tgtNonBasic -PropertyName $key -ResourceType $Contract.ResourceType -SourceServiceId $SourceServiceId -TargetServiceId $TargetServiceId
                        if ($sNorm -ceq $tNonBasicNorm) { continue }
                    }
                }
            }
            return $false
        }
    }
    return $true
}

function Get-NestedRecordValue {
    param([hashtable] $Record, [string] $Path, [ref] $Found)
    $Found.Value = $false
    $current = $Record
    foreach ($segment in $Path.Split('.')) {
        if ($current -isnot [hashtable] -or -not $current.ContainsKey($segment)) { return $null }
        $current = $current[$segment]
    }
    $Found.Value = $true
    return $current
}

function Test-SourceMetadataDrift {
    param($LiveRecord, $SnapshotItem, $Entry)
    if ($null -eq $LiveRecord -or -not $LiveRecord.ContainsKey('properties')) { return $false }
    foreach ($field in @($Entry.MetadataFields)) {
        if ($SnapshotItem.FieldAvailability[$field] -cne 'PRESENT') { continue }
        $found = $false
        $liveVal = Get-NestedRecordValue -Record $LiveRecord -Path $field -Found ([ref]$found)
        if (-not $found) { return $true }
        $expected = ConvertTo-CanonicalEquivalenceValue -Value $SnapshotItem.Metadata[$field] -PropertyName '' -ResourceType '' -SourceServiceId '' -TargetServiceId ''
        $actual = ConvertTo-CanonicalEquivalenceValue -Value $liveVal -PropertyName '' -ResourceType '' -SourceServiceId '' -TargetServiceId ''
        if ($actual -cne $expected) { return $true }
    }
    return $false
}

function Invoke-ApimExecutionPreflight {
    <#
    .SYNOPSIS
        Runs live read-only (GET-only) drift and readiness checks before any target write is allowed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Context,
        [hashtable] $TokenCache = $null,
        [object] $Overrides = @{},
        [scriptblock] $OnProgress = $null
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $codes = $settings.Errors
    if ($Context['Decision'] -cne $settings.Execution.ApprovalDecision -or
        [string]$Context['PlanSha256'] -cnotmatch '\A[a-f0-9]{64}\z' -or
        $null -eq $Context['Review'] -or $null -eq $Context['ExecutionItems']) {
        throw $settings.Planning.ApprovalFailed
    }
    $Context['PreflightPassed'] = $false
    $Context['PlanItems'] = @()
    $review = $Context['Review']
    $srcSvc = $review.SourceServiceId
    $tgtSvc = $review.TargetServiceId
    try {
        foreach ($role in 'Source','Target') {
            Write-Verbose "[Preflight] Checking Service ($role)..."
            $svcData = $null
            $svcRead = Invoke-ApimInventoryRead -SourceResourceId $srcSvc -TargetResourceId $tgtSvc -Role $role -ResourceType 'Service' -Operation 'Discovery' -Data ([ref]$svcData) -TokenCache $TokenCache -Overrides $Overrides
            if ($svcRead.Status -cne $settings.CollectionStates.Complete -or @($svcData).Count -eq 0) {
                $failCode = $codes.PreflightDrift
                if ($svcRead.Code) { $failCode = $svcRead.Code }
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $failCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            $expectedSvcId = if ($role -ceq 'Source') { $srcSvc } else { $tgtSvc }
            $liveSvc = @($svcData)[0]
            if (-not [string]::Equals([string]$liveSvc['id'], $expectedSvcId, [StringComparison]::OrdinalIgnoreCase)) {
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            if ($Context.ContainsKey('Pair') -and $null -ne $Context['Pair'][$role]) {
                $expectedSku = [string]$Context['Pair'][$role].capabilities.Sku
                if ($expectedSku -cne $settings.CollectionStates.Unknown -and $liveSvc.ContainsKey('sku') -and $null -ne $liveSvc['sku']) {
                    if (-not [string]::Equals([string]$liveSvc['sku']['name'], $expectedSku, [StringComparison]::OrdinalIgnoreCase)) {
                        return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                    }
                }
            }
        }
    } catch {
        return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
    }
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($e in $catalog.Resources) { $entries[$e.ResourceType] = $e }
    $writeByType = @{}
    foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
    $planItems = [Collections.Generic.List[hashtable]]::new()
    $createCount = 0
    $skipCount = 0
    $tgtUserEmails = $null
    if (@($Context['ExecutionItems'] | Where-Object { $_.Type -ceq 'User' -and $_.TargetEvidence -ceq 'NOT_OBSERVED' }).Count -gt 0) {
        try {
            $tgtUsers = $null
            $uRead = Invoke-ApimInventoryRead -SourceResourceId $srcSvc -TargetResourceId $tgtSvc -Role 'Target' -ResourceType 'User' -Operation 'Discovery' -Data ([ref]$tgtUsers) -TokenCache $TokenCache -Overrides $Overrides
            if ($uRead.Status -notin $settings.CollectionStates.Complete,$settings.CollectionStates.NotFound) {
                $failCode = $codes.PreflightDrift
                if ($uRead.Code) { $failCode = $uRead.Code }
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $failCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            $tgtUserEmails = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
            if ($uRead.Status -ceq $settings.CollectionStates.Complete) {
                foreach ($tu in @($tgtUsers)) {
                    if ($tu -is [System.Collections.IDictionary] -and $tu.ContainsKey('properties') -and $tu['properties'] -is [System.Collections.IDictionary] -and $tu['properties'].ContainsKey('email')) {
                        $em = ([string]$tu['properties']['email']).Trim()
                        if (-not [string]::IsNullOrWhiteSpace($em) -and -not $tgtUserEmails.ContainsKey($em)) {
                            $tgtUserEmails[$em] = [string]$tu['id']
                        }
                    }
                }
            }
        } catch {
            if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', '[Preflight] Drift on User reason=exception') }
            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
    }
    foreach ($item in @($Context['ExecutionItems'])) {
        try {
            Write-Verbose "[Preflight] Checking $($item.Type)..."
            $wc = $writeByType[$item.Type]
            $entry = $entries[$item.Type]
            $ids = Resolve-ApimExecutionIdentifier -WriteContract $wc -Item $item -SourceIndex $Context['SourceIndex'] -SourceServiceId $srcSvc
            $srcLive = Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Source' -Entry $entry -ExpectedArmId $item.SourceId -WriteIds $ids -TokenCache $TokenCache -Overrides $Overrides
            if (-not $srcLive.Exists) {
                if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=src-missing") }
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            if (-not $wc.EmptyBodyRequired -and $Context.ContainsKey('SourceIndex') -and $Context['SourceIndex'].ContainsKey($item.SourceId)) {
                if (Test-SourceMetadataDrift -LiveRecord $srcLive.Record -SnapshotItem $Context['SourceIndex'][$item.SourceId] -Entry $entry) {
                    if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=src-meta-drift") }
                    return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                }
            }
            $tgtLive = Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entry -ExpectedArmId $item.TargetId -WriteIds $ids -TokenCache $TokenCache -Overrides $Overrides
            if ($tgtLive.Read.Status -notin $settings.CollectionStates.Complete,$settings.CollectionStates.NotFound) {
                $failCode = $codes.PreflightDrift
                if ($tgtLive.Read.Code) { $failCode = $tgtLive.Read.Code }
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $failCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            if ($item.TargetEvidence -ceq 'NOT_OBSERVED') {
                if ($tgtLive.Exists) {
                    $isBuiltInAdminUser = ($item.Type -ceq 'User') -and ([string]$ids['userId'] -ceq '1')
                    if (-not $isBuiltInAdminUser -and (Test-ApimRecordEquivalence -SourceRecord $srcLive.Record -TargetRecord $tgtLive.Record -Contract $wc -SourceServiceId $srcSvc -TargetServiceId $tgtSvc -IncludeApiType)) {
                        if ($null -ne $OnProgress) { $OnProgress.Invoke('INFO', "[Preflight] $($item.Type) already exists on Target and matches Source -> SkipExisting") }
                        $action = 'SkipExisting'
                        $skipCount++
                    } else {
                        if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=tgt-now-exists-not-equiv") }
                        return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                    }
                } else {
                    if ($item.Type -ceq 'User' -and $null -ne $tgtUserEmails -and $srcLive.Record['properties'].ContainsKey('email')) {
                        $srcEmail = ([string]$srcLive.Record['properties']['email']).Trim()
                        if (-not [string]::IsNullOrWhiteSpace($srcEmail) -and $tgtUserEmails.ContainsKey($srcEmail) -and ($tgtUserEmails[$srcEmail] -cne $item.TargetId)) {
                            if ($null -ne $OnProgress) { $OnProgress.Invoke('ERROR', '[Preflight] User email conflict on Target (code=EMAIL_CONFLICT; another Target user already owns this email under a different userId)') }
                            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.EmailConflict; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                        }
                    }
                    if ($item.Type -ceq 'User') {
                        $blockCode = Get-ApimUserCreateBlockCode -SourceResourceId $srcSvc -TargetResourceId $tgtSvc -Properties $srcLive.Record['properties'] -TokenCache $TokenCache -Overrides $Overrides
                        if ($blockCode) {
                            if ($null -ne $OnProgress) { $OnProgress.Invoke('ERROR', "[Preflight] User creation blocked (code=$blockCode). Check source and target identity configuration.") }
                            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $blockCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                        }
                    }
                    $action = 'Create'
                    $createCount++
                }
            } else {
                if (-not $tgtLive.Exists) {
                    if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=tgt-missing") }
                    return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                }
                $isBuiltInAdminUser = ($item.Type -ceq 'User') -and ([string]$ids['userId'] -ceq '1')
                if (-not $isBuiltInAdminUser -and -not (Test-ApimRecordEquivalence -SourceRecord $srcLive.Record -TargetRecord $tgtLive.Record -Contract $wc -SourceServiceId $srcSvc -TargetServiceId $tgtSvc -IncludeApiType)) {
                    if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=tgt-not-equiv") }
                    return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
                }
                $action = 'SkipExisting'
                $skipCount++
            }
            $writeArmId = $tgtSvc + (Format-WriteRelativePath -Template $wc.Path -Identifiers $ids)
            $planItems.Add(@{
                Approved = $true
                PreflightVerified = $true
                Decision = $settings.Execution.ApprovalDecision
                Action = $action
                Order = $wc.Order
                ResourceType = $item.Type
                SourceArmId = $item.SourceId
                TargetArmId = $writeArmId
                ReadTargetArmId = $item.TargetId
                Identifiers = $ids
                SourceRecord = $srcLive.Record
            })
        } catch {
            if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Preflight] Drift on $($item.Type) reason=exception") }
            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
    }
    $Context['PreflightPassed'] = $true
    $Context['PlanItems'] = $planItems.ToArray()
    return [pscustomobject]@{
        Status = 'READY'
        Executable = $true
        PreflightPassed = $true
        Code = $null
        CreateCount = $createCount
        SkipCount = $skipCount
        PlanItems = $Context['PlanItems']
    }
}

function Export-ApimDefaultSelection {
    <#
    .SYNOPSIS
        Generates a default selection.json containing all eligible M3 resources from the verified source inventory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [object] $Overrides = @{},
        [switch] $IncludeOptionalAccess
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $selPath = [IO.Path]::Combine($Directory, $settings.Files.Selection)
    $pair = $null
    $null = Test-ApimInventoryPair -Directory $Directory -Data ([ref]$pair)
    if ([IO.File]::Exists($selPath)) {
        return [pscustomobject]@{ SelectionPath = $selPath; IncludedCount = 0; Created = $false }
    }
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($entry in $catalog.Resources) { $entries[$entry.ResourceType] = $entry }
    $writeByType = @{}
    foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
    $sourceIndex = Get-ApimPlanningResourceIndex $pair.Source $entries
    $bundleIndex = Get-ApimApiBundleIndex $sourceIndex $entries $pair.Source.serviceIdentity $settings
    $include = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($res in $sourceIndex.psbase.Values) {
        if ($bundleIndex.Owners.ContainsKey($res.ArmId) -or -not $writeByType.ContainsKey($res.Type)) { continue }
        if (-not $IncludeOptionalAccess -and $res.Type -in $settings.Planning.OptionalAccessTypes) { continue }
        $wc = $writeByType[$res.Type]
        if ($wc.BlockedIdentifiers -contains $res.LocalId) { continue }
        if ($res.Type -ceq 'NamedValue' -and $res.FieldAvailability['properties.keyVault.secretIdentifier'] -ceq 'PRESENT') { continue }
        if ($res.Type -ceq 'Api' -and $res.Metadata['properties.type'] -and ([string]$res.Metadata['properties.type'] -ine 'http')) { continue }
        if ($res.Type -ceq 'Subscription' -and ([string]$res.Metadata['properties.scope'] -ceq '/apis')) { continue }
        [void]$include.Add($res.ArmId)
    }
    $payload = [ordered]@{
        pairSha256 = $pair.Digest
        include = @($include)
        exclude = @()
    }
    $writer = Open-ApimPrivateWriter -Path $selPath
    try {
        $writer.Write((ConvertTo-Json -InputObject $payload -Depth 6))
    } finally {
        $writer.Dispose()
    }
    return [pscustomobject]@{ SelectionPath = $selPath; IncludedCount = $include.Count; Created = $true }
}

function Export-ApimExecutionApproval {
    <#
    .SYNOPSIS
        Generates plan.json (if absent) and writes a SHA-256 bound execution-approval.json in the private directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [object] $Overrides = @{},
        [scriptblock] $OnProgress = $null
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    Assert-ApimPrivateDirectory $Directory
    $planPath = [IO.Path]::Combine($Directory, $settings.Files.Plan)
    if (-not [IO.File]::Exists($planPath)) {
        $null = Export-ApimReviewPlan -Directory $Directory -OnProgress $OnProgress
    }
    $planBytes = Read-ApimPrivateSnapshot -Path $planPath -Limit $settings.Planning.PlanLimitBytes
    $digest = Get-ApimByteDigest -Bytes $planBytes
    $approvalPath = [IO.Path]::Combine($Directory, $settings.Files.ExecutionApproval)
    if ([IO.File]::Exists($approvalPath)) {
        return [pscustomobject]@{ PlanSha256 = $digest; ApprovalPath = $approvalPath; Created = $false }
    }
    $payload = [ordered]@{
        schemaVersion = 1
        decision = $settings.Execution.ApprovalDecision
        planSha256 = $digest
    }
    $writer = Open-ApimPrivateWriter -Path $approvalPath
    try {
        $writer.Write((ConvertTo-Json -InputObject $payload -Compress))
    } finally {
        $writer.Dispose()
    }
    return [pscustomobject]@{ PlanSha256 = $digest; ApprovalPath = $approvalPath; Created = $true }
}

Export-ModuleMember -Function Export-ApimReviewPlan,Test-ApimReviewApproval,Test-ApimExecutionApproval,Invoke-ApimExecutionPreflight,Get-ApimDerivedGroupMember,Resolve-ApimExecutionIdentifier,Invoke-ApimLiveResourceCheck,Test-ApimRecordEquivalence,Export-ApimDefaultSelection,Export-ApimExecutionApproval
