# Learn PowerShell — Legion Pi launcher

I use this repository as my learning and showcase space for PowerShell. The
sample app is **LegionPi**: a one-command health check and launcher for the
Pi swarm on my Lenovo Legion — Ollama, the Basalt model server, the swarm
dashboard/API, WSL, and the `pi-swarm` tmux session with its lead + three
worker panes.

PowerShell's whole point is that the pipeline carries **objects, not text**,
so that is how this is built: every check returns an object you can filter,
sort, group, log as JSON, or feed into the launch planner. Nothing is
started unless you ask, and `-WhatIf` previews exactly what would run.

**Learning PowerShell?** Start with the [ten numbered lessons](lessons/README.md),
then read the module.

## Quick start

Requires Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`). No modules to
install for the app itself.

```powershell
# Health check + launch plan (starts nothing)
./Start-LegionPi.ps1

# Preview a launch, then do it
./Start-LegionPi.ps1 -Launch -WhatIf
./Start-LegionPi.ps1 -Launch

# Machine-readable output, and a JSON-lines health log
./Start-LegionPi.ps1 -Json
./Start-LegionPi.ps1 -LogPath ~/legion-pi-health.jsonl

# Your own layout (copy config/legion-pi.example.psd1 first)
./Start-LegionPi.ps1 -ConfigPath ./config/legion-pi.psd1
```

Exit codes: `0` healthy, `1` degraded, `2` down, `3` the check could not run
(for example a bad config) — so a scheduled task or a shell script can branch
on the result. The code describes the machine as checked, before anything
`-Launch` started.

The default `Commands` check includes `wsl`, so off Windows the result is
never "healthy" unless your config leaves it out.

## Use it as a module

```powershell
Import-Module ./src/LegionPi/LegionPi.psd1

# Just the problems, via the pipeline
Get-LegionPiHealth | Where-Object Status -ne 'Up' | Format-Table

# Counts + overall state
Get-LegionPiHealth | Get-LegionPiSummary

# Plan from a snapshot, then execute it (-WhatIf-safe)
$health = Get-LegionPiHealth
New-LegionPiLaunchPlan -Health $health | Invoke-LegionPiLaunchPlan -WhatIf
```

Exported cmdlets: `Get-LegionPiConfig`, `Test-LegionPiEndpoint`,
`Get-LegionPiHealth`, `Get-LegionPiSummary`, `Write-LegionPiHealthLog`,
`New-LegionPiLaunchPlan`, `Invoke-LegionPiLaunchPlan` — each with
comment-based help (`Get-Help Get-LegionPiHealth -Examples`).

## What it checks and launches

1. **HTTP endpoints** (defaults: Ollama `11434`, Basalt `8080`, swarm
   dashboard `8790`, swarm API `8791`) with per-endpoint timeouts and
   latency. A down endpoint is data (`Status = Down`), never a crash.
2. **Commands** on `PATH` (`ollama`, `wsl`) via `Get-Command`. Aliases and
   PowerShell functions do not count.
3. **The tmux session** (`pi-swarm`, exact name), asked through `wsl.exe -e`
   on Windows or local `tmux` elsewhere; `Skipped` when there is no working
   tmux to ask.
4. **Launch plan**: Ollama down but installed → `StartOllama` +
   `WaitForEndpoint`; session missing → `CreateTmuxSession` with the
   configured panes; a down Ollama or required endpoint it cannot fix → a
   `Manual` action saying why. Nothing to do → an explicit `None` whose
   reason names anything still not up.

## Demo

`pwsh ./examples/demo.ps1` simulates a cold start (Ollama down, session
missing) using the module's injection seams — no real swarm needed.
Captured output: [`examples/demo-output.txt`](examples/demo-output.txt).

```text
== Launch plan ==

Action            Target   Command
------            ------   -------
StartOllama       Ollama   ollama serve
WaitForEndpoint   Ollama   poll http://localhost:11434/api/tags
CreateTmuxSession pi-swarm tmux new-session -d -s pi-swarm  # panes: lead, worker-1, worker-2, worker-3
```

## Tests

Pester 5 or later. The HTTP probe, command resolver, tmux probe and plan
executor are scriptblock parameters with real defaults — PowerShell's flavour
of dependency injection. Where `tmux` exists, some tests also drive a private
tmux server, and the lessons are run as smoke tests:

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser   # once
Invoke-Pester ./tests
```

## Layout

```text
Start-LegionPi.ps1                 entry point (table/JSON, exit codes)
src/LegionPi/LegionPi.psm1         the module
src/LegionPi/LegionPi.psd1         module manifest (5.1 + 7, Desktop + Core)
config/legion-pi.example.psd1      annotated example configuration
tests/                             Pester tests
lessons/                           ten numbered lessons
examples/demo.ps1                  simulated cold-start demo
.github/workflows/ci.yml           CI: PowerShell 7 on Linux and Windows
wiki/                              wiki page sources
```

## Notes

- Config is a `.psd1` data file read with `Import-PowerShellDataFile`
  (data only, no code execution) or JSON; partial configs merge over the
  Legion defaults. Invalid values and unknown setting names fail with a
  message naming the setting. Names that reach tmux are limited to safe
  characters, and URLs may not carry a password.
- CI lints with PSScriptAnalyzer and runs the tests on PowerShell 7 (Linux and
  Windows) and Windows PowerShell 5.1.
- Creating the tmux session and starting a stand-in `ollama` have been run for
  real on Linux. The WSL path and the live Legion have not been tried — see
  the wiki Ideas page.

## Documentation

Wiki pages live in [`wiki/`](wiki/):
[Home](wiki/Home.md),
[Setup and build](wiki/Setup-and-Build.md),
[Topics and structure](wiki/Topics-and-Structure.md),
[Learning notes](wiki/Learning-Notes.md),
[AI lessons learned](wiki/AI-Lessons-Learned.md).
The published copy is the [GitHub wiki](https://github.com/sumoward/learn-powershell/wiki).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Participation is covered by
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). For security issues, see
[SECURITY.md](SECURITY.md). Accessibility notes are in
[ACCESSIBILITY.md](ACCESSIBILITY.md).

## Licence

MIT — see [LICENSE](LICENSE).
