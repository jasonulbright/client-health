# App-specific names for Window.Tests.ps1 and Show-ContrastViolations.ps1.
# The main window has two view containers. The shell shows one container at a time
# (Set-ActiveView). Each view lists the container, its sidebar button and the active
# view name the theme uses.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The STA runspace hands state to WPF event handlers and theme getters through global variables.')]
param()
$script:AppConfig = @{
    Title         = 'Client Health'
    Shell         = 'start-clienthealth.ps1'
    Xaml          = 'MainWindow.xaml'
    OptionsButton = 'btnOptions'
    LogLabel      = 'lblLogOutput'
    Views         = @(
        @{ Name = 'Computers'; Container = 'viewComputers'; Button = 'btnViewComputers' }
        @{ Name = 'Checks';    Container = 'viewChecks';    Button = 'btnViewChecks' }
    )
    # The panes of the Options dialog, in the order of its category buttons.
    DialogPanes   = @('paneConnection', 'paneAbout')
}

# Rows of the shape that the shell puts in the grids (a row of the matrix table and a row of the checks table), so the grids show real
# cell text. The check columns of the matrix are added by the shell at run time, so only the fixed columns have sample rows here.
$script:SampleRows = @{
    gridMatrix = @(
        [PSCustomObject]@{ Selected = $true; CanRepair = $true; Computer = 'computer-a'; Worst = 'Fail' }
        [PSCustomObject]@{ Selected = $false; CanRepair = $false; Computer = 'computer-b'; Worst = 'Pass' }
    )
    gridChecks = @(
        [PSCustomObject]@{ Selected = $true; Name = 'ConfigMgr Client'; Description = 'The client service runs and the client is installed.'; Repair = 'Start the service, or install the client again.' }
        [PSCustomObject]@{ Selected = $false; Name = 'Windows Update Reset'; Description = 'The Windows Update components work. On Demand: not ticked by default.'; Repair = 'Reset the Windows Update components.' }
    )
}

# Runs in the STA runspace. Opens the main window and measures every view in one theme and size.
# Arguments: Config, Dark, W, H, Rows.
$script:MainMeasureScript = {
    $cfg = $Arguments.Config
    $w = Open-TestWindow -XamlPath (Join-Path $Root $cfg.Xaml) -Dark $Arguments.Dark -Width $Arguments.W -Height $Arguments.H
    try {
    foreach ($grid in $Arguments.Rows.Keys) {
        $g = $w.FindName($grid)
        $g.ItemsSource = @($Arguments.Rows[$grid])
        # The first row is selected, so that the selected state (white text on the highlight) is measured too.
        if (@($Arguments.Rows[$grid]).Count -gt 0) { $g.SelectedIndex = 0 }
    }
    # The target box gets its items, as the shell gives them at start, so the items of the box are measured too.
    $w.FindName('cmbTarget').ItemsSource = @('This Computer', 'Computer Names', 'List File', 'AD Group', 'OU')
    $w.FindName('cmbTarget').SelectedIndex = 0
    # Entered text, so the contrast of the input text is measured too.
    $w.FindName('txtTarget').Text = 'computer-a, computer-b'
    $w.FindName('txtServer').Text = 'dc01.example.test'
    $w.FindName('txtFilter').Text = 'computer'
    $w.FindName('txtDetail').Text = 'computer-a' + [Environment]::NewLine + 'ConfigMgr Client: Fail. The client service is stopped. Fix: Start the service.'
    $w.FindName('txtLog').Text = '09:00:00  Client Health ready.'
    $w.FindName('txtVersion').Text = 'v2026.11.07.0004'
    # Contrast is read only at the design size (the work area). Clipped text and off-screen controls are read at both sizes.
    $full = -not ($Arguments.W -eq 1024 -and $Arguments.H -eq 720)
    $out = @()
    foreach ($view in $cfg.Views) {
        foreach ($v in $cfg.Views) { $w.FindName($v.Container).Visibility = if ($v.Name -eq $view.Name) { 'Visible' } else { 'Collapsed' } }
        Initialize-ShellTheme -Window $w -Dark $Arguments.Dark -Views $cfg.Views `
            -OptionsButtonName $cfg.OptionsButton -LogLabelName $cfg.LogLabel -ActiveView $view.Name
        # An assignment keeps a single result an array. An if expression in the object below would unroll it.
        $selected = @(); $comboItems = @(); $buttonStates = @()
        if ($full) { $selected = @(Get-SelectedItemContrast $w); $comboItems = @(Get-ComboItemContrast $w); $buttonStates = @(Get-ButtonStateContrast $w) }
        $out += [PSCustomObject]@{
            View        = $view.Name
            Text        = if ($full) { @(Get-TextContrast $w) } else { @() }
            Clipped     = @(Get-ClippedText $w)
            Offscreen   = @(Get-OffscreenControls $w)
            Interactive = if ($full) { @(Get-InteractiveContrast $w) } else { @() }
            TitleBar    = if ($full) { Get-TitleBarContrast $w } else { $null }
            Selected    = $selected
            ComboItems  = $comboItems
            ButtonStates = $buttonStates
        }
    }
    , $out
    }
    finally { $w.Close() }
}

# Runs in the STA runspace. Opens the Options dialog from its XAML text at its declared and minimum
# size and measures every pane. The main window is opened first, because the dialog takes the theme
# context of the shell (Set-DialogTheme). Arguments: Config, Xaml, Dark.
$script:DialogMeasureScript = {
    $cfg = $Arguments.Config
    $main = Open-TestWindow -XamlPath (Join-Path $Root $cfg.Xaml) -Dark $Arguments.Dark -Width 1024 -Height 720
    try {
    Initialize-ShellTheme -Window $main -Dark $Arguments.Dark -Views $cfg.Views -OptionsButtonName $cfg.OptionsButton -LogLabelName $cfg.LogLabel -ActiveView $cfg.Views[0].Name
    [xml]$x = $Arguments.Xaml
    $probe = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    $sizes = @(, @($probe.Width, $probe.Height))
    if ($probe.MinWidth -gt 0 -and $probe.MinHeight -gt 0) { $sizes += , @($probe.MinWidth, $probe.MinHeight) }
    $probe = $null
    $panes = $cfg.DialogPanes
    $rows = foreach ($s in $sizes) {
        $w = Open-TestWindow -XamlText $Arguments.Xaml -Dark $Arguments.Dark -Width $s[0] -Height $s[1]
        try {
        # Entered text, so the contrast of the input text is measured too.
        $w.FindName('txtSiteCode').Text = 'ABC'
        $w.FindName('txtSmsProvider').Text = 'site.example.test'
        $w.FindName('txtAboutVersion').Text = 'Client Health v2026.12.15.0001'
        Set-DialogTheme -Dialog $w -IsDark $Arguments.Dark
        foreach ($pane in $panes) {
            foreach ($p in $panes) { $w.FindName($p).Visibility = if ($p -eq $pane) { 'Visible' } else { 'Collapsed' } }
            Wait-Layout $w
            [PSCustomObject]@{
                Pane = $pane; Size = ('{0}x{1}' -f $s[0], $s[1])
                Text = @(Get-TextContrast $w); Interactive = @(Get-InteractiveContrast $w)
                Clipped = @(Get-ClippedText $w); Offscreen = @(Get-OffscreenControls $w)
                Overflow = @(Get-VerticalOverflow $w $panes)
                ButtonStates = @(Get-ButtonStateContrast $w)
                TitleBar = Get-TitleBarContrast $w
            }
        }
        }
        finally { $w.Close() }
    }
    , @($rows)
    }
    finally { $main.Close() }
}

# Runs in the STA runspace. Opens the action confirmation from its XAML text, owned by the
# themed main window, fills the texts as the shell does, and measures it. Arguments: Config, Xaml, Dark.
$script:ActionDialogMeasureScript = {
    $cfg = $Arguments.Config
    $main = Open-TestWindow -XamlPath (Join-Path $Root $cfg.Xaml) -Dark $Arguments.Dark -Width 1024 -Height 720
    Initialize-ShellTheme -Window $main -Dark $Arguments.Dark -Views $cfg.Views -OptionsButtonName $cfg.OptionsButton -LogLabelName $cfg.LogLabel -ActiveView $cfg.Views[0].Name
    $w = Open-TestWindow -XamlText $Arguments.Xaml -Dark $Arguments.Dark -Width 560 -Height 300
    try {
    $w.FindName('txtComputerCount').Text = 'This action targets 1 computer: computer-a'
    $w.FindName('txtActionMessage').Text = 'Repair every finding on the ticked computers. The repair scripts change the computers.'
    Set-DialogTheme -Dialog $w -IsDark $Arguments.Dark
    Wait-Layout $w
    $out = [PSCustomObject]@{
        View = 'Action confirmation'
        Text = @(Get-TextContrast $w); Interactive = @(Get-InteractiveContrast $w)
        Clipped = @(Get-ClippedText $w); Offscreen = @(Get-OffscreenControls $w)
        ButtonStates = @(Get-ButtonStateContrast $w)
        TitleBar = Get-TitleBarContrast $w
    }
    $out
    }
    finally { $w.Close(); $main.Close() }
}

# Runs in the STA runspace. Opens the main window (and, for the Options case, the Options dialog
# owned by it), opens a SuiteCommon message box owned by that window, and reads the place and the
# title of both windows while the box is open. A timer on the dispatcher reads the box and closes it,
# because Show-ThemedMessage waits in ShowDialog. Arguments: Config, Xaml (dialog XAML or empty), Dark.
$script:MessageBoxMeasureScript = {
    $cfg = $Arguments.Config
    $main = Open-TestWindow -XamlPath (Join-Path $Root $cfg.Xaml) -Dark $Arguments.Dark -Width 1024 -Height 720
    Initialize-ShellTheme -Window $main -Dark $Arguments.Dark -Views $cfg.Views -OptionsButtonName $cfg.OptionsButton -LogLabelName $cfg.LogLabel -ActiveView $cfg.Views[0].Name
    # Put the owner on screen, where a person sees it, at its minimum size.
    $main.Left = 0; $main.Top = 0; $main.Width = $main.MinWidth; $main.Height = $main.MinHeight
    Wait-Layout $main
    $owner = $main
    $dialog = $null
    try {
    if ($Arguments.Xaml) {
        [xml]$x = $Arguments.Xaml
        $dialog = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
        $dialog.Owner = $main
        $dialog.ShowInTaskbar = $false
        Set-DialogTheme -Dialog $dialog -IsDark $Arguments.Dark
        $dialog.Show()
        Wait-Layout $dialog
        $owner = $dialog
    }
    $global:HarnessOwner = $owner
    $global:HarnessBox = $null
    $global:HarnessTicks = 0
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(100)
    $timer.Add_Tick({
            $global:HarnessTicks++
            # The owner also owns the glow windows of MahApps (one on each edge), so the box is found by its button.
            $box = @($global:HarnessOwner.OwnedWindows) | Where-Object { $_.IsLoaded -and $_ -is [MahApps.Metro.Controls.MetroWindow] -and $_.FindName('btnPrimary') } | Select-Object -First 1
            # Read the box some ticks after it loaded, so SizeToContent and the start location are applied.
            if ($box -and -not $global:HarnessBox -and $global:HarnessTicks -ge 10) {
                $o = $global:HarnessOwner
                $global:HarnessBox = [PSCustomObject]@{
                    OwnerTitle = $o.Title; BoxTitle = $box.Title
                    OwnerLeft = $o.Left; OwnerTop = $o.Top; OwnerWidth = $o.ActualWidth; OwnerHeight = $o.ActualHeight
                    BoxLeft = $box.Left; BoxTop = $box.Top; BoxWidth = $box.ActualWidth; BoxHeight = $box.ActualHeight
                }
                $box.Close()
            }
            elseif ($global:HarnessTicks -ge 100) { foreach ($b in @($global:HarnessOwner.OwnedWindows | Where-Object { $_ -is [MahApps.Metro.Controls.MetroWindow] })) { $b.Close() } }
        })
    $timer.Start()
    try { [void](Show-ThemedMessage -Owner $owner -Title 'Client Health' -Message 'The site code has three letters or digits. Enter it in Options.' -Icon Warn) }
    finally { $timer.Stop() }
    $global:HarnessBox
    }
    finally { if ($dialog) { $dialog.Close() }; $main.Close() }
}
