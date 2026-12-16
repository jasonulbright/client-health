# Check definition of the ScriptBlock kind: a ConfigMgr client that is stuck in provisioning mode.
# Source: Microsoft Learn, "Provisioning Mode" (Configuration Manager OS deployment).
# During an OS deployment task sequence the client is in provisioning mode and does not process
# policy. If the task sequence fails, the client can stay in this mode. The state is the value
# ProvisioningMode (true or false) of HKLM\SOFTWARE\Microsoft\CCM\CcmExec, and the time of the start
# is ProvisioningEnabledTime (Unix time, UTC). The client leaves the mode alone after 48 hours
# (ProvisioningMaxMinutes). The documented repair is the SMS_Client method
# SetClientProvisioningMode (parameter bEnable) with $false. Learn warns that a change of the
# registry value alone does not take the client out of the mode, so this check never writes it.
@{
    Id = 'ProvisioningMode'
    Name = 'Provisioning Mode'
    ColumnTitle = 'Provisioning'
    Description = 'Finds a ConfigMgr client that is in provisioning mode for longer than a task sequence needs, so that it does not process policy.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # Change these with -CheckParameter @{ ProvisioningMode = @{ MinHours = 0 } }.
    # MinHours: hours in provisioning mode before it is a problem. A task sequence sets the mode while
    # it runs. The 4 hours is the limit that this app sets; Learn names only the client time-out of 48 hours.
    # RegistryPath: the key with the values ProvisioningMode and ProvisioningEnabledTime.
    Settings = @{
        MinHours = 4
        RegistryPath = 'HKLM:\SOFTWARE\Microsoft\CCM\CcmExec'
    }
    RepairDescription = 'Take the client out of provisioning mode with the SetClientProvisioningMode method of the SMS_Client class.'
    ManualAction = 'Run Invoke-CimMethod -Namespace root\ccm -ClassName SMS_Client -MethodName SetClientProvisioningMode -Arguments @{ bEnable = $false } on the device. Do not change the registry value. If this fails, reinstall the ConfigMgr client.'

    Test = {
        param([hashtable]$Settings)
        $dblMinHours = 4
        $strPath = 'HKLM:\SOFTWARE\Microsoft\CCM\CcmExec'
        if ($Settings.ContainsKey('MinHours')) { $dblMinHours = [double]$Settings['MinHours'] }
        if ($Settings.ContainsKey('RegistryPath')) { $strPath = [string]$Settings['RegistryPath'] }

        try {
            $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction Stop
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The list of services did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        if ($null -eq $objService) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client is not installed (no CcmExec service).'
                CanRepair = $false
            }
        }
        if (-not (Test-Path -LiteralPath $strPath)) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client has no CcmExec registry key.'
                CanRepair = $false
            }
        }
        try {
            $objKey = Get-ItemProperty -LiteralPath $strPath -ErrorAction Stop
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The CcmExec registry key did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }

        $strMode = ''
        if ($null -ne $objKey.PSObject.Properties['ProvisioningMode']) {
            $strMode = ([string]$objKey.ProvisioningMode).Trim()
        }
        if ($strMode -ine 'true') {
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = 'The client is not in provisioning mode.'
                ProvisioningMode = $false
                CanRepair = $false
            }
        }

        # The time of the start: Unix time in seconds, UTC.
        $dtStart = $null
        $dblHours = $null
        if ($null -ne $objKey.PSObject.Properties['ProvisioningEnabledTime']) {
            $lngSeconds = [int64]0
            if ([int64]::TryParse(([string]$objKey.ProvisioningEnabledTime), [ref]$lngSeconds) -and ($lngSeconds -gt 0)) {
                $dtStart = (New-Object -TypeName 'System.DateTime' -ArgumentList 1970, 1, 1, 0, 0, 0, ([System.DateTimeKind]::Utc)).AddSeconds($lngSeconds)
                $dblHours = [math]::Round(((Get-Date).ToUniversalTime() - $dtStart).TotalHours, 1)
            }
        }
        $strStart = 'an unknown time'
        if ($null -ne $dtStart) { $strStart = ('{0} UTC' -f $dtStart.ToString('yyyy-MM-dd HH:mm')) }

        if (($null -ne $dblHours) -and ($dblHours -lt $dblMinHours)) {
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = ('The client is in provisioning mode since {0} ({1} {3}). A task sequence can be running. It is a problem after {2} {4}.' -f $strStart, $dblHours, $dblMinHours, $(if ($dblHours -eq 1) { 'hour' } else { 'hours' }), $(if ($dblMinHours -eq 1) { 'hour' } else { 'hours' }))
                ProvisioningMode = $true
                Hours = $dblHours
                CanRepair = $false
            }
        }

        # The repair needs the method on the SMS_Client class.
        $boolMethod = $false
        try {
            $objClass = Get-CimClass -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop
            $boolMethod = (@($objClass.CimClassMethods | Where-Object -FilterScript { $_.Name -eq 'SetClientProvisioningMode' }).Count -gt 0)
        } catch {
            $boolMethod = $false
        }
        $strMessage = ('The client has been in provisioning mode since {0}.' -f $strStart)
        if ($null -ne $dblHours) {
            $strMessage = ('The client has been in provisioning mode since {0} ({1} {3}; limit {2} {4}).' -f $strStart, $dblHours, $dblMinHours, $(if ($dblHours -eq 1) { 'hour' } else { 'hours' }), $(if ($dblMinHours -eq 1) { 'hour' } else { 'hours' }))
        }
        if (-not $boolMethod) {
            $strMessage = ('{0} The SMS_Client method to leave the mode is not there.' -f $strMessage)
        }
        if ($null -eq $dblHours) {
            $strMessage = ('{0} The start time is not known, so the check does not leave the mode on its own.' -f $strMessage)
        }
        [pscustomobject]@{
            Status = 'Issue'
            Message = $strMessage
            ProvisioningMode = $true
            Hours = $dblHours
            CanRepair = ($boolMethod -and ($null -ne $dblHours))
        }
    }

    Repair = {
        param([hashtable]$Settings)
        $strPath = 'HKLM:\SOFTWARE\Microsoft\CCM\CcmExec'
        if ($Settings.ContainsKey('RegistryPath')) { $strPath = [string]$Settings['RegistryPath'] }

        $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction SilentlyContinue
        if ($null -eq $objService) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client is not installed (no CcmExec service).'
            }
        }
        $strMode = ''
        $objKey = Get-ItemProperty -LiteralPath $strPath -ErrorAction SilentlyContinue
        if (($null -ne $objKey) -and ($null -ne $objKey.PSObject.Properties['ProvisioningMode'])) {
            $strMode = ([string]$objKey.ProvisioningMode).Trim()
        }
        if ($strMode -ine 'true') {
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = 'The client is not in provisioning mode.'
            }
        }
        # A task sequence can have started after the scan. The limit of the check applies again.
        $dblMinHours = 4
        if ($Settings.ContainsKey('MinHours')) { $dblMinHours = [double]$Settings['MinHours'] }
        $dblHours = $null
        if ($null -ne $objKey.PSObject.Properties['ProvisioningEnabledTime']) {
            $lngSeconds = [int64]0
            if ([int64]::TryParse(([string]$objKey.ProvisioningEnabledTime), [ref]$lngSeconds) -and ($lngSeconds -gt 0)) {
                $dblHours = [math]::Round(((Get-Date).ToUniversalTime() - (New-Object -TypeName 'System.DateTime' -ArgumentList 1970, 1, 1, 0, 0, 0, ([System.DateTimeKind]::Utc)).AddSeconds($lngSeconds)).TotalHours, 1)
            }
        }
        if (($null -eq $dblHours) -or ($dblHours -lt $dblMinHours)) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The client is in provisioning mode for less than the limit, or the start time is not known. The mode was not changed.'
            }
        }
        if ($Settings.WhatIf) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = 'What if: call SetClientProvisioningMode with bEnable = false on the SMS_Client class.'
            }
        }
        try {
            $null = Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'SetClientProvisioningMode' -Arguments @{ bEnable = $false } -ErrorAction Stop
        } catch {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The SetClientProvisioningMode method failed.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        # The client can write the value a moment after the method returns.
        $strAfter = 'true'
        for ($intTry = 0; $intTry -lt 10; $intTry++) {
            $objAfter = Get-ItemProperty -LiteralPath $strPath -ErrorAction SilentlyContinue
            $strAfter = ''
            if (($null -ne $objAfter) -and ($null -ne $objAfter.PSObject.Properties['ProvisioningMode'])) {
                $strAfter = ([string]$objAfter.ProvisioningMode).Trim()
            }
            if ($strAfter -ine 'true') { break }
            Start-Sleep -Seconds 1
        }
        if ($strAfter -ieq 'true') {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The client is still in provisioning mode after the method ran. Reinstall the ConfigMgr client.'
            }
        }
        [pscustomobject]@{
            Status = 'Repaired'
            Message = 'The client left provisioning mode.'
        }
    }
}
