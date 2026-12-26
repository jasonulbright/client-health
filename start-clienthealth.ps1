<#
.SYNOPSIS
    Main window of Client Health, a tool that checks the health of the Configuration Manager client and of Windows on many computers, and repairs the findings.

.DESCRIPTION
    One window, laid out as the proof of concept window. The left panel holds the Targets, the Credential and the Checks
    (the list of checks with a tick box for each, All, None, Reload Folder and the number of computers at the same time). The
    right panel holds the Scan, Repair Ticked Computers, Dry Run, Export Report and Cancel buttons, the filter, the matrix
    (one row for each computer and one column for each check) and the findings of the selected computer. The log is a drawer
    at the bottom of the right panel. Options and the theme switch sit at the bottom of the left panel.

    The scan only reads. A repair changes the computers. It runs only when Enable Actions is on,
    after a confirmation, and each repair and each dry run goes to the action log with an action
    ID. The scan and the repair run in a background runspace, so the window stays usable. The
    tool uses the permissions of the signed-in user, or an alternate credential that it keeps in
    memory only. It stores no password. The only files it writes are the log files, the action
    log and the reports that the person names.

    Requirements:
      - PowerShell 5.1 (the tool also loads in PowerShell 7)
      - .NET Framework 4.7.2+
      - MahApps.Metro DLLs in .\Lib\
      - ClientHealth module under .\Module\
      - WinRM access to the computers. The Configuration Manager console is not necessary.

.PARAMETER ComputerName
    Names to put in the target box.

.PARAMETER ComputerListPath
    List file (TXT or CSV) to put in the target box.

.PARAMETER ADGroup
    AD group to put in the target box.

.PARAMETER SearchBase
    OU to put in the target box.

.PARAMETER Server
    Domain controller or domain for the AD search.

.NOTES
    ScriptName : start-clienthealth.ps1
    Version    : 2026.12.26.0009
    Updated    : 2026-12-15
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification='$global: survives closure scope-strip in WPF event handlers.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification='WPF event handler scriptblocks bind positional sender/args ($s, $e).')]
[CmdletBinding()]
param(
    [string[]]$ComputerName,
    [string]$ComputerListPath,
    [string]$ADGroup,
    [string]$SearchBase,
    [string]$Server
)

$ErrorActionPreference = 'Stop'

$__txDir = Join-Path $PSScriptRoot 'Logs'
try {
    if (-not (Test-Path -LiteralPath $__txDir)) { New-Item -ItemType Directory -Path $__txDir -Force | Out-Null }
    $__tx = Join-Path $__txDir ('ClientHealth-startup-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Start-Transcript -LiteralPath $__tx -Force | Out-Null
} catch { $null = $_ }

# WPF needs a single-threaded apartment. Start again in STA when this host is MTA. The parameters go along.
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $psExe = (Get-Process -Id $PID).Path
    if (-not (Get-Command -Name Get-SuiteStaRelaunchArgument -ErrorAction SilentlyContinue)) {
        Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking
    }
    $strArgument = Get-SuiteStaRelaunchArgument -ScriptPath $PSCommandPath -BoundParameter $PSBoundParameters
    Start-Process -FilePath $psExe -ArgumentList $strArgument | Out-Null
    try { Stop-Transcript | Out-Null } catch { $null = $_ }
    exit 0
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$libDir = Join-Path $PSScriptRoot 'Lib'
if (-not (Test-Path -LiteralPath $libDir)) { throw "Lib/ directory not found at: $libDir." }
Get-ChildItem -LiteralPath $libDir -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'Microsoft.Xaml.Behaviors.dll'))
[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'ControlzEx.dll'))
[void][System.Reflection.Assembly]::LoadFrom((Join-Path $libDir 'MahApps.Metro.dll'))

$__modulePath = Join-Path $PSScriptRoot 'Module\ClientHealth.psd1'
if (-not (Test-Path -LiteralPath $__modulePath)) { throw "Shared module not found at: $__modulePath" }
Import-Module -Name $__modulePath -Force -DisableNameChecking

$global:PrefsPath = Join-Path $PSScriptRoot 'ClientHealth.prefs.json'

# The site is chosen in the suite launcher. With a site, the first start copies the old site data into
# sites\<SITE>\tools\client-health (old files stay). With no site the tool keeps its old paths.
$script:Site = Resolve-SuiteToolSite -Tool 'client-health' -ToolRoot $PSScriptRoot -LegacyPrefsPath $global:PrefsPath

function Get-ChPreferences {
    $site = if ($script:Site) { $script:Site } else { [pscustomobject]@{ Active = $false } }
    # With a site, SiteCode and SMSProvider come from the prefs of the site. The other keys stay in the old file.
    return Read-SuiteToolPrefs -Path $global:PrefsPath -Site $site -SiteKeys @('SiteCode', 'SMSProvider') -Defaults @{ DarkMode = $true; SiteCode = ''; SMSProvider = ''; ThrottleLimit = 32; Server = ''; InstallSource = ''; ClientVersion = ''; WantedSiteCode = '' }
}
function Save-ChPreferences {
    param([Parameter(Mandatory)][hashtable]$Prefs)
    $site = if ($script:Site) { $script:Site } else { [pscustomobject]@{ Active = $false } }
    if (-not (Save-SuiteToolPrefs -Path $global:PrefsPath -Settings $Prefs -Site $site -SiteKeys @('SiteCode', 'SMSProvider'))) { try { Write-Log 'The settings were not saved completely. The next save tries again.' -Level WARN -Quiet } catch { $null = $_ } }
}
$global:Prefs = Get-ChPreferences

# The suite launcher hands its site code and provider to each tool it starts. With a site, the site decides and
# these two variables are ignored here. With no site, a value saved in this tool wins and the variable fills an empty one.
if (-not $script:Site.Active) {
    if (-not $global:Prefs.SiteCode    -and $env:SUITE_CM_SITECODE) { $global:Prefs.SiteCode    = [string]$env:SUITE_CM_SITECODE }
    if (-not $global:Prefs.SMSProvider -and $env:SUITE_CM_PROVIDER) { $global:Prefs.SMSProvider = [string]$env:SUITE_CM_PROVIDER }
}

$script:ToolLogPath = Join-Path $__txDir ('ClientHealth-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
Initialize-Logging -LogPath $script:ToolLogPath
# The site line and the reason for no site go to the window log when it loads (Add-LogLine); that also writes the tool log.

$xamlPath = Join-Path $PSScriptRoot 'MainWindow.xaml'
[xml]$xaml = Get-Content -LiteralPath $xamlPath -Raw
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [System.Windows.Markup.XamlReader]::Load($reader)

$txtAppTitle = $window.FindName('txtAppTitle')
$txtVersion  = $window.FindName('txtVersion')
# Installed version: the script header is the single source of truth for the
# sidebar label and the About panel.
$script:AppVersion = '0.0.0'
foreach ($headerLine in (Get-Content -LiteralPath $PSCommandPath -TotalCount 80)) {
    if ($headerLine -match '^\s*Version\s*:\s*([0-9][0-9\.]*[0-9])\s*$') { $script:AppVersion = $Matches[1]; break }
}
if ($txtVersion) { $txtVersion.Text = 'v' + $script:AppVersion }
$txtThemeLabel = $window.FindName('txtThemeLabel')
$toggleTheme   = $window.FindName('toggleTheme')
$toggleActions = $window.FindName('toggleActions')

$btnOptions       = $window.FindName('btnOptions')

$rbLocal         = $window.FindName('rbLocal')
$rbNames         = $window.FindName('rbNames')
$rbList          = $window.FindName('rbList')
$rbGroup         = $window.FindName('rbGroup')
$rbOu            = $window.FindName('rbOu')
$txtNames        = $window.FindName('txtNames')
$txtList         = $window.FindName('txtList')
$txtGroup        = $window.FindName('txtGroup')
$txtOu           = $window.FindName('txtOu')
$txtCred         = $window.FindName('txtCred')
$btnBrowse       = $window.FindName('btnBrowse')
$chkChildOUs     = $window.FindName('chkChildOUs')
$chkDisabled     = $window.FindName('chkDisabled')
$txtServer       = $window.FindName('txtServer')
$chkAltCred      = $window.FindName('chkAltCred')
$btnSetCred      = $window.FindName('btnSetCred')
$btnScan         = $window.FindName('btnScan')
$btnRepair       = $window.FindName('btnRepair')
$chkDryRun       = $window.FindName('chkDryRun')
$btnExport       = $window.FindName('btnExport')
$txtFilter       = $window.FindName('txtFilter')
$chkOnlyFindings = $window.FindName('chkOnlyFindings')
$btnTickFindings = $window.FindName('btnTickFindings')
$btnClearTicks   = $window.FindName('btnClearTicks')
$gridMatrix      = $window.FindName('gridMatrix')
$txtDetail       = $window.FindName('txtDetail')
$btnChecksAll    = $window.FindName('btnChecksAll')
$btnChecksNone   = $window.FindName('btnChecksNone')
$btnChecksReload = $window.FindName('btnChecksReload')
$txtThrottle     = $window.FindName('txtThrottle')
$txtComponentSource = $window.FindName('txtComponentSource')
$btnSourceFile   = $window.FindName('btnSourceFile')
$btnSourceFolder = $window.FindName('btnSourceFolder')
$chkSourceCopy   = $window.FindName('chkSourceCopy')
$lstChecks       = $window.FindName('lstChecks')

$barProgress      = $window.FindName('barProgress')
$btnCancelWork    = $window.FindName('btnCancelWork')

$lblLogOutput = $window.FindName('lblLogOutput')
$btnOpenLog   = $window.FindName('btnOpenLog')
$txtLog       = $window.FindName('txtLog')
$txtStatus    = $window.FindName('txtStatus')

$null = $txtAppTitle

# The site data folder is chosen once, at start. A site code that is saved later shows in the footer while the log says
# that no site is chosen. This line tells the user when the folder of that site takes effect.
$script:NotedSiteCode = [string]$global:Prefs.SiteCode
function Add-SiteRestartNote {
    $code = ([string]$global:Prefs.SiteCode).Trim()
    if ($script:Site.Active -or -not $code -or $code -eq $script:NotedSiteCode) { return }
    $script:NotedSiteCode = $code
    # The next start reads the environment and the launcher choice before the saved code.
    $active = Get-SuiteActiveSite
    $next = if ($active) { $active.SiteCode } else { $code }
    Add-LogLine ('Site {0} is saved. This session has no site data folder. Restart the tool to use the folder of site {1}.' -f $code, $next)
}

# Shows the saved site code and site server at the right end of the footer. The footer is read-only text.
function Update-FooterSite {
    Add-SiteRestartNote
    try { Update-SuiteFooter -Window $window -SiteCode ([string]$global:Prefs.SiteCode) -SiteServer ([string]$global:Prefs.SMSProvider) }
    catch { Write-ErrorLog ('The footer was not updated: {0}' -f $_.Exception.Message) }
}

function Add-LogLine {
    param([Parameter(Mandatory)][string]$Message)
    $ts = (Get-Date).ToString('HH:mm:ss')
    $line = '{0}  {1}' -f $ts, $Message
    if ([string]::IsNullOrWhiteSpace($txtLog.Text)) { $txtLog.Text = $line }
    else { $txtLog.AppendText([Environment]::NewLine + $line) }
    $txtLog.ScrollToEnd()
    try { Write-Log -Message $Message -Quiet } catch { $null = $_ }
}

function Set-StatusText {
    param([Parameter(Mandatory)][string]$Text)
    $txtStatus.Text = $Text
}

# The window shows a fixed text. The reason of a failure (the text of an exception) goes to the log file only.
function Write-ErrorLog {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Message)
    try { Write-Log -Message $Message -Level ERROR -Quiet } catch { $null = $_ }
}

# A window title in Title Case. The small words in the middle stay in lower case.
function ConvertTo-TitleCaseText {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $small = @('a', 'an', 'the', 'and', 'or', 'of', 'to', 'in', 'on', 'for', 'per', 'by', 'at', 'as', 'but', 'nor', 'with', 'from')
    $words = @($Text -split ' ')
    for ($i = 0; $i -lt $words.Count; $i++) {
        $word = $words[$i]
        if (-not $word -or ($i -gt 0 -and $small -contains $word)) { continue }
        # Each part of a word with a hyphen starts with a capital, as in Corrupt-Inventory. A part after a digit (32-bit) stays.
        $parts = @($word -split '-')
        for ($p = 0; $p -lt $parts.Count; $p++) {
            if (-not $parts[$p] -or ($p -gt 0 -and $word -notmatch '^[A-Za-z]')) { continue }
            $parts[$p] = $parts[$p].Substring(0, 1).ToUpperInvariant() + $parts[$p].Substring(1)
        }
        $words[$i] = $parts -join '-'
    }
    return ($words -join ' ')
}

# === Title-bar drag fallback: SuiteCommon owns the hook ===
Install-TitleBarDragFallback -Window $window

# === Theme (palette, sidebar, title bar, dialogs: SuiteCommon) ===
[void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Dark.Steel')

# The window has one surface and no view buttons. The saved window state keeps its ActiveView key, with the one value.
$script:ActiveView = 'Computers'

# Palette overrides for SuiteCommon: every window resource whose key starts with 'SuiteTheme.'
# (MainWindow.xaml). They keep the sidebar border and the inactive title bar at the contrast minimum.
$suiteBrushes = @{}
foreach ($key in @($window.Resources.Keys)) {
    if ($key -is [string] -and $key.StartsWith('SuiteTheme.')) { $suiteBrushes[$key.Substring(11)] = $window.Resources[$key] }
}

Initialize-SuiteTheme -Window $window `
    -IsDarkGetter { [bool]$global:Prefs['DarkMode'] } `
    -ActiveViewGetter { $script:ActiveView } `
    -ViewButtons @() `
    -LogLabel $lblLogOutput `
    -Brushes $suiteBrushes

$__startIsDark = [bool]$global:Prefs['DarkMode']
$toggleTheme.IsOn = $__startIsDark
$txtThemeLabel.Text = if ($__startIsDark) { 'Dark Theme' } else { 'Light Theme' }
Update-SidebarButtonTheme

# An action result notice is not modal: it stays open while the theme toggles. Every window that the main window owns takes the
# new theme with it, so that an open notice never shows the old colors.
function Update-OwnedWindowTheme {
    param([Parameter(Mandatory)][System.Windows.Window]$Window, [Parameter(Mandatory)][bool]$IsDark)
    foreach ($owned in @($Window.OwnedWindows)) {
        if ($owned -is [MahApps.Metro.Controls.MetroWindow]) { Set-DialogTheme -Dialog $owned -IsDark $IsDark }
    }
}

$toggleTheme.Add_Toggled({
    $isDark = [bool]$toggleTheme.IsOn
    if ($isDark) { [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Dark.Steel'); $txtThemeLabel.Text = 'Dark Theme' }
    else         { [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Light.Blue'); $txtThemeLabel.Text = 'Light Theme' }
    Update-OwnedWindowTheme -Window $window -IsDark $isDark
    $global:Prefs['DarkMode'] = $isDark
    Save-ChPreferences -Prefs $global:Prefs
    Update-SidebarButtonTheme
    Update-TitleBarBrushes
    Add-LogLine ('Theme: {0}' -f $(if ($isDark) { 'dark' } else { 'light' }))
})

# === Crash handlers ===
$global:__crashLog = Join-Path $__txDir ('ClientHealth-crash-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$global:__writeCrash = {
    param($Source, $Exception)
    try {
        $lines = @(('=== ' + $Source + ' @ ' + (Get-Date -Format 'o') + ' ==='))
        $lines += ('Type   : ' + $Exception.GetType().FullName)
        $lines += ('Message: ' + $Exception.Message)
        if ($Exception -is [System.Management.Automation.IContainsErrorRecord] -and $Exception.ErrorRecord.InvocationInfo) { $lines += ('At     : ' + $Exception.ErrorRecord.InvocationInfo.PositionMessage) }
        $lines += ([string]$Exception.StackTrace).Split([Environment]::NewLine)
        [System.IO.File]::AppendAllText($global:__crashLog, (($lines -join [Environment]::NewLine) + [Environment]::NewLine))
    } catch { $null = $_ }
}
$window.Dispatcher.Add_UnhandledException({ param($s, $e) & $global:__writeCrash 'DispatcherUnhandledException' $e.Exception; $e.Handled = $false })
[AppDomain]::CurrentDomain.Add_UnhandledException({ param($s, $e) & $global:__writeCrash 'AppDomainUnhandledException' ([Exception]$e.ExceptionObject) })

# === State ===
$script:IsBusy         = $false
# A scan or a repair runs in the background. WorkKind is 'Scan', 'Repair' or '' (no work). ActionRun holds the open repair run.
$script:WorkKind       = ''
$script:ActionRun      = $null
# Actions are off at each start. The switch is not saved.
$script:ActionsEnabled = $false
# The action log is a store of the site (ClientHealth-actions.log); with no site it is Logs\ClientHealth-actions.log.
$script:ActionLogPath  = ''
$script:Credential     = $null
$script:AllCheck       = @()
$script:RunCheckId     = @()
$script:Latest         = @{}
$script:ResultList     = New-Object -TypeName 'System.Collections.Generic.List[object]'
$script:ResultNotices  = 0
$script:WindowClosing  = $false
$script:CloseChoice    = 'Wait'
$script:ClosedWithOpenRun = $false
$script:OwnsProcess    = $false
$script:BgRunspace     = $null
$script:BgPowerShell   = $null
$script:BgInvokeHandle = $null
$script:BgTimer        = $null
$script:BgState        = $null
$script:BgTitle        = ''
$script:BgOnDone       = $null
$script:BgGraveyard    = @()
$script:StatusCellStyle = $null

# The target kinds, in the order of the box.
$script:TargetKinds = @('This Computer', 'Computer Names', 'List File', 'AD Group', 'OU')

# The target kind of the choice (the radio buttons), as the name in TargetKinds.
function Get-TargetKindName {
    param([bool]$Names, [bool]$List, [bool]$Group, [bool]$Ou)
    if ($Names) { return 'Computer Names' }
    if ($List)  { return 'List File' }
    if ($Group) { return 'AD Group' }
    if ($Ou)    { return 'OU' }
    return 'This Computer'
}

# The text that a result status shows in a cell of the matrix.
$script:CellText = @{
    Healthy = 'Pass'; Repaired = 'Pass'
    Issue = 'Fail'; RepairFailed = 'Fail'
    RebootRequired = 'Restart'; Available = 'On demand'
    NotRun = 'Not run'; Error = 'Error'; Unreachable = 'Offline'
}

# === Pure helpers (no control, no window: the tests cut them out of this script) ===

function Get-CellText {
    param([AllowEmptyString()][string]$Status)
    if ($script:CellText.ContainsKey($Status)) { return [string]$script:CellText[$Status] }
    return $Status
}

# The computer names of a text: separated by a comma, a semicolon, a space or a new line. A name appears once.
function ConvertTo-ComputerNameList {
    param([AllowEmptyString()][string]$Text)
    $listName = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($strName in @($Text -split '[,;\s]+')) {
        $strTrim = $strName.Trim().Trim('"')
        if ($strTrim.Length -eq 0) { continue }
        if (-not ($listName | Where-Object { $_ -ieq $strTrim })) { $listName.Add($strTrim) }
    }
    return $listName.ToArray()
}

# The number of computers that run at the same time: 1 to 256. A text that is not in the range gives 32.
function Get-ThrottleValue {
    param([AllowEmptyString()][string]$Text)
    $intValue = 32
    if (-not [int]::TryParse($Text.Trim(), [ref]$intValue) -or $intValue -lt 1 -or $intValue -gt 256) { return 32 }
    return $intValue
}

# Reads the target boxes into the arguments of Resolve-ClientHealthTarget. Returns IsValid, Message (a fixed text for
# the person) and Target (the hashtable). An empty Target means this computer.
function Get-TargetSetting {
    param(
        [Parameter(Mandatory)][string]$Kind,
        [AllowEmptyString()][string]$Text = '',
        [AllowEmptyString()][string]$Server = '',
        [bool]$IncludeDisabled = $false,
        [bool]$ChildOUs = $true,
        [bool]$UseAlternate = $false,
        [AllowNull()][pscredential]$Credential = $null
    )
    $hashTarget = @{ Server = $Server.Trim(); IncludeDisabled = $IncludeDisabled; Credential = $null }
    $strMessage = ''
    if ($UseAlternate) {
        if ($null -eq $Credential) { return [pscustomobject]@{ IsValid = $false; Message = 'Select Set Credential to give the alternate credential, or clear the box.'; Target = $null } }
        $hashTarget['Credential'] = $Credential
    }
    $strText = $Text.Trim()
    switch ($Kind) {
        'Computer Names' {
            $arrName = @(ConvertTo-ComputerNameList -Text $strText)
            if ($arrName.Count -eq 0) { $strMessage = 'Enter one or more computer names.' } else { $hashTarget['ComputerName'] = $arrName }
        }
        'List File' {
            $strPath = $strText.Trim('"')
            if ($strPath.Length -eq 0 -or -not (Test-Path -LiteralPath $strPath -PathType Leaf)) { $strMessage = 'Select a list file that exists.' } else { $hashTarget['ListPath'] = $strPath }
        }
        'AD Group' {
            if ($strText.Length -eq 0) { $strMessage = 'Enter the name or the distinguished name of the AD group.' } else { $hashTarget['ADGroup'] = $strText }
        }
        'OU' {
            if ($strText.Length -eq 0) { $strMessage = 'Enter the distinguished name of the OU, for example OU=Workstations,DC=contoso,DC=com.' }
            else { $hashTarget['SearchBase'] = $strText; $hashTarget['SearchScope'] = $(if ($ChildOUs) { 'Subtree' } else { 'OneLevel' }) }
        }
    }
    if ($strMessage) { return [pscustomobject]@{ IsValid = $false; Message = $strMessage; Target = $null } }
    return [pscustomobject]@{ IsValid = $true; Message = ''; Target = $hashTarget }
}

# The row filter of the matrix. Search holds the name of the computer and the text of its findings.
function Get-FilterExpression {
    param([AllowEmptyString()][string]$Text = '', [bool]$OnlyFinding = $false)
    $listPart = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $strText = $Text.Trim()
    if ($strText.Length -gt 0) {
        # Escape the characters that RowFilter treats as special in a LIKE pattern.
        $strSafe = ($strText.Replace("'", "''") -replace '([\[\]\*%])', '[$1]')
        $listPart.Add(("Search LIKE '*{0}*'" -f $strSafe))
    }
    if ($OnlyFinding) { $listPart.Add('HasFinding = True') }
    return ($listPart -join ' AND ')
}

# The findings of one computer: every result that is not a pass, one paragraph for each.
function Get-DetailText {
    param([Parameter(Mandatory)][string]$Computer, [AllowNull()][object[]]$Row)
    $arrOpen = @($Row | Where-Object { $null -ne $_ -and $_.ComputerName -eq $Computer -and @('Healthy', 'Repaired') -notcontains $_.Status } | Sort-Object -Property 'CheckId')
    $listLine = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($objResult in $arrOpen) {
        $strLine = '{0}: {1}. {2}' -f $objResult.Check, (Get-CellText -Status ([string]$objResult.Status)), $objResult.Finding
        $strFix = [string]$objResult.ProposedFix
        # A manual fix starts with 'Manual: '. It gets one label, not two.
        if ($strFix.StartsWith('Manual: ')) { $strLine = '{0} Manual Fix: {1}' -f $strLine, $strFix.Substring(8) }
        elseif ($strFix) { $strLine = '{0} Fix: {1}' -f $strLine, $strFix }
        $listLine.Add($strLine)
    }
    if ($listLine.Count -eq 0) { $listLine.Add('Every check passed.') }
    return ('{0}{1}{2}' -f $Computer, [Environment]::NewLine, ($listLine -join [Environment]::NewLine))
}

# The text of a check in the Repair column of the Checks grid.
function Get-CheckRepairText {
    param([Parameter(Mandatory)]$Check)
    if ($Check.CanRepair -and -not [string]::IsNullOrEmpty([string]$Check.RepairDescription)) { return [string]$Check.RepairDescription }
    $objManual = $Check.PSObject.Properties['ManualAction']
    if ($null -ne $objManual -and -not [string]::IsNullOrEmpty([string]$objManual.Value)) { return ('Manual: {0}' -f $objManual.Value) }
    return 'No repair.'
}

# The description of a check, with the notes for an on-demand check and for a check that is not available.
function Get-CheckDescriptionText {
    param([Parameter(Mandatory)]$Check)
    $strText = [string]$Check.Description
    if (-not $Check.Default) { $strText = ('{0} On Demand: not ticked by default.' -f $strText) }
    if (-not $Check.Available) { $strText = ('{0} Not Available: {1}' -f $strText, $Check.UnavailableReason) }
    return $strText
}

# === The gate of the actions ===
# A repair needs the switch, an idle window and at least one ticked computer. A dry run changes nothing: it needs an idle window
# and a ticked computer only.
function Test-RepairReady {
    param([bool]$ActionsEnabled, [bool]$IsBusy, [int]$TickedCount)
    return [bool]($ActionsEnabled -and -not $IsBusy -and $TickedCount -gt 0)
}
function Test-DryRunReady {
    param([bool]$IsBusy, [int]$TickedCount)
    return [bool](-not $IsBusy -and $TickedCount -gt 0)
}

# The text of the confirmation: what the run does, then one line for each check and its fix.
function Get-ConfirmMessage {
    param([bool]$DryRun, [AllowNull()][string[]]$Line)
    $strIntro = $(if ($DryRun) { 'Dry run on the ticked computers. The repair scripts report what they would change. They change nothing.' } else { 'Repair every finding on the ticked computers. The repair scripts change the computers.' })
    return ('{0}{1}{1}{2}' -f $strIntro, [Environment]::NewLine, (@($Line | Where-Object { $null -ne $_ }) -join [Environment]::NewLine))
}

# The text of the banner of the confirmation: the count and the names (the first five).
function Get-ConfirmCountText {
    param([Parameter(Mandatory)][string[]]$Computer)
    $arrName = @($Computer)
    if ($arrName.Count -eq 1) { return ('This action targets 1 computer: {0}' -f $arrName[0]) }
    $strList = (@($arrName | Select-Object -First 5) -join ', ')
    if ($arrName.Count -gt 5) { $strList = ('{0}, and {1} more' -f $strList, ($arrName.Count - 5)) }
    return ('This action targets {0} computers: {1}' -f $arrName.Count, $strList)
}

# The text of the close warning for the work that is still open.
function Get-CloseWarningText {
    param([Parameter(Mandatory)][ValidateSet('Scan', 'DryRun', 'Repair')][string]$Kind, [string]$ActionId = '')
    if ($Kind -eq 'DryRun') {
        return 'A dry run is still running. A dry run changes nothing. Select Wait to keep the tool open, or Close Anyway to stop it.'
    }
    if ($Kind -eq 'Repair') {
        return ("A repair is still running (action {0}). Close Anyway stops the wait. The repair can stop before it is complete, and the result is not known. The action log gets a CLOSED line for it.{1}Select Wait to keep the tool open." -f $ActionId, [Environment]::NewLine)
    }
    return 'A scan is still running. A scan changes nothing. Select Wait to keep the tool open, or Close Anyway to stop it.'
}

# === The action log ===
# One STARTED line when a repair or a dry run begins, and one result line when it ends. The ID ties the two lines together.
function New-ActionId {
    return [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
}

# The path of the action log. With an active site it is ClientHealth-actions.log in the tool folder of the site. With no site it
# is ClientHealth-actions.log in the Logs folder beside the script.
function Resolve-ClientHealthActionLogPath {
    param([Parameter(Mandatory)][string]$ToolRoot, $Site = $null, [switch]$Create)
    $strLegacy = Join-Path -Path (Join-Path -Path $ToolRoot -ChildPath 'Logs') -ChildPath 'ClientHealth-actions.log'
    if ($Site -and $Site.Active) {
        return (Resolve-SuiteToolPath -Site $Site -Name 'ClientHealth-actions.log' -LegacyPath $strLegacy -File -Create:$Create)
    }
    if ($Create.IsPresent) { [void][System.IO.Directory]::CreateDirectory((Split-Path -Path $strLegacy -Parent)) }
    return $strLegacy
}

function New-ActionRecord {
    param(
        [Parameter(Mandatory)][string]$Action,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][bool]$DryRun,
        [Parameter(Mandatory)][ValidateSet('STARTED', 'OK', 'FAILED', 'CLOSED')][string]$Outcome,
        [Parameter(Mandatory)][string]$ActionId,
        [Parameter(Mandatory)][string]$Summary,
        [string[]]$Step = @(),
        [string[]]$Detail = @(),
        [string]$Account = ''
    )
    if (-not $Account) { $Account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name }
    return [pscustomobject]@{
        StartedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); ActionId = $ActionId; Account = $Account; ComputerName = $Computer
        Action = $Action; Mode = $(if ($DryRun) { 'Dry Run' } else { 'Run' }); Outcome = $Outcome; Summary = $Summary
        Steps = @($Step); Detail = @($Detail)
    }
}

# One line of fields, then one indented line for each step. The detail lines (the raw reasons) go to the file only.
function ConvertTo-ActionLogLine {
    param([Parameter(Mandatory)]$Record, [switch]$IncludeDetail)
    $scriptLine = { param($objValue) ([regex]::Replace([string]$objValue, '[\x00-\x1F\x7F]+', ' ')).Trim() }
    $arrField = @($Record.StartedAt, $Record.ActionId, $Record.Account, $Record.ComputerName, $Record.Action, $Record.Mode, $Record.Outcome, $Record.Summary) | ForEach-Object { & $scriptLine $_ }
    $arrField -join ' | '
    foreach ($strStep in @($Record.Steps)) { '    {0}' -f (& $scriptLine $strStep) }
    if ($IncludeDetail.IsPresent) {
        foreach ($strDetail in @($Record.Detail | Where-Object { $null -ne $_ })) { '    Detail: {0}' -f (& $scriptLine $strDetail) }
    }
}

function Write-ActionLog {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Record)
    $strFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($strFull))
    $strText = (@(ConvertTo-ActionLogLine -Record $Record -IncludeDetail) -join "`r`n") + "`r`n"
    $arrByte = (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false).GetBytes($strText)
    # Another instance of the tool can write the file at the same time. The file is opened with shared write access, and a
    # failed open is tried again, so that no audit line is lost.
    # Windows PowerShell opens the file with the right to append data only, so that two writers cannot overwrite each other.
    # PowerShell 7 has no such constructor, and its append mode does the same.
    $boolAppendRight = ($null -ne [System.IO.FileStream].GetConstructor(@([string], [System.IO.FileMode], [System.Security.AccessControl.FileSystemRights], [System.IO.FileShare], [int], [System.IO.FileOptions])))
    for ($intTry = 1; $intTry -le 5; $intTry++) {
        $objStream = $null
        try {
            if ($boolAppendRight) {
                $objStream = New-Object -TypeName 'System.IO.FileStream' -ArgumentList $strFull, ([System.IO.FileMode]::Append), ([System.Security.AccessControl.FileSystemRights]::AppendData), ([System.IO.FileShare]::ReadWrite), 4096, ([System.IO.FileOptions]::None)
            } else {
                $objStream = New-Object -TypeName 'System.IO.FileStream' -ArgumentList $strFull, ([System.IO.FileMode]::Append), ([System.IO.FileAccess]::Write), ([System.IO.FileShare]::ReadWrite)
            }
            $objStream.Write($arrByte, 0, $arrByte.Length)
            $objStream.Flush()
            break
        } catch [System.IO.IOException] {
            if ($intTry -eq 5) { throw }
            Start-Sleep -Milliseconds (50 * $intTry)
        } finally {
            if ($null -ne $objStream) { $objStream.Dispose() }
        }
    }
    return $strFull
}

# The result line of a repair or a dry run, from the rows that the engine returned. A row of the check after a repair (Mode Check)
# is not counted. The run did not succeed when a row failed, had an error or could not be reached.
function Get-RepairSummary {
    param([AllowNull()][object[]]$Row, [bool]$DryRun = $false)
    $arrRow = @($Row | Where-Object { $null -ne $_ -and @('Repair', 'WhatIf') -contains [string]$_.Mode })
    # A repair that left the issue or did not run is not done. A dry run that did not run is not done either.
    $arrNotDone = @('RepairFailed', 'Error', 'Unreachable', 'NotRun')
    if (-not $DryRun) { $arrNotDone += 'Issue' }
    $arrBad = @($arrRow | Where-Object { $arrNotDone -contains [string]$_.Status })
    $intComputer = @($arrRow | Select-Object -ExpandProperty 'ComputerName' -Unique).Count
    $strVerb = $(if ($DryRun) { 'Dry Run' } else { 'Repair' })
    $strSummary = '{0} of {1} ended. {2}, {3} not done.' -f $strVerb, (Get-ClientHealthCountText -Count $intComputer -Noun 'computer'), (Get-ClientHealthCountText -Count $arrRow.Count -Noun 'result'), $arrBad.Count
    $arrStep = @($arrRow | ForEach-Object { '{0}: {1}: {2}' -f $_.ComputerName, $_.Check, (Get-CellText -Status ([string]$_.Status)) })
    $arrDetail = @($arrBad | ForEach-Object { '{0}: {1}: {2}' -f $_.ComputerName, $_.Check, $_.Finding })
    return [pscustomobject]@{ Succeeded = ($arrBad.Count -eq 0); Summary = $strSummary; Steps = $arrStep; Detail = $arrDetail; Count = $arrRow.Count; Failed = $arrBad.Count }
}

# The warnings about the repair source in the rows of a repair or a dry run: the Component Store check writes 'Warning: ...' at the end of its
# message when the image is of another build. Each text appears once.
function Get-SourceWarningText {
    param([AllowNull()][object[]]$Row)
    $listWarning = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($objRow in @($Row | Where-Object { $null -ne $_ })) {
        $m = [regex]::Match([string]$objRow.Finding, 'Warning: (?<text>.+)$')
        if ($m.Success -and -not $listWarning.Contains($m.Groups['text'].Value)) { $listWarning.Add($m.Groups['text'].Value) }
    }
    return $listWarning.ToArray()
}

# True when the script runs as the process of its own: started with -File, as the suite launcher does.
function Test-ScriptOwnsProcess {
    param([AllowEmptyString()][string]$ScriptPath, [AllowNull()][string[]]$CommandLineArgs)
    if ([string]::IsNullOrWhiteSpace($ScriptPath)) { return $false }
    $arrArg = @($CommandLineArgs | Where-Object { $null -ne $_ })
    try { $strWanted = [System.IO.Path]::GetFullPath($ScriptPath) } catch { return $false }
    for ($intIndex = 0; $intIndex -lt $arrArg.Count; $intIndex++) {
        $strArg = [string]$arrArg[$intIndex]
        $strValue = $null
        if ($strArg -match '^[-/]f(i(l(e)?)?)?:(?<value>.+)$') { $strValue = $Matches['value'] }
        elseif ($strArg -match '^[-/]f(i(l(e)?)?)?$' -and ($intIndex + 1) -lt $arrArg.Count) { $strValue = [string]$arrArg[$intIndex + 1] }
        if ($null -eq $strValue) { continue }
        try { $strFound = [System.IO.Path]::GetFullPath($strValue.Trim('"')) } catch { return $false }
        # The first -File parameter is the script of the process. A later one is an argument of the script.
        return [string]::Equals($strFound, $strWanted, [System.StringComparison]::OrdinalIgnoreCase)
    }
    return $false
}

# The values of the Options dialog. All are optional. With an SMS Provider and a site code, the client checks read the
# expected client version, management point and install source from the site. The footer shows the site for the suite.
function Test-ConnectionSetting {
    param([AllowEmptyString()][string]$SiteCode = '', [AllowEmptyString()][string]$SiteServer = '')
    $listError = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $strCode = $SiteCode.Trim().ToUpperInvariant()
    $strServer = $SiteServer.Trim()
    if ($strCode.Length -gt 0 -and $strCode -notmatch '^[A-Z0-9]{3}$') { $listError.Add('The site code has three letters or digits.') }
    if ($strServer.Length -gt 0 -and $strServer -notmatch '^[A-Za-z0-9]([A-Za-z0-9\-\.]{0,251}[A-Za-z0-9])?$') { $listError.Add('The SMS Provider is a computer name or a fully qualified domain name.') }
    return [pscustomobject]@{ IsValid = ($listError.Count -eq 0); Errors = $listError.ToArray(); SiteCode = $strCode; SiteServer = $strServer }
}

$script:ActionLogPath = Resolve-ClientHealthActionLogPath -ToolRoot $PSScriptRoot -Site $script:Site -Create

# === Data: the checks list and the matrix ===
# Two-way binding needs a DataTable. The matrix has one row for each computer and one column for each check. The columns come
# from the check files at run time: a file added to the Checks folder adds a column, a removed file drops it.
$tblCheck = New-Object -TypeName 'System.Data.DataTable'
[void]$tblCheck.Columns.Add('Selected', [bool])
[void]$tblCheck.Columns.Add('Id', [string])
[void]$tblCheck.Columns.Add('Name', [string])
[void]$tblCheck.Columns.Add('Description', [string])
[void]$tblCheck.Columns.Add('Repair', [string])
[void]$tblCheck.Columns.Add('Tip', [string])
$lstChecks.ItemsSource = $tblCheck.DefaultView

$tblMatrix = New-Object -TypeName 'System.Data.DataTable'
$gridMatrix.ItemsSource = $tblMatrix.DefaultView

function Initialize-CheckList {
    # Reads the Checks folder. A check that was ticked or cleared before keeps its state.
    param([hashtable]$Keep = @{})
    $script:CheckListLoading = $true
    try {
        $script:AllCheck = @(Get-ClientHealthCheck -Id 'All')
        $tblCheck.Rows.Clear()
        foreach ($objCheck in $script:AllCheck) {
            $boolSelected = [bool]$objCheck.Default
            if ($Keep.ContainsKey([string]$objCheck.Id)) { $boolSelected = [bool]$Keep[[string]$objCheck.Id] }
            $strDescription = Get-CheckDescriptionText -Check $objCheck
            $strRepair = Get-CheckRepairText -Check $objCheck
            [void]$tblCheck.Rows.Add($boolSelected, [string]$objCheck.Id, [string]$objCheck.Name, $strDescription, $strRepair, ('{0}{1}Repair: {2}' -f $strDescription, [Environment]::NewLine, $strRepair))
        }
    }
    finally { $script:CheckListLoading = $false }
    # The matrix has one column for each ticked check (Update-Matrix is defined below, and runs only after the script has read it).
    Update-Matrix -KeepSelection
}

# A tick in the Checks list adds or removes the column of that check in the matrix.
$script:CheckListLoading = $false
$tblCheck.Add_ColumnChanged({
    param($objSource, $e)
    if (($e.Column.ColumnName -eq 'Selected') -and -not $script:CheckListLoading -and -not $script:IsBusy) { Update-Matrix -KeepSelection }
})

# The style of a check cell: the colors by the text of the cell (the text always says the result, so the color is no more than a help).
# The colors are light tints that keep the theme text readable on both themes. A selected cell keeps the theme highlight.
function Get-StatusCellStyle {
    if ($script:StatusCellStyle) { return $script:StatusCellStyle }
    $strBinding = '{Binding Content.Text, RelativeSource={RelativeSource Self}}'
    $hashTint = [ordered]@{ 'Pass' = '#4028A745'; 'Fail' = '#40FFC107'; 'Restart' = '#40FFC107'; 'Error' = '#40DC3545'; 'Offline' = '#40DC3545'; 'Not run' = '#40808080'; 'On demand' = '#40808080' }
    $strTrigger = ($hashTint.GetEnumerator() | ForEach-Object { '<DataTrigger Binding="{0}" Value="{1}"><Setter Property="Background" Value="{2}"/></DataTrigger>' -f $strBinding, $_.Key, $_.Value }) -join ''
    $strStyle = '<Style xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="DataGridCell"><Style.Triggers>{0}<Trigger Property="IsSelected" Value="True"><Setter Property="Background" Value="{{DynamicResource MahApps.Brushes.Highlight}}"/><Setter Property="Foreground" Value="{{DynamicResource MahApps.Brushes.IdealForeground}}"/></Trigger></Style.Triggers></Style>' -f $strTrigger
    $objStyle = [System.Windows.Markup.XamlReader]::Parse($strStyle)
    $objStyle.BasedOn = $window.FindResource('GridCellStyle')
    $script:StatusCellStyle = $objStyle
    return $objStyle
}

function New-StatusColumn {
    # A read-only text column for one check, with the result colors and the finding as the tooltip.
    param([Parameter(Mandatory)][int]$Index, [Parameter(Mandatory)][string]$Header)
    $objElementStyle = New-Object -TypeName 'System.Windows.Style' -ArgumentList @([System.Windows.Controls.TextBlock], $window.FindResource('GridCellTextStyle'))
    $objTip = New-Object -TypeName 'System.Windows.Data.Binding' -ArgumentList @(('[T{0}]' -f $Index))
    $objElementStyle.Setters.Add((New-Object -TypeName 'System.Windows.Setter' -ArgumentList @([System.Windows.FrameworkElement]::ToolTipProperty, $objTip)))
    $objColumn = New-Object -TypeName 'System.Windows.Controls.DataGridTextColumn'
    $objColumn.Header = $Header
    # A long header wraps, so that many checks fit side by side.
    $objColumn.HeaderTemplate = [System.Windows.Markup.XamlReader]::Parse('<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><TextBlock Text="{Binding}" TextWrapping="Wrap" MaxWidth="90"/></DataTemplate>')
    $objColumn.Binding = New-Object -TypeName 'System.Windows.Data.Binding' -ArgumentList @(('[C{0}]' -f $Index))
    $objColumn.ElementStyle = $objElementStyle
    $objColumn.CellStyle = Get-StatusCellStyle
    $objColumn.SortMemberPath = ('C{0}' -f $Index)
    $objColumn.IsReadOnly = $true
    $objColumn.Width = New-Object -TypeName 'System.Windows.Controls.DataGridLength' -ArgumentList @([double]1, [System.Windows.Controls.DataGridLengthUnitType]::Auto)
    $objColumn.MinWidth = 70
    $objColumn.MaxWidth = 140
    return $objColumn
}

function Get-RepairRowIndex {
    # The newest results with an automatic repair, grouped by computer in one pass. Update-MatrixCore reads this for each
    # computer, so a search of all results for each computer would make the work grow with the square of the computers.
    $hashIndex = @{}
    foreach ($objRow in @($script:Latest.Values)) {
        if ($objRow.CanRepair -and $objRow.Status -ne 'Available') {
            $strKey = [string]$objRow.ComputerName
            if (-not $hashIndex.ContainsKey($strKey)) { $hashIndex[$strKey] = New-Object -TypeName 'System.Collections.Generic.List[object]' }
            $hashIndex[$strKey].Add($objRow)
        }
    }
    return $hashIndex
}

function Add-ResultRow {
    # A result for the same computer and check replaces the older one in the matrix.
    param([AllowNull()][object[]]$Row)
    foreach ($objRow in @($Row | Where-Object { $null -ne $_ })) {
        $script:ResultList.Add($objRow)
        $script:Latest[('{0}|{1}' -f $objRow.ComputerName, $objRow.CheckId)] = $objRow
        # The reason of a failure goes to the log file only. The window shows fixed text.
        if (-not [string]::IsNullOrEmpty([string]$objRow.Reason)) {
            try { Write-Log -Message ('{0}: {1}: {2}' -f $objRow.ComputerName, $objRow.Check, $objRow.Reason) -Quiet } catch { $null = $_ }
        }
    }
}

function Update-Matrix {
    # -KeepSelection keeps the ticks of the person. Without it, every computer with a repairable finding is ticked.
    # The flag of a bulk change is cleared also when the build stops with an error.
    param([switch]$KeepSelection)
    try { Update-MatrixCore -KeepSelection:$KeepSelection }
    finally { $script:BulkTick = $false }
}

function Update-MatrixCore {
    param([switch]$KeepSelection)
    $script:BulkTick = $true
    $hashTick = @{}
    if ($KeepSelection) { foreach ($objRow in $tblMatrix.Rows) { $hashTick[[string]$objRow['Computer']] = [bool]$objRow['Selected'] } }
    $gridMatrix.ItemsSource = $null
    # The two fixed columns (Repair, Computer) stay. The Connection column and the check columns after them go.
    while ($gridMatrix.Columns.Count -gt 2) { $gridMatrix.Columns.RemoveAt(2) }
    $tblMatrix.DefaultView.RowFilter = ''
    $tblMatrix.Rows.Clear()
    $tblMatrix.Columns.Clear()
    $txtDetail.Text = 'Select a computer to read its findings.'

    $arrRun = @($script:AllCheck | Where-Object { $script:RunCheckId -contains $_.Id })
    $arrLine = @()
    if ($script:ResultList.Count -gt 0) { $arrLine = @(ConvertTo-ClientHealthMatrix -Result $script:ResultList.ToArray() -Check $arrRun) }
    # One column for each ticked check, in the order of the Checks folder, as the matrix of the proof of concept window. The columns exist
    # from the start and follow the ticks of the Checks list, so a scan fills them.
    $hashTicked = @{}
    foreach ($objRow in $tblCheck.Rows) { $hashTicked[[string]$objRow['Id']] = [bool]$objRow['Selected'] }
    $arrCheckId = @($script:AllCheck | Where-Object { $hashTicked.ContainsKey([string]$_.Id) -and $hashTicked[[string]$_.Id] } | ForEach-Object { [string]$_.Id })

    [void]$tblMatrix.Columns.Add('Selected', [bool])
    [void]$tblMatrix.Columns.Add('CanRepair', [bool])
    [void]$tblMatrix.Columns.Add('HasFinding', [bool])
    [void]$tblMatrix.Columns.Add('Computer', [string])
    [void]$tblMatrix.Columns.Add('Search', [string])
    # A computer that does not answer, or where the account is not an administrator, has a Connection result and no check result. The
    # Connection column comes first, as in the proof of concept window, so that such a computer has a finding in the matrix.
    $arrColumnId = @($arrCheckId)
    if (($arrLine.Count -gt 0) -and ($null -ne $arrLine[0].PSObject.Properties['Connection'])) { $arrColumnId = @('Connection') + $arrColumnId }
    for ($i = 0; $i -lt $arrColumnId.Count; $i++) {
        [void]$tblMatrix.Columns.Add(('C{0}' -f $i), [string])
        [void]$tblMatrix.Columns.Add(('T{0}' -f $i), [string])
        $strHeader = [string]$arrColumnId[$i]
        $objCheck = $script:AllCheck | Where-Object { $_.Id -eq $arrColumnId[$i] } | Select-Object -First 1
        if ($null -ne $objCheck) { $strHeader = [string]$objCheck.ColumnTitle }
        $gridMatrix.Columns.Add((New-StatusColumn -Index $i -Header $strHeader))
    }
    if ($arrLine.Count -eq 0) { $script:BulkTick = $false; $gridMatrix.ItemsSource = $tblMatrix.DefaultView; return }

    $hashRepairRow = Get-RepairRowIndex
    foreach ($objLine in $arrLine) {
        $strComputer = [string]$objLine.ComputerName
        $boolCanRepair = $hashRepairRow.ContainsKey($strComputer)
        $boolSelected = $boolCanRepair
        if ($hashTick.ContainsKey($strComputer)) { $boolSelected = $boolCanRepair -and $hashTick[$strComputer] }
        $listSearch = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $listSearch.Add($strComputer)
        $boolFinding = $false
        $objNew = $tblMatrix.NewRow()
        $objNew['Selected'] = $boolSelected
        $objNew['CanRepair'] = $boolCanRepair
        $objNew['Computer'] = $strComputer
        for ($i = 0; $i -lt $arrColumnId.Count; $i++) {
            $objResult = $script:Latest[('{0}|{1}' -f $strComputer, $arrColumnId[$i])]
            if ($null -eq $objResult) { continue }
            $strText = Get-CellText -Status ([string]$objResult.Status)
            $objNew[('C{0}' -f $i)] = $strText
            $objNew[('T{0}' -f $i)] = [string]$objResult.Finding
            if (@('Pass', 'On demand') -notcontains $strText) {
                $boolFinding = $true
                $listSearch.Add(('{0} {1} {2}' -f $objResult.Check, $strText, $objResult.Finding))
            }
        }
        # A check that ran but has no column (it is unticked now) still counts for the finding of the computer.
        foreach ($strRunId in @($arrRun | ForEach-Object { [string]$_.Id } | Where-Object { $arrColumnId -notcontains $_ })) {
            $objHidden = $script:Latest[('{0}|{1}' -f $strComputer, $strRunId)]
            if ($null -eq $objHidden) { continue }
            $strHidden = Get-CellText -Status ([string]$objHidden.Status)
            if (@('Pass', 'On demand') -notcontains $strHidden) {
                $boolFinding = $true
                $listSearch.Add(('{0} {1} {2}' -f $objHidden.Check, $strHidden, $objHidden.Finding))
            }
        }
        $objNew['HasFinding'] = $boolFinding
        $objNew['Search'] = ($listSearch -join ' ')
        $tblMatrix.Rows.Add($objNew)
    }
    $script:BulkTick = $false
    $gridMatrix.ItemsSource = $tblMatrix.DefaultView
}

function Update-Filter {
    if ($tblMatrix.Columns.Count -eq 0) { return }
    try { $tblMatrix.DefaultView.RowFilter = (Get-FilterExpression -Text ([string]$txtFilter.Text) -OnlyFinding ([bool]$chkOnlyFindings.IsChecked)) }
    catch { $tblMatrix.DefaultView.RowFilter = '' }
}

function Update-Detail {
    $objView = $gridMatrix.SelectedItem
    if ($null -eq $objView) { $txtDetail.Text = 'Select a computer to read its findings.'; return }
    $txtDetail.Text = Get-DetailText -Computer ([string]$objView['Computer']) -Row @($script:Latest.Values)
}

function Get-TickedComputer {
    if ($tblMatrix.Columns.Count -eq 0) { return @() }
    return @($tblMatrix.Rows | Where-Object { [bool]$_['Selected'] } | ForEach-Object { [string]$_['Computer'] })
}

# === Control state ===
# The boxes of the targets are on while the window is idle, as in the proof of concept window. A box takes its choice when it gets the focus.
function Update-TargetControl {
    $idle = -not $script:IsBusy
    foreach ($objBox in @($rbLocal, $rbNames, $rbList, $rbGroup, $rbOu, $txtNames, $txtList, $txtGroup, $txtOu, $btnBrowse, $chkChildOUs, $chkDisabled, $txtServer)) { $objBox.IsEnabled = $idle }
}

# The Repair button is on for a repair (the switch is on) or, with Dry Run ticked, for a dry run. A dry run changes nothing.
function Test-RepairButtonReady {
    param([bool]$ActionsEnabled, [bool]$DryRun, [bool]$IsBusy, [int]$TickedCount)
    if ($DryRun) { return (Test-DryRunReady -IsBusy $IsBusy -TickedCount $TickedCount) }
    return (Test-RepairReady -ActionsEnabled $ActionsEnabled -IsBusy $IsBusy -TickedCount $TickedCount)
}

function Update-ControlState {
    $idle = -not $script:IsBusy
    $intTicked = @(Get-TickedComputer).Count
    $chkAltCred.IsEnabled  = $idle
    $btnSetCred.IsEnabled  = $idle -and [bool]$chkAltCred.IsChecked
    Update-TargetControl
    $btnScan.IsEnabled     = $idle
    $chkDryRun.IsEnabled   = $idle
    $btnRepair.IsEnabled   = Test-RepairButtonReady -ActionsEnabled $script:ActionsEnabled -DryRun ([bool]$chkDryRun.IsChecked) -IsBusy $script:IsBusy -TickedCount $intTicked
    $btnCancelWork.IsEnabled = [bool]($script:IsBusy -and $script:BgState -and -not [bool]$script:BgState['Cancel'])
    $btnExport.IsEnabled   = $idle -and $script:ResultList.Count -gt 0
    $txtFilter.IsEnabled   = $idle
    $chkOnlyFindings.IsEnabled = $idle
    $btnTickFindings.IsEnabled = $idle -and $tblMatrix.Rows.Count -gt 0
    $btnClearTicks.IsEnabled   = $idle -and $tblMatrix.Rows.Count -gt 0
    $btnChecksAll.IsEnabled    = $idle
    $btnChecksNone.IsEnabled   = $idle
    $btnChecksReload.IsEnabled = $idle
    $txtThrottle.IsEnabled     = $idle
    $txtComponentSource.IsEnabled = $idle
    $btnSourceFile.IsEnabled   = $idle
    $btnSourceFolder.IsEnabled = $idle
    $chkSourceCopy.IsEnabled   = $idle
    $lstChecks.IsEnabled       = $idle
    $toggleActions.IsEnabled   = $idle
}

# A tick in the matrix changes the Repair and Dry Run buttons.
$script:BulkTick = $false
$tblMatrix.Add_ColumnChanged({ param($s, $e) if (($e.Column.ColumnName -eq 'Selected') -and -not $script:BulkTick) { Update-ControlState } })

function Update-StatusBarSummary {
    $parts = @()
    if ($tblMatrix.Rows.Count -gt 0) {
        $intFinding = @($tblMatrix.Rows | Where-Object { [bool]$_['HasFinding'] }).Count
        $parts += ('{0}, {1} with a finding' -f (Get-ClientHealthCountText -Count $tblMatrix.Rows.Count -Noun 'computer'), $intFinding)
    } else {
        $parts += 'Choose the computers and select Scan'
    }
    $parts += $(if ($script:ActionsEnabled) { 'actions on' } else { 'read only' })
    if ($script:IsBusy) { $parts += ('{0} runs' -f $script:WorkKind.ToLowerInvariant()) }
    Set-StatusText ($parts -join '   |   ')
}

# === Background work ===
function Initialize-BgRunspace {
    if ($script:BgRunspace -and $script:BgRunspace.RunspaceStateInfo.State -eq 'Opened') { return }
    $script:BgRunspace = New-SuiteBgRunspace -ModulePath $__modulePath -LogPath $script:ToolLogPath
}

function Stop-BackgroundWork {
    $script:BgGraveyard = @(Stop-SuiteBgWork -PowerShell $script:BgPowerShell -Timer $script:BgTimer -Graveyard $script:BgGraveyard)
    $script:BgTimer = $null
    $script:BgPowerShell = $null
    $script:BgInvokeHandle = $null
}

# Runs one piece of work in the background runspace and calls OnDone on the window thread when it ends. Work receives
# ($A, $State) and must set $State.Done in a finally block. The State hashtable is the one that the engine reads (Step, Log, Cancel).
function Start-BackgroundWork {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][scriptblock]$Work,
        [Parameter(Mandatory)][hashtable]$Arguments,
        [Parameter(Mandatory)][scriptblock]$OnDone
    )
    Initialize-BgRunspace
    Stop-BackgroundWork
    $script:BgState = [hashtable]::Synchronized(@{
            Step = $Step; Done = $false; Result = $null; ErrorMsg = $null; Reason = ''; Cancel = $false
            Log = [System.Collections.ArrayList]::Synchronized((New-Object -TypeName 'System.Collections.ArrayList'))
        })
    $script:BgOnDone = $OnDone
    $script:IsBusy = $true
    Update-ControlState
    $script:BgTitle = $Title
    $barProgress.Visibility = [System.Windows.Visibility]::Visible
    $barProgress.IsIndeterminate = $true
    $btnCancelWork.IsEnabled = $true
    Set-StatusText ('{0}... {1}' -f $Title, $Step)

    $script:BgPowerShell = [powershell]::Create()
    $script:BgPowerShell.Runspace = $script:BgRunspace
    [void]$script:BgPowerShell.AddScript($Work).AddArgument($Arguments).AddArgument($script:BgState)
    $script:BgInvokeHandle = $script:BgPowerShell.BeginInvoke()
    $script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:BgTimer.Add_Tick({
        if ($script:BgState -and -not $script:BgState.Done -and -not [bool]$script:BgState['Cancel']) { Set-StatusText ('{0}... {1}' -f $script:BgTitle, [string]$script:BgState.Step) }
        if ($script:BgState -and $script:BgState.Done) {
            $script:BgTimer.Stop()
            try { [void]$script:BgPowerShell.EndInvoke($script:BgInvokeHandle) } catch { $null = $_ }
            try { $script:BgPowerShell.Dispose() } catch { $null = $_ }
            $script:BgPowerShell   = $null
            $script:BgInvokeHandle = $null
            $barProgress.IsIndeterminate = $false
            $barProgress.Visibility = [System.Windows.Visibility]::Hidden
            $script:IsBusy = $false
            Update-ControlState
            & $script:BgOnDone $script:BgState
        }
    })
    $script:BgTimer.Start()
}

# Waits until the background work has ended, or until the time is over. Returns $true when the work has ended.
function Wait-BackgroundWorkEnd {
    param([int]$Seconds = 30)
    $dtmLimit = (Get-Date).AddSeconds($Seconds)
    while (($null -ne $script:BgState) -and (-not [bool]$script:BgState['Done']) -and ((Get-Date) -lt $dtmLimit)) { Start-Sleep -Milliseconds 250 }
    return (($null -eq $script:BgState) -or [bool]$script:BgState['Done'])
}

# Cancel asks the engine to stop. The run stops before the next check, and a check that runs now finishes. A repair changes the
# computers, so it is never cut off in the middle: the run ends by itself and its result shows.
function Invoke-CancelWork {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Asks the running work to stop at its next step.')]
    param()
    if (-not $script:IsBusy -or -not $script:BgState) { return }
    $script:BgState['Cancel'] = $true
    $btnCancelWork.IsEnabled = $false
    Add-LogLine 'Cancel requested. The run stops before the next check. A check that runs now finishes.'
    Set-StatusText 'Cancel requested. The run stops before the next check. A check that runs now finishes first.'
}
$btnCancelWork.Add_Click({ Invoke-CancelWork })

# The expected values of the client checks, as saved in Options. The module reads the empty ones from the site.
function Get-ChSiteArgument {
    return @{
        SmsProvider = [string]$global:Prefs.SMSProvider
        SiteCode = [string]$global:Prefs.SiteCode
        InstallSource = [string]$global:Prefs.InstallSource
        ClientVersion = [string]$global:Prefs.ClientVersion
        WantedSiteCode = [string]$global:Prefs.WantedSiteCode
    }
}

# The worker of a scan and of a repair. It runs in the background runspace, where the module is loaded.
$script:WorkScript = {
    param($A, $State)
    try {
        $arrAllCheck = @(Get-ClientHealthCheck -Id 'All')
        $hashSite = Get-ClientHealthSiteValue -Site $A.Site -Credential $A.Credential
        $hashRun = @{ Credential = $A.Credential; ThrottleLimit = $A.ThrottleLimit; State = $State; Site = $hashSite }
        $listOut = New-Object -TypeName 'System.Collections.Generic.List[object]'
        if ($A.Kind -eq 'Scan') {
            $State['Step'] = 'Building the target list.'
            $hashTarget = $A.Target
            $arrTarget = @(Resolve-ClientHealthTarget @hashTarget)
            $boolAsked = $hashTarget.ContainsKey('ComputerName') -or $hashTarget.ContainsKey('ListPath') -or $hashTarget.ContainsKey('ADGroup') -or $hashTarget.ContainsKey('SearchBase')
            if ($boolAsked -and $arrTarget.Count -eq 0) { $State['Reason'] = 'NoTarget'; throw 'The target source returned no computer.' }
            $State['Step'] = ('{0} target computers.' -f [Math]::Max(1, $arrTarget.Count))
            $arrCheck = @($arrAllCheck | Where-Object { $A.CheckId -contains $_.Id })
            foreach ($objRow in @(Invoke-ClientHealthScan -ComputerName $arrTarget -Check $arrCheck @hashRun)) { $listOut.Add($objRow) }
        } else {
            $arrRepair = @()
            $hashSource = $A.Source
            $arrStoreRow = @($A.Rows | Where-Object { $_.CheckId -eq 'ComponentStore' })
            $arrOtherRow = @($A.Rows | Where-Object { $_.CheckId -ne 'ComponentStore' })
            if ($hashSource -and $hashSource.Source -and $arrStoreRow.Count -gt 0) {
                # The source belongs to the Component Store check only. A source on this computer goes to each target first. A dry run
                # copies nothing, because a dry run changes nothing: this computer reads the source for each target instead.
                $hashGroup = @{}
                $hashDryWarning = @{}
                $State['SourceCopied'] = [System.Collections.ArrayList]::Synchronized((New-Object -TypeName 'System.Collections.ArrayList'))
                try {
                    if ($hashSource.Copy -and -not $A.WhatIf) {
                        $arrTargetName = @($arrStoreRow | Where-Object { -not $_.Local } | ForEach-Object { $_.ComputerName } | Select-Object -Unique)
                        $hashCopy = Copy-ClientHealthSource -Source $hashSource.Source -ComputerName $arrTargetName -Credential $A.Credential -FolderName $hashSource.FolderName -State $State
                        foreach ($objRow in $arrStoreRow) {
                            $strKey = ([string]$objRow.ComputerName).ToLowerInvariant()
                            $strPath = $hashSource.Source
                            if (-not $objRow.Local) { $strPath = [string]$hashCopy.Path[$strKey] }
                            if (-not $strPath) {
                                $strWhy = [string]$hashCopy.Failed[$strKey]
                                if (-not $strWhy) { $strWhy = 'No copy was made.' }
                                $objCheck = $arrAllCheck | Where-Object { $_.Id -eq 'ComponentStore' } | Select-Object -First 1
                                $arrRepair += @(New-ClientHealthResult -ComputerName $objRow.ComputerName -Check $objCheck -Mode 'Repair' -Status 'NotRun' -ExitCode 3 -Finding 'The source was not copied to this computer. The log file has the reason.' -Reason $strWhy -Local $objRow.Local)
                                continue
                            }
                            if (-not $hashGroup.ContainsKey($strPath)) { $hashGroup[$strPath] = New-Object -TypeName 'System.Collections.Generic.List[object]' }
                            $hashGroup[$strPath].Add($objRow)
                        }
                    } elseif ($A.WhatIf -and $hashSource.Copy) {
                        # The target runs the dry run with no source. A row of this computer reads the source where it is.
                        $objStoreCheck = $arrAllCheck | Where-Object { $_.Id -eq 'ComponentStore' } | Select-Object -First 1
                        $objDry = Test-ClientHealthCopiedSource -Source $hashSource.Source -Row @($arrStoreRow | Where-Object { -not $_.Local }) -Check $objStoreCheck -Credential $A.Credential -ThrottleLimit $A.ThrottleLimit
                        $arrRepair += @($objDry.Failed)
                        $hashDryWarning = $objDry.Warning
                        if (@($objDry.Pass).Count -gt 0) { $hashGroup[''] = New-Object -TypeName 'System.Collections.Generic.List[object]'; foreach ($objRow in @($objDry.Pass)) { $hashGroup[''].Add($objRow) } }
                        $arrLocalRow = @($arrStoreRow | Where-Object { $_.Local })
                        if ($arrLocalRow.Count -gt 0) { $hashGroup[[string]$hashSource.Source] = New-Object -TypeName 'System.Collections.Generic.List[object]'; foreach ($objRow in $arrLocalRow) { $hashGroup[[string]$hashSource.Source].Add($objRow) } }
                    } else {
                        $strPath = $hashSource.Source
                        $hashGroup[$strPath] = New-Object -TypeName 'System.Collections.Generic.List[object]'
                        foreach ($objRow in $arrStoreRow) { $hashGroup[$strPath].Add($objRow) }
                    }
                    foreach ($strPath in @($hashGroup.Keys)) {
                        $hashStoreRun = @{} + $hashRun
                        if ($strPath) { $hashStoreRun['CheckParameter'] = @{ ComponentStore = @{ Source = $strPath } } }
                        $arrRepair += @(Invoke-ClientHealthRepair -Result ($hashGroup[$strPath].ToArray()) -Check $arrAllCheck @hashStoreRun -WhatIf:$A.WhatIf -Confirm:$false)
                    }
                    # The warning of the read of the source goes to the row of the computer, where the window finds it.
                    foreach ($objDone in @($arrRepair | Where-Object { $_.CheckId -eq 'ComponentStore' -and $hashDryWarning.ContainsKey(([string]$_.ComputerName).ToLowerInvariant()) })) {
                        $objDone.Finding = ('{0} Warning: {1}' -f ([string]$objDone.Finding).TrimEnd(), $hashDryWarning[([string]$objDone.ComputerName).ToLowerInvariant()])
                    }
                } finally {
                    $arrCopied = @($State['SourceCopied'])
                    if ($arrCopied.Count -gt 0) {
                        $hashLeft = Remove-ClientHealthSource -ComputerName $arrCopied -Credential $A.Credential -State $State
                        if ($hashLeft.Count -gt 0) { $State['SourceLeft'] = @($hashLeft.Keys) }
                    }
                }
                if ($arrOtherRow.Count -gt 0) { $arrRepair += @(Invoke-ClientHealthRepair -Result $arrOtherRow -Check $arrAllCheck @hashRun -WhatIf:$A.WhatIf -Confirm:$false) }
            } else {
                $arrRepair = @(Invoke-ClientHealthRepair -Result $A.Rows -Check $arrAllCheck @hashRun -WhatIf:$A.WhatIf -Confirm:$false)
            }
            foreach ($objRow in $arrRepair) { $listOut.Add($objRow) }
            if ((-not $A.WhatIf) -and $arrRepair.Count -gt 0 -and -not [bool]$State['Cancel']) {
                # The check after the repair replaces the rows of the repaired checks on the computers that are not this one.
                $State['Step'] = 'Check after the repair.'
                $arrDoneCheckId = @($arrRepair | ForEach-Object { $_.CheckId } | Select-Object -Unique)
                $arrDoneName = @($arrRepair | Where-Object { -not $_.Local } | ForEach-Object { $_.ComputerName } | Select-Object -Unique)
                foreach ($objCheck in @($arrAllCheck | Where-Object { $arrDoneCheckId -contains $_.Id })) {
                    foreach ($objRow in @(Invoke-ClientHealthCheckRun -Check $objCheck -ComputerName $arrDoneName -Mode 'Check' -Credential $A.Credential -ThrottleLimit $A.ThrottleLimit -Site $hashSite)) { $listOut.Add($objRow) }
                }
            }
        }
        $State['Result'] = $listOut.ToArray()
    }
    catch {
        $State.ErrorMsg = [string]$_.Exception.Message
        if ($_.Exception.Data -and $_.Exception.Data.Contains('RawText')) { $State.ToolMessage = $State.ErrorMsg; $State.ErrorMsg = [string]$_.Exception.Data['RawText'] }
    }
    finally { $State.Done = $true }
}

# === Scan ===
function Get-RunFailureText {
    # The window shows a fixed text. The reason goes to the log file only.
    param([Parameter(Mandatory)][string]$Title, $State)
    if ($State.ErrorMsg) { Write-ErrorLog ('{0} failed: {1}' -f $Title, $State.ErrorMsg) }
    $strText = $(if ($State.ToolMessage) { [string]$State.ToolMessage } elseif ($State.Reason -eq 'NoTarget') { 'The target source returned no computer. Check the target.' } else { 'The run stopped. The log file has the reason.' })
    Add-LogLine ('{0}: {1}' -f $Title, $strText)
    Set-StatusText $strText
    return $strText
}

function Invoke-Scan {
    if ($script:IsBusy) { return }
    $strKind = Get-TargetKindName -Names ([bool]$rbNames.IsChecked) -List ([bool]$rbList.IsChecked) -Group ([bool]$rbGroup.IsChecked) -Ou ([bool]$rbOu.IsChecked)
    $strText = switch ($strKind) { 'Computer Names' { [string]$txtNames.Text } 'List File' { [string]$txtList.Text } 'AD Group' { [string]$txtGroup.Text } 'OU' { [string]$txtOu.Text } default { '' } }
    $setting = Get-TargetSetting -Kind $strKind -Text $strText -Server ([string]$txtServer.Text) `
        -IncludeDisabled ([bool]$chkDisabled.IsChecked) -ChildOUs ([bool]$chkChildOUs.IsChecked) -UseAlternate ([bool]$chkAltCred.IsChecked) -Credential $script:Credential
    if (-not $setting.IsValid) {
        Add-LogLine ('Scan: {0}' -f $setting.Message)
        Set-StatusText $setting.Message
        [void](Show-ThemedMessage -Owner $window -Title 'Targets' -Message $setting.Message -Icon Warn)
        return
    }
    $arrCheckId = @($tblCheck.Rows | Where-Object { [bool]$_['Selected'] } | ForEach-Object { [string]$_['Id'] })
    if ($arrCheckId.Count -eq 0) {
        Add-LogLine 'Scan: no check is ticked.'
        Set-StatusText 'Tick one or more checks in the Checks list.'
        [void](Show-ThemedMessage -Owner $window -Title 'Checks' -Message 'Tick one or more checks in the Checks list.' -Icon Warn)
        return
    }
    $intThrottle = Get-ThrottleValue -Text ([string]$txtThrottle.Text)
    $txtThrottle.Text = [string]$intThrottle
    $global:Prefs['ThrottleLimit'] = $intThrottle
    $global:Prefs['Server'] = ([string]$txtServer.Text).Trim()
    Save-ChPreferences -Prefs $global:Prefs
    $script:RunCheckId = $arrCheckId
    $script:WorkKind = 'Scan'
    Add-LogLine ('Scan: {0}, {1} at the same time.' -f (Get-ClientHealthCountText -Count $arrCheckId.Count -Noun 'check'), (Get-ClientHealthCountText -Count $intThrottle -Noun 'computer'))
    Start-BackgroundWork -Title 'Scanning' -Step 'Starting.' -Work $script:WorkScript `
        -Arguments @{ Kind = 'Scan'; Site = (Get-ChSiteArgument); Target = $setting.Target; CheckId = $arrCheckId; Credential = $setting.Target['Credential']; ThrottleLimit = $intThrottle } `
        -OnDone {
            param($State)
            $script:WorkKind = ''
            $script:Latest.Clear()
            $script:ResultList.Clear()
            Add-ResultRow -Row @($State.Result)
            Update-Matrix
            Update-Filter
            Update-ControlState
            if ($State.ErrorMsg) { [void](Show-ThemedMessage -Owner $window -Title 'Scan' -Message (Get-RunFailureText -Title 'Scan' -State $State) -Icon Error); return }
            $intFinding = @($tblMatrix.Rows | Where-Object { [bool]$_['HasFinding'] }).Count
            $strCancel = $(if ($State.Cancel) { ' Cancelled before the end.' } else { '' })
            Add-LogLine ('Scan ended. {0}, {1} with a finding.{2}' -f (Get-ClientHealthCountText -Count $tblMatrix.Rows.Count -Noun 'computer'), $intFinding, $strCancel)
            Update-StatusBarSummary
        }
}

# === Repair and dry run ===
# Every repair follows the same path: the switch must be on, a dialog names the computers, the person picks Run or Dry Run, the
# work runs in the background, and the result goes to the window log, the tool log and the action log. A dry run changes nothing.
function Set-ActionsEnabled {
    param([Parameter(Mandatory)][bool]$Enabled)
    $script:ActionsEnabled = $Enabled
    Add-LogLine $(if ($Enabled) { 'Actions on. A repair asks for a confirmation and offers a dry run. Action log: ' + $script:ActionLogPath } else { 'Actions off. The tool only reads.' })
    Update-ControlState
    Update-StatusBarSummary
}
$toggleActions.Add_Toggled({ Set-ActionsEnabled -Enabled ([bool]$toggleActions.IsOn) })

# The action log line comes first, in its own try. A failure of the window log does not drop it.
function Write-ActionResult {
    param([Parameter(Mandatory)]$Record)
    $logError = ''
    try { $null = Write-ActionLog -Path $script:ActionLogPath -Record $Record }
    catch { $logError = [string]$_.Exception.Message }
    try {
        foreach ($line in @(ConvertTo-ActionLogLine -Record $Record)) { Add-LogLine $line }
        if ($logError) {
            Write-ErrorLog ('The action log could not be written: {0}' -f $logError)
            foreach ($detailLine in @($Record.Detail)) { if ($detailLine) { Write-ErrorLog ('Detail of {0}: {1}' -f $Record.ActionId, $detailLine) } }
            Add-LogLine 'The action log could not be written. The log file has the reason.'
        }
    }
    catch { Write-Log -Message ('The window log could not show an action result: {0}' -f $_.Exception.Message) -Level ERROR -Quiet }
}

function Invoke-Repair {
    param([switch]$DryRun)
    # The Dry Run box turns the Repair button into a dry run.
    if ([bool]$chkDryRun.IsChecked) { $DryRun = [switch]$true }
    $intTicked = @(Get-TickedComputer).Count
    if ($DryRun) { if (-not (Test-DryRunReady -IsBusy $script:IsBusy -TickedCount $intTicked)) { return } }
    elseif (-not (Test-RepairReady -ActionsEnabled $script:ActionsEnabled -IsBusy $script:IsBusy -TickedCount $intTicked)) { return }
    [void]$gridMatrix.CommitEdit()
    if ([bool]$chkAltCred.IsChecked -and ($null -eq $script:Credential)) {
        Set-StatusText 'Set the credential, or clear the box for an alternate credential.'
        [void](Show-ThemedMessage -Owner $window -Title 'Credential' -Message 'The box for an alternate credential is ticked, but no credential is set. Set the credential, or clear the box.' -Icon Warn)
        return
    }
    $arrComputer = @(Get-TickedComputer)
    $hashRepairRow = Get-RepairRowIndex
    $arrRow = @($arrComputer | ForEach-Object { if ($hashRepairRow.ContainsKey([string]$_)) { $hashRepairRow[[string]$_] } })
    if ($arrRow.Count -eq 0) {
        Set-StatusText 'The ticked computers have no repairable finding.'
        return
    }
    $listLine = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($objGroup in @($arrRow | Group-Object -Property 'Check')) {
        $objCheck = $script:AllCheck | Where-Object { $_.Name -eq $objGroup.Name } | Select-Object -First 1
        $strFix = $(if ($null -ne $objCheck) { [string]$objCheck.RepairDescription } else { '' })
        $listLine.Add(('{0} on {1}: {2}' -f $objGroup.Name, (Get-ClientHealthCountText -Count $objGroup.Count -Noun 'computer'), $strFix))
    }
    # The repair source of the Component Store check (the box in the Checks group). It matters only when a ticked computer has that finding.
    $hashSource = $null
    if (@($arrRow | Where-Object { $_.CheckId -eq 'ComponentStore' }).Count -gt 0) {
        $source = Get-ClientHealthSourceSetting -Path ([string]$txtComponentSource.Text) -CopyFromThisComputer ([bool]$chkSourceCopy.IsChecked)
        if (-not $source.IsValid) {
            Add-LogLine ('Repair: {0}' -f $source.Message)
            Set-StatusText $source.Message
            [void](Show-ThemedMessage -Owner $window -Title 'Component Store Repair Source' -Message $source.Message -Icon Warn)
            return
        }
        if ($source.Source) {
            $hashSource = @{ Source = $source.Source; Copy = [bool]$source.Copy; FolderName = ('ClientHealthSource-{0}' -f [System.Guid]::NewGuid().ToString('N').Substring(0, 8)) }
            if ($source.Copy -and $DryRun) { $strSourceLine = ('Repair source: {0}. A dry run does not copy it. This computer reads it and compares its images with each target.' -f $source.Source) }
            elseif ($source.Copy) { $strSourceLine = ('Repair source: {0}. The app copies it to each target first and removes the copy after the run.' -f $source.Source) }
            else { $strSourceLine = ('Repair source: {0}, on each target.' -f $source.Source) }
            $listLine.Add($strSourceLine)
        }
    }
    $boolDry = [bool]$DryRun
    # A dry run asks for a confirmation too, as in the proof of concept window. The dialog of a dry run has no Run button.
    $strChoice = Show-ActionConfirmDialog -Title 'Confirm Action' -Message (Get-ConfirmMessage -DryRun $boolDry -Line @($listLine)) -Computer $arrComputer -DryRun:$boolDry
    if ($strChoice -eq 'Cancel') { Add-LogLine ('{0}: cancelled in the confirmation. Nothing was changed.' -f $(if ($boolDry) { 'Dry run' } else { 'Repair' })); return }
    $boolDry = ($strChoice -eq 'DryRun')
    $strActionId = New-ActionId
    $strComputerField = $(if ($arrComputer.Count -eq 1) { $arrComputer[0] } else { '{0} computers' -f $arrComputer.Count })
    $strAlternate = $(if ([bool]$chkAltCred.IsChecked) { 'Alternate credential: yes.' } else { 'Alternate credential: no.' })
    $script:ActionRun = [pscustomobject]@{ ActionId = $strActionId; Action = 'Repair'; ComputerName = $strComputerField; DryRun = $boolDry; StartedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }
    $recStart = New-ActionRecord -Action 'Repair' -Computer $strComputerField -DryRun $boolDry -Outcome 'STARTED' -ActionId $strActionId -Summary 'The run started.' -Step (@($strAlternate) + @($listLine))
    Write-ActionResult -Record $recStart
    $intThrottle = Get-ThrottleValue -Text ([string]$txtThrottle.Text)
    $script:WorkKind = 'Repair'
    $objCredential = $(if ([bool]$chkAltCred.IsChecked) { $script:Credential } else { $null })
    Start-BackgroundWork -Title $(if ($boolDry) { 'Dry Run' } else { 'Repairing' }) -Step 'Starting.' -Work $script:WorkScript `
        -Arguments @{ Kind = 'Repair'; Site = (Get-ChSiteArgument); Rows = $arrRow; Source = $hashSource; WhatIf = $boolDry; Credential = $objCredential; ThrottleLimit = $intThrottle } `
        -OnDone {
            param($State)
            $run = $script:ActionRun
            $script:ActionRun = $null
            $script:WorkKind = ''
            Add-ResultRow -Row @($State.Result)
            Update-Matrix -KeepSelection
            Update-Filter
            Update-ControlState
            Update-StatusBarSummary
            if ($State.SourceLeft) { Add-LogLine ('The copy of the source stays on {0}. Remove the folder ClientHealthSource-* below the Windows folder.' -f (@($State.SourceLeft) -join ', ')) }
            if ($State.ErrorMsg) {
                Write-ErrorLog ('Repair failed: {0}' -f $State.ErrorMsg)
                $recFail = New-ActionRecord -Action 'Repair' -Computer $run.ComputerName -DryRun $run.DryRun -Outcome 'FAILED' -ActionId $run.ActionId -Summary 'The run stopped. The log file has the reason.' -Detail @([string]$State.ErrorMsg)
                Write-ActionResult -Record $recFail
                Show-ActionResultNotice -Title 'Repair Failed' -Message 'The run stopped. The log file has the reason.' -Icon Error
                return
            }
            $sum = Get-RepairSummary -Row @($State.Result) -DryRun $run.DryRun
            $arrWarning = @(Get-SourceWarningText -Row @($State.Result))
            foreach ($strWarning in $arrWarning) { Add-LogLine ('Warning: {0}' -f $strWarning) }
            $recEnd = New-ActionRecord -Action 'Repair' -Computer $run.ComputerName -DryRun $run.DryRun -Outcome $(if ($sum.Succeeded) { 'OK' } else { 'FAILED' }) -ActionId $run.ActionId -Summary $sum.Summary -Step $sum.Steps -Detail $sum.Detail
            Write-ActionResult -Record $recEnd
            $strTitle = $(if ($run.DryRun) { 'Dry Run Result' } else { 'Repair Result' })
            $strNotice = ('{0} Action ID {1}.' -f $sum.Summary, $run.ActionId)
            if ($arrWarning.Count -gt 0) { $strNotice = ('{0} Warning: {1}' -f $strNotice, ($arrWarning -join ' ')) }
            Show-ActionResultNotice -Title $strTitle -Message $strNotice -Icon $(if ($sum.Succeeded -and $arrWarning.Count -eq 0) { 'Info' } else { 'Error' })
        }
}
$btnRepair.Add_Click({ Invoke-Repair })
$chkDryRun.Add_Click({ Update-ControlState })
$btnScan.Add_Click({ Invoke-Scan })

# === Export ===
function Invoke-Export {
    if ($script:ResultList.Count -eq 0) { Add-LogLine 'Export: scan first.'; return }
    try {
        $dlgSave = New-Object -TypeName 'Microsoft.Win32.SaveFileDialog'
        $dlgSave.Filter = 'HTML and CSV Report (*.html)|*.html|CSV Only (*.csv)|*.csv'
        $dlgSave.FileName = ('ClientHealth-{0}' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
        $strDefault = Get-ClientHealthDefaultReportPath
        if (-not (Test-Path -LiteralPath $strDefault)) { [void](New-Item -Path $strDefault -ItemType Directory -Force) }
        $dlgSave.InitialDirectory = $strDefault
        if (-not $dlgSave.ShowDialog($window)) { return }
        $arrFormat = $(if ($dlgSave.FilterIndex -eq 2) { @('Csv') } else { @('Csv', 'Html') })
        $arrRun = @($script:AllCheck | Where-Object { $script:RunCheckId -contains $_.Id })
        $arrFile = @(Export-ClientHealthReport -Result $script:ResultList.ToArray() -Path $dlgSave.FileName -Format $arrFormat -Check $arrRun)
        Add-LogLine ('Report: {0}' -f ($arrFile -join '; '))
        Set-StatusText ('Report: {0}' -f ($arrFile -join '; '))
    }
    catch {
        Write-ErrorLog ('Export failed: {0}' -f $_.Exception.Message)
        Add-LogLine 'Export failed. The log file has the reason.'
        [void](Show-ThemedMessage -Owner $window -Title 'Export' -Message 'The report was not written. Check the folder and the file name. The log file has the reason.' -Icon Error)
    }
}
$btnExport.Add_Click({ Invoke-Export })

# === Events of the Targets, Credential and Checks groups ===
# A box takes its choice when it gets the focus, as in the proof of concept window.
$txtNames.Add_GotFocus({ $rbNames.IsChecked = $true })
$txtList.Add_GotFocus({ $rbList.IsChecked = $true })
$txtGroup.Add_GotFocus({ $rbGroup.IsChecked = $true })
$txtOu.Add_GotFocus({ $rbOu.IsChecked = $true })

$chkAltCred.Add_Click({
    $btnSetCred.IsEnabled = [bool]$chkAltCred.IsChecked
    if (-not [bool]$chkAltCred.IsChecked) { $script:Credential = $null; $txtCred.Text = 'Current Account'; Add-LogLine 'Alternate credential cleared.' }
})
$btnSetCred.Add_Click({
    # The credential stays in memory. The tool never writes it to a file.
    try { $objNew = Get-Credential -Message 'Alternate credential for WinRM and the AD search' } catch { $objNew = $null }
    if ($null -ne $objNew) { $script:Credential = $objNew; $txtCred.Text = [string]$objNew.UserName; Add-LogLine ('Alternate credential set for {0}. It stays in memory only.' -f $objNew.UserName) }
})
$btnBrowse.Add_Click({
    $dlgOpen = New-Object -TypeName 'Microsoft.Win32.OpenFileDialog'
    $dlgOpen.Filter = 'Computer Lists (*.txt;*.csv)|*.txt;*.csv|All Files (*.*)|*.*'
    if ($dlgOpen.ShowDialog($window)) { $rbList.IsChecked = $true; $txtList.Text = $dlgOpen.FileName }
})
$btnSourceFile.Add_Click({
    $dlgOpen = New-Object -TypeName 'Microsoft.Win32.OpenFileDialog'
    $dlgOpen.Filter = 'Windows Images (*.iso;*.wim;*.esd)|*.iso;*.wim;*.esd|All Files (*.*)|*.*'
    if ($dlgOpen.ShowDialog($window)) { $txtComponentSource.Text = $dlgOpen.FileName; $chkSourceCopy.IsChecked = $true }
})
$btnSourceFolder.Add_Click({
    $dlgFolder = New-Object -TypeName 'System.Windows.Forms.FolderBrowserDialog'
    try {
        $dlgFolder.Description = 'Choose the folder with the repair source, for example an extracted ISO.'
        if ($dlgFolder.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $txtComponentSource.Text = $dlgFolder.SelectedPath; $chkSourceCopy.IsChecked = $true }
    }
    finally { $dlgFolder.Dispose() }
})
$txtFilter.Add_TextChanged({ Update-Filter })
$chkOnlyFindings.Add_Click({ Update-Filter })
$btnTickFindings.Add_Click({
    $script:BulkTick = $true
    try { foreach ($objRow in $tblMatrix.Rows) { $objRow['Selected'] = [bool]$objRow['CanRepair'] -and [bool]$objRow['HasFinding'] } } finally { $script:BulkTick = $false }
    Update-ControlState
})
$btnClearTicks.Add_Click({
    $script:BulkTick = $true
    try { foreach ($objRow in $tblMatrix.Rows) { $objRow['Selected'] = $false } } finally { $script:BulkTick = $false }
    Update-ControlState
})
$gridMatrix.Add_SelectionChanged({ Update-Detail })

$btnChecksAll.Add_Click({
    $script:CheckListLoading = $true
    try { foreach ($objRow in $tblCheck.Rows) { $objRow['Selected'] = $true } } finally { $script:CheckListLoading = $false }
    Update-Matrix -KeepSelection
})
$btnChecksNone.Add_Click({
    $script:CheckListLoading = $true
    try { foreach ($objRow in $tblCheck.Rows) { $objRow['Selected'] = $false } } finally { $script:CheckListLoading = $false }
    Update-Matrix -KeepSelection
})
$btnChecksReload.Add_Click({
    $hashKeep = @{}
    foreach ($objRow in $tblCheck.Rows) { $hashKeep[[string]$objRow['Id']] = [bool]$objRow['Selected'] }
    Initialize-CheckList -Keep $hashKeep
    Add-LogLine ('{0} in the Checks folder.' -f (Get-ClientHealthCountText -Count $script:AllCheck.Count -Noun 'check'))
})

$btnOpenLog.Add_Click({
    if (-not (Test-Path -LiteralPath $script:ToolLogPath)) { Add-LogLine ('The log file does not exist yet: {0}' -f $script:ToolLogPath); return }
    try { Invoke-Item -LiteralPath $script:ToolLogPath -ErrorAction Stop; Add-LogLine ('Opened the log file: {0}' -f $script:ToolLogPath) }
    catch {
        Write-ErrorLog ('The log file cannot be opened: {0}' -f $_.Exception.Message)
        Add-LogLine 'The log file cannot be opened with the default program of Windows.'
    }
})

# === Options dialog ===
function Show-OptionsDialog {
    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Options" Width="640" Height="620"
    MinWidth="560" MinHeight="600"
    WindowStartupLocation="CenterOwner" TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1" ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!-- Contrast overrides, the same as in MainWindow.xaml: control borders need 3:1 and white title text 4.5:1. -->
            <SolidColorBrush x:Key="MahApps.Brushes.TextBox.Border" Color="#7F7F7F"/>
            <SolidColorBrush x:Key="MahApps.Brushes.WindowTitle.NonActive" Color="#595959"/>
            <!-- The one button template and the one button style, the same as in MainWindow.xaml. No color literal and
                 no Opacity: the colors come from the MahApps theme resources. -->
            <ControlTemplate x:Key="ThemedButtonTemplate" TargetType="Button">
                <Border Name="Bd"
                        Background="{TemplateBinding Background}"
                        BorderBrush="{TemplateBinding BorderBrush}"
                        BorderThickness="{TemplateBinding BorderThickness}"
                        SnapsToDevicePixels="True">
                    <ContentPresenter Name="Cp"
                                      HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                      VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                      Margin="{TemplateBinding Padding}"
                                      RecognizesAccessKey="True"
                                      SnapsToDevicePixels="True"/>
                </Border>
                <ControlTemplate.Triggers>
                    <MultiTrigger>
                        <MultiTrigger.Conditions>
                            <Condition Property="IsMouseOver" Value="True"/>
                            <Condition Property="IsEnabled" Value="True"/>
                        </MultiTrigger.Conditions>
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </MultiTrigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="Bd" Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>

            <Style x:Key="ThemedButtonStyle" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">

                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="Template" Value="{StaticResource ThemedButtonTemplate}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="HorizontalContentAlignment" Value="Center"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- A disabled text box shows dimmed text. WCAG 1.4.3 exempts a disabled control from the 4.5:1 rule, and the window tests require it to look dimmed. -->
            <Style TargetType="TextBox" BasedOn="{StaticResource MahApps.Styles.TextBox}">
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- The one secondary dialog style: a gray fill, the theme text color and a visible border. Cancel and every
                 other dialog button that is not the main answer use it. The primary dialog style is DialogAccentButton.
                 No other dialog button style sets a Background. -->
            <Style x:Key="DialogButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Gray10}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
            </Style>
            <!-- The accent fill is the accent base with white text. SuiteAccentButtonTemplate keeps it blue in hover and
                 pressed: each state is one darker step. -->
            <Style x:Key="DialogAccentButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteAccentButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.ThemeBackground}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
            <Style x:Key="CategoryRowStyle" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Height" Value="36"/>
                <Setter Property="HorizontalContentAlignment" Value="Left"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="FontSize" Value="13"/>
                <Setter Property="Margin" Value="0"/>
            </Style>
            <!-- Field titles are bold, the same in both themes. -->
            <Style x:Key="OptLabel" TargetType="TextBlock">
                <Setter Property="FontWeight" Value="Bold"/>
            </Style>
        </ResourceDictionary>
    </Window.Resources>
    <Grid>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="180"/>
            <ColumnDefinition Width="1"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Border Grid.Column="0" Grid.Row="0" Padding="6,12,0,12">
            <StackPanel>
                <Button x:Name="btnCatConnection" Content="Connection" Style="{StaticResource CategoryRowStyle}" ToolTip="Show the site settings and the expected client values."/>
                <Button x:Name="btnCatAbout"      Content="About"      Style="{StaticResource CategoryRowStyle}" ToolTip="Show the version, the author and the license of Client Health."/>
            </StackPanel>
        </Border>
        <Border Grid.Column="1" Grid.Row="0" Background="{DynamicResource MahApps.Brushes.Gray8}"/>
        <Grid Grid.Column="2" Grid.Row="0" Margin="20,16,20,16">
            <StackPanel x:Name="paneConnection" Visibility="Visible">
                <TextBlock Text="Configuration Manager Connection" Style="{StaticResource OptLabel}" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <TextBlock Text="SMS Provider (FQDN)" Style="{StaticResource OptLabel}" FontSize="14" FontWeight="Bold" Margin="0,4,0,2"/>
                <TextBox x:Name="txtSmsProvider" FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="For example sms01.example.com" AutomationProperties.Name="SMS Provider" ToolTip="Enter the fully qualified domain name of the SMS Provider computer. This is optional."/>
                <TextBlock Text="Site Code" Style="{StaticResource OptLabel}" FontSize="14" FontWeight="Bold" Margin="0,12,0,2"/>
                <TextBox x:Name="txtSiteCode" FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="For example XYZ. Optional." Width="240" HorizontalAlignment="Left" AutomationProperties.Name="Site Code" ToolTip="Enter the three-character site code of the site. This is optional."/>
                <TextBlock Text="Client Install Source" Style="{StaticResource OptLabel}" FontSize="14" FontWeight="Bold" Margin="0,12,0,2"/>
                <TextBox x:Name="txtInstallSource" FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="Empty: the folder on the site server" AutomationProperties.Name="Client Install Source" ToolTip="Enter the folder that has ccmsetup.exe. Leave it empty to use the client installation folder of the site server."/>
                <TextBlock Text="Client Version" Style="{StaticResource OptLabel}" FontSize="14" FontWeight="Bold" Margin="0,12,0,2"/>
                <TextBox x:Name="txtClientVersion" FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="Empty: the version of the site" Width="240" HorizontalAlignment="Left" AutomationProperties.Name="Client Version" ToolTip="Enter the client version that the computers must have. Leave it empty to use the client version of the site."/>
                <TextBlock Text="Wanted Client Site" Style="{StaticResource OptLabel}" FontSize="14" FontWeight="Bold" Margin="0,12,0,2"/>
                <TextBox x:Name="txtWantedSite" FontSize="12" Padding="6,4,6,4"
                         Controls:TextBoxHelper.Watermark="Empty: no site is wanted" Width="240" HorizontalAlignment="Left" AutomationProperties.Name="Wanted Client Site" ToolTip="Enter the site code that the clients must have. Leave it empty to keep each client on its assigned site."/>
                <TextBlock Text="Client Health connects to the computers with the Windows account that runs it, or with the alternate credential that you set in the left panel. It stores no password. With the SMS Provider and the site code, the client checks read the client version, the management point and the install source from the site. The footer of the suite shows the site. The account needs local administrator rights on each computer (WinRM). Only a repair makes changes."
                           FontSize="11" TextWrapping="Wrap" Margin="0,16,0,0"
                           Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>
            <StackPanel x:Name="paneAbout" Visibility="Collapsed">
                <TextBlock Text="About" Style="{StaticResource OptLabel}" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <TextBlock x:Name="txtAboutVersion" Text="Client Health v0.0.0" Style="{StaticResource OptLabel}" FontSize="13" FontWeight="SemiBold"/>
                <TextBlock Text="Check the health of the Configuration Manager client and of Windows on many computers, then repair the findings. Export the result as a CSV file and an HTML report."
                           FontSize="12" TextWrapping="Wrap" Margin="0,8,0,0"/>
                <TextBlock Text="Author: Jason Ulbright. License: MIT."
                           FontSize="11" Margin="0,16,0,0" Foreground="{DynamicResource MahApps.Brushes.Gray1}"/>
            </StackPanel>
        </Grid>
        <Border Grid.Row="1" Grid.ColumnSpan="3" Padding="16,12,16,12">
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="btnOk"     ToolTip="Save the settings and close the dialog." Content="OK"     Style="{StaticResource DialogAccentButton}" IsDefault="True"/>
                <Button x:Name="btnCancel" ToolTip="Close the dialog and discard the changes." Content="Cancel" Style="{StaticResource DialogButton}"        IsCancel="True"/>
            </StackPanel>
        </Border>
    </Grid>
</Controls:MetroWindow>
'@
    [xml]$dx = $dlgXaml
    $reader2 = New-Object System.Xml.XmlNodeReader $dx
    $dlg = [System.Windows.Markup.XamlReader]::Load($reader2)
    $dlg.Owner = $window
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg
    $btnCatConnection = $dlg.FindName('btnCatConnection')
    $btnCatAbout      = $dlg.FindName('btnCatAbout')
    $paneConnection   = $dlg.FindName('paneConnection')
    $paneAbout        = $dlg.FindName('paneAbout')
    $txtAboutVersion  = $dlg.FindName('txtAboutVersion')
    if ($txtAboutVersion) { $txtAboutVersion.Text = ($txtAboutVersion.Text -replace 'v[0-9][0-9\.]*[0-9]\s*$', ('v' + $script:AppVersion)) }
    $txtSiteCode    = $dlg.FindName('txtSiteCode')
    $txtSmsProvider = $dlg.FindName('txtSmsProvider')
    $txtInstallSource = $dlg.FindName('txtInstallSource')
    $txtClientVersion = $dlg.FindName('txtClientVersion')
    $txtWantedSite = $dlg.FindName('txtWantedSite')
    $btnOk          = $dlg.FindName('btnOk')
    $btnCancel      = $dlg.FindName('btnCancel')
    $txtSiteCode.Text    = [string]$global:Prefs.SiteCode
    if ($script:Site.Active) {
        # The launcher chooses the site. A tool that is open keeps its site until it restarts.
        $txtSiteCode.IsReadOnly = $true
        $txtSiteCode.ToolTip = 'Change the site in the AppPackager Suite Launcher, then restart this tool.'
    }
    $txtSmsProvider.Text = [string]$global:Prefs.SMSProvider
    $txtInstallSource.Text = [string]$global:Prefs.InstallSource
    $txtClientVersion.Text = [string]$global:Prefs.ClientVersion
    $txtWantedSite.Text = [string]$global:Prefs.WantedSiteCode
    $btnCatConnection.Add_Click({ $paneConnection.Visibility = [System.Windows.Visibility]::Visible; $paneAbout.Visibility = [System.Windows.Visibility]::Collapsed })
    $btnCatAbout.Add_Click({      $paneConnection.Visibility = [System.Windows.Visibility]::Collapsed; $paneAbout.Visibility = [System.Windows.Visibility]::Visible })
    $btnOk.Add_Click({
        $newSite = if ($script:Site.Active) { [string]$global:Prefs.SiteCode } else { [string]$txtSiteCode.Text }
        $check = Test-ConnectionSetting -SiteCode $newSite -SiteServer ([string]$txtSmsProvider.Text)
        $strVersion = ([string]$txtClientVersion.Text).Trim()
        if ($strVersion -and $strVersion -notmatch '^\d+(\.\d+){3}$') {
            [void](Show-ThemedMessage -Owner $dlg -Title 'Client Health' -Message 'The client version has four numbers, for example 5.00.9999.1000.' -Icon Warn)
            return
        }
        $strWantedSite = ([string]$txtWantedSite.Text).Trim().ToUpperInvariant()
        if ($strWantedSite -and $strWantedSite -notmatch '^[A-Z0-9]{3}$') {
            [void](Show-ThemedMessage -Owner $dlg -Title 'Client Health' -Message 'The wanted client site has three letters or digits.' -Icon Warn)
            return
        }
        if (-not $check.IsValid) {
            # The title differs from the owner title (Options), so the two windows are not confused.
            [void](Show-ThemedMessage -Owner $dlg -Title 'Client Health' -Message ($check.Errors -join [Environment]::NewLine) -Icon Warn)
            return
        }
        $global:Prefs.SiteCode    = $check.SiteCode
        $global:Prefs.SMSProvider = $check.SiteServer
        $global:Prefs.InstallSource = ([string]$txtInstallSource.Text).Trim()
        $global:Prefs.ClientVersion = $strVersion
        $global:Prefs.WantedSiteCode = $strWantedSite
        Save-ChPreferences -Prefs $global:Prefs
        $dlg.DialogResult = $true; $dlg.Close()
    })
    $btnCancel.Add_Click({ $dlg.DialogResult = $false; $dlg.Close() })
    [void]$dlg.ShowDialog()
    Update-StatusBarSummary
}
$btnOptions.Add_Click({ Show-OptionsDialog; Update-FooterSite })

function Show-ActionConfirmDialog {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][string[]]$Computer,
        [switch]$DryRun
    )
    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Confirm Action" Width="640" SizeToContent="Height" MinWidth="460"
    WindowStartupLocation="CenterOwner" TitleCharacterCasing="Normal"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1" ResizeMode="NoResize" ShowIconOnTitleBar="False">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!-- Contrast overrides, the same as in MainWindow.xaml: control borders need 3:1 and white title text 4.5:1. -->
            <SolidColorBrush x:Key="MahApps.Brushes.TextBox.Border" Color="#7F7F7F"/>
            <SolidColorBrush x:Key="MahApps.Brushes.WindowTitle.NonActive" Color="#595959"/>
            <!-- The one button template and the one button style, the same as in MainWindow.xaml. No color literal and
                 no Opacity: the colors come from the MahApps theme resources. -->
            <ControlTemplate x:Key="ThemedButtonTemplate" TargetType="Button">
                <Border Name="Bd"
                        Background="{TemplateBinding Background}"
                        BorderBrush="{TemplateBinding BorderBrush}"
                        BorderThickness="{TemplateBinding BorderThickness}"
                        SnapsToDevicePixels="True">
                    <ContentPresenter Name="Cp"
                                      HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                      VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                      Margin="{TemplateBinding Padding}"
                                      RecognizesAccessKey="True"
                                      SnapsToDevicePixels="True"/>
                </Border>
                <ControlTemplate.Triggers>
                    <MultiTrigger>
                        <MultiTrigger.Conditions>
                            <Condition Property="IsMouseOver" Value="True"/>
                            <Condition Property="IsEnabled" Value="True"/>
                        </MultiTrigger.Conditions>
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </MultiTrigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="Bd" Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>

            <Style x:Key="ThemedButtonStyle" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">

                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="Template" Value="{StaticResource ThemedButtonTemplate}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="HorizontalContentAlignment" Value="Center"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- A disabled text box shows dimmed text. WCAG 1.4.3 exempts a disabled control from the 4.5:1 rule, and the window tests require it to look dimmed. -->
            <Style TargetType="TextBox" BasedOn="{StaticResource MahApps.Styles.TextBox}">
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- The one secondary dialog style: a gray fill, the theme text color and a visible border. Cancel and every
                 other dialog button that is not the main answer use it. The primary dialog style is DialogAccentButton.
                 No other dialog button style sets a Background. -->
            <Style x:Key="DialogButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Gray10}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
            </Style>
            <!-- The accent fill is the accent base with white text. SuiteAccentButtonTemplate keeps it blue in hover and
                 pressed: each state is one darker step. -->
            <Style x:Key="DialogAccentButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteAccentButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.ThemeBackground}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="16,12,16,12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Border x:Name="bannerComputers" Grid.Row="0" Padding="10,6,10,6" Margin="0,4,0,12"
                Background="{DynamicResource MahApps.Brushes.Highlight}">
            <TextBlock x:Name="txtComputerCount" TextWrapping="Wrap" FontSize="13" FontWeight="SemiBold"
                       Foreground="{DynamicResource MahApps.Brushes.IdealForeground}"/>
        </Border>
        <TextBlock x:Name="txtActionMessage" Grid.Row="1" TextWrapping="Wrap" FontSize="13" Margin="0,0,0,12"/>
        <TextBlock Grid.Row="2" TextWrapping="Wrap" FontSize="11" Margin="0,0,0,16"
                   Foreground="{DynamicResource MahApps.Brushes.Gray1}"
                   Text="Dry Run shows what the repair scripts would change. It changes nothing. The action log records the result."/>
        <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="btnActionRun"    Content="Run"     Style="{StaticResource DialogAccentButton}" ToolTip="Repair the computers now and write the result to the action log."/>
            <Button x:Name="btnActionDryRun" Content="Dry Run" Style="{StaticResource DialogButton}" ToolTip="Show what the repair would change, without a change."/>
            <Button x:Name="btnActionCancel" ToolTip="Close the dialog and run nothing." Content="Cancel"  Style="{StaticResource DialogButton}" IsCancel="True" IsDefault="True"/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    [xml]$dx = $dlgXaml
    $dlg = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dx))
    $dlg.Owner = $window
    $dlg.Title = ConvertTo-TitleCaseText $Title
    Install-TitleBarDragFallback -Window $dlg
    Set-DialogTheme -Dialog $dlg
    $dlg.FindName('txtComputerCount').Text = Get-ConfirmCountText -Computer @($Computer)
    $dlg.FindName('txtActionMessage').Text = $Message
    if ($DryRun) {
        $dlg.FindName('btnActionRun').Visibility = [System.Windows.Visibility]::Collapsed
        $dlg.FindName('btnActionDryRun').Style = $dlg.FindResource('DialogAccentButton')
    }
    $script:ActionChoice = 'Cancel'
    $dlg.FindName('btnActionRun').Add_Click({ $script:ActionChoice = 'Run'; $dlg.Close() })
    $dlg.FindName('btnActionDryRun').Add_Click({ $script:ActionChoice = 'DryRun'; $dlg.Close() })
    $dlg.FindName('btnActionCancel').Add_Click({ $script:ActionChoice = 'Cancel'; $dlg.Close() })
    [void]$dlg.ShowDialog()
    $choice = $script:ActionChoice
    $script:ActionChoice = 'Cancel'
    return $choice
}

# Shows the result of a repair in a window that does not take the focus. The person can keep working in the main window.
# The window goes away with OK or with the main window.
function Show-ActionResultNotice {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Info', 'Error')][string]$Icon = 'Info'
    )
    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Action Result" Width="460" MinHeight="140" SizeToContent="Height"
    WindowStartupLocation="CenterOwner" TitleCharacterCasing="Normal"
    ShowActivated="False" ShowInTaskbar="False" ResizeMode="NoResize" ShowIconOnTitleBar="False"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!-- Contrast overrides, the same as in MainWindow.xaml: control borders need 3:1 and white title text 4.5:1. -->
            <SolidColorBrush x:Key="MahApps.Brushes.TextBox.Border" Color="#7F7F7F"/>
            <SolidColorBrush x:Key="MahApps.Brushes.WindowTitle.NonActive" Color="#595959"/>
            <!-- The one button template and the one button style, the same as in MainWindow.xaml. No color literal and
                 no Opacity: the colors come from the MahApps theme resources. -->
            <ControlTemplate x:Key="ThemedButtonTemplate" TargetType="Button">
                <Border Name="Bd"
                        Background="{TemplateBinding Background}"
                        BorderBrush="{TemplateBinding BorderBrush}"
                        BorderThickness="{TemplateBinding BorderThickness}"
                        SnapsToDevicePixels="True">
                    <ContentPresenter Name="Cp"
                                      HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                      VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                      Margin="{TemplateBinding Padding}"
                                      RecognizesAccessKey="True"
                                      SnapsToDevicePixels="True"/>
                </Border>
                <ControlTemplate.Triggers>
                    <MultiTrigger>
                        <MultiTrigger.Conditions>
                            <Condition Property="IsMouseOver" Value="True"/>
                            <Condition Property="IsEnabled" Value="True"/>
                        </MultiTrigger.Conditions>
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </MultiTrigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="Bd" Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>

            <Style x:Key="ThemedButtonStyle" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">

                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="Template" Value="{StaticResource ThemedButtonTemplate}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="HorizontalContentAlignment" Value="Center"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- A disabled text box shows dimmed text. WCAG 1.4.3 exempts a disabled control from the 4.5:1 rule, and the window tests require it to look dimmed. -->
            <Style TargetType="TextBox" BasedOn="{StaticResource MahApps.Styles.TextBox}">
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- The one secondary dialog style: a gray fill, the theme text color and a visible border. Cancel and every
                 other dialog button that is not the main answer use it. The primary dialog style is DialogAccentButton.
                 No other dialog button style sets a Background. -->
            <Style x:Key="DialogButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Gray10}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
            </Style>
            <!-- The accent fill is the accent base with white text. SuiteAccentButtonTemplate keeps it blue in hover and
                 pressed: each state is one darker step. -->
            <Style x:Key="DialogAccentButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteAccentButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.ThemeBackground}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,18,20,14">
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="txtIcon" Grid.Row="0" Grid.Column="0" FontSize="20" VerticalAlignment="Top" Margin="0,0,14,0"/>
        <TextBox x:Name="txtMsg" ToolTip="The text of the message." Grid.Row="0" Grid.Column="1" FontSize="13" TextWrapping="Wrap" IsReadOnly="True" BorderThickness="0" Background="Transparent" VerticalAlignment="Center"/>
        <Button x:Name="btnPrimary" ToolTip="Close the message window." Grid.Row="1" Grid.Column="0" Grid.ColumnSpan="2" HorizontalAlignment="Right" Margin="0,18,0,0"
                Content="OK" Style="{StaticResource DialogAccentButton}"/>
    </Grid>
</Controls:MetroWindow>
'@
    [xml]$xml = $dlgXaml
    $dlg = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
    Install-TitleBarDragFallback -Window $dlg
    $dlg.Owner = $window
    Set-DialogTheme -Dialog $dlg
    $dlg.Title = ConvertTo-TitleCaseText $Title
    $dlg.FindName('txtIcon').Text = $(if ($Icon -eq 'Error') { [string][char]0x2716 } else { [string][char]0x2139 })
    $dlg.FindName('txtMsg').Text = $Message
    $dlg.FindName('btnPrimary').Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).Close() })
    # Each open result window sits a little lower and to the right of the one before.
    if ($window.WindowState -eq [System.Windows.WindowState]::Normal) {
        $step = 28 * ($script:ResultNotices % 6)
        $dlg.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
        $dlg.Left = $window.Left + 90 + $step
        $dlg.Top  = $window.Top + 110 + $step
    }
    $dlg.Add_Closed({ $script:ResultNotices = [Math]::Max(0, $script:ResultNotices - 1) })
    $script:ResultNotices++
    $dlg.Show()
}

# Warns before the window closes while a scan or a repair runs. Wait is the default button and the Escape button, so Enter and
# Esc do not close the tool. Returns 'Close' or 'Wait'.
function Show-CloseWarningDialog {
    param([Parameter(Mandatory)][ValidateSet('Scan', 'DryRun', 'Repair')][string]$Kind, [string]$ActionId = '')
    $dlgXaml = @'
<Controls:MetroWindow
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    xmlns:Controls="clr-namespace:MahApps.Metro.Controls;assembly=MahApps.Metro"
    Title="Work Still Running" Width="520" MinHeight="180" SizeToContent="Height"
    WindowStartupLocation="CenterOwner" TitleCharacterCasing="Normal"
    ResizeMode="NoResize" ShowIconOnTitleBar="False"
    GlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    NonActiveGlowBrush="{DynamicResource MahApps.Brushes.Accent}"
    BorderThickness="1">
    <Window.Resources>
        <ResourceDictionary>
            <ResourceDictionary.MergedDictionaries>
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Controls.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Fonts.xaml" />
                <ResourceDictionary Source="pack://application:,,,/MahApps.Metro;component/Styles/Themes/Dark.Steel.xaml" />
            </ResourceDictionary.MergedDictionaries>
            <!-- Contrast overrides, the same as in MainWindow.xaml: control borders need 3:1 and white title text 4.5:1. -->
            <SolidColorBrush x:Key="MahApps.Brushes.TextBox.Border" Color="#7F7F7F"/>
            <SolidColorBrush x:Key="MahApps.Brushes.WindowTitle.NonActive" Color="#595959"/>
            <!-- The one button template and the one button style, the same as in MainWindow.xaml. No color literal and
                 no Opacity: the colors come from the MahApps theme resources. -->
            <ControlTemplate x:Key="ThemedButtonTemplate" TargetType="Button">
                <Border Name="Bd"
                        Background="{TemplateBinding Background}"
                        BorderBrush="{TemplateBinding BorderBrush}"
                        BorderThickness="{TemplateBinding BorderThickness}"
                        SnapsToDevicePixels="True">
                    <ContentPresenter Name="Cp"
                                      HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                      VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                      Margin="{TemplateBinding Padding}"
                                      RecognizesAccessKey="True"
                                      SnapsToDevicePixels="True"/>
                </Border>
                <ControlTemplate.Triggers>
                    <MultiTrigger>
                        <MultiTrigger.Conditions>
                            <Condition Property="IsMouseOver" Value="True"/>
                            <Condition Property="IsEnabled" Value="True"/>
                        </MultiTrigger.Conditions>
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </MultiTrigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="Bd" Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>

            <Style x:Key="ThemedButtonStyle" TargetType="Button" BasedOn="{StaticResource MahApps.Styles.Button.Square}">

                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="Template" Value="{StaticResource ThemedButtonTemplate}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderThickness" Value="1"/>
                <Setter Property="HorizontalContentAlignment" Value="Center"/>
                <Setter Property="VerticalContentAlignment" Value="Center"/>
                <Setter Property="Controls:ControlsHelper.ContentCharacterCasing" Value="Normal"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- A disabled text box shows dimmed text. WCAG 1.4.3 exempts a disabled control from the 4.5:1 rule, and the window tests require it to look dimmed. -->
            <Style TargetType="TextBox" BasedOn="{StaticResource MahApps.Styles.TextBox}">
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>

            <!-- The one secondary dialog style: a gray fill, the theme text color and a visible border. Cancel and every
                 other dialog button that is not the main answer use it. The primary dialog style is DialogAccentButton.
                 No other dialog button style sets a Background. -->
            <Style x:Key="DialogButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteNeutralButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.Gray10}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.ThemeForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
            </Style>
            <!-- The accent fill is the accent base with white text. SuiteAccentButtonTemplate keeps it blue in hover and
                 pressed: each state is one darker step. -->
            <Style x:Key="DialogAccentButton" TargetType="Button" BasedOn="{StaticResource ThemedButtonStyle}">
                <Setter Property="Template" Value="{DynamicResource SuiteAccentButtonTemplate}"/>
                <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.IdealForeground}"/>
                <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.AccentBase}"/>
                <Setter Property="MinWidth" Value="90"/>
                <Setter Property="Height" Value="32"/>
                <Setter Property="Padding" Value="14,0,14,0"/>
                <Setter Property="Margin" Value="0,0,8,0"/>
                <Style.Triggers>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Background" Value="{DynamicResource MahApps.Brushes.ThemeBackground}"/>
                        <Setter Property="Foreground" Value="{DynamicResource MahApps.Brushes.Gray.MouseOver}"/>
                        <Setter Property="BorderBrush" Value="{DynamicResource MahApps.Brushes.Gray2}"/>
                    </Trigger>
                </Style.Triggers>
            </Style>
        </ResourceDictionary>
    </Window.Resources>
    <Grid Margin="20,18,20,14">
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="txtIcon" Grid.Row="0" Grid.Column="0" FontSize="20" VerticalAlignment="Top" Margin="0,0,14,0"/>
        <TextBox x:Name="txtMsg" ToolTip="The text of the message." Grid.Row="0" Grid.Column="1" FontSize="13" TextWrapping="Wrap" IsReadOnly="True" BorderThickness="0" Background="Transparent" VerticalAlignment="Center"/>
        <StackPanel Grid.Row="1" Grid.Column="0" Grid.ColumnSpan="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
            <Button x:Name="btnWait" Content="Wait" IsDefault="True" IsCancel="True" Style="{StaticResource DialogAccentButton}" ToolTip="Keep the tool open until the work ends."/>
            <Button x:Name="btnCloseAnyway" Content="Close Anyway" Style="{StaticResource DialogButton}" ToolTip="Close the tool now, even if the work is not complete."/>
        </StackPanel>
    </Grid>
</Controls:MetroWindow>
'@
    [xml]$xml = $dlgXaml
    $dlg = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
    Install-TitleBarDragFallback -Window $dlg
    $dlg.Owner = $window
    Set-DialogTheme -Dialog $dlg
    $dlg.FindName('txtIcon').Text = [string][char]0x26A0
    $dlg.FindName('txtMsg').Text = Get-CloseWarningText -Kind $Kind -ActionId $ActionId
    $script:CloseChoice = 'Wait'
    $dlg.FindName('btnCloseAnyway').Add_Click({ param($s, $e) $script:CloseChoice = 'Close'; [System.Windows.Window]::GetWindow($s).Close() })
    [void]$dlg.ShowDialog()
    return $script:CloseChoice
}

# === Start values ===
$global:WindowStatePath = Join-Path $PSScriptRoot 'ClientHealth.windowstate.json'
$txtThrottle.Text = [string](Get-ThrottleValue -Text ([string]$global:Prefs['ThrottleLimit']))
$txtServer.Text = [string]$global:Prefs['Server']
# The values that the caller passed (Invoke-ClientHealth.ps1 -Gui) fill the target box. The last one wins.
if ($PSBoundParameters.ContainsKey('Server'))           { $txtServer.Text = $Server }
if ($PSBoundParameters.ContainsKey('ComputerName'))     { $rbNames.IsChecked = $true; $txtNames.Text = (@($ComputerName) -join ', ') }
if ($PSBoundParameters.ContainsKey('ComputerListPath')) { $rbList.IsChecked  = $true; $txtList.Text  = $ComputerListPath }
if ($PSBoundParameters.ContainsKey('ADGroup'))          { $rbGroup.IsChecked = $true; $txtGroup.Text = $ADGroup }
if ($PSBoundParameters.ContainsKey('SearchBase'))       { $rbOu.IsChecked    = $true; $txtOu.Text    = $SearchBase }
Initialize-CheckList

# A scan or a repair that is still open when the window closes needs a confirmation. The tool does not stop a repair: it stops
# waiting for it. The tool cannot write its result line after the window closes, so it writes one CLOSED line (same ID as the
# STARTED line).
$window.Add_Closing({
    param($s, $e)
    if ($script:IsBusy) {
        $answer = Show-CloseWarningDialog -Kind $(if ($script:WorkKind -ne 'Repair') { 'Scan' } elseif ($script:ActionRun -and $script:ActionRun.DryRun) { 'DryRun' } else { 'Repair' }) -ActionId $(if ($script:ActionRun) { [string]$script:ActionRun.ActionId } else { '' })
        if ($answer -ne 'Close') { $e.Cancel = $true; return }
    }
    $script:WindowClosing = $true
    if ($script:IsBusy -and $script:BgState) { $script:BgState['Cancel'] = $true }
    # The run ends at its next step, and its finally block removes the copies of the source from the targets. The runspace is
    # closed after a short wait, so that the close does not cut that block off.
    if ($script:IsBusy -and $script:BgState) { $null = Wait-BackgroundWorkEnd -Seconds 30 }
    if ($script:ActionRun) {
        # The end of this script decides whether the process needs an explicit exit (see the end of this script).
        $script:ClosedWithOpenRun = $true
        $arrCloseDetail = @()
        if ($script:BgState -and $script:BgState['SourceCopied'] -and (@($script:BgState['SourceCopied']).Count -gt 0)) {
            $arrCloseDetail = @(('A copy of the repair source can stay below the Windows folder on {0}, in a folder named ClientHealthSource-*.' -f (@($script:BgState['SourceCopied']) -join ', ')))
        }
        $arrCloseDetail += 'A copy of the client install source can stay below the Windows folder on a computer of the run, in a folder named ClientHealthSetup-*. The next repair of the tool removes it.'
        try {
            $recClosed = New-ActionRecord -Action 'Repair' -Computer ([string]$script:ActionRun.ComputerName) -DryRun ([bool]$script:ActionRun.DryRun) -Outcome 'CLOSED' -ActionId ([string]$script:ActionRun.ActionId) `
                -Summary 'The window closed while this run was open. The tool stopped waiting for it. The run can stop before it is complete. The result is not known.' -Step @(('The run started at {0}.' -f $script:ActionRun.StartedAt)) `
                -Detail $arrCloseDetail
            $null = Write-ActionLog -Path $script:ActionLogPath -Record $recClosed
            Write-Log -Message 'Window closed with one open repair. Wrote one CLOSED line to the action log.' -Quiet
        }
        catch { Write-Log -Message ('The action log could not be written at close: {0}' -f $_.Exception.Message) -Level ERROR -Quiet }
    }
    Save-WindowState -Window $window -Path $global:WindowStatePath -ExtraState @{ ActiveView = $script:ActiveView }
    Stop-BackgroundWork
    Close-SuiteBgRunspace -Runspace $script:BgRunspace
})

$window.Add_Loaded({
    try {
        Initialize-SuiteFooter -Window $window -StatusName 'txtStatus' -OnOpenOptions { Show-OptionsDialog; Update-FooterSite } | Out-Null
    }
    catch { Write-ErrorLog ('The footer was not set up: {0}' -f $_.Exception.Message) }
    # The first start, with no saved window state, opens maximized: the design size is a 1080p work area.
    if (-not (Test-Path -LiteralPath $global:WindowStatePath)) { $window.WindowState = [System.Windows.WindowState]::Maximized }
    Restore-WindowState -Window $window -Path $global:WindowStatePath
    $isDark = [bool]$global:Prefs['DarkMode']
    if (-not $isDark) { [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Light.Blue') }
    Update-TitleBarBrushes
    Update-FooterSite
    $null = Start-SuiteSiteWatch -Window $window -Site $script:Site
    if ($script:Site.Active) { Add-LogLine ('Site {0}; data in {1}' -f $script:Site.SiteFolder, $script:Site.ToolFolder) }
    elseif ($script:Site.Reason) { Add-LogLine ('No site data folder: {0}' -f $script:Site.Reason) }
    Update-ControlState
    Update-StatusBarSummary
    Add-LogLine 'Client Health ready. Choose the computers, then select Scan. The tool only reads until you turn on Enable Actions.'
    Add-LogLine ('Log file: {0}' -f $script:ToolLogPath)
})

# Suite update notice: one shared daily lookup across the suite tools; the launcher installs.
$null = Start-SuiteUpdateNotice -Path $PSScriptRoot -OnResult { param($u) if ($u.Available) { Add-LogLine ('Suite update available: v{0}. Update from the AppPackager Suite Launcher.' -f $u.Latest) } }
$script:OwnsProcess = Test-ScriptOwnsProcess -ScriptPath $PSCommandPath -CommandLineArgs @([Environment]::GetCommandLineArgs())
[void]$window.ShowDialog()
try { Stop-Transcript | Out-Null } catch { $null = $_ }
# A repair that was open when the window closed holds a Windows PowerShell remoting call (WinRM). The normal end of the host
# waits for that call to return. Every log line is written and closed by now, so an explicit exit loses no log line. The exit
# happens only when this script owns the process (started with -File, as the suite launcher does). A script that an admin runs
# inside a console returns as normal: the console stays open.
if ($script:ClosedWithOpenRun -and $script:OwnsProcess) { [Environment]::Exit(0) }
