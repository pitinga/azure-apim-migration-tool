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

    It 'contains unique resource types and discovery paths' {
        $entries.Count | Should -BeGreaterThan 40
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

    It 'keeps workspace descendants scoped to their workspace' {
        foreach ($entry in @($entries | Where-Object { $_.Scope -eq 'Workspace' })) {
            if ($null -ne $entry.Discovery) {
                $entry.Discovery.Path | Should -Match '^/workspaces/\{workspaceId\}/'
            }
        }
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
                $entry.MetadataFields | Should -Not -Contain $field
                $entry.ReferenceFields.Keys | Should -Not -Contain $field
            }
        }
        $byType.NamedValue.MemoryOnlyFields | Should -Contain 'properties.value'
        $byType.Subscription.MemoryOnlyFields | Should -Contain 'properties.primaryKey'
        $byType.Subscription.MemoryOnlyFields | Should -Contain 'properties.secondaryKey'
        $byType.Backend.MemoryOnlyFields | Should -Contain 'properties.credentials'
        $byType.AuthorizationServer.MemoryOnlyFields | Should -Contain 'properties.resourceOwnerPassword'
    }

    It 'declares required fields without allowing sensitive values into metadata' {
        $byType.Service.RequiredFields | Should -Contain 'sku.name'
        $byType.Subscription.RequiredFields | Should -Contain 'properties.scope'
        $byType.ProductApiLink.RequiredFields | Should -Contain 'properties.apiId'
        $byType.ApiPolicy.RequiredFields | Should -Contain 'properties.value'
        $byType.ApiPolicy.MetadataFields | Should -Not -Contain 'properties.value'
    }

    It 'only references known resource types and declares all parents' {
        foreach ($entry in $entries) {
            if ($entry.ParentType) { $byType.ContainsKey($entry.ParentType) | Should -BeTrue }
            foreach ($target in $entry.ReferenceFields.Values) {
                $byType.ContainsKey($target) | Should -BeTrue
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

    It 'tracks all known workspace and gateway roots without assuming feature access' {
        $byType.Workspace.AssessmentOnly | Should -BeFalse
        $byType.Gateway.AssessmentOnly | Should -BeFalse
        $byType.WorkspaceApi.AssessmentOnly | Should -BeTrue
        $byType.Workspace.Feature | Should -Be 'Workspaces'
        $byType.Gateway.Feature | Should -Be 'SelfHostedGateway'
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
