# claude-conductor

Turn your top-level **Claude Code** session into an orchestra conductor: it talks with you, keeps the big picture and
**never writes code itself** — it staffs teams of sub-agents, verifies their work and reports back.

Teams can mix providers: Claude subagents (opus / sonnet / haiku) plus external agent CLIs —
**codex** (OpenAI), **agy** (Antigravity / Gemini) and **opencode** (free models) — driven headless through one wrapper.

```
L0  Conductor (your session) ── talks to you, decides, verifies
 ├─ L1  Team lead (opus, or an external CLI) ── plans one workstream, verifies it
 │    └─ L2  Team members (sonnet / haiku / codex / agy / opencode) ── do the work, spawn nobody
 └─ L2  Team members directly, for small tasks
```

## What's in the box

| Path | What |
|---|---|
| `skills/conductor/SKILL.md` | The conductor playbook: hierarchy, staffing by quota, briefs, isolation, failure handling, verification, safety |
| `skills/external-agents/` | Skill + `run-agent.ps1` wrapper (timeout, safe prompt passing, JSON parsing, quota hints, free-model guard, `-Worktree` isolation) and `usage.ps1` quota report |
| `agents/team-lead.md` | Lead subagent — may spawn only `team-member`s |
| `agents/team-member.md` | Leaf subagent — Agent/Task/Workflow tools removed |
| `hooks/conductor-guard.js` | PreToolUse hook wired from the agent frontmatter that **enforces** the hierarchy |
| `tests/guard.test.js` | 26 cases for the hook (`node tests/guard.test.js`) |

## How the rules are enforced

Prompts alone are not enough — subagents can nest, and a "leaf" with a shell can just run `claude -p`. So:

| Rule | Claude subagents | External CLIs |
|---|---|---|
| Members spawn nothing | **hard** — spawn tools removed + hook blocks `claude`/`codex`/`agy`/`opencode`/`run-agent.ps1` in Bash/PowerShell | soft (prompt) |
| Leads spawn only `team-member` | **hard** — hook rejects any other `subagent_type` (frontmatter `Agent(type)` lists are ignored for subagents) | soft (prompt) |
| Leads start external workers only via the wrapper | **hard** — hook blocks raw CLI calls | n/a |
| Parallel writers never share a working tree | `isolation: "worktree"` | `run-agent.ps1 -Worktree <task>` |

The hook is best effort against deliberate shell obfuscation; it stops honest mistakes.

## Requirements

- Claude Code with subagents (workflows recommended), **Node.js** (for the hook), **PowerShell 7** (`pwsh`), git.
- Optional, use whichever you have: `codex`, `agy`, `opencode` desktop CLI.
- The wrapper scripts are **Windows-first** (default install paths under `%APPDATA%` / `%LOCALAPPDATA%`).
  The skill, agents and hook are cross-platform; on macOS/Linux adjust the executable paths in `run-agent.ps1`.

## Install

```powershell
git clone https://github.com/inkbytefo/claude-conductor
cd claude-conductor
pwsh -File install.ps1        # copies into ~/.claude, backs up anything it replaces
node tests/guard.test.js      # optional: check the hook
```

Then start Claude Code — ideally in bypass mode, since every agent runs unattended:

```
claude --dangerously-skip-permissions
> /conductor
```

## Safety

Bypass mode means agents run any command without asking. The conductor is instructed to checkpoint git before teams
write, isolate parallel writers in worktrees, review every diff before reporting success, keep secrets out of prompts
(external CLIs send them to other providers) and ask you before pushing, deleting branches or publishing.
Read `skills/conductor/SKILL.md` §6 and `skills/external-agents/SKILL.md` §6 before you rely on it.

Model names and quota notes in `skills/external-agents/SKILL.md` are a dated snapshot of one setup — run `usage.ps1`
for yours.

## License

MIT
