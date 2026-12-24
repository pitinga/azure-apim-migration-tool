#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }
BeforeAll {
    $build = Join-Path $PSScriptRoot '../scripts/Build-Distribution.ps1'
    $name = 'Azure-APIm-Migration-Tool.ps1'
    $package = Join-Path $TestDrive $name
    $script:firstBuild = & $build -OutputDirectory $TestDrive
    $text = [IO.File]::ReadAllText($package)
    $encoded = [regex]::Match($text,"(?m)^\`$payload = '([^']+)'").Groups[1].Value
    $original = [Convert]::FromBase64String($encoded)
    $checksum = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($original))
    $executable = (Get-Process -Id $PID).Path
    $sourceId = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo"
    $targetId = $sourceId.Replace('source-demo','target-demo')

    function Get-TestFolder {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString())))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir.FullName,[IO.UnixFileMode]448) }
        $dir.FullName
    }

    function Invoke-IsolatedPackage {
        param([string] $Path,[string] $Operation='VerifyPackage',[string] $Destination,[string] $InvDir,[string] $OutDir,[string] $BeforeDir,[switch] $IncludeRuntimeCheck,[switch] $EnableDebug)
        $start = [Diagnostics.ProcessStartInfo]::new($executable)
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        foreach ($key in 'TMP','TEMP','TMPDIR') { $start.Environment[$key]=$tempRoot }
        $start.Environment['PATH']=$script:stubRoot
        foreach ($part in '-NoProfile','-NonInteractive','-File',$Path,'-Mode',$Operation) { $start.ArgumentList.Add($part) }
        if ($Destination) {
            foreach ($part in '-SourceResourceId',$sourceId,'-TargetResourceId',$targetId,'-OutputDirectory',$Destination) {
                $start.ArgumentList.Add($part)
            }
        }
        if ($InvDir) { foreach ($part in '-InventoryDirectory',$InvDir) { $start.ArgumentList.Add($part) } }
        if ($BeforeDir) { foreach ($part in '-BaselineInventoryDirectory',$BeforeDir) { $start.ArgumentList.Add($part) } }
        if ($OutDir) { foreach ($part in '-OutputDirectory',$OutDir) { $start.ArgumentList.Add($part) } }
        if ($IncludeRuntimeCheck) { $start.ArgumentList.Add('-IncludeRuntimeCheck') }
        if ($EnableDebug) { $start.ArgumentList.Add('-Debug') }
        $child = [Diagnostics.Process]::Start($start)
        try {
            $stdout = $child.StandardOutput.ReadToEndAsync()
            $stderr = $child.StandardError.ReadToEndAsync()
            if (-not $child.WaitForExit(60000)) {
                $child.Kill($true)
                throw 'Test timeout.'
            }
            @{Code=$child.ExitCode;Output=$stdout.Result.Trim();Failure=$stderr.Result}
        } finally { $child.Dispose() }
    }

    function Get-ChangedPackage {
        param([string] $Case)
        $buffer = [IO.MemoryStream]::new()
        try {
            $buffer.Write($original)
            $buffer.Position = 0
            $zip = [IO.Compression.ZipArchive]::new($buffer,'Update',$true)
            try {
                $last = $zip.Entries[-1]
                $file = $last.FullName
                switch ($Case) {
                    traversal { $file='../outside.psm1' }
                    absolute { $file='/outside.psm1' }
                    duplicate { $file=$zip.Entries[0].FullName }
                    unexpected { $file='Other.psm1' }
                    link { $last.ExternalAttributes=0xA1FF0000 }
                    missing { $last.Delete() }
                    oversized { $size=1MB+1 }
                    modified { $size=12 }
                    extra { $null=$zip.CreateEntry('Extra.psm1') }
                }
                if ($Case -in 'traversal','absolute','duplicate','unexpected','oversized','modified') {
                    $last.Delete()
                    $entry = $zip.CreateEntry($file)
                    $entry.ExternalAttributes=0
                    $writer = $entry.Open()
                    try {
                        if ($Case -in 'oversized','modified') { $writer.Write([byte[]]::new($size)) }
                        else { $writer.WriteByte(65) }
                    } finally { $writer.Dispose() }
                }
            } finally { $zip.Dispose() }
            $changed = $buffer.ToArray()
        } finally { $buffer.Dispose() }
        # Recompute outer digest so tests reach entry validation.
        $hash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($changed))
        $text.Replace($encoded,[Convert]::ToBase64String($changed)).Replace($checksum,$hash)
    }
}

Describe 'Single-file distribution' {
    BeforeEach {
        $tempRoot = Get-TestFolder
        $script:stubRoot = Get-TestFolder
        $script:sentinel = Join-Path $tempRoot 'outside.psm1'
        [IO.File]::WriteAllText($script:sentinel,'retain')
    }
    AfterEach {
        [IO.File]::ReadAllText($script:sentinel) | Should -BeExactly 'retain'
        @(Get-ChildItem -LiteralPath $tempRoot -Force -Filter 'apim-modules-*').Count | Should -Be 0
    }

    It 'builds identical bytes twice and refuses to overwrite' {
        $other = Get-TestFolder
        $second = & $build -OutputDirectory $other
        $script:firstBuild.Hash | Should -BeExactly $second.Hash
        { & $build -OutputDirectory $other } | Should -Throw
        (Get-FileHash -LiteralPath $second.Path).Hash | Should -BeExactly $script:firstBuild.Hash
    }

    It 'contains only the twenty-one source modules with matching bytes' {
        $stream = [IO.MemoryStream]::new($original,$false)
        try {
            $zip = [IO.Compression.ZipArchive]::new($stream,'Read')
            try {
                $zip.Entries.Count | Should -Be 21
                foreach ($entry in $zip.Entries) {
                    $entry.FullName | Should -Match '^[a-z-]+\.psm1$'
                    $reader = $entry.Open()
                    try {
                        $bytes = [IO.MemoryStream]::new()
                        try {
                            $reader.CopyTo($bytes)
                            $actual = [Text.Encoding]::UTF8.GetString($bytes.ToArray())
                        } finally { $bytes.Dispose() }
                    } finally { $reader.Dispose() }
                    $path = Join-Path $PSScriptRoot "../src/modules/$($entry.FullName)"
                    $actual.Replace("`r`n","`n") | Should -BeExactly ([IO.File]::ReadAllText($path).Replace("`r`n","`n"))
                }
            } finally { $zip.Dispose() }
        } finally { $stream.Dispose() }
    }

    It 'verifies without az or a source checkout beside the script' {
        $result = Invoke-IsolatedPackage $package
        $result.Code | Should -Be 0
        $result.Output | Should -BeExactly PACKAGE_VERIFIED
        $result.Failure | Should -BeNullOrEmpty
    }

    It 'fails closed on <_> and cleans partial extraction' -ForEach 'corrupt','traversal','absolute','duplicate','unexpected','link','missing','oversized','modified','extra' {
        $bad = if ($_ -eq 'corrupt') { $text.Replace($checksum,('0'*64)) } else { Get-ChangedPackage $_ }
        $badPath = Join-Path $tempRoot $name
        [IO.File]::WriteAllText($badPath,$bad)
        $result = Invoke-IsolatedPackage -Path $badPath -Operation Inventory -Destination (Get-TestFolder)
        $result.Code | Should -Not -Be 0
        $result.Failure | Should -Match 'PACKAGE_FAILED'
        $result.Output | Should -BeNullOrEmpty
    }

    It 'does not print synthetic exception details in normal console or Debug mode' {
        # Change only a disposable copy of the launcher to inject a failure before dispatch.
        $badPath = Join-Path $tempRoot $name
        $needle = "throw 'Build required.'"
        $text.Contains($needle) | Should -BeTrue
        $changed = $text.Replace('if (-not $manifest.Count) { ' + $needle + ' }', "throw 'SyntheticExceptionSecretCanary'")
        $changed | Should -Not -BeExactly $text
        [IO.File]::WriteAllText($badPath,$changed)
        foreach ($debugEnabled in $false,$true) {
            $result = Invoke-IsolatedPackage -Path $badPath -Operation Inventory -EnableDebug:$debugEnabled
            $result.Code | Should -Be 1
            $result.Failure | Should -Match 'PACKAGE_FAILED'
            $result.Output | Should -Match 'PACKAGE_FAILED'
            ($result.Output + $result.Failure) | Should -Not -Match 'SyntheticExceptionSecretCanary'
        }
    }

    It 'rejects missing CLI before writing inventory' {
        $outDir = Get-TestFolder
        $result = Invoke-IsolatedPackage -Path $package -Operation Inventory -Destination $outDir
        $result.Code | Should -Not -Be 0
        $result.Failure | Should -Match 'INVENTORY_FAILED'
        @(Get-ChildItem -LiteralPath $outDir -Force).Count | Should -Be 0
    }

    It 'fails closed in standalone Execute and Validate modes when inputs or az CLI are missing' {
        $missExec = Invoke-IsolatedPackage -Path $package -Operation Execute
        $missExec.Code | Should -Not -Be 0
        $missExec.Failure | Should -Match 'EXECUTION_FAILED'

        $missVal = Invoke-IsolatedPackage -Path $package -Operation Validate -IncludeRuntimeCheck
        $missVal.Code | Should -Not -Be 0
        $missVal.Failure | Should -Match 'VALIDATION_FAILED'

        $invDir = Get-TestFolder
        $execOut = Get-TestFolder
        $cliExec = Invoke-IsolatedPackage -Path $package -Operation Execute -InvDir $invDir -OutDir $execOut
        $cliExec.Code | Should -Not -Be 0
        $cliExec.Failure | Should -Match 'EXECUTION_FAILED'
        @(Get-ChildItem -LiteralPath $execOut -Force).Count | Should -Be 0

        $valOut = Get-TestFolder
        $cliVal = Invoke-IsolatedPackage -Path $package -Operation Validate -InvDir $invDir -OutDir $valOut -IncludeRuntimeCheck
        $cliVal.Code | Should -Not -Be 0
        $cliVal.Failure | Should -Match 'VALIDATION_FAILED'
        @(Get-ChildItem -LiteralPath $valOut -Force).Count | Should -Be 0
    }

    It 'runs standalone offline comparison without a CLI and rejects invalid evidence safely' {
        $before = Get-TestFolder
        $after = Get-TestFolder
        $result = Invoke-IsolatedPackage -Path $package -Operation CompareInventory -InvDir $after -BeforeDir $before
        $result.Code | Should -Be 2
        $result.Failure | Should -BeNullOrEmpty
        ($result.Output | ConvertFrom-Json).Status | Should -BeExactly INVALID_INPUT
        @(Get-ChildItem -LiteralPath $before -Force).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $after -Force).Count | Should -Be 0
        (Invoke-IsolatedPackage -Path $package -Operation CompareInventory -InvDir $after).Code | Should -Be 1
        (Invoke-IsolatedPackage -Path $package -Operation VerifyPackage -BeforeDir $before).Code | Should -Be 1
    }

    It 'matches source inventory with a synthetic CLI denial and no HTTP' -Skip:(-not $IsLinux) {
        $stub = Join-Path $script:stubRoot 'az'
        [IO.File]::WriteAllText($stub,"#!/bin/sh`necho SyntheticCanary >&2`nexit 1`n")
        [IO.File]::SetUnixFileMode($stub,[IO.UnixFileMode]448)
        $outDir = Get-TestFolder
        $result = Invoke-IsolatedPackage -Path $package -Operation Inventory -Destination $outDir
        $result.Code | Should -Be 2
        $result.Output | Should -BeExactly PARTIAL
        $result.Failure | Should -BeNullOrEmpty
        Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force
        Import-Module "$PSScriptRoot/../src/modules/Inventory-Output.psm1" -Force
        Test-ApimInventoryPair $outDir | Should -BeTrue
        $originalPath = $env:PATH
        $sourceDir = Get-TestFolder
        $data = $null
        try {
            $env:PATH = $script:stubRoot
            Invoke-ApimInventory $sourceId $targetId $sourceDir ([ref]$data) | Should -BeExactly $result.Output
        } finally { $env:PATH = $originalPath }
        $comparison = Invoke-IsolatedPackage -Path $package -Operation CompareInventory -BeforeDir $outDir -InvDir $sourceDir
        $comparison.Code | Should -Be 2
        ($comparison.Output | ConvertFrom-Json).Status | Should -BeExactly INCOMPLETE
        foreach ($file in 'source.json','target.json') {
            $actual = Get-Content -Raw -LiteralPath (Join-Path $outDir $file) | ConvertFrom-Json -AsHashtable
            $expected = Get-Content -Raw -LiteralPath (Join-Path $sourceDir $file) | ConvertFrom-Json -AsHashtable
            $actual.collections.Service.Code | Should -Be AUTHENTICATION_FAILED
            foreach ($key in 'runId','capturedAtUtc','pairSha256') {
                $actual.Remove($key)
                $expected.Remove($key)
            }
            InModuleScope Inventory-Output -Parameters @{Left=$actual;Right=$expected} {
                param($Left,$Right)
                Assert-SameJson -Left $Left -Right $Right
            }
        }
        foreach ($file in 'migration-private.log','migration-ai.jsonl') {
            Get-Content -Raw -LiteralPath (Join-Path $outDir $file) | Should -Not -Match 'SyntheticCanary|source-demo|target-demo'
        }
    }
}
