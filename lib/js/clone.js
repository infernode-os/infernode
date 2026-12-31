// Values given another time (HTML 2.7, "safe passing of structured
// data"): structuredClone(), and what a message to a port or a window of
// this realm carries.  Put into dom.js, after worker.js, whose
// transfers() and cloneof() these use.

const boxed = (C, v) => { try { return [Reflect.apply(C.prototype.valueOf, v, [])]; } catch (x) { return null; } };
const isbox = (C, v) => v instanceof C && boxed(C, v) !== null;

function structuredClone(value, options = undefined) {
	opneeds('structuredClone', 'Window', 1, arguments.length);
	return cloned(value, transfers(dictof(options, 'The options').transfer, true));
}
// v again, with what l lists given: its ports, as they are now, in ports
function cloned(v, l, ports = []) {
	for (const x of l)
		if (x instanceof ArrayBuffer && x.detached)
			throw domerr('DataCloneError', 'An ArrayBuffer is detached and could not be cloned.');
	const seen = new Map(), later = [];
	const one = (v) => {
		if (typeof v !== 'object' || v === null) {
			if (typeof v === 'function' || typeof v === 'symbol')
				throw notcloned(String(v));
			return v;
		}
		if (seen.has(v))
			return seen.get(v);
		const keep = (r) => { seen.set(v, r); return r; };
		for (const C of [Boolean, Number, String])
			if (isbox(C, v))
				return keep(new C(boxed(C, v)[0]));
		if (isbox(BigInt, v))
			return keep(Object(boxed(BigInt, v)[0]));
		if (v instanceof Symbol)
			throw notcloned('Object(Symbol)');
		if (v instanceof Date)
			return keep(new Date(v.getTime()));
		if (v instanceof CryptoKey)
			return keep(keyagain(v));
		if (v instanceof RegExp)
			return keep(new RegExp(v.source, v.flags));
		if (typeof SharedArrayBuffer === 'function' && v instanceof SharedArrayBuffer)
			return keep(v);
		if (v instanceof ArrayBuffer) {
			if (l.includes(v)) {	// (given once all has been read: a getter may yet use it)
				if (v.detached)
					throw domerr('DataCloneError', 'An ArrayBuffer is detached and could not be cloned.');
				later.push(v);
				return keep({_moved: v});
			}
			if (v.detached)
				throw domerr('DataCloneError', 'An ArrayBuffer is detached and could not be cloned.');
			if (!v.resizable)
				return keep(v.slice(0));
			const r = new ArrayBuffer(v.byteLength, {maxByteLength: v.maxByteLength});
			new Uint8Array(r).set(new Uint8Array(v));
			return keep(r);
		}
		if (ArrayBuffer.isView(v)) {
			const dv = v instanceof DataView;
			let at, n;
			try { at = v.byteOffset; n = dv ? v.byteLength : v.length; } catch (x) { throw domerr('DataCloneError', 'A view is out of bounds and could not be cloned.'); }
			const b = one(v.buffer), C = VIEWS[dv ? 'DataView' : viewname.call(v)];
			const follows = v.buffer.resizable && at + v.byteLength === v.buffer.byteLength;
			if (b._moved) {
				const r = {_view: C, buffer: v.buffer, at, n: follows ? undefined : n};
				return keep(r);
			}
			return keep(follows ? new C(b, at) : new C(b, at, n));
		}
		if (v instanceof Map) {
			const r = keep(new Map()), all = [...v];
			for (const [a, b] of all) {
				const ca = one(a), cb = one(b);
				r.set(ca, cb);
				fix(ca, () => { throw notcloned('A key'); });
				fix(cb, (x) => r.set(ca, x));
			}
			return r;
		}
		if (v instanceof Set) {
			const r = keep(new Set());
			for (const a of [...v])
				r.add(one(a));
			return r;
		}
		const own = cloneof(v, l);
		if (own !== undefined)
			return keep(own);
		if (v instanceof Error && !IFACEPROTOS.has(Object.getPrototypeOf(v))) {
			const name = v.name, C = {EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError}[name === undefined ? 'Error' : str(name)] || Error;
			const d = Object.getOwnPropertyDescriptor(v, 'message'), r = d && 'value' in d ? new C(str(d.value)) : new C(), st = v.stack;
			keep(r);
			if (typeof st === 'string')
				defineProperty(r, 'stack', {value: st, writable: true, configurable: true});
			if (Object.hasOwn(v, 'cause')) {
				const c = one(v.cause);
				defineProperty(r, 'cause', {value: c, writable: true, configurable: true});
				fix(c, (x) => defineProperty(r, 'cause', {value: x, writable: true, configurable: true}));
			}
			return r;
		}
		if (v instanceof FileList && Object.hasOwn(v, '_l'))
			return keep(filelist(v._l.map((f) => one(f))));
		if (!Array.isArray(v) && (isnode(v) || v === G || !plain(v)))
			throw notcloned(isnode(v) ? 'A node' : '#<' + (v.constructor && v.constructor.name || 'Object') + '>');
		const r = keep(Array.isArray(v) ? new Array(v.length) : {});
		for (const k of Object.keys(v))
			if (Object.hasOwn(v, k)) {
				const x = one(v[k]), put = (y) => defineProperty(r, k, {value: y, writable: true, enumerable: true, configurable: true});
				put(x);
				fix(x, put);
			}
		return r;
	};
	const fixes = [], fix = (x, put) => { if (isobj(x) && (Object.hasOwn(x, '_moved') || Object.hasOwn(x, '_view'))) fixes.push([x, put]); };
	let r = one(v);
	const gone = new Map();
	for (const b of l)
		if (b instanceof ArrayBuffer) {
			if (b.detached)
				throw domerr('DataCloneError', 'An ArrayBuffer is detached and could not be cloned.');
			gone.set(b, detach.call(b));
		} else {
			const c = seen.has(b) ? seen.get(b) : cloneof(b, l);
			if (b instanceof MessagePort)
				ports.push(c);
		}
	const made = new Map(), real = (x) => {
		if (!made.has(x))
			made.set(x, x._moved ? gone.get(x._moved) : x.n === undefined ? new x._view(gone.get(x.buffer), x.at) : new x._view(gone.get(x.buffer), x.at, x.n));
		return made.get(x);
	};
	for (const [x, put] of fixes)
		put(real(x));
	return isobj(r) && (Object.hasOwn(r, '_moved') || Object.hasOwn(r, '_view')) ? real(r) : r;
}

function postMessage(message, targetOrigin, transfer = undefined) {
	opneeds('postMessage', 'Window', 1, arguments.length);
	let to = '/', l;
	if (arguments.length > 1 && (targetOrigin === undefined || targetOrigin === null || isobj(targetOrigin)) && arguments.length < 3) {
		const o = dictof(targetOrigin, 'The options');
		to = o.targetOrigin === undefined ? '/' : wellformed(o.targetOrigin);
		l = transfers(o.transfer, true);
	} else if (arguments.length > 1) {
		to = wellformed(targetOrigin);
		l = transfers(transfer, true);
	} else
		l = [];
	const own = origin(parseurl(pageurl));
	if (to !== '*' && to !== '/') {
		const u = parseurl(to);
		if (!u)
			throw domerr('SyntaxError', `Failed to execute 'postMessage' on 'Window': Invalid target origin '${to}' in a call to 'postMessage'.`);
		to = origin(u);
	} else if (to === '/')
		to = own;
	const ports = [], v = cloned(message, l, ports), f = running(), source = f ? framewin(f) : G;
	queuetask(() => {
		if (to === '*' || to === own)
			fire(G, 'message', {data: v, origin: own, source, ports}, MessageEvent);
	});
}

// ---- streams given away (Streams 8.2) ----
//
// A stream goes as a port: what is read of it, or written to it, passes
// between the two as messages of a type, 'chunk', 'close', 'error' or
// 'pull', and its other end is piped to or from the stream given.

const isstream = (v) => v instanceof ReadableStream || v instanceof WritableStream || v instanceof TransformStream;
const portpost = MessagePort.prototype.postMessage, portclose = MessagePort.prototype.close;
const portsay = (p, type, value) => { Reflect.apply(portpost, p, [{type, value}]); };
const portdone = (p) => { Reflect.apply(portclose, p, []); };
const porttell = (p, type, value) => {	// (what cannot go, the other end is told of in its place)
	try {
		portsay(p, type, value);
	} catch (e) {
		try { portsay(p, 'error', e); } catch { /* (nor can that) */ }
		portdone(p);
		throw e;
	}
};
function porthears(p, f) {
	p._onmessage = (ev) => f(ev.data.type, ev.data.value);
	p.start();
}
function readablefrom(p) {
	const o = rsmake(() => undefined, () => { portsay(p, 'pull', undefined); return pval(); }, (e) => {
		try { porttell(p, 'error', e); } catch (x) { return pbad(x); }
		portdone(p);
		return pval();
	}, 0), c = rsof(o).c;
	porthears(p, (type, v) => {
		if (type === 'chunk')
			rdenqueue(c, v);
		else if (type === 'close' || type === 'error')
			(type === 'close' ? rdclose(c) : rderror(rdof(c), v), portdone(p));
	});
	return o;
}
function writableto(p) {
	let full = pledge();
	const o = wsmake(() => undefined, (v) => {
		full ||= pkept(undefined);
		return pthen(full.p, () => {
			full = pledge();
			porttell(p, 'chunk', v);
		});
	}, () => {
		portsay(p, 'close', undefined);
		portdone(p);
		return pval();
	}, (e) => {
		try { porttell(p, 'error', e); } catch (x) { return pbad(x); }
		portdone(p);
		return pval();
	}), s = wsof(o);
	porthears(p, (type, v) => {
		if (type === 'error' && s.state === 'writable')
			wcerror(wcof(s.c), v);
		if (type === 'pull' || type === 'error') {
			full && full.keep(undefined);
			full = undefined;
		}
	});
	return o;
}
// the ports of a stream given: its reading end's, then its writing end's
function streamports(v) {
	const free = (x) => { if (x) throw domerr('DataCloneError', 'Cannot transfer a locked stream'); }, get = (C, k) => Object.getOwnPropertyDescriptor(C.prototype, k).get.call(v);
	const [r, w] = v instanceof ReadableStream ? [v, null] : v instanceof WritableStream ? [null, v] : [get(TransformStream, 'readable'), get(TransformStream, 'writable')];
	r && free(rsof(r).reader);
	w && free(wsof(w).writer);
	const pair = () => { const a = new MessagePort(KEY), b = new MessagePort(KEY); (a._other = b, b._other = a); return [a, b]; }, ports = [];
	if (r) {
		const [a, b] = pair();
		pquiet(rspipe(rsof(r), wsof(writableto(a)), {}));
		ports.push(b);
	}
	if (w) {
		const [a, b] = pair();
		pquiet(rspipe(rsof(readablefrom(a)), wsof(w), {}));
		ports.push(b);
	}
	return ports;
}
const streamkind = (v) => v instanceof ReadableStream ? 'r' : v instanceof WritableStream ? 'w' : 't';
function streamof(kind, ports) {
	if (kind !== 't')
		return kind === 'r' ? readablefrom(ports[0]) : writableto(ports[0]);
	const o = new TransformStream(KEY), s = tsof(o);
	(s.r = readablefrom(ports[0]), s.w = writableto(ports[1]));
	return o;
}
