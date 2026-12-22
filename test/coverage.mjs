// How many lines of the framework the tests ran, and an error when that is less than the least that CI takes.
//
//   swift test --enable-code-coverage && node test/coverage.mjs "$(swift test --show-codecov-path)" 80
import fs from 'node:fs';

const [file, least = '0'] = process.argv.slice(2);
const rows = JSON.parse(fs.readFileSync(file, 'utf8')).data[0].files
  .filter(f => f.filename.includes('/Sources/LynSwift/'))
  .map(f => ({ name: f.filename.split('/Sources/LynSwift/')[1], ...f.summary.lines }))
  .sort((a, b) => a.name.localeCompare(b.name));
const sum = key => rows.reduce((n, r) => n + r[key], 0);
for (const r of rows) console.log(`${r.percent.toFixed(2).padStart(6)}%  ${String(r.covered).padStart(5)}/${String(r.count).padEnd(5)}  ${r.name}`);
const percent = 100 * sum('covered') / sum('count');
console.log(`\nSources/LynSwift: ${sum('covered')} of ${sum('count')} lines, ${percent.toFixed(2)}% (the least is ${least}%)`);
if (!rows.length || percent < Number(least)) { console.error('::error::Too few lines are tested'); process.exit(1); }
