#Requires -Version 7.0
# Lesson 9: doing several things at once (PowerShell 7).
# Run:  pwsh ./lessons/09-parallel-and-jobs.ps1

# Each item runs in its own runspace: outside variables need $using:.
$delayMs = 300
$watch = [System.Diagnostics.Stopwatch]::StartNew()
1..4 | ForEach-Object -Parallel {
    Start-Sleep -Milliseconds $using:delayMs
    "finished $_"
} -ThrottleLimit 4
"took $($watch.ElapsedMilliseconds) ms, not 1200"

# Results arrive as they finish, so sort if order matters.

# A thread job runs in the background while you do something else.
$job = Start-ThreadJob { 6 * 7 }
$job | Receive-Job -Wait -AutoRemoveJob

# Try it: LegionPi probes endpoints one at a time. Probe them in parallel.
