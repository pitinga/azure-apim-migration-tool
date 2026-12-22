#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    foreach ($module in 'Configuration','Resource-Catalog','Private-Storage','Azure-Authentication','Arm-Client','Inventory-APIm','Inventory-Output','Plan-Migration-APIm','Select-TuiModel','Select-Tui') {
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

        { Write-ApimPrivateFile -Path (Join-Path $PSScriptRoot 'bad.json') -Content '{}' } | Should -Throw '*Unsafe directory*'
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

        # Malformed selection.json is ignored gracefully
        Write-ApimPrivateFile -Path ([IO.Path]::Combine($script:modelDir, 'selection.json')) -Content 'not-json'
        $stateMalformed = New-ApimTuiSelectionState -Directory $script:modelDir
        @($stateMalformed.SelectedMap.Values | Where-Object { $_ }).Count | Should -Be 0
    }

    It 'filters, toggles, quick-selects, clears, previews, and saves selection.json' {
        $state = New-ApimTuiSelectionState -Directory $script:modelDir
        { Save-ApimTuiSelection -State $state } | Should -Throw 'Empty selection.'
        { Switch-ApimTuiSelection -State $state -ArmId '/nonexistent' } | Should -Throw 'Unknown resource.'

        $emptyPreview = Get-ApimTuiPreview -State $state
        $emptyPreview.Selected | Should -Be 0
        $emptyPreview.Ready | Should -BeFalse

        $null = Set-ApimTuiFilter -State $state -TypeFilter 'Api' -EligibleOnly $true -FilterText 'orders'
        $vis = Get-ApimTuiVisibleItem -State $state
        $vis.Length | Should -Be 1
        $vis[0].LocalId | Should -BeExactly 'orders-api'

        (Select-ApimTuiEligible -State $state -VisibleOnly) | Should -Be 1
        $preview = Get-ApimTuiPreview -State $state
        $preview.Selected | Should -Be 1
        $preview.Ready | Should -BeTrue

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
        $screen | Should -Match 'Preview: Selected=0'
        $screen | Should -Match 'Status: Testing Line'
        InModuleScope Select-Tui {
            Format-TuiLine -Text $null -MaxWidth 10 | Should -BeExactly ''
            Format-TuiLine -Text 'abcdef' -MaxWidth 0 | Should -BeExactly ''
            Format-TuiLine -Text 'abcdef' -MaxWidth 3 | Should -BeExactly 'abc'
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
