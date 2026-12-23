#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Every window test opens the main window with the real checks. Open-TestWindow loads them with the code of the start script
# (Initialize-TestMainWindow), so a window test never measures an empty Checks list or a matrix with no check columns.
BeforeDiscovery {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    $script:ThemeCase = @(@{ Dark = $true; Theme = 'dark' }, @{ Dark = $false; Theme = 'light' })
}

BeforeAll {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    $script:Root = Split-Path -Parent $PSScriptRoot
    $defs = @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'Checks') -File | Where-Object { $_.Extension -in '.psd1', '.ps1' -and $_.Name -notlike '*.Tests.ps1' })
    $psd1Base = @($defs | Where-Object { $_.Extension -eq '.psd1' } | ForEach-Object { $_.BaseName.ToLowerInvariant() })
    $script:CheckFile = @($defs | Where-Object { $_.Extension -eq '.psd1' -or $_.Name -like '*.check.ps1' -or $psd1Base -notcontains $_.BaseName.ToLowerInvariant() })
}

AfterAll { if ($script:WindowGuard.Allowed) { Close-WpfSession } }

Describe 'The window of a window test <Theme>' -ForEach $script:ThemeCase -Skip:(-not $script:WindowGuard.Allowed) {
    BeforeAll {
        $script:Opened = Invoke-WpfSta -Arguments @{ Dark = $Dark } -Script {
            $w = Open-TestWindow -XamlPath (Join-Path $Root 'MainWindow.xaml') -Dark $Arguments.Dark
            try {
                $list = $w.FindName('lstChecks'); $grid = $w.FindName('gridMatrix')
                $first = @(Get-VisualDescendants $list | Where-Object { $_ -is [System.Windows.Controls.TextBlock] -and $_.Text } | Select-Object -First 1)
                [pscustomobject]@{
                    Items       = $list.Items.Count
                    Ticked      = @((Get-Variable -Scope Global -Name tblCheck -ValueOnly).Rows | Where-Object { [bool]$_['Selected'] }).Count
                    FirstText   = $(if ($first.Count) { $first[0].Text } else { '' })
                    Headers     = @($grid.Columns | ForEach-Object { [string]$_.Header })
                    MatrixRows  = $grid.Items.Count
                    Frozen      = $grid.FrozenColumnCount
                    FrozenWidth = @($grid.Columns | Select-Object -First 2 | ForEach-Object { $_.ActualWidth } | Measure-Object -Sum).Sum
                    Viewport    = @(Get-VisualDescendants $grid | Where-Object { $_ -is [System.Windows.Controls.ScrollViewer] } | ForEach-Object { $_.ViewportWidth } | Select-Object -First 1)[0]
                    Enabled     = @('btnScan', 'btnChecksAll', 'btnChecksNone', 'btnChecksReload', 'rbLocal') | Where-Object { $w.FindName($_).IsEnabled }
                    Disabled    = @('btnCancelWork') | Where-Object { -not $w.FindName($_).IsEnabled }
                    ExtentWidth = @(Get-VisualDescendants $grid | Where-Object { $_ -is [System.Windows.Controls.ScrollViewer] } | ForEach-Object { $_.ExtentWidth } | Select-Object -First 1)[0]
                }
            }
            finally { $w.Close() }
        }
    }

    It 'lists one item for each check file, with a name' {
        $script:Opened.Items | Should -BeGreaterThan 0
        $script:Opened.Items | Should -Be $script:CheckFile.Count
        $script:Opened.FirstText | Should -Not -BeNullOrEmpty
    }

    It 'has all the checks ticked' {
        $script:Opened.Ticked | Should -Be $script:Opened.Items
    }

    It 'has the matrix columns Repair, Computer and one for each check, and no Result column' {
        $script:Opened.Headers.Count | Should -Be ($script:Opened.Items + 2)
        $script:Opened.Headers[0] | Should -Be 'Repair'
        $script:Opened.Headers[1] | Should -Be 'Computer'
        $script:Opened.Headers | Should -Not -Contain 'Result'
    }

    It 'keeps the Repair and Computer columns in view while the check columns scroll sideways' {
        # One column for each of the 27 checks is wider than the grid, so the matrix scrolls sideways (the proof of concept window does the same).
        $script:Opened.Frozen | Should -BeGreaterOrEqual 2
        $script:Opened.ExtentWidth | Should -BeGreaterThan 0
        $script:Opened.FrozenWidth | Should -BeLessThan $script:Opened.Viewport -Because 'the frozen columns must leave room for the check columns'
    }

    It 'has the idle controls enabled, so that the contrast tests that skip disabled text still measure them' {
        @($script:Opened.Enabled).Count | Should -Be 5
        @($script:Opened.Disabled).Count | Should -Be 1
    }

    It 'has sample computers in the matrix' {
        $script:Opened.MatrixRows | Should -BeGreaterThan 0
    }
}

Describe 'The window tests keep the checks' {
    It 'loads the start script code in Open-TestWindow before the window is shown' {
        $text = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'WindowHarness.ps1') -Raw
        $text | Should -Match "(?s)Initialize-TestMainWindow -Window \`$w.{0,40}\`$w\.Show\(\)"
        $text | Should -Match 'Initialize-CheckList'
        $text | Should -Match "(?s)if \(\`$items -lt 1\) \{ throw"
    }

    It 'has no test that gives the Checks list or the matrix its own rows' {
        $bad = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File |
                Where-Object { $_.Name -notin 'WindowHarness.ps1', 'WindowChecks.Window.Tests.ps1', 'StartProbe.ps1', 'ComponentSource.Tests.ps1' -and $_.Name -notlike 'StartScript*' } |
                Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -match '\.ItemsSource\s*=' } |
                ForEach-Object { $_.Name })
        $bad | Should -BeNullOrEmpty -Because ('these files set ItemsSource of a main window grid: ' + ($bad -join ', '))
    }
}
