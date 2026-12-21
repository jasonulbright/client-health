#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests of the repair source of the Component Store check (Q-257): the source box of the main window, the checks of the path,
    the copy to the targets (blocks, progress, Cancel), the removal of the copy, and the source handling of Repair-ComponentStore.ps1.
    They write only to TestDrive and open no window. Run them on a lab computer, not on the development PC (vault rule).
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:Root -ChildPath 'Module\ClientHealth.psd1') -Force
    $script:Module = Get-Module -Name 'ClientHealth'
    $script:ShellText = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'start-clienthealth.ps1'))
    $script:XamlText = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'MainWindow.xaml'))
    $script:StoreText = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'Scripts\Repair-ComponentStore.ps1'))
    $script:Iso = Join-Path -Path $TestDrive -ChildPath 'win.iso'
    [System.IO.File]::WriteAllBytes($script:Iso, (New-Object -TypeName 'byte[]' -ArgumentList 100))
    $script:Txt = Join-Path -Path $TestDrive -ChildPath 'notes.txt'
    [System.IO.File]::WriteAllBytes($script:Txt, (New-Object -TypeName 'byte[]' -ArgumentList 10))
    $script:Dir = Join-Path -Path $TestDrive -ChildPath 'extracted'
    [void](New-Item -Path (Join-Path -Path $script:Dir -ChildPath 'sources') -ItemType Directory -Force)
    [System.IO.File]::WriteAllBytes((Join-Path -Path $script:Dir -ChildPath 'sources\install.wim'), (New-Object -TypeName 'byte[]' -ArgumentList 50))
}

Describe 'Get-ClientHealthSourceSetting' {
    It 'takes an empty box as no source' {
        $r = Get-ClientHealthSourceSetting -Path '  '
        $r.IsValid | Should -BeTrue
        $r.Source | Should -Be ''
        $r.Copy | Should -BeFalse
    }

    It 'takes a path with a drive letter as a path on the target' -ForEach @(
        @{ Path = 'D:\sources\install.wim' }, @{ Path = 'C:\Temp\Win11.iso' }, @{ Path = '"E:\"' }
    ) {
        $r = Get-ClientHealthSourceSetting -Path $Path
        $r.IsValid | Should -BeTrue
        $r.Copy | Should -BeFalse
        $r.Source | Should -Be $Path.Trim('"')
    }

    It 'refuses a network share, and says why' {
        $r = Get-ClientHealthSourceSetting -Path '\\server\share\win11.iso'
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Match 'network share'
        $r.Message | Should -Match 'credential'
    }

    It 'refuses a path with no drive letter' -ForEach @(@{ Path = 'win11.iso' }, @{ Path = '.\sources\install.wim' }) {
        $r = Get-ClientHealthSourceSetting -Path $Path
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Match 'drive letter'
    }

    It 'gives a clear error for a source on this computer that is not there' {
        $r = Get-ClientHealthSourceSetting -Path (Join-Path -Path $TestDrive -ChildPath 'missing.iso') -CopyFromThisComputer $true
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Match '^The source was not found on this computer'
    }

    It 'refuses a file that is not an ISO, WIM or ESD file' {
        $r = Get-ClientHealthSourceSetting -Path $script:Txt -CopyFromThisComputer $true
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Match 'ISO, WIM or ESD'
    }

    It 'accepts an ISO file and a folder on this computer, and says that they are copied' -ForEach @(@{ Kind = 'iso' }, @{ Kind = 'folder' }) {
        $path = if ($Kind -eq 'iso') { $script:Iso } else { $script:Dir }
        $r = Get-ClientHealthSourceSetting -Path $path -CopyFromThisComputer $true
        $r.IsValid | Should -BeTrue
        $r.Copy | Should -BeTrue
        $r.Source | Should -Be $path
    }

    It 'accepts a network path on this computer when the app copies it (this computer reads the share)' {
        # A path that does not exist is refused by the existence rule, not by the share rule.
        $r = Get-ClientHealthSourceSetting -Path '\\no-such-server\share\win.iso' -CopyFromThisComputer $true
        $r.Message | Should -Not -Match 'credential'
    }
}

Describe 'Copy-ClientHealthFileStep' {
    It 'copies a file in blocks and keeps its bytes' {
        InModuleScope ClientHealth -Parameters @{ Drive = $TestDrive } {
            param($Drive)
            $from = Join-Path -Path $Drive -ChildPath 'big.bin'
            $bytes = New-Object -TypeName 'byte[]' -ArgumentList (9MB + 123)
            (New-Object -TypeName 'System.Random' -ArgumentList 7).NextBytes($bytes)
            [System.IO.File]::WriteAllBytes($from, $bytes)
            $to = Join-Path -Path $Drive -ChildPath 'copy.bin'
            $state = [hashtable]::Synchronized(@{ Step = ''; Cancel = $false })
            Copy-ClientHealthFileStep -From $from -To $to -Label 'Copying big.bin' -State $state -Total $bytes.Length
            (Get-FileHash -LiteralPath $from -Algorithm SHA256).Hash | Should -Be (Get-FileHash -LiteralPath $to -Algorithm SHA256).Hash
        }
    }

    It 'stops at Cancel and removes the partial file' {
        InModuleScope ClientHealth -Parameters @{ Drive = $TestDrive } {
            param($Drive)
            $from = Join-Path -Path $Drive -ChildPath 'big2.bin'
            [System.IO.File]::WriteAllBytes($from, (New-Object -TypeName 'byte[]' -ArgumentList 6MB))
            $to = Join-Path -Path $Drive -ChildPath 'copy2.bin'
            $state = [hashtable]::Synchronized(@{ Step = ''; Cancel = $true })
            { Copy-ClientHealthFileStep -From $from -To $to -Label 'x' -State $state -Total 6MB } | Should -Throw 'Cancelled.'
            Test-Path -LiteralPath $to | Should -BeFalse
        }
    }
}

Describe 'Copy-ClientHealthSource and Remove-ClientHealthSource' {
    It 'gives this computer the path as it is and copies nothing' {
        $r = Copy-ClientHealthSource -Source $script:Iso -ComputerName @($env:COMPUTERNAME) -FolderName 'ClientHealthSource-test0001'
        $r.Path[$env:COMPUTERNAME.ToLowerInvariant()] | Should -Be $script:Iso
        $r.Failed.Count | Should -Be 0
        @($r.Copied).Count | Should -Be 0
    }

    It 'reports a target that cannot be reached and gives it no path' {
        $r = Copy-ClientHealthSource -Source $script:Iso -ComputerName @('no-such-computer-q257.invalid') -FolderName 'ClientHealthSource-test0002' -WarningAction SilentlyContinue
        $r.Path.Count | Should -Be 0
        $r.Failed.ContainsKey('no-such-computer-q257.invalid') | Should -BeTrue
    }

    It 'does not start a copy after Cancel' {
        $state = [hashtable]::Synchronized(@{ Step = ''; Cancel = $true })
        $r = Copy-ClientHealthSource -Source $script:Iso -ComputerName @('no-such-computer-q257.invalid') -FolderName 'ClientHealthSource-test0003' -State $state
        $r.Failed['no-such-computer-q257.invalid'] | Should -Be 'Cancelled.'
        @($r.Copied).Count | Should -Be 0
    }

    It 'leaves this computer alone when it removes the copies' {
        (Remove-ClientHealthSource -ComputerName @($env:COMPUTERNAME)).Count | Should -Be 0
    }

    It 'exports the three functions in the manifest and the module' {
        foreach ($name in 'Get-ClientHealthSourceSetting', 'Copy-ClientHealthSource', 'Remove-ClientHealthSource') {
            $script:Module.ExportedFunctions.ContainsKey($name) | Should -BeTrue -Because $name
        }
    }
}

Describe 'Repair-ComponentStore.ps1 reads the source' {
    It 'reads the source in one function that the repair and the dry run share' {
        $script:StoreText | Should -Match 'function Resolve-RepairSource'
        ([regex]::Matches($script:StoreText, 'Resolve-RepairSource -Source')).Count | Should -Be 2
    }

    It 'gives a clear error for a source that is not there, in the repair and in the dry run' {
        $script:StoreText | Should -Match "The source \{0\} was not found on \{1\}\."
        ([regex]::Matches($script:StoreText, "-not \`$obj(Dry|Source)\.Ok")).Count | Should -Be 2
    }

    It 'puts the warning about another build into the message of the row' {
        ([regex]::Matches($script:StoreText, "Warning: \{0\}")).Count | Should -BeGreaterOrEqual 3
        $script:StoreText | Should -Match 'is not the build of this Windows'
    }

    It 'dismounts an ISO in a finally block, in the repair and in the dry run' {
        ([regex]::Matches($script:StoreText, 'Dismount-DiskImage')).Count | Should -Be 2
        $script:StoreText | Should -Match "(?s)finally \{\s*if \(-not \[string\]::IsNullOrEmpty\(\`$hashDry\['MountedIso'\]\)\)"
        $script:StoreText | Should -Match "(?s)finally \{\s*if \(-not \[string\]::IsNullOrEmpty\(\`$hashRepairState\['MountedIso'\]\)\)"
    }

    It 'still parses with no error' {
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path -Path $script:Root -ChildPath 'Scripts\Repair-ComponentStore.ps1'), [ref]$null, [ref]$errors)
        @($errors).Count | Should -Be 0
    }
}

Describe 'The source box of the main window' {
    It 'is an extra below the POC controls of the Checks group and moves none of them' {
        $order = 'x:Name="lstChecks"', 'x:Name="btnChecksAll"', 'x:Name="btnChecksNone"', 'x:Name="btnChecksReload"', 'x:Name="txtThrottle"',
        'x:Name="txtComponentSource"', 'x:Name="btnSourceFile"', 'x:Name="btnSourceFolder"', 'x:Name="chkSourceCopy"'
        $last = -1
        foreach ($n in $order) {
            $i = $script:XamlText.IndexOf($n)
            $i | Should -BeGreaterThan $last -Because $n
            $last = $i
        }
        $script:XamlText.IndexOf('x:Name="chkSourceCopy"') | Should -BeLessThan $script:XamlText.IndexOf('<!-- Right panel')
    }

    It 'has a Title Case label, a tooltip and an accessibility name on each control' {
        $script:XamlText | Should -Match 'Text="Component Store Repair Source"'
        foreach ($n in 'txtComponentSource', 'btnSourceFile', 'btnSourceFolder', 'chkSourceCopy') {
            $m = [regex]::Match($script:XamlText, ('(?s)<(TextBox|Button|CheckBox) x:Name="{0}".*?/?>' -f $n))
            $m.Success | Should -BeTrue -Because $n
            $m.Value | Should -Match 'ToolTip="[^"]+\."' -Because $n
        }
        foreach ($n in 'txtComponentSource', 'chkSourceCopy') {
            ([regex]::Match($script:XamlText, ('(?s)x:Name="{0}".*?/>' -f $n))).Value | Should -Match 'AutomationProperties.Name=' -Because $n
        }
        $script:XamlText | Should -Match 'x:Name="btnSourceFile" Content="Browse File"'
        $script:XamlText | Should -Match 'x:Name="btnSourceFolder" Content="Browse Folder"'
    }

    It 'passes the source to the Component Store check only, for a repair and a dry run' {
        $script:ShellText | Should -Match "CheckParameter'\] = @\{ ComponentStore = @\{ Source = \`$strPath \} \}"
        $script:ShellText | Should -Match 'Kind = ''Repair''; Site = \(Get-ChSiteArgument\); Rows = \$arrRow; Source = \$hashSource;'
        $script:ShellText | Should -Not -Match "Kind = 'Scan'[^\r\n]*Source ="
    }

    It 'copies the source for a repair, never for a dry run, and removes the copy in a finally block' {
        $script:ShellText | Should -Match '\$hashSource\.Copy -and -not \$A\.WhatIf'
        $script:ShellText | Should -Match '(?s)finally \{\s*if \(\$arrCopied\.Count -gt 0\) \{\s*\$hashLeft = Remove-ClientHealthSource'
    }

    It 'stops a repair with a clear error for a source that is not valid, before any work starts' {
        $script:ShellText | Should -Match "(?s)Get-ClientHealthSourceSetting -Path.*?if \(-not \`$source\.IsValid\).*?Show-ThemedMessage.*?return"
    }

    It 'saves no setting for the source' {
        $script:ShellText | Should -Not -Match "Prefs\[?\.?'?(ComponentSource|Source)\b"
    }
}

Describe 'Get-SourceWarningText' {
    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($script:ShellText, [ref]$null, [ref]$null)
        $def = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-SourceWarningText' }, $true)
        . ([scriptblock]::Create($def.Extent.Text))
    }

    It 'returns each warning once' {
        $rows = @(
            [pscustomobject]@{ Finding = 'DISM /RestoreHealth worked. SFC: Clean. Warning: The image build 10.0.22621.1 is not the build of this Windows (26100).' }
            [pscustomobject]@{ Finding = 'DISM /RestoreHealth worked. SFC: Clean. Warning: The image build 10.0.22621.1 is not the build of this Windows (26100).' }
            [pscustomobject]@{ Finding = 'DISM /RestoreHealth worked.' }
        )
        @(Get-SourceWarningText -Row $rows).Count | Should -Be 1
        (Get-SourceWarningText -Row $rows) | Should -Match '^The image build 10\.0\.22621\.1'
    }

    It 'returns nothing for rows without a warning or for no row' {
        @(Get-SourceWarningText -Row @([pscustomobject]@{ Finding = 'Fine.' })).Count | Should -Be 0
        @(Get-SourceWarningText -Row $null).Count | Should -Be 0
    }
}
