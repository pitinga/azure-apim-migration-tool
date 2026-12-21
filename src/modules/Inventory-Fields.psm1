#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module "$PSScriptRoot/Resource-Identity.psm1" -Scope Local -ErrorAction Stop

function Test-InventoryScalar {
    <#
    .SYNOPSIS
        Checks a catalog leaf value during projection and before private serialization.
    #>
    param([string] $Path, $Value, [string] $ServiceId)
    if ($Path -in 'isCurrent','isOnline','properties.secret','properties.subscriptionRequired','properties.approvalRequired','properties.isCurrent') {
        return $Value -is [bool]
    }
    if ($Path -in 'sku.capacity','properties.subscriptionsLimit') {
        return ($Value -is [int] -or $Value -is [long]) -and $Value -ge 0
    }
    if ($Value -isnot [string]) { return $false }
    if ($Path -eq 'properties.value') { return -not [string]::IsNullOrWhiteSpace($Value) }
    if ($Path -eq 'properties.displayName') {
        return $Value.Length -le 4096 -and $Value -notmatch '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'
    }
    if ($Value.Length -gt 4096 -or $Value -match '[\p{Cc}\p{Cf}]' -or
        ([string]::IsNullOrWhiteSpace($Value) -and -not ($Path -in 'properties.path', 'properties.urlTemplate' -and $Value.Length -eq 0))) { return $false }
    if ($Path -in 'apiRevision','properties.apiRevision') { return $Value -cmatch '\A[0-9]+\z' }
    if ($Path -eq 'properties.keyVault.secretIdentifier') {
        return $Value -match '\Ahttps://[a-z0-9-]+\.vault\.azure\.net/secrets/[a-z0-9-]+(/[a-z0-9-]+)?\z'
    }
    if ($Path -in 'properties.keyVault.identityClientId','properties.tenantId','properties.objectId') {
        return $Value -match '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z'
    }
    $route = switch ($Path) {
        'properties.apiId' { 'apis' }
        'properties.productId' { 'products' }
        'properties.groupId' { 'groups' }
        'properties.operationId' { 'operations' }
        'properties.ownerId' { 'users' }
        'properties.apiVersionSetId' { 'apiVersionSets' }
        'properties.loggerId' { 'loggers' }
        'properties.scope' { 'apis|products' }
    }
    if ($route) {
        $relative = $Value
        if ($Value.StartsWith("$ServiceId/",[StringComparison]::OrdinalIgnoreCase)) {
            $relative = $Value.Substring($ServiceId.Length)
        }
        if ($Path -eq 'properties.scope' -and (
            $relative.TrimEnd('/') -in '/apis','' -or
            [string]::Equals($Value.TrimEnd('/'), $ServiceId.TrimEnd('/'), [StringComparison]::OrdinalIgnoreCase))) { return $true }
        $parts = $relative.Split('/')
        if ($parts[0] -ne '') { return $false }
        if ($route -eq 'operations') {
            return $parts.Count -eq 5 -and $parts[1] -eq 'apis' -and $parts[3] -eq 'operations' -and
                (Test-ApimResourceSegment -Value $parts[2] -AllowRevision) -and (Test-ApimResourceSegment $parts[4])
        }
        return $parts.Count -eq 3 -and $parts[1] -match "\A($route)\z" -and
            (Test-ApimResourceSegment -Value $parts[2] -AllowRevision:($parts[1] -eq 'apis'))
    }
    return $true
}

Export-ModuleMember -Function Test-InventoryScalar
