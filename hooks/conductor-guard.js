#!/usr/bin/env node
// conductor-guard — PreToolUse hook that enforces the conductor hierarchy.
//
// Wired from agent frontmatter (agents/team-lead.md, agents/team-member.md), so it only
// runs while that subagent is active:
//   node "$HOME/.claude/hooks/conductor-guard.js" lead     # team-lead
//   node "$HOME/.claude/hooks/conductor-guard.js" member   # team-member
// Without an argument the role is taken from the hook input's agent_type.
//
// lead   : Agent/Task may only spawn subagent_type "team-member".
//          External agents only through run-agent.ps1 (it strips their spawn tools);
//          raw claude / codex / opencode / agy / qodercli / kilo / cline calls are blocked.
// member : spawns nothing and launches no agent CLI at all, run-agent.ps1 included.
//
// Exit 0 = allow, exit 2 = block (stderr is shown to the agent).
// Best effort: a shell command can always be obfuscated. This stops honest mistakes and the
// usual "let me just ask codex" move, not a determined adversary.

const NAMES = 'claude|codex|opencode(?:-cli)?|agy|qodercli|qoder|kilo|cline';
// An agent CLI token: optional quote, optional path, name, optional extension, then end of token.
const CLI = `["']?(?:[^\\s"'\`;|&()]*[\\\\/])?(?:${NAMES})(?:\\.exe|\\.cmd|\\.bat|\\.ps1)?["']?(?=\\s|$|[;|&)}])`;
// Words that may sit between a command boundary and the real command.
const PREFIX = `(?:(?:nohup|time|sudo|command|exec|env|call|start)\\s+|\\w+=\\S*\\s+)*`;

// 1. at a command position: start, after ; & | ( { ` newline or $( , optionally behind PowerShell's "& "
const AT_COMMAND = new RegExp(`(?:^|[;&|({\`\\n]|\\$\\()\\s*(?:&\\s*)?${PREFIX}${CLI}`, 'im');
// 2. handed to another shell: pwsh -c "codex …", bash -lc 'claude …', cmd /c agy …
const VIA_SHELL = new RegExp(
  `\\b(?:pwsh|powershell|bash|sh|zsh|cmd|wsl)(?:\\.exe)?\\b[^\\n;|]*?\\s(?:-c|-lc|-Command|-File|\\/c|\\/k|--)\\s+["']?\\s*(?:&\\s*)?${PREFIX}${CLI}`, 'i');
// 3. launchers
const START_PROCESS = new RegExp(`\\b(?:Start-Process|saps|Start-Job|Invoke-Expression|iex)\\b[^\\n;|]*?(?:${NAMES})(?:\\.exe|\\.cmd)?\\b`, 'i');
const NPX = /\b(?:npx|pnpm\s+dlx|bunx|yarn\s+dlx)\s+(?:-\S+\s+)*(?:@openai\/codex|opencode-ai|@anthropic-ai\/claude-code|@qoder-ai\/qodercli|@kilocode\/cli|cline|kilo)(?![\w-])/i;
// 4. commands this hook cannot read
const ENCODED = /\b(?:pwsh|powershell)(?:\.exe)?\b[^\n;|]*\s-e(?:nc|ncodedcommand)?\s/i;
const WRAPPER = /run-agent\.ps1/i;

// Quoted text with whitespace is data (a prompt, a commit message), not a command: blank it so
// `git commit -m "ask codex; claude said no"` passes. Quoted single tokens (paths) are kept.
function stripQuotedText(cmd) {
  return cmd.replace(/"([^"\n]*)"|'([^'\n]*)'/g, (m, d, s) => (/\s/.test(d ?? s) ? '""' : m));
}

function launchesAgentCli(cmd) {
  return AT_COMMAND.test(stripQuotedText(cmd)) || VIA_SHELL.test(cmd) || START_PROCESS.test(cmd) || NPX.test(cmd)
    || /\$\(\s*(?:claude|codex|opencode|agy|qodercli|qoder|kilo|cline)\b/i.test(cmd);   // "$(claude -p …)" inside a string
}

/** @returns {string|null} reason to block, or null to allow */
function check(role, input) {
  const tool = (input && input.tool_name) || '';
  const ti = (input && input.tool_input) || {};
  if (role !== 'lead' && role !== 'member') return null;

  if (tool === 'Agent' || tool === 'Task') {
    if (role === 'member') return 'Team members are leaf workers and cannot spawn agents. Do the task yourself or report back.';
    const type = ti.subagent_type || '';
    if (type !== 'team-member') {
      return `Team leads may only spawn subagent_type "team-member" (got "${type || 'none'}"). Only the conductor creates leads.`;
    }
    return null;
  }

  if (tool === 'Bash' || tool === 'PowerShell') {
    const cmd = String(ti.command || '');
    if (ENCODED.test(cmd)) return 'Encoded PowerShell commands cannot be checked and are blocked for team agents. Pass the command in plain text.';
    const cli = launchesAgentCli(cmd);
    if (role === 'member' && (cli || WRAPPER.test(cmd))) {
      return 'Team members may not launch other agent CLIs (claude, codex, opencode, agy, qodercli, kilo, cline, run-agent.ps1). Do the task yourself or report back.';
    }
    if (role === 'lead' && cli) {
      return 'Start external workers only through run-agent.ps1 (it strips their spawn tools). Raw agent CLI calls are blocked for leads.';
    }
  }
  return null;
}

function roleFrom(argv, input) {
  const r = (argv[2] || '').toLowerCase();
  if (r) return r;
  return { 'team-lead': 'lead', 'team-member': 'member' }[(input && input.agent_type) || ''] || '';
}

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => (raw += c));
  process.stdin.on('end', () => {
    let input;
    try { input = JSON.parse(raw || '{}'); } catch { process.exit(0); } // never break a session on bad input
    const role = roleFrom(process.argv, input);
    const reason = check(role, input);
    if (reason) { process.stderr.write(`[conductor-guard:${role}] ${reason}\n`); process.exit(2); }
    process.exit(0);
  });
}

module.exports = { check, roleFrom, launchesAgentCli };
