#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalFunctions', '', Justification = 'Pester can mock only a command that exists. The stubs stand in for the Windows commands that a lab computer has.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'The test scripts read the variables that the mock bodies and the worker set.')]
param ()

<#
    Pester 5 tests of the dry run of a repair source that the app copies (Q-262): a dry run copies nothing, so this computer reads the
    source and compares its images with the build and the edition of each target. The Windows image commands, the remote read and the
    repair engine are mocked, so no image, no WinRM and no window is used. The worker of the window is cut out of the start script
    and run with those mocks. Run them on a lab computer, not on the development PC (vault rule).
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:Root -ChildPath 'Module\ClientHealth.psd1') -Force
    # Pester can mock only a command that exists. A computer without the Dism or Storage module gets a stub for the test.
    $script:Stub = @()
    foreach ($strName in 'Get-WindowsImage', 'Mount-DiskImage', 'Dismount-DiskImage', 'Get-DiskImage', 'Get-Volume') {
        if ($null -eq (Get-Command -Name $strName -ErrorAction SilentlyContinue)) {
            $script:Stub += $strName
            switch ($strName) {
                'Get-WindowsImage' { function global:Get-WindowsImage { [CmdletBinding()] param([string]$ImagePath, [int]$Index) } }
                'Mount-DiskImage' { function global:Mount-DiskImage { [CmdletBinding()] param([string]$ImagePath, [switch]$PassThru) } }
                'Get-DiskImage' { function global:Get-DiskImage { [CmdletBinding()] param([string]$ImagePath) } }
                'Dismount-DiskImage' { function global:Dismount-DiskImage { [CmdletBinding()] param([string]$ImagePath) } }
                'Get-Volume' { function global:Get-Volume { [CmdletBinding()] param($DiskImage) } }
            }
        }
    }
    $script:Wim = Join-Path -Path $TestDrive -ChildPath 'install.wim'
    [System.IO.File]::WriteAllBytes($script:Wim, (New-Object -TypeName 'byte[]' -ArgumentList 50))
    $script:Iso = Join-Path -Path $TestDrive -ChildPath 'win.iso'
    [System.IO.File]::WriteAllBytes($script:Iso, (New-Object -TypeName 'byte[]' -ArgumentList 50))
    $script:Media = Join-Path -Path $TestDrive -ChildPath 'media'
    [void](New-Item -Path (Join-Path -Path $script:Media -ChildPath 'sources') -ItemType Directory -Force)
    [System.IO.File]::WriteAllBytes((Join-Path -Path $script:Media -ChildPath 'sources\install.wim'), (New-Object -TypeName 'byte[]' -ArgumentList 50))
    $script:Plain = Join-Path -Path $TestDrive -ChildPath 'plain'
    [void](New-Item -Path $script:Plain -ItemType Directory -Force)
    # A drive letter that no volume uses, so that a mounted ISO has no files to read.
    $script:FreeLetter = ([char[]]'ZYXWVUTSRQ' | Where-Object { -not (Test-Path -LiteralPath ('{0}:\' -f $_)) } | Select-Object -First 1)
}

AfterAll {
    foreach ($strName in $script:Stub) { Remove-Item -Path ('Function:\{0}' -f $strName) -ErrorAction SilentlyContinue }
}

Describe 'Test-ClientHealthSourceImage reads a WIM file' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Get-WindowsImage -MockWith {
            # Pester sets a mock variable for a bound parameter only, and Invoke-Checks.ps1 runs with StrictMode Latest. $PSBoundParameters does not hold it in a mock.
            if ((Get-Variable -Name Index -ErrorAction Ignore) -and $Index -gt 0) {
                if ($Index -eq 1) { [pscustomobject]@{ ImageIndex = 1; EditionId = 'Core'; Version = '10.0.26100.1' } }
                else { [pscustomobject]@{ ImageIndex = 2; EditionId = 'Professional'; Version = '10.0.22621.1' } }
            } else {
                [pscustomobject]@{ ImageIndex = 1 }
                [pscustomobject]@{ ImageIndex = 2 }
            }
        }
    }

    It 'accepts an image of the edition and the build of the target' {
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Be ''
    }

    It 'reads the image under StrictMode Latest, as Invoke-Checks.ps1 runs it' {
        # The mock reads $Index only when the call binds it. Strict mode fails a mock that reads an unset variable.
        Set-StrictMode -Version Latest
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Core' -WarningAction SilentlyContinue
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Be ''
    }

    It 'does not warn when the version has three parts and the build is the build of the target' {
        Mock -ModuleName ClientHealth -CommandName Get-WindowsImage -ParameterFilter { [bool](Get-Variable -Name Index -ErrorAction Ignore) } -MockWith { [pscustomobject]@{ ImageIndex = 1; EditionId = 'Core'; Version = '10.0.26100' } }
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Be ''
    }

    It 'warns when the image of the edition is of another build' {
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Professional'
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Match '^The image build 10\.0\.22621\.1 is not the build of this Windows \(26100\)\.'
    }

    It 'fails when no image has the edition of the target' {
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Enterprise'
        $r.Ok | Should -BeFalse
        $r.Message | Should -Match 'No image in .*install\.wim has the edition Enterprise\.'
    }

    It 'fails when the source is not there' {
        $r = Test-ClientHealthSourceImage -Source (Join-Path -Path $TestDrive -ChildPath 'missing.wim') -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeFalse
        $r.Message | Should -Match '^The source .*missing\.wim was not found on '
    }

    It 'reads sources\install.wim in a folder' {
        $r = Test-ClientHealthSourceImage -Source $script:Media -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Be ''
        Should -Invoke -CommandName Get-WindowsImage -ModuleName ClientHealth -ParameterFilter { $ImagePath -like '*media\sources\install.wim' }
    }

    It 'uses a folder with no install file as it is, and reads no image' {
        $r = Test-ClientHealthSourceImage -Source $script:Plain -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        Should -Invoke -CommandName Get-WindowsImage -ModuleName ClientHealth -Times 0 -Exactly -ParameterFilter { $ImagePath -like '*plain*' }
    }
}

Describe 'Test-ClientHealthSourceImage reads an image that this computer cannot read' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Get-WindowsImage -MockWith { throw 'Elevated permissions are required to run DISM.' }
    }

    It 'gives a warning and not a failure' {
        $r = Test-ClientHealthSourceImage -Source $script:Wim -Build 26100 -Edition 'Core' -WarningAction SilentlyContinue
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Match 'was not read on this computer'
    }
}

Describe 'Test-ClientHealthSourceImage reads an ISO file' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Get-DiskImage -MockWith { [pscustomobject]@{ ImagePath = $ImagePath; Attached = $false } }
        Mock -ModuleName ClientHealth -CommandName Mount-DiskImage -MockWith { [pscustomobject]@{ ImagePath = $ImagePath } }
        # The real command takes a CIM instance of the disk image. The mock takes the object that the mock of Mount-DiskImage returns.
        Mock -ModuleName ClientHealth -CommandName Get-Volume -RemoveParameterType 'DiskImage' -MockWith ([scriptblock]::Create(('[pscustomobject]@{{ DriveLetter = ''{0}'' }}' -f $script:FreeLetter)))
        Mock -ModuleName ClientHealth -CommandName Dismount-DiskImage -MockWith { }
    }

    It 'mounts the ISO file and dismounts it at once' {
        $r = Test-ClientHealthSourceImage -Source $script:Iso -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        Should -Invoke -CommandName Mount-DiskImage -ModuleName ClientHealth -Times 1 -Exactly -ParameterFilter { $ImagePath -eq $script:Iso }
        Should -Invoke -CommandName Dismount-DiskImage -ModuleName ClientHealth -Times 1 -Exactly -ParameterFilter { $ImagePath -eq $script:Iso }
    }
}

Describe 'Test-ClientHealthSourceImage leaves an ISO file that is mounted already' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Get-DiskImage -MockWith { [pscustomobject]@{ ImagePath = $ImagePath; Attached = $true } }
        Mock -ModuleName ClientHealth -CommandName Mount-DiskImage -MockWith { [pscustomobject]@{ ImagePath = $ImagePath } }
        Mock -ModuleName ClientHealth -CommandName Get-Volume -RemoveParameterType 'DiskImage' -MockWith ([scriptblock]::Create(('[pscustomobject]@{{ DriveLetter = ''{0}'' }}' -f $script:FreeLetter)))
        Mock -ModuleName ClientHealth -CommandName Dismount-DiskImage -MockWith { }
    }

    It 'does not dismount it' {
        $r = Test-ClientHealthSourceImage -Source $script:Iso -Build 26100 -Edition 'Core'
        $r.Ok | Should -BeTrue
        Should -Invoke -CommandName Dismount-DiskImage -ModuleName ClientHealth -Times 0 -Exactly
    }
}

Describe 'Test-ClientHealthSourceImage dismounts an ISO file when the read stops' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Get-DiskImage -MockWith { [pscustomobject]@{ ImagePath = $ImagePath; Attached = $false } }
        Mock -ModuleName ClientHealth -CommandName Mount-DiskImage -MockWith { throw 'The image cannot be mounted.' }
        Mock -ModuleName ClientHealth -CommandName Dismount-DiskImage -MockWith { }
    }

    It 'gives a warning when the ISO file cannot be mounted, and dismounts nothing' {
        $r = Test-ClientHealthSourceImage -Source $script:Iso -Build 26100 -Edition 'Core' -WarningAction SilentlyContinue
        $r.Ok | Should -BeTrue
        $r.Warning | Should -Match 'was not read on this computer'
        Should -Invoke -CommandName Dismount-DiskImage -ModuleName ClientHealth -Times 0 -Exactly
    }
}

Describe 'Test-ClientHealthCopiedSource' {
    BeforeAll {
        Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthBlock -MockWith {
            [pscustomobject]@{
                Answer = @(
                    [pscustomobject]@{ PSComputerName = 'PC-A'; Build = 26100; Edition = 'Core' }
                    [pscustomobject]@{ PSComputerName = 'PC-B'; Build = 26100; Edition = 'Core' }
                    [pscustomobject]@{ PSComputerName = 'PC-C'; Build = 22621; Edition = 'Core' }
                    [pscustomobject]@{ PSComputerName = 'PC-D'; Build = 26100; Edition = 'Home' }
                )
                Error = @{ 'pc-off' = 'The server name cannot be resolved.' }
            }
        }
        Mock -ModuleName ClientHealth -CommandName Test-ClientHealthSourceImage -MockWith {
            if ($Edition -eq 'Home') { [pscustomobject]@{ Ok = $false; Message = 'No image in X has the edition Home.'; Warning = '' } }
            elseif ($Build -ne 26100) { [pscustomobject]@{ Ok = $true; Message = ''; Warning = ('The image build 10.0.26100.1 is not the build of this Windows ({0}).' -f $Build) } }
            else { [pscustomobject]@{ Ok = $true; Message = ''; Warning = '' } }
        }
        $script:Check = [pscustomobject]@{ Id = 'ComponentStore'; Name = 'Component Store (DISM and SFC)'; CanRepair = $false; ManualAction = '' }
        $script:RowList = @('PC-A', 'PC-B', 'PC-C', 'PC-D', 'PC-OFF') | ForEach-Object { [pscustomobject]@{ ComputerName = $_; CheckId = 'ComponentStore'; Local = $false } }
        $script:Out = Test-ClientHealthCopiedSource -Source 'C:\media\win.iso' -Row $script:RowList -Check $script:Check
    }

    It 'lets the computers with a usable image go on to the dry run' {
        @($script:Out.Pass | ForEach-Object { $_.ComputerName }) | Should -Be @('PC-A', 'PC-B', 'PC-C')
    }

    It 'gives a NotRun row of the dry run to a computer with no image of its edition' {
        $r = @($script:Out.Failed | Where-Object { $_.ComputerName -eq 'PC-D' })
        $r.Count | Should -Be 1
        $r[0].Status | Should -Be 'NotRun'
        $r[0].ExitCode | Should -Be 3
        $r[0].Mode | Should -Be 'WhatIf'
        $r[0].CheckId | Should -Be 'ComponentStore'
        $r[0].Finding | Should -Be 'No image in X has the edition Home.'
    }

    It 'gives a NotRun row, with the reason for the log, to a computer that did not answer' {
        $r = @($script:Out.Failed | Where-Object { $_.ComputerName -eq 'PC-OFF' })
        $r.Count | Should -Be 1
        $r[0].Status | Should -Be 'NotRun'
        $r[0].Finding | Should -Match 'did not answer'
        $r[0].Reason | Should -Be 'The server name cannot be resolved.'
    }

    It 'keeps the warning for the computer with another build, by lower case name' {
        $script:Out.Warning.Count | Should -Be 1
        $script:Out.Warning['pc-c'] | Should -Match 'is not the build of this Windows \(22621\)'
    }

    It 'reads the source once for each build and edition' {
        # PC-A and PC-B have the same build and edition.
        Should -Invoke -CommandName Test-ClientHealthSourceImage -ModuleName ClientHealth -Times 3 -Exactly -Scope Describe
    }

    It 'asks no computer and reads nothing when there is no row' {
        $r = Test-ClientHealthCopiedSource -Source 'C:\media\win.iso' -Row @() -Check $script:Check
        @($r.Pass).Count | Should -Be 0
        @($r.Failed).Count | Should -Be 0
        Should -Invoke -CommandName Invoke-ClientHealthBlock -ModuleName ClientHealth -Times 1 -Exactly -Scope Describe
    }
}

Describe 'The worker of the window runs a dry run with a copied source' {
    BeforeAll {
        $strShell = Join-Path -Path $script:Root -ChildPath 'start-clienthealth.ps1'
        $objAst = [System.Management.Automation.Language.Parser]::ParseFile($strShell, [ref]$null, [ref]$null)
        $objAssign = $objAst.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:WorkScript' }, $true)
        if (-not $objAssign) { throw 'The worker was not found in the start script.' }
        $script:Work = & ([scriptblock]::Create($objAssign.Right.Extent.Text))

        Mock -CommandName Invoke-ClientHealthRepair -MockWith {
            foreach ($objRow in @($Result)) {
                [pscustomobject]@{ ComputerName = $objRow.ComputerName; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Status = 'Issue'; ExitCode = 1; Finding = 'What if: run DISM /RestoreHealth.'; Mode = 'WhatIf'; Local = $objRow.Local }
            }
        }
        Mock -CommandName Invoke-ClientHealthCheckRun -MockWith { }
        Mock -CommandName Copy-ClientHealthSource -MockWith { @{ Path = @{ 'pc-remote1' = 'C:\Windows\ClientHealthSource-test\win.iso' }; Failed = @{}; Copied = @() } }
        Mock -CommandName Remove-ClientHealthSource -MockWith { @{} }
        Mock -CommandName Test-ClientHealthCopiedSource -MockWith {
            $objFail = [pscustomobject]@{ ComputerName = 'PC-REMOTE3'; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Status = 'NotRun'; ExitCode = 3; Finding = 'No image in X has the edition Home.'; Mode = 'WhatIf'; Local = $false }
            @{ Pass = @($Row | Where-Object { $_.ComputerName -ne 'PC-REMOTE3' }); Failed = @($objFail); Warning = @{ 'pc-remote2' = 'The image build 10.0.22621.1 is not the build of this Windows (26100).' } }
        }
        # A mock that has a Credential parameter does not take $null as the value.
        $script:Credential = New-Object -TypeName 'System.Management.Automation.PSCredential' -ArgumentList 'test', (New-Object -TypeName 'System.Security.SecureString')
        $script:Rows = @(
            [pscustomobject]@{ ComputerName = $env:COMPUTERNAME; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Local = $true; CanRepair = $true }
            [pscustomobject]@{ ComputerName = 'PC-REMOTE1'; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Local = $false; CanRepair = $true }
            [pscustomobject]@{ ComputerName = 'PC-REMOTE2'; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Local = $false; CanRepair = $true }
            [pscustomobject]@{ ComputerName = 'PC-REMOTE3'; CheckId = 'ComponentStore'; Check = 'Component Store (DISM and SFC)'; Local = $false; CanRepair = $true }
        )
        function Invoke-Worker {
            param([bool]$DryRun, [bool]$Copy)
            $hashArgument = @{ Kind = 'Repair'; Site = @{}; Rows = $script:Rows; WhatIf = $DryRun; Credential = $script:Credential; ThrottleLimit = 4
                Source = @{ Source = 'C:\media\win.iso'; Copy = $Copy; FolderName = 'ClientHealthSource-test' } }
            $hashState = [hashtable]::Synchronized(@{ Step = ''; Cancel = $false; Done = $false })
            & $script:Work $hashArgument $hashState
            return $hashState
        }
    }

    It 'reads the source for the other computers, copies nothing and runs the dry run' {
        $hashState = Invoke-Worker -DryRun $true -Copy $true
        $hashState['ErrorMsg'] | Should -BeNullOrEmpty
        Should -Invoke -CommandName Copy-ClientHealthSource -Times 0 -Exactly
        Should -Invoke -CommandName Test-ClientHealthCopiedSource -Times 1 -Exactly -ParameterFilter { $Source -eq 'C:\media\win.iso' -and @($Row).Count -eq 3 -and @($Row | Where-Object { $_.Local }).Count -eq 0 }
        # The computers that passed the read run with no source. This computer runs with the source where it is.
        Should -Invoke -CommandName Invoke-ClientHealthRepair -Times 1 -Exactly -ParameterFilter { -not $CheckParameter -and @($Result).Count -eq 2 }
        Should -Invoke -CommandName Invoke-ClientHealthRepair -Times 1 -Exactly -ParameterFilter { $CheckParameter -and $CheckParameter.ComponentStore.Source -eq 'C:\media\win.iso' -and @($Result).Count -eq 1 -and $Result[0].Local }
    }

    It 'returns a NotRun row for a computer whose source did not pass, and the warning in the row of the computer that has one' {
        $hashState = Invoke-Worker -DryRun $true -Copy $true
        $arrRow = @($hashState['Result'])
        $arrRow.Count | Should -Be 4
        ($arrRow | Where-Object { $_.ComputerName -eq 'PC-REMOTE3' }).Status | Should -Be 'NotRun'
        ($arrRow | Where-Object { $_.ComputerName -eq 'PC-REMOTE2' }).Finding | Should -Match 'Warning: The image build 10\.0\.22621\.1 is not the build of this Windows \(26100\)\.$'
        ($arrRow | Where-Object { $_.ComputerName -eq 'PC-REMOTE1' }).Finding | Should -Not -Match 'Warning'
    }

    It 'still copies the source for a repair, and does not read it here' {
        $null = Invoke-Worker -DryRun $false -Copy $true
        Should -Invoke -CommandName Copy-ClientHealthSource -Times 1 -Exactly
        Should -Invoke -CommandName Test-ClientHealthCopiedSource -Times 0 -Exactly
    }

    It 'passes a source on the target to every computer in a dry run, and does not read it here' {
        $null = Invoke-Worker -DryRun $true -Copy $false
        Should -Invoke -CommandName Test-ClientHealthCopiedSource -Times 0 -Exactly
        Should -Invoke -CommandName Copy-ClientHealthSource -Times 0 -Exactly
        Should -Invoke -CommandName Invoke-ClientHealthRepair -Times 1 -Exactly -ParameterFilter { $CheckParameter.ComponentStore.Source -eq 'C:\media\win.iso' -and @($Result).Count -eq 4 }
    }
}
