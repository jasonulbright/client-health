@{
    Id = 'PendingReboot'
    Name = 'Pending Restart'
    ColumnTitle = 'Pending Restart'
    Description = 'Reports whether a restart is pending, and why.'
    Kind = 'Script'
    Script = '..\Scripts\Get-PendingRebootStatus.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{}
    RepairParameters = $null
    ManualAction = 'Restart the computer in a maintenance window.'
}
