# Learning notes

## What PowerShell is good at

1. Passing objects between commands, so there is no text to re-parse.
2. Gluing together programs, web APIs, JSON and CSV in a few lines.
3. Discoverability: `Get-Command`, `Get-Help`, `Get-Member`.
4. Safe automation: `-WhatIf` and `-Confirm` come from one attribute.
5. Reaching all of .NET when a cmdlet is missing: `[System.IO.Path]::...`

## Surprises if you know Python, Java or Ruby

1. `-eq`, `-gt`, `-like`, not `==` or `>` (`>` redirects to a file).
2. Comparisons and hashtable keys ignore case.
3. Every uncaptured value in a function is returned.
4. Single-item results are not arrays: wrap with `@( )`.
5. Some errors do not reach `catch` without `-ErrorAction Stop`.
6. Native programs report failure in `$LASTEXITCODE`, not with exceptions.
7. Call a function as `Do-Thing $a $b`, not `Do-Thing($a, $b)`, which passes
   one array.

## Where next

`Get-Help about_Pipelines`, `about_Functions_Advanced`, `about_Scopes` (run
`Update-Help` first).
