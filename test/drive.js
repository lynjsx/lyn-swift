'use strict';

// node drive.js < spec: opens pages of a running app in the fake browser and clicks through them. The server's answers
// are real ones: pages, and the functions that handlers call. Prints what each page shows after each step.
//   { "origin": "http://127.0.0.1:1234", "runtime": ".../lyn.js", "pages": [{ "uri": "/a", "steps": ["#inc", ["#name", "Bo"]], "headers": {...} }] }

const fs = require('node:fs');
const { installBrowser, settle, serialize } = require('./fake-browser.js');

const spec = JSON.parse(fs.readFileSync(0, 'utf8'));
const realFetch = global.fetch;

async function drive(page) {
  const res = await realFetch(spec.origin + page.uri, { headers: page.headers || {} });
  const body = await res.text();
  const b = installBrowser({ [page.uri]: { status: res.status, headers: Object.fromEntries(res.headers), body } }, page.uri, spec.origin);
  let calls = 0;
  const said = [], print = console.error;
  console.error = (...a) => { said.push(a.map(String).join(' ')); print(...a); };
  global.fetch = async (url, init) => {
    calls++;
    try {
      const r = await realFetch(String(new URL(url, spec.origin)), { ...init, headers: { ...init.headers, ...page.headers, Origin: spec.origin } });
      const text = await r.text();
      return { ok: r.ok, status: r.status, url: r.url, headers: r.headers, text: async () => text, json: async () => JSON.parse(text) };
    } finally {
      calls--;
    }
  };
  b.start(spec.runtime);
  const rest = async () => {
    do await settle(5); while (calls > 0);
    await settle(5);
  };
  await rest();
  const see = () => {
    const text = (id) => { const el = b.$('[id="' + id + '"]'); return el ? el.textContent : null; };
    return { label: text('label'), title: b.document.title || '', html: serialize(b.document.documentElement || b.document.body) };
  };
  const seen = [see()];
  for (const step of page.steps || []) {
    const [sel, value] = Array.isArray(step) ? step : [step];
    const el = b.$(sel[0] === '#' ? '[id="' + sel.slice(1) + '"]' : sel);
    if (el && value !== undefined) {
      el.value = value;
      el.dispatchEvent({ type: 'input', bubbles: true, target: el });
    } else if (el) {
      el.dispatchEvent({ type: 'click', bubbles: true, target: el });
    }
    await rest();
    seen.push(see());
  }
  console.error = print;
  return { uri: page.uri, status: res.status, source: body, seen, said, errors: b.errors.map((e) => String((e && e.error) || e)) };
}

(async () => {
  const out = [];
  for (const page of spec.pages) out.push(await drive(page));
  process.stdout.write(JSON.stringify(out), () => process.exit(0));
})().catch((e) => {
  process.stderr.write(String(e.stack || e));
  process.exit(1);
});
