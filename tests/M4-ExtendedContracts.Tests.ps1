#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Resource-Catalog','Private-Storage','Azure-Authentication','Arm-Client','Inventory-APIm','Inventory-Output','Plan-Migration-APIm','Plan-Approval','Execute-Migration-APIm','Validate-Migration-APIm','Logging','Select-TuiModel') {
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
                if ($rel -match '^/apis/([^/]+)/tags$') {
                    $aid = $Matches[1]
                    $vals = @(foreach ($tid in $store.TagApiLinks.Keys) {
                        if ($store.TagApiLinks[$tid] -contains $aid) { @{ id="$base/tags/$tid";name=$tid;type='Microsoft.ApiManagement/service/tags';properties=$store.Entities["/tags/$tid"].properties } }
                    })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{value=$vals}
                }
                if ($rel -match '^/apis/([^/]+)/operations/([^/]+)/tags$') {
                    $opId = "$base/apis/$($Matches[1])/operations/$($Matches[2])"
                    $vals = @(foreach ($tid in $store.TagOperationLinks.Keys) {
                        if ($store.TagOperationLinks[$tid] -contains $opId) { @{ id="$base/tags/$tid";name=$tid;type='Microsoft.ApiManagement/service/tags';properties=$store.Entities["/tags/$tid"].properties } }
                    })
                    return ConvertTo-M4JsonResponse -Status 200 -Body @{value=$vals}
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
                "$sourceId/apis/a1",
                "$sourceId/products/p1/policies/policy",
                "$sourceId/tags/t1/productLinks/l-p1",
                "$sourceId/products/p1"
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

Describe 'M4-4 candidate contracts fail closed end-to-end' {
    It 'inventories candidates but denies selection eligibility, execution approval and mutation' {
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

            # A provider may change the parent API even when the release ID is new.
            if ($req.Method.Method -ceq 'PUT' -and $role -ceq 'Target') {
                $store.Entities['/apis/a1'] = @{ properties = @{ apiRevision = '2' } }
                return ConvertTo-M4JsonResponse -Status 201 -Body @{}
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
        $catalog = Get-ApimResourceCatalog
        $candidateTypes = @($catalog.CandidateWriteContracts.ResourceType)
        $tui = New-ApimTuiSelectionState -Directory $invDir
        $candidateItems = @($tui.Items | Where-Object { $_.Type -in $candidateTypes })
        @($candidateItems.Type | Sort-Object -Unique).Count | Should -Be 5
        $hiddenCandidates = @('ApiSchema','ApiDiagnostic')
        foreach ($type in $hiddenCandidates) {
            $pairMeta.resources.$type.Count | Should -BeGreaterThan 0
            $tui.Items.Type | Should -Not -Contain $type
        }
        $pairMeta.resources.ApiRelease.Count | Should -BeGreaterThan 0
        $tui.Items.Type | Should -Not -Contain 'ApiRelease'
        @($candidateItems | Where-Object Eligible).Count | Should -Be 0
        $null = Export-ApimDefaultSelection -Directory $invDir
        $selectionPath = Join-Path $invDir 'selection.json'
        $defaultSelection = Get-Content -Raw -LiteralPath $selectionPath | ConvertFrom-Json
        foreach ($candidateItem in $candidateItems) {
            $defaultSelection.include | Should -Not -Contain $candidateItem.ArmId
        }
        $manualSelection = @{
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

        foreach ($id in $manualSelection.include) { $defaultSelection.include | Should -Not -Contain $id }
        $rootReview = $null
        $rootSummary = Get-ApimSelectionReview -Directory $invDir -Data ([ref]$rootReview) -SelectionOverride @{include=@("$sourceId/apis/a1");exclude=@()}
        $rootSummary.Issues | Should -BeGreaterThan 0
        $rootSummary.ReleaseHistory | Should -Be 1
        foreach ($type in $hiddenCandidates) { $rootReview.Items.Type | Should -Contain $type }
        $rootReview.Items.Type | Should -Not -Contain 'ApiRelease'
        $rootReview.Issues.Reason | Should -Contain 'NO_WRITE_CONTRACT'
        Write-ApimPrivateFile -Path $selectionPath -Content (ConvertTo-Json -InputObject $manualSelection -Depth 6)

        $null = Export-ApimExecutionApproval -Directory $invDir
        $context = $null
        { Test-ApimExecutionApproval -Directory $invDir -Context ([ref]$context) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        $context | Should -BeNullOrEmpty
        { Invoke-ApimMigrationExecution -InventoryDirectory $invDir -LogDirectory (Get-M4PrivateDirectory) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        @($wireLog | Where-Object { $_.Method -cne 'GET' }).Count | Should -Be 0
        $state.Target.Entities.Count | Should -Be 0
    }

    It 'blocks every candidate even with a valid-looking approved plan and payload before token or transport acquisition' {
        $srcId = "/subscriptions/$([guid]::NewGuid().ToString('D'))/resourceGroups/rg-s/providers/Microsoft.ApiManagement/service/s1"
        $tgtId = "/subscriptions/$([guid]::NewGuid().ToString('D'))/resourceGroups/rg-t/providers/Microsoft.ApiManagement/service/t1"
        Mock -ModuleName Arm-Client Get-ApimReadToken { throw 'Unexpected token acquisition' }
        Mock -ModuleName Arm-Client Get-ArmHandler { throw 'Unexpected transport acquisition' }
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { throw 'Unexpected dispatch' }
        $cases = @(
            @{ Type = 'ApiVersionSet'; Ids = @{versionSetId = 'vs1'}; Path = '/apiVersionSets/vs1'; Properties = @{displayName = 'Version set'; versioningScheme = 'Segment'} }
            @{ Type = 'ApiSchema'; Ids = @{apiId = 'a1'; schemaId = 'sc1'}; Path = '/apis/a1/schemas/sc1'; Properties = @{contentType = 'application/vnd.oai.openapi.components+json'; document = @{}} }
            @{ Type = 'ApiRelease'; Ids = @{apiId = 'a1'; releaseId = 'r1'}; Path = '/apis/a1/releases/r1'; Properties = @{apiId = '/apis/a1;rev=2'; notes = 'Release'} }
            @{ Type = 'Backend'; Ids = @{backendId = 'be1'}; Path = '/backends/be1'; Properties = @{url = 'https://backend.example.invalid'; protocol = 'http'} }
            @{ Type = 'Logger'; Ids = @{loggerId = 'l1'}; Path = '/loggers/l1'; Properties = @{loggerType = 'azureMonitor'} }
            @{ Type = 'ServiceDiagnostic'; Ids = @{diagnosticId = 'azuremonitor'}; Path = '/diagnostics/azuremonitor'; Properties = @{loggerId = '/loggers/l1'} }
            @{ Type = 'ApiDiagnostic'; Ids = @{apiId = 'a1'; diagnosticId = 'azuremonitor'}; Path = '/apis/a1/diagnostics/azuremonitor'; Properties = @{loggerId = '/loggers/l1'} }
            @{ Type = 'PolicyFragment'; Ids = @{id = 'pf1'}; Path = '/policyFragments/pf1'; Properties = @{format = 'rawxml'; value = '<fragment />'} }
        )
        foreach ($case in $cases) {
            $planItem = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = $case.Type; TargetArmId = ($tgtId + $case.Path) }
            $result = Invoke-ApimTargetCreate -SourceResourceId $srcId -TargetResourceId $tgtId -ResourceType $case.Type -Identifiers $case.Ids -PlanItem $planItem -Properties $case.Properties
            $result.Status | Should -BeExactly 'BLOCKED'
            $result.Code | Should -BeExactly 'P0_GUARD_BLOCKED'
            $result.HttpStatus | Should -BeNullOrEmpty
        }
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
        Should -Invoke Get-ArmHandler -ModuleName Arm-Client -Times 0 -Exactly
        Should -Invoke Invoke-ArmGuardedHttp -ModuleName Arm-Client -Times 0 -Exactly
    }
}
