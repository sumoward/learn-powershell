# Build Log

## Day 10 — 2026-12-26 — learn-powershell

1. Verified the live repo first: scaffold only (README, licence, community
   files, wiki seeds) plus `ACCESSIBILITY.md` from the standards-fill job,
   head `f897045`. No sample app yet, so Day 10 proceeded as planned.
2. No PowerShell on the build VM, so a portable PowerShell 7.4.6 tarball
   and Pester 5.6.1 (from the PowerShell Gallery package) were fetched
   into a local toolchains folder — same pattern as the portable Bats,
   ShellCheck, Zig and Lua used on earlier days. Nothing installed
   system-wide.
3. Built LegionPi as a proper module (`src/LegionPi/*.psm1` + `.psd1`
   manifest, 5.1/7 and Desktop/Core compatible) with a thin
   `Start-LegionPi.ps1` entry point, an annotated example `.psd1` config,
   a simulated cold-start demo, and staged CI in `docs/` (the GitHub App
   lacks the workflows permission).
4. First Pester run: 21 passed, 3 failed — all three from the
   case-insensitive hashtable collision between the `Ollama` endpoint and
   the `ollama` command (see AI-Lessons-Learned). Fixed by keying health
   lookups on `Kind:Name`; second run 24/24 green, manifest validates.
5. Ran the demo (simulated cold start: StartOllama → WaitForEndpoint →
   CreateTmuxSession, `-WhatIf` launch all `Planned`) and captured
   `examples/demo-output.txt`. Also ran the real entry script on the
   build VM: everything down/missing as expected there, plan correctly
   degraded to Manual + CreateTmuxSession, exit code 2.
6. Community standards were already complete in the scaffold
   (README replaced with the real one; licence, code of conduct,
   contributing, security, accessibility, issue/PR templates untouched).
   About/topics are not exposed by the connector; wiki pages are updated
   as sources under `wiki/` pending a browser session to publish to the
   GitHub wiki UI, same as previous days.
7. Not yet done, honestly: a live run on the Legion itself. The launch
   path is fake-tested and `-WhatIf`-previewed only. First item on the
   Ideas page.

## Review pass — learn-powershell

1. Ran the first build by hand in PowerShell 7 and a real tmux, and fixed
   what that found (see AI-Lessons-Learned).
2. Added input validation, exit code 3, ten numbered lessons and the missing
   wiki pages.
3. Moved CI from `docs/` to `.github/workflows/ci.yml`: Linux and Windows,
   plus Windows PowerShell 5.1.
4. Not tried: the live Legion, WSL, a real Ollama.
