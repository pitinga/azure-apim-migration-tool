#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Anonymization') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Assert-PrivateAccess {
    param([IO.FileSystemInfo] $Item)
    if (-not $IsWindows) {
        if (([int]$Item.UnixFileMode -band 63) -ne 0) { throw 'Private permissions required.' }
        return
    }
    $sid = [Security.Principal.SecurityIdentifier]
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $acl = [IO.FileSystemAclExtensions]::GetAccessControl($Item)
    if ($acl.GetOwner($sid).Value -ne $user) { throw 'Unexpected owner.' }
    foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
        if ($rule.AccessControlType -eq 'Allow' -and
            $rule.IdentityReference.Value -notin $user,'S-1-5-18','S-1-5-32-544') {
            throw 'Private permissions required.'
        }
    }
}

function Assert-LogDirectory {
    param([string] $Directory)
    if (-not [IO.Path]::IsPathFullyQualified($Directory) -or $Directory -match '(^|[\\/])\.{1,2}([\\/]|$)' -or
        ($IsWindows -and $Directory -notmatch '^[A-Za-z]:[\\/][^:]*$')) { throw 'Invalid directory.' }
    $root = [IO.DirectoryInfo]::new($Directory)
    if (-not $root.Exists -or $null -eq $root.Parent) { throw 'Missing private directory.' }
    for ($item = $root; $null -ne $item; $item = $item.Parent) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Name -eq '.git' -or
            $item.GetFileSystemInfos('.git').Length -gt 0) { throw 'Unsafe directory.' }
    }
    Assert-PrivateAccess $root
}

function Open-LogWriter {
    param([string] $Path)
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.Share = [IO.FileShare]::None
    if (-not $IsWindows) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
    $stream = [IO.FileStream]::new($Path,$options)
    try {
        Assert-PrivateAccess ([IO.FileInfo]::new($Path))
        return [IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false,$true))
    } catch {
        $stream.Dispose()
        throw 'Log unavailable.'
    }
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
        $privateWriter = $aiWriter = $null
        $settings = Get-ApimConfiguration -Overrides $Overrides
        $failure = $settings.Errors.OutputFailed
        try {
            Assert-LogDirectory $Directory
            $path = [IO.Path]::Combine($Directory,$settings.Files.AiLog)
            $pending = $path + '.pending'
            if ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) { throw 'Occupied.' }
            $context = @{
                Settings = $settings
                Types = (Get-ApimResourceCatalog).Resources.ResourceType
                Map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
                Used = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            }
            $privateWriter = Open-LogWriter ([IO.Path]::Combine($Directory,$settings.Files.PrivateLog))
            $aiWriter = Open-LogWriter $pending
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
            $privateWriter.WriteLine((Format-PrivateEvent $diagnostic))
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
            [IO.File]::Move($pending,$path,$false)
        } catch { throw $failure }
    }
    clean {
        foreach ($writer in $privateWriter,$aiWriter) {
            if ($null -ne $writer) {
                try { $writer.Dispose() } catch { Write-Warning 'Log close failed.' }
            }
        }
    }
}
Export-ModuleMember -Function Write-ApimDiagnosticLog
