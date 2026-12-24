#Requires -Version 7.6
Set-StrictMode -Version Latest
foreach ($dependency in 'Configuration','Resource-Catalog','Resource-Identity','Inventory-Fields','Capabilities','Private-Storage') {
    Import-Module "$PSScriptRoot/$dependency.psm1" -Scope Local -ErrorAction Stop
}

function Assert-ApimInventoryDestination {
    <#
    .SYNOPSIS
        Checks both final and pending inventory names before discovery.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Directory)
    $config = Get-ApimConfiguration
    try {
        Assert-ApimPrivateDirectory $Directory
        foreach ($role in 'Source','Target') {
            $path = [IO.Path]::Combine($Directory,$config.Files[$role])
            foreach ($candidate in $path,($path + $config.Files.PendingSuffix)) {
                if ([IO.Path]::Exists($candidate) -or [IO.FileInfo]::new($candidate).LinkTarget) {
                    throw 'Occupied output.'
                }
            }
        }
    } catch { throw $config.Errors.OutputFailed }
}

function Get-TextDigest {
    param([string] $Text)
    $bytes = [Text.UTF8Encoding]::new($false,$true).GetBytes($Text)
    return Get-ApimByteDigest $bytes
}

function Get-PairDigest {
    param($Bodies)
    return Get-TextDigest ((Get-TextDigest $Bodies.Source) + (Get-TextDigest $Bodies.Target))
}

function Assert-Shape {
    param($Value, [string[]] $Fields)
    if ($Value -isnot [Collections.IDictionary] -or $Value.psbase.Count -ne $Fields.Count) { throw 'Invalid shape.' }
    foreach ($key in $Fields) {
        if (-not $Value.Contains($key)) { throw 'Missing field.' }
    }
}

function Assert-ScopedId {
    param($Value, [string] $Service)
    if ($Value -isnot [string]) { throw 'Invalid identity.' }
    if ([string]::Equals($Value,$Service,[StringComparison]::OrdinalIgnoreCase)) { return }
    if (-not $Value.StartsWith("$Service/",[StringComparison]::OrdinalIgnoreCase)) { throw 'Wrong scope.' }
    foreach ($segment in $Value.Substring($Service.Length+1).Split('/')) {
        if (-not (Test-ApimResourceSegment -Value $segment -AllowRevision)) { throw 'Invalid segment.' }
    }
}

function Assert-ResourceProjection {
    param($Item, $Entry, $Service, $Config)
    Assert-Shape $Item @('Type','LocalId','ArmId','ParentId','Scope','Metadata','References','FieldAvailability')
    if ($Item.Type -isnot [string] -or $Item.Type -cne $Entry.ResourceType -or
        $Item.Scope -isnot [string] -or $Item.Scope -cne $Entry.Scope -or
        -not (Test-ApimResourceSegment -Value $Item.LocalId -AllowRevision)) { throw 'Invalid resource.' }
    Assert-ScopedId $Item.ArmId $Service
    if (-not $Item.ArmId.EndsWith("/$($Item.LocalId)",[StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid ID.' }
    if ($Entry.ParentType) { Assert-ScopedId $Item.ParentId $Service }
    elseif ($null -ne $Item.ParentId -or $Item.ArmId -ne $Service) { throw 'Invalid service.' }

    $availability = $Item.FieldAvailability
    if ($availability -isnot [Collections.IDictionary]) { throw 'Invalid availability.' }
    $expected = @($Entry.MetadataFields) + @($Entry.ReferenceFields.psbase.Keys)
    foreach ($key in $Entry.RequiredFields) { if ($key -notin $expected) { $expected += $key } }
    if ($Entry.ResourceType -in 'ApiSchema','ServiceSchema') { $expected += 'properties.document' }
    Assert-Shape $availability $expected
    foreach ($section in 'Metadata','References') {
        $map = $Item[$section]
        if ($map -isnot [Collections.IDictionary]) { throw 'Invalid projection.' }
        foreach ($key in $map.psbase.Keys) {
            if (($section -eq 'Metadata' -and $key -cnotin $Entry.MetadataFields) -or
                ($section -eq 'References' -and -not $Entry.ReferenceFields.Contains($key)) -or
                $key -in $Entry.MemoryOnlyFields -or $availability[$key] -cne $Config.Availability.Present -or
                -not (Test-InventoryScalar -Path $key -Value $map[$key] -ServiceId $Service)) { throw 'Unexpected leaf.' }
        }
    }
    foreach ($key in $expected) {
        $state = $availability[$key]
        if ($state -isnot [string] -or $state -cnotin $Config.Availability.Values) { throw 'Invalid field state.' }
        if ($key -in $Entry.MemoryOnlyFields) {
            if ($state -cne $Config.Availability.MemoryOnly) { throw 'Invalid exclusion.' }
        } elseif ($state -ceq $Config.Availability.Present) {
            if (-not ($Item.Metadata.Contains($key) -or $Item.References.Contains($key))) { throw 'Missing leaf.' }
        } elseif ($state -cne $Config.Availability.Missing -or $key -in $Entry.RequiredFields) { throw 'Required leaf.' }
    }
}

function Test-ProjectionRoute {
    param([string] $Path,[string] $Service,[string] $Template,[switch] $Resource)
    $pattern = [regex]::Escape($Service)
    foreach ($segment in $Template.Split('/',[StringSplitOptions]::RemoveEmptyEntries)) {
        if ($segment -ceq '{apiId}') { $pattern += '/[^/]+' }
        elseif ($segment -cmatch '^\{\w+\}$') { $pattern += '/[^/;]+' }
        else { $pattern += '/' + [regex]::Escape($segment) }
    }
    if ($Resource) { $pattern += '/[^/]+' }
    return $Path -match ('\A' + $pattern + '\z')
}

function Assert-ProjectionRoute {
    param($Item,$Entry,$Service,$Entries)
    if (-not $Entry.ParentType) { return }
    $route = $Entry.Discovery.Path
    $parentRoute = $route.Substring(0,$route.LastIndexOf('/'))
    if (-not (Test-ProjectionRoute -Path $Item.ParentId -Service $Service -Template $parentRoute)) { throw 'Invalid parent route.' }
    if ($Entry.IdentityKind -eq 'Revision') {
        if ($Item.ParentId.Contains(';') -or $Item.Metadata['apiRevision'] -isnot [string] -or
            $Item.Metadata['apiRevision'] -cnotmatch '\A[0-9]+\z' -or
            $Item.Metadata['isCurrent'] -isnot [bool] -or
            $Item.ArmId -ine ("$($Item.ParentId);rev=$($Item.Metadata['apiRevision'])")) { throw 'Invalid revision route.' }
        return
    }
    if ($Entry.IdentityKind -eq 'RelatedResource') {
        $identityEntry = $Entries[$Entry.RelatedResourceType]
        $route = $identityEntry.Discovery.Path
    } else {
        $identityEntry = $Entry
        $expected = $Item.ParentId + $route.Substring($route.LastIndexOf('/')) + '/' + $Item.LocalId
        if ($expected -ine $Item.ArmId) { throw 'Invalid physical route.' }
    }
    if (-not (Test-ProjectionRoute -Path $Item.ArmId -Service $Service -Template $route -Resource) -or
        -not (Test-ApimResourceSegment -Value $Item.LocalId -AllowRevision:($identityEntry.ResourceType -eq 'Api')) -or
        ($identityEntry.ResourceType -eq 'Gateway' -and $Item.LocalId -eq 'managed') -or
        ($identityEntry.Detail -and $identityEntry.Detail.Path.EndsWith('/policies/policy') -and $Item.LocalId -cne 'policy')) {
        throw 'Invalid resource route.'
    }
}

function Assert-InventoryBody {
    param($Body, $Role, $Config, $Catalog)
    $keys = @('schemaVersion','runId','role','serviceIdentity','capturedAtUtc','status','capabilities',
        'collections','resources','relationships','relationshipState','issues')
    if ($Role -eq 'Target') { $keys += 'comparison' }
    Assert-Shape $Body $keys
    if ($Body.schemaVersion -isnot [long] -or $Body.schemaVersion -ne $Config.Schemas.Inventory -or
        $Body.role -isnot [string] -or $Body.role -cne $Role -or $Body.serviceIdentity -isnot [string] -or
        (Resolve-ApimServiceIdentity $Body.serviceIdentity).Path -cne $Body.serviceIdentity -or
        $Body.runId -isnot [string] -or [guid]::ParseExact($Body.runId,'D') -eq [guid]::Empty -or
        $Body.capturedAtUtc -isnot [string] -or -not $Body.capturedAtUtc.EndsWith('Z') -or
        $Body.status -isnot [string] -or $Body.status -cnotin 'COMPLETE','PARTIAL' -or
        $Body.relationshipState -isnot [string] -or $Body.relationshipState -cnotin 'COMPLETE','PARTIAL' -or
        $Body.resources -isnot [Collections.IDictionary] -or $Body.relationships -isnot [array]) { throw 'Invalid envelope.' }
    [void][datetime]::ParseExact($Body.capturedAtUtc,'O',[Globalization.CultureInfo]::InvariantCulture)
    Assert-Shape $Body.collections $Catalog.Resources.ResourceType
    $entries = @{}
    foreach ($entry in $Catalog.Resources) { $entries[$entry.ResourceType] = $entry }
    $complete = [Collections.Generic.List[string]]::new()
    $kinds = @('AllApis','Parent','Expression','properties.scope') + @($Catalog.Resources.ResourceType)
    foreach ($entry in $Catalog.Resources) {
        $type = $entry.ResourceType
        $kinds += @($entry.ReferenceFields.psbase.Keys)
        $row = $Body.collections[$type]
        Assert-Shape $row @('Type','Scope','State','Code','PageCount','ItemCount','Completeness')
        if ($row.Type -isnot [string] -or $row.Type -cne $type -or $row.Scope -isnot [string] -or
            $row.Scope -cne $entry.Scope -or $row.State -isnot [string] -or $row.State -cnotin $Config.CollectionStates.Values -or
            $row.PageCount -isnot [long] -or $row.PageCount -lt 0 -or $row.Completeness -isnot [bool] -or
            $row.Completeness -ne ($row.State -ceq $Config.CollectionStates.Complete)) { throw 'Invalid collection.' }
        if (-not $row.Completeness) {
            if ($null -ne $row.ItemCount -or $row.Code -isnot [string] -or $row.Code -cnotin $Config.Errors.Values) { throw 'Invalid gap.' }
            continue
        }
        $complete.Add($type)
        $items = $Body.resources[$type]
        if ($entry.AssessmentOnly -or $entry.ContractStatus -ne 'Documented' -or $null -ne $row.Code -or
            $items -isnot [array] -or $row.ItemCount -isnot [long] -or $row.ItemCount -ne $items.Count -or
            ($type -eq 'Service' -and $items.Count -ne 1)) { throw 'Invalid resource set.' }
        foreach ($item in $items) {
            Assert-ResourceProjection -Item $item -Entry $entry -Service $Body.serviceIdentity -Config $Config
            Assert-ProjectionRoute -Item $item -Entry $entry -Service $Body.serviceIdentity -Entries $entries
        }
    }
    Assert-Shape $Body.resources $complete.ToArray()
    $provenance = @('Hierarchy','Policy','View') + @($Catalog.Resources.ResourceType)
    foreach ($edge in $Body.relationships) {
        Assert-Shape $edge @('From','To','Kind','Required','Resolution','Provenance','LinkIds')
        Assert-ScopedId $edge.From $Body.serviceIdentity
        if ($null -ne $edge.To) { Assert-ScopedId $edge.To $Body.serviceIdentity }
        if ($edge.Kind -isnot [string] -or $edge.Kind -cnotin $kinds -or
            $edge.Resolution -isnot [string] -or $edge.Resolution -cnotin 'RESOLVED','MISSING','DYNAMIC','AMBIGUOUS' -or
            $edge.LinkIds -isnot [array] -or $edge.Provenance -isnot [array]) { throw 'Invalid edge.' }
        if ($edge.Resolution -eq 'RESOLVED') {
            if (-not $edge.To -or $edge.Required -isnot [bool] -or -not $edge.Required) { throw 'Invalid dependency.' }
        } elseif ($edge.Required -isnot [string] -or $edge.Required -cne 'UNKNOWN') { throw 'Invalid dependency gap.' }
        foreach ($id in $edge.LinkIds) { Assert-ScopedId $id $Body.serviceIdentity }
        foreach ($origin in $edge.Provenance) {
            if ($origin -isnot [string] -or $origin -cnotin $provenance) { throw 'Invalid provenance.' }
        }
    }
}

function Assert-SameJson {
    param($Left, $Right)
    $a = [Text.Json.JsonDocument]::Parse((ConvertTo-Json -InputObject $Left -Depth 32 -Compress -WarningAction Stop))
    try {
        $b = [Text.Json.JsonDocument]::Parse((ConvertTo-Json -InputObject $Right -Depth 32 -Compress -WarningAction Stop))
        try {
            if (-not [Text.Json.JsonElement]::DeepEquals($a.RootElement,$b.RootElement)) { throw 'Invalid evidence.' }
        } finally { $b.Dispose() }
    } finally { $a.Dispose() }
}

function Assert-InventoryPairContent {
    param($Bodies, [ref] $Validated)
    $config = Get-ApimConfiguration
    $catalog = Get-ApimResourceCatalog
    $pair = @{}
    $options = [Text.Json.JsonDocumentOptions]::new()
    $options.AllowDuplicateProperties = $false
    foreach ($role in 'Source','Target') {
        [Text.Json.JsonDocument]::Parse([string]$Bodies[$role],$options).Dispose()
        $body = ConvertFrom-Json -InputObject $Bodies[$role] -AsHashtable -DateKind String -NoEnumerate -ErrorAction Stop
        Assert-InventoryBody -Body $body -Role $role -Config $config -Catalog $catalog
        $pair[$role] = $body
    }
    if ($pair.Source.serviceIdentity -eq $pair.Target.serviceIdentity -or $pair.Source.runId -cne $pair.Target.runId -or
        $pair.Source.capturedAtUtc -cne $pair.Target.capturedAtUtc -or $pair.Source.status -cne $pair.Target.status) { throw 'Mixed pair.' }
    $views = @{}
    foreach ($role in 'Source','Target') {
        $views[$role] = @{Collections=$pair[$role].collections; Resources=$pair[$role].resources; RelationshipState=$pair[$role].relationshipState}
    }
    $assessment = Get-ApimCapabilityAssessment -Source $views.Source -Target $views.Target
    foreach ($role in 'Source','Target') {
        Assert-SameJson $pair[$role].capabilities $assessment[$role].Capabilities
        Assert-SameJson $pair[$role].issues $assessment[$role].Issues
    }
    Assert-SameJson $pair.Target.comparison $assessment.Comparison
    if ($assessment.Comparison.HasGaps -and $pair.Source.status -eq $config.CollectionStates.Complete) { throw 'Hidden gap.' }
    if ($null -ne $Validated) { $Validated.Value = $pair }
}

function Publish-InventoryFile {
    param($Pending, $Path)
    [IO.File]::Move($Pending,$Path,$false)
}

function Write-ApimInventoryPair {
    <#
    .SYNOPSIS
        Validates both private projections and commits each file without replacing existing data.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Inventory, [Parameter(Mandatory)][string] $Directory,
        [Parameter(Mandatory)][string] $SourceId, [Parameter(Mandatory)][string] $TargetId,
        [scriptblock] $OnErrorDetail = $null)
    $config = Get-ApimConfiguration
    try {
        Assert-ApimInventoryDestination $Directory
        $id = [guid]::NewGuid().ToString('D')
        $now = [datetime]::UtcNow.ToString('O')
        $bodies = @{}
        $paths = @{}
        $digests = @{}
        foreach ($role in 'Source','Target') {
            $side = $Inventory[$role]
            $body = [ordered]@{
                schemaVersion=$config.Schemas.Inventory; runId=$id; role=$role
                serviceIdentity=if ($role -eq 'Source') { $SourceId } else { $TargetId }
                capturedAtUtc=$now; status=$Inventory.Status; capabilities=$side.Capabilities
                collections=$side.Collections; resources=$side.Resources; relationships=$side.Relationships
                relationshipState=$side.RelationshipState; issues=$side.Issues
            }
            if ($role -eq 'Target') { $body.comparison = $Inventory.Comparison }
            $bodies[$role] = ConvertTo-Json -InputObject $body -Depth 32 -Compress -WarningAction Stop -ErrorAction Stop
            $paths[$role] = [IO.Path]::Combine($Directory,$config.Files[$role])
        }
        Assert-InventoryPairContent $bodies
        $digest = Get-PairDigest $bodies
        foreach ($role in 'Source','Target') {
            $pending = $paths[$role] + $config.Files.PendingSuffix
            $text = $bodies[$role].Substring(0,$bodies[$role].Length-1) + ',"pairSha256":"' + $digest + '"}'
            $writer = Open-ApimPrivateWriter $pending
            try {
                $writer.Write($text)
                $writer.Flush()
                $writer.BaseStream.Flush($true)
            } finally { $writer.Dispose() }
            $digests[$role] = Get-TextDigest $text
        }
        foreach ($role in 'Source','Target') {
            $pending = $paths[$role] + $config.Files.PendingSuffix
            Assert-ApimPrivateDirectory $Directory
            Assert-ApimFileDigest -Path $pending -Digest $digests[$role]
            Publish-InventoryFile -Pending $pending -Path $paths[$role]
        }
        Assert-ApimPrivateDirectory $Directory
        foreach ($role in 'Source','Target') {
            Assert-ApimFileDigest -Path $paths[$role] -Digest $digests[$role]
            if ([IO.Path]::Exists($paths[$role] + $config.Files.PendingSuffix)) { throw 'Pending output.' }
        }
    } catch {
        if ($null -ne $OnErrorDetail) { $OnErrorDetail.Invoke($config.Errors.OutputFailed) }
        throw $config.Errors.OutputFailed
    }
}

function Test-ApimInventoryPair {
    <#
    .SYNOPSIS
        Checks private file permissions, pair integrity and the current inventory schema offline.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string] $Directory, [ref] $Data)
    if ($null -ne $Data) { $Data.Value = $null }
    try {
        Assert-ApimPrivateDirectory $Directory
        $config = Get-ApimConfiguration
        $bodies = @{}
        $digest = $null
        foreach ($role in 'Source','Target') {
            $path = [IO.Path]::Combine($Directory,$config.Files[$role])
            if ([IO.Path]::Exists($path + $config.Files.PendingSuffix)) { return $false }
            Assert-ApimPrivateAccess ([IO.FileInfo]::new($path))
            $text = [Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($path))
            if ($text -cnotmatch ',"pairSha256":"([a-f0-9]{64})"\}\z') { return $false }
            if ($digest -and $digest -cne $Matches[1]) { return $false }
            $digest = $Matches[1]
            $bodies[$role] = $text.Substring(0,$text.Length-$Matches[0].Length) + '}'
        }
        if ((Get-PairDigest $bodies) -cne $digest) { return $false }
        # Keep the validated snapshot in memory. Never reopen a path after validation.
        $pair = $null
        Assert-InventoryPairContent -Bodies $bodies -Validated ([ref]$pair)
        if ($null -ne $Data) {
            $pair.Digest = $digest
            $Data.Value = $pair
        }
        return $true
    } catch { return $false }
}
Export-ModuleMember -Function Assert-ApimInventoryDestination,Write-ApimInventoryPair,Test-ApimInventoryPair
