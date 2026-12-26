# Example LegionPi configuration.
#
# Copy to legion-pi.psd1, edit, and pass it with:
#   ./Start-LegionPi.ps1 -ConfigPath ./config/legion-pi.psd1
#
# A .psd1 is a PowerShell data file: Import-PowerShellDataFile reads it as
# pure data (hashtables, arrays, strings, numbers, booleans) and refuses to
# execute code in it, which is exactly what you want from a config file.
# Any setting you omit falls back to the built-in Legion defaults.
@{
    # Per-endpoint HTTP timeout, in seconds (1-60).
    TimeoutSec = 3

    # HTTP services to probe. Required endpoints that are down and have no
    # automatic start action surface as Manual plan items.
    Endpoints = @(
        @{ Name = 'Ollama';         Url = 'http://localhost:11434/api/tags'; Required = $true }
        @{ Name = 'Basalt';         Url = 'http://localhost:8080/';          Required = $false }
        @{ Name = 'SwarmDashboard'; Url = 'http://localhost:8790/';          Required = $false }
        @{ Name = 'SwarmApi';       Url = 'http://localhost:8791/';          Required = $false }
        # @{ Name = 'Voice';        Url = 'http://localhost:8792/';          Required = $false }
    )

    # Commands that must be on PATH (checked with Get-Command).
    Commands = @('ollama', 'wsl')

    # The tmux session the swarm lives in (inside WSL on Windows).
    # Distro = '' means the default WSL distro.
    Tmux = @{
        Enabled     = $true
        SessionName = 'pi-swarm'
        Distro      = ''
        Panes       = @('lead', 'worker-1', 'worker-2', 'worker-3')
    }

    # Optional JSON-lines health log; '' disables it.
    LogPath = ''
}
