#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
using namespace System.Management.Automation.Language

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Arm-Client.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Logging.psm1" -Force

    if (-not ('P0RecorderState' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public sealed class P0RecordedRequest {
    public string Method;
    public string Uri;
    public string Path;
    public string Body;
    public Dictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
}

public sealed class P0RecorderState {
    public readonly List<P0RecordedRequest> Requests = new List<P0RecordedRequest>();
    public readonly Dictionary<string, string> TargetState = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    public readonly Dictionary<string, string> SourceSecrets = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    public readonly HashSet<string> ServiceGeneratedKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    public readonly List<string> Violations = new List<string>();
    public string TargetPrefix = "";
    public string SourcePrefix = "";
    public string FaultPathContains = null;
    public int FaultStatus = 0;
}

public sealed class P0StateRecordingHandler : HttpMessageHandler {
    private readonly P0RecorderState _state;

    public P0StateRecordingHandler(P0RecorderState state) {
        _state = state;
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) {
        var rec = new P0RecordedRequest {
            Method = request.Method.Method,
            Uri = request.RequestUri.AbsoluteUri,
            Path = request.RequestUri.AbsolutePath,
            Body = request.Content != null ? await request.Content.ReadAsStringAsync() : null
        };
        foreach (var h in request.Headers) {
            rec.Headers[h.Key] = string.Join(",", h.Value);
        }
        _state.Requests.Add(rec);

        if (rec.Method == "DELETE" || rec.Method == "PATCH") {
            _state.Violations.Add("FORBIDDEN_VERB:" + rec.Method + ":" + rec.Path);
            return new HttpResponseMessage(HttpStatusCode.MethodNotAllowed);
        }
        if (rec.Headers.ContainsKey("If-Match")) {
            _state.Violations.Add("FORBIDDEN_IF_MATCH:" + rec.Path);
            return new HttpResponseMessage(HttpStatusCode.BadRequest);
        }
        if (!string.IsNullOrEmpty(_state.FaultPathContains) && rec.Path.IndexOf(_state.FaultPathContains, StringComparison.OrdinalIgnoreCase) >= 0) {
            return new HttpResponseMessage((HttpStatusCode)_state.FaultStatus) { Content = new StringContent("{}") };
        }
        if (rec.Method == "POST") {
            if (_state.SourceSecrets.ContainsKey(rec.Path)) {
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(_state.SourceSecrets[rec.Path]) };
            }
            _state.Violations.Add("UNEXPECTED_POST:" + rec.Path);
            return new HttpResponseMessage(HttpStatusCode.NotFound);
        }
        if (rec.Method == "PUT") {
            if (!rec.Path.StartsWith(_state.TargetPrefix, StringComparison.OrdinalIgnoreCase)) {
                _state.Violations.Add("NON_TARGET_WRITE:" + rec.Path);
                return new HttpResponseMessage(HttpStatusCode.Forbidden);
            }
            bool isLink = (rec.Path.Contains("/groups/") && rec.Path.Contains("/users/"))
                || (rec.Path.Contains("/products/") && (rec.Path.Contains("/apis/") || rec.Path.Contains("/groups/")));
            bool hasIfNoneMatch = rec.Headers.ContainsKey("If-None-Match") && rec.Headers["If-None-Match"] == "*";
            if (!isLink && _state.TargetState.ContainsKey(rec.Path)) {
                if (hasIfNoneMatch) {
                    return new HttpResponseMessage(HttpStatusCode.PreconditionFailed) { Content = new StringContent("{}") };
                }
                _state.Violations.Add("OVERWRITE_WITHOUT_PRECONDITION:" + rec.Path);
                _state.TargetState[rec.Path] = rec.Body ?? "";
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{}") };
            }
            bool existed = _state.TargetState.ContainsKey(rec.Path);
            _state.TargetState[rec.Path] = rec.Body ?? "";
            if (!existed && !isLink && rec.Path.IndexOf("/products/", StringComparison.OrdinalIgnoreCase) >= 0) {
                // Simulate Azure APIM service-generated associations and subscription on Product creation.
                var adminLink = rec.Path + "/groups/administrators";
                var autoSub = _state.TargetPrefix + "/subscriptions/auto-product-sub";
                _state.TargetState[adminLink] = "{\"serviceGenerated\":true}";
                _state.TargetState[autoSub] = "{\"serviceGenerated\":true}";
                _state.ServiceGeneratedKeys.Add(adminLink);
                _state.ServiceGeneratedKeys.Add(autoSub);
            }
            return new HttpResponseMessage(existed ? HttpStatusCode.OK : HttpStatusCode.Created) {
                Content = new StringContent(rec.Body ?? "{}")
            };
        }
        return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"status\":\"Succeeded\"}") };
    }
}
'@
    }
}

Describe 'M3-3 P0 zero-deletion adversarial qualification gate' {
    BeforeEach {
        $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-apim'
        $script:targetId = '/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-apim'
        $script:state = [P0RecorderState]::new()
        $script:state.SourcePrefix = $script:sourceId
        $script:state.TargetPrefix = $script:targetId
        $script:state.TargetState["$($script:targetId)/apis/preexisting-api"] = '{"properties":{"displayName":"PreExistingApi"}}'
        $script:state.TargetState["$($script:targetId)/products/preexisting-prod"] = '{"properties":{"displayName":"PreExistingProd"}}'
        $script:state.TargetState["$($script:targetId)/subscriptions/preexisting-sub"] = '{"properties":{"displayName":"PreExistingSub"}}'
        $script:state.SourceSecrets["$($script:sourceId)/namedValues/nv-secret/listValue"] = '{"value":"SyntheticNvSecretCanary99"}'
        $script:state.SourceSecrets["$($script:sourceId)/subscriptions/sub-1/listSecrets"] = '{"primaryKey":"SyntheticPrimaryKeyCanary99","secondaryKey":"SyntheticSecondaryKeyCanary99"}'

        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticBearerCanary').SecurePassword }
        Mock -ModuleName Arm-Client Get-ArmHandler { [P0StateRecordingHandler]::new($script:state) }
        Mock -ModuleName Arm-Client Start-Sleep {}
    }

    It 'blocks forbidden verbs, header smuggling, verb tunneling and unlisted POST actions at the last-mile guard with zero dispatches' {
        InModuleScope Arm-Client -Parameters @{ State = $script:state; TargetId = $script:targetId; SourceId = $script:sourceId } {
            $handler = [P0StateRecordingHandler]::new($State)
            $client = [Net.Http.HttpClient]::new($handler)
            $token = [Net.NetworkCredential]::new('', 'SyntheticBearerCanary').SecurePassword
            $targetUri = [uri]("https://management.azure.com$TargetId/products/p1?api-version=2024-05-01")
            $unlistedPost = [uri]("https://management.azure.com$SourceId/subscriptions/sub-1/customUnlistedAction?api-version=2024-05-01")
            $regenPost = [uri]("https://management.azure.com$SourceId/subscriptions/sub-1/regenerateSecondaryKey?api-version=2024-05-01")
            try {
                foreach ($verb in 'DELETE','PATCH','HEAD','OPTIONS','TRACE') {
                    { Invoke-ArmGuardedHttp -Client $client -Method $verb -Address $targetUri -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked verb.'
                }
                foreach ($badHdr in @(
                    @{ 'If-Match' = '*' }
                    @{ 'If-Match' = '"etag-1"' }
                    @{ 'X-HTTP-Method-Override' = 'DELETE' }
                    @{ 'X-Method-Override' = 'PATCH' }
                    @{ 'If-None-Match' = '"other"' }
                )) {
                    { Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $targetUri -Token $token -Headers $badHdr } | Should -Throw -ExpectedMessage 'P0 guard blocked header.'
                }
                { Invoke-ArmGuardedHttp -Client $client -Method 'POST' -Address $regenPost -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked action.'
                { Invoke-ArmGuardedHttp -Client $client -Method 'POST' -Address $unlistedPost -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked action.'
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
        $script:state.Requests.Count | Should -Be 0
        $script:state.Violations.Count | Should -Be 0
    }

    It 'migrates the full 11-resource M3 slice additively while preserving pre-existing and service-generated target resources' {
        $nvSecret = $null
        $rNvSec = Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId NamedValueListValue -Mode Execute -Identifiers @{ namedValueId = 'nv-secret' } -Data ([ref]$nvSecret)
        $rNvSec.Status | Should -BeExactly 'COMPLETE'

        $subSecrets = $null
        $rSubSec = Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 'sub-1' } -Data ([ref]$subSecrets)
        $rSubSec.Status | Should -BeExactly 'COMPLETE'

        $steps = @(
            @{ Type='NamedValue'; Ids=@{namedValueId='nv-secret'}; Path='/namedValues/nv-secret'; Props=@{displayName='nv-secret'; value=$nvSecret.value; secret=$true} }
            @{ Type='User'; Ids=@{userId='user-1'}; Path='/users/user-1'; Props=@{email='dev@example.invalid'; firstName='Demo'; lastName='User'; state='active'} }
            @{ Type='Group'; Ids=@{groupId='grp-custom'}; Path='/groups/grp-custom'; Props=@{displayName='Custom Group'; type='custom'} }
            @{ Type='GroupMember'; Ids=@{groupId='grp-custom'; userId='user-1'}; Path='/groups/grp-custom/users/user-1'; Props=$null }
            @{ Type='Api'; Ids=@{apiId='api-1'}; Path='/apis/api-1'; Props=@{displayName='Demo API'; path='demo'; protocols=@('https'); subscriptionRequired=$true} }
            @{ Type='Operation'; Ids=@{apiId='api-1'; operationId='op-get'}; Path='/apis/api-1/operations/op-get'; Props=@{displayName='Get Items'; method='GET'; urlTemplate='/items'} }
            @{ Type='ApiPolicy'; Ids=@{apiId='api-1'}; Path='/apis/api-1/policies/policy'; Props=@{format='rawxml'; value='<policies><inbound><base /></inbound></policies>'} }
            @{ Type='Product'; Ids=@{productId='prod-1'}; Path='/products/prod-1'; Props=@{displayName='Demo Product'; subscriptionRequired=$true; state='published'} }
            @{ Type='ProductGroupLink'; Ids=@{productId='prod-1'; groupId='grp-custom'}; Path='/products/prod-1/groups/grp-custom'; Props=$null }
            @{ Type='ProductApiLink'; Ids=@{productId='prod-1'; apiId='api-1'}; Path='/products/prod-1/apis/api-1'; Props=$null }
            @{ Type='Subscription'; Ids=@{sid='sub-1'}; Path='/subscriptions/sub-1'; Props=@{displayName='Demo Sub'; scope='/products/prod-1'; ownerId='/users/user-1'; state='active'; primaryKey=$subSecrets.primaryKey; secondaryKey=$subSecrets.secondaryKey} }
        )

        foreach ($step in $steps) {
            $planItem = @{
                Approved = $true
                PreflightVerified = $true
                Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'
                Action = 'Create'
                ResourceType = $step.Type
                TargetArmId = ($targetId + $step.Path)
            }
            $res = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType $step.Type -Identifiers $step.Ids -PlanItem $planItem -Properties $step.Props
            $res.Status | Should -BeExactly 'CREATED' -Because $step.Type
            ($res | ConvertTo-Json) | Should -Not -Match 'SyntheticNvSecretCanary99|SyntheticPrimaryKeyCanary99|SyntheticSecondaryKeyCanary99|SyntheticBearerCanary'
        }

        $script:state.Violations.Count | Should -Be 0
        $script:state.Requests.Count | Should -Be 13
        @($script:state.Requests | Where-Object { $_.Method -in 'DELETE','PATCH' }).Count | Should -Be 0
        @($script:state.Requests | Where-Object { $_.Path.StartsWith($sourceId) -and $_.Method -cne 'POST' }).Count | Should -Be 0
        @($script:state.Requests | Where-Object { $_.Path.StartsWith($targetId) -and $_.Method -cne 'PUT' }).Count | Should -Be 0

        # Pre-existing unrelated target resources remain untouched.
        $script:state.TargetState["$targetId/apis/preexisting-api"] | Should -BeExactly '{"properties":{"displayName":"PreExistingApi"}}'
        $script:state.TargetState["$targetId/products/preexisting-prod"] | Should -BeExactly '{"properties":{"displayName":"PreExistingProd"}}'
        $script:state.TargetState["$targetId/subscriptions/preexisting-sub"] | Should -BeExactly '{"properties":{"displayName":"PreExistingSub"}}'

        # Service-generated associations and subscriptions on Product creation are strictly preserved.
        $script:state.ServiceGeneratedKeys.Count | Should -Be 2
        foreach ($autoKey in $script:state.ServiceGeneratedKeys) {
            $script:state.TargetState.ContainsKey($autoKey) | Should -BeTrue
        }
    }

    It 'rejects OpenAPI reimport, external policy links, system groups, broad/source-scoped subscriptions and approval bypass with zero dispatches' {
        $cases = @(
            @{ Type='Api'; Ids=@{apiId='a1'}; Path='/apis/a1'; Props=@{displayName='A1'; format='openapi+json'; value='{}'} }
            @{ Type='ApiPolicy'; Ids=@{apiId='a1'}; Path='/apis/a1/policies/policy'; Props=@{format='xml-link'; value='https://evil.invalid/p.xml'} }
            @{ Type='ApiPolicy'; Ids=@{apiId='a1'}; Path='/apis/a1/policies/policy'; Props=@{format='rawxml-link'; value='https://evil.invalid/p.xml'} }
            @{ Type='ApiPolicy'; Ids=@{apiId='a1'}; Path='/apis/a1/policies/policy'; Props=@{value='<policies/>'} }
            @{ Type='Group'; Ids=@{groupId='custom-sys'}; Path='/groups/custom-sys'; Props=@{displayName='Sys'; type='system'} }
            @{ Type='Group'; Ids=@{groupId='developers'}; Path='/groups/developers'; Props=@{displayName='Devs'; type='custom'} }
            @{ Type='User'; Ids=@{userId='1'}; Path='/users/1'; Props=@{email='a@example.invalid'; firstName='Admin'; lastName='User'} }
            @{ Type='Subscription'; Ids=@{sid='s1'}; Path='/subscriptions/s1'; Props=@{displayName='Broad'; scope='/apis'} }
            @{ Type='Subscription'; Ids=@{sid='s1'}; Path='/subscriptions/s1'; Props=@{displayName='BroadSlash'; scope='/apis/'} }
            @{ Type='Subscription'; Ids=@{sid='s1'}; Path='/subscriptions/s1'; Props=@{displayName='CrossSrc'; scope="$sourceId/products/p1"} }
            @{ Type='Subscription'; Ids=@{sid='master'}; Path='/subscriptions/master'; Props=@{displayName='Master'; scope='/products/p1'} }
        )
        foreach ($c in $cases) {
            $planItem = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = $c.Type; TargetArmId = ($targetId + $c.Path) }
            $res = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType $c.Type -Identifiers $c.Ids -PlanItem $planItem -Properties $c.Props
            $res.Status | Should -BeExactly 'BLOCKED' -Because "$($c.Type):$($c.Path)"
            $res.Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        }

        foreach ($badPlan in @(
            @{ Approved = $false; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
            @{ Approved = $true; PreflightVerified = $false; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
            @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_REVIEW_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
            @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Delete'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
            @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Update'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
            @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$sourceId/products/p1" }
        )) {
            $res = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $badPlan -Properties @{ displayName = 'P1' }
            $res.Status | Should -BeExactly 'BLOCKED'
            $res.Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        }

        $script:state.Requests.Count | Should -Be 0
        $script:state.Violations.Count | Should -Be 0
    }

    It 'enforces create-only idempotency on concurrent/existing targets (412/409), safe link rerun and uncertain 504 fail-stop' {
        $existingProdPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/preexisting-prod" }
        $r412 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'preexisting-prod' } -PlanItem $existingProdPlan -Properties @{ displayName = 'OverwriteAttempt' }
        $r412.Status | Should -BeExactly 'BLOCKED'
        $r412.Code | Should -BeExactly 'PRECONDITION_FAILED'
        $r412.HttpStatus | Should -Be 412
        $script:state.TargetState["$targetId/products/preexisting-prod"] | Should -BeExactly '{"properties":{"displayName":"PreExistingProd"}}'

        $script:state.FaultPathContains = '/products/conflict-prod'
        $script:state.FaultStatus = 409
        $conflictPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/conflict-prod" }
        $r409 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'conflict-prod' } -PlanItem $conflictPlan -Properties @{ displayName = 'Conflict' }
        $r409.Status | Should -BeExactly 'BLOCKED'
        $r409.Code | Should -BeExactly 'TARGET_CONFLICT'

        $script:state.FaultPathContains = '/products/timeout-prod'
        $script:state.FaultStatus = 504
        $timeoutPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/timeout-prod" }
        $r504 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'timeout-prod' } -PlanItem $timeoutPlan -Properties @{ displayName = 'Timeout' }
        $r504.Status | Should -BeExactly 'UNCERTAIN'
        $r504.Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'

        $script:state.FaultPathContains = $null
        $linkPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'ProductApiLink'; TargetArmId = "$targetId/products/preexisting-prod/apis/preexisting-api" }
        $rLink1 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType ProductApiLink -Identifiers @{ productId = 'preexisting-prod'; apiId = 'preexisting-api' } -PlanItem $linkPlan
        $rLink2 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType ProductApiLink -Identifiers @{ productId = 'preexisting-prod'; apiId = 'preexisting-api' } -PlanItem $linkPlan
        $rLink1.Status | Should -BeExactly 'CREATED'
        $rLink1.HttpStatus | Should -Be 201
        $rLink2.Status | Should -BeExactly 'CREATED'
        $rLink2.HttpStatus | Should -Be 200
        $script:state.TargetState["$targetId/apis/preexisting-api"] | Should -BeExactly '{"properties":{"displayName":"PreExistingApi"}}'

        # Misbehaving server ignoring If-None-Match: * and returning 200 on entity PUT triggers UNCERTAIN/OVERWRITE_SUSPECTED fail-stop.
        $script:state.FaultPathContains = '/products/silent-upsert'
        $script:state.FaultStatus = 200
        $upsertPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/silent-upsert" }
        $r200 = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'silent-upsert' } -PlanItem $upsertPlan -Properties @{ displayName = 'SilentUpsert' }
        $r200.Status | Should -BeExactly 'UNCERTAIN'
        $r200.Code | Should -BeExactly 'OVERWRITE_SUSPECTED'

        $script:state.Requests.Count | Should -Be 6
        $script:state.Violations.Count | Should -Be 0
    }

    It 'keeps synthetic secret canaries out of both diagnostic log sinks and fails closed on unknown log fields or occupied paths' {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir, [IO.UnixFileMode]448) }

        @(
            @{ Event = 'INVENTORY_STARTED' }
            @{ Event = 'COLLECTION_FINISHED'; Role = 'Source'; ResourceType = 'Subscription'; Identity = 'SyntheticPrimaryKeyCanary99'; Status = 'COMPLETE' }
            @{ Event = 'INVENTORY_FINISHED'; Status = 'COMPLETE' }
        ) | Write-ApimDiagnosticLog -Directory $dir

        $privateText = [IO.File]::ReadAllText((Join-Path $dir 'migration-private.log'))
        $aiText = [IO.File]::ReadAllText((Join-Path $dir 'migration-ai.jsonl'))
        $privateText | Should -Not -Match 'SyntheticPrimaryKeyCanary99'
        $aiText | Should -Not -Match 'SyntheticPrimaryKeyCanary99'

        # Fail closed when an unknown secret-bearing field is injected into the event pipeline.
        $dirBadField = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dirBadField, [IO.UnixFileMode]448) }
        {
            @(
                @{ Event = 'INVENTORY_STARTED' }
                @{ Event = 'COLLECTION_FINISHED'; Role = 'Source'; ResourceType = 'Subscription'; Identity = 'sub-1'; Status = 'COMPLETE'; Secret = 'SyntheticPrimaryKeyCanary99' }
                @{ Event = 'INVENTORY_FINISHED'; Status = 'COMPLETE' }
            ) | Write-ApimDiagnosticLog -Directory $dirBadField
        } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'

        # Fail closed when the audit log path already exists (prevents silent overwrite / unlogged execution).
        {
            @(
                @{ Event = 'INVENTORY_STARTED' }
                @{ Event = 'INVENTORY_FINISHED'; Status = 'COMPLETE' }
            ) | Write-ApimDiagnosticLog -Directory $dir
        } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
    }

    It 'statically prohibits DELETE, PATCH and unmediated HTTP/subprocess write methods across all source modules' {
        $modules = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '../src/modules') -File -Filter '*.psm1'
        foreach ($module in $modules) {
            $parseErrors = $null
            $ast = [Parser]::ParseFile($module.FullName, [ref]$null, [ref]$parseErrors)
            $parseErrors.Count | Should -Be 0
            $text = [IO.File]::ReadAllText($module.FullName)
            $text | Should -Not -Match 'HttpMethod\]::Delete|HttpMethod\]::Patch|\.DeleteAsync\(|\.PatchAsync\(|\.PostAsync\(|\.PutAsync\('
            $sendCalls = @($ast.FindAll({ param($n) $n -is [InvokeMemberExpressionAst] -and $n.Member.Extent.Text -eq 'SendAsync' }, $true))
            if ($module.BaseName -ceq 'Arm-Client') {
                $sendCalls.Count | Should -Be 1
            } else {
                $sendCalls.Count | Should -Be 0
            }
        }
    }
}
