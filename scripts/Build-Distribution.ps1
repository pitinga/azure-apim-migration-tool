#Requires -Version 7.6
<#
.SYNOPSIS
    Packages only the allowlisted Git index blobs from a trusted checkout.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string] $OutputDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$git = (Get-Command git -CommandType Application | Select-Object -First 1).Source
$launcher = 'Azure-APIm-Migration-Tool.ps1'
$names = @(
    'Anonymization','Arm-Client','Azure-Authentication','Capabilities','Configuration','Execute-Migration-APIm',
    'Inventory-APIm','Inventory-Fields','Inventory-Output','Logging','Plan-Approval','Plan-Migration-APIm','Private-Storage',
    'Relationships','Resource-Catalog','Resource-Identity','Select-Tui','Select-TuiModel','Selection-Compatibility','Selection-Scope','Validate-Migration-APIm'
)

function Get-TrackedBlob {
    param([string] $Path)
    $line = & $git -C $root ls-files --stage -- $Path
    if ($LASTEXITCODE -or $line -isnot [string] -or $line -cnotmatch '^100644 ([a-f0-9]{40,64}) 0\t(.+)$' -or $Matches[2] -cne $Path) {
        throw 'Expected a tracked regular source file.'
    }
    $start = [Diagnostics.ProcessStartInfo]::new($git)
    $start.WorkingDirectory = $root
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    foreach ($arg in '--no-replace-objects','cat-file','blob',$Matches[1]) { $start.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($start)
    $buffer = [IO.MemoryStream]::new()
    try {
        $process.StandardOutput.BaseStream.CopyTo($buffer)
        $process.WaitForExit()
        if ($process.ExitCode -or $buffer.Length -eq 0 -or $buffer.Length -gt 1MB) { throw 'Invalid source blob.' }
        return ,$buffer.ToArray()
    } finally {
        $process.Dispose()
        $buffer.Dispose()
    }
}

$utf8 = [Text.UTF8Encoding]::new($false,$true)
$template = $utf8.GetString((Get-TrackedBlob "src/$launcher"))
$manifest = [Collections.Generic.List[string]]::new()
$buffer = [IO.MemoryStream]::new()
try {
    $zip = [IO.Compression.ZipArchive]::new($buffer,'Create',$true)
    try {
        foreach ($name in $names) {
            $file = "$name.psm1"
            $bytes = Get-TrackedBlob "src/modules/$file"
            if ($name -eq 'Private-Storage') {
                # Bootstrap the same access checks before any module can be trusted or imported.
                $parseErrors = $null
                $ast = [Management.Automation.Language.Parser]::ParseInput($utf8.GetString($bytes),[ref]$null,[ref]$parseErrors)
                if ($parseErrors.Count) { throw 'Invalid storage module.' }
                $functions = foreach ($fn in $ast.EndBlock.Statements) {
                    if ($fn -is [Management.Automation.Language.FunctionDefinitionAst] -and
                        $fn.Name -in 'Test-WindowsStorage','Assert-ApimPrivateAccess','Get-WindowsOwnerId','Test-WindowsElevated','Get-WindowsAccessList','Assert-WindowsPrivateAccess') {
                        $fn.Extent.Text
                    }
                }
                if ($functions.Count -ne 6) { throw 'Incomplete storage bootstrap.' }
                $template = $template.Replace('# STORAGE_BOOTSTRAP',($functions -join "`n"))
            }
            $hash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
            $manifest.Add("'$file'='$hash'")
            $entry = $zip.CreateEntry($file,[IO.Compression.CompressionLevel]::Optimal)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $entry.ExternalAttributes = 0
            $stream = $entry.Open()
            try { $stream.Write($bytes) } finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    $archive = $buffer.ToArray()
} finally { $buffer.Dispose() }
$digest = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($archive))
$scriptText = $template.Replace('# MODULE_MANIFEST',($manifest -join "`n")).Replace('__DIGEST__',$digest).Replace('__ARCHIVE__',[Convert]::ToBase64String($archive))
$errors = $null
[void][Management.Automation.Language.Parser]::ParseInput($scriptText,[ref]$null,[ref]$errors)
if ($errors.Count) { throw 'Invalid generated launcher.' }
$destination = Join-Path (Get-Item -LiteralPath $OutputDirectory).FullName $launcher
$writer = [IO.File]::Open($destination,'CreateNew','Write','None')
try { $writer.Write($utf8.GetBytes($scriptText)) } finally { $writer.Dispose() }
Get-FileHash -LiteralPath $destination -Algorithm SHA256
