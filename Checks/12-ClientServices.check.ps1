# Check definition of the ScriptBlock kind: the Windows services that the ConfigMgr client needs.
# Source: Microsoft Learn, "Client health checks" (Configuration Manager). The client checks these
# services itself:
#   winmgmt (Windows Management Instrumentation): exists, start type Automatic, running.
#   BITS (Background Intelligent Transfer Service): exists, start type Automatic or Manual.
#   wuauserv (Windows Update): start type Automatic or Manual.
# RpcSs (Remote Procedure Call) and LanmanServer (Server) are not on that page. Windows sets both
# to Automatic, and WMI and the ADMIN$ share (client push) depend on them, so this check adds them.
# The rule of the check: a service must exist, must not be Disabled, must have the start type that
# its list asks for, and must run when its start type is Automatic. Win32_Service shows a service
# that starts on a trigger (wuauserv, LanmanServer) as Manual and a delayed start as Auto.
# CcmExec has its own check (ConfigMgr client service).
@{
    Id = 'ClientServices'
    Name = 'Client Services'
    ColumnTitle = 'Services'
    Description = 'Checks that the Windows services that the ConfigMgr client needs exist, are not disabled, and run when they start automatically.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # Change these with -CheckParameter @{ ClientServices = @{ AutomaticOrManualServices = 'BITS' } }.
    # AutomaticServices: service names (comma separated) that must start automatically.
    # AutomaticOrManualServices: service names that can start automatically or manually.
    Settings = @{
        AutomaticServices = 'winmgmt,RpcSs,LanmanServer'
        AutomaticOrManualServices = 'BITS,wuauserv'
    }
    RepairDescription = 'Set each disabled service, or each service with the wrong start type, to start automatically, and start each stopped service that starts automatically.'
    ManualAction = 'Set the start type of the service as the finding says (Automatic for winmgmt, RpcSs and LanmanServer; Automatic or Manual for BITS and wuauserv), start the service, and look in Group Policy for a setting that changes the start type. If a service is missing, Windows needs a repair or a new installation.'

    Test = {
        param([hashtable]$Settings)
        $arrAutomatic = @('winmgmt', 'RpcSs', 'LanmanServer')
        $arrEither = @('BITS', 'wuauserv')
        if ($Settings.ContainsKey('AutomaticServices')) {
            $arrAutomatic = @(([string]$Settings['AutomaticServices']) -split ',' | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
        }
        if ($Settings.ContainsKey('AutomaticOrManualServices')) {
            $arrEither = @(([string]$Settings['AutomaticOrManualServices']) -split ',' | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
        }
        $listWanted = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($strName in $arrAutomatic) {
            $listWanted.Add([pscustomobject]@{ Name = $strName; RequireAutomatic = $true })
        }
        foreach ($strName in $arrEither) {
            $listWanted.Add([pscustomobject]@{ Name = $strName; RequireAutomatic = $false })
        }
        if ($listWanted.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'Both service lists are empty, so nothing is checked.'
                CanRepair = $false
            }
        }

        try {
            $arrService = @(Get-CimInstance -ClassName 'Win32_Service' -ErrorAction Stop)
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The list of services did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $hashService = @{}
        foreach ($objService in $arrService) {
            $hashService[([string]$objService.Name).ToLowerInvariant()] = $objService
        }
        # A service with a delayed start can still be stopped in the first minutes after a start.
        $boolRecentBoot = $false
        try {
            $objSystem = Get-CimInstance -ClassName 'Win32_OperatingSystem' -Property 'LastBootUpTime' -ErrorAction Stop
            $boolRecentBoot = (((Get-Date) - $objSystem.LastBootUpTime).TotalMinutes -lt 10)
        } catch {
            $boolRecentBoot = $false
        }

        $listState = New-Object -TypeName 'System.Collections.Generic.List[object]'
        $listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $intRepairable = 0
        foreach ($objWanted in $listWanted) {
            $objService = $hashService[$objWanted.Name.ToLowerInvariant()]
            if ($null -eq $objService) {
                $listState.Add([pscustomobject]@{ Name = $objWanted.Name; StartType = ''; State = ''; Problem = 'Missing' })
                $listFinding.Add(('{0} is missing' -f $objWanted.Name))
                continue
            }
            $strStartType = [string]$objService.StartMode
            if ($strStartType -eq 'Auto') { $strStartType = 'Automatic' }
            $strState = [string]$objService.State
            $strProblem = ''
            if ($objService.StartMode -eq 'Disabled') {
                $strProblem = 'Disabled'
                $listFinding.Add(('{0} is Disabled' -f $objWanted.Name))
            } elseif ($objWanted.RequireAutomatic -and ($objService.StartMode -ne 'Auto')) {
                $strProblem = 'StartType'
                $listFinding.Add(('{0} start type is {1} (needs Automatic)' -f $objWanted.Name, $strStartType))
            } elseif (($objService.StartMode -eq 'Auto') -and ($objService.State -ne 'Running') -and ($objService.State -ne 'Start Pending')) {
                if (-not ($objService.DelayedAutoStart -and $boolRecentBoot)) {
                    $strProblem = 'Stopped'
                    $listFinding.Add(('{0} is {1} but starts automatically' -f $objWanted.Name, $strState))
                }
            }
            if ($strProblem) { $intRepairable++ }
            $listState.Add([pscustomobject]@{ Name = $objWanted.Name; StartType = $strStartType; State = $strState; Problem = $strProblem })
        }

        if ($listFinding.Count -eq 0) {
            $arrText = @($listState | ForEach-Object -Process { '{0} {1} {2}' -f $_.Name, $_.StartType, $_.State })
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = ('All {0} services are in order: {1}.' -f $listState.Count, ($arrText -join '; '))
                CanRepair = $false
                Services = $listState.ToArray()
            }
        }
        [pscustomobject]@{
            Status = 'Issue'
            Message = ('Service problem: {0}.' -f ($listFinding -join '; '))
            CanRepair = ($intRepairable -gt 0)
            Services = $listState.ToArray()
        }
    }

    Repair = {
        param([hashtable]$Settings)
        $arrAutomatic = @('winmgmt', 'RpcSs', 'LanmanServer')
        $arrEither = @('BITS', 'wuauserv')
        if ($Settings.ContainsKey('AutomaticServices')) {
            $arrAutomatic = @(([string]$Settings['AutomaticServices']) -split ',' | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
        }
        if ($Settings.ContainsKey('AutomaticOrManualServices')) {
            $arrEither = @(([string]$Settings['AutomaticOrManualServices']) -split ',' | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
        }
        $listWanted = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($strName in $arrAutomatic) {
            $listWanted.Add([pscustomobject]@{ Name = $strName; RequireAutomatic = $true })
        }
        foreach ($strName in $arrEither) {
            $listWanted.Add([pscustomobject]@{ Name = $strName; RequireAutomatic = $false })
        }

        # One function reads the services and names the problem of each one (the same rules as the check).
        $sbRead = {
            param($listWanted)
            $hashService = @{}
            foreach ($objService in @(Get-CimInstance -ClassName 'Win32_Service' -ErrorAction Stop)) {
                $hashService[([string]$objService.Name).ToLowerInvariant()] = $objService
            }
            $boolRecentBoot = $false
            try {
                $objSystem = Get-CimInstance -ClassName 'Win32_OperatingSystem' -Property 'LastBootUpTime' -ErrorAction Stop
                $boolRecentBoot = (((Get-Date) - $objSystem.LastBootUpTime).TotalMinutes -lt 10)
            } catch {
                $boolRecentBoot = $false
            }
            foreach ($objWanted in $listWanted) {
                $objService = $hashService[$objWanted.Name.ToLowerInvariant()]
                $strProblem = ''
                if ($null -eq $objService) {
                    $strProblem = 'Missing'
                } elseif ($objService.StartMode -eq 'Disabled') {
                    $strProblem = 'Disabled'
                } elseif ($objWanted.RequireAutomatic -and ($objService.StartMode -ne 'Auto')) {
                    $strProblem = 'StartType'
                } elseif (($objService.StartMode -eq 'Auto') -and ($objService.State -ne 'Running') -and ($objService.State -ne 'Start Pending')) {
                    if (-not ($objService.DelayedAutoStart -and $boolRecentBoot)) {
                        $strProblem = 'Stopped'
                    }
                }
                [pscustomobject]@{ Name = $objWanted.Name; Problem = $strProblem }
            }
        }

        try {
            $arrProblem = @(& $sbRead $listWanted)
        } catch {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = 'The list of services did not answer.'
                ErrorText = [string]$_.Exception.Message
            }
        }
        $arrFix = @($arrProblem | Where-Object -FilterScript { $_.Problem -and ($_.Problem -ne 'Missing') })
        $arrMissing = @($arrProblem | Where-Object -FilterScript { $_.Problem -eq 'Missing' })
        if ($arrFix.Count -eq 0) {
            if ($arrMissing.Count -gt 0) {
                return [pscustomobject]@{
                    Status = 'RepairFailed'
                    Message = ('A missing service cannot be repaired: {0}.' -f (($arrMissing | ForEach-Object -Process { $_.Name }) -join ', '))
                }
            }
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = 'No service needs a repair.'
            }
        }
        if ($Settings.WhatIf) {
            $arrPlan = @($arrFix | ForEach-Object -Process {
                    if ($_.Problem -eq 'Stopped') { 'start {0}' -f $_.Name } else { 'set {0} to Automatic and start it' -f $_.Name }
                })
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('What if: {0}.' -f ($arrPlan -join '; '))
            }
        }

        $listError = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($objFix in $arrFix) {
            try {
                if ($objFix.Problem -ne 'Stopped') {
                    Set-Service -Name $objFix.Name -StartupType 'Automatic' -ErrorAction Stop
                }
                $objService = Get-Service -Name $objFix.Name -ErrorAction Stop
                if ($objService.Status -ne 'Running') {
                    Start-Service -Name $objFix.Name -ErrorAction Stop
                    $objService.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
                }
            } catch {
                $listError.Add(('{0}: {1}' -f $objFix.Name, $_.Exception.Message))
            }
        }
        try {
            $arrAfter = @(& $sbRead $listWanted | Where-Object -FilterScript { $_.Problem })
        } catch {
            $arrAfter = @($arrFix)
        }
        if ($arrAfter.Count -gt 0) {
            return [pscustomobject]@{
                Status = 'RepairFailed'
                Message = ('These services still have a problem: {0}.' -f (($arrAfter | ForEach-Object -Process { '{0} ({1})' -f $_.Name, $_.Problem }) -join ', '))
                ErrorText = ($listError -join ' | ')
            }
        }
        [pscustomobject]@{
            Status = 'Repaired'
            Message = ('Repaired: {0}.' -f (($arrFix | ForEach-Object -Process { $_.Name }) -join ', '))
        }
    }
}
