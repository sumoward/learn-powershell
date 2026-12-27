# Pester 5 tests for the LegionPi module.
# Run from the repo root:  Invoke-Pester ./tests
#
# The module's seams (scriptblock parameters for the HTTP probe, command
# resolver, tmux probe and plan executor) are what make these tests
# deterministic on any OS - no real Ollama, WSL or tmux required. That is
# the PowerShell-flavoured version of dependency injection: scriptblocks
# are first-class values, so a fake is just a literal { ... }.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../src/LegionPi/LegionPi.psd1') -Force

    # A fake probe that answers from a URL -> status-code map; a status of
    # 0 means "throw, like a refused connection".
    function New-FakeProbe {
        param([hashtable] $StatusByUrlFragment)
        $map = $StatusByUrlFragment
        return {
            param($Url, $TimeoutSec)
            foreach ($fragment in $map.Keys) {
                if ($Url -like "*$fragment*") {
                    if ($map[$fragment] -eq 0) { throw "Connection refused: $Url" }
                    return [pscustomobject]@{ StatusCode = $map[$fragment] }
                }
            }
            throw "No fake response configured for $Url"
        }.GetNewClosure()
    }

    function New-Health {
        param($Name, $Kind, $Status)
        [pscustomobject]@{
            Name = $Name; Kind = $Kind; Target = $Name; Status = $Status
            LatencyMs = 1; Detail = ''; CheckedAt = '2026-12-26T00:00:00Z'
        }
    }
}

Describe 'Get-LegionPiConfig' {
    It 'returns Legion defaults with no path' {
        $config = Get-LegionPiConfig
        $config.TimeoutSec | Should -Be 3
        $config.Endpoints.Name | Should -Contain 'Ollama'
        ($config.Endpoints | Where-Object Name -eq 'Ollama').Url |
            Should -Be 'http://localhost:11434/api/tags'
        $config.Tmux.SessionName | Should -Be 'pi-swarm'
        $config.Tmux.Panes | Should -Be @('lead', 'worker-1', 'worker-2', 'worker-3')
    }

    It 'loads the shipped example .psd1' {
        $config = Get-LegionPiConfig -Path (Join-Path $PSScriptRoot '../config/legion-pi.example.psd1')
        $config.Endpoints.Count | Should -Be 4
        $config.Commands | Should -Contain 'wsl'
    }

    It 'merges a partial JSON config over the defaults' {
        $path = Join-Path $TestDrive 'partial.json'
        '{"TimeoutSec": 9, "Tmux": {"SessionName": "swarm-2"}}' | Set-Content $path
        $config = Get-LegionPiConfig -Path $path
        $config.TimeoutSec | Should -Be 9
        $config.Tmux.SessionName | Should -Be 'swarm-2'
        $config.Tmux.Panes.Count | Should -Be 4   # untouched default survives
        $config.Endpoints.Count | Should -Be 4
    }

    It 'rejects an out-of-range timeout' {
        $path = Join-Path $TestDrive 'bad-timeout.psd1'
        '@{ TimeoutSec = 999 }' | Set-Content $path
        { Get-LegionPiConfig -Path $path } | Should -Throw '*TimeoutSec*'
    }

    It 'rejects a non-HTTP endpoint URL' {
        $path = Join-Path $TestDrive 'bad-url.psd1'
        "@{ Endpoints = @(@{ Name = 'X'; Url = 'ftp://example.invalid' }) }" | Set-Content $path
        { Get-LegionPiConfig -Path $path } | Should -Throw '*invalid Url*'
    }

    It 'rejects duplicate endpoint names and pane names' {
        $path = Join-Path $TestDrive 'dupes.psd1'
        "@{ Endpoints = @(@{Name='A';Url='http://localhost:1/'}, @{Name='A';Url='http://localhost:2/'}) }" |
            Set-Content $path
        { Get-LegionPiConfig -Path $path } | Should -Throw '*Duplicate endpoint*'

        $path2 = Join-Path $TestDrive 'dupes2.psd1'
        "@{ Tmux = @{ Panes = @('lead', 'lead') } }" | Set-Content $path2
        { Get-LegionPiConfig -Path $path2 } | Should -Throw '*Duplicate tmux pane*'
    }

    It 'throws for a missing config file' {
        { Get-LegionPiConfig -Path (Join-Path $TestDrive 'nope.psd1') } |
            Should -Throw '*not found*'
    }
}

Describe 'Test-LegionPiEndpoint' {
    It 'reports Up for a 200 and measures latency' {
        $result = Test-LegionPiEndpoint -Name Ollama -Url 'http://localhost:11434/api/tags' `
            -Probe { param($Url, $TimeoutSec) [pscustomobject]@{ StatusCode = 200 } }
        $result.Status | Should -Be 'Up'
        $result.Detail | Should -Be 'HTTP 200'
        $result.LatencyMs | Should -BeGreaterOrEqual 0
    }

    It 'reports Down (not throw) for a 500' {
        $result = Test-LegionPiEndpoint -Name X -Url 'http://localhost:9/' `
            -Probe { param($Url, $TimeoutSec) [pscustomobject]@{ StatusCode = 500 } }
        $result.Status | Should -Be 'Down'
        $result.Detail | Should -Be 'HTTP 500'
    }

    It 'reports Down with the error message when the probe throws' {
        $result = Test-LegionPiEndpoint -Name X -Url 'http://localhost:9/' `
            -Probe { param($Url, $TimeoutSec) throw 'Connection refused' }
        $result.Status | Should -Be 'Down'
        $result.Detail | Should -Match 'Connection refused'
    }
}

Describe 'Get-LegionPiHealth' {
    It 'emits one pipeline object per check, filterable by Status' {
        $health = @(Get-LegionPiHealth `
            -Probe (New-FakeProbe @{ '11434' = 200; '8080' = 0; '8790' = 200; '8791' = 200 }) `
            -CommandResolver { param($Name) if ($Name -eq 'ollama') { [pscustomobject]@{ Source = 'C:\ollama.exe' } } } `
            -TmuxProbe { param($Session, $Distro) $false })

        $health.Count | Should -Be 7   # 4 endpoints + 2 commands + 1 tmux
        @($health | Where-Object Status -eq 'Up').Count | Should -Be 4
        ($health | Where-Object Name -eq 'Basalt').Status | Should -Be 'Down'
        ($health | Where-Object Name -eq 'wsl').Status | Should -Be 'Missing'
        ($health | Where-Object Kind -eq 'Tmux').Status | Should -Be 'Missing'
    }

    It 'marks the tmux check Skipped when it cannot be asked' {
        $health = @(Get-LegionPiHealth `
            -Probe (New-FakeProbe @{ '11434' = 200; '8080' = 200; '8790' = 200; '8791' = 200 }) `
            -CommandResolver { param($Name) [pscustomobject]@{ Source = $Name } } `
            -TmuxProbe { param($Session, $Distro) $null })
        ($health | Where-Object Kind -eq 'Tmux').Status | Should -Be 'Skipped'
    }
}

Describe 'Get-LegionPiSummary' {
    It 'is Healthy/0 when everything is up or skipped' {
        $summary = @(
            New-Health 'a' 'Http' 'Up'
            New-Health 'b' 'Tmux' 'Skipped'
        ) | Get-LegionPiSummary
        $summary.Overall | Should -Be 'Healthy'
        $summary.ExitCode | Should -Be 0
    }

    It 'is Degraded/1 when some checks fail' {
        $summary = @(
            New-Health 'a' 'Http' 'Up'
            New-Health 'b' 'Http' 'Down'
        ) | Get-LegionPiSummary
        $summary.Overall | Should -Be 'Degraded'
        $summary.ExitCode | Should -Be 1
        $summary.Down | Should -Be 1
    }

    It 'is Down/2 when nothing is up' {
        $summary = @(
            New-Health 'a' 'Http' 'Down'
            New-Health 'b' 'Command' 'Missing'
        ) | Get-LegionPiSummary
        $summary.Overall | Should -Be 'Down'
        $summary.ExitCode | Should -Be 2
    }
}

Describe 'New-LegionPiLaunchPlan' {
    It 'plans nothing (explicit None) when all is up' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Up'
            New-Health 'ollama' 'Command' 'Up'
            New-Health 'pi-swarm' 'Tmux' 'Up'
        ))
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'None'
    }

    It 'plans StartOllama then WaitForEndpoint when Ollama is down but installed' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Down'
            New-Health 'ollama' 'Command' 'Up'
            New-Health 'pi-swarm' 'Tmux' 'Up'
        ))
        $plan.Action | Should -Be @('StartOllama', 'WaitForEndpoint')
        $plan[0].Command | Should -Be 'ollama serve'
    }

    It 'plans a Manual action when Ollama is down and not installed' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Down'
            New-Health 'ollama' 'Command' 'Missing'
            New-Health 'pi-swarm' 'Tmux' 'Up'
        ))
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'Manual'
        $plan[0].Reason | Should -Match 'not found'
    }

    It 'plans CreateTmuxSession naming every pane when the session is missing' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Up'
            New-Health 'ollama' 'Command' 'Up'
            New-Health 'pi-swarm' 'Tmux' 'Missing'
        ))
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'CreateTmuxSession'
        $plan[0].Command | Should -Match 'lead, worker-1, worker-2, worker-3'
    }

    It 'orders Ollama before tmux on a cold start' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Down'
            New-Health 'ollama' 'Command' 'Up'
            New-Health 'pi-swarm' 'Tmux' 'Missing'
        ))
        $plan.Action | Should -Be @('StartOllama', 'WaitForEndpoint', 'CreateTmuxSession')
    }
}

Describe 'Invoke-LegionPiLaunchPlan' {
    It 'executes actions through the executor and reports results' {
        $script:executed = @()
        $plan = @(
            [pscustomobject]@{ Action = 'StartOllama'; Target = 'Ollama'; Command = 'ollama serve'; Reason = 'test' }
            [pscustomobject]@{ Action = 'Manual'; Target = 'Basalt'; Command = 'look'; Reason = 'manual step' }
        )
        $results = @($plan | Invoke-LegionPiLaunchPlan -Executor {
            param($Action, $Config, $WaitTimeoutSec)
            $script:executed += $Action.Action
            "did $($Action.Action)"
        })
        $script:executed | Should -Be @('StartOllama')   # Manual never executes
        $results[0].Result | Should -Be 'Executed'
        $results[1].Result | Should -Be 'Skipped'
    }

    It 'reports Planned and executes nothing under -WhatIf' {
        $script:executed = @()
        $plan = @(
            [pscustomobject]@{ Action = 'CreateTmuxSession'; Target = 'pi-swarm'; Command = 'tmux new-session'; Reason = 'test' }
        )
        $results = @($plan | Invoke-LegionPiLaunchPlan -WhatIf -Executor {
            param($Action, $Config, $WaitTimeoutSec)
            $script:executed += $Action.Action
            'should not happen'
        })
        $script:executed.Count | Should -Be 0
        $results[0].Result | Should -Be 'Planned'
    }

    It 'captures executor failures as Failed instead of throwing' {
        $plan = @(
            [pscustomobject]@{ Action = 'StartOllama'; Target = 'Ollama'; Command = 'ollama serve'; Reason = 'test' }
        )
        $results = @($plan | Invoke-LegionPiLaunchPlan -WarningAction SilentlyContinue -Executor {
            param($Action, $Config, $WaitTimeoutSec) throw 'ollama exploded'
        })
        $results[0].Result | Should -Be 'Failed'
        $results[0].Detail | Should -Match 'exploded'
    }
}

Describe 'Write-LegionPiHealthLog' {
    It 'appends one parseable JSON line per call, creating directories' {
        $path = Join-Path $TestDrive 'nested/health.jsonl'
        $health = @(New-Health 'Ollama' 'Http' 'Up')
        $summary = $health | Get-LegionPiSummary

        Write-LegionPiHealthLog -Health $health -Summary $summary -Path $path | Out-Null
        Write-LegionPiHealthLog -Health $health -Summary $summary -Path $path | Out-Null

        $lines = @(Get-Content $path)
        $lines.Count | Should -Be 2
        $record = $lines[0] | ConvertFrom-Json
        $record.summary.Overall | Should -Be 'Healthy'
        $record.checks[0].Name | Should -Be 'Ollama'
    }
}

Describe 'Get-LegionPiConfig input validation' {
    It 'rejects <Label>' -ForEach @(
        @{ Label = 'a quoted boolean for Tmux Enabled'; Json = '{"Tmux":{"Enabled":"false"}}'; Message = '*Tmux Enabled must be*' }
        @{ Label = 'a quoted boolean for Required'; Json = '{"Endpoints":[{"Name":"A","Url":"http://localhost:1/","Required":"false"}]}'; Message = '*Required on endpoint*' }
        @{ Label = 'a non-numeric timeout'; Json = '{"TimeoutSec":"abc"}'; Message = '*TimeoutSec must be*' }
        @{ Label = 'a fractional timeout'; Json = '{"TimeoutSec":2.5}'; Message = '*TimeoutSec must be*' }
        @{ Label = 'a misspelt top-level key'; Json = '{"Endpoint":[]}'; Message = "*Unknown setting 'Endpoint'*" }
        @{ Label = 'a misspelt Tmux key'; Json = '{"Tmux":{"Session":"x"}}'; Message = "*Unknown setting 'Session'*" }
        @{ Label = 'a misspelt endpoint key'; Json = '{"Endpoints":[{"Name":"A","Uri":"http://localhost:1/"}]}'; Message = "*Unknown setting 'Uri'*" }
        @{ Label = 'a Tmux value that is not a table'; Json = '{"Tmux":"pi-swarm"}'; Message = '*Tmux must be a table*' }
        @{ Label = 'a wildcard command'; Json = '{"Commands":["*"]}'; Message = '*Commands entries*' }
        @{ Label = 'shell syntax in a pane name'; Json = '{"Tmux":{"Panes":["a; touch x"]}}'; Message = '*Tmux Panes entries*' }
        @{ Label = 'shell syntax in the distro'; Json = '{"Tmux":{"Distro":"a;b"}}'; Message = '*Distro must be*' }
        @{ Label = 'a session name ending in a newline'; Json = '{"Tmux":{"SessionName":"pi\n"}}'; Message = '*SessionName must be*' }
        @{ Label = 'a password in a URL'; Json = '{"Endpoints":[{"Name":"A","Url":"http://me:hunter2@localhost/"}]}'; Message = '*user name or password*' }
        @{ Label = 'a JSON array'; Json = '[1,2]'; Message = '*JSON object*' }
        @{ Label = 'an empty file'; Json = ''; Message = '*JSON object*' }
    ) {
        $path = Join-Path $TestDrive 'invalid.json'
        Set-Content -LiteralPath $path -Value $Json
        { Get-LegionPiConfig -Path $path } | Should -Throw $Message
    }

    It 'accepts real booleans and an empty Commands list' {
        $path = Join-Path $TestDrive 'ok.json'
        '{"Commands":[],"Tmux":{"Enabled":false}}' | Set-Content $path
        $config = Get-LegionPiConfig -Path $path
        $config.Commands.Count | Should -Be 0
        $config.Tmux.Enabled | Should -BeFalse
    }
}

Describe 'Single-item arrays in config' {
    It 'rejects <Json>' -ForEach @(
        @{ Json = '{"TimeoutSec":[5]}' }
        @{ Json = '{"Tmux":{"Enabled":[false]}}' }
        @{ Json = '{"Tmux":[{"SessionName":"x"}]}' }
        @{ Json = '{"Tmux":[]}' }
        @{ Json = '{"Endpoints":[{"Name":"a","Url":"http://localhost/","Required":[true]}]}' }
    ) {
        $path = Join-Path $TestDrive 'array.json'
        Set-Content -LiteralPath $path -Value $Json
        { Get-LegionPiConfig -Path $path } | Should -Throw
    }

    It 'still reads one-entry name lists' {
        $path = Join-Path $TestDrive 'one.json'
        '{"Commands":["ollama"],"Tmux":{"Panes":["solo"]}}' | Set-Content $path
        $config = Get-LegionPiConfig -Path $path
        $config.Commands | Should -Be @('ollama')
        $config.Tmux.Panes | Should -Be @('solo')
    }
}

Describe 'Command check' {
    It 'does not count a PowerShell function as a command on PATH' {
        function global:legionpi-only-a-function { }
        try {
            $config = Get-LegionPiConfig
            $config.Commands = @('legionpi-only-a-function')
            $config.Tmux.Enabled = $false
            $health = Get-LegionPiHealth -Config $config -Probe { [pscustomobject]@{ StatusCode = 200 } }
            ($health | Where-Object Kind -eq 'Command').Status | Should -Be 'Missing'
        }
        finally {
            Remove-Item function:legionpi-only-a-function
        }
    }
}

Describe 'Launch plan reasons' {
    It 'does not claim everything is up when something is down' {
        $plan = @(New-LegionPiLaunchPlan -Health @(
            New-Health 'Ollama' 'Http' 'Up'
            New-Health 'Basalt' 'Http' 'Down'
        ))
        $plan[0].Action | Should -Be 'None'
        $plan[0].Reason | Should -Match 'Basalt'
        $plan[0].Reason | Should -Not -Match 'Everything'
    }

    It 'says when the ollama command was never checked' {
        $plan = @(New-LegionPiLaunchPlan -Health @(New-Health 'Ollama' 'Http' 'Down'))
        $plan[0].Reason | Should -Match 'not checked'
    }
}

Describe 'Launch ordering' {
    It 'skips the wait when the service failed to start' {
        $plan = @(
            [pscustomobject]@{ Action = 'StartOllama'; Target = 'Ollama'; Command = 'ollama serve'; Reason = 't' }
            [pscustomobject]@{ Action = 'WaitForEndpoint'; Target = 'Ollama'; Command = 'poll'; Reason = 't' }
        )
        $results = @($plan | Invoke-LegionPiLaunchPlan -WarningAction SilentlyContinue -Executor { throw 'no' })
        $results.Result | Should -Be @('Failed', 'Skipped')
    }

    It 'plans without executing under -Preview' {
        $plan = [pscustomobject]@{ Action = 'StartOllama'; Target = 'Ollama'; Command = 'ollama serve'; Reason = 't' }
        $results = @($plan | Invoke-LegionPiLaunchPlan -Preview -Executor { throw 'should not run' })
        $results[0].Result | Should -Be 'Planned'
    }
}

Describe 'Reaching tmux' {
    It 'goes through wsl.exe -e on Windows so no Linux shell re-parses arguments' {
        $previous = $env:OS
        $env:OS = 'Windows_NT'
        try {
            InModuleScope LegionPi {
                Mock Get-Command { $true } -ParameterFilter { $Name -eq 'wsl.exe' }
                $tmux = Get-TmuxCommand -Distro 'Ubuntu'
                $tmux.File | Should -Be 'wsl.exe'
                $tmux.Prefix | Should -Be @('-d', 'Ubuntu', '-e', 'tmux')
            }
        }
        finally {
            $env:OS = $previous
        }
    }

    It 'reports the session missing, not skipped, when WSL has no tmux' {
        InModuleScope LegionPi {
            Mock Get-TmuxCommand { [pscustomobject]@{ File = 'wsl.exe'; Prefix = @('-e', 'tmux') } }
            Mock Invoke-Tmux { [pscustomobject]@{ ExitCode = 1; Output = 'execvpe(tmux) failed' } }
            $config = Get-LegionPiConfig
            $config.Endpoints = @()
            $config.Commands = @()
            $health = Get-LegionPiHealth -Config $config
            $health.Status | Should -Be 'Missing'
            ($health | Get-LegionPiSummary).Overall | Should -Not -Be 'Healthy'
        }
    }

    It 'removes a half-built session when a split fails' {
        InModuleScope LegionPi {
            Mock Get-TmuxCommand { [pscustomobject]@{ File = 'tmux'; Prefix = @() } }
            Mock Invoke-Tmux {
                [pscustomobject]@{ ExitCode = [int]($Arguments[0] -eq 'split-window'); Output = '%0' }
            }
            { New-DefaultTmuxSession -SessionName 'half' -Panes 'a', 'b' } | Should -Throw '*split-window*'
            Should -Invoke Invoke-Tmux -Times 1 -Exactly -ParameterFilter { $Arguments[0] -eq 'kill-session' }
        }
    }
}

Describe 'Real tmux' -Skip:($env:OS -eq 'Windows_NT' -or -not (Get-Command tmux -ErrorAction SilentlyContinue)) {
    BeforeAll {
        # A private tmux server, so nothing touches the sessions of whoever
        # runs the tests.
        $script:savedTmux = $env:TMUX
        $script:savedTmuxDir = $env:TMUX_TMPDIR
        $script:tmuxDir = Join-Path ([System.IO.Path]::GetTempPath()) "lp-$PID"
        New-Item -ItemType Directory -Path $script:tmuxDir -Force | Out-Null
        $env:TMUX = $null
        $env:TMUX_TMPDIR = $script:tmuxDir
    }

    AfterAll {
        & tmux kill-server 2>$null
        $env:TMUX = $script:savedTmux
        $env:TMUX_TMPDIR = $script:savedTmuxDir
        Remove-Item -LiteralPath $script:tmuxDir -Recurse -Force
    }

    It 'creates every pane, titled, even with more than fit in 80x24' {
        $path = Join-Path $TestDrive 'panes.json'
        $panes = 1..10 | ForEach-Object { "p$_" }
        @{ Tmux = @{ SessionName = 'many'; Panes = $panes } } | ConvertTo-Json -Depth 3 | Set-Content $path
        $config = Get-LegionPiConfig -Path $path
        $plan = [pscustomobject]@{ Action = 'CreateTmuxSession'; Target = 'many'; Command = 'tmux'; Reason = 't' }

        $result = $plan | Invoke-LegionPiLaunchPlan -Config $config

        $result.Result | Should -Be 'Executed'
        @(& tmux list-panes -t '=many:' -F '#{pane_index}').Count | Should -Be 10
    }

    It 'does not mistake a longer session name for the one asked about' {
        & tmux new-session -d -s 'pi-swarm-old'
        InModuleScope LegionPi {
            Test-DefaultTmuxSession -SessionName 'pi-swarm' | Should -BeFalse
            Test-DefaultTmuxSession -SessionName 'pi-swarm-old' | Should -BeTrue
        }
    }

    It 'leaves an existing session alone when creation fails' {
        & tmux new-session -d -s 'keep'
        InModuleScope LegionPi {
            { New-DefaultTmuxSession -SessionName 'keep' -Panes 'a' } | Should -Throw '*new-session*'
            Test-DefaultTmuxSession -SessionName 'keep' | Should -BeTrue
        }
    }
}

Describe 'Starting ollama' -Skip:($env:OS -eq 'Windows_NT') {
    It 'releases the caller''s output and keeps logging to a file' {
        $bin = Join-Path $TestDrive 'bin'
        New-Item -ItemType Directory -Path $bin | Out-Null
        $fake = Join-Path $bin 'ollama'
        Set-Content -LiteralPath $fake -Value "#!/bin/sh`nsleep 3`necho late-line"
        & chmod +x $fake
        $previous = $env:PATH
        $env:PATH = "$bin$([System.IO.Path]::PathSeparator)$previous"
        try {
            $module = Join-Path $PSScriptRoot '../src/LegionPi/LegionPi.psd1'
            $child = "Import-Module '$module'; [pscustomobject]@{ Action = 'StartOllama'; Target = 'Ollama'; " +
                "Command = 'ollama serve'; Reason = 't' } | Invoke-LegionPiLaunchPlan | ForEach-Object Detail"
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $detail = & (Get-Process -Id $PID).Path -NoProfile -Command $child
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 3
            $log = [regex]::Match("$detail", 'log: (.+)\)').Groups[1].Value
            Start-Sleep -Seconds 4
            Get-Content -LiteralPath $log | Should -Contain 'late-line'
            Remove-Item -LiteralPath $log
        }
        finally {
            $env:PATH = $previous
        }
    }
}

Describe 'Start-LegionPi.ps1' {
    BeforeAll {
        $script:shell = (Get-Process -Id $PID).Path
        $script:entry = Join-Path $PSScriptRoot '../Start-LegionPi.ps1'
        $script:config = Join-Path $TestDrive 'entry.json'
        @{
            TimeoutSec = 1
            Endpoints  = @(@{ Name = 'Ollama'; Url = 'http://127.0.0.1:1/' })
            Commands   = @()
            Tmux       = @{ Enabled = $false }
        } | ConvertTo-Json -Depth 3 | Set-Content $script:config
    }

    It 'exits 3, not 1 (degraded), for a bad config' {
        $bad = Join-Path $TestDrive 'bad.json'
        '{"TimeoutSec":0}' | Set-Content $bad
        $ErrorActionPreference = 'Continue'   # 5.1: stderr is not a test failure
        & $script:shell -NoProfile -File $script:entry -ConfigPath $bad 2>$null | Out-Null
        $LASTEXITCODE | Should -Be 3
    }

    It 'writes no health log under -WhatIf' {
        $log = Join-Path $TestDrive 'whatif.jsonl'
        $command = "& '$script:entry' -ConfigPath '$script:config' -LogPath '$log' -WhatIf"
        & $script:shell -NoProfile -Command $command | Out-Null
        Test-Path -LiteralPath $log | Should -BeFalse
    }

    It 'keeps stdout pure JSON with -Launch -WhatIf' {
        $cold = Join-Path $TestDrive 'cold.json'
        @{
            TimeoutSec = 1
            Endpoints  = @(@{ Name = 'Ollama'; Url = 'http://127.0.0.1:1/' })
            Commands   = @('ollama')
            Tmux       = @{ Enabled = $false }
        } | ConvertTo-Json -Depth 3 | Set-Content $cold
        $bin = Join-Path $TestDrive 'fakebin'
        New-Item -ItemType Directory -Path $bin | Out-Null
        $name = if ($env:OS -eq 'Windows_NT') { 'ollama.cmd' } else { 'ollama' }
        Set-Content -LiteralPath (Join-Path $bin $name) -Value '#!/bin/sh'
        if ($env:OS -ne 'Windows_NT') { & chmod +x (Join-Path $bin $name) }
        $previous = $env:PATH
        $env:PATH = "$bin$([System.IO.Path]::PathSeparator)$previous"
        try {
            $out = & $script:shell -NoProfile -File $script:entry -ConfigPath $cold -Json -Launch -WhatIf
        }
        finally {
            $env:PATH = $previous
        }
        $report = $out -join "`n" | ConvertFrom-Json
        $report.launch.Result | Should -Contain 'Planned'
    }

    It 'refuses -Json with a confirmation prompt for <Name>' -ForEach @(
        @{ Name = '-Launch'; Extra = @('-Launch') }
        @{ Name = '-LogPath'; Extra = @('-LogPath', 'unused.jsonl') }
    ) {
        $ErrorActionPreference = 'Continue'
        $out = & $script:shell -NoProfile -NonInteractive -File $script:entry -ConfigPath $script:config -Json -Confirm @Extra 2>&1
        $LASTEXITCODE | Should -Be 3
        "$out" | Should -Match '-Json cannot prompt'
    }

    It 'allows -Json with -Confirm:$false' {
        $command = "& '$script:entry' -ConfigPath '$script:config' -Json -Launch -Confirm:`$false"
        $out = & $script:shell -NoProfile -NonInteractive -Command $command
        ($out -join "`n" | ConvertFrom-Json).summary.Total | Should -Be 1
    }

    It 'honours -Confirm instead of launching unasked' {
        $cold = Join-Path $TestDrive 'confirm.json'
        @{
            TimeoutSec = 1
            Endpoints  = @(@{ Name = 'Ollama'; Url = 'http://127.0.0.1:1/' })
            Commands   = @('ollama')
            Tmux       = @{ Enabled = $false }
        } | ConvertTo-Json -Depth 3 | Set-Content $cold
        $bin = Join-Path $TestDrive 'confirmbin'
        New-Item -ItemType Directory -Path $bin | Out-Null
        $marker = Join-Path $TestDrive 'started'
        if ($env:OS -eq 'Windows_NT') {
            Set-Content -LiteralPath (Join-Path $bin 'ollama.cmd') -Value "echo x > `"$marker`""
        }
        else {
            Set-Content -LiteralPath (Join-Path $bin 'ollama') -Value "#!/bin/sh`necho x > '$marker'"
            & chmod +x (Join-Path $bin 'ollama')
        }
        $previous = $env:PATH
        $env:PATH = "$bin$([System.IO.Path]::PathSeparator)$previous"
        try {
            # -NonInteractive turns the confirmation prompt into an error.
            $ErrorActionPreference = 'Continue'
            & $script:shell -NoProfile -NonInteractive -File $script:entry -ConfigPath $cold -Launch -Confirm 2>$null |
                Out-Null
            $code = $LASTEXITCODE
        }
        finally {
            $env:PATH = $previous
        }
        $code | Should -Be 3
        Start-Sleep -Seconds 1
        Test-Path -LiteralPath $marker | Should -BeFalse
    }
}
