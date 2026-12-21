#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
# Headless test for the compact 1080p density of the main window (XAML only, no window is opened). The shared style values
# are asserted in one place. The window test Density.Window.Tests.ps1 measures them on screen.
param ()

BeforeAll {
    $script:Xaml = [xml](Get-Content -LiteralPath (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'MainWindow.xaml') -Raw)
    $script:Ns = New-Object System.Xml.XmlNamespaceManager($script:Xaml.NameTable)
    $script:Ns.AddNamespace('w', 'http://schemas.microsoft.com/winfx/2006/xaml/presentation')
    $script:Ns.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
    function Get-StyleValue {
        param([string]$Key, [string]$Property)
        $style = $script:Xaml.SelectSingleNode("//w:Style[@x:Key='$Key']", $script:Ns)
        $style | Should -Not -BeNullOrEmpty -Because $Key
        $setter = $style.SelectSingleNode("w:Setter[@Property='$Property']", $script:Ns)
        if ($setter) { $setter.GetAttribute('Value') } else { $null }
    }
}

Describe 'Compact density at 1080p' {
    It 'opens at the design size of a maximized 1080p work area and keeps the 1024x640 minimum' {
        $w = $script:Xaml.DocumentElement
        [int]$w.GetAttribute('Width') | Should -Be 1920
        [int]$w.GetAttribute('Height') | Should -Be 1032
        [int]$w.GetAttribute('MinWidth') | Should -BeLessOrEqual 1024
        [int]$w.GetAttribute('MinHeight') | Should -BeLessOrEqual 640
    }

    It 'sizes the inline buttons and the single-line boxes between 26 and 28 px' {
        [double](Get-StyleValue 'SquareInlineButtonStyle' 'Height') | Should -BeGreaterOrEqual 26
        [double](Get-StyleValue 'SquareInlineButtonStyle' 'Height') | Should -BeLessOrEqual 28
        $boxes = @($script:Xaml.SelectNodes('//w:TextBox[@Height and not(@AcceptsReturn) and not(@IsReadOnly) and not(@Style)]', $script:Ns))
        $boxes.Count | Should -BeGreaterThan 3
        foreach ($tb in $boxes) {
            [double]$tb.GetAttribute('Height') | Should -BeIn 26, 27, 28 -Because $tb.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        }
    }

    It 'gives every grid rows of 28 px (D-108) and a 26 px column header from the one shared style' {
        [double](Get-StyleValue 'ViewDataGrid' 'RowHeight') | Should -Be 28
        [double](Get-StyleValue 'ViewDataGrid' 'ColumnHeaderHeight') | Should -Be 26
        foreach ($g in @($script:Xaml.SelectNodes('//w:DataGrid', $script:Ns))) {
            $g.GetAttribute('RowHeight') | Should -BeNullOrEmpty -Because 'the row height has one place: ViewDataGrid'
            $g.GetAttribute('Style') | Should -Match 'ViewDataGrid' -Because $g.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        }
    }

    It 'gives the matrix a header of two lines, because the header of a check wraps' {
        $grid = $script:Xaml.SelectSingleNode("//w:DataGrid[@x:Name='gridMatrix']", $script:Ns)
        [double]$grid.GetAttribute('ColumnHeaderHeight') | Should -Be 40
        foreach ($g in @($script:Xaml.SelectNodes('//w:DataGrid[@x:Name!="gridMatrix"]', $script:Ns))) { $g.GetAttribute('ColumnHeaderHeight') | Should -BeNullOrEmpty }
    }

    It 'sets no font weight on a list row (D-108): rows and check list items show regular text' {
        foreach ($k in 'ViewDataGridRow', 'GridCellStyle', 'GridCellTextStyle', 'CheckListItemStyle') {
            $style = $script:Xaml.SelectSingleNode("//w:Style[@x:Key='$k']", $script:Ns)
            $style | Should -Not -BeNullOrEmpty -Because $k
            $style.SelectSingleNode("w:Setter[@Property='FontWeight']", $script:Ns) | Should -BeNullOrEmpty -Because $k
        }
        $script:Xaml.SelectSingleNode("//w:ListBox[@x:Name='lstChecks']//w:CheckBox[@FontWeight]", $script:Ns) | Should -BeNullOrEmpty
    }

    It 'sizes a check in the list at 28 px' {
        [double](Get-StyleValue 'CheckListItemStyle' 'MinHeight') | Should -Be 28
    }
}
