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
