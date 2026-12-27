<#
.SYNOPSIS
    One-command health check (and optional launch) for the Legion Pi swarm.

.DESCRIPTION
    Checks Ollama, Basalt, the swarm dashboard/API, the ollama/wsl commands
    and the pi-swarm tmux session, prints a table plus a launch plan, and
    exits 0 (healthy), 1 (degraded) or 2 (down) so scripts and scheduled
    tasks can branch on the result, or 3 if the check itself could not run
    (for example a bad config file). The code describes the machine as it
    was checked, before anything -Launch started.

    Nothing is started unless you pass -Launch, and -Launch -WhatIf shows
    exactly what would run without touching the machine.

.EXAMPLE
    ./Start-LegionPi.ps1
    Health check and launch plan only.

.EXAMPLE
    ./Start-LegionPi.ps1 -Launch -WhatIf
    Show what launching would do.

.EXAMPLE
    ./Start-LegionPi.ps1 -Launch -LogPath ~/legion-pi-health.jsonl
    Launch what is missing and append a JSON health-log line.

.EXAMPLE
    ./Start-LegionPi.ps1 -Json
    Machine-readable output (summary, checks, plan) for other tooling.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ConfigPath,
    [string] $LogPath,
    [switch] $Launch,
    [switch] $Json
)

$ErrorActionPreference = 'Stop'

# Preference variables do not flow into module functions, so pass them on.
$shouldProcess = @{ WhatIf = [bool]$WhatIfPreference }
if ($PSBoundParameters.ContainsKey('Confirm')) { $shouldProcess.Confirm = $PSBoundParameters.Confirm }

try {
    Import-Module (Join-Path $PSScriptRoot 'src/LegionPi/LegionPi.psd1') -Force

    $configParams = @{}
    if ($ConfigPath) { $configParams.Path = $ConfigPath }
    $config = Get-LegionPiConfig @configParams
    if ($LogPath) { $config.LogPath = $LogPath }

    # A confirmation prompt is written to stdout, ahead of the JSON.
    if ($Json -and -not $WhatIfPreference -and $ConfirmPreference -in 'Low', 'Medium' -and
        ($Launch -or $config.LogPath)) {
        throw '-Json cannot prompt for confirmation; drop -Confirm, or preview with -WhatIf'
    }

    $health  = @(Get-LegionPiHealth -Config $config)
    $summary = $health | Get-LegionPiSummary
    $plan    = @(New-LegionPiLaunchPlan -Health $health -Config $config)

    $launchResults = @()
    if ($Launch) {
        $invokeParams = @{ Config = $config }
        if ($Json) {
            # Warnings and "What if:" lines would land in the JSON on stdout.
            $invokeParams.WarningAction = 'SilentlyContinue'
            if ($WhatIfPreference) { $invokeParams.Preview = $true }
        }
        $launchResults = @($plan | Invoke-LegionPiLaunchPlan @invokeParams @shouldProcess)
    }

    if ($config.LogPath -and -not ($Json -and $WhatIfPreference)) {
        try {
            Write-LegionPiHealthLog -Health $health -Summary $summary -Path $config.LogPath @shouldProcess |
                Out-Null
        }
        catch {
            # Losing a log line should not hide the report.
            [Console]::Error.WriteLine("LegionPi: could not write the health log: $($_.Exception.Message)")
        }
    }
}
catch {
    if ($MyInvocation.InvocationName -eq '.') { throw }
    [Console]::Error.WriteLine("LegionPi: $($_.Exception.Message)")
    exit 3
}

if ($Json) {
    [ordered]@{
        summary = $summary
        checks  = $health
        plan    = $plan
        launch  = $launchResults
    } | ConvertTo-Json -Depth 6
}
else {
    Write-Host ''
    Write-Host "Legion Pi swarm - $($summary.Overall) ($($summary.Up)/$($summary.Total) up)"
    $health | Format-Table Name, Kind, Status, LatencyMs, Detail -AutoSize | Out-Host

    Write-Host 'Launch plan:'
    $plan | Format-Table Action, Target, Command, Reason -AutoSize -Wrap | Out-Host

    if ($Launch) {
        Write-Host 'Launch results:'
        $launchResults | Format-Table Action, Target, Result, Detail -AutoSize -Wrap | Out-Host
    }
    elseif (@($plan | Where-Object Action -notin @('None', 'Manual')).Count -gt 0) {
        Write-Host 'Nothing was started. Re-run with -Launch (add -WhatIf to preview).'
    }
}

# Only exit when run as a script, not when dot-sourced into a session.
if ($MyInvocation.InvocationName -ne '.') {
    exit $summary.ExitCode
}
