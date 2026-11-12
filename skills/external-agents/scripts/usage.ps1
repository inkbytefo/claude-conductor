<#
.SYNOPSIS
  One-shot quota / model availability report for codex, agy, opencode (+ how to read Claude's).
  Spends no model quota (codex reads local session snapshot, agy runs the /usage slash command,
  opencode reads the model catalogue). Also refreshes the opencode free-model cache used by run-agent.ps1.
.EXAMPLE
  & "$HOME\.claude\skills\external-agents\scripts\usage.ps1"            # all
  & "$HOME\.claude\skills\external-agents\scripts\usage.ps1" -Only opencode
#>
param([ValidateSet('all','codex','agy','opencode')][string]$Only = 'all')
$env:PATH = [Environment]::GetEnvironmentVariable('PATH','Machine') + ';' + [Environment]::GetEnvironmentVariable('PATH','User')
$cacheDir = Join-Path $env:TEMP 'agent-runs'; New-Item -ItemType Directory -Force $cacheDir | Out-Null

if ($Only -eq 'all') {
  '=== Claude Code ==='
  'Not readable from a shell. In a desktop session: ToolSearch "select:mcp__ccd_session_mgmt__get_usage" then call it (5-hour + weekly %, resets).'
  'Interactive CLI: /usage. Without extra usage, all Claude models stop when a window is full.'
  ''
}

if ($Only -in 'all','codex') {
  '=== codex (ChatGPT plan, one shared pool for all models) ==='
  try {
    $f = Get-ChildItem "$HOME\.codex\sessions" -Recurse -Filter *.jsonl | Sort-Object LastWriteTime -Descending |
         Where-Object { Select-String -LiteralPath $_.FullName -Pattern '"rate_limits":\{' -Quiet } | Select-Object -First 1
    $r = (Get-Content $f.FullName | Where-Object { $_ -match '"rate_limits":\{' } | Select-Object -Last 1 | ConvertFrom-Json).payload.rate_limits
    foreach ($k in 'primary','secondary') { $w = $r.$k
      '{0,-9} used={1,3}%  window={2}min  resets={3}' -f $k, $w.used_percent, $w.window_minutes, [DateTimeOffset]::FromUnixTimeSeconds($w.resets_at).LocalDateTime.ToString('yyyy-MM-dd HH:mm') }
    "plan=$($r.plan_type) credits=$($r.credits.balance) limit_reached=$($r.rate_limit_reached_type)"
    "snapshot from last non-ephemeral codex run at $($f.LastWriteTime) (stale if old; any codex run refreshes it)"
  } catch { "could not read codex snapshot: $_" }
  ''
}

if ($Only -in 'all','agy') {
  '=== agy (quota per model GROUP; weekly + 5h buckets) ==='
  try {
    $raw = & "$env:LOCALAPPDATA\agy\bin\agy.exe" -p '/usage' --output-format json --print-timeout 60s 2>$null
    $j = ($raw -join "`n") | ConvertFrom-Json
    foreach ($g in $j.command.data.groups) {
      $gname = @($g.name, $g.label, $g.title, $g.display_name, $g.id) | Where-Object { $_ } | Select-Object -First 1
      foreach ($b in $g.buckets) {
        $rem = if ($null -ne $b.remaining_fraction) { [math]::Round([double]$b.remaining_fraction * 100, 1) } else { '?' }
        $reset = if ($b.reset_time) { ([DateTimeOffset]::Parse($b.reset_time)).LocalDateTime.ToString('yyyy-MM-dd HH:mm') } else { '' }
        '{0,-24} {1,-7} remaining={2,5}%  resets={3} {4}' -f $gname, $b.window, $rem, $reset, $(if ($b.disabled) {'(disabled)'} else {''})
      }
    }
    'Groups: Gemini (flash/pro) | Gemini 4 Argon (agy default model!) | Claude+GPT-OSS (shared). 0% -> pick another group via --model.'
  } catch { "agy /usage failed: $_  (fallback: agy -p ""/usage"")" }
  ''
}

if ($Only -in 'all','opencode') {
  '=== opencode (FREE models only by default; the free set changes over time) ==='
  try {
    $exe = "$env:LOCALAPPDATA\Programs\ai.opencode.desktop\resources\opencode-cli.exe"
    $models = ((& $exe api model.list 2>$null) -join "`n" | ConvertFrom-Json).data
    $free = $models | Where-Object { $_.enabled -and $_.status -eq 'active' -and
              -not ($_.cost | Where-Object { $_.input -ne 0 -or $_.output -ne 0 }) } |
            ForEach-Object { "$($_.providerID)/$($_.id)" } | Sort-Object
    $free | Set-Content -LiteralPath (Join-Path $cacheDir 'opencode-free.txt') -Encoding utf8NoBOM
    "free models today ($(@($free).Count)):"; $free | ForEach-Object { "  $_" }
    try { $d = ((& $exe api model.default 2>$null) -join "`n" | ConvertFrom-Json).data; "default model: $($d.providerID)/$($d.id)" } catch {}
    'Free usage is rate-limited (429 provider.free-limit, retryAfterMs ~35 min seen) -> switch to another free model.'
    'Remaining free quota/balance is only visible in the web console.'
  } catch { "opencode model.list failed: $_" }
}
