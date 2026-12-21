#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Logging.psm1" -Force -ErrorAction Stop
}
Describe 'Dual local diagnostics' {
    BeforeEach {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir, [IO.UnixFileMode]448) }
        $script:private = Join-Path $dir 'migration-private.log'
        $script:ai = Join-Path $dir 'migration-ai.jsonl'
        $script:start = @{Event='INVENTORY_STARTED'}
        $script:retry = @{Event='RETRY_SCHEDULED';Role='Source';ResourceType='Api';Identity='SyntheticCanary';Retry=1}
        $script:done = @{Event='COLLECTION_FINISHED';Role='Source';ResourceType='Api';Identity='SyntheticCanary';Status='DENIED';Code='ACCESS_DENIED'}
        $script:end = @{Event='INVENTORY_FINISHED';Status='PARTIAL'}
    }
    It 'writes two projections of each event without retaining identities' {
        $start,$retry,$done,$end | Write-ApimDiagnosticLog -Directory $dir
        $rows = Get-Content -LiteralPath $ai | ForEach-Object { $_ | ConvertFrom-Json }
        $rows.Count | Should -Be 4
        $rows[1].alias | Should -BeExactly $rows[2].alias
        $rows[1].alias | Should -Match '^[a-f0-9]{32}$'
        $rows[2].code | Should -BeExactly ACCESS_DENIED
        $rows[1].retry | Should -Be 1
        (Get-Content -LiteralPath $private).Count | Should -Be 4
        (Get-Content -LiteralPath $private -Raw) | Should -Match 'Source'
        (Get-Content -LiteralPath $ai -Raw) | Should -Not -Match '"Source"|timestamp|identity'
        (Get-Content -LiteralPath $private,$ai -Raw) -join '' | Should -Not -Match 'SyntheticCanary'
        @(Get-ChildItem -LiteralPath $dir -Force).Count | Should -Be 2
    }

    It 'keeps only exact schema fields per event and uses UTF-8 without BOM' {
        $start,$retry,$done,$end | Write-ApimDiagnosticLog -Directory $dir
        $bytes = [IO.File]::ReadAllBytes($ai)
        $bytes[0] | Should -Be 123
        $rows = [Text.UTF8Encoding]::new($false,$true).GetString($bytes).TrimEnd().Split("`n") | ConvertFrom-Json -AsHashtable
        $base = 'schemaVersion,phase,event'
        ($rows[0].Keys -join ',') | Should -BeExactly $base
        ($rows[1].Keys -join ',') | Should -BeExactly "$base,resourceType,alias,retry"
        ($rows[2].Keys -join ',') | Should -BeExactly "$base,resourceType,alias,status,code"
        ($rows[3].Keys -join ',') | Should -BeExactly "$base,status"
    }

    It 'separates aliases across roles, types, identities and runs' {
        $otherRole = $done.Clone()
        $otherRole.Role = 'Target'
        $otherType = $done.Clone()
        $otherType.ResourceType = 'Backend'
        $otherIdentity = $done.Clone()
        $otherIdentity.Identity = "$([char]0x8d85)SyntheticCanary%2F`r`nInjected"
        $start,$done,$otherRole,$otherType,$otherIdentity,$end | Write-ApimDiagnosticLog -Directory $dir
        $aliases = Get-Content -LiteralPath $ai | ConvertFrom-Json -AsHashtable | ForEach-Object { $_["alias"] } | Where-Object { $_ }
        ($aliases | Sort-Object -Unique).Count | Should -Be 4
        (Get-Content -LiteralPath $private,$ai -Raw) -join '' | Should -Not -Match 'SyntheticCanary|Injected|%2F|\u8d85'
        $another = [IO.Directory]::CreateDirectory((Join-Path $dir 'another')).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($another,[IO.UnixFileMode]448) }
        $start,$done,$end | Write-ApimDiagnosticLog -Directory $another
        $again = Get-Content -LiteralPath (Join-Path $another 'migration-ai.jsonl') | ConvertFrom-Json
        $aliases | Should -Not -Contain $again[1].alias
    }

    It 'rejects <Field> outside the schema' -ForEach @(
        @{Field='Event';Bad='SyntheticCanary'}
        @{Field='Status';Bad="COMPLETE`r`nSyntheticCanary"}
        @{Field='Role';Bad='Source/SyntheticCanary'}
        @{Field='Code';Bad=@{token='SyntheticCanary'}}
        @{Field='ResourceType';Bad="Api$([char]0x00ad)"}
        @{Field='Identity';Bad=@('SyntheticCanary')}
        @{Field='Payload';Bad=@{nested=@{password='SyntheticCanary'}}}
        @{Field='Exception';Bad=[Exception]::new('SyntheticCanary')}
        @{Field='alias';Bad='SyntheticCanary'}
        @{Field='Retry';Bad=1}
    ) {
        $done[$Field] = $Bad
        { $start,$done,$end | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $ai | Should -BeFalse
        (Get-Content -LiteralPath $private,"$ai.pending" -Raw) -join '' | Should -Not -Match 'SyntheticCanary'
    }

    It 'rejects invalid retry <Bad>' -ForEach @(
        @{Bad='1'},@{Bad=0},@{Bad=3},@{Bad=$true}
    ) {
        $retry.Retry = $Bad
        { $start,$retry,$end | Write-ApimDiagnosticLog -Directory $dir -Overrides @{MaxRetries=2} } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $ai | Should -BeFalse
    }

    It 'never publishes an incomplete or misordered run <_>' -ForEach 'missingStart','missingFinish','afterFinish','repeatedStart' {
        $events = switch ($_){
            missingStart { $done,$end }
            missingFinish { $start,$done }
            afterFinish { $start,$end,$done }
            repeatedStart { $start,$start,$end }
        }
        { $events | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $ai | Should -BeFalse
    }

    It 'rejects Git ancestors and traversal before file creation' {
        [IO.File]::WriteAllText((Join-Path $dir '.git'),'gitdir: synthetic')
        $child = [IO.Directory]::CreateDirectory((Join-Path $dir 'nested')).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($child,[IO.UnixFileMode]448) }
        { $start,$end | Write-ApimDiagnosticLog -Directory $child } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        @(Get-ChildItem -LiteralPath $child -Force).Count | Should -Be 0
    }

    It 'rejects relative and parent paths' {
        foreach ($path in '.',"$dir/../dummy",$dir.Replace('/','/./')) {
            if ($path -ceq $dir) { continue }
            { $start,$end | Write-ApimDiagnosticLog -Directory $path } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        }
    }

    It 'rejects symlinks and broad permissions' -Skip:$IsWindows {
        $link = "$dir-link"
        [void][IO.Directory]::CreateSymbolicLink($link,$dir)
        { $start,$end | Write-ApimDiagnosticLog -Directory $link } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]493)
        { $start,$end | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $private | Should -BeFalse
    }

    It 'creates owner-only files' -Skip:$IsWindows {
        $start,$end | Write-ApimDiagnosticLog -Directory $dir
        foreach ($file in $private,$ai) {
            [int][IO.File]::GetUnixFileMode($file) | Should -Be 384
        }
    }

    It 'does not overwrite existing <Name>' -ForEach @(
        @{Name='migration-private.log'},@{Name='migration-ai.jsonl'},@{Name='migration-ai.jsonl.pending'}
    ) {
        $file = Join-Path $dir $Name
        [IO.File]::WriteAllText($file,'preserve')
        { $start,$end | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        [IO.File]::ReadAllText($file) | Should -BeExactly 'preserve'
    }

    It 'stops when alias allocation repeatedly collides' {
        InModuleScope Logging {
            InModuleScope Anonymization {
                Mock Get-RandomAlias { 'a' * 32 }
                $context = @{Map=@{};Used=[Collections.Generic.HashSet[string]]::new()}
                Resolve-ResourceAlias $context 'one' | Should -BeExactly ('a' * 32)
                { Resolve-ResourceAlias $context 'two' } | Should -Throw
            }
        }
    }

    It 'never serializes extra PowerShell properties on valid primitive values' {
        $retry.Retry = 1 | Add-Member -NotePropertyName Extra -NotePropertyValue 'SyntheticCanary' -PassThru
        $done.Status = 'DENIED' | Add-Member -NotePropertyName Extra -NotePropertyValue 'SyntheticCanary' -PassThru
        $start,$retry,$done,$end | Write-ApimDiagnosticLog -Directory $dir
        (Get-Content -LiteralPath $private,$ai -Raw) -join '' | Should -Not -Match 'SyntheticCanary'
        (Get-Content -LiteralPath $ai | ConvertFrom-Json)[1].retry | Should -Be 1
    }

    It 'does not replace a file introduced during the run' {
        {
            & {
                $start
                [IO.File]::WriteAllText($ai,'preserve')
                $end
            } | Write-ApimDiagnosticLog -Directory $dir
        } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        [IO.File]::ReadAllText($ai) | Should -BeExactly 'preserve'
        Test-Path -LiteralPath "$ai.pending" | Should -BeTrue
    }

    It 'keeps the AI file pending until the producer finishes' {
        & {
            $start
            $done
            $end
            if ([IO.File]::Exists($ai) -or -not [IO.File]::Exists("$ai.pending")) { throw 'Early publication.' }
        } | Write-ApimDiagnosticLog -Directory $dir
        Test-Path -LiteralPath $ai | Should -BeTrue
    }

    It 'detects substitution of the pending AI file before publishing' -Skip:$IsWindows {
        {
            & {
                $start
                [IO.File]::Move("$ai.pending","$ai.displaced",$false)
                [IO.File]::WriteAllText("$ai.pending",'SyntheticCanary')
                [IO.File]::SetUnixFileMode("$ai.pending",[IO.UnixFileMode]384)
                $end
            } | Write-ApimDiagnosticLog -Directory $dir
        } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $ai | Should -BeFalse
        [IO.File]::ReadAllText("$ai.pending") | Should -BeExactly 'SyntheticCanary'
    }

    It 'does not publish when the private writer fails' {
        Mock -ModuleName Logging Open-ApimPrivateWriter { throw 'SyntheticCanary' }
        { $start,$end | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage 'OUTPUT_FAILED'
        Test-Path -LiteralPath $ai | Should -BeFalse
    }
    It 'reports only a fixed warning if cleanup also fails' {
        Mock -ModuleName Logging Open-ApimPrivateWriter {
            $writer = [pscustomobject]@{}
            $writer | Add-Member ScriptMethod Dispose { throw 'SyntheticCanary' }
            $writer
        }
        Mock -ModuleName Logging Write-Warning {}
        { $start,$end | Write-ApimDiagnosticLog -Directory $dir } | Should -Throw -ExpectedMessage OUTPUT_FAILED
        Should -Invoke Write-Warning -ModuleName Logging -Times 2 -Exactly -ParameterFilter { $Message -ceq 'Log close failed.' }
        Test-Path -LiteralPath $ai | Should -BeFalse
    }

    It 'supports streaming Execute and Validate audit sessions without leaking identities' {
        $execDir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($execDir, [IO.UnixFileMode]448) }
        $session = Open-ApimDiagnosticSession -Directory $execDir -Phase 'Execute'
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = 'EXECUTION_STARTED' }
        # Live tailing: migration-private.log must be readable and flushed while the session is still open
        $liveStream = [IO.File]::Open((Join-Path $execDir 'migration-private.log'), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $reader = [IO.StreamReader]::new($liveStream)
            $liveText = $reader.ReadToEnd()
        } finally { $liveStream.Dispose() }
        $liveText | Should -Match 'EXECUTION_STARTED'
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = 'PREFLIGHT_FINISHED'; Status = 'READY' }
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = 'RESOURCE_CREATED'; Role = 'Target'; ResourceType = 'Subscription'; Identity = 'SyntheticCanarySub'; Status = 'CREATED' }
        Write-ApimDiagnosticRecord -Session $session -Record @{ Event = 'EXECUTION_FINISHED'; Status = 'COMPLETE' }
        Close-ApimDiagnosticSession -Session $session

        $aiRows = Get-Content -LiteralPath (Join-Path $execDir 'migration-ai.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }
        $aiRows.Count | Should -Be 4
        $aiRows[0].phase | Should -BeExactly 'Execute'
        $aiRows[2].event | Should -BeExactly 'RESOURCE_CREATED'
        $aiRows[2].status | Should -BeExactly 'CREATED'
        (Get-Content -LiteralPath (Join-Path $execDir 'migration-private.log') -Raw) | Should -Not -Match 'SyntheticCanarySub'

        $valDir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($valDir, [IO.UnixFileMode]448) }
        $valSession = Open-ApimDiagnosticSession -Directory $valDir -Phase 'Validate'
        Write-ApimDiagnosticRecord -Session $valSession -Record @{ Event = 'VALIDATION_STARTED' }
        Write-ApimDiagnosticRecord -Session $valSession -Record @{ Event = 'VALIDATION_FINISHED'; Status = 'MATCH' }
        Close-ApimDiagnosticSession -Session $valSession
        ((Get-Content -LiteralPath (Join-Path $valDir 'migration-ai.jsonl') | Select-Object -First 1) | ConvertFrom-Json).phase | Should -BeExactly 'Validate'

        $abortDir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($abortDir, [IO.UnixFileMode]448) }
        $abortSession = Open-ApimDiagnosticSession -Directory $abortDir -Phase 'Execute'
        Write-ApimDiagnosticRecord -Session $abortSession -Record @{ Event = 'EXECUTION_STARTED' }
        Close-ApimDiagnosticSession -Session $abortSession -Abort
        Test-Path -LiteralPath (Join-Path $abortDir 'migration-ai.jsonl') | Should -BeFalse
    }

    It 'enforces Anonymization schema fallbacks and strict invariants on malformed diagnostic events' {
        $cfgMod = Import-Module "$PSScriptRoot/../src/modules/Configuration.psm1" -PassThru -ErrorAction Stop
        $cfgObj = & $cfgMod { Get-ApimConfiguration }
        InModuleScope Logging -Parameters @{ Cfg = $cfgObj } {
            param($Cfg)
            InModuleScope Anonymization -Parameters @{ Cfg = $Cfg } {
                param($Cfg)
                Mock Get-RandomAlias { 'bad-alias' }
                $badCtx = @{ Map = @{}; Used = [Collections.Generic.HashSet[string]]::new() }
                { Resolve-ResourceAlias $badCtx 'k1' } | Should -Throw -ExpectedMessage 'Alias allocation failed.'

                $ctx = @{
                    Settings = $Cfg
                    Types    = @('Product')
                    Map      = @{}
                    Used     = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                }
                $diag = ConvertTo-ApimDiagnostic -Record @{ Event = 'PREFLIGHT_FINISHED'; Status = 'READY' } -Context $ctx
                $diag.Row.phase | Should -BeExactly $ctx.Settings.Mode
                { ConvertTo-ApimDiagnostic -Record 'not-a-dict' -Context $ctx } | Should -Throw -ExpectedMessage 'Expected event dictionary.'
                { ConvertTo-ApimDiagnostic -Record @{ 1 = 'PREFLIGHT_FINISHED' } -Context $ctx } | Should -Throw -ExpectedMessage 'Invalid field.'
                { ConvertTo-ApimDiagnostic -Record @{ Event = 'PREFLIGHT_FINISHED'; Retry = 1 } -Context $ctx } | Should -Throw -ExpectedMessage 'Missing field.'
                { ConvertTo-ApimDiagnostic -Record @{ Event = 'PREFLIGHT_FINISHED'; Status = 'READY'; Code = 'OUTPUT_FAILED' } -Context $ctx } | Should -Throw -ExpectedMessage 'Contradictory status.'
                { ConvertTo-ApimDiagnostic -Record @{ Event = 'PREFLIGHT_FINISHED'; Unused = 'x' } -Context $ctx } | Should -Throw -ExpectedMessage 'Missing field.'
                { ConvertTo-ApimDiagnostic -Record @{ Event = 'PREFLIGHT_FINISHED'; Status = 'READY'; Unused = 'x' } -Context $ctx } | Should -Throw -ExpectedMessage 'Unexpected field count.'
                $badReady = [ordered]@{ Event = 'RESOURCE_CREATED'; Role = 'Target'; ResourceType = 'Product'; Identity = '/p/1'; Status = 'COMPLETE'; Code = 'OUTPUT_FAILED' }
                $ctxReady = @{
                    Settings = $Cfg
                    Types    = @('Product')
                    Phase    = 'Execute'
                    Map      = @{ 'Target/Product//p/1' = ('b' * 32) }
                    Used     = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                }
                { ConvertTo-ApimDiagnostic -Record $badReady -Context $ctxReady } | Should -Throw -ExpectedMessage 'Contradictory status.'
            }
        }
    }
}
