# Headless window harness for the Client Health tests.
#
# A WPF window needs an STA thread. Invoke-WpfSta runs a script block on one,
# and the script block returns plain data (never a WPF object), because a WPF
# object cannot cross to the Pester thread. The windows are shown off screen at
# -32000 so layout, templates and triggers run for real.
#
# One STA runspace serves a whole Pester run, all window test files together. A
# runspace per call hangs: the theme manager keeps handlers of closed windows from
# earlier threads, and the next theme change waits on their dead dispatchers.
# Close-WpfSession does nothing unless -Force.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The STA runspace hands state to WPF event handlers and theme getters through global variables.')]
param()

$script:HarnessRoot = Split-Path -Parent $PSScriptRoot
. "$PSScriptRoot\WindowMeasure.ps1"

if (-not (Test-Path variable:global:HarnessSession)) { $global:HarnessSession = $null }

# The design size of the main window: the work area of a maximized window in this session (a 1080p screen at 100 percent
# scaling gives 1920x1032). The tests read it here and hardcode no pixel size except the 1024x720 minimum-size case.
function Get-DesignSize {
    Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
    $wa = [System.Windows.SystemParameters]::WorkArea
    # A session with a work area as small as the 1024x720 case (a CI runner) gets a floor of 1280x800, so that the two cases differ.
    $w = [Math]::Max(1280, [int]$wa.Width); $h = [Math]::Max(800, [int]$wa.Height)
    [pscustomobject]@{ W = $w; H = $h; Key = ('{0}x{1}' -f $w, $h) }
}

# Window tests open real windows, so they run only with the opt-in SUITE_ALLOW_WINDOW_TESTS=1
# (CI sets it; for a lab run the operator sets it before running the tests). Every window test file
# calls this in BeforeDiscovery and skips its window tests when Allowed is false.
function Test-WindowTestsAllowed {
    [CmdletBinding()]
    param(
        [string]$OptIn = $env:SUITE_ALLOW_WINDOW_TESTS
    )
    if ($OptIn -ne '1') { return [pscustomobject]@{ Allowed = $false; Reason = 'SUITE_ALLOW_WINDOW_TESTS is not 1' } }
    [pscustomobject]@{ Allowed = $true; Reason = '' }
}

# Script text that every STA runspace starts with: assemblies, SuiteCommon, and
# helper functions to open a themed window and measure it.
$script:HarnessBootstrap = {
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
    foreach ($dll in 'Microsoft.Xaml.Behaviors.dll', 'ControlzEx.dll', 'MahApps.Metro.dll') {
        [void][System.Reflection.Assembly]::LoadFrom((Join-Path $Root "Lib\$dll"))
    }
    Import-Module (Join-Path $Root 'Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking

    # The main window gets its checks and its matrix columns from the start script itself. The functions of the start script (Initialize-CheckList,
    # Update-Matrix, New-StatusColumn and the others) and its statements that build the two tables are read from start-clienthealth.ps1 and run
    # in this runspace, so a test window shows the same list and the same columns as the real window: one item for each check file, all ticked
    # as the start script ticks them, and one matrix column for each ticked check. A copy of that code in a test would drift from the script.
    function Initialize-TestMainWindow {
        param($Window)
        $startPath = Join-Path $Root 'start-clienthealth.ps1'
        $tokens = $null; $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($startPath, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) { throw ('start-clienthealth.ps1 does not parse: ' + $parseErrors[0].Message) }
        if (-not (Get-Module -Name 'ClientHealth')) { Import-Module -Name (Join-Path $Root 'Module\ClientHealth.psd1') -Global -DisableNameChecking }
        if (-not (Test-Path variable:global:HarnessStartFunction)) { $global:HarnessStartFunction = @{} }
        $global:window = $Window
        $global:CheckListLoading = $false
        $functionText = New-Object -TypeName 'System.Text.StringBuilder'
        $statementText = New-Object -TypeName 'System.Text.StringBuilder'
        foreach ($statement in $ast.EndBlock.Statements) {
            $text = $statement.Extent.Text
            if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                $known = $global:HarnessStartFunction.ContainsKey($statement.Name)
                if ((-not $known) -and (Get-Command -Name $statement.Name -ErrorAction SilentlyContinue)) { throw ('The start script function {0} has the name of a command that exists already. The test window cannot load it.' -f $statement.Name) }
                $global:HarnessStartFunction[$statement.Name] = $true
                [void]$functionText.AppendLine(($text -replace '^function\s+', 'function global:'))
                continue
            }
            $isData = ($text -match '^(\[void\])?\$tbl(Check|Matrix)\b') -or ($text -match '^\$(lstChecks|gridMatrix)\.ItemsSource\b') -or
                ($text -match '^\$script:(AllCheck|RunCheckId|Latest|ResultList|ResultNotices|IsBusy|StatusCellStyle|BulkTick|ActionsEnabled|Credential|BgState|CellText|TargetKinds)\b') -or
                ($text -match '^\$\w+\s*=\s*\$window\.FindName\(')
            if ($isData) { [void]$statementText.AppendLine(([regex]::Replace($text, '^\$(?!global:|script:)(\w+)(\s*=)', '$global:$1$2'))) }
        }
        $code = (($functionText.ToString() + [Environment]::NewLine + $statementText.ToString()) -replace '\$script:', '$global:')
        . ([scriptblock]::Create($code))
        # A variable that the code on the path of Initialize-CheckList reads and that nothing assigns (the whitelist of statements above missed a new
        # top-level variable) stops the test. The path is every loaded function that Initialize-CheckList and Update-Matrix call, directly or not.
        $loaded = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$null)
        $functions = @{}
        foreach ($f in $loaded.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { $functions[($f.Name -replace '^global:', '')] = $f }
        $path = New-Object -TypeName 'System.Collections.Generic.HashSet[string]'
        $queue = New-Object -TypeName 'System.Collections.Generic.Queue[string]'
        $queue.Enqueue('Initialize-CheckList'); $queue.Enqueue('Update-Matrix')
        while ($queue.Count -gt 0) {
            $name = $queue.Dequeue()
            if (-not $functions.ContainsKey($name) -or -not $path.Add($name)) { continue }
            foreach ($c in $functions[$name].FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) { $queue.Enqueue([string]$c.GetCommandName()) }
        }
        $assigned = @($loaded.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { $_.Left.VariablePath.UserPath })
        $used = @(foreach ($name in $path) {
                $functions[$name].FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.IsGlobal }, $true) |
                    ForEach-Object { $_.VariablePath.UserPath -replace '^global:', '' }
            })
        $unset = @($used | Select-Object -Unique | Where-Object { ($assigned -notcontains $_) -and ($assigned -notcontains ('global:' + $_)) -and -not (Test-Path ('variable:global:' + $_)) })
        if ($unset.Count -gt 0) { throw ('The start script code reads variables that the test window does not set: ' + ($unset -join ', ')) }
        # The start script reads the Checks folder, ticks the default checks and builds the matrix columns for the ticked checks.
        Initialize-CheckList
        # Every check is ticked, so that every column is on screen and measured (the start script leaves the on-demand check unticked).
        $global:CheckListLoading = $true
        try { foreach ($row in $global:tblCheck.Rows) { $row['Selected'] = $true } }
        finally { $global:CheckListLoading = $false }
        Update-Matrix -KeepSelection
        # Sample computers under those columns, so the cells show real text in every result color.
        Set-TestMatrixRow -Row @(
            [pscustomobject]@{ Selected = $true; CanRepair = $true; Computer = 'computer-a'; Worst = 'Fail' }
            [pscustomobject]@{ Selected = $false; CanRepair = $false; Computer = 'computer-b'; Worst = 'Pass'; Cell = 'Pass' }
        )
        $items = $Window.FindName('lstChecks').Items.Count
        # The check files the way Get-ClientHealthCheck counts them: .psd1 definitions and .ps1 scripts (not *.Tests.ps1), where a .psd1 with the same name as a script describes that script.
        $defs = @(Get-ChildItem -LiteralPath (Join-Path $Root 'Checks') -File | Where-Object { $_.Extension -in '.psd1', '.ps1' -and $_.Name -notlike '*.Tests.ps1' })
        $psd1Base = @($defs | Where-Object { $_.Extension -eq '.psd1' } | ForEach-Object { $_.BaseName.ToLowerInvariant() })
        $files = @($defs | Where-Object { $_.Extension -eq '.psd1' -or $_.Name -like '*.check.ps1' -or $psd1Base -notcontains $_.BaseName.ToLowerInvariant() }).Count
        if ($items -lt 1) { throw 'The main window opened with no checks in the Checks list. A window test needs the real checks.' }
        if ($items -ne $files) { throw ('The Checks list holds {0} items, and the Checks folder holds {1} check files.' -f $items, $files) }
        $ticked = @($global:tblCheck.Rows | Where-Object { [bool]$_['Selected'] }).Count
        if ($ticked -ne $items) { throw ('{0} of {1} checks are ticked. A window test ticks all of them.' -f $ticked, $items) }
        $columns = $Window.FindName('gridMatrix').Columns.Count
        if ($columns -ne ($ticked + 3)) { throw ('The matrix has {0} columns for {1} ticked checks. It needs {2}.' -f $columns, $ticked, ($ticked + 3)) }
    }

    # Puts sample computers into the matrix table of the main window. A row has Selected, CanRepair, Computer, Worst and an optional Cell
    # (the text of every check cell; without it the cells run through the seven result texts of the window).
    function Set-TestMatrixRow {
        param([object[]]$Row)
        $table = $global:tblMatrix
        $grid = $global:gridMatrix
        $grid.ItemsSource = $null
        $table.DefaultView.RowFilter = ''
        $table.Rows.Clear()
        $cycle = @('Pass', 'Fail', 'Restart', 'Error', 'Offline', 'Not run', 'On demand')
        $count = @($table.Columns | Where-Object { $_.ColumnName -match '^C\d+$' }).Count
        $k = 0
        foreach ($r in $Row) {
            $new = $table.NewRow()
            $new['Selected'] = [bool]$r.Selected
            $new['CanRepair'] = [bool]$r.CanRepair
            $new['HasFinding'] = ([string]$r.Worst -ne 'Pass')
            $new['Computer'] = [string]$r.Computer
            $new['Worst'] = [string]$r.Worst
            $new['Search'] = [string]$r.Computer
            for ($i = 0; $i -lt $count; $i++) {
                $text = if ($r.PSObject.Properties['Cell'] -and $r.Cell) { [string]$r.Cell } else { $cycle[($i + $k) % $cycle.Count] }
                $new[('C{0}' -f $i)] = $text
                $new[('T{0}' -f $i)] = ('{0}: finding text of the check.' -f $text)
            }
            $table.Rows.Add($new)
            $k++
        }
        $grid.ItemsSource = $table.DefaultView
    }

    function Open-TestWindow {
        param([string]$XamlPath, [bool]$Dark = $true, [double]$Width = 0, [double]$Height = 0, [string]$XamlText)
        [xml]$xaml = if ($XamlText) { $XamlText } else { [System.IO.File]::ReadAllText($XamlPath) }
        $reader = New-Object System.Xml.XmlNodeReader $xaml
        $w = [System.Windows.Markup.XamlReader]::Load($reader)
        $w.WindowStartupLocation = 'Manual'
        # SUITE_VISIBLE_WINDOWS=1 (the visible lab run in the interactive lab session) shows the window on the desktop.
        $visible = ($env:SUITE_VISIBLE_WINDOWS -eq '1')
        $w.Left = $(if ($visible) { 0 } else { -32000 }); $w.Top = $(if ($visible) { 0 } else { -32000 })
        $w.ShowInTaskbar = $visible
        if ($Width -le 0 -or $Height -le 0) { $wa = [System.Windows.SystemParameters]::WorkArea; $Width = [Math]::Max(1280, [int]$wa.Width); $Height = [Math]::Max(800, [int]$wa.Height) }
        $w.Width = $Width; $w.Height = $Height
        [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($w, $(if ($Dark) { 'Dark.Steel' } else { 'Light.Blue' }))
        # The main window gets the real checks and the matrix columns before it is shown. A window with no checks fails here.
        if ($w.FindName('lstChecks') -and $w.FindName('gridMatrix')) { Initialize-TestMainWindow -Window $w }
        $w.Show()
        Sync-Layout $w
        # MetroWindow fades its root grid in; measure after the fade ends.
        $root = Get-VisualDescendants $w | Where-Object { $_ -is [System.Windows.FrameworkElement] -and $_.Name -eq 'RootGrid' } | Select-Object -First 1
        for ($i = 0; $root -and $i -lt 100 -and $root.Opacity -lt 0.999; $i++) { Start-Sleep -Milliseconds 50; Sync-Layout $w }
        if ($visible) { Start-Sleep -Milliseconds 600 }
        return $w
    }

    # The SuiteCommon palette entries that the window overrides: every resource of the window
    # whose key starts with 'SuiteTheme.'. The start script reads them the same way.
    function Get-SuiteBrushOverride {
        param($Window)
        $brushes = @{}
        foreach ($key in @($Window.Resources.Keys)) {
            if ($key -is [string] -and $key.StartsWith('SuiteTheme.')) { $brushes[$key.Substring(11)] = $Window.Resources[$key] }
        }
        return $brushes
    }

    # Applies the theme the way the shell does at start-up and on a toggle:
    # SuiteCommon palette, sidebar buttons, options button, log label, title bar.
    function Initialize-ShellTheme {
        param($Window, [bool]$Dark, [object[]]$Views, [string]$OptionsButtonName, [string]$LogLabelName, [string]$ActiveView)
        $global:HarnessDark = $Dark
        $global:HarnessActiveView = $ActiveView
        # Each view definition has a Name (the active view name) and a Button (the x:Name of its sidebar button).
        $viewButtons = @(foreach ($v in $Views) { if ($v.Button) { @{ Name = $v.Name; Button = $Window.FindName($v.Button) } } })
        Initialize-SuiteTheme -Window $Window -IsDarkGetter { [bool]$global:HarnessDark } -ActiveViewGetter { $global:HarnessActiveView } `
            -ViewButtons $viewButtons -OptionsButton $(if ($OptionsButtonName) { $Window.FindName($OptionsButtonName) }) `
            -LogLabel $(if ($LogLabelName) { $Window.FindName($LogLabelName) }) -Brushes (Get-SuiteBrushOverride $Window)
        Update-SidebarButtonTheme
        Update-TitleBarBrushes
        Wait-Layout $Window
    }

    # Several layout passes with short pauses, so templates and animations of a newly shown
    # or newly enabled control have run before it is measured.
    function Wait-Layout {
        param($Window, [int]$Passes = 4)
        for ($i = 0; $i -lt $Passes; $i++) { Sync-Layout $Window; Start-Sleep -Milliseconds 40 }
        Sync-Layout $Window
    }

    function Sync-Layout {
        param($Window)
        $Window.UpdateLayout()
        $Window.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    }

    function Get-VisualDescendants {
        param([System.Windows.DependencyObject]$Root)
        $stack = New-Object System.Collections.Generic.Stack[System.Windows.DependencyObject]
        $stack.Push($Root)
        while ($stack.Count -gt 0) {
            $n = $stack.Pop()
            $n
            $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($n)
            for ($i = $count - 1; $i -ge 0; $i--) { $stack.Push([System.Windows.Media.VisualTreeHelper]::GetChild($n, $i)) }
        }
    }

    function Test-VisibleInTree {
        param([System.Windows.UIElement]$Element)
        $d = $Element -as [System.Windows.DependencyObject]
        while ($d) {
            if ($d -is [System.Windows.UIElement] -and $d.Visibility -ne 'Visible') { return $false }
            $d = [System.Windows.Media.VisualTreeHelper]::GetParent($d)
        }
        return $true
    }
}

function Get-WpfSession {
    if ($global:HarnessSession -and $global:HarnessSession.RunspaceStateInfo.State -eq 'Opened') { return $global:HarnessSession }
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Root', $script:HarnessRoot)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($script:HarnessBootstrap.ToString(), $false)
    [void]$ps.AddScript($script:MeasureFunctions.ToString(), $false)
    try {
        [void]$ps.Invoke()
        if ($ps.HadErrors) { throw (($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join "`n") }
    }
    catch {
        $ps.Dispose()
        $rs.Dispose()
        throw
    }
    $ps.Dispose()
    $global:HarnessSession = $rs
    return $rs
}

# The session is shared by every window test file of one Pester run (a new session after a closed one hangs on the theme
# manager handlers of the closed windows), so a plain call keeps it open. -Force closes it.
function Close-WpfSession {
    param([switch]$Force)
    if ($Force -and $global:HarnessSession) { $global:HarnessSession.Dispose(); $global:HarnessSession = $null }
}

function Invoke-WpfSta {
    param(
        [Parameter(Mandatory)][scriptblock]$Script,
        [hashtable]$Arguments = @{}
    )
    $rs = Get-WpfSession
    $rs.SessionStateProxy.SetVariable('Arguments', $Arguments)
    $ps = [powershell]::Create()
    try {
        $ps.Runspace = $rs
        [void]$ps.AddScript($Script.ToString(), $false)
        $out = @($ps.Invoke())
        if ($ps.HadErrors -and $ps.Streams.Error.Count -gt 0) {
            throw (($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join "`n")
        }
        return $out
    }
    finally {
        $ps.Dispose()
        # Close every window the call left open (a failed test must not leave a window on the lab desktop).
        $ps2 = [powershell]::Create()
        try {
            $ps2.Runspace = $rs
            [void]$ps2.AddScript('if (Get-Command Close-SuiteOpenWindow -ErrorAction SilentlyContinue) { [void](Close-SuiteOpenWindow) }', $false)
            [void]$ps2.Invoke()
        }
        catch { $null = $_ }
        finally { $ps2.Dispose() }
    }
}
