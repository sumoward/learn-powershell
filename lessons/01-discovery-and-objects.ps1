# Lesson 1: discovery, and why everything is an object.
# Run:  pwsh ./lessons/01-discovery-and-objects.ps1

# Commands are named Verb-Noun, so you can guess and then search.
Get-Command -Verb Get -Noun *Date* | Select-Object Name, CommandType | Out-Host

# Get-Help reads the documentation:  Get-Help Get-ChildItem -Examples

# A command returns objects, not lines of text.
$now = Get-Date
$now.GetType().FullName
$now.DayOfWeek
$now.AddDays(30).ToString('yyyy-MM-dd')

# Get-Member answers "what can I do with this?"
Get-Date | Get-Member -MemberType Property | Select-Object -First 5 Name, Definition | Out-Host

# No awk or cut: ask for properties by name.
Get-Process |
    Sort-Object WorkingSet64 -Descending |
    Select-Object -First 3 Name, Id, @{ Name = 'MB'; Expression = { [math]::Round($_.WorkingSet64 / 1MB) } }

# Try it: find the command that lists environment variables, then use
# Get-Member on one of its results.
