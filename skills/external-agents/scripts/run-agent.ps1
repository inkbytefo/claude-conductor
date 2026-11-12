<#
.SYNOPSIS
  Run codex / opencode / agy as a headless sub-agent with timeout, safe prompt passing,
  captured output and a git-status summary.

.EXAMPLE
  pwsh -NoProfile -File run-agent.ps1 -Agent codex -Dir C:\work\sandbox -Mode ro -PromptFile task.md
  pwsh -NoProfile -File run-agent.ps1 -Agent opencode -Model opencode/gpt-5.5 -Prompt "Explain src/foo.gd"
#>
param(
  [Parameter(Mandatory)][ValidateSet('codex','opencode','agy','claude')][string]$Agent,
  [string]$Prompt,
  [string]$PromptFile,
  [string]$Dir = (Get-Location).Path,
  [ValidateSet('full','write','ro')][string]$Mode = 'full',  # full = bypass all permissions/sandbox
  [string]$Model,
  [string]$Effort,                 # codex: model_reasoning_effort (default medium), agy/claude: --effort, opencode: appended as #variant
  [int]$TimeoutSec = 900,
  [string]$OutDir,
  [switch]$AllowPaid,              # opencode: allow non-free models (free-only guard -> normally refused)
  [string]$Worktree,               # run in an isolated git worktree <repo>.wt\<name> on branch agent/<name> (created from HEAD, reused if it exists)
  [string[]]$ExtraArgs = @()       # appended verbatim; works only when called with & (not pwsh -File)
)
$ErrorActionPreference = 'Stop'
$env:PATH = [Environment]::GetEnvironmentVariable('PATH','Machine') + ';' + [Environment]::GetEnvironmentVariable('PATH','User')

if (-not $Prompt -and -not $PromptFile) { throw 'Give -Prompt or -PromptFile' }
if ($PromptFile) { $Prompt = Get-Content -Raw -LiteralPath $PromptFile }
$Dir = (Resolve-Path -LiteralPath $Dir).Path
$isRepo = (git -C $Dir rev-parse --is-inside-work-tree 2>$null) -eq 'true'
if ($Mode -ne 'ro' -and -not $isRepo) { throw "Mode $Mode needs a git repo at $Dir (so changes can be reviewed/reverted with git). Run 'git init' there first." }

$wtInfo = $null
if ($Worktree) {
  if (-not $isRepo) { throw "-Worktree needs a git repo at $Dir" }
  if ($Worktree -notmatch '^[A-Za-z0-9._-]+$') { throw "-Worktree name may only contain letters, digits, '.', '_' and '-'" }
  $top    = (Resolve-Path -LiteralPath ((git -C $Dir rev-parse --show-toplevel).Trim())).Path
  $wtDir  = Join-Path "$top.wt" $Worktree
  $branch = "agent/$Worktree"
  if (-not (Test-Path -LiteralPath $wtDir)) {
    git -C $top rev-parse --verify --quiet "refs/heads/$branch" *> $null
    if ($LASTEXITCODE -eq 0) { $gitOut = git -C $top worktree add $wtDir $branch 2>&1 }
    else                     { $gitOut = git -C $top worktree add -b $branch $wtDir HEAD 2>&1 }
    if ($LASTEXITCODE -ne 0) { throw "git worktree add failed: $($gitOut -join ' ')" }
  }
  $wtInfo = "worktree=$wtDir branch=$branch (from HEAD of $top; uncommitted changes there are NOT included)"
  $Dir = $wtDir
}

if (-not $OutDir) {
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $OutDir = Join-Path $env:TEMP "agent-runs\$Agent-$stamp-$([guid]::NewGuid().ToString('N').Substring(0,6))"
}
New-Item -ItemType Directory -Force $OutDir | Out-Null
$rawFile   = Join-Path $OutDir 'raw.txt'
$errFile   = Join-Path $OutDir 'stderr.txt'
$finalFile = Join-Path $OutDir 'final.txt'

$a = [System.Collections.Generic.List[string]]::new()
$sendStdin = $true
switch ($Agent) {
  'codex' {
    $exe = Join-Path $env:APPDATA 'npm\codex.cmd'
    $a.AddRange([string[]]@('exec','-C',$Dir,'--skip-git-repo-check','--json','-o',$finalFile))
    switch ($Mode) {
      'ro'    { $a.AddRange([string[]]@('-s','read-only')) }
      'write' { $a.AddRange([string[]]@('-s','workspace-write')) }
      'full'  { $a.Add('--dangerously-bypass-approvals-and-sandbox') }
    }
    if (-not $Effort) { $Effort = 'medium' }
    $a.AddRange([string[]]@('-c',"model_reasoning_effort=$Effort"))
    if ($Model) { $a.AddRange([string[]]@('-m',$Model)) }
    $a.AddRange([string[]]$ExtraArgs)
    $a.Add('-')                                   # prompt from stdin
  }
  'opencode' {
    # Desktop-bundled CLI (matches the desktop app's DB). Never the npm opencode-ai package.
    $exe = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\resources\opencode-cli.exe'
    $a.AddRange([string[]]@('run','--format','json'))
    if ($Mode -eq 'ro')   { $a.AddRange([string[]]@('--agent','plan')) }
    if ($Mode -eq 'full') { $a.Add('--auto') }
    # Free-only guard (assumes no paid opencode balance). Free list = cost 0 in the live catalogue (cached daily by usage.ps1).
    $cache = Join-Path $env:TEMP 'agent-runs\opencode-free.txt'
    if (-not (Test-Path $cache) -or (Get-Item $cache).LastWriteTime.Date -lt (Get-Date).Date) {
      & (Join-Path $PSScriptRoot 'usage.ps1') -Only opencode | Out-Null }
    $free = @(Get-Content $cache -ErrorAction SilentlyContinue | Where-Object { $_ })
    if (-not $Model) { $Model = if ($free -contains 'opencode/crouton-alpha-free') { 'opencode/crouton-alpha-free' } else { $free | Select-Object -First 1 } }
    $base = ($Model -split '#')[0]
    if (-not $AllowPaid -and $free -notcontains $base) { throw "opencode model '$base' is not free today (free-only guard). Free: $($free -join ', '). Use -AllowPaid to override." }
    if ($Effort -and $Model -notmatch '#') { $Model = "$Model#$Effort" }
    $a.AddRange([string[]]@('-m',$Model))
    $a.AddRange([string[]]$ExtraArgs)             # prompt from stdin
  }
  'agy' {
    $exe = Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'
    $a.AddRange([string[]]@('-p',$Prompt,'--output-format','json','--print-timeout',"$($TimeoutSec)s"))
    if ($Mode -eq 'full') { $a.Add('--dangerously-skip-permissions') }
    else {
      $settings = if ($Mode -eq 'ro') { '{"permissions":{"deny":["write_file(*)","command(*)"]}}' }
                  else { '{"permissions":{"allow":["command(*)"]}}' }
      $settingsFile = Join-Path $OutDir 'agy-settings.json'
      Set-Content -LiteralPath $settingsFile -Value $settings -Encoding utf8NoBOM
      $a.AddRange([string[]]@('--settings',$settingsFile))
    }
    if (-not $Model) { $Model = 'gemini-3.8-flash-medium' }   # agy default (gemini-4-argon-medium) has its own small weekly bucket
    if ($Model)  { $a.AddRange([string[]]@('--model',$Model)) }
    if ($Effort) { $a.AddRange([string[]]@('--effort',$Effort)) }
    $a.AddRange([string[]]$ExtraArgs)
    $sendStdin = $false                           # agy -p does not read stdin; prompt goes as one argv item
  }
  'claude' {
    # Leaf worker: Agent/Task/Workflow removed -> cannot spawn agents. Prompt via stdin.
    $exe = Join-Path $HOME '.local\bin\claude.exe'
    if (-not $Model) { $Model = 'sonnet' }        # don't inherit whatever settings.json defaults to; be explicit
    $a.AddRange([string[]]@('-p','--model',$Model,'--output-format','json','--no-session-persistence',
                            '--disallowedTools','Agent,Task,Workflow'))
    switch ($Mode) {
      'ro'    { $a.AddRange([string[]]@('--permission-mode','plan')) }
      'write' { $a.AddRange([string[]]@('--permission-mode','acceptEdits')) }
      'full'  { $a.Add('--dangerously-skip-permissions') }
    }
    if ($Effort) { $a.AddRange([string[]]@('--effort',$Effort)) }
    $a.AddRange([string[]]$ExtraArgs)
  }
}
if (-not (Test-Path -LiteralPath $exe)) { throw "$Agent executable not found: $exe" }

$psi = [System.Diagnostics.ProcessStartInfo]::new($exe)
foreach ($x in $a) { $psi.ArgumentList.Add($x) }   # .NET quotes each item correctly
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
if ($sendStdin) { $p.StandardInput.Write($Prompt) }
$p.StandardInput.Close()
$timedOut = -not $p.WaitForExit($TimeoutSec * 1000)
if ($timedOut) { & taskkill /PID $p.Id /T /F 2>&1 | Out-Null; $p.WaitForExit(5000) | Out-Null }
$sw.Stop()
$raw = $outTask.Result; $err = $errTask.Result
Set-Content -LiteralPath $rawFile -Value $raw -Encoding utf8NoBOM
Set-Content -LiteralPath $errFile -Value $err -Encoding utf8NoBOM

# ---- extract final answer ----
$final = ''; $status = ''
switch ($Agent) {
  'codex' {
    if (Test-Path -LiteralPath $finalFile) { $final = Get-Content -Raw -LiteralPath $finalFile }
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $bad = $evts | Where-Object { $_.type -in 'error','turn.failed' } | Select-Object -Last 1
    $status = if ($bad) { "ERROR: $($bad | ConvertTo-Json -Compress -Depth 6)" } elseif ($evts | Where-Object type -eq 'turn.completed') { 'SUCCESS' } else { 'UNKNOWN' }
  }
  'opencode' {
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $texts = $evts | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.part.text }
    $final = ($texts | Select-Object -Last 1)
    $bad = $evts | Where-Object { $_.type -eq 'error' } | Select-Object -Last 1
    $status = if ($bad) { "ERROR: $($bad | ConvertTo-Json -Compress -Depth 6)" } elseif ($evts | Where-Object { $_.part.reason -eq 'stop' }) { 'SUCCESS' } else { 'UNKNOWN' }
  }
  'agy' {
    try { $j = $raw | ConvertFrom-Json; $final = $j.response; $status = $j.status
          if ($j.error) { $status += ": $($j.error)" }
          if ($j.denied_actions) { $status += " (denied: $(($j.denied_actions | ForEach-Object display_name) -join ', '))" } }
    catch { $status = 'UNPARSED' }
  }
  'claude' {
    try { $j = $raw | ConvertFrom-Json; $final = $j.result
          $status = if ($j.is_error) { "ERROR: $($j.subtype) $($j.api_error_status)" } else { 'SUCCESS' }
          $status += " (cost_usd=$($j.total_cost_usd))" }
    catch { $status = 'UNPARSED' }
  }
}
# quota hints for the caller
$hay = "$raw`n$err"
if ($hay -match 'provider\.free-limit|Free usage limit') { $status += ' | QUOTA: opencode free limit -> use another free model' }
elseif ($hay -match 'provider\.quota|Insufficient account funds') { $status += ' | QUOTA: opencode paid model, no balance -> use a free model' }
elseif ($hay -match 'RESOURCE_EXHAUSTED|Individual quota reached') { $status += ' | QUOTA: agy group exhausted -> other --model group (see usage.ps1)' }
elseif ($hay -match 'usage_limit_reached|rate_limit_reached|You''ve hit your usage limit') { $status += ' | QUOTA: codex plan limit -> wait for reset (usage.ps1)' }
if ($Agent -ne 'codex') { Set-Content -LiteralPath $finalFile -Value $final -Encoding utf8NoBOM }

"agent=$Agent mode=$Mode exit=$($p.ExitCode) timed_out=$timedOut elapsed_s=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
"status=$status"
"out_dir=$OutDir"
if ($wtInfo) { $wtInfo }
"----- final -----"
$final
if ($err -and ($status -notmatch '^SUCCESS' -or $timedOut)) { "----- stderr (tail) -----"; ($err -split "`n" | Select-Object -Last 15) -join "`n" }
if ($isRepo) { "----- git status --short ($Dir) -----"; git -C $Dir status --short }
