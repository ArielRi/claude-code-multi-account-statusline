'use strict';
// Preloaded into ccs.js: answers fetch from CCS_TEST_REPLY and logs each call.
const fs = require('fs');
globalThis.fetch = async (url, { headers }) => {
  fs.appendFileSync(process.env.CCS_TEST_LOG, `${JSON.stringify({ url, headers })}\n`);
  const reply = JSON.parse(process.env.CCS_TEST_REPLY);
  const { status = 200, retryAfter } = reply;
  const body = reply.byToken ? reply.byToken[headers.Authorization.replace('Bearer ', '')] : (reply.body ?? '');
  return new Response(typeof body === 'string' ? body : JSON.stringify(body), {
    status,
    headers: retryAfter ? { 'retry-after': String(retryAfter) } : {},
  });
};
