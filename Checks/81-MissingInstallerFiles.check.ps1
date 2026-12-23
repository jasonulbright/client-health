# Check definition of the ScriptBlock kind: Windows Installer cache files that are missing.
# Source: Microsoft Learn: the cached .msi and .msp files are unique to the computer and cannot be copied from another computer;
# a reinstall from the original source with REINSTALL=ALL REINSTALLMODE=vomus makes the cached .msi again. The products and
# patches and their cache paths come from the Installer object (ProductsEx, PatchesEx, InstallProperty LocalPackage).
$strCommon = @'
function Wait-ChInstaller {
    # Waits for msiexec only, not for the programs that it starts, and not without a limit.
    param($Process, [int]$Minutes)
    # The handle keeps the exit code of the process.
    $null = $Process.Handle
    $Process.WaitForExit($Minutes * 60000)
}

function Get-ChMsiValue {
    # A property of the Property table of an .msi file, or an empty text.
    param($Installer, [string]$Path, [string]$Name)
    try {
        $objDatabase = $Installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $Installer, @($Path, 0))
        $objView = $objDatabase.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $objDatabase, @("SELECT Value FROM Property WHERE Property='$Name'"))
        [void]$objView.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $objView, $null)
        $objRecord = $objView.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $objView, $null)
        $strValue = ''
        if ($null -ne $objRecord) { $strValue = [string]$objRecord.GetType().InvokeMember('StringData', 'GetProperty', $null, $objRecord, @(1)) }
        [void]$objView.GetType().InvokeMember('Close', 'InvokeMethod', $null, $objView, $null)
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($objView)
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($objDatabase)
        $strValue
    } catch {
        ''
    }
}

function Get-ChComValue {
    # A property of an Installer object. PowerShell has no direct access to the properties of these late bound objects.
    param($Object, [string]$Name, [object[]]$Argument)
    try {
        [string]$Object.GetType().InvokeMember($Name, 'GetProperty', $null, $Object, $Argument)
    } catch {
        ''
    }
}

function Get-ChMissing {
    # Products and patches whose cached package is not there.
    param($Installer)
    foreach ($objProduct in @($Installer.ProductsEx('', 's-1-1-0', 7))) {
        $strCode = Get-ChComValue -Object $objProduct -Name 'ProductCode'
        $strLocal = Get-ChComValue -Object $objProduct -Name 'InstallProperty' -Argument @('LocalPackage')
        if ($strLocal -and -not (Test-Path -LiteralPath $strLocal)) {
            [pscustomobject]@{
                Kind = 'Product'
                Name = Get-ChComValue -Object $objProduct -Name 'InstallProperty' -Argument @('InstalledProductName')
                Version = Get-ChComValue -Object $objProduct -Name 'InstallProperty' -Argument @('VersionString')
                ProductCode = $strCode
                Path = $strLocal
                Folder = Get-ChComValue -Object $objProduct -Name 'InstallProperty' -Argument @('InstallSource')
            }
        }
        foreach ($objPatch in @($Installer.PatchesEx($strCode, 's-1-1-0', 7, 15))) {
            $strPatch = Get-ChComValue -Object $objPatch -Name 'PatchProperty' -Argument @('LocalPackage')
            if ($strPatch -and -not (Test-Path -LiteralPath $strPatch)) {
                [pscustomobject]@{
                    Kind = 'Patch'
                    Name = Get-ChComValue -Object $objProduct -Name 'InstallProperty' -Argument @('InstalledProductName')
                    Version = ''
                    ProductCode = $strCode
                    Path = $strPatch
                    Folder = ''
                }
            }
        }
    }
}

function Get-ChFolderSecurity {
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

function Test-ChFolderTrust {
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
        $objSecurity = Get-ChFolderSecurity -Path $strProbe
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

function Protect-ChFolder {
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

function New-ChWorkFolder {
    # A new folder below %windir%\Logs\WindowsRepair that only administrators can write. The repair copies the source there,
    # checks the copy and runs msiexec on the copy, so a change of the original after the check has no effect.
    $strFolder = Join-Path -Path $env:windir -ChildPath ('Logs\WindowsRepair\MsiRepair-{0}' -f [guid]::NewGuid().ToString('N'))
    [void](New-Item -Path $strFolder -ItemType Directory -Force -ErrorAction Stop)
    try {
        Protect-ChFolder -Path $strFolder
        $strWhy = Test-ChFolderTrust -Path $strFolder
        if ($strWhy) { throw $strWhy }
    } catch {
        Remove-Item -LiteralPath $strFolder -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    $strFolder
}

function Copy-ChSource {
    # Copies the files of the folder of the .msi, with its subfolders, to the work folder. The .msi can need cabinet files and
    # transforms next to it. A subfolder or a file that is a link is not copied. Returns the path of the copy of the .msi.
    param([string]$Source, [string]$Destination, [int]$MaxMegabytes)
    $strFolder = (Split-Path -Path $Source -Parent).TrimEnd('\')
    $listFile = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $queueFolder = New-Object -TypeName 'System.Collections.Generic.Queue[string]'
    $queueFolder.Enqueue($strFolder)
    $dblBytes = 0
    $intLink = [int][System.IO.FileAttributes]::ReparsePoint
    while ($queueFolder.Count -gt 0) {
        $strLevel = $queueFolder.Dequeue()
        foreach ($objItem in @(Get-ChildItem -LiteralPath $strLevel -Force -ErrorAction Stop)) {
            if (([int]$objItem.Attributes -band $intLink) -ne 0) { continue }
            if ($objItem.PSIsContainer) {
                $queueFolder.Enqueue($objItem.FullName)
                continue
            }
            $dblBytes += $objItem.Length
            if ($dblBytes -gt ($MaxMegabytes * 1MB)) {
                throw ('The folder {0} has more than {1} MB of files.' -f $strFolder, $MaxMegabytes)
            }
            $listFile.Add($objItem)
        }
    }
    [void](New-Item -Path $Destination -ItemType Directory -Force -ErrorAction Stop)
    foreach ($objFile in $listFile) {
        $strTarget = Join-Path -Path $Destination -ChildPath ($objFile.FullName.Substring($strFolder.Length).TrimStart('\'))
        $strTargetFolder = Split-Path -Path $strTarget -Parent
        if (-not (Test-Path -LiteralPath $strTargetFolder)) {
            [void](New-Item -Path $strTargetFolder -ItemType Directory -Force -ErrorAction Stop)
        }
        Copy-Item -LiteralPath $objFile.FullName -Destination $strTarget -ErrorAction Stop
    }
    Join-Path -Path $Destination -ChildPath (Split-Path -Path $Source -Leaf)
}

function Test-ChMsiSignature {
    # An empty text when the .msi has a valid Authenticode signature (or no signature when the setting allows it).
    param([string]$Path, [switch]$AllowUnsigned)
    $objSignature = Get-AuthenticodeSignature -LiteralPath $Path
    if ([string]$objSignature.Status -eq 'Valid') { return '' }
    if ($AllowUnsigned -and ([string]$objSignature.Status -eq 'NotSigned')) { return '' }
    'The signature of {0} is {1}.' -f (Split-Path -Path $Path -Leaf), [string]$objSignature.Status
}

function Find-ChSource {
    # An .msi with the product code and the version of the installed product: the recorded install source, the ConfigMgr
    # client cache, then the folders of the setting PackageSource. A folder that other accounts can write, that another
    # account owns, or that is a link, is not used and is not opened. The reason goes to Refused.
    param($Installer, $Missing, [string[]]$Folder, [System.Collections.Generic.List[string]]$Refused)
    $listFolder = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if ($Missing.Folder) { $listFolder.Add($Missing.Folder) }
    $listFolder.Add((Join-Path -Path $env:windir -ChildPath 'ccmcache'))
    foreach ($strFolder in @($Folder)) { if ($strFolder) { $listFolder.Add($strFolder) } }
    $hashTrust = @{}
    foreach ($strFolder in $listFolder) {
        if (-not (Test-Path -LiteralPath $strFolder -ErrorAction SilentlyContinue)) { continue }
        $strWhy = Test-ChFolderTrust -Path $strFolder
        if ($strWhy) {
            if (($null -ne $Refused) -and (-not $Refused.Contains($strWhy))) { $Refused.Add($strWhy) }
            continue
        }
        foreach ($objFile in @(Get-ChildItem -LiteralPath $strFolder -Filter '*.msi' -File -Recurse -Depth 3 -ErrorAction SilentlyContinue)) {
            $strKey = $objFile.DirectoryName.ToLowerInvariant()
            if (-not $hashTrust.ContainsKey($strKey)) { $hashTrust[$strKey] = (Test-ChFolderTrust -Path $objFile.DirectoryName) }
            if ($hashTrust[$strKey]) {
                if (($null -ne $Refused) -and (-not $Refused.Contains($hashTrust[$strKey]))) { $Refused.Add($hashTrust[$strKey]) }
                continue
            }
            if (((Get-ChMsiValue -Installer $Installer -Path $objFile.FullName -Name 'ProductCode') -eq $Missing.ProductCode) -and
                ((Get-ChMsiValue -Installer $Installer -Path $objFile.FullName -Name 'ProductVersion') -eq $Missing.Version)) {
                return $objFile.FullName
            }
        }
    }
    ''
}
'@

$sbTest = @'
$objInstaller = New-Object -ComObject 'WindowsInstaller.Installer'
$arrMissing = @(Get-ChMissing -Installer $objInstaller)
if ($arrMissing.Count -eq 0) {
    return [pscustomobject]@{
        Status = 'Healthy'
        Message = 'No Windows Installer cache file is missing.'
        CanRepair = $false
    }
}
$listRefused = New-Object -TypeName 'System.Collections.Generic.List[string]'
$boolUnsigned = ($Settings.ContainsKey('AllowUnsignedMsi') -and [bool]$Settings['AllowUnsignedMsi'])
$listUnsigned = New-Object -TypeName 'System.Collections.Generic.List[string]'
$arrFound = @($arrMissing | Where-Object -FilterScript {
        if ($_.Kind -ne 'Product') { return $false }
        $strSource = Find-ChSource -Installer $objInstaller -Missing $_ -Folder @($Settings['PackageSource']) -Refused $listRefused
        if (-not $strSource) { return $false }
        # The repair refuses a file with no valid signature, so the test does not offer it.
        $strWhy = Test-ChMsiSignature -Path $strSource -AllowUnsigned:$boolUnsigned
        if ($strWhy) {
            $listUnsigned.Add($strWhy)
            return $false
        }
        return $true
    })
$strRefused = ''
if ($listRefused.Count -gt 0) { $strRefused = ' Folders that were not used: {0}' -f (@($listRefused | Select-Object -First 3) -join ' ') }
if ($listUnsigned.Count -gt 0) { $strRefused += ' Sources that were not used: {0} Set AllowUnsignedMsi to allow a file with no signature.' -f (@($listUnsigned | Select-Object -First 3) -join ' ') }
$arrText = @($arrMissing | Select-Object -First 10 | ForEach-Object -Process { '{0} {1} ({2})' -f $_.Name, $_.Version, (Split-Path -Path $_.Path -Leaf) })
[pscustomobject]@{
    Status = 'Issue'
    Message = ('Missing Windows Installer cache files: {0}: {1}. A source was found for {2}.{3}' -f $arrMissing.Count, ($arrText -join '; '), $arrFound.Count, $strRefused)
    CanRepair = ($arrFound.Count -gt 0)
    MissingCount = $arrMissing.Count
    RepairableCount = $arrFound.Count
}
'@

$sbRepair = @'
$objInstaller = New-Object -ComObject 'WindowsInstaller.Installer'
$arrMissing = @(Get-ChMissing -Installer $objInstaller)
if ($arrMissing.Count -eq 0) {
    return [pscustomobject]@{ Status = 'Healthy'; Message = 'No Windows Installer cache file is missing.' }
}
$listDone = New-Object -TypeName 'System.Collections.Generic.List[string]'
$listLeft = New-Object -TypeName 'System.Collections.Generic.List[string]'
$listRefused = New-Object -TypeName 'System.Collections.Generic.List[string]'
$boolReboot = $false
$boolKeep = $false
$strWork = ''
$intCopy = 0
$intMinutes = 30
if ($Settings.ContainsKey('MsiTimeoutMinutes')) { $intMinutes = [int]$Settings['MsiTimeoutMinutes'] }
$intMegabytes = 2048
if ($Settings.ContainsKey('MaxCopyMegabytes')) { $intMegabytes = [int]$Settings['MaxCopyMegabytes'] }
$boolUnsigned = ($Settings.ContainsKey('AllowUnsignedMsi') -and [bool]$Settings['AllowUnsignedMsi'])
try {
    foreach ($objMissing in $arrMissing) {
        if ($objMissing.Kind -ne 'Product') {
            $listLeft.Add(('{0}: .msp file {1}' -f $objMissing.Name, (Split-Path -Path $objMissing.Path -Leaf)))
            continue
        }
        $strSource = Find-ChSource -Installer $objInstaller -Missing $objMissing -Folder @($Settings['PackageSource']) -Refused $listRefused
        if (-not $strSource) {
            $listLeft.Add(('{0} {1}: no source' -f $objMissing.Name, $objMissing.Version))
            continue
        }
        if ($Settings.WhatIf) {
            # The dry run tests the signature of the source in place. It copies nothing.
            $strWhy = Test-ChMsiSignature -Path $strSource -AllowUnsigned:$boolUnsigned
            if ($strWhy) {
                $listLeft.Add(('{0}: would not be repaired. {1}' -f $objMissing.Name, $strWhy))
                continue
            }
            $listDone.Add(('{0} from {1}' -f $objMissing.Name, $strSource))
            continue
        }
        # The copy is in a folder that only administrators can write. The signature and the identity are read from the copy,
        # and msiexec runs on the copy.
        try {
            if (-not $strWork) { $strWork = New-ChWorkFolder }
            $intCopy++
            $strCopy = Copy-ChSource -Source $strSource -Destination (Join-Path -Path $strWork -ChildPath ([string]$intCopy)) -MaxMegabytes $intMegabytes
            $strWhy = Test-ChMsiSignature -Path $strCopy -AllowUnsigned:$boolUnsigned
            if (-not $strWhy -and (((Get-ChMsiValue -Installer $objInstaller -Path $strCopy -Name 'ProductCode') -ne $objMissing.ProductCode) -or
                    ((Get-ChMsiValue -Installer $objInstaller -Path $strCopy -Name 'ProductVersion') -ne $objMissing.Version))) {
                $strWhy = 'The copy is not the package of the product.'
            }
        } catch {
            $strWhy = ('The source was not copied: {0}' -f $_.Exception.Message)
        }
        if ($strWhy) {
            $listLeft.Add(('{0}: not repaired. {1}' -f $objMissing.Name, $strWhy))
            continue
        }
        $strArgument = '/i "{0}" REINSTALL=ALL REINSTALLMODE=vomus /qn /norestart' -f $strCopy
        $objProcess = Start-Process -FilePath (Join-Path -Path $env:windir -ChildPath 'System32\msiexec.exe') -ArgumentList $strArgument -PassThru
        if (-not (Wait-ChInstaller -Process $objProcess -Minutes $intMinutes)) {
            # msiexec stays: to end it in the middle of an installation can damage the product. No other product can be
            # installed while it runs. It runs from the copy, so the copy stays.
            $boolKeep = $true
            $listLeft.Add(('{0}: msiexec did not end in {1} minutes' -f $objMissing.Name, $intMinutes))
            break
        }
        if (@(0, 3010) -notcontains $objProcess.ExitCode) {
            $listLeft.Add(('{0}: msiexec returned {1}' -f $objMissing.Name, $objProcess.ExitCode))
            continue
        }
        if ($objProcess.ExitCode -eq 3010) { $boolReboot = $true }
        $listDone.Add($objMissing.Name)
    }
} finally {
    if ($strWork -and (-not $boolKeep)) { Remove-Item -LiteralPath $strWork -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($listRefused.Count -gt 0) { $listLeft.Add(('Folders that were not used: {0}' -f (@($listRefused | Select-Object -First 3) -join ' '))) }
if ($Settings.WhatIf) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = ('What if: reinstall {0} products: {1}. Not repairable: {2}.' -f $listDone.Count, ($listDone -join '; '), $listLeft.Count)
    }
}
$arrAfter = @(Get-ChMissing -Installer $objInstaller)
$strStatus = 'Repaired'
if ($boolReboot) { $strStatus = 'RebootRequired' }
if ($arrAfter.Count -gt 0) { $strStatus = 'RepairFailed' }
[pscustomobject]@{
    Status = $strStatus
    Message = ('Reinstalled {0} products. Missing files left: {1}. {2}' -f $listDone.Count, $arrAfter.Count, ($listLeft -join '; ')).Trim()
}
'@

@{
    Id = 'MissingInstallerFiles'
    Name = 'Missing Windows Installer Files'
    ColumnTitle = 'Installer Cache'
    Description = 'Finds installed products and .msp packages whose cached file in %windir%\Installer is missing.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # PackageSource: folders on the computer with original .msi files.
    Settings = @{
        PackageSource = @()
        MsiTimeoutMinutes = 30
        # The copy of the source is limited to this many megabytes of files.
        MaxCopyMegabytes = 2048
        # An .msi with no signature is refused. Set this to allow one that has no signature, from a folder that passed the test.
        AllowUnsignedMsi = $false
    }
    Retest = $true
    RepairDescription = 'Copy the original .msi from a folder that only administrators can write to a folder that only administrators can write, check its signature there, and reinstall each product from the copy (REINSTALL=ALL REINSTALLMODE=vomus). This makes the cached file again. A missing .msp file is not repaired.'
    ManualAction = 'Get the original .msi of the same version (or the .msp file), put it in a folder that only administrators can write, and run the repair from it.'

    Test = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbTest")

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbRepair")
}
