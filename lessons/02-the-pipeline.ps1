# Lesson 2: the pipeline verbs you use every day.
# Run:  pwsh ./lessons/02-the-pipeline.ps1

$checks = @(
    [pscustomobject]@{ Name = 'Ollama'; Status = 'Up';   LatencyMs = 12 }
    [pscustomobject]@{ Name = 'Basalt'; Status = 'Down'; LatencyMs = 3000 }
    [pscustomobject]@{ Name = 'Api';    Status = 'Up';   LatencyMs = 40 }
)

# A console formats a whole stream using the first object's columns, so this
# script ends each pipeline in Out-Host to show every result on its own.

# Filter. $_ is the object currently in the pipeline.
$checks | Where-Object { $_.Status -eq 'Up' } | Out-Host
# The short form, for a single comparison:
$checks | Where-Object Status -ne 'Up' | Out-Host

# Transform, sort, group, measure.
$checks | ForEach-Object { '{0} took {1} ms' -f $_.Name, $_.LatencyMs }
$checks | Sort-Object LatencyMs | Out-Host
$checks | Group-Object Status | Select-Object Name, Count | Out-Host
($checks | Measure-Object LatencyMs -Average).Average

# Format-* commands are for people and belong at the very end: they emit
# formatting instructions, not your objects.
$checks | Format-Table -AutoSize

# Try it: print the name of the slowest check that is Up.
