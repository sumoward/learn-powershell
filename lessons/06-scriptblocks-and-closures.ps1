# Lesson 6: scriptblocks are values. This is how LegionPi is tested.
# Run:  pwsh ./lessons/06-scriptblocks-and-closures.ps1

$double = { param($n) $n * 2 }
& $double 21

# Pass behaviour in, with a real default the caller can replace.
function Test-Service {
    param(
        [string] $Url,
        [scriptblock] $Probe = { param($u) (Invoke-WebRequest $u -TimeoutSec 2).StatusCode }
    )
    try { "$Url -> $(& $Probe $Url)" }
    catch { "$Url -> down ($($_.Exception.Message))" }
}

Test-Service http://example.invalid -Probe { 200 }           # a fake
Test-Service http://example.invalid -Probe { throw 'refused' }

# A scriptblock looks variables up where it runs. GetNewClosure() freezes
# the values from where it was made.
function New-Greeter {
    param([string] $Greeting)
    { param($who) "$Greeting, $who" }.GetNewClosure()
}
$hello = New-Greeter 'Hello'
& $hello 'Breen'

# Try it: write New-Counter, returning a scriptblock that counts its calls.
# (Hint: closures copy variables, so count inside a hashtable.)
