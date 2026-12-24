#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force -ErrorAction Stop
}
Describe 'Service inventory projections' {
    BeforeEach {
        $script:source = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:target = $source.Replace('source-demo','target-demo')
        $script:resources = 'stale'
        $script:parameters = @{
            SourceResourceId=$source
            TargetResourceId=$target
            Role='Source'
            ResourceType='Api'
            Data=[ref]$script:resources
        }
        $script:item = @{id="$source/apis/demo";name='demo';type='Microsoft.ApiManagement/service/apis';properties=@{path='';isCurrent=$false;apiRevision='2';serviceUrl='SyntheticCanary'}}
        $script:discovery = @($item)
        $script:detail = $item
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $Data.Value = if ($Operation -eq 'Detail') { ,@($script:detail) } else { ,$script:discovery }
            [pscustomobject]@{Status='COMPLETE';Code=$null;Pages=1}
        }
    }
    It 'keeps a valid empty root API path and false flag without leaking raw data' {
        $result = Invoke-ApimInventoryCollection @parameters
        $result.State | Should -Be COMPLETE
        $resources[0].metadata['properties.path'] | Should -BeExactly ''
        $resources[0].metadata['properties.isCurrent'] | Should -BeFalse
        ($resources,$result | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary|serviceUrl'
    }

    It 'reports verified emptiness only after traversal' {
        $script:discovery = @()
        $result = Invoke-ApimInventoryCollection @parameters
        $result.Completeness | Should -BeTrue
        $result.ItemCount | Should -Be 0
        ($resources -is [array]) | Should -BeTrue
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Exactly -Times 1
    }

    It 'rejects <_> before detail' -ForEach 'foreign','type','traversal','name','array' {
        switch ($_) {
            foreign { $item.id = "$target/apis/demo" }
            type { $item.type = 'Microsoft.ApiManagement/service/users' }
            traversal { $item.name = '..'; $item.id = "$source/apis/.." }
            name { $item.name = 'other' }
            array { $item.id = @($item.id) }
        }
        $result = Invoke-ApimInventoryCollection @parameters
        $result.Code | Should -Be IDENTITY_MISMATCH
        $result.Completeness | Should -BeFalse
        $resources | Should -BeNullOrEmpty
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Exactly -Times 1
    }

    It 'rejects repeated identities without yielding a partial array' {
        $script:discovery = @($item,$item)
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be DUPLICATE_IDENTITY
        $resources | Should -BeNullOrEmpty
    }

    It 'fills a missing field from detail and records optional omissions' {
        $script:detail = $item.Clone()
        $detail.properties = @{path='demo'}
        $item.properties = @{}
        (Invoke-ApimInventoryCollection @parameters).State | Should -Be COMPLETE
        $resources[0].Metadata['properties.path'] | Should -BeExactly 'demo'
        $resources[0].FieldAvailability['properties.apiVersion'] | Should -Be MISSING
    }

    It 'preserves exact revision identities and bindings' {
        $item.name = 'demo;rev=2'
        $item.id += ';rev=2'
        (Invoke-ApimInventoryCollection @parameters).State | Should -Be COMPLETE
        $resources[0].LocalId | Should -BeExactly 'demo;rev=2'
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Exactly -Times 1 -ParameterFilter {
            $Operation -eq 'Detail' -and $Identifiers.apiId -ceq 'demo;rev=2'
        }
        $item.properties.apiRevision = '3'
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be IDENTITY_MISMATCH
    }

    It 'fails closed on missing, contradictory and malformed values' {
        $script:detail = $item.Clone()
        $detail.properties = @{path='other'}
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be CONFLICTING_FIELD
        $script:detail = $item
        $item.properties = @{}
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be MISSING_FIELD
        foreach ($bad in @(@{password='SyntheticCanary'},$false,1,"demo`r`nsecret")) {
            $item.properties.path = $bad
            (Invoke-ApimInventoryCollection @parameters).Code | Should -Be INVALID_FIELD
        }
        $item.properties.path = @('SyntheticCanary')
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be INVALID_FIELD
        $resources | Should -BeNullOrEmpty
    }

    It 'does not mix conflicting list and detail IDs' {
        $script:detail = $item.Clone()
        $detail.name = 'another'
        $detail.id = "$source/apis/another"
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be IDENTITY_MISMATCH
    }

    It 'keeps a detail denial partial' {
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead -ParameterFilter { $Operation -eq 'Detail' } {
            @{Status='DENIED';Code='ACCESS_DENIED';Pages=0}
        }
        $result = Invoke-ApimInventoryCollection @parameters
        $result.State | Should -Be PARTIAL
        $result.Code | Should -Be ACCESS_DENIED
        $result.ItemCount | Should -BeNullOrEmpty
        $resources | Should -BeNullOrEmpty
    }

    It 'defers deeper and unverified operations without transport' {
        foreach ($type in 'Operation','WorkspaceApi','WorkspaceGatewayLink','Unknown') {
            $parameters.ResourceType = $type
            (Invoke-ApimInventoryCollection @parameters).State | Should -Be NOT_IMPLEMENTED
        }
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Exactly -Times 0
    }

    It 'validates references and limits subscriptions to metadata' {
        $parameters.ResourceType = 'Subscription'
        $item.id = "$source/subscriptions/demo"
        $item.type = 'Microsoft.ApiManagement/service/subscriptions'
        $item.properties = @{ownerId='/users/demo';scope='/apis';state='active';primaryKey='SyntheticCanary';secondaryKey='SyntheticCanary'}
        (Invoke-ApimInventoryCollection @parameters).State | Should -Be COMPLETE
        $resources[0].References['properties.ownerId'] | Should -BeExactly '/users/demo'
        ($resources | ConvertTo-Json -Depth 10) | Should -Not -Match 'Canary|primaryKey|secondaryKey'
        $item.properties.ownerId = "$target/users/demo"
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be INVALID_FIELD
    }

    It 'projects <Resource> without secret-bearing properties' -ForEach @(
        @{Resource='NamedValue';Route='namedValues';Props=@{displayName='demo';secret=$true;value='SyntheticCanary'}}
        @{Resource='Backend';Route='backends';Props=@{protocol='http';credentials=@{header='SyntheticCanary'}}}
        @{Resource='User';Route='users';Props=@{state='active';identities=@(@{id='SyntheticCanary'});note='SyntheticCanary';password='SyntheticCanary'}}
        @{Resource='Certificate';Route='certificates';Props=@{password='SyntheticCanary';data='SyntheticCanary'}}
        @{Resource='ServicePolicy';Route='policies';Props=@{format='xml';value='<policy>SyntheticCanary</policy>'}}
        @{Resource='PolicyFragment';Route='policyFragments';Props=@{value='<fragment>SyntheticCanary</fragment>'}}
        @{Resource='ServiceSchema';Route='schemas';Props=@{schemaType='json';document=@{value='SyntheticCanary'}}}
    ) {
        $parameters.ResourceType = $Resource
        if ($Resource -eq 'ServicePolicy') { $item.name = 'policy' }
        $item.id = "$source/$Route/$($item.name)"
        $item.type = "Microsoft.ApiManagement/service/$Route"
        $item.properties = $Props
        (Invoke-ApimInventoryCollection @parameters).State | Should -Be COMPLETE
        ($resources | ConvertTo-Json -Depth 10) | Should -Not -Match 'SyntheticCanary'
        if ($Resource -in 'ServicePolicy','PolicyFragment') {
            $resources[0].FieldAvailability['properties.value'] | Should -Be MEMORY_ONLY
            $item.properties.value = $null
            (Invoke-ApimInventoryCollection @parameters).Code | Should -Be MISSING_FIELD
        }
    }

    It 'rejects untrusted non-scalar or terminal control user label <_>' -ForEach 'array','control' {
        $parameters.ResourceType = 'User'
        $item.id = "$source/users/demo"
        $item.type = 'Microsoft.ApiManagement/service/users'
        $item.properties = @{state='active';firstName='SyntheticLabel';email='demo@example.invalid'}
        $item.properties.firstName = if ($_ -eq 'array') { ,@('SyntheticLabel') } else { "SyntheticLabel$([char]27)[31m" }
        (Invoke-ApimInventoryCollection @parameters).Code | Should -BeExactly INVALID_FIELD
        $resources | Should -BeNullOrEmpty
    }

    It 'projects <Resource> from nonempty service collections' -ForEach @(
        @{Resource='Product';Route='products';Props=@{subscriptionRequired=$false;subscriptionsLimit=0}}
        @{Resource='Group';Route='groups';Props=@{displayName='demo'}}
        @{Resource='ApiVersionSet';Route='apiVersionSets';Props=@{versioningScheme='Segment'}}
        @{Resource='Tag';Route='tags';Props=@{displayName='demo'}}
        @{Resource='Logger';Route='loggers';Props=@{loggerType='demo';credentials=@{secret='SyntheticCanary'}}}
        @{Resource='ServiceDiagnostic';Route='diagnostics';Props=@{loggerId='/loggers/demo'}}
        @{Resource='AuthorizationServer';Route='authorizationServers';Props=@{clientSecret='SyntheticCanary'}}
        @{Resource='OpenIdConnectProvider';Route='openidConnectProviders';Props=@{clientSecret='SyntheticCanary'}}
        @{Resource='CredentialProvider';Route='authorizationProviders';Props=@{oauth2=@{token='SyntheticCanary'}}}
        @{Resource='ExternalCache';Route='caches';Props=@{connectionString='SyntheticCanary'}}
        @{Resource='Gateway';Route='gateways';Props=@{}}
        @{Resource='Workspace';Route='workspaces';Props=@{displayName='demo'}}
    ) {
        $parameters.ResourceType = $Resource
        $item.id = "$source/$Route/demo"
        $item.type = "Microsoft.ApiManagement/service/$Route"
        $item.properties = $Props
        (Invoke-ApimInventoryCollection @parameters).State | Should -Be COMPLETE
        $resources[0].ParentId | Should -BeExactly $source
        ($resources | ConvertTo-Json -Depth 10) | Should -Not -Match 'SyntheticCanary'
    }

    It 'rejects a secret reference with appended query data' {
        $parameters.ResourceType = 'NamedValue'
        $item.id = "$source/namedValues/demo"
        $item.type = 'Microsoft.ApiManagement/service/namedValues'
        $item.properties = @{displayName='demo';keyVault=@{secretIdentifier='https://example.invalid/secrets/demo?key=SyntheticCanary'}}
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be INVALID_FIELD
        $resources | Should -BeNullOrEmpty
    }

    It 'blocks the reserved managed gateway before any gateway detail read' {
        $parameters.ResourceType = 'Gateway'
        $item.id = "$source/gateways/managed"
        $item.name = 'managed'
        $item.type = 'Microsoft.ApiManagement/service/gateways'
        (Invoke-ApimInventoryCollection @parameters).Code | Should -Be IDENTITY_MISMATCH
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 1 -Exactly
    }

    It 'projects both roles and produces only typed log records' {
        $script:usedReadSessions = [Collections.Generic.List[object]]::new()
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $script:usedReadSessions.Add($ReadSession)
            $id = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{name=$id.Split('/')[-1];id=$id;type='Microsoft.ApiManagement/service';sku=@{name=$sku;capacity=0};identity='SyntheticCanary'})
            }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'pair')).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]448) }
        $pair = $null
        Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $target -Directory $dir -Data ([ref]$pair) | Should -Be COMPLETE
        $pair.Source.Resources.Service[0].Metadata['sku.name'] | Should -Be Developer
        $pair.Target.Resources.Service[0].Metadata['sku.name'] | Should -Be StandardV2
        $pair.Source.Capabilities.Sku | Should -Be Developer
        $pair.Target.Capabilities.Sku | Should -Be StandardV2
        $pair.Target.Capabilities.Collections.WorkspaceApi.ReadState | Should -Be NOT_IMPLEMENTED
        $pair.Target.Capabilities.Collections.WorkspaceApi.Presence | Should -Be UNKNOWN
        $pair.Target.Issues.Code | Should -Not -Contain INCOMPLETE_COLLECTION
        $pair.Comparison.HasGaps | Should -BeFalse
        $pair.Comparison.WriteSupport | Should -Be UNKNOWN
        $pair.Source.Collections.Count | Should -Be 76
        $pair.Target.Collections.WorkspaceApi.State | Should -Be NOT_IMPLEMENTED
        $pair.Source.Resources.Count | Should -Be 46
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 44 -Exactly
        $usedReadSessions.Count | Should -Be 44
        foreach ($connection in $usedReadSessions) {
            [object]::ReferenceEquals($connection,$usedReadSessions[0]) | Should -BeTrue
        }
        # A disposed HttpClient refuses mutation of its timeout; no request needed.
        { $usedReadSessions[0].Timeout = [TimeSpan]::FromSeconds(15) } | Should -Throw
        ($pair | ConvertTo-Json -Depth 12) | Should -Not -Match 'SyntheticCanary'
        foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.json') {
            [IO.File]::ReadAllText($file.FullName) | Should -Not -Match 'SyntheticCanary|MissingCanary'
        }
        foreach ($file in Get-ChildItem -LiteralPath $dir | Where-Object { $_.Extension -in '.log','.jsonl' }) {
            [IO.File]::ReadAllText($file.FullName) | Should -Not -Match 'SyntheticCanary|source-demo|target-demo|StandardV2'
        }
        (Get-Content -LiteralPath (Join-Path $dir 'migration-ai.jsonl')).Count | Should -Be 154
    }
}

Describe 'Inventory and GET transport integration' {
    BeforeEach {
        $script:service = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:output = 'stale'
        $script:args9 = @{
            SourceResourceId=$service; TargetResourceId=$service.Replace('source-demo','target-demo')
            Role='Source'; ResourceType='Api'; Data=[ref]$script:output
        }
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            $url = [uri]$Address
            $second = $url.Query.Contains('skip')
            if ($second -and $script:denySecond) { return @{Status=403;Body='SyntheticCanary'} }
            $name = if ($second -or $url.AbsolutePath.EndsWith('/two')) { 'two' } else { 'one' }
            $api = @{id="$service/apis/$name";name=$name;type='Microsoft.ApiManagement/service/apis';properties=@{path=$name;serviceUrl='SyntheticCanary'}}
            if ($url.AbsolutePath.EndsWith('/apis')) {
                $payload = @{value=@($api)}
                if (-not $second) { $payload.nextLink = $url.AbsoluteUri + '&$skip=1' }
            } else { $payload = $api }
            @{Status=200;Body=($payload | ConvertTo-Json -Depth 8)}
        }
    }

    It 'checks details for resources from both pages' {
        $script:denySecond = $false
        $result = Invoke-ApimInventoryCollection @args9
        $result.State | Should -Be COMPLETE
        $result.PageCount | Should -Be 2
        $result.ItemCount | Should -Be 2
        $output.LocalId | Should -Be @('one','two')
        ($output | ConvertTo-Json -Depth 10) | Should -Not -Match 'SyntheticCanary'
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 4 -Exactly
    }

    It 'discards page one after a failed continuation without reading details' {
        $script:denySecond = $true
        $result = Invoke-ApimInventoryCollection @args9
        $result.State | Should -Be PARTIAL
        $result.PageCount | Should -Be 1
        $result.Code | Should -Be ACCESS_DENIED
        $output | Should -BeNullOrEmpty
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 2 -Exactly
    }

    It 'does not mistake an absent schema body for verified detail' {
        $args9.ResourceType = 'ServiceSchema'
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            $schema = @{id="$service/schemas/demo";name='demo';type='Microsoft.ApiManagement/service/schemas';properties=@{schemaType='json'}}
            if (([uri]$Address).AbsolutePath.EndsWith('/schemas')) { $schema = @{value=@($schema)} }
            @{Status=200;Body=($schema | ConvertTo-Json -Depth 8)}
        }
        (Invoke-ApimInventoryCollection @args9).Code | Should -Be MISSING_FIELD
        $output | Should -BeNullOrEmpty
    }

    It 'blocks an identical pair before creating logs or requesting tokens' {
        $pair = 'stale'
        { Invoke-ApimInventory -SourceResourceId $service -TargetResourceId ($service.ToUpperInvariant()+'/') -Directory $TestDrive -Data ([ref]$pair) } | Should -Throw -ExpectedMessage 'INVALID_INPUT'
        $pair | Should -BeNullOrEmpty
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'accepts parent-scoped RelatedResource identities, service-relative ApiRevision ids, policy detail overrides, and root Subscription scope' {
        InModuleScope Inventory-APIm -Parameters @{ svc = $service } {
            param($svc)
            $catalog = Get-ApimResourceCatalog
            $entries = @{}
            foreach ($d in $catalog.Resources) { $entries[$d.ResourceType] = $d }
            $settings = Get-ApimConfiguration
            $ctx = @{
                Read = @{ SourceResourceId = $svc; TargetResourceId = $svc; Role = 'Source'; Overrides = @{} }
                Settings = $settings
                Entries = $entries
                Hints = [Collections.Generic.List[object]]::new()
            }
            # 1. RelatedResource with parent-scoped id and type
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{
                    id = "$svc/products/prod-1/apis/api-1"
                    name = 'api-1'
                    type = 'Microsoft.ApiManagement/service/products/apis'
                    properties = @{ displayName = 'API 1'; path = 'api1' }
                })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $parentProd = [pscustomobject]@{ ArmId = "$svc/products/prod-1"; LocalId = 'prod-1' }
            $relItems = $null
            $relRes = Read-InventoryScope -Context $ctx -Entry $entries['ProductApi'] -Parent $parentProd -Data ([ref]$relItems)
            $relRes.State | Should -BeExactly 'COMPLETE'
            $relItems[0].ArmId | Should -BeExactly "$svc/apis/api-1"

            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/wrong/api-1"; name = 'api-1'; type = 'Microsoft.ApiManagement/service/apis' })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            (Read-InventoryScope -Context $ctx -Entry $entries['ProductApi'] -Parent $parentProd -Data ([ref]$relItems)).Code | Should -BeExactly 'IDENTITY_MISMATCH'

            # 2. ApiRevision with service-relative apiId
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{
                    id = "$svc/apis/api-1;rev=1"
                    name = 'api-1;rev=1'
                    type = 'Microsoft.ApiManagement/service/apis'
                    properties = @{ displayName = 'API 1'; path = 'api1'; apiRevision = '1'; isCurrent = $true }
                })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $parentApi = [pscustomobject]@{ ArmId = "$svc/apis/api-1"; LocalId = 'api-1'; Metadata = @{ 'properties.apiRevision' = '1' } }
            $fail = $null
            $rev = Read-ApiRevision -Record @{ apiId = '/apis/api-1;rev=1'; apiRevision = '1'; isCurrent = $true; isOnline = $true } -Parent $parentApi -Context $ctx -Failure ([ref]$fail)
            $rev | Should -Not -BeNullOrEmpty
            $rev.ArmId | Should -BeExactly "$svc/apis/api-1;rev=1"

            $full = Read-ApiRevision -Record @{ apiId = "$svc/apis/api-1;rev=1"; apiRevision = '1'; isCurrent = $true } -Parent $parentApi -Context $ctx -Failure ([ref]$fail)
            $full.ArmId | Should -BeExactly "$svc/apis/api-1;rev=1"
            foreach ($badId in '/apis/api-2;rev=1','/apis/api-1;rev=2','/apis/api-1;rev=1/','/apis/../apis/api-1;rev=1','/apis/api-1%3Brev=1',"$svc/other/apis/api-1;rev=1") {
                $bad = Read-ApiRevision -Record @{ apiId = $badId; apiRevision = '1'; isCurrent = $true } -Parent $parentApi -Context $ctx -Failure ([ref]$fail)
                $bad | Should -BeNullOrEmpty
            }
            $contradiction = Read-ApiRevision -Record @{ apiId = '/apis/api-1;rev=1'; apiRevision = '1'; isCurrent = $false } -Parent $parentApi -Context $ctx -Failure ([ref]$fail)
            $contradiction | Should -BeNullOrEmpty

            # Current revision detail may return parent ARM ID without ;rev=1
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{
                    id = "$svc/apis/api-1"
                    name = 'api-1'
                    type = 'Microsoft.ApiManagement/service/apis'
                    properties = @{ displayName = 'API 1'; path = 'api1'; apiRevision = '1'; isCurrent = $true }
                })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $revCur = Read-ApiRevision -Record @{ apiId = '/apis/api-1;rev=1'; apiRevision = '1'; isCurrent = $true; isOnline = $true } -Parent $parentApi -Context $ctx -Failure ([ref]$fail)
            $revCur | Should -Not -BeNullOrEmpty
            $revCur.ArmId | Should -BeExactly "$svc/apis/api-1;rev=1"

            # 3. Policy Discovery vs Detail format/value override
            $discRec = @{ id = "$svc/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/policies'; properties = @{ format = 'xml'; value = '<policies />' } }
            $detRec  = @{ id = "$svc/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/policies'; properties = @{ format = 'rawxml'; value = '<policies><inbound /></policies>' } }
            $polRes = ConvertTo-InventoryResource -Entry $entries['ServicePolicy'] -Records @($discRec, $detRec) -ServiceId $svc -Settings $settings -Failure ([ref]$fail) -Hints $ctx.Hints
            $polRes | Should -Not -BeNullOrEmpty
            $polRes.Metadata['properties.format'] | Should -BeExactly 'rawxml'

            # 4. Built-in master Subscription root scope, trailing slash, and displayName whitespace/formatting
            (Test-InventoryScalar -Path 'properties.scope' -Value "$svc/" -ServiceId $svc) | Should -BeTrue
            (Test-InventoryScalar -Path 'properties.scope' -Value "$svc/apis/" -ServiceId $svc) | Should -BeTrue
            (Test-InventoryScalar -Path 'properties.scope' -Value '/' -ServiceId $svc) | Should -BeTrue
            (Test-InventoryScalar -Path 'properties.displayName' -Value '' -ServiceId $svc) | Should -BeTrue
            (Test-InventoryScalar -Path 'properties.displayName' -Value " `t`n`u{200B}Demo Name" -ServiceId $svc) | Should -BeTrue
            (Test-InventoryScalar -Path 'properties.displayName' -Value "bad$([char]0)name" -ServiceId $svc) | Should -BeFalse
            (Test-InventoryScalar -Path 'properties.urlTemplate' -Value '' -ServiceId $svc) | Should -BeTrue

            # 5. GroupMember skips external groups
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/users/u-1"; name = 'u-1'; type = 'Microsoft.ApiManagement/service/users' })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $sideGroups = [ordered]@{
                Resources = [ordered]@{
                    Group = @(
                        [pscustomobject]@{ ArmId = "$svc/groups/g-ext"; LocalId = 'g-ext'; Metadata = @{ 'properties.type' = 'external' } }
                        [pscustomobject]@{ ArmId = "$svc/groups/g-cus"; LocalId = 'g-cus'; Metadata = @{ 'properties.type' = 'custom' } }
                    )
                }
            }
            $gmData = $null
            $gmRes = Read-InventoryType -Context $ctx -Entry $entries['GroupMember'] -Side $sideGroups -Data ([ref]$gmData)
            $gmRes.State | Should -BeExactly 'COMPLETE'
            $gmRes.ItemCount | Should -Be 1
            $gmData[0].ParentId | Should -BeExactly "$svc/groups/g-cus"

            # 6. Tag segments allow spaces/colons; safe DEBUG identity-mismatch reason (segment vs type vs id)
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/tags/tag with spaces:v1"; name = 'tag with spaces:v1'; type = 'Microsoft.ApiManagement/service/tags'; properties = @{ displayName = 'Tag V1' } })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $tagOk = Read-InventoryScope -Context $ctx -Entry $entries['Tag'] -Data ([ref]$gmData)
            $tagOk.State | Should -BeExactly 'COMPLETE'

            $dbgEvents = [Collections.Generic.List[string]]::new()
            $ctx.OnProgress = { param($lvl, $msg) $dbgEvents.Add("${lvl}:$msg") }
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/tags/bad/tag"; name = 'bad/tag'; type = 'Microsoft.ApiManagement/service/tags' })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            (Read-InventoryScope -Context $ctx -Entry $entries['Tag'] -Data ([ref]$gmData)).Code | Should -BeExactly 'IDENTITY_MISMATCH'
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/wrong/t1"; name = 't1'; type = 'Microsoft.ApiManagement/service/tags' })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            (Read-InventoryScope -Context $ctx -Entry $entries['Tag'] -Data ([ref]$gmData)).Code | Should -BeExactly 'IDENTITY_MISMATCH'
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{ id = "$svc/tags/t1"; name = 't1'; type = 'Microsoft.ApiManagement/service/wrong' })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            (Read-InventoryScope -Context $ctx -Entry $entries['Tag'] -Data ([ref]$gmData)).Code | Should -BeExactly 'IDENTITY_MISMATCH'
            ($dbgEvents -join "`n") | Should -Match 'identity-mismatch reason=segment'
            ($dbgEvents -join "`n") | Should -Match 'identity-mismatch reason=id'
            ($dbgEvents -join "`n") | Should -Match 'identity-mismatch reason=type'

            # 8. URL-encoded parent slot in TagOperationLink id is accepted and normalized to canonical ArmId
            $tagParent = [pscustomobject]@{ ArmId = "$svc/tags/my tag"; Bindings = @{ tagId = 'my tag' } }
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $Data.Value = @(@{
                    id = "$svc/tags/my%20tag/operationLinks/op-link-1"
                    name = 'op-link-1'
                    type = 'Microsoft.ApiManagement/service/tags/operationLinks'
                    properties = @{ operationId = '/apis/a1/operations/op1' }
                })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            $linkData = $null
            $linkRes = Read-InventoryScope -Context $ctx -Entry $entries['TagOperationLink'] -Parent $tagParent -Data ([ref]$linkData)
            $linkRes.State | Should -BeExactly 'COMPLETE'
            $linkData.Count | Should -Be 1
            $linkData[0].ArmId | Should -BeExactly "$svc/tags/my tag/operationLinks/op-link-1"

            # 7. Gateway HTTP_FAILED on documented-unsupported SKU becomes COMPLETE (0), while ACCESS_DENIED fails closed
            $sideV2 = [ordered]@{ Resources = [ordered]@{ Service = @([pscustomobject]@{ Metadata = @{ 'sku.name' = 'StandardV2' } }) } }
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                return [pscustomobject]@{ Status = 'ERROR'; Code = 'HTTP_FAILED'; HttpStatus = 400; Pages = 0 }
            }
            $gwData = $null
            $gwRes = Read-InventoryType -Context $ctx -Entry $entries['Gateway'] -Side $sideV2 -Data ([ref]$gwData)
            $gwRes.State | Should -BeExactly 'COMPLETE'
            $gwRes.ItemCount | Should -Be 0
            $gwData.Count | Should -Be 0

            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403; Pages = 0 }
            }
            (Read-InventoryType -Context $ctx -Entry $entries['Gateway'] -Side $sideV2 -Data ([ref]$gwData)).Code | Should -BeExactly 'ACCESS_DENIED'
        }
    }

    It 'invokes OnProgress callback with INFO, OK, WARN, and DEBUG milestones during Invoke-ApimInventory' {
        $targetSvc = $service.Replace('source-demo', 'target-demo')
        $outDir = Join-Path $TestDrive 'progress-inv'
        [void][IO.Directory]::CreateDirectory($outDir)
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($outDir, [IO.UnixFileMode]448) }
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            if ($Role -ceq 'Source' -and $ResourceType -ceq 'Service') {
                $Data.Value = @(@{ id = $SourceResourceId; name = 'source-demo'; type = 'Microsoft.ApiManagement/service'; properties = @{ hostnameConfigurations = @() }; sku = @{ name = 'Developer'; capacity = 1 } })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            if ($Role -ceq 'Source' -and $ResourceType -ceq 'User') {
                $Data.Value = @(@{ id = "$SourceResourceId/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ state = 123 } })
                return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
            }
            return [pscustomobject]@{ Status = 'PARTIAL'; Code = 'ACCESS_DENIED'; HttpStatus = 403; Pages = 0 }
        }
        Mock -ModuleName Inventory-APIm Write-ApimInventoryPair {
            param($OnErrorDetail)
            if ($null -ne $OnErrorDetail) { $OnErrorDetail.Invoke('Synthetic detail.') }
            throw 'OUTPUT_FAILED'
        }
        $eventsSeen = [Collections.Generic.List[string]]::new()
        $pair = $null
        { Invoke-ApimInventory -SourceResourceId $service -TargetResourceId $targetSvc -Directory $outDir -Data ([ref]$pair) -OnProgress {
            param($lvl, $msg)
            $eventsSeen.Add("${lvl}:$msg")
        } } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        @($eventsSeen | Where-Object { $_ -like 'INFO:*' }).Count | Should -BeGreaterThan 0
        @($eventsSeen | Where-Object { $_ -like 'OK:*' }).Count | Should -BeGreaterThan 0
        @($eventsSeen | Where-Object { $_ -like 'WARN:*' }).Count | Should -BeGreaterThan 0
        @($eventsSeen | Where-Object { $_ -like 'DEBUG:*' }).Count | Should -BeGreaterThan 0
        ($eventsSeen -join "`n") | Should -Match 'projection=INVALID_FIELD field=properties\.state'
        @($eventsSeen | Where-Object { $_ -like 'ERROR:Output validation failed: OUTPUT_FAILED' }).Count | Should -Be 1
        ($eventsSeen -join "`n") | Should -Not -Match 'Synthetic detail\.'
    }

    It 'treats dynamic policy expressions as WARN without downgrading inventory status to PARTIAL' {
        $targetSvc = $service.Replace('source-demo', 'target-demo')
        $outDir = Join-Path $TestDrive 'dynamic-warn-only'
        [void][IO.Directory]::CreateDirectory($outDir)
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($outDir, [IO.UnixFileMode]448) }
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $id = if ($Role -ceq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -ceq 'Service') {
                $Data.Value = @(@{ id = $id; name = $id.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2'; capacity = 1 }; properties = @{ hostnameConfigurations = @() } })
            } elseif ($Role -ceq 'Source' -and $ResourceType -ceq 'ServicePolicy') {
                $Data.Value = @(@{ id = "$id/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/policies'; properties = @{ format = 'xml'; value = '<policies><set-backend-service backend-id="@(SyntheticCanary)"/></policies>' } })
            }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; Pages = 1 }
        }
        $eventsSeen = [Collections.Generic.List[string]]::new()
        $pair = $null
        $status = Invoke-ApimInventory -SourceResourceId $service -TargetResourceId $targetSvc -Directory $outDir -Data ([ref]$pair) -OnProgress {
            param($lvl, $msg)
            $eventsSeen.Add("${lvl}:$msg")
        }
        $status | Should -BeExactly 'COMPLETE'
        $pair.Source.RelationshipState | Should -BeExactly 'COMPLETE'
        $pair.Source.Relationships.Resolution | Should -Contain 'DYNAMIC'
        ($eventsSeen -join "`n") | Should -Match 'WARN:\[Source\] Found \d+ dynamic policy expression\(s\)'
    }
}

Describe 'M4-5.3.3 ordered inventory detail consumption' {
    It 'handles <Case> without publishing unverified siblings' -ForEach @(
        @{Case='odd batch';Mode='pair';Limit=2;Calls=2;Complete=$true}
        @{Case='larger batch';Mode='pair';Limit=8;Calls=1;Complete=$true}
        @{Case='serial';Mode='pair';Limit=1;Calls=3;Complete=$true}
        @{Case='missing response';Mode='short';Limit=2;Calls=1;Complete=$false}
        @{Case='swapped response';Mode='swap';Limit=2;Calls=1;Complete=$false}
        @{Case='foreign identity';Mode='foreign';Limit=2;Calls=1;Complete=$false}
    ) {
        InModuleScope Inventory-APIm -Parameters @{mode=$Mode;limit=$Limit;calls=$Calls;complete=$Complete} {
            param($mode,$limit,$calls,$complete)
            $src='/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
            $script:batchMode=$mode
            $script:discovered=@(foreach ($id in 'one','two','three') {
                @{name=$id;id="$src/apis/$id";type='Microsoft.ApiManagement/service/apis';properties=@{path=$id;isCurrent=$true;apiRevision='1'}}
            })
            if ($mode -eq 'foreign') { $script:discovered[1].id='foreign' }
            Mock Invoke-ApimInventoryRead {
                if ($Operation -eq 'Discovery') { $Data.Value=$script:discovered }
                else {
                    $Data.Value=@($script:discovered | Where-Object { $_.name -eq $Identifiers.apiId })
                    if ($SecondIdentifiers -and $script:batchMode -ne 'short') {
                        $Data.Value += @($script:discovered | Where-Object { $_.name -eq $SecondIdentifiers.apiId })
                        foreach ($extra in $AdditionalIdentifiers) {
                            $Data.Value += @($script:discovered | Where-Object { $_.name -eq $extra.apiId })
                        }
                        if ($script:batchMode -eq 'swap') { [array]::Reverse($Data.Value) }
                    }
                }
                return @{Status='COMPLETE';Pages=1;Code=$null}
            }
            $ctx=@{Settings=(Get-ApimConfiguration -Overrides @{MaxDetailConcurrency=$limit})
                Read=@{SourceResourceId=$src;TargetResourceId=$src.Replace('source-demo','target-demo');Role='Source';ReadSession='synthetic'}
                Hints=[Collections.Generic.List[object]]::new()}
            $entry=(Get-ApimResourceCatalog).Resources.Where({$_.ResourceType -ceq 'Api'})[0]
            $data=$null
            $result=Read-InventoryScope -Context $ctx -Entry $entry -Data ([ref]$data)
            $result.Completeness | Should -Be $complete
            if ($complete) { $data.LocalId | Should -BeExactly @('one','two','three') }
            else { $data | Should -BeNullOrEmpty }
            Should -Invoke Invoke-ApimInventoryRead -ParameterFilter { $Operation -eq 'Detail' } -Times $calls -Exactly
        }
    }
}
