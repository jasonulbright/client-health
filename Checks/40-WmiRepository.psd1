@{
    Id = 'WmiRepository'
    Name = 'WMI repository'
    ColumnTitle = 'WMI repo'
    Description = 'Runs winmgmt /verifyrepository and test queries.'
    Kind = 'Script'
    Script = '..\Scripts\Repair-WmiRepository.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{ ReportOnly = $true }
    RepairParameters = @{}
    RepairDescription = 'Back up and salvage the WMI repository.'
}
