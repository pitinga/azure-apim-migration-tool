#Requires -Version 7.6
Set-StrictMode -Version Latest

function ConvertTo-ReadOnlyMap {
    param([hashtable] $Entries)

    $copy = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Entries.GetEnumerator()) {
        $copy.Add($entry.Key, $entry.Value)
    }
    return [System.Collections.ObjectModel.ReadOnlyDictionary[string,object]]::new($copy)
}

function Resolve-InventoryLimitSet {
    param([object] $Overrides)

    if ($Overrides -isnot [System.Collections.IDictionary]) {
        throw 'Invalid inventory overrides.'
    }

    $rules = @{
        RequestTimeoutSeconds = @{ Default = 60; Minimum = 1; Maximum = 300 }
        MaxDetailConcurrency  = @{ Default = 1; Minimum = 1; Maximum = 8 }
        MaxRetries            = @{ Default = 3;  Minimum = 0; Maximum = 5 }
        MaxRetryDelaySeconds  = @{ Default = 60; Minimum = 1; Maximum = 300 }
        MaxPagesPerCollection = @{ Default = 1000; Minimum = 1; Maximum = 10000 }
    }
    $limits = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($rule in $rules.GetEnumerator()) {
        $limits.Add($rule.Key, $rule.Value.Default)
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $Overrides.psbase.GetEnumerator()) {
        $name = $entry.Key
        if ($name -isnot [string] -or -not $limits.ContainsKey($name) -or -not $seen.Add($name)) {
            throw 'Unknown or duplicate inventory setting.'
        }
        $value = $entry.Value
        $rule = $rules[$name]
        if (($value -isnot [int] -and $value -isnot [long]) -or
            $value -lt $rule.Minimum -or $value -gt $rule.Maximum) {
            throw 'Invalid inventory limit.'
        }
        $limits[$name] = [int]$value
    }
    return ConvertTo-ReadOnlyMap $limits
}

function Get-ApimConfiguration {
    <#
    .SYNOPSIS
        Builds an independent, read-only inventory configuration.
    .PARAMETER Overrides
        Dictionary of bounded integer limits. MaxRetries excludes the first
        attempt. Zero disables retries. MaxPagesPerCollection includes page one.
    .DESCRIPTION
        Resolve once at startup and inject the required sections into consumers.
        Credentials, service IDs and private directories belong to run context.
        Resource-Catalog owns operation contracts. No configuration grants writes.
    .EXAMPLE
        Get-ApimConfiguration -Overrides @{ MaxRetries = 0 }
    #>
    [CmdletBinding()]
    param([object] $Overrides = @{})

    $limits = Resolve-InventoryLimitSet $Overrides
    return ConvertTo-ReadOnlyMap @{
        Mode = 'Inventory'
        ArmEndpoint = 'https://management.azure.com'
        Limits = $limits
        Schemas = ConvertTo-ReadOnlyMap @{
            Inventory = 2
            Plan = 1
            Approval = 1
            ExecutionApproval = 1
            Event = 1
            AiLog = 1
        }
        Files = ConvertTo-ReadOnlyMap @{
            PendingSuffix = '.pending'
            Selection = 'selection.json'
            Plan = 'plan.json'
            Approval = 'approval.json'
            ExecutionApproval = 'execution-approval.json'
            Source = 'source.json'
            Target = 'target.json'
            PrivateLog = 'migration-private.log'
            AiLog = 'migration-ai.jsonl'
        }
        Planning = ConvertTo-ReadOnlyMap @{
            SelectionLimitBytes = 1MB
            PlanLimitBytes = 64MB
            ApprovalLimitBytes = 8KB
            InventoryMaxAgeMinutes = 480
            ApprovalDecision = 'APPROVE_REVIEW_ONLY'
            ApprovalScope = 'REVIEW_ONLY'
            PlanFailed = 'PLAN_FAILED'
            ApprovalFailed = 'APPROVAL_FAILED'
            Failed = 'SELECTION_FAILED'
            Blocked = 'BLOCKED'
            Compatibility = ConvertTo-ReadOnlyMap @{
                Match='PROJECTION_MATCH_UNVERIFIED'; Different='PROJECTION_DIFFERENT'
                TypeMismatch='TYPE_MISMATCH'; Collision='POTENTIAL_KEY_COLLISION'
                MissingKey='COLLISION_KEY_UNKNOWN'; Occupied='TARGET_ID_OCCUPIED'
                UnknownTarget='TARGET_ID_UNKNOWN'; DependencyGap='DEPENDENCY_EVIDENCE_GAP'
                ChildGap='CHILD_SCOPE_GAP'; AssociationGap='ASSOCIATION_EVIDENCE_GAP'
                Cycle='DEPENDENCY_CYCLE'; PolicyGap='EFFECTIVE_POLICY_UNKNOWN'
                AccessGap='ACCESS_REVIEW_REQUIRED'
                LoggerMapping='TARGET_LOGGER_MAPPING_REQUIRED'
                ReleaseActivation='RELEASE_ACTIVATION_EXCLUDED'
            }
            PolicyScopes = ConvertTo-ReadOnlyMap @{
                Service='ServicePolicy'; Product='ProductPolicy'; Api='ApiPolicy'
                Operation='OperationPolicy'; GraphQLResolver='GraphQLResolverPolicy'
                ApiRevision='ApiPolicy'
            }
            LinkTypes = ConvertTo-ReadOnlyMap @{
                ProductApi='ProductApiLink'; ProductGroup='ProductGroupLink'
                ApiTag='TagApiLink'; ProductTag='TagProductLink'; OperationTag='TagOperationLink'
            }
            AccessEvidenceTypes = [Array]::AsReadOnly([string[]]@('Subscription','User','Group','GroupMember','Product','ProductApi','ProductApiLink','ProductGroup','ProductGroupLink','Api','CredentialAccessPolicy'))
            AccessEdgeKinds = [Array]::AsReadOnly([string[]]@('ProductApi','ProductGroup','GroupMember','properties.ownerId','properties.scope','AllApis'))
            OptionalAccessTypes = [Array]::AsReadOnly([string[]]@('User','Group','GroupMember','Product','ProductPolicy','ProductGroupLink','ProductApiLink','TagProductLink','Subscription'))
        }
        Execution = ConvertTo-ReadOnlyMap @{
            ApprovalDecision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'
            ApprovalScope = 'EXECUTION_ADDITIVE_ONLY'
            ApprovalLimitBytes = 8KB
            MaxLroPolls = 30
            LroPollDelaySeconds = 2
            Blocked = 'BLOCKED'
            Failed = 'EXECUTION_FAILED'
            States = ConvertTo-ReadOnlyMap @{
                Created = 'CREATED'
                Reused = 'REUSED'
                Blocked = 'BLOCKED'
                Failed = 'FAILED'
                Uncertain = 'UNCERTAIN'
                Skipped = 'SKIPPED'
            }
        }
        CollectionStates = ConvertTo-ReadOnlyMap @{
            Complete = 'COMPLETE'
            Partial = 'PARTIAL'
            Denied = 'DENIED'
            NotFound = 'NOT_FOUND'
            Unsupported = 'UNSUPPORTED'
            Unknown = 'UNKNOWN'
            NotImplemented = 'NOT_IMPLEMENTED'
            Error = 'ERROR'
        }
        Availability = ConvertTo-ReadOnlyMap @{
            Present = 'PRESENT'
            Missing = 'MISSING'
            MemoryOnly = 'MEMORY_ONLY'
        }
        CapabilityIssues = ConvertTo-ReadOnlyMap @{
            UnknownSku = 'UNKNOWN_SKU'
            Incomplete = 'INCOMPLETE_COLLECTION'
            Unmapped = 'NO_FEATURE_EVIDENCE'
            Conflict = 'EVIDENCE_CONFLICT'
            Relationships = 'RELATIONSHIPS_INCOMPLETE'
            TargetUnsupported = 'TARGET_FEATURE_UNSUPPORTED'
            TargetUnknown = 'TARGET_FEATURE_UNKNOWN'
            WorkspaceCoverage = 'WORKSPACE_COVERAGE_UNKNOWN'
            LimitUnknown = 'LIMIT_UNKNOWN'
            LimitReached = 'PUBLISHED_LIMIT_REACHED'
            LimitExceeded = 'PUBLISHED_LIMIT_EXCEEDED'
        }
        Events = ConvertTo-ReadOnlyMap @{
            InventoryStarted = 'INVENTORY_STARTED'
            CollectionFinished = 'COLLECTION_FINISHED'
            RetryScheduled = 'RETRY_SCHEDULED'
            InventoryFinished = 'INVENTORY_FINISHED'
            ExecutionStarted = 'EXECUTION_STARTED'
            PreflightFinished = 'PREFLIGHT_FINISHED'
            WriteStarted = 'RESOURCE_WRITE_STARTED'
            ResourceCreated = 'RESOURCE_CREATED'
            ExecutionStopped = 'EXECUTION_STOPPED'
            ExecutionFinished = 'EXECUTION_FINISHED'
            ValidationStarted = 'VALIDATION_STARTED'
            ValidationFinished = 'VALIDATION_FINISHED'
        }
        ArmDiagnostic = ConvertTo-ReadOnlyMap @{
            # Only fixed, recognized provider codes may cross the diagnostic boundary.
            AllowedCodes = [Array]::AsReadOnly([string[]]@(
                'AuthorizationFailed','AuthenticationFailed','InvalidAuthenticationToken',
                'BadRequest','ValidationError','InvalidRequestContent','ResourceNotFound',
                'ResourceGroupNotFound','NotFound','Conflict','PreconditionFailed',
                'TooManyRequests','InternalServerError','BadGateway','ServiceUnavailable','GatewayTimeout'
            ))
            UnknownCode = 'UNKNOWN_ARM_ERROR'
        }
        Errors = ConvertTo-ReadOnlyMap @{
            InvalidInput = 'INVALID_INPUT'
            HttpFailed = 'HTTP_FAILED'
            TransportFailed = 'TRANSPORT_FAILED'
            UnexpectedRedirect = 'UNEXPECTED_REDIRECT'
            UnsafeRetryDelay = 'UNSAFE_RETRY_DELAY'
            MissingResource = 'MISSING_RESOURCE'
            InvalidPolicy = 'INVALID_POLICY'
            ParentIncomplete = 'PARENT_INCOMPLETE'
            UnresolvedReference = 'UNRESOLVED_REFERENCE'
            DeferredScope = 'DEFERRED_SCOPE'
            UnverifiedOperation = 'UNVERIFIED_OPERATION'
            AuthenticationFailed = 'AUTHENTICATION_FAILED'
            AccessDenied = 'ACCESS_DENIED'
            IdentityMismatch = 'IDENTITY_MISMATCH'
            DuplicateIdentity = 'DUPLICATE_IDENTITY'
            MissingField = 'MISSING_FIELD'
            InvalidField = 'INVALID_FIELD'
            ConflictingField = 'CONFLICTING_FIELD'
            InvalidResponse = 'INVALID_RESPONSE'
            InvalidContinuation = 'INVALID_CONTINUATION'
            PageLimitExceeded = 'PAGE_LIMIT_EXCEEDED'
            RetryExhausted = 'RETRY_EXHAUSTED'
            OutputFailed = 'OUTPUT_FAILED'
            P0GuardBlocked = 'P0_GUARD_BLOCKED'
            PreconditionFailed = 'PRECONDITION_FAILED'
            TargetConflict = 'TARGET_CONFLICT'
            PreflightDrift = 'PREFLIGHT_DRIFT'
            LroFailed = 'LRO_FAILED'
            LroTimeout = 'LRO_TIMEOUT'
            AuditLogFailed = 'AUDIT_LOG_FAILED'
            UncertainWriteOutcome = 'UNCERTAIN_WRITE_OUTCOME'
            OverwriteSuspected = 'OVERWRITE_SUSPECTED'
            EmailConflict = 'EMAIL_CONFLICT'
            UnsafeUserState = 'UNSAFE_USER_STATE'
            InvalidUserIdentity = 'INVALID_USER_IDENTITY'
            IdentityProviderUnsupported = 'IDENTITY_PROVIDER_UNSUPPORTED'
            IdentityProviderUnverified = 'IDENTITY_PROVIDER_UNVERIFIED'
            IdentityProviderMismatch = 'IDENTITY_PROVIDER_MISMATCH'
        }
    }
}

Export-ModuleMember -Function Get-ApimConfiguration
