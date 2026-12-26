# Ideas

Extension ideas discovered while building LegionPi, roughly in order of
payoff:

1. **Run it on the real Legion.** The launch path is tested through fakes
   and `-WhatIf`; first live run should be `-Launch -WhatIf`, then
   `-Launch`, watching whether `ollama serve` in a hidden window and the
   `wsl.exe tmux` pane layout behave. Pane commands (actually starting
   agents in each pane, not just naming panes) belong here too.
2. **Scheduled health logging.** A Windows scheduled task every 15 minutes
   appending to the JSON-lines log, plus a tiny `Get-LegionPiHistory`
   cmdlet that reads the log back (`Get-Content | ConvertFrom-Json`) and
   reports uptime per check. The log format was chosen for this.
3. **Restart, don't just start.** If the dashboard is down but the tmux
   session exists, the plan currently says Manual. A `RestartSwarmService`
   action (send-keys Ctrl-C + relaunch in the right pane) is the natural
   next rule — and a good excuse to learn `tmux send-keys` targeting.
4. **Toast / WhatsApp on state change.** Compare the summary with the last
   log line; notify only on Healthy→Degraded transitions, not every run.
5. **Parallel probes.** Checks run sequentially; with 3-second timeouts a
   fully-down machine takes ~12 seconds. PowerShell 7's
   `ForEach-Object -Parallel` (or runspaces on 5.1) would fix that and is
   a genuinely PowerShell-specific thing to learn next.
6. **PSScriptAnalyzer in CI** and a `build.ps1` (InvokeBuild) running
   analyse + test + manifest validation as one command.
7. **Publish to the PowerShell Gallery** once it has survived real use —
   the manifest already carries tags, licence and project URIs.
8. **Voice pane + model warm-up.** Add the voice service (8792) to the
   defaults and a `WarmModel` action that posts a tiny prompt to Ollama
   after `WaitForEndpoint`, so the first real request is not the slow one.
