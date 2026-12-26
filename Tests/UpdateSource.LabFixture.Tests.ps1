#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Test blocks read the variables through the script scope.')]
param ()

# Fixture proof of the check UpdateSource on a client where Intune holds the Windows Update policies (W-04).
# The lab cannot make this state for real: the site has no Microsoft Entra tenant and no Intune subscription, the
# clients are not Microsoft Entra joined, and co-management needs all three. The tests make the state that the check
# reads on a real ConfigMgr client and run the real check on it, with no mock:
#   - the registry value HKLM\SOFTWARE\Microsoft\CCM\CoManagementFlags, where the client keeps the co-management
#     capabilities that are in effect (8197: ConfigMgr holds the Windows Update policies, 8213: Intune holds them);
#   - a Windows Update policy value of an MDM authority below HKLM\SOFTWARE\Microsoft\PolicyManager\current\device\Update;
#   - a wrong WUStatusServer policy value, so that the check has a fault that it would repair when ConfigMgr holds the
#     workload. The tests show that the fault stays while Intune holds it.
# The tests need an elevated session on a computer with a ConfigMgr client that manages software updates and whose
# Windows Update source is correct. Without that they skip and change nothing. After the tests, each value is as it was.

BeforeDiscovery {
    $script:boolReady = $false
    try {
        $boolAdmin = ([System.Security.Principal.WindowsPrincipal][System.Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($boolAdmin -and ($null -ne (Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue))) {
            $objDefinition = & (Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Checks') -ChildPath '46-UpdateSource.check.ps1')
            # Read only. A source that is wrong already, or that another authority holds, gives no clean start.
            $script:boolReady = ([string](& $objDefinition.Test @{ UpdateServer = '' }).Status -eq 'Healthy')
        }
    } catch {
        $script:boolReady = $false
    }
}

Describe 'Windows Update source on a client where Intune holds the Windows Update policies (lab fixture)' -Skip:(-not $script:boolReady) {
    BeforeAll {
        $script:strRepository = Split-Path -Path $PSScriptRoot -Parent
        Import-Module -Name (Join-Path -Path $script:strRepository -ChildPath 'Module\ClientHealth.psd1') -Force
        $script:objDef = & (Join-Path -Path $script:strRepository -ChildPath 'Checks\46-UpdateSource.check.ps1')
        $script:strClientKey = 'HKLM:\SOFTWARE\Microsoft\CCM'
        $script:strPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $script:strMdmKey = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update'
        $script:strWrong = 'http://client-health-fixture.invalid:8530'

        function Get-FixtureValue {
            param([string]$Key, [string]$Name)
            $objKey = Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue
            if (($null -eq $objKey) -or ($null -eq $objKey.PSObject.Properties[$Name])) { return $null }
            $objKey.PSObject.Properties[$Name].Value
        }

        function Set-FixtureCapability {
            param([int]$Value)
            Set-ItemProperty -LiteralPath $script:strClientKey -Name 'CoManagementFlags' -Value $Value -Type DWord -ErrorAction Stop
        }

        # All values of the Windows Update policy key and of its AU key, as one text.
        function Get-FixturePolicyText {
            $listLine = New-Object -TypeName 'System.Collections.Generic.List[string]'
            foreach ($strKey in @($script:strPolicyKey, "$($script:strPolicyKey)\AU")) {
                $objKey = Get-Item -LiteralPath $strKey -ErrorAction SilentlyContinue
                if ($null -eq $objKey) { continue }
                foreach ($strName in @($objKey.GetValueNames() | Sort-Object)) {
                    $listLine.Add(('{0}|{1}|{2}|{3}' -f $strKey, $strName, $objKey.GetValueKind($strName), (@($objKey.GetValue($strName)) -join ',')))
                }
            }
            $listLine -join "`n"
        }

        # The state before the tests.
        $script:objOldCapability = Get-FixtureValue -Key $script:strClientKey -Name 'CoManagementFlags'
        $script:strOldStatusServer = [string](Get-FixtureValue -Key $script:strPolicyKey -Name 'WUStatusServer')
        $script:boolMdmKeyMade = $false
        Set-ItemProperty -LiteralPath $script:strPolicyKey -Name 'WUStatusServer' -Value $script:strWrong -Type String -ErrorAction Stop
    }

    AfterAll {
        if ($script:strPolicyKey) {
            Set-ItemProperty -LiteralPath $script:strPolicyKey -Name 'WUStatusServer' -Value $script:strOldStatusServer -Type String -ErrorAction SilentlyContinue
        }
        if ($script:strClientKey) {
            if ($null -eq $script:objOldCapability) {
                Remove-ItemProperty -LiteralPath $script:strClientKey -Name 'CoManagementFlags' -ErrorAction SilentlyContinue
            } else {
                Set-ItemProperty -LiteralPath $script:strClientKey -Name 'CoManagementFlags' -Value ([int]$script:objOldCapability) -Type DWord -ErrorAction SilentlyContinue
            }
        }
        # The key did not exist before the tests, so the key goes.
        if ($script:boolMdmKeyMade -and (Test-Path -LiteralPath $script:strMdmKey)) {
            Remove-Item -LiteralPath $script:strMdmKey -Recurse -Force -ErrorAction SilentlyContinue
        }
        Remove-Module -Name ClientHealth -Force -ErrorAction SilentlyContinue
    }

    It 'finds the wrong status server and offers the repair while ConfigMgr holds the workload (capabilities 8197)' {
        Set-FixtureCapability -Value 8197
        $objResult = & $script:objDef.Test @{ UpdateServer = '' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
        $objResult.Message | Should -BeLike ('*WUStatusServer is "{0}"*' -f $script:strWrong)
    }

    It 'reports that the source is not checked while Intune holds the workload (capabilities 8213)' {
        Set-FixtureCapability -Value 8213
        $objResult = & $script:objDef.Test @{ UpdateServer = '' }
        $objResult.Status | Should -Be 'NotRun'
        $objResult.CanRepair | Should -BeFalse
        $objResult.Message | Should -Be 'Not checked: co-management gives the Windows Update policies to Intune.'
    }

    It 'changes no policy value in the repair while Intune holds the workload' {
        Set-FixtureCapability -Value 8213
        $strBefore = Get-FixturePolicyText
        $objResult = & $script:objDef.Repair @{ UpdateServer = ''; WhatIf = $false }
        $objResult.Status | Should -Be 'NotRun'
        $objResult.Message | Should -Be 'Not repaired: co-management gives the Windows Update policies to Intune.'
        Get-FixturePolicyText | Should -Be $strBefore
        Get-FixtureValue -Key $script:strPolicyKey -Name 'WUStatusServer' | Should -Be $script:strWrong
    }

    It 'gives a Not Run row and repairs nothing through the scan and the repair of the tool' {
        Set-FixtureCapability -Value 8213
        $objCheck = Get-ClientHealthCheck -Id 'UpdateSource'
        $strBefore = Get-FixturePolicyText
        $objScan = Invoke-ClientHealthCheckRun -Check $objCheck -Mode Check
        $objScan.Status | Should -Be 'NotRun'
        $objScan.CanRepair | Should -BeFalse
        $objScan.Finding | Should -BeLike 'Not checked: co-management gives the Windows Update policies to Intune*'
        $objRepair = Invoke-ClientHealthCheckRun -Check $objCheck -Mode Repair
        $objRepair.Status | Should -Be 'NotRun'
        $objRepair.Finding | Should -BeLike 'Not repaired:*co-management gives the Windows Update policies to Intune*'
        Get-FixturePolicyText | Should -Be $strBefore
    }

    It 'reports not checked and changes nothing when an MDM authority has set a Windows Update policy' {
        if (Test-Path -LiteralPath $script:strMdmKey) {
            Set-ItResult -Skipped -Because 'the computer has Windows Update policy of an MDM authority already'
            return
        }
        Set-FixtureCapability -Value 8197
        # The form that an MDM authority writes: the value, its provider count and the provider that wins.
        [void](New-Item -Path $script:strMdmKey -Force -ErrorAction Stop)
        $script:boolMdmKeyMade = $true
        Set-ItemProperty -LiteralPath $script:strMdmKey -Name 'DeferQualityUpdatesPeriodInDays' -Value 0 -Type DWord -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:strMdmKey -Name 'DeferQualityUpdatesPeriodInDays_ProviderSet' -Value 1 -Type DWord -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:strMdmKey -Name 'DeferQualityUpdatesPeriodInDays_WinningProvider' -Value '11111111-2222-3333-4444-555555555555' -Type String -ErrorAction Stop
        try {
            $strBefore = Get-FixturePolicyText
            $objResult = & $script:objDef.Test @{ UpdateServer = '' }
            $objResult.Status | Should -Be 'NotRun'
            $objResult.CanRepair | Should -BeFalse
            $objResult.Message | Should -Be 'Not checked: an MDM authority sets Windows Update policy on the computer.'
            (& $script:objDef.Repair @{ UpdateServer = ''; WhatIf = $false }).Status | Should -Be 'NotRun'
            Get-FixturePolicyText | Should -Be $strBefore
        } finally {
            Remove-Item -LiteralPath $script:strMdmKey -Recurse -Force -ErrorAction SilentlyContinue
            $script:boolMdmKeyMade = Test-Path -LiteralPath $script:strMdmKey
        }
    }

    It 'reads the capabilities and the MDM policy from the 64-bit registry in a 32-bit PowerShell' {
        # A 32-bit PowerShell gets HKLM\SOFTWARE\Microsoft from WOW6432Node. The check must not read the values there.
        $strHost32 = Join-Path -Path $env:windir -ChildPath 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
        if ((-not [Environment]::Is64BitOperatingSystem) -or (-not (Test-Path -LiteralPath $strHost32))) {
            Set-ItResult -Skipped -Because 'the computer has no 32-bit Windows PowerShell on 64-bit Windows'
            return
        }
        $strCheckFile = Join-Path -Path $script:strRepository -ChildPath 'Checks\46-UpdateSource.check.ps1'
        $strCommand = "`$objDefinition = & '{0}'; `$objResult = & `$objDefinition.Test @{{ UpdateServer = '' }}; '{{0}}|{{1}}|{{2}}' -f [Environment]::Is64BitProcess, `$objResult.Status, `$objResult.Message" -f $strCheckFile.Replace("'", "''")
        Set-FixtureCapability -Value 8213
        $strOut = [string](@(& $strHost32 -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $strCommand) | Select-Object -Last 1)
        $strOut | Should -Be 'False|NotRun|Not checked: co-management gives the Windows Update policies to Intune.'
        Set-FixtureCapability -Value 8197
        (([string](@(& $strHost32 -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $strCommand) | Select-Object -Last 1)) -split '\|')[1] | Should -Be 'Issue'
        if (Test-Path -LiteralPath $script:strMdmKey) { return }
        [void](New-Item -Path $script:strMdmKey -Force -ErrorAction Stop)
        $script:boolMdmKeyMade = $true
        try {
            Set-ItemProperty -LiteralPath $script:strMdmKey -Name 'DeferQualityUpdatesPeriodInDays' -Value 0 -Type DWord -ErrorAction Stop
            $strOut = [string](@(& $strHost32 -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $strCommand) | Select-Object -Last 1)
            $strOut | Should -Be 'False|NotRun|Not checked: an MDM authority sets Windows Update policy on the computer.'
        } finally {
            Remove-Item -LiteralPath $script:strMdmKey -Recurse -Force -ErrorAction SilentlyContinue
            $script:boolMdmKeyMade = Test-Path -LiteralPath $script:strMdmKey
        }
    }

    It 'checks the source again when the capabilities value is not there (no co-management)' {
        Remove-ItemProperty -LiteralPath $script:strClientKey -Name 'CoManagementFlags' -ErrorAction SilentlyContinue
        $objResult = & $script:objDef.Test @{ UpdateServer = '' }
        $objResult.Status | Should -Be 'Issue'
        $objResult.CanRepair | Should -BeTrue
    }
}
