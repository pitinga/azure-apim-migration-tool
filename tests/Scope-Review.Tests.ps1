#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Selection-Scope.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force
    function Get-SyntheticScope {
        param([string] $Base)
        $body = @{serviceIdentity=$Base;resources=@{};collections=@{};relationships=@()}
        foreach ($entry in (Get-ApimResourceCatalog).Resources) {
            $body.collections[$entry.ResourceType]=@{State='COMPLETE'}
        }
        $body.collections.WorkspaceApi.State='NOT_IMPLEMENTED'
        $body.collections.OperationPolicy.State='DENIED'
        $fixtures = @(
            @('Service','',$null,@{}),
            @('Api','/apis/a','',@{'properties.subscriptionRequired'=$true}),
            @('Api','/apis/b','',@{'properties.subscriptionRequired'=$false}),
            @('ApiRevision','/apis/a;rev=1','/apis/a',@{isCurrent=$false}),
            @('Operation','/apis/a/operations/read','/apis/a',@{}),
            @('Operation','/apis/a;rev=1/operations/read','/apis/a;rev=1',@{}),
            @('ApiSchema','/apis/a/schemas/demo','/apis/a',@{}),
            @('ApiPolicy','/apis/a/policies/policy','/apis/a',@{}),
            @('ServicePolicy','/policies/policy','',@{}),
            @('Product','/products/p','',@{'properties.subscriptionRequired'=$false}),
            @('Product','/products/q','',@{}),
            @('ProductPolicy','/products/p/policies/policy','/products/p',@{}),
            @('Group','/groups/g','',@{'properties.type'='custom'}),
            @('Group','/groups/system','',@{'properties.type'='system'}),
            @('User','/users/u','',@{}),
            @('Subscription','/subscriptions/direct','',@{'properties.scope'='/apis/a'}),
            @('Subscription','/subscriptions/all','',@{'properties.scope'='/apis'}),
            @('ProductApi','/apis/a','/products/p',@{}),
            @('ProductApiLink','/products/p/apiLinks/a','/products/p',@{}),
            @('ProductGroupLink','/products/p/groupLinks/g','/products/p',@{}),
            @('ProductApiLink','/products/p/apiLinks/orphan','/products/p',@{}),
            @('ProductGroup','/groups/g','/products/p',@{}),
            @('GroupMember','/users/u','/groups/g',@{}),
            @('Tag','/tags/t','',@{}),
            @('ApiTag','/tags/t','/apis/a',@{}),
            @('TagApiLink','/tags/t/apiLinks/b','/tags/t',@{}),
            @('GraphQLResolver','/apis/a/resolvers/r','/apis/a',@{}),
            @('GraphQLResolverPolicy','/apis/a/resolvers/r/policies/policy','/apis/a/resolvers/r',@{}),
            @('PolicyFragment','/policyFragments/f','',@{}),
            @('Workspace','/workspaces/w','',@{}),
            @('CredentialAccessPolicy','/credentialProviders/c/credentials/c/accessPolicies/p','/credentialProviders/c/credentials/c',@{})
        )
        foreach ($fixture in $fixtures) {
            $type,$suffix,$parent,$metadata = $fixture
            if (-not $body.resources.Contains($type)) { $body.resources[$type]=@() }
            $refs = switch ($suffix) {
                '/products/p/apiLinks/a' { @{'properties.apiId'='/apis/a'} }
                '/products/p/groupLinks/g' { @{'properties.groupId'="$Base/groups/other"} }
                '/tags/t/apiLinks/b' { @{'properties.apiId'="$Base/apis/b"} }
                default { @{} }
            }
            $body.resources[$type] += @{
                ArmId=$Base+$suffix;Type=$type;ParentId=if ($null -ne $parent) {$Base+$parent} else {$null}
                Metadata=$metadata;References=$refs
            }
        }
        $graph = @(
            @('/products/p','/apis/a','ProductApi','RESOLVED',@('View','ProductApiLink'),@('/products/p/apiLinks/a')),
            @('/products/q','/apis/a','ProductApi','RESOLVED',@('View'),@()),
            @('/products/p','/groups/g','ProductGroup','RESOLVED',@('View','ProductGroupLink'),@('/products/p/groupLinks/g')),
            @('/products/q','/groups/system','ProductGroup','MISSING',@('View'),@()),
            @('/groups/g','/users/u','GroupMember','RESOLVED',@('View'),@()),
            @('/subscriptions/direct','/apis/a','properties.scope','RESOLVED',@('Subscription'),@()),
            @('/subscriptions/all','/apis','AllApis','RESOLVED',@('Subscription'),@()),
            @('/apis/a','/tags/t','ApiTag','RESOLVED',@('View'),@()),
            @('/apis/b','/tags/t','ApiTag','RESOLVED',@('TagApiLink'),@('/tags/t/apiLinks/b'))
        )
        foreach ($edge in $graph) {
            $from,$to,$kind,$resolution,$provenance,$links=$edge
            $body.relationships += @{
                From=$Base+$from;To=$Base+$to;Kind=$kind;Resolution=$resolution
                Provenance=$provenance;LinkIds=@(foreach ($link in $links) {$Base+$link})
            }
        }
        return $body
    }

    function Get-TestScopeReview {
        param($Pair,[string[]] $Ids,[string[]] $Excluded=@())
        $rows = @(foreach ($id in $Ids) {
            $item = $Pair.Source.resources.psbase.Values | ForEach-Object { $_ } | Where-Object ArmId -eq $id | Where-Object Type -NotIn 'ProductApi','ProductGroup','GroupMember','ApiTag' | Select-Object -First 1
            [pscustomobject]@{SourceId=$id;TargetId=$id.Replace('/source','/target');Type=$item.Type}
        })
        Get-ApimScopeReview -Pair $Pair -Review @{Items=$rows} -Request @{include=$Ids;exclude=$Excluded}
    }
}

Describe 'Scope and access observations' {
    BeforeEach {
        $script:pair = @{Source=Get-SyntheticScope '/source';Target=Get-SyntheticScope '/target'}
    }

    It 'reviews children recursively including older revisions and preserves selection boundaries' {
        $scope = Get-TestScopeReview -Pair $script:pair -Ids @('/source/apis/a') -Excluded @('/source/apis/a/schemas/demo')
        $children = $scope.Source.Children
        ($children | Where-Object { $_.ParentId -eq '/source/apis/a' -and $_.Type -eq 'ApiSchema' }).Excluded | Should -Be '/source/apis/a/schemas/demo'
        ($children | Where-Object { $_.ParentId -eq '/source/apis/a;rev=1' -and $_.Type -eq 'Operation' }).OutsideClosure | Should -Be '/source/apis/a;rev=1/operations/read'
        ($children | Where-Object Type -eq OperationPolicy).CollectionState | Should -Be @('DENIED','DENIED')
        $children.ParentId | Should -Not -Contain '/source/apis/b'
        ($scope.Source.Policies | Where-Object Type -eq ServicePolicy).Observed | Should -Be '/source/policies/policy'
        ($scope.Source.Policies | Where-Object Type -eq ProductPolicy).Conditional | Should -Be @($true,$true)
        $scope.Source.Policies.EffectiveState | Should -Not -Contain 'COMPLETE'
        ($scope.Source.Associations | Where-Object Kind -eq GroupMember).From | Should -Be '/source/groups/g'
        $scope.Source.Access.Items.Reason | Should -Contain ALL_APIS_SCOPE_REVIEW
        $scope.Source.Access.Items.Reason | Should -Contain USER_IDENTITY_REVIEW
        $scope.Source.Access.Items.Reason | Should -Contain SYSTEM_EXTERNAL_OR_UNKNOWN_GROUP
        $scope.Source.Access.Items.Reason | Should -Contain SUBSCRIPTION_SCOPE_AND_KEYS_REVIEW
        $scope.Source.Access.Items.Reason | Should -Contain SUBSCRIPTION_OPTIONAL_REVIEW
        $scope.Source.Access.Items.Reason | Should -Contain SUBSCRIPTION_REQUIRED_REVIEW
        $scope.Source.Access.Items.Reason | Should -Contain SUBSCRIPTION_REQUIREMENT_UNKNOWN
        $scope.Source.Access.Items.Reason | Should -Contain CUSTOM_GROUP_REVIEW
    }

    It 'distinguishes link evidence, explicit selection, unresolved and missing relationships' {
        $scope = Get-TestScopeReview -Pair $script:pair -Ids @('/source/products/p','/source/products/p/apiLinks/a','/source/apis/b','/source/tags/t')
        $links = $scope.Source.Associations
        ($links | Where-Object { $_.Kind -eq 'ProductApi' -and $_.From -eq '/source/products/p' }).Evidence | Should -Be BOTH_OBSERVED
        ($links | Where-Object { $_.Kind -eq 'ProductApi' -and $_.From -eq '/source/products/p' }).ExplicitLinks | Should -Be '/source/products/p/apiLinks/a'
        $links.Evidence | Should -Contain VIEW_ONLY
        $links.Evidence | Should -Contain LINK_ONLY
        $links.Evidence | Should -Contain UNRESOLVED
        $links.Evidence | Should -Contain INCONSISTENT
        ($links | Where-Object Evidence -eq MISSING_EDGE).LinkIds | Should -Be '/source/products/p/apiLinks/orphan'
        $productApiView = $scope.Source.Children | Where-Object { $_.ParentId -eq '/source/products/p' -and $_.Type -eq 'ProductApi' }
        $productApiView.Observed | Should -Be '/source/apis/a'
        $productApiView.OutsideClosure | Should -BeNullOrEmpty
        $productApiLinks = $scope.Source.Children | Where-Object { $_.ParentId -eq '/source/products/p' -and $_.Type -eq 'ProductApiLink' }
        $productApiLinks.OutsideClosure | Should -Be '/source/products/p/apiLinks/orphan'
        foreach ($association in $scope.Target.Associations) { $association.ExplicitLinks.Count | Should -Be 0 }
    }

    It 'marks ambiguous link multiplicity, missing access endpoints and explicitly selected orphan links' {
        $script:pair.Source.relationships[0].LinkIds += '/source/products/p/apiLinks/a'
        $script:pair.Source.relationships += @{From='/source/subscriptions/direct';To=$null;Kind='properties.ownerId';Resolution='MISSING';Provenance=@('Subscription');LinkIds=@()}
        $scope = Get-TestScopeReview -Pair $script:pair -Ids @('/source/products/p/apiLinks/orphan','/source/products/p','/source/apis/a')
        ($scope.Source.Associations | Where-Object { $_.From -eq '/source/products/p' -and $_.Kind -eq 'ProductApi' }).Evidence | Should -Be INCONSISTENT
        ($scope.Source.Associations | Where-Object Kind -eq 'properties.ownerId').Evidence | Should -Be UNRESOLVED
        ($scope.Source.Associations | Where-Object Evidence -eq 'MISSING_EDGE').ExplicitLinks | Should -Be '/source/products/p/apiLinks/orphan'
    }

    It 'reports missing and target-only evidence without requiring corresponding source membership' {
        $script:pair.Target.resources.Api=@($script:pair.Target.resources.Api[1])
        $script:pair.Target.relationships += @{From='/target/products/targetOnly';To='/target/apis/a';Kind='ProductApi';Resolution='RESOLVED';Provenance=@('View');LinkIds=@()}
        $script:pair.Target.relationships += @{From='/target/products/p';To='/target/apis/a';Kind='ProductApi';Resolution='RESOLVED';Provenance=@('ProductApiLink');LinkIds=@('/target/products/p/apiLinks/missing')}
        $script:pair.Target.collections.ApiPolicy.State='PARTIAL'
        $script:pair.Target.resources.ApiPolicy=@()
        $scope = Get-TestScopeReview -Pair $script:pair -Ids @('/source/apis/a','/source/workspaces/w','/source/policyFragments/f','/source/credentialProviders/c/credentials/c/accessPolicies/p')
        ($scope.Target.Associations | Where-Object From -eq '/target/products/targetOnly').Evidence | Should -Be VIEW_ONLY
        ($scope.Target.Policies | Where-Object ScopeId -eq '/target/apis/a').CollectionState | Should -Be PARTIAL
        ($scope.Target.Policies | Where-Object ScopeId -eq '/target/apis/a').Observed | Should -BeNullOrEmpty
        ($scope.Source.Children | Where-Object Type -eq WorkspaceApi).CollectionState | Should -Be NOT_IMPLEMENTED
        $scope.Source.Access.Items.Reason | Should -Contain CREDENTIAL_ACCESS_REVIEW
        $scope.Target.Associations.Evidence | Should -Contain INCONSISTENT
    }
}
