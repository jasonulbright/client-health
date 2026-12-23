@{
    Id = 'OrphanedInstaller'
    Name = 'Orphaned Windows Installer Files'
    ColumnTitle = 'Orphaned Installers'
    Description = 'Finds .msi and .msp files in %windir%\Installer that no product or patch uses.'
    Kind = 'Script'
    Script = '..\Scripts\Find-OrphanedInstallerFiles.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{}
    RepairParameters = @{ MoveTo = '%windir%\Logs\WindowsRepair\InstallerOrphans' }
    RepairDescription = 'Move the orphans to %windir%\Logs\WindowsRepair\InstallerOrphans on the target, with a CSV manifest. Only administrators can write the folder. Nothing is deleted.'
}
