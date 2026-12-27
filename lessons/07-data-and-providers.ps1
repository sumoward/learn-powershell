# Lesson 7: JSON, CSV, data files and providers.
# Run:  pwsh ./lessons/07-data-and-providers.ps1

$dir = Join-Path ([System.IO.Path]::GetTempPath()) "lesson7-$([guid]::NewGuid())"
$null = New-Item -ItemType Directory -Path $dir

$rows = @(
    [pscustomobject]@{ Name = 'lead';     Minutes = 42 }
    [pscustomobject]@{ Name = 'worker-1'; Minutes = 17 }
)

# Objects go out to a format and come back as objects.
$rows | ConvertTo-Json -Compress
$csv = Join-Path $dir 'panes.csv'
$rows | Export-Csv $csv
$back = Import-Csv $csv
$back[0].Minutes.GetType().Name          # String: CSV has no types
($back | Measure-Object Minutes -Sum).Sum

# A .psd1 is data only: Import-PowerShellDataFile will not run code in it.
$psd1 = Join-Path $dir 'settings.psd1'
Set-Content $psd1 "@{ Name = 'pi-swarm'; Panes = 4 }"
(Import-PowerShellDataFile $psd1).Panes

# Providers make other stores look like drives.
$env:LESSON = 'on'
(Get-Item Env:LESSON).Value
"$(@(Get-ChildItem Env:).Count) environment variables"
Test-Path Function:prompt          # functions are items too

Remove-Item $dir -Recurse
Remove-Item Env:LESSON

# Try it: pipe Get-Process through ConvertTo-Json -Depth 1 and see why you
# Select-Object the properties you want first.
