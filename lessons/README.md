# Lessons

Ten short, runnable lessons for someone who already programs. Read the file,
predict the output, run it, then do the "Try it" at the bottom. Run each in
a fresh `pwsh -NoProfile` if something looks odd.

1. [Discovery and objects](01-discovery-and-objects.ps1): `Get-Command`, `Get-Help`, `Get-Member`
2. [The pipeline](02-the-pipeline.ps1): filter, transform, sort, group
3. [Types and collections](03-types-and-collections.ps1): quoting, hashtables, unrolling, `$null`
4. [Functions and parameters](04-functions-and-parameters.ps1): advanced functions and validation
5. [Errors and exit codes](05-errors-and-exit-codes.ps1): terminating, non-terminating, native
6. [Scriptblocks and closures](06-scriptblocks-and-closures.ps1): behaviour as a value
7. [Data and providers](07-data-and-providers.ps1): JSON, CSV, `.psd1`, `Env:`
8. [Modules and ShouldProcess](08-modules-and-shouldprocess.ps1): exports and `-WhatIf`
9. [Parallel and jobs](09-parallel-and-jobs.ps1): `ForEach-Object -Parallel` (PowerShell 7)
10. [Testing with Pester](10-testing-with-pester.Tests.ps1): `Describe`, `Mock`, `-ForEach`

```powershell
pwsh ./lessons/01-discovery-and-objects.ps1
Invoke-Pester ./lessons/10-testing-with-pester.Tests.ps1 -Output Detailed
```
