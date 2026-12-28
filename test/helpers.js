'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const CCS = path.join(ROOT, 'ccs.js');

function tempHome(t) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'ccs test ')));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  return home;
}

function put(file, content) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, typeof content === 'object' && !Buffer.isBuffer(content) ? JSON.stringify(content) : content);
  return file;
}

const readJson = file => JSON.parse(fs.readFileSync(file, 'utf8'));

function run(command, args, { input = '', env = {} } = {}) {
  const base = { ...process.env };
  for (const k of ['CLAUDE_CONFIG_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'CCS_USAGE_API', 'NODE_OPTIONS']) delete base[k];
  const r = spawnSync(command, args, { input, env: { ...base, ...env }, encoding: 'utf8' });
  if (r.error) throw r.error;
  return { code: r.status, out: r.stdout, err: r.stderr };
}

module.exports = { ROOT, CCS, tempHome, put, readJson, run };
