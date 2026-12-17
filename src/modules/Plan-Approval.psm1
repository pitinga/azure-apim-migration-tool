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
    param([string] $Directory,$Settings)
    $review = $null
    $null = Get-ApimSelectionReview -Directory $Directory -Data ([ref]$review)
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
    param([Parameter(Mandatory)][string] $Directory)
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
    } catch { throw $settings.Planning.PlanFailed }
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

function Resolve-ExecutionIdentifier {
    param($WriteContract, $Item, $SourceIndex, [string] $SourceServiceId)
    if ($WriteContract.EmptyBodyRequired) {
        $src = $SourceIndex[$Item.SourceId]
        $parentSeg = ($src.ParentId.Split('/'))[-1]
        if ($WriteContract.ResourceType -ceq 'GroupMember') {
            return @{ groupId = $parentSeg; userId = ($src.ArmId.Split('/'))[-1] }
        }
        $refField = if ($WriteContract.ResourceType -ceq 'ProductGroupLink') { 'properties.groupId' } else { 'properties.apiId' }
        $targetSeg = ($src.References[$refField].Split('/'))[-1]
        $key = if ($WriteContract.ResourceType -ceq 'ProductGroupLink') { 'groupId' } else { 'apiId' }
        return @{ productId = $parentSeg; $key = $targetSeg }
    }
    $rel = $Item.SourceId.Substring($SourceServiceId.Length)
    return Resolve-ContractIdentifier -Template $WriteContract.Path -RelativePath $rel
}

function Format-WriteRelativePath {
    param([string] $Template, [hashtable] $Identifiers)
    $path = $Template
    foreach ($entry in $Identifiers.psbase.GetEnumerator()) {
        $path = $path.Replace("{$($entry.Key)}", [string]$entry.Value)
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
        [ref] $Context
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
        $expected = Get-PlanSnapshot -Directory $Directory -Settings $settings
        if ($digest -cne $expected.Digest) { throw 'Plan mismatch.' }
        $review = $null
        $null = Get-ApimSelectionReview -Directory $Directory -Data ([ref]$review)
        if ($review.Issues.Count -gt 0 -or $review.HasCycle) { throw 'Blocked review.' }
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
            $compat.MissingKey,$compat.DependencyGap
        )
        foreach ($ci in $review.Compatibility.Items) {
            if ($ci.Projection -cin $compat.Different,$compat.TypeMismatch) { throw 'Projection conflict.' }
            foreach ($reason in $ci.Reasons) {
                if ($reason -in $hardBlockers) { throw 'Compatibility blocker.' }
            }
        }
        foreach ($item in $review.Items) {
            if (-not $writeByType.ContainsKey($item.Type)) { throw 'Unsupported execution type.' }
            $wc = $writeByType[$item.Type]
            $ids = Resolve-ExecutionIdentifier -WriteContract $wc -Item $item -SourceIndex $sourceIndex -SourceServiceId $review.SourceServiceId
            foreach ($idVal in $ids.psbase.Values) {
                if ($wc.BlockedIdentifiers -contains $idVal) { throw 'Blocked identifier.' }
            }
        }
        if ($null -ne $Context) {
            $Context.Value = @{
                Decision = $settings.Execution.ApprovalDecision
                PlanSha256 = $digest
                SourceServiceId = $review.SourceServiceId
                TargetServiceId = $review.TargetServiceId
                Review = $review
                SourceIndex = $sourceIndex
                PreflightPassed = $false
            }
        }
        return [pscustomobject]@{ Status = 'APPROVED_PREFLIGHT_REQUIRED'; Executable = $false; ExecutionApproved = $true }
    } catch { throw $settings.Planning.ApprovalFailed }
}

function Invoke-LiveResourceCheck {
    param([string] $SourceId, [string] $TargetId, [string] $Role, $Entry, [string] $ExpectedArmId, [hashtable] $WriteIds, [object] $Overrides)
    $data = $null
    if ($null -ne $Entry.Detail) {
        $detailIds = @{}
        foreach ($m in [regex]::Matches($Entry.Detail.Path, '\{(\w+)\}')) {
            $k = $m.Groups[1].Value
            $detailIds[$k] = $WriteIds[$k]
        }
        $read = Invoke-ApimInventoryRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role $Role -ResourceType $Entry.ResourceType -Operation 'Detail' -Identifiers $detailIds -Data ([ref]$data) -Overrides $Overrides
        $rec = if ($read.Status -ceq 'COMPLETE' -and @($data).Count -gt 0) { @($data)[-1] } else { $null }
        return @{ Read = $read; Exists = ($null -ne $rec); Record = $rec }
    }
    $discIds = @{}
    foreach ($m in [regex]::Matches($Entry.Discovery.Path, '\{(\w+)\}')) {
        $k = $m.Groups[1].Value
        $discIds[$k] = $WriteIds[$k]
    }
    $read = Invoke-ApimInventoryRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role $Role -ResourceType $Entry.ResourceType -Operation 'Discovery' -Identifiers $discIds -Data ([ref]$data) -Overrides $Overrides
    $matched = $null
    if ($read.Status -ceq 'COMPLETE') {
        foreach ($candidate in @($data)) {
            if ([string]::Equals([string]$candidate['id'], $ExpectedArmId, [StringComparison]::OrdinalIgnoreCase)) {
                $matched = $candidate
                break
            }
        }
    }
    return @{ Read = $read; Exists = ($null -ne $matched); Record = $matched }
}

function Invoke-ApimExecutionPreflight {
    <#
    .SYNOPSIS
        Runs live read-only (GET-only) drift and readiness checks before any target write is allowed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable] $Context,
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $codes = $settings.Errors
    if ($Context['Decision'] -cne $settings.Execution.ApprovalDecision -or
        [string]$Context['PlanSha256'] -cnotmatch '\A[a-f0-9]{64}\z' -or
        $null -eq $Context['Review']) {
        throw $settings.Planning.ApprovalFailed
    }
    $review = $Context['Review']
    $srcSvc = $review.SourceServiceId
    $tgtSvc = $review.TargetServiceId
    foreach ($role in 'Source','Target') {
        $svcData = $null
        $svcRead = Invoke-ApimInventoryRead -SourceResourceId $srcSvc -TargetResourceId $tgtSvc -Role $role -ResourceType 'Service' -Operation 'Discovery' -Data ([ref]$svcData) -Overrides $Overrides
        if ($svcRead.Status -cne $settings.CollectionStates.Complete -or @($svcData).Count -eq 0) {
            $failCode = $codes.PreflightDrift
            if ($svcRead.Code) { $failCode = $svcRead.Code }
            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $failCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
    }
    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($e in $catalog.Resources) { $entries[$e.ResourceType] = $e }
    $writeByType = @{}
    foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
    $planItems = [Collections.Generic.List[hashtable]]::new()
    $createCount = 0
    $skipCount = 0
    foreach ($item in $review.Items) {
        $wc = $writeByType[$item.Type]
        $entry = $entries[$item.Type]
        $ids = Resolve-ExecutionIdentifier -WriteContract $wc -Item $item -SourceIndex $Context['SourceIndex'] -SourceServiceId $srcSvc
        $srcLive = Invoke-LiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Source' -Entry $entry -ExpectedArmId $item.SourceId -WriteIds $ids -Overrides $Overrides
        if (-not $srcLive.Exists) {
            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
        $tgtLive = Invoke-LiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entry -ExpectedArmId $item.TargetId -WriteIds $ids -Overrides $Overrides
        if ($tgtLive.Read.Status -notin $settings.CollectionStates.Complete,$settings.CollectionStates.NotFound) {
            $failCode = $codes.PreflightDrift
            if ($tgtLive.Read.Code) { $failCode = $tgtLive.Read.Code }
            return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $failCode; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
        if ($item.TargetEvidence -ceq 'NOT_OBSERVED') {
            if ($tgtLive.Exists) {
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            $action = 'Create'
            $createCount++
        } else {
            if (-not $tgtLive.Exists) {
                return [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.PreflightDrift; Executable = $false; PreflightPassed = $false; CreateCount = 0; SkipCount = 0; PlanItems = @() }
            }
            $action = 'SkipExisting'
            $skipCount++
        }
        $writeArmId = $tgtSvc + (Format-WriteRelativePath -Template $wc.Path -Identifiers $ids)
        $planItems.Add(@{
            Approved = $true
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

Export-ModuleMember -Function Export-ApimReviewPlan,Test-ApimReviewApproval,Test-ApimExecutionApproval,Invoke-ApimExecutionPreflight
