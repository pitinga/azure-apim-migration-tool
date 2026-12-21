#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Capabilities.psm1" -Force -ErrorAction Stop
    Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force -ErrorAction Stop
    function Get-SyntheticSide {
        param([string] $Sku)
        $side = @{Collections=@{};Resources=@{};RelationshipState='COMPLETE'}
        foreach ($entry in (Get-ApimResourceCatalog).Resources) {
            $side.Collections[$entry.ResourceType] = @{State='COMPLETE';Completeness=$true;ItemCount=0;PageCount=1}
            $side.Resources[$entry.ResourceType] = @()
        }
        $side.Resources.Service = @(@{Metadata=@{'sku.name'=$Sku}})
        $side.Collections.Service.ItemCount = 1
        return $side
    }
}
Describe 'Documented and observed capability evidence' {
    BeforeEach {
        $script:left = Get-SyntheticSide 'Developer'
        $script:right = Get-SyntheticSide 'StandardV2'
    }
    It 'flags a used feature missing from the destination tier without granting writes' {
        $left.Resources.Gateway = @(@{LocalId='SyntheticCanary'})
        $left.Collections.Gateway.ItemCount = 1
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Capabilities.Features.SelfHostedGateway | Should -Be SUPPORTED
        $result.Target.Capabilities.Features.SelfHostedGateway | Should -Be UNSUPPORTED
        $result.Comparison.Issues.Code | Should -Contain TARGET_FEATURE_UNSUPPORTED
        $result.Comparison.WriteSupport | Should -Be UNKNOWN
        ($result | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary'
    }

    It 'keeps the managed gateway independent from the self-hosted gateway list' {
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $caps = $result.Target.Capabilities
        $caps.ManagedGateway.Documented | Should -Be SUPPORTED
        $caps.ManagedGateway.Observed | Should -Be UNKNOWN
        $caps.Collections.Gateway.Presence | Should -Be EMPTY
        $caps.Collections.Gateway.Documented | Should -Be UNSUPPORTED
        $result.Comparison.Issues.Count | Should -Be 0
    }

    It 'preserves <_> without converting it into tier evidence' -ForEach 'DENIED','NOT_FOUND','PARTIAL','ERROR','NOT_IMPLEMENTED','UNKNOWN' {
        $right.Collections.Workspace.State = $_
        $right.Collections.Workspace.Completeness = $false
        $right.Collections.Workspace.ItemCount = $null
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $read = $result.Target.Capabilities.Collections.Workspace
        $read.ReadState | Should -BeExactly $_
        $read.Presence | Should -Be UNKNOWN
        $read.Count | Should -BeNullOrEmpty
        $read.Documented | Should -Be SUPPORTED
        if ($_ -eq 'NOT_IMPLEMENTED') {
            $result.Target.Issues.Code | Should -Not -Contain INCOMPLETE_COLLECTION
        } else {
            $result.Target.Issues.Code | Should -Contain INCOMPLETE_COLLECTION
        }
        $result.Comparison.HasGaps | Should -BeTrue
    }

    It 'keeps an unexpected SKU unknown and out of the evidence object' {
        $left.Resources.PolicyFragment = @(@{})
        $left.Collections.PolicyFragment.ItemCount = 1
        $right.Resources.Service[0].Metadata['sku.name'] = 'SyntheticCanary'
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Target.Capabilities.Sku | Should -Be UNKNOWN
        $result.Target.Capabilities.Features.Policies | Should -Be UNKNOWN
        $result.Target.Issues.Code | Should -Contain UNKNOWN_SKU
        $result.Comparison.Issues.Code | Should -Contain TARGET_FEATURE_UNKNOWN
        $result.Comparison.Limits.Product.State | Should -Be UNKNOWN
        ($result | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary'
    }

    It 'ignores stale metadata after a failed service read' {
        $left.Collections.Service.State = 'DENIED'
        $left.Collections.Service.Completeness = $false
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Capabilities.Sku | Should -Be UNKNOWN
        $result.Source.Capabilities.Features.SelfHostedGateway | Should -Be UNKNOWN
    }

    It 'keeps explicit workspace conflicts and the original GET outcome' {
        $left.Resources.Workspace = @(@{})
        $left.Collections.Workspace.ItemCount = 1
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Issues.Code | Should -Contain EVIDENCE_CONFLICT
        $result.Source.Capabilities.Collections.Workspace.Presence | Should -Be PRESENT
        $result.Source.Capabilities.Collections.Workspace.ReadState | Should -Be COMPLETE
        $left.Collections.Workspace.State | Should -Be COMPLETE
    }

    It 'reports missing feature evidence on a populated resource' {
        $left.Resources.Api = @(@{})
        $left.Collections.Api.ItemCount = 1
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Capabilities.Collections.Api.Documented | Should -Be UNKNOWN
        $result.Source.Issues.Code | Should -Contain NO_FEATURE_EVIDENCE
        $result.Comparison.HasGaps | Should -BeFalse
    }

    It 'distinguishes a skipped child query from a completed empty list' {
        $left.Collections.Operation.PageCount = 0
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Capabilities.Collections.Operation.Presence | Should -Be NO_PARENT
        $result.Source.Capabilities.Collections.Api.Presence | Should -Be EMPTY
    }

    It 'does not count a mismatched projected array' {
        $left.Collections.Product.ItemCount = 2
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Source.Capabilities.Collections.Product.Presence | Should -Be UNKNOWN
        $result.Comparison.Limits.Product.AdditiveEstimate | Should -BeNullOrEmpty
        $result.Comparison.Limits.Product.State | Should -Be UNKNOWN
        $result.Comparison.Issues.Code | Should -Contain LIMIT_UNKNOWN
    }

    It 'assesses <Sku> without mixing gateway tiers' -ForEach @(
        @{Sku='Consumption';Ops=3000;Gateway=$null}
        @{Sku='Developer';Ops=3000;Gateway=5}
        @{Sku='Basic';Ops=10000;Gateway=$null}
        @{Sku='BasicV2';Ops=10000;Gateway=$null}
        @{Sku='Standard';Ops=50000;Gateway=$null}
        @{Sku='StandardV2';Ops=50000;Gateway=$null}
        @{Sku='Premium';Ops=75000;Gateway=100}
        @{Sku='PremiumV2';Ops=75000;Gateway=$null}
    ) {
        $right.Resources.Service[0].Metadata['sku.name'] = $Sku.ToLowerInvariant()
        $caps = (Get-ApimCapabilityAssessment -Source $left -Target $right).Target.Capabilities
        $caps.Sku | Should -BeExactly $Sku
        $caps.Features.Count | Should -Be 5
        $caps.Collections.psbase.Count | Should -Be 76
        $caps.PublishedLimits.Operation | Should -Be $Ops
        $caps.PublishedLimits.Gateway | Should -Be $Gateway
        $caps.Sources.Limits | Should -Match '/service-limits$'
        $caps.ApiVersion | Should -Be '2024-05-01'
        $caps.EffectiveQuota | Should -Be UNKNOWN
    }

    It 'distinguishes additive scenario <Expected> from actual quota' -ForEach @(
        @{Existing=498;Expected='BELOW';Reason=$null}
        @{Existing=499;Expected='AT';Reason='PUBLISHED_LIMIT_REACHED'}
        @{Existing=500;Expected='ABOVE';Reason='PUBLISHED_LIMIT_EXCEEDED'}
    ) {
        $left.Resources.Product = @(@{})
        $left.Collections.Product.ItemCount = 1
        $right.Resources.Product = @(@{}) * $Existing
        $right.Collections.Product.ItemCount = $Existing
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $row = $result.Comparison.Limits.Product
        $row.State | Should -Be $Expected
        $row.AdditiveEstimate | Should -Be ($Existing + 1)
        if ($Reason) { $result.Comparison.Issues.Code | Should -Contain $Reason }
        else { $result.Comparison.Issues.Count | Should -Be 0 }
    }

    It 'marks service-only totals with a workspace coverage gap' {
        $right.Resources.Workspace = @(@{})
        $right.Collections.Workspace.ItemCount = 1
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Comparison.LimitScope | Should -Be SERVICE_ONLY
        $result.Comparison.WorkspaceCoverageGap | Should -BeTrue
        $result.Comparison.Issues.Code | Should -Contain WORKSPACE_COVERAGE_UNKNOWN
        $result.Comparison.HasGaps | Should -BeTrue
    }

    It 'does not treat a denied source gateway read as a target incompatibility' {
        $left.Collections.Gateway.State = 'DENIED'
        $left.Collections.Gateway.Completeness = $false
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Comparison.Issues.Code | Should -Not -Contain TARGET_FEATURE_UNSUPPORTED
        $result.Comparison.HasGaps | Should -BeTrue
    }

    It 'preserves unknown limits for Consumption users and subscriptions' {
        $right.Resources.Service[0].Metadata['sku.name'] = 'Consumption'
        $result = Get-ApimCapabilityAssessment -Source $left -Target $right
        $result.Comparison.Limits.User.State | Should -Be UNKNOWN
        $result.Comparison.Limits.Subscription.PublishedLimit | Should -BeNullOrEmpty
    }
}
