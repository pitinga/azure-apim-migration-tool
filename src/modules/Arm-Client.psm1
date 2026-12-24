#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Azure-Authentication','Resource-Identity') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Resolve-OperationPath {
    param([string] $Template, [hashtable] $Identifiers)
    $path = $Template
    $slots = [regex]::Matches($Template, '\{(\w+)\}')
    if ($null -eq $Identifiers -or $Identifiers.psbase.Count -ne $slots.Count) { throw 'Invalid bindings.' }
    foreach ($slot in $slots) {
        $name = $slot.Groups[1].Value
        $value = $Identifiers[$name]
        if (-not (Test-ApimResourceSegment -Value $value -AllowRevision:($name -eq 'apiId'))) {
            throw 'Invalid segment.'
        }
        $path = $path.Replace($slot.Value, [uri]::EscapeDataString($value))
    }
    return $path
}

function Test-PageAddress {
    param([string] $Address, [string] $Base, [string] $Version)
    # Compare the raw path before URI normalization. Never rebuild an opaque query.
    $normalized = $Address
    if ($normalized.StartsWith('https://management.azure.com:443/', [StringComparison]::OrdinalIgnoreCase)) {
        $normalized = 'https://management.azure.com/' + $normalized.Substring(33)
    }
    $prefix = $Base + '?'
    if (-not $normalized.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
        $normalized -cmatch '[^\x21-\x7E]|[#\\]|%(?![0-9a-fA-F]{2})') { return $false }
    $allowed = [string[]]@('api-version','$skip','$top','$skiptoken','skipToken','skip','top')
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pair in $normalized.Substring($prefix.Length).Split('&')) {
        $parts = $pair.Split('=',2)
        if ($parts.Length -ne 2 -or -not $parts[1]) { return $false }
        $key = [uri]::UnescapeDataString($parts[0])
        if ([array]::IndexOf($allowed,$key) -lt 0 -or -not $names.Add($key) -or
            [uri]::UnescapeDataString($parts[1]) -match '[\p{Cc}\p{Cf}]') { return $false }
        if ($key -eq 'api-version' -and $parts[1] -cne $Version) { return $false }
    }
    return $names.Contains('api-version')
}

function Invoke-ArmGuardedHttp {
    param(
        $Client,
        [string] $Method,
        [uri] $Address,
        [securestring] $Token,
        [hashtable] $Headers = @{},
        [string] $Body = $null,
        [switch] $RequireIfNoneMatch,
        [Collections.Generic.List[object]] $Pending
    )
    if (-not $Address.IsAbsoluteUri -or $Address.UserInfo -or $Address.Fragment -or
        -not [string]::Equals($Address.GetLeftPart([UriPartial]::Authority),(Get-ApimConfiguration).ArmEndpoint,[StringComparison]::Ordinal)) {
        throw 'Invalid ARM origin.'
    }
    $httpMethod = switch -CaseSensitive ($Method) {
        'GET'  { [Net.Http.HttpMethod]::Get }
        'POST' { [Net.Http.HttpMethod]::Post }
        'PUT'  { [Net.Http.HttpMethod]::Put }
        default { throw 'P0 guard blocked verb.' }
    }
    if ($Method -cin 'PUT','POST') {
        if ($Address.AbsolutePath -cnotmatch '\A/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\.ApiManagement/service/[^/]+/.+' -or
            $Address.Query -cnotmatch '(?:^\?|&)api-version=2024-05-01(?:&|\z)') {
            throw 'P0 guard blocked path.'
        }
    }
    if ($Method -ceq 'POST') {
        $catalog = Get-ApimResourceCatalog
        foreach ($forbidden in $catalog.ForbiddenActions) {
            if ($Address.AbsolutePath -match "(?i)/$forbidden(?:/|\z)") { throw 'P0 guard blocked action.' }
        }
        $allowedPost = $false
        foreach ($secret in $catalog.SecretReadContracts) {
            $suffix = '/' + $secret.Path.Split('/')[-1]
            if ($Address.AbsolutePath.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { $allowedPost = $true }
        }
        if (-not $allowedPost) { throw 'P0 guard blocked action.' }
    }
    $hasIfNoneMatch = $false
    foreach ($entry in $Headers.psbase.GetEnumerator()) {
        if ($entry.Key -ine 'If-None-Match' -or $entry.Value -cne '*') { throw 'P0 guard blocked header.' }
        $hasIfNoneMatch = $true
    }
    if ($RequireIfNoneMatch -and -not $hasIfNoneMatch) { throw 'P0 guard missing precondition.' }
    if ($Method -ceq 'POST' -and -not [string]::IsNullOrEmpty($Body)) { throw 'P0 guard blocked body.' }
    $request = [Net.Http.HttpRequestMessage]::new($httpMethod, $Address)
    try {
        $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new(
            'Bearer', [Net.NetworkCredential]::new('', $Token).Password)
        if ($hasIfNoneMatch) { [void]$request.Headers.TryAddWithoutValidation('If-None-Match', '*') }
        if ($Method -ceq 'PUT' -and $null -ne $Body) {
            $request.Content = [Net.Http.StringContent]::new($Body, [Text.UTF8Encoding]::new($false), 'application/json')
        }
        $task = $Client.SendAsync($request)
        if ($null -ne $Pending) {
            $Pending.Add(@{Request=$request; Task=$task})
            $request = $null
            return
        }
        return Receive-ArmResponse -Task $task
    } finally {
        if ($null -ne $request) { $request.Dispose() }
    }
}

function Receive-ArmResponse {
    param($Task)
    $response = $Task.GetAwaiter().GetResult()
    try {
        $page = @{ Status = [int]$response.StatusCode }
        if ($page.Status -in 200,201,202) {
            $page.Body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        } elseif ($page.Status -ge 400 -and $null -ne $response.Content) {
            try {
                $errBody = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                if (-not [string]::IsNullOrWhiteSpace($errBody)) {
                    $errObj = ConvertFrom-Json -InputObject $errBody -AsHashtable -ErrorAction Stop
                    if ($errObj -is [System.Collections.IDictionary] -and $errObj.ContainsKey('error') -and $errObj['error'] -is [System.Collections.IDictionary] -and $errObj['error'].ContainsKey('code')) {
                        $errCode = $errObj['error']['code']
                        $diagnostic = (Get-ApimConfiguration).ArmDiagnostic
                        $page.ArmErrorCode = $diagnostic.UnknownCode
                        if ($errCode -is [string]) {
                            foreach ($knownCode in $diagnostic.AllowedCodes) {
                                if ([string]::Equals($errCode,$knownCode,[StringComparison]::Ordinal)) {
                                    $page.ArmErrorCode = $knownCode
                                    break
                                }
                            }
                        }
                    }
                }
            } catch { $null = $_ }
        }
        if ($response.Headers.Contains('Retry-After')) { $page.Delay = $response.Headers.RetryAfter }
        if ($response.Headers.Contains('Azure-AsyncOperation')) {
            $page.AsyncOperation = ($response.Headers.GetValues('Azure-AsyncOperation') | Select-Object -First 1)
        } elseif ($null -ne $response.Headers.Location) {
            $page.AsyncOperation = $response.Headers.Location.AbsoluteUri
        }
        return $page
    } finally {
        if ($null -ne $response) { $response.Dispose() }
    }
}

function Invoke-ArmPage {
    param($Client, [uri] $Address, [securestring] $Token)
    return Invoke-ArmGuardedHttp -Client $Client -Method 'GET' -Address $Address -Token $Token
}

function Get-ArmPage {
    param($Client, $Address, $Token, $Settings, $InitialPage = $null)
    $limits = $Settings.Limits
    for ($attempt = 0; ; $attempt++) {
        $page = if ($attempt -eq 0 -and $null -ne $InitialPage) { $InitialPage }
                else { Invoke-ArmPage -Client $Client -Address $Address -Token $Token }
        if ($page.Status -notin 429,500,502,503,504) { return $page }
        if ($attempt -ge $limits.MaxRetries) {
            $page.Failure = $Settings.Errors.RetryExhausted
            return $page
        }
        $delay = [Math]::Min([double]$limits.MaxRetryDelaySeconds, [Math]::Pow(2,$attempt))
        if ($page.ContainsKey('Delay')) {
            $header = $page.Delay
            if ($null -eq $header) {
                $page.Failure = $Settings.Errors.UnsafeRetryDelay
                return $page
            }
            $delay = if ($null -ne $header.Delta) { $header.Delta.TotalSeconds }
                     else { [Math]::Max(0.0, [Math]::Ceiling(($header.Date - [DateTimeOffset]::UtcNow).TotalSeconds)) }
            if ($delay -gt $limits.MaxRetryDelaySeconds) {
                $page.Failure = $Settings.Errors.UnsafeRetryDelay
                return $page
            }
        }
        Start-Sleep -Seconds $delay
    }
}

# Only asynchronous HTTP overlaps. The coordinator owns tokens, retries and results.
function Get-ArmDetailBatch {
    param($Client, [string[]] $Addresses, $Token, $Settings)
    $pending = [Collections.Generic.List[object]]::new()
    $pages = [Collections.Generic.List[object]]::new()
    $failed = $false
    try {
        foreach ($uri in $Addresses) {
            Invoke-ArmGuardedHttp -Client $Client -Method GET -Address $uri -Token $Token -Pending $pending
        }
    } finally {
        foreach ($work in $pending) {
            try { $pages.Add((Receive-ArmResponse -Task $work.Task)) }
            catch { $failed = $true }
            finally { $work.Request.Dispose() }
        }
        if ($pages.Count -and $pages.Status -contains 429) { $Client.ThrottleBlocked = $true }
    }
    if ($failed) { throw 'Detail transport failed.' }
    # Never retry one sibling while another is throttled or has failed.
    $rejected = @($pages | Where-Object { $_.Status -ne 200 })
    if ($rejected.Count -gt 1) {
        if ($Client.ThrottleBlocked) { return @{Status=429;Failure=$Settings.Errors.RetryExhausted} }
        return $rejected[0]
    }
    for ($i=0; $i -lt $pages.Count; $i++) {
        if ($pages[$i].Status -ne 200) {
            $pages[$i] = Get-ArmPage -Client $Client -Address $Addresses[$i] -Token $Token -Settings $Settings -InitialPage $pages[$i]
            if ($pages[$i].Status -ne 200) { return $pages[$i] }
            $Client.ThrottleBlocked = $false
        }
    }
    return @{Status=200; Bodies=@($pages.Body)}
}

function ConvertFrom-ArmPage {
    param([string] $Body, [string] $Shape, $Pagination)
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $document = [Text.Json.JsonDocument]::Parse($Body, $options)
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'Expected object.' }
        $record = ConvertFrom-Json -InputObject $Body -AsHashtable -DateKind String -ErrorAction Stop
        foreach ($key in $record.psbase.Keys) {
            if ($key -eq 'error' -or ($key -ieq $Pagination.Continuation -and $key -cne $Pagination.Continuation) -or
                ($key -ieq $Pagination.Items -and $key -cne $Pagination.Items) -or $key -in '@odata.nextLink','odata.nextLink') {
                throw 'Ambiguous envelope.'
            }
        }
        $next = $record[$Pagination.Continuation]
        if ($next -is [string] -and $next.Length -eq 0) { $next = $null }
        if ($null -ne $next -and $next -isnot [string]) { throw 'Invalid continuation.' }
        if ($Shape -eq 'Singleton') {
            if ($next -or $record.psbase.Count -eq 0 -or $record[$Pagination.Items] -is [array]) {
                throw 'Unexpected singleton.'
            }
            return @{ Items = @($record); Next = $null }
        }
        $items = $record[$Pagination.Items]
        if ($items -isnot [array]) { throw 'Invalid collection.' }
        foreach ($item in $items) {
            if ($item -isnot [System.Collections.IDictionary] -or $item.psbase.Count -eq 0) {
                throw 'Invalid item.'
            }
        }
        return @{ Items = $items; Next = $next }
    } finally {
        $document.Dispose()
    }
}

function Get-ArmHandler {
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    return $handler
}

# A run-owned client, constructed only with the reviewed handler. No generic
# HttpClient injection or process-global pool; credentials remain request-local.
class ApimInventoryReadClient : System.Net.Http.HttpClient {
    [bool] $ThrottleBlocked = $false

    static [Net.Http.HttpMessageHandler] CreateReviewedHandler() {
        return Get-ArmHandler
    }

    ApimInventoryReadClient([int] $TimeoutSeconds) : base([ApimInventoryReadClient]::CreateReviewedHandler()) {
        $this.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    }
}

function Get-ApimInventoryReadSession {
    <#
    .SYNOPSIS
        Constructs a run-owned read-only ARM client.
    .DESCRIPTION
        The caller owns disposal. The session holds no tokens or response bodies.
        Do not share across concurrent inventory runs or use for writes.
    #>
    [OutputType([Net.Http.HttpClient])]
    param([object] $Overrides = @{})
    $settings = Get-ApimConfiguration -Overrides $Overrides
    return [ApimInventoryReadClient]::new($settings.Limits.RequestTimeoutSeconds)
}

function Invoke-ApimInventoryRead {
    <#
    .SYNOPSIS
        Reads one catalog operation for one side of a validated inventory pair.
    .DESCRIPTION
        Returns safe transport status. Data receives unprojected in-memory records
        only after complete traversal. Never log, display or persist Data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $SourceResourceId,
        [Parameter(Mandatory)][string] $TargetResourceId,
        [Parameter(Mandatory)][string] $Role,
        [Parameter(Mandatory)][string] $ResourceType,
        [Parameter(Mandatory)][ref] $Data,
        [string] $Operation = 'Discovery',
        [hashtable] $Identifiers = @{},
        [hashtable] $TokenCache = $null,
        [object] $Overrides = @{},
        [object] $ReadSession = $null,
        [hashtable] $SecondIdentifiers = $null,
        [hashtable[]] $AdditionalIdentifiers = @()
    )
    $Data.Value = $null
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $states = $settings.CollectionStates
    $codes = $settings.Errors
    $result = [pscustomobject]@{ Status = $states.Error; Code = $codes.InvalidInput; HttpStatus = $null; Pages = 0 }
    $client = $token = $null
    $ownsClient = $null -eq $ReadSession
    try {
        $source = Resolve-ApimServiceIdentity $SourceResourceId
        $target = Resolve-ApimServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path -or $Role -notmatch '\A(?:Source|Target)\z' -or
            $Operation -cnotmatch '\A(?:Discovery|Detail|Preflight)\z') { return $result }
        $selected, $peer = if ($Role -eq 'Source') { $source, $target } else { $target, $source }
        $catalog = Get-ApimResourceCatalog
        $requestedType = $ResourceType
        $readEntries = @(if ($Operation -ceq 'Preflight') { $catalog.UserIdentityPreflight } else { $catalog.Resources })
        $entry = $readEntries.Where({ [string]::Equals($_.ResourceType,$requestedType,[StringComparison]::Ordinal) }, 'First') | Select-Object -First 1
        if ($null -eq $entry -or $entry.AssessmentOnly -or $entry.ContractStatus -ne 'Documented' -or
            $null -eq $entry[$Operation] -or $catalog.Method -cne [Net.Http.HttpMethod]::Get.Method) {
            $result.Status = $states.NotImplemented
            $result.Code = $codes.UnverifiedOperation
            return $result
        }
        $spec = $entry[$Operation]
        $path = Resolve-OperationPath $spec.Path $Identifiers
        $base = $settings.ArmEndpoint + $selected.Path + $path
        $address = $base + '?api-version=' + $catalog.ApiVersion
        $batchAddresses = [Collections.Generic.List[string]]::new()
        $batchAddresses.Add($address)
        $siblings = @()
        if ($null -ne $SecondIdentifiers) { $siblings += $SecondIdentifiers }
        $siblings += $AdditionalIdentifiers
        if ($siblings.Count) {
            if ($Operation -cne 'Detail' -or $spec.Shape -cne 'Singleton' -or $ownsClient -or
                $siblings.Count + 1 -gt $settings.Limits.MaxDetailConcurrency -or
                $siblings.Count + 1 -gt $settings.Limits.MaxPagesPerCollection) { return $result }
            $unique = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            [void]$unique.Add($address)
            foreach ($sibling in $siblings) {
                $siblingBase = $settings.ArmEndpoint + $selected.Path + (Resolve-OperationPath $spec.Path $sibling)
                $siblingAddress = $siblingBase + '?api-version=' + $catalog.ApiVersion
                if (-not $unique.Add($siblingAddress) -or -not (Test-PageAddress -Address $siblingAddress -Base $siblingBase -Version $catalog.ApiVersion)) { return $result }
                $batchAddresses.Add($siblingAddress)
            }
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $records = [Collections.Generic.List[object]]::new()
        if ($ownsClient) {
            $client = Get-ApimInventoryReadSession -Overrides $Overrides
        } else {
            if ($ReadSession.GetType() -ne [ApimInventoryReadClient] -or
                $ReadSession.Timeout.TotalSeconds -ne $settings.Limits.RequestTimeoutSeconds) { return $result }
            $client = $ReadSession
        }
        if ($client.ThrottleBlocked) { $result.Code = $codes.RetryExhausted; return $result }
        while ($address) {
            $result.HttpStatus = $null
            $result.Code = $codes.InvalidContinuation
            if (-not (Test-PageAddress -Address $address -Base $base -Version $catalog.ApiVersion) -or -not $seen.Add($address)) { return $result }
            if ($result.Pages -ge $settings.Limits.MaxPagesPerCollection) {
                $result.Code = $codes.PageLimitExceeded
                return $result
            }
            if ($null -eq $token) {
                $result.Code = $codes.AuthenticationFailed
                $token = Get-ApimReadToken -Subscription $selected.Subscription -PeerSubscription $peer.Subscription -TokenCache $TokenCache -Overrides $Overrides
            }
            $result.Code = $codes.TransportFailed
            $page = if ($siblings.Count) {
                Get-ArmDetailBatch -Client $client -Addresses $batchAddresses.ToArray() -Token $token -Settings $settings
            } else { Get-ArmPage -Client $client -Address $address -Token $token -Settings $settings }
            $result.HttpStatus = $page.Status
            if ($page.Status -ne 200) {
                # Never continue to another collection after an exhausted or unsafe
                # throttle response. New inventories require a fresh operator run.
                if ($page.Status -eq 429) { $client.ThrottleBlocked = $true }
                $result.Code = $codes.HttpFailed
                if ($page.ContainsKey("Failure")) { $result.Code = $page.Failure }
                elseif ($page.Status -eq 401) { $result.Code = $codes.AuthenticationFailed; if (!$result.Pages) { $result.Status = $states.Denied } }
                elseif ($page.Status -eq 403) { $result.Code = $codes.AccessDenied; if (!$result.Pages) { $result.Status = $states.Denied } }
                elseif ($page.Status -eq 404) { $result.Code = $codes.MissingResource; if (!$result.Pages) { $result.Status = $states.NotFound } }
                elseif ($page.Status -ge 300 -and $page.Status -lt 400) { $result.Code = $codes.UnexpectedRedirect }
                return $result
            }
            $result.Code = $codes.InvalidResponse
            $bodies = if ($siblings.Count) { $page.Bodies } else { $page.Body }
            foreach ($body in $bodies) {
                $batch = ConvertFrom-ArmPage -Body $body -Shape $spec.Shape -Pagination $catalog.Pagination
                $records.AddRange([object[]]$batch.Items)
                $result.Pages++
            }
            $result.Status = $states.Partial
            $address = $batch.Next
        }
        $Data.Value = $records.ToArray()
        $result.Status = $states.Complete
        $result.Code = $null
        return $result
    } catch {
        return $result
    } finally {
        if ($ownsClient -and $null -ne $client) { $client.Dispose() }
        if ($null -ne $token) { $token.Dispose() }
    }
}

function Test-AadTenantLabel {
    param($Value)
    if ($Value -isnot [string]) { return $false }
    $id = [guid]::Empty
    if ([guid]::TryParseExact($Value,'D',[ref]$id)) { return $id -ne [guid]::Empty }
    return $Value -cmatch '\A(?i:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?i:[a-z]{2,63})\z'
}

function Get-AadProviderEvidence {
    param($Record,[string] $ServiceId,$Contract,[switch] $Target)
    if ($Record -isnot [System.Collections.IDictionary] -or
        $Record['id'] -isnot [string] -or $Record['name'] -isnot [string] -or $Record['type'] -isnot [string] -or
        -not [string]::Equals($Record['id'],($ServiceId + $Contract.Preflight.Path),[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($Record['name'],$Contract.ProviderName,[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($Record['type'],$Contract.ArmType,[StringComparison]::OrdinalIgnoreCase)) { return $null }
    $props = $Record['properties']
    if ($props -isnot [System.Collections.IDictionary] -or $props['type'] -isnot [string] -or
        -not [string]::Equals($props['type'],$Contract.ProviderName,[StringComparison]::OrdinalIgnoreCase)) { return $null }
    $appId = [guid]::Empty
    if ($props['clientId'] -isnot [string] -or -not [guid]::TryParseExact($props['clientId'],'D',[ref]$appId) -or $appId -eq [guid]::Empty) { return $null }
    $authority = $props['authority']
    if ($authority -isnot [string] -or -not ([string[]]$Contract.AuthorityHosts).Contains($authority.ToLowerInvariant())) { return $null }
    if ($Target -and ($props['clientLibrary'] -isnot [string] -or $Contract.TargetClientLibraries -cnotcontains $props['clientLibrary'])) { return $null }
    # Without Graph or a trusted tenant mapping, do not resolve domain/GUID aliases
    # or infer a user's tenant from an opaque identity ID.
    $tenants = $props['allowedTenants']
    if ($tenants -isnot [array] -or $tenants.Count -ne 1 -or -not (Test-AadTenantLabel $tenants[0])) { return $null }
    $tenant = $tenants[0]
    $signin = $props['signinTenant']
    if ($null -ne $signin -and ($signin -isnot [string] -or
        ($signin.Length -ne 0 -and -not [string]::Equals($signin,$tenant,[StringComparison]::OrdinalIgnoreCase)))) { return $null }
    return @{ Tenant = $tenant.ToLowerInvariant(); Authority = $authority.ToLowerInvariant() }
}

function Get-ApimUserCreateBlockCode {
    <#
    .SYNOPSIS
        Returns a fixed failure code or null for a candidate new user.
    .DESCRIPTION
        Reads only the cataloged Entra provider configuration on each side. Checks
        configured single-tenant compatibility, not the user's actual tenant or login.
        Never returns provider configuration, secrets or identifiers.
    #>
    [OutputType([string])]
    param([string] $SourceResourceId,[string] $TargetResourceId,$Properties,[hashtable] $TokenCache = $null,[object] $Overrides = @{})
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $codes = $settings.Errors
    $contract = (Get-ApimResourceCatalog).UserIdentityPreflight
    try {
        if ($Properties -isnot [System.Collections.IDictionary]) { return $codes.InvalidUserIdentity }
        if ($Properties.Contains('state') -and ($Properties['state'] -isnot [string] -or $contract.AllowedUserStates -cnotcontains $Properties['state'])) {
            return $codes.UnsafeUserState
        }
        if (-not $Properties.Contains('identities')) { return $null }
        $identities = $Properties['identities']
        if ($identities -isnot [array]) { return $codes.InvalidUserIdentity }
        $providers = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($identity in $identities) {
            if ($identity -isnot [System.Collections.IDictionary] -or $identity.psbase.Count -ne 2 -or
                $identity['provider'] -isnot [string] -or $identity['id'] -isnot [string] -or
                [string]::IsNullOrWhiteSpace($identity['id']) -or $identity['id'] -match '[\p{Cc}\p{Cf}]' -or
                -not $providers.Add($identity['provider'])) { return $codes.InvalidUserIdentity }
            if (-not [string]::Equals($identity['provider'],$contract.LocalProviderName,[StringComparison]::OrdinalIgnoreCase) -and
                -not [string]::Equals($identity['provider'],$contract.ProviderName,[StringComparison]::OrdinalIgnoreCase)) { return $codes.IdentityProviderUnsupported }
        }
        if (-not $providers.Contains($contract.ProviderName)) { return $null }
        $evidence = @{}
        foreach ($role in 'Source','Target') {
            $data = $null
            $read = Invoke-ApimInventoryRead -SourceResourceId $SourceResourceId -TargetResourceId $TargetResourceId -Role $role -ResourceType $contract.ResourceType -Operation 'Preflight' -Data ([ref]$data) -TokenCache $TokenCache -Overrides $Overrides
            if ($read.Status -cne $settings.CollectionStates.Complete -or @($data).Count -ne 1) { return $codes.IdentityProviderUnverified }
            $serviceId = if ($role -ceq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $evidence[$role] = Get-AadProviderEvidence -Record $data[0] -ServiceId $serviceId -Contract $contract -Target:($role -ceq 'Target')
            if ($null -eq $evidence[$role]) { return $codes.IdentityProviderUnverified }
        }
        if ($evidence.Source.Tenant -cne $evidence.Target.Tenant -or $evidence.Source.Authority -cne $evidence.Target.Authority) { return $codes.IdentityProviderMismatch }
        return $null
    } catch {
        return $codes.IdentityProviderUnverified
    }
}

function Test-ApprovedPlanItem {
    param([hashtable] $PlanItem, [string] $ResourceType, [string] $ExpectedTargetArmId, $Settings)
    return ($PlanItem['Approved'] -eq $true -and
        $PlanItem['PreflightVerified'] -eq $true -and
        $PlanItem['Decision'] -ceq $Settings.Execution.ApprovalDecision -and
        $PlanItem['Action'] -ceq 'Create' -and
        $PlanItem['ResourceType'] -ceq $ResourceType -and
        [string]::Equals([string]$PlanItem['TargetArmId'], $ExpectedTargetArmId, [StringComparison]::OrdinalIgnoreCase))
}

function Build-GuardedWriteQuery {
    param([hashtable] $AllowedQuery)
    $parts = [Collections.Generic.List[string]]::new()
    if ($AllowedQuery.ContainsKey('notify')) { $parts.Add('notify=' + $AllowedQuery['notify']) }
    $parts.Add('api-version=' + $AllowedQuery['api-version'])
    return ($parts -join '&')
}

function Invoke-ApimSecretRead {
    <#
    .SYNOPSIS
        Executes an allowlisted read-only APIM secret retrieval POST action in memory.
    .DESCRIPTION
        Permits only cataloged listSecrets and listValue actions in Execute or Validate mode.
        Populates Data in memory only on HTTP 200; never logs or returns secret values in summary.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $SourceResourceId,
        [Parameter(Mandatory)][string] $TargetResourceId,
        [Parameter(Mandatory)][string] $Role,
        [Parameter(Mandatory)][string] $ActionId,
        [Parameter(Mandatory)][string] $Mode,
        [Parameter(Mandatory)][hashtable] $Identifiers,
        [Parameter(Mandatory)][ref] $Data,
        [hashtable] $TokenCache = $null,
        [object] $Overrides = @{}
    )
    $Data.Value = $null
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $states = $settings.CollectionStates
    $codes = $settings.Errors
    $result = [pscustomobject]@{ Status = $settings.Execution.Blocked; Code = $codes.P0GuardBlocked; HttpStatus = $null; ArmErrorCode = $null }
    $client = $token = $null
    try {
        $source = Resolve-ApimServiceIdentity $SourceResourceId
        $target = Resolve-ApimServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path -or $Role -cnotmatch '\A(?:Source|Target)\z' -or $Mode -cnotmatch '\A(?:Execute|Validate)\z') { return $result }
        $catalog = Get-ApimResourceCatalog
        $actionName = $ActionId
        $contract = $catalog.SecretReadContracts.Where({ [string]::Equals($_.ActionId,$actionName,[StringComparison]::Ordinal) }, 'First') | Select-Object -First 1
        if ($null -eq $contract -or $contract.Method -cne 'POST' -or
            ($contract.RoleModeMatrix[$Role] -cnotcontains $Mode)) { return $result }
        $writeContract = $catalog.WriteContracts.Where({ [string]::Equals($_.ResourceType,$contract.ResourceType,[StringComparison]::Ordinal) }, 'First') | Select-Object -First 1
        if ($null -ne $writeContract) {
            foreach ($idVal in $Identifiers.psbase.Values) {
                if ($writeContract.BlockedIdentifiers -contains $idVal) { return $result }
            }
        }
        $path = Resolve-OperationPath $contract.Path $Identifiers
        $selected, $peer = if ($Role -ceq 'Source') { $source, $target } else { $target, $source }
        $address = [uri]($settings.ArmEndpoint + $selected.Path + $path + '?api-version=' + $contract.ApiVersion)
        $result.Status = $states.Error
        $result.Code = $codes.AuthenticationFailed
        $token = Get-ApimReadToken -Subscription $selected.Subscription -PeerSubscription $peer.Subscription -TokenCache $TokenCache -Overrides $Overrides
        $client = [Net.Http.HttpClient]::new((Get-ArmHandler))
        $client.Timeout = [TimeSpan]::FromSeconds($settings.Limits.RequestTimeoutSeconds)
        $result.Code = $codes.TransportFailed
        $response = Invoke-ArmGuardedHttp -Client $client -Method 'POST' -Address $address -Token $token
        $result.HttpStatus = $response.Status
        if ($response.ContainsKey('ArmErrorCode')) { $result.ArmErrorCode = $response['ArmErrorCode'] }
        if ($response.Status -ne 200) {
            $result.Code = if ($response.Status -eq 401) { $result.Status = $states.Denied; $codes.AuthenticationFailed }
                           elseif ($response.Status -eq 403) { $result.Status = $states.Denied; $codes.AccessDenied }
                           elseif ($response.Status -eq 404) { $result.Status = $states.NotFound; $codes.MissingResource }
                           elseif ($response.Status -ge 300 -and $response.Status -lt 400) { $codes.UnexpectedRedirect }
                           else { $codes.HttpFailed }
            return $result
        }
        $result.Code = $codes.InvalidResponse
        $options = [Text.Json.JsonDocumentOptions]::new()
        $options.AllowDuplicateProperties = $false
        $doc = [Text.Json.JsonDocument]::Parse($response.Body, $options)
        try {
            if ($doc.RootElement.ValueKind -ne 'Object') { return $result }
            $raw = ConvertFrom-Json -InputObject $response.Body -AsHashtable -DateKind String -ErrorAction Stop
        } finally { $doc.Dispose() }
        $filtered = @{}
        foreach ($field in $contract.ResponseFields) {
            if (-not $raw.ContainsKey($field) -or [string]::IsNullOrEmpty($raw[$field])) { return $result }
            $filtered[$field] = $raw[$field]
        }
        $Data.Value = $filtered
        $result.Status = $states.Complete
        $result.Code = $null
        return $result
    } catch {
        return $result
    } finally {
        if ($null -ne $client) { $client.Dispose() }
        if ($null -ne $token) { $token.Dispose() }
    }
}

function Invoke-ApimTargetCreate {
    <#
    .SYNOPSIS
        Executes one P0-guarded, strictly additive create-only PUT against the destination APIM.
    .DESCRIPTION
        Enforces catalog write contract, approved execution plan binding, forbidden-header
        prohibition (never If-Match), If-None-Match wildcard precondition, payload allowlist,
        GET-only LRO polling, and immediate fail-stop without overwrite or deletion.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $SourceResourceId,
        [Parameter(Mandatory)][string] $TargetResourceId,
        [Parameter(Mandatory)][string] $ResourceType,
        [Parameter(Mandatory)][hashtable] $Identifiers,
        [Parameter(Mandatory)][hashtable] $PlanItem,
        [hashtable] $Properties = $null,
        [hashtable] $Headers = @{},
        [hashtable] $TokenCache = $null,
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $execStates = $settings.Execution.States
    $codes = $settings.Errors
    $result = [pscustomobject]@{ Status = $execStates.Blocked; Code = $codes.P0GuardBlocked; HttpStatus = $null; ArmErrorCode = $null }
    $client = $token = $null
    try {
        $source = Resolve-ApimServiceIdentity $SourceResourceId
        $target = Resolve-ApimServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path) { return $result }
        $catalog = Get-ApimResourceCatalog
        $requestedType = $ResourceType
        $contract = $catalog.WriteContracts.Where({ [string]::Equals($_.ResourceType,$requestedType,[StringComparison]::Ordinal) }, 'First') | Select-Object -First 1
        if ($null -eq $contract -or $contract.Method -cne 'PUT') { return $result }
        foreach ($hdrKey in $Headers.psbase.Keys) {
            if ($contract.ForbiddenHeaders -contains $hdrKey) { return $result }
        }
        foreach ($idVal in $Identifiers.psbase.Values) {
            if ($contract.BlockedIdentifiers -contains $idVal) { return $result }
        }
        $path = Resolve-OperationPath $contract.Path $Identifiers
        $expectedTargetArmId = $target.Path + $path
        if (-not (Test-ApprovedPlanItem -PlanItem $PlanItem -ResourceType $contract.ResourceType -ExpectedTargetArmId $expectedTargetArmId -Settings $settings)) {
            return $result
        }
        $bodyJson = $null
        if ($contract.EmptyBodyRequired) {
            if ($null -ne $Properties -and $Properties.psbase.Count -gt 0) { return $result }
        } else {
            if ($null -eq $Properties -or $Properties.psbase.Count -eq 0) { return $result }
            foreach ($propKey in $Properties.psbase.Keys) {
                if (($contract.ForbiddenProperties -contains $propKey) -or ($contract.AllowedProperties -cnotcontains $propKey)) {
                    return $result
                }
            }
            if ($contract.ResourceType -ceq 'Group' -and $Properties.ContainsKey('type') -and [string]$Properties['type'] -ieq 'system') {
                return $result
            }
            if ($contract.ResourceType -cin 'ApiPolicy','OperationPolicy','ProductPolicy' -and (-not $Properties.ContainsKey('format') -or ([string]$Properties['format'] -cnotin 'rawxml','xml'))) {
                return $result
            }
            if ($contract.ResourceType -ceq 'Api' -and $Properties.ContainsKey('apiType') -and [string]$Properties['apiType'] -ine 'http') {
                return $result
            }
            if ($contract.ResourceType -ceq 'Api' -and ($Identifiers['apiId'] -like '*;rev=*') -and $Properties.ContainsKey('isCurrent') -and ($Properties['isCurrent'] -eq $true)) {
                return $result
            }
            if ($contract.ResourceType -ceq 'Subscription') {
                if ($Properties.ContainsKey('scope') -and [string]$Properties['scope'] -cnotmatch '\A/(?:products|apis)/[A-Za-z0-9_.~@-]+\z') {
                    return $result
                }
                if ($Properties.ContainsKey('ownerId') -and [string]$Properties['ownerId'] -cnotmatch '\A/users/[A-Za-z0-9_.~@-]+\z') {
                    return $result
                }
            }
            if ($contract.ResourceType -ceq 'User') {
                $blockCode = Get-ApimUserCreateBlockCode -SourceResourceId $SourceResourceId -TargetResourceId $TargetResourceId -Properties $Properties -TokenCache $TokenCache -Overrides $Overrides
                if ($blockCode) { $result.Code = $blockCode; return $result }
            }
            $bodyJson = ConvertTo-Json -InputObject @{ properties = $Properties } -Depth 16 -Compress -WarningAction Stop -ErrorAction Stop
        }
        $requestHeaders = @{}
        $requireIfNoneMatch = ($contract.Precondition -ceq 'IfNoneMatchWildcard')
        if ($requireIfNoneMatch) { $requestHeaders['If-None-Match'] = '*' }
        $query = Build-GuardedWriteQuery -AllowedQuery $contract.AllowedQueryParameters
        $address = [uri]($settings.ArmEndpoint + $expectedTargetArmId + '?' + $query)
        $result.Status = $execStates.Failed
        $result.Code = $codes.AuthenticationFailed
        $token = Get-ApimReadToken -Subscription $target.Subscription -PeerSubscription $source.Subscription -TokenCache $TokenCache -Overrides $Overrides
        $client = [Net.Http.HttpClient]::new((Get-ArmHandler))
        $client.Timeout = [TimeSpan]::FromSeconds($settings.Limits.RequestTimeoutSeconds)
        $result.Status = $execStates.Uncertain
        $result.Code = $codes.UncertainWriteOutcome
        $response = Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $address -Token $token -Headers $requestHeaders -Body $bodyJson -RequireIfNoneMatch:$requireIfNoneMatch
        $result.HttpStatus = $response.Status
        if ($response.ContainsKey('ArmErrorCode')) { $result.ArmErrorCode = $response['ArmErrorCode'] }
        if ($response.Status -eq 201 -or ($response.Status -eq 200 -and -not $requireIfNoneMatch)) {
            $result.Status = $execStates.Created
            $result.Code = $null
            return $result
        }
        if ($response.Status -eq 200 -and $requireIfNoneMatch) {
            $result.Status = $execStates.Uncertain
            $result.Code = $codes.OverwriteSuspected
            return $result
        }
        if ($response.Status -eq 202 -and $contract.SupportsLro) {
            $result.Status = $execStates.Uncertain
            $result.Code = $codes.LroTimeout
            if (-not $response.ContainsKey('AsyncOperation') -or [string]::IsNullOrWhiteSpace($response.AsyncOperation)) { return $result }
            $pollUri = [uri]$response.AsyncOperation
            if (-not $pollUri.IsAbsoluteUri -or -not [string]::Equals($pollUri.GetLeftPart([UriPartial]::Authority),$settings.ArmEndpoint,[StringComparison]::Ordinal)) {
                return $result
            }
            $lastDelay = if ($response.ContainsKey('Delay')) { $response['Delay'] } else { $null }
            for ($poll = 0; $poll -lt $settings.Execution.MaxLroPolls; $poll++) {
                $waitSec = if ($null -ne $lastDelay -and $null -ne $lastDelay.Delta) {
                    [Math]::Min([Math]::Max(1, [int][Math]::Ceiling($lastDelay.Delta.TotalSeconds)), 30)
                } else { $settings.Execution.LroPollDelaySeconds }
                Start-Sleep -Seconds $waitSec
                $lro = Invoke-ArmGuardedHttp -Client $client -Method 'GET' -Address $pollUri -Token $token
                $lastDelay = if ($lro.ContainsKey('Delay')) { $lro['Delay'] } else { $null }
                $result.HttpStatus = $lro.Status
                if ($lro.Status -in 200,201) {
                    $lroBody = ConvertFrom-Json -InputObject $lro.Body -AsHashtable -DateKind String -ErrorAction Stop
                    if ($lroBody.ContainsKey('status')) {
                        $lroStatus = [string]$lroBody['status']
                        if ($lroStatus -ieq 'Succeeded') { $result.Status = $execStates.Created; $result.Code = $null; return $result }
                        if ($lroStatus -iin 'Failed','Canceled') { $result.Status = $execStates.Failed; $result.Code = $codes.LroFailed; return $result }
                    } elseif ($lro.Status -eq 201 -or $lroBody.ContainsKey('id') -or $lroBody.ContainsKey('properties')) {
                        $result.Status = $execStates.Created; $result.Code = $null; return $result
                    }
                } elseif ($lro.Status -ne 202) {
                    $result.Status = $execStates.Uncertain
                    $result.Code = $codes.UncertainWriteOutcome
                    return $result
                }
            }
            return $result
        }
        if ($response.Status -eq 412) { $result.Status = $execStates.Blocked; $result.Code = $codes.PreconditionFailed; return $result }
        if ($response.Status -eq 409) { $result.Status = $execStates.Blocked; $result.Code = $codes.TargetConflict; return $result }
        if ($response.Status -eq 401) { $result.Status = $execStates.Failed; $result.Code = $codes.AuthenticationFailed; return $result }
        if ($response.Status -eq 403) { $result.Status = $execStates.Failed; $result.Code = $codes.AccessDenied; return $result }
        if ($response.Status -ge 300 -and $response.Status -lt 400) { $result.Status = $execStates.Failed; $result.Code = $codes.UnexpectedRedirect; return $result }
        if ($response.Status -ge 500) { $result.Status = $execStates.Uncertain; $result.Code = $codes.UncertainWriteOutcome; return $result }
        $result.Status = $execStates.Failed
        $result.Code = $codes.HttpFailed
        return $result
    } catch {
        if ($null -eq $result.ArmErrorCode) { $result.ArmErrorCode = $codes.TransportFailed }
        return $result
    } finally {
        if ($null -ne $client) { $client.Dispose() }
        if ($null -ne $token) { $token.Dispose() }
    }
}

Export-ModuleMember -Function Get-ApimInventoryReadSession,Get-ApimUserCreateBlockCode,Invoke-ApimInventoryRead,Invoke-ApimSecretRead,Invoke-ApimTargetCreate
