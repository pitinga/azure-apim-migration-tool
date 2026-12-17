#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Anonymization','Private-Storage') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Format-PrivateEvent {
    param($Diagnostic)
    $row = $Diagnostic.Row
    $message = "$([DateTimeOffset]::UtcNow.ToString('o')) [$($row.phase)] $($row.event)"
    if ($Diagnostic.Role) { $message += " role=$($Diagnostic.Role)" }
    foreach ($key in 'resourceType','alias','retry','status','code') {
        if ($row.Contains($key)) { $message += " $key=$($row[$key])" }
    }
    return $message
}

function Write-ApimDiagnosticLog {
    <#
    .SYNOPSIS
        Writes one complete inventory event stream to a private local directory.
    .DESCRIPTION
        Pipe dictionaries starting with InventoryStarted and ending with InventoryFinished.
        Use a new, trusted private directory outside Git for each run. Pending output
        is invalid and must never be shared. No file is overwritten or deleted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory,ValueFromPipeline)][AllowNull()][object] $Record,
        [Parameter(Mandatory)][string] $Directory,
        [object] $Overrides = @{}
    )
    begin {
        $privateWriter = $aiWriter = $privateHash = $aiHash = $null
        $settings = Get-ApimConfiguration -Overrides $Overrides
        $failure = $settings.Errors.OutputFailed
        try {
            Assert-ApimPrivateDirectory $Directory
            $path = [IO.Path]::Combine($Directory,$settings.Files.AiLog)
            $pending = $path + $settings.Files.PendingSuffix
            if ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) { throw 'Occupied.' }
            $context = @{
                Settings = $settings
                Types = (Get-ApimResourceCatalog).Resources.ResourceType
                Map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
                Used = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            }
            $privatePath = [IO.Path]::Combine($Directory,$settings.Files.PrivateLog)
            $privateHash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
            $aiHash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
            $privateWriter = Open-ApimPrivateWriter $privatePath
            $aiWriter = Open-ApimPrivateWriter $pending
            $started = $finished = $false
        } catch { throw $failure }
    }
    process {
        try {
            $diagnostic = ConvertTo-ApimDiagnostic -Record $Record -Context $context
            $row = $diagnostic.Row
            if ($finished -or $started -eq ($row.event -eq $settings.Events.InventoryStarted)) {
                throw 'Invalid event order.'
            }
            $started = $true
            $finished = $row.event -eq $settings.Events.InventoryFinished
            $line = ConvertTo-Json -InputObject $row -Compress -Depth 2 -ErrorAction Stop
            $privateLine = Format-PrivateEvent $diagnostic
            $privateHash.AppendData($privateWriter.Encoding.GetBytes($privateLine + $privateWriter.NewLine))
            $aiHash.AppendData($aiWriter.Encoding.GetBytes($line + $aiWriter.NewLine))
            $privateWriter.WriteLine($privateLine)
            $privateWriter.Flush()
            $aiWriter.WriteLine($line)
            $aiWriter.Flush()
        } catch { throw $failure }
    }
    end {
        try {
            if (-not $finished) { throw 'Incomplete event stream.' }
            $privateWriter.Dispose()
            $aiWriter.Dispose()
            $privateDigest = [Convert]::ToHexStringLower($privateHash.GetHashAndReset())
            $aiDigest = [Convert]::ToHexStringLower($aiHash.GetHashAndReset())
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $privatePath -Digest $privateDigest
            Assert-ApimFileDigest -Path $pending -Digest $aiDigest
            [IO.File]::Move($pending,$path,$false)
            Assert-ApimFileDigest -Path $path -Digest $aiDigest
        } catch { throw $failure }
    }
    clean {
        foreach ($writer in $privateWriter,$aiWriter,$privateHash,$aiHash) {
            if ($null -ne $writer) {
                try { $writer.Dispose() } catch { Write-Warning 'Log close failed.' }
            }
        }
    }
}
Export-ModuleMember -Function Write-ApimDiagnosticLog
