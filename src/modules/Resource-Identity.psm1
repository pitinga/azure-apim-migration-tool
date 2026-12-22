#Requires -Version 7.6
Set-StrictMode -Version Latest

function Resolve-ApimServiceIdentity {
    <#
    .SYNOPSIS
        Validates a public ARM APIM service ID and returns its canonical path and subscription.
    #>
    param([string] $ResourceId)
    $pattern = '\A/subscriptions/(?<sub>[0-9a-f-]{36})/resourceGroups/(?<group>[a-z0-9_.()-]{1,90})/providers/Microsoft\.ApiManagement/service/(?<service>[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?)/?\z'
    if ($ResourceId -cmatch '[^\x20-\x7e]' -or $ResourceId -notmatch $pattern -or
        $Matches.group.EndsWith('.')) { throw 'Invalid service ID.' }
    $sub = [guid]::ParseExact($Matches.sub,'D')
    if ($sub -eq [guid]::Empty) { throw 'Invalid subscription.' }
    return @{
        Subscription = $sub
        Path = "/subscriptions/$sub/resourceGroups/$($Matches.group)/providers/Microsoft.ApiManagement/service/$($Matches.service)"
    }
}

function Test-ApimResourceSegment {
    <#
    .SYNOPSIS
        Checks a single APIM route identifier with optional API revision syntax.
    #>
    param($Value, [switch] $AllowRevision)
    return $Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value) -and
        $Value -notmatch '[\p{Cc}\p{Cf}]' -and
        $Value -cmatch '\A[^/\\?#%;]+(?:;rev=[0-9]+)?\z' -and
        $Value -notin '.', '..' -and ($AllowRevision -or -not $Value.Contains(';'))
}

function Get-ApimPlanningResourceIndex {
    <#
    .SYNOPSIS
        Indexes verified physical resource identities for offline selection and compatibility.
    #>
    param($Body,$Entries)
    $index = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($type in $Body.resources.psbase.Keys) {
        # Related views repeat another resource's ID. The service is context, never a candidate.
        if ($type -eq 'Service' -or $Entries[$type].IdentityKind -eq 'RelatedResource') { continue }
        foreach ($item in $Body.resources[$type]) {
            $index.Add($item.ArmId,$item)
        }
    }
    return $index
}

Export-ModuleMember -Function Resolve-ApimServiceIdentity,Test-ApimResourceSegment,Get-ApimPlanningResourceIndex
