@{
    Id = 'ComponentStore'
    Name = 'Component Store (DISM and SFC)'
    ColumnTitle = 'Component Store'
    Description = 'Runs DISM /CheckHealth.'
    Kind = 'Script'
    Script = '..\Scripts\Repair-ComponentStore.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{ WhatIf = $true }
    RepairParameters = @{}
    RepairDescription = 'Run DISM /RestoreHealth, then sfc /scannow. Set a source in the repair source box, or with -CheckParameter on the command line.'
}
