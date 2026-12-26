// partial.js - markup put into the page a part at a time (HTML partial
// updates): the setters that take markup as it is and put it beside,
// before or after what is there, those that take it from a stream, and
// <template for=name>, whose contents take the place of the marker of
// that name.  Put into dom.js, after internals.js.
//
// The parser itself (html.b) does the templates whose markers are in the
// same markup; here are those for markers already in the element that is
// streamed into.

class WritableStreamDefaultWriter {
	constructor(s) {
		if (!(s instanceof WritableStream))
			throw new TypeError("Failed to construct 'WritableStreamDefaultWriter': parameter 1 is not of type 'WritableStream'.");
		if (s._writer)
			throw new TypeError("Failed to construct 'WritableStreamDefaultWriter': Cannot create writer when WritableStream is locked");
		s._writer = this;
		hidden(this, {_s: s});
	}
	get closed() { return this._s ? this._s._done : Promise.reject(new TypeError('This writer has been released.')); }
	get ready() { return this._s ? this._s._last.then(() => undefined, () => undefined) : Promise.reject(new TypeError('This writer has been released.')); }
	get desiredSize() {
		if (!this._s)
			throw new TypeError('This writer has been released.');
		return this._s._state === 'errored' ? null : this._s._state === 'open' ? 1 : 0;
	}
	write(chunk) { return this._s ? towrite(this._s, chunk) : Promise.reject(new TypeError('This writer has been released.')); }
	close() { return this._s ? toclose(this._s) : Promise.reject(new TypeError('This writer has been released.')); }
	abort(why) { return this._s ? toabort(this._s, why) : Promise.reject(new TypeError('This writer has been released.')); }
	releaseLock() {
		if (this._s) {
			this._s._writer = null;
			this._s = null;
		}
	}
}
class WritableStream {
	constructor(sink = {}, strategy = {}) {
		if (sink === null || typeof sink !== 'object')
			throw new TypeError("Failed to construct 'WritableStream': The provided value is not of type 'object'.");
		if (sink.type !== undefined)
			throw new RangeError("Failed to construct 'WritableStream': Invalid type is specified");
		const c = {error: (x) => errored(this, x), signal: null};
		const ac = new AbortController();
		c.signal = ac.signal;
		hidden(this, {_sink: sink, _c: c, _ac: ac, _writer: null, _state: 'open', _why: undefined, _done: null, _end: null, _fail: null, _last: null});
		this._done = new Promise((end, fail) => { this._end = end; this._fail = fail; });
		this._done.catch(() => {});
		const r = typeof sink.start === 'function' ? sink.start(c) : undefined;
		this._last = Promise.resolve(r);
		this._last.catch((x) => errored(this, x));
	}
	get locked() { return !!this._writer; }
	getWriter() { return new WritableStreamDefaultWriter(this); }
	close() { return this._writer ? Promise.reject(new TypeError('Cannot close a locked stream')) : toclose(this); }
	abort(why) { return this._writer ? Promise.reject(new TypeError('Cannot abort a locked stream')) : toabort(this, why); }
}
globals({WritableStream, WritableStreamDefaultWriter});
function errored(s, x) {
	if (s._state === 'errored' || s._state === 'closed')
		return;
	s._state = 'errored';
	s._why = x;
	s._fail(x);
}
// each call of the sink once the one before it has ended
function sunk(s, f) {
	const p = s._last.then(() => {
		if (s._state === 'errored')
			throw s._why;
		return f();
	});
	s._last = p.then(() => undefined, (x) => { errored(s, x); });
	return p.then(() => undefined);
}
function towrite(s, chunk) {
	if (s._state === 'errored')
		return Promise.reject(s._why);
	if (s._state !== 'open')
		return Promise.reject(new TypeError('Cannot write to a closing writable stream'));
	return sunk(s, () => typeof s._sink.write === 'function' ? s._sink.write(chunk, s._c) : undefined);
}
function toclose(s) {
	if (s._state !== 'open')
		return Promise.reject(new TypeError('Cannot close a ' + s._state + ' writable stream'));
	s._state = 'closing';
	return sunk(s, () => typeof s._sink.close === 'function' ? s._sink.close() : undefined).then(() => {
		s._state = 'closed';
		s._end(undefined);
	});
}
function toabort(s, why) {
	if (s._state === 'closed' || s._state === 'errored')
		return Promise.resolve();
	s._ac.abort(why);
	errored(s, why);
	return Promise.resolve(typeof s._sink.abort === 'function' ? s._sink.abort(why) : undefined).then(() => undefined);
}

// a marker's name, and whether a comment node is one
const markername = (i) => N.kind(i) === COMMENT && (N.name(i) === '?start' || N.name(i) === '?marker') ? wrap(i).getAttribute('name') : null;
function findmarker(top, name) {
	for (let c = N.first(top); c; c = N.next(c)) {
		if (markername(c) === name)
			return c;
		if (N.kind(c) === ELEMENT && !(N.name(c) === 'template' && N.ns(c) === 0)) {
			const m = findmarker(c, name);
			if (m)
				return m;
		}
	}
	return 0;
}
// the templates of frag whose markers are in top already
function patchinto(frag, top) {
	for (const t of select(idof(frag), 'template[for]', true)) {
		const name = N.attr(t, 'for'), m = name ? findmarker(top, name) : 0;
		if (!m)
			continue;
		const into = wrap(N.parent(m)), content = wrap(t).content;
		let end = m, gone = [];
		if (N.name(m) === '?start') {
			let depth = 1;
			end = 0;
			for (let c = N.next(m); c; c = N.next(c)) {
				if (N.kind(c) === COMMENT && N.name(c) === '?start')
					depth++;
				else if (N.kind(c) === COMMENT && N.name(c) === '?end' && --depth === 0) {
					end = c;
					break;
				}
				gone.push(c);
			}
		}
		for (const c of gone)
			if (N.parent(c) === idof(into))
				wrap(c).remove();
		wrap(t).remove();
		into.insertBefore(content, end && N.parent(end) === idof(into) ? wrap(end) : null);
		wrap(m).remove();
		if (end && end !== m)
			wrap(end).remove();
	}
}

function unsafe(html, o, ctx) {
	const f = N.create(DOCUMENT, '', 0);
	const run = o && o.runScripts, l = run ? N.parse(str(html)) : fragparse(str(html), ctx);
	for (const n of l)
		N.insert(f, n, 0);
	declareshadows(f);
	return wrap(f);
}
const WHEREPUT = {
	'': (el, f) => el.replaceChildren(f), Append: (el, f) => el.append(f), Prepend: (el, f) => el.prepend(f),
	Before: (el, f) => el.before(f), After: (el, f) => el.after(f), ReplaceWith: (el, f) => el.replaceWith(f),
};
for (const [name, put] of Object.entries(WHEREPUT)) {
	const inside = name === '' || name === 'Append' || name === 'Prepend';
	const one = (name ? name[0].toLowerCase() + name.slice(1) : 'set') + 'HTMLUnsafe', many = 'stream' + name + 'HTMLUnsafe';
	const parent = (el, what) => {
		const p = inside ? el : el.parentNode;
		if (!p)
			throw domerr('NoModificationAllowedError', `Failed to execute '${what}': This element has no parent node.`);
		if (!inside && p.nodeType === 9)
			throw domerr('NoModificationAllowedError', `Failed to execute '${what}': This element's parent is of type '#document', which is not an element node.`);
		return p;
	};
	for (const C of inside ? [Element, ShadowRoot] : [Element, CharacterData]) {
		if (name)
			hidden(C.prototype, {[one](html, o) {
				arity(one, arguments, 1);
				const p = parent(this, one);
				put(this, unsafe(html, o, p.localName));
			}});
		hidden(C.prototype, {[many](o) {
			const el = this, p = parent(this, many);
			let text = '';
			return new WritableStream({
				write(c) { text += str(c); },
				close() {
					const f = unsafe(text, o, p.localName);
					if (name)
						patchinto(f, idof(p));
					put(el, f);
				},
			});
		}});
	}
}
