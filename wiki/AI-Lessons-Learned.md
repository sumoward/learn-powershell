# AI Lessons Learned

What the AI got wrong building LegionPi, and what PowerShell taught.

## What the AI got wrong

1. **Case-insensitive hashtables bit immediately.** The launch planner
   indexed health results by name in a hashtable. PowerShell hashtables
   are case-insensitive, so the `ollama` command check silently overwrote
   the `Ollama` endpoint check, and the planner concluded everything was
   fine on a cold start. Three Pester tests failed; the fix keys by
   `Kind:Name`. Lesson: in PowerShell, "Ollama" and "ollama" are the same
   dictionary key — design keys accordingly, and let tests with realistic
   names catch it.
2. **Native commands don't throw.** The first draft of the tmux executor
   assumed a failed `wsl.exe tmux ...` would raise. It doesn't:
   PowerShell native commands set `$LASTEXITCODE` and carry on (the
   `$PSNativeCommandUseErrorActionPreference` behaviour is opt-in and
   version-dependent). The executor now checks `$LASTEXITCODE`
   explicitly and throws a real error the caller can record as `Failed`.
3. **5.1 vs 7 differences are easy to forget when you only run 7.**
   `Invoke-WebRequest` needs `-UseBasicParsing` on Windows PowerShell 5.1
   (else it drives the IE engine); `Start-Process -WindowStyle` exists
   only on Windows; ternary/`??` operators don't exist on 5.1 at all. The
   module branches on `$PSVersionTable` / `$env:OS` and avoids 7-only
   syntax, because the Legion is exactly where 5.1 still lives.
4. **A health check must not crash on the first failure.** The natural
   first draft let `Invoke-WebRequest` throw straight through. A checker
   that dies on the first down service checks nothing else — so probe
   failures are caught and returned as `Status = Down` objects with the
   error in `Detail`. Errors as data, at the boundary; terminating errors
   only for genuinely invalid input (bad config).

## What PowerShell taught

1. **Objects in the pipeline is a real design force.** Once checks return
   `[pscustomobject]`s, `Where-Object Status -ne 'Up'`, `Group-Object`,
   `ConvertTo-Json` and `Format-Table` all work for free, and the summary
   cmdlet is just a pipeline stage with `begin`/`process`/`end`. Compared
   with the Bash day (Day 9), where output was text to re-parse, this
   felt like the language doing half the architecture.
2. **Scriptblocks are dependency injection.** Passing
   `-Probe { param($Url, $TimeoutSec) ... }` as a parameter default is
   all the mocking framework the tests needed — no Pester `Mock` of
   cmdlets inside the module, no interfaces. `.GetNewClosure()` captures
   per-test state. This is the single most reusable trick from the day.
3. **`SupportsShouldProcess` is a gift.** Declaring it gives `-WhatIf`
   and `-Confirm` with correct propagation from the entry script into the
   executor for almost no code, and makes "preview before you touch the
   machine" the default posture rather than a bespoke flag.
4. **`.psd1` data files are the right config format.** `Import-PowerShellDataFile`
   reads hashtables/arrays/strings and refuses to execute code — config
   that cannot run anything, with comments allowed. JSON is supported
   too, normalised through one helper, but `.psd1` is the idiomatic home
   turf.
5. **Advanced functions earn their keep.** `[CmdletBinding()]`,
   `ValidateRange`, `ValueFromPipeline`, comment-based help and
   `Write-Verbose`/`Write-Warning` streams make the module feel like
   built-in cmdlets — `Get-Help Get-LegionPiHealth -Examples` just works.
6. **StrictMode catches typos, not logic.** `Set-StrictMode -Version Latest`
   is on, and it did not catch the hashtable collision — that took tests
   with realistic data. Both, always.

## What the review caught

The first build had 24 green tests. Running it by hand in PowerShell 7 and a
real tmux found what fakes had hidden:

1. `tmux has-session -t pi-swarm` also matches `pi-swarm-old`. Ask for
   `=pi-swarm`.
2. A detached session is 80x24, so splitting it repeatedly runs out of room
   and leaves a half-built session. The first pane was never titled either.
3. Arguments to `wsl.exe` without `-e` pass through a Linux shell, where `;`
   ends the command (from the WSL documentation; not run on Windows).
4. `[bool]'false'` is `$true`, so `"Enabled": "false"` enabled tmux.
5. `-WhatIf` and `-Confirm` set preference variables that module functions do
   not see. `-Confirm` launched without asking, and `-WhatIf` still wrote the
   health log from an interactive session.
6. `ForEach-Object Name` obeys `-WhatIf`: it printed "Retrieve the value"
   lines instead of returning names. `ForEach-Object { $_.Name }` does not.
7. A started server inherits stdout, so `$out = ... -Launch` hung. On Linux,
   `-RedirectStandardOutput` stops being drained when PowerShell exits.
8. "Everything checked is up" was printed while endpoints were down.

Lesson: an injected fake proves the decision logic, not the command line it
stands in for.
