#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Resource-Catalog','Private-Storage','Azure-Authentication','Arm-Client','Inventory-APIm','Inventory-Output','Plan-Migration-APIm','Plan-Approval','Execute-Migration-APIm','Validate-Migration-APIm','Logging') {
        Import-Module "$PSScriptRoot/../src/modules/$module.psm1" -Force -ErrorAction Stop
    }

    if (-not ('SyntheticE2EArmHandler' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public sealed class SyntheticE2EArmHandler : HttpMessageHandler {
    private readonly Func<HttpRequestMessage, string, HttpResponseMessage> _dispatch;
    public SyntheticE2EArmHandler(Func<HttpRequestMessage, string, HttpResponseMessage> dispatch) {
        _dispatch = dispatch;
    }
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) {
        string body = request.Content != null ? request.Content.ReadAsStringAsync().GetAwaiter().GetResult() : null;
        return Task.FromResult(_dispatch(request, body));
    }
}
'@
    }

    function Get-E2EPrivateDirectory {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir.FullName, [IO.UnixFileMode]448) }
        return $dir.FullName
    }

    function Write-PrivateJson {
        param([string] $Path, [object] $Value)
        $json = ConvertTo-Json -InputObject $Value -Depth 12 -Compress
        $opts = [IO.FileStreamOptions]@{ Mode = [IO.FileMode]::CreateNew; Access = [IO.FileAccess]::Write; Share = [IO.FileShare]::None }
        if (-not $IsWindows) { $opts.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
        $writer = [IO.StreamWriter]::new($Path, [Text.UTF8Encoding]::new($false, $true), $opts)
        try { $writer.Write($json) } finally { $writer.Dispose() }
    }

    function ConvertTo-JsonHttpResponse {
        param([int] $Status, [object] $Body, [hashtable] $Headers = @{})
        $resp = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$Status)
        if ($null -ne $Body) {
            $json = if ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Depth 12 -Compress }
            $resp.Content = [Net.Http.StringContent]::new($json, [Text.UTF8Encoding]::new($false), 'application/json')
        } else {
            $resp.Content = [Net.Http.StringContent]::new('', [Text.UTF8Encoding]::new($false), 'application/json')
        }
        foreach ($k in $Headers.Keys) {
            [void]$resp.Headers.TryAddWithoutValidation($k, [string]$Headers[$k])
        }
        return $resp
    }
}

Describe 'Offline M1-M2-M3 end-to-end pipeline with transport-only fakes' {
    It 'executes inventory, plan approval, preflight, ordered P0 execution, validation and idempotent rerun' {
        $srcSub = [guid]::NewGuid().ToString('D')
        $tgtSub = [guid]::NewGuid().ToString('D')
        $tenantId = [guid]::NewGuid().ToString('D')
        $sourceId = "/subscriptions/$srcSub/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-e2e"
        $targetId = "/subscriptions/$tgtSub/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-e2e"

        $nvCanary = 'SyntheticNvSecretCanary'
        $subPriCanary = 'SyntheticSubPrimaryCanary'
        $subSecCanary = 'SyntheticSubSecondaryCanary'

        $wireLog = [Collections.Generic.List[hashtable]]::new()
        $state = @{
            Source = @{
                Sku = 'Developer'
                Entities = @{
                    '/namedValues/nv1' = @{ id = "$sourceId/namedValues/nv1"; name = 'nv1'; type = 'Microsoft.ApiManagement/service/namedValues'; properties = @{ displayName = 'NV One'; secret = $true } }
                    '/users/u1' = @{ id = "$sourceId/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'u1@example.invalid'; firstName = 'Ada'; lastName = 'Demo'; state = 'active' } }
                    '/groups/administrators' = @{ id = "$sourceId/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } }
                    '/groups/g1' = @{ id = "$sourceId/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Partners'; type = 'custom' } }
                    '/apis/a1' = @{ id = "$sourceId/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Echo Api'; path = 'echo'; type = 'http'; protocols = @('https'); apiRevision = '1'; isCurrent = $true; subscriptionRequired = $true } }
                    '/apis/a1/policies/policy' = @{ id = "$sourceId/apis/a1/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/apis/policies'; properties = @{ format = 'rawxml'; value = '<policies><inbound><base/></inbound></policies>' } }
                    '/apis/a1/operations/op1' = @{ id = "$sourceId/apis/a1/operations/op1"; name = 'op1'; type = 'Microsoft.ApiManagement/service/apis/operations'; properties = @{ displayName = 'Get Ping'; method = 'GET'; urlTemplate = '/ping' } }
                    '/products/p1' = @{ id = "$sourceId/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'Starter Product'; subscriptionRequired = $true; approvalRequired = $false; state = 'published' } }
                    '/subscriptions/sub-1' = @{ id = "$sourceId/subscriptions/sub-1"; name = 'sub-1'; type = 'Microsoft.ApiManagement/service/subscriptions'; properties = @{ displayName = 'Starter Sub'; scope = "$sourceId/products/p1"; ownerId = "$sourceId/users/u1"; state = 'active' } }
                }
                Secrets = @{
                    '/namedValues/nv1/listValue' = @{ value = $nvCanary }
                    '/subscriptions/sub-1/listSecrets' = @{ primaryKey = $subPriCanary; secondaryKey = $subSecCanary }
                }
                GroupMembers = @{ 'g1' = @('u1') }
                ProductGroups = @{ 'p1' = @('administrators') }
                ProductApis = @{ 'p1' = @('a1') }
            }
            Target = @{
                Sku = 'StandardV2'
                Entities = @{
                    '/groups/administrators' = @{ id = "$targetId/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } }
                }
                Secrets = @{}
                GroupMembers = @{}
                ProductGroups = @{}
                ProductApis = @{}
                LroDone = $false
            }
        }

        $delegate = [Func[Net.Http.HttpRequestMessage, string, Net.Http.HttpResponseMessage]]{
            param([Net.Http.HttpRequestMessage] $req, [string] $bodyText)
            $ifNoneMatch = if ($req.Headers.Contains('If-None-Match')) { ($req.Headers.GetValues('If-None-Match') -join ',') } else { $null }
            $ifMatch = if ($req.Headers.Contains('If-Match')) { ($req.Headers.GetValues('If-Match') -join ',') } else { $null }
            $absPath = [uri]::UnescapeDataString($req.RequestUri.AbsolutePath)
            $wireLog.Add(@{ Method = $req.Method.Method; Path = $absPath; IfNoneMatch = $ifNoneMatch; IfMatch = $ifMatch; Body = $bodyText })

            if ($absPath.StartsWith($sourceId, [StringComparison]::OrdinalIgnoreCase)) {
                $role = 'Source'
                $base = $sourceId
                $rel = $absPath.Substring($sourceId.Length)
            } elseif ($absPath.StartsWith($targetId, [StringComparison]::OrdinalIgnoreCase)) {
                $role = 'Target'
                $base = $targetId
                $rel = $absPath.Substring($targetId.Length)
            } else {
                return ConvertTo-JsonHttpResponse -Status 404 -Body @{ error = @{ code = 'NotFound' } }
            }
            $store = $state[$role]

            if ($req.Method.Method -ceq 'POST') {
                if ($store.Secrets.ContainsKey($rel)) {
                    return ConvertTo-JsonHttpResponse -Status 200 -Body $store.Secrets[$rel]
                }
                return ConvertTo-JsonHttpResponse -Status 404 -Body @{ error = @{ code = 'NotFound' } }
            }

            if ($req.Method.Method -ceq 'GET') {
                if ($rel -ceq '') {
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $store.Sku } }
                }
                if ($rel -ceq '/operations/op-api-1') {
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ status = 'Succeeded' }
                }
                $lookupRel = $rel -replace ';rev=1$',''
                if ($store.Entities.ContainsKey($lookupRel)) {
                    $entity = $store.Entities[$lookupRel]
                    if ($rel -cne $lookupRel) {
                        $revCopy = @{}
                        foreach ($ek in $entity.Keys) { $revCopy[$ek] = $entity[$ek] }
                        $revCopy['id'] = "$base$rel"
                        $revCopy['name'] = $rel.Split('/')[-1]
                        return ConvertTo-JsonHttpResponse -Status 200 -Body $revCopy
                    }
                    return ConvertTo-JsonHttpResponse -Status 200 -Body $entity
                }
                if ($rel -match '^/apis/([^/]+)/revisions$') {
                    $aid = $Matches[1]
                    if ($store.Entities.ContainsKey("/apis/$aid")) {
                        return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @(@{ apiId = "$base/apis/$aid;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true }) }
                    }
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @() }
                }
                if ($rel -match '^/apis/([^/]+)/operations$') {
                    $prefix = "/apis/$($Matches[1])/operations/"
                    $vals = @($store.Entities.Keys | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/apis/([^/]+)/policies$') {
                    $polKey = "/apis/$($Matches[1])/policies/policy"
                    $vals = if ($store.Entities.ContainsKey($polKey)) { @($store.Entities[$polKey]) } else { @() }
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/groups/([^/]+)/users$') {
                    $gid = $Matches[1]
                    $members = if ($store.GroupMembers.ContainsKey($gid)) { @($store.GroupMembers[$gid]) } else { @() }
                    $vals = @($members | Where-Object { $store.Entities.ContainsKey("/users/$_") } | ForEach-Object { $store.Entities["/users/$_"] })
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/products/([^/]+)/(groups|groupLinks|apis|apiLinks)$') {
                    $prodId = $Matches[1]
                    $kind = $Matches[2]
                    if ($kind -in 'groups','groupLinks') {
                        $gids = if ($store.ProductGroups.ContainsKey($prodId)) { @($store.ProductGroups[$prodId]) } else { @() }
                        $vals = if ($kind -ceq 'groups') {
                            @($gids | Where-Object { $store.Entities.ContainsKey("/groups/$_") } | ForEach-Object { $store.Entities["/groups/$_"] })
                        } else {
                            @($gids | ForEach-Object { @{ id = "$base/products/$prodId/groupLinks/gen-$_"; name = "gen-$_"; type = 'Microsoft.ApiManagement/service/products/groupLinks'; properties = @{ groupId = "$base/groups/$_" } } })
                        }
                        return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                    }
                    $aids = if ($store.ProductApis.ContainsKey($prodId)) { @($store.ProductApis[$prodId]) } else { @() }
                    $vals = if ($kind -ceq 'apis') {
                        @($aids | Where-Object { $store.Entities.ContainsKey("/apis/$_") } | ForEach-Object { $store.Entities["/apis/$_"] })
                    } else {
                        @($aids | ForEach-Object { @{ id = "$base/products/$prodId/apiLinks/gen-$_"; name = "gen-$_"; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/$_" } } })
                    }
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -in '/namedValues','/users','/groups','/apis','/products','/subscriptions') {
                    $segPrefix = "$rel/"
                    $vals = @($store.Entities.Keys | Where-Object { $_.StartsWith($segPrefix, [StringComparison]::Ordinal) -and $_.IndexOf('/', $segPrefix.Length) -lt 0 } | ForEach-Object { $store.Entities[$_] })
                    return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @($vals) }
                }
                if ($rel -match '^/(?:namedValues|users|groups|apis|products|subscriptions)/[^/]+$|^/apis/[^/]+/(?:operations/[^/]+|policies/policy)$') {
                    return ConvertTo-JsonHttpResponse -Status 404 -Body @{ error = @{ code = 'ResourceNotFound' } }
                }
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @() }
            }

            if ($req.Method.Method -ceq 'PUT' -and $role -ceq 'Target') {
                if ($rel -match '^/groups/([^/]+)/users/([^/]+)$') {
                    if ($null -ne $ifNoneMatch) { return ConvertTo-JsonHttpResponse -Status 400 -Body @{ error = @{ code = 'UnexpectedIfNoneMatchOnLink' } } }
                    $gid = $Matches[1]; $uid = $Matches[2]
                    if (-not $store.GroupMembers.ContainsKey($gid)) { $store.GroupMembers[$gid] = @() }
                    if ($store.GroupMembers[$gid] -cnotcontains $uid) { $store.GroupMembers[$gid] += $uid }
                    return ConvertTo-JsonHttpResponse -Status 201 -Body $store.Entities["/users/$uid"]
                }
                if ($rel -match '^/products/([^/]+)/groups/([^/]+)$') {
                    if ($null -ne $ifNoneMatch) { return ConvertTo-JsonHttpResponse -Status 400 -Body @{ error = @{ code = 'UnexpectedIfNoneMatchOnLink' } } }
                    $prodId = $Matches[1]; $gid = $Matches[2]
                    if (-not $store.ProductGroups.ContainsKey($prodId)) { $store.ProductGroups[$prodId] = @() }
                    if ($store.ProductGroups[$prodId] -cnotcontains $gid) { $store.ProductGroups[$prodId] += $gid }
                    return ConvertTo-JsonHttpResponse -Status 201 -Body $store.Entities["/groups/$gid"]
                }
                if ($rel -match '^/products/([^/]+)/apis/([^/]+)$') {
                    if ($null -ne $ifNoneMatch) { return ConvertTo-JsonHttpResponse -Status 400 -Body @{ error = @{ code = 'UnexpectedIfNoneMatchOnLink' } } }
                    $prodId = $Matches[1]; $aid = $Matches[2]
                    if (-not $store.ProductApis.ContainsKey($prodId)) { $store.ProductApis[$prodId] = @() }
                    if ($store.ProductApis[$prodId] -cnotcontains $aid) { $store.ProductApis[$prodId] += $aid }
                    return ConvertTo-JsonHttpResponse -Status 201 -Body $store.Entities["/apis/$aid"]
                }
                if ($ifNoneMatch -cne '*') { return ConvertTo-JsonHttpResponse -Status 400 -Body @{ error = @{ code = 'MissingIfNoneMatch' } } }
                if ($store.Entities.ContainsKey($rel)) { return ConvertTo-JsonHttpResponse -Status 412 -Body @{ error = @{ code = 'PreconditionFailed' } } }
                $parsed = ConvertFrom-Json -InputObject $bodyText -AsHashtable -Depth 16
                $props = @{}
                foreach ($k in $parsed['properties'].Keys) { $props[$k] = $parsed['properties'][$k] }
                if ($rel -ceq '/namedValues/nv1') {
                    $store.Secrets['/namedValues/nv1/listValue'] = @{ value = [string]$props['value'] }
                    $props.Remove('value')
                } elseif ($rel -ceq '/subscriptions/sub-1') {
                    $store.Secrets['/subscriptions/sub-1/listSecrets'] = @{ primaryKey = [string]$props['primaryKey']; secondaryKey = [string]$props['secondaryKey'] }
                    $props.Remove('primaryKey')
                    $props.Remove('secondaryKey')
                    $props['scope'] = "$targetId$($props['scope'])"
                    $props['ownerId'] = "$targetId$($props['ownerId'])"
                }
                if ($rel -ceq '/apis/a1' -and -not $props.ContainsKey('type')) {
                    $props['type'] = [string]$props['apiType']
                    $props.Remove('apiType')
                }
                $armType = switch -Regex ($rel) {
                    '^/namedValues/'             { 'Microsoft.ApiManagement/service/namedValues'; break }
                    '^/users/'                   { 'Microsoft.ApiManagement/service/users'; break }
                    '^/groups/'                  { 'Microsoft.ApiManagement/service/groups'; break }
                    '^/apis/[^/]+/policies/'     { 'Microsoft.ApiManagement/service/apis/policies'; break }
                    '^/apis/[^/]+/operations/'   { 'Microsoft.ApiManagement/service/apis/operations'; break }
                    '^/apis/'                    { 'Microsoft.ApiManagement/service/apis'; break }
                    '^/products/'                { 'Microsoft.ApiManagement/service/products'; break }
                    '^/subscriptions/'           { 'Microsoft.ApiManagement/service/subscriptions'; break }
                }
                $store.Entities[$rel] = @{ id = "$targetId$rel"; name = $rel.Split('/')[-1]; type = $armType; properties = $props }
                if ($rel -ceq '/products/p1') {
                    # Documented APIM side effect: product creation can auto-link administrators.
                    $store.ProductGroups['p1'] = @('administrators')
                }
                if ($rel -ceq '/apis/a1') {
                    return ConvertTo-JsonHttpResponse -Status 202 -Body '' -Headers @{
                        'Azure-AsyncOperation' = "https://management.azure.com$targetId/operations/op-api-1?api-version=2024-05-01"
                        'Retry-After' = '1'
                    }
                }
                return ConvertTo-JsonHttpResponse -Status 201 -Body $store.Entities[$rel]
            }

            return ConvertTo-JsonHttpResponse -Status 405 -Body @{ error = @{ code = 'MethodNotAllowed' } }
        }

        $script:azCalls = 0
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            $script:azCalls++
            @{
                tenant = $tenantId
                subscription = $Subscription.ToString('D')
                accessToken = 'SyntheticE2ETokenCanary'
                tokenType = 'Bearer'
                expires_on = [DateTimeOffset]::UtcNow.AddMinutes(30).ToUnixTimeSeconds()
            } | ConvertTo-Json -Compress
        }
        Mock -ModuleName Arm-Client Get-ArmHandler { [SyntheticE2EArmHandler]::new($delegate) }
        Mock -ModuleName Arm-Client Start-Sleep {}

        $invDir1 = Get-E2EPrivateDirectory
        $invRes = $null
        (Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $invDir1 -Data ([ref]$invRes)) | Should -BeIn 'COMPLETE','PARTIAL'
        $invRes.Source.Collections['ApiPolicy'].State | Should -BeExactly 'COMPLETE'
        $invRes.Source.Collections['ProductApiLink'].State | Should -BeExactly 'COMPLETE'

        $pairMeta = Get-Content -Raw -LiteralPath (Join-Path $invDir1 'source.json') | ConvertFrom-Json
        $selectedIds = @(
            "$sourceId/namedValues/nv1",
            "$sourceId/users/u1",
            "$sourceId/groups/g1",
            "$sourceId/apis/a1",
            "$sourceId/apis/a1/policies/policy",
            "$sourceId/apis/a1/operations/op1",
            "$sourceId/products/p1",
            "$sourceId/products/p1/apiLinks/gen-a1",
            "$sourceId/products/p1/groupLinks/gen-administrators",
            "$sourceId/subscriptions/sub-1"
        )
        Write-PrivateJson -Path (Join-Path $invDir1 'selection.json') -Value @{
            pairSha256 = $pairMeta.pairSha256
            include = $selectedIds
            exclude = @()
        }
        $planSummary = Export-ApimReviewPlan -Directory $invDir1
        $planSummary.PlanCreated | Should -BeTrue
        $planHash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $invDir1 'plan.json'))))
        Write-PrivateJson -Path (Join-Path $invDir1 'execution-approval.json') -Value @{
            schemaVersion = 1
            decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'
            planSha256 = $planHash
        }

        $wireLog.Clear()
        $script:azCalls = 0
        $logExec = Get-E2EPrivateDirectory
        $execRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir1 -LogDirectory $logExec
        $execRes.Status | Should -BeExactly 'COMPLETE'
        $execRes.Code | Should -BeNullOrEmpty
        $execRes.Skipped | Should -Be 1
        $execRes.Created | Should -Be 11
        $execRes.Remaining | Should -Be 0

        # Run-scoped token cache (M11): max 2 az CLI calls across preflight + writes + secret reads
        $script:azCalls | Should -Be 2

        # Zero DELETE/PATCH/If-Match anywhere on the wire; strict Order 6 ApiPolicy before Order 7 Operation
        @($wireLog | Where-Object { $_.Method -notin 'GET','POST','PUT' }).Count | Should -Be 0
        @($wireLog | Where-Object { -not [string]::IsNullOrEmpty($_.IfMatch) }).Count | Should -Be 0
        $puts = @($wireLog | Where-Object { $_.Method -ceq 'PUT' })
        $puts.Count | Should -Be 11
        ($puts | ForEach-Object { $_.Path }) | Should -Not -Contain "$targetId/groups/administrators"
        ($puts | ForEach-Object { $_.Path }) | Should -Contain "$targetId/groups/g1/users/u1"
        $putPaths = @($puts | ForEach-Object { $_.Path })
        [array]::IndexOf($putPaths, "$targetId/apis/a1/policies/policy") | Should -BeLessThan ([array]::IndexOf($putPaths, "$targetId/apis/a1/operations/op1"))

        $script:azCalls = 0
        $logVal = Get-E2EPrivateDirectory
        $valRes = Invoke-ApimMigrationValidation -InventoryDirectory $invDir1 -LogDirectory $logVal
        $script:azCalls | Should -Be 2
        $valRes.Status | Should -BeExactly 'MATCH'
        $valRes.KeysMatched | Should -Be 1
        $valRes.KeysMismatched | Should -Be 0
        $valRes.Missing | Should -Be 0
        $valRes.Drift | Should -Be 0

        foreach ($f in 'migration-private.log','migration-ai.jsonl') {
            (Get-Content -Raw -LiteralPath (Join-Path $logExec $f)) | Should -Not -Match 'SyntheticNvSecretCanary|SyntheticSubPrimaryCanary|SyntheticSubSecondaryCanary|SyntheticE2ETokenCanary'
            (Get-Content -Raw -LiteralPath (Join-Path $logVal $f)) | Should -Not -Match 'SyntheticNvSecretCanary|SyntheticSubPrimaryCanary|SyntheticSubSecondaryCanary|SyntheticE2ETokenCanary'
        }

        # Idempotent rerun after full migration: Created = 0 and 0 new PUTs
        $invDir2 = Get-E2EPrivateDirectory
        $invRes2 = $null
        (Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $invDir2 -Data ([ref]$invRes2)) | Should -BeIn 'COMPLETE','PARTIAL'
        $pairMeta2 = Get-Content -Raw -LiteralPath (Join-Path $invDir2 'source.json') | ConvertFrom-Json
        Write-PrivateJson -Path (Join-Path $invDir2 'selection.json') -Value @{
            pairSha256 = $pairMeta2.pairSha256
            include = $selectedIds
            exclude = @()
        }
        $planSummary2 = Export-ApimReviewPlan -Directory $invDir2
        $planSummary2.PlanCreated | Should -BeTrue
        $planHash2 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $invDir2 'plan.json'))))
        Write-PrivateJson -Path (Join-Path $invDir2 'execution-approval.json') -Value @{
            schemaVersion = 1
            decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'
            planSha256 = $planHash2
        }
        $wireLog.Clear()
        $logRerun = Get-E2EPrivateDirectory
        $rerunRes = Invoke-ApimMigrationExecution -InventoryDirectory $invDir2 -LogDirectory $logRerun
        $rerunRes.Status | Should -BeExactly 'COMPLETE'
        $rerunRes.Created | Should -Be 0
        $rerunRes.Skipped | Should -Be 12
        @($wireLog | Where-Object { $_.Method -ceq 'PUT' }).Count | Should -Be 0

        # Negative projection check when Subscription scopes diverge across services
        $diffScopeMatch = InModuleScope Selection-Compatibility -Parameters @{ Src = $sourceId; Tgt = $targetId } {
            param($Src, $Tgt)
            $left = @{ Type = 'Subscription'; ParentId = $null; FieldAvailability = @{ 'properties.scope' = 'PRESENT' }; References = @{}; Metadata = @{ 'properties.scope' = "$Src/products/p1" } }
            $right = @{ Type = 'Subscription'; ParentId = $null; FieldAvailability = @{ 'properties.scope' = 'PRESENT' }; References = @{}; Metadata = @{ 'properties.scope' = "$Tgt/products/p2" } }
            Test-ProjectionMatch -Left $left -Right $right -Pair @{ Source = @{ serviceIdentity = $Src }; Target = @{ serviceIdentity = $Tgt } } -Availability @{ Present = 'PRESENT' }
        }
        $diffScopeMatch | Should -BeFalse
    }

    It 'blocks execution approval when an Api has an unselected non-current ApiRevision in OutsideClosure' {
        $srcSub = [guid]::NewGuid().ToString('D')
        $tgtSub = [guid]::NewGuid().ToString('D')
        $tenantId = [guid]::NewGuid().ToString('D')
        $sourceId = "/subscriptions/$srcSub/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-rev"
        $targetId = "/subscriptions/$tgtSub/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-rev"

        $revDelegate = [Func[Net.Http.HttpRequestMessage, string, Net.Http.HttpResponseMessage]]{
            param([Net.Http.HttpRequestMessage] $req, [string] $bodyText)
            [void]$bodyText
            $absPath = [uri]::UnescapeDataString($req.RequestUri.AbsolutePath)
            $role = if ($absPath.StartsWith($sourceId, [StringComparison]::OrdinalIgnoreCase)) { 'Source' } else { 'Target' }
            $base = if ($role -ceq 'Source') { $sourceId } else { $targetId }
            $rel = $absPath.Substring($base.Length)
            if ($rel -ceq '') {
                $sku = if ($role -ceq 'Source') { 'Developer' } else { 'StandardV2' }
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } }
            }
            if ($role -ceq 'Target') {
                if ($rel -ceq '/apis') { return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @() } }
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @() }
            }
            if ($rel -ceq '/apis') {
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @(@{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'echo'; type = 'http'; apiRevision = '1'; isCurrent = $true } }) }
            }
            if ($rel -ceq '/apis/a1') {
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'echo'; type = 'http'; apiRevision = '1'; isCurrent = $true } }
            }
            if ($rel -ceq '/apis/a1;rev=1') {
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ id = "$base/apis/a1;rev=1"; name = 'a1;rev=1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'echo'; type = 'http'; apiRevision = '1'; isCurrent = $true } }
            }
            if ($rel -ceq '/apis/a1;rev=2') {
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ id = "$base/apis/a1;rev=2"; name = 'a1;rev=2'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'echo'; type = 'http'; apiRevision = '2'; isCurrent = $false } }
            }
            if ($rel -ceq '/apis/a1/revisions') {
                return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @(
                    @{ apiId = "$base/apis/a1;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true },
                    @{ apiId = "$base/apis/a1;rev=2"; apiRevision = '2'; isCurrent = $false; isOnline = $false }
                ) }
            }
            return ConvertTo-JsonHttpResponse -Status 200 -Body @{ value = @() }
        }
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            @{ tenant = $tenantId; subscription = $Subscription.ToString('D'); accessToken = 'SyntheticToken'; tokenType = 'Bearer'; expires_on = [DateTimeOffset]::UtcNow.AddMinutes(30).ToUnixTimeSeconds() } | ConvertTo-Json -Compress
        }
        Mock -ModuleName Arm-Client Get-ArmHandler { [SyntheticE2EArmHandler]::new($revDelegate) }
        $dirRev = Get-E2EPrivateDirectory
        $invRev = $null
        $null = Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $dirRev -Data ([ref]$invRev)
        $metaRev = Get-Content -Raw -LiteralPath (Join-Path $dirRev 'source.json') | ConvertFrom-Json
        Write-PrivateJson -Path (Join-Path $dirRev 'selection.json') -Value @{ pairSha256 = $metaRev.pairSha256; include = @("$sourceId/apis/a1"); exclude = @() }
        $null = Export-ApimReviewPlan -Directory $dirRev
        $hashRev = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $dirRev 'plan.json'))))
        Write-PrivateJson -Path (Join-Path $dirRev 'execution-approval.json') -Value @{ schemaVersion = 1; decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; planSha256 = $hashRev }
        { Test-ApimExecutionApproval -Directory $dirRev } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
    }
}
