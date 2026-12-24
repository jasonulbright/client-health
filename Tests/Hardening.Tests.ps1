#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests of the input checks and the safer defaults of the repair and setup scripts (Q-272): the folder trust test,
    the signature checks, the time limit of a native command, the alternate credential guard, the update source check, the
    CSV text, the manifest of the orphan script and the command line of the STA start. Windows commands are mocks, so no test changes the computer. Run them on a
    lab computer, not on the development PC (vault rule).

        Invoke-Pester -Path .\Hardening.Tests.ps1 -Output Detailed
#>

BeforeAll {
    $script:strRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:strRoot -ChildPath 'Module\ClientHealth.psd1') -Force
    . (Join-Path -Path $script:strRoot -ChildPath 'Scripts\ClientSetup.ps1')

    function Get-TestCheck {
        param([string]$File)
        & (Join-Path -Path (Join-Path -Path $script:strRoot -ChildPath 'Checks') -ChildPath $File)
    }
    # The text of a function that is defined inside a script, found with the parser.
    function Get-FunctionText {
        param([string]$Path, [string]$Name)
        $objAst = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $objFunction = $objAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($Node.Name -eq $Name) }, $true)
        return $objFunction.Extent.Text
    }
    # The text of a function that is defined inside the script block of a check.
    function Get-CheckFunctionText {
        param([scriptblock]$Block, [string]$Name)
        $objFunction = $Block.Ast.Find({ param($Node) ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($Node.Name -eq $Name) }, $true)
        return $objFunction.Extent.Text
    }
    function Get-TestName {
        param([string]$Text)
        return $Text
    }
    function New-TestSecurity {
        param([string]$Owner = 'S-1-5-32-544', [bool]$Link = $false, [object[]]$Rule = @())
        return [pscustomobject]@{ Exists = $true; IsReparsePoint = $Link; OwnerSid = $Owner; Rule = $Rule }
    }
    function New-TestRule {
        param([string]$Sid, [int]$Rights, [bool]$Allow = $true)
        return [pscustomobject]@{ Sid = $Sid; Rights = $Rights; Allow = $Allow }
    }
    $script:intModify = 0x1301BF
    $script:intRead = 0x1200A9
    $script:intFull = 0x1F01FF
}

# The same function body is in the orphan script (name with Repair) and in the check 81 (name with Ch). One set of cases runs on both.
Describe 'Folder trust test' -ForEach @(
    @{ Label = 'orphan script'; Prefix = 'Repair' }
    @{ Label = 'check 81'; Prefix = 'Ch' }
) {
    BeforeAll {
        $script:strSecurityName = 'Get-{0}FolderSecurity' -f $Prefix
        $script:strTrustName = 'Test-{0}FolderTrust' -f $Prefix
        foreach ($strName in $script:strSecurityName, $script:strTrustName) {
            if ($Prefix -eq 'Ch') {
                $strText = Get-CheckFunctionText -Block (Get-TestCheck -File '81-MissingInstallerFiles.check.ps1').Repair -Name $strName
            } else {
                $strText = Get-FunctionText -Path (Join-Path -Path $script:strRoot -ChildPath 'Scripts\Find-OrphanedInstallerFiles.ps1') -Name $strName
            }
            . ([scriptblock]::Create($strText))
        }
        function Get-TestTrust {
            param([string]$Path, [switch]$SkipRights, [switch]$SkipParentRights)
            if ($script:strTrustName -eq 'Test-RepairFolderTrust') { return (Test-RepairFolderTrust -Path $Path -SkipRights:$SkipRights -SkipParentRights:$SkipParentRights) }
            return (Test-ChFolderTrust -Path $Path -SkipRights:$SkipRights -SkipParentRights:$SkipParentRights)
        }
    }
    BeforeEach {
        $script:hashSecurity = @{}
        $script:hashSecurity['C:\Windows'] = New-TestSecurity -Rule @((New-TestRule -Sid 'S-1-5-18' -Rights $script:intFull), (New-TestRule -Sid 'S-1-5-11' -Rights $script:intRead))
        $script:hashSecurity['C:\Windows\Logs'] = New-TestSecurity -Owner 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' -Rule @((New-TestRule -Sid 'S-1-5-32-544' -Rights $script:intFull))
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Rule @((New-TestRule -Sid 'S-1-5-32-544' -Rights $script:intFull), (New-TestRule -Sid 'S-1-5-18' -Rights $script:intFull))
        Mock -CommandName $script:strSecurityName -MockWith {
            $strKey = $Path.TrimEnd('\')
            if ($script:hashSecurity.ContainsKey($strKey)) { $script:hashSecurity[$strKey] } else { [pscustomobject]@{ Exists = $false; IsReparsePoint = $false; OwnerSid = ''; Rule = @() } }
        }
    }
    It 'trusts a folder that only administrators write' {
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -Be ''
    }
    It 'refuses a folder that does not exist' {
        Get-TestTrust -Path 'C:\Windows\Logs\Nothing' | Should -BeLike '*does not exist*'
    }
    It 'refuses a reparse point, at the folder and above it' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Link $true
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike '*reparse point*'
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity
        $script:hashSecurity['C:\Windows\Logs'] = New-TestSecurity -Link $true
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike '*C:\Windows\Logs is a reparse point*'
    }
    It 'refuses a folder whose access list cannot be read, and says why' {
        $objBad = New-TestSecurity
        $objBad | Add-Member -MemberType NoteProperty -Name 'Error' -Value 'Attempted to perform an unauthorized operation.'
        $script:hashSecurity['C:\Windows\Logs\Work'] = $objBad
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike '*cannot be read: Attempted to perform an unauthorized operation.*'
    }
    It 'refuses an owner that is not SYSTEM, Administrators or TrustedInstaller' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Owner 'S-1-5-21-1-2-3-1105'
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike '*has the owner S-1-5-21-1-2-3-1105*'
    }
    It 'trusts the Domain Admins group as an owner' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Owner 'S-1-5-21-1-2-3-512'
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -Be ''
    }
    It 'refuses a folder that other accounts can write' {
        foreach ($strSid in 'S-1-5-11', 'S-1-1-0', 'S-1-5-32-545', 'S-1-5-21-1-2-3-1105') {
            $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Rule @((New-TestRule -Sid $strSid -Rights $script:intModify))
            Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike "*gives write rights to $strSid*" -Because $strSid
        }
    }
    It 'refuses a parent that other accounts can write, unless parent rights are skipped' {
        $script:hashSecurity['C:\Windows\Logs'] = New-TestSecurity -Rule @((New-TestRule -Sid 'S-1-5-11' -Rights $script:intModify))
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -BeLike '*C:\Windows\Logs gives write rights*'
        Get-TestTrust -Path 'C:\Windows\Logs\Work' -SkipParentRights | Should -Be ''
    }
    It 'tests the rights of the folder itself also when parent rights are skipped' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Rule @((New-TestRule -Sid 'S-1-5-11' -Rights $script:intModify))
        Get-TestTrust -Path 'C:\Windows\Logs\Work' -SkipParentRights | Should -BeLike '*gives write rights*'
    }
    It 'tests only the owner and the link with SkipRights' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Rule @((New-TestRule -Sid 'S-1-5-11' -Rights $script:intFull))
        Get-TestTrust -Path 'C:\Windows\Logs\Work' -SkipRights | Should -Be ''
    }
    It 'accepts read rights, deny rules and the creator owner' {
        $script:hashSecurity['C:\Windows\Logs\Work'] = New-TestSecurity -Rule @(
            (New-TestRule -Sid 'S-1-5-11' -Rights $script:intRead),
            (New-TestRule -Sid 'S-1-5-11' -Rights $script:intFull -Allow $false),
            (New-TestRule -Sid 'S-1-3-0' -Rights $script:intFull))
        Get-TestTrust -Path 'C:\Windows\Logs\Work' | Should -Be ''
    }
}

Describe 'Orphan folder set up' {
    BeforeAll {
        $script:strOrphan = Join-Path -Path $script:strRoot -ChildPath 'Scripts\Find-OrphanedInstallerFiles.ps1'
    }
    It 'sets the access list of the folder for a new and for a reused folder' {
        $objAst = [System.Management.Automation.Language.Parser]::ParseFile($script:strOrphan, [ref]$null, [ref]$null)
        $arrCall = @($objAst.FindAll({ param($Node) ($Node -is [System.Management.Automation.Language.CommandAst]) -and ($Node.GetCommandName() -eq 'Protect-RepairFolder') }, $true))
        # One call for each created level and one for a reused folder.
        $arrCall.Count | Should -BeGreaterOrEqual 2
    }
    It 'protects the folder with SYSTEM and Administrators only, with no inherited rights' {
        $strText = Get-FunctionText -Path $script:strOrphan -Name 'Protect-RepairFolder'
        $strText | Should -Match 'SetAccessRuleProtection\(\$true, \$false\)'
        $strText | Should -Match 'S-1-5-32-544'
        $strText | Should -Match 'S-1-5-18'
        $strText | Should -Not -Match 'S-1-5-11|S-1-1-0|S-1-5-32-545'
    }
    It 'gives the folder SYSTEM and Administrators only, with the owner Administrators, and no inherited rights' {
        . ([scriptblock]::Create((Get-FunctionText -Path $script:strOrphan -Name 'Protect-RepairFolder')))
        $script:objSet = $null
        Mock -CommandName Set-Acl -MockWith { $script:objSet = $AclObject }
        Protect-RepairFolder -Path 'C:\Windows\Logs\Work'
        $script:objSet.AreAccessRulesProtected | Should -BeTrue
        $arrRule = @($script:objSet.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
        @($arrRule | ForEach-Object { $_.IdentityReference.Value } | Sort-Object) | Should -Be @('S-1-5-18', 'S-1-5-32-544')
        @($arrRule | ForEach-Object { [int]$_.FileSystemRights } | Select-Object -Unique) | Should -Be @(0x1F01FF)
        $script:objSet.GetOwner([System.Security.Principal.SecurityIdentifier]).Value | Should -Be 'S-1-5-32-544'
    }
    It 'sets the access list without the owner when the owner cannot be set' {
        . ([scriptblock]::Create((Get-FunctionText -Path $script:strOrphan -Name 'Protect-RepairFolder')))
        $script:intSet = 0
        Mock -CommandName Set-Acl -MockWith { $script:intSet++; if ($script:intSet -eq 1) { throw 'privilege' } }
        { Protect-RepairFolder -Path 'C:\Windows\Logs\Work' } | Should -Not -Throw
        $script:intSet | Should -Be 2
    }
    It 'refuses the folder when the access list cannot be set at all' {
        . ([scriptblock]::Create((Get-FunctionText -Path $script:strOrphan -Name 'Protect-RepairFolder')))
        Mock -CommandName Set-Acl -MockWith { throw 'denied' }
        { Protect-RepairFolder -Path 'C:\Windows\Logs\Work' } | Should -Throw
    }
    It 'uses a default folder below the Windows folder' {
        $hashDef = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:strRoot -ChildPath 'Checks\80-OrphanedInstaller.psd1')
        $hashDef.RepairParameters.MoveTo | Should -BeLike '%windir%\*'
    }
    It 'sets the access list of the work folder of check 81, and runs msiexec on the copy' {
        $strText = (Get-TestCheck -File '81-MissingInstallerFiles.check.ps1').Repair.ToString()
        $strText | Should -Match 'Protect-ChFolder -Path \$strFolder'
        $strText | Should -Match '\$strArgument = ''/i "\{0\}"[^\r\n]*-f \$strCopy'
        $strText | Should -Not -Match '\$strArgument = [^\r\n]*-f \$strSource'
    }
}

Describe 'Source of the MSI repair' {
    BeforeAll {
        $blockRepair = (Get-TestCheck -File '81-MissingInstallerFiles.check.ps1').Repair
        foreach ($strName in 'Test-ChMsiSignature', 'Copy-ChSource', 'Find-ChSource') {
            . ([scriptblock]::Create((Get-CheckFunctionText -Block $blockRepair -Name $strName)))
        }
        function Get-ChMsiValue { param($Installer, $Path, $Name) '' }
        function Test-ChFolderTrust { param($Path) '' }
    }
    It 'accepts only a valid signature' {
        Mock -CommandName Get-AuthenticodeSignature -MockWith { [pscustomobject]@{ Status = 'Valid' } }
        Test-ChMsiSignature -Path 'C:\Work\a.msi' | Should -Be ''
        foreach ($strStatus in 'HashMismatch', 'NotTrusted', 'UnknownError', 'NotSigned') {
            Mock -CommandName Get-AuthenticodeSignature -MockWith { [pscustomobject]@{ Status = $strStatus } }
            Test-ChMsiSignature -Path 'C:\Work\a.msi' | Should -BeLike "*is $strStatus*" -Because $strStatus
        }
    }
    It 'accepts an unsigned file only when the setting allows it, and never a changed one' {
        Mock -CommandName Get-AuthenticodeSignature -MockWith { [pscustomobject]@{ Status = 'NotSigned' } }
        Test-ChMsiSignature -Path 'C:\Work\a.msi' -AllowUnsigned | Should -Be ''
        Mock -CommandName Get-AuthenticodeSignature -MockWith { [pscustomobject]@{ Status = 'HashMismatch' } }
        Test-ChMsiSignature -Path 'C:\Work\a.msi' -AllowUnsigned | Should -BeLike '*HashMismatch*'
    }
    It 'does not allow unsigned files by default' {
        (Get-TestCheck -File '81-MissingInstallerFiles.check.ps1').Settings.AllowUnsignedMsi | Should -BeFalse
    }
    It 'copies the files that sit next to the .msi' {
        $strSource = Join-Path -Path $TestDrive -ChildPath 'src'
        [void](New-Item -Path $strSource -ItemType Directory)
        Set-Content -LiteralPath (Join-Path $strSource 'a.msi') -Value 'x'
        Set-Content -LiteralPath (Join-Path $strSource 'a.cab') -Value 'y'
        $strCopy = Copy-ChSource -Source (Join-Path $strSource 'a.msi') -Destination (Join-Path $TestDrive 'dst') -MaxMegabytes 10
        $strCopy | Should -Be (Join-Path $TestDrive 'dst\a.msi')
        Test-Path -LiteralPath (Join-Path $TestDrive 'dst\a.cab') | Should -BeTrue
    }
    It 'copies the subfolders of the source folder' {
        $strSource = Join-Path -Path $TestDrive -ChildPath 'tree'
        [void](New-Item -Path (Join-Path $strSource 'x64') -ItemType Directory -Force)
        Set-Content -LiteralPath (Join-Path $strSource 'a.msi') -Value 'x'
        Set-Content -LiteralPath (Join-Path $strSource 'x64\b.cab') -Value 'y'
        $null = Copy-ChSource -Source (Join-Path $strSource 'a.msi') -Destination (Join-Path $TestDrive 'dst3') -MaxMegabytes 10
        Test-Path -LiteralPath (Join-Path $TestDrive 'dst3\x64\b.cab') | Should -BeTrue
    }
    It 'refuses a source folder that is larger than the limit' {
        $strSource = Join-Path -Path $TestDrive -ChildPath 'big'
        [void](New-Item -Path $strSource -ItemType Directory)
        Set-Content -LiteralPath (Join-Path $strSource 'a.msi') -Value 'x'
        { Copy-ChSource -Source (Join-Path $strSource 'a.msi') -Destination (Join-Path $TestDrive 'dst2') -MaxMegabytes 0 } | Should -Throw '*more than 0 MB*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'dst2') | Should -BeFalse
    }
    It 'does not open a file from a folder that is not trusted, and says why' {
        Mock -CommandName Test-Path -MockWith { $true }
        Mock -CommandName Test-ChFolderTrust -MockWith { if ($Path -like '*ccmcache') { '' } else { ('{0} gives write rights to S-1-5-11.' -f $Path) } }
        Mock -CommandName Get-ChildItem -MockWith { [pscustomobject]@{ FullName = 'C:\Share\a.msi'; DirectoryName = 'C:\Share' } }
        Mock -CommandName Get-ChMsiValue -MockWith { 'x' }
        $listRefused = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $strFound = Find-ChSource -Installer $null -Missing ([pscustomobject]@{ Folder = 'C:\Share'; ProductCode = '{A}'; Version = '1.0' }) -Folder @() -Refused $listRefused
        $strFound | Should -Be ''
        $listRefused.Count | Should -BeGreaterThan 0
        $listRefused[0] | Should -BeLike '*C:\Share gives write rights*'
        Should -Invoke -CommandName Get-ChMsiValue -Times 0
    }
    It 'uses a file from a trusted folder when the product code and the version agree' {
        Mock -CommandName Test-Path -MockWith { $true }
        Mock -CommandName Test-ChFolderTrust -MockWith { '' }
        Mock -CommandName Get-ChildItem -MockWith { if ($LiteralPath -eq 'C:\Share') { [pscustomobject]@{ FullName = 'C:\Share\a.msi'; DirectoryName = 'C:\Share' } } }
        Mock -CommandName Get-ChMsiValue -MockWith { if ($Name -eq 'ProductCode') { '{A}' } else { '1.0' } }
        Find-ChSource -Installer $null -Missing ([pscustomobject]@{ Folder = 'C:\Share'; ProductCode = '{A}'; Version = '1.0' }) -Folder @() | Should -Be 'C:\Share\a.msi'
    }
}

Describe 'Signature of ccmsetup.exe' {
    It 'accepts a valid signature of Microsoft Corporation' {
        Mock -CommandName Get-AuthenticodeSignature -MockWith {
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' } }
        }
        Test-ChSetupSignature -Path 'C:\Stage\ccmsetup.exe' | Should -Be ''
    }
    It 'refuses a signature that is not valid' {
        foreach ($strStatus in 'NotSigned', 'HashMismatch', 'NotTrusted', 'UnknownError') {
            Mock -CommandName Get-AuthenticodeSignature -MockWith {
                [pscustomobject]@{ Status = $strStatus; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation' } }
            }
            Test-ChSetupSignature -Path 'C:\Stage\ccmsetup.exe' | Should -BeLike "*is $strStatus*" -Because $strStatus
        }
    }
    It 'refuses a valid signature of another publisher' {
        foreach ($strSubject in 'CN=Contoso Ltd, O=Contoso', 'CN=Microsoft Corporation Fake, O=Contoso', 'CN=Fake, O=Microsoft Corporation', '') {
            Mock -CommandName Get-AuthenticodeSignature -MockWith { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $strSubject } } }
            Test-ChSetupSignature -Path 'C:\Stage\ccmsetup.exe' | Should -BeLike '*not signed by Microsoft*' -Because $strSubject
        }
    }
    It 'refuses a file whose signature cannot be read' {
        Mock -CommandName Get-AuthenticodeSignature -MockWith { throw 'cannot read' }
        Test-ChSetupSignature -Path 'C:\Stage\ccmsetup.exe' | Should -BeLike '*cannot be read*'
    }
    It 'says in a dry run that a staged file with no valid signature does not run, and starts nothing' {
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
        Mock -CommandName Get-ChSetupFile -MockWith { 'C:\ccmsetup.exe' }
        Mock -CommandName Test-ChSetupSignature -MockWith { 'The signature of ccmsetup.exe is NotSigned.' }
        Mock -CommandName Start-Process
        $objResult = Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $true }
        $objResult.Status | Should -Be 'Issue'
        $objResult.Message | Should -BeLike 'What if: ccmsetup.exe does not run.*NotSigned*'
        Should -Invoke -CommandName Start-Process -Times 0
    }
    It 'runs nothing and stops no service when the file has no valid Microsoft signature' {
        Mock -CommandName Get-ItemProperty
        Mock -CommandName Invoke-CimMethod -MockWith { throw 'no client' }
        Mock -CommandName Get-ChSetupFile -MockWith { 'C:\ccmsetup.exe' }
        Mock -CommandName Test-ChSetupSignature -MockWith { 'The signature of ccmsetup.exe is HashMismatch.' }
        Mock -CommandName Get-ChBusyReason -MockWith { '' }
        Mock -CommandName Stop-ChClientService
        Mock -CommandName Start-Process
        $objResult = Install-ChClient -Settings @{ ManagementPoint = 'mp01'; WhatIf = $false }
        $objResult.Status | Should -Be 'RepairFailed'
        $objResult.Message | Should -BeLike 'Nothing was changed.*HashMismatch*'
        Should -Invoke -CommandName Start-Process -Times 0
        Should -Invoke -CommandName Stop-ChClientService -Times 0
    }
}

Describe 'Time limit of a native command' -ForEach @(
    @{ File = 'Repair-ComponentStore.ps1' }
    @{ File = 'Repair-TimeSync.ps1' }
    @{ File = 'Find-OrphanedInstallerFiles.ps1' }
) {
    BeforeAll {
        $strText = Get-FunctionText -Path (Join-Path -Path $script:strRoot -ChildPath "Scripts\$File") -Name 'Invoke-RepairNative'
        . ([scriptblock]::Create($strText))
        $script:strCmd = Join-Path -Path $env:windir -ChildPath 'System32\cmd.exe'
    }
    It 'rejects a limit outside 1 to 86400 seconds' {
        { Invoke-RepairNative -FilePath $script:strCmd -ArgumentList @('/c', 'exit 0') -TimeoutSeconds 0 } | Should -Throw
        { Invoke-RepairNative -FilePath $script:strCmd -ArgumentList @('/c', 'exit 0') -TimeoutSeconds 86401 } | Should -Throw
    }
    It 'returns the exit code and the output of a command that ends in time' {
        $objResult = Invoke-RepairNative -FilePath $script:strCmd -ArgumentList @('/c', 'echo line one& exit 3') -TimeoutSeconds 30
        $objResult.ExitCode | Should -Be 3
        ($objResult.Output -join ' ') | Should -BeLike '*line one*'
    }
    It 'stops a command that does not end in time, and says so' {
        $objResult = Invoke-RepairNative -FilePath (Join-Path -Path $env:windir -ChildPath 'System32\ping.exe') -ArgumentList @('-n', '60', '127.0.0.1') -TimeoutSeconds 1
        $objResult.ExitCode | Should -Be -1
        ($objResult.Output -join ' ') | Should -BeLike '*did not end in 1 seconds and was stopped*'
    }
}

Describe 'Time limit of the component store repair' {
    It 'has a setting for the long commands, with a limit' {
        $strPath = Join-Path -Path $script:strRoot -ChildPath 'Scripts\Repair-ComponentStore.ps1'
        $objAst = [System.Management.Automation.Language.Parser]::ParseFile($strPath, [ref]$null, [ref]$null)
        $objParam = $objAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'LongCommandMinutes' }
        $objParam | Should -Not -BeNullOrEmpty
        ($objParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateRange' }).Extent.Text | Should -BeLike '*1, 1440*'
    }
}

Describe 'Alternate credential guard' {
    BeforeAll {
        $objSecure = New-Object -TypeName 'System.Security.SecureString'
        $script:Cred = New-Object -TypeName 'System.Management.Automation.PSCredential' -ArgumentList 'LAB\svc', $objSecure
        function Invoke-Gate {
            param([string[]]$Name)
            InModuleScope ClientHealth -Parameters @{ Name = $Name; Cred = $script:Cred } { Test-ClientHealthCredential -ComputerName $Name -Credential $Cred }
        }
    }
    BeforeEach { InModuleScope ClientHealth { Clear-ClientHealthCredentialState } }
    AfterAll { InModuleScope ClientHealth { Clear-ClientHealthCredentialState } }

    It 'knows the text of a refused logon, and not other errors' {
        InModuleScope ClientHealth {
            foreach ($strText in 'Logon failure: unknown user name or bad password.', 'The user name or password is incorrect.', 'account has been locked', '0x8007052E', 'The password has expired') {
                Test-ClientHealthLogonFailureText -Text $strText | Should -BeTrue -Because $strText
            }
            foreach ($strText in 'Access is denied.', 'The server name cannot be resolved.', 'WinRM cannot complete the operation.', 'The network path was not found.', '') {
                Test-ClientHealthLogonFailureText -Text $strText | Should -BeFalse -Because $strText
            }
            foreach ($strText in 'Access is denied.', 'WBEM_E_ACCESS_DENIED', '0x80070005') {
                Test-ClientHealthAccessDeniedText -Text $strText | Should -BeTrue -Because $strText
            }
        }
    }
    It 'treats the short name and the full name of a computer as one target' {
        InModuleScope ClientHealth -Parameters @{ Cred = $script:Cred } {
            (Get-ClientHealthCredentialKey -ComputerName @('PC01.contoso.com.') -Credential $Cred) | Should -Be (Get-ClientHealthCredentialKey -ComputerName @('pc01') -Credential $Cred)
            (Get-ClientHealthCredentialKey -ComputerName @('10.1.2.3') -Credential $Cred) | Should -Not -Be (Get-ClientHealthCredentialKey -ComputerName @('10.9.9.9') -Credential $Cred)
        }
    }
    It 'stops at the first computer that refuses the credential and tries no other computer' {
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { throw 'Logon failure: unknown user name or bad password.' }
        $objGate = Invoke-Gate -Name 'A', 'B', 'C'
        $objGate.Status | Should -Be 'Refused'
        $objGate.ComputerName | Should -Be 'A'
        Should -Invoke -ModuleName ClientHealth -CommandName Invoke-Command -Times 1 -Exactly
    }
    It 'does not stop at one access denied, because a correct account that is no administrator there gets the same answer' {
        $script:intCall = 0
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { $script:intCall++; if ($script:intCall -eq 1) { throw 'Access is denied.' } else { $true } }
        $objGate = Invoke-Gate -Name 'A', 'B', 'C'
        $objGate.Status | Should -Be 'Accepted'
        $objGate.ComputerName | Should -Be 'B'
    }
    It 'stops at the second access denied and tries no third computer' {
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { throw 'Access is denied.' }
        $objGate = Invoke-Gate -Name 'A', 'B', 'C'
        $objGate.Status | Should -Be 'Refused'
        $objGate.ComputerName | Should -Be 'B'
        Should -Invoke -ModuleName ClientHealth -CommandName Invoke-Command -Times 2 -Exactly
    }
    It 'tries the next computer when a computer does not answer for another reason, up to three computers' {
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { throw 'The server name cannot be resolved.' }
        (Invoke-Gate -Name 'A', 'B', 'C', 'D', 'E').Status | Should -Be 'Unknown'
        Should -Invoke -ModuleName ClientHealth -CommandName Invoke-Command -Times 3 -Exactly
    }
    It 'accepts the credential when one computer answers' {
        $script:intCall = 0
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { $script:intCall++; if ($script:intCall -eq 1) { throw 'The network path was not found.' } else { $true } }
        $objGate = Invoke-Gate -Name 'A', 'B', 'C'
        $objGate.Status | Should -Be 'Accepted'
        $objGate.ComputerName | Should -Be 'B'
    }
    It 'remembers a refusal for the same credential object only' {
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { throw 'Access is denied.' }
        $null = Invoke-Gate -Name 'A.contoso.com'
        InModuleScope ClientHealth -Parameters @{ Cred = $script:Cred } {
            Get-ClientHealthRefusedText -ComputerName @('a') -Credential $Cred | Should -BeLike '*Access is denied*'
            $objOther = New-Object -TypeName 'System.Management.Automation.PSCredential' -ArgumentList 'LAB\svc', (New-Object -TypeName 'System.Security.SecureString')
            Get-ClientHealthRefusedText -ComputerName @('a') -Credential $objOther | Should -Be ''
        }
    }
    It 'forgets every refusal with Clear-ClientHealthCredentialState' {
        Mock -ModuleName ClientHealth -CommandName Invoke-Command -MockWith { throw 'Access is denied.' }
        $null = Invoke-Gate -Name 'A'
        InModuleScope ClientHealth { Clear-ClientHealthCredentialState }
        InModuleScope ClientHealth -Parameters @{ Cred = $script:Cred } {
            Get-ClientHealthRefusedText -ComputerName ([string]'A') -Credential $Cred | Should -Be ''
        }
    }

    Context 'In a scan' {
        BeforeEach {
            Mock -ModuleName ClientHealth -CommandName Get-ClientHealthSiteValue -MockWith { @{} }
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -MockWith {
                foreach ($strName in $ComputerName) { [pscustomobject]@{ ComputerName = $strName; Reachable = $true; IsAdmin = $true; PSVersion = '5.1'; Message = ''; Reason = '' } }
            }
            Mock -ModuleName ClientHealth -CommandName Invoke-ClientHealthCheckRun -MockWith {
                foreach ($strName in $ComputerName) { New-ClientHealthResult -ComputerName $strName -Check $Check -Mode 'Check' -Status 'Healthy' -ExitCode 0 -Finding 'Fine.' }
            }
            $script:Check = @([pscustomobject]@{ Id = 'Alpha'; Name = 'Alpha check'; ColumnTitle = 'Alpha'; CanRepair = $false; ManualAction = ''; Available = $true })
        }
        It 'sends the credential to no other computer after a refusal' {
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -MockWith { [pscustomobject]@{ Status = 'Refused'; ComputerName = 'PC1'; Reason = 'Access is denied.' } }
            $arrRow = @(Invoke-ClientHealthScan -ComputerName 'PC1', 'PC2', 'PC3' -Check $script:Check -Credential $script:Cred)
            Should -Invoke -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -Times 0
            Should -Invoke -ModuleName ClientHealth -CommandName Invoke-ClientHealthCheckRun -Times 0
            $arrRow.Count | Should -Be 3
            ($arrRow | Where-Object { $_.ComputerName -eq 'PC1' }).Status | Should -Be 'Error'
            @($arrRow | Where-Object { $_.ComputerName -ne 'PC1' } | ForEach-Object { $_.Status } | Select-Object -Unique) | Should -Be @('NotRun')
        }
        It 'tests one computer first, and then runs on all computers when the credential works' {
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -MockWith { [pscustomobject]@{ Status = 'Accepted'; ComputerName = 'PC1'; Reason = '' } }
            $arrRow = @(Invoke-ClientHealthScan -ComputerName 'PC1', 'PC2' -Check $script:Check -Credential $script:Cred)
            Should -Invoke -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -Times 1 -Exactly
            Should -Invoke -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -Times 1 -Exactly
            @($arrRow | Where-Object { $_.CheckId -eq 'Alpha' }).Count | Should -Be 2
        }
        It 'does not test the credential first when there is no credential or only one computer' {
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthCredential
            $null = Invoke-ClientHealthScan -ComputerName 'PC1', 'PC2' -Check $script:Check
            $null = Invoke-ClientHealthScan -ComputerName (Get-TestName 'PC1') -Check $script:Check -Credential $script:Cred
            Should -Invoke -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -Times 0
        }
        It 'does not try a computer again that refused this credential, in the next scan' {
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -MockWith { [pscustomobject]@{ Status = 'Unknown'; ComputerName = ''; Reason = '' } }
            InModuleScope ClientHealth -Parameters @{ Cred = $script:Cred } { Register-ClientHealthRefusal -ComputerName @('PC1') -Credential $Cred -Text 'Access is denied.' }
            $arrRow = @(Invoke-ClientHealthScan -ComputerName 'PC1', 'PC2' -Check $script:Check -Credential $script:Cred)
            ($arrRow | Where-Object { $_.ComputerName -eq 'PC1' }).Status | Should -Be 'NotRun'
            ($arrRow | Where-Object { $_.ComputerName -eq 'PC1' }).Finding | Should -BeLike '*refused the alternate credential earlier*'
            Should -Invoke -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -Times 1 -Exactly -ParameterFilter { @($ComputerName) -notcontains 'PC1' }
        }
        It 'remembers a computer whose connection test shows a refused logon' {
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthCredential -MockWith { [pscustomobject]@{ Status = 'Accepted'; ComputerName = 'PC1'; Reason = '' } }
            Mock -ModuleName ClientHealth -CommandName Test-ClientHealthConnection -MockWith {
                @([pscustomobject]@{ ComputerName = 'PC2'; Reachable = $false; IsAdmin = $false; PSVersion = ''; Message = 'WinRM did not answer.'; Reason = 'Logon failure: the user name or password is incorrect.' })
            }
            $null = Invoke-ClientHealthScan -ComputerName 'PC1', 'PC2' -Check $script:Check -Credential $script:Cred
            InModuleScope ClientHealth -Parameters @{ Cred = $script:Cred } { Get-ClientHealthRefusedText -ComputerName @('PC2') -Credential $Cred | Should -BeLike '*password is incorrect*' }
        }
    }
}

Describe 'Session options' {
    It 'limits the time that a connection can take to open' {
        InModuleScope ClientHealth {
            (New-ClientHealthSessionOption).OpenTimeout.TotalMilliseconds | Should -Be 30000
        }
    }
}

Describe 'Update source check' {
    BeforeAll {
        $blockTest = (Get-TestCheck -File '46-UpdateSource.check.ps1').Test
        foreach ($strName in 'Test-ChUpdateSource', 'Get-ChShownText') {
            . ([scriptblock]::Create((Get-CheckFunctionText -Block $blockTest -Name $strName)))
        }
    }
    It 'accepts a web address of a software update point' {
        Set-Variable -Name Settings -Value @{} -Scope Local
        foreach ($strUrl in 'http://sup01.contoso.com:8530', 'https://sup01.contoso.com:8531', 'http://sup01') {
            Test-ChUpdateSource -Url $strUrl | Should -Be '' -Because $strUrl
        }
    }
    It 'refuses a value that is not an http or https address' {
        Set-Variable -Name Settings -Value @{} -Scope Local
        foreach ($strUrl in 'ftp://sup01', 'file://sup01/share', '\\sup01\share', 'sup01', '', 'http://sup01/a b', "http://sup01`r`nX") {
            Test-ChUpdateSource -Url $strUrl | Should -Not -Be '' -Because $strUrl
        }
    }
    It 'refuses a user name, a query and a fragment' {
        Set-Variable -Name Settings -Value @{} -Scope Local
        foreach ($strUrl in 'http://user:pw@sup01', 'http://sup01/?a=1', 'http://sup01/#x') {
            Test-ChUpdateSource -Url $strUrl | Should -BeLike '*user name, a query or a fragment*' -Because $strUrl
        }
    }
    It 'keeps to the allowed hosts and to https when the settings say so' {
        Set-Variable -Name Settings -Value @{ AllowedUpdateHost = @('*.contoso.com'); RequireHttps = $true } -Scope Local
        Test-ChUpdateSource -Url 'https://sup01.contoso.com' | Should -Be ''
        Test-ChUpdateSource -Url 'https://sup01.example.com' | Should -BeLike '*AllowedUpdateHost*'
        Test-ChUpdateSource -Url 'http://sup01.contoso.com' | Should -BeLike '*not https*'
    }
    It 'shows a text with no control characters and at most 100 characters' {
        (Get-ChShownText -Text ("a`r`nb" + ('x' * 200))).Length | Should -Be 100
        Get-ChShownText -Text "a`r`nb" | Should -Be 'a??b'
    }
}

Describe 'Text of a CSV cell' {
    It 'puts a quote before text that a spreadsheet runs as a formula and keeps number text' {
        $strPath = Join-Path -Path $TestDrive -ChildPath 'csv-cells.csv'
        $arrRow = @(
            [pscustomobject]@{ A = '=cmd'; B = '@SUM(A1)'; C = '+1+1'; D = '-5'; E = 'Healthy'; F = 5; G = '-cmd' }
            [pscustomobject]@{ A = "`t=1"; B = $null; C = '+SUM(A1)'; D = '-2.5'; E = 'x=y'; F = 6; G = '' }
        )
        Export-SuiteCsv -InputObject $arrRow -Path $strPath
        $arrBack = @(Import-Csv -LiteralPath $strPath)
        $arrBack[0].A | Should -Be "'=cmd"
        $arrBack[0].B | Should -Be "'@SUM(A1)"
        $arrBack[0].C | Should -Be "'+1+1"
        $arrBack[0].D | Should -Be '-5'
        $arrBack[0].E | Should -Be 'Healthy'
        $arrBack[0].F | Should -Be '5'
        $arrBack[0].G | Should -Be "'-cmd"
        $arrBack[1].A | Should -Be "'`t=1"
        $arrBack[1].C | Should -Be "'+SUM(A1)"
        $arrBack[1].D | Should -Be '-2.5'
    }
    It 'protects the file that the report writes, writes a byte order mark and replaces an existing file' {
        $strFile = Join-Path -Path $TestDrive -ChildPath 'csv-report.csv'
        Set-Content -LiteralPath $strFile -Value 'old content' -Encoding ASCII
        $objRow = New-ClientHealthResult -ComputerName (Get-TestName 'PC1') -CheckId 'Alpha' -CheckName 'Alpha' -Status 'Issue' -ExitCode 1 -Finding '=HYPERLINK("http://x","y")'
        $null = Export-ClientHealthReport -Result @($objRow) -Path $strFile -Format 'Csv'
        $strText = Get-Content -LiteralPath $strFile -Raw
        $strText | Should -Match "'=HYPERLINK"
        $strText | Should -Not -Match ',"=HYPERLINK'
        $strText | Should -Not -Match 'old content'
        $arrByte = [System.IO.File]::ReadAllBytes($strFile)
        ('{0:X2}{1:X2}{2:X2}' -f $arrByte[0], $arrByte[1], $arrByte[2]) | Should -Be 'EFBBBF'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter 'csv-report.csv.*.tmp').Count | Should -Be 0
    }
}

Describe 'Manifest of the orphan script' {
    BeforeAll {
        $script:strOrphan = Join-Path -Path $script:strRoot -ChildPath 'Scripts\Find-OrphanedInstallerFiles.ps1'
        $script:arrManifestFunction = @('ConvertTo-RepairCsvText', 'ConvertTo-RepairCsvLine', 'Read-RepairManifest', 'Write-RepairManifest', 'Move-RepairOrphan', 'Remove-RepairCreatedFolder')
        foreach ($strName in $script:arrManifestFunction) {
            . ([scriptblock]::Create((Get-FunctionText -Path $script:strOrphan -Name $strName)))
        }
        $script:arrColumn = @('OriginalPath', 'MovedPath', 'SizeMB', 'Title', 'Subject', 'Author', 'MovedAt')
        function New-TestManifestRow {
            param([string]$Name = '1a2b3c.msi', [object]$SizeMB = 12.34, [string]$Title = 'Installation Database', [string]$Subject = 'Product', [string]$Author = 'Vendor')
            return [pscustomobject][ordered]@{
                OriginalPath = ('C:\Windows\Installer\{0}' -f $Name)
                MovedPath = ('C:\Windows\Logs\WindowsRepair\InstallerOrphans\{0}' -f $Name)
                SizeMB = $SizeMB
                Title = $Title
                Subject = $Subject
                Author = $Author
                MovedAt = '2026-12-23T10:00:00'
            }
        }
        # Stand-in for the log function of the script: the test reads the lines.
        function Write-RepairLog {
            param([string]$Message, [string]$Level = 'Info')
            if ($null -ne $script:listLog) { $script:listLog.Add(('{0}: {1}' -f $Level, $Message)) }
        }
        # A file in the source folder of the test and the object that the script makes for an orphan.
        function New-TestOrphan {
            param([string]$Name, [string]$Title = '', [string]$Subject = '', [string]$Author = '')
            $strPath = Join-Path -Path $script:strSource -ChildPath $Name
            Set-Content -LiteralPath $strPath -Value 'x' -Encoding ASCII
            return [pscustomobject][ordered]@{ Name = $Name; Path = $strPath; SizeMB = 1.5; LastWriteTime = (Get-Date); Title = $Title; Subject = $Subject; Author = $Author }
        }
        function Get-TestTempFile {
            param([string]$Folder)
            return @(Get-ChildItem -LiteralPath $Folder -Force | Where-Object { $_.Name -like '*.tmp' })
        }
    }

    Context 'Text of a cell' {
        It 'puts an apostrophe before <Label>' -ForEach @(
            @{ Label = 'a text that starts with ='; Text = '=cmd|'' /C calc''!A0' }
            @{ Label = 'a text that starts with +'; Text = '+1+1' }
            @{ Label = 'a text that starts with -'; Text = '-cmd' }
            @{ Label = 'a text that starts with two -'; Text = '--help' }
            @{ Label = 'a text that starts with @'; Text = '@SUM(A1)' }
            @{ Label = 'a text that starts with a tab'; Text = "`t=1" }
            @{ Label = 'a plain text that starts with a tab'; Text = "`tplain" }
            @{ Label = 'a text that starts with a carriage return'; Text = "`rplain" }
            @{ Label = 'a text that starts with a line feed'; Text = "`n=1" }
            @{ Label = 'a formula after spaces'; Text = '  =1+1' }
            @{ Label = 'a number with a formula after it'; Text = '-5+cmd' }
            @{ Label = 'a lone +'; Text = '+' }
        ) {
            ConvertTo-RepairCsvText -Value $Text | Should -BeExactly ("'" + $Text)
        }

        It 'keeps <Label> as it is' -ForEach @(
            @{ Label = 'a lone -'; Text = '-' }
            @{ Label = 'a lone - between spaces'; Text = ' - ' }
            @{ Label = 'the number text -5'; Text = '-5' }
            @{ Label = 'the number text +1.5'; Text = '+1.5' }
            @{ Label = 'the number text -2.5e3'; Text = '-2.5e3' }
            @{ Label = 'the number text -.5'; Text = '-.5' }
            @{ Label = 'a plain text'; Text = 'Installation Database' }
            @{ Label = 'a text with = in the middle'; Text = 'x=y' }
            @{ Label = 'an empty text'; Text = '' }
            @{ Label = 'spaces only'; Text = '   ' }
            @{ Label = 'a path'; Text = 'C:\Windows\Installer\1a2b3c.msi' }
            @{ Label = 'a UNC path'; Text = '\\server\share\InstallerOrphans\1a2b3c.msi' }
            @{ Label = 'a text that has the apostrophe already'; Text = "'=cmd" }
        ) {
            ConvertTo-RepairCsvText -Value $Text | Should -BeExactly $Text
        }

        It 'keeps a number as a number' {
            $objInt = ConvertTo-RepairCsvText -Value (-5)
            $objInt | Should -BeOfType ([int])
            $objInt | Should -Be -5
            $objDouble = ConvertTo-RepairCsvText -Value ([double]12.34)
            $objDouble | Should -BeOfType ([double])
            $objDouble | Should -Be 12.34
            ConvertTo-RepairCsvText -Value $null | Should -BeNullOrEmpty
        }
    }

    Context 'Lines of the manifest' {
        It 'writes the header first and one line for each row' {
            $arrLine = @(ConvertTo-RepairCsvLine -Row @((New-TestManifestRow), (New-TestManifestRow -Name '2b.msp')))
            $arrLine.Count | Should -Be 3
            $arrLine[0] | Should -Be '"OriginalPath","MovedPath","SizeMB","Title","Subject","Author","MovedAt"'
            $arrLine[1] | Should -BeLike '"C:\Windows\Installer\1a2b3c.msi","C:\Windows\Logs\WindowsRepair\InstallerOrphans\1a2b3c.msi",*'
        }
        It 'writes nothing for no row' {
            @(ConvertTo-RepairCsvLine -Row @()).Count | Should -Be 0
        }
        It 'makes the summary text of a package safe and keeps the paths and the size' {
            $objRow = New-TestManifestRow -Title '=HYPERLINK("http://x","y")' -Subject '@SUM(A1)' -Author '-'
            $strFile = Join-Path -Path $TestDrive -ChildPath 'lines-safe.csv'
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row @($objRow)) -Path $strFile
            $arrBack = @(Import-Csv -LiteralPath $strFile)
            $arrBack.Count | Should -Be 1
            $arrBack[0].Title | Should -BeExactly "'=HYPERLINK(`"http://x`",`"y`")"
            $arrBack[0].Subject | Should -BeExactly "'@SUM(A1)"
            $arrBack[0].Author | Should -BeExactly '-'
            $arrBack[0].OriginalPath | Should -BeExactly $objRow.OriginalPath
            $arrBack[0].MovedPath | Should -BeExactly $objRow.MovedPath
            $arrBack[0].SizeMB | Should -Match '\A12[.,]34\z'
            [System.IO.File]::ReadAllText($strFile) | Should -Not -Match ',"[=@]'
        }
        It 'keeps a text with a line break in one row' {
            $strFile = Join-Path -Path $TestDrive -ChildPath 'lines-break.csv'
            $arrRow = @((New-TestManifestRow -Title "first`r`n=second"), (New-TestManifestRow -Name '2b.msp'))
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row $arrRow) -Path $strFile
            $arrBack = @(Import-Csv -LiteralPath $strFile)
            $arrBack.Count | Should -Be 2
            $arrBack[0].Title | Should -BeExactly "first`r`n=second"
            $arrBack[1].OriginalPath | Should -BeExactly 'C:\Windows\Installer\2b.msp'
        }
    }

    Context 'Write of the manifest' {
        BeforeEach {
            $script:strFolder = Join-Path -Path $TestDrive -ChildPath ('manifest-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $script:strFolder -ItemType Directory)
            $script:strFile = Join-Path -Path $script:strFolder -ChildPath 'InstallerOrphans.csv'
        }
        It 'creates the file with a byte order mark and leaves no temporary file' {
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row @(New-TestManifestRow)) -Path $script:strFile
            $arrByte = [System.IO.File]::ReadAllBytes($script:strFile)
            ('{0:X2}{1:X2}{2:X2}' -f $arrByte[0], $arrByte[1], $arrByte[2]) | Should -Be 'EFBBBF'
            [System.IO.File]::ReadAllText($script:strFile).EndsWith("`r`n") | Should -BeTrue
            @(Import-Csv -LiteralPath $script:strFile).Count | Should -Be 1
            @(Get-TestTempFile -Folder $script:strFolder).Count | Should -Be 0
            @(Get-ChildItem -LiteralPath $script:strFolder -Force).Count | Should -Be 1
        }
        It 'replaces a file that exists and leaves no temporary file' {
            Set-Content -LiteralPath $script:strFile -Value 'old content' -Encoding ASCII
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row @((New-TestManifestRow), (New-TestManifestRow -Name '2b.msp'))) -Path $script:strFile
            [System.IO.File]::ReadAllText($script:strFile) | Should -Not -Match 'old content'
            @(Import-Csv -LiteralPath $script:strFile).Count | Should -Be 2
            @(Get-ChildItem -LiteralPath $script:strFolder -Force).Count | Should -Be 1
        }
        It 'keeps the old file whole and removes the temporary file when the file cannot be replaced' {
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row @(New-TestManifestRow)) -Path $script:strFile
            $strBefore = [System.IO.File]::ReadAllText($script:strFile)
            $objLock = [System.IO.File]::Open($script:strFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            try {
                { Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row @((New-TestManifestRow), (New-TestManifestRow -Name '2b.msp'))) -Path $script:strFile } | Should -Throw
            } finally {
                $objLock.Dispose()
            }
            [System.IO.File]::ReadAllText($script:strFile) | Should -BeExactly $strBefore
            @(Get-TestTempFile -Folder $script:strFolder).Count | Should -Be 0
        }
        It 'throws and leaves no file when the folder does not exist' {
            $strMissing = Join-Path -Path $script:strFolder -ChildPath 'none\InstallerOrphans.csv'
            { Write-RepairManifest -Line @('"A"', '"1"') -Path $strMissing } | Should -Throw
            Test-Path -LiteralPath (Split-Path -Path $strMissing -Parent) | Should -BeFalse
        }
        It 'writes nothing for no line' {
            Write-RepairManifest -Line @() -Path $script:strFile
            Test-Path -LiteralPath $script:strFile | Should -BeFalse
        }
    }

    Context 'Manifest of an earlier run' {
        BeforeEach {
            $script:strFolder = Join-Path -Path $TestDrive -ChildPath ('earlier-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $script:strFolder -ItemType Directory)
            $script:strFile = Join-Path -Path $script:strFolder -ChildPath 'InstallerOrphans.csv'
        }
        It 'gives no row when there is no manifest' {
            @(Read-RepairManifest -Path $script:strFile -Column $script:arrColumn).Count | Should -Be 0
        }
        It 'gives no row for an empty manifest' {
            [System.IO.File]::WriteAllText($script:strFile, '')
            @(Read-RepairManifest -Path $script:strFile -Column $script:arrColumn).Count | Should -Be 0
        }
        It 'reads the rows that Export-Csv appended, with the text as it is in the file' {
            New-TestManifestRow -Name 'old1.msi' -Title '=cmd' | Export-Csv -LiteralPath $script:strFile -Append -NoTypeInformation -Encoding UTF8
            New-TestManifestRow -Name 'old2.msp' -Title 'Patch' | Export-Csv -LiteralPath $script:strFile -Append -NoTypeInformation -Encoding UTF8
            $arrOld = @(Read-RepairManifest -Path $script:strFile -Column $script:arrColumn)
            $arrOld.Count | Should -Be 2
            $arrOld[0].Title | Should -BeExactly '=cmd'
            $arrOld[0].OriginalPath | Should -BeExactly 'C:\Windows\Installer\old1.msi'
            $arrOld[1].MovedPath | Should -BeExactly 'C:\Windows\Logs\WindowsRepair\InstallerOrphans\old2.msp'
        }
        It 'reads the columns of the script only, and gives an empty text for a column that is missing' {
            [System.IO.File]::WriteAllText($script:strFile, ("`"MovedPath`",`"Other`",`"OriginalPath`"`r`n`"D:\Orphans\a.msi`",`"=x`",`"C:\Windows\Installer\a.msi`"`r`n"))
            $arrOld = @(Read-RepairManifest -Path $script:strFile -Column $script:arrColumn)
            $arrOld.Count | Should -Be 1
            @($arrOld[0].PSObject.Properties | ForEach-Object { $_.Name }) | Should -Be $script:arrColumn
            $arrOld[0].OriginalPath | Should -BeExactly 'C:\Windows\Installer\a.msi'
            $arrOld[0].MovedPath | Should -BeExactly 'D:\Orphans\a.msi'
            $arrOld[0].Title | Should -BeExactly ''
        }
        It 'reads a manifest that has no byte order mark as UTF-8' {
            $strName = 'Ger' + [char]0x00E4 + 't.msi'
            $strText = "`"OriginalPath`",`"MovedPath`"`r`n`"C:\Windows\Installer\$strName`",`"D:\Orphans\$strName`"`r`n"
            [System.IO.File]::WriteAllText($script:strFile, $strText, (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
            $arrOld = @(Read-RepairManifest -Path $script:strFile -Column $script:arrColumn)
            $arrOld[0].OriginalPath | Should -BeExactly ('C:\Windows\Installer\' + $strName)
        }
        It 'throws when the manifest cannot be read' {
            New-TestManifestRow | Export-Csv -LiteralPath $script:strFile -NoTypeInformation -Encoding UTF8
            $objLock = [System.IO.File]::Open($script:strFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try {
                { Read-RepairManifest -Path $script:strFile -Column $script:arrColumn } | Should -Throw
            } finally {
                $objLock.Dispose()
            }
        }
    }

    Context 'Move of the orphans' {
        BeforeEach {
            $strBase = Join-Path -Path $TestDrive -ChildPath ('move-' + [guid]::NewGuid().ToString('N'))
            $script:strSource = Join-Path -Path $strBase -ChildPath 'Installer'
            $script:strFolder = Join-Path -Path $strBase -ChildPath 'Orphans'
            [void](New-Item -Path $script:strSource -ItemType Directory)
            [void](New-Item -Path $script:strFolder -ItemType Directory)
            $script:strFile = Join-Path -Path $script:strFolder -ChildPath 'InstallerOrphans.csv'
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            # A handle that lets other handles read the manifest and stops a replace or a delete of it.
            $script:objHold = $null
            $script:arrOrphan = @(
                (New-TestOrphan -Name 'a1.msi' -Title '=cmd|'' /C calc''!A0' -Subject '-' -Author '@vendor')
                (New-TestOrphan -Name 'b2.msp' -Title 'Patch' -Subject '+1+1' -Author 'Vendor')
                (New-TestOrphan -Name 'c3.msi' -Title 'Installation Database' -Subject 'Product' -Author 'Vendor')
            )
        }
        AfterEach {
            if ($null -ne $script:objHold) {
                $script:objHold.Dispose()
                $script:objHold = $null
            }
        }
        It 'moves each file and writes one row for it, with safe text, the size as a number and the move time' {
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 3
            $objOut.Failed | Should -Be 0
            $objOut.Stopped | Should -Be ''
            @(Get-ChildItem -LiteralPath $script:strSource -Force).Count | Should -Be 0
            @(Get-ChildItem -LiteralPath $script:strFolder -Force | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('a1.msi', 'b2.msp', 'c3.msi', 'InstallerOrphans.csv')
            $arrBack = @(Import-Csv -LiteralPath $script:strFile)
            $arrBack.Count | Should -Be 3
            $arrBack[0].OriginalPath | Should -BeExactly (Join-Path -Path $script:strSource -ChildPath 'a1.msi')
            $arrBack[0].MovedPath | Should -BeExactly (Join-Path -Path $script:strFolder -ChildPath 'a1.msi')
            $arrBack[0].Title | Should -BeExactly "'=cmd|' /C calc'!A0"
            $arrBack[0].Subject | Should -BeExactly '-'
            $arrBack[0].Author | Should -BeExactly "'@vendor"
            $arrBack[1].Subject | Should -BeExactly "'+1+1"
            $arrBack[2].Title | Should -BeExactly 'Installation Database'
            $arrBack[0].SizeMB | Should -Match '\A1[.,]5\z'
            foreach ($objRow in $arrBack) { $objRow.MovedAt | Should -Match '\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\z' }
            [System.IO.File]::ReadAllText($script:strFile) | Should -Not -Match ',"[=@+]'
            @($script:listLog | Where-Object { $_ -like 'Info: Moved *' }).Count | Should -Be 3
        }
        It 'has a row for every file in the manifest before the first file moves' {
            $script:listSeen = New-Object -TypeName 'System.Collections.Generic.List[int]'
            Mock -CommandName Move-Item -MockWith {
                $script:listSeen.Add(@(Import-Csv -LiteralPath $script:strFile).Count)
                [System.IO.File]::Move([string]@($LiteralPath)[0], [string]$Destination)
            }
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 3
            $script:listSeen.ToArray() | Should -Be @(3, 3, 3)
        }
        It 'keeps the rows of an earlier run, makes their text safe and writes the header once' {
            New-TestManifestRow -Name 'old1.msi' -Title '=cmd' | Export-Csv -LiteralPath $script:strFile -Append -NoTypeInformation -Encoding UTF8
            New-TestManifestRow -Name 'old2.msp' -Title 'Patch' | Export-Csv -LiteralPath $script:strFile -Append -NoTypeInformation -Encoding UTF8
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 3
            $arrBack = @(Import-Csv -LiteralPath $script:strFile)
            @($arrBack | ForEach-Object { [System.IO.Path]::GetFileName($_.OriginalPath) }) | Should -Be @('old1.msi', 'old2.msp', 'a1.msi', 'b2.msp', 'c3.msi')
            $arrBack[0].Title | Should -BeExactly "'=cmd"
            $arrBack[0].OriginalPath | Should -BeExactly 'C:\Windows\Installer\old1.msi'
            $arrBack[0].MovedPath | Should -BeExactly 'C:\Windows\Logs\WindowsRepair\InstallerOrphans\old1.msi'
            $arrBack[0].MovedAt | Should -BeExactly '2026-12-23T10:00:00'
            $arrBack[1].Title | Should -BeExactly 'Patch'
            @([System.IO.File]::ReadAllLines($script:strFile) | Where-Object { $_ -like '"OriginalPath",*' }).Count | Should -Be 1
        }
        It 'removes the row of a file that did not move, and counts it as failed' {
            Set-Content -LiteralPath (Join-Path -Path $script:strFolder -ChildPath 'b2.msp') -Value 'other file' -Encoding ASCII
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 2
            $objOut.Failed | Should -Be 1
            $objOut.Stopped | Should -Be ''
            Test-Path -LiteralPath (Join-Path -Path $script:strSource -ChildPath 'b2.msp') | Should -BeTrue
            @(Import-Csv -LiteralPath $script:strFile | ForEach-Object { [System.IO.Path]::GetFileName($_.OriginalPath) }) | Should -Be @('a1.msi', 'c3.msi')
            @($script:listLog | Where-Object { $_ -like 'Error: Move failed for *b2.msp*' }).Count | Should -Be 1
        }
        It 'leaves no manifest when no file moved and there is no earlier row' {
            Mock -CommandName Move-Item -MockWith { throw 'in use' }
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 0
            $objOut.Failed | Should -Be 3
            Test-Path -LiteralPath $script:strFile | Should -BeFalse
            @(Get-ChildItem -LiteralPath $script:strFolder -Force).Count | Should -Be 0
        }
        It 'keeps the earlier rows only when no file moved' {
            New-TestManifestRow -Name 'old1.msi' | Export-Csv -LiteralPath $script:strFile -Append -NoTypeInformation -Encoding UTF8
            Mock -CommandName Move-Item -MockWith { throw 'in use' }
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Failed | Should -Be 3
            @(Import-Csv -LiteralPath $script:strFile | ForEach-Object { [System.IO.Path]::GetFileName($_.OriginalPath) }) | Should -Be @('old1.msi')
        }
        It 'moves no file when the manifest of an earlier run cannot be read' {
            New-TestManifestRow -Name 'old1.msi' | Export-Csv -LiteralPath $script:strFile -NoTypeInformation -Encoding UTF8
            $objLock = [System.IO.File]::Open($script:strFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try {
                $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            } finally {
                $objLock.Dispose()
            }
            $objOut.Stopped | Should -BeLike 'the manifest * of an earlier run cannot be read.*'
            $objOut.Moved | Should -Be 0
            $objOut.Failed | Should -Be 0
            @(Get-ChildItem -LiteralPath $script:strSource -Force).Count | Should -Be 3
            @(Get-ChildItem -LiteralPath $script:strFolder -Force).Count | Should -Be 1
        }
        It 'moves no file when the manifest cannot be written' {
            New-TestManifestRow -Name 'old1.msi' | Export-Csv -LiteralPath $script:strFile -NoTypeInformation -Encoding UTF8
            $strBefore = [System.IO.File]::ReadAllText($script:strFile)
            $script:objHold = [System.IO.File]::Open($script:strFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $script:objHold.Dispose()
            $script:objHold = $null
            $objOut.Stopped | Should -BeLike 'the manifest * cannot be written.*'
            $objOut.Moved | Should -Be 0
            @(Get-ChildItem -LiteralPath $script:strSource -Force).Count | Should -Be 3
            [System.IO.File]::ReadAllText($script:strFile) | Should -BeExactly $strBefore
            @(Get-ChildItem -LiteralPath $script:strFolder -Force).Count | Should -Be 1
        }
        It 'moves no file while another run holds the lock file of the folder' {
            $objLock = [System.IO.File]::Open(($script:strFile + '.lock'), [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try {
                $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            } finally {
                $objLock.Dispose()
            }
            $objOut.Stopped | Should -BeLike 'another run uses the folder *'
            $objOut.Moved | Should -Be 0
            @(Get-ChildItem -LiteralPath $script:strSource -Force).Count | Should -Be 3
            Test-Path -LiteralPath $script:strFile | Should -BeFalse
        }
        It 'removes its lock file' {
            $null = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            Test-Path -LiteralPath ($script:strFile + '.lock') | Should -BeFalse
            @(Get-TestTempFile -Folder $script:strFolder).Count | Should -Be 0
        }
        It 'keeps the row of each moved file and writes a warning when the last write fails' {
            Mock -CommandName Move-Item -MockWith {
                [System.IO.File]::Move([string]@($LiteralPath)[0], [string]$Destination)
                if ($null -eq $script:objHold) {
                    $script:objHold = [System.IO.File]::Open($script:strFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                }
            }
            $objOut = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            $script:objHold.Dispose()
            $script:objHold = $null
            $objOut.Moved | Should -Be 3
            $objOut.Failed | Should -Be 0
            $objOut.Stopped | Should -Be ''
            $arrBack = @(Import-Csv -LiteralPath $script:strFile)
            @($arrBack | ForEach-Object { [System.IO.Path]::GetFileName($_.MovedPath) }) | Should -Be @('a1.msi', 'b2.msp', 'c3.msi')
            foreach ($objRow in $arrBack) { Test-Path -LiteralPath $objRow.MovedPath -PathType Leaf | Should -BeTrue }
            @($script:listLog | Where-Object { $_ -like 'Warning: The manifest * was not written again:*' }).Count | Should -Be 1
            @(Get-TestTempFile -Folder $script:strFolder).Count | Should -Be 0
        }
        It 'keeps the row of a file that is in the folder after a move that stopped in the middle, and counts it as failed' {
            Mock -CommandName Move-Item -MockWith {
                [System.IO.File]::Copy([string]@($LiteralPath)[0], [string]$Destination)
                throw 'the source cannot be removed'
            }
            $objOut = Move-RepairOrphan -Orphan @($script:arrOrphan[0]) -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 0
            $objOut.Failed | Should -Be 1
            Test-Path -LiteralPath (Join-Path -Path $script:strSource -ChildPath 'a1.msi') | Should -BeTrue
            $arrBack = @(Import-Csv -LiteralPath $script:strFile)
            $arrBack.Count | Should -Be 1
            $arrBack[0].MovedPath | Should -BeExactly (Join-Path -Path $script:strFolder -ChildPath 'a1.msi')
            $arrBack[0].MovedAt | Should -BeExactly ''
        }
        It 'removes an earlier row that has no move time and no file in the folder' {
            $strKept = Join-Path -Path $script:strFolder -ChildPath 'kept.msi'
            Set-Content -LiteralPath $strKept -Value 'x' -Encoding ASCII
            $arrEarlier = @(
                [pscustomobject][ordered]@{ OriginalPath = 'C:\Windows\Installer\gone.msi'; MovedPath = (Join-Path -Path $script:strFolder -ChildPath 'gone.msi'); SizeMB = 1; Title = 't'; Subject = 's'; Author = 'a'; MovedAt = '' }
                [pscustomobject][ordered]@{ OriginalPath = 'C:\Windows\Installer\kept.msi'; MovedPath = $strKept; SizeMB = 1; Title = 't'; Subject = 's'; Author = 'a'; MovedAt = '' }
                (New-TestManifestRow -Name 'old1.msi')
            )
            Write-RepairManifest -Line @(ConvertTo-RepairCsvLine -Row $arrEarlier) -Path $script:strFile
            $objOut = Move-RepairOrphan -Orphan @($script:arrOrphan[0]) -MoveTo $script:strFolder -Manifest $script:strFile
            $objOut.Moved | Should -Be 1
            @(Import-Csv -LiteralPath $script:strFile | ForEach-Object { [System.IO.Path]::GetFileName($_.OriginalPath) }) | Should -Be @('kept.msi', 'old1.msi', 'a1.msi')
        }
        It 'writes rows that the restore accepts: full paths with no added character' {
            $null = Move-RepairOrphan -Orphan $script:arrOrphan -MoveTo $script:strFolder -Manifest $script:strFile
            foreach ($objRow in @(Import-Csv -LiteralPath $script:strFile)) {
                [System.IO.Path]::GetFullPath($objRow.OriginalPath) | Should -BeExactly $objRow.OriginalPath
                [System.IO.Path]::GetDirectoryName($objRow.OriginalPath) | Should -BeExactly $script:strSource
                $objRow.MovedPath.StartsWith(($script:strFolder.TrimEnd('\') + '\'), [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
                Test-Path -LiteralPath $objRow.MovedPath -PathType Leaf | Should -BeTrue
            }
        }
    }

    Context 'The script on a computer with no suite module' {
        BeforeAll {
            $script:objOrphanAst = [System.Management.Automation.Language.Parser]::ParseFile($script:strOrphan, [ref]$null, [ref]$null)
            $script:strOrphanText = [System.IO.File]::ReadAllText($script:strOrphan)
            # The statements of the script that set up the move folder: from the list of created folders to the end of the try
            # statement whose catch reports a folder that is not safe.
            function Get-TestFolderSetupText {
                $objFirst = $script:objOrphanAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) -and ($Node.Left.Extent.Text -eq '$listCreated') }, $true)
                $objTry = $script:objOrphanAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.TryStatementAst]) -and ($Node.CatchClauses.Count -eq 1) -and ($Node.CatchClauses[0].Extent.Text -match 'is not safe\. \{1\} Use a folder') }, $true)
                return $objFirst.Extent.StartScriptPosition.GetFullScript().Substring($objFirst.Extent.StartOffset, ($objTry.Extent.EndOffset - $objFirst.Extent.StartOffset))
            }
        }
        It 'writes the manifest with its own functions and not with Export-Csv' {
            $script:strOrphanText | Should -Not -Match 'Export-Csv'
            $script:strOrphanText | Should -Not -Match 'SuiteCommon|Export-SuiteCsv|ConvertTo-SuiteCsvSafeValue|Import-Module'
            @($script:objOrphanAst.FindAll({ param($Node) ($Node -is [System.Management.Automation.Language.CommandAst]) -and ($Node.GetCommandName() -eq 'Write-RepairManifest') }, $true)).Count | Should -Be 2
        }
        It 'moves the orphans only with Move-RepairOrphan' {
            @($script:objOrphanAst.FindAll({ param($Node) ($Node -is [System.Management.Automation.Language.CommandAst]) -and ($Node.GetCommandName() -eq 'Move-RepairOrphan') }, $true)).Count | Should -Be 1
            $script:strOrphanText | Should -Match 'Move-RepairOrphan -Orphan \$listOrphan\.ToArray\(\) -MoveTo \$strMoveTo -Manifest \$strManifest'
            $script:strOrphanText | Should -Not -Match 'Move-Item -LiteralPath \$objOrphan'
        }
        It 'removes the folders that the run created when no file moved' {
            # The statement of the script that follows the move runs here, with the variables that the script has at that place.
            $objIf = $script:objOrphanAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.IfStatementAst]) -and ($Node.Clauses[0].Item1.Extent.Text -match 'objMove\.Stopped') }, $true)
            $objIf | Should -Not -BeNullOrEmpty
            $strOuter = Join-Path -Path $TestDrive -ChildPath ('stop-' + [guid]::NewGuid().ToString('N'))
            $strInner = Join-Path -Path $strOuter -ChildPath 'InstallerOrphans'
            [void](New-Item -Path $strInner -ItemType Directory)
            Set-Content -LiteralPath (Join-Path -Path $strInner -ChildPath 'InstallerOrphans.csv.lock') -Value '' -Encoding ASCII
            $strToken = [guid]::NewGuid().ToString('N')
            Set-Content -LiteralPath (Join-Path -Path $strInner -ChildPath ('InstallerOrphans.csv.{0}.tmp' -f $strToken)) -Value 'x' -Encoding ASCII
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $listCreated = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $listCreated.Add($strOuter)
            $listCreated.Add($strInner)
            $objMove = [pscustomobject]@{ Moved = 0; Failed = 0; Stopped = 'the manifest cannot be written.' }
            $objResult = [pscustomobject]@{ Status = 'Healthy'; ExitCode = 0; Message = '' }
            $strSummary = '1 orphan, 1 MB. 0 missing packages.'
            # The statement reads these variables by name.
            $null = $objMove, $objResult, $strSummary, $listCreated, $strToken
            $objBack = & ([scriptblock]::Create($objIf.Extent.Text))
            $objBack.Status | Should -Be 'NotRun'
            $objBack.ExitCode | Should -Be 3
            $objBack.Message | Should -BeLike 'No move: the manifest cannot be written.*'
            Test-Path -LiteralPath $strInner | Should -BeFalse
            Test-Path -LiteralPath $strOuter | Should -BeFalse
            @($script:listLog | Where-Object { $_ -like 'Warning:*' }).Count | Should -Be 0
        }
        It 'keeps the folders that the run created when a file moved' {
            $objIf = $script:objOrphanAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.IfStatementAst]) -and ($Node.Clauses[0].Item1.Extent.Text -match 'objMove\.Stopped') }, $true)
            $strBase = Join-Path -Path $TestDrive -ChildPath ('moved-' + [guid]::NewGuid().ToString('N'))
            $script:strSource = Join-Path -Path $strBase -ChildPath 'Installer'
            $strFolder = Join-Path -Path $strBase -ChildPath 'Orphans'
            [void](New-Item -Path $script:strSource -ItemType Directory)
            [void](New-Item -Path $strFolder -ItemType Directory)
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $listCreated = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $listCreated.Add($strFolder)
            $strToken = [guid]::NewGuid().ToString('N')
            $objMove = Move-RepairOrphan -Orphan @(New-TestOrphan -Name 'a1.msi') -MoveTo $strFolder -Manifest (Join-Path -Path $strFolder -ChildPath 'InstallerOrphans.csv') -Token $strToken
            $objMove.Moved | Should -Be 1
            $objResult = [pscustomobject]@{ Status = 'Healthy'; ExitCode = 0; Message = '' }
            $strSummary = '1 orphan, 1 MB. 0 missing packages.'
            # The statement reads these variables by name.
            $null = $objMove, $objResult, $strSummary, $listCreated, $strToken
            $objBack = & ([scriptblock]::Create($objIf.Extent.Text))
            $objBack | Should -BeNullOrEmpty
            $objResult.Status | Should -Be 'Healthy'
            @(Get-ChildItem -LiteralPath $strFolder -Force | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('a1.msi', 'InstallerOrphans.csv')
        }
        It 'keeps a created folder that holds a file, removes no other file and writes a warning' {
            $strOuter = Join-Path -Path $TestDrive -ChildPath ('held-' + [guid]::NewGuid().ToString('N'))
            $strInner = Join-Path -Path $strOuter -ChildPath 'InstallerOrphans'
            [void](New-Item -Path $strInner -ItemType Directory)
            foreach ($strName in 'a1.msi', 'InstallerOrphans.csv', 'InstallerOrphans.csv.lock', 'InstallerOrphans.csv.notes.tmp') {
                Set-Content -LiteralPath (Join-Path -Path $strInner -ChildPath $strName) -Value 'x' -Encoding ASCII
            }
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            Remove-RepairCreatedFolder -Path @($strOuter, $strInner)
            @(Get-ChildItem -LiteralPath $strInner -Force | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('a1.msi', 'InstallerOrphans.csv', 'InstallerOrphans.csv.notes.tmp')
            Test-Path -LiteralPath $strOuter | Should -BeTrue
            @($script:listLog | Where-Object { $_ -like 'Warning: The folder * was not removed:*' }).Count | Should -Be 2
        }
        It 'does nothing for no folder and for a folder that is not there' {
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            { Remove-RepairCreatedFolder -Path @() } | Should -Not -Throw
            { Remove-RepairCreatedFolder -Path @((Join-Path -Path $TestDrive -ChildPath 'not-there')) } | Should -Not -Throw
            $script:listLog.Count | Should -Be 0
        }
        It 'keeps a temporary file of the manifest that has the token of another run, and the folder that holds it' {
            $strFolder = Join-Path -Path $TestDrive -ChildPath ('foreign-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $strFolder -ItemType Directory)
            $strToken = [guid]::NewGuid().ToString('N')
            $strForeign = 'InstallerOrphans.csv.{0}.tmp' -f [guid]::NewGuid().ToString('N')
            Set-Content -LiteralPath (Join-Path -Path $strFolder -ChildPath $strForeign) -Value 'x' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path -Path $strFolder -ChildPath ('InstallerOrphans.csv.{0}.tmp' -f $strToken)) -Value 'x' -Encoding ASCII
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            Remove-RepairCreatedFolder -Path @($strFolder) -Token $strToken
            @(Get-ChildItem -LiteralPath $strFolder -Force | ForEach-Object { $_.Name }) | Should -Be @($strForeign)
            @($script:listLog | Where-Object { $_ -like 'Warning: The folder * was not removed:*' }).Count | Should -Be 1
        }
        It 'removes no temporary file when it gets no token' {
            $strFolder = Join-Path -Path $TestDrive -ChildPath ('notoken-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $strFolder -ItemType Directory)
            $strTemp = 'InstallerOrphans.csv.{0}.tmp' -f [guid]::NewGuid().ToString('N')
            Set-Content -LiteralPath (Join-Path -Path $strFolder -ChildPath $strTemp) -Value 'x' -Encoding ASCII
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            Remove-RepairCreatedFolder -Path @($strFolder)
            @(Get-ChildItem -LiteralPath $strFolder -Force | ForEach-Object { $_.Name }) | Should -Be @($strTemp)
            { Remove-RepairCreatedFolder -Path @($strFolder) -Token '*' } | Should -Throw
        }
        It 'gives the token of the run to the move, to both cleanups and to the name of the temporary file' {
            $script:strOrphanText | Should -Match 'Move-RepairOrphan -Orphan \$listOrphan\.ToArray\(\) -MoveTo \$strMoveTo -Manifest \$strManifest -Token \$strToken'
            @([regex]::Matches($script:strOrphanText, 'Remove-RepairCreatedFolder -Path \$listCreated\.ToArray\(\) -Token \$strToken')).Count | Should -Be 2
            @([regex]::Matches((Get-FunctionText -Path $script:strOrphan -Name 'Move-RepairOrphan'), 'Write-RepairManifest [^\r\n]* -Token \$Token')).Count | Should -Be 2
            (Get-FunctionText -Path $script:strOrphan -Name 'Write-RepairManifest') | Should -Match '''\{0\}\.\{1\}\.tmp'' -f \$Path, \$Token'
            $script:strOrphanText | Should -Not -Match 'Remove-Item -LiteralPath \$listCreated'
        }
        It 'removes the folders that the run created when the folder is not safe, and the result is NotRun' {
            $strBase = Join-Path -Path $TestDrive -ChildPath ('unsafe-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $strBase -ItemType Directory)
            $strMoveTo = Join-Path -Path $strBase -ChildPath 'Logs\InstallerOrphans'
            function Protect-RepairFolder { param([string]$Path) $null = $Path }
            function Test-RepairFolderTrust { param([string]$Path, [switch]$SkipRights, [switch]$SkipParentRights) $null = $Path, $SkipRights, $SkipParentRights; return 'Users can write the folder.' }
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $objResult = [pscustomobject]@{ Status = 'Healthy'; ExitCode = 0; Message = '' }
            $strSummary = '1 orphan, 1 MB. 0 missing packages.'
            $null = $strMoveTo, $objResult, $strSummary
            $objBack = & ([scriptblock]::Create((Get-TestFolderSetupText)))
            $objBack.Status | Should -Be 'NotRun'
            $objBack.ExitCode | Should -Be 3
            $objBack.Message | Should -BeLike 'No move: the folder * is not safe. Users can write the folder.*'
            Test-Path -LiteralPath (Join-Path -Path $strBase -ChildPath 'Logs') | Should -BeFalse
            Test-Path -LiteralPath $strBase | Should -BeTrue
            @($script:listLog | Where-Object { $_ -like 'Warning:*' }).Count | Should -Be 0
        }
        It 'keeps a created folder that was not empty when it was created, with its file, and writes a warning' {
            $strBase = Join-Path -Path $TestDrive -ChildPath ('notempty-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $strBase -ItemType Directory)
            $strMoveTo = Join-Path -Path $strBase -ChildPath 'InstallerOrphans'
            # Another process puts a file into the folder between the creation and the test.
            function Protect-RepairFolder { param([string]$Path) Set-Content -LiteralPath (Join-Path -Path $Path -ChildPath 'planted.msi') -Value 'x' -Encoding ASCII }
            function Test-RepairFolderTrust { param([string]$Path, [switch]$SkipRights, [switch]$SkipParentRights) $null = $Path, $SkipRights, $SkipParentRights; return '' }
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $objResult = [pscustomobject]@{ Status = 'Healthy'; ExitCode = 0; Message = '' }
            $strSummary = '1 orphan, 1 MB. 0 missing packages.'
            $null = $strMoveTo, $objResult, $strSummary
            $objBack = & ([scriptblock]::Create((Get-TestFolderSetupText)))
            $objBack.Status | Should -Be 'NotRun'
            $objBack.Message | Should -BeLike '*was not empty when it was created.*'
            Test-Path -LiteralPath (Join-Path -Path $strMoveTo -ChildPath 'planted.msi') -PathType Leaf | Should -BeTrue
            @($script:listLog | Where-Object { $_ -like 'Warning: The folder * was not removed:*' }).Count | Should -Be 1
        }
        It 'removes no folder that was there before the run when the folder is not safe' {
            $strMoveTo = Join-Path -Path $TestDrive -ChildPath ('reused-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $strMoveTo -ItemType Directory)
            function Protect-RepairFolder { param([string]$Path) $null = $Path }
            function Test-RepairFolderTrust { param([string]$Path, [switch]$SkipRights, [switch]$SkipParentRights) $null = $Path, $SkipRights, $SkipParentRights; return 'Another account owns the folder.' }
            $script:listLog = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $objResult = [pscustomobject]@{ Status = 'Healthy'; ExitCode = 0; Message = '' }
            $strSummary = '1 orphan, 1 MB. 0 missing packages.'
            $null = $strMoveTo, $objResult, $strSummary
            $objBack = & ([scriptblock]::Create((Get-TestFolderSetupText)))
            $objBack.Status | Should -Be 'NotRun'
            Test-Path -LiteralPath $strMoveTo -PathType Container | Should -BeTrue
        }
        It 'removes a created folder with no recursion' {
            $strText = Get-FunctionText -Path $script:strOrphan -Name 'Remove-RepairCreatedFolder'
            $strText | Should -Not -Match '-Recurse|Remove-Item|Delete\([^)]*\$true'
        }
        It 'writes the rows of all files before the first move' {
            $strText = Get-FunctionText -Path $script:strOrphan -Name 'Move-RepairOrphan'
            $intWrite = $strText.IndexOf('Write-RepairManifest -Line')
            $intMove = $strText.IndexOf('Move-Item -LiteralPath')
            $intWrite | Should -BeGreaterThan 0
            $intMove | Should -BeGreaterThan $intWrite
        }
        It 'defines the manifest functions in the script block that goes to the computer' {
            $objWork = $script:objOrphanAst.Find({ param($Node) ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) -and ($Node.Left.Extent.Text -eq '$sbWork') }, $true)
            $objWork | Should -Not -BeNullOrEmpty
            $arrInside = @($objWork.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
            foreach ($strName in $script:arrManifestFunction) { $arrInside | Should -Contain $strName }
        }
        It 'calls no function of SuiteCommon or of the Client Health module' {
            $arrDefined = @($script:objOrphanAst.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
            $arrCalled = @($script:objOrphanAst.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true) |
                    ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -and ($arrDefined -notcontains $_) } | Sort-Object -Unique)
            $arrCalled.Count | Should -BeGreaterThan 5
            $arrSuite = @(Get-Command -Module 'SuiteCommon', 'ClientHealth' | ForEach-Object { $_.Name })
            $arrSuite.Count | Should -BeGreaterThan 20
            @($arrCalled | Where-Object { $arrSuite -contains $_ }) | Should -BeNullOrEmpty
        }
        It 'moves a file and writes the manifest in a new process that has no module of the suite' {
            $strBase = Join-Path -Path $TestDrive -ChildPath 'child run'
            [void](New-Item -Path (Join-Path -Path $strBase -ChildPath 'Installer') -ItemType Directory)
            [void](New-Item -Path (Join-Path -Path $strBase -ChildPath 'Orphans') -ItemType Directory)
            $strSourceFile = Join-Path -Path $strBase -ChildPath 'Installer\a1.msi'
            Set-Content -LiteralPath $strSourceFile -Value 'x' -Encoding ASCII
            $strFile = Join-Path -Path $strBase -ChildPath 'Orphans\InstallerOrphans.csv'
            $strChild = Join-Path -Path $TestDrive -ChildPath 'child-manifest.ps1'
            $arrText = @($script:arrManifestFunction | ForEach-Object { Get-FunctionText -Path $script:strOrphan -Name $_ })
            $arrText += @(
                '$ErrorActionPreference = ''Stop'''
                'function Write-RepairLog { param([string]$Message, [string]$Level = ''Info'') }'
                ('$strBase = ''{0}''' -f $strBase.Replace("'", "''"))
                '$objOrphan = [pscustomobject]@{ Name = ''a1.msi''; Path = (Join-Path -Path $strBase -ChildPath ''Installer\a1.msi''); SizeMB = 1.5; Title = ''=cmd''; Subject = ''-''; Author = ''Vendor'' }'
                '$objOut = Move-RepairOrphan -Orphan @($objOrphan) -MoveTo (Join-Path -Path $strBase -ChildPath ''Orphans'') -Manifest (Join-Path -Path $strBase -ChildPath ''Orphans\InstallerOrphans.csv'')'
                'if (Get-Module -Name SuiteCommon, ClientHealth) { ''MODULE'' } else { ''DONE {0} {1} [{2}]'' -f $objOut.Moved, $objOut.Failed, $objOut.Stopped }'
            )
            [System.IO.File]::WriteAllText($strChild, ($arrText -join "`r`n"), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $true))
            $strHost = (Get-Process -Id $PID).Path
            $arrOut = @(& $strHost -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $strChild 2>&1 | ForEach-Object { [string]$_ })
            $arrOut | Should -Be @('DONE 1 0 []')
            Test-Path -LiteralPath $strSourceFile | Should -BeFalse
            $arrBack = @(Import-Csv -LiteralPath $strFile)
            $arrBack.Count | Should -Be 1
            $arrBack[0].Title | Should -BeExactly "'=cmd"
            $arrBack[0].Subject | Should -BeExactly '-'
            $arrBack[0].MovedPath | Should -BeExactly (Join-Path -Path $strBase -ChildPath 'Orphans\a1.msi')
        }
    }
}

Describe 'Matrix of many computers' {
    It 'counts a computer name once, with any case' {
        InModuleScope ClientHealth {
            $arrCheck = @([pscustomobject]@{ Id = 'Alpha'; Name = 'Alpha'; ColumnTitle = 'Alpha'; CanRepair = $false; ManualAction = ''; Available = $true })
            $arrRow = @(
                (New-ClientHealthResult -ComputerName ([string]'B') -Check $arrCheck[0] -Mode 'Check' -Status 'Healthy' -ExitCode 0 -Finding 'x')
                (New-ClientHealthResult -ComputerName ([string]'A') -Check $arrCheck[0] -Mode 'Check' -Status 'Issue' -ExitCode 1 -Finding 'x')
                (New-ClientHealthResult -ComputerName ([string]'b') -Check $arrCheck[0] -Mode 'Check' -Status 'Healthy' -ExitCode 0 -Finding 'x')
            )
            @(ConvertTo-ClientHealthMatrix -Result $arrRow -Check $arrCheck).Count | Should -Be 2
        }
    }
}

Describe 'Command line of the STA start' {
    It 'quotes every value, passes a switch that is set by name and joins a list' {
        $strLine = Get-SuiteStaRelaunchArgument -ScriptPath 'C:\Tools\Client Health\start-clienthealth.ps1' -BoundParameter ([ordered]@{ ComputerName = @('PC 1', 'PC2'); Server = 'dc01'; Quiet = [switch]$true; Skipped = [switch]$false })
        $strLine | Should -Be '-NoProfile -STA -ExecutionPolicy Bypass -File "C:\Tools\Client Health\start-clienthealth.ps1" -ComputerName "PC 1,PC2" -Server "dc01" -Quiet'
    }
    It 'gives the new process the same values' {
        $arrValue = @('plain', 'with space', 'a"b', 'C:\dir with space\', 'two  spaces', 'x\"y', '')
        $strLine = (@($arrValue | ForEach-Object { ConvertTo-SuiteNativeArgument -Value $_ }) -join ' ')
        $strExe = Join-Path -Path $env:windir -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $strScript = Join-Path -Path $TestDrive -ChildPath 'show-args.ps1'
        Set-Content -LiteralPath $strScript -Value 'foreach ($strArg in $args) { ''<'' + $strArg + ''>'' }' -Encoding ASCII
        $objInfo = New-Object -TypeName 'System.Diagnostics.ProcessStartInfo' -ArgumentList $strExe
        $objInfo.UseShellExecute = $false
        $objInfo.RedirectStandardOutput = $true
        $objInfo.Arguments = ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $strScript, $strLine)
        $objProcess = [System.Diagnostics.Process]::Start($objInfo)
        $strOut = $objProcess.StandardOutput.ReadToEnd()
        $null = $objProcess.WaitForExit(60000)
        $arrRead = @($strOut -split "`r?`n" | Where-Object { $_ })
        $arrRead.Count | Should -Be $arrValue.Count
        for ($intIndex = 0; $intIndex -lt $arrValue.Count; $intIndex++) {
            $arrRead[$intIndex] | Should -Be ('<{0}>' -f $arrValue[$intIndex])
        }
    }
}

Describe 'Action log and window close' {
    It 'writes the action log with shared access and tries again after a locked file' {
        $strText = Get-FunctionText -Path (Join-Path -Path $script:strRoot -ChildPath 'start-clienthealth.ps1') -Name 'Write-ActionLog'
        $strText | Should -Match 'FileShare\]::ReadWrite'
        $strText | Should -Match 'IOException'
        $strText | Should -Not -Match 'AppendAllText'
    }
    It 'waits for the work to end before the runspace closes' {
        $strText = Get-Content -LiteralPath (Join-Path -Path $script:strRoot -ChildPath 'start-clienthealth.ps1') -Raw
        $strText | Should -Match 'Wait-BackgroundWorkEnd -Seconds 30'
        $strText | Should -Match 'ClientHealthSetup-\*'
    }
}

Describe 'Remote profile cleanup time limit' {
    It 'has a time limit for each computer, and removes the folder of a run that was stopped' {
        $strPath = Join-Path -Path $script:strRoot -ChildPath 'Scripts\Invoke-UserProfileCleanupRemote.ps1'
        $objAst = [System.Management.Automation.Language.Parser]::ParseFile($strPath, [ref]$null, [ref]$null)
        $objParam = $objAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'TimeoutMinutes' }
        $objParam | Should -Not -BeNullOrEmpty
        $objParam.DefaultValue.Extent.Text | Should -Be '60'
        $strText = Get-Content -LiteralPath $strPath -Raw
        $strText | Should -Match 'Wait-Job -Job \$objJob -Timeout'
        $strText | Should -Match 'did not end in \{0\} minutes'
    }
}
