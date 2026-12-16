# Check definition of the ScriptBlock kind: the administrative shares of the computer.
# Source: Microsoft Learn. Client push installation needs the ADMIN$ share ("Prerequisites for
# deploying clients to Windows computers"). Win32_Share has the type Disk Drive Admin
# (2147483648) for ADMIN$ and for the shares of the local drives (C$). "Overview of problems that
# may occur when administrative shares are missing" names the cause that this check reads:
# AutoShareServer (servers) or AutoShareWks (workstations) set to 0 under
# HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters. A missing value means that
# Windows creates the shares.
# The check reports only. Microsoft documents a restart of the computer, not of the Server service,
# and turning the shares off can be a security decision. The Group Policy setting of the MSS
# (Legacy) template, "Enable administrative shares", can also turn them off.
@{
    Id = 'AdminShare'
    Name = 'Administrative Shares'
    ColumnTitle = 'Admin Share'
    Description = 'Checks that the administrative shares ADMIN$ and the share of the Windows drive exist, as ConfigMgr tools and client push need.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # Change this with -CheckParameter @{ AdminShare = @{ Shares = 'ADMIN$' } }.
    # Shares: share names (comma separated) that must exist. SYSTEMDRIVE stands for the share of the
    # Windows drive (C$ when Windows is on drive C).
    Settings = @{
        Shares = 'ADMIN$,SYSTEMDRIVE'
    }
    ManualAction = 'Look at the AutoShareServer (servers) and AutoShareWks (workstations) values in HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters and in Group Policy (MSS: enable administrative shares). If a value is 0, set it to 1 or remove it. Restart the computer, then run net share. If the shares are still missing after the restart, scan the computer for malware.'

    Test = {
        param([hashtable]$Settings)
        $strShares = 'ADMIN$,SYSTEMDRIVE'
        if ($Settings.ContainsKey('Shares')) { $strShares = [string]$Settings['Shares'] }
        $arrWanted = @($strShares -split ',' | ForEach-Object -Process { $_.Trim() } | Where-Object -FilterScript { $_ })
        if ($arrWanted.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The list of shares is empty, so nothing is checked.'
                CanRepair = $false
            }
        }

        try {
            $arrShare = @(Get-CimInstance -ClassName 'Win32_Share' -ErrorAction Stop)
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The list of shares did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $hashShare = @{}
        foreach ($objShare in $arrShare) {
            $hashShare[([string]$objShare.Name).ToLowerInvariant()] = $objShare
        }

        # The share of the Windows drive: drive C: has the share C$.
        $strSystemShare = ('{0}$' -f ([string]$env:SystemDrive).TrimEnd(':'))
        $listFound = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $listMissing = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($strWanted in $arrWanted) {
            $strName = $strWanted
            if ($strWanted -ieq 'SYSTEMDRIVE') { $strName = $strSystemShare }
            if ($hashShare.ContainsKey($strName.ToLowerInvariant())) {
                $listFound.Add($strName)
            } else {
                $listMissing.Add($strName)
            }
        }

        if ($listMissing.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'Healthy'
                Message = ('The shares exist: {0}.' -f ($listFound -join ', '))
                CanRepair = $false
                Found = $listFound.ToArray()
            }
        }

        # Find the cause that Microsoft names: the AutoShare value of this computer type is 0.
        $strCause = ''
        try {
            $objSystem = Get-CimInstance -ClassName 'Win32_OperatingSystem' -Property 'ProductType' -ErrorAction Stop
            $strValueName = 'AutoShareServer'
            if ([int]$objSystem.ProductType -eq 1) { $strValueName = 'AutoShareWks' }
            $objKey = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters' -ErrorAction Stop
            if (($null -ne $objKey.PSObject.Properties[$strValueName]) -and ([int]$objKey.$strValueName -eq 0)) {
                $strCause = ('{0} is 0 in the registry, so Windows does not create the shares.' -f $strValueName)
            }
        } catch {
            $strCause = ''
        }
        $strMessage = ('Missing shares: {0}.' -f ($listMissing -join ', '))
        if ($strCause) {
            $strMessage = ('{0} {1}' -f $strMessage, $strCause)
        }
        [pscustomobject]@{
            Status = 'Issue'
            Message = $strMessage
            CanRepair = $false
            Found = $listFound.ToArray()
            Missing = $listMissing.ToArray()
            Cause = $strCause
        }
    }
}
