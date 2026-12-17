#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Plan-Approval.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Configuration.psm1" -Force
    $settings = Get-ApimConfiguration
    $source = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo"
    $script:target = $source.Replace('source-demo','target-demo')
    function Get-PrivateTestDirectory {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $TestDrive ([guid]::NewGuid().ToString()))).FullName
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]448) }
        return $dir
    }
    function Write-PrivateTestFile {
        param([string] $Path,[string] $Text)
        [IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false,$true))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($Path,[IO.UnixFileMode]384) }
    }
    function Get-TestPlanDigest {
        param([string] $Directory)
        return (Get-FileHash -LiteralPath (Join-Path $Directory $settings.Files.Plan) -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    function Write-TestApproval {
        param([string] $Directory,[string] $Digest)
        $request = @{schemaVersion=$settings.Schemas.Approval;decision=$settings.Planning.ApprovalDecision;planSha256=$Digest}
        Write-PrivateTestFile -Path (Join-Path $Directory $settings.Files.Approval) -Text ($request | ConvertTo-Json)
    }
}

Describe 'Immutable local review plan' {
    BeforeAll {
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{id=$base;name=$base.Split('/')[-1];type='Microsoft.ApiManagement/service';sku=@{name='Developer'}})
            } elseif ($ResourceType -eq 'Group') {
                $names = if ($Operation -eq 'Detail') { @($Identifiers['groupId']) } else { @('first','second','third') }
                $Data.Value = @(foreach ($name in $names) {
                    @{id="$base/groups/$name";name=$name;type='Microsoft.ApiManagement/service/groups';properties=@{type='custom'}}
                })
            }
            @{Status='COMPLETE';Pages=1;Code=$null}
        }
        $baseline = Get-PrivateTestDirectory
        $pair = $null
        Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $baseline -Data ([ref]$pair) | Should -Be PARTIAL
        $pairDigest = ([IO.File]::ReadAllText((Join-Path $baseline 'source.json')) | ConvertFrom-Json).pairSha256
        $selection = @{pairSha256=$pairDigest;include=@("$source/groups/second","$source/groups/first");exclude=@("$source/groups/third")}
        Write-PrivateTestFile -Path (Join-Path $baseline $settings.Files.Selection) -Text ($selection | ConvertTo-Json)
    }
    BeforeEach {
        $dir = Get-PrivateTestDirectory
        foreach ($name in $settings.Files.Source,$settings.Files.Target,$settings.Files.Selection) {
            Write-PrivateTestFile -Path (Join-Path $dir $name) -Text ([IO.File]::ReadAllText((Join-Path $baseline $name)))
        }
        $script:planPath = Join-Path $dir $settings.Files.Plan
        $script:approvalPath = Join-Path $dir $settings.Files.Approval
    }

    It 'publishes a deterministic private review and validates an explicit approval without write authority' {
        $before = @(Get-ChildItem -LiteralPath $dir -File | Get-FileHash)
        $report = Export-ApimReviewPlan -Directory $dir
        $report.Status | Should -Be BLOCKED
        $report.PlanCreated | Should -BeTrue
        $report.ReviewApproved | Should -BeFalse
        $report.Executable | Should -BeFalse
        ($report | ConvertTo-Json) | Should -Not -Match 'source-demo|target-demo|groups|subscriptions|Sha256|serviceIdentity'
        $plan = [IO.File]::ReadAllText($script:planPath) | ConvertFrom-Json
        $plan.ApprovalScope | Should -Be REVIEW_ONLY
        $plan.Review.Executable | Should -BeFalse
        $plan.Review.PairSha256 | Should -BeExactly $pairDigest
        $plan.Review.Selection.exclude | Should -BeExactly "$source/groups/third"
        $plan.Review.Items.Count | Should -Be 2
        $plan.Review.Compatibility.Items[0].ReuseAuthorized | Should -BeFalse
        if (-not $IsWindows) { [int][IO.File]::GetUnixFileMode($script:planPath) | Should -Be 384 }
        { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
        $hash = Get-TestPlanDigest $dir
        Write-TestApproval -Directory $dir -Digest $hash
        $approvalHash = (Get-FileHash -LiteralPath $script:approvalPath).Hash
        $result = Test-ApimReviewApproval -Directory $dir
        $result.ReviewApproved | Should -BeTrue
        $result.Executable | Should -BeFalse
        $result.Status | Should -Be BLOCKED
        ($result | ConvertTo-Json) | Should -Not -Match 'source-demo|target-demo|groups|subscriptions|Sha256'
        (Get-TestPlanDigest $dir) | Should -BeExactly $hash
        (Get-FileHash -LiteralPath $script:approvalPath).Hash | Should -BeExactly $approvalHash
        foreach ($file in $before) { (Get-FileHash -LiteralPath $file.Path).Hash | Should -BeExactly $file.Hash }
        { Export-ApimReviewPlan -Directory $dir } | Should -Throw -ExpectedMessage PLAN_FAILED
        (Get-TestPlanDigest $dir) | Should -BeExactly $hash
        { Test-ApimReviewApproval -Directory $baseline } | Should -Throw -ExpectedMessage APPROVAL_FAILED
    }

    It 'uses ShouldProcess without creating any pending or final plan in WhatIf' {
        $report = Export-ApimReviewPlan -Directory $dir -WhatIf
        $report.PlanCreated | Should -BeFalse
        $report.Executable | Should -BeFalse
        [IO.Path]::Exists($script:planPath) | Should -BeFalse
        [IO.Path]::Exists($script:planPath + $settings.Files.PendingSuffix) | Should -BeFalse
    }

    It 'never replaces an occupied <_> path' -ForEach 'plan','pending','approval','approvalPending' {
        $occupied = switch ($_) {
            plan { $script:planPath }
            pending { $script:planPath + $settings.Files.PendingSuffix }
            approval { $script:approvalPath }
            approvalPending { $script:approvalPath + $settings.Files.PendingSuffix }
        }
        Write-PrivateTestFile -Path $occupied -Text 'SyntheticCanary'
        { Export-ApimReviewPlan -Directory $dir } | Should -Throw -ExpectedMessage PLAN_FAILED
        [IO.File]::ReadAllText($occupied) | Should -BeExactly 'SyntheticCanary'
    }

    It 'rejects a dangling <_> sibling without altering the link' -ForEach 'plan','approval' -Skip:$IsWindows {
        $occupied = if ($_ -eq 'plan') { $script:planPath + $settings.Files.PendingSuffix } else { $script:approvalPath + $settings.Files.PendingSuffix }
        $missing = Join-Path $dir 'missing'
        [void][IO.File]::CreateSymbolicLink($occupied,$missing)
        { Export-ApimReviewPlan -Directory $dir } | Should -Throw -ExpectedMessage PLAN_FAILED
        [IO.FileInfo]::new($occupied).LinkTarget | Should -BeExactly $missing
        [IO.Path]::Exists($script:planPath) | Should -BeFalse
    }

    It 'rejects linked review inputs and preserves the original plan and approval' -Skip:$IsWindows {
        $null = Export-ApimReviewPlan -Directory $dir
        Write-TestApproval -Directory $dir -Digest (Get-TestPlanDigest $dir)
        foreach ($path in $script:planPath,$script:approvalPath) {
            $hash = (Get-FileHash -LiteralPath $path).Hash
            $original = $path + '.original'
            [IO.File]::Move($path,$original,$false)
            [void][IO.File]::CreateSymbolicLink($path,$original)
            { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
            (Get-FileHash -LiteralPath $original).Hash | Should -BeExactly $hash
            [IO.File]::Move($path,($path + '.link'),$false)
            [IO.File]::Move($original,$path,$false)
        }
    }

    It 'never overwrites a competing plan publisher after preflight' {
        Import-Module "$PSScriptRoot/../src/modules/Private-Storage.psm1" -Force
        Mock -ModuleName Plan-Approval Open-ApimPrivateWriter {
            [IO.File]::WriteAllText($script:planPath,'SyntheticCanary')
            Private-Storage\Open-ApimPrivateWriter -Path $Path
        }
        { Export-ApimReviewPlan -Directory $dir } | Should -Throw -ExpectedMessage PLAN_FAILED
        [IO.File]::ReadAllText($script:planPath) | Should -BeExactly 'SyntheticCanary'
        [IO.Path]::Exists($script:planPath + $settings.Files.PendingSuffix) | Should -BeTrue
        [IO.Path]::Exists($script:approvalPath) | Should -BeFalse
    }

    It 'rejects invalid approval: <_>' -ForEach 'wrongDigest','wrongDecision','wrongVersion','duplicate','extra','badJson','oversized','invalidDigest','wrongType','missingField','tampered','rehashed','changedSelection','changedPair','pendingPlan','pendingApproval' {
        $case = $_
        $null = Export-ApimReviewPlan -Directory $dir
        $hash = Get-TestPlanDigest $dir
        $approval = @{schemaVersion=1;decision='APPROVE_REVIEW_ONLY';planSha256=$hash}
        switch ($case) {
            wrongDigest { $approval.planSha256='0'*64 }
            wrongDecision { $approval.decision='CREATE' }
            wrongVersion { $approval.schemaVersion=2 }
            extra { $approval.execute=$true }
            invalidDigest { $approval.planSha256=$hash.ToUpperInvariant() }
            wrongType { $approval.schemaVersion='1' }
            missingField { $approval.Remove('decision') }
            tampered { Write-PrivateTestFile -Path $script:planPath -Text 'SyntheticCanary' }
            rehashed {
                $changed = [IO.File]::ReadAllText($script:planPath).Replace('"Executable": false','"Executable": true')
                $changed | Should -Not -BeExactly ([IO.File]::ReadAllText($script:planPath))
                Write-PrivateTestFile -Path $script:planPath -Text $changed
                $approval.planSha256=Get-TestPlanDigest $dir
            }
            changedSelection {
                $path = Join-Path $dir $settings.Files.Selection
                Write-PrivateTestFile -Path $path -Text ([IO.File]::ReadAllText($path) + ' ')
            }
            changedPair {
                $data = $null
                $other = Get-PrivateTestDirectory
                Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $other -Data ([ref]$data) | Should -Be PARTIAL
                foreach ($name in $settings.Files.Source,$settings.Files.Target) {
                    Write-PrivateTestFile -Path (Join-Path $dir $name) -Text ([IO.File]::ReadAllText((Join-Path $other $name)))
                }
                $otherDigest = ([IO.File]::ReadAllText((Join-Path $other 'source.json')) | ConvertFrom-Json).pairSha256
                $otherRequest = @{pairSha256=$otherDigest;include=$selection.include;exclude=$selection.exclude}
                Write-PrivateTestFile -Path (Join-Path $dir $settings.Files.Selection) -Text ($otherRequest | ConvertTo-Json)
            }
            pendingPlan { Write-PrivateTestFile -Path ($script:planPath + $settings.Files.PendingSuffix) -Text 'pending' }
            pendingApproval { Write-PrivateTestFile -Path ($script:approvalPath + $settings.Files.PendingSuffix) -Text 'pending' }
        }
        $json = $approval | ConvertTo-Json -Compress
        if ($case -eq 'duplicate') { $json='{"decision":"APPROVE_REVIEW_ONLY",'+$json.Substring(1) }
        if ($case -eq 'badJson') { $json='SyntheticCanary' }
        if ($case -eq 'oversized') { $json='x' * ($settings.Planning.ApprovalLimitBytes+1) }
        Write-PrivateTestFile -Path $script:approvalPath -Text $json
        $before = (Get-FileHash -LiteralPath $script:planPath).Hash
        { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
        (Get-FileHash -LiteralPath $script:planPath).Hash | Should -BeExactly $before
    }

    It 'rejects stale or future inventory, including approval after expiry' {
        $null = Export-ApimReviewPlan -Directory $dir
        Write-TestApproval -Directory $dir -Digest (Get-TestPlanDigest $dir)
        Mock -ModuleName Plan-Approval Get-PlanClock { [datetime]::UtcNow.AddHours(2) }
        { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
        { Export-ApimReviewPlan -Directory $baseline } | Should -Throw -ExpectedMessage PLAN_FAILED
        Mock -ModuleName Plan-Approval Get-PlanClock { [datetime]::UtcNow.AddHours(-2) }
        { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
    }

    It 'rejects a plan larger than its bound before publication' {
        InModuleScope Plan-Approval -Parameters @{Directory=$dir} {
            param($Directory)
            $testDirectory = $Directory
            $config = Get-ApimConfiguration
            $small = @{Schemas=$config.Schemas;Planning=@{
                ApprovalScope=$config.Planning.ApprovalScope; InventoryMaxAgeMinutes=$config.Planning.InventoryMaxAgeMinutes
                PlanLimitBytes=1
            }}
            { Get-PlanSnapshot -Directory $testDirectory -Settings $small } | Should -Throw -ExpectedMessage 'Oversized plan.'
        }
        [IO.Path]::Exists($script:planPath) | Should -BeFalse
    }

    It 'rejects permissive local approval input' {
        $null = Export-ApimReviewPlan -Directory $dir
        Write-TestApproval -Directory $dir -Digest (Get-TestPlanDigest $dir)
        if (-not $IsWindows) {
            [IO.File]::SetUnixFileMode($script:approvalPath,[IO.UnixFileMode]420)
            { Test-ApimReviewApproval -Directory $dir } | Should -Throw -ExpectedMessage APPROVAL_FAILED
        } else {
            # Windows ACL behavior is separately covered by platform-specific private storage tests.
            Test-ApimReviewApproval -Directory $dir | Select-Object -ExpandProperty Executable | Should -BeFalse
        }
    }

    It 'fails closed in all offline packaged modes without leaking invalid input or changing files' {
        $packageDirectory = Get-PrivateTestDirectory
        $package = & "$PSScriptRoot/../scripts/Build-Distribution.ps1" -OutputDirectory $packageDirectory
        $null = Export-ApimReviewPlan -Directory $dir
        Write-TestApproval -Directory $dir -Digest (Get-TestPlanDigest $dir)
        Write-PrivateTestFile -Path (Join-Path $dir $settings.Files.Selection) -Text '{"SyntheticCanary":"invalid"}'
        $before = @(Get-ChildItem -LiteralPath $dir -File | Get-FileHash)
        foreach ($mode in 'AnalyzeSelection','CreatePlan','VerifyApproval') {
            $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $start.Environment['PATH'] = $TestDrive
            foreach ($part in '-NoProfile','-NonInteractive','-File',$package.Path,'-Mode',$mode,'-InventoryDirectory',$dir) {
                $start.ArgumentList.Add($part)
            }
            $child = [Diagnostics.Process]::Start($start)
            try {
                $stdout = $child.StandardOutput.ReadToEndAsync()
                $stderr = $child.StandardError.ReadToEndAsync()
                if (-not $child.WaitForExit(60000)) { $child.Kill($true); throw 'Test timeout.' }
                $child.ExitCode | Should -Be 1
                $stdout.Result.Trim() | Should -BeNullOrEmpty
                $stderr.Result | Should -Match 'REVIEW_FAILED'
                $stderr.Result | Should -Not -Match 'SyntheticCanary|source-demo|target-demo|/subscriptions/|pairSha256'
                $stderr.Result | Should -Not -Match ([regex]::Escape($dir))
            } finally { $child.Dispose() }
        }
        @(Get-ChildItem -LiteralPath $dir -File).Count | Should -Be $before.Count
        foreach ($file in $before) { (Get-FileHash -LiteralPath $file.Path).Hash | Should -BeExactly $file.Hash }
    }

    It 'builds matching plan bytes and verifies approval in independent packaged processes with no CLI' {
        $package = & "$PSScriptRoot/../scripts/Build-Distribution.ps1" -OutputDirectory $TestDrive
        $other = Get-PrivateTestDirectory
        foreach ($name in $settings.Files.Source,$settings.Files.Target,$settings.Files.Selection) {
            Write-PrivateTestFile -Path (Join-Path $other $name) -Text ([IO.File]::ReadAllText((Join-Path $dir $name)))
        }
        $null = Export-ApimReviewPlan -Directory $dir
        $pwsh = (Get-Process -Id $PID).Path
        $saved = $env:PATH
        try {
            $env:PATH = $TestDrive
            $text = & $pwsh -NoProfile -NonInteractive -File $package.Path -Mode CreatePlan -InventoryDirectory $other
            $LASTEXITCODE | Should -Be 2
            ($text -join ' ') | Should -Match 'BLOCKED'
            ($text | ConvertFrom-Json).Executable | Should -BeFalse
            ($text -join ' ') | Should -Not -Match 'source-demo|target-demo|groups|subscriptions|Sha256'
            (Get-TestPlanDigest $other) | Should -BeExactly (Get-TestPlanDigest $dir)
            Write-TestApproval -Directory $other -Digest (Get-TestPlanDigest $other)
            $text = & $pwsh -NoProfile -NonInteractive -File $package.Path -Mode VerifyApproval -InventoryDirectory $other
            $LASTEXITCODE | Should -Be 2
            ($text | ConvertFrom-Json).ReviewApproved | Should -BeTrue
            ($text -join ' ') | Should -Match 'BLOCKED'
            ($text | ConvertFrom-Json).Executable | Should -BeFalse
            ($text -join ' ') | Should -Not -Match 'source-demo|target-demo|groups|subscriptions|Sha256'
        } finally { $env:PATH = $saved }
    }
}

Describe 'Canonical review and strict local age' {
    It 'canonicalizes sets independently of order and preserves nested scalar types' {
        InModuleScope Plan-Approval {
            $left = [Text.Json.JsonDocument]::Parse('{"b":[2,1,{"x":false}],"a":[],"c":null}')
            $right = [Text.Json.JsonDocument]::Parse('{"a":[],"b":[{"x":false},1,2],"c":null}')
            try {
                (ConvertTo-CanonicalReviewJson $left.RootElement) | Should -BeExactly (ConvertTo-CanonicalReviewJson $right.RootElement)
                (ConvertTo-CanonicalReviewJson $left.RootElement) | Should -BeExactly '{"a":[],"b":[1,2,{"x":false}],"c":null}'
            } finally { $left.Dispose(); $right.Dispose() }
        }
    }

    It 'rejects the exact expiry instant and non-UTC timestamps' {
        InModuleScope Plan-Approval {
            $settings = Get-ApimConfiguration
            $clock = [datetime]::UtcNow
            $age = $settings.Planning.InventoryMaxAgeMinutes
            { Assert-InventoryFreshness -CapturedAtUtc $clock.AddMinutes(-$age).ToString('O') -Now $clock -Settings $settings } | Should -Throw -ExpectedMessage 'Stale inventory.'
            { Assert-InventoryFreshness -CapturedAtUtc $clock.ToString('O').TrimEnd('Z') -Now $clock -Settings $settings } | Should -Throw -ExpectedMessage 'Stale inventory.'
            { Assert-InventoryFreshness -CapturedAtUtc $clock.AddMinutes(-$age).AddTicks(1).ToString('O') -Now $clock -Settings $settings } | Should -Not -Throw
        }
    }
}
