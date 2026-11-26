---
name: external-agents
description: Delegate bounded tasks to installed agent CLIs, inspect quota and live models, or request cross-provider reviews from codex.
---

# External agents for codex

Use this host's independent scripts directory beside this file. Never call scripts from .claude.
Read [runtime.md](references/runtime.md) before the first worker.
Run scripts with PowerShell 7. Use usage.ps1 before selecting a provider/model; report missing or stale quota as unknown.
Call run-agent.ps1 with -Agent codex|agy|claude|opencode|qoder|kilo|cline, -Dir, -PromptFile, -Model, and -Mode write|ro.
Use -Worktree <task> for every concurrent writer; it starts from HEAD, not uncommitted files.
Use -ReportFile <repo>/.conductor/reports/<task>.md for concise summaries.
Use -DryRun to inspect command generation without launching a model or creating a worktree.
The default mode is write. Full permission bypass requires explicit user authorization and -Mode full -AllowBypass.
Do not supply permission/sandbox overrides through ExtraArgs. Respect the parent session's permission restrictions;
never start a less-restricted external process to get around an access denial.
Use at most one retry for timeout/crash; never retry an exhausted quota pool. Verify the diff and checks yourself.
The wrapper appends a leaf rule, removes spawn tools for Claude/OpenCode, and passes CONDUCTOR_ROLE=member.
Codex/AGY hook enforcement additionally requires that their hooks are installed and active. Do not claim that
prompt instructions, shell regexes, or hook coverage constitute a complete sandbox.
opencode and kilo are restricted to their live free-model lists unless the user authorizes paid use.
kilo: default model kilo/kilo-auto/free. Every run first checks the effective tool list and refuses if a forbidden tool is enabled.
cline: write mode with -Worktree and -Model only; no ro. It auto-approves every tool and is not a hard leaf.
Prefer other agents for sensitive or tightly scoped work. A cline model must be listed in scripts/cline-models.txt;
add a line only after the user approves that free model.
claude -Provider openrouter|deepseek|zai -Model <id> [-FastModel <id>] routes the Claude CLI to a third party.
It may cost money: use it only when the user asked for or allowed that provider. Never put API keys in chat, briefs or files.
Free pools may log or train on prompts: never send them secrets or confidential code.