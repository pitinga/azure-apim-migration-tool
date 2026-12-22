#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Resource-Catalog','Private-Storage','Azure-Authentication','Arm-Client','Inventory-APIm','Inventory-Output','Plan-Migration-APIm','Plan-Approval','Execute-Migration-APIm','Validate-Migration-APIm','Logging') {
        Import-Module "$PSScriptRoot/../src/modules/$module.psm1" -Force -ErrorAction Stop
    }

    if (-not ('SyntheticM4ArmHandler' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public sealed class SyntheticM4ArmHandler : HttpMessageHandler {
    private readonly Func<HttpRequestMessage, string, HttpResponseMessage> _dispatch;
    public SyntheticM4ArmHandler(Func<HttpRequestMessage, string, HttpResponseMessage> dispatch) {
        _dispatch = dispatch;
    }
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) {
        string body = request.Content != null ? request.Content.ReadAsStringAsync().GetAwaiter().GetResult() : null;
        return Task.FromResult(_dispatch(request, body));
    }
}
'@
    }

    function Get-M4PrivateDirectory {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir.FullName, [IO.UnixFileMode]448) }
        return $dir.FullName
    }

    function Write-M4PrivateJson {
        param([string] $Path, [object] $Value)
        $json = ConvertTo-Json -InputObject $Value -Depth 12 -Compress
        $opts = [IO.FileStreamOptions]@{ Mode = [IO.FileMode]::CreateNew; Access = [IO.FileAccess]::Write; Share = [IO.FileShare]::None }
        if (-not $IsWindows) { $opts.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
        $writer = [IO.StreamWriter]::new($Path, [Text.UTF8Encoding]::new($false, $true), $opts)
        try { $writer.Write($json) } finally { $writer.Dispose() }
    }

    function ConvertTo-M4JsonResponse {
        param([int] $Status, [object] $Body)
        $resp = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$Status)
        $json = if ($null -eq $Body) { '' } elseif ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Depth 12 -Compress }
        $resp.Content = [Net.Http.StringContent]::new($json, [Text.UTF8Encoding]::new($false), 'application/json')
        return $resp
    }
}

Describe 'M4-3 Policy and Tag additive contracts end-to-end' {
    It 'executes, validates, and idempotently reruns OperationPolicy, ProductPolicy, Tag, Tag links, and ApiTagDescription' {
        $srcSub = [guid]::NewGuid().ToString('D')
        $tgtSub = [guid]::NewGuid().ToString('D')
        $tenantId = [guid]::NewGuid().ToString('D')
        $sourceId = "/subscriptions/$srcSub/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-m4"
        $targetId = "/subscriptions/$tgtSub/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-m4"

        $wireLog = [Collections.Generic.List[hashtable]]::new()
        $state = @{
            Source = @{
                Sku = 'Developer'
                Entities = @{
                    '/apis/a1' = @{ id = "$sourceId/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Orders API'; path = 'orders'; type = 'http'; protocols = @('https'); apiRevision = '1'; isCurrent = $true } }
                    '/apis/a1/operations/op1' = @{ id = "$sourceId/apis/a1/operations/op1"; name = 'op1'; type = 'Microsoft.ApiManagement/service/apis/operations'; properties = @{ displayName = 'Get Order'; method = 'GET'; urlTemplate = '/order' } }
                    '/apis/a1/operations/op1/policies/policy' = @{ id = "$sourceId/apis/a1/operations/op1/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/apis/operations/policies'; properties = @{ format = 'rawxml'; value = '<policies><inbound><base/></inbound></policies>' } }
                    '/apis/a1/tagDescriptions/t1' = @{ id = "$sourceId/apis/a1/tagDescriptions/t1"; name = 't1'; type = 'Microsoft.ApiManagement/service/apis/tagDescriptions'; properties = @{ description = 'Orders tag'; externalDocsUrl = 'https://docs.example.invalid'; externalDocsDescription = 'Docs' } }
                    '/products/p1' = @{ id = "$sourceId/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'Starter'; subscriptionRequired = $true; approvalRequired = $false; state = 'published' } }
                    '/products/p1/policies/policy' = @{ id = "$sourceId/products/p1/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/products/policies'; properties = @{ format = 'rawxml'; value = '<policies><inbound><base/></inbound></policies>' } }
                    '/tags/t1' = @{ id = "$sourceId/tags/t1"; name = 't1'; type = 'Microsoft.ApiManagement/service/tags'; properties = @{ displayName = 'Public' } }
                }
                TagApiLinks = @{ 't1' = @('a1') }
                TagProductLinks = @{ 't1' = @('p1') }
                TagOperationLinks = @{ 't1' = @("$sourceId/apis/a1/operations/op1") }
            }
            Target = @{
                Sku = 'StandardV2'
                Entities = @{}
                TagApiLinks = @{}
                TagProductLinks = @{}
                TagOperationLinks = @{}
            }
        }

        $delegate = [Func[Net.Http.HttpRequestMessage, string, Net.Http.HttpResponseMessage]]{
            param([Net.Http.HttpRequestMessage] $req, [string] $bodyText)
            $ifNoneMatch = if ($req.Headers.Contains('If-None-Match')) { ($req.Headers.GetValues('If-None-Match') -join ',') } else { $null }
            $ifMatch = if ($req.Headers.Contains('If-Match')) { ($req.Headers.GetValues('If-Match') -join ',') } else { $null }
            $absPath = [uri]::UnescapeDataString($req.RequestUri.AbsolutePath)
            $wireLog.Add(@{ Method = $req.Method.Method; Path = $absPath; IfNoneMatch = $ifNoneMatch; IfMatch = $ifMatch; Body = $bodyText })

            $role = if ($absPath.StartsWith($sourceId, [StringComparison]::OrdinalIgnoreCase)) { 'Source' } else { 'Target' }
            $base = if ($role -ceq 'Source') { $sourceId } else { $targetId }
            $rel = $absPath.Substring($base.Length)
            $store = $state[$role]

            if ($req.Method.Method -ceq 'GET') {
                if ($rel -ceq '') {
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $store.Sku } }
                }
                $lookupRel = $rel -replace ';rev=1(?=/|$)',''
                if ($store.Entities.ContainsKey($lookupRel)) {
                    $ent = $store.Entities[$lookupRel]
                    if ($rel -cne $lookupRel) {
                        $rev = @{}
                        foreach ($ek in $ent.Keys) { $rev[$ek] = $ent[$ek] }
                        $rev['id'] = "$base$rel"
                        if ($rel -notmatch '/policies/policy$|/operations/|/tagDescriptions/') { $rev['name'] = $rel.Split('/')[-1] }
                        return ConvertTo-M4JsonResponse -Status 200 -Body $rev
                    }
                    return ConvertTo-M4JsonResponse -Status 200 -Body $ent
                }
                if ($rel -match '^/apis/([^/]+)/revisions$') {
                    $aid = $Matches[1]
                    if ($store.Entities.ContainsKey("/apis/$aid")) {
                        return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @(@{ apiId = "$base/apis/$aid;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true }) }
                    }
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @() }
                }
                if ($rel -match '^/apis/([^/]+)(?:;rev=1)?/operations$') {
                    $prefix = "/apis/$($Matches[1])/operations/"
                    $vals = @($store.Entities.Keys | Where-Object { $_ -match "^$([regex]::Escape($prefix))[^/]+$" } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/apis/([^/]+)(?:;rev=1)?/operations/([^/]+)/policies$') {
                    $pk = "/apis/$($Matches[1])/operations/$($Matches[2])/policies/policy"
                    $vals = if ($store.Entities.ContainsKey($pk)) { @($store.Entities[$pk]) } else { @() }
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/apis/([^/]+)(?:;rev=1)?/tagDescriptions$') {
                    $prefix = "/apis/$($Matches[1])/tagDescriptions/"
                    $vals = @($store.Entities.Keys | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/products/([^/]+)/policies$') {
                    $pk = "/products/$($Matches[1])/policies/policy"
                    $vals = if ($store.Entities.ContainsKey($pk)) { @($store.Entities[$pk]) } else { @() }
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/tags/([^/]+)/apiLinks$') {
                    $tid = $Matches[1]
                    $aids = if ($store.TagApiLinks.ContainsKey($tid)) { @($store.TagApiLinks[$tid]) } else { @() }
                    $vals = @($aids | ForEach-Object { @{ id = "$base/tags/$tid/apiLinks/l-$_"; name = "l-$_"; type = 'Microsoft.ApiManagement/service/tags/apiLinks'; properties = @{ apiId = "$base/apis/$_" } } })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/tags/([^/]+)/productLinks$') {
                    $tid = $Matches[1]
                    $pids = if ($store.TagProductLinks.ContainsKey($tid)) { @($store.TagProductLinks[$tid]) } else { @() }
                    $vals = @($pids | ForEach-Object { @{ id = "$base/tags/$tid/productLinks/l-$_"; name = "l-$_"; type = 'Microsoft.ApiManagement/service/tags/productLinks'; properties = @{ productId = "$base/products/$_" } } })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/tags/([^/]+)/operationLinks$') {
                    $tid = $Matches[1]
                    $opIds = if ($store.TagOperationLinks.ContainsKey($tid)) { @($store.TagOperationLinks[$tid]) } else { @() }
                    $vals = @($opIds | ForEach-Object {
                        $leaf = $_.Split('/')[-1]
                        $opRel = $_ -replace '^.*/service/[^/]+', ''
                        @{ id = "$base/tags/$tid/operationLinks/l-$leaf"; name = "l-$leaf"; type = 'Microsoft.ApiManagement/service/tags/operationLinks'; properties = @{ operationId = "$base$opRel" } }
                    })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -cin '/apis','/products','/tags') {
                    $prefix = "$rel/"
                    $vals = @($store.Entities.Keys | Where-Object { $_ -match "^$([regex]::Escape($prefix))[^/]+$" } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/(?:apis|products|tags)/[^/]+$|^/apis/[^/]+/(?:operations/[^/]+(?:/policies/policy)?|tagDescriptions/[^/]+)$|^/products/[^/]+/policies/policy$') {
                    return ConvertTo-M4JsonResponse -Status 404 -Body @{ error = @{ code = 'ResourceNotFound' } }
                }
                return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @() }
            }

            if ($req.Method.Method -ceq 'PUT' -and $role -ceq 'Target') {
                if ($rel -match '^/apis/([^/]+)/tags/([^/]+)$') {
                    if ($null -ne $ifNoneMatch -or -not [string]::IsNullOrEmpty($bodyText)) { return ConvertTo-M4JsonResponse -Status 400 -Body @{ error = @{ code = 'BadLinkWrite' } } }
                    $aid = $Matches[1]; $tid = $Matches[2]
                    if (-not $store.TagApiLinks.ContainsKey($tid)) { $store.TagApiLinks[$tid] = @() }
                    if ($store.TagApiLinks[$tid] -cnotcontains $aid) { $store.TagApiLinks[$tid] += $aid }
                    return ConvertTo-M4JsonResponse -Status 201 -Body $store.Entities["/tags/$tid"]
                }
                if ($rel -match '^/products/([^/]+)/tags/([^/]+)$') {
                    if ($null -ne $ifNoneMatch -or -not [string]::IsNullOrEmpty($bodyText)) { return ConvertTo-M4JsonResponse -Status 400 -Body @{ error = @{ code = 'BadLinkWrite' } } }
                    $pid2 = $Matches[1]; $tid = $Matches[2]
                    if (-not $store.TagProductLinks.ContainsKey($tid)) { $store.TagProductLinks[$tid] = @() }
                    if ($store.TagProductLinks[$tid] -cnotcontains $pid2) { $store.TagProductLinks[$tid] += $pid2 }
                    return ConvertTo-M4JsonResponse -Status 201 -Body $store.Entities["/tags/$tid"]
                }
                if ($rel -match '^/apis/([^/]+)/operations/([^/]+)/tags/([^/]+)$') {
                    if ($null -ne $ifNoneMatch -or -not [string]::IsNullOrEmpty($bodyText)) { return ConvertTo-M4JsonResponse -Status 400 -Body @{ error = @{ code = 'BadLinkWrite' } } }
                    $aid = $Matches[1]; $oid = $Matches[2]; $tid = $Matches[3]
                    $opId = "$base/apis/$aid/operations/$oid"
                    if (-not $store.TagOperationLinks.ContainsKey($tid)) { $store.TagOperationLinks[$tid] = @() }
                    if ($store.TagOperationLinks[$tid] -cnotcontains $opId) { $store.TagOperationLinks[$tid] += $opId }
                    return ConvertTo-M4JsonResponse -Status 201 -Body $store.Entities["/tags/$tid"]
                }
                if ($ifNoneMatch -cne '*') { return ConvertTo-M4JsonResponse -Status 400 -Body @{ error = @{ code = 'MissingIfNoneMatch' } } }
                if ($store.Entities.ContainsKey($rel)) { return ConvertTo-M4JsonResponse -Status 412 -Body @{ error = @{ code = 'PreconditionFailed' } } }
                $parsed = ConvertFrom-Json -InputObject $bodyText -AsHashtable -Depth 16
                $props = @{}
                foreach ($k in $parsed['properties'].Keys) { $props[$k] = $parsed['properties'][$k] }
                if ($rel -match '^/apis/[^/]+$' -and $props.ContainsKey('apiType')) { $props['type'] = $props['apiType']; $props.Remove('apiType') }
                $store.Entities[$rel] = @{ id = "$base$rel"; name = $rel.Split('/')[-1]; type = 'Microsoft.ApiManagement/service/resource'; properties = $props }
                return ConvertTo-M4JsonResponse -Status 201 -Body $store.Entities[$rel]
            }

            return ConvertTo-M4JsonResponse -Status 405 -Body @{ error = @{ code = 'MethodNotAllowed' } }
        }

        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            @{
                tenant = $tenantId
                subscription = $Subscription.ToString('D')
                accessToken = 'SyntheticM4TokenCanary'
                tokenType = 'Bearer'
                expires_on = [DateTimeOffset]::UtcNow.AddMinutes(30).ToUnixTimeSeconds()
            } | ConvertTo-Json -Compress
        }
        Mock -ModuleName Arm-Client Get-ArmHandler { [SyntheticM4ArmHandler]::new($delegate) }
        Mock -ModuleName Arm-Client Start-Sleep {}

        $invDir = Get-M4PrivateDirectory
        $invRes = $null
        $null = Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $invDir -Data ([ref]$invRes)
        $pairMeta = Get-Content -Raw -LiteralPath (Join-Path $invDir 'source.json') | ConvertFrom-Json
        Write-M4PrivateJson -Path (Join-Path $invDir 'selection.json') -Value @{
            pairSha256 = $pairMeta.pairSha256
            include = @(
                "$sourceId/apis/a1/operations/op1/policies/policy",
                "$sourceId/products/p1/policies/policy",
                "$sourceId/apis/a1/tagDescriptions/t1",
                "$sourceId/tags/t1/apiLinks/l-a1",
                "$sourceId/tags/t1/productLinks/l-p1",
                "$sourceId/tags/t1/operationLinks/l-op1"
            )
            exclude = @()
        }

        $null = Export-ApimExecutionApproval -Directory $invDir
        $execLog = Get-M4PrivateDirectory
        $execRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $execLog
        $execRes.Status | Should -BeExactly 'COMPLETE'
        $execRes.Created | Should -Be 10
        $execRes.Skipped | Should -Be 0

        @($wireLog | Where-Object { $_.Method -cin 'DELETE','PATCH' }).Count | Should -Be 0
        @($wireLog | Where-Object { $null -ne $_.IfMatch }).Count | Should -Be 0
        @($wireLog | Where-Object { $_.Method -ceq 'PUT' }).Count | Should -Be 10

        $valLog = Get-M4PrivateDirectory
        $valRes = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory $valLog
        $valRes.Status | Should -BeExactly 'MATCH'
        $valRes.Checked | Should -Be 10
        $valRes.Matched | Should -Be 10
        $valRes.Missing | Should -Be 0
        $valRes.Drift | Should -Be 0

        # Idempotent rerun
        $rerunLog = Get-M4PrivateDirectory
        $rerunRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $rerunLog
        $rerunRes.Status | Should -BeExactly 'COMPLETE'
        $rerunRes.Created | Should -Be 0
        $rerunRes.Skipped | Should -Be 10
    }
}

Describe 'M4-4 Extended APIM resource write contracts end-to-end' {
    It 'executes, validates, and idempotently reruns ApiVersionSet, ApiSchema, ApiRelease, Backend, Logger, ServiceDiagnostic, ApiDiagnostic, and PolicyFragment' {
        $srcSub = [guid]::NewGuid().ToString('D')
        $tgtSub = [guid]::NewGuid().ToString('D')
        $tenantId = [guid]::NewGuid().ToString('D')
        $sourceId = "/subscriptions/$srcSub/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-m44"
        $targetId = "/subscriptions/$tgtSub/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-m44"

        $wireLog = [Collections.Generic.List[hashtable]]::new()
        $state = @{
            Source = @{
                Sku = 'Developer'
                Entities = @{
                    '/apiVersionSets/vs1' = @{ id = "$sourceId/apiVersionSets/vs1"; name = 'vs1'; type = 'Microsoft.ApiManagement/service/apiVersionSets'; properties = @{ displayName = 'Orders VS'; description = 'Version set'; versioningScheme = 'Segment' } }
                    '/apis/a1' = @{ id = "$sourceId/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Orders API'; path = 'orders'; type = 'http'; protocols = @('https'); apiRevision = '1'; isCurrent = $true } }
                    '/apis/a1/schemas/sc1' = @{ id = "$sourceId/apis/a1/schemas/sc1"; name = 'sc1'; type = 'Microsoft.ApiManagement/service/apis/schemas'; properties = @{ contentType = 'application/vnd.oai.openapi.components+json'; document = @{ components = @{ schemas = @{ Order = @{ type = 'object' } } } } } }
                    '/apis/a1/releases/rel1' = @{ id = "$sourceId/apis/a1/releases/rel1"; name = 'rel1'; type = 'Microsoft.ApiManagement/service/apis/releases'; properties = @{ apiId = "$sourceId/apis/a1"; notes = 'Initial release' } }
                    '/backends/be1' = @{ id = "$sourceId/backends/be1"; name = 'be1'; type = 'Microsoft.ApiManagement/service/backends'; properties = @{ title = 'Orders Backend'; url = 'https://backend.example.invalid'; protocol = 'http'; credentials = @{ header = @{ 'x-api-key' = @('masked') } }; proxy = @{ url = 'https://proxy.example.invalid' } } }
                    '/loggers/log1' = @{ id = "$sourceId/loggers/log1"; name = 'log1'; type = 'Microsoft.ApiManagement/service/loggers'; properties = @{ loggerType = 'azureMonitor'; description = 'Azure Monitor Logger'; isBuffered = $true } }
                    '/diagnostics/azuremonitor' = @{ id = "$sourceId/diagnostics/azuremonitor"; name = 'azuremonitor'; type = 'Microsoft.ApiManagement/service/diagnostics'; properties = @{ alwaysLog = 'allErrors'; loggerId = "$sourceId/loggers/log1"; verbosity = 'information' } }
                    '/apis/a1/diagnostics/azuremonitor' = @{ id = "$sourceId/apis/a1/diagnostics/azuremonitor"; name = 'azuremonitor'; type = 'Microsoft.ApiManagement/service/apis/diagnostics'; properties = @{ alwaysLog = 'allErrors'; loggerId = "$sourceId/loggers/log1"; logClientIp = $false } }
                    '/policyFragments/pf1' = @{ id = "$sourceId/policyFragments/pf1"; name = 'pf1'; type = 'Microsoft.ApiManagement/service/policyFragments'; properties = @{ format = 'rawxml'; value = '<fragment><set-header name="x-m44" exists-action="override"><value>ok</value></set-header></fragment>'; description = 'Shared fragment' } }
                }
            }
            Target = @{
                Sku = 'StandardV2'
                Entities = @{}
            }
        }

        $delegate = [Func[Net.Http.HttpRequestMessage, string, Net.Http.HttpResponseMessage]]{
            param([Net.Http.HttpRequestMessage] $req, [string] $bodyText)
            $ifNoneMatch = if ($req.Headers.Contains('If-None-Match')) { ($req.Headers.GetValues('If-None-Match') -join ',') } else { $null }
            $ifMatch = if ($req.Headers.Contains('If-Match')) { ($req.Headers.GetValues('If-Match') -join ',') } else { $null }
            $absPath = [uri]::UnescapeDataString($req.RequestUri.AbsolutePath)
            $wireLog.Add(@{ Method = $req.Method.Method; Path = $absPath; IfNoneMatch = $ifNoneMatch; IfMatch = $ifMatch; Body = $bodyText })

            $role = if ($absPath.StartsWith($sourceId, [StringComparison]::OrdinalIgnoreCase)) { 'Source' } else { 'Target' }
            $base = if ($role -ceq 'Source') { $sourceId } else { $targetId }
            $rel = $absPath.Substring($base.Length)
            $store = $state[$role]

            if ($req.Method.Method -ceq 'GET') {
                if ($rel -ceq '') {
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $store.Sku } }
                }
                $lookupRel = $rel -replace ';rev=1(?=/|$)',''
                if ($store.Entities.ContainsKey($lookupRel)) {
                    $ent = $store.Entities[$lookupRel]
                    if ($rel -cne $lookupRel) {
                        $rev = @{}
                        foreach ($ek in $ent.Keys) { $rev[$ek] = $ent[$ek] }
                        $rev['id'] = "$base$rel"
                        if ($rel -notmatch '/schemas/|/releases/|/diagnostics/') { $rev['name'] = $rel.Split('/')[-1] }
                        return ConvertTo-M4JsonResponse -Status 200 -Body $rev
                    }
                    return ConvertTo-M4JsonResponse -Status 200 -Body $ent
                }
                if ($rel -match '^/apis/([^/]+)/revisions$') {
                    $aid = $Matches[1]
                    if ($store.Entities.ContainsKey("/apis/$aid")) {
                        return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @(@{ apiId = "$base/apis/$aid;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true }) }
                    }
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @() }
                }
                if ($rel -match '^/apis/([^/]+)(?:;rev=1)?/(schemas|releases|diagnostics)$') {
                    $prefix = "/apis/$($Matches[1])/$($Matches[2])/"
                    $vals = @($store.Entities.Keys | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -cin '/apis','/apiVersionSets','/backends','/loggers','/diagnostics','/policyFragments') {
                    $prefix = "$rel/"
                    $vals = @($store.Entities.Keys | Where-Object { $_ -match "^$([regex]::Escape($prefix))[^/]+$" } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/(?:apis|apiVersionSets|backends|loggers|diagnostics|policyFragments)/[^/]+$|^/apis/[^/]+/(?:schemas|releases|diagnostics)/[^/]+$') {
                    return ConvertTo-M4JsonResponse -Status 404 -Body @{ error = @{ code = 'ResourceNotFound' } }
                }
                return ConvertTo-M4JsonResponse -Status 200 -Body @{ value = @() }
            }

            if ($req.Method.Method -ceq 'PUT' -and $role -ceq 'Target') {
                if ($ifNoneMatch -cne '*') { return ConvertTo-M4JsonResponse -Status 400 -Body @{ error = @{ code = 'MissingIfNoneMatch' } } }
                if ($store.Entities.ContainsKey($rel)) { return ConvertTo-M4JsonResponse -Status 412 -Body @{ error = @{ code = 'PreconditionFailed' } } }
                $parsed = ConvertFrom-Json -InputObject $bodyText -AsHashtable -Depth 16
                $props = @{}
                foreach ($k in $parsed['properties'].Keys) { $props[$k] = $parsed['properties'][$k] }
                if ($rel -match '^/apis/[^/]+$' -and $props.ContainsKey('apiType')) { $props['type'] = $props['apiType']; $props.Remove('apiType') }
                if ($rel -match '^/apis/[^/]+/releases/[^/]+$' -and $props.ContainsKey('apiId') -and ([string]$props['apiId']).StartsWith('/')) {
                    $props['apiId'] = "$base$($props['apiId'])"
                }
                if ($rel -match '(?:^/diagnostics/[^/]+$|^/apis/[^/]+/diagnostics/[^/]+$)' -and $props.ContainsKey('loggerId') -and ([string]$props['loggerId']).StartsWith('/')) {
                    $props['loggerId'] = "$base$($props['loggerId'])"
                }
                $store.Entities[$rel] = @{ id = "$base$rel"; name = $rel.Split('/')[-1]; type = 'Microsoft.ApiManagement/service/resource'; properties = $props }
                return ConvertTo-M4JsonResponse -Status 201 -Body $store.Entities[$rel]
            }

            return ConvertTo-M4JsonResponse -Status 405 -Body @{ error = @{ code = 'MethodNotAllowed' } }
        }

        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            @{
                tenant = $tenantId
                subscription = $Subscription.ToString('D')
                accessToken = 'SyntheticM44TokenCanary'
                tokenType = 'Bearer'
                expires_on = [DateTimeOffset]::UtcNow.AddMinutes(30).ToUnixTimeSeconds()
            } | ConvertTo-Json -Compress
        }
        Mock -ModuleName Arm-Client Get-ArmHandler { [SyntheticM4ArmHandler]::new($delegate) }
        Mock -ModuleName Arm-Client Start-Sleep {}

        $invDir = Get-M4PrivateDirectory
        $invRes = $null
        $null = Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $invDir -Data ([ref]$invRes)
        $pairMeta = Get-Content -Raw -LiteralPath (Join-Path $invDir 'source.json') | ConvertFrom-Json
        Write-M4PrivateJson -Path (Join-Path $invDir 'selection.json') -Value @{
            pairSha256 = $pairMeta.pairSha256
            include = @(
                "$sourceId/apiVersionSets/vs1",
                "$sourceId/apis/a1/schemas/sc1",
                "$sourceId/apis/a1/releases/rel1",
                "$sourceId/backends/be1",
                "$sourceId/loggers/log1",
                "$sourceId/diagnostics/azuremonitor",
                "$sourceId/apis/a1/diagnostics/azuremonitor",
                "$sourceId/policyFragments/pf1"
            )
            exclude = @()
        }

        $null = Export-ApimExecutionApproval -Directory $invDir
        $execLog = Get-M4PrivateDirectory
        $execRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $execLog
        $execRes.Status | Should -BeExactly 'COMPLETE'
        $execRes.Created | Should -Be 9
        $execRes.Skipped | Should -Be 0

        @($wireLog | Where-Object { $_.Method -cin 'DELETE','PATCH' }).Count | Should -Be 0
        @($wireLog | Where-Object { $null -ne $_.IfMatch }).Count | Should -Be 0
        @($wireLog | Where-Object { $_.Method -ceq 'PUT' }).Count | Should -Be 9

        # Verify Backend never sends credentials/proxy and relative reference rewriting occurred
        $bePut = $wireLog | Where-Object { $_.Method -ceq 'PUT' -and $_.Path -like '*/backends/be1' } | Select-Object -First 1
        $beBody = ConvertFrom-Json -InputObject $bePut.Body -AsHashtable
        $beBody.properties.ContainsKey('credentials') | Should -BeFalse
        $beBody.properties.ContainsKey('proxy') | Should -BeFalse

        $relPut = $wireLog | Where-Object { $_.Method -ceq 'PUT' -and $_.Path -like '*/releases/rel1' } | Select-Object -First 1
        (ConvertFrom-Json -InputObject $relPut.Body -AsHashtable).properties.apiId | Should -BeExactly '/apis/a1'

        $svcDiagPut = $wireLog | Where-Object { $_.Method -ceq 'PUT' -and $_.Path -like '*/service/tgt-m44/diagnostics/azuremonitor' } | Select-Object -First 1
        (ConvertFrom-Json -InputObject $svcDiagPut.Body -AsHashtable).properties.loggerId | Should -BeExactly '/loggers/log1'

        $valLog = Get-M4PrivateDirectory
        $valRes = Invoke-ApimMigrationValidation -InventoryDirectory $invDir -LogDirectory $valLog
        $valRes.Status | Should -BeExactly 'MATCH'
        $valRes.Checked | Should -Be 9
        $valRes.Matched | Should -Be 9
        $valRes.Missing | Should -Be 0
        $valRes.Drift | Should -Be 0

        # Idempotent rerun
        $rerunLog = Get-M4PrivateDirectory
        $rerunRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory $rerunLog
        $rerunRes.Status | Should -BeExactly 'COMPLETE'
        $rerunRes.Created | Should -Be 0
        $rerunRes.Skipped | Should -Be 9
    }

    It 'blocks external policy fragment links and non-relative ApiRelease/Diagnostic references at last-mile guard' {
        $srcId = "/subscriptions/$([guid]::NewGuid().ToString('D'))/resourceGroups/rg-s/providers/Microsoft.ApiManagement/service/s1"
        $tgtId = "/subscriptions/$([guid]::NewGuid().ToString('D'))/resourceGroups/rg-t/providers/Microsoft.ApiManagement/service/t1"
        $dispatched = 0
        Mock -ModuleName Arm-Client Get-ArmHandler {
            [SyntheticM4ArmHandler]::new([Func[Net.Http.HttpRequestMessage, string, Net.Http.HttpResponseMessage]]{
                param($r, $b)
                $script:dispatched++
                ConvertTo-M4JsonResponse -Status 201 -Body @{}
            })
        }
        $badPf = Invoke-ApimTargetCreate -SourceResourceId $srcId -TargetResourceId $tgtId -ResourceType 'PolicyFragment' -Identifiers @{ id = 'pf1' } -Properties @{ format = 'rawxml-link'; value = 'https://evil.example.invalid/pf.xml' }
        $badPf.Status | Should -BeExactly 'BLOCKED'
        $badRel = Invoke-ApimTargetCreate -SourceResourceId $srcId -TargetResourceId $tgtId -ResourceType 'ApiRelease' -Identifiers @{ apiId = 'a1'; releaseId = 'r1' } -Properties @{ apiId = "$srcId/apis/a1" }
        $badRel.Status | Should -BeExactly 'BLOCKED'
        $badDiag = Invoke-ApimTargetCreate -SourceResourceId $srcId -TargetResourceId $tgtId -ResourceType 'ServiceDiagnostic' -Identifiers @{ diagnosticId = 'azuremonitor' } -Properties @{ loggerId = "$srcId/loggers/l1" }
        $badDiag.Status | Should -BeExactly 'BLOCKED'
        $dispatched | Should -Be 0
    }
}
