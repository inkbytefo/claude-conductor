#Requires -Version 7.0
# Run: pwsh -File tests/wrapper.test.ps1
# Checks the command line run-agent.ps1 builds for every agent/mode via -DryRun. Starts no agent, needs no CLI installed.
$ErrorActionPreference = 'Stop'
$run = Join-Path $PSScriptRoot '..' 'skills' 'external-agents' 'scripts' 'run-agent.ps1'
$self = (Get-Process -Id $PID).Path                      # any existing executable stands in for the CLIs
foreach ($n in 'CODEX', 'OPENCODE', 'AGY', 'CLAUDE', 'QODER', 'KILO', 'CLINE') { Set-Item "Env:CONDUCTOR_${n}_EXE" $self }
Remove-Item Env:OPENCODE_CONFIG_CONTENT, Env:KILO_CONFIG_CONTENT, Env:CONDUCTOR_ROLE -ErrorAction SilentlyContinue

$repo = Join-Path ([IO.Path]::GetTempPath()) "cc-wrapper-test-$([guid]::NewGuid().ToString('N').Substring(0,8))"
New-Item -ItemType Directory $repo | Out-Null
git -C $repo init -q
$plain = Join-Path ([IO.Path]::GetTempPath()) "cc-wrapper-plain-$([guid]::NewGuid().ToString('N').Substring(0,8))"
New-Item -ItemType Directory $plain | Out-Null

$fail = 0
function Dry { param([hashtable]$p) $p.DryRun = $true; if (-not $p.Prompt) { $p.Prompt = 'hello' }; (& $run @p 2>&1 | Out-String) }
function Check($name, $text, [string[]]$has, [string[]]$hasNot = @()) {
  $bad = @($has | Where-Object { $text -notlike "*$_*" }) + @($hasNot | Where-Object { $text -like "*$_*" } | ForEach-Object { "NOT $_" })
  if ($bad) { $script:fail++; "FAIL $name  -> missing/unexpected: $($bad -join ' | ')" } else { "ok   $name" }
}
function Throws($name, [hashtable]$p, $pattern) {
  try { Dry $p | Out-Null; $script:fail++; "FAIL $name  -> did not throw" }
  catch { if ("$_" -match $pattern) { "ok   $name" } else { $script:fail++; "FAIL $name  -> $_" } }
}

Check 'codex full: bypass + stdin'         (Dry @{ Agent = 'codex'; Dir = $repo }) '--dangerously-bypass-approvals-and-sandbox', 'model_reasoning_effort=medium', 'prompt=stdin'
Check 'codex ro: read-only sandbox'        (Dry @{ Agent = 'codex'; Dir = $repo; Mode = 'ro'; Model = 'm1'; Effort = 'high' }) '"-s","read-only"', '"-m","m1"', 'model_reasoning_effort=high' '--dangerously-bypass'
Check 'codex write: workspace-write'       (Dry @{ Agent = 'codex'; Dir = $repo; Mode = 'write' }) '"-s","workspace-write"'
Check 'claude full: spawn tools removed'   (Dry @{ Agent = 'claude'; Dir = $repo }) '"--disallowedTools","Agent,Task,Workflow"', '--dangerously-skip-permissions', '"--model","sonnet"'
Check 'claude ro: plan mode'               (Dry @{ Agent = 'claude'; Dir = $repo; Mode = 'ro' }) '"--permission-mode","plan"' '--dangerously-skip-permissions'
Check 'qoder full: leaf + bypass'          (Dry @{ Agent = 'qoder'; Dir = $repo; Model = 'efficient'; Effort = 'high' }) '"-p","-o","json","-w"', '--dangerously-skip-permissions', '"--disallowed-tools","Agent,Task"', '"-m","efficient"', '"--reasoning-effort","high"', 'prompt=stdin'
Check 'qoder ro: dont_ask, no writes'      (Dry @{ Agent = 'qoder'; Dir = $repo; Mode = 'ro' }) '"--permission-mode","dont_ask"', 'Agent,Task,Write,Edit' '--dangerously-skip-permissions'
Check 'qoder write: accept_edits'          (Dry @{ Agent = 'qoder'; Dir = $repo; Mode = 'write' }) '"--permission-mode","accept_edits"'
Check 'agy full: prompt as argument'       (Dry @{ Agent = 'agy'; Dir = $repo }) '"-p","<prompt>"', '--dangerously-skip-permissions', '"--model","gemini-3.8-flash-medium"', 'prompt=argument'
Check 'agy ro: settings file, no bypass'   (Dry @{ Agent = 'agy'; Dir = $repo; Mode = 'ro' }) '--settings' '--dangerously-skip-permissions'
Check 'agy long brief goes through a file' (Dry @{ Agent = 'agy'; Dir = $repo; Prompt = ('x' * 20001) }) '--add-dir', '"-p","<prompt>"'
Check 'opencode full: standalone + leaf'   (Dry @{ Agent = 'opencode'; Dir = $repo; Model = 'opencode/x'; AllowPaid = $true; Effort = 'low' }) '--standalone', '--auto', '"-m","opencode/x#low"', 'env=OPENCODE_CONFIG_CONTENT=<json'
Check 'opencode ro: plan agent'            (Dry @{ Agent = 'opencode'; Dir = $repo; Mode = 'ro'; Model = 'opencode/x'; AllowPaid = $true }) '"--agent","plan"' '--auto'
Check 'worktree is planned, not created'   (Dry @{ Agent = 'codex'; Dir = $repo; Worktree = 'task-1' }) 'branch=agent/task-1', 'dry run: not created'
Check 'ro works outside a git repo'        (Dry @{ Agent = 'codex'; Dir = $plain; Mode = 'ro' }) 'dry_run=1'
Throws 'full refuses a non-repo dir'       @{ Agent = 'codex'; Dir = $plain } 'needs a git repo'
Throws 'bad worktree name is rejected'     @{ Agent = 'codex'; Dir = $repo; Worktree = 'a b' } 'must start with'
Throws 'opencode paid model is refused'    @{ Agent = 'opencode'; Dir = $repo; Model = 'opencode/definitely-not-free' } 'not free today|no free-model list'
Check 'claude provider: write by default, user settings only' (Dry @{ Agent = 'claude'; Dir = $repo; Provider = 'openrouter'; Model = 'vendor/model' }) 'mode=write', '"--setting-sources","user"' '--dangerously-skip-permissions'
Check 'kilo: write by default, leaf rules'  (Dry @{ Agent = 'kilo'; Dir = $repo; Model = 'kilo/x'; AllowPaid = $true }) 'mode=write', '"--agent","code"', 'KILO_CONFIG_CONTENT=<json'
Check 'cline: dry run in a worktree'        (Dry @{ Agent = 'cline'; Dir = $repo; Worktree = 'c1'; Model = 'v/m'; AllowPaid = $true }) 'mode=write', '"--auto-approve","true"'
Throws '-Provider only with claude'         @{ Agent = 'codex'; Dir = $repo; Provider = 'openrouter'; Model = 'm' } 'only supported with -Agent claude'
Throws 'kilo refuses full'                  @{ Agent = 'kilo'; Dir = $repo; Mode = 'full' } 'not supported'
Throws 'cline refuses ro'                   @{ Agent = 'cline'; Dir = $repo; Mode = 'ro'; Model = 'v/m' } 'ro is not supported'
Throws 'cline needs a worktree'             @{ Agent = 'cline'; Dir = $repo; Model = 'v/m' } 'requires -Worktree'
Throws 'cline unapproved model is refused'  @{ Agent = 'cline'; Dir = $repo; Worktree = 'c2'; Model = 'v/not-approved' } 'not in cline-models'

# codex / agy copies (host.txt) keep the stricter permission defaults
$copy = Join-Path ([IO.Path]::GetTempPath()) "cc-wrapper-host-$([guid]::NewGuid().ToString('N').Substring(0,8))"
Copy-Item (Split-Path $run) $copy -Recurse
Set-Content (Join-Path $copy 'host.txt') 'codex'
$claudeRun = $run; $run = Join-Path $copy 'run-agent.ps1'
Check 'codex copy: write by default'        (Dry @{ Agent = 'codex'; Dir = $repo }) 'mode=write', 'env=CONDUCTOR_PORT=codex' '--dangerously-bypass'
Throws 'codex copy: full needs -AllowBypass' @{ Agent = 'codex'; Dir = $repo; Mode = 'full' } 'AllowBypass'
Throws 'codex copy: no permission ExtraArgs' @{ Agent = 'codex'; Dir = $repo; ExtraArgs = @('--dangerously-bypass-approvals-and-sandbox') } 'not supported'
Throws 'codex copy: agy needs a model'       @{ Agent = 'agy'; Dir = $repo } 'current AGY model'
$run = $claudeRun
Remove-Item $copy -Recurse -Force

if (Test-Path "$repo.wt") { $fail++; 'FAIL dry run created a worktree' } else { 'ok   dry run created nothing' }

Remove-Item $repo, $plain -Recurse -Force
if ($fail) { "`n$fail failing"; exit 1 } else { "`nall passed"; exit 0 }
