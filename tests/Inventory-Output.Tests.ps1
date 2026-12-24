#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Inventory-Output.psm1" -Force -ErrorAction Stop
    Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force -ErrorAction Stop
    function Get-TestDirectory {
        $path = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]448) }
        return $path
    }
}
Describe 'Private inventory output' {
    BeforeEach {
        $script:dir = Get-TestDirectory
        $script:left = Join-Path $dir 'source.json'
        $script:right = Join-Path $dir 'target.json'
        $script:pair = 'stale'
        $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:targetId = $sourceId.Replace('source-demo','target-demo')
        $script:run = @{SourceResourceId=$sourceId;TargetResourceId=$targetId;Directory=$dir;Data=[ref]$script:pair}
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'};identity='SyntheticCanary'})
            }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
    }

    It 'publishes both role-bound envelopes with shared integrity and explicit gaps' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        Test-ApimInventoryPair -Directory $dir | Should -BeTrue
        $a = Get-Content -LiteralPath $left -Raw | ConvertFrom-Json -AsHashtable
        $b = Get-Content -LiteralPath $right -Raw | ConvertFrom-Json -AsHashtable
        $a.schemaVersion | Should -Be 2
        $a.serviceIdentity | Should -BeExactly $sourceId
        $b.serviceIdentity | Should -BeExactly $targetId
        $a.role | Should -BeExactly Source
        $b.role | Should -BeExactly Target
        $a.runId | Should -BeExactly $b.runId
        $a.pairSha256 | Should -Match '^[a-f0-9]{64}$'
        $a.pairSha256 | Should -BeExactly $b.pairSha256
        $a.status | Should -Be COMPLETE
        $a.collections.psbase.Count | Should -Be 76
        $a.collections.WorkspaceApi.State | Should -Be NOT_IMPLEMENTED
        $a.resources.Contains('WorkspaceApi') | Should -BeFalse
        $b.comparison.HasGaps | Should -BeFalse
        foreach ($path in $left,$right) {
            [IO.File]::ReadAllBytes($path)[0] | Should -Be 123
            [IO.File]::ReadAllText($path) | Should -Not -Match 'SyntheticCanary'
            if (-not $IsWindows) { [int][IO.File]::GetUnixFileMode($path) | Should -Be 384 }
        }
        @(Get-ChildItem -LiteralPath $dir -Force).Count | Should -Be 4
    }

    It 'persists only approved user labels privately and allows offline name and email selection' {
        Import-Module "$PSScriptRoot/../src/modules/Select-TuiModel.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Select-Tui.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Plan-Migration-APIm.psm1" -Force
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'}})
            } elseif ($ResourceType -eq 'User') {
                $users = @(
                    @{id="$base/users/demo-a";name='demo-a';type='Microsoft.ApiManagement/service/users';properties=@{email="$Role-label@example.invalid";firstName='SyntheticLabelFirst';lastName='SyntheticLabelLast';state='active';identities=@(@{provider='Aad';id='OpaqueCanary'});note='PrivateNoteCanary';password='PasswordCanary'}},
                    @{id="$base/users/demo-b";name='demo-b';type='Microsoft.ApiManagement/service/users';properties=@{email='';firstName='';lastName='';state='active'}},
                    @{id="$base/users/demo-c";name='demo-c';type='Microsoft.ApiManagement/service/users';properties=@{email='email-only@example.invalid';state='active'}}
                )
                $Data.Value = if ($Operation -eq 'Detail') { ,@($users | Where-Object name -eq $Identifiers.userId) } else { ,$users }
            } elseif ($Role -eq 'Source' -and $ResourceType -eq 'Api') {
                $Data.Value = @(@{id="$base/apis/demo-api";name='demo-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Demo API';path='demo';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}})
            } elseif ($Role -eq 'Source' -and $ResourceType -eq 'ApiRevision') {
                $Data.Value = @(@{apiId="$base/apis/demo-api;rev=1";apiRevision='1';isCurrent=$true;isOnline=$true})
            } elseif ($Role -eq 'Source' -and $ResourceType -eq 'Subscription') {
                $Data.Value = @(@{id="$base/subscriptions/sub-a";name='sub-a';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Sub A';scope='/apis/demo-api';ownerId="$base/users/demo-a";state='active'}})
            }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
        $messages = [Collections.Generic.List[string]]::new()
        Invoke-ApimInventory @run -OnProgress { param($level,$message) $messages.Add("$level $message") } | Should -Be COMPLETE
        Test-ApimInventoryPair -Directory $dir | Should -BeTrue
        foreach ($role in 'Source','Target') {
            $path = Join-Path $dir ($role.ToLowerInvariant()+'.json')
            $json = [IO.File]::ReadAllText($path)
            $row = ($json | ConvertFrom-Json -AsHashtable).resources.User | Where-Object LocalId -eq 'demo-a'
            $row.Metadata['properties.email'] | Should -BeExactly "$role-label@example.invalid"
            $row.Metadata['properties.firstName'] | Should -BeExactly 'SyntheticLabelFirst'
            $row.Metadata['properties.lastName'] | Should -BeExactly 'SyntheticLabelLast'
            $row.FieldAvailability['properties.email'] | Should -BeExactly PRESENT
            $json | Should -Not -Match 'OpaqueCanary|PrivateNoteCanary|PasswordCanary'
        }
        $state = New-ApimTuiSelectionState -Directory $dir
        $null = Switch-ApimTuiSelection -State $state -ArmId "$sourceId/apis/demo-api"
        $null = Set-ApimTuiFilter -State $state -TypeFilter User -FilterText 'SOURCE-LABEL@'
        $visible = Get-ApimTuiVisibleItem -State $state
        $visible.LocalId | Should -BeExactly 'demo-a'
        $visible.DisplayName | Should -Match 'SyntheticLabelFirst SyntheticLabelLast'
        (Format-ApimTuiScreen -State $state -Width 150 -Height 15) | Should -Match 'Source-label@example.invalid'
        $null = Set-ApimTuiFilter -State $state -FilterText 'syntheticlabellast'
        (Get-ApimTuiVisibleItem -State $state).LocalId | Should -BeExactly 'demo-a'
        ($state.Items | Where-Object LocalId -eq 'demo-b').DisplayName | Should -BeExactly 'Name/email unavailable'
        ($state.Items | Where-Object LocalId -eq 'demo-c').DisplayName | Should -Match 'email-only@example.invalid'
        (Save-ApimTuiSelection -State $state).IncludedCount | Should -Be 3
        $selection = [IO.File]::ReadAllText((Join-Path $dir 'selection.json'))
        ($selection | ConvertFrom-Json).include | Should -Contain "$sourceId/users/demo-a"
        $review = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$review)
        foreach ($content in $selection,(ConvertTo-Json $summary -Depth 8),($messages -join ' '),[IO.File]::ReadAllText((Join-Path $dir 'migration-private.log')),[IO.File]::ReadAllText((Join-Path $dir 'migration-ai.jsonl'))) {
            $content | Should -Not -Match 'SyntheticLabel|example\.invalid|OpaqueCanary|PrivateNoteCanary|PasswordCanary'
        }
    }

    It 'compares two real private synthetic inventory pairs without modifying either pair' {
        Import-Module "$PSScriptRoot/../src/modules/Validate-Migration-APIm.psm1" -Force
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $after = Get-TestDirectory
        $run.Directory = $after
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $files = @($left,$right,(Join-Path $after 'source.json'),(Join-Path $after 'target.json'))
        $hashes = @(foreach ($file in $files) { (Get-FileHash -LiteralPath $file).Hash })
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory $dir -InventoryDirectory $after
        $result.Status | Should -BeExactly OBSERVED_MATCH
        $result.Source.Retained | Should -Be 1
        $result.Target.Retained | Should -Be 1
        $result.Source.DeferredCollections | Should -BeGreaterThan 0
        @(foreach ($file in $files) { (Get-FileHash -LiteralPath $file).Hash }) | Should -Be $hashes
        (Compare-ApimInventorySnapshot -BaselineInventoryDirectory $after -InventoryDirectory $dir).Status | Should -BeExactly INVALID_INPUT
        (Compare-ApimInventorySnapshot -BaselineInventoryDirectory $dir -InventoryDirectory $dir).Status | Should -BeExactly INVALID_INPUT
    }

    It 'rejects an occupied <_> before any GET or new output' -ForEach 'source.json','target.json','source.json.pending','target.json.pending' {
        $file = Join-Path $dir $_
        [IO.File]::WriteAllText($file,'retain')
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 0 -Exactly
        [IO.File]::ReadAllText($file) | Should -BeExactly 'retain'
        $pair | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $dir -Force).Count | Should -Be 1
    }

    It 'rejects paths outside the trusted boundary before discovery' {
        [IO.File]::WriteAllText((Join-Path $dir '.git'),'gitdir: demo')
        foreach ($path in $dir,'.',"$dir/../unknown") {
            $run.Directory = $path
            { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        }
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 0 -Exactly
    }

    It 'rejects linked names and directories and broad Unix access' -Skip:$IsWindows {
        $alias = "$dir-link"
        [void][IO.Directory]::CreateSymbolicLink($alias,$dir)
        $run.Directory = $alias
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        $run.Directory = $dir
        [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]493)
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]448)
        [void][IO.File]::CreateSymbolicLink($right,(Join-Path $dir 'missing'))
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Should -Invoke Invoke-ApimInventoryRead -ModuleName Inventory-APIm -Times 0 -Exactly
    }

    It 'rejects a modified body, invalid UTF-8, a pending file and swapped roles' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $a = [IO.File]::ReadAllText($left)
        $b = [IO.File]::ReadAllText($right)
        [IO.File]::WriteAllText($left,$a.Replace('source-demo','foreign-demo'))
        Test-ApimInventoryPair $dir | Should -BeFalse
        [IO.File]::WriteAllBytes($left,[byte[]]@(255,254))
        Test-ApimInventoryPair $dir | Should -BeFalse
        [IO.File]::WriteAllText($left,$b)
        [IO.File]::WriteAllText($right,$a)
        Test-ApimInventoryPair $dir | Should -BeFalse
        [IO.File]::WriteAllText($left,$a)
        [IO.File]::WriteAllText($right,$b)
        Test-ApimInventoryPair $dir | Should -BeTrue
        [IO.File]::WriteAllText("$right.pending",'interrupted')
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'rejects cross-run pairing of individually valid envelopes' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $run.Directory = Get-TestDirectory
        Invoke-ApimInventory @run | Should -Be COMPLETE
        Test-ApimInventoryPair $run.Directory | Should -BeTrue
        [IO.File]::WriteAllBytes($left,[IO.File]::ReadAllBytes((Join-Path $run.Directory 'source.json')))
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'rejects file permissions weakened after publication' -Skip:$IsWindows {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        [IO.File]::SetUnixFileMode($right,[IO.UnixFileMode]420)
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'fails closed after the first move and retains evidence' {
        Mock -ModuleName Inventory-Output Publish-InventoryFile {
            if ($Path.EndsWith('target.json')) { throw 'SyntheticCanary' }
            [IO.File]::Move($Pending,$Path,$false)
        }
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        $pair | Should -BeNullOrEmpty
        Test-Path -LiteralPath $left | Should -BeTrue
        Test-Path -LiteralPath $right | Should -BeFalse
        Test-Path -LiteralPath "$right.pending" | Should -BeTrue
        Test-ApimInventoryPair $dir | Should -BeFalse
        $log = [IO.File]::ReadAllText((Join-Path $dir 'migration-ai.jsonl'))
        $log | Should -Match 'OUTPUT_FAILED'
        $log | Should -Not -Match 'SyntheticCanary|source-demo|target-demo'
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $left | Should -BeTrue
    }

    It 'never overwrites a competing writer after preflight' {
        Mock -ModuleName Inventory-Output Publish-InventoryFile {
            [IO.File]::WriteAllText($Path,'retain')
            [IO.File]::Move($Pending,$Path,$false)
        }
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        [IO.File]::ReadAllText($left) | Should -BeExactly 'retain'
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'blocks <_> before staging either file' -ForEach 'metadata','payload','count','identity','evidence','status','edge' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $other = Get-TestDirectory
        switch ($_) {
            metadata { $pair.Target.Resources.Service[0].Metadata['properties.value'] = 'SyntheticCanary' }
            payload { $pair.Source.Resources.Service[0].Metadata['sku.name'] = @{token='SyntheticCanary'} }
            count { $pair.Target.Collections.Service.ItemCount = 0 }
            identity { $pair.Target.Resources.Service[0].ArmId = $sourceId }
            evidence { $pair.Source.Capabilities.Extra = 'SyntheticCanary' }
            status {
                $pair.Target.Collections.Gateway.State = 'DENIED'
                $pair.Target.Collections.Gateway.Completeness = $false
                $pair.Target.Collections.Gateway.ItemCount = $null
                $pair.Target.Capabilities.Collections.Gateway.ReadState = 'DENIED'
                $pair.Target.Capabilities.Collections.Gateway.Presence = 'UNKNOWN'
                $pair.Target.Capabilities.Collections.Gateway.Count = $null
                $pair.Target.Issues += @{Code='INCOMPLETE_COLLECTION';ResourceType='Gateway'}
                $pair.Comparison.HasGaps = $true
                $pair.Status = 'COMPLETE'
            }
            edge { $pair.Source.Relationships = @(@{secret='SyntheticCanary'}) }
        }
        { Write-ApimInventoryPair -Inventory $pair -Directory $other -SourceId $sourceId -TargetId $targetId } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        @(Get-ChildItem -LiteralPath $other -Force).Count | Should -Be 0
    }

    It 'detects a changed first file while the second is being published' {
        Mock -ModuleName Inventory-Output Publish-InventoryFile {
            [IO.File]::Move($Pending,$Path,$false)
            if ($Path.EndsWith('target.json')) {
                [IO.File]::AppendAllText((Join-Path ([IO.Path]::GetDirectoryName($Path)) 'source.json'),' ')
            }
        }
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        $pair | Should -BeNullOrEmpty
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'does not accept inventory schema <_> even with a matching checksum' -ForEach 1,3 {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $bodies = @{}
        foreach ($role in 'Source','Target') {
            $file = Join-Path $dir ($role.ToLowerInvariant()+'.json')
            $text = [IO.File]::ReadAllText($file).Replace('"schemaVersion":2',('"schemaVersion":'+$_))
            $bodies[$role] = $text.Substring(0,$text.LastIndexOf(',"pairSha256"')) + '}'
        }
        $digest = InModuleScope Inventory-Output -Parameters @{Values=$bodies} { param($Values) Get-PairDigest $Values }
        foreach ($role in 'Source','Target') {
            $file = Join-Path $dir ($role.ToLowerInvariant()+'.json')
            [IO.File]::WriteAllText($file,$bodies[$role].Substring(0,$bodies[$role].Length-1)+',"pairSha256":"'+$digest+'"}')
        }
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'records failed service reads as gaps without carrying stale objects' {
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            @{Status='DENIED';Code='ACCESS_DENIED';Pages=0}
        }
        Invoke-ApimInventory @run | Should -Be PARTIAL
        Test-ApimInventoryPair $dir | Should -BeTrue
        $body = Get-Content -LiteralPath $left -Raw | ConvertFrom-Json -AsHashtable
        $body.resources.psbase.Count | Should -Be 0
        $body.collections.Service.State | Should -Be DENIED
        $body.capabilities.Sku | Should -Be UNKNOWN
    }
    It 'fails if publication leaves a pending sibling' {
        Mock -ModuleName Inventory-Output Publish-InventoryFile {
            [IO.File]::Move($Pending,$Path,$false)
            [IO.File]::WriteAllText($Pending,'unexpected')
        }
        { Invoke-ApimInventory @run } | Should -Throw -ExpectedMessage OUTPUT_FAILED
        $pair | Should -BeNullOrEmpty
        Test-ApimInventoryPair $dir | Should -BeFalse
    }

    It 'rejects mixed runs even with individually valid bodies' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $bodies = @{}
        foreach ($role in 'Source','Target') {
            $path = Join-Path $dir ($role.ToLowerInvariant()+'.json')
            $body = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -DateKind String
            $body.Remove('pairSha256')
            if ($role -eq 'Target') { $body.runId=[guid]::NewGuid().ToString() }
            $bodies[$role] = ConvertTo-Json -InputObject $body -Depth 32 -Compress
        }
        InModuleScope Inventory-Output -Parameters @{PairText=$bodies} {
            param($PairText)
            $PairText.Count | Should -Be 2
            { Assert-InventoryPairContent $PairText } | Should -Throw -ExpectedMessage 'Mixed pair.'
        }
    }

    It 'rejects a forged COMPLETE pair with genuine recomputed incomplete evidence' {
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'}})
            }
            if ($ResourceType -eq 'Api' -and $Role -eq 'Target') { return @{Status='DENIED';Pages=0;Code='ACCESS_DENIED'} }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
        Invoke-ApimInventory @run | Should -Be PARTIAL
        $bodies = @{}
        foreach ($role in 'Source','Target') {
            $body = Get-Content -Raw -LiteralPath (Join-Path $dir ($role.ToLowerInvariant()+'.json')) | ConvertFrom-Json -AsHashtable -DateKind String
            $body.Remove('pairSha256')
            $body.status = 'COMPLETE'
            $bodies[$role] = ConvertTo-Json -InputObject $body -Depth 32 -Compress
        }
        InModuleScope Inventory-Output -Parameters @{PairText=$bodies} {
            param($PairText)
            $PairText.Count | Should -Be 2
            { Assert-InventoryPairContent $PairText } | Should -Throw -ExpectedMessage 'Hidden gap.'
        }
    }

    It 'rejects inconsistent collection and dependency evidence' {
        Invoke-ApimInventory @run | Should -Be COMPLETE
        $body = Get-Content -LiteralPath $left -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        $body.Remove('pairSha256')
        InModuleScope Inventory-Output -Parameters @{Envelope=$body} {
            param($Envelope)
            $config = Get-ApimConfiguration
            $catalog = Get-ApimResourceCatalog
            $check = { Assert-InventoryBody $Envelope Source $config $catalog }
            $check | Should -Not -Throw
            $gap = $Envelope.collections.WorkspaceApi
            $gap.PageCount = -1L
            $check | Should -Throw -ExpectedMessage 'Invalid collection.'
            $gap.PageCount = 0L
            $gap.ItemCount = 0L
            $check | Should -Throw -ExpectedMessage 'Invalid gap.'
            $gap.ItemCount = $null
            $edge = @{From=$Envelope.serviceIdentity;To=$null;Kind='Other';Required=$true;Resolution='RESOLVED';Provenance=@('Other');LinkIds=@()}
            $Envelope.relationships = @($edge)
            $check | Should -Throw -ExpectedMessage 'Invalid edge.'
            $edge.Kind = 'Parent'
            $check | Should -Throw -ExpectedMessage 'Invalid dependency.'
            $edge.Resolution = 'MISSING'
            $check | Should -Throw -ExpectedMessage 'Invalid dependency gap.'
            $edge.Required = 'UNKNOWN'
            $check | Should -Throw -ExpectedMessage 'Invalid provenance.'
            $edge.Provenance = @('Hierarchy')
            $check | Should -Not -Throw
        }
        $detailMsg = $null
        $svcA = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.ApiManagement/service/src-demo'
        $svcB = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.ApiManagement/service/tgt-demo'
        { Write-ApimInventoryPair -Inventory @{ Source = @{}; Target = @{} } -Directory $TestDrive -SourceId $svcA -TargetId $svcB -OnErrorDetail { param($m) $script:detailMsg = $m } } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        $script:detailMsg | Should -BeExactly OUTPUT_FAILED
    }

}

Describe 'Projection invariants' {
    It 'rejects substituted keys, non-string IDs and traversal' {
        InModuleScope Inventory-Output {
            { Assert-Shape @{other=1} @('type') } | Should -Throw -ExpectedMessage 'Missing field.'
            { Assert-ScopedId 1 '/demo' } | Should -Throw -ExpectedMessage 'Invalid identity.'
            { Assert-ScopedId '/demo/../other' '/demo' } | Should -Throw -ExpectedMessage 'Invalid segment.'
        }
    }

    It 'rejects invalid service identity, maps and state transitions' {
        InModuleScope Inventory-Output {
            $config = Get-ApimConfiguration
            $entry = (Get-ApimResourceCatalog).Resources | Where-Object ResourceType -eq Service
            $fields = @{}
            foreach ($key in $entry.MetadataFields) { $fields[$key]='MISSING' }
            $item = @{
                Type='Service';LocalId='demo';ArmId='/demo';ParentId=$null;Scope=$entry.Scope
                Metadata=@{};References=@{};FieldAvailability=$fields
            }
            $check = { Assert-ResourceProjection $item $entry '/demo' $config }
            $check | Should -Throw -ExpectedMessage 'Required leaf.'
            $fields['sku.name']='PRESENT'
            $check | Should -Throw -ExpectedMessage 'Missing leaf.'
            $fields['sku.name']='OTHER'
            $check | Should -Throw -ExpectedMessage 'Invalid field state.'
            $item.Metadata=$null
            $check | Should -Throw -ExpectedMessage 'Invalid projection.'
            $item.FieldAvailability=$null
            $check | Should -Throw -ExpectedMessage 'Invalid availability.'
            $item.ParentId='/demo'
            $check | Should -Throw -ExpectedMessage 'Invalid service.'
            $item.LocalId='other'
            $check | Should -Throw -ExpectedMessage 'Invalid ID.'
            $item.Type='Api'
            $check | Should -Throw -ExpectedMessage 'Invalid resource.'
        }
    }

    It 'requires explicit memory-only exclusion for schema documents' {
        InModuleScope Inventory-Output {
            $entry = (Get-ApimResourceCatalog).Resources | Where-Object ResourceType -eq ServiceSchema
            $item = @{
                Type='ServiceSchema';LocalId='a';ArmId='/demo/schemas/a';ParentId='/demo';Scope=$entry.Scope
                Metadata=@{};References=@{};FieldAvailability=@{'properties.document'='MISSING';'properties.schemaType'='MISSING'}
            }
            { Assert-ResourceProjection $item $entry '/demo' (Get-ApimConfiguration) } | Should -Throw -ExpectedMessage 'Invalid exclusion.'
        }
    }
}
