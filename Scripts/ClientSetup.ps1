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

function Test-ChSetupSignature {
    # An empty text when the file has a valid Authenticode signature from Microsoft Corporation, else the reason. ccmsetup.exe
    # runs as SYSTEM, so a file that was changed, or that another publisher signed, must not run.
    param([string]$Path)
    try {
        $objSignature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    } catch {
        return ('The signature of ccmsetup.exe cannot be read: {0}' -f $_.Exception.Message)
    }
    if ([string]$objSignature.Status -ne 'Valid') {
        return ('The signature of ccmsetup.exe is {0}.' -f [string]$objSignature.Status)
    }
    $strSubject = ''
    if ($null -ne $objSignature.SignerCertificate) { $strSubject = [string]$objSignature.SignerCertificate.Subject }
    if ($strSubject -notmatch '(^|,\s*)CN="?Microsoft Corporation"?(,|$)') {
        return 'The file ccmsetup.exe is not signed by Microsoft.'
    }
    ''
}

function Get-ChInstallLine {
    # The command line of the last successful installation, or an empty text.
    $objKey = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\CCMSetup' -ErrorAction SilentlyContinue
    if (($null -eq $objKey) -or ($null -eq $objKey.PSObject.Properties['LastSuccessfulInstallParams'])) { return '' }
    [string]$objKey.LastSuccessfulInstallParams
}

function Get-ChKeptSetting {
    # The parameters and properties of the last installation that a new installation must keep. Only the names that
    # Microsoft Learn documents are passed on, each with a value of the expected form. Lost has the names of the
    # settings that cannot be kept.
    param([string]$Line)
    $listParameter = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $listProperty = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $listLost = New-Object -TypeName 'System.Collections.Generic.List[string]'
    # These say how that run installed, or setup gets them again. SMSSITECODE has its own rule.
    $arrNoParameter = @('mp', 'source', 'runservice', 'service', 'noservice', 'forceinstall', 'logon', 'forcereboot', 'retry',
        'downloadtimeout', 'bitspriority', 'ignoreskipupgrade', 'autoupgrade')
    # CCMCERTID, CCMHTTPSSTATE and CCMPKICERTOPTIONS are written by setup itself.
    $arrNoProperty = @('SMSSITECODE', 'CCMCERTID', 'CCMHTTPSSTATE', 'CCMPKICERTOPTIONS', 'PROVISIONTS', 'SMSCONFIGSOURCE',
        'UPGRADETOLATEST', 'RESETKEYINFORMATION', 'SITEREASSIGN', 'CCMALLOWSILENTREBOOT')
    $hashForm = @{}
    foreach ($strName in @('CCMHTTPPORT', 'CCMHTTPSPORT', 'SMSCACHESIZE', 'CCMFIRSTCERT', 'CCMLOGLEVEL', 'CCMLOGMAXSIZE',
            'CCMLOGMAXHISTORY', 'CCMDEBUGLOGGING', 'CCMEVALINTERVAL', 'CCMEVALHOUR', 'CCMCERTNAMECHECK', 'CCMALWAYSINF', 'MANAGEDINSTALLER')) {
        $hashForm[$strName] = '^\d{1,10}$'
    }
    # Client push sets INSTALL=ALL.
    $hashForm['INSTALL'] = '^ALL$'
    foreach ($strName in @('CCMENABLELOGGING', 'DISABLESITEOPT', 'DISABLECACHEOPT', 'NOTIFYONLY', 'IGNOREAPPVVERSIONCHECK')) {
        $hashForm[$strName] = '^(TRUE|FALSE|0|1)$'
    }
    foreach ($strName in @('FSP', 'DNSSUFFIX', 'SMSMP', 'SMSMPLIST', 'CCMHOSTNAME', 'AADRESOURCEURI')) {
        $hashForm[$strName] = '^[A-Za-z0-9._:/;\-]+$'
    }
    foreach ($strName in @('AADCLIENTAPPID', 'AADTENANTID')) { $hashForm[$strName] = '^[0-9A-Fa-f\-]{36}$' }
    foreach ($strName in @('CCMCERTSTORE', 'CCMCERTSEL', 'CCMCERTISSUERS', 'CCMADMINS', 'CCMINSTALLDIR', 'SMSCACHEDIR',
            'SMSCACHEFLAGS', 'SMSPUBLICROOTKEY')) {
        $hashForm[$strName] = '^[^"\x00-\x1F]*[^"\x00-\x1F\\]$'
    }
    foreach ($objMatch in [regex]::Matches($Line, '(?:[^\s"]|"[^"]*"?)+')) {
        $strToken = $objMatch.Value -replace '^"(.*)"$', '$1'
        if (-not $strToken) { continue }
        if ($strToken -match '^/([A-Za-z]+)(?::(.*))?$') {
            $strName = $Matches[1]
            $strValue = ([string]$Matches[2]) -replace '^"(.*)"$', '$1'
            if ($arrNoParameter -contains $strName) { continue }
            # Client push gives its own settings file in the ccmsetup folder. The line has its settings as properties too.
            if (($strName -eq 'config') -and (@('MobileClient.tcf', 'MobileClientUnicode.tcf' | ForEach-Object -Process { $_; Join-Path -Path $env:windir -ChildPath "ccmsetup\$_" }) -contains $strValue)) { continue }
            if ((@('UsePKICert', 'NoCRLCheck', 'AllowMetered') -contains $strName) -and (-not $strValue)) {
                $listParameter.Add('/{0}' -f $strName)
            } elseif (($strName -eq 'AlwaysExcludeUpgrade') -and ($strValue -match '^(TRUE|FALSE)$')) {
                $listParameter.Add(('/{0}:{1}' -f $strName, $strValue))
            } elseif (($strName -eq 'ExcludeFeatures') -and ($strValue -eq 'ClientUI')) {
                $listParameter.Add(('/{0}:{1}' -f $strName, $strValue))
            } elseif (($strName -eq 'skipprereq') -and ($strValue -match '^[A-Za-z0-9._;\-]+$')) {
                $listParameter.Add(('/{0}:{1}' -f $strName, $strValue))
            } else {
                $listLost.Add('/{0}' -f $strName)
            }
            continue
        }
        if ($strToken -match '^([A-Za-z]+)=(.*)$') {
            $strName = $Matches[1].ToUpperInvariant()
            $strValue = $Matches[2] -replace '^"(.*)"$', '$1'
            if (($arrNoProperty -contains $strName) -or (-not $strValue)) { continue }
            if (@('CCMINSTALLDIR', 'SMSCACHEDIR') -contains $strName) { $strValue = $strValue.TrimEnd('\') }
            if ((-not $hashForm.ContainsKey($strName)) -or ($strValue -notmatch $hashForm[$strName])) {
                $listLost.Add($strName)
                continue
            }
            if ($strValue -notmatch '^[A-Za-z0-9._\\:/\-]+$') { $strValue = '"{0}"' -f $strValue }
            # A line can have a property two times, in different case. The last value counts, as for Windows Installer.
            $intAt = $listProperty.FindIndex([Predicate[string]] { param($strKept) $strKept.StartsWith("$strName=") })
            if ($intAt -ge 0) {
                $listProperty[$intAt] = '{0}={1}' -f $strName, $strValue
            } else {
                $listProperty.Add(('{0}={1}' -f $strName, $strValue))
            }
            continue
        }
        if (($strToken -match 'ccmsetup\.exe$') -or ($strToken -eq 'CCMALLOWSILENTREBOOT')) { continue }
        # An unknown text is not repeated in the message: it can be a part of a secret.
        $listLost.Add('a text that is not a parameter or a property')
    }
    [pscustomobject]@{ Parameter = $listParameter.ToArray(); Property = $listProperty.ToArray(); Lost = @($listLost | Select-Object -Unique) }
}

function Get-ChBusyReason {
    # Why CcmExec must not stop now, or an empty text. A stop ends a task sequence or an installation in the middle.
    if (@(Get-Process -Name 'TSManager', 'TsmBootstrap' -ErrorAction SilentlyContinue).Count -gt 0) { return 'a task sequence runs' }
    try {
        # EvaluationState (Microsoft Learn): applications and programs 11 and 12 enforce, software updates 7 installs
        # and 11 verifies.
        foreach ($objClass in @(@{ Name = 'CCM_Application'; State = @(11, 12) }, @{ Name = 'CCM_Program'; State = @(11, 12) },
                @{ Name = 'CCM_SoftwareUpdate'; State = @(7, 11) })) {
            try {
                $arrItem = @(Get-CimInstance -Namespace 'root\ccm\ClientSDK' -ClassName $objClass.Name -ErrorAction Stop)
            } catch {
                if ($objClass.Name -ne 'CCM_Program') { throw }
                # CCM_Program gives no list while no user is logged on to the computer (CCMSDKProvider.log: "Failed to
                # check whether the caller is the default logged on user"). The software distribution agent then says
                # whether a program runs: a request that runs has the state Running or a process.
                $arrItem = @()
                foreach ($objRequest in @(Get-CimInstance -Namespace 'root\ccm\SoftMgmtAgent' -ClassName 'CCM_ExecutionRequestEx' -ErrorAction Stop)) {
                    if (([string]$objRequest.State -eq 'Running') -or ([string]$objRequest.RunningState -eq 'Running') -or ([int]$objRequest.ProcessID -gt 0)) {
                        return 'the client installs software'
                    }
                }
            }
            foreach ($objItem in $arrItem) {
                if (($null -ne $objItem.PSObject.Properties['EvaluationState']) -and ($objClass.State -contains [int]$objItem.EvaluationState)) {
                    return 'the client installs software'
                }
            }
        }
    } catch {
        # A broken client does not answer and installs nothing. A client that answers must also give these lists.
        try {
            $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
        } catch {
            $strVersion = ''
        }
        if ($strVersion) { return 'the client did not say whether it installs software' }
    }
    ''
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
    $strLast = Get-ChInstallLine
    $objKept = Get-ChKeptSetting -Line $strLast
    foreach ($strParameter in $objKept.Parameter) { $listArgument.Add($strParameter) }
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
    foreach ($strProperty in $objKept.Property) { $listArgument.Add($strProperty) }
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
    # A new installation that drops a setting can cut the client off from its site. Then there is no automatic repair.
    $arrLost = @((Get-ChKeptSetting -Line (Get-ChInstallLine)).Lost)
    $strArgument = Get-ChSetupArgument -Settings $Settings -Force:$Force
    if (($strArgument -match 'SMSSITECODE=AUTO\b') -and ($strArgument -match '\bCCMHOSTNAME=')) { $arrLost += 'CCMHOSTNAME without a site code' }
    if ($arrLost.Count -gt 0) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('Nothing was changed. The last installation has settings that a new installation cannot keep: {0}. Install the client by hand with its settings.' -f ($arrLost -join ', '))
        }
    }
    if ($Settings.WhatIf) {
        # The dry run tests the signature of a file that is there. It starts nothing.
        $strStaged = ''
        try { $strStaged = [string](Get-ChSetupFile -Settings $Settings) } catch { $strStaged = '' }
        if ($strStaged) {
            $strUnsigned = Test-ChSetupSignature -Path $strStaged
            if ($strUnsigned) {
                return [pscustomobject]@{
                    Status = 'Issue'
                    Message = ('What if: ccmsetup.exe does not run. Reason: {0}' -f $strUnsigned)
                }
            }
        }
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
    # Nothing runs, and the client service stays up, when the file has no valid Microsoft signature.
    $strUnsigned = Test-ChSetupSignature -Path $strFile
    if ($strUnsigned) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('Nothing was changed. Reason: {0} Copy ccmsetup.exe from the site again.' -f $strUnsigned)
        }
    }
    $strBusy = Get-ChBusyReason
    if ($strBusy) {
        return [pscustomobject]@{
            Status = 'RepairFailed'
            Message = ('Nothing was changed: {0} on the computer. Repair again when it ends.' -f $strBusy)
        }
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
