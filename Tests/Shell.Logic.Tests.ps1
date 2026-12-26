#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The extracted start script functions read the global preferences path.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'The extracted start script functions read the script variables that the tests set.')]
param ()

# Logic of start-clienthealth.ps1. The script cannot be dot-sourced (it opens the window), so each pure function is cut out
# of its syntax tree and defined here. No control and no window is used.

BeforeAll {
    . "$PSScriptRoot\TestHelpers.ps1"
    Import-AppModule
    Import-Module (Join-Path $script:AppRoot 'Lib\SuiteCommon\SuiteCommon.psm1') -Force -DisableNameChecking
    $script:ShellPath = Join-Path $script:AppRoot 'start-clienthealth.ps1'
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ShellPath, [ref]$null, [ref]$null)
    $wanted = 'Get-ChPreferences', 'Save-ChPreferences', 'ConvertTo-TitleCaseText', 'Get-CellText', 'ConvertTo-ComputerNameList',
        'Get-ThrottleValue', 'Get-TargetKindName', 'Get-TargetSetting', 'Get-FilterExpression', 'Get-DetailText',
        'Get-CheckRepairText', 'Get-CheckDescriptionText', 'Test-RepairReady', 'Test-DryRunReady', 'Test-RepairButtonReady', 'Get-ConfirmCountText', 'Get-ConfirmMessage',
        'Get-CloseWarningText', 'New-ActionId', 'Resolve-ClientHealthActionLogPath', 'New-ActionRecord',
        'ConvertTo-ActionLogLine', 'Write-ActionLog', 'Get-RepairSummary', 'Test-ScriptOwnsProcess', 'Test-ConnectionSetting'
    foreach ($n in $wanted) {
        $def = $script:Ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
        if (-not $def) { throw "function $n not found in the script" }
        . ([scriptblock]::Create($def.Extent.Text))
    }
    # Two tables are statements of the script, not functions: evaluate the real text.
    $cell = $script:Ast.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$script:CellText' }, $true)
    if (-not $cell) { throw 'the cell text table was not found in the script' }
    $script:CellText = & ([scriptblock]::Create($cell.Right.Extent.Text))
    $script:Site = [pscustomobject]@{ Active = $false }
    $script:TempRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('chlogic-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:TempRoot -Force | Out-Null
}

AfterAll {
    Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Preferences' {
    BeforeEach {
        $global:PrefsPath = Join-Path $script:TempRoot ('prefs-' + [guid]::NewGuid().ToString('N') + '.json')
    }

    It 'gives the defaults when no file exists' {
        $p = Get-ChPreferences
        $p.DarkMode | Should -BeTrue
        $p.SiteCode | Should -Be ''
        $p.SMSProvider | Should -Be ''
        $p.ThrottleLimit | Should -Be 32
        $p.Server | Should -Be ''
    }

    It 'keeps a saved value and fills the missing keys with the defaults' {
        Save-ChPreferences -Prefs @{ DarkMode = $false; ThrottleLimit = 8 }
        $p = Get-ChPreferences
        $p.DarkMode | Should -BeFalse
        $p.ThrottleLimit | Should -Be 8
        $p.SiteCode | Should -Be ''
    }

    It 'loads a preference file that was saved before the labels changed to Title Case' {
        $strOld = '{"DarkMode":false,"ThrottleLimit":16,"Server":"cm01.contoso.com","InstallSource":"\\\\cm01\\client","ClientVersion":"5.00.9146.1009","WantedSiteCode":"MCM"}'
        [System.IO.File]::WriteAllText($global:PrefsPath, $strOld)
        $p = Get-ChPreferences
        $p.DarkMode | Should -BeFalse
        $p.ThrottleLimit | Should -Be 16
        $p.Server | Should -Be 'cm01.contoso.com'
        $p.InstallSource | Should -Be '\\cm01\client'
        $p.ClientVersion | Should -Be '5.00.9146.1009'
        $p.WantedSiteCode | Should -Be 'MCM'
    }

    It 'does not save the Enable Actions switch' {
        Save-ChPreferences -Prefs @{ DarkMode = $true }
        (Get-Content -LiteralPath $global:PrefsPath -Raw) | Should -Not -Match 'Action'
    }

    It 'stores no credential key in the defaults' {
        $p = Get-ChPreferences
        ($p.Keys -join ',') | Should -Not -Match 'Password|Credential|Secret'
    }
}

Describe 'ConvertTo-TitleCaseText' {
    It 'turns "<Text>" into "<Expected>"' -ForEach @(
        @{ Text = 'action result'; Expected = 'Action Result' }
        @{ Text = 'dry run'; Expected = 'Dry Run' }
        @{ Text = 'add to collection'; Expected = 'Add to Collection' }
        @{ Text = 'corrupt-inventory report'; Expected = 'Corrupt-Inventory Report' }
        @{ Text = '32-bit mode'; Expected = '32-bit Mode' }
        @{ Text = 'Already Fine'; Expected = 'Already Fine' }
        @{ Text = ''; Expected = '' }
    ) {
        ConvertTo-TitleCaseText -Text $Text | Should -Be $Expected
    }
}

Describe 'Get-CellText' {
    It 'shows <Status> as <Expected>' -ForEach @(
        @{ Status = 'Healthy'; Expected = 'Pass' }
        @{ Status = 'Repaired'; Expected = 'Pass' }
        @{ Status = 'Issue'; Expected = 'Fail' }
        @{ Status = 'RepairFailed'; Expected = 'Fail' }
        @{ Status = 'RebootRequired'; Expected = 'Restart' }
        @{ Status = 'Available'; Expected = 'On demand' }
        @{ Status = 'NotRun'; Expected = 'Not run' }
        @{ Status = 'Error'; Expected = 'Error' }
        @{ Status = 'Unreachable'; Expected = 'Offline' }
        @{ Status = 'Other'; Expected = 'Other' }
    ) {
        Get-CellText -Status $Status | Should -Be $Expected
    }
}

Describe 'Target parsing helpers' {
    It 'splits names on a comma, a semicolon, a space and a new line, and keeps one of each name' {
        $a = @(ConvertTo-ComputerNameList -Text "PC01, PC02;pc01`r`n`"PC03`"  ")
        ($a -join '|') | Should -Be 'PC01|PC02|PC03'
    }

    It 'gives no name for an empty text' {
        @(ConvertTo-ComputerNameList -Text '   ').Count | Should -Be 0
    }

    It 'reads the throttle "<Text>" as <Expected>' -ForEach @(
        @{ Text = '16'; Expected = 16 }
        @{ Text = ' 256 '; Expected = 256 }
        @{ Text = '1'; Expected = 1 }
        @{ Text = '0'; Expected = 32 }
        @{ Text = '257'; Expected = 32 }
        @{ Text = 'many'; Expected = 32 }
        @{ Text = ''; Expected = 32 }
    ) {
        Get-ThrottleValue -Text $Text | Should -Be $Expected
    }

    It 'reads the target kind "<Kind>" from the choice of the radio buttons' -ForEach @(
        @{ Kind = 'This Computer'; Names = $false; List = $false; Group = $false; Ou = $false }
        @{ Kind = 'Computer Names'; Names = $true; List = $false; Group = $false; Ou = $false }
        @{ Kind = 'List File'; Names = $false; List = $true; Group = $false; Ou = $false }
        @{ Kind = 'AD Group'; Names = $false; List = $false; Group = $true; Ou = $false }
        @{ Kind = 'OU'; Names = $false; List = $false; Group = $false; Ou = $true }
    ) {
        Get-TargetKindName -Names $Names -List $List -Group $Group -Ou $Ou | Should -Be $Kind
    }

    It 'accepts this computer with no name' {
        $r = Get-TargetSetting -Kind 'This Computer'
        $r.IsValid | Should -BeTrue
        $r.Target.ContainsKey('ComputerName') | Should -BeFalse
    }

    It 'asks for a name when the kind is Computer Names and the text is empty' {
        $r = Get-TargetSetting -Kind 'Computer Names' -Text ' '
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Be 'Enter one or more computer names.'
    }

    It 'passes the names to the engine arguments' {
        $r = Get-TargetSetting -Kind 'Computer Names' -Text 'PC01 PC02'
        $r.IsValid | Should -BeTrue
        ($r.Target['ComputerName'] -join ',') | Should -Be 'PC01,PC02'
    }

    It 'checks that a list file exists' {
        $file = Join-Path $script:TempRoot 'list.txt'
        Set-Content -LiteralPath $file -Value 'PC01' -Encoding ASCII
        (Get-TargetSetting -Kind 'List File' -Text $file).Target['ListPath'] | Should -Be $file
        (Get-TargetSetting -Kind 'List File' -Text (Join-Path $script:TempRoot 'none.txt')).IsValid | Should -BeFalse
    }

    It 'sets the search scope of an OU from the child OU box' {
        (Get-TargetSetting -Kind 'OU' -Text 'OU=A,DC=x,DC=y' -ChildOUs $true).Target['SearchScope'] | Should -Be 'Subtree'
        (Get-TargetSetting -Kind 'OU' -Text 'OU=A,DC=x,DC=y' -ChildOUs $false).Target['SearchScope'] | Should -Be 'OneLevel'
        (Get-TargetSetting -Kind 'OU' -Text '').IsValid | Should -BeFalse
        (Get-TargetSetting -Kind 'AD Group' -Text '').IsValid | Should -BeFalse
    }

    It 'needs the alternate credential when the box is ticked' {
        $r = Get-TargetSetting -Kind 'This Computer' -UseAlternate $true
        $r.IsValid | Should -BeFalse
        $r.Message | Should -Match 'Set Credential'
    }

    It 'carries the alternate credential only in memory' {
        $secure = New-Object -TypeName System.Security.SecureString
        foreach ($ch in 'x1y2z3'.ToCharArray()) { $secure.AppendChar($ch) }
        $cred = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList 'lab\user', $secure
        $r = Get-TargetSetting -Kind 'This Computer' -UseAlternate $true -Credential $cred
        $r.IsValid | Should -BeTrue
        $r.Target['Credential'] | Should -Be $cred
    }

    It 'builds the row filter' {
        Get-FilterExpression | Should -Be ''
        Get-FilterExpression -Text 'pc' | Should -Be "Search LIKE '*pc*'"
        Get-FilterExpression -OnlyFinding $true | Should -Be 'HasFinding = True'
        Get-FilterExpression -Text "o'x" -OnlyFinding $true | Should -Be "Search LIKE '*o''x*' AND HasFinding = True"
        Get-FilterExpression -Text 'a*b' | Should -Be "Search LIKE '*a[*]b*'"
    }
}

Describe 'Detail and check texts' {
    It 'lists the open findings of one computer and skips a pass' {
        $rows = @(
            [pscustomobject]@{ ComputerName = 'PC01'; CheckId = 'a'; Check = 'Alpha'; Status = 'Healthy'; Finding = 'ok'; ProposedFix = '' }
            [pscustomobject]@{ ComputerName = 'PC01'; CheckId = 'b'; Check = 'Beta'; Status = 'Issue'; Finding = 'Broken'; ProposedFix = 'Fix it' }
            [pscustomobject]@{ ComputerName = 'PC02'; CheckId = 'b'; Check = 'Beta'; Status = 'Issue'; Finding = 'Other'; ProposedFix = '' }
        )
        $t = Get-DetailText -Computer 'PC01' -Row $rows
        $t | Should -Match 'Beta: Fail\. Broken Fix: Fix it'
        $t | Should -Not -Match 'Alpha'
        $t | Should -Not -Match 'Other'
    }

    It 'writes the labels Fix and Manual Fix in Title Case and reads a stored fix that starts with Manual:' {
        $rows = @(
            [pscustomobject]@{ ComputerName = 'PC01'; CheckId = 'a'; Check = 'Alpha'; Status = 'Issue'; Finding = 'Broken'; ProposedFix = 'Manual: Restart the computer.' }
            [pscustomobject]@{ ComputerName = 'PC01'; CheckId = 'b'; Check = 'Beta'; Status = 'Issue'; Finding = 'Broken'; ProposedFix = 'Start the service.' }
        )
        $t = Get-DetailText -Computer 'PC01' -Row $rows
        $t | Should -MatchExactly 'Alpha: Fail\. Broken Manual Fix: Restart the computer\.'
        $t | Should -MatchExactly 'Beta: Fail\. Broken Fix: Start the service\.'
        $t | Should -Not -MatchExactly 'Manual fix:'
    }

    It 'says that every check passed when nothing is open' {
        Get-DetailText -Computer 'PC01' -Row @() | Should -Match 'Every check passed\.'
    }

    It 'describes the repair of a check' {
        Get-CheckRepairText -Check ([pscustomobject]@{ CanRepair = $true; RepairDescription = 'Restart the service.' }) | Should -Be 'Restart the service.'
        Get-CheckRepairText -Check ([pscustomobject]@{ CanRepair = $false; RepairDescription = ''; ManualAction = 'Reinstall.' }) | Should -Be 'Manual: Reinstall.'
        Get-CheckRepairText -Check ([pscustomobject]@{ CanRepair = $false; RepairDescription = '' }) | Should -Be 'No repair.'
    }

    It 'adds the notes for an on-demand check and a check that is not available' {
        $c = [pscustomobject]@{ Description = 'Text.'; Default = $false; Available = $false; UnavailableReason = 'No module.' }
        $t = Get-CheckDescriptionText -Check $c
        $t | Should -MatchExactly 'On Demand: not ticked by default\.'
        $t | Should -MatchExactly 'Not Available: No module\.'
        Get-CheckDescriptionText -Check ([pscustomobject]@{ Description = 'Text.'; Default = $true; Available = $true; UnavailableReason = '' }) | Should -Be 'Text.'
    }
}

Describe 'Enable Actions gate' {
    It 'allows a repair only with the switch on, an idle window and a ticked computer' {
        Test-RepairReady -ActionsEnabled $true -IsBusy $false -TickedCount 1 | Should -BeTrue
        Test-RepairReady -ActionsEnabled $false -IsBusy $false -TickedCount 1 | Should -BeFalse
        Test-RepairReady -ActionsEnabled $true -IsBusy $true -TickedCount 1 | Should -BeFalse
        Test-RepairReady -ActionsEnabled $true -IsBusy $false -TickedCount 0 | Should -BeFalse
    }

    It 'allows a dry run without the switch' {
        Test-DryRunReady -IsBusy $false -TickedCount 2 | Should -BeTrue
        Test-DryRunReady -IsBusy $true -TickedCount 2 | Should -BeFalse
        Test-DryRunReady -IsBusy $false -TickedCount 0 | Should -BeFalse
    }

    It 'turns the Repair button into a dry run with the Dry Run box ticked, and a real repair keeps the switch rule' {
        Test-RepairButtonReady -ActionsEnabled $false -DryRun $true -IsBusy $false -TickedCount 1 | Should -BeTrue
        Test-RepairButtonReady -ActionsEnabled $false -DryRun $false -IsBusy $false -TickedCount 1 | Should -BeFalse
        Test-RepairButtonReady -ActionsEnabled $true -DryRun $false -IsBusy $false -TickedCount 1 | Should -BeTrue
        Test-RepairButtonReady -ActionsEnabled $true -DryRun $true -IsBusy $true -TickedCount 1 | Should -BeFalse
        Test-RepairButtonReady -ActionsEnabled $true -DryRun $false -IsBusy $false -TickedCount 0 | Should -BeFalse
    }

    It 'starts with the switch off and does not save it' {
        $text = Get-Content -LiteralPath $script:ShellPath -Raw
        $text | Should -Match '\$script:ActionsEnabled\s*=\s*\$false'
    }
}

Describe 'Texts of the dialogs' {
    It 'counts one computer and a list of computers' {
        Get-ConfirmCountText -Computer 'PC01' | Should -Be 'This action targets 1 computer: PC01'
        Get-ConfirmCountText -Computer 'A', 'B' | Should -Be 'This action targets 2 computers: A, B'
        Get-ConfirmCountText -Computer 'A', 'B', 'C', 'D', 'E', 'F', 'G' | Should -Be 'This action targets 7 computers: A, B, C, D, E, and 2 more'
    }

    It 'writes the confirmation of a dry run and of a repair, each with one line for each check' {
        $arrLine = @('Component Store on 2 computers: Run DISM.', 'Low Disk Space on 1 computer: No repair.')
        $strDry = Get-ConfirmMessage -DryRun $true -Line $arrLine
        $strDry | Should -Match '^Dry run on the ticked computers\. The repair scripts report what they would change\. They change nothing\.'
        $strDry | Should -Not -Match 'change the computers'
        $strRun = Get-ConfirmMessage -DryRun $false -Line $arrLine
        $strRun | Should -Match '^Repair every finding on the ticked computers\. The repair scripts change the computers\.'
        foreach ($strText in $strDry, $strRun) {
            $strText | Should -Match ([regex]::Escape($arrLine[0]))
            $strText | Should -Match ([regex]::Escape($arrLine[1]))
        }
    }

    It 'names the action in the close warning of a repair' {
        Get-CloseWarningText -Kind Repair -ActionId 'ab12cd34' | Should -Match 'action ab12cd34'
        Get-CloseWarningText -Kind Scan | Should -Match 'changes nothing'
        Get-CloseWarningText -Kind DryRun | Should -Match '^A dry run is still running'
    }
}

Describe 'Action log' {
    It 'makes an action ID of 8 hex characters' {
        New-ActionId | Should -Match '^[0-9a-f]{8}$'
        (New-ActionId) | Should -Not -Be (New-ActionId)
    }

    It 'uses the log folder beside the script when there is no site' {
        $p = Resolve-ClientHealthActionLogPath -ToolRoot $script:TempRoot -Create
        $p | Should -Be (Join-Path (Join-Path $script:TempRoot 'Logs') 'ClientHealth-actions.log')
        Test-Path -LiteralPath (Split-Path $p -Parent) | Should -BeTrue
    }

    It 'writes the fields of one line in a fixed order' {
        $r = New-ActionRecord -Action 'Repair' -Computer 'PC01' -DryRun $false -Outcome STARTED -ActionId 'ab12cd34' -Summary 'Started.' -Account 'LAB\tester'
        $line = @(ConvertTo-ActionLogLine -Record $r)
        $line.Count | Should -Be 1
        $line[0] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \| ab12cd34 \| LAB\\tester \| PC01 \| Repair \| Run \| STARTED \| Started\.$'
    }

    It 'marks a dry run in the Mode field' {
        $r = New-ActionRecord -Action 'Repair' -Computer 'PC01' -DryRun $true -Outcome OK -ActionId 'ab12cd34' -Summary 'Done.' -Account 'a'
        @(ConvertTo-ActionLogLine -Record $r)[0] | Should -Match '\| Dry run \| OK \|'
    }

    It 'writes the steps always and the detail only when asked' {
        $r = New-ActionRecord -Action 'Repair' -Computer 'PC01' -DryRun $false -Outcome FAILED -ActionId 'ab12cd34' -Summary 'Failed.' -Step 'PC01: Check: Fail' -Detail 'raw reason' -Account 'a'
        $short = @(ConvertTo-ActionLogLine -Record $r)
        $short.Count | Should -Be 2
        $short[1] | Should -Be '    PC01: Check: Fail'
        $full = @(ConvertTo-ActionLogLine -Record $r -IncludeDetail)
        $full.Count | Should -Be 3
        $full[2] | Should -Be '    Detail: raw reason'
    }

    It 'removes a line break from a field' {
        $r = New-ActionRecord -Action 'Repair' -Computer 'PC01' -DryRun $false -Outcome OK -ActionId 'ab12cd34' -Summary "one`r`ntwo" -Account 'a'
        @(ConvertTo-ActionLogLine -Record $r).Count | Should -Be 1
    }

    It 'appends UTF-8 text with no BOM and a CRLF at each line end' {
        $path = Join-Path $script:TempRoot 'sub\actions.log'
        $r = New-ActionRecord -Action 'Repair' -Computer 'PC01' -DryRun $false -Outcome STARTED -ActionId 'ab12cd34' -Summary 'Started.' -Account 'a' -Step 'step one' -Detail 'why'
        [void](Write-ActionLog -Path $path -Record $r)
        [void](Write-ActionLog -Path $path -Record $r)
        $bytes = [System.IO.File]::ReadAllBytes($path)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should -BeFalse
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        ([regex]::Matches($text, "`r`n")).Count | Should -Be 6
        $text | Should -Match 'Detail: why'
    }

    It 'summarizes a repair and ignores the check after it' {
        $rows = @(
            [pscustomobject]@{ ComputerName = 'PC01'; Check = 'A'; Status = 'Repaired'; Mode = 'Repair'; Finding = 'x' }
            [pscustomobject]@{ ComputerName = 'PC02'; Check = 'A'; Status = 'RepairFailed'; Mode = 'Repair'; Finding = 'no access' }
            [pscustomobject]@{ ComputerName = 'PC01'; Check = 'A'; Status = 'Healthy'; Mode = 'Check'; Finding = '' }
        )
        $s = Get-RepairSummary -Row $rows
        $s.Count | Should -Be 2
        $s.Failed | Should -Be 1
        $s.Succeeded | Should -BeFalse
        $s.Summary | Should -Be 'Repair of 2 computers ended. 2 results, 1 not done.'
        $s.Detail.Count | Should -Be 1
        (Get-RepairSummary -Row $rows[0] -DryRun $true).Summary | Should -Match '^Dry run of 1 computer ended'
        (Get-RepairSummary -Row $rows[0]).Succeeded | Should -BeTrue
    }
}

Describe 'Process and connection helpers' {
    It 'finds the script as the -File argument of its own process' {
        $path = Join-Path $script:TempRoot 'start-clienthealth.ps1'
        Test-ScriptOwnsProcess -ScriptPath $path -CommandLineArgs @('-NoProfile', '-File', $path) | Should -BeTrue
        Test-ScriptOwnsProcess -ScriptPath $path -CommandLineArgs @('-File', ('"{0}"' -f $path)) | Should -BeTrue
        Test-ScriptOwnsProcess -ScriptPath $path -CommandLineArgs @('-File', 'C:\other.ps1', $path) | Should -BeFalse
        Test-ScriptOwnsProcess -ScriptPath $path -CommandLineArgs @('-Command', 'x') | Should -BeFalse
        Test-ScriptOwnsProcess -ScriptPath '' -CommandLineArgs @('-File', $path) | Should -BeFalse
    }

    It 'accepts an empty connection and normalizes a site code' {
        $r = Test-ConnectionSetting
        $r.IsValid | Should -BeTrue
        (Test-ConnectionSetting -SiteCode ' mcm ').SiteCode | Should -Be 'MCM'
    }

    It 'rejects a site code of the wrong shape and a provider with a bad character' {
        (Test-ConnectionSetting -SiteCode 'ABCD').IsValid | Should -BeFalse
        (Test-ConnectionSetting -SiteServer 'bad name').IsValid | Should -BeFalse
        (Test-ConnectionSetting -SiteCode 'MCM' -SiteServer 'cm01.contoso.com').IsValid | Should -BeTrue
    }
}

Describe 'Add-SiteRestartNote' {
    BeforeAll {
        $def = $script:Ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Add-SiteRestartNote' }, $true)
        . ([scriptblock]::Create($def.Extent.Text))
        function Add-LogLine { param([string]$Message) $script:Noted.Add($Message) }
        function Get-SuiteActiveSite { $script:ActiveSite }
    }
    BeforeEach {
        $script:Noted = New-Object System.Collections.Generic.List[string]
        $script:NotedSiteCode = ''
        $script:ActiveSite = $null
        $script:Site = [pscustomobject]@{ Active = $false }
        $global:Prefs = @{ SiteCode = '' }
    }
    It 'says nothing while no site code is saved' {
        Add-SiteRestartNote
        $script:Noted.Count | Should -Be 0
    }
    It 'asks for a restart one time after a site code is saved in a session with no site' {
        $global:Prefs.SiteCode = 'AB1'
        Add-SiteRestartNote
        Add-SiteRestartNote
        $script:Noted.Count | Should -Be 1
        $script:Noted[0] | Should -BeLike 'Site AB1 is saved.*Restart the tool*'
    }
    It 'names the site that the next start takes before the saved code' {
        $script:ActiveSite = [pscustomobject]@{ SiteCode = 'CD2'; Source = 'active-site.json' }
        $global:Prefs.SiteCode = 'AB1'
        Add-SiteRestartNote
        $script:Noted[0] | Should -BeLike 'Site AB1 is saved.*folder of site CD2.'
    }
    It 'says nothing when the session has the folder of its site' {
        $script:Site = [pscustomobject]@{ Active = $true }
        $global:Prefs.SiteCode = 'AB1'
        Add-SiteRestartNote
        $script:Noted.Count | Should -Be 0
    }
}
