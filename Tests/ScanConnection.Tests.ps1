#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests of a scan with computers that do not answer and a computer where the account is not an administrator (Q-262).
    The connection test and the check run are mocked, so no WinRM, no network and no window is used. Run them on a lab computer,
    not on the development PC (vault rule).
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:Root -ChildPath 'Module\ClientHealth.psd1') -Force
}

Describe 'A scan with a computer that does not answer and a computer with no administrator rights' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -MockWith {
            @(
                [pscustomobject]@{ ComputerName = 'PC-OK'; Reachable = $true; IsAdmin = $true; PSVersion = '5.1'; Message = ''; Reason = '' }
                [pscustomobject]@{ ComputerName = 'PC-USER'; Reachable = $true; IsAdmin = $false; PSVersion = '5.1'; Message = ''; Reason = '' }
                [pscustomobject]@{ ComputerName = 'PC-OFF'; Reachable = $false; IsAdmin = $false; PSVersion = ''; Message = 'WinRM did not answer. The log file has the reason.'; Reason = 'The server name cannot be resolved.' }
            )
        }
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthCheckRun -MockWith {
            foreach ($strName in $ComputerName) {
                New-ClientHealthResult -ComputerName $strName -Check $Check -Mode 'Check' -Status 'Healthy' -ExitCode 0 -Finding 'Fine.'
            }
        }
        $script:Check = @([pscustomobject]@{ Id = 'Alpha'; Name = 'Alpha check'; ColumnTitle = 'Alpha'; CanRepair = $false; ManualAction = ''; Available = $true })
        $script:Row = @(Invoke-ClientHealthScan -ComputerName 'PC-OK', 'PC-USER', 'PC-OFF' -Check $script:Check)
    }

    It 'gives the computer that does not answer one Connection row, with the status Unreachable and exit code 4' {
        $arrOff = @($script:Row | Where-Object { $_.ComputerName -eq 'PC-OFF' })
        $arrOff.Count | Should -Be 1
        $arrOff[0].CheckId | Should -Be 'Connection'
        $arrOff[0].Status | Should -Be 'Unreachable'
        $arrOff[0].ExitCode | Should -Be 4
        $arrOff[0].Finding | Should -Be 'WinRM did not answer. The log file has the reason.'
        $arrOff[0].Reason | Should -Be 'The server name cannot be resolved.'
    }

    It 'gives the computer with no administrator rights a Connection row with the status Issue, and still runs the checks on it' {
        $arrUser = @($script:Row | Where-Object { $_.ComputerName -eq 'PC-USER' })
        @($arrUser | Where-Object { $_.CheckId -eq 'Connection' }).Count | Should -Be 1
        $objConnection = @($arrUser | Where-Object { $_.CheckId -eq 'Connection' })[0]
        $objConnection.Status | Should -Be 'Issue'
        $objConnection.ExitCode | Should -Be 1
        $objConnection.Finding | Should -Match 'not an administrator'
        @($arrUser | Where-Object { $_.CheckId -eq 'Alpha' }).Count | Should -Be 1
    }

    It 'runs no check on the computer that does not answer, and adds no Connection row for a computer that answers as an administrator' {
        @($script:Row | Where-Object { $_.ComputerName -eq 'PC-OFF' -and $_.CheckId -ne 'Connection' }).Count | Should -Be 0
        @($script:Row | Where-Object { $_.ComputerName -eq 'PC-OK' -and $_.CheckId -eq 'Connection' }).Count | Should -Be 0
        @($script:Row | Where-Object { $_.ComputerName -eq 'PC-OK' -and $_.CheckId -eq 'Alpha' }).Count | Should -Be 1
    }

    It 'puts a Connection column before the check columns of the matrix, with the status of each computer' {
        $arrLine = @(ConvertTo-ClientHealthMatrix -Result $script:Row -Check $script:Check)
        $arrLine.Count | Should -Be 3
        $arrName = @($arrLine[0].PSObject.Properties.Name)
        $arrName.IndexOf('Connection') | Should -BeGreaterThan -1
        $arrName.IndexOf('Connection') | Should -BeLessThan $arrName.IndexOf('Alpha')
        $objOff = $arrLine | Where-Object { $_.ComputerName -eq 'PC-OFF' }
        $objOff.Connection | Should -Be 'Unreachable'
        $objOff.Alpha | Should -Be ''
        $objOff.Worst | Should -Be 'Unreachable'
        ($arrLine | Where-Object { $_.ComputerName -eq 'PC-USER' }).Connection | Should -Be 'Issue'
        ($arrLine | Where-Object { $_.ComputerName -eq 'PC-OK' }).Connection | Should -Be ''
    }

    It 'has no Connection column when every computer answers as an administrator' {
        $arrRow = @($script:Row | Where-Object { $_.CheckId -ne 'Connection' })
        $arrLine = @(ConvertTo-ClientHealthMatrix -Result $arrRow -Check $script:Check)
        $arrLine[0].PSObject.Properties.Name | Should -Not -Contain 'Connection'
    }

    It 'writes the Connection rows to the report, in the list and in the matrix file' {
        $strBase = Join-Path -Path $TestDrive -ChildPath 'offline-report'
        $arrFile = @(Export-ClientHealthReport -Result $script:Row -Path $strBase -Format 'Csv' -Check $script:Check)
        $arrFile.Count | Should -Be 2
        $arrList = @(Import-Csv -LiteralPath ($arrFile | Where-Object { $_ -notlike '*-matrix.csv' }))
        @($arrList | Where-Object { $_.CheckId -eq 'Connection' -and $_.Status -eq 'Unreachable' -and $_.ComputerName -eq 'PC-OFF' }).Count | Should -Be 1
        $arrMatrix = @(Import-Csv -LiteralPath ($arrFile | Where-Object { $_ -like '*-matrix.csv' }))
        $arrMatrix[0].PSObject.Properties.Name | Should -Contain 'Connection'
    }
}
