#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '../src/modules/Configuration.psm1'
    Import-Module $modulePath -Force -ErrorAction Stop
}

Describe 'M1 inventory configuration' {
    It 'exposes one function and deterministic defaults' {
        $config = Get-ApimConfiguration
        (Get-Module Configuration).ExportedFunctions.Keys | Should -Be 'Get-ApimConfiguration'
        $config.Mode | Should -BeExactly 'Inventory'
        $config.ArmEndpoint | Should -BeExactly 'https://management.azure.com'
        $config.Limits.RequestTimeoutSeconds | Should -Be 60
        $config.Limits.MaxDetailConcurrency | Should -Be 1
        $config.Limits.MaxRetries | Should -Be 3
        $config.Limits.MaxRetryDelaySeconds | Should -Be 60
        $config.Limits.MaxPagesPerCollection | Should -Be 1000
    }

    It 'separates files, schema versions and collection outcomes' {
        $config = Get-ApimConfiguration
        $config.Files.Source | Should -BeExactly 'source.json'
        $config.Files.Target | Should -BeExactly 'target.json'
        $config.Files.PrivateLog | Should -BeExactly 'migration-private.log'
        $config.Files.AiLog | Should -BeExactly 'migration-ai.jsonl'
        $config.Schemas.Inventory | Should -Be 2
        $config.Schemas.Event | Should -Be 1
        $config.Schemas.AiLog | Should -Be 1
        $config.CollectionStates.Values | Sort-Object | Should -Be @(
            'COMPLETE','DENIED','ERROR','NOT_FOUND','NOT_IMPLEMENTED','PARTIAL','UNKNOWN','UNSUPPORTED'
        )
        $config.Errors.InvalidResponse | Should -BeExactly 'INVALID_RESPONSE'
        $config.Events.CollectionFinished | Should -BeExactly 'COLLECTION_FINISHED'
    }

    It 'accepts inclusive boundaries for <Name>' -ForEach @(
        @{ Name='MaxDetailConcurrency'; Low=1; High=8 }
        @{ Name='MaxRetries'; Low=0; High=5 }
        @{ Name='RequestTimeoutSeconds'; Low=1; High=300 }
        @{ Name='MaxRetryDelaySeconds'; Low=1; High=300 }
        @{ Name='MaxPagesPerCollection'; Low=1; High=10000 }
    ) {
        foreach ($value in @($Low, [long]$High)) {
            (Get-ApimConfiguration -Overrides @{ $Name = $value }).Limits[$Name] | Should -Be $value
        }
        foreach ($value in @(($Low - 1), ($High + 1))) {
            { Get-ApimConfiguration -Overrides @{ $Name = $value } } | Should -Throw
        }
    }

    It 'rejects untrusted types without converting or echoing values' {
        foreach ($value in @($null, $true, 1.0, '3', 'SyntheticCanary', @(1,2), @{}, [long]::MaxValue)) {
            { Get-ApimConfiguration -Overrides @{ MaxRetries = $value } } | Should -Throw -ExpectedMessage 'Invalid inventory limit.'
        }
        { Get-ApimConfiguration -Overrides $null } | Should -Throw
        { Get-ApimConfiguration -Overrides 'SyntheticCanary' } | Should -Throw -ExpectedMessage 'Invalid inventory overrides.'
    }

    It 'rejects unknown settings, credentials and safety overrides' {
        foreach ($name in @('Mode','Method','ApiVersion','AllowDelete','Force','Engine','Token','ArmEndpoint','FollowRedirects','Files','OutputDirectory','MaxRetries ','SyntheticCanary','Keys','GetEnumerator')) {
            { Get-ApimConfiguration -Overrides @{ $name = 1 } } | Should -Throw -ExpectedMessage 'Unknown or duplicate inventory setting.'
        }
        { Get-ApimConfiguration -Overrides @{ 1 = 2 } } | Should -Throw
        $duplicates = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        $duplicates.Add('MaxRetries',1)
        $duplicates.Add('maxretries',2)
        { Get-ApimConfiguration -Overrides $duplicates } | Should -Throw
    }

    It 'returns an isolated read-only snapshot without mutating caller input' {
        $options = [ordered]@{ maxretries = 0 }
        $first = Get-ApimConfiguration -Overrides $options
        $options.Count | Should -Be 1
        $options.maxretries = 2
        $first.Limits.MaxRetries | Should -Be 0
        { $first['Mode'] = 'Other' } | Should -Throw
        foreach ($section in @('Limits','Schemas','Files','Planning','CollectionStates','Availability','CapabilityIssues','Events','ArmDiagnostic','Errors')) {
            $map = $first[$section]
            $key = @($map.Keys)[0]
            { $map[$key] = 42 } | Should -Throw
        }
        $first.ArmDiagnostic.AllowedCodes | Should -Contain InternalServerError
        $first.ArmDiagnostic.UnknownCode | Should -BeExactly UNKNOWN_ARM_ERROR
        { $first.ArmDiagnostic.AllowedCodes[0] = 'SyntheticCanary' } | Should -Throw
        { Get-ApimConfiguration -Overrides @{ ArmDiagnostic = @{} } } | Should -Throw
        foreach ($listName in @('AccessEvidenceTypes','AccessEdgeKinds','OptionalAccessTypes')) {
            $list = $first.Planning[$listName]
            $original = $list[0]
            { $list[0] = 'Mutated' } | Should -Throw
            { $list.Add('Mutated') } | Should -Throw
            $list[0] | Should -BeExactly $original
        }
        (Get-ApimConfiguration).Limits.MaxRetries | Should -Be 3
    }

    It 'leaves REST contracts in the independently imported catalog' {
        $config = Get-ApimConfiguration
        Import-Module (Join-Path $PSScriptRoot '../src/modules/Resource-Catalog.psm1') -Force
        $catalog = Get-ApimResourceCatalog
        $catalog.Method | Should -BeExactly 'GET'
        foreach ($key in @('ApiVersion','Method','Pagination','Resources','Credentials','AllowDelete')) {
            $config.Keys | Should -Not -Contain $key
        }
        $sourceText = Get-Content -LiteralPath $modulePath -Raw
        $sourceText | Should -Not -Match ([regex]::Escape($catalog.ApiVersion))
    }

    It 'defines distinct read-only M3 execution settings, events and P0 error codes' {
        $config = Get-ApimConfiguration
        $config.Files.ExecutionApproval | Should -BeExactly 'execution-approval.json'
        $config.Schemas.ExecutionApproval | Should -Be 1
        $config.Planning.Compatibility.LoggerMapping | Should -BeExactly 'TARGET_LOGGER_MAPPING_REQUIRED'
        $config.Planning.Compatibility.ReleaseActivation | Should -BeExactly 'RELEASE_ACTIVATION_EXCLUDED'
        $config.Execution.ApprovalDecision | Should -BeExactly 'APPROVE_EXECUTION_ADDITIVE_ONLY'
        $config.Execution.ApprovalDecision | Should -Not -BeExactly $config.Planning.ApprovalDecision
        $config.Execution.ApprovalScope | Should -BeExactly 'EXECUTION_ADDITIVE_ONLY'
        $config.Execution.ApprovalLimitBytes | Should -Be 8KB
        $config.Execution.MaxLroPolls | Should -Be 30
        $config.Execution.LroPollDelaySeconds | Should -Be 2
        $config.Execution.States.Created | Should -BeExactly 'CREATED'
        $config.Execution.States.Uncertain | Should -BeExactly 'UNCERTAIN'
        $config.Events.ExecutionStarted | Should -BeExactly 'EXECUTION_STARTED'
        $config.Events.ExecutionStopped | Should -BeExactly 'EXECUTION_STOPPED'
        $config.Events.ValidationFinished | Should -BeExactly 'VALIDATION_FINISHED'
        $config.Errors.P0GuardBlocked | Should -BeExactly 'P0_GUARD_BLOCKED'
        $config.Errors.PreconditionFailed | Should -BeExactly 'PRECONDITION_FAILED'
        $config.Errors.PreflightDrift | Should -BeExactly 'PREFLIGHT_DRIFT'
        $config.Errors.AuditLogFailed | Should -BeExactly 'AUDIT_LOG_FAILED'
        $config.Errors.UncertainWriteOutcome | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'
        { $config.Execution['ApprovalDecision'] = 'Mutated' } | Should -Throw
        { $config.Execution.States['Created'] = 'Mutated' } | Should -Throw
    }
}
