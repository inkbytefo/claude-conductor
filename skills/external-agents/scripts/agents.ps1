# Shared helpers for run-agent.ps1 and usage.ps1. Dot-source it: . "$PSScriptRoot\agents.ps1"

$script:AgentNames = @('codex', 'opencode', 'agy', 'claude', 'qoder', 'kilo', 'cline')

function Update-AgentPath {
  # Claude Code's shell often has a stale PATH on Windows (CLIs installed after it started).
  if ($IsWindows) {
    $env:PATH = [Environment]::GetEnvironmentVariable('PATH', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('PATH', 'User')
  }
}

function Get-ConductorHost {
  # Which app this copy is installed for. install.ps1 writes host.txt for the codex and agy copies;
  # without it the copy is the Claude Code one. codex and agy copies use stricter permission defaults.
  $f = Join-Path $PSScriptRoot 'host.txt'
  $h = if (Test-Path -LiteralPath $f) { (Get-Content -Raw -LiteralPath $f).Trim() } else { 'claude' }
  if ($h -cnotin 'claude', 'codex', 'agy') { throw "host.txt must contain claude, codex or agy (got '$h')." }
  $h
}

function Get-AgentRunRoot {
  $h = Get-ConductorHost
  $name = if ($h -eq 'claude') { 'agent-runs' } else { "conductor-$h-runs" }
  $root = Join-Path ([IO.Path]::GetTempPath()) $name
  New-Item -ItemType Directory -Force $root | Out-Null
  $root
}

function Resolve-AgentExe {
  <# Returns the full path of the agent CLI, or $null when it is not installed.
     Order: $env:CONDUCTOR_<AGENT>_EXE  ->  well-known install path  ->  PATH. #>
  param([Parameter(Mandatory)][string]$Agent)

  $override = [Environment]::GetEnvironmentVariable("CONDUCTOR_$($Agent.ToUpper())_EXE")
  if ($override) { if ($IsWindows -and $override -notmatch '\.exe$') { throw 'Windows agent overrides require a native .exe, not a batch shim.' }; if (Test-Path -LiteralPath $override) { return $override } else { return $null } }

  $known = @(); $names = @()
  switch ($Agent) {
    'codex' {
      if ($env:APPDATA) {
        $native = Join-Path $env:APPDATA 'npm\node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe'
        $known += $native
      }
      $names = @('codex')
    }
    'opencode' {
      # Prefer the CLI bundled with the desktop app: the npm "opencode-ai" package can be DB-incompatible with it.
      if ($env:LOCALAPPDATA) { $known += Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\resources\opencode-cli.exe' }
      $known += Join-Path $HOME 'AppData\Local\Programs\ai.opencode.desktop\resources\opencode-cli.exe'
      $names = @('opencode-cli', 'opencode')
    }
    'agy' {
      if ($env:LOCALAPPDATA) { $known += Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe' }
      $known += Join-Path $HOME 'AppData\Local\agy\bin\agy.exe'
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
    'kilo' {
      if ($env:APPDATA) {
        foreach ($v in 'cli-windows-x64', 'cli-windows-x64-baseline') { $known += Join-Path $env:APPDATA "npm\node_modules\@kilocode\cli\node_modules\@kilocode\$v\bin\kilo.exe" }
      }
      $names = @('kilo')
    }
    'cline' {
      if ($env:APPDATA) { $known += Join-Path $env:APPDATA 'npm\node_modules\cline\node_modules\@cline\cli-windows-x64\bin\cline.exe' }
      $names = @('cline')
    }
    default { throw "Unknown agent '$Agent'" }
  }
  foreach ($k in $known) { if (Test-Path -LiteralPath $k) { return $k } }
  foreach ($n in $names) {
    $cands = @(Get-Command $n -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object Source)
    if ($IsWindows) {
      # Process.Start needs a real executable: .exe first, then .cmd/.bat shims; skip extension-less sh shims.
      $pick = @($cands | Where-Object { $_ -match '\.exe$' }) | Select-Object -First 1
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

function Get-KiloFreeModels {
  <# Free means ALL of: flagged isFree, zero input and output cost, active.
     Cost alone is not enough: some paid routers report cost 0 with isFree=false. #>
  param([Parameter(Mandatory)][string]$Exe)
  $text = (& $Exe models kilo --verbose 2>$null) -join "`n"
  foreach ($m in [regex]::Matches($text, '(?ms)^(\S+/\S+)\n(\{.*?^\})')) {
    try { $o = $m.Groups[2].Value | ConvertFrom-Json } catch { continue }
    if ($o.isFree -eq $true -and $o.status -eq 'active' -and $null -ne $o.cost -and $o.cost.input -eq 0 -and $o.cost.output -eq 0) { $m.Groups[1].Value }
  }
}

function Get-Providers {
  Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'providers.json') | ConvertFrom-Json
}

function Get-SecretEnv {
  # Process value first, then the Windows user scope (set after the parent app started). Never print the result.
  param([Parameter(Mandatory)][string]$Name)
  $v = [Environment]::GetEnvironmentVariable($Name)
  if (-not $v -and $IsWindows) { $v = [Environment]::GetEnvironmentVariable($Name, 'User') }
  $v
}
