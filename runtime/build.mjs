// Minifies the browser runtime into runtime/dist and copies it into Sources/LynSwift/Resources/runtime
// so SwiftPM embeds every runtime asset with zero Node.js dependency at runtime.
import { createHash } from 'node:crypto';
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = dirname(here);
const dist = join(here, 'dist');
const embedded = join(root, 'Sources', 'LynSwift', 'Resources', 'runtime');
const plain = process.argv.includes('--plain');
const FILES = ['lyn', 'nav', 'hmr', 'blocks', 'components', 'context', 'live', 'call', 'server'];
const SERVED = new Set(['lyn', 'nav', 'hmr']);
const OPTIONS = { ecma: 2020, compress: { passes: 2 }, mangle: true, format: { comments: false } };

let minify = null;
if (!plain) {
  try {
    ({ minify } = await import('terser'));
  } catch {
    minify = null;
  }
}

const banner = (name) =>
  `/*! Lyn-Swift runtime${name === 'lyn' ? '' : ': ' + name} | MIT | https://github.com/lynjsx/lyn-swift */\n`;

async function min(code, what) {
  if (!minify) return code;
  try {
    return (await minify(code, OPTIONS)).code;
  } catch (err) {
    throw new Error(`${what}: ${err.message} (line ${err.line}, col ${err.col})`);
  }
}

function parseSwiftStdlib(source) {
  const params = /^\(\((\{[^}]*\})\) => \{$/m.exec(source);
  if (!params) throw new Error('swift.js: factory header not found');
  const helpers = {};
  const functions = {};
  let current = null;
  let kind = null;
  for (const line of source.split(/\r?\n/)) {
    if (kind === null) {
      const hm = /^  function ([A-Za-z_]\w*)\(/.exec(line);
      if (hm) {
        kind = 'helper';
        current = hm[1];
        helpers[current] = line;
        continue;
      }
      const fm = /^    ([A-Za-z_]\w*)\(/.exec(line);
      if (fm) {
        kind = 'fn';
        current = fm[1];
        functions[current] = line;
        continue;
      }
    } else if (kind === 'helper') {
      helpers[current] += '\n' + line;
      if (line === '  }') [kind, current] = [null, null];
    } else if (kind === 'fn') {
      functions[current] += '\n' + line;
      if (line === '    },' || line === '    }') [kind, current] = [null, null];
    }
  }
  return { params: params[1], helpers, functions };
}

function needsOf(helpers, functions) {
  const needs = {};
  const all = { ...helpers, ...functions };
  for (const [name, code] of Object.entries(all)) {
    const deps = new Set();
    for (const m of code.matchAll(/\b(?:php|swift)\.([A-Za-z_]\w*)/g)) {
      if (m[1] !== name && m[1] in functions) deps.add(m[1]);
    }
    for (const helper of Object.keys(helpers)) {
      if (helper !== name && new RegExp('(?<![\\w$.])' + helper + '\\b').test(code)) deps.add(helper);
    }
    needs[name] = [...deps];
  }
  return needs;
}

async function buildSwiftJson(source) {
  const { params, helpers, functions } = parseSwiftStdlib(source);
  const out = { params: params.replace(/\s+/g, ''), helpers: {}, functions: {}, needs: needsOf(helpers, functions) };
  for (const [name, code] of Object.entries(helpers)) {
    out.helpers[name] = (await min(code, 'swift.js ' + name)).replace(/;$/, '');
  }
  for (const [name, code] of Object.entries(functions)) {
    const cleaned = code.replace(/,\s*$/, '');
    if (minify) {
      const wrapped = await min('var o = {\n' + cleaned + '\n};', 'swift.js ' + name);
      const m = /^var o=\{([\s\S]*)\};?$/.exec(wrapped);
      if (!m) throw new Error(`swift.js ${name}: unexpected minified shape: ${wrapped.slice(0, 80)}`);
      out.functions[name] = m[1];
    } else {
      out.functions[name] = cleaned.trim();
    }
  }
  return out;
}

async function build() {
  mkdirSync(dist, { recursive: true });
  mkdirSync(embedded, { recursive: true });
  const manifest = { sources: {} };
  const report = [];
  for (const name of [...FILES, 'swift']) {
    const source = readFileSync(join(here, name + '.js'), 'utf8');
    manifest.sources[name + '.js'] = createHash('sha256').update(source).digest('hex');
    if (name === 'swift') {
      const jsonOut = JSON.stringify(await buildSwiftJson(source), null, 1) + '\n';
      writeFileSync(join(dist, 'swift.json'), jsonOut);
      copyFileSync(join(dist, 'swift.json'), join(embedded, 'swift.json'));
      continue;
    }
    const code = (SERVED.has(name) ? banner(name) : '') + (await min(source, name + '.js')) + '\n';
    writeFileSync(join(dist, name + '.js'), code);
    copyFileSync(join(dist, name + '.js'), join(embedded, name + '.js'));
    report.push(`${name}.js ${source.length} -> ${code.length} bytes`);
  }
  writeFileSync(join(dist, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');
  copyFileSync(join(dist, 'manifest.json'), join(embedded, 'manifest.json'));
  console.log(report.join('\n') + `\nswift.json written (minified=${Boolean(minify)})`);
}

await build();
