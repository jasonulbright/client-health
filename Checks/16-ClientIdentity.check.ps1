# Check definition of the ScriptBlock kind: the identity of the ConfigMgr client.
# Source: Microsoft Learn: the client keeps its identity in %windir%\SMSCFG.ini and in the SMS certificate store of the computer;
# to give a computer a new identity, stop CcmExec, delete SMSCFG.ini and remove the certificates of that store ("How to deploy
# clients to Windows computers", prepare the client computer for imaging). The site side: SMS_R_System (SMSUniqueIdentifier).
@{
    Id = 'ClientIdentity'
    Name = 'Client Identity'
    ColumnTitle = 'Identity'
    Description = 'Finds a bad or duplicate client identity: no client ID or SMS certificates on the computer, or a client ID that another computer has too. Records of the site that are not proof are reported.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # SmsProvider and SiteCode come from Options. Without them, only the computer is checked.
    Settings = @{
        SmsProvider = ''
        SiteCode = ''
    }
    RepairDescription = 'Stop CcmExec, delete SMSCFG.ini and the certificates of the SMS store, and start CcmExec. The client makes a new identity and registers again. The site can keep the old record.'

    Retest = $true
    StopsClient = $true

    Test = {
        param([hashtable]$Settings)
        $null = $Settings
        if ($null -eq (Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue)) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client is not installed (no CcmExec service).'
                CanRepair = $false
            }
        }
        if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) {
            return [pscustomobject]@{ Status = 'NotRun'; Message = 'Client setup (ccmsetup) runs on the computer. Scan again when it ends.'; CanRepair = $false }
        }
        # A query that fails proves nothing about the identity. No answer, no repair.
        try {
            $objClient = Get-CimInstance -Namespace 'root\ccm' -ClassName 'CCM_Client' -ErrorAction Stop
            if ($null -eq $objClient) { throw 'CCM_Client has no instance.' }
            $intCertificate = 0
            if (Test-Path -Path 'Cert:\LocalMachine\SMS') { $intCertificate = @(Get-ChildItem -Path 'Cert:\LocalMachine\SMS' -ErrorAction Stop).Count }
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The client or its certificate store did not answer, so the identity is not known.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $strId = [string]$objClient.ClientId
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $boolBad = $false
        if ($strId -notmatch '^GUID:[0-9A-Fa-f-]{36}$') {
            $listFinding.Add('the client has no client ID')
            $boolBad = $true
        }
        if ($intCertificate -lt 2) {
            $listFinding.Add(('the SMS certificate store has {0} certificates, not the signing and the encryption certificate' -f $intCertificate))
            $boolBad = $true
        }
        # A client with an ID and certificates works. It writes SMSCFG.ini again, so this finding has no repair.
        if (-not (Test-Path -LiteralPath (Join-Path -Path $env:windir -ChildPath 'SMSCFG.ini'))) { $listFinding.Add('SMSCFG.ini is missing') }
        $strStatus = 'Healthy'
        $strMessage = ('Client ID {0}, {1} SMS certificates.' -f $strId, $intCertificate)
        if ($listFinding.Count -gt 0) {
            $strStatus = 'Issue'
            $strMessage = ('Client identity problem: {0}.' -f ($listFinding -join '; '))
        }
        [pscustomobject]@{
            Status = $strStatus
            Message = $strMessage
            CanRepair = $boolBad
            ClientId = $strId
            DeviceName = $env:COMPUTERNAME
        }
    }

    # Runs on the computer of the tool, not on the target: only the site knows the other records.
    # Query takes a WQL query and returns the records of the SMS Provider. Probe takes a computer name and returns the
    # name and the client ID that the computer has now.
    # A record of the site is not proof: an old record stays after a reinstall, a renamed computer keeps its old name in
    # the site until discovery, and two domains can have the same short name. The repair is offered only when another
    # computer answers now with the same client ID.
    Compare = {
        param($Answer, [hashtable]$Settings, [scriptblock]$Query, [scriptblock]$Probe, [object[]]$Peer)
        if ($null -eq $Answer.PSObject.Properties['ClientId']) { return $Answer }
        $strId = [string]$Answer.ClientId
        $strName = [string]$Answer.DeviceName
        if (($strId -notmatch '^GUID:[0-9A-Fa-f-]{36}$') -or ($strName -notmatch '^[A-Za-z0-9\-_]{1,63}$')) { return $Answer }
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $listConfirmed = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $boolTwin = $false
        $boolSite = [bool]($Settings['SmsProvider'] -and $Settings['SiteCode'])
        $strSiteNote = ''
        $arrSameId = @()
        if ($boolSite) {
            try {
                $arrRecord = @(& $Query ("SELECT Name, SMSUniqueIdentifier, Client, Obsolete FROM SMS_R_System WHERE SMSUniqueIdentifier='{0}' OR Name='{1}'" -f $strId, $strName))
            } catch {
                $boolSite = $false
                $strSiteNote = 'The site did not answer, so duplicate records were not checked.'
            }
        }
        if ($boolSite) {
            $arrSameId = @($arrRecord | Where-Object -FilterScript { $_.SMSUniqueIdentifier -eq $strId })
            $arrOther = @($arrSameId | Where-Object -FilterScript { $_.Name -ne $strName } | ForEach-Object -Process { [string]$_.Name } | Select-Object -Unique)
            foreach ($strOther in @($arrOther | Select-Object -First 5)) {
                $objOther = $null
                if (($null -ne $Probe) -and ($strOther -match '^[A-Za-z0-9\-_]{1,63}$')) {
                    try { $objOther = & $Probe $strOther } catch { $objOther = $null }
                }
                # The answer must come from a computer with that name: an old DNS record can lead to this computer.
                if (($null -ne $objOther) -and ([string]$objOther.ClientId -eq $strId) -and ([string]$objOther.Name -eq $strOther)) {
                    $listFinding.Add(('the computer {0} has the same client ID now' -f $strOther))
                    $listConfirmed.Add($strOther)
                    $boolTwin = $true
                } else {
                    $listFinding.Add(('the site has this client ID for {0}, which did not confirm it' -f $strOther))
                }
            }
            $intOwn = @($arrSameId | Where-Object -FilterScript { $_.Name -eq $strName }).Count
            if ($intOwn -gt 1) { $listFinding.Add(('the site has {0} records with this client ID' -f $intOwn)) }
            if (@($arrSameId | Where-Object -FilterScript { $_.Obsolete -eq 1 }).Count -gt 0) { $listFinding.Add('the site record of this client ID is obsolete') }
            $arrActive = @($arrRecord | Where-Object -FilterScript { ($_.Name -eq $strName) -and ($_.Client -eq 1) -and ($_.Obsolete -ne 1) })
            if ($arrActive.Count -gt 1) { $listFinding.Add(('the site has {0} client records that are not obsolete for the name {1}' -f $arrActive.Count, $strName)) }
        }
        # Peer has the answers of all computers of this scan. Another computer that answered with the same client ID is
        # proof, with or without a site. The site has one record for the two computers, with the name of the computer that
        # sent the last data, so the computer with that name gets this finding only here. It gets no repair: the repair
        # is for the other computer, and only one of the two must get a new identity.
        foreach ($objPeer in @($Peer)) {
            if (($null -eq $objPeer) -or ($null -eq $objPeer.PSObject.Properties['ClientId']) -or ($null -eq $objPeer.PSObject.Properties['DeviceName'])) { continue }
            $strPeer = [string]$objPeer.DeviceName
            if (([string]$objPeer.ClientId -ne $strId) -or ($strPeer -eq $strName) -or ($strPeer -notmatch '^[A-Za-z0-9\-_]{1,63}$') -or ($listConfirmed -contains $strPeer)) { continue }
            # The answer of the scan is the proof, so the finding that the computer did not confirm the ID goes.
            [void]$listFinding.Remove(('the site has this client ID for {0}, which did not confirm it' -f $strPeer))
            $listFinding.Add(('the computer {0} has the same client ID now' -f $strPeer))
            $listConfirmed.Add($strPeer)
        }
        if ($listFinding.Count -gt 0) {
            $strPrefix = ''
            if ($Answer.Status -eq 'Issue') { $strPrefix = '{0} ' -f $Answer.Message }
            $Answer.Status = 'Issue'
            $Answer.Message = ('{0}Client identity problem: {1}.' -f $strPrefix, ($listFinding -join '; '))
            if ($boolTwin) { $Answer.CanRepair = $true }
        } elseif ($boolSite -and ($arrSameId.Count -eq 0)) {
            $Answer.Message = ('{0} The site has no record with this client ID yet.' -f $Answer.Message)
        }
        if ($strSiteNote) { $Answer.Message = ('{0} {1}' -f $Answer.Message, $strSiteNote) }
        $Answer
    }
    Repair = {
        param([hashtable]$Settings)
        if ($Settings.WhatIf) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = 'What if: stop CcmExec, delete SMSCFG.ini and the certificates of the SMS store, and start CcmExec.'
            }
        }
        $strOld = ''
        try {
            $strOld = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'CCM_Client' -ErrorAction Stop).ClientId
        } catch {
            $strOld = ''
        }
        try {
            Stop-Service -Name 'CcmExec' -Force -ErrorAction Stop
            $strFile = Join-Path -Path $env:windir -ChildPath 'SMSCFG.ini'
            if (Test-Path -LiteralPath $strFile) { Remove-Item -LiteralPath $strFile -Force -ErrorAction Stop }
            Get-ChildItem -Path 'Cert:\LocalMachine\SMS' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction Stop
            Start-Service -Name 'CcmExec' -ErrorAction Stop
        } catch {
            Start-Service -Name 'CcmExec' -ErrorAction SilentlyContinue
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The identity was not reset.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        $strNew = ''
        for ($intTry = 0; $intTry -lt 60; $intTry++) {
            Start-Sleep -Seconds 5
            try {
                $strNew = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'CCM_Client' -ErrorAction Stop).ClientId
            } catch {
                $strNew = ''
            }
            if (($strNew -match '^GUID:') -and (@(Get-ChildItem -Path 'Cert:\LocalMachine\SMS' -ErrorAction SilentlyContinue).Count -ge 2)) { break }
        }
        if ($strNew -notmatch '^GUID:') {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'CcmExec started, but the client has no new client ID. Read ClientIDManagerStartup.log.'
            }
        }
        [pscustomobject]@{
            Status = 'Repaired'
            Message = ('The client has the client ID {0}. Before the repair: {1}.' -f $strNew, $strOld)
        }
    }
}
