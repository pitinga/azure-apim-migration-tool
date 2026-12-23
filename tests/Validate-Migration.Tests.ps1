#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Logging.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Plan-Approval.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Validate-Migration-APIm.psm1" -Force
    $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-apim'
    $script:targetId = '/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-apim'

    function Get-TempValDir {
        $d = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($d, [IO.UnixFileMode]448) }
        return $d
    }

    function Get-ValReviewItemList {
        $src = $script:sourceId
        $tgt = $script:targetId
        return @(
            [pscustomobject]@{ Type = 'NamedValue'; SourceId = "$src/namedValues/nv-1"; TargetId = "$tgt/namedValues/nv-1" }
            [pscustomobject]@{ Type = 'User'; SourceId = "$src/users/user-1"; TargetId = "$tgt/users/user-1" }
            [pscustomobject]@{ Type = 'Group'; SourceId = "$src/groups/grp-1"; TargetId = "$tgt/groups/grp-1" }
            [pscustomobject]@{ Type = 'Api'; SourceId = "$src/apis/api-1"; TargetId = "$tgt/apis/api-1" }
            [pscustomobject]@{ Type = 'Operation'; SourceId = "$src/apis/api-1/operations/op-1"; TargetId = "$tgt/apis/api-1/operations/op-1" }
            [pscustomobject]@{ Type = 'ApiPolicy'; SourceId = "$src/apis/api-1/policies/policy"; TargetId = "$tgt/apis/api-1/policies/policy" }
            [pscustomobject]@{ Type = 'Product'; SourceId = "$src/products/prod-1"; TargetId = "$tgt/products/prod-1" }
            [pscustomobject]@{ Type = 'ProductGroupLink'; SourceId = "$src/products/prod-1/groups/grp-1"; TargetId = "$tgt/products/prod-1/groups/grp-1" }
            [pscustomobject]@{ Type = 'ProductApiLink'; SourceId = "$src/products/prod-1/apis/api-1"; TargetId = "$tgt/products/prod-1/apis/api-1" }
            [pscustomobject]@{ Type = 'Subscription'; SourceId = "$src/subscriptions/sub-1"; TargetId = "$tgt/subscriptions/sub-1" }
        )
    }

    function Get-MockLiveState {
        param([string] $Role)
        $svc = if ($Role -ceq 'Source') { $script:sourceId } else { $script:targetId }
        return @{
            NamedValue       = @{ id = "$svc/namedValues/nv-1"; properties = @{ displayName = 'nv-1'; secret = $true; value = 'IgnoredPlainForSecret' } }
            User             = @{ id = "$svc/users/user-1"; properties = @{ email = 'dev@example.invalid'; firstName = 'Dev'; lastName = 'One'; state = 'active' } }
            Group            = @{ id = "$svc/groups/grp-1"; properties = @{ displayName = 'Custom'; type = 'custom' } }
            GroupMember      = @( @{ id = "$svc/users/user-1" } )
            Api              = @{ id = "$svc/apis/api-1"; properties = @{ displayName = 'Demo API'; path = 'demo'; protocols = @('https'); type = 'http'; subscriptionRequired = $true } }
            Operation        = @{ id = "$svc/apis/api-1/operations/op-1"; properties = @{ displayName = 'Get'; method = 'GET'; urlTemplate = '/items' } }
            ApiPolicy        = @{ id = "$svc/apis/api-1/policies/policy"; properties = @{ format = 'rawxml'; value = '<policies/>' } }
            Product          = @{ id = "$svc/products/prod-1"; properties = @{ displayName = 'Demo Prod'; subscriptionRequired = $true; state = 'published' } }
            ProductGroupLink = if ($Role -ceq 'Target') {
                @( @{ id = "$svc/products/prod-1/groups/administrators" }, @{ id = "$svc/products/prod-1/groups/grp-1" } )
            } else {
                @( @{ id = "$svc/products/prod-1/groups/grp-1" } )
            }
            ProductApiLink   = @( @{ id = "$svc/products/prod-1/apis/api-1" } )
            Subscription     = @{ id = "$svc/subscriptions/sub-1"; properties = @{ displayName = 'Demo Sub'; scope = "$svc/products/prod-1"; ownerId = "$svc/users/user-1"; state = 'active' } }
        }
    }
}

Describe 'M3-6 Validate-Migration-APIm read-only & secret-safe validation' {
    BeforeEach {
        $script:invDir = Get-TempValDir
        $script:logDir = Get-TempValDir
        $script:srcState = Get-MockLiveState 'Source'
        $script:tgtState = Get-MockLiveState 'Target'
        $script:srcKeys = @{ primaryKey = 'SyntheticValPrimaryCanary'; secondaryKey = 'SyntheticValSecondaryCanary' }
        $script:tgtKeys = @{ primaryKey = 'SyntheticValPrimaryCanary'; secondaryKey = 'SyntheticValSecondaryCanary' }

        Mock -ModuleName Validate-Migration-APIm Get-ApimSelectionReview {
            if ($null -ne $Data) {
                $Data.Value = [pscustomobject]@{
                    SourceServiceId = $script:sourceId
                    TargetServiceId = $script:targetId
                    Items           = (Get-ValReviewItemList)
                }
            }
            return [pscustomobject]@{ Status = 'BLOCKED' }
        }
        Mock -ModuleName Validate-Migration-APIm Test-ApimInventoryPair {
            if ($null -ne $Data) {
                $src = $script:sourceId
                $Data.Value = @{
                    Source = @{ resources = @{}; relationships = @(@{ Kind = 'GroupMember'; Resolution = 'RESOLVED'; From = "$src/groups/grp-1"; To = "$src/users/user-1" }) }
                    Target = @{ resources = @{}; relationships = @(); collections = @{ GroupMember = @{ Completeness = $true } } }
                }
            }
            return 'COMPLETE'
        }
        Mock -ModuleName Validate-Migration-APIm Get-ApimPlanningResourceIndex {
            $src = $script:sourceId
            return @{
                "$src/groups/grp-1/users/user-1"    = [pscustomobject]@{ ParentId = "$src/groups/grp-1"; ArmId = "$src/users/user-1"; References = @{} }
                "$src/products/prod-1/groups/grp-1" = [pscustomobject]@{ ParentId = "$src/products/prod-1"; ArmId = "$src/products/prod-1/groups/grp-1"; References = @{ 'properties.groupId' = "$src/groups/grp-1" } }
                "$src/products/prod-1/apis/api-1"   = [pscustomobject]@{ ParentId = "$src/products/prod-1"; ArmId = "$src/products/prod-1/apis/api-1"; References = @{ 'properties.apiId' = "$src/apis/api-1" } }
            }
        }
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $val = $bucket[$ResourceType]
            if ($null -eq $val) { return [pscustomobject]@{ Status = 'NOT_FOUND'; Code = $null; HttpStatus = 404 } }
            $Data.Value = @($val)
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        Mock -ModuleName Validate-Migration-APIm Invoke-ApimSecretRead {
            $Data.Value = if ($Role -ceq 'Source') { $script:srcKeys } else { $script:tgtKeys }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
    }

    It 'returns MATCH on full 11-resource parity, tolerates Product built-in links, checks both keys in memory, and leaks no secret canaries' {
        $valEvents = [Collections.Generic.List[string]]::new()
        $res = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory $logDir -OnProgress {
            param($lvl, $msg)
            $valEvents.Add("${lvl}:$msg")
        }
        $res.Status | Should -BeExactly 'MATCH'
        @($valEvents | Where-Object { $_ -like 'INFO:*' }).Count | Should -Be 11
        $res.Code | Should -BeNullOrEmpty
        $res.Checked | Should -Be 11
        $res.Matched | Should -Be 11
        $res.Missing | Should -Be 0
        $res.Drift | Should -Be 0
        $res.KeysMatched | Should -Be 1
        $res.KeysMismatched | Should -Be 0
        $res.KeyChecksFailed | Should -Be 0
        $res.RuntimeCheckStatus | Should -BeExactly 'SKIPPED_NOT_REQUESTED'
        $res.SecretSafe | Should -BeTrue

        $json = $res | ConvertTo-Json -Compress
        $priv = [IO.File]::ReadAllText((Join-Path $logDir 'migration-private.log'))
        $ai = [IO.File]::ReadAllText((Join-Path $logDir 'migration-ai.jsonl'))
        foreach ($canary in 'SyntheticValPrimaryCanary','SyntheticValSecondaryCanary') {
            $json | Should -Not -Match $canary
            $priv | Should -Not -Match $canary
            $ai | Should -Not -Match $canary
        }
        (($ai.Trim() -split "`n")[-1] | ConvertFrom-Json).phase | Should -BeExactly 'Validate'
    }

    It 'keeps runtime checks explicitly opt-in without mutating control-plane validation results' {
        $res = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory $logDir -IncludeRuntimeCheck
        $res.Status | Should -BeExactly 'MATCH'
        $res.RuntimeCheckStatus | Should -BeExactly 'DEFERRED_REQUIRES_LIVE_GATEWAY'
    }

    It 'detects missing target resources, property drift (optional and modified values), and subscription key mismatch' {
        # Missing target Api
        $script:tgtState.Api = $null
        $rMissing = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rMissing.Status | Should -BeExactly 'DRIFT'
        $rMissing.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        $rMissing.Missing | Should -Be 1

        # Modified property + optional property presence mismatch + API type mismatch
        $script:tgtState = Get-MockLiveState 'Target'
        $script:tgtState.Api.properties.type = 'soap'
        $rTypeDrift = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rTypeDrift.Status | Should -BeExactly 'DRIFT'
        $rTypeDrift.Drift | Should -Be 1

        $script:tgtState = Get-MockLiveState 'Target'
        $script:tgtState.Api.properties.path = 'drifted-path'
        $script:tgtState.Product.properties.terms = 'Added only on target'
        $valWarnMsgs = [System.Collections.Generic.List[string]]::new()
        $rDrift = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir) -OnProgress { param($lvl, $msg) $valWarnMsgs.Add("$lvl`:$msg") }
        $rDrift.Status | Should -BeExactly 'DRIFT'
        $rDrift.Drift | Should -Be 2
        ($valWarnMsgs -join "`n") | Should -Match 'WARN:\[Validate\] Drift on Api'

        # Key mismatch (empty or different key)
        $script:tgtState = Get-MockLiveState 'Target'
        $script:tgtKeys = @{ primaryKey = 'SyntheticValPrimaryCanary'; secondaryKey = 'DifferentSecondaryKey' }
        $rKeyDiff = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rKeyDiff.Status | Should -BeExactly 'DRIFT'
        $rKeyDiff.KeysMismatched | Should -Be 1

        $script:tgtKeys = @{ primaryKey = ''; secondaryKey = 'SyntheticValSecondaryCanary' }
        $rKeyEmpty = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rKeyEmpty.Status | Should -BeExactly 'DRIFT'
        $rKeyEmpty.KeysMismatched | Should -Be 1

        # Built-in User/1 with different email on Target still validates as MATCH
        $script:tgtState = Get-MockLiveState 'Target'
        $script:srcState.User.id = "$($script:sourceId)/users/1"
        $script:srcState.User.name = '1'
        $script:srcState.User.properties.email = 'src-admin@example.invalid'
        $script:tgtState.User.id = "$($script:targetId)/users/1"
        $script:tgtState.User.name = '1'
        $script:tgtState.User.properties.email = 'tgt-admin@example.invalid'
        Mock -ModuleName Validate-Migration-APIm Get-ApimSelectionReview {
            if ($null -ne $Data) {
                $Data.Value = [pscustomobject]@{ SourceServiceId = $script:sourceId; TargetServiceId = $script:targetId; Items = @([pscustomobject]@{ Type = 'User'; SourceId = "$($script:sourceId)/users/1"; TargetId = "$($script:targetId)/users/1" }) }
            }
            return [pscustomobject]@{ Status = 'APPROVED' }
        }
        $rBuiltinUser = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rBuiltinUser.Status | Should -BeExactly 'MATCH'
    }

    It 'returns INCOMPLETE on unsupported types, source/target read failures, and secret-read failures' {
        # Unsupported resource type + source read failure + target read failure + source/target listSecrets failures
        Mock -ModuleName Validate-Migration-APIm Get-ApimSelectionReview {
            if ($null -ne $Data) {
                $items = @( [pscustomobject]@{ Type = 'Backend'; SourceId = "$($script:sourceId)/backends/b1"; TargetId = "$($script:targetId)/backends/b1" } ) + (Get-ValReviewItemList)
                $Data.Value = [pscustomobject]@{ SourceServiceId = $script:sourceId; TargetServiceId = $script:targetId; Items = $items }
            }
            return [pscustomobject]@{ Status = 'BLOCKED' }
        }
        $rUnsup = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rUnsup.Status | Should -BeExactly 'INCOMPLETE'
        $rUnsup.Code | Should -BeExactly 'UNVERIFIED_OPERATION'

        Mock -ModuleName Validate-Migration-APIm Get-ApimSelectionReview {
            if ($null -ne $Data) {
                $Data.Value = [pscustomobject]@{ SourceServiceId = $script:sourceId; TargetServiceId = $script:targetId; Items = (Get-ValReviewItemList) }
            }
            return [pscustomobject]@{ Status = 'BLOCKED' }
        }
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($Role -ceq 'Source' -and $ResourceType -ceq 'User') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $Data.Value = @($bucket[$ResourceType])
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rSrcErr = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rSrcErr.Status | Should -BeExactly 'INCOMPLETE'
        $rSrcErr.Code | Should -BeExactly 'ACCESS_DENIED'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($Role -ceq 'Source' -and $ResourceType -ceq 'User') { return [pscustomobject]@{ Status = 'NOT_FOUND'; Code = $null; HttpStatus = 404 } }
            if ($Role -ceq 'Target' -and $ResourceType -ceq 'Group') { return [pscustomobject]@{ Status = 'FAILED'; Code = $null; HttpStatus = 500 } }
            if ($Role -ceq 'Target' -and $ResourceType -ceq 'Api') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $Data.Value = @($bucket[$ResourceType])
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rTgtErr = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rTgtErr.Status | Should -BeExactly 'INCOMPLETE'
        $rTgtErr.Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($Role -ceq 'Target' -and $ResourceType -ceq 'Group') { return [pscustomobject]@{ Status = 'FAILED'; Code = $null; HttpStatus = 500 } }
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $Data.Value = @($bucket[$ResourceType])
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rTgtFailedNoCode = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rTgtFailedNoCode.Status | Should -BeExactly 'INCOMPLETE'
        $rTgtFailedNoCode.Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($Role -ceq 'Target' -and $ResourceType -ceq 'Api') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $Data.Value = @($bucket[$ResourceType])
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rTgtDenied = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rTgtDenied.Status | Should -BeExactly 'INCOMPLETE'
        $rTgtDenied.Code | Should -BeExactly 'ACCESS_DENIED'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $bucket = if ($Role -ceq 'Source') { $script:srcState } else { $script:tgtState }
            $Data.Value = @($bucket[$ResourceType])
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        Mock -ModuleName Validate-Migration-APIm Invoke-ApimSecretRead {
            if ($Role -ceq 'Source') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rSecSrc = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rSecSrc.Status | Should -BeExactly 'INCOMPLETE'
        $rSecSrc.KeyChecksFailed | Should -Be 1

        Mock -ModuleName Validate-Migration-APIm Invoke-ApimSecretRead {
            if ($Role -ceq 'Target') { return [pscustomobject]@{ Status = 'FAILED'; Code = $null; HttpStatus = 500 } }
            $Data.Value = $script:srcKeys
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rSecTgt = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rSecTgt.Status | Should -BeExactly 'INCOMPLETE'
        $rSecTgt.KeyChecksFailed | Should -Be 1
    }

    It 'aborts cleanly without handle leaks if audit logging fails before or during validation close' {
        [IO.File]::WriteAllText((Join-Path $logDir 'migration-ai.jsonl'), 'occupied')
        $rOcc = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory $logDir
        $rOcc.Status | Should -BeExactly 'INCOMPLETE'
        $rOcc.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        Mock -ModuleName Validate-Migration-APIm Write-ApimDiagnosticRecord { throw 'OUTPUT_FAILED' }
        $rStartFail = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rStartFail.Status | Should -BeExactly 'INCOMPLETE'
        $rStartFail.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        Mock -ModuleName Validate-Migration-APIm Write-ApimDiagnosticRecord {
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        Mock -ModuleName Validate-Migration-APIm Close-ApimDiagnosticSession {
            if ($Abort) { Logging\Close-ApimDiagnosticSession -Session $Session -Abort; return }
            throw 'OUTPUT_FAILED'
        }
        $rCloseFail = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory (Get-TempValDir)
        $rCloseFail.Status | Should -BeExactly 'INCOMPLETE'
        $rCloseFail.Code | Should -BeExactly 'AUDIT_LOG_FAILED'
    }
}

Describe 'Offline before-and-after inventory comparison' {
    BeforeEach {
        $script:old = @{
            Digest='baseline'; Source=$null; Target=$null
        }
        $script:new = @{Digest='after'; Source=$null; Target=$null}
        foreach ($role in 'Source','Target') {
            $id = if ($role -eq 'Source') { $sourceId } else { $targetId }
            foreach ($pair in $old,$new) {
                $pair[$role] = @{
                    serviceIdentity=$id; runId=$pair.Digest
                    capturedAtUtc=if ($pair.Digest -eq 'baseline') { '2026-01-01T00:00:00.0000000Z' } else { '2026-01-02T00:00:00.0000000Z' }
                    collections=@{Api=@{Completeness=$true;State='COMPLETE'};WorkspaceApi=@{Completeness=$false;State='NOT_IMPLEMENTED'}}
                    resources=@{Api=@(@{Type='Api';ArmId="$id/apis/synthetic-api";ParentId=$id;Metadata=@{displayName='synthetic-only';path='demo'}})}
                    relationshipState='COMPLETE'
                    relationships=@(@{From="$id/apis/synthetic-api";To=$id;Kind='Parent';Resolution='RESOLVED';Required=$true;Provenance=@('Hierarchy','View');LinkIds=@()})
                }
            }
        }
        Mock -ModuleName Validate-Migration-APIm Test-ApimInventoryPair {
            $Data.Value = if ($Directory -eq 'before') { $script:old } else { $script:new }
            return $true
        }
    }

    It 'compares retained records independent of field and provenance order, and reports deferred coverage' {
        $new.Source.resources.Api[0].Metadata = [ordered]@{path='demo';displayName='synthetic-only'}
        $new.Source.relationships[0].Provenance = @('View','Hierarchy')
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly OBSERVED_MATCH
        $result.Source.Retained | Should -Be 1
        $result.Source.RelationshipsRetained | Should -Be 1
        $result.Source.DeferredCollections | Should -Be 1
        $result.P0Certified | Should -BeFalse
        $result.SecretsCompared | Should -BeFalse
        (ConvertTo-Json $result -Depth 8) | Should -Not -Match 'synthetic-only|synthetic-api|subscriptions/'
    }

    It 'reports destination additions without certifying their authorization' {
        $new.Target.resources.Api += @{Type='Api';ArmId="$targetId/apis/synthetic-addition";ParentId=$targetId;Metadata=@{}}
        $new.Target.relationships += @{From="$targetId/apis/synthetic-addition";To=$targetId;Kind='Parent';Resolution='RESOLVED';Required=$true;Provenance=@('Hierarchy');LinkIds=@()}
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly OBSERVED_MATCH
        $result.Target.Added | Should -Be 1
        $result.Target.RelationshipsAdded | Should -Be 1
    }

    It 'detects source additions, destination missing records, and relationship changes even with gaps' {
        $new.Source.resources.Api += @{Type='Api';ArmId="$sourceId/apis/synthetic-addition";ParentId=$sourceId;Metadata=@{}}
        $new.Source.relationships[0].Provenance = @('View')
        $new.Target.resources.Api = @()
        $new.Target.collections.WorkspaceApi.State = 'DENIED'
        $new.Target.relationships = @()
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly DRIFT
        $result.Source.Added | Should -Be 1
        $result.Source.RelationshipsChanged | Should -Be 1
        $result.Target.Missing | Should -Be 1
        $result.Target.RelationshipsMissing | Should -Be 1
        $result.Target.UnknownCollections | Should -Be 1
    }

    It 'reports changed retained metadata and source relationships added' {
        $new.Target.resources.Api[0].Metadata.path = 'other'
        $new.Source.relationships += @{From="$sourceId/apis/synthetic-api";To=$sourceId;Kind='Api';Resolution='RESOLVED';Required=$true;Provenance=@('View');LinkIds=@()}
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly DRIFT
        $result.Target.Changed | Should -Be 1
        $result.Source.RelationshipsAdded | Should -Be 1
    }

    It 'does not infer loss from unavailable collections or relationship graphs' {
        $new.Target.collections.Api = @{Completeness=$false;State='DENIED'}
        $new.Target.resources.Remove('Api')
        $new.Target.relationshipState = 'PARTIAL'
        $new.Target.relationships = @()
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly INCOMPLETE
        $result.Target.UnknownCollections | Should -Be 1
        $result.Target.Missing | Should -Be 0
        $result.Target.RelationshipsCompared | Should -BeFalse
    }

    It 'flags unresolved edges in otherwise comparable graphs' {
        foreach ($pair in $old,$new) {
            $pair.Source.relationships[0].Resolution = 'DYNAMIC'
            $pair.Source.relationships[0].Required = 'UNKNOWN'
        }
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly INCOMPLETE
        $result.Source.UnresolvedRelationships | Should -Be 2
    }

    It 'rejects unrelated or duplicated evidence: <_>' -ForEach 'digest','run','time','source','target','duplicate','invalid' {
        switch ($_) {
            digest { $new.Digest = $old.Digest }
            run { $new.Source.runId = $old.Source.runId }
            time { $new.Source.capturedAtUtc = $old.Source.capturedAtUtc }
            source { $new.Source.serviceIdentity = $targetId }
            target { $new.Target.serviceIdentity = $sourceId }
            duplicate { $new.Source.resources.Api += $new.Source.resources.Api[0] }
            invalid { Mock -ModuleName Validate-Migration-APIm Test-ApimInventoryPair { $false } }
        }
        $result = Compare-ApimInventorySnapshot -BaselineInventoryDirectory before -InventoryDirectory after
        $result.Status | Should -BeExactly INVALID_INPUT
        $result.Source | Should -BeNullOrEmpty
        $result.Target | Should -BeNullOrEmpty
    }
}
