#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests of the client checks: ConfigMgrClient, SiteAssignment, ClientVersion, ClientDatabase, ClientIdentity,
    BitsJobs, UpdateSource and MissingInstallerFiles. Windows and ConfigMgr commands are mocks, so no test changes the
    computer. Run them on a lab computer, not on the development PC (vault rule).

        Invoke-Pester -Path .\HealthOptions.Tests.ps1 -Output Detailed
#>

BeforeAll {
    $script:strRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:strRoot -ChildPath 'Module\ClientHealth.psd1') -Force

    function Get-TestCheck {
        param([string]$File)
        & (Join-Path -Path (Join-Path -Path $script:strRoot -ChildPath 'Checks') -ChildPath $File)
    }
    . (Join-Path -Path $script:strRoot -ChildPath 'Scripts\ClientSetup.ps1')
}

Describe 'Client setup' {
    BeforeEach {
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
    }
    It 'keeps the assigned site of the client, before the wanted site' {
        Mock -CommandName Invoke-CimMethod -MockWith { [pscustomobject]@{ sSiteCode = 'CUR' } }
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01'; WantedSiteCode = 'ABC' } | Should -Be '/mp:mp01 SMSSITECODE=CUR'
    }
    It 'never uses the site of the SMS Provider' {
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01'; SiteCode = 'CAS' } | Should -Be '/mp:mp01 SMSSITECODE=AUTO'
    }
    It 'uses the site of the last installation when the client gives none' {
        Mock -CommandName Get-ItemProperty -MockWith { [pscustomobject]@{ LastSuccessfulInstallParams = 'SMSSITECODE="OLD"' } }
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01' } | Should -Be '/mp:mp01 SMSSITECODE=OLD'
    }
    It 'uses the management point and puts parameters before properties' {
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01.contoso.com'; WantedSiteCode = 'ABC' } -Force |
            Should -Be '/mp:mp01.contoso.com /forceinstall SMSSITECODE=ABC'
    }
    It 'uses the copied install source without a management point, and AUTO without a site code' {
        Get-ChSetupArgument -Settings @{ StagedInstallSource = 'C:\Stage'; InstallSource = '\\srv\Client' } |
            Should -Be '/source:"C:\Stage" SMSSITECODE=AUTO'
    }
    It 'keeps the fallback status point and the DNS suffix of the last installation' {
        Mock -CommandName Get-ItemProperty -MockWith { [pscustomobject]@{ LastSuccessfulInstallParams = ' "/mp:mp01" FSP="fsp01.contoso.com" DNSSUFFIX="contoso.com" SMSSITECODE="OLD"' } }
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01'; WantedSiteCode = 'ABC' } |
            Should -Be '/mp:mp01 SMSSITECODE=ABC FSP=fsp01.contoso.com DNSSUFFIX=contoso.com'
    }
    It 'starts nothing in a dry run' {
        Mock -CommandName Start-Process
        $objResult = Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WantedSiteCode = 'ABC'; WhatIf = $true }
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -BeLike 'What if: run ccmsetup.exe /mp:mp01*'
        Should -Invoke -CommandName Start-Process -Times 0
    }
    It 'fails when there is no ccmsetup.exe' {
        $objResult = Install-ChClient -Settings @{ StagedInstallSource = (Join-Path -Path $TestDrive -ChildPath 'none'); WhatIf = $false }
        $objResult.Status | Should -Be 'RepairFailed'
    }
}

Describe 'Client setup result' {
    BeforeAll { $script:strWindows = $env:windir }
    BeforeEach {
        $env:windir = [string]$TestDrive
        [void](New-Item -Path (Join-Path -Path $TestDrive -ChildPath 'ccmsetup\Logs') -ItemType Directory -Force)
        $script:strLog = Join-Path -Path $TestDrive -ChildPath 'ccmsetup\Logs\ccmsetup.log'
        Set-Content -LiteralPath $script:strLog -Value 'time="20:00:00" CcmSetup is exiting with return code 0'
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Get-ChSetupFile -MockWith { 'C:\ccmsetup.exe' }
        Mock -CommandName Test-ChSetupSignature -MockWith { '' }
        Mock -CommandName Get-Process
        Mock -CommandName Stop-ChClientService
        Mock -CommandName Get-ChBusyReason -MockWith { '' }
        Mock -CommandName Start-Service
        Mock -CommandName Start-Sleep
    }
    AfterEach { $env:windir = $script:strWindows }
    It 'reads the return code from a log that setup started again' {
        Mock -CommandName Start-Process -MockWith { Set-Content -LiteralPath $script:strLog -Value 'time="21:00:00" CcmSetup is exiting with return code 7' }
        (Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $false }).Status | Should -Be 'RebootRequired'
    }
    It 'does not take the end line of an earlier run' {
        Mock -CommandName Start-Process
        (Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $false }).Message | Should -BeLike '*return code unknown*'
    }
}

Describe 'Settings of the last installation' {
    BeforeEach {
        Mock -CommandName Invoke-CimMethod -MockWith { [pscustomobject]@{ sSiteCode = 'ABC' } }
        $script:strLine = ''
        Mock -CommandName Get-ItemProperty -MockWith { [pscustomobject]@{ LastSuccessfulInstallParams = $script:strLine } }
    }
    It 'keeps documented parameters and properties, parameters first' {
        $script:strLine = ' "/mp:old" "/runservice" "/UsePKICert" CCMCERTID="SMS;AB" CCMHOSTNAME="cmg.contoso.com/CCM_Proxy_MutualAuth/72" SMSCACHESIZE="20480" CCMHTTPSSTATE="224" CCMCERTSEL="SubjectStr:contoso com" smsmplist="http://mp01" SMSSITECODE="OLD"'
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01' } -Force |
            Should -Be '/mp:mp01 /forceinstall /UsePKICert SMSSITECODE=ABC CCMHOSTNAME=cmg.contoso.com/CCM_Proxy_MutualAuth/72 SMSCACHESIZE=20480 CCMCERTSEL="SubjectStr:contoso com" SMSMPLIST=http://mp01'
    }
    It 'keeps the settings of a client push installation' {
        # LastSuccessfulInstallParams of CM01, a client that client push installed.
        $script:strLine = ' "/config:C:\Windows\ccmsetup\MobileClientUnicode.tcf" "/runservice" CCMCERTID="SMS;B768B23A487D445A760C6FFC958A34229F0FACD6" CCMCERTSTORE="MY" CCMFIRSTCERT="1" CCMHTTPPORT="80" CCMHTTPSPORT="443" CCMHTTPSSTATE="1248" CCMPKICERTOPTIONS="1" INSTALL="ALL" MANAGEDINSTALLER="0" SMSMPLIST="CM01.contoso.com" SMSSITECODE="MCM" smsmplist="CM01.contoso.com"'
        (Get-ChKeptSetting -Line $script:strLine).Lost | Should -BeNullOrEmpty
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01' } -Force |
            Should -Be '/mp:mp01 /forceinstall SMSSITECODE=ABC CCMCERTSTORE=MY CCMFIRSTCERT=1 CCMHTTPPORT=80 CCMHTTPSPORT=443 INSTALL=ALL MANAGEDINSTALLER=0 SMSMPLIST=CM01.contoso.com'
    }
    It 'refuses another settings file' {
        foreach ($strLine in '"/config:C:\temp\MobileClient.tcf"', '"/config:C:\Windows\ccmsetup\Other.tcf"', '"/config:C:\Windows\ccmsetup\..\MobileClient.tcf"', 'INSTALL="CLIENT"') {
            (Get-ChKeptSetting -Line $strLine).Lost | Should -Not -BeNullOrEmpty -Because $strLine
        }
        (Get-ChKeptSetting -Line '/config:MobileClient.tcf').Lost | Should -BeNullOrEmpty
    }
    It 'changes nothing when a setting cannot be kept' {
        Mock -CommandName Start-Process
        Mock -CommandName Stop-ChClientService
        foreach ($strLine in '"/config:c:\a.txt"', '"/regtoken:secret"', 'UNKNOWNPROPERTY="1"', 'SMSCACHESIZE="1 /uninstall"', 'FSP="a" junk', 'SMSROOTKEYPATH="c:\trk"') {
            $script:strLine = $strLine
            $objResult = Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $false }
            $objResult.Status | Should -Be 'RepairFailed' -Because $strLine
            $objResult.Message | Should -BeLike '*cannot keep*'
            $objResult.Message | Should -Not -BeLike '*secret*'
        }
        Should -Invoke -CommandName Start-Process -Times 0
        Should -Invoke -CommandName Stop-ChClientService -Times 0
    }
    It 'does not give an internet client automatic site assignment' {
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
        $script:strLine = 'CCMHOSTNAME="cmg.contoso.com"'
        (Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $true }).Message | Should -BeLike '*CCMHOSTNAME without a site code*'
    }
}

Describe 'Client busy' {
    BeforeEach {
        Mock -CommandName Get-Process
        $script:intState = 1
        Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ EvaluationState = $script:intState; ClientVersion = '1.0' } }
    }
    It 'is free with nothing to install' {
        Get-ChBusyReason | Should -Be ''
    }
    It 'sees a task sequence and a running installation' {
        $script:intState = 12
        Get-ChBusyReason | Should -Be 'the client installs software'
        Mock -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 1 } }
        Get-ChBusyReason | Should -Be 'a task sequence runs'
    }
    It 'lets a client that does not answer be repaired, not one that answers without the lists' {
        Mock -CommandName Get-CimInstance -MockWith { throw 'Invalid namespace' }
        Get-ChBusyReason | Should -Be ''
        Mock -CommandName Get-CimInstance -MockWith { if ($Namespace -ne 'root\ccm') { throw 'no' }; [pscustomobject]@{ ClientVersion = '1.0' } }
        Get-ChBusyReason | Should -BeLike '*did not say*'
    }
    It 'asks the software distribution agent when no user is logged on and the list of programs fails' {
        # Lab, DC01 with no logged on user: CCM_Program ends with "Generic failure", the other lists answer.
        $script:arrRequest = @()
        Mock -CommandName Get-CimInstance -MockWith {
            if ($ClassName -eq 'CCM_Program') { throw 'Generic failure' }
            if ($ClassName -eq 'CCM_ExecutionRequestEx') { return $script:arrRequest }
            [pscustomobject]@{ EvaluationState = 1; ClientVersion = '1.0' }
        }
        Get-ChBusyReason | Should -Be ''
        Should -Invoke -CommandName Get-CimInstance -Times 1 -Exactly -ParameterFilter { ($Namespace -eq 'root\ccm\SoftMgmtAgent') -and ($ClassName -eq 'CCM_ExecutionRequestEx') }
        $script:arrRequest = @([pscustomobject]@{ State = 'WaitingContent'; RunningState = ''; ProcessID = 0 })
        Get-ChBusyReason | Should -Be ''
        $script:arrRequest = @([pscustomobject]@{ State = 'Running'; RunningState = 'Running'; ProcessID = 0 })
        Get-ChBusyReason | Should -Be 'the client installs software'
        $script:arrRequest = @([pscustomobject]@{ State = ''; RunningState = ''; ProcessID = 4321 })
        Get-ChBusyReason | Should -Be 'the client installs software'
    }
    It 'does not repair when the list of programs and the software distribution agent both fail' {
        Mock -CommandName Get-CimInstance -MockWith {
            if (@('CCM_Program', 'CCM_ExecutionRequestEx') -contains $ClassName) { throw 'Generic failure' }
            [pscustomobject]@{ EvaluationState = 1; ClientVersion = '1.0' }
        }
        Get-ChBusyReason | Should -BeLike '*did not say*'
    }
    It 'does not ask the software distribution agent when another list fails' {
        Mock -CommandName Get-CimInstance -MockWith {
            if ($ClassName -eq 'CCM_SoftwareUpdate') { throw 'Generic failure' }
            [pscustomobject]@{ EvaluationState = 1; ClientVersion = '1.0' }
        }
        Get-ChBusyReason | Should -BeLike '*did not say*'
        Should -Invoke -CommandName Get-CimInstance -Times 0 -ParameterFilter { $ClassName -eq 'CCM_ExecutionRequestEx' }
    }
    It 'changes nothing and does not stop the service while busy' {
        Mock -CommandName Get-ChBusyReason -MockWith { 'a task sequence runs' }
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
        Mock -CommandName Get-ChSetupFile -MockWith { 'C:\ccmsetup.exe' }
        Mock -CommandName Test-ChSetupSignature -MockWith { '' }
        Mock -CommandName Stop-ChClientService
        Mock -CommandName Start-Process
        (Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $false }).Status | Should -Be 'RepairFailed'
        Should -Invoke -CommandName Stop-ChClientService -Times 0
        Should -Invoke -CommandName Start-Process -Times 0
    }
    It 'does not run a repair that can stop the client while a task sequence runs' {
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthBlock -MockWith {
            [pscustomobject]@{ Answer = @([pscustomobject]@{ Reason = 'a task sequence runs'; PSComputerName = $env:COMPUTERNAME }); Error = @{} }
        }
        $objCheck = [pscustomobject]@{ Id = 'Busy'; Name = 'Busy'; ColumnTitle = 'Busy'; Kind = 'ScriptBlock'; Available = $true; CanRepair = $true; Retest = $false; StopsClient = $true; Stage = ''
            Settings = @{}; DetectsProblems = $true; Compare = $null; RepairDescription = ''; ManualAction = ''; Test = { }; Repair = { } }
        $objRow = Invoke-ClientHealthCheckRun -Check $objCheck -Mode Repair
        $objRow.Status | Should -Be 'RepairFailed'
        $objRow.Finding | Should -BeLike 'Nothing was changed: a task sequence runs*'
    }
    It 'is checked for each repair that can stop the client' {
        foreach ($strFile in '05-ConfigMgrClient', '08-SiteAssignment', '14-ClientVersion', '15-ClientDatabase', '16-ClientIdentity') {
            (Get-TestCheck -File "$strFile.check.ps1").StopsClient | Should -BeTrue -Because $strFile
        }
    }
}

Describe 'Client service stop before setup' {
    BeforeEach {
        Mock -CommandName Start-Sleep
        Mock -CommandName Stop-Process
        Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ ProcessId = 4242 } }
        $script:strState = 'Running'
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = $script:strState } }
    }
    It 'stops the service and does not end the process' {
        Mock -CommandName Stop-Service -MockWith { $script:strState = 'Stopped' }
        Stop-ChClientService
        Should -Invoke -CommandName Stop-Service -Times 1 -Exactly
        Should -Invoke -CommandName Stop-Process -Times 0
    }
    It 'stops the service again when it starts again' {
        $script:intStop = 0
        Mock -CommandName Stop-Service -MockWith { $script:intStop++; $script:strState = 'Stopped' }
        Mock -CommandName Start-Sleep -MockWith { if ($script:intStop -eq 1) { $script:strState = 'Running' } }
        Stop-ChClientService
        Should -Invoke -CommandName Stop-Service -Times 2 -Exactly
        Should -Invoke -CommandName Stop-Process -Times 0
    }
    It 'ends the process when the service does not stop in time' {
        Mock -CommandName Stop-Service
        $script:strState = 'StopPending'
        Stop-ChClientService -Seconds 30
        Should -Invoke -CommandName Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4242 }
    }
}

Describe 'ConfigMgr client' {
    BeforeAll { $script:objDef = Get-TestCheck -File '05-ConfigMgrClient.check.ps1' }
    It 'reports a missing client and repairs it only with a source' {
        Mock -CommandName Get-CimInstance
        $objResult = & $script:objDef.Test @{ InstallSource = ''; ManagementPoint = '' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeFalse
        (& $script:objDef.Test @{ InstallSource = '\\srv\Client' }).CanRepair | Should -BeTrue
    }
    It 'reports a client that does not answer in root\ccm' {
        Mock -CommandName Get-CimInstance -MockWith { if ($ClassName -eq 'Win32_Service') { [pscustomobject]@{ State = 'Running'; StartMode = 'Auto' } } else { throw 'Invalid namespace' } }
        $objResult = & $script:objDef.Test @{ ManagementPoint = 'mp01'; AnswerSeconds = 0 }
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -BeLike '*broken*'
    }
    It 'installs a missing client in a dry run' {
        Mock -CommandName Get-CimInstance
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
        $objResult = & $script:objDef.Repair @{ ManagementPoint = 'mp01'; WantedSiteCode = 'ABC'; WhatIf = $true }
        $objResult.Message | Should -BeLike 'What if: run ccmsetup.exe*SMSSITECODE=ABC'
    }
    It 'asks again before it calls the client broken' {
        Mock -CommandName Get-Process
        Mock -CommandName Start-Sleep
        $script:intAsk = 0
        Mock -CommandName Get-CimInstance -MockWith {
            if ($ClassName -eq 'Win32_Service') { return [pscustomobject]@{ State = 'Running'; StartMode = 'Auto' } }
            $script:intAsk++
            if ($script:intAsk -lt 3) { throw 'not ready' }
            [pscustomobject]@{ ClientVersion = '5.00.9000.1000' }
        }
        (& $script:objDef.Test @{ ManagementPoint = 'mp01' }).Status | Should -Be 'Healthy'
        $script:intAsk = 0
        (& $script:objDef.Repair @{ ManagementPoint = 'mp01'; WhatIf = $false }).Status | Should -Be 'Healthy'
    }
    It 'reports no fault when the services do not answer or setup runs' {
        Mock -CommandName Get-Process
        Mock -CommandName Get-CimInstance -MockWith { throw 'RPC' }
        (& $script:objDef.Test @{ ManagementPoint = 'mp01' }).Status | Should -Be 'Error'
        (& $script:objDef.Repair @{ ManagementPoint = 'mp01'; WhatIf = $false }).Status | Should -Be 'RepairFailed'
        Mock -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 1 } }
        (& $script:objDef.Test @{ ManagementPoint = 'mp01' }).Status | Should -Be 'NotRun'
    }
    It 'does not install again while the service is still starting' {
        Mock -CommandName Get-Process
        Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ State = 'Stopped'; StartMode = 'Auto' } }
        Mock -CommandName Set-Service
        Mock -CommandName Start-Service -MockWith { throw 'Time-out' }
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = 'StartPending' } }
        Mock -CommandName Start-Process
        $objResult = & $script:objDef.Repair @{ ManagementPoint = 'mp01'; WhatIf = $false }
        $objResult.Status | Should -Be 'RepairFailed'
        $objResult.Message | Should -BeLike '*StartPending*'
        Should -Invoke -CommandName Start-Process -Times 0
    }
}

Describe 'Client version' {
    BeforeAll { $script:objDef = Get-TestCheck -File '14-ClientVersion.check.ps1' }
    BeforeEach { Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ ClientVersion = '5.00.9000.1000' } } }
    It 'reports an older client' {
        $objResult = & $script:objDef.Test @{ ClientVersion = '5.00.9000.1009'; ManagementPoint = 'mp01' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
    }
    It 'accepts the wanted or a newer version' {
        (& $script:objDef.Test @{ ClientVersion = '5.00.9000.1000' }).Status | Should -Be 'Healthy'
        (& $script:objDef.Test @{ ClientVersion = '5.00.8999.1000' }).Status | Should -Be 'Healthy'
    }
    It 'does not guess a wanted version' {
        (& $script:objDef.Test @{ ClientVersion = '' }).Status | Should -Be 'NotRun'
    }
}

Describe 'Site assignment' {
    BeforeAll { $script:objDef = Get-TestCheck -File '08-SiteAssignment.check.ps1' }
    BeforeEach {
        Mock -CommandName Get-CimInstance -MockWith {
            if ($ClassName -eq 'SMS_Authority') { [pscustomobject]@{ Name = 'SMS:XYZ'; CurrentManagementPoint = 'mp01' } } else { [pscustomobject]@{ ClientVersion = '1.0' } }
        }
        Mock -CommandName Invoke-CimMethod -MockWith { [pscustomobject]@{ sSiteCode = 'XYZ' } }
    }
    It 'does not take the site of the SMS Provider as the wanted site' {
        (& $script:objDef.Test @{ SiteCode = 'ABC' }).Status | Should -Be 'Healthy'
        (& $script:objDef.Repair @{ SiteCode = 'ABC'; WantedSiteCode = ''; WhatIf = $false }).Status | Should -Be 'RepairFailed'
        Should -Invoke -CommandName Invoke-CimMethod -Times 0 -ParameterFilter { $MethodName -eq 'SetAssignedSite' }
    }
    It 'reports a wrong site code with a repair' {
        $objResult = & $script:objDef.Test @{ WantedSiteCode = 'ABC' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike '*site XYZ, not to ABC*'
    }
    It 'accepts the wanted site code, and any site code when none is wanted' {
        (& $script:objDef.Test @{ WantedSiteCode = 'xyz' }).Status | Should -Be 'Healthy'
        (& $script:objDef.Test @{ WantedSiteCode = '' }).Status | Should -Be 'Healthy'
    }
    It 'assigns nothing in a dry run' {
        (& $script:objDef.Repair @{ WantedSiteCode = 'ABC'; WhatIf = $true }).Message | Should -BeLike 'What if: assign the client to site ABC*'
        Should -Invoke -CommandName Invoke-CimMethod -Times 0 -ParameterFilter { $MethodName -eq 'SetAssignedSite' }
    }
}

Describe 'Client database' {
    BeforeAll { $script:objDef = Get-TestCheck -File '15-ClientDatabase.check.ps1' }
    BeforeEach {
        $script:strClient = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString())
        [void](New-Item -Path (Join-Path -Path $script:strClient -ChildPath 'Logs') -ItemType Directory -Force)
        foreach ($strName in @('CcmStore.sdf', 'InventoryStore.sdf', 'StateMessageStore.sdf')) {
            Set-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath $strName) -Value 'x'
        }
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = 'Running' } }
        Mock -CommandName Get-ItemProperty -MockWith { [pscustomobject]@{ 'Local SMS Path' = "$script:strClient\" } }
    }
    It 'accepts present files and a log with no errors' {
        (& $script:objDef.Test @{ ErrorDays = 7 }).Status | Should -Be 'Healthy'
    }
    It 'reports a missing database file' {
        Remove-Item -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'CcmStore.sdf')
        $objResult = & $script:objDef.Test @{ ErrorDays = 7; ManagementPoint = 'mp01' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike '*CcmStore.sdf is missing*'
    }
    It 'counts only error lines that are newer than the database' {
        $strLine = '<![LOG[Failed to open database]LOG]!><time="{0:HH:mm:ss}.000+000" date="{0:MM-dd-yyyy}" component="CcmSqlCE" context="" type="3" thread="1" file="a.cpp:1">'
        Set-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'Logs\CcmSqlCE.log') -Value @(
            ($strLine -f (Get-Date).AddDays(-30)), ($strLine -f (Get-Date).AddMinutes(5)))
        Add-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'Logs\CcmSqlCE.log') -Value (($strLine -replace 'Failed to open database', 'Failed to load object. Error 0x80041002') -f (Get-Date).AddMinutes(5))
        (& $script:objDef.Test @{ ErrorDays = 7 }).Message | Should -BeLike '*1 SQL CE error lines*'
    }
    It 'reports a failed database check of ccmeval with a repair' {
        Set-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'CcmEvalReport.xml') -Value '<ClientHealthReport><HealthChecks><HealthCheck ID="7B9F8FF6-EDF7-42CA-A67F-073A2E161C19">Failed</HealthCheck></HealthChecks></ClientHealthReport>'
        $objResult = & $script:objDef.Test @{ ManagementPoint = 'mp01' }
        $objResult.Message | Should -BeLike '*ccmeval says: Failed*'
        $objResult.CanRepair | Should -BeTrue
    }
    It 'does not take an old report of ccmeval' {
        $strReport = Join-Path -Path $script:strClient -ChildPath 'CcmEvalReport.xml'
        Set-Content -LiteralPath $strReport -Value '<ClientHealthReport><HealthChecks><HealthCheck ID="7B9F8FF6-EDF7-42CA-A67F-073A2E161C19">Failed</HealthCheck></HealthChecks></ClientHealthReport>'
        (Get-Item -LiteralPath $strReport).LastWriteTime = (Get-Date).AddDays(-30)
        (& $script:objDef.Test @{ ManagementPoint = 'mp01' }).Status | Should -Be 'Healthy'
    }
    It 'reports log errors alone without a repair' {
        $strLine = '<![LOG[Failed to open database]LOG]!><time="{0:HH:mm:ss}.000+000" date="{0:MM-dd-yyyy}" component="CcmSqlCE" context="" type="3" thread="1" file="a.cpp:1">'
        Set-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'Logs\CcmSqlCE.log') -Value ($strLine -f (Get-Date).AddMinutes(5))
        $objResult = & $script:objDef.Test @{ ErrorDays = 7; ManagementPoint = 'mp01' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeFalse
    }
}

Describe 'Client identity' {
    BeforeAll {
        $script:objDef = Get-TestCheck -File '16-ClientIdentity.check.ps1'
        $script:strId = 'GUID:11111111-2222-3333-4444-555555555555'
        $script:hashSite = @{ SmsProvider = 'sms01'; SiteCode = 'ABC' }
        function New-Answer { [pscustomobject]@{ Status = 'Healthy'; Message = 'ok'; CanRepair = $false; ClientId = $script:strId; DeviceName = 'PC01' } }
        function New-Record {
            param([string]$Name = 'PC01', [int]$Obsolete = 0)
            [pscustomobject]@{ Name = $Name; SMSUniqueIdentifier = $script:strId; Client = 1; Obsolete = $Obsolete }
        }
    }
    It 'accepts one record of the computer' {
        (& $script:objDef.Compare (New-Answer) $script:hashSite { New-Record }).Status | Should -Be 'Healthy'
    }
    It 'offers the repair when another computer has the same client ID now' {
        $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite { New-Record; New-Record -Name 'PC02' } { param($Name) [pscustomobject]@{ Name = $Name; ClientId = $script:strId } }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike '*computer PC02 has the same client ID now*'
    }
    It 'reports both computers of one scan that answer with the same client ID, with one repair' {
        # Lab, DC01 with the client ID of CLIENT01: the site has one record, with the name of one of the two computers.
        # The computer with that name was Healthy in the same scan that found the other computer.
        $arrPeer = @((New-Answer), [pscustomobject]@{ Status = 'Healthy'; Message = 'ok'; CanRepair = $false; ClientId = $script:strId; DeviceName = 'PC02' })
        $sbProbe = { param($Name) [pscustomobject]@{ Name = $Name; ClientId = $script:strId } }
        $objOwner = & $script:objDef.Compare $arrPeer[0] $script:hashSite { New-Record } $sbProbe $arrPeer
        $objOwner.Status | Should -Be 'Issue'
        $objOwner.Message | Should -BeLike '*computer PC02 has the same client ID now*'
        $objOwner.CanRepair | Should -BeFalse
        $objCopy = & $script:objDef.Compare $arrPeer[1] $script:hashSite { New-Record } $sbProbe $arrPeer
        $objCopy.Status | Should -Be 'Issue'
        $objCopy.CanRepair | Should -BeTrue
        @([regex]::Matches($objCopy.Message, 'computer PC01 has the same client ID now')).Count | Should -Be 1
    }
    It 'gives one finding for a computer of the scan that the site names and that did not answer the probe' {
        $arrPeer = @((New-Answer), [pscustomobject]@{ Status = 'Healthy'; Message = 'ok'; CanRepair = $false; ClientId = $script:strId; DeviceName = 'PC02' })
        $objResult = & $script:objDef.Compare $arrPeer[0] $script:hashSite { New-Record; New-Record -Name 'PC02' } { $null } $arrPeer
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -Be 'Client identity problem: the computer PC02 has the same client ID now.'
        $objResult.CanRepair | Should -BeFalse
        # A computer that is not in the scan keeps the finding of the site.
        $objOther = & $script:objDef.Compare (New-Answer) $script:hashSite { New-Record; New-Record -Name 'PC02'; New-Record -Name 'PC04' } { $null } $arrPeer
        $objOther.Message | Should -Be 'Client identity problem: the site has this client ID for PC04, which did not confirm it; the computer PC02 has the same client ID now.'
    }
    It 'reports computers of one scan with the same client ID without a site, with no repair' {
        $arrPeer = @((New-Answer), [pscustomobject]@{ Status = 'Healthy'; Message = 'ok'; CanRepair = $false; ClientId = $script:strId; DeviceName = 'PC02' },
            [pscustomobject]@{ Status = 'Healthy'; Message = 'ok'; CanRepair = $false; ClientId = 'GUID:99999999-2222-3333-4444-555555555555'; DeviceName = 'PC03' },
            [pscustomobject]@{ Status = 'NotRun'; Message = 'no client'; CanRepair = $false })
        $objResult = & $script:objDef.Compare $arrPeer[0] @{ SmsProvider = ''; SiteCode = '' } { throw 'called' } { throw 'called' } $arrPeer
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -Be 'Client identity problem: the computer PC02 has the same client ID now.'
        $objResult.CanRepair | Should -BeFalse
        (& $script:objDef.Compare $arrPeer[2] @{ SmsProvider = ''; SiteCode = '' } { throw 'called' } { throw 'called' } $arrPeer).Status | Should -Be 'Healthy'
    }
    It 'gets the answers of all computers of the scan' {
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthBlock -MockWith {
            [pscustomobject]@{ Answer = @(
                    [pscustomobject]@{ Status = 'Healthy'; Message = 'a'; CanRepair = $false; PSComputerName = 'PC01' }
                    [pscustomobject]@{ Status = 'Healthy'; Message = 'b'; CanRepair = $false; PSComputerName = 'PC02' }); Error = @{} }
        }
        $objCheck = [pscustomobject]@{ Id = 'Peer'; Name = 'Peer'; ColumnTitle = 'Peer'; Kind = 'ScriptBlock'; Available = $true; CanRepair = $true; Retest = $false; StopsClient = $false; Stage = ''
            Settings = @{}; DetectsProblems = $true; RepairDescription = ''; ManualAction = ''; Test = { }; Repair = { }
            Compare = { param($Answer, $Settings, $Query, $Probe, $Peer) $Answer.Message = ('{0} of {1}' -f $Answer.Message, @($Peer).Count); $Answer } }
        $arrRow = @(Invoke-ClientHealthCheckRun -Check $objCheck -ComputerName 'PC01', 'PC02' -Mode Check)
        $arrRow.Count | Should -Be 2
        ($arrRow | ForEach-Object -Process { $_.Finding }) | Should -Be @('a of 2', 'b of 2')
    }
    It 'only reports a record of another name that the computer does not confirm' {
        $arrProbe = @(
            { throw 'offline' }
            { [pscustomobject]@{ Name = 'PC01'; ClientId = $script:strId } }
            { param($Name) [pscustomobject]@{ Name = $Name; ClientId = 'GUID:99999999-2222-3333-4444-555555555555' } }
        )
        foreach ($sbProbe in $arrProbe) {
            $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite { New-Record; New-Record -Name 'PC02' } $sbProbe
            $objResult.Status | Should -Be 'Issue'
            $objResult.CanRepair | Should -BeFalse
        }
    }
    It 'only reports other records of the same name' {
        $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite {
            New-Record
            [pscustomobject]@{ Name = 'PC01'; SMSUniqueIdentifier = 'GUID:old'; Client = 1; Obsolete = 0 }
        }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeFalse
    }
    It 'reports an obsolete record without a repair' {
        $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite { New-Record -Obsolete 1 }
        $objResult.Message | Should -BeLike '*obsolete*'
        $objResult.CanRepair | Should -BeFalse
    }
    It 'finds no fault to repair when the client does not answer' {
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = 'Running' } }
        Mock -CommandName Get-Process
        Mock -CommandName Get-CimInstance -MockWith { throw 'Invalid namespace' }
        $objResult = & $script:objDef.Test @{}
        $objResult.Status | Should -Be 'Error'
        $objResult.CanRepair | Should -BeFalse
    }
    It 'offers the repair for a missing client ID, not for a missing SMSCFG.ini alone' {
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = 'Running' } }
        Mock -CommandName Get-Process
        Mock -CommandName Test-Path -MockWith { $Path -like 'Cert:*' }
        Mock -CommandName Get-ChildItem -MockWith { 1; 2 }
        Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ ClientId = $script:strId } }
        $objResult = & $script:objDef.Test @{}
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeFalse
        Mock -CommandName Get-CimInstance -MockWith { [pscustomobject]@{ ClientId = '' } }
        (& $script:objDef.Test @{}).CanRepair | Should -BeTrue
    }
    It 'keeps the local result when the site does not answer' {
        $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite { throw 'no access' }
        $objResult.Status | Should -Be 'Healthy'
        $objResult.Message | Should -BeLike '*duplicate records were not checked*'
    }
    It 'asks no site when none is set' {
        (& $script:objDef.Compare (New-Answer) @{ SmsProvider = ''; SiteCode = '' } { throw 'called' }).Message | Should -Be 'ok'
    }
    It 'changes nothing in a dry run' {
        Mock -CommandName Stop-Service
        (& $script:objDef.Repair @{ WhatIf = $true }).Status | Should -Be 'Issue'
        Should -Invoke -CommandName Stop-Service -Times 0
    }
}

Describe 'Stuck BITS jobs' {
    BeforeAll { $script:objDef = Get-TestCheck -File '45-BitsJobs.check.ps1' }
    BeforeEach {
        Mock -CommandName Get-BitsTransfer -MockWith {
            [pscustomobject]@{ DisplayName = 'old error'; JobState = 'Error'; ModificationTime = (Get-Date).AddDays(-3); OwnerAccount = 'a' }
            [pscustomobject]@{ DisplayName = 'new error'; JobState = 'Error'; ModificationTime = (Get-Date); OwnerAccount = 'a' }
            [pscustomobject]@{ DisplayName = 'old suspended'; JobState = 'Suspended'; ModificationTime = (Get-Date).AddDays(-3); OwnerAccount = 'a' }
        }
        Mock -CommandName Remove-BitsTransfer -RemoveParameterType 'BitsJob'
    }
    It 'counts only old jobs in an error state' {
        $objResult = & $script:objDef.Test @{ MinAgeHours = 24 }
        $objResult.JobCount | Should -Be 1
        $objResult.Message | Should -BeLike '*old error*'
    }
    It 'cancels a job that stays with a task of the system account' {
        Mock -CommandName Register-ScheduledTask
        Mock -CommandName Start-ScheduledTask -MockWith { $script:boolGone = $true }
        Mock -CommandName Unregister-ScheduledTask
        Mock -CommandName Start-Sleep
        $script:boolGone = $false
        Mock -CommandName Get-BitsTransfer -MockWith {
            if (-not $script:boolGone) { [pscustomobject]@{ JobId = [guid]::Empty; DisplayName = 'system'; JobState = 'Error'; ModificationTime = (Get-Date).AddDays(-3) } }
        }
        Mock -CommandName Remove-BitsTransfer -RemoveParameterType 'BitsJob' -MockWith { throw 'Access is denied.' }
        $objResult = & $script:objDef.Repair @{ MinAgeHours = 24; WhatIf = $false }
        $objResult.Status | Should -Be 'Repaired' -Because $objResult.Message
        Should -Invoke -CommandName Unregister-ScheduledTask -Times 1
    }
    It 'cancels nothing in a dry run' {
        (& $script:objDef.Repair @{ MinAgeHours = 24; WhatIf = $true }).Message | Should -BeLike '*cancel 1 BITS jobs: old error*'
        Should -Invoke -CommandName Remove-BitsTransfer -Times 0
    }
}

Describe 'Windows Update source' {
    BeforeAll { $script:objDef = Get-TestCheck -File '46-UpdateSource.check.ps1' }
    BeforeEach {
        $script:hashMain = @{ WUServer = 'http://sup:8530'; WUStatusServer = 'http://sup:8530' }
        $script:hashAu = @{ UseWUServer = 1 }
        $script:intFlags = 8197
        $script:hashMdm = $null
        # The shape of a live client (lab, 5.00.9146): the capabilities are the registry value CoManagementFlags of the
        # client. The policy class CCM_CoMgmt_Configuration has the enrollment settings and no capabilities, and
        # CCM_CloudClientConfig.CoManagementFlags is a site setting (1 on the lab).
        Mock -CommandName Get-CimInstance -MockWith {
            switch ($ClassName) {
                'CCM_CoMgmt_Configuration' { [pscustomobject]@{ MDMTenantID = 'tenant'; MDMEnrollmentUrl = 'https://enrollment.example' } }
                'CCM_CloudClientConfig' { [pscustomobject]@{ CoManagementFlags = 1; SiteSettingsKey = 1 } }
                'CCM_SoftwareUpdatesClientConfig' { [pscustomobject]@{ Enabled = $true } }
                default { [pscustomobject]@{ ContentLocation = 'http://sup:8530' } }
            }
        }
        Mock -CommandName Get-ItemProperty -MockWith {
            if ($LiteralPath -like '*PolicyManager*') { if ($script:hashMdm) { [pscustomobject]$script:hashMdm } }
            elseif ($LiteralPath -like '*\Microsoft\CCM') { if ($null -ne $script:intFlags) { [pscustomobject]@{ CoManagementFlags = $script:intFlags } } }
            elseif ($LiteralPath -like '*\AU') { [pscustomobject]$script:hashAu } else { [pscustomobject]$script:hashMain }
        }
    }
    It 'checks the source when the client has no co-management capabilities value' {
        # A server, or a client with no co-management policy: the registry value is not there.
        $script:intFlags = $null
        (& $script:objDef.Test @{ UpdateServer = '' }).Status | Should -Be 'Healthy'
    }
    It 'accepts the software update point of the client' {
        (& $script:objDef.Test @{ UpdateServer = '' }).Status | Should -Be 'Healthy'
    }
    It 'reports another server and UseWUServer 0' {
        $script:hashMain.WUServer = 'http://old:8530'
        $script:hashAu.UseWUServer = 0
        $objResult = & $script:objDef.Test @{ UpdateServer = '' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -BeLike '*WUServer is "http://old:8530"*UseWUServer is not 1*'
    }
    It 'reports an incomplete scan source policy' {
        $script:hashAu.UseUpdateClassPolicySource = 1
        $script:hashMain.SetPolicyDrivenUpdateSourceForQualityUpdates = 1
        (& $script:objDef.Test @{ UpdateServer = '' }).Message | Should -BeLike '*not complete (no value for Driver, Feature, Other updates)*'
    }
    It 'leaves the source alone when Intune has the workload' {
        $script:hashMain.WUServer = 'http://old:8530'
        Mock -CommandName Set-ItemProperty
        Mock -CommandName Remove-ItemProperty
        foreach ($strCase in 'flags', 'mdm') {
            $script:intFlags = 8197
            $script:hashMdm = $null
            if ($strCase -eq 'flags') { $script:intFlags = 8213 } else { $script:hashMdm = @{ DeferQualityUpdatesPeriodInDays = 3 } }
            $objResult = & $script:objDef.Test @{ UpdateServer = '' }
            $objResult.Status | Should -Be 'NotRun'
            $objResult.CanRepair | Should -BeFalse
            (& $script:objDef.Repair @{ UpdateServer = ''; WhatIf = $false }).Status | Should -Be 'NotRun'
        }
        Should -Invoke -CommandName Set-ItemProperty -Times 0
        Should -Invoke -CommandName Remove-ItemProperty -Times 0
    }
    It 'only reports a partial scan source when no server is wanted' {
        Mock -CommandName Get-CimInstance
        $script:hashAu.UseUpdateClassPolicySource = 1
        Mock -CommandName Remove-ItemProperty
        $objResult = & $script:objDef.Test @{ UpdateServer = '' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeFalse
        (& $script:objDef.Repair @{ UpdateServer = ''; WhatIf = $false }).Status | Should -Be 'NotRun'
        Should -Invoke -CommandName Remove-ItemProperty -Times 0
    }
    It 'gives Error, not a wanted source, when the client does not answer' {
        Mock -CommandName Get-CimInstance -MockWith { if ($ClassName -ne 'CCM_CoMgmt_Configuration') { throw 'WMI' } }
        Mock -CommandName Get-Service -MockWith { [pscustomobject]@{ Status = 'Running' } }
        (& $script:objDef.Test @{ UpdateServer = 'http://other:8530' }).Status | Should -Be 'Error'
    }
    It 'sets nothing in a dry run' {
        Mock -CommandName Set-ItemProperty
        (& $script:objDef.Repair @{ UpdateServer = ''; WhatIf = $true }).Message | Should -BeLike 'What if:*http://sup:8530*'
        Should -Invoke -CommandName Set-ItemProperty -Times 0
    }
}

Describe 'Missing Windows Installer files' {
    It 'loads with a Test and a Repair' {
        $objDef = Get-TestCheck -File '81-MissingInstallerFiles.check.ps1'
        $objDef.Test | Should -BeOfType [scriptblock]
        $objDef.Repair | Should -BeOfType [scriptblock]
    }
    It 'waits for msiexec with a limit' {
        $objDef = Get-TestCheck -File '81-MissingInstallerFiles.check.ps1'
        $objDef.Repair.ToString() | Should -Not -Match 'Start-Process[^\r\n]*-Wait'
        $objAst = $objDef.Repair.Ast.Find({ param($Node) ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($Node.Name -eq 'Wait-ChInstaller') }, $true)
        . ([scriptblock]::Create($objAst.Extent.Text))
        $objProcess = [pscustomobject]@{ Handle = 1; Limit = 0 }
        $objProcess | Add-Member -MemberType ScriptMethod -Name 'WaitForExit' -Value { param($Milliseconds) $this.Limit = $Milliseconds; $false }
        Wait-ChInstaller -Process $objProcess -Minutes 2 | Should -BeFalse
        $objProcess.Limit | Should -Be 120000
    }
}

Describe 'Test before repair' {
    BeforeAll {
        $strDir = Join-Path -Path $TestDrive -ChildPath 'RetestChecks'
        [void](New-Item -Path $strDir -ItemType Directory -Force)
        Set-Content -LiteralPath (Join-Path -Path $strDir -ChildPath '10-Again.check.ps1') -Value @'
@{ Id = 'Again'; Name = 'Again'; Kind = 'ScriptBlock'; Default = $true; Retest = $true; Settings = @{ State = ''; CanRepair = $true }
   Test = { param([hashtable]$Settings) if ($Settings.State -eq 'throw') { throw 'no' }; [pscustomobject]@{ Status = $Settings.State; Message = 'seen'; CanRepair = $Settings.CanRepair } }
   Repair = { param([hashtable]$Settings) $null = $Settings; [pscustomobject]@{ Status = 'Repaired'; Message = 'done' } } }
'@
        $script:objAgain = @(Get-ClientHealthCheck -Path $strDir)[0]
    }
    It 'repairs only a fault that the test finds again' {
        (Invoke-ClientHealthCheckRun -Check $script:objAgain -Mode Repair -CheckParameter @{ Again = @{ State = 'Issue' } }).Status | Should -Be 'Repaired'
        $objRow = Invoke-ClientHealthCheckRun -Check $script:objAgain -Mode Repair -CheckParameter @{ Again = @{ State = 'Healthy' } }
        $objRow.Status | Should -Be 'Healthy'
        $objRow.Finding | Should -Be 'Not repaired: seen'
        (Invoke-ClientHealthCheckRun -Check $script:objAgain -Mode Repair -CheckParameter @{ Again = @{ State = 'Issue'; CanRepair = $false } }).Finding | Should -BeLike 'Not repaired:*'
        (Invoke-ClientHealthCheckRun -Check $script:objAgain -Mode Repair -CheckParameter @{ Again = @{ State = 'throw' } }).Status | Should -Be 'Error'
    }
    It 'is on for each check with a new repair' {
        foreach ($strFile in '05-ConfigMgrClient', '08-SiteAssignment', '14-ClientVersion', '15-ClientDatabase', '16-ClientIdentity', '45-BitsJobs', '46-UpdateSource', '81-MissingInstallerFiles') {
            (Get-TestCheck -File "$strFile.check.ps1").Retest | Should -BeTrue -Because $strFile
        }
    }
}

Describe 'Copy of the install source' {
    BeforeAll {
        $script:strWindows = $env:windir
        $script:strSource = Join-Path -Path $TestDrive -ChildPath 'Source'
        [void](New-Item -Path $script:strSource -ItemType Directory -Force)
        Set-Content -LiteralPath (Join-Path -Path $script:strSource -ChildPath 'ccmsetup.exe') -Value 'x'
    }
    BeforeEach {
        $env:windir = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString())
        [void](New-Item -Path (Join-Path -Path $env:windir -ChildPath 'ClientHealthSetup-old') -ItemType Directory -Force)
        Mock -ModuleName ClientHealth -CommandName Get-Process
    }
    AfterEach { $env:windir = $script:strWindows }
    It 'copies to a new folder below the Windows folder and removes old copies' {
        InModuleScope ClientHealth -Parameters @{ Source = $script:strSource } {
            param($Source)
            (Copy-ClientHealthSetup -Source $Source -FolderName 'ClientHealthSetup-new' -SetupFileOnly).Count | Should -Be 0
        }
        Join-Path -Path $env:windir -ChildPath 'ClientHealthSetup-new\ccmsetup.exe' | Should -Exist
        Join-Path -Path $env:windir -ChildPath 'ClientHealthSetup-old' | Should -Not -Exist
    }
    It 'returns a failed copy and does not stop' {
        Mock -ModuleName ClientHealth -CommandName Copy-Item -MockWith { throw 'disk full' }
        InModuleScope ClientHealth -Parameters @{ Source = $script:strSource } {
            param($Source)
            $hashFailed = Copy-ClientHealthSetup -Source $Source -FolderName 'ClientHealthSetup-new' -SetupFileOnly 3> $null
            @($hashFailed.Values) | Should -Be 'disk full'
        }
    }
    It 'gives a RepairFailed row when the copy fails' {
        Mock -ModuleName ClientHealth -CommandName Copy-Item -MockWith { throw 'disk full' }
        $objCheck = [pscustomobject]@{ Id = 'Copy'; Name = 'Copy'; ColumnTitle = 'Copy'; Kind = 'ScriptBlock'; Available = $true; CanRepair = $true; Retest = $false; StopsClient = $false; Stage = 'InstallSource'
            Settings = @{ InstallSource = $script:strSource; ManagementPoint = 'mp01' }; DetectsProblems = $true; Compare = $null; RepairDescription = ''; ManualAction = ''
            Test = { }; Repair = { throw 'must not run' } }
        $objRow = Invoke-ClientHealthCheckRun -Check $objCheck -Mode Repair 3> $null
        $objRow.Status | Should -Be 'RepairFailed'
        $objRow.Finding | Should -BeLike '*install source was not copied*'
    }
    It 'removes and copies nothing while client setup runs' {
        Mock -ModuleName ClientHealth -CommandName Get-Process -MockWith { [pscustomobject]@{ Id = 1 } }
        InModuleScope ClientHealth -Parameters @{ Source = $script:strSource } {
            param($Source)
            $null = Copy-ClientHealthSetup -Source $Source -FolderName 'ClientHealthSetup-new' -SetupFileOnly
            Remove-ClientHealthSetup -FolderName 'ClientHealthSetup-old'
        }
        Join-Path -Path $env:windir -ChildPath 'ClientHealthSetup-old' | Should -Exist
        Join-Path -Path $env:windir -ChildPath 'ClientHealthSetup-new' | Should -Not -Exist
    }
}

Describe 'Expected values' {
    It 'reads the empty values from the site' {
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthSiteQuery -MockWith {
            switch -Wildcard ($Query) {
                '*FROM SMS_Site *' { [pscustomobject]@{ ServerName = 'cm.contoso.com'; Version = '5.00.9000.1000' } }
                '*SMS_SystemResourceList*' { [pscustomobject]@{ ServerName = 'mp.contoso.com' } }
                '*SMS_CM_UpdatePackages*' {
                    [pscustomobject]@{ FullVersion = '5.00.9000.1000'; ClientVersion = '5.00.9000.1009' }
                    [pscustomobject]@{ FullVersion = '5.00.9999.1000'; ClientVersion = '5.00.9999.1007' }
                    [pscustomobject]@{ FullVersion = '5.00.9000.1017'; ClientVersion = '' }
                }
            }
        }
        $hashSite = Get-ClientHealthSiteValue -Site @{ SmsProvider = 'sms'; SiteCode = 'ABC'; InstallSource = '' }
        $hashSite.InstallSource | Should -Be '\\cm.contoso.com\SMS_ABC\Client'
        $hashSite.ManagementPoint | Should -Be 'mp.contoso.com'
        $hashSite.ClientVersion | Should -Be '5.00.9000.1009'
    }
    It 'keeps the given values and asks no site without a provider' {
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthSiteQuery
        $hashSite = Get-ClientHealthSiteValue -Site @{ SiteCode = 'ABC'; ClientVersion = '1.2.3.4' }
        $hashSite.ClientVersion | Should -Be '1.2.3.4'
        $hashSite.InstallSource | Should -Be ''
        Should -Invoke -ModuleName ClientHealth -CommandName Invoke-ClientHealthSiteQuery -Times 0
    }
    It 'fills an empty setting of a check, and -CheckParameter wins' {
        $strDir = Join-Path -Path $TestDrive -ChildPath 'SiteChecks'
        [void](New-Item -Path $strDir -ItemType Directory -Force)
        Set-Content -LiteralPath (Join-Path -Path $strDir -ChildPath '10-Echo.check.ps1') -Value @'
@{ Id = 'Echo'; Name = 'Echo'; Kind = 'ScriptBlock'; Default = $true; Settings = @{ SiteCode = '' }
   Test = { param([hashtable]$Settings) [pscustomobject]@{ Status = 'Issue'; Message = "site $($Settings.SiteCode)" } } }
'@
        $arrCheck = @(Get-ClientHealthCheck -Path $strDir)
        (Invoke-ClientHealthScan -Check $arrCheck -Site @{ SiteCode = 'ABC' }).Finding | Should -Be 'site ABC'
        (Invoke-ClientHealthScan -Check $arrCheck -Site @{ SiteCode = 'ABC' } -CheckParameter @{ Echo = @{ SiteCode = 'DEF' } }).Finding | Should -Be 'site DEF'
    }
}
