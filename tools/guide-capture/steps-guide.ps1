# The guide steps. main.ps1 dot-sources this file in the interactive session of the lab workstation.
# $Capture holds the SMS Provider, the site code and the computer names (Invoke-GuideCapture.ps1).
# The scan only reads. The capture turns on Enable Actions, but it chooses Dry Run or Cancel in a confirmation. No step presses Run,
# so no step repairs a computer.
$win = Start-App 'start-clienthealth.ps1' 'Client Health'
Maximize-Win $win
$win = Find-Top 'Client Health' 10
function Wait-Idle { Start-Sleep -Seconds 3; $null = Wait-Until { (Get-El $win 'btnScan').Current.IsEnabled } 900; Start-Sleep -Seconds 1 }
function Close-Message($Box) { Invoke-El (Get-El $Box 'btnPrimary'); Start-Sleep -Milliseconds 500 }
# The radio buttons of the Targets group: rbLocal, rbNames, rbList, rbGroup and rbOu.
function Select-Target([string]$Radio) { Select-El (Get-El $win $Radio); Start-Sleep -Milliseconds 600 }
# A dry run: tick Dry Run (WhatIf), press Repair Ticked Computers and choose Dry Run in the confirmation. It never chooses Run.
function Set-DryRunBox([bool]$On) { $box = Get-El $win 'chkDryRun'; $state = $box.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState; if (($state -eq [System.Windows.Automation.ToggleState]::On) -ne $On) { Toggle-El $box; Start-Sleep -Milliseconds 300 } }
function Start-DryRun { Set-DryRunBox $true; Invoke-El (Get-El $win 'btnRepair'); $script:DryDialog = Find-Top 'Confirm Action' 15; Invoke-El (Get-El $script:DryDialog 'btnActionDryRun') }
function Get-MatrixRows { @((Get-El $win 'gridMatrix').FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)))) }
# Selects the first row whose findings text is not 'Every check passed.' and logs the text (DATA lines) for the guide.
function Select-FindingRow {
    $rows = @(Get-MatrixRows)
    if (-not $rows.Count) { throw 'The matrix has no row.' }
    foreach ($row in $rows) {
        Select-El $row; Start-Sleep -Milliseconds 500
        $text = Get-ElText (Get-El $win 'txtDetail')
        if ($text -notmatch 'Every check passed') { return $row }
    }
    Select-El $rows[0]; Start-Sleep -Milliseconds 500
    $rows[0]
}
function Write-DetailLog { foreach ($row in @(Get-MatrixRows)) { Select-El $row; Start-Sleep -Milliseconds 500; foreach ($line in @((Get-ElText (Get-El $win 'txtDetail')) -split "`r?`n")) { Log ('DATA ' + $line) } } }
# The window log shows the account of each repair line. The images must not show it: Hide-LogTail scrolls the log to its first lines.
function Hide-LogTail { $scroll = (Get-El $win 'txtLog').GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern); if ($scroll.Current.VerticallyScrollable) { $scroll.SetScrollPercent(-1, 0) }; Start-Sleep -Milliseconds 300 }
# Scrolls the log to its last lines, so a picture shows the result of the last step. Use it only when those lines show no account.
function Show-LogTail { $scroll = (Get-El $win 'txtLog').GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern); if ($scroll.Current.VerticallyScrollable) { $scroll.SetScrollPercent(-1, 100) }; Start-Sleep -Milliseconds 300 }
function Close-ResultWindows { foreach ($t in 'Dry Run Result', 'Repair Result', 'Repair Failed') { foreach ($w in @(Find-All $t)) { try { Invoke-El (Get-El $w 'btnPrimary') } catch { $null = $_ } } }; Start-Sleep -Milliseconds 400 }

# A run with -Section starts the app with no saved settings. The sections 'first run' and 'options' set the SMS Provider and the
# site code. When neither is selected, this part sets them instead, and it takes no image.
$selectedSections = @($Capture.Sections | Where-Object { $_ })
if ($selectedSections.Count -and 'first run' -notin $selectedSections -and 'options' -notin $selectedSections) {
    Section 'setup' {
        Invoke-El (Get-El $win 'btnOptions'); $d = Find-Top 'Options' 10
        Set-Text (Get-El $d 'txtSmsProvider') $Capture.SmsProvider; Set-Text (Get-El $d 'txtSiteCode') $Capture.SiteCode
        Invoke-El (Get-El $d 'btnOk'); Start-Sleep -Milliseconds 800
    }
}
Section 'first run' {
    Shot $win 'start-first-run'
    Extra 'scan button' { Sample-El (Get-El $win 'btnScan') 'scan button normal'; Sample-El (Get-El $win 'btnRepair') 'repair button normal' }
    Select-Target 'rbNames'; Shot $win 'targets-type-list' -Hover
    Invoke-El (Get-El $win 'btnScan'); Start-Sleep -Seconds 1
    $m = Find-Message 'Targets'; Shot $m 'targets-no-names'; Close-Message $m
    Select-Target 'rbLocal'
}
Section 'options' {
    Invoke-El (Get-El $win 'btnOptions'); $d = Find-Top 'Options' 10
    Set-Text (Get-El $d 'txtSmsProvider') $Capture.SmsProvider
    # The message box of the Options dialog carries the app name as its title.
    Set-Text (Get-El $d 'txtSiteCode') 'ab'; Invoke-El (Get-El $d 'btnOk'); Start-Sleep -Seconds 1
    $m = Find-Message 'Client Health'; Shot $m 'options-bad-site-code'; Close-Message $m
    Set-Text (Get-El $d 'txtSiteCode') $Capture.SiteCode; Shot $d 'options-connection'
    Invoke-El (Get-El $d 'btnCatAbout'); Start-Sleep -Milliseconds 500; Shot $d 'options-about'
    Invoke-El (Get-El $d 'btnOk'); Start-Sleep -Milliseconds 800
}
Section 'scan' {
    Select-Target 'rbNames'
    Set-Text (Get-El $win 'txtNames') ($Capture.Device + ', ' + $Capture.SecondDevice); Start-Sleep -Milliseconds 400
    Shot $win 'targets-computer-names'
    Invoke-El (Get-El $win 'btnScan'); Start-Sleep -Seconds 4; Shot $win 'scan-running' -Now
    Wait-Idle
    $null = Select-FindingRow
    Write-DetailLog
    $null = Select-FindingRow
    Shot $win 'computers-matrix'
    Toggle-El (Get-El $win 'chkOnlyFindings'); Start-Sleep -Milliseconds 600; Shot $win 'computers-only-findings'
    Toggle-El (Get-El $win 'chkOnlyFindings'); Start-Sleep -Milliseconds 400
    Set-Text (Get-El $win 'txtFilter') ($Capture.SecondDevice.Substring(0, 2)); Start-Sleep -Milliseconds 600; Shot $win 'computers-filter'
    Set-Text (Get-El $win 'txtFilter') ''; Start-Sleep -Milliseconds 400
    $null = Select-FindingRow
}
Section 'export' {
    New-Item -ItemType Directory -Path (Join-Path $appDir 'data\report') -Force | Out-Null
    Invoke-El (Get-El $win 'btnExport'); File-Dialog (Join-Path $appDir 'data\report\ClientHealth-guide') 'export-save-dialog'
    Start-Sleep -Seconds 2
    $null = Select-FindingRow
    # The log drawer shows the paths of the export. It starts closed.
    Expand-El (Get-El $win 'expLog'); Start-Sleep -Milliseconds 600; Show-LogTail
    Shot $win 'exported'
    Collapse-El (Get-El $win 'expLog'); Start-Sleep -Milliseconds 400
}
# Enable Actions stays on from the section 'actions'. The steps choose Cancel or Dry Run and never Run.
Section 'actions' {
    Toggle-El (Get-El $win 'toggleActions'); Start-Sleep -Milliseconds 800
    $null = Select-FindingRow; Hide-LogTail
    Shot $win 'repair-actions-on'
    Invoke-El (Get-El $win 'btnRepair'); $dlg = Find-Top 'Confirm Action' 15
    Shot $dlg 'repair-confirm-dialog'
    Invoke-El (Get-El $dlg 'btnActionCancel'); Start-Sleep -Milliseconds 800
    # A dry run from the confirmation dialog: it chooses Dry Run, never Run.
    Start-DryRun; Start-Sleep -Seconds 3
    $null = Wait-Until { @(Find-All 'Dry Run Result').Count -gt 0 } 900
    $res = Find-Top 'Dry Run Result' 15; Start-Sleep -Milliseconds 600; Shot $res 'dry-run-result'
    Log ('DATA notice: ' + (Get-ElText (Get-El $res 'txtMsg')))
    Close-ResultWindows; Wait-Idle
    $null = Select-FindingRow; Write-DetailLog; $null = Select-FindingRow; Show-LogTail
    Shot $win 'dry-run-matrix'
    # The close warning: close the window right after a dry run starts, then choose Wait.
    $closeButton = Get-El $win 'Close'
    Start-DryRun; Start-Sleep -Milliseconds 300
    Invoke-El $closeButton
    $warn = Find-Top 'Work Still Running' 15
    $null = Wait-Until { @(Find-All 'Dry Run Result').Count -gt 0 } 5
    Close-ResultWindows
    Shot $warn 'repair-close-warning'
    Invoke-El (Get-El $warn 'btnWait'); Start-Sleep -Milliseconds 800
    Wait-Idle; Close-ResultWindows
}
Section 'light' {
    Toggle-El (Get-El $win 'toggleTheme'); Start-Sleep -Seconds 1
    $null = Select-FindingRow; Hide-LogTail; Shot $win 'computers-light'
    Extra 'scan button' { Sample-El (Get-El $win 'btnScan') 'scan button normal (light)'; Sample-El (Get-El $win 'btnRepair') 'repair button normal (light)' }
    Invoke-El (Get-El $win 'btnOptions'); $d = Find-Top 'Options' 10; Shot $d 'options-light'; Invoke-El (Get-El $d 'btnCancel'); Start-Sleep -Milliseconds 800
    Set-DryRunBox $false
    Invoke-El (Get-El $win 'btnRepair'); $dlg = Find-Top 'Confirm Action' 15; Shot $dlg 'repair-confirm-light'; Invoke-El (Get-El $dlg 'btnActionCancel'); Start-Sleep -Milliseconds 800
    Toggle-El (Get-El $win 'toggleTheme'); Start-Sleep -Seconds 1
}
Section 'offline' {
    Toggle-El (Get-El $win 'toggleActions'); Start-Sleep -Milliseconds 600
    Select-Target 'rbNames'
    Set-Text (Get-El $win 'txtNames') $Capture.UnreachableDevice; Start-Sleep -Milliseconds 400
    Invoke-El (Get-El $win 'btnScan'); Wait-Idle
    $null = Select-FindingRow; Hide-LogTail
    Write-DetailLog
    $null = Select-FindingRow; Hide-LogTail
    Shot $win 'scan-offline'
}
# The app logs stay with the run files, so a failed run can be diagnosed. The capture copies only the images back to docs.
if (Test-Path -LiteralPath (Join-Path $appDir 'Logs')) { Copy-Item -Path (Join-Path $appDir 'Logs\*') -Destination $OutDir -Force -ErrorAction SilentlyContinue }
Stop-App 'start-clienthealth.ps1'
