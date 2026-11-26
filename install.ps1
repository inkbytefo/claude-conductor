<#
.SYNOPSIS
  Install conductor + external-agents for Claude Code (default), Codex and/or Antigravity CLI (agy).
  Replaced files are backed up. Your approved cline-models.txt is never overwritten.
.EXAMPLE
  pwsh -File install.ps1                       # Claude Code only (~/.claude)
  pwsh -File install.ps1 -Target all           # Claude Code, Codex and agy
  pwsh -File install.ps1 -Target codex,agy
  pwsh -File install.ps1 -Target all -Check    # change nothing; report whether each installed copy is current
#>
param(
  [string[]]$Target = @('claude'),          # claude, codex, agy or all
  [switch]$Check,
  [string]$ClaudeDir      = (Join-Path $HOME '.claude'),
  [string]$CodexSkillsDir = (Join-Path $HOME '.agents/skills'),
  [string]$AgySkillsDir   = (Join-Path $HOME '.gemini/config/skills'),
  [string]$BackupRoot     = (Join-Path $HOME '.conductor-backups')
)
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
# With `pwsh -File`, "codex,agy" arrives as one string, so split it here.
$Target = @($Target | ForEach-Object { $_ -split ',' })
foreach ($t in $Target) { if ($t -cnotin 'claude', 'codex', 'agy', 'all') { throw "Unknown -Target '$t' (claude, codex, agy, all)." } }
if ($Target -contains 'all') { $Target = 'claude', 'codex', 'agy' }

if (-not $Check) {
  if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Warning 'node not found on PATH: the Claude conductor-guard hook needs Node.js.' }
  if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) { Write-Warning 'pwsh (PowerShell 7) not found on PATH: run-agent.ps1 and usage.ps1 need it.' }
}

function Get-Plan([string]$app) {
  # One entry per installed file: source file -> destination file. Scripts are shared by every app.
  $dirs = @()
  if ($app -eq 'claude') {
    foreach ($s in 'conductor', 'external-agents') { $dirs += @{ From = "skills/$s"; To = Join-Path $ClaudeDir "skills/$s" } }
  } else {
    $root = if ($app -eq 'codex') { $CodexSkillsDir } else { $AgySkillsDir }
    foreach ($s in 'conductor', 'external-agents') { $dirs += @{ From = "ports/$app/$s"; To = Join-Path $root $s } }
    $dirs += @{ From = 'skills/external-agents/scripts'; To = Join-Path $root 'external-agents/scripts' }
  }
  foreach ($d in $dirs) {
    $base = Join-Path $src $d.From
    foreach ($f in Get-ChildItem -LiteralPath $base -Recurse -File) {
      [pscustomobject]@{ From = $f.FullName; To = Join-Path $d.To ([IO.Path]::GetRelativePath($base, $f.FullName)); Root = $d.To }
    }
  }
  if ($app -eq 'claude') {
    foreach ($r in 'agents/team-lead.md', 'agents/team-member.md', 'hooks/conductor-guard.js') {
      [pscustomobject]@{ From = Join-Path $src $r; To = Join-Path $ClaudeDir $r; Root = $ClaudeDir }
    }
  }
}

function Test-Same($a, $b) {
  # Line endings are ignored so a CRLF checkout does not look like a different version.
  (Test-Path -LiteralPath $b) -and
    ((Get-Content -Raw -LiteralPath $a) -replace "`r`n", "`n") -ceq ((Get-Content -Raw -LiteralPath $b) -replace "`r`n", "`n")
}

# A skill folder that is a link (junction/symlink) would make one app's install overwrite another's.
foreach ($app in $Target) {
  $skillsRoot = switch ($app) { 'claude' { Join-Path $ClaudeDir 'skills' } 'codex' { $CodexSkillsDir } 'agy' { $AgySkillsDir } }
  foreach ($p in $skillsRoot, (Join-Path $skillsRoot 'conductor'), (Join-Path $skillsRoot 'external-agents'), (Join-Path $skillsRoot 'external-agents/scripts')) {
    $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType) { throw "$p is a $($item.LinkType) to '$($item.Target)'. Remove the link (not its target) and run again: each app needs its own copy." }
  }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$problems = 0
foreach ($app in $Target) {
  $plan = @(Get-Plan $app)
  $hostFile = if ($app -ne 'claude') { Join-Path (($plan | Where-Object { $_.To -like '*run-agent.ps1' }).To | Split-Path) 'host.txt' }
  $claudeHostFile = if ($app -eq 'claude') { Join-Path $ClaudeDir 'skills/external-agents/scripts/host.txt' }
  $changed = 0; $kept = $false
  foreach ($e in $plan) {
    if (Test-Same $e.From $e.To) { continue }
    if ((Split-Path $e.To -Leaf) -eq 'cline-models.txt' -and (Test-Path -LiteralPath $e.To)) { $kept = $true; continue }
    $changed++
    if ($Check) { "[$app] outdated or missing: $($e.To)"; continue }
    if (Test-Path -LiteralPath $e.To) {
      $bk = Join-Path $BackupRoot "install-$stamp/$app/$([IO.Path]::GetRelativePath((Split-Path $e.Root), $e.To))"
      New-Item -ItemType Directory -Force (Split-Path $bk) | Out-Null
      Copy-Item -LiteralPath $e.To -Destination $bk -Force
    }
    New-Item -ItemType Directory -Force (Split-Path $e.To) | Out-Null
    Copy-Item -LiteralPath $e.From -Destination $e.To -Force
  }
  if ($hostFile) {
    $now = if (Test-Path -LiteralPath $hostFile) { (Get-Content -Raw -LiteralPath $hostFile).Trim() }
    if ($now -cne $app) {
      $changed++
      if ($Check) { "[$app] outdated or missing: $hostFile" } else { Set-Content -LiteralPath $hostFile -Value $app }
    }
  }
  if ($claudeHostFile -and (Test-Path -LiteralPath $claudeHostFile)) {
    $changed++
    if ($Check) { "[$app] unexpected file: $claudeHostFile" } else { Move-Item -LiteralPath $claudeHostFile -Destination "$claudeHostFile.disabled-$stamp" }
  }
  if (-not $Check) {
    $bad = @($plan | Where-Object { (Split-Path $_.To -Leaf) -ne 'cline-models.txt' -and -not (Test-Same $_.From $_.To) })
    if ($bad) { $problems += $bad.Count; "[$app] FAILED to verify: $(($bad.To) -join ', ')" }
    else { "[$app] current: $($plan.Count) files verified ($changed updated)" }
  } elseif ($changed) { $problems += $changed } else { "[$app] current: $($plan.Count) files match this checkout" }
  if ($kept) { "[$app] kept your cline-models.txt" }
}
if (-not $Check -and (Test-Path -LiteralPath (Join-Path $BackupRoot "install-$stamp"))) { "backup of replaced files: $(Join-Path $BackupRoot "install-$stamp")" }
if ($problems) { exit 1 }
if (-not $Check) { 'Done. Start a NEW session in each app so it reloads the skills.' }
exit 0
