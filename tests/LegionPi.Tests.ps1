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
