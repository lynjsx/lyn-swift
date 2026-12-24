// What one part of a page can't do to the rest of it: markup named by data, html={...} content with awkward names,
// a component whose code throws, and rows that move under the visitor's cursor. In jsdom, with runtime/dist as pages get it.
//
//   node test/islands.js
'use strict';
const assert = require('node:assert');
const fs = require('node:fs');
const { JSDOM, VirtualConsole } = require('jsdom');
const file = (name) => fs.readFileSync(require('node:path').join(__dirname, '..', 'runtime', 'dist', name + '.js'), 'utf8');

/** An island as the server writes it. */
const island = (id, comp, state, html) => `<div data-pe-id="${id}" data-pe-comp="${comp}">${html}</div>`
  + `<script type="application/json" data-pe-state="${id}">${JSON.stringify({ state, props: {} })}</script>`;
const block = (html = '') => `<!--pe:b:0-->${html}<!--/pe:b:0-->`;

/** A page with these islands, and the browser code of its components. */
async function open(body, code, { broken = '' } = {}) {
  const said = [];
  const quiet = new VirtualConsole();
  quiet.on('jsdomError', (e) => said.push('page: ' + (e.detail || e)));
  const win = new JSDOM('<!DOCTYPE html><html><head></head><body>' + body + '</body></html>', { url: 'http://localhost/shop/', runScripts: 'outside-only', virtualConsole: quiet }).window;
  win.addEventListener('lyn:error', (e) => said.push(e.detail.component + ': ' + e.detail.error.message));
  // As in a browser (jsdom leaves it out, and its own code can't bear a control named parentElement): a form answers
  // with its controls before anything of its own
  const names = () => { for (const input of win.document.querySelectorAll('form input[name]')) Object.defineProperty(input.form, input.name, { value: input, configurable: true }); };
  names();
  win.eval(file('lyn'));
  if (broken) win.eval(broken);
  for (const name of ['blocks', 'components', 'context', 'live', 'call', 'nav']) win.eval(file(name));
  win.eval(code);
  if (win.document.readyState === 'loading') await new Promise((done) => win.document.addEventListener('DOMContentLoaded', done));
  const $ = (sel) => win.document.querySelector(sel);
  return { win, $, said, names, settle: () => new Promise((done) => setTimeout(done, 10)), set: async (sel, change) => { change($(sel).__peState); await new Promise((done) => setTimeout(done, 10)); } };
}

const cases = {
  async 'an element that data names'() {
    const p = await open(island('1', 'Card', { tag: 'script', n: 1 }, block()), `
      window.ran = 0;
      __lyn.register('Card', { blocks: { 0: (s) => __pe.h('section', null, __pe.h(s.tag, { href: 'https://other.example/' }, 'window.ran = 1'), __pe.h('b', null, 'n' + s.n)) } });`);
    for (const tag of ['script', 'SCRIPT', 'svg:script', 'base', 'BaSe', '', '#tpl']) {
      await p.set('[data-pe-id]', (s) => { s.tag = tag; });
      assert.strictEqual(p.$('section').innerHTML, '<b>n1</b>', tag);
    }
    assert.strictEqual(p.win.ran, 0);
    assert.strictEqual(p.win.document.baseURI, 'http://localhost/shop/');
    assert.strictEqual(p.said.length, 5, p.said.join('\n')); // (each name once: "script" twice in other letters is the same)
    await p.set('[data-pe-id]', (s) => { s.tag = 'h2'; });
    assert.strictEqual(p.$('h2').textContent, 'window.ran = 1', 'any other is made');
  },

  async 'addresses in attributes'() {
    const p = await open(island('1', 'Card', { url: 'javascript:alert(1)' }, block()), `
      __lyn.register('Card', { blocks: { 0: (s) => __pe.h('object', { data: s.url }) } });`);
    assert.strictEqual(p.$('object').getAttribute('data'), 'about:blank');
    await p.set('[data-pe-id]', (s) => { s.url = '/a.pdf'; });
    assert.strictEqual(p.$('object').getAttribute('data'), '/a.pdf');
  },

  async 'content with names that hide what a browser has'() {
    const form = '<div data-pe-html=""><form><input name="closest"><i data-pe-e="1">x</i><!--pe:t:0-->no<!--/pe:t:0--></form><form data-pe-id="9" data-pe-comp="First" data-pe-e="1"><input name="getAttribute"><input name="closest"></form></div>';
    const p = await open(island('1', 'First', { n: 0 }, form + '<form data-pe-e="2"><input name="closest"><button type="button" data-pe-e="1">+</button></form><b><!--pe:t:0-->0<!--/pe:t:0--></b>')
      + island('2', 'Second', { n: 0 }, '<button data-pe-e="1">+</button><u><!--pe:t:0-->0<!--/pe:t:0--></u>'), `
      for (const name of ['First', 'Second']) __lyn.register(name, { events: [{ el: 1, event: 'click', fn: (s) => { s.n++; } }], texts: { 0: (s) => s.n } });`);
    const [first, second] = p.win.document.querySelectorAll('button');
    first.click();
    second.click();
    p.$('i').click(); // (what the content marks isn't the component's)
    await p.settle();
    assert.deepStrictEqual([p.$('b').textContent, p.$('u').textContent, p.said], ['1', '1', []]);
    assert.ok(p.$('[data-pe-html]').textContent.includes('no'));
  },

  async 'a row with such content'() {
    const row = JSON.stringify({ tree: ['li', {}, ['div', {}], ['button', {}, 'x']], parts: [[[0], 0, 'html']], events: [[[1], 'click']] });
    const p = await open(island('1', 'List', { rows: [], gone: '' }, '<ul>' + block() + '</ul>'), `
      __lyn.register('List', { blocks: { 0: (s) => __pe.l(${JSON.stringify(row)}, s.rows, (r) => r.id, (r, v, i) => { v[i] = r.html; }, [(s, p, e, r) => { s.gone += r.id; }], null, null) } });`);
    const re = () => p.$('li button').getAttribute('data-pe-re');
    await p.set('[data-pe-id]', (s) => { s.rows = [{ id: 'a', html: '<form><input name="closest"><i>i</i></form>' }]; });
    const mark = re();
    await p.set('[data-pe-id]', (s) => { s.rows = [{ id: 'a', html: '<form><input name="closest"><i data-pe-re="' + mark + '">i</i></form>' }]; });
    p.names();
    p.$('li i').click();
    await p.settle();
    assert.strictEqual(p.$('[data-pe-id]').__peState.gone, '', "a mark in the content isn't the row's button");
    p.$('li button').click();
    await p.settle();
    assert.strictEqual(p.$('[data-pe-id]').__peState.gone, 'a');
    assert.deepStrictEqual(p.said, []);
  },

  async 'a component that throws'() {
    const button = '<button data-pe-e="1">+</button><b><!--pe:t:0-->0<!--/pe:t:0--></b>';
    const code = (name, more = '') => `window.__lyn&&window.__lyn.guard('${name}',()=>{${more}window.__lyn.register('${name}',{events:[{el:1,event:'click',fn:(s)=>{s.n++;}}],texts:{0:(s)=>s.n}});});`;
    const p = await open(island('1', 'Null', { n: 0 }, button) + island('2', 'Helper', { n: 0 }, button) + island('3', 'Start', { n: 0 }, button) + island('4', 'Late', { n: 0 }, button) + island('5', 'Fine', { n: 0 }, button),
      "__lyn.register('Null', null);" + code('Helper', "throw new Error('no helper');")
      + "__lyn.register('Start', { get events() { throw new Error('no start'); } });"
      + "__lyn.register('Late', { events: [{ el: 1, event: 'click', fn: (s) => { s.n++; } }], get texts() { if (this.started) throw new Error('no update'); this.started = 1; return {}; } });" + code('Fine'));
    for (const b of p.win.document.querySelectorAll('button')) { b.click(); b.click(); }
    await p.settle();
    assert.deepStrictEqual([...p.win.document.querySelectorAll('b')].map((b) => b.textContent), ['0', '0', '0', '0', '2']);
    const heard = p.said.join('\n');
    for (const part of ['Null: its browser code is not', 'Helper: no helper', 'Start: no start', 'Late: no update']) assert.ok(heard.includes(part), part + ' in ' + heard);
  },

  async 'a module that throws while it loads'() {
    const p = await open(island('1', 'Fine', { n: 0 }, '<button data-pe-e="1">+</button><b><!--pe:t:0-->0<!--/pe:t:0--></b>'),
      "__lyn.register('Fine', { events: [{ el: 1, event: 'click', fn: (s) => { s.n++; } }], texts: { 0: (s) => s.n } });",
      { broken: "__lyn.extend('odd', () => { throw new Error('no module'); });" });
    p.$('button').click();
    await p.settle();
    assert.strictEqual(p.$('b').textContent, '1');
    assert.deepStrictEqual(p.said, ['null: no module']);
  },

  async 'rows that move keep the focus'() {
    const row = JSON.stringify({ tree: ['li', {}, ['input', {}]], parts: [[[], 0, 'title']], events: null });
    const orders = ['bca', 'cab', 'acb', 'dcba', 'xaybzc', 'cxb', 'abc'];
    for (const [kind, code] of [
      ['markup', "0: (s) => __pe.h('ul', null, s.keys.split('').map((k) => __pe.h('li', { key: k, title: k }, __pe.h('input', null))))"],
      ['templates', `0: (s) => __pe.l(${JSON.stringify(row)}, s.keys.split(''), (k) => k, (k, v, i) => { v[i] = k; }, [], null, null)`],
    ]) {
      for (const focused of ['a', 'b', 'c']) {
        const p = await open(island('1', 'List', { keys: 'abc' }, kind === 'markup' ? block() : '<ul>' + block() + '</ul>'), `__lyn.register('List', { blocks: { ${code} } });`);
        await p.set('[data-pe-id]', (s) => { s.keys = 'abcd'; });
        const input = p.$('li[title="' + focused + '"] input');
        input.value = 'typing';
        input.focus();
        input.setSelectionRange(2, 4);
        for (const keys of orders) {
          await p.set('[data-pe-id]', (s) => { s.keys = keys; });
          assert.strictEqual([...p.win.document.querySelectorAll('li')].map((li) => li.title).join(''), keys, kind);
          if (!keys.includes(focused)) { assert.strictEqual(p.win.document.activeElement, p.win.document.body, 'nothing else takes the focus of a row that is gone'); break; }
          assert.strictEqual(p.win.document.activeElement, input, `${kind}: ${focused} in ${keys}`);
          assert.deepStrictEqual([input.value, input.selectionStart, input.selectionEnd], ['typing', 2, 4]);
        }
        assert.deepStrictEqual(p.said, []);
      }
    }
  },
};

(async () => {
  let bad = 0;
  const only = process.argv[2];
  for (const [name, run] of Object.entries(cases)) {
    if (only && !name.includes(only)) continue;
    try { await run(); console.log(name + ': ok'); } catch (e) { bad++; console.log(name + ': ' + (e.stack || e)); }
  }
  process.exit(bad ? 1 : 0);
})();
