#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Start-up of start-clienthealth.ps1. The script cannot run in a test (it opens the window), so the tests read its syntax tree.
# Client Health reads no site: it needs no Configuration Manager console, so the start has no console check.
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
        $block.Extent.Text | Should -Match 'PSBoundParameters\.GetEnumerator\(\)'
        $block.Extent.Text | Should -Match "'-STA', '-File', \`$PSCommandPath"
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
