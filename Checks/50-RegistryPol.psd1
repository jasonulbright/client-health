@{
    Id = 'RegistryPol'
    Name = 'Group Policy Registry.pol'
    ColumnTitle = 'Registry.pol'
    Description = 'Reads the Registry.pol file of the computer and checks each entry.'
    Kind = 'Script'
    Script = '..\Scripts\Repair-RegistryPol.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{ ReportOnly = $true }
    RepairParameters = @{}
    RepairDescription = 'Back up and delete the corrupt file, run gpupdate /force, start the ConfigMgr policy and scan cycles.'
}
