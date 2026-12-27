#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Static checks of the capture scripts in tools\guide-capture. The scripts run on a lab
# workstation and are never run here: this file only parses them. It opens no window.

BeforeDiscovery {
    $script:CaptureFiles = @('Invoke-GuideCapture.ps1', 'guilib.ps1', 'main.ps1', 'steps-guide.ps1') | ForEach-Object { @{ File = $_ } }
}

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    # A variable of BeforeDiscovery does not exist when a test runs. The tests that loop over the files take this list.
    $script:CaptureFileNames = @('Invoke-GuideCapture.ps1', 'guilib.ps1', 'main.ps1', 'steps-guide.ps1')
    $script:CaptureDir = Join-Path $script:Root 'tools\guide-capture'
    $script:ImageDir = Join-Path $script:Root 'docs\images'
    $script:InvokePath = Join-Path $script:CaptureDir 'Invoke-GuideCapture.ps1'
    $script:InvokeText = [System.IO.File]::ReadAllText($script:InvokePath)
    $script:InvokeAst = [System.Management.Automation.Language.Parser]::ParseFile($script:InvokePath, [ref]$null, [ref]$null)
    # The default names that the public lab builder ships: the machines, the domain, the site code and the
    # 192.168.50.x addresses. They are public and can show in tracked files, guides and images.
    $script:PublicLabPattern = '(?i)^(CM01|DC01|CLIENT01|MCM|contoso\.com|[A-Za-z0-9-]+\.contoso\.com|192\.168\.50\.\d{1,3})$'
    # Values that stay private: the lab account and the file that holds the lab credential. They are built
    # from parts, so this file does not hold them either.
    $script:PrivateNames = @(('lab', 'admin'), ('lab-', 'credentials')) | ForEach-Object { $_ -join '' }
    $script:PrivateNamePattern = '(?i)\b(' + (($script:PrivateNames | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'

    # The text of every string and comment token of a script.
    function Get-LiteralText {
        param([Parameter(Mandatory)][string]$Path)
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        foreach ($t in $tokens) {
            if ($t.Kind -in 'Comment', 'StringLiteral', 'StringExpandable', 'HereStringLiteral', 'HereStringExpandable') { $t.Text }
        }
    }
}

Describe 'Capture scripts' {
    It 'has <File> and it parses without error' -ForEach $script:CaptureFiles {
        $path = Join-Path $script:CaptureDir $File
        Test-Path -LiteralPath $path | Should -BeTrue
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        @($errors) | Should -BeNullOrEmpty
    }

    It 'has no host name, address, domain name or account other than a lab builder default in the strings and comments of <File>' -ForEach $script:CaptureFiles {
        $path = Join-Path $script:CaptureDir $File
        $found = foreach ($text in @(Get-LiteralText -Path $path)) {
            # An IPv4 address, a dotted DNS name, a computer name of letters and a number, or a domain account.
            foreach ($m in [regex]::Matches($text, '\b\d{1,3}(\.\d{1,3}){3}\b|\b[A-Za-z0-9-]+\.[A-Za-z0-9-]+\.(com|net|org|local|lan|corp|internal|test)\b|\b[A-Za-z]{2,}\d{2,}\b|\b[A-Za-z]+\\[A-Za-z]*admin\b')) {
                # Windows library names are not computer names. The lab builder defaults are public.
                if ($m.Value -notin 'user32', 'kernel32' -and $m.Value -notmatch $script:PublicLabPattern) { $m.Value }
            }
        }
        @($found) | Should -BeNullOrEmpty
    }

    It 'has no lab account name or lab credential file name in <File>' -ForEach $script:CaptureFiles {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir $File))
        @([regex]::Matches($text, $script:PrivateNamePattern) | ForEach-Object { $_.Value }) | Should -BeNullOrEmpty
    }

    It 'takes the lab computer, the account and the credential script from parameters' {
        $cmd = Get-Command (Join-Path $script:CaptureDir 'Invoke-GuideCapture.ps1')
        foreach ($name in 'CredentialScript', 'Target', 'LogonUser', 'SmsProvider', 'SiteCode', 'Device', 'SecondDevice') {
            $cmd.Parameters.ContainsKey($name) | Should -BeTrue -Because $name
            $mandatory = @($cmd.Parameters[$name].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.Mandatory })
            $mandatory.Count | Should -Be 1 -Because "$name has no default value"
        }
    }

    It 'stops before it replaces an image when a step failed, an error is in the run log or an image is missing' {
        $iThrow = $script:InvokeText.IndexOf('if ($failed.Count) { throw')
        $iStage = $script:InvokeText.IndexOf('$staging = ')
        $iCopy = $script:InvokeText.IndexOf('Copy-Item $png.FullName')
        $iThrow | Should -BeGreaterThan 0
        $iStage | Should -BeGreaterThan $iThrow
        $iCopy | Should -BeGreaterThan $iThrow
        $script:InvokeText | Should -Match "ERROR'"
        $script:InvokeText | Should -Match 'No image was replaced'
        $script:InvokeText.IndexOf('No image was replaced') | Should -BeLessThan $iStage
        $script:InvokeText | Should -Match 'catch \{\s*foreach \(\$name in \$placed\)'
    }

    It 'quotes the guide root in the command line of the scheduled task and passes it to the runner' {
        $script:InvokeText | Should -Match '-GuideRoot `"\$r`"'
        $script:InvokeText | Should -Match '-File `"\$r\\ui\\main\.ps1`"'
        $script:InvokeText | Should -Not -Match '-App '
        $main = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'main.ps1'))
        $main | Should -Match 'param\(\[string\]\$GuideRoot\)'
        $main | Should -Not -Match "C:\\guide"
    }

    It 'connects and schedules the task with the values of the caller' {
        $calls = @($script:InvokeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'New-PSSession', 'New-ScheduledTaskPrincipal' }, $true))
        $calls.Count | Should -Be 2
        foreach ($c in $calls) {
            $text = $c.Extent.Text
            if ($c.GetCommandName() -eq 'New-PSSession') {
                $text | Should -Match '-ComputerName \$Target\b'
                $text | Should -Match '-Credential \$LabCredential\b'
            }
            else { $text | Should -Match '-UserId \$user\b' }
        }
        $script:InvokeText | Should -Match '-ArgumentList \$root, \$LogonUser, \$captureJson, \$taskName'
    }

    It 'takes the capture lock with New-Item and an IOException catch, and never removes a held lock' {
        $newItem = @($script:InvokeAst.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-Item' -and
                    $n.Extent.Text -match '-ItemType File' -and $n.Extent.Text -match '-ErrorAction Stop'
                }, $true))
        $newItem.Count | Should -Be 1
        $catch = @($script:InvokeAst.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.CatchClauseAst] -and
                    @($n.CatchTypes | Where-Object { $_.TypeName.FullName -eq 'System.IO.IOException' }).Count -gt 0
                }, $true))
        $catch.Count | Should -Be 1
        $script:InvokeText | Should -Match "\`$lockPath = 'C:\\guide\\capture\.lock'"
        $script:InvokeText | Should -Match '-ArgumentList \$lockPath, \$lockToken'
        $script:InvokeText | Should -Not -Match 'The stale lab lock|\$age -gt'
        $script:InvokeText | Should -Match 'Waiting; the lock is not changed\.'
    }

    It 'works in its own folder and its own task, removes only its own files and the lock, and never removes C:\guide' {
        $script:InvokeText | Should -Match '\$root = "C:\\guide\\\$app"'
        $script:InvokeText | Should -Match '\$taskName = "GuideShots-\$app"'
        $script:InvokeText | Should -Match "\`$app = 'client-health'"
        $script:InvokeText | Should -Not -Match 'TaskName GuideShots\b'
        $removals = @($script:InvokeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Remove-Item' }, $true))
        $removals.Count | Should -BeGreaterThan 4
        foreach ($c in $removals) { $c.Extent.Text | Should -Not -Match "C:\\guide\b(?!\\)" -Because $c.Extent.Text }
    }

    It 'stops a running capture in the finally block before it removes the task, the folder and the lock' {
        $iFinally = $script:InvokeText.LastIndexOf('finally {')
        $iFinally | Should -BeGreaterThan 0
        $tail = $script:InvokeText.Substring($iFinally)
        $iStop = $tail.IndexOf('Stop-ScheduledTask')
        $iKill = $tail.IndexOf('Stop-Process')
        $iUnregister = $tail.IndexOf('Unregister-ScheduledTask')
        $iFolder = $tail.IndexOf('Remove-Item $r -Recurse')
        $iLock = $tail.IndexOf('Remove-Item -LiteralPath $path -Force')
        $tail | Should -Match 'Get-Content -LiteralPath \$path -Raw -ErrorAction Stop\)\)\.Trim\(\)'
        $iStop | Should -BeGreaterThan -1
        $iKill | Should -BeGreaterThan $iStop
        $tail | Should -Match 'if \(\$session -and \$haveLock\) \{ try \{' -Because 'only a capture that holds the lock stops the task and removes the folder'
        $iUnregister | Should -BeGreaterThan $iKill
        $iFolder | Should -BeGreaterThan $iUnregister
        $iLock | Should -BeGreaterThan $iFolder
    }

    It 'creates the session before the try block ends the work, and closes it in the finally block' {
        $iTry = $script:InvokeText.IndexOf("try {`n    `$session = New-PSSession")
        if ($iTry -lt 0) { $iTry = $script:InvokeText.IndexOf("try {`r`n    `$session = New-PSSession") }
        $iTry | Should -BeGreaterThan 0 -Because 'New-PSSession is the first call inside the try block'
        $script:InvokeText.Substring($script:InvokeText.LastIndexOf('finally {')) | Should -Match 'Remove-PSSession \$session'
    }

    It 'does not spin, never removes a live owner lock and touches the lock while it runs' {
        $script:InvokeText | Should -Match 'Start-Sleep -Seconds 15'
        # The token is written after the IOException catch, and a lost lock stops the capture.
        $script:InvokeText | Should -Match 'New-Item -ItemType File -Path \$path -Value \$text -ErrorAction Stop'
        $script:InvokeText | Should -Not -Match 'Set-Content -LiteralPath \$path'
        $script:InvokeText | Should -Match 'The capture lock is lost\.'
        # A lost lock clears the flag, so that the clean-up leaves the task and the folder of the other capture alone.
        $script:InvokeText | Should -Match '-match ''The capture lock is lost''\) \{ \$haveLock = \$false; \$lockLost = \$true \}'
        $script:InvokeText | Should -Match '\.LastWriteTime = Get-Date'
    }

    It 'makes every image of the guide' {
        $steps = (Get-ChildItem -LiteralPath $script:CaptureDir -Filter 'steps-*.ps1' | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
        $missing = foreach ($png in Get-ChildItem -LiteralPath $script:ImageDir -Filter '*.png') {
            if ($steps -notmatch ("'{0}'" -f [regex]::Escape($png.BaseName))) { $png.Name }
        }
        @($missing) | Should -BeNullOrEmpty
    }

    It 'never presses Run in a confirmation dialog' {
        # The capture turns on Enable actions. It may choose Dry run or Cancel. Run would change a lab device.
        $files = @(Get-ChildItem -LiteralPath $script:CaptureDir -Filter '*.ps1' -Recurse)
        $files.Count | Should -BeGreaterThan 0
        foreach ($file in $files) {
            $text = [System.IO.File]::ReadAllText($file.FullName)
            $text | Should -Not -Match 'btnActionRun' -Because $file.Name
            # A button chosen by its name: Run passed to Find-Role, Find-Item or Click-El.
            $text | Should -Not -Match '(?i)\b(Find-Role|Find-Item|Click-El)\b[^\r\n]*[''"]Run[''"]' -Because $file.Name
        }
    }

    It 'takes optional Section and Image parameters that select sections and images' {
        $cmd = Get-Command (Join-Path $script:CaptureDir 'Invoke-GuideCapture.ps1')
        foreach ($name in 'Section', 'Image') {
            $cmd.Parameters.ContainsKey($name) | Should -BeTrue -Because $name
            $cmd.Parameters[$name].ParameterType | Should -Be ([string[]]) -Because $name
            @($cmd.Parameters[$name].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.Mandatory }).Count | Should -Be 0 -Because "$name is optional"
        }
    }

    It 'stops on an unknown section name before it connects to the lab computer' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'Invoke-GuideCapture.ps1'))
        $text | Should -Match 'Unknown section'
        $text.IndexOf('Unknown section') | Should -BeLessThan $text.IndexOf('New-PSSession')
        # A run with -Section takes the guide steps only, and it passes the names to the lab side.
        $text | Should -Match 'Sections = @\(\$Section'
        $text | Should -Match '\$stepFiles = @\(''steps-guide\.ps1''\)'
    }

    It 'copies only the named images and checks that each one was taken' {
        $text = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'Invoke-GuideCapture.ps1'))
        $text | Should -Match 'did not produce these named images'
        $text.IndexOf('did not produce these named images') | Should -BeLessThan $text.IndexOf('Copy-Item $png.FullName')
        $text | Should -Match 'Where-Object \{ \$wanted -contains \$_\.BaseName \}'
    }

    It 'names each section of the guide steps once, takes the scan before the actions and keeps the confirmation image in the section actions' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:CaptureDir 'steps-guide.ps1'), [ref]$null, [ref]$null)
        $sections = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Section' }, $true))
        $names = @($sections | ForEach-Object { $_.CommandElements[1].Value })
        $names.Count | Should -BeGreaterThan 5
        @($names | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name) | Should -BeNullOrEmpty
        $body = @{}
        foreach ($s in $sections) { $body[$s.CommandElements[1].Value] = $s.CommandElements[2].Extent.Text }
        $names.IndexOf('scan') | Should -BeLessThan $names.IndexOf('actions')
        $body['actions'] | Should -Match 'repair-confirm-dialog'
        $body['actions'] | Should -Match 'dry-run-result'
    }

    It 'runs only the selected sections and sets the site server and the site code in a section that is not an image section' {
        $lib = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'guilib.ps1'))
        $lib | Should -Match '\$Capture\.Sections'
        $lib | Should -Match '\$Name -ne ''setup'''
        $lib | Should -Match 'not selected'
        $steps = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'steps-guide.ps1'))
        $steps | Should -Match "Section 'setup'"
        $setup = [regex]::Match($steps, "(?s)Section 'setup' \{.*?\r?\n    \}").Value
        $setup | Should -Not -BeNullOrEmpty
        $setup | Should -Not -Match '\bShot\b'
        # The sections that set the site server and the site code themselves do not get the setup first.
        $steps | Should -Match '''first run'' -notin \$selectedSections -and ''options'' -notin'
    }

    It 'stops only the processes that the run started, by process id, and finds only windows of the app process' {
        $script:CaptureFileNames.Count | Should -Be 4
        foreach ($file in $script:CaptureFileNames) {
            $text = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir $file))
            $text | Should -Not -Match 'CommandLine' -Because $file
            $text | Should -Not -Match 'taskkill' -Because $file
        }
        $lib = [System.IO.File]::ReadAllText((Join-Path $script:CaptureDir 'guilib.ps1'))
        $lib | Should -Match 'ProcessIdProperty'
        $lib | Should -Match 'Stop-Process -Id \$script:proc\.Id'
    }

    It 'documents the one command that retakes every capture in the guide index' {
        $index = [System.IO.File]::ReadAllText((Join-Path $script:Root 'docs\index.md'))
        $index | Should -Match '(?m)^## Retake the captures'
        $index | Should -Match 'tools\\guide-capture\\Invoke-GuideCapture\.ps1'
    }
}

Describe 'Repository text' {
    It 'has no lab account name or lab credential file name in a tracked text file of the repository' {
        # Only the files in git are published. Untracked local files (logs, lab notes) are not scanned.
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Set-ItResult -Skipped -Because 'git is not installed'; return }
        $tracked = @(& git -C $script:Root -c core.quotepath=off ls-files 2>$null)
        if ($LASTEXITCODE -ne 0) { Set-ItResult -Skipped -Because 'the folder is not a git work tree'; return }
        # The vendored Lib folder is the copy of another repository and is left out.
        $extensions = '.ps1', '.psm1', '.psd1', '.md', '.xaml', '.yml', '.yaml', '.json', '.txt'
        $files = @($tracked | Where-Object { $extensions -contains [System.IO.Path]::GetExtension($_) -and $_ -notmatch '^Lib/' })
        $files.Count | Should -BeGreaterThan 10
        $found = foreach ($f in $files) {
            $path = Join-Path $script:Root $f
            # A tracked file that is deleted in the work tree has no text to scan.
            if (-not (Test-Path -LiteralPath $path)) { continue }
            foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($path), $script:PrivateNamePattern)) { '{0}: {1}' -f $f, $m.Value }
        }
        @($found) | Should -BeNullOrEmpty
    }
}

Describe 'The capture tool never touches the lock of another owner' {
    BeforeAll {
        $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\guide-capture\Invoke-GuideCapture.ps1'
        $script:LockAst = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $script:LockCode = [regex]::Replace((Get-Content -LiteralPath $path -Raw), '(?s)<#.*?#>', '')
        $script:LockTry = $script:LockAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $false) | Select-Object -First 1
        # The remote blocks of the tool, run here against a lock file in TestDrive.
        $script:PollBlock = $script:LockTry.Body.Find({ param($n) $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $n.Extent.Text -match 'LastWriteTime = Get-Date' }, $true).ScriptBlock.GetScriptBlock()
        $script:ReleaseBlock = $script:LockTry.Finally.Find({ param($n) $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $n.Extent.Text -match 'Remove-Item -LiteralPath \$path' }, $true).ScriptBlock.GetScriptBlock()
        # The poll block reads the scheduled task. These tests need no task of the machine.
        Mock Get-ScheduledTask { }
        Mock Get-ScheduledTaskInfo { }
        $script:Own = 'this-app|1|2026-01-01T00:00:00'
        $script:Foreign = 'another-app|2|2026-01-01T00:00:00'
        $script:Old = [datetime]'2026-01-01T12:00:00'
        function Set-TestLock([string]$Text) {
            $file = Join-Path $TestDrive 'capture.lock'
            Set-Content -LiteralPath $file -Value $Text
            (Get-Item -LiteralPath $file).LastWriteTime = $script:Old
            $file
        }
    }

    It 'never renames, removes or rewrites a held lock in the wait loop, whatever its age' {
        $loop = $script:LockAst.Find({ param($n) $n -is [System.Management.Automation.Language.WhileStatementAst] }, $true)
        $loop.Extent.Text | Should -Not -Match '(Move|Rename|Remove|Set|Clear)-(Item|Content)'
        $loop.Extent.Text | Should -Not -Match 'LastWriteTime = '
        ([regex]::Matches($script:LockCode, 'Remove-Item -LiteralPath \$path')).Count | Should -Be 1
    }

    It 'leaves the content and the write time of a foreign lock in the poll, and reports the lock as lost' {
        $file = Set-TestLock $script:Foreign
        $before = [IO.File]::ReadAllText($file)
        { & $script:PollBlock $TestDrive $file 'GuideShots-test-none' $script:Own } | Should -Throw 'The capture lock is lost.'
        [IO.File]::ReadAllText($file) | Should -BeExactly $before
        (Get-Item -LiteralPath $file).LastWriteTime | Should -Be $script:Old
    }

    It 'refreshes its own lock in the poll and keeps its content' {
        $file = Set-TestLock $script:Own
        $before = [IO.File]::ReadAllText($file)
        $null = & $script:PollBlock $TestDrive $file 'GuideShots-test-none' $script:Own
        [IO.File]::ReadAllText($file) | Should -BeExactly $before
        (Get-Item -LiteralPath $file).LastWriteTime | Should -BeGreaterThan $script:Old
    }

    It 'does not count one failed lock read as a lost lock' {
        $file = Set-TestLock $script:Own
        $handle = [IO.File]::Open($file, 'Open', 'ReadWrite', 'None')
        try { { & $script:PollBlock $TestDrive $file 'GuideShots-test-none' $script:Own } | Should -Not -Throw }
        finally { $handle.Close() }
    }

    It 'leaves a foreign lock in the release, content and write time unchanged' {
        $file = Set-TestLock $script:Foreign
        $before = [IO.File]::ReadAllText($file)
        & $script:ReleaseBlock $file $script:Own
        [IO.File]::ReadAllText($file) | Should -BeExactly $before
        (Get-Item -LiteralPath $file).LastWriteTime | Should -Be $script:Old
    }

    It 'removes its own lock in the release' {
        $file = Set-TestLock $script:Own
        & $script:ReleaseBlock $file $script:Own
        Test-Path -LiteralPath $file | Should -BeFalse
    }

    It 'runs the release whatever the lock flag says' {
        $node = $script:LockTry.Finally.Find({ param($n) $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $n.Extent.Text -match 'Remove-Item -LiteralPath \$path' }, $true)
        for ($parent = $node.Parent; $parent; $parent = $parent.Parent) {
            if ($parent -is [System.Management.Automation.Language.IfStatementAst]) { ($parent.Clauses | ForEach-Object { $_.Item1.Extent.Text }) -join ' ' | Should -Not -Match 'haveLock' }
        }
    }

    It 'compares the token before it copies the files' {
        $script:LockCode | Should -Match 'throw ''The capture lock is lost\.'' \} \} -ArgumentList \$lockPath, \$lock(Token|Text)\s+(#[^\r\n]*\s+)*foreach \(\$item in Get-ChildItem'
    }

    It 'compares the token before it writes into the run folder or removes the old output' {
        $writes = 'Set-Content|Remove-Item[^\r\n]*ui\\out'
        $blocks = @($script:LockTry.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }, $true) | Where-Object { $_.Extent.Text -match $writes })
        $blocks.Count | Should -BeGreaterThan 0
        foreach ($b in $blocks) {
            $check = $b.Extent.Text.IndexOf('throw ''The capture lock is lost.''')
            $check | Should -BeGreaterThan -1
            $check | Should -BeLessThan ([regex]::Match($b.Extent.Text, $writes).Index)
        }
    }

    It 'compares the token before it registers the scheduled task' {
        $script:LockCode | Should -Match '\.Trim\(\) -ne \$token\) \{ throw ''The capture lock is lost\.'' \}\s+Register-ScheduledTask'
    }

    It 'stops the run when the lock is lost' {
        $script:LockCode | Should -Match '-match ''The capture lock is lost''\) \{ \$haveLock = \$false; \$lockLost = \$true \}'
        ([regex]::Matches($script:LockCode, 'LastWriteTime = Get-Date')).Count | Should -Be 1
        ([regex]::Matches($script:LockCode, "throw 'The capture lock is lost\.'")).Count | Should -Be 5
    }

    It 'stops no task, stops no process and deletes no folder without its lock' {
        $guards = @($script:LockTry.Finally.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -in '$haveLock', '$session -and $haveLock' }, $true))
        $outside = $script:LockTry.Finally.Extent.Text
        $outside | Should -Match 'Unregister-ScheduledTask'
        foreach ($g in $guards) { $outside = $outside.Replace($g.Extent.Text, '') }
        $outside | Should -Not -Match 'Stop-ScheduledTask|stopRecorded|Stop-Process|Unregister-ScheduledTask|Remove-Item \$(r|d)\b'
    }

    It 'checks the lock again before the cleanup' {
        $finally = $script:LockTry.Finally.Extent.Text
        $finally | Should -Match 'if \(\$null -ne \$held -and \$held -ne \$lock(Text|Token)\) \{ \$haveLock = \$false; \$lockLost = \$true \}'
        $finally | Should -Match 'Invoke-Command \$session \$stopOwnRun'
        $script:LockCode | Should -Match '\[void\]\$ownIds\.Add\('
    }

    It 'runs the stop step without an error when the lock file is removed' {
        $ast = $script:LockAst.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$stopOwnRun' }, $true)
        $block = $ast.Right.Expression.ScriptBlock.GetScriptBlock()
        { & { $ErrorActionPreference = 'Stop'; & $block @() (Join-Path $TestDrive 'none.pids') 'GuideTest-no-such-task' (Join-Path $TestDrive 'removed.lock') 'this-app' } } | Should -Not -Throw
    }

    It 'stops only its own processes after a lost lock, and no task when the new holder is this app' {
        $ast = $script:LockAst.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$stopOwnRun' }, $true)
        $stop = $ast.Right.Expression.ScriptBlock.GetScriptBlock()
        Mock Stop-ScheduledTask { }
        $own = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60' -WindowStyle Hidden -PassThru
        $other = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60' -WindowStyle Hidden -PassThru
        try {
            $lock = Join-Path $TestDrive 'capture.lock'
            $ledger = Join-Path $TestDrive 'run.pids'
            # The ledger holds the process of the new holder. The run knows its own id.
            Set-Content -LiteralPath $ledger -Value ('{0}|{1}' -f $other.Id, $other.StartTime.Ticks)
            Set-Content -LiteralPath $lock -Value 'this-app|1|2026-01-01T00:00:00'
            & $stop @(('{0}|{1}' -f $own.Id, $own.StartTime.Ticks)) $ledger 'GuideShots-this-app' $lock 'this-app'
            $own.WaitForExit(10000) | Should -BeTrue
            $other.HasExited | Should -BeFalse
            Should -Invoke Stop-ScheduledTask -Times 0 -Exactly
            Set-Content -LiteralPath $lock -Value 'another-app|1|2026-01-01T00:00:00'
            & $stop @() (Join-Path $TestDrive 'none.pids') 'GuideShots-this-app' $lock 'this-app'
            Should -Invoke Stop-ScheduledTask -Times 1 -Exactly
            $other.HasExited | Should -BeFalse
        }
        finally { foreach ($p in $own, $other) { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force } } }
    }
}
