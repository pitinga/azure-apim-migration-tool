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

    It 'suppresses CLI error text' {
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess { throw 'SyntheticCanary' }
        { Get-ApimReadToken $one $one } | Should -Throw -ExpectedMessage 'AUTHENTICATION_FAILED'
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
