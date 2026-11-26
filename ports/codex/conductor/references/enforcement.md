# Enforcement and activation

The installer registers user hooks, but registration is not proof of runtime activation.
Codex requires review/trust of new hook definitions in /hooks or Settings > Hooks. This installer never edits trust records.
AGY exposes loaded hooks through /hooks. Inspect this in a new conversation after installation.
The hook is inert in ordinary sessions: it limits only external processes carrying CONDUCTOR_ROLE=member|lead.
Do not set that variable globally or in the user profile. The wrapper sets it only on its child process.
For external members the hook blocks covered spawn tools and recognizable agent CLI shell commands.
Native roles use their agent instructions/tool list; neither this hook nor a skill is an OS security boundary.
Codex native SubagentStart adds role guidance, but PreToolUse lacks a stable native-role identity field.
AGY native members omit spawn tools in their allowlist; native shell delegation remains instruction-based.
Generic programmatic exec/MCP tools and interactive stdin may fall outside coverage. Do not advertise complete enforcement.
Kilo, Cline and claude -Provider runs do not rely on these hooks. See external-agents/references/runtime.md for their limits.
Self-review of diffs, worktree isolation and the host's sandbox remain required.
Source docs checked 2026-11-17:
- https://developers.openai.com/codex/hooks
- https://developers.openai.com/codex/multi-agent
- https://antigravity.google/docs/hooks
- https://antigravity.google/docs/subagents/