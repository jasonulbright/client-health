# Check definition of the ScriptBlock kind: the local database of the ConfigMgr client.
# Source: Microsoft Learn, "Client health checks": the client keeps its data in SQL Server Compact Edition (CE); the
# remediation of a database that is not healthy is a new installation of the client. ccmeval writes the result of each check
# to %windir%\CCM\CcmEvalReport.xml, and the component CcmSqlCE writes to CcmSqlCE.log ("Log file reference").
$strSetup = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\Scripts\ClientSetup.ps1') -Raw

@{
    Id = 'ClientDatabase'
    Name = 'Client Database'
    ColumnTitle = 'Client Database'
    Description = 'Finds a damaged local database of the ConfigMgr client: missing .sdf files, SQL CE errors in CcmSqlCE.log, and the database check of ccmeval.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # ErrorDays: errors in CcmSqlCE.log that are younger than this number of days count.
    Settings = @{
        ErrorDays = 7
        InstallSource = ''
        ManagementPoint = ''
        WantedSiteCode = ''
        SetupTimeoutMinutes = 45
    }
    Retest = $true
    StopsClient = $true
    Stage = 'InstallSource'
    RepairDescription = 'Install the client again with ccmsetup.exe /forceinstall. This makes a new local database.'
    ManualAction = 'Set the SMS Provider and the site code, or the install source, in Options. Then scan again.'

    Test = {
        param([hashtable]$Settings)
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
        $objKey = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\SMS\Client\Configuration\Client Properties' -ErrorAction SilentlyContinue
        $strClient = Join-Path -Path $env:windir -ChildPath 'CCM'
        if (($null -ne $objKey) -and ($null -ne $objKey.PSObject.Properties['Local SMS Path'])) { $strClient = ([string]$objKey.'Local SMS Path').TrimEnd('\') }
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        # A reinstall needs certain evidence: a database file is missing, or ccmeval fails the database now. Lines in
        # the log and an old report only report.
        $boolCertain = $false
        foreach ($strName in @('CcmStore.sdf', 'InventoryStore.sdf', 'StateMessageStore.sdf')) {
            $objFile = Get-Item -LiteralPath (Join-Path -Path $strClient -ChildPath $strName) -ErrorAction SilentlyContinue
            if (($null -eq $objFile) -or ($objFile.Length -eq 0)) {
                $listFinding.Add(('{0} is missing or empty' -f $strName))
                $boolCertain = $true
            }
        }
        $strReport = Join-Path -Path $strClient -ChildPath 'CcmEvalReport.xml'
        $intDays = 7
        if ($Settings.ContainsKey('ErrorDays')) { $intDays = [int]$Settings['ErrorDays'] }
        if (Test-Path -LiteralPath $strReport) {
            # A report that is older than the database, or than ErrorDays, says nothing about the database of now.
            $dtmReport = (Get-Item -LiteralPath $strReport).LastWriteTime
            $objStore = Get-Item -LiteralPath (Join-Path -Path $strClient -ChildPath 'CcmStore.sdf') -ErrorAction SilentlyContinue
            $boolCurrent = ($dtmReport -ge (Get-Date).AddDays(-$intDays)) -and (($null -eq $objStore) -or ($dtmReport -ge $objStore.CreationTime))
            try {
                [xml]$xmlReport = Get-Content -LiteralPath $strReport -Raw -ErrorAction Stop
                $objNode = $xmlReport.SelectSingleNode('//*[local-name()="HealthCheck"][@ID="7B9F8FF6-EDF7-42CA-A67F-073A2E161C19"]')
                if ($boolCurrent -and ($null -ne $objNode) -and (@('Passed', 'Not Applicable', 'Not Yet Evaluated') -notcontains $objNode.InnerText)) {
                    $listFinding.Add(('the database check of ccmeval says: {0}' -f $objNode.InnerText))
                    if ($objNode.InnerText -eq 'Failed') { $boolCertain = $true }
                }
            } catch {
                $listFinding.Add('CcmEvalReport.xml is not readable')
            }
        }
        $strLog = Join-Path -Path $strClient -ChildPath 'Logs\CcmSqlCE.log'
        $intError = 0
        if (Test-Path -LiteralPath $strLog) {
            $dtmLimit = (Get-Date).AddDays(-$intDays)
            # Errors that are older than the database file belong to a database that was replaced.
            $objStore = Get-Item -LiteralPath (Join-Path -Path $strClient -ChildPath 'CcmStore.sdf') -ErrorAction SilentlyContinue
            if (($null -ne $objStore) -and ($objStore.CreationTime -gt $dtmLimit)) { $dtmLimit = $objStore.CreationTime }
            foreach ($objMatch in @(Select-String -LiteralPath $strLog -Pattern '<time="(\d+:\d+:\d+)[^"]*" date="(\d\d-\d\d-\d{4})"[^>]*type="3"')) {
                $strStamp = '{0} {1}' -f $objMatch.Matches[0].Groups[2].Value, $objMatch.Matches[0].Groups[1].Value
                $dtmLine = [datetime]::ParseExact($strStamp, 'MM-dd-yyyy H:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
                # 0x80041002 is the WMI "not found" code that a new client writes while it makes its objects.
                if (($dtmLine -ge $dtmLimit) -and ($objMatch.Line -notmatch 'Error 0x80041002')) { $intError++ }
            }
        }
        if ($intError -gt 0) { $listFinding.Add(('CcmSqlCE.log has {0} SQL CE error lines' -f $intError)) }
        if ($listFinding.Count -gt 0) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('Client database problem: {0}.' -f ($listFinding -join '; '))
                CanRepair = $boolCertain -and [bool]([string]$Settings['InstallSource'] + [string]$Settings['ManagementPoint'])
                ErrorCount = $intError
            }
        }
        [pscustomobject]@{
            Status = 'Healthy'
            Message = 'The database files are present and there are no new SQL CE errors.'
            CanRepair = $false
        }
    }

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strSetup`nInstall-ChClient -Settings `$Settings -Force")
}
