#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.3.0' }

BeforeAll {
    Import-Module "$PSScriptRoot/../src/modules/Inventory-APIm.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Plan-Approval.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Configuration.psm1" -Force
    Import-Module "$PSScriptRoot/../src/modules/Resource-Catalog.psm1" -Force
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
        Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $baseline -Data ([ref]$pair) | Should -Be COMPLETE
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
                Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $other -Data ([ref]$data) | Should -Be COMPLETE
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
        Mock -ModuleName Plan-Approval Get-PlanClock { [datetime]::UtcNow.AddMinutes($settings.Planning.InventoryMaxAgeMinutes + 1) }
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

Describe 'M3-4 Execution approval and read-only preflight' {
    BeforeAll {
        function Get-CompleteExecTestDir {
            param([string] $TargetProductState = 'ABSENT')
            $script:execTargetProductState = $TargetProductState
            $d = Get-PrivateTestDirectory
            Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @()
                if ($ResourceType -eq 'Service') {
                    $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                    $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
                } elseif ($ResourceType -eq 'Product' -and ($Role -eq 'Source' -or $script:execTargetProductState -eq 'PRESENT')) {
                    $Data.Value = @(@{
                        id = "$base/products/prod-1"; name = 'prod-1'; type = 'Microsoft.ApiManagement/service/products'
                        properties = @{ displayName = 'Demo Product'; subscriptionRequired = $true; state = 'published' }
                    })
                }
                @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $pair = $null
            Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $d -Data ([ref]$pair) | Should -Be COMPLETE
            $pairDigest = ([IO.File]::ReadAllText((Join-Path $d 'source.json')) | ConvertFrom-Json).pairSha256
            $sel = @{ pairSha256 = $pairDigest; include = @("$source/products/prod-1"); exclude = @() }
            Write-PrivateTestFile -Path (Join-Path $d $settings.Files.Selection) -Text ($sel | ConvertTo-Json)
            $null = Export-ApimReviewPlan -Directory $d
            return $d
        }
        function Write-TestExecutionApproval {
            param([string] $Directory, [string] $Digest, [string] $Decision = 'APPROVE_EXECUTION_ADDITIVE_ONLY', [string] $FileName = 'execution-approval.json')
            $req = @{ schemaVersion = $settings.Schemas.ExecutionApproval; decision = $Decision; planSha256 = $Digest }
            Write-PrivateTestFile -Path (Join-Path $Directory $FileName) -Text ($req | ConvertTo-Json)
        }
    }

    It 'logs safe ERROR detail when Export-ApimReviewPlan or Test-ApimExecutionApproval fails on stale or unapproved state' {
        $dStale = Get-CompleteExecTestDir
        $dApp = Get-CompleteExecTestDir
        Write-TestExecutionApproval -Directory $dApp -Digest (Get-TestPlanDigest $dApp)
        $msgs = [System.Collections.Generic.List[string]]::new()
        { Test-ApimExecutionApproval -Directory $dStale -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") } } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        ($msgs -join "`n") | Should -Match 'ERROR:\[Approval\] Rejected:'

        Remove-Item -LiteralPath (Join-Path $dStale 'plan.json') -Force
        Mock -ModuleName Plan-Approval Get-PlanClock { [datetime]::UtcNow.AddMinutes(481) }
        $msgs.Clear()
        { Export-ApimReviewPlan -Directory $dStale -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") } } | Should -Throw -ExpectedMessage 'PLAN_FAILED'
        ($msgs -join "`n") | Should -Match 'ERROR:\[Plan\] Failed: Inventory expired'

        $msgs.Clear()
        { Test-ApimExecutionApproval -Directory $dApp -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") } } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        ($msgs -join "`n") | Should -Match 'ERROR:\[Approval\] Rejected: Inventory expired'
    }

    It 'never propagates unknown exceptions to plan or approval progress' {
        $dPlan = Get-CompleteExecTestDir
        $dApproval = Get-CompleteExecTestDir
        Write-TestExecutionApproval -Directory $dApproval -Digest (Get-TestPlanDigest $dApproval)
        Remove-Item -LiteralPath (Join-Path $dPlan 'plan.json') -Force
        Mock -ModuleName Plan-Approval Assert-ApimPrivateDirectory { throw 'SyntheticExceptionSecretCanary' }
        $msgs = [Collections.Generic.List[string]]::new()
        { Export-ApimReviewPlan -Directory $dPlan -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") } } | Should -Throw -ExpectedMessage PLAN_FAILED
        { Test-ApimExecutionApproval -Directory $dApproval -OnProgress { param($lvl, $msg) $msgs.Add("$lvl`:$msg") } } | Should -Throw -ExpectedMessage APPROVAL_FAILED
        ($msgs -join "`n") | Should -Match 'ERROR:\[Plan\] Failed: PLAN_FAILED'
        ($msgs -join "`n") | Should -Match 'ERROR:\[Approval\] Rejected: APPROVAL_FAILED'
        ($msgs -join "`n") | Should -Not -Match 'SyntheticExceptionSecretCanary'
    }

    It 'rejects REVIEW_ONLY decisions, missing execution approval, tampered plan and incomplete/blocked plans' {
        $d = Get-CompleteExecTestDir
        $digest = Get-TestPlanDigest $d
        $ctx = $null

        { Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        $ctx | Should -BeNullOrEmpty

        # REVIEW_ONLY must never authorize execution even if placed in execution-approval.json.
        Write-TestApproval -Directory $d -Digest $digest
        { Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        Write-TestExecutionApproval -Directory $d -Digest $digest -Decision 'APPROVE_REVIEW_ONLY'
        { Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # Incomplete or unresolved-edge plan must fail execution approval.
        $dInc = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'Developer' } })
            } elseif ($ResourceType -eq 'Group') {
                if ($Role -eq 'Target') { return @{ Status = 'DENIED'; Pages = 0; Code = 'ACCESS_DENIED' } }
                $Data.Value = @(@{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ type = 'custom' } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $incPair = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dInc -Data ([ref]$incPair)
        $incPairDigest = ([IO.File]::ReadAllText((Join-Path $dInc 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dInc $settings.Files.Selection) -Text (@{ pairSha256 = $incPairDigest; include = @("$source/groups/g1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dInc
        Write-TestExecutionApproval -Directory $dInc -Digest (Get-TestPlanDigest $dInc)
        { Test-ApimExecutionApproval -Directory $dInc -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # Approval digest mismatch and tampered plan must fail.
        Write-TestExecutionApproval -Directory $d -Digest ('0' * 64)
        { Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        $tampered = ([IO.File]::ReadAllText((Join-Path $d $settings.Files.Plan)) | ConvertFrom-Json)
        $tampered.SchemaVersion = 99
        $tamperedText = ($tampered | ConvertTo-Json -Depth 32)
        Write-PrivateTestFile -Path (Join-Path $d $settings.Files.Plan) -Text $tamperedText
        Write-TestExecutionApproval -Directory $d -Digest (Get-TestPlanDigest $d)
        { Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx) } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
    }

    It 'blocks execution approval on projection conflict, unsupported M3 type, blocked identifiers and unresolved issues' {
        # Projection conflict (different displayName on occupied target product).
        $dDiff = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'Developer' } })
            } elseif ($ResourceType -eq 'Product') {
                $dn = if ($Role -eq 'Source') { 'Src' } else { 'TgtDifferent' }
                $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = $dn; subscriptionRequired = $true } })
            } elseif ($ResourceType -eq 'Backend') {
                if ($Role -eq 'Source') { $Data.Value = @(@{ id = "$base/backends/b1"; name = 'b1'; type = 'Microsoft.ApiManagement/service/backends'; properties = @{ url = 'https://api.example.invalid'; protocol = 'http' } }) }
            } elseif ($ResourceType -eq 'Group') {
                if ($Role -eq 'Source') { $Data.Value = @(@{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ type = 'system' } }) }
            } elseif ($ResourceType -eq 'Subscription') {
                if ($Role -eq 'Source') { $Data.Value = @(@{ id = "$base/subscriptions/s1"; name = 's1'; type = 'Microsoft.ApiManagement/service/subscriptions'; properties = @{ scope = '/products/missing'; state = 'active' } }) }
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pDiff = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dDiff -Data ([ref]$pDiff)
        $pd = ([IO.File]::ReadAllText((Join-Path $dDiff 'source.json')) | ConvertFrom-Json).pairSha256
        foreach ($selId in "$source/products/p1","$source/backends/b1","$source/groups/administrators","$source/subscriptions/s1") {
            $subDir = Get-PrivateTestDirectory
            foreach ($f in $settings.Files.Source,$settings.Files.Target) {
                Write-PrivateTestFile -Path (Join-Path $subDir $f) -Text ([IO.File]::ReadAllText((Join-Path $dDiff $f)))
            }
            Write-PrivateTestFile -Path (Join-Path $subDir $settings.Files.Selection) -Text (@{ pairSha256 = $pd; include = @($selId); exclude = @() } | ConvertTo-Json)
            $null = Export-ApimReviewPlan -Directory $subDir
            Write-TestExecutionApproval -Directory $subDir -Digest (Get-TestPlanDigest $subDir)
            { Test-ApimExecutionApproval -Directory $subDir } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        }
    }

    It 'verifies valid execution approval without granting write authority until GET-only preflight passes' {
        $d = Get-CompleteExecTestDir
        $digest = Get-TestPlanDigest $d
        Write-TestExecutionApproval -Directory $d -Digest $digest
        $ctx = $null
        $approval = Test-ApimExecutionApproval -Directory $d -Context ([ref]$ctx)
        $approval.ExecutionApproved | Should -BeTrue
        $approval.Executable | Should -BeFalse
        $approval.Status | Should -BeExactly 'APPROVED_PREFLIGHT_REQUIRED'
        $ctx.PreflightPassed | Should -BeFalse

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/prod-1"; name = 'prod-1'; properties = @{ displayName = 'Demo Product'; subscriptionRequired = $true; state = 'published' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @()
            return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
        }
        $pre = Invoke-ApimExecutionPreflight -Context $ctx
        $pre.Status | Should -BeExactly 'READY'
        $pre.Executable | Should -BeTrue
        $pre.PreflightPassed | Should -BeTrue
        $pre.CreateCount | Should -Be 1
        $pre.SkipCount | Should -Be 0
        $pre.PlanItems[0].Action | Should -BeExactly 'Create'
        $pre.PlanItems[0].Identifiers.productId | Should -BeExactly 'prod-1'
    }

    It 'marks verified occupied target items as SkipExisting on idempotent preflight and blocks on live target or source drift' {
        # Case 1: Target already has matching item -> SkipExisting.
        $dOccupied = Get-CompleteExecTestDir -TargetProductState 'PRESENT'
        Write-TestExecutionApproval -Directory $dOccupied -Digest (Get-TestPlanDigest $dOccupied)
        $ctxOcc = $null
        $null = Test-ApimExecutionApproval -Directory $dOccupied -Context ([ref]$ctxOcc)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @(@{ id = "$base/products/prod-1"; name = 'prod-1'; properties = @{ displayName = 'Demo Product'; subscriptionRequired = $true; state = 'published' } })
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $preOcc = Invoke-ApimExecutionPreflight -Context $ctxOcc
        $preOcc.Status | Should -BeExactly 'READY'
        $preOcc.SkipCount | Should -Be 1
        $preOcc.PlanItems[0].Action | Should -BeExactly 'SkipExisting'

        # Case 2: Plan expected NOT_OBSERVED, but live target now has prod-1 -> promotes to SkipExisting if equivalent, blocks if not equivalent.
        $dDrift = Get-CompleteExecTestDir -TargetProductState 'ABSENT'
        Write-TestExecutionApproval -Directory $dDrift -Digest (Get-TestPlanDigest $dDrift)
        $ctxDrift = $null
        $null = Test-ApimExecutionApproval -Directory $dDrift -Context ([ref]$ctxDrift)
        $driftMsgs = [System.Collections.Generic.List[string]]::new()
        $prePromote = Invoke-ApimExecutionPreflight -Context $ctxDrift -OnProgress { param($lvl, $msg) $driftMsgs.Add("$lvl`:$msg") }
        $prePromote.Status | Should -BeExactly 'READY'
        $prePromote.Executable | Should -BeTrue
        $prePromote.SkipCount | Should -Be 1
        $prePromote.CreateCount | Should -Be 0
        $prePromote.PlanItems[0].Action | Should -BeExactly 'SkipExisting'
        ($driftMsgs -join "`n") | Should -Match 'INFO:\[Preflight\] Product already exists on Target and matches Source -> SkipExisting'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Product') {
                $disp = if ($Role -eq 'Source') { 'Demo Product' } else { 'Different' }
                $Data.Value = @(@{ id = "$base/products/prod-1"; properties = @{ displayName = $disp; subscriptionRequired = $true; state = 'published' } })
            } else { $Data.Value = @() }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $ctxDriftDiff = $null
        $null = Test-ApimExecutionApproval -Directory $dDrift -Context ([ref]$ctxDriftDiff)
        $diffMsgs = [System.Collections.Generic.List[string]]::new()
        $preDrift = Invoke-ApimExecutionPreflight -Context $ctxDriftDiff -OnProgress { param($lvl, $msg) $diffMsgs.Add("$lvl`:$msg") }
        $preDrift.Status | Should -BeExactly 'BLOCKED'
        $preDrift.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        $preDrift.Executable | Should -BeFalse
        ($diffMsgs -join "`n") | Should -Match 'DEBUG:\[Preflight\] Drift on Product reason=tgt-now-exists-not-equiv'

        # Case 3: Live source item disappeared -> PREFLIGHT_DRIFT.
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @(); return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
        }
        $missingMsgs = [System.Collections.Generic.List[string]]::new()
        (Invoke-ApimExecutionPreflight -Context $ctxDrift -OnProgress { param($lvl,$msg) $missingMsgs.Add("$lvl`:$msg") }).Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($missingMsgs -join "`n") | Should -Match 'DEBUG:.*reason=src-missing'

        # Case 4: Live service access denied -> ACCESS_DENIED / BLOCKED.
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead { $Data.Value = @(); return @{ Status = 'DENIED'; Pages = 0; Code = 'ACCESS_DENIED' } }
        $preDenied = Invoke-ApimExecutionPreflight -Context $ctxDrift
        $preDenied.Status | Should -BeExactly 'BLOCKED'
        $preDenied.Code | Should -BeExactly 'ACCESS_DENIED'

        # Case 5: Live target item read denied -> ACCESS_DENIED; occupied target missing live -> PREFLIGHT_DRIFT.
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($Role -eq 'Source') { $Data.Value = @(@{ id = "$base/products/prod-1"; properties = @{ displayName = 'Demo Product'; subscriptionRequired = $true; state = 'published' } }); return @{ Status = 'COMPLETE'; Pages = 1; Code = $null } }
            $Data.Value = @(); return @{ Status = 'DENIED'; Pages = 0; Code = 'ACCESS_DENIED' }
        }
        (Invoke-ApimExecutionPreflight -Context $ctxDrift).Code | Should -BeExactly 'ACCESS_DENIED'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($Role -eq 'Source') { $Data.Value = @(@{ id = "$base/products/prod-1"; properties = @{ displayName = 'Demo Product'; subscriptionRequired = $true; state = 'published' } }); return @{ Status = 'COMPLETE'; Pages = 1; Code = $null } }
            $Data.Value = @(); return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
        }
        $missingTargetMsgs = [System.Collections.Generic.List[string]]::new()
        (Invoke-ApimExecutionPreflight -Context $ctxOcc -OnProgress { param($lvl,$msg) $missingTargetMsgs.Add("$lvl`:$msg") }).Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($missingTargetMsgs -join "`n") | Should -Match 'DEBUG:.*reason=tgt-missing'

        # Case 6: Discovery-only link resources (ProductApiLink, ProductGroupLink, GroupMember) and empty Service data branch.
        $dLink = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') { $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'Developer' } }) }
            elseif ($ResourceType -eq 'Product' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } }) }
            elseif ($ResourceType -eq 'Api' -and $Role -eq 'Source') {
                $name = if ($Operation -eq 'Detail') { $Identifiers.apiId } else { 'a1' }
                $Data.Value = @(@{ id = "$base/apis/$name"; name = $name; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'a1'; type = 'http'; apiRevision = '1'; isCurrent = $true; protocols = @('https') } })
            }
            elseif ($ResourceType -eq 'ApiRevision' -and $Role -eq 'Source') { $Data.Value = @(@{ apiId = "$base/apis/a1;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true }) }
            elseif ($ResourceType -eq 'Group' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'G1'; type = 'custom' } }) }
            elseif ($ResourceType -eq 'ProductApi' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis' }) }
            elseif ($ResourceType -eq 'ProductApiLink' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/products/p1/apiLinks/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/a1" } }) }
            elseif ($ResourceType -eq 'ProductGroup' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups' }) }
            elseif ($ResourceType -eq 'ProductGroupLink' -and $Role -eq 'Source') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/products/groupLinks'; properties = @{ groupId = "$base/groups/g1" } }) }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pLink = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dLink -Data ([ref]$pLink)
        $pdLink = ([IO.File]::ReadAllText((Join-Path $dLink 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dLink $settings.Files.Selection) -Text (@{ pairSha256 = $pdLink; include = @("$source/apis/a1","$source/products/p1/apiLinks/a1","$source/products/p1/groupLinks/g1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dLink
        Write-TestExecutionApproval -Directory $dLink -Digest (Get-TestPlanDigest $dLink)
        $ctxLink = $null
        $null = Test-ApimExecutionApproval -Directory $dLink -Context ([ref]$ctxLink)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') { $Data.Value = @(@{ id = $base; sku = @{ name = 'Developer' } }); return @{ Status = 'COMPLETE'; Pages = 1; Code = $null } }
            if ($Role -eq 'Target') { $Data.Value = @(); return @{ Status = if ($Operation -eq 'Detail') { 'NOT_FOUND' } else { 'COMPLETE' }; Pages = 1; Code = $null } }
            if ($ResourceType -eq 'Product') { $Data.Value = @(@{ id = "$base/products/p1"; properties = @{ displayName = 'P1'; subscriptionRequired = $true } }) }
            elseif ($ResourceType -eq 'Api') { $Data.Value = @(@{ id = "$base/apis/a1"; properties = @{ displayName = 'A1'; path = 'a1'; type = 'http'; apiRevision = '1'; isCurrent = $true; protocols = @('https') } }) }
            elseif ($ResourceType -eq 'Group') { $Data.Value = @(@{ id = "$base/groups/g1"; properties = @{ displayName = 'G1'; type = 'custom' } }) }
            elseif ($ResourceType -eq 'ProductGroupLink') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/g1" }) }
            else { $Data.Value = @(@{ id = "$base/products/p1/apiLinks/other" }, @{ id = "$base/products/p1/apiLinks/a1" }) }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $preLink = Invoke-ApimExecutionPreflight -Context $ctxLink
        $preLink.Status | Should -BeExactly 'READY'
        $preLink.CreateCount | Should -Be 5
        ($preLink.PlanItems | Where-Object ResourceType -eq 'ProductApiLink').TargetArmId | Should -BeExactly "$($script:target)/products/p1/apis/a1"
        ($preLink.PlanItems | Where-Object ResourceType -eq 'ProductGroupLink').TargetArmId | Should -BeExactly "$($script:target)/products/p1/groups/g1"

        InModuleScope Plan-Approval {
            $wcGm = (Get-ApimResourceCatalog).WriteContracts | Where-Object ResourceType -eq 'GroupMember'
            $gmIds = Resolve-ApimExecutionIdentifier -WriteContract $wcGm -Item @{ SourceId = '/s/groups/g1/users/u1' } -SourceIndex @{} -SourceServiceId '/s'
            $gmIds.groupId | Should -BeExactly 'g1'
            $gmIds.userId | Should -BeExactly 'u1'
            (Format-WriteRelativePath -Template '/apis/{apiId}' -Identifiers @{ apiId = 'a1;rev=2' }) | Should -BeExactly '/apis/a1%3Brev%3D2'
            $pContract = (Get-ApimResourceCatalog).WriteContracts | Where-Object ResourceType -eq 'Product'
            (Test-ApimRecordEquivalence -SourceRecord @{ properties = @{ displayName = 'P1' } } -TargetRecord @{ properties = @{ displayName = 'Drift' } } -Contract $pContract -SourceServiceId '/s' -TargetServiceId '/t') | Should -BeFalse
        }

        # Empty Service data triggers PreflightDrift fallback code.
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead { $Data.Value = @(); return @{ Status = 'COMPLETE'; Pages = 1; Code = $null } }
        (Invoke-ApimExecutionPreflight -Context $ctxLink).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # Case 7: Forged context and Resolve-ContractIdentifiers negative checks.
        { Invoke-ApimExecutionPreflight -Context @{ Decision = 'APPROVE_REVIEW_ONLY' } } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
        InModuleScope Plan-Approval {
            { Resolve-ContractIdentifier -Template '/products/{productId}' -RelativePath '/products/p1/extra' } | Should -Throw -ExpectedMessage 'Path mismatch.'
            { Resolve-ContractIdentifier -Template '/products/{productId}' -RelativePath '/apis/a1' } | Should -Throw -ExpectedMessage 'Path literal mismatch.'
        }
    }

    It 'enforces A2 global/ApiPolicy blockers, A3 built-in SkipExisting, A4 derived GroupMember, and A5 SKU/metadata drift' {
        # A2 + A3 + A4 setup
        $dComplex = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Group') {
                if ($Operation -eq 'Detail') {
                    $gid = $Identifiers['groupId']
                    if ($Role -eq 'Source' -and $gid -eq 'g1') {
                        $Data.Value = @(@{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'G1'; type = 'custom' } })
                    } elseif ($gid -eq 'administrators') {
                        $Data.Value = @(@{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } })
                    }
                } elseif ($Role -eq 'Source') {
                    $Data.Value = @(
                        @{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } }
                        @{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'G1'; type = 'custom' } }
                    )
                } else {
                    $Data.Value = @(@{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } })
                }
            } elseif ($ResourceType -eq 'User' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } })
            } elseif ($ResourceType -eq 'GroupMember' -and $Role -eq 'Source' -and $Identifiers['groupId'] -eq 'g1') {
                $Data.Value = @(@{ id = "$base/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users' })
            } elseif ($ResourceType -eq 'Product' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } })
            } elseif ($ResourceType -eq 'ProductGroup' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups' })
            } elseif ($ResourceType -eq 'ProductGroupLink' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/p1/groupLinks/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/products/groupLinks'; properties = @{ groupId = "$base/groups/administrators" } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pairComplex = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dComplex -Data ([ref]$pairComplex)
        $pdComplex = ([IO.File]::ReadAllText((Join-Path $dComplex 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dComplex $settings.Files.Selection) -Text (@{
            pairSha256 = $pdComplex
            include    = @("$source/products/p1/groupLinks/administrators","$source/groups/g1")
            exclude    = @()
        } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dComplex
        Write-TestExecutionApproval -Directory $dComplex -Digest (Get-TestPlanDigest $dComplex)
        $ctxComplex = $null
        $appComplex = Test-ApimExecutionApproval -Directory $dComplex -Context ([ref]$ctxComplex)
        $appComplex.ExecutionApproved | Should -BeTrue
        @($ctxComplex.ExecutionItems | Where-Object Type -eq 'GroupMember').Count | Should -Be 1

        # Exercise derived GroupMember branches for ID_OCCUPIED, UNKNOWN and filtered-out edges
        InModuleScope Plan-Approval -Parameters @{ Pair = $ctxComplex.Pair; Rev = $ctxComplex.Review } {
            param($Pair,$Rev)
            $pOcc = $Pair | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable
            $pOcc.Target.relationships = @(@{ Kind = 'GroupMember'; From = "$($Rev.TargetServiceId)/groups/g1"; To = "$($Rev.TargetServiceId)/users/u1" })
            (Get-ApimDerivedGroupMember -Pair $pOcc -Review $Rev)[0].TargetEvidence | Should -BeExactly 'ID_OCCUPIED'
            $pUnk = $Pair | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable
            $pUnk.Target.collections['GroupMember'].Completeness = $false
            (Get-ApimDerivedGroupMember -Pair $pUnk -Review $Rev)[0].TargetEvidence | Should -BeExactly 'UNKNOWN'
            $pSkip = $Pair | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable
            $pSkip.Source.relationships += @(@{ Kind = 'GroupMember'; Resolution = 'RESOLVED'; From = "$($Rev.SourceServiceId)/groups/unselected"; To = "$($Rev.SourceServiceId)/users/u1" })
            @(Get-ApimDerivedGroupMember -Pair $pSkip -Review $Rev).Count | Should -Be 1
        }

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($Role -eq 'Target') {
                if ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') {
                    $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } })
                    return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
                }
                $Data.Value = @()
                return @{ Status = if ($Operation -eq 'Detail') { 'NOT_FOUND' } else { 'COMPLETE' }; Pages = 1; Code = $null }
            }
            if ($ResourceType -eq 'Product') { $Data.Value = @(@{ id = "$base/products/p1"; properties = @{ displayName = 'P1'; subscriptionRequired = $true } }) }
            elseif ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
            elseif ($ResourceType -eq 'Group') { $Data.Value = @(@{ id = "$base/groups/g1"; properties = @{ displayName = 'G1'; type = 'custom' } }) }
            elseif ($ResourceType -eq 'User') { $Data.Value = @(@{ id = "$base/users/u1"; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } }) }
            elseif ($ResourceType -eq 'GroupMember') { $Data.Value = @(@{ id = "$base/users/u1" }) }
            elseif ($ResourceType -eq 'ProductGroupLink') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/administrators" }) }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $preComplex = Invoke-ApimExecutionPreflight -Context $ctxComplex
        $preComplex.Status | Should -BeExactly 'READY'
        ($preComplex.PlanItems | Where-Object { $_.ResourceType -eq 'Group' -and $_.TargetArmId -like '*/groups/administrators' }).Action | Should -BeExactly 'SkipExisting'
        ($preComplex.PlanItems | Where-Object ResourceType -eq 'GroupMember').TargetArmId | Should -BeExactly "$($script:target)/groups/g1/users/u1"
        InModuleScope Plan-Approval {
            (Test-SourceMetadataDrift -LiveRecord @{} -SnapshotItem @{} -Entry @{ MetadataFields = @() }) | Should -BeFalse
        }

        # A5: Service identity mismatch and SKU mismatch both trigger PREFLIGHT_DRIFT
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = "$($SourceResourceId)/wrong"; sku = @{ name = 'Developer' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @()
            return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
        }
        (Invoke-ApimExecutionPreflight -Context $ctxComplex).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; sku = @{ name = 'Consumption' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @()
            return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
        }
        (Invoke-ApimExecutionPreflight -Context $ctxComplex).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # A5: Live Source metadata mutation and missing live property both trigger PREFLIGHT_DRIFT (lines 513 & 444/447)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
            } elseif ($Role -eq 'Source') {
                if ($ResourceType -eq 'ProductGroupLink') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/administrators" }) }
                elseif ($ResourceType -eq 'Product') { $Data.Value = @(@{ id = "$base/products/p1"; properties = @{ displayName = 'MutatedLive'; subscriptionRequired = $true } }) }
                elseif ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
                elseif ($ResourceType -eq 'Group') { $Data.Value = @(@{ id = "$base/groups/g1"; properties = @{ displayName = 'G1'; type = 'custom' } }) }
                elseif ($ResourceType -eq 'User') { $Data.Value = @(@{ id = "$base/users/u1"; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } }) }
                elseif ($ResourceType -eq 'GroupMember') { $Data.Value = @(@{ id = "$base/users/u1" }) }
            } else {
                if ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
                else { $Data.Value = @() }
            }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $metaMsgs = [System.Collections.Generic.List[string]]::new()
        (Invoke-ApimExecutionPreflight -Context $ctxComplex -OnProgress { param($lvl,$msg) $metaMsgs.Add("$lvl`:$msg") }).Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($metaMsgs -join "`n") | Should -Match 'DEBUG:.*reason=src-meta-drift'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
            } elseif ($Role -eq 'Source') {
                if ($ResourceType -eq 'ProductGroupLink') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/administrators" }) }
                elseif ($ResourceType -eq 'Product') { $Data.Value = @(@{ id = "$base/products/p1"; properties = @{ subscriptionRequired = $true } }) }
                elseif ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
                elseif ($ResourceType -eq 'Group') { $Data.Value = @(@{ id = "$base/groups/g1"; properties = @{ displayName = 'G1'; type = 'custom' } }) }
                elseif ($ResourceType -eq 'User') { $Data.Value = @(@{ id = "$base/users/u1"; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } }) }
                elseif ($ResourceType -eq 'GroupMember') { $Data.Value = @(@{ id = "$base/users/u1" }) }
            } else {
                if ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
                else { $Data.Value = @() }
            }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        (Invoke-ApimExecutionPreflight -Context $ctxComplex).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # B6/M9: Link match by properties.apiId, link non-match fallback, and default non-link non-match
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = $SourceResourceId
            if ($ResourceType -eq 'ProductApiLink') {
                $Data.Value = @(@{ id = "$base/products/p1/apiLinks/gen-1"; properties = @{ apiId = "$base/apis/a1" } })
            } elseif ($ResourceType -eq 'ProductGroupLink') {
                $Data.Value = @(@{ properties = @{} })
            } else {
                $Data.Value = @(@{ id = "$base/other" })
            }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $catEntries = InModuleScope Plan-Approval { $c = Get-ApimResourceCatalog; $m = @{}; foreach ($e in $c.Resources) { $m[$e.ResourceType] = $e }; $m }
        $chkApiLink = Invoke-ApimLiveResourceCheck -SourceId $source -TargetId $script:target -Role 'Source' -Entry $catEntries['ProductApiLink'] -ExpectedArmId "$source/products/p1/apis/a1" -WriteIds @{ productId = 'p1'; apiId = 'a1' }
        $chkApiLink.Exists | Should -BeTrue
        $chkGrpMiss = Invoke-ApimLiveResourceCheck -SourceId $source -TargetId $script:target -Role 'Source' -Entry $catEntries['ProductGroupLink'] -ExpectedArmId "$source/products/p1/groups/g1" -WriteIds @{ productId = 'p1'; groupId = 'g1' }
        $chkGrpMiss.Exists | Should -BeFalse
        $chkSvcMiss = Invoke-ApimLiveResourceCheck -SourceId $source -TargetId $script:target -Role 'Source' -Entry $catEntries['Service'] -ExpectedArmId $source -WriteIds @{}
        $chkSvcMiss.Exists | Should -BeFalse

        # A2: Explicitly excluding an owned ApiPolicy must block approval, even with a matching digest.
        $dApiPol = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Api' -and $Role -eq 'Source') {
                $apiId = if ($Operation -eq 'Detail') { "$base/apis/$($Identifiers['apiId'])" } else { "$base/apis/a1" }
                $rev = if ($Operation -eq 'Detail' -and $Identifiers['apiId'] -like '*;rev=*') { '1' } else { '1' }
                $Data.Value = @(@{ id = $apiId; name = $apiId.Split('/')[-1]; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'a1'; type = 'http'; apiRevision = $rev; isCurrent = $true; protocols = @('https') } })
            } elseif ($ResourceType -eq 'ApiRevision' -and $Role -eq 'Source') {
                $Data.Value = @(@{ apiId = "$base/apis/a1;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true })
            } elseif ($ResourceType -eq 'ApiPolicy' -and $Role -eq 'Source' -and $Identifiers['apiId'] -eq 'a1') {
                $Data.Value = @(@{ id = "$base/apis/a1/policies/policy"; name = 'policy'; type = 'Microsoft.ApiManagement/service/apis/policies'; properties = @{ format = 'rawxml'; value = '<policies/>' } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pApiPol = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dApiPol -Data ([ref]$pApiPol)
        $pdApiPol = ([IO.File]::ReadAllText((Join-Path $dApiPol 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dApiPol $settings.Files.Selection) -Text (@{ pairSha256 = $pdApiPol; include = @("$source/apis/a1"); exclude = @("$source/apis/a1/policies/policy") } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dApiPol
        Write-TestExecutionApproval -Directory $dApiPol -Digest (Get-TestPlanDigest $dApiPol)
        { Test-ApimExecutionApproval -Directory $dApiPol } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # M10: SkipExisting with drifted target property returns PREFLIGHT_DRIFT (line 533)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($Role -eq 'Target') {
                if ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') {
                    $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'DriftedAdmins'; type = 'system' } })
                } else {
                    $Data.Value = @()
                }
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($ResourceType -eq 'Product') { $Data.Value = @(@{ id = "$base/products/p1"; properties = @{ displayName = 'P1'; subscriptionRequired = $true } }) }
            elseif ($ResourceType -eq 'Group' -and $Identifiers['groupId'] -eq 'administrators') { $Data.Value = @(@{ id = "$base/groups/administrators"; properties = @{ displayName = 'Administrators'; type = 'system' } }) }
            elseif ($ResourceType -eq 'Group') { $Data.Value = @(@{ id = "$base/groups/g1"; properties = @{ displayName = 'G1'; type = 'custom' } }) }
            elseif ($ResourceType -eq 'User') { $Data.Value = @(@{ id = "$base/users/u1"; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } }) }
            elseif ($ResourceType -eq 'GroupMember') { $Data.Value = @(@{ id = "$base/users/u1" }) }
            elseif ($ResourceType -eq 'ProductGroupLink') { $Data.Value = @(@{ id = "$base/products/p1/groupLinks/administrators" }) }
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        (Invoke-ApimExecutionPreflight -Context $ctxComplex).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # M3: Preflight unexpected exception returns PREFLIGHT_DRIFT safely
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $(if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }); sku = @{ name = $sku } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            throw 'SyntheticPreflightBoom'
        }
        (Invoke-ApimExecutionPreflight -Context $ctxComplex).Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # A2: Association gap (INCONSISTENT dual ProductApiLinks) blocks execution approval
        $dAssoc = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Product' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } })
            } elseif ($ResourceType -eq 'Api' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'a1'; type = 'http'; protocols = @('https') } })
            } elseif ($ResourceType -eq 'ProductApiLink' -and $Role -eq 'Source') {
                $Data.Value = @(
                    @{ id = "$base/products/p1/apiLinks/l1"; name = 'l1'; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/a1" } }
                    @{ id = "$base/products/p1/apiLinks/l2"; name = 'l2'; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/a1" } }
                )
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pAssoc = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dAssoc -Data ([ref]$pAssoc)
        $pdAssoc = ([IO.File]::ReadAllText((Join-Path $dAssoc 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dAssoc $settings.Files.Selection) -Text (@{ pairSha256 = $pdAssoc; include = @("$source/products/p1/apiLinks/l1","$source/products/p1/apiLinks/l2"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dAssoc
        Write-TestExecutionApproval -Directory $dAssoc -Digest (Get-TestPlanDigest $dAssoc)
        { Test-ApimExecutionApproval -Directory $dAssoc } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # GlobalBlocker: Workspace on Source triggers WORKSPACE_COVERAGE_UNKNOWN
        $dWs = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Product' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } })
            } elseif ($ResourceType -eq 'Workspace' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/workspaces/w1"; name = 'w1'; type = 'Microsoft.ApiManagement/service/workspaces'; properties = @{ displayName = 'W1' } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pWs = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dWs -Data ([ref]$pWs)
        $pdWs = ([IO.File]::ReadAllText((Join-Path $dWs 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dWs $settings.Files.Selection) -Text (@{ pairSha256 = $pdWs; include = @("$source/products/p1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dWs
        Write-TestExecutionApproval -Directory $dWs -Digest (Get-TestPlanDigest $dWs)
        { Test-ApimExecutionApproval -Directory $dWs } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        $dSoap = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Api' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'a1'; type = 'soap'; protocols = @('https') } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pSoap = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dSoap -Data ([ref]$pSoap)
        $pdSoap = ([IO.File]::ReadAllText((Join-Path $dSoap 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dSoap $settings.Files.Selection) -Text (@{ pairSha256 = $pdSoap; include = @("$source/apis/a1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dSoap
        Write-TestExecutionApproval -Directory $dSoap -Digest (Get-TestPlanDigest $dSoap)
        { Test-ApimExecutionApproval -Directory $dSoap } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # A2: Inconsistent ProductApiLink vs ProductApi triggers Association gap block
        $dAssoc = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Product' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } })
            } elseif ($ResourceType -eq 'Api' -and $Role -eq 'Source') {
                $Data.Value = @(@{ id = "$base/apis/a1"; name = 'a1'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'A1'; path = 'a1'; type = 'http'; protocols = @('https') } })
            } elseif ($ResourceType -eq 'ProductApiLink' -and $Role -eq 'Source') {
                $Data.Value = @(
                    @{ id = "$base/products/p1/apiLinks/l1"; name = 'l1'; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/a1" } }
                    @{ id = "$base/products/p1/apiLinks/l2"; name = 'l2'; type = 'Microsoft.ApiManagement/service/products/apiLinks'; properties = @{ apiId = "$base/apis/a1" } }
                )
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pAssoc = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dAssoc -Data ([ref]$pAssoc)
        $pdAssoc = ([IO.File]::ReadAllText((Join-Path $dAssoc 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dAssoc $settings.Files.Selection) -Text (@{ pairSha256 = $pdAssoc; include = @("$source/products/p1/apiLinks/l1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dAssoc
        Write-TestExecutionApproval -Directory $dAssoc -Digest (Get-TestPlanDigest $dAssoc)
        { Test-ApimExecutionApproval -Directory $dAssoc } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'

        # Preflight catches unexpected exception during Service discovery check
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead { throw 'SyntheticServiceReadCrash' }
        $pfSvcErr = Invoke-ApimExecutionPreflight -Context $ctxComplex
        $pfSvcErr.Status | Should -BeExactly 'BLOCKED'
        $pfSvcErr.Code | Should -BeExactly 'PREFLIGHT_DRIFT'

        # Derived GroupMember targeting built-in group with NOT_OBSERVED in Target is blocked at approval
        $dBuiltinGm = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($ResourceType -eq 'Group') {
                $Data.Value = @(@{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } })
            } elseif ($ResourceType -eq 'User') {
                $Data.Value = @(@{ id = "$base/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'u1@example.invalid'; firstName = 'U'; lastName = 'One'; state = 'active' } })
            } elseif ($ResourceType -eq 'GroupMember' -and $Role -eq 'Source' -and $Identifiers['groupId'] -eq 'administrators') {
                $Data.Value = @(@{ id = "$base/users/u1"; name = 'u1'; type = 'Microsoft.ApiManagement/service/users' })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pBgm = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dBuiltinGm -Data ([ref]$pBgm)
        $pdBgm = ([IO.File]::ReadAllText((Join-Path $dBuiltinGm 'source.json')) | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dBuiltinGm $settings.Files.Selection) -Text (@{ pairSha256 = $pdBgm; include = @("$source/groups/administrators","$source/users/u1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimReviewPlan -Directory $dBuiltinGm
        Write-TestExecutionApproval -Directory $dBuiltinGm -Digest (Get-TestPlanDigest $dBuiltinGm)
        { Test-ApimExecutionApproval -Directory $dBuiltinGm } | Should -Throw -ExpectedMessage 'APPROVAL_FAILED'
    }

    It 'generates default eligible selection and SHA-256 bound execution approval cleanly and idempotently' {
        $dAuto = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $sku = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = $sku } })
            } elseif ($Role -eq 'Source') {
                $pool = @()
                if ($ResourceType -eq 'Group') {
                    $pool = @(
                        @{ id = "$base/groups/administrators"; name = 'administrators'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Administrators'; type = 'system' } },
                        @{ id = "$base/groups/g1"; name = 'g1'; type = 'Microsoft.ApiManagement/service/groups'; properties = @{ displayName = 'Partners'; type = 'custom' } }
                    )
                } elseif ($ResourceType -eq 'NamedValue') {
                    $pool = @(
                        @{ id = "$base/namedValues/nv-kv"; name = 'nv-kv'; type = 'Microsoft.ApiManagement/service/namedValues'; properties = @{ displayName = 'KV'; keyVault = @{ secretIdentifier = 'https://demo-kv.vault.azure.net/secrets/s1' } } },
                        @{ id = "$base/namedValues/nv-ok"; name = 'nv-ok'; type = 'Microsoft.ApiManagement/service/namedValues'; properties = @{ displayName = 'OK'; secret = $true } }
                    )
                } elseif ($ResourceType -eq 'Tag') {
                    $pool = @(@{ id = "$base/tags/t1"; name = 't1'; type = 'Microsoft.ApiManagement/service/tags'; properties = @{ displayName = 'T1' } })
                } elseif ($ResourceType -eq 'Api') {
                    $pool = @(
                        @{ id = "$base/apis/a-soap"; name = 'a-soap'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Soap'; path = 'soap'; type = 'soap'; apiRevision = '1'; isCurrent = $true; protocols = @('https') } },
                        @{ id = "$base/apis/a-http"; name = 'a-http'; type = 'Microsoft.ApiManagement/service/apis'; properties = @{ displayName = 'Http'; path = 'http'; type = 'http'; apiRevision = '1'; isCurrent = $true; protocols = @('https') } }
                    )
                } elseif ($ResourceType -eq 'ApiRevision') {
                    $aid = [string]$Identifiers['apiId']
                    $Data.Value = @(@{ id = "$base/apis/$aid;rev=1"; apiId = "$base/apis/$aid;rev=1"; apiRevision = '1'; isCurrent = $true; isOnline = $true })
                } elseif ($ResourceType -eq 'Subscription') {
                    $pool = @(
                        @{ id = "$base/subscriptions/s-all"; name = 's-all'; type = 'Microsoft.ApiManagement/service/subscriptions'; properties = @{ displayName = 'All'; scope = '/apis'; state = 'active' } },
                        @{ id = "$base/subscriptions/s-ok"; name = 's-ok'; type = 'Microsoft.ApiManagement/service/subscriptions'; properties = @{ displayName = 'Sub'; scope = "$base/products/p1"; state = 'active' } }
                    )
                } elseif ($ResourceType -eq 'Product') {
                    $pool = @(@{ id = "$base/products/p1"; name = 'p1'; type = 'Microsoft.ApiManagement/service/products'; properties = @{ displayName = 'P1'; subscriptionRequired = $true } })
                }
                if ($pool.Count -gt 0) {
                    if ($Operation -eq 'Detail') {
                        $rawId = [string]($Identifiers.Values | Select-Object -First 1)
                        $wanted = $rawId -replace ';rev=\d+$',''
                        $hit = $pool | Where-Object { $_.name -eq $wanted } | Select-Object -First 1
                        if ($null -ne $hit -and $rawId -like '*;rev=*') {
                            $copy = $hit.Clone()
                            $copy['id'] = "$base/apis/$rawId"
                            $copy['name'] = $rawId
                            $Data.Value = @($copy)
                        } else {
                            $Data.Value = @($hit)
                        }
                    } else {
                        $Data.Value = $pool
                    }
                }
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pAuto = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dAuto -Data ([ref]$pAuto)
        $selRes = Export-ApimDefaultSelection -Directory $dAuto
        $selRes.Created | Should -BeTrue
        $selRes.IncludedCount | Should -Be 3
        $selBody = Get-Content -Raw -LiteralPath $selRes.SelectionPath | ConvertFrom-Json
        $selBody.include | Should -Contain "$source/namedValues/nv-ok"
        $selBody.include | Should -Contain "$source/apis/a-http"
        $selBody.include | Should -Not -Contain "$source/groups/g1"
        $selBody.include | Should -Not -Contain "$source/subscriptions/s-ok"
        $selBody.include | Should -Not -Contain "$source/groups/administrators"
        $selBody.include | Should -Not -Contain "$source/namedValues/nv-kv"
        $selBody.include | Should -Not -Contain "$source/apis/a-soap"
        $selBody.include | Should -Not -Contain "$source/subscriptions/s-all"

        (Export-ApimDefaultSelection -Directory $dAuto).Created | Should -BeFalse

        $dAutoAccess = Get-PrivateTestDirectory
        $pAutoAccess = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dAutoAccess -Data ([ref]$pAutoAccess)
        $selAccessRes = Export-ApimDefaultSelection -Directory $dAutoAccess -IncludeOptionalAccess
        $selAccessRes.Created | Should -BeTrue
        $selAccessRes.IncludedCount | Should -Be 6
        $selAccessBody = Get-Content -Raw -LiteralPath $selAccessRes.SelectionPath | ConvertFrom-Json
        $selAccessBody.include | Should -Contain "$source/groups/g1"
        $selAccessBody.include | Should -Contain "$source/subscriptions/s-ok"

        $appRes = Export-ApimExecutionApproval -Directory $dAuto
        $appRes.Created | Should -BeTrue
        (Test-ApimExecutionApproval -Directory $dAuto).ExecutionApproved | Should -BeTrue
        (Export-ApimExecutionApproval -Directory $dAuto).Created | Should -BeFalse
    }

    It 'handles nested Api metadata in Test-SourceMetadataDrift and allows built-in User/1 SkipExisting while logging safe drift reasons' {
        InModuleScope Plan-Approval {
            $apiEntry = (Get-ApimResourceCatalog).Resources | Where-Object ResourceType -eq 'Api'
            $snap = [pscustomobject]@{
                FieldAvailability = @{
                    'properties.displayName' = 'PRESENT'
                    'properties.subscriptionKeyParameterNames.header' = 'PRESENT'
                    'properties.subscriptionKeyParameterNames.query' = 'PRESENT'
                }
                Metadata = @{
                    'properties.displayName' = 'Demo API'
                    'properties.subscriptionKeyParameterNames.header' = 'Ocp-Apim-Subscription-Key'
                    'properties.subscriptionKeyParameterNames.query' = 'subscription-key'
                }
            }
            $live = @{
                properties = @{
                    displayName = 'Demo API'
                    subscriptionKeyParameterNames = @{
                        header = 'Ocp-Apim-Subscription-Key'
                        query = 'subscription-key'
                    }
                }
            }
            (Test-SourceMetadataDrift -LiveRecord $live -SnapshotItem $snap -Entry $apiEntry) | Should -BeFalse
            $live.properties.subscriptionKeyParameterNames.header = 'X-Custom-Key'
            (Test-SourceMetadataDrift -LiveRecord $live -SnapshotItem $snap -Entry $apiEntry) | Should -BeTrue
        }

        $dUser = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
            } elseif ($ResourceType -eq 'User') {
                $users = @(
                    @{ id = "$base/users/1"; name = '1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = "$Role@example.com"; firstName = $Role; lastName = 'Admin'; state = 'active' } },
                    @{ id = "$base/users/u-custom"; name = 'u-custom'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = "$Role-custom@example.com"; firstName = 'Demo'; lastName = 'User'; state = 'active' } }
                )
                if ($Operation -eq 'Detail') {
                    $uid = $Identifiers['userId']
                    $Data.Value = @($users | Where-Object { $_.name -eq $uid })
                } else {
                    $Data.Value = $users
                }
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pair = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dUser -Data ([ref]$pair)
        $pairSha = (Get-Content -Raw -LiteralPath (Join-Path $dUser 'source.json') | ConvertFrom-Json).pairSha256

        # 1. Built-in User/1 with different email on Target passes preflight as SkipExisting
        Write-PrivateTestFile -Path (Join-Path $dUser $settings.Files.Selection) -Text (@{ pairSha256 = $pairSha; include = @("$source/users/1"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimExecutionApproval -Directory $dUser
        $ctx1 = $null
        $null = Test-ApimExecutionApproval -Directory $dUser -Context ([ref]$ctx1)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
            } elseif ($ResourceType -eq 'User') {
                $Data.Value = @(@{ id = "$base/users/1"; name = '1'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = "$Role@example.com"; firstName = $Role; lastName = 'Admin'; state = 'active' } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pf1 = Invoke-ApimExecutionPreflight -Context $ctx1
        $pf1.Status | Should -BeExactly 'READY'
        $pf1.SkipCount | Should -Be 1

        # 2. Non-built-in ID_OCCUPIED User with different email blocks with PREFLIGHT_DRIFT and safe DEBUG reason
        Remove-Item -LiteralPath (Join-Path $dUser $settings.Files.Plan),(Join-Path $dUser $settings.Files.ExecutionApproval) -Force
        Write-PrivateTestFile -Path (Join-Path $dUser $settings.Files.Selection) -Text (@{ pairSha256 = $pairSha; include = @("$source/users/u-custom"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimExecutionApproval -Directory $dUser
        $ctx2 = $null
        $null = Test-ApimExecutionApproval -Directory $dUser -Context ([ref]$ctx2)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
            } elseif ($ResourceType -eq 'User') {
                $Data.Value = @(@{ id = "$base/users/u-custom"; name = 'u-custom'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = "$Role-custom@example.com"; firstName = 'Demo'; lastName = 'User'; state = 'active' } })
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pfLogs = [Collections.Generic.List[string]]::new()
        $pf2 = Invoke-ApimExecutionPreflight -Context $ctx2 -OnProgress { param($l, $m) $pfLogs.Add("${l}:$m") }
        $pf2.Status | Should -BeExactly 'BLOCKED'
        $pf2.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($pfLogs -join "`n") | Should -Match 'DEBUG:\[Preflight\] Drift on User reason=tgt-not-equiv'
    }

    It 'blocks NOT_OBSERVED User with EMAIL_CONFLICT when another Target userId already owns the email' {
        $dEc = Get-PrivateTestDirectory
        Mock -ModuleName Inventory-APIm Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
            } elseif ($ResourceType -eq 'User') {
                if ($Role -eq 'Source') {
                    $users = @(@{ id = "$base/users/u-new"; name = 'u-new'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'shared@example.invalid'; firstName = 'New'; lastName = 'User'; state = 'active' } })
                } else {
                    $users = @(@{ id = "$base/users/u-other"; name = 'u-other'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'shared@example.invalid'; firstName = 'Other'; lastName = 'User'; state = 'active' } })
                }
                if ($Operation -eq 'Detail') {
                    $uid = $Identifiers['userId']
                    $Data.Value = @($users | Where-Object { $_.name -eq $uid })
                } else {
                    $Data.Value = $users
                }
            }
            @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $pair = $null
        $null = Invoke-ApimInventory -SourceResourceId $source -TargetResourceId $script:target -Directory $dEc -Data ([ref]$pair)
        $pairSha = (Get-Content -Raw -LiteralPath (Join-Path $dEc 'source.json') | ConvertFrom-Json).pairSha256
        Write-PrivateTestFile -Path (Join-Path $dEc $settings.Files.Selection) -Text (@{ pairSha256 = $pairSha; include = @("$source/users/u-new"); exclude = @() } | ConvertTo-Json)
        $null = Export-ApimExecutionApproval -Directory $dEc
        $ctxEc = $null
        $null = Test-ApimExecutionApproval -Directory $dEc -Context ([ref]$ctxEc)
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($ResourceType -eq 'User') {
                if ($Role -eq 'Source') {
                    $Data.Value = @(@{ id = "$base/users/u-new"; name = 'u-new'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'shared@example.invalid'; firstName = 'New'; lastName = 'User'; state = 'active' } })
                    return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
                }
                if ($Operation -eq 'Detail' -and $Identifiers['userId'] -ceq 'u-new') {
                    $Data.Value = @()
                    return @{ Status = 'NOT_FOUND'; Pages = 0; Code = 'MISSING_RESOURCE' }
                }
                $Data.Value = @(@{ id = "$base/users/u-other"; name = 'u-other'; type = 'Microsoft.ApiManagement/service/users'; properties = @{ email = 'SHARED@example.invalid'; firstName = 'Other'; lastName = 'User'; state = 'active' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @()
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $ecLogs = [Collections.Generic.List[string]]::new()
        $resEc = Invoke-ApimExecutionPreflight -Context $ctxEc -OnProgress { param($l, $m) $ecLogs.Add("${l}:$m") }
        $resEc.Status | Should -BeExactly 'BLOCKED'
        $resEc.Code | Should -BeExactly 'EMAIL_CONFLICT'
        $resEc.Executable | Should -BeFalse
        ($ecLogs -join "`n") | Should -Match 'ERROR:\[Preflight\] User email conflict on Target \(code=EMAIL_CONFLICT'
        ($ecLogs -join "`n") | Should -Not -Match 'shared@example\.invalid'

        # User.identities equivalence allows Target service-generated Basic alongside preserved Aad, but rejects missing/wrong Aad
        $userContract = (Get-ApimResourceCatalog).WriteContracts | Where-Object { $_.ResourceType -ceq 'User' } | Select-Object -First 1
        $uSrc = @{ properties = @{ email = 'aad@example.invalid'; firstName = 'A'; lastName = 'B'; state = 'active'; identities = @(@{ provider = 'Aad'; id = 'oid-1' }) } }
        $uTgtPlusBasic = @{ properties = @{ email = 'aad@example.invalid'; firstName = 'A'; lastName = 'B'; state = 'active'; identities = @(@{ provider = 'Aad'; id = 'oid-1' }, @{ provider = 'Basic'; id = 'oid-1' }) } }
        $uTgtOnlyBasic = @{ properties = @{ email = 'aad@example.invalid'; firstName = 'A'; lastName = 'B'; state = 'active'; identities = @(@{ provider = 'Basic'; id = 'oid-1' }) } }
        $uTgtWrongAad = @{ properties = @{ email = 'aad@example.invalid'; firstName = 'A'; lastName = 'B'; state = 'active'; identities = @(@{ provider = 'Aad'; id = 'oid-other' }, @{ provider = 'Basic'; id = 'oid-1' }) } }
        (Test-ApimRecordEquivalence -SourceRecord $uSrc -TargetRecord $uTgtPlusBasic -Contract $userContract -SourceServiceId $source -TargetServiceId $script:target) | Should -BeTrue
        (Test-ApimRecordEquivalence -SourceRecord $uSrc -TargetRecord $uTgtOnlyBasic -Contract $userContract -SourceServiceId $source -TargetServiceId $script:target) | Should -BeFalse
        (Test-ApimRecordEquivalence -SourceRecord $uSrc -TargetRecord $uTgtWrongAad -Contract $userContract -SourceServiceId $source -TargetServiceId $script:target) | Should -BeFalse

        # Subscription equivalence allows Target auto-generated displayName when Source displayName is absent/empty, but rejects mismatch when Source displayName is set
        $subContract = (Get-ApimResourceCatalog).WriteContracts | Where-Object { $_.ResourceType -ceq 'Subscription' } | Select-Object -First 1
        $subSrcEmpty = @{ properties = @{ displayName = $null; scope = "$source/products/p1"; ownerId = "$source/users/1"; state = 'active' } }
        $subTgtAuto = @{ properties = @{ displayName = 'Product p1 subscription'; scope = "$($script:target)/products/p1"; ownerId = "$($script:target)/users/1"; state = 'active' } }
        $subSrcSet = @{ properties = @{ displayName = 'Custom Sub'; scope = "$source/products/p1"; ownerId = "$source/users/1"; state = 'active' } }
        (Test-ApimRecordEquivalence -SourceRecord $subSrcEmpty -TargetRecord $subTgtAuto -Contract $subContract -SourceServiceId $source -TargetServiceId $script:target) | Should -BeTrue
        (Test-ApimRecordEquivalence -SourceRecord $subSrcSet -TargetRecord $subTgtAuto -Contract $subContract -SourceServiceId $source -TargetServiceId $script:target) | Should -BeFalse

        # Target User Discovery ACCESS_DENIED and exception fail closed cleanly
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($ResourceType -eq 'User' -and $Role -eq 'Target' -and $Operation -eq 'Discovery') {
                $Data.Value = @()
                return @{ Status = 'DENIED'; Pages = 0; Code = 'ACCESS_DENIED' }
            }
            $Data.Value = @()
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }
        $resDenied = Invoke-ApimExecutionPreflight -Context $ctxEc
        $resDenied.Status | Should -BeExactly 'BLOCKED'
        $resDenied.Code | Should -BeExactly 'ACCESS_DENIED'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
            if ($ResourceType -eq 'Service') {
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = 'StandardV2' } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            throw 'SyntheticUserDiscoveryBoom'
        }
        $exLogs = [Collections.Generic.List[string]]::new()
        $resEx = Invoke-ApimExecutionPreflight -Context $ctxEc -OnProgress { param($l, $m) $exLogs.Add("${l}:$m") }
        $resEx.Status | Should -BeExactly 'BLOCKED'
        $resEx.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($exLogs -join "`n") | Should -Match 'DEBUG:\[Preflight\] Drift on User reason=exception'
    }

    It 'resolves M4-3 Policy and Tag identifiers and matches Tag links without cross-API operationId collisions' {
        $cat = Get-ApimResourceCatalog
        $writeByType = @{}
        foreach ($wc in $cat.WriteContracts) { $writeByType[$wc.ResourceType] = $wc }
        $entryByType = @{}
        foreach ($e in $cat.Resources) { $entryByType[$e.ResourceType] = $e }

        $srcSvc = "/subscriptions/$([guid]::NewGuid())/resourceGroups/rg/providers/Microsoft.ApiManagement/service/src"
        $tgtSvc = "/subscriptions/$([guid]::NewGuid())/resourceGroups/rg/providers/Microsoft.ApiManagement/service/tgt"

        $sourceIndex = @{
            "$srcSvc/tags/t1/apiLinks/l1"       = [pscustomobject]@{ ParentId = "$srcSvc/tags/t1"; References = @{ 'properties.apiId' = "$srcSvc/apis/a1" } }
            "$srcSvc/tags/t1/productLinks/l2"   = [pscustomobject]@{ ParentId = "$srcSvc/tags/t1"; References = @{ 'properties.productId' = "$srcSvc/products/p1" } }
            "$srcSvc/tags/t1/operationLinks/l3" = [pscustomobject]@{ ParentId = "$srcSvc/tags/t1"; References = @{ 'properties.operationId' = "$srcSvc/apis/a2/operations/op-shared" } }
        }

        $tagApiIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['TagApiLink'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/tags/t1/apiLinks/l1" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $tagApiIds['tagId'] | Should -BeExactly 't1'
        $tagApiIds['apiId'] | Should -BeExactly 'a1'

        $tagProdIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['TagProductLink'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/tags/t1/productLinks/l2" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $tagProdIds['tagId'] | Should -BeExactly 't1'
        $tagProdIds['productId'] | Should -BeExactly 'p1'

        $tagOpIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['TagOperationLink'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/tags/t1/operationLinks/l3" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $tagOpIds['tagId'] | Should -BeExactly 't1'
        $tagOpIds['apiId'] | Should -BeExactly 'a2'
        $tagOpIds['operationId'] | Should -BeExactly 'op-shared'

        $opPolIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['OperationPolicy'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/apis/a2/operations/op-shared/policies/policy" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $opPolIds['apiId'] | Should -BeExactly 'a2'
        $opPolIds['operationId'] | Should -BeExactly 'op-shared'

        $prodPolIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['ProductPolicy'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/products/p1/policies/policy" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $prodPolIds['productId'] | Should -BeExactly 'p1'

        $tagDescIds = Resolve-ApimExecutionIdentifier -WriteContract $writeByType['ApiTagDescription'] -Item ([pscustomobject]@{ SourceId = "$srcSvc/apis/a1/tagDescriptions/t1" }) -SourceIndex $sourceIndex -SourceServiceId $srcSvc
        $tagDescIds['apiId'] | Should -BeExactly 'a1'
        $tagDescIds['tagDescriptionId'] | Should -BeExactly 't1'

        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($ResourceType -ceq 'TagApiLink') {
                $Data.Value = @(@{ id = "$TargetResourceId/tags/t1/apiLinks/x1"; properties = @{ apiId = "$TargetResourceId/apis/a1" } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($ResourceType -ceq 'TagProductLink') {
                $Data.Value = @(@{ id = "$TargetResourceId/tags/t1/productLinks/x2"; properties = @{ productId = "$TargetResourceId/products/p1" } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            if ($ResourceType -ceq 'TagOperationLink') {
                # Only a1/op-shared exists, NOT a2/op-shared
                $Data.Value = @(@{ id = "$TargetResourceId/tags/t1/operationLinks/x3"; properties = @{ operationId = "$TargetResourceId/apis/a1/operations/op-shared" } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            $Data.Value = @()
            return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
        }

        (Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entryByType['TagApiLink'] -ExpectedArmId "$tgtSvc/tags/t1/apiLinks/l1" -WriteIds $tagApiIds -Overrides @{}).Exists | Should -BeTrue
        (Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entryByType['TagProductLink'] -ExpectedArmId "$tgtSvc/tags/t1/productLinks/l2" -WriteIds $tagProdIds -Overrides @{}).Exists | Should -BeTrue
        (Invoke-ApimLiveResourceCheck -SourceId $srcSvc -TargetId $tgtSvc -Role 'Target' -Entry $entryByType['TagOperationLink'] -ExpectedArmId "$tgtSvc/tags/t1/operationLinks/l3" -WriteIds $tagOpIds -Overrides @{}).Exists | Should -BeFalse
    }

    It 'blocks with PREFLIGHT_DRIFT when an exception occurs inside the preflight item loop' {
        $srcSvc = "/subscriptions/$([guid]::NewGuid())/resourceGroups/rg/providers/Microsoft.ApiManagement/service/src"
        $tgtSvc = "/subscriptions/$([guid]::NewGuid())/resourceGroups/rg/providers/Microsoft.ApiManagement/service/tgt"
        $itemObj = [pscustomobject]@{ SourceId = "$srcSvc/tags/t1"; TargetId = "$tgtSvc/tags/t1"; Type = 'Tag'; TargetEvidence = 'NOT_OBSERVED' }
        $ctx = @{
            Decision = (Get-ApimConfiguration).Execution.ApprovalDecision
            PlanSha256 = ('a' * 64)
            SourceServiceId = $srcSvc
            TargetServiceId = $tgtSvc
            Pair = @{
                Source = @{ serviceIdentity = $srcSvc; capabilities = @{ Sku = 'Developer' }; collections = @{}; relationships = @() }
                Target = @{ serviceIdentity = $tgtSvc; capabilities = @{ Sku = 'StandardV2' }; collections = @{}; relationships = @() }
            }
            SourceIndex = @{}
            ExecutionItems = @($itemObj)
            Review = @{
                SourceServiceId = $srcSvc
                TargetServiceId = $tgtSvc
                Items = @($itemObj)
            }
        }
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            if ($ResourceType -ceq 'Service') {
                $base = if ($Role -eq 'Source') { $SourceResourceId } else { $TargetResourceId }
                $Data.Value = @(@{ id = $base; name = $base.Split('/')[-1]; type = 'Microsoft.ApiManagement/service'; sku = @{ name = if ($Role -eq 'Source') { 'Developer' } else { 'StandardV2' } } })
                return @{ Status = 'COMPLETE'; Pages = 1; Code = $null }
            }
            throw 'SyntheticItemLoopBoom'
        }
        $logs = [Collections.Generic.List[string]]::new()
        $res = Invoke-ApimExecutionPreflight -Context $ctx -OnProgress { param($l, $m) $logs.Add("${l}:$m") }
        $res.Status | Should -BeExactly 'BLOCKED'
        $res.Code | Should -BeExactly 'PREFLIGHT_DRIFT'
        ($logs -join "`n") | Should -Match 'DEBUG:\[Preflight\] Drift on Tag reason=exception'
    }
}

Describe 'M4-5 preflight rejects unsafe new users before any plan is executable' {
    BeforeEach {
        $script:src = "/subscriptions/$([guid]::NewGuid())/resourceGroups/demo/providers/Microsoft.ApiManagement/service/source-demo"
        $script:dst = $src.Replace('source-demo','target-demo')
        $script:userProps = @{email='synthetic@example.invalid'; firstName='Sample'; lastName='User'; state='active'; identities=@(@{provider='Aad';id='SyntheticOpaqueIdentity'})}
        $script:item = [pscustomobject]@{ SourceId="$src/users/u1"; TargetId="$dst/users/u1"; Type='User'; TargetEvidence='NOT_OBSERVED' }
        $script:ctx = @{
            Decision=$settings.Execution.ApprovalDecision; PlanSha256=('a' * 64)
            SourceServiceId=$src; TargetServiceId=$dst
            Review=@{SourceServiceId=$src;TargetServiceId=$dst;Items=@($item)}
            ExecutionItems=@($item); SourceIndex=@{}; PreflightPassed=$false
        }
        $script:exists = $false
        Mock -ModuleName Plan-Approval Invoke-ApimInventoryRead {
            $base = if ($Role -ceq 'Source') { $SourceResourceId } else { $TargetResourceId }
            $Data.Value = @()
            if ($ResourceType -ceq 'Service') {
                $Data.Value = @(@{id=$base;sku=@{name='StandardV2'}})
            } elseif ($ResourceType -ceq 'User') {
                if ($Role -ceq 'Source' -or $script:exists) {
                    $Data.Value = @(@{id="$base/users/u1";properties=$script:userProps})
                } elseif ($Operation -ceq 'Detail') {
                    return @{Status='NOT_FOUND';Code='MISSING_RESOURCE';Pages=0}
                }
            }
            return @{Status='COMPLETE';Code=$null;Pages=1}
        }
    }

    It 'propagates the static provider code, clears previously ready context and never exposes identity metadata' {
        Mock -ModuleName Plan-Approval Get-ApimUserCreateBlockCode { return $null }
        $pass = Invoke-ApimExecutionPreflight -Context $ctx
        $pass.Status | Should -BeExactly READY
        $pass.CreateCount | Should -Be 1
        $ctx.PreflightPassed | Should -BeTrue
        Mock -ModuleName Plan-Approval Get-ApimUserCreateBlockCode { 'IDENTITY_PROVIDER_UNVERIFIED' }
        $logs = [Collections.Generic.List[string]]::new()
        $fail = Invoke-ApimExecutionPreflight -Context $ctx -OnProgress {param($level,$message) $logs.Add("$level $message")}
        $fail.Status | Should -BeExactly BLOCKED
        $fail.Code | Should -BeExactly IDENTITY_PROVIDER_UNVERIFIED
        $fail.Executable | Should -BeFalse
        $fail.PlanItems.Count | Should -Be 0
        $ctx.PreflightPassed | Should -BeFalse
        $ctx.PlanItems.Count | Should -Be 0
        ($logs -join ' ') | Should -Match 'IDENTITY_PROVIDER_UNVERIFIED'
        ($logs -join ' ') | Should -Not -Match 'SyntheticOpaqueIdentity|synthetic@example.invalid|source-demo|target-demo'
        Should -Invoke Get-ApimUserCreateBlockCode -ModuleName Plan-Approval -Times 2 -Exactly
    }

    It 'does not require provider readiness for an equivalent resource already present' {
        $script:exists = $true
        $item.TargetEvidence = 'ID_OCCUPIED'
        Mock -ModuleName Plan-Approval Get-ApimUserCreateBlockCode { throw 'Unexpected provider check' }
        $pass = Invoke-ApimExecutionPreflight -Context $ctx
        $pass.Status | Should -BeExactly READY
        $pass.SkipCount | Should -Be 1
        $pass.CreateCount | Should -Be 0
        Should -Invoke Get-ApimUserCreateBlockCode -ModuleName Plan-Approval -Times 0 -Exactly
    }

    It 'actually blocks a deleted user before checking providers' {
        $userProps.state = 'deleted'
        $res = Invoke-ApimExecutionPreflight -Context $ctx
        $res.Code | Should -BeExactly UNSAFE_USER_STATE
        $res.Executable | Should -BeFalse
        $ctx.PlanItems.Count | Should -Be 0
    }
}

Describe 'Test-ApimExecutionApproval M4-6.5/M4-6.6 defensive gates' {
    It 'allows ApiRelease history in OutsideClosure and blocks non-current ApiRevision, child gaps, association gaps, and non-HTTP APIs' {
        InModuleScope Plan-Approval {
            $src = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-s/providers/Microsoft.ApiManagement/service/s1'
            $dst = '/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/rg-t/providers/Microsoft.ApiManagement/service/t1'
            $digest = 'a' * 64
            $apiId = "$src/apis/a1"
            $revId = "$src/apis/a1;rev=2"
            $script:mockChildren = @(@{Type='ApiRelease';OutsideClosure=@("$apiId/releases/r1")})
            $script:mockAssocs = @()
            $script:mockApiType = 'http'
            $script:mockReview = [pscustomobject]@{
                SourceServiceId=$src; TargetServiceId=$dst
                Issues=@(); HasCycle=$false
                Items=@([pscustomobject]@{SourceId=$apiId;TargetId="$dst/apis/a1";Type='Api';TargetEvidence='NOT_OBSERVED'})
                Scope=[pscustomobject]@{Source=[pscustomobject]@{Children=$script:mockChildren;Associations=$script:mockAssocs}}
                Compatibility=[pscustomobject]@{GlobalBlockers=@();Items=@()}
            }
            $script:mockSourceIndex = @{
                $apiId = @{Type='Api';ArmId=$apiId;Metadata=@{'properties.type'=$script:mockApiType}}
                $revId = @{Type='ApiRevision';ArmId=$revId;Metadata=@{isCurrent=$false}}
            }
            Mock -ModuleName Plan-Approval Assert-ApimPrivateDirectory {}
            Mock -ModuleName Plan-Approval Assert-UnoccupiedPlanPath {}
            Mock -ModuleName Plan-Approval Read-ApprovalEnvelope { return $digest }
            Mock -ModuleName Plan-Approval Read-ApimPrivateSnapshot { return [byte[]]@(1) }
            Mock -ModuleName Plan-Approval Get-ApimByteDigest { return $digest }
            Mock -ModuleName Plan-Approval Get-ApimSelectionReview { param($Directory,$Data) $null = $Directory; $Data.Value = $script:mockReview; return @{} }
            Mock -ModuleName Plan-Approval Get-PlanSnapshot { return @{Digest=$digest;CapturedAtUtc='2026-12-24T00:00:00.0000000Z'} }
            Mock -ModuleName Plan-Approval Test-ApimInventoryPair { param($Directory,$Data) $null = $Directory; $Data.Value = @{Source=@{resources=@{};relationships=@()};Target=@{resources=@{};relationships=@();collections=@{GroupMember=@{Completeness=$true}}}}; return $true }
            Mock -ModuleName Plan-Approval Get-ApimPlanningResourceIndex { return $script:mockSourceIndex }

            (Test-ApimExecutionApproval -Directory $TestDrive).ExecutionApproved | Should -BeTrue

            $script:mockReview.Scope.Source.Children = @(@{Type='ApiRevision';OutsideClosure=@($revId)})
            { Test-ApimExecutionApproval -Directory $TestDrive } | Should -Throw 'APPROVAL_FAILED'

            $script:mockReview.Scope.Source.Children = @(@{Type='Operation';OutsideClosure=@("$apiId/operations/op1")})
            { Test-ApimExecutionApproval -Directory $TestDrive } | Should -Throw 'APPROVAL_FAILED'

            $script:mockReview.Scope.Source.Children = @()
            $script:mockReview.Scope.Source.Associations = @(@{Evidence='INCONSISTENT'})
            { Test-ApimExecutionApproval -Directory $TestDrive } | Should -Throw 'APPROVAL_FAILED'

            $script:mockReview.Scope.Source.Associations = @()
            $script:mockSourceIndex[$apiId].Metadata['properties.type'] = 'soap'
            { Test-ApimExecutionApproval -Directory $TestDrive } | Should -Throw 'APPROVAL_FAILED'
        }
    }
}
