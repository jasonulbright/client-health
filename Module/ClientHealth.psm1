#Requires -Version 5.1
<#
.SYNOPSIS
    Shared code of the client health tool: targets, check definitions, the scan, the
    repair and the reports. Invoke-ClientHealth.ps1 (command line) and
    start-clienthealth.ps1 (window) use it.

.DESCRIPTION
    The checks are files in the Checks folder, read each time a scan starts. A file that
    you add there adds a check (and a column in the by-computer view); a file that you
    remove drops it. Three file types:

      <name>.ps1        A script that follows the common repair script contract, put there
                        as it is. It is read, not run, to make the definition (see
                        Get-ClientHealthDropInDefinition).
      <name>.psd1       A definition that names a script anywhere (Script, relative to the
                        Checks folder) and its CheckParameters and RepairParameters. Use it
                        for a script that stays in its own folder, or to set the name,
                        description and parameters of a drop-in script (same base name).
      <name>.check.ps1  A definition with a Test and a Repair script block. The module runs
                        them on each target with Invoke-Command, or on this computer.

    The README in this folder describes the contract.

.NOTES
    Runs on Windows PowerShell 5.1 and PowerShell 7. No module outside Windows is
    necessary. The ActiveDirectory module is used when it is installed; else ADSI.
#>

# Logging, settings, the site choice and the window functions come from the vendored SuiteCommon copy. The guard keeps a
# -Force import of this module (the background runspace does one) from resetting SuiteCommon state during a session.
if (-not (Get-Module -Name SuiteCommon)) {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath '..\Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking
}

Set-StrictMode -Version 2.0

$script:ModuleRoot = Split-Path -Path $PSScriptRoot -Parent
$script:DefaultCheckPath = Join-Path -Path $script:ModuleRoot -ChildPath 'Checks'

# Severity order for one exit code over many rows. The scripts use the same order.
$script:SeverityOrder = @(2, 4, 3, 1, 3010, 0)

# Status names of the rows. The window colors the rows by these names.
$script:StatusFromExitCode = @{
    0 = 'Healthy'
    1 = 'Issue'
    2 = 'Error'
    3 = 'NotRun'
    4 = 'Unreachable'
    3010 = 'RebootRequired'
}
$script:ExitCodeFromStatus = @{
    Healthy = 0
    Repaired = 0
    Issue = 1
    Available = 1
    Error = 2
    RepairFailed = 2
    NotRun = 3
    Unreachable = 4
    RebootRequired = 3010
}

# Script status values that mean that nothing was wrong, so a repair run that returns
# them changed nothing.
$script:UnchangedScriptStatus = @('Healthy', 'Clean', 'NoRebootPending')

#region Helpers

function Write-ClientHealthStep {
    # Writes the progress text to the state hashtable of the window, or to the console.
    param(
        [hashtable]$State,
        [string]$Text
    )
    if ($null -ne $State) {
        $State['Step'] = $Text
        if ($State.ContainsKey('Log') -and ($null -ne $State['Log'])) {
            [void]$State['Log'].Add(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text))
        }
    }
    Write-Verbose -Message $Text
}

function Test-ClientHealthCancel {
    param([hashtable]$State)
    return (($null -ne $State) -and $State.ContainsKey('Cancel') -and [bool]$State['Cancel'])
}

function ConvertTo-LdapFilterValue {
    # Escapes a value for an LDAP filter (RFC 4515).
    param([string]$Value)
    $sb = New-Object -TypeName 'System.Text.StringBuilder'
    foreach ($ch in $Value.ToCharArray()) {
        switch ($ch) {
            '\' { [void]$sb.Append('\5c') }
            '*' { [void]$sb.Append('\2a') }
            '(' { [void]$sb.Append('\28') }
            ')' { [void]$sb.Append('\29') }
            ([char]0) { [void]$sb.Append('\00') }
            default { [void]$sb.Append($ch) }
        }
    }
    $sb.ToString()
}

function Get-ClientHealthExitCode {
    <#
    .SYNOPSIS
        Returns the exit code with the highest severity for a set of result rows.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([object[]]$Result)
    $arrCode = @($Result | Where-Object -FilterScript { $null -ne $_ } | ForEach-Object -Process { [int]$_.ExitCode })
    if ($arrCode.Count -eq 0) {
        return 0
    }
    foreach ($intCode in $script:SeverityOrder) {
        if ($arrCode -contains $intCode) {
            return $intCode
        }
    }
    return 2
}

function Get-ClientHealthValue {
    # Reads a property that may be missing (strict mode throws on a missing property).
    param(
        [object]$InputObject,
        [string]$Name
    )
    if (($null -ne $InputObject) -and ($null -ne $InputObject.PSObject.Properties[$Name])) {
        return $InputObject.$Name
    }
    return $null
}

function Test-ClientHealthLocalName {
    # True when the name is this computer (short name, own FQDN, localhost or a dot).
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $true
    }
    $strName = $Name.Trim().ToLowerInvariant()
    if (@('.', 'localhost', '127.0.0.1', '::1') -contains $strName) {
        return $true
    }
    $objIp = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    $listOwn = @($env:COMPUTERNAME, $objIp.HostName)
    if (-not [string]::IsNullOrEmpty($objIp.DomainName)) {
        $listOwn += ('{0}.{1}' -f $objIp.HostName, $objIp.DomainName)
    }
    return ($listOwn -contains $strName.TrimEnd('.'))
}

#endregion

#region Check definitions

function Get-ClientHealthDropInDefinition {
    <#
    .SYNOPSIS
        Makes a check definition for a script that was put in the Checks folder with no
        definition file. The script is read, not run.

    .DESCRIPTION
        The script must follow the common contract of the WindowsRepair scripts: it takes
        -ComputerName, -Credential and -ThrottleLimit (or runs only on this computer when
        it has no -ComputerName), and returns one object for each computer with
        ComputerName, Status, ExitCode and Message.

        Id and Name: the file name without the number prefix ("60-Repair-Foo.ps1" gives
        "Repair-Foo"). Description: the .SYNOPSIS of the script.
        Check run: with -ReportOnly when the script has it, else with -WhatIf when the
        script supports it, else with no parameter (a read-only script).
        Repair: with no parameter, only when the script has -ReportOnly or supports
        -WhatIf. A read-only script has no repair.
    #>
    param([System.IO.FileInfo]$File)
    $objCommand = Get-Command -Name $File.FullName -CommandType 'ExternalScript' -ErrorAction Stop
    $hashParam = $objCommand.Parameters
    if ($null -eq $hashParam) {
        throw 'The script has errors and cannot be read.'
    }
    $strId = ($File.BaseName -replace '^\d+[-_ ]+', '')
    $strDescription = ''
    try {
        $objHelp = Get-Help -Name $File.FullName -ErrorAction Stop
        if (($null -ne $objHelp) -and ($objHelp -isnot [string])) {
            $strDescription = ([string]$objHelp.Synopsis).Trim()
            if ($strDescription -like ('*{0}*' -f $File.Name)) {
                $strDescription = ''
            }
        }
    } catch {
        $strDescription = ''
    }
    $boolReportOnly = $hashParam.ContainsKey('ReportOnly')
    $boolWhatIf = $hashParam.ContainsKey('WhatIf')
    $hashCheck = @{}
    $hashRepair = $null
    $strRepair = ''
    if ($boolReportOnly) {
        $hashCheck = @{ ReportOnly = $true }
        $hashRepair = @{}
        $strRepair = ('Run {0} without -ReportOnly.' -f $File.Name)
    } elseif ($boolWhatIf) {
        $hashCheck = @{ WhatIf = $true }
        $hashRepair = @{}
        $strRepair = ('Run {0}.' -f $File.Name)
    }
    return @{
        Id = $strId
        Name = $strId
        Description = $strDescription
        Kind = 'Script'
        Script = $File.Name
        Default = $true
        DetectsProblems = $true
        CheckParameters = $hashCheck
        RepairParameters = $hashRepair
        RepairDescription = $strRepair
        RemoteCapable = $hashParam.ContainsKey('ComputerName')
    }
}

function Get-ClientHealthCheck {
    <#
    .SYNOPSIS
        Reads the check definitions.

    .PARAMETER Path
        Folder with the definition files. Default: the Checks folder of the module.

    .PARAMETER Id
        Return only these checks. Wildcards are allowed. 'All' returns every check, with
        the on-demand actions.

    .PARAMETER IncludeOnDemand
        Also return the checks with Default = $false (on-demand actions) when -Id is not
        given.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [string]$Path = $script:DefaultCheckPath,
        [string[]]$Id,
        [switch]$IncludeOnDemand
    )

    $listCheck = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $arrFile = @(Get-ChildItem -LiteralPath $Path -File -ErrorAction Stop |
            Where-Object -FilterScript { (@('.psd1', '.ps1') -contains $_.Extension.ToLowerInvariant()) -and ($_.Name -notlike '*.Tests.ps1') } |
            Sort-Object -Property 'Name')

    $hashPsd1Base = @{}
    foreach ($objFile in $arrFile) {
        if ($objFile.Extension -ieq '.psd1') {
            $hashPsd1Base[$objFile.BaseName.ToLowerInvariant()] = $true
        }
    }

    foreach ($objFile in $arrFile) {
        try {
            if ($objFile.Extension -ieq '.psd1') {
                $hashDef = Import-PowerShellDataFile -LiteralPath $objFile.FullName
            } elseif ($objFile.Name -like '*.check.ps1') {
                $hashDef = & $objFile.FullName
            } elseif ($hashPsd1Base.ContainsKey($objFile.BaseName.ToLowerInvariant())) {
                # A .psd1 with the same name describes this script.
                continue
            } else {
                $hashDef = Get-ClientHealthDropInDefinition -File $objFile
            }
        } catch {
            Write-Warning -Message ('Check definition {0} did not load: {1}' -f $objFile.Name, $_.Exception.Message)
            continue
        }
        if (-not ($hashDef -is [hashtable]) -or [string]::IsNullOrEmpty([string]$hashDef['Id'])) {
            Write-Warning -Message ('Check definition {0} has no Id. It is not used.' -f $objFile.Name)
            continue
        }

        $strKind = [string]$hashDef['Kind']
        if ([string]::IsNullOrEmpty($strKind)) {
            $strKind = 'Script'
        }
        $strScript = ''
        $boolAvailable = $true
        $strUnavailable = ''
        if ($strKind -eq 'Script') {
            $strRelative = [string]$hashDef['Script']
            $strScript = [System.IO.Path]::GetFullPath((Join-Path -Path $objFile.DirectoryName -ChildPath $strRelative))
            if (-not (Test-Path -LiteralPath $strScript -PathType Leaf)) {
                $boolAvailable = $false
                $strUnavailable = ('The script {0} is not there.' -f $strScript)
            }
        } elseif ($strKind -eq 'ScriptBlock') {
            if (-not ($hashDef['Test'] -is [scriptblock])) {
                $boolAvailable = $false
                $strUnavailable = 'The definition has no Test script block.'
            }
        } else {
            Write-Warning -Message ('Check definition {0} has an unknown Kind "{1}". It is not used.' -f $objFile.Name, $strKind)
            continue
        }

        # Read the script parameters (the script is not run) to know if it takes -WhatIf.
        $boolSupportsWhatIf = $true
        if (($strKind -eq 'Script') -and $boolAvailable) {
            try {
                $objCommand = Get-Command -Name $strScript -CommandType 'ExternalScript' -ErrorAction Stop
                $boolSupportsWhatIf = ($null -ne $objCommand.Parameters) -and $objCommand.Parameters.ContainsKey('WhatIf')
            } catch {
                $boolSupportsWhatIf = $false
            }
        }

        $boolCanRepair = $false
        if ($strKind -eq 'Script') {
            $boolCanRepair = ($null -ne $hashDef['RepairParameters'])
        } else {
            $boolCanRepair = ($hashDef['Repair'] -is [scriptblock])
        }

        $hashCheckParam = @{}
        if ($hashDef['CheckParameters'] -is [hashtable]) {
            $hashCheckParam = $hashDef['CheckParameters']
        }
        $hashRepairParam = $null
        if ($hashDef['RepairParameters'] -is [hashtable]) {
            $hashRepairParam = $hashDef['RepairParameters']
        }
        $hashSettings = @{}
        if ($hashDef['Settings'] -is [hashtable]) {
            $hashSettings = $hashDef['Settings']
        }

        if (@($listCheck | Where-Object -FilterScript { $_.Id -eq [string]$hashDef['Id'] }).Count -gt 0) {
            Write-Warning -Message ('Check definition {0} has the Id "{1}", which another file already uses. It is not used.' -f $objFile.Name, $hashDef['Id'])
            continue
        }

        $boolDefault = $true
        if ($hashDef.ContainsKey('Default')) {
            $boolDefault = [bool]$hashDef['Default']
        }
        $boolDetects = $true
        if ($hashDef.ContainsKey('DetectsProblems')) {
            $boolDetects = [bool]$hashDef['DetectsProblems']
        }

        $listCheck.Add([pscustomobject][ordered]@{
                PSTypeName = 'ClientHealth.Check'
                Id = [string]$hashDef['Id']
                Name = [string]$hashDef['Name']
                # The short heading of the column in the window.
                ColumnTitle = $(if ($hashDef['ColumnTitle']) { [string]$hashDef['ColumnTitle'] } else { [string]$hashDef['Name'] })
                Description = [string]$hashDef['Description']
                Kind = $strKind
                Default = $boolDefault
                DetectsProblems = $boolDetects
                CanRepair = $boolCanRepair
                RepairDescription = [string]$hashDef['RepairDescription']
                ManualAction = [string]$hashDef['ManualAction']
                Script = $strScript
                CheckParameters = $hashCheckParam
                RepairParameters = $hashRepairParam
                Settings = $hashSettings
                RemoteCapable = (-not $hashDef.ContainsKey('RemoteCapable')) -or [bool]$hashDef['RemoteCapable']
                SupportsWhatIf = $boolSupportsWhatIf
                Test = $hashDef['Test']
                Repair = $hashDef['Repair']
                # Compare runs on this computer after the Test. Stage names the setting with the folder to copy to the target.
                Compare = $hashDef['Compare']
                Stage = [string]$hashDef['Stage']
                # Retest: the repair runs only on a computer where the Test finds the fault again.
                Retest = [bool]$hashDef['Retest']
                # StopsClient: the repair can stop CcmExec. It does not run during a task sequence or an installation.
                StopsClient = [bool]$hashDef['StopsClient']
                Available = $boolAvailable
                UnavailableReason = $strUnavailable
                DefinitionFile = $objFile.FullName
            })
    }

    if ($PSBoundParameters.ContainsKey('Id') -and ($Id.Count -gt 0)) {
        if ($Id -contains 'All') {
            return $listCheck.ToArray()
        }
        $listOut = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($strPattern in $Id) {
            $arrMatch = @($listCheck | Where-Object -FilterScript { $_.Id -like $strPattern })
            if ($arrMatch.Count -eq 0) {
                Write-Warning -Message ('No check has the Id "{0}". Get-ClientHealthCheck lists them.' -f $strPattern)
            }
            foreach ($objMatch in $arrMatch) {
                if (-not $listOut.Contains($objMatch)) {
                    $listOut.Add($objMatch)
                }
            }
        }
        return $listOut.ToArray()
    }
    if ($IncludeOnDemand) {
        return $listCheck.ToArray()
    }
    return @($listCheck | Where-Object -FilterScript { $_.Default })
}

#endregion

#region Targets

function Get-ClientHealthNameFromFile {
    <#
    .SYNOPSIS
        Reads computer names from a text file or a CSV file.
    .DESCRIPTION
        A text file has one name in each line, and # starts a comment. A CSV file needs a Name, ComputerName, DNSHostName or FQDN column.
    .PARAMETER Path
        The path of the list file.
    #>
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw ('The list file {0} is not there.' -f $Path)
    }
    if ([System.IO.Path]::GetExtension($Path) -ieq '.csv') {
        $arrRow = @(Import-Csv -LiteralPath $Path)
        if ($arrRow.Count -eq 0) {
            return @()
        }
        $arrProperty = @($arrRow[0].PSObject.Properties.Name)
        $strColumn = $null
        foreach ($strCandidate in @('DNSHostName', 'FQDN', 'ComputerName', 'Name', 'Computer', 'HostName')) {
            $strFound = $arrProperty | Where-Object -FilterScript { $_ -ieq $strCandidate } | Select-Object -First 1
            if ($null -ne $strFound) {
                $strColumn = $strFound
                break
            }
        }
        if ($null -eq $strColumn) {
            throw ('The CSV file {0} has no column DNSHostName, FQDN, ComputerName, Name, Computer or HostName.' -f $Path)
        }
        return @($arrRow | ForEach-Object -Process { [string]$_.$strColumn })
    }
    $listName = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($strLine in (Get-Content -LiteralPath $Path)) {
        $strText = ($strLine -replace '#.*$', '').Trim()
        if ($strText.Length -eq 0) {
            continue
        }
        # A line can hold more than one name, separated by commas, semicolons or spaces.
        foreach ($strPart in ($strText -split '[,;\s]+')) {
            if ($strPart.Length -gt 0) {
                $listName.Add($strPart)
            }
        }
    }
    return $listName.ToArray()
}

function Get-ClientHealthAdRoot {
    # Returns a DirectoryEntry for a path, with the alternate credential when one is given.
    param(
        [string]$Path,
        [System.Management.Automation.PSCredential]$Credential
    )
    if ($null -ne $Credential) {
        return (New-Object -TypeName 'System.DirectoryServices.DirectoryEntry' -ArgumentList @($Path, $Credential.UserName, $Credential.GetNetworkCredential().Password))
    }
    return (New-Object -TypeName 'System.DirectoryServices.DirectoryEntry' -ArgumentList @($Path))
}

function Get-ClientHealthAdPrefix {
    param([string]$Server)
    if ([string]::IsNullOrWhiteSpace($Server)) {
        return 'LDAP://'
    }
    return ('LDAP://{0}/' -f $Server.Trim())
}

function Get-ClientHealthAdDomainRoot {
    # Returns LDAP://[server/]<default naming context> from RootDSE.
    param(
        [string]$Server,
        [System.Management.Automation.PSCredential]$Credential
    )
    $strPrefix = Get-ClientHealthAdPrefix -Server $Server
    $objRootDse = Get-ClientHealthAdRoot -Path ($strPrefix + 'RootDSE') -Credential $Credential
    try {
        $strDn = [string]$objRootDse.Properties['defaultNamingContext'].Value
    } finally {
        $objRootDse.Dispose()
    }
    if ([string]::IsNullOrEmpty($strDn)) {
        throw 'The domain could not be read from RootDSE. Give -Server.'
    }
    return ($strPrefix + $strDn)
}

function Find-ClientHealthAdsi {
    # Runs one LDAP search with ADSI and returns the result objects.
    param(
        [string]$SearchRoot,
        [string]$Filter,
        [string]$Scope = 'Subtree',
        [string[]]$Property,
        [System.Management.Automation.PSCredential]$Credential
    )
    $objRoot = Get-ClientHealthAdRoot -Path $SearchRoot -Credential $Credential
    $objSearcher = New-Object -TypeName 'System.DirectoryServices.DirectorySearcher' -ArgumentList @($objRoot)
    $objSearcher.Filter = $Filter
    $objSearcher.PageSize = 1000
    $objSearcher.SearchScope = [System.DirectoryServices.SearchScope]$Scope
    foreach ($strProperty in $Property) {
        [void]$objSearcher.PropertiesToLoad.Add($strProperty)
    }
    try {
        $colResult = $objSearcher.FindAll()
        foreach ($objResult in $colResult) {
            $objResult
        }
        $colResult.Dispose()
    } finally {
        $objSearcher.Dispose()
        $objRoot.Dispose()
    }
}

function Get-ClientHealthAdsiValue {
    param($Result, [string]$Name)
    $colValue = $Result.Properties[$Name.ToLowerInvariant()]
    if (($null -eq $colValue) -or ($colValue.Count -eq 0)) {
        return $null
    }
    return $colValue[0]
}

function Get-ClientHealthAdComputer {
    <#
    .SYNOPSIS
        Reads computer names from an AD group (nested groups included) or an OU.

    .DESCRIPTION
        Uses the ActiveDirectory module when it is installed, else ADSI. Both run the same
        LDAP filter. The group search uses the in-chain rule
        (1.2.840.113556.1.4.1941), so nested groups are included, and the primary group
        ID, so "Domain Computers" works. Disabled computer accounts are left out unless
        -IncludeDisabled is set.
    #>
    [CmdletBinding()]
    param(
        [string]$Group,
        [string]$SearchBase,
        [ValidateSet('Subtree', 'OneLevel', 'Base')]
        [string]$SearchScope = 'Subtree',
        [string]$Server,
        [System.Management.Automation.PSCredential]$Credential,
        [switch]$IncludeDisabled,
        [ValidateSet('Auto', 'Module', 'Adsi')]
        [string]$Method = 'Auto'
    )

    $boolModule = $false
    if ($Method -ne 'Adsi') {
        $boolModule = ($null -ne (Get-Module -ListAvailable -Name 'ActiveDirectory' -ErrorAction SilentlyContinue))
        if ($Method -eq 'Module' -and -not $boolModule) {
            throw 'The ActiveDirectory module is not installed. Use -ADMethod Adsi or Auto.'
        }
    }
    $strEnabledFilter = '(!(userAccountControl:1.2.840.113556.1.4.803:=2))'
    if ($IncludeDisabled) {
        $strEnabledFilter = ''
    }

    $hashAdCommon = @{}
    if (-not [string]::IsNullOrWhiteSpace($Server)) {
        $hashAdCommon['Server'] = $Server
    }
    if ($null -ne $Credential) {
        $hashAdCommon['Credential'] = $Credential
    }

    $strSearchRoot = ''
    $strScope = $SearchScope
    $strMemberFilter = ''

    if (-not [string]::IsNullOrWhiteSpace($Group)) {
        # Find the group: a distinguished name, or a sAMAccountName or name.
        $strGroupDn = $null
        $intToken = $null
        if ($boolModule) {
            Import-Module -Name 'ActiveDirectory' -ErrorAction Stop -Verbose:$false
            $objGroup = Get-ADGroup -Identity $Group -Properties 'primaryGroupToken' @hashAdCommon -ErrorAction Stop
            $strGroupDn = $objGroup.DistinguishedName
            $intToken = $objGroup.primaryGroupToken
        } else {
            $strPrefix = Get-ClientHealthAdPrefix -Server $Server
            if ($Group -match '^(CN|OU)=') {
                $strFilter = ('(&(objectCategory=group)(distinguishedName={0}))' -f (ConvertTo-LdapFilterValue -Value $Group))
            } else {
                $strValue = ConvertTo-LdapFilterValue -Value $Group
                $strFilter = ('(&(objectCategory=group)(|(sAMAccountName={0})(cn={0})(name={0})))' -f $strValue)
            }
            $strDomainRoot = Get-ClientHealthAdDomainRoot -Server $Server -Credential $Credential
            $arrGroup = @(Find-ClientHealthAdsi -SearchRoot $strDomainRoot -Filter $strFilter -Property @('distinguishedName') -Credential $Credential)
            if ($arrGroup.Count -eq 0) {
                throw ('The AD group "{0}" was not found.' -f $Group)
            }
            if ($arrGroup.Count -gt 1) {
                throw ('More than one AD group matches "{0}". Give the distinguished name.' -f $Group)
            }
            $strGroupDn = [string](Get-ClientHealthAdsiValue -Result $arrGroup[0] -Name 'distinguishedName')
            $objEntry = Get-ClientHealthAdRoot -Path ($strPrefix + $strGroupDn) -Credential $Credential
            try {
                $objEntry.RefreshCache(@('primaryGroupToken'))
                $intToken = $objEntry.Properties['primaryGroupToken'].Value
            } finally {
                $objEntry.Dispose()
            }
        }
        $strDnValue = ConvertTo-LdapFilterValue -Value $strGroupDn
        if ($null -ne $intToken) {
            $strMemberFilter = ('(|(memberOf:1.2.840.113556.1.4.1941:={0})(primaryGroupID={1}))' -f $strDnValue, $intToken)
        } else {
            $strMemberFilter = ('(memberOf:1.2.840.113556.1.4.1941:={0})' -f $strDnValue)
        }
        $strScope = 'Subtree'
    } elseif (-not [string]::IsNullOrWhiteSpace($SearchBase)) {
        $strSearchRoot = $SearchBase
    } else {
        throw 'Give -Group or -SearchBase.'
    }

    $strFilter = ('(&(objectCategory=computer){0}{1})' -f $strMemberFilter, $strEnabledFilter)
    $listName = New-Object -TypeName 'System.Collections.Generic.List[string]'

    if ($boolModule) {
        Import-Module -Name 'ActiveDirectory' -ErrorAction Stop -Verbose:$false
        $hashQuery = @{
            LDAPFilter = $strFilter
            Properties = @('DNSHostName')
            ErrorAction = 'Stop'
        }
        if (-not [string]::IsNullOrEmpty($strSearchRoot)) {
            $hashQuery['SearchBase'] = $strSearchRoot
            $hashQuery['SearchScope'] = $strScope
        }
        foreach ($objComputer in @(Get-ADComputer @hashQuery @hashAdCommon)) {
            if (-not [string]::IsNullOrEmpty([string]$objComputer.DNSHostName)) {
                $listName.Add([string]$objComputer.DNSHostName)
            } else {
                $listName.Add([string]$objComputer.Name)
            }
        }
    } else {
        $strPrefix = Get-ClientHealthAdPrefix -Server $Server
        if (-not [string]::IsNullOrEmpty($strSearchRoot)) {
            $strRoot = $strPrefix + $strSearchRoot
        } else {
            $strRoot = Get-ClientHealthAdDomainRoot -Server $Server -Credential $Credential
        }
        foreach ($objResult in @(Find-ClientHealthAdsi -SearchRoot $strRoot -Filter $strFilter -Scope $strScope -Property @('name', 'dNSHostName') -Credential $Credential)) {
            $strDns = [string](Get-ClientHealthAdsiValue -Result $objResult -Name 'dNSHostName')
            if (-not [string]::IsNullOrEmpty($strDns)) {
                $listName.Add($strDns)
            } else {
                $listName.Add([string](Get-ClientHealthAdsiValue -Result $objResult -Name 'name'))
            }
        }
    }
    return $listName.ToArray()
}

function Resolve-ClientHealthTarget {
    <#
    .SYNOPSIS
        Builds the list of target computers from names, a list file, an AD group and an
        OU. All sources that are given are added together. Duplicate names are removed
        (a short name counts as one computer with its FQDN when exactly one FQDN in the
        list has that short name; the FQDN is kept).

    .OUTPUTS
        String names. An empty result means "this computer".
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    [OutputType([object[]])]
    param(
        [string[]]$ComputerName,
        [string]$ListPath,
        [string]$ADGroup,
        [string]$SearchBase,
        [ValidateSet('Subtree', 'OneLevel')]
        [string]$SearchScope = 'Subtree',
        [string]$Server,
        [System.Management.Automation.PSCredential]$Credential,
        [switch]$IncludeDisabled,
        [ValidateSet('Auto', 'Module', 'Adsi')]
        [string]$ADMethod = 'Auto'
    )

    $listRaw = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($strName in @($ComputerName)) {
        if (-not [string]::IsNullOrWhiteSpace($strName)) {
            foreach ($strPart in ($strName -split '[,;\s]+')) {
                if ($strPart.Length -gt 0) {
                    $listRaw.Add($strPart)
                }
            }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ListPath)) {
        foreach ($strName in @(Get-ClientHealthNameFromFile -Path $ListPath)) {
            $listRaw.Add($strName)
        }
    }
    $hashAd = @{
        Server = $Server
        Credential = $Credential
        IncludeDisabled = $IncludeDisabled
        Method = $ADMethod
    }
    if (-not [string]::IsNullOrWhiteSpace($ADGroup)) {
        foreach ($strName in @(Get-ClientHealthAdComputer -Group $ADGroup @hashAd)) {
            $listRaw.Add($strName)
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($SearchBase)) {
        foreach ($strName in @(Get-ClientHealthAdComputer -SearchBase $SearchBase -SearchScope $SearchScope @hashAd)) {
            $listRaw.Add($strName)
        }
    }

    # One entry for each name. A short name joins an FQDN only when one FQDN matches it.
    $listName = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $hashFqdn = @{}
    foreach ($strRaw in $listRaw) {
        $strName = $strRaw.Trim().TrimStart('\').TrimEnd('.')
        if (($strName.Length -eq 0) -or ($listName -contains $strName)) {
            continue
        }
        $listName.Add($strName)
        if ($strName.Contains('.') -and ($strName -notmatch '^\d{1,3}(\.\d{1,3}){3}$')) {
            $strShort = $strName.Split('.')[0]
            $hashFqdn[$strShort] = @($hashFqdn[$strShort] | Where-Object -FilterScript { $_ }) + $strName
        }
    }
    $listTarget = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($strName in $listName) {
        if ($hashFqdn.ContainsKey($strName) -and ($hashFqdn[$strName].Count -eq 1)) {
            $strName = $hashFqdn[$strName][0]
        }
        if ($listTarget -notcontains $strName) {
            $listTarget.Add($strName)
        }
    }
    return @($listTarget)
}

#endregion

#region Results

function New-ClientHealthResult {
    <#
    .SYNOPSIS
        Makes one result row (one computer and one check).
    #>
    [CmdletBinding()]
    param(
        [string]$ComputerName,
        [object]$Check,
        [string]$CheckId,
        [string]$CheckName,
        [ValidateSet('Check', 'Repair', 'WhatIf')]
        [string]$Mode = 'Check',
        [string]$Status,
        [int]$ExitCode,
        [string]$Finding,
        [string]$ScriptStatus = '',
        [string]$LogPath = '',
        [object]$Detail,
        [bool]$Local = $false,
        [string]$Reason = ''
    )
    # An on-demand row is not a problem, so it has exit code 0.
    if ($Status -eq 'Available') {
        $ExitCode = 0
    }
    $strId = $CheckId
    $strName = $CheckName
    $strProposed = ''
    $boolCanRepair = $false
    if ($null -ne $Check) {
        $strId = $Check.Id
        $strName = $Check.Name
        if (@('Issue', 'Available') -contains $Status) {
            if ($Check.CanRepair) {
                $strProposed = $Check.RepairDescription
                $boolCanRepair = $true
            } elseif (-not [string]::IsNullOrEmpty($Check.ManualAction)) {
                $strProposed = ('Manual: {0}' -f $Check.ManualAction)
            }
        }
    }
    # A ScriptBlock check can say that its finding has no automatic repair.
    if ($boolCanRepair -and ($null -ne $Detail) -and ($null -ne $Detail.PSObject.Properties['CanRepair']) -and (-not [bool]$Detail.CanRepair)) {
        $boolCanRepair = $false
        $strProposed = ''
    }
    # A dry run changes nothing, so its rows can still be repaired.
    if ($Mode -eq 'Repair') {
        $boolCanRepair = $false
        $strProposed = ''
    }
    [pscustomobject][ordered]@{
        PSTypeName = 'ClientHealth.Result'
        ComputerName = $ComputerName
        CheckId = $strId
        Check = $strName
        Status = $Status
        Finding = $Finding
        ProposedFix = $strProposed
        CanRepair = $boolCanRepair
        Mode = $Mode
        ExitCode = $ExitCode
        ScriptStatus = $ScriptStatus
        LogPath = $LogPath
        Time = (Get-Date)
        Local = $Local
        Detail = $Detail
        Reason = $Reason
    }
}

function Get-ClientHealthShownText {
    <#
    .SYNOPSIS
        Returns the text of a result row that the window can show.
    .DESCRIPTION
        A script puts the text of an exception in its message when a check or a repair fails. The window shows fixed text only, so a
        row with the status Error, RepairFailed or Unreachable gets a fixed finding, and the text of the script goes to Reason for the log.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Status, [string]$Message, [string]$ErrorText = '')
    $strShown = $Message
    $strReason = ''
    $hashFixed = @{
        Error = 'The check stopped. The log file has the reason.'
        RepairFailed = 'The repair failed. The log file has the reason.'
        Unreachable = 'The computer did not answer. The log file has the reason.'
    }
    if ($hashFixed.ContainsKey($Status) -and -not [string]::IsNullOrEmpty($Message)) {
        $strShown = $hashFixed[$Status]
        $strReason = $Message
    }
    if (-not [string]::IsNullOrEmpty($ErrorText)) {
        $strReason = ('{0} {1}' -f $strReason, $ErrorText).Trim()
    }
    [pscustomobject]@{ Finding = $strShown; Reason = $strReason }
}

function ConvertTo-ClientHealthStatus {
    # Maps a script exit code to a row status.
    param(
        [int]$ExitCode,
        [string]$Mode,
        [string]$ScriptStatus,
        [bool]$DetectsProblems = $true
    )
    if ($Mode -eq 'Check') {
        if (($ExitCode -eq 1) -and -not $DetectsProblems) {
            return 'Available'
        }
        if ($script:StatusFromExitCode.ContainsKey($ExitCode)) {
            return $script:StatusFromExitCode[$ExitCode]
        }
        return 'Error'
    }
    if ($Mode -eq 'WhatIf') {
        switch ($ExitCode) {
            0 { return 'Healthy' }
            1 { return 'Issue' }
            2 { return 'Error' }
            3 { return 'NotRun' }
            4 { return 'Unreachable' }
            default { return 'Error' }
        }
    }
    switch ($ExitCode) {
        0 {
            if ($script:UnchangedScriptStatus -contains $ScriptStatus) {
                return 'Healthy'
            }
            return 'Repaired'
        }
        1 { return 'Issue' }
        2 { return 'RepairFailed' }
        3 { return 'NotRun' }
        4 { return 'Unreachable' }
        3010 { return 'RebootRequired' }
        default { return 'RepairFailed' }
    }
}


function ConvertTo-ClientHealthMatrix {
    <#
    .SYNOPSIS
        Turns the rows into one row for each computer with one column for each check
        (the check Id), the value being the status. The last row of a computer and check
        counts, so a check after a repair replaces the scan result.

    .DESCRIPTION
        The columns come from the rows and from -Check, in the order of the check files.
        A check file that you add to the Checks folder adds a column; a file that you
        remove drops it. A computer that a check did not run on has an empty cell.

    .OUTPUTS
        PSCustomObject with ComputerName, Worst (the most severe status of the row) and one
        property for each check Id.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Result,
        [object[]]$Check
    )
    $arrRow = @($Result | Where-Object -FilterScript { $null -ne $_ })
    $listColumn = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if (@($arrRow | Where-Object -FilterScript { $_.CheckId -eq 'Connection' }).Count -gt 0) {
        $listColumn.Add('Connection')
    }
    foreach ($objCheck in @($Check)) {
        if (($null -ne $objCheck) -and -not $listColumn.Contains($objCheck.Id)) {
            $listColumn.Add($objCheck.Id)
        }
    }
    foreach ($objRow in $arrRow) {
        if (-not $listColumn.Contains([string]$objRow.CheckId)) {
            $listColumn.Add([string]$objRow.CheckId)
        }
    }
    $hashCell = @{}
    $listComputer = New-Object -TypeName 'System.Collections.Generic.List[string]'
    # A set, not a list search: a list search for each row makes the work grow with the square of the computers.
    $setComputer = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($objRow in $arrRow) {
        $strComputer = [string]$objRow.ComputerName
        if ($setComputer.Add($strComputer)) {
            $listComputer.Add($strComputer)
        }
        $hashCell[('{0}|{1}' -f $strComputer, $objRow.CheckId)] = $objRow
    }
    foreach ($strComputer in ($listComputer | Sort-Object)) {
        $hashOut = [ordered]@{ ComputerName = $strComputer; Worst = '' }
        $listCode = New-Object -TypeName 'System.Collections.Generic.List[object]'
        foreach ($strColumn in $listColumn) {
            $strKey = ('{0}|{1}' -f $strComputer, $strColumn)
            if ($hashCell.ContainsKey($strKey)) {
                $hashOut[$strColumn] = [string]$hashCell[$strKey].Status
                $listCode.Add($hashCell[$strKey])
            } else {
                $hashOut[$strColumn] = ''
            }
        }
        $intWorst = Get-ClientHealthExitCode -Result $listCode.ToArray()
        $strWorst = 'Healthy'
        if ($script:StatusFromExitCode.ContainsKey($intWorst)) {
            $strWorst = $script:StatusFromExitCode[$intWorst]
        }
        $hashOut['Worst'] = $strWorst
        [pscustomobject]$hashOut
    }
}

#endregion

#region Runs

function Test-ClientHealthConnection {
    <#
    .SYNOPSIS
        Opens one WinRM run on every target at the same time. Returns one object for each
        target with Reachable, Message and IsAdmin.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ComputerName,
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32
    )
    $hashInvoke = @{
        ComputerName = $ComputerName
        ThrottleLimit = $ThrottleLimit
        SessionOption = (New-ClientHealthSessionOption)
        ErrorAction = 'SilentlyContinue'
        ErrorVariable = 'arrConnectError'
        ScriptBlock = {
            $objIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
            $objPrincipal = New-Object -TypeName 'Security.Principal.WindowsPrincipal' -ArgumentList @($objIdentity)
            [pscustomobject]@{
                Name = $env:COMPUTERNAME
                IsAdmin = $objPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
                PSVersion = $PSVersionTable.PSVersion.ToString()
            }
        }
    }
    if ($null -ne $Credential) {
        $hashInvoke['Credential'] = $Credential
    }
    $arrConnectError = @()
    $arrAnswer = @(Invoke-Command @hashInvoke)
    $hashError = @{}
    foreach ($objError in @($arrConnectError)) {
        $strTarget = ''
        if ($null -ne $objError.TargetObject) {
            $strTarget = [string]$objError.TargetObject
        }
        if ([string]::IsNullOrEmpty($strTarget) -and ($null -ne $objError.Exception) -and ($objError.Exception.PSObject.Properties['ComputerName'])) {
            $strTarget = [string]$objError.Exception.ComputerName
        }
        if (-not [string]::IsNullOrEmpty($strTarget)) {
            $hashError[$strTarget.ToLowerInvariant()] = $objError.Exception.Message
        }
    }
    foreach ($strName in $ComputerName) {
        $objAnswer = $arrAnswer | Where-Object -FilterScript { $_.PSComputerName -eq $strName } | Select-Object -First 1
        if ($null -ne $objAnswer) {
            [pscustomobject]@{
                ComputerName = $strName
                Reachable = $true
                IsAdmin = [bool]$objAnswer.IsAdmin
                PSVersion = [string]$objAnswer.PSVersion
                Message = ''
                Reason = ''
            }
        } else {
            # The window shows the fixed text. The reason of the failure is in Reason, for the log file.
            $strReason = ''
            if ($hashError.ContainsKey($strName.ToLowerInvariant())) {
                $strReason = $hashError[$strName.ToLowerInvariant()]
            }
            [pscustomobject]@{
                ComputerName = $strName
                Reachable = $false
                IsAdmin = $false
                PSVersion = ''
                Message = 'WinRM did not answer. The log file has the reason.'
                Reason = $strReason
            }
        }
    }
}

function Merge-ClientHealthParameter {
    # Adds the per-check values of -CheckParameter to a copy of a parameter hashtable.
    param(
        [hashtable]$Base,
        [hashtable]$Override,
        [string]$CheckId
    )
    $hashOut = @{}
    if ($null -ne $Base) {
        foreach ($strKey in $Base.Keys) {
            $hashOut[$strKey] = $Base[$strKey]
        }
    }
    if (($null -ne $Override) -and $Override.ContainsKey($CheckId) -and ($Override[$CheckId] -is [hashtable])) {
        $hashCheck = $Override[$CheckId]
        foreach ($strKey in $hashCheck.Keys) {
            $hashOut[$strKey] = $hashCheck[$strKey]
        }
    }
    return $hashOut
}

function Invoke-ClientHealthSiteQuery {
    # A WQL query on the SMS Provider of the site.
    param(
        [string]$SmsProvider,
        [string]$SiteCode,
        [string]$Query,
        [System.Management.Automation.PSCredential]$Credential
    )
    $hashSession = @{ ErrorAction = 'Stop' }
    if (-not (Test-ClientHealthLocalName -Name $SmsProvider)) {
        $hashSession['ComputerName'] = $SmsProvider
        if ($null -ne $Credential) {
            $hashSession['Credential'] = $Credential
        }
    }
    $objSession = New-CimSession @hashSession
    try {
        Get-CimInstance -CimSession $objSession -Namespace ('root\sms\site_{0}' -f $SiteCode) -Query $Query -ErrorAction Stop
    } finally {
        # A dry run sets WhatIfPreference; a session of this query is closed in every run.
        Remove-CimSession -CimSession $objSession -WhatIf:$false -Confirm:$false
    }
}

function New-ClientHealthSessionOption {
    # The options of a WinRM session. A computer that does not accept the connection ends the attempt after 30 seconds, not
    # after the default of 3 minutes. The time that a command can run is not limited here: a repair such as DISM runs long,
    # and the scripts limit each native command themselves.
    [CmdletBinding()]
    [OutputType([object])]
    param()
    return (New-PSSessionOption -OpenTimeout 30000)
}

#region Alternate credential guard
# A wrong password for the alternate account must not be sent to every target: each failed logon counts for the lockout of
# the account in Active Directory, and every other tool that uses the account fails when it is locked. The scan sends the
# credential to one target first and stops at a refused logon. A target that refused the credential is not tried again in
# this session with the same credential. The list is in the application domain, so every runspace of the window sees it.
# The same design as the credential guard of Device Inspector.

$script:CredentialStateKey = 'ClientHealth.CredentialState.2026.12.23'

function Get-ClientHealthCredentialState {
    $objDomain = [System.AppDomain]::CurrentDomain
    $objState = $objDomain.GetData($script:CredentialStateKey)
    if ($null -eq $objState) {
        $objDomain.SetData($script:CredentialStateKey, [hashtable]::Synchronized(@{ Refused = [hashtable]::Synchronized(@{}) }))
        $objState = $objDomain.GetData($script:CredentialStateKey)
    }
    return $objState
}

function Clear-ClientHealthCredentialState {
    # Forgets every target that refused a credential.
    [CmdletBinding()]
    param()
    (Get-ClientHealthCredentialState)['Refused'].Clear()
}

function Get-ClientHealthCredentialKey {
    param([string]$ComputerName, [System.Management.Automation.PSCredential]$Credential)
    $strName = $ComputerName.Trim().TrimEnd('.').ToLowerInvariant()
    $objAddress = $null
    # The full name and the short name of a computer are one target. An IP address is kept whole.
    if (-not [System.Net.IPAddress]::TryParse($strName, [ref]$objAddress)) { $strName = $strName.Split('.')[0] }
    '{0}|{1}' -f $strName, $Credential.UserName.ToLowerInvariant()
}

function Test-ClientHealthLogonFailureText {
    # True when the text of an error says that Windows refused the account: a wrong user name or password, a locked or
    # disabled account, or an expired password.
    param([string]$Text)
    foreach ($strPattern in @('logon failure', 'logon attempt failed', 'user name or password is incorrect',
            'unknown user name or bad password', 'password is not correct', 'account is currently disabled', 'account has been locked',
            'account is locked', 'account has expired', 'currently locked out', 'password has expired', 'password must be changed',
            'account restrictions', 'logon hours', 'preauthentication failed', '0x8007052e', '0x80070775', '0x80070533', '0x80070532',
            '0x80070531', '0x80070530', '0x8009030c')) {
        if ($Text.IndexOf($strPattern, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Test-ClientHealthAccessDeniedText {
    # True when the text of an error says access is denied. WinRM says this for a wrong password, and also for a correct account
    # that is not an administrator on that computer. One answer alone does not show which.
    param([string]$Text)
    foreach ($strPattern in @('access is denied', 'access denied', '0x80070005', 'WBEM_E_ACCESS_DENIED', 'AccessDenied')) {
        if ($Text.IndexOf($strPattern, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Get-ClientHealthErrorText {
    # The messages of an error record and of its inner exceptions, in one text.
    param($ErrorRecord)
    $listText = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $objException = $null
    if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) {
        $listText.Add([string]$ErrorRecord.FullyQualifiedErrorId)
        $objException = $ErrorRecord.Exception
    } elseif ($ErrorRecord -is [System.Exception]) {
        $objException = $ErrorRecord
    } else {
        $listText.Add([string]$ErrorRecord)
    }
    $intDepth = 0
    while (($null -ne $objException) -and ($intDepth -lt 6)) {
        $listText.Add([string]$objException.Message)
        if ($objException -is [System.UnauthorizedAccessException]) { $listText.Add('access denied') }
        $objException = $objException.InnerException
        $intDepth++
    }
    return ($listText -join ' ')
}

function Get-ClientHealthRefusedText {
    # The error text of an earlier refusal of this credential on this computer, or an empty text. A credential that the
    # operator entered again is another object, so the earlier refusal does not count for it.
    param([string]$ComputerName, [System.Management.Automation.PSCredential]$Credential)
    $hashRefused = (Get-ClientHealthCredentialState)['Refused']
    $strKey = Get-ClientHealthCredentialKey -ComputerName $ComputerName -Credential $Credential
    if (-not $hashRefused.ContainsKey($strKey)) { return '' }
    $objEntry = $hashRefused[$strKey]
    if ([object]::ReferenceEquals($objEntry.Credential.Target, $Credential)) { return [string]$objEntry.Text }
    $hashRefused.Remove($strKey)
    return ''
}

function Register-ClientHealthRefusal {
    param([string]$ComputerName, [System.Management.Automation.PSCredential]$Credential, [string]$Text)
    $hashRefused = (Get-ClientHealthCredentialState)['Refused']
    $hashRefused[(Get-ClientHealthCredentialKey -ComputerName $ComputerName -Credential $Credential)] = [pscustomobject]@{
        Credential = (New-Object -TypeName 'System.WeakReference' -ArgumentList $Credential)
        Text = $Text
    }
}

function Test-ClientHealthCredential {
    <#
    .SYNOPSIS
        Tests the alternate credential on one target before a run sends it to all targets.

    .DESCRIPTION
        Opens one WinRM run on the first target. A target that does not answer for another reason (it is off, or the name
        does not resolve) does not use the credential, so the function tries the next target, up to MaxTarget targets. It
        stops at the first refused logon and records the target, so that no other attempt is made.

    .OUTPUTS
        PSCustomObject with Status (Accepted, Refused or Unknown), ComputerName (the target that decided) and Reason (the
        text of the error of a refused logon).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$ComputerName,
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential,
        [int]$MaxTarget = 3
    )
    $intTried = 0
    $intDenied = 0
    foreach ($strName in $ComputerName) {
        if ($intTried -ge $MaxTarget) { break }
        $intTried++
        try {
            $null = Invoke-Command -ComputerName $strName -Credential $Credential -ScriptBlock { $true } -SessionOption (New-ClientHealthSessionOption) -ErrorAction Stop
            return [pscustomobject]@{ Status = 'Accepted'; ComputerName = $strName; Reason = '' }
        } catch {
            $strText = Get-ClientHealthErrorText -ErrorRecord $_
            if (Test-ClientHealthLogonFailureText -Text $strText) {
                Register-ClientHealthRefusal -ComputerName $strName -Credential $Credential -Text $strText
                return [pscustomobject]@{ Status = 'Refused'; ComputerName = $strName; Reason = $strText }
            }
            if (Test-ClientHealthAccessDeniedText -Text $strText) {
                # A wrong password and a correct account that is not an administrator there give the same answer. The run
                # stops at the second computer that answers so, and each of them is not tried again.
                Register-ClientHealthRefusal -ComputerName $strName -Credential $Credential -Text $strText
                $intDenied++
                if ($intDenied -ge 2) {
                    return [pscustomobject]@{ Status = 'Refused'; ComputerName = $strName; Reason = $strText }
                }
            }
        }
    }
    return [pscustomobject]@{ Status = 'Unknown'; ComputerName = ''; Reason = '' }
}

#endregion

function ConvertTo-ClientHealthCsvText {
    # A text that starts with = + - @ or a control character runs as a formula when Excel opens the CSV file. A single quote
    # in front of it makes it text. The text comes from the computers that the tool checks, so it is not trusted.
    param([AllowNull()][object]$Value)
    if ($Value -isnot [string]) { return $Value }
    if ($Value -match '^[=+\-@\t\r]') { return ("'" + $Value) }
    return $Value
}

function ConvertTo-ClientHealthCsvRow {
    # A copy of a row with the formula text of each string value made safe.
    param([Parameter(ValueFromPipeline = $true)][object]$Row)
    process {
        $hashOut = [ordered]@{}
        foreach ($objProperty in $Row.PSObject.Properties) {
            $hashOut[$objProperty.Name] = ConvertTo-ClientHealthCsvText -Value $objProperty.Value
        }
        [pscustomobject]$hashOut
    }
}

function Get-ClientHealthSiteValue {
    <#
    .SYNOPSIS
        The expected values of the client checks: from the given values first, then from the site.

    .DESCRIPTION
        With an SMS Provider and a site code, the empty values come from the site:
        ManagementPoint from SMS_SystemResourceList, InstallSource (the Client folder of the site server) from SMS_Site,
        and ClientVersion from SMS_CM_UpdatePackages (the highest client version of an update that is not newer than the
        site version). A site that does not answer leaves the values empty.

    .PARAMETER Site
        Hashtable with SmsProvider, SiteCode, InstallSource, ManagementPoint, ClientVersion and WantedSiteCode. All are
        optional. SiteCode is the site of the SMS Provider. WantedSiteCode, the site that the clients must have, never
        comes from the site.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [hashtable]$Site,
        [System.Management.Automation.PSCredential]$Credential
    )
    $hashSite = @{ SmsProvider = ''; SiteCode = ''; InstallSource = ''; ManagementPoint = ''; ClientVersion = ''; WantedSiteCode = '' }
    if ($null -ne $Site) {
        foreach ($strKey in @($Site.Keys)) {
            $hashSite[$strKey] = ([string]$Site[$strKey]).Trim()
        }
    }
    if ((-not $hashSite['SmsProvider']) -or ($hashSite['SiteCode'] -notmatch '^[A-Za-z0-9]{3}$')) {
        return $hashSite
    }
    $hashQuery = @{ SmsProvider = $hashSite['SmsProvider']; SiteCode = $hashSite['SiteCode']; Credential = $Credential }
    try {
        $objSite = Invoke-ClientHealthSiteQuery @hashQuery -Query ("SELECT ServerName, Version FROM SMS_Site WHERE SiteCode='{0}'" -f $hashSite['SiteCode']) | Select-Object -First 1
        if ($null -eq $objSite) {
            Write-Warning -Message ('The SMS Provider {0} has no site {1}.' -f $hashSite['SmsProvider'], $hashSite['SiteCode'])
            return $hashSite
        }
        if (-not $hashSite['InstallSource']) {
            $hashSite['InstallSource'] = '\\{0}\SMS_{1}\Client' -f $objSite.ServerName, $hashSite['SiteCode']
        }
        if (-not $hashSite['ManagementPoint']) {
            $objPoint = Invoke-ClientHealthSiteQuery @hashQuery -Query ("SELECT ServerName FROM SMS_SystemResourceList WHERE RoleName='SMS Management Point' AND SiteCode='{0}'" -f $hashSite['SiteCode']) | Select-Object -First 1
            if ($null -ne $objPoint) {
                $hashSite['ManagementPoint'] = [string]$objPoint.ServerName
            }
        }
        if (-not $hashSite['ClientVersion']) {
            $objSiteVersion = [version]$objSite.Version
            $objBest = $null
            foreach ($objUpdate in @(Invoke-ClientHealthSiteQuery @hashQuery -Query 'SELECT FullVersion, ClientVersion FROM SMS_CM_UpdatePackages')) {
                $objFull = $null
                $objClient = $null
                if ([version]::TryParse([string]$objUpdate.FullVersion, [ref]$objFull) -and [version]::TryParse([string]$objUpdate.ClientVersion, [ref]$objClient)) {
                    if (($objFull -le $objSiteVersion) -and (($null -eq $objBest) -or ($objClient -gt $objBest))) {
                        $objBest = $objClient
                    }
                }
            }
            if ($null -ne $objBest) {
                # The client writes the version with two digits in the second part (5.00.9146.1009).
                $hashSite['ClientVersion'] = '{0}.{1:00}.{2}.{3}' -f $objBest.Major, $objBest.Minor, $objBest.Build, $objBest.Revision
            }
        }
    } catch {
        Write-Warning -Message ('The site did not answer: {0}' -f $_.Exception.Message)
    }
    return $hashSite
}

function Copy-ClientHealthSetup {
    # Copies the install source to a new folder below %windir% on each target, because the target cannot sign in to a
    # share with the account of the tool. Only administrators and SYSTEM can write below %windir%, so no other user can add
    # a file next to ccmsetup.exe, which runs elevated. With a management point, ccmsetup.exe is the only file that is
    # needed. Returns a hashtable: computer name (lower case) and the reason why the copy failed.
    param(
        [string]$Source,
        [string]$FolderName,
        [string[]]$ComputerName = @(),
        [System.Management.Automation.PSCredential]$Credential,
        [switch]$SetupFileOnly,
        [hashtable]$State
    )
    $sbFolder = {
        param([string]$Name)
        # A client setup that runs can use the folder of an earlier run. Nothing is removed or copied then.
        if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) { return '' }
        foreach ($objOld in @(Get-ChildItem -LiteralPath $env:windir -Directory -Filter 'ClientHealthSetup-*' -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $objOld.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
        $strFolder = Join-Path -Path $env:windir -ChildPath $Name
        # No -Force: a folder that is there already is an error.
        [void](New-Item -Path $strFolder -ItemType Directory -ErrorAction Stop)
        $strFolder
    }
    $hashFailed = @{}
    $arrKey = @($ComputerName)
    if ($arrKey.Count -eq 0) { $arrKey = @($env:COMPUTERNAME) }
    $strDrive = ''
    try {
        try {
            $strRoot = $Source.TrimEnd('\')
            if (($null -ne $Credential) -and $strRoot.StartsWith('\\') -and -not (Test-Path -LiteralPath $strRoot -ErrorAction SilentlyContinue)) {
                $strDrive = 'ChSource'
                [void](New-PSDrive -Name $strDrive -PSProvider FileSystem -Root $strRoot -Credential $Credential -ErrorAction Stop)
                $strRoot = '{0}:' -f $strDrive
            }
            $strFrom = Join-Path -Path $strRoot -ChildPath 'ccmsetup.exe'
            if (-not (Test-Path -LiteralPath $strFrom -PathType Leaf)) {
                # With a management point, the ccmsetup.exe that is on the computer can still do the repair.
                Write-Warning -Message ('The install source {0} has no ccmsetup.exe or cannot be read.' -f $Source)
                return $hashFailed
            }
        } catch {
            Write-Warning -Message ('The install source {0} cannot be read: {1}' -f $Source, $_.Exception.Message)
            foreach ($strName in $arrKey) { $hashFailed[$strName.ToLowerInvariant()] = $_.Exception.Message }
            return $hashFailed
        }
        if ($ComputerName.Count -eq 0) {
            try {
                $strFolder = & $sbFolder $FolderName
                if (-not $strFolder) { return $hashFailed }
                if ($SetupFileOnly) {
                    Copy-Item -LiteralPath $strFrom -Destination $strFolder -ErrorAction Stop
                } else {
                    Copy-Item -Path (Join-Path -Path $strRoot -ChildPath '*') -Destination $strFolder -Recurse -Force -ErrorAction Stop
                }
            } catch {
                Write-Warning -Message ('The install source was not copied: {0}' -f $_.Exception.Message)
                $hashFailed[$env:COMPUTERNAME.ToLowerInvariant()] = $_.Exception.Message
            }
            return $hashFailed
        }
        foreach ($strName in $ComputerName) {
            # The copy runs for one computer after the other. Cancel stops it before the next computer.
            if (Test-ClientHealthCancel -State $State) { $hashFailed[$strName.ToLowerInvariant()] = 'Cancelled.'; continue }
            $hashSession = @{ ComputerName = $strName; SessionOption = (New-ClientHealthSessionOption); ErrorAction = 'Stop' }
            if ($null -ne $Credential) {
                $hashSession['Credential'] = $Credential
            }
            $objSession = $null
            try {
                $objSession = New-PSSession @hashSession
                $strFolder = Invoke-Command -Session $objSession -ScriptBlock $sbFolder -ArgumentList $FolderName -ErrorAction Stop
                if (-not $strFolder) { continue }
                if ($SetupFileOnly) {
                    Copy-Item -LiteralPath $strFrom -Destination $strFolder -ToSession $objSession -ErrorAction Stop
                } else {
                    foreach ($objItem in @(Get-ChildItem -LiteralPath $strRoot)) {
                        Copy-Item -LiteralPath $objItem.FullName -Destination $strFolder -ToSession $objSession -Recurse -Force -ErrorAction Stop
                    }
                }
            } catch {
                Write-Warning -Message ('The install source was not copied to {0}: {1}' -f $strName, $_.Exception.Message)
                $hashFailed[$strName.ToLowerInvariant()] = $_.Exception.Message
            } finally {
                if ($null -ne $objSession) {
                    Remove-PSSession -Session $objSession
                }
            }
        }
        return $hashFailed
    } finally {
        if ($strDrive) {
            Remove-PSDrive -Name $strDrive -ErrorAction SilentlyContinue
        }
    }
}

function Remove-ClientHealthSetup {
    # Removes the copied install source. It stays when client setup still runs.
    param(
        [string]$FolderName,
        [string[]]$ComputerName = @(),
        [System.Management.Automation.PSCredential]$Credential
    )
    $sbRemove = {
        param([string]$Name)
        if (@(Get-Process -Name 'ccmsetup' -ErrorAction SilentlyContinue).Count -gt 0) { return }
        $strFolder = Join-Path -Path $env:windir -ChildPath $Name
        if (Test-Path -LiteralPath $strFolder) { Remove-Item -LiteralPath $strFolder -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($ComputerName.Count -eq 0) {
        & $sbRemove $FolderName
        return
    }
    $hashInvoke = @{ ComputerName = $ComputerName; ScriptBlock = $sbRemove; ArgumentList = $FolderName; SessionOption = (New-ClientHealthSessionOption); ErrorAction = 'SilentlyContinue' }
    if ($null -ne $Credential) {
        $hashInvoke['Credential'] = $Credential
    }
    Invoke-Command @hashInvoke
}

function Get-ClientHealthSourceSetting {
    <#
    .SYNOPSIS
        Checks the repair source of the Component Store check (the source box of the window).

    .DESCRIPTION
        With no text there is no source. A path on the target must have a drive letter: a network share does not work through
        remoting, because the remote session cannot pass the credential to the share. A path on this computer must exist, and a
        file is an ISO, WIM or ESD file. Returns IsValid, Message (a fixed text for the person), Source and Copy (true when the
        source is copied to the targets first).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()][string]$Path = '',
        [bool]$CopyFromThisComputer = $false
    )
    $strPath = $Path.Trim().Trim('"')
    if ($strPath.Length -eq 0) {
        return [pscustomobject]@{ IsValid = $true; Message = ''; Source = ''; Copy = $false }
    }
    if ($CopyFromThisComputer) {
        if (-not (Test-Path -LiteralPath $strPath)) {
            return [pscustomobject]@{ IsValid = $false; Message = 'The source was not found on this computer. Choose an ISO, WIM or ESD file, or a folder, or clear the box.'; Source = $strPath; Copy = $true }
        }
        if ((Test-Path -LiteralPath $strPath -PathType Leaf) -and ($strPath -notmatch '\.(iso|wim|esd)$')) {
            return [pscustomobject]@{ IsValid = $false; Message = 'The source is an ISO, WIM or ESD file, or a folder.'; Source = $strPath; Copy = $true }
        }
        return [pscustomobject]@{ IsValid = $true; Message = ''; Source = $strPath; Copy = $true }
    }
    if ($strPath.StartsWith('\\')) {
        return [pscustomobject]@{ IsValid = $false; Message = 'A source on a network share does not work, because the remote session cannot pass the credential to the share. Use a path on the target, or copy the source from this computer.'; Source = $strPath; Copy = $false }
    }
    if ($strPath -notmatch '^[A-Za-z]:\\') {
        return [pscustomobject]@{ IsValid = $false; Message = 'Enter the path as the target sees it, with a drive letter, for example D:\sources\install.wim.'; Source = $strPath; Copy = $false }
    }
    return [pscustomobject]@{ IsValid = $true; Message = ''; Source = $strPath; Copy = $false }
}

function Copy-ClientHealthFileStep {
    # Copies one file in blocks, so that the window shows the progress and Cancel stops the copy. A partial file is removed.
    param(
        [string]$From,
        [string]$To,
        [string]$Label,
        [hashtable]$State,
        [long]$DoneBefore = 0,
        [long]$Total = 0
    )
    $intBlock = 4MB
    $arrBuffer = New-Object -TypeName 'byte[]' -ArgumentList $intBlock
    $objIn = [System.IO.File]::Open($From, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    $boolDone = $false
    try {
        $objOut = [System.IO.File]::Open($To, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $longDone = $DoneBefore
            $dtmShown = Get-Date
            while (($intRead = $objIn.Read($arrBuffer, 0, $intBlock)) -gt 0) {
                if (Test-ClientHealthCancel -State $State) { throw 'Cancelled.' }
                $objOut.Write($arrBuffer, 0, $intRead)
                $longDone += $intRead
                if ((((Get-Date) - $dtmShown).TotalMilliseconds -ge 500) -and ($Total -gt 0)) {
                    Write-ClientHealthStep -State $State -Text ('{0}: {1}%' -f $Label, [int](100 * $longDone / $Total))
                    $dtmShown = Get-Date
                }
            }
            $boolDone = $true
        } finally {
            $objOut.Dispose()
        }
    } finally {
        $objIn.Dispose()
        if (-not $boolDone) { Remove-Item -LiteralPath $To -Force -ErrorAction SilentlyContinue }
    }
}

function Connect-ClientHealthAdminShare {
    # Opens the share ADMIN$ of a target. With a credential, the share gets a PSDrive for it. Returns Root and Drive (the PSDrive name,
    # empty when no PSDrive was made). The caller removes the PSDrive.
    param(
        [string]$ComputerName,
        [System.Management.Automation.PSCredential]$Credential,
        [string]$DriveName
    )
    $strRoot = '\\{0}\ADMIN$' -f $ComputerName
    if ($null -eq $Credential) {
        return [pscustomobject]@{ Root = $strRoot; Drive = '' }
    }
    [void](New-PSDrive -Name $DriveName -PSProvider FileSystem -Root $strRoot -Credential $Credential -Scope Global -ErrorAction Stop)
    # The drive makes the SMB connection with the credential. The UNC path then works for the .NET file calls too.
    return [pscustomobject]@{ Root = $strRoot; Drive = $DriveName }
}

function Copy-ClientHealthSource {
    <#
    .SYNOPSIS
        Copies the repair source (an ISO, WIM or ESD file, or a folder) from this computer to each target, below %windir% on the target.
    .DESCRIPTION
        A source on this computer is not a path on the target, and a network share does not work through remoting, so the source goes to the
        target first, through the share ADMIN$ with the credential of the run. Only administrators and SYSTEM can write below %windir%.
        The copy writes the progress to the state hashtable (Step) and stops when Cancel is true. A target that is this computer gets
        the path of the source as it is, and no copy. Returns a hashtable: Path (computer name in lower case and the path on that
        target), Failed (computer name in lower case and the reason), Copied (the names that have a copy to remove).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [string[]]$ComputerName = @(),
        [System.Management.Automation.PSCredential]$Credential,
        [string]$FolderName,
        [hashtable]$State
    )
    $hashOut = @{ Path = @{}; Failed = @{}; Copied = @() }
    $boolFolder = Test-Path -LiteralPath $Source -PathType Container
    $arrFile = @()
    $strLeaf = Split-Path -Path $Source.TrimEnd('\') -Leaf
    if ($boolFolder) {
        $arrFile = @(Get-ChildItem -LiteralPath $Source -File -Recurse -Force)
        $strBase = (Resolve-Path -LiteralPath $Source).ProviderPath.TrimEnd('\')
    } else {
        $arrFile = @(Get-Item -LiteralPath $Source)
    }
    $longTotal = [long]0
    foreach ($objFile in $arrFile) { $longTotal += $objFile.Length }
    $intIndex = 0
    foreach ($strName in @($ComputerName)) {
        $intIndex++
        $strKey = $strName.ToLowerInvariant()
        if (Test-ClientHealthLocalName -Name $strName) {
            $hashOut.Path[$strKey] = $Source
            continue
        }
        if (Test-ClientHealthCancel -State $State) { $hashOut.Failed[$strKey] = 'Cancelled.'; continue }
        $strDrive = ('ChSrc{0}' -f $intIndex)
        $objShare = $null
        try {
            Write-ClientHealthStep -State $State -Text ('Connecting to {0}.' -f $strName)
            $hashWin = @{ ComputerName = $strName; ScriptBlock = { $env:windir }; SessionOption = (New-ClientHealthSessionOption); ErrorAction = 'Stop' }
            if ($null -ne $Credential) { $hashWin['Credential'] = $Credential }
            $strWindir = [string](Invoke-Command @hashWin)
            $objShare = Connect-ClientHealthAdminShare -ComputerName $strName -Credential $Credential -DriveName $strDrive
            # A copy of an earlier run is removed first.
            foreach ($objOld in @(Get-ChildItem -LiteralPath $objShare.Root -Force -ErrorAction SilentlyContinue | Where-Object -FilterScript { $_.PSIsContainer -and ($_.Name -like 'ClientHealthSource-*') })) {
                Remove-Item -LiteralPath $objOld.FullName -Recurse -Force -ErrorAction SilentlyContinue
            }
            $strFolder = Join-Path -Path $objShare.Root -ChildPath $FolderName
            # The name goes to the list of the window before the folder is made, so a close in the middle of the copy still finds it.
            if (($null -ne $State) -and $State.ContainsKey('SourceCopied')) { [void]$State['SourceCopied'].Add($strKey) }
            [void](New-Item -Path $strFolder -ItemType Directory -ErrorAction Stop)
            $hashOut.Copied += $strKey
            $longDone = [long]0
            $strLabel = 'Copying {0} to {1}' -f $strLeaf, $strName
            if ($boolFolder) {
                $strTargetRoot = Join-Path -Path $strFolder -ChildPath $strLeaf
                foreach ($objFile in $arrFile) {
                    $strRelative = $objFile.FullName.Substring($strBase.Length).TrimStart('\')
                    $strTo = Join-Path -Path $strTargetRoot -ChildPath $strRelative
                    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($strTo))
                    Copy-ClientHealthFileStep -From $objFile.FullName -To $strTo -Label $strLabel -State $State -DoneBefore $longDone -Total $longTotal
                    $longDone += $objFile.Length
                }
                $hashOut.Path[$strKey] = ('{0}\{1}\{2}' -f $strWindir.TrimEnd('\'), $FolderName, $strLeaf)
            } else {
                Copy-ClientHealthFileStep -From $arrFile[0].FullName -To (Join-Path -Path $strFolder -ChildPath $strLeaf) -Label $strLabel -State $State -DoneBefore 0 -Total $longTotal
                $hashOut.Path[$strKey] = ('{0}\{1}\{2}' -f $strWindir.TrimEnd('\'), $FolderName, $strLeaf)
            }
            Write-ClientHealthStep -State $State -Text ('Copied {0} to {1}.' -f $strLeaf, $strName)
        } catch {
            $hashOut.Failed[$strKey] = $_.Exception.Message
            Write-Warning -Message ('The source was not copied to {0}: {1}' -f $strName, $_.Exception.Message)
        } finally {
            if (($null -ne $objShare) -and $objShare.Drive) { Remove-PSDrive -Name $objShare.Drive -Scope Global -ErrorAction SilentlyContinue }
        }
    }
    return $hashOut
}

function Remove-ClientHealthSource {
    <#
    .SYNOPSIS
        Removes the copy of the repair source from each target.

    .DESCRIPTION
        Removes the folders ClientHealthSource-* below the Windows folder. Returns the names that kept a copy, in a hashtable
        with the reason.
    #>
    param(
        [string[]]$ComputerName = @(),
        [System.Management.Automation.PSCredential]$Credential,
        [hashtable]$State
    )
    $hashLeft = @{}
    $intIndex = 0
    foreach ($strName in @($ComputerName)) {
        $intIndex++
        if (Test-ClientHealthLocalName -Name $strName) { continue }
        $objShare = $null
        try {
            Write-ClientHealthStep -State $State -Text ('Removing the copy of the source from {0}.' -f $strName)
            $objShare = Connect-ClientHealthAdminShare -ComputerName $strName -Credential $Credential -DriveName ('ChSrcRm{0}' -f $intIndex)
            # A share that cannot be read is a failure, not an empty share: the copy can still be there.
            if (-not (Test-Path -LiteralPath $objShare.Root)) { throw ('The share {0} cannot be read.' -f $objShare.Root) }
            foreach ($objOld in @(Get-ChildItem -LiteralPath $objShare.Root -Force -ErrorAction Stop | Where-Object -FilterScript { $_.PSIsContainer -and ($_.Name -like 'ClientHealthSource-*') })) {
                Remove-Item -LiteralPath $objOld.FullName -Recurse -Force -ErrorAction Stop
            }
        } catch {
            $hashLeft[$strName.ToLowerInvariant()] = $_.Exception.Message
            Write-Warning -Message ('The copy of the source was not removed from {0}: {1}' -f $strName, $_.Exception.Message)
        } finally {
            if (($null -ne $objShare) -and $objShare.Drive) { Remove-PSDrive -Name $objShare.Drive -Scope Global -ErrorAction SilentlyContinue }
        }
    }
    return $hashLeft
}

function Test-ClientHealthSourceImage {
    <#
    .SYNOPSIS
        Reads the repair source on this computer and compares it with the build and the edition of a target.

    .DESCRIPTION
        The dry run of a source that the app would copy reads the source here, because a dry run copies nothing. An ISO file is
        mounted for the read and dismounted at once. A WIM or ESD file, or a folder with sources\install.wim or install.esd, must hold
        an image of the edition of the target. The warning says that the build of that image is not the build of the target. Any
        other folder is used as it is and is not read. An image that this computer cannot read gives a warning, not a failure: a
        read of an image needs administrator rights, and the repair on the target does not need them on this computer.
        Returns Ok, Message (the reason when not Ok) and Warning.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][int]$Build,
        [Parameter(Mandatory = $true)][string]$Edition
    )
    $objOut = [pscustomobject][ordered]@{ Ok = $false; Message = ''; Warning = '' }
    if (-not (Test-Path -LiteralPath $Source)) {
        $objOut.Message = ('The source {0} was not found on {1}.' -f $Source, $env:COMPUTERNAME)
        return $objOut
    }
    $strMounted = ''
    try {
        $strPath = $Source
        if ($strPath -match '\.iso$') {
            # An ISO file that is mounted already stays mounted: only a mount of this function is removed.
            $boolWasMounted = [bool](Get-DiskImage -ImagePath $strPath -ErrorAction Stop).Attached
            $objDisk = Mount-DiskImage -ImagePath $strPath -PassThru -ErrorAction Stop
            if (-not $boolWasMounted) { $strMounted = $strPath }
            $strPath = ('{0}:\' -f ($objDisk | Get-Volume).DriveLetter)
        }
        if (Test-Path -LiteralPath $strPath -PathType Container) {
            foreach ($strName in @('sources\install.wim', 'sources\install.esd')) {
                $strCandidate = Join-Path -Path $strPath -ChildPath $strName
                if (Test-Path -LiteralPath $strCandidate -PathType Leaf) {
                    $strPath = $strCandidate
                    break
                }
            }
        }
        $objOut.Ok = $true
        if ($strPath -notmatch '\.(wim|esd)$') {
            return $objOut
        }
        $boolEdition = $false
        foreach ($objImage in @(Get-WindowsImage -ImagePath $strPath -ErrorAction Stop)) {
            $objDetail = Get-WindowsImage -ImagePath $strPath -Index $objImage.ImageIndex -ErrorAction Stop
            if ($objDetail.EditionId -ne $Edition) {
                continue
            }
            $boolEdition = $true
            if ($objDetail.Version -notmatch ('^\d+\.\d+\.{0}(\.|$)' -f $Build)) {
                $objOut.Warning = ('The image build {0} is not the build of this Windows ({1}). DISM can return 0x800f081f.' -f $objDetail.Version, $Build)
            }
            break
        }
        if (-not $boolEdition) {
            $objOut.Ok = $false
            $objOut.Message = ('No image in {0} has the edition {1}.' -f $strPath, $Edition)
        }
    } catch {
        Write-Warning -Message ('The source {0} was not read on this computer: {1}' -f $Source, $_.Exception.Message)
        $objOut.Ok = $true
        $objOut.Message = ''
        $objOut.Warning = 'The image was not read on this computer, so its build was not compared. The log file has the reason.'
    } finally {
        if (-not [string]::IsNullOrEmpty($strMounted)) {
            Dismount-DiskImage -ImagePath $strMounted -ErrorAction SilentlyContinue | Out-Null
        }
    }
    return $objOut
}

function Test-ClientHealthCopiedSource {
    <#
    .SYNOPSIS
        The check of a repair source that the app copies to the targets, for a dry run that copies nothing.

    .DESCRIPTION
        Reads the build and the edition of each target, and reads the source on this computer once for each build and edition
        (Test-ClientHealthSourceImage). A target that did not answer, or whose edition has no image in the source, gets a NotRun row.
        Returns Pass (the rows that go on to the dry run), Failed (the NotRun rows) and Warning (the name of the computer in lower
        case and the text of the warning).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Row,
        [object]$Check,
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32
    )
    $listPass = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $listFailed = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $hashWarning = @{}
    $arrName = @($Row | ForEach-Object -Process { [string]$_.ComputerName } | Select-Object -Unique)
    $hashFact = @{}
    $hashError = @{}
    if ($arrName.Count -gt 0) {
        $sbFact = {
            [pscustomobject]@{
                Build = [int][Environment]::OSVersion.Version.Build
                Edition = [string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'EditionID').EditionID
            }
        }
        $objRun = Invoke-ClientHealthBlock -ScriptBlock $sbFact -Settings @{} -ComputerName $arrName -Credential $Credential -ThrottleLimit $ThrottleLimit
        foreach ($objAnswer in @($objRun.Answer)) {
            $hashFact[([string]$objAnswer.PSComputerName).ToLowerInvariant()] = $objAnswer
        }
        $hashError = $objRun.Error
    }
    $hashImage = @{}
    foreach ($objRow in @($Row)) {
        $strKey = ([string]$objRow.ComputerName).ToLowerInvariant()
        $strMessage = ''
        $strReason = ''
        if (-not $hashFact.ContainsKey($strKey)) {
            $strMessage = 'The source was not read, because the computer did not answer. The log file has the reason.'
            if ($hashError.ContainsKey($strKey)) {
                $strReason = [string]$hashError[$strKey]
            }
        } else {
            $strImageKey = ('{0}|{1}' -f $hashFact[$strKey].Build, $hashFact[$strKey].Edition)
            if (-not $hashImage.ContainsKey($strImageKey)) {
                $hashImage[$strImageKey] = Test-ClientHealthSourceImage -Source $Source -Build ([int]$hashFact[$strKey].Build) -Edition ([string]$hashFact[$strKey].Edition)
            }
            $objImage = $hashImage[$strImageKey]
            if (-not $objImage.Ok) {
                $strMessage = $objImage.Message
            } elseif (-not [string]::IsNullOrEmpty($objImage.Warning)) {
                $hashWarning[$strKey] = $objImage.Warning
            }
        }
        if ($strMessage) {
            $listFailed.Add((New-ClientHealthResult -ComputerName $objRow.ComputerName -Check $Check -Mode 'WhatIf' -Status 'NotRun' -ExitCode 3 -Finding $strMessage -Reason $strReason))
        } else {
            $listPass.Add($objRow)
        }
    }
    return @{ Pass = $listPass.ToArray(); Failed = $listFailed.ToArray(); Warning = $hashWarning }
}

function Invoke-ClientHealthBlock {
    # Runs one script block of a check on the targets, or on this computer. Returns the answers, each with
    # PSComputerName, and the error text of each target (lower case name) that stopped.
    param(
        [scriptblock]$ScriptBlock,
        [hashtable]$Settings,
        [string[]]$ComputerName,
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32
    )
    $listAnswer = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $hashError = @{}
    if (@($ComputerName | Where-Object -FilterScript { $_ }).Count -eq 0) {
        try {
            $objAnswer = & $ScriptBlock $Settings | Select-Object -Last 1
            if ($null -ne $objAnswer) {
                $objAnswer | Add-Member -NotePropertyName 'PSComputerName' -NotePropertyValue $env:COMPUTERNAME -Force
                $listAnswer.Add($objAnswer)
            }
        } catch {
            $hashError[$env:COMPUTERNAME.ToLowerInvariant()] = $_.Exception.Message
        }
    } else {
        $hashInvoke = @{
            ComputerName = $ComputerName
            ScriptBlock = $ScriptBlock
            ArgumentList = @(, $Settings)
            ThrottleLimit = $ThrottleLimit
            SessionOption = (New-ClientHealthSessionOption)
            ErrorAction = 'SilentlyContinue'
            ErrorVariable = 'arrRunError'
        }
        if ($null -ne $Credential) {
            $hashInvoke['Credential'] = $Credential
        }
        $arrRunError = @()
        foreach ($objAnswer in @(Invoke-Command @hashInvoke)) {
            $listAnswer.Add($objAnswer)
        }
        foreach ($objError in @($arrRunError)) {
            $strTarget = [string]$objError.TargetObject
            if (($null -ne $objError.PSObject.Properties['OriginInfo']) -and ($null -ne $objError.OriginInfo)) {
                $strTarget = [string]$objError.OriginInfo.PSComputerName
            }
            if (-not [string]::IsNullOrEmpty($strTarget)) {
                $hashError[$strTarget.ToLowerInvariant()] = $objError.Exception.Message
            }
        }
    }
    [pscustomobject]@{ Answer = $listAnswer.ToArray(); Error = $hashError }
}

function Invoke-ClientHealthCheckRun {
    <#
    .SYNOPSIS
        Runs one check (scan, WhatIf or repair) on a set of computers. Returns result rows.
    .DESCRIPTION
        Runs the script or the script block of the check on each computer and returns one result row for each computer.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [object]$Check,
        [string[]]$ComputerName = @(),
        [ValidateSet('Check', 'Repair', 'WhatIf')]
        [string]$Mode = 'Check',
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32,
        [hashtable]$CheckParameter,
        [hashtable]$Site,
        [hashtable]$State
    )
    $boolLocal = ($ComputerName.Count -eq 0)
    $arrTarget = @($ComputerName)
    if ($boolLocal) {
        $arrTarget = @($env:COMPUTERNAME)
    }

    if (-not $Check.Available) {
        foreach ($strName in $arrTarget) {
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'NotRun' -ExitCode 3 -Finding $Check.UnavailableReason -Local $boolLocal
        }
        return
    }
    if (($Mode -ne 'Check') -and -not $Check.CanRepair) {
        foreach ($strName in $arrTarget) {
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'NotRun' -ExitCode 3 -Finding 'This check has no automatic repair.' -Local $boolLocal
        }
        return
    }

    if (($Check.Kind -eq 'Script') -and (-not $boolLocal) -and (-not $Check.RemoteCapable)) {
        foreach ($strName in $arrTarget) {
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'NotRun' -ExitCode 3 `
                -Finding 'This script has no -ComputerName parameter. It runs only on this computer.' -Local $boolLocal
        }
        return
    }

    if ($Check.Kind -eq 'Script') {
        if ($Mode -eq 'Check') {
            $hashParam = Merge-ClientHealthParameter -Base $Check.CheckParameters -Override $CheckParameter -CheckId $Check.Id
        } else {
            $hashParam = Merge-ClientHealthParameter -Base $Check.RepairParameters -Override $CheckParameter -CheckId $Check.Id
            if ($Mode -eq 'WhatIf') {
                if ($Check.SupportsWhatIf) {
                    $hashParam['WhatIf'] = $true
                } else {
                    # No -WhatIf on this script: a dry run is the check run.
                    $hashParam = Merge-ClientHealthParameter -Base $Check.CheckParameters -Override $CheckParameter -CheckId $Check.Id
                }
            }
        }
        if (-not $boolLocal) {
            $hashParam['ComputerName'] = $arrTarget
            $hashParam['ThrottleLimit'] = $ThrottleLimit
            if ($null -ne $Credential) {
                $hashParam['Credential'] = $Credential
            }
        }
        $arrOutput = @()
        $strStopReason = ''
        try {
            # The check script is not written for the strict mode of this module.
            $arrOutput = @(& { Set-StrictMode -Off; & $Check.Script @hashParam } 2>$null | Where-Object -FilterScript {
                    ($null -ne $_) -and ($null -ne $_.PSObject.Properties['ComputerName']) -and ($null -ne $_.PSObject.Properties['ExitCode'])
                })
        } catch {
            $strStopReason = $_.Exception.Message
        }
        foreach ($strName in $arrTarget) {
            $objRow = $null
            if ($boolLocal) {
                $objRow = $arrOutput | Select-Object -First 1
            } else {
                $objRow = $arrOutput | Where-Object -FilterScript { [string]$_.ComputerName -eq $strName } | Select-Object -First 1
            }
            if ($null -eq $objRow) {
                $strMessage = 'The script returned no result for this computer.'
                if (-not [string]::IsNullOrEmpty($strStopReason)) {
                    $strMessage = 'The script stopped. The log file has the reason.'
                }
                New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'Error' -ExitCode 2 -Finding $strMessage -Local $boolLocal -Reason $strStopReason
                continue
            }
            $intCode = [int]$objRow.ExitCode
            $strScriptStatus = [string](Get-ClientHealthValue -InputObject $objRow -Name 'Status')
            $strStatus = ConvertTo-ClientHealthStatus -ExitCode $intCode -Mode $Mode -ScriptStatus $strScriptStatus -DetectsProblems $Check.DetectsProblems
            $strLog = [string](Get-ClientHealthValue -InputObject $objRow -Name 'LogPath')
            $objShown = Get-ClientHealthShownText -Status $strStatus -Message ([string](Get-ClientHealthValue -InputObject $objRow -Name 'Message')) -ErrorText ([string](Get-ClientHealthValue -InputObject $objRow -Name 'ErrorText'))
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status $strStatus -ExitCode $intCode `
                -Finding $objShown.Finding -Reason $objShown.Reason -ScriptStatus $strScriptStatus -LogPath $strLog -Detail $objRow -Local $boolLocal
        }
        return
    }

    # ScriptBlock kind.
    $hashSettings = Merge-ClientHealthParameter -Base $Check.Settings -Override $CheckParameter -CheckId $Check.Id
    # An expected value of the site fills a setting that is empty.
    if ($null -ne $Site) {
        foreach ($strKey in @($hashSettings.Keys)) {
            if ((-not [string]$hashSettings[$strKey]) -and $Site.ContainsKey($strKey)) {
                $hashSettings[$strKey] = $Site[$strKey]
            }
        }
    }
    $hashSettings['WhatIf'] = ($Mode -eq 'WhatIf')
    $sbQuery = {
        param([string]$Query)
        Invoke-ClientHealthSiteQuery -SmsProvider $hashSettings['SmsProvider'] -SiteCode $hashSettings['SiteCode'] -Query $Query -Credential $Credential
    }
    # The identity that another computer has now, so that a Compare can confirm what the site says about it.
    $sbProbe = {
        param([string]$Name)
        $hashProbe = @{ ComputerName = $Name; SessionOption = (New-ClientHealthSessionOption); ErrorAction = 'Stop' }
        if ($null -ne $Credential) {
            $hashProbe['Credential'] = $Credential
        }
        Invoke-Command @hashProbe -ScriptBlock {
            [pscustomobject]@{ Name = $env:COMPUTERNAME; ClientId = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'CCM_Client' -ErrorAction Stop).ClientId }
        }
    }

    $arrRun = @()
    if (-not $boolLocal) { $arrRun = @($arrTarget) }
    if (($Mode -ne 'Check') -and $Check.Retest) {
        # The scan row can be old, and another repair of this run can have changed the computer. Test again now.
        $objTest = Invoke-ClientHealthBlock -ScriptBlock $Check.Test -Settings $hashSettings -ComputerName $arrRun -Credential $Credential -ThrottleLimit $ThrottleLimit
        $listFault = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($strName in $arrTarget) {
            $objAnswer = $objTest.Answer | Where-Object -FilterScript { [string](Get-ClientHealthValue -InputObject $_ -Name 'PSComputerName') -eq $strName } | Select-Object -Last 1
            if (($null -ne $objAnswer) -and ($Check.Compare -is [scriptblock])) {
                $objAnswer = & $Check.Compare $objAnswer $hashSettings $sbQuery $sbProbe | Select-Object -Last 1
            }
            if ($null -eq $objAnswer) {
                $strReason = ''
                if ($objTest.Error.ContainsKey($strName.ToLowerInvariant())) { $strReason = $objTest.Error[$strName.ToLowerInvariant()] }
                New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'Error' -ExitCode 2 -Finding 'Not repaired: the test before the repair returned no result.' -Local $boolLocal -Reason $strReason
                continue
            }
            $strStatus = [string](Get-ClientHealthValue -InputObject $objAnswer -Name 'Status')
            if (($strStatus -eq 'Issue') -and [bool](Get-ClientHealthValue -InputObject $objAnswer -Name 'CanRepair')) {
                $listFault.Add($strName)
                continue
            }
            if ([string]::IsNullOrEmpty($strStatus) -or -not $script:ExitCodeFromStatus.ContainsKey($strStatus)) { $strStatus = 'Error' }
            $objShown = Get-ClientHealthShownText -Status $strStatus -Message ('Not repaired: {0}' -f (Get-ClientHealthValue -InputObject $objAnswer -Name 'Message')) -ErrorText ([string](Get-ClientHealthValue -InputObject $objAnswer -Name 'ErrorText'))
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status $strStatus -ExitCode $script:ExitCodeFromStatus[$strStatus] `
                -Finding $objShown.Finding -Reason $objShown.Reason -ScriptStatus $strStatus -Detail $objAnswer -Local $boolLocal
        }
        if ($listFault.Count -eq 0) { return }
        $arrTarget = @($listFault.ToArray())
        if (-not $boolLocal) { $arrRun = @($arrTarget) }
    }

    if (($Mode -ne 'Check') -and $Check.StopsClient) {
        $strSetup = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\Scripts\ClientSetup.ps1') -Raw
        $sbBusy = [scriptblock]::Create("param([hashtable]`$Settings)`n$strSetup`n[pscustomobject]@{ Reason = [string](Get-ChBusyReason) }")
        $objBusy = Invoke-ClientHealthBlock -ScriptBlock $sbBusy -Settings $hashSettings -ComputerName $arrRun -Credential $Credential -ThrottleLimit $ThrottleLimit
        $listFree = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($strName in $arrTarget) {
            $objAnswer = $objBusy.Answer | Where-Object -FilterScript { [string](Get-ClientHealthValue -InputObject $_ -Name 'PSComputerName') -eq $strName } | Select-Object -Last 1
            if (($null -ne $objAnswer) -and (-not $objAnswer.Reason)) {
                $listFree.Add($strName)
                continue
            }
            $strBusy = 'it is not known whether an installation runs'
            $strReason = ''
            if ($null -ne $objAnswer) { $strBusy = $objAnswer.Reason }
            if ($objBusy.Error.ContainsKey($strName.ToLowerInvariant())) { $strReason = $objBusy.Error[$strName.ToLowerInvariant()] }
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'RepairFailed' -ExitCode $script:ExitCodeFromStatus['RepairFailed'] `
                -Finding ('Nothing was changed: {0} on the computer. Repair again when it ends.' -f $strBusy) -Local $boolLocal -Reason $strReason
        }
        if ($listFree.Count -eq 0) { return }
        $arrTarget = @($listFree.ToArray())
        if (-not $boolLocal) { $arrRun = @($arrTarget) }
    }

    $sbRun = $Check.Test
    if ($Mode -ne 'Check') {
        $sbRun = $Check.Repair
    }
    $strStage = ''
    $arrStage = @($arrRun)
    if (($Mode -ne 'Check') -and $Check.Stage -and [string]$hashSettings[$Check.Stage]) {
        $strFolderName = 'ClientHealthSetup-{0}' -f [guid]::NewGuid().ToString('N')
        $hashSettings['StagedInstallSource'] = '%windir%\{0}' -f $strFolderName
        if ($Mode -eq 'Repair') {
            $strStage = $strFolderName
            $hashFailed = Copy-ClientHealthSetup -Source ([string]$hashSettings[$Check.Stage]) -FolderName $strStage -ComputerName $arrStage `
                -Credential $Credential -SetupFileOnly:([bool][string]$hashSettings['ManagementPoint']) -State $State
            # A computer with a part of the files gets no repair.
            foreach ($strName in @($arrTarget | Where-Object -FilterScript { $hashFailed.ContainsKey($_.ToLowerInvariant()) })) {
                New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'RepairFailed' -ExitCode $script:ExitCodeFromStatus['RepairFailed'] `
                    -Finding 'The install source was not copied to the computer. The log file has the reason.' -Local $boolLocal -Reason $hashFailed[$strName.ToLowerInvariant()]
            }
            $arrTarget = @($arrTarget | Where-Object -FilterScript { -not $hashFailed.ContainsKey($_.ToLowerInvariant()) })
            if (-not $boolLocal) { $arrRun = @($arrTarget) }
            if ($arrTarget.Count -eq 0) {
                Remove-ClientHealthSetup -FolderName $strStage -ComputerName $arrStage -Credential $Credential
                return
            }
        }
    }
    try {
        $objRun = Invoke-ClientHealthBlock -ScriptBlock $sbRun -Settings $hashSettings -ComputerName $arrRun -Credential $Credential -ThrottleLimit $ThrottleLimit
    } finally {
        # The copied install source is removed also when the run stops with an error.
        if ($strStage) {
            Remove-ClientHealthSetup -FolderName $strStage -ComputerName $arrStage -Credential $Credential
        }
    }
    $hashError = $objRun.Error
    foreach ($strName in $arrTarget) {
        $objAnswer = $objRun.Answer | Where-Object -FilterScript { [string](Get-ClientHealthValue -InputObject $_ -Name 'PSComputerName') -eq $strName } | Select-Object -Last 1
        if (($null -ne $objAnswer) -and ($Mode -eq 'Check') -and ($Check.Compare -is [scriptblock])) {
            $objAnswer = & $Check.Compare $objAnswer $hashSettings $sbQuery $sbProbe | Select-Object -Last 1
        }
        if ($null -eq $objAnswer) {
            $strMessage = 'The check returned no result.'
            $strStopReason = ''
            if ($hashError.ContainsKey($strName.ToLowerInvariant())) {
                $strMessage = 'The check stopped. The log file has the reason.'
                $strStopReason = $hashError[$strName.ToLowerInvariant()]
            }
            New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status 'Error' -ExitCode 2 -Finding $strMessage -Local $boolLocal -Reason $strStopReason
            continue
        }
        $strStatus = [string](Get-ClientHealthValue -InputObject $objAnswer -Name 'Status')
        if ([string]::IsNullOrEmpty($strStatus) -or -not $script:ExitCodeFromStatus.ContainsKey($strStatus)) {
            $strStatus = 'Error'
        }
        if (($Mode -eq 'Check') -and ($strStatus -eq 'Issue') -and -not $Check.DetectsProblems) {
            $strStatus = 'Available'
        }
        $objShown = Get-ClientHealthShownText -Status $strStatus -Message ([string](Get-ClientHealthValue -InputObject $objAnswer -Name 'Message')) -ErrorText ([string](Get-ClientHealthValue -InputObject $objAnswer -Name 'ErrorText'))
        New-ClientHealthResult -ComputerName $strName -Check $Check -Mode $Mode -Status $strStatus -ExitCode $script:ExitCodeFromStatus[$strStatus] `
            -Finding $objShown.Finding -Reason $objShown.Reason -ScriptStatus ([string](Get-ClientHealthValue -InputObject $objAnswer -Name 'Status')) -Detail $objAnswer -Local $boolLocal
    }
}

function Invoke-ClientHealthScan {
    <#
    .SYNOPSIS
        Runs the checks in check mode (no change) on the targets and returns one row for
        each computer and check.

    .DESCRIPTION
        With targets, the scan first opens one WinRM run on all targets at the same time.
        A computer that does not answer gets one Unreachable row (check "Connection") and
        no other check runs on it. Then each check runs on the computers that answered. A
        Script check fans out itself with -ThrottleLimit; a ScriptBlock check fans out
        with Invoke-Command.

        With no targets, the checks run on this computer. This is the form for a
        ConfigMgr script or package under SYSTEM.

    .PARAMETER State
        A synchronized hashtable from the window. The scan writes Step and Log to it and
        stops before the next check when Cancel is true.
    #>
    [CmdletBinding()]
    param(
        [string[]]$ComputerName,
        [object[]]$Check,
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32,
        [hashtable]$CheckParameter,
        [hashtable]$Site,
        [hashtable]$State
    )
    if (($null -eq $Check) -or ($Check.Count -eq 0)) {
        $Check = @(Get-ClientHealthCheck)
    }
    $hashSite = Get-ClientHealthSiteValue -Site $Site -Credential $Credential
    $arrTarget = @($ComputerName | Where-Object -FilterScript { -not [string]::IsNullOrWhiteSpace($_) })
    $boolLocal = ($arrTarget.Count -eq 0)
    # A list with only this computer runs locally, so it works under SYSTEM with no WinRM.
    if ((-not $boolLocal) -and ($arrTarget.Count -eq 1) -and (Test-ClientHealthLocalName -Name $arrTarget[0]) -and ($null -eq $Credential)) {
        $arrTarget = @()
        $boolLocal = $true
    }

    $arrReady = @()
    if (-not $boolLocal) {
        if ($null -ne $Credential) {
            # A refused logon counts for the lockout of the account. A computer that refused this credential earlier is not
            # tried again, and the credential goes to one computer before it goes to all of them.
            $arrNext = @()
            foreach ($strTarget in $arrTarget) {
                $strEarlier = Get-ClientHealthRefusedText -ComputerName $strTarget -Credential $Credential
                if ($strEarlier) {
                    New-ClientHealthResult -ComputerName $strTarget -CheckId 'Connection' -CheckName 'Connection' -Status 'NotRun' -ExitCode 3 `
                        -Finding 'Not tried: this computer refused the alternate credential earlier. Set the credential again to try again.' -Reason $strEarlier
                } else {
                    $arrNext += $strTarget
                }
            }
            $arrTarget = @($arrNext)
            if ($arrTarget.Count -eq 0) {
                Write-ClientHealthStep -State $State -Text 'Every computer refused the alternate credential earlier. Nothing was tried.'
                return
            }
            if ($arrTarget.Count -gt 1) {
                Write-ClientHealthStep -State $State -Text 'Testing the alternate credential on one computer first.'
                $objGate = Test-ClientHealthCredential -ComputerName $arrTarget -Credential $Credential
                if ($objGate.Status -eq 'Refused') {
                    foreach ($strTarget in $arrTarget) {
                        if ($strTarget -eq $objGate.ComputerName) {
                            New-ClientHealthResult -ComputerName $strTarget -CheckId 'Connection' -CheckName 'Connection' -Status 'Error' -ExitCode 2 `
                                -Finding 'This computer refused the alternate credential. The scan stopped, so that the account does not lock. The log file has the reason.' -Reason $objGate.Reason
                        } else {
                            New-ClientHealthResult -ComputerName $strTarget -CheckId 'Connection' -CheckName 'Connection' -Status 'NotRun' -ExitCode 3 `
                                -Finding ('Not tried: {0} refused the alternate credential. Check the account, then scan again.' -f $objGate.ComputerName)
                        }
                    }
                    Write-ClientHealthStep -State $State -Text ('{0} refused the alternate credential. The scan stopped before it tried the other computers.' -f $objGate.ComputerName)
                    return
                }
            }
        }
        Write-ClientHealthStep -State $State -Text ('Connection test on {0}.' -f (Get-ClientHealthCountText -Count $arrTarget.Count -Noun 'computer'))
        foreach ($objConnection in @(Test-ClientHealthConnection -ComputerName $arrTarget -Credential $Credential -ThrottleLimit $ThrottleLimit)) {
            if ($objConnection.Reachable) {
                $arrReady += $objConnection.ComputerName
                if (-not $objConnection.IsAdmin) {
                    New-ClientHealthResult -ComputerName $objConnection.ComputerName -CheckId 'Connection' -CheckName 'Connection' -Status 'Issue' -ExitCode 1 `
                        -Finding 'The account is not an administrator on this computer. Most checks return NotRun.' -Detail $objConnection
                }
            } else {
                if (($null -ne $Credential) -and (Test-ClientHealthLogonFailureText -Text ([string]$objConnection.Reason))) {
                    Register-ClientHealthRefusal -ComputerName $objConnection.ComputerName -Credential $Credential -Text ([string]$objConnection.Reason)
                }
                New-ClientHealthResult -ComputerName $objConnection.ComputerName -CheckId 'Connection' -CheckName 'Connection' -Status 'Unreachable' -ExitCode 4 `
                    -Finding $objConnection.Message -Detail $objConnection -Reason ([string]$objConnection.Reason)
            }
        }
        Write-ClientHealthStep -State $State -Text ('{0} of {1} answered.' -f $arrReady.Count, (Get-ClientHealthCountText -Count $arrTarget.Count -Noun 'computer'))
        if ($arrReady.Count -eq 0) {
            return
        }
    }

    $intIndex = 0
    foreach ($objCheck in $Check) {
        $intIndex++
        if (Test-ClientHealthCancel -State $State) {
            Write-ClientHealthStep -State $State -Text 'Cancelled. The checks that did not run have no rows.'
            return
        }
        Write-ClientHealthStep -State $State -Text ('Check {0} of {1}: {2}' -f $intIndex, $Check.Count, $objCheck.Name)
        Write-Progress -Activity 'Client Health Scan' -Status $objCheck.Name -PercentComplete ([int](100 * ($intIndex - 1) / $Check.Count))
        Invoke-ClientHealthCheckRun -Check $objCheck -ComputerName $arrReady -Mode 'Check' -Credential $Credential -ThrottleLimit $ThrottleLimit -CheckParameter $CheckParameter -Site $hashSite -State $State
    }
    Write-Progress -Activity 'Client Health Scan' -Completed
    Write-ClientHealthStep -State $State -Text 'Scan complete.'
}

function Invoke-ClientHealthRepair {
    <#
    .SYNOPSIS
        Runs the repair of each selected row. Rows that cannot be repaired are skipped.

    .DESCRIPTION
        Groups the rows by check, then runs each check's repair once on all of its
        computers. Returns new rows with Mode Repair, or Mode WhatIf with -WhatIf (the
        scripts then report what they would change).
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Result,
        [object[]]$Check,
        [System.Management.Automation.PSCredential]$Credential,
        [int]$ThrottleLimit = 32,
        [hashtable]$CheckParameter,
        [hashtable]$Site,
        [hashtable]$State
    )
    if (($null -eq $Check) -or ($Check.Count -eq 0)) {
        $Check = @(Get-ClientHealthCheck -Id 'All')
    }
    $arrRepair = @($Result | Where-Object -FilterScript { ($null -ne $_) -and $_.CanRepair })
    if ($arrRepair.Count -eq 0) {
        Write-ClientHealthStep -State $State -Text 'No selected row has an automatic repair.'
        return
    }
    $boolWhatIf = [bool]$WhatIfPreference
    $hashSite = Get-ClientHealthSiteValue -Site $Site -Credential $Credential
    $strMode = 'Repair'
    if ($boolWhatIf) {
        $strMode = 'WhatIf'
    }
    foreach ($objGroup in @($arrRepair | Group-Object -Property 'CheckId')) {
        if (Test-ClientHealthCancel -State $State) {
            Write-ClientHealthStep -State $State -Text 'Cancelled. The repairs that did not start have no rows.'
            return
        }
        $objCheck = $Check | Where-Object -FilterScript { $_.Id -eq $objGroup.Name } | Select-Object -First 1
        if ($null -eq $objCheck) {
            Write-Warning -Message ('The check {0} is not loaded. Its rows are skipped.' -f $objGroup.Name)
            continue
        }
        $arrRows = @($objGroup.Group)
        $boolLocal = (@($arrRows | Where-Object -FilterScript { $_.Local }).Count -gt 0)
        $arrName = @()
        if (-not $boolLocal) {
            $arrName = @($arrRows | ForEach-Object -Process { $_.ComputerName } | Select-Object -Unique)
        }
        $strTargetText = 'this computer'
        if (-not $boolLocal) {
            $strTargetText = ('{0}: {1}' -f (Get-ClientHealthCountText -Count $arrName.Count -Noun 'computer'), ($arrName -join ', '))
        }
        $strAction = $objCheck.RepairDescription
        if ($boolWhatIf -or $PSCmdlet.ShouldProcess($strTargetText, ('{0}: {1}' -f $objCheck.Name, $strAction))) {
            Write-ClientHealthStep -State $State -Text ('{0} on {1}' -f $objCheck.Name, $strTargetText)
            Invoke-ClientHealthCheckRun -Check $objCheck -ComputerName $arrName -Mode $strMode -Credential $Credential -ThrottleLimit $ThrottleLimit -CheckParameter $CheckParameter -Site $hashSite -State $State
        }
    }
    Write-ClientHealthStep -State $State -Text 'Repair complete.'
}

#endregion

#region Reports

function ConvertTo-ClientHealthFlatRow {
    # A row for CSV and HTML: no Detail object, Detail as compact JSON.
    param([object]$Row)
    $strDetail = ''
    if ($null -ne $Row.Detail) {
        try {
            $strDetail = ($Row.Detail | Select-Object -Property * -ExcludeProperty 'PSComputerName', 'RunspaceId', 'PSShowComputerName' | ConvertTo-Json -Depth 4 -Compress)
        } catch {
            $strDetail = ''
        }
    }
    [pscustomobject][ordered]@{
        ComputerName = $Row.ComputerName
        CheckId = $Row.CheckId
        Check = $Row.Check
        Status = $Row.Status
        Finding = $Row.Finding
        ProposedFix = $Row.ProposedFix
        CanRepair = $Row.CanRepair
        Mode = $Row.Mode
        ExitCode = $Row.ExitCode
        ScriptStatus = $Row.ScriptStatus
        LogPath = $Row.LogPath
        Time = ([datetime]$Row.Time).ToString('yyyy-MM-dd HH:mm:ss')
        Detail = $strDetail
        Reason = [string]$Row.Reason
    }
}

function Export-ClientHealthReport {
    <#
    .SYNOPSIS
        Writes the rows to CSV, HTML or JSON files.

    .PARAMETER Path
        A folder, or a file path. With a folder, the file names are
        ClientHealth-<yyyyMMdd-HHmmss>.<ext>. With a file path, its extension is replaced
        for each format.

    .OUTPUTS
        The paths of the written files.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Result,
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [ValidateSet('Csv', 'Html', 'Json')]
        [string[]]$Format = @('Csv', 'Html'),
        [string]$Title = 'Client Health Report',
        [object[]]$Check
    )
    # The report is written also in a -WhatIf run: it records what the run found.
    $WhatIfPreference = $false
    $arrRow = @($Result | Where-Object -FilterScript { $null -ne $_ })
    $strBase = $Path
    if ((Test-Path -LiteralPath $Path -PathType Container) -or [string]::IsNullOrEmpty([System.IO.Path]::GetExtension($Path))) {
        if (-not (Test-Path -LiteralPath $Path)) {
            [void](New-Item -Path $Path -ItemType Directory -Force)
        }
        $strBase = Join-Path -Path $Path -ChildPath ('ClientHealth-{0}' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
    } else {
        $strFolder = Split-Path -Path $Path -Parent
        if ((-not [string]::IsNullOrEmpty($strFolder)) -and -not (Test-Path -LiteralPath $strFolder)) {
            [void](New-Item -Path $strFolder -ItemType Directory -Force)
        }
        $strBase = [System.IO.Path]::ChangeExtension($Path, $null).TrimEnd('.')
    }
    $arrFlat = @($arrRow | ForEach-Object -Process { ConvertTo-ClientHealthFlatRow -Row $_ })
    $arrMatrix = @(ConvertTo-ClientHealthMatrix -Result $arrRow -Check $Check)

    foreach ($strFormat in $Format) {
        $strFile = ('{0}.{1}' -f $strBase, $strFormat.ToLowerInvariant())
        switch ($strFormat) {
            'Csv' {
                @($arrFlat | ConvertTo-ClientHealthCsvRow) | Export-Csv -LiteralPath $strFile -NoTypeInformation -Encoding UTF8
                if ($arrMatrix.Count -gt 0) {
                    $strMatrixFile = ('{0}-matrix.csv' -f $strBase)
                    @($arrMatrix | ConvertTo-ClientHealthCsvRow) | Export-Csv -LiteralPath $strMatrixFile -NoTypeInformation -Encoding UTF8
                    $strMatrixFile
                }
            }
            'Json' {
                ConvertTo-Json -InputObject @($arrFlat) -Depth 4 | Set-Content -LiteralPath $strFile -Encoding UTF8
            }
            'Html' {
                ConvertTo-ClientHealthHtml -Row $arrFlat -Matrix $arrMatrix -Check $Check -Title $Title | Set-Content -LiteralPath $strFile -Encoding UTF8
            }
        }
        $strFile
    }
}

function ConvertTo-ClientHealthHtml {
    # A self-contained HTML page: a summary by status and by check, then the rows.
    param(
        [object[]]$Row,
        [object[]]$Matrix,
        [object[]]$Check,
        [string]$Title
    )
    $fnEncode = { param($Text) [System.Net.WebUtility]::HtmlEncode([string]$Text) }
    $sb = New-Object -TypeName 'System.Text.StringBuilder'
    [void]$sb.AppendLine('<!DOCTYPE html>')
    [void]$sb.AppendLine('<html lang="en"><head><meta charset="utf-8">')
    [void]$sb.AppendLine(('<title>{0}</title>' -f (& $fnEncode $Title)))
    [void]$sb.AppendLine('<style>')
    [void]$sb.AppendLine('body{font-family:Segoe UI,Arial,sans-serif;font-size:14px;color:#1b1b1b;margin:24px}')
    [void]$sb.AppendLine('table{border-collapse:collapse;margin-bottom:24px}th,td{border:1px solid #8a8a8a;padding:4px 8px;text-align:left;vertical-align:top}')
    [void]$sb.AppendLine('th{background:#e6e6e6}td.msg{max-width:640px}')
    [void]$sb.AppendLine('.Healthy,.Repaired{background:#e3f4e3}.Issue,.Available,.RebootRequired{background:#fff1cc}')
    [void]$sb.AppendLine('.Error,.RepairFailed,.Unreachable{background:#fbdcdc}.NotRun{background:#ececec}')
    [void]$sb.AppendLine('</style></head><body>')
    [void]$sb.AppendLine(('<h1>{0}</h1>' -f (& $fnEncode $Title)))
    $arrComputer = @($Row | ForEach-Object -Process { $_.ComputerName } | Select-Object -Unique)
    [void]$sb.AppendLine(('<p>Created {0}. {1}, {2}.</p>' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'), (Get-ClientHealthCountText -Count $arrComputer.Count -Noun 'computer'), (Get-ClientHealthCountText -Count $Row.Count -Noun 'row')))

    if (@($Matrix).Count -gt 0) {
        # One row for each computer, one column for each check (the check files decide the columns).
        $arrColumn = @($Matrix[0].PSObject.Properties.Name | Where-Object -FilterScript { @('ComputerName', 'Worst') -notcontains $_ })
        [void]$sb.Append('<h2>By Computer</h2><table><tr><th>Computer</th><th>Worst</th>')
        foreach ($strColumn in $arrColumn) {
            $strHeader = $strColumn
            $objCheck = @($Check) | Where-Object -FilterScript { ($null -ne $_) -and ($_.Id -eq $strColumn) } | Select-Object -First 1
            if ($null -ne $objCheck) {
                $strHeader = $objCheck.Name
            }
            [void]$sb.Append(('<th>{0}</th>' -f (& $fnEncode $strHeader)))
        }
        [void]$sb.AppendLine('</tr>')
        foreach ($objLine in $Matrix) {
            [void]$sb.Append(('<tr><td>{0}</td><td class="{1}">{1}</td>' -f (& $fnEncode $objLine.ComputerName), (& $fnEncode $objLine.Worst)))
            foreach ($strColumn in $arrColumn) {
                $strValue = [string]$objLine.$strColumn
                [void]$sb.Append(('<td class="{0}">{0}</td>' -f (& $fnEncode $strValue)))
            }
            [void]$sb.AppendLine('</tr>')
        }
        [void]$sb.AppendLine('</table>')
    }

    [void]$sb.AppendLine('<h2>Summary by Status</h2><table><tr><th>Status</th><th>Rows</th></tr>')
    foreach ($objGroup in @($Row | Group-Object -Property 'Status' | Sort-Object -Property 'Count' -Descending)) {
        [void]$sb.AppendLine(('<tr class="{0}"><td>{0}</td><td>{1}</td></tr>' -f (& $fnEncode $objGroup.Name), $objGroup.Count))
    }
    [void]$sb.AppendLine('</table>')

    [void]$sb.AppendLine('<h2>Summary by Check</h2><table><tr><th>Check</th><th>Healthy</th><th>Issue</th><th>Error or Unreachable</th><th>Other</th></tr>')
    foreach ($objGroup in @($Row | Group-Object -Property 'Check')) {
        $intGood = @($objGroup.Group | Where-Object -FilterScript { @('Healthy', 'Repaired') -contains $_.Status }).Count
        $intIssue = @($objGroup.Group | Where-Object -FilterScript { @('Issue', 'Available', 'RebootRequired') -contains $_.Status }).Count
        $intBad = @($objGroup.Group | Where-Object -FilterScript { @('Error', 'RepairFailed', 'Unreachable') -contains $_.Status }).Count
        $intOther = $objGroup.Count - $intGood - $intIssue - $intBad
        [void]$sb.AppendLine(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f (& $fnEncode $objGroup.Name), $intGood, $intIssue, $intBad, $intOther))
    }
    [void]$sb.AppendLine('</table>')

    [void]$sb.AppendLine('<h2>Rows</h2><table><tr><th>Computer</th><th>Check</th><th>Status</th><th>Finding</th><th>Proposed Fix</th><th>Mode</th><th>Exit Code</th><th>Log</th></tr>')
    foreach ($objRow in @($Row | Sort-Object -Property 'ComputerName', 'Check')) {
        [void]$sb.AppendLine(('<tr class="{2}"><td>{0}</td><td>{1}</td><td>{2}</td><td class="msg">{3}</td><td class="msg">{4}</td><td>{5}</td><td>{6}</td><td>{7}</td></tr>' -f `
                    (& $fnEncode $objRow.ComputerName), (& $fnEncode $objRow.Check), (& $fnEncode $objRow.Status), (& $fnEncode $objRow.Finding),
                (& $fnEncode $objRow.ProposedFix), (& $fnEncode $objRow.Mode), (& $fnEncode $objRow.ExitCode), (& $fnEncode $objRow.LogPath)))
    }
    [void]$sb.AppendLine('</table></body></html>')
    $sb.ToString()
}

function Get-ClientHealthDefaultReportPath {
    <#
    .SYNOPSIS
        Returns the default report folder.
    .DESCRIPTION
        The folder is %windir%\Logs\WindowsRepair\ClientHealth under SYSTEM, else Documents\ClientHealth.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $objIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if ($objIdentity.IsSystem) {
        return (Join-Path -Path $env:windir -ChildPath 'Logs\WindowsRepair\ClientHealth')
    }
    return (Join-Path -Path ([Environment]::GetFolderPath('MyDocuments')) -ChildPath 'ClientHealth')
}

#endregion

function Get-ClientHealthCountText {
    <#
    .SYNOPSIS
        A count with its noun: "1 computer", "2 computers".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][string]$Noun,
        # The plural form, for a noun that does not take an 's'.
        [string]$Plural = ''
    )
    if (-not $Plural) { $Plural = $Noun + 's' }
    return ('{0} {1}' -f $Count, $(if ($Count -eq 1) { $Noun } else { $Plural }))
}

Export-ModuleMember -Function @(
    'Get-ClientHealthCheck',
    'Get-ClientHealthAdComputer',
    'Resolve-ClientHealthTarget',
    'Test-ClientHealthConnection',
    'Invoke-ClientHealthScan',
    'Invoke-ClientHealthRepair',
    'Invoke-ClientHealthCheckRun',
    'Get-ClientHealthSiteValue',
    'New-ClientHealthResult',
    'Export-ClientHealthReport',
    'ConvertTo-ClientHealthMatrix',
    'Get-ClientHealthExitCode',
    'Get-ClientHealthDefaultReportPath',
    'Get-ClientHealthNameFromFile',
    'Get-ClientHealthCountText',
    'Get-ClientHealthSourceSetting',
    'Copy-ClientHealthSource',
    'Remove-ClientHealthSource',
    'Test-ClientHealthSourceImage',
    'Test-ClientHealthCopiedSource'
)
