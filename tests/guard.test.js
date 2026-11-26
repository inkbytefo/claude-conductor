// Run: node tests/guard.test.js   (no dependencies)
const { spawnSync } = require('child_process');
const path = require('path');
const GUARD = path.join(__dirname, '..', 'hooks', 'conductor-guard.js');
const { check } = require(GUARD);

const sh = (c) => ['Bash', { command: c }];
const ps = (c) => ['PowerShell', { command: c }];
const agent = (t) => ['Agent', { subagent_type: t, prompt: 'x' }];
const WRAP = '& "$HOME\\.claude\\skills\\external-agents\\scripts\\run-agent.ps1"';
const ALLOW = false, BLOCK = true;

const cases = [
  // ── members: never spawn ────────────────────────────────────────────────
  ['member', ...agent('team-member'), BLOCK],
  ['member', 'Task', { subagent_type: 'general-purpose' }, BLOCK],
  // ── members: never launch an agent CLI ──────────────────────────────────
  ['member', ...sh('claude -p "do it"'), BLOCK],
  ['member', ...sh('cd repo && codex exec -'), BLOCK],
  ['member', ...ps(`${WRAP} -Agent codex`), BLOCK],
  ['member', ...ps('& $env:LOCALAPPDATA\\agy\\bin\\agy.exe -p hi'), BLOCK],
  ['member', ...ps('& "C:\\Users\\me\\.qoder\\bin\\qodercli\\qodercli.exe" -p hi'), BLOCK],
  ['member', ...sh('qodercli -p "review this" --yolo'), BLOCK],
  ['member', ...sh('Get-Content -Raw t.md | opencode run -m x'), BLOCK],
  ['member', ...sh('npx @openai/codex exec hi'), BLOCK],
  ['member', ...ps('Start-Process codex.cmd -ArgumentList exec'), BLOCK],
  ['member', ...sh('echo $(claude -p hi)'), BLOCK],
  ['member', ...sh('echo "$(claude -p hi)"'), BLOCK],
  ['member', ...sh('pwsh -NoProfile -c "claude -p hi"'), BLOCK],
  ['member', ...sh("bash -lc 'codex exec -'"), BLOCK],
  ['member', ...ps('cmd /c agy -p hi'), BLOCK],
  ['member', ...sh('FOO=1 nohup claude -p hi'), BLOCK],
  ['member', ...ps('& { codex exec - }'), BLOCK],
  ['member', ...ps('powershell -enc ZQBjAGgAbwA='), BLOCK],
  ['member', ...sh('kilo run --auto "x"'), BLOCK],
  ['member', ...ps('cline --json "x"'), BLOCK],
  ['member', ...sh('npx @kilocode/cli run x'), BLOCK],
  ['member', ...sh('npx -y cline "x"'), BLOCK],
  ['lead', ...sh('kilo run x'), BLOCK],
  ['member', ...sh('grep -rn "kilo" src/; ls ~/.cline'), ALLOW],
  ['member', ...sh('npx cline-lint src'), ALLOW],
  // ── members: ordinary work must pass (no false positives) ───────────────
  ['member', ...sh('cat ~/.claude/skills/conductor/SKILL.md'), ALLOW],
  ['member', ...sh('grep -rn "codex" src/'), ALLOW],
  ['member', ...sh('git status --short && npm test'), ALLOW],
  ['member', ...sh('ls C:/Users/me/.codex/sessions'), ALLOW],
  ['member', ...sh('echo "ask claude later"'), ALLOW],
  ['member', ...sh('git commit -m "fix: codex wrapper; claude said ok"'), ALLOW],
  ['member', ...sh('which codex; Get-Command qodercli'), ALLOW],
  ['member', ...sh('cd claude-conductor && node tests/guard.test.js'), ALLOW],
  ['member', ...sh('./claude-conductor/install.ps1'), ALLOW],
  ['member', ...sh('bash -c "grep codex notes.txt"'), ALLOW],
  ['member', ...ps('pwsh -ExecutionPolicy Bypass -File build.ps1'), ALLOW],
  ['member', ...sh('npm run codex-lint'), ALLOW],
  ['member', 'Edit', { file_path: 'a.js' }, ALLOW],
  // ── leads: only team-member subagents ───────────────────────────────────
  ['lead', ...agent('team-member'), ALLOW],
  ['lead', ...agent('team-lead'), BLOCK],
  ['lead', ...agent('general-purpose'), BLOCK],
  ['lead', 'Agent', { prompt: 'no type' }, BLOCK],
  // ── leads: external workers only via the wrapper ────────────────────────
  ['lead', ...ps(`${WRAP} -Agent claude -Model haiku -Dir . -PromptFile b.md`), ALLOW],
  ['lead', ...ps(`${WRAP} -Agent codex -Dir . -Prompt "run the tests; codex must not spawn agents"`), ALLOW],
  ['lead', ...ps(`${WRAP} -Agent qoder -Dir . -Worktree ui -PromptFile b.md -ReportFile .conductor\\reports\\ui.md`), ALLOW],
  ['lead', ...ps('& "$HOME\\.claude\\skills\\external-agents\\scripts\\usage.ps1"'), ALLOW],
  ['lead', ...sh('claude -p --dangerously-skip-permissions "x"'), BLOCK],
  ['lead', ...sh('codex exec -C . -'), BLOCK],
  ['lead', ...ps(`echo run-agent.ps1; claude -p hi`), BLOCK],
  ['lead', ...sh('git diff --stat'), ALLOW],
  // ── unknown role never blocks ───────────────────────────────────────────
  ['', ...sh('claude -p x'), ALLOW],
];

let fail = 0;
for (const [role, tool, input, want] of cases) {
  const got = check(role, { tool_name: tool, tool_input: input }) !== null;
  if (got !== want) fail++;
  console.log(`${got === want ? 'ok  ' : 'FAIL'} [${role || '-'}] ${tool} ${JSON.stringify(input).slice(0, 100)} -> ${got ? 'block' : 'allow'}`);
}

// The real process contract: exit 2 + stderr on block, exit 0 otherwise, role from argv or agent_type.
const run = (args, payload) => spawnSync(process.execPath, [GUARD, ...args], { input: typeof payload === 'string' ? payload : JSON.stringify(payload) });
const proc = [
  ['argv role blocks', run(['member'], { tool_name: 'Bash', tool_input: { command: 'codex exec -' } }).status, 2],
  ['argv role allows', run(['member'], { tool_name: 'Bash', tool_input: { command: 'git status' } }).status, 0],
  ['agent_type role blocks', run([], { agent_type: 'team-member', tool_name: 'Bash', tool_input: { command: 'codex exec -' } }).status, 2],
  ['agent_type lead blocks other types', run([], { agent_type: 'team-lead', tool_name: 'Agent', tool_input: { subagent_type: 'Explore' } }).status, 2],
  ['no role allows', run([], { tool_name: 'Bash', tool_input: { command: 'codex exec -' } }).status, 0],
  ['garbage stdin allows', run(['member'], 'not json').status, 0],
];
for (const [name, got, want] of proc) {
  if (got !== want) fail++;
  console.log(`${got === want ? 'ok  ' : 'FAIL'} process: ${name} -> exit ${got} (want ${want})`);
}
const stderr = run(['member'], { tool_name: 'Bash', tool_input: { command: 'codex exec -' } }).stderr.toString();
if (!stderr.includes('[conductor-guard:member]')) { fail++; console.log('FAIL process: stderr carries the reason'); }

const total = cases.length + proc.length + 1;
console.log(fail ? `\n${fail} of ${total} failing` : `\nall ${total} passed`);
process.exit(fail ? 1 : 0);
