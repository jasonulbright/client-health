#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares the script variables between BeforeAll and the tests.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The test makes a random throwaway password for an account name that exists in no domain.')]
param ()
# Real flows on lab computers. No mock stands between a test and the computer. Each flow comes in by the door of the user (the
# shipped command line script in a process of its own, the shipped script of the repair, the shipped functions of the client
# setup) and the effect is read back from the computer with Windows commands that the product does not call.
#
# Run these tests on the lab, never on the development PC.
#
# Switches (environment variables):
#   CH_LAB_REMOTE           One or more computer names, comma separated. The first name is the target of the scan (F02) and of the
#                           repair (F05). The first two names are the targets of the credential guard (F12). Without it and without
#                           CH_LAB_CREDENTIAL_PATH, F02, F05 and F12 are skipped.
#   CH_LAB_DC               The domain controller whose Security log counts the failed Kerberos requests for a test account name (F12).
#   CH_LAB_CREDENTIAL_PATH  A file that Export-Clixml wrote, with a credential that is an administrator on each name. The test never
#                           prints it and never writes it.
#   CH_LAB_ALLOW_WRITE      Set it to 1 to run the tests that write: F05 and F10 make and remove folders and one local account that
#                           carry the prefix CHAUDIT-. Without it only the read tests run (F02, F07 and F12).
#   CH_LAB_INSTALL_SOURCE   A folder that holds the real ccmsetup.exe of the site (F07). Default: the Client folder of the site server.
#
# Objects that a test makes carry the prefix CHAUDIT-<RunId>-. The cleanup removes each of them also after a failed test, then asks
# the computer again and fails when anything is left. A run also removes CHAUDIT- folders that are older than one hour (leftovers
# of a killed run) before it starts. A repair test first runs the same filter as a detection and stops, with nothing deleted, when
# the detection names anything that is not an object of this run.

BeforeDiscovery {
    $script:SkipRemote = ''
    if ([string]::IsNullOrWhiteSpace($env:CH_LAB_REMOTE) -or [string]::IsNullOrWhiteSpace($env:CH_LAB_CREDENTIAL_PATH)) {
        $script:SkipRemote = 'CH_LAB_REMOTE and CH_LAB_CREDENTIAL_PATH do not name a lab computer and a credential.'
    } elseif (-not (Test-Path -LiteralPath $env:CH_LAB_CREDENTIAL_PATH -PathType Leaf)) {
        $script:SkipRemote = 'CH_LAB_CREDENTIAL_PATH names no file.'
    }
    $script:SkipTwo = $script:SkipRemote
    if (-not $script:SkipTwo -and (@($env:CH_LAB_REMOTE -split ',' | Where-Object { $_.Trim() }).Count -lt 2)) {
        $script:SkipTwo = 'CH_LAB_REMOTE names fewer than two computers.'
    }
    $script:SkipGuard = $script:SkipTwo
    if (-not $script:SkipGuard -and [string]::IsNullOrWhiteSpace($env:CH_LAB_DC)) { $script:SkipGuard = 'CH_LAB_DC does not name a domain controller.' }
    $script:SkipWrite = ($env:CH_LAB_ALLOW_WRITE -ne '1')
    $script:SkipRemoteWrite = $script:SkipRemote
    if (-not $script:SkipRemoteWrite -and $script:SkipWrite) { $script:SkipRemoteWrite = 'CH_LAB_ALLOW_WRITE is not 1.' }
    $script:SkipLocalWrite = $(if ($script:SkipWrite) { 'CH_LAB_ALLOW_WRITE is not 1.' } else { '' })
    $script:SkipSetup = ''
    if ($script:SkipWrite) { $script:SkipSetup = 'CH_LAB_ALLOW_WRITE is not 1.' }
    $strSource = [string]$env:CH_LAB_INSTALL_SOURCE
    if ([string]::IsNullOrWhiteSpace($strSource)) {
        $strInstall = [string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\SMS\Setup' -Name 'Installation Directory' -ErrorAction SilentlyContinue).'Installation Directory'
        if ($strInstall) { $strSource = Join-Path -Path $strInstall -ChildPath 'Client' }
    }
    if ($script:SkipSetup) {
        # The opt-in is off: nothing else is looked at.
    } elseif (-not ($strSource -and (Test-Path -LiteralPath (Join-Path -Path $strSource -ChildPath 'ccmsetup.exe') -PathType Leaf))) {
        $script:SkipSetup = 'No ccmsetup.exe of a site was found (set CH_LAB_INSTALL_SOURCE).'
    } elseif (-not (Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue)) {
        $script:SkipSetup = 'This computer has no ConfigMgr client.'
    }
    if ($script:SkipRemote) { Write-Host ('Lab host flows (remote) are skipped: {0}' -f $script:SkipRemote) }
}

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    $script:RunId = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $script:Prefix = 'CHAUDIT-{0}-' -f $script:RunId
    $script:HostExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $script:Work = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('CHAUDIT-{0}' -f $script:RunId)
    [void](New-Item -ItemType Directory -Path $script:Work -Force)
    $script:EnginePath = Join-Path -Path $script:Root -ChildPath 'Scripts\UserProfileCleanup.Engine.ps1'
    $script:CleanupPath = Join-Path -Path $script:Root -ChildPath 'Scripts\Invoke-UserProfileCleanup.ps1'
    $script:ScriptPath = Join-Path -Path $script:Root -ChildPath 'Invoke-ClientHealth.ps1'
    Import-Module -Name (Join-Path -Path $script:Root -ChildPath 'Module\ClientHealth.psd1') -Force -DisableNameChecking

    $script:RemoteName = @()
    $script:Credential = $null
    if (-not [string]::IsNullOrWhiteSpace($env:CH_LAB_REMOTE) -and -not [string]::IsNullOrWhiteSpace($env:CH_LAB_CREDENTIAL_PATH) -and (Test-Path -LiteralPath $env:CH_LAB_CREDENTIAL_PATH)) {
        $script:RemoteName = @($env:CH_LAB_REMOTE -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $script:Credential = Import-Clixml -LiteralPath $env:CH_LAB_CREDENTIAL_PATH
    }

    # Runs a block on a lab computer with the lab credential. The name . runs it on this computer, with no credential.
    function Invoke-OnComputer {
        param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][scriptblock]$Script, [object[]]$ArgumentList = @())
        if ($ComputerName -eq '.') { return (& $Script @ArgumentList) }
        Invoke-Command -ComputerName $ComputerName -Credential $script:Credential -ScriptBlock $Script -ArgumentList $ArgumentList -ErrorAction Stop
    }

    # Runs a command text in a child process of the same edition and returns the exit code and the text. Windows PowerShell 5.1
    # turns a line on the standard error stream of the child into a terminating error when the preference is Stop, so the
    # preference is local to this function and the output and the exit code survive.
    function Invoke-ChildCommand {
        param([Parameter(Mandatory)][string]$Command)
        $ErrorActionPreference = 'Continue'
        # A script that throws ends the child with exit code 1, and the text of the error is part of the output.
        $strFull = '$global:LASTEXITCODE = 0; try {{ {0} }} catch {{ Write-Output (''CHILD ERROR: '' + ($_ | Out-String)); $global:LASTEXITCODE = 1 }}; exit $LASTEXITCODE' -f $Command
        $strOutput = & $script:HostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $strFull 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $strOutput }
    }

    function ConvertTo-QuotedText {
        param([Parameter(Mandatory)][string]$Text)
        "'{0}'" -f ($Text -replace "'", "''")
    }

    function Read-ReportRow {
        param([Parameter(Mandatory)][string]$Folder)
        $arrFile = @(Get-ChildItem -LiteralPath $Folder -Filter '*.json' -File)
        if ($arrFile.Count -ne 1) { throw ('Expected one JSON report in {0}, found {1}.' -f $Folder, $arrFile.Count) }
        # Windows PowerShell 5.1 returns a JSON array as one object, so the array is opened here.
        $arrParsed = @(Get-Content -LiteralPath $arrFile[0].FullName -Raw | ConvertFrom-Json)
        foreach ($objParsed in $arrParsed) { foreach ($objRow in @($objParsed)) { $objRow } }
    }

    # A folder that the profile cleanup sees as an orphan profile folder: it holds a hive file, and the folder and the file are old.
    function New-ProfileFolder {
        param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$Name, [int]$AgeDays, [switch]$NoHive)
        Invoke-OnComputer -ComputerName $ComputerName -ArgumentList $Name, $AgeDays, ([bool]$NoHive) -Script {
            param([string]$Name, [int]$AgeDays, [bool]$NoHive)
            $strRoot = [Environment]::ExpandEnvironmentVariables([string](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -Name 'ProfilesDirectory'))
            $strDir = Join-Path -Path $strRoot -ChildPath $Name
            [void](New-Item -ItemType Directory -Path $strDir -Force)
            $strFile = $(if ($NoHive) { Join-Path -Path $strDir -ChildPath 'notes.txt' } else { Join-Path -Path $strDir -ChildPath 'NTUSER.DAT' })
            [System.IO.File]::WriteAllText($strFile, 'chaudit')
            $dtOld = (Get-Date).AddDays(-$AgeDays)
            (Get-Item -LiteralPath $strFile -Force).LastWriteTime = $dtOld
            (Get-Item -LiteralPath $strDir -Force).LastWriteTime = $dtOld
            $strDir
        }
    }

    # A real local account with a real profile (made by the profile service of Windows), on this computer. The hive file gets an old
    # write time, so that the profile counts as not used for AgeDays days.
    function New-LocalProfile {
        param([Parameter(Mandatory)][string]$Name, [int]$AgeDays)
        if (-not ('ChAuditProfile' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class ChAuditProfile {
    [DllImport("userenv.dll", CharSet = CharSet.Unicode)]
    public static extern int CreateProfile(string pszUserSid, string pszUserName, StringBuilder pszProfilePath, uint cchProfilePath);
}
'@
        }
        $strPassword = 'Aa1!{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8)
        # The error stream of net.exe must not end this function (Windows PowerShell 5.1 turns it into an error when the preference is Stop).
        $strSavedPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { & net.exe user $Name $strPassword /add 2>&1 | Out-Null } finally { $ErrorActionPreference = $strSavedPreference }
        if ($LASTEXITCODE -ne 0) { throw ('The local account {0} was not made.' -f $Name) }
        $strSid = ([System.Security.Principal.NTAccount]('{0}\{1}' -f $env:COMPUTERNAME, $Name)).Translate([System.Security.Principal.SecurityIdentifier]).Value
        $objPath = New-Object -TypeName 'System.Text.StringBuilder' -ArgumentList 260
        $intResult = [ChAuditProfile]::CreateProfile($strSid, $Name, $objPath, 260)
        if ($intResult -ne 0) { throw ('CreateProfile failed with {0}.' -f $intResult) }
        $strHive = Join-Path -Path $objPath.ToString() -ChildPath 'NTUSER.DAT'
        (Get-Item -LiteralPath $strHive -Force).LastWriteTime = (Get-Date).AddDays(-$AgeDays)
        [pscustomobject]@{ Name = $Name; Sid = $strSid; Path = $objPath.ToString() }
    }

    function Get-ProfileFolderName {
        param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$Prefix)
        @(Invoke-OnComputer -ComputerName $ComputerName -ArgumentList $Prefix -Script {
                param([string]$Prefix)
                $strRoot = [Environment]::ExpandEnvironmentVariables([string](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -Name 'ProfilesDirectory'))
                @(Get-ChildItem -LiteralPath $strRoot -Directory -Force | Where-Object { $_.Name -like ('{0}*' -f $Prefix) } | ForEach-Object { $_.Name })
            })
    }

    # What the detection of the profile cleanup finds with this filter, on a computer. It runs the shipped engine file.
    function Get-CleanupItem {
        param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$Include, [int]$Days = 30, [string[]]$Kind)
        @(Invoke-OnComputer -ComputerName $ComputerName -ArgumentList ([System.IO.File]::ReadAllText($script:EnginePath)), $Include, $Days, @($Kind) -Script {
                param([string]$EngineText, [string]$Include, [int]$Days, [string[]]$Kind)
                . ([scriptblock]::Create($EngineText))
                $hashArgument = @{ MaxAgeDays = $Days; IncludeAccount = @($Include) }
                if (@($Kind).Count -gt 0) { $hashArgument['Kind'] = $Kind }
                @(Get-UserProfileCleanupItem @hashArgument | ForEach-Object { [pscustomobject]@{ Kind = [string]$_.Kind; Account = [string]$_.Account; Path = [string]$_.Path } })
            })
    }

    # The guard of a test that deletes: it stops, with nothing deleted, when the detection names anything but an object of this run.
    function Assert-OnlyOwnItem {
        param([object[]]$Item, [Parameter(Mandatory)][string]$Prefix)
        $arrOther = @($Item | Where-Object { ([string]$_.Path) -notlike ('*\{0}*' -f $Prefix) })
        if ($arrOther.Count -gt 0) {
            throw ('Stopped before any delete: the detection names {0} item(s) that this test did not make: {1}' -f $arrOther.Count, (@($arrOther | ForEach-Object { $_.Path }) -join '; '))
        }
    }

    # The remove of leftovers: the profiles, the local accounts, the registrations and the folders with the prefix (and, with a number of
    # hours, only the ones that are older). The set to remove is read once, before the first delete, because a delete changes what the
    # age test sees. Then a check that none of the set is left.
    function Remove-AuditObject {
        param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$Prefix, [int]$OlderThanHours = 0)
        Invoke-OnComputer -ComputerName $ComputerName -ArgumentList $Prefix, $OlderThanHours -Script {
            param([string]$Prefix, [int]$OlderThanHours)
            $strList = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
            $strRoot = [Environment]::ExpandEnvironmentVariables([string](Get-ItemPropertyValue -LiteralPath $strList -Name 'ProfilesDirectory')).TrimEnd('\')
            $dtCutoff = (Get-Date).AddHours(-$OlderThanHours)
            $strLike = '{0}%' -f $Prefix
            $funcIsOld = {
                param([string]$Name)
                if ($OlderThanHours -eq 0) { return $true }
                $strPath = Join-Path -Path $strRoot -ChildPath $Name
                (Test-Path -LiteralPath $strPath) -and ((Get-Item -LiteralPath $strPath -Force).CreationTime -lt $dtCutoff)
            }

            # The fixed set, read before any delete.
            $arrProfile = @(Get-CimInstance -ClassName Win32_UserProfile | Where-Object { ([string]$_.LocalPath) -like ('{0}\{1}*' -f $strRoot, $Prefix) -and (& $funcIsOld ([System.IO.Path]::GetFileName([string]$_.LocalPath))) } |
                    ForEach-Object { [pscustomobject]@{ Sid = [string]$_.SID; Leaf = [System.IO.Path]::GetFileName([string]$_.LocalPath) } })
            $arrUser = @(Get-CimInstance -ClassName Win32_UserAccount -Filter ("LocalAccount=True AND Name LIKE '{0}'" -f $strLike) | Where-Object { & $funcIsOld ([string]$_.Name) } | ForEach-Object { [string]$_.Name })
            $arrFolder = @(Get-ChildItem -LiteralPath $strRoot -Directory -Force | Where-Object { $_.Name -like ('{0}*' -f $Prefix) -and (& $funcIsOld $_.Name) } | ForEach-Object { $_.FullName })
            $arrKey = @(Get-ChildItem -LiteralPath $strList | Where-Object { ([string](Get-ItemProperty -LiteralPath $_.PSPath -Name 'ProfileImagePath' -ErrorAction SilentlyContinue).ProfileImagePath) -like ('{0}\{1}*' -f $strRoot, $Prefix) } |
                    ForEach-Object { $_.PSChildName })

            # The error stream of net.exe must not end this block (Windows PowerShell 5.1 turns it into an error when the preference is Stop).
            $strSavedPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                foreach ($objProfile in $arrProfile) {
                    Get-CimInstance -ClassName Win32_UserProfile -Filter ("SID = '{0}'" -f $objProfile.Sid) | Remove-CimInstance -ErrorAction SilentlyContinue
                }
                foreach ($strUser in $arrUser) { & net.exe user $strUser /delete 2>&1 | Out-Null }
                foreach ($strFolder in $arrFolder) { Remove-Item -LiteralPath $strFolder -Recurse -Force -ErrorAction SilentlyContinue }
            } finally {
                $ErrorActionPreference = $strSavedPreference
            }

            # The check: nothing of the fixed set is left, and no profile service entry or registration with the prefix is left either.
            $arrLeft = @()
            $arrLeft += @($arrFolder | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { 'folder {0}' -f $_ })
            $arrLeft += @($arrUser | Where-Object { @(Get-CimInstance -ClassName Win32_UserAccount -Filter ("LocalAccount=True AND Name = '{0}'" -f $_)).Count -gt 0 } | ForEach-Object { 'account {0}' -f $_ })
            $arrFixedSid = @($arrProfile | ForEach-Object { $_.Sid }) + $arrKey
            $arrLeft += @(Get-CimInstance -ClassName Win32_UserProfile | Where-Object { $arrFixedSid -contains [string]$_.SID } | ForEach-Object { 'profile {0}' -f $_.SID })
            $arrLeft += @($arrKey | Where-Object { Test-Path -LiteralPath (Join-Path -Path $strList -ChildPath $_) } | ForEach-Object { 'registration {0}' -f $_ })
            if ($arrLeft.Count -gt 0) { throw ('The cleanup left {0} object(s): {1}' -f $arrLeft.Count, ($arrLeft -join '; ')) }
        }
    }

    # The count of failed Kerberos requests (event 4768) for one account name, read from the Security log of the domain controller.
    # A name that is not in the domain gives one such event for each logon attempt that is sent for it.
    # Only the answer "no event matches" counts as zero. Any other read error (access, log, network) ends the test with that error.
    $script:CountFailedLogon = {
        param([string]$User, [datetime]$Since)
        try {
            $arrEvent = @(Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4768; StartTime = $Since } -ErrorAction Stop)
        } catch {
            if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }
            throw
        }
        @($arrEvent | Where-Object { [string]$_.Properties[0].Value -eq $User }).Count
    }
    # The start time of a count is read from the clock of the domain controller, minus a margin, so that a difference of the clocks
    # does not hide an event. The account names are new for each run, so an earlier event cannot match.
    $script:GetDcStart = {
        Invoke-OnComputer -ComputerName $env:CH_LAB_DC -Script { (Get-Date).AddSeconds(-30) }
    }

    $script:FolderComputer = [System.Collections.Generic.List[string]]::new()
    # Leftovers of a killed run: folders with the prefix that are older than one hour, on each computer that this file writes to.
    if ($env:CH_LAB_ALLOW_WRITE -eq '1') {
        Remove-AuditObject -ComputerName '.' -Prefix 'CHAUDIT-' -OlderThanHours 1
        if ($script:RemoteName.Count -gt 0) { Remove-AuditObject -ComputerName $script:RemoteName[0] -Prefix 'CHAUDIT-' -OlderThanHours 1 }
    }
}

AfterAll {
    try {
        # Each computer is cleaned on its own. A failure on one computer does not stop the next. The errors are thrown once, after the loop.
        $arrError = [System.Collections.Generic.List[string]]::new()
        foreach ($strComputer in @($script:FolderComputer | Select-Object -Unique)) {
            try { Remove-AuditObject -ComputerName $strComputer -Prefix $script:Prefix } catch { $arrError.Add(('{0}: {1}' -f $strComputer, $_.Exception.Message)) }
        }
        if ($arrError.Count -gt 0) { throw ('The cleanup failed: {0}' -f ($arrError -join ' | ')) }
    } finally {
        if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Scan a second computer over WinRM (F02)' -Skip:([bool]$script:SkipRemote) {
    It 'scans the second computer and a name that does not answer, and the rows match what the computer holds' {
        $strRemote = $script:RemoteName[0]
        # The test needs a second computer. A first name that is this computer would compare the scan with itself.
        $boolLocal = (($strRemote -split '\.')[0] -ieq $env:COMPUTERNAME) -or (@('.', 'localhost', '127.0.0.1', '::1') -contains $strRemote)
        if (-not $boolLocal) { try { $boolLocal = (([System.Net.Dns]::GetHostEntry($strRemote).HostName -split '\.')[0] -ieq $env:COMPUTERNAME) } catch { $boolLocal = $false } }
        if ($boolLocal) {
            Set-ItResult -Skipped -Because ('The first name of CH_LAB_REMOTE ({0}) is this computer. Name a second computer first.' -f $strRemote)
            return
        }
        $strOffline = '{0}offline.invalid' -f $script:Prefix.ToLowerInvariant()
        $strList = Join-Path -Path $script:Work -ChildPath 'f02-list.txt'
        [System.IO.File]::WriteAllLines($strList, @($strRemote, $strOffline))
        $strReport = Join-Path -Path $script:Work -ChildPath 'f02'
        $strCommand = '$objCredential = Import-Clixml -LiteralPath {0}; & {1} -ComputerListPath {2} -Credential $objCredential -Check ConfigMgrClient,ClientServices,DiskSpace -ReportPath {3} -ReportFormat Json -ThrottleLimit 4' -f
            (ConvertTo-QuotedText $env:CH_LAB_CREDENTIAL_PATH), (ConvertTo-QuotedText $script:ScriptPath), (ConvertTo-QuotedText $strList), (ConvertTo-QuotedText $strReport)
        $objRun = Invoke-ChildCommand -Command $strCommand
        $objRun.ExitCode | Should -Be 4 -Because $objRun.Output
        $arrRow = Read-ReportRow -Folder $strReport

        # What the second computer holds, read with commands that the product does not use.
        $objTruth = Invoke-OnComputer -ComputerName $strRemote -Script {
            $objClient = Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction SilentlyContinue
            $arrService = @('BITS', 'winmgmt', 'RpcSs', 'LanmanServer' | ForEach-Object { Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f $_) })
            [pscustomobject]@{
                Name = $env:COMPUTERNAME
                ClientVersion = $(if ($objClient) { [string]$objClient.ClientVersion } else { '' })
                FreeGB = [math]::Round((Get-PSDrive -Name 'C').Free / 1GB, 1)
                # The state of BITS and winmgmt changes by itself (start on demand), so only the name and the start mode are compared for them.
                Service = @($arrService | ForEach-Object {
                        $strMode = $(if ($_.StartMode -eq 'Auto') { 'Automatic' } else { [string]$_.StartMode })
                        if ($_.Name -in @('BITS', 'winmgmt')) { '{0} {1}' -f $_.Name, $strMode } else { '{0} {1} {2}' -f $_.Name, $strMode, $_.State }
                    })
            }
        }
        $arrRemoteRow = @($arrRow | Where-Object { $_.ComputerName -eq $strRemote })
        $arrRemoteRow.Count | Should -Be 3 -Because 'one row for each of the three checks on the computer that answered'
        @($arrRemoteRow | ForEach-Object { $_.CheckId } | Sort-Object) | Should -Be @('ClientServices', 'ConfigMgrClient', 'DiskSpace')
        foreach ($objRow in $arrRemoteRow) { $objRow.Mode | Should -Be 'Check' }
        $objClientRow = $arrRemoteRow | Where-Object { $_.CheckId -eq 'ConfigMgrClient' }
        $objTruth.ClientVersion | Should -Not -BeNullOrEmpty -Because 'the second computer must have a ConfigMgr client for this test'
        $objClientRow.Finding | Should -Match ([regex]::Escape($objTruth.ClientVersion)) -Because 'the version in the row is the version of the second computer'
        $objServiceRow = $arrRemoteRow | Where-Object { $_.CheckId -eq 'ClientServices' }
        foreach ($strService in $objTruth.Service) {
            if ($strService -match '^(BITS|winmgmt|RpcSs|LanmanServer) ') { $objServiceRow.Finding | Should -Match ([regex]::Escape($strService)) }
        }
        $objDiskRow = $arrRemoteRow | Where-Object { $_.CheckId -eq 'DiskSpace' }
        $objFree = [regex]::Match([string]$objDiskRow.Finding, '^C: (?:has )?(\d+(\.\d+)?) GB free')
        $objFree.Success | Should -BeTrue -Because ('the finding is "{0}"' -f $objDiskRow.Finding)
        [double]::Parse($objFree.Groups[1].Value, [cultureinfo]::InvariantCulture) | Should -BeGreaterThan ($objTruth.FreeGB - 5)
        [double]::Parse($objFree.Groups[1].Value, [cultureinfo]::InvariantCulture) | Should -BeLessThan ($objTruth.FreeGB + 5)
        $objOfflineRow = @($arrRow | Where-Object { $_.ComputerName -eq $strOffline })
        $objOfflineRow.Count | Should -Be 1 -Because 'a name that does not answer has one Connection row and no check row'
        $objOfflineRow[0].CheckId | Should -Be 'Connection'
        $objOfflineRow[0].Status | Should -Be 'Unreachable'
        $objOfflineRow[0].ExitCode | Should -Be 4
    }
}

Describe 'Alternate credential guard (F12)' {
    It 'accepts a correct credential on the first computer that answers, and tries no other' -Skip:([bool]$script:SkipRemote) {
        InModuleScope ClientHealth { Clear-ClientHealthCredentialState }
        $strOffline = '{0}offline.invalid' -f $script:Prefix.ToLowerInvariant()
        $objGate = InModuleScope ClientHealth -Parameters @{ Name = @($strOffline, $script:RemoteName[0]); Cred = $script:Credential } { Test-ClientHealthCredential -ComputerName $Name -Credential $Cred }
        $objGate.Status | Should -Be 'Accepted'
        $objGate.ComputerName | Should -Be $script:RemoteName[0]
        $objGate.Reason | Should -BeNullOrEmpty
    }

    It 'stops a command line scan at the refusal of a credential and sends it to no other computer' -Skip:([bool]$script:SkipGuard) {
        $arrName = @($script:RemoteName | Select-Object -First 2)
        # An account name that is in no domain, so that no account can lock. The password is random.
        $strAccount = '{0}nouser' -f $script:Prefix
        $dtStart = [datetime](& $script:GetDcStart)
        $strReport = Join-Path -Path $script:Work -ChildPath 'f12-door'
        $strCommand = '$objBad = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList {0}, (ConvertTo-SecureString -String {1} -AsPlainText -Force); & {2} -ComputerName {3},{4} -Credential $objBad -Check DiskSpace -ReportPath {5} -ReportFormat Json' -f
            (ConvertTo-QuotedText ('{0}\{1}' -f $env:USERDOMAIN, $strAccount)), (ConvertTo-QuotedText ([guid]::NewGuid().ToString('N'))), (ConvertTo-QuotedText $script:ScriptPath), (ConvertTo-QuotedText $arrName[0]), (ConvertTo-QuotedText $arrName[1]), (ConvertTo-QuotedText $strReport)
        $objRun = Invoke-ChildCommand -Command $strCommand
        $arrRow = @(Read-ReportRow -Folder $strReport)
        $intAttempt = [int](Invoke-OnComputer -ComputerName $env:CH_LAB_DC -Script $script:CountFailedLogon -ArgumentList $strAccount, $dtStart)

        $objRun.ExitCode | Should -Be 2 -Because $objRun.Output
        $arrRow.Count | Should -Be 2 -Because 'one Connection row for each computer'
        @($arrRow | Where-Object { $_.CheckId -ne 'Connection' }).Count | Should -Be 0 -Because 'no check ran on a computer that was not reached'
        @($arrRow | Where-Object { $_.Status -eq 'Error' }).Count | Should -Be 1 -Because 'the computer that refused the credential'
        @($arrRow | Where-Object { $_.Status -eq 'NotRun' }).Count | Should -Be 1 -Because 'the other computer was not tried'
        $intAttempt | Should -Be 1 -Because 'the domain controller saw one logon attempt for the account name: the scan stopped at the first refusal'
    }

    It 'does not send a refused credential to a computer again in the next scan' -Skip:([bool]$script:SkipGuard) {
        InModuleScope ClientHealth { Clear-ClientHealthCredentialState }
        $arrName = @($script:RemoteName | Select-Object -First 2)
        $strAccount = '{0}nouser2' -f $script:Prefix
        $secBad = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
        $objBad = New-Object -TypeName 'System.Management.Automation.PSCredential' -ArgumentList ('{0}\{1}' -f $env:USERDOMAIN, $strAccount), $secBad
        $dtStart = [datetime](& $script:GetDcStart)
        $arrCheck = @(Get-ClientHealthCheck -Id 'DiskSpace')
        $arrFirst = @(Invoke-ClientHealthScan -ComputerName $arrName -Check $arrCheck -Credential $objBad)
        $intAfterFirst = [int](Invoke-OnComputer -ComputerName $env:CH_LAB_DC -Script $script:CountFailedLogon -ArgumentList $strAccount, $dtStart)
        $arrSecond = @(Invoke-ClientHealthScan -ComputerName $arrName -Check $arrCheck -Credential $objBad)
        $intAfterSecond = [int](Invoke-OnComputer -ComputerName $env:CH_LAB_DC -Script $script:CountFailedLogon -ArgumentList $strAccount, $dtStart)
        $arrThird = @(Invoke-ClientHealthScan -ComputerName $arrName -Check $arrCheck -Credential $objBad)
        $intAfterThird = [int](Invoke-OnComputer -ComputerName $env:CH_LAB_DC -Script $script:CountFailedLogon -ArgumentList $strAccount, $dtStart)

        $arrFirst.Count | Should -Be 2
        $intAfterFirst | Should -Be 1 -Because 'the first scan stops at the first refusal'
        # The second scan skips the computer that refused, and tries the other one, which no attempt has reached.
        $objSkipped = @($arrSecond | Where-Object { $_.ComputerName -eq $arrName[0] })
        $objSkipped.Count | Should -Be 1
        $objSkipped[0].Status | Should -Be 'NotRun'
        $objSkipped[0].Finding | Should -Match 'refused the alternate credential earlier'
        $intAfterSecond | Should -Be 2 -Because 'the second scan sends the credential to the computer that has not refused it yet, and to no other'
        # After that every computer has refused the credential, so the third scan sends it nowhere.
        $arrThird.Count | Should -Be 2
        foreach ($objRow in $arrThird) {
            $objRow.Status | Should -Be 'NotRun'
            $objRow.Finding | Should -Match 'refused the alternate credential earlier'
        }
        $intAfterThird | Should -Be 2 -Because 'the third scan sends the refused credential to no computer'
        InModuleScope ClientHealth { Clear-ClientHealthCredentialState }
    }
}

Describe 'Repair from the command line with -Repair, -RepairCheck and -WhatIf (F05)' -Skip:([bool]$script:SkipRemoteWrite) {
    It 'dry runs and then repairs an old orphan profile folder on the second computer, and no other folder' {
        $strRemote = $script:RemoteName[0]
        $script:FolderComputer.Add($strRemote)
        $strOld = '{0}f05-old' -f $script:Prefix
        $strOther = '{0}f05-other' -f $script:Prefix
        $strYoung = '{0}f05-young' -f $script:Prefix
        $strPlain = '{0}f05-plain' -f $script:Prefix
        [void](New-ProfileFolder -ComputerName $strRemote -Name $strOld -AgeDays 400)
        [void](New-ProfileFolder -ComputerName $strRemote -Name $strOther -AgeDays 400)
        [void](New-ProfileFolder -ComputerName $strRemote -Name $strYoung -AgeDays 0)
        [void](New-ProfileFolder -ComputerName $strRemote -Name $strPlain -AgeDays 400 -NoHive)

        # The guard: the filter finds this one folder and nothing else on the computer.
        $arrItem = @(Get-CleanupItem -ComputerName $strRemote -Include $strOld -Kind 'OrphanFolder')
        Assert-OnlyOwnItem -Item $arrItem -Prefix $script:Prefix
        $arrItem.Count | Should -Be 1 -Because 'the filter names the old folder only'

        $funcRun = {
            param([string]$Tag, [bool]$WhatIf)
            $strReport = Join-Path -Path $script:Work -ChildPath $Tag
            $strParameter = '@{{ UserProfile = @{{ Days = 30; IncludeAccounts = {0}; Scope = ''OrphanFolder'' }} }}' -f (ConvertTo-QuotedText $strOld)
            $strCommand = '$objCredential = Import-Clixml -LiteralPath {0}; & {1} -ComputerName {2} -Credential $objCredential -Check UserProfile -Repair -RepairCheck UserProfile -CheckParameter {3} -ReportPath {4} -ReportFormat Json{5}' -f
                (ConvertTo-QuotedText $env:CH_LAB_CREDENTIAL_PATH), (ConvertTo-QuotedText $script:ScriptPath), (ConvertTo-QuotedText $strRemote), $strParameter, (ConvertTo-QuotedText $strReport), $(if ($WhatIf) { ' -WhatIf' } else { '' })
            $objRun = Invoke-ChildCommand -Command $strCommand
            [pscustomobject]@{ Run = $objRun; Row = @(Read-ReportRow -Folder $strReport) }
        }

        # The dry run: rows with Mode WhatIf, and every folder is still there.
        $objDry = & $funcRun 'f05-dry' $true
        $arrName = @(Get-ProfileFolderName -ComputerName $strRemote -Prefix $script:Prefix)
        $arrName | Should -Contain $strOld -Because ('a dry run removes nothing. ' + $objDry.Run.Output)
        $arrName.Count | Should -Be 4
        $arrDryRow = @($objDry.Row | Where-Object { $_.Mode -eq 'WhatIf' })
        $arrDryRow.Count | Should -Be 1 -Because 'one dry run row for the one check'
        $arrDryRow[0].CheckId | Should -Be 'UserProfile'
        $arrDryRow[0].Finding | Should -Match 'Found 1, removed 0, failed 0'
        @($objDry.Row | Where-Object { $_.Mode -eq 'Repair' }).Count | Should -Be 0

        # The repair: the old folder is gone, the other three stay, and the check after the repair is clean.
        $objRepair = & $funcRun 'f05-run' $false
        $arrName = @(Get-ProfileFolderName -ComputerName $strRemote -Prefix $script:Prefix)
        $arrName | Should -Not -Contain $strOld -Because ('the repair removes the old folder. ' + $objRepair.Run.Output)
        @($arrName | Sort-Object) | Should -Be @(@($strOther, $strPlain, $strYoung) | Sort-Object) -Because 'the repair touches the folders of the filter only'
        $arrRepairRow = @($objRepair.Row | Where-Object { $_.Mode -eq 'Repair' })
        $arrRepairRow.Count | Should -Be 1
        $arrRepairRow[0].Status | Should -Be 'Repaired'
        $arrRepairRow[0].Finding | Should -Match 'Found 1, removed 1, failed 0'
        $objAfter = @($objRepair.Row | Where-Object { $_.Mode -eq 'Check' } | Select-Object -Last 1)
        $objAfter.Count | Should -Be 1
        $objRepair.Run.ExitCode | Should -Be 0 -Because $objRepair.Run.Output
    }
}

Describe 'Remove old user profiles and profile leftovers (F10)' -Skip:([bool]$script:SkipLocalWrite) {
    It 'removes an old profile of a local account and old orphan profile folders with the shipped cleanup script, and keeps every other profile and folder' {
        $script:FolderComputer.Add('.')
        $strOld = '{0}f10-old' -f $script:Prefix
        $strOldB = '{0}f10-oldb' -f $script:Prefix
        $strYoung = '{0}f10-young' -f $script:Prefix
        $strPlain = '{0}f10-plain' -f $script:Prefix
        $strOther = '{0}f10-other' -f $script:Prefix
        [void](New-ProfileFolder -ComputerName '.' -Name $strOld -AgeDays 400)
        [void](New-ProfileFolder -ComputerName '.' -Name $strOldB -AgeDays 200)
        [void](New-ProfileFolder -ComputerName '.' -Name $strYoung -AgeDays 0)
        [void](New-ProfileFolder -ComputerName '.' -Name $strPlain -AgeDays 400 -NoHive)
        [void](New-ProfileFolder -ComputerName '.' -Name $strOther -AgeDays 400)
        # Two real profiles of local accounts: one not used for 200 days, one used now. An account name has 20 characters at most.
        $strAccountOld = '{0}u' -f $script:Prefix
        $strAccountNew = '{0}v' -f $script:Prefix
        $objProfileOld = New-LocalProfile -Name $strAccountOld -AgeDays 200
        $objProfileNew = New-LocalProfile -Name $strAccountNew -AgeDays 0
        $strLog = Join-Path -Path $script:Work -ChildPath 'f10.log'
        $strFilter = '@({0}, {1})' -f (ConvertTo-QuotedText ('{0}f10-old*' -f $script:Prefix)), (ConvertTo-QuotedText $strAccountOld)

        # The guard: the detection of the script with this filter names the two old folders and the old profile, and nothing else.
        $strDetect = '& {0} -Days 30 -IncludeAccounts {1} -DetectOnly -LogPath {2}' -f (ConvertTo-QuotedText $script:CleanupPath), $strFilter, (ConvertTo-QuotedText $strLog)
        $objDetect = Invoke-ChildCommand -Command $strDetect
        $objDetect.ExitCode | Should -Be 0 -Because $objDetect.Output
        $arrLine = @($objDetect.Output -split "`r?`n" | Where-Object { $_ -match '^(StaleProfile|OrphanFolder|OrphanRegistration|OrphanProfileGuid) \|' })
        foreach ($strLine in $arrLine) { if ($strLine -notlike ('*\{0}*' -f $script:Prefix)) { throw ('Stopped before any delete: the detection names {0}' -f $strLine) } }
        $arrLine.Count | Should -Be 3 -Because 'the filter names the two old folders and the old profile'

        $strRun = '& {0} -Days 30 -IncludeAccounts {1} -LogPath {2}' -f (ConvertTo-QuotedText $script:CleanupPath), $strFilter, (ConvertTo-QuotedText $strLog)
        $objRun = Invoke-ChildCommand -Command $strRun
        $objRun.ExitCode | Should -Be 0 -Because $objRun.Output
        $objRun.Output | Should -Match 'Found 3, removed 3, failed 0\.'

        # What the computer holds now, read with the profile service and the registry, not with the script.
        @(Get-CimInstance -ClassName Win32_UserProfile -Filter ("SID = '{0}'" -f $objProfileOld.Sid)).Count | Should -Be 0 -Because 'the profile service has no profile for the old account'
        Test-Path -LiteralPath $objProfileOld.Path | Should -BeFalse -Because 'the folder of the old profile is gone'
        Test-Path -LiteralPath ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\{0}' -f $objProfileOld.Sid) | Should -BeFalse -Because 'the registration of the old profile is gone'
        @(Get-CimInstance -ClassName Win32_UserProfile -Filter ("SID = '{0}'" -f $objProfileNew.Sid)).Count | Should -Be 1 -Because 'the profile that was used now stays'
        Test-Path -LiteralPath $objProfileNew.Path | Should -BeTrue
        $arrLeft = @(Get-ProfileFolderName -ComputerName '.' -Prefix ('{0}f10-' -f $script:Prefix) | Sort-Object)
        $arrLeft | Should -Be @(@($strOther, $strPlain, $strYoung) | Sort-Object) -Because 'the old folders are gone, and the young folder, the folder with no hive and the folder outside the filter stay'
        (Get-Content -LiteralPath $strLog -Raw) | Should -Match 'Done: found 3, removed 3, failed 0'
    }
}

Describe 'Repair or install the ConfigMgr client (F07)' -Skip:([bool]$script:SkipSetup) {
    It 'builds the ccmsetup command of a dry run from the real file, the assigned site and the management point, and starts nothing' {
        $strSource = [string]$env:CH_LAB_INSTALL_SOURCE
        if ([string]::IsNullOrWhiteSpace($strSource)) {
            $strSource = Join-Path -Path ([string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\SMS\Setup' -Name 'Installation Directory').'Installation Directory') -ChildPath 'Client'
        }
        $strStage = Join-Path -Path $script:Work -ChildPath 'f07-stage'
        [void](New-Item -ItemType Directory -Path $strStage -Force)
        Copy-Item -LiteralPath (Join-Path -Path $strSource -ChildPath 'ccmsetup.exe') -Destination (Join-Path -Path $strStage -ChildPath 'ccmsetup.exe')
        $strManagementPoint = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Authority' -ErrorAction Stop | Select-Object -First 1).CurrentManagementPoint
        $strManagementPoint | Should -Not -BeNullOrEmpty -Because 'the client of this computer names its management point'
        $strSite = [string](Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'GetAssignedSite').sSiteCode
        $objServiceBefore = Get-CimInstance -ClassName Win32_Service -Filter "Name='CcmExec'"
        $objProcessBefore = Get-Process -Id $objServiceBefore.ProcessId -ErrorAction SilentlyContinue
        $strSetupPath = Join-Path -Path $script:Root -ChildPath 'Scripts\ClientSetup.ps1'
        # The snapshot before the first dry run. A ccmsetup process that already runs is allowed: the dry runs must not add one.
        $arrSetupBefore = @(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue | ForEach-Object { '{0}|{1}' -f $_.Id, $_.StartTime.ToString('o') } | Sort-Object)

        $funcDryRun = {
            param([string]$StageFolder)
            $strResult = Join-Path -Path $script:Work -ChildPath ('f07-{0}.json' -f [guid]::NewGuid().ToString('N'))
            $strCommand = '. {0}; $hashSetting = @{{ WhatIf = $true; StagedInstallSource = {1}; ManagementPoint = {2}; InstallSource = ''''; WantedSiteCode = '''' }}; Install-ChClient -Settings $hashSetting | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath {3} -Encoding UTF8' -f
                (ConvertTo-QuotedText $strSetupPath), (ConvertTo-QuotedText $StageFolder), (ConvertTo-QuotedText $strManagementPoint), (ConvertTo-QuotedText $strResult)
            $objRun = Invoke-ChildCommand -Command $strCommand
            if (-not (Test-Path -LiteralPath $strResult)) { throw ('The dry run wrote no result. ' + $objRun.Output) }
            Get-Content -LiteralPath $strResult -Raw | ConvertFrom-Json
        }

        # The real, signed file.
        $objGood = & $funcDryRun $strStage
        $objGood.Status | Should -Be 'Issue'
        $objGood.Message | Should -BeLike ('What if: run ccmsetup.exe /mp:{0} *' -f $strManagementPoint)
        $objGood.Message | Should -Match ('SMSSITECODE={0}\b' -f $strSite) -Because 'the site of the client is the site of the new installation'

        # The same file with one byte changed: the signature is no longer valid, so ccmsetup must not run.
        $strBad = Join-Path -Path $script:Work -ChildPath 'f07-bad'
        [void](New-Item -ItemType Directory -Path $strBad -Force)
        $arrByte = [System.IO.File]::ReadAllBytes((Join-Path -Path $strStage -ChildPath 'ccmsetup.exe'))
        $intAt = [int]($arrByte.Length / 3)
        $arrByte[$intAt] = [byte](($arrByte[$intAt] + 1) % 256)
        [System.IO.File]::WriteAllBytes((Join-Path -Path $strBad -ChildPath 'ccmsetup.exe'), $arrByte)
        $objBad = & $funcDryRun $strBad
        $objBad.Status | Should -Be 'Issue'
        $objBad.Message | Should -BeLike 'What if: ccmsetup.exe does not run. Reason: The signature of ccmsetup.exe is *'
        $objBad.Message | Should -Not -Match 'run ccmsetup.exe /mp'

        # The computer is unchanged against the snapshot: the same ccmsetup processes (none added), the client service has the same process.
        $arrSetupAfter = @(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue | ForEach-Object { '{0}|{1}' -f $_.Id, $_.StartTime.ToString('o') } | Sort-Object)
        $arrSetupAfter | Should -Be $arrSetupBefore -Because 'the dry runs start no ccmsetup process'
        $objServiceAfter = Get-CimInstance -ClassName Win32_Service -Filter "Name='CcmExec'"
        $objServiceAfter.ProcessId | Should -Be $objServiceBefore.ProcessId
        $objServiceAfter.State | Should -Be $objServiceBefore.State
        if ($objProcessBefore) { (Get-Process -Id $objServiceAfter.ProcessId).StartTime | Should -Be $objProcessBefore.StartTime }
    }
}
