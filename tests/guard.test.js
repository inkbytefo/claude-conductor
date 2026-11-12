// Run: node tests/guard.test.js   (no dependencies)
const { spawnSync } = require('child_process');
const path = require('path');
const GUARD = path.join(__dirname, '..', 'hooks', 'conductor-guard.js');

const run = (role, tool, tool_input) =>
  spawnSync(process.execPath, [GUARD, role], { input: JSON.stringify({ tool_name: tool, tool_input }) }).status;

const sh = (c) => ['Bash', { command: c }];
const ps = (c) => ['PowerShell', { command: c }];
const agent = (t) => ['Agent', { subagent_type: t, prompt: 'x' }];
const ALLOW = 0, BLOCK = 2;

const cases = [
  // members: never spawn, never launch agent CLIs
  ['member', ...agent('team-member'), BLOCK],
  ['member', 'Task', { subagent_type: 'general-purpose' }, BLOCK],
  ['member', ...sh('claude -p "do it"'), BLOCK],
  ['member', ...sh('cd repo && codex exec -'), BLOCK],
  ['member', ...ps('& "$HOME\\.claude\\skills\\external-agents\\scripts\\run-agent.ps1" -Agent codex'), BLOCK],
  ['member', ...ps('& $env:LOCALAPPDATA\\agy\\bin\\agy.exe -p hi'), BLOCK],
  ['member', ...sh('Get-Content -Raw t.md | opencode run -m x'), BLOCK],
  ['member', ...sh('npx @openai/codex exec hi'), BLOCK],
  ['member', ...ps('Start-Process codex.cmd -ArgumentList exec'), BLOCK],
  ['member', ...sh('echo $(claude -p hi)'), BLOCK],
  // members: ordinary work must pass (no false positives)
  ['member', ...sh('cat ~/.claude/skills/conductor/SKILL.md'), ALLOW],
  ['member', ...sh('grep -rn "codex" src/'), ALLOW],
  ['member', ...sh('git status --short && npm test'), ALLOW],
  ['member', ...sh('ls C:/Users/me/.codex/sessions'), ALLOW],
  ['member', ...sh('echo "ask claude later"'), ALLOW],
  ['member', 'Edit', { file_path: 'a.js' }, ALLOW],
  // leads: only team-member subagents
  ['lead', ...agent('team-member'), ALLOW],
  ['lead', ...agent('team-lead'), BLOCK],
  ['lead', ...agent('general-purpose'), BLOCK],
  ['lead', 'Agent', { prompt: 'no type' }, BLOCK],
  // leads: external workers only via the wrapper
  ['lead', ...ps('& "$HOME\\.claude\\skills\\external-agents\\scripts\\run-agent.ps1" -Agent claude -Model haiku -Dir . -PromptFile b.md'), ALLOW],
  ['lead', ...sh('claude -p --dangerously-skip-permissions "x"'), BLOCK],
  ['lead', ...sh('codex exec -C . -'), BLOCK],
  ['lead', ...sh('git diff --stat'), ALLOW],
  // unknown role / garbage input never blocks
  ['', ...sh('claude -p x'), ALLOW],
];

let fail = 0;
for (const [role, tool, input, want] of cases) {
  const got = run(role, tool, input);
  const ok = got === want;
  if (!ok) fail++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} [${role || '-'}] ${tool} ${JSON.stringify(input).slice(0, 90)} -> ${got} (want ${want})`);
}
const garbage = spawnSync(process.execPath, [GUARD, 'member'], { input: 'not json' }).status;
console.log(`${garbage === 0 ? 'ok  ' : 'FAIL'} garbage stdin -> ${garbage} (want 0)`); if (garbage !== 0) fail++;
console.log(fail ? `\n${fail} failing` : `\nall ${cases.length + 1} passed`);
process.exit(fail ? 1 : 0);
