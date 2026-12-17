#Requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$modulePath = Join-Path $PSScriptRoot '../src/modules/Resource-Catalog.psm1'
$script:passed = 0

function Assert-CatalogCondition {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Test-CatalogCase {
    param([string]$Name, [scriptblock]$Test)
    & $Test
    $script:passed++
    Write-Output "PASS: $Name"
}

Test-CatalogCase 'PowerShell parser and isolated import' {
    $tokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$parseErrors)
    Assert-CatalogCondition ($parseErrors.Count -eq 0) 'Module parse failed.'
    Import-Module $modulePath -Force -Scope Global
    Assert-CatalogCondition (((Get-Module Resource-Catalog).ExportedFunctions.Keys -join ',') -ceq 'Get-ApimResourceCatalog') 'Unexpected exports.'
}

$catalog = Get-ApimResourceCatalog
$entries = $catalog.Resources
$byType = @{}
foreach ($entry in $entries) { $byType.Add($entry.ResourceType, $entry) }

Test-CatalogCase 'Stable version and explicit read-only method' {
    Assert-CatalogCondition ($catalog.ApiVersion -eq '2024-05-01' -and $catalog.Method -eq 'GET') 'Unexpected API contract.'
    Assert-CatalogCondition ($catalog.Pagination.Items -ceq 'value' -and $catalog.Pagination.Continuation -ceq 'nextLink') 'Invalid pagination contract.'
}

Test-CatalogCase 'Documented path shape and unique discovery paths' {
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $entries) {
        if ($entry.Discovery) {
            Assert-CatalogCondition ($seen.Add($entry.Discovery.Path)) 'Duplicate discovery path.'
            Assert-CatalogCondition ($entry.ContractStatus -eq 'Documented') 'Unexpected contract status.'
        } else {
            Assert-CatalogCondition ($entry.AssessmentOnly -and $entry.ContractStatus -eq 'Unverified' -and $null -eq $entry.Detail) 'Unknown contract is executable.'
        }
        foreach ($operation in @($entry.Discovery, $entry.Detail)) {
            if ($null -eq $operation) { continue }
            Assert-CatalogCondition ($operation.Path -cmatch '^(?:|/(?:[A-Za-z][A-Za-z0-9]*|\{[A-Za-z][A-Za-z0-9]*\})(?:/(?:[A-Za-z][A-Za-z0-9]*|\{[A-Za-z][A-Za-z0-9]*\}))*)$') 'Invalid relative path.'
            Assert-CatalogCondition ($operation.Path -notmatch '(?i)listSecrets|listValue|regenerate|https:|[?&%\\]') 'Unsafe path.'
            Assert-CatalogCondition ($operation.Documentation -cmatch '^[a-z-]+/[a-z-]+$') 'Missing documentation reference.'
        }
    }
}

Test-CatalogCase 'Parent chains and dependency identifiers' {
    foreach ($entry in $entries) {
        $node = $entry
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        while ($node.ParentType) {
            Assert-CatalogCondition ($seen.Add($node.ResourceType) -and $byType.ContainsKey($node.ParentType)) 'Missing parent or cycle.'
            $node = $byType[$node.ParentType]
        }
        Assert-CatalogCondition ($node.ResourceType -eq 'Service') 'Unexpected root.'
        foreach ($target in @($entry.ReferenceFields.Values) + @($entry.DependencyCandidates)) {
            Assert-CatalogCondition ($byType.ContainsKey($target)) 'Unknown dependency type.'
        }
    }
}

Test-CatalogCase 'Singleton, revision, explicit link and scoped workspace contracts' {
    Assert-CatalogCondition ($byType.Service.Discovery.Path -ceq '' -and $byType.Service.Discovery.Shape -eq 'Singleton') 'Invalid service lookup.'
    Assert-CatalogCondition ($byType.ApiRevision.IdentityKind -eq 'Revision' -and $catalog.IdentityFields.Revision -contains 'apiId' -and $catalog.IdentityFields.Revision -contains 'apiRevision') 'Lost revision identity.'
    Assert-CatalogCondition ($byType.OperationPolicy.Detail.Path -ceq '/apis/{apiId}/operations/{operationId}/policies/policy') 'Invalid operation policy endpoint.'
    Assert-CatalogCondition ($byType.ProductApi.IdentityKind -eq 'RelatedResource' -and $byType.ProductApiLink.ReferenceFields['properties.apiId'] -eq 'Api') 'Invalid product link.'
    Assert-CatalogCondition ($byType.WorkspaceProductApi.Discovery.Path -ceq '/workspaces/{workspaceId}/products/{productId}/apiLinks' -and $byType.WorkspaceProductApi.ReferenceFields['properties.apiId'] -eq 'WorkspaceApi') 'Invalid workspace link.'
    foreach ($entry in $entries) {
        if ($entry.Scope -eq 'Workspace' -and $entry.Discovery) {
            Assert-CatalogCondition ($entry.Discovery.Path -cmatch '^/workspaces/\{workspaceId\}/') 'Workspace scope escaped.'
        }
    }
    Assert-CatalogCondition ($null -eq $byType.WorkspaceGatewayLink.Discovery) 'Unverified endpoint exposed.'
}

Test-CatalogCase 'Sensitive metadata exclusions' {
    Assert-CatalogCondition ($catalog.UnknownFieldDisposition -eq 'Exclude') 'Unrecognized fields are not excluded.'
    foreach ($entry in $entries) {
        foreach ($field in @($entry.MetadataFields) + @($entry.ReferenceFields.Keys)) {
            foreach ($excluded in $entry.MemoryOnlyFields) {
                Assert-CatalogCondition (-not ($field -eq $excluded -or $field.StartsWith("$excluded.", [StringComparison]::OrdinalIgnoreCase) -or $excluded.StartsWith("$field.", [StringComparison]::OrdinalIgnoreCase))) 'Overlapping metadata and excluded fields.'
            }
        }
    }
    Assert-CatalogCondition ($byType.NamedValue.MemoryOnlyFields -contains 'properties.value' -and $byType.Subscription.MemoryOnlyFields -contains 'properties.primaryKey' -and $byType.Subscription.MemoryOnlyFields -contains 'properties.secondaryKey' -and $byType.Backend.MemoryOnlyFields -contains 'properties.credentials' -and $byType.OperationPolicy.MemoryOnlyFields -contains 'properties.value' -and $byType.AuthorizationServer.MemoryOnlyFields -contains 'properties.resourceOwnerPassword') 'Missing sensitive field exclusions.'
}

Test-CatalogCase 'Required fields are explicit and do not override exclusions' {
    foreach ($entry in $entries) {
        $declared = @($catalog.IdentityFields[$entry.IdentityKind]) + @($entry.MetadataFields) + @($entry.ReferenceFields.Keys) + @($entry.MemoryOnlyFields)
        foreach ($field in $entry.RequiredFields) {
            Assert-CatalogCondition ($declared -contains $field) 'Required field lacks a disposition.'
        }
    }
    Assert-CatalogCondition ($byType.ProductApiLink.RequiredFields -contains 'properties.apiId' -and $byType.NamedValue.RequiredFields -contains 'properties.displayName' -and $byType.ApiPolicy.RequiredFields -contains 'properties.value' -and $byType.ApiPolicy.MetadataFields -notcontains 'properties.value') 'Required field disposition is inconsistent.'
}

Test-CatalogCase 'Documented SKU features and unknown evidence' {
    Assert-CatalogCondition ($catalog.Features.Workspaces.SupportedSkus -contains 'StandardV2' -and $catalog.Features.Workspaces.UnsupportedSkus -contains 'Developer') 'Incorrect workspace feature evidence.'
    Assert-CatalogCondition ($catalog.Features.SelfHostedGateway.SupportedSkus -contains 'Developer' -and $catalog.Features.SelfHostedGateway.UnsupportedSkus -contains 'StandardV2') 'Incorrect self-hosted gateway feature evidence.'
    Assert-CatalogCondition ($catalog.Features.UnknownSkuDisposition -eq 'Unknown') 'Unknown SKU must remain unknown.'
}

Test-CatalogCase 'Independent catalog instances' {
    $first = Get-ApimResourceCatalog
    $first.Resources[0].ResourceType = 'SyntheticMutation'
    $first.Features.Workspaces.SupportedSkus[0] = 'SyntheticMutation'
    $second = Get-ApimResourceCatalog
    Assert-CatalogCondition ($second.Resources[0].ResourceType -eq 'Service' -and $second.Features.Workspaces.SupportedSkus -notcontains 'SyntheticMutation') 'Catalog instances share mutable data.'
}

Write-Output "Catalog smoke tests passed: $script:passed"
