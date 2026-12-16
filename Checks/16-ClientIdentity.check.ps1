# Check definition of the ScriptBlock kind: the identity of the ConfigMgr client.
# Source: Microsoft Learn: the client keeps its identity in %windir%\SMSCFG.ini and in the SMS certificate store of the computer;
# to give a computer a new identity, stop CcmExec, delete SMSCFG.ini and remove the certificates of that store ("How to deploy
# clients to Windows computers", prepare the client computer for imaging). The site side: SMS_R_System (SMSUniqueIdentifier).
@{
    Id = 'ClientIdentity'
    Name = 'Client identity'
    ColumnTitle = 'Identity'
    Description = 'Finds a bad or duplicate client identity: no client ID or SMS certificates on the computer, or a client ID that the site has for another computer or in more than one record.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # SmsProvider and SiteCode come from Options. Without them, only the computer is checked.
    Settings = @{
        SmsProvider = ''
        SiteCode = ''
    }
    RepairDescription = 'Stop CcmExec, delete SMSCFG.ini and the certificates of the SMS store, and start CcmExec. The client makes a new identity and registers again. The site can keep the old record.'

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
        $strId = ''
        try {
            $strId = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'CCM_Client' -ErrorAction Stop).ClientId
        } catch {
            $strId = ''
        }
        $intCertificate = @(Get-ChildItem -Path 'Cert:\LocalMachine\SMS' -ErrorAction SilentlyContinue).Count
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        if (-not (Test-Path -LiteralPath (Join-Path -Path $env:windir -ChildPath 'SMSCFG.ini'))) { $listFinding.Add('SMSCFG.ini is missing') }
        if ($strId -notmatch '^GUID:[0-9A-Fa-f-]{36}$') { $listFinding.Add('the client has no client ID') }
        if ($intCertificate -lt 2) { $listFinding.Add(('the SMS certificate store has {0} certificates, not the signing and the encryption certificate' -f $intCertificate)) }
        $strStatus = 'Healthy'
        $strMessage = ('Client ID {0}, {1} SMS certificates.' -f $strId, $intCertificate)
        if ($listFinding.Count -gt 0) {
            $strStatus = 'Issue'
            $strMessage = ('Client identity problem: {0}.' -f ($listFinding -join '; '))
        }
        [pscustomobject]@{
            Status = $strStatus
            Message = $strMessage
            CanRepair = ($listFinding.Count -gt 0)
            ClientId = $strId
            DeviceName = $env:COMPUTERNAME
        }
    }

    # Runs on the computer of the tool, not on the target: only the site knows the other records.
    # Query takes a WQL query and returns the records of the SMS Provider.
    Compare = {
        param($Answer, [hashtable]$Settings, [scriptblock]$Query)
        if ((-not $Settings['SmsProvider']) -or (-not $Settings['SiteCode'])) { return $Answer }
        if ($null -eq $Answer.PSObject.Properties['ClientId']) { return $Answer }
        $strId = [string]$Answer.ClientId
        $strName = [string]$Answer.DeviceName
        if (($strId -notmatch '^GUID:[0-9A-Fa-f-]{36}$') -or ($strName -notmatch '^[A-Za-z0-9\-_]{1,63}$')) { return $Answer }
        try {
            $arrRecord = @(& $Query ("SELECT Name, SMSUniqueIdentifier, Client, Obsolete FROM SMS_R_System WHERE SMSUniqueIdentifier='{0}' OR Name='{1}'" -f $strId, $strName))
        } catch {
            $Answer.Message = ('{0} The site did not answer, so duplicate records were not checked.' -f $Answer.Message)
            return $Answer
        }
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $arrSameId = @($arrRecord | Where-Object -FilterScript { $_.SMSUniqueIdentifier -eq $strId })
        $arrOther = @($arrSameId | Where-Object -FilterScript { $_.Name -ne $strName } | ForEach-Object -Process { $_.Name })
        if ($arrOther.Count -gt 0) { $listFinding.Add(('the site has this client ID for another computer: {0}' -f ($arrOther -join ', '))) }
        if (($arrSameId.Count - $arrOther.Count) -gt 1) { $listFinding.Add(('the site has {0} records with this client ID' -f $arrSameId.Count)) }
        if (@($arrSameId | Where-Object -FilterScript { $_.Obsolete -eq 1 }).Count -gt 0) { $listFinding.Add('the site record of this client ID is obsolete') }
        $arrActive = @($arrRecord | Where-Object -FilterScript { ($_.Name -eq $strName) -and ($_.Client -eq 1) -and ($_.Obsolete -ne 1) })
        if ($arrActive.Count -gt 1) { $listFinding.Add(('the site has {0} client records that are not obsolete for the name {1}' -f $arrActive.Count, $strName)) }
        if ($listFinding.Count -gt 0) {
            $strPrefix = ''
            if ($Answer.Status -eq 'Issue') { $strPrefix = '{0} ' -f $Answer.Message }
            $Answer.Status = 'Issue'
            $Answer.Message = ('{0}Client identity problem: {1}.' -f $strPrefix, ($listFinding -join '; '))
            $Answer.CanRepair = $true
        } elseif ($arrSameId.Count -eq 0) {
            $Answer.Message = ('{0} The site has no record with this client ID yet.' -f $Answer.Message)
        }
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
