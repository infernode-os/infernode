// ---- modules (HTML 8.1.5; §16.2) ----
//
// The engine parses a module, links and evaluates it (jsmod.b); what is
// here fetches the graph, all of its files as soon as they are known,
// and says which of them each import is.  A record: its number, id; the
// URL its imports are from, url; what it asks for, reqs, each a
// specifier, a type and a URL; bad, and err, for one that did not parse.

const MODMAP = new Map();	// by URL and type: a promise of the record, null for one that did not come
const MODULES = new Map();	// by number
const MODULEOPTS = {creds: 'same-origin'};
const MODTYPES = {
	'': (t) => JSTYPES.has(t),
	json: (t) => /^[-!#$%&'*+.^_`|~a-z0-9]+\/[-!#$%&'*+.^_`|~a-z0-9]+$/.test(t) && (t === 'application/json' || t === 'text/json' || t.endsWith('+json')),
	css: (t) => t === 'text/css',
	text: () => true,
};
const modkind = (k) => Object.hasOwn(MODTYPES, k) && !(k === 'css' && INWORKER);	// (style sheets are a document's)
const MODACCEPT = {json: 'application/json,*/*;q=0.5', css: 'text/css,*/*;q=0.1', text: 'text/plain,*/*;q=0.5'};
const mimeof = (header) => lowascii((parseheaders(header || '').get('content-type') || '').split(';')[0].trim());

// a body as text of the character set named, whatever mark it begins with
function bodychars(body, charset, always = false) {	// (always: a module's is UTF-8 whatever it begins with)
	const b = bodybytes(body || '');
	let enc = charset;
	if (b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf)
		enc = 'utf-8';
	else if (always)
		;
	else if (b[0] === 0xfe && b[1] === 0xff)
		enc = 'utf-16be';
	else if (b[0] === 0xff && b[1] === 0xfe)
		enc = 'utf-16le';
	if (/^utf-?8$/i.test(enc) && !(body instanceof Bin) && b[0] !== 0xef)
		return body || '';
	const u = Uint8Array.from(b);
	try { return new TextDecoder(enc).decode(u); } catch (x) { return new TextDecoder().decode(u); }
}

// whether a body is one that integrity metadata allows (SRI 3.3): the
// strongest digests named are those that count, and none known is no claim
function integral(meta, body) {
	let best = '', l = [];
	for (const m of (meta || '').trim().split(/[\t\n\f\r ]+/)) {
		const p = /^(sha(?:256|384|512))-([A-Za-z0-9+/_-]+={0,2})(?:\?.*)?$/i.exec(m);
		if (!p)
			continue;
		const a = p[1].toLowerCase();
		if (a > best)
			(best = a, l = []);
		if (a === best)
			l.push(p[2].replace(/-/g, '+').replace(/_/g, '/').replace(/=+$/, ''));
	}
	return best === '' || l.includes(N.digest(best, bytestr(bodybytes(body || ''))).replace(/=+$/, ''));
}

// the record of a module of this source, made in the engine
function modulerecord(src, url, inline, opts) {
	const rec = {id: 0, url, reqs: [], bad: false, err: undefined, opts};
	try {
		const [id, ...specs] = N.modparse(url, src, inline);
		rec.id = id;
		MODULES.set(id, rec);
		for (const s of specs) {
			const k = s.indexOf('\0'), kind = k < 0 ? '' : s.slice(k + 1), spec = k < 0 ? s : s.slice(0, k);
			if (kind[0] === '\x01')
				throw new SyntaxError(`Import attribute '${kind.slice(1)}' is not supported.`);
			if (kind === 'script' || k >= 0 && kind === '' || !modkind(kind))
				throw new TypeError(`'${kind}' is not a valid module type.`);
			rec.reqs.push({spec: s, kind, url: modresolve(url, spec), rec: null});
		}
	} catch (x) {
		(rec.bad = true, rec.err = x, rec.reqs = []);
	}
	return rec;
}
// one whose default export is a value: a JSON module's, a style sheet
function valuerecord(url, make) {
	const rec = modulerecord('export default import.meta.value;', url, true, MODULEOPTS);
	try {
		N.modmeta(rec.id, make());
	} catch (x) {
		(rec.bad = true, rec.err = x);
	}
	return rec;
}

// The nonce of what a script of no module's imports (HTML 8.1.4.2: its
// own, and that of what made a string into code).  By the script's
// address, and only where all of that address had the same one: a script
// without it lends nothing to one that has it, nor has it from it.
const NONCES = new Map();	// address, '' for all of them -> nonce, null if they differ
function saidnonce(e) {
	if (!CSPS.length || e.type !== 'classic')
		return;
	const n = nonceable(e.i) ? nonceof(e.i) : '';
	for (const k of [e.src !== null && e.r ? e.r.url : pageurl, ''])
		NONCES.set(k, !NONCES.has(k) || NONCES.get(k) === n ? n : null);
}
const importopts = (referrer) => CSPS.length ? {...MODULEOPTS, nonce: NONCES.get(NONCES.has(referrer) ? referrer : '') || ''} : MODULEOPTS;

function fetchmodule(url, kind, opts, integrity) {
	const key = url + '\0' + kind, had = MODMAP.get(key);
	if (had)
		return had;
	const p = promise();
	if (url !== opts.asked && CSPS.length && cspscript(url, {nonce: opts.nonce})) {
		p.ok(null);
		return p.p;
	}
	MODMAP.set(key, p.p);
	const lines = 'mode cors\ncredentials ' + opts.creds + '\n' + (MODACCEPT[kind] ? 'Accept: ' + MODACCEPT[kind] + '\n' : '');
	startfetch('GET', url, lines, null, (status, st, u, header, body, err) => {
		const type = mimeof(header);
		let why = err !== undefined ? String(err) : status < 200 || status >= 300 ? `${status} ${st}` :
			!MODTYPES[kind](type) && !(type === '' && url.startsWith('file:')) ? `its type is ${type || 'not said'}` :
			integrity && !integral(integrity, body) ? 'its integrity is not what was asked for' : '';
		if (why !== '') {
			N.log(`a module was not fetched: ${url}: ${why}`);
			MODMAP.delete(key);
			p.ok(null);
			return;
		}
		u = u || url;
		const text = bodychars(body, 'utf-8', true);
		p.ok(kind === '' ? modulerecord(text, u, false, opts) : valuerecord(u, () => {
			if (kind === 'text')
				return text;
			if (kind === 'json')
				return JSON.parse(text);
			const s = new CSSStyleSheet({baseURL: u});
			s.replaceSync(text);
			return s;
		}));
	}, 'script');
	return p.p;
}

// all that rec imports, fetched and told to the engine: false if any did not come
async function modulegraph(rec, seen = new Set()) {
	if (rec.bad || rec.whole || seen.has(rec))
		return true;
	seen.add(rec);
	const l = rec.reqs.map(async (q) => {
		const r = await fetchmodule(q.url, q.kind, rec.opts);
		q.rec = r;
		return r !== null && await modulegraph(r, seen);
	});
	let ok = true;
	for (const p of l)
		ok = await p && ok;
	if (ok)
		for (const q of rec.reqs)
			if (q.rec.id)
				N.modset(rec.id, q.spec, q.rec.id);
	return ok;
}
// the first of the graph that did not parse; with none it is whole, and
// need not be gone through again
function firstbad(rec) {
	const seen = new Set();
	const look = (r) => {
		if (r.bad)
			return r;
		if (r.whole || seen.has(r))
			return null;
		seen.add(r);
		for (const q of r.reqs) {
			const b = look(q.rec);
			if (b)
				return b;
		}
		return null;
	};
	const b = look(rec);
	if (!b)
		for (const r of seen)
			r.whole = true;
	return b;
}

// a module script run, what it throws told to the page
function runmodule(rec) {
	const b = firstbad(rec);
	if (b)
		return report(b.err);
	let p;
	try {
		N.modlink(rec.id);
		p = N.modeval(rec.id);
	} catch (x) {
		return report(x);
	}
	(async () => { try { await p; } catch (x) { report(x); } })();
}

// import(), by the engine: the module it is in, or what script
async function importcall(spec, kind, referrer, id) {
	const by = MODULES.get(id), base = by ? by.url : referrer !== pageurl && parseurl(referrer) ? referrer : baseurl();	// (code made from a string has none)
	if (kind === 'script' || !modkind(kind))
		throw new TypeError(`'${kind}' is not a valid module type.`);
	const url = modresolve(base, spec);
	const rec = await fetchmodule(url, kind, by ? by.opts : importopts(referrer));
	if (!rec || !await modulegraph(rec))
		throw new TypeError('Failed to fetch dynamically imported module: ' + url);
	const b = firstbad(rec);
	if (b)
		throw b.err;
	N.modlink(rec.id);
	await N.modeval(rec.id);
	return N.modns(rec.id);
}
function importmeta(meta, url) {
	meta.resolve = {resolve(spec) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'resolve' on 'import.meta': 1 argument required, but only 0 present.");
		return modresolve(url, str(spec));
	}}.resolve;
}
