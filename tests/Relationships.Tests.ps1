#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Relationships.psm1" -Force -ErrorAction Stop
}
Describe 'Private policy analysis' {
    It 'extracts typed dependencies without retaining policy content' {
        $xml = '<policies><inbound><include-fragment fragment-id="common"/><set-backend-service backend-id="orders"/><authentication-certificate certificate-id="client"/><set-header name="demo"><value>{{Key}} SyntheticCanary</value></set-header></inbound></policies>'
        $refs = @(Get-ApimPolicyReference -Xml $xml)
        $refs.Target | Should -Be @('PolicyFragment','Backend','Certificate','NamedValue')
        ($refs | ConvertTo-Json) | Should -Not -Match 'SyntheticCanary|inbound'
    }

    It 'blocks <_> without echoing XML' -ForEach 'doctype','external','broken','deep','large','namespace','fragmentId' {
        $xml = switch ($_) {
            doctype { '<!DOCTYPE policies [<!ENTITY t "SyntheticCanary">]><policies>&t;</policies>' }
            external { '<!DOCTYPE policies SYSTEM "https://example.invalid/SyntheticCanary"><policies/>' }
            broken { '<policies>SyntheticCanary' }
            deep { '<policies>'+('<a>' * 65) + ('</a>' * 65)+'</policies>' }
            large { '<policies>'+('a' * 2097152)+'</policies>' }
            fragmentId { '<policies><include-fragment/></policies>' }
            namespace { '<policies xmlns="urn:synthetic"/>' }
        }
        { Get-ApimPolicyReference -Xml $xml } | Should -Throw -ExpectedMessage 'Invalid policy XML.'
    }

    It 'never executes expressions or returns the expression text' {
        $xml = '<fragment><set-backend-service backend-id="@(SyntheticCanary)"/><!-- {{Ignored}} --></fragment>'
        $refs = @(Get-ApimPolicyReference -Xml $xml)
        $refs[0].Target | Should -Be Backend
        $refs[0].Key | Should -BeNullOrEmpty
        ($refs | ConvertTo-Json) | Should -Not -Match 'SyntheticCanary|Ignored'
    }

    It 'keeps malformed placeholders visible as gaps alongside a valid one' {
        $hints = @(Get-ApimPolicyReference -Xml '<fragment>{{Key}} {{Unclosed</fragment>')
        $hints.Target | Should -Contain 'NamedValue'
        $hints.Lookup | Should -Contain 'Dynamic'
    }

    It 'marks duplicate Named Value display names ambiguous without picking a winner' {
        $resources = @{NamedValue=@(
            @{LocalId='first';ArmId='/namedValues/first';Metadata=@{'properties.displayName'='Same'};ParentId=$null;References=@{}}
            @{LocalId='second';ArmId='/namedValues/second';Metadata=@{'properties.displayName'='Same'};ParentId=$null;References=@{}}
        )}
        $hint = @{Target='NamedValue';Lookup='Display';Key='Same';From='/policies/policy';Evidence='Policy'}
        $edge = Resolve-ApimRelationship -Resources $resources -Entries @{NamedValue=@{IdentityKind='ArmResource'}} -Hints @($hint) -ServiceId '/service'
        $edge.Resolution | Should -BeExactly AMBIGUOUS
        $edge.To | Should -BeNullOrEmpty
    }

    It 'finds nested named values without retaining credential headers' {
        $refs = @(Get-ApimBackendReference -Properties @{credentials=@{header=@{demo=@('SyntheticCanary {{Key}}')}}})
        $refs.Count | Should -Be 1
        $refs[0].Key | Should -BeExactly 'Key'
        ($refs | ConvertTo-Json) | Should -Not -Match 'SyntheticCanary'
    }
}

Describe 'Scoped dual inventory' {
    BeforeAll {
        Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force
        $script:types = @{}
        foreach ($entry in (Get-ApimResourceCatalog).Resources) { $script:types[$entry.ResourceType] = $entry }
        $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:targetId = $sourceId.Replace('source-demo','target-demo')
    }
    BeforeEach {
        $script:case = 'normal'
        $script:dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]448) }
        $script:pair = $null
        $script:run = @{SourceResourceId=$sourceId;TargetResourceId=$targetId;Directory=$dir;Data=[ref]$script:pair}
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $baseId = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $ok = @{Status='COMPLETE';Code=$null;Pages=1}
            $spec = $script:types[$ResourceType]
            if ($ResourceType -eq 'ApiRevision') {
                $Data.Value = @(foreach ($number in 1,2) {
                    @{apiId="$baseId/apis/demo;rev=$number";apiRevision="$number";isCurrent=($number -eq 2);isOnline=$false;description='SyntheticCanary'}
                })
                if ($script:case -eq 'duplicateRevision') { $Data.Value[1]=$Data.Value[0] }
                if ($script:case -eq 'noCurrent') { $Data.Value=@($Data.Value[0]) }
                if ($script:case -eq 'foreignRevision') { $Data.Value[0].apiId = "$baseId/apis/other;rev=1" }
                return $ok
            }
            if ($ResourceType -eq 'Api' -and $Identifiers["apiId"] -eq 'demo;rev=1' -and $script:case -eq 'denyRevision') {
                return @{Status='DENIED';Code='ACCESS_DENIED';Pages=0}
            }
            if ($ResourceType -eq 'Operation' -and $Identifiers["apiId"] -eq 'demo;rev=1' -and $script:case -eq 'denyOld') {
                return @{Status='DENIED';Code='ACCESS_DENIED';Pages=0}
            }
            if ($ResourceType -eq 'Product' -and $script:case -eq 'denyParent') {
                return @{Status='DENIED';Code='ACCESS_DENIED';Pages=0}
            }
            $route = $spec.Discovery.Path
            if ($spec.IdentityKind -eq 'RelatedResource') { $route = $script:types[$spec.RelatedResourceType].Discovery.Path }
            $typeSuffix = $route -replace '/\{\w+\}',''
            foreach ($key in $Identifiers.Keys) { $route = $route.Replace("{$key}",$Identifiers[$key]) }
            $name = if ($route.EndsWith('/policies')) { 'policy' } else { 'demo' }
            $props = @{}
            switch ($ResourceType) {
                Service { $name=$baseId.Split('/')[-1] }
                Api {
                    $props.path='demo'
                    $props.apiRevision='2'
                    if ($Identifiers["apiId"]) {
                        $name = $Identifiers["apiId"]
                        if ($name -match ';rev=(\d+)$') { $props.apiRevision = $Matches[1] }
                    }
                }
                Operation { $props.method='GET'; $props.urlTemplate='/demo' }
                Product { $props.subscriptionRequired=$false }
                NamedValue { $props.displayName='Key'; $props.value='SyntheticCanary' }
                Backend { $props.credentials=@{header=@{demo=@('SyntheticCanary {{Key}}')}} }
                Subscription { $props.scope='/products/demo'; $props.state='active'; $props.ownerId='/users/demo' }
                ServiceSchema { $props.document=@{value='SyntheticCanary'} }
                ApiSchema {
                    if ($script:case -eq 'valueSchema') { $props.value='SyntheticCanary' }
                    else { $props.document=@{value='SyntheticCanary'} }
                }
                PolicyFragment { $props.value='<fragment/>' }
                ServicePolicy {
                    $props.value='<policies><inbound><include-fragment fragment-id="demo"/><set-backend-service backend-id="demo"/><authentication-certificate certificate-id="demo"/><log-to-eventhub logger-id="demo">{{Key}} SyntheticCanary</log-to-eventhub></inbound></policies>'
                    if ($script:case -eq 'dynamic') { $props.value='<policies><set-backend-service backend-id="@(SyntheticCanary)"/>{{MissingCanary}}</policies>' }
                    if ($script:case -eq 'unsafe') { $props.value='<!DOCTYPE policies><policies/>' }
                }
            }
            if ($route.EndsWith('/policies') -and -not $props["value"]) { $props.value='<policies/>' }
            foreach ($field in $spec.ReferenceFields.psbase.Keys) {
                $relative = $script:types[$spec.ReferenceFields[$field]].Discovery.Path.Replace('{apiId}','demo')
                $props[$field.Split('.')[-1]] = "$baseId$relative/demo"
            }
            if ($ResourceType -eq 'ApiRelease') { $props.apiId = "$baseId/apis/demo;rev=2" }
            $id = if ($route) { "$baseId$route/$name" } else { $baseId }
            if ($ResourceType -eq 'OperationPolicy' -and $script:case -eq 'wrongScope') { $id=$id.Replace('/operations/demo/','/operations/other/') }
            $Data.Value = @(@{id=$id;name=$name;type="Microsoft.ApiManagement/service$typeSuffix";properties=$props;sku=@{name='Developer'}})
            return $ok
        }
    }

    It 'reads every eligible type and separates the two services and revisions' {
        Invoke-ApimInventory @run | Should -Be PARTIAL
        foreach ($side in $pair.Source,$pair.Target) {
            $bad = @($side.Collections.psbase.Values | Where-Object { $_.State -notin 'COMPLETE','NOT_IMPLEMENTED' })
            ($bad | ForEach-Object { "$($_.Type) $($_.Code)" }) | Should -BeNullOrEmpty
            $side.Resources.Count | Should -Be 46
            $side.Resources.Operation.Count | Should -Be 2
            $side.Resources.ApiRevision[0].Metadata.isOnline | Should -BeFalse
            $side.Resources.OperationPolicy[1].ParentId | Should -Match '/apis/demo;rev=1/operations/demo$'
            $side.Resources.OperationPolicy[0].ParentId | Should -Match '/apis/demo/operations/demo$'
            $side.RelationshipState | Should -Be COMPLETE
            foreach ($kind in 'ProductApi','ProductGroup','ProductTag','ApiTag','OperationTag') {
                $merged = @($side.Relationships | Where-Object { $_.Kind -eq $kind -and $_.LinkIds.Count })
                $merged.Count | Should -Be 1
                $merged[0].Provenance | Should -Contain 'View'
            }
            foreach ($kind in 'Backend','NamedValue','PolicyFragment','Certificate','Logger','GroupMember','properties.ownerId','properties.scope') {
                $side.Relationships.Kind | Should -Contain $kind
            }
        }
        ($pair.Source | ConvertTo-Json -Depth 12) | Should -Not -Match 'target-demo|SyntheticCanary'
        ($pair.Target | ConvertTo-Json -Depth 12) | Should -Not -Match 'source-demo|SyntheticCanary'
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 2 -Exactly -ParameterFilter {
            $ResourceType -eq 'OperationPolicy' -and $Operation -eq 'Detail' -and
            $Identifiers["apiId"] -ceq 'demo;rev=1' -and $Identifiers.operationId -ceq 'demo' -and $Identifiers.Count -eq 2
        }
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 2 -Exactly -ParameterFilter {
            $ResourceType -eq 'Api' -and $Operation -eq 'Detail' -and $Identifiers["apiId"] -ceq 'demo;rev=2'
        }
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 0 -Exactly -ParameterFilter {
            $ResourceType -eq 'GatewayApi' -or $ResourceType -like 'Workspace?*'
        }
    }

    It 'reviews persisted policy dependencies without selecting unrelated groups or service infrastructure' {
        Invoke-ApimInventory @run | Should -Be PARTIAL
        Import-Module "$PSScriptRoot/../src/modules/Plan-Migration-APIm.psm1" -Force
        $inventory = Get-Content -Raw -LiteralPath (Join-Path $dir 'source.json') | ConvertFrom-Json -AsHashtable
        $selection = @{
            pairSha256=$inventory.pairSha256
            include=@($inventory.resources.ServicePolicy[0].ArmId)
            exclude=@($inventory.resources.Logger[0].ArmId)
        }
        $path = Join-Path $dir 'selection.json'
        [IO.File]::WriteAllText($path,($selection | ConvertTo-Json))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]384) }
        $details = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$details)
        $summary.Status | Should -Be BLOCKED
        $summary.HasCycle | Should -BeFalse
        $summary.Dependencies | Should -Be 4
        $details.Issues[0].Reason | Should -Be EXCLUDED
        ($details.Items.Type | Sort-Object) | Should -Be @('Backend','Certificate','NamedValue','PolicyFragment','ServicePolicy')
    }

    It 'reviews a selected physical link and its endpoints without selecting other physical links' {
        Invoke-ApimInventory @run | Should -Be PARTIAL
        Import-Module "$PSScriptRoot/../src/modules/Plan-Migration-APIm.psm1" -Force
        $body = Get-Content -Raw -LiteralPath (Join-Path $dir 'source.json') | ConvertFrom-Json -AsHashtable
        $link = $body.resources.ProductApiLink[0]
        $path = Join-Path $dir 'selection.json'
        [IO.File]::WriteAllText($path,(@{pairSha256=$body.pairSha256;include=@($link.ArmId);exclude=@()} | ConvertTo-Json))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]384) }
        $details = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$details)
        $summary.Status | Should -Be BLOCKED
        $summary.SourceScope.PolicyScopes | Should -BeGreaterThan 0
        $selectedLink = $details.Items | Where-Object Type -eq ProductApiLink
        $selectedLink.Dependencies | Should -Contain $link.ParentId
        $selectedLink.Dependencies | Should -Contain $body.resources.Api[0].ArmId
        @($details.Items | Where-Object { $_.Type -like '*Link' }).Count | Should -Be 1
        $details.Scope.Source.Associations.ExplicitLinks | Should -Contain $link.ArmId
        foreach ($association in $details.Scope.Target.Associations) { $association.ExplicitLinks.Count | Should -Be 0 }
    }

    It 'counts incomplete descendant and inherited policy evidence in the aggregate summary' {
        $script:case = 'denyOld'
        Invoke-ApimInventory @run | Should -Be PARTIAL
        Import-Module "$PSScriptRoot/../src/modules/Plan-Migration-APIm.psm1" -Force
        $body = Get-Content -Raw -LiteralPath (Join-Path $dir 'source.json') | ConvertFrom-Json -AsHashtable
        $file = Join-Path $dir 'selection.json'
        [IO.File]::WriteAllText($file,(@{pairSha256=$body.pairSha256;include=@($body.resources.Api[0].ArmId);exclude=@()} | ConvertTo-Json))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($file,[IO.UnixFileMode]384) }
        $details = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$details)
        $summary.SourceScope.IncompleteChildCollections | Should -BeGreaterThan 0
        $summary.TargetScope.IncompleteChildCollections | Should -BeGreaterThan 0
        $summary.SourceScope.PolicyScopes | Should -BeGreaterThan 0
        ($details.Scope.Source.Children | Where-Object Type -eq Operation).CollectionState | Should -Not -Contain COMPLETE
        ($summary | ConvertTo-Json -Depth 8) | Should -Not -Match 'source-demo|target-demo|SyntheticCanary|/subscriptions/'
    }

    It 'keeps schema value fallback in memory only' {
        $script:case = 'valueSchema'
        Invoke-ApimInventory @run | Should -Be PARTIAL
        $pair.Source.Collections.ApiSchema.State | Should -Be COMPLETE
        $pair.Source.Resources.ApiSchema[0].FieldAvailability['properties.document'] | Should -Be MEMORY_ONLY
        ($pair | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary'
    }

    It 'contains <_> and never emits unsafe content' -ForEach 'denyParent','denyOld','duplicateRevision','denyRevision','noCurrent','foreignRevision','wrongScope','dynamic','unsafe' {
        $script:case = $_
        Invoke-ApimInventory @run | Should -Be PARTIAL
        $side = $pair.Source
        $side.RelationshipState | Should -Be PARTIAL
        switch ($script:case) {
            denyParent {
                $side.Collections.ProductApi.Code | Should -Be PARENT_INCOMPLETE
                Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 0 -Exactly -ParameterFilter { $ResourceType -eq 'ProductApi' }
            }
            denyOld {
                $side.Collections.Operation.Code | Should -Be ACCESS_DENIED
                $side.Resources.Contains('Operation') | Should -BeFalse
                $side.Collections.OperationPolicy.Code | Should -Be PARENT_INCOMPLETE
            }
            denyRevision { $side.Collections.ApiRevision.Code | Should -Be ACCESS_DENIED }
            duplicateRevision { $side.Collections.ApiRevision.Code | Should -Be DUPLICATE_IDENTITY }
            noCurrent { $side.Collections.ApiRevision.Code | Should -Be IDENTITY_MISMATCH }
            foreignRevision { $side.Collections.ApiRevision.Code | Should -Be IDENTITY_MISMATCH }
            wrongScope { $side.Collections.OperationPolicy.Code | Should -Be IDENTITY_MISMATCH }
            dynamic {
                $side.RelationshipState | Should -Be PARTIAL
                $side.Relationships.Resolution | Should -Contain DYNAMIC
                $side.Relationships.Resolution | Should -Contain MISSING
            }
            unsafe { $side.Collections.ServicePolicy.Code | Should -Be INVALID_POLICY }
        }
        ($pair | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary|MissingCanary'
        foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.json') {
            [IO.File]::ReadAllText($file.FullName) | Should -Not -Match 'SyntheticCanary|MissingCanary'
        }
        foreach ($file in Get-ChildItem -LiteralPath $dir | Where-Object { $_.Extension -in '.log','.jsonl' }) {
            [IO.File]::ReadAllText($file.FullName) | Should -Not -Match 'SyntheticCanary|MissingCanary|source-demo|target-demo'
        }
    }
}

Describe 'Additional graph evidence' {
    It 'resolves thumbprints and preserves both schema forms and dynamic placeholders' {
        $xml = '<policies><authentication-certificate thumbprint="ABC"/><validate-content schema-id="a"><content schema-id="b"/></validate-content><get-authorization-context provider-id="demo"/>{{bad key}}</policies>'
        $refs = @(Get-ApimPolicyReference $xml)
        $refs.Target | Should -Be @('Certificate','ServiceSchema','ServiceSchema','CredentialProvider','NamedValue')
        $refs[4].Key | Should -BeNullOrEmpty
        $hint = $refs[0]
        $hint.From='/demo/policies/policy'
        $hint.Evidence='Policy'
        $resources = @{
            Certificate=@(@{LocalId='cert';ArmId='/demo/certificates/cert';ParentId='/demo';Metadata=@{'properties.thumbprint'='ABC'};References=@{}})
            Subscription=@(@{LocalId='sub';ArmId='/demo/subscriptions/sub';ParentId='/demo';Metadata=@{'properties.scope'='/apis'};References=@{}})
            ProductApi=@(@{ParentId='/demo/products/product';ArmId='/demo/apis/absent'})
        }
        $entries = @{Certificate=@{IdentityKind='ArmResource'};Subscription=@{IdentityKind='ArmResource'};ProductApi=@{IdentityKind='RelatedResource'}}
        $edges = @(Resolve-ApimRelationship $resources $entries @($hint) '/demo')
        ($edges | Where-Object Kind -eq Certificate).To | Should -Be '/demo/certificates/cert'
        ($edges | Where-Object Kind -eq AllApis).Resolution | Should -Be RESOLVED
        ($edges | Where-Object Kind -eq ProductApi).Resolution | Should -Be MISSING
        @($edges | Where-Object Kind -eq Parent).Resolution | Should -Be @('MISSING','MISSING')
    }
}
