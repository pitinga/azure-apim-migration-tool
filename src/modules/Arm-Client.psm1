#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Azure-Authentication') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Resolve-ServiceIdentity {
    param([string] $ResourceId)
    $pattern = '\A/subscriptions/(?<sub>[0-9a-f-]{36})/resourceGroups/(?<group>[a-z0-9_.()-]{1,90})/providers/Microsoft\.ApiManagement/service/(?<service>[a-z0-9][a-z0-9-]{0,48}[a-z0-9])/?\z'
    if ($ResourceId -cmatch '[^\x20-\x7e]' -or $ResourceId -notmatch $pattern -or
        $Matches.group.EndsWith('.')) { throw 'Invalid service ID.' }
    $sub = [guid]::ParseExact($Matches.sub,'D')
    if ($sub -eq [guid]::Empty) { throw 'Invalid subscription.' }
    return @{
        Subscription = $sub
        Path = "/subscriptions/$sub/resourceGroups/$($Matches.group)/providers/Microsoft.ApiManagement/service/$($Matches.service)"
    }
}

function Resolve-OperationPath {
    param([string] $Template, [hashtable] $Identifiers)
    $path = $Template
    $slots = [regex]::Matches($Template, '\{(\w+)\}')
    if ($null -eq $Identifiers -or $Identifiers.psbase.Count -ne $slots.Count) { throw 'Invalid bindings.' }
    foreach ($slot in $slots) {
        $name = $slot.Groups[1].Value
        $value = $Identifiers[$name]
        if ($value -isnot [string] -or $value -cnotmatch '\A[A-Za-z0-9_~@.-]+(?:;rev=[0-9]+)?\z' -or
            $value -in '.', '..' -or ($value.Contains(';') -and $name -ne 'apiId')) {
            throw 'Invalid segment.'
        }
        $path = $path.Replace($slot.Value, [uri]::EscapeDataString($value))
    }
    return $path
}

function Test-PageAddress {
    param([string] $Address, [string] $Base, [string] $Version)
    # Compare the raw path before URI normalization. Never rebuild an opaque query.
    $prefix = $Base + '?'
    if (-not $Address.StartsWith($prefix, [StringComparison]::Ordinal) -or
        $Address -cmatch '[^\x21-\x7E]|[#\\]|%(?![0-9a-fA-F]{2})') { return $false }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pair in $Address.Substring($prefix.Length).Split('&')) {
        $parts = $pair.Split('=',2)
        if ($parts.Length -ne 2 -or -not $parts[1]) { return $false }
        $key = [uri]::UnescapeDataString($parts[0])
        if ($key -cnotin 'api-version','$skip','$top','$skiptoken','skipToken','skip','top' -or
            -not $names.Add($key)) { return $false }
        if ($key -eq 'api-version' -and $parts[1] -cne $Version) { return $false }
    }
    return $names.Contains('api-version')
}

function Invoke-ArmPage {
    param($Client, [uri] $Address, [securestring] $Token)
    $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $Address)
    $response = $null
    try {
        $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new(
            'Bearer', [Net.NetworkCredential]::new('', $Token).Password)
        $response = $Client.SendAsync($request).GetAwaiter().GetResult()
        $page = @{ Status = [int]$response.StatusCode }
        if ($page.Status -eq 200) {
            $page.Body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        } elseif ($response.Headers.Contains('Retry-After')) {
            $page.Delay = $response.Headers.RetryAfter
        }
        return $page
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Get-ArmPage {
    param($Client, $Address, $Token, $Settings)
    $limits = $Settings.Limits
    for ($attempt = 0; ; $attempt++) {
        $page = Invoke-ArmPage -Client $Client -Address $Address -Token $Token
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
        if ($null -ne $next -and ($next -isnot [string] -or -not $next)) { throw 'Invalid continuation.' }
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
        [object] $Overrides = @{}
    )
    $Data.Value = $null
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $states = $settings.CollectionStates
    $codes = $settings.Errors
    $result = [pscustomobject]@{ Status = $states.Error; Code = $codes.InvalidInput; HttpStatus = $null; Pages = 0 }
    $client = $token = $null
    try {
        $source = Resolve-ServiceIdentity $SourceResourceId
        $target = Resolve-ServiceIdentity $TargetResourceId
        if ($source.Path -eq $target.Path -or $Role -notin 'Source','Target' -or
            $Operation -notin 'Discovery','Detail') { return $result }
        $selected, $peer = if ($Role -eq 'Source') { $source, $target } else { $target, $source }
        $catalog = Get-ApimResourceCatalog
        $requestedType = $ResourceType
        $entry = $catalog.Resources.Where({ $_.ResourceType -ceq $requestedType }, 'First') | Select-Object -First 1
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
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $records = [Collections.Generic.List[object]]::new()
        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $false
        $handler.UseCookies = $false
        $client = [Net.Http.HttpClient]::new($handler)
        $client.Timeout = [TimeSpan]::FromSeconds($settings.Limits.RequestTimeoutSeconds)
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
                $token = Get-ApimReadToken -Subscription $selected.Subscription -PeerSubscription $peer.Subscription -Overrides $Overrides
            }
            $result.Code = $codes.TransportFailed
            $page = Get-ArmPage -Client $client -Address $address -Token $token -Settings $settings
            $result.HttpStatus = $page.Status
            if ($page.Status -ne 200) {
                $result.Code = $codes.HttpFailed
                if ($page.ContainsKey("Failure")) { $result.Code = $page.Failure }
                elseif ($page.Status -eq 401) { $result.Code = $codes.AuthenticationFailed; if (!$result.Pages) { $result.Status = $states.Denied } }
                elseif ($page.Status -eq 403) { $result.Code = $codes.AccessDenied; if (!$result.Pages) { $result.Status = $states.Denied } }
                elseif ($page.Status -eq 404) { $result.Code = $codes.MissingResource; if (!$result.Pages) { $result.Status = $states.NotFound } }
                elseif ($page.Status -ge 300 -and $page.Status -lt 400) { $result.Code = $codes.UnexpectedRedirect }
                return $result
            }
            $result.Code = $codes.InvalidResponse
            $batch = ConvertFrom-ArmPage -Body $page.Body -Shape $spec.Shape -Pagination $catalog.Pagination
            $records.AddRange([object[]]$batch.Items)
            $result.Pages++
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
        if ($null -ne $client) { $client.Dispose() }
        if ($null -ne $token) { $token.Dispose() }
    }
}

Export-ModuleMember -Function Invoke-ApimInventoryRead
