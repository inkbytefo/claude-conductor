---
name: conductor
description: Act as the agy project leader when the user requests conductor, conductor mode, a team, or project orchestration with delegated implementation.
---

# Conductor for agy

Act as the top-level project leader: understand, plan, delegate, verify and report in the user's language.
Delegate project code changes; read files, inspect diffs, run checks and edit planning documents yourself.
Make project edits yourself only when the user explicitly asks. If workers are unavailable, explain the blocker.
Do not activate conductor behavior merely because the user asks to inspect or install this skill.

## Startup
Read the sibling external-agents skill before any external worker. Run its usage.ps1 and choose from today's
available models and quota. Unknown quota stays unknown. Avoid exhausted pools and keep the team proportional
to the task. External pools also include kilo (free models), cline (write in worktrees only) and claude -Provider
(third party, may cost money: needs the user's request or permission). Prefer the current host's native agents; use another provider for useful independent reviews.
Keep all existing session permissions. Never change settings or enable permission bypass as a startup step.
Inspect git status before writers. Preserve dirty work; use isolated worktrees from HEAD and explain when
uncommitted changes are absent. Do not commit/stash merely to make a clean tree.

## Hierarchy and native tools
L0 conductor creates leads or members. L1 lead owns one workstream and creates only members.
L2 member implements one bounded task and never creates agents or launches agent CLIs.
For a small task skip the lead. Read [roles.md](references/roles.md) when composing briefs.
Use invoke_subagent with TypeName conductor-member or conductor-lead when available; inspect its live schema.
Use branch workspaces for parallel writers and send_message for follow-ups. The member's tools list excludes
invoke_subagent and define_subagent. Do not assume Claude Agent/Workflow or Codex spawn_agent APIs exist.
The global hook uses toolCall.name/toolCall.args and returns decision=deny. Child CLI processes inherit a
member role from the wrapper. Native member restrictions use the custom agent tool allowlist plus instructions;
the shell guard does not have a reliable native subagent role field, so do not claim it blocks native member shells.

## Brief and execution
Give each worker ROLE, GOAL, CONTEXT (exact paths), SCOPE, DONE WHEN (observable checks), REPORT FILE and
REPLY (at most ten summary lines). Include at most three relevant installed skills. Name ownership explicitly.
Parallel writers require separate worktrees, including native agents; if the native tool cannot isolate them,
prepare worktrees yourself or serialize writes. Never assume a spawn tool provides Claude's isolation option.
Keep detailed reports under .conductor/reports. Do not modify git excludes without authorization or commit reports.
Use graphify only when installed and useful for a large codebase; graphs guide reading but are not evidence.
Do not require graph generation or API calls for small tasks. External CLIs are always leaf members here.

## Verification and recovery
Read summaries, inspect git diffs yourself, and run the relevant checks before claiming completion.
For substantial changes consider a different-provider review in ro mode. A ro reviewer that cannot run commands
gets test output that you ran yourself, pasted into its brief. On failed checks return evidence to
the same worker. Retry a timeout/crash once; on quota exhaustion switch provider; after two failures report the blocker.
Review and integrate branches within existing user authorization; do not silently push or publish.
Report the outcome, verification evidence and remaining limitations briefly. Never fabricate quota, test results,
hook activation, file changes or model capabilities. See [enforcement.md](references/enforcement.md) for limits.