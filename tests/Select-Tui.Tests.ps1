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
        $byLocal['nv-plain'].Eligible | Should -BeTrue
        $byLocal['nv-plain'].TargetStatus | Should -BeExactly 'ID_OCCUPIED'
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
        Write-ApimPrivateFile -Path $path -Content (ConvertTo-Json $request)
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
        (Select-ApimTuiEligible -State $reloaded) | Should -BeGreaterThan 1
        (Clear-ApimTuiSelection -State $reloaded -VisibleOnly) | Should -BeGreaterThan 1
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
        try {
            [Console]::SetOut($output)
            $result = Invoke-ApimSelectionTui -Directory $script:tuiDir -ReadKey { ConvertTo-ConsoleKey -Char 'q' }
            $result.Saved | Should -BeFalse
            $output.ToString() | Should -Match 'APIM Migration TUI|Resize terminal'
            $output.ToString() | Should -Match ([regex]::Escape(([char]27 + '[H' + [char]27 + '[J')))
        } finally {
            [Console]::SetOut($previous)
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
            (ConvertTo-ConsoleKey -Char '/'), (ConvertTo-ConsoleKey -Char 'b'), (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char '-'), (ConvertTo-ConsoleKey -Char '1'), (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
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
            (ConvertTo-ConsoleKey -Char 't'),
            (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char 'e'),
            (ConvertTo-ConsoleKey -Char '/'),
            (ConvertTo-ConsoleKey -Char 'o'),
            (ConvertTo-ConsoleKey -Char 'r'),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Backspace)),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Escape)),
            (ConvertTo-ConsoleKey -Char '/'),
            (ConvertTo-ConsoleKey -Char 'n'),
            (ConvertTo-ConsoleKey -Key ([ConsoleKey]::Enter)),
            (ConvertTo-ConsoleKey -Char ' '),
            (ConvertTo-ConsoleKey -Char 'c'),
            (ConvertTo-ConsoleKey -Char 'a'),
            (ConvertTo-ConsoleKey -Char 'p'),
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
}
