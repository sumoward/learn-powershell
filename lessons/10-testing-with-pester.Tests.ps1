# Lesson 10: tests with Pester 5 or later.
# Install once:  Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser
# Run:           Invoke-Pester ./lessons/10-testing-with-pester.Tests.ps1 -Output Detailed

BeforeAll {
    function Get-Greeting {
        param([string] $Name)
        $hour = (Get-Date).Hour
        if ($hour -lt 12) { "Good morning, $Name" } else { "Hello, $Name" }
    }
}

Describe 'Get-Greeting' {
    It 'says good morning before noon' {
        # Mock replaces a command for the length of the test.
        Mock Get-Date { [datetime]'2027-01-24T09:00:00' }
        Get-Greeting 'Breen' | Should -Be 'Good morning, Breen'
        Should -Invoke Get-Date -Times 1 -Exactly
    }

    It 'greets <Name> after noon' -ForEach @(@{ Name = 'Ada' }, @{ Name = 'Linus' }) {
        Mock Get-Date { [datetime]'2027-01-24T15:00:00' }
        Get-Greeting $Name | Should -Be "Hello, $Name"
    }
}

# Try it: add a test for exactly noon, then read tests/LegionPi.Tests.ps1.
