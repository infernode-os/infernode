// Observables (WICG's Observable): what is told of values by those who
// make them, and taken apart and put together again before anybody
// listens; and EventTarget's when(), events as one.  Put into dom.js.

const {Observable, Subscriber} = (() => {

const obscall = (f, ...a) => { try { f(...a); } catch (e) { report(e); } };
const obsneeds = (C, op, f) => {
	if (typeof f !== 'function')
		throw new TypeError(`Failed to execute '${op}' on '${C}': parameter 1 is not of type 'Function'.`);
	return f;
};
const obsamount = (v) => { v = Math.trunc(Number(v)); return !Number.isFinite(v) ? 0 : v < 0 ? v + 2 ** 64 : v; };	// (unsigned long long)
function obssignal(o, op) {
	if (o === undefined || o === null)
		return null;
	if (typeof o !== 'object' && typeof o !== 'function')
		throw new TypeError(`Failed to execute '${op}' on 'Observable': The provided value is not of type 'SubscribeOptions'.`);
	const s = o.signal;
	if (s !== undefined && !(s instanceof AbortSignal))
		throw new TypeError(`Failed to execute '${op}' on 'Observable': Failed to read the 'signal' property from 'SubscribeOptions': Failed to convert value to 'AbortSignal'.`);
	return s === undefined ? null : s;
}
// a dictionary of functions, read in the order of their names
function obsdict(o, names, op) {
	const r = {};
	if (o === undefined || o === null)
		return r;
	if (typeof o === 'function')
		return {next: o};
	if (typeof o !== 'object')
		throw new TypeError(`Failed to execute '${op}' on 'Observable': The provided value is not of type '(ObservableSubscriptionCallback or SubscriptionObserver)'.`);
	for (const k of names) {
		const f = o[k];
		if (f === undefined)
			continue;
		if (typeof f !== 'function')
			throw new TypeError(`Failed to execute '${op}' on 'Observable': Failed to read the '${k}' property from 'SubscriptionObserver': The provided value is not a function.`);
		r[k] = f;
	}
	return r;
}

class Subscriber {
	#on = true;	// active
	#watching = [];	// the observers: {next, error, complete}, as an operator has them
	#after = [];	// teardowns
	#c = new AbortController();
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get active() { return this.#on; }
	get signal() { return this.#c.signal; }
	next(value) {
		const on = this.#on;
		opneeds('next', 'Subscriber', 1, arguments.length);
		if (on)
			for (const o of [...this.#watching])
				o.next(value);
	}
	error(error) {
		const on = this.#on;
		opneeds('error', 'Subscriber', 1, arguments.length);
		if (!on)
			return report(error);
		this.#shut(error);
		for (const o of [...this.#watching])
			o.error(error);
	}
	complete() {
		if (!this.#on)
			return;
		this.#shut();
		for (const o of [...this.#watching])
			o.complete();
	}
	addTeardown(teardown) {
		const on = this.#on;
		obsneeds('Subscriber', 'addTeardown', teardown);
		if (on)
			this.#after.push(teardown);
		else
			obscall(teardown);
	}
	#shut(...why) {
		if (!this.#on)
			return;
		this.#on = false;
		this.#c.abort(...why);
		for (const f of this.#after.reverse())
			obscall(f);
		this.#after = [];
	}
	// one more observer, until the signal it came with says otherwise: the last to go ends it
	static _add(s, o, signal) {
		s.#watching.push(o);
		if (!signal)
			return;
		if (signal.aborted) {
			s.#watching.splice(s.#watching.indexOf(o), 1);
			if (!s.#watching.length)
				s.#shut(signal.reason);
			return;
		}
		onabort(signal, () => {
			const k = s.#watching.indexOf(o);
			if (!s.#on || k < 0)
				return;
			s.#watching = s.#watching.filter((x) => x !== o);
			if (!s.#watching.length)
				s.#shut(signal.reason);
		});
	}
	static _on(s) { return s.#on; }
}
const addobserver = Subscriber._add, subscriberon = Subscriber._on;
delete Subscriber._add;
delete Subscriber._on;

const obsnew = (f) => new Observable(f);
const NOBODY = {next() {}, error: (e) => report(e), complete() {}};
// what a promise is made of: settled by finish or fail, which end the
// subscription too; the signal given with it ends it first
function promising(source, signal, go, whole) {	// (whole: only its completion settles it, so it needs none of its own)
	return new Promise((ok, no) => {
		const c = new AbortController(), own = !signal ? c.signal : whole ? signal : AbortSignal.any([c.signal, signal]);
		if (signal) {
			if (signal.aborted)
				return no(signal.reason);
			onabort(own, () => no(own.reason));
		}
		const end = (v) => { ok(v); c.abort(); }, fail = (e) => { no(e); c.abort(e); };
		source._sub({...NOBODY, error: no, ...go(ok, no, end, fail)}, own);
	});
}

class Observable {
	#f;
	#s = null;	// its subscriber, while there is one
	constructor(callback) {
		opneeds('constructor', 'Observable', 1, arguments.length);
		this.#f = obsneeds('Observable', 'constructor', callback);
	}
	_sub(o, signal) {
		if (this.#s && subscriberon(this.#s)) {
			addobserver(this.#s, o, signal);
			return;
		}
		const s = this.#s = new Subscriber(KEY);
		addobserver(s, o, signal);
		try {
			(0, this.#f)(s);
		} catch (e) {
			s.error(e);
		}
	}
	subscribe(observer = undefined, options = undefined) {
		this.#f;
		const o = obsdict(observer, ['complete', 'error', 'next'], 'subscribe'), signal = obssignal(options, 'subscribe');
		this._sub({next: o.next ? (v) => obscall(o.next, v) : () => {}, error: o.error ? (e) => obscall(o.error, e) : report, complete: o.complete ? () => obscall(o.complete) : () => {}}, signal);
	}
	static from(value) {
		opneeds('from', 'Observable', 1, arguments.length);
		if (value === null || typeof value !== 'object' && typeof value !== 'function')
			throw new TypeError("Failed to execute 'from' on 'Observable': Cannot convert value to an Observable.");
		if (value instanceof Observable)
			return value;
		const how = (k) => {
			const m = value[k];
			if (m === undefined || m === null)
				return null;
			if (typeof m !== 'function')
				throw new TypeError("Failed to execute 'from' on 'Observable': @@" + (k === Symbol.iterator ? 'iterator' : 'asyncIterator') + ' must be a callable.');
			return m;
		};
		const later = how(Symbol.asyncIterator);
		if (later)
			return obsnew((s) => walklater(s, value));
		if (how(Symbol.iterator))
			return obsnew((s) => walknow(s, value));
		if (value instanceof Promise)
			return obsnew((s) => { value.then((v) => { s.next(v); s.complete(); }, (e) => s.error(e)); });
		throw new TypeError("Failed to execute 'from' on 'Observable': Cannot convert value to an Observable.");
	}

	takeUntil(value) {
		this.#f;
		opneeds('takeUntil', 'Observable', 1, arguments.length);
		const until = Observable.from(value);
		return obsnew((s) => {
			until._sub({next() { s.complete(); }, error() { s.complete(); }, complete() {}}, s.signal);
			if (s.active)
				this._sub(through(s), s.signal);
		});
	}
	map(mapper) {
		this.#f;
		obsneeds('Observable', 'map', mapper);
		return obsnew((s) => {
			let k = 0;
			this._sub({...through(s), next(v) {
				try { v = mapper(v, k++); } catch (e) { return s.error(e); }
				s.next(v);
			}}, s.signal);
		});
	}
	filter(predicate) {
		this.#f;
		obsneeds('Observable', 'filter', predicate);
		return obsnew((s) => {
			let k = 0;
			this._sub({...through(s), next(v) {
				let yes;
				try { yes = predicate(v, k++); } catch (e) { return s.error(e); }
				if (yes)
					s.next(v);
			}}, s.signal);
		});
	}
	take(amount) {
		this.#f;
		opneeds('take', 'Observable', 1, arguments.length);
		const n = obsamount(amount);
		return obsnew((s) => {
			let left = n;
			if (!left)
				return s.complete();
			this._sub({...through(s), next(v) {
				s.next(v);
				if (!--left)
					s.complete();
			}}, s.signal);
		});
	}
	drop(amount) {
		this.#f;
		opneeds('drop', 'Observable', 1, arguments.length);
		const n = obsamount(amount);
		return obsnew((s) => {
			let left = n;
			this._sub({...through(s), next(v) {
				if (left)
					left--;
				else
					s.next(v);
			}}, s.signal);
		});
	}
	flatMap(mapper) {
		this.#f;
		obsneeds('Observable', 'flatMap', mapper);
		return obsnew((s) => {
			const waiting = [];
			let k = 0, busy = false, done = false;
			const go = (v) => {	// one inner at a time, the others' values waiting
				let inner;
				try { inner = Observable.from(mapper(v, k++)); } catch (e) { return s.error(e); }
				inner._sub({...through(s), complete() {
					if (waiting.length)
						return go(waiting.shift());
					busy = false;
					if (done)
						s.complete();
				}}, s.signal);
			};
			this._sub({...through(s), next(v) {
				if (busy)
					return waiting.push(v);
				busy = true;
				go(v);
			}, complete() {
				done = true;
				if (!busy)
					s.complete();
			}}, s.signal);
		});
	}
	switchMap(mapper) {
		this.#f;
		obsneeds('Observable', 'switchMap', mapper);
		return obsnew((s) => {
			let k = 0, c = null, done = false;
			this._sub({...through(s), next(v) {
				if (c)
					c.abort();
				const mine = c = new AbortController();
				let inner;
				try { inner = Observable.from(mapper(v, k++)); } catch (e) { return s.error(e); }
				inner._sub({...through(s), complete() {
					if (done)
						s.complete();
					else if (c === mine)
						c = null;
				}}, AbortSignal.any([mine.signal, s.signal]));
			}, complete() {
				done = true;
				if (!c)
					s.complete();
			}}, s.signal);
		});
	}
	inspect(inspector = undefined) {
		this.#f;
		const o = obsdict(inspector, ['abort', 'complete', 'error', 'next', 'subscribe'], 'inspect');
		return obsnew((s) => {
			let watch = o.abort || null;
			if (o.subscribe)
				try { (0, o.subscribe)(); } catch (e) { return s.error(e); }
			if (watch)
				onabort(s.signal, () => { const f = watch; watch = null; if (f) obscall(f, s.signal.reason); });
			const told = (f, a) => {
				if (f)
					try { f(...a); } catch (e) { watch = null; s.error(e); return false; }
				return true;
			};
			this._sub({
				next(v) { if (told(o.next, [v])) s.next(v); },
				error(e) { watch = null; if (told(o.error, [e])) s.error(e); },
				complete() { watch = null; if (told(o.complete, [])) s.complete(); },
			}, s.signal);
		});
	}
	catch(callback) {
		this.#f;
		obsneeds('Observable', 'catch', callback);
		return obsnew((s) => {
			this._sub({...through(s), error(e) {
				let inner;
				try { inner = Observable.from(callback(e)); } catch (e) { return s.error(e); }
				inner._sub(through(s), s.signal);
			}}, s.signal);
		});
	}
	finally(callback) {
		this.#f;
		obsneeds('Observable', 'finally', callback);
		return obsnew((s) => {
			s.addTeardown(() => callback());
			this._sub(through(s), s.signal);
		});
	}

	toArray(options = undefined) { return answered(this, 'toArray', options, null, () => (ok) => { const l = []; return {next(v) { l.push(v); }, complete() { ok(l); }}; }); }
	forEach(callback, options = undefined) {
		return answered(this, 'forEach', options, callback, () => (ok, no, end, fail) => {
			let k = 0;
			return {next(v) { try { callback(v, k++); } catch (e) { fail(e); } }, complete() { ok(undefined); }};
		});
	}
	every(predicate, options = undefined) {
		return answered(this, 'every', options, predicate, () => (ok, no, end, fail) => {
			let k = 0;
			return {next(v) { let y; try { y = predicate(v, k++); } catch (e) { return fail(e); } if (!y) end(false); }, complete() { ok(true); }};
		});
	}
	some(predicate, options = undefined) {
		return answered(this, 'some', options, predicate, () => (ok, no, end, fail) => {
			let k = 0;
			return {next(v) { let y; try { y = predicate(v, k++); } catch (e) { return fail(e); } if (y) end(true); }, complete() { ok(false); }};
		});
	}
	find(predicate, options = undefined) {
		return answered(this, 'find', options, predicate, () => (ok, no, end, fail) => {
			let k = 0;
			return {next(v) { let y; try { y = predicate(v, k++); } catch (e) { return fail(e); } if (y) end(v); }, complete() { ok(undefined); }};
		});
	}
	first(options = undefined) {
		return answered(this, 'first', options, null, () => (ok, no, end) => ({next: end, complete() { no(new RangeError('No values in Observable')); }}));
	}
	last(options = undefined) {
		return answered(this, 'last', options, null, () => (ok, no) => {
			let v, any = false;
			return {next(x) { v = x; any = true; }, complete() { any ? ok(v) : no(new RangeError('No values in Observable')); }};
		});
	}
	reduce(reducer, initialValue = undefined, options = undefined) {
		const given = arguments.length > 1;
		return answered(this, 'reduce', options, reducer, () => (ok, no, end, fail) => {
			let v = initialValue, any = given, k = 0;
			return {next(x) {
				if (!any) {
					v = x;
					any = true;
					k = 1;	// (as an array's has it)
					return;
				}
				try { v = reducer(v, x, k++); } catch (e) { fail(e); }
			}, complete() { any ? ok(v) : no(new TypeError('Reduce of empty observable with no initial value')); }};
		});
	}
	static _is(o) { return #f in o; }
}
const isobservable = Observable._is;
delete Observable._is;
const observing = Observable.prototype._sub;
delete Observable.prototype._sub;
defineProperty(Observable.prototype, '_sub', {value: observing});

const through = (s) => ({next: (v) => s.next(v), error: (e) => s.error(e), complete: () => s.complete()});
function answered(o, op, options, f, go) {	// (a promise's method fails by its promise)
	try {
		if (!isobj(o) || !isobservable(o))
			throw new TypeError('Illegal invocation');
		if (f !== null)
			obsneeds('Observable', op, f);
		return promising(o, obssignal(options, op), go(), op === 'toArray' || op === 'last');
	} catch (e) {
		return Promise.reject(e);
	}
}

// an iterable's values, all now, until the subscription ends
function walknow(s, value) {
	let it, next;
	if (s.signal.aborted)
		return;
	try {
		it = value[Symbol.iterator]();
		if (!isobj(it))
			throw new TypeError('Result of the Symbol.iterator method is not an object');
		next = it.next;
	} catch (e) {
		return s.error(e);
	}
	if (s.signal.aborted)
		return;
	let over = false;
	onabort(s.signal, () => {
		if (over)
			return;
		const f = it.return;	// (what it raises is raised where the signal was given)
		if (f !== undefined && f !== null) {
			const r = f.call(it);
			if (!isobj(r))
				throw new TypeError("The iterator's return() did not return an Object");
		}
	});
	for (;;) {
		let r, done, v;
		try {
			r = next.call(it);
			if (!isobj(r))
				throw new TypeError('Iterator result ' + str(r) + ' is not an object');
			done = r.done;
			if (!done)
				v = r.value;
		} catch (e) {
			over = true;
			return s.error(e);
		}
		if (done) {
			over = true;
			return s.complete();
		}
		s.next(v);
		if (s.signal.aborted)
			return;
	}
}
// and an async iterable's, each when it comes
function walklater(s, value) {
	let it, next, over = false;
	if (s.signal.aborted)
		return;
	try {
		const m = value[Symbol.asyncIterator];	// (none any more: its other)
		it = m === undefined || m === null ? value[Symbol.iterator]() : m.call(value);
		if (!isobj(it))
			throw new TypeError('Result of the Symbol.asyncIterator method is not an object');
	} catch (e) {
		return s.error(e);
	}
	const failed = (e) => { over = true; s.error(e); };
	try {
		next = it.next;
	} catch (e) {
		Promise.reject(e).catch(failed);
		return;
	}
	if (s.signal.aborted)
		return;
	onabort(s.signal, () => {
		if (over)
			return;
		const f = it.return;
		if (f !== undefined && f !== null) {
			new Promise((ok) => ok(f.call(it, s.signal.reason))).then((r) => { if (!isobj(r)) throw new TypeError("The iterator's return() did not return an Object"); });
		}
	});
	const step = () => {
		let p;
		try {
			p = Promise.resolve(next.call(it));
		} catch (e) {
			p = Promise.reject(e);
		}
		p.then((r) => {
			let v;
			try {
				if (!isobj(r))
					throw new TypeError('Iterator result ' + str(r) + ' is not an object');
				const done = r.done;
				if (s.signal.aborted)
					return;
				if (done) {
					over = true;
					return s.complete();
				}
				v = r.value;
			} catch (e) {
				return failed(e);
			}
			s.next(v);
			if (!s.signal.aborted)
				step();
		}, failed);
	};
	step();
}

shownin(EventTarget.prototype, {when(type, options = undefined) {
	const target = this === undefined || this === null ? G : this;
	if (!(target instanceof EventTarget))
		throw new TypeError('Illegal invocation');
	opneeds('when', 'EventTarget', 1, arguments.length);
	type = str(type);
	const o = isobj(options) ? options : {}, how = {capture: !!o.capture};
	if (o.passive !== undefined)
		how.passive = !!o.passive;
	return obsnew((s) => {
		if (s.signal.aborted)
			return;
		target.addEventListener(type, (ev) => s.next(ev), {...how, signal: s.signal});
	});
}});
return {Observable, Subscriber};
})();
