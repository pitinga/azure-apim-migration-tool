#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Private-Storage','Plan-Migration-APIm') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Get-PlanClock {
    return [datetime]::UtcNow
}

function Assert-InventoryFreshness {
    param([string] $CapturedAtUtc,[datetime] $Now,$Settings)
    $captured = [datetime]::ParseExact($CapturedAtUtc,'O',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind)
    if ($captured.Kind -ne [DateTimeKind]::Utc -or $captured -gt $Now -or
        $captured.AddMinutes($Settings.Planning.InventoryMaxAgeMinutes) -le $Now) {
        throw 'Stale inventory.'
    }
}

function ConvertTo-CanonicalReviewJson {
    param([Text.Json.JsonElement] $Element)
    # Review arrays are observation sets, not a proposed execution order.
    switch ($Element.ValueKind) {
        Object {
            [string[]]$names = @(foreach ($property in $Element.EnumerateObject()) { $property.Name })
            [Array]::Sort($names,[StringComparer]::Ordinal)
            $members = @(foreach ($name in $names) {
                [Text.Json.JsonSerializer]::Serialize[string]($name) + ':' +
                    (ConvertTo-CanonicalReviewJson $Element.GetProperty($name))
            })
            return '{' + ($members -join ',') + '}'
        }
        Array {
            [string[]]$members = @(foreach ($child in $Element.EnumerateArray()) { ConvertTo-CanonicalReviewJson $child })
            [Array]::Sort($members,[StringComparer]::Ordinal)
            return '[' + ($members -join ',') + ']'
        }
        default { return $Element.GetRawText() }
    }
}

function Get-PlanSnapshot {
    param([string] $Directory,$Settings)
    $review = $null
    $null = Get-ApimSelectionReview -Directory $Directory -Data ([ref]$review)
    Assert-InventoryFreshness -CapturedAtUtc $review.CapturedAtUtc -Now (Get-PlanClock) -Settings $Settings
    $envelope = [ordered]@{
        SchemaVersion=$Settings.Schemas.Plan; ApprovalScope=$Settings.Planning.ApprovalScope
        InventoryMaxAgeMinutes=$Settings.Planning.InventoryMaxAgeMinutes
        Review=$review
    }
    $json = ConvertTo-Json -InputObject $envelope -Depth 32 -Compress -WarningAction Stop -ErrorAction Stop
    $doc = [Text.Json.JsonDocument]::Parse($json)
    try {
        $canonical = ConvertTo-CanonicalReviewJson $doc.RootElement
    } finally { $doc.Dispose() }
    $value = ConvertFrom-Json -InputObject $canonical -AsHashtable -DateKind String -NoEnumerate -ErrorAction Stop
    $text = (ConvertTo-Json -InputObject $value -Depth 32 -WarningAction Stop -ErrorAction Stop).Replace("`r`n","`n") + "`n"
    $bytes = [Text.UTF8Encoding]::new($false,$true).GetBytes($text)
    if ($bytes.Length -gt $Settings.Planning.PlanLimitBytes) { throw 'Oversized plan.' }
    return @{Text=$text;Digest=Get-ApimByteDigest $bytes;CapturedAtUtc=$review.CapturedAtUtc}
}

function Assert-UnoccupiedPlanPath {
    param([string] $Path)
    if ([IO.Path]::Exists($Path) -or [IO.FileInfo]::new($Path).LinkTarget) { throw 'Occupied plan path.' }
}

function Read-ReviewApproval {
    param([string] $Directory,$Settings)
    $path = [IO.Path]::Combine($Directory,$Settings.Files.Approval)
    $bytes = Read-ApimPrivateSnapshot -Path $path -Limit $Settings.Planning.ApprovalLimitBytes
    $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    $doc = [Text.Json.JsonDocument]::Parse($text,$options)
    try {
        $root = $doc.RootElement
        if ($root.GetPropertyCount() -ne 3 -or
            $root.GetProperty('schemaVersion').GetInt32() -ne $Settings.Schemas.Approval -or
            $root.GetProperty('decision').GetString() -cne $Settings.Planning.ApprovalDecision) { throw 'Invalid approval.' }
        $digest = $root.GetProperty('planSha256').GetString()
        if ($digest -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Invalid approval digest.' }
        return $digest
    } finally { $doc.Dispose() }
}

function Export-ApimReviewPlan {
    <#
    .SYNOPSIS
        Publishes a non-executable review plan in the private inventory directory without overwriting.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string] $Directory)
    $settings = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.Plan)
        $pending = $path + $settings.Files.PendingSuffix
        $approval = [IO.Path]::Combine($Directory,$settings.Files.Approval)
        foreach ($candidate in $path,$pending,$approval,($approval + $settings.Files.PendingSuffix)) {
            Assert-UnoccupiedPlanPath $candidate
        }
        $snapshot = Get-PlanSnapshot -Directory $Directory -Settings $settings
        $published = $false
        if ($PSCmdlet.ShouldProcess('private review plan','Publish new blocked plan')) {
            Assert-InventoryFreshness -CapturedAtUtc $snapshot.CapturedAtUtc -Now (Get-PlanClock) -Settings $settings
            $writer = Open-ApimPrivateWriter $pending
            try {
                $writer.Write($snapshot.Text)
                $writer.Flush()
                $writer.BaseStream.Flush($true)
            } finally { $writer.Dispose() }
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $pending -Digest $snapshot.Digest
            [IO.File]::Move($pending,$path,$false)
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $path -Digest $snapshot.Digest
            Assert-UnoccupiedPlanPath $pending
            $published = $true
        }
        return [pscustomobject]@{Status=$settings.Planning.Blocked;Executable=$false;PlanCreated=$published;ReviewApproved=$false}
    } catch { throw $settings.Planning.PlanFailed }
}

function Test-ApimReviewApproval {
    <#
    .SYNOPSIS
        Verifies an explicit local review-only decision against current private inputs.
    .DESCRIPTION
        No execution token, Azure approval, signer identity or live freshness proof is produced.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Directory)
    $settings = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        $path = [IO.Path]::Combine($Directory,$settings.Files.Plan)
        foreach ($name in $settings.Files.Plan,$settings.Files.Approval) {
            Assert-UnoccupiedPlanPath ([IO.Path]::Combine($Directory,$name + $settings.Files.PendingSuffix))
        }
        $approval = Read-ReviewApproval -Directory $Directory -Settings $settings
        $plan = Read-ApimPrivateSnapshot -Path $path -Limit $settings.Planning.PlanLimitBytes
        $digest = Get-ApimByteDigest $plan
        if ($digest -cne $approval) { throw 'Approval mismatch.' }
        $expected = Get-PlanSnapshot -Directory $Directory -Settings $settings
        if ($digest -cne $expected.Digest) { throw 'Plan mismatch.' }
        Assert-InventoryFreshness -CapturedAtUtc $expected.CapturedAtUtc -Now (Get-PlanClock) -Settings $settings
        return [pscustomobject]@{Status=$settings.Planning.Blocked;Executable=$false;ReviewApproved=$true}
    } catch { throw $settings.Planning.ApprovalFailed }
}

Export-ModuleMember -Function Export-ApimReviewPlan,Test-ApimReviewApproval
