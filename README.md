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

Exit codes: `0` healthy, `1` degraded, `2` down — so a scheduled task or a
shell script can branch on the result.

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
2. **Commands** on `PATH` (`ollama`, `wsl`) via `Get-Command`.
3. **The tmux session** (`pi-swarm`), asked through `wsl.exe` on Windows or
   local `tmux` elsewhere; `Skipped` when neither exists to ask.
4. **Launch plan**: Ollama down but installed → `StartOllama` +
   `WaitForEndpoint`; session missing → `CreateTmuxSession` with the
   configured panes; anything it cannot fix → an explicit `Manual` action
   saying why. All healthy → an explicit `None`, not an empty stream.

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

Pester 5, 24 tests, deterministic on any OS (the HTTP probe, command
resolver, tmux probe and plan executor are scriptblock parameters with real
defaults — PowerShell's flavour of dependency injection):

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
tests/LegionPi.Tests.ps1           Pester tests
examples/demo.ps1                  simulated cold-start demo
docs/github-actions-ci.yml         staged CI (see below)
wiki/                              wiki page sources
```

## Notes

- Config is a `.psd1` data file read with `Import-PowerShellDataFile`
  (data only, no code execution) or JSON; partial configs merge over the
  Legion defaults and invalid values fail with messages naming the setting.
- CI is staged at [`docs/github-actions-ci.yml`](docs/github-actions-ci.yml)
  rather than `.github/workflows/` because the GitHub App used to push this
  repo lacks the workflows permission; moving it into place is a one-file
  change in the web UI.
- The real launch path (starting `ollama serve`, creating the session via
  `wsl.exe`) is exercised through fakes in tests and `-WhatIf` in the demo;
  it has not yet been run against the live Legion. That is the next step —
  see the wiki Ideas page.

## Documentation

- Wiki: https://github.com/sumoward/learn-powershell/wiki
- AI lessons learned: https://github.com/sumoward/learn-powershell/wiki/AI-Lessons-Learned

Seed pages for the wiki are kept in [`wiki/`](wiki/) in this repository
until they are published to the GitHub wiki.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Participation is covered by
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). For security issues, see
[SECURITY.md](SECURITY.md). Accessibility notes are in
[ACCESSIBILITY.md](ACCESSIBILITY.md).

## Licence

MIT — see [LICENSE](LICENSE).
