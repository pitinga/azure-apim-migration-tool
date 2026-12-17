#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Arm-Client','Plan-Migration-APIm','Inventory-Output','Resource-Identity','Plan-Approval','Logging') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Resolve-PathSegmentMap {
    param([string] $Template, [string] $RelativePath)
    $tSegs = $Template.Trim('/').Split('/')
    $rSegs = $RelativePath.Trim('/').Split('/')
    $map = @{}
    for ($i = 0; $i -lt $tSegs.Count; $i++) {
        if ($tSegs[$i].StartsWith('{') -and $tSegs[$i].EndsWith('}')) {
            $map[$tSegs[$i].Trim('{}')] = $rSegs[$i]
        }
    }
    return $map
}

function Resolve-ValidationIdentifier {
    param($WriteContract, $Item, $SourceIndex, [string] $SourceServiceId)
    if ($WriteContract.EmptyBodyRequired -and $WriteContract.ResourceType -cne 'GroupMember') {
        $src = $SourceIndex[$Item.SourceId]
        $parentSeg = ($src.ParentId.Split('/'))[-1]
        $refField = if ($WriteContract.ResourceType -ceq 'ProductGroupLink') { 'properties.groupId' } else { 'properties.apiId' }
        $targetSeg = ($src.References[$refField].Split('/'))[-1]
        $key = if ($WriteContract.ResourceType -ceq 'ProductGroupLink') { 'groupId' } else { 'apiId' }
        return @{ productId = $parentSeg; $key = $targetSeg }
    }
    $rel = $Item.SourceId.Substring($SourceServiceId.Length)
    return Resolve-PathSegmentMap -Template $WriteContract.Path -RelativePath $rel
}

function Invoke-ValidationResourceRead {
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
        return @{ Status = $read.Status; Code = $read.Code; Exists = ($null -ne $rec); Record = $rec }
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
            $isMatch = [string]::Equals([string]$candidate['id'], $ExpectedArmId, [StringComparison]::OrdinalIgnoreCase)
            if (-not $isMatch -and $Entry.ResourceType -ceq 'GroupMember' -and $candidate.ContainsKey('id')) {
                $isMatch = [string]::Equals(([string]$candidate['id']).Split('/')[-1], [string]$WriteIds['userId'], [StringComparison]::OrdinalIgnoreCase)
            }
            if ($isMatch) {
                $matched = $candidate
                break
            }
        }
    }
    return @{ Status = $read.Status; Code = $read.Code; Exists = ($null -ne $matched); Record = $matched }
}

function ConvertTo-NormalizedPropertyJson {
    param([object] $Value, [string] $PropertyName, [string] $ResourceType, [string] $SourceServiceId, [string] $TargetServiceId)
    if ($ResourceType -ceq 'Subscription' -and ($PropertyName -cin 'scope','ownerId') -and $Value -is [string]) {
        foreach ($prefix in $SourceServiceId,$TargetServiceId) {
            if ($Value.StartsWith("$prefix/", [StringComparison]::OrdinalIgnoreCase)) {
                $Value = $Value.Substring($prefix.Length)
                break
            }
        }
    }
    return (ConvertTo-Json -InputObject $Value -Compress -Depth 6)
}

function Test-PropertyEquivalence {
    param([hashtable] $SourceRecord, [hashtable] $TargetRecord, $Contract, [string] $SourceServiceId, [string] $TargetServiceId)
    if ($Contract.EmptyBodyRequired) { return $true }
    $srcProps = $SourceRecord['properties']
    $tgtProps = $TargetRecord['properties']
    $isSecretNv = ($Contract.ResourceType -ceq 'NamedValue') -and $srcProps.ContainsKey('secret') -and ($srcProps['secret'] -eq $true)
    $keysToCheck = @($Contract.AllowedProperties)
    if ($Contract.ResourceType -ceq 'Api' -and ($keysToCheck -cnotcontains 'type')) { $keysToCheck += 'type' }
    foreach ($key in $keysToCheck) {
        if ($isSecretNv -and $key -ceq 'value') { continue }
        if ($key -cin 'primaryKey','secondaryKey') { continue }
        $srcHas = $srcProps.ContainsKey($key) -and $null -ne $srcProps[$key]
        $tgtHas = $tgtProps.ContainsKey($key) -and $null -ne $tgtProps[$key]
        if (-not $srcHas -and -not $tgtHas) { continue }
        if ($srcHas -ne $tgtHas) { return $false }
        $sNorm = ConvertTo-NormalizedPropertyJson -Value $srcProps[$key] -PropertyName $key -ResourceType $Contract.ResourceType -SourceServiceId $SourceServiceId -TargetServiceId $TargetServiceId
        $tNorm = ConvertTo-NormalizedPropertyJson -Value $tgtProps[$key] -PropertyName $key -ResourceType $Contract.ResourceType -SourceServiceId $SourceServiceId -TargetServiceId $TargetServiceId
        if ($sNorm -cne $tNorm) { return $false }
    }
    return $true
}

function Test-SecretFieldEqual {
    param([AllowNull()][string] $Left, [AllowNull()][string] $Right)
    if ([string]::IsNullOrEmpty($Left) -or [string]::IsNullOrEmpty($Right)) { return $false }
    $leftBytes = [Text.Encoding]::UTF8.GetBytes($Left)
    $rightBytes = [Text.Encoding]::UTF8.GetBytes($Right)
    try {
        return ($leftBytes.Length -eq $rightBytes.Length) -and [Security.Cryptography.CryptographicOperations]::FixedTimeEquals($leftBytes, $rightBytes)
    } finally {
        [Array]::Clear($leftBytes, 0, $leftBytes.Length)
        [Array]::Clear($rightBytes, 0, $rightBytes.Length)
    }
}

function Test-SubscriptionKeyMatch {
    param([string] $SourceId, [string] $TargetId, [hashtable] $WriteIds, [object] $Overrides)
    $srcKeys = $null
    $tgtKeys = $null
    try {
        $srcRead = Invoke-ApimSecretRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role 'Source' -ActionId 'SubscriptionListSecrets' -Mode 'Validate' -Identifiers $WriteIds -Data ([ref]$srcKeys) -Overrides $Overrides
        if ($srcRead.Status -cne 'COMPLETE') { return @{ Ok = $false; Code = $srcRead.Code } }
        $tgtRead = Invoke-ApimSecretRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role 'Target' -ActionId 'SubscriptionListSecrets' -Mode 'Validate' -Identifiers $WriteIds -Data ([ref]$tgtKeys) -Overrides $Overrides
        if ($tgtRead.Status -cne 'COMPLETE') { return @{ Ok = $false; Code = $tgtRead.Code } }
        $pMatch = Test-SecretFieldEqual -Left $srcKeys['primaryKey'] -Right $tgtKeys['primaryKey']
        $sMatch = Test-SecretFieldEqual -Left $srcKeys['secondaryKey'] -Right $tgtKeys['secondaryKey']
        return @{ Ok = $true; Match = ($pMatch -and $sMatch) }
    } finally {
        $srcKeys = $null
        $tgtKeys = $null
    }
}

function Get-ValidationAbortResult {
    param([hashtable] $Session, [string] $Code, [int] $Checked, [int] $Matched, [int] $Missing, [int] $Drift, [int] $KeysMatched, [int] $KeysMismatched, [int] $KeyChecksFailed, [string] $RuntimeStatus)
    Close-ApimDiagnosticSession -Session $Session -Abort
    return [pscustomobject]@{
        Status = 'INCOMPLETE'
        Code = $Code
        Checked = $Checked
        Matched = $Matched
        Missing = $Missing
        Drift = $Drift
        KeysMatched = $KeysMatched
        KeysMismatched = $KeysMismatched
        KeyChecksFailed = $KeyChecksFailed
        RuntimeCheckStatus = $RuntimeStatus
        SecretSafe = $true
    }
}

function Invoke-ApimMigrationValidation {
    <#
    .SYNOPSIS
        Performs read-only post-migration comparison and secret-safe subscription key verification.
    .DESCRIPTION
        Verifies the migrated M3 slice against source and target using GET-only inventory reads,
        tolerates APIM service-generated associations, checks primary/secondary subscription keys
        strictly in memory without logging or returning secrets, and keeps runtime checks opt-in.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $InventoryDirectory,
        [Parameter(Mandatory)][string] $LogDirectory,
        [switch] $IncludeRuntimeCheck,
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $codes = $settings.Errors
    $events = $settings.Events
    $runtimeStatus = if ($IncludeRuntimeCheck) { 'DEFERRED_REQUIRES_LIVE_GATEWAY' } else { 'SKIPPED_NOT_REQUESTED' }

    $review = $null
    $null = Get-ApimSelectionReview -Directory $InventoryDirectory -Data ([ref]$review)
    $pair = $null
    $null = Test-ApimInventoryPair -Directory $InventoryDirectory -Data ([ref]$pair)

    $session = $null
    try {
        $session = Open-ApimDiagnosticSession -Directory $LogDirectory -Phase 'Validate' -Overrides $Overrides
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = $events.ValidationStarted }
    } catch {
        if ($null -ne $session) { Close-ApimDiagnosticSession -Session $session -Abort }
        return [pscustomobject]@{ Status = 'INCOMPLETE'; Code = $codes.AuditLogFailed; Checked = 0; Matched = 0; Missing = 0; Drift = 0; KeysMatched = 0; KeysMismatched = 0; KeyChecksFailed = 0; RuntimeCheckStatus = $runtimeStatus; SecretSafe = $true }
    }

    $catalog = Get-ApimResourceCatalog
    $entries = @{}
    foreach ($e in $catalog.Resources) { $entries[$e.ResourceType] = $e }
    $writeByType = @{}
    foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
    $sourceIndex = Get-ApimPlanningResourceIndex $pair.Source $entries
    $srcSvc = $review.SourceServiceId
    $tgtSvc = $review.TargetServiceId

    $checked = 0
    $matched = 0
    $missing = 0
    $drift = 0
    $keysMatched = 0
    $keysMismatched = 0
    $keyChecksFailed = 0
    $incomplete = $false
    $failCode = $null

    $items = @($review.Items)
    if ($pair.Source.PSObject.Properties['relationships'] -or ($pair.Source -is [Collections.IDictionary] -and $pair.Source.ContainsKey('relationships'))) {
        $items += @(Get-ApimDerivedGroupMember -Pair $pair -Review $review)
    }
    foreach ($item in $items) {
        $checked++
        if (-not $writeByType.ContainsKey($item.Type)) {
            $incomplete = $true
            if (-not $failCode) { $failCode = $codes.UnverifiedOperation }
            continue
        }
        $wc = $writeByType[$item.Type]
        $entry = $entries[$item.Type]
        $ids = Resolve-ValidationIdentifier -WriteContract $wc -Item $item -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $srcLive = Invoke-ValidationResourceRead -SourceId $srcSvc -TargetId $tgtSvc -Role 'Source' -Entry $entry -ExpectedArmId $item.SourceId -WriteIds $ids -Overrides $Overrides
        if ($srcLive.Status -cne $settings.CollectionStates.Complete -or -not $srcLive.Exists) {
            $incomplete = $true
            if (-not $failCode) { $failCode = if ($srcLive.Code) { $srcLive.Code } else { $codes.PreflightDrift } }
            continue
        }
        $tgtLive = Invoke-ValidationResourceRead -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entry -ExpectedArmId $item.TargetId -WriteIds $ids -Overrides $Overrides
        if ($tgtLive.Status -cnotin $settings.CollectionStates.Complete,$settings.CollectionStates.NotFound) {
            $incomplete = $true
            if (-not $failCode) { $failCode = if ($tgtLive.Code) { $tgtLive.Code } else { $codes.PreflightDrift } }
            continue
        }
        if (-not $tgtLive.Exists) {
            $missing++
            continue
        }
        if (-not (Test-PropertyEquivalence -SourceRecord $srcLive.Record -TargetRecord $tgtLive.Record -Contract $wc -SourceServiceId $srcSvc -TargetServiceId $tgtSvc)) {
            $drift++
            continue
        }
        if ($item.Type -ceq 'Subscription') {
            $keyRes = Test-SubscriptionKeyMatch -SourceId $srcSvc -TargetId $tgtSvc -WriteIds $ids -Overrides $Overrides
            if (-not $keyRes.Ok) {
                $keyChecksFailed++
                $incomplete = $true
                if (-not $failCode) { $failCode = if ($keyRes.Code) { $keyRes.Code } else { $codes.AccessDenied } }
                continue
            }
            if ($keyRes.Match) {
                $keysMatched++
                $matched++
            } else {
                $keysMismatched++
            }
            continue
        }
        $matched++
    }

    if ($incomplete) {
        $status = 'INCOMPLETE'
        $outCode = $failCode
    } elseif (($missing + $drift + $keysMismatched) -gt 0) {
        $status = 'DRIFT'
        $outCode = $codes.PreflightDrift
    } else {
        $status = 'MATCH'
        $outCode = $null
    }

    $finRecord = @{ Event = $events.ValidationFinished; Status = $status }
    if ($outCode) { $finRecord.Code = $outCode }
    try {
        Write-ApimDiagnosticRecord -Session $session -Record $finRecord
        Close-ApimDiagnosticSession -Session $session
    } catch {
        return Get-ValidationAbortResult -Session $session -Code $codes.AuditLogFailed -Checked $checked -Matched $matched -Missing $missing -Drift $drift -KeysMatched $keysMatched -KeysMismatched $keysMismatched -KeyChecksFailed $keyChecksFailed -RuntimeStatus $runtimeStatus
    }

    return [pscustomobject]@{
        Status = $status
        Code = $outCode
        Checked = $checked
        Matched = $matched
        Missing = $missing
        Drift = $drift
        KeysMatched = $keysMatched
        KeysMismatched = $keysMismatched
        KeyChecksFailed = $keyChecksFailed
        RuntimeCheckStatus = $runtimeStatus
        SecretSafe = $true
    }
}

Export-ModuleMember -Function Invoke-ApimMigrationValidation
