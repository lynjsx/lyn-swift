// Swift standard library & Lyn helpers available in browser-compiled expressions & handlers.
// Tree-shaken per page into __pe.swift.extend(...) via runtime/dist/swift.json.
(({ php, global, raw, isPlainObject, isArrayLike, valuesOf, entriesOf, keysOf, utf8Length, setKey, delKey }) => {
  function toStr(v) {
    if (v === null || v === undefined) return '';
    if (typeof v === 'boolean') return v ? 'true' : 'false';
    return String(v);
  }

  function toNum(v) {
    const n = Number(v);
    return Number.isNaN(n) ? 0 : n;
  }

  function zState() {
    if (!global.__lynZ) {
      global.__lynZ = {
        layers: {
          base: 0,
          sticky: 100,
          dropdown: 200,
          overlay: 300,
          drawer: 400,
          modal: 500,
          popover: 600,
          toast: 700,
          tooltip: 800
        },
        stacks: {}
      };
    }
    return global.__lynZ;
  }

  function permList() {
    if (Array.isArray(global.__lyn_permissions)) return global.__lyn_permissions;
    if (typeof document !== 'undefined' && typeof document.querySelector === 'function') {
      const meta = document.querySelector('meta[name="lyn-permissions"]');
      const rawVal = meta ? (meta.getAttribute('content') || '') : '';
      if (global.__lyn_perm_raw === rawVal && Array.isArray(global.__lyn_perm_cache)) {
        return global.__lyn_perm_cache;
      }
      global.__lyn_perm_raw = rawVal;
      try {
        const parsed = rawVal ? JSON.parse(rawVal) : [];
        global.__lyn_perm_cache = Array.isArray(parsed) ? parsed : [];
        return global.__lyn_perm_cache;
      } catch (_) {
        global.__lyn_perm_cache = [];
        return [];
      }
    }
    return [];
  }

  function permMatch(grant, needle) {
    if (grant === '*' || grant === needle) return true;
    if (grant.endsWith('.*')) return needle.startsWith(grant.slice(0, -1));
    if (grant.endsWith(':*')) return needle.startsWith(grant.slice(0, -1));
    return false;
  }

  return {
    // --- Core / Conversion / Safety ---
    str(v) {
      return toStr(v);
    },
    intVal(v) {
      return Math.trunc(toNum(v));
    },
    doubleVal(v) {
      return toNum(v);
    },
    boolVal(v) {
      if (v === false || v === null || v === undefined || v === '' || v === 0 || v === '0') return false;
      if (Array.isArray(raw(v))) return raw(v).length > 0;
      return Boolean(v);
    },
    truthy(v) {
      return php.boolVal(v);
    },
    nilCoalesce(a, b) {
      return a === null || a === undefined ? b : a;
    },
    safeGet(obj, key, fallback) {
      if (obj === null || obj === undefined) return fallback === undefined ? null : fallback;
      const k = String(key);
      if (k === '__proto__' || k === 'constructor' || k === 'prototype') return fallback === undefined ? null : fallback;
      const r = raw(obj);
      if (Array.isArray(r)) {
        const idx = Math.trunc(toNum(key));
        return idx >= 0 && idx < r.length ? obj[idx] : (fallback === undefined ? null : fallback);
      }
      if (Object.prototype.hasOwnProperty.call(r, k)) {
        const val = obj[k];
        return val === undefined ? (fallback === undefined ? null : fallback) : val;
      }
      return fallback === undefined ? null : fallback;
    },
    safeSet(obj, key, value) {
      if (obj === null || obj === undefined) return obj;
      const k = String(key);
      if (k === '__proto__' || k === 'constructor' || k === 'prototype') return obj;
      setKey(obj, k, value);
      return obj;
    },
    dict(...pairs) {
      const out = {};
      for (let i = 0; i + 1 < pairs.length; i += 2) {
        const k = String(pairs[i]);
        if (k === '__proto__' || k === 'constructor' || k === 'prototype') continue;
        out[k] = pairs[i + 1];
      }
      return out;
    },

    // --- What compiled Swift code calls (Sources/LynSwift/Compiler/BrowserCode.swift) ---
    // Swift stops a program at an integer overflow, an index out of range or a nil that isn't there. Here the
    // handler or the update stops, with an error in the console, and the page keeps what it shows.
    swInt(n) {
      if (!Number.isSafeInteger(n)) throw new RangeError('Integer past 2^53, which the browser can not hold: ' + n);
      return n;
    },
    swDiv(a, b) {
      if (b === 0) throw new RangeError('Division by zero');
      return Math.trunc(a / b) + 0;
    },
    swMod(a, b) {
      if (b === 0) throw new RangeError('Division by zero');
      return (a % b) + 0;
    },
    swTrunc(n) {
      if (!Number.isFinite(n)) throw new RangeError('Int() of ' + n);
      return php.swInt(Math.trunc(n) + 0);
    },
    swRound(n) {
      const a = Math.abs(n);
      const t = Math.trunc(a);
      return Math.sign(n) * (a - t >= 0.5 ? t + 1 : t);
    },
    swDouble(n) {
      if (Number.isNaN(n)) return 'nan';
      if (!Number.isFinite(n)) return n < 0 ? '-inf' : 'inf';
      if (Object.is(n, -0)) return '-0.0';
      const a = Math.abs(n);
      if (n !== 0 && (a < 0.0001 || a > 9007199254740992)) {
        const [m, e] = n.toExponential().split('e');
        const x = Math.abs(Number(e));
        return m + 'e' + (e[0] === '-' ? '-' : '+') + (x < 10 ? '0' + x : x);
      }
      const s = String(n);
      return s.includes('.') ? s : s + '.0';
    },
    swText(v) {
      if (v === null || v === undefined) return '';
      if (typeof v === 'number') return Number.isInteger(v) && Math.abs(v) < 1e15 ? String(v) : php.swDouble(v);
      if (typeof v === 'object') return php.json(v);
      return String(v);
    },
    swSame(a, b) {
      if (a === b) return true;
      if (a === null || a === undefined || b === null || b === undefined) return (a ?? null) === (b ?? null);
      if (typeof a === 'string' && typeof b === 'string') return a.normalize() === b.normalize();
      if (typeof a !== 'object' || typeof b !== 'object') return false;
      const x = raw(a), y = raw(b);
      if (Array.isArray(x) !== Array.isArray(y)) return false;
      if (Array.isArray(x)) return x.length === y.length && x.every((v, i) => php.swSame(v, y[i]));
      const k = Object.keys(x);
      return k.length === Object.keys(y).length && k.every((n) => Object.prototype.hasOwnProperty.call(y, n) && php.swSame(x[n], y[n]));
    },
    swOrder(a, b) {
      const x = Array.from(a.normalize()), y = Array.from(b.normalize());
      for (let i = 0; i < x.length && i < y.length; i++) {
        if (x[i] !== y[i]) return x[i].codePointAt(0) - y[i].codePointAt(0);
      }
      return x.length - y.length;
    },
    swChars(s) {
      if (/^[\x00-\x0c\x0e-\x7f]*$/.test(s)) return s.split('');
      if (typeof Intl === 'object' && Intl.Segmenter) return Array.from(new Intl.Segmenter('en', { granularity: 'grapheme' }).segment(s), (x) => x.segment);
      return Array.from(s);
    },
    swLength(s) {
      return php.swChars(s).length;
    },
    swAt(v, i) {
      if (i < 0 || i >= v.length) throw new RangeError('Index out of range: ' + i + ' of ' + v.length);
      return v[i];
    },
    swGet(o, k) {
      if (o === null || o === undefined) return null;
      const r = raw(o);
      if (Array.isArray(r)) return Number.isInteger(k) && k >= 0 && k < r.length ? o[k] : null;
      return typeof r === 'object' && Object.prototype.hasOwnProperty.call(r, k) ? o[k] ?? null : null;
    },
    swSet(o, k, v) {
      if (v === null && (o === null || o === undefined)) return o;
      const r = raw(o) ?? {};
      // A LynValue: a text key for what is no object sets nothing and says so, as on the server
      if (typeof r !== 'object' || (typeof k === 'string' && Array.isArray(r))) {
        console.error('LynValue: this isn\'t an object, so "' + k + '" isn\'t set');
        return o;
      }
      if (Array.isArray(r)) {
        if (k < 0 || k >= r.length) throw new RangeError('Index out of range: ' + k + ' of ' + r.length);
        const list = r.slice();
        list[k] = v;
        return list;
      }
      const out = {};
      for (const n of keysOf(r)) if (String(n) !== String(k)) setKey(out, n, r[n]);
      if (v === null) return out;
      if (!Object.prototype.hasOwnProperty.call(r, k)) {
        setKey(out, k, v);
        return out;
      }
      const same = {};
      for (const n of keysOf(r)) setKey(same, n, String(n) === String(k) ? v : r[n]);
      return same;
    },
    swInsert(a, i, v) {
      if (i < 0 || i > a.length) throw new RangeError('Index out of range: ' + i);
      const out = raw(a).slice();
      out.splice(i, 0, v);
      return out;
    },
    swRemove(a, i) {
      if (i < 0 || i >= a.length) throw new RangeError('Index out of range: ' + i);
      const out = raw(a).slice();
      out.splice(i, 1);
      return out;
    },
    swUnwrap(v) {
      if (v === null || v === undefined) throw new TypeError('Unexpectedly found nil while unwrapping an Optional value');
      return v;
    },
    swRange(a, b, closed) {
      const end = closed ? b : b - 1;
      if (b < a) throw new RangeError('Range requires lowerBound <= upperBound');
      const out = [];
      for (let i = a; i <= end; i++) out.push(i);
      return out;
    },
    swIndexOf(a, v) {
      for (let i = 0; i < a.length; i++) if (php.swSame(a[i], v)) return i;
      return -1;
    },
    swAs(v, kind) {
      if (kind === 'array') return Array.isArray(raw(v)) ? v : null;
      if (kind === 'int') return Number.isInteger(v) ? v : null;
      return typeof v === kind ? v : null;
    },
    swParseInt(s) {
      return /^[+-]?\d+$/.test(s) && Number.isSafeInteger(Number(s)) ? Number(s) + 0 : null;
    },
    swParseDouble(s) {
      return /^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$/.test(s) ? Number(s) : null;
    },
    swFixed(n, d) {
      // As C's printf: a tie goes to the even digit
      const scaled = Math.abs(n) * Math.pow(10, d);
      if (d < 16 && scaled < 4503599627370496 && scaled % 1 === 0.5 && scaled / Math.pow(10, d) === Math.abs(n)) {
        const even = 2 * Math.round(scaled / 2);
        return (n < 0 ? '-' : '') + (even / Math.pow(10, d)).toFixed(d);
      }
      return (Object.is(n, -0) ? '-' : '') + (Math.abs(n) >= 1e21 ? BigInt(n).toString() + (d ? '.' + '0'.repeat(d) : '') : n.toFixed(d));
    },
    swFormat(format, ...args) {
      let i = 0;
      return format.replace(/%(?:%|(0?)(\d*)(?:\.(\d+))?l?([dfxX@]))/g, (m, zero, width, digits, kind) => {
        if (m === '%%') return '%';
        const v = args[i++];
        let s = kind === 'f' ? php.swFixed(v, digits === undefined ? 6 : Number(digits))
          : kind === 'd' ? String(v) : kind === '@' ? String(v) : kind === 'x' ? v.toString(16) : v.toString(16).toUpperCase();
        const w = Number(width || 0);
        if (s.length < w) s = zero ? (s[0] === '-' ? '-' : '') + s.replace('-', '').padStart(w - (s[0] === '-' ? 1 : 0), '0') : s.padStart(w);
        return s;
      });
    },
    swTrim(s, lines) {
      return s.replace(lines ? /^[\s\u0085\u200b]+|[\s\u0085\u200b]+$/g : /^[^\S\r\n\u2028\u2029]+|[^\S\r\n\u2028\u2029]+$/g, '');
    },
    swReplace(s, a, b) {
      return a === '' ? s : s.split(a).join(b);
    },
    swComponents(s, sep) {
      return sep === '' ? [s] : s.split(sep);
    },
    swPrefix(v, n) {
      return typeof v === 'string' ? php.swChars(v).slice(0, n).join('') : v.slice(0, n);
    },
    swSuffix(v, n) {
      const a = typeof v === 'string' ? php.swChars(v) : v;
      const out = a.slice(Math.max(0, a.length - n));
      return typeof v === 'string' ? out.join('') : out;
    },
    swDropFirst(v, n) {
      return typeof v === 'string' ? php.swChars(v).slice(n).join('') : v.slice(n);
    },
    swDropLast(v, n) {
      const a = typeof v === 'string' ? php.swChars(v) : v;
      const out = a.slice(0, Math.max(0, a.length - n));
      return typeof v === 'string' ? out.join('') : out;
    },

    // --- Collection / Sequence ---
    count(v) {
      if (v === null || v === undefined) return 0;
      if (typeof v === 'string') return Array.from(v).length;
      const r = raw(v);
      if (Array.isArray(r)) return r.length;
      if (isPlainObject(r)) return Object.keys(r).length;
      return 0;
    },
    len(v) {
      return php.count(v);
    },
    utf8Count(v) {
      return utf8Length(toStr(v));
    },
    isEmpty(v) {
      return php.count(v) === 0;
    },
    first(v) {
      const r = raw(v);
      if (Array.isArray(r)) return r.length > 0 ? v[0] : null;
      if (typeof v === 'string') return v.length > 0 ? Array.from(v)[0] : null;
      return null;
    },
    last(v) {
      const r = raw(v);
      if (Array.isArray(r)) return r.length > 0 ? v[r.length - 1] : null;
      if (typeof v === 'string') {
        const chars = Array.from(v);
        return chars.length > 0 ? chars[chars.length - 1] : null;
      }
      return null;
    },
    append(arr, ...items) {
      const r = raw(arr);
      const out = Array.isArray(r) ? r.slice() : [];
      out.push(...items);
      return out;
    },
    concat(a, b) {
      const ra = raw(a), rb = raw(b);
      if (Array.isArray(ra)) return ra.concat(Array.isArray(rb) ? rb : [rb]);
      return toStr(ra) + toStr(rb);
    },
    slice(v, start, end) {
      if (typeof v === 'string') return Array.from(v).slice(start, end).join('');
      const r = raw(v);
      if (Array.isArray(r)) return r.slice(start, end);
      return [];
    },
    prefix(v, n) {
      return php.slice(v, 0, Math.max(0, Math.trunc(toNum(n))));
    },
    suffix(v, n) {
      const k = Math.max(0, Math.trunc(toNum(n)));
      if (k === 0) return typeof v === 'string' ? '' : [];
      return php.slice(v, -k);
    },
    dropFirst(v, n = 1) {
      return php.slice(v, Math.max(0, Math.trunc(toNum(n))));
    },
    dropLast(v, n = 1) {
      const len = php.count(v);
      const keep = Math.max(0, len - Math.max(0, Math.trunc(toNum(n))));
      return php.slice(v, 0, keep);
    },
    map(arr, fn) {
      const r = raw(arr);
      if (!Array.isArray(r)) return valuesOf(arr).map(fn);
      return r.map((item, idx) => fn(arr[idx], idx));
    },
    compactMap(arr, fn) {
      const out = [];
      const mapped = php.map(arr, fn);
      for (const v of mapped) if (v !== null && v !== undefined) out.push(v);
      return out;
    },
    filter(arr, fn) {
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      return list.filter((item, idx) => Boolean(fn(Array.isArray(r) ? arr[idx] : item, idx)));
    },
    reduce(arr, initial, fn) {
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      let acc = initial;
      for (let i = 0; i < list.length; i++) acc = fn(acc, Array.isArray(r) ? arr[i] : list[i], i);
      return acc;
    },
    sorted(arr, cmp) {
      const r = raw(arr);
      const copy = Array.isArray(r) ? r.slice() : valuesOf(arr).slice();
      if (typeof cmp === 'function') {
        copy.sort((a, b) => {
          const res = cmp(a, b);
          if (typeof res === 'boolean') return res ? -1 : (cmp(b, a) ? 1 : 0);
          return Number(res) || 0;
        });
      } else {
        copy.sort((a, b) => {
          if (typeof a === 'number' && typeof b === 'number') return a - b;
          return toStr(a).localeCompare(toStr(b));
        });
      }
      return copy;
    },
    reversed(v) {
      if (typeof v === 'string') return Array.from(v).reverse().join('');
      const r = raw(v);
      return Array.isArray(r) ? r.slice().reverse() : valuesOf(v).reverse();
    },
    contains(haystack, needle) {
      if (typeof haystack === 'string') return haystack.includes(toStr(needle));
      const r = raw(haystack);
      if (Array.isArray(r)) {
        if (typeof needle === 'function') return r.some(needle);
        return r.some((x) => x === needle || (x != null && needle != null && String(x) === String(needle)));
      }
      if (isPlainObject(r)) return Object.prototype.hasOwnProperty.call(r, toStr(needle));
      return false;
    },
    firstIndex(arr, needle) {
      const r = raw(arr);
      if (!Array.isArray(r)) return null;
      const idx = typeof needle === 'function' ? r.findIndex(needle) : r.indexOf(needle);
      return idx >= 0 ? idx : null;
    },
    unique(arr) {
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      const seen = new Set();
      const out = [];
      for (const item of list) {
        const key = typeof item === 'object' && item !== null ? JSON.stringify(item) : (typeof item + ':' + String(item));
        if (!seen.has(key)) {
          seen.add(key);
          out.push(item);
        }
      }
      return out;
    },
    keys(obj) {
      return keysOf(obj);
    },
    values(obj) {
      return valuesOf(obj);
    },
    entries(obj) {
      return entriesOf(obj);
    },
    merge(a, b) {
      const ra = raw(a), rb = raw(b);
      if (Array.isArray(ra) && Array.isArray(rb)) return ra.concat(rb);
      const out = Object.assign({}, isPlainObject(ra) ? ra : {});
      if (isPlainObject(rb)) {
        for (const k of Object.keys(rb)) {
          if (k === '__proto__' || k === 'constructor' || k === 'prototype') continue;
          out[k] = rb[k];
        }
      }
      return out;
    },
    range(start, end, closed = true) {
      const s = Math.trunc(toNum(start));
      const e = Math.trunc(toNum(end));
      const out = [];
      if (closed) {
        for (let i = s; i <= e; i++) out.push(i);
      } else {
        for (let i = s; i < e; i++) out.push(i);
      }
      return out;
    },
    sum(arr) {
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      let total = 0;
      for (const v of list) total += toNum(v);
      return total;
    },
    chunk(arr, size) {
      const n = Math.max(1, Math.trunc(toNum(size)));
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      const out = [];
      for (let i = 0; i < list.length; i += n) out.push(list.slice(i, i + n));
      return out;
    },
    pluck(arr, key) {
      const r = raw(arr);
      if (!Array.isArray(r)) return [];
      return r.map((row) => php.safeGet(row, key, null));
    },

    // --- Strings & Formatting ---
    lowercased(s) {
      return toStr(s).toLowerCase();
    },
    uppercased(s) {
      return toStr(s).toUpperCase();
    },
    capitalized(s) {
      return toStr(s).replace(/\b\w/g, (c) => c.toUpperCase());
    },
    trim(s) {
      return toStr(s).trim();
    },
    trimStart(s) {
      return toStr(s).trimStart();
    },
    trimEnd(s) {
      return toStr(s).trimEnd();
    },
    hasPrefix(s, p) {
      return toStr(s).startsWith(toStr(p));
    },
    hasSuffix(s, suf) {
      return toStr(s).endsWith(toStr(suf));
    },
    replacing(s, of, withStr) {
      return toStr(s).split(toStr(of)).join(toStr(withStr));
    },
    split(s, sep) {
      const str = toStr(s);
      const delimiter = toStr(sep);
      if (delimiter === '') return Array.from(str);
      return str.split(delimiter);
    },
    joined(arr, sep = '') {
      const r = raw(arr);
      const list = Array.isArray(r) ? r : valuesOf(arr);
      return list.map(toStr).join(toStr(sep));
    },
    repeating(s, count) {
      const n = Math.max(0, Math.trunc(toNum(count)));
      return toStr(s).repeat(n);
    },
    padLeft(s, width, ch = ' ') {
      return toStr(s).padStart(Math.max(0, Math.trunc(toNum(width))), toStr(ch) || ' ');
    },
    padRight(s, width, ch = ' ') {
      return toStr(s).padEnd(Math.max(0, Math.trunc(toNum(width))), toStr(ch) || ' ');
    },
    formatNumber(n, decimals = 0, decSep = '.', thousandsSep = ',') {
      if (typeof n === 'number' && !Number.isFinite(n)) return php.swDouble(n);
      const d = Math.max(0, Math.min(20, Math.trunc(toNum(decimals))));
      const [whole, part] = php.swFixed(toNum(n), d).split('.');
      const out = whole.replace(/\B(?=(\d{3})+(?!\d))/g, thousandsSep);
      return part === undefined ? out : out + decSep + part;
    },
    number_format(n, decimals = 0, decSep = '.', thousandsSep = ',') {
      return php.formatNumber(n, decimals, decSep, thousandsSep);
    },
    encodeURIComponent(s) {
      return encodeURIComponent(toStr(s));
    },
    decodeURIComponent(s) {
      try { return decodeURIComponent(toStr(s)); } catch (_) { return toStr(s); }
    },
    escapeHtml(s) {
      return toStr(s)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
    },
    nl2br(s) {
      return toStr(s).replace(/\r\n|\r|\n/g, '<br />\n');
    },
    jsonEncode(v) {
      return JSON.stringify(raw(v));
    },
    jsonDecode(s) {
      try { return JSON.parse(toStr(s)); } catch (_) { return null; }
    },

    // --- Math & Time ---
    min(...args) {
      const vals = args.length === 1 && Array.isArray(raw(args[0])) ? raw(args[0]) : args;
      if (vals.length === 0) return 0;
      return Math.min(...vals.map(toNum));
    },
    max(...args) {
      const vals = args.length === 1 && Array.isArray(raw(args[0])) ? raw(args[0]) : args;
      if (vals.length === 0) return 0;
      return Math.max(...vals.map(toNum));
    },
    clamp(v, lo, hi) {
      return Math.min(toNum(hi), Math.max(toNum(lo), toNum(v)));
    },
    abs(v) {
      return Math.abs(toNum(v));
    },
    round(v, precision = 0) {
      const p = Math.pow(10, Math.trunc(toNum(precision)));
      return Math.round(toNum(v) * p) / p;
    },
    floor(v) {
      return Math.floor(toNum(v));
    },
    ceil(v) {
      return Math.ceil(toNum(v));
    },
    sqrt(v) {
      return Math.sqrt(toNum(v));
    },
    pow(a, b) {
      return Math.pow(toNum(a), toNum(b));
    },
    ceilDiv(a, b) {
      const d = Math.trunc(toNum(b));
      return d <= 0 ? 0 : Math.ceil(Math.trunc(toNum(a)) / d);
    },
    now() {
      return Math.floor(Date.now() / 1000);
    },

    // --- Z-Index Layer Manager (exact parity with Sources/LynSwift/Ui/ZIndex.swift) ---
    z_index(layer = 'base', offset = 0) {
      const st = zState();
      const base = Object.prototype.hasOwnProperty.call(st.layers, layer) ? st.layers[layer] : 0;
      return base + Math.trunc(toNum(offset));
    },
    zIndex(layer = 'base', offset = 0) {
      return php.z_index(layer, offset);
    },
    z_index_next(layer = 'modal') {
      const st = zState();
      const base = Object.prototype.hasOwnProperty.call(st.layers, layer) ? st.layers[layer] : 500;
      const stack = st.stacks[layer] || (st.stacks[layer] = []);
      const top = stack.length > 0 ? Math.max(...stack) : base;
      const next = top + 1;
      stack.push(next);
      return next;
    },
    zIndexNext(layer = 'modal') {
      return php.z_index_next(layer);
    },
    z_index_current(layer = 'modal') {
      const st = zState();
      const base = Object.prototype.hasOwnProperty.call(st.layers, layer) ? st.layers[layer] : 500;
      const stack = st.stacks[layer];
      return stack && stack.length > 0 ? Math.max(...stack) : base;
    },
    zIndexCurrent(layer = 'modal') {
      return php.z_index_current(layer);
    },
    z_index_release(layer, value) {
      const st = zState();
      const stack = st.stacks[layer];
      if (!stack || stack.length === 0) return false;
      const idx = stack.lastIndexOf(Math.trunc(toNum(value)));
      if (idx === -1) return false;
      stack.splice(idx, 1);
      return true;
    },
    zIndexRelease(layer, value) {
      return php.z_index_release(layer, value);
    },

    // --- Granular RBAC Permissions (exact parity with Sources/LynSwift/Permissions/Permissions.swift) ---
    is_allowed(permission) {
      const expr = toStr(permission).trim().toLowerCase();
      if (!expr) return false;
      const grants = permList().map((g) => toStr(g).trim().toLowerCase()).filter(Boolean);
      if (grants.length === 0) return false;
      const needed = expr.split(/[|,]/).map((s) => s.trim()).filter(Boolean);
      if (needed.length === 0) return false;
      for (const n of needed) {
        for (const g of grants) {
          if (permMatch(g, n)) return true;
        }
      }
      return false;
    },
    isAllowed(permission) {
      return php.is_allowed(permission);
    }
  };
})
