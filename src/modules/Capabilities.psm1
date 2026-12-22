#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-CollectionEvidence {
    param($Side, $Type, $States)
    $result = [ordered]@{ReadState=$States.Unknown; Presence=$States.Unknown; Count=$null}
    $summary = $Side.Collections[$Type]
    if ($null -eq $summary) { return $result }
    if ($summary.State -cin $States.Values) { $result.ReadState = $summary.State }
    if ($summary.State -cne $States.Complete -or $summary.Completeness -isnot [bool] -or
        -not $summary.Completeness) { return $result }
    $items = $Side.Resources[$Type]
    $count = $summary.ItemCount
    if ($items -isnot [array] -or ($count -isnot [int] -and $count -isnot [long]) -or
        $count -ne $items.Count -or ($count -gt 0 -and $summary.PageCount -lt 1)) { return $result }
    $result.Count = $count
    $result.Presence = if ($count) { 'PRESENT' } elseif ($summary.PageCount -eq 0) { 'NO_PARENT' } else { 'EMPTY' }
    return $result
}

function Get-SideCapability {
    param($Side, $Catalog, $Config)
    $states = $Config.CollectionStates
    $codes = $Config.CapabilityIssues
    $evidence = $Catalog.TierEvidence
    $issues = [Collections.Generic.List[object]]::new()
    $sku = $null
    $service = Get-CollectionEvidence -Side $Side -Type Service -States $states
    if ($service.Count -eq 1) {
        $raw = $Side.Resources.Service[0].Metadata['sku.name']
        foreach ($known in $evidence.SkuFamilies.psbase.Keys) {
            if ($raw -is [string] -and [string]::Equals($known,$raw,[StringComparison]::OrdinalIgnoreCase)) {
                $sku = $known
                break
            }
        }
    }
    if (-not $sku) { $issues.Add(@{Code=$codes.UnknownSku;ResourceType='Service'}) }
    $features = [ordered]@{}
    $collections = [ordered]@{}
    foreach ($entry in $Catalog.Resources) {
        $type = $entry.ResourceType
        $feature = $entry.Feature
        $observation = Get-CollectionEvidence -Side $Side -Type $type -States $states
        $observation.Feature = $feature
        $observation.Documented = $states.Unknown
        if ($feature) {
            $rule = $Catalog.Features[$feature]
            $supported = $sku -and $sku -cin $rule.SupportedSkus
            $unsupported = $sku -and $sku -cin $rule.UnsupportedSkus
            if ($supported -xor $unsupported) {
                $observation.Documented = if ($supported) { 'SUPPORTED' } else { $states.Unsupported }
            }
            $features[$feature] = $observation.Documented
        }
        if ($null -eq $observation.Count) {
            if ($observation.ReadState -cne $states.NotImplemented) {
                $issues.Add(@{Code=$codes.Incomplete;ResourceType=$type})
            }
        } elseif ($observation.Count -gt 0) {
            if ($observation.Documented -eq $states.Unsupported) {
                $issues.Add(@{Code=$codes.Conflict;ResourceType=$type})
            } elseif (-not $feature -and $type -ne 'Service') {
                $issues.Add(@{Code=$codes.Unmapped;ResourceType=$type})
            }
        }
        $collections[$type] = $observation
    }
    if ($Side.RelationshipState -ne $states.Complete) { $issues.Add(@{Code=$codes.Relationships}) }
    $limits = [ordered]@{}
    foreach ($type in $evidence.PublishedLimits.psbase.Keys) {
        $limits[$type] = $null
        if (-not $sku) { continue }
        # The gateway row applies only to classic Premium and Developer.
        $column = if ($type -eq 'Gateway') { $sku } else { $evidence.SkuFamilies[$sku] }
        $limits[$type] = $evidence.PublishedLimits[$type][$column]
    }
    $capabilities = [ordered]@{
        Version=$evidence.Version; Reviewed=$evidence.Reviewed
        CatalogVersion=$Catalog.CatalogVersion; ApiVersion=$Catalog.ApiVersion
        Sources=@{Features=$Catalog.Features.Source;Gateways=$Catalog.Features.GatewaySource;Limits=$evidence.LimitsSource}
        Sku=if ($sku) { $sku } else { $states.Unknown }
        Features=$features; Collections=$collections; PublishedLimits=$limits
        ManagedGateway=@{Documented=if ($sku) { 'SUPPORTED' } else { $states.Unknown };Observed=$states.Unknown}
        EffectiveQuota=$states.Unknown; WriteSupport=$states.Unknown
    }
    return @{Capabilities=$capabilities;Issues=$issues.ToArray()}
}

function Compare-TierEvidence {
    param($Left, $Right, $Config)
    $codes = $Config.CapabilityIssues
    $states = $Config.CollectionStates
    $issues = [Collections.Generic.List[object]]::new()
    $limits = [ordered]@{}
    foreach ($type in $Left.Collections.psbase.Keys) {
        $origin = $Left.Collections[$type]
        if ($origin.Presence -ne 'PRESENT' -or -not $origin.Feature) { continue }
        $support = $Right.Collections[$type].Documented
        if ($support -eq $states.Unsupported) {
            $issues.Add(@{Code=$codes.TargetUnsupported;ResourceType=$type;Feature=$origin.Feature})
        } elseif ($support -eq $states.Unknown) {
            $issues.Add(@{Code=$codes.TargetUnknown;ResourceType=$type;Feature=$origin.Feature})
        }
    }
    $workspaceGap = $Left.Collections.Workspace.Presence -ne 'EMPTY' -or
        $Right.Collections.Workspace.Presence -ne 'EMPTY'
    if ($workspaceGap) { $issues.Add(@{Code=$codes.WorkspaceCoverage;ResourceType='Workspace'}) }
    foreach ($type in $Right.PublishedLimits.psbase.Keys) {
        $sourceCount = $Left.Collections[$type].Count
        $targetCount = $Right.Collections[$type].Count
        $limit = $Right.PublishedLimits[$type]
        $estimate = $null
        $state = $states.Unknown
        if ($null -ne $sourceCount -and $null -ne $targetCount) {
            $estimate = [long]$sourceCount + $targetCount
            if ($null -ne $limit) {
                $state = if ($estimate -gt $limit) { 'ABOVE' } elseif ($estimate -eq $limit) { 'AT' } else { 'BELOW' }
            }
        }
        $limits[$type] = @{AdditiveEstimate=$estimate;PublishedLimit=$limit;State=$state}
        $reason = switch ($state) {
            'ABOVE' { $codes.LimitExceeded }
            'AT' { $codes.LimitReached }
            'UNKNOWN' { if ($sourceCount -ne 0) { $codes.LimitUnknown } }
        }
        if ($reason) { $issues.Add(@{Code=$reason;ResourceType=$type}) }
    }
    return [ordered]@{
        Limits=$limits; LimitScope='SERVICE_ONLY'; WorkspaceCoverageGap=$workspaceGap
        Issues=$issues.ToArray(); WriteSupport=$states.Unknown
    }
}

function Get-ApimCapabilityAssessment {
    <#
    .SYNOPSIS
        Compares two private inventory projections without accessing Azure.
    .DESCRIPTION
        Published SKU features and limits are separate from collection evidence.
        A read never grants write support. Keep all returned counts private.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)] $Source, [Parameter(Mandatory)] $Target)
    $catalog = Get-ApimResourceCatalog
    $config = Get-ApimConfiguration
    $left = Get-SideCapability -Side $Source -Catalog $catalog -Config $config
    $right = Get-SideCapability -Side $Target -Catalog $catalog -Config $config
    $comparison = Compare-TierEvidence -Left $left.Capabilities -Right $right.Capabilities -Config $config
    $blockingLeft = @($left.Issues | Where-Object { $_.Code -cne $config.CapabilityIssues.Unmapped })
    $blockingRight = @($right.Issues | Where-Object { $_.Code -cne $config.CapabilityIssues.Unmapped })
    $comparison.HasGaps = ($blockingLeft.Count + $blockingRight.Count + $comparison.Issues.Count) -gt 0
    return @{Source=$left; Target=$right; Comparison=$comparison}
}

Export-ModuleMember -Function Get-ApimCapabilityAssessment
