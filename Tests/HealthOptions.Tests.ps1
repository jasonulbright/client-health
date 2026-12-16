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
    BeforeEach { Mock -CommandName Get-ItemProperty }
    It 'uses the management point and puts parameters before properties' {
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01.contoso.com'; SiteCode = 'ABC' } -Force |
            Should -Be '/mp:mp01.contoso.com /forceinstall SMSSITECODE=ABC'
    }
    It 'uses the copied install source without a management point, and AUTO without a site code' {
        Get-ChSetupArgument -Settings @{ StagedInstallSource = 'C:\Stage'; InstallSource = '\\srv\Client' } |
            Should -Be '/source:"C:\Stage" SMSSITECODE=AUTO'
    }
    It 'keeps the fallback status point and the DNS suffix of the last installation' {
        Mock -CommandName Get-ItemProperty -MockWith { [pscustomobject]@{ LastSuccessfulInstallParams = ' "/mp:mp01" FSP="fsp01.contoso.com" DNSSUFFIX="contoso.com" SMSSITECODE="OLD"' } }
        Get-ChSetupArgument -Settings @{ ManagementPoint = 'mp01'; SiteCode = 'ABC' } |
            Should -Be '/mp:mp01 SMSSITECODE=ABC FSP=fsp01.contoso.com DNSSUFFIX=contoso.com'
    }
    It 'starts nothing in a dry run' {
        Mock -CommandName Start-Process
        $objResult = Install-ChClient -Settings @{ ManagementPoint = 'mp01'; SiteCode = 'ABC'; WhatIf = $true }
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
        Mock -CommandName Get-Process
        Mock -CommandName Stop-ChClientService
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
        $objResult = & $script:objDef.Test @{ ManagementPoint = 'mp01' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -BeLike '*broken*'
    }
    It 'installs a missing client in a dry run' {
        Mock -CommandName Get-CimInstance
        $objResult = & $script:objDef.Repair @{ ManagementPoint = 'mp01'; SiteCode = 'ABC'; WhatIf = $true }
        $objResult.Message | Should -BeLike 'What if: run ccmsetup.exe*SMSSITECODE=ABC'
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
    It 'reports a wrong site code with a repair' {
        $objResult = & $script:objDef.Test @{ SiteCode = 'ABC' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike '*site XYZ, not to ABC*'
    }
    It 'accepts the wanted site code, and any site code when none is wanted' {
        (& $script:objDef.Test @{ SiteCode = 'xyz' }).Status | Should -Be 'Healthy'
        (& $script:objDef.Test @{ SiteCode = '' }).Status | Should -Be 'Healthy'
    }
    It 'assigns nothing in a dry run' {
        (& $script:objDef.Repair @{ SiteCode = 'ABC'; WhatIf = $true }).Message | Should -BeLike 'What if: assign the client to site ABC*'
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
    It 'reports a failed database check of ccmeval' {
        Set-Content -LiteralPath (Join-Path -Path $script:strClient -ChildPath 'CcmEvalReport.xml') -Value '<ClientHealthReport><HealthChecks><HealthCheck ID="7B9F8FF6-EDF7-42CA-A67F-073A2E161C19">Failed</HealthCheck></HealthChecks></ClientHealthReport>'
        (& $script:objDef.Test @{}).Message | Should -BeLike '*ccmeval says: Failed*'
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
    It 'reports a client ID that the site has for another computer' {
        $objResult = & $script:objDef.Compare (New-Answer) $script:hashSite { New-Record; New-Record -Name 'PC02' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike '*another computer: PC02*'
    }
    It 'reports an obsolete record' {
        (& $script:objDef.Compare (New-Answer) $script:hashSite { New-Record -Obsolete 1 }).Message | Should -BeLike '*obsolete*'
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
        Mock -CommandName Get-CimInstance -MockWith {
            if ($ClassName -eq 'CCM_SoftwareUpdatesClientConfig') { [pscustomobject]@{ Enabled = $true } } else { [pscustomobject]@{ ContentLocation = 'http://sup:8530' } }
        }
        Mock -CommandName Get-ItemProperty -MockWith {
            if ($LiteralPath -like '*\AU') { [pscustomobject]$script:hashAu } else { [pscustomobject]$script:hashMain }
        }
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
