#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Guard for the background work: a scan and a repair can be cancelled, a repair is never cut off in the middle, and the window
# asks before it closes with work open. It parses the files and opens no window.
param ()

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:ScriptPath = Join-Path $script:Root 'start-clienthealth.ps1'
    $script:Text = [System.IO.File]::ReadAllText($script:ScriptPath)
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$null, [ref]$null)
    function Get-FunctionText {
        param([string]$Name)
        $fn = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
        if (-not $fn) { throw "Function $Name not found" }
        return $fn.Extent.Text
    }
    $script:CmCall = 'Get-CM[A-Z]\w*|Invoke-CM\w+|Get-CimInstance|Get-WmiObject|Connect-CMSite'
}

Describe 'The work can be cancelled' {
    It 'has a Cancel button in the action row and a progress bar in the status line, as the proof of concept window has' {
        $xaml = Get-Content -LiteralPath (Join-Path $script:Root 'MainWindow.xaml') -Raw
        $xaml | Should -Match '<Button x:Name="btnCancelWork" Content="Cancel" Style="\{StaticResource SquareInlineButtonStyle\}"'
        $xaml | Should -Match '<ProgressBar x:Name="barProgress"[^>]*IsIndeterminate="False" Visibility="Hidden"'
        $xaml | Should -Match 'AutomationProperties.Name="Run in Progress"'
        $xaml | Should -Not -Match 'progressOverlay'
    }

    It 'wires the button to Invoke-CancelWork' {
        $script:Text | Should -Match '\$btnCancelWork\s+= \$window\.FindName\(''btnCancelWork''\)'
        $script:Text | Should -Match '\$btnCancelWork\.Add_Click\(\{ Invoke-CancelWork \}\)'
    }

    It 'asks the engine to stop and does not cut the run off' {
        $fn = Get-FunctionText -Name 'Invoke-CancelWork'
        $fn | Should -Match "\`$script:BgState\['Cancel'\] = \`$true"
        $fn | Should -Match '\$btnCancelWork\.IsEnabled = \$false'
        $fn | Should -Not -Match 'Stop-BackgroundWork|Close-SuiteBgRunspace|\.Stop\('
        $fn | Should -Not -Match $script:CmCall
    }

    It 'enables the button again when new work starts' {
        $fn = Get-FunctionText -Name 'Start-BackgroundWork'
        $fn | Should -Match '\$btnCancelWork\.IsEnabled = \$true'
        $fn | Should -Match '\$barProgress\.Visibility = \[System\.Windows\.Visibility\]::Visible'
        $fn | Should -Match '\$barProgress\.IsIndeterminate = \$true'
    }

    It 'gives the engine the Cancel flag in the state of the work' {
        $fn = Get-FunctionText -Name 'Start-BackgroundWork'
        $fn | Should -Match 'Cancel = \$false'
        $fn | Should -Match 'Log = '
    }

    It 'does not start the check after a repair when the run was cancelled' {
        $script:Text | Should -Match "-not \[bool\]\`$State\['Cancel'\]"
    }
}

Describe 'Closing the window with work open' {
    BeforeAll { $script:Closing = [regex]::Match($script:Text, '(?s)\$window\.Add_Closing\(\{.*?\r?\n\}\)').Value }

    It 'asks before it closes while work runs, and stays open unless the answer is Close' {
        $script:Closing | Should -Match 'Show-CloseWarningDialog'
        $script:Closing | Should -Match "if \(\`$answer -ne 'Close'\) \{ \`$e\.Cancel = \`$true; return \}"
    }

    It 'writes one CLOSED line for an open repair with the ID of its STARTED line' {
        $script:Closing | Should -Match "-Outcome 'CLOSED'"
        $script:Closing | Should -Match '-ActionId \(\[string\]\$script:ActionRun\.ActionId\)'
    }

    It 'asks the work to stop before it drops the runspace' {
        $script:Closing.IndexOf("`$script:BgState['Cancel'] = `$true") | Should -BeGreaterThan 0
        $script:Closing.IndexOf("`$script:BgState['Cancel'] = `$true") | Should -BeLessThan $script:Closing.IndexOf('Close-SuiteBgRunspace')
    }

    It 'makes the Wait button the default and the cancel button of the close warning' {
        $fn = Get-FunctionText -Name 'Show-CloseWarningDialog'
        $fn | Should -Match 'x:Name="btnWait" Content="Wait" IsDefault="True" IsCancel="True"'
    }
}
