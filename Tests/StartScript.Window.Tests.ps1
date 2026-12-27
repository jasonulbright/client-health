#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# The real start of start-clienthealth.ps1 (Q-256). The tests start the script in a child Windows PowerShell process (STA), let the window
# open through the real start-up code, and read the real controls: the Checks list, the panels, the theme switch and the matrix. They run
# on a lab computer in a desktop session (Run-VisibleProbe.ps1) and open real windows, so they need SUITE_ALLOW_WINDOW_TESTS=1.
#
# The guards that they hold:
#   - The Checks list is not empty after the start: it has one item for each file of the Checks folder.
#   - The text of the first check is readable (4.5:1) in both themes.
#   - The panels (Targets, Credential, Checks) and the list follow the theme at the start and after each switch, in both directions.
#   - The matrix has Repair, Computer and one column for each ticked check as soon as the checks are loaded.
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

# Enter starts Scan: Scan is the default button.
$out.ScanIsDefault = [bool]$btnScan.IsDefault

# A scan of a computer that does not answer. The name cannot be resolved, so WinRM does not answer.
$out.TickedBeforeOffline = @($tblCheck.Rows | Where-Object { [bool]$_['Selected'] }).Count
$rbNames.IsChecked = $true
$txtNames.Text = 'q262-offline.invalid'
Invoke-Scan
$t = 0
while ($script:IsBusy -and $t -lt 600) { Wait-Pump 200; $t++ }
Wait-Pump 800
$out.OfflineHeaders = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$out.OfflineRows = [int]$tblMatrix.Rows.Count
$out.OfflineCell = $(if ($tblMatrix.Rows.Count -gt 0) { [string]$tblMatrix.Rows[0]['C0'] } else { '' })
$out.OfflineHasFinding = $(if ($tblMatrix.Rows.Count -gt 0) { [bool]$tblMatrix.Rows[0]['HasFinding'] } else { $false })
$out.OfflineStatus = [string]$txtStatus.Text
$chkOnlyFindings.IsChecked = $true; Update-Filter; Wait-Pump 300
$out.OfflineFilteredRows = [int]$tblMatrix.DefaultView.Count
$chkOnlyFindings.IsChecked = $false; Update-Filter; Wait-Pump 300

# A computer where the account is not an administrator has a Connection result and passing checks. It has a finding. A computer
# with passing checks and no Connection result has none.
$script:Latest.Clear(); $script:ResultList.Clear()
$tickedRow = @($tblCheck.Rows | Where-Object { [bool]$_['Selected'] })[0]
$tickedCheck = $script:AllCheck | Where-Object { $_.Id -eq [string]$tickedRow['Id'] } | Select-Object -First 1
Add-ResultRow -Row @(
    (New-ClientHealthResult -ComputerName 'q262-user' -CheckId 'Connection' -CheckName 'Connection' -Status 'Issue' -ExitCode 1 -Finding 'The account is not an administrator on this computer. Most checks return NotRun.')
    (New-ClientHealthResult -ComputerName 'q262-user' -Check $tickedCheck -Status 'Healthy' -ExitCode 0 -Finding 'Fine.')
    (New-ClientHealthResult -ComputerName 'q262-ok' -Check $tickedCheck -Status 'Healthy' -ExitCode 0 -Finding 'Fine.')
)
Update-Matrix; Update-Filter; Update-StatusBarSummary; Wait-Pump 400
$out.AdminHeaders = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
$out.AdminRows = @($tblMatrix.Rows | ForEach-Object { [pscustomobject]@{ Computer = [string]$_['Computer']; HasFinding = [bool]$_['HasFinding']; Connection = [string]$_['C0'] } })
$out.AdminStatus = [string]$txtStatus.Text
$chkOnlyFindings.IsChecked = $true; Update-Filter; Wait-Pump 300
$out.AdminFilteredRows = @($tblMatrix.DefaultView | ForEach-Object { [string]$_['Computer'] })
$chkOnlyFindings.IsChecked = $false; Update-Filter; Wait-Pump 300

# The confirmation of a repair and of a dry run. The dialog is replaced by a function that records the call and answers Cancel.
$script:ConfirmCall = @()
function Show-ActionConfirmDialog {
    param($Title, $Message, $Computer, [switch]$DryRun)
    $script:ConfirmCall += [pscustomobject]@{ Title = [string]$Title; Message = [string]$Message; Computer = @($Computer); DryRun = [bool]$DryRun }
    return 'Cancel'
}
$script:Latest.Clear(); $script:ResultList.Clear()
$repairCheck = $script:AllCheck | Where-Object { $_.CanRepair -and $_.Available } | Select-Object -First 1
Add-ResultRow -Row @((New-ClientHealthResult -ComputerName 'q262-fix' -Check $repairCheck -Status 'Issue' -ExitCode 1 -Finding 'Broken.'))
Update-Matrix; Update-Filter
foreach ($objRow in $tblMatrix.Rows) { $objRow['Selected'] = $true }
Update-ControlState; Wait-Pump 400
$out.TickedForRepair = @(Get-TickedComputer)
$chkDryRun.IsChecked = $true; Update-ControlState
Invoke-Repair
$script:ActionsEnabled = $true; $chkDryRun.IsChecked = $false; Update-ControlState
Invoke-Repair
$script:ActionsEnabled = $false
$out.ConfirmCalls = @($script:ConfirmCall)

# The log drawer: closed at the start, it shows the log when it is open, and the Open Log File button reports a log file that is missing.
# The start script has no variable for the drawer and its button, so the probe finds them by name.
$expLog = $window.FindName('expLog')
$btnOpenLog = $window.FindName('btnOpenLog')
$out.DrawerFound = (($null -ne $expLog) -and ($null -ne $btnOpenLog))
$out.DrawerStartsClosed = (($null -ne $expLog) -and (-not [bool]$expLog.IsExpanded))
$expLog.IsExpanded = $true; Wait-Pump 400
$out.LogVisibleWhenOpen = ([bool]$txtLog.IsVisible -and $txtLog.ActualHeight -gt 20)
$out.LogHasReadyLine = ([string]$txtLog.Text -match 'Client Health ready')
Add-LogLine 'q262 probe line'
$out.LogHasNewLine = ([string]$txtLog.Text).TrimEnd().EndsWith('q262 probe line')
$out.OpenLogButtonShown = [bool]$btnOpenLog.IsVisible
$expLog.IsExpanded = $false

# Export Report: the save dialog is replaced by an object that answers with a file in a temporary folder. The report goes to that folder.
$script:Latest.Clear(); $script:ResultList.Clear()
Add-ResultRow -Row @(
    (New-ClientHealthResult -ComputerName 'q262-user' -CheckId 'Connection' -CheckName 'Connection' -Status 'Issue' -ExitCode 1 -Finding 'The account is not an administrator on this computer. Most checks return NotRun.')
    (New-ClientHealthResult -ComputerName 'q262-ok' -Check $tickedCheck -Status 'Healthy' -ExitCode 0 -Finding 'Fine.')
)
Update-Matrix; Update-ControlState
$exportDir = Join-Path ([System.IO.Path]::GetTempPath()) ('q262-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $exportDir)
$defaultDir = Get-ClientHealthDefaultReportPath
$defaultExisted = Test-Path -LiteralPath $defaultDir
$script:FakeDialog = [pscustomobject]@{ Filter = ''; FileName = ''; InitialDirectory = ''; FilterIndex = 1; Target = (Join-Path $exportDir 'report.html') }
$script:FakeDialog | Add-Member -MemberType ScriptMethod -Name ShowDialog -Value { param($Owner) $this.FileName = $this.Target; return $true }
function New-Object {
    param([Parameter(Position = 0)][string]$TypeName, [Parameter(Position = 1)][object[]]$ArgumentList)
    if ($TypeName -eq 'Microsoft.Win32.SaveFileDialog') { return $script:FakeDialog }
    if ($PSBoundParameters.ContainsKey('ArgumentList')) { return Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName -ArgumentList $ArgumentList }
    return Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName
}
try { Invoke-Export } finally { Remove-Item -LiteralPath Function:\New-Object -ErrorAction SilentlyContinue }
$out.ExportEnabled = [bool]$btnExport.IsEnabled
$out.ExportFiles = @(Get-ChildItem -LiteralPath $exportDir -File | ForEach-Object { $_.Name } | Sort-Object)
$htmlPath = Join-Path $exportDir 'report.html'
$out.ExportHtmlHasConnection = $(if (Test-Path -LiteralPath $htmlPath) { ([System.IO.File]::ReadAllText($htmlPath) -match 'q262-user') -and ([System.IO.File]::ReadAllText($htmlPath) -match 'Connection') } else { $false })
$out.ExportStatus = [string]$txtStatus.Text
Remove-Item -LiteralPath $exportDir -Recurse -Force -ErrorAction SilentlyContinue
if (-not $defaultExisted -and (Test-Path -LiteralPath $defaultDir) -and @(Get-ChildItem -LiteralPath $defaultDir -Force).Count -eq 0) { Remove-Item -LiteralPath $defaultDir -Force -ErrorAction SilentlyContinue }
[pscustomobject]$out
'@
    function Get-WorkTreeFile {
        return @(Get-ChildItem -LiteralPath $script:Root -Recurse -File -Force | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } | ForEach-Object { $_.FullName } | Sort-Object)
    }
    if ($script:WindowGuard.Allowed) {
        $script:FileBefore = Get-WorkTreeFile
        $script:Dark = Invoke-StartScriptProbe -Root $script:Root -MeasureScript $script:StartMeasureScript -ExtraScript $script:Extra -Dark $true -TimeoutSeconds 600
        $script:Light = Invoke-StartScriptProbe -Root $script:Root -MeasureScript $script:StartMeasureScript -Dark $false
        $script:FileAfter = Get-WorkTreeFile
    }
}

Describe 'The work tree after the start' -Skip:(-not $script:WindowGuard.Allowed) {
    It 'holds the same files as before the start' {
        @(Compare-Object -ReferenceObject $script:FileBefore -DifferenceObject $script:FileAfter | ForEach-Object { '{0} {1}' -f $_.SideIndicator, $_.InputObject }) | Should -BeNullOrEmpty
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

    It 'shows Repair, Computer and one column for each ticked check as soon as the checks are loaded, with no Result column' {
        foreach ($s in $script:Run.Snapshots) {
            $h = @($s.MatrixHeaders)
            $h[0] | Should -Be 'Repair' -Because $s.Tag
            $h[1] | Should -Be 'Computer' -Because $s.Tag
            $h | Should -Not -Contain 'Result' -Because $s.Tag
            ($h.Count - 2) | Should -Be @($s.TickedChecks).Count -Because ('{0}: {1}' -f $s.Tag, ($h -join ', '))
            @($s.TickedChecks).Count | Should -BeGreaterThan 5 -Because $s.Tag
        }
    }
}

Describe 'The matrix follows the checks, and a scan fills it' -Skip:(-not $script:WindowGuard.Allowed) {
    BeforeAll { $script:X = $script:Dark.Extra }

    It 'removes the column of an unticked check and brings it back when it is ticked again' {
        @($script:X.AfterUntick).Count | Should -Be (@($script:X.AfterRetick).Count - 1)
        @($script:X.AfterRetick).Count | Should -Be ($script:X.TickedBeforeScan + 2)
    }

    It 'has no check column when no check is ticked, and one for each check when all are ticked' {
        @($script:X.AfterNone) | Should -Be @('Repair', 'Computer')
        @($script:X.AfterAll).Count | Should -Be ($script:Dark.CheckFileCount + 2)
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

Describe 'A computer that does not answer, and an account that is not an administrator' -Skip:(-not $script:WindowGuard.Allowed) {
    BeforeAll { $script:X = $script:Dark.Extra }

    It 'starts a scan with Enter, because Scan is the default button' {
        $script:X.ScanIsDefault | Should -BeTrue
    }

    It 'shows a Connection column after the Computer column for a computer that does not answer' {
        @($script:X.OfflineHeaders)[0..2] | Should -Be @('Repair', 'Computer', 'Connection')
        $script:X.OfflineRows | Should -Be 1
        $script:X.OfflineCell | Should -Be 'Offline'
    }

    It 'counts the computer that does not answer as a finding, in the filter' {
        $script:X.OfflineHasFinding | Should -BeTrue
        $script:X.OfflineFilteredRows | Should -Be 1
    }

    It 'counts a computer where the account is not an administrator as a finding, and not a computer that passes' {
        @($script:X.AdminHeaders)[2] | Should -Be 'Connection'
        $objUser = @($script:X.AdminRows | Where-Object { $_.Computer -eq 'q262-user' })[0]
        $objOk = @($script:X.AdminRows | Where-Object { $_.Computer -eq 'q262-ok' })[0]
        $objUser.HasFinding | Should -BeTrue
        $objUser.Connection | Should -Be 'Fail'
        $objOk.HasFinding | Should -BeFalse
        @($script:X.AdminFilteredRows) | Should -Be @('q262-user')
        $script:X.AdminStatus | Should -Match '^2 computers, 1 with a finding'
    }

    It 'shows the confirmation for a dry run and for a repair' {
        @($script:X.TickedForRepair) | Should -Be @('q262-fix')
        $arrCall = @($script:X.ConfirmCalls)
        $arrCall.Count | Should -Be 2
        $arrCall[0].DryRun | Should -BeTrue
        $arrCall[0].Message | Should -Match '^Dry run on the ticked computers'
        $arrCall[1].DryRun | Should -BeFalse
        $arrCall[1].Message | Should -Match '^Repair every finding on the ticked computers'
    }

    It 'closes the log drawer at the start' {
        $script:X.DrawerFound | Should -BeTrue
        $script:X.DrawerStartsClosed | Should -BeTrue
    }

    It 'shows the log with the ready line and a new line when the drawer is open' {
        $script:X.LogVisibleWhenOpen | Should -BeTrue
        $script:X.LogHasReadyLine | Should -BeTrue
        $script:X.LogHasNewLine | Should -BeTrue
    }

    It 'shows the Open Log File button when the drawer is open' {
        $script:X.OpenLogButtonShown | Should -BeTrue
    }

    It 'writes the report with Export Report, with the Connection result in it' {
        $script:X.ExportEnabled | Should -BeTrue
        @($script:X.ExportFiles) | Should -Contain 'report.html'
        @($script:X.ExportFiles) | Should -Contain 'report.csv'
        @($script:X.ExportFiles) | Should -Contain 'report-matrix.csv'
        $script:X.ExportHtmlHasConnection | Should -BeTrue
    }
}
