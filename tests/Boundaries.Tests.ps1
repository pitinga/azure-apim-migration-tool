#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Anonymization','Private-Storage','Azure-Authentication','Arm-Client','Capabilities','Inventory-APIm') {
        Import-Module "$PSScriptRoot/../src/modules/$module.psm1" -Force -ErrorAction Stop
    }
}

Describe 'Diagnostic schema' {
    BeforeEach { $script:diagnosticContext = @{Settings=Get-ApimConfiguration;Map=@{}} }

    It 'rejects non-dictionaries and non-string keys' {
        { ConvertTo-ApimDiagnostic 'event' $script:diagnosticContext } | Should -Throw -ExpectedMessage 'Expected event dictionary.'
        { ConvertTo-ApimDiagnostic @{1='event'} $script:diagnosticContext } | Should -Throw -ExpectedMessage 'Invalid field.'
    }

    It 'rejects a substituted field and contradictory success' {
        $record = @{Event='INVENTORY_FINISHED';Other='COMPLETE'}
        { ConvertTo-ApimDiagnostic $record $script:diagnosticContext } | Should -Throw -ExpectedMessage 'Missing field.'
        $record = @{Event='INVENTORY_FINISHED';Status='COMPLETE';Code='ACCESS_DENIED'}
        { ConvertTo-ApimDiagnostic $record $script:diagnosticContext } | Should -Throw -ExpectedMessage 'Contradictory status.'
    }

    It 'stops immediately when the alias generator returns invalid data' {
        InModuleScope Anonymization {
            Mock Get-RandomAlias { 'invalid' }
            $state = @{Map=@{}}
            { Resolve-ResourceAlias $state 'demo' } | Should -Throw -ExpectedMessage 'Alias allocation failed.'
            Should -Invoke Get-RandomAlias -Times 1 -Exactly
            $state.Map.Count | Should -Be 0
        }
    }
}

Describe 'Private storage boundaries' {
    It 'rejects missing files and directories' {
        $path = Join-Path $TestDrive 'absent'
        { Assert-ApimPrivateAccess ([IO.FileInfo]::new($path)) } | Should -Throw -ExpectedMessage 'Missing or linked output.'
        { Assert-ApimPrivateDirectory $path } | Should -Throw -ExpectedMessage 'Missing private directory.'
    }

    It 'closes the stream before reporting failed private access' {
        Mock -ModuleName Private-Storage Assert-ApimPrivateAccess { throw 'SyntheticCanary' }
        $path = Join-Path $TestDrive 'empty'
        { Open-ApimPrivateWriter $path } | Should -Throw -ExpectedMessage 'Private file unavailable.'
        $file = [IO.File]::Open($path,'Open','Read','None')
        try { $file.Length | Should -Be 0 } finally { $file.Dispose() }
    }

    It 'uses native identity and ACLs only where supported' {
        InModuleScope Private-Storage -Parameters @{Folder=[IO.DirectoryInfo]::new($TestDrive)} {
            param($Folder)
            if ($IsWindows) {
                Get-WindowsOwnerId | Should -Match '^S-'
                Get-WindowsAccessList $Folder | Should -Not -BeNullOrEmpty
                Test-WindowsElevated | Should -BeOfType [bool]
                $child = $Folder.CreateSubdirectory('native-acl')
                $original = Get-WindowsAccessList $child
                $acl = Get-WindowsAccessList $child
                try {
                    $owner = [Security.Principal.SecurityIdentifier]::new((Get-WindowsOwnerId))
                    $acl.SetOwner($owner)
                    $acl.SetAccessRuleProtection($true,$false)
                    $allow = [Security.AccessControl.FileSystemAccessRule]::new($owner,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
                    $acl.AddAccessRule($allow)
                    [IO.FileSystemAclExtensions]::SetAccessControl($child,$acl)
                    { Assert-ApimPrivateAccess $child } | Should -Not -Throw
                    $everyone = [Security.Principal.SecurityIdentifier]::new('S-1-1-0')
                    $foreign = [Security.AccessControl.FileSystemAccessRule]::new($everyone,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow')
                    $acl.AddAccessRule($foreign)
                    [IO.FileSystemAclExtensions]::SetAccessControl($child,$acl)
                    { Assert-ApimPrivateAccess $child } | Should -Throw -ExpectedMessage 'Private permissions required.'
                    $nested = $child.CreateSubdirectory('inherited')
                    { Assert-ApimPrivateAccess $nested } | Should -Throw -ExpectedMessage 'Private permissions required.'
                } finally {
                    [IO.FileSystemAclExtensions]::SetAccessControl($child,$original)
                }
            } else {
                ({ Get-WindowsOwnerId } | Should -Throw -PassThru).Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
                ({ Test-WindowsElevated } | Should -Throw -PassThru).Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
                ({ Get-WindowsAccessList $Folder } | Should -Throw -PassThru).Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
            }
        }
    }

    It 'accepts only trusted grants and the current owner' {
        InModuleScope Private-Storage -Parameters @{Folder=[IO.DirectoryInfo]::new($TestDrive)} {
            param($Folder)
            $Folder.Exists | Should -BeTrue
            Mock Test-WindowsStorage { $true }
            Mock Get-WindowsOwnerId { 'owner' }
            Mock Test-WindowsElevated { $false }
            $script:acl = [pscustomobject]@{Owner='owner';Rules=@()}
            $script:acl | Add-Member ScriptMethod GetOwner { @{Value=$this.Owner} }
            $script:acl | Add-Member ScriptMethod GetAccessRules {
                param($explicit,$inherited,$type)
                if (-not ($explicit -and $inherited) -or $type -ne [Security.Principal.SecurityIdentifier]) { throw 'Invalid query' }
                $this.Rules
            }
            Mock Get-WindowsAccessList { $script:acl }
            foreach ($id in 'owner','S-1-5-18','S-1-5-32-544') {
                $script:acl.Rules += @{AccessControlType='Allow';IdentityReference=@{Value=$id}}
            }
            { Assert-ApimPrivateAccess $Folder } | Should -Not -Throw
            $script:acl.Owner = 'S-1-5-32-544'
            { Assert-ApimPrivateAccess $Folder } | Should -Throw -ExpectedMessage 'Unexpected owner.'
            Mock Test-WindowsElevated { $true }
            { Assert-ApimPrivateAccess $Folder } | Should -Not -Throw
            $script:acl.Owner = 'owner'
            Mock Test-WindowsElevated { $false }
            $script:acl.Rules += @{AccessControlType='Allow';IdentityReference=@{Value='other'}}
            { Assert-ApimPrivateAccess $Folder } | Should -Throw -ExpectedMessage 'Private permissions required.'
            $script:acl.Owner = 'other'
            { Assert-ApimPrivateAccess $Folder } | Should -Throw -ExpectedMessage 'Unexpected owner.'
        }
    }
}

Describe 'Offline CLI and HTTP boundaries' {
    It 'quotes Windows batch paths and rejects shell expansion' {
        InModuleScope Azure-Authentication {
            $id = [guid]::NewGuid()
            $audience = [uri](Get-ApimConfiguration).ArmEndpoint
            $info = Get-CliStartInfo 'C:\Demo CLI\az.cmd' $id $audience $true
            [IO.Path]::GetFileName($info.FileName) | Should -Be 'cmd.exe'
            $info.UseShellExecute | Should -BeFalse
            $info.Arguments | Should -BeExactly ('/d /v:off /s /c ""C:\Demo CLI\az.cmd" account get-access-token --subscription ' + $id + ' --resource https://management.azure.com/ --output json --only-show-errors"')
            { Get-CliStartInfo 'C:\%demo%\az.bat' $id $audience $true } | Should -Throw -ExpectedMessage 'Unsafe launcher.'
        }
    }

    It 'disposes an unavailable CLI without reading process output' {
        InModuleScope Azure-Authentication {
            Mock Get-Command { @{Source='stub.exe'} } -ParameterFilter { $Name -eq 'az' }
            $script:stubProcess = [pscustomobject]@{StartInfo=$null;Closed=$false}
            $script:stubProcess | Add-Member ScriptMethod Start { $false }
            $script:stubProcess | Add-Member ScriptMethod Dispose { $this.Closed=$true }
            Mock Get-CliProcess { $script:stubProcess }
            { Invoke-AzTokenProcess ([guid]::NewGuid()) 1 (Get-ApimConfiguration).ArmEndpoint } | Should -Throw -ExpectedMessage 'CLI unavailable.'
            $script:stubProcess.Closed | Should -BeTrue
        }
    }

    It 'rejects empty subscription and tenant identifiers' {
        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            @{subscription="$Subscription";tenant=[guid]::Empty.ToString();tokenType='Bearer';accessToken='SyntheticToken';expires_on=4102444800} | ConvertTo-Json
        }
        $id = [guid]::NewGuid()
        { Get-ApimReadToken $id ([guid]::Empty) } | Should -Throw -ExpectedMessage AUTHENTICATION_FAILED
        Should -Invoke Invoke-AzTokenProcess -ModuleName Azure-Authentication -Times 0 -Exactly
        { Get-ApimReadToken $id $id } | Should -Throw -ExpectedMessage AUTHENTICATION_FAILED
    }

    It 'rejects empty pagination values and collections in singleton responses' {
        InModuleScope Arm-Client {
            Test-PageAddress 'base?api-version=v&skip=' 'base' 'v' | Should -BeFalse
            { ConvertFrom-ArmPage '{"value":[]}' Singleton @{Items='value';Continuation='nextLink'} } | Should -Throw -ExpectedMessage 'Unexpected singleton.'
        }
    }

    It 'reads Retry-After from a throttled HTTP response' {
        InModuleScope Arm-Client {
            $client = [pscustomobject]@{}
            $client | Add-Member ScriptMethod SendAsync {
                $response = [Net.Http.HttpResponseMessage]::new(429)
                $response.Headers.Add('Retry-After','3')
                [Threading.Tasks.Task]::FromResult($response)
            }
            $token = [Net.NetworkCredential]::new('','SyntheticToken').SecurePassword
            try {
                $page = Invoke-ArmPage $client (Get-ApimConfiguration).ArmEndpoint $token
                $page.Status | Should -Be 429
                $page.Delay.Delta.TotalSeconds | Should -Be 3
            } finally { $token.Dispose() }
        }
    }
}

Describe 'Incomplete evidence and malformed inventory inputs' {
    It 'never treats an absent summary as an empty collection' {
        InModuleScope Capabilities {
            $summary = Get-CollectionEvidence @{Collections=@{}} Api (Get-ApimConfiguration).CollectionStates
            $summary.Presence | Should -Be UNKNOWN
            $summary.Count | Should -BeNullOrEmpty
        }
    }

    It 'checks GUID leaves, absolute references and subscription identity' {
        InModuleScope Inventory-APIm {
            Test-InventoryScalar properties.tenantId ([guid]::NewGuid().ToString()) | Should -BeTrue
            Test-InventoryScalar properties.objectId 'other' | Should -BeFalse
            Test-InventoryScalar properties.apiId 'apis/demo' '/service' | Should -BeFalse
            $id = "/subscriptions/$([guid]::Empty)/resourceGroups/demo/providers/Microsoft.ApiManagement/service/demo"
            { Resolve-ApimServiceIdentity $id } | Should -Throw -ExpectedMessage 'Invalid subscription.'
        }
    }

    It 'accepts one-character APIM service names and rejects invalid service name boundaries' {
        InModuleScope Inventory-APIm {
            $sub = '11111111-1111-1111-1111-111111111111'
            $prefix = "/subscriptions/$sub/resourceGroups/demo/providers/Microsoft.ApiManagement/service"
            $single = Resolve-ApimServiceIdentity "$prefix/a"
            $single.Subscription | Should -Be ([guid]$sub)
            $single.Path | Should -Be "$prefix/a"
            $max = 'a' + ('b' * 48) + 'c'
            (Resolve-ApimServiceIdentity "$prefix/$max").Path | Should -Be "$prefix/$max"
            foreach ($bad in '-', '-a', 'a-', ('a' * 51)) {
                { Resolve-ApimServiceIdentity "$prefix/$bad" } | Should -Throw -ExpectedMessage 'Invalid service ID.'
            }
        }
    }

    It 'rejects malformed containers and ambiguous casing' {
        InModuleScope Inventory-APIm {
            { Get-InventoryLeaf @{properties=1} properties.path } | Should -Throw -ExpectedMessage 'Invalid object.'
            { Get-InventoryLeaf @{Properties=@{}} properties.path } | Should -Throw -ExpectedMessage 'Ambiguous property.'
        }
    }

    It 'rejects mismatched names and parent routes before transport' {
        InModuleScope Inventory-APIm {
            $entries = @{}
            foreach ($entry in (Get-ApimResourceCatalog).Resources) { $entries[$entry.ResourceType]=$entry }
            $record = @{id='/demo';name='other';type='Microsoft.ApiManagement/service'}
            Test-ResourceIdentity $record $entries.Service '/demo' @{} | Should -BeFalse
            Test-ResourceIdentity $record $entries.ServicePolicy '/demo' @{} | Should -BeFalse
            $ctx = @{Settings=Get-ApimConfiguration;Read=@{Role='Source';SourceResourceId='/demo'}}
            Mock Invoke-ApimInventoryRead { throw 'Unexpected read' }
            $data = $null
            foreach ($parent in '/demo/apis','/demo/products/demo') {
                $result = Read-InventoryScope $ctx $entries.Operation @{ArmId=$parent} ([ref]$data)
                $result.Code | Should -Be IDENTITY_MISMATCH
            }
            $side = @{Resources=@{Api=@(@{LocalId='demo;rev=1'})}}
            (Read-InventoryType $ctx $entries.ApiRevision $side ([ref]$data)).Code | Should -Be PARENT_INCOMPLETE
            Should -Invoke Invoke-ApimInventoryRead -Times 0 -Exactly
        }
    }

    It 'rejects empty service responses even when transport succeeds' {
        InModuleScope Inventory-APIm {
            $ctx = @{Settings=Get-ApimConfiguration;Read=@{Role='Source';SourceResourceId='/demo';TargetResourceId='/peer'}}
            Mock Invoke-ApimInventoryRead { $Data.Value=@(); @{Status='COMPLETE';Pages=1} }
            $items = 'stale'
            $service = (Get-ApimResourceCatalog).Resources | Where-Object ResourceType -eq Service
            $result = Read-InventoryScope $ctx $service $null ([ref]$items)
            $result.Code | Should -Be INVALID_RESPONSE
            $items | Should -BeNullOrEmpty
        }
    }
}
