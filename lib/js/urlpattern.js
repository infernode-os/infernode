// urlpattern.js - URLPattern (urlpattern.spec.whatwg.org): patterns that
// URLs are matched by, a component at a time.  Part of dom.js.

const UPPARTS = ['protocol', 'username', 'password', 'hostname', 'port', 'pathname', 'search', 'hash'];
const UPFULL = 1, UPSEG = 2, UPFIXED = 3, UPREG = 4;	// what a part matches: anything, a segment, itself, by an expression
const UPID = /^[$_\p{ID_Start}]$/u, UPIDNEXT = /^[$\u200c\u200d\p{ID_Continue}]$/u;
const uperr = (why) => new TypeError("Failed to construct 'URLPattern': " + why);

// the tokens of a pattern: [what, where, its value], in code points
function uptokens(s, lenient) {
	const c = [...s], out = [];
	const bad = (at, next, v) => {
		if (!lenient)
			throw uperr("Invalid pattern '" + s + "' at " + at);
		out.push(['bad', at, v]);
		return next;
	};
	for (let i = 0; i < c.length;) {
		switch (c[i]) {
		case '*':
			out.push(['*', i++, '*']);
			continue;
		case '+': case '?':
			out.push(['mod', i, c[i++]]);
			continue;
		case '\\':
			if (i === c.length - 1)
				i = bad(i, i + 1, '\\');
			else {
				out.push(['escaped', i, c[i + 1]]);
				i += 2;
			}
			continue;
		case '{': case '}':
			out.push([c[i], i, c[i++]]);
			continue;
		case ':': {
			let j = i + 1;
			while (j < c.length && (j === i + 1 ? UPID : UPIDNEXT).test(c[j]))
				j++;
			if (j === i + 1)
				i = bad(i, j, ':');
			else {
				out.push(['name', i, c.slice(i + 1, j).join('')]);
				i = j;
			}
			continue;
		}
		case '(': {
			let depth = 1, j = i + 1, wrong = false;
			for (; j < c.length; j++) {
				if (c[j] > '\x7f' || j === i + 1 && c[j] === '?') {
					wrong = true;
					break;
				}
				if (c[j] === '\\') {
					if (j === c.length - 1 || c[j + 1] > '\x7f') {
						wrong = true;
						break;
					}
					j++;
				} else if (c[j] === ')') {
					if (--depth === 0) {
						j++;
						break;
					}
				} else if (c[j] === '(') {
					depth++;
					if (j === c.length - 1 || c[j + 1] !== '?') {
						wrong = true;
						break;
					}
				}
			}
			if (wrong || depth || j === i + 2)
				i = bad(i, i + 1, '(');
			else {
				out.push(['regexp', i, c.slice(i + 1, j - 1).join('')]);
				i = j;
			}
			continue;
		}
		}
		out.push(['char', i, c[i++]]);
	}
	out.push(['end', c.length, '']);
	return out;
}

const upescape = (s) => s.replace(/[.+*?^${}()[\]|\/\\]/g, '\\$&');
const upsegment = (o) => '[^' + upescape(o.delim) + ']+?';

// a component's pattern, read: its parts {type, value, mod, name, prefix, suffix}
function upparse(s, o, encode) {
	const t = uptokens(s, false), parts = [];
	let k = 0, fixed = '', nextname = 0;
	const take = (what) => t[k][0] === what ? t[k++] : null;
	const flush = () => {
		if (fixed !== '')
			parts.push({type: UPFIXED, value: encode(fixed), mod: '', name: '', prefix: '', suffix: ''});
		fixed = '';
	};
	const add = (prefix, name, exp, suffix, mod) => {
		if (name === null && exp === null && mod === '') {
			fixed += prefix;
			return;
		}
		flush();
		if (name === null && exp === null) {
			if (prefix !== '')
				parts.push({type: UPFIXED, value: encode(prefix), mod, name: '', prefix: '', suffix: ''});
			return;
		}
		let v = exp === null ? upsegment(o) : exp[0] === '*' ? '.*' : exp[2], type = UPREG;
		if (v === upsegment(o))
			(type = UPSEG, v = '');
		else if (v === '.*')
			(type = UPFULL, v = '');
		const n = name !== null ? name[2] : exp !== null ? String(nextname++) : '';
		if (parts.some((p) => p.name === n && p.name !== ''))
			throw uperr("Duplicate group name '" + n + "'");
		parts.push({type, value: v, mod, name: n, prefix: encode(prefix), suffix: encode(suffix)});
	};
	const text = () => {
		let r = '';
		for (let c; (c = take('char') || take('escaped'));)
			r += c[2];
		return r;
	};
	const modifier = () => { const m = take('mod') || take('*'); return m ? m[2] : ''; };
	const matcher = (name) => {
		const e = take('regexp');
		return e || name !== null ? e : take('*');
	};
	while (k < t.length) {
		const c = take('char'), name = take('name');
		let exp = matcher(name);
		if (name || exp) {
			let prefix = c ? c[2] : '';
			if (prefix !== '' && prefix !== o.prefix)
				(fixed += prefix, prefix = '');
			flush();
			add(prefix, name, exp, '', modifier());
			continue;
		}
		const f = c || take('escaped');
		if (f) {
			fixed += f[2];
			continue;
		}
		if (take('{')) {
			const prefix = text(), n = take('name');
			exp = matcher(n);
			const suffix = text();
			if (!take('}'))
				throw uperr("Invalid pattern '" + s + "'");
			add(prefix, n, exp, suffix, modifier());
			continue;
		}
		flush();
		if (!take('end'))
			throw uperr("Invalid pattern '" + s + "'");
	}
	return parts;
}

function upregexp(parts, o) {
	let r = '^';
	const names = [];
	for (const p of parts) {
		if (p.type === UPFIXED) {
			r += p.mod === '' ? upescape(p.value) : '(?:' + upescape(p.value) + ')' + p.mod;
			continue;
		}
		names.push(p.name);
		const v = p.type === UPSEG ? upsegment(o) : p.type === UPFULL ? '.*' : p.value;
		if (p.prefix === '' && p.suffix === '')
			r += p.mod === '' || p.mod === '?' ? '(' + v + ')' + p.mod : '((?:' + v + ')' + p.mod + ')';
		else if (p.mod === '' || p.mod === '?')
			r += '(?:' + upescape(p.prefix) + '(' + v + ')' + upescape(p.suffix) + ')' + p.mod;
		else
			r += '(?:' + upescape(p.prefix) + '((?:' + v + ')(?:' + upescape(p.suffix) + upescape(p.prefix) + '(?:' + v + '))*)' + upescape(p.suffix) + ')' + (p.mod === '*' ? '?' : '');
	}
	return [r + '$', names];
}

// the parts as a pattern again
function uptext(parts, o) {
	const esc = (s) => s.replace(/[+*?:{}()\\]/g, '\\$&');
	let r = '';
	parts.forEach((p, i) => {
		if (p.type === UPFIXED) {
			r += p.mod === '' ? esc(p.value) : '{' + esc(p.value) + '}' + p.mod;
			return;
		}
		const custom = !/^[0-9]/.test(p.name), before = parts[i - 1], next = parts[i + 1];
		let group = p.suffix !== '' || p.prefix !== '' && p.prefix !== o.prefix;
		if (!group && custom && p.type === UPSEG && p.mod === '' && next && next.prefix === '' && next.suffix === '')
			group = next.type === UPFIXED ? UPIDNEXT.test([...next.value][0]) : /^[0-9]/.test(next.name);
		if (!group && p.prefix === '' && before && before.type === UPFIXED && o.prefix !== '' && before.value.endsWith(o.prefix))
			group = true;
		r += (group ? '{' : '') + esc(p.prefix) + (custom ? ':' + p.name : '');
		if (p.type === UPREG)
			r += '(' + p.value + ')';
		else if (p.type === UPSEG && !custom)
			r += '(' + upsegment(o) + ')';
		else if (p.type === UPFULL)
			r += !custom && (!before || before.type === UPFIXED || before.mod !== '' || group || p.prefix !== '') ? '*' : '(.*)';
		if (p.type === UPSEG && custom && p.suffix !== '' && UPIDNEXT.test([...p.suffix][0]))
			r += '\\';
		r += esc(p.suffix) + (group ? '}' : '') + p.mod;
	});
	return r;
}

// ---- a component's text as a URL has it ----

const upspecial = (scheme) => ['http', 'https', 'ws', 'wss', 'ftp', 'file'].includes(scheme);
const UPPORTS = {http: '80', https: '443', ws: '80', wss: '443', ftp: '21'};
function upurl(u) {
	try {
		return new URL(u);
	} catch (e) {
		throw uperr("Invalid URL component");
	}
}
const UPENCODE = {
	protocol: (v) => {
		if (v === '')
			return v;
		if (!/^[a-z][a-z0-9+.-]*$/i.test(v))
			throw uperr("Invalid protocol '" + v + "'");
		return v.toLowerCase();
	},
	username: (v) => { if (v === '') return v; const u = new URL('https://dummy.invalid/'); u.username = v; return u.username; },
	password: (v) => { if (v === '') return v; const u = new URL('https://dummy.invalid/'); u.password = v; return u.password; },
	hostname: (v, scheme) => {
		if (v === '')
			return v;
		if (scheme !== undefined && scheme !== '' && !upspecial(scheme))
			return upurl('up:' + '//' + uphostend(v, false)).hostname;
		return upurl('https://' + uphostend(v, true)).hostname;
	},
	ipv6: (v) => {
		if (!/^[0-9a-f[\]:]*$/i.test(v))
			throw uperr("Invalid hostname '" + v + "'");
		return v.toLowerCase();
	},
	port: (v, scheme) => {
		if (v === '')
			return v;
		v = v.replace(/[\t\n\r]/g, '');
		const m = /^[0-9]*/.exec(v)[0];
		if (m === '' || +m > 65535)
			throw uperr("Invalid port '" + v + "'");
		const p = String(+m);
		return scheme !== undefined && UPPORTS[scheme] === p ? '' : p;
	},
	path: (v) => {
		if (v === '')
			return v;
		const slash = v[0] === '/', u = new URL('https://dummy.invalid/');
		u.pathname = slash ? v : '/-' + v;
		return slash ? u.pathname : u.pathname.slice(2);
	},
	opaque: (v) => v === '' ? v : upurl('data:' + v.replace(/[?#]/g, (c) => c === '?' ? '%3F' : '%23')).pathname,
	search: (v) => { if (v === '') return v; const u = new URL('https://dummy.invalid/'); u.search = '?' + v; return u.search.slice(1); },
	hash: (v) => { if (v === '') return v; const u = new URL('https://dummy.invalid/'); u.hash = '#' + v; return u.hash.slice(1); },
};
// a host as far as the URL parser's host state reads it
function uphostend(v, special) {
	v = v.replace(/[\t\n\r]/g, '');
	if (/[@:]/.test(v.replace(/\[[^\]]*\]/g, '')))
		throw uperr("Invalid hostname '" + v + "'");
	const m = special ? /[/?#\\]/.exec(v) : /[/?#]/.exec(v);
	v = m ? v.slice(0, m.index) : v;
	if (v === '')
		throw uperr('Invalid hostname');
	return v;
}
const upipv6 = (v) => v.length > 1 && (v[0] === '[' || (v[0] === '{' || v[0] === '\\') && v[1] === '[');

const upstrip = {protocol: (v) => v.replace(/:$/, ''), search: (v) => v.replace(/^\?/, ''), hash: (v) => v.replace(/^#/, '')};

// an init, its components from its baseURL where it says nothing (URL
// Pattern 1.6, "process a URLPatternInit")
function upinit(init, pattern, r) {
	let base = null;
	const val = (v) => pattern ? v.replace(/[+*?:{}()\\]/g, '\\$&') : v;
	if (init.baseURL !== undefined) {
		try {
			base = new URL(init.baseURL);
		} catch (e) {
			throw uperr("Invalid baseURL '" + init.baseURL + "'");
		}
		const has = (...n) => n.some((k) => init[k] !== undefined);
		if (!has('protocol'))
			r.protocol = val(base.protocol.slice(0, -1));
		if (!pattern && !has('protocol', 'hostname', 'port', 'username'))
			r.username = val(base.username);
		if (!pattern && !has('protocol', 'hostname', 'port', 'username', 'password'))
			r.password = val(base.password);
		if (!has('protocol', 'hostname'))
			r.hostname = val(base.hostname);
		if (!has('protocol', 'hostname', 'port'))
			r.port = val(base.port);
		if (!has('protocol', 'hostname', 'port', 'pathname'))
			r.pathname = val(base.pathname);
		if (!has('protocol', 'hostname', 'port', 'pathname', 'search'))
			r.search = val(base.search.slice(1));
		if (!has('protocol', 'hostname', 'port', 'pathname', 'search', 'hash'))
			r.hash = val(base.hash.slice(1));
	}
	const enc = (k, v, ...a) => pattern ? v : UPENCODE[k](v, ...a);
	if (init.protocol !== undefined)
		r.protocol = enc('protocol', upstrip.protocol(init.protocol));
	if (init.username !== undefined)
		r.username = enc('username', init.username);
	if (init.password !== undefined)
		r.password = enc('password', init.password);
	if (init.hostname !== undefined)
		r.hostname = enc('hostname', init.hostname, r.protocol);
	if (init.port !== undefined)
		r.port = enc('port', init.port, r.protocol);
	if (init.pathname !== undefined) {
		r.pathname = init.pathname;
		const absolute = (p) => p !== '' && (p[0] === '/' || pattern && p.length > 1 && (p[0] === '\\' || p[0] === '{') && p[1] === '/');
		const opaque = base && !/^\//.test(base.pathname);
		if (base && !opaque && !absolute(r.pathname)) {
			const b = val(base.pathname), at = b.lastIndexOf('/');
			if (at >= 0)
				r.pathname = b.slice(0, at + 1) + r.pathname;
		}
		if (!pattern)
			r.pathname = r.protocol === undefined || r.protocol === '' || upspecial(r.protocol) ? UPENCODE.path(r.pathname) : UPENCODE.opaque(r.pathname);
	}
	if (init.search !== undefined)
		r.search = enc('search', upstrip.search(init.search));
	if (init.hash !== undefined)
		r.hash = enc('hash', upstrip.hash(init.hash));
	return r;
}

// a pattern written as one string, as an init (1.5, "parse a constructor string")
function upstring(s, special) {
	const t = uptokens(s, true), c = [...s], r = {};
	let k = 0, start = 0, state = 'init', brackets = 0, group = 0, inc = 1, issp = false;
	const safe = (i) => i < t.length ? t[i] : t[t.length - 1];
	const is = (i, v) => { const x = safe(i); return x[2] === v && (x[0] === 'char' || x[0] === 'escaped' || x[0] === 'bad'); };
	const searchprefix = () => {
		if (is(k, '?'))
			return true;
		if (t[k][2] !== '?')
			return false;
		const p = k ? t[k - 1] : null;
		return !p || !['name', 'regexp', '}', '*'].includes(p[0]);
	};
	const component = () => c.slice(safe(start)[1], safe(k)[1]).join('');
	const go = (to, skip) => {
		if (!['init', 'authority', 'done'].includes(state))
			r[state] = component();
		if (state !== 'init' && to !== 'done') {
			if (['protocol', 'authority', 'username', 'password'].includes(state) && ['port', 'pathname', 'search', 'hash'].includes(to) && r.hostname === undefined)
				r.hostname = '';
			if (['protocol', 'authority', 'username', 'password', 'hostname', 'port'].includes(state) && ['search', 'hash'].includes(to) && r.pathname === undefined)
				r.pathname = issp ? '/' : '';
			if (['protocol', 'authority', 'username', 'password', 'hostname', 'port', 'pathname'].includes(state) && to === 'hash' && r.search === undefined)
				r.search = '';
		}
		state = to;
		k += skip;
		start = k;
		inc = 0;
	};
	const rewind = () => { k = start; inc = 0; };
	const slashes = () => is(k + 1, '/') && is(k + 2, '/');
	for (; k < t.length; k += inc) {
		inc = 1;
		if (t[k][0] === 'end') {
			if (state === 'init') {
				rewind();
				if (is(k, '#'))
					go('hash', 1);
				else if (searchprefix())
					go('search', 1);
				else
					go('pathname', 0);
				continue;
			}
			if (state === 'authority') {
				(rewind(), state = 'hostname');
				continue;
			}
			go('done', 0);
			break;
		}
		if (t[k][0] === '{') {
			group++;
			continue;
		}
		if (group > 0) {
			if (t[k][0] !== '}')
				continue;
			group--;
			continue;	// (what closes a group is nothing more)
		}
		switch (state) {
		case 'init':
			if (is(k, ':'))
				(rewind(), state = 'protocol');
			break;
		case 'protocol':
			if (is(k, ':')) {
				issp = special(component());
				if (slashes())
					go('authority', 3);
				else if (issp)
					go('authority', 1);
				else
					go('pathname', 1);
			}
			break;
		case 'authority':
			if (is(k, '@'))
				(rewind(), state = 'username');
			else if (is(k, '/') || searchprefix() || is(k, '#'))
				(rewind(), state = 'hostname');
			break;
		case 'username':
			if (is(k, ':'))
				go('password', 1);
			else if (is(k, '@'))
				go('hostname', 1);
			break;
		case 'password':
			if (is(k, '@'))
				go('hostname', 1);
			break;
		case 'hostname':
			if (is(k, '['))
				brackets++;
			else if (is(k, ']'))
				brackets--;
			else if (is(k, ':') && !brackets)
				go('port', 1);
			else if (is(k, '/'))
				go('pathname', 0);
			else if (searchprefix())
				go('search', 1);
			else if (is(k, '#'))
				go('hash', 1);
			break;
		case 'port':
			if (is(k, '/'))
				go('pathname', 0);
			else if (searchprefix())
				go('search', 1);
			else if (is(k, '#'))
				go('hash', 1);
			break;
		case 'pathname':
			if (searchprefix())
				go('search', 1);
			else if (is(k, '#'))
				go('hash', 1);
			break;
		case 'search':
			if (is(k, '#'))
				go('hash', 1);
			break;
		}
	}
	if (r.hostname !== undefined && r.port === undefined)
		r.port = '';
	return r;
}

const UPHOST = {delim: '.', prefix: ''}, UPPATH = {delim: '/', prefix: '/'}, UPNONE = {delim: '', prefix: ''};

function upcompile(s, o, encode, ignorecase) {
	const parts = upparse(s, o, encode), [src, names] = upregexp(parts, o);
	let re;
	try {
		re = new RegExp(src, ignorecase ? 'vi' : 'v');
	} catch (e) {
		throw uperr("Invalid pattern '" + s + "': " + e.message);
	}
	return {text: uptext(parts, o), re, names, exps: parts.some((p) => p.type === UPREG)};
}

function updict(v) {
	if (v === undefined || v === null)
		return {};
	if (typeof v !== 'object' && typeof v !== 'function')
		throw uperr('parameter 1 is not a URLPatternInit');
	const r = {};
	for (const k of ['baseURL', ...UPPARTS].sort())
		if (v[k] !== undefined)
			r[k] = str(v[k]).toWellFormed();
	return r;
}

class URLPattern {
	#c;
	constructor(input = {}, ...rest) {
		let base, opts = rest[rest.length - 1];
		if (rest.length > 1 || rest.length === 1 && rest[0] !== null && rest[0] !== undefined && typeof rest[0] !== 'object')
			(base = str(rest[0]).toWellFormed(), opts = rest[1]);
		if (opts !== undefined && opts !== null && typeof opts !== 'object' && typeof opts !== 'function')
			throw uperr('The provided value is not of type URLPatternOptions.');
		const ignore = !!(opts && opts.ignoreCase);
		const special = (p) => { const c = upcompile(p, UPNONE, UPENCODE.protocol, false); return ['http', 'https', 'ws', 'wss', 'ftp', 'file'].some((s) => c.re.test(s)); };
		let init;
		if (input !== null && typeof input === 'object' || typeof input === 'function') {
			if (base !== undefined)
				throw uperr('A base URL must not be given with a URLPatternInit; its baseURL is that.');
			init = updict(input);
		} else {
			init = upstring(str(input).toWellFormed(), special);
			if (base === undefined && init.protocol === undefined)
				throw uperr('A relative pattern must have a base URL.');
			if (base !== undefined)
				init.baseURL = base;
		}
		const p = upinit(init, true, {});
		for (const k of UPPARTS)
			p[k] ??= '*';
		if (upspecial(p.protocol) && UPPORTS[p.protocol] === p.port)
			p.port = '';
		const c = this.#c = {};
		c.protocol = upcompile(p.protocol, UPNONE, UPENCODE.protocol, false);
		c.username = upcompile(p.username, UPNONE, UPENCODE.username, false);
		c.password = upcompile(p.password, UPNONE, UPENCODE.password, false);
		c.hostname = upcompile(p.hostname, UPHOST, upipv6(p.hostname) ? UPENCODE.ipv6 : (v) => UPENCODE.hostname(v), false);
		c.port = upcompile(p.port, UPNONE, (v) => UPENCODE.port(v), false);
		c.pathname = ['http', 'https', 'ws', 'wss', 'ftp', 'file'].some((s) => c.protocol.re.test(s)) ?
			upcompile(p.pathname, UPPATH, UPENCODE.path, ignore) : upcompile(p.pathname, UPNONE, UPENCODE.opaque, ignore);
		c.search = upcompile(p.search, UPNONE, UPENCODE.search, ignore);
		c.hash = upcompile(p.hash, UPNONE, UPENCODE.hash, ignore);
	}
	#match(input, base) {
		const inputs = [], v = {};
		for (const k of UPPARTS)
			v[k] = '';
		if (input !== null && typeof input === 'object' || typeof input === 'function') {
			const init = updict(input);
			inputs.push(init);
			if (base !== undefined)
				throw new TypeError('A base URL must not be given with a URLPatternInit; its baseURL is that.');
			try {
				Object.assign(v, upinit(init, false, v));
			} catch (e) {
				return null;
			}
		} else {
			const s = str(input).toWellFormed();
			inputs.push(s);
			let u;
			if (base !== undefined)
				inputs.push(str(base).toWellFormed());
			try {
				u = base === undefined ? new URL(s) : new URL(s, inputs[1]);
			} catch (e) {
				return null;
			}
			Object.assign(v, {protocol: u.protocol.slice(0, -1), username: u.username, password: u.password, hostname: u.hostname, port: u.port,
				pathname: u.pathname, search: u.search.slice(1), hash: u.hash.slice(1)});
		}
		const r = {inputs};
		for (const k of UPPARTS) {
			const c = this.#c[k], m = c.re.exec(v[k]);
			if (!m)
				return null;
			const groups = {};
			c.names.forEach((n, i) => { groups[n] = m[i + 1]; });
			r[k] = {input: v[k], groups};
		}
		return r;
	}
	test(input = {}, baseURL = undefined) { return this.#match(input, baseURL) !== null; }
	exec(input = {}, baseURL = undefined) { return this.#match(input, baseURL); }
	get protocol() { return this.#c.protocol.text; }
	get username() { return this.#c.username.text; }
	get password() { return this.#c.password.text; }
	get hostname() { return this.#c.hostname.text; }
	get port() { return this.#c.port.text; }
	get pathname() { return this.#c.pathname.text; }
	get search() { return this.#c.search.text; }
	get hash() { return this.#c.hash.text; }
	get hasRegExpGroups() { return UPPARTS.some((k) => this.#c[k].exps); }
}
