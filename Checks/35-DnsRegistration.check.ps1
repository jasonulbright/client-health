# Check definition of the ScriptBlock kind: the DNS registration of the computer.
# Source: Microsoft Learn, "Dynamic update" and "ipconfig". A Windows computer registers a host (A)
# record for the addresses of its network connections under its full computer name. This check asks
# DNS for that name (Resolve-DnsName -DnsOnly, record type A, so no hosts file, LLMNR or NetBIOS
# answer counts) and compares the answers with the IPv4 addresses that the computer owns
# (Win32_NetworkAdapterConfiguration). The check reports only: Learn says that ipconfig /registerdns is
# not the right command for a DHCP client (it can block the DHCP server from updating the record).
@{
    Id = 'DnsRegistration'
    Name = 'DNS registration'
    ColumnTitle = 'DNS'
    Description = 'Checks that the DNS host name of the computer resolves to an IP address that the computer owns.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    # Change this with -CheckParameter @{ DnsRegistration = @{ DnsServer = '192.168.50.10' } }.
    # DnsServer: the DNS server to ask ('' = the DNS servers of the computer).
    # DnsName: the full name to look up ('' = the DNS host name of the computer).
    Settings = @{
        DnsServer = ''
        DnsName = ''
    }
    ManualAction = 'On a device with a static IP address, run ipconfig /registerdns in an elevated command prompt (or Register-DnsClient). On a DHCP client, run ipconfig /renew instead: Microsoft says not to use /registerdns there. Then run ipconfig /flushdns and check the A record in the DNS zone. Delete a stale record with an old address.'

    Test = {
        param([hashtable]$Settings)
        $strServer = ''
        $strName = ''
        if ($Settings.ContainsKey('DnsServer')) { $strServer = ([string]$Settings['DnsServer']).Trim() }
        if ($Settings.ContainsKey('DnsName')) { $strName = ([string]$Settings['DnsName']).Trim() }

        if ($null -eq (Get-Command -Name 'Resolve-DnsName' -ErrorAction SilentlyContinue)) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The command Resolve-DnsName is not on this computer.'
                CanRepair = $false
            }
        }
        try {
            $objSystem = Get-CimInstance -ClassName 'Win32_ComputerSystem' -ErrorAction Stop
            $arrConfig = @(Get-CimInstance -ClassName 'Win32_NetworkAdapterConfiguration' -Filter 'IPEnabled=True' -ErrorAction Stop)
        } catch {
            return [pscustomobject]@{
                Status = 'Error'
                Message = 'The network settings did not answer.'
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }

        $strFqdn = $strName.ToLowerInvariant()
        if (-not $strFqdn) {
            $strHost = [string]$objSystem.DNSHostName
            if (-not $strHost) { $strHost = [string]$objSystem.Name }
            $strDomain = ''
            if ($objSystem.PartOfDomain) {
                $strDomain = [string]$objSystem.Domain
            } else {
                $objTcpip = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -ErrorAction SilentlyContinue
                if (($null -ne $objTcpip) -and ($null -ne $objTcpip.PSObject.Properties['Domain'])) {
                    $strDomain = [string]$objTcpip.Domain
                }
            }
            if (-not $strDomain) {
                return [pscustomobject]@{
                    Status = 'NotRun'
                    Message = 'The computer has no DNS domain name, so there is no DNS host name to check.'
                    CanRepair = $false
                }
            }
            $strFqdn = ('{0}.{1}' -f $strHost, $strDomain).ToLowerInvariant()
        }

        $listOwned = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($objConfig in $arrConfig) {
            foreach ($strAddress in @($objConfig.IPAddress)) {
                $objParsed = $null
                if ([System.Net.IPAddress]::TryParse([string]$strAddress, [ref]$objParsed) -and ($objParsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork)) {
                    if (-not $listOwned.Contains([string]$objParsed)) { $listOwned.Add([string]$objParsed) }
                }
            }
        }
        if ($listOwned.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The computer has no IPv4 address.'
                CanRepair = $false
            }
        }

        $hashResolve = @{
            Name = $strFqdn
            Type = 'A'
            DnsOnly = $true
            NoHostsFile = $true
            ErrorAction = 'Stop'
        }
        if ($strServer) { $hashResolve['Server'] = $strServer }
        try {
            $arrRecord = @(Resolve-DnsName @hashResolve)
        } catch {
            $strErrorId = [string]$_.FullyQualifiedErrorId
            if (($strErrorId -like 'DNS_ERROR_RCODE_NAME_ERROR*') -or ($strErrorId -like 'DNS_INFO_NO_RECORDS*')) {
                return [pscustomobject]@{
                    Status = 'Issue'
                    Message = ('DNS has no A record for {0}. The computer owns: {1}.' -f $strFqdn, ($listOwned -join ', '))
                    CanRepair = $false
                    Fqdn = $strFqdn
                    Owned = $listOwned.ToArray()
                    Resolved = @()
                }
            }
            return [pscustomobject]@{
                Status = 'Error'
                Message = ('DNS did not answer the question for {0}.' -f $strFqdn)
                ErrorText = [string]$_.Exception.Message
                CanRepair = $false
            }
        }
        $arrAddress = @($arrRecord | Where-Object -FilterScript { $_.Type -eq 'A' } | ForEach-Object -Process { [string]$_.IPAddress })
        $arrOwnedAnswer = @($arrAddress | Where-Object -FilterScript { $listOwned.Contains($_) })
        $arrForeign = @($arrAddress | Where-Object -FilterScript { -not $listOwned.Contains($_) })
        if ($arrOwnedAnswer.Count -eq 0) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('{0} resolves to {1}, not to an address of this computer ({2}).' -f $strFqdn, ($arrAddress -join ', '), ($listOwned -join ', '))
                CanRepair = $false
                Fqdn = $strFqdn
                Owned = $listOwned.ToArray()
                Resolved = $arrAddress
            }
        }
        $strMessage = ('{0} resolves to {1}, an address of this computer.' -f $strFqdn, ($arrOwnedAnswer -join ', '))
        if ($arrForeign.Count -gt 0) {
            $strMessage = ('{0} DNS also returns addresses that this computer does not own: {1}.' -f $strMessage, ($arrForeign -join ', '))
        }
        [pscustomobject]@{
            Status = 'Healthy'
            Message = $strMessage
            CanRepair = $false
            Fqdn = $strFqdn
            Owned = $listOwned.ToArray()
            Resolved = $arrAddress
        }
    }
}
