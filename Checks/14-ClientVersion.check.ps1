# Check definition of the ScriptBlock kind: the version of the ConfigMgr client.
# Source: Microsoft Learn, SMS_Client class (ClientVersion) and "About client installation parameters and properties".
# The wanted version comes from the site (SMS_CM_UpdatePackages, ClientVersion) or from Options.
# A run of ccmsetup.exe over an older client upgrades it.
$strSetup = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\Scripts\ClientSetup.ps1') -Raw

$sbRepair = @'
$objResult = Install-ChClient -Settings $Settings
if ($objResult.Status -eq 'Repaired') {
    $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
    if ([version]$strVersion -lt [version][string]$Settings['ClientVersion']) {
        $objResult.Status = 'RepairFailed'
        $objResult.Message = ('Client setup ended with return code 0, but the client version is {0}. The wanted version is {1}.' -f $strVersion, $Settings['ClientVersion'])
    }
}
$objResult
'@

@{
    Id = 'ClientVersion'
    Name = 'Client Version'
    ColumnTitle = 'Client Version'
    Description = 'Compares the version of the ConfigMgr client with the client version of the site.'
    Kind = 'ScriptBlock'
    Default = $true
    DetectsProblems = $true
    Settings = @{
        ClientVersion = ''
        InstallSource = ''
        ManagementPoint = ''
        WantedSiteCode = ''
        SetupTimeoutMinutes = 45
    }
    Retest = $true
    StopsClient = $true
    Stage = 'InstallSource'
    RepairDescription = 'Upgrade the client with ccmsetup.exe.'
    ManualAction = 'Set the SMS Provider and the site code, or the install source, in Options. Then scan again.'

    Test = {
        param([hashtable]$Settings)
        try {
            $strVersion = [string](Get-CimInstance -Namespace 'root\ccm' -ClassName 'SMS_Client' -ErrorAction Stop).ClientVersion
        } catch {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = 'The ConfigMgr client is not installed or does not answer.'
                CanRepair = $false
            }
        }
        $strWanted = [string]$Settings['ClientVersion']
        $objWanted = $null
        if (-not [version]::TryParse($strWanted, [ref]$objWanted)) {
            return [pscustomobject]@{
                Status = 'NotRun'
                Message = ('Client version {0}. No wanted version: set the SMS Provider and the site code, or the client version, in Options.' -f $strVersion)
                CanRepair = $false
                ClientVersion = $strVersion
            }
        }
        if ([version]$strVersion -lt $objWanted) {
            return [pscustomobject]@{
                Status = 'Issue'
                Message = ('Client version {0} is older than {1}.' -f $strVersion, $strWanted)
                CanRepair = [bool]([string]$Settings['InstallSource'] + [string]$Settings['ManagementPoint'])
                ClientVersion = $strVersion
            }
        }
        [pscustomobject]@{
            Status = 'Healthy'
            Message = ('Client version {0}. The wanted version is {1}.' -f $strVersion, $strWanted)
            CanRepair = $false
            ClientVersion = $strVersion
        }
    }

    Repair = [scriptblock]::Create("param([hashtable]`$Settings)`n$strSetup`n$sbRepair")
}
