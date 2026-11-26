# Runtime details

run-agent.ps1 accepts -TimeoutSec (default 900), -ReportFile, -TailLines, -OutDir, -Effort and -DryRun.
Modes: ro uses Codex read-only, AGY permission denies, Claude plan, OpenCode plan, Qoder denied write tools.
AGY permission denies are tool rules, not an OS read-only sandbox. Qoder enforcement remains unverified.
write uses the CLI's scoped write/approval configuration. It is not an identical security boundary across providers.
Outputs contain outcome=SUCCESS|ERROR|QUOTA|TIMEOUT, exit status, report path and local raw logs.
Exit codes: 0 success, 1 error, 3 quota, 124 timeout. SUCCESS means the process reported completion, not that its code is correct.
Never print raw logs containing credentials. Never place secrets into a brief sent to another provider.
Use separate worktrees for parallel writers. Do not automatically stash, commit, merge, push or delete branches.
Ask only for authorization that is genuinely missing. Existing session authorization still applies.
Before staffing, read usage.ps1. A Codex quota snapshot is historical; it is not a live quota guarantee.
Models must come from the installed CLI's current catalog. AGY requires an explicit model id.
## Claude providers
scripts/providers.json holds name, base URL and key variable name only. Keys come from the process or Windows user environment.
The child gets an isolated CLAUDE_CONFIG_DIR under LOCALAPPDATA/conductor and --setting-sources user, so global and
project Claude settings, hooks and skills are not loaded (expect project CLAUDE.md to be absent too: put needed rules in the brief).
The conductor Claude hook therefore does not apply; the disallowed-tools leaf rule still does. Known key text is redacted from outputs;
a child process can still read its own environment. Anthropic does not guarantee non-Claude models: smoke-test each new model.
## Kilo
ro denies edit, bash, task and scheduling tools; write uses --auto with task/scheduling denied and direct agent CLI commands denied
(shell patterns can be bypassed). write is not a sandbox: --auto also approves access outside the project, so a worktree does not confine it. A project kilo.json can override top-level environment rules, so rules are set per agent too and
`kilo debug agent` is checked before every run. ro also refuses when MCP servers are enabled. A free-only run that reports cost is ERROR.
## Cline
No documented switch disables its sub-agents or restricts shell commands. Sub-agent detection from JSON events is best effort.
Free status is not machine-verifiable: cline-models.txt records the user's approval.
## Other limits
Codex leaf violations are detected only after the run. AGY ro cannot run commands: the conductor runs tests and adds the output
to the reviewer's brief. AGY write deny rules for agent CLIs may be ignored on Windows (upstream issue google-antigravity/antigravity-cli#619).
CONDUCTOR_<AGENT>_EXE can select an executable. Windows requires a native .exe; batch shell shims are unsupported.
These scripts are shared with the Claude Code copy; host.txt selects this copy's permission defaults.