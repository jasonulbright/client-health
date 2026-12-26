#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests that start Invoke-ClientHealth.ps1 as a process of its own (Q-262): the exit code, the list of checks and the report
    of a real run. The child process is the PowerShell host of the test run, so each test runs under Windows PowerShell 5.1 and under
    PowerShell 7. The runs only read: one check, this computer, and a computer name that cannot be resolved. They open no window.
    Run them on a lab computer, not on the development PC (vault rule).
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    $script:ScriptPath = Join-Path -Path $script:Root -ChildPath 'Invoke-ClientHealth.ps1'
    $script:HostExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName

    function Invoke-ChildRun {
        param([string[]]$Argument)
        # Pester sets the preference to Stop, and a native command that writes to stderr would then stop the test.
        $ErrorActionPreference = 'Continue'
        $arrOut = @(& $script:HostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script:ScriptPath @Argument 2>&1)
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($arrOut | Out-String) }
    }
}

Describe 'Invoke-ClientHealth.ps1 as a process of its own' {
    It 'lists the checks and ends with exit code 0' {
        $objRun = Invoke-ChildRun -Argument @('-ListChecks')
        $objRun.ExitCode | Should -Be 0
        $objRun.Output | Should -Match 'DiskSpace'
        $objRun.Output | Should -Match 'ComponentStore'
    }

    It 'scans this computer with one check, writes the report, and ends with exit code 0 or 1' {
        $strReport = Join-Path -Path $TestDrive -ChildPath 'local'
        $objRun = Invoke-ChildRun -Argument @('-Check', 'DiskSpace', '-ReportPath', $strReport, '-ReportFormat', 'Json')
        $objRun.ExitCode | Should -BeIn @(0, 1)
        $arrFile = @(Get-ChildItem -LiteralPath $strReport -Filter '*.json' -File)
        $arrFile.Count | Should -Be 1
        $arrRow = @(Get-Content -LiteralPath $arrFile[0].FullName -Raw | ConvertFrom-Json)
        $arrRow.Count | Should -Be 1
        $arrRow[0].CheckId | Should -Be 'DiskSpace'
        $arrRow[0].ComputerName | Should -Be $env:COMPUTERNAME
        $arrRow[0].Status | Should -BeIn @('Healthy', 'Issue')
    }

    It 'splits a list of checks in a dry run of the repairs' {
        # -WhatIf stopped the split of "-Check A,B", so no check was selected (exit code 3).
        $strReport = Join-Path -Path $TestDrive -ChildPath 'whatif'
        $objRun = Invoke-ChildRun -Argument @('-Check', 'DiskSpace,AdminShare', '-Repair', '-WhatIf', '-ReportPath', $strReport, '-ReportFormat', 'Json')
        $objRun.ExitCode | Should -BeIn @(0, 1)
        $objRun.Output | Should -Not -Match 'Set variable'
        $arrFile = @(Get-ChildItem -LiteralPath $strReport -Filter '*.json' -File)
        $arrFile.Count | Should -Be 1
        $arrRow = @(Get-Content -LiteralPath $arrFile[0].FullName -Raw | ConvertFrom-Json)
        @($arrRow | Where-Object -FilterScript { $_.Mode -eq 'Check' } | ForEach-Object -Process { $_.CheckId } | Sort-Object) | Should -Be @('AdminShare', 'DiskSpace')
    }

    It 'gives the check after a repair the expected values of the site' {
        # Lab, client upgrade of DC01: the check after the repair got no client version of the site and said "No wanted version"
        # (exit code 3). A copy of the script runs here with a module that only records what the script passes on.
        $strApp = Join-Path -Path $TestDrive -ChildPath 'recheck'
        $strModule = Join-Path -Path $strApp -ChildPath 'Module'
        $null = New-Item -ItemType Directory -Path $strModule -Force
        Copy-Item -LiteralPath $script:ScriptPath -Destination $strApp
        $strRecord = Join-Path -Path $strApp -ChildPath 'recheck-site.json'
        Set-Content -LiteralPath (Join-Path -Path $strModule -ChildPath 'ClientHealth.psd1') -Encoding ASCII -Value "@{ RootModule = 'ClientHealth.psm1'; ModuleVersion = '1.0'; FunctionsToExport = '*' }"
        $strStub = @'
function New-StubRow { param([string]$Mode, [string]$Status, [bool]$CanRepair) [pscustomobject]@{ ComputerName = 'PC01'; CheckId = 'ClientVersion'; Mode = $Mode; Status = $Status; CanRepair = $CanRepair; Local = $false; ExitCode = 0 } }
function Resolve-ClientHealthTarget { 'PC01' }
function Get-ClientHealthCountText { param($Count, $Noun) "$Count $Noun" }
function Get-ClientHealthCheck { [pscustomobject]@{ Id = 'ClientVersion'; Name = 'Client Version' } }
function Invoke-ClientHealthScan { New-StubRow -Mode 'Check' -Status 'Issue' -CanRepair $true }
function Invoke-ClientHealthRepair { [CmdletBinding(SupportsShouldProcess = $true)] param($Result, $Check, $Credential, $ThrottleLimit, $CheckParameter, $Site) New-StubRow -Mode 'Repair' -Status 'Repaired' -CanRepair $false }
function Get-ClientHealthSiteValue { param([hashtable]$Site, $Credential) $hashSite = @{} + $Site; $hashSite['ClientVersion'] = '5.00.9146.1009'; $hashSite }
function Invoke-ClientHealthCheckRun {
    param($Check, $ComputerName, $Mode, $Credential, $ThrottleLimit, $CheckParameter, [hashtable]$Site)
    Set-Content -LiteralPath (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'recheck-site.json') -Value (ConvertTo-Json -InputObject $Site)
    New-StubRow -Mode 'Check' -Status 'Healthy' -CanRepair $false
}
function Get-ClientHealthExitCode { 0 }
'@
        Set-Content -LiteralPath (Join-Path -Path $strModule -ChildPath 'ClientHealth.psm1') -Encoding ASCII -Value $strStub
        $ErrorActionPreference = 'Continue'
        $strTarget = 'PC01'
        $arrOut = @(& $script:HostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path -Path $strApp -ChildPath 'Invoke-ClientHealth.ps1') -ComputerName $strTarget -SmsProvider sms01 -SiteCode ABC -Repair -NoReport 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($arrOut | Out-String)
        Test-Path -LiteralPath $strRecord | Should -BeTrue -Because ($arrOut | Out-String)
        $objSite = Get-Content -LiteralPath $strRecord -Raw | ConvertFrom-Json
        $objSite.SmsProvider | Should -Be 'sms01'
        $objSite.ClientVersion | Should -Be '5.00.9146.1009'
    }

    It 'ends with exit code 4 and a Connection row for a computer that does not answer' {
        $strReport = Join-Path -Path $TestDrive -ChildPath 'offline'
        $objRun = Invoke-ChildRun -Argument @('-ComputerName', 'q262-offline.invalid', '-Check', 'DiskSpace', '-ReportPath', $strReport, '-ReportFormat', 'Json')
        $objRun.ExitCode | Should -Be 4
        $arrFile = @(Get-ChildItem -LiteralPath $strReport -Filter '*.json' -File)
        $arrFile.Count | Should -Be 1
        $arrRow = @(Get-Content -LiteralPath $arrFile[0].FullName -Raw | ConvertFrom-Json)
        $arrRow.Count | Should -Be 1
        $arrRow[0].CheckId | Should -Be 'Connection'
        $arrRow[0].Status | Should -Be 'Unreachable'
        $arrRow[0].ComputerName | Should -Be 'q262-offline.invalid'
    }
}
