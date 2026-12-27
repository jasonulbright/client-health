# Starts the real start-clienthealth.ps1 in a child Windows PowerShell process (STA), lets the window open, and runs the measure
# script of a test inside the script scope of the start script, so that the test reads the real controls ($lstChecks,
# $gridMatrix, $toggleTheme and the others) after the real start-up. The child writes plain data as JSON to a file.
# The child runs in a copy of the tool in the temporary folder, because the app writes logs and saved state beside its start
# script. The work tree gets no file (Q-305). In the copy, the last ShowDialog call of the start script is replaced by the
# hook. Nothing else of the script changes.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The child process hands the measure script to the start script through environment variables only.')]
param()

function Copy-ProbeTree {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Destination)
    [void](New-Item -ItemType Directory -Path $Destination)
    foreach ($objTop in @(Get-ChildItem -LiteralPath $Root -Force)) {
        # Version control, worktrees and run output stay behind.
        if (@('.git', '.claude', 'Logs', 'Reports', 'TestResults') -contains $objTop.Name -or $objTop.Name -match '\.local\.|\.(prefs|windowstate)\.json$') { continue }
        Copy-Item -LiteralPath $objTop.FullName -Destination $Destination -Recurse -Force
    }
}

function Invoke-StartScriptProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$MeasureScript,
        # A script that the measure script dot-sources after the theme snapshots. Its output is the Extra value of the result.
        [string]$ExtraScript = '',
        [bool]$Dark = $true,
        [string[]]$StartArgument = @(),
        [int]$TimeoutSeconds = 150
    )
    $strTree = Join-Path ([System.IO.Path]::GetTempPath()) ('chprobe-' + [guid]::NewGuid().ToString('N'))
    try {
        Copy-ProbeTree -Root $Root -Destination $strTree
        $strShell = Join-Path $strTree 'start-clienthealth.ps1'
        $strCopy = Join-Path $strTree 'start-clienthealth.probe.local.ps1'
        $strMeasure = Join-Path $strTree 'start-clienthealth.measure.local.ps1'
        $strOut = Join-Path $strTree 'start-clienthealth.probe.local.json'
        $strErrPath = Join-Path $strTree 'start-clienthealth.probe.local.err'
        $strText = [System.IO.File]::ReadAllText($strShell)
        $strCall = '[void]$window.ShowDialog()'
        $intLast = $strText.LastIndexOf($strCall)
        if ($intLast -lt 0) { throw 'The last ShowDialog call of the start script was not found.' }
        $strHook = '$window.Show()' + [Environment]::NewLine + '. ([scriptblock]::Create([System.IO.File]::ReadAllText($env:CH_PROBE_MEASURE)))' + [Environment]::NewLine + '$window.Close()'
        [System.IO.File]::WriteAllText($strCopy, $strText.Substring(0, $intLast) + $strHook + $strText.Substring($intLast + $strCall.Length), (New-Object System.Text.UTF8Encoding($true)))
        [System.IO.File]::WriteAllText($strMeasure, $MeasureScript, (New-Object System.Text.UTF8Encoding($true)))
        if ($ExtraScript) { [System.IO.File]::WriteAllText((Join-Path $strTree 'Tests\StartProbe.extra.local.ps1'), $ExtraScript, (New-Object System.Text.UTF8Encoding($true))) }
        # The saved theme of the start: the prefs file of the app, written for the probe.
        [System.IO.File]::WriteAllText((Join-Path $strTree 'ClientHealth.prefs.json'), ('{{"DarkMode": {0}}}' -f $(if ($Dark) { 'true' } else { 'false' })))
        $env:CH_PROBE_MEASURE = $strMeasure
        $env:CH_PROBE_OUT = $strOut
        $env:CH_PROBE_ROOT = $strTree
        $arrArg = @('-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $strCopy)) + $StartArgument
        $objProc = Start-Process -FilePath (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList $arrArg -PassThru -WindowStyle Hidden `
            -RedirectStandardError $strErrPath -RedirectStandardOutput (Join-Path $strTree 'start-clienthealth.probe.local.log')
        if (-not $objProc.WaitForExit($TimeoutSeconds * 1000)) { try { $objProc.Kill() } catch { $null = $_ }; throw ('The probe of the start script did not end in {0} s.' -f $TimeoutSeconds) }
        if (-not (Test-Path -LiteralPath $strOut)) {
            $strErr = ''
            if (Test-Path -LiteralPath $strErrPath) { $strErr = [System.IO.File]::ReadAllText($strErrPath) }
            throw ('The probe wrote no result. Exit code {0}. {1}' -f $objProc.ExitCode, $strErr)
        }
        return (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($strOut)))
    }
    finally {
        Remove-Item Env:\CH_PROBE_MEASURE, Env:\CH_PROBE_OUT, Env:\CH_PROBE_ROOT -ErrorAction SilentlyContinue
        # The child can hold a file for a moment after it ends.
        foreach ($intTry in 1..5) {
            Remove-Item -LiteralPath $strTree -Recurse -Force -ErrorAction SilentlyContinue
            if (-not (Test-Path -LiteralPath $strTree)) { break }
            Start-Sleep -Milliseconds 500
        }
    }
}

# The measure script. It runs inside the script scope of the start script.
$script:StartMeasureScript = @'
$ErrorActionPreference = 'Continue'
. (Join-Path $env:CH_PROBE_ROOT 'Tests\WindowMeasure.ps1')
. $script:MeasureFunctions
function Sync-Layout { param($Window) $Window.UpdateLayout(); $Window.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) }
function Get-VisualDescendants {
    param([System.Windows.DependencyObject]$Root)
    $stack = New-Object System.Collections.Generic.Stack[System.Windows.DependencyObject]
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $n = $stack.Pop(); $n
        $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($n)
        for ($i = $count - 1; $i -ge 0; $i--) { $stack.Push([System.Windows.Media.VisualTreeHelper]::GetChild($n, $i)) }
    }
}
function Test-VisibleInTree {
    param([System.Windows.UIElement]$Element)
    $d = $Element -as [System.Windows.DependencyObject]
    while ($d) { if ($d -is [System.Windows.UIElement] -and $d.Visibility -ne 'Visible') { return $false }; $d = [System.Windows.Media.VisualTreeHelper]::GetParent($d) }
    return $true
}
function Wait-Pump {
    param([int]$Milliseconds)
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
    $timer.Add_Tick({ $timer.Stop(); $frame.Continue = $false }.GetNewClosure())
    $timer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    Sync-Layout $window
}
function Get-StateSnapshot {
    param([string]$Tag)
    $rows = @(Get-TextContrast -Window $window -Tag $Tag)
    $panelNames = @('Targets', 'Credential', 'Checks')
    $firstName = ''
    $item = $null
    if ($lstChecks.Items.Count -gt 0) { $firstName = [string]$lstChecks.Items[0]['Name']; $item = $lstChecks.ItemContainerGenerator.ContainerFromIndex(0) }
    $first = @($rows | Where-Object { $firstName -and $_.Text -eq $firstName.Substring(0, [Math]::Min(40, $firstName.Length)) } | Select-Object -First 1)
    $bg = Get-SolidColor $window.Background
    $listBg = Get-SolidColor $lstChecks.Background
    [pscustomobject]@{
        Tag = $Tag
        IsOn = [bool]$toggleTheme.IsOn
        ThemeLabel = [string]$txtThemeLabel.Text
        WindowBackground = $(if ($bg) { $bg.Color.ToString() } else { '' })
        ListBackground = $(if ($listBg) { $listBg.Color.ToString() } else { '' })
        ItemCount = [int]$lstChecks.Items.Count
        ContainerCount = $(if ($item) { 1 } else { 0 })
        FirstItemName = $firstName
        FirstItemRatio = $(if ($first.Count -gt 0) { [double]$first[0].Ratio } else { -1 })
        FirstItemForeground = $(if ($first.Count -gt 0) { [string]$first[0].Foreground } else { '' })
        FirstItemBackdrop = $(if ($first.Count -gt 0) { [string]$first[0].Backdrop } else { '' })
        Panels = @($panelNames | ForEach-Object { $n = $_; $r = @($rows | Where-Object { $_.Text -eq $n } | Select-Object -First 1); if ($r.Count -gt 0) { [pscustomobject]@{ Name = $n; Ratio = [double]$r[0].Ratio; Foreground = [string]$r[0].Foreground; Backdrop = [string]$r[0].Backdrop } } else { [pscustomobject]@{ Name = $n; Ratio = -1; Foreground = ''; Backdrop = '' } } })
        MatrixHeaders = @($gridMatrix.Columns | ForEach-Object { [string]$_.Header })
        MatrixColumnCount = [int]$gridMatrix.Columns.Count
        TickedChecks = @($tblCheck.Rows | Where-Object { [bool]$_['Selected'] } | ForEach-Object { [string]$_['Name'] })
        MinRatio = $(if ($rows.Count -gt 0) { [double](($rows | Measure-Object -Property Ratio -Minimum).Minimum) } else { -1 })
    }
}
Wait-Pump 2500
$snap = @()
$snap += Get-StateSnapshot 'start'
$toggleTheme.IsOn = -not $toggleTheme.IsOn
Wait-Pump 1200
$snap += Get-StateSnapshot 'switched'
$toggleTheme.IsOn = -not $toggleTheme.IsOn
Wait-Pump 1200
$snap += Get-StateSnapshot 'switched back'
$extra = $null
if (Test-Path -LiteralPath (Join-Path $env:CH_PROBE_ROOT 'Tests\StartProbe.extra.local.ps1')) { $extra = . (Join-Path $env:CH_PROBE_ROOT 'Tests\StartProbe.extra.local.ps1') }
$checkFiles = @(Get-ChildItem -LiteralPath (Join-Path $env:CH_PROBE_ROOT 'Checks') -File | Where-Object { @('.psd1', '.ps1') -contains $_.Extension.ToLowerInvariant() -and $_.Name -notlike '*.Tests.ps1' })
[pscustomobject]@{ Snapshots = $snap; CheckFileCount = $checkFiles.Count; Extra = $extra } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $env:CH_PROBE_OUT -Encoding UTF8
'@
