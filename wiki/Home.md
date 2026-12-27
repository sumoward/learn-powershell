# Learn PowerShell — Legion Pi launcher

Day 10 of the learn-repo series (2026-12-26). The sample app is **LegionPi**:
a health check and launcher for the Pi swarm on the Lenovo Legion — Ollama,
Basalt, the swarm dashboard/API, WSL, and the `pi-swarm` tmux session
(lead + three workers).

The PowerShell idea it is built around: **the pipeline carries objects, not
text**. Every check returns an object; filtering, summarising, JSON logging
and launch planning are all just downstream pipeline stages.

## Start here

1. `lessons/README.md` in the repo — ten numbered, runnable lessons.
2. `./Start-LegionPi.ps1` — health table + launch plan, starts nothing.
3. `./Start-LegionPi.ps1 -Launch -WhatIf` — preview a launch.
4. `pwsh ./examples/demo.ps1` — simulated cold start, runs anywhere.
5. `Invoke-Pester ./tests` — the Pester tests.

## Pages

- [Setup-and-Build](Setup-and-Build)
- [Topics-and-Structure](Topics-and-Structure)
- [Learning-Notes](Learning-Notes)
- [Ideas](Ideas) — extension ideas found while building.
- [AI-Lessons-Learned](AI-Lessons-Learned) — what the AI got wrong, what
  PowerShell taught.
- [Build-Log](Build-Log) — how Day 10 actually went.
