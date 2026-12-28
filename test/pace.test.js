'use strict';
// The desktop mod can't import ccs.js, so its copy of the rule is checked here.
const assert = require('node:assert/strict');
const path = require('path');
const { pathToFileURL } = require('url');
const test = require('node:test');
const ccs = require('../ccs.js');

test('the desktop mod and ccs.js agree on pace and time', async () => {
  const mod = await import(pathToFileURL(path.join(__dirname, '..', 'plugins', 'usage-band', 'hooks', 'pace.ts')));
  const icon = { ok: '🟢', near: '🟡', over: '🔴' };
  for (const [kind, seconds] of [['five_hour', 5 * 3600], ['seven_day', 7 * 86400]]) {
    for (let left = 0; left <= 1; left += 0.05) {
      const ms = left * seconds * 1000;
      assert.equal(mod.formatTime(ms), ccs.formatTime(ms));
      for (let pct = 0; pct <= 100; pct++) {
        assert.equal(icon[mod.paceOf(kind, pct, ms)], ccs.paceIcon(pct, ms, seconds), `${kind} ${pct}% ${left}`);
      }
    }
  }
});
