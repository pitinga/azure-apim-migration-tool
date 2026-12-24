#Requires -Version 7.6
<#
.SYNOPSIS
    Verifies the standalone package or runs APIM inventory, offline planning, additive execution, and validation modes.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Inventory','VerifyPackage','Select','AnalyzeSelection','CreatePlan','VerifyApproval','Execute','Validate','CompareInventory')][string] $Mode,
    [string] $SourceResourceId,
    [string] $TargetResourceId,
    [string] $SubscriptionId,
    [string] $SourceSubscriptionId,
    [string] $TargetSubscriptionId,
    [string] $SourceResourceGroup,
    [string] $SourceName,
    [string] $TargetResourceGroup,
    [string] $TargetName,
    [string] $OutputDirectory,
    [string] $InventoryDirectory,
    [string] $BaselineInventoryDirectory,
    [switch] $IncludeRuntimeCheck,
    [switch] $ApproveExecution,
    [int] $MaxDetailConcurrency,
    [switch] $RefreshInventory
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:DebugMode = $PSBoundParameters.ContainsKey('Debug') -or $DebugPreference -ne 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$script:ConsoleLogEnabled = $script:DebugMode -or ($Mode -in 'Inventory','Execute','Validate' -and [string]::IsNullOrWhiteSpace($OutputDirectory))

function Write-ConsoleLog {
    param(
        [ValidateSet('INFO','OK','WARN','ERROR','DEBUG')][string] $Level,
        [string] $Message
    )
    if (-not $script:ConsoleLogEnabled) { return }
    if ($Level -eq 'DEBUG' -and -not $script:DebugMode) { return }
    $esc = [char]27
    $color = switch ($Level) {
        'INFO'  { "${esc}[36m" }
        'OK'    { "${esc}[32m" }
        'WARN'  { "${esc}[33m" }
        'ERROR' { "${esc}[31m" }
        'DEBUG' { "${esc}[90m" }
    }
    $reset = "${esc}[0m"
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    [Console]::Out.WriteLine("$ts $color[$($Level.PadRight(5))]$reset $Message")
}

$script:ProgressCallback = {
    param([string] $Level, [string] $Message)
    Write-ConsoleLog -Level $Level -Message $Message
}

function Write-InventorySummary {
    param($Status, $Data, $Settings, [string] $WorkDir, [string] $SelectionPath)
    if (-not $script:ConsoleLogEnabled -or $null -eq $Data) { return }
    $level = if ($Status -ceq $Settings.CollectionStates.Complete) { 'OK' } else { 'WARN' }
    Write-ConsoleLog -Level $level -Message "Inventory finished with status: $Status"
    foreach ($side in 'Source','Target') {
        $totalItems = 0
        $parts = [Collections.Generic.List[string]]::new()
        $bad = [Collections.Generic.List[string]]::new()
        $outOfScope = 0
        foreach ($kv in $Data[$side].Collections.GetEnumerator()) {
            $c = $kv.Value
            if ($c.State -ceq $Settings.CollectionStates.Complete) {
                $totalItems += [int]$c.ItemCount
                if ([int]$c.ItemCount -gt 0) { $parts.Add("$($kv.Key)=$($c.ItemCount)") }
            } elseif ($c.State -ceq $Settings.CollectionStates.NotImplemented) {
                $outOfScope++
            } else {
                $bad.Add("$($kv.Key) ($($c.State): $($c.Code))")
            }
        }
        $summaryLine = if ($parts.Count) { ($parts -join ', ') } else { 'none' }
        Write-ConsoleLog -Level 'INFO' -Message "[$side] Total=$totalItems | $summaryLine"
        if ($bad.Count) {
            Write-ConsoleLog -Level 'WARN' -Message "[$side] Incomplete: $($bad -join '; ')"
        }
        if ($outOfScope -gt 0) {
            Write-ConsoleLog -Level 'WARN' -Message "[$side] Out of scope (not implemented by tool): $outOfScope collection(s)"
        }
        $dynamicEdges = @($Data[$side].Relationships | Where-Object { $_.Resolution -ceq 'DYNAMIC' })
        if ($dynamicEdges.Count -gt 0) {
            Write-ConsoleLog -Level 'WARN' -Message "[$side] Dynamic policy expressions: $($dynamicEdges.Count) (cannot be statically resolved)"
        }
    }
    Write-ConsoleLog -Level 'INFO' -Message "Work directory : $WorkDir"
    if ($SelectionPath) { Write-ConsoleLog -Level 'INFO' -Message "Selection file : $SelectionPath" }
    Write-ConsoleLog -Level 'INFO' -Message "Private log    : $([IO.Path]::Combine($WorkDir, 'migration-private.log'))"
    Write-ConsoleLog -Level 'INFO' -Message "AI log         : $([IO.Path]::Combine($WorkDir, 'migration-ai.jsonl'))"
    if ($SelectionPath) {
        Write-ConsoleLog -Level 'INFO' -Message "Next step      : Run -Mode Select to adjust selection.json, then run -Mode Execute -ApproveExecution"
    }
}

function Get-DefaultWorkRoot {
    return [IO.Path]::Combine($PSScriptRoot, 'APIm-Migration-Tool-Work')
}

function Get-PrivateWorkFolder {
    param([string] $Path)
    $dir = [IO.Directory]::CreateDirectory($Path)
    if ($IsWindows) {
        $acl = [IO.FileSystemAclExtensions]::GetAccessControl($dir)
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))) {
            [void]$acl.RemoveAccessRule($rule)
        }
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
        $prop = [Security.AccessControl.PropagationFlags]::None
        foreach ($sid in $me, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'), [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, [Security.AccessControl.FileSystemRights]::FullControl, $inherit, $prop, [Security.AccessControl.AccessControlType]::Allow))
        }
        [IO.FileSystemAclExtensions]::SetAccessControl($dir, $acl)
    } else {
        [IO.File]::SetUnixFileMode($dir.FullName, [IO.UnixFileMode]448)
    }
    return $dir.FullName
}

$script:cachedActiveSub = $null
function Get-ActiveAzSubscriptionId {
    if ($null -ne $script:cachedActiveSub) { return $script:cachedActiveSub }
    Write-ConsoleLog -Level 'INFO' -Message 'Resolving active Azure CLI subscription...'
    $raw = (& az account show --query id -o tsv 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($raw)) { throw 'Missing active subscription.' }
    $guid = [guid]::Empty
    if (-not [guid]::TryParseExact($raw.Trim(), 'D', [ref]$guid) -or $guid -eq [guid]::Empty) { throw 'Invalid active subscription.' }
    $script:cachedActiveSub = $guid.ToString('D')
    return $script:cachedActiveSub
}

function Resolve-ServiceResourceId {
    param([string] $ExplicitId, [string] $SpecificSub, [string] $SharedSub, [string] $ResourceGroup, [string] $ServiceName)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitId)) { return $ExplicitId }
    if ([string]::IsNullOrWhiteSpace($ResourceGroup) -or [string]::IsNullOrWhiteSpace($ServiceName)) { throw 'Missing input.' }
    $sub = if (-not [string]::IsNullOrWhiteSpace($SpecificSub)) { $SpecificSub }
           elseif (-not [string]::IsNullOrWhiteSpace($SharedSub)) { $SharedSub }
           else { Get-ActiveAzSubscriptionId }
    return "/subscriptions/$($sub.Trim())/resourceGroups/$($ResourceGroup.Trim())/providers/Microsoft.ApiManagement/service/$($ServiceName.Trim())"
}

function Resolve-DefaultInventoryDirectory {
    param([string] $ExplicitDirectory)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitDirectory)) { return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ExplicitDirectory) }
    $pointer = [IO.Path]::Combine((Get-DefaultWorkRoot), 'latest.txt')
    if (-not [IO.File]::Exists($pointer)) { throw 'Missing inventory directory.' }
    $resolved = [IO.File]::ReadAllText($pointer).Trim()
    if ([string]::IsNullOrWhiteSpace($resolved)) { throw 'Missing inventory directory.' }
    return $resolved
}

function Write-LatestInventoryPointer {
    param([string] $InventoryPath)
    $root = Get-PrivateWorkFolder -Path (Get-DefaultWorkRoot)
    $pointer = [IO.Path]::Combine($root, 'latest.txt')
    [IO.File]::WriteAllText($pointer, $InventoryPath, [Text.UTF8Encoding]::new($false, $true))
}
$manifest = [ordered]@{
# MODULE_MANIFEST
}
$digest = '__DIGEST__'
$payload = '__ARCHIVE__'

# STORAGE_BOOTSTRAP

function Assert-PackageDirectory {
    param([IO.DirectoryInfo] $Folder)
    $Folder.Refresh()
    Assert-ApimPrivateAccess $Folder
}

function Expand-VerifiedPackage {
    param($Folder,$Created)
    if ($payload.Length -gt 24MB) { throw 'Invalid package.' }
    $bytes = [Convert]::FromBase64String($payload)
    if ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes)) -cne $digest) { throw 'Archive mismatch.' }
    $inputStream = [IO.MemoryStream]::new($bytes,$false)
    try {
        $zip = [IO.Compression.ZipArchive]::new($inputStream,'Read')
        try {
            if ($zip.Entries.Count -ne $manifest.Count) { throw 'Unexpected entry count.' }
            $index = 0
            foreach ($name in $manifest.Keys) {
                $entry = $zip.Entries[$index++]
                if ($name -cnotmatch '\A[A-Za-z-]+\.psm1\z' -or
                    -not [string]::Equals($entry.FullName,$name,[StringComparison]::Ordinal) -or
                    $entry.ExternalAttributes -ne 0 -or $entry.Length -lt 1 -or $entry.Length -gt 1MB) {
                    throw 'Invalid module entry.'
                }
                $content = [byte[]]::new($entry.Length)
                $reader = $entry.Open()
                try {
                    $reader.ReadExactly($content,0,$content.Length)
                    if ($reader.ReadByte() -ne -1) { throw 'Unexpected bytes.' }
                } finally { $reader.Dispose() }
                $hash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($content))
                if ($hash -cne $manifest[$name]) { throw 'Module mismatch.' }
                $path = [IO.Path]::Combine($Folder.FullName,$name)
                $file = [IO.File]::Open($path,'CreateNew','Write','None')
                try {
                    $Created.Add($path)
                    $file.Write($content)
                } finally { $file.Dispose() }
            }
        } finally { $zip.Dispose() }
    } finally { $inputStream.Dispose() }
    Assert-PackageDirectory $Folder
    foreach ($path in $Created) {
        $item = [IO.FileInfo]::new($path)
        if ($item.LinkTarget -or (Get-FileHash -LiteralPath $path).Hash -ne $manifest[$item.Name]) { throw 'Changed module.' }
    }
}

$created = [Collections.Generic.List[string]]::new()
$folder = $null
$runtimeRoot = $null
$workRootExisted = $false
$failure = 'PACKAGE_FAILED'
$incomplete = $false
$completed = $false
try {
    if ($PSBoundParameters.ContainsKey('MaxDetailConcurrency') -and $Mode -ne 'Inventory') { throw 'Inventory option only.' }
    if ($PSBoundParameters.ContainsKey('BaselineInventoryDirectory') -and $Mode -ne 'CompareInventory') { throw 'CompareInventory option only.' }
    if ($Mode -eq 'CompareInventory' -and ([string]::IsNullOrWhiteSpace($BaselineInventoryDirectory) -or [string]::IsNullOrWhiteSpace($InventoryDirectory))) { throw 'Both inventory directories are required.' }
    if (-not $manifest.Count) { throw 'Build required.' }
    $workRootPath = Get-DefaultWorkRoot
    $workRootExisted = [IO.Directory]::Exists($workRootPath)
    $runtimeRoot = Get-PrivateWorkFolder -Path ([IO.Path]::Combine($workRootPath, '.runtime'))
    $runtimeInfo = [IO.DirectoryInfo]::new($runtimeRoot)
    Assert-PackageDirectory $runtimeInfo
    $folder = [IO.Directory]::CreateDirectory([IO.Path]::Combine($runtimeRoot, ('apim-modules-' + [guid]::NewGuid().ToString('N').Substring(0, 12))))
    if ($IsWindows) { [void](Get-PrivateWorkFolder -Path $folder.FullName) } else { [IO.File]::SetUnixFileMode($folder.FullName, [IO.UnixFileMode]448) }
    Assert-PackageDirectory $folder
    Write-ConsoleLog -Level 'DEBUG' -Message "Extracting verified modules to $($folder.FullName)"
    Expand-VerifiedPackage -Folder $folder -Created $created
    $module = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Inventory-APIm.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
    $command = $module.ExportedCommands['Invoke-ApimInventory']
    if (-not $command) { throw 'Missing entry point.' }
    $planner = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Plan-Migration-APIm.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
    $review = $planner.ExportedCommands['Get-ApimSelectionReview']
    if (-not $review) { throw 'Missing review entry point.' }
    if ($Mode -eq 'Select') {
        $failure = 'SELECT_FAILED'
        $invDir = Resolve-DefaultInventoryDirectory -ExplicitDirectory $InventoryDirectory
        $tui = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Select-Tui.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
        $status = & $tui.ExportedCommands['Invoke-ApimSelectionTui'] -Directory $invDir
        $incomplete = -not $status.Saved
    } elseif ($Mode -eq 'AnalyzeSelection') {
        $failure = 'REVIEW_FAILED'
        $data = $null
        $status = & $review -Directory $InventoryDirectory -Data ([ref]$data)
        $incomplete = $true
    } elseif ($Mode -in 'CreatePlan','VerifyApproval') {
        $failure = 'REVIEW_FAILED'
        $approval = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Plan-Approval.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
        if ($Mode -eq 'CreatePlan') {
            $status = & $approval.ExportedCommands['Export-ApimReviewPlan'] -Directory $InventoryDirectory
        } else {
            $status = & $approval.ExportedCommands['Test-ApimReviewApproval'] -Directory $InventoryDirectory
        }
        $incomplete = $true
    } elseif ($Mode -eq 'Execute') {
        $failure = 'EXECUTION_FAILED'
        $null = Get-Command az -CommandType Application -ErrorAction Stop
        $invDir = Resolve-DefaultInventoryDirectory -ExplicitDirectory $InventoryDirectory
        Write-ConsoleLog -Level 'INFO' -Message "Inventory directory: $invDir"
        if ($RefreshInventory) {
            Write-ConsoleLog -Level 'INFO' -Message 'Refreshing inventory before execution...'
            $srcMeta = Get-Content -Raw -LiteralPath ([IO.Path]::Combine($invDir, 'source.json')) | ConvertFrom-Json
            $tgtMeta = Get-Content -Raw -LiteralPath ([IO.Path]::Combine($invDir, 'target.json')) | ConvertFrom-Json
            $selOld = Get-Content -Raw -LiteralPath ([IO.Path]::Combine($invDir, 'selection.json')) | ConvertFrom-Json -AsHashtable
            $newInvDir = Get-PrivateWorkFolder -Path ([IO.Path]::Combine((Get-DefaultWorkRoot), ('run-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))))
            $refreshData = $null
            $null = & $command -SourceResourceId $srcMeta.serviceIdentity -TargetResourceId $tgtMeta.serviceIdentity -Directory $newInvDir -Data ([ref]$refreshData) -OnProgress $script:ProgressCallback
            $newPairSha = (Get-Content -Raw -LiteralPath ([IO.Path]::Combine($newInvDir, 'source.json')) | ConvertFrom-Json).pairSha256
            $selNew = [ordered]@{ pairSha256 = $newPairSha; include = @($selOld['include']); exclude = @($selOld['exclude']) }
            $storage = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Private-Storage.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
            $writer = & $storage.ExportedCommands['Open-ApimPrivateWriter'] -Path ([IO.Path]::Combine($newInvDir, 'selection.json'))
            try { $writer.Write((ConvertTo-Json -InputObject $selNew -Depth 6)) } finally { $writer.Dispose() }
            Write-LatestInventoryPointer -InventoryPath $newInvDir
            $invDir = $newInvDir
        }
        if ($ApproveExecution) {
            Write-ConsoleLog -Level 'INFO' -Message 'Generating plan.json and execution-approval.json...'
            $approval = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Plan-Approval.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
            $null = & $approval.ExportedCommands['Export-ApimExecutionApproval'] -Directory $invDir -OnProgress $script:ProgressCallback
        }
        $usedDefaultOut = [string]::IsNullOrWhiteSpace($OutputDirectory)
        $logDir = if ($usedDefaultOut) { Get-PrivateWorkFolder -Path ([IO.Path]::Combine($invDir, ('exec-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff')))) } else { $OutputDirectory }
        Write-ConsoleLog -Level 'INFO' -Message "Execution log directory: $logDir"
        $configuration = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Configuration.psm1')) -Scope Local -PassThru -Verbose:$false -Debug:$false
        $settings = & $configuration.ExportedCommands['Get-ApimConfiguration']
        $executor = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Execute-Migration-APIm.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
        $status = & $executor.ExportedCommands['Invoke-ApimMigrationExecution'] -InventoryDirectory $invDir -LogDirectory $logDir -OnProgress $script:ProgressCallback
        $incomplete = $status.Status -cne $settings.CollectionStates.Complete
        if ($usedDefaultOut) {
            $status | Add-Member -NotePropertyName InventoryDirectory -NotePropertyValue $invDir
            $status | Add-Member -NotePropertyName LogDirectory -NotePropertyValue $logDir
        }
    } elseif ($Mode -eq 'CompareInventory') {
        $failure = 'COMPARISON_FAILED'
        $validator = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Validate-Migration-APIm.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
        $status = & $validator.ExportedCommands['Compare-ApimInventorySnapshot'] -BaselineInventoryDirectory $BaselineInventoryDirectory -InventoryDirectory $InventoryDirectory
        $incomplete = $status.Status -cne 'OBSERVED_MATCH'
    } elseif ($Mode -eq 'Validate') {
        $failure = 'VALIDATION_FAILED'
        $null = Get-Command az -CommandType Application -ErrorAction Stop
        $invDir = Resolve-DefaultInventoryDirectory -ExplicitDirectory $InventoryDirectory
        $usedDefaultOut = [string]::IsNullOrWhiteSpace($OutputDirectory)
        $logDir = if ($usedDefaultOut) { Get-PrivateWorkFolder -Path ([IO.Path]::Combine($invDir, ('val-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff')))) } else { $OutputDirectory }
        Write-ConsoleLog -Level 'INFO' -Message "Validation log directory: $logDir"
        $validator = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Validate-Migration-APIm.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
        $status = & $validator.ExportedCommands['Invoke-ApimMigrationValidation'] -InventoryDirectory $invDir -LogDirectory $logDir -IncludeRuntimeCheck:$IncludeRuntimeCheck -OnProgress $script:ProgressCallback
        $incomplete = $status.Status -cne 'MATCH'
        if ($usedDefaultOut) {
            $status | Add-Member -NotePropertyName InventoryDirectory -NotePropertyValue $invDir
            $status | Add-Member -NotePropertyName LogDirectory -NotePropertyValue $logDir
        }
    } elseif ($Mode -eq 'VerifyPackage') {
        $status = 'PACKAGE_VERIFIED'
    } else {
        $failure = 'INVENTORY_FAILED'
        $null = Get-Command az -CommandType Application -ErrorAction Stop
        $resolvedSource = Resolve-ServiceResourceId -ExplicitId $SourceResourceId -SpecificSub $SourceSubscriptionId -SharedSub $SubscriptionId -ResourceGroup $SourceResourceGroup -ServiceName $SourceName
        $resolvedTarget = Resolve-ServiceResourceId -ExplicitId $TargetResourceId -SpecificSub $TargetSubscriptionId -SharedSub $SubscriptionId -ResourceGroup $TargetResourceGroup -ServiceName $TargetName
        $usedDefaultOut = [string]::IsNullOrWhiteSpace($OutputDirectory)
        $invOutDir = if ($usedDefaultOut) { Get-PrivateWorkFolder -Path ([IO.Path]::Combine((Get-DefaultWorkRoot), ('run-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff')))) } else { $OutputDirectory }
        Write-ConsoleLog -Level 'INFO' -Message "Inventory output directory: $invOutDir"
        $configuration = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Configuration.psm1')) -Scope Local -PassThru -Verbose:$false -Debug:$false
        $settings = & $configuration.ExportedCommands['Get-ApimConfiguration']
        $data = $null
        $limits = @{}
        if ($PSBoundParameters.ContainsKey('MaxDetailConcurrency')) { $limits.MaxDetailConcurrency = $MaxDetailConcurrency }
        $status = & $command -Overrides $limits -SourceResourceId $resolvedSource -TargetResourceId $resolvedTarget -Directory $invOutDir -Data ([ref]$data) -OnProgress $script:ProgressCallback
        $selOut = $null
        if ($null -ne $data -and $data.Source.Collections['Service'].State -ceq $settings.CollectionStates.Complete) {
            Write-ConsoleLog -Level 'INFO' -Message 'Generating default selection.json...'
            $approval = Import-Module -Name ([IO.Path]::Combine($folder.FullName,'Plan-Approval.psm1')) -Scope Local -PassThru -Force -Verbose:$false -Debug:$false
            $selRes = & $approval.ExportedCommands['Export-ApimDefaultSelection'] -Directory $invOutDir
            $selOut = $selRes.SelectionPath
            if ($usedDefaultOut) { Write-LatestInventoryPointer -InventoryPath $invOutDir }
        }
        $incomplete = $status -cne $settings.CollectionStates.Complete
        if ($usedDefaultOut) {
            Write-InventorySummary -Status $status -Data $data -Settings $settings -WorkDir $invOutDir -SelectionPath $selOut
        }
    }
    if ($Mode -in 'Select','AnalyzeSelection','CreatePlan','VerifyApproval','Execute','Validate','CompareInventory') {
        $status = ConvertTo-Json -InputObject $status -Depth 8 -Compress -WarningAction Stop -ErrorAction Stop
    }
    $status
    $completed = $true
} catch {
    # Exception messages may contain private paths or response data. Never render them.
    if ($Mode -eq 'Select' -and $_.Exception.Message -ceq 'API child selection requires reselection.') {
        $failure = 'SELECT_RESELECTION_REQUIRED'
    }
    Write-ConsoleLog -Level 'ERROR' -Message $failure
    [Console]::Error.WriteLine($failure)
    exit 1
}
finally {
    if ($null -ne $folder) {
        try {
            Assert-PackageDirectory $folder
            foreach ($path in $created) { [IO.File]::Delete($path) }
            $folder.Delete($false)
            if ($null -ne $runtimeRoot -and [IO.Directory]::Exists($runtimeRoot) -and
                @([IO.Directory]::GetFileSystemEntries($runtimeRoot)).Count -eq 0) {
                [IO.Directory]::Delete($runtimeRoot, $false)
            }
            $workRootPath = Get-DefaultWorkRoot
            if (-not $workRootExisted -and [IO.Directory]::Exists($workRootPath) -and
                @([IO.Directory]::GetFileSystemEntries($workRootPath)).Count -eq 0) {
                [IO.Directory]::Delete($workRootPath, $false)
            }
        } catch {
            if ($completed) { Write-Warning 'PACKAGE_CLEANUP_FAILED' } else { throw 'PACKAGE_CLEANUP_FAILED' }
        }
    }
}
if ($incomplete) { exit 2 }
