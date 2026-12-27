# Setup and build

## Install PowerShell 7

- Windows: `winget install Microsoft.PowerShell`
- Linux and macOS: see
  https://learn.microsoft.com/powershell/scripting/install/installing-powershell

Check with `pwsh --version`. There is nothing to compile.

## Run

```powershell
./Start-LegionPi.ps1                    # check and plan, starts nothing
./Start-LegionPi.ps1 -Launch -WhatIf    # preview
./Start-LegionPi.ps1 -Launch -Confirm   # ask before each step
```

If Windows blocks the script, run
`Set-ExecutionPolicy RemoteSigned -Scope CurrentUser` once. For a ZIP
download you may also need `Get-ChildItem -Recurse | Unblock-File`.

## Test and lint

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
Invoke-Pester ./tests
Invoke-ScriptAnalyzer -Path ./src -Recurse
```

The bare analyser command also reports the style rules that CI excludes; see
`.github/workflows/ci.yml` for the exact settings.

## Configure

Copy `config/legion-pi.example.psd1` to `config/legion-pi.psd1` (ignored by
git) and pass it with `-ConfigPath`.
