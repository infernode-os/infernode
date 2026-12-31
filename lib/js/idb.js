// IndexedDB (W3C, 3.0): databases of the page's own, kept while the page
// is: another page of its origin has its own, empty.  Values are kept as
// clones (clone.js).  Each of a transaction's requests is a task.
// Put into dom.js.

const IDBS = new Map();		// name -> {name, version, stores, conns, txs, queue}
const idberr = (name, m) => domerr(name, m);

class DOMStringList {
	#l;
	constructor(k, l) {
		if (k !== KEY)
			throw illegal();
		this.#l = l;
		l.forEach((s, n) => defineProperty(this, n, {value: s, enumerable: true, configurable: true}));
	}
	get length() { return this.#l.length; }
	item(k) { opneeds('item', 'DOMStringList', 1, arguments.length); return this.#l[k >>> 0] ?? null; }
	contains(s) { opneeds('contains', 'DOMStringList', 1, arguments.length); return this.#l.includes(str(s)); }
	[Symbol.iterator]() { return this.#l[Symbol.iterator](); }
}
const namelist = (l) => new DOMStringList(KEY, [...l].sort((a, b) => a < b ? -1 : a > b ? 1 : 0));

// ---- keys (2.4): [kind, value], kinds in their order ----

const KNUM = 0, KDATE = 1, KSTR = 2, KBIN = 3, KARR = 4;
function tokey(v, seen) {	// null: it is no key.  What reading v throws goes on out
	if (typeof v === 'number')
		return v !== v ? null : [KNUM, v === 0 ? 0 : v];
	if (typeof v === 'string')
		return [KSTR, v];
	if (typeof v !== 'object' || v === null)
		return null;
	if (v instanceof Date) {
		const t = Date.prototype.getTime.call(v);
		return t !== t ? null : [KDATE, t];
	}
	if (v instanceof ArrayBuffer || ArrayBuffer.isView(v)) {
		const b = ArrayBuffer.isView(v) ? v.buffer : v;
		if (b.detached || typeof SharedArrayBuffer === 'function' && b instanceof SharedArrayBuffer)
			return null;
		return [KBIN, v === b ? new Uint8Array(b.slice(0)) : new Uint8Array(b, v.byteOffset, v.byteLength).slice()];
	}
	if (!Array.isArray(v))
		return null;
	if (seen && seen.includes(v))
		return null;
	seen = seen ? [...seen, v] : [v];
	const r = [], n = v.length;
	for (let k = 0; k < n; k++) {
		if (!Object.hasOwn(v, k))
			return null;
		const x = tokey(v[k], seen);
		if (x === null)
			return null;
		defineProperty(r, k, {value: x, writable: true, enumerable: true, configurable: true});	// (past a setter of the page's)
	}
	return [KARR, r];
}
function validkey(v) {
	const k = tokey(v);
	if (k === null)
		throw idberr('DataError', 'The parameter is not a valid key.');
	return k;
}
function multikeys(v) {	// a multiEntry index's: what are keys of an array, each once
	if (!Array.isArray(v)) {
		const k = tokey(v);
		return k === null ? null : [k];
	}
	const r = [];
	for (let k = 0; k < v.length; k++) {
		let x = null;
		try {
			x = Object.hasOwn(v, k) ? tokey(v[k], [v]) : null;
		} catch (e) {}
		if (x !== null && !r.some((y) => keycmp(x, y) === 0))
			r.push(x);
	}
	return r;
}
function keycmp(a, b) {
	if (a[0] !== b[0])
		return a[0] < b[0] ? -1 : 1;
	const x = a[1], y = b[1];
	if (a[0] <= KSTR)
		return x < y ? -1 : x > y ? 1 : 0;
	const n = Math.min(x.length, y.length);
	for (let k = 0; k < n; k++) {
		const c = a[0] === KBIN ? x[k] - y[k] : keycmp(x[k], y[k]);
		if (c)
			return c < 0 ? -1 : 1;
	}
	return Math.sign(x.length - y.length);
}
const fromkey = (k) => k === undefined || k === null ? undefined : k[0] === KDATE ? new Date(k[1]) : k[0] === KBIN ? k[1].slice().buffer : k[0] === KARR ? k[1].map(fromkey) : k[1];

// ---- key paths (2.5) ----

const KEYNAME = /^[$_\p{ID_Start}][$\u200c\u200d\p{ID_Continue}]*(?:\.[$_\p{ID_Start}][$\u200c\u200d\p{ID_Continue}]*)*$/u;
const goodpath = (p) => Array.isArray(p) ? p.length > 0 && p.every((x) => x === '' || KEYNAME.test(x)) : p === '' || KEYNAME.test(p);
const pathof = (p) => p === null || p === undefined ? null : isobj(p) && typeof p[Symbol.iterator] === 'function' ? [...p].map(str) : str(p);
function atpath(v, p) {	// undefined: there is nothing there
	if (Array.isArray(p)) {
		const r = [];
		for (const x of p) {
			const y = atpath(v, x);
			if (y === undefined)
				return undefined;
			r.push(y);
		}
		return r;
	}
	if (p === '')
		return v;
	for (const id of p.split('.')) {
		if (typeof v === 'string' && id === 'length')
			v = v.length;
		else if (Array.isArray(v) && id === 'length')
			v = v.length;
		else if (v instanceof Blob && (id === 'size' || id === 'type'))
			v = v[id];
		else if (v instanceof File && (id === 'name' || id === 'lastModified'))
			v = v[id];
		else if (!isobj(v) || !Object.hasOwn(v, id))
			return undefined;
		else
			v = v[id];
		if (v === undefined)
			return undefined;
	}
	return v;
}
function mayinject(v, p) {
	const ids = p.split('.'), last = ids.pop();
	for (const id of ids) {
		if (!isobj(v))
			return false;
		if (!Object.hasOwn(v, id))
			return true;
		v = v[id];
	}
	return isobj(v) && !(v instanceof Blob);
}
function inject(v, p, key) {
	const ids = p.split('.'), last = ids.pop();
	for (const id of ids) {
		if (!Object.hasOwn(v, id))
			defineProperty(v, id, {value: {}, writable: true, enumerable: true, configurable: true});
		v = v[id];
	}
	defineProperty(v, last, {value: fromkey(key), writable: true, enumerable: true, configurable: true});
}

// ---- records: arrays in their keys' order ----

function lowest(l, key, pk, after) {	// the first of l not before key (and pk), or past it
	let a = 0, b = l.length;
	while (a < b) {
		const m = (a + b) >> 1;
		let c = keycmp(l[m].key, key);
		if (c === 0 && pk)
			c = keycmp(l[m].pk, pk);
		if (c < 0 || after && c === 0)
			a = m + 1;
		else
			b = m;
	}
	return a;
}
function ranged(l, r) {	// where in l the range r is, from and to
	const a = r.lo ? lowest(l, r.lo, null, r.loopen) : 0, b = r.hi ? lowest(l, r.hi, null, !r.hiopen) : l.length;
	return [a, Math.max(a, b)];
}

class IDBKeyRange {
	#r;
	constructor(k, r) {
		if (k !== KEY)
			throw illegal();
		this.#r = r;
	}
	static _of(x) { return x.#r; }
	static _is(x) { return isobj(x) && #r in x; }
	get lower() { return fromkey(this.#r.lo); }
	get upper() { return fromkey(this.#r.hi); }
	get lowerOpen() { return this.#r.loopen; }
	get upperOpen() { return this.#r.hiopen; }
	static only(v) { ctorish('only', 'IDBKeyRange', arguments.length, 1); const k = validkey(v); return new IDBKeyRange(KEY, {lo: k, hi: k, loopen: false, hiopen: false}); }
	static lowerBound(v, open = false) { ctorish('lowerBound', 'IDBKeyRange', arguments.length, 1); return new IDBKeyRange(KEY, {lo: validkey(v), hi: null, loopen: !!open, hiopen: true}); }
	static upperBound(v, open = false) { ctorish('upperBound', 'IDBKeyRange', arguments.length, 1); return new IDBKeyRange(KEY, {lo: null, hi: validkey(v), loopen: true, hiopen: !!open}); }
	static bound(a, b, lo = false, hi = false) {
		ctorish('bound', 'IDBKeyRange', arguments.length, 2);
		const x = validkey(a), y = validkey(b), c = keycmp(x, y);
		if (c > 0)
			throw idberr('DataError', 'The lower key is greater than the upper key.');
		if (c === 0 && (lo || hi))
			throw idberr('DataError', 'The lower key and upper key are equal and one of the bounds is open.');
		return new IDBKeyRange(KEY, {lo: x, hi: y, loopen: !!lo, hiopen: !!hi});
	}
	includes(v) {
		opneeds('includes', 'IDBKeyRange', 1, arguments.length);
		return inrange(validkey(v), this.#r);
	}
}
const ctorish = (op, C, n, has) => { if (n < has) throw new TypeError(`Failed to execute '${op}' on '${C}': ${has} argument${has > 1 ? 's' : ''} required, but only ${n} present.`); };
function inrange(k, r) {
	if (r.lo) {
		const c = keycmp(k, r.lo);
		if (c < 0 || c === 0 && r.loopen)
			return false;
	}
	if (r.hi) {
		const c = keycmp(k, r.hi);
		if (c > 0 || c === 0 && r.hiopen)
			return false;
	}
	return true;
}
const ALLKEYS = {lo: null, hi: null, loopen: false, hiopen: false};
function rangeof(v, must) {
	if (IDBKeyRange._is(v))
		return IDBKeyRange._of(v);
	if (v === undefined || v === null) {
		if (must)
			throw idberr('DataError', 'No key or key range specified.');
		return ALLKEYS;
	}
	const k = validkey(v);
	return {lo: k, hi: k, loopen: false, hiopen: false};
}
function enforced(v, max, what) {	// Web IDL's [EnforceRange]
	const n = +v;
	if (n !== n || n === Infinity || n === -Infinity || Math.trunc(n) < 0 || Math.trunc(n) > max)
		throw new TypeError(`${what}: Value is outside the range of an integer.`);
	return Math.trunc(n) + 0;
}

// ---- requests ----

class IDBRequest extends EventTarget {
	constructor(k, source, tx) {
		if (k !== KEY)
			throw illegal();
		super();
		hidden(this, {_result: undefined, _error: null, _source: source, _tx: tx, _done: false});
	}
	get result() {
		if (!this._done)
			throw idberr('InvalidStateError', "Failed to read the 'result' property from 'IDBRequest': The request has not finished.");
		return this._result;
	}
	get error() {
		if (!this._done)
			throw idberr('InvalidStateError', "Failed to read the 'error' property from 'IDBRequest': The request has not finished.");
		return this._error;
	}
	get source() { return this._source; }
	get transaction() { return this._tx; }
	get readyState() { return this._done ? 'done' : 'pending'; }
}
class IDBOpenDBRequest extends IDBRequest {}
handlerprops(IDBRequest.prototype, ['success', 'error']);
handlerprops(IDBOpenDBRequest.prototype, ['blocked', 'upgradeneeded']);
const IDBVersionChangeEvent = evclass('IDBVersionChangeEvent', Event, {oldVersion: 0, newVersion: null});

// an event told, its microtasks run after it; whether a listener threw
function idbtell(target, ev, up) {
	hidden(ev, {[UPS]: up || []});
	THREW = false;
	dispatch(target, trusted(ev));
	const t = THREW;
	idbdrain();
	return t;
}

// ---- transactions ----

const overlaps = (a, b) => a._scope.some((s) => b._scope.includes(s));
class IDBTransaction extends EventTarget {
	constructor(k, conn, scope, mode, durability) {
		if (k !== KEY)
			throw illegal();
		super();
		hidden(this, {_conn: conn, _scope: scope, _mode: mode, _dur: durability, _active: true, _state: 'open', _error: null, _queue: [], _undo: [], _handles: new Map(), _going: false, _made: false, _started: false, _after: null, _task: 0});
	}
	get objectStoreNames() { return namelist(this._mode === 'versionchange' ? this._conn._names : this._scopenames); }
	get _scopenames() { return this._scope.map((s) => s.name); }
	get mode() { return this._mode; }
	get durability() { return this._dur; }
	get db() { return this._conn; }
	get error() { return this._error; }
	objectStore(name) {
		opneeds('objectStore', 'IDBTransaction', 1, arguments.length);
		name = str(name);
		if (this._state === 'finished' || this._state === 'aborting' && !this._active)
			throw idberr('InvalidStateError', "Failed to execute 'objectStore' on 'IDBTransaction': The transaction has finished.");
		const s = this._conn._db.stores.get(name);
		if (!s || this._mode !== 'versionchange' && !this._scope.includes(s))
			throw idberr('NotFoundError', "Failed to execute 'objectStore' on 'IDBTransaction': The specified object store was not found.");
		return storehandle(this, s);
	}
	commit() {
		if (this._state !== 'open' || !this._active)
			throw idberr('InvalidStateError', "Failed to execute 'commit' on 'IDBTransaction': The transaction is not active.");
		this._state = 'committing';
		this._active = false;
		txgo(this);
	}
	abort() {
		if (this._state !== 'open')
			throw idberr('InvalidStateError', "Failed to execute 'abort' on 'IDBTransaction': The transaction has " + (this._state === 'committing' ? 'been committed.' : 'finished.'));
		txabort(this, null);
	}
}
handlerprops(IDBTransaction.prototype, ['abort', 'complete', 'error']);
const livetx = (tx) => tx._state === 'open' && tx._active && (tx._made || fresh(tx));
// one a script has just made is active until its callback has ended, and
// its microtasks: an event's listener (idbdrain) or the task
let FRESH = [];
const fresh = (tx) => tx._task === N.taskno();
function idbdrain() {
	N.drain();
	const l = FRESH;
	FRESH = [];
	for (const tx of l)
		settled(tx);
}
function settled(tx) {
	if (tx._made)
		return;
	tx._active = false;
	tx._made = true;
	txgo(tx);
}
function mustlive(tx, op) {
	if (!livetx(tx))
		throw idberr('TransactionInactiveError', `Failed to execute '${op}': The transaction is not active.`);
}
function begin(tx) {	// it waits for those before it whose stores it needs
	const db = tx._conn._db;
	db.txs.push(tx);
	tx._task = N.taskno();
	FRESH.push(tx);
	queuetask(() => { FRESH = FRESH.filter((t) => t !== tx); settled(tx); });
}
function maystart(tx) {
	for (const t of tx._conn._db.txs) {
		if (t === tx)
			return true;
		if ((t._mode !== 'readonly' || tx._mode !== 'readonly') && overlaps(t, tx))
			return false;
	}
	return true;
}
function txgo(tx) {	// the next of its requests; its end, when there are none
	if (tx._going || tx._state === 'finished' || tx._state === 'aborting' || !tx._made && tx._state === 'open')
		return;
	if (!tx._started && !maystart(tx))
		return;
	tx._started = true;
	tx._going = true;
	if (!tx._queue.length && !tx._active)
		tx._state = 'committing';	// (of itself: nothing more can be asked of it)
	queuetask(() => {
		tx._going = false;
		if (tx._state === 'finished' || tx._state === 'aborting')
			return;
		const q = tx._queue.shift();
		if (!q) {
			if (tx._active)
				return;
			txend(tx);
			return;
		}
		let r, err = null;
		const mark = tx._undo.length;
		try {
			r = q.op();
		} catch (x) {
			if (!(x instanceof DOMException))
				x = idberr('UnknownError', String(x));
			err = x;
			undoto(tx, mark);
		}
		if (!q.req) {	// an index's making
			if (err)
				txabort(tx, err);
			else
				txgo(tx);
			return;
		}
		reqdone(tx, q.req, r, err);
		txgo(tx);
	});
}
function reqdone(tx, req, r, err) {
	req._done = true;
	req._result = err ? undefined : r;
	req._error = err;
	const was = tx._state, ev = new Event(err ? 'error' : 'success', {bubbles: !!err, cancelable: !!err});
	if (was === 'open')
		tx._active = true;
	const threw = idbtell(req, ev, [tx, tx._conn]);
	tx._active = false;
	if (tx._state === 'finished' || tx._state === 'aborting')
		return;
	if (threw && tx._state === 'open')
		txabort(tx, idberr('AbortError', 'Uncaught exception in event handler.'));
	else if (err && !ev.defaultPrevented)
		txabort(tx, err);
}
function txask(tx, source, op, req) {
	req = req || new IDBRequest(KEY, source, tx);
	tx._queue.push({op, req});
	txgo(tx);
	return req;
}
function undoto(tx, n) {
	while (tx._undo.length > n)
		tx._undo.pop()();
}
function txgone(tx) {
	const db = tx._conn._db, k = db.txs.indexOf(tx);
	if (k >= 0)
		db.txs.splice(k, 1);
	for (const t of db.txs.slice())
		txgo(t);
}
function txend(tx) {	// committed
	tx._state = 'finished';
	tx._undo.length = 0;
	if (tx._mode === 'versionchange')
		tx._conn._upgrade = null;
	idbtell(tx, new Event('complete'), [tx._conn]);
	txgone(tx);
	if (tx._after)
		tx._after(true);
	closing(tx._conn);
}
function txabort(tx, err) {
	tx._state = 'aborting';
	tx._active = false;
	undoto(tx, 0);
	tx._error = err;
	const q = tx._queue.splice(0).filter((x) => x.req);
	const last = () => {
		tx._state = 'finished';
		if (tx._mode === 'versionchange')
			tx._conn._upgrade = null;
		idbtell(tx, new Event('abort', {bubbles: true}), [tx._conn]);
		txgone(tx);
		if (tx._after)
			tx._after(false);
		closing(tx._conn);
	};
	queuetask(() => {	// (each of its requests is told, then it is)
		for (const x of q) {
			x.req._done = true;
			x.req._result = undefined;
			x.req._error = idberr('AbortError', 'The transaction was aborted, so the request cannot be fulfilled.');
			idbtell(x.req, new Event('error', {bubbles: true, cancelable: true}), [tx, tx._conn]);
		}
		last();
	});
}

// ---- object stores and indexes ----

function putrec(tx, st, key, value, only) {	// (7.1)
	const k = lowest(st.recs, key), at = k < st.recs.length && keycmp(st.recs[k].key, key) === 0;
	if (at && only)
		throw idberr('ConstraintError', 'Key already exists in the object store.');
	if (at)
		delrecs(tx, st, k, k + 1);
	const adds = [];
	for (const ix of st.kept) {
		const l = indexkeys(ix, value);
		if (ix.unique)
			for (const x of l) {
				const j = lowest(ix.recs, x);
				if (j < ix.recs.length && keycmp(ix.recs[j].key, x) === 0)
					throw idberr('ConstraintError', `Unable to add key to index '${ix.name}': at least one key does not satisfy the uniqueness requirements.`);
			}
		adds.push([ix, l]);
	}
	const rec = {key, pk: key, value};
	st.recs.splice(k, 0, rec);
	tx._undo.push(() => st.recs.splice(lowest(st.recs, key), 1));
	for (const [ix, l] of adds)
		for (const x of l) {
			ix.recs.splice(lowest(ix.recs, x, key), 0, {key: x, pk: key, rec});
			tx._undo.push(() => ix.recs.splice(lowest(ix.recs, x, key), 1));
		}
}
function indexkeys(ix, value) {
	let v, k;
	try {
		v = atpath(value, ix.path);
		if (v === undefined)
			return [];
		if (ix.multi)
			return multikeys(v) || [];
		k = tokey(v);
	} catch (x) {
		return [];
	}
	return k === null ? [] : [k];
}
function delrecs(tx, st, a, b) {
	const gone = st.recs.splice(a, b - a);
	if (!gone.length)
		return;
	tx._undo.push(() => st.recs.splice(a, 0, ...gone));
	const set = new Set(gone);
	for (const ix of st.kept) {
		const was = ix.recs;
		ix.recs = was.filter((x) => !set.has(x.rec));
		tx._undo.push(() => { ix.recs = was; });
	}
}
function storehandle(tx, s) {
	let h = tx._handles.get(s);
	if (!h)
		tx._handles.set(s, h = new IDBObjectStore(KEY, tx, s));
	return h;
}
const GONE = "The object store has been deleted.", IXGONE = 'The index or its object store has been deleted.';
const DIRS = ['next', 'nextunique', 'prev', 'prevunique'];
function dirof(d) {
	if (d === undefined)
		return 'next';
	d = str(d);
	if (!DIRS.includes(d))
		throw new TypeError(`The provided value '${d}' is not a valid enum value of type IDBCursorDirection.`);
	return d;
}
// what getAll and its kin are asked for: a range and a count, or options
function askedall(o, a, n) {
	let q = a[0], count = a[1], dir = 'next';
	const opts = isobj(q) && !IDBKeyRange._is(q) && !(q instanceof Date) && !Array.isArray(q) && !(q instanceof ArrayBuffer) && !ArrayBuffer.isView(q);
	if (opts || n) {
		if (n && q !== undefined && q !== null && !isobj(q))
			throw new TypeError("The provided value is not of type 'IDBGetAllOptions'.");
		const x = q || {};
		count = x.count;
		dir = dirof(x.direction);
		q = x.query;
	}
	if (count !== undefined)
		count = enforced(count, 0xffffffff, 'count');
	return [q, count || Infinity, dir];
}
function pickall(l, r, count, dir, out) {
	const [a, b] = ranged(l, r), res = [], uniq = dir.endsWith('unique');
	if (dir.startsWith('next')) {
		for (let k = a; k < b && res.length < count; k++)
			if (!uniq || k === a || keycmp(l[k].key, l[k - 1].key) !== 0)
				res.push(l[k]);
	} else
		for (let k = b - 1; k >= a && res.length < count; k--)
			if (!uniq || k === a || keycmp(l[k].key, l[k - 1].key) !== 0)
				res.push(l[k]);
	return res.map(out);
}
class IDBRecord {
	constructor(k, a, b, c) { if (k !== KEY) throw illegal(); hidden(this, {_r: [a, b, c]}); }
	get key() { return this._r[0]; }
	get primaryKey() { return this._r[1]; }
	get value() { return this._r[2]; }
}
const valueof1 = (r) => (r = r.rec || r) && cloned(r.value, []);

// what a store and an index are both asked
class IDBSource {
	_check(op) {
		if (this._gone())
			throw idberr('InvalidStateError', `Failed to execute '${op}' on '${this.constructor.name}': ` + (this instanceof IDBIndex ? IXGONE : GONE));
		mustlive(this._tx, `${op}' on '${this.constructor.name}`);
	}
	get(q) { this._check('get'); opneeds('get', this.constructor.name, 1, arguments.length); const r = rangeof(q, true); return txask(this._tx, this, () => { const [a, b] = ranged(this._s.recs, r); return a < b ? valueof1(this._s.recs[a]) : undefined; }); }
	getKey(q) { this._check('getKey'); opneeds('getKey', this.constructor.name, 1, arguments.length); const r = rangeof(q, true); return txask(this._tx, this, () => { const [a, b] = ranged(this._s.recs, r); return a < b ? fromkey(this._s.recs[a].pk) : undefined; }); }
	_all(op, a, out, opts) {
		const [q, count, dir] = askedall(this, a, opts);
		this._check(op);
		const r = rangeof(q, false);
		return txask(this._tx, this, () => pickall(this._s.recs, r, count, dir, out));
	}
	getAll() { return this._all('getAll', arguments, valueof1); }
	getAllKeys() { return this._all('getAllKeys', arguments, (x) => fromkey(x.pk)); }
	getAllRecords() { return this._all('getAllRecords', arguments, (x) => new IDBRecord(KEY, fromkey(x.key), fromkey(x.pk), valueof1(x)), true); }
	count(q) { this._check('count'); const r = rangeof(q, false); return txask(this._tx, this, () => { const [a, b] = ranged(this._s.recs, r); return b - a; }); }
	_cursor(op, q, d, keys) {
		d = dirof(d);
		this._check(op);
		const c = new (keys ? IDBCursor : IDBCursorWithValue)(KEY, this, d, rangeof(q, false), keys);
		c._req = txask(this._tx, this, () => c._step(1));
		return c._req;
	}
	openCursor(q, d) { return this._cursor('openCursor', q, d, false); }
	openKeyCursor(q, d) { return this._cursor('openKeyCursor', q, d, true); }
}
function samepath(p) { return Array.isArray(p) ? p.slice() : p; }

class IDBObjectStore {
	constructor(k, tx, s) {
		if (k !== KEY)
			throw illegal();
		hidden(this, {_tx: tx, _s: s, _path: samepath(s.path), _ixs: new Map(), _name: s.name, _names: new Set(s.indexes.keys())});
	}
	_gone() { return !!this._s.gone; }
	get name() { return this._name; }
	set name(v) {
		v = str(v);
		if (this._gone())
			throw idberr('InvalidStateError', GONE);
		if (this._tx._mode !== 'versionchange')
			throw idberr('InvalidStateError', 'The database is not running a version change transaction.');
		mustlive(this._tx, 'name');
		const s = this._s, m = this._tx._conn._db.stores, was = s.name;
		if (was === v)
			return;
		if (m.has(v))
			throw idberr('ConstraintError', 'An object store with the specified name already exists.');
		const conn = this._tx._conn, names = new Set(conn._names);
		m.delete(was);
		m.set(v, s);
		s.name = this._name = v;
		conn._names.delete(was);
		conn._names.add(v);
		this._tx._undo.push(() => { m.delete(v); m.set(was, s); s.name = was; if (s.born !== this._tx) this._name = was; conn._names = names; });
	}
	get keyPath() { return this._path; }
	get indexNames() { return namelist(this._names); }
	get transaction() { return this._tx; }
	get autoIncrement() { return !!this._s.auto; }
	put(v, k) { opneeds('put', 'IDBObjectStore', 1, arguments.length); return this._put('put', v, k, k !== undefined, false, this); }
	add(v, k) { opneeds('add', 'IDBObjectStore', 1, arguments.length); return this._put('add', v, k, k !== undefined, true, this); }
	_put(op, v, k, has, only, source, key0) {
		const s = this._s, tx = this._tx;
		this._check(op);
		if (tx._mode === 'readonly')
			throw idberr('ReadOnlyError', `Failed to execute '${op}' on 'IDBObjectStore': The transaction is read-only.`);
		if (s.path !== null && has)
			throw idberr('DataError', `Failed to execute '${op}' on 'IDBObjectStore': The object store uses in-line keys and the key parameter was provided.`);
		if (s.path === null && !s.auto && !has)
			throw idberr('DataError', `Failed to execute '${op}' on 'IDBObjectStore': The object store uses out-of-line keys and has no key generator and the key parameter was not provided.`);
		let key = has ? validkey(k) : null;
		tx._active = false;	// (a getter of the value's may ask for nothing)
		let val;
		try { val = cloned(v, []); } finally { tx._active = true; }
		if (s.path !== null) {
			const x = atpath(val, s.path);
			if (x !== undefined) {
				key = tokey(x);
				if (key === null)
					throw idberr('DataError', `Failed to execute '${op}' on 'IDBObjectStore': Evaluating the object store's key path yielded a value that is not a valid key.`);
			} else if (!s.auto)
				throw idberr('DataError', `Failed to execute '${op}' on 'IDBObjectStore': Evaluating the object store's key path did not yield a value.`);
			else if (!mayinject(val, s.path))
				throw idberr('DataError', `Failed to execute '${op}' on 'IDBObjectStore': A generated key could not be inserted into the value.`);
		}
		return txask(tx, source, () => {
			let k = key;
			if (s.auto) {
				const was = s.next;
				if (k === null) {
					if (s.next > 9007199254740992)
						throw idberr('ConstraintError', 'Maximum key generator value reached.');
					k = [KNUM, s.next++];
					if (s.path !== null)
						inject(val, s.path, k);
				} else if (k[0] === KNUM && k[1] >= s.next)
					s.next = k[1] >= 9007199254740992 ? Infinity : Math.floor(k[1]) + 1;
				if (s.next !== was)
					tx._undo.push(() => { s.next = was; });
			}
			putrec(tx, s, k, val, only);
			return fromkey(k);
		});
	}
	delete(q) {
		opneeds('delete', 'IDBObjectStore', 1, arguments.length);
		this._check('delete');
		if (this._tx._mode === 'readonly')
			throw idberr('ReadOnlyError', "Failed to execute 'delete' on 'IDBObjectStore': The transaction is read-only.");
		const r = rangeof(q, true);
		return txask(this._tx, this, () => { delrecs(this._tx, this._s, ...ranged(this._s.recs, r)); });
	}
	clear() {
		this._check('clear');
		if (this._tx._mode === 'readonly')
			throw idberr('ReadOnlyError', "Failed to execute 'clear' on 'IDBObjectStore': The transaction is read-only.");
		return txask(this._tx, this, () => { delrecs(this._tx, this._s, 0, this._s.recs.length); });
	}
	index(name) {
		opneeds('index', 'IDBObjectStore', 1, arguments.length);
		name = str(name);
		if (this._gone())
			throw idberr('InvalidStateError', "Failed to execute 'index' on 'IDBObjectStore': " + GONE);
		if (this._tx._state === 'finished' || this._tx._state === 'aborting')
			throw idberr('InvalidStateError', "Failed to execute 'index' on 'IDBObjectStore': The transaction has finished.");
		const x = this._s.indexes.get(name);
		if (!x)
			throw idberr('NotFoundError', "Failed to execute 'index' on 'IDBObjectStore': The specified index was not found.");
		return this._ix(x);
	}
	_ix(x) {
		let h = this._ixs.get(x);
		if (!h)
			this._ixs.set(x, h = new IDBIndex(KEY, this, x));
		return h;
	}
	createIndex(name, path, o) {
		opneeds('createIndex', 'IDBObjectStore', 2, arguments.length);
		name = str(name);
		path = path === null ? 'null' : path === undefined ? 'undefined' : pathof(path);
		const multi = !!(o && o.multiEntry), unique = !!(o && o.unique), tx = this._tx, s = this._s;
		if (tx._mode !== 'versionchange')
			throw idberr('InvalidStateError', "Failed to execute 'createIndex' on 'IDBObjectStore': The database is not running a version change transaction.");
		if (this._gone())
			throw idberr('InvalidStateError', "Failed to execute 'createIndex' on 'IDBObjectStore': " + GONE);
		mustlive(tx, "createIndex' on 'IDBObjectStore");
		if (s.indexes.has(name))
			throw idberr('ConstraintError', "Failed to execute 'createIndex' on 'IDBObjectStore': An index with the specified name already exists.");
		if (!goodpath(path))
			throw idberr('SyntaxError', "Failed to execute 'createIndex' on 'IDBObjectStore': The keyPath argument contains an invalid key path.");
		if (multi && Array.isArray(path))
			throw idberr('InvalidAccessError', "Failed to execute 'createIndex' on 'IDBObjectStore': The keyPath argument was an array and the multiEntry option is true.");
		const ix = {name, path, multi, unique, recs: [], gone: false, store: s, born: tx}, was = new Set(this._names);
		s.indexes.set(name, ix);
		this._names.add(name);
		tx._undo.push(() => { s.indexes.delete(ix.name); ix.gone = true; this._names = was; });
		tx._queue.push({req: null, op: () => {
			const l = [];
			for (const rec of s.recs)
				for (const key of indexkeys(ix, rec.value))
					l.push({key, pk: rec.key, rec});
			l.sort((a, b) => keycmp(a.key, b.key) || keycmp(a.pk, b.pk));
			if (unique && l.some((x, k) => k && keycmp(x.key, l[k - 1].key) === 0))
				throw idberr('ConstraintError', `Unable to add key to index '${name}': at least one key does not satisfy the uniqueness requirements.`);
			ix.recs = l;
			s.kept.add(ix);
			tx._undo.push(() => s.kept.delete(ix));
		}});
		txgo(tx);
		return this._ix(ix);
	}
	deleteIndex(name) {
		opneeds('deleteIndex', 'IDBObjectStore', 1, arguments.length);
		name = str(name);
		const tx = this._tx, s = this._s, x = s.indexes.get(name);
		if (tx._mode !== 'versionchange')
			throw idberr('InvalidStateError', "Failed to execute 'deleteIndex' on 'IDBObjectStore': The database is not running a version change transaction.");
		if (this._gone())
			throw idberr('InvalidStateError', "Failed to execute 'deleteIndex' on 'IDBObjectStore': " + GONE);
		mustlive(tx, "deleteIndex' on 'IDBObjectStore");
		if (!x)
			throw idberr('NotFoundError', "Failed to execute 'deleteIndex' on 'IDBObjectStore': The specified index was not found.");
		const was = new Set(this._names);
		s.indexes.delete(name);
		x.gone = true;
		this._names.delete(name);
		tx._undo.push(() => { s.indexes.set(x.name, x); x.gone = false; this._names = was; });
		tx._queue.push({req: null, op: () => {	// (what was asked before it still minds it)
			if (s.kept.delete(x))
				tx._undo.push(() => s.kept.add(x));
		}});
		txgo(tx);
	}
}
class IDBIndex {
	constructor(k, os, x) {
		if (k !== KEY)
			throw illegal();
		hidden(this, {_os: os, _tx: os._tx, _s: x, _path: samepath(x.path), _name: x.name});
	}
	_gone() { return !!this._s.gone || !!this._s.store.gone; }
	get name() { return this._name; }
	set name(v) {
		v = str(v);
		if (this._tx._mode !== 'versionchange')
			throw idberr('InvalidStateError', 'The database is not running a version change transaction.');
		if (this._gone())
			throw idberr('InvalidStateError', IXGONE);
		mustlive(this._tx, 'name');
		const x = this._s, m = x.store.indexes, was = x.name, os = this._os;
		if (was === v)
			return;
		if (m.has(v))
			throw idberr('ConstraintError', 'An index with the specified name already exists.');
		const names = new Set(os._names);
		m.delete(was);
		m.set(v, x);
		x.name = this._name = v;
		os._names.delete(was);
		os._names.add(v);
		this._tx._undo.push(() => { m.delete(v); m.set(was, x); x.name = was; if (x.born !== this._tx) this._name = was; os._names = names; });
	}
	get objectStore() { return this._os; }
	get keyPath() { return this._path; }
	get multiEntry() { return this._s.multi; }
	get unique() { return this._s.unique; }
}
for (const C of [IDBObjectStore, IDBIndex])
	for (const n of Object.getOwnPropertyNames(IDBSource.prototype))
		if (n !== 'constructor' && !Object.hasOwn(C.prototype, n))
			defineProperty(C.prototype, n, Object.getOwnPropertyDescriptor(IDBSource.prototype, n));

// ---- cursors ----

class IDBCursor {
	constructor(k, source, dir, range, keys) {
		if (k !== KEY)
			throw illegal();
		hidden(this, {_source: source, _dir: dir, _range: range, _keysonly: keys, _at: null, _pk: null, _got: false, _key: undefined, _prim: undefined, _value: undefined, _req: null, _tx: source._tx});
	}
	get source() { return this._source; }
	get direction() { return this._dir; }
	get key() { return this._key; }
	get primaryKey() { return this._prim; }
	get request() { return this._req; }
	get _store() { return this._source instanceof IDBIndex ? this._source._os : this._source; }
	_step(count, key, pk) {	// (7.6: the next record that is past where it is)
		const l = this._source._s.recs, fwd = this._dir.startsWith('next'), uniq = this._dir.endsWith('unique');
		let rec = null;
		while (count-- > 0) {
			const [a, b] = ranged(l, this._range);
			let k;
			if (fwd) {
				k = a;
				if (this._at)
					k = Math.max(k, uniq ? lowest(l, this._at, null, true) : lowest(l, this._at, this._pk, true));
				if (key)
					k = Math.max(k, lowest(l, key, pk, false));
				rec = k < b ? l[k] : null;
			} else {
				k = b - 1;
				if (this._at)
					k = Math.min(k, (uniq ? lowest(l, this._at, null, false) : lowest(l, this._at, this._pk, false)) - 1);
				if (key)
					k = Math.min(k, lowest(l, key, pk, true) - 1);
				if (uniq && k >= a)	// (the first of those with that key)
					k = Math.max(a, lowest(l, l[k].key));
				rec = k >= a ? l[k] : null;
			}
			if (!rec)
				break;
			this._at = rec.key;
			this._pk = rec.pk;
		}
		if (!rec) {
			this._key = this._prim = this._value = undefined;
			this._got = false;
			return null;
		}
		this._key = fromkey(rec.key);
		this._prim = fromkey(rec.pk);
		if (!this._keysonly)
			this._value = valueof1(rec);
		this._got = true;
		return this;
	}
	_may(op) {
		mustlive(this._tx, `${op}' on 'IDBCursor`);
		if (this._source._gone())
			throw idberr('InvalidStateError', `Failed to execute '${op}' on 'IDBCursor': The cursor's source or effective object store has been deleted.`);
	}
	_ready(op) {
		if (!this._got)
			throw idberr('InvalidStateError', `Failed to execute '${op}' on 'IDBCursor': The cursor is being iterated or has iterated past its end.`);
	}
	_go(count, key, pk) {
		this._got = false;
		this._req._done = false;
		this._req._result = undefined;
		txask(this._tx, null, () => this._step(count, key, pk), this._req);
	}
	advance(n) {
		opneeds('advance', 'IDBCursor', 1, arguments.length);
		n = enforced(n, 0xffffffff, "Failed to execute 'advance' on 'IDBCursor'");
		if (n === 0)
			throw new TypeError("Failed to execute 'advance' on 'IDBCursor': A count argument with value 0 (zero) was supplied, must be greater than 0.");
		this._may('advance');
		this._ready('advance');
		this._go(n);
	}
	continue(key) {
		this._may('continue');
		this._ready('continue');
		let k = null;
		if (key !== undefined) {
			k = validkey(key);
			const c = keycmp(k, this._at);
			if (this._dir.startsWith('next') ? c <= 0 : c >= 0)
				throw idberr('DataError', "Failed to execute 'continue' on 'IDBCursor': The parameter is " + (c <= 0 ? 'less' : 'greater') + " than or equal to this cursor's position.");
		}
		this._go(1, k);
	}
	continuePrimaryKey(key, pk) {
		opneeds('continuePrimaryKey', 'IDBCursor', 2, arguments.length);
		this._may('continuePrimaryKey');
		if (!(this._source instanceof IDBIndex))
			throw idberr('InvalidAccessError', "Failed to execute 'continuePrimaryKey' on 'IDBCursor': The cursor's source is not an index.");
		if (this._dir !== 'next' && this._dir !== 'prev')
			throw idberr('InvalidAccessError', "Failed to execute 'continuePrimaryKey' on 'IDBCursor': The cursor's direction is not 'next' or 'prev'.");
		this._ready('continuePrimaryKey');
		const k = validkey(key), p = validkey(pk), c = keycmp(k, this._at) || keycmp(p, this._pk);
		if (this._dir === 'next' ? c <= 0 : c >= 0)
			throw idberr('DataError', "Failed to execute 'continuePrimaryKey' on 'IDBCursor': The parameters are not past this cursor's position.");
		this._go(1, k, p);
	}
	_changes(op) {
		mustlive(this._tx, `${op}' on 'IDBCursor`);
		if (this._tx._mode === 'readonly')
			throw idberr('ReadOnlyError', `Failed to execute '${op}' on 'IDBCursor': The record may not be ${op}d inside a read-only transaction.`);
		if (this._source._gone())
			throw idberr('InvalidStateError', `Failed to execute '${op}' on 'IDBCursor': The cursor's source or effective object store has been deleted.`);
		this._ready(op);
		if (this._keysonly)
			throw idberr('InvalidStateError', `Failed to execute '${op}' on 'IDBCursor': The cursor is a key cursor.`);
	}
	update(v) {
		opneeds('update', 'IDBCursor', 1, arguments.length);
		this._changes('update');
		const os = this._store, s = os._s, tx = this._tx, key = this._pk;
		tx._active = false;
		let val;
		try { val = cloned(v, []); } finally { tx._active = true; }
		if (s.path !== null) {
			const x = atpath(val, s.path), k = x === undefined ? null : tokey(x);
			if (k === null || keycmp(k, key) !== 0)
				throw idberr('DataError', "Failed to execute 'update' on 'IDBCursor': The effective object store of this cursor uses in-line keys and evaluating the key path of the value parameter results in a different value than the cursor's effective key.");
		}
		return txask(tx, this, () => { putrec(tx, s, key, val, false); return fromkey(key); });
	}
	delete() {
		this._changes('delete');
		const s = this._store._s, key = this._pk, tx = this._tx;
		return txask(tx, this, () => { delrecs(tx, s, lowest(s.recs, key), lowest(s.recs, key, null, true)); });
	}
}
class IDBCursorWithValue extends IDBCursor {
	get value() { return this._value; }
}

// ---- databases ----

class IDBDatabase extends EventTarget {
	constructor(k, db) {
		if (k !== KEY)
			throw illegal();
		super();
		hidden(this, {_db: db, _version: db.version, _names: new Set(db.stores.keys()), _closed: false, _upgrade: null});
	}
	get name() { return this._db.name; }
	get version() { return this._version; }
	get objectStoreNames() { return namelist(this._names); }
	_up(op) {
		const tx = this._upgrade;
		if (!tx)
			throw idberr('InvalidStateError', `Failed to execute '${op}' on 'IDBDatabase': The database is not running a version change transaction.`);
		mustlive(tx, `${op}' on 'IDBDatabase`);
		return tx;
	}
	createObjectStore(name, o) {
		opneeds('createObjectStore', 'IDBDatabase', 1, arguments.length);
		name = str(name);
		const auto = !!(o && o.autoIncrement), path = o && o.keyPath !== undefined ? pathof(o.keyPath) : null, tx = this._up('createObjectStore'), m = this._db.stores;
		if (path !== null && !goodpath(path))
			throw idberr('SyntaxError', "Failed to execute 'createObjectStore' on 'IDBDatabase': The keyPath option is not a valid key path.");
		if (m.has(name))
			throw idberr('ConstraintError', "Failed to execute 'createObjectStore' on 'IDBDatabase': An object store with the specified name already exists.");
		if (auto && (path === '' || Array.isArray(path)))
			throw idberr('InvalidAccessError', "Failed to execute 'createObjectStore' on 'IDBDatabase': The autoIncrement option was set but the keyPath option was empty or an array.");
		const s = {name, path, auto, next: 1, recs: [], indexes: new Map(), kept: new Set(), gone: false, born: tx}, was = new Set(this._names);
		m.set(name, s);
		this._names.add(name);
		tx._scope.push(s);
		tx._undo.push(() => { m.delete(s.name); s.gone = true; this._names = was; const h = tx._handles.get(s); if (h) h._names = new Set(); });
		return storehandle(tx, s);
	}
	deleteObjectStore(name) {
		opneeds('deleteObjectStore', 'IDBDatabase', 1, arguments.length);
		name = str(name);
		const tx = this._up('deleteObjectStore'), m = this._db.stores, s = m.get(name);
		if (!s)
			throw idberr('NotFoundError', "Failed to execute 'deleteObjectStore' on 'IDBDatabase': The specified object store was not found.");
		const was = new Set(this._names), h = tx._handles.get(s), names = h && h._names;
		m.delete(name);
		s.gone = true;
		this._names.delete(name);
		if (h)
			h._names = new Set();
		tx._undo.push(() => { m.set(s.name, s); s.gone = false; this._names = was; if (h) h._names = names; });
	}
	transaction(names, mode, o) {
		opneeds('transaction', 'IDBDatabase', 1, arguments.length);
		names = isobj(names) && typeof names[Symbol.iterator] === 'function' ? [...new Set([...names].map(str))] : [str(names)];
		mode = mode === undefined ? 'readonly' : str(mode);
		if (!['readonly', 'readwrite', 'versionchange'].includes(mode))
			throw new TypeError(`Failed to execute 'transaction' on 'IDBDatabase': The provided value '${mode}' is not a valid enum value of type IDBTransactionMode.`);
		const dur = o && o.durability !== undefined ? str(o.durability) : 'default';
		if (!['default', 'strict', 'relaxed'].includes(dur))
			throw new TypeError(`Failed to execute 'transaction' on 'IDBDatabase': The provided value '${dur}' is not a valid enum value of type IDBTransactionDurability.`);
		if (this._upgrade)
			throw idberr('InvalidStateError', "Failed to execute 'transaction' on 'IDBDatabase': A version change transaction is running.");
		if (this._closed)
			throw idberr('InvalidStateError', "Failed to execute 'transaction' on 'IDBDatabase': The database connection is closing.");
		const l = names.map((n) => this._db.stores.get(n));
		if (l.some((s) => !s))
			throw idberr('NotFoundError', "Failed to execute 'transaction' on 'IDBDatabase': One of the specified object stores was not found.");
		if (!l.length)
			throw idberr('InvalidAccessError', "Failed to execute 'transaction' on 'IDBDatabase': The storeNames parameter was empty.");
		if (mode === 'versionchange')
			throw new TypeError("Failed to execute 'transaction' on 'IDBDatabase': The mode provided ('versionchange') is not one of 'readonly' or 'readwrite'.");
		const tx = new IDBTransaction(KEY, this, l, mode, dur);
		begin(tx);
		return tx;
	}
	close() { this._closed = true; closing(this); }
}
handlerprops(IDBDatabase.prototype, ['abort', 'close', 'error', 'versionchange']);
// a connection said to be closed is, once its transactions have ended
function closing(c) {
	const db = c._db;
	if (!c._closed || db.txs.some((t) => t._conn === c) || !db.conns.delete(c))
		return;
	if (db.waiting && !db.conns.size) {
		const f = db.waiting;
		db.waiting = null;
		queuetask(f);
	}
}
function dbof(name) {
	let db = IDBS.get(name);
	if (!db)
		IDBS.set(name, db = {name, version: 0, stores: new Map(), conns: new Set(), txs: [], queue: [], busy: false, waiting: null, was: null});
	return db;
}
function inline(db, f) {	// opens and deletes of a name one after another
	db.queue.push(f);
	if (!db.busy)
		nextup(db);
}
function nextup(db) {
	const f = db.queue.shift();
	db.busy = !!f;
	if (f)
		queuetask(f);
	else if (!db.version && !db.conns.size)
		IDBS.delete(db.name);
}
// the other connections told a version is to change; then f, once they have closed
function vacate(db, req, old, now, f) {
	for (const c of [...db.conns])
		if (!c._closed)
			idbtell(c, new IDBVersionChangeEvent('versionchange', {oldVersion: old, newVersion: now}));
	if (!db.conns.size)
		return f();
	db.waiting = f;
	idbtell(req, new IDBVersionChangeEvent('blocked', {oldVersion: old, newVersion: now}));
}
function openerr(req, err) {
	req._done = true;
	req._result = undefined;
	req._error = err;
	idbtell(req, new Event('error', {bubbles: true, cancelable: true}));
}
class IDBFactory {
	constructor(k) { if (k !== KEY) throw illegal(); }
	open(name, version) {
		opneeds('open', 'IDBFactory', 1, arguments.length);
		name = str(name);
		if (version !== undefined) {
			version = enforced(version, Number.MAX_SAFE_INTEGER, "Failed to execute 'open' on 'IDBFactory'");
			if (version === 0)
				throw new TypeError("Failed to execute 'open' on 'IDBFactory': The version provided must not be 0.");
		}
		const req = new IDBOpenDBRequest(KEY, null, null), db = dbof(name);
		inline(db, () => {
			const old = db.version, want = version === undefined ? old || 1 : version;
			if (want < old) {
				openerr(req, idberr('VersionError', `The requested version (${want}) is less than the existing version (${old}).`));
				return nextup(db);
			}
			const ok = (c) => {
				req._done = true;
				req._result = c;
				idbtell(req, new Event('success'));
				nextup(db);
			};
			if (want === old) {
				const c = new IDBDatabase(KEY, db);
				db.conns.add(c);
				return ok(c);
			}
			vacate(db, req, old, want, () => {
				const c = new IDBDatabase(KEY, db), tx = new IDBTransaction(KEY, c, [...db.stores.values()], 'versionchange', 'default');
				db.conns.add(c);
				db.was = old;
				db.version = want;
				c._version = want;
				c._upgrade = tx;
				tx._undo.push(() => { db.version = old; c._version = old; });
				tx._made = true;
				tx._started = true;
				db.txs.push(tx);
				req._done = true;
				req._result = c;
				req._tx = tx;
				tx._after = (done) => {
					db.was = null;
					req._tx = null;
					if (!done || c._closed) {
						c._closed = true;
						closing(c);
						queuetask(() => { openerr(req, idberr('AbortError', done ? 'The connection was closed.' : 'Version change transaction was aborted in upgradeneeded event handler.')); nextup(db); });
						return;
					}
					ok(c);	// (before what complete's listeners asked)
				};
				const threw = idbtell(req, new IDBVersionChangeEvent('upgradeneeded', {oldVersion: old, newVersion: want}));
				tx._active = false;
				if (tx._state !== 'open')
					return;
				if (threw)
					txabort(tx, idberr('AbortError', 'Uncaught exception in event handler.'));
				else
					txgo(tx);
			});
		});
		return req;
	}
	deleteDatabase(name) {
		opneeds('deleteDatabase', 'IDBFactory', 1, arguments.length);
		name = str(name);
		const req = new IDBOpenDBRequest(KEY, null, null), db = dbof(name);
		inline(db, () => {
			const old = db.version;
			vacate(db, req, old, null, () => {
				db.version = 0;
				db.stores = new Map();
				req._done = true;
				req._result = undefined;
				idbtell(req, new IDBVersionChangeEvent('success', {oldVersion: old, newVersion: null}));
				nextup(db);
			});
		});
		return req;
	}
	databases() {
		return new Promise((ok) => queuetask(() => ok([...IDBS.values()].map((d) => ({name: d.name, version: d.was ?? d.version})).filter((d) => d.version))));
	}
	cmp(a, b) {
		opneeds('cmp', 'IDBFactory', 2, arguments.length);
		const x = validkey(a), y = validkey(b);
		return keycmp(x, y);
	}
}
const INDEXEDDB = new IDBFactory(KEY);
defineProperty(G, 'indexedDB', {get: getter('indexedDB', () => INDEXEDDB).get, enumerable: true, configurable: true});
globals({DOMStringList, IDBKeyRange, IDBRequest, IDBOpenDBRequest, IDBVersionChangeEvent, IDBTransaction, IDBRecord, IDBObjectStore, IDBIndex, IDBCursor, IDBCursorWithValue, IDBDatabase, IDBFactory});
for (const [C, lens] of [[IDBKeyRange], [IDBRequest], [IDBOpenDBRequest], [IDBTransaction], [IDBRecord], [IDBObjectStore, {put: 1, add: 1, count: 0, openCursor: 0, openKeyCursor: 0, createIndex: 2, getAll: 0, getAllKeys: 0, getAllRecords: 0}],
    [IDBIndex, {count: 0, openCursor: 0, openKeyCursor: 0, getAll: 0, getAllKeys: 0, getAllRecords: 0}], [IDBCursor, {continue: 0}], [IDBCursorWithValue], [IDBDatabase, {transaction: 1, createObjectStore: 1}], [IDBFactory, {open: 1}]]) {
	strict(C);
	strictops(C, lens, C === IDBFactory ? 'databases' : '');
}
