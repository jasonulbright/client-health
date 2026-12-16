# Check definition of the ScriptBlock kind: the age of the last hardware inventory report.
# Source: Microsoft Learn. The class InventoryActionStatus in root\ccm\InvAgt keeps the state of each
# inventory action: LastReportDate is the date and time of the last report. The inventory action id
# of hardware inventory is {00000000-0000-0000-0000-000000000001} (InventoryAction class). The
# repair is the SMS_Client method TriggerSchedule with the same schedule id (Learn lists it as
# "Hardware Inventory"). The default hardware inventory schedule of the client settings is every
# 7 days, so 7 days is the default limit.
@{
    Id = 'InventoryAge'
    Name = 'Inventory age'
    ColumnTitle = 'Inventory'
    Description = 'Finds a ConfigMgr client whose last hardware inventory report is older than the limit.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # Change this with -CheckParameter @{ InventoryAge = @{ MaxDays = 3 } }.
    # MaxDays: days that the last hardware inventory report can be old (0 = off).
    Settings = @{
        MaxDays = 7
    }
    RepairDescription = 'Ask the client to run hardware inventory now (TriggerSchedule of the SMS_Client class).'
    ManualAction = 'Run a hardware inventory cycle in the Configuration Manager control panel (Actions), then read InventoryAgent.log, a client log file.'

    Test = {
        param([hashtable]$Settings)
        $dblMaxDays = 7
        if ($Settings.ContainsKey('MaxDays')) { $dblMaxDays = [double]$Settings['MaxDays'] }
        if ($dblMaxDays -le 0) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'MaxDays is 0, so nothing is checked. Set a number of days.'
                CanRepair = $false
            }
        }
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
            $objStatus = Get-CimInstance -Namespace 'root\ccm\InvAgt' -ClassName 'InventoryActionStatus' -Filter "InventoryActionID='{00000000-0000-0000-0000-000000000001}'" -ErrorAction Stop | Select-Object -First 1
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The InventoryActionStatus class in root\ccm\InvAgt did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        if (($null -eq $objStatus) -or ($null -eq $objStatus.LastReportDate)) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = 'The client has no hardware inventory report yet.'
                CanRepair = $true
                LastReportDate = $null
            }
        }
        $dtReport = [datetime]$objStatus.LastReportDate
        $dblRawDays = ((Get-Date) - $dtReport).TotalDays
        $dblDays = [math]::Floor($dblRawDays * 10) / 10
        $strReport = $dtReport.ToString('yyyy-MM-dd HH:mm')
        if ($dblRawDays -gt $dblMaxDays) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('The last hardware inventory report is from {0}, {1} {3} ago (limit {2} {4}).' -f $strReport, $dblDays, $dblMaxDays, $(if ($dblDays -eq 1) { 'day' } else { 'days' }), $(if ($dblMaxDays -eq 1) { 'day' } else { 'days' }))
                CanRepair = $true
                LastReportDate = $dtReport
                AgeDays = $dblDays
            }
        }
        [pscustomobject]@{
            Status = 'Healthy'
            Message = ('The last hardware inventory report is from {0}, {1} {3} ago (limit {2} {4}).' -f $strReport, $dblDays, $dblMaxDays, $(if ($dblDays -eq 1) { 'day' } else { 'days' }), $(if ($dblMaxDays -eq 1) { 'day' } else { 'days' }))
            CanRepair = $false
            LastReportDate = $dtReport
            AgeDays = $dblDays
        }
    }

    Repair = {
        param([hashtable]$Settings)
        $strSchedule = '{00000000-0000-0000-0000-000000000001}'
        $objService = Get-CimInstance -ClassName 'Win32_Service' -Filter "Name='CcmExec'" -ErrorAction SilentlyContinue
        if ($null -eq $objService) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client is not installed (no CcmExec service).'
            }
        }
        if ($Settings.WhatIf) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('What if: call TriggerSchedule with {0} (hardware inventory) on the SMS_Client class.' -f $strSchedule)
            }
        }
        try {
            $objAnswer = Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'TriggerSchedule' -Arguments @{ sScheduleID = $strSchedule } -ErrorAction Stop
        } catch {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The TriggerSchedule method failed.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        if (([int]$objAnswer.ReturnValue) -ne 0) {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = ('The TriggerSchedule method returned {0}.' -f $objAnswer.ReturnValue)
            }
        }
        # The cycle runs in the background (minutes). The client sets the report date when the cycle ends.
        [pscustomobject]@{
            Status = 'Repaired'
            Message = 'The client accepted the hardware inventory request. The cycle runs in the background; look at InventoryAgent.log.'
        }
    }
}
