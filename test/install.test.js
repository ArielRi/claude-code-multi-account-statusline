'use strict';
// Runs the real installer against a throwaway home. bash on macOS/Linux,
// PowerShell on Windows; CCS_TEST_SHELL picks another one (pwsh, powershell).
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const test = require('node:test');
const { ROOT, tempHome, put, readJson, run } = require('./helpers');

const SHELL = process.env.CCS_TEST_SHELL || (process.platform === 'win32' ? 'powershell' : 'bash');
const isBash = SHELL === 'bash';

function setup(t) {
  const home = tempHome(t);
  put(path.join(home, 'Library', 'Fonts', 'TestNerdFont.ttf'), ''); // no font download on macOS
  const rc = isBash ? path.join(home, '.bashrc') : path.join(home, 'Documents', 'PowerShell', 'profile.ps1');
  const env = isBash ? { HOME: home, SHELL: '/bin/bash' } : { CCS_HOME: home };
  return {
    home,
    rc,
    at: (...p) => path.join(home, ...p),
    rcText: () => fs.readFileSync(rc, 'utf8'),
    // flags: { Accounts: 'a,b', Yes: true } becomes --accounts a,b --yes or -Accounts a,b -Yes
    install(answers, flags = {}) {
      const extra = Object.entries(flags).flatMap(([k, v]) => [isBash ? `--${k.toLowerCase()}` : `-${k}`, ...(v === true ? [] : [v])]);
      const args = isBash
        ? [path.join(ROOT, 'ccstatusline-install.sh'), ...extra]
        : ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(ROOT, 'ccstatusline-install.ps1'), ...extra];
      return run(SHELL, args, { input: answers.map(a => `${a}\n`).join(''), env });
    },
  };
}

function assertRcParses(h) {
  const r = isBash
    ? run('bash', ['-n', h.rc])
    : run(SHELL, ['-NoProfile', '-Command', `$ErrorActionPreference='Stop'; [void][scriptblock]::Create([IO.File]::ReadAllText('${h.rc}'))`]);
  assert.equal(r.code, 0, r.err);
}

const count = (text, re) => (text.match(re) || []).length;
const ALIAS = isBash ? /^claude-work\(\)/gm : /^function claude-work /gm;

test('install, repair and uninstall two accounts', t => {
  const h = setup(t);
  const original = '# my own line: años\n';
  put(h.rc, original);

  let r = h.install(['2', 'work', 'personal']);
  assert.equal(r.code, 0, r.out + r.err);
  assertRcParses(h);
  assert.equal(count(h.rcText(), ALIAS), 1);
  assert.match(readJson(h.at('.claude-work', 'settings.json')).statusLine.command, /ccstatusline@\d/);
  assert.ok(fs.existsSync(h.at('.config', 'ccstatusline', 'ccs.js')));
  const layout = readJson(h.at('.config', 'ccstatusline', 'settings.json'));
  assert.match(layout.lines[0][2].commandPath, /^node ".*ccs\.js"$/);
  assert.ok(fs.existsSync(h.at('.claude-work', 'CLAUDE.md')));

  r = h.install(['1']);
  assert.equal(r.code, 0, r.out + r.err);
  assert.equal(count(h.rcText(), ALIAS), 1, 'repair does not duplicate aliases');

  r = h.install(['y'], { Uninstall: true });
  assert.equal(r.code, 0, r.out + r.err);
  assert.equal(count(h.rcText(), ALIAS), 0);
  assert.doesNotMatch(h.rcText(), /claude-accounts/);
  assert.match(h.rcText(), /my own line: años/);
  assert.equal(readJson(h.at('.claude-work', 'settings.json')).statusLine, undefined);
  assert.ok(!fs.existsSync(h.at('.config', 'ccstatusline')));
  assert.ok(!fs.existsSync(h.at('.claude-work', 'CLAUDE.md')));
});

const wired = (h, name) => /ccstatusline/.test(JSON.stringify(readJson(h.at(`.claude-${name}`, 'settings.json')).statusLine ?? ''));

test('accounts can be added and removed without questions', t => {
  const h = setup(t);
  let r = h.install([], { Accounts: 'work,personal' });
  assert.equal(r.code, 0, r.out + r.err);
  r = h.install([], { Accounts: 'extra,work' });
  assert.equal(r.code, 0, r.out + r.err);
  assertRcParses(h);
  assert.equal(count(h.rcText(), ALIAS), 1);
  assert.equal(count(h.rcText(), isBash ? /^claude-accounts\(\)/gm : /^function claude-accounts /gm), 1);
  for (const name of ['work', 'personal', 'extra']) assert.ok(wired(h, name), name);

  r = h.install([], { Remove: 'work,nope', Yes: true });
  assert.equal(r.code, 1);
  assert.ok(wired(h, 'work'), 'an unknown name changes nothing');

  r = h.install([], { Remove: 'work', Yes: true });
  assert.equal(r.code, 0, r.out + r.err);
  assert.equal(count(h.rcText(), ALIAS), 0);
  assert.ok(!wired(h, 'work') && wired(h, 'personal') && wired(h, 'extra'));
});

test('a removed account stays out even if its own function is in the rc', { skip: !isBash && 'bash only' }, t => {
  const h = setup(t);
  const own = 'claude-work() {\n  ANTHROPIC_BASE_URL=http://localhost CLAUDE_CONFIG_DIR="$HOME/.claude-work" claude "$@"\n}\n';
  put(h.rc, own);
  assert.equal(h.install([], { Accounts: 'work,personal' }).code, 0);
  assert.ok(wired(h, 'work'));
  assert.equal(h.install([], { Remove: 'work', Yes: true }).code, 0);
  const r = h.install(['1']);
  assert.equal(r.code, 0, r.out + r.err);
  assert.doesNotMatch(r.out, /Active account: 'work'/);
  assert.ok(!wired(h, 'work') && wired(h, 'personal'));
  assert.ok(h.rcText().startsWith(own));
});

test('the menu adds and removes an account', t => {
  const h = setup(t);
  assert.equal(h.install([], { Accounts: 'personal' }).code, 0);
  let r = h.install(['4', 'work']);
  assert.equal(r.code, 0, r.out + r.err);
  assert.ok(wired(h, 'work') && wired(h, 'personal'));
  r = h.install(['5', 'work', 'y']);
  assert.equal(r.code, 0, r.out + r.err);
  assert.ok(!wired(h, 'work') && wired(h, 'personal'));
});

test('bad names and option mixes stop before any change', t => {
  const h = setup(t);
  for (const flags of [{ Accounts: 'a b/c' }, { Accounts: 'accounts' }, { Accounts: 'a', Remove: 'b' }, { Yes: true }]) {
    assert.equal(h.install([], flags).code, 2, JSON.stringify(flags));
  }
  assert.ok(!fs.existsSync(h.at('.config', 'ccstatusline')));
});

test('claude-accounts runs from a shell', t => {
  const h = setup(t);
  assert.equal(h.install([], { Accounts: 'work' }).code, 0);
  const env = { HOME: h.home, USERPROFILE: h.home };
  const r = isBash
    ? run('bash', ['-c', '. "$HOME/.bashrc" && claude-accounts --json'], { env })
    : run(SHELL, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', `. '${h.rc}'; claude-accounts --json`], { env });
  assert.ok(Array.isArray(JSON.parse(r.out).accounts), r.out + r.err);
});

test('single session uses ~/.claude and adds no alias', t => {
  const h = setup(t);
  assert.equal(h.install(['1']).code, 0);
  assert.match(readJson(h.at('.claude', 'settings.json')).statusLine.command, /ccstatusline/);
  if (fs.existsSync(h.rc)) assert.doesNotMatch(h.rcText(), /claude-/);
});

test('repair leaves folders that are not accounts alone', t => {
  const h = setup(t);
  assert.equal(h.install(['2', 'work', 'personal']).code, 0);
  put(h.at('.claude-old backup', 'CLAUDE.md'), '# mine\n');
  put(h.at('.claude-backup', 'CLAUDE.md'), '# mine\n');
  const r = h.install(['1']);
  assert.equal(r.code, 0, r.out + r.err);
  assertRcParses(h);
  assert.doesNotMatch(h.rcText(), /backup/);
  for (const d of ['.claude-old backup', '.claude-backup']) assert.deepEqual(fs.readdirSync(h.at(d)), ['CLAUDE.md']);
});

test('invalid settings.json is kept, and the run reports it', t => {
  const h = setup(t);
  const text = '{"permissions":{},}';
  put(h.at('.claude-work', 'settings.json'), text);
  const r = h.install(['2', 'work', 'personal']);
  assert.equal(r.code, 1);
  assert.match(r.out, /not valid JSON/);
  assert.equal(fs.readFileSync(h.at('.claude-work', 'settings.json'), 'utf8'), text);
  assert.match(readJson(h.at('.claude-personal', 'settings.json')).statusLine.command, /ccstatusline/);
});

test('an invalid amount of accounts changes nothing', t => {
  const h = setup(t);
  assert.equal(h.install(['two']).code, 1);
  assert.ok(!fs.existsSync(h.at('.config', 'ccstatusline')));
});

test('the PowerShell installer is ASCII, so 5.1 can read it without a BOM', () => {
  assert.doesNotMatch(fs.readFileSync(path.join(ROOT, 'ccstatusline-install.ps1'), 'latin1'), /[^\x00-\x7F]/);
});

test('warns when the execution policy would keep the aliases from loading', { skip: isBash }, t => {
  const install = (...scopes) => {
    const h = setup(t);
    const list = scopes.map(([s, p]) => `[pscustomobject]@{Scope='${s}';ExecutionPolicy='${p}'}`).join(',');
    const script = path.join(ROOT, 'ccstatusline-install.ps1');
    const r = run(SHELL, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
      `function global:Get-ExecutionPolicy { @(${list}) }; & '${script}' -Accounts work`], { env: { CCS_HOME: h.home } });
    assert.equal(r.code, 0, r.out + r.err);
    return r.out;
  };
  const fix = /Set-ExecutionPolicy -Scope CurrentUser RemoteSigned/;

  // Windows as it comes, with a policy set for this window only.
  assert.match(install(['Process', 'Bypass'], ['CurrentUser', 'Undefined'], ['LocalMachine', 'Undefined']), fix);
  assert.doesNotMatch(install(['CurrentUser', 'RemoteSigned'], ['LocalMachine', 'Restricted']), /blocks PowerShell scripts/);

  const managed = install(['MachinePolicy', 'AllSigned'], ['CurrentUser', 'RemoteSigned']);
  assert.match(managed, /Your organization sets that policy/);
  assert.doesNotMatch(managed, fix);
});
