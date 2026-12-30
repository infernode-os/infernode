// framerun.js - the scripts of a frame of the page's own origin, run
// (docs/CHARON-FRAMES.md, "Scripts of the page's own origin").  Part of
// dom.js, after frames.js.
//
// They run in this engine, with the page's own interfaces and functions,
// under a global of their own (N.frameglobal, jsglobal.b): their names,
// what they declare, this and window are the frame's.  Whether a frame's
// may is the host's to say (N.frameruns): only one whose document these
// scripts have, so nothing is reached by it that they could not reach.
//
// A frame's document is all there before its scripts begin, and they are
// run in order, one that is async or a module's among the rest, in turn.

let framesrun = 0;	// whether any has been
const WINFRAME = new WeakMap();	// a frame's window -> its record
const HEARDWIN = new WeakMap();	// what hears its events -> its window
const winof = (t) => framesrun && HEARDWIN.get(t) || t;

class FrameHeard extends EventTarget {}
handlerprops(FrameHeard.prototype, [...EVENTNAMES, ...WINDOWEVENTS]);

// the frame whose script is running, or null: the page's is
const running = () => framesrun ? WINFRAME.get(N.incumbent()) || null : null;
// and what t's faults are told to
function faultsof(t) {
	if (!framesrun)
		return G;
	const d = isnode(t) ? framedoc(idof(t)) : 0, r = d ? FRAMEDOCS.get(d) : HEARDWIN.has(t) ? WINFRAME.get(HEARDWIN.get(t)) : running();
	return r && r.env ? r.heard : G;
}

// what of the page's window a frame's scripts find by name: the
// platform's functions and interfaces, not what the page has added
let framelent = null;
function framelends() {
	if (framelent)
		return framelent;
	const P = framelent = Object.create(G.Window.prototype);
	for (const k of PLATFORM) {
		const d = Object.getOwnPropertyDescriptor(G, k);
		if (!d || typeof k !== 'string' || k === 'eval' && !d.value)
			continue;
		if (/^on[a-z]/.test(k) && d.set)
			defineProperty(P, k, {get() { const r = FRAMEOWN.get(this); return r ? r.heard[k] : null; },
				set(v) { const r = FRAMEOWN.get(this); if (r) r.heard[k] = v; }, enumerable: true, configurable: true});
		else if ('value' in d ? typeof d.value === 'function' || FRAMELENT.has(k) || k === 'undefined' : FRAMELENT.has(k))
			defineProperty(P, k, {value: 'value' in d ? d.value : G[k], writable: true, enumerable: d.enumerable, configurable: true});
	}
	return P;
}

// r's window made one that scripts can run under, new for a new page
const FRAMEOWN = new WeakMap();	// its global object -> its record
function framebegin(r) {
	const win = framewin(r);
	if (r.env && r.envdoc === r.doc)
		return;
	framesrun = 1;
	r.envdoc = r.doc;
	if (r.env)	// (written again: document.open keeps the window)
		return;
	const own = r.own;
	{
		FRAMEOWN.set(own, r);
		WINFRAME.set(win, r);
		Object.setPrototypeOf(own, framelends());
		for (const k in r.got)
			defineProperty(own, k, {get: r.got[k], set(v) {
				if (k === 'location')
					r.got.location().assign(v);
				else if (k === 'name')
					r.name = str(v);
				else if (!['window', 'document', 'top'].includes(k))
					defineProperty(own, k, {value: v, writable: true, enumerable: true, configurable: true});
			}, enumerable: true, configurable: true});
		const timer = (f, name) => ({[name](fn, ms, ...a) {
			const d = r.doc;
			return f(() => {
				if (r.gone || r.doc !== d)
					return;
				if (typeof fn === 'function')
					fn.apply(win, a);
				else
					framecode(r, str(fn), d.URL);
			}, ms);
		}})[name];
		defineProperty(own, 'setTimeout', {value: timer(setTimeout, 'setTimeout'), writable: true, enumerable: true, configurable: true});
		defineProperty(own, 'setInterval', {value: timer(setInterval, 'setInterval'), writable: true, enumerable: true, configurable: true});
	}
	HEARDWIN.set(r.heard, win);
	r.env = N.frameglobal(own, win);
}

function framecode(r, text, url) {
	const [bad, v] = N.evalin(r.env, text, url);
	if (bad)
		report(v, r.heard);
}

// one of its scripts, element i
function framescript(r, d, i, text, url) {
	const was = d._script, at = d._at, ops = ceops, queue = CEQUEUE;
	ceops = 0;
	CEQUEUE = [];
	hidden(d, {_script: scripttype(i) === 'classic' ? wrap(i) : null, _at: i});
	try {
		framecode(r, text, url);
	} finally {
		(ceops = ops, CEQUEUE = queue);
		hidden(d, {_script: was || null, _at: at || 0});
	}
}

const FRAMERAN = new Set();	// the script elements that have
// whether i is one to run, and has not been
function frametorun(r, i) {
	if (FRAMERAN.has(i) || !scriptns(i) || scripttype(i) !== 'classic' || N.ns(i) === 0 && N.attr(i, 'nomodule') !== null)
		return false;
	const src = scriptsrc(i);
	return src !== null || scripttext(i) !== '';
}
// i run, and then done called: at once if it is all there
function framerun(r, i, done) {
	const d = r.doc, src = scriptsrc(i);
	FRAMERAN.add(i);
	const about = d.URL.startsWith('about:');	// (held to the page's policy, as its own is)
	if (src === null) {
		const text = scripttext(i);
		if (!(about && cspinline('script-src-elem', i, text)))
			framescript(r, d, i, text, d.URL);
		return done();
	}
	const u = src.trim() === '' ? null : parseurl(src.trim(), d.baseURI), url = u && serialize(u);
	if (!url || about && cspscript(url, {nonce: String(wrap(i).nonce || ''), integrity: '', parser: true, el: wrap(i)})) {
		queuetask(() => { r.doc === d && fire(wrap(i), 'error', {}); done(); });
		return undefined;
	}
	const got = (x) => {
		if (r.doc !== d || r.gone)
			return;
		if (!x.ok || scriptblocked(x))
			fire(wrap(i), 'error', {});
		else {
			framescript(r, d, i, bodychars(x.body, charsetof(x.header) || N.attr(i, 'charset') || d.characterSet), x.url);
			fire(wrap(i), 'load', {});
		}
		done();
	}, p = prefetch(url, scriptmode(i));
	p.r ? queuetask(() => got(p.r)) : p.then.push(got);
	return undefined;
}

// the page d that frame r has loaded: its scripts, its events, and then done
function framestart(r, d, done) {
	const n = idof(d), on = () => r.doc === d && !r.gone;
	framebegin(r);
	hidden(d, {_state: 'loading'});
	const body = d.body;
	if (body)	// (a window's handlers, that its body has the attributes for)
		for (const t of [...WINDOWEVENTS, ...WINDOWSTOO]) {
			const s = N.attr(idof(body), 'on' + t);
			if (s !== null)
				r.heard['on' + t] = inlinehandler(body, 'on' + t, s, true);
		}
	const late = (i) => N.ns(i) === 0 && N.attr(i, 'src') !== null && N.attr(i, 'defer') !== null && N.attr(i, 'async') === null;
	const next = () => {
		if (!on())
			return;
		const l = N.descendants(n, 'name', 'script').filter((i) => frametorun(r, i)), i = l.find((e) => !late(e)) ?? l[0];
		if (i !== undefined) {
			framerun(r, i, () => queuetask(next));
			return;
		}
		hidden(d, {_state: 'interactive'});
		fire(d, 'readystatechange', {});
		fire(d, 'DOMContentLoaded', {bubbles: true});
		queuetask(() => {
			if (!on())
				return;
			hidden(d, {_state: 'complete'});
			fire(d, 'readystatechange', {});
			r.heard.dispatchEvent(trusted(new Event('load')));
			on() && done();
		});
	};
	next();
}

// a script put in the document of a frame whose scripts run
function framescriptin(d, i) {
	const r = FRAMEDOCS.get(d);
	if (r && r.env && r.envdoc === r.doc && !STARTED.has(i) && frametorun(r, i)) {
		STARTED.add(i);
		framerun(r, i, () => {});
	}
}

// what of nodes, put in a frame's document, is a script
function framescripts(nodes) {
	for (const n of nodes) {
		const p = N.parent(n);
		if (p && N.name(p) === 'script')
			scriptinserted(p);	// (it has text now)
		if (N.kind(n) === ELEMENT)
			for (const i of N.name(n) === 'script' ? [n] : N.descendants(n, 'name', 'script'))
				scriptinserted(i);
	}
}

// s written by a script of d's as it runs: put where the script is, and what of it is a script run
function framewritein(d, s) {
	const at = d._at, r = d._frame, p = N.parent(at) || idof(d.body || d), before = N.parent(at) ? N.next(at) : 0;
	d._pend = (d._pend || '') + s;
	if (/<[^>]*$/.test(d._pend) || (d._pend.match(/<script\b/gi) || []).length > (d._pend.match(/<\/script/gi) || []).length)
		return;	// (a tag, or a script, that is not all there)
	const l = fragparse(d._pend, p), into = N.name(p) === 'head' && l.some((k) => N.kind(k) === ELEMENT && !/^(script|style|link|meta|title|base|template|noscript)$/.test(N.name(k))) && d.body ? idof(d.body) : p;
	d._pend = '';
	for (const k of l)
		insertnode(into, wrap(k), into === p ? before : 0);
	for (const k of l)
		for (const i of N.kind(k) === ELEMENT ? N.name(k) === 'script' ? [k] : N.descendants(k, 'name', 'script') : [])
			if (r.doc === d && frametorun(r, i))
				framerun(r, i, () => {});
}

// d, a page a script has written: what scripts it has that have not run
function framewrote(d) {
	const r = d._frame;
	if (!r || !N.frameruns(r.el))
		return;
	framebegin(r);
	for (const i of N.descendants(idof(d), 'name', 'script'))
		if (r.doc === d && frametorun(r, i))
			framerun(r, i, () => {});
}
