#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Start-up of start-clienthealth.ps1. The script cannot run in a test (it opens the window), so the tests read its syntax tree.
# Client Health reads no site: it needs no Configuration Manager console, so the start has no console check.
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'The guard text that the tests run reads these variables by name.')]
param ()

BeforeAll {
    . "$PSScriptRoot\TestHelpers.ps1"
    $script:ShellPath = Join-Path $script:AppRoot 'start-clienthealth.ps1'
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ShellPath, [ref]$null, [ref]$null)
    $script:Text = Get-Content -LiteralPath $script:ShellPath -Raw
}

Describe 'Start script start-up order' {
    It 'imports the module before it loads the window' {
        $import = $script:Text.IndexOf('Import-Module -Name $__modulePath')
        $load = $script:Text.IndexOf('XamlReader]::Load')
        $import | Should -BeGreaterThan 0
        $load | Should -BeGreaterThan $import
    }

    It 'relaunches itself in an STA thread before it loads WPF' {
        $sta = $script:Text.IndexOf("GetApartmentState() -ne 'STA'")
        $wpf = $script:Text.IndexOf('Add-Type -AssemblyName PresentationFramework')
        $sta | Should -BeGreaterThan 0
        $wpf | Should -BeGreaterThan $sta
    }

    It 'starts the transcript before it relaunches itself' {
        $tx = $script:Text.IndexOf('Start-Transcript')
        $sta = $script:Text.IndexOf("GetApartmentState() -ne 'STA'")
        $tx | Should -BeGreaterThan 0
        $sta | Should -BeGreaterThan $tx
    }

    It 'passes every parameter of the script to the relaunched script' {
        $block = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -match 'GetApartmentState' }, $true)
        $block | Should -Not -BeNullOrEmpty
        $block.Extent.Text | Should -Match 'Get-SuiteStaRelaunchArgument\s+-ScriptPath\s+\$PSCommandPath\s+-BoundParameter\s+\$PSBoundParameters'
        $block.Extent.Text | Should -Match 'Start-Process\s+-FilePath\s+\$psExe\s+-ArgumentList\s+\$strArgument'
    }

    It 'imports SuiteCommon from the Lib folder before it builds the command line' {
        $block = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -match 'GetApartmentState' }, $true)
        $text = $block.Extent.Text
        $text.IndexOf('Lib\SuiteCommon\SuiteCommon.psd1') | Should -BeGreaterThan -1
        $text.IndexOf('Lib\SuiteCommon\SuiteCommon.psd1') | Should -BeLessThan ([regex]::Match($text, '\$strArgument\s*=\s*Get-SuiteStaRelaunchArgument').Index)
    }

    It 'takes the parameters that Invoke-ClientHealth.ps1 -Gui passes' {
        $names = @($script:Ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Be @('ComputerName', 'ComputerListPath', 'ADGroup', 'SearchBase', 'Server')
        $invoke = Get-Content -LiteralPath (Join-Path $script:AppRoot 'Invoke-ClientHealth.ps1') -Raw
        $invoke | Should -Match "start-clienthealth\.ps1"
        foreach ($n in $names) { $invoke | Should -Match ([regex]::Escape("'$n'")) }
    }

    It 'needs no Configuration Manager console and no ConfigurationManager module' {
        $script:Text | Should -Not -Match 'ConfigurationManager\.psd1|Import-Module\s+(-Name\s+)?[''"]?ConfigurationManager|Test-\w+Console|AdminUI'
    }

    It 'stores no password and writes no credential to a file' {
        $script:Text | Should -Not -Match 'ConvertFrom-SecureString|Export-Clixml|GetNetworkCredential|-AsPlainText'
        $script:Text | Should -Not -Match 'Credential[^\r\n]*Set-Content|Credential[^\r\n]*Out-File'
    }

    It 'keeps the alternate credential in memory only (a script variable, no preference key)' {
        $script:Text | Should -Match '\$script:Credential\s*='
        $script:Text | Should -Not -Match "Prefs\['Credential'\]|Prefs\.Credential"
    }
}

Describe 'Actions are off at each start' {
    It 'starts with ActionsEnabled false and the switch off' {
        $script:Text | Should -Match '\$script:ActionsEnabled = \$false'
        (Get-Content -LiteralPath (Join-Path $script:AppRoot 'MainWindow.xaml') -Raw) | Should -Match '(?s)x:Name="toggleActions".*?IsOn="False"'
    }

    It 'does not save the state of the switch' {
        $script:Text | Should -Not -Match "Prefs\[?\.?'?ActionsEnabled"
    }
}

Describe 'Commands of the start script' {
    # The script runs only with a window, so a fresh process imports the module as the script does and looks up every command
    # that the script calls and does not define. A command of a module that nothing imports fails here.
    It 'finds every command after it imports the module' {
        $defined = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        $called = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) |
                ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -and ($_ -match '^[A-Za-z]+-[A-Za-z]+$') -and ($defined -notcontains $_) } | Sort-Object -Unique)
        $called | Should -Contain 'Resolve-SuiteToolSite'
        $module = Join-Path $script:AppRoot 'Module\ClientHealth.psd1'
        $hostExe = (Get-Process -Id $PID).Path
        $code = "Import-Module -Name '{0}' -DisableNameChecking; foreach (`$n in '{1}'.Split(',')) {{ if (-not (Get-Command -Name `$n -ErrorAction SilentlyContinue)) {{ 'MISSING ' + `$n }} }}; 'DONE'" -f $module, ($called -join ',')
        $out = @(& $hostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $code)
        $out | Should -Contain 'DONE'
        @($out | Where-Object { $_ -like 'MISSING *' }) | Should -BeNullOrEmpty
    }
}

Describe 'STA guard run with a stand-in for Start-Process' {
    BeforeAll {
        Import-Module (Join-Path $script:AppRoot 'Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking -ErrorAction SilentlyContinue
        if (-not ('StaGuardTest.Shell32' -as [type])) {
            Add-Type -Namespace StaGuardTest -Name Shell32 -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", SetLastError = true)]
public static extern System.IntPtr CommandLineToArgvW([System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.LPWStr)] string lpCmdLine, out int pNumArgs);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern System.IntPtr LocalFree(System.IntPtr hMem);
'@
        }

        function Split-CommandLine {
            param([string]$CommandLine)
            $count = 0
            $ptr = [StaGuardTest.Shell32]::CommandLineToArgvW($CommandLine, [ref]$count)
            try {
                $result = @()
                for ($i = 0; $i -lt $count; $i++) {
                    $result += [Runtime.InteropServices.Marshal]::PtrToStringUni([Runtime.InteropServices.Marshal]::ReadIntPtr($ptr, $i * [IntPtr]::Size))
                }
                return , $result
            }
            finally { [void][StaGuardTest.Shell32]::LocalFree($ptr) }
        }

        $guard = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -match 'GetApartmentState' }, $true)
        # The guard body without its exit statement, written for a script block that the test runs.
        $statements = @($guard.Clauses[0].Item2.Statements | Where-Object { $_ -isnot [System.Management.Automation.Language.ExitStatementAst] })
        $script:GuardBody = ($statements | ForEach-Object { $_.Extent.Text }) -join "`r`n"
        $script:TrickyPath = "C:\Jason's Tools\Q 1\start-clienthealth.ps1"
        $script:Bound = [ordered]@{
            ComputerName     = @('PC 1', 'PC"2', 'C:\Dir With Space\')
            ComputerListPath = 'C:\List Files\x y.txt'
            ADGroup          = "CN=O'Brien,OU=A B"
            SearchBase       = 'OU=Lab Computers,DC=contoso,DC=com'
            Server           = 'dc 1.contoso.com'
        }
        $script:Expected = @{
            ComputerName     = 'PC 1,PC"2,C:\Dir With Space\'
            ComputerListPath = 'C:\List Files\x y.txt'
            ADGroup          = "CN=O'Brien,OU=A B"
            SearchBase       = 'OU=Lab Computers,DC=contoso,DC=com'
            Server           = 'dc 1.contoso.com'
        }
    }

    It 'passes the script path and every value as one argument each' {
        $script:captured = $null
        Mock Start-Process { $script:captured = $ArgumentList }
        Mock Stop-Transcript {}
        $PSCommandPathTest = $script:TrickyPath
        $PSBoundParametersTest = $script:Bound
        $body = $script:GuardBody.Replace('$PSCommandPath', '$PSCommandPathTest').Replace('$PSBoundParameters', '$PSBoundParametersTest')
        & ([scriptblock]::Create($body))
        $script:captured | Should -BeOfType ([string])
        $argv = Split-CommandLine -CommandLine ('powershell.exe ' + $script:captured)
        $argv | Should -Contain '-STA'
        $argv[([array]::IndexOf($argv, '-File') + 1)] | Should -Be $script:TrickyPath
        foreach ($name in $script:Expected.Keys) {
            $argv[([array]::IndexOf($argv, ('-' + $name)) + 1)] | Should -Be $script:Expected[$name]
        }
        $argv.Count | Should -Be (7 + 2 * $script:Expected.Count)
    }

    It 'imports SuiteCommon in a new process that has not loaded it' {
        $out = Join-Path $TestDrive 'captured.txt'
        $child = Join-Path $TestDrive 'guard-child.ps1'
        $body = $script:GuardBody.Replace('$PSCommandPath', '$PSCommandPathTest').Replace('$PSBoundParameters', '$PSBoundParametersTest').Replace('$PSScriptRoot', '$AppRootTest')
        $lines = @(
            ('$AppRootTest = ''{0}''' -f $script:AppRoot.Replace("'", "''"))
            ('$PSCommandPathTest = "{0}"' -f $script:TrickyPath.Replace('`', '``').Replace('"', '`"').Replace('$', '`$'))
            '$PSBoundParametersTest = [ordered]@{ ComputerName = @(''PC 1'', ''PC"2'') ; Server = ''dc 1.contoso.com'' }'
            ('function Start-Process { param($FilePath, $ArgumentList) [System.IO.File]::WriteAllText(''OUT'', $ArgumentList) }; function Stop-Transcript { }').Replace('OUT', $out.Replace("'", "''"))
            $body
        )
        [System.IO.File]::WriteAllText($child, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
        $hostPath = (Get-Process -Id $PID).Path
        $null = & $hostPath -NoProfile -ExecutionPolicy Bypass -File $child 2>&1
        Test-Path -LiteralPath $out | Should -BeTrue
        $argv = Split-CommandLine -CommandLine ('powershell.exe ' + [System.IO.File]::ReadAllText($out))
        $argv[([array]::IndexOf($argv, '-File') + 1)] | Should -Be $script:TrickyPath
        $argv[([array]::IndexOf($argv, '-ComputerName') + 1)] | Should -Be 'PC 1,PC"2'
        $argv[([array]::IndexOf($argv, '-Server') + 1)] | Should -Be 'dc 1.contoso.com'
    }
}
