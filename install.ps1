<#
.SYNOPSIS
  Install claude-conductor into your user-level Claude Code folder (~/.claude).
  Existing files that would be overwritten are backed up to ~/.claude/backups/claude-conductor-<timestamp>.
.EXAMPLE
  pwsh -File install.ps1
  pwsh -File install.ps1 -ClaudeDir D:\custom\.claude
#>
param([string]$ClaudeDir = (Join-Path $HOME '.claude'))
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot

$map = @(
  @{ From = 'skills/conductor';         To = 'skills/conductor' },
  @{ From = 'skills/external-agents';   To = 'skills/external-agents' },
  @{ From = 'agents/team-lead.md';      To = 'agents/team-lead.md' },
  @{ From = 'agents/team-member.md';    To = 'agents/team-member.md' },
  @{ From = 'hooks/conductor-guard.js'; To = 'hooks/conductor-guard.js' }
)

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  Write-Warning 'node not found on PATH: the conductor-guard hook needs Node.js. Without it the hook cannot run.'
}
if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
  Write-Warning 'pwsh (PowerShell 7) not found on PATH: run-agent.ps1 and usage.ps1 need it.'
}

$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path $ClaudeDir "backups/claude-conductor-$stamp"
foreach ($m in $map) {
  $from = Join-Path $src $m.From
  $to   = Join-Path $ClaudeDir $m.To
  if (Test-Path -LiteralPath $to) {
    $bk = Join-Path $backup $m.To
    New-Item -ItemType Directory -Force (Split-Path $bk) | Out-Null
    Copy-Item -LiteralPath $to -Destination $bk -Recurse -Force
  }
  New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
  if ((Get-Item -LiteralPath $from).PSIsContainer) {
    New-Item -ItemType Directory -Force $to | Out-Null
    Copy-Item -Path (Join-Path $from '*') -Destination $to -Recurse -Force
  } else {
    Copy-Item -LiteralPath $from -Destination $to -Force
  }
  "installed  $($m.To)"
}
if (Test-Path $backup) { "backup of replaced files: $backup" }
''
'Done. Start Claude Code (ideally with --dangerously-skip-permissions) and say "/conductor".'
