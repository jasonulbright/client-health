# Measurement functions for the window tests. They run inside the STA runspace
# (Invoke-WpfSta) and return plain data.

$script:MeasureFunctions = {
    function ConvertTo-Linear([double]$v) {
        if ($v -le 0.03928) { return $v / 12.92 }
        return [math]::Pow(($v + 0.055) / 1.055, 2.4)
    }

    function Get-RelativeLuminance($c) {
        return 0.2126 * (ConvertTo-Linear ($c.R / 255.0)) + 0.7152 * (ConvertTo-Linear ($c.G / 255.0)) + 0.0722 * (ConvertTo-Linear ($c.B / 255.0))
    }

    function Get-ContrastRatio($a, $b) {
        $la = Get-RelativeLuminance $a
        $lb = Get-RelativeLuminance $b
        $hi = [math]::Max($la, $lb); $lo = [math]::Min($la, $lb)
        return ($hi + 0.05) / ($lo + 0.05)
    }

    # Blends a colour with alpha over an opaque colour.
    function Merge-Color($top, [double]$opacity, $under) {
        $a = ($top.A / 255.0) * $opacity
        return [System.Windows.Media.Color]::FromRgb(
            [byte][math]::Round($top.R * $a + $under.R * (1 - $a)),
            [byte][math]::Round($top.G * $a + $under.G * (1 - $a)),
            [byte][math]::Round($top.B * $a + $under.B * (1 - $a)))
    }

    function Get-SolidColor($brush) {
        if ($brush -is [System.Windows.Media.SolidColorBrush]) { return @{ Color = $brush.Color; Opacity = $brush.Opacity } }
        return $null
    }

    # The opaque colour behind an element: walks the visual parents and blends
    # every translucent background it meets over the next one.
    function Get-BackdropColor($element, $windowBackground, $window = $null) {
        $layers = New-Object System.Collections.Generic.List[object]
        $d = [System.Windows.Media.VisualTreeHelper]::GetParent($element)
        while ($d) {
            if ($window -and $d -is [System.Windows.FrameworkElement] -and $d.Name -eq 'PART_TitleBar') {
                # The title bar is painted from the window's title brush, not from a Background.
                # Always the active title bar, so the result does not depend on whether the runner
                # activated the window. Get-TitleBarContrast measures the inactive bar.
                $tbBrush = $window.WindowTitleBrush
                $tsc = Get-SolidColor $tbBrush
                if ($tsc) { $layers.Add(@{ C = $tsc.Color; O = $tsc.Opacity }); break }
            }
            $bg = $null
            if ($d -is [System.Windows.Controls.Border]) { $bg = $d.Background }
            elseif ($d -is [System.Windows.Controls.Panel]) { $bg = $d.Background }
            elseif ($d -is [System.Windows.Controls.Control]) { $bg = $d.Background }
            $sc = Get-SolidColor $bg
            if ($sc -and ($sc.Color.A * $sc.Opacity) -gt 0) {
                $layers.Add(@{ C = $sc.Color; O = $sc.Opacity })
                if ($sc.Color.A -eq 255 -and $sc.Opacity -ge 1) { break }
            }
            $d = [System.Windows.Media.VisualTreeHelper]::GetParent($d)
        }
        $acc = $windowBackground
        for ($i = $layers.Count - 1; $i -ge 0; $i--) { $acc = Merge-Color $layers[$i].C $layers[$i].O $acc }
        return $acc
    }

    function Get-ElementOpacity($element) {
        $o = 1.0
        $d = $element
        while ($d) {
            if ($d -is [System.Windows.UIElement]) { $o *= $d.Opacity }
            $d = [System.Windows.Media.VisualTreeHelper]::GetParent($d)
        }
        return $o
    }

    function Get-TextContrast {
        # One row per visible piece of text: its colour, backdrop and ratio.
        param($Window, [string]$Tag = '')
        $winBg = (Get-SolidColor $Window.Background)
        $under = if ($winBg) { Merge-Color $winBg.Color $winBg.Opacity ([System.Windows.Media.Colors]::Black) } else { [System.Windows.Media.Colors]::White }
        $rows = @()
        foreach ($e in (Get-VisualDescendants $Window)) {
            $fg = $null; $text = $null
            if ($e -is [System.Windows.Controls.TextBlock]) { $text = $e.Text; $fg = $e.Foreground }
            elseif ($e -is [System.Windows.Controls.TextBox]) { $text = $e.Text; $fg = $e.Foreground }
            if ([string]::IsNullOrWhiteSpace($text)) { continue }
            if (-not (Test-VisibleInTree $e)) { continue }
            # The text of a disabled control is an inactive component: it has no contrast requirement (WCAG 2.1, 1.4.3). The button state tests read it.
            if (-not $e.IsEnabled) { continue }
            if ($e.ActualWidth -le 0 -or $e.ActualHeight -le 0) { continue }
            $sc = Get-SolidColor $fg
            if (-not $sc) { continue }
            $backdrop = if ($e -is [System.Windows.Controls.TextBox] -and (Get-SolidColor $e.Background) -and (Get-SolidColor $e.Background).Color.A -gt 0) {
                Merge-Color (Get-SolidColor $e.Background).Color (Get-SolidColor $e.Background).Opacity (Get-BackdropColor $e $under $Window)
            } else { Get-BackdropColor $e $under $Window }
            $opacity = (Get-ElementOpacity $e) * $sc.Opacity
            $fgc = Merge-Color $sc.Color $opacity $backdrop
            $name = $e.Name
            $p = [System.Windows.Media.VisualTreeHelper]::GetParent($e)
            while (-not $name -and $p) { if ($p -is [System.Windows.FrameworkElement]) { $name = $p.Name }; $p = [System.Windows.Media.VisualTreeHelper]::GetParent($p) }
            $rows += [PSCustomObject]@{
                Tag = $Tag; Name = $name; Text = $text.Substring(0, [math]::Min(40, $text.Length))
                Size = $e.FontSize; Bold = ($e.FontWeight.ToOpenTypeWeight() -ge 700)
                Foreground = $fgc.ToString(); Backdrop = $backdrop.ToString()
                Ratio = [math]::Round((Get-ContrastRatio $fgc $backdrop), 2)
            }
        }
        return $rows
    }

    function Get-TitleBarContrast {
        # Contrast of the caption text on the active and on the inactive title bar, each with the text of its own state
        # (SuiteCommon: dark gray on the light blue inactive bar of the light theme, white elsewhere).
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The theme state of the harness is a global (Initialize-ShellTheme sets it for the theme getter of SuiteCommon).')]
        param($Window)
        return Get-SuiteTitleBarContrast -Window $Window -IsDark ([bool]$global:HarnessDark)
    }

    function Get-ClippedText {
        # Text that does not fit its TextBlock: unwrapped, untrimmed and narrower than the text.
        param($Window)
        $rows = @()
        foreach ($e in (Get-VisualDescendants $Window)) {
            if ($e -isnot [System.Windows.Controls.TextBlock]) { continue }
            if ([string]::IsNullOrEmpty($e.Text) -or -not (Test-VisibleInTree $e) -or $e.ActualWidth -le 0) { continue }
            if ($e.TextWrapping -ne 'NoWrap' -or $e.TextTrimming -ne 'None') { continue }
            $tf = New-Object System.Windows.Media.Typeface($e.FontFamily, $e.FontStyle, $e.FontWeight, $e.FontStretch)
            $ft = New-Object System.Windows.Media.FormattedText($e.Text, [System.Globalization.CultureInfo]::CurrentCulture,
                [System.Windows.FlowDirection]::LeftToRight, $tf, $e.FontSize, [System.Windows.Media.Brushes]::Black, [System.Windows.Media.VisualTreeHelper]::GetDpi($e).PixelsPerDip)
            if ($e.ActualWidth + 1 -lt $ft.WidthIncludingTrailingWhitespace) {
                $rows += [PSCustomObject]@{ Name = $e.Name; Text = $e.Text; Needed = [math]::Round($ft.WidthIncludingTrailingWhitespace, 1); Actual = [math]::Round($e.ActualWidth, 1) }
            }
        }
        return $rows
    }

    function Get-OffscreenControls {
        # Visible named controls whose box is not inside the window content.
        param($Window)
        $rows = @()
        $content = $Window
        foreach ($e in (Get-VisualDescendants $Window)) {
            if ($e -isnot [System.Windows.FrameworkElement] -or -not $e.Name) { continue }
            if (-not (Test-VisibleInTree $e) -or $e.ActualWidth -le 0) { continue }
            # The filler header of a grid (PART_FillerColumnHeader) spans the scrolled width of a grid with many columns.
            if ($e -is [System.Windows.Controls.Primitives.DataGridColumnHeader]) { continue }
            if ($e -isnot [System.Windows.Controls.Primitives.ButtonBase] -and $e -isnot [System.Windows.Controls.TextBox] -and $e -isnot [System.Windows.Controls.Primitives.Selector] -and $e -isnot [System.Windows.Controls.TreeView]) { continue }
            $p = $e.TransformToAncestor($Window).Transform([System.Windows.Point]::new(0, 0))
            # A control below the visible part of a scroll viewer that shows its vertical bar is reachable by scrolling.
            $scroll = $null
            for ($v = [System.Windows.Media.VisualTreeHelper]::GetParent($e); $null -ne $v; $v = [System.Windows.Media.VisualTreeHelper]::GetParent($v)) {
                if ($v -is [System.Windows.Controls.ScrollViewer] -and $v.ComputedVerticalScrollBarVisibility -eq [System.Windows.Visibility]::Visible) { $scroll = $v; break }
            }
            $belowInScroll = ($null -ne $scroll) -and ($p.Y -ge -1)
            if ($p.X -lt -1 -or $p.Y -lt -1 -or ($p.X + $e.ActualWidth) -gt ($content.ActualWidth + 1) -or (-not $belowInScroll -and ($p.Y + $e.ActualHeight) -gt ($content.ActualHeight + 1))) {
                $rows += [PSCustomObject]@{ Name = $e.Name; X = [math]::Round($p.X); Y = [math]::Round($p.Y); W = [math]::Round($e.ActualWidth); H = [math]::Round($e.ActualHeight); ContentW = [math]::Round($content.ActualWidth); ContentH = [math]::Round($content.ActualHeight) }
            }
        }
        return $rows
    }

    function Get-ControlColors {
        # Text, border and backdrop colours of one control (its own text and its template text).
        param($Control, $Window)
        $winBg = (Get-SolidColor $Window.Background)
        $under = if ($winBg) { Merge-Color $winBg.Color $winBg.Opacity ([System.Windows.Media.Colors]::Black) } else { [System.Windows.Media.Colors]::White }
        $own = Get-SolidColor $Control.Background
        $backdrop = Get-BackdropColor $Control $under $Window
        if ($own -and ($own.Color.A * $own.Opacity) -gt 0) { $backdrop = Merge-Color $own.Color $own.Opacity $backdrop }
        $o = Get-ElementOpacity $Control
        $row = [ordered]@{ Name = $Control.Name; Type = $Control.GetType().Name; Backdrop = $backdrop.ToString(); TextRatio = $null; BorderRatio = $null; WorstText = $null }
        $worst = $null
        foreach ($t in (Get-VisualDescendants $Control)) {
            # Text that is not visible (a Hidden template part keeps its size) is not read.
            if ($t -isnot [System.Windows.Controls.TextBlock] -or [string]::IsNullOrWhiteSpace($t.Text) -or $t.ActualWidth -le 0 -or -not (Test-VisibleInTree $t)) { continue }
            $sc = Get-SolidColor $t.Foreground
            if (-not $sc) { continue }
            $fgc = Merge-Color $sc.Color ((Get-ElementOpacity $t) * $sc.Opacity) $backdrop
            $r = Get-ContrastRatio $fgc $backdrop
            if ($null -eq $worst -or $r -lt $worst) { $worst = $r; $row.WorstText = ('"{0}" {1} on {2}' -f $t.Text, $fgc, $backdrop) }
        }
        if ($Control -is [System.Windows.Controls.TextBox] -and -not [string]::IsNullOrWhiteSpace($Control.Text)) {
            $sc = Get-SolidColor $Control.Foreground
            if ($sc) { $r = Get-ContrastRatio (Merge-Color $sc.Color ($o * $sc.Opacity) $backdrop) $backdrop; if ($null -eq $worst -or $r -lt $worst) { $worst = $r } }
        }
        if ($null -ne $worst) { $row.TextRatio = [math]::Round($worst, 2) }
        $bsc = Get-SolidColor $Control.BorderBrush
        if ($bsc -and $Control.BorderThickness.Left -gt 0) {
            $outside = Get-BackdropColor $Control $under $Window
            $row.BorderRatio = [math]::Round((Get-ContrastRatio (Merge-Color $bsc.Color ($o * $bsc.Opacity) $outside) $outside), 2)
        }
        return [PSCustomObject]$row
    }

    function Get-InteractiveContrast {
        # Colours of every visible named button, text box, combo box and check box,
        # enabled and then disabled.
        param($Window)
        $rows = @()
        $controls = @(Get-VisualDescendants $Window | Where-Object {
            ($_ -is [System.Windows.Controls.Primitives.ButtonBase] -or $_ -is [System.Windows.Controls.TextBox] -or $_ -is [System.Windows.Controls.ComboBox]) -and
            $_.Name -and $_.Name -notlike 'PART_*' -and (Test-VisibleInTree $_) -and $_.ActualWidth -gt 0 })
        foreach ($c in $controls) {
            # Remember where IsEnabled came from (a local value, or the parent and the style), and put it back also when a measurement throws.
            $local = $c.ReadLocalValue([System.Windows.UIElement]::IsEnabledProperty)
            try {
                $c.IsEnabled = $true; Wait-Layout $Window 2
                $en = Get-ControlColors $c $Window
                $c.IsEnabled = $false; Wait-Layout $Window 2
                $dis = Get-ControlColors $c $Window
            }
            finally {
                if ($local -eq [System.Windows.DependencyProperty]::UnsetValue) { $c.ClearValue([System.Windows.UIElement]::IsEnabledProperty) } else { $c.IsEnabled = [bool]$local }
                Wait-Layout $Window 1
            }
            $rows += [PSCustomObject]@{ Name = $c.Name; Type = $en.Type; EnabledText = $en.TextRatio; DisabledText = $dis.TextRatio; EnabledBorder = $en.BorderRatio; DisabledBorder = $dis.BorderRatio; EnabledDetail = $en.WorstText; DisabledDetail = $dis.WorstText }
        }
        return $rows
    }

    function Get-VerticalOverflow {
        # Panels whose content is taller than the space their parent gives them, so the
        # bottom lines are cut off. Wrapped text grows down, and Get-ClippedText does not see it.
        param($Window, [string[]]$Names)
        $rows = @()
        foreach ($n in $Names) {
            $e = $Window.FindName($n)
            if (-not $e -or -not (Test-VisibleInTree $e) -or $e.ActualWidth -le 0) { continue }
            $parent = [System.Windows.Media.VisualTreeHelper]::GetParent($e)
            if ($parent -isnot [System.Windows.FrameworkElement]) { continue }
            $available = $parent.ActualHeight - $e.Margin.Top - $e.Margin.Bottom
            # Measure with unlimited height at the real width: the result is the height the content needs.
            $e.Measure([System.Windows.Size]::new($e.ActualWidth + $e.Margin.Left + $e.Margin.Right, [double]::PositiveInfinity))
            $needed = $e.DesiredSize.Height - $e.Margin.Top - $e.Margin.Bottom
            $e.InvalidateMeasure(); Sync-Layout $Window
            if ($needed -gt $available + 1) { $rows += [PSCustomObject]@{ Name = $n; Needed = [math]::Round($needed, 1); Available = [math]::Round($available, 1) } }
        }
        return $rows
    }

    function Get-PropertyKeyOf {
        # A read-only dependency property has a key that is not public (IsMouseOver, IsPressed, IsHighlighted).
        # The test sets the property through the key, so that the real triggers of the template run.
        param([type]$Type, [string]$Name)
        $flags = [System.Reflection.BindingFlags]'Static, Public, NonPublic, DeclaredOnly'
        $t = $Type
        while ($t) {
            $f = $t.GetField($Name, $flags)
            if ($f) { return $f.GetValue($null) }
            $t = $t.BaseType
        }
        return $null
    }

    function Get-SelectedItemContrast {
        # One row per selected data grid row and list item in the visible tree: the text contrast on its
        # backdrop, and whether the backdrop is the theme highlight (white text on blue).
        param($Window)
        $hl = $Window.TryFindResource('MahApps.Brushes.Highlight')
        $hlColor = if ($hl -is [System.Windows.Media.SolidColorBrush]) { $hl.Color } else { $null }
        $rows = @()
        foreach ($e in (Get-VisualDescendants $Window)) {
            $isItem = ($e -is [System.Windows.Controls.DataGridRow]) -or ($e -is [System.Windows.Controls.ListBoxItem]) -or ($e -is [System.Windows.Controls.TreeViewItem])
            if (-not $isItem -or -not $e.IsSelected -or -not (Test-VisibleInTree $e) -or $e.ActualWidth -le 0) { continue }
            $c = Get-ControlColors $e $Window
            $own = Get-SolidColor $e.Background
            $rows += [PSCustomObject]@{
                Type = $e.GetType().Name; TextRatio = $c.TextRatio; Backdrop = $c.Backdrop; Detail = $c.WorstText
                IsHighlight = [bool]($hlColor -and $own -and $own.Color -eq $hlColor)
            }
        }
        return $rows
    }

    function Get-ComboItemContrast {
        # Opens each visible combo box and measures the selected item and a highlighted item (the highlight is set
        # through the key of the read-only property, so that the trigger of the item style runs).
        param($Window)
        $keyHighlight = Get-PropertyKeyOf ([System.Windows.Controls.ComboBoxItem]) 'IsHighlightedPropertyKey'
        $hl = $Window.TryFindResource('MahApps.Brushes.Highlight')
        $hlColor = if ($hl -is [System.Windows.Media.SolidColorBrush]) { $hl.Color } else { $null }
        $rows = @()
        foreach ($cb in @(Get-VisualDescendants $Window | Where-Object { $_ -is [System.Windows.Controls.ComboBox] -and $_.Name -and (Test-VisibleInTree $_) -and $_.ActualWidth -gt 0 })) {
            $cb.IsDropDownOpen = $true
            Wait-Layout $Window 3
            try {
                for ($i = 0; $i -lt $cb.Items.Count; $i++) {
                    $item = $cb.ItemContainerGenerator.ContainerFromIndex($i)
                    if (-not $item) { continue }
                    if ($item.IsSelected) {
                        $c = Get-ControlColors $item $Window
                        $own = Get-SolidColor $item.Background
                        $rows += [PSCustomObject]@{ Name = $cb.Name; State = 'selected'; Applied = $true; TextRatio = $c.TextRatio; Detail = $c.WorstText; IsHighlight = [bool]($hlColor -and $own -and $own.Color -eq $hlColor) }
                    }
                    elseif ($keyHighlight) {
                        $item.SetValue($keyHighlight, $true)
                        Wait-Layout $Window 2
                        $c = Get-ControlColors $item $Window
                        $own = Get-SolidColor $item.Background
                        $rows += [PSCustomObject]@{ Name = $cb.Name; State = 'highlighted'; Applied = [bool]$item.GetValue([System.Windows.Controls.ComboBoxItem]::IsHighlightedProperty); TextRatio = $c.TextRatio; Detail = $c.WorstText; IsHighlight = [bool]($hlColor -and $own -and $own.Color -eq $hlColor) }
                        $item.ClearValue($keyHighlight)
                        break
                    }
                    else { $rows += [PSCustomObject]@{ Name = $cb.Name; State = 'highlighted'; Applied = $false; TextRatio = $null; Detail = 'no key'; IsHighlight = $false } }
                }
            }
            finally { $cb.IsDropDownOpen = $false; Wait-Layout $Window 2 }
        }
        return $rows
    }

    function Get-ButtonStateColors {
        # Text and border ratios of the parts of the button template (Bd and its content presenter) in the state that is now set.
        param($Button, $Window, $Outside)
        $bd = $Button.Template.FindName('Bd', $Button)
        $cp = $Button.Template.FindName('Cp', $Button)
        # The templates of SuiteCommon do not name the content presenter: take the first one under Bd.
        if (-not $cp -and $bd) { $cp = Get-VisualDescendants $bd | Where-Object { $_ -is [System.Windows.Controls.ContentPresenter] } | Select-Object -First 1 }
        if (-not $bd -or -not $cp) { return $null }
        $fillBrush = Get-SolidColor $bd.Background
        $fill = if ($fillBrush -and ($fillBrush.Color.A * $fillBrush.Opacity) -gt 0) { Merge-Color $fillBrush.Color $fillBrush.Opacity $Outside } else { $Outside }
        $textBrush = Get-SolidColor ([System.Windows.Documents.TextElement]::GetForeground($cp))
        $text = if ($textBrush) { Merge-Color $textBrush.Color $textBrush.Opacity $fill } else { $null }
        $borderBrush = Get-SolidColor $bd.BorderBrush
        $border = if ($borderBrush) { Merge-Color $borderBrush.Color $borderBrush.Opacity $Outside } else { $null }
        return [PSCustomObject]@{
            Text = if ($text) { [math]::Round((Get-ContrastRatio $text $fill), 2) } else { $null }
            Border = if ($border) { [math]::Round((Get-ContrastRatio $border $Outside), 2) } else { $null }
            BorderColor = if ($border) { $border.ToString() } else { '' }
        }
    }

    function Get-ButtonStateContrast {
        # Probes the hover, keyboard focus and pressed state of every visible enabled named button. The states are set
        # through the keys of the read-only properties (IsMouseOver, IsKeyboardFocused, IsPressed), so that the real
        # triggers of the button template run. Each row holds the ratios of the state and whether the state was applied.
        param($Window)
        $keyOver = Get-PropertyKeyOf ([System.Windows.UIElement]) 'IsMouseOverPropertyKey'
        $keyFocus = Get-PropertyKeyOf ([System.Windows.UIElement]) 'IsKeyboardFocusedPropertyKey'
        $keyPressed = Get-PropertyKeyOf ([System.Windows.Controls.Primitives.ButtonBase]) 'IsPressedPropertyKey'
        $winBg = (Get-SolidColor $Window.Background)
        $under = if ($winBg) { Merge-Color $winBg.Color $winBg.Opacity ([System.Windows.Media.Colors]::Black) } else { [System.Windows.Media.Colors]::White }
        $rows = @()
        $buttons = @(Get-VisualDescendants $Window | Where-Object { $_ -is [System.Windows.Controls.Button] -and $_.Name -and $_.Name -notlike 'PART_*' -and $_.IsEnabled -and (Test-VisibleInTree $_) -and $_.ActualWidth -gt 0 })
        foreach ($b in $buttons) {
            $outside = Get-BackdropColor $b $under $Window
            $idle = Get-ButtonStateColors $b $Window $outside
            $row = [ordered]@{ Name = $b.Name; Parts = [bool]$idle; Keys = [bool]($keyOver -and $keyFocus -and $keyPressed); IdleText = $null; IdleBorder = $null; HoverApplied = $false; HoverText = $null; HoverBorder = $null; HoverBorderColor = ''; FocusApplied = $false; FocusBorder = $null; PressedApplied = $false; PressedText = $null }
            if ($idle) { $row.IdleText = $idle.Text; $row.IdleBorder = $idle.Border }
            if ($idle -and $keyOver -and $keyFocus -and $keyPressed) {
                try {
                    $b.SetValue($keyOver, $true); Wait-Layout $Window 2
                    $row.HoverApplied = [bool]$b.GetValue([System.Windows.UIElement]::IsMouseOverProperty)
                    $s = Get-ButtonStateColors $b $Window $outside
                    $row.HoverText = $s.Text; $row.HoverBorder = $s.Border; $row.HoverBorderColor = $s.BorderColor
                    $b.SetValue($keyFocus, $true); Wait-Layout $Window 2
                    $row.FocusApplied = [bool]$b.GetValue([System.Windows.UIElement]::IsKeyboardFocusedProperty)
                    $s = Get-ButtonStateColors $b $Window $outside
                    $row.FocusBorder = $s.Border
                    $b.ClearValue($keyFocus)
                    $b.SetValue($keyPressed, $true); Wait-Layout $Window 2
                    $row.PressedApplied = [bool]$b.GetValue([System.Windows.Controls.Primitives.ButtonBase]::IsPressedProperty)
                    $s = Get-ButtonStateColors $b $Window $outside
                    $row.PressedText = $s.Text
                }
                finally {
                    $b.ClearValue($keyPressed); $b.ClearValue($keyFocus); $b.ClearValue($keyOver)
                    Wait-Layout $Window 2
                }
            }
            $rows += [PSCustomObject]$row
        }
        return $rows
    }
}
