#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Azure-Authentication.psm1" -Force
}
Describe 'Explicit subscription credentials' {
    BeforeEach {
        $script:one = [guid]::NewGuid()
        $script:two = [guid]::NewGuid()
        $script:tenant = [guid]::NewGuid()
        $script:record = @{
            tenant = $tenant.ToString()
            subscription = $one.ToString()
            accessToken = 'SyntheticCanary'
            tokenType = 'Bearer'
            expires_on = [DateTimeOffset]::UtcNow.AddMinutes(5).ToUnixTimeSeconds()
        }
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            $script:record.subscription = $Subscription.ToString()
            $script:record | ConvertTo-Json
        }
    }

    It 'returns a protected credential and binds both subscriptions' {
        $token = Get-ApimReadToken $one $two
        $token | Should -BeOfType [securestring]
        $token.Dispose()
        Should -Invoke Invoke-AzTokenProcess -ModuleName Azure-Authentication -Exactly -Times 2 -ParameterFilter {
            $Audience.ToString().TrimEnd('/') -eq 'https://management.azure.com' -and $Subscription -in $one,$two
        }
    }

    It 'only acquires once for one subscription' {
        (Get-ApimReadToken $one $one).Dispose()
        Should -Invoke Invoke-AzTokenProcess -ModuleName Azure-Authentication -Exactly -Times 1
    }

    It 'rejects cross-tenant pairs' {
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            $script:record.subscription = $Subscription.ToString()
            $script:record.tenant = [guid]::NewGuid().ToString()
            $script:record | ConvertTo-Json
        }
        { Get-ApimReadToken $one $two } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
    }

    It 'rejects malformed, expired, wrong subscription or missing tenant tokens' {
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { $script:invalid | ConvertTo-Json }
        foreach ($key in 'tenant','subscription','accessToken','tokenType','expires_on') {
            $script:invalid = $record.Clone()
            $script:invalid[$key] = switch ($key) {
                'expires_on' { 1 }
                'accessToken' { "SyntheticCanary`r`n" }
                'subscription' { $two.ToString() }
                default { '' }
            }
            { Get-ApimReadToken $one $one } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
        }
    }

    It 'rejects ignorable characters in <_>' -ForEach 'tokenType','subscription','tenant' {
        $record[$_] += [char]0
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { $script:record | ConvertTo-Json }
        { Get-ApimReadToken $one $one } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
    }

    It 'rejects a second differently cased token field' {
        $script:json = ($record | ConvertTo-Json -Compress).Insert(1,'"AccessToken":"other",')
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { $script:json }
        { Get-ApimReadToken $one $one } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
    }

    It 'suppresses CLI error text' {
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { throw 'SyntheticCanary' }
        { Get-ApimReadToken $one $one } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
    }

    It 'reuses fresh cached tokens within a run, refreshes near expiry, and disposes safely' {
        $cache = @{}
        $t1 = Get-ApimReadToken -Subscription $one -PeerSubscription $two -TokenCache $cache
        $t2 = Get-ApimReadToken -Subscription $two -PeerSubscription $one -TokenCache $cache
        $t1.Dispose()
        $t2.Dispose()
        Should -Invoke Invoke-AzTokenProcess -ModuleName Azure-Authentication -Exactly -Times 2

        $cache[$one.ToString('D')].ExpiresOn = [DateTimeOffset]::UtcNow.AddSeconds(60).ToUnixTimeSeconds()
        $t3 = Get-ApimReadToken -Subscription $one -PeerSubscription $one -TokenCache $cache
        $t3.Dispose()
        Should -Invoke Invoke-AzTokenProcess -ModuleName Azure-Authentication -Exactly -Times 3

        Clear-ApimTokenCache -TokenCache $cache
        $cache.Count | Should -Be 0
        Clear-ApimTokenCache -TokenCache $null
    }
}

Describe 'CLI response shape' {
    It 'rejects arrays, duplicate fields and non-string subscriptions' {
        $id = [guid]::NewGuid()
        $json = @{subscription="$id"; tenant="$id"; tokenType='Bearer'; accessToken='SyntheticToken'; expires_on=4102444800} | ConvertTo-Json -Compress
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { $script:body }
        foreach ($script:body in @("[$json]", ('{"subscription":"wrong",'+$json.Substring(1)), $json.Replace(('"' + $id + '"'),'true'))) {
            { Get-ApimReadToken $id $id } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
        }
    }
}

Describe 'Synthetic Azure CLI process on Linux' -Skip:(-not $IsLinux) {
    BeforeEach {
        $script:originalPath = $env:PATH
        $script:stub = Join-Path $TestDrive 'az'
        $script:id = [guid]::NewGuid()
        $env:PATH = $TestDrive
    }
    AfterEach { $env:PATH = $script:originalPath }

    It 'executes only the expected account token arguments and captures stderr' {
        $body = @'
#!/bin/sh
[ "$#" = 9 ] || exit 11
[ "$*" = "account get-access-token --subscription SUB_ID --resource https://management.azure.com/ --output json --only-show-errors" ] || exit 12
[ "$AZURE_CORE_COLLECT_TELEMETRY" = false ] || exit 13
echo SyntheticCanary >&2
echo '{"tenant":"SUB_ID","subscription":"SUB_ID","accessToken":"SyntheticToken","tokenType":"Bearer","expires_on":4102444800}'
'@
        [IO.File]::WriteAllText($stub,$body.Replace('SUB_ID',$id.ToString()))
        [IO.File]::SetUnixFileMode($stub,[IO.UnixFileMode]448)
        $credential = Get-ApimReadToken $id $id
        $credential | Should -BeOfType [securestring]
        $credential.Dispose()
    }

    It 'stops on CLI <_> without forwarding output' -ForEach 'failure','timeout','malformed' {
        $command = switch ($_) {
            failure { 'echo SyntheticCanary >&2; exit 2' }
            timeout { 'exec /bin/sleep 3' }
            malformed { 'echo SyntheticCanary' }
        }
        [IO.File]::WriteAllText($stub,"#!/bin/sh`n$command`n")
        [IO.File]::SetUnixFileMode($stub,[IO.UnixFileMode]448)
        { Get-ApimReadToken $id $id -Overrides @{RequestTimeoutSeconds=1} } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
    }
}
