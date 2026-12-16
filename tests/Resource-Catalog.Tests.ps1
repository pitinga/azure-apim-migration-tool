#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '../src/modules/Resource-Catalog.psm1'
    Import-Module $modulePath -Force -ErrorAction Stop
    $catalog = Get-ApimResourceCatalog
    $entries = $catalog.Resources
    $byType = @{}
    foreach ($entry in $entries) { $byType.Add($entry.ResourceType, $entry) }
}

Describe 'Read-only APIM resource catalog' {
    It 'exports only its catalog function' {
        (Get-Module Resource-Catalog).ExportedFunctions.Keys | Should -Be 'Get-ApimResourceCatalog'
    }

    It 'pins the stable version and GET method once' {
        $catalog.ApiVersion | Should -Be '2024-05-01'
        $catalog.Method | Should -Be 'GET'
        $catalog.Pagination.Items | Should -Be 'value'
        $catalog.Pagination.Continuation | Should -Be 'nextLink'
    }

    It 'preserves the documented v1 catalog snapshot and unique discovery paths' {
        $entries.Count | Should -Be 76
        @($entries | Where-Object { $null -ne $_.Discovery }).Count | Should -Be 75
        @($entries | Where-Object { $null -ne $_.Detail }).Count | Should -Be 54
        @($entries | Where-Object { $_.AssessmentOnly }).Count | Should -Be 30
        @($entries.ResourceType | Sort-Object -Unique).Count | Should -Be $entries.Count
        $paths = @($entries | Where-Object { $null -ne $_.Discovery } | ForEach-Object { $_.Discovery.Path })
        @($paths | Sort-Object -Unique).Count | Should -Be $paths.Count
    }

    It 'models the service GET as a singleton with no parent' {
        $byType.Service.Discovery.Path | Should -Be ''
        $byType.Service.Discovery.Shape | Should -Be 'Singleton'
        $byType.Service.ParentType | Should -BeNullOrEmpty
    }

    It 'uses only relative documented paths without secret actions or preview versions' {
        foreach ($entry in $entries) {
            foreach ($operation in @($entry.Discovery, $entry.Detail)) {
                if ($null -eq $operation) { continue }
                $operation.Path | Should -Match '^(?:|/(?:[A-Za-z][A-Za-z0-9]*|\{[A-Za-z][A-Za-z0-9]*\})(?:/(?:[A-Za-z][A-Za-z0-9]*|\{[A-Za-z][A-Za-z0-9]*\}))*)$'
                $operation.Path | Should -Not -Match '(?i)listSecrets|listValue|regenerate|https:|[?&%\\]'
                $operation.Documentation | Should -Match '^[a-z-]+/[a-z-]+$'
            }
        }
    }

    It 'uses a paged discovery shape for collections and singleton detail operations' {
        foreach ($entry in $entries) {
            if ($null -ne $entry.Discovery) {
                $expectedShape = if ($entry.ResourceType -eq 'Service') { 'Singleton' } else { 'PagedCollection' }
                $entry.Discovery.Shape | Should -BeExactly $expectedShape
                $entry.ContractStatus | Should -BeExactly 'Documented'
            } else {
                $entry.ContractStatus | Should -BeExactly 'Unverified'
                $entry.AssessmentOnly | Should -BeTrue
                $entry.Detail | Should -BeNullOrEmpty
            }
            if ($null -ne $entry.Detail) {
                $entry.Detail.Shape | Should -BeExactly 'Singleton'
            }
        }
    }

    It 'keeps revision metadata separate from ARM resource identities' {
        $byType.ApiRevision.IdentityKind | Should -Be 'Revision'
        $catalog.IdentityFields.Revision | Should -Contain 'apiId'
        $catalog.IdentityFields.Revision | Should -Contain 'apiRevision'
        $byType.ApiRevision.Discovery.Path | Should -Be '/apis/{apiId}/revisions'
        $byType.ApiRevision.Detail | Should -BeNullOrEmpty
    }

    It 'models singleton policy detail without a guessed policy ID' {
        $byType.OperationPolicy.Detail.Path | Should -Be '/apis/{apiId}/operations/{operationId}/policies/policy'
        $byType.OperationPolicy.MemoryOnlyFields | Should -Contain 'properties.value'
    }

    It 'separates related-resource views from link resources' {
        $byType.ProductApi.IdentityKind | Should -Be 'RelatedResource'
        $byType.ProductApiLink.IdentityKind | Should -Be 'ArmResource'
        $byType.ProductApiLink.ReferenceFields['properties.apiId'] | Should -Be 'Api'
        $byType.WorkspaceProductApi.Discovery.Path | Should -Be '/workspaces/{workspaceId}/products/{productId}/apiLinks'
        $byType.WorkspaceProductApi.ReferenceFields['properties.apiId'] | Should -Be 'WorkspaceApi'
    }

    It 'keeps every workspace operation scoped and requires descendant assessment' {
        foreach ($entry in $entries) {
            if ($entry.Scope -eq 'Workspace') {
                $entry.AssessmentOnly | Should -BeTrue
                $entry.Feature | Should -BeExactly 'Workspaces'
            }
            foreach ($operation in @($entry.Discovery, $entry.Detail)) {
                if ($null -eq $operation) { continue }
                if ($entry.Scope -eq 'Workspace') {
                    $operation.Path | Should -Match '^/workspaces/\{workspaceId\}/'
                } elseif ($entry.ResourceType -ne 'Workspace') {
                    $operation.Path | Should -Not -Match '\{workspaceId\}'
                }
            }
        }
        $byType.Workspace.Discovery.Path | Should -BeExactly '/workspaces'
        $byType.Workspace.Detail.Path | Should -BeExactly '/workspaces/{workspaceId}'
        $byType.WorkspaceApiPolicy.ParentType | Should -Be 'WorkspaceApi'
        $byType.WorkspaceApiTag.ParentType | Should -Be 'WorkspaceTag'
    }

    It 'leaves unknown workspace gateway association without an executable endpoint' {
        $byType.WorkspaceGatewayLink.ContractStatus | Should -Be 'Unverified'
        $byType.WorkspaceGatewayLink.Discovery | Should -BeNullOrEmpty
        $byType.WorkspaceGatewayLink.Detail | Should -BeNullOrEmpty
    }

    It 'keeps secret-bearing fields outside permitted metadata paths' {
        $catalog.UnknownFieldDisposition | Should -Be 'Exclude'
        foreach ($entry in $entries) {
            foreach ($field in $entry.MemoryOnlyFields) {
                foreach ($allowed in @($entry.MetadataFields) + @($entry.ReferenceFields.Keys)) {
                    ($allowed -eq $field -or $allowed.StartsWith("$field.", [StringComparison]::OrdinalIgnoreCase) -or $field.StartsWith("$allowed.", [StringComparison]::OrdinalIgnoreCase)) | Should -BeFalse
                }
            }
        }
        $byType.NamedValue.MemoryOnlyFields | Should -Contain 'properties.value'
        $byType.Subscription.MemoryOnlyFields | Should -Contain 'properties.primaryKey'
        $byType.Subscription.MemoryOnlyFields | Should -Contain 'properties.secondaryKey'
        $byType.Backend.MemoryOnlyFields | Should -Contain 'properties.credentials'
        $byType.AuthorizationServer.MemoryOnlyFields | Should -Contain 'properties.resourceOwnerPassword'
        $byType.PolicyFragment.MemoryOnlyFields | Should -Contain 'properties.value'
        $byType.WorkspacePolicyFragment.MemoryOnlyFields | Should -Contain 'properties.value'
    }

    It 'declares required fields without allowing sensitive values into metadata' {
        foreach ($entry in $entries) {
            $declared = @($catalog.IdentityFields[$entry.IdentityKind]) + @($entry.MetadataFields) + @($entry.ReferenceFields.Keys) + @($entry.MemoryOnlyFields)
            foreach ($field in $entry.RequiredFields) {
                $declared | Should -Contain $field
            }
        }
        $byType.Service.RequiredFields | Should -Contain 'sku.name'
        $byType.Subscription.RequiredFields | Should -Contain 'properties.scope'
        $byType.ProductApiLink.RequiredFields | Should -Contain 'properties.apiId'
        $byType.ApiPolicy.RequiredFields | Should -Contain 'properties.value'
        $byType.ApiPolicy.MetadataFields | Should -Not -Contain 'properties.value'
    }

    It 'only references known resource types and has an acyclic service-rooted hierarchy' {
        foreach ($entry in $entries) {
            $catalog.IdentityFields.ContainsKey($entry.IdentityKind) | Should -BeTrue
            foreach ($target in @($entry.ReferenceFields.Values) + @($entry.DependencyCandidates)) {
                $byType.ContainsKey($target) | Should -BeTrue
            }
            $node = $entry
            $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            while ($node.ParentType) {
                $seen.Add($node.ResourceType) | Should -BeTrue
                $byType.ContainsKey($node.ParentType) | Should -BeTrue
                $node = $byType[$node.ParentType]
            }
            $node.ResourceType | Should -BeExactly 'Service'
        }
    }

    It 'keeps related-resource identity targets consistent with the documented associations' {
        $expectedRelations = @{
            GroupMember = 'User'
            ProductApi = 'Api'
            ProductGroup = 'Group'
            ApiTag = 'Tag'
            ProductTag = 'Tag'
            OperationTag = 'Tag'
            GatewayApi = 'Api'
            WorkspaceGroupMember = 'User'
        }
        foreach ($entry in $entries) {
            if ($expectedRelations.ContainsKey($entry.ResourceType)) {
                $entry.IdentityKind | Should -BeExactly 'RelatedResource'
                $entry.RelatedResourceType | Should -BeExactly $expectedRelations[$entry.ResourceType]
            } else {
                $entry.IdentityKind | Should -Not -Be 'RelatedResource'
                $entry.RelatedResourceType | Should -BeNullOrEmpty
            }
        }
    }

    It 'records documented features without inferring operation support' {
        $catalog.Features.Workspaces.SupportedSkus | Should -Contain 'StandardV2'
        $catalog.Features.Workspaces.UnsupportedSkus | Should -Contain 'Developer'
        $catalog.Features.SelfHostedGateway.SupportedSkus | Should -Contain 'Developer'
        $catalog.Features.SelfHostedGateway.UnsupportedSkus | Should -Contain 'StandardV2'
        $catalog.Features.UnknownSkuDisposition | Should -Be 'Unknown'
    }

    It 'partitions supported SKUs without contradictions and references known feature evidence' {
        $knownSkus = @('Consumption', 'Developer', 'Basic', 'BasicV2', 'Standard', 'StandardV2', 'Premium', 'PremiumV2')
        $featureNames = @('Workspaces', 'SelfHostedGateway', 'CredentialManager', 'ExternalCache', 'Policies')
        foreach ($name in $featureNames) {
            $feature = $catalog.Features[$name]
            $partition = @($feature.SupportedSkus) + @($feature.UnsupportedSkus)
            $partition.Count | Should -Be $knownSkus.Count
            @($partition | Sort-Object -Unique).Count | Should -Be $knownSkus.Count
            foreach ($sku in $knownSkus) {
                $partition | Should -Contain $sku
            }
            foreach ($sku in $feature.SupportedSkus) {
                $feature.UnsupportedSkus | Should -Not -Contain $sku
            }
        }
        foreach ($entry in $entries) {
            if ($null -ne $entry.Feature) {
                $featureNames | Should -Contain $entry.Feature
            }
        }
    }

    It 'tracks all known workspace and gateway roots without assuming feature access' {
        $byType.Workspace.AssessmentOnly | Should -BeFalse
        $byType.Gateway.AssessmentOnly | Should -BeFalse
        $byType.WorkspaceApi.AssessmentOnly | Should -BeTrue
        $byType.Workspace.Feature | Should -Be 'Workspaces'
        $byType.Gateway.Feature | Should -Be 'SelfHostedGateway'
    }

    It 'keeps the production catalog a pure data module without external commands' {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$parseErrors)
        $parseErrors.Count | Should -Be 0
        $allowedCommands = @('Set-StrictMode', 'ConvertFrom-Json', 'Export-ModuleMember')
        $commands = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($command in $commands) {
            $allowedCommands | Should -Contain $command.GetCommandName()
        }
        # Member invocation would permit unreviewed .NET calls in this data-only module.
        $memberCalls = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
        $memberCalls.Count | Should -Be 0
    }

    It 'returns independent values on every call' {
        $first = Get-ApimResourceCatalog
        $first.Resources[0].ResourceType = 'SyntheticMutation'
        $first.Features.Workspaces.SupportedSkus[0] = 'SyntheticMutation'
        $second = Get-ApimResourceCatalog
        $second.Resources[0].ResourceType | Should -Be 'Service'
        $second.Features.Workspaces.SupportedSkus | Should -Not -Contain 'SyntheticMutation'
    }
}
