@{
    RootModule        = 'ClientHealth.psm1'
    ModuleVersion     = '2026.12.23.0007'
    GUID              = '268efc62-8d64-4e4d-b5f2-3fae359bab52'
    Author            = 'Jason Ulbright'
    Description       = 'Checks and repairs the Configuration Manager client on one computer or many computers: targets, check definitions, the scan, the repair and the reports.'
    PowerShellVersion = '5.1'

    FunctionsToExport = @(
        'Get-ClientHealthCheck'
        'Get-ClientHealthAdComputer'
        'Resolve-ClientHealthTarget'
        'Test-ClientHealthConnection'
        'Invoke-ClientHealthScan'
        'Invoke-ClientHealthRepair'
        'Invoke-ClientHealthCheckRun'
        'Get-ClientHealthSiteValue'
        'New-ClientHealthResult'
        'Export-ClientHealthReport'
        'ConvertTo-ClientHealthMatrix'
        'Get-ClientHealthExitCode'
        'Get-ClientHealthDefaultReportPath'
        'Get-ClientHealthNameFromFile'
        'Get-ClientHealthCountText'
        'Get-ClientHealthSourceSetting'
        'Copy-ClientHealthSource'
        'Remove-ClientHealthSource'
        'Test-ClientHealthSourceImage'
        'Test-ClientHealthCopiedSource'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
