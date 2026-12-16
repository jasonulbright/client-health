# Check definition of the ScriptBlock kind. The module runs this file and reads the
# hashtable that it returns. Test and Repair run on the target (Invoke-Command) or on
# this computer. Each one gets the settings hashtable as its only argument and returns
# one object with Status and Message. Test must not change anything.
# Source: Microsoft Learn, "Client health checks": a client that is not installed correctly (no CcmExec service) is
# installed again; a service that does not start automatically or does not run is set and started.
$strSetup = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\Scripts\ClientSetup.ps1') -Raw

$sbRepair = @'
$objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction SilentlyContinue
if ($null -eq $objService) {
    return (Install-ChClient -Settings $Settings)
}
$sbAnswer = {
    try {
        [bool]([string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion)
    } catch {
        $false
    }
}
$boolAnswer = & $sbAnswer
if (($objService.State -ne 'Running') -or ($objService.StartMode -ne 'Auto')) {
    if ($Settings.WhatIf) {
        return [pscustomobject]@{
            Status = 'Issue'
            Message = 'What if: set CcmExec to start automatically and start it. If it does not start, install the client again.'
        }
    }
    try {
        Set-Service -Name 'CcmExec' -StartupType 'Automatic' -ErrorAction Stop
        Start-Service -Name 'CcmExec' -ErrorAction Stop
        (Get-Service -Name 'CcmExec' -ErrorAction Stop).WaitForStatus('Running', [TimeSpan]::FromSeconds(60))
    } catch {
        if (Get-ChSetupFile -Settings $Settings) { return (Install-ChClient -Settings $Settings -Force) }
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = 'CcmExec did not start.'
            ErrorText = [string]$_.Exception.Message
        }
    }
    for ($intTry = 0; ($intTry -lt 24) -and (-not $boolAnswer); $intTry++) {
        $boolAnswer = & $sbAnswer
        if (-not $boolAnswer) { Start-Sleep -Seconds 5 }
    }
    if ($boolAnswer) {
        return [pscustomobject]@{
            Status = 'Repaired'
            Message = 'CcmExec starts automatically and is running.'
        }
    }
}
if ($boolAnswer) {
    return [pscustomobject]@{
        Status = 'Healthy'
        Message = 'The client is installed and runs.'
    }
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
    # InstallSource, ManagementPoint and SiteCode come from the site or from Options.
    Settings = @{
        InstallSource = ''
        ManagementPoint = ''
        SiteCode = ''
        SetupTimeoutMinutes = 45
    }
    # The module copies the install source to the computer before the repair.
    Stage = 'InstallSource'
    RepairDescription = 'Start the CcmExec service. Install a missing client, or install a broken client again, with ccmsetup.exe.'
    ManualAction = 'Set the SMS Provider and the site code, or the install source, in Options. Then scan again.'

    Test = {
        param([hashtable]$Settings)
        $boolSource = [bool]([string]$Settings['InstallSource'] + [string]$Settings['ManagementPoint'])
        $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction SilentlyContinue
        if ($null -eq $objService) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = 'The ConfigMgr client is not installed (no CcmExec service).'
                CanRepair = $boolSource
            }
        }
        $strVersion = ''
        try {
            $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
        } catch {
            $strVersion = ''
        }
        if (($objService.State -ne 'Running') -or ($objService.StartMode -ne 'Auto')) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('CcmExec is {0}, start mode {1}.' -f $objService.State, $objService.StartMode)
                CanRepair = $true
            }
        }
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
    }

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strSetup`n$sbRepair")
}
