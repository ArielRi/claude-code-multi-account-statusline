'use strict';
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const test = require('node:test');
const { CCS, tempHome, put, readJson, run } = require('./helpers');
const { formatTime, paceIcon, renderStdin, renderApi, headroom } = require('../ccs.js');

const HOUR = 3600e3;
const NOW = Date.UTC(2026, 11, 15, 12);

test('formatTime', () => {
  assert.equal(formatTime(50 * HOUR), '2d2h');
  assert.equal(formatTime(1.5 * HOUR), '1h30m');
  assert.equal(formatTime(5 * 60e3), '5m');
  assert.equal(formatTime(-1), '');
  assert.equal(formatTime(NaN), '');
});

test('paceIcon compares usage with the elapsed part of the window', () => {
  const half = 2.5 * HOUR;
  assert.equal(paceIcon(40, half, 5 * 3600), '🟢');
  assert.equal(paceIcon(48, half, 5 * 3600), '🟡');
  assert.equal(paceIcon(51, half, 5 * 3600), '🔴');
  assert.equal(paceIcon(4, 5 * HOUR, 5 * 3600), '🟢', 'the 5% floor');
  assert.equal(paceIcon(92, 60e3, 5 * 3600), '🔴', '90% is always red');
});

test('stdin limits: epoch seconds, expired and absent windows', () => {
  const at = ms => (NOW + ms) / 1000;
  const five_hour = { used_percentage: 23.5, resets_at: at(2.5 * HOUR) };
  assert.equal(renderStdin({ five_hour }, NOW), '🟢 5h:24%(⌛2h30m)');
  assert.equal(renderStdin({ five_hour: { ...five_hour, resets_at: at(-1000) } }, NOW), '');
  assert.equal(renderStdin(undefined, NOW), '');
  assert.equal(
    renderStdin({ spend_limit: { used_usd: 75, limit_usd: 100, resets_at: at(24 * HOUR) } }, NOW),
    '🟡 $75.00/$100.00 (75%) (⌛1d0h)'
  );
});

test('API data: windows first, enterprise spend otherwise', () => {
  const resets_at = new Date(NOW + 2.5 * HOUR).toISOString();
  assert.equal(renderApi({ five_hour: { utilization: 40, resets_at } }, NOW), '🟢 5h:40%(⌛2h30m)');
  const spend = { enabled: true, used: { amount_minor: 1234 }, limit: { amount_minor: 10000 } };
  assert.equal(renderApi({ five_hour: null, spend }, NOW), '🟢 $12.34/$100.00 (12%) (⌛16d12h)');
});

// ---------------------------------------------------------------- the widget

function widgetSetup(t) {
  const home = tempHome(t);
  const dir = path.join(home, '.claude-work');
  const log = put(path.join(home, 'calls.log'), '');
  const credentials = { claudeAiOauth: { accessToken: 'fake-token' } };
  put(path.join(dir, '.credentials.json'), credentials);
  // macOS reads the Keychain instead.
  const security = put(path.join(home, 'bin', 'security'), `#!/bin/sh\necho '${JSON.stringify(credentials)}'\n`);
  fs.chmodSync(security, 0o755);
  return {
    cache: path.join(home, 'cache'),
    calls: () => fs.readFileSync(log, 'utf8').split('\n').filter(Boolean).map(l => JSON.parse(l)),
    widget: (reply, input = '{}', env = {}) =>
      run(process.execPath, ['--require', path.join(__dirname, 'mock-fetch.js'), CCS], {
        input,
        env: {
          PATH: `${path.join(home, 'bin')}${path.delimiter}${process.env.PATH}`,
          CLAUDE_CONFIG_DIR: dir,
          CCS_CACHE_DIR: path.join(home, 'cache'),
          CCS_TEST_LOG: log,
          CCS_TEST_REPLY: JSON.stringify(reply),
          ...env,
        },
      }).out.trim(),
  };
}

test('widget: figures on stdin need no API call', t => {
  const w = widgetSetup(t);
  const input = JSON.stringify({ rate_limits: { seven_day: { used_percentage: 3 } } });
  assert.equal(w.widget({}, input), 'work · 🟢 7d:3%');
  assert.equal(w.calls().length, 0);
});

test('widget: API answer is cached', t => {
  const w = widgetSetup(t);
  const reply = { body: { five_hour: { utilization: 40 } } };
  assert.equal(w.widget(reply), 'work · 🟢 5h:40%');
  assert.equal(w.widget(reply), 'work · 🟢 5h:40%');
  assert.equal(w.calls().length, 1);
  assert.equal(w.calls()[0].headers.Authorization, 'Bearer fake-token');
});

for (const [name, reply] of [
  ['a rate limit', { status: 429, body: { error: { type: 'rate_limit_error' } } }],
  ['an HTML error page', { status: 502, body: '<html>502</html>' }],
  ['HTML with status 200', { body: '<html>login</html>' }],
]) {
  test(`widget: ${name} backs off and keeps the last good figures`, t => {
    const w = widgetSetup(t);
    w.widget({ body: { five_hour: { utilization: 40 } } });
    const file = path.join(w.cache, fs.readdirSync(w.cache)[0]);
    const old = readJson(file);
    put(file, { ...old, fetchedAt: old.fetchedAt - 6 * 60e3 });
    for (let i = 0; i < 3; i++) assert.equal(w.widget(reply), 'work · 🟢 5h:40%');
    assert.equal(w.calls().length, 2, 'one good call, one failed, then silence');
  });
}

test('widget: retry-after is honoured', t => {
  const w = widgetSetup(t);
  assert.equal(w.widget({ status: 429, retryAfter: 3600 }), 'work');
  const { retryAt } = readJson(path.join(w.cache, fs.readdirSync(w.cache)[0]));
  assert.ok(retryAt - Date.now() > 59 * 60e3);
});

// ------------------------------------------------------------------ accounts

test('headroom is the tightest limit, and a window that reset is free again', () => {
  const at = ms => new Date(NOW + ms).toISOString();
  const seven_day = { utilization: 30, resets_at: at(HOUR) };
  assert.equal(headroom({ five_hour: { utilization: 80, resets_at: at(HOUR) }, seven_day }, NOW), 20);
  assert.equal(headroom({ five_hour: { utilization: 80, resets_at: at(-HOUR) }, seven_day }, NOW), 70);
  const spend = { enabled: true, used: { amount_minor: 2500 }, limit: { amount_minor: 10000 } };
  assert.equal(headroom({ spend }, NOW), 75);
  assert.equal(headroom({}, NOW), null);
});

test('accounts: lists every login and points at the one with most room', { skip: process.platform === 'darwin' && 'needs a real Keychain' }, t => {
  const home = tempHome(t);
  const login = (name, accessToken, expiresAt) =>
    put(path.join(home, name, '.credentials.json'), { claudeAiOauth: { accessToken, expiresAt } });
  login('.claude-work', 'token-work', Date.now() + HOUR);
  login('.claude-personal', 'token-personal', Date.now() + HOUR);
  login('.claude-idle', 'token-idle', Date.now() - HOUR);
  fs.mkdirSync(path.join(home, '.claude-backup'));
  const log = put(path.join(home, 'calls.log'), '');
  const env = {
    HOME: home,
    USERPROFILE: home,
    CCS_CACHE_DIR: path.join(home, 'cache'),
    CCS_TEST_LOG: log,
    CCS_TEST_REPLY: JSON.stringify({
      byToken: {
        'token-work': { five_hour: { utilization: 85 } },
        'token-personal': { five_hour: { utilization: 10 } },
      },
    }),
  };
  const accounts = (...args) =>
    run(process.execPath, ['--require', path.join(__dirname, 'mock-fetch.js'), CCS, 'accounts', ...args], { env });

  const { out, err } = accounts();
  assert.equal(err, '');
  assert.match(out, /^→ personal {2}🟢 5h:10%$/m);
  assert.match(out, /^ {2}work {6}🟢 5h:85%$/m);
  assert.match(out, /idle .*open claude-idle once/);
  assert.match(out, /Most room: claude-personal \(90% left/);
  assert.doesNotMatch(out, /backup/);
  assert.doesNotMatch(fs.readFileSync(log, 'utf8'), /token-idle/, 'an expired login is not sent');
  assert.equal(JSON.parse(accounts('--json').out).best, 'claude-personal');
});

// ------------------------------------------------------------ settings files

test('wire: keeps other settings, tolerates a BOM, keeps accents', t => {
  const file = put(path.join(tempHome(t), 'settings.json'), '\uFEFF{"model":"opus","note":"años"}');
  assert.equal(run(process.execPath, [CCS, 'wire', file, 'npx -y ccstatusline@1']).code, 0);
  const s = readJson(file);
  assert.equal(s.note, 'años');
  assert.equal(s.model, 'opus');
  assert.equal(s.statusLine.command, 'npx -y ccstatusline@1');
});

test('wire and unwire: invalid JSON is reported and left byte for byte', t => {
  const text = '{"permissions":{"allow":["Bash(ls)"]},}';
  const file = put(path.join(tempHome(t), 'settings.json'), text);
  for (const args of [['wire', file, 'x'], ['unwire', file]]) {
    const r = run(process.execPath, [CCS, ...args]);
    assert.equal(r.code, 3);
    assert.match(r.err, /not valid JSON/);
    assert.equal(fs.readFileSync(file, 'utf8'), text);
  }
});

test('unwire: leaves another status line alone', t => {
  const file = put(path.join(tempHome(t), 'settings.json'), { statusLine: { type: 'command', command: 'mine.sh' } });
  assert.equal(run(process.execPath, [CCS, 'unwire', file]).out, 'kept\n');
  assert.equal(readJson(file).statusLine.command, 'mine.sh');
});

test('wire: writes through a symlink', { skip: process.platform === 'win32' }, t => {
  const home = tempHome(t);
  const real = put(path.join(home, 'dotfiles', 'settings.json'), {});
  const link = path.join(home, 'settings.json');
  fs.symlinkSync(real, link);
  run(process.execPath, [CCS, 'wire', link, 'x']);
  assert.ok(fs.lstatSync(link).isSymbolicLink());
  assert.equal(readJson(real).statusLine.command, 'x');
});

test('layout: repair only repoints the widget, reset restores the default', t => {
  const file = put(path.join(tempHome(t), 'settings.json'), {
    theme: 'mine',
    lines: [[{ type: 'custom-command', commandPath: '/x/ccstatusline/usage.sh', color: 'red' }, { type: 'git-branch' }]],
  });
  assert.equal(run(process.execPath, [CCS, 'layout', file, '/a b/ccs.js']).out, 'updated\n');
  let s = readJson(file);
  assert.equal(s.lines[0][0].commandPath, 'node "/a b/ccs.js"');
  assert.equal(s.lines[0][0].color, 'red');
  assert.equal(s.theme, 'mine');
  assert.equal(run(process.execPath, [CCS, 'layout', file, '/a b/ccs.js', '--reset']).out, 'created\n');
  s = readJson(file);
  assert.equal(s.theme, undefined);
  assert.equal(s.lines[0][0].type, 'model');
});
