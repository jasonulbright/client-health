# Check definition of the ScriptBlock kind: the site assignment of the ConfigMgr client.
# Source: Microsoft Learn, client WMI classes. SMS_Authority (root\ccm) represents the site that
# manages the client: its Name is "SMS:<site code>" and CurrentManagementPoint is the current
# management point of the site. SMS_Client.GetAssignedSite returns the site code that the client
# is assigned to. The check reads only. A client with no site code or with no management point
# cannot get policy, so the finding needs a person: look at the client log files (LocationServices.log,
# ClientIDManagerStartup.log) and fix the assignment (boundary groups, Active Directory publishing,
# DNS or the site code of the client install).
# A client that is assigned to another site than the wanted client site has a repair: the SetAssignedSite method of
# SMS_Client (Microsoft Learn, SMS_Client class). The wanted client site is a value of its own. The site code of the SMS
# Provider is not used: a hierarchy has more than one primary site, and a client cannot be assigned to a central
# administration site.
@{
    Id = 'SiteAssignment'
    Name = 'Site Assignment'
    ColumnTitle = 'Site'
    Description = 'Checks that the ConfigMgr client is assigned to the wanted site code and has a current management point.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # WantedSiteCode: the site that the clients must have. Empty: no site is wanted and the check has no repair.
    Settings = @{
        WantedSiteCode = ''
    }
    Retest = $true
    StopsClient = $true
    RepairDescription = 'Assign the client to the wanted site with the SetAssignedSite method, then restart CcmExec.'
    ManualAction = 'Read LocationServices.log and ClientIDManagerStartup.log, two client log files. Check that the device is in a boundary group with a management point for the site, that the site code is right, and that DNS or Active Directory publishing gives the management point. Assign the site again with the SetAssignedSite method of the SMS_Client class, or reinstall the ConfigMgr client with a site code.'

    Test = {
        param([hashtable]$Settings)
        $strWanted = ([string]$Settings['WantedSiteCode']).Trim()
        if ($strWanted -notmatch '^[A-Za-z0-9]{3}$') { $strWanted = '' }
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

        try {
            $arrAuthority = @(Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Authority' -ErrorAction Stop)
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The SMS_Authority class in root\ccm did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $objAuthority = $arrAuthority | Where-Object -FilterScript { ([string]$_.Name) -like 'SMS:*' } | Select-Object -First 1
        $strAuthoritySite = ''
        $strManagementPoint = ''
        if ($null -ne $objAuthority) {
            $strAuthoritySite = ([string]$objAuthority.Name).Substring(4)
            $strManagementPoint = ([string]$objAuthority.CurrentManagementPoint).Trim()
        }

        # The assigned site from the client method (it only reads).
        $strAssignedSite = ''
        $strClientVersion = ''
        $boolAssignedKnown = $false
        try {
            $objAnswer = Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'GetAssignedSite' -ErrorAction Stop
            if ($null -ne $objAnswer.PSObject.Properties['sSiteCode']) {
                $strAssignedSite = ([string]$objAnswer.sSiteCode).Trim()
                $boolAssignedKnown = $true
            }
            $objClient = Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop
            $strClientVersion = [string]$objClient.ClientVersion
        } catch {
            $strAssignedSite = ''
        }

        $strSite = $strAssignedSite
        if (-not $strSite) { $strSite = $strAuthoritySite }
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        if (-not $strSite) {
            $listFinding.Add('the client has no assigned site code')
        }
        if (-not $strManagementPoint) {
            $listFinding.Add('the client has no current management point')
        }
        if ($strAssignedSite -and $strAuthoritySite -and ($strAssignedSite -ine $strAuthoritySite)) {
            $listFinding.Add(('the assigned site {0} is not the site of the authority {1}' -f $strAssignedSite, $strAuthoritySite))
        }
        # The repair needs the answer of the client about its assigned site, not only the site of the authority.
        $boolWrong = [bool]($strWanted -and $boolAssignedKnown -and ($strAssignedSite -ine $strWanted))
        if ($boolWrong -and $strAssignedSite) {
            $listFinding.Add(('the client is assigned to site {0}, not to {1}' -f $strAssignedSite, $strWanted))
        }
        if ($listFinding.Count -gt 0) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('Site assignment problem: {0}.' -f ($listFinding -join '; '))
                CanRepair = $boolWrong
                SiteCode = $strSite
                ManagementPoint = $strManagementPoint
            }
        }
        [pscustomobject]@{
            Status = 'Healthy'
            Message = ('The client is assigned to site {0}. The current management point is {1}.' -f $strSite, $strManagementPoint)
            CanRepair = $false
            SiteCode = $strSite
            ManagementPoint = $strManagementPoint
            ClientVersion = $strClientVersion
        }
    }

    Repair = {
        param([hashtable]$Settings)
        $strWanted = ([string]$Settings['WantedSiteCode']).Trim().ToUpperInvariant()
        if ($strWanted -notmatch '^[A-Z0-9]{3}$') {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'No wanted client site. Set it in Options.'
            }
        }
        if ($Settings.WhatIf) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('What if: assign the client to site {0} and restart CcmExec.' -f $strWanted)
            }
        }
        try {
            [void](Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'SetAssignedSite' -Arguments @{ sSiteCode = $strWanted } -ErrorAction Stop)
            Restart-Service -Name 'CcmExec' -Force -ErrorAction Stop
        } catch {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The site was not assigned.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        $strSite = ''
        for ($intTry = 0; ($intTry -lt 24) -and ($strSite -ine $strWanted); $intTry++) {
            Start-Sleep -Seconds 5
            try {
                $strSite = ([string](Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'GetAssignedSite' -ErrorAction Stop).sSiteCode).Trim()
            } catch {
                $strSite = ''
            }
        }
        if ($strSite -ine $strWanted) {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = ('The client is assigned to site "{0}", not to {1}.' -f $strSite, $strWanted)
            }
        }
        [pscustomobject]@{
            Status = 'Repaired'
            Message = ('The client is assigned to site {0}.' -f $strSite)
        }
    }
}
