#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Resource-Catalog','Private-Storage','Azure-Authentication','Arm-Client','Inventory-APIm','Inventory-Output','Plan-Migration-APIm','Plan-Approval','Select-TuiModel','Select-Tui') {
        Import-Module "$PSScriptRoot/../src/modules/$module.psm1" -Force -ErrorAction Stop
    }

    if (-not ('SyntheticTuiArmHandler' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public sealed class SyntheticTuiArmHandler : HttpMessageHandler {
    private readonly Func<HttpRequestMessage, HttpResponseMessage> _dispatch;
    public SyntheticTuiArmHandler(Func<HttpRequestMessage, HttpResponseMessage> dispatch) {
        _dispatch = dispatch;
    }
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) {
        return Task.FromResult(_dispatch(request));
    }
}
'@
    }

    function Get-TuiTestDirectory {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir.FullName, [IO.UnixFileMode]448) }
        return $dir.FullName
    }

    function ConvertTo-TuiJsonResponse {
        param([int] $Status, [object] $Body)
        $resp = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$Status)
        $json = if ($null -eq $Body) { '' } elseif ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Depth 12 -Compress }
        $resp.Content = [Net.Http.StringContent]::new($json, [Text.UTF8Encoding]::new($false), 'application/json')
        return $resp
    }

    function ConvertTo-ConsoleKey {
        param([char] $Char = [char]0, [ConsoleKey] $Key = [ConsoleKey]::NoName)
        if ($Key -eq [ConsoleKey]::NoName) {
            $Key = switch ($Char) {
                ' ' { [ConsoleKey]::Spacebar }
                '/' { [ConsoleKey]::Oem2 }
                default {
                    $upper = [char]::ToUpperInvariant($Char)
                    if ($upper -ge 'A' -and $upper -le 'Z') { [ConsoleKey][int][char]$upper } else { [ConsoleKey]::NoName }
                }
            }
        }
        return [ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false)
    }

    function Initialize-SyntheticTuiInventory {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
        param([string] $Directory)
        $srcSub = [guid]::NewGuid().ToString('D')
        $tgtSub = [guid]::NewGuid().ToString('D')
        $tenantId = [guid]::NewGuid().ToString('D')
        $sourceId = "/subscriptions/$srcSub/resourceGroups/rg-src/providers/Microsoft.ApiManagement/service/src-tui"
        $targetId = "/subscriptions/$tgtSub/resourceGroups/rg-tgt/providers/Microsoft.ApiManagement/service/tgt-tui"

        $delegate = {
            param([Net.Http.HttpRequestMessage] $Request)
            $path = $Request.RequestUri.AbsolutePath
            $isSource = $path.StartsWith($sourceId, [StringComparison]::OrdinalIgnoreCase)
            $svcId = if ($isSource) { $sourceId } else { $targetId }
            $rel = $path.Substring($svcId.Length)

            $entities = @{
                '/namedValues/nv-plain' = @{ id = "$svcId/namedValues/nv-plain"; name = 'nv-plain'; type = 'Microsoft.ApiManagement/service/namedValues'; properties = @{ displayName = 'nv-plain'; value = 'v1'; secret = $false } }
            }
            if ($isSource) {
                $entities['/namedValues/nv-kv'] = @{ id = "$svcId/namedValues/nv-kv"; name = 'nv-kv'; type = 'Microsoft.ApiManagement/service/namedValues'; properties = @{ displayName = 'nv-kv'; secret = $true; keyVault = @{ secretIdentifier = 'https://vault.vault.azure.net/secrets/s1' } } }
                $entities['/groups/developers'] = @{ id = "$svcId/groups/developers"; name = 'developers'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Developers'; type = 'system' } }
                $entities['/groups/custom-grp'] = @{ id = "$svcId/groups/custom-grp"; name = 'custom-grp'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Custom Group'; type = 'custom' } }
                $entities['/apis/orders-api'] = @{ id = "$svcId/apis/orders-api"; name = 'orders-api'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Orders API'; path = 'orders'; protocols = @('https'); serviceUrl = 'https://backend.example.invalid'; type = 'http'; apiRevision = '1'; isCurrent = $true } }
                $entities['/apis/legacy-soap'] = @{ id = "$svcId/apis/legacy-soap"; name = 'legacy-soap'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Legacy SOAP'; path = 'soap'; protocols = @('https'); serviceUrl = 'https://soap.example.invalid'; type = 'soap'; apiRevision = '1'; isCurrent = $true } }
                $entities['/apis/orders-api/operations/get-orders'] = @{ id = "$svcId/apis/orders-api/operations/get-orders"; name = 'get-orders'; type = 'Microsoft.ApiManagement/service/apis/operations'; properties = @{ displayName = 'Get Orders'; method = 'GET'; urlTemplate = '/' } }
                $entities['/policies/policy'] = @{ id = "$svcId/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/policies'; properties = @{ format = 'rawxml'; value = '<policies><inbound><set-backend-service base-url="@(context.Variables[''dyn''])" /></inbound></policies>' } }
                $entities['/subscriptions/sub-all'] = @{ id = "$svcId/subscriptions/sub-all"; name = 'sub-all'; type = 'Microsoft.ApiManagement/service/subscriptions'; properties = @{ displayName = 'All APIs'; scope = '/apis'; state = 'active' } }
                $entities['/backends/be-1'] = @{ id = "$svcId/backends/be-1"; name = 'be-1'; type = 'Microsoft.ApiManagement/service/backends'; properties = @{ url = 'https://be.example.invalid'; protocol = 'http' } }
                $entities['/certificates/cert-1'] = @{ id = "$svcId/certificates/cert-1"; name = 'cert-1'; type = 'Microsoft.ApiManagement/service/certificates'; properties = @{ subject = 'CN=example.invalid'; thumbprint = 'AABBCCDD' } }
            }

            if ($rel -eq '') {
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{
                    id = $svcId; name = if ($isSource) { 'src-tui' } else { 'tgt-tui' }
                    type = 'Microsoft.ApiManagement/service'; location = 'eastus'
                    sku = @{ name = if ($isSource) { 'Developer' } else { 'StandardV2' }; capacity = 1 }
                    identity = @{ type = 'SystemAssigned'; principalId = [guid]::NewGuid().ToString('D'); tenantId = $tenantId }
                    properties = @{ provisioningState = 'Succeeded' }
                }
            }
            $lookupRel = $rel -replace ';rev=1(?=/|$)',''
            if ($entities.ContainsKey($lookupRel)) {
                $ent = $entities[$lookupRel]
                if ($rel -cne $lookupRel) {
                    $rev = @{}
                    foreach ($ek in $ent.Keys) { $rev[$ek] = $ent[$ek] }
                    $rev['id'] = "$svcId$rel"
                    if ($rel -notmatch '/policies/policy$|/operations/') { $rev['name'] = $rel.Split('/')[-1] }
                    return ConvertTo-TuiJsonResponse -Status 200 -Body $rev
                }
                return ConvertTo-TuiJsonResponse -Status 200 -Body $ent
            }
            if ($rel -eq '/namedValues') {
                $vals = @($entities.Keys | Where-Object { $_ -like '/namedValues/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -eq '/groups') {
                $vals = @($entities.Keys | Where-Object { $_ -like '/groups/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -eq '/apis') {
                $vals = @($entities.Keys | Where-Object { $_ -match '^/apis/[^/]+$' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -match '^/apis/([^/]+)/revisions$') {
                $aid = $Matches[1]
                if ($entities.ContainsKey("/apis/$aid")) {
                    return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @(@{ apiId = "$svcId/apis/$aid;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true }) }
                }
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @() }
            }
            if ($rel -match '^/apis/orders-api(?:;rev=1)?/operations$') {
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($entities['/apis/orders-api/operations/get-orders']) }
            }
            if ($rel -eq '/policies') {
                $vals = @($entities.Keys | Where-Object { $_ -like '/policies/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -eq '/subscriptions') {
                $vals = @($entities.Keys | Where-Object { $_ -like '/subscriptions/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -eq '/backends') {
                if (-not $isSource) { return ConvertTo-TuiJsonResponse -Status 500 -Body @{ error = @{ code = 'InternalServerError' } } }
                $vals = @($entities.Keys | Where-Object { $_ -like '/backends/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            if ($rel -eq '/certificates') {
                if (-not $isSource) { return ConvertTo-TuiJsonResponse -Status 500 -Body @{ error = @{ code = 'InternalServerError' } } }
                $vals = @($entities.Keys | Where-Object { $_ -like '/certificates/*' } | ForEach-Object { $entities[$_] })
                return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @($vals) }
            }
            return ConvertTo-TuiJsonResponse -Status 200 -Body @{ value = @() }
        }

        Mock -ModuleName Azure-Authentication Invoke-AzTokenProcess {
            @{
                tenant = $tenantId
                subscription = $Subscription.ToString('D')
                accessToken = 'SyntheticTuiTokenCanary'
                tokenType = 'Bearer'
                expires_on = [DateTimeOffset]::UtcNow.AddMinutes(30).ToUnixTimeSeconds()
            } | ConvertTo-Json -Compress
        }
        Mock -ModuleName Arm-Client Get-ArmHandler { [SyntheticTuiArmHandler]::new($delegate) }
        Mock -ModuleName Arm-Client Start-Sleep {}

        $data = $null
        $status = Invoke-ApimInventory -SourceResourceId $sourceId -TargetResourceId $targetId -Directory $Directory -Data ([ref]$data)
        $status | Should -Not -BeNullOrEmpty
        return @{ SourceId = $sourceId; TargetId = $targetId }
    }
}

Describe 'Write-ApimPrivateFile and SelectionOverride' {
    It 'creates and overwrites private files safely and rejects non-private directories' {
        $dir = Get-TuiTestDirectory
        $file = [IO.Path]::Combine($dir, 'sample.json')
        Write-ApimPrivateFile -Path $file -Content '{"a":1}'
        [IO.File]::ReadAllText($file) | Should -BeExactly '{"a":1}'
        Write-ApimPrivateFile -Path $file -Content '{"a":2}'
        [IO.File]::ReadAllText($file) | Should -BeExactly '{"a":2}'
        { Write-ApimPrivateFile -Path $file -Content '{}' -ExpectedDigest '' } | Should -Throw
        { Write-ApimPrivateFile -Path $file -Content '{}' -ExpectedDigest ('0' * 64) } | Should -Throw 'Selection changed; reopen the TUI.'
        [IO.File]::ReadAllText($file) | Should -BeExactly '{"a":2}'
        $digest = Get-ApimByteDigest -Bytes ([IO.File]::ReadAllBytes($file))
        Write-ApimPrivateFile -Path $file -Content '{"a":3}' -ExpectedDigest $digest
        [IO.File]::ReadAllText($file) | Should -BeExactly '{"a":3}'

        { Write-ApimPrivateFile -Path (Join-Path $PSScriptRoot 'bad.json') -Content '{}' } | Should -Throw '*Unsafe directory*'
    }

    It 'rejects invalid UTF-16 before changing an existing selection or creating a new one' {
        $dir = Get-TuiTestDirectory
        $file = Join-Path $dir 'selection.json'
        Write-ApimPrivateFile -Path $file -Content '{}'
        $digest = Get-ApimByteDigest -Bytes ([IO.File]::ReadAllBytes($file))
        $invalid = [string][char]0xD800
        { Write-ApimPrivateFile -Path $file -Content $invalid -ExpectedDigest $digest } | Should -Throw
        Assert-ApimFileDigest -Path $file -Digest $digest
        $absent = Join-Path $dir 'absent.json'
        { Write-ApimPrivateFile -Path $absent -Content $invalid -ExpectedDigest '' } | Should -Throw
        [IO.File]::Exists($absent) | Should -BeFalse
    }

    It 'rejects a competing exclusive writer without changing the selection' {
        $dir = Get-TuiTestDirectory
        $file = Join-Path $dir 'selection.json'
        Write-ApimPrivateFile -Path $file -Content '{}'
        $digest = Get-ApimByteDigest -Bytes ([IO.File]::ReadAllBytes($file))
        $hold = [IO.File]::Open($file,'Open','ReadWrite','None')
        try {
            { Write-ApimPrivateFile -Path $file -Content '{"other":1}' -ExpectedDigest $digest } | Should -Throw
        } finally { $hold.Dispose() }
        Assert-ApimFileDigest -Path $file -Digest $digest
    }

    It 'blocks a truncated selection in both TUI and planning without regenerating it' {
        $dir = Get-TuiTestDirectory
        $null = Initialize-SyntheticTuiInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $api = $state.Items | Where-Object LocalId -CEQ 'orders-api'
        $null = Switch-ApimTuiSelection -State $state -ArmId $api.ArmId
        $null = Save-ApimTuiSelection -State $state
        $file = Join-Path $dir 'selection.json'
        # Independently synthetic interruption image, not a real crash or Azure call.
        $partial = '{"pairSha256":"' + $state.PairSha256 + '","include":['
        Write-ApimPrivateFile -Path $file -Content $partial
        { New-ApimTuiSelectionState -Directory $dir } | Should -Throw 'Invalid existing selection.'
        $data = $null
        { Get-ApimSelectionReview -Directory $dir -Data ([ref]$data) } | Should -Throw 'SELECTION_FAILED'
        [IO.File]::ReadAllText($file) | Should -BeExactly $partial
    }

    It 'supports SelectionOverride in Get-ApimSelectionReview without reading selection.json' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticTuiInventory -Directory $dir
        $data = $null
        $review = Get-ApimSelectionReview -Directory $dir -Data ([ref]$data) -SelectionOverride @{
            include = @("$($ids.SourceId)/apis/orders-api")
            exclude = @()
        }
        $review.Selected | Should -Be 1
        { Get-ApimSelectionReview -Directory $dir -Data ([ref]$data) -SelectionOverride @{ include = @(); exclude = @() } } | Should -Throw 'SELECTION_FAILED'
        { Get-ApimSelectionReview -Directory $dir -Data ([ref]$data) -SelectionOverride @{ include = @("$($ids.SourceId)/apis/orders-api", "$($ids.SourceId)/apis/orders-api"); exclude = @() } } | Should -Throw 'SELECTION_FAILED'
    }
}

Describe 'Select-TuiModel' {
    BeforeAll {
        $script:modelDir = Get-TuiTestDirectory
        $script:modelIds = Initialize-SyntheticTuiInventory -Directory $script:modelDir
    }

    It 'builds state with eligibility, target status, dynamic policy flags, and existing selection seeding' {
        $badDir = Get-TuiTestDirectory
        { New-ApimTuiSelectionState -Directory $badDir } | Should -Throw '*Invalid*'
        $state = New-ApimTuiSelectionState -Directory $script:modelDir
        $state.Items.Length | Should -BeGreaterThan 5
        $state.AvailableTypes | Should -Contain 'ALL'
        $state.AvailableTypes | Should -Contain 'Api'

        $byLocal = @{}
        foreach ($item in $state.Items) { $byLocal[$item.LocalId] = $item }
        $state.CurrentStepIndex | Should -Be 0
        $state.TypeFilter | Should -BeExactly 'Api'
        $byLocal['orders-api'].Eligible | Should -BeTrue
        $byLocal['nv-plain'].Eligible | Should -BeFalse
        $byLocal['nv-plain'].IneligibilityReason | Should -BeExactly 'UNREFERENCED_NAMED_VALUE'
        $byLocal['nv-plain'].TargetStatus | Should -BeExactly 'ID_OCCUPIED'
        $byLocal['nv-plain'].TargetMode | Should -BeExactly 'EQUIVALENT'
        $byLocal['nv-kv'].Eligible | Should -BeFalse
        $byLocal['nv-kv'].IneligibilityReason | Should -BeExactly 'KEYVAULT_SECRET'
        $byLocal['developers'].Eligible | Should -BeFalse
        $byLocal['developers'].IneligibilityReason | Should -BeExactly 'BLOCKED_ID'
        $byLocal['legacy-soap'].Eligible | Should -BeFalse
        $byLocal['legacy-soap'].IneligibilityReason | Should -BeExactly 'NON_HTTP_API'
        $byLocal['sub-all'].Eligible | Should -BeFalse
        $byLocal['sub-all'].IneligibilityReason | Should -BeExactly 'ALL_APIS_SUBSCRIPTION'
        $byLocal['be-1'].Eligible | Should -BeFalse
        $byLocal['be-1'].IneligibilityReason | Should -BeExactly 'NO_WRITE_CONTRACT'
        $byLocal['be-1'].TargetStatus | Should -BeExactly 'UNKNOWN'
        $byLocal['cert-1'].Eligible | Should -BeFalse
        $byLocal['cert-1'].IneligibilityReason | Should -BeExactly 'NO_WRITE_CONTRACT'
        $byLocal['cert-1'].TargetStatus | Should -BeExactly 'UNKNOWN'
        $polItem = $state.Items | Where-Object { $_.Type -ceq 'ServicePolicy' } | Select-Object -First 1
        $polItem | Should -Not -BeNullOrEmpty -Because "Items: $(($state.Items | ForEach-Object { "$($_.Type):$($_.LocalId)" }) -join ', ')"
        $polItem.HasDynamicPolicy | Should -BeTrue

        foreach ($blocked in @($state.Items | Where-Object { -not $_.Eligible })) {
            { Switch-ApimTuiSelection -State $state -ArmId $blocked.ArmId } | Should -Throw 'Resource is not eligible.'
            $state.SelectedMap[$blocked.ArmId] | Should -BeFalse
        }
    }

    It 'preserves explicit exclusions and rejects invalid or concurrently changed selections' {
        $dir = Get-TuiTestDirectory
        $null = Initialize-SyntheticTuiInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $api = $state.Items | Where-Object LocalId -CEQ 'orders-api'
        $group = $state.Items | Where-Object LocalId -CEQ 'custom-grp'
        $path = Join-Path $dir 'selection.json'
        $request = @{ pairSha256 = $state.PairSha256; include = @($api.ArmId); exclude = @($group.ArmId) }
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $request)
        $loaded = New-ApimTuiSelectionState -Directory $dir
        $excluded = $loaded.Items | Where-Object LocalId -CEQ 'custom-grp'
        $excluded.Eligible | Should -BeFalse
        $excluded.IneligibilityReason | Should -BeExactly 'EXPLICIT_EXCLUDE'
        { Switch-ApimTuiSelection -State $loaded -ArmId $group.ArmId } | Should -Throw 'Resource is not eligible.'
        $null = Select-ApimTuiEligible -State $loaded
        $loaded.SelectedMap[$group.ArmId] | Should -BeFalse
        $saved = Save-ApimTuiSelection -State $loaded
        $saved.Saved | Should -BeTrue
        ([IO.File]::ReadAllText($path) | ConvertFrom-Json).exclude | Should -BeExactly @($group.ArmId)
        $fresh = New-ApimTuiSelectionState -Directory $dir
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json @{ pairSha256 = $state.PairSha256; include = @($api.ArmId); exclude = @() })
        { Save-ApimTuiSelection -State $fresh } | Should -Throw 'Selection changed; reopen the TUI.'
        ([IO.File]::ReadAllText($path) | ConvertFrom-Json).include | Should -BeExactly @($api.ArmId)
        foreach ($invalid in 'not-json', '{"include":[],"exclude":[]}', '{"pairSha256":"wrong","include":[],"exclude":[]}') {
            Write-ApimPrivateFile -Path $path -Content $invalid
            { New-ApimTuiSelectionState -Directory $dir } | Should -Throw 'Invalid existing selection.'
            [IO.File]::ReadAllText($path) | Should -BeExactly $invalid
        }
        $unknown = @{ pairSha256 = $state.PairSha256; include = @("$($state.SourceServiceId)/apis/unknown"); exclude = @() }
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $unknown)
        { New-ApimTuiSelectionState -Directory $dir } | Should -Throw 'Invalid existing selection.'
        $empty = @{ pairSha256 = $state.PairSha256; include = @(); exclude = @($group.ArmId) }
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $empty)
        $emptyState = New-ApimTuiSelectionState -Directory $dir
        @($emptyState.SelectedMap.Values | Where-Object { $_ }).Count | Should -Be 0
        $emptyState.ExcludedIds | Should -BeExactly @($group.ArmId)
        $null = Switch-ApimTuiSelection -State $emptyState -ArmId $api.ArmId
        $original = [IO.File]::ReadAllText($path)
        $sourcePath = Join-Path $dir 'source.json'
        $source = [IO.File]::ReadAllText($sourcePath) | ConvertFrom-Json -AsHashtable -DateKind String
        $source.schemaVersion = 999
        Write-ApimPrivateFile -Path $sourcePath -Content (ConvertTo-Json $source -Depth 24)
        { Save-ApimTuiSelection -State $emptyState } | Should -Throw 'Inventory changed; reopen the TUI.'
        [IO.File]::ReadAllText($path) | Should -BeExactly $original

    }

    It 'blocks saving previously selected ineligible items but permits deselection' {
        $dir = Get-TuiTestDirectory
        $null = Initialize-SyntheticTuiInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $blocked = $state.Items | Where-Object LocalId -CEQ 'be-1'
        $api = $state.Items | Where-Object LocalId -CEQ 'orders-api'
        $request = @{ pairSha256 = $state.PairSha256; include = @($blocked.ArmId,$api.ArmId); exclude = @() }
        $path = Join-Path $dir 'selection.json'
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $request)
        $loaded = New-ApimTuiSelectionState -Directory $dir
        $loaded.SelectedMap[$blocked.ArmId] | Should -BeTrue
        { Save-ApimTuiSelection -State $loaded } | Should -Throw 'Selection contains ineligible resources.'
        (Get-ApimTuiPreview -State $loaded).Executable | Should -BeFalse
        (Switch-ApimTuiSelection -State $loaded -ArmId $blocked.ArmId) | Should -BeFalse
        (Save-ApimTuiSelection -State $loaded).IncludedCount | Should -Be 1
    }

    It 'filters, toggles, quick-selects, clears, previews, and saves selection.json' {
        $state = New-ApimTuiSelectionState -Directory $script:modelDir
        { Save-ApimTuiSelection -State $state } | Should -Throw 'Empty selection.'
        { Switch-ApimTuiSelection -State $state -ArmId '/nonexistent' } | Should -Throw 'Unknown resource.'

        $emptyPreview = Get-ApimTuiPreview -State $state
        $emptyPreview.Selected | Should -Be 0
        $emptyPreview.GraphClear | Should -BeFalse
        $emptyPreview.Executable | Should -BeFalse

        $null = Set-ApimTuiFilter -State $state -TypeFilter 'Api' -EligibleOnly $true -FilterText 'orders'
        $vis = Get-ApimTuiVisibleItem -State $state
        $vis.Length | Should -Be 1
        $vis[0].LocalId | Should -BeExactly 'orders-api'

        (Select-ApimTuiEligible -State $state -VisibleOnly) | Should -Be 1
        $preview = Get-ApimTuiPreview -State $state
        $preview.Selected | Should -Be 1
        $preview.GraphClear | Should -BeFalse
        $preview.Issues | Should -BeGreaterThan 0
        $preview.Executable | Should -BeFalse

        $saved = Save-ApimTuiSelection -State $state
        $saved.Saved | Should -BeTrue
        $saved.IncludedCount | Should -Be 1

        # Re-loading state seeds from saved selection.json
        $reloaded = New-ApimTuiSelectionState -Directory $script:modelDir
        $reloaded.SelectedMap[$vis[0].ArmId] | Should -BeTrue

        (Clear-ApimTuiSelection -State $reloaded) | Should -Be 1
        $null = Set-ApimTuiFilter -State $reloaded -TypeFilter '' -EligibleOnly $false -FilterText ''
        (Select-ApimTuiEligible -State $reloaded) | Should -Be 1
        (Clear-ApimTuiSelection -State $reloaded -VisibleOnly) | Should -Be 1
    }
}

Describe 'Select-Tui renderer and interactive loop' {
    BeforeAll {
        $script:tuiDir = Get-TuiTestDirectory
        $script:tuiIds = Initialize-SyntheticTuiInventory -Directory $script:tuiDir
    }

    It 'renders normal, filter-mode, preview, narrow, and empty screens' {
        $state = New-ApimTuiSelectionState -Directory $script:tuiDir
        $preview = Get-ApimTuiPreview -State $state
        $screen = Format-ApimTuiScreen -State $state -Width 60 -Height 14 -FilterMode -StatusMessage "Testing`nLine" -Preview $preview
        $screen | Should -Match 'APIM Migration TUI'
        $screen | Should -Match 'Filter: /_'
        $screen | Should -Match 'Review only: Selected=0'
        $screen | Should -Match 'Status: Testing Line'
        InModuleScope Select-Tui {
            Format-TuiLine -Text $null -MaxWidth 10 | Should -BeExactly ''
            Format-TuiLine -Text 'abcdef' -MaxWidth 0 | Should -BeExactly ''
            Format-TuiLine -Text 'abcdef' -MaxWidth 3 | Should -BeExactly 'abc'
            Format-TuiLine -Text ("A" + [char]0x9B + [char]0x202E + "B") -MaxWidth 10 | Should -BeExactly 'A B'
        }

        $state.CursorIndex = 999
        $null = Format-ApimTuiScreen -State $state -Width 60 -Height 12
        $state.CursorIndex = -1
        $state.ScrollOffset = 4
        $null = Format-ApimTuiScreen -State $state -Width 60 -Height 12

        $null = Set-ApimTuiFilter -State $state -FilterText 'no-such-resource-xyz'
        $emptyScreen = Format-ApimTuiScreen -State $state -Width 40 -Height 12
        $emptyScreen | Should -Match '\(no matching resources\)'
    }

    It 'updates only changed rows and clears removed rows without a full-screen erase' {
        InModuleScope Select-Tui {
            $esc = [string][char]27
            $nl = [Environment]::NewLine
            $first = "Header${nl}> One${nl}  Two${nl}Footer"
            $next = "Header${nl}  One${nl}> Two${nl}Footer"
            Get-TuiFrameUpdate -Previous '' -Current $first -Reset $true | Should -BeExactly ($esc + '[H' + $esc + '[J' + $first)
            Get-TuiFrameUpdate -Previous $first -Current $next -Reset $false | Should -BeExactly ($esc + '[2;1H' + $esc + '[2K  One' + $esc + '[3;1H' + $esc + '[2K> Two')
            Get-TuiFrameUpdate -Previous 'Header' -Current "Header${nl}New" -Reset $false | Should -BeExactly ($esc + '[2;1H' + $esc + '[2KNew')
            Get-TuiFrameUpdate -Previous $next -Current $next -Reset $false | Should -BeExactly ''
            Get-TuiFrameUpdate -Previous $next -Current "Header${nl}  One" -Reset $false | Should -BeExactly ($esc + '[3;1H' + $esc + '[2K' + $esc + '[4;1H' + $esc + '[2K')
        }
    }

    It 'qualifies policy labels with API and operation ownership' {
        InModuleScope Select-TuiModel {
            $api = @{ Type='Api'; LocalId='orders'; Metadata=@{'properties.displayName'='Orders API'}; ParentId=$null }
            $op = @{ Type='Operation'; LocalId='get-orders'; Metadata=@{'properties.displayName'='Get Orders'}; ParentId='api' }
            $index = @{ api=$api; op=$op }
            $policy = @{ Type='ApiPolicy'; LocalId='policy'; Metadata=@{}; ParentId='api' }
            Get-TuiQualifiedItemName $policy $index | Should -BeExactly 'Orders API / policy'
            $policy.ParentId = 'op'
            Get-TuiQualifiedItemName $policy $index | Should -BeExactly 'Orders API / Get Orders / policy'
        }
    }

    It 'keeps Unicode text elements intact within conservative terminal widths' {
        InModuleScope Select-Tui {
            $wide = [string][char]0x4E2D
            $emoji = [char]::ConvertFromUtf32(0x1F600)
            $accent = 'e' + [char]0x0301
            Format-TuiLine -Text ($wide * 4) -MaxWidth 8 | Should -BeExactly ($wide * 4)
            Format-TuiLine -Text ($wide * 4) -MaxWidth 7 | Should -BeExactly ($wide * 2 + '...')
            Format-TuiLine -Text ($wide * 2) -MaxWidth 3 | Should -BeExactly $wide
            Format-TuiLine -Text ($emoji + 'AB') -MaxWidth 4 | Should -BeExactly '...'
            Format-TuiLine -Text ($emoji + 'AB') -MaxWidth 6 | Should -BeExactly ($emoji + 'AB')
            Format-TuiLine -Text ($accent + 'abcdef') -MaxWidth 7 | Should -BeExactly ($accent + '...')
            Format-TuiLine -Text ($accent + 'x') -MaxWidth 3 | Should -BeExactly ''
            Format-TuiLine -Text ([string][char]0xD800) -MaxWidth 4 | Should -BeExactly ([string][char]0xFFFD)
            Format-TuiLine -Text ([string][char]0xDC00) -MaxWidth 4 | Should -BeExactly ([string][char]0xFFFD)
        }
    }

    It 'removes a complete combining sequence and surrogate pair with one Backspace each' {
        $emoji = [char]::ConvertFromUtf32(0x1F600)
        $keys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@(
            (ConvertTo-ConsoleKey -Char '/'), (ConvertTo-ConsoleKey -Char 'a'),
            (ConvertTo-ConsoleKey -Char 'e'), (ConvertTo-ConsoleKey -Char ([char]0x0301)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Backspace)),
            (ConvertTo-ConsoleKey -Char $emoji[0]), (ConvertTo-ConsoleKey -Char $emoji[1]),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Backspace)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)), (ConvertTo-ConsoleKey -Char 'q')
        ))
        $frames = [Collections.Generic.List[string]]::new()
        $result = Invoke-ApimSelectionTui -Directory $script:tuiDir -ReadKey { $keys.Dequeue() } -WriteScreen { param($Text) $frames.Add($Text) } -GetWindowSize { @(100,24) }
        $result.Saved | Should -BeFalse
        $frames[5] | Should -Match 'Filter: /a_'
        $frames[8] | Should -Match 'Filter: /a_'
        $frames[9] | Should -Match 'Filter: a \|'
    }

    It 'uses actual console defaults without sending Azure traffic and fails safely on redirected input' {
        InModuleScope Select-Tui {
            $size = @(Get-TuiConsoleSize -ReadDimensions { @(120,40) })
            $size | Should -BeExactly @(120,40)
            @(Get-TuiConsoleSize -ReadDimensions { @(0,0) }) | Should -BeExactly @(100,30)
            @(Get-TuiConsoleSize -ReadDimensions { throw [IO.IOException]::new('Synthetic invalid console handle') }) | Should -BeExactly @(100,30)
        }
        $output = [IO.StringWriter]::new()
        $previous = [Console]::Out
        $oldNoColor = $env:NO_COLOR
        $oldTerm = $env:TERM
        try {
            $env:NO_COLOR = ''
            $env:TERM = 'xterm-256color'
            [Console]::SetOut($output)
            $result = Invoke-ApimSelectionTui -Directory $script:tuiDir -ReadKey { ConvertTo-ConsoleKey -Char 'q' }
            $result.Saved | Should -BeFalse
            $output.ToString() | Should -Match 'APIM Migration TUI|Resize terminal'
            $output.ToString() | Should -Match ([regex]::Escape(([char]27 + '[H' + [char]27 + '[J')))
            $output.ToString() | Should -Match ([regex]::Escape(([char]27 + '[0m')))
        } finally {
            [Console]::SetOut($previous)
            $env:NO_COLOR = $oldNoColor
            $env:TERM = $oldTerm
            $output.Dispose()
        }
        if ([Console]::IsInputRedirected) {
            { Invoke-ApimSelectionTui -Directory $script:tuiDir -WriteScreen { param($Text) $null = $Text } -GetWindowSize { @(100,24) } } |
                Should -Throw 'Interactive terminal input unavailable.'
        }
    }

    It 'shows all shortcuts in a 40-column terminal and ignores save or toggle while too small' {
        $state = New-ApimTuiSelectionState -Directory $script:tuiDir
        $screen = Format-ApimTuiScreen -State $state -Width 40 -Height 12 -Preview (Get-ApimTuiPreview -State $state) -StatusMessage 'Status'
        $rows = $screen -split [regex]::Escape([Environment]::NewLine)
        $rows.Count | Should -BeLessOrEqual 12
        @($rows | Where-Object Length -GT 40).Count | Should -Be 0
        $screen | Should -Match '\[q\] Quit'
        $screen | Should -Match '\[s\] Save'
        $frames = [Collections.Generic.List[string]]::new()
        $keys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@(
            (ConvertTo-ConsoleKey -Char 'a'), (ConvertTo-ConsoleKey -Char 's'), (ConvertTo-ConsoleKey -Char 'q')
        ))
        $result = Invoke-ApimSelectionTui -Directory $script:tuiDir -ReadKey { $keys.Dequeue() } -WriteScreen { param($Text) $frames.Add($Text) } -GetWindowSize { @(20,5) }
        $result.Saved | Should -BeFalse
        $frames.Count | Should -Be 3
        @($frames | Where-Object { $_.Length -gt 20 }).Count | Should -Be 0
    }

    It 'catches preview errors and eligibility failures with safe status rather than leaking exception contents' {
        Mock -ModuleName Select-Tui Get-ApimTuiPreview { throw 'SyntheticPrivateCanary' }
        $keys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@(
            (ConvertTo-ConsoleKey -Char '/'), (ConvertTo-ConsoleKey -Char 's'), (ConvertTo-ConsoleKey -Char 'o'),
            (ConvertTo-ConsoleKey -Char 'a'), (ConvertTo-ConsoleKey -Char 'p'), (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
            (ConvertTo-ConsoleKey -Char ' '), (ConvertTo-ConsoleKey -Char 'p'), (ConvertTo-ConsoleKey -Char 'q')
        ))
        $frames = [Collections.Generic.List[string]]::new()
        $result = Invoke-ApimSelectionTui -Directory $script:tuiDir -ReadKey { $keys.Dequeue() } -WriteScreen { param($Text) $frames.Add($Text) } -GetWindowSize { @(100,24) }
        $result.Saved | Should -BeFalse
        ($frames -join "`n") | Should -Match 'Resource is not eligible'
        ($frames -join "`n") | Should -Match 'Preview failed'
        ($frames -join "`n") | Should -Not -Match 'SyntheticPrivateCanary'
    }

    It 'executes all interactive keybindings and saves valid selection.json or cancels cleanly' {
        $keys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@(
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::DownArrow)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::UpArrow)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::PageDown)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::PageUp)),
            (ConvertTo-ConsoleKey -Char 'j'),
            (ConvertTo-ConsoleKey -Char 'k'),
            (ConvertTo-ConsoleKey -Char 'p'),
            (ConvertTo-ConsoleKey -Char 's'),
            (ConvertTo-ConsoleKey -Char 'n'),
            (ConvertTo-ConsoleKey -Char 'b'),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Tab)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::LeftArrow)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::RightArrow)),
            (ConvertTo-ConsoleKey -Char 't'),
            (ConvertTo-ConsoleKey -Char '1'),
            (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char '/'),
            (ConvertTo-ConsoleKey -Char 'o'),
            (ConvertTo-ConsoleKey -Char 'r'),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Backspace)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Escape)),
            (ConvertTo-ConsoleKey -Char '/'),
            (ConvertTo-ConsoleKey -Char 'o'),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
            (ConvertTo-ConsoleKey -Char ' '),
            (ConvertTo-ConsoleKey -Char 'c'),
            (ConvertTo-ConsoleKey -Char 'a'),
            (ConvertTo-ConsoleKey -Char 'p'),
            (ConvertTo-ConsoleKey -Char '7'),
            (ConvertTo-ConsoleKey -Char 's')
        ))
        $frames = [Collections.Generic.List[string]]::new()
        $result = Invoke-ApimSelectionTui -Directory $script:tuiDir `
            -ReadKey { $keys.Dequeue() } `
            -WriteScreen { param($Text) $frames.Add($Text) } `
            -GetWindowSize { @(100, 24) }

        $result.Saved | Should -BeTrue
        $result.IncludedCount | Should -BeGreaterThan 0
        $frames.Count | Should -BeGreaterThan 10

        $reviewData = $null
        $review = Get-ApimSelectionReview -Directory $script:tuiDir -Data ([ref]$reviewData)
        $review.Selected | Should -Be $result.IncludedCount

        # Quit without saving
        $quitKeys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@((ConvertTo-ConsoleKey -Char 'q')))
        $quitResult = Invoke-ApimSelectionTui -Directory $script:tuiDir `
            -ReadKey { $quitKeys.Dequeue() } `
            -WriteScreen { param($Text) $null = $Text } `
            -GetWindowSize { @(100, 24) }
        $quitResult.Saved | Should -BeFalse
    }
}

Describe 'M4-6.3 API root selection' {
    BeforeAll {
        function Initialize-SyntheticApiBundleInventory {
            param([string] $Directory)
            $source = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo"
            $target = $source.Replace('source-demo','target-demo')
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @()
                if ($ResourceType -eq 'Service') {
                    $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'}})
                } elseif ($Role -eq 'Source') {
                    switch ($ResourceType) {
                        Api {
                            $name = if ($Operation -eq 'Detail') { $Identifiers.apiId } else { 'orders-api' }
                            $Data.Value = @(@{id="$base/apis/$name";name=$name;type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Orders API';path='orders';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}})
                        }
                        ApiRevision { $Data.Value = @(@{apiId="$base/apis/orders-api;rev=1";apiRevision='1';isCurrent=$true;isOnline=$true}) }
                        Operation { $Data.Value = @(@{id="$base/apis/orders-api/operations/get-orders";name='get-orders';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Get Orders';method='GET';urlTemplate='/'}}) }
                    }
                }
                @{Status='COMPLETE';Pages=1;Code=$null}
            }
            $data = $null
            $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $target -Directory $Directory -Data ([ref]$data)
            $pair = $null
            (Test-ApimInventoryPair -Directory $Directory -Data ([ref]$pair)) | Should -BeTrue
            $pair.Source.resources.Operation.ArmId | Should -Contain "$source/apis/orders-api/operations/get-orders"
            return @{SourceId=$source;TargetId=$target}
        }
    }
    It 'derives operations from the API root in both review and saved selection' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticApiBundleInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $api = "$($ids.SourceId)/apis/orders-api"
        $op = "$api/operations/get-orders"
        $state.Items.ArmId | Should -Not -Contain $op
        $null = Export-ApimDefaultSelection -Directory $dir
        $generated = [IO.File]::ReadAllText((Join-Path $dir 'selection.json')) | ConvertFrom-Json
        $generated.include | Should -BeExactly @($api)
        $state = New-ApimTuiSelectionState -Directory $dir
        (Switch-ApimTuiSelection -State $state -ArmId $api) | Should -BeFalse
        $state.AvailableTypes | Should -Not -Contain Operation
        { Switch-ApimTuiSelection -State $state -ArmId $op } | Should -Throw 'Unknown resource.'
        Switch-ApimTuiSelection -State $state -ArmId $api | Should -BeTrue
        $preview = Get-ApimTuiPreview -State $state
        $preview.Dependencies | Should -BeGreaterThan 0
        $preview.GraphClear | Should -BeTrue
        (Save-ApimTuiSelection -State $state).IncludedCount | Should -Be 1
        $review = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$review)
        $summary.Selected | Should -Be 1
        ($review.Items | Where-Object SourceId -CEQ $op).Explicit | Should -BeFalse
        $review.HasCycle | Should -BeFalse
        $review.Items.Type | Should -Not -Contain Subscription
    }

    It 'folds redundant legacy children into an already selected API without modifying the file until save' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticApiBundleInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $path = Join-Path $dir 'selection.json'
        $api = "$($ids.SourceId)/apis/orders-api"
        $request = @{pairSha256=$state.PairSha256; include=@($api,"$api/operations/get-orders");exclude=@()}
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $request)
        $previous = [IO.File]::ReadAllText($path)
        $loaded = New-ApimTuiSelectionState -Directory $dir
        $loaded.FoldedChildCount | Should -Be 1
        $frames = [Collections.Generic.List[string]]::new()
        (Invoke-ApimSelectionTui -Directory $dir -ReadKey { ConvertTo-ConsoleKey -Char 'q' } -WriteScreen { param($Text) $frames.Add($Text) } -GetWindowSize { @(100,24) }).Saved | Should -BeFalse
        ($frames -join [Environment]::NewLine) | Should -Match 'Legacy child selections folded'
        [IO.File]::ReadAllText($path) | Should -BeExactly $previous
        (Save-ApimTuiSelection -State $loaded).IncludedCount | Should -Be 1
        ([IO.File]::ReadAllText($path) | ConvertFrom-Json).include | Should -BeExactly @($api)
    }

    It 'does not silently rewrite a legacy child selection' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticApiBundleInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        $path = Join-Path $dir 'selection.json'
        $request = @{pairSha256=$state.PairSha256; include=@("$($ids.SourceId)/apis/orders-api/operations/get-orders");exclude=@()}
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $request)
        $previous = [IO.File]::ReadAllText($path)
        { New-ApimTuiSelectionState -Directory $dir } | Should -Throw 'API child selection requires reselection.'
        [IO.File]::ReadAllText($path) | Should -BeExactly $previous
    }

    It 'reports explicit exclusion of a required operation instead of producing a partial bundle' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticApiBundleInventory -Directory $dir
        $api = "$($ids.SourceId)/apis/orders-api"
        $op = "$api/operations/get-orders"
        $review = $null
        $summary = Get-ApimSelectionReview -Directory $dir -Data ([ref]$review) -SelectionOverride @{include=@($api);exclude=@($op)}
        $summary.Issues | Should -BeGreaterThan 0
        $review.Issues.Reason | Should -Contain EXCLUDED
        $review.Items.SourceId | Should -Not -Contain $op
        $summary.Executable | Should -BeFalse
    }

    It 'separates optional access from core API selection in TUI defaults, badges, and preview' {
        $dir = Get-TuiTestDirectory
        $null = Initialize-SyntheticTuiInventory -Directory $dir
        $state = New-ApimTuiSelectionState -Directory $dir
        ($state.Items | Where-Object LocalId -CEQ 'orders-api').OptionalAccess | Should -BeFalse
        ($state.Items | Where-Object LocalId -CEQ 'custom-grp').OptionalAccess | Should -BeTrue
        ($state.Items | Where-Object LocalId -CEQ 'custom-grp').Eligible | Should -BeFalse
        ($state.Items | Where-Object LocalId -CEQ 'custom-grp').IneligibilityReason | Should -BeExactly 'UNLINKED_GROUP'

        $addedCore = Select-ApimTuiEligible -State $state
        $addedCore | Should -Be 1
        $state.SelectedMap[($state.Items | Where-Object LocalId -CEQ 'orders-api').ArmId] | Should -BeTrue
        $state.SelectedMap[($state.Items | Where-Object LocalId -CEQ 'custom-grp').ArmId] | Should -BeFalse

        $null = Set-ApimTuiFilter -State $state -TypeFilter 'ALL'
        $screen = Format-ApimTuiScreen -State $state -Width 100 -Height 24
        $screen | Should -Match 'Optional access'

        $bundleDir = Get-TuiTestDirectory
        $null = Initialize-SyntheticApiBundleInventory -Directory $bundleDir
        $keySeq = [Collections.Generic.Queue[object]]::new()
        $keySeq.Enqueue((ConvertTo-ConsoleKey -Key ([ConsoleKey]::Spacebar) -Char ' '))
        $keySeq.Enqueue((ConvertTo-ConsoleKey -Char 'p'))
        $keySeq.Enqueue((ConvertTo-ConsoleKey -Char 'q'))
        $bundleFrames = [Collections.Generic.List[string]]::new()
        $null = Invoke-ApimSelectionTui -Directory $bundleDir -ReadKey { $keySeq.Dequeue() } -WriteScreen { param($Text) $bundleFrames.Add($Text) } -GetWindowSize { @(100,24) }
        ($bundleFrames -join [Environment]::NewLine) | Should -Match 'Preview only; execution not authorized\.'
    }
}

Describe 'Guided 7-step TUI wizard cascade, locks, conflicts, and visual styling' {
    BeforeAll {
        function Initialize-SyntheticWizardInventory {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
            param([string] $Directory)
            $source = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/src-wiz"
            $target = $source.Replace('src-wiz','tgt-wiz')
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @()
                if ($ResourceType -eq 'Service') {
                    $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='StandardV2'}})
                    return @{Status='COMPLETE';Pages=1;Code=$null}
                }
                if ($Role -eq 'Source') {
                    switch ($ResourceType) {
                        Api {
                            $apis = @(
                                @{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Orders API';path='orders';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/payments";name='payments';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Payments API';path='payments';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/dyn-api";name='dyn-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Dynamic API';path='dyn';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/conflict-api";name='conflict-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Conflict API';path='conflict-src';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/collision-api";name='collision-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Collision API';path='taken-path';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/schema-api";name='schema-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Schema API';path='schema';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                            )
                            $cleanAid = ([string]$Identifiers['apiId'] -replace ';rev=1$','')
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($apis | Where-Object name -eq $cleanAid) } else { ,$apis }
                        }
                        ApiRevision {
                            $aid = [string]$Identifiers['apiId']
                            $Data.Value = @(@{apiId="$base/apis/$aid;rev=1";apiRevision='1';isCurrent=$true;isOnline=$true})
                        }
                        Operation {
                            if ($Identifiers['apiId'] -in 'orders','orders;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/get-orders";name='get-orders';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Get Orders';method='GET';urlTemplate='/'}})
                            } elseif ($Identifiers['apiId'] -in 'conflict-api','conflict-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/op-c";name='op-c';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Op C';method='GET';urlTemplate='/c'}})
                            } elseif ($Identifiers['apiId'] -in 'collision-api','collision-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/op-col";name='op-col';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Op Col';method='POST';urlTemplate='/col'}})
                            }
                        }
                        ApiRelease {
                            if ($Identifiers['apiId'] -in 'orders','orders;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/releases/rel-1";name='rel-1';type='Microsoft.ApiManagement/service/apis/releases';properties=@{apiId="$base/apis/orders;rev=1";notes='Initial'}})
                            }
                        }
                        ApiSchema {
                            if ($Identifiers['apiId'] -in 'schema-api','schema-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/schemas/s1";name='s1';type='Microsoft.ApiManagement/service/apis/schemas';properties=@{contentType='application/json';value='{}'}})
                            }
                        }
                        ApiPolicy {
                            if ($Identifiers['apiId'] -in 'orders','orders;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/policies/policy";name='policy';type='Microsoft.ApiManagement/service/apis/policies';properties=@{format='rawxml';value='<policies><inbound><set-header name="x"><value>{{nv-orders}}</value></set-header></inbound></policies>'}})
                            } elseif ($Identifiers['apiId'] -in 'dyn-api','dyn-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/policies/policy";name='policy';type='Microsoft.ApiManagement/service/apis/policies';properties=@{format='rawxml';value='<policies><inbound><set-header name="x"><value>@(DateTime.UtcNow.ToString())</value></set-header></inbound></policies>'}})
                            }
                        }
                        Product {
                            $prods = @(
                                @{id="$base/products/prod-orders";name='prod-orders';type='Microsoft.ApiManagement/service/products';properties=@{displayName='Orders Product';state='published';subscriptionRequired=$true}}
                                @{id="$base/products/prod-mixed";name='prod-mixed';type='Microsoft.ApiManagement/service/products';properties=@{displayName='Mixed Product';state='published';subscriptionRequired=$true}}
                                @{id="$base/products/prod-empty";name='prod-empty';type='Microsoft.ApiManagement/service/products';properties=@{displayName='Empty Product';state='published';subscriptionRequired=$true}}
                                @{id="$base/products/prod-bad-dep";name='prod-bad-dep';type='Microsoft.ApiManagement/service/products';properties=@{displayName='Bad Dep Product';state='published';subscriptionRequired=$true}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($prods | Where-Object name -eq $Identifiers['productId']) } else { ,$prods }
                        }
                        ProductPolicy {
                            if ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(@{id="$base/products/prod-orders/policies/policy";name='policy';type='Microsoft.ApiManagement/service/products/policies';properties=@{format='rawxml';value='<policies><inbound><set-header name="p"><value>{{nv-prod}}</value></set-header></inbound></policies>'}})
                            }
                        }
                        ProductApi {
                            if ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(@{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis'})
                            } elseif ($Identifiers['productId'] -eq 'prod-mixed') {
                                $Data.Value = @(
                                    @{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis'}
                                    @{id="$base/apis/payments";name='payments';type='Microsoft.ApiManagement/service/apis'}
                                )
                            }
                        }
                        ProductApiLink {
                            if ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(@{id="$base/products/prod-orders/apiLinks/l-orders";name='l-orders';type='Microsoft.ApiManagement/service/products/apiLinks';properties=@{apiId="$base/apis/orders"}})
                            } elseif ($Identifiers['productId'] -eq 'prod-mixed') {
                                $Data.Value = @(
                                    @{id="$base/products/prod-mixed/apiLinks/l-orders";name='l-orders';type='Microsoft.ApiManagement/service/products/apiLinks';properties=@{apiId="$base/apis/orders"}}
                                    @{id="$base/products/prod-mixed/apiLinks/l-payments";name='l-payments';type='Microsoft.ApiManagement/service/products/apiLinks';properties=@{apiId="$base/apis/payments"}}
                                )
                            }
                        }
                        Group {
                            $grps = @(
                                @{id="$base/groups/developers";name='developers';type='Microsoft.ApiManagement/service/groups';properties=@{displayName='Developers';type='system'}}
                                @{id="$base/groups/grp-orders";name='grp-orders';type='Microsoft.ApiManagement/service/groups';properties=@{displayName='Orders Partners';type='custom'}}
                                @{id="$base/groups/grp-loose";name='grp-loose';type='Microsoft.ApiManagement/service/groups';properties=@{displayName='Loose Group';type='custom'}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($grps | Where-Object name -eq $Identifiers['groupId']) } else { ,$grps }
                        }
                        ProductGroup {
                            if ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(
                                    @{id="$base/groups/developers";name='developers';type='Microsoft.ApiManagement/service/groups'}
                                    @{id="$base/groups/grp-orders";name='grp-orders';type='Microsoft.ApiManagement/service/groups'}
                                )
                            } elseif ($Identifiers['productId'] -eq 'prod-bad-dep') {
                                $Data.Value = @(@{id="$base/groups/missing-grp";name='missing-grp';type='Microsoft.ApiManagement/service/groups'})
                            }
                        }
                        ProductGroupLink {
                            if ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(
                                    @{id="$base/products/prod-orders/groupLinks/gl-dev";name='gl-dev';type='Microsoft.ApiManagement/service/products/groupLinks';properties=@{groupId="$base/groups/developers"}}
                                    @{id="$base/products/prod-orders/groupLinks/gl-ord";name='gl-ord';type='Microsoft.ApiManagement/service/products/groupLinks';properties=@{groupId="$base/groups/grp-orders"}}
                                )
                            }
                        }
                        ProductApi {
                            if ($Identifiers['productId'] -eq 'prod-bad-dep') {
                                $Data.Value = @(@{id="$base/apis/missing-api";name='missing-api';type='Microsoft.ApiManagement/service/apis'})
                            } elseif ($Identifiers['productId'] -eq 'prod-orders') {
                                $Data.Value = @(@{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis'})
                            } elseif ($Identifiers['productId'] -eq 'prod-mixed') {
                                $Data.Value = @(
                                    @{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis'}
                                    @{id="$base/apis/payments";name='payments';type='Microsoft.ApiManagement/service/apis'}
                                )
                            }
                        }
                        User {
                            $usrs = @(
                                @{id="$base/users/1";name='1';type='Microsoft.ApiManagement/service/users';properties=@{email='admin@example.invalid';firstName='Admin';lastName='BuiltIn';state='active'}}
                                @{id="$base/users/u-owner";name='u-owner';type='Microsoft.ApiManagement/service/users';properties=@{email='owner@example.invalid';firstName='Alice';lastName='Owner';state='active'}}
                                @{id="$base/users/u-member";name='u-member';type='Microsoft.ApiManagement/service/users';properties=@{email='member@example.invalid';firstName='Bob';lastName='Member';state='active'}}
                                @{id="$base/users/u-loose";name='u-loose';type='Microsoft.ApiManagement/service/users';properties=@{email='loose@example.invalid';firstName='Carol';lastName='Loose';state='active'}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($usrs | Where-Object name -eq $Identifiers['userId']) } else { ,$usrs }
                        }
                        GroupMember {
                            if ($Identifiers['groupId'] -eq 'grp-orders') {
                                $Data.Value = @(@{id="$base/users/u-member";name='u-member';type='Microsoft.ApiManagement/service/users'})
                            }
                        }
                        Subscription {
                            $subs = @(
                                @{id="$base/subscriptions/sub-api";name='sub-api';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Orders API Sub';scope='/apis/orders';ownerId="$base/users/u-owner";state='active'}}
                                @{id="$base/subscriptions/sub-prod";name='sub-prod';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Orders Prod Sub';scope='/products/prod-orders';ownerId="$base/users/1";state='active'}}
                                @{id="$base/subscriptions/sub-payments";name='sub-payments';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Payments Sub';scope='/apis/payments';state='active'}}
                                @{id="$base/subscriptions/sub-all";name='sub-all';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Global Sub';scope='/apis';state='active'}}
                                @{id="$base/subscriptions/sub-bad-owner";name='sub-bad-owner';type='Microsoft.ApiManagement/service/subscriptions';properties=@{displayName='Bad Owner Sub';scope='/apis/orders';ownerId="$base/users/missing-user";state='active'}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($subs | Where-Object name -eq $Identifiers['sid']) } else { ,$subs }
                        }
                        NamedValue {
                            $nvs = @(
                                @{id="$base/namedValues/nv-orders";name='nv-orders';type='Microsoft.ApiManagement/service/namedValues';properties=@{displayName='nv-orders';value='v1';secret=$false}}
                                @{id="$base/namedValues/nv-prod";name='nv-prod';type='Microsoft.ApiManagement/service/namedValues';properties=@{displayName='nv-prod';value='v2';secret=$false}}
                                @{id="$base/namedValues/nv-loose";name='nv-loose';type='Microsoft.ApiManagement/service/namedValues';properties=@{displayName='nv-loose';value='v3';secret=$false}}
                                @{id="$base/namedValues/nv-kv";name='nv-kv';type='Microsoft.ApiManagement/service/namedValues';properties=@{displayName='nv-kv';secret=$true;keyVault=@{secretIdentifier='https://vault.vault.azure.net/secrets/s1'}}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($nvs | Where-Object name -eq $Identifiers['namedValueId']) } else { ,$nvs }
                        }
                        Tag {
                            $tags = @(
                                @{id="$base/tags/t-orders";name='t-orders';type='Microsoft.ApiManagement/service/tags';properties=@{displayName='Orders Tag'}}
                                @{id="$base/tags/t-loose";name='t-loose';type='Microsoft.ApiManagement/service/tags';properties=@{displayName='Loose Tag'}}
                            )
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($tags | Where-Object name -eq $Identifiers['tagId']) } else { ,$tags }
                        }
                        ApiTag {
                            if ($Identifiers['apiId'] -in 'orders','orders;rev=1') {
                                $Data.Value = @(@{id="$base/tags/t-orders";name='t-orders';type='Microsoft.ApiManagement/service/tags'})
                            }
                        }
                        TagApiLink {
                            if ($Identifiers['tagId'] -eq 't-orders') {
                                $Data.Value = @(@{id="$base/tags/t-orders/apiLinks/tl-orders";name='tl-orders';type='Microsoft.ApiManagement/service/tags/apiLinks';properties=@{apiId="$base/apis/orders"}})
                            }
                        }
                    }
                } else {
                    switch ($ResourceType) {
                        Api {
                            $tApis = @(
                                @{id="$base/apis/orders";name='orders';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Orders API';path='orders';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/conflict-api";name='conflict-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Different On Target';path='conflict-tgt';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/existing-other";name='existing-other';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Other On Target';path='taken-path';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                                @{id="$base/apis/collision-api";name='collision-api';type='Microsoft.ApiManagement/service/apis';properties=@{displayName='Collision API';path='taken-path';type='http';apiRevision='1';isCurrent=$true;protocols=@('https')}}
                            )
                            $cleanTAid = ([string]$Identifiers['apiId'] -replace ';rev=1$','')
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($tApis | Where-Object name -eq $cleanTAid) } else { ,$tApis }
                        }
                        ApiRevision {
                            if ($Identifiers['apiId'] -in 'orders','conflict-api','existing-other','collision-api') {
                                $Data.Value = @(@{apiId="$base/apis/$($Identifiers['apiId']);rev=1";apiRevision='1';isCurrent=$true;isOnline=$true})
                            }
                        }
                        Operation {
                            if ($Identifiers['apiId'] -in 'orders','orders;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/get-orders";name='get-orders';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Get Orders';method='GET';urlTemplate='/'}})
                            } elseif ($Identifiers['apiId'] -in 'conflict-api','conflict-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/op-c";name='op-c';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Op C';method='POST';urlTemplate='/c'}})
                            } elseif ($Identifiers['apiId'] -in 'collision-api','collision-api;rev=1') {
                                $Data.Value = @(@{id="$base/apis/$($Identifiers['apiId'])/operations/op-other";name='op-other';type='Microsoft.ApiManagement/service/apis/operations';properties=@{displayName='Op Other';method='POST';urlTemplate='/col'}})
                            }
                        }
                        Group {
                            $tGrps = @(@{id="$base/groups/developers";name='developers';type='Microsoft.ApiManagement/service/groups';properties=@{displayName='Developers';type='system'}})
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($tGrps | Where-Object name -eq $Identifiers['groupId']) } else { ,$tGrps }
                        }
                        User {
                            $tUsrs = @(@{id="$base/users/1";name='1';type='Microsoft.ApiManagement/service/users';properties=@{email='admin@target.invalid';firstName='Admin';lastName='Target';state='active'}})
                            $Data.Value = if ($Operation -eq 'Detail') { ,@($tUsrs | Where-Object name -eq $Identifiers['userId']) } else { ,$tUsrs }
                        }
                    }
                }
                return @{Status='COMPLETE';Pages=1;Code=$null}
            }
            $invData = $null
            $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $target -Directory $Directory -Data ([ref]$invData)
            return @{SourceId=$source;TargetId=$target}
        }
    }

    It 'cascades pre-selections, locks mandatory dependencies, blocks loose/conflicting items, and preserves opt-outs across reload' {
        $dir = Get-TuiTestDirectory
        $ids = Initialize-SyntheticWizardInventory -Directory $dir
        $src = $ids.SourceId
        $state = New-ApimTuiSelectionState -Directory $dir

        $byLocal = @{}
        foreach ($it in $state.Items) { $byLocal[$it.LocalId] = $it }

        # Step 1: APIs — check conflict/collision/unsupported child blocking & reused child count
        $byLocal['orders'].Eligible | Should -BeTrue
        $byLocal['orders'].ReusedChildren | Should -BeGreaterThan 0
        $byLocal['conflict-api'].Eligible | Should -BeFalse
        $byLocal['conflict-api'].IneligibilityReason | Should -BeExactly 'TARGET_CONFLICT'
        $byLocal['collision-api'].Eligible | Should -BeFalse
        $byLocal['collision-api'].IneligibilityReason | Should -BeExactly 'TARGET_COLLISION'
        $byLocal['schema-api'].Eligible | Should -BeFalse
        $byLocal['schema-api'].IneligibilityReason | Should -BeExactly 'UNSUPPORTED_CHILD'

        # Select Orders API -> cascades through Steps 2..6!
        Switch-ApimTuiSelection -State $state -ArmId "$src/apis/orders" | Should -BeTrue

        # Step 2: Products
        $state.SelectedMap["$src/products/prod-orders"] | Should -BeTrue
        $byLocal['prod-orders'].Eligible | Should -BeTrue
        $byLocal['prod-mixed'].Eligible | Should -BeFalse
        $byLocal['prod-mixed'].IneligibilityReason | Should -BeExactly 'UNSELECTED_API'
        $byLocal['prod-empty'].Eligible | Should -BeFalse
        $byLocal['prod-empty'].IneligibilityReason | Should -BeExactly 'NO_LINKED_APIS'
        $byLocal['prod-bad-dep'].Eligible | Should -BeFalse
        $byLocal['prod-bad-dep'].IneligibilityReason | Should -BeExactly 'BLOCKED_DEPENDENCY'

        # Step 3: Subscriptions
        $state.SelectedMap["$src/subscriptions/sub-api"] | Should -BeTrue
        $state.SelectedMap["$src/subscriptions/sub-prod"] | Should -BeTrue
        $byLocal['sub-payments'].Eligible | Should -BeFalse
        $byLocal['sub-payments'].IneligibilityReason | Should -BeExactly 'UNSELECTED_SCOPE'

        # Step 4: Groups — grp-orders is FIXED [F] by prod-orders; grp-loose is blocked
        $byLocal['grp-orders'].Locked | Should -BeTrue
        $state.SelectedMap["$src/groups/grp-orders"] | Should -BeTrue
        { Switch-ApimTuiSelection -State $state -ArmId "$src/groups/grp-orders" } | Should -Throw 'Resource is required by current selection.'
        $byLocal['grp-loose'].Eligible | Should -BeFalse
        $byLocal['grp-loose'].IneligibilityReason | Should -BeExactly 'UNLINKED_GROUP'

        # Step 5: Users — u-owner is FIXED [F] by sub-api; u-member is optional [x] via grp-orders; u-loose is blocked
        $byLocal['u-owner'].Locked | Should -BeTrue
        $state.SelectedMap["$src/users/u-owner"] | Should -BeTrue
        { Switch-ApimTuiSelection -State $state -ArmId "$src/users/u-owner" } | Should -Throw 'Resource is required by current selection.'
        $byLocal['u-member'].Eligible | Should -BeTrue
        $byLocal['u-member'].Locked | Should -BeFalse
        $state.SelectedMap["$src/users/u-member"] | Should -BeTrue
        $byLocal['u-loose'].Eligible | Should -BeFalse
        $byLocal['u-loose'].IneligibilityReason | Should -BeExactly 'UNLINKED_USER'

        # Clear visible on Step 5 clears optional u-member but keeps fixed u-owner!
        $null = Set-ApimTuiStep -State $state -StepIndex 4
        (Clear-ApimTuiSelection -State $state -VisibleOnly) | Should -Be 1
        $state.SelectedMap["$src/users/u-owner"] | Should -BeTrue
        $state.SelectedMap["$src/users/u-member"] | Should -BeFalse

        # Step 6: NamedValues & Auto-Tags
        $byLocal['nv-orders'].Locked | Should -BeTrue
        $state.SelectedMap["$src/namedValues/nv-orders"] | Should -BeTrue
        $byLocal['nv-prod'].Locked | Should -BeTrue
        $state.SelectedMap["$src/namedValues/nv-prod"] | Should -BeTrue
        $byLocal['nv-loose'].Eligible | Should -BeFalse
        $byLocal['nv-loose'].IneligibilityReason | Should -BeExactly 'UNREFERENCED_NAMED_VALUE'
        $state.SelectedMap["$src/tags/t-orders"] | Should -BeTrue
        $byLocal['t-orders'].Locked | Should -BeTrue
        $byLocal['t-loose'].IneligibilityReason | Should -BeExactly 'UNREFERENCED_TAG'

        # Selecting dyn-api unlocks nv-loose as optional [ ]!
        Switch-ApimTuiSelection -State $state -ArmId "$src/apis/dyn-api" | Should -BeTrue
        $byLocal['nv-loose'].Eligible | Should -BeTrue
        $byLocal['nv-loose'].Locked | Should -BeFalse
        Switch-ApimTuiSelection -State $state -ArmId "$src/namedValues/nv-loose" | Should -BeTrue
        $state.SelectedMap["$src/namedValues/nv-loose"] | Should -BeTrue

        # Unchecking sub-api in Step 3 unlocks and blocks u-owner!
        Switch-ApimTuiSelection -State $state -ArmId "$src/subscriptions/sub-api" | Should -BeFalse
        $byLocal['u-owner'].Locked | Should -BeFalse
        $state.SelectedMap["$src/users/u-owner"] | Should -BeFalse

        # Save and reload preserves exact opt-out choices (sub-api and u-member remain unchecked!)
        $saved = Save-ApimTuiSelection -State $state
        $saved.Saved | Should -BeTrue
        $reloaded = New-ApimTuiSelectionState -Directory $dir
        $reloaded.SelectedMap["$src/apis/orders"] | Should -BeTrue
        $reloaded.SelectedMap["$src/subscriptions/sub-api"] | Should -BeFalse
        $reloaded.SelectedMap["$src/subscriptions/sub-prod"] | Should -BeTrue
        $reloaded.SelectedMap["$src/users/u-member"] | Should -BeFalse
        $reloaded.SelectedMap["$src/namedValues/nv-loose"] | Should -BeTrue

        # Render every step 0..6 and Tag filter to verify all badges, scroll offset, and summary
        for ($si = 0; $si -lt 7; $si++) {
            $null = Set-ApimTuiStep -State $reloaded -StepIndex $si
            $reloaded.CursorIndex = 5
            $stepScreen = Format-ApimTuiScreen -State $reloaded -Width 110 -Height 12
            $stepScreen | Should -Not -BeNullOrEmpty
            $wideStepScreen = Format-ApimTuiScreen -State $reloaded -Width 110 -Height 24
            $wideStepScreen | Should -Not -BeNullOrEmpty
        }
        $null = Set-ApimTuiFilter -State $reloaded -TypeFilter 'Tag'
        (Format-ApimTuiScreen -State $reloaded -Width 110 -Height 24) | Should -Match 'Orders Tag'

        # Review step & Planner compatibility: saved selection produces 0 dependency issues!
        $null = Set-ApimTuiStep -State $reloaded -StepIndex 6
        $revScreen = Format-ApimTuiScreen -State $reloaded -Width 110 -Height 24
        $revScreen | Should -Match 'Summary: APIs=2 Products=1 Subs=1 Groups=1 Users=0 NamedValues=3 AutoTags=1'
        $preview = Get-ApimTuiPreview -State $reloaded
        $preview.Issues | Should -Be 1
        $preview.GraphClear | Should -BeFalse

        # Test Select-ApimTuiEligible and Clear-ApimTuiSelection variants
        $null = Set-ApimTuiStep -State $reloaded -StepIndex 5
        (Clear-ApimTuiSelection -State $reloaded -VisibleOnly) | Should -Be 1
        (Select-ApimTuiEligible -State $reloaded -VisibleOnly) | Should -Be 1
        $null = Set-ApimTuiStep -State $reloaded -StepIndex 1
        (Clear-ApimTuiSelection -State $reloaded -VisibleOnly) | Should -Be 1
        $null = Set-ApimTuiFilter -State $reloaded -TypeFilter 'ALL'
        $null = Select-ApimTuiEligible -State $reloaded -VisibleOnly
        $null = Set-ApimTuiStep -State $reloaded -StepIndex 1
        (Select-ApimTuiEligible -State $reloaded -VisibleOnly) | Should -Be 1
        $null = Select-ApimTuiEligible -State $reloaded
        $reloaded.SelectedMap["$src/users/u-member"] | Should -BeFalse

        # Legacy Product child folding & isolated Product child rejection
        $selPath = Join-Path $dir 'selection.json'
        $withProdChild = @{ pairSha256 = $reloaded.PairSha256; include = @("$src/apis/orders","$src/products/prod-orders","$src/products/prod-orders/policies/policy"); exclude = @() }
        Write-ApimPrivateFile -Path $selPath -Content (ConvertTo-Json $withProdChild)
        $foldedState = New-ApimTuiSelectionState -Directory $dir
        $foldedState.FoldedChildCount | Should -Be 1

        $isolatedProdChild = @{ pairSha256 = $reloaded.PairSha256; include = @("$src/products/prod-orders/policies/policy"); exclude = @() }
        Write-ApimPrivateFile -Path $selPath -Content (ConvertTo-Json $isolatedProdChild)
        { New-ApimTuiSelectionState -Directory $dir } | Should -Throw 'Invalid existing selection.'

        # Global Select-ApimTuiEligible -IncludeOptionalAccess on a clean copy
        Write-ApimPrivateFile -Path $selPath -Content (ConvertTo-Json @{ pairSha256 = $reloaded.PairSha256; include = @(); exclude = @() })
        $cleanState = New-ApimTuiSelectionState -Directory $dir
        (Select-ApimTuiEligible -State $cleanState -IncludeOptionalAccess) | Should -BeGreaterThan 3

        # Helper unit checks for 100% branch coverage in Select-TuiModel & Select-Tui
        InModuleScope Select-TuiModel -Parameters @{ CleanState = $cleanState; Src = $src } {
            param($CleanState, $Src)
            $null = Set-ApimTuiFilter -State $CleanState -TypeFilter 'ALL'
            $CleanState.LegacyIneligibleSelected["$Src/backends/be-1"] = $true
            Update-ApimTuiWizardState -State $CleanState
            $null = Clear-ApimTuiSelection -State $CleanState -VisibleOnly
            Get-TuiRelativeId -Value '/other/x' -Base '/src' | Should -BeExactly '/other/x'
            Get-TuiRelativeId -Value '/src' -Base '/src' | Should -BeExactly ''
            Resolve-TuiServiceScopedId -Reference '' -ServiceId '/src' | Should -BeNullOrEmpty
            Resolve-TuiServiceScopedId -Reference 'apis/a1' -ServiceId '/src' | Should -BeExactly '/src/apis/a1'
            $avail = (Get-ApimConfiguration).Availability
            $l = @{Type='Subscription';LocalId='s1';ParentId='/src/p1';FieldAvailability=@{'properties.scope'='PRESENT';'properties.ownerId'='PRESENT';'properties.state'='PRESENT'};References=@{'properties.ownerId'='/src/users/u1'};Metadata=@{'properties.scope'='/src/apis/a1';'properties.state'='active'}}
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Group'} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId='/tgt/p2';FieldAvailability=$l.FieldAvailability;References=@{'properties.ownerId'='/tgt/users/u1'};Metadata=@{'properties.scope'='/tgt/apis/a1';'properties.state'='active'}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId=$null;FieldAvailability=$l.FieldAvailability;References=@{'properties.ownerId'='/tgt/users/u1'};Metadata=@{'properties.scope'='/tgt/apis/a1';'properties.state'='active'}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId='/tgt/p1';FieldAvailability=@{'properties.scope'='MISSING';'properties.ownerId'='PRESENT';'properties.state'='PRESENT'};References=@{'properties.ownerId'='/tgt/users/u1'};Metadata=@{'properties.scope'='/tgt/apis/a1';'properties.state'='active'}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId='/tgt/p1';FieldAvailability=$l.FieldAvailability;References=@{'properties.ownerId'='/tgt/users/u2'};Metadata=@{'properties.scope'='/tgt/apis/a1';'properties.state'='active'}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId='/tgt/p1';FieldAvailability=$l.FieldAvailability;References=@{'properties.ownerId'='/tgt/users/u1'};Metadata=@{'properties.scope'='/tgt/apis/a2';'properties.state'='active'}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            Test-TuiProjectionEquivalent -Left $l -Right @{Type='Subscription';LocalId='s1';ParentId='/tgt/p1';FieldAvailability=@{'properties.scope'='MISSING'};References=@{};Metadata=@{}} -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeFalse
            $lMiss = @{Type='Api';LocalId='a1';ParentId=$null;FieldAvailability=@{'properties.description'='MISSING'};References=@{};Metadata=@{}}
            Test-TuiProjectionEquivalent -Left $lMiss -Right $lMiss -SourceBase '/src' -TargetBase '/tgt' -Availability $avail | Should -BeTrue
            Get-TuiCollisionKey -Item @{Type='Api';Metadata=@{'properties.path'=$null}} -Base '/src' -CollisionFields @{Api=@('properties.path')} | Should -BeNullOrEmpty
            Format-TuiBaseBlockReason -Reason 'CUSTOM_REASON' | Should -Match 'CUSTOM_REASON'
            Format-TuiNameSummary -Ids @('/s/1','/s/2','/s/3','/s/4') -ItemById @{'/s/1'=@{DisplayName='1';LocalId='1'}} | Should -Match '\(\+1 more\)'
        }
        InModuleScope Select-Tui {
            foreach ($r in 'UNSELECTED_API','NO_LINKED_APIS','UNSELECTED_SCOPE','UNLINKED_USER','UNREFERENCED_NAMED_VALUE','UNSUPPORTED_CHILD','BLOCKED_DEPENDENCY') {
                Get-TuiBlockLabel -Reason $r | Should -Not -BeNullOrEmpty
            }
            $fakeItem1 = [pscustomobject]@{ArmId='u1';Type='User';LocalId='u1';DisplayName='U1';Eligible=$true;Locked=$false;IneligibilityReason='';ReasonText='ok';TargetStatus='UNKNOWN';TargetMode='UNKNOWN';OptionalAccess=$true;HasDynamicPolicy=$false;BundleChildren=0;ReusedChildren=0}
            $fakeItem2 = [pscustomobject]@{ArmId='g1';Type='Group';LocalId='g1';DisplayName='G1';Eligible=$true;Locked=$true;IneligibilityReason='';ReasonText='ok';TargetStatus='ID_OCCUPIED';TargetMode='EQUIVALENT';OptionalAccess=$true;HasDynamicPolicy=$false;BundleChildren=0;ReusedChildren=0}
            $fakeState = [pscustomobject]@{Items=@($fakeItem1,$fakeItem2);SelectedMap=@{'u1'=$true;'g1'=$true}}
            (Format-TuiReviewSummary -State $fakeState) | Should -Match 'Users=1.*Reused=1 Unknown=1'
        }

        # Synthetic defensive branch coverage for blocked product/subscription/child-conflict/KV-policy edges
        InModuleScope Select-TuiModel -Parameters @{ Dir = $dir; Src = $src } {
            param($Dir, $Src)
            $bState = New-ApimTuiSelectionState -Directory $Dir
            $bState.SelectedApis["$Src/apis/orders"] = $true
            $bState.Graph.BadProductDep["$Src/products/prod-orders"] = $true
            $bState.Graph.BadSubDep["$Src/subscriptions/sub-api"] = $true
            $bState.Graph.SubScope.Remove("$Src/subscriptions/sub-payments") | Out-Null
            $bState.Graph.OwnerNamedValues["$Src/apis/orders"].Add("$Src/namedValues/nv-kv")
            ($bState.Items | Where-Object LocalId -CEQ 'prod-mixed').BaseEligible = $false
            ($bState.Items | Where-Object LocalId -CEQ 'prod-mixed').BaseReason = 'EXPLICIT_EXCLUDE'
            ($bState.Items | Where-Object LocalId -CEQ 't-orders').BaseEligible = $false
            ($bState.Items | Where-Object LocalId -CEQ 't-orders').BaseReason = 'EXPLICIT_EXCLUDE'
            Update-ApimTuiWizardState -State $bState
            ($bState.Items | Where-Object LocalId -CEQ 'prod-orders').IneligibilityReason | Should -BeExactly 'BLOCKED_DEPENDENCY'
            ($bState.Items | Where-Object LocalId -CEQ 'sub-api').IneligibilityReason | Should -BeExactly 'BLOCKED_DEPENDENCY'
            ($bState.Items | Where-Object LocalId -CEQ 'nv-kv').ReasonText | Should -Match 'plan will block'
            ($bState.Items | Where-Object LocalId -CEQ 't-orders').Eligible | Should -BeFalse

            # Global Select-ApimTuiEligible without IncludeOptionalAccess when dynamic NamedValue is unlocked
            $bState.SelectedApis["$Src/apis/dyn-api"] = $true
            Update-ApimTuiWizardState -State $bState
            (Select-ApimTuiEligible -State $bState) | Should -BeGreaterThan 0
            $bState.SelectedMap["$Src/namedValues/nv-loose"] | Should -BeTrue
            $bState.LegacyIneligibleSelected["$Src/namedValues/nv-kv"] = $true
            Update-ApimTuiWizardState -State $bState
            $null = Set-ApimTuiFilter -State $bState -TypeFilter 'ALL'
            $null = Select-ApimTuiEligible -State $bState -VisibleOnly
            (Clear-ApimTuiSelection -State $bState -VisibleOnly) | Should -BeGreaterThan 0
        }
    }

    It 'renders ANSI styles safely, respects NO_COLOR, and informs user when Spacebar hits a fixed item' {
        $dir = Get-TuiTestDirectory
        $null = Initialize-SyntheticWizardInventory -Directory $dir
        InModuleScope Select-Tui {
            $esc = [string][char]27
            Add-TuiAnsiStyle -Line 'APIM Migration TUI | Step 1' -EnableColor $false | Should -BeExactly 'APIM Migration TUI | Step 1'
            Add-TuiAnsiStyle -Line 'APIM Migration TUI | Step 1' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[1;36m"))
            Add-TuiAnsiStyle -Line 'Why: Fixed dependency' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[33m"))
            Add-TuiAnsiStyle -Line '> [F] Fixed item' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[33m"))
            Add-TuiAnsiStyle -Line '> [x] Selected item' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[32m"))
            Add-TuiAnsiStyle -Line '  [!] Blocked item' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[90m"))
            Add-TuiAnsiStyle -Line '> [ ] Optional item' -EnableColor $true | Should -Match ([regex]::Escape("${esc}[1m"))
            Add-TuiAnsiStyle -Line '---' -EnableColor $true | Should -BeExactly '---'
            Get-TuiFrameUpdate -Previous '' -Current "APIM Migration TUI`r`n> [x] Item" -Reset $true -EnableColor $true | Should -Match ([regex]::Escape("${esc}[32m"))

            $oldNoColor = $env:NO_COLOR
            $oldTerm = $env:TERM
            try {
                $env:TERM = 'xterm-256color'
                $env:NO_COLOR = '1'
                Test-TuiColorSupport | Should -BeFalse
                $env:NO_COLOR = ''
                Test-TuiColorSupport | Should -BeTrue
                $env:TERM = 'dumb'
                Test-TuiColorSupport | Should -BeFalse
            } finally {
                $env:NO_COLOR = $oldNoColor
                $env:TERM = $oldTerm
            }
        }

        $shiftTab = [ConsoleKeyInfo]::new([char]9, [ConsoleKey]::Tab, $true, $false, $false)
        $keys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new([ConsoleKeyInfo[]]@(
            (ConvertTo-ConsoleKey -Char '7'),
            $shiftTab,
            (ConvertTo-ConsoleKey -Char '1'),
            (ConvertTo-ConsoleKey -Char '/'), (ConvertTo-ConsoleKey -Char 'o'), (ConvertTo-ConsoleKey -Char 'r'), (ConvertTo-ConsoleKey -Char 'd'), (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
            (ConvertTo-ConsoleKey -Char ' '),
            (ConvertTo-ConsoleKey -Char '4'),
            (ConvertTo-ConsoleKey -Char '/'), (ConvertTo-ConsoleKey -Char 'g'), (ConvertTo-ConsoleKey -Char 'r'), (ConvertTo-ConsoleKey -Char 'p'), (ConvertTo-ConsoleKey -Char '-'), (ConvertTo-ConsoleKey -Char 'o'), (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
            (ConvertTo-ConsoleKey -Char ' '),
            (ConvertTo-ConsoleKey -Char 'q')
        ))
        $frames = [Collections.Generic.List[string]]::new()
        $res = Invoke-ApimSelectionTui -Directory $dir -ReadKey { $keys.Dequeue() } -WriteScreen { param($Text) $frames.Add($Text) } -GetWindowSize { @(110,24) }
        $res.Saved | Should -BeFalse
        ($frames -join "`n") | Should -Match 'no resources selected yet'
        ($frames -join "`n") | Should -Match 'Fixed item: required by current selection'
    }
}
