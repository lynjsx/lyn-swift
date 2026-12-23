// A Redis and some mail servers for the tests: node fake-servers.js <folder with cert.pem and key.pem>
// Prints {"redis":port,"rediss":port,"starttls":port,"ssl":port,"bare":port,"early":port}, and ends with its stdin.
'use strict';
const fs = require('node:fs'), net = require('node:net'), tls = require('node:tls');
const dir = process.argv[2];
const pem = { cert: fs.readFileSync(`${dir}/cert.pem`), key: fs.readFileSync(`${dir}/key.pem`) };
const heard = []; // what the mail servers were told; the fake Redis gives it for HEARD

const data = new Map(); // key -> [text, ends at]; a sorted set's text is a list of [score, member]
const bulk = (s) => (s == null ? '$-1\r\n' : `$${Buffer.byteLength(s)}\r\n${s}\r\n`);
const list = (a) => `*${a.length}\r\n${a.map(bulk).join('')}`;
let asked = 0; // commands since the last ASKED
function redis(args, c) {
  const [name, key] = [args[0].toUpperCase(), args[1]];
  for (const [k, v] of data) if (v[1] && v[1] <= Date.now()) data.delete(k);
  if (name === 'AUTH') { c.in = args.at(-1) === 'secret' && (args.length === 2 || args[1] === 'app'); return c.in ? '+OK\r\n' : '-WRONGPASS no\r\n'; }
  if (!c.in) return '-NOAUTH Authentication required.\r\n';
  if (name === 'ASKED') { const n = asked; asked = 0; return `:${n}\r\n`; }
  asked++;
  switch (name) {
    case 'SELECT': return '+OK\r\n';
    case 'CONNECTIONS': return `:${connections}\r\n`;
    case 'HEARD': return list(heard.splice(0));
    case 'DROP': c.sock.destroy(); return '';
    case 'ODD': return '*3\r\n:1\r\n-ERR inside\r\n$2\r\nok\r\n';
    case 'GET': return bulk(data.get(key)?.[0]);
    case 'SET': {
      if (args.includes('XX') && !data.has(key)) return bulk(null);
      const ex = args.indexOf('EX');
      data.set(key, [args[2], ex > 0 ? Date.now() + args[ex + 1] * 1000 : 0]);
      return '+OK\r\n';
    }
    case 'DEL': { let n = 0; for (const k of args.slice(1)) n += data.delete(k) ? 1 : 0; return `:${n}\r\n`; }
    case 'INCR': { const n = +(data.get(key)?.[0] ?? 0) + 1; data.set(key, [String(n), 0]); return `:${n}\r\n`; }
    case 'EVAL': { // Live's two scripts, the only ones that this knows, step by step (the Linux job has a real Redis)
      const [, script, count, ...rest] = args, keys = rest.slice(0, +count), argv = rest.slice(+count);
      if (script.includes("redis.call('PUBLISH', KEYS[3], event)") && keys.length === 3 && argv.length === 4) {
        const [json, most, seconds, clock] = argv, id = Math.max(+(data.get(keys[0])?.[0] ?? 0) + 1, +clock);
        data.set(keys[0], [String(id), 0]);
        data.set(keys[1], [[...(data.get(keys[1])?.[0] ?? []), [id, `{"id":${id},${json.slice(1)}`]].slice(-most), Date.now() + seconds * 1000]);
        return `:${id}\r\n`;
      }
      if (script.includes("redis.call('ZRANGEBYSCORE', KEYS[i], '(' .. ARGV[1]") && argv.length === 2) {
        const after = (k) => (data.get(k)?.[0] ?? []).filter((e) => e[0] > +argv[0]).slice(0, +argv[1]).map((e) => e[1]);
        return `*${keys.length}\r\n${bulk(data.get(keys[0])?.[0])}${keys.slice(1).map((k) => list(after(k))).join('')}`;
      }
      return '-ERR unknown script\r\n';
    }
    case 'ZREVRANGE': return list([...(data.get(key)?.[0] ?? [])].reverse().slice(+args[2], +args[3] + 1).map((e) => e[1]));
    case 'ZCARD': return `:${(data.get(key)?.[0] ?? []).length}\r\n`;
    case 'TTL': { const v = data.get(key); return `:${!v ? -2 : v[1] ? Math.ceil((v[1] - Date.now()) / 1000) : -1}\r\n`; }
    case 'STRLEN': return `:${Buffer.byteLength(data.get(key)?.[0] ?? '')}\r\n`;
    case 'SCAN': { // two steps; a name can come twice, as in Redis
      const like = new RegExp('^' + args[3].replace(/\\(.)|([.+^${}()|])|\*/gs, (_, e, s) => (e ?? s ? '\\' + (e ?? s) : '.*')) + '$', 's');
      const names = [...data.keys()].filter((k) => like.test(k)), first = args[1] === '0';
      return `*2\r\n${bulk(first ? '7' : '0')}${list(first ? names.slice(0, names.length >> 1) : names)}`;
    }
    default: return `-ERR unknown command '${args[0]}'\r\n`;
  }
}
let connections = 0;
function serveRedis(sock) {
  const c = { in: false, sock }; let buf = Buffer.alloc(0); connections++;
  sock.on('error', () => {}).on('data', (d) => {
    buf = Buffer.concat([buf, d]);
    for (;;) {
      let at = 0; const args = [];
      const line = () => { const e = buf.indexOf('\r\n', at); if (e < 0) return null; const s = buf.toString('utf8', at, e); at = e + 2; return s; };
      const n = line(); if (n === null) return;
      for (let i = 0; i < +n.slice(1); i++) {
        const l = line(); if (l === null || buf.length < at + +l.slice(1) + 2) return;
        args.push(buf.toString('utf8', at, at + +l.slice(1))); at += +l.slice(1) + 2;
      }
      buf = buf.subarray(at); sock.write(redis(args, c));
    }
  });
}

// kind: starttls (offers and does it), ssl (encrypted already), bare (doesn't offer it), early (talks before the handshake),
// rude (bare, and hangs up instead of an answer to QUIT)
function serveSmtp(sock, kind, again = false) {
  let text = '', mail = false; const safe = kind === 'ssl' || again;
  const on = (d) => {
    text += d;
    for (let e; (e = text.indexOf('\r\n')) >= 0;) {
      const l = text.slice(0, e); text = text.slice(e + 2);
      heard.push((safe ? 'tls ' : 'plain ') + l);
      if (mail) { if (l === '.') { mail = false; sock.write('250 queued\r\n'); } continue; }
      if (l.startsWith('EHLO')) sock.write(safe ? '250-me\r\n250 AUTH PLAIN\r\n' : kind === 'bare' || kind === 'rude' ? '250 me\r\n' : '250-me\r\n250 STARTTLS\r\n');
      else if (l === 'STARTTLS') {
        sock.off('data', on);
        sock.write(kind === 'early' ? '220 go\r\n250 injected\r\n' : '220 go\r\n', () => {
          if (kind === 'early') return;
          const t = new tls.TLSSocket(sock, { isServer: true, ...pem }); t.on('error', () => {}); serveSmtp(t, kind, true);
        });
        return;
      } else if (l.startsWith('AUTH')) sock.write(safe ? '235 in\r\n' : '530 not like this\r\n');
      else if (l === 'DATA') { mail = true; sock.write('354 go\r\n'); } else if (l === 'QUIT' && kind === 'rude') sock.destroy(); else if (l === 'QUIT') sock.end('221 bye\r\n'); else sock.write('250 ok\r\n');
    }
  };
  sock.on('error', () => {}).on('data', on);
  if (!again) sock.write('220 hi\r\n');
}

const servers = {
  redis: net.createServer(serveRedis), rediss: tls.createServer(pem, serveRedis),
  starttls: net.createServer((s) => serveSmtp(s, 'starttls')), ssl: tls.createServer(pem, (s) => serveSmtp(s, 'ssl')),
  bare: net.createServer((s) => serveSmtp(s, 'bare')), early: net.createServer((s) => serveSmtp(s, 'early')),
  rude: net.createServer((s) => serveSmtp(s, 'rude')),
};
Promise.all(Object.entries(servers).map(([name, s]) => new Promise((done) => {
  s.on('tlsClientError', () => {}).listen(0, '127.0.0.1', () => done([name, s.address().port]));
}))).then((ports) => console.log(JSON.stringify(Object.fromEntries(ports))));
process.stdin.on('end', () => process.exit(0)).resume();
