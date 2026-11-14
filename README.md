# claude-conductor

Turn your top-level **Claude Code** session into an orchestra conductor: it talks with you, keeps the big picture and
**never writes code itself** — it staffs teams of sub-agents, verifies their work and reports back.

Teams can mix providers: Claude subagents (opus / sonnet / haiku) plus external agent CLIs — **codex** (OpenAI),
**agy** (Antigravity / Gemini), **opencode** (free models) and **qodercli** (Qoder) — all driven headless through one
wrapper.

```
L0  Conductor (your session) ── talks to you, decides, verifies
 ├─ L1  Team lead (Claude subagent) ── plans one workstream, verifies it
 │    └─ L2  Team members (sonnet / haiku / codex / agy / opencode / qoder) ── do the work, spawn nobody
 └─ L2  Team members directly, for small tasks
```

## What's in the box

| Path | What |
|---|---|
| `skills/conductor/SKILL.md` | The conductor playbook: hierarchy, quota-aware staffing, briefs, isolation, failure handling, verification, safety |
| `skills/external-agents/SKILL.md` | How to use the external CLIs as sub-agents |
| `skills/external-agents/scripts/run-agent.ps1` | One wrapper for all five CLIs: timeout, safe prompt passing, parsed final answer, quota detection, exit codes, `-Worktree` isolation, `-ReportFile`, `-DryRun` |
| `skills/external-agents/scripts/usage.ps1` | Quota and **live model list** per installed CLI, without spending quota |
| `agents/team-lead.md`, `agents/team-member.md` | The two subagent roles |
| `hooks/conductor-guard.js` | PreToolUse hook, wired from the agent frontmatter, that **enforces** the hierarchy |
| `tests/` | `guard.test.js` (hook, 52 cases) · `wrapper.test.ps1` (command lines, dry run) · `e2e.ps1` (live smoke test, spends a little quota) |

## How the rules are held

Prompts alone are not enough — subagents can nest, and a "leaf" with a shell can simply run `claude -p`.

| Rule | Held by |
|---|---|
| Members spawn nothing and start no agent CLI | Spawn tools removed **and** the hook blocks `claude` / `codex` / `agy` / `opencode` / `qodercli` / `run-agent.ps1` in their shell — also behind `pwsh -c`, `bash -lc`, `Start-Process`, `npx`, `$(…)` |
| Leads spawn only `team-member` | Hook rejects every other `subagent_type` (a frontmatter `Agent(type)` list is ignored for subagents, so the hook does it) |
| Leads reach external CLIs only through the wrapper | Hook blocks raw CLI calls |
| Wrapper-started workers are leaves | Spawn tools removed for **claude** and **opencode**. **codex**, **agy**, **qoder**: prompt rule only — the wrapper appends it to every prompt and flags codex spawns as `LEAF-VIOLATION` |
| Parallel writers never share a working tree | `isolation: "worktree"` for Claude members, `run-agent.ps1 -Worktree <task>` for external CLIs |

Each "removed" above was tested by asking the agent to really spawn a sub-agent. The same test showed that codex
(`--disable multi_agent`, `agents.max_depth=0`) and agy (`permissions.deny`) cannot currently be stopped by flags.
The hook is best effort against deliberate shell obfuscation: it stops honest mistakes; you still review diffs.

## Requirements

- Claude Code with subagents (workflows recommended), **Node.js** (hook), **PowerShell 7** (`pwsh`), git.
- Any of `codex`, `agy`, `opencode`, `qodercli` — all optional. Missing ones are reported as unavailable and skipped.
- Developed and live-tested on Windows. The scripts avoid Windows-only calls and find the CLIs on PATH elsewhere
  (CI runs the dry-run tests on Linux), but live runs on macOS/Linux are untested. Override any executable with
  `CONDUCTOR_<AGENT>_EXE`.

## Install

```powershell
git clone https://github.com/inkbytefo/claude-conductor
cd claude-conductor
pwsh -File install.ps1            # copies into ~/.claude, backs up anything it replaces
node tests/guard.test.js          # optional: hook tests
pwsh -File tests/wrapper.test.ps1 # optional: wrapper tests (starts no agent)
```

Then start Claude Code — ideally in bypass mode, since every agent runs unattended:

```
claude --dangerously-skip-permissions
> /conductor
```

Check what your machine can staff from: `& "$HOME\.claude\skills\external-agents\scripts\usage.ps1"`.

## Customize it for your setup

The skill routing in `skills/conductor/SKILL.md` (section 3b) is the author's own setup, not a requirement:

- **Skills table** - it names skills from the author's library (Godot, Unreal, game design, review). Replace the rows
  with the skills *you* have installed in `~/.agents/skills` / `~/.claude/skills` and the kind of work you do.
  Skills that are not installed are skipped silently, so nothing breaks if you leave it as is - but you also get no
  benefit from it.
- **Code graph** - section 3b assumes [graphify](https://github.com/Graphify-Labs/graphify) for large repos. If you do
  not use it, delete the graphify parts (setup step 5, the `ORIENT` brief line, section 3b's first half and the
  graphify check in section 5) or swap in your own code-search tool.
- **Agent pool** - `run-agent.ps1` supports codex, agy, opencode and qodercli; missing CLIs are skipped. Override
  executables with `CONDUCTOR_<AGENT>_EXE`.

Re-running `install.ps1` overwrites `~/.claude/skills/conductor` (with a backup), so keep your customized copy in
your own fork.

## Safety

Bypass mode means agents run any command without asking. The conductor is instructed to checkpoint git before teams
write, isolate parallel writers in worktrees, review every diff before reporting success, keep secrets out of prompts
(external CLIs send them to other providers) and ask you before pushing, deleting branches or publishing.
Read `skills/conductor/SKILL.md` §6 and `skills/external-agents/SKILL.md` §5 before you rely on it.

## License

MIT
