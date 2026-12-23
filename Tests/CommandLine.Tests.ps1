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
