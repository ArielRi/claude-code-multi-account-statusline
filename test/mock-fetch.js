'use strict';
// Preloaded into ccs.js: answers fetch from CCS_TEST_REPLY and logs each call.
const fs = require('fs');
globalThis.fetch = async (url, { headers }) => {
  fs.appendFileSync(process.env.CCS_TEST_LOG, `${JSON.stringify({ url, headers })}\n`);
  const { status = 200, body = '', retryAfter } = JSON.parse(process.env.CCS_TEST_REPLY);
  return new Response(typeof body === 'string' ? body : JSON.stringify(body), {
    status,
    headers: retryAfter ? { 'retry-after': String(retryAfter) } : {},
  });
};
