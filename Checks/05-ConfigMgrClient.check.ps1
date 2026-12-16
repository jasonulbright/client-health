# Check definition of the ScriptBlock kind. The module runs this file and reads the
# hashtable that it returns. Test and Repair run on the target (Invoke-Command) or on
# this computer. Each one gets the settings hashtable as its only argument and returns
# one object with Status and Message. Test must not change anything.
# Source: Microsoft Learn, "Client health checks": a client that is not installed correctly (no CcmExec service) is
# installed again; a service that does not start automatically or does not run is set and started.
$strSetup = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\Scripts\ClientSetup.ps1') -Raw

# A client can need time to answer, for example after a start of the computer. One failed query proves nothing.
$strAnswer = @'
function Test-ChClientAnswer {
    param([hashtable]$Settings)
    $intSeconds = 120
    if ($Settings.ContainsKey('AnswerSeconds')) { $intSeconds = [int]$Settings['AnswerSeconds'] }
    for ($intLook = 0; $intLook -le [math]::Floor($intSeconds / 5); $intLook++) {
        if ($intLook -gt 0) { Start-Sleep -Seconds 5 }
        try {
            $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
        } catch {
            $strVersion = ''
        }
        if ($strVersion) { return $strVersion }
    }
    ''
}
'@

$sbTest = @'
$boolSource = [bool]([string]$Settings['InstallSource'] + [string]$Settings['ManagementPoint'])
if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) {
    return [pscustomobject]@{ Status = 'NotRun'; Message = 'Client setup (ccmsetup) runs on the computer. Scan again when it ends.'; CanRepair = $false }
}
try {
    $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction Stop
} catch {
    return [pscustomobject]@{ Status = 'Error'; Message = 'The list of services did not answer.'; ErrorText = [string]$_.Exception.Message; CanRepair = $false }
}
if ($null -eq $objService) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = 'The ConfigMgr client is not installed (no CcmExec service).'
        CanRepair = $boolSource
    }
}
if ($objService.State -eq 'Start Pending') {
    return [pscustomobject]@{ Status = 'NotRun'; Message = 'CcmExec is starting. Scan again when it runs.'; CanRepair = $false }
}
if (($objService.State -ne 'Running') -or ($objService.StartMode -ne 'Auto')) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = ('CcmExec is {0}, start mode {1}.' -f $objService.State, $objService.StartMode)
        CanRepair = $true
    }
}
$strVersion = Test-ChClientAnswer -Settings $Settings
if (-not $strVersion) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = 'The ConfigMgr client is broken: CcmExec runs, but the class SMS_Client in root\ccm does not answer.'
        CanRepair = $boolSource
    }
}
[pscustomobject]@{
    Status = 'Healthy'
    Message = ('CcmExec is running and starts automatically. Client version {0}.' -f $strVersion)
    CanRepair = $false
    ClientVersion = $strVersion
}
'@

$sbRepair = @'
if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) {
    return [pscustomobject]@{ Status = 'RepairFailed'; Message = 'Client setup (ccmsetup) runs on the computer already. Wait for it to end, then scan again.' }
}
try {
    $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction Stop
} catch {
    return [pscustomobject]@{ Status = 'RepairFailed'; Message = 'The list of services did not answer.'; ErrorText = [string]$_.Exception.Message }
}
if ($null -eq $objService) {
    return (Install-ChClient -Settings $Settings)
}
$boolStarted = $false
if (($objService.State -ne 'Running') -or ($objService.StartMode -ne 'Auto')) {
    if ($Settings.WhatIf) {
        return [pscustomobject]@{
            Status = 'Issue'
            Message = 'What if: set CcmExec to start automatically and start it. If it does not start, install the client again.'
        }
    }
    $strError = ''
    try {
        Set-Service -Name 'CcmExec' -StartupType 'Automatic' -ErrorAction Stop
        Start-Service -Name 'CcmExec' -ErrorAction Stop
        (Get-Service -Name 'CcmExec' -ErrorAction Stop).WaitForStatus('Running', [TimeSpan]::FromSeconds(180))
    } catch {
        $strError = [string]$_.Exception.Message
    }
    $strState = [string](Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue).Status
    if ($strState -ne 'Running') {
        # A service that is still starting, or that cannot start because WMI does not run, is no proof of a broken client.
        $strWmi = [string](Get-Service -Name 'Winmgmt' -ErrorAction SilentlyContinue).Status
        if (($strState -eq 'Stopped') -and ($strWmi -eq 'Running') -and (Get-ChSetupFile -Settings $Settings)) {
            return (Install-ChClient -Settings $Settings -Force)
        }
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('CcmExec did not start. Its state is "{0}".' -f $strState)
            ErrorText = $strError
        }
    }
    $boolStarted = $true
}
if (Test-ChClientAnswer -Settings $Settings) {
    if ($boolStarted) {
        return [pscustomobject]@{ Status = 'Repaired'; Message = 'CcmExec starts automatically and is running.' }
    }
    return [pscustomobject]@{ Status = 'Healthy'; Message = 'The client is installed and runs.' }
}
Install-ChClient -Settings $Settings -Force
'@

@{
    Id = 'ConfigMgrClient'
    Name = 'ConfigMgr Client'
    ColumnTitle = 'Client'
    Description = 'Checks that the ConfigMgr client is installed, answers in root\ccm, and that its service (CcmExec) starts automatically and runs.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # InstallSource and ManagementPoint come from the site or from Options. WantedSiteCode comes only from Options.
    Settings = @{
        InstallSource = ''
        ManagementPoint = ''
        WantedSiteCode = ''
        SetupTimeoutMinutes = 45
    }
    Retest = $true
    StopsClient = $true
    # The module copies the install source to the computer before the repair.
    Stage = 'InstallSource'
    RepairDescription = 'Start the CcmExec service. Install a missing client, or install a broken client again, with ccmsetup.exe.'
    ManualAction = 'Set the SMS Provider and the site code, or the install source, in Options. Then scan again.'

    Test = [scriptblock]::Create("param([hashtable]`$Settings)`n$strAnswer`n$sbTest")

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strSetup`n$strAnswer`n$sbRepair")
}
