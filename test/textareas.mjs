// node test/textareas.mjs <address of the page `filled`> : <textarea value={...}> in conditions and lists of a running app.
// In jsdom, which has a browser's own rules for a textarea: its text is its value until something sets one, and the first
// line break after the tag isn't part of it.
import assert from 'node:assert/strict';
import { JSDOM, VirtualConsole } from 'jsdom';

const address = process.argv[2];
const served = { value: 'saved text', lines: '\nsecond\nthird', empty: '', child: 'saved text', both: 'saved text', own: 'its own', row1: 'one', row2: 'two', outside: 'saved text', hole: 'saved text', holechild: 'saved text' };

async function open(before = () => {}) {
  const errors = [], say = new VirtualConsole();
  say.on('jsdomError', (e) => errors.push(e.detail || e)).on('error', (e) => errors.push(e));
  const dom = await JSDOM.fromURL(address, { runScripts: 'dangerously', resources: 'usable', pretendToBeVisual: true, virtualConsole: say });
  const { document } = dom.window;
  const area = (name) => document.querySelector(`textarea.${name}`);
  before(document);
  await new Promise((done) => (document.readyState === 'complete' ? done() : dom.window.addEventListener('load', done)));
  const settle = () => new Promise((done) => setTimeout(done, 60));
  await settle();
  return {
    area, document, errors, close: () => dom.window.close(),
    click: async (id) => { document.getElementById(id).click(); await settle(); },
    type: async (name, text) => { area(name).value = text; area(name).dispatchEvent(new dom.window.Event('input', { bubbles: true })); await settle(); },
    values: () => Object.fromEntries(Object.keys(served).map((name) => [name, area(name) && area(name).value])),
  };
}

let page = await open((document) => { for (const name of Object.keys(served)) assert.equal(document.querySelector(`textarea.${name}`).value, served[name], `served: ${name}`); });
const field = page.area('value');
assert.deepEqual(page.values(), served, 'the page has loaded');
await page.click('again');
assert.equal(page.document.getElementById('n').textContent, '1', 'the page works');
assert.deepEqual(page.values(), served, 'rendered again');
assert.equal(page.area('value'), field, 'the same element');
await page.click('change');
assert.deepEqual(page.values(), { ...served, value: 'new', lines: '', empty: 'x', child: 'new', both: 'new', own: 'also', outside: 'new', hole: 'new', holechild: 'new' }, 'changed');
page.document.querySelector('form').reset();
assert.deepEqual([field.value, page.area('hole').value], ['new', 'new'], 'what a reset brings back');
await page.click('none');
assert.equal(page.area('own').value, 'child 1', 'without a value the children are its text');
await page.click('again');
assert.equal(page.area('own').value, 'child 2');
await page.click('toggle');
assert.equal(page.area('value'), null);
await page.click('toggle');
assert.deepEqual([page.area('value').value, page.area('both').value, page.area('both').textContent], ['new', 'new', ''], 'made in the browser');
assert.deepEqual(page.errors, []);
page.close();

// What somebody typed before the script ran stays
page = await open((document) => { for (const el of document.querySelectorAll('textarea')) el.value = 'typed'; });
assert.deepEqual(page.values(), Object.fromEntries(Object.keys(served).map((name) => [name, 'typed'])));
await page.type('value', 'typed on');
assert.deepEqual(['value', 'both', 'hole'].map((name) => page.area(name).value), ['typed on', 'typed on', 'typed on']);
assert.deepEqual(page.errors, []);
page.close();
console.log('fine');
process.exit(0);
