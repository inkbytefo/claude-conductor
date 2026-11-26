#Requires -Version 7.0
<#
.SYNOPSIS
  Run codex / agy / opencode / qodercli / claude / kilo / cline as a headless LEAF sub-agent: timeout, safe prompt passing,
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
  [Parameter(Mandatory)][ValidateSet('codex', 'opencode', 'agy', 'claude', 'qoder', 'kilo', 'cline')][string]$Agent,
  [string]$Prompt,
  [string]$PromptFile,
  [string]$Dir = (Get-Location).Path,
  [ValidateSet('full', 'write', 'ro')][string]$Mode,              # default: full in the Claude Code copy, write in codex/agy copies and for kilo/cline/-Provider. full = no prompts, no sandbox
  [string]$Model,
  [string]$Effort,                 # codex: model_reasoning_effort (default medium) · agy/claude: --effort · qoder: --reasoning-effort · opencode: #variant
  [int]$TimeoutSec = 900,
  [string]$OutDir,
  [string]$Worktree,               # isolated git worktree <repo>.wt/<name> on branch agent/<name> (from HEAD; reused if it exists)
  [string]$ReportFile,             # copy the full final answer here and print only its last -TailLines lines
  [int]$TailLines = 15,
  [switch]$AllowPaid,              # opencode/kilo: allow non-free models · cline: allow models missing from cline-models.txt
  [string]$Provider,               # claude only: third-party Anthropic-compatible provider from providers.json (may cost money)
  [string]$FastModel,              # claude + -Provider: model for the haiku/background slot (default: -Model)
  [string]$CliProvider = 'cline',  # cline only: Cline provider id
  [switch]$DryRun,                 # print the resolved command and exit; starts no model, creates no worktree
  [switch]$AllowBypass,
  [string[]]$ExtraArgs = @()       # appended verbatim to the CLI arguments
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'agents.ps1')
Update-AgentPath
if ($env:CONDUCTOR_ROLE -eq 'member') { throw 'Leaf workers cannot launch external agents.' }
$hostApp = Get-ConductorHost
$strict = $hostApp -ne 'claude'     # codex/agy copies: no bypass without -AllowBypass, no permission overrides
if (-not $Mode) { $Mode = if ($strict -or $Provider -or $Agent -in 'kilo', 'cline') { 'write' } else { 'full' } }
if ($strict -and $Mode -eq 'full' -and -not $AllowBypass) { throw 'Full mode requires explicit -AllowBypass authorization.' }

if (-not $Prompt -and -not $PromptFile) { throw 'Give -Prompt or -PromptFile' }
if ($PromptFile) { $Prompt = Get-Content -Raw -LiteralPath $PromptFile -Encoding utf8 }
# Every worker started here is a leaf. The rule travels with every prompt so no caller can forget it
# (for codex and agy it is the only barrier; claude and opencode also lose their spawn tools below).
$Prompt = $Prompt.TrimEnd() + "`n`nYou are a leaf worker: do this task yourself. Do not spawn sub-agents and do not start other agent CLIs."
foreach ($extra in $ExtraArgs) {
  if (-not $strict) { break }
  if ($extra -match 'dangerously|sandbox|permission|hook-trust|--yolo|^--?s(?:=|$)|^--?a(?:=|$)|^-c(?:=|$)|^--config(?:=|$)|^--(?:no-)?hooks?') {
    throw 'Permission/config overrides through ExtraArgs are not supported. Use the named mode parameters.'
  }
}
if ($Provider -and $Agent -ne 'claude') { throw '-Provider is only supported with -Agent claude.' }
if ($FastModel -and -not $Provider) { throw '-FastModel requires -Provider.' }
if ($Agent -in 'kilo', 'cline') {
  if ($Mode -eq 'full') { throw "Mode full is not supported for $Agent." }
  if ($ExtraArgs.Count) { throw "ExtraArgs is not supported for $Agent (it could undo the permission rules)." }
}
if ($Provider -and $ExtraArgs.Count) { throw 'ExtraArgs is not supported with -Provider (it could change settings or routing).' }
if ($Agent -eq 'cline') {
  if ($Mode -eq 'ro') { throw 'cline ro is not supported: plan mode has not been verified to block writes. Use another agent for read-only work.' }
  if (-not $Worktree) { throw 'cline write requires -Worktree (it auto-approves every tool).' }
  if (-not $Model) { throw 'cline requires an explicit -Model.' }
  if (-not $AllowPaid) {
    $approved = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'cline-models.txt') -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
    if ($approved -cnotcontains "$CliProvider $Model") { throw "cline model '$CliProvider $Model' is not in cline-models.txt (user-approved free models). Add it after the user approves it, or use -AllowPaid." }
  }
}
$providerDef = $null; $secret = $null
if ($Provider) {
  $providerDef = Get-Providers | Where-Object name -eq $Provider | Select-Object -First 1
  if (-not $providerDef) { throw "Unknown provider '$Provider'. Known: $((Get-Providers).name -join ', ')" }
  if (-not $Model) { throw '-Provider requires an explicit -Model (the provider''s own model id).' }
  $secret = Get-SecretEnv $providerDef.keyEnv
  if (-not $secret -and -not $DryRun) { throw "Environment variable $($providerDef.keyEnv) is not set." }
}
$callerDir = (Get-Location).Path
$Dir = (Resolve-Path -LiteralPath $Dir).Path
$isRepo = (git -C $Dir rev-parse --is-inside-work-tree 2>$null) -eq 'true'
if ($Mode -ne 'ro' -and -not $isRepo) { throw "Mode $Mode needs a git repo at $Dir (so changes can be reviewed/reverted with git). Run 'git init' there first." }

# ---- optional worktree isolation ----
$wtInfo = $null; $wtDir = $null; $branch = $null
if ($Worktree) {
  if (-not $isRepo) { throw "-Worktree needs a git repo at $Dir" }
  if ($Worktree -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$') { throw "-Worktree must start with a letter/digit and contain up to 64 letters, digits, underscores or hyphens" }
  $top    = (Resolve-Path -LiteralPath ((git -C $Dir rev-parse --show-toplevel).Trim())).Path
  $wtDir  = Join-Path "$top.wt" $Worktree
  $branch = "agent/$Worktree"
  if (Test-Path -LiteralPath $wtDir) {
    $existingTop = git -C $wtDir rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Existing worktree directory is not a git working tree.' }
    $expectedCommon = (git -C $top rev-parse --path-format=absolute --git-common-dir).Trim()
    $existingCommon = (git -C $wtDir rev-parse --path-format=absolute --git-common-dir).Trim()
    $existingBranch = (git -C $wtDir branch --show-current).Trim()
    if ([IO.Path]::GetFullPath($existingTop.Trim()) -ne [IO.Path]::GetFullPath($wtDir) -or
        $existingCommon -ne $expectedCommon -or $existingBranch -ne $branch) {
      throw 'Existing directory is not the requested worktree of this repository on the expected branch.'
    }
    $Dir = $wtDir
  }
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
$envSet = @{ CONDUCTOR_ROLE = 'member'; CONDUCTOR_PORT = $hostApp }          # extra environment for the child process
# Third-party provider keys never reach a child implicitly (a CLI could silently bill them).
$envRemove = [System.Collections.Generic.List[string]]::new()
if ($Agent -in 'claude', 'kilo', 'cline') { foreach ($d in Get-Providers) { $envRemove.Add($d.keyEnv) } }
$kiloAgent = $null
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
        $openConfig = if ($env:OPENCODE_CONFIG_CONTENT) { $env:OPENCODE_CONFIG_CONTENT | ConvertFrom-Json -AsHashtable } else { @{} }
    if (!$openConfig.ContainsKey('permission')) { $openConfig.permission = @{} }
    if ($openConfig.permission -isnot [System.Collections.IDictionary]) { throw 'OpenCode permission config must be an object before applying the leaf rule.' }
    $openConfig.permission.subagent = 'deny'
    $envSet['OPENCODE_CONFIG_CONTENT'] = $openConfig | ConvertTo-Json -Depth 30 -Compress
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
                  else { '{"permissions":{"allow":["command(*)"],"deny":["command(codex)","command(claude)","command(agy)","command(opencode)","command(opencode-cli)","command(qodercli)","command(kilo)","command(cline)"]}}' }
      $settingsFile = Join-Path $OutDir 'agy-settings.json'
      if (-not $DryRun) { Set-Content -LiteralPath $settingsFile -Value $settings -Encoding utf8NoBOM }
      Add '--settings' $settingsFile
    }
    if (-not $Model -and $strict) { throw 'Pass a current AGY model id from usage.ps1 -Only agy.' }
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
    if ($providerDef) {
      # Project/local settings could redirect the endpoint (and the key), so only the isolated user scope is loaded.
      Add '--setting-sources' 'user'
      foreach ($k in 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'ANTHROPIC_CUSTOM_HEADERS', 'ANTHROPIC_SMALL_FAST_MODEL',
                     'CLAUDE_CODE_OAUTH_TOKEN', 'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY') { $envRemove.Add($k) }
      $fast = if ($FastModel) { $FastModel } else { $Model }
      $stateRoot = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME '.local/share' }
      $claudeConfig = Join-Path $stateRoot "conductor/claude-providers/$($providerDef.name)"
      if (-not $DryRun) { New-Item -ItemType Directory -Force $claudeConfig | Out-Null }
      $envSet['CLAUDE_CONFIG_DIR'] = $claudeConfig
      $envSet['ANTHROPIC_BASE_URL'] = $providerDef.baseUrl
      $envSet['ANTHROPIC_API_KEY'] = ''
      foreach ($k in 'ANTHROPIC_MODEL', 'ANTHROPIC_DEFAULT_FABLE_MODEL', 'ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'CLAUDE_CODE_SUBAGENT_MODEL') { $envSet[$k] = $Model }
      $envSet['ANTHROPIC_DEFAULT_HAIKU_MODEL'] = $fast
    }
    $a.AddRange([string[]]$ExtraArgs)               # prompt from stdin
  }
  'kilo' {
    $kiloAgent = if ($Mode -eq 'ro') { 'plan' } else { 'code' }
    Add 'run' '--format' 'json' '--pure' '--dir' $Dir '--agent' $kiloAgent
    if ($Mode -eq 'write') { Add '--auto' }          # approves everything that is not explicitly denied
    $config = if ($env:KILO_CONFIG_CONTENT) { $env:KILO_CONFIG_CONTENT | ConvertFrom-Json -AsHashtable } else { @{} }
    $denied = @('task', 'agent_manager', 'background_process', 'schedule_wakeup', 'cron_create', 'cron_delete', 'goal')
    if ($Mode -eq 'ro') { $denied += 'edit', 'bash' }
    $rules = @{}; foreach ($k in $denied) { $rules[$k] = 'deny' }
    if ($Mode -eq 'write') {
      $bash = [ordered]@{}; foreach ($c in 'codex', 'claude', 'agy', 'opencode', 'opencode-cli', 'qodercli', 'kilo', 'cline') { $bash["$c *"] = 'deny'; $bash[$c] = 'deny' }
      $rules['bash'] = $bash
    }
    # Set both levels: a project kilo.json was observed to override the top-level rules alone.
    if ($config.permission -isnot [System.Collections.IDictionary]) { $config.permission = @{} }
    if ($config.agent -isnot [System.Collections.IDictionary]) { $config.agent = @{} }
    if ($config.agent[$kiloAgent] -isnot [System.Collections.IDictionary]) { $config.agent[$kiloAgent] = @{} }
    if ($config.agent[$kiloAgent].permission -isnot [System.Collections.IDictionary]) { $config.agent[$kiloAgent].permission = @{} }
    foreach ($k in $rules.Keys) { $config.permission[$k] = $rules[$k]; $config.agent[$kiloAgent].permission[$k] = $rules[$k] }
    $envSet['KILO_CONFIG_CONTENT'] = $config | ConvertTo-Json -Depth 30 -Compress
    $free = @()
    if (-not $AllowPaid) {
      $cache = Join-Path (Get-AgentRunRoot) 'kilo-free.txt'
      if (-not $DryRun -and (-not (Test-Path $cache) -or (Get-Item $cache).LastWriteTime.Date -lt (Get-Date).Date)) {
        & (Join-Path $PSScriptRoot 'usage.ps1') -Only kilo | Out-Null
      }
      $free = @(Get-Content $cache -ErrorAction SilentlyContinue | Where-Object { $_ })
    }
    if (-not $Model) { $Model = 'kilo/kilo-auto/free' }
    if (-not $AllowPaid -and $free -cnotcontains $Model) {
      if ($DryRun -and -not $free.Count) { $wtInfo = (@($wtInfo, 'kilo free list not cached: run usage.ps1 -Only kilo') | Where-Object { $_ }) -join ' | ' }
      else { throw "kilo model '$Model' is not on today's free list (free-only guard). Free: $($free -join ', '). Use -AllowPaid only with user authorization." }
    }
    Add '-m' $Model
    if ($Effort) { Add '--variant' $Effort }          # prompt from stdin
  }
  'cline' {
    $stdinPrompt = $false
    $promptArg = $Prompt
    if ($Prompt.Length -gt 20000) {
      $briefFile = Join-Path $OutDir 'prompt.md'
      if (-not $DryRun) { Set-Content -LiteralPath $briefFile -Value $Prompt -Encoding utf8NoBOM }
      $promptArg = "Your complete task brief is in the file '$briefFile'. Read that file first, then carry out the brief exactly."
    }
    # Always explicit: the CLI default for auto-approve is true.
    Add '--json' '--auto-approve' 'true' '-c' $Dir '-P' $CliProvider '-m' $Model '-t' "$TimeoutSec"
    if ($Effort) { Add '--thinking' $Effort }
    Add $promptArg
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
  # Merged config JSON may contain the user's own settings (including keys): never print it.
  foreach ($k in $envSet.Keys) { "env=$k=$(if ($k -like '*_CONFIG_CONTENT') { "<json $($envSet[$k].Length) chars>" } else { $envSet[$k] })" }
  if ($providerDef) { "provider=$($providerDef.name) key_env=$($providerDef.keyEnv) key_present=$([bool]$secret) (ANTHROPIC_AUTH_TOKEN is set only at run time)" }
  if ($kiloAgent) { 'kilo_preflight=runs before the model at run time' }
  'args=' + (($a | ForEach-Object { if ($_ -ceq $promptArg) { '<prompt>' } else { $_ } }) | ConvertTo-Json -Compress)
  exit 0
}
if (-not $exe) { throw "$Agent CLI not found (set CONDUCTOR_$($Agent.ToUpper())_EXE or install it)." }

# ---- kilo preflight: fail closed on the EFFECTIVE tool list, whatever config files say ----
if ($kiloAgent) {
  $previous = $env:KILO_CONFIG_CONTENT
  try {
    $env:KILO_CONFIG_CONTENT = $envSet['KILO_CONFIG_CONTENT']
    Push-Location -LiteralPath $Dir
    try {
      $info = ((& $exe debug agent $kiloAgent --pure 2>$null) -join "`n") | ConvertFrom-Json
      $resolved = ((& $exe debug config --pure 2>$null) -join "`n") | ConvertFrom-Json
    } finally { Pop-Location }
  } finally { $env:KILO_CONFIG_CONTENT = $previous }
  if (-not $info.tools -or -not $resolved) { throw 'kilo preflight could not read the effective tools/config; refusing to run.' }
  $enabled = @($info.tools.PSObject.Properties | Where-Object Value | ForEach-Object Name)
  if ($Mode -eq 'ro') {
    $safe = 'invalid', 'question', 'read', 'glob', 'grep', 'webfetch', 'websearch', 'skill', 'plan_exit', 'suggest', 'board_read', 'board_post', 'todowrite'
    $unsafe = @($enabled | Where-Object { $_ -notin $safe })
    $mcp = @(if ($resolved.mcp) { $resolved.mcp.PSObject.Properties | Where-Object { $_.Value.enabled -ne $false } | ForEach-Object Name })
    if ($mcp.Count) { throw "kilo preflight: ro refused because MCP servers are enabled ($($mcp -join ', ')) and their writes cannot be ruled out." }
  } else {
    $unsafe = @($enabled | Where-Object { $_ -in 'task', 'agent_manager', 'background_process', 'schedule_wakeup', 'cron_create' })
  }
  if ($unsafe.Count) { throw "kilo preflight: forbidden tools are still enabled for '$kiloAgent': $($unsafe -join ', '). Refusing to run." }
}

# ---- run ----
$psi = [System.Diagnostics.ProcessStartInfo]::new($exe)
foreach ($x in $a) { $psi.ArgumentList.Add($x) }    # .NET quotes each item correctly
foreach ($k in $envRemove) { [void]$psi.Environment.Remove($k) }
foreach ($k in $envSet.Keys) { $psi.Environment[$k] = $envSet[$k] }
if ($providerDef) { $psi.Environment['ANTHROPIC_AUTH_TOKEN'] = $secret }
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
function Protect([string]$Text) { if ($secret -and $Text) { $Text.Replace($secret, '[REDACTED]') } else { $Text } }
$raw = Protect $raw; $err = Protect $err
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
  'kilo' {
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $final = $evts | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.part.text } | Select-Object -Last 1
    $bad = $evts | Where-Object { $_.type -eq 'error' } | Select-Object -Last 1
    $finish = $evts | Where-Object { $_.type -eq 'step_finish' } | Select-Object -Last 1
    $status = if ($bad) { "ERROR: $($bad | ConvertTo-Json -Compress -Depth 6)" } elseif ($finish.part.reason -eq 'stop') { 'SUCCESS' } else { 'UNKNOWN' }
    $cost = ($evts | Where-Object { $_.type -eq 'step_finish' } | ForEach-Object { [double]$_.part.cost } | Measure-Object -Sum).Sum
    $used = @($evts | ForEach-Object { $_.part.model.modelID } | Where-Object { $_ } | Sort-Object -Unique)
    $status += " (cost=$([double]$cost) routed=$($used -join ','))"
    if (-not $AllowPaid -and $cost -gt 0) { $status = "ERROR: PAID-USAGE on a free-only run | $status" }
    $spawned = @($evts | Where-Object { $_.type -eq 'tool_use' -and $_.part.tool -in 'task', 'agent_manager' -and $_.part.state.status -eq 'completed' }).Count
    if ($spawned) { $status += " | LEAF-VIOLATION: kilo made $spawned sub-agent tool call(s)" }
  }
  'cline' {
    $evts = $raw -split "`n" | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { try { $_ | ConvertFrom-Json } catch {} }
    $result = $evts | Where-Object { $_.type -eq 'run_result' } | Select-Object -Last 1
    $final = $result.text
    $status = if (-not $result) { 'UNPARSED' } elseif ($result.finishReason -eq 'completed') { 'SUCCESS' } else { "ERROR: finishReason=$($result.finishReason)" }
    $cost = $result.usage.totalCost
    if ($status -eq 'SUCCESS') { $status += " (cost_usd=$cost)" }
    $listed = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'cline-models.txt') -ErrorAction SilentlyContinue) -contains "$CliProvider $Model"
    if ((-not $AllowPaid -or $listed) -and $cost -gt 0) { $status = "ERROR: PAID-USAGE on a free-only model | $status" }
    $spawned = @($evts | Where-Object { $_.type -eq 'team_event' -or ($_.type -eq 'agent_event' -and $_.event.type -eq 'content_start' -and "$($_.event.toolName)" -match 'spawn|subagent|team') }).Count
    if ($spawned) { $status += " | LEAF-VIOLATION: cline emitted $spawned sub-agent/team event(s)" }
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
$final = Protect "$final"; $status = Protect "$status"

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
    '(?i)"statusCode":\s*429|rate.?limit(ed| exceeded| reached)|FreeUsageLimit' { 'rate limit -> use another model or pool (usage.ps1)'; break }
    'model \S+ is (unavailable|not available)|no models available'            { 'qoder has no usable model for this account (credits/plan) -> use another pool'; break }
  }
  if ($quota) { $status += " | QUOTA: $quota" }
}
$outcome = if ($timedOut) { 'TIMEOUT' } elseif ($quota) { 'QUOTA' } elseif ($status -match '^SUCCESS') { 'SUCCESS' } else { 'ERROR' }
if (-not $timedOut -and $p.ExitCode -ne 0 -and $outcome -eq 'SUCCESS') { $outcome = 'ERROR'; $status += ' | nonzero process exit' }
if ($status -match 'LEAF-VIOLATION' -and $outcome -eq 'SUCCESS') { $outcome = 'ERROR' }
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
if ($Agent -eq 'cline') { 'warning=cline is NOT a hard leaf and auto-approves every tool; a worktree is not a sandbox' }
if ($Agent -eq 'agy' -and $Mode -eq 'write') { 'warning=agy write allows all commands except listed agent CLIs; command deny rules are unverified on Windows' }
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
