# Functions that run on the target computer in the repair of the checks ConfigMgrClient, ClientVersion and ClientDatabase.
# A check definition puts this text into its Repair script block, so the functions travel with Invoke-Command.
# Source: Microsoft Learn, "About client installation parameters and properties": CCMSetup.exe parameters /mp, /source and
# /forceinstall, the property SMSSITECODE and the return codes (0 success, 7 restart required).

function Get-ChSetupFile {
    # The ccmsetup.exe that the tool copied to the computer. With a management point, the copy that client setup keeps in
    # %windir%\ccmsetup is used when there is no new one: ccmsetup gets its files from the management point.
    param([hashtable]$Settings)
    $strFolder = [Environment]::ExpandEnvironmentVariables([string]$Settings['StagedInstallSource'])
    if ($strFolder) {
        $strFile = Join-Path -Path $strFolder -ChildPath 'ccmsetup.exe'
        if (Test-Path -LiteralPath $strFile -PathType Leaf) { return $strFile }
    }
    if ($Settings['ManagementPoint']) {
        $strFile = Join-Path -Path $env:windir -ChildPath 'ccmsetup\ccmsetup.exe'
        if (Test-Path -LiteralPath $strFile -PathType Leaf) { return $strFile }
    }
    return ''
}

function Get-ChSetupArgument {
    # The command line of ccmsetup. Parameters (with /) come before the client.msi properties.
    param([hashtable]$Settings, [switch]$Force)
    $listArgument = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $strManagementPoint = [string]$Settings['ManagementPoint']
    if ($strManagementPoint) {
        $listArgument.Add(('/mp:{0}' -f $strManagementPoint))
    } else {
        $strSource = [Environment]::ExpandEnvironmentVariables([string]$Settings['StagedInstallSource'])
        if (-not $strSource) { $strSource = [string]$Settings['InstallSource'] }
        $listArgument.Add(('/source:"{0}"' -f $strSource))
    }
    if ($Force) { $listArgument.Add('/forceinstall') }
    $objKey = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\CCMSetup' -ErrorAction SilentlyContinue
    $strLast = ''
    if (($null -ne $objKey) -and ($null -ne $objKey.PSObject.Properties['LastSuccessfulInstallParams'])) { $strLast = [string]$objKey.LastSuccessfulInstallParams }
    # A client keeps its assigned site. The site of the SMS Provider is never used: a hierarchy has more than one
    # primary site. Order: the assigned site, the wanted client site, the site of the last installation, AUTO.
    $strSiteCode = ''
    try {
        $strSiteCode = ([string](Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'GetAssignedSite' -ErrorAction Stop).sSiteCode).Trim()
    } catch {
        $strSiteCode = ''
    }
    if (-not $strSiteCode) { $strSiteCode = ([string]$Settings['WantedSiteCode']).Trim() }
    if ((-not $strSiteCode) -and ($strLast -match '\bSMSSITECODE="?([A-Za-z0-9]{3})\b')) { $strSiteCode = $Matches[1] }
    if ($strSiteCode -notmatch '^[A-Za-z0-9]{3}$') { $strSiteCode = 'AUTO' }
    $listArgument.Add(('SMSSITECODE={0}' -f $strSiteCode))
    # The fallback status point and the DNS suffix of the last installation stay.
    if ($strLast) {
        foreach ($objMatch in [regex]::Matches($strLast, '\b(FSP|DNSSUFFIX)="([A-Za-z0-9.\-]+)"')) {
            $listArgument.Add(('{0}={1}' -f $objMatch.Groups[1].Value, $objMatch.Groups[2].Value))
        }
    }
    return ($listArgument -join ' ')
}

function Stop-ChClientService {
    # Stops CcmExec before client setup. Client setup can wait without end for a CcmExec that stops slowly or that
    # starts again while the installation stops it. The wait has a limit; then the process of the service ends.
    param([int]$Seconds = 180)
    if ($null -eq (Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue)) { return }
    # The service must stay stopped for three looks, because it can start again at once.
    $intStopped = 0
    for ($intLook = 0; ($intLook -lt [math]::Ceiling($Seconds / 5)) -and ($intStopped -lt 3); $intLook++) {
        $objService = Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue
        if (($null -eq $objService) -or ($objService.Status -eq 'Stopped')) {
            $intStopped++
        } else {
            $intStopped = 0
            if ($objService.Status -eq 'Running') {
                Stop-Service -Name 'CcmExec' -Force -NoWait -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
            }
        }
        if ($intStopped -lt 3) { Start-Sleep -Seconds 5 }
    }
    if ($intStopped -ge 3) { return }
    $objProcess = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction SilentlyContinue
    if (($null -ne $objProcess) -and ($objProcess.ProcessId -gt 0)) {
        Stop-Process -Id $objProcess.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

function Install-ChClient {
    # Runs ccmsetup and waits for it to end. Returns an object with Status and Message.
    param([hashtable]$Settings, [switch]$Force)
    $strArgument = Get-ChSetupArgument -Settings $Settings -Force:$Force
    if ($Settings.WhatIf) {
        return [pscustomobject]@{
            Status = 'Issue'
            Message = ('What if: run ccmsetup.exe {0}' -f $strArgument)
        }
    }
    $strFile = Get-ChSetupFile -Settings $Settings
    if (-not $strFile) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = 'No ccmsetup.exe was copied to the computer. Set the install source in Options.'
        }
    }
    if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = 'Client setup (ccmsetup) runs on the computer already. Wait for it to end, then scan again.'
        }
    }
    $intMinutes = 45
    if ($Settings.ContainsKey('SetupTimeoutMinutes')) { $intMinutes = [int]$Settings['SetupTimeoutMinutes'] }
    $strLog = Join-Path -Path $env:windir -ChildPath 'ccmsetup\Logs\ccmsetup.log'
    $strEnd = 'CcmSetup is exiting with return code (\d+)|CcmSetup failed with error code (0x[0-9A-Fa-f]+)'
    $dtmStart = Get-Date
    # The last end line before this run. Its time stamp makes it unique. A count of lines is not safe, because client
    # setup starts a new log file when the old one is full.
    $strBefore = ''
    if (Test-Path -LiteralPath $strLog) {
        $arrLine = @(Select-String -LiteralPath $strLog -Pattern $strEnd)
        if ($arrLine.Count -gt 0) { $strBefore = $arrLine[-1].Line }
    }
    Stop-ChClientService
    try {
        [void](Start-Process -FilePath $strFile -ArgumentList $strArgument -PassThru -ErrorAction Stop)
    } catch {
        Start-Service -Name 'CcmExec' -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = 'ccmsetup.exe did not start.'
            ErrorText = [string]$_.Exception.Message
        }
    }
    # ccmsetup starts its own service and ends. Wait until no ccmsetup process runs for 30 seconds.
    $intQuiet = 0
    while ((((Get-Date) - $dtmStart).TotalMinutes -lt $intMinutes) -and ($intQuiet -lt 3)) {
        Start-Sleep -Seconds 10
        if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) { $intQuiet = 0 } else { $intQuiet++ }
    }
    if ($intQuiet -lt 3) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('Client setup did not end in {0} minutes. It continues on the computer. Read %windir%\ccmsetup\Logs\ccmsetup.log.' -f $intMinutes)
        }
    }
    # The last end line of the log that this run added.
    $strCode = 'unknown'
    if (Test-Path -LiteralPath $strLog) {
        $arrLine = @(Select-String -LiteralPath $strLog -Pattern $strEnd)
        if (($arrLine.Count -gt 0) -and ($arrLine[-1].Line -cne $strBefore)) {
            $objMatch = $arrLine[-1].Matches[0]
            $strCode = $objMatch.Groups[1].Value
            if (-not $strCode) { $strCode = $objMatch.Groups[2].Value }
        }
    }
    if ($strCode -eq '7') {
        return [pscustomobject]@{
            Status = 'RebootRequired'
            Message = 'Client setup ended with return code 7. Restart the computer to finish the installation.'
        }
    }
    if ($strCode -ne '0') {
        # Setup did not replace the client. The client that is there must not stay stopped.
        Start-Service -Name 'CcmExec' -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('Client setup ended with return code {0}. Read %windir%\ccmsetup\Logs\ccmsetup.log.' -f $strCode)
        }
    }
    # The new client needs a moment before its service and its WMI namespace answer.
    $strVersion = ''
    for ($intTry = 0; ($intTry -lt 60) -and (-not $strVersion); $intTry++) {
        try {
            if ((Get-Service -Name 'CcmExec' -ErrorAction Stop).Status -eq 'Running') {
                $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
            }
        } catch {
            $strVersion = ''
        }
        if (-not $strVersion) { Start-Sleep -Seconds 5 }
    }
    if (-not $strVersion) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = 'Client setup ended with return code 0, but the client service or the root\ccm namespace does not answer.'
        }
    }
    [pscustomobject]@{
        Status = 'Repaired'
        Message = ('Client setup ended with return code 0. The client runs, version {0}.' -f $strVersion)
    }
}
