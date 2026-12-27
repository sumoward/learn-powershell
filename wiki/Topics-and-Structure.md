# Topics and structure

## Lessons

1. Discovery and objects
2. The pipeline
3. Types and collections
4. Functions and parameters
5. Errors and exit codes
6. Scriptblocks and closures
7. Data and providers
8. Modules and ShouldProcess
9. Parallel and jobs
10. Testing with Pester

## Where each idea appears in LegionPi

| Idea | Look at |
|---|---|
| Objects in the pipeline | `Get-LegionPiHealth`, `Get-LegionPiSummary` |
| `begin` / `process` / `end` | `Get-LegionPiSummary` |
| Data files and validation | `Get-LegionPiConfig` |
| Scriptblocks as dependencies | the `-Probe` and `-Executor` parameters |
| `-WhatIf` / `-Confirm` | `Invoke-LegionPiLaunchPlan`, `Start-LegionPi.ps1` |
| Native commands | `Invoke-Tmux` |
| Mocking | `tests/LegionPi.Tests.ps1`, "Reaching tmux" |

## Layout

- `src/LegionPi/`: the module and its manifest
- `Start-LegionPi.ps1`: entry point, output and exit codes
- `lessons/`: numbered lessons
- `tests/`: Pester tests
- `config/`, `examples/`: sample config and demo
