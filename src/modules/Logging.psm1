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

function Open-ApimDiagnosticSession {
    <#
    .SYNOPSIS
        Opens a dual private/AI diagnostic session in a trusted private directory.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [ValidateSet('Inventory','Execute','Validate')][string] $Phase = 'Inventory',
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    $failure = $settings.Errors.OutputFailed
    $privateWriter = $aiWriter = $privateHash = $aiHash = $null
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.AiLog)
        $pending = $path + $settings.Files.PendingSuffix
        if ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) { throw 'Occupied.' }
        $context = @{
            Settings = $settings
            Phase = $Phase
            Types = (Get-ApimResourceCatalog).Resources.ResourceType
            Map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
            Used = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        }
        $privatePath = [IO.Path]::Combine($Directory,$settings.Files.PrivateLog)
        $privateHash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
        $aiHash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
        $privateWriter = Open-ApimPrivateWriter $privatePath -AllowReadShare
        $aiWriter = Open-ApimPrivateWriter $pending
        $startEvent = switch ($Phase) {
            'Execute'  { $settings.Events.ExecutionStarted }
            'Validate' { $settings.Events.ValidationStarted }
            default    { $settings.Events.InventoryStarted }
        }
        $endEvent = switch ($Phase) {
            'Execute'  { $settings.Events.ExecutionFinished }
            'Validate' { $settings.Events.ValidationFinished }
            default    { $settings.Events.InventoryFinished }
        }
        return @{
            Directory = $Directory
            Settings = $settings
            Context = $context
            PrivatePath = $privatePath
            AiPath = $path
            PendingPath = $pending
            PrivateWriter = $privateWriter
            AiWriter = $aiWriter
            PrivateHash = $privateHash
            AiHash = $aiHash
            StartEvent = $startEvent
            EndEvent = $endEvent
            Started = $false
            Finished = $false
        }
    } catch {
        Close-ApimLogWriter @($privateWriter,$aiWriter,$privateHash,$aiHash)
        throw $failure
    }
}

function Close-ApimLogWriter {
    param([object[]] $Writers)
    foreach ($writer in $Writers) {
        if ($null -ne $writer) {
            try { $writer.Dispose() } catch { Write-Warning 'Log close failed.' }
        }
    }
}

function Write-ApimDiagnosticRecord {
    <#
    .SYNOPSIS
        Writes and flushes one validated event to both diagnostic sinks.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][hashtable] $Session,
        [AllowNull()][object] $Record
    )
    $failure = $Session.Settings.Errors.OutputFailed
    try {
        $diagnostic = ConvertTo-ApimDiagnostic -Record $Record -Context $Session.Context
        $row = $diagnostic.Row
        if ($Session.Finished -or $Session.Started -eq ($row.event -eq $Session.StartEvent)) {
            throw 'Invalid event order.'
        }
        $Session.Started = $true
        $Session.Finished = $row.event -eq $Session.EndEvent
        $line = ConvertTo-Json -InputObject $row -Compress -Depth 2 -ErrorAction Stop
        $privateLine = Format-PrivateEvent $diagnostic
        $Session.PrivateHash.AppendData($Session.PrivateWriter.Encoding.GetBytes($privateLine + $Session.PrivateWriter.NewLine))
        $Session.AiHash.AppendData($Session.AiWriter.Encoding.GetBytes($line + $Session.AiWriter.NewLine))
        $Session.PrivateWriter.WriteLine($privateLine)
        $Session.PrivateWriter.Flush()
        $Session.PrivateWriter.BaseStream.Flush($true)
        $Session.AiWriter.WriteLine($line)
        $Session.AiWriter.Flush()
    } catch { throw $failure }
}

function Close-ApimDiagnosticSession {
    <#
    .SYNOPSIS
        Finalizes digests and publishes the AI log without replacement.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][hashtable] $Session,
        [switch] $Abort
    )
    $failure = $Session.Settings.Errors.OutputFailed
    try {
        if ($Abort) { return }
        if (-not $Session.Finished) { throw 'Incomplete event stream.' }
        $Session.PrivateWriter.Dispose()
        $Session.AiWriter.Dispose()
        $privateDigest = [Convert]::ToHexStringLower($Session.PrivateHash.GetHashAndReset())
        $aiDigest = [Convert]::ToHexStringLower($Session.AiHash.GetHashAndReset())
        $pending = $Session.PendingPath
        $path = $Session.AiPath
        Assert-ApimPrivateDirectory $Session.Directory
        Assert-ApimFileDigest -Path $Session.PrivatePath -Digest $privateDigest
        Assert-ApimFileDigest -Path $pending -Digest $aiDigest
        [IO.File]::Move($pending,$path,$false)
        Assert-ApimFileDigest -Path $path -Digest $aiDigest
    } catch {
        throw $failure
    } finally {
        Close-ApimLogWriter @($Session.PrivateWriter,$Session.AiWriter,$Session.PrivateHash,$Session.AiHash)
    }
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
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory,ValueFromPipeline)][AllowNull()][object] $Record,
        [Parameter(Mandatory)][string] $Directory,
        [object] $Overrides = @{}
    )
    begin {
        $session = $null
        $session = Open-ApimDiagnosticSession -Directory $Directory -Phase 'Inventory' -Overrides $Overrides
    }
    process {
        Write-ApimDiagnosticRecord -Session $session -Record $Record
    }
    end {
        Close-ApimDiagnosticSession -Session $session
    }
    clean {
        if ($null -ne $session) {
            Close-ApimLogWriter @($session.PrivateWriter,$session.AiWriter,$session.PrivateHash,$session.AiHash)
        }
    }
}
Export-ModuleMember -Function Open-ApimDiagnosticSession,Write-ApimDiagnosticRecord,Close-ApimDiagnosticSession,Write-ApimDiagnosticLog
