#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 guard (reads files only, opens no window): the main window follows the layout of the proof of concept window (Q-262).
    It checks the default button, the columns that the XAML declares, the texts of the window that name a control, and the
    confirmation of a dry run. The behavior of the window is tested in StartScript.Window.Tests.ps1.
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    $script:XamlText = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'MainWindow.xaml'))
    $script:ShellText = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'start-clienthealth.ps1'))
    [xml]$script:Xaml = $script:XamlText
    $script:Ns = New-Object -TypeName 'System.Xml.XmlNamespaceManager' -ArgumentList $script:Xaml.NameTable
    $script:Ns.AddNamespace('p', 'http://schemas.microsoft.com/winfx/2006/xaml/presentation')
    $script:Ns.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
}

Describe 'The main window follows the layout of the proof of concept window' {
    It 'makes Scan the default button, so that Enter starts a scan' {
        $arrDefault = @($script:Xaml.SelectNodes('//p:Button[@IsDefault="True"]', $script:Ns))
        $arrDefault.Count | Should -Be 1
        $arrDefault[0].GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') | Should -Be 'btnScan'
    }

    It 'declares the Repair and Computer columns of the matrix and no other column, as the check columns come from the script' {
        $objGrid = $script:Xaml.SelectSingleNode('//p:DataGrid[@x:Name="gridMatrix"]', $script:Ns)
        $objGrid | Should -Not -BeNullOrEmpty
        $arrHeader = @($objGrid.SelectNodes('p:DataGrid.Columns/*', $script:Ns) | ForEach-Object { $_.GetAttribute('Header') })
        $arrHeader | Should -Be @('Repair', 'Computer')
    }

    It 'has no Result column and no field of the table for it' {
        $script:XamlText | Should -Not -Match 'Header="Result"'
        $script:XamlText | Should -Not -Match 'Binding="\{Binding Worst\}"'
        $script:ShellText | Should -Not -Match "Columns\.Add\('Worst'"
    }

    It 'adds the Connection column and the check columns after the Computer column' {
        $script:ShellText | Should -Match "(?s)function Update-MatrixCore.*?\`$gridMatrix\.Columns\.Count -gt 2\) \{ \`$gridMatrix\.Columns\.RemoveAt\(2\) \}"
        $script:ShellText | Should -Match "(?s)function Update-MatrixCore.*?\`$arrColumnId = @\('Connection'\) \+ \`$arrColumnId"
        $script:ShellText | Should -Match "(?s)function Update-MatrixCore.*?\`$gridMatrix\.Columns\.Add\(\(New-StatusColumn"
    }
}

Describe 'The texts of the window name the controls that exist' {
    It 'does not name a Computers panel in the Options dialog' {
        $script:ShellText | Should -Not -Match 'Computers panel'
    }

    It 'does not tell the person to set a source with -CheckParameter only, in the Component Store check' {
        $strCheck = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'Checks\60-ComponentStore.psd1'))
        $strCheck | Should -Not -Match "Set a source with -CheckParameter\."
        $strCheck | Should -Match 'repair source box'
    }
}

Describe 'The repair and the dry run ask for a confirmation' {
    It 'shows the confirmation for a dry run too, and only the Dry Run and Cancel choices' {
        $objAst = [System.Management.Automation.Language.Parser]::ParseInput($script:ShellText, [ref]$null, [ref]$null)
        $objRepair = $objAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-Repair' }, $true)
        $objRepair | Should -Not -BeNullOrEmpty
        $arrCall = @($objRepair.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Show-ActionConfirmDialog' }, $true))
        $arrCall.Count | Should -Be 1
        # The call is not inside an if or a loop: every run passes it.
        $objParent = $arrCall[0].Parent
        while ($null -ne $objParent -and $objParent -ne $objRepair) {
            $objParent | Should -Not -BeOfType [System.Management.Automation.Language.IfStatementAst]
            $objParent = $objParent.Parent
        }
        $arrCall[0].Extent.Text | Should -Match '-DryRun:\$boolDry'
        $objDialog = $objAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-ActionConfirmDialog' }, $true)
        $objDialog.Extent.Text | Should -Match "(?s)if \(\`$DryRun\) \{.*?btnActionRun'\)\.Visibility = \[System\.Windows\.Visibility\]::Collapsed"
    }
}
