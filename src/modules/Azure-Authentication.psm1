#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module "$PSScriptRoot/Configuration.psm1" -Scope Local -ErrorAction Stop

function Get-CliStartInfo {
    param([string] $Path, [guid] $Subscription, [uri] $Audience, [bool] $Windows)
    $arguments = @('account','get-access-token','--subscription',$Subscription.ToString('D'),
        '--resource',$Audience.AbsoluteUri,'--output','json','--only-show-errors')
    $start = [System.Diagnostics.ProcessStartInfo]::new($Path)
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.CreateNoWindow = $true
    $start.Environment['AZURE_CORE_COLLECT_TELEMETRY'] = 'false'
    if ($Windows -and [IO.Path]::GetExtension($Path) -in '.cmd','.bat') {
        # Use a trusted absolute launcher path, a fixed audience and typed GUID only.
        if ($Path -match '[%!"&|<>^\r\n]') { throw 'Unsafe launcher.' }
        $start.FileName = [IO.Path]::Combine([Environment]::SystemDirectory,'cmd.exe')
        $start.Arguments = '/d /v:off /s /c ""' + $Path + '" ' + ($arguments -join ' ') + '"'
    } else {
        foreach ($argument in $arguments) { $start.ArgumentList.Add($argument) }
    }

    return $start
}

function Get-CliProcess {
    return [System.Diagnostics.Process]::new()
}

function Invoke-AzTokenProcess {
    param([guid] $Subscription, [int] $TimeoutSeconds, [uri] $Audience)

    $cli = Get-Command az -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $start = Get-CliStartInfo -Path $cli.Source -Subscription $Subscription -Audience $Audience -Windows $IsWindows
    $process = Get-CliProcess
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw 'CLI unavailable.' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $tasks = [Threading.Tasks.Task[]]@($stdout, $stderr, $process.WaitForExitAsync())
        if (-not [Threading.Tasks.Task]::WaitAll($tasks, $TimeoutSeconds * 1000)) {
            if (-not $process.HasExited) { $process.Kill($true) }
            throw 'CLI timeout.'
        }
        if ($process.ExitCode -ne 0) { throw 'CLI failed.' }
        return $stdout.Result
    } finally {
        $process.Dispose()
    }
}

function Get-SubscriptionCredential {
    param([guid] $Subscription, $Settings)

    $json = Invoke-AzTokenProcess -Subscription $Subscription -TimeoutSeconds $Settings.Limits.RequestTimeoutSeconds -Audience $Settings.ArmEndpoint
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $document = [Text.Json.JsonDocument]::Parse($json, $options)
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'Invalid CLI envelope.' }
        $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if (-not $keys.Add($property.Name) -or $property.Name -match '[\p{Cc}\p{Cf}]') { throw 'Ambiguous CLI field.' }
        }
    } finally {
        $document.Dispose()
    }
    $record = ConvertFrom-Json -InputObject $json -AsHashtable -DateKind String -ErrorAction Stop
    if ($record -isnot [System.Collections.IDictionary] -or
        $record.subscription -isnot [string] -or $record.tenant -isnot [string] -or
        $record.tokenType -isnot [string] -or
        -not [string]::Equals($record.subscription,$Subscription.ToString('D'),[StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($record.tokenType,'Bearer',[StringComparison]::OrdinalIgnoreCase) -or $record.accessToken -isnot [string] -or
        $record.accessToken -cnotmatch '\A[A-Za-z0-9._~+/-]+=*\z' -or
        $record.expires_on -isnot [long] -or $record.expires_on -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
        throw 'Invalid token response.'
    }
    $tenant = [guid]::ParseExact($record.tenant,'D')
    if ($tenant -eq [guid]::Empty -or
        -not [string]::Equals($record.tenant,$tenant.ToString('D'),[StringComparison]::OrdinalIgnoreCase)) { throw 'Unknown tenant.' }
    return @{ Tenant = $tenant; ExpiresOn = [long]$record.expires_on; Token = $record.accessToken }
}

function Get-CachedSubscriptionEntry {
    param([guid] $Subscription, $Settings, [hashtable] $TokenCache)
    $key = $Subscription.ToString('D')
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ($null -ne $TokenCache -and $TokenCache.ContainsKey($key) -and $null -ne $TokenCache[$key]) {
        $entry = $TokenCache[$key]
        if ($entry.ExpiresOn -gt ($now + 120)) { return $entry }
        $entry.Token.Dispose()
        $TokenCache[$key] = $null
    }
    $cred = Get-SubscriptionCredential $Subscription $Settings
    $sec = [Net.NetworkCredential]::new('', $cred.Token).SecurePassword
    $entry = @{ Tenant = $cred.Tenant; ExpiresOn = $cred.ExpiresOn; Token = $sec }
    if ($null -ne $TokenCache) { $TokenCache[$key] = $entry }
    return $entry
}

function Clear-ApimTokenCache {
    <#
    .SYNOPSIS
        Disposes and clears all cached subscription SecureStrings from a run-scoped cache.
    #>
    [CmdletBinding()]
    param([AllowNull()][hashtable] $TokenCache)
    if ($null -eq $TokenCache) { return }
    foreach ($entry in @($TokenCache.psbase.Values)) {
        if ($null -ne $entry -and $entry.ContainsKey('Token') -and $null -ne $entry['Token']) {
            $entry['Token'].Dispose()
        }
    }
    $TokenCache.Clear()
}

function Get-ApimReadToken {
    <#
    .SYNOPSIS
        Resolves a short-lived credential for the selected subscription in memory.
    .DESCRIPTION
        Internal dependency of Arm-Client. Never log or serialize this result.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param(
        [Parameter(Mandatory)][guid] $Subscription,
        [Parameter(Mandatory)][guid] $PeerSubscription,
        [hashtable] $TokenCache = $null,
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    try {
        if ($Subscription -eq [guid]::Empty -or $PeerSubscription -eq [guid]::Empty) { throw 'Missing subscription.' }
        $selected = Get-CachedSubscriptionEntry -Subscription $Subscription -Settings $settings -TokenCache $TokenCache
        if ($PeerSubscription -ne $Subscription) {
            $peer = Get-CachedSubscriptionEntry -Subscription $PeerSubscription -Settings $settings -TokenCache $TokenCache
            if ($peer.Tenant -ne $selected.Tenant) { throw 'Tenant mismatch.' }
        }
        if ($null -ne $TokenCache) { return $selected.Token.Copy() }
        return $selected.Token
    } catch {
        throw $settings.Errors.AuthenticationFailed
    }
}
Export-ModuleMember -Function Get-ApimReadToken,Clear-ApimTokenCache
