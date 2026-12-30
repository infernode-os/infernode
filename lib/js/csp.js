// Content Security Policy (the W3C's level 3): the policies a document's
// answer names (the host keeps them on the document: page.b) and those of
// <meta> elements in its head, what they allow, and the event that tells
// of what they do not.  Kept to here: what of them is about scripts
// (script-src and its kind, worker-src, connect-src, form-action,
// base-uri; trusted.js has require-trusted-types-for and trusted-types).
// Styles, images, fonts, objects and frames are the host's (csp.b), which
// says what it has refused (cspheard).  And WebSocket, which has
// no connection to make yet.  Put into dom.js.

let CSPHELD = [];	// what is to be told of (cspheard)
const CSPS = [];	// {d: Map of a directive's words, report, text}
function cspadd(text, report) {
	for (const p of str(text).split(',')) {
		const d = new Map();
		for (const w of p.split(';')) {
			const [name, ...l] = w.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, '').split(/[\t\n\f\r ]+/), k = lowascii(name);
			if (k !== '' && !d.has(k))
				d.set(k, l);
		}
		if (d.size)
			CSPS.push({d, report, text: p.trim()});
	}
	ttneeded();
}
const CSPMETAS = new Set();
function cspmeta(i) {
	if (CSPMETAS.has(i) || N.name(i) !== 'meta' || N.ns(i) !== 0 || lowascii((N.attr(i, 'http-equiv') || '').trim()) !== 'content-security-policy')
		return;
	const p = N.parent(i);
	if (!p || N.name(p) !== 'head' || !connected(i) || docof(i) !== document || yettocome(i) || loading && !lastparsed)
		return;
	CSPMETAS.add(i);
	N.cspmeta(i, pageurl);
	cspadd(N.attr(i, 'content') || '', false);
}
let cspgen = '';	// (the document and how far of it is parsed, as last looked at)
function cspmetas() {
	const g = N.gen() + ' ' + lastparsed + readystate;
	if (g === cspgen)
		return;
	cspgen = g;
	for (const i of N.descendants(1, 'name', 'meta'))
		cspmeta(i);
}
// whether a <meta> says a policy, wherever: what it lets be had is not
// known before the parser has come to it, so nothing is asked for early
const cspcoming = () => N.descendants(1, 'name', 'meta').some((i) => /^\s*content-security-policy\s*$/i.test(N.attr(i, 'http-equiv') || ''));

// policy p was not kept to: what: the directive, blocked: what was not
// allowed, sample: how it began
function cspsay(p, what, blocked, sample = '', el = null) {
	if (!INWORKER && el && ahead(idof(el))) {	// (looked at early: told of when the parser has come to it)
		CSPHELD.push([what, blocked, sample, idof(el), p.text, p.report]);
		return;
	}
	const u = parseurl(pageurl);
	const init = {bubbles: true, composed: true, documentURI: u && !/^https?:$/.test(u.protocol) ? u.protocol.slice(0, -1) : pageurl.replace(/#.*/, ''), referrer: '', blockedURI: blocked,
		violatedDirective: what, effectiveDirective: what, originalPolicy: p.text, disposition: p.report ? 'report' : 'enforce', statusCode: 200, sample};
	queuetask(() => fire(INWORKER ? G : el && el.isConnected ? el : document, 'securitypolicyviolation', init, SecurityPolicyViolationEvent));
}

const CSPPORTS = {'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443', 'ftp:': '21'};
const cspscheme = (a, b) => a === b || a === 'http:' && (b === 'https:' || b === 'ws:' || b === 'wss:') || a === 'ws:' && (b === 'wss:' || b === 'http:' || b === 'https:') || a === 'wss:' && b === 'https:';
const CSPHOST = /^(?:([a-z][-+.a-z0-9]*):\/\/)?(\*|(?:\*\.)?[-a-z0-9_]+(?:\.[-a-z0-9_]+)*\.?)(?::(\d+|\*))?(\/[^?#]*)?$/i;
function csptakes(l, u, redirected) {	// whether the source list l takes the URL u
	const self = parseurl(INWORKER ? G.location.href : pageurl), port = u.port || CSPPORTS[u.protocol] || '';
	return l.some((s) => {
		const k = lowascii(s);
		if (k === '*')
			return /^(https?|wss?):$/.test(u.protocol) || !!self && u.protocol === self.protocol;
		if (/^[a-z][-+.a-z0-9]*:$/.test(k))
			return cspscheme(k, u.protocol);
		if (k === "'self'")
			return !!self && self.host !== null && u.host === self.host && (origin(u) === origin(self) ||
				(u.port === self.port || port === CSPPORTS[u.protocol] && (self.port || CSPPORTS[self.protocol]) === CSPPORTS[self.protocol]) &&
				(u.protocol === 'https:' || u.protocol === 'wss:' || self.protocol === 'http:' && u.protocol === 'ws:'));
		const m = CSPHOST.exec(s);
		if (!m || u.host === null)
			return false;
		if (m[1] !== undefined ? !cspscheme(lowascii(m[1]) + ':', u.protocol) : self && !cspscheme(self.protocol, u.protocol))
			return false;
		const h = lowascii(m[2]);
		if (h !== '*' && (h[0] === '*' ? !u.host.endsWith(h.slice(1)) : u.host !== h))
			return false;
		if (m[3] === undefined ? port !== CSPPORTS[u.protocol] : m[3] !== '*' && m[3] !== port && !(m[3] === '80' && port === '443'))
			return false;
		if (m[4] !== undefined && m[4] !== '/' && !redirected) {
			const want = unpct(m[4]), has = unpct(u.path);
			return want.endsWith('/') ? has.startsWith(want) : has === want;
		}
		return true;
	});
}
// the directives that speak for one, its own first (CSP3 6.8.3)
const CSPCHAIN = {'script-src-elem': ['script-src', 'default-src'], 'script-src-attr': ['script-src', 'default-src'], 'worker-src': ['child-src', 'script-src', 'default-src']};
const cspsources = (p, what) => p.d.get(what) ?? (CSPCHAIN[what] || []).map((k) => p.d.get(k)).find((l) => l !== undefined);
const cspnonced = (l, nonce) => (nonce = nonce.trim()) !== '' && l.some((s) => /^'nonce-/i.test(s) && s.slice(7, -1) === nonce && s.endsWith("'"));
// not one whose markup was left open for another's nonce to end up in it
// (dangling markup: CSP3 6.7.2.1)
const nonceable = (i) => !N.attrs(i).some((s) => /<(script|style|link)/i.test(s));
const CSPHASH = /^'(sha(?:256|384|512))-([-+\/_a-z0-9]+)=*'$/i;
const plain64 = (s) => s.replace(/-/g, '+').replace(/_/g, '/').replace(/=+$/, '');
const csphashed = (l, text) => l.some((s) => {
	const m = CSPHASH.exec(s);
	return m !== null && plain64(m[2]) === plain64(btoa(bytestr(Uint8Array.from(N.crypt('hash', m[1].toUpperCase().replace('SHA', 'SHA-'), utf8(text))))));
});
// whether code in the page itself (text of element i, or 0) is refused:
// what script-src-elem or script-src-attr; nav: a javascript: address
function cspinline(what, i, text, nav = false) {
	cspmetas();
	let no = false;
	for (const p of CSPS) {
		const l = cspsources(p, what);
		if (l === undefined)
			continue;
		const k = l.map(lowascii), elem = what === 'script-src-elem' && !nav;
		if (k.includes("'unsafe-inline'") && !k.some((s) => s === "'strict-dynamic'" || /^'(nonce|sha256|sha384|sha512)-/.test(s)))
			continue;
		if (elem && i && k.includes("'strict-dynamic'") && !PARSERSCRIPT.has(i))	// (a script that may run put it in)
			continue;
		if (elem && i && nonceable(i) && cspnonced(l, nonceof(i)) || (elem || k.includes("'unsafe-hashes'")) && csphashed(l, text))
			continue;
		cspsay(p, what, 'inline', k.includes("'report-sample'") ? text.slice(0, 40) : '', i ? wrap(i) : null);
		no = no || !p.report;
	}
	return no;
}
// whether a script may not be had from url.  o: its nonce, the integrity
// asked of it, whether the parser put it in, whether it was sent on to
// url; quiet: nothing is said of it
function cspscript(url, o, quiet = false) {
	if (!INWORKER)
		cspmetas();
	const nonce = o.el && !nonceable(idof(o.el)) ? '' : o.nonce || '';
	let no = false;
	for (const p of CSPS) {
		const l = cspsources(p, 'script-src-elem');
		if (l === undefined || cspnonced(l, nonce))
			continue;
		const k = l.map(lowascii), sums = (o.integrity || '').split(/\s+/).map((s) => /^(sha(?:256|384|512)-[-+\/_a-zA-Z0-9]+)/.exec(s)).filter((m) => m).map((m) => plain64(m[1].slice(7)));
		if (sums.length && sums.every((s) => l.some((x) => { const m = CSPHASH.exec(x); return m && plain64(m[2]) === s; })))
			continue;
		const u = parseurl(url);
		if (k.includes("'strict-dynamic'") ? !o.parser : !u || csptakes(l, u, !!o.sent))
			continue;
		if (!quiet)
			cspsay(p, 'script-src-elem', !u ? '' : /^(https?|wss?):$/.test(u.protocol) ? serialize(u, true) : u.protocol.slice(0, -1), '', o.el || null);
		no = no || !p.report;
	}
	return no;
}
// what the host has refused is told of: of an element the parser has not
// come to, when it has; of what no element is known for, once it is done
function cspheard() {
	if (INWORKER || !CSPS.length)
		return;
	CSPHELD.push(...N.csptold());
	CSPHELD = CSPHELD.filter(([what, blocked, sample, i, text, report]) => {
		if (i ? ahead(i) : readystate === 'loading')
			return true;
		cspsay({text, report}, what, blocked, sample, i ? wrap(i) : null);
		return false;
	});
}
// a style element or attribute a script put in: whether it counts
function cspstyled(what, i, text) {
	const ok = N.cspinline(what, i, text);
	cspheard();	// (one that only reports has something to say too)
	return ok;
}

// whether going to url is refused by the first of the directives each
// policy has: it is told of either way
function cspblocks(kinds, url, redirected = false) {
	let no = false;
	if (!INWORKER)
		cspmetas();
	for (const p of CSPS) {
		const k = kinds.find((x) => p.d.has(x));
		if (k === undefined)
			continue;
		const u = parseurl(url);
		if (!u || csptakes(p.d.get(k), u, redirected))
			continue;
		cspsay(p, kinds[0], /^(https?|wss?):$/.test(u.protocol) ? serialize(u, true) : u.protocol.slice(0, -1));
		no = no || !p.report;
	}
	return no;
}
const CONNECTSRC = ['connect-src', 'default-src'];

// ---- WebSocket ----
//
// Every connection fails, as one to a machine that does not answer: a
// page falls back to asking by HTTP.  (webfs has no way to give one.)

const BADPORTS = new Set(('1 7 9 11 13 15 17 19 20 21 22 23 25 37 42 43 53 69 77 79 87 95 101 102 103 104 109 110 111 113 115 117 119 123 135 137 139 143 161 179 389 427 465 512 513 514 515 526 530 531 532 540 ' +
	'548 554 556 563 587 601 636 989 990 993 995 1719 1720 1723 2049 3659 4045 4190 5060 5061 6000 6566 6665 6666 6667 6668 6669 6679 6697 10080').split(' '));
class WebSocket extends EventTarget {
	constructor(url, protocols = undefined) {
		if (!arguments.length)
			throw new TypeError("Failed to construct 'WebSocket': 1 argument required, but only 0 present.");
		url = stwellformed(url);
		let l = [];
		if (protocols !== undefined)
			l = isobj(protocols) && protocols[Symbol.iterator] !== undefined && protocols[Symbol.iterator] !== null ? Array.from(protocols, str) : [str(protocols)];
		const u = parseurl(url, baseurl());
		if (!u)
			throw domerr('SyntaxError', `Failed to construct 'WebSocket': The URL '${url}' is invalid.`);
		if (u.protocol === 'http:' || u.protocol === 'https:')
			u.protocol = u.protocol === 'http:' ? 'ws:' : 'wss:';
		if (u.protocol !== 'ws:' && u.protocol !== 'wss:')
			throw domerr('SyntaxError', `Failed to construct 'WebSocket': The URL's scheme must be either 'http', 'https', 'ws', or 'wss'. '${u.protocol.slice(0, -1)}' is not allowed.`);
		if (u.fragment !== null)
			throw domerr('SyntaxError', `Failed to construct 'WebSocket': The URL contains a fragment identifier ('${u.fragment}'). Fragment identifiers are not allowed in WebSocket URLs.`);
		if (l.some((p) => !HTTPTOKEN.test(p)) || new Set(l).size !== l.length)
			throw domerr('SyntaxError', "Failed to construct 'WebSocket': The subprotocols are not distinct tokens.");
		super();
		hidden(this, {_url: serialize(u), _state: 0, _binary: 'blob', _left: 0});
		if (!BADPORTS.has(u.port))
			cspblocks(CONNECTSRC, this._url);
		queuetask(() => this._fail());
	}
	_fail() {
		if (this._state === 3)
			return;
		this._state = 3;
		fire(this, 'error');
		fire(this, 'close', {code: 1006, reason: '', wasClean: false}, CloseEvent);
	}
	get url() { return this._url; }
	get readyState() { return this._state; }
	get bufferedAmount() { return this._left; }
	get extensions() { return ''; }
	get protocol() { return ''; }
	get binaryType() { return this._binary; }
	set binaryType(v) { v = str(v); if (v === 'blob' || v === 'arraybuffer') this._binary = v; }
	close(code = undefined, reason = undefined) {
		if (code !== undefined) {
			code = Math.max(0, Math.min(65535, Math.round(+code) || 0));	// ([Clamp])
			if (code !== 1000 && (code < 3000 || code > 4999))
				throw domerr('InvalidAccessError', `Failed to execute 'close' on 'WebSocket': The close code must be either 1000, or between 3000 and 4999. ${code} is neither.`);
		}
		if (reason !== undefined && utf8(stwellformed(reason)).length > 123)
			throw domerr('SyntaxError', "Failed to execute 'close' on 'WebSocket': The close reason must not be greater than 123 UTF-8 bytes.");
		if (this._state < 2)
			this._state = 2;
	}
	send(data) {
		opneeds('send', 'WebSocket', 1, arguments.length);
		if (this._state === 0)
			throw domerr('InvalidStateError', "Failed to execute 'send' on 'WebSocket': Still in CONNECTING state.");
		this._left += isblob(data) ? data.size : data instanceof ArrayBuffer || ArrayBuffer.isView(data) ? data.byteLength : utf8(stwellformed(data)).length;
	}
}
for (const [k, v] of [['CONNECTING', 0], ['OPEN', 1], ['CLOSING', 2], ['CLOSED', 3]])
	for (const o of [WebSocket, WebSocket.prototype])
		Object.defineProperty(o, k, {value: v, enumerable: true});
handlerprops(WebSocket.prototype, ['open', 'message', 'error', 'close']);
strict(WebSocket, 1);
strictops(WebSocket, {close: 0});
globals({WebSocket});
