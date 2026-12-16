@{
    Id = 'SecureChannel'
    Name = 'Domain Secure Channel'
    ColumnTitle = 'Domain Secure Channel'
    Description = 'Checks the secure channel of the computer with nltest /sc_query.'
    Kind = 'Script'
    Script = '..\Scripts\Repair-DomainSecureChannel.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{}
    RepairParameters = @{ Repair = $true }
    RepairDescription = 'Reset the secure channel with nltest /sc_reset.'
}
