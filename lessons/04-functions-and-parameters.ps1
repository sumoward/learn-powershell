# Lesson 4: advanced functions behave like built-in commands.
# Run:  pwsh ./lessons/04-functions-and-parameters.ps1

function Get-Square {
    <#
    .SYNOPSIS
        Square each number.
    .EXAMPLE
        1..3 | Get-Square
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateRange(0, 1000)]
        [int] $Number
    )
    begin   { Write-Verbose 'starting' }
    process { $Number * $Number }      # once per pipeline item
    end     { Write-Verbose 'done' }
}

1..3 | Get-Square
Get-Square -Number 12 -Verbose         # -Verbose comes free
(Get-Help Get-Square).Synopsis

# Validation happens before your code runs.
try { Get-Square -Number -1 } catch { "rejected: $($_.Exception.Message)" }

# Anything a function does not capture becomes output, not just 'return'.
function Get-Noisy {
    $list = [System.Collections.ArrayList]::new()
    $list.Add('x')            # Add returns the index, which leaks out
    'result'
}
@(Get-Noisy)                  # 0, result  - fix with $null = $list.Add('x')

# Try it: give Get-Square a [switch] $AsText parameter.
