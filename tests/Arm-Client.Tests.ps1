#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Arm-Client.psm1" -Force
}
Describe 'Inventory transport' {
    BeforeEach {
        $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:targetId = $sourceId.Replace('11111111','22222222').Replace('source-demo','target-demo')
        $script:items = 'stale'
        $script:args7 = @{
            SourceResourceId = $sourceId
            TargetResourceId = $targetId
            Role = 'Source'
            ResourceType = 'Api'
            Data = [ref]$script:items
        }
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200; Body='{"value":[]}'} }
        Mock -ModuleName Arm-Client Start-Sleep {}
    }

    It 'builds every eligible catalog route with synthetic bindings' {
        $catalog = InModuleScope Arm-Client { Get-ApimResourceCatalog }
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200; Body=$script:routeBody} }
        foreach ($entry in $catalog.Resources) {
            if ($entry.AssessmentOnly -or $entry.ContractStatus -ne 'Documented') { continue }
            foreach ($operation in 'Discovery','Detail') {
                $spec = $entry[$operation]
                if ($null -eq $spec) { continue }
                $args7.Operation = $operation
                $args7.ResourceType = $entry.ResourceType
                $args7.Identifiers = @{}
                foreach ($slot in [regex]::Matches($spec.Path, '\{(\w+)\}')) {
                    $args7.Identifiers[$slot.Groups[1].Value] = 'demo'
                }
                $script:routeBody = if ($spec.Shape -eq 'Singleton') { '{"name":"demo"}' } else { '{"value":[]}' }
                (Invoke-ApimInventoryRead @args7).Status | Should -Be COMPLETE -Because "$operation $($entry.ResourceType)"
            }
        }
    }

    It 'accepts an empty terminal nextLink without a second GET' {
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200;Body='{"value":[{"id":"demo"}],"nextLink":""}'} }
        $result = Invoke-ApimInventoryRead @args7
        $result.Status | Should -Be COMPLETE
        $result.Pages | Should -Be 1
        $items.Count | Should -Be 1
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Exactly -Times 1
    }

    It 'blocks noncanonical query keys and control characters before the next GET' {
        foreach ($suffix in 'skip%00=1','skip%C2%AD=1','skip=1%0a','skip=1%00','skip=1%0D') {
            $script:query = $suffix
            Mock -ModuleName Arm-Client Invoke-ArmPage {
                @{Status=200; Body=(@{value=@();nextLink=($Address.ToString()+'&'+$script:query)} | ConvertTo-Json)}
            }
            $result = Invoke-ApimInventoryRead @args7
            $result.Code | Should -Be INVALID_CONTINUATION
            $result.Pages | Should -Be 1
        }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 5 -Exactly
    }

    It 'rejects ignorable characters in operation selectors' {
        $args7.ResourceType = "Api$([char]0)"
        (Invoke-ApimInventoryRead @args7).Status | Should -Be NOT_IMPLEMENTED
        $args7.ResourceType = 'Api'
        $args7.Role = "Source$([char]0)"
        (Invoke-ApimInventoryRead @args7).Code | Should -Be INVALID_INPUT
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'reads empty pages as complete' {
        (Invoke-ApimInventoryRead @args7).Status | Should -Be COMPLETE
        $items.Count | Should -Be 0
    }

    It 'blocks malformed, ambiguous and identical IDs before authentication' {
        foreach ($bad in @(($sourceId.ToUpper()+'/'), ($targetId+'?q'), ($targetId+'#x'), ($targetId+'/apis'),
            $targetId.Replace('demo/','../'), $targetId.Replace('demo/','%2F/'),
            $targetId.Replace('Microsoft.ApiManagement','Microsoft.Other'), $targetId.Replace('22222222','invalid'))) {
            $args7.TargetResourceId = $bad
            (Invoke-ApimInventoryRead @args7).Code | Should -Be INVALID_INPUT
        }
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'rejects unverified scopes, unavailable details and unknown resources' {
        foreach ($type in 'WorkspaceGatewayLink','WorkspaceApi','Unknown') {
            $args7.ResourceType = $type
            (Invoke-ApimInventoryRead @args7).Status | Should -Be NOT_IMPLEMENTED
        }
        $args7.ResourceType = 'Service'
        $args7.Operation = 'Detail'
        (Invoke-ApimInventoryRead @args7).Code | Should -Be UNVERIFIED_OPERATION
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'accepts an exact target revision and returns only safe metadata' {
        $args7.Role = 'Target'
        $args7.Operation = 'Detail'
        $args7.Identifiers = @{apiId='demo;rev=2'}
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200;Body='{"name":"SyntheticCanary"}'} }
        $result = Invoke-ApimInventoryRead @args7
        $result.Status | Should -Be COMPLETE
        $items[0].name | Should -Be SyntheticCanary
        ($result | ConvertTo-Json) | Should -Not -Match 'Synthetic|demo'
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter {
            $Subscription.ToString().StartsWith('22222222') -and $PeerSubscription.ToString().StartsWith('11111111')
        }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter {
            $Address.ToString().Contains('/target-demo/apis/demo%3Brev%3D2?')
        }
    }

    It 'refuses unbound, excess or unsafe route identifiers' {
        $args7.ResourceType = 'Operation'
        foreach ($id in '..','%2e','../x','a/b','a?b','x#y','a\b','x;rev=z','') {
            $args7.Identifiers = @{apiId=$id}
            (Invoke-ApimInventoryRead @args7).Code | Should -Be INVALID_INPUT
        }
        foreach ($binding in @(@{},@{apiId='a';other='b'},@{unknown='a'})) {
            $args7.Identifiers = $binding
            (Invoke-ApimInventoryRead @args7).Code | Should -Be INVALID_INPUT
        }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'preserves an opaque continuation and returns both pages' {
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            if ($Address.ToString().Contains('skiptoken')) { return @{Status=200;Body='{"value":[{"id":"b"}]}'} }
            @{Status=200; Body=(@{value=@(@{id='a'});nextLink=($Address.ToString()+'&$skiptoken=x%2By%3D')} | ConvertTo-Json)}
        }
        $result = Invoke-ApimInventoryRead @args7
        $result.Pages | Should -Be 2
        $items.id | Should -Be @('a','b')
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter {
            $Address.ToString().EndsWith('x%2By%3D')
        }
    }

    It 'accepts explicit :443 port and case-varied ARM base in nextLink while keeping :444 blocked' {
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            if ($Address.ToString().Contains('skiptoken')) { return @{Status=200;Body='{"value":[{"id":"b"}]}'} }
            $next = $Address.ToString().Replace('https://management.azure.com/', 'https://management.azure.com:443/').Replace('/resourceGroups/', '/resourcegroups/') + '&$skiptoken=p2'
            @{Status=200; Body=(@{value=@(@{id='a'});nextLink=$next} | ConvertTo-Json)}
        }
        $result = Invoke-ApimInventoryRead @args7
        $result.Status | Should -Be COMPLETE
        $result.Pages | Should -Be 2
        $items.id | Should -Be @('a','b')
    }

    It 'blocks invalid continuation and loops before sending a second request' {
        $base = 'https://management.azure.com' + $sourceId + '/apis'
        $first = $base + '?api-version=2024-05-01'
        foreach ($link in @($first, $first.Replace('https:', 'http:'), $first.Replace('.com/', '.com:444/'),
            $first.Replace('.com/', '.com@example.invalid/'), $first.Replace('source-demo','target-demo'),
            $first.Replace('/apis?', '/users?'), $first.Replace('/apis?', '/apis/../apis?'),
            $first.Replace('2024','2025'), ($first+'#x'), ($first+'&api-version=other'), ($base+'?$skip=1'))) {
            $script:body = @{value=@(@{id='a'});nextLink=$link} | ConvertTo-Json
            Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200;Body=$script:body} }
            $result = Invoke-ApimInventoryRead @args7
            $result.Status | Should -Be PARTIAL
            $result.Code | Should -Be INVALID_CONTINUATION
            $items | Should -BeNullOrEmpty
        }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 11 -Exactly
    }

    It 'discards incomplete results when capped or denied on page two' {
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            if ($Address.ToString().Contains('skip')) { return @{Status=403} }
            @{Status=200;Body=(@{value=@(@{id='a'});nextLink=($Address.ToString()+'&$skip=1')} | ConvertTo-Json)}
        }
        $args7.Overrides = @{MaxPagesPerCollection=1}
        (Invoke-ApimInventoryRead @args7).Code | Should -Be PAGE_LIMIT_EXCEEDED
        $args7.Overrides = @{}
        $result = Invoke-ApimInventoryRead @args7
        $result.Status | Should -Be PARTIAL
        $result.HttpStatus | Should -Be 403
        $items | Should -BeNullOrEmpty
    }

    It 'classifies HTTP <StatusCode> without retrying' -ForEach @(
        @{StatusCode=401;Reason='AUTHENTICATION_FAILED'}
        @{StatusCode=403;Reason='ACCESS_DENIED'}
        @{StatusCode=404;Reason='MISSING_RESOURCE'}
        @{StatusCode=302;Reason='UNEXPECTED_REDIRECT'}
        @{StatusCode=400;Reason='HTTP_FAILED'}
    ) {
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=$StatusCode;Body='SyntheticCanary'} }
        $result = Invoke-ApimInventoryRead @args7
        $result.Code | Should -Be $Reason
        $result.Status | Should -Not -Be COMPLETE
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 1 -Exactly
        $items | Should -BeNullOrEmpty
    }

    It 'rejects malformed or ambiguous successful responses' {
        foreach ($badBody in 'null','[{}]','{}','x','{"value":{}}','{"value":[null]}','{"error":{},"value":[]}','{"value":[],"value":[]}', '{"value":[],"nextLink":false}','{"value":[],"NextLink":"wrong"}','{"value":[],"@odata.nextLink":"wrong"}') {
            Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200;Body=$badBody} }
            (Invoke-ApimInventoryRead @args7).Code | Should -Be INVALID_RESPONSE
        }
    }

    It 'honors retry-after and bounds retries' {
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=429;Delay=[Net.Http.Headers.RetryConditionHeaderValue]::Parse('3')} }
        $args7.Overrides = @{MaxRetries=2}
        (Invoke-ApimInventoryRead @args7).Code | Should -Be RETRY_EXHAUSTED
        Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 2 -Exactly -ParameterFilter { $Seconds -eq 3 }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 3 -Exactly
    }

    It 'stops on a malformed retry header' {
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=429;Delay=$null} }
        (Invoke-ApimInventoryRead @args7).Code | Should -Be UNSAFE_RETRY_DELAY
        Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'recovers after a transient response with an HTTP date on the same resource' {
        $script:attempt = 0
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            $script:attempt++
            if ($script:attempt -eq 1) {
                return @{Status=503;Delay=[Net.Http.Headers.RetryConditionHeaderValue]::new([DateTimeOffset]::UtcNow.AddSeconds(20))}
            }
            @{Status=200;Body='{"value":[]}'}
        }
        (Invoke-ApimInventoryRead @args7).Status | Should -Be COMPLETE
        Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter { $Seconds -gt 0 -and $Seconds -le 20 }
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 2 -Exactly -ParameterFilter { $Address.ToString().Contains('/service/source-demo/apis?') }
    }

    It 'never retries earlier than a long Retry-After' {
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=503;Delay=[Net.Http.Headers.RetryConditionHeaderValue]::Parse('601')} }
        (Invoke-ApimInventoryRead @args7).Code | Should -Be UNSAFE_RETRY_DELAY
        Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'contains network and credential errors' {
        Mock -ModuleName Arm-Client Invoke-ArmPage { throw 'SyntheticCanary' }
        (Invoke-ApimInventoryRead @args7).Code | Should -Be TRANSPORT_FAILED
        Mock -ModuleName Arm-Client Get-ApimReadToken { throw 'SyntheticCanary' }
        (Invoke-ApimInventoryRead @args7).Code | Should -Be AUTHENTICATION_FAILED
        Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 1 -Exactly
    }
}

Describe 'HTTP message construction without a network' {
    BeforeAll {
        if (-not ('SyntheticArmHandler' -as [type])) {
            Add-Type -TypeDefinition @'
public sealed class SyntheticArmHandler : System.Net.Http.HttpMessageHandler {
    public string Method, Address, Scheme;
    public string Body = "{}";
    public int Calls;
    public bool HasContent;
    protected override System.Threading.Tasks.Task<System.Net.Http.HttpResponseMessage> SendAsync(
        System.Net.Http.HttpRequestMessage request, System.Threading.CancellationToken cancellationToken) {
        Calls++;
        HasContent = request.Content != null;
        Method = request.Method.Method;
        Address = request.RequestUri.AbsoluteUri;
        Scheme = request.Headers.Authorization.Scheme;
        return System.Threading.Tasks.Task.FromResult(new System.Net.Http.HttpResponseMessage(System.Net.HttpStatusCode.OK) {
            Content = new System.Net.Http.StringContent(Body)
        });
    }
}
'@
        }
    }
    It 'sends GET with bearer authorization only in the header' {
        InModuleScope Arm-Client {
            $handler = [SyntheticArmHandler]::new()
            $client = [Net.Http.HttpClient]::new($handler)
            $token = [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword
            try {
                $reply = Invoke-ArmPage -Client $client -Address 'https://management.azure.com/collection' -Token $token
                $reply.Status | Should -Be 200
                $handler.Method | Should -BeExactly 'GET'
                $handler.Scheme | Should -BeExactly 'Bearer'
                $handler.Address | Should -BeExactly 'https://management.azure.com/collection'
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
    }

    It 'disables cookies and automatic redirects on the production handler' {
        InModuleScope Arm-Client {
            $handler = Get-ArmHandler
            try {
                $handler.UseCookies | Should -BeFalse
                $handler.AllowAutoRedirect | Should -BeFalse
            } finally { $handler.Dispose() }
        }
    }

    It 'refuses a foreign authority at the last HTTP boundary' {
        InModuleScope Arm-Client {
            $handler = [SyntheticArmHandler]::new()
            $client = [Net.Http.HttpClient]::new($handler)
            $token = [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword
            try {
                foreach ($uri in 'https://example.invalid/collection','http://management.azure.com/','https://management.azure.com:444/','https://user@management.azure.com/') {
                    { Invoke-ArmPage -Client $client -Address $uri -Token $token } | Should -Throw -ExpectedMessage 'Invalid ARM origin.'
                }
                $handler.Calls | Should -Be 0
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
    }

    It 'observes 158 bodyless GET messages across both roles and no dispatch for deferred operations' {
        InModuleScope Arm-Client {
            $source = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
            $target = $source.Replace('source-demo','target-demo')
            $items = $null
            $read = @{SourceResourceId=$source;TargetResourceId=$target;Data=[ref]$items}
            $catalog = Get-ApimResourceCatalog
            $count = 0
            Mock Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword }
            Mock Get-ArmHandler { $script:receiver }
            foreach ($role in 'Source','Target') {
                $service = $read["${role}ResourceId"]
                foreach ($entry in $catalog.Resources) {
                    foreach ($operation in 'Discovery','Detail') {
                        $script:receiver = [SyntheticArmHandler]::new()
                        $spec = $entry[$operation]
                        $parameters = @{Role=$role;ResourceType=$entry.ResourceType;Operation=$operation;Identifiers=@{}}
                        if ($entry.AssessmentOnly -or $null -eq $spec -or $entry.ContractStatus -ne 'Documented') {
                            (Invoke-ApimInventoryRead @read @parameters).Status | Should -Be NOT_IMPLEMENTED
                            $script:receiver.Calls | Should -Be 0
                            $script:receiver.Dispose()
                            continue
                        }
                        foreach ($slot in [regex]::Matches($spec.Path,'\{(\w+)\}')) {
                            $parameters.Identifiers[$slot.Groups[1].Value] = 'demo'
                        }
                        $path = $spec.Path -replace '\{\w+\}','demo'
                        $script:receiver.Body = if ($spec.Shape -eq 'Singleton') { '{"name":"demo"}' } else { '{"value":[]}' }
                        $status = Invoke-ApimInventoryRead @read @parameters
                        $status.Status | Should -Be COMPLETE -Because "$operation $($entry.ResourceType)"
                        $script:receiver.Calls | Should -Be 1
                        $script:receiver.Method | Should -BeExactly GET
                        $script:receiver.HasContent | Should -BeFalse
                        $script:receiver.Scheme | Should -BeExactly Bearer
                        $script:receiver.Address | Should -BeExactly "https://management.azure.com$service${path}?api-version=$($catalog.ApiVersion)"
                        $count++
                    }
                }
            }
            $count | Should -Be 158
            Should -Invoke Get-ApimReadToken -Times 158 -Exactly
            Should -Invoke Get-ArmHandler -Times 158 -Exactly
        }
    }
}

Describe 'M3-2 P0 pre-execution transport guard' {
    BeforeEach {
        $script:sourceId = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:targetId = $sourceId.Replace('11111111','22222222').Replace('source-demo','target-demo')
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Start-Sleep {}
    }

    It 'rejects forbidden HTTP verbs, If-Match headers, forbidden actions and non-empty POST bodies at the last HTTP boundary' {
        InModuleScope Arm-Client {
            $handler = [SyntheticArmHandler]::new()
            $client = [Net.Http.HttpClient]::new($handler)
            $token = [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword
            $validUri = [uri]'https://management.azure.com/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/demo/providers/Microsoft.ApiManagement/service/target-demo/products/p1?api-version=2024-05-01'
            try {
                foreach ($verb in 'DELETE','PATCH','HEAD','OPTIONS') {
                    { Invoke-ArmGuardedHttp -Client $client -Method $verb -Address $validUri -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked verb.'
                }
                { Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $validUri -Token $token -Headers @{ 'If-Match' = '*' } } | Should -Throw -ExpectedMessage 'P0 guard blocked header.'
                { Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $validUri -Token $token -RequireIfNoneMatch } | Should -Throw -ExpectedMessage 'P0 guard missing precondition.'
                $regenUri = [uri]'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo/subscriptions/s1/regeneratePrimaryKey?api-version=2024-05-01'
                { Invoke-ArmGuardedHttp -Client $client -Method 'POST' -Address $regenUri -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked action.'
                $secretUri = [uri]'https://management.azure.com/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo/subscriptions/s1/listSecrets?api-version=2024-05-01'
                { Invoke-ArmGuardedHttp -Client $client -Method 'POST' -Address $secretUri -Token $token -Body '{"x":1}' } | Should -Throw -ExpectedMessage 'P0 guard blocked body.'
                $badPathUri = [uri]'https://management.azure.com/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/demo/products/p1?api-version=2024-05-01'
                { Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $badPathUri -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked path.'
                $missingVerUri = [uri]'https://management.azure.com/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/demo/providers/Microsoft.ApiManagement/service/target-demo/products/p1'
                { Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $missingVerUri -Token $token } | Should -Throw -ExpectedMessage 'P0 guard blocked path.'
                $handler.Calls | Should -Be 0
                $upperUri = [uri]'https://management.azure.com/subscriptions/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/resourceGroups/demo/providers/Microsoft.ApiManagement/service/target-demo/products/p1?api-version=2024-05-01'
                (Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $upperUri -Token $token -Headers @{ 'If-None-Match' = '*' } -Body '{}' -RequireIfNoneMatch).Status | Should -BeIn 200,201
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
    }

    It 'executes allowlisted read-only secret actions in memory without leaking values into the summary' {
        $script:captured = $null
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:captured = @{ Method = $Method; Address = $Address.ToString(); Body = $PSBoundParameters['Body'] }
            if ($Address.ToString().Contains('/listSecrets?')) {
                return @{ Status = 200; Body = '{"primaryKey":"SyntheticPrimaryCanary","secondaryKey":"SyntheticSecondaryCanary","extra":"ignored"}' }
            }
            return @{ Status = 200; Body = '{"value":"SyntheticNamedValueCanary","extra":"ignored"}' }
        }

        $subData = $null
        $r1 = Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 'sub-1' } -Data ([ref]$subData)
        $r1.Status | Should -BeExactly 'COMPLETE'
        $r1.Code | Should -BeNullOrEmpty
        ($r1 | ConvertTo-Json) | Should -Not -Match 'SyntheticPrimaryCanary|SyntheticSecondaryCanary'
        $subData.Keys.Count | Should -Be 2
        $subData.primaryKey | Should -BeExactly 'SyntheticPrimaryCanary'
        $subData.secondaryKey | Should -BeExactly 'SyntheticSecondaryCanary'
        $script:captured.Method | Should -BeExactly 'POST'
        $script:captured.Body | Should -BeNullOrEmpty

        $nvData = $null
        $r2 = Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId NamedValueListValue -Mode Execute -Identifiers @{ namedValueId = 'nv-1' } -Data ([ref]$nvData)
        $r2.Status | Should -BeExactly 'COMPLETE'
        $nvData.value | Should -BeExactly 'SyntheticNamedValueCanary'
        ($r2 | ConvertTo-Json) | Should -Not -Match 'SyntheticNamedValueCanary'
    }

    It 'blocks unauthorized modes, roles, unknown actions and master subscription on secret read' {
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { throw 'Should not dispatch' }
        $data = 'stale'
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Inventory -Identifiers @{ sid = 'sub-1' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        $data | Should -BeNullOrEmpty
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Target -ActionId NamedValueListValue -Mode Execute -Identifiers @{ namedValueId = 'nv-1' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Target -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 'sub-1' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId 'regeneratePrimaryKey' -Mode Execute -Identifiers @{ sid = 'sub-1' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 'master' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        $apiNonHttp = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Api'; TargetArmId = "$targetId/apis/a1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiNonHttp -Properties @{ displayName = 'A1'; path = 'a1'; apiType = 'soap' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        Should -Invoke Invoke-ArmGuardedHttp -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'executes approved entity and link creates with If-None-Match wildcard, notify=false and empty link body' {
        $script:calls = [Collections.Generic.List[hashtable]]::new()
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:calls.Add(@{ Method = $Method; Address = $Address.ToString(); Headers = $Headers; Body = $Body; RequireIfNoneMatch = [bool]$RequireIfNoneMatch })
            return @{ Status = 201; Body = '{}' }
        }

        $subPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Subscription'; TargetArmId = "$targetId/subscriptions/sub-1" }
        $rSub = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Subscription -Identifiers @{ sid = 'sub-1' } -PlanItem $subPlan -Properties @{ displayName = 'Demo Sub'; scope = '/products/p1'; ownerId = '/users/u1'; state = 'active'; primaryKey = 'SyntheticKey1'; secondaryKey = 'SyntheticKey2' }
        $rSub.Status | Should -BeExactly 'CREATED'
        $script:calls[0].Method | Should -BeExactly 'PUT'
        $script:calls[0].RequireIfNoneMatch | Should -BeTrue
        $script:calls[0].Headers['If-None-Match'] | Should -BeExactly '*'
        $script:calls[0].Address | Should -Match 'notify=false&api-version=2024-05-01$'
        ($rSub | ConvertTo-Json) | Should -Not -Match 'SyntheticKey1|SyntheticKey2'

        $linkPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'ProductApiLink'; TargetArmId = "$targetId/products/p1/apis/a1" }
        $rLink = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType ProductApiLink -Identifiers @{ productId = 'p1'; apiId = 'a1' } -PlanItem $linkPlan
        $rLink.Status | Should -BeExactly 'CREATED'
        $script:calls[1].Method | Should -BeExactly 'PUT'
        $script:calls[1].RequireIfNoneMatch | Should -BeFalse
        $script:calls[1].Body | Should -BeNullOrEmpty
    }

    It 'blocks unapproved plans, REVIEW_ONLY decisions, If-Match, forbidden fields, blocked IDs and all-APIs scope before HTTP dispatch' {
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { throw 'Should not dispatch' }

        $unverified = @{ Approved = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $unverified -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $reviewOnly = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_REVIEW_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $reviewOnly -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $mismatch = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/other" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $mismatch -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $validProd = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $validProd -Properties @{ displayName = 'P1' } -Headers @{ 'If-Match' = '*' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $nvPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'NamedValue'; TargetArmId = "$targetId/namedValues/nv1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType NamedValue -Identifiers @{ namedValueId = 'nv1' } -PlanItem $nvPlan -Properties @{ displayName = 'nv1'; keyVault = @{ secretIdentifier = 'https://kv.invalid/s' } }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $apiPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Api'; TargetArmId = "$targetId/apis/a1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; format = 'openapi+json'; value = '{}' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $revCurrent = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Api'; TargetArmId = "$targetId/apis/a1%3Brev%3D2" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1;rev=2' } -PlanItem $revCurrent -Properties @{ displayName = 'A1'; path = 'a1'; apiType = 'http'; isCurrent = $true }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $grpPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Group'; TargetArmId = "$targetId/groups/administrators" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Group -Identifiers @{ groupId = 'administrators' } -PlanItem $grpPlan -Properties @{ displayName = 'Admins' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $subAllApis = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Subscription'; TargetArmId = "$targetId/subscriptions/s1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Subscription -Identifiers @{ sid = 's1' } -PlanItem $subAllApis -Properties @{ displayName = 'All'; scope = '/apis' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Subscription -Identifiers @{ sid = 's1' } -PlanItem $subAllApis -Properties @{ displayName = 'BadOwner'; scope = '/products/p1'; ownerId = '/subscriptions/other/users/u1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $linkPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'GroupMember'; TargetArmId = "$targetId/groups/g1/users/u1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType GroupMember -Identifiers @{ groupId = 'g1'; userId = 'u1' } -PlanItem $linkPlan -Properties @{ unexpected = 'x' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $builtinGm = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'GroupMember'; TargetArmId = "$targetId/groups/administrators/users/u1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType GroupMember -Identifiers @{ groupId = 'administrators'; userId = 'u1' } -PlanItem $builtinGm).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        $apiNonHttp = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Api'; TargetArmId = "$targetId/apis/a1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiNonHttp -Properties @{ displayName = 'A1'; path = 'a1'; apiType = 'soap' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        Should -Invoke Invoke-ArmGuardedHttp -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'fail-stops without retry on 412, 409, 403, 302 and uncertain 504 outcomes' {
        $prodPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
        foreach ($case in @(
            @{ Http = 412; Status = 'BLOCKED'; Code = 'PRECONDITION_FAILED' }
            @{ Http = 409; Status = 'BLOCKED'; Code = 'TARGET_CONFLICT' }
            @{ Http = 403; Status = 'FAILED'; Code = 'ACCESS_DENIED' }
            @{ Http = 302; Status = 'FAILED'; Code = 'UNEXPECTED_REDIRECT' }
            @{ Http = 504; Status = 'UNCERTAIN'; Code = 'UNCERTAIN_WRITE_OUTCOME' }
            @{ Http = 200; Status = 'UNCERTAIN'; Code = 'OVERWRITE_SUSPECTED' }
        )) {
            $script:nextStatus = $case.Http
            Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = $script:nextStatus; Body = '' } }
            $res = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{ displayName = 'P1' }
            $res.Status | Should -BeExactly $case.Status
            $res.Code | Should -BeExactly $case.Code
        }
        Should -Invoke Invoke-ArmGuardedHttp -ModuleName Arm-Client -Times 6 -Exactly
    }

    It 'polls LRO 202 Accepted via GET only on ARM authority and fails closed on foreign or failed LRO' {
        $apiPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Api'; TargetArmId = "$targetId/apis/a1" }
        $pollUrl = "https://management.azure.com$targetId/operations/op-1?api-version=2024-05-01"
        $script:step = 0
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:step++
            if ($script:step -eq 1) { return @{ Status = 202; Body = ''; AsyncOperation = $pollUrl; Delay = [Net.Http.Headers.RetryConditionHeaderValue]::new([timespan]::FromMilliseconds(1)) } }
            if ($Method -cne 'GET') { throw 'LRO poll must be GET only' }
            if ($script:step -eq 2) { return @{ Status = 200; Body = '{"status":"InProgress"}'; Delay = [Net.Http.Headers.RetryConditionHeaderValue]::new([timespan]::FromMilliseconds(1)) } }
            return @{ Status = 200; Body = '{"id":"/subscriptions/22222222-2222-2222-2222-222222222222/providers/Microsoft.ApiManagement/service/target-demo/apis/a1","properties":{"displayName":"A1"}}' }
        }
        $rOk = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }
        $rOk.Status | Should -BeExactly 'CREATED'

        $script:step2 = 0
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:step2++
            if ($script:step2 -eq 1) { return @{ Status = 202; Body = ''; AsyncOperation = $pollUrl } }
            if ($Method -cne 'GET') { throw 'LRO poll must be GET only' }
            return @{ Status = 200; Body = '{"status":"Succeeded"}' }
        }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }).Status | Should -BeExactly 'CREATED'

        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 202; Body = ''; AsyncOperation = 'https://evil.invalid/poll' } }
        $rBad = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }
        $rBad.Status | Should -BeExactly 'UNCERTAIN'
        $rBad.Code | Should -BeExactly 'LRO_TIMEOUT'

        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 202; Body = '' } }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }).Code | Should -BeExactly 'LRO_TIMEOUT'

        $script:lroStep = 0
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:lroStep++
            if ($script:lroStep -eq 1) { return @{ Status = 202; Body = ''; AsyncOperation = $pollUrl } }
            if ($script:lroStep -eq 2) { return @{ Status = 202; Body = '' } }
            return @{ Status = 200; Body = '{"status":"Failed"}' }
        }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }).Code | Should -BeExactly 'LRO_FAILED'

        $script:lroErr = 0
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:lroErr++
            if ($script:lroErr -eq 1) { return @{ Status = 202; Body = ''; AsyncOperation = $pollUrl } }
            return @{ Status = 500; Body = '' }
        }
        $rPollErr = Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }
        $rPollErr.Status | Should -BeExactly 'UNCERTAIN'
        $rPollErr.Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'

        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 202; Body = ''; AsyncOperation = $pollUrl } }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Api -Identifiers @{ apiId = 'a1' } -PlanItem $apiPlan -Properties @{ displayName = 'A1'; path = 'a1'; protocols = @('https') }).Code | Should -BeExactly 'LRO_TIMEOUT'
    }

    It 'covers secret-read and target-create error classifications and real guarded PUT headers' {
        $data = $null
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $sourceId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 's1' } -Data ([ref]$data)).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 200; Body = '{"primaryKey":"SyntheticK1","secondaryKey":"SyntheticK2"}' } }
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Target -ActionId SubscriptionListSecrets -Mode Validate -Identifiers @{ sid = 's1' } -Data ([ref]$data)).Status | Should -BeExactly 'COMPLETE'

        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 403; Body = ''; ArmErrorCode = 'AuthorizationFailed' } }
        $denied = Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 's1' } -Data ([ref]$data)
        $denied.Status | Should -BeExactly 'DENIED'
        $denied.Code | Should -BeExactly 'ACCESS_DENIED'
        $denied.ArmErrorCode | Should -BeExactly 'AuthorizationFailed'
        $data | Should -BeNullOrEmpty

        foreach ($case in @(
            @{ Http = 401; Code = 'AUTHENTICATION_FAILED' }
            @{ Http = 403; Code = 'ACCESS_DENIED' }
            @{ Http = 404; Code = 'MISSING_RESOURCE' }
            @{ Http = 302; Code = 'UNEXPECTED_REDIRECT' }
            @{ Http = 500; Code = 'HTTP_FAILED' }
        )) {
            $script:secHttp = $case.Http
            Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = $script:secHttp; Body = '' } }
            (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 's1' } -Data ([ref]$data)).Code | Should -BeExactly $case.Code
        }
        foreach ($badBody in '[]','{"primaryKey":""}') {
            $script:secBody = $badBody
            Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = 200; Body = $script:secBody } }
            (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 's1' } -Data ([ref]$data)).Code | Should -BeExactly 'INVALID_RESPONSE'
        }
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { throw 'SyntheticTransportError' }
        (Invoke-ApimSecretRead -SourceResourceId $sourceId -TargetResourceId $targetId -Role Source -ActionId SubscriptionListSecrets -Mode Execute -Identifiers @{ sid = 's1' } -Data ([ref]$data)).Code | Should -BeExactly 'TRANSPORT_FAILED'

        $prodPlan = @{ Approved = $true; PreflightVerified = $true; Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY'; Action = 'Create'; ResourceType = 'Product'; TargetArmId = "$targetId/products/p1" }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $sourceId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType UnknownType -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'P0_GUARD_BLOCKED'
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{}).Code | Should -BeExactly 'P0_GUARD_BLOCKED'

        foreach ($case in @(
            @{ Http = 401; Code = 'AUTHENTICATION_FAILED' }
            @{ Http = 400; Code = 'HTTP_FAILED' }
        )) {
            $script:writeHttp = $case.Http
            Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { @{ Status = $script:writeHttp; Body = '' } }
            (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{ displayName = 'P1' }).Code | Should -BeExactly $case.Code
        }
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp { throw 'SyntheticWriteException' }
        (Invoke-ApimTargetCreate -SourceResourceId $sourceId -TargetResourceId $targetId -ResourceType Product -Identifiers @{ productId = 'p1' } -PlanItem $prodPlan -Properties @{ displayName = 'P1' }).Code | Should -BeExactly 'UNCERTAIN_WRITE_OUTCOME'
    }

    It 'sends guarded PUT with If-None-Match wildcard, JSON content and extracts LRO and Retry-After headers' {
        InModuleScope Arm-Client {
            if (-not ('SyntheticLroArmHandler' -as [type])) {
                Add-Type -TypeDefinition @'
public sealed class SyntheticLroArmHandler : System.Net.Http.HttpMessageHandler {
    public string Method, IfNoneMatch, AsyncHeader, LocationHeader, RetrySeconds;
    public int ResponseCode = 201;
    public bool HasContent;
    public string ResponseBody = "{\"name\":\"p1\"}";
    protected override System.Threading.Tasks.Task<System.Net.Http.HttpResponseMessage> SendAsync(
        System.Net.Http.HttpRequestMessage request, System.Threading.CancellationToken cancellationToken) {
        Method = request.Method.Method;
        HasContent = request.Content != null;
        IfNoneMatch = request.Headers.Contains("If-None-Match") ? string.Join(",", request.Headers.GetValues("If-None-Match")) : null;
        var resp = new System.Net.Http.HttpResponseMessage((System.Net.HttpStatusCode)ResponseCode);
        resp.Content = new System.Net.Http.StringContent(ResponseBody);
        if (!string.IsNullOrEmpty(AsyncHeader)) { resp.Headers.TryAddWithoutValidation("Azure-AsyncOperation", AsyncHeader); }
        if (!string.IsNullOrEmpty(LocationHeader)) { resp.Headers.Location = new System.Uri(LocationHeader); }
        if (!string.IsNullOrEmpty(RetrySeconds)) { resp.Headers.TryAddWithoutValidation("Retry-After", RetrySeconds); }
        return System.Threading.Tasks.Task.FromResult(resp);
    }
}
'@
            }
            $handler = [SyntheticLroArmHandler]::new()
            $handler.ResponseCode = 202
            $handler.AsyncHeader = 'https://management.azure.com/ops/1'
            $handler.RetrySeconds = '2'
            $client = [Net.Http.HttpClient]::new($handler)
            $token = [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword
            $uri = [uri]'https://management.azure.com/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/demo/providers/Microsoft.ApiManagement/service/target-demo/products/p1?api-version=2024-05-01'
            try {
                $res = Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $uri -Token $token -Headers @{ 'If-None-Match' = '*' } -Body '{"properties":{"displayName":"P1"}}' -RequireIfNoneMatch
                $res.Status | Should -Be 202
                $res.AsyncOperation | Should -BeExactly 'https://management.azure.com/ops/1'
                $res.Delay.Delta.TotalSeconds | Should -Be 2
                $handler.Method | Should -BeExactly 'PUT'
                $handler.IfNoneMatch | Should -BeExactly '*'
                $handler.HasContent | Should -BeTrue

                $handler.AsyncHeader = $null
                $handler.LocationHeader = 'https://management.azure.com/ops/2'
                $resLoc = Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $uri -Token $token -Headers @{ 'If-None-Match' = '*' } -Body '{"properties":{"displayName":"P1"}}' -RequireIfNoneMatch
                $resLoc.AsyncOperation | Should -BeExactly 'https://management.azure.com/ops/2'
                $handler.ResponseCode = 502
                $handler.ResponseBody = 'not-json-SyntheticSecret'
                $bad = Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $uri -Token $token -Headers @{ 'If-None-Match' = '*' } -Body '{}' -RequireIfNoneMatch
                $bad.Status | Should -Be 502
                $bad.ContainsKey('ArmErrorCode') | Should -BeFalse
                ($bad | ConvertTo-Json) | Should -Not -Match 'SyntheticSecret'
                foreach ($codeJson in '"SyntheticSecretErrorCode"','"internalservererror"','"InternalServerError\u200B"','["InternalServerError"]','null') {
                    $handler.ResponseBody = '{"error":{"code":' + $codeJson + ',"message":"SyntheticSecret"}}'
                    $unknown = Invoke-ArmGuardedHttp -Client $client -Method 'PUT' -Address $uri -Token $token -Headers @{ 'If-None-Match' = '*' } -Body '{}' -RequireIfNoneMatch
                    $unknown.Status | Should -Be 502
                    $unknown.ArmErrorCode | Should -BeExactly 'UNKNOWN_ARM_ERROR'
                    ($unknown | ConvertTo-Json) | Should -Not -Match 'SyntheticSecret'
                }
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
    }
}

Describe 'M4-5 Entra configuration and user create safety' {
    BeforeEach {
        $script:src = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:dst = $src.Replace('11111111','22222222').Replace('source-demo','target-demo')
        $script:requests = [Collections.Generic.List[hashtable]]::new()
        $tenant = '33333333-3333-3333-3333-333333333333'
        $script:policies = @{
            Source = @{ id="$src/identityProviders/Aad"; name='Aad'; type='Microsoft.ApiManagement/service/identityProviders'; properties=@{ type='aad'; authority='login.microsoftonline.com'; clientId='44444444-4444-4444-4444-444444444444'; clientLibrary='ADAL'; allowedTenants=@($tenant) } }
            Target = @{ id="$dst/identityProviders/Aad"; name='Aad'; type='Microsoft.ApiManagement/service/identityProviders'; properties=@{ type='aad'; authority='login.microsoftonline.com'; clientId='55555555-5555-5555-5555-555555555555'; clientLibrary='MSAL-2'; allowedTenants=@($tenant); signinTenant=$tenant; clientSecret='SyntheticSecretMustNotLeak' } }
        }
        $script:statusOverride = $null
        $script:props = @{ email='synthetic@example.invalid'; firstName='Sample'; lastName='User'; state='active'; identities=@(@{ provider='Aad'; id='SyntheticOpaqueId' }) }
        $script:writeArgs = @{ SourceResourceId=$src; TargetResourceId=$dst; ResourceType='User'; Identifiers=@{userId='u1'}; PlanItem=@{Approved=$true;PreflightVerified=$true;Decision='APPROVE_EXECUTION_ADDITIVE_ONLY';Action='Create';ResourceType='User';TargetArmId="$dst/users/u1"}; Properties=$props; Overrides=@{MaxRetries=0} }
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('', 'SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Invoke-ArmGuardedHttp {
            $script:requests.Add(@{ Method=$Method; Address=$Address.ToString(); Body=$Body; Headers=$Headers })
            if ($Method -ceq 'PUT') { return @{ Status=201; Body='{}' } }
            if ($script:statusOverride) { return @{ Status=$script:statusOverride; Body='{}' } }
            $role = if ($Address.AbsolutePath -match '/source-demo/') { 'Source' } else { 'Target' }
            return @{ Status=200; Body=($script:policies[$role] | ConvertTo-Json -Depth 10 -Compress) }
        }
    }

    It 'checks only pinned singleton GET routes on each side before a user PUT with unchanged identity' {
        $result = Invoke-ApimTargetCreate @writeArgs
        $result.Status | Should -BeExactly CREATED
        $requests.Count | Should -Be 3
        @($requests.Method) | Should -BeExactly @('GET','GET','PUT')
        $requests[0].Address | Should -BeExactly "https://management.azure.com$src/identityProviders/aad?api-version=2024-05-01"
        $requests[1].Address | Should -BeExactly "https://management.azure.com$dst/identityProviders/aad?api-version=2024-05-01"
        $requests[2].Address | Should -BeExactly "https://management.azure.com$dst/users/u1?notify=false&api-version=2024-05-01"
        $requests[2].Headers['If-None-Match'] | Should -BeExactly '*'
        ($requests[2].Body | ConvertFrom-Json).properties.identities[0].id | Should -BeExactly 'SyntheticOpaqueId'
        ($result | ConvertTo-Json) | Should -Not -Match 'Synthetic|33333333|44444444|55555555'
        $requests[2].Body | Should -Not -Match 'SyntheticSecretMustNotLeak|33333333|55555555'
    }

    It 'allows a domain tenant label when both sides use the identical label' {
        foreach ($role in 'Source','Target') {
            $policies[$role].properties.allowedTenants = @('tenant.example.invalid')
            $policies[$role].properties.signinTenant = 'TENANT.EXAMPLE.INVALID'
        }
        (Invoke-ApimTargetCreate @writeArgs).Status | Should -BeExactly CREATED
    }

    It 'does not extend inventory discovery or provider write/secret routes' {
        $d = $null
        $argsRead = @{ SourceResourceId=$src; TargetResourceId=$dst; Role='Target'; ResourceType='AadIdentityProvider'; Data=[ref]$d }
        (Invoke-ApimInventoryRead @argsRead).Code | Should -Be UNVERIFIED_OPERATION
        (Invoke-ApimInventoryRead @argsRead -Operation Preflight -Identifiers @{extra='aad'}).Code | Should -Be INVALID_INPUT
        $argsRead.ResourceType = 'User'
        (Invoke-ApimInventoryRead @argsRead -Operation Preflight).Code | Should -Be UNVERIFIED_OPERATION
        $argsRead.ResourceType = 'AadIdentityProvider'
        (Invoke-ApimInventoryRead @argsRead -Operation Preflight).Status | Should -Be COMPLETE
        $requests.Count | Should -Be 1
        $requests[0].Method | Should -BeExactly GET
    }

    It 'blocks destructive or unknown user states and malformed or unsupported identities before any transport' {
        (Get-ApimUserCreateBlockCode -SourceResourceId $src -TargetResourceId $dst -Properties $null) | Should -BeExactly INVALID_USER_IDENTITY
        foreach ($state in 'deleted','DELETED','unknown',42,$null) {
            $props.state = $state
            (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly UNSAFE_USER_STATE
        }
        $props.state = 'active'
        foreach ($invalid in @(
            @{ identities = $null }, @{ identities = 'Aad' }, @{ identities = @('Aad') },
            @{ identities = @(@{provider='Aad';id=42}) }, @{ identities = @(@{provider='Aad';id=''}) },
            @{ identities = @(@{provider='Aad';id='opaque';extra='bad'}) },
            @{ identities = @(@{provider='Aad';id='opaque'},@{provider='aad';id='other'}) }
        )) {
            $props.identities = $invalid.identities
            (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly INVALID_USER_IDENTITY
        }
        $props.identities = @(@{provider='AadB2C';id='opaque'})
        (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly IDENTITY_PROVIDER_UNSUPPORTED
        $requests.Count | Should -Be 0
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }

    It 'allows Basic or absent identities and only the safe existing user states without provider reads' {
        foreach ($state in 'active','blocked','pending') {
            $props.state = $state
            $props.identities = @(@{provider='Basic';id='opaque'})
            (Invoke-ApimTargetCreate @writeArgs).Status | Should -BeExactly CREATED
        }
        $props.Remove('identities')
        (Invoke-ApimTargetCreate @writeArgs).Status | Should -BeExactly CREATED
        $props.identities = @()
        (Invoke-ApimTargetCreate @writeArgs).Status | Should -BeExactly CREATED
        @($requests | Where-Object Method -NE 'PUT').Count | Should -Be 0
    }

    It 'blocks absent, denied, throttled or failed provider GET before any PUT' {
        foreach ($code in 401,403,404,429,502) {
            $script:statusOverride = $code
            $result = Invoke-ApimTargetCreate @writeArgs
            $result.Status | Should -BeExactly BLOCKED
            $result.Code | Should -BeExactly IDENTITY_PROVIDER_UNVERIFIED
        }
        $requests.Count | Should -Be 5
        @($requests | Where-Object Method -NE 'GET').Count | Should -Be 0
    }

    It 'rejects provider metadata that is incomplete, mismatched or ambiguous before PUT' {
        $original = $policies.Target | ConvertTo-Json -Depth 10 -Compress
        foreach ($case in @(
            @{ field='id'; value="$src/identityProviders/Aad"; outer=$true },
            @{ field='name'; value='Google'; outer=$true },
            @{ field='type'; value='Microsoft.ApiManagement/service/authorizationProviders'; outer=$true },
            @{ field='properties'; value='invalid'; outer=$true },
            @{ field='type'; value='aadB2C'; outer=$false },
            @{ field='clientId'; value='invalid'; outer=$false },
            @{ field='clientId'; value='00000000-0000-0000-0000-000000000000'; outer=$false },
            @{ field='authority'; value='https://login.microsoftonline.com'; outer=$false },
            @{ field='clientLibrary'; value='ADAL'; outer=$false },
            @{ field='allowedTenants'; value=@(); outer=$false },
            @{ field='allowedTenants'; value=@('common'); outer=$false },
            @{ field='allowedTenants'; value=@(42); outer=$false },
            @{ field='allowedTenants'; value=@('00000000-0000-0000-0000-000000000000'); outer=$false },
            @{ field='allowedTenants'; value=@('a.example.invalid','b.example.invalid'); outer=$false },
            @{ field='signinTenant'; value='different.example.invalid'; outer=$false },
            @{ field='signinTenant'; value=42; outer=$false }
        )) {
            $policies.Target = ConvertFrom-Json $original -AsHashtable
            if ($case.outer) { $policies.Target[$case.field] = $case.value } else { $policies.Target.properties[$case.field] = $case.value }
            (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly IDENTITY_PROVIDER_UNVERIFIED
        }
        $policies.Target = ConvertFrom-Json $original -AsHashtable
        $policies.Target.properties.allowedTenants = @('66666666-6666-6666-6666-666666666666')
        $policies.Target.properties.signinTenant = $policies.Target.properties.allowedTenants[0]
        (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly IDENTITY_PROVIDER_MISMATCH
        $policies.Target = ConvertFrom-Json $original -AsHashtable
        $policies.Target.properties.authority = 'login.windows.net'
        (Invoke-ApimTargetCreate @writeArgs).Code | Should -BeExactly IDENTITY_PROVIDER_MISMATCH
        @($requests | Where-Object Method -NE 'GET').Count | Should -Be 0
    }

    It 'fails closed on an unexpected provider read exception' {
        Mock -ModuleName Arm-Client Invoke-ApimInventoryRead { throw 'SyntheticPrivateCanary' }
        $result = Invoke-ApimTargetCreate @writeArgs
        $result.Code | Should -BeExactly IDENTITY_PROVIDER_UNVERIFIED
        ($result | ConvertTo-Json) | Should -Not -Match 'SyntheticPrivateCanary'
        $requests.Count | Should -Be 0
    }
}

Describe 'M4-5.3 run-owned read transport' {
    BeforeEach {
        $src = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $dst = $src.Replace('11111111','22222222').Replace('source-demo','target-demo')
        $data = $null
        $script:read = @{SourceResourceId=$src;TargetResourceId=$dst;Role='Source';ResourceType='User';Data=[ref]$data;Overrides=@{MaxRetries=0}}
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('','SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=200;Body='{"value":[]}'} }
    }

    It 'reuses a single guarded client across the two roles, with fresh request tokens' {
        $session = Get-ApimInventoryReadSession -Overrides $read.Overrides
        $read.ReadSession = $session
        try {
            foreach ($role in 'Source','Target','Source') {
                $read.Role = $role
                (Invoke-ApimInventoryRead @read).Status | Should -BeExactly COMPLETE
                $data.Count | Should -Be 0
            }
            Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 3 -Exactly -ParameterFilter { [object]::ReferenceEquals($Client,$session) }
            Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 3 -Exactly
        } finally { $session.Dispose() }
    }

    It 'blocks all later collections after terminal throttling without additional token or HTTP acquisition' {
        $session = Get-ApimInventoryReadSession -Overrides $read.Overrides
        $read.ReadSession = $session
        Mock -ModuleName Arm-Client Invoke-ArmPage { @{Status=429;Delay=[Net.Http.Headers.RetryConditionHeaderValue]::Parse('120')} }
        try {
            (Invoke-ApimInventoryRead @read).Code | Should -BeExactly RETRY_EXHAUSTED
            $read.Role = 'Target'
            $data = 'stale'
            (Invoke-ApimInventoryRead @read).Code | Should -BeExactly RETRY_EXHAUSTED
            $data | Should -BeNullOrEmpty
            Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 1 -Exactly
            Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 1 -Exactly
        } finally { $session.Dispose() }
    }

    It 'refuses arbitrary injected HTTP clients at the module boundary' {
        $client = [Net.Http.HttpClient]::new()
        $read.ReadSession = $client
        try {
            (Invoke-ApimInventoryRead @read).Code | Should -BeExactly INVALID_INPUT
            Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
            Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 0 -Exactly
        } finally { $client.Dispose() }
    }

    It 'resumes later collections only after a retry succeeds' {
        $read.Overrides.MaxRetries = 1
        $session = Get-ApimInventoryReadSession -Overrides $read.Overrides
        $read.ReadSession = $session
        $script:pageCalls = 0
        Mock -ModuleName Arm-Client Start-Sleep {}
        Mock -ModuleName Arm-Client Invoke-ArmPage {
            $script:pageCalls++
            if ($script:pageCalls -eq 1) { return @{Status=429;Delay=[Net.Http.Headers.RetryConditionHeaderValue]::Parse('2')} }
            return @{Status=200;Body='{"value":[]}'}
        }
        try {
            (Invoke-ApimInventoryRead @read).Status | Should -BeExactly COMPLETE
            $read.Role = 'Target'
            (Invoke-ApimInventoryRead @read).Status | Should -BeExactly COMPLETE
            Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
            Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 3 -Exactly
        } finally { $session.Dispose() }
    }

    It 'refuses a reused session with different timeout settings' {
        $session = Get-ApimInventoryReadSession -Overrides @{RequestTimeoutSeconds=10}
        $read.ReadSession = $session
        try {
            (Invoke-ApimInventoryRead @read).Code | Should -BeExactly INVALID_INPUT
            Should -Invoke Invoke-ArmPage -ModuleName Arm-Client -Times 0 -Exactly
            Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
        } finally { $session.Dispose() }
    }
}

Describe 'M4-5.3.3 bounded singleton reads' {
    BeforeAll {
        if (-not ('SyntheticDetailPair' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
public sealed class SyntheticDetailPair : HttpMessageHandler {
    public int[] Codes = {200,200,200};
    public int Calls, Active, Peak, FirstFinished;
    public bool HoldFirst;
    public int HoldUntil;
    readonly TaskCompletionSource<bool> sibling = new(TaskCreationOptions.RunContinuationsAsynchronously);
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) {
        int n = Interlocked.Increment(ref Calls);
        int active = Interlocked.Increment(ref Active);
        Peak = Math.Max(Peak,active);
        try {
            if (request.Method != HttpMethod.Get || request.Content != null ||
                request.RequestUri.Host != "management.azure.com" || request.Headers.Authorization.Scheme != "Bearer")
                throw new InvalidOperationException();
            if (HoldUntil > 0) {
                if (n == HoldUntil) sibling.TrySetResult(true);
                await sibling.Task.WaitAsync(TimeSpan.FromSeconds(5),ct).ConfigureAwait(false);
            }
            if (HoldFirst && n==1) await sibling.Task.WaitAsync(TimeSpan.FromSeconds(5),ct).ConfigureAwait(false);
            Interlocked.CompareExchange(ref FirstFinished,n,0);
            if (Codes[n-1]==0) throw new HttpRequestException("SyntheticFailure");
            var reply = new HttpResponseMessage((HttpStatusCode)Codes[n-1]);
            reply.Headers.RetryAfter = new System.Net.Http.Headers.RetryConditionHeaderValue(TimeSpan.FromSeconds(2));
            reply.Content = new StringContent("{\"name\":\"" + request.RequestUri.Segments[^1] + "\"}");
            return reply;
        } finally { Interlocked.Decrement(ref Active); if(n==2) sibling.TrySetResult(true); }
    }
}
'@
        }
    }
    BeforeEach {
        $script:handler = [SyntheticDetailPair]::new()
        Mock -ModuleName Arm-Client Get-ArmHandler { $script:handler }
        Mock -ModuleName Arm-Client Get-ApimReadToken { [Net.NetworkCredential]::new('','SyntheticToken').SecurePassword }
        Mock -ModuleName Arm-Client Start-Sleep {}
        $src = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo'
        $script:records = 'stale'
        $script:pairRead = @{SourceResourceId=$src;TargetResourceId=$src.Replace('source-demo','target-demo');Role='Source'
            ResourceType='User';Operation='Detail';Identifiers=@{userId='one'};SecondIdentifiers=@{userId='two'}
            ReadSession=(Get-ApimInventoryReadSession);Data=[ref]$script:records;Overrides=@{MaxDetailConcurrency=2}}
    }
    AfterEach { $pairRead.ReadSession.Dispose() }

    It 'overlaps two GETs, drains and preserves input order' {
        $handler.HoldFirst = $true
        (Invoke-ApimInventoryRead @pairRead).Status | Should -Be COMPLETE
        $records.name | Should -BeExactly @('one','two')
        $handler.Peak | Should -Be 2
        $handler.FirstFinished | Should -Be 2
        $handler.Active | Should -Be 0
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Exactly -Times 1
    }
    It 'reads up to eight validated siblings and drains a throttled batch without publication' {
        $pairRead.AdditionalIdentifiers = @('three','four','five','six','seven','eight' | ForEach-Object { @{userId=$_} })
        $handler.Codes = @(200,200,200,200,200,200,200,200)
        $handler.HoldUntil = 8
        (Invoke-ApimInventoryRead @pairRead -Overrides @{MaxDetailConcurrency=8}).Status | Should -Be COMPLETE
        $records.name | Should -BeExactly @('one','two','three','four','five','six','seven','eight')
        $handler.Active | Should -Be 0
        $handler.Calls | Should -Be 8
        $handler.Peak | Should -Be 8
        $handler.HoldUntil = 0
        (Invoke-ApimInventoryRead @pairRead -Overrides @{MaxDetailConcurrency=4}).Code | Should -Be INVALID_INPUT
        $handler.Calls | Should -Be 8
        $handler.Codes = @(200,200,200,200,200,200,200,200,200,429,403,200,200,200,200,200)
        (Invoke-ApimInventoryRead @pairRead -Overrides @{MaxDetailConcurrency=8}).Code | Should -Be RETRY_EXHAUSTED
        $pairRead.ReadSession.ThrottleBlocked | Should -BeTrue
        $handler.Active | Should -Be 0
        $records | Should -BeNullOrEmpty
        $handler.Calls | Should -Be 16
    }
    It 'rejects serial limits, discovery, duplicate or unsafe sibling bindings before auth' {
        (Invoke-ApimInventoryRead @pairRead -Overrides @{MaxDetailConcurrency=1}).Code | Should -Be INVALID_INPUT
        $pairRead.Operation = 'Discovery'
        $pairRead.Identifiers = @{}
        (Invoke-ApimInventoryRead @pairRead).Code | Should -Be INVALID_INPUT
        $pairRead.Operation = 'Detail'
        $pairRead.Identifiers = @{userId='one'}
        foreach ($id in 'one','../other') {
            $pairRead.SecondIdentifiers.userId = $id
            (Invoke-ApimInventoryRead @pairRead).Code | Should -Be INVALID_INPUT
        }
        Should -Invoke Get-ApimReadToken -ModuleName Arm-Client -Times 0 -Exactly
    }
    It 'retries only the throttled sibling after waiting and draining' {
        $handler.Codes = @(200,429,200)
        (Invoke-ApimInventoryRead @pairRead).Status | Should -Be COMPLETE
        $records.name | Should -BeExactly @('one','two')
        Should -Invoke Start-Sleep -ModuleName Arm-Client -Times 1 -Exactly -ParameterFilter { $Seconds -eq 2 }
        $handler.Calls | Should -Be 3
        $pairRead.ReadSession.ThrottleBlocked | Should -BeFalse
    }
    It 'drains and publishes no partial detail pair for <Case>' -ForEach @(
        @{Case='fault';Codes=@(0,200);Expected='TRANSPORT_FAILED';Blocked=$false}
        @{Case='fault and throttle';Codes=@(0,429);Expected='TRANSPORT_FAILED';Blocked=$true}
        @{Case='two denials';Codes=@(403,403);Expected='ACCESS_DENIED';Blocked=$false}
        @{Case='dual failure';Codes=@(403,429);Expected='RETRY_EXHAUSTED';Blocked=$true}
        @{Case='one throttle';Codes=@(429,200);Expected='RETRY_EXHAUSTED';Blocked=$true}
    ) {
        $handler.Codes = $Codes
        (Invoke-ApimInventoryRead @pairRead -Overrides @{MaxRetries=0;MaxDetailConcurrency=2}).Code | Should -BeExactly $Expected
        $handler.Active | Should -Be 0
        $handler.Calls | Should -Be 2
        $records | Should -BeNullOrEmpty
        $pairRead.ReadSession.ThrottleBlocked | Should -Be $Blocked
    }
}
