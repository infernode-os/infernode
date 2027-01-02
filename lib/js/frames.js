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
const FRAMEPUT = new Map();	// a frame -> its turn among those put in its document
let frameput = 0;
const FRAMEDOCS = new Map();	// a frame's document's node -> its record
const FRAMELOAD = new Set();	// those waited for, by the window's load event too
const FRAMELATE = [];	// events of those that came before the page's scripts had run

// (an object whose data has come as a document is one too, and is marked: page.b's objectframes)
const isobject = (i) => N.ns(i) === 0 && (N.name(i) === 'object' || N.name(i) === 'embed');
const isframe = (i) => N.ns(i) === 0 && (N.name(i) === 'iframe' || N.name(i) === 'frame') || isobject(i) && N.attr(i, '\0framed') !== null;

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
	if (isobject(i)) {
		const u = N.attr(i, '\0framed');
		return u === null || /^about:blank([?#]|$)/i.test(u) ? null : u;
	}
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
	if (FRAMESTOCOME !== null && FRAMESTOCOME.has(i))
		return null;
	if (!connected(i))
		return framein2(i);
	r = {el: i, win: null, doc: null, name: N.attr(i, 'name') || ''};
	FRAMERECS.set(i, r);
	frameindex();
	const said = framesaid(i), src = (N.attr(i, 'src') || '').trim();
	frameblank(r);
	if (said === null && /^about:blank[?#]/i.test(src))	// (with what is after it: HTML 4.8.5)
		hidden(r.doc, {_url: serialize(parseurl(src))});
	if (said !== null && !isjsurl(said) && !framelazy(i))
		FRAMELOAD.add(i);
	return r;
}
// a frame in a frame's document: one that says nothing of what it shows
// has a document of its own to be written in, and any other the page the
// host has for it once that is there (framecame)
function framein2(i) {
	if (!framedoc(i))
		return null;
	const r = {el: i, win: null, doc: null, name: N.attr(i, 'name') || ''};
	FRAMERECS.set(i, r);
	frameblank(r);
	const said = framesaid(i);
	if (said !== null && !isjsurl(said) && !isbloburl(said) && !framelazy(i))
		framecame(i);
	return r;
}
const isjsurl = (u) => /^javascript:/i.test(u);

// document d is what frame r shows
function framehas(r, d) {
	if (r.doc) {
		FRAMEDOCS.delete(idof(r.doc));
		SELECTIONS.delete(idof(r.doc));
		hidden(r.doc, {_frame: null});
	}
	r.doc = d;
	hasframed ||= !!d;
	r.policed = false;
	r.polgen = -1;
	if (d) {
		hidden(d, {_frame: r, _of: r});	// (_of: still, once the frame has gone)
		FRAMEDOCS.set(idof(d), r);
		framemirrors(d);
	}
}

// nothing yet, which its page's scripts may put something in
function frameblank(r) {
	r.sentto = null;
	const d = newdoc(HTMLDocument, HTMLTYPE, 0), html = N.create(ELEMENT, 'html', 0);
	N.insert(html, N.create(ELEMENT, 'head', 0), 0);
	N.insert(html, N.create(ELEMENT, 'body', 0), 0);
	N.insert(idof(d), html, 0);
	hidden(d, {_url: 'about:blank', _quirks: true, _charset: N.charset(), _over: docof(r.el), _from: docof(r.el).baseURI});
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
	else if (isbloburl(said))
		frameblob(r, said);
}

// one a script puts in as the page comes: window[0] is there and, if it says
// nothing of what it shows, all it is to have
function framenow(i) {
	frameindex();
	if (framesaid(i) === null && !FRAMERECS.has(i)) {
		framerec(i);
		fire(wrap(i), 'load', {});
	}
}

// its element says a place in the blank page it shows (about:blank#x)
function framehere(i) {
	const r = FRAMERECS.get(i), src = (N.attr(i, 'src') || '').trim();
	if (!r || !r.doc || src === '' || framesaid(i) !== null)
		return false;
	const p = parseurl(src, docof(i).baseURI);
	if (!p || p.fragment === null || !framefragment(r, serialize(p), false))
		return false;
	FRAMELOAD.delete(i);
	N.framego(i, 'stay');
	return true;
}

// its element says something else
function framegoes(i, same = false) {
	const r = framerec(i);
	if (r)
		(r.turn = {}, r.refer = null);	// (whose page the element is told of: not one it is leaving)
	if (framehere(i))
		return;
	if (!r || loading && FRAMELOAD.has(i) && !r.starting)
		return;
	r.starting = r.sentto = null;
	for (let k; (k = FRAMELATE.indexOf(i)) >= 0; )	// (nobody has been told of what it showed: nor will be)
		FRAMELATE.splice(k, 1);
	const said = framesaid(i);
	if (said === null) {
		FRAMELOAD.delete(i);
		N.framego(i, '');
		frameblank(r);
		queuetask(() => FRAMERECS.get(i) === r && fire(wrap(i), 'load', {}));
	} else if (isjsurl(said))
		framejs(r, said);
	else if (isbloburl(said))
		frameblob(r, said);
	else if (!framelazy(i)) {
		FRAMELOAD.add(i);
		same && N.framego(i, 'again');
	}
}

// a javascript: address: what it gives, if text, is the page shown (gone: a
// script sent the window there, and is told of nothing else)
function framejs(r, u, gone = false) {
	queuetask(() => {
		if (FRAMERECS.get(r.el) !== r || !r.doc || N.attr(r.el, 'sandbox') !== null || keptto(r))
			return;
		if (cspinline('script-src-elem', 0, u, true))
			return;
		let src = unpct(u.slice(u.indexOf(':') + 1));
		if (TTNEEDED)
			try {
				src = ttpassed('Script', src, 'Location href', null);
			} catch (x) {
				return;
			}
		const [bad, v] = N.eval(src, pageurl);
		if (bad)
			report(v);
		else if (typeof v === 'string') {
			N.framego(r.el, '');
			frameblank(r);
			hidden(r.doc, {_charset: 'UTF-8'});	// (whatever its page is in)
			framewritten(r.doc, v.toWellFormed());
		} else if (gone)
			return;
		fire(wrap(r.el), 'load', {});
	});
}

// One of the page's own blobs, which it alone has (the host knows of
// none): made here, as a page written into the frame is.  A sandboxed
// frame is of no origin, so what it shows is not the page's to see.
const isbloburl = (u) => /^blob:/i.test(u);
function frameblob(r, u) {
	const b = BLOBURLS.get(u.replace(/#.*/, '')), turn = r.blob = {};	// (as it is now: it may be revoked before then)
	FRAMELOAD.add(r.el);
	queuetask(() => {
		if (FRAMERECS.get(r.el) !== r || r.blob !== turn)
			return;
		FRAMELOAD.delete(r.el);
		N.framego(r.el, '');
		if (r.came)
			framenew(r);
		frameblank(r);
		r.came = true;
		r.search = r.hash = undefined;
		if (cspblocks(['frame-src', 'child-src', 'default-src'], u)) {
			framehas(r, null);
			return fire(wrap(r.el), 'load', {});
		}
		const box = N.attr(r.el, 'sandbox'), m = b && mimeparse(b._type), type = m ? m.type : '';
		const shut = box !== null && !/(^|\s)allow-same-origin(\s|$)/i.test(box);
		if (!b || shut || type !== '' && !/^(text\/(html|plain|xml)|application\/(xhtml\+)?xml|image\/svg\+xml)$/.test(type)) {
			framehas(r, null);
			return fire(wrap(r.el), 'load', {});
		}
		const said = m && m.params.get('charset'), text = bodychars(new Bin(bytestr(b._b)), said || document.characterSet);
		if (/xml$/.test(type)) {
			const d = new DOMParser().parseFromString(text, type);
			hidden(d, {_url: u, _over: docof(r.el), _from: docof(r.el).baseURI});
			framehas(r, d);
			N.framebind(r.el, idof(d), 0);
			const done = () => { element(r.el) && connected(r.el) && fire(wrap(r.el), 'load', {}); };
			return !keptto(r) && N.frameruns(r.el) ? framestart(r, d, done) : done();
		}
		hidden(r.doc, {_url: u, _charset: said || document.characterSet, _writing: type === 'text/plain' || type === '' ?
			'<!doctype html><pre style="word-wrap: break-word; white-space: pre-wrap;">\n' + text.replace(/&/g, '&amp;').replace(/</g, '&lt;') + '</pre>' : text});
		frameclose(r.doc);
	});
}

function frameout(i) {
	const r = FRAMERECS.get(i);
	if (!r)
		return;
	FRAMERECS.delete(i);
	FRAMEPUT.delete(i);
	FRAMELOAD.delete(i);
	r.last = r.doc;	// (its window goes on having it)
	framehas(r, null);
	r.gone = true;
	if (r.last)	// (and the frames in it with it)
		framesof(idof(r.last)).forEach(frameout);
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

// What document.referrer is in a page that document d sent a frame to, by
// the referrer policy said there or d's own.  It is for the page's
// scripts alone, which may read both documents; no server is sent it.
function referred(d, policy = '') {
	while (d && /^about:/i.test(d.URL) && d._over)
		d = d._over;
	const u = d ? parseurl(d.URL) : null;
	if (!u || !/^https?:$/.test(u.protocol))
		return '';
	policy = lowascii(policy);
	if (!POLICIES.includes(policy) || policy === '')
		for (const m of N.descendants(idof(d), 'name', 'meta'))
			if (N.ns(m) === 0 && lowascii(N.attr(m, 'name') || '') === 'referrer') {
				const p = lowascii((N.attr(m, 'content') || '').trim());
				policy = {never: 'no-referrer', always: 'unsafe-url', default: '', 'origin-when-crossorigin': 'origin-when-cross-origin'}[p] ?? (POLICIES.includes(p) && p !== '' ? p : policy);
			}
	if (policy === 'no-referrer')
		return '';
	if (policy === 'origin' || policy === 'strict-origin')
		return origin(u) + '/';
	return serialize({...u, username: '', password: '', fragment: null});
}

// a <meta http-equiv=refresh> a script puts in once the page is there (the
// host has those that come with it: browser.b's refresh)
function refreshmeta(i) {
	if (loading && !framedoc(i) || N.ns(i) !== 0 || lowascii(N.attr(i, 'http-equiv') || '') !== 'refresh' || yettocome(i))
		return;
	const m = /^[\t\n\f\r ]*(\d+|(?=\.))[\d.]*(?:(?=[\t\n\f\r ;,])[\t\n\f\r ]*[;,]?[\t\n\f\r ]*([^]*))?$/.exec(N.attr(i, 'content') || ''), d = docof(i), r = framedoc(i) ? FRAMEDOCS.get(framedoc(i)) : null;
	if (!m || !r && !connected(i))
		return;
	const box = r ? N.attr(r.el, 'sandbox') : null;
	if (box !== null && !sandboxhas(box, 'allow-scripts'))
		return;
	let to = m[2] || '';
	to = (/^url[\t\n\f\r ]*=[\t\n\f\r ]*([^]*)$/i.exec(to) || [to, to])[1];
	to = (/^(["'])([^]*?)(?:\1[^]*)?$/.exec(to) || [to, to, to])[2].trim();
	const u = parseurl(to === '' ? d.URL : to, d.baseURI);
	u && !isjsurl(serialize(u)) && settimer(() => {
		if (!r)
			navigate(serialize(u), true);
		else if (r.doc === d && !r.gone) {
			framesend(r, serialize(u));
			r.refer = referred(d);
		}
	}, Math.min(+m[1] || 0, 1e6) * 1000, [], false);
}

// the host says frame i has loaded a page
function framecame(i) {
	if (!element(i) || !indocument(i) || !isframe(i))
		return;
	const inner = !connected(i);	// (in a frame's page)
	if (!inner && ahead(i)) {
		FRAMESAHEAD.includes(i) || FRAMESAHEAD.push(i);
		return;
	}
	if (inner && !FRAMERECS.has(i)) {
		framerec(i);	// (which asks for it)
		return;
	}
	const r = framerec(i), said = N.frameload(i);
	if (said === null)	// (it is not there yet, or is had)
		return;
	const first = !r.came, was = r.doc ? r.doc.URL : null, [n, what] = said;
	// (sent there by a script, by what its element says, or by the page it showed: a link in it, a refresh)
	const refer = r.refer ?? (first || FRAMELOAD.has(i) ? referred(docof(i), N.attr(i, 'referrerpolicy') || '') : r.doc ? referred(r.doc) : '');
	r.refer = null;
	FRAMELOAD.delete(i);
	r.starting = null;
	r.subs = n === 0 && what ? what.split('\n').slice(1).map((name) => ({el: r.el, win: null, doc: null, name, up: r})) : [];	// (another origin's: the frames it has)
	if (n < 0) {	// (there is no page there: nothing is told)
		r.going = r.over = null;
		return;
	}
	if (r.came)
		framenew(r);	// (the first goes on with the window it was made with: HTML 7.4.2.4)
	r.came = true;
	if (n) {
		const [url, ctype, charset, quirks, xml] = what.split('\n');
		let type = lowascii((ctype || HTMLTYPE).split(';')[0].trim());
		if (/^(image\/(?!svg)|text\/plain)/.test(type) === false && xml !== '1')
			type = HTMLTYPE;
		const d = newdoc(xml === '1' ? XMLDocument : HTMLDocument, type, n);
		hidden(d, {_url: url, _xml: xml === '1', _quirks: quirks === '1', _charset: charset || 'windows-1252', _over: docof(i), _from: docof(i).baseURI, _referrer: refer, _served: /^https?:/i.test(url)});
		if (xml === '1')
			prefixed(n);
		started(N.children(n, true));
		shadowscame();
		r.search = r.hash = undefined;
		framehas(r, d);
		cenones(n);
	} else
		framehas(r, null);
	if (inner) {
		r.env = r.hist = null;
		const outer = FRAMEDOCS.get(framedoc(i));
		framesin(r);
		if (outer && outer.inner)	// (it comes with that: told of before it)
			outer.inner.push(r);
		else
			framepictured(r, r.doc, () => indocument(i) && fire(wrap(i), 'load', {}));
		return;
	}
	const back = !!r.going;
	framearrived(r, first, was);
	framesin(r);
	const done = () => {
		if (loading)
			FRAMELATE.push(i);
		else if (element(i) && connected(i))
			fire(wrap(i), 'load', {});
		if (!back)
			framelands(r);
	};
	if (n && !keptto(r) && N.frameruns(i))
		framestart(r, r.doc, done);
	else
		framepictured(r, r.doc, done);
}
// frame r's page is shown where its address's fragment is, and the page it
// is in where the frame is (CSSOM View's "scroll a target into view"); an
// image's is the image's own affair
function framelands(r) {
	const u = r.doc && !r.gone && parseurl(r.doc.URL);
	if (!u || !u.fragment || r.doc.contentType === 'image/svg+xml')
		return;
	const el = r.doc.getElementById(u.fragment) || r.doc.getElementById(decoded(u.fragment));
	if (el)
		queuetask(() => !r.gone && el.isConnected && el.scrollIntoView());
}
// the frames in the page frame r has loaded, which came with it
function framesin(r) {
	if (!r.doc)
		return;
	r.inner = [];
	for (const i of N.descendants(idof(r.doc), 'name', '*'))
		if (isframe(i) && !FRAMERECS.has(i))
			framerec(i);
}
// then done, once the pictures of frame r's page have come and each been
// told of (HTML 13.2.7: they hold its load event)
function framepictured(r, d, then) {
	const told = () => {	// (the load events of the frames in it, then its own)
		const l = r.inner || [];
		r.inner = null;
		for (const q of l)
			indocument(q.el) && fire(wrap(q.el), 'load', {});
		then();
	};
	const l = d ? N.descendants(idof(d), 'name', 'img').filter((i) => N.ns(i) === 0 && imgsource(i) && !/^lazy$/i.test(N.attr(i, 'loading') || '')) : [];
	if (!l.length)
		return told();
	for (const i of l)
		IMGTOLD.has(i) || imgwait(i);
	const until = Date.now() + LOADWAIT;
	(function look() {
		if (r.doc !== d || r.gone)
			return;
		if (l.some((i) => IMGWAIT.has(i) && indocument(i) && !noimage(i) && N.image(i)[0] === 0) && Date.now() < until)
			return void settimer(look, 10, [], false);
		l.some((i) => IMGWAIT.has(i)) && (TIMERS.delete(imgtimer), imgask());
		r.doc === d && !r.gone && told();
	})();
}

function heardby(r) {
	const h = new FrameHeard();
	hidden(h, {_rec: r});
	return h;
}

// frame r's window is another page's: what was left on it has gone, and what listened
function framenew(r) {
	if (!r.win)
		return;
	r.own = r.build();
	r.heard = heardby(r);
	r.env = r.hist = null;
}

// in the page's document, or a frame's of its
function indocument(i) { return connected(i) || framedoc(i) !== 0; }

// frame r sent to url, by POST with a body
function framesend(r, url, ctype, body) {
	if (r.gone || r.leaving)	// (being asked whether it may be left, it goes nowhere else: HTML 7.4.2.2)
		return;
	FORMPLAN.delete(r);
	r.blob = r.starting = null;
	if (r.env && r.envdoc === r.doc) {	// (nobody is asked whether to stay: no frame has been used as a person uses one)
		r.leaving = true;
		try { r.heard.dispatchEvent(trusted(new BeforeUnloadEvent('beforeunload', {cancelable: true}))); } finally { r.leaving = false; }
	}
	if (r.gone)
		return;
	if (isbloburl(url))
		return frameblob(r, url);
	const from = running();
	r.refer = referred(from ? from.doc : document);
	FRAMELOAD.add(r.el);
	// (the last of what a script sends it to in one go is where it goes:
	// each opened a connection of its own, and a loop of them took every
	// file descriptor there was)
	const first = !r.sentto;
	r.sentto = body === undefined ? [url] : [url, ctype, body];
	if (first)
		Promise.resolve().then(() => {
			const to = r.sentto;
			r.sentto = null;
			if (to && !r.gone)
				N.framego(r.el, ...to);
		});
}

// where element i's link or form opens, by its attribute a or its
// document's <base target>: G, the page's place; a frame's record; null,
// a window there is not
function opensin(i, a) {
	const d = framedoc(i);
	let t = N.attr(i, a);
	if (!t) {	// (an empty one is none, as browsers have it)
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

// the same of frame r's window
function frameopens(r, u, t) {
	const at = lowascii(t);
	if (at !== '_self' && at !== '_parent' && at !== '_top')
		return G.open(u === '' || !r.doc ? u : serialize(parseurl(u, r.doc.baseURI) || pageparsed()), t);
	const w = at === '_self' ? r.win : at === '_top' ? G : r.gone ? null : framewin(r).parent;
	const p = u === '' ? null : parseurl(u, r.doc ? r.doc.baseURI : undefined);
	if (u !== '' && !p)
		throw domerr('SyntaxError', "Failed to execute 'open' on 'Window': Unable to open a window with invalid URL '" + u + "'.");
	if (p && w)
		w.location.href = serialize(p);
	return w;
}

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

// nothing hears of anything in document d any more, nor in its window (the
// document open steps, HTML 8.4.1)
function unheard(d) {
	const none = (t) => {
		const m = LISTENERS.get(t);
		if (m) {
			for (const l of m.values())
				for (const e of l)
					e.removed = true;	// (those of an event on its way too)
			m.clear();
		}
		HANDLERS.has(t) && HANDLERS.get(t).clear();
		if (isnode(t) && N.kind(idof(t)) === ELEMENT)
			for (const k of t.getAttributeNames())
				if (k.startsWith('on')) {
					HANDLERS.has(t) || HANDLERS.set(t, new Map());
					HANDLERS.get(t).set(k.slice(2), null);
				}
	};
	const walk = (i) => {
		if (W[i]) {
			none(W[i]);
			if (W[i]._shadowroot)
				walk(idof(W[i]._shadowroot));
		}
		for (const c of N.children(i, false))
			walk(c);
	};
	walk(idof(d));
	const r = d._of;
	if (r && (r.doc === d || r.gone && r.last === d) && r.heard) {
		none(r.heard);
		r.win && none(r.win);
	}
}
function frameopen(d) {
	unheard(d);
	hidden(d, {_writing: '', _kept: undefined, _shown: null, _put: false, _ran: 0, _served: false});	// (what is written is the page's words: its policy's)
	hidden(d, {_state: 'loading'});
	if (d._frame) {
		d._frame.came = true;	// (no longer the page it was made with)
		const by = framesrun ? WINFRAME.get(N.incumbent(true)) : null;
		if (!asleep(d) && by !== d._frame)
			hidden(d, {_url: (by && by.doc ? by.doc.URL : pageurl).replace(/#.*/, '')});	// (its address is now that of the page whose script opened it)
	}
	replaceall(idof(d), []);
	d._quirks = false;
	if (d._frame)
		N.framebind(d._frame.el, idof(d), 0);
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
	if (d._nowrites && typeof d._writing !== 'string')	// (a module's, as it runs: HTML 4.12.1.1's ignore-destructive-writes)
		return;
	if (d._writing === undefined || d._writing === null)
		frameopen(d);
	const root = d._frame ? null : d.documentElement;
	if (root && d._kept !== undefined && root.outerHTML !== d._kept && d.body) {	// (one in no window that a script has changed since: that stays, and this comes after it)
		for (const n of fragparse(s, idof(d.body)))
			insertnode(idof(d.body), wrap(n), 0);
		hidden(d, {_kept: null, _shown: d._writing});
		return;
	}
	d._writing += s;
	if (midtag(d._writing))
		return;
	if (d._writing.length < 4096)
		(framewritten(d, d._writing), d._frame || hidden(d, {_kept: d.documentElement ? d.documentElement.outerHTML : undefined}));
	else if (!d._written) {
		hidden(d, {_kept: undefined});
		hidden(d, {_written: true});
		Promise.resolve().then(() => { if (d._written) (d._written = false, framewritten(d, d._writing)); });
	}
}
function frameclose(d) {
	if (d._writing === undefined || d._writing === null)
		return;
	const s = d._writing;
	d._writing = null;	// (all of it is there)
	hidden(d, {_state: 'complete'});
	if (d._shown !== s || d._ranmid)	// (else it is all shown, and its scripts have run)
		framewritten(d, s);
	d._written = false;
	ceparsing = d;	// (its custom elements are made once all of it is there: it is parsed again at each write)
	try { ceins(N.children(idof(d), false)); } finally { ceparsing = null; }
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
	const [n, quirks, mode] = N.parsedoc(s, false, !!d._frame && N.frameruns(d._frame.el));	// (where scripts run a <noscript> is words)
	started(N.children(n, true));
	if ((d._frame || d._shadowed) && /shadowrootmode/i.test(s))
		declareshadows(n);
	const bare = typeof d._writing === 'string' && /^\s*(<!doctype[^>]*(>\s*)?)?$/i.test(s);	// (nothing begins the page itself yet)
	const typed = !bare || s.indexOf('>') >= 0;
	if (d._put === false && N.children(idof(d), false).length)	// (a script has put something there: the parser's own is dropped, HTML 13.2.6.4)
		return;
	d._put = true;
	d._quirks = quirks && typed;	// (what it is in is not known before its doctype is)
	replaceall(idof(d), N.children(n, false).filter((i) => !bare || typed && N.kind(i) === DOCTYPE), true);
	if (/customelementregistry/i.test(s))
		cenones(idof(d));
	if (d._frame)
		N.framebind(d._frame.el, idof(d), typed ? mode : 0);
	framemirrors(d);
	hidden(d, {_shown: bare ? null : s});
	bare || framewrote(d);
}
// its selects' <selectedcontent>s, as the parser fills them
function framemirrors(d) {
	const l = N.descendants(idof(d), 'name', 'selectedcontent');
	if (l.length)
		mirrors = true;
	for (const s of new Set([...l].map(mirrorof)))
		mirrorselect(s);
}

// ---- a frame's window ----

// what of the page's own window a frame's has as its own
const FRAMELENT = new Set(['navigator', 'performance', 'console', 'crypto', 'localStorage', 'sessionStorage', 'CSS', 'trustedTypes',
	'locationbar', 'menubar', 'personalbar', 'scrollbars', 'statusbar', 'toolbar', 'screen', 'devicePixelRatio', 'Math', 'JSON', 'Reflect', 'Atomics', 'Intl', 'NaN', 'Infinity', 'isSecureContext', 'crossOriginIsolated', 'origin', 'indexedDB', 'caches', 'speechSynthesis']);
function messageof(init, data) {	// (its data as given: undefined is no default)
	const e = trusted(new MessageEvent('message', init));
	e._f.data = data;
	return e;
}
const frameclosed = () => domerr('SecurityError', "Failed to read a named property from 'Window': Blocked a frame with origin \"" + origin(parseurl(pageurl)) + '" from accessing a cross-origin frame.');

// What a page has of another origin's (HTML 7.2.1.3): these of its window
// and its location, each a function of who asks's own, and nothing of any
// other name but what a promise or an Object's toString looks for.
const CROSSWIN = {window: 'g', self: 'g', location: 'gs', close: 0, closed: 'g', focus: 0, blur: 0, frames: 'g', length: 'g', top: 'g', opener: 'g', parent: 'g', postMessage: 1};
const CROSSLOC = {href: 's', replace: 1};
const CROSSNONE = ['then', Symbol.toStringTag, Symbol.hasInstance, Symbol.isConcatSpreadable];
const ours = (r) => r.doc !== null || r.gone;	// whether frame r's page is of the page's origin (or there is none there any more)
const isindex = (k) => typeof k === 'string' && /^(0|[1-9]\d*)$/.test(k);
// its property k: a window's with do w, a location's with do l
function crossprop(r, k, isloc, acts) {
	const subs = isloc ? [] : r.subs || [], table = isloc ? CROSSLOC : CROSSWIN;
	if (!isloc && isindex(k)) {
		if (+k < subs.length)
			return {value: framewin(subs[+k]), writable: false, enumerable: true, configurable: true};
		throw frameclosed();
	}
	if (typeof k === 'string' && Object.hasOwn(table, k)) {
		const what = table[k], by = running(), mine = (r.cross ??= new Map()).get(by) || r.cross.set(by, {}).get(by);
		const fn = (part, name, len, f) => mine[(isloc ? 'l' : 'w') + part + k] ??= defineProperty({[name](...a) { return f(...a); }}[name], 'length', {value: len, configurable: true});
		if (typeof what === 'number')
			return {value: fn('m', k, what, acts[k]), writable: false, enumerable: false, configurable: true};
		return {get: what.includes('g') ? fn('g', 'get ' + k, 0, acts[k]) : undefined, set: what.includes('s') ? fn('s', 'set ' + k, 1, acts['=' + k]) : undefined, enumerable: false, configurable: true};
	}
	const s = typeof k === 'string' && k !== '' ? subs.find((s) => s.name === k) : undefined;
	if (s)
		return {value: framewin(s), writable: false, enumerable: false, configurable: true};
	if (CROSSNONE.includes(k))
		return {value: undefined, writable: false, enumerable: false, configurable: true};
	throw frameclosed();
}
const crosskeys = (r, isloc) => [...isloc ? [] : (r.subs || []).map((s, k) => String(k)), ...Object.keys(isloc ? CROSSLOC : CROSSWIN), ...CROSSNONE];
// the handler h of a window or a location of frame r's, as it is while it is ours
function crosshandler(r, isloc, acts, h) {
	const of = (k) => crossprop(r, k, isloc, acts), no = () => { throw frameclosed(); };
	const self = isloc ? () => r.loc : () => r.win;	// (what inherits from it is none: Web IDL's invalid this)
	const astray = (k, to) => { if (to !== self() && (isloc ? k === 'href' : k === 'location')) throw new TypeError('Illegal invocation'); };
	return {
		get(s, k, to) {
			astray(k, to);
			if (ours(r))
				return h.get(s, k, to);
			const d = of(k);
			return 'value' in d ? d.value : d.get ? d.get() : no();
		},
		set(s, k, v, to) {
			astray(k, to);
			if (ours(r))
				return h.set(s, k, v, to);
			const d = of(k);
			d.set ? d.set(v) : no();
			return true;
		},
		has: (s, k) => ours(r) ? h.has(s, k) : of(k) !== undefined,
		getPrototypeOf: (s) => ours(r) ? h.getPrototypeOf(s) : null,
		setPrototypeOf: (s, p) => p === (ours(r) ? h.getPrototypeOf(s) : null),
		preventExtensions: () => false,
		getOwnPropertyDescriptor: (s, k) => ours(r) ? h.getOwnPropertyDescriptor(s, k) : of(k),
		defineProperty: (s, k, d) => ours(r) ? h.defineProperty(s, k, d) : no(),
		deleteProperty: (s, k) => ours(r) ? h.deleteProperty(s, k) : no(),
		ownKeys: (s) => ours(r) ? h.ownKeys(s) : crosskeys(r, isloc),
	};
}
// a frame's location, as a page has it
const FRAMELOCS = new WeakMap();	// that -> the FrameLocation it is of
function framelocation(r) {
	const l = new FrameLocation(r), known = (v) => typeof v === 'function' && !Object.hasOwn(l, v.name) ? bound(v) : v;
	const fns = new Map(), bound = (f) => fns.get(f) || fns.set(f, defineProperty({[f.name](...a) { return f.apply(this === p ? l : this, a); }}[f.name], 'length', {value: f.length, configurable: true})).get(f);
	const own = (k) => Object.getOwnPropertyDescriptor(l, k);
	const p = new Proxy({}, crosshandler(r, true, {'=href': (v) => l.assign(v), replace: (v) => l.replace(v)}, {
		get: (s, k) => own(k) ? l[k] : k !== 'constructor' && k in FrameLocation.prototype ? known(Reflect.get(l, k)) : l[k],
		set: (s, k, v) => Reflect.set(l, k, v),
		has: (s, k) => k in l,
		getPrototypeOf: () => Object.getPrototypeOf(l),
		getOwnPropertyDescriptor: (s, k) => { const d = own(k); return d && {...d, configurable: true}; },
		defineProperty: (s, k, d) => Reflect.defineProperty(l, k, {...d, configurable: true}),
		deleteProperty: (s, k) => Reflect.deleteProperty(l, k),
		ownKeys: () => Reflect.ownKeys(l),
	}));
	FRAMELOCS.set(p, l);
	return r.loc = p;
}

class FrameLocation {
	#r;
	constructor(r) { this.#r = r; }
	#u() {	// (HTML 7.2.4: of a frame taken out, about:blank, and going anywhere does nothing)
		if (this.#r.gone)
			return 'about:blank';
		if (!this.#r.doc)
			throw frameclosed();
		return this.#r.doc.URL;
	}
	get href() { return this.#u(); }
	set href(v) { this.assign(v); }
	#go(v, over) {
		if (this.#r.gone || this.#r.up)	// (a frame of another origin's page goes where that says)
			return;
		const u = resolve(v = str(v));
		if (u === null)
			throw domerr('SyntaxError', "'" + v + "' is not a valid URL.");
		if (isjsurl(u))
			return this.#r.doc && framejs(this.#r, u, true);
		if (!(this.#r.doc && framefragment(this.#r, u, over)))
			(over && (this.#r.over = true), framesend(this.#r, u));
	}
	assign(v) { this.#go(v, false); }
	replace(v) { this.#go(v, true); }
	reload() { this.#u(); if (this.#r.gone) return; this.#r.over = true; framesend(this.#r, this.#u()); }
	toString() { return this.#u(); }
	get ancestorOrigins() {
		this.#u();
		if (this.#r.gone)
			return [];
		const from = origin(parseurl(pageurl)), l = [from];
		for (let d = framedoc(this.#r.el); d; d = framedoc(FRAMEDOCS.get(d).el))	// (each it is in is of the page's origin, or it would not be had)
			l.push(from);
		return {...l, length: l.length, item: (k) => l[k] ?? null, contains: (s) => s === from};
	}
}
urlparts(FrameLocation, (l) => parseurl(l.href), (l, v) => l.assign(v));
locationprotocol(FrameLocation.prototype, (l) => l.href, (l, v) => l.assign(v));
locationhash(FrameLocation.prototype, (l) => l.href, (l, v) => l.assign(v));
defineProperty(FrameLocation.prototype, Symbol.toStringTag, {value: 'Location', configurable: true});

function framewin(r) {
	if (r.win)
		return r.win;
	const loc = framelocation(r);
	r.heard = heardby(r);
	const root = () => r.doc ? idof(r.doc) : 0, view = () => r.doc && !r.gone ? N.viewport(root()) : [0, 0, 0, 0];
	const over = () => { if (r.up) return framewin(r.up); const d = framedoc(r.el); return d ? framewin(FRAMEDOCS.get(d)) : G; };
	const got = {
		window: () => r.win, self: () => r.win, frames: () => r.win, globalThis: () => r.win,
		document: () => r.doc || r.last || null, location: () => loc, parent: () => r.gone ? null : over(), top: () => r.gone ? null : G, opener: () => null,
		frameElement: () => r.gone ? null : wrap(r.el), closed: () => !!r.gone || !!r.up && (r.up.gone || !r.up.subs.includes(r)), length: () => r.doc ? framesof(root()).length : 0,
		name: () => r.gone ? '' : r.name, status: () => '', event: () => undefined,
		innerWidth: () => view()[0], innerHeight: () => view()[1], outerWidth: () => N.viewport()[0], outerHeight: () => N.viewport()[1],
		scrollX: () => view()[2], scrollY: () => view()[3], pageXOffset: () => view()[2], pageYOffset: () => view()[3],
		screenX: () => 0, screenY: () => 0, screenLeft: () => 0, screenTop: () => 0, history: () => r.hist ??= new FrameHistory(r),
		customElements: () => r.doc || r.last ? ceof(idof(r.doc || r.last)) : null,
	};
	for (const k of ['locationbar', 'menubar', 'personalbar', 'scrollbars', 'statusbar', 'toolbar'])
		got[k] = () => (r.bars ??= {})[k] ??= madebar(r);
	const scrollby = (a, by) => promised(() => r.doc ? winscroll(a, by, root()) : Promise.resolve({interrupted: false}));
	r.build = () => (r.proto = Object.create(G.Window.prototype), Object.assign(Object.create(null), {	// (what each page there has anew: framenew)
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
			queuetask(() => { if (r.doc && (o === '*' || o === from)) r.heard.dispatchEvent(messageof({origin: from, source}, copy)); });
		},
		focus() { windowfocus(r.win); }, blur() {}, close() {}, stop() {}, print() {}, open: (url = '', name = '_blank') => frameopens(r, str(url), str(name)),
		CSSStyleSheet: new Proxy(CSSStyleSheet, {construct(C, a) {	// (one made here is for the document here)
			const s = new C(...a);
			s._doc = r.doc;
			return s;
		}}),
		BroadcastChannel: new Proxy(BroadcastChannel, {construct(C, a, by) {	// (one of a window that goes says no more)
			const x = Reflect.construct(C, a, by);
			MADEFOR.set(x, r.heard);
			return x;
		}}),
		DOMParser: new Proxy(DOMParser, {construct(C, a, by) {	// (what it reads is of the address here)
			const x = Reflect.construct(C, a, by);
			hidden(x, {_doc: r.doc});
			return x;
		}}),
		getComputedStyle: (el, pseudo) => computedstyle(nodeid(el), pseudo),
		getSelection: () => r.doc ? r.doc.getSelection() : null,
		matchMedia(q) { const m = matchMedia(q); hidden(m, {_at: root}); return m; },
		scroll: (...a) => scrollby(a, false), scrollTo: (...a) => scrollby(a, false), scrollBy: (...a) => scrollby(a, true),
	}));

	const lends = (k) => typeof k === 'string' && (FRAMELENT.has(k) || PLATFORM.has(k) && typeof G[k] === 'function' && k !== 'eval');
	(r.own = r.build(), r.got = got);
	const inside = (k) => {	// a frame of its own, by its place
		const l = r.doc && typeof k === 'string' && /^(0|[1-9]\d*)$/.test(k) ? framesof(root()) : [];
		return l.length && l[+k] ? wrap(l[+k]).contentWindow : undefined;
	};
	const acts = {...got, length: () => (r.subs || []).length, '=location': (v) => FRAMELOCS.get(loc).assign(v)};
	for (const k of ['close', 'focus', 'blur', 'postMessage'])
		acts[k] = r.own[k];	// (as they are made: a page may have put others in their place)
	r.win = new Proxy({}, crosshandler(r, false, acts, {
		get(s, k) {
			const t = r.own;
			if ((k === 'eval' || k === 'Function') && !r.env && r.doc && !keptto(r) && N.frameruns(r.el))
				framebegin(r);	// (its own, though it has had no script)
			if (k in t)
				return t[k];
			if (k === Symbol.toStringTag)
				return 'Window';
			if (Object.hasOwn(got, k))
				return got[k]();
			if (typeof k === 'string' && /^on[a-z]/.test(k) && k in r.heard)
				return r.heard[k];
			const v = lends(k) ? G[k] : inside(k);
			return v !== undefined ? v : r.proto && k in r.proto ? Reflect.get(r.proto, k, r.win) : r.doc && typeof k === 'string' ? namedelement(k, r.doc) ?? undefined : undefined;
		},
		set(s, k, v) {
			const t = r.own;
			if (k === 'location') {
				FRAMELOCS.get(loc).assign(v);
				return true;
			}
			if (typeof k === 'string' && /^on[a-z]/.test(k) && k in r.heard)
				r.heard[k] = v;
			else if (k === 'name')
				r.name = str(v);
			else if (!['window', 'document', 'top'].includes(k))
				t[k] = v;
			return true;
		},
		has: (s, k) => !!(k in r.own || Object.hasOwn(got, k) || lends(k) || inside(k) !== undefined || r.proto && k in r.proto || r.doc && typeof k === 'string' && namedelement(k, r.doc) !== null),
		getPrototypeOf: () => r.doc ? r.proto : null,
		getOwnPropertyDescriptor(s, k) {
			const d = Object.getOwnPropertyDescriptor(r.own, k);
			if (d)
				return d.configurable ? d : {...d, configurable: true};
			return Object.hasOwn(got, k) ? {value: got[k](), writable: false, enumerable: true, configurable: true} : lends(k) ? {value: G[k], writable: true, enumerable: false, configurable: true} : undefined;
		},
		defineProperty(s, k, d) {
			return Reflect.defineProperty(r.own, k, {...d, configurable: true});
		},
		deleteProperty(s, k) {
			return Reflect.deleteProperty(r.own, k);
		},
		ownKeys: () => [...new Set([...Reflect.ownKeys(r.own), ...Object.keys(got)])],
	}));
	FRAMEWINS.add(r.win);
	WINRECS.set(r.win, r);
	return r.win;
}
const FRAMEWINS = new WeakSet();
const WINRECS = new WeakMap();	// a frame's window -> its record
// whether what has the focus is in frame r's page, or the frame itself
function framefocused(r) {
	for (let i = focused; i; ) {
		if (i === r.el)
			return true;
		const d = framedoc(i);
		i = d ? FRAMEDOCS.get(d).el : 0;
	}
	return false;
}
function windowfocus(w) {
	const r = WINRECS.get(w);
	if (r && r.doc && !r.gone && !framefocused(r))
		wrap(r.el).focus({preventScroll: true});
}

// ---- a frame's session history (HTML 7.4) ----

// Frame r is at r.at: {url, state, doc, rest}, the document while it is
// the one shown.  The steps frames have made since the page's own last
// are the page's history's too (one history for all of them): of each
// what it left and what it went to, and at which of the page's entries.
const JOINT = [];
let joint = 0;	// how many of them there are behind
const jointlen = () => JOINT.length ? histat + 1 + JOINT.length : histlen;
const jointcut = () => { JOINT.length = joint; };	// (the page itself has gone on)
const frameat = (r) => r.at ??= {url: r.doc ? r.doc.URL : '', state: null, doc: r.doc, rest: 'auto'};
function framestep(r, to) {
	const was = frameat(r);
	JOINT.length = joint;
	JOINT.push({r, on: histat, was, is: to});
	joint++;
	r.at = to;
}
function jointgo(n) {	// n steps, and what is left of them for the page's own
	const go = new Map();
	for (; n < 0 && joint > 0 && JOINT[joint - 1].on === histat; n++)
		go.set(JOINT[--joint].r, JOINT[joint].was);
	for (; n > 0 && joint < JOINT.length && JOINT[joint].on === histat; n--)
		go.set(JOINT[joint].r, JOINT[joint++].is);
	for (const [r, to] of go)
		if (!r.gone && r.at !== to)
			framegoback(r, to);
	return n;
}
function framegoback(r, to) {
	if (to.doc === null || to.doc !== r.doc) {
		r.going = to;
		framesend(r, to.url);
		return;
	}
	const old = r.doc.URL;
	r.at = to;
	hidden(r.doc, {_url: to.url});
	r.heard.dispatchEvent(trusted(new PopStateEvent('popstate', {state: to.state})));
	framehash(r, old, to.url);
}
function framehash(r, old, url) {	// told, if it is another fragment
	const a = parseurl(old), b = parseurl(url);
	if (a && b && a.fragment !== b.fragment)
		r.heard.dispatchEvent(trusted(new HashChangeEvent('hashchange', {oldURL: old, newURL: url})));
}
// what frame r now shows has come: an entry of its own, or in the place of another
function framearrived(r, first, was) {
	const url = r.doc ? r.doc.URL : r.src || '', to = r.going || {url, state: null, doc: null, rest: 'auto'};
	const over = first || r.going || r.over || url === was;
	to.doc = r.doc;
	r.going = r.over = null;
	over ? r.at = to : framestep(r, to);
}
// frame r's document's address is u but for its fragment: it stays
function framefragment(r, u, over) {
	const old = r.doc.URL, a = parseurl(old), b = parseurl(u);
	if (!a || !b || b.fragment === null || serialize(a, true) !== serialize(b, true))
		return false;
	if (framelazy(r.el) && /^about:blank/.test(old))
		N.framego(r.el, 'stay');	// (what it was to load when seen, it is not to now)
	if (toomany(r))
		return true;	// (gone nowhere)
	framewin(r);	// (which hears of it)
	const to = {url: u, state: null, doc: r.doc, rest: frameat(r).rest};
	over || u === old || !r.came ? r.at = to : framestep(r, to);
	hidden(r.doc, {_url: u});
	const el = b.fragment ? r.doc.getElementById(b.fragment) || r.doc.getElementById(decoded(b.fragment)) : null;
	if (el)
		el.scrollIntoView();
	else if (/^(top)?$/i.test(b.fragment))
		N.scroll(0, 0, idof(r.doc));
	r.heard.dispatchEvent(trusted(new PopStateEvent('popstate', {state: null})));
	queuetask(() => framehash(r, old, u));
	return true;
}

// window[0], window.length: the page's frames, by their places
let frameplaces = 0;
// (those the parser has come to: a script finds them by number, though nothing has asked for one)
function framesmet() {
	if (['iframe', 'frame', 'object', 'embed'].some((t) => N.descendants(1, 'name', t).length))
		frameindex();
}
function framesof(root) {	// the frames of the document at root, in the order they were put in it
	const l = ['iframe', 'frame', 'object', 'embed'].flatMap((t) => N.descendants(root, 'name', t)).filter((i) => isframe(i) && !(root === 1 && ahead(i)));
	if (l.length > 1 && l.some((i) => !FRAMEPUT.has(i))) {	// (those the parser put there, in the order they are in)
		const at = new Map(l.map((i) => [i, wrap(i)]));
		l.sort((a, b) => at.get(a).compareDocumentPosition(at.get(b)) & 4 ? -1 : 1);
	}
	for (const i of l)
		FRAMEPUT.has(i) || FRAMEPUT.set(i, ++frameput);
	return l.length < 2 ? l : l.sort((a, b) => FRAMEPUT.get(a) - FRAMEPUT.get(b));
}
function frameindex() {
	const l = () => framesof(1);
	if (!frameplaces)
		defineProperty(G, 'length', {get: () => l().length, set(v) { defineProperty(G, 'length', {value: v, writable: true, enumerable: true, configurable: true}); }, enumerable: true, configurable: true});
	const n = l().length;
	for (; frameplaces < n; frameplaces++) {
		const k = frameplaces;
		defineProperty(G, k, {get: () => { const i = l()[k], r = i ? framerec(i) : null; return r ? framewin(r) : undefined; }, enumerable: true, configurable: true});
	}
	for (; frameplaces > n && frameplaces > 1; )
		delete G[--frameplaces];
}

for (const C of [HTMLIFrameElement, G.HTMLFrameElement, G.HTMLObjectElement]) {
	defineProperty(C.prototype, 'contentWindow', {get: getter('contentWindow', function () { const i = idof(this), r = indocument(i) && isframe(i) ? framerec(i) : null; return r ? framewin(r) : null; }).get, enumerable: true, configurable: true});
	defineProperty(C.prototype, 'contentDocument', {get: getter('contentDocument', function () { const i = idof(this), r = indocument(i) && isframe(i) ? framerec(i) : null; return r ? r.doc : null; }).get, enumerable: true, configurable: true});
}
for (const C of [HTMLIFrameElement, G.HTMLObjectElement, G.HTMLEmbedElement])
	shownin(C.prototype, {getSVGDocument() { strictly(this, C); const i = idof(this), r = indocument(i) && isframe(i) ? framerec(i) : null; return r && r.doc && r.doc._xml ? r.doc : null; }});

