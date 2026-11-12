#!/usr/bin/env node
// conductor-guard — PreToolUse hook that enforces the conductor hierarchy.
//
// Wired from agent frontmatter (agents/team-lead.md, agents/team-member.md), so it
// only runs while that subagent is active:
//   node "$HOME/.claude/hooks/conductor-guard.js" lead     # team-lead
//   node "$HOME/.claude/hooks/conductor-guard.js" member   # team-member
//
// lead   : Agent/Task may only spawn subagent_type "team-member".
//          Shell may start external agents ONLY through run-agent.ps1 (which makes
//          claude workers leaves); raw claude/codex/opencode/agy calls are blocked.
// member : no external agent CLIs at all, including run-agent.ps1.
//
// Exit 0 = allow, exit 2 = block (stderr is shown to the agent).
// Best effort: a shell command can always be obfuscated. This stops honest mistakes
// and the usual "let me just ask codex" move, not a determined adversary.

const role = (process.argv[2] || '').toLowerCase();

// command position: start, after ; & | ( ` $( newline, optional PowerShell "& ", optional path prefix
const AGENT_CLI =
  /(?:^|[;&|(`\n]|\$\()\s*(?:&\s*)?(?:["']?[^\s"'`;|&()]*[\\/])?(claude|codex|opencode(?:-cli)?|agy)(?:\.exe|\.cmd|\.ps1)?["']?(?=\s|$|[;|&)])/im;
const NPX_AGENT = /\b(?:npx|pnpm\s+dlx|bunx|yarn\s+dlx)\s+(?:-\S+\s+)*(?:@openai\/codex|opencode-ai|@anthropic-ai\/claude-code)\b/i;
const START_PROC = /\b(?:Start-Process|saps)\b[^\n;|]*\b(claude|codex|opencode(?:-cli)?|agy)(?:\.exe|\.cmd)?\b/i;
const RUN_AGENT = /run-agent\.ps1/i;

function block(msg) {
  process.stderr.write(`[conductor-guard:${role}] ${msg}\n`);
  process.exit(2);
}

let raw = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => (raw += c));
process.stdin.on('end', () => {
  let input;
  try { input = JSON.parse(raw || '{}'); } catch { process.exit(0); } // never break a session on bad input
  if (role !== 'lead' && role !== 'member') process.exit(0);

  const tool = input.tool_name || '';
  const ti = input.tool_input || {};

  // --- spawning subagents -------------------------------------------------
  if (tool === 'Agent' || tool === 'Task') {
    if (role === 'member') block('Team members are leaf workers and cannot spawn agents. Do the task yourself or report back.');
    const type = ti.subagent_type || '';
    if (type !== 'team-member') {
      block(`Team leads may only spawn subagent_type "team-member" (got "${type || 'none'}"). Only the conductor creates leads.`);
    }
    process.exit(0);
  }

  // --- shell commands -----------------------------------------------------
  if (tool === 'Bash' || tool === 'PowerShell') {
    const cmd = String(ti.command || '');
    const hitsCli = AGENT_CLI.test(cmd) || NPX_AGENT.test(cmd) || START_PROC.test(cmd);
    const hitsWrapper = RUN_AGENT.test(cmd);

    if (role === 'member' && (hitsCli || hitsWrapper)) {
      block('Team members may not launch other agent CLIs (claude, codex, opencode, agy, run-agent.ps1). Do the task yourself or report back.');
    }
    if (role === 'lead' && hitsCli && !hitsWrapper) {
      block('Start external workers only through run-agent.ps1 (it strips spawn tools from claude workers). Raw agent CLI calls are blocked for leads.');
    }
  }
  process.exit(0);
});
