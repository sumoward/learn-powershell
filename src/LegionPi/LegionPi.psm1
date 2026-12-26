<#
.SYNOPSIS
    LegionPi - health-check and launch planning for a local Pi swarm.

.DESCRIPTION
    A small PowerShell module that checks the pieces of a local agent swarm
    (Ollama, a local model server, the swarm dashboard/API, WSL and a tmux
    session) and turns the results into objects, not text. Because every
    check returns a PSCustomObject, results compose with the pipeline:

        Get-LegionPiHealth | Where-Object Status -ne 'Up' | Format-Table

    From a health snapshot the module builds a launch plan (also objects):
    start Ollama if it is down but installed, create the tmux session with
    its panes if it is missing, wait for endpoints, or do nothing. Executing
    a plan honours -WhatIf through SupportsShouldProcess, so the default
    experience is "show me what you would do" and launching is opt-in.

    The core logic is deliberately platform-neutral and dependency-injected
    (HTTP probe, command resolver and tmux probe are scriptblock parameters
    with real defaults), which is what makes it unit-testable with Pester on
    any OS. Only the default executor touches Windows-specific behaviour,
    and it guards itself.
#>

Set-StrictMode -Version Latest

# --------------------------------------------------------------------------
# Internal helpers (not exported)
# --------------------------------------------------------------------------

function Get-ConfigValue {
    # Read a named value from either a hashtable (from a .psd1 data file) or
    # a PSCustomObject (from JSON), so both config formats normalise the same.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Name,
        $Default = $null
    )
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $Default
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $Default
}

function New-HealthResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [ValidateSet('Http', 'Command', 'Tmux')] [string] $Kind,
        [Parameter(Mandatory)] [string] $Target,
        [Parameter(Mandatory)] [ValidateSet('Up', 'Down', 'Missing', 'Skipped')] [string] $Status,
        [int] $LatencyMs = -1,
        [string] $Detail = ''
    )
    [pscustomobject]@{
        PSTypeName = 'LegionPi.HealthResult'
        Name       = $Name
        Kind       = $Kind
        Target     = $Target
        Status     = $Status
        LatencyMs  = $LatencyMs
        Detail     = $Detail
        CheckedAt  = (Get-Date).ToString('o')
    }
}

function Invoke-DefaultHttpProbe {
    # The real HTTP probe. Returns an object with StatusCode; throws on
    # connection failure/timeout so the caller can record a Down result.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Url,
        [Parameter(Mandatory)] [int] $TimeoutSec
    )
    $params = @{
        Uri            = $Url
        Method         = 'Get'
        TimeoutSec     = $TimeoutSec
        ErrorAction    = 'Stop'
    }
    # Windows PowerShell 5.1 needs -UseBasicParsing to avoid the IE engine;
    # PowerShell 7 removed the need (and the parameter's effect).
    if ($PSVersionTable.PSVersion.Major -lt 6) { $params.UseBasicParsing = $true }
    $response = Invoke-WebRequest @params
    [pscustomobject]@{ StatusCode = [int]$response.StatusCode }
}

function Test-DefaultTmuxSession {
    # Returns $true/$false for "session exists", or $null when neither WSL
    # nor a local tmux is available to ask.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SessionName,
        [string] $Distro = ''
    )
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        $wslArgs = @()
        if ($Distro) { $wslArgs += @('-d', $Distro) }
        $wslArgs += @('tmux', 'has-session', '-t', $SessionName)
        & wsl.exe @wslArgs 2>$null
        return ($LASTEXITCODE -eq 0)
    }
    if (Get-Command tmux -ErrorAction SilentlyContinue) {
        & tmux has-session -t $SessionName 2>$null
        return ($LASTEXITCODE -eq 0)
    }
    return $null
}

# --------------------------------------------------------------------------
# Configuration
# --------------------------------------------------------------------------

function Get-LegionPiConfig {
    <#
    .SYNOPSIS
        Load and validate LegionPi configuration, merging over defaults.
    .DESCRIPTION
        With no -Path, returns the built-in defaults for the Legion layout
        (Ollama on 11434, Basalt on 8080, swarm dashboard/API on 8790/8791).
        With -Path, reads a .psd1 data file (Import-PowerShellDataFile, the
        idiomatic PowerShell config format - data only, no code execution)
        or a .json file, and merges it over the defaults. Invalid values
        throw terminating errors with messages that name the bad setting.
    .EXAMPLE
        Get-LegionPiConfig -Path ./config/legion-pi.psd1
    #>
    [CmdletBinding()]
    param(
        [string] $Path
    )

    $raw = $null
    if ($Path) {
        if (-not (Test-Path -LiteralPath $Path)) {
            throw "Config file not found: $Path"
        }
        switch ([System.IO.Path]::GetExtension($Path).ToLowerInvariant()) {
            '.psd1' { $raw = Import-PowerShellDataFile -LiteralPath $Path }
            '.json' { $raw = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
            default { throw "Unsupported config format '$Path' - use .psd1 or .json" }
        }
    }

    $timeoutSec = [int](Get-ConfigValue $raw 'TimeoutSec' 3)
    if ($timeoutSec -lt 1 -or $timeoutSec -gt 60) {
        throw "TimeoutSec must be between 1 and 60 (got $timeoutSec)"
    }

    $defaultEndpoints = @(
        @{ Name = 'Ollama';          Url = 'http://localhost:11434/api/tags'; Required = $true }
        @{ Name = 'Basalt';          Url = 'http://localhost:8080/';          Required = $false }
        @{ Name = 'SwarmDashboard';  Url = 'http://localhost:8790/';          Required = $false }
        @{ Name = 'SwarmApi';        Url = 'http://localhost:8791/';          Required = $false }
    )
    $rawEndpoints = Get-ConfigValue $raw 'Endpoints' $defaultEndpoints
    $endpoints = @(
        foreach ($endpoint in @($rawEndpoints)) {
            $name = [string](Get-ConfigValue $endpoint 'Name' '')
            $url  = [string](Get-ConfigValue $endpoint 'Url' '')
            if (-not $name) { throw 'Every endpoint needs a Name' }
            $uri = $null
            if (-not [uri]::TryCreate($url, [System.UriKind]::Absolute, [ref]$uri) -or
                $uri.Scheme -notin @('http', 'https')) {
                throw "Endpoint '$name' has an invalid Url: '$url'"
            }
            [pscustomobject]@{
                Name     = $name
                Url      = $url
                Required = [bool](Get-ConfigValue $endpoint 'Required' $false)
            }
        }
    )
    if ($endpoints.Count -eq 0) { throw 'Config must define at least one endpoint' }
    $duplicate = $endpoints | Group-Object Name | Where-Object Count -gt 1 | Select-Object -First 1
    if ($duplicate) { throw "Duplicate endpoint name: $($duplicate.Name)" }

    $commands = @(
        foreach ($command in @(Get-ConfigValue $raw 'Commands' @('ollama', 'wsl'))) {
            [string]$command
        }
    ) | Where-Object { $_ }

    $rawTmux = Get-ConfigValue $raw 'Tmux' $null
    $sessionName = [string](Get-ConfigValue $rawTmux 'SessionName' 'pi-swarm')
    if ($sessionName -notmatch '^[A-Za-z0-9_-]+$') {
        throw "Tmux SessionName must be letters, digits, '-' or '_' (got '$sessionName')"
    }
    $panes = @(
        foreach ($pane in @(Get-ConfigValue $rawTmux 'Panes' @('lead', 'worker-1', 'worker-2', 'worker-3'))) {
            [string]$pane
        }
    ) | Where-Object { $_ }
    if ($panes.Count -eq 0) { throw 'Tmux Panes must not be empty' }
    $duplicatePane = $panes | Group-Object | Where-Object Count -gt 1 | Select-Object -First 1
    if ($duplicatePane) { throw "Duplicate tmux pane name: $($duplicatePane.Name)" }

    [pscustomobject]@{
        PSTypeName = 'LegionPi.Config'
        TimeoutSec = $timeoutSec
        Endpoints  = $endpoints
        Commands   = $commands
        Tmux       = [pscustomobject]@{
            Enabled     = [bool](Get-ConfigValue $rawTmux 'Enabled' $true)
            SessionName = $sessionName
            Distro      = [string](Get-ConfigValue $rawTmux 'Distro' '')
            Panes       = $panes
        }
        LogPath    = [string](Get-ConfigValue $raw 'LogPath' '')
    }
}

# --------------------------------------------------------------------------
# Health checks - everything returns objects for the pipeline
# --------------------------------------------------------------------------

function Test-LegionPiEndpoint {
    <#
    .SYNOPSIS
        Probe one HTTP endpoint and return a health-result object.
    .DESCRIPTION
        Never throws for a down endpoint: connection failures and timeouts
        become Status 'Down' with the error message in Detail, because a
        health check that crashes on the first failure checks nothing else.
        The -Probe scriptblock seam exists for tests; it receives the URL
        and timeout and returns an object with a StatusCode property.
    .EXAMPLE
        Test-LegionPiEndpoint -Name Ollama -Url http://localhost:11434/api/tags
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Url,
        [ValidateRange(1, 60)] [int] $TimeoutSec = 3,
        [scriptblock] $Probe
    )
    if (-not $Probe) { $Probe = ${function:Invoke-DefaultHttpProbe} }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $result = & $Probe $Url $TimeoutSec
        $stopwatch.Stop()
        $statusCode = [int](Get-ConfigValue $result 'StatusCode' 0)
        if ($statusCode -ge 200 -and $statusCode -lt 400) {
            New-HealthResult -Name $Name -Kind Http -Target $Url -Status Up `
                -LatencyMs ([int]$stopwatch.ElapsedMilliseconds) -Detail "HTTP $statusCode"
        }
        else {
            New-HealthResult -Name $Name -Kind Http -Target $Url -Status Down `
                -LatencyMs ([int]$stopwatch.ElapsedMilliseconds) -Detail "HTTP $statusCode"
        }
    }
    catch {
        $stopwatch.Stop()
        New-HealthResult -Name $Name -Kind Http -Target $Url -Status Down `
            -LatencyMs ([int]$stopwatch.ElapsedMilliseconds) -Detail $_.Exception.Message
    }
}

function Get-LegionPiHealth {
    <#
    .SYNOPSIS
        Run every configured check and emit one object per check.
    .DESCRIPTION
        Checks, in order: each HTTP endpoint, each required command
        (Get-Command), and the tmux session (via WSL on Windows, local
        tmux elsewhere). Output is a stream of LegionPi.HealthResult
        objects - filter, sort, group or convert to JSON as you like.
    .EXAMPLE
        Get-LegionPiHealth | Where-Object Status -ne 'Up'
    .EXAMPLE
        Get-LegionPiHealth -Config (Get-LegionPiConfig ./my.psd1) | ConvertTo-Json
    #>
    [CmdletBinding()]
    param(
        $Config,
        [scriptblock] $Probe,
        [scriptblock] $CommandResolver,
        [scriptblock] $TmuxProbe
    )
    if (-not $Config) { $Config = Get-LegionPiConfig }
    if (-not $CommandResolver) {
        $CommandResolver = { param($Name) Get-Command $Name -ErrorAction SilentlyContinue }
    }
    if (-not $TmuxProbe) {
        $TmuxProbe = { param($SessionName, $Distro) Test-DefaultTmuxSession -SessionName $SessionName -Distro $Distro }
    }

    foreach ($endpoint in $Config.Endpoints) {
        Write-Verbose "Probing $($endpoint.Name) at $($endpoint.Url)"
        $params = @{ Name = $endpoint.Name; Url = $endpoint.Url; TimeoutSec = $Config.TimeoutSec }
        if ($Probe) { $params.Probe = $Probe }
        Test-LegionPiEndpoint @params
    }

    foreach ($command in $Config.Commands) {
        $found = & $CommandResolver $command
        if ($found) {
            $source = [string](Get-ConfigValue $found 'Source' $command)
            New-HealthResult -Name $command -Kind Command -Target $command -Status Up -Detail $source
        }
        else {
            New-HealthResult -Name $command -Kind Command -Target $command -Status Missing `
                -Detail 'Not found on PATH'
        }
    }

    if ($Config.Tmux.Enabled) {
        $exists = & $TmuxProbe $Config.Tmux.SessionName $Config.Tmux.Distro
        if ($null -eq $exists) {
            New-HealthResult -Name $Config.Tmux.SessionName -Kind Tmux `
                -Target "tmux:$($Config.Tmux.SessionName)" -Status Skipped `
                -Detail 'Neither wsl.exe nor tmux available to ask'
        }
        elseif ($exists) {
            New-HealthResult -Name $Config.Tmux.SessionName -Kind Tmux `
                -Target "tmux:$($Config.Tmux.SessionName)" -Status Up `
                -Detail "$($Config.Tmux.Panes.Count) pane(s) configured"
        }
        else {
            New-HealthResult -Name $Config.Tmux.SessionName -Kind Tmux `
                -Target "tmux:$($Config.Tmux.SessionName)" -Status Missing `
                -Detail 'Session does not exist yet'
        }
    }
}

function Get-LegionPiSummary {
    <#
    .SYNOPSIS
        Summarise health results from the pipeline into counts + exit code.
    .DESCRIPTION
        Overall is Healthy when nothing is Down or Missing, Down when no
        check is Up, and Degraded in between. ExitCode maps 0/1/2 so a
        scheduled task or shell script can branch on it.
    .EXAMPLE
        Get-LegionPiHealth | Get-LegionPiSummary
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)] $Health
    )
    begin { $all = [System.Collections.Generic.List[object]]::new() }
    process { foreach ($item in @($Health)) { $all.Add($item) } }
    end {
        $up      = @($all | Where-Object Status -eq 'Up').Count
        $down    = @($all | Where-Object Status -eq 'Down').Count
        $missing = @($all | Where-Object Status -eq 'Missing').Count
        $skipped = @($all | Where-Object Status -eq 'Skipped').Count

        if ($down -eq 0 -and $missing -eq 0) { $overall = 'Healthy';  $exitCode = 0 }
        elseif ($up -eq 0)                   { $overall = 'Down';     $exitCode = 2 }
        else                                  { $overall = 'Degraded'; $exitCode = 1 }

        [pscustomobject]@{
            PSTypeName = 'LegionPi.Summary'
            Total      = $all.Count
            Up         = $up
            Down       = $down
            Missing    = $missing
            Skipped    = $skipped
            Overall    = $overall
            ExitCode   = $exitCode
        }
    }
}

function Write-LegionPiHealthLog {
    <#
    .SYNOPSIS
        Append one JSON line (summary + checks) to a health log file.
    .DESCRIPTION
        JSON Lines: one compact object per run, so the log stays greppable
        and can be read back with Get-Content | ConvertFrom-Json. Creates
        the parent directory if needed.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [object[]] $Health,
        [Parameter(Mandatory)] $Summary,
        [Parameter(Mandatory)] [string] $Path
    )
    $record = [ordered]@{
        timestamp = (Get-Date).ToString('o')
        summary   = $Summary
        checks    = $Health
    }
    $line = $record | ConvertTo-Json -Depth 6 -Compress
    if ($PSCmdlet.ShouldProcess($Path, 'Append health log line')) {
        $directory = Split-Path -Parent $Path
        if ($directory -and -not (Test-Path -LiteralPath $directory)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
        Add-Content -LiteralPath $Path -Value $line -Encoding UTF8
    }
    [pscustomobject]@{ Path = $Path; Line = $line }
}

# --------------------------------------------------------------------------
# Launch planning and execution
# --------------------------------------------------------------------------

function New-LegionPiLaunchPlan {
    <#
    .SYNOPSIS
        Turn a health snapshot into an ordered list of launch actions.
    .DESCRIPTION
        Pure decision logic - no processes are started here, which is what
        makes the interesting cases unit-testable. Rules:
          * Ollama endpoint Down + ollama command present -> StartOllama,
            then WaitForEndpoint. Command missing -> a Manual action.
          * tmux session Missing -> CreateTmuxSession with the configured
            panes. Session check Skipped -> Manual (cannot verify).
          * A required endpoint Down with no start action -> Manual.
          * Everything Up -> a single None action, so callers always get
            an explicit answer instead of an empty stream.
        Each action carries the human-readable Command it represents, so
        -WhatIf output and logs show exactly what would run.
    .EXAMPLE
        $health = Get-LegionPiHealth
        New-LegionPiLaunchPlan -Health $health | Format-Table Action, Target, Reason
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [object[]] $Health,
        $Config
    )
    if (-not $Config) { $Config = Get-LegionPiConfig }

    $actions = [System.Collections.Generic.List[object]]::new()
    $addAction = {
        param($Action, $Target, $Command, $Reason)
        $actions.Add([pscustomobject]@{
            PSTypeName = 'LegionPi.LaunchAction'
            Action     = $Action
            Target     = $Target
            Command    = $Command
            Reason     = $Reason
        })
    }
    # Key by kind+name: PowerShell hashtables are case-insensitive, so a
    # plain name key would let the 'ollama' command check overwrite the
    # 'Ollama' endpoint check (the tests caught exactly that).
    $byKindAndName = @{}
    foreach ($item in $Health) { $byKindAndName["$($item.Kind):$($item.Name)"] = $item }
    $find = { param($Kind, $Name) $byKindAndName["$Kind`:$Name"] }

    $ollama = & $find 'Http' 'Ollama'
    if ($ollama -and $ollama.Status -eq 'Down') {
        $ollamaCommand = & $find 'Command' 'ollama'
        if ($ollamaCommand -and $ollamaCommand.Status -eq 'Up') {
            & $addAction 'StartOllama' 'Ollama' 'ollama serve' 'Ollama endpoint is down but the ollama command is installed'
            & $addAction 'WaitForEndpoint' 'Ollama' "poll $($ollama.Target)" 'Wait for Ollama to accept requests before starting panes'
        }
        else {
            & $addAction 'Manual' 'Ollama' 'install Ollama, then re-run' 'Ollama endpoint is down and the ollama command was not found'
        }
    }

    if ($Config.Tmux.Enabled) {
        $session = & $find 'Tmux' $Config.Tmux.SessionName
        if ($session -and $session.Status -eq 'Missing') {
            $paneList = $Config.Tmux.Panes -join ', '
            & $addAction 'CreateTmuxSession' $Config.Tmux.SessionName `
                "tmux new-session -d -s $($Config.Tmux.SessionName)  # panes: $paneList" `
                'tmux session does not exist yet'
        }
        elseif ($session -and $session.Status -eq 'Skipped') {
            & $addAction 'Manual' $Config.Tmux.SessionName 'check WSL/tmux installation' `
                'Could not verify the tmux session (no wsl.exe or tmux found)'
        }
    }

    foreach ($endpoint in $Config.Endpoints) {
        if (-not $endpoint.Required -or $endpoint.Name -eq 'Ollama') { continue }
        $check = & $find 'Http' $endpoint.Name
        if ($check -and $check.Status -eq 'Down') {
            & $addAction 'Manual' $endpoint.Name "investigate $($endpoint.Url)" `
                "Required endpoint $($endpoint.Name) is down and has no automatic start action"
        }
    }

    if ($actions.Count -eq 0) {
        & $addAction 'None' '-' '-' 'Everything checked is up; nothing to launch'
    }
    $actions.ToArray()
}

function Invoke-LegionPiLaunchPlan {
    <#
    .SYNOPSIS
        Execute a launch plan, honouring -WhatIf / -Confirm.
    .DESCRIPTION
        Each action goes through ShouldProcess, so -WhatIf prints what
        would happen and returns Result 'Planned' without touching the
        machine. Real execution: StartOllama uses Start-Process with a
        hidden window; CreateTmuxSession drives wsl.exe (or local tmux)
        and checks $LASTEXITCODE, because native commands do not throw on
        failure in PowerShell; WaitForEndpoint polls with a deadline;
        Manual/None actions are reported, never executed. The -Executor
        scriptblock seam lets tests verify orchestration without starting
        real processes.
    .EXAMPLE
        New-LegionPiLaunchPlan -Health $health | Invoke-LegionPiLaunchPlan -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory, ValueFromPipeline)] $Plan,
        $Config,
        [scriptblock] $Executor,
        [ValidateRange(1, 300)] [int] $WaitTimeoutSec = 60
    )
    begin {
        if (-not $Config) { $Config = Get-LegionPiConfig }
        if (-not $Executor) {
            $Executor = {
                param($Action, $Config, $WaitTimeoutSec)
                switch ($Action.Action) {
                    'StartOllama' {
                        $startParams = @{ FilePath = 'ollama'; ArgumentList = 'serve'; ErrorAction = 'Stop' }
                        # -WindowStyle exists only on Windows editions.
                        if ($env:OS -eq 'Windows_NT') { $startParams.WindowStyle = 'Hidden' }
                        Start-Process @startParams
                        'Started ollama serve'
                    }
                    'CreateTmuxSession' {
                        $tmuxArgs = [System.Collections.Generic.List[string]]::new()
                        $tmuxArgs.AddRange([string[]]@('new-session', '-d', '-s', $Config.Tmux.SessionName, '-n', $Config.Tmux.Panes[0]))
                        foreach ($pane in $Config.Tmux.Panes | Select-Object -Skip 1) {
                            $tmuxArgs.AddRange([string[]]@(';', 'split-window', '-t', $Config.Tmux.SessionName, ';', 'select-pane', '-T', $pane))
                        }
                        $tmuxArgs.AddRange([string[]]@(';', 'select-layout', '-t', $Config.Tmux.SessionName, 'tiled'))
                        if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
                            $wslArgs = @()
                            if ($Config.Tmux.Distro) { $wslArgs += @('-d', $Config.Tmux.Distro) }
                            $wslArgs += 'tmux'
                            $wslArgs += $tmuxArgs.ToArray()
                            & wsl.exe @wslArgs
                        }
                        elseif (Get-Command tmux -ErrorAction SilentlyContinue) {
                            & tmux @($tmuxArgs.ToArray())
                        }
                        else {
                            throw 'Neither wsl.exe nor tmux is available'
                        }
                        if ($LASTEXITCODE -ne 0) {
                            throw "tmux exited with code $LASTEXITCODE"
                        }
                        "Created tmux session '$($Config.Tmux.SessionName)' with $($Config.Tmux.Panes.Count) pane(s)"
                    }
                    'WaitForEndpoint' {
                        $endpoint = $Config.Endpoints | Where-Object Name -eq $Action.Target | Select-Object -First 1
                        if (-not $endpoint) { throw "Unknown endpoint '$($Action.Target)'" }
                        $deadline = (Get-Date).AddSeconds($WaitTimeoutSec)
                        while ((Get-Date) -lt $deadline) {
                            $check = Test-LegionPiEndpoint -Name $endpoint.Name -Url $endpoint.Url -TimeoutSec $Config.TimeoutSec
                            if ($check.Status -eq 'Up') { return "$($endpoint.Name) is up ($($check.Detail))" }
                            Start-Sleep -Seconds 2
                        }
                        throw "$($endpoint.Name) did not come up within $WaitTimeoutSec seconds"
                    }
                    default { "No automatic action for '$($Action.Action)'" }
                }
            }
        }
    }
    process {
        foreach ($action in @($Plan)) {
            if ($action.Action -in @('None', 'Manual')) {
                [pscustomobject]@{
                    PSTypeName = 'LegionPi.LaunchResult'
                    Action = $action.Action; Target = $action.Target
                    Result = 'Skipped'; Detail = $action.Reason
                }
                continue
            }
            if ($PSCmdlet.ShouldProcess("$($action.Action) $($action.Target)", $action.Command)) {
                try {
                    $detail = & $Executor $action $Config $WaitTimeoutSec
                    [pscustomobject]@{
                        PSTypeName = 'LegionPi.LaunchResult'
                        Action = $action.Action; Target = $action.Target
                        Result = 'Executed'; Detail = [string]$detail
                    }
                }
                catch {
                    Write-Warning "$($action.Action) $($action.Target) failed: $($_.Exception.Message)"
                    [pscustomobject]@{
                        PSTypeName = 'LegionPi.LaunchResult'
                        Action = $action.Action; Target = $action.Target
                        Result = 'Failed'; Detail = $_.Exception.Message
                    }
                }
            }
            else {
                [pscustomobject]@{
                    PSTypeName = 'LegionPi.LaunchResult'
                    Action = $action.Action; Target = $action.Target
                    Result = 'Planned'; Detail = $action.Command
                }
            }
        }
    }
}

Export-ModuleMember -Function @(
    'Get-LegionPiConfig'
    'Test-LegionPiEndpoint'
    'Get-LegionPiHealth'
    'Get-LegionPiSummary'
    'Write-LegionPiHealthLog'
    'New-LegionPiLaunchPlan'
    'Invoke-LegionPiLaunchPlan'
)
