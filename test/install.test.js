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
    install(answers, { uninstall } = {}) {
      const args = isBash
        ? [path.join(ROOT, 'ccstatusline-install.sh'), ...(uninstall ? ['--uninstall'] : [])]
        : ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(ROOT, 'ccstatusline-install.ps1'), ...(uninstall ? ['-Uninstall'] : [])];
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

  r = h.install(['y'], { uninstall: true });
  assert.equal(r.code, 0, r.out + r.err);
  assert.equal(count(h.rcText(), ALIAS), 0);
  assert.match(h.rcText(), /my own line: años/);
  assert.equal(readJson(h.at('.claude-work', 'settings.json')).statusLine, undefined);
  assert.ok(!fs.existsSync(h.at('.config', 'ccstatusline')));
  assert.ok(!fs.existsSync(h.at('.claude-work', 'CLAUDE.md')));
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
