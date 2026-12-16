@{
    Id = 'UserProfile'
    Name = 'Stale and orphaned user profiles'
    ColumnTitle = 'Stale profiles'
    Description = 'Finds user profiles not used for 90 days, and orphaned profile registrations and folders.'
    Kind = 'Script'
    Script = '..\Scripts\Invoke-UserProfileCleanupRemote.ps1'
    Default = $true
    DetectsProblems = $true
    CheckParameters = @{ Days = 90 }
    RepairParameters = @{ Days = 90; Remove = $true }
    RepairDescription = 'Remove the profiles and orphans that the check found.'
}
