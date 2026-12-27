# Every lesson has to keep running.
Describe 'Lessons' {
    It '<Name> runs cleanly' -ForEach @(
        Get-ChildItem (Join-Path $PSScriptRoot '../lessons') -Filter '0*.ps1' |
            ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }
    ) {
        if ($Name -like '09-*' -and $PSVersionTable.PSVersion.Major -lt 7) {
            Set-ItResult -Skipped -Because 'it needs PowerShell 7'
            return
        }
        $shell = (Get-Process -Id $PID).Path
        $output = & $shell -NoProfile -ExecutionPolicy Bypass -File $Path 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
        @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Count | Should -Be 0
    }

    It 'the Pester lesson passes' {
        $lesson = Join-Path $PSScriptRoot '../lessons/10-testing-with-pester.Tests.ps1'
        $shell = (Get-Process -Id $PID).Path
        $version = (Get-Module Pester).Version
        $command = "Import-Module Pester -RequiredVersion $version; " +
            "exit (Invoke-Pester '$lesson' -PassThru -Output None).FailedCount"
        & $shell -NoProfile -ExecutionPolicy Bypass -Command $command | Out-Null
        $LASTEXITCODE | Should -Be 0
    }
}
