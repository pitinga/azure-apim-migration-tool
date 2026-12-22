#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Azure-Authentication','Arm-Client','Plan-Approval','Logging') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function ConvertTo-TargetRelativePath {
    param([string] $Value, [string] $SourceServiceId)
    if ($Value.StartsWith("$SourceServiceId/", [StringComparison]::OrdinalIgnoreCase)) {
        return $Value.Substring($SourceServiceId.Length)
    }
    return $Value
}

function Resolve-ExecutionPayload {
    param($Contract, [hashtable] $Item, [string] $SourceServiceId, [string] $TargetServiceId, $Settings, [hashtable] $TokenCache, [object] $Overrides)
    $execStates = $Settings.Execution.States
    $codes = $Settings.Errors
    if ($Contract.EmptyBodyRequired) { return @{ Ok = $true; Properties = $null } }
    $srcProps = $Item.SourceRecord['properties']
    if ($Contract.ResourceType -ceq 'NamedValue' -and $srcProps.ContainsKey('keyVault') -and $null -ne $srcProps['keyVault']) {
        return @{ Ok = $false; Status = $execStates.Blocked; Code = $codes.P0GuardBlocked }
    }
    $payload = @{}
    foreach ($key in $Contract.AllowedProperties) {
        if ($srcProps.ContainsKey($key) -and $null -ne $srcProps[$key]) {
            $payload[$key] = $srcProps[$key]
        }
    }
    if ($Contract.ResourceType -ceq 'Api') {
        if (-not $payload.ContainsKey('apiType') -and $srcProps.ContainsKey('type') -and $null -ne $srcProps['type']) {
            $payload['apiType'] = [string]$srcProps['type']
        }
        if ($payload.ContainsKey('apiType') -and [string]$payload['apiType'] -ine 'http') {
            return @{ Ok = $false; Status = $execStates.Blocked; Code = $codes.P0GuardBlocked }
        }
    }
    if ($Contract.ResourceType -ceq 'NamedValue' -and $payload.ContainsKey('secret') -and ($payload['secret'] -eq $true)) {
        $secret = $null
        $secRes = Invoke-ApimSecretRead -SourceResourceId $SourceServiceId -TargetResourceId $TargetServiceId -Role 'Source' -ActionId 'NamedValueListValue' -Mode 'Execute' -Identifiers $Item.Identifiers -Data ([ref]$secret) -TokenCache $TokenCache -Overrides $Overrides
        if ($secRes.Status -cne $Settings.CollectionStates.Complete) {
            return @{ Ok = $false; Status = $execStates.Failed; Code = $secRes.Code }
        }
        $payload['value'] = $secret['value']
        $secret = $null
    }
    if ($Contract.ResourceType -ceq 'Subscription') {
        foreach ($refKey in 'scope','ownerId') {
            if ($payload.ContainsKey($refKey)) {
                $payload[$refKey] = ConvertTo-TargetRelativePath -Value ([string]$payload[$refKey]) -SourceServiceId $SourceServiceId
            }
        }
        $secret = $null
        $secRes = Invoke-ApimSecretRead -SourceResourceId $SourceServiceId -TargetResourceId $TargetServiceId -Role 'Source' -ActionId 'SubscriptionListSecrets' -Mode 'Execute' -Identifiers $Item.Identifiers -Data ([ref]$secret) -TokenCache $TokenCache -Overrides $Overrides
        if ($secRes.Status -cne $Settings.CollectionStates.Complete) {
            return @{ Ok = $false; Status = $execStates.Failed; Code = $secRes.Code }
        }
        $payload['primaryKey'] = $secret['primaryKey']
        $payload['secondaryKey'] = $secret['secondaryKey']
        $secret = $null
    }
    if ($Contract.ResourceType -ceq 'ApiRelease' -and $payload.ContainsKey('apiId')) {
        $payload['apiId'] = ConvertTo-TargetRelativePath -Value ([string]$payload['apiId']) -SourceServiceId $SourceServiceId
    }
    if ($Contract.ResourceType -cin 'ServiceDiagnostic','ApiDiagnostic' -and $payload.ContainsKey('loggerId')) {
        $payload['loggerId'] = ConvertTo-TargetRelativePath -Value ([string]$payload['loggerId']) -SourceServiceId $SourceServiceId
    }
    return @{ Ok = $true; Properties = $payload }
}

function Invoke-SafeAuditRecord {
    param([hashtable] $Session, [hashtable] $Record)
    try {
        Write-ApimDiagnosticRecord -Session $Session -Record $Record
        return $true
    } catch {
        return $false
    }
}

function Get-AuditAbortResult {
    param([hashtable] $Session, [string] $Status, [string] $Code, [int] $Created, [int] $Skipped, [int] $Remaining, [AllowNull()][string] $StoppedTargetId = $null)
    Close-ApimDiagnosticSession -Session $Session -Abort
    return [pscustomobject]@{ Status = $Status; Code = $Code; Created = $Created; Skipped = $Skipped; Remaining = $Remaining; StoppedTargetId = $StoppedTargetId; SecretSafe = $true }
}

function Resolve-AuditStoppedResult {
    param(
        [hashtable] $Session,
        [string] $Status,
        [AllowNull()][string] $Code,
        [int] $Created,
        [int] $Skipped,
        [int] $Remaining,
        [object] $Events,
        [string] $FailStatus,
        [string] $AuditFailCode,
        [AllowNull()][string] $StoppedTargetId = $null,
        [AllowNull()][object] $HttpStatus = $null,
        [AllowNull()][string] $ArmErrorCode = $null
    )
    $stopRec = @{ Event = $Events.ExecutionStopped; Status = $Status }
    $finRec = @{ Event = $Events.ExecutionFinished; Status = $Status }
    if ($Code) {
        $stopRec.Code = $Code
        $finRec.Code = $Code
    }
    $auditOk = (Invoke-SafeAuditRecord -Session $Session -Record $stopRec) -and (Invoke-SafeAuditRecord -Session $Session -Record $finRec)
    if ($auditOk) {
        try {
            Close-ApimDiagnosticSession -Session $Session
            $out = [ordered]@{ Status = $Status; Code = $Code; Created = $Created; Skipped = $Skipped; Remaining = $Remaining; StoppedTargetId = $StoppedTargetId; SecretSafe = $true }
            if ($null -ne $HttpStatus) { $out['HttpStatus'] = $HttpStatus }
            if (-not [string]::IsNullOrWhiteSpace($ArmErrorCode)) { $out['ArmErrorCode'] = $ArmErrorCode }
            return [pscustomobject]$out
        } catch {
            $auditOk = $false
        }
    }
    return Get-AuditAbortResult -Session $Session -Status $FailStatus -Code $AuditFailCode -Created $Created -Skipped $Skipped -Remaining $Remaining -StoppedTargetId $StoppedTargetId
}

function Invoke-ApimMigrationExecution {
    <#
    .SYNOPSIS
        Executes an explicitly approved, preflight-verified additive M3 migration slice.
    .DESCRIPTION
        Verifies execution approval, opens required dual audit logging, runs live GET-only
        preflight checks, executes strictly additive creates in dependency order with in-memory
        secret transfer, and fail-stops without deletions or rollback on any error.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $InventoryDirectory,
        [Parameter(Mandatory)][string] $LogDirectory,
        [object] $Overrides = @{},
        [scriptblock] $OnProgress = $null
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $execStates = $settings.Execution.States
    $codes = $settings.Errors
    $events = $settings.Events
    $context = $null
    $null = Test-ApimExecutionApproval -Directory $InventoryDirectory -Context ([ref]$context) -OnProgress $OnProgress
    $total = if ($context.ContainsKey('ExecutionItems')) { @($context.ExecutionItems).Count } else { @($context.Review.Items).Count }
    $session = $null
    try {
        $session = Open-ApimDiagnosticSession -Directory $LogDirectory -Phase 'Execute' -Overrides $Overrides
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = $events.ExecutionStarted }
    } catch {
        if ($null -ne $session) { Close-ApimDiagnosticSession -Session $session -Abort }
        return [pscustomobject]@{ Status = $execStates.Failed; Code = $codes.AuditLogFailed; Created = 0; Skipped = 0; Remaining = $total; StoppedTargetId = $null; SecretSafe = $true }
    }

    $tokenCache = @{}
    try {
        if ($null -ne $OnProgress) { $OnProgress.Invoke('INFO', '[Execute] Running live preflight checks...') }
        $preflight = Invoke-ApimExecutionPreflight -Context $context -TokenCache $tokenCache -Overrides $Overrides -OnProgress $OnProgress
        $pfRecord = @{ Event = $events.PreflightFinished; Status = $preflight.Status }
        if ($preflight.Code) { $pfRecord.Code = $preflight.Code }
        if (-not (Invoke-SafeAuditRecord -Session $session -Record $pfRecord)) {
            return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created 0 -Skipped 0 -Remaining $total
        }
        if ($preflight.Status -cne 'READY') {
            return Resolve-AuditStoppedResult -Session $session -Status $execStates.Blocked -Code $preflight.Code -Created 0 -Skipped 0 -Remaining $total -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed
        }

        $catalog = Get-ApimResourceCatalog
        $writeByType = @{}
        foreach ($wc in $catalog.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
        $ordered = [Collections.Generic.List[hashtable]]::new()
        $maxOrder = 0
        foreach ($wc in $catalog.WriteContracts) {
            if ([int]$wc.Order -gt $maxOrder) { $maxOrder = [int]$wc.Order }
        }
        for ($ord = 1; $ord -le $maxOrder; $ord++) {
            $bucket = @($preflight.PlanItems | Where-Object { [int]$_.Order -eq $ord })
            if ($bucket.Count -gt 1) {
                $sorted = [Collections.Generic.SortedDictionary[string, hashtable]]::new([StringComparer]::OrdinalIgnoreCase)
                foreach ($b in $bucket) { $sorted[$b.TargetArmId] = $b }
                $bucket = @($sorted.Values)
            }
            foreach ($b in $bucket) { $ordered.Add($b) }
        }
        if ($ordered.Count -ne @($preflight.PlanItems).Count) {
            return Resolve-AuditStoppedResult -Session $session -Status $execStates.Failed -Code $codes.PreflightDrift -Created 0 -Skipped 0 -Remaining @($preflight.PlanItems).Count -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed
        }

        $created = 0
        $skipped = 0
        $processed = 0
        foreach ($item in $ordered) {
            $payloadRes = $null
            try {
                if ($null -ne $OnProgress) { $OnProgress.Invoke('INFO', "[Execute] $($item.Action) $($item.ResourceType) ($($processed + 1)/$($ordered.Count))...") }
                if ($item.Action -ceq 'SkipExisting') {
                    $processed++
                    $skipped++
                    if (-not (Invoke-SafeAuditRecord -Session $session -Record @{ Event = $events.ResourceCreated; Role = 'Target'; ResourceType = $item.ResourceType; Identity = $item.TargetArmId; Status = $execStates.Skipped })) {
                        return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -StoppedTargetId $item.TargetArmId
                    }
                    if ($null -ne $OnProgress) { $OnProgress.Invoke('DEBUG', "[Execute] Skipped existing $($item.ResourceType)") }
                    continue
                }
                $wc = $writeByType[$item.ResourceType]
                $payloadRes = Resolve-ExecutionPayload -Contract $wc -Item $item -SourceServiceId $context.SourceServiceId -TargetServiceId $context.TargetServiceId -Settings $settings -TokenCache $tokenCache -Overrides $Overrides
                if (-not $payloadRes.Ok) {
                    return Resolve-AuditStoppedResult -Session $session -Status $payloadRes.Status -Code $payloadRes.Code -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed -StoppedTargetId $item.TargetArmId
                }
                if (-not (Invoke-SafeAuditRecord -Session $session -Record @{ Event = $events.WriteStarted; Role = 'Target'; ResourceType = $item.ResourceType; Identity = $item.TargetArmId })) {
                    return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -StoppedTargetId $item.TargetArmId
                }
                $writeRes = Invoke-ApimTargetCreate -SourceResourceId $context.SourceServiceId -TargetResourceId $context.TargetServiceId -ResourceType $item.ResourceType -Identifiers $item.Identifiers -PlanItem $item -Properties $payloadRes.Properties -TokenCache $tokenCache -Overrides $Overrides
                $payloadRes.Properties = $null
                $itemRec = @{ Event = $events.ResourceCreated; Role = 'Target'; ResourceType = $item.ResourceType; Identity = $item.TargetArmId; Status = $writeRes.Status }
                if ($writeRes.Code) { $itemRec.Code = $writeRes.Code }
                if (-not (Invoke-SafeAuditRecord -Session $session -Record $itemRec)) {
                    return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -StoppedTargetId $item.TargetArmId
                }
                if ($writeRes.Status -cne $execStates.Created) {
                    $httpVal = if ($writeRes.PSObject.Properties['HttpStatus']) { $writeRes.HttpStatus } else { $null }
                    $armErrVal = if ($writeRes.PSObject.Properties['ArmErrorCode']) { $writeRes.ArmErrorCode } else { $null }
                    if ($null -ne $OnProgress) {
                        $OnProgress.Invoke('ERROR', "[Execute] $($item.ResourceType) stopped: status=$($writeRes.Status) code=$($writeRes.Code) http=$httpVal armError=$armErrVal")
                    }
                    return Resolve-AuditStoppedResult -Session $session -Status $writeRes.Status -Code $writeRes.Code -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed -StoppedTargetId $item.TargetArmId -HttpStatus $httpVal -ArmErrorCode $armErrVal
                }
                $created++
                $processed++
                if ($null -ne $OnProgress) { $OnProgress.Invoke('OK', "[Execute] Created $($item.ResourceType) ($processed/$($ordered.Count))") }
            } catch {
                if ($null -ne $payloadRes) { $payloadRes.Properties = $null }
                return Resolve-AuditStoppedResult -Session $session -Status $execStates.Failed -Code $codes.HttpFailed -Created $created -Skipped $skipped -Remaining ($ordered.Count - $processed) -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed -StoppedTargetId $item.TargetArmId
            }
        }
    } catch {
        return Resolve-AuditStoppedResult -Session $session -Status $execStates.Failed -Code $codes.PreflightDrift -Created 0 -Skipped 0 -Remaining $total -Events $events -FailStatus $execStates.Failed -AuditFailCode $codes.AuditLogFailed
    } finally {
        Clear-ApimTokenCache -TokenCache $tokenCache
    }

    if (-not (Invoke-SafeAuditRecord -Session $session -Record @{ Event = $events.ExecutionFinished; Status = $settings.CollectionStates.Complete })) {
        return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created $created -Skipped $skipped -Remaining 0
    }
    try {
        Close-ApimDiagnosticSession -Session $session
    } catch {
        return Get-AuditAbortResult -Session $session -Status $execStates.Failed -Code $codes.AuditLogFailed -Created $created -Skipped $skipped -Remaining 0
    }
    return [pscustomobject]@{ Status = $settings.CollectionStates.Complete; Code = $null; Created = $created; Skipped = $skipped; Remaining = 0; StoppedTargetId = $null; SecretSafe = $true }
}

Export-ModuleMember -Function Invoke-ApimMigrationExecution
