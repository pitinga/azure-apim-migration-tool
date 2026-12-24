#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Plan-Migration-APIm.psm1" -Force
    $source = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo"
    $script:target = $source.Replace('source-demo','target-demo')
    $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'pair')).FullName
    if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]448) }
    $path = Join-Path $dir 'selection.json'
    $script:id = "$source/groups/demo"
    function Write-TestRequest {
        param($Content)
        [IO.File]::WriteAllText($path,$Content)
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]384) }
    }
}

Describe 'Pair-bound offline selection' {
    BeforeAll {
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'}})
            } elseif ($ResourceType -eq 'Group') {
                $Data.Value = @(@{id="$base/groups/demo";name='demo';type='Microsoft.ApiManagement/service/groups';properties=@{type='custom'}})
            }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
        $pair = $null
        $result = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dir -Data ([ref]$pair)
        $result | Should -Be COMPLETE
        $digest = (Get-Content -LiteralPath (Join-Path $dir 'source.json') -Raw | ConvertFrom-Json).pairSha256
        $script:request = @{pairSha256=$digest;include=@($script:id);exclude=@()}
    }
    BeforeEach { $script:details = 'stale' }

    It 'keeps both files unchanged, exposes no IDs and never infers equivalence' {
        Write-TestRequest ($script:request | ConvertTo-Json)
        $files = @(Get-ChildItem -LiteralPath $dir -File)
        $before = ($files | Get-FileHash).Hash
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$script:details)
        $summary.TargetOccupied | Should -Be 1
        $summary.TargetUnknown | Should -Be 0
        $summary.Compatibility.ProjectionMatches | Should -Be 1
        $summary.Compatibility.DirectBlockers | Should -Be 1
        $summary.Compatibility.PotentialCollisions | Should -Be 0
        $summary.TargetNotObserved | Should -Be 0
        $summary.Selected | Should -Be 1
        $summary.Dependencies | Should -Be 0
        $summary.Status | Should -Be BLOCKED
        $summary.Executable | Should -BeFalse
        $summary.InventoryStatus | Should -Be COMPLETE
        ($summary | ConvertTo-Json) | Should -Not -Match 'source-demo|target-demo|groups|subscriptions|pairSha256'
        $script:details.Items[0].TargetEvidence | Should -Be ID_OCCUPIED
        $script:details.Compatibility.Items[0].ReuseAuthorized | Should -BeFalse
        $script:details.Compatibility.WriteSupport | Should -Be UNKNOWN
        $script:details.Items[0].TargetId | Should -BeExactly "$script:target/groups/demo"
        (Get-ChildItem -LiteralPath $dir -File | Get-FileHash).Hash | Should -BeExactly $before
    }

    It 'blocks <_> without stale data' -ForEach 'wrongPair','duplicate','overlap','empty','service','unknown','foreign','wildcard','extra','duplicateKey','oversized','badJson','missingPair' {
        $case = $_
        $inputCopy = $script:request.Clone()
        switch ($case) {
            wrongPair { $inputCopy.pairSha256='stale' }
            duplicate { $inputCopy.include=@($script:id,$script:id.ToUpperInvariant()) }
            overlap { $inputCopy.exclude=@($script:id) }
            empty { $inputCopy.include=@() }
            service { $inputCopy.include=@($source) }
            unknown { $inputCopy.exclude=@("$source/groups/missing") }
            foreign { $inputCopy.include=@("$script:target/groups/demo") }
            wildcard { $inputCopy.include=@("$source/groups/*") }
            extra { $inputCopy.force=$true }
        }
        $json = $inputCopy | ConvertTo-Json -Compress
        if ($case -eq 'duplicateKey') { $json='{"include":[],'+$json.Substring(1) }
        if ($case -eq 'oversized') { $json='x' * (1MB+1) }
        if ($case -eq 'badJson') { $json='SyntheticCanary' }
        Write-TestRequest $json
        $location = if ($case -eq 'missingPair') { $TestDrive } else { $dir }
        { Get-ApimSelectionReview -Directory $location -Data ([ref]$script:details) } | Should -Throw -ExpectedMessage SELECTION_FAILED
        $script:details | Should -BeNullOrEmpty
    }

    It 'runs the standalone review with no CLI and returns a blocked exit code' {
        Write-TestRequest ($script:request | ConvertTo-Json)
        $package = & "$PSScriptRoot/../scripts/Build-Distribution.ps1" -OutputDirectory $TestDrive
        $pwsh = (Get-Process -Id $PID).Path
        $saved = $env:PATH
        try {
            $env:PATH = $TestDrive
            $text = & $pwsh -NoProfile -NonInteractive -File $package.Path -Mode AnalyzeSelection -InventoryDirectory $dir
            $LASTEXITCODE | Should -Be 2
            ($text -join ' ') | Should -Match 'BLOCKED'
            ($text -join ' ') | Should -Not -Match 'source-demo|target-demo|groups|subscriptions'
        } finally { $env:PATH = $saved }
    }
}

Describe 'Reachable dependency graph' {
    It 'separates shared dependencies, missing evidence, exclusions, cycles and incomplete targets' {
        InModuleScope Plan-Migration-APIm {
            $resources = @(foreach ($name in 'a','b','c','d','e') { @{Type='Group';ArmId="/source/$name"} })
            $graph = @(
                @{From='/source/a';To='/source/b';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/a';To='/source/c';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/b';To='/source/d';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/c';To='/source/d';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/b';To='/source/e';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/c';To='/source/missing';Kind='Group';Resolution='RESOLVED'}
                @{From='/source/b';To=$null;Kind='Expression';Resolution='DYNAMIC'}
                @{From='/source/c';To='/source/apis';Kind='AllApis';Resolution='RESOLVED'}
            )
            $pair = @{
                Digest='demo'
                Source=@{resources=@{Group=$resources;GroupMember=@($resources[0])};relationships=$graph;serviceIdentity='/source';status='PARTIAL';relationshipState='PARTIAL'}
                Target=@{resources=@{};serviceIdentity='/target';collections=@{Group=@{Completeness=$true}}}
            }
            $request = @{include=@('/source/a');exclude=@('/source/e')}
            $review = Get-DependencyReview $pair $request (Get-ApimConfiguration)
            $review.Items.Count | Should -Be 4
            $review.HasCycle | Should -BeFalse
            $review.Items[3].Explicit | Should -BeFalse
            $review.Items[3].TargetEvidence | Should -Be NOT_OBSERVED
            $review.Issues.Reason | Should -Be @('EXCLUDED','DYNAMIC','UNAVAILABLE','BROAD_SCOPE')
            $pair.Source.relationships += @{From='/source/d';To='/source/a';Kind='Group';Resolution='RESOLVED'}
            $pair.Target.collections.Group.Completeness=$false
            $cycle = Get-DependencyReview $pair $request (Get-ApimConfiguration)
            $cycle.HasCycle | Should -BeTrue
            $cycle.Items[0].TargetEvidence | Should -Be UNKNOWN
            $cycle.Executable | Should -BeFalse
        }
    }
}

Describe 'Physical link dependencies' {
    It 'treats relative and absent reference fields as review evidence' {
        InModuleScope Plan-Migration-APIm {
            $link = @{Type='ProductApiLink';ArmId='/source/products/p/apiLinks/l';ParentId='/source/products/p';References=@{'properties.apiId'='/apis/a'}}
            $pair = @{
                Digest='demo'
                Source=@{
                    resources=@{
                        Product=@(@{Type='Product';ArmId='/source/products/p'})
                        Api=@(@{Type='Api';ArmId='/source/apis/a'})
                        ProductApiLink=@($link)
                    }
                    relationships=@();serviceIdentity='/source';status='PARTIAL';relationshipState='PARTIAL'
                }
                Target=@{
                    resources=@{};serviceIdentity='/target'
                    collections=@{Product=@{Completeness=$true};Api=@{Completeness=$true};ProductApiLink=@{Completeness=$true}}
                }
            }
            $request = @{include=@($link.ArmId);exclude=@()}
            $review = Get-DependencyReview -Pair $pair -Request $request -Settings (Get-ApimConfiguration)
            ($review.Items | Where-Object Type -eq ProductApiLink).Dependencies | Should -Be @('/source/products/p','/source/apis/a')
            $link.References['properties.apiId']=$null
            $review = Get-DependencyReview -Pair $pair -Request $request -Settings (Get-ApimConfiguration)
            $review.Issues.Reason | Should -Contain MISSING
            $review.Items.Count | Should -Be 2
            $review.Executable | Should -BeFalse
        }
    }
}

Describe 'API bundle derivation' {
    It 'includes owned descendants and reverse tag links, but not optional access or other API roots' {
        InModuleScope Plan-Migration-APIm {
            $api='/source/apis/a'; $other='/source/apis/b'; $op="$api/operations/read"; $tag='/source/tags/shared'
            $policy="$op/policies/policy"; $link="$tag/operationLinks/l"; $otherLink="$tag/apiLinks/other"; $nv='/source/namedValues/n'
            $resources=@{
                Api=@(@{Type='Api';ArmId=$api;ParentId='/source'},@{Type='Api';ArmId=$other;ParentId='/source'})
                Operation=@(@{Type='Operation';ArmId=$op;ParentId=$api})
                OperationPolicy=@(@{Type='OperationPolicy';ArmId=$policy;ParentId=$op})
                NamedValue=@(@{Type='NamedValue';ArmId=$nv;ParentId='/source'})
                Tag=@(@{Type='Tag';ArmId=$tag;ParentId='/source'})
                TagOperationLink=@(@{Type='TagOperationLink';ArmId=$link;ParentId=$tag;References=@{'properties.operationId'='/apis/a/operations/read'}})
                TagApiLink=@(@{Type='TagApiLink';ArmId=$otherLink;ParentId=$tag;References=@{'properties.apiId'=$other}})
                Subscription=@(@{Type='Subscription';ArmId='/source/subscriptions/s';ParentId='/source'})
            }
            $edges=@(
                @{From=$op;To=$api;Kind='Parent';Resolution='RESOLVED'}
                @{From=$policy;To=$op;Kind='Parent';Resolution='RESOLVED'}
                @{From=$policy;To=$nv;Kind='NamedValue';Resolution='RESOLVED'}
            )
            $collections=@{}; foreach($type in $resources.Keys){$collections[$type]=@{Completeness=$true}}
            $pair=@{Digest='demo';Source=@{resources=$resources;relationships=$edges;serviceIdentity='/source';status='COMPLETE';relationshipState='COMPLETE'};Target=@{resources=@{};serviceIdentity='/target';collections=$collections}}
            $review=Get-DependencyReview $pair @{include=@($api);exclude=@()} (Get-ApimConfiguration)
            $review.Items.SourceId | Should -HaveCount 6
            foreach($id in $api,$op,$policy,$nv,$tag,$link){$review.Items.SourceId | Should -Contain $id}
            $review.Items.SourceId | Should -Not -Contain $other
            $review.Items.SourceId | Should -Not -Contain $otherLink
            $review.Items.Type | Should -Not -Contain Subscription
            $review.HasCycle | Should -BeFalse
        }
    }
}

Describe 'API root selection boundaries' {
    It 'blocks an API reached only through optional access instead of inferring operator consent' {
        InModuleScope Plan-Migration-APIm {
            $api='/source/apis/a'; $product='/source/products/p'
            $pair=@{
                Digest='demo'
                Source=@{resources=@{Api=@(@{Type='Api';ArmId=$api;ParentId='/source'});Product=@(@{Type='Product';ArmId=$product;ParentId='/source'})};relationships=@(@{From=$product;To=$api;Kind='ProductApi';Resolution='RESOLVED'});serviceIdentity='/source';status='COMPLETE';relationshipState='COMPLETE'}
                Target=@{resources=@{};serviceIdentity='/target';collections=@{Api=@{Completeness=$true};Product=@{Completeness=$true}}}
            }
            $review=Get-DependencyReview $pair @{include=@($product);exclude=@()} (Get-ApimConfiguration)
            @($review.Issues | ForEach-Object Reason) | Should -Contain 'API_ROOT_NOT_SELECTED'
            $review.Executable | Should -BeFalse
            $review=Get-DependencyReview $pair @{include=@($product,$api);exclude=@()} (Get-ApimConfiguration)
            $review.Issues | Should -BeNullOrEmpty
        }
    }

    It 'blocks incomplete mandatory collections and incomplete tag evidence for the selected API only' {
        InModuleScope Plan-Migration-APIm {
            $settings=Get-ApimConfiguration
            $api='/source/apis/a'
            $review=@{Items=@(@{Type='Api';SourceId=$api})}
            $pair=@{Source=@{serviceIdentity='/source';collections=@{TagApiLink=@{Completeness=$false};TagOperationLink=@{Completeness=$true}}}}
            $scope=@{Source=@{
                Children=@(@{ParentId=$api;Type='Operation';CollectionState='DENIED'},@{ParentId='/source/apis/ab';Type='ApiSchema';CollectionState='DENIED'},@{ParentId='/source/products/p';Type='ProductApi';CollectionState='DENIED'})
                Associations=@(@{From="$api/operations/read";Kind='OperationTag';Evidence='VIEW_ONLY'},@{From='/source/apis/ab';Kind='ApiTag';Evidence='VIEW_ONLY'},@{From='/source/tags/t1';Kind='ApiTag';Evidence='VIEW_ONLY'})
            }}
            $issues=Get-ApiBundleEvidenceIssue -Review $review -Pair $pair -Scope $scope -Settings $settings
            $issues.Kind | Should -HaveCount 3
            $issues.Kind | Should -Contain Operation
            $issues.Kind | Should -Contain TagApiLink
            $issues.Reason | Should -Contain 'INCOMPLETE_TAG_ASSOCIATION'
            $issues.From | Should -Be @($api,$api,$api)
        }
    }

    It 'separates ApiRelease history from API bundles and blocks direct ApiRelease activation' {
        InModuleScope Plan-Migration-APIm {
            $api='/source/apis/a'; $rel="$api/releases/r1"
            $resources=@{
                Api=@(@{Type='Api';ArmId=$api;ParentId='/source'})
                ApiRelease=@(@{Type='ApiRelease';ArmId=$rel;ParentId=$api})
            }
            $collections=@{Api=@{Completeness=$true};ApiRelease=@{Completeness=$true}}
            $pair=@{Digest='demo';Source=@{resources=$resources;relationships=@();serviceIdentity='/source';status='COMPLETE';relationshipState='COMPLETE'};Target=@{resources=@{};serviceIdentity='/target';collections=$collections}}
            $bundleReview = Get-DependencyReview $pair @{include=@($api);exclude=@()} (Get-ApimConfiguration)
            $bundleReview.ReleaseHistoryCount | Should -Be 1
            $bundleReview.Items.SourceId | Should -Not -Contain $rel
            $bundleReview.Issues | Should -BeNullOrEmpty

            $directReview = Get-DependencyReview $pair @{include=@($rel);exclude=@()} (Get-ApimConfiguration)
            $directReview.Issues.Reason | Should -Contain 'RELEASE_ACTIVATION_EXCLUDED'
            $directReview.Executable | Should -BeFalse
        }
    }

    It 'skips tag links with missing API endpoint references in Get-ApimApiBundleIndex' {
        Import-Module "$PSScriptRoot/../src/modules/Configuration.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Resource-Identity.psm1" -Force
        $cfg = Get-ApimConfiguration
        $catEntries = @{}
        foreach ($entry in (Get-ApimResourceCatalog).Resources) { $catEntries[$entry.ResourceType] = $entry }
        InModuleScope Resource-Identity -Parameters @{ settings = $cfg; entries = $catEntries } {
            param($settings, $entries)
            $sourceIndex = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
            $sourceIndex.Add('/source/apis/a', @{Type='Api';ArmId='/source/apis/a';ParentId='/source'})
            $sourceIndex.Add('/source/tags/t1/apiLinks/broken', @{Type='TagApiLink';ArmId='/source/tags/t1/apiLinks/broken';ParentId='/source/tags/t1';References=@{'properties.apiId'=$null}})
            $bundleIndex = Get-ApimApiBundleIndex $sourceIndex $entries '/source' $settings
            $bundleIndex.Owners.ContainsKey('/source/tags/t1/apiLinks/broken') | Should -BeFalse

            $sourceIndex.Add('/source/products/p1', @{Type='Product';ArmId='/source/products/p1';ParentId='/source'})
            $sourceIndex.Add('/source/products/p1/policies/policy', @{Type='ProductPolicy';ArmId='/source/products/p1/policies/policy';ParentId='/source/products/p1'})
            $sourceIndex.Add('/source/tags/t1/productLinks/ok', @{Type='TagProductLink';ArmId='/source/tags/t1/productLinks/ok';ParentId='/source/tags/t1';References=@{'properties.productId'='/products/p1'}})
            $sourceIndex.Add('/source/tags/t1/productLinks/broken', @{Type='TagProductLink';ArmId='/source/tags/t1/productLinks/broken';ParentId='/source/tags/t1';References=@{'properties.productId'=$null}})
            $prodBundle = Get-ApimProductBundleIndex $sourceIndex $entries '/source' $settings
            $prodBundle.Owners['/source/products/p1/policies/policy'] | Should -BeExactly '/source/products/p1'
            $prodBundle.Owners['/source/tags/t1/productLinks/ok'] | Should -BeExactly '/source/products/p1'
            $prodBundle.Owners.ContainsKey('/source/tags/t1/productLinks/broken') | Should -BeFalse
        }
    }

    It 'expands owned Product children and reports excluded Product children in Get-DependencyReview' {
        InModuleScope Plan-Migration-APIm {
            $api = '/source/apis/a'; $prod = '/source/products/p'; $pol = "$prod/policies/policy"
            $apiLink = "$prod/apiLinks/l1"; $tag = '/source/tags/t1'; $tagLink = "$tag/productLinks/pl1"
            $resources = @{
                Api = @(@{Type='Api';ArmId=$api;ParentId='/source'})
                Product = @(@{Type='Product';ArmId=$prod;ParentId='/source'})
                ProductPolicy = @(@{Type='ProductPolicy';ArmId=$pol;ParentId=$prod})
                ProductApiLink = @(@{Type='ProductApiLink';ArmId=$apiLink;ParentId=$prod;References=@{'properties.apiId'='/apis/a'}})
                Tag = @(@{Type='Tag';ArmId=$tag;ParentId='/source'})
                TagProductLink = @(@{Type='TagProductLink';ArmId=$tagLink;ParentId=$tag;References=@{'properties.productId'='/products/p'}})
            }
            $collections = @{}; foreach ($t in $resources.Keys) { $collections[$t] = @{Completeness=$true} }
            $pair = @{Digest='demo';Source=@{resources=$resources;relationships=@(@{From=$prod;To=$api;Kind='ProductApi';Resolution='RESOLVED'});serviceIdentity='/source';status='COMPLETE';relationshipState='COMPLETE'};Target=@{resources=@{};serviceIdentity='/target';collections=$collections}}
            $rev = Get-DependencyReview $pair @{include=@($api,$prod);exclude=@()} (Get-ApimConfiguration)
            foreach ($id in $api,$prod,$pol,$apiLink,$tag,$tagLink) { $rev.Items.SourceId | Should -Contain $id }
            $rev.Issues | Should -BeNullOrEmpty

            $revExcl = Get-DependencyReview $pair @{include=@($api,$prod);exclude=@($pol)} (Get-ApimConfiguration)
            $revExcl.Issues.Reason | Should -Contain 'EXCLUDED'
        }
    }
}
