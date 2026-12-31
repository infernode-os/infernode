// Streams (the WHATWG Streams Standard): ReadableStream, of values and of
// bytes, WritableStream and TransformStream, their readers, writers and
// controllers, and what is made of them (a TextDecoderStream, ...).  Put
// into dom.js before what gives them out.
//
// The names are the standard's operations', shortened: rs a readable
// stream's, ws a writable's, ts a transform's; rd, by, wc, tc those of
// their controllers.  What the standard keeps in slots is one object, had
// by rsof(stream) and its like, which also refuse what is none.

const P0 = Promise, p0then = Promise.prototype.then;	// (the page may change its own)
const pthen = (p, f, r) => Reflect.apply(p0then, p, [f, r]);
const pval = (v) => new P0((done) => { done(v); });
const pbad = (e) => new P0((done, no) => { no(e); });
const pquiet = (p) => { pthen(p, undefined, () => {}); return p; };
function pledge() {	// a promise and how it is kept; over once it is
	const d = {over: false};
	d.p = new P0((done, no) => {
		d.keep = (v) => { d.over = true; done(v); };
		d.fail = (e) => { d.over = true; no(e); };
	});
	return d;
}
const pkept = (v) => { const d = pledge(); d.keep(v); return d; };
const pfailed = (e) => { const d = pledge(); pquiet(d.p); d.fail(e); return d; };
const pcall = (f, self, args) => { try { return pval(Reflect.apply(f, self, args)); } catch (x) { return pbad(x); } };

const isobj = (v) => typeof v === 'object' && v !== null || typeof v === 'function';
const nobrand = () => new TypeError('Illegal invocation');
function dictof(v, what) {
	if (v === undefined || v === null)
		return {};
	if (!isobj(v))
		throw new TypeError(what + ' is not an object.');
	return v;
}
function callback(o, k) {	// a member that is a function
	const f = o[k];
	if (f !== undefined && typeof f !== 'function')
		throw new TypeError(`Failed to read the '${k}' property: it is not a function.`);
	return f;
}
function strategyof(o) {
	o = dictof(o, 'The strategy');
	const h = o.highWaterMark, hwm = h === undefined ? undefined : +h, size = callback(o, 'size');
	return {hwm, size};
}
function hwmof(s, dflt) {
	if (s.hwm === undefined)
		return dflt;
	if (!(s.hwm >= 0))
		throw new RangeError('The highWaterMark is not a number at or above 0.');
	return s.hwm;
}
const sizeof = (s) => s.size === undefined ? () => 1 : (v) => (0, s.size)(v);

// queues with sizes (8.1)
function qput(c, v, size) {
	size = Number(size);
	if (!(size >= 0) || size === Infinity)
		throw new RangeError('The size of a chunk is not a finite number at or above 0.');
	c.q.push({v, size});
	c.total += size;
}
function qtake(c) {
	const e = c.q.shift();
	c.total = Math.max(0, c.total - e.size);
	return e.v;
}
function qempty(c) { c.q = []; c.total = 0; }

// ---- readable streams ----

let rsof, isrs, rdof, isrd, byof, isby, reqof, drof, isdr, brof, isbr;
class ReadableStream {
	#s;
	static {
		isrs = (x) => isobj(x) && #s in x;
		rsof = (x) => { if (!isrs(x)) throw nobrand(); return x.#s; };
	}
	constructor(source, strategy) {
		const s = this.#s = {self: this, state: 'readable', reader: undefined, err: undefined, disturbed: false, c: undefined};
		if (source === KEY)
			return;
		if (source === null || source !== undefined && !isobj(source))
			throw new TypeError("Failed to construct 'ReadableStream': The underlying source is not an object.");
		const st = strategyof(strategy), src = source === undefined ? {} : source;
		let auto = src.autoAllocateChunkSize;
		if (auto !== undefined) {
			auto = +auto;
			if (!(auto > -1 && auto <= Number.MAX_SAFE_INTEGER))
				throw new TypeError('autoAllocateChunkSize is out of range.');
			auto = Math.trunc(auto);
		}
		const cancel = callback(src, 'cancel'), pull = callback(src, 'pull'), start = callback(src, 'start');
		let type = src.type;
		if (type !== undefined && (type = str(type)) !== 'bytes')
			throw new TypeError("Failed to construct 'ReadableStream': '" + type + "' is not a type of stream.");
		const algs = [start === undefined ? () => undefined : (c) => Reflect.apply(start, src, [c]),
			pull === undefined ? () => pval() : (c) => pcall(pull, src, [c]),
			cancel === undefined ? () => pval() : (r) => pcall(cancel, src, [r])];
		if (type === 'bytes') {
			if (st.size !== undefined)
				throw new RangeError('The strategy of a stream of bytes has no size.');
			const hwm = hwmof(st, 0);
			if (auto === 0)
				throw new TypeError('autoAllocateChunkSize is 0.');
			bysetup(s, ...algs, hwm, auto);
		} else {
			const size = sizeof(st);
			rdsetup(s, ...algs, hwmof(st, 1), size);
		}
	}
	static from(x) { return rsfrom(x); }
	get locked() { return rsof(this).reader !== undefined; }
	cancel(reason = undefined) {
		if (!isrs(this))
			return pbad(nobrand());
		if (this.#s.reader)
			return pbad(new TypeError("Failed to execute 'cancel' on 'ReadableStream': Cannot cancel a locked stream"));
		return rscancel(this.#s, reason);
	}
	getReader(options = undefined) {
		const s = rsof(this);
		let mode = dictof(options, 'The options').mode;
		if (mode === undefined)
			return new ReadableStreamDefaultReader(this);
		if ((mode = str(mode)) !== 'byob')
			throw new TypeError("Failed to execute 'getReader' on 'ReadableStream': '" + mode + "' is not a mode of a reader.");
		return new ReadableStreamBYOBReader(this);
	}
	pipeThrough(pair, options = undefined) {
		const s = rsof(this);
		if (!arguments.length || !isobj(pair))
			throw new TypeError("Failed to execute 'pipeThrough' on 'ReadableStream': parameter 1 is not of type 'ReadableWritablePair'.");
		const r = pair.readable;
		if (!isrs(r))
			throw new TypeError("Failed to execute 'pipeThrough' on 'ReadableStream': its readable is not a ReadableStream.");
		const w = pair.writable;
		if (!isws(w))
			throw new TypeError("Failed to execute 'pipeThrough' on 'ReadableStream': its writable is not a WritableStream.");
		const o = pipeoptions(options);
		if (s.reader)
			throw new TypeError("Failed to execute 'pipeThrough' on 'ReadableStream': Cannot pipe a locked stream");
		if (wsof(w).writer)
			throw new TypeError("Failed to execute 'pipeThrough' on 'ReadableStream': parameter 1's 'writable' is locked");
		pquiet(rspipe(s, wsof(w), o));
		return r;
	}
	pipeTo(dest, options = undefined) {
		if (!isrs(this))
			return pbad(nobrand());
		if (!isws(dest))
			return pbad(new TypeError("Failed to execute 'pipeTo' on 'ReadableStream': parameter 1 is not of type 'WritableStream'."));
		let o;
		try { o = pipeoptions(options); } catch (x) { return pbad(x); }
		if (this.#s.reader)
			return pbad(new TypeError("Failed to execute 'pipeTo' on 'ReadableStream': Cannot pipe a locked stream"));
		if (wsof(dest).writer)
			return pbad(new TypeError("Failed to execute 'pipeTo' on 'ReadableStream': Cannot pipe to a locked stream"));
		return rspipe(this.#s, wsof(dest), o);
	}
	tee() {
		const s = rsof(this);
		if (s.reader)
			throw new TypeError("Failed to execute 'tee' on 'ReadableStream': Cannot tee a locked stream");
		return isby(s.c) ? bytee(s) : rstee(s, false);
	}
	values(options = undefined) {
		const s = rsof(this), keep = !!dictof(options, 'The options').preventCancel;
		const r = new ReadableStreamDefaultReader(this), it = Object.create(RSITER);
		RSITERS.set(it, {r: drof(r), keep, going: undefined, over: false});
		return it;
	}
}
function pipeoptions(o) {
	o = dictof(o, 'The options');
	const noabort = !!o.preventAbort, nocancel = !!o.preventCancel, noclose = !!o.preventClose, signal = o.signal;
	if (signal !== undefined && !(signal instanceof AbortSignal && Object.hasOwn(signal, '_acts')))
		throw new TypeError("Failed to read the 'signal' property from 'StreamPipeOptions': Failed to convert value to 'AbortSignal'.");
	return {noabort, nocancel, noclose, signal};
}
defineProperty(ReadableStream.prototype, Symbol.asyncIterator, {value: ReadableStream.prototype.values, writable: true, configurable: true});

const RSITERS = new WeakMap();
const ASYNCITER = Object.getPrototypeOf(Object.getPrototypeOf(async function* () {}).prototype);
const RSITER = Object.create(ASYNCITER, Object.getOwnPropertyDescriptors({
	next() {
		const t = RSITERS.get(this);
		if (!t)
			return pbad(nobrand());
		const go = () => {
			if (t.over)
				return pval({value: undefined, done: true});
			const d = pledge();
			drread(t.r, {chunk: (v) => d.keep({value: v, done: false}),
				close() { t.over = true; drrelease(t.r); d.keep({value: undefined, done: true}); },
				error(e) { t.over = true; drrelease(t.r); d.fail(e); }});
			return pthen(d.p, (v) => v);
		};
		return t.going = t.going ? pthen(t.going, go, go) : go();
	},
	return(v) {
		const t = RSITERS.get(this);
		if (!t)
			return pbad(nobrand());
		const go = () => {
			if (t.over)
				return pval({value: v, done: true});
			t.over = true;
			if (!t.keep) {
				const p = rgcancel(t.r, v);
				drrelease(t.r);
				return pthen(p, () => ({value: v, done: true}));
			}
			drrelease(t.r);
			return pval({value: v, done: true});
		};
		return t.going = t.going ? pthen(t.going, go, go) : go();
	},
}));

function rsmake(start, pull, cancel, hwm = 1, size = () => 1) {
	const o = new ReadableStream(KEY);
	rdsetup(rsof(o), start, pull, cancel, hwm, size);
	return o;
}
function rsmakebytes(start, pull, cancel) {
	const o = new ReadableStream(KEY);
	bysetup(rsof(o), start, pull, cancel, 0, undefined);
	return o;
}
function rsfrom(x) {
	if (!isobj(x))
		throw new TypeError("Failed to execute 'from' on 'ReadableStream': the value is not iterable.");
	let f = x[Symbol.asyncIterator], async = true;
	if (f === undefined || f === null) {
		f = x[Symbol.iterator];
		async = false;
	}
	if (typeof f !== 'function')
		throw new TypeError("Failed to execute 'from' on 'ReadableStream': the value is not iterable.");
	const it = Reflect.apply(f, x, []);
	if (!isobj(it))
		throw new TypeError("Failed to execute 'from' on 'ReadableStream': its iterator is not an object.");
	const next = it.next;
	let out;
	const pull = () => {
		let p;
		try {
			const r = Reflect.apply(next, it, []);
			if (async)
				p = pval(r);
			else {
				if (!isobj(r))
					throw new TypeError('The iterator result is not an object.');
				const done = !!r.done, value = r.value;
				p = pthen(pval(value), (v) => ({done, value: v}));
			}
		} catch (e) { return pbad(e); }
		return pthen(p, (r) => {
			if (!isobj(r))
				throw new TypeError('The iterator result is not an object.');
			if (r.done)
				rdclose(out);
			else
				rdenqueue(out, r.value);
		});
	};
	const cancel = (reason) => {
		let ret;
		try {
			ret = it.return;
			if (ret === undefined || ret === null)
				return pval();
			ret = Reflect.apply(ret, it, [reason]);
			if (!async && isobj(ret))
				ret = pthen(pval(ret.value), () => ret);
		} catch (e) { return pbad(e); }
		return pthen(pval(ret), (r) => {
			if (!isobj(r))
				throw new TypeError('The iterator result is not an object.');
		});
	};
	const o = rsmake(() => undefined, pull, cancel, 0);
	out = rsof(o).c;
	return o;
}

function rscancel(s, reason) {
	s.disturbed = true;
	if (s.state === 'closed')
		return pval();
	if (s.state === 'errored')
		return pbad(s.err);
	rsclose(s);
	const r = s.reader;
	if (r && r.byob) {
		const l = r.reqs;
		r.reqs = [];
		for (const q of l)
			q.close(undefined);
	}
	return pthen(ctlcancel(s.c, reason), () => undefined);
}
function rsclose(s) {
	s.state = 'closed';
	const r = s.reader;
	if (!r)
		return;
	r.closed.keep(undefined);
	if (!r.byob) {
		const l = r.reqs;
		r.reqs = [];
		for (const q of l)
			q.close();
	}
}
function rserror(s, e) {
	s.state = 'errored';
	s.err = e;
	const r = s.reader;
	if (!r)
		return;
	pquiet(r.closed.p);
	r.closed.fail(e);
	const l = r.reqs;
	r.reqs = [];
	for (const q of l)
		q.error(e);
}

// ---- readers ----

// what is given out by a request's keeping: {chunk, close, error}
const rgmake = (byob) => ({byob, s: undefined, closed: undefined, reqs: []});
function rgtake(r, s) {
	r.s = s;
	s.reader = r;
	if (s.state === 'readable')
		r.closed = pledge();
	else if (s.state === 'closed')
		r.closed = pkept(undefined);
	else
		r.closed = pfailed(s.err);
}
const rgcancel = (r, reason) => rscancel(r.s, reason);
function rgrelease(r) {
	const s = r.s, e = new TypeError('The reader was streleased.');
	if (s.state === 'readable') {
		pquiet(r.closed.p);
		r.closed.fail(e);
	} else
		r.closed = pfailed(e);
	if (isby(s.c)) {
		const c = byof(s.c);
		if (c.into.length) {
			const f = c.into[0];
			f.type = 'none';
			c.into = [f];
		}
	}
	s.reader = undefined;
	r.s = undefined;
	const l = r.reqs;
	r.reqs = [];
	for (const q of l)
		q.error(e);
}
const drrelease = rgrelease;
function drread(r, req) {
	const s = r.s;
	s.disturbed = true;
	if (s.state === 'closed')
		req.close();
	else if (s.state === 'errored')
		req.error(s.err);
	else if (isby(s.c))
		bypull(byof(s.c), req);
	else
		rdpull(rdof(s.c), req);
}
const streleased = (what) => new TypeError(`Failed to execute '${what}': This readable stream reader has been streleased and cannot be used to read from its previous owner stream`);
class ReadableStreamDefaultReader {
	#r;
	static {
		isdr = (x) => isobj(x) && #r in x;
		drof = (x) => { if (!isdr(x)) throw nobrand(); return x.#r; };
	}
	constructor(stream) {
		if (!isrs(stream))
			throw new TypeError("Failed to construct 'ReadableStreamDefaultReader': parameter 1 is not of type 'ReadableStream'.");
		const s = rsof(stream);
		if (s.reader)
			throw new TypeError("Failed to construct 'ReadableStreamDefaultReader': ReadableStreamDefaultReader constructor can only accept readable streams that are not yet locked to a reader");
		rgtake(this.#r = rgmake(false), s);
	}
	get closed() { return isdr(this) ? this.#r.closed.p : pbad(nobrand()); }
	cancel(reason = undefined) {
		if (!isdr(this))
			return pbad(nobrand());
		return this.#r.s ? rgcancel(this.#r, reason) : pbad(streleased('cancel'));
	}
	read() {
		if (!isdr(this))
			return pbad(nobrand());
		if (!this.#r.s)
			return pbad(streleased('read'));
		const d = pledge();
		drread(this.#r, {chunk: (v) => d.keep({value: v, done: false}), close: () => d.keep({value: undefined, done: true}), error: d.fail});
		return d.p;
	}
	releaseLock() {
		const r = drof(this);
		if (r.s)
			rgrelease(r);
	}
}
class ReadableStreamBYOBReader {
	#r;
	static {
		isbr = (x) => isobj(x) && #r in x;
		brof = (x) => { if (!isbr(x)) throw nobrand(); return x.#r; };
	}
	constructor(stream) {
		if (!isrs(stream))
			throw new TypeError("Failed to construct 'ReadableStreamBYOBReader': parameter 1 is not of type 'ReadableStream'.");
		const s = rsof(stream);
		if (s.reader)
			throw new TypeError("Failed to construct 'ReadableStreamBYOBReader': the stream is locked to a reader");
		if (!isby(s.c))
			throw new TypeError("Failed to construct 'ReadableStreamBYOBReader': the stream is not one of bytes");
		rgtake(this.#r = rgmake(true), s);
	}
	get closed() { return isbr(this) ? this.#r.closed.p : pbad(nobrand()); }
	cancel(reason = undefined) {
		if (!isbr(this))
			return pbad(nobrand());
		return this.#r.s ? rgcancel(this.#r, reason) : pbad(streleased('cancel'));
	}
	read(view, options = undefined) {
		if (!isbr(this))
			return pbad(nobrand());
		let min;
		try {
			if (!ArrayBuffer.isView(view))
				throw new TypeError("Failed to execute 'read' on 'ReadableStreamBYOBReader': parameter 1 is not of type 'ArrayBufferView'.");
			min = dictof(options, 'The options').min;
			if (min === undefined)
				min = 1;
			else {
				min = +min;
				if (!(min > -1 && min <= Number.MAX_SAFE_INTEGER))
					throw new TypeError('min is out of range.');
				min = Math.trunc(min);
			}
			if (view.byteLength === 0)
				throw new TypeError('The view has no bytes.');
			if (view.buffer.byteLength === 0)
				throw new TypeError("The view's buffer has no bytes.");
			if (isdetached(view.buffer))
				throw new TypeError("The view's buffer is detached.");
			if (min === 0)
				throw new TypeError('min is 0.');
			if (view instanceof DataView ? min > view.byteLength : min > view.length)
				throw new RangeError('min is more than the view holds.');
		} catch (x) { return pbad(x); }
		if (!this.#r.s)
			return pbad(streleased('read'));
		const d = pledge();
		brread(this.#r, view, min, {chunk: (v) => d.keep({value: v, done: false}), close: (v) => d.keep({value: v, done: true}), error: d.fail});
		return d.p;
	}
	releaseLock() {
		const r = brof(this);
		if (r.s)
			rgrelease(r);
	}
}
function brread(r, view, min, req) {
	const s = r.s;
	s.disturbed = true;
	if (s.state === 'errored')
		req.error(s.err);
	else
		bypullinto(byof(s.c), view, min, req);
}

// ---- a stream of values: its controller ----

class ReadableStreamDefaultController {
	#c;
	static {
		isrd = (x) => isobj(x) && #c in x;
		rdof = (x) => { if (!isrd(x)) throw nobrand(); return x.#c; };
	}
	constructor(key, c) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#c = c;
	}
	get desiredSize() { return rddesired(rdof(this)); }
	close() {
		const c = rdof(this);
		if (!rdopen(c))
			throw new TypeError("Failed to execute 'close' on 'ReadableStreamDefaultController': Cannot close " + (c.s.state === 'errored' ? 'an errored' : 'a closed') + ' readable stream');
		rdclose(this);
	}
	enqueue(chunk = undefined) {
		const c = rdof(this);
		if (!rdopen(c))
			throw new TypeError("Failed to execute 'enqueue' on 'ReadableStreamDefaultController': Cannot enqueue a chunk into " + (c.s.state === 'errored' ? 'an errored' : 'a closed') + ' readable stream');
		rdenqueue(this, chunk);
	}
	error(e = undefined) { rderror(rdof(this), e); }
}
function rdsetup(s, start, pull, cancel, hwm, size) {
	const c = {s, q: [], total: 0, started: false, closing: false, again: false, pulling: false, size, hwm, pull, cancel};
	const o = c.self = s.c = new ReadableStreamDefaultController(KEY, c);
	pthen(pval(start(o)), () => {
		c.started = true;
		rdmaypull(c);
	}, (e) => rderror(c, e));
}
const rdopen = (c) => !c.closing && c.s.state === 'readable';
const rddesired = (c) => c.s.state === 'errored' ? null : c.s.state === 'closed' ? 0 : c.hwm - c.total;
function rdclear(c) { c.pull = c.cancel = c.size = undefined; }
function rdclose(o) {
	const c = rdof(o);
	if (!rdopen(c))
		return;
	c.closing = true;
	if (!c.q.length) {
		rdclear(c);
		rsclose(c.s);
	}
}
function rdenqueue(o, v) {
	const c = rdof(o);
	if (!rdopen(c))
		return;
	const s = c.s, r = s.reader;
	if (r && !r.byob && r.reqs.length)
		r.reqs.shift().chunk(v);
	else
		try {
			qput(c, v, c.size(v));
		} catch (e) {
			rderror(c, e);
			throw e;
		}
	rdmaypull(c);
}
function rderror(c, e) {
	if (c.s.state !== 'readable')
		return;
	qempty(c);
	rdclear(c);
	rserror(c.s, e);
}
function rdmaypull(c) {
	if (!rdopen(c) || !c.started || !(c.s.reader && c.s.reader.reqs.length || rddesired(c) > 0))
		return;
	if (c.pulling) {
		c.again = true;
		return;
	}
	c.pulling = true;
	pthen(c.pull(c.self), () => {
		c.pulling = false;
		if (c.again) {
			c.again = false;
			rdmaypull(c);
		}
	}, (e) => rderror(c, e));
}
function rdpull(c, req) {
	if (c.q.length) {
		const v = qtake(c);
		if (c.closing && !c.q.length) {
			rdclear(c);
			rsclose(c.s);
		} else
			rdmaypull(c);
		req.chunk(v);
	} else {
		c.s.reader.reqs.push(req);
		rdmaypull(c);
	}
}
function ctlcancel(o, reason) {
	let c, p;
	if (isby(o)) {
		c = byof(o);
		byclearinto(c);
	} else
		c = rdof(o);
	qempty(c);
	p = c.cancel(reason);
	rdclear(c);
	return p;
}

// ---- a stream of bytes: its controller ----

const isdetached = (b) => b.detached === true;
const viewsof = (v) => [v instanceof DataView ? DataView : Object.getPrototypeOf(Uint8Array.prototype)[Symbol.toStringTag] === undefined && CTORS[v[Symbol.toStringTag]] || Uint8Array, v instanceof DataView ? 1 : v.BYTES_PER_ELEMENT];
const CTORS = {};
for (const C of [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array, typeof Float16Array === 'function' ? Float16Array : Uint8Array])
	CTORS[C.name] = C;
class ReadableStreamBYOBRequest {
	#q;
	static { reqof = (x) => { if (!isobj(x) || !(#q in x)) throw nobrand(); return x.#q; }; }
	constructor(key, c, view) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#q = {c, view};
	}
	get view() { return reqof(this).view; }
	respond(n) {
		const q = reqof(this);
		if (!arguments.length)
			throw new TypeError("Failed to execute 'respond' on 'ReadableStreamBYOBRequest': 1 argument required, but only 0 present.");
		n = +n;
		if (!(n > -1 && n <= Number.MAX_SAFE_INTEGER))
			throw new TypeError('The number of bytes is out of range.');
		n = Math.trunc(n);
		if (!q.c)
			throw new TypeError('This BYOB request has been invalidated');
		if (isdetached(q.view.buffer))
			throw new TypeError("The BYOB request's buffer has been detached and so cannot be used as a response");
		byrespond(q.c, n);
	}
	respondWithNewView(view) {
		const q = reqof(this);
		if (!ArrayBuffer.isView(view))
			throw new TypeError("Failed to execute 'respondWithNewView' on 'ReadableStreamBYOBRequest': parameter 1 is not of type 'ArrayBufferView'.");
		if (!q.c)
			throw new TypeError('This BYOB request has been invalidated');
		if (isdetached(view.buffer))
			throw new TypeError("The given view's buffer has been detached and so cannot be used as a response");
		byrespondview(q.c, view);
	}
}
class ReadableByteStreamController {
	#c;
	static {
		isby = (x) => isobj(x) && #c in x;
		byof = (x) => { if (!isby(x)) throw nobrand(); return x.#c; };
	}
	constructor(key, c) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#c = c;
	}
	get byobRequest() { return byrequest(byof(this)); }
	get desiredSize() { return rddesired(byof(this)); }
	close() {
		const c = byof(this);
		if (c.closing)
			throw new TypeError("Failed to execute 'close' on 'ReadableByteStreamController': The stream has already been closed; do not close it again!");
		if (c.s.state !== 'readable')
			throw new TypeError("Failed to execute 'close' on 'ReadableByteStreamController': The stream is not in the readable state and cannot be closed");
		byclose(c);
	}
	enqueue(chunk) {
		const c = byof(this);
		if (!ArrayBuffer.isView(chunk))
			throw new TypeError("Failed to execute 'enqueue' on 'ReadableByteStreamController': parameter 1 is not of type 'ArrayBufferView'.");
		if (chunk.byteLength === 0 || chunk.buffer.byteLength === 0)
			throw new TypeError("Failed to execute 'enqueue' on 'ReadableByteStreamController': the chunk has no bytes.");
		if (c.closing)
			throw new TypeError("Failed to execute 'enqueue' on 'ReadableByteStreamController': The stream is closed or draining");
		if (c.s.state !== 'readable')
			throw new TypeError("Failed to execute 'enqueue' on 'ReadableByteStreamController': The stream is not in the readable state");
		byenqueue(c, chunk);
	}
	error(e = undefined) { byerror(byof(this), e); }
}
function bysetup(s, start, pull, cancel, hwm, auto) {
	const c = {s, q: [], total: 0, started: false, closing: false, again: false, pulling: false, hwm, pull, cancel, auto, into: [], req: null};
	const o = c.self = s.c = new ReadableByteStreamController(KEY, c);
	pthen(pval(start(o)), () => {
		c.started = true;
		bymaypull(c);
	}, (e) => byerror(c, e));
}
function byrequest(c) {
	if (c.req === null && c.into.length) {
		const f = c.into[0];
		c.req = new ReadableStreamBYOBRequest(KEY, c, new Uint8Array(f.buf, f.off + f.got, f.len - f.got));
	}
	return c.req;
}
function bynorequest(c) {
	if (c.req === null)
		return;
	const q = reqof(c.req);
	q.c = undefined;
	q.view = null;
	c.req = null;
}
function byclearinto(c) { bynorequest(c); c.into = []; }
function bymaypull(c) {
	const s = c.s, r = s.reader;
	if (s.state !== 'readable' || c.closing || !c.started || !(r && r.reqs.length || rddesired(c) > 0))
		return;
	if (c.pulling) {
		c.again = true;
		return;
	}
	c.pulling = true;
	pthen(c.pull(c.self), () => {
		c.pulling = false;
		if (c.again) {
			c.again = false;
			bymaypull(c);
		}
	}, (e) => byerror(c, e));
}
function byerror(c, e) {
	if (c.s.state !== 'readable')
		return;
	byclearinto(c);
	qempty(c);
	rdclear(c);
	rserror(c.s, e);
}
function byclose(c) {
	if (c.closing || c.s.state !== 'readable')
		return;
	if (c.total > 0) {
		c.closing = true;
		return;
	}
	if (c.into.length && c.into[0].got % c.into[0].esize !== 0) {
		const e = new TypeError('Insufficient bytes to fill elements in the given buffer');
		byerror(c, e);
		throw e;
	}
	rdclear(c);
	rsclose(c.s);
}
const transfer = (b) => {
	if (isdetached(b))
		throw new TypeError('The buffer is detached.');
	return b.transferToFixedLength ? b.transferToFixedLength() : b.transfer();
};
function byput(c, buf, off, len) { c.q.push({buf, off, len}); c.total += len; }
function byputcopy(c, buf, off, len) {
	let b;
	try { b = buf.slice(off, off + len); } catch (e) { byerror(c, e); throw e; }
	byput(c, b, 0, len);
}
function byputdetached(c, f) {
	if (f.got > 0)
		byputcopy(c, f.buf, f.off, f.got);
	byshiftinto(c);
}
const byshiftinto = (c) => c.into.shift();
function byenqueue(c, chunk) {
	const s = c.s;
	if (c.closing || s.state !== 'readable')
		return;
	const {buffer, byteOffset: off, byteLength: len} = chunk;
	if (isdetached(buffer))
		throw new TypeError("The chunk's buffer is detached.");
	const buf = transfer(buffer);
	if (c.into.length) {
		const f = c.into[0];
		if (isdetached(f.buf))
			throw new TypeError("The BYOB request's buffer has been detached and so cannot be filled with an enqueued chunk");
		bynorequest(c);
		f.buf = transfer(f.buf);
		if (f.type === 'none')
			byputdetached(c, f);
	}
	const r = s.reader;
	if (r && !r.byob) {
		while (r.reqs.length && c.total > 0)
			byfillreq(c, r.reqs.shift());
		if (!r.reqs.length)
			byput(c, buf, off, len);
		else {
			if (c.into.length)
				byshiftinto(c);
			r.reqs.shift().chunk(new Uint8Array(buf, off, len));
		}
	} else if (r) {
		byput(c, buf, off, len);
		for (const f of byprocess(c))
			bycommit(s, f);
	} else
		byput(c, buf, off, len);
	bymaypull(c);
}
function byfillreq(c, req) {
	const e = c.q.shift();
	c.total -= e.len;
	bydrained(c);
	req.chunk(new Uint8Array(e.buf, e.off, e.len));
}
function bydrained(c) {
	if (c.total === 0 && c.closing) {
		rdclear(c);
		rsclose(c.s);
	} else
		bymaypull(c);
}
function bypull(c, req) {
	if (c.total > 0) {
		byfillreq(c, req);
		return;
	}
	if (c.auto !== undefined) {
		let buf;
		try { buf = new ArrayBuffer(c.auto); } catch (e) { req.error(e); return; }
		c.into.push({buf, blen: c.auto, off: 0, len: c.auto, got: 0, min: 1, esize: 1, C: Uint8Array, type: 'default'});
	}
	c.s.reader.reqs.push(req);
	bymaypull(c);
}
function byconvert(f) {
	return new f.C(transfer(f.buf), f.off, f.got / f.esize);
}
function bycommit(s, f) {
	const done = s.state === 'closed', v = byconvert(f), req = s.reader.reqs.shift();
	if (done && f.type === 'byob')
		req.close(v);
	else if (done)
		req.close();
	else
		req.chunk(v);
}
function byfill(c, f) {	// f from what is queued; whether it has all it wants
	const most = Math.min(c.total, f.len - f.got), got = f.got + most;
	let left = most, ready = false;
	const whole = got - got % f.esize;
	if (whole >= f.min) {
		left = whole - f.got;
		ready = true;
	}
	while (left > 0) {
		const e = c.q[0], n = Math.min(left, e.len);
		new Uint8Array(f.buf, f.off + f.got, n).set(new Uint8Array(e.buf, e.off, n));
		if (e.len === n)
			c.q.shift();
		else {
			e.off += n;
			e.len -= n;
		}
		c.total -= n;
		f.got += n;
		left -= n;
	}
	return ready;
}
function byprocess(c) {
	const l = [];
	while (c.into.length && c.total !== 0) {
		const f = c.into[0];
		if (!byfill(c, f))
			break;
		byshiftinto(c);
		l.push(f);
	}
	return l;
}
function bypullinto(c, view, min, req) {
	const s = c.s, [C, esize] = viewsof(view), {byteOffset: off, byteLength: len} = view;
	let buf;
	try { buf = transfer(view.buffer); } catch (e) { req.error(e); return; }
	const f = {buf, blen: buf.byteLength, off, len, got: 0, min: min * esize, esize, C, type: 'byob'};
	if (c.into.length) {
		c.into.push(f);
		s.reader.reqs.push(req);
		return;
	}
	if (s.state === 'closed') {
		req.close(new C(f.buf, f.off, 0));
		return;
	}
	if (c.total > 0) {
		if (byfill(c, f)) {
			const v = byconvert(f);
			bydrained(c);
			req.chunk(v);
			return;
		}
		if (c.closing) {
			const e = new TypeError('Insufficient bytes to fill elements in the given buffer');
			byerror(c, e);
			req.error(e);
			return;
		}
	}
	c.into.push(f);
	s.reader.reqs.push(req);
	bymaypull(c);
}
function byrespond(c, n) {
	const f = c.into[0];
	if (c.s.state === 'closed') {
		if (n !== 0)
			throw new TypeError('bytesWritten must be 0 when calling respond() on a closed stream');
	} else {
		if (n === 0)
			throw new TypeError('bytesWritten must be greater than 0 when calling respond() on a readable stream');
		if (f.got + n > f.len)
			throw new RangeError('bytesWritten out of range');
	}
	f.buf = transfer(f.buf);
	byresponded(c, n);
}
function byrespondview(c, view) {
	const f = c.into[0], len = view.byteLength;
	if (c.s.state === 'closed') {
		if (len !== 0)
			throw new TypeError("The view's length must be 0 when calling respondWithNewView() on a closed stream");
	} else if (len === 0)
		throw new TypeError("The view's length must be greater than 0 when calling respondWithNewView() on a readable stream");
	if (f.off + f.got !== view.byteOffset)
		throw new RangeError('The region specified by view does not match byobRequest');
	if (f.blen !== view.buffer.byteLength)
		throw new RangeError('The buffer of view has different capacity than byobRequest');
	if (f.got + len > f.len)
		throw new RangeError('The region specified by view is larger than byobRequest');
	f.buf = transfer(view.buffer);
	byresponded(c, len);
}
function byresponded(c, n) {
	const f = c.into[0], s = c.s;
	bynorequest(c);
	if (s.state === 'closed') {
		if (f.type === 'none')
			byshiftinto(c);
		const r = s.reader;
		if (r && r.byob) {
			const l = [];
			while (l.length < r.reqs.length)
				l.push(byshiftinto(c));
			for (const g of l)
				bycommit(s, g);
		}
	} else {
		f.got += n;
		if (f.type === 'none') {
			byputdetached(c, f);
			for (const g of byprocess(c))
				bycommit(s, g);
		} else if (f.got >= f.min) {
			byshiftinto(c);
			const over = f.got % f.esize;
			if (over > 0) {
				const end = f.off + f.got;
				byputcopy(c, f.buf, end - over, over);
			}
			f.got -= over;
			const l = byprocess(c);
			bycommit(s, f);
			for (const g of l)
				bycommit(s, g);
		}
	}
	bymaypull(c);
}

// ---- tee ----

function rstee(s, copy) {
	const r = rgmake(false);
	rgtake(r, s);
	let reading = false, again = false, off1 = false, off2 = false, why1, why2, c1, c2;
	const cancelled = pledge();
	const pull = () => {
		if (reading) {
			again = true;
			return pval();
		}
		reading = true;
		drread(r, {
			chunk: (v) => queueMicrotask(() => {
				again = false;
				let v2 = v;
				if (!off2 && copy)
					try { v2 = cloned(v, []); } catch (e) {
						rderror(rdof(c1), e);
						rderror(rdof(c2), e);
						cancelled.keep(rscancel(s, e));
						return;
					}
				if (!off1)
					rdenqueue(c1, v);
				if (!off2)
					rdenqueue(c2, v2);
				reading = false;
				if (again)
					pull();
			}),
			close() {
				reading = false;
				if (!off1)
					rdclose(c1);
				if (!off2)
					rdclose(c2);
				if (!off1 || !off2)
					cancelled.keep(undefined);
			},
			error() { reading = false; },
		});
		return pval();
	};
	const cancel1 = (e) => {
		off1 = true;
		why1 = e;
		if (off2)
			cancelled.keep(rscancel(s, [why1, why2]));
		return cancelled.p;
	}, cancel2 = (e) => {
		off2 = true;
		why2 = e;
		if (off1)
			cancelled.keep(rscancel(s, [why1, why2]));
		return cancelled.p;
	};
	const b1 = rsmake(() => undefined, pull, cancel1), b2 = rsmake(() => undefined, pull, cancel2);
	c1 = rsof(b1).c;
	c2 = rsof(b2).c;
	pthen(r.closed.p, undefined, (e) => {
		rderror(rdof(c1), e);
		rderror(rdof(c2), e);
		if (!off1 || !off2)
			cancelled.keep(undefined);
	});
	return [b1, b2];
}
function bytee(s) {
	let r = rgmake(false);
	rgtake(r, s);
	let reading = false, again1 = false, again2 = false, off1 = false, off2 = false, why1, why2, b1, b2, c1, c2;
	const cancelled = pledge();
	const watch = (it) => pthen(it.closed.p, undefined, (e) => {
		if (it !== r)
			return;
		byerror(c1, e);
		byerror(c2, e);
		if (!off1 || !off2)
			cancelled.keep(undefined);
	});
	const both = (e) => {
		byerror(c1, e);
		byerror(c2, e);
		cancelled.keep(rscancel(s, e));
	};
	const clone = (v) => new Uint8Array(v.buffer.slice(v.byteOffset, v.byteOffset + v.byteLength), 0, v.byteLength);
	const more = () => {
		if (again1)
			pull1();
		else if (again2)
			pull2();
	};
	const pulldefault = () => {
		if (r.byob) {
			rgrelease(r);
			rgtake(r = rgmake(false), s);
			watch(r);
		}
		drread(r, {
			chunk: (v) => queueMicrotask(() => {
				again1 = again2 = false;
				let v2 = v;
				if (!off1 && !off2)
					try { v2 = clone(v); } catch (e) { both(e); return; }
				if (!off1)
					byenqueue(c1, v);
				if (!off2)
					byenqueue(c2, v2);
				reading = false;
				more();
			}),
			close() {
				reading = false;
				if (!off1)
					byclose(c1);
				if (!off2)
					byclose(c2);
				if (c1.into.length)
					byrespond(c1, 0);
				if (c2.into.length)
					byrespond(c2, 0);
				if (!off1 || !off2)
					cancelled.keep(undefined);
			},
			error() { reading = false; },
		});
	};
	const pullbyob = (view, second) => {
		if (!r.byob) {
			rgrelease(r);
			rgtake(r = rgmake(true), s);
			watch(r);
		}
		const mine = second ? c2 : c1, other = second ? c1 : c2;
		const offs = () => second ? [off2, off1] : [off1, off2];
		brread(r, view, 1, {
			chunk: (v) => queueMicrotask(() => {
				again1 = again2 = false;
				const [moff, ooff] = offs();
				if (!ooff) {
					let v2;
					try { v2 = clone(v); } catch (e) { both(e); return; }
					if (!moff)
						byrespondview(mine, v);
					byenqueue(other, v2);
				} else if (!moff)
					byrespondview(mine, v);
				reading = false;
				more();
			}),
			close(v) {
				reading = false;
				const [moff, ooff] = offs();
				if (!moff)
					byclose(mine);
				if (!ooff)
					byclose(other);
				if (v !== undefined) {
					if (!moff)
						byrespondview(mine, v);
					if (!ooff && other.into.length)
						byrespond(other, 0);
				}
				if (!moff || !ooff)
					cancelled.keep(undefined);
			},
			error() { reading = false; },
		});
	};
	const pull1 = () => {
		if (reading) {
			again1 = true;
			return pval();
		}
		reading = true;
		const q = byrequest(c1);
		if (q === null)
			pulldefault();
		else
			pullbyob(q.view, false);
		return pval();
	}, pull2 = () => {
		if (reading) {
			again2 = true;
			return pval();
		}
		reading = true;
		const q = byrequest(c2);
		if (q === null)
			pulldefault();
		else
			pullbyob(q.view, true);
		return pval();
	};
	b1 = rsmakebytes(() => undefined, pull1, (e) => {
		off1 = true;
		why1 = e;
		if (off2)
			cancelled.keep(rscancel(s, [why1, why2]));
		return cancelled.p;
	});
	b2 = rsmakebytes(() => undefined, pull2, (e) => {
		off2 = true;
		why2 = e;
		if (off1)
			cancelled.keep(rscancel(s, [why1, why2]));
		return cancelled.p;
	});
	c1 = byof(rsof(b1).c);
	c2 = byof(rsof(b2).c);
	watch(r);
	return [b1, b2];
}

// ---- pipes ----

function rspipe(s, d, o) {
	const r = rgmake(false), w = {s: d, ready: undefined, closed: undefined};
	rgtake(r, s);
	wrtake(w, d);
	s.disturbed = true;
	const out = pledge();
	let ending = false, writing = pval(), onabort;
	const finish = (bad, e) => {
		wrrelease(w);
		rgrelease(r);
		if (o.signal)
			o.signal.removeEventListener('abort', onabort);
		if (bad)
			out.fail(e);
		else
			out.keep(undefined);
	};
	const settled = () => {	// (every write begun is done, those begun meanwhile too)
		const was = writing;
		return pthen(was, () => was !== writing ? settled() : undefined);
	};
	const end = (act, bad, e) => {
		if (ending)
			return;
		ending = true;
		const go = () => {
			if (act)
				pthen(act(), () => finish(bad, e), (x) => finish(true, x));
			else
				finish(bad, e);
		};
		if (d.state === 'writable' && !wsclosing(d))
			pthen(settled(), go);
		else
			go();
	};
	if (o.signal) {
		onabort = () => {
			const e = o.signal.reason, acts = [];
			if (!o.noabort)
				acts.push(() => d.state === 'writable' ? wsabort(d, e) : pval());
			if (!o.nocancel)
				acts.push(() => s.state === 'readable' ? rscancel(s, e) : pval());
			end(() => pthen(P0.all(acts.map((f) => f())), () => undefined), true, e);
		};
		if (o.signal.aborted) {
			onabort();
			return out.p;
		}
		o.signal.addEventListener('abort', onabort);
	}
	const when = (st, bad, p, f) => { if (st.state === bad) f(); else pthen(p, f, () => {}); };
	const whenbad = (st, p, f) => { if (st.state === 'errored') f(st.err); else pthen(p, undefined, f); };
	whenbad(s, r.closed.p, (e) => {
		if (!o.noabort)
			end(() => wsabort(d, s.err), true, s.err);
		else
			end(undefined, true, s.err);
	});
	whenbad(d, w.closed.p, () => {
		if (!o.nocancel)
			end(() => rscancel(s, d.err), true, d.err);
		else
			end(undefined, true, d.err);
	});
	when(s, 'closed', r.closed.p, () => {
		if (!o.noclose)
			end(() => wrclosepropagate(w));
		else
			end();
	});
	if (wsclosing(d) || d.state === 'closed') {
		const e = new TypeError('The destination writable stream closed before all data could be piped to it');
		if (!o.nocancel)
			end(() => rscancel(s, e), true, e);
		else
			end(undefined, true, e);
	}
	let began = false;
	const step = () => {
		if (ending)
			return pval(true);
		const read = () => {
			if (ending)
				return true;
			const got = pledge();
			drread(r, {
				chunk(v) {	// (whoever put it in goes on before it is written)
					writing = pthen(pval(), () => {
						const p = wrwrite(w, v);
						got.keep(false);
						return pthen(p, undefined, () => {});
					});
				},
				close: () => got.keep(true),
				error: got.fail,
			});
			return got.p;
		};
		if (!began && w.ready.over && d.state === 'writable') {	// (the first is asked for as the pipe is made)
			began = true;
			return pval(read());
		}
		began = true;
		return pthen(w.ready.p, read);
	};
	const loop = () => pthen(step(), (done) => done ? undefined : loop());
	pquiet(loop());
	return out.p;
}

// ---- writable streams ----

let wsof, isws, wrof, iswr, wcof, iswc;
class WritableStream {
	#s;
	static {
		isws = (x) => isobj(x) && #s in x;
		wsof = (x) => { if (!isws(x)) throw nobrand(); return x.#s; };
	}
	constructor(sink, strategy) {
		const s = this.#s = {self: this, state: 'writable', err: undefined, writer: undefined, c: undefined, reqs: [], nowwriting: undefined,
			closing: undefined, nowclosing: undefined, aborting: undefined, pressure: false};
		if (sink === KEY)
			return;
		if (sink === null || sink !== undefined && !isobj(sink))
			throw new TypeError("Failed to construct 'WritableStream': The underlying sink is not an object.");
		const st = strategyof(strategy), o = sink === undefined ? {} : sink;
		const abort = callback(o, 'abort'), close = callback(o, 'close'), start = callback(o, 'start'), type = o.type, write = callback(o, 'write');
		if (type !== undefined)
			throw new RangeError("Failed to construct 'WritableStream': Invalid type is specified");
		const size = sizeof(st), hwm = hwmof(st, 1);
		wcsetup(s, start === undefined ? () => undefined : (c) => Reflect.apply(start, o, [c]),
			write === undefined ? () => pval() : (v, c) => pcall(write, o, [v, c]),
			close === undefined ? () => pval() : () => pcall(close, o, []),
			abort === undefined ? () => pval() : (e) => pcall(abort, o, [e]), hwm, size);
	}
	get locked() { return wsof(this).writer !== undefined; }
	abort(reason = undefined) {
		if (!isws(this))
			return pbad(nobrand());
		if (this.#s.writer)
			return pbad(new TypeError("Failed to execute 'abort' on 'WritableStream': Cannot abort a stream that already has a writer"));
		return wsabort(this.#s, reason);
	}
	close() {
		if (!isws(this))
			return pbad(nobrand());
		if (this.#s.writer)
			return pbad(new TypeError("Failed to execute 'close' on 'WritableStream': Cannot close a stream that already has a writer"));
		if (wsclosing(this.#s))
			return pbad(new TypeError("Failed to execute 'close' on 'WritableStream': Cannot close an already-closing stream"));
		return wsclose(this.#s);
	}
	getWriter() {
		wsof(this);
		return new WritableStreamDefaultWriter(this);
	}
}
function wsmake(start, write, close, abort, hwm = 1, size = () => 1) {
	const o = new WritableStream(KEY);
	wcsetup(wsof(o), start, write, close, abort, hwm, size);
	return o;
}
const wsclosing = (s) => s.closing !== undefined || s.nowclosing !== undefined;
function wsabort(s, reason) {
	if (s.state === 'closed' || s.state === 'errored')
		return pval();
	const c = wcof(s.c);
	c.ac.abort(reason);
	if (s.state === 'closed' || s.state === 'errored')
		return pval();
	if (s.aborting)
		return s.aborting.d.p;
	const was = s.state === 'erroring';
	if (was)
		reason = undefined;
	const d = pledge();
	s.aborting = {d, reason, was};
	if (!was)
		wserroring(s, reason);
	return d.p;
}
function wsclose(s) {
	if (s.state === 'closed' || s.state === 'errored')
		return pbad(new TypeError('Cannot close a ' + s.state.toUpperCase() + ' writable stream'));
	const d = s.closing = pledge(), w = s.writer;
	if (w && s.pressure && s.state === 'writable')
		w.ready.keep(undefined);
	const c = wcof(s.c);
	qput(c, KEY, 0);
	wcadvance(c);
	return d.p;
}
function wsdealerr(s, e) {
	if (s.state === 'writable')
		wserroring(s, e);
	else
		wsfinish(s);
}
function wserroring(s, e) {
	const c = wcof(s.c);
	s.state = 'erroring';
	s.err = e;
	if (s.writer)
		wrreadybad(s.writer, e);
	if (!s.nowwriting && !s.nowclosing && c.started)
		wsfinish(s);
}
function wsfinish(s) {
	s.state = 'errored';
	const c = wcof(s.c);
	qempty(c);
	const e = s.err;
	for (const d of s.reqs)
		d.fail(e);
	s.reqs = [];
	if (!s.aborting) {
		wsrejectclosing(s);
		return;
	}
	const a = s.aborting;
	s.aborting = undefined;
	if (a.was) {
		a.d.fail(e);
		wsrejectclosing(s);
		return;
	}
	const p = c.abort(a.reason);
	wcclear(c);
	pthen(p, () => { a.d.keep(undefined); wsrejectclosing(s); }, (x) => { a.d.fail(x); wsrejectclosing(s); });
}
function wsrejectclosing(s) {
	if (s.closing) {
		s.closing.fail(s.err);
		s.closing = undefined;
	}
	const w = s.writer;
	if (w) {
		pquiet(w.closed.p);
		w.closed.fail(s.err);
	}
}
function wspressure(s, on) {
	const w = s.writer;
	if (w && on !== s.pressure) {
		if (on)
			w.ready = pledge();
		else
			w.ready.keep(undefined);
	}
	s.pressure = on;
}

function wrtake(w, s) {
	w.s = s;
	s.writer = w;
	if (s.state === 'writable') {
		w.ready = !wsclosing(s) && s.pressure ? pledge() : pkept(undefined);
		w.closed = pledge();
	} else if (s.state === 'erroring') {
		w.ready = pfailed(s.err);
		w.closed = pledge();
	} else if (s.state === 'closed') {
		w.ready = pkept(undefined);
		w.closed = pkept(undefined);
	} else {
		w.ready = pfailed(s.err);
		w.closed = pfailed(s.err);
	}
}
function wrreadybad(w, e) {
	if (w.ready.over)
		w.ready = pfailed(e);
	else {
		pquiet(w.ready.p);
		w.ready.fail(e);
	}
}
function wrrelease(w) {
	const s = w.s, e = new TypeError('This writable stream writer has been streleased and cannot be used to monitor the stream\'s state');
	wrreadybad(w, e);
	if (w.closed.over)
		w.closed = pfailed(e);
	else {
		pquiet(w.closed.p);
		w.closed.fail(e);
	}
	s.writer = undefined;
	w.s = undefined;
}
function wrclosepropagate(w) {
	const s = w.s;
	if (wsclosing(s) || s.state === 'closed')
		return pval();
	if (s.state === 'errored')
		return pbad(s.err);
	return wsclose(s);
}
function wrwrite(w, v) {
	const s = w.s, c = wcof(s.c);
	let size = 1;
	if (c.size !== undefined)
		try { size = c.size(v); } catch (e) {
			if (s.state === 'writable')
				wserroring(s, e);
		}
	if (s !== w.s)
		return pbad(new TypeError('This writable stream writer has been streleased and cannot be used to write'));
	if (s.state === 'errored')
		return pbad(s.err);
	if (wsclosing(s) || s.state === 'closed')
		return pbad(new TypeError('Cannot write to a CLOSED writable stream'));
	if (s.state === 'erroring')
		return pbad(s.err);
	const d = pledge();
	s.reqs.push(d);
	wcwrite(c, v, size);
	return d.p;
}
class WritableStreamDefaultWriter {
	#w;
	static {
		iswr = (x) => isobj(x) && #w in x;
		wrof = (x) => { if (!iswr(x)) throw nobrand(); return x.#w; };
	}
	constructor(stream) {
		if (!isws(stream))
			throw new TypeError("Failed to construct 'WritableStreamDefaultWriter': parameter 1 is not of type 'WritableStream'.");
		if (wsof(stream).writer)
			throw new TypeError("Failed to construct 'WritableStreamDefaultWriter': Cannot create writer when WritableStream is locked");
		wrtake(this.#w = {}, wsof(stream));
	}
	get closed() { return iswr(this) ? this.#w.closed.p : pbad(nobrand()); }
	get desiredSize() {
		const s = wrof(this).s;
		if (!s)
			throw new TypeError("Failed to read the 'desiredSize' property from 'WritableStreamDefaultWriter': This writable stream writer has been streleased");
		return s.state === 'errored' || s.state === 'erroring' ? null : s.state === 'closed' ? 0 : wcdesired(wcof(s.c));
	}
	get ready() { return iswr(this) ? this.#w.ready.p : pbad(nobrand()); }
	abort(reason = undefined) {
		if (!iswr(this))
			return pbad(nobrand());
		return this.#w.s ? wsabort(this.#w.s, reason) : pbad(new TypeError('This writable stream writer has been streleased and cannot be used to abort'));
	}
	close() {
		if (!iswr(this))
			return pbad(nobrand());
		const s = this.#w.s;
		if (!s)
			return pbad(new TypeError('This writable stream writer has been streleased and cannot be used to close'));
		if (wsclosing(s))
			return pbad(new TypeError('Cannot close an already-closing stream'));
		return wsclose(s);
	}
	releaseLock() {
		const w = wrof(this);
		if (w.s)
			wrrelease(w);
	}
	write(chunk = undefined) {
		if (!iswr(this))
			return pbad(nobrand());
		return this.#w.s ? wrwrite(this.#w, chunk) : pbad(new TypeError('This writable stream writer has been streleased and cannot be used to write'));
	}
}

class WritableStreamDefaultController {
	#c;
	static {
		iswc = (x) => isobj(x) && #c in x;
		wcof = (x) => { if (!iswc(x)) throw nobrand(); return x.#c; };
	}
	constructor(key, c) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#c = c;
	}
	get signal() { return wcof(this).ac.signal; }
	error(e = undefined) {
		const c = wcof(this);
		if (c.s.state === 'writable')
			wcerror(c, e);
	}
}
function wcsetup(s, start, write, close, abort, hwm, size) {
	const c = {s, q: [], total: 0, ac: new AbortController(), started: false, size, hwm, write, close, abort};
	const o = c.self = s.c = new WritableStreamDefaultController(KEY, c);
	wspressure(s, wcdesired(c) <= 0);
	pthen(pval(start(o)), () => {
		c.started = true;
		wcadvance(c);
	}, (e) => {
		c.started = true;
		wsdealerr(s, e);
	});
}
const wcdesired = (c) => c.hwm - c.total;
function wcclear(c) { c.write = c.close = c.abort = c.size = undefined; }
function wcerror(c, e) {
	wcclear(c);
	wserroring(c.s, e);
}
function wcwrite(c, v, size) {
	const s = c.s;
	try { qput(c, v, size); } catch (e) {
		if (s.state === 'writable')
			wcerror(c, e);
		return;
	}
	if (!wsclosing(s) && s.state === 'writable')
		wspressure(s, wcdesired(c) <= 0);
	wcadvance(c);
}
function wcadvance(c) {
	const s = c.s;
	if (!c.started || s.nowwriting)
		return;
	if (s.state === 'erroring') {
		wsfinish(s);
		return;
	}
	if (!c.q.length)
		return;
	const v = c.q[0].v;
	if (v === KEY) {	// (the end of it)
		s.nowclosing = s.closing;
		s.closing = undefined;
		qtake(c);
		const p = c.close();
		wcclear(c);
		pthen(p, () => {
			s.nowclosing.keep(undefined);
			s.nowclosing = undefined;
			if (s.state === 'erroring') {
				s.err = undefined;
				if (s.aborting) {
					s.aborting.d.keep(undefined);
					s.aborting = undefined;
				}
			}
			s.state = 'closed';
			if (s.writer)
				s.writer.closed.keep(undefined);
		}, (e) => {
			s.nowclosing.fail(e);
			s.nowclosing = undefined;
			if (s.aborting) {
				s.aborting.d.fail(e);
				s.aborting = undefined;
			}
			wsdealerr(s, e);
		});
		return;
	}
	s.nowwriting = s.reqs.shift();
	pthen(c.write(v, c.self), () => {
		s.nowwriting.keep(undefined);
		s.nowwriting = undefined;
		qtake(c);
		if (!wsclosing(s) && s.state === 'writable')
			wspressure(s, wcdesired(c) <= 0);
		wcadvance(c);
	}, (e) => {
		if (s.state === 'writable')
			wcclear(c);
		s.nowwriting.fail(e);
		s.nowwriting = undefined;
		wsdealerr(s, e);
	});
}

// ---- transform streams ----

let tsof, tcof;
class TransformStream {
	#s;
	static { tsof = (x) => { if (!isobj(x) || !(#s in x)) throw nobrand(); return x.#s; }; }
	constructor(transformer, writable, readable) {
		const s = this.#s = {r: undefined, w: undefined, pressure: undefined, change: undefined, c: undefined};
		if (transformer === KEY)
			return;
		if (transformer === null || transformer !== undefined && !isobj(transformer))
			throw new TypeError("Failed to construct 'TransformStream': The transformer is not an object.");
		const ws = strategyof(writable), rs = strategyof(readable), o = transformer === undefined ? {} : transformer;
		const cancel = callback(o, 'cancel'), flush = callback(o, 'flush'), rtype = o.readableType, start = callback(o, 'start'), transform = callback(o, 'transform'), wtype = o.writableType;
		if (rtype !== undefined || wtype !== undefined)
			throw new RangeError("Failed to construct 'TransformStream': Invalid type is specified");
		const rh = hwmof(rs, 0), rz = sizeof(rs), wh = hwmof(ws, 1), wz = sizeof(ws);
		const began = pledge();
		tssetup(s, began.p, wh, wz, rh, rz);
		tcsetup(s, transform === undefined ? undefined : (v, c) => pcall(transform, o, [v, c]),
			flush === undefined ? () => pval() : (c) => pcall(flush, o, [c]),
			cancel === undefined ? () => pval() : (e) => pcall(cancel, o, [e]));
		began.keep(start === undefined ? undefined : Reflect.apply(start, o, [s.c]));
	}
	get readable() { return tsof(this).r; }
	get writable() { return tsof(this).w; }
}
function tsmake(transform, flush = () => pval(), cancel = () => pval()) {
	const o = new TransformStream(KEY), s = tsof(o);
	tssetup(s, pval(), 1, () => 1, 0, () => 1);
	tcsetup(s, transform, flush, cancel);
	return o;
}
function tssetup(s, began, wh, wz, rh, rz) {
	const start = () => began;
	s.w = wsmake(start, (v) => tswrite(s, v), () => tsclose(s), (e) => tsabort(s, e), wh, wz);
	s.r = rsmake(start, () => { tspressure(s, false); return s.change.p; }, (e) => tscancel(s, e), rh, rz);
	tspressure(s, true);
}
function tspressure(s, on) {
	if (s.change)
		s.change.keep(undefined);
	s.change = pledge();
	s.pressure = on;
}
function tserror(s, e) {
	rderror(rdof(rsof(s.r).c), e);
	tserrorwrite(s, e);
}
function tserrorwrite(s, e) {
	tcclear(tcof(s.c));
	const w = wsof(s.w);
	if (w.state === 'writable')
		wcerror(wcof(w.c), e);
	if (s.pressure)
		tspressure(s, false);
}
class TransformStreamDefaultController {
	#c;
	static { tcof = (x) => { if (!isobj(x) || !(#c in x)) throw nobrand(); return x.#c; }; }
	constructor(key, c) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#c = c;
	}
	get desiredSize() { return rddesired(rdof(rsof(tcof(this).s.r).c)); }
	enqueue(chunk = undefined) { tcenqueue(tcof(this), chunk); }
	error(e = undefined) { tserror(tcof(this).s, e); }
	terminate() {
		const s = tcof(this).s;
		rdclose(rsof(s.r).c);
		tserrorwrite(s, new TypeError('The transform stream has been terminated'));
	}
}
function tcsetup(s, transform, flush, cancel) {
	const c = {s, transform, flush, cancel, ending: undefined};
	s.c = new TransformStreamDefaultController(KEY, c);
	if (transform === undefined)
		c.transform = (v) => { try { tcenqueue(c, v); return pval(); } catch (e) { return pbad(e); } };
}
function tcclear(c) { c.transform = c.flush = c.cancel = undefined; }
function tcenqueue(c, v) {
	const s = c.s, r = rsof(s.r), rc = rdof(r.c);
	if (!rdopen(rc))
		throw new TypeError("Failed to execute 'enqueue' on 'TransformStreamDefaultController': Cannot enqueue a chunk into a readable stream that is closed or has been requested to be closed");
	try { rdenqueue(r.c, v); } catch (e) {
		tserrorwrite(s, e);
		throw r.err;
	}
	const on = !(r.reader && r.reader.reqs.length || rddesired(rc) > 0);
	if (on !== s.pressure)
		tspressure(s, true);
}
function tctransform(c, v) {
	return pthen(c.transform(v, c.s.c), undefined, (e) => {
		tserror(c.s, e);
		throw e;
	});
}
function tswrite(s, v) {
	const c = tcof(s.c);
	if (!s.pressure)
		return tctransform(c, v);
	return pthen(s.change.p, () => {
		const w = wsof(s.w);
		if (w.state === 'erroring')
			throw w.err;
		return tctransform(c, v);
	});
}
function tsabort(s, e) {
	const c = tcof(s.c);
	if (c.ending)
		return c.ending.p;
	const r = rsof(s.r);
	c.ending = pledge();
	const p = c.cancel(e);
	tcclear(c);
	pthen(p, () => {
		if (r.state === 'errored')
			c.ending.fail(r.err);
		else {
			rderror(rdof(r.c), e);
			c.ending.keep(undefined);
		}
	}, (x) => {
		rderror(rdof(r.c), x);
		c.ending.fail(x);
	});
	return c.ending.p;
}
function tsclose(s) {
	const c = tcof(s.c);
	if (c.ending)
		return c.ending.p;
	const r = rsof(s.r);
	c.ending = pledge();
	const p = c.flush(s.c);
	tcclear(c);
	pthen(p, () => {
		if (r.state === 'errored')
			c.ending.fail(r.err);
		else {
			rdclose(r.c);
			c.ending.keep(undefined);
		}
	}, (x) => {
		rderror(rdof(r.c), x);
		c.ending.fail(x);
	});
	return c.ending.p;
}
function tscancel(s, e) {
	const c = tcof(s.c);
	if (c.ending)
		return c.ending.p;
	const w = wsof(s.w);
	c.ending = pledge();
	const p = c.cancel(e);
	tcclear(c);
	pthen(p, () => {
		if (w.state === 'errored')
			c.ending.fail(w.err);
		else {
			if (w.state === 'writable')
				wcerror(wcof(w.c), e);
			if (s.pressure)
				tspressure(s, false);
			c.ending.keep(undefined);
		}
	}, (x) => {
		if (w.state === 'writable')
			wcerror(wcof(w.c), x);
		if (s.pressure)
			tspressure(s, false);
		c.ending.fail(x);
	});
	return c.ending.p;
}

// ---- strategies ----

const [bytesize, onesize] = [(chunk) => chunk.byteLength, () => 1];
for (const f of [bytesize, onesize])
	defineProperty(f, 'name', {value: 'size', configurable: true});
function mark(what, init) {
	if (!isobj(init))
		throw new TypeError(`Failed to construct '${what}': parameter 1 is not of type 'QueuingStrategyInit'.`);
	const h = init.highWaterMark;
	if (h === undefined)
		throw new TypeError(`Failed to construct '${what}': Failed to read the 'highWaterMark' property from 'QueuingStrategyInit': Required member is undefined.`);
	return +h;
}
class ByteLengthQueuingStrategy {
	#h;
	constructor(init) { this.#h = mark('ByteLengthQueuingStrategy', init); }
	get highWaterMark() { return this.#h; }
	get size() { this.#h; return bytesize; }
}
class CountQueuingStrategy {
	#h;
	constructor(init) { this.#h = mark('CountQueuingStrategy', init); }
	get highWaterMark() { return this.#h; }
	get size() { this.#h; return onesize; }
}

// ---- text and compressed streams ----

class TextEncoderStream {
	#t;
	constructor() {
		let high = '';	// (the first half of a pair, till the next chunk)
		this.#t = tsmake((v, c) => {
			try {
				let s = high + str(v);
				high = '';
				const k = s.charCodeAt(s.length - 1);
				if (k >= 0xd800 && k < 0xdc00) {
					high = s[s.length - 1];
					s = s.slice(0, -1);
				}
				if (s !== '')
					tcenqueue(tcof(c), new Uint8Array(utf8(s)));
				return pval();
			} catch (e) { return pbad(e); }
		}, (c) => {
			if (high !== '')
				tcenqueue(tcof(c), new Uint8Array([0xef, 0xbf, 0xbd]));
			return pval();
		});
	}
	get encoding() { this.#t; return 'utf-8'; }
	get readable() { return this.#t.readable; }
	get writable() { return this.#t.writable; }
}
class TextDecoderStream {
	#t; #d;
	constructor(label = 'utf-8', options = undefined) {
		const d = this.#d = new TextDecoder(label, dictof(options, 'The options'));
		this.#t = tsmake((v, c) => {
			try {
				if (!(v instanceof ArrayBuffer || ArrayBuffer.isView(v) || typeof SharedArrayBuffer === 'function' && v instanceof SharedArrayBuffer))
					throw new TypeError('The chunk is not bytes.');
				const s = d.decode(v, {stream: true});
				if (s !== '')
					tcenqueue(tcof(c), s);
				return pval();
			} catch (e) { return pbad(e); }
		}, (c) => {
			try {
				const s = d.decode();
				if (s !== '')
					tcenqueue(tcof(c), s);
				return pval();
			} catch (e) { return pbad(e); }
		});
	}
	get encoding() { return this.#d.encoding; }
	get fatal() { return this.#d.fatal; }
	get ignoreBOM() { return this.#d.ignoreBOM; }
	get readable() { return this.#t.readable; }
	get writable() { return this.#t.writable; }
}

// bytes made smaller, and back (the Compression Standard), a chunk at a
// time by the host's filters
function flated(what, format, make) {
	format = str(format);
	if (!['deflate', 'deflate-raw', 'gzip'].includes(format))
		throw new TypeError(`Failed to construct '${what}': Unsupported compression format: '${format}'`);
	const id = N.flate('open', format, make);
	const put = (c, r) => {
		if (typeof r === 'string')
			throw new TypeError(r);
		if (r.length)
			tcenqueue(tcof(c), r);
		const e = N.flate('error', id);	// (after what came before it)
		if (e !== null)
			throw new TypeError(e);
		return pval();
	};
	return tsmake((v, c) => {
		try {
			if (!(v instanceof ArrayBuffer || ArrayBuffer.isView(v)))
				throw new TypeError(`Failed to execute 'write' on 'WritableStreamDefaultWriter': The provided value is not of type '(ArrayBuffer or ArrayBufferView)'.`);
			return put(c, N.flate('put', id, bytesof(v)));
		} catch (e) { return pbad(e); }
	}, (c) => {
		try {
			const r = N.flate('end', id);
			N.flate('drop', id);
			return put(c, r);
		} catch (e) { return pbad(e); }
	}, () => { N.flate('drop', id); return pval(); });
}
class CompressionStream {
	#t;
	constructor(format) { ctorneeds(CompressionStream, 1, arguments.length); this.#t = flated('CompressionStream', format, 1); }
	get readable() { return this.#t.readable; }
	get writable() { return this.#t.writable; }
}
class DecompressionStream {
	#t;
	constructor(format) { ctorneeds(DecompressionStream, 1, arguments.length); this.#t = flated('DecompressionStream', format, 0); }
	get readable() { return this.#t.readable; }
	get writable() { return this.#t.writable; }
}
