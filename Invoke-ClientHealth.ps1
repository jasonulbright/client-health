#Requires -Version 5.1
<#
.SYNOPSIS
    Client health scan and repair from the command line. Checks first (no change), a
    report, then repair of the rows that you select.

.DESCRIPTION
    Runs the client health checks (the Checks folder) on one or more computers in check
    mode. No check changes a computer in this mode. The output is one row for each
    computer and check: Status, Finding, ProposedFix, CanRepair, ExitCode and LogPath.
    The rows also go to CSV and HTML files.

    Targets (you can give more than one; the names are added together):
      -ComputerName      Short names, FQDNs or IP addresses.
      -ComputerListPath  A text file (one name in each line) or a CSV file with a Name,
                         ComputerName, DNSHostName or FQDN column.
      -ADGroup           An AD group. Nested groups are included.
      -SearchBase        An OU. Child OUs are included (-SearchScope OneLevel for only
                         the OU).
    With no target, the checks run on this computer. Use that form for a ConfigMgr
    script, package or task sequence step under SYSTEM.

    Repair:
      -Grid    Shows the rows in Out-GridView. Select the rows to repair and select OK.
               The tool asks again for each check before the repair starts
               (-Confirm:$false skips the question).
      -Repair  Repairs all rows that have an automatic repair, or only the checks in
               -RepairCheck. A row with Status Available (an on-demand action, for
               example the Windows Update reset) is repaired only when -RepairCheck
               names its Id. Add -WhatIf to see what the repair would do.
    Without -Grid and -Repair, the tool only checks and reports.

    A repair runs once more in check mode afterwards on the repaired computers, so the
    report shows the state after the repair.

.PARAMETER ComputerName
    Target computers. Short name, FQDN or IP address.

.PARAMETER ComputerListPath
    Text or CSV file with target computers.

.PARAMETER ADGroup
    AD group name, sAMAccountName or distinguished name. Computer members, nested groups
    included. Disabled computer accounts are left out (-IncludeDisabled to add them).

.PARAMETER SearchBase
    Distinguished name of an OU. Computers in the OU and its child OUs.

.PARAMETER SearchScope
    Subtree (default: the OU and its child OUs) or OneLevel (only the OU).

.PARAMETER Server
    Domain controller or domain for the AD search.

.PARAMETER IncludeDisabled
    Also return disabled computer accounts from the AD search.

.PARAMETER ADMethod
    Auto (default: the ActiveDirectory module when installed, else ADSI), Module or Adsi.

.PARAMETER Credential
    Alternate credential for WinRM and the AD search.

.PARAMETER PromptCredential
    Asks for an alternate credential (Get-Credential).

.PARAMETER Check
    Ids of the checks to run (wildcards allowed). 'All' adds the on-demand checks. Default:
    all checks with Default = $true. -ListChecks shows the Ids.

.PARAMETER IncludeOnDemand
    Also run the on-demand checks (for example the Windows Update reset plan).

.PARAMETER ListChecks
    Lists the checks and stops.

.PARAMETER SmsProvider
    Computer of the SMS Provider. With -SiteCode, the checks read the client version, the management point and the
    install source from the site.

.PARAMETER SiteCode
    The site code that the client must have.

.PARAMETER InstallSource
    Folder with ccmsetup.exe. Default: the Client folder of the site server.

.PARAMETER ManagementPoint
    Management point for ccmsetup.exe. Default: the management point of the site.

.PARAMETER ClientVersion
    The client version that the computers must have. Default: the client version of the site.

.PARAMETER WantedSiteCode
    The site that the clients must have. The check SiteAssignment then reports and repairs another assignment.
    -SiteCode, the site of the SMS Provider, never changes the assignment of a client.

.PARAMETER CheckParameter
    Extra script parameters for each check, keyed by check Id. Example:
    @{ UserProfile = @{ Days = 180 }; TimeSync = @{ NtpServer = 'dc01.contoso.com' } }

.PARAMETER ThrottleLimit
    Number of computers that run at the same time. Default 32.

.PARAMETER Repair
    Repairs the rows with an automatic repair after the scan.

.PARAMETER RepairCheck
    With -Repair: only repair these check Ids (wildcards allowed). An 'Available' row needs
    its exact Id.

.PARAMETER Grid
    Shows the rows in Out-GridView to select the rows to repair.

.PARAMETER Gui
    Opens the window (start-clienthealth.ps1) with the targets of this command.

.PARAMETER ReportPath
    Folder or file path for the report. Default: %windir%\Logs\WindowsRepair\ClientHealth
    under SYSTEM, else Documents\ClientHealth.

.PARAMETER ReportFormat
    Csv, Html and Json. Default Csv and Html.

.PARAMETER NoReport
    Writes no report file.

.PARAMETER PassThru
    Writes the result rows to the pipeline. Default: on when the script is not the
    top-level command of a non-interactive run. The rows are always in the report.

.EXAMPLE
    .\Invoke-ClientHealth.ps1 -ComputerName PC01, pc02.contoso.com

    Checks two computers and writes the CSV and HTML report.

.EXAMPLE
    .\Invoke-ClientHealth.ps1 -SearchBase 'OU=Workstations,DC=contoso,DC=com' -Grid

    Checks every enabled computer in the OU and its child OUs, then shows the grid to
    select the rows to repair.

.EXAMPLE
    .\Invoke-ClientHealth.ps1 -ADGroup 'Pilot Devices' -PromptCredential -Repair -RepairCheck TimeSync, RegistryPol -WhatIf

    Checks the group members with an alternate credential, then shows what the time and
    registry.pol repairs would do.

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Invoke-ClientHealth.ps1

    In a ConfigMgr package or script under SYSTEM: checks this computer and writes the
    report to %windir%\Logs\WindowsRepair\ClientHealth. The exit code is the most severe
    result.

.OUTPUTS
    ClientHealth.Result rows.

    Exit codes: 0 healthy, 1 issue found, 2 error, 3 not run, 4 unreachable, 3010 reboot
    required. With more than one row, the most severe code (2, 4, 3, 1, 3010, 0).

.NOTES
    Windows PowerShell 5.1 and PowerShell 7 on Windows.

    Version: 2026.12.26.0009
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High', DefaultParameterSetName = 'Scan')]
param(
    [Parameter(ParameterSetName = 'Scan', ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
    [Alias('Name', 'DNSHostName', 'CN')]
    [string[]]$ComputerName,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$ComputerListPath,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$ADGroup,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$SearchBase,

    [Parameter(ParameterSetName = 'Scan')]
    [ValidateSet('Subtree', 'OneLevel')]
    [string]$SearchScope = 'Subtree',

    [Parameter(ParameterSetName = 'Scan')]
    [string]$Server,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$IncludeDisabled,

    [Parameter(ParameterSetName = 'Scan')]
    [ValidateSet('Auto', 'Module', 'Adsi')]
    [string]$ADMethod = 'Auto',

    [Parameter(ParameterSetName = 'Scan')]
    [System.Management.Automation.PSCredential]
    [System.Management.Automation.Credential()]
    $Credential = [System.Management.Automation.PSCredential]::Empty,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$PromptCredential,

    [Parameter(ParameterSetName = 'Scan')]
    [string[]]$Check,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$IncludeOnDemand,

    [Parameter(ParameterSetName = 'List', Mandatory = $true)]
    [switch]$ListChecks,

    [Parameter(ParameterSetName = 'Scan')]
    [hashtable]$CheckParameter,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$SmsProvider,

    [Parameter(ParameterSetName = 'Scan')]
    [ValidatePattern('^[A-Za-z0-9]{3}$')]
    [string]$SiteCode,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$InstallSource,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$ManagementPoint,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$ClientVersion,

    [ValidatePattern('^([A-Za-z0-9]{3})?$')]
    [string]$WantedSiteCode,

    [Parameter(ParameterSetName = 'Scan')]
    [ValidateRange(1, 256)]
    [int]$ThrottleLimit = 32,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$Repair,

    [Parameter(ParameterSetName = 'Scan')]
    [string[]]$RepairCheck,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$Grid,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$Gui,

    [Parameter(ParameterSetName = 'Scan')]
    [string]$ReportPath,

    [Parameter(ParameterSetName = 'Scan')]
    [ValidateSet('Csv', 'Html', 'Json')]
    [string[]]$ReportFormat = @('Csv', 'Html'),

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$NoReport,

    [Parameter(ParameterSetName = 'Scan')]
    [switch]$PassThru
)

begin {
    $ErrorActionPreference = 'Stop'
    Import-Module -Name (Join-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Module') -ChildPath 'ClientHealth.psd1') -Force -Verbose:$false
    $listPipelineName = New-Object -TypeName 'System.Collections.Generic.List[string]'

    # powershell.exe -File passes "-Check A,B" as one text, so the lists are split here.
    foreach ($strParameter in @('Check', 'RepairCheck', 'ComputerName')) {
        if ($PSBoundParameters.ContainsKey($strParameter)) {
            $arrSplit = [string[]]@($PSBoundParameters[$strParameter] | ForEach-Object -Process { $_ -split ',' } | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
            # -WhatIf is for the repairs. It must not stop the split of the lists.
            Set-Variable -Name $strParameter -Value $arrSplit -WhatIf:$false
        }
    }
    # Windows PowerShell 5.1 runs no process block when the input of the host is redirected and empty, so the names that were given
    # as a parameter are taken here.
    foreach ($strName in @($ComputerName)) {
        if (-not [string]::IsNullOrWhiteSpace($strName)) {
            $listPipelineName.Add($strName)
        }
    }
}

process {
    foreach ($strName in @($ComputerName)) {
        if ((-not [string]::IsNullOrWhiteSpace($strName)) -and ($listPipelineName -notcontains $strName)) {
            $listPipelineName.Add($strName)
        }
    }
}

end {
    if ($ListChecks) {
        Get-ClientHealthCheck -IncludeOnDemand |
            Select-Object -Property 'Id', 'Name', 'Default', 'CanRepair', 'Available', 'Description', 'RepairDescription'
        return
    }

    if ($Gui) {
        $hashGui = @{}
        if ($listPipelineName.Count -gt 0) {
            $hashGui['ComputerName'] = $listPipelineName.ToArray()
        }
        foreach ($strKey in @('ComputerListPath', 'ADGroup', 'SearchBase', 'Server')) {
            if ($PSBoundParameters.ContainsKey($strKey)) {
                $hashGui[$strKey] = $PSBoundParameters[$strKey]
            }
        }
        & (Join-Path -Path $PSScriptRoot -ChildPath 'start-clienthealth.ps1') @hashGui
        return
    }

    $objCredential = $null
    if ($PromptCredential) {
        $objCredential = Get-Credential -Message 'Alternate credential for the client health run'
        if ($null -eq $objCredential) {
            Write-Warning -Message 'No credential was given. The run stops.'
            exit 3
        }
    } elseif ($Credential -ne [System.Management.Automation.PSCredential]::Empty) {
        $objCredential = $Credential
    }

    $boolInteractive = [Environment]::UserInteractive -and ($null -ne $Host.UI.RawUI) -and
        (-not ([Security.Principal.WindowsIdentity]::GetCurrent().IsSystem))

    # Targets.
    $hashTarget = @{
        ComputerName = $listPipelineName.ToArray()
        ListPath = $ComputerListPath
        ADGroup = $ADGroup
        SearchBase = $SearchBase
        SearchScope = $SearchScope
        Server = $Server
        Credential = $objCredential
        IncludeDisabled = $IncludeDisabled
        ADMethod = $ADMethod
    }
    try {
        $arrTarget = @(Resolve-ClientHealthTarget @hashTarget)
    } catch {
        Write-Error -Message ('The target list could not be made: {0}' -f $_.Exception.Message) -ErrorAction Continue
        exit 2
    }
    # A target source that is given but empty must not run the checks here. powershell.exe
    # -File sets ExpectingInput with no pipeline; the script is then the only stack frame.
    $boolAskedForTargets = ($MyInvocation.ExpectingInput -and (@(Get-PSCallStack).Count -gt 1)) -or
        $PSBoundParameters.ContainsKey('ComputerName') -or
        $PSBoundParameters.ContainsKey('ComputerListPath') -or
        $PSBoundParameters.ContainsKey('ADGroup') -or
        $PSBoundParameters.ContainsKey('SearchBase')
    if ($boolAskedForTargets -and ($arrTarget.Count -eq 0)) {
        Write-Warning -Message 'The target sources returned no computer. Nothing ran.'
        exit 3
    }
    if ($arrTarget.Count -eq 0) {
        Write-Verbose -Message 'No target: the checks run on this computer.'
    } else {
        Write-Verbose -Message ('{0}.' -f (Get-ClientHealthCountText -Count $arrTarget.Count -Noun 'target computer'))
    }

    # Checks.
    $hashCheckQuery = @{ IncludeOnDemand = $IncludeOnDemand }
    if ($PSBoundParameters.ContainsKey('Check')) {
        $hashCheckQuery['Id'] = $Check
    }
    # A check that -RepairCheck names is scanned too, also when it is an on-demand check.
    if ($Repair -and $PSBoundParameters.ContainsKey('RepairCheck') -and -not $PSBoundParameters.ContainsKey('Check')) {
        $hashCheckQuery['IncludeOnDemand'] = $true
    }
    $arrCheck = @(Get-ClientHealthCheck @hashCheckQuery)
    if ($arrCheck.Count -eq 0) {
        Write-Warning -Message 'No check was selected. -ListChecks shows the Ids.'
        exit 3
    }
    $arrAllCheck = @(Get-ClientHealthCheck -Id 'All')

    $hashRun = @{
        Credential = $objCredential
        ThrottleLimit = $ThrottleLimit
        CheckParameter = $CheckParameter
        Site = @{
            SmsProvider = $SmsProvider
            SiteCode = $SiteCode
            InstallSource = $InstallSource
            ManagementPoint = $ManagementPoint
            ClientVersion = $ClientVersion
            WantedSiteCode = $WantedSiteCode
        }
    }

    # Scan (check mode).
    $arrResult = @(Invoke-ClientHealthScan -ComputerName $arrTarget -Check $arrCheck @hashRun)
    $listAll = New-Object -TypeName 'System.Collections.Generic.List[object]'
    foreach ($objRow in $arrResult) {
        $listAll.Add($objRow)
    }

    # Select rows to repair.
    $arrSelected = @()
    if ($Grid) {
        if (-not $boolInteractive) {
            Write-Warning -Message 'Out-GridView needs an interactive session. The run only checks and reports.'
        } elseif ($null -eq (Get-Command -Name 'Out-GridView' -ErrorAction SilentlyContinue)) {
            Write-Warning -Message 'Out-GridView is not available in this PowerShell. Use -Gui or -Repair.'
        } else {
            $arrPick = @($arrResult | Select-Object -Property 'ComputerName', 'Check', 'Status', 'Finding', 'ProposedFix', 'CanRepair', 'ExitCode', 'CheckId' |
                    Out-GridView -Title 'Client Health: select the rows to repair, then select OK' -PassThru)
            foreach ($objPick in $arrPick) {
                $objRow = $arrResult | Where-Object -FilterScript { ($_.ComputerName -eq $objPick.ComputerName) -and ($_.CheckId -eq $objPick.CheckId) } | Select-Object -First 1
                if (($null -ne $objRow) -and $objRow.CanRepair) {
                    $arrSelected += $objRow
                }
            }
            $intSkipped = $arrPick.Count - $arrSelected.Count
            if ($intSkipped -gt 0) {
                Write-Warning -Message ('Skipped {0} with no automatic repair.' -f (Get-ClientHealthCountText -Count $intSkipped -Noun 'selected row'))
            }
        }
    } elseif ($Repair) {
        # An 'Available' row is an on-demand action, not a problem: -RepairCheck must name it.
        $arrNamed = @()
        if ($PSBoundParameters.ContainsKey('RepairCheck')) {
            $arrNamed = @($RepairCheck)
        }
        $arrSelected = @($arrResult | Where-Object -FilterScript {
                $_.CanRepair -and (($_.Status -ne 'Available') -or ($arrNamed -contains $_.CheckId))
            })
        if ($PSBoundParameters.ContainsKey('RepairCheck')) {
            $arrSelected = @($arrSelected | Where-Object -FilterScript {
                    $strId = $_.CheckId
                    @($RepairCheck | Where-Object -FilterScript { $strId -like $_ }).Count -gt 0
                })
        }
    }

    # Repair, then check again.
    if ($arrSelected.Count -gt 0) {
        # The repair asks for each check (ConfirmImpact High). -Confirm:$false skips the question.
        # A run with no console (SYSTEM, ConfigMgr) cannot answer, so it does not ask.
        $hashConfirm = @{ WhatIf = [bool]$WhatIfPreference }
        if ($PSBoundParameters.ContainsKey('Confirm')) {
            $hashConfirm['Confirm'] = [bool]$PSBoundParameters['Confirm']
        } elseif (-not $boolInteractive) {
            $hashConfirm['Confirm'] = $false
        }
        $arrRepair = @(Invoke-ClientHealthRepair -Result $arrSelected -Check $arrAllCheck @hashRun @hashConfirm |
                Where-Object -FilterScript { $null -ne $_ })
        foreach ($objRow in $arrRepair) {
            $listAll.Add($objRow)
        }
        if ((-not $WhatIfPreference) -and ($arrRepair.Count -gt 0)) {
            $arrDoneCheckId = @($arrRepair | ForEach-Object -Process { $_.CheckId } | Select-Object -Unique)
            $arrDoneName = @($arrRepair | Where-Object -FilterScript { -not $_.Local } | ForEach-Object -Process { $_.ComputerName } | Select-Object -Unique)
            $arrRecheck = @($arrAllCheck | Where-Object -FilterScript { $arrDoneCheckId -contains $_.Id })
            Write-Verbose -Message 'Check after repair.'
            # The check after the repair needs the expected values of the site (for example the client version), as the scan has them.
            $hashRecheck = @{} + $hashRun
            $hashRecheck['Site'] = Get-ClientHealthSiteValue -Site $hashRun['Site'] -Credential $objCredential
            foreach ($objCheck in $arrRecheck) {
                foreach ($objRow in @(Invoke-ClientHealthCheckRun -Check $objCheck -ComputerName $arrDoneName -Mode 'Check' @hashRecheck)) {
                    $listAll.Add($objRow)
                }
            }
        }
    } elseif ($Repair -or $Grid) {
        Write-Verbose -Message 'No row to repair.'
    }

    # Report.
    if (-not $NoReport) {
        $strReport = $ReportPath
        if ([string]::IsNullOrWhiteSpace($strReport)) {
            $strReport = Get-ClientHealthDefaultReportPath
        }
        try {
            foreach ($strFile in @(Export-ClientHealthReport -Result $listAll.ToArray() -Path $strReport -Format $ReportFormat -Check $arrCheck)) {
                Write-Host -Object ('Report: {0}' -f $strFile)
            }
        } catch {
            Write-Warning -Message ('The report was not written: {0}' -f $_.Exception.Message)
        }
    }

    # Summary for the console.
    if ($boolInteractive) {
        $listAll | Group-Object -Property 'Status' | Sort-Object -Property 'Count' -Descending |
            ForEach-Object -Process { Write-Host -Object ('{0,-15} {1}' -f $_.Name, $_.Count) }
    }

    $boolEmit = $PassThru -or ($MyInvocation.PipelinePosition -lt $MyInvocation.PipelineLength) -or $boolInteractive
    if ($boolEmit) {
        $listAll.ToArray()
    }

    # Exit code: the last result of each computer and check counts (a recheck replaces
    # the scan row).
    $hashLast = @{}
    foreach ($objRow in $listAll) {
        $hashLast[('{0}|{1}' -f $objRow.ComputerName, $objRow.CheckId)] = $objRow
    }
    $intExit = Get-ClientHealthExitCode -Result @($hashLast.Values)
    if ($MyInvocation.InvocationName -ne '.') {
        $global:LASTEXITCODE = $intExit
        # Only a call from an interactive prompt does not exit. powershell.exe -File has no
        # caller frame; -Command and -EncodedCommand without -NoExit are not a prompt.
        $arrStack = @(Get-PSCallStack)
        $arrHostArg = @([Environment]::GetCommandLineArgs() | Select-Object -Skip 1)
        $boolHostCommand = (@($arrHostArg -match '^[-/](c|command|e|ec|enc|encodedcommand)$').Count -gt 0) -and
            (@($arrHostArg -match '^[-/]noe(x(it?)?)?$').Count -eq 0)
        $boolFromPrompt = $boolInteractive -and ($arrStack.Count -gt 1) -and
            [string]::IsNullOrEmpty($arrStack[1].ScriptName) -and (-not $boolHostCommand)
        if (-not $boolFromPrompt) {
            exit $intExit
        }
    }
}
