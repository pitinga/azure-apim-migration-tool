#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Logging.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Execute-Migration-APIm.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Configuration.psm1" -Force
    $script:settings = Get-ApimConfiguration
    $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-apim'
    $script:targetId = '/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-apim'

    function Get-TempExecDir {
        $d = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($d, [IO.UnixFileMode]448) }
        return $d
    }

    function Get-FullSlicePlanItem {
        $src = $script:sourceId
        $tgt = $script:targetId
        return @(
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 11; ResourceType = 'Subscription'; SourceArmId = "$src/subscriptions/sub-1"; TargetArmId = "$tgt/subscriptions/sub-1"; Identifiers = @{ sid = 'sub-1' }; SourceRecord = @{ properties = @{ displayName = 'Demo Sub'; scope = "$src/products/prod-1"; ownerId = "$src/users/user-1"; state = 'active' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 10; ResourceType = 'ProductApiLink'; SourceArmId = "$src/products/prod-1/apiLinks/api-1"; TargetArmId = "$tgt/products/prod-1/apis/api-1"; Identifiers = @{ productId = 'prod-1'; apiId = 'api-1' }; SourceRecord = @{ properties = @{ apiId = "$src/apis/api-1" } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 9; ResourceType = 'ProductGroupLink'; SourceArmId = "$src/products/prod-1/groupLinks/grp-1"; TargetArmId = "$tgt/products/prod-1/groups/grp-1"; Identifiers = @{ productId = 'prod-1'; groupId = 'grp-1' }; SourceRecord = @{ properties = @{ groupId = "$src/groups/grp-1" } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 8; ResourceType = 'Product'; SourceArmId = "$src/products/prod-1"; TargetArmId = "$tgt/products/prod-1"; Identifiers = @{ productId = 'prod-1' }; SourceRecord = @{ properties = @{ displayName = 'Demo Prod'; subscriptionRequired = $true; state = 'published' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 6; ResourceType = 'ApiPolicy'; SourceArmId = "$src/apis/api-1/policies/policy"; TargetArmId = "$tgt/apis/api-1/policies/policy"; Identifiers = @{ apiId = 'api-1' }; SourceRecord = @{ properties = @{ format = 'rawxml'; value = '<policies/>' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 7; ResourceType = 'Operation'; SourceArmId = "$src/apis/api-1/operations/op-1"; TargetArmId = "$tgt/apis/api-1/operations/op-1"; Identifiers = @{ apiId = 'api-1'; operationId = 'op-1' }; SourceRecord = @{ properties = @{ displayName = 'Get'; method = 'GET'; urlTemplate = '/items' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 5; ResourceType = 'Api'; SourceArmId = "$src/apis/api-1"; TargetArmId = "$tgt/apis/api-1"; Identifiers = @{ apiId = 'api-1' }; SourceRecord = @{ properties = @{ displayName = 'Demo API'; path = 'demo'; protocols = @('https'); type = 'http'; subscriptionRequired = $true } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 4; ResourceType = 'GroupMember'; SourceArmId = "$src/groups/grp-1/users/user-1"; TargetArmId = "$tgt/groups/grp-1/users/user-1"; Identifiers = @{ groupId = 'grp-1'; userId = 'user-1' }; SourceRecord = @{ id = "$src/users/user-1" } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 3; ResourceType = 'Group'; SourceArmId = "$src/groups/grp-1"; TargetArmId = "$tgt/groups/grp-1"; Identifiers = @{ groupId = 'grp-1' }; SourceRecord = @{ properties = @{ displayName = 'Custom'; type = 'custom' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 2; ResourceType = 'User'; SourceArmId = "$src/users/user-1"; TargetArmId = "$tgt/users/user-1"; Identifiers = @{ userId = 'user-1' }; SourceRecord = @{ properties = @{ email = 'dev@example.invalid'; firstName = 'Dev'; lastName = 'One'; state = 'active' } } }
            @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 1; ResourceType = 'NamedValue'; SourceArmId = "$src/namedValues/nv-1"; TargetArmId = "$tgt/namedValues/nv-1"; Identifiers = @{ namedValueId = 'nv-1' }; SourceRecord = @{ properties = @{ displayName = 'nv-1'; secret = $true } } }
        )
    }
}

Describe 'M3-5 Execute-Migration-APIm additive execution engine' {
    BeforeEach {
        $script:invDir = Get-TempExecDir
        $script:logDir = Get-TempExecDir
        $script:dispatched = [Collections.Generic.List[hashtable]]::new()

        Mock -ModuleName Execute-Migration-APIm Test-ApimExecutionApproval {
            if ($null -ne $Context) {
                $Context.Value = @{
                    Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'
                    PlanSha256 = ('a' * 64)
                    SourceServiceId = $script:sourceId
                    TargetServiceId = $script:targetId
                    Review = @{ Items = @(1..11) }
                    ExecutionItems = @(1..11)
                    PreflightPassed = $false
                }
            }
            return [pscustomobject]@{ Status = 'APPROVED_PREFLIGHT_REQUIRED'; Executable = $false; ExecutionApproved = $true }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 11; SkipCount = 0; PlanItems = (Get-FullSlicePlanItem) }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimSecretRead {
            if ($ActionId -ceq 'NamedValueListValue') { $Data.Value = @{ value = 'SyntheticExecNvSecretCanary' } }
            else { $Data.Value = @{ primaryKey = 'SyntheticExecPrimaryCanary'; secondaryKey = 'SyntheticExecSecondaryCanary' } }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimTargetCreate {
            $script:dispatched.Add(@{ ResourceType = $ResourceType; TargetArmId = $PlanItem.TargetArmId; Properties = $Properties })
            return [pscustomobject]@{ Status = 'CREATED'; Code = $null; HttpStatus = 201 }
        }
    }

    It 'executes all 11 M3 resources in strict dependency order, remaps ARM IDs and keeps secrets out of reports and logs' {
        $res = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir
        $res.Status | Should -BeExactly 'COMPLETE'
        $res.Created | Should -Be 11
        $res.Skipped | Should -Be 0
        $res.Remaining | Should -Be 0
        $res.SecretSafe | Should -BeTrue
        ($res | ConvertTo-Json) | Should -Not -Match 'SyntheticExecNvSecretCanary|SyntheticExecPrimaryCanary|SyntheticExecSecondaryCanary'

        @($script:dispatched | ForEach-Object { $_.ResourceType }) | Should -BeExactly @(
            'NamedValue','User','Group','GroupMember','Api','ApiPolicy','Operation',
            'Product','ProductGroupLink','ProductApiLink','Subscription'
        )
        ($script:dispatched | Where-Object ResourceType -eq 'Api').Properties.apiType | Should -BeExactly 'http'
        $script:dispatched[0].Properties.value | Should -BeExactly 'SyntheticExecNvSecretCanary'
        $script:dispatched[10].Properties.scope | Should -BeExactly '/products/prod-1'
        $script:dispatched[10].Properties.ownerId | Should -BeExactly '/users/user-1'
        $script:dispatched[10].Properties.primaryKey | Should -BeExactly 'SyntheticExecPrimaryCanary'
        $script:dispatched[10].Properties.secondaryKey | Should -BeExactly 'SyntheticExecSecondaryCanary'

        $privLog = [IO.File]::ReadAllText((Join-Path $logDir 'migration-private.log'))
        $aiLog = [IO.File]::ReadAllText((Join-Path $logDir 'migration-ai.jsonl'))
        foreach ($canary in 'SyntheticExecNvSecretCanary','SyntheticExecPrimaryCanary','SyntheticExecSecondaryCanary') {
            $privLog | Should -Not -Match $canary
            $aiLog | Should -Not -Match $canary
        }
    }

    It 'supports idempotent rerun (SkipExisting with 0 writes) and blocks preflight drift or unapproved review-only plans' {
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            $items = Get-FullSlicePlanItem
            foreach ($i in $items) { $i.Action = 'SkipExisting' }
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 0; SkipCount = 11; PlanItems = $items }
        }
        $rerun = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir
        $rerun.Status | Should -BeExactly 'COMPLETE'
        $rerun.Created | Should -Be 0
        $rerun.Skipped | Should -Be 11
        Should -Invoke Invoke-ApimTargetCreate -ModuleName Execute-Migration-APIm -Times 0 -Exactly

        $driftLogDir = Get-TempExecDir
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'BLOCKED'; Executable = $false; PreflightPassed = $false; Code = 'PREFLIGHT_DRIFT'; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
        $blocked = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $driftLogDir
        $blocked.Status | Should -BeExactly 'BLOCKED'
        $blocked.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        Should -Invoke Invoke-ApimTargetCreate -ModuleName Execute-Migration-APIm -Times 0 -Exactly

        Mock -ModuleName Execute-Migration-APIm Test-ApimExecutionApproval { throw 'APPROVAL_FAILED' }
        { Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
    }

    It 'sorts tie-break items within the same dependency bucket and preserves already-relative subscription scopes' {
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            $src = $script:sourceId
            $tgt = $script:targetId
            @{
                Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 3; SkipCount = 0
                PlanItems = @(
                    @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 8; ResourceType = 'Product'; SourceArmId = "$src/products/prod-b"; TargetArmId = "$tgt/products/prod-b"; Identifiers = @{ productId = 'prod-b' }; SourceRecord = @{ properties = @{ displayName = 'Prod B'; subscriptionRequired = $true; state = 'published' } } }
                    @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 8; ResourceType = 'Product'; SourceArmId = "$src/products/prod-a"; TargetArmId = "$tgt/products/prod-a"; Identifiers = @{ productId = 'prod-a' }; SourceRecord = @{ properties = @{ displayName = 'Prod A'; subscriptionRequired = $true; state = 'published' } } }
                    @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 11; ResourceType = 'Subscription'; SourceArmId = "$src/subscriptions/sub-rel"; TargetArmId = "$tgt/subscriptions/sub-rel"; Identifiers = @{ sid = 'sub-rel' }; SourceRecord = @{ properties = @{ displayName = 'Rel Sub'; scope = '/products/prod-a'; ownerId = '/users/user-1'; state = 'active' } } }
                )
            }
        }
        $events = [Collections.Generic.List[string]]::new()
        $res = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir -OnProgress {
            param($lvl, $msg)
            $events.Add("${lvl}:$msg")
        }
        $res.Status | Should -BeExactly 'COMPLETE'
        @($events | Where-Object { $_ -like 'OK:*' }).Count | Should -Be 3
        $res.Created | Should -Be 3
        $script:dispatched[0].TargetArmId | Should -BeLike '*/products/prod-a'
        $script:dispatched[1].TargetArmId | Should -BeLike '*/products/prod-b'
        $script:dispatched[2].Properties.scope | Should -BeExactly '/products/prod-a'

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 0; SkipCount = 1; PlanItems = @(
                @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'SkipExisting'; Order = 8; ResourceType = 'Product'; SourceArmId = "$($script:sourceId)/products/prod-a"; TargetArmId = "$($script:targetId)/products/prod-a"; Identifiers = @{ productId = 'prod-a' }; SourceRecord = @{ properties = @{ displayName = 'Prod A' } } }
            ) }
        }
        $skipEvents = [Collections.Generic.List[string]]::new()
        $skipRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir) -OnProgress {
            param($lvl, $msg)
            $skipEvents.Add("${lvl}:$msg")
        }
        $skipRes.Status | Should -BeExactly 'COMPLETE'
        $skipRes.Skipped | Should -Be 1
        @($skipEvents | Where-Object { $_ -like 'DEBUG:*' }).Count | Should -Be 1
    }

    It 'blocks Key Vault named values and stops on secret-read failure without deleting earlier resources' {
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            $soap = @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 5; ResourceType = 'Api'; SourceArmId = "$($script:sourceId)/apis/soap-1"; TargetArmId = "$($script:targetId)/apis/soap-1"; Identifiers = @{ apiId = 'soap-1' }; SourceRecord = @{ properties = @{ displayName = 'Soap'; path = 'soap'; type = 'soap' } } }
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @($soap) }
        }
        $rSoap = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rSoap.Status | Should -BeExactly 'BLOCKED'
        $rSoap.Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            $kv = @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; Order = 1; ResourceType = 'NamedValue'; SourceArmId = "$($script:sourceId)/namedValues/nv-kv"; TargetArmId = "$($script:targetId)/namedValues/nv-kv"; Identifiers = @{ namedValueId = 'nv-kv' }; SourceRecord = @{ properties = @{ displayName = 'nv-kv'; keyVault = @{ secretIdentifier = 'https://kv.invalid/s' } } } }
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @($kv) }
        }
        $rKv = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir
        $rKv.Status | Should -BeExactly 'BLOCKED'
        $rKv.Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        Should -Invoke Invoke-ApimTargetCreate -ModuleName Execute-Migration-APIm -Times 0 -Exactly

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 11; SkipCount = 0; PlanItems = (Get-FullSlicePlanItem) }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimSecretRead {
            if ($ActionId -ceq 'NamedValueListValue') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            $Data.Value = @{ primaryKey = 'k1'; secondaryKey = 'k2' }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rSec1 = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rSec1.Status | Should -BeExactly 'FAILED'
        $rSec1.Code | Should -BeExactly 'ACCESS_DENIED'

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimSecretRead {
            if ($ActionId -ceq 'SubscriptionListSecrets') { return [pscustomobject]@{ Status = 'DENIED'; Code = 'ACCESS_DENIED'; HttpStatus = 403 } }
            $Data.Value = @{ value = 'v1' }
            return [pscustomobject]@{ Status = 'COMPLETE'; Code = $null; HttpStatus = 200 }
        }
        $rSec2 = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rSec2.Status | Should -BeExactly 'FAILED'
        $rSec2.Code | Should -BeExactly 'ACCESS_DENIED'
        $rSec2.Created | Should -Be 10
        $rSec2.Remaining | Should -Be 1
    }

    It 'fail-stops on mid-run 504 UNCERTAIN after 4 creates, 0 retries and 0 deletes' {
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimTargetCreate {
            if ($ResourceType -ceq 'Api') { return [pscustomobject]@{ Status = 'UNCERTAIN'; Code = 'UNCERTAIN_WRITE_OUTCOME'; HttpStatus = 504 } }
            return [pscustomobject]@{ Status = 'CREATED'; Code = $null; HttpStatus = 201 }
        }
        $rPart = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir
        $rPart.Status | Should -BeExactly 'UNCERTAIN'
        $rPart.Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'
        $rPart.Created | Should -Be 4
        $rPart.Remaining | Should -Be 7
        $rPart.StoppedTargetId | Should -BeExactly "$($script:targetId)/apis/api-1"
        Should -Invoke Invoke-ApimTargetCreate -ModuleName Execute-Migration-APIm -Times 5 -Exactly
    }

    It 'aborts safely and closes handles whenever audit writes or close fail across lifecycle stages' {
        [IO.File]::WriteAllText((Join-Path $logDir 'migration-ai.jsonl'), 'occupied')
        $rOpen = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir
        $rOpen.Status | Should -BeExactly 'FAILED'
        $rOpen.Code | Should -BeExactly 'AUDIT_LOG_FAILED'
        Should -Invoke Invoke-ApimExecutionPreflight -ModuleName Execute-Migration-APIm -Times 0 -Exactly

        # Fail on ExecutionStarted (after Open succeeded) -> exercises abort cleanup on open/start throw
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord { throw 'OUTPUT_FAILED' }
        $rStart = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rStart.Status | Should -BeExactly 'FAILED'
        $rStart.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # Fail on PreflightFinished (2nd record)
        $script:recCount = 0
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord {
            $script:recCount++
            if ($script:recCount -ge 2) { throw 'OUTPUT_FAILED' }
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        $rPf = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rPf.Status | Should -BeExactly 'FAILED'
        $rPf.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # Fail on SkipExisting ResourceCreated audit write (3rd record)
        $script:recCount = 0
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            $items = Get-FullSlicePlanItem
            foreach ($i in $items) { $i.Action = 'SkipExisting' }
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 0; SkipCount = 11; PlanItems = $items }
        }
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord {
            $script:recCount++
            if ($script:recCount -ge 3) { throw 'OUTPUT_FAILED' }
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        $rSkip = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rSkip.Status | Should -BeExactly 'FAILED'
        $rSkip.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # Fail before item #1 PUT on RESOURCE_WRITE_STARTED (3rd record) -> M2: 0 PUTs dispatched
        $script:recCount = 0
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 11; SkipCount = 0; PlanItems = (Get-FullSlicePlanItem) }
        }
        $rBeforePut = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rBeforePut.Status | Should -BeExactly 'FAILED'
        $rBeforePut.Code | Should -BeExactly 'AUDIT_LOG_FAILED'
        $rBeforePut.StoppedTargetId | Should -BeLike '*/namedValues/nv-1'
        Should -Invoke Invoke-ApimTargetCreate -ModuleName Execute-Migration-APIm -Times 0 -Exactly

        # Fail mid-run on Create item #1 ResourceCreated audit write (4th record)
        $script:recCount = 0
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord {
            $script:recCount++
            if ($script:recCount -ge 4) { throw 'OUTPUT_FAILED' }
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        $rMid = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rMid.Status | Should -BeExactly 'FAILED'
        $rMid.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # Fail on final ExecutionFinished audit write (after 11 items: 2 + 2*11 + 1 = 25th record)
        $script:recCount = 0
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord {
            $script:recCount++
            if ($script:recCount -ge 25) { throw 'OUTPUT_FAILED' }
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        $rEndRec = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rEndRec.Status | Should -BeExactly 'FAILED'
        $rEndRec.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # Fail Close-ApimDiagnosticSession at normal completion AND inside Stop-ExecutionWithAudit
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord {
            Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record
        }
        Mock -ModuleName Execute-Migration-APIm Close-ApimDiagnosticSession {
            if ($Abort) { Logging\Close-ApimDiagnosticSession -Session $Session -Abort; return }
            throw 'OUTPUT_FAILED'
        }
        $rCloseEnd = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rCloseEnd.Status | Should -BeExactly 'FAILED'
        $rCloseEnd.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'BLOCKED'; Executable = $false; PreflightPassed = $false; Code = 'PREFLIGHT_DRIFT'; CreateCount = 0; SkipCount = 0; PlanItems = @() }
        }
        $rCloseStop = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rCloseStop.Status | Should -BeExactly 'FAILED'
        $rCloseStop.Code | Should -BeExactly 'AUDIT_LOG_FAILED'

        # M15: Out-of-range Order item fails closed rather than silently dropping items; M3: unexpected loop exception fails safely
        Mock -ModuleName Execute-Migration-APIm Close-ApimDiagnosticSession {
            if ($Abort) { Logging\Close-ApimDiagnosticSession -Session $Session -Abort; return }
            Logging\Close-ApimDiagnosticSession -Session $Session
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @(@{ Approved = $true; PreflightVerified = $true; Action = 'Create'; Order = 99; ResourceType = 'Product'; TargetArmId = "$($script:targetId)/products/p-bad" }) }
        }
        $rDrop = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rDrop.Status | Should -BeExactly 'FAILED'
        $rDrop.Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @(@{ Approved = $true; PreflightVerified = $true; Action = 'Create'; Order = 8; ResourceType = 'Product'; TargetArmId = "$($script:targetId)/products/p-err"; Identifiers = @{ productId = 'p-err' }; SourceRecord = @{ properties = @{ displayName = 'P' } } }) }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimTargetCreate { throw 'UnexpectedRuntimeFault' }
        $rCatch = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rCatch.Status | Should -BeExactly 'FAILED'
        $rCatch.Code | Should -BeExactly 'HTTP_FAILED'
        $rCatch.StoppedTargetId | Should -BeExactly "$($script:targetId)/products/p-err"

        # Context without ExecutionItems falls back to Review.Items count
        Mock -ModuleName Execute-Migration-APIm Test-ApimExecutionApproval {
            $Context.Value = @{ Review = @{ Items = @(@{ Id = 'x' }) } }
            return $true
        }
        Mock -ModuleName Execute-Migration-APIm Open-ApimDiagnosticSession { throw 'AUDIT_LOG_FAILED' }
        $rFallbackCount = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir)
        $rFallbackCount.Remaining | Should -Be 1

        # Unexpected exception thrown by Invoke-ApimExecutionPreflight closes audit session safely
        Mock -ModuleName Execute-Migration-APIm Open-ApimDiagnosticSession {
            Logging\Open-ApimDiagnosticSession -Directory $Directory -Phase $Phase -Overrides $Overrides
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight { throw 'SyntheticPreflightBoom' }
        $pfCrashLog = Get-TempExecDir
        $rPfCrash = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $pfCrashLog
        $rPfCrash.Status | Should -BeExactly 'FAILED'
        $rPfCrash.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        (Test-Path -LiteralPath (Join-Path $pfCrashLog 'migration-ai.jsonl')) | Should -BeTrue
        (Test-Path -LiteralPath (Join-Path $pfCrashLog 'migration-ai.jsonl.pending')) | Should -BeFalse
    }

    It 'reports safe HttpStatus and ArmErrorCode on UNCERTAIN_WRITE_OUTCOME without leaking error message body' {
        Import-Module "$PSScriptRoot/../src/modules/Arm-Client.psm1" -Force
        class ExecErrorArmHandler : System.Net.Http.HttpMessageHandler {
            [System.Threading.Tasks.Task[System.Net.Http.HttpResponseMessage]] SendAsync([System.Net.Http.HttpRequestMessage]$req, [System.Threading.CancellationToken]$ct) {
                $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::InternalServerError)
                $resp.Content = [System.Net.Http.StringContent]::new('{"error":{"code":"InternalServerError","message":"SyntheticSecretValue"}}', [Text.Encoding]::UTF8, 'application/json')
                return [System.Threading.Tasks.Task]::FromResult($resp)
            }
        }
        Mock -ModuleName Arm-Client Get-ApimReadToken { [System.Net.NetworkCredential]::new('', 'SyntheticTokenValue').SecurePassword }
        Mock -ModuleName Arm-Client Get-ArmHandler { [ExecErrorArmHandler]::new() }
        $planItem = @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; PreflightVerified = $true; Action = 'Create'; Order = 2; ResourceType = 'User'; TargetArmId = "$($script:targetId)/users/u-500" }
        $wr = Invoke-ApimTargetCreate -SourceResourceId $script:sourceId -TargetResourceId $script:targetId -ResourceType 'User' -Identifiers @{ userId = 'u-500' } -PlanItem $planItem -Properties @{ email = 'u@example.com'; firstName = 'U'; lastName = 'Five' }
        $wr.Status | Should -BeExactly 'UNCERTAIN'
        $wr.Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'
        $wr.HttpStatus | Should -Be 500
        $wr.ArmErrorCode | Should -BeExactly 'InternalServerError'

        $invDir = Get-TempExecDir
        Mock -ModuleName Execute-Migration-APIm Test-ApimExecutionApproval {
            $Context.Value = @{ SourceServiceId = $script:sourceId; TargetServiceId = $script:targetId; Review = @{ Items = @() }; ExecutionItems = @() }
            return $true
        }
        Mock -ModuleName Execute-Migration-APIm Open-ApimDiagnosticSession {
            Logging\Open-ApimDiagnosticSession -Directory $Directory -Phase $Phase -Overrides $Overrides
        }
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord { Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record }
        Mock -ModuleName Execute-Migration-APIm Close-ApimDiagnosticSession { Logging\Close-ApimDiagnosticSession -Session $Session }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @(@{ Approved = $true; PreflightVerified = $true; Action = 'Create'; Order = 2; ResourceType = 'User'; TargetArmId = "$($script:targetId)/users/u-500"; Identifiers = @{ userId = 'u-500' }; SourceRecord = @{ properties = @{ email = 'u@example.com'; firstName = 'U'; lastName = 'Five' } } }) }
        }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimTargetCreate { return $wr }
        $msgs = [System.Collections.Generic.List[string]]::new()
        $logDir = Get-TempExecDir
        $res = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $logDir -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") }
        $res.Status | Should -BeExactly 'UNCERTAIN'
        $res.Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'
        $res.HttpStatus | Should -Be 500
        $res.ArmErrorCode | Should -BeExactly 'InternalServerError'
        ($msgs -join "`n") | Should -Match 'ERROR:\[Execute\] User stopped: status=UNCERTAIN code=UNCERTAIN_WRITE_OUTCOME http=500 armError=InternalServerError'
        ($msgs -join "`n") | Should -Not -Match 'SyntheticSecretValue'
        (Get-Content -Raw -LiteralPath (Join-Path $logDir 'migration-private.log')) | Should -Not -Match 'SyntheticSecretValue'
    }

    It 'omits User source identities and emits a WARN when creating standard users without default password' {
        $invDir = Get-TempExecDir
        Mock -ModuleName Execute-Migration-APIm Test-ApimExecutionApproval {
            $Context.Value = @{ SourceServiceId = $script:sourceId; TargetServiceId = $script:targetId; Review = @{ Items = @() }; ExecutionItems = @() }
            return $true
        }
        Mock -ModuleName Execute-Migration-APIm Open-ApimDiagnosticSession {
            Logging\Open-ApimDiagnosticSession -Directory $Directory -Phase $Phase -Overrides $Overrides
        }
        Mock -ModuleName Execute-Migration-APIm Write-ApimDiagnosticRecord { Logging\Write-ApimDiagnosticRecord -Session $Session -Record $Record }
        Mock -ModuleName Execute-Migration-APIm Close-ApimDiagnosticSession { Logging\Close-ApimDiagnosticSession -Session $Session }
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimExecutionPreflight {
            @{ Status = 'READY'; Executable = $true; PreflightPassed = $true; Code = $null; CreateCount = 1; SkipCount = 0; PlanItems = @(@{ Approved = $true; PreflightVerified = $true; Action = 'Create'; Order = 2; ResourceType = 'User'; TargetArmId = "$($script:targetId)/users/u-aad"; Identifiers = @{ userId = 'u-aad' }; SourceRecord = @{ properties = @{ email = 'aad@example.invalid'; firstName = 'Aad'; lastName = 'User'; state = 'active'; identities = @(@{ provider = 'Aad'; id = 'oid-1' }) } } }) }
        }
        $script:capturedUserProps = $null
        Mock -ModuleName Execute-Migration-APIm Invoke-ApimTargetCreate {
            $script:capturedUserProps = $Properties
            @{ Status = 'CREATED'; Code = $null; HttpStatus = 201 }
        }
        $msgs = [System.Collections.Generic.List[string]]::new()
        $res = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-TempExecDir) -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") }
        $res.Status | Should -BeExactly 'COMPLETE'
        $res.Created | Should -Be 1
        $script:capturedUserProps.ContainsKey('identities') | Should -BeFalse
        $script:capturedUserProps.ContainsKey('password') | Should -BeFalse
        $script:capturedUserProps['email'] | Should -BeExactly 'aad@example.invalid'
        ($msgs -join "`n") | Should -Match 'WARN:\[Execute\] User source identities omitted'
    }
}
