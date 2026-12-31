// frames.js - a page's frames (docs/CHARON-FRAMES.md, stage 2): the
// document of one of the page's own origin, and its window.  Part of
// dom.js.
//
// The document is a copy the host keeps in step with what the frame
// shows (jsdom.b's Mirror), and whether there is one to have is the
// host's to say (N.frameload): of a page of another origin there is
// none here to be reached.  A frame's own scripts do not run, so its
// window is an object of this page's: its document, what asks of its
// view, and the page's own functions and interfaces.

const FRAMERECS = new Map();	// a frame's element -> its record
const FRAMEDOCS = new Map();	// a frame's document's node -> its record
const FRAMELOAD = new Set();	// those waited for, by the window's load event too
const FRAMELATE = [];	// events of those that came before the page's scripts had run

const isframe = (i) => N.ns(i) === 0 && (N.name(i) === 'iframe' || N.name(i) === 'frame');

// the document of a frame's that node i is in, 0 if none
function framedoc(i) {
	if (FRAMEDOCS.size === 0)
		return 0;
	for (;;) {
		i = treeroot(i);
		if (i === 1)
			return 0;
		if (FRAMEDOCS.has(i))
			return i;
		const sr = W[i];
		if (!(sr instanceof ShadowRoot))
			return 0;
		i = idof(sr._host);
	}
}

// what a frame's element says it shows: null, nothing
function framesaid(i) {
	const s = N.attr(i, 'srcdoc');
	if (s !== null)
		return 'about:srcdoc';
	const u = (N.attr(i, 'src') || '').trim();
	if (u === '')
		return null;
	const r = parseurl(u, docof(i).baseURI);
	return !r ? null : /^about:blank([?#]|$)/i.test(serialize(r)) ? null : serialize(r);
}

// (HTML 4.8.5: it is waited for by nothing until it is near the view)
const framelazy = (i) => lowascii(N.attr(i, 'loading') || '') === 'lazy' && N.name(i) === 'iframe';
let FRAMESTOCOME = null;	// those put in with a script before them, which has yet to run (inserted)

function framerec(i) {
	let r = FRAMERECS.get(i);
	if (r)
		return r;
	if (!connected(i) || FRAMESTOCOME !== null && FRAMESTOCOME.has(i))
		return null;
	r = {el: i, win: null, doc: null, name: N.attr(i, 'name') || ''};
	FRAMERECS.set(i, r);
	frameindex();
	const said = framesaid(i);
	frameblank(r);
	if (said !== null && !isjsurl(said) && !framelazy(i))
		FRAMELOAD.add(i);
	return r;
}
const isjsurl = (u) => /^javascript:/i.test(u);

// document d is what frame r shows
function framehas(r, d) {
	if (r.doc) {
		FRAMEDOCS.delete(idof(r.doc));
		hidden(r.doc, {_frame: null});
	}
	r.doc = d;
	if (d) {
		hidden(d, {_frame: r});
		FRAMEDOCS.set(idof(d), r);
	}
}

// nothing yet, which its page's scripts may put something in
function frameblank(r) {
	const d = newdoc(HTMLDocument, HTMLTYPE, 0), html = N.create(ELEMENT, 'html', 0);
	N.insert(html, N.create(ELEMENT, 'head', 0), 0);
	N.insert(html, N.create(ELEMENT, 'body', 0), 0);
	N.insert(idof(d), html, 0);
	hidden(d, {_url: 'about:blank', _quirks: true, _charset: N.charset(), _over: docof(r.el)});
	framehas(r, d);
	N.framebind(r.el, idof(d), 1);
}

// put in the document, or there as it came
function framein(i) {
	const r = framerec(i);
	if (!r)
		return;
	const said = framesaid(i);
	if (said === null) {
		if (loading)
			FRAMELATE.push(i);
		else
			fire(wrap(i), 'load', {});	// (at once: HTML 7.4.2.5)
	} else if (isjsurl(said))
		framejs(r, said);
}

// its element says something else
function framegoes(i) {
	const r = framerec(i);
	if (!r || loading && FRAMELOAD.has(i))
		return;
	const said = framesaid(i);
	if (said === null) {
		FRAMELOAD.delete(i);
		N.framego(i, '');
		frameblank(r);
		queuetask(() => FRAMERECS.get(i) === r && fire(wrap(i), 'load', {}));
	} else if (isjsurl(said))
		framejs(r, said);
	else if (!framelazy(i))
		FRAMELOAD.add(i);
}

// a javascript: address: what it gives, if text, is the page shown
function framejs(r, u) {
	queuetask(() => {
		if (FRAMERECS.get(r.el) !== r || !r.doc || N.attr(r.el, 'sandbox') !== null)
			return;
		const [bad, v] = N.eval(unpct(u.slice(u.indexOf(':') + 1)), pageurl);
		if (bad)
			report(v);
		else if (typeof v === 'string') {
			frameblank(r);
			framewritten(r.doc, v);
		}
		fire(wrap(r.el), 'load', {});
	});
}

function frameout(i) {
	const r = FRAMERECS.get(i);
	if (!r)
		return;
	FRAMERECS.delete(i);
	FRAMELOAD.delete(i);
	framehas(r, null);
	r.gone = true;
	frameindex();
	N.framebind(i, 0, 0);
}

// The host has a page's frames before the page's scripts have run: one
// is taken once the parser has come to its element, as a browser would
// only then have made it
let FRAMESAHEAD = [];
function framesreached() {
	const l = FRAMESAHEAD;
	FRAMESAHEAD = [];
	for (const i of l)
		framecame(i);
}

// the host says frame i has loaded a page
function framecame(i) {
	if (!element(i) || !connected(i) || !isframe(i))
		return;
	if (ahead(i)) {
		FRAMESAHEAD.includes(i) || FRAMESAHEAD.push(i);
		return;
	}
	const r = framerec(i), [n, what] = N.frameload(i);
	FRAMELOAD.delete(i);
	if (r.came)
		framenew(r);	// (the first goes on with the window it was made with: HTML 7.4.2.4)
	r.came = true;
	if (n) {
		const [url, ctype, charset, quirks, xml] = what.split('\n');
		let type = lowascii((ctype || HTMLTYPE).split(';')[0].trim());
		if (/^(image\/(?!svg)|text\/plain)/.test(type) === false && xml !== '1')
			type = HTMLTYPE;
		const d = newdoc(xml === '1' ? XMLDocument : HTMLDocument, type, n);
		hidden(d, {_url: url, _xml: xml === '1', _quirks: quirks === '1', _charset: charset || 'windows-1252', _over: docof(i)});
		if (xml === '1')
			prefixed(n);
		started(N.children(n, true));
		r.search = r.hash = undefined;
		framehas(r, d);
	} else
		framehas(r, null);
	const done = () => {
		if (loading)
			FRAMELATE.push(i);
		else if (element(i) && connected(i))
			fire(wrap(i), 'load', {});
	};
	if (n && N.frameruns(i))
		framestart(r, r.doc, done);
	else
		done();
}

// frame r's window is another page's: what was left on it has gone, and what listened
function framenew(r) {
	if (!r.win)
		return;
	r.own = r.build();
	r.heard = new FrameHeard();
	r.env = null;
}

// in the page's document, or a frame's of its
const indocument = (i) => connected(i) || framedoc(i) !== 0;

// frame r sent to url, by POST with a body
function framesend(r, url, ctype, body) {
	if (r.gone)
		return;
	FRAMELOAD.add(r.el);
	body === undefined ? N.framego(r.el, url) : N.framego(r.el, url, ctype, body);
}

// where element i's link or form opens, by its attribute a or its
// document's <base target>: G, the page's place; a frame's record; null,
// a window there is not
function opensin(i, a) {
	const d = framedoc(i);
	let t = N.attr(i, a);
	if (t === null) {
		const b = N.descendants(d || 1, 'name', 'base').find((e) => N.attr(e, 'target') !== null);
		t = b === undefined ? '' : N.attr(b, 'target');
	}
	const own = d ? FRAMEDOCS.get(d) : G;
	switch (lowascii(t)) {
	case '': case '_self':
		return own;
	case '_top':
		return G;
	case '_parent':
		return d && framedoc(own.el) ? FRAMEDOCS.get(framedoc(own.el)) : G;
	case '_blank':
		return null;
	}
	for (const r of FRAMERECS.values())
		if (r.name === t)
			return r;
	// (one the parser has come to and no script has asked for: framesloaded)
	for (const e of N.descendants(d || 1, 'name', 'iframe').concat(N.descendants(d || 1, 'name', 'frame')))
		if (N.ns(e) === 0 && !FRAMERECS.has(e) && (N.attr(e, 'name') || '') === t && !ahead(e))
			return framerec(e);
	return null;
}

// A window opened: a frame that has the name, or none (this browser opens
// no window for a page).
G.open = {open(url = '', target = '_blank') {
	const u = str(url), t = str(target);
	const a = u === '' ? '' : resolve(u);
	if (a === null)
		throw domerr('SyntaxError', "Failed to execute 'open' on 'Window': Unable to open a window with invalid URL '" + u + "'.");
	const at = lowascii(t);
	if (at === '_self' || at === '_top' || at === '_parent') {
		if (a !== '')
			G.location.href = a;
		return G;
	}
	for (const e of t === '' || at === '_blank' ? [] : N.descendants(1, 'name', 'iframe').concat(N.descendants(1, 'name', 'frame'))) {
		const r = N.ns(e) === 0 ? framerec(e) : null;
		if (r && r.name === t) {
			if (a !== '' && !isjsurl(a))
				framesend(r, a);
			return framewin(r);
		}
	}
	return null;
}}.open;

// the page's scripts have run: what they missed
function framesloaded() {
	for (const t of ['iframe', 'frame'])
		for (const i of N.descendants(1, 'name', t))
			if (N.ns(i) === 0 && !FRAMERECS.has(i))
				framein(i);
	for (const i of FRAMELATE.splice(0))
		if (element(i) && connected(i))
			fire(wrap(i), 'load', {});
}

// ---- document.open, write and close, of a frame's document ----

function frameopen(d) {
	hidden(d, {_writing: ''});
	if (d._frame)
		d._frame.came = true;	// (no longer the page it was made with)
	replaceall(idof(d), []);
	return d;
}
// whether what is written of a page ends inside a tag, which is nothing of
// the document until it is whole (a page written a character at a time was
// parsed again for each: the square of its length)
const TEXTONLY = /<(?:!--|script|style|textarea|title|xmp|iframe|no|plaintext)/i;
const midtag = (s) => { const k = s.lastIndexOf('<'); return k >= 0 && k > s.lastIndexOf('>') && /^<[a-z\/]/i.test(s.slice(k, k + 2)) && !TEXTONLY.test(s); };
function framewrite(d, s) {
	if (d._at)
		return framewritein(d, s);
	if (d._writing === undefined || d._writing === null)
		frameopen(d);
	d._writing += s;
	if (midtag(d._writing))
		return;
	if (d._writing.length < 4096)
		framewritten(d, d._writing);
	else if (!d._written) {
		hidden(d, {_written: true});
		Promise.resolve().then(() => { if (d._written) (d._written = false, framewritten(d, d._writing)); });
	}
}
function frameclose(d) {
	if (d._writing === undefined || d._writing === null)
		return;
	framewritten(d, d._writing);
	d._writing = null;
	d._written = false;
	const r = d._frame;
	if (r)
		queuetask(() => {
			if (FRAMERECS.get(r.el) !== r || r.doc !== d)
				return;
			if (r.env && r.envdoc === d) {
				fire(d, 'DOMContentLoaded', {bubbles: true});
				r.heard.dispatchEvent(trusted(new Event('load')));
			}
			fire(wrap(r.el), 'load', {});
		});
}
function framewritten(d, s) {
	if (s === null)
		return;
	const [n, quirks] = N.parsedoc(s, false);
	started(N.children(n, true));
	d._quirks = quirks;
	replaceall(idof(d), N.children(n, false));
	if (d._frame)
		N.framebind(d._frame.el, idof(d), quirks ? 1 : 0);
	framewrote(d);
}

// ---- a frame's window ----

// of a page of another origin: these and no more (HTML 7.2.3.1)
const FRAMESHARED = new Set(['window', 'self', 'location', 'close', 'closed', 'focus', 'blur', 'frames', 'length', 'top', 'opener', 'parent', 'postMessage']);
// what of the page's own window a frame's has as its own
const FRAMELENT = new Set(['navigator', 'performance', 'console', 'crypto', 'localStorage', 'sessionStorage', 'customElements', 'CSS', 'trustedTypes',
	'screen', 'devicePixelRatio', 'Math', 'JSON', 'Reflect', 'Atomics', 'Intl', 'NaN', 'Infinity', 'isSecureContext', 'crossOriginIsolated', 'origin', 'indexedDB', 'caches', 'speechSynthesis']);
const frameclosed = () => domerr('SecurityError', "Failed to read a named property from 'Window': Blocked a frame with origin \"" + origin(parseurl(pageurl)) + '" from accessing a cross-origin frame.');

class FrameLocation {
	#r;
	constructor(r) { this.#r = r; }
	#u() {
		if (!this.#r.doc)
			throw frameclosed();
		return this.#r.doc.URL;
	}
	get href() { return this.#u(); }
	set href(v) { this.assign(v); }
	assign(v) {
		const u = resolve(v);
		if (u === null)
			throw domerr('SyntaxError', "'" + str(v) + "' is not a valid URL.");
		if (isjsurl(u))
			return this.#r.doc && framejs(this.#r, u);
		framesend(this.#r, u);
	}
	replace(v) { this.assign(v); }
	reload() { this.assign(this.#u()); }
	toString() { return this.#u(); }
	get ancestorOrigins() { this.#u(); return {length: 1, 0: origin(parseurl(pageurl)), item: (k) => k === 0 ? origin(parseurl(pageurl)) : null, contains: (s) => s === origin(parseurl(pageurl))}; }
}
urlparts(FrameLocation, (l) => parseurl(l.href), (l, v) => l.assign(v));
defineProperty(FrameLocation.prototype, Symbol.toStringTag, {value: 'Location', configurable: true});

function framewin(r) {
	if (r.win)
		return r.win;
	const loc = new FrameLocation(r);
	r.heard = new FrameHeard();
	const root = () => r.doc ? idof(r.doc) : 0, view = () => r.doc && !r.gone ? N.viewport(root()) : [0, 0, 0, 0];
	const over = () => { const d = framedoc(r.el); return d ? framewin(FRAMEDOCS.get(d)) : G; };
	const got = {
		window: () => r.win, self: () => r.win, frames: () => r.win, globalThis: () => r.win,
		document: () => r.doc || r.last || null, location: () => loc, parent: () => r.gone ? null : over(), top: () => r.gone ? null : G, opener: () => null,
		frameElement: () => r.gone ? null : wrap(r.el), closed: () => !!r.gone, length: () => r.doc ? N.descendants(root(), 'name', 'iframe').length : 0,
		name: () => r.name, status: () => '', event: () => undefined,
		innerWidth: () => view()[0], innerHeight: () => view()[1], outerWidth: () => N.viewport()[0], outerHeight: () => N.viewport()[1],
		scrollX: () => view()[2], scrollY: () => view()[3], pageXOffset: () => view()[2], pageYOffset: () => view()[3],
		screenX: () => 0, screenY: () => 0, screenLeft: () => 0, screenTop: () => 0, history: () => FRAMEHISTORY,
	};
	const scrollby = (a, by) => {
		const [, , sx, sy] = view(), o = a.length === 1 && a[0] !== null && typeof a[0] === 'object' ? a[0] : {left: a[0], top: a[1]}, at = (v, k) => v === undefined ? k : scrollnum(v) + (by ? k : 0);
		if (r.doc)
			N.scroll(at(o.left, sx), at(o.top, sy), root());
	};
	r.build = () => Object.assign(Object.create(null), {	// (what each page there has anew: framenew)
		addEventListener: (...a) => r.heard.addEventListener(...a), removeEventListener: (...a) => r.heard.removeEventListener(...a),
		dispatchEvent: (e) => r.heard.dispatchEvent(e),
		postMessage(data, to, ports) {
			if (!arguments.length)
				throw new TypeError("Failed to execute 'postMessage' on 'Window': 1 argument required, but only 0 present.");
			const want = to !== null && typeof to === 'object' ? to.targetOrigin : to, from = origin(parseurl(pageurl));
			let o = '*';
			if (want !== undefined && want !== '*' && want !== '/') {
				const u = parseurl(str(want));
				if (!u)
					throw domerr('SyntaxError', "Failed to execute 'postMessage' on 'Window': Invalid target origin '" + want + "' in a call to 'postMessage'.");
				o = origin(u);
			} else if (want === '/')
				o = from;
			const copy = structuredClone(data, {transfer: to !== null && typeof to === 'object' ? to.transfer : ports});
			const f = running(), source = f ? framewin(f) : G;
			queuetask(() => { if (r.doc && (o === '*' || o === from)) r.heard.dispatchEvent(trusted(new MessageEvent('message', {data: copy, origin: from, source}))); });
		},
		focus() {}, blur() {}, close() {}, stop() {}, print() {}, open() { return null; },
		getComputedStyle: (el, pseudo) => computedstyle(nodeid(el), pseudo),
		getSelection: () => null,
		matchMedia(q) { const m = matchMedia(q); hidden(m, {_at: root}); return m; },
		scroll: (...a) => scrollby(a, false), scrollTo: (...a) => scrollby(a, false), scrollBy: (...a) => scrollby(a, true),
	});
	const lends = (k) => typeof k === 'string' && (FRAMELENT.has(k) || PLATFORM.has(k) && typeof G[k] === 'function' && k !== 'eval');
	(r.own = r.build(), r.got = got);
	const inside = (k) => {	// a frame of its own, by its place
		const l = r.doc && typeof k === 'string' && /^(0|[1-9]\d*)$/.test(k) ? N.descendants(root(), 'name', 'iframe') : [];
		return l[+k] ? wrap(l[+k]).contentWindow : undefined;
	};
	const shut = (k) => {
		if (r.doc || r.gone || typeof k === 'string' && FRAMESHARED.has(k))
			return false;
		if (k === 'then' || k === Symbol.toStringTag || k === Symbol.hasInstance || k === Symbol.isConcatSpreadable)
			return true;
		throw frameclosed();
	};
	r.win = new Proxy({}, {
		get(s, k) {
			if (shut(k))
				return undefined;
			const t = r.own;
			if (k in t)
				return t[k];
			if (k === Symbol.toStringTag)
				return 'Window';
			if (Object.hasOwn(got, k))
				return got[k]();
			if (typeof k === 'string' && /^on[a-z]/.test(k) && k in r.heard)
				return r.heard[k];
			return lends(k) ? G[k] : inside(k);
		},
		set(s, k, v) {
			const t = r.own;
			if (k === 'location') {
				loc.assign(v);
				return true;
			}
			if (!r.doc && !r.gone)
				throw frameclosed();
			if (typeof k === 'string' && /^on[a-z]/.test(k) && k in r.heard)
				r.heard[k] = v;
			else if (k === 'name')
				r.name = str(v);
			else if (!['window', 'document', 'top'].includes(k))
				t[k] = v;
			return true;
		},
		has: (s, k) => !shut(k) && (k in r.own || Object.hasOwn(got, k) || lends(k) || inside(k) !== undefined),
		getPrototypeOf: () => r.doc ? G.Window.prototype : null,
		setPrototypeOf: () => false,
		preventExtensions: () => false,
		getOwnPropertyDescriptor(s, k) {
			if (shut(k))
				return {value: undefined, writable: false, enumerable: false, configurable: true};
			const d = Object.getOwnPropertyDescriptor(r.own, k);
			if (d)
				return d.configurable ? d : {...d, configurable: true};
			return Object.hasOwn(got, k) ? {value: got[k](), writable: false, enumerable: true, configurable: true} : lends(k) ? {value: G[k], writable: true, enumerable: false, configurable: true} : undefined;
		},
		defineProperty(s, k, d) {
			if (!r.doc && !r.gone)
				throw frameclosed();
			return Reflect.defineProperty(r.own, k, {...d, configurable: true});
		},
		deleteProperty(s, k) {
			if (!r.doc && !r.gone)
				throw frameclosed();
			return Reflect.deleteProperty(r.own, k);
		},
		ownKeys: () => r.doc || r.gone ? [...new Set([...Reflect.ownKeys(r.own), ...Object.keys(got)])] : [...FRAMESHARED, 'then', Symbol.toStringTag, Symbol.hasInstance, Symbol.isConcatSpreadable],
	});
	FRAMEWINS.add(r.win);
	return r.win;
}
const FRAMEWINS = new WeakSet();
const FRAMEHISTORY = {length: 1, state: null, scrollRestoration: 'auto', back() {}, forward() {}, go() {}, pushState() {}, replaceState() {}};

// window[0], window.length: the page's frames, by their places
let frameplaces = 0;
function frameindex() {
	const l = () => ['iframe', 'frame'].flatMap((t) => N.descendants(1, 'name', t)).filter((i) => N.ns(i) === 0).sort((a, b) => wrap(a).compareDocumentPosition(wrap(b)) & 4 ? -1 : 1);
	if (!frameplaces)
		defineProperty(G, 'length', {get: () => l().length, set(v) { defineProperty(G, 'length', {value: v, writable: true, enumerable: true, configurable: true}); }, enumerable: true, configurable: true});
	const n = l().length;
	for (; frameplaces < n; frameplaces++) {
		const k = frameplaces;
		defineProperty(G, k, {get: () => { const i = l()[k]; return i ? wrap(i).contentWindow : undefined; }, enumerable: true, configurable: true});
	}
	for (; frameplaces > n && frameplaces > 1; )
		delete G[--frameplaces];
}

for (const C of [HTMLIFrameElement, G.HTMLFrameElement]) {
	defineProperty(C.prototype, 'contentWindow', {get: getter('contentWindow', function () { const r = framerec(idof(this)); return r ? framewin(r) : null; }).get, enumerable: true, configurable: true});
	defineProperty(C.prototype, 'contentDocument', {get: getter('contentDocument', function () { const r = framerec(idof(this)); return r ? r.doc : null; }).get, enumerable: true, configurable: true});
}
defineProperty(HTMLIFrameElement.prototype, 'getSVGDocument', {value() { const r = framerec(idof(this)); return r && r.doc && r.doc._xml ? r.doc : null; }, enumerable: true, configurable: true, writable: true});

