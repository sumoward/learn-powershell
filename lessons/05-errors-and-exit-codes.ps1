# Lesson 5: two kinds of error, plus native exit codes.
# Run:  pwsh ./lessons/05-errors-and-exit-codes.ps1

# A non-terminating error is reported and the script carries on, so
# catch never sees it...
try {
    Get-Item ./no-such-file -ErrorAction Continue 2>$null
    'still running: catch was skipped'
}
catch { 'caught' }

# ...unless you make it terminating.
try {
    Get-Item ./no-such-file -ErrorAction Stop
}
catch [System.Management.Automation.ItemNotFoundException] {
    "caught: $($_.Exception.Message)"
}
finally {
    'finally always runs'
}

# throw is always terminating.
try { throw 'bad input' } catch { "caught: $_" }

# Native programs do not throw. Check $LASTEXITCODE yourself.
$shell = (Get-Process -Id $PID).Path
& $shell -NoProfile -Command 'exit 3'
"native exit code: $LASTEXITCODE"

# Try it: remove '-ErrorAction Continue', set $ErrorActionPreference = 'Stop'
# at the top, and see what changes.
