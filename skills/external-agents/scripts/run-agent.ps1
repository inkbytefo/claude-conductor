#Requires -Version 7.0
<#
.SYNOPSIS
  Run codex / agy / opencode / qodercli / claude as a headless LEAF sub-agent: timeout, safe prompt passing,
  spawn tools removed where the CLI allows it, parsed final answer, quota hints, optional git worktree isolation.

.EXAMPLE
  & run-agent.ps1 -Agent codex -Dir C:\work\repo -Mode ro -PromptFile task.md
  & run-agent.ps1 -Agent agy -Dir . -Worktree ui-pass -PromptFile brief.md -ReportFile .conductor\reports\ui-pass.md
  & run-agent.ps1 -Agent qoder -Dir . -Mode ro -Prompt "Review src/foo.gd" -DryRun

.NOTES
  Exit code: 0 SUCCESS · 1 ERROR · 3 QUOTA (switch pool, don't retry) · 124 TIMEOUT.
  Call it with & from pwsh (with `pwsh -File`, -ExtraArgs arrays mis-bind).
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][ValidateSet('codex', 'opencode', 'agy', 'claude', 'qoder')][string]$Agent,
  [string]$Prompt,
  [string]$PromptFile,
  [string]$Dir = (Get-Location).Path,
  [ValidateSet('full', 'write', 'ro')][string]$Mode = 'full',   # full = no prompts, no sandbox
  [string]$Model,
  [string]$Effort,                 # codex: model_reasoning_effort (default medium) · agy/claude: --effort · qoder: --reasoning-effort · opencode: #variant
  [int]$TimeoutSec = 900,
  [string]$OutDir,
  [string]$Worktree,               # isolated git worktree <repo>.wt/<name> on branch agent/<name> (from HEAD; reused if it exists)
  [string]$ReportFile,             # copy the full final answer here and print only its last -TailLines lines
  [int]$TailLines = 15,
  [switch]$AllowPaid,              # opencode: allow models that are not free today
  [switch]$DryRun,                 # print the resolved command and exit; starts nothing, creates nothing
  [string[]]$ExtraArgs = @()       # appended verbatim to the CLI arguments
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agents.ps1')
Update-AgentPath

if (-not $Prompt -and -not $PromptFile) { throw 'Give -Prompt or -PromptFile' }
if ($PromptFile) { $Prompt = Get-Content -Raw -LiteralPath $PromptFile }
# Every worker started here is a leaf. The rule travels with every prompt so no caller can forget it
# (for codex and agy it is the only barrier; claude and opencode also lose their spawn tools below).
$Prompt = $Prompt.TrimEnd() + "`n`nYou are a leaf worker: do this task yourself. Do not spawn sub-agents and do not start other agent CLIs."
$callerDir = (Get-Location).Path
$Dir = (Resolve-Path -LiteralPath $Dir).Path
$isRepo = (git -C $Dir rev-parse --is-inside-work-tree 2>$null) -eq 'true'
if ($Mode -ne 'ro' -and -not $isRepo) { throw "Mode $Mode needs a git repo at $Dir (so changes can be reviewed/reverted with git). Run 'git init' there first." }

# ---- optional worktree isolation ----
$wtInfo = $null; $wtDir = $null; $branch = $null
if ($Worktree) {
  if (-not $isRepo) { throw "-Worktree needs a git repo at $Dir" }
  if ($Worktree -notmatch '^[A-Za-z0-9._-]+$') { throw "-Worktree name may only contain letters, digits, '.', '_' and '-'" }
  $top    = (Resolve-Path -LiteralPath ((git -C $Dir rev-parse --show-toplevel).Trim())).Path
  $wtDir  = Join-Path "$top.wt" $Worktree
  $branch = "agent/$Worktree"
  if (Test-Path -LiteralPath $wtDir) { $Dir = $wtDir }
  elseif ($DryRun) { $wtInfo = "worktree=$wtDir branch=$branch (dry run: not created)" }
  else {
    git -C $top rev-parse --verify --quiet "refs/heads/$branch" *> $null
    if ($LASTEXITCODE -eq 0) { $gitOut = git -C $top worktree add $wtDir $branch 2>&1 }
    else                     { $gitOut = git -C $top worktree add -b $branch $wtDir HEAD 2>&1 }
    if ($LASTEXITCODE -ne 0) { throw "git worktree add failed: $($gitOut -join ' ')" }
    $Dir = $wtDir
  }
  if (-not $wtInfo) { $wtInfo = "worktree=$wtDir branch=$branch (from HEAD of $top; uncommitted changes there are NOT included)" }
}

if (-not $OutDir) {
  $OutDir = Join-Path (Get-AgentRunRoot) "$Agent-$(Get-Date -Format 'yyyyMMdd-HHmmss')-$([guid]::NewGuid().ToString('N').Substring(0,6))"
}
if (-not $DryRun) { New-Item -ItemType Directory -Force $OutDir | Out-Null }
$rawFile   = Join-Path $OutDir 'raw.txt'
$errFile   = Join-Path $OutDir 'stderr.txt'
$finalFile = Join-Path $OutDir 'final.txt'

# ---- build the command line ----
$a = [System.Collections.Generic.List[string]]::new()
function Add { $a.AddRange([string[]]$args) }
$envSet = @{}          # extra environment for the child process
$stdinPrompt = $true   # false = prompt travels as an argument
$promptArg = $null

switch ($Agent) {
  'codex' {
    # codex cannot be made a hard leaf: on codex-cli 0.167 `--disable multi_agent` and `-c agents.max_depth=0` were
    # both tested and it still spawned. So: prompt rule (below) + spawn calls are detected in the event stream afterwards.
    Add 'exec' '-C' $Dir '--skip-git-repo-check' '--json' '-o' $finalFile
    switch ($Mode) {
      'ro'    { Add '-s' 'read-only' }
      'write' { Add '-s' 'workspace-write' }
      'full'  { Add '--dangerously-bypass-approvals-and-sandbox' }
    }
    if (-not $Effort) { $Effort = 'medium' }
    Add '-c' "model_reasoning_effort=$Effort"
    if ($Model) { Add '-m' $Model }
    $a.AddRange([string[]]$ExtraArgs)
    Add '-'                                         # prompt from stdin
  }
  'opencode' {
    # --standalone: private server, so the per-run config below applies (the shared background service ignores it).
    Add 'run' '--format' 'json' '--standalone'
    if ($Mode -eq 'ro')   { Add '--agent' 'plan' }
    if ($Mode -eq 'full') { Add '--auto' }
    # Denying the "subagent" permission removes opencode's spawn tool -> hard leaf.
    if (-not $env:OPENCODE_CONFIG_CONTENT) { $envSet['OPENCODE_CONFIG_CONTENT'] = '{"permission":{"subagent":"deny"}}' }
    # Free-only guard. Free list = cost 0 in the live catalogue, cached daily by usage.ps1.
    $free = @()
    if (-not $AllowPaid -or -not $Model) {
      $cache = Join-Path (Get-AgentRunRoot) 'opencode-free.txt'
      if (-not $DryRun -and (-not (Test-Path $cache) -or (Get-Item $cache).LastWriteTime.Date -lt (Get-Date).Date)) {
        & (Join-Path $PSScriptRoot 'usage.ps1') -Only opencode | Out-Null
      }
      $free = @(Get-Content $cache -ErrorAction SilentlyContinue | Where-Object { $_ })
    }
    if (-not $Model) { $Model = $free | Select-Object -First 1 }
    if (-not $Model) { throw 'opencode: no free-model list available (run usage.ps1 -Only opencode), or pass -Model with -AllowPaid.' }
    $base = ($Model -split '#')[0]
    if (-not $AllowPaid -and $free -notcontains $base) { throw "opencode model '$base' is not free today (free-only guard). Free: $($free -join ', '). Use -AllowPaid to override." }
    if ($Effort -and $Model -notmatch '#') { $Model = "$Model#$Effort" }
    Add '-m' $Model
    $a.AddRange([string[]]$ExtraArgs)               # prompt from stdin
  }
  'agy' {
    # agy -p takes the prompt as ONE argument (it does not read plain stdin). Very long briefs go through a file.
    $stdinPrompt = $false
    $promptArg = $Prompt
    if ($Prompt.Length -gt 20000) {
      $briefFile = Join-Path $OutDir 'prompt.md'
      if (-not $DryRun) { Set-Content -LiteralPath $briefFile -Value $Prompt -Encoding utf8NoBOM }
      $promptArg = "Your complete task brief is in the file '$briefFile'. Read that file first, then carry out the brief exactly."
    }
    Add '-p' $promptArg '--output-format' 'json' '--print-timeout' "$($TimeoutSec)s"
    if ($briefFile) { Add '--add-dir' $OutDir }
    if ($Mode -eq 'full') { Add '--dangerously-skip-permissions' }
    else {
      $settings = if ($Mode -eq 'ro') { '{"permissions":{"deny":["write_file(*)","command(*)"]}}' }
                  else { '{"permissions":{"allow":["command(*)"]}}' }
      $settingsFile = Join-Path $OutDir 'agy-settings.json'
      if (-not $DryRun) { Set-Content -LiteralPath $settingsFile -Value $settings -Encoding utf8NoBOM }
      Add '--settings' $settingsFile
    }
    if (-not $Model) { $Model = 'gemini-3.8-flash-medium' }   # explicit: agy's own default model may sit in a small quota bucket
    Add '--model' $Model
    if ($Effort) { Add '--effort' $Effort }
    $a.AddRange([string[]]$ExtraArgs)
  }
  'claude' {
    # Spawn tools removed -> hard leaf.
    if (-not $Model) { $Model = 'sonnet' }          # don't inherit whatever settings.json defaults to
    Add '-p' '--model' $Model '--output-format' 'json' '--no-session-persistence' '--disallowedTools' 'Agent,Task,Workflow'
    switch ($Mode) {
      'ro'    { Add '--permission-mode' 'plan' }
      'write' { Add '--permission-mode' 'acceptEdits' }
      'full'  { Add '--dangerously-skip-permissions' }
    }
    if ($Effort) { Add '--effort' $Effort }
    $a.AddRange([string[]]$ExtraArgs)               # prompt from stdin
  }
  'qoder' {
    Add '-p' '-o' 'json' '-w' $Dir '--no-session-persistence'
    $deny = 'Agent,Task'                            # sub-agent launchers (names follow Claude Code's; not verified on qodercli)
    switch ($Mode) {
      'ro'    { Add '--permission-mode' 'dont_ask'; $deny += ',Write,Edit' }   # dont_ask = deny anything that would prompt
      'write' { Add '--permission-mode' 'accept_edits' }
      'full'  { Add '--dangerously-skip-permissions' }
    }
    Add '--disallowed-tools' $deny
    if ($Model)  { Add '-m' $Model }                # tier (auto/ultimate/performance/efficient) or a model name
    if ($Effort) { Add '--reasoning-effort' $Effort }
    $a.AddRange([string[]]$ExtraArgs)               # prompt from stdin
  }
}

$exe = Resolve-AgentExe $Agent

if ($DryRun) {
  'dry_run=1'
  "agent=$Agent mode=$Mode model=$Model effort=$Effort timeout_s=$TimeoutSec"
  "exe=$($exe ?? '(not found)')"
  "dir=$Dir"
  if ($wtInfo) { $wtInfo }
  "prompt=$($stdinPrompt ? 'stdin' : 'argument') ($($Prompt.Length) chars)"
  foreach ($k in $envSet.Keys) { "env=$k=$($envSet[$k])" }
  'args=' + (($a | ForEach-Object { if ($_ -ceq $promptArg) { '<prompt>' } else { $_ } }) | ConvertTo-Json -Compress)
  exit 0
}
if (-not $exe) { throw "$Agent CLI not found (set CONDUCTOR_$($Agent.ToUpper())_EXE or install it)." }

# ---- run ----
$psi = [System.Diagnostics.ProcessStartInfo]::new($exe)
foreach ($x in $a) { $psi.ArgumentList.Add($x) }    # .NET quotes each item correctly
foreach ($k in $envSet.Keys) { $psi.Environment[$k] = $envSet[$k] }
$psi.WorkingDirectory = $Dir
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError  = $true
$psi.RedirectStandardInput  = $true
$utf8 = [Text.UTF8Encoding]::new($false)
$psi.StandardOutputEncoding = $utf8; $psi.StandardErrorEncoding = $utf8; $psi.StandardInputEncoding = $utf8

$sw = [Diagnostics.Stopwatch]::StartNew()
$p = [System.Diagnostics.Process]::Start($psi)
$outTask = $p.StandardOutput.ReadToEndAsync()
$errTask = $p.StandardError.ReadToEndAsync()
if ($stdinPrompt) { $p.StandardInput.Write($Prompt) }
$p.StandardInput.Close()
$timedOut = -not $p.WaitForExit($TimeoutSec * 1000)
if ($timedOut) { try { $p.Kill($true) } catch {}; $p.WaitForExit(5000) | Out-Null }   # $true = whole process tree
$sw.Stop()
$raw = $outTask.Result; $err = $errTask.Result
Set-Content -LiteralPath $rawFile -Value $raw -Encoding utf8NoBOM
Set-Content -LiteralPath $errFile -Value $err -Encoding utf8NoBOM

# ---- extract the final answer ----
$final = ''; $status = ''
switch ($Agent) {
  'codex' {
    if (Test-Path -LiteralPath $finalFile) { $final = Get-Content -Raw -LiteralPath $finalFile }
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $bad = $evts | Where-Object { $_.type -in 'error', 'turn.failed' } | Select-Object -Last 1
    $status = if ($bad) { "ERROR: $($bad | ConvertTo-Json -Compress -Depth 6)" } elseif ($evts | Where-Object type -eq 'turn.completed') { 'SUCCESS' } else { 'UNKNOWN' }
    $spawned = @($evts | Where-Object { $_.type -eq 'item.completed' -and $_.item.type -eq 'collab_tool_call' }).Count
    if ($spawned) { $status += " | LEAF-VIOLATION: codex made $spawned sub-agent tool call(s) despite the leaf rule" }
  }
  'opencode' {
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $final = $evts | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.part.text } | Select-Object -Last 1
    $bad = $evts | Where-Object { $_.type -eq 'error' } | Select-Object -Last 1
    $status = if ($bad) { "ERROR: $($bad | ConvertTo-Json -Compress -Depth 6)" } elseif ($evts | Where-Object { $_.part.reason -eq 'stop' }) { 'SUCCESS' } else { 'UNKNOWN' }
  }
  'agy' {
    $j = Get-LastJsonLine $raw
    if ($j) {
      $final = $j.response; $status = "$($j.status)"
      if ($j.error) { $status += ": $($j.error)" }
      if ($j.denied_actions) { $status += " (denied: $(($j.denied_actions | ForEach-Object display_name) -join ', '))" }
    } else { $status = 'UNPARSED' }
  }
  { $_ -in 'claude', 'qoder' } {
    # Both print one Claude-Code-style result object: {result, is_error, subtype, errors, ...}
    $j = Get-LastJsonLine $raw
    if ($j) {
      $final = $j.result
      if ($j.is_error) { $status = "ERROR: $($j.subtype) $(@($j.errors) -join '; ') $($j.api_error_status)".TrimEnd() }
      else {
        $status = 'SUCCESS'
        if ($Agent -eq 'claude') { $status += " (cost_usd=$($j.total_cost_usd))" } else { $status += " (credits=$($j.total_credits))" }
      }
      $denied = @($j.permission_denials | Where-Object { $_ }).Count
      if ($denied) { $status += " (permission_denials=$denied)" }
    } else { $status = 'UNPARSED' }
  }
}
if ($null -eq $final) { $final = '' }

# ---- classify ----
# Quota patterns are only trusted when the run did not succeed: a successful agent may simply have printed these words.
$quota = $null
if ($status -notmatch '^SUCCESS') {
  $hay = "$raw`n$err"
  $quota = switch -Regex ($hay) {
    'provider\.free-limit|Free usage limit'                                   { 'opencode free limit -> use another free model'; break }
    'provider\.quota|Insufficient account funds'                              { 'opencode paid model without balance -> use a free model'; break }
    'RESOURCE_EXHAUSTED|Individual quota reached'                             { 'agy model group exhausted -> another --model group (usage.ps1)'; break }
    'usage_limit_reached|rate_limit_reached|You''ve hit your usage limit'     { 'codex plan limit -> wait for reset (usage.ps1)'; break }
    'model \S+ is (unavailable|not available)|no models available'            { 'qoder has no usable model for this account (credits/plan) -> use another pool'; break }
  }
  if ($quota) { $status += " | QUOTA: $quota" }
}
$outcome = if ($timedOut) { 'TIMEOUT' } elseif ($quota) { 'QUOTA' } elseif ($status -match '^SUCCESS') { 'SUCCESS' } else { 'ERROR' }
$code = @{ SUCCESS = 0; ERROR = 1; QUOTA = 3; TIMEOUT = 124 }[$outcome]

if ($Agent -ne 'codex' -or -not (Test-Path -LiteralPath $finalFile)) { Set-Content -LiteralPath $finalFile -Value $final -Encoding utf8NoBOM }
$reportPath = $null
if ($ReportFile) {
  $reportPath = [IO.Path]::GetFullPath($ReportFile, $callerDir)
  New-Item -ItemType Directory -Force (Split-Path $reportPath) | Out-Null
  Set-Content -LiteralPath $reportPath -Value $final -Encoding utf8NoBOM
}
[ordered]@{
  agent = $Agent; mode = $Mode; model = $Model; effort = $Effort; outcome = $outcome; status = $status
  exit = $p.ExitCode; timed_out = $timedOut; elapsed_s = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  dir = $Dir; worktree = $wtDir; branch = $branch; out_dir = $OutDir; report = $reportPath
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutDir 'result.json') -Encoding utf8NoBOM

# ---- report to the caller ----
"agent=$Agent mode=$Mode outcome=$outcome exit=$($p.ExitCode) timed_out=$timedOut elapsed_s=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
"status=$status"
"out_dir=$OutDir"
if ($wtInfo) { $wtInfo }
if ($reportPath) {
  "report=$reportPath"
  "----- final (last $TailLines lines; full text in report) -----"
  ($final -split "`r?`n") | Select-Object -Last $TailLines
} else {
  '----- final -----'
  $final
}
if ($err -and $outcome -ne 'SUCCESS') { '----- stderr (tail) -----'; ($err -split "`n" | Select-Object -Last 15) -join "`n" }
if ($isRepo) { "----- git status --short ($Dir) -----"; git -C $Dir status --short | Select-Object -First 40 }
exit $code
