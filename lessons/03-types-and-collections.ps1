# Lesson 3: types, strings, arrays, hashtables and their surprises.
# Run:  pwsh ./lessons/03-types-and-collections.ps1

# Double quotes expand variables; single quotes do not.
$name = 'Legion'
"Hello $name, $($name.Length) letters"
'Hello $name'

# Comparisons are operators, and ignore case unless you prefix 'c'.
'ollama' -eq 'Ollama'      # True
'ollama' -ceq 'Ollama'     # False

# Hashtable keys ignore case too. This bit LegionPi: the 'ollama' command
# overwrote the 'Ollama' endpoint until the key included the kind.
$status = @{}
$status['Ollama'] = 'Down'
$status['ollama'] = 'Up'
"$($status.Count) key: $($status['Ollama'])"

# Casting a non-empty string to [bool] is always $true.
[bool]'false'

# Output unrolls collections: a function returning one item returns the
# item, not an array of one. @( ) guarantees an array.
function Get-One { @('only') }
(Get-One).GetType().Name        # String
@(Get-One).GetType().Name       # Object[]

# With a collection on the left, -eq filters instead of answering yes/no.
@(1, 2, 3, 2) -eq 2

# So put $null on the left.
$maybe = @($null, $null)
$null -eq $maybe                # False: the array itself is not null

# Splatting passes a hashtable as named parameters.
$params = @{ Year = 2027; Month = 1; Day = 24 }
(Get-Date @params).DayOfWeek

# Try it: make a case-sensitive hashtable with
# [System.Collections.Hashtable]::new([System.StringComparer]::Ordinal)
