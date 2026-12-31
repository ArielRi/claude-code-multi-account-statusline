'use strict';
// Turns the statusline on or off in Antigravity CLI's settings.json. Used by
// both installers, so the file is read and written the same way everywhere.
//
//   node settings.js on <settings.json> <launcher path>
//   node settings.js off <settings.json>      prints "removed" or "kept"
//
// Exit code 3: the file isn't valid JSON and was left untouched.

const fs = require('fs');
const path = require('path');

const [action, file, launcher] = process.argv.slice(2);

let settings = {};
if (fs.existsSync(file)) {
  const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  try {
    settings = text.trim() ? JSON.parse(text) : {};
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) throw new Error('not a JSON object');
  } catch (e) {
    process.stderr.write(`${file} is not valid JSON (${e.message})\n`);
    process.exit(3);
  }
}

function save() {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const target = fs.existsSync(file) ? fs.realpathSync(file) : file;
  const tmp = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, `${JSON.stringify(settings, null, 2)}\n`);
  fs.renameSync(tmp, target);
}

const current = settings.statusLine && settings.statusLine.command;
if (action === 'on') {
  settings.statusLine = { type: 'command', command: launcher };
  save();
} else if (action === 'off') {
  const isOurs = typeof current === 'string' && current.includes('agystatusline');
  if (isOurs) {
    delete settings.statusLine;
    save();
  }
  process.stdout.write(isOurs ? 'removed\n' : 'kept\n');
} else {
  process.stderr.write(`Unknown action: ${action}\n`);
  process.exit(1);
}
