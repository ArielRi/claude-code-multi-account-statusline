#!/usr/bin/env node
'use strict';
// ccs.js — shared core for macOS, Linux and Windows. No dependencies, Node 18+.
//
//   node ccs.js                          usage widget (Claude Code JSON on stdin)
//   node ccs.js accounts [--json]        usage of every account, and which to use
//   node ccs.js wire <settings.json> <command>
//   node ccs.js unwire <settings.json>
//   node ccs.js is-wired <settings.json>
//   node ccs.js layout <ccstatusline settings.json> <ccs.js path> [--reset]
//
// Exit codes for the settings commands: 0 done, 1 "no" (is-wired) or failure,
// 3 the file isn't valid JSON and was left untouched.

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const USAGE_URL = 'https://api.anthropic.com/api/oauth/usage';
const OAUTH_CLIENT_ID = '9d1c250a-e61b-44d9-88ed-5944d1962f5e';
const CACHE_MAX_AGE_MS = 5 * 60 * 1000;
const STALE_AFTER_MS = 15 * 60 * 1000;
const BACKOFF_MIN_MS = 60 * 1000;
const BACKOFF_MAX_MS = 15 * 60 * 1000;
// Both requests together must fit in the widget's 5 s ccstatusline timeout.
const FETCH_BUDGET_MS = 3500;

const BUCKETS = [
  { key: 'five_hour', label: '5h', seconds: 5 * 3600 },
  { key: 'seven_day', label: '7d', seconds: 7 * 86400 },
  { key: 'seven_day_sonnet', label: 'son', seconds: 7 * 86400 },
];

// ---------------------------------------------------------------- formatting

function formatTime(ms) {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const total = Math.round(ms / 60000);
  const d = Math.floor(total / 1440);
  const h = Math.floor((total % 1440) / 60);
  const m = total % 60;
  if (d > 0) return `${d}d${h}h`;
  return h > 0 ? `${h}h${m}m` : `${m}m`;
}

// Burn rate: compares what was used with what an even pace would have used by
// now. The 5% floor avoids false alarms right after a window resets.
function paceIcon(usedPct, msLeft, windowSeconds) {
  const windowMs = windowSeconds * 1000;
  const elapsed = msLeft > 0 ? Math.max(0, windowMs - msLeft) / windowMs : 1;
  const expected = Math.max(5, elapsed * 100);
  if (usedPct >= 90 || usedPct > expected) return '🔴';
  return usedPct > expected * 0.9 ? '🟡' : '🟢';
}

function levelIcon(pct) {
  if (pct >= 90) return '🔴';
  return pct >= 70 ? '🟡' : '🟢';
}

// resets_at is ISO 8601 in the API and Unix epoch seconds in the stdin JSON.
function resetMs(value) {
  if (value == null) return NaN;
  return typeof value === 'number' ? value * 1000 : new Date(value).getTime();
}

function renderWindows(data, now) {
  const parts = [];
  for (const b of BUCKETS) {
    const item = data[b.key];
    if (!item) continue;
    const raw = item.used_percentage ?? item.utilization;
    if (typeof raw !== 'number') continue;
    const left = resetMs(item.resets_at) - now;
    if (left <= 0) continue; // the window already reset: the figure is void
    const pct = Math.max(0, Math.min(100, Math.round(raw)));
    const time = formatTime(left);
    parts.push(`${paceIcon(pct, left, b.seconds)} ${b.label}:${pct}%${time ? `(⌛${time})` : ''}`);
  }
  return parts;
}

function renderSpend(used, limit, left) {
  const pct = limit > 0 ? Math.round((used / limit) * 100) : 0;
  const time = formatTime(left);
  return `${levelIcon(pct)} $${used.toFixed(2)}/$${limit.toFixed(2)} (${pct}%)${time ? ` (⌛${time})` : ''}`;
}

// What Claude Code itself reports on stdin; '' when it has no reading.
function renderStdin(limits, now) {
  if (!limits) return '';
  const parts = renderWindows(limits, now);
  const s = limits.spend_limit;
  if (s && typeof s.used_usd === 'number' && typeof s.limit_usd === 'number') {
    parts.push(renderSpend(s.used_usd, s.limit_usd, resetMs(s.resets_at) - now));
  } else if (s && typeof s.used_percentage === 'number') {
    const pct = Math.round(s.used_percentage);
    parts.push(`${levelIcon(pct)} spend:${pct}%`);
  }
  return parts.join(' | ');
}

function renderApi(data, now) {
  const parts = renderWindows(data, now);
  if (parts.length) return parts.join(' | ');
  if (!data.spend || !data.spend.enabled) return '';
  // Enterprise caps reset monthly and the API has no resets_at for them.
  const d = new Date(now);
  const nextMonth = Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 1);
  const minor = v => (v && typeof v.amount_minor === 'number' ? v.amount_minor / 100 : 0);
  return renderSpend(minor(data.spend.used), minor(data.spend.limit), nextMonth - now);
}

// --------------------------------------------------------------- credentials

function configDir() {
  return process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude');
}

// "work" for ~/.claude-work; '' for the default ~/.claude.
function accountName(dir) {
  const match = /^\.claude-([A-Za-z0-9_-]+)$/.exec(path.basename(dir));
  return match ? match[1] : '';
}

// { token, expiresAt } or null.
function loginFrom(json) {
  try {
    const { accessToken, expiresAt } = JSON.parse(json).claudeAiOauth;
    return accessToken ? { token: accessToken, expiresAt } : null;
  } catch {
    return null;
  }
}

function keychain(service) {
  try {
    return loginFrom(
      execFileSync('security', ['find-generic-password', '-s', service, '-w'], {
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'ignore'],
        timeout: 1000,
      })
    );
  } catch {
    return null;
  }
}

function getLogin(dir) {
  if (process.platform === 'darwin') {
    // Each CLAUDE_CONFIG_DIR has its own Keychain service, suffixed with the
    // first 8 hex chars of the sha256 of the directory's path. The unsuffixed
    // one belongs to the default account alone.
    const hash = crypto.createHash('sha256').update(dir).digest('hex').slice(0, 8);
    const own = keychain(`Claude Code-credentials-${hash}`);
    if (own || dir !== path.join(os.homedir(), '.claude')) return own;
    return keychain('Claude Code-credentials');
  }
  try {
    return loginFrom(fs.readFileSync(path.join(dir, '.credentials.json'), 'utf8'));
  } catch {
    return null;
  }
}

// --------------------------------------------------------------- API + cache

function isUsage(data) {
  if (!data || typeof data !== 'object' || data.error) return false;
  return BUCKETS.some(b => data[b.key]) || !!(data.spend && data.spend.enabled);
}

async function requestUsage(token) {
  const signal = AbortSignal.timeout(FETCH_BUDGET_MS);
  const base = { Authorization: `Bearer ${token}`, 'anthropic-beta': 'oauth-2025-04-20' };
  let retryAfterMs = 0;
  // Some accounts only answer with figures when the client id is present.
  for (const headers of [base, { ...base, 'X-OAuth-Client-ID': OAUTH_CLIENT_ID }]) {
    try {
      const res = await fetch(USAGE_URL, { headers, signal });
      if (!res.ok) {
        retryAfterMs = (Number(res.headers.get('retry-after')) || 0) * 1000;
        break;
      }
      const data = await res.json();
      if (isUsage(data)) return { data };
    } catch {
      break; // timeout, network, or a body that isn't JSON
    }
  }
  return { retryAfterMs };
}

function cacheFile(dir) {
  const key = crypto.createHash('sha256').update(dir).digest('hex').slice(0, 16);
  return path.join(process.env.CCS_CACHE_DIR || path.join(__dirname, 'cache'), `${key}.json`);
}

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeCache(file, value) {
  try {
    fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
    writeAtomic(file, JSON.stringify(value), 0o600);
  } catch {
    // An unwritable cache costs a request, not the widget.
  }
}

// Failures are cached too, so an outage or a rate limit isn't answered with
// one more request on every statusline refresh.
async function apiUsage(now, dir) {
  const file = cacheFile(dir);
  const cache = readJson(file) || {};
  const isFresh = cache.data && now - cache.fetchedAt < CACHE_MAX_AGE_MS;
  if (!isFresh && !(cache.retryAt > now)) {
    const login = getLogin(dir);
    if (!login) return null;
    // Only Claude Code renews a login. Asking with an expired one just fails.
    if (login.expiresAt <= now) return cache.data ? cache : null;
    const { data, retryAfterMs = 0 } = await requestUsage(login.token);
    if (data) {
      const next = { data, fetchedAt: now };
      writeCache(file, next);
      return next;
    }
    const backoff = Math.min(BACKOFF_MAX_MS, (cache.backoff || BACKOFF_MIN_MS / 2) * 2);
    cache.backoff = backoff;
    cache.retryAt = now + Math.max(backoff, retryAfterMs);
    writeCache(file, cache);
  }
  return cache.data ? cache : null;
}

// -------------------------------------------------------------------- widget

function readStdin() {
  if (process.stdin.isTTY) return {};
  try {
    return JSON.parse(fs.readFileSync(0, 'utf8')) || {};
  } catch {
    return {};
  }
}

async function widget() {
  const now = Date.now();
  const dir = configDir();
  let out = renderStdin(readStdin().rate_limits, now);
  // CCS_USAGE_API=1 asks the API anyway: the Sonnet window is only there.
  if (!out || process.env.CCS_USAGE_API === '1') {
    const usage = await apiUsage(now, dir);
    const text = usage ? renderApi(usage.data, now) : '';
    if (text) out = now - usage.fetchedAt > STALE_AFTER_MS ? `${text} (old)` : text;
  }
  const line = [accountName(dir), out].filter(Boolean).join(' · ');
  if (line) process.stdout.write(`${line}\n`);
}

// ------------------------------------------------------------------ accounts

// Percentage left in the tightest limit; null without figures.
function headroom(data, now) {
  const left = [];
  for (const b of BUCKETS) {
    const item = data[b.key];
    if (b.key === 'seven_day_sonnet' || !item || typeof item.utilization !== 'number') continue;
    left.push(resetMs(item.resets_at) <= now ? 100 : 100 - item.utilization);
  }
  const { spend } = data;
  if (!left.length && spend && spend.enabled && spend.limit && spend.limit.amount_minor > 0) {
    left.push(100 - (((spend.used && spend.used.amount_minor) || 0) / spend.limit.amount_minor) * 100);
  }
  return left.length ? Math.max(0, Math.round(Math.min(...left))) : null;
}

// Every config dir in the home folder that has a login.
function findAccounts() {
  const home = os.homedir();
  return fs
    .readdirSync(home)
    .filter(name => name === '.claude' || accountName(name))
    .sort()
    .map(name => ({ name: accountName(name), dir: path.join(home, name) }))
    .filter(({ dir }) => getLogin(dir));
}

async function readAccounts(now) {
  const accounts = await Promise.all(
    findAccounts().map(async ({ name, dir }) => {
      const command = name ? `claude-${name}` : 'claude';
      const usage = await apiUsage(now, dir);
      return {
        name: name || 'default',
        command,
        left: usage ? headroom(usage.data, now) : null,
        usage: usage ? renderApi(usage.data, now) : '',
        ageMs: usage ? now - usage.fetchedAt : null,
      };
    })
  );
  const best = accounts.reduce((a, b) => (b.left !== null && (!a || b.left > a.left) ? b : a), null);
  return { accounts, best: best && best.left > 0 ? best.command : null };
}

async function printAccounts(asJson) {
  const { accounts, best } = await readAccounts(Date.now());
  if (asJson) {
    process.stdout.write(`${JSON.stringify({ accounts, best }, null, 2)}\n`);
    return;
  }
  if (!accounts.length) {
    process.stdout.write('No logged-in accounts found in your home folder.\n');
    return;
  }
  const width = Math.max(...accounts.map(a => a.name.length));
  for (const a of accounts) {
    let text = a.usage || `no figures yet: open ${a.command} once to renew its login`;
    if (a.usage && a.ageMs > STALE_AFTER_MS) text += ` (${formatTime(a.ageMs)} ago)`;
    process.stdout.write(`${a.command === best ? '→' : ' '} ${a.name.padEnd(width)}  ${text}\n`);
  }
  const pick = accounts.find(a => a.command === best);
  if (pick) process.stdout.write(`\nMost room: ${pick.command} (${pick.left}% left in its tightest limit)\n`);
  else if (accounts.some(a => a.left === 0)) process.stdout.write('\nEvery account with figures is at its limit.\n');
}

// ------------------------------------------------------------ settings files

class InvalidJson extends Error {}

// Temp file + rename, following symlinks (dotfile managers) and keeping mode.
function writeAtomic(file, text, mode) {
  let target = file;
  try {
    target = fs.realpathSync(file);
    mode = mode ?? fs.statSync(target).mode & 0o777;
  } catch {
    // New file.
  }
  const tmp = `${target}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(tmp, text, mode === undefined ? {} : { mode });
    fs.renameSync(tmp, target);
  } catch (e) {
    fs.rmSync(tmp, { force: true });
    throw e;
  }
}

// {} for a missing or empty file; throws rather than guess on anything else.
function loadSettings(file) {
  if (!fs.existsSync(file)) return {};
  const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  if (!text.trim()) return {};
  let value;
  try {
    value = JSON.parse(text);
  } catch (e) {
    throw new InvalidJson(`${file} is not valid JSON (${e.message})`);
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new InvalidJson(`${file} does not hold a JSON object`);
  }
  return value;
}

function saveSettings(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  writeAtomic(file, `${JSON.stringify(value, null, 2)}\n`);
}

function isOurs(settings) {
  const command = settings.statusLine && settings.statusLine.command;
  return typeof command === 'string' && command.includes('ccstatusline');
}

function wire(file, command) {
  const settings = loadSettings(file);
  if (settings.statusLine && !isOurs(settings)) {
    // Someone else's status line: keep a copy, the person chose to replace it.
    fs.copyFileSync(file, `${file}.bak.${Date.now()}`);
  }
  settings.statusLine = { type: 'command', command, padding: 0, refreshInterval: 10 };
  saveSettings(file, settings);
}

function unwire(file) {
  const settings = loadSettings(file);
  if (!isOurs(settings)) return false;
  delete settings.statusLine;
  saveSettings(file, settings);
  return true;
}

function defaultLayout(widgetCommand) {
  const sep = '\uE0B0';
  return {
    version: 3,
    lines: [
      [
        { id: '1', type: 'model', color: 'hex:ECEFF4', backgroundColor: 'hex:BF616A' },
        { id: '5', type: 'context-percentage-usable', color: 'hex:2E3440', backgroundColor: 'hex:EBCB8B' },
        {
          id: '3',
          type: 'custom-command',
          color: 'hex:FDF6E3',
          backgroundColor: 'hex:5E81AC',
          commandPath: widgetCommand,
          timeout: 5000,
        },
        { id: '7', type: 'session-clock', color: 'hex:2E3440', backgroundColor: 'hex:A3BE8C' },
      ],
      [
        {
          id: '493b0a05-78ed-46f4-a625-44658237886f',
          type: 'current-working-dir',
          color: 'hex:ECEFF4',
          backgroundColor: 'bgMagenta',
        },
      ],
      [],
    ],
    flexMode: 'full-until-compact',
    compactThreshold: 60,
    colorLevel: 3,
    defaultPadding: ' ',
    minimalistMode: true,
    powerline: {
      enabled: true,
      separators: [sep],
      separatorInvertBackground: [false],
      endCaps: [sep],
      theme: 'custom',
    },
  };
}

// Points the usage widget of an existing layout at this script and leaves the
// person's own customizations alone. Returns what it did.
function layout(file, script, reset) {
  // Quoted here: Windows PowerShell 5.1 mangles quotes in native arguments.
  const widgetCommand = `node "${script}"`;
  let current = null;
  try {
    current = loadSettings(file);
  } catch (e) {
    if (!(e instanceof InvalidJson)) throw e;
  }
  if (!reset && current && Array.isArray(current.lines)) {
    let found = false;
    for (const item of current.lines.flat()) {
      if (item && item.type === 'custom-command' && /[\\/](usage\.(sh|ps1)|ccs\.js)\b/.test(item.commandPath || '')) {
        item.commandPath = widgetCommand;
        found = true;
      }
    }
    if (!found) return 'no-widget';
    saveSettings(file, current);
    return 'updated';
  }
  if (fs.existsSync(file)) fs.copyFileSync(file, `${file}.bak.${Date.now()}`);
  saveSettings(file, defaultLayout(widgetCommand));
  return 'created';
}

// ----------------------------------------------------------------------- CLI

async function main([command, file, ...rest]) {
  switch (command) {
    case undefined:
      return widget();
    case 'accounts':
      return printAccounts(file === '--json');
    case 'wire':
      return wire(file, rest[0]);
    case 'unwire':
      process.stdout.write(unwire(file) ? 'removed\n' : 'kept\n');
      return;
    case 'is-wired':
      process.exitCode = isOurs(loadSettings(file)) ? 0 : 1;
      return;
    case 'layout':
      process.stdout.write(`${layout(file, rest[0], rest.includes('--reset'))}\n`);
      return;
    default:
      throw new Error(`Unknown command: ${command}`);
  }
}

if (require.main === module) {
  const args = process.argv.slice(2);
  main(args).catch(e => {
    if (!args.length) return; // the widget shows nothing rather than an error
    process.stderr.write(`${e.message}\n`);
    process.exitCode = e instanceof InvalidJson ? 3 : 1;
  });
}

module.exports = { formatTime, paceIcon, renderStdin, renderApi, headroom };
