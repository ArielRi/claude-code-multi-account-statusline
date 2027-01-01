'use strict';
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const test = require('node:test');
const { ROOT, tempHome, put, readJson, run } = require('./helpers');

const AGY = path.join(ROOT, 'AntigravityCLI');
const SHELL = process.env.CCS_TEST_SHELL || (process.platform === 'win32' ? 'powershell' : 'bash');
const isBash = SHELL === 'bash';

const render = payload =>
  run(process.execPath, [path.join(AGY, 'agystatusline.js')], {
    input: typeof payload === 'string' ? payload : JSON.stringify(payload),
  }).out.replace(/\x1b\[[0-9;]*m/g, '');

test('agy: quota is drawn with its pace', () => {
  const out = render({
    model: { display_name: 'Gemini X' },
    cwd: '/work',
    context_window: { used_percentage: 12.34 },
    quota: {
      'gemini-5h': { remaining_fraction: 0.6, reset_in_seconds: 9000 },
      'gemini-weekly': { used_percentage: 95, reset_in_seconds: 86400 },
    },
  });
  assert.match(out, /Gemini X .*12\.3% .*🟢 5h:40%\(⌛2h30m\) \| 🔴 7d:95%\(⌛1d0h\)/);
  assert.match(out, /\/work/);
});

test('agy: missing figures are said to be missing, never made up', () => {
  for (const payload of [{}, { quota: {} }, { quota: { '5h': { reset_in_seconds: 60 } } }]) {
    const out = render(payload);
    assert.match(out, /no quota data/);
    assert.doesNotMatch(out, /\d%|🟢|3\.6/);
  }
  assert.doesNotMatch(render('not json'), /\d%|🟢/);
});

function setup(t) {
  const home = tempHome(t);
  const at = (...p) => path.join(home, '.gemini', ...p);
  return {
    at,
    settings: at('antigravity-cli', 'settings.json'),
    install(uninstall) {
      return isBash
        ? run('bash', [path.join(AGY, 'agystatusline.sh'), ...(uninstall ? ['--uninstall'] : [])], { env: { HOME: home } })
        : run(SHELL, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(AGY, 'agystatusline.ps1'), ...(uninstall ? ['-Uninstall'] : [])], { env: { CCS_HOME: home } });
    },
  };
}

test('agy: install and uninstall keep other settings', t => {
  const h = setup(t);
  put(h.settings, { theme: 'años' });
  let r = h.install();
  assert.equal(r.code, 0, r.out + r.err);
  const { command } = readJson(h.settings).statusLine;
  assert.ok(fs.existsSync(command), command);
  r = h.install(true);
  assert.equal(r.code, 0, r.out + r.err);
  assert.deepEqual(readJson(h.settings), { theme: 'años' });
  assert.ok(!fs.existsSync(h.at('config', 'plugins', 'agystatusline')));
});

test('agy: invalid settings are kept and the run fails', t => {
  const h = setup(t);
  put(h.settings, '{"a":1,}');
  const r = h.install();
  assert.equal(r.code, 1);
  assert.match(r.out + r.err, /not valid JSON/);
  assert.equal(fs.readFileSync(h.settings, 'utf8'), '{"a":1,}');
});

test("agy: uninstall leaves someone else's status line", t => {
  const h = setup(t);
  put(h.settings, { statusLine: { type: 'command', command: 'mine.sh' } });
  assert.equal(h.install(true).code, 0);
  assert.equal(readJson(h.settings).statusLine.command, 'mine.sh');
});

test('agy: the PowerShell installer is ASCII', () => {
  assert.doesNotMatch(fs.readFileSync(path.join(AGY, 'agystatusline.ps1'), 'latin1'), /[^\x00-\x7F]/);
});
