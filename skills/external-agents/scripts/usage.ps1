#Requires -Version 7.0
<#
.SYNOPSIS
  One-shot quota + live model report for codex, agy, opencode and qodercli (and how to read Claude's).
  Spends no model quota. Also refreshes the opencode free-model cache used by run-agent.ps1.
  CLIs that are not installed are reported as such — treat that pool as unavailable.
.EXAMPLE
  & usage.ps1                 # everything
  & usage.ps1 -Only qoder
#>
param([ValidateSet('all', 'codex', 'agy', 'opencode', 'qoder')][string]$Only = 'all')
. (Join-Path $PSScriptRoot 'agents.ps1')
Update-AgentPath
$cacheDir = Get-AgentRunRoot
function Want($name) { $Only -in 'all', $name }

if ($Only -eq 'all') {
  '=== Claude Code ==='
  'Not readable from a shell. Desktop session: ToolSearch "select:mcp__ccd_session_mgmt__get_usage" then call it (5-hour + weekly %).'
  'Interactive CLI: /usage. Without extra usage, all Claude models stop when a window is full.'
  ''
}

if (Want codex) {
  '=== codex (one shared pool for all models: 5-hour + weekly) ==='
  $exe = Resolve-AgentExe codex
  if (-not $exe) { 'not installed -> pool unavailable' } else {
    try {
      $f = Get-ChildItem (Join-Path $HOME '.codex/sessions') -Recurse -Filter *.jsonl | Sort-Object LastWriteTime -Descending |
           Where-Object { Select-String -LiteralPath $_.FullName -Pattern '"rate_limits":\{' -Quiet } | Select-Object -First 1
      $r = (Get-Content $f.FullName | Where-Object { $_ -match '"rate_limits":\{' } | Select-Object -Last 1 | ConvertFrom-Json).payload.rate_limits
      foreach ($k in 'primary', 'secondary') { $w = $r.$k
        '{0,-9} used={1,3}%  window={2}min  resets={3}' -f $k, $w.used_percent, $w.window_minutes, [DateTimeOffset]::FromUnixTimeSeconds($w.resets_at).LocalDateTime.ToString('yyyy-MM-dd HH:mm') }
      "plan=$($r.plan_type) limit_reached=$($r.rate_limit_reached_type)"
      "snapshot from the last non-ephemeral codex run at $($f.LastWriteTime) (stale if old; any codex run refreshes it)"
    } catch { "could not read codex rate-limit snapshot: $_" }
    try {
      $m = ((& $exe debug models 2>$null) -join "`n") | ConvertFrom-Json
      $list = if ($m.models) { $m.models } else { $m }
      'models: ' + (($list | Where-Object visibility -eq 'list' | ForEach-Object { "$($_.slug)[$((@($_.supported_reasoning_levels.effort) | Select-Object -Last 1))]" }) -join ', ') + '   ([max effort])'
    } catch { "could not list codex models: $_" }
  }
  ''
}

if (Want agy) {
  '=== agy (quota per model GROUP; weekly + 5h buckets) ==='
  $exe = Resolve-AgentExe agy
  if (-not $exe) { 'not installed -> pool unavailable' } else {
    try {
      $j = ((& $exe -p '/usage' --output-format json --print-timeout 60s 2>$null) -join "`n") | ConvertFrom-Json
      foreach ($g in $j.command.data.groups) {
        $gname = @($g.name, $g.label, $g.title, $g.display_name, $g.id) | Where-Object { $_ } | Select-Object -First 1
        foreach ($b in $g.buckets) {
          $rem = if ($null -ne $b.remaining_fraction) { [math]::Round([double]$b.remaining_fraction * 100, 1) } else { '?' }
          # ConvertFrom-Json may already have turned the ISO string into a DateTime; never parse with the machine's culture.
          $rt = $b.reset_time
          $reset = if ($rt -is [datetime]) { $rt.ToLocalTime().ToString('yyyy-MM-dd HH:mm') }
                   elseif ($rt) { [DateTimeOffset]::Parse("$rt", [cultureinfo]::InvariantCulture).LocalDateTime.ToString('yyyy-MM-dd HH:mm') } else { '' }
          '{0,-24} {1,-7} remaining={2,5}%  resets={3} {4}' -f $gname, $b.window, $rem, $reset, $(if ($b.disabled) { '(disabled)' } else { '' })
        }
      }
      '0% in a group -> pick a model from another group via -Model.'
    } catch { "agy /usage failed: $_" }
    try {
      $ids = @(& $exe models 2>$null | Where-Object { $_ -match "`t" } | ForEach-Object { ($_ -split "`t")[0].Trim() })
      "models: $($ids -join ', ')"
    } catch { "could not list agy models: $_" }
  }
  ''
}

if (Want opencode) {
  '=== opencode (FREE models only by default; the free set changes daily) ==='
  $exe = Resolve-AgentExe opencode
  if (-not $exe) { 'not installed -> pool unavailable' } else {
    try {
      $models = ((& $exe api model.list 2>$null) -join "`n" | ConvertFrom-Json).data
      $free = $models | Where-Object { $_.enabled -and $_.status -eq 'active' -and
                -not ($_.cost | Where-Object { $_.input -ne 0 -or $_.output -ne 0 }) } |
              ForEach-Object { "$($_.providerID)/$($_.id)" } | Sort-Object
      $free | Set-Content -LiteralPath (Join-Path $cacheDir 'opencode-free.txt') -Encoding utf8NoBOM
      "free models today ($(@($free).Count)): $($free -join ', ')"
      'Free usage is rate-limited (429 provider.free-limit) -> switch to another free model.'
    } catch { "opencode model.list failed: $_" }
  }
  ''
}

if (Want qoder) {
  '=== qoder (qodercli; Credits per plan; tiers auto / ultimate / performance / efficient) ==='
  $exe = Resolve-AgentExe qoder
  if (-not $exe) { 'not installed -> pool unavailable' } else {
    try {
      # Only non-identifying fields are printed (status also returns name/email).
      $s = ((& $exe status -o json 2>$null) -join "`n") | ConvertFrom-Json
      "logged_in=$($s.logged_in) user_type=$($s.user_type) version=$($s.version)"
    } catch { "qodercli status failed: $_ (run: qodercli login)" }
    $lm = @(& $exe --list-models 2>&1 | ForEach-Object { "$_" } | Where-Object { $_.Trim() })
    if ($lm -match 'no models available') { 'models: NONE for this account (no Credits/plan, or not signed in) -> pool unavailable' }
    else { 'models:'; $lm | ForEach-Object { "  $_" } }
    'Credits balance is not readable headless (/usage is interactive only): open qodercli and run /usage.'
  }
}
