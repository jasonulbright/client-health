#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# The repair flow of the main window (F04), end to end in the real window. The test starts start-clienthealth.ps1 in a child Windows
# PowerShell process (STA) with the probe of StartProbe.ps1. In that window it scans this computer with the check Stale and Orphaned
# User Profiles, ticks the row, turns Actions on, runs a dry run, and then a repair. The folders that the repair may remove are test
# objects (old orphan profile folders with the prefix CHAUDIT-). The effect is read back from the disk, and from the action log that
# the window writes.
#
# Switches (environment variables):
#   SUITE_ALLOW_WINDOW_TESTS  Set it to 1. The test opens real windows, so it runs on a lab computer in a desktop session only.
#   CH_LAB_ALLOW_WRITE        Set it to 1. The test makes and removes folders below the profile folder of this computer.
#
# The two dialogs that block a script (the confirmation and the result notice) are replaced by functions in the window process.
# They answer Dry Run or Run and record the call. Everything else is the shipped code. The window reads the folder list with the shipped
# defaults of the check (90 days, all kinds). The probe runs that detection again before the repair and does not press Run when it
# names anything that is not a test object. In that case the repair test is skipped and says why.

BeforeDiscovery {
    . "$PSScriptRoot\WindowHarness.ps1"
    $script:WindowGuard = Test-WindowTestsAllowed
    if (-not $script:WindowGuard.Allowed) { Write-Host ('Window flow tests skipped: {0}' -f $script:WindowGuard.Reason) }
    $script:SkipWindow = $(if (-not $script:WindowGuard.Allowed) { [string]$script:WindowGuard.Reason } elseif ($env:CH_LAB_ALLOW_WRITE -ne '1') { 'CH_LAB_ALLOW_WRITE is not 1.' } else { '' })
}

BeforeAll {
    . "$PSScriptRoot\WindowHarness.ps1"
    . "$PSScriptRoot\StartProbe.ps1"
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:WindowGuard = Test-WindowTestsAllowed
    $script:RunId = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $script:Prefix = 'CHAUDIT-{0}-' -f $script:RunId
    $script:ProfileRoot = [Environment]::ExpandEnvironmentVariables([string](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -Name 'ProfilesDirectory'))
    $script:Work = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('CHAUDIT-{0}-window' -f $script:RunId)
    $script:ActionLog = Join-Path -Path $script:Work -ChildPath 'actions.log'

    function Get-OwnFolder {
        @(Get-ChildItem -LiteralPath $script:ProfileRoot -Directory -Force | Where-Object { $_.Name -like ('{0}*' -f $script:Prefix) } | ForEach-Object { $_.Name } | Sort-Object)
    }
    function New-OldFolder {
        param([string]$Name, [int]$AgeDays, [bool]$Hive = $true)
        $strDir = Join-Path -Path $script:ProfileRoot -ChildPath $Name
        [void](New-Item -ItemType Directory -Path $strDir -Force)
        $strFile = $(if ($Hive) { Join-Path -Path $strDir -ChildPath 'NTUSER.DAT' } else { Join-Path -Path $strDir -ChildPath 'notes.txt' })
        [System.IO.File]::WriteAllText($strFile, 'chaudit')
        $dtOld = (Get-Date).AddDays(-$AgeDays)
        (Get-Item -LiteralPath $strFile -Force).LastWriteTime = $dtOld
        (Get-Item -LiteralPath $strDir -Force).LastWriteTime = $dtOld
    }
    $script:StrOld = '{0}w-old' -f $script:Prefix
    $script:StrYoung = '{0}w-young' -f $script:Prefix
    $script:StrPlain = '{0}w-plain' -f $script:Prefix
    $script:Result = $null
    if ($script:WindowGuard.Allowed -and ($env:CH_LAB_ALLOW_WRITE -eq '1')) {
        [void](New-Item -ItemType Directory -Path $script:Work -Force)
        # Folders of a killed run (older than one hour) go first. This runs only when both opt-ins are on.
        $dtCutoff = (Get-Date).AddHours(-1)
        foreach ($objOld in @(Get-ChildItem -LiteralPath $script:ProfileRoot -Directory -Force | Where-Object { $_.Name -like 'CHAUDIT-*' -and $_.CreationTime -lt $dtCutoff })) {
            Remove-Item -LiteralPath $objOld.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
        New-OldFolder -Name $script:StrOld -AgeDays 400
        New-OldFolder -Name $script:StrYoung -AgeDays 0
        New-OldFolder -Name $script:StrPlain -AgeDays 400 -Hive $false
        $env:CH_F04_PREFIX = $script:Prefix
        $env:CH_F04_OLD = $script:StrOld
        $env:CH_F04_ACTIONLOG = $script:ActionLog
        $script:Extra = @'
$out = [ordered]@{}
$script:ConfirmCall = @()
$script:NoticeCall = @()
$script:Answer = 'DryRun'
function Show-ActionConfirmDialog {
    param($Title, $Message, $Computer, [switch]$DryRun)
    $script:ConfirmCall += [pscustomobject]@{ Title = [string]$Title; DryRun = [bool]$DryRun; Computer = @($Computer | ForEach-Object { [string]$_ }) }
    return $script:Answer
}
function Show-ActionResultNotice {
    param($Title, $Message, $Icon)
    $script:NoticeCall += [pscustomobject]@{ Title = [string]$Title; Message = [string]$Message }
}
function Wait-Work { $t = 0; while ($script:IsBusy -and $t -lt 900) { Wait-Pump 200; $t++ }; Wait-Pump 600 }
$strPrefix = [string]$env:CH_F04_PREFIX
$strOld = [string]$env:CH_F04_OLD
# The action log of this test: a file of its own, so that the log of the tool is not changed.
$script:ActionLogPath = [string]$env:CH_F04_ACTIONLOG

# Scan this computer with the one check.
foreach ($objRow in $tblCheck.Rows) { $objRow['Selected'] = ([string]$objRow['Id'] -eq 'UserProfile') }
Wait-Pump 400
$rbLocal.IsChecked = $true
Invoke-Scan
Wait-Work
$out.ScanRows = @($script:ResultList | Where-Object { $_.Mode -eq 'Check' } | ForEach-Object { [pscustomobject]@{ Check = [string]$_.CheckId; Status = [string]$_.Status; Mode = [string]$_.Mode; CanRepair = [bool]$_.CanRepair; Finding = [string]$_.Finding } })
$out.MatrixRows = [int]$tblMatrix.Rows.Count
$out.RepairButtonBeforeActions = [bool]$btnRepair.IsEnabled

# The guard comes before any repair or dry run: the detection of the shipped engine, with the defaults of the check, names test objects only. When it names anything else, the probe changes nothing.
$strEngine = Join-Path $env:CH_PROBE_ROOT 'Scripts\UserProfileCleanup.Engine.ps1'
$arrFound = @(& {
        . $strEngine
        @(Get-UserProfileCleanupItem -MaxAgeDays 90 | ForEach-Object { [string]$_.Path })
    })
$out.GuardPaths = @($arrFound | ForEach-Object { [string]$_ })
$arrOther = @($arrFound | Where-Object { $_ -notlike ('*\{0}*' -f $strPrefix) })
$out.GuardOther = @($arrOther | ForEach-Object { [string]$_ })
$out.RealRun = ($arrOther.Count -eq 0)
# Tick the row, turn Actions on.
foreach ($objRow in $tblMatrix.Rows) { $objRow['Selected'] = $true }
Update-ControlState; Wait-Pump 300
$out.Ticked = @(Get-TickedComputer | ForEach-Object { [string]$_ })
$toggleActions.IsOn = $true
Wait-Pump 400
$out.ActionsOn = [bool]$script:ActionsEnabled
$out.RepairButtonAfterActions = [bool]$btnRepair.IsEnabled

# Dry run: the Dry Run box is on, the dialog answers Dry Run.
if ($out.RealRun) {
$chkDryRun.IsChecked = $true; Update-ControlState
$script:Answer = 'DryRun'
Invoke-Repair
Wait-Work
}
$out.DryRows = @($script:ResultList | Where-Object { $_.Mode -eq 'WhatIf' } | ForEach-Object { [pscustomobject]@{ Check = [string]$_.CheckId; Status = [string]$_.Status; Mode = [string]$_.Mode; Finding = [string]$_.Finding } })
$out.DryFolderStays = [bool](Test-Path -LiteralPath (Join-Path $env:CH_F04_PROFILEROOT $strOld))

if ($out.RealRun) {
    $chkDryRun.IsChecked = $false; Update-ControlState
    $script:Answer = 'Run'
    foreach ($objRow in $tblMatrix.Rows) { $objRow['Selected'] = $true }
    Invoke-Repair
    Wait-Work
    $out.RunRows = @($script:ResultList | Where-Object { $_.Mode -eq 'Repair' } | ForEach-Object { [pscustomobject]@{ Check = [string]$_.CheckId; Status = [string]$_.Status; Mode = [string]$_.Mode; Finding = [string]$_.Finding } })
}
$toggleActions.IsOn = $false
Wait-Pump 300
$out.ActionsOffAtEnd = (-not [bool]$script:ActionsEnabled)
$out.ConfirmCalls = @($script:ConfirmCall)
$out.NoticeCalls = @($script:NoticeCall)
$out.ActionLogLines = $(if (Test-Path -LiteralPath $script:ActionLogPath) { @(Get-Content -LiteralPath $script:ActionLogPath | ForEach-Object { [string]$_ }) } else { @() })
[pscustomobject]$out
'@
        $env:CH_F04_PROFILEROOT = $script:ProfileRoot
        try {
            [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'StartProbe.extra.local.ps1'), $script:Extra, (New-Object System.Text.UTF8Encoding($true)))
            $script:Probe = Invoke-StartScriptProbe -Root $script:Root -MeasureScript $script:StartMeasureScript -Dark $true -TimeoutSeconds 600
        } catch {
            $script:ProbeError = [string]$_.Exception.Message
        } finally {
            Remove-Item -LiteralPath (Join-Path $PSScriptRoot 'StartProbe.extra.local.ps1') -Force -ErrorAction SilentlyContinue
            Remove-Item Env:\CH_F04_PREFIX, Env:\CH_F04_OLD, Env:\CH_F04_ACTIONLOG, Env:\CH_F04_PROFILEROOT -ErrorAction SilentlyContinue
        }
    }
}

AfterAll {
    try {
        foreach ($strName in @(Get-OwnFolder)) { Remove-Item -LiteralPath (Join-Path $script:ProfileRoot $strName) -Recurse -Force -ErrorAction SilentlyContinue }
        $arrLeft = @(Get-OwnFolder)
        if ($arrLeft.Count -gt 0) { throw ('The cleanup left {0} folder(s): {1}' -f $arrLeft.Count, ($arrLeft -join '; ')) }
    } finally {
        if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Repair in the main window (F04)' -Skip:([bool]$script:SkipWindow) {
    It 'the probe of the window ran' {
        $script:ProbeError | Should -BeNullOrEmpty
        $script:Probe | Should -Not -BeNullOrEmpty
    }

    It 'scans this computer and shows a repairable row; the repair button stays off until Actions are on' {
        $arrRow = @($script:Probe.Extra.ScanRows | Where-Object { $_.Check -eq 'UserProfile' })
        $arrRow.Count | Should -Be 1
        $arrRow[0].Status | Should -Be 'Issue'
        $arrRow[0].CanRepair | Should -BeTrue
        $script:Probe.Extra.MatrixRows | Should -Be 1
        $script:Probe.Extra.RepairButtonBeforeActions | Should -BeFalse
        $script:Probe.Extra.ActionsOn | Should -BeTrue
        $script:Probe.Extra.RepairButtonAfterActions | Should -BeTrue
    }

    It 'a dry run asks for a confirmation, changes nothing and writes a STARTED line and an OK line with the same action id' {
        if (-not $script:Probe.Extra.RealRun) {
            Set-ItResult -Skipped -Because ('The detection with the defaults of the check names other folders: {0}' -f (@($script:Probe.Extra.GuardOther) -join '; '))
            return
        }
        $objCall = @($script:Probe.Extra.ConfirmCalls)[0]
        $objCall.DryRun | Should -BeTrue
        $arrDry = @($script:Probe.Extra.DryRows | Where-Object { $_.Mode -eq 'WhatIf' })
        $arrDry.Count | Should -Be 1
        $arrDry[0].Finding | Should -Match 'Found 1, removed 0, failed 0'
        $script:Probe.Extra.DryFolderStays | Should -BeTrue -Because 'a dry run removes nothing'
        $arrLine = @($script:Probe.Extra.ActionLogLines | Where-Object { $_ -match '^\d{4}-\d{2}-\d{2} ' })
        $arrLine.Count | Should -BeGreaterOrEqual 2
        $arrStart = @($arrLine | Where-Object { $_ -match '\| STARTED \|' })[0] -split ' \| '
        $arrEnd = @($arrLine | Where-Object { $_ -match '\| OK \|' })[0] -split ' \| '
        $arrStart[1] | Should -Not -BeNullOrEmpty
        $arrEnd[1] | Should -Be $arrStart[1] -Because 'the two lines of one run carry one action id'
        $arrStart[5] | Should -Be 'Dry Run'
        @(@($script:Probe.Extra.NoticeCalls)[0].Title) | Should -Be 'Dry Run Result'
    }

    It 'a repair removes the old test folder and no other folder, and records it' {
        if (-not $script:Probe.Extra.RealRun) {
            Set-ItResult -Skipped -Because ('The detection with the defaults of the check names other folders: {0}' -f (@($script:Probe.Extra.GuardOther) -join '; '))
            return
        }
        $arrRun = @($script:Probe.Extra.RunRows | Where-Object { $_.Mode -eq 'Repair' })
        $arrRun.Count | Should -Be 1
        $arrRun[0].Status | Should -Be 'Repaired'
        $arrRun[0].Finding | Should -Match 'Found 1, removed 1, failed 0'
        @(Get-OwnFolder) | Should -Be @(@($script:StrPlain, $script:StrYoung) | Sort-Object) -Because 'only the old folder with a hive is removed'
        @($script:Probe.Extra.ConfirmCalls).Count | Should -Be 2
        @($script:Probe.Extra.ConfirmCalls)[1].DryRun | Should -BeFalse
        @($script:Probe.Extra.ActionLogLines | Where-Object { $_ -match '\| Run \| OK \|' }).Count | Should -Be 1
        @($script:Probe.Extra.ActionLogLines | Where-Object { $_ -match '\| OK \|' }).Count | Should -Be 2
        @($script:Probe.Extra.NoticeCalls)[1].Title | Should -Be 'Repair Result'
        $script:Probe.Extra.ActionsOffAtEnd | Should -BeTrue
    }
}
