# Check definition of the ScriptBlock kind: the Windows Update source that policy sets.
# Source: Microsoft Learn: the ConfigMgr client sets WUServer, WUStatusServer and AU\UseWUServer with local policy, and a domain
# Group Policy that sets other values makes the software update scan fail ("Manage settings for software updates").
# The scan source policy needs all four SetPolicyDrivenUpdateSourceFor... values with AU\UseUpdateClassPolicySource
# ("Integrate Windows Update client policies"). The wanted server is the update source of the client (CCM_UpdateSource).
$strCommon = @'
$strRoot = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'

function Get-ChPolicyValue {
    param([string]$Key, [string]$Name)
    $objKey = Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue
    if (($null -eq $objKey) -or ($null -eq $objKey.PSObject.Properties[$Name])) { return $null }
    $objKey.PSObject.Properties[$Name].Value
}

function Get-ChNativeKey {
    # The values of a key below HKLM, from the 64-bit view of the registry. A 32-bit PowerShell on 64-bit Windows (a
    # package program, for example) gets SOFTWARE\Microsoft from WOW6432Node, where the client and the MDM policy
    # have no values. An answer from there would say that no other authority holds the Windows Update source.
    param([string]$SubKey)
    if ([Environment]::Is64BitProcess -or (-not [Environment]::Is64BitOperatingSystem)) {
        return (Get-ItemProperty -LiteralPath ('HKLM:\{0}' -f $SubKey) -ErrorAction SilentlyContinue)
    }
    $objBase = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $objKey = $objBase.OpenSubKey($SubKey)
        if ($null -eq $objKey) { return $null }
        try {
            $hashValue = [ordered]@{}
            foreach ($strValueName in @($objKey.GetValueNames() | Where-Object -FilterScript { $_ })) { $hashValue[$strValueName] = $objKey.GetValue($strValueName) }
            [pscustomobject]$hashValue
        } finally {
            $objKey.Close()
        }
    } finally {
        $objBase.Close()
    }
}

function Get-ChOtherAuthority {
    # The reason why ConfigMgr does not own the Windows Update source, or an empty text. With co-management, the workload
    # "Windows Update policies" (bit 16 of the capabilities: 8197 ConfigMgr, 8213 Intune) can be with Intune while the
    # software update client setting stays on. The client keeps the capabilities that are in effect in the registry
    # value CoManagementFlags (live client 5.00.9146: 8197; CoManagementHandler.log and WUAHandler.log show the same
    # number). The policy class CCM_CoMgmt_Configuration has the enrollment settings and no capabilities, and
    # CCM_CloudClientConfig.CoManagementFlags is a site setting, so neither is read here.
    $objClientKey = Get-ChNativeKey -SubKey 'SOFTWARE\Microsoft\CCM'
    $objFlags = $null
    if (($null -ne $objClientKey) -and ($null -ne $objClientKey.PSObject.Properties['CoManagementFlags'])) { $objFlags = $objClientKey.PSObject.Properties['CoManagementFlags'].Value }
    $intFlags = 0
    if (($null -ne $objFlags) -and [int]::TryParse([string]$objFlags, [ref]$intFlags) -and (($intFlags -band 16) -ne 0)) {
        return 'co-management gives the Windows Update policies to Intune'
    }
    $objMdm = Get-ChNativeKey -SubKey 'SOFTWARE\Microsoft\PolicyManager\current\device\Update'
    if (($null -ne $objMdm) -and (@($objMdm.PSObject.Properties | Where-Object -FilterScript { ($_.Name -notlike 'PS*') -and ($_.Name -notlike '*_ProviderSet') -and ($_.Name -notlike '*_WinningProvider') }).Count -gt 0)) {
        return 'an MDM authority sets Windows Update policy on the computer'
    }
    ''
}

function Get-ChWantedSource {
    # The software update point of the client when it manages software updates, else the setting UpdateServer. It throws
    # when a client is installed and does not answer, because the wanted source is then not known.
    $strWanted = [string]$Settings['UpdateServer']
    try {
        $arrConfig = @(Get-CimInstance -Namespace 'root\ccm\Policy\Machine\ActualConfig' -ClassName 'CCM_SoftwareUpdatesClientConfig' -ErrorAction Stop)
        if (@($arrConfig | Where-Object -FilterScript { $_.Enabled }).Count -gt 0) {
            $objSource = Get-CimInstance -Namespace 'root\ccm\SoftwareUpdates\WUAHandler' -ClassName 'CCM_UpdateSource' -ErrorAction Stop | Select-Object -First 1
            if ($null -ne $objSource) { $strWanted = [string]$objSource.ContentLocation }
        }
    } catch {
        if ($null -ne (Get-Service -Name 'CcmExec' -ErrorAction SilentlyContinue)) { throw }
    }
    $strWanted.Trim().TrimEnd('/')
}

function Test-ChUpdateSource {
    # An empty text when the wanted source can go into the policy, else the reason. The source must be a web address with
    # the scheme http or https, with no user name, no query and no fragment. The setting AllowedUpdateHost (host name
    # patterns) limits the hosts. The setting RequireHttps allows only https.
    param([string]$Url)
    $objUri = $null
    if ((-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$objUri)) -or ($Url -match '[\x00-\x20\x7F]')) { return 'it is not a web address' }
    if (@('http', 'https') -notcontains $objUri.Scheme) { return 'its scheme is not http or https' }
    if ([bool]$Settings['RequireHttps'] -and ($objUri.Scheme -ne 'https')) { return 'its scheme is not https' }
    if ($objUri.UserInfo -or $objUri.Query -or $objUri.Fragment) { return 'it has a user name, a query or a fragment' }
    $arrAllowed = @($Settings['AllowedUpdateHost'] | Where-Object -FilterScript { $_ })
    if (($arrAllowed.Count -gt 0) -and (@($arrAllowed | Where-Object -FilterScript { $objUri.Host -like $_ }).Count -eq 0)) { return 'its host is not in the setting AllowedUpdateHost' }
    ''
}

function Get-ChShownText {
    # A text from the client or from a setting, safe to show: no control characters, at most 100 characters.
    param([string]$Text)
    $strClean = $Text -replace '[^\x20-\x7E]', '?'
    if ($strClean.Length -gt 100) { $strClean = $strClean.Substring(0, 100) }
    $strClean
}

function Get-ChMissingClass {
    # The update classes without a scan source value, when the scan source policy is on.
    if ((Get-ChPolicyValue -Key "$strRoot\AU" -Name 'UseUpdateClassPolicySource') -ne 1) { return }
    foreach ($strClass in @('Driver', 'Feature', 'Other', 'Quality')) {
        if ($null -eq (Get-ChPolicyValue -Key $strRoot -Name ('SetPolicyDrivenUpdateSourceFor{0}Updates' -f $strClass))) { $strClass }
    }
}
'@

$sbTest = @'
$strOther = Get-ChOtherAuthority
if ($strOther) {
    return [pscustomobject]@{ Status = 'NotRun'; Message = ('Not checked: {0}.' -f $strOther); CanRepair = $false; Wanted = '' }
}
try {
    $strWanted = Get-ChWantedSource
} catch {
    return [pscustomobject]@{ Status = 'Error'; Message = 'The client did not answer, so the wanted source is not known.'; ErrorText = [string]$_.Exception.Message; CanRepair = $false; Wanted = '' }
}
if ($strWanted) {
    $strRefusal = Test-ChUpdateSource -Url $strWanted
    if ($strRefusal) {
        return [pscustomobject]@{ Status = 'NotRun'; Message = ('Not checked: the wanted update source "{0}" is not accepted, because {1}.' -f (Get-ChShownText -Text $strWanted), $strRefusal); CanRepair = $false; Wanted = '' }
    }
}
$strServer = ([string](Get-ChPolicyValue -Key $strRoot -Name 'WUServer')).TrimEnd('/')
$strStatusServer = ([string](Get-ChPolicyValue -Key $strRoot -Name 'WUStatusServer')).TrimEnd('/')
$listFinding = New-Object -TypeName 'System.Collections.Generic.List[string]'
if ($strWanted) {
    if ($strServer -ine $strWanted) { $listFinding.Add(('WUServer is "{0}", not {1}' -f $strServer, $strWanted)) }
    if ($strStatusServer -ine $strWanted) { $listFinding.Add(('WUStatusServer is "{0}", not {1}' -f $strStatusServer, $strWanted)) }
    if ((Get-ChPolicyValue -Key "$strRoot\AU" -Name 'UseWUServer') -ne 1) { $listFinding.Add('UseWUServer is not 1') }
}
$arrMissing = @(Get-ChMissingClass)
if ($arrMissing.Count -gt 0) { $listFinding.Add(('the scan source policy is not complete (no value for {0} updates)' -f ($arrMissing -join ', '))) }
if ($listFinding.Count -gt 0) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = ('Windows Update source problem: {0}.' -f ($listFinding -join '; '))
        # With no wanted source, a change can remove what an administrator set.
        CanRepair = [bool]$strWanted
        Wanted = $strWanted
    }
}
if (-not $strWanted) {
    return [pscustomobject]@{
        Status = 'NotRun'
        Message = 'The client does not manage software updates and no update server is set, so there is no wanted source.'
        CanRepair = $false
        Wanted = ''
    }
}
[pscustomobject]@{
    Status = 'Healthy'
    Message = ('Windows Update uses {0}.' -f $strWanted)
    CanRepair = $false
    Wanted = $strWanted
}
'@

$sbRepair = @'
$strOther = Get-ChOtherAuthority
if ($strOther) {
    return [pscustomobject]@{ Status = 'NotRun'; Message = ('Not repaired: {0}.' -f $strOther) }
}
try {
    $strWanted = Get-ChWantedSource
} catch {
    return [pscustomobject]@{ Status = 'RepairFailed'; Message = 'The client did not answer, so the wanted source is not known.'; ErrorText = [string]$_.Exception.Message }
}
if (-not $strWanted) {
    return [pscustomobject]@{ Status = 'NotRun'; Message = 'Not repaired: no wanted source is known.' }
}
$strRefusal = Test-ChUpdateSource -Url $strWanted
if ($strRefusal) {
    return [pscustomobject]@{ Status = 'NotRun'; Message = ('Not repaired: the wanted update source "{0}" is not accepted, because {1}.' -f (Get-ChShownText -Text $strWanted), $strRefusal) }
}
if ($Settings.WhatIf) {
    return [pscustomobject]@{
        Status = 'Issue'
        Message = ('What if: set the Windows Update source policy values to "{0}", restart Windows Update and start a scan.' -f $strWanted)
    }
}
try {
    $arrMissing = @(Get-ChMissingClass)
    if ($strWanted) {
        if (-not (Test-Path -LiteralPath "$strRoot\AU")) { [void](New-Item -Path "$strRoot\AU" -Force -ErrorAction Stop) }
        Set-ItemProperty -LiteralPath $strRoot -Name 'WUServer' -Value $strWanted -Type String -ErrorAction Stop
        Set-ItemProperty -LiteralPath $strRoot -Name 'WUStatusServer' -Value $strWanted -Type String -ErrorAction Stop
        Set-ItemProperty -LiteralPath "$strRoot\AU" -Name 'UseWUServer' -Value 1 -Type DWord -ErrorAction Stop
    }
    if ($arrMissing.Count -gt 0) {
        Remove-ItemProperty -LiteralPath "$strRoot\AU" -Name 'UseUpdateClassPolicySource' -ErrorAction Stop
        foreach ($strClass in @('Driver', 'Feature', 'Other', 'Quality')) {
            Remove-ItemProperty -LiteralPath $strRoot -Name ('SetPolicyDrivenUpdateSourceFor{0}Updates' -f $strClass) -ErrorAction SilentlyContinue
        }
    }
    Restart-Service -Name 'wuauserv' -Force -ErrorAction Stop
} catch {
    return [pscustomobject]@{
        Status = 'RepairFailed'
        Message = 'The Windows Update source was not set.'
        ErrorText = [string]$_.Exception.Message
    }
}
# Scan by update source, so the client writes its local policy again. Then apply Group Policy to see what it sets.
try {
    [void](Invoke-CimMethod -Namespace 'root\ccm' -ClassName 'SMS_Client' -MethodName 'TriggerSchedule' -Arguments @{ sScheduleID = '{00000000-0000-0000-0000-000000000113}' } -ErrorAction Stop)
    Start-Sleep -Seconds 30
} catch {
    $null = $_
}
$null = & "$env:windir\System32\gpupdate.exe" /target:computer /force
$strNow = ([string](Get-ChPolicyValue -Key $strRoot -Name 'WUServer')).TrimEnd('/')
if (($strWanted -and ($strNow -ine $strWanted)) -or (@(Get-ChMissingClass).Count -gt 0)) {
    return [pscustomobject]@{
        Status = 'RepairFailed'
        Message = ('Group Policy set the wrong values again (WUServer is "{0}"). Change the Group Policy that sets them.' -f $strNow)
    }
}
[pscustomobject]@{
    Status = 'Repaired'
    Message = 'The Windows Update source is correct after a Group Policy refresh.'
}
'@

@{
    Id = 'UpdateSource'
    Name = 'Windows Update Source'
    ColumnTitle = 'Update Source'
    Description = 'Finds policy values that send Windows Update to the wrong server.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # UpdateServer: the wanted WSUS URL for a computer whose client does not manage software updates.
    # AllowedUpdateHost: host name patterns (for example 'sup01.contoso.com' or '*.contoso.com'). When it is not empty, the wanted
    # source must have one of these hosts. RequireHttps: only an https source is written.
    Settings = @{
        UpdateServer = ''
        AllowedUpdateHost = @()
        RequireHttps = $false
    }
    Retest = $true
    RepairDescription = 'Set WUServer, WUStatusServer and UseWUServer to the software update point, remove an incomplete scan source policy, restart Windows Update and start a scan.'
    ManualAction = 'Find the Group Policy that sets the Windows Update values (gpresult /h report.html) and remove them from it.'

    Test = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbTest")

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strCommon`n$sbRepair")
}
