#Requires -Version 7.6
Set-StrictMode -Version Latest

function Get-TextDependency {
    param([string] $Text)
    $placeholder = '\{\{([^{}]{1,256})\}\}'
    foreach ($match in [regex]::Matches($Text,$placeholder)) {
        $key = $match.Groups[1].Value
        if ($key -cnotmatch '\A[A-Za-z0-9_.-]+\z') { $key = $null }
        @{Target='NamedValue';Key=$key;Lookup='Display'}
    }
    if ($Text -match '@[({]' -or ($Text -replace $placeholder,'') -match '\{\{') {
        @{Target='Expression';Key=$null;Lookup='Dynamic'}
    }
}

function Get-ApimPolicyReference {
    <#
    .SYNOPSIS
        Returns transient lookup hints from bounded policy XML. Never persist the hints.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Xml)
    $options = [Xml.XmlReaderSettings]::new()
    $options.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $options.XmlResolver = $null
    $options.MaxCharactersInDocument = 2097152
    if ($Xml.Length -gt $options.MaxCharactersInDocument) { throw "Invalid policy XML." }
    $options.IgnoreComments = $true
    $options.CloseInput = $true
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($Xml),$options)
    $hints = [Collections.Generic.List[object]]::new()
    try {
        while ($reader.Read()) {
            if ($reader.Depth -gt 64) { throw 'Excessive nesting.' }
            if ($reader.NodeType -eq [Xml.XmlNodeType]::Element) {
                if ($reader.NamespaceURI -or ($reader.Depth -eq 0 -and $reader.Name -cnotin 'policies','fragment','policy')) {
                    throw 'Unexpected policy element.'
                }
                $element = $reader.Name
                if ($element -eq 'include-fragment' -and -not $reader.GetAttribute('fragment-id')) {
                    throw 'Missing fragment identifier.'
                }
                while ($reader.MoveToNextAttribute()) {
                    $text = $reader.Value
                    $lookup = 'Local'
                    $target = switch ("$element/$($reader.Name)") {
                        'include-fragment/fragment-id' { 'PolicyFragment' }
                        'set-backend-service/backend-id' { 'Backend' }
                        'authentication-certificate/certificate-id' { 'Certificate' }
                        'authentication-certificate/thumbprint' { $lookup='Thumbprint'; 'Certificate' }
                        'log-to-eventhub/logger-id' { 'Logger' }
                        'content/schema-id' { 'ServiceSchema' }
                        'validate-content/schema-id' { 'ServiceSchema' }
                        'get-authorization-context/provider-id' { 'CredentialProvider' }
                    }
                    if ($target) {
                        $key = if ($text -cmatch '\A[A-Za-z0-9_.@~-]+\z') { $text } else { $null }
                        $hints.Add(@{Target=$target;Key=$key;Lookup=$lookup})
                    }
                    foreach ($hint in Get-TextDependency $text) { $hints.Add($hint) }
                }
                [void]$reader.MoveToElement()
            } elseif ($reader.NodeType -in [Xml.XmlNodeType]::Text,[Xml.XmlNodeType]::CDATA) {
                foreach ($hint in Get-TextDependency $reader.Value) { $hints.Add($hint) }
            }
        }
    } catch { throw 'Invalid policy XML.' }
    finally { $reader.Dispose() }
    return $hints.ToArray()
}

function Get-ApimBackendReference {
    <#
    .SYNOPSIS
        Looks for named value placeholders in nested backend configuration in memory.
    #>
    [CmdletBinding()]
    param($Properties)
    $stack = [Collections.Generic.Stack[object]]::new()
    $stack.Push($Properties)
    while ($stack.Count) {
        $node = $stack.Pop()
        if ($node -is [string]) { Get-TextDependency $node }
        elseif ($node -is [Collections.IDictionary]) {
            foreach ($child in $node.psbase.Values) { $stack.Push($child) }
        } elseif ($node -is [array]) {
            foreach ($child in $node) { $stack.Push($child) }
        }
    }
}

function Add-InventoryEdge {
    param($Graph, $From, $To, $Kind, $Evidence, $Resolution, $LinkId)
    $key = "$From|$Kind|$To|$Resolution"
    if (-not $Graph.Contains($key)) {
        $Graph[$key] = [pscustomobject]@{
            From=$From; To=$To; Kind=$Kind; Required=if ($Resolution -eq 'RESOLVED') { $true } else { 'UNKNOWN' }
            Resolution=$Resolution; Provenance=@(); LinkIds=@()
        }
    }
    $edge = $Graph[$key]
    if ($Evidence -notin $edge.Provenance) { $edge.Provenance += $Evidence }
    if ($LinkId -and $LinkId -notin $edge.LinkIds) { $edge.LinkIds += $LinkId }
}

function Resolve-ApimRelationship {
    <#
    .SYNOPSIS
        Resolves one service at a time. Unmatched private hints never enter the graph.
    #>
    [CmdletBinding()]
    param($Resources, $Entries, $Hints, [string] $ServiceId)
    $graph = [ordered]@{}
    $index = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($type in $Resources.psbase.Keys) {
        if ($Entries[$type].IdentityKind -eq 'RelatedResource') { continue }
        foreach ($item in $Resources[$type]) {
            $index["Arm|$($item.ArmId)"] = $item.ArmId
            $keys = @("Local|$type|$($item.LocalId)")
            if ($type -eq 'NamedValue') { $keys += "Display|$type|$($item.Metadata['properties.displayName'])" }
            if ($type -eq 'Certificate' -and $item.Metadata['properties.thumbprint']) {
                $keys += "Thumbprint|$type|$($item.Metadata['properties.thumbprint'])"
            }
            foreach ($key in $keys) {
                if ($index.ContainsKey($key)) { $index[$key] = $null }
                else { $index.Add($key,$item.ArmId) }
            }
        }
    }
    foreach ($type in $Resources.psbase.Keys) {
        $entry = $Entries[$type]
        foreach ($item in $Resources[$type]) {
            $from = $item.ArmId
            if ($entry.IdentityKind -eq 'RelatedResource') {
                $resolution = if ($index.ContainsKey("Arm|$from")) { 'RESOLVED' } else { 'MISSING' }
                Add-InventoryEdge -Graph $graph -From $item.ParentId -To $from -Kind $type -Evidence 'View' -Resolution $resolution
                continue
            }
            if ($item.ParentId -and $type -notlike '*Link') {
                $resolution = if ($index.ContainsKey("Arm|$($item.ParentId)")) { 'RESOLVED' } else { 'MISSING' }
                Add-InventoryEdge -Graph $graph -From $from -To $item.ParentId -Kind 'Parent' -Evidence 'Hierarchy' -Resolution $resolution
            }
            $refs = @{}
            foreach ($field in $item.References.psbase.Keys) { $refs[$field] = $item.References[$field] }
            if ($type -eq 'Subscription') { $refs['properties.scope'] = $item.Metadata['properties.scope'] }
            foreach ($field in $refs.Keys) {
                $to = $refs[$field]
                if ($field -eq 'properties.scope') {
                    $trimmed = $to.TrimEnd('/')
                    if ($trimmed -eq '' -or [string]::Equals($trimmed, $ServiceId.TrimEnd('/'), [StringComparison]::OrdinalIgnoreCase)) {
                        $to = $ServiceId
                    } elseif ($to.StartsWith("$ServiceId/", [StringComparison]::OrdinalIgnoreCase)) {
                        $to = $trimmed
                    } else {
                        $to = $ServiceId + $trimmed
                    }
                } elseif (-not $to.StartsWith("$ServiceId/", [StringComparison]::OrdinalIgnoreCase)) {
                    $to = $ServiceId + $to
                }
                $resolution = if ($index.ContainsKey("Arm|$to")) { 'RESOLVED' } else { 'MISSING' }
                $kind = $field
                $origin = $from
                $link = $null
                if ($type -like '*Link') {
                    $link = $from
                    $origin = $item.ParentId
                    $kind = $type -replace 'Link$',''
                    if ($type -like 'Tag*') {
                        $origin,$to = $to,$origin
                        $kind = $entry.ReferenceFields[$field] + 'Tag'
                    }
                } elseif ($field -eq 'properties.scope' -and ($to -ieq "$ServiceId/apis" -or $to -ieq $ServiceId)) {
                    $kind = 'AllApis'
                    $resolution = 'RESOLVED'
                }
                Add-InventoryEdge -Graph $graph -From $origin -To $to -Kind $kind -Evidence $type -Resolution $resolution -LinkId $link
            }
        }
    }
    foreach ($hint in $Hints) {
        $key = "$($hint.Lookup)|$($hint.Target)|$($hint.Key)"
        $to = $null
        $resolution = if (-not $hint.Key) { 'DYNAMIC' }
                      elseif (-not $index.ContainsKey($key)) { 'MISSING' }
                      elseif (-not $index[$key]) { 'AMBIGUOUS' }
                      else { $to = $index[$key]; 'RESOLVED' }
        Add-InventoryEdge -Graph $graph -From $hint.From -To $to -Kind $hint.Target -Evidence $hint.Evidence -Resolution $resolution
    }
    return $graph.psbase.Values
}

Export-ModuleMember -Function Get-ApimPolicyReference,Get-ApimBackendReference,Resolve-ApimRelationship
