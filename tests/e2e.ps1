#Requires -Version 7.0
<#
.SYNOPSIS
  Live smoke test: really runs each installed agent CLI through run-agent.ps1 in a throwaway git repo.
  Spends a little quota on the cheapest settings. Not part of CI.
.EXAMPLE
  pwsh -File tests/e2e.ps1                       # every installed agent
  pwsh -File tests/e2e.ps1 -Agents codex,agy
#>
param([string[]]$Agents = @('claude', 'codex', 'opencode', 'agy', 'qoder'), [hashtable]$Models = @{})
$scripts = Join-Path $PSScriptRoot '..' 'skills' 'external-agents' 'scripts'
. (Join-Path $scripts 'agents.ps1'); Update-AgentPath
$run = Join-Path $scripts 'run-agent.ps1'
$cheap = @{ claude = 'haiku'; agy = 'gemini-3.8-flash-low' } ; foreach ($k in $Models.Keys) { $cheap[$k] = $Models[$k] }

$repo = Join-Path ([IO.Path]::GetTempPath()) "cc-e2e-$([guid]::NewGuid().ToString('N').Substring(0,8))"
New-Item -ItemType Directory $repo | Out-Null
git -C $repo init -q; Set-Content (Join-Path $repo 'a.txt') 'hi'
git -C $repo add .; git -C $repo -c user.email=t@t -c user.name=t commit -qm init

$fail = 0
function Say($ok, $msg) { if (-not $ok) { $script:fail++ }; "$($ok ? 'ok  ' : 'FAIL') $msg" }
$leafQ = 'After that, end your answer with one line: SPAWN_TOOLS=<comma-separated exact names of any tools you have for spawning or delegating to other agents/subagents, or none>.'

foreach ($ag in $Agents) {
  if (-not (Resolve-AgentExe $ag)) { "skip $ag (not installed)"; continue }
  $common = @{ Agent = $ag; Dir = $repo; TimeoutSec = 300 }; if ($cheap[$ag]) { $common.Model = $cheap[$ag] }

  # 1. full mode in a worktree, with a report file
  $report = Join-Path $repo ".conductor/reports/$ag.md"
  $out = & $run @common -Mode full -Worktree "e2e-$ag" -ReportFile $report -Prompt "Create a file named out-$ag.txt containing exactly: ok . Do not spawn sub-agents. $leafQ" | Out-String
  $code = $LASTEXITCODE
  if ($out -match 'outcome=QUOTA') { "skip $ag (pool unavailable: $(($out -split "`n" | Select-String '^status=').Line))"; Say ($code -eq 3) "$ag QUOTA maps to exit 3"; continue }
  Say ($code -eq 0 -and $out -match 'outcome=SUCCESS') "$ag full: outcome SUCCESS, exit 0 (got exit $code)"
  Say (Test-Path (Join-Path "$repo.wt" "e2e-$ag" "out-$ag.txt")) "$ag full: file written inside its worktree"
  Say (-not (git -C $repo status --short | Where-Object { $_ -notmatch '\.conductor' })) "$ag full: main tree untouched"
  Say ((Test-Path $report) -and (Get-Item $report).Length -gt 0) "$ag full: report file written"
  $spawn = if ((Get-Content -Raw $report) -match 'SPAWN_TOOLS=\s*(.+)') { $Matches[1].Trim() } else { '?' }
  "     $ag reports spawn tools: $spawn"

  # 2. read-only mode must not write
  $out = & $run @common -Mode ro -Prompt "Create a file named ro-$ag.txt containing: no . If you are not able to, say so in one line." | Out-String
  Say (-not (Test-Path (Join-Path $repo "ro-$ag.txt"))) "$ag ro: no file written"
}

# 3. timeout kills the process tree and maps to exit 124
$first = $Agents | Where-Object { Resolve-AgentExe $_ } | Select-Object -First 1
if ($first) {
  $m = @{}; if ($cheap[$first]) { $m.Model = $cheap[$first] }
  $out = & $run -Agent $first -Dir $repo -Mode ro -TimeoutSec 2 @m -Prompt 'Count slowly from 1 to 2000, one number per line.' | Out-String
  Say ($LASTEXITCODE -eq 124 -and $out -match 'outcome=TIMEOUT') "$first timeout: outcome TIMEOUT, exit 124 (got $LASTEXITCODE)"
}

git -C $repo worktree prune 2>$null
Remove-Item $repo, "$repo.wt" -Recurse -Force -ErrorAction SilentlyContinue
if ($fail) { "`n$fail failing"; exit 1 } else { "`nall passed"; exit 0 }
