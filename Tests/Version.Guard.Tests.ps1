#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 guard (reads files only): the manifest, the start script, the command line script and the changelog carry the same
    version (RELEASING.md, section 2). The version is YYYY.MM.DD.BBBB, with a four-digit build number. The test also feeds the
    reader a text with one wrong place, to prove that a difference is found.
#>

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    $script:Pattern = '\d{4}\.\d{2}\.\d{2}\.\d{4}'

    # The version in each of the four places of the release. A place with no version gives an empty text.
    function Get-VersionPlace {
        param([string]$Manifest, [string]$Start, [string]$Command, [string]$Changelog)
        $hashPlace = [ordered]@{ Manifest = ''; Start = ''; Command = ''; Changelog = '' }
        $m = [regex]::Match($Manifest, "(?m)^\s*ModuleVersion\s*=\s*'(?<v>$script:Pattern)'")
        if ($m.Success) { $hashPlace['Manifest'] = $m.Groups['v'].Value }
        $m = [regex]::Match($Start, "(?m)^\s*Version\s*:\s*(?<v>$script:Pattern)\s*$")
        if ($m.Success) { $hashPlace['Start'] = $m.Groups['v'].Value }
        $m = [regex]::Match($Command, "(?m)^\s*Version:\s*(?<v>$script:Pattern)\s*$")
        if ($m.Success) { $hashPlace['Command'] = $m.Groups['v'].Value }
        # The first heading of a release: [Unreleased] has no version.
        $m = [regex]::Match($Changelog, "(?m)^## \[(?<v>$script:Pattern)\] - \d{4}-\d{2}-\d{2}\s*$")
        if ($m.Success) { $hashPlace['Changelog'] = $m.Groups['v'].Value }
        return $hashPlace
    }

    $script:Manifest = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'Module\ClientHealth.psd1'))
    $script:Start = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'start-clienthealth.ps1'))
    $script:Command = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'Invoke-ClientHealth.ps1'))
    $script:Changelog = [System.IO.File]::ReadAllText((Join-Path -Path $script:Root -ChildPath 'CHANGELOG.md'))
}

Describe 'The version of a release' {
    It 'is in the manifest, the start script, the command line script and the changelog' {
        $hashPlace = Get-VersionPlace -Manifest $script:Manifest -Start $script:Start -Command $script:Command -Changelog $script:Changelog
        foreach ($strName in $hashPlace.Keys) {
            $hashPlace[$strName] | Should -Match "^$script:Pattern$" -Because ('the {0} has no version' -f $strName)
        }
    }

    It 'is the same in the four places' {
        $hashPlace = Get-VersionPlace -Manifest $script:Manifest -Start $script:Start -Command $script:Command -Changelog $script:Changelog
        @($hashPlace.Values | Select-Object -Unique).Count | Should -Be 1 -Because (($hashPlace.Keys | ForEach-Object { '{0} {1}' -f $_, $hashPlace[$_] }) -join ', ')
    }

    It 'is a date and a build number in the format of RELEASING.md' {
        $strVersion = [string](Get-VersionPlace -Manifest $script:Manifest -Start $script:Start -Command $script:Command -Changelog $script:Changelog)['Manifest']
        $arrPart = $strVersion.Split('.')
        $arrPart.Count | Should -Be 4
        { [datetime]::ParseExact(('{0}-{1}-{2}' -f $arrPart[0], $arrPart[1], $arrPart[2]), 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) } | Should -Not -Throw
        [int]$arrPart[3] | Should -BeGreaterThan 0
    }

    It 'is found as a difference when one place has another version' -ForEach @(
        @{ Place = 'Manifest' }, @{ Place = 'Start' }, @{ Place = 'Command' }, @{ Place = 'Changelog' }
    ) {
        $strOther = '2099.01.01.9999'
        $hashText = @{ Manifest = $script:Manifest; Start = $script:Start; Command = $script:Command; Changelog = $script:Changelog }
        $hashGood = Get-VersionPlace -Manifest $hashText['Manifest'] -Start $hashText['Start'] -Command $hashText['Command'] -Changelog $hashText['Changelog']
        $hashText[$Place] = $hashText[$Place].Replace($hashGood[$Place], $strOther)
        $hashBad = Get-VersionPlace -Manifest $hashText['Manifest'] -Start $hashText['Start'] -Command $hashText['Command'] -Changelog $hashText['Changelog']
        @($hashBad.Values | Select-Object -Unique).Count | Should -Be 2
        $hashBad[$Place] | Should -Be $strOther
    }
}
