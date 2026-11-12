# Shared helpers for run-agent.ps1 and usage.ps1. Dot-source it: . "$PSScriptRoot\agents.ps1"

$script:AgentNames = @('codex', 'opencode', 'agy', 'claude', 'qoder')

function Update-AgentPath {
  # Claude Code's shell often has a stale PATH on Windows (CLIs installed after it started).
  if ($IsWindows) {
    $env:PATH = [Environment]::GetEnvironmentVariable('PATH', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('PATH', 'User')
  }
}

function Get-AgentRunRoot {
  $root = Join-Path ([IO.Path]::GetTempPath()) 'agent-runs'
  New-Item -ItemType Directory -Force $root | Out-Null
  $root
}

function Resolve-AgentExe {
  <# Returns the full path of the agent CLI, or $null when it is not installed.
     Order: $env:CONDUCTOR_<AGENT>_EXE  ->  well-known install path  ->  PATH. #>
  param([Parameter(Mandatory)][string]$Agent)

  $override = [Environment]::GetEnvironmentVariable("CONDUCTOR_$($Agent.ToUpper())_EXE")
  if ($override) { if (Test-Path -LiteralPath $override) { return $override } else { return $null } }

  $known = @(); $names = @()
  switch ($Agent) {
    'codex' {
      if ($env:APPDATA) { $known += Join-Path $env:APPDATA 'npm\codex.cmd' }
      $names = @('codex')
    }
    'opencode' {
      # Prefer the CLI bundled with the desktop app: the npm "opencode-ai" package can be DB-incompatible with it.
      if ($env:LOCALAPPDATA) { $known += Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\resources\opencode-cli.exe' }
      $names = @('opencode-cli', 'opencode')
    }
    'agy' {
      if ($env:LOCALAPPDATA) { $known += Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe' }
      $names = @('agy')
    }
    'claude' {
      $known += Join-Path $HOME ($IsWindows ? '.local\bin\claude.exe' : '.local/bin/claude')
      $names = @('claude')
    }
    'qoder' {
      $known += Join-Path $HOME ($IsWindows ? '.qoder\bin\qodercli\qodercli.exe' : '.qoder/bin/qodercli/qodercli')
      $names = @('qodercli')
    }
    default { throw "Unknown agent '$Agent'" }
  }
  foreach ($k in $known) { if (Test-Path -LiteralPath $k) { return $k } }
  foreach ($n in $names) {
    $cands = @(Get-Command $n -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object Source)
    if ($IsWindows) {
      # Process.Start needs a real executable: .exe first, then .cmd/.bat shims; skip extension-less sh shims.
      $pick = @($cands | Where-Object { $_ -match '\.exe$' }) + @($cands | Where-Object { $_ -match '\.(cmd|bat)$' }) | Select-Object -First 1
    } else { $pick = $cands | Select-Object -First 1 }
    if ($pick) { return $pick }
  }
  return $null
}

function Get-LastJsonLine {
  # CLIs print warnings around their JSON; take the last line that parses as a JSON object.
  param([string]$Text)
  $lines = @($Text -split "`r?`n" | Where-Object { $_.TrimStart().StartsWith('{') })
  for ($i = $lines.Count - 1; $i -ge 0; $i--) { try { return ($lines[$i] | ConvertFrom-Json) } catch {} }
  try { return ($Text | ConvertFrom-Json) } catch { return $null }   # pretty-printed multi-line JSON
}
