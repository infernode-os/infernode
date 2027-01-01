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
	r.modmap = null;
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
			if (typeof fn !== 'function') {
				fn = ttvet('Script', fn, 'Window ' + name);
				if (evalblocked(fn))
					return 0;
			}
			const by = N.referrer();
			return f(() => {
				if (r.gone || r.doc !== d)
					return;
				if (typeof fn === 'function')
					fn.apply(win, a);
				else if (!keptto(r))
					framecode(r, fn, d.URL, by);
			}, ms);
		}})[name];
		defineProperty(own, 'setTimeout', {value: timer(setTimeout, 'setTimeout'), writable: true, enumerable: true, configurable: true});
		defineProperty(own, 'setInterval', {value: timer(setInterval, 'setInterval'), writable: true, enumerable: true, configurable: true});
	}
	HEARDWIN.set(r.heard, win);
	r.env = N.frameglobal(own, win);
	// its eval and Function are of its names, whoever calls them
	defineProperty(own, 'eval', {value: N.frameeval(r.env, !r.doc._served), writable: true, enumerable: false, configurable: true});
	const made = (a) => {
		const [bad, v] = N.evalin(r.env, '(' + Function(...a) + '\n)', undefined, N.referrer());	// (made here first, for what is no function's)
		if (bad)
			throw v;
		return v;
	};
	defineProperty(own, 'Function', {value: new Proxy(Function, {apply: (F, o, a) => made(a), construct: (F, a, by) => by === own.Function ? made(a) : Reflect.construct(F, a, by)}), writable: true, enumerable: false, configurable: true});
}

function framecode(r, text, url, refer) {
	const [bad, v] = N.evalin(r.env, text, url, refer);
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
		const base = url === d.URL ? d.baseURI : url;	// (what import() in it is of, as runscript has it)
		framecode(r, text, url, /^use-credentials$/i.test(N.attr(i, 'crossorigin') || '') ? base + CREDSENT : base === url ? undefined : base);
	} finally {
		(ceops = ops, CEQUEUE = queue);
		hidden(d, {_script: was || null, _at: at || 0});
	}
}

const FRAMERAN = new Set();	// the script elements that have
// A <meta> in what is written or put in a frame may say a policy of its
// own.  The host asks that of what it loaded (N.frameruns); neither keeps
// a frame's scripts to one, so there none run.
const policed = (d) => N.descendants(idof(d), 'name', 'meta').some((i) => /^\s*content-security-policy\s*$/i.test(N.attr(i, 'http-equiv') || ''));
// Asked again when the document has changed; and once it has one it is
// kept to it, though it is taken out.
function keptto(r) {
	if (!r.policed && r.doc && r.polgen !== N.gen()) {
		r.polgen = N.gen();
		r.policed = policed(r.doc);
	}
	return !!r.policed;
}
// whether i is one to run, and has not been
function frametorun(r, i) {
	if (keptto(r) || FRAMERAN.has(i) || !scriptns(i) || !['classic', 'module'].includes(scripttype(i)) || scripttype(i) === 'classic' && N.ns(i) === 0 && N.attr(i, 'nomodule') !== null)
		return false;
	const src = scriptsrc(i);
	return src !== null || scripttext(i) !== '';
}
// module i run, once all it imports has come
async function framemodule(r, i, parsed, done) {
	const d = r.doc, src = scriptsrc(i), free = !!d._served, integrity = N.attr(i, 'integrity') || '';
	const u = src === null || src.trim() === '' ? null : parseurl(src.trim(), d.baseURI), url = u && serialize(u);
	const nonce = String(wrap(i).nonce || '');
	let text = src === null ? scripttext(i) : '';
	if (TTNEEDED && !free && !parsed && src === null && TTSCRIPT.get(i) !== text)
		try {
			text = ttpassed('Script', text, (N.ns(i) === 1 ? 'SVG' : 'HTML') + 'ScriptElement text', wrap(i));
		} catch (x) {
			return done();
		}
	const opts = {creds: lowascii(N.attr(i, 'crossorigin') || '') === 'use-credentials' ? 'include' : 'same-origin', nonce, asked: url, of: r, free};
	let rec = null;
	if (src === null) {
		if (free || !cspinline('script-src-elem', i, text))
			rec = modulerecord(text, d.baseURI, true, opts);
		else
			return done();
	} else if (url && (free || !cspscript(url, {nonce, integrity, parser: parsed, el: wrap(i)})))
		rec = await fetchmodule(url, '', opts, integrity);
	const whole = rec && await modulegraph(rec);
	if (r.doc !== d || r.gone)
		return undefined;
	if (docof(i) !== d)	// (moved elsewhere since: it neither runs nor is told of, HTML 4.12.1.1)
		return done();
	if (!whole)
		fire(wrap(i), 'error', {});
	else {
		if (!keptto(r))
			{
				hidden(d, {_nowrites: true});
				try { runmodule(rec, r.heard); } finally { hidden(d, {_nowrites: false}); }
			}
		if (src !== null)
			fire(wrap(i), 'load', {});
	}
	return done();
}
// i run, and then done called: at once if it is all there.  parsed: it is
// there as markup, not put in by a script
function framerun(r, i, parsed, done) {
	const d = r.doc, src = scriptsrc(i);
	FRAMERAN.add(i);
	if (scripttype(i) === 'module')
		return framemodule(r, i, parsed, done);
	// what did not come from a server is the page's words, and held to the page's policy (HTML 7.1.4)
	const ours = !d._served;
	if (parsed)
		PARSERSCRIPT.add(i);
	if (src === null) {
		let text = scripttext(i);
		if (TTNEEDED && ours && !parsed && TTSCRIPT.get(i) !== text)
			try {
				text = ttpassed('Script', text, (N.ns(i) === 1 ? 'SVG' : 'HTML') + 'ScriptElement text', wrap(i));
			} catch (x) {
				return done();
			}
		if (!(ours && cspinline('script-src-elem', i, text)))
			framescript(r, d, i, text, d.URL);
		return done();
	}
	const u = src.trim() === '' ? null : parseurl(src.trim(), d.baseURI), url = u && serialize(u);
	const integrity = N.attr(i, 'integrity') || '', csp = {nonce: String(wrap(i).nonce || ''), integrity, parser: parsed, el: wrap(i)};
	if (!url || ours && cspscript(url, csp)) {
		queuetask(() => { r.doc === d && fire(wrap(i), 'error', {}); done(); });
		return undefined;
	}
	const got = (x) => {
		if (r.doc !== d || r.gone || GONESCRIPTS.has(i))
			return;
		const bad = integrity !== '' && x.ok && !integral(integrity, x.body);
		if (bad)
			N.log(`a frame's script was not run: ${url}: its integrity is not what was asked for`);
		if (!x.ok || bad || scriptblocked(x) || ours && x.url !== url && cspscript(x.url, {...csp, sent: true}))
			fire(wrap(i), 'error', {});
		else {
			framescript(r, d, i, bodychars(x.body, charsetof(x.header) || N.attr(i, 'charset') || d.characterSet), x.url);
			fire(wrap(i), 'load', {});
		}
		done();
	}, p = prefetch(url, scriptmode(i), true);
	p.r ? queuetask(() => got(p.r)) : p.then.push(got);
	return undefined;
}

// the page d that frame r has loaded: its scripts, its events, and then done
function framestart(r, d, done) {
	const n = idof(d), on = () => r.doc === d && !r.gone;
	for (const i of N.descendants(n, 'name', 'link'))
		if (N.ns(i) === 0 && preloads(i) && (N.attr(i, 'href') || '').trim() !== '') {
			const u = inframeurl(i, N.attr(i, 'href').trim());
			if (u !== null && !LINKTOLD.has(i)) {
				LINKTOLD.set(i, N.attr(i, 'rel') + ' ' + u);
				preload(i, u, (status, st, u, header, body, err) => on() && fire(wrap(i), err !== undefined || status < 200 || status >= 300 ? 'error' : 'load', {}));
			}
		}
	// (the page's load waits for its, unless it is sent elsewhere meanwhile, which it then waits for)
	const held = r.starting = {}, turn = r.turn;
	FRAMELOAD.add(r.el);
	const over = () => {
		if (r.starting === held && !r.gone)
			(r.starting = null, FRAMELOAD.delete(r.el));
	};
	framebegin(r);
	hidden(d, {_state: 'loading'});
	const body = d.body;
	if (body)	// (a window's handlers, that its body has the attributes for)
		for (const t of [...WINDOWEVENTS, ...WINDOWSTOO]) {
			const s = N.attr(idof(body), 'on' + t);
			if (s !== null)
				r.heard['on' + t] = inlinehandler(body, 'on' + t, s, true);
		}
	const late = (i) => N.ns(i) === 0 && (N.attr(i, 'src') !== null && N.attr(i, 'defer') !== null || scripttype(i) === 'module') && N.attr(i, 'async') === null;
	// (those it came with: one that a script's innerHTML makes never runs, one it puts in runs as it does)
	const all = N.descendants(n, 'name', 'script');
	const next = () => {
		if (!on())
			return over();
		const l = all.filter((i) => framedoc(i) === n && frametorun(r, i)), i = l.find((e) => !late(e)) ?? l[0];
		if (i !== undefined) {
			framerun(r, i, true, () => queuetask(next));
			return;
		}
		hidden(d, {_state: 'interactive'});
		fire(d, 'readystatechange', {});
		fire(d, 'DOMContentLoaded', {bubbles: true});
		queuetask(() => framepictured(r, d, () => {
			if (!on())
				return over();
			over();
			hidden(d, {_state: 'complete'});
			fire(d, 'readystatechange', {});
			r.heard.dispatchEvent(trusted(new Event('load')));
			on() && r.turn === turn && done();
		}));
	};
	next();
}

// a script put in the document of a frame whose scripts run
function framescriptin(d, i) {
	const r = FRAMEDOCS.get(d);
	if (!r || STARTED.has(i) || !frametorun(r, i))
		return;
	if (!(r.env && r.envdoc === r.doc) && r.doc && r.doc.URL === 'about:blank' && N.frameruns(r.el))
		framebegin(r);	// (the first in a page with nothing in it, which has had none to begin with)
	if (r.env && r.envdoc === r.doc) {
		STARTED.add(i);
		framerun(r, i, false, () => scriptran(i));
	}
}

// what of nodes, put in a frame's document, is a script
function framescripts(nodes) {
	for (const n of nodes)	// (a policy's <meta> among them holds from here on, for as long as the page is there)
		if (N.kind(n) === ELEMENT && (N.name(n) === 'meta' || N.first(n))) {
			const d = framedoc(n), r = d && FRAMEDOCS.get(d);
			if (r)
				keptto(r);
		}
	for (const n of nodes) {
		const p = N.parent(n);
		if (p && N.name(p) === 'script')
			scriptinserted(p);	// (it has text now)
		if (N.kind(n) === ELEMENT)
			for (const i of N.name(n) === 'script' ? [n] : N.descendants(n, 'name', 'script'))
				scriptinserted(i);
	}
}

const scriptopen = (s) => (s.match(/<script\b/gi) || []).length > (s.match(/<\/script/gi) || []).length;
// s written by a script of d's as it runs: put where the script is, and what of it is a script run
function framewritein(d, s) {
	const at = d._at, r = d._frame, p = N.parent(at) || idof(d.body || d), before = N.parent(at) ? N.next(at) : 0;
	d._pend = (d._pend || '') + s;
	if (/<[^>]*$/.test(d._pend) || scriptopen(d._pend))
		return;	// (a tag, or a script, that is not all there)
	const l = fragparse(d._pend, p), into = N.name(p) === 'head' && l.some((k) => N.kind(k) === ELEMENT && !/^(script|style|link|meta|title|base|template|noscript)$/.test(N.name(k))) && d.body ? idof(d.body) : p;
	d._pend = '';
	for (const k of l)
		insertnode(into, wrap(k), into === p ? before : 0);
	for (const k of l)
		for (const i of N.kind(k) === ELEMENT ? N.name(k) === 'script' ? [k] : N.descendants(k, 'name', 'script') : [])
			if (r.doc === d && frametorun(r, i))
				framerun(r, i, true, () => {});
}

// d, a page a script has written, all of it parsed again: what scripts it
// has that have not run.  Those that have are the first so many, whatever
// their elements now are; one with its end still to come waits for it.
function framewrote(d) {
	const r = d._frame;
	if (!r || !N.frameruns(r.el))
		return;
	if (keptto(r))
		return;
	framebegin(r);
	const l = N.descendants(idof(d), 'name', 'script'), ran = d._ran || 0;
	for (const i of l.slice(0, ran))
		FRAMERAN.add(i);
	const mid = l.length > ran && d._writing !== null && d._writing !== undefined && scriptopen(d._writing);
	hidden(d, {_ranmid: mid, _ran: l.length - (mid ? 1 : 0)});
	for (const i of l.slice(ran, d._ran))
		if (r.doc === d && frametorun(r, i))
			framerun(r, i, true, () => {});
}
