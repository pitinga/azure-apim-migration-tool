#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module "$PSScriptRoot/Select-TuiModel.psm1" -Scope Local -ErrorAction Stop

function Format-TuiLine {
    param([AllowNull()][string] $Text, [int] $MaxWidth)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $clean = [regex]::Replace($Text, '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+', ' ')
    if ($MaxWidth -lt 1) { return '' }
    # Preserve ASCII layout and avoid splitting a Unicode text element at a terminal edge.
    if ($clean -cmatch '^[\x20-\x7E]*$') {
        if ($clean.Length -le $MaxWidth) { return $clean }
        if ($MaxWidth -lt 4) { return $clean.Substring(0, $MaxWidth) }
        return $clean.Substring(0, $MaxWidth - 3) + '...'
    }
    # A console can deliver an unmatched surrogate while entering a filter.
    $clean = [regex]::Replace($clean, '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]', [string][char]0xFFFD)
    $budget = if ($MaxWidth -lt 4) { $MaxWidth } else { $MaxWidth - 3 }
    $width = 0
    $prefixEnd = 0
    $elements = [Globalization.StringInfo]::GetTextElementEnumerator($clean)
    while ($elements.MoveNext()) {
        $element = $elements.GetTextElement()
        # Ambiguous and wide characters vary by terminal. Overestimate non-ASCII
        # elements rather than risk wrapping a row; this is not a wcwidth table.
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

function Format-ApimTuiScreen {
    <#
    .SYNOPSIS
        Renders the current TUI selection state into a plain-text terminal screen buffer.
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

    $reserved = 8
    if ($null -ne $Preview) { $reserved += 1 }
    if (-not [string]::IsNullOrWhiteSpace($StatusMessage)) { $reserved += 1 }
    $listRows = [Math]::Max(1, $h - $reserved)
    if ($State.CursorIndex -lt $State.ScrollOffset) { $State.ScrollOffset = $State.CursorIndex }
    if ($State.CursorIndex -ge ($State.ScrollOffset + $listRows)) { $State.ScrollOffset = $State.CursorIndex - $listRows + 1 }

    $lines = [Collections.Generic.List[string]]::new()
    $eligLabel = if ($State.EligibleOnly) { 'On' } else { 'Off' }
    $lines.Add((Format-TuiLine "APIM Migration TUI | Selected: $selectedCount | Visible: $($visible.Length)/$($State.Items.Length) | Type: $($State.TypeFilter) | EligibleOnly: $eligLabel" $w))
    $filterDisplay = if ($FilterMode) { "/$($State.FilterText)_" } elseif ([string]::IsNullOrWhiteSpace($State.FilterText)) { '(none)' } else { $State.FilterText }
    $lines.Add((Format-TuiLine "Filter: $filterDisplay | Inventory: $($State.InventoryStatus)" $w))
    $lines.Add(('-' * [Math]::Min($w, 100)))

    if ($visible.Length -eq 0) {
        $lines.Add('  (no matching resources)')
    } else {
        $end = [Math]::Min($visible.Length - 1, $State.ScrollOffset + $listRows - 1)
        for ($i = $State.ScrollOffset; $i -le $end; $i++) {
            $item = $visible[$i]
            $cursor = if ($i -eq $State.CursorIndex) { '>' } else { ' ' }
            $mark = if ($State.SelectedMap[$item.ArmId]) { '[x]' } else { '[ ]' }
            $badges = [Collections.Generic.List[string]]::new()
            if (-not $item.Eligible) { $badges.Add($(if ($item.IneligibilityReason -ceq 'NO_WRITE_CONTRACT') { 'Write blocked' } else { $item.IneligibilityReason })) }
            $badges.Add($(switch ($item.TargetStatus) { 'ID_OCCUPIED' { 'ID exists' } 'NOT_OBSERVED' { 'Not found' } default { 'Target unknown' } }))
            if ($item.HasDynamicPolicy) { $badges.Add('DYNAMIC') }
            $label = if ($item.DisplayName -and $item.DisplayName -ine $item.LocalId) { "$($item.DisplayName) ($($item.LocalId))" } else { $item.LocalId }
            if ($item.Type -ceq 'Api') { $label += " (+$($item.BundleChildren) owned)" }
            $row = "$cursor $mark [$($item.Type)] [$($badges -join ', ')] $label"
            $lines.Add((Format-TuiLine $row $w))
        }
    }

    $lines.Add(('-' * [Math]::Min($w, 100)))
    if ($null -ne $Preview) {
        $lines.Add((Format-TuiLine "Review only: Selected=$($Preview.Selected) Deps=$($Preview.Dependencies) Total=$($Preview.Total) Issues=$($Preview.Issues) GraphClear=$($Preview.GraphClear) Occupied=$($Preview.TargetOccupied) New=$($Preview.TargetNotObserved) Unknown=$($Preview.TargetUnknown)" $w))
    }
    if (-not [string]::IsNullOrWhiteSpace($StatusMessage)) {
        $lines.Add((Format-TuiLine "Status: $StatusMessage" $w))
    }
    $lines.Add((Format-TuiLine 'Arrows Move [Space] Check [t] Type' $w))
    $lines.Add((Format-TuiLine '[/] Search [e] Hide blocked' $w))
    $lines.Add((Format-TuiLine '[a] Mark shown [c] Clear shown' $w))
    $lines.Add((Format-TuiLine '[p] Review [s] Save [q] Quit' $w))
    return ($lines -join [Environment]::NewLine)
}

function Get-TuiFrameUpdate {
    param([string] $Previous, [string] $Current, [bool] $Reset)
    $escape = [string][char]27
    if ($Reset) { return $escape + '[H' + $escape + '[J' + $Current }
    $oldRows = $Previous.Split([string[]]@([Environment]::NewLine), [StringSplitOptions]::None)
    $newRows = $Current.Split([string[]]@([Environment]::NewLine), [StringSplitOptions]::None)
    $buffer = [Text.StringBuilder]::new()
    for ($i = 0; $i -lt [Math]::Max($oldRows.Length, $newRows.Length); $i++) {
        $old = if ($i -lt $oldRows.Length) { $oldRows[$i] } else { '' }
        $new = if ($i -lt $newRows.Length) { $newRows[$i] } else { '' }
        if ($old -ceq $new) { continue }
        [void]$buffer.Append($escape).Append('[').Append($i + 1).Append(';1H').Append($escape).Append('[2K').Append($new)
    }
    return $buffer.ToString()
}

function Get-TuiConsoleSize {
    # Redirected streams may report zero dimensions or throw when there is
    # no valid console handle (notably on Windows CI).
    param([scriptblock] $ReadDimensions = { @([Console]::WindowWidth, [Console]::WindowHeight) })
    try { $size = $ReadDimensions.InvokeReturnAsIs() }
    catch { $size = @(0,0) }
    if ($size[0] -le 0 -or $size[1] -le 0) { return @(100,30) }
    return $size
}

function Invoke-ApimSelectionTui {
    <#
    .SYNOPSIS
        Runs the interactive offline terminal selection UI over a private APIM inventory directory.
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
    $statusMsg = if ($state.FoldedChildCount -gt 0) { 'Legacy child selections folded into API roots; save to apply.' } else { '' }
    $preview = $null
    $previousScreen = ''
    $previousSize = ''

    while ($true) {
        $size = $GetWindowSize.InvokeReturnAsIs()
        $screen = Format-ApimTuiScreen -State $state -Width ([int]$size[0]) -Height ([int]$size[1]) -FilterMode:$filterMode -StatusMessage $statusMsg -Preview $preview
        if ($null -ne $WriteScreen) {
            $null = $WriteScreen.Invoke($screen)
        } else {
            $sizeKey = "$($size[0])x$($size[1])"
            $update = Get-TuiFrameUpdate -Previous $previousScreen -Current $screen -Reset ($sizeKey -cne $previousSize)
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
        if ($key.Key -eq [ConsoleKey]::UpArrow -or $key.KeyChar -ceq 'k') {
            if ($state.CursorIndex -gt 0) { $state.CursorIndex-- }
        } elseif ($key.Key -eq [ConsoleKey]::DownArrow -or $key.KeyChar -ceq 'j') {
            if ($state.CursorIndex -lt ($visible.Length - 1)) { $state.CursorIndex++ }
        } elseif ($key.Key -eq [ConsoleKey]::PageUp) {
            $state.CursorIndex = [Math]::Max(0, $state.CursorIndex - 10)
        } elseif ($key.Key -eq [ConsoleKey]::PageDown) {
            if ($visible.Length -gt 0) { $state.CursorIndex = [Math]::Min($visible.Length - 1, $state.CursorIndex + 10) }
        } elseif ($key.Key -eq [ConsoleKey]::Spacebar) {
            if ($visible.Length -gt 0) {
                try {
                    $null = Switch-ApimTuiSelection -State $state -ArmId $visible[$state.CursorIndex].ArmId
                    $statusMsg = ''
                } catch {
                    $statusMsg = 'Resource is not eligible.'
                }
            }
        } elseif ($key.KeyChar -ceq 't') {
            $idx = [Array]::IndexOf($state.AvailableTypes, $state.TypeFilter)
            $nextIdx = ($idx + 1) % $state.AvailableTypes.Length
            $null = Set-ApimTuiFilter -State $state -TypeFilter $state.AvailableTypes[$nextIdx]
            $statusMsg = "Type filter: $($state.TypeFilter)"
        } elseif ($key.KeyChar -ceq 'e') {
            $null = Set-ApimTuiFilter -State $state -EligibleOnly (-not $state.EligibleOnly)
            $statusMsg = if ($state.EligibleOnly) { 'Showing eligible items only.' } else { 'Showing all items.' }
        } elseif ($key.KeyChar -ceq 'a') {
            $added = Select-ApimTuiEligible -State $state -VisibleOnly
            $statusMsg = "Selected $added eligible item(s)."
        } elseif ($key.KeyChar -ceq 'c') {
            $cleared = Clear-ApimTuiSelection -State $state -VisibleOnly
            $statusMsg = "Cleared $cleared item(s)."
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
}

Export-ModuleMember -Function Format-ApimTuiScreen,Invoke-ApimSelectionTui