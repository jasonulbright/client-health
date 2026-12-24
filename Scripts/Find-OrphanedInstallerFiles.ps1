<#
.SYNOPSIS
    Finds .msi and .msp files in %windir%\Installer that no installed product or MSP package uses,
    and moves them out on request. It never deletes a file.

.DESCRIPTION
    Windows Installer keeps a copy of each installed package (.msi) and patch (.msp) in
    %windir%\Installer. Repair, patching and uninstall need these copies. Files that no
    product or MSP package uses only take disk space.

    The script makes the list of files in use from two sources and uses both:
        - The Windows Installer API (WindowsInstaller.Installer COM object): ProductsEx for
          all users and contexts, and PatchesEx for each product, with their LocalPackage
          property.
        - The registry: LocalPackage under
          HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\*\Products and
          \Patches.
    A file in neither list is an orphan. The script reads only .msi and .msp files directly
    in %windir%\Installer, not the subfolders.

    The script also reports packages that are in use but missing. A missing package stops
    repair, patching and uninstall of that product. Use the MSI repair kit for those.

    Safety rules:
        - Report-only by default. -MoveTo moves the orphans to a folder that you give and
          writes a manifest (CSV) there. -RestoreFrom moves them back.
        - A move folder is open only to Administrators and SYSTEM. The script sets this access list every time it
          creates or reuses the folder. It refuses a folder that is a reparse point (a junction or a link), that an
          account other than SYSTEM, Administrators or TrustedInstaller owns, or that other accounts can write.
        - A restore reads only a manifest folder that passes the same owner and link tests.
        - A restore moves only files from the folder of the manifest to .msi and .msp files
          directly in %windir%\Installer.
        - No move while an installation runs (the Global\_MSIExecute mutex, or the
          Installer\InProgress key).
        - No move when the API returns no products but the registry has some, or the API
          fails.
        - Files newer than -MinimumAgeDays are not orphans.

    With no -ComputerName, the script runs on this computer (ConfigMgr script, package or
    task sequence step under SYSTEM). With -ComputerName, it runs through PowerShell
    remoting (WinRM). -MoveTo and -RestoreFrom are paths on the target.

    Exit codes:
        0  No orphan and no missing package, or all orphans were moved (or restored).
        1  Orphans or missing packages were found and not changed.
        2  A move or restore failed, or an error stopped the script.
        3  Not run: no administrator rights, an installation is in progress, the in-use list
           is not reliable, or the restore manifest was not found.
        4  A remote computer did not answer (WinRM).

.PARAMETER ComputerName
    Computers to check: a short name, NetBIOS name, FQDN or IP address. Accepts pipeline
    input. With no value, the script runs on this computer.

.PARAMETER Credential
    Credential for the remote connection.

.PARAMETER ThrottleLimit
    Most remote computers at the same time. Default: 32.

.PARAMETER MinimumAgeDays
    Files changed in the last number of days are not orphans. Default: 7.

.PARAMETER MoveTo
    Folder on the target for the orphans, for example D:\InstallerOrphans or
    %windir%\Logs\WindowsRepair\InstallerOrphans. Environment variables are expanded on the target. It must not be
    in %windir%\Installer.

.PARAMETER RestoreFrom
    A folder used with -MoveTo, or its manifest CSV. Moves the files back to
    %windir%\Installer.

.PARAMETER LogPath
    Log file on each target. Default: %windir%\CCM\Logs\FindOrphanedInstallerFiles.log when
    that folder exists, else %windir%\Logs\WindowsRepair\FindOrphanedInstallerFiles.log.

.EXAMPLE
    .\Find-OrphanedInstallerFiles.ps1 | Select-Object -ExpandProperty Orphans | Format-Table Name, SizeMB, Subject

    Lists the orphans on this computer.

.EXAMPLE
    .\Find-OrphanedInstallerFiles.ps1 -ComputerName TS01 -MoveTo 'D:\InstallerOrphans'

    Moves the orphans on TS01 to D:\InstallerOrphans.

.NOTES
    Version: 1.0.20261214.0
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [Parameter(ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
    [Alias('CN', 'DNSHostName', 'HostName')]
    [string[]]$ComputerName,

    [System.Management.Automation.PSCredential]$Credential,

    [ValidateRange(1, 1024)]
    [int]$ThrottleLimit = 32,

    [ValidateRange(0, 3650)]
    [int]$MinimumAgeDays = 7,

    [string]$MoveTo,

    [string]$RestoreFrom,

    [string]$LogPath
)

begin {
    $listComputer = New-Object -TypeName 'System.Collections.Generic.List[string]'

    function New-RepairFailure {
        param (
            [string]$Name,
            [string]$Status,
            [int]$ExitCode,
            [string]$Message
        )
        [pscustomobject][ordered]@{
            ComputerName = $Name
            Status = $Status
            ExitCode = $ExitCode
            Message = $Message
        }
    }

    function Get-RepairExitCode {
        # Order of severity for a run on more than one computer: the worst code wins.
        param ([int[]]$Code)
        $arrKnown = @(2, 4, 3, 1, 3010, 0)
        foreach ($intCode in @($Code)) {
            if ($arrKnown -notcontains $intCode) {
                return $intCode
            }
        }
        foreach ($intCode in $arrKnown) {
            if (@($Code) -contains $intCode) {
                return $intCode
            }
        }
        return 0
    }

    function Invoke-Repair64BitRelaunch {
        # A 32-bit host (for example a package program) sees the redirected System32 folder and
        # registry. Start the 64-bit Windows PowerShell with the same parameters and return its code.
        param ([System.Collections.IDictionary]$BoundParameter)
        if ((-not [Environment]::Is64BitOperatingSystem) -or [Environment]::Is64BitProcess) {
            return
        }
        if ([string]::IsNullOrEmpty($PSCommandPath)) {
            return
        }
        $hashRelaunch = @{}
        foreach ($objEntry in $BoundParameter.GetEnumerator()) {
            if ($objEntry.Value -is [System.Management.Automation.SwitchParameter]) {
                $hashRelaunch[$objEntry.Key] = $objEntry.Value.IsPresent
            } else {
                $hashRelaunch[$objEntry.Key] = $objEntry.Value
            }
        }
        $strXml = [System.Management.Automation.PSSerializer]::Serialize($hashRelaunch)
        $strCall = '$hashArg = [System.Management.Automation.PSSerializer]::Deserialize(''{0}''); $LASTEXITCODE = $null; & ''{1}'' @hashArg; if ($null -eq $LASTEXITCODE) {{ exit 2 }}; exit $LASTEXITCODE' -f $strXml.Replace("'", "''"), $PSCommandPath.Replace("'", "''")
        $strEncoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($strCall))
        $strNative = Join-Path -Path $env:windir -ChildPath 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
        & $strNative -NoProfile -ExecutionPolicy Bypass -EncodedCommand $strEncoded
        exit $LASTEXITCODE
    }

    function Invoke-RepairRemote {
        param (
            [string[]]$Name,
            [scriptblock]$ScriptBlock,
            [hashtable]$Settings,
            [System.Management.Automation.PSCredential]$Credential,
            [int]$ThrottleLimit
        )
        $objIp = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
        $listOwn = @('localhost', $env:COMPUTERNAME, $objIp.HostName)
        if (-not [string]::IsNullOrEmpty($objIp.DomainName)) {
            $listOwn += ('{0}.{1}' -f $objIp.HostName, $objIp.DomainName)
        }
        $hashSeen = @{}
        $listLocal = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $listRemote = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($strName in $Name) {
            $strKey = $strName.ToUpperInvariant()
            if ($hashSeen.ContainsKey($strKey)) {
                continue
            }
            $hashSeen[$strKey] = $true
            # An FQDN of another domain with the same short name is another computer.
            if (($strName -eq '.') -or ($listOwn -contains $strName.TrimEnd('.'))) {
                $listLocal.Add($strName)
            } else {
                $listRemote.Add($strName)
            }
        }

        # '.', 'localhost' and the own name are one computer: run the work once.
        foreach ($strName in @($listLocal | Select-Object -First 1)) {
            try {
                foreach ($objItem in @(& $ScriptBlock $Settings)) {
                    $objItem.ComputerName = $strName
                    $objItem
                }
            } catch {
                New-RepairFailure -Name $strName -Status 'Error' -ExitCode 2 -Message $_.Exception.Message
            }
        }

        if ($listRemote.Count -eq 0) {
            return
        }
        $hashInvoke = @{
            ComputerName = $listRemote.ToArray()
            ScriptBlock = $ScriptBlock
            ArgumentList = @(, $Settings)
            ThrottleLimit = $ThrottleLimit
            ErrorAction = 'SilentlyContinue'
            ErrorVariable = 'arrRemoteError'
        }
        if ($null -ne $Credential) {
            $hashInvoke['Credential'] = $Credential
        }
        $arrRemoteError = @()
        $arrOutput = @(Invoke-Command @hashInvoke)
        $hashDone = @{}
        foreach ($objItem in $arrOutput) {
            if ($null -eq $objItem.PSObject.Properties['ExitCode']) {
                continue
            }
            $strFrom = [string]$objItem.PSComputerName
            $hashDone[$strFrom.ToUpperInvariant()] = $true
            $objClean = $objItem | Select-Object -Property * -ExcludeProperty 'PSComputerName', 'RunspaceId', 'PSShowComputerName'
            $objClean.ComputerName = $strFrom
            $objClean
        }
        foreach ($strName in $listRemote) {
            if ($hashDone.ContainsKey($strName.ToUpperInvariant())) {
                continue
            }
            $strMessage = 'The computer returned no result.'
            $strStatus = 'Error'
            $intCode = 2
            foreach ($objError in @($arrRemoteError)) {
                $strTarget = ''
                if ($null -ne $objError.PSObject.Properties['OriginInfo'] -and $null -ne $objError.OriginInfo) {
                    $strTarget = [string]$objError.OriginInfo.PSComputerName
                }
                if ([string]::IsNullOrEmpty($strTarget) -and ($objError.TargetObject -is [string])) {
                    $strTarget = $objError.TargetObject
                }
                if ([string]::IsNullOrEmpty($strTarget)) {
                    $strTarget = [string]$objError.CategoryInfo.TargetName
                }
                if ($strTarget -eq $strName) {
                    $strMessage = $objError.Exception.Message
                    if ($objError.Exception -is [System.Management.Automation.Remoting.PSRemotingTransportException]) {
                        $strStatus = 'Unreachable'
                        $intCode = 4
                    }
                    break
                }
            }
            New-RepairFailure -Name $strName -Status $strStatus -ExitCode $intCode -Message $strMessage
        }
    }
}

process {
    foreach ($strName in @($ComputerName)) {
        if (-not [string]::IsNullOrWhiteSpace($strName)) {
            $listComputer.Add($strName.Trim().TrimStart('\'))
        }
    }
}

end {
    $sbWork = {
        param ([hashtable]$Settings)
        $ErrorActionPreference = 'Stop'
        $hashLog = @{
            Component = 'FindOrphanedInstallerFiles'
            Path = [string]$Settings.LogPath
        }
        if ([string]::IsNullOrEmpty($hashLog.Path)) {
            $strCcmLogs = Join-Path -Path $env:windir -ChildPath 'CCM\Logs'
            if (Test-Path -LiteralPath $strCcmLogs -PathType Container) {
                $hashLog.Path = Join-Path -Path $strCcmLogs -ChildPath ($hashLog.Component + '.log')
            } else {
                $hashLog.Path = Join-Path -Path $env:windir -ChildPath ('Logs\WindowsRepair\' + $hashLog.Component + '.log')
            }
        }

        function Write-RepairLog {
            # CMTrace format. A log that cannot be written moves to the TEMP folder once.
            param (
                [Parameter(Mandatory = $true)]
                [AllowEmptyString()]
                [string]$Message,
                [ValidateSet('Info', 'Warning', 'Error')]
                [string]$Level = 'Info'
            )
            $intType = 1
            if ($Level -eq 'Warning') {
                $intType = 2
            } elseif ($Level -eq 'Error') {
                $intType = 3
            }
            $dtmNow = Get-Date
            $objCulture = [System.Globalization.CultureInfo]::InvariantCulture
            $intBias = -1 * [int][System.TimeZoneInfo]::Local.GetUtcOffset($dtmNow).TotalMinutes
            $strBias = [string]$intBias
            if ($intBias -ge 0) {
                $strBias = '+' + $strBias
            }
            $strLine = '<![LOG[{0}]LOG]!><time="{1}{2}" date="{3}" component="{4}" context="" type="{5}" thread="{6}" file="">' -f $Message, $dtmNow.ToString('HH:mm:ss.fff', $objCulture), $strBias, $dtmNow.ToString('MM-dd-yyyy', $objCulture), $hashLog.Component, $intType, $PID
            Write-Verbose -Message $Message
            foreach ($intTry in 1..2) {
                try {
                    $strFolder = [System.IO.Path]::GetDirectoryName($hashLog.Path)
                    if (-not [System.IO.Directory]::Exists($strFolder)) {
                        [void][System.IO.Directory]::CreateDirectory($strFolder)
                    }
                    if ([System.IO.File]::Exists($hashLog.Path) -and ((New-Object -TypeName 'System.IO.FileInfo' -ArgumentList $hashLog.Path).Length -gt 2MB)) {
                        $strOld = [System.IO.Path]::ChangeExtension($hashLog.Path, '.lo_')
                        if ([System.IO.File]::Exists($strOld)) {
                            [System.IO.File]::Delete($strOld)
                        }
                        [System.IO.File]::Move($hashLog.Path, $strOld)
                    }
                    [System.IO.File]::AppendAllText($hashLog.Path, $strLine + [Environment]::NewLine, (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
                    return
                } catch {
                    $hashLog.Path = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), $hashLog.Component + '.log')
                }
            }
        }

        function Test-RepairAdmin {
            $objIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            $objPrincipal = New-Object -TypeName 'System.Security.Principal.WindowsPrincipal' -ArgumentList $objIdentity
            return $objPrincipal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        }

        function Invoke-RepairNative {
            # Runs a native command with a time limit. A command that does not end in TimeoutSeconds is stopped, and the
            # result has the exit code -1. The call operator is not used: Windows PowerShell 5.1 turns native stderr into a
            # terminating error under 'Stop', and the call operator has no time limit.
            param (
                [Parameter(Mandatory = $true)]
                [string]$FilePath,
                [string[]]$ArgumentList = @(),
                [ValidateRange(1, 86400)]
                [int]$TimeoutSeconds = 600
            )
            $listQuoted = New-Object -TypeName 'System.Collections.Generic.List[string]'
            foreach ($strArgument in $ArgumentList) {
                if (($strArgument.Length -gt 0) -and ($strArgument -notmatch '[\s"]')) {
                    $listQuoted.Add($strArgument)
                } else {
                    $listQuoted.Add('"' + (($strArgument -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"')
                }
            }
            $objStart = New-Object -TypeName 'System.Diagnostics.ProcessStartInfo'
            $objStart.FileName = $FilePath
            $objStart.Arguments = ($listQuoted -join ' ')
            $objStart.UseShellExecute = $false
            $objStart.CreateNoWindow = $true
            $objStart.RedirectStandardOutput = $true
            $objStart.RedirectStandardError = $true
            try {
                $objCode = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
                $objStart.StandardOutputEncoding = $objCode
                $objStart.StandardErrorEncoding = $objCode
            } catch {
                $null = $_
            }
            $intCode = -1
            $listLine = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $objProcess = New-Object -TypeName 'System.Diagnostics.Process'
            try {
                $objProcess.StartInfo = $objStart
                [void]$objProcess.Start()
                $taskOut = $objProcess.StandardOutput.ReadToEndAsync()
                $taskErr = $objProcess.StandardError.ReadToEndAsync()
                if ($objProcess.WaitForExit($TimeoutSeconds * 1000)) {
                    $intCode = $objProcess.ExitCode
                } else {
                    try {
                        $objProcess.Kill($true)
                    } catch {
                        # Windows PowerShell 5.1 has no Kill($true). End the child processes by id, then the process.
                        $arrTree = @($objProcess.Id)
                        for ($intTree = 0; ($intTree -lt $arrTree.Count) -and ($intTree -lt 64); $intTree++) {
                            foreach ($objChild in @(Get-CimInstance -ClassName 'Win32_Process' -Filter ('ParentProcessId = {0}' -f $arrTree[$intTree]) -ErrorAction SilentlyContinue)) {
                                $arrTree += [int]$objChild.ProcessId
                            }
                        }
                        foreach ($intChild in @($arrTree | Select-Object -Skip 1)) {
                            try { Stop-Process -Id $intChild -Force -ErrorAction Stop } catch { $null = $_ }
                        }
                        try { $objProcess.Kill() } catch { $null = $_ }
                    }
                    [void]$objProcess.WaitForExit(10000)
                    $listLine.Add(('The command did not end in {0} seconds and was stopped.' -f $TimeoutSeconds))
                }
                foreach ($objTask in @($taskOut, $taskErr)) {
                    # A child process that keeps the pipe open must not hold the script.
                    if ($objTask.Wait(10000)) {
                        foreach ($strLine in ([string]$objTask.Result -split '\r?\n')) { $listLine.Add($strLine.Replace([string][char]0, '')) }
                    }
                }
            } finally {
                $objProcess.Dispose()
            }
            [pscustomobject]@{
                ExitCode = $intCode
                Output = @($listLine | Where-Object -FilterScript { -not [string]::IsNullOrWhiteSpace($_) })
            }
        }

        function Get-ComValue {
            param (
                $Object,
                [string]$Name,
                [object[]]$Argument = $null
            )
            return [System.__ComObject].InvokeMember($Name, [System.Reflection.BindingFlags]::GetProperty, $null, $Object, $Argument)
        }

        function Test-InstallInProgress {
            $objMutex = $null
            if ([System.Threading.Mutex]::TryOpenExisting('Global\_MSIExecute', [ref]$objMutex)) {
                $objMutex.Dispose()
                return $true
            }
            return (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\InProgress')
        }

        function Get-RepairFolderSecurity {
            # What the trust test needs to know about one folder: whether it is a reparse point (a junction or a symbolic link), its
            # owner and its access rules. The identities are SIDs, so no name lookup is made.
            param (
                [Parameter(Mandatory = $true)]
                [string]$Path
            )
            $objInfo = New-Object -TypeName 'System.IO.DirectoryInfo' -ArgumentList $Path
            $objSecurity = [pscustomobject]@{ Exists = $objInfo.Exists; IsReparsePoint = $false; OwnerSid = ''; Rule = @() }
            if (-not $objInfo.Exists) {
                return $objSecurity
            }
            $objSecurity.IsReparsePoint = (([int]$objInfo.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0)
            try {
                $objAcl = Get-Acl -LiteralPath $Path -ErrorAction Stop
            } catch {
                $objSecurity | Add-Member -MemberType NoteProperty -Name 'Error' -Value ([string]$_.Exception.Message)
                return $objSecurity
            }
            $objSecurity.OwnerSid = [string]$objAcl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
            $listRule = New-Object -TypeName 'System.Collections.Generic.List[object]'
            foreach ($objRule in $objAcl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
                $listRule.Add([pscustomobject]@{
                    Sid = [string]$objRule.IdentityReference.Value
                    Rights = [int]$objRule.FileSystemRights
                    Allow = ($objRule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow)
                })
            }
            $objSecurity.Rule = $listRule.ToArray()
            return $objSecurity
        }

        function Test-RepairFolderTrust {
            # Returns the reason why a folder is not trusted, or an empty text. A trusted folder and its parents are no reparse
            # points, and their owner is SYSTEM, Administrators or TrustedInstaller. Without -SkipRights, only those principals (and
            # the Domain Admins and Enterprise Admins groups) can write in the folder. The drive root and the share root are tested
            # only when the folder is the root. The parents get no rights test with -SkipParentRights.
            param (
                [Parameter(Mandatory = $true)]
                [string]$Path,
                [switch]$SkipRights,
                [switch]$SkipParentRights
            )
            $strTrusted = '^(S-1-5-18|S-1-5-32-544|S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464|S-1-5-21-\d+-\d+-\d+-(512|519))$'
            # Write data, append data, extended attributes, delete child, attributes, delete, change permissions, take owner, and
            # the generic write and all rights.
            $intWrite = 0x500D0156
            $strFull = [System.IO.Path]::GetFullPath($Path)
            $strRoot = [System.IO.Path]::GetPathRoot($strFull).TrimEnd('\')
            $strLevel = $strFull.TrimEnd('\')
            $boolLeaf = $true
            while ($strLevel) {
                $strProbe = $strLevel
                if ($strLevel -eq $strRoot) {
                    $strProbe = $strRoot + '\'
                }
                $objSecurity = Get-RepairFolderSecurity -Path $strProbe
                if (-not $objSecurity.Exists) {
                    return ('The folder {0} does not exist.' -f $strProbe)
                }
                if ($objSecurity.PSObject.Properties['Error']) {
                    return ('The folder {0} cannot be read: {1}' -f $strProbe, $objSecurity.Error)
                }
                if ($objSecurity.IsReparsePoint) {
                    return ('The folder {0} is a reparse point (a link).' -f $strProbe)
                }
                if ($objSecurity.OwnerSid -notmatch $strTrusted) {
                    return ('The folder {0} has the owner {1}. Only SYSTEM, administrators and TrustedInstaller can own it.' -f $strProbe, $objSecurity.OwnerSid)
                }
                if ((-not $SkipRights) -and ($boolLeaf -or (-not $SkipParentRights))) {
                    foreach ($objRule in $objSecurity.Rule) {
                        if ($objRule.Allow -and (($objRule.Rights -band $intWrite) -ne 0) -and ($objRule.Sid -notmatch $strTrusted) -and ($objRule.Sid -ne 'S-1-3-0')) {
                            return ('The folder {0} gives write rights to {1}.' -f $strProbe, $objRule.Sid)
                        }
                    }
                }
                $strParent = [System.IO.Path]::GetDirectoryName($strLevel)
                if (-not $strParent) {
                    break
                }
                $strParent = $strParent.TrimEnd('\')
                if ($strParent -eq $strRoot) {
                    break
                }
                $strLevel = $strParent
                $boolLeaf = $false
            }
            return ''
        }

        function Protect-RepairFolder {
            # Sets the access list of a folder to SYSTEM and Administrators only, with no inherited rights, and sets Administrators as
            # the owner (the default owner of a computer can be the account that creates the folder).
            param (
                [Parameter(Mandatory = $true)]
                [string]$Path
            )
            for ($intTry = 1; $intTry -le 2; $intTry++) {
                $objAcl = New-Object -TypeName 'System.Security.AccessControl.DirectorySecurity'
                $objAcl.SetAccessRuleProtection($true, $false)
                foreach ($strSid in @('S-1-5-32-544', 'S-1-5-18')) {
                    $objSid = New-Object -TypeName 'System.Security.Principal.SecurityIdentifier' -ArgumentList $strSid
                    $objRule = New-Object -TypeName 'System.Security.AccessControl.FileSystemAccessRule' -ArgumentList $objSid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'
                    $objAcl.AddAccessRule($objRule)
                }
                if ($intTry -eq 1) {
                    $objAcl.SetOwner((New-Object -TypeName 'System.Security.Principal.SecurityIdentifier' -ArgumentList 'S-1-5-32-544'))
                }
                try {
                    Set-Acl -LiteralPath $Path -AclObject $objAcl -ErrorAction Stop
                    return
                } catch {
                    # The second try sets the access list only. The trust test then tests the owner.
                    if ($intTry -eq 2) { throw }
                }
            }
        }

        function ConvertTo-RepairCsvText {
            # A text cell that a spreadsheet reads as a formula gets an apostrophe in front: a text that starts with a tab, a
            # carriage return or a line feed, or with =, @, + or - after spaces. Number text such as -5, and a lone -, stay as they
            # are. A value that is not text stays as it is.
            param (
                [AllowNull()]
                [object]$Value
            )
            if ($Value -isnot [string]) {
                return $Value
            }
            $strText = [string]$Value
            if ($strText.Length -eq 0) {
                return $strText
            }
            if (@([char]9, [char]13, [char]10) -contains $strText[0]) {
                return ("'" + $strText)
            }
            $strCore = $strText.Trim([char[]](0..32))
            if ($strCore.Length -eq 0) {
                return $strText
            }
            if (@([char]'=', [char]'@') -contains $strCore[0]) {
                return ("'" + $strText)
            }
            if (@([char]'+', [char]'-') -contains $strCore[0]) {
                if (($strCore -ceq '-') -or ($strCore -match '\A[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\z')) {
                    return $strText
                }
                return ("'" + $strText)
            }
            return $strText
        }

        function ConvertTo-RepairCsvLine {
            # The CSV lines of the rows, with each text cell made safe for a spreadsheet. The first line is the header.
            param (
                [Parameter(Mandatory = $true)]
                [AllowEmptyCollection()]
                [object[]]$Row
            )
            $arrSafe = @(foreach ($objRow in $Row) {
                    $hashCell = [ordered]@{}
                    foreach ($objProperty in $objRow.PSObject.Properties) {
                        $hashCell[$objProperty.Name] = ConvertTo-RepairCsvText -Value $objProperty.Value
                    }
                    [pscustomobject]$hashCell
                })
            if ($arrSafe.Count -eq 0) {
                return
            }
            return @($arrSafe | ConvertTo-Csv -NoTypeInformation)
        }

        function Read-RepairManifest {
            # The rows of a manifest of an earlier run, with the columns of this script only. No file, or an empty file, gives no
            # row. A file that cannot be read throws, so that no file moves when the rows of the earlier run cannot be kept.
            param (
                [Parameter(Mandatory = $true)]
                [string]$Path,

                [Parameter(Mandatory = $true)]
                [string[]]$Column
            )
            if ((-not [System.IO.File]::Exists($Path)) -or ((New-Object -TypeName 'System.IO.FileInfo' -ArgumentList $Path).Length -eq 0)) {
                return
            }
            foreach ($objOld in @(Import-Csv -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop)) {
                $hashOld = [ordered]@{}
                foreach ($strColumn in $Column) {
                    $objCell = $objOld.PSObject.Properties[$strColumn]
                    $hashOld[$strColumn] = $(if ($null -ne $objCell) { [string]$objCell.Value } else { '' })
                }
                [pscustomobject]$hashOld
            }
        }

        function Write-RepairManifest {
            # Writes the lines to a new file in the folder of the manifest, then puts that file in the place of the manifest in
            # one step. A stop in the middle leaves the old manifest whole. The file is UTF-8 with a byte order mark. The token
            # is in the name of the new file, so the run that wrote it can find it.
            param (
                [Parameter(Mandatory = $true)]
                [AllowEmptyCollection()]
                [AllowEmptyString()]
                [string[]]$Line,

                [Parameter(Mandatory = $true)]
                [string]$Path,

                [ValidatePattern('\A[0-9a-f]{32}\z')]
                [string]$Token = [guid]::NewGuid().ToString('N')
            )
            if ($Line.Count -eq 0) {
                return
            }
            $strTemp = '{0}.{1}.tmp' -f $Path, $Token
            try {
                [System.IO.File]::WriteAllText($strTemp, (($Line -join "`r`n") + "`r`n"), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $true))
                if ([System.IO.File]::Exists($Path)) {
                    [System.IO.File]::Replace($strTemp, $Path, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($strTemp, $Path)
                }
                $strTemp = ''
            } finally {
                if (-not [string]::IsNullOrEmpty($strTemp)) {
                    try {
                        [System.IO.File]::Delete($strTemp)
                    } catch {
                        $null = $_
                    }
                }
            }
        }

        function Move-RepairOrphan {
            # Moves the orphans to the folder and keeps the manifest of the folder. The manifest gets a row for each file before
            # the first move, so a file that moved always has a row; a restore passes over a row whose file did not move. After
            # the moves, the rows of the files that are not in the folder leave the manifest. Stopped has a text when no file
            # moved. A lock file keeps a second run out of the folder, because each run writes the whole manifest.
            param (
                [Parameter(Mandatory = $true)]
                [AllowEmptyCollection()]
                [object[]]$Orphan,

                [Parameter(Mandatory = $true)]
                [string]$MoveTo,

                [Parameter(Mandatory = $true)]
                [string]$Manifest,

                [ValidatePattern('\A[0-9a-f]{32}\z')]
                [string]$Token = [guid]::NewGuid().ToString('N')
            )
            $objOut = [pscustomobject][ordered]@{
                Moved = 0
                Failed = 0
                Stopped = ''
            }
            $objLock = $null
            try {
                $objLock = New-Object -TypeName 'System.IO.FileStream' -ArgumentList ($Manifest + '.lock'), ([System.IO.FileMode]::OpenOrCreate), ([System.IO.FileAccess]::ReadWrite), ([System.IO.FileShare]::None), 1, ([System.IO.FileOptions]::DeleteOnClose)
            } catch {
                $objOut.Stopped = ('another run uses the folder {0}, or the folder cannot be written. {1}' -f $MoveTo, $_.Exception.Message)
                return $objOut
            }
            try {
                try {
                    # A row with no move time whose file is not in the folder is a row of a file that did not move.
                    $arrOld = @(Read-RepairManifest -Path $Manifest -Column @('OriginalPath', 'MovedPath', 'SizeMB', 'Title', 'Subject', 'Author', 'MovedAt') |
                            Where-Object -FilterScript { (-not [string]::IsNullOrEmpty($_.MovedAt)) -or ((-not [string]::IsNullOrEmpty($_.MovedPath)) -and (Test-Path -LiteralPath $_.MovedPath -PathType Leaf)) })
                } catch {
                    $objOut.Stopped = ('the manifest {0} of an earlier run cannot be read. {1}' -f $Manifest, $_.Exception.Message)
                    return $objOut
                }
                $listPlan = New-Object -TypeName 'System.Collections.Generic.List[object]'
                foreach ($objOrphan in $Orphan) {
                    $listPlan.Add([pscustomobject][ordered]@{
                            OriginalPath = $objOrphan.Path
                            MovedPath = (Join-Path -Path $MoveTo -ChildPath $objOrphan.Name)
                            SizeMB = $objOrphan.SizeMB
                            Title = $objOrphan.Title
                            Subject = $objOrphan.Subject
                            Author = $objOrphan.Author
                            MovedAt = ''
                        })
                }
                try {
                    Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row ($arrOld + $listPlan.ToArray())) -Path $Manifest -Token $Token
                } catch {
                    $objOut.Stopped = ('the manifest {0} cannot be written. {1}' -f $Manifest, $_.Exception.Message)
                    return $objOut
                }
                $listDone = New-Object -TypeName 'System.Collections.Generic.List[object]'
                foreach ($objRow in $listPlan) {
                    $boolStarted = $false
                    try {
                        if (Test-Path -LiteralPath $objRow.MovedPath) {
                            throw ('A file is already at {0}.' -f $objRow.MovedPath)
                        }
                        $boolStarted = $true
                        Move-Item -LiteralPath $objRow.OriginalPath -Destination $objRow.MovedPath -ErrorAction Stop
                        $objRow.MovedAt = (Get-Date).ToString('s')
                        $listDone.Add($objRow)
                        $objOut.Moved++
                        Write-RepairLog -Message ('Moved {0} to {1}' -f $objRow.OriginalPath, $objRow.MovedPath)
                    } catch {
                        $objOut.Failed++
                        Write-RepairLog -Level 'Error' -Message ('Move failed for {0}: {1}' -f $objRow.OriginalPath, $_.Exception.Message)
                        # A move that stops in the middle can leave the file, or a copy of it, in the folder. Its row stays.
                        if ($boolStarted -and (Test-Path -LiteralPath $objRow.MovedPath -PathType Leaf)) {
                            $listDone.Add($objRow)
                        }
                    }
                }
                try {
                    $arrKeep = @($arrOld + $listDone.ToArray())
                    if ($arrKeep.Count -eq 0) {
                        [System.IO.File]::Delete($Manifest)
                    } else {
                        Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row $arrKeep) -Path $Manifest -Token $Token
                    }
                } catch {
                    Write-RepairLog -Level 'Warning' -Message ('The manifest {0} was not written again: {1} It has a row for each file that moved, with no move time, and can have rows for files that did not move.' -f $Manifest, $_.Exception.Message)
                }
                return $objOut
            } finally {
                $objLock.Dispose()
            }
        }

        function Remove-RepairCreatedFolder {
            # Removes the folders that a run created and that hold no file, the deepest first. The lock file, and the temporary
            # file of the manifest that has the token of this run in its name, go first. A folder that holds another item stays,
            # and the log says so. No other file is removed.
            param (
                [Parameter(Mandatory = $true)]
                [AllowEmptyCollection()]
                [string[]]$Path,

                [ValidatePattern('\A([0-9a-f]{32})?\z')]
                [string]$Token = ''
            )
            for ($intAt = $Path.Count - 1; $intAt -ge 0; $intAt--) {
                $strFolder = $Path[$intAt]
                try {
                    if (-not [System.IO.Directory]::Exists($strFolder)) {
                        continue
                    }
                    $arrOwn = @('InstallerOrphans.csv.lock')
                    if (-not [string]::IsNullOrEmpty($Token)) {
                        $arrOwn += ('InstallerOrphans.csv.{0}.tmp' -f $Token)
                    }
                    foreach ($strOwn in $arrOwn) {
                        # Delete throws nothing when the file is not there.
                        [System.IO.File]::Delete((Join-Path -Path $strFolder -ChildPath $strOwn))
                    }
                    # Delete with no recursion throws when the folder holds an item.
                    [System.IO.Directory]::Delete($strFolder)
                } catch {
                    Write-RepairLog -Level 'Warning' -Message ('The folder {0} was not removed: {1}' -f $strFolder, $_.Exception.Message)
                }
            }
        }

        $strInstaller = Join-Path -Path $env:windir -ChildPath 'Installer'
        $objResult = [pscustomobject][ordered]@{
            ComputerName = $env:COMPUTERNAME
            Status = 'Clean'
            ExitCode = 0
            Message = ''
            OrphanCount = 0
            OrphanSizeMB = 0
            Orphans = @()
            MissingPackages = @()
            MovedTo = ''
            LogPath = $hashLog.Path
        }
        if (-not (Test-RepairAdmin)) {
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = 'The check needs administrator rights to read all products.'
            Write-RepairLog -Level 'Error' -Message $objResult.Message
            return $objResult
        }

        if (-not [string]::IsNullOrEmpty($Settings.RestoreFrom)) {
            $strManifest = [System.Environment]::ExpandEnvironmentVariables($Settings.RestoreFrom)
            if (Test-Path -LiteralPath $strManifest -PathType Container) {
                $strManifest = Join-Path -Path $strManifest -ChildPath 'InstallerOrphans.csv'
            }
            if (-not (Test-Path -LiteralPath $strManifest -PathType Leaf)) {
                $objResult.Status = 'NotRun'
                $objResult.ExitCode = 3
                $objResult.Message = ('The manifest {0} was not found.' -f $strManifest)
                Write-RepairLog -Level 'Error' -Message $objResult.Message
                return $objResult
            }
            # The files in the manifest folder go back into %windir%\Installer. Only administrators can own and write the folder.
            $strRestoreFolder = (Get-Item -LiteralPath $strManifest -Force).DirectoryName
            $strUntrusted = Test-RepairFolderTrust -Path $strRestoreFolder -SkipParentRights
            if (-not [string]::IsNullOrEmpty($strUntrusted)) {
                $objResult.Status = 'NotRun'
                $objResult.ExitCode = 3
                $objResult.Message = ('No restore: the manifest folder is not safe. {0} Move the files back by hand after you check them.' -f $strUntrusted)
                Write-RepairLog -Level 'Error' -Message $objResult.Message
                return $objResult
            }
            $intBack = 0
            $intFail = 0
            # The manifest is input: a row can only move a file from the manifest folder to
            # an .msi or .msp file directly in %windir%\Installer.
            $strFrom = (Get-Item -LiteralPath $strManifest -Force).DirectoryName.TrimEnd('\') + '\'
            foreach ($objRow in @(Import-Csv -LiteralPath $strManifest)) {
                $strOriginal = ''
                $strMoved = ''
                try {
                    $strOriginal = [System.IO.Path]::GetFullPath([string]$objRow.OriginalPath)
                    $strMoved = [System.IO.Path]::GetFullPath([string]$objRow.MovedPath)
                    $boolAllowed = ([System.IO.Path]::GetDirectoryName($strOriginal) -eq $strInstaller) -and
                        (@('.msi', '.msp') -contains [System.IO.Path]::GetExtension($strOriginal)) -and
                        (-not [System.IO.Path]::GetFileName($strOriginal).Contains(':')) -and
                        $strMoved.StartsWith($strFrom, [System.StringComparison]::OrdinalIgnoreCase)
                } catch {
                    $boolAllowed = $false
                }
                if (-not $boolAllowed) {
                    $intFail++
                    Write-RepairLog -Level 'Error' -Message ('Not restored, the manifest row is not permitted: "{0}" to "{1}".' -f $objRow.MovedPath, $objRow.OriginalPath)
                    continue
                }
                if (-not (Test-Path -LiteralPath $strMoved -PathType Leaf)) {
                    continue
                }
                if (Test-Path -LiteralPath $strOriginal) {
                    Write-RepairLog -Level 'Warning' -Message ('Not restored, a file is already at {0}.' -f $strOriginal)
                    continue
                }
                if ($Settings.WhatIf) {
                    Write-RepairLog -Message ('What if: move {0} to {1}' -f $strMoved, $strOriginal)
                    $intBack++
                    continue
                }
                try {
                    Move-Item -LiteralPath $strMoved -Destination $strOriginal -ErrorAction Stop
                    $intBack++
                    Write-RepairLog -Message ('Restored {0}' -f $strOriginal)
                } catch {
                    $intFail++
                    Write-RepairLog -Level 'Error' -Message ('Restore failed for {0}: {1}' -f $strOriginal, $_.Exception.Message)
                }
            }
            $objResult.Status = 'Restored'
            if ($Settings.WhatIf) {
                $objResult.Status = 'WhatIf'
            }
            $objResult.Message = ('Restore: {0} {2} moved back, {1} failed.' -f $intBack, $intFail, $(if ($intBack -eq 1) { 'file' } else { 'files' }))
            if ($intFail -gt 0) {
                $objResult.Status = 'RestoreFailed'
                $objResult.ExitCode = 2
            }
            Write-RepairLog -Message $objResult.Message
            return $objResult
        }

        Write-RepairLog -Message ('Start: installer cache check on {0}, minimum age {1} days, move to "{2}", WhatIf {3}.' -f $env:COMPUTERNAME, $Settings.MinimumAgeDays, $Settings.MoveTo, $Settings.WhatIf)
        $hashUsed = @{}
        $intComProduct = 0
        $intComPatch = 0
        $boolComFailed = $false
        $objMsi = $null
        try {
            $objMsi = New-Object -ComObject 'WindowsInstaller.Installer'
            try {
                $colProduct = $objMsi.ProductsEx('', 's-1-1-0', 7)
            } catch {
                $colProduct = $objMsi.ProductsEx('', '', 7)
            }
            foreach ($objProduct in $colProduct) {
                $intComProduct++
                $strCode = Get-ComValue -Object $objProduct -Name 'ProductCode'
                $strSid = Get-ComValue -Object $objProduct -Name 'UserSid'
                $intContext = Get-ComValue -Object $objProduct -Name 'Context'
                try {
                    $strPackage = Get-ComValue -Object $objProduct -Name 'InstallProperty' -Argument @('LocalPackage')
                    if (-not [string]::IsNullOrEmpty($strPackage)) {
                        $hashUsed[$strPackage.ToLowerInvariant()] = $strCode
                    }
                } catch {
                    Write-RepairLog -Level 'Warning' -Message ('No LocalPackage for product {0}.' -f $strCode)
                }
                try {
                    foreach ($objPatch in $objMsi.PatchesEx($strCode, $strSid, $intContext, 15)) {
                        $intComPatch++
                        try {
                            $strPatchPackage = Get-ComValue -Object $objPatch -Name 'PatchProperty' -Argument @('LocalPackage')
                            if (-not [string]::IsNullOrEmpty($strPatchPackage)) {
                                $hashUsed[$strPatchPackage.ToLowerInvariant()] = ('{0} patch {1}' -f $strCode, (Get-ComValue -Object $objPatch -Name 'PatchCode'))
                            }
                        } catch {
                            Write-RepairLog -Level 'Warning' -Message ('A patch of product {0} has no LocalPackage.' -f $strCode)
                        }
                    }
                } catch {
                    Write-RepairLog -Level 'Warning' -Message ('Patches of product {0} not read: {1}' -f $strCode, $_.Exception.Message)
                }
            }
        } catch {
            $boolComFailed = $true
            Write-RepairLog -Level 'Error' -Message ('The Windows Installer API failed: {0}' -f $_.Exception.Message)
        }

        $intRegProduct = 0
        $intRegPatch = 0
        $strUserData = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData'
        foreach ($objSid in @(Get-ChildItem -LiteralPath $strUserData -ErrorAction SilentlyContinue)) {
            foreach ($objProductKey in @(Get-ChildItem -LiteralPath (Join-Path -Path $objSid.PSPath -ChildPath 'Products') -ErrorAction SilentlyContinue)) {
                $objProps = Get-ItemProperty -LiteralPath (Join-Path -Path $objProductKey.PSPath -ChildPath 'InstallProperties') -Name 'LocalPackage' -ErrorAction SilentlyContinue
                if ($null -ne $objProps -and -not [string]::IsNullOrEmpty($objProps.LocalPackage)) {
                    $intRegProduct++
                    $strKey = $objProps.LocalPackage.ToLowerInvariant()
                    if (-not $hashUsed.ContainsKey($strKey)) {
                        $hashUsed[$strKey] = 'registry product ' + $objProductKey.PSChildName
                    }
                }
            }
            foreach ($objPatchKey in @(Get-ChildItem -LiteralPath (Join-Path -Path $objSid.PSPath -ChildPath 'Patches') -ErrorAction SilentlyContinue)) {
                $objProps = Get-ItemProperty -LiteralPath $objPatchKey.PSPath -Name 'LocalPackage' -ErrorAction SilentlyContinue
                if ($null -ne $objProps -and -not [string]::IsNullOrEmpty($objProps.LocalPackage)) {
                    $intRegPatch++
                    $strKey = $objProps.LocalPackage.ToLowerInvariant()
                    if (-not $hashUsed.ContainsKey($strKey)) {
                        $hashUsed[$strKey] = 'registry patch ' + $objPatchKey.PSChildName
                    }
                }
            }
        }
        Write-RepairLog -Message ('In use: API {0} products, {1} MSP packages; registry {2} products, {3} MSP packages; {4} files in the union.' -f $intComProduct, $intComPatch, $intRegProduct, $intRegPatch, $hashUsed.Count)
        $boolUnreliable = $boolComFailed -or (($intComProduct -eq 0) -and ($intRegProduct -gt 0))

        $listMissing = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($strKey in $hashUsed.Keys) {
            if (-not (Test-Path -LiteralPath $strKey -PathType Leaf)) {
                $listMissing.Add([pscustomobject]@{
                    Path = $strKey
                    UsedBy = $hashUsed[$strKey]
                })
                Write-RepairLog -Level 'Warning' -Message ('Missing package {0}, used by {1}' -f $strKey, $hashUsed[$strKey])
            }
        }

        $dtmLimit = (Get-Date).AddDays(-1 * $Settings.MinimumAgeDays)
        $listOrphan = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($objFile in @(Get-ChildItem -LiteralPath $strInstaller -File -Force -ErrorAction Stop | Where-Object -FilterScript { ($_.Extension -eq '.msi') -or ($_.Extension -eq '.msp') })) {
            if ($hashUsed.ContainsKey($objFile.FullName.ToLowerInvariant())) {
                continue
            }
            if ($objFile.LastWriteTime -gt $dtmLimit) {
                continue
            }
            $strTitle = ''
            $strSubject = ''
            $strAuthor = ''
            if ($null -ne $objMsi) {
                try {
                    $objSummary = Get-ComValue -Object $objMsi -Name 'SummaryInformation' -Argument @($objFile.FullName, 0)
                    $strTitle = [string](Get-ComValue -Object $objSummary -Name 'Property' -Argument @(2))
                    $strSubject = [string](Get-ComValue -Object $objSummary -Name 'Property' -Argument @(3))
                    $strAuthor = [string](Get-ComValue -Object $objSummary -Name 'Property' -Argument @(4))
                } catch {
                    $strTitle = '(summary not readable)'
                }
            }
            $listOrphan.Add([pscustomobject][ordered]@{
                Name = $objFile.Name
                Path = $objFile.FullName
                SizeMB = [math]::Round($objFile.Length / 1MB, 2)
                LastWriteTime = $objFile.LastWriteTime
                Title = $strTitle
                Subject = $strSubject
                Author = $strAuthor
            })
        }
        $dblTotal = 0
        foreach ($objOrphan in $listOrphan) {
            $dblTotal += $objOrphan.SizeMB
        }
        $objResult.Orphans = $listOrphan.ToArray()
        $objResult.OrphanCount = $listOrphan.Count
        $objResult.OrphanSizeMB = [math]::Round($dblTotal, 2)
        $objResult.MissingPackages = $listMissing.ToArray()
        foreach ($objOrphan in $listOrphan) {
            Write-RepairLog -Message ('Orphan: {0} ({1} MB) {2} | {3}' -f $objOrphan.Path, $objOrphan.SizeMB, $objOrphan.Subject, $objOrphan.Author)
        }
        $strSummary = ('{0} {3}, {1} MB. {2} missing {4}.' -f $listOrphan.Count, $objResult.OrphanSizeMB, $listMissing.Count, $(if ($listOrphan.Count -eq 1) { 'orphan' } else { 'orphans' }), $(if ($listMissing.Count -eq 1) { 'package' } else { 'packages' }))

        if ([string]::IsNullOrEmpty($Settings.MoveTo) -or ($listOrphan.Count -eq 0)) {
            if (($listOrphan.Count -gt 0) -or ($listMissing.Count -gt 0)) {
                $objResult.Status = 'Found'
                $objResult.ExitCode = 1
            }
            $objResult.Message = $strSummary
            if ($boolUnreliable) {
                $objResult.Message += ' The in-use list is not reliable (the API failed or returned no products). Do not act on the orphan list.'
            }
            Write-RepairLog -Message $objResult.Message
            return $objResult
        }

        $strMoveTo = [System.IO.Path]::GetFullPath([System.Environment]::ExpandEnvironmentVariables($Settings.MoveTo))
        if ($strMoveTo.TrimEnd('\').StartsWith($strInstaller, [System.StringComparison]::OrdinalIgnoreCase)) {
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = '-MoveTo must not be in %windir%\Installer. ' + $strSummary
            Write-RepairLog -Level 'Error' -Message $objResult.Message
            return $objResult
        }
        if ($boolUnreliable) {
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = 'No move: the in-use list is not reliable (the API failed or returned no products). ' + $strSummary
            Write-RepairLog -Level 'Error' -Message $objResult.Message
            return $objResult
        }
        if (Test-InstallInProgress) {
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = 'No move: a Windows Installer installation is in progress. ' + $strSummary
            Write-RepairLog -Level 'Warning' -Message $objResult.Message
            return $objResult
        }
        if ($Settings.WhatIf) {
            $objResult.Status = 'WhatIf'
            $objResult.ExitCode = 1
            $objResult.Message = ('What if: move {0} {3} ({1} MB) to {2}.' -f $listOrphan.Count, $objResult.OrphanSizeMB, $strMoveTo, $(if ($listOrphan.Count -eq 1) { 'orphan' } else { 'orphans' }))
            Write-RepairLog -Message $objResult.Message
            return $objResult
        }

        # The orphans are msi and msp files that a restore puts into %windir%\Installer. The folder must be one that only
        # administrators own and write. A folder that is a reparse point, or that another account owns, is refused. Each folder
        # that this run creates, and the folder when it exists already, gets the administrator-only access list every time.
        $listCreated = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $boolReused = $false
        # The temporary file of the manifest has this token in its name. A cleanup removes that file only.
        $strToken = [guid]::NewGuid().ToString('N')
        try {
            $listNew = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $strLevel = $strMoveTo.TrimEnd('\')
            $strRoot = [System.IO.Path]::GetPathRoot($strLevel).TrimEnd('\')
            while ($strLevel -and ($strLevel -ne $strRoot) -and -not (Test-Path -LiteralPath $strLevel)) {
                $listNew.Insert(0, $strLevel)
                $strLevel = [System.IO.Path]::GetDirectoryName($strLevel)
                if ($strLevel) {
                    $strLevel = $strLevel.TrimEnd('\')
                }
            }
            $boolReused = ($listNew.Count -eq 0)
            foreach ($strNew in $listNew) {
                [void](New-Item -Path $strNew -ItemType Directory -ErrorAction Stop)
                $listCreated.Add($strNew)
                Protect-RepairFolder -Path $strNew
            }
            if ($boolReused) {
                $strUntrusted = Test-RepairFolderTrust -Path $strMoveTo -SkipRights -SkipParentRights
                if (-not [string]::IsNullOrEmpty($strUntrusted)) {
                    throw $strUntrusted
                }
                Protect-RepairFolder -Path $strMoveTo
            }
            $strUntrusted = Test-RepairFolderTrust -Path $strMoveTo
            if (-not [string]::IsNullOrEmpty($strUntrusted)) {
                throw $strUntrusted
            }
            if ((-not $boolReused) -and (@(Get-ChildItem -LiteralPath $strMoveTo -Force -ErrorAction Stop).Count -gt 0)) {
                throw ('{0} was not empty when it was created.' -f $strMoveTo)
            }
        } catch {
            $strWhy = $_.Exception.Message
            Remove-RepairCreatedFolder -Path $listCreated.ToArray() -Token $strToken
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = ('No move: the folder {0} is not safe. {1} Use a folder that only administrators can write, or remove this one. {2}' -f $strMoveTo, $strWhy, $strSummary)
            Write-RepairLog -Level 'Error' -Message $objResult.Message
            return $objResult
        }
        $strManifest = Join-Path -Path $strMoveTo -ChildPath 'InstallerOrphans.csv'
        $objMove = Move-RepairOrphan -Orphan $listOrphan.ToArray() -MoveTo $strMoveTo -Manifest $strManifest -Token $strToken
        if (-not [string]::IsNullOrEmpty($objMove.Stopped)) {
            # No file moved: the folders that this run created go away.
            Remove-RepairCreatedFolder -Path $listCreated.ToArray() -Token $strToken
            $objResult.Status = 'NotRun'
            $objResult.ExitCode = 3
            $objResult.Message = ('No move: {0} {1}' -f $objMove.Stopped, $strSummary)
            Write-RepairLog -Level 'Error' -Message $objResult.Message
            return $objResult
        }
        $intMoved = $objMove.Moved
        $intFailed = $objMove.Failed
        $objResult.MovedTo = $strMoveTo
        $objResult.Message = ('Moved {0} of {1} {6} to {2}; {3} failed. Manifest: {4}. {5} missing {7}.' -f $intMoved, $listOrphan.Count, $strMoveTo, $intFailed, $strManifest, $listMissing.Count, $(if ($listOrphan.Count -eq 1) { 'orphan' } else { 'orphans' }), $(if ($listMissing.Count -eq 1) { 'package' } else { 'packages' }))
        if ($intFailed -gt 0) {
            $objResult.Status = 'MoveFailed'
            $objResult.ExitCode = 2
        } elseif ($listMissing.Count -gt 0) {
            $objResult.Status = 'MovedMissingFound'
            $objResult.ExitCode = 1
        } else {
            $objResult.Status = 'Moved'
        }
        Write-RepairLog -Message $objResult.Message
        return $objResult
    }

    $hashSettings = @{
        MinimumAgeDays = $MinimumAgeDays
        MoveTo = $MoveTo
        RestoreFrom = $RestoreFrom
        WhatIf = [bool]$WhatIfPreference
        LogPath = $LogPath
    }

    if ($listComputer.Count -eq 0) {
        # A computer list that is empty must not run the script here. powershell.exe -File sets
        # ExpectingInput with no pipeline; the script is then the only frame of the call stack.
        if ($PSBoundParameters.ContainsKey('ComputerName') -or ($MyInvocation.ExpectingInput -and (@(Get-PSCallStack).Count -gt 1))) {
            [Console]::Error.WriteLine('The computer list is empty. Nothing ran.')
            exit 3
        }
        Invoke-Repair64BitRelaunch -BoundParameter $PSBoundParameters
        try {
            $arrResult = @(& $sbWork $hashSettings)
        } catch {
            $arrResult = @(New-RepairFailure -Name $env:COMPUTERNAME -Status 'Error' -ExitCode 2 -Message $_.Exception.Message)
        }
    } else {
        $arrResult = @(Invoke-RepairRemote -Name $listComputer.ToArray() -ScriptBlock $sbWork -Settings $hashSettings -Credential $Credential -ThrottleLimit $ThrottleLimit)
    }
    $arrResult
    exit (Get-RepairExitCode -Code @($arrResult | ForEach-Object -Process { [int]$_.ExitCode }))
}
