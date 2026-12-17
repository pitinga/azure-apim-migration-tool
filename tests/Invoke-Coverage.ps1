#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
<#
.SYNOPSIS
    Runs all offline tests and requires exact command coverage across the source modules.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$modules = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '../src/modules') -Recurse -File -Filter '*.psm1' -Force)
if (-not $modules.Count) { throw 'No modules found.' }

$config = New-PesterConfiguration
$config.Run.Path = $PSScriptRoot
$config.Run.PassThru = $true
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = $modules.FullName
$config.CodeCoverage.CoveragePercentTarget = 100
$config.CodeCoverage.OutputPath = Join-Path ([IO.Directory]::CreateTempSubdirectory('apim-coverage-').FullName) 'coverage.xml'
$config.Output.Verbosity = 'Minimal'
$result = Invoke-Pester -Configuration $config
if ($result.Result -ne 'Passed' -or $result.PassedCount -eq 0 -or $result.TotalCount -ne $result.PassedCount) {
    throw 'All offline tests must pass without skips.'
}
$coverage = $result.CodeCoverage
$coverage | Select-Object CommandsExecutedCount,CommandsAnalyzedCount,CoveragePercent
if ($coverage.CommandsAnalyzedCount -le 0 -or $coverage.CommandsExecutedCount -ne $coverage.CommandsAnalyzedCount -or
    $coverage.CommandsMissed.Count -ne 0) {
    throw 'Every instrumented command must execute.'
}
$measured = @($coverage.CommandsExecuted.File | Sort-Object -Unique)
if (Compare-Object -ReferenceObject $modules.FullName -DifferenceObject $measured -CaseSensitive) {
    throw 'Coverage must include every source module.'
}
