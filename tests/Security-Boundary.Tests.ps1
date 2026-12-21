#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
using namespace System.Management.Automation.Language

BeforeAll {
    $root = Join-Path $PSScriptRoot '../src/modules'
    $modules = @(Get-ChildItem -LiteralPath $root -File -Filter '*.psm1')
    $trees = @{}
    foreach ($module in $modules) {
        $parseErrors = $null
        $tree = [Parser]::ParseFile($module.FullName,[ref]$null,[ref]$parseErrors)
        if ($parseErrors.Count) { throw 'Module parse failed.' }
        $trees[$module.BaseName] = $tree
    }
}

Describe 'Source review of inventory dispatch boundaries' {
    It 'restricts command invocations to internal functions and reviewed PowerShell commands' {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($name in 'ConvertFrom-Json','ConvertTo-Json','Export-ModuleMember','Get-Command','Import-Module',
            'Select-Object','Set-StrictMode','Start-Sleep','Where-Object','Write-Verbose','Write-Warning') { [void]$names.Add($name) }
        foreach ($tree in $trees.Values) {
            foreach ($fn in $tree.FindAll({param($node) $node -is [FunctionDefinitionAst]},$true)) {
                [void]$names.Add($fn.Name)
            }
        }
        $unexpected = foreach ($tree in $trees.Values) {
            foreach ($cmd in $tree.FindAll({param($node) $node -is [CommandAst]},$true)) {
                if ($cmd.CommandElements[0] -is [ScriptBlockExpressionAst]) { continue }
                if (-not $names.Contains($cmd.GetCommandName())) { $cmd.Extent.StartLineNumber }
            }
        }
        $unexpected | Should -BeNullOrEmpty
    }

    It 'pins the single HTTP dispatch, token subprocess and non-replacing file moves' {
        $sites = foreach ($key in $trees.Keys) {
            $members = $trees[$key].FindAll({param($node) $node -is [InvokeMemberExpressionAst]},$true)
            foreach ($call in $members) {
                $method = $call.Member.Extent.Text
                if ($method -in 'Start','SendAsync','Send','Move','Delete','Remove','ReplaceFile','PutAsync','PostAsync','DeleteAsync','PatchAsync','GetAsync','GetStringAsync','GetByteArrayAsync','GetStreamAsync' -or
                    ($method -eq 'Copy' -and $call.Expression.Extent.Text -eq '[IO.File]') -or
                    $call.Expression.Extent.Text -eq '[Net.Http.HttpRequestMessage]') {
                    "$key $($call.Extent.Text)"
                }
            }
        }
        $sites | Sort-Object | Should -BeExactly @(
            'Arm-Client [Net.Http.HttpRequestMessage]::new($httpMethod, $Address)'
            'Arm-Client $Client.SendAsync($request)'
            'Azure-Authentication $process.Start()'
            'Inventory-Output [IO.File]::Move($Pending,$Path,$false)'
            'Logging [IO.File]::Move($pending,$path,$false)'
            'Plan-Approval [IO.File]::Move($pending,$path,$false)'
        )
    }
}

Describe 'Isolated source imports' {
    It 'loads each module alone with explicit exports and no unexpected output' {
        $modules.Count | Should -Be 19
        foreach ($module in $modules) {
            $shell = [powershell]::Create()
            try {
                [void]$shell.AddCommand('Import-Module').AddParameter('Name',$module.FullName).AddParameter('PassThru').AddParameter('ErrorAction','Stop')
                $result = $shell.Invoke()
                $shell.HadErrors | Should -BeFalse
                $result.Count | Should -Be 1
                $result[0].Name | Should -BeExactly $module.BaseName
                $result[0].ExportedFunctions.Count | Should -BeGreaterThan 0
                $result[0].ExportedVariables.Count | Should -Be 0
                $shell.Streams.Warning.Count | Should -Be 0
            } finally {
                $shell.Dispose()
            }
        }
    }
}
