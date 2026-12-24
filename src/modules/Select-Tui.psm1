#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module "$PSScriptRoot/Select-TuiModel.psm1" -Scope Local -ErrorAction Stop

function Format-TuiLine {
    param([AllowNull()][string] $Text, [int] $MaxWidth)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $clean = [regex]::Replace($Text, '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+', ' ')
    if ($MaxWidth -lt 1) { return '' }
    if ($clean -cmatch '^[\x20-\x7E]*$') {
        if ($clean.Length -le $MaxWidth) { return $clean }
        if ($MaxWidth -lt 4) { return $clean.Substring(0, $MaxWidth) }
        return $clean.Substring(0, $MaxWidth - 3) + '...'
    }
    $clean = [regex]::Replace($clean, '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', [string][char]0xFFFD)
    $budget = if ($MaxWidth -lt 4) { $MaxWidth } else { $MaxWidth - 3 }
    $width = 0
    $prefixEnd = 0
    $elements = [Globalization.StringInfo]::GetTextElementEnumerator($clean)
    while ($elements.MoveNext()) {
        $element = $elements.GetTextElement()
        $width += if ($element -cmatch '^[\x20-\x7E]+$') { $element.Length } else { 2 * $element.Length }
        if ($width -le $budget) { $prefixEnd = $elements.ElementIndex + $element.Length }
        if ($width -gt $MaxWidth) {
            $prefix = $clean.Substring(0, $prefixEnd)
            if ($MaxWidth -lt 4) { return $prefix }
            return $prefix + '...'
        }
    }
    return $clean
}

function Get-TuiBlockLabel {
    param([string] $Reason)
    $label = switch ($Reason) {
        'NO_WRITE_CONTRACT'        { 'Write blocked' }
        'UNSELECTED_API'           { 'Unselected API' }
        'NO_LINKED_APIS'           { 'No linked API' }
        'UNSELECTED_SCOPE'         { 'Unselected scope' }
        'UNLINKED_GROUP'           { 'No linked Product' }
        'UNLINKED_USER'            { 'No Sub/Group link' }
        'UNREFERENCED_NAMED_VALUE' { 'Unreferenced' }
        'UNREFERENCED_TAG'         { 'Unreferenced' }
        'TARGET_CONFLICT'          { 'Target conflict' }
        'TARGET_COLLISION'         { 'Target collision' }
        'UNSUPPORTED_CHILD'        { 'Unsupported child' }
        'BLOCKED_DEPENDENCY'       { 'Blocked dependency' }
        default                    { $Reason }
    }
    return $label
}

function Format-TuiStepBar {
    param($State)
    $counts = @{}
    foreach ($it in $State.Items) {
        if ($State.SelectedMap[$it.ArmId]) {
            $counts[$it.Type] = $(if ($counts.ContainsKey($it.Type)) { $counts[$it.Type] } else { 0 }) + 1
        }
    }
    if ($State.CustomTypeFilter) {
        return "Custom view: Type=$($State.TypeFilter) (press 1-7 to return to wizard steps)"
    }
    $parts = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $State.Steps.Count; $i++) {
        $st = $State.Steps[$i]
        $cnt = if ($st.ResourceType -ceq 'REVIEW') { $null } elseif ($counts.ContainsKey($st.ResourceType)) { $counts[$st.ResourceType] } else { 0 }
        $text = if ($null -eq $cnt) { "$($st.Number).$($st.Label)" } else { "$($st.Number).$($st.Label)($cnt)" }
        if ($i -eq $State.CurrentStepIndex) { $parts.Add("[$text]") } else { $parts.Add($text) }
    }
    return ($parts -join ' > ')
}

function Format-TuiReviewSummary {
    param($State)
    $byType = @{}
    $newCount = 0
    $reuseCount = 0
    $unknownCount = 0
    foreach ($it in $State.Items) {
        if (-not $State.SelectedMap[$it.ArmId]) { continue }
        $byType[$it.Type] = $(if ($byType.ContainsKey($it.Type)) { $byType[$it.Type] } else { 0 }) + 1
        if ($it.TargetMode -ceq 'EQUIVALENT') { $reuseCount++ }
        elseif ($it.TargetStatus -ceq 'UNKNOWN') { $unknownCount++ }
        else { $newCount++ }
    }
    $apiC = if ($byType.ContainsKey('Api')) { $byType['Api'] } else { 0 }
    $prdC = if ($byType.ContainsKey('Product')) { $byType['Product'] } else { 0 }
    $subC = if ($byType.ContainsKey('Subscription')) { $byType['Subscription'] } else { 0 }
    $grpC = if ($byType.ContainsKey('Group')) { $byType['Group'] } else { 0 }
    $usrC = if ($byType.ContainsKey('User')) { $byType['User'] } else { 0 }
    $nvC  = if ($byType.ContainsKey('NamedValue')) { $byType['NamedValue'] } else { 0 }
    $tagC = if ($byType.ContainsKey('Tag')) { $byType['Tag'] } else { 0 }
    return "Summary: APIs=$apiC Products=$prdC Subs=$subC Groups=$grpC Users=$usrC NamedValues=$nvC AutoTags=$tagC | New=$newCount Reused=$reuseCount Unknown=$unknownCount"
}

function Format-ApimTuiScreen {
    <#
    .SYNOPSIS
        Renders the 7-step guided TUI selection state into a plain-text terminal screen buffer.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] $State,
        [int] $Width = 100,
        [int] $Height = 30,
        [switch] $FilterMode,
        [string] $StatusMessage = '',
        $Preview = $null
    )
    if ($Width -lt 40 -or $Height -lt 12) {
        return (Format-TuiLine 'Resize terminal (40x12 minimum); q quits.' $Width)
    }
    $w = $Width - 1
    $h = $Height
    $selectedCount = 0
    foreach ($v in $State.SelectedMap.Values) { if ($v) { $selectedCount++ } }
    $visible = Get-ApimTuiVisibleItem -State $State
    if ($visible.Length -eq 0) {
        $State.CursorIndex = 0
        $State.ScrollOffset = 0
    } else {
        if ($State.CursorIndex -ge $visible.Length) { $State.CursorIndex = $visible.Length - 1 }
        if ($State.CursorIndex -lt 0) { $State.CursorIndex = 0 }
    }

    $showExtendedChrome = ($h -ge 16)
    $isReviewStep = ($State.TypeFilter -ieq 'REVIEW')
    $reserved = 8
    if ($showExtendedChrome) { $reserved += 2 }
    if ($isReviewStep -and $showExtendedChrome) { $reserved += 1 }
    if ($null -ne $Preview) { $reserved += 1 }
    if (-not [string]::IsNullOrWhiteSpace($StatusMessage)) { $reserved += 1 }
    $listRows = [Math]::Max(1, $h - $reserved)
    if ($State.CursorIndex -lt $State.ScrollOffset) { $State.ScrollOffset = $State.CursorIndex }
    if ($State.CursorIndex -ge ($State.ScrollOffset + $listRows)) { $State.ScrollOffset = $State.CursorIndex - $listRows + 1 }

    $lines = [Collections.Generic.List[string]]::new()
    $stepObj = $State.Steps[$State.CurrentStepIndex]
    $stepTitle = if ($State.CustomTypeFilter) { "Filter:$($State.TypeFilter)" } else { "Step $($stepObj.Number)/$($State.Steps.Count): $($stepObj.Label)" }
    $eligLabel = if ($State.EligibleOnly) { 'On' } else { 'Off' }
    $lines.Add((Format-TuiLine "APIM Migration TUI | $stepTitle | Selected: $selectedCount | Visible: $($visible.Length) | HideBlocked: $eligLabel" $w))
    if ($showExtendedChrome) {
        $lines.Add((Format-TuiLine (Format-TuiStepBar -State $State) $w))
    }
    $filterDisplay = if ($FilterMode) { "/$($State.FilterText)_" } elseif ([string]::IsNullOrWhiteSpace($State.FilterText)) { '(none)' } else { $State.FilterText }
    $lines.Add((Format-TuiLine "Filter: $filterDisplay | Legend: [x] On [ ] Off [F] Fixed [!] Blocked | Inventory: $($State.InventoryStatus)" $w))
    $lines.Add(('-' * [Math]::Min($w, 100)))

    if ($isReviewStep -and $showExtendedChrome) {
        $lines.Add((Format-TuiLine (Format-TuiReviewSummary -State $State) $w))
    }

    if ($visible.Length -eq 0) {
        $emptyText = if ($isReviewStep) { '  (no resources selected yet — press 1 to select APIs)' } else { '  (no matching resources)' }
        $lines.Add((Format-TuiLine $emptyText $w))
    } else {
        $end = [Math]::Min($visible.Length - 1, $State.ScrollOffset + $listRows - 1)
        for ($i = $State.ScrollOffset; $i -le $end; $i++) {
            $item = $visible[$i]
            $cursor = if ($i -eq $State.CursorIndex) { '>' } else { ' ' }
            $mark = if ($item.Locked) { '[F]' }
                    elseif ($State.SelectedMap[$item.ArmId]) { '[x]' }
                    elseif ($item.Eligible) { '[ ]' }
                    else { '[!]' }
            $badges = [Collections.Generic.List[string]]::new()
            if ($item.Locked) {
                $badges.Add('Fixed')
            } elseif (-not $item.Eligible) {
                $badges.Add("! $(Get-TuiBlockLabel $item.IneligibilityReason)")
            }
            $targetBadge = if ($item.TargetMode -ceq 'EQUIVALENT') { '= Reused on target' }
                           elseif ($item.TargetMode -ceq 'CONFLICT') { '! Conflict on target' }
                           elseif ($item.TargetStatus -ceq 'UNKNOWN') { '? Target unknown' }
                           else { '+ New on target' }
            $badges.Add($targetBadge)
            if ($item.OptionalAccess -and $State.CustomTypeFilter) { $badges.Add('Optional access') }
            if ($item.HasDynamicPolicy) { $badges.Add('DYNAMIC') }

            $label = if ($item.DisplayName -and $item.DisplayName -ine $item.LocalId) { "$($item.DisplayName) ($($item.LocalId))" } else { $item.LocalId }
            if ($item.Type -cin 'Api','Product' -and $item.BundleChildren -gt 0) {
                $ownedSuffix = if ($item.ReusedChildren -gt 0) { " (+$($item.BundleChildren) owned, $($item.ReusedChildren) on target)" } else { " (+$($item.BundleChildren) owned)" }
                $label += $ownedSuffix
            }
            $typePrefix = if ($isReviewStep -or $State.CustomTypeFilter) { "[$($item.Type)] " } else { '' }
            $row = "$cursor $mark $typePrefix[$($badges -join ', ')] $label"
            $lines.Add((Format-TuiLine $row $w))
        }
    }

    $lines.Add(('-' * [Math]::Min($w, 100)))
    if ($showExtendedChrome) {
        $reasonLine = if ($visible.Length -gt 0 -and -not [string]::IsNullOrWhiteSpace($visible[$State.CursorIndex].ReasonText)) {
            "Why: $($visible[$State.CursorIndex].ReasonText)"
        } elseif ($isReviewStep) {
            'Why: Review selected resources and press [s] to save selection.json.'
        } else {
            'Why: Select APIs in Step 1 first; dependent steps unlock automatically.'
        }
        $lines.Add((Format-TuiLine $reasonLine $w))
    }
    if ($null -ne $Preview) {
        $lines.Add((Format-TuiLine "Review only: Selected=$($Preview.Selected) Deps=$($Preview.Dependencies) Total=$($Preview.Total) Issues=$($Preview.Issues) GraphClear=$($Preview.GraphClear) Occupied=$($Preview.TargetOccupied) New=$($Preview.TargetNotObserved) Unknown=$($Preview.TargetUnknown)" $w))
    }
    if (-not [string]::IsNullOrWhiteSpace($StatusMessage)) {
        $lines.Add((Format-TuiLine "Status: $StatusMessage" $w))
    }
    $lines.Add((Format-TuiLine 'Arrows Move [Space] Check [Tab/n] Next' $w))
    $lines.Add((Format-TuiLine '[b] Back [1-7] Step [/] Search [t] Type' $w))
    $lines.Add((Format-TuiLine '[e] Hide blocked [a] Mark [c] Clear' $w))
    $lines.Add((Format-TuiLine '[p] Review [s] Save [q] Quit' $w))
    return ($lines -join [Environment]::NewLine)
}

function Add-TuiAnsiStyle {
    param([string] $Line, [bool] $EnableColor)
    if (-not $EnableColor -or [string]::IsNullOrEmpty($Line)) { return $Line }
    $esc = [string][char]27
    $reset = "${esc}[0m"
    if ($Line.StartsWith('APIM Migration TUI', [StringComparison]::Ordinal)) {
        return "${esc}[1;36m$Line$reset"
    }
    if ($Line.StartsWith('Why:', [StringComparison]::Ordinal) -or $Line.StartsWith('Summary:', [StringComparison]::Ordinal)) {
        return "${esc}[33m$Line$reset"
    }
    if ($Line.StartsWith('> [F]', [StringComparison]::Ordinal) -or $Line.StartsWith('  [F]', [StringComparison]::Ordinal)) {
        return "${esc}[33m$Line$reset"
    }
    if ($Line.StartsWith('> [x]', [StringComparison]::Ordinal) -or $Line.StartsWith('  [x]', [StringComparison]::Ordinal)) {
        return "${esc}[32m$Line$reset"
    }
    if ($Line.StartsWith('> [!]', [StringComparison]::Ordinal) -or $Line.StartsWith('  [!]', [StringComparison]::Ordinal)) {
        return "${esc}[90m$Line$reset"
    }
    if ($Line.StartsWith('>', [StringComparison]::Ordinal)) {
        return "${esc}[1m$Line$reset"
    }
    return $Line
}

function Get-TuiFrameUpdate {
    param([string] $Previous, [string] $Current, [bool] $Reset, [bool] $EnableColor = $false)
    $escape = [string][char]27
    $oldRows = $Previous.Split([string[]]@([Environment]::NewLine), [StringSplitOptions]::None)
    $newRows = $Current.Split([string[]]@([Environment]::NewLine), [StringSplitOptions]::None)
    if ($Reset) {
        if (-not $EnableColor) { return $escape + '[H' + $escape + '[J' + $Current }
        $styledRows = @(foreach ($r in $newRows) { Add-TuiAnsiStyle -Line $r -EnableColor $true })
        return $escape + '[H' + $escape + '[J' + ($styledRows -join [Environment]::NewLine)
    }
    $buffer = [Text.StringBuilder]::new()
    for ($i = 0; $i -lt [Math]::Max($oldRows.Length, $newRows.Length); $i++) {
        $old = if ($i -lt $oldRows.Length) { $oldRows[$i] } else { '' }
        $new = if ($i -lt $newRows.Length) { $newRows[$i] } else { '' }
        if ($old -ceq $new) { continue }
        $rendered = Add-TuiAnsiStyle -Line $new -EnableColor $EnableColor
        [void]$buffer.Append($escape).Append('[').Append($i + 1).Append(';1H').Append($escape).Append('[2K').Append($rendered)
    }
    return $buffer.ToString()
}

function Test-TuiColorSupport {
    return ([string]::IsNullOrEmpty($env:NO_COLOR) -and $env:TERM -ne 'dumb')
}

function Get-TuiConsoleSize {
    param([scriptblock] $ReadDimensions = { @([Console]::WindowWidth, [Console]::WindowHeight) })
    try { $size = $ReadDimensions.InvokeReturnAsIs() }
    catch { $size = @(0,0) }
    if ($size[0] -le 0 -or $size[1] -le 0) { return @(100,30) }
    return $size
}

function Invoke-ApimSelectionTui {
    <#
    .SYNOPSIS
        Runs the 7-step guided interactive offline terminal selection UI over a private APIM inventory directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Directory,
        [scriptblock] $ReadKey = { [Console]::ReadKey($true) },
        [scriptblock] $WriteScreen,
        [scriptblock] $GetWindowSize = { @(Get-TuiConsoleSize) },
        [object] $Overrides = @{}
    )
    $state = New-ApimTuiSelectionState -Directory $Directory -Overrides $Overrides
    $filterMode = $false
    $statusMsg = if ($state.FoldedChildCount -gt 0) { 'Legacy child selections folded into parent roots; save to apply.' } else { '' }
    $preview = $null
    $previousScreen = ''
    $previousSize = ''
    $useColor = ($null -eq $WriteScreen) -and (Test-TuiColorSupport)

    try {
        while ($true) {
            $size = $GetWindowSize.InvokeReturnAsIs()
            $screen = Format-ApimTuiScreen -State $state -Width ([int]$size[0]) -Height ([int]$size[1]) -FilterMode:$filterMode -StatusMessage $statusMsg -Preview $preview
            if ($null -ne $WriteScreen) {
                $null = $WriteScreen.Invoke($screen)
            } else {
                $sizeKey = "$($size[0])x$($size[1])"
                $update = Get-TuiFrameUpdate -Previous $previousScreen -Current $screen -Reset ($sizeKey -cne $previousSize) -EnableColor $useColor
                if ($update.Length -gt 0) { [Console]::Out.Write($update) }
                $previousScreen = $screen
                $previousSize = $sizeKey
            }
            try {
                $key = $ReadKey.InvokeReturnAsIs()
            } catch {
                throw 'Interactive terminal input unavailable.'
            }
            if (($size[0] -lt 40 -or $size[1] -lt 12) -and $key.KeyChar -cne 'q' -and $key.Key -ne [ConsoleKey]::Escape) {
                continue
            }
            $visible = Get-ApimTuiVisibleItem -State $state

            if ($filterMode -and $size[0] -ge 40 -and $size[1] -ge 12) {
                if ($key.Key -eq [ConsoleKey]::Enter) {
                    $filterMode = $false
                    $statusMsg = ''
                } elseif ($key.Key -eq [ConsoleKey]::Escape) {
                    $filterMode = $false
                    $null = Set-ApimTuiFilter -State $state -FilterText ''
                    $statusMsg = 'Filter cleared.'
                } elseif ($key.Key -eq [ConsoleKey]::Backspace) {
                    if ($state.FilterText.Length -gt 0) {
                        $starts = [Globalization.StringInfo]::ParseCombiningCharacters($state.FilterText)
                        $null = Set-ApimTuiFilter -State $state -FilterText ($state.FilterText.Substring(0, $starts[-1]))
                    }
                } elseif (-not [char]::IsControl($key.KeyChar)) {
                    $null = Set-ApimTuiFilter -State $state -FilterText ($state.FilterText + $key.KeyChar)
                }
                continue
            }

            $preview = $null
            $isShiftTab = ($key.Key -eq [ConsoleKey]::Tab) -and (($key.Modifiers -band [ConsoleModifiers]::Shift) -ne 0)
            if ($key.Key -eq [ConsoleKey]::UpArrow -or $key.KeyChar -ceq 'k') {
                if ($state.CursorIndex -gt 0) { $state.CursorIndex-- }
            } elseif ($key.Key -eq [ConsoleKey]::DownArrow -or $key.KeyChar -ceq 'j') {
                if ($state.CursorIndex -lt ($visible.Length - 1)) { $state.CursorIndex++ }
            } elseif ($key.Key -eq [ConsoleKey]::PageUp) {
                $state.CursorIndex = [Math]::Max(0, $state.CursorIndex - 10)
            } elseif ($key.Key -eq [ConsoleKey]::PageDown) {
                if ($visible.Length -gt 0) { $state.CursorIndex = [Math]::Min($visible.Length - 1, $state.CursorIndex + 10) }
            } elseif ($isShiftTab -or $key.Key -eq [ConsoleKey]::LeftArrow -or $key.KeyChar -ceq 'b') {
                $null = Set-ApimTuiStep -State $state -StepIndex ([Math]::Max(0, $state.CurrentStepIndex - 1))
                $statusMsg = "Step $($state.Steps[$state.CurrentStepIndex].Number)/$($state.Steps.Count): $($state.Steps[$state.CurrentStepIndex].Label)"
            } elseif ($key.Key -eq [ConsoleKey]::Tab -or $key.Key -eq [ConsoleKey]::RightArrow -or $key.KeyChar -ceq 'n') {
                $null = Set-ApimTuiStep -State $state -StepIndex ([Math]::Min($state.Steps.Count - 1, $state.CurrentStepIndex + 1))
                $statusMsg = "Step $($state.Steps[$state.CurrentStepIndex].Number)/$($state.Steps.Count): $($state.Steps[$state.CurrentStepIndex].Label)"
            } elseif ($key.KeyChar -ge '1' -and $key.KeyChar -le '7') {
                $jumpIdx = [int][string]$key.KeyChar - 1
                $null = Set-ApimTuiStep -State $state -StepIndex $jumpIdx
                $statusMsg = "Step $($state.Steps[$state.CurrentStepIndex].Number)/$($state.Steps.Count): $($state.Steps[$state.CurrentStepIndex].Label)"
            } elseif ($key.Key -eq [ConsoleKey]::Spacebar) {
                if ($visible.Length -gt 0) {
                    $focused = $visible[$state.CursorIndex]
                    if ($focused.Locked) {
                        $statusMsg = 'Fixed item: required by current selection (deselect parent in earlier step).'
                    } else {
                        try {
                            $null = Switch-ApimTuiSelection -State $state -ArmId $focused.ArmId
                            $statusMsg = ''
                        } catch {
                            $statusMsg = 'Resource is not eligible.'
                        }
                    }
                }
            } elseif ($key.KeyChar -ceq 't') {
                $idx = [Array]::IndexOf($state.AvailableTypes, $state.TypeFilter)
                $nextIdx = ($idx + 1) % $state.AvailableTypes.Length
                $null = Set-ApimTuiFilter -State $state -TypeFilter $state.AvailableTypes[$nextIdx]
                $statusMsg = "Type filter: $($state.TypeFilter)"
            } elseif ($key.KeyChar -ceq 'e') {
                $null = Set-ApimTuiFilter -State $state -EligibleOnly (-not $state.EligibleOnly)
                $statusMsg = if ($state.EligibleOnly) { 'Hiding blocked items.' } else { 'Showing all items.' }
            } elseif ($key.KeyChar -ceq 'a') {
                $added = Select-ApimTuiEligible -State $state -VisibleOnly
                $statusMsg = "Selected $added optional item(s)."
            } elseif ($key.KeyChar -ceq 'c') {
                $cleared = Clear-ApimTuiSelection -State $state -VisibleOnly
                $statusMsg = "Cleared $cleared optional item(s) (fixed items kept)."
            } elseif ($key.KeyChar -ceq '/') {
                $filterMode = $true
                $statusMsg = 'Type to filter, Enter to apply, Esc to clear.'
            } elseif ($key.KeyChar -ceq 'p') {
                try {
                    $preview = Get-ApimTuiPreview -State $state
                    $statusMsg = if ($preview.Selected -eq 0) { 'No items selected.' } elseif (-not $preview.GraphClear) { 'Review blocked: required dependencies or evidence.' } else { 'Preview only; execution not authorized.' }
                } catch {
                    $statusMsg = 'Preview failed; verify inventory and selection.'
                }
            } elseif ($key.KeyChar -ceq 's') {
                try {
                    return (Save-ApimTuiSelection -State $state -Overrides $Overrides)
                } catch {
                    $statusMsg = 'Save failed; check eligibility or reopen the TUI.'
                }
            } elseif ($key.KeyChar -ceq 'q' -or $key.Key -eq [ConsoleKey]::Escape) {
                return [pscustomobject]@{
                    Saved           = $false
                    SelectionPath   = $null
                    IncludedCount   = 0
                    PairSha256      = $state.PairSha256
                    HasExistingPlan = $false
                }
            }
        }
    } finally {
        if ($useColor) { [Console]::Out.Write(([string][char]27) + '[0m') }
    }
}

Export-ModuleMember -Function Format-ApimTuiScreen,Invoke-ApimSelectionTui
