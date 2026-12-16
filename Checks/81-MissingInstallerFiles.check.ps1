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

function Find-ChSource {
    # An .msi with the product code and the version of the installed product: the recorded install source, the ConfigMgr
    # client cache, then the folders of the setting PackageSource.
    param($Installer, $Missing, [string[]]$Folder)
    $listFolder = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if ($Missing.Folder) { $listFolder.Add($Missing.Folder) }
    $listFolder.Add((Join-Path -Path $env:windir -ChildPath 'ccmcache'))
    foreach ($strFolder in @($Folder)) { if ($strFolder) { $listFolder.Add($strFolder) } }
    foreach ($strFolder in $listFolder) {
        if (-not (Test-Path -LiteralPath $strFolder -ErrorAction SilentlyContinue)) { continue }
        foreach ($objFile in @(Get-ChildItem -LiteralPath $strFolder -Filter '*.msi' -File -Recurse -Depth 3 -ErrorAction SilentlyContinue)) {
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
$arrFound = @($arrMissing | Where-Object -FilterScript { ($_.Kind -eq 'Product') -and (Find-ChSource -Installer $objInstaller -Missing $_ -Folder @($Settings['PackageSource'])) })
$arrText = @($arrMissing | Select-Object -First 10 | ForEach-Object -Process { '{0} {1} ({2})' -f $_.Name, $_.Version, (Split-Path -Path $_.Path -Leaf) })
[pscustomobject]@{
    Status = 'Issue'
    Message = ('Missing Windows Installer cache files: {0}: {1}. A source was found for {2}.' -f $arrMissing.Count, ($arrText -join '; '), $arrFound.Count)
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
$boolReboot = $false
foreach ($objMissing in $arrMissing) {
    if ($objMissing.Kind -ne 'Product') {
        $listLeft.Add(('{0}: .msp file {1}' -f $objMissing.Name, (Split-Path -Path $objMissing.Path -Leaf)))
        continue
    }
    $strSource = Find-ChSource -Installer $objInstaller -Missing $objMissing -Folder @($Settings['PackageSource'])
    if (-not $strSource) {
        $listLeft.Add(('{0} {1}: no source' -f $objMissing.Name, $objMissing.Version))
        continue
    }
    if ($Settings.WhatIf) {
        $listDone.Add(('{0} from {1}' -f $objMissing.Name, $strSource))
        continue
    }
    $strArgument = '/i "{0}" REINSTALL=ALL REINSTALLMODE=vomus /qn /norestart' -f $strSource
    $objProcess = Start-Process -FilePath (Join-Path -Path $env:windir -ChildPath 'System32\msiexec.exe') -ArgumentList $strArgument -PassThru
    $intMinutes = 30
    if ($Settings.ContainsKey('MsiTimeoutMinutes')) { $intMinutes = [int]$Settings['MsiTimeoutMinutes'] }
    if (-not (Wait-ChInstaller -Process $objProcess -Minutes $intMinutes)) {
        # msiexec stays: to end it in the middle of an installation can damage the product. No other product can be
        # installed while it runs.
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
    }
    Retest = $true
    RepairDescription = 'Reinstall each product from its original .msi (REINSTALL=ALL REINSTALLMODE=vomus). This makes the cached file again. A missing .msp file is not repaired.'
    ManualAction = 'Get the original .msi of the same version (or the .msp file) and run the repair from it.'

    Test = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbTest")

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbRepair")
}
