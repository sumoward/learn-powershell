# Lesson 8: modules, and -WhatIf for free.
# Run:  pwsh ./lessons/08-modules-and-shouldprocess.ps1

# A module is usually a .psm1 (code) with a .psd1 manifest. New-Module
# builds one in memory so this lesson stays in one file.
$module = New-Module -Name Tidy -ScriptBlock {
    function Get-Hidden { 'not exported' }
    function Remove-Scratch {
        [CmdletBinding(SupportsShouldProcess)]
        param([Parameter(Mandatory)] [string] $Path)
        if ($PSCmdlet.ShouldProcess($Path, 'Delete')) {
            Remove-Item -LiteralPath $Path
            "deleted $Path"
        }
    }
    Export-ModuleMember -Function Remove-Scratch
}
$module | Import-Module

$file = New-TemporaryFile
Remove-Scratch -Path $file.FullName -WhatIf      # preview
Test-Path $file.FullName                         # still True
Remove-Scratch -Path $file.FullName              # for real

[bool](Get-Command Get-Hidden -ErrorAction SilentlyContinue)   # False

# Now read a real one: src/LegionPi/LegionPi.psd1 and LegionPi.psm1.
# Try it: add ConfirmImpact = 'High' and run it again.
Remove-Module Tidy
