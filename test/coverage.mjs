// How many lines of Sources/LynSwift the tests run, after `swift test --enable-code-coverage`: `node test/coverage.mjs`.
//
// Reads the report that SwiftPM writes (.build/debug/codecov/LynSwift.json) and fails under the minimum.
//
//   --files <path>...  the lines of these files of Sources/LynSwift (e.g. Lsp/LspServer.swift)
import { readFileSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';

// Percent of the lines that must run: today's, rounded down
const MINIMUM = 86.5;

const root = resolve(import.meta.dirname, '..');
const sources = join(root, 'Sources', 'LynSwift');
const report = JSON.parse(readFileSync(join(root, '.build', 'debug', 'codecov', 'LynSwift.json'), 'utf8'));
const files = new Map();
for (const f of report.data.flatMap(d => d.files)) {
  const name = relative(sources, f.filename);
  if (name.startsWith('..')) continue;
  const lines = f.summary.lines;
  files.set(name, { count: lines.count, covered: lines.covered });
}
if (files.size === 0) {
  console.error('No file of Sources/LynSwift in the report: run swift test --enable-code-coverage first');
  process.exit(1);
}
const percent = ({ count, covered }) => (count ? (100 * covered) / count : 0);
const line = (what, l) => console.log(`${percent(l).toFixed(2).padStart(6)}%  ${String(l.covered).padStart(5)} of ${String(l.count).padEnd(5)}  ${what}`);

const asked = process.argv.indexOf('--files');
if (asked >= 0) for (const name of process.argv.slice(asked + 1)) line(name, files.get(name) ?? { count: 0, covered: 0 });

const all = [...files.values()].reduce((a, l) => ({ count: a.count + l.count, covered: a.covered + l.covered }), { count: 0, covered: 0 });
line(`Sources/LynSwift (at least ${MINIMUM}%)`, all);
if (percent(all) < MINIMUM) {
  console.error(`Coverage is under ${MINIMUM}%`);
  process.exit(1);
}
