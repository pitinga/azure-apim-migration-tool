#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Azure-Authentication','Arm-Client','Plan-Migration-APIm','Inventory-Output','Resource-Identity','Plan-Approval','Logging') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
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
    param([string] $SourceId, [string] $TargetId, [hashtable] $WriteIds, [hashtable] $TokenCache, [object] $Overrides)
    $srcKeys = $null
    $tgtKeys = $null
    try {
        $srcRead = Invoke-ApimSecretRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role 'Source' -ActionId 'SubscriptionListSecrets' -Mode 'Validate' -Identifiers $WriteIds -Data ([ref]$srcKeys) -TokenCache $TokenCache -Overrides $Overrides
        if ($srcRead.Status -cne 'COMPLETE') { return @{ Ok = $false; Code = $srcRead.Code } }
        $tgtRead = Invoke-ApimSecretRead -SourceResourceId $SourceId -TargetResourceId $TargetId -Role 'Target' -ActionId 'SubscriptionListSecrets' -Mode 'Validate' -Identifiers $WriteIds -Data ([ref]$tgtKeys) -TokenCache $TokenCache -Overrides $Overrides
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
        [object] $Overrides = @{},
        [scriptblock] $OnProgress = $null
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

    $tokenCache = @{}
    try {
        $items = @($review.Items) + @(Get-ApimDerivedGroupMember -Pair $pair -Review $review)
        foreach ($item in $items) {
            $checked++
            if ($null -ne $OnProgress) { $OnProgress.Invoke('INFO', "[Validate] Checking $($item.Type) ($checked/$($items.Count))...") }
            if (-not $writeByType.ContainsKey($item.Type)) {
                $incomplete = $true
                if (-not $failCode) { $failCode = $codes.UnverifiedOperation }
                continue
            }
            $wc = $writeByType[$item.Type]
            $entry = $entries[$item.Type]
            $ids = Resolve-ApimExecutionIdentifier -WriteContract $wc -Item $item -SourceIndex $sourceIndex -SourceServiceId $srcSvc
            $srcLive = Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Source' -Entry $entry -ExpectedArmId $item.SourceId -WriteIds $ids -TokenCache $tokenCache -Overrides $Overrides
            if ($srcLive.Read.Status -cne $settings.CollectionStates.Complete -or -not $srcLive.Exists) {
                $incomplete = $true
                if (-not $failCode) { $failCode = if ($srcLive.Read.Code) { $srcLive.Read.Code } else { $codes.PreflightDrift } }
                continue
            }
            $tgtLive = Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entry -ExpectedArmId $item.TargetId -WriteIds $ids -TokenCache $tokenCache -Overrides $Overrides
            if ($tgtLive.Read.Status -cnotin $settings.CollectionStates.Complete,$settings.CollectionStates.NotFound) {
                $incomplete = $true
                if (-not $failCode) { $failCode = if ($tgtLive.Read.Code) { $tgtLive.Read.Code } else { $codes.PreflightDrift } }
                continue
            }
            if (-not $tgtLive.Exists) {
                $missing++
                continue
            }
            $isBuiltInAdminUser = ($item.Type -ceq 'User') -and ([string]$ids['userId'] -ceq '1')
            if (-not $isBuiltInAdminUser -and -not (Test-ApimRecordEquivalence -SourceRecord $srcLive.Record -TargetRecord $tgtLive.Record -Contract $wc -SourceServiceId $srcSvc -TargetServiceId $tgtSvc -IncludeApiType)) {
                $drift++
                if ($null -ne $OnProgress) { $OnProgress.Invoke('WARN', "[Validate] Drift on $($item.Type)") }
                continue
            }
            if ($item.Type -ceq 'Subscription') {
                $keyRes = Test-SubscriptionKeyMatch -SourceId $srcSvc -TargetId $tgtSvc -WriteIds $ids -TokenCache $tokenCache -Overrides $Overrides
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
    } finally {
        Clear-ApimTokenCache -TokenCache $tokenCache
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

function Get-SnapshotIndex {
    param([object[]] $Items, [switch] $Relationship)
    $index = @{}
    foreach ($item in $Items) {
        $identity = if ($Relationship) { @($item.From,$item.To,$item.Kind,$item.Resolution) } else { @($item.Type,$item.ArmId,$item.ParentId) }
        $key = ConvertTo-Json -InputObject $identity -Compress -ErrorAction Stop
        if ($index.ContainsKey($key)) { throw 'Duplicate snapshot identity.' }
        if ($Relationship) {
            $item = @{From=$item.From;To=$item.To;Kind=$item.Kind;Required=$item.Required;Resolution=$item.Resolution;Provenance=$item.Provenance;LinkIds=$item.LinkIds}
            $item.Provenance = [string[]]@($item.Provenance)
            $item.LinkIds = [string[]]@($item.LinkIds)
            [Array]::Sort($item.Provenance,[StringComparer]::Ordinal)
            [Array]::Sort($item.LinkIds,[StringComparer]::Ordinal)
        }
        $doc = [Text.Json.JsonDocument]::Parse((ConvertTo-Json -InputObject $item -Depth 16 -Compress -WarningAction Stop))
        try { $index[$key] = $doc.RootElement.Clone() } finally { $doc.Dispose() }
    }
    return $index
}

function Compare-SnapshotIndex {
    param([hashtable] $Before, [hashtable] $After)
    $counts = @{ Retained = 0; Missing = 0; Changed = 0; Added = 0 }
    foreach ($key in $Before.Keys) {
        if (-not $After.ContainsKey($key)) { $counts.Missing++ }
        elseif (-not [Text.Json.JsonElement]::DeepEquals($Before[$key],$After[$key])) { $counts.Changed++ }
        else { $counts.Retained++ }
    }
    foreach ($key in $After.Keys) {
        if (-not $Before.ContainsKey($key)) { $counts.Added++ }
    }
    return $counts
}

function Compare-SnapshotSide {
    param($Before, $After, $States)
    $summary = [ordered]@{
        ComparedCollections = 0; DeferredCollections = 0; UnknownCollections = 0
        Retained = 0; Missing = 0; Changed = 0; Added = 0
        RelationshipsCompared = $false; UnresolvedRelationships = 0
        RelationshipsRetained = 0; RelationshipsMissing = 0; RelationshipsChanged = 0; RelationshipsAdded = 0
    }
    foreach ($type in $Before.collections.psbase.Keys) {
        $old = $Before.collections[$type]
        $new = $After.collections[$type]
        if ($old.Completeness -and $new.Completeness) {
            $summary.ComparedCollections++
            $delta = Compare-SnapshotIndex -Before (Get-SnapshotIndex $Before.resources[$type]) -After (Get-SnapshotIndex $After.resources[$type])
            foreach ($key in $delta.Keys) { $summary[$key] += $delta[$key] }
        } elseif ($old.State -ceq $States.NotImplemented -and $new.State -ceq $States.NotImplemented) {
            $summary.DeferredCollections++
        } else {
            $summary.UnknownCollections++
        }
    }
    if ($Before.relationshipState -ceq $States.Complete -and $After.relationshipState -ceq $States.Complete) {
        $summary.RelationshipsCompared = $true
        $delta = Compare-SnapshotIndex -Before (Get-SnapshotIndex $Before.relationships -Relationship) -After (Get-SnapshotIndex $After.relationships -Relationship)
        foreach ($key in $delta.Keys) { $summary["Relationships$key"] = $delta[$key] }
        $summary.UnresolvedRelationships = @(@($Before.relationships) + @($After.relationships) | Where-Object Resolution -CNE 'RESOLVED').Count
    }
    return [pscustomobject]$summary
}

function Compare-ApimInventorySnapshot {
    <#
    .SYNOPSIS
        Compares two verified local inventory pairs, without Azure calls or resource identifiers in the result.
    .DESCRIPTION
        Compares each role with itself across time. Counts only inventory-visible changes; never certifies
        absence of deletion, authorizes writes, verifies secrets, or treats unavailable collections as empty.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $BaselineInventoryDirectory,
        [Parameter(Mandatory)][string] $InventoryDirectory
    )
    $config = Get-ApimConfiguration
    $before = $null
    $after = $null
    try {
        if (-not (Test-ApimInventoryPair -Directory $BaselineInventoryDirectory -Data ([ref]$before)) -or
            -not (Test-ApimInventoryPair -Directory $InventoryDirectory -Data ([ref]$after))) { throw 'Invalid snapshot.' }
        if ($before.Digest -ceq $after.Digest -or $before.Source.runId -ceq $after.Source.runId -or
            [datetime]$before.Source.capturedAtUtc -ge [datetime]$after.Source.capturedAtUtc -or
            $before.Source.serviceIdentity -ne $after.Source.serviceIdentity -or
            $before.Target.serviceIdentity -ne $after.Target.serviceIdentity) { throw 'Unrelated snapshots.' }
        $source = Compare-SnapshotSide -Before $before.Source -After $after.Source -States $config.CollectionStates
        $target = Compare-SnapshotSide -Before $before.Target -After $after.Target -States $config.CollectionStates
        $drift = ($source.Missing + $source.Changed + $source.Added + $source.RelationshipsMissing + $source.RelationshipsChanged + $source.RelationshipsAdded +
            $target.Missing + $target.Changed + $target.RelationshipsMissing + $target.RelationshipsChanged) -gt 0
        $gap = ($source.UnknownCollections + $target.UnknownCollections + $source.UnresolvedRelationships + $target.UnresolvedRelationships) -gt 0 -or
            -not $source.RelationshipsCompared -or -not $target.RelationshipsCompared
        $status = if ($drift) { 'DRIFT' } elseif ($gap) { 'INCOMPLETE' } else { 'OBSERVED_MATCH' }
        return [pscustomobject]@{
            Status = $status; Source = $source; Target = $target
            ObservedOnly = $true; P0Certified = $false; SecretsCompared = $false
        }
    } catch {
        return [pscustomobject]@{
            Status = $config.Errors.InvalidInput; Source = $null; Target = $null
            ObservedOnly = $true; P0Certified = $false; SecretsCompared = $false
        }
    }
}

Export-ModuleMember -Function Invoke-ApimMigrationValidation,Compare-ApimInventorySnapshot
