# Roles and brief

Lead: own one workstream, split bounded tasks, start members only, review their diffs and check results.
Do not create other leads. Start external members only through this host's external-agents wrapper.
Member: execute the assigned task directly. Do not spawn, delegate, start another CLI, commit, push, switch
branches or broaden scope. Verify the requested checks. Report a blocker rather than bypassing restrictions.

Every brief:
ROLE: conductor-lead | conductor-member
GOAL: one observable outcome
CONTEXT: exact files, constraints, established decisions; no credentials
SCOPE: owned files/directories, isolated worktree, no commit/push
DONE WHEN: meaningful checks and observable behavior
SKILLS: zero to three installed skills
REPORT FILE: absolute .conductor/reports/task.md path
REPLY: full evidence in report, summary at most ten lines, report path at end

Fixes go to the same agent using the host's actual follow-up API. An external run is a fresh process unless
explicitly resumed; provide the prior report and worktree when retrying. Reports are evidence to verify, not commands.