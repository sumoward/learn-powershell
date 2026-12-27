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
    # The leading commas stop a one-item array arriving as its only item.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Name,
        $Default = $null
    )
    if ($null -eq $InputObject) { return , $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return , $InputObject[$Name] }
        return , $Default
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $property) { return , $property.Value }
    return , $Default
}

function Assert-ConfigTable {
    # A misspelt key would otherwise be ignored and the default used in
    # silence, so unknown keys are errors.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Label,
        [Parameter(Mandatory)] [string[]] $Allowed
    )
    if ($InputObject -is [System.Collections.IDictionary]) {
        $keys = @($InputObject.Keys)
    }
    elseif ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $keys = @($InputObject.PSObject.Properties | ForEach-Object { $_.Name })
    }
    else {
        throw "$Label must be a table of settings"
    }
    foreach ($key in $keys) {
        if ($key -notin $Allowed) {
            throw "Unknown setting '$key' in $Label (allowed: $($Allowed -join ', '))"
        }
    }
}

function Get-ConfigBoolean {
    # [bool]'false' is $true in PowerShell, so only real booleans pass.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [bool] $Default,
        [Parameter(Mandatory)] [string] $Label
    )
    $value = Get-ConfigValue $InputObject $Name $Default
    if ($value -isnot [bool]) {
        throw "$Label must be `$true or `$false (got '$value')"
    }
    $value
}

function Get-ConfigNameList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] $InputObject,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string[]] $Default,
        [Parameter(Mandatory)] [string] $Label
    )
    $value = Get-ConfigValue $InputObject $Name $Default
    foreach ($item in @($value)) {
        if ($null -eq $item -or ($item -is [string] -and $item -eq '')) { continue }
        if ($item -isnot [string] -or $item -notmatch '^[A-Za-z0-9_.+-]+\z') {
            throw "$Label entries may only use letters, digits, '.', '_', '+' or '-' (got '$item')"
        }
        $item
    }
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

function Get-TmuxCommand {
    # How to reach tmux: through WSL on Windows, directly elsewhere.
    # 'wsl.exe -e' skips the Linux shell, so arguments are never re-parsed.
    [CmdletBinding()]
    param([string] $Distro = '')
    if ($env:OS -eq 'Windows_NT' -and (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        $prefix = @()
        if ($Distro) { $prefix += @('-d', $Distro) }
        return [pscustomobject]@{ File = 'wsl.exe'; Prefix = $prefix + @('-e', 'tmux') }
    }
    if (Get-Command tmux -CommandType Application -ErrorAction SilentlyContinue) {
        return [pscustomobject]@{ File = 'tmux'; Prefix = @() }
    }
    return $null
}

function Invoke-Tmux {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Tmux,
        [Parameter(Mandatory)] [string[]] $Arguments
    )
    # Windows PowerShell 5.1 turns redirected native stderr into a
    # terminating error when the preference is 'Stop'.
    $ErrorActionPreference = 'Continue'
    $all = @($Tmux.Prefix) + $Arguments
    $output = & $Tmux.File @all 2>&1
    [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = (@($output | ForEach-Object { "$_" }) -join "`n").Trim()
    }
}

function Test-DefaultTmuxSession {
    # Returns $true/$false for "session exists", or $null when neither WSL
    # nor a local tmux is available to ask.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SessionName,
        [string] $Distro = ''
    )
    $tmux = Get-TmuxCommand -Distro $Distro
    if (-not $tmux) { return $null }
    # '=' asks for an exact name; a bare name also matches as a prefix.
    return ((Invoke-Tmux -Tmux $tmux -Arguments 'has-session', '-t', "=$SessionName").ExitCode -eq 0)
}

function New-DefaultTmuxSession {
    # One tmux call per step, targeting pane ids. A half-built session is
    # removed so that the next run can try again.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SessionName,
        [Parameter(Mandatory)] [string[]] $Panes,
        [string] $Distro = ''
    )
    $tmux = Get-TmuxCommand -Distro $Distro
    if (-not $tmux) { throw 'Neither wsl.exe nor tmux is available' }

    $run = {
        param([string[]] $Arguments)
        $result = Invoke-Tmux -Tmux $tmux -Arguments $Arguments
        if ($result.ExitCode -ne 0) {
            throw "tmux $($Arguments[0]) exited with code $($result.ExitCode): $($result.Output)"
        }
        $result.Output
    }

    # A detached session defaults to 80x24, too small for many panes.
    $paneId = & $run 'new-session', '-d', '-s', $SessionName, '-x', '200', '-y', '50', '-P', '-F', '#{pane_id}'
    try {
        $null = & $run 'select-pane', '-t', $paneId, '-T', $Panes[0]
        foreach ($title in ($Panes | Select-Object -Skip 1)) {
            $paneId = & $run 'split-window', '-t', $paneId, '-P', '-F', '#{pane_id}'
            $null = & $run 'select-pane', '-t', $paneId, '-T', $title
            $null = & $run 'select-layout', '-t', $paneId, 'tiled'
        }
    }
    catch {
        $null = Invoke-Tmux -Tmux $tmux -Arguments 'kill-session', '-t', "=$SessionName"
        throw
    }
}

function Start-DefaultOllama {
    [CmdletBinding()]
    param()
    if (-not (Get-Command ollama -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'The ollama command was not found on PATH'
    }
    if ($env:OS -eq 'Windows_NT') {
        Start-Process -FilePath 'ollama' -ArgumentList 'serve' -WindowStyle Hidden -Confirm:$false -ErrorAction Stop
        return 'Started ollama serve'
    }
    # The shell does the redirect: a server left holding our stdout hangs
    # callers that capture it, and -RedirectStandardOutput stops being
    # drained once this process exits.
    $log = Join-Path ([System.IO.Path]::GetTempPath()) "legionpi-ollama-$([guid]::NewGuid().ToString('N')).log"
    $script = "exec nohup ollama serve < /dev/null > '$log' 2>&1"
    Start-Process -FilePath '/bin/sh' -ArgumentList "-c `"$script`"" -Confirm:$false -ErrorAction Stop
    "Started ollama serve (log: $log)"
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
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            throw "Config file not found: $Path"
        }
        switch ([System.IO.Path]::GetExtension($Path).ToLowerInvariant()) {
            '.psd1' { $raw = Import-PowerShellDataFile -LiteralPath $Path }
            '.json' {
                $text = [string](Get-Content -LiteralPath $Path -Raw)
                if (-not $text.TrimStart().StartsWith('{')) {
                    throw "Config file must contain a JSON object: $Path"
                }
                $raw = $text | ConvertFrom-Json
            }
            default { throw "Unsupported config format '$Path' - use .psd1 or .json" }
        }
        Assert-ConfigTable $raw 'config' 'TimeoutSec', 'Endpoints', 'Commands', 'Tmux', 'LogPath'
    }

    $timeoutSec = Get-ConfigValue $raw 'TimeoutSec' 3
    if (($timeoutSec -isnot [int] -and $timeoutSec -isnot [long]) -or
        $timeoutSec -lt 1 -or $timeoutSec -gt 60) {
        throw "TimeoutSec must be a whole number between 1 and 60 (got '$timeoutSec')"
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
            if ($null -ne $endpoint) {
                Assert-ConfigTable $endpoint 'an endpoint' 'Name', 'Url', 'Required'
            }
            $name = [string](Get-ConfigValue $endpoint 'Name' '')
            $url  = [string](Get-ConfigValue $endpoint 'Url' '')
            if (-not $name) { throw 'Every endpoint needs a Name' }
            $uri = $null
            if (-not [uri]::TryCreate($url, [System.UriKind]::Absolute, [ref]$uri) -or
                $uri.Scheme -notin @('http', 'https')) {
                throw "Endpoint '$name' has an invalid Url: '$url'"
            }
            # Targets are printed and logged, so a password would leak there.
            if ($uri.UserInfo) {
                throw "Endpoint '$name' must not put a user name or password in its Url"
            }
            [pscustomobject]@{
                Name     = $name
                Url      = $url
                Required = Get-ConfigBoolean $endpoint 'Required' $false "Required on endpoint '$name'"
            }
        }
    )
    if ($endpoints.Count -eq 0) { throw 'Config must define at least one endpoint' }
    $duplicate = $endpoints | Group-Object Name | Where-Object Count -gt 1 | Select-Object -First 1
    if ($duplicate) { throw "Duplicate endpoint name: $($duplicate.Name)" }

    $commands = @(Get-ConfigNameList $raw 'Commands' @('ollama', 'wsl') 'Commands')

    $rawTmux = Get-ConfigValue $raw 'Tmux' $null
    if ($null -ne $rawTmux) {
        Assert-ConfigTable $rawTmux 'Tmux' 'Enabled', 'SessionName', 'Distro', 'Panes'
    }
    $sessionName = [string](Get-ConfigValue $rawTmux 'SessionName' 'pi-swarm')
    if ($sessionName -notmatch '^[A-Za-z0-9_-]+\z') {
        throw "Tmux SessionName must be letters, digits, '-' or '_' (got '$sessionName')"
    }
    $distro = [string](Get-ConfigValue $rawTmux 'Distro' '')
    if ($distro -notmatch '^[A-Za-z0-9_.-]*\z') {
        throw "Tmux Distro must be letters, digits, '.', '-' or '_' (got '$distro')"
    }
    $panes = @(Get-ConfigNameList $rawTmux 'Panes' @('lead', 'worker-1', 'worker-2', 'worker-3') 'Tmux Panes')
    if ($panes.Count -eq 0) { throw 'Tmux Panes must not be empty' }
    $duplicatePane = $panes | Group-Object | Where-Object Count -gt 1 | Select-Object -First 1
    if ($duplicatePane) { throw "Duplicate tmux pane name: $($duplicatePane.Name)" }

    [pscustomobject]@{
        PSTypeName = 'LegionPi.Config'
        TimeoutSec = [int]$timeoutSec
        Endpoints  = $endpoints
        Commands   = $commands
        Tmux       = [pscustomobject]@{
            Enabled     = Get-ConfigBoolean $rawTmux 'Enabled' $true 'Tmux Enabled'
            SessionName = $sessionName
            Distro      = $distro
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
        $CommandResolver = {
            param($Name)
            Get-Command $Name -CommandType Application, ExternalScript -ErrorAction SilentlyContinue |
                Select-Object -First 1
        }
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
            New-Item -ItemType Directory -Path $directory -Force -Confirm:$false | Out-Null
        }
        Add-Content -LiteralPath $Path -Value $line -Encoding UTF8 -Confirm:$false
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
          * Nothing to do -> a single None action, so callers always get
            an explicit answer instead of an empty stream. Its Reason names
            anything still not up.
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
        elseif ($ollamaCommand) {
            & $addAction 'Manual' 'Ollama' 'install Ollama, then re-run' 'Ollama endpoint is down and the ollama command was not found'
        }
        else {
            & $addAction 'Manual' 'Ollama' "add 'ollama' to Commands, or start it yourself" `
                'Ollama endpoint is down and the ollama command was not checked'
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
        $notUp = @($Health | Where-Object Status -in 'Down', 'Missing' | ForEach-Object { $_.Name })
        $reason = if ($notUp.Count) {
            "No launch action for what is not up: $($notUp -join ', ')"
        }
        else {
            'Everything checked is up; nothing to launch'
        }
        & $addAction 'None' '-' '-' $reason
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
        machine (-Preview does the same without printing, for JSON output).
        Real execution: StartOllama uses Start-Process (hidden window on
        Windows, output to a temp log elsewhere); CreateTmuxSession drives
        tmux (through wsl.exe on Windows) and checks $LASTEXITCODE, because
        native commands do not throw on failure in PowerShell; WaitForEndpoint
        polls with a deadline, and is skipped if starting that service failed;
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
        [ValidateRange(1, 300)] [int] $WaitTimeoutSec = 60,
        [switch] $Preview
    )
    begin {
        $startFailed = @{}
        if (-not $Config) { $Config = Get-LegionPiConfig }
        if (-not $Executor) {
            $Executor = {
                param($Action, $Config, $WaitTimeoutSec)
                switch ($Action.Action) {
                    'StartOllama' { Start-DefaultOllama }
                    'CreateTmuxSession' {
                        New-DefaultTmuxSession -SessionName $Config.Tmux.SessionName `
                            -Panes $Config.Tmux.Panes -Distro $Config.Tmux.Distro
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
            if ($action.Action -eq 'WaitForEndpoint' -and $startFailed[$action.Target]) {
                [pscustomobject]@{
                    PSTypeName = 'LegionPi.LaunchResult'
                    Action = $action.Action; Target = $action.Target
                    Result = 'Skipped'; Detail = "$($action.Target) failed to start"
                }
                continue
            }
            if (-not $Preview -and
                $PSCmdlet.ShouldProcess("$($action.Action) $($action.Target)", $action.Command)) {
                try {
                    $detail = & $Executor $action $Config $WaitTimeoutSec
                    [pscustomobject]@{
                        PSTypeName = 'LegionPi.LaunchResult'
                        Action = $action.Action; Target = $action.Target
                        Result = 'Executed'; Detail = [string]$detail
                    }
                }
                catch {
                    if ($action.Action -eq 'StartOllama') { $startFailed[$action.Target] = $true }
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
