#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# The real start of start-clienthealth.ps1 (Q-256). The tests start the script in a child Windows PowerShell process (STA), let the window
# open through the real start-up code, and read the real controls: the Checks list, the panels, the theme switch and the matrix. They run
# on a lab computer in a desktop session (Run-VisibleProbe.ps1) and open real windows, so they need SUITE_ALLOW_WINDOW_TESTS=1.
#
# The guards that they hold:
#   - The Checks list is not empty after the start: it has one item for each file of the Checks folder.
#   - The text of the first check is readable (4.5:1) in both themes.
#   - The panels (Targets, Credential, Checks) and the list follow the theme at the start and after each switch, in both directions.
#   - The matrix has Repair, Computer, Result and one column for each ticked check as soon as the checks are loaded.
#   - After a scan on this computer each check column holds a result. Unticking a check removes its column. Reload Folder keeps the columns.

BeforeDiscovery {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    if (-not $script:WindowGuard.Allowed) { Write-Host ('Window tests skipped: {0}' -f $script:WindowGuard.Reason) }
}

BeforeAll {
    . "$PSScriptRoot\WindowHarness.ps1"
    . "$PSScriptRoot\StartProbe.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    $script:Root = Split-Path -Parent $PSScriptRoot
    function Get-Brightness([string]$Hex) {
        $h = $Hex.TrimStart('#'); if ($h.Length -eq 8) { $h = $h.Substring(2) }
        return ([Convert]::ToInt32($h.Substring(0, 2), 16) + [Convert]::ToInt32($h.Substring(2, 2), 16) + [Convert]::ToInt32($h.Substring(4, 2), 16)) / 3
    }
    $script:Extra = @'
$out = [ordered]@{}
$names = @($tblCheck.Rows | Where-Object { [bool]$_['Selected'] } | ForEach-Object { [string]$_['Name'] })
$first = $tblCheck.Rows | Where-Object { [bool]$_['Selected'] } | Select-Object -First 1
$firstName = [string]$first['Name']
$first['Selected'] = $false; Wait-Pump 400
$out.AfterUntick = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$first['Selected'] = $true; Wait-Pump 400
$out.AfterRetick = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$btnChecksNone.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))); Wait-Pump 400
$out.AfterNone = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$btnChecksAll.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))); Wait-Pump 400
$out.AfterAll = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$btnChecksReload.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))); Wait-Pump 600
$out.AfterReload = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$out.ItemsAfterReload = [int]$lstChecks.Items.Count
$out.FirstName = $firstName
$out.TickedBeforeScan = $names.Count
# A scan of this computer.
$rbLocal.IsChecked = $true
Invoke-Scan
$t = 0
while ($script:IsBusy -and $t -lt 1800) { Wait-Pump 200; $t++ }
Wait-Pump 800
$out.ScanSeconds = [int]($t / 5)
$out.Rows = [int]$tblMatrix.Rows.Count
$cells = @()
foreach ($col in @($tblMatrix.Columns | Where-Object { $_.ColumnName -match '^C\d+$' })) { $cells += [pscustomobject]@{ Column = $col.ColumnName; Value = $(if ($tblMatrix.Rows.Count -gt 0) { [string]$tblMatrix.Rows[0][$col.ColumnName] } else { '' }) } }
$out.Cells = $cells
$out.HeadersAfterScan = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$one = $tblCheck.Rows | Where-Object { [bool]$_['Selected'] } | Select-Object -First 1
$one['Selected'] = $false; Wait-Pump 500
$out.HeadersAfterScanUntick = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$out.RowsAfterScanUntick = [int]$tblMatrix.Rows.Count
[pscustomobject]$out
'@
    if ($script:WindowGuard.Allowed) {
        # The extra script goes to the file that the measure script reads.
        [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'StartProbe.extra.local.ps1'), $script:Extra, (New-Object System.Text.UTF8Encoding($true)))
        try {
            $script:Dark = Invoke-StartScriptProbe -Root $script:Root -MeasureScript $script:StartMeasureScript -Dark $true -TimeoutSeconds 420
        } finally { Remove-Item -LiteralPath (Join-Path $PSScriptRoot 'StartProbe.extra.local.ps1') -Force -ErrorAction SilentlyContinue }
        $script:Light = Invoke-StartScriptProbe -Root $script:Root -MeasureScript $script:StartMeasureScript -Dark $false
    }
}

Describe 'The real start of the main window' -Skip:(-not $script:WindowGuard.Allowed) -ForEach @(@{ Start = 'dark' }, @{ Start = 'light' }) {
    BeforeAll { $script:Run = if ($Start -eq 'dark') { $script:Dark } else { $script:Light } }

    It 'has a Checks folder with files, so that the list cannot be empty by design' {
        $script:Run.CheckFileCount | Should -BeGreaterThan 5
    }

    It 'lists one check for each file of the Checks folder at the start and after each theme switch (zero items fails)' {
        foreach ($s in $script:Run.Snapshots) {
            $s.ItemCount | Should -BeGreaterThan 0 -Because ('{0}: the Checks list is empty' -f $s.Tag)
            $s.ItemCount | Should -Be $script:Run.CheckFileCount -Because $s.Tag
            $s.ContainerCount | Should -Be 1 -Because ('{0}: the first check is drawn' -f $s.Tag)
        }
    }

    It 'draws the text of the first check with 4.5:1 contrast in both themes' {
        foreach ($s in $script:Run.Snapshots) {
            $s.FirstItemRatio | Should -BeGreaterOrEqual 4.5 -Because ('{0}: "{1}" {2} on {3}' -f $s.Tag, $s.FirstItemName, $s.FirstItemForeground, $s.FirstItemBackdrop)
        }
    }

    It 'follows the theme at the start and after each switch, in both directions' {
        $snap = @($script:Run.Snapshots)
        $snap.Count | Should -Be 3
        $expectDark = @(($Start -eq 'dark'), ($Start -ne 'dark'), ($Start -eq 'dark'))
        for ($i = 0; $i -lt 3; $i++) {
            $s = $snap[$i]
            $s.IsOn | Should -Be $expectDark[$i] -Because $s.Tag
            $s.ThemeLabel | Should -Be $(if ($expectDark[$i]) { 'Dark Theme' } else { 'Light Theme' }) -Because $s.Tag
            $window = Get-Brightness $s.WindowBackground
            $list = Get-Brightness $s.ListBackground
            if ($expectDark[$i]) { $window | Should -BeLessThan 80 -Because ('{0}: the window is dark' -f $s.Tag); $list | Should -BeLessThan 80 -Because ('{0}: the list is dark' -f $s.Tag) }
            else { $window | Should -BeGreaterThan 200 -Because ('{0}: the window is light' -f $s.Tag); $list | Should -BeGreaterThan 200 -Because ('{0}: the list is light' -f $s.Tag) }
            foreach ($p in $s.Panels) {
                $p.Ratio | Should -BeGreaterOrEqual 4.5 -Because ('{0}: panel {1} text {2} on {3}' -f $s.Tag, $p.Name, $p.Foreground, $p.Backdrop)
                $b = Get-Brightness $p.Backdrop
                if ($expectDark[$i]) { $b | Should -BeLessThan 80 -Because ('{0}: panel {1} is dark' -f $s.Tag, $p.Name) } else { $b | Should -BeGreaterThan 200 -Because ('{0}: panel {1} is light' -f $s.Tag, $p.Name) }
            }
        }
    }

    It 'shows Repair, Computer, one column for each ticked check, and Result as soon as the checks are loaded' {
        foreach ($s in $script:Run.Snapshots) {
            $h = @($s.MatrixHeaders)
            $h[0] | Should -Be 'Repair' -Because $s.Tag
            $h[1] | Should -Be 'Computer' -Because $s.Tag
            $h[$h.Count - 1] | Should -Be 'Result' -Because $s.Tag
            ($h.Count - 3) | Should -Be @($s.TickedChecks).Count -Because ('{0}: {1}' -f $s.Tag, ($h -join ', '))
            @($s.TickedChecks).Count | Should -BeGreaterThan 5 -Because $s.Tag
        }
    }
}

Describe 'The matrix follows the checks, and a scan fills it' -Skip:(-not $script:WindowGuard.Allowed) {
    BeforeAll { $script:X = $script:Dark.Extra }

    It 'removes the column of an unticked check and brings it back when it is ticked again' {
        @($script:X.AfterUntick).Count | Should -Be (@($script:X.AfterRetick).Count - 1)
        @($script:X.AfterRetick).Count | Should -Be ($script:X.TickedBeforeScan + 3)
    }

    It 'has no check column when no check is ticked, and one for each check when all are ticked' {
        @($script:X.AfterNone) | Should -Be @('Repair', 'Computer', 'Result')
        @($script:X.AfterAll).Count | Should -Be ($script:Dark.CheckFileCount + 3)
    }

    It 'keeps the columns of the ticked checks when the folder is read again' {
        $script:X.ItemsAfterReload | Should -Be $script:Dark.CheckFileCount
        @($script:X.AfterReload).Count | Should -Be (@($script:X.AfterAll).Count)
    }

    It 'holds a result in each check column after a scan of this computer' {
        $script:X.Rows | Should -BeGreaterOrEqual 1
        @($script:X.Cells).Count | Should -Be $script:Dark.CheckFileCount
        foreach ($c in $script:X.Cells) {
            $c.Value | Should -BeIn @('Pass', 'Fail', 'Restart', 'Error', 'Offline', 'Not run', 'On demand') -Because ('column {0}' -f $c.Column)
        }
    }

    It 'removes the column of a check that is unticked after the scan, and keeps the rows' {
        @($script:X.HeadersAfterScanUntick).Count | Should -Be (@($script:X.HeadersAfterScan).Count - 1)
        $script:X.RowsAfterScanUntick | Should -Be $script:X.Rows
    }
}
