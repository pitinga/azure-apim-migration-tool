#Requires -Version 7.6
Set-StrictMode -Version Latest

function Test-WindowsStorage { return $IsWindows }

function Assert-ApimPrivateAccess {
    <#
    .SYNOPSIS
        Checks the existing private access boundary.
    #>
    param([IO.FileSystemInfo] $Item)
    if (-not $Item.Exists -or ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing or linked output.'
    }
    if (-not (Test-WindowsStorage)) {
        if (([int]$Item.UnixFileMode -band 63) -ne 0) { throw 'Private permissions required.' }
        return
    }
    Assert-WindowsPrivateAccess $Item
}

function Get-WindowsOwnerId {
    return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Test-WindowsElevated {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return [Security.Principal.WindowsPrincipal]::new($identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-WindowsAccessList {
    param([IO.FileSystemInfo] $Item)
    return [IO.FileSystemAclExtensions]::GetAccessControl($Item)
}

function Assert-WindowsPrivateAccess {
    param([IO.FileSystemInfo] $Item)
    $sid = [Security.Principal.SecurityIdentifier]
    $user = Get-WindowsOwnerId
    $allowedOwners = if (Test-WindowsElevated) { @($user, 'S-1-5-32-544') } else { @($user) }
    $acl = Get-WindowsAccessList $Item
    if ($acl.GetOwner($sid).Value -notin $allowedOwners) { throw 'Unexpected owner.' }
    foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
        if ($rule.AccessControlType -eq 'Allow' -and
            $rule.IdentityReference.Value -notin $user,'S-1-5-18','S-1-5-32-544') {
            throw 'Private permissions required.'
        }
    }
}

function Assert-ApimPrivateDirectory {
    <#
    .SYNOPSIS
        Rejects untrusted paths, repository ancestors and permissive directories.
    #>
    param([string] $Directory)
    if (-not [IO.Path]::IsPathFullyQualified($Directory) -or $Directory -match '(^|[\\/])\.{1,2}([\\/]|$)' -or
        ($IsWindows -and $Directory -notmatch '^[A-Za-z]:[\\/][^:]*$')) { throw 'Invalid directory.' }
    $root = [IO.DirectoryInfo]::new($Directory)
    if (-not $root.Exists -or $null -eq $root.Parent) { throw 'Missing private directory.' }
    for ($item = $root; $null -ne $item; $item = $item.Parent) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Name -eq '.git' -or
            $item.GetFileSystemInfos('.git').Length -gt 0) { throw 'Unsafe directory.' }
    }
    Assert-ApimPrivateAccess $root
}

function Open-ApimPrivateWriter {
    <#
    .SYNOPSIS
        Creates a new exclusive UTF-8 file and verifies permissions before writing.
    #>
    param([string] $Path, [switch] $AllowReadShare)
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.Share = if ($AllowReadShare) { [IO.FileShare]::Read } else { [IO.FileShare]::None }
    if (-not $IsWindows) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
    $stream = [IO.FileStream]::new($Path,$options)
    try {
        Assert-ApimPrivateAccess ([IO.FileInfo]::new($Path))
        return [IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false,$true))
    } catch {
        $stream.Dispose()
        throw 'Private file unavailable.'
    }
}

function Assert-ApimFileDigest {
    <#
    .SYNOPSIS
        Verifies permissions and bytes against the producer's expected SHA-256.
    #>
    param([string] $Path, [string] $Digest)
    Assert-ApimPrivateAccess ([IO.FileInfo]::new($Path))
    $stream = [IO.File]::OpenRead($Path)
    try {
        $actual = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($stream))
        if ($actual -cne $Digest) { throw 'Changed output.' }
    } finally { $stream.Dispose() }
}

function Read-ApimPrivateSnapshot {
    <#
    .SYNOPSIS
        Reads a bounded snapshot from a trusted private directory.
    #>
    param([string] $Path,[long] $Limit)
    $file = [IO.FileInfo]::new($Path)
    Assert-ApimPrivateAccess $file
    $stream = $file.OpenRead()
    try {
        $length = $stream.Length
        if ($length -gt $Limit) { throw 'Oversized private input.' }
        $bytes = [byte[]]::new($length)
        $stream.ReadExactly($bytes,0,$bytes.Length)
        return ,$bytes
    } finally { $stream.Dispose() }
}

function Get-ApimByteDigest {
    <#
    .SYNOPSIS
        Computes the lowercase SHA-256 of an in-memory byte snapshot.
    #>
    param([byte[]] $Bytes)
    return [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Bytes))
}

function Write-ApimPrivateFile {
    <#
    .SYNOPSIS
        Writes a UTF-8 private file under an exclusive handle, optionally requiring the previously observed digest.
    #>
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Content, [AllowEmptyString()][string] $ExpectedDigest)
    Assert-ApimPrivateDirectory ([IO.Path]::GetDirectoryName($Path))
    $info = [IO.FileInfo]::new($Path)
    if ($info.Exists -or $null -ne $info.LinkTarget) {
        Assert-ApimPrivateAccess $info
    }
    $options = [IO.FileStreamOptions]::new()
    $checkDigest = $PSBoundParameters.ContainsKey('ExpectedDigest')
    $options.Mode = if (-not $checkDigest) { [IO.FileMode]::OpenOrCreate }
                    elseif ([string]::IsNullOrEmpty($ExpectedDigest)) { [IO.FileMode]::CreateNew }
                    else { [IO.FileMode]::Open }
    $options.Access = [IO.FileAccess]::ReadWrite
    $options.Share = [IO.FileShare]::None
    if (-not $IsWindows -and $options.Mode -ne [IO.FileMode]::Open) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
    $stream = [IO.FileStream]::new($Path,$options)
    try {
        Assert-ApimPrivateAccess ([IO.FileInfo]::new($Path))
        if ($checkDigest -and $options.Mode -eq [IO.FileMode]::Open) {
            $actual = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($stream))
            if ($actual -cne $ExpectedDigest) { throw 'Selection changed; reopen the TUI.' }
        }
        $stream.Position = 0
        $stream.SetLength(0)
        $writer = [IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false,$true))
        try {
            $writer.Write($Content)
        } finally { $writer.Dispose() }
    } finally { $stream.Dispose() }
}

Export-ModuleMember -Function Assert-ApimFileDigest,Assert-ApimPrivateAccess,Assert-ApimPrivateDirectory,Open-ApimPrivateWriter,Read-ApimPrivateSnapshot,Get-ApimByteDigest,Write-ApimPrivateFile
