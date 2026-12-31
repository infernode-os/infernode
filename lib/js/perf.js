// The performance timeline (W3C High Resolution Time, Performance
// Timeline, User Timing, Resource Timing, Navigation Timing, Paint
// Timing): what has been timed, by whom it is watched.  Put into dom.js.

const timeorigin = Date.now() - N.now();
const PERFENTRIES = [];		// all, in the order they were made
const PERFOBSERVERS = new Set();
const PERFLIMITS = {resource: 250};	// how many of a kind are kept
const PERFDROPPED = {};
let navtiming = null, perfids = 0;
// (an entry's type, as entries sort: by when they start, then as they were made)
const perfsorted = (l) => l.map((e, k) => [e, k]).sort(([a, j], [b, k]) => a.startTime - b.startTime || j - k).map(([e]) => e);

class PerformanceEntry {
	constructor(key, f) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_f: f, _id: ++perfids});
	}
	get id() { return perfof(this)._id; }
	get name() { return perfof(this)._f.name; }
	get entryType() { return perfof(this)._f.entryType; }
	get startTime() { return perfof(this)._f.startTime; }
	get duration() { return perfof(this)._f.duration; }
	get navigationId() { perfof(this); return 1; }
	toJSON() {
		const r = {}, f = perfof(this)._f;
		for (const k of ['name', 'entryType', 'startTime', 'duration', ...Object.keys(f)])
			r[k] = f[k];
		return r;
	}
}
const perfof = (o) => { if (!isobj(o) || !(o instanceof PerformanceEntry) || !Object.hasOwn(o, '_f')) throw nobrand(); return o; };
function perfgetters(C, ks) {
	for (const k of ks)
		defineProperty(C.prototype, k, getter(k, function () { return perfof(this)._f[k]; }));
}
const perfkey = (C, args) => { ctorneeds(C, 1, args.length); };

const perfdict = (v, what) => { if (v !== undefined && v !== null && !isobj(v)) throw new TypeError(`The provided value is not of type '${what}'.`); return v ?? {}; };
const perftime = (v, k) => { v = +v; if (!Number.isFinite(v)) throw new TypeError(`Failed to read the '${k}' property: The provided double value is non-finite.`); return v; };
class PerformanceMark extends PerformanceEntry {
	constructor(name, opts = undefined, op = "Failed to construct 'PerformanceMark'") {
		perfkey('PerformanceMark', arguments);
		name = str(name);
		const o = perfdict(opts, 'PerformanceMarkOptions'), detail = o.detail, at = o.startTime;
		const t = at === undefined ? N.now() : perftime(at, 'startTime');
		if (!INWORKER && TIMINGNAMES.includes(name))
			throw domerr('SyntaxError', `${op}: '${name}' is part of the PerformanceTiming interface, and cannot be used as a mark name.`);
		if (t < 0)
			throw new TypeError(`${op}: '${name}' cannot have a negative start time.`);
		super(KEY, {name, entryType: 'mark', startTime: t, duration: 0, detail: detail === undefined || detail === null ? null : structuredClone(detail)});
	}
}
perfgetters(PerformanceMark, ['detail']);
class PerformanceMeasure extends PerformanceEntry {}
perfgetters(PerformanceMeasure, ['detail']);

const RESOURCEFIELDS = ['initiatorType', 'deliveryType', 'nextHopProtocol', 'workerStart', 'redirectStart', 'redirectEnd', 'fetchStart', 'domainLookupStart', 'domainLookupEnd',
	'connectStart', 'connectEnd', 'secureConnectionStart', 'requestStart', 'finalResponseHeadersStart', 'firstInterimResponseStart', 'responseStart', 'responseEnd', 'transferSize',
	'encodedBodySize', 'decodedBodySize', 'responseStatus', 'renderBlockingStatus', 'contentType', 'contentEncoding', 'serverTiming'];
// What a script's fetches took (Resource Timing), as far as is known
// here: when each was asked for and had come.  Another origin's says no
// more unless it is sent for this one's page to time.
class PerformanceResourceTiming extends PerformanceEntry {}
perfgetters(PerformanceResourceTiming, RESOURCEFIELDS);
class PerformanceServerTiming {
	constructor(key, f) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_f: f});
	}
	get name() { return this._f.name; }
	get duration() { return this._f.duration; }
	get description() { return this._f.description; }
	toJSON() { return {name: this.name, duration: this.duration, description: this.description}; }
}
const NAVFIELDS = ['unloadEventStart', 'unloadEventEnd', 'domInteractive', 'domContentLoadedEventStart', 'domContentLoadedEventEnd', 'domComplete', 'loadEventStart', 'loadEventEnd',
	'type', 'redirectCount', 'activationStart', 'criticalCHRestart', 'notRestoredReasons'];
class PerformanceNavigationTiming extends PerformanceResourceTiming {}
perfgetters(PerformanceNavigationTiming, NAVFIELDS);
// When the page was first drawn with something in it (Paint Timing): once
// it has loaded, as far as its scripts are told, for the browser shows it
// before they begin
class PerformancePaintTiming extends PerformanceEntry {}
perfgetters(PerformancePaintTiming, ['paintTime', 'presentationTime']);

// (a page here is seen from its beginning)
class VisibilityStateEntry extends PerformanceEntry {}
perfgetters(VisibilityStateEntry, ['name', 'entryType', 'startTime', 'duration']);
for (const C of [PerformanceResourceTiming, PerformancePaintTiming, VisibilityStateEntry])	// (each has its own)
	shownin(C.prototype, {toJSON() { return PerformanceEntry.prototype.toJSON.call(this); }});
globals({VisibilityStateEntry});

let painted = false;
function firstpaint() {
	const b = document.body;
	if (painted || !b || !(b.scrollHeight > 0) || !(N.computed(idof(b), '\0innertext') || N.descendants(idof(b), 'name', 'img').length || N.descendants(idof(b), 'name', 'svg').length || N.descendants(idof(b), 'name', 'canvas').length))
		return;
	painted = true;
	const t = N.now();
	for (const name of ['first-paint', 'first-contentful-paint'])
		perfentry(new PerformancePaintTiming(KEY, {name, entryType: 'paint', startTime: t, duration: 0, paintTime: t, presentationTime: t}));
}

// the Server-Timing header's
function servertimings(s) {
	const l = [];
	for (const one of s ? headersplit(s) : []) {
		const m = /^([!#$%&'*+\-.^_`|~\w]+)\s*(.*)$/.exec(one);
		if (!m)
			continue;
		const f = {name: m[1], duration: 0, description: ''}, seen = new Set();
		for (const p of m[2].matchAll(/;\s*([!#$%&'*+\-.^_`|~\w]+)\s*(?:=\s*(?:"((?:[^"\\]|\\.)*)"?|([^\s;"]*)))?/g)) {
			const k = lowascii(p[1]), v = p[2] !== undefined ? p[2].replace(/\\(.)/g, '$1') : p[3] ?? '';
			if (seen.has(k))
				continue;
			seen.add(k);
			if (k === 'dur')
				f.duration = parseFloat(v) || 0;
			else if (k === 'desc')
				f.description = v;
		}
		l.push(new PerformanceServerTiming(KEY, f));
	}
	return Object.freeze(l);
}
function fetchtimed(url, kind, t0, status, at, header, body) {
	const t1 = N.now(), h = parseheaders(header || ''), tao = (h._get('timing-allow-origin') || '').split(',').map((s) => s.trim());
	const own = pageorigin(), of = (u) => { const p = parseurl(u, pageurl); return p ? origin(p) : 'null'; };
	const open = of(url) === own && (!at || of(at) === own) || tao.includes('*') || tao.includes(own);
	const n = open && body !== undefined && body !== null ? typeof body === 'number' ? body : bodysize(body) : 0, t = open ? t0 : 0;
	perfentry(new PerformanceResourceTiming(KEY, {name: url.replace(/#.*/, ''), entryType: 'resource', startTime: t0, duration: t1 - t0, initiatorType: kind, deliveryType: '',
		nextHopProtocol: open ? 'http/1.1' : '', workerStart: 0, redirectStart: 0, redirectEnd: 0, fetchStart: t0,
		domainLookupStart: t, domainLookupEnd: t, connectStart: t, connectEnd: t,
		secureConnectionStart: open && url.startsWith('https:') ? t : 0, requestStart: t, finalResponseHeadersStart: open ? t1 : 0, firstInterimResponseStart: 0,
		responseStart: open ? t1 : 0, responseEnd: t1,
		transferSize: open && status ? n + 300 : 0, encodedBodySize: n, decodedBodySize: n, responseStatus: open ? status || 0 : 0, renderBlockingStatus: 'non-blocking',
		contentType: open ? (mimeofheader(h._get('content-type')) || {type: ''}).type : '', contentEncoding: open ? lowascii(h._get('content-encoding') || '') : '',
		serverTiming: open ? servertimings(h._get('server-timing')) : Object.freeze([])}));
}

// ---- those who watch ----

let perftold = false;
function perfentry(e) {	// one more: told of, and kept
	const t = e.entryType;
	for (const o of PERFOBSERVERS)
		if (o._types.has(t))
			(o._buffer.push(e), perftell());
	if (PERFLIMITS[t] !== undefined && PERFENTRIES.reduce((n, x) => n + (x.entryType === t ? 1 : 0), 0) >= PERFLIMITS[t]) {
		PERFDROPPED[t] = (PERFDROPPED[t] || 0) + 1;
		if (t === 'resource' && PERFDROPPED[t] === 1)
			queuetask(() => fire(performance, 'resourcetimingbufferfull', {}));
	} else
		PERFENTRIES.push(e);
	return e;
}
function perftell() {
	if (perftold)
		return;
	perftold = true;
	queuetask(() => {
		perftold = false;
		for (const o of [...PERFOBSERVERS]) {
			const l = o._buffer.splice(0), opts = {};
			if (!l.length)
				continue;
			if (o._first) {
				o._first = false;
				opts.droppedEntriesCount = [...o._types].reduce((n, t) => n + (PERFDROPPED[t] || 0), 0);
			}
			try { Reflect.apply(o._callback, o, [new PerformanceObserverEntryList(KEY, l), o, opts]); } catch (x) { report(x); }
		}
	});
}
const perfbyname = (l, name, type) => l.filter((e) => e.name === str(name) && (type === undefined || e.entryType === str(type)));
class PerformanceObserverEntryList {
	constructor(key, l) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_l: perfsorted(l)});
	}
	getEntries() { return this._l.slice(); }
	getEntriesByType(type) { opneeds('getEntriesByType', 'PerformanceObserverEntryList', 1, arguments.length); return this._l.filter((e) => e.entryType === str(type)); }
	getEntriesByName(name, type = undefined) { opneeds('getEntriesByName', 'PerformanceObserverEntryList', 1, arguments.length); return perfbyname(this._l, name, type); }
}
const SUPPORTEDTIMINGS = Object.freeze(INWORKER ? ['mark', 'measure', 'resource'] : ['mark', 'measure', 'navigation', 'paint', 'resource', 'visibility-state']);
class PerformanceObserver {
	constructor(callback) {
		ctorneeds('PerformanceObserver', 1, arguments.length);
		if (typeof callback !== 'function')
			throw notof("construct 'PerformanceObserver'", 1, 'Function');
		hidden(this, {_callback: callback, _types: new Set(), _buffer: [], _how: '', _first: true});
	}
	observe(options = undefined) {
		strictly(this, PerformanceObserver);
		const o = perfdict(options, 'PerformanceObserverInit'), buffered = !!o.buffered, many = o.entryTypes, one = o.type, op = "Failed to execute 'observe' on 'PerformanceObserver': ";
		if (many === undefined && one === undefined)
			throw new TypeError(op + "An observe() call must include either entryTypes or type arguments.");
		if (many !== undefined && (!isobj(many) || typeof many[Symbol.iterator] !== 'function'))
			throw new TypeError(op + "Failed to read the 'entryTypes' property from 'PerformanceObserverInit': The object must have a callable @@iterator property.");
		const l = many === undefined ? [str(one)] : Array.from(many, str);
		if (many !== undefined && (one !== undefined || o.buffered !== undefined))
			throw new TypeError(op + "An observe() call must not include both entryTypes and type arguments.");
		const how = many === undefined ? 'type' : 'entryTypes';
		if (this._how && this._how !== how)
			throw domerr('InvalidModificationError', op + `This PerformanceObserver has performed observe({${this._how}:...}, therefore it cannot perform observe({${how}:...})`);
		this._how = how;
		const known = l.filter((t) => SUPPORTEDTIMINGS.includes(t));
		if (!known.length) {
			N.log("warning: the entry type(s) '" + l.join("', '") + "' do not exist or are not supported.");
			return;
		}
		if (how === 'entryTypes')
			this._types = new Set(known);
		else
			this._types.add(known[0]);
		PERFOBSERVERS.add(this);
		if (buffered) {
			const es = perfall().filter((e) => e.entryType === known[0]);
			if (es.length) {
				this._buffer.push(...es);
				perftell();
			}
		}
	}
	disconnect() {
		strictly(this, PerformanceObserver);
		PERFOBSERVERS.delete(this);
		this._buffer = [];
		this._types = new Set();
		this._how = '';
	}
	takeRecords() { strictly(this, PerformanceObserver); return this._buffer.splice(0); }
	static get supportedEntryTypes() { return SUPPORTEDTIMINGS; }
}
const perfall = () => navtiming ? [navtiming, ...PERFENTRIES] : PERFENTRIES;

// ---- performance ----

const TIMINGNAMES = ['navigationStart', 'unloadEventStart', 'unloadEventEnd', 'redirectStart', 'redirectEnd', 'fetchStart', 'domainLookupStart', 'domainLookupEnd', 'connectStart',
	'connectEnd', 'secureConnectionStart', 'requestStart', 'responseStart', 'responseEnd', 'domLoading', 'domInteractive', 'domContentLoadedEventStart',
	'domContentLoadedEventEnd', 'domComplete', 'loadEventStart', 'loadEventEnd'];
class PerformanceTiming {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_t: {}});
	}
	toJSON() { const r = {}; for (const k of TIMINGNAMES) r[k] = this[k]; return r; }
}
for (const k of TIMINGNAMES)
	defineProperty(PerformanceTiming.prototype, k, getter(k, function () { return this._t[k] || 0; }));
class PerformanceNavigation {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get type() { return 0; }
	get redirectCount() { return 0; }
	toJSON() { return {type: this.type, redirectCount: this.redirectCount}; }
}
for (const [k, v] of [['TYPE_NAVIGATE', 0], ['TYPE_RELOAD', 1], ['TYPE_BACK_FORWARD', 2], ['TYPE_RESERVED', 255]])
	for (const o of [PerformanceNavigation, PerformanceNavigation.prototype])
		defineProperty(o, k, {value: v, enumerable: true});
class EventCounts {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_m: new Map()});
	}
	get size() { return this._m.size; }
	get(k) { return this._m.get(str(k)); }
	has(k) { return this._m.has(str(k)); }
	forEach(f, self = undefined) { for (const [k, v] of this._m) Reflect.apply(f, self, [v, k, this]); }
	entries() { return this._m.entries(); }
	keys() { return this._m.keys(); }
	values() { return this._m.values(); }
	[Symbol.iterator]() { return this._m.entries(); }
}
class Performance extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_timing: INWORKER ? null : new PerformanceTiming(KEY), _nav: INWORKER ? null : new PerformanceNavigation(KEY), _counts: INWORKER ? null : new EventCounts(KEY)});
	}
	now() { if (this !== performance) strictly(this, Performance); return N.now(); }
	get timeOrigin() { strictly(this, Performance); return timeorigin; }
	get timing() { strictly(this, Performance); return this._timing; }
	get navigation() { strictly(this, Performance); return this._nav; }
	get eventCounts() { strictly(this, Performance); return this._counts; }
	get interactionCount() { strictly(this, Performance); return 0; }
	getEntries() { strictly(this, Performance); return perfsorted(perfall()); }
	getEntriesByType(type) { strictly(this, Performance); opneeds('getEntriesByType', 'Performance', 1, arguments.length); type = str(type); return perfsorted(perfall().filter((e) => e.entryType === type)); }
	getEntriesByName(name, type = undefined) { strictly(this, Performance); opneeds('getEntriesByName', 'Performance', 1, arguments.length); return perfsorted(perfbyname(perfall(), name, type)); }
	mark(name, options = undefined) {
		strictly(this, Performance);
		opneeds('mark', 'Performance', 1, arguments.length);
		return perfentry(new PerformanceMark(name, options, "Failed to execute 'mark' on 'Performance'"));
	}
	measure(name, startOrOptions = undefined, endMark = undefined) {
		strictly(this, Performance);
		opneeds('measure', 'Performance', 1, arguments.length);
		name = str(name);
		const op = "Failed to execute 'measure' on 'Performance': ";
		const at = (m) => {
			if (typeof m === 'number' || typeof m === 'object' && m !== null && !(m instanceof String)) {
				const t = perftime(m, 'mark');
				if (t < 0)
					throw new TypeError(op + `'${name}' cannot have a negative time stamp.`);
				return t;
			}
			m = str(m);
			for (let k = PERFENTRIES.length - 1; k >= 0; k--)
				if (PERFENTRIES[k].entryType === 'mark' && PERFENTRIES[k].name === m)
					return PERFENTRIES[k].startTime;
			if (!INWORKER && TIMINGNAMES.includes(m)) {	// (the names of PerformanceTiming's attributes are marks too)
				const pt = performance.timing;
				if (m === 'navigationStart')
					return 0;
				if (pt[m] === 0)
					throw domerr('InvalidAccessError', op + `'${m}' is empty: either the event hasn't happened yet, or it would provide cross-origin timing information.`);
				return pt[m] - pt.navigationStart;
			}
			throw domerr('SyntaxError', op + `The mark '${m}' does not exist.`);
		};
		const o = isobj(startOrOptions) ? startOrOptions : null;
		let s, t, detail = null;
		const given = o && {detail: o.detail, duration: o.duration, end: o.end, start: o.start};
		if (given && (given.detail !== undefined || given.duration !== undefined || given.end !== undefined || given.start !== undefined)) {
			if (endMark !== undefined)
				throw new TypeError(op + 'If a non-empty PerformanceMeasureOptions object was passed, |end_mark| must not be passed.');
			if (given.start === undefined && given.end === undefined)
				throw new TypeError(op + "If a non-empty PerformanceMeasureOptions object was passed, at least one of its 'start' or 'end' properties must be present.");
			if (given.start !== undefined && given.end !== undefined && given.duration !== undefined)
				throw new TypeError(op + "If a non-empty PerformanceMeasureOptions object was passed, it must not have all of its 'start', 'duration', and 'end' properties defined");
			const long = given.duration === undefined ? undefined : perftime(given.duration, 'duration');
			t = given.end !== undefined ? at(given.end) : given.start !== undefined && long !== undefined ? at(given.start) + long : N.now();
			s = given.start !== undefined ? at(given.start) : long !== undefined ? t - long : 0;
			detail = given.detail === undefined || given.detail === null ? null : structuredClone(given.detail);
		} else {
			t = endMark === undefined ? N.now() : at(str(endMark));
			s = startOrOptions === undefined || o || startOrOptions === null ? 0 : at(str(startOrOptions));
		}
		return perfentry(new PerformanceMeasure(KEY, {name, entryType: 'measure', startTime: s, duration: t - s, detail}));
	}
	clearResourceTimings() { strictly(this, Performance); remove(PERFENTRIES, (e) => e.entryType === 'resource'); PERFDROPPED.resource = 0; }
	setResourceTimingBufferSize(n) { strictly(this, Performance); opneeds('setResourceTimingBufferSize', 'Performance', 1, arguments.length); PERFLIMITS.resource = n >>> 0; }
	clearMarks(name = undefined) { strictly(this, Performance); remove(PERFENTRIES, (e) => e.entryType === 'mark' && (name === undefined || e.name === str(name))); }
	clearMeasures(name = undefined) { strictly(this, Performance); remove(PERFENTRIES, (e) => e.entryType === 'measure' && (name === undefined || e.name === str(name))); }
	toJSON() {
		strictly(this, Performance);
		return INWORKER ? {timeOrigin: timeorigin} : {timeOrigin: timeorigin, timing: this.timing.toJSON(), navigation: this.navigation.toJSON()};
	}
}
handlerprops(Performance.prototype, ['resourcetimingbufferfull']);
if (INWORKER)
	for (const k of ['timing', 'navigation', 'eventCounts', 'interactionCount'])
		delete Performance.prototype[k];
let performance = new Performance(KEY);

function remove(a, f) {
	for (let k = a.length - 1; k >= 0; k--)
		if (f(a[k]))
			a.splice(k, 1);
}

// (as the page begins; what comes after is 0 until it happens)
function timed(...names) {
	const t = N.now();
	for (const k of names) {
		if (navtiming && k in navtiming)
			navtiming._f[k] = t;
		performance.timing._t[k] = Math.round(timeorigin + t);
		if (navtiming && k === 'loadEventEnd')
			navtiming._f.duration = t;
	}
}
function navigationtiming() {
	const t = N.now(), f = {name: pageurl, entryType: 'navigation', startTime: 0, duration: 0};
	for (const k of RESOURCEFIELDS.concat(NAVFIELDS))
		f[k] = 0;
	Object.assign(f, {initiatorType: 'navigation', nextHopProtocol: /^http/.test(pageurl) ? 'http/1.1' : '', deliveryType: '', renderBlockingStatus: 'non-blocking', contentType: 'text/html', contentEncoding: '',
		responseStatus: 200, serverTiming: Object.freeze([]), type: 'navigate', notRestoredReasons: null});
	navtiming = new PerformanceNavigationTiming(KEY, f);
	for (const k of TIMINGNAMES)
		performance.timing._t[k] = /^(unload|redirect|secureConnectionStart|dom(Int|Cont|Comp)|load)/.test(k) ? 0 : Math.round(timeorigin + (k === 'domLoading' ? t : 0));
}

// ---- when there is nothing else to do (requestIdleCallback) ----

class IdleDeadline {
	constructor(key, late, end) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_late: late, _end: end});
	}
	get didTimeout() { strictly(this, IdleDeadline); return this._late; }
	timeRemaining() { strictly(this, IdleDeadline); return Math.max(0, this._end - N.now()); }
}
const IDLERS = new Map();	// by number: {f, by}: by when it is to be called however busy
let nidlers = 0, idling = false;
function requestIdleCallback(callback, options = undefined) {
	opneeds('requestIdleCallback', 'Window', 1, arguments.length);
	if (typeof callback !== 'function')
		throw notof("execute 'requestIdleCallback' on 'Window'", 1, 'Function');
	const ms = perfdict(options, 'IdleRequestOptions').timeout, id = ++nidlers, wait = ms === undefined ? 0 : ms >>> 0;
	IDLERS.set(id, callback);
	if (wait > 0)
		settimer(() => idlecall(id, true), wait, [], false);
	idle();
	return id;
}
function cancelIdleCallback(id) { opneeds('cancelIdleCallback', 'Window', 1, arguments.length); IDLERS.delete(id >>> 0); }
const idlecall = (id, late, end = N.now()) => {
	const f = IDLERS.get(id);
	if (!f)
		return;
	IDLERS.delete(id);
	try { Reflect.apply(f, undefined, [new IdleDeadline(KEY, late, end)]); } catch (x) { report(x); }
};
function idle() {
	if (idling)
		return;
	idling = true;
	const t0 = N.now();
	settimer(() => {
		idling = false;
		if (N.now() - t0 > 40 && IDLERS.size) {	// (it was busy: again, later)
			idle();
			return;
		}
		const end = N.now() + (rafs.length ? 12 : 49), l = [...IDLERS.keys()];
		for (const id of l) {
			if (N.now() >= end)
				break;
			idlecall(id, false, end);
		}
		if (IDLERS.size)
			idle();
	}, 1, [], false);
}
