@{

    # Module manifest for LegionPi - see LegionPi.psm1 for the code.
    RootModule        = 'LegionPi.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = 'ed2b058c-d145-45c5-ba33-26caa292aca3'
    Author            = 'Brian Ward'
    CompanyName       = 'sumoward'
    Copyright         = '(c) Brian Ward. MIT licence - see LICENSE.'
    Description       = 'Health-check and launch planning for a local Pi swarm: Ollama, local model servers, swarm dashboard/API, WSL and tmux, as pipeline objects with -WhatIf-safe launching.'

    # Works in Windows PowerShell 5.1 (Desktop) and PowerShell 7+ (Core).
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')

    FunctionsToExport = @(
        'Get-LegionPiConfig'
        'Test-LegionPiEndpoint'
        'Get-LegionPiHealth'
        'Get-LegionPiSummary'
        'Write-LegionPiHealthLog'
        'New-LegionPiLaunchPlan'
        'Invoke-LegionPiLaunchPlan'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    PrivateData = @{
        PSData = @{
            Tags       = @('ollama', 'tmux', 'wsl', 'health-check', 'launcher', 'pi-swarm')
            LicenseUri = 'https://github.com/sumoward/learn-powershell/blob/master/LICENSE'
            ProjectUri = 'https://github.com/sumoward/learn-powershell'
        }
    }
}
