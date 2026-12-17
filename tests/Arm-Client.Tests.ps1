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
    protected override System.Threading.Tasks.Task<System.Net.Http.HttpResponseMessage> SendAsync(
        System.Net.Http.HttpRequestMessage request, System.Threading.CancellationToken cancellationToken) {
        Method = request.Method.Method;
        Address = request.RequestUri.AbsoluteUri;
        Scheme = request.Headers.Authorization.Scheme;
        return System.Threading.Tasks.Task.FromResult(new System.Net.Http.HttpResponseMessage(System.Net.HttpStatusCode.OK) {
            Content = new System.Net.Http.StringContent("{}")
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
                $reply = Invoke-ArmPage -Client $client -Address 'https://example.invalid/collection' -Token $token
                $reply.Status | Should -Be 200
                $handler.Method | Should -BeExactly 'GET'
                $handler.Scheme | Should -BeExactly 'Bearer'
                $handler.Address | Should -BeExactly 'https://example.invalid/collection'
            } finally {
                $client.Dispose()
                $token.Dispose()
            }
        }
    }
}
