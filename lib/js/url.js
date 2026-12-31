// URLs (the WHATWG URL Standard): what an address is made of, as the page's
// scripts and links have it.  A host that is not ASCII is idna(2)'s.

const SPECIAL = {'ftp:': '21', 'file:': '', 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443'};
const C0SET = '', FRAGSET = ' "<>`', QUERYSET = ' "#<>', SQUERYSET = ' "#<>\'',
	PATHSET = ' "#<>?`{}^', USERSET = ' "#<>?`{}/:;=@[\\]^|';
const isspecial = (u) => SPECIAL[u.protocol] !== undefined;

// (a Uint8Array of a string, and a string of one)
function utf8(s) { return N.bytes('utf8', s); }
function unutf8(b, start = 0, end = b.length) { return N.bytes('text', start === 0 && end === b.length ? b : b.slice(start, end)); }

const HEX = '0123456789ABCDEF';

// what a part of a URL may not hold as it stands, percent-encoded: the
// host's, as most strings need nothing and every URL asks several times
function pct(s, set) {
	return N.pct(s, set);
}

function unpct(s) {
	if (s.indexOf('%') < 0)
		return s;
	const b = utf8(s), o = [];
	for (let k = 0; k < b.length; k++) {
		if (b[k] === 37 && k + 2 < b.length) {
			const h = parseInt(String.fromCharCode(b[k + 1], b[k + 2]), 16);
			if (!isNaN(h) && /^[0-9a-fA-F]{2}$/.test(String.fromCharCode(b[k + 1], b[k + 2]))) {
				o.push(h);
				k += 2;
				continue;
			}
		}
		o.push(b[k]);
	}
	return unutf8(o);
}

// one of the numbers of an IPv4 address, NaN if it is none
function ipv4num(s) {
	if (s === '')
		return NaN;
	let base = 10;
	if (/^0x/i.test(s)) {
		s = s.slice(2);
		base = 16;
	} else if (s.length > 1 && s[0] === '0') {
		s = s.slice(1);
		base = 8;
	}
	if (s === '')
		return 0;
	return (base === 10 ? /^\d+$/ : base === 16 ? /^[\da-f]+$/i : /^[0-7]+$/).test(s) ? parseInt(s, base) : NaN;
}
// h as it is written if it is an IPv4 address, null if it is a bad one, or h: a name
function ipv4(h) {
	const l = h.split('.');
	if (l.length > 1 && l[l.length - 1] === '')
		l.pop();
	const end = l[l.length - 1];
	if (!/^\d+$/.test(end) && !(/^0x/i.test(end) && ipv4num(end) >= 0))
		return h;
	const n = l.map(ipv4num);
	if (l.length > 4 || n.some((x, k) => x !== x || k < n.length - 1 && x > 255) || n[n.length - 1] >= 256 ** (5 - n.length))
		return null;
	let v = n.pop();
	n.forEach((x, k) => { v += x * 256 ** (3 - k); });
	return [24, 16, 8, 0].map((k) => Math.floor(v / 2 ** k) % 256).join('.');
}
function ipv6(s) {	// as it is written (without the brackets), null if it is none
	let v4 = /^(.*:)([^:]*\.[^:]*)$/.exec(s);
	if (v4) {
		const l = v4[2].split('.');
		if (l.length !== 4 || l.some((x) => !/^(?:0|[1-9]\d{0,2})$/.test(x) || +x > 255))
			return null;
		s = v4[1] + (l[0] * 256 + +l[1]).toString(16) + ':' + (l[2] * 256 + +l[3]).toString(16);
	}
	const parts = s.split('::');
	if (parts.length > 2)
		return null;
	const words = (x) => x === '' ? [] : x.split(':');
	const a = words(parts[0]), b = parts.length > 1 ? words(parts[1]) : null;
	const n = a.length + (b ? b.length : 0);
	if (![...a, ...b || []].every((x) => /^[\da-f]{1,4}$/i.test(x)) || (b ? n > 7 : n !== 8))
		return null;
	const w = [...a, ...new Array(8 - n).fill('0'), ...b || []].map((x) => parseInt(x, 16));
	let at = -1, most = 1;	// (the first longest run of zeros is ::)
	for (let k = 0; k < 8; k++) {
		let j = k;
		while (j < 8 && w[j] === 0)
			j++;
		if (j - k > most)
			[at, most] = [k, j - k];
		if (j > k)
			k = j;
	}
	const hex = (l) => l.map((x) => x.toString(16)).join(':');
	return at < 0 ? hex(w) : hex(w.slice(0, at)) + '::' + hex(w.slice(at + most));
}
function parsehost(h, special) {	// a host as it is written, or null
	if (h.startsWith('[')) {
		const v = h.endsWith(']') ? ipv6(h.slice(1, -1)) : null;
		return v === null ? null : '[' + v + ']';
	}
	if (!special)
		return /[\0\t\n\r #/:<>?@[\\\]^|]/.test(h) ? null : pct(h, C0SET);
	h = unpct(h);
	if (/[^\0-\x7f]/.test(h)) {
		h = N.idna(h);
		if (h === null)
			return null;
	} else
		h = lower(h);
	if (h === '' || /[\0- "#%/:<>?@[\\\]^`{|}\x7f]/.test(h) && /[\0- #%/:<>?@[\\\]^|\x7f]/.test(h))
		return null;
	return ipv4(h);
}

// the path p names from the path at, without its dots.  A file's may begin
// with a drive (C: or C|), which no .. goes above.
function normpath(at, p, file) {
	const out = at === '' ? [] : at.slice(1).split('/'), segs = p.split('/');
	for (let k = 0; k < segs.length; k++) {
		const seg = segs[k], last = k === segs.length - 1;
		const dots = seg.length <= 6 && (seg[0] === '.' || seg[0] === '%') ? seg.replace(/%2e/gi, '.') : '';
		if (dots === '..') {
			if (!(file && out.length === 1 && /^[a-z]:$/i.test(out[0])))
				out.pop();
			if (last)
				out.push('');
		} else if (dots === '.') {
			if (last)
				out.push('');
		} else if (file && !out.length && /^[a-z][:|]$/i.test(seg))
			out.push(seg[0] + ':');
		else
			out.push(pct(seg, PATHSET));
	}
	return '/' + out.join('/');
}
const shorter = (p, file) => file && /^\/[a-z]:$/i.test(p) ? p : p.slice(0, Math.max(0, p.lastIndexOf('/')));	// without its last part

let basestr = null, baseparsed = null;
function parseurl(input, base) {
	if (typeof base === 'string') {
		// the base is the same string from one address to the next
		if (base !== basestr) {
			baseparsed = parseurl(base);
			basestr = base;
		}
		base = baseparsed;
		if (!base)
			return null;
	}
	let s = str(input).toWellFormed();
	if (s.length > 0 && (s.charCodeAt(0) <= 32 || s.charCodeAt(s.length - 1) <= 32))
		s = s.replace(/^[\0- ]+|[\0- ]+$/g, '');
	s = nobreaks(s);
	const u = {protocol: '', username: '', password: '', host: null, port: '', path: '', opaque: false, query: null, fragment: null};
	const h = s.indexOf('#');
	if (h >= 0) {
		u.fragment = pct(s.slice(h + 1), FRAGSET);
		s = s.slice(0, h);
	}
	const m = /^([a-zA-Z][a-zA-Z0-9+.\-]*):/.exec(s);
	let rel = false;
	if (m) {
		u.protocol = lower(m[1]) + ':';
		s = s.slice(m[0].length);
		if (!isspecial(u) && !s.startsWith('/')) {
			const k = s.indexOf('?');
			if (k >= 0) {
				u.query = pct(s.slice(k + 1), QUERYSET);
				s = s.slice(0, k);
			}
			u.opaque = true;
			// (a blank stays one, but for one that would end it before a ? or #)
			u.path = s.split(' ').map((x) => pct(x, C0SET)).join(' ');
			if (s.endsWith(' ') && (u.query !== null || u.fragment !== null))
				u.path = u.path.slice(0, -1) + '%20';
			return u;
		}
		rel = !!base && isspecial(u) && base.protocol === u.protocol;
	} else {
		if (!base)
			return null;
		if (base.opaque) {
			if (s !== '' || h < 0)
				return null;
			return Object.assign({}, base, {fragment: u.fragment});
		}
		u.protocol = base.protocol;
		rel = true;
	}
	const special = isspecial(u), file = u.protocol === 'file:';
	const q = s.indexOf('?');
	if (q >= 0) {
		u.query = pct(s.slice(q + 1), special ? SQUERYSET : QUERYSET);
		s = s.slice(0, q);
	}
	if (special && s.indexOf('\\') >= 0)
		s = s.replace(/\\/g, '/');
	if (rel && !s.startsWith('//')) {
		u.username = base.username;
		u.password = base.password;
		u.host = base.host;
		u.port = base.port;
		const drive = file && /^\/?[a-z][:|](?:\/|$)/i.test(s);
		if (s === '') {
			u.path = base.path;
			if (q < 0)
				u.query = base.query;
		} else if (s.startsWith('/')) {
			const d = file && !drive ? /^\/[a-z]:(?=\/|$)/i.exec(base.path) : null;
			u.path = normpath(d ? d[0] : '', s.slice(1), file);
		} else
			u.path = normpath(drive ? '' : shorter(base.path, file), s, file);
		return u;
	}
	if (file) {
		let host = '';
		if (s.startsWith('//')) {
			const k = s.indexOf('/', 2);
			host = k < 0 ? s.slice(2) : s.slice(2, k);
			if (/^[a-z][:|]$/i.test(host)) {
				s = s.slice(1);
				host = '';
			} else
				s = k < 0 ? '' : s.slice(k);
		}
		u.host = host === '' ? '' : parsehost(host, true);
		if (u.host === null)
			return null;
		if (u.host === 'localhost')
			u.host = '';
		u.path = normpath('', s.startsWith('/') ? s.slice(1) : s, true);
		return u;
	}
	if (special)
		s = s.replace(/^\/+/, '');
	else if (s.startsWith('//'))
		s = s.slice(2);
	else {
		u.path = normpath('', s.slice(1), false);
		return u;
	}
	const k = s.indexOf('/');
	let auth = k < 0 ? s : s.slice(0, k);
	s = k < 0 ? '' : s.slice(k);
	const at = auth.lastIndexOf('@');
	if (at >= 0) {
		const ui = auth.slice(0, at), c = ui.indexOf(':');
		auth = auth.slice(at + 1);
		if (auth === '')
			return null;
		u.username = pct(c < 0 ? ui : ui.slice(0, c), USERSET);
		u.password = c < 0 ? '' : pct(ui.slice(c + 1), USERSET);
	}
	const [host, port] = hostport(auth);
	if (host === '' && (special || port !== null) || port !== null && !/^\d*$/.test(port) || +port > 65535)
		return null;
	u.host = host === '' ? '' : parsehost(host, special);
	if (u.host === null)
		return null;
	u.port = portof(u, port ?? '');
	u.path = s === '' ? (special ? '/' : '') : normpath('', s.slice(1), false);
	return u;
}
const nobreaks = (s) => s.indexOf('\n') >= 0 || s.indexOf('\t') >= 0 || s.indexOf('\r') >= 0 ? s.replace(/[\t\n\r]/g, '') : s;
function hostport(s) {	// what is before the colon that is not in brackets, and what is after it or null
	let k = s.indexOf(':');
	const b = s.indexOf('[');
	if (k >= 0 && b >= 0 && b < k) {
		const e = s.indexOf(']', b);
		k = e < 0 ? -1 : s.indexOf(':', e);
	}
	return k < 0 ? [s, null] : [s.slice(0, k), s.slice(k + 1)];
}
const portof = (u, s) => s === '' || String(+s) === SPECIAL[u.protocol] ? '' : String(+s);

function serialize(u, nofrag) {
	let s = u.protocol;
	if (u.host !== null) {
		s += '//';
		if (u.username !== '' || u.password !== '')
			s += u.username + (u.password !== '' ? ':' + u.password : '') + '@';
		s += u.host + (u.port !== '' ? ':' + u.port : '');
	} else if (!u.opaque && u.path.startsWith('//'))
		s += '/.';
	s += u.path;
	if (u.query !== null)
		s += '?' + u.query;
	if (u.fragment !== null && !nofrag)
		s += '#' + u.fragment;
	return s;
}

function origin(u) {
	if (u.protocol === 'blob:') {
		const inner = parseurl(u.path);
		return inner && (inner.protocol === 'http:' || inner.protocol === 'https:') ? origin(inner) : 'null';
	}
	if (!isspecial(u) || u.protocol === 'file:')
		return 'null';
	return u.protocol + '//' + u.host + (u.port !== '' ? ':' + u.port : '');
}

const nocreds = (u) => u.host === null || u.host === '' || u.protocol === 'file:';	// it has no user, password or port
function sethost(u, v, port) {
	if (u.opaque)
		return;
	const special = isspecial(u), file = u.protocol === 'file:';
	v = /^[^/?#\\]*/.exec(special ? nobreaks(v) : nobreaks(v).replace(/\\/g, '\0'))[0].replace(/\0/g, special ? '\0' : '\\');
	const [h, p] = file ? [v, null] : hostport(v);
	if (p !== null && (h === '' || !port))
		return;
	if (h === '' && (special && !file || u.username !== '' || u.password !== '' || u.port !== ''))
		return;
	const host = h === '' ? '' : parsehost(h, special);
	if (host === null)
		return;
	u.host = file && host === 'localhost' ? '' : host;
	if (p !== null)
		setport(u, p);
}
function setport(u, v) {
	const d = /^\d+/.exec(v);
	if (d && +d[0] <= 65535)
		u.port = portof(u, d[0]);
}
function fewerblanks(u) {	// an opaque path that is now the end of the address
	if (u.opaque && u.query === null && u.fragment === null)
		u.path = u.path.replace(/ +$/, '');
}
const URLPARTS = {
	protocol: {
		get: (u) => u.protocol,
		set(u, v) {
			const m = /^([a-zA-Z][a-zA-Z0-9+.\-]*)(?::|$)/.exec(nobreaks(v));
			if (!m)
				return;
			const p = lower(m[1]) + ':';
			if ((SPECIAL[p] !== undefined) !== isspecial(u) || p === 'file:' && (u.username !== '' || u.password !== '' || u.port !== '') ||
			    u.protocol === 'file:' && u.host === '')
				return;
			u.protocol = p;
			if (u.port === SPECIAL[p])
				u.port = '';
		},
	},
	username: {get: (u) => u.username, set(u, v) { if (!nocreds(u)) u.username = pct(v, USERSET); }},
	password: {get: (u) => u.password, set(u, v) { if (!nocreds(u)) u.password = pct(v, USERSET); }},
	host: {
		get: (u) => u.host === null ? '' : u.host + (u.port !== '' ? ':' + u.port : ''),
		set: (u, v) => sethost(u, v, true),
	},
	hostname: {
		get: (u) => u.host === null ? '' : u.host,
		set: (u, v) => sethost(u, v, false),
	},
	port: {
		get: (u) => u.port,
		set(u, v) {
			if (nocreds(u))
				return;
			if (v === '')
				u.port = '';
			else
				setport(u, nobreaks(v));
		},
	},
	pathname: {
		get: (u) => u.path,
		set(u, v) {
			if (u.opaque)
				return;
			v = nobreaks(v);
			if (isspecial(u))
				v = v.replace(/\\/g, '/');
			u.path = v === '' && !isspecial(u) && u.host !== null ? '' : normpath('', v.startsWith('/') ? v.slice(1) : v, u.protocol === 'file:');
		},
	},
	search: {
		get: (u) => u.query === null || u.query === '' ? '' : '?' + u.query,
		set(u, v) {
			u.query = v === '' ? null : pct(nobreaks(v.startsWith('?') ? v.slice(1) : v), isspecial(u) ? SQUERYSET : QUERYSET);
			fewerblanks(u);
		},
	},
	hash: {
		get: (u) => u.fragment === null || u.fragment === '' ? '' : '#' + u.fragment,
		set(u, v) {
			u.fragment = v === '' ? null : pct(nobreaks(v.startsWith('#') ? v.slice(1) : v), FRAGSET);
			fewerblanks(u);
		},
	},
};

class URL {
	constructor(url, base) {
		if (!arguments.length)
			throw new TypeError("Failed to construct 'URL': 1 argument required, but only 0 present.");
		url = str(url);
		let b;
		if (base !== undefined) {
			b = parseurl(str(base));
			if (!b)
				throw new TypeError("Failed to construct 'URL': Invalid base URL");
		}
		const u = parseurl(url, b);
		if (!u)
			throw new TypeError("Failed to construct 'URL': Invalid URL");
		hidden(this, {_u: u, _sp: null});
	}
	static canParse(url, base = undefined) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'canParse' on 'URL': 1 argument required, but only 0 present.");
		return URL.parse(url, base) !== null;
	}
	static parse(url, base = undefined) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'parse' on 'URL': 1 argument required, but only 0 present.");
		url = str(url);
		const b = base === undefined ? undefined : parseurl(str(base)), u = b === null ? null : parseurl(url, b);
		return u && new URL(serialize(u));
	}
	get href() { return serialize(this._u); }
	set href(v) {
		const u = parseurl(str(v));
		if (!u)
			throw new TypeError("Failed to set the 'href' property on 'URL': Invalid URL");
		this._u = u;
		if (this._sp)
			this._sp._load(u.query || '');
	}
	get origin() { return origin(this._u); }
	get searchParams() {
		if (!this._sp) {
			this._sp = new URLSearchParams('');
			this._sp._load(this._u.query || '');
			hidden(this._sp, {_url: this});
		}
		return this._sp;
	}
	toString() { return this.href; }
	toJSON() { return this.href; }
}
for (const p in URLPARTS)
	defineProperty(URL.prototype, p, {
		...getter(p, function () { return URLPARTS[p].get(this._u); }),
		set: setter(p, function (v) {
			URLPARTS[p].set(this._u, str(v).toWellFormed());
			if (p === 'search' && this._sp)
				this._sp._load(this._u.query || '');
		})});
strict(URL, 1);
strictops(URL);
defineProperty(URL.canParse, 'length', {value: 1, configurable: true});
defineProperty(URL.parse, 'length', {value: 1, configurable: true});

function formencode(s) {
	let r = '';
	for (const b of utf8(str(s))) {
		const c = String.fromCharCode(b);
		if (b === 0x20)
			r += '+';
		else if (/[*\-._0-9A-Za-z]/.test(c))
			r += c;
		else
			r += '%' + HEX[b >> 4] + HEX[b & 15];
	}
	return r;
}

function formdecode(s) {
	return unpct(s.replace(/\+/g, ' '));
}

// its operations: how many arguments each must have, all of them well
// formed strings (entries() and the like are fetch.js's: pairs)
class URLSearchParams {
	constructor(init = undefined) {
		hidden(this, {_l: [], _url: null});
		if (init === undefined)
			return;
		if (!isobj(init)) {
			init = str(init).toWellFormed();
			this._load(init.startsWith('?') ? init.slice(1) : init);
			return;
		}
		const it = init[Symbol.iterator], seq = (p, f) => {
			const g = isobj(p) ? p[Symbol.iterator] : undefined;
			if (typeof g !== 'function')
				throw new TypeError("Failed to construct 'URLSearchParams': The provided value cannot be converted to a sequence.");
			return Array.from({[Symbol.iterator]: () => Reflect.apply(g, p, [])}, f);
		};
		if (it !== undefined && it !== null) {
			this._l = seq(init, (p) => seq(p, (v) => str(v).toWellFormed()));
			if (this._l.some((p) => p.length !== 2)) {
				this._l = [];
				throw new TypeError("Failed to construct 'URLSearchParams': Sequence initializer must only contain pair elements");
			}
			return;
		}
		const m = new Map();	// (a record: of two names that come out the same, the last)
		for (const k of Reflect.ownKeys(init)) {
			const d = Reflect.getOwnPropertyDescriptor(init, k);
			if (d !== undefined && d.enumerable) {
				const n = (typeof k === 'symbol' ? '' + k : k).toWellFormed();
				m.set(n, str(init[k]).toWellFormed());
			}
		}
		this._l = [...m];
	}
	_load(s) {
		this._l = [];
		for (const part of s.split('&')) {
			if (part === '')
				continue;
			const k = part.indexOf('=');
			this._l.push(k < 0 ? [formdecode(part), ''] : [formdecode(part.slice(0, k)), formdecode(part.slice(k + 1))]);
		}
	}
	_update() {
		if (this._url) {
			const s = this.toString();
			this._url._u.query = s === '' ? null : s;
		}
	}
	get size() { return this._l.length; }
	append(k, v) {
		searchneeds('append', 2, arguments.length);
		this._l.push([str(k).toWellFormed(), str(v).toWellFormed()]);
		this._update();
	}
	delete(k, v) {
		searchneeds('delete', 1, arguments.length);
		k = str(k).toWellFormed();
		v = v === undefined ? v : str(v).toWellFormed();
		this._l = this._l.filter(([a, b]) => a !== k || v !== undefined && b !== v);
		this._update();
	}
	get(k) {
		searchneeds('get', 1, arguments.length);
		k = str(k).toWellFormed();
		const e = this._l.find(([a]) => a === k);
		return e ? e[1] : null;
	}
	getAll(k) {
		searchneeds('getAll', 1, arguments.length);
		k = str(k).toWellFormed();
		return this._l.filter(([a]) => a === k).map(([, b]) => b);
	}
	has(k, v) {
		searchneeds('has', 1, arguments.length);
		k = str(k).toWellFormed();
		v = v === undefined ? v : str(v).toWellFormed();
		return this._l.some(([a, b]) => a === k && (v === undefined || b === v));
	}
	set(k, v) {
		searchneeds('set', 2, arguments.length);
		k = str(k).toWellFormed();
		v = str(v).toWellFormed();
		const k0 = this._l.findIndex(([a]) => a === k);
		if (k0 < 0)
			this._l.push([k, v]);
		else {
			this._l[k0][1] = v;
			this._l = this._l.filter(([a], j) => a !== k || j === k0);
		}
		this._update();
	}
	sort() {
		this._l = this._l.map((e, j) => [e, j]).sort((x, y) => x[0][0] < y[0][0] ? -1 : x[0][0] > y[0][0] ? 1 : x[1] - y[1]).map(([e]) => e);
		this._update();
	}
	toString() { return this._l.map(([k, v]) => formencode(k) + '=' + formencode(v)).join('&'); }
}
function searchneeds(op, n, has) {
	if (has < n)
		throw new TypeError(`Failed to execute '${op}' on 'URLSearchParams': ${n} argument${n > 1 ? 's' : ''} required, but only ${has} present.`);
}
strict(URLSearchParams);
strictops(URLSearchParams, {delete: 1, has: 1});
