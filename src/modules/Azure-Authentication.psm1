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
    return @{ Tenant = $tenant; Token = $record.accessToken }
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
        [object] $Overrides = @{}
    )
    $settings = Get-ApimConfiguration -Overrides $Overrides
    try {
        if ($Subscription -eq [guid]::Empty -or $PeerSubscription -eq [guid]::Empty) { throw 'Missing subscription.' }
        $selected = Get-SubscriptionCredential $Subscription $settings
        if ($PeerSubscription -ne $Subscription) {
            $peer = Get-SubscriptionCredential $PeerSubscription $settings
            if ($peer.Tenant -ne $selected.Tenant) { throw 'Tenant mismatch.' }
        }
        return [Net.NetworkCredential]::new('', $selected.Token).SecurePassword
    } catch {
        throw $settings.Errors.AuthenticationFailed
    }
}
Export-ModuleMember -Function Get-ApimReadToken
