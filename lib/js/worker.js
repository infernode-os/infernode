// worker.js - web workers, and the messages between a page's realm and
// its workers', a part of dom.js (which has a line where it goes).
//
// A worker is a realm of its own: an engine with these same scripts, no
// document, and a name space of the page's origin (browser.b's hworker).
// Its global object is made of the page's by taking away what a worker
// has not.  Two realms share nothing but bitmaps, which the browser
// keeps for both (canvas.js): what is posted is written as text (pack)
// and made again (unpack).
//
// A message to another realm is a letter, for what it is, and the rest:
//	s	a worker's script, to start it: JSON
//	m	postMessage's: packed
//	p	a port's: its number, a newline, packed
//	b	a BroadcastChannel's, for every realm of the page: its channel's
//		name and its origin, JSON, a newline, packed
//	e	an exception nothing in the worker caught: JSON
//	f	a frame of a canvas whose control a worker has: JSON
// A realm is named by the number of the worker it is of this one; 0 is
// the realm that made this one.

// ---- values as text ----

const VIEWS = {Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array, BigInt64Array, BigUint64Array,
	Float32Array, Float64Array, DataView};
const viewname = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(Uint8Array.prototype), Symbol.toStringTag).get;
const detach = ArrayBuffer.prototype.transfer;
const notcloned = (what) => domerr('DataCloneError', what + ' could not be cloned.');

function transfers(l, list = false) {	// a transfer list, or (not list) the options that have one
	if (l === undefined || l === null && !list)
		return [];
	if (!isobj(l) || list && typeof l[Symbol.iterator] !== 'function')
		throw new TypeError('The provided value cannot be converted to a sequence.');
	if (typeof l[Symbol.iterator] !== 'function')
		return transfers(l.transfer, true);
	const r = [...l];
	for (const x of r)
		if (!(x instanceof ArrayBuffer || x instanceof MessagePort || x instanceof ImageBitmap || x instanceof ElementImage || x instanceof OffscreenCanvas || isstream(x)))
			throw domerr('DataCloneError', 'Value at index ' + r.indexOf(x) + ' does not have a transferable type.');
	if (new Set(r).size !== r.length)
		throw domerr('DataCloneError', 'The transfer list has the same object twice.');
	return r;
}

// v for realm to, with what l lists given to it; all: with every port,
// bitmap and canvas of it given
function pack(v, l, to, all) {
	const moved = new Set(l), seen = new Map(), nodes = [];
	const enc = (x) => {
		switch (typeof x) {
		case 'string': case 'boolean': return x;
		case 'number': return isFinite(x) && !Object.is(x, -0) ? x : [1, Object.is(x, -0) ? '-0' : String(x)];
		case 'undefined': return [0];
		case 'bigint': return [2, String(x)];
		case 'function': case 'symbol': throw notcloned(String(x));
		}
		if (x === null)
			return null;
		let i = seen.get(x);
		if (i === undefined) {
			i = nodes.push(null) - 1;
			seen.set(x, i);
			nodes[i] = node(x);
		}
		return [3, i];
	};
	const node = (x) => {
		if (Array.isArray(x))
			return ['A', x.length, Object.keys(x).map((k) => [k, enc(x[k])])];
		if (x instanceof ArrayBuffer)
			return ['B', bytestr(new Uint8Array(x))];
		if (ArrayBuffer.isView(x)) {
			const f = [x instanceof DataView ? 'DataView' : viewname.call(x), x.byteOffset, x instanceof DataView ? x.byteLength : x.length];
			return ['V', ...f, enc(x.buffer)];
		}
		if (x instanceof Date)
			return ['D', enc(x.getTime())];
		if (x instanceof RegExp)
			return ['R', x.source, x.flags];
		if (x instanceof Map)
			return ['M', [...x].map(([a, b]) => [enc(a), enc(b)])];
		if (x instanceof Set)
			return ['S', [...x].map(enc)];
		if (x instanceof String || x instanceof Number || x instanceof Boolean || x instanceof BigInt)
			return ['P', enc(x.valueOf())];
		if (x instanceof DOMException)
			return ['X', x.message, x.name, ...x instanceof QuotaExceededError ? [x.quota, x.requested] : []];
		if (x instanceof Error)
			return ['E', str(x.name), str(x.message), str(x.stack)];
		if (x instanceof File)
			return ['F', x.type, bytestr(x._b), x.name, x.lastModified];
		if (x instanceof Blob)
			return ['F', x.type, bytestr(x._b)];
		if (x instanceof ImageData)
			return ['I', x.width, x.height, bytestr(x.data), x.colorSpace];
		if (x instanceof ImageBitmap) {
			if (!x._s)
				throw domerr('DataCloneError', 'An ImageBitmap is detached and could not be cloned.');
			if (x._s.tainted())
				throw domerr('DataCloneError', 'Non-origin-clean ImageBitmap cannot be cloned or transferred.');
			const s = all || moved.has(x) ? x._s : copied(x._s), r = ['b', s.w, s.h, s.take()];
			if (s === x._s)
				x._s = null;
			return r;
		}
		if (x instanceof ElementImage) {
			if (!x._s || !all && !moved.has(x))
				throw notcloned('An ElementImage');
			const s = x._s, r = ['e', s.w, s.h, s.take(), x._m, x._of];
			x._s = null;
			return r;
		}
		if (x instanceof OffscreenCanvas) {
			if (!all && !moved.has(x))
				throw notcloned('An OffscreenCanvas');
			return ['O', x._w, x._h, ...givecanvas(x)];
		}
		if (x instanceof MessagePort) {
			if (!all && !moved.has(x))
				throw notcloned('A MessagePort');
			return ['T', giveport(x, to)];
		}
		if (isstream(x)) {
			if (!all && !moved.has(x))
				throw notcloned('A stream');
			return [streamkind(x), ...streamports(x).map((p) => giveport(p, to))];
		}
		if (isnode(x) || x === G || !plain(x))
			throw notcloned(isnode(x) ? 'A node' : '#<' + (x.constructor && x.constructor.name || 'Object') + '>');
		return ['{', Object.keys(x).map((k) => [k, enc(x[k])])];
	};
	const top = enc(v), ports = l.filter((x) => x instanceof MessagePort).map(enc);
	for (const x of moved)
		if (x instanceof ArrayBuffer)
			detach.call(x);
		else
			enc(x);	// (given, though v has it not)
	return JSON.stringify([nodes, top, ports]);
}
// an object of a script's own making, not the browser's: with none of
// the interfaces of this global in its prototype chain
function plain(x) {
	for (let p = Object.getPrototypeOf(x); p !== null && p !== Object.prototype; p = Object.getPrototypeOf(p))
		if (IFACEPROTOS.has(p) || p === EventTarget.prototype || p === Event.prototype || p === Promise.prototype || p === WeakMap.prototype || p === WeakSet.prototype || p === WeakRef.prototype)
			return false;
	return true;
}
// what structuredClone has made of an interface's object, given if l
// lists it; undefined for what is not one
function cloneof(v, l) {
	const given = l.includes(v);
	if (v instanceof Blob) {
		const r = v instanceof File ? new File([], v.name, {lastModified: v.lastModified}) : new Blob();
		r._b = v._b;	// (they do not change)
		r._type = v._type;
		return r;
	}
	const g = geoclone(v);
	if (g)
		return g;
	if (v instanceof DOMException)
		return v instanceof QuotaExceededError ? new QuotaExceededError(v.message, {quota: v.quota ?? undefined, requested: v.requested ?? undefined}) : domerr(v.name, v.message);
	if (v instanceof ImageData)
		return new ImageData(new Uint8ClampedArray(v.data), v.width, v.height, {colorSpace: v.colorSpace});
	if (v instanceof ImageBitmap) {
		if (!v._s)
			throw domerr('DataCloneError', 'An ImageBitmap is detached and could not be cloned.');
		if (v._s.tainted())
			throw domerr('DataCloneError', 'Non-origin-clean ImageBitmap cannot be cloned or transferred.');
		const r = new ImageBitmap(KEY, given ? v._s : copied(v._s), v._el);
		if (given)
			v._s = null;
		return r;
	}
	if (v instanceof ElementImage) {
		if (!v._s || !given)
			throw domerr('DataCloneError', 'An ElementImage could not be cloned.');
		const r = new ElementImage(KEY, v._s, v._m, v._of);
		v._s = null;
		return r;
	}
	if (v instanceof OffscreenCanvas) {
		if (!given)
			throw notcloned('An OffscreenCanvas');
		const c = v._from, [w, h] = [v._w, v._h];
		if (!c)
			return takecanvas(w, h, ...givecanvas(v));
		const e = CANVASES.get(v);
		if (e && e.ctx)
			throw domerr('DataCloneError', 'An OffscreenCanvas could not be cloned because it had a rendering context.');
		const o = new OffscreenCanvas(w, h);
		o._from = c;
		CANVASES.get(c).off = o;
		v._from = null;
		v._gone = true;
		v._w = v._h = 0;
		return o;
	}
	if (v instanceof MessagePort) {
		if (!given)
			throw notcloned('A MessagePort');
		return moveport(v);
	}
	if (isstream(v)) {
		if (!given)
			throw notcloned('A stream');
		return streamof(streamkind(v), streamports(v));
	}
	return undefined;
}
// a port given away within this realm: another object, and what comes for
// the old one goes to it
function moveport(p) {
	if (p._gone)
		throw domerr('DataCloneError', 'A MessagePort could not be cloned because it was detached.');
	const r = new MessagePort(KEY);
	r._other = p._other;
	r._link = p._link;
	if (r._other)
		r._other._other = r;
	if (r._link)
		PORTS.set(r._link.join(' '), r);
	r._queue = p._queue.splice(0);
	p._other = p._link = null;
	p._gone = r;
	return r;
}
// a bitmap's copy
function copied(s) {
	const r = new Surface(s.w, s.h, s.opaque);
	r.add(`<g data-op="copy"><image width="${s.w}" height="${s.h}" href="b${r.use(s)}"/></g>`);
	return r;
}
const unbytes = (s) => N.bytes('bin', s);

// what realm from packed: [the value, its ports]
function unpack(t, from) {
	const [nodes, top, ports] = JSON.parse(t), made = [];
	const dec = (x) => {
		if (!Array.isArray(x))
			return x;
		switch (x[0]) {
		case 0: return undefined;
		case 1: return Number(x[1]);
		case 2: return BigInt(x[1]);
		}
		const i = x[1];
		if (!(i in made))
			node(i, nodes[i]);
		return made[i];
	};
	const set = (o, k, v) => defineProperty(o, k, {value: v, writable: true, enumerable: true, configurable: true});
	const node = (i, n) => {
		let r;
		switch (n[0]) {
		case 'A': made[i] = r = new Array(n[1]); for (const [k, v] of n[2]) set(r, k, dec(v)); return;
		case '{': made[i] = r = {}; for (const [k, v] of n[1]) set(r, k, dec(v)); return;
		case 'M': made[i] = r = new Map(); for (const [a, b] of n[1]) r.set(dec(a), dec(b)); return;
		case 'S': made[i] = r = new Set(); for (const a of n[1]) r.add(dec(a)); return;
		case 'B': made[i] = unbytes(n[1]).buffer; return;
		case 'V': made[i] = new VIEWS[n[1]](dec(n[4]), n[2], n[3]); return;
		case 'D': made[i] = new Date(dec(n[1])); return;
		case 'R': made[i] = new RegExp(n[1], n[2]); return;
		case 'P': made[i] = Object(dec(n[1])); return;
		case 'X': made[i] = n.length > 3 ? new QuotaExceededError(n[1], {quota: n[3] ?? undefined, requested: n[4] ?? undefined}) : domerr(n[2], n[1]); return;
		case 'E': {
			const C = {EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError}[n[1]] || Error;
			made[i] = r = new C(n[2]);
			defineProperty(r, 'stack', {value: n[3], writable: true, configurable: true});
			return;
		}
		case 'F': {
			r = n.length > 3 ? new File([], n[3], {type: n[1], lastModified: n[4]}) : new Blob([], {type: n[1]});
			r._b = new Uint8Array(unbytes(n[2]));
			made[i] = r;
			return;
		}
		case 'I': made[i] = new ImageData(new Uint8ClampedArray(unbytes(n[3]).buffer), n[1], n[2], {colorSpace: n[4]}); return;
		case 'b': {
			const s = new Surface(n[1], n[2], false);
			s.give(n[3]);
			made[i] = new ImageBitmap(KEY, s);
			return;
		}
		case 'e': {
			const s = new Surface(n[1], n[2], false);
			s.give(n[3]);
			made[i] = new ElementImage(KEY, s, n[4], n[5]);
			return;
		}
		case 'O': made[i] = takecanvas(...n.slice(1)); return;
		case 'T': made[i] = takeport(n[1], from); return;
		case 'r': case 'w': case 't': made[i] = streamof(n[0], n.slice(1).map((k) => takeport(k, from))); return;
		}
	};
	return [dec(top), ports.map(dec)];
}

// ---- canvases whose control a worker has ----
//
// The element keeps its place, by a number; each frame drawn comes as a
// bitmap, from realm to realm if need be, to the one the element is in.

const PLACES = new Map();	// the elements of this realm, by number
let nplaces = 0;

// (its number, 0 if it draws for no element; its text's direction and language)
function givecanvas(o) {
	const e = CANVASES.get(o);
	if (e && e.ctx)
		throw domerr('DataCloneError', 'An OffscreenCanvas could not be cloned because it had a rendering context.');
	if (o._gone)
		throw domerr('DataCloneError', 'An OffscreenCanvas could not be cloned because it was detached.');
	o._gone = true;
	let place = o._place || 0;
	const c = o._from;
	if (c) {
		place = ++nplaces;
		PLACES.set(place, c);
		const s = new Surface(o._w, o._h, false);
		s.node = idof(c);
		CANVASES.set(c, {s, kind: '', ctx: null, gone: true, off: null});
		o._from = null;
	}
	const w = [o._w, o._h];
	o._w = o._h = 0;
	return [place, c ? canvasrtl(c) : !!o._rtl, c ? canvaslang(c) : o._lang || ''];
}
function takecanvas(w, h, place, rtl, lang) {
	const o = new OffscreenCanvas(w, h);
	hidden(o, {_place: place, _rtl: rtl, _lang: lang});
	return o;
}
// what o has drawn, sent to where it is shown
function sendframe(o, s) {
	const id = s.open() ? copied(s).take() : 0;
	N.worker('post', 0, 'f' + JSON.stringify([o._place, s.w, s.h, id]));
}
function gotframe(t) {
	const [place, w, h, id] = JSON.parse(t), c = PLACES.get(place);
	if (!c) {
		if (INWORKER)
			N.worker('post', 0, 'f' + t);
		return;
	}
	const s = CANVASES.get(c).s;
	s.give(id);
	[s.w, s.h] = [w, h];
	if (c.width !== w)
		N.setattr(idof(c), 'width', str(w));
	if (c.height !== h)
		N.setattr(idof(c), 'height', str(h));
	s.show();
}

// ---- ports ----

class MessagePort extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		// (its partner: a port here, or by realm and number in another)
		hidden(this, {_other: null, _link: null, _onmessage: null, _started: false, _queue: []});
	}
	get onmessage() { return this._onmessage; }
	set onmessage(f) { this._onmessage = isobj(f) ? f : null; this.start(); }
	postMessage(data, l) {
		opneeds('postMessage', 'MessagePort', 1, arguments.length);
		l = transfers(l);
		if (l.includes(this))
			throw domerr('DataCloneError', 'Transfer list contains source port');
		if (this._link)
			N.worker('post', this._link[0], 'p' + this._link[1] + '\n' + pack(data, l, this._link[0]));
		else if (this._other) {
			const ports = [], to = this._other, v = cloned(data, l, ports);
			to._take(v, ports);
		}
	}
	_take(data, ports) {
		if (!this._started) {
			this._queue.push([data, ports]);
			return;
		}
		queuetask(() => {
			if (this._gone) {
				if (this._gone !== true)	// (given away since)
					this._gone._take(data, ports);
				return;
			}
			const ev = trusted(new MessageEvent('message', {data, ports}));
			if (typeof this._onmessage === 'function')
				try { this._onmessage.call(this, ev); } catch (x) { report(x); }
			dispatch(this, ev);
		});
	}
	start() {
		if (this._started)
			return;
		this._started = true;
		for (const [data, ports] of this._queue.splice(0))
			this._take(data, ports);
	}
	close() {
		if (this._link)
			PORTS.delete(this._link.join(' '));
		if (this._other)
			this._other._other = null;
		this._other = this._link = null;
		this._gone = true;
	}
}

class MessageChannel {
	constructor() {
		const a = new MessagePort(KEY), b = new MessagePort(KEY);
		a._other = b;
		b._other = a;
		hidden(this, {_a: a, _b: b});
	}
	get port1() { return strictly(this, MessageChannel), this._a; }
	get port2() { return strictly(this, MessageChannel), this._b; }
}

// what takes a message for a port, by the realm it comes from and the
// number the two realms know it by
const PORTS = new Map();
let nports = 0;
// what sends on to another realm what is for a port that went there
const forward = (link) => ({_take(data, ports) { N.worker('post', link[0], 'p' + link[1] + '\n' + pack(data, ports, link[0], true)); }});

function giveport(p, to) {
	const n = (INWORKER && to === 0 ? 'w' : 'p') + ++nports, link = [to, n], key = to + ' ' + n;
	if (p._gone)
		throw domerr('DataCloneError', 'A MessagePort could not be cloned because it was detached.');
	if (p._other) {
		PORTS.set(key, p._other);
		p._other._other = null;
		p._other._link = link;
	} else if (p._link) {
		PORTS.set(key, forward(p._link));
		PORTS.set(p._link.join(' '), forward(link));
	}
	for (const [data, ports] of p._queue.splice(0))
		queuetask(() => forward(link)._take(data, ports));
	p._gone = forward(link);
	p._other = p._link = null;
	return n;
}
function takeport(n, from) {
	const p = new MessagePort(KEY);
	p._link = [from, n];
	PORTS.set(from + ' ' + n, p);
	return p;
}

// ---- a worker, to what made it ----

const WORKERS = new Map();

// what a worker's constructor was given, looked at: its script's URL,
// whether that is of this page itself (blob:, data:), its type and name
function workerasks(what, url, opts) {
	const u = docparse((url = ttvet('ScriptURL', url, what + ' constructor')).trim());
	if (!u)
		throw domerr('SyntaxError', `Failed to construct '${what}': '${str(url)}' is not a valid URL.`);
	const href = serialize(u), type = opts.type === undefined ? 'classic' : str(opts.type), name = opts.name === undefined ? '' : str(opts.name);
	if (type !== 'classic' && type !== 'module')
		throw new TypeError(`Failed to construct '${what}': The provided value '${type}' is not a valid enum value of type WorkerType.`);
	const local = /^(?:blob|data):/.test(href);
	if (!local && origin(u) !== origin(pageparsed()))
		throw domerr('SecurityError', `Failed to construct '${what}': Script at '${href}' cannot be accessed from origin '${pageorigin()}'.`);
	return [href, local, type, name];
}
// its script had and sent to its realm; wanted: whether it still is
function workerload(id, href, local, o, wanted, failed) {
	if (cspblocks(['worker-src', 'child-src', 'script-src', 'default-src'], href)) {
		queuetask(() => wanted() && failed());
		return;
	}
	startfetch('GET', href, 'mode same-origin\n', null, (status, st, at, header, body, err) => {
		if (!wanted())
			return;
		if (err !== undefined || status !== 0 && (status < 200 || status >= 300) || !local && crossorigin(at)) {
			failed();
			return;
		}
		// (its policies are its answer's; what has none, a blob: or data: URL, is held to this page's)
		const csp = local ? CSPS.map((p) => [p.text, p.report]) : parseheaders(header)._l.filter(([k]) => /^content-security-policy(-report-only)?$/.test(k = lowascii(k))).map(([k, v]) => [v, k.length > 23]);
		N.worker('post', id, 's' + JSON.stringify({csp, ends: parseheaders(header)._l.filter(([k]) => lowascii(k) === 'reporting-endpoints').map(([, v]) => v).join(', '),
			url: local ? href : at, src: body instanceof Bin ? body.text() : body || '', ...o}));
	});
}

class Worker extends EventTarget {
	constructor(url, opts = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'Worker': 1 argument required, but only 0 present.");
		super();
		hidden(this, {_id: 0});
		const [href, local, type, name] = workerasks('Worker', url, opts);
		// (its realm is made now, and what is posted to it waits there for its script)
		const id = N.worker('new', 0, href.startsWith('data:') ? 'data:,' : local ? pageurl : href);
		if (!id) {
			queuetask(() => fire(this, 'error', {cancelable: true}));
			return;
		}
		this._id = id;
		WORKERS.set(id, this);
		workerload(id, href, local, {type, name}, () => this._id === id, () => {
			this.terminate();
			fire(this, 'error', {cancelable: true});
		});
	}
	postMessage(data, l) {
		l = transfers(l);
		const t = pack(data, l, this._id);
		if (this._id)
			N.worker('post', this._id, 'm' + t);
	}
	terminate() {
		if (this._id) {
			WORKERS.delete(this._id);
			N.worker('end', this._id, '');
			this._id = 0;
		}
	}
}
handlerprops(Worker.prototype, ['message', 'messageerror', 'error']);
handlerprops(MessagePort.prototype, ['messageerror']);

// One worker for all that ask for it by its script and name: here, all of
// this page and its frames (another page of the site has its own, as in
// a browser that keeps each site's pages apart from one another's).
const SHARED = new Map();	// its URL and name: {id, type, of: those that asked}
class SharedWorker extends EventTarget {
	constructor(url, opts = undefined) {
		ctorneeds('SharedWorker', 1, arguments.length);
		opts = opts === undefined ? {} : isobj(opts) ? opts : {name: opts};
		super();
		const [href, local, type, name] = workerasks('SharedWorker', url, opts), c = new MessageChannel(), key = name + '\n' + href;
		hidden(this, {_port: c.port1});
		const fail = () => fire(this, 'error', {cancelable: true});
		let w = SHARED.get(key);
		if (w && w.type !== type) {
			queuetask(fail);
			return;
		}
		if (!w) {
			const id = N.worker('new', 0, href.startsWith('data:') ? 'data:,' : local ? pageurl : href);
			if (!id) {
				queuetask(fail);
				return;
			}
			SHARED.set(key, w = {id, type, of: [], shared: true});
			WORKERS.set(id, w);
			workerload(id, href, local, {type, name, shared: true}, () => SHARED.get(key) === w, () => {
				SHARED.delete(key);
				WORKERS.delete(id);
				N.worker('end', id, '');
				for (const f of w.of)
					f();
			});
		}
		w.of.push(fail);
		N.worker('post', w.id, 'c' + pack(null, [c.port2], w.id));
	}
	get port() { return this._port; }
}
handlerprops(SharedWorker.prototype, ['error']);

// what a BroadcastChannel said, to the realms this one made and the one
// that made it, but for the one it came from; each passes it on
function broadcastout(name, data) {
	const at = pageorigin();
	if (!leaving && at !== 'null' && (INWORKER || WORKERS.size))
		passon(-1, 'b' + JSON.stringify([name, at]) + '\n' + pack(data, [], 0));
}
function passon(from, s) {
	for (const id of INWORKER ? [0, ...WORKERS.keys()] : WORKERS.keys())
		if (id !== from)
			N.worker('post', id, s);
}

// what came to a worker before its script
let EARLY = INWORKER ? [] : null;

// a message from another realm
function gotmessage(from, s) {
	const kind = s[0], t = s.slice(1), w = WORKERS.get(from);
	if (EARLY && kind === 'b')	// (nobody here listened yet)
		return;
	if (EARLY && kind !== 's') {
		EARLY.push([from, s]);
		return;
	}
	if (from !== 0 && !w)
		return;
	switch (kind) {
	case 's':
		if (from === 0 && EARLY) {
			// (what it is sent waits until its script has run: a module's
			// first has what it imports to fetch)
			runworker(JSON.parse(t), () => {
				const l = EARLY;
				EARLY = null;
				for (const m of l)
					queuetask(() => gotmessage(...m));
			});
		}
		return;
	case 'm': {
		const [data, ports] = unpack(t, from);
		fire(from === 0 ? G : w, 'message', {data, ports}, MessageEvent);
		return;
	}
	case 'c': {	// (one more that asked for a shared worker)
		const [, [p]] = unpack(t, from);
		if (from === 0)
			fire(G, 'connect', {data: '', ports: [p], source: p}, MessageEvent);
		return;
	}
	case 'p': {
		const i = t.indexOf('\n'), p = PORTS.get(from + ' ' + t.slice(0, i));
		if (p)
			p._take(...unpack(t.slice(i + 1), from));
		return;
	}
	case 'b': {
		const i = t.indexOf('\n'), [name, at] = JSON.parse(t.slice(0, i));
		if (at === pageorigin())
			broadcast(name, unpack(t.slice(i + 1), from)[0], null);
		passon(from, s);
		return;
	}
	case 'e':
		if (w && !w.shared)	// (nobody's in particular)
			fire(w, 'error', {cancelable: true, ...JSON.parse(t)}, ErrorEvent);
		return;
	case 'x':	// (what it imports is not to be had)
		if (!w)
			return;
		if (w.shared) {
			for (const [k, v] of SHARED)
				v === w && SHARED.delete(k);
			WORKERS.delete(from);
			N.worker('end', from, '');
			for (const f of w.of)
				f();
		} else {
			w.terminate();
			fire(w, 'error', {cancelable: true});
		}
		return;
	case 'f':
		gotframe(t);
		return;
	}
}

// ---- in a worker ----

class WorkerGlobalScope extends EventTarget {}
class DedicatedWorkerGlobalScope extends WorkerGlobalScope {}
class SharedWorkerGlobalScope extends WorkerGlobalScope {}
class WorkerLocation {
	constructor(key, u) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_u: u});
	}
	toString() { return this._u.href; }
}
for (const k of ['href', 'origin', 'protocol', 'host', 'hostname', 'port', 'pathname', 'search', 'hash'])
	defineProperty(WorkerLocation.prototype, k, {get() { return this._u[k]; }, enumerable: true, configurable: true});

// what of a page's globals a worker has
const WORKERHAS = new Set(('self EventTarget Event CustomEvent ErrorEvent MessageEvent ProgressEvent PromiseRejectionEvent SecurityPolicyViolationEvent ' +
	'DOMException QuotaExceededError Performance PerformanceObserver PerformanceObserverEntryList PerformanceEntry PerformanceMark PerformanceMeasure PerformanceResourceTiming PerformanceServerTiming DOMPoint DOMPointReadOnly DOMMatrix DOMMatrixReadOnly DOMQuad DOMRect DOMRectReadOnly FontFace FontFaceSet ' +
	'URL URLSearchParams TextEncoder TextDecoder Blob File FileReader FormData Headers Request Response AbortController AbortSignal Observable Subscriber ' +
	'XMLHttpRequest XMLHttpRequestEventTarget XMLHttpRequestUpload MessageChannel MessagePort BroadcastChannel navigator performance console crypto Crypto CryptoKey SubtleCrypto DOMStringList IDBKeyRange IDBRequest IDBOpenDBRequest IDBVersionChangeEvent IDBTransaction IDBRecord IDBObjectStore IDBIndex IDBCursor IDBCursorWithValue IDBDatabase IDBFactory ' +
	'trustedTypes TrustedHTMLParserOptions TrustedHTML TrustedScript TrustedScriptURL TrustedTypePolicy TrustedTypePolicyFactory setTimeout setInterval clearTimeout clearInterval requestAnimationFrame cancelAnimationFrame queueMicrotask structuredClone fetch atob btoa ' +
	'ReadableStream ReadableStreamDefaultReader ReadableStreamBYOBReader ReadableStreamDefaultController ReadableByteStreamController ReadableStreamBYOBRequest ' +
	'WritableStream WritableStreamDefaultWriter WritableStreamDefaultController TransformStream TransformStreamDefaultController ByteLengthQueuingStrategy ' +
	'CountQueuingStrategy TextEncoderStream TextDecoderStream CompressionStream DecompressionStream WebSocket EventSource CloseEvent WorkerNavigator ' +
	'TaskPriorityChangeEvent TaskSignal TaskController Scheduler scheduler reportError isSecureContext crossOriginIsolated origin caches indexedDB Worker OffscreenCanvas OffscreenCanvasRenderingContext2D ' +
	'ImageBitmapRenderingContext ElementImage ImageBitmap ImageData Path2D CanvasGradient CanvasPattern TextMetrics createImageBitmap').split(' '));

// the page's global made a worker's, and its script run, and then ran()
function runworker(o, ran) {
	const fonts = document.fonts;
	for (const k of Reflect.ownKeys(G))
		if (!ENGINEGLOBALS.has(k) && !WORKERHAS.has(k))
			delete G[k];
	const Scope = o.shared ? SharedWorkerGlobalScope : DedicatedWorkerGlobalScope;
	Object.setPrototypeOf(G, Scope.prototype);
	handlerprops(WorkerGlobalScope.prototype, ['error', 'languagechange', 'offline', 'online', 'rejectionhandled', 'unhandledrejection']);
	handlerprops(Scope.prototype, o.shared ? ['connect'] : ['message', 'messageerror']);
	defineProperty(G, Symbol.toStringTag, {value: Scope.name, configurable: true});
	const base = o.url.startsWith('blob:') ? pageurl : o.url;
	globals({WorkerGlobalScope, [Scope.name]: Scope, WorkerLocation, name: o.name, fonts,
		location: new WorkerLocation(KEY, new URL(o.url)),
		...o.shared ? {} : {postMessage(data, l) { N.worker('post', 0, 'm' + pack(data, transfers(l), 0)); }},
		close() { leaving = true; N.worker('close', 0, ''); },
		importScripts(...l) {
			if (o.type === 'module')
				throw new TypeError("Failed to execute 'importScripts' on 'WorkerGlobalScope': Module scripts don't support importScripts().");
			const us = l.map((x) => {
				const u = resolve(ttvet('ScriptURL', x, 'WorkerGlobalScope importScripts'));
				if (u === null)
					throw domerr('SyntaxError', `Failed to execute 'importScripts' on 'WorkerGlobalScope': The URL '${x}' is invalid.`);
				return u;
			});
			for (const u of us) {
				if (cspscript(u, {}))
					throw domerr('NetworkError', `Failed to execute 'importScripts' on 'WorkerGlobalScope': The script at '${u}' failed to load.`);
				const b = blobat(u), r = b ? [200, b.type, unutf8(b._b), u] : N.fetchsync(u, SCRIPTFETCH);
				if (r[0] < 200 || r[0] >= 300)
					throw domerr('NetworkError', `Failed to execute 'importScripts' on 'WorkerGlobalScope': The script at '${u}' failed to load.`);
				const [bad, v] = N.eval(r[2], r[3]);
				if (bad)
					throw v;
			}
		},
	});
	for (const [t, report] of o.csp)
		cspadd(t, report);
	o.ends && reportends(o.ends);
	if (o.type === 'module') {
		const rec = modulerecord(o.src, base, o.url.startsWith('blob:'), MODULEOPTS);
		(async () => {
			if (await modulegraph(rec))
				runmodule(rec);
			else
				N.worker('post', 0, 'x');	// (HTML 10.2.4: it never was)
			ran();
		})();
		return;
	}
	const [bad, v] = N.eval(o.src, o.url);
	if (bad)
		report(v);
	ran();
}
