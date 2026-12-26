<#
.SYNOPSIS
    Deterministic demo of LegionPi - no real swarm required.

.DESCRIPTION
    Uses the module's injection seams to simulate a cold start on the
    Legion: Ollama down but installed, Basalt/dashboard/API up, tmux
    session missing. Shows the three object streams the module produces
    (health, summary, plan) and a -WhatIf launch, so you can see the
    whole flow on any machine with PowerShell 5.1 or 7+.

.EXAMPLE
    pwsh ./examples/demo.ps1
#>
[CmdletBinding()]
param()

Import-Module (Join-Path $PSScriptRoot '../src/LegionPi/LegionPi.psd1') -Force

# Fake the outside world: a scriptblock is PowerShell's dependency injection.
$probe = {
    param($Url, $TimeoutSec)
    if ($Url -like '*11434*') { throw 'Connection refused (simulated cold start)' }
    [pscustomobject]@{ StatusCode = 200 }
}
$commands = { param($Name) [pscustomobject]@{ Source = "C:\tools\$Name.exe" } }
$tmux     = { param($Session, $Distro) $false }   # session not created yet

Write-Host '== Health (objects, not text - pipe them anywhere) =='
$health = @(Get-LegionPiHealth -Probe $probe -CommandResolver $commands -TmuxProbe $tmux)
$health | Format-Table Name, Kind, Status, Detail -AutoSize | Out-Host

Write-Host '== Only the problems, via the pipeline =='
$health | Where-Object Status -ne 'Up' |
    Format-Table Name, Status, Detail -AutoSize | Out-Host

Write-Host '== Summary =='
$health | Get-LegionPiSummary | Format-List | Out-Host

Write-Host '== Launch plan =='
$plan = @(New-LegionPiLaunchPlan -Health $health)
$plan | Format-Table Action, Target, Command -AutoSize -Wrap | Out-Host

Write-Host '== Launch, previewed with -WhatIf (nothing is started) =='
$plan | Invoke-LegionPiLaunchPlan -WhatIf |
    Format-Table Action, Target, Result, Detail -AutoSize -Wrap | Out-Host
