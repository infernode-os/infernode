// dom.js - a web page's DOM and window, over the natives of jsdom.b.
//
// The engine runs this when it makes a page's realm: it is a function
// given N, the natives, which name nodes by their index in the host's
// document; it fills the global object with the window's interfaces
// and returns the hooks the event loop calls (see jsdom.b).
//
// What is not here is not supported.  Known gaps: shadow DOM content is
// not shown; sessionStorage lasts as long as the page (localStorage and
// cookies persist, in the store and the web jar the host grants); layout
// queries are the host's boxes, not the CSSOM's; no media, shared
// workers or service workers.

(function (N) {
'use strict';

const G = globalThis;
const INWORKER = N.inworker;	// this realm is a worker's (worker.js)
const ENGINEGLOBALS = new Set(Reflect.ownKeys(G));	// the engine's own, and Intl's
const KEY = Symbol('internal');
const defineProperty = Object.defineProperty;
const W = [];			// wrappers by node index
const ELEMENT = 3, TEXT = 4, COMMENT = 5, DOCUMENT = 1, DOCTYPE = 2;
const HTMLNS = 'http://www.w3.org/1999/xhtml', SVGNS = 'http://www.w3.org/2000/svg',
	MATHNS = 'http://www.w3.org/1998/Math/MathML';
const NSURIS = [HTMLNS, SVGNS, MATHNS];
const OTHERNS = new Map();	// an element in another namespace: its name
const XMLNSATTR = '\u0000xmlns';	// what the XML parser keeps of one's: 'ns ' and its name (html.b)
const PREFIXES = new Map();	// an element with a prefix: it
const DOCTYPEIDS = new Map();	// a doctype: [its public id, its system id]

function hidden(o, props) {
	for (const k of Reflect.ownKeys(props))
		defineProperty(o, k, {value: props[k], writable: true, configurable: true, enumerable: false});
}

function globals(props) {
	hidden(G, props);
}

function str(v) {
	return String(v);
}

// ASCII case alone (HTML's), whatever else is in s.  Asked for the same
// few names over and over (tags, attributes, events), so the answers
// are kept: making the regular expression and its replacements at each
// call was a fifth of a realm's start.
const LOWERED = new Map(), UPPERED = new Map();

function lower(s) {
	let r = LOWERED.get(s);
	if (r === undefined) {
		r = s.replace(/[A-Z]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 32));
		if (r.length <= 40 && LOWERED.size < 2048)
			LOWERED.set(s, r);
	}
	return r;
}

function upper(s) {
	let r = UPPERED.get(s);
	if (r === undefined) {
		r = s.replace(/[a-z]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 32));
		if (r.length <= 40 && UPPERED.size < 2048)
			UPPERED.set(s, r);
	}
	return r;
}

function camel(s) {
	return s.replace(/-([a-z])/g, (m, c) => upper(c));
}

function kebab(s) {
	if (s === 'cssFloat')
		return 'float';
	const k = s.replace(/[A-Z]/g, (c) => '-' + lower(c));
	return /^(webkit|moz|ms)-/.test(k) ? '-' + k : k;
}

// ---- DOMException ----

const EXCODES = {IndexSizeError: 1, HierarchyRequestError: 3, WrongDocumentError: 4,
	InvalidCharacterError: 5, NoModificationAllowedError: 7, NotFoundError: 8,
	NotSupportedError: 9, InvalidStateError: 11, SyntaxError: 12, InvalidModificationError: 13,
	NamespaceError: 14, InvalidAccessError: 15, TypeMismatchError: 17, SecurityError: 18,
	NetworkError: 19, AbortError: 20, URLMismatchError: 21, QuotaExceededError: 22,
	TimeoutError: 23, InvalidNodeTypeError: 24, DataCloneError: 25};

class DOMException extends Error {
	constructor(message = '', name = 'Error') {
		super(str(message));
		defineProperty(this, 'name', {value: str(name), writable: true, configurable: true});
	}
	get code() {
		return EXCODES[this.name] || 0;
	}
}

function domerr(name, message) {
	return new DOMException(message, name);
}

// ---- events ----

const CANCELED = Symbol('canceled'), STOP = Symbol('stop'), STOPNOW = Symbol('stopnow'),
	DISPATCHING = Symbol('dispatching'), PASSIVE = Symbol('passive');

class Event {
	constructor(type, init = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'Event': 1 argument required");
		hidden(this, {[CANCELED]: false, [STOP]: false, [STOPNOW]: false, [DISPATCHING]: false, [PASSIVE]: false});
		defineProperty(this, 'isTrusted', {value: false, enumerable: true, configurable: true});
		hidden(this, {_type: str(type), _bubbles: !!init.bubbles, _cancelable: !!init.cancelable,
			_composed: !!init.composed, _target: null, _current: null, _phase: 0, _time: N.now(), _path: null});
	}
	get type() { return this._type; }
	get bubbles() { return this._bubbles; }
	get cancelable() { return this._cancelable; }
	get composed() { return this._composed; }
	get target() { return this._target; }
	get srcElement() { return this._target; }
	get currentTarget() { return this._current; }
	get eventPhase() { return this._phase; }
	get timeStamp() { return this._time; }
	get defaultPrevented() { return this[CANCELED]; }
	get returnValue() { return !this[CANCELED]; }
	set returnValue(v) { if (!v) this.preventDefault(); }
	get cancelBubble() { return this[STOP]; }
	set cancelBubble(v) { if (v) this[STOP] = true; }
	preventDefault() {
		if (this._cancelable && !this[PASSIVE])
			this[CANCELED] = true;
	}
	stopPropagation() { this[STOP] = true; }
	stopImmediatePropagation() { this[STOP] = true; this[STOPNOW] = true; }
	composedPath() {
		return this._path ? this._path.slice() : [];
	}
	initEvent(type, bubbles = false, cancelable = false) {
		if (this[DISPATCHING])
			return;
		this._type = str(type);
		this._bubbles = !!bubbles;
		this._cancelable = !!cancelable;
		this[CANCELED] = false;
	}
}
hidden(Event, {NONE: 0, CAPTURING_PHASE: 1, AT_TARGET: 2, BUBBLING_PHASE: 3});
hidden(Event.prototype, {NONE: 0, CAPTURING_PHASE: 1, AT_TARGET: 2, BUBBLING_PHASE: 3});

function evclass(name, parent, fields) {
	const C = class extends parent {
		constructor(type, init = {}) {
			super(type, init);
			for (const k in fields) {
				const v = init[k] !== undefined ? init[k] : fields[k];
				defineProperty(this, k, {value: v, enumerable: true, configurable: true});
			}
		}
	};
	defineProperty(C, 'name', {value: name});
	return C;
}

const UIEvent = evclass('UIEvent', Event, {view: null, detail: 0});
const MOUSE = {screenX: 0, screenY: 0, clientX: 0, clientY: 0, pageX: 0, pageY: 0, offsetX: 0, offsetY: 0,
	x: 0, y: 0, ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, button: 0, buttons: 0,
	relatedTarget: null, movementX: 0, movementY: 0};
const MouseEvent = evclass('MouseEvent', UIEvent, MOUSE);
hidden(MouseEvent.prototype, {getModifierState() { return false; }});
const PointerEvent = evclass('PointerEvent', MouseEvent, {pointerId: 1, width: 1, height: 1, pressure: 0,
	tiltX: 0, tiltY: 0, pointerType: 'mouse', isPrimary: true});
const WheelEvent = evclass('WheelEvent', MouseEvent, {deltaX: 0, deltaY: 0, deltaZ: 0, deltaMode: 0});
const KeyboardEvent = evclass('KeyboardEvent', UIEvent, {key: '', code: '', location: 0, ctrlKey: false,
	shiftKey: false, altKey: false, metaKey: false, repeat: false, isComposing: false, charCode: 0,
	keyCode: 0, which: 0});
hidden(KeyboardEvent.prototype, {getModifierState() { return false; }});
const FocusEvent = evclass('FocusEvent', UIEvent, {relatedTarget: null});
const InputEvent = evclass('InputEvent', UIEvent, {data: null, inputType: '', isComposing: false});
const CompositionEvent = evclass('CompositionEvent', UIEvent, {data: ''});
const TouchEvent = evclass('TouchEvent', UIEvent, {touches: [], targetTouches: [], changedTouches: []});
const CustomEvent = evclass('CustomEvent', Event, {detail: null});
hidden(CustomEvent.prototype, {initCustomEvent(type, b, c, d) { this.initEvent(type, b, c); defineProperty(this, 'detail', {value: d}); }});
const ErrorEvent = evclass('ErrorEvent', Event, {message: '', filename: '', lineno: 0, colno: 0, error: undefined});
const MessageEvent = evclass('MessageEvent', Event, {data: null, origin: '', lastEventId: '', source: null, ports: []});
const PageTransitionEvent = evclass('PageTransitionEvent', Event, {persisted: false});
const PopStateEvent = evclass('PopStateEvent', Event, {state: null});
const HashChangeEvent = evclass('HashChangeEvent', Event, {oldURL: '', newURL: ''});
const ProgressEvent = evclass('ProgressEvent', Event, {lengthComputable: false, loaded: 0, total: 0});
const SubmitEvent = evclass('SubmitEvent', Event, {submitter: null});
const AnimationEvent = evclass('AnimationEvent', Event, {animationName: '', elapsedTime: 0, pseudoElement: ''});
const TransitionEvent = evclass('TransitionEvent', Event, {propertyName: '', elapsedTime: 0, pseudoElement: ''});
const StorageEvent = evclass('StorageEvent', Event, {key: null, oldValue: null, newValue: null, url: '', storageArea: null});
const PromiseRejectionEvent = evclass('PromiseRejectionEvent', Event, {promise: null, reason: undefined});
const BeforeUnloadEvent = evclass('BeforeUnloadEvent', Event, {});
const SecurityPolicyViolationEvent = evclass('SecurityPolicyViolationEvent', Event, {});

function trusted(ev) {
	defineProperty(ev, 'isTrusted', {value: true, enumerable: true});
	return ev;
}

// a key for each callback, captured or not: a list of listeners knows
// whether it has one with a Set, not a walk
const CAPKEYS = new WeakMap(), BUBKEYS = new WeakMap();

// listeners: target -> Map(type -> [{callback, capture, once, passive}])
const LISTENERS = new WeakMap();
// handler properties (onclick ...): target -> Map(type -> function)
const HANDLERS = new WeakMap();

function listenopts(o) {
	if (typeof o === 'boolean' || o === undefined || o === null)
		return {capture: !!o, once: false, passive: false, signal: null};
	return {capture: !!o.capture, once: !!o.once, passive: !!o.passive, signal: o.signal || null};
}

class EventTarget {
	constructor() {
	}
	addEventListener(type, callback, options) {
		if (callback === null || callback === undefined)
			return;
		const o = listenopts(options);
		if (o.signal && o.signal.aborted)
			return;
		const t = this === undefined || this === null ? G : this;
		let m = LISTENERS.get(t);
		if (!m)
			LISTENERS.set(t, m = new Map());
		type = str(type);
		let l = m.get(type);
		if (!l) {
			m.set(type, l = []);
			hidden(l, {_has: new Set()});	// callbacks by capture: [false-set, true-set] as one Set of pairs' keys
		}
		const key = o.capture ? CAPKEYS : BUBKEYS;
		let ks = key.get(callback);
		if (ks === undefined)
			key.set(callback, ks = {});
		if (l._has.has(ks))
			return;
		l._has.add(ks);
		const ent = {callback, capture: o.capture, once: o.once, passive: o.passive, removed: false, key: ks};
		l.push(ent);
		if (type === 'paint' && t instanceof HTMLCanvasElement)
			cwatch(t);
		if (o.signal)
			o.signal.addEventListener('abort', () => t.removeEventListener(type, callback, o.capture));
	}
	removeEventListener(type, callback, options) {
		const t = this === undefined || this === null ? G : this;
		const m = LISTENERS.get(t);
		if (!m)
			return;
		const capture = listenopts(options).capture;
		const l = m.get(str(type));
		if (!l)
			return;
		const ks = (capture ? CAPKEYS : BUBKEYS).get(callback);
		if (ks === undefined || !l._has.has(ks))
			return;
		l._has.delete(ks);
		for (let i = 0; i < l.length; i++)
			if (l[i].key === ks) {
				l[i].removed = true;
				l.splice(i, 1);
				return;
			}
	}
	dispatchEvent(ev) {
		if (!(ev instanceof Event))
			throw new TypeError("Failed to execute 'dispatchEvent': parameter 1 is not of type 'Event'");
		if (ev[DISPATCHING])
			throw domerr('InvalidStateError', 'the event is already being dispatched');
		return dispatch(this === undefined || this === null ? G : this, ev);
	}
}

let currentEvent;

// The event's path (DOM §2.9): up the parents, but a node a slot has
// takes that slot's place in its host's shadow tree, and a shadow root
// is followed by its host unless the event is not composed and began in
// that tree.
function eventpath(target, ev) {
	const path = [target];
	if (isnode(target)) {
		const top = treeroot(idof(target));
		for (let n = target; ;) {
			const p = eventparent(n, ev, top);
			if (!p)
				break;
			path.push(p);
			n = p;
		}
		// (a document's parent is null for an event of type "load":
		// a picture's or a script's load is not the window's)
		if (path[path.length - 1] === document && ev._type !== 'load')
			path.push(G);
	}
	return path;
}

function eventparent(n, ev, top) {
	if (n instanceof ShadowRoot)
		return !ev._composed && idof(n) === top ? null : n._host;
	const i = idof(n);
	const p = N.parent(i);
	if (!p)
		return null;
	const ph = W[p];
	if (ph && ph._shadowroot) {
		const slot = assignedslot(i, ph._shadowroot);
		if (slot)
			return slot;
	}
	return wrap(p);
}

// the root of node i's tree: the document, a shadow root, or another fragment
function treeroot(i) {
	while (N.parent(i))
		i = N.parent(i);
	return i;
}

// the slot in shadow root sr that node i (a child of sr's host) is
// assigned to: the first slot with the name its slot attribute gives
function assignedslot(i, sr) {
	const k = N.kind(i);
	if (k !== ELEMENT && k !== TEXT)
		return null;
	const name = k === ELEMENT ? (N.attr(i, 'slot') || '') : '';
	for (const s of N.descendants(idof(sr), 'name', 'slot'))
		if ((N.attr(s, 'name') || '') === name)
			return wrap(s);
	return null;
}

// the nodes slot s (a node index) is assigned (DOM §4.2.2.3): its host's
// children that name it, if it is the first slot of that name in its tree;
// flatten: slots among them replaced by theirs, and with none, s's own
// children so
function slotted(s, flatten) {
	const sr = W[treeroot(s)];
	let r = [];
	if (sr instanceof ShadowRoot) {
		const name = N.attr(s, 'name') || '';
		let first = 0;
		for (const x of N.descendants(idof(sr), 'name', 'slot'))
			if ((N.attr(x, 'name') || '') === name) {
				first = x;
				break;
			}
		if (first === s)
			for (const c of N.children(idof(sr._host), false)) {
				const k = N.kind(c);
				if (k === ELEMENT ? (N.attr(c, 'slot') || '') === name : k === TEXT && name === '')
					r.push(c);
			}
	}
	if (!flatten)
		return r;
	if (r.length === 0)
		r = N.children(s, false);
	const out = [];
	for (const c of r)
		if (N.kind(c) === ELEMENT && N.name(c) === 'slot' && W[treeroot(c)] instanceof ShadowRoot)
			out.push(...slotted(c, true));
		else
			out.push(c);
	return out;
}

// Element.assignedSlot: the slot of its parent's open shadow tree it is in
function assignedslotof(i) {
	const p = N.parent(i);
	const h = p && W[p];
	if (!h || !h._shadowroot || h._shadowroot._mode !== 'open')
		return null;
	return assignedslot(i, h._shadowroot);
}

// slotchange (DOM §4.2.2.5): a change that may move nodes between slots
// has the shadow tree's slots looked at, once, at the end of the task's
// microtasks; one whose assigned nodes differ from before gets the event
const SLOTSEEN = new Map(), SLOTPENDING = new Set();

function slotwatch(i, type, f) {
	let sr = null;
	const w = W[i];
	if (type === 'childList' && w && w._shadowroot)
		sr = w._shadowroot;	// a host's children
	else if (type === 'attributes' && f && f.name === 'slot') {
		const p = N.parent(i);
		if (p && W[p] && W[p]._shadowroot)
			sr = W[p]._shadowroot;
	} else if (type === 'childList' || type === 'attributes' && f && f.name === 'name') {
		const r = W[treeroot(i)];	// slots come or go in a shadow tree
		if (r instanceof ShadowRoot)
			sr = r;
	}
	if (!sr || SLOTPENDING.has(sr))
		return;
	SLOTPENDING.add(sr);
	queueMicrotask(() => {
		SLOTPENDING.delete(sr);
		let seen = SLOTSEEN.get(sr);
		if (!seen)
			SLOTSEEN.set(sr, seen = new Map());
		const now = new Map();
		for (const x of N.descendants(idof(sr), 'name', 'slot'))
			now.set(x, slotted(x, false).join());
		for (const [x, v] of now)
			if ((seen.get(x) || '') !== v)
				fire(wrap(x), 'slotchange', {bubbles: true});
		SLOTSEEN.set(sr, now);
	});
}

// what a listener at t sees as the target: a in its tree, or the host of
// the shadow tree a is in that t is outside of, and so on out (retargeting)
function retarget(a, t) {
	for (;;) {
		if (!isnode(a))
			return a;
		const r = W[treeroot(idof(a))];
		if (!(r instanceof ShadowRoot))
			return a;
		if (isnode(t) && inclusiveshadow(r, t))
			return a;
		a = r._host;
	}
}

// whether root r is t's tree's root, or one its host is in, out to the document
function inclusiveshadow(r, t) {
	for (let x = W[treeroot(idof(t))]; x; ) {
		if (x === r)
			return true;
		if (!(x instanceof ShadowRoot))
			return false;
		x = W[treeroot(idof(x._host))];
	}
	return false;
}

function invoke(t, ev, phase) {
	ev._current = t;
	const m = LISTENERS.get(t);
	const l = m && m.get(ev._type);
	if (l && l.length) {
		for (const e of l.slice()) {
			if (e.removed)
				continue;
			if (phase === 1 && !e.capture || phase === 3 && e.capture)
				continue;
			if (e.once)
				t.removeEventListener(ev._type, e.callback, e.capture);
			ev[PASSIVE] = e.passive;
			try {
				if (typeof e.callback === 'function')
					e.callback.call(t, ev);
				else if (e.callback && typeof e.callback.handleEvent === 'function')
					e.callback.handleEvent(ev);
			} catch (x) {
				report(x);
			}
			ev[PASSIVE] = false;
			if (ev[STOPNOW])
				return;
		}
	}
	if (phase !== 1) {
		const hm = HANDLERS.get(t);
		const h = hm && hm.has(ev._type) ? hm.get(ev._type) : attrhandler(t, ev._type);
		if (typeof h === 'function') {
			try {
				let r;
				if (ev._type === 'error' && t === G && ev instanceof ErrorEvent)
					r = h.call(t, ev.message, ev.filename, ev.lineno, ev.colno, ev.error);
				else
					r = h.call(t, ev);
				if (r === false || ev._type === 'error' && t === G && r === true)
					ev.preventDefault();
			} catch (x) {
				report(x);
			}
		}
	}
}

function dispatch(target, ev) {
	ev[DISPATCHING] = true;
	ev._target = target;
	const path = eventpath(target, ev);
	ev._path = path;
	// a host is at the target phase for an event from inside its shadow tree
	const attarget = path.map((t) => t === target || retarget(target, t) === t);
	const saved = currentEvent;
	currentEvent = ev;
	try {
		for (let k = path.length - 1; k > 0 && !ev[STOP]; k--) {
			ev._target = retarget(target, path[k]);
			ev._phase = attarget[k] ? 2 : 1;
			invoke(path[k], ev, 1);	// (capturing listeners, even at a host)
		}
		if (!ev[STOP]) {
			ev._target = target;
			ev._phase = 2;
			invoke(target, ev, 2);
		}
		for (let k = 1; k < path.length && !ev[STOP]; k++) {
			if (!ev._bubbles && !attarget[k])
				continue;
			ev._target = retarget(target, path[k]);
			ev._phase = attarget[k] ? 2 : 3;
			invoke(path[k], ev, 3);
		}
	} finally {
		currentEvent = saved;
		ev._phase = 0;
		ev._current = null;
		ev[DISPATCHING] = false;
		ev._target = retarget(target, document);
	}
	return !ev[CANCELED];
}

function fire(target, type, init, C = Event) {
	const ev = trusted(new C(type, init || {}));
	return dispatch(target, ev);
}

// on<type> properties, on a prototype; an attribute of the same name sets one too
const EVENTNAMES = ['abort', 'animationend', 'animationiteration', 'animationstart', 'auxclick',
	'beforeinput', 'blur', 'cancel', 'canplay', 'canplaythrough', 'change', 'click', 'close', 'contextmenu', 'copy', 'cut', 'dblclick',
	'drag', 'dragend', 'dragenter', 'dragleave', 'dragover', 'dragstart', 'drop', 'durationchange', 'emptied', 'ended', 'error', 'focus',
	'focusin', 'focusout', 'input', 'invalid', 'keydown', 'keypress', 'keyup', 'load', 'loadeddata',
	'loadedmetadata', 'loadstart', 'mousedown', 'mouseenter', 'mouseleave', 'mousemove', 'mouseout',
	'mouseover', 'mouseup', 'paste', 'pause', 'play', 'playing', 'pointercancel', 'pointerdown',
	'pointerenter', 'pointerleave', 'pointermove', 'pointerout', 'pointerover', 'pointerup', 'progress',
	'ratechange', 'reset', 'resize', 'scroll', 'scrollend', 'seeked', 'seeking', 'stalled', 'suspend', 'timeupdate', 'volumechange', 'waiting', 'select', 'selectionchange', 'submit', 'toggle',
	'transitionend', 'wheel'];	// (no ontouch*: as a desktop browser, where 'ontouchstart' in window is how pages tell a touch screen)
const WINDOWEVENTS = ['afterprint', 'beforeprint', 'beforeunload', 'hashchange', 'languagechange',
	'message', 'messageerror', 'offline', 'online', 'pagehide', 'pageshow', 'popstate',
	'rejectionhandled', 'storage', 'unhandledrejection', 'unload', 'DOMContentLoaded'];

function handlerprops(proto, names) {
	for (const t of names) {
		defineProperty(proto, 'on' + lower(t), {
			configurable: true, enumerable: true,
			get() {
				const m = HANDLERS.get(this);
				const h = m && m.has(t) ? m.get(t) : attrhandler(this, t);
				return h === undefined ? null : h;
			},
			set(f) {
				let m = HANDLERS.get(this);
				if (!m)
					HANDLERS.set(this, m = new Map());
				m.set(t, typeof f === 'function' ? f : null);
				if (t === 'paint')
					cwatch(this);
			}
		});
	}
}

// an inline handler's source made a function, scoped as a browser scopes it
function inlinehandler(el, name, src) {
	try {
		const form = el instanceof Element ? wrap(formowner(idof(el))) : null;
		const f = new Function('document', 'form', 'element', 'event',
			'with (document) with (form || {}) with (element) return function (event) {\n' + src + '\n};');
		return f(document, form, el);
	} catch (x) {
		report(x);
		return null;
	}
}

// ---- nodes ----
//
// A node's wrapper is made when script first sees it and kept, so the
// same node is always the same object.

let idof, isnode;
let document;

class Node extends EventTarget {
	#i;
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		this.#i = i;
	}
	static {
		idof = (n) => n.#i;
		isnode = (n) => typeof n === 'object' && n !== null && #i in n;
	}
	get nodeType() {
		switch (N.kind(this.#i)) {
		case ELEMENT: return 1;
		case TEXT: return 3;
		case COMMENT: return 8;
		case DOCTYPE: return 10;
		default: return isdoc(this) ? 9 : 11;
		}
	}
	get nodeName() {
		const i = this.#i;
		switch (N.kind(i)) {
		case ELEMENT: return tagname(i);
		case TEXT: return '#text';
		case COMMENT: return '#comment';
		case DOCTYPE: return N.name(i);
		default: return isdoc(this) ? '#document' : '#document-fragment';
		}
	}
	get nodeValue() {
		const k = N.kind(this.#i);
		return k === TEXT || k === COMMENT ? N.data(this.#i) : null;
	}
	set nodeValue(v) {
		const k = N.kind(this.#i);
		if (k === TEXT || k === COMMENT)
			setdata(this.#i, v === null ? '' : str(v));
	}
	get parentNode() { return wrap(N.parent(this.#i)); }
	get parentElement() {
		const p = N.parent(this.#i);
		return p && N.kind(p) === ELEMENT ? wrap(p) : null;
	}
	get firstChild() { return wrap(N.first(this.#i)); }
	get lastChild() { return wrap(N.last(this.#i)); }
	get nextSibling() { return wrap(N.next(this.#i)); }
	get previousSibling() { return wrap(N.prev(this.#i)); }
	get childNodes() { return new NodeList(KEY, N.children(this.#i, false).map(wrap)); }
	get ownerDocument() { return isdoc(this) ? null : docof(this.#i); }
	get isConnected() { return connected(this.#i) || otherdocs !== 0 && isdoc(this.getRootNode({composed: true})); }
	get baseURI() { return baseurl(); }
	hasChildNodes() { return N.first(this.#i) !== 0; }
	getRootNode(opts) {
		let i = this.#i;
		for (let p = N.parent(i); p; p = N.parent(p))
			i = p;
		const r = wrap(i);
		if (opts && opts.composed && isnode(r._host))
			return r._host.getRootNode(opts);
		return r;
	}
	contains(other) {
		if (other === null || other === undefined)
			return false;
		const o = idof(other);
		for (let p = o; p; p = N.parent(p))
			if (p === this.#i)
				return true;
		return false;
	}
	isSameNode(other) { return this === other; }
	isEqualNode(other) {
		if (!isnode(other))
			return false;
		const a = this.#i, b = idof(other);
		if (N.kind(a) !== N.kind(b) || N.name(a) !== N.name(b) || N.data(a) !== N.data(b))
			return false;
		const aa = N.attrs(a), ba = N.attrs(b);
		if (aa.length !== ba.length)
			return false;
		for (let k = 0; k < aa.length; k += 2)
			if (N.attr(b, aa[k]) !== aa[k + 1])
				return false;
		const ac = N.children(a, false), bc = N.children(b, false);
		if (ac.length !== bc.length)
			return false;
		for (let k = 0; k < ac.length; k++)
			if (!wrap(ac[k]).isEqualNode(wrap(bc[k])))
				return false;
		return true;
	}
	compareDocumentPosition(other) {
		const a = this.#i, b = idof(other);
		if (a === b)
			return 0;
		const pa = ancestry(a), pb = ancestry(b);
		if (pa[0] !== pb[0])
			return 1 | 32 | (a < b ? 4 : 2);
		let k = 0;
		while (k < pa.length && k < pb.length && pa[k] === pb[k])
			k++;
		if (k === pa.length)
			return 16 | 4;		// other is a descendant
		if (k === pb.length)
			return 8 | 2;		// other is an ancestor
		for (let s = N.next(pa[k]); s; s = N.next(s))
			if (s === pb[k])
				return 4;
		return 2;
	}
	get textContent() {
		const i = this.#i, k = N.kind(i);
		if (k === TEXT || k === COMMENT)
			return N.data(i);
		if (k === DOCTYPE || isdoc(this))
			return null;
		return N.textof(i);
	}
	set textContent(v) {
		const i = this.#i, k = N.kind(i);
		v = v === null || v === undefined ? '' : str(v);
		if (k === TEXT || k === COMMENT) {
			setdata(i, v);
			return;
		}
		if (k === DOCTYPE || isdoc(this))
			return;
		replaceall(i, v === '' ? [] : [N.create(TEXT, '#text', 0)]);
		const t = N.first(i);
		if (t)
			N.setdata(t, v);
	}
	appendChild(child) {
		return insertnode(this.#i, child, 0);
	}
	insertBefore(child, ref) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'insertBefore' on 'Node': 2 arguments required, but only " + arguments.length + ' present.');
		if (ref === null || ref === undefined)
			return insertnode(this.#i, child, 0);
		const c = nodeid(child);
		nodeid(ref);
		mayinsert(this.#i, c, 0, null);
		return insertnode(this.#i, child, refid(this.#i, ref));
	}
	removeChild(child) {
		const c = nodeid(child);
		if (N.parent(c) !== this.#i)
			throw domerr('NotFoundError', "The node to be removed is not a child of this node.");
		removenode(c);
		return child;
	}
	replaceChild(child, old) {
		const o = nodeid(old);
		if (N.parent(o) !== this.#i)
			throw domerr('NotFoundError', "The node to be replaced is not a child of this node.");
		if (child === old)
			return old;
		mayinsert(this.#i, nodeid(child), o, true);	// (before anything is taken out)
		let next = N.next(o);
		if (next && next === idof(child))
			next = N.next(next);
		removenode(o);
		insertnode(this.#i, child, next);
		return old;
	}
	cloneNode(deep = false) {
		if (isdoc(this))
			return clonedoc(this, !!deep);
		const c = clone(this.#i, !!deep);
		if (otherdocs)
			ownedby(c, docof(this.#i));
		return wrap(c);
	}
	normalize() {
		const i = this.#i;
		for (let c = N.first(i); c; ) {
			const next = N.next(c);
			if (N.kind(c) === TEXT) {
				if (N.data(c) === '') {
					removenode(c);
				} else {
					let n = next;
					while (n && N.kind(n) === TEXT) {
						const nn = N.next(n);
						setdata(c, N.data(c) + N.data(n));
						removenode(n);
						n = nn;
					}
					c = n;
					continue;
				}
			} else if (N.kind(c) === ELEMENT)
				wrap(c).normalize();
			c = next;
		}
	}
	lookupNamespaceURI(prefix) { return prefix ? null : HTMLNS; }
	lookupPrefix() { return null; }
	isDefaultNamespace(ns) { return ns === HTMLNS; }
}
const NODECONSTS = {ELEMENT_NODE: 1, ATTRIBUTE_NODE: 2, TEXT_NODE: 3, CDATA_SECTION_NODE: 4,
	PROCESSING_INSTRUCTION_NODE: 7, COMMENT_NODE: 8, DOCUMENT_NODE: 9, DOCUMENT_TYPE_NODE: 10,
	DOCUMENT_FRAGMENT_NODE: 11, DOCUMENT_POSITION_DISCONNECTED: 1, DOCUMENT_POSITION_PRECEDING: 2,
	DOCUMENT_POSITION_FOLLOWING: 4, DOCUMENT_POSITION_CONTAINS: 8, DOCUMENT_POSITION_CONTAINED_BY: 16,
	DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC: 32};
for (const k in NODECONSTS) {
	defineProperty(Node, k, {value: NODECONSTS[k], enumerable: true});
	defineProperty(Node.prototype, k, {value: NODECONSTS[k], enumerable: true});
}

// ---- documents ----
//
// The page's document is node 1.  Another (a script's createDocument, what
// DOMParser read) is a node of the same kind a fragment is, whose wrapper
// is a Document.  What is in its tree is its own; a node of its that is
// in no tree, or at the top of one, is in DOCOF.
let otherdocs = 0;	// how many there have been
const DOCOF = new Map();	// the top of a tree in no document -> its document
const isdoc = (w) => w instanceof Document;
function docof(i) {
	if (otherdocs === 0)
		return document;
	for (;;) {
		const r = treeroot(i), w = W[r];
		if (r === 1 || w && isdoc(w))
			return wrap(r);
		if (w instanceof ShadowRoot) {
			i = idof(w._host);
			continue;
		}
		return W[DOCOF.get(r)] || document;
	}
}
// node i, not in a tree, is doc's
function ownedby(i, doc) {
	const d = idof(doc);
	if (d !== 1)
		DOCOF.set(i, d);
	else if (DOCOF.size)
		DOCOF.delete(i);
	return i;
}

function ancestry(i) {
	const a = [];
	for (let p = i; p; p = N.parent(p))
		a.unshift(p);
	return a;
}

function nodeid(n) {
	if (!isnode(n))
		throw new TypeError("parameter is not of type 'Node'");
	return idof(n);
}

function refid(parent, ref) {
	const r = nodeid(ref);
	if (N.parent(r) !== parent)
		throw domerr('NotFoundError', "The node before which the new node is to be inserted is not a child of this node.");
	return r;
}

// in the document, or in a shadow tree whose host is
function connected(i) {
	for (;;) {
		i = treeroot(i);
		if (i === 1)
			return true;
		const sr = W[i];
		if (!(sr instanceof ShadowRoot))
			return false;
		i = idof(sr._host);
	}
}

// in a <template>: its content is of another document, whose custom
// elements are not upgraded (HTML §4.12.3)
function inert(i) {
	for (let p = i; p; p = N.parent(p))
		if (N.kind(p) === ELEMENT ? p !== i && N.name(p) === 'template' && N.ns(p) === 0 : CONTENTS.has(p))
			return true;
	return false;
}

function tagname(i) {
	const n = PREFIXES.size && PREFIXES.has(i) ? PREFIXES.get(i) + ':' + N.name(i) : N.name(i);
	return N.ns(i) === 0 && !(otherdocs && docof(i)._xml) ? upper(n) : n;
}

function isfragment(i) {
	return i !== 1 && N.kind(i) === DOCUMENT && !(otherdocs && W[i] && isdoc(W[i]));
}

// ---- changing the tree ----
//
// Every change goes through here, so that mutation observers, scripts
// and custom elements hear of it.

// while the document loads, a parser-inserted script that is neither
// async nor deferred runs before what follows it is parsed: what it
// appends to one of its ancestors goes before that later content, as
// it would in a browser that parses as it goes (cascade-import-dynamic-001:
// a style sheet appended to the head comes before the head's next one)
const SCRIPTADDED = new Set();
function parsedend(parent) {
	if (readystate !== 'loading' || !currentScript)
		return 0;
	const si = idof(currentScript);
	if (!PARSERSCRIPT.has(si) || N.attr(si, 'async') !== null || N.attr(si, 'defer') !== null)
		return 0;
	let s = si;
	while (s && N.parent(s) !== parent)
		s = N.parent(s);
	if (!s)
		return 0;
	// (where it was the last time, if what is before that is still what
	// was added: a script that appends thousands asks at each one)
	if (PARSEDEND[0] === s && PARSEDEND[1] === parent) {
		const e = PARSEDEND[2];
		if (e ? N.parent(e) === parent && SCRIPTADDED.has(N.prev(e)) : SCRIPTADDED.has(N.last(parent)))
			return e;
	}
	let n = N.next(s);
	while (n && SCRIPTADDED.has(n))
		n = N.next(n);
	PARSEDEND = [s, parent, n || 0];
	return n || 0;
}
let PARSEDEND = [0, 0, 0];

// (a shadow root's host holds it: DOM's host-including inclusive ancestor)
// c may go in parent, before a child of it, or in its place (DOM 4.2.3,
// ensure pre-insertion validity); before null: only that c is not round
// the parent, asked before the child is looked at
function mayinsert(parent, c, before = 0, inplace = false) {
	const pk = N.kind(parent);
	if (pk !== ELEMENT && pk !== DOCUMENT)
		throw domerr('HierarchyRequestError', 'This node type does not support children.');
	for (let p = parent; p; ) {
		if (p === c)
			throw domerr('HierarchyRequestError', 'The new child element contains the parent.');
		// (and through a shadow root to its host, a template's content to
		// the template: DOM 4.2.3's host-including inclusive ancestor. A
		// host put in its own shadow tree is its own parent as shown, and
		// a click going up from it never ended: page-fuzz 2200271)
		const up = N.parent(p), h = up ? null : SHADOWS.length && wrap(p)._host;
		p = up || (isnode(h) ? idof(h) : 0) || TEMPLATEOF.get(p) || 0;
	}
	if (inplace === null)
		return;
	const k = N.kind(c), indoc = pk === DOCUMENT && !isfragment(parent);
	if (k === DOCUMENT && !isfragment(c) || k === DOCTYPE && !indoc)
		throw domerr('HierarchyRequestError', 'Nodes of this type may not be inserted here.');
	if (!indoc)
		return;
	const kinds = k === DOCUMENT ? N.children(c, false).map((n) => N.kind(n)) : [k];
	const els = kinds.filter((n) => n === ELEMENT).length;
	if (kinds.includes(TEXT))
		throw domerr('HierarchyRequestError', 'A document holds no text of its own.');
	if (!els && k !== DOCTYPE)
		return;
	const kids = N.children(parent, false), at = before ? kids.indexOf(before) : kids.length;
	const other = (n, x) => N.kind(n) === x && !(inplace && n === before);
	if (k === DOCTYPE ? kids.some((n) => other(n, DOCTYPE)) || kids.slice(0, at).some((n) => N.kind(n) === ELEMENT) :
		els > 1 || kids.some((n) => other(n, ELEMENT)) || kids.slice(at).some((n) => other(n, DOCTYPE)))
		throw domerr('HierarchyRequestError', 'A document has one element, after its one doctype.');
}

// moveBefore: a node put elsewhere in its own tree, not taken out of it
function movenode(parent, child, before) {
	const c = nodeid(child);
	mayinsert(parent, c, before, null);
	const k = N.kind(c);
	if (wrap(parent).getRootNode({composed: true}) !== child.getRootNode({composed: true}))
		throw domerr('HierarchyRequestError', 'State-preserving atomic move cannot be performed between separate trees.');
	if (k !== ELEMENT && k !== TEXT && k !== COMMENT || isfragment(c) || k === TEXT && parent === 1)
		throw domerr('HierarchyRequestError', 'This node cannot be moved.');
	if (parent === 1 && k === ELEMENT && N.children(1, true).some(e => e !== c))
		throw domerr('HierarchyRequestError', 'A document has one element.');
	if (before === c)
		before = N.next(c);
	insertnode(parent, child, before);
}

function insertnode(parent, child, before) {
	const c = nodeid(child);
	mayinsert(parent, c, before);
	if (before === c)
		before = N.next(c);
	if (before === 0)
		before = parsedend(parent);
	let nodes;
	if (isfragment(c)) {
		nodes = N.children(c, false);
		for (const n of nodes)
			takeout(n);
		if (nodes.length)
			mutated(c, 'childList', {removed: nodes});
	} else {
		const old = N.parent(c);
		if (old) {
			const prev = N.prev(c), next = N.next(c);
			takeout(c);
			mutated(old, 'childList', {removed: [c], prev, next});
		}
		nodes = [c];
	}
	for (const n of nodes)
		putin(parent, n, before);
	if (readystate === 'loading')	// (at the end too: the next goes after it, custom-highlight-painting-staticrange-004)
		for (const n of nodes)
			SCRIPTADDED.add(n);
	if (nodes.length) {
		mutated(parent, 'childList', {added: nodes, prev: N.prev(nodes[0]), next: before});
		if (connected(parent))
			for (const n of nodes)
				inserted(n);
	}
	return child;
}

function removenode(c) {
	const p = N.parent(c);
	if (!p)
		return;
	const was = connected(c);
	const prev = N.prev(c), next = N.next(c);
	takeout(c);
	mutated(p, 'childList', {removed: [c], prev, next});
	if (was)
		removed(c);
}

function replaceall(parent, nodes) {
	const old = N.children(parent, false);
	const was = connected(parent);
	for (const c of old)
		takeout(c);
	for (const n of nodes)
		putin(parent, n, 0);
	if (old.length || nodes.length)
		mutated(parent, 'childList', {removed: old, added: nodes});
	if (was) {
		for (const c of old)
			removed(c);
		for (const n of nodes)
			inserted(n);
	}
}

function setdata(i, v) { replacedata(i, 0, Infinity, v); }

// DOM 4.10's replace data: n of i's characters from o are s now
function replacedata(i, o, n, s) {
	const old = N.data(i);
	if (o > old.length)
		throw domerr('IndexSizeError', 'The offset ' + o + ' is larger than the node\'s length (' + old.length + ').');
	n = Math.min(n, old.length - o);
	N.setdata(i, old.slice(0, o) + s + old.slice(o + n));
	points((p, k) => p !== i || k <= o ? k : k <= o + n ? o : k - n + s.length);
	mutated(i, 'characterData', {old});
}

// Ranges are live (DOM 5.5): their points move with what is put in,
// taken out and typed.  The selection's and the highlights' are, and
// the last few scripts made: nothing says when a script has let one go.
const RANGES = [];
function points(f, node) {
	const seen = new Set(RANGES);
	if (SELECTION)
		SELECTION._live(seen, f, node);
	if (HIGHLIGHTS)
		for (const h of HIGHLIGHTS.values())
			for (const r of h)
				if (r instanceof Range)
					seen.add(r);
	for (const r of seen)
		r._move(f, node);
}
const watched = () => RANGES.length !== 0 || SELECTION && SELECTION.rangeCount !== 0 || HIGHLIGHTS && HIGHLIGHTS.size !== 0;
// n is about to leave its parent: points in it are where it was
function takeout(n) {
	if (watched()) {
		const p = N.parent(n), x = childindex(n);
		points((i, k) => i === p && k > x ? k - 1 : k, (i) => {
			for (let a = i; a; a = N.parent(a) || hostid(a))
				if (a === n)
					return [p, x];
			return null;
		});
	}
	if (otherdocs)
		ownedby(n, docof(n));
	N.remove(n);
}
function putin(p, n, before) {
	N.insert(p, n, before);
	if (DOCOF.size)
		DOCOF.delete(n);
	if (before && watched()) {
		const x = childindex(n);
		points((i, k) => i === p && k > x ? k + 1 : k);
	}
}
// the host of the shadow root a, 0 if it is none
function hostid(a) {
	const h = SHADOWS.length ? wrap(a)._host : null;
	return h ? idof(h) : 0;
}

function setattr(i, name, v) {
	const old = N.attr(i, name);
	N.setattr(i, name, v);
	mutated(i, 'attributes', {name, old});
	attrchanged(i, name, old, v);
}

function delattr(i, name) {
	const old = N.attr(i, name);
	if (old === null)
		return;
	N.delattr(i, name);
	if (name === 'disabled' && N.name(i) === 'link')
		N.setattr(i, '\0enabled', '');	// (explicitly enabled, HTML 4.2.4: an alternate sheet too)
	mutated(i, 'attributes', {name, old});
	attrchanged(i, name, old, null);
}

function clone(i, deep) {
	const k = N.kind(i);
	const c = N.create(k, N.name(i), N.ns(i));
	if (OTHERNS.has(i))
		OTHERNS.set(c, OTHERNS.get(i));
	if (PREFIXES.has(i))
		PREFIXES.set(c, PREFIXES.get(i));
	if (DOCTYPEIDS.has(i))
		DOCTYPEIDS.set(c, DOCTYPEIDS.get(i));
	if (k === TEXT || k === COMMENT)
		N.setdata(c, N.data(i));
	const a = N.attrs(i);
	for (let x = 0; x < a.length; x += 2)
		N.setattr(c, a[x], a[x + 1]);
	// a script's copy has begun as the script has (HTML §4.12.1.1,
	// "already started" is cloned): it ran again when put in the
	// document, and a script that copied the document into itself
	// copied it again from each copy, until the heap was gone
	if (k === ELEMENT && N.ns(i) === 0 && N.name(i) === 'script' && STARTED.has(i))
		STARTED.add(c);
	if (deep)
		for (let ch = N.first(i); ch; ch = N.next(ch))
			N.insert(c, clone(ch, true), 0);
	return c;
}

// a node and what it holds have come into the document
function inserted(n) {
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	const els = N.kind(n) === ELEMENT ? [n] : [];
	for (const e of N.descendants(n, 'name', '*'))
		els.push(e);
	for (const e of els) {
		const name = N.name(e);
		if (name === 'script' && scriptns(e))
			scriptinserted(e);
		else if ((name === 'img' && N.ns(e) === 0 || name === 'image' && N.ns(e) === 1) && !loading)
			imgwait(e);
		else if (FRAMES.includes(name) && N.ns(e) === 0 && !loading)
			framewait(e);
		else if ((name === 'video' || name === 'source' || name === 'track') && N.ns(e) === 0)
			mediachanged(e);
		else if (name === 'link' && N.ns(e) === 0 && !loading)
			linkwait(e, true);
		else if (name.indexOf('-') > 0) {
			nowconnected(e, wrap(e));
			// what its shadow tree holds has come in with it
			const sr = W[e] && W[e]._shadowroot;
			if (sr instanceof ShadowRoot)
				inserted(idof(sr));
		}
	}
}

// custom elements told they are connected, till they are taken out: one
// its host's constructor put in a shadow tree is told there and then
const CONNECTED = new Set();
function nowconnected(i, w) {
	if (CONNECTED.has(i) || !CUSTOM.has(N.name(i)))
		return;
	CONNECTED.add(i);
	if (typeof w.connectedCallback === 'function')
		try { w.connectedCallback(); } catch (x) { report(x); }
}

function removed(n) {
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	const els = [n, ...N.descendants(n, 'name', '*')];
	for (const e of els)
		if (N.kind(e) === ELEMENT && N.name(e) === 'dialog' && N.attr(e, '\0modal') !== null)
			N.delattr(e, '\0modal');	// out of the top layer (HTML §4.11.4; removed-element-is-removed-from-top-layer)
	for (const e of els)
		if (W[e] && N.kind(e) === ELEMENT && N.name(e).indexOf('-') > 0) {
			CONNECTED.delete(e);
			if (typeof W[e].disconnectedCallback === 'function')
				try { W[e].disconnectedCallback(); } catch (x) { report(x); }
			const sr = W[e]._shadowroot;
			if (sr instanceof ShadowRoot)
				removed(idof(sr));
		}
	if (focused && (focused === n || els.includes(focused)))
		focused = 0, N.focus(0);
}

// ---- mutation observers ----

const OBSERVERS = [];		// {observer, target (index), options}
const OBSERVED = new Map();	// the same, by target: a change asks only its ancestors'
let mopending = false;

class MutationRecord {
	constructor(key, f) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		Object.assign(this, f);
	}
}

// what is selected or highlighted has other texts in it: shown again once
// this task is done, as those nodes are the ones a picture is made from
let rangestold = false;
function retellranges() {
	if (rangestold)
		return;
	rangestold = true;
	Promise.resolve().then(() => {
		rangestold = false;
		if (SELECTION && SELECTION.rangeCount && !ctlshown)
			SELECTION._show();
		if (HIGHLIGHTS && HIGHLIGHTS.size)
			highlighted();
	});
}
function mutated(i, type, f) {
	slotwatch(i, type, f);
	if (type === 'childList' && (SELECTION && SELECTION.rangeCount || HIGHLIGHTS && HIGHLIGHTS.size))
		retellranges();
	if (OBSERVERS.length === 0)
		return;
	let rec = null;
	for (let p = i; p; p = N.parent(p)) {
		const l = OBSERVED.get(p);
		if (!l)
			continue;
		for (const o of l) {
			if (p !== i && !o.options.subtree)
				continue;
			const opt = o.options;
			if (type === 'attributes' && (!opt.attributes || opt.attributeFilter && !opt.attributeFilter.includes(f.name)))
				continue;
			if (type === 'characterData' && !opt.characterData)
				continue;
			if (type === 'childList' && !opt.childList)
				continue;
			if (!rec)
				rec = {type, target: wrap(i), addedNodes: new NodeList(KEY, (f.added || []).map(wrap)),
					removedNodes: new NodeList(KEY, (f.removed || []).map(wrap)),
					previousSibling: wrap(f.prev || 0), nextSibling: wrap(f.next || 0),
					attributeName: type === 'attributes' ? f.name : null, attributeNamespace: null,
					oldValue: null};
			const r = new MutationRecord(KEY, rec);
			if (type === 'attributes' && opt.attributeOldValue || type === 'characterData' && opt.characterDataOldValue)
				r.oldValue = f.old;
			o.observer._records.push(r);
			if (!mopending) {
				mopending = true;
				queueMicrotask(deliver);
			}
		}
	}
}

function deliver() {
	mopending = false;
	const seen = new Set();
	for (const o of OBSERVERS.slice()) {
		const mo = o.observer;
		if (seen.has(mo))
			continue;
		seen.add(mo);
		if (mo._records.length === 0)
			continue;
		const recs = mo._records;
		mo._records = [];
		try { mo._callback.call(mo, recs, mo); } catch (x) { report(x); }
	}
}

class MutationObserver {
	constructor(callback) {
		if (typeof callback !== 'function')
			throw new TypeError("Failed to construct 'MutationObserver': parameter 1 is not of type 'Function'.");
		hidden(this, {_callback: callback, _records: []});
	}
	observe(target, options = {}) {
		const t = nodeid(target);
		const o = Object.assign({}, options);
		if (o.attributeOldValue || o.attributeFilter)
			o.attributes = o.attributes === undefined ? true : o.attributes;
		if (o.characterDataOldValue)
			o.characterData = o.characterData === undefined ? true : o.characterData;
		if (!o.childList && !o.attributes && !o.characterData)
			throw new TypeError("Failed to execute 'observe' on 'MutationObserver': The options object must set at least one of 'attributes', 'characterData', or 'childList' to true.");
		for (const e of OBSERVERS)
			if (e.observer === this && e.target === t) {
				e.options = o;
				return;
			}
		const e = {observer: this, target: t, options: o};
		OBSERVERS.push(e);
		const l = OBSERVED.get(t);
		if (l)
			l.push(e);
		else
			OBSERVED.set(t, [e]);
	}
	disconnect() {
		for (let k = OBSERVERS.length - 1; k >= 0; k--)
			if (OBSERVERS[k].observer === this) {
				const t = OBSERVERS[k].target;
				const l = OBSERVED.get(t).filter((e) => e.observer !== this);
				if (l.length)
					OBSERVED.set(t, l);
				else
					OBSERVED.delete(t);
				OBSERVERS.splice(k, 1);
			}
		this._records = [];
	}
	takeRecords() {
		const r = this._records;
		this._records = [];
		return r;
	}
}

// ---- collections ----

class NodeList {
	constructor(key, items) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		for (let k = 0; k < items.length; k++)
			defineProperty(this, k, {value: items[k], enumerable: true});
		hidden(this, {_n: items.length});
	}
	get length() { return this._n; }
	item(k) { k = k >>> 0; return k < this._n ? this[k] : null; }
	forEach(f, self) { for (let k = 0; k < this._n; k++) f.call(self, this[k], k, this); }
	*entries() { for (let k = 0; k < this._n; k++) yield [k, this[k]]; }
	*keys() { for (let k = 0; k < this._n; k++) yield k; }
	*values() { for (let k = 0; k < this._n; k++) yield this[k]; }
	[Symbol.iterator]() { return this.values(); }
}

class HTMLCollection {
	constructor(key, items) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		for (let k = 0; k < items.length; k++)
			defineProperty(this, k, {value: items[k], enumerable: true});
		hidden(this, {_n: items.length});
	}
	get length() { return this._n; }
	item(k) { k = k >>> 0; return k < this._n ? this[k] : null; }
	namedItem(name) {
		for (let k = 0; k < this._n; k++)
			if (this[k].id === name || this[k].getAttribute('name') === name)
				return this[k];
		return null;
	}
	*[Symbol.iterator]() { for (let k = 0; k < this._n; k++) yield this[k]; }
}

function collection(ids) {
	return new HTMLCollection(KEY, ids.map(wrap));
}

class DOMTokenList {
	constructor(key, el, attr) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_el: el, _attr: attr, _n: 0});
		this._fill();
	}
	_tokens() {
		const v = N.attr(this._el, this._attr);
		if (!v)
			return [];
		const t = [];
		for (const s of v.split(/[ \t\n\f\r]+/))
			if (s && !t.includes(s))
				t.push(s);
		return t;
	}
	_fill() {
		for (let k = 0; k < this._n; k++)
			delete this[k];
		const t = this._tokens();
		for (let k = 0; k < t.length; k++)
			defineProperty(this, k, {value: t[k], enumerable: true, configurable: true});
		this._n = t.length;
		return t;
	}
	_set(t) {
		setattr(this._el, this._attr, t.join(' '));
		this._fill();
	}
	get length() { return this._fill().length; }
	get value() { return N.attr(this._el, this._attr) || ''; }
	set value(v) { setattr(this._el, this._attr, str(v)); this._fill(); }
	item(k) { const t = this._fill(); k = k >>> 0; return k < t.length ? t[k] : null; }
	contains(s) { return this._tokens().includes(str(s)); }
	add(...ss) {
		const t = this._tokens();
		for (let s of ss) {
			s = token(s);
			if (!t.includes(s))
				t.push(s);
		}
		this._set(t);
	}
	remove(...ss) {
		let t = this._tokens();
		for (let s of ss) {
			s = token(s);
			t = t.filter((x) => x !== s);
		}
		this._set(t);
	}
	toggle(s, force) {
		s = token(s);
		const t = this._tokens();
		const has = t.includes(s);
		if (has && force !== true) {
			this._set(t.filter((x) => x !== s));
			return false;
		}
		if (!has && force !== false) {
			t.push(s);
			this._set(t);
			return true;
		}
		return has;
	}
	replace(a, b) {
		a = token(a);
		b = token(b);
		const t = this._tokens();
		const k = t.indexOf(a);
		if (k < 0)
			return false;
		t[k] = b;
		this._set(t.filter((x, j) => t.indexOf(x) === j));
		return true;
	}
	supports() { return true; }
	forEach(f, self) { this._tokens().forEach((v, k) => f.call(self, v, k, this)); }
	entries() { return this._tokens().entries(); }
	keys() { return this._tokens().keys(); }
	values() { return this._tokens().values(); }
	[Symbol.iterator]() { return this._tokens().values(); }
	toString() { return this.value; }
}

function token(s) {
	s = str(s);
	if (s === '')
		throw domerr('SyntaxError', 'The token provided must not be empty.');
	if (/[ \t\n\f\r]/.test(s))
		throw domerr('InvalidCharacterError', "The token provided ('" + s + "') contains HTML space characters, which are not valid in tokens.");
	return s;
}

class Attr extends Node {
}

class AttrNode {
	constructor(key, el, name) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_el: el, _name: name});
	}
	get name() { return this._name; }
	get localName() { return this._name; }
	get nodeName() { return this._name; }
	get namespaceURI() { return null; }
	get prefix() { return null; }
	get specified() { return true; }
	get nodeType() { return 2; }
	get ownerElement() { return wrap(this._el); }
	get value() { const v = N.attr(this._el, this._name); return v === null ? '' : v; }
	set value(v) { setattr(this._el, this._name, str(v)); }
	get nodeValue() { return this.value; }
	get textContent() { return this.value; }
}
Object.setPrototypeOf(AttrNode.prototype, Attr.prototype);

// an attribute no element has: a script made it
class LooseAttr {
	constructor(ns, prefix, local) {
		hidden(this, {_ns: ns, _pre: prefix, _local: local, _v: ''});
	}
	get name() { return this._pre === null ? this._local : this._pre + ':' + this._local; }
	get localName() { return this._local; }
	get nodeName() { return this.name; }
	get namespaceURI() { return this._ns; }
	get prefix() { return this._pre; }
	get specified() { return true; }
	get nodeType() { return 2; }
	get ownerElement() { return null; }
	get ownerDocument() { return this._doc; }
	get value() { return this._v; }
	set value(v) { this._v = str(v); }
	get nodeValue() { return this._v; }
	set nodeValue(v) { this._v = v === null ? '' : str(v); }
	get textContent() { return this._v; }
	set textContent(v) { this._v = v === null ? '' : str(v); }
}
Object.setPrototypeOf(LooseAttr.prototype, Attr.prototype);
function looseattr(doc, ns, prefix, local) {
	const a = new LooseAttr(ns, prefix, local);
	hidden(a, {_doc: doc});
	return a;
}

class NamedNodeMap {
	constructor(key, el) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		const a = N.attrs(el);
		for (let k = 0; k < a.length; k += 2) {
			const node = new AttrNode(KEY, el, a[k]);
			defineProperty(this, k / 2, {value: node, enumerable: true});
			// by name too, unenumerated, unless the name is the map's own
			if (!(a[k] in this) && !/^\d+$/.test(a[k]))
				defineProperty(this, a[k], {value: node, configurable: true});
		}
		hidden(this, {_el: el, _n: a.length / 2});
	}
	get length() { return this._n; }
	item(k) { k = k >>> 0; return k < this._n ? this[k] : null; }
	getNamedItem(name) {
		name = attrname(this._el, name);
		return N.attr(this._el, name) === null ? null : new AttrNode(KEY, this._el, name);
	}
	getNamedItemNS(ns, name) { return this.getNamedItem(name); }
	removeNamedItem(name) {
		const a = this.getNamedItem(name);
		if (!a)
			throw domerr('NotFoundError', 'No item with that name was found.');
		delattr(this._el, a.name);
		return a;
	}
	setNamedItem(a) { setattr(this._el, a.name, a.value); return null; }
	*[Symbol.iterator]() { for (let k = 0; k < this._n; k++) yield this[k]; }
}

// an attribute named by namespace and local name, as the tree keeps
// it: the XML namespace's and XLink's by their prefix (xml:lang), the
// rest by the local name alone; a local name with a colon names none
// of the prefixed ones (removeAttributeNS(XML, 'xml:lang') removes
// nothing: lang-pseudo-class-in-has-xhtml)
const XMLNS = 'http://www.w3.org/XML/1998/namespace';
function nsattr(ns, name) {
	name = str(name);
	if (ns === XMLNS)
		return 'xml:' + name;
	if (ns === 'http://www.w3.org/1999/xlink')
		return 'xlink:' + name;
	return foreignns(ns) ? foreignattr(ns, name) : name;
}
// an attribute in a namespace HTML, SVG and MathML have no use for is
// not the one of that name with none: kept under a name no page can give
const foreignns = (ns) => typeof ns === 'string' && ns !== '' && ns !== XMLNS && ns !== 'http://www.w3.org/1999/xlink' && ns !== 'http://www.w3.org/2000/xmlns/';
const foreignattr = (ns, name) => '\0ns ' + ns + ' ' + name;

function attrname(el, name) {
	name = str(name);
	return N.ns(el) === 0 ? lower(name) : name;
}

// an element's box on the page as shown: [shown, x, y, width, height],
// N.box's unless it or what it is in is transformed (shown is 2)
function seenbox(i) {
	const b = N.box(i);
	if (b[0] !== 2)
		return b;
	const s = N.computed(i, '\u0000seen');
	return s ? [2, ...s.split(' ').map(Number)] : b;
}

// ---- elements ----

class Element extends Node {
	get tagName() { return tagname(idof(this)); }
	get localName() {
		const i = idof(this), n = N.name(i);
		return NSURIS[N.ns(i)] === undefined && N.attr(i, XMLNSATTR) !== null ? n.slice(n.indexOf(':') + 1) : n;
	}
	get namespaceURI() { const i = idof(this); return NSURIS[N.ns(i)] || OTHERNS.get(i) || (N.attr(i, XMLNSATTR) || '').slice(3) || null; }
	get prefix() {
		const i = idof(this), n = N.name(i);
		return PREFIXES.get(i) || (NSURIS[N.ns(i)] === undefined && N.attr(i, XMLNSATTR) !== null && n.indexOf(':') > 0 ? n.slice(0, n.indexOf(':')) : null);
	}
	get id() { return N.attr(idof(this), 'id') || ''; }
	set id(v) { setattr(idof(this), 'id', str(v)); }
	get className() { return N.attr(idof(this), 'class') || ''; }
	set className(v) { setattr(idof(this), 'class', str(v)); }
	get classList() { return new DOMTokenList(KEY, idof(this), 'class'); }
	set classList(v) { setattr(idof(this), 'class', str(v)); }
	get slot() { return N.attr(idof(this), 'slot') || ''; }
	set slot(v) { setattr(idof(this), 'slot', str(v)); }
	getAttribute(name) { return N.attr(idof(this), attrname(idof(this), name)); }
	getAttributeNS(ns, name) { return N.attr(idof(this), nsattr(ns, name)); }
	setAttribute(name, v) {
		name = attrname(idof(this), name);
		if (!/^[^\s"'>/=\0]+$/.test(name))
			throw domerr('InvalidCharacterError', "'" + name + "' is not a valid attribute name.");
		setattr(idof(this), name, str(v));
	}
	setAttributeNS(ns, name, v) {
		const k = str(name).indexOf(':');
		// (the XML namespace's keep their prefix, as xml:lang is read: lang-pseudo-class-in-has-xhtml)
		name = k >= 0 && ns !== 'http://www.w3.org/1999/xlink' && ns !== XMLNS ? str(name).slice(k + 1) : str(name);
		if (!/^[^\s"'>/=\0]+$/.test(name))
			throw domerr('InvalidCharacterError', "'" + name + "' is not a valid attribute name.");
		if (ns === 'http://www.w3.org/1999/xlink')
			name = 'xlink:' + name.slice(name.indexOf(':') + 1);	// (whatever its prefix, one attribute)
		if (ns === XMLNS && name === 'xml:lang' && N.ns(idof(this)) === 0)
			N.setattr(idof(this), '\u0000xmllang', str(v));	// (one written in HTML is not this: style's xmllang)
		setattr(idof(this), foreignns(ns) ? foreignattr(ns, name) : name, str(v));	// (its case kept)
	}
	removeAttribute(name) { delattr(idof(this), attrname(idof(this), name)); }
	removeAttributeNS(ns, name) {
		if (ns === XMLNS && str(name) === 'lang')
			N.delattr(idof(this), '\u0000xmllang');
		delattr(idof(this), nsattr(ns, name));
	}
	hasAttribute(name) { return N.attr(idof(this), attrname(idof(this), name)) !== null; }
	hasAttributeNS(ns, name) { return N.attr(idof(this), nsattr(ns, name)) !== null; }
	hasAttributes() { return N.attrs(idof(this)).length > 0; }
	toggleAttribute(name, force) {
		const i = idof(this);
		name = attrname(i, name);
		const has = N.attr(i, name) !== null;
		if (has && force !== true) {
			delattr(i, name);
			return false;
		}
		if (!has && force !== false)
			setattr(i, name, '');
		return has ? true : force !== false;
	}
	getAttributeNames() {
		const a = N.attrs(idof(this));
		const r = [];
		for (let k = 0; k < a.length; k += 2)
			r.push(a[k]);
		return r;
	}
	get attributes() { return new NamedNodeMap(KEY, idof(this)); }
	getAttributeNode(name) { return this.attributes.getNamedItem(name); }
	get children() { return collection(N.children(idof(this), true)); }
	get childElementCount() { return N.children(idof(this), true).length; }
	get firstElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get lastElementChild() {
		let c = N.last(idof(this));
		while (c && N.kind(c) !== ELEMENT)
			c = N.prev(c);
		return wrap(c);
	}
	get nextElementSibling() { return wrap(firstel(N.next(idof(this)))); }
	get previousElementSibling() {
		let c = N.prev(idof(this));
		while (c && N.kind(c) !== ELEMENT)
			c = N.prev(c);
		return wrap(c);
	}
	get innerHTML() { return N.markup(idof(this), false); }
	set innerHTML(v) {
		const i = idof(this);
		v = v === null ? '' : str(v);
		// the fragment parsing algorithm in the element's context: raw
		// text and RCDATA elements hold the markup as text
		if (N.ns(i) === 0 && RAWTEXT.has(N.name(i))) {
			this.textContent = v;
			return;
		}
		if (N.ns(i) === 0 && (N.name(i) === 'textarea' || N.name(i) === 'title')) {
			this.textContent = rcdata(v);
			return;
		}
		if (N.ns(i) === 0 && N.name(i) === 'html') {	// a head and a body
			replaceall(i, N.parse(v, true).slice(1).filter((n) => n));
			return;
		}
		replaceall(templateholder(i), fragparse(v, N.ns(i) === 0 ? N.name(i) : undefined));
	}
	get outerHTML() { return N.markup(idof(this), true); }
	set outerHTML(v) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const nodes = fragparse(str(v));
		const next = N.next(i);
		removenode(i);
		for (const n of nodes)
			insertnode(p, wrap(n), next);
	}
	insertAdjacentHTML(where, html) {
		const f = N.create(DOCUMENT, '', 0);
		for (const n of fragparse(str(html)))
			N.insert(f, n, 0);
		adjacent(this, where, wrap(f));
	}
	insertAdjacentElement(where, el) { return adjacent(this, where, el); }
	insertAdjacentText(where, text) { adjacent(this, where, document.createTextNode(text)); }
	querySelector(sel) { return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	matches(sel) { return matches(idof(this), sel); }
	webkitMatchesSelector(sel) { return matches(idof(this), sel); }
	msMatchesSelector(sel) { return matches(idof(this), sel); }
	closest(sel) {
		const i = idof(this);
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if (matches(p, sel, i))
				return wrap(p);
		return null;
	}
	getElementsByTagName(name) { return collection(N.descendants(idof(this), 'name', str(name))); }
	getElementsByTagNameNS(ns, name) { return collection(N.descendants(idof(this), 'name', str(name))); }
	getElementsByClassName(names) { return collection(N.descendants(idof(this), 'class', str(names))); }
	remove() { removenode(idof(this)); }
	before(...nodes) { const p = N.parent(idof(this)); if (p) insertnode(p, nodesof(nodes), idof(this)); }
	after(...nodes) { const p = N.parent(idof(this)); if (p) insertnode(p, nodesof(nodes), N.next(idof(this))); }
	replaceWith(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const f = nodesof(nodes), next = N.next(i);
		removenode(i);
		insertnode(p, f, next === i ? 0 : next);
	}
	append(...nodes) { insertnode(idof(this), nodesof(nodes), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
	replaceChildren(...nodes) {
		const f = nodesof(nodes);
		replaceall(idof(this), []);
		insertnode(idof(this), f, 0);
	}
	getBoundingClientRect() {
		const [shown, x, y, w, h] = seenbox(idof(this));
		const [, , sx, sy] = N.viewport();
		return shown ? new DOMRect(x - sx, y - sy, w, h) : new DOMRect(0, 0, 0, 0);
	}
	getClientRects() {
		// a box each: an inline element's are its lines'
		const b = seenbox(idof(this)), r = b[0] === 2 ? b.slice(1) : N.rects(idof(this)), a = [];
		const [, , sx, sy] = N.viewport();
		for (let k = 0; k + 3 < r.length; k += 4)
			a.push(new DOMRect(r[k] - sx, r[k + 1] - sy, r[k + 2], r[k + 3]));
		a.item = (k) => a[k] || null;
		return a;
	}
	get clientWidth() { return clientsize(idof(this), 3); }
	get clientHeight() { return clientsize(idof(this), 4); }
	get clientTop() { return clientedge(idof(this), 'top'); }
	get clientLeft() { return clientedge(idof(this), 'left'); }
	get scrollWidth() { return scrollsize(idof(this), 3); }
	get scrollHeight() { return scrollsize(idof(this), 4); }
	get scrollTop() {
		const i = idof(this);
		if (isviewportel(i))
			return N.viewport()[3];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[1] : 0;
	}
	set scrollTop(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			N.scroll(N.viewport()[2], +v | 0);
			return;
		}
		const s = N.elscroll(i, 0, 0, false);
		if (s)
			N.elscroll(i, s[0], scrollnum(v), true);
	}
	get scrollLeft() {
		const i = idof(this);
		if (isviewportel(i))
			return N.viewport()[2];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[0] : 0;
	}
	set scrollLeft(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			N.scroll(scrollnum(v), N.viewport()[3]);
			return;
		}
		const s = N.elscroll(i, 0, 0, false);
		if (s)
			N.elscroll(i, scrollnum(v), s[1], true);
	}
	scrollIntoView(o = true) { scrollinto(idof(this), o); }
	scrollIntoViewIfNeeded(centre = true) { scrollinto(idof(this), centre ? {block: 'center', inline: 'center'} : {block: 'nearest'}, true); }
	// scroll(x, y), scroll({left, top}); scrollBy the same, from where it is
	scroll(a, b) { elscrollto(this, a, b, false); }
	scrollTo(a, b) { elscrollto(this, a, b, false); }
	scrollBy(a, b) { elscrollto(this, a, b, true); }
	attachShadow(init) {
		if (this._shadowroot)
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': Shadow root cannot be created on a host which already hosts a shadow tree.");
		const f = N.create(DOCUMENT, '', 0);
		const sr = wrap(f);
		Object.setPrototypeOf(sr, ShadowRoot.prototype);
		hidden(sr, {_host: this, _mode: init && init.mode || 'open'});
		hidden(this, {_shadowroot: sr});
		if (sr._mode === 'open')
			hidden(this, {_shadow: sr});
		N.attachshadow(idof(this), f);
		SHADOWS.push(sr);
		return sr;
	}
	get shadowRoot() { return this._shadow || null; }
	get assignedSlot() { return assignedslotof(idof(this)); }
	animate(kf, opts) {
		const o = opts && typeof opts === 'object' ? opts : {};
		const a = new Animation(new KeyframeEffect(this, kf, opts), o.timeline);
		if (o.rangeStart !== undefined)
			a._r0 = rangeend(o.rangeStart);
		if (o.rangeEnd !== undefined)
			a._r1 = rangeend(o.rangeEnd);
		if (opts && typeof opts === 'object' && opts.id !== undefined)
			a.id = str(opts.id);
		a.play();
		return a;
	}
	getAnimations() { return [...cssanims().filter((a) => a._el === this), ...(scriptanims.get(idof(this)) || [])]; }
	// (the page's view, not the screen: an element that fills the window it is in)
	requestFullscreen() {
		if (!this.isConnected)
			return Promise.reject(new TypeError("Failed to execute 'requestFullscreen' on 'Element': Element is not in a document."));
		if (N.now() - activated > 5000) {	// (HTML §6.4.1: a page does not take the view by itself)
			fire(this, 'fullscreenerror', {bubbles: true, composed: true});
			return Promise.reject(new TypeError("Failed to execute 'requestFullscreen' on 'Element': API can only be initiated by a user gesture."));
		}
		FULLSCREENS.push(this);
		N.setattr(idof(this), '\u0000fullscreen', String(++toplayers));
		return fullscreened(this);
	}
	webkitRequestFullscreen() { this.requestFullscreen().catch(() => {}); }
	setPointerCapture() {}
	releasePointerCapture() {}
	hasPointerCapture() { return false; }
	checkVisibility() { return N.box(idof(this))[0] !== 0; }
}

const RAWTEXT = new Set(['script', 'style', 'xmp', 'iframe', 'noembed', 'noframes', 'noscript', 'plaintext']);

// RCDATA's text: character references decoded, nothing else
function rcdata(v) {
	if (v.indexOf('&') < 0)
		return v;
	const nodes = N.parse('<textarea>' + v.replace(/<\/(textarea)/gi, '&lt;/$1') + '</textarea>');
	return nodes.length ? N.textof(nodes[0]) : v;
}

function rootel() {
	return firstel(N.first(1));
}

function firstel(c) {
	while (c && N.kind(c) !== ELEMENT)
		c = N.next(c);
	return c;
}

// the root and the body measure the viewport, as in standards mode
// CSSOM View's offsetParent: the nearest positioned ancestor (a td,
// th or table for an element that is not positioned itself), else the
// body; none for the root, the body, a fixed element or one with no box
function offsetparent(i) {
	if (!N.box(i)[0] || i === rootel() || N.name(i) === 'body')
		return 0;
	const pos = N.computed(i, 'position');
	if (pos === 'fixed')
		return 0;
	const own = pos !== 'static';
	for (let a = N.parent(i); a && N.kind(a) === ELEMENT; a = N.parent(a)) {
		if (N.name(a) === 'body')
			return a;
		if (N.computed(a, 'position') !== 'static')
			return a;
		if (!own && N.ns(a) === 0 && ['td', 'th', 'table'].includes(N.name(a)))
			return a;
	}
	const b = document.body;
	return b ? idof(b) : 0;
}

// offsetLeft (k 1) and offsetTop (2): from the offset parent's padding
// edge, in its content as it lies unscrolled; from the page for the body
function offsetpos(i, k) {
	const b = N.box(i);
	if (!b[0])
		return 0;
	const p = offsetparent(i);
	if (!p && k === 2 && N.computed(i, 'position') === 'fixed')
		return b[k] - N.viewport()[3];	// from the viewport's top, which it stays by
	if (!p || N.name(p) === 'body')
		return b[k];
	const pb = N.box(p);
	if (!pb[0])
		return b[k];
	const bw = parseFloat(N.computed(p, k === 1 ? 'border-left-width' : 'border-top-width')) || 0;
	const s = N.elscroll(p, 0, 0, false);
	return b[k] - pb[k] - bw + (s ? s[k - 1] : 0);
}

// clientWidth (k 3) and clientHeight (4): the padding box; the
// viewport's for the element that stands for it; none for an inline
function clientsize(i, k) {
	if (isviewportel(i))
		return N.viewport()[k - 3];
	const s = N.elscroll(i, 0, 0, false);
	return s ? s[k - 1] : 0;
}

// scrollWidth (3) and scrollHeight (4): that and what overflows it
function scrollsize(i, k) {
	const s = N.elscroll(isviewportel(i) ? rootel() : i, 0, 0, false);
	return s ? s[k + 1] : 0;
}

function clientedge(i, side) {
	return N.elscroll(i, 0, 0, false) && i !== rootel() ? Math.round(parseFloat(N.computed(i, 'border-' + side + '-width'))) || 0 : 0;
}

// the topmost element at a point of the viewport, as the tree root
// (the document, or a shadow root) sees it: what is in a shadow tree
// inside it is its host
function hitpoint(root, x, y) {
	const [w, h, sx, sy] = N.viewport();
	x = +x;
	y = +y;
	if (!(x >= 0 && y >= 0 && x <= w && y <= h))
		return 0;
	let i = N.nodeat(Math.floor(x) + sx, Math.floor(y) + sy) || rootel();
	while (i && N.kind(i) !== ELEMENT)
		i = N.parent(i);
	for (let r; i && (r = treeroot(i)) !== root; ) {
		const sr = W[r];
		if (!(sr instanceof ShadowRoot))
			return 0;
		i = idof(sr._host);
	}
	return i;
}

function frompoint(root, x, y) {
	const i = hitpoint(root, x, y);
	return i ? wrap(i) : null;
}

// the same, then what it is in that is under the point too
function allfrompoint(root, x, y) {
	const a = [], [, , sx, sy] = N.viewport();
	for (let i = hitpoint(root, x, y); i && N.kind(i) === ELEMENT; i = N.parent(i)) {
		const r = N.rects(i);
		for (let k = 0; k + 3 < r.length; k += 4)
			if (i === rootel() || x + sx >= r[k] && x + sx < r[k] + r[k + 2] && y + sy >= r[k + 1] && y + sy < r[k + 1] + r[k + 3]) {
				a.push(wrap(i));
				break;
			}
	}
	return a;
}

function nodesof(list) {
	if (list.length === 1 && isnode(list[0]))
		return list[0];
	const f = N.create(DOCUMENT, '', 0);
	for (const n of list) {
		const c = isnode(n) ? idof(n) : textnode(str(n));
		if (N.parent(c))
			removenode(c);
		N.insert(f, c, 0);
	}
	return wrap(f);
}

function textnode(s) {
	const t = N.create(TEXT, '#text', 0);
	N.setdata(t, s);
	return t;
}

function adjacent(el, where, node) {
	const i = idof(el);
	switch (lower(str(where))) {
	case 'beforebegin':
		if (!N.parent(i))
			return null;
		insertnode(N.parent(i), node, i);
		break;
	case 'afterbegin':
		insertnode(i, node, N.first(i));
		break;
	case 'beforeend':
		insertnode(i, node, 0);
		break;
	case 'afterend':
		if (!N.parent(i))
			return null;
		insertnode(N.parent(i), node, N.next(i));
		break;
	default:
		throw domerr('SyntaxError', "The value provided ('" + where + "') is not one of 'beforeBegin', 'afterBegin', 'beforeEnd', or 'afterEnd'.");
	}
	return node;
}

// a compound of a tag, an id and classes, which needs no selector engine
// a compound of a tag, an id and classes, which needs no selector engine
const SIMPLESEL = /^\s*([a-zA-Z][a-zA-Z0-9-]*|\*)?(?:#([a-zA-Z_][\w-]*))?((?:\.[a-zA-Z_][\w-]*)*)\s*$/;

// the elements under i a simple compound selects, in document order; null if not simple
function simplesel(i, sel) {
	const m = SIMPLESEL.exec(sel);
	if (!m || !(m[1] || m[2] || m[3]) || m[1] && lower(m[1]) !== m[1])	// (an SVG element's name in mixed case: the engine's)
		return null;
	const tag = m[1] && m[1] !== '*' ? lower(m[1]) : null, id = m[2], classes = m[3] ? m[3].slice(1).split('.') : null;
	let cands;
	if (id !== undefined) {
		const e = N.descendants(i, 'id', id);
		cands = e ? [e] : [];
	} else if (classes)
		cands = N.descendants(i, 'class', classes.join(' '));
	else
		return N.descendants(i, 'name', tag || '*');
	const r = [];
	for (const e of cands) {
		if (tag && N.name(e) !== tag && !(N.ns(e) !== 0 && lower(N.name(e)) === tag))
			continue;
		if (id !== undefined && classes) {
			const cl = ' ' + (N.attr(e, 'class') || '').replace(/[\t\n\f\r]/g, ' ') + ' ';
			if (!classes.every((c) => cl.indexOf(' ' + c + ' ') >= 0))
				continue;
		}
		r.push(e);
	}
	return r;
}

// a selector list's top-level parts, and each part's last compound
function selparts(sel) {
	const parts = [];
	let depth = 0, q = '', start = 0, last = 0;
	for (let k = 0; k < sel.length; k++) {
		const c = sel[k];
		if (q) {
			if (c === '\\')
				k++;
			else if (c === q)
				q = '';
			continue;
		}
		if (c === '"' || c === "'")
			q = c;
		else if (c === '(' || c === '[')
			depth++;
		else if (c === ')' || c === ']')
			depth--;
		else if (depth === 0 && c === ',') {
			parts.push([sel.slice(start, k), sel.slice(last, k)]);
			start = last = k + 1;
		} else if (depth === 0 && (c === ' ' || c === '>' || c === '+' || c === '~' || c === '\t' || c === '\n')) {
			if (sel.slice(k + 1).trim() !== '')
				last = k + 1;
		}
	}
	parts.push([sel.slice(start), sel.slice(last)]);
	return parts;
}

function select(i, sel, all) {
	sel = str(sel);
	const fast = simplesel(i, sel);
	if (fast !== null)
		return all ? fast : (fast[0] || 0);
	// right to left: the candidates the last compound of each part
	// selects, matched whole; parts with no simple last compound go to
	// the host's selector engine
	const parts = selparts(sel);
	let cand = [];
	for (const [part, lastc] of parts) {
		const c = simplesel(i, lastc.trim().replace(/^[>+~]\s*/, ''));
		if (c === null)
			return selectall(i, sel, all);
		for (const e of c)
			cand.push(e);
	}
	const hits = [];
	for (const e of cand) {
		const r = N.match(e, sel, i);
		if (r < 0)
			throw domerr('SyntaxError', "'" + sel + "' is not a valid selector.");
		if (r > 0)
			hits.push(e);
	}
	if (parts.length > 1 && hits.length > 1) {
		// several parts: back into document order, once each
		const want = new Set(hits);
		const ordered = [];
		for (const e of N.descendants(i, 'name', '*'))
			if (want.has(e))
				ordered.push(e);
		return all ? ordered : ordered[0];
	}
	return all ? hits : (hits[0] || 0);
}

function selectall(i, sel, all) {
	const r = N.select(i, sel, all);
	if (r === null)
		throw domerr('SyntaxError', "'" + sel + "' is not a valid selector.");
	return r;
}

// scope: the element :scope is, the one asked (closest() asks its ancestors)
function matches(i, sel, scope = i) {
	const r = N.match(i, str(sel), scope);
	if (r < 0)
		throw domerr('SyntaxError', "'" + sel + "' is not a valid selector.");
	return r > 0;
}

// a template's content: its children, moved into a fragment of their own
const TEMPLATES = new Map(), CONTENTS = new Set();
const TEMPLATEOF = new Map();	// a template's content to it

function templatecontent(i) {
	let f = TEMPLATES.get(i);
	if (f === undefined) {
		f = N.create(DOCUMENT, '', 0);
		for (const c of N.children(i, false)) {
			N.remove(c);
			N.insert(f, c, 0);
		}
		TEMPLATES.set(i, f);
		CONTENTS.add(f);
		TEMPLATEOF.set(f, i);
	}
	return f;
}

function templateholder(i) {
	return N.name(i) === 'template' && N.ns(i) === 0 ? templatecontent(i) : i;
}

class DOMRectReadOnly {
	constructor(x = 0, y = 0, width = 0, height = 0) {
		hidden(this, {_x: +x, _y: +y, _w: +width, _h: +height});
	}
	get x() { return this._x; }
	get y() { return this._y; }
	get width() { return this._w; }
	get height() { return this._h; }
	get top() { return Math.min(this._y, this._y + this._h); }
	get left() { return Math.min(this._x, this._x + this._w); }
	get bottom() { return Math.max(this._y, this._y + this._h); }
	get right() { return Math.max(this._x, this._x + this._w); }
	toJSON() {
		return {x: this.x, y: this.y, width: this.width, height: this.height, top: this.top,
			left: this.left, bottom: this.bottom, right: this.right};
	}
	static fromRect(r = {}) { return new this(r.x, r.y, r.width, r.height); }
}

class DOMRect extends DOMRectReadOnly {
	get x() { return this._x; }
	set x(v) { this._x = +v; }
	get y() { return this._y; }
	set y(v) { this._y = +v; }
	get width() { return this._w; }
	set width(v) { this._w = +v; }
	get height() { return this._h; }
	set height(v) { this._h = +v; }
}

// ---- style sheets ----
//
// A <style>'s sheet is its text, split into rules; a rule inserted or
// deleted is written back into the text, which the host's styles read.
// A <link>'s sheet has no rules script may see; one made with new is
// not applied.

class CSSRule {
	constructor(key, text, sheet) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_t: text, _sheet: sheet});
	}
	get cssText() { return this._t; }
	get parentStyleSheet() { return this._sheet; }
	get parentRule() { return null; }
	get type() { return /^\s*@media/i.test(this._t) ? 4 : /^\s*@import/i.test(this._t) ? 3 : /^\s*@font-face/i.test(this._t) ? 5 : /^\s*@keyframes/i.test(this._t) ? 7 : 1; }
	get selectorText() { const k = this._t.indexOf('{'); return k < 0 ? '' : this._t.slice(0, k).trim(); }
	set selectorText(v) {
		v = str(v).trim();
		const k = this._t.indexOf('{');
		if (k < 0 || v === '' || /[{};]/.test(v) || /^\s*@/.test(this._t))
			return;
		try { document.createDocumentFragment().querySelector(v); } catch (e) { return; }
		this._t = v + ' ' + this._t.slice(k);
		if (this._sheet)
			this._sheet._write();
	}
	get style() {
		const k = this._t.indexOf('{'), e = this._t.lastIndexOf('}');
		const rule = this;
		return styledecl({readonly: false, decls: () => parsedecls(k < 0 ? '' : rule._t.slice(k + 1, e < 0 ? undefined : e)),
			save: (m) => { rule._t = rule.selectorText + ' { ' + unparsedecls(m) + ' }'; if (rule._sheet) rule._sheet._write(); }});
	}
}
class CSSStyleRule extends CSSRule {}
class CSSMediaRule extends CSSRule {}

// @counter-style (Counter Styles 3 §9): a descriptor set to what is not
// one is left as it was
const CSSYM = '(?:"(?:[^"\\\\\\n]|\\\\.)*"|\'(?:[^\'\\\\\\n]|\\\\.)*\'|-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*)';
const CSNUM = '[-+]?\\d+', CSNAT = '\\+?\\d+';
const csmatch = (v, re) => new RegExp('^\\s*(?:' + re + ')\\s*$', 'i').test(v);
const CSKINDS = {
	system: 'cyclic|numeric|alphabetic|symbolic|additive|fixed(?:\\s+' + CSNUM + ')?|extends\\s+(?!none\\s*$)-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*',
	negative: CSSYM + '(?:\\s*' + CSSYM + ')?',
	prefix: CSSYM,
	suffix: CSSYM,
	range: 'auto|(?:infinite|' + CSNUM + ')\\s+(?:infinite|' + CSNUM + ')(?:\\s*,\\s*(?:infinite|' + CSNUM + ')\\s+(?:infinite|' + CSNUM + '))*',
	pad: CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT,
	fallback: '(?!none\\s*$)-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*',
	symbols: CSSYM + '(?:\\s*' + CSSYM + ')*',
	'additive-symbols': '(?:' + CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT + ')(?:\\s*,\\s*(?:' + CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT + '))*',
	'speak-as': 'auto|bullets|numbers|words|spell-out|-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*',
};

class CSSCounterStyleRule extends CSSRule {
	get type() { return 11; }
	get name() {
		const m = /^\s*@counter-style\s+([^\s{]+)/i.exec(this._t);
		return m ? m[1] : '';
	}
	set name(v) {
		v = String(v);
		if (!csmatch(v, '-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*') ||
		    /^(none|decimal|disc|square|circle|disclosure-open|disclosure-closed|initial|inherit|unset|revert|revert-layer|default)$/i.test(v))
			return;
		this._save(this._decls(), v);
	}
	_decls() {
		const k = this._t.indexOf('{'), e = this._t.lastIndexOf('}'), m = new Map();
		if (k < 0)
			return m;
		const re = /([-\w]+)\s*:\s*((?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[^;"'])*)(?:;|$)/g;
		const body = this._t.slice(k + 1, e < 0 ? undefined : e).replace(/\/\*[^]*?\*\//g, ' ');
		for (let d; (d = re.exec(body)) !== null;) {
			const n = d[1].toLowerCase();
			if (CSKINDS[n] !== undefined && csmatch(d[2], CSKINDS[n])) {
				m.delete(n);
				m.set(n, d[2].trim());
			}
		}
		return m;
	}
	_save(m, name) {
		this._t = '@counter-style ' + name + ' { ' + [...m].map(([k, v]) => k + ': ' + v + ';').join(' ') + ' }';
		if (this._sheet)
			this._sheet._write();
	}
	_get(n) { return this._decls().get(n) || ''; }
	_set(n, v) {
		v = String(v).trim();
		const m = this._decls(), kind = (m.get('system') || 'symbolic').split(/\s+/)[0].toLowerCase();
		if (!csmatch(v, CSKINDS[n]))
			return;
		if (n === 'system' && v.split(/\s+/)[0].toLowerCase() !== kind)
			return;	// (which algorithm it is stays)
		if (n === 'symbols' && (kind === 'numeric' || kind === 'alphabetic') && v.match(new RegExp(CSSYM, 'gi')).length < 2)
			return;
		if ((n === 'symbols' || n === 'additive-symbols') && kind === 'extends')
			return;
		if (n === 'additive-symbols') {
			const w = v.replace(new RegExp(CSSYM, 'gi'), ' ').split(',').map(Number);
			if (w.some((x, i) => i > 0 && x >= w[i - 1]))
				return;
		}
		if (n === 'range' && v.toLowerCase() !== 'auto' && v.split(',').some((r) => {
			const [a, b] = r.trim().split(/\s+/);
			return /\d/.test(a) && /\d/.test(b) && +a > +b;
		}))
			return;
		m.set(n, v);
		this._save(m, this.name);
	}
	get cssText() {
		return '@counter-style ' + this.name + ' { ' + [...this._decls()].map(([k, v]) => k + ': ' + v + '; ').join('') + '}';
	}
}
for (const n of Object.keys(CSKINDS))
	Object.defineProperty(CSSCounterStyleRule.prototype, n.replace(/-(.)/, (x, c) => c.toUpperCase()), {
		get() { return this._get(n); },
		set(v) { this._set(n, v); }, configurable: true, enumerable: true});

// @page and its margin boxes (CSSOM 1 §6.4.6)
class CSSMarginRule extends CSSRule {
	get type() { return 9; }
	get name() { return this.selectorText.slice(1).toLowerCase(); }
	get parentRule() { return this._in || null; }
	get selectorText() { const k = this._t.indexOf('{'); return k < 0 ? '' : this._t.slice(0, k).trim(); }
}
class CSSPageRule extends CSSRule {
	get type() { return 6; }
	_parts() {	// its declarations and its margin boxes
		if (this._of !== this._t) {
			const k = this._t.indexOf('{'), e = this._t.lastIndexOf('}');
			const rules = [], decls = [];
			for (const r of splitrules(k < 0 ? '' : this._t.slice(k + 1, e < 0 ? undefined : e) + ';')) {
				if (!/^@/.test(r)) {
					// (declarations before a margin box run on into it)
					const a = r.search(/@[-a-z]+\s*\{/i);
					decls.push(a < 0 ? r : r.slice(0, a));
					if (a < 0)
						continue;
					rules.push(r.slice(a));
				} else
					rules.push(r);
			}
			const own = (t) => {
				const m = new CSSMarginRule(KEY, t, {_write: () => this._join()});
				hidden(m, {_in: this});
				return m;
			};
			hidden(this, {_decls: decls.join(' ').replace(/;+/g, ';').replace(/^;$/, ''), _boxes: rules.map(own), _own: own, _of: this._t});
		}
		return this;
	}
	_join() {
		this._t = '@page ' + (this.selectorText ? this.selectorText + ' ' : '') + '{ ' + this._decls + (this._decls && !/;\s*$/.test(this._decls) ? ';' : '') + ' ' +
			this._boxes.map((b) => b._t).join(' ') + ' }';
		this._of = this._t;
		if (this._sheet)
			this._sheet._write();
	}
	get selectorText() {
		const m = /^\s*@page\s*([^{]*)/i.exec(this._t);
		return m ? m[1].trim() : '';
	}
	set selectorText(v) {
		v = str(v).trim();
		if (!/^(?:-?[a-z_][-\w]*)?(?::(?:first|left|right|blank))*(?:\s*,\s*(?:-?[a-z_][-\w]*)?(?::(?:first|left|right|blank))*)*$/i.test(v))
			return;
		this._parts();
		this._t = '@page ' + v + ' {}';
		this._join();
	}
	get cssRules() {
		const r = this._parts()._boxes.slice();
		r.item = (k) => r[k] || null;
		return r;
	}
	insertRule(t, k = 0) {
		t = str(t).trim();
		const l = this._parts()._boxes;
		if (k > l.length)
			throw domerr('IndexSizeError', "Failed to execute 'insertRule' on 'CSSPageRule': The index provided is larger than the maximum index.");
		if (!/^@(?:(?:top|bottom)-(?:left-corner|left|center|right|right-corner)|(?:left|right)-(?:top|middle|bottom))\s*\{[^]*\}$/i.test(t))
			throw domerr('SyntaxError', "Failed to execute 'insertRule' on 'CSSPageRule': Failed to parse the rule '" + t + "'.");
		l.splice(k, 0, this._own(t));
		this._join();
		return k;
	}
	deleteRule(k) {
		const l = this._parts()._boxes;
		if (k >= l.length)
			throw domerr('IndexSizeError', "Failed to execute 'deleteRule' on 'CSSPageRule': The index provided is larger than the maximum index.");
		l.splice(k, 1);
		this._join();
	}
	get style() {
		return styledecl({readonly: false, decls: () => parsedecls(this._parts()._decls),
			save: (m) => { this._parts(); this._decls = unparsedecls(m); this._join(); }});
	}
}

const rulekind = (r) => /^\s*@page(?![-\w])/i.test(r) ? CSSPageRule : /^\s*@media/i.test(r) ? CSSMediaRule : /^\s*@counter-style/i.test(r) ? CSSCounterStyleRule : CSSStyleRule;

// a style sheet's text split into its rules at the top level
function splitrules(s) {
	const rules = [];
	let depth = 0, start = 0, q = '';
	for (let k = 0; k < s.length; k++) {
		const c = s[k];
		if (q) {
			if (c === '\\')
				k++;
			else if (c === q)
				q = '';
			continue;
		}
		if (c === '/' && s[k + 1] === '*') {
			const e = s.indexOf('*/', k + 2);
			k = e < 0 ? s.length : e + 1;
			continue;
		}
		if (c === '"' || c === "'")
			q = c;
		else if (c === '{')
			depth++;
		else if (c === '}') {
			if (--depth === 0) {
				rules.push(s.slice(start, k + 1).trim());
				start = k + 1;
			}
		} else if (c === ';' && depth === 0) {
			const r = s.slice(start, k + 1).trim();
			if (r)
				rules.push(r);
			start = k + 1;
		}
	}
	// a statement the sheet's end cut short: whole, as another may follow it
	const r = s.slice(start).trim();
	if (r[0] === '@' && !r.includes('{') && !/\/\*|\\$/.test(r))
		rules.push(r + q + ';');
	return rules.filter((r) => r !== '');
}

// A style element's sheet changed by its rules (insertRule, deleteRule,
// a rule's style) is written to the element's text, which is what the
// page reads.  Not at each change: a library that makes its styles as
// components are drawn inserts a rule at a time, hundreds in a task,
// and each wrote the whole sheet again and had it read back (BBC News:
// 600 rules, 16 MB of text joined and as much read and compared, the
// page's sheet parsed again whenever a script then asked where a box
// was).  Once, when the task's scripts are done, or before the page is
// asked for anything its styles decide or for an element's text
// (flushsheets, called by N's functions that ask).
const DIRTYSHEETS = new Set();
const sheettext = N.textof;	// (a sheet's own reading of its element: no flush)

function flushsheets() {
	if (DIRTYSHEETS.size === 0)
		return;
	const l = [...DIRTYSHEETS];
	DIRTYSHEETS.clear();
	for (const s of l)
		s._flush();
}

for (const k of ['box', 'rects', 'nodeat', 'computed', 'elscroll', 'image', 'scroll', 'textof', 'markup']) {
	const f = N[k];
	N[k] = function (...a) {
		if (DIRTYSHEETS.size !== 0)
			flushsheets();
		return f(...a);
	};
}

{
	const f = N.elscroll;
	N.elscroll = function (i, x, y, set, to) {
		if (!set)
			return f(i, x, y, false);
		const was = f(i, 0, 0, false), now = f(i, x, y, true, to || 0);
		if (was && now && (was[0] !== now[0] || was[1] !== now[1]))
			wasscrolled(i);
		return now;
	};
}

class CSSStyleSheet {
	constructor(opts = {}) {
		hidden(this, {_owner: 0, _rules: [], _text: null, _dirty: false, _disabled: !!opts.disabled, _media: opts.media || ''});
	}
	_load() {
		if (!this._owner)
			return this._rules;
		if (N.name(this._owner) !== 'style')
			return [];
		if (this._dirty)
			return this._rules;	// (they are the sheet until they are written)
		const t = sheettext(this._owner);
		if (t !== this._text) {
			this._text = t;
			this._rules = splitrules(t).map((r) => new (rulekind(r))(KEY, r, this));
		}
		return this._rules;
	}
	_write() {
		if (!this._owner) {
			// a constructed sheet: to those that adopted it again
			for (const r of ADOPTERS.get(this) || [])
				pushadopted(r);
			return;
		}
		if (N.name(this._owner) !== 'style')
			return;
		if (!this._dirty) {
			this._dirty = true;
			DIRTYSHEETS.add(this);
			if (DIRTYSHEETS.size === 1)
				queueMicrotask(flushsheets);
		}
	}
	_flush() {
		this._dirty = false;
		if (!this._owner || N.name(this._owner) !== 'style')
			return;
		const t = this._rules.map((r) => r._t).join('\n');
		this._text = t;
		replaceall(this._owner, t === '' ? [] : [textnode(t)]);
	}
	get cssRules() {
		if (this._owner && N.name(this._owner) !== 'style')
			throw domerr('SecurityError', "Failed to read the 'cssRules' property from 'CSSStyleSheet': Cannot access rules");
		const r = this._load().slice();
		r.item = (k) => r[k] || null;
		return r;
	}
	get rules() { return this.cssRules; }
	get ownerNode() { return wrap(this._owner); }
	get ownerRule() { return null; }
	get parentStyleSheet() { return null; }
	get href() { return this._owner && N.name(this._owner) === 'link' ? resolve(N.attr(this._owner, 'href') || '') : null; }
	get title() { return this._owner ? N.attr(this._owner, 'title') : null; }
	get type() { return 'text/css'; }
	get media() { const m = this._owner ? N.attr(this._owner, 'media') || '' : this._media; const sh = this; return {
		get mediaText() { return m; }, set mediaText(v) { sh.media = v; },
		get length() { return m ? m.split(',').length : 0; }, item: (k) => m ? m.split(',').map((q) => q.trim())[k | 0] || null : null,
		appendMedium(q) { sh.media = m ? m + ', ' + str(q) : str(q); }, toString() { return m; }}; }
	set media(v) {
		if (this._owner)
			setattr(this._owner, 'media', str(v));
		else {
			this._media = str(v);
			this._write();
		}
	}
	get disabled() { return this._owner ? N.attr(this._owner, 'disabled') !== null : this._disabled; }
	set disabled(v) {
		this._disabled = !!v;
		// an element's sheet: the attribute the engine reads beside its text
		if (this._owner) {
			if (this._disabled)
				setattr(this._owner, 'disabled', '');
			else
				delattr(this._owner, 'disabled');
		}
		if (!this._owner)
			for (const r of ADOPTERS.get(this) || [])
				pushadopted(r);
	}
	insertRule(rule, index = 0) {
		const rules = this._load();
		index = index >>> 0;
		if (index > rules.length)
			throw domerr('IndexSizeError', "Failed to execute 'insertRule' on 'CSSStyleSheet': The index provided (" + index + ') is larger than the maximum index (' + rules.length + ').');
		rule = str(rule).trim();
		if (!/^[^{}]*\{[^]*\}$/.test(rule) && !/^@(import|charset|namespace|layer)\b/i.test(rule))
			throw domerr('SyntaxError', "Failed to execute 'insertRule' on 'CSSStyleSheet': Failed to parse the rule '" + rule + "'.");
		rules.splice(index, 0, new (rulekind(rule))(KEY, rule, this));
		this._write();
		return index;
	}
	deleteRule(index) {
		const rules = this._load();
		index = index >>> 0;
		if (index >= rules.length)
			throw domerr('IndexSizeError', "Failed to execute 'deleteRule' on 'CSSStyleSheet': The index provided (" + index + ') is larger than the maximum index (' + (rules.length - 1) + ').');
		rules.splice(index, 1);
		this._write();
	}
	addRule(sel = 'undefined', style = 'undefined', index) {
		this.insertRule(sel + ' { ' + style + ' }', index === undefined ? this._load().length : index);
		return -1;
	}
	removeRule(index = 0) { this.deleteRule(index); }
	replaceSync(text) {
		this._rules = splitrules(str(text)).map((r) => new CSSStyleRule(KEY, r, this));
		this._write();
	}
	replace(text) {
		try {
			this.replaceSync(text);
			return Promise.resolve(this);
		} catch (x) {
			return Promise.reject(x);
		}
	}
}

const SHEETS = new Map();

// adopted style sheets (CSSOM §6.1.1): by root (the document's node, or a
// shadow root's), the constructed sheets it has adopted; by sheet, the
// roots that have
const ADOPTED = new Map(), ADOPTERS = new Map();

const REGISTERED = new Map();

function pushadopted(root) {
	const l = ADOPTED.get(root) || [];
	const t = l.filter((sh) => !sh._disabled).map((sh) => sh._rules.map((r) => r._t).join('\n'));
	if (root === 1 && FACES.size !== 0)
		t.push([...FACES].map((f) => f._rule()).join('\n'));	// document.fonts.add's
	if (root === 1 && REGISTERED.size !== 0)
		t.push([...REGISTERED.values()].join('\n'));	// CSS.registerProperty's
	N.adopt(root, t);
}

function adoptedget(root) {
	// an array the page may change in place, as it is an ObservableArray
	const a = (ADOPTED.get(root) || []).slice();
	return new Proxy(a, {
		set(t, k, v) {
			t[k] = v;
			adoptedset(root, t, true);
			return true;
		},
		deleteProperty(t, k) {
			delete t[k];
			adoptedset(root, t, true);
			return true;
		},
	});
}

function adoptedset(root, v, quiet) {
	const l = [];
	for (const sh of v || []) {
		if (sh === undefined && quiet)
			continue;
		if (!(sh instanceof CSSStyleSheet) || sh._owner)
			throw domerr('NotAllowedError', "Failed to set the 'adoptedStyleSheets' property: Sharing constructed stylesheets in multiple documents is not allowed");
		l.push(sh);
	}
	for (const sh of ADOPTED.get(root) || []) {
		const s = ADOPTERS.get(sh);
		if (s)
			s.delete(root);
	}
	for (const sh of l) {
		let s = ADOPTERS.get(sh);
		if (!s)
			ADOPTERS.set(sh, s = new Set());
		s.add(root);
	}
	ADOPTED.set(root, l);
	pushadopted(root);
}

function stylesheet(i) {
	let sh = SHEETS.get(i);
	if (!sh) {
		sh = new CSSStyleSheet();
		sh._owner = i;
		SHEETS.set(i, sh);
	}
	return sh;
}

// ---- geometry: DOMPoint and DOMMatrix (column-major m11..m44, as the
// Geometry Interfaces have them) ----

class DOMPointReadOnly {
	constructor(x = 0, y = 0, z = 0, w = 1) {
		hidden(this, {_x: +x, _y: +y, _z: +z, _w: +w});
	}
	get x() { return this._x; }
	get y() { return this._y; }
	get z() { return this._z; }
	get w() { return this._w; }
	matrixTransform(m) { return DOMMatrixReadOnly.fromMatrix(m).transformPoint(this); }
	toJSON() { return {x: this._x, y: this._y, z: this._z, w: this._w}; }
	static fromPoint(p = {}) { return new this(p.x, p.y, p.z, p.w === undefined ? 1 : p.w); }
}

class DOMPoint extends DOMPointReadOnly {
	get x() { return this._x; }
	set x(v) { this._x = +v; }
	get y() { return this._y; }
	set y(v) { this._y = +v; }
	get z() { return this._z; }
	set z(v) { this._z = +v; }
	get w() { return this._w; }
	set w(v) { this._w = +v; }
}

const MKEYS = ['m11', 'm12', 'm13', 'm14', 'm21', 'm22', 'm23', 'm24', 'm31', 'm32', 'm33', 'm34', 'm41', 'm42', 'm43', 'm44'];

function mparse(s) {
	s = str(s).trim();
	if (s === '' || s === 'none')
		return [1, 0, 0, 1, 0, 0];
	let m = /^matrix\(([^)]*)\)$/.exec(s) || /^matrix3d\(([^)]*)\)$/.exec(s);
	if (!m)
		throw new SyntaxError("Failed to parse '" + s + "' as a transform list");
	const v = m[1].split(',').map(Number);
	if (v.length !== 6 && v.length !== 16 || v.some((x) => x !== x))
		throw new SyntaxError("Failed to parse '" + s + "' as a transform list");
	return v;
}

class DOMMatrixReadOnly {
	constructor(init) {
		let v = init === undefined ? [1, 0, 0, 1, 0, 0] : typeof init === 'string' ? mparse(init) : Array.from(init, Number);
		const m = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
		let is2d = true;
		if (v.length === 6) {
			m[0] = v[0]; m[1] = v[1]; m[4] = v[2]; m[5] = v[3]; m[12] = v[4]; m[13] = v[5];
		} else if (v.length === 16) {
			for (let k = 0; k < 16; k++)
				m[k] = v[k];
			is2d = false;
		} else
			throw new TypeError("Failed to construct 'DOMMatrix': The sequence must contain 6 elements for a 2D matrix or 16 elements for a 3D matrix.");
		hidden(this, {_m: m, _2d: is2d});
	}
	static fromMatrix(o = {}) {
		if (o instanceof DOMMatrixReadOnly)
			return new this(o._m);
		const r = new this();
		const m = r._m;
		m[0] = o.m11 ?? o.a ?? 1; m[1] = o.m12 ?? o.b ?? 0; m[4] = o.m21 ?? o.c ?? 0; m[5] = o.m22 ?? o.d ?? 1;
		m[12] = o.m41 ?? o.e ?? 0; m[13] = o.m42 ?? o.f ?? 0;
		return r;
	}
	static fromFloat32Array(a) { return new this(Array.from(a)); }
	static fromFloat64Array(a) { return new this(Array.from(a)); }
	get a() { return this._m[0]; }
	get b() { return this._m[1]; }
	get c() { return this._m[4]; }
	get d() { return this._m[5]; }
	get e() { return this._m[12]; }
	get f() { return this._m[13]; }
	get is2D() { return this._2d; }
	get isIdentity() { return this._m.every((x, k) => x === (k % 5 === 0 ? 1 : 0)); }
	_mul(o) {
		const a = this._m, b = o._m, r = new Array(16);
		for (let i = 0; i < 4; i++)
			for (let j = 0; j < 4; j++) {
				let x = 0;
				for (let k = 0; k < 4; k++)
					x += a[k * 4 + j] * b[i * 4 + k];
				r[i * 4 + j] = x;
			}
		const m = new DOMMatrix(r);
		m._2d = this._2d && o._2d;
		return m;
	}
	multiply(o) { return this._mul(DOMMatrixReadOnly.fromMatrix(o)); }
	translate(tx = 0, ty = 0, tz = 0) {
		const t = new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, +tx, +ty, +tz, 1]);
		t._2d = tz === 0;
		return this._mul(t);
	}
	scale(sx = 1, sy = sx, sz = 1, ox = 0, oy = 0, oz = 0) {
		const s = new DOMMatrix([+sx, 0, 0, 0, 0, +sy, 0, 0, 0, 0, +sz, 0, 0, 0, 0, 1]);
		s._2d = sz === 1;
		return this.translate(ox, oy, oz)._mul(s).translate(-ox, -oy, -oz);
	}
	rotate(rx = 0, ry, rz) {
		if (ry === undefined && rz === undefined) {
			rz = rx;
			rx = ry = 0;
		}
		const r = (deg) => deg * Math.PI / 180;
		let m = new DOMMatrix(this._m);
		m._2d = this._2d;
		const rot = (ax, deg) => {
			const c = Math.cos(r(deg)), s = Math.sin(r(deg));
			const v = ax === 'z' ? [c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1] :
				ax === 'x' ? [1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1] :
				[c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1];
			const t = new DOMMatrix(v);
			t._2d = ax === 'z';
			return t;
		};
		if (+rz)
			m = m._mul(rot('z', +rz));
		if (+ry)
			m = m._mul(rot('y', +ry));
		if (+rx)
			m = m._mul(rot('x', +rx));
		return m;
	}
	inverse() {
		const m = this._m;
		if (this._2d) {
			const det = m[0] * m[5] - m[1] * m[4];
			if (!det)
				return new DOMMatrix([NaN, NaN, NaN, NaN, NaN, NaN]);
			return new DOMMatrix([m[5] / det, -m[1] / det, -m[4] / det, m[0] / det,
				(m[4] * m[13] - m[5] * m[12]) / det, (m[1] * m[12] - m[0] * m[13]) / det]);
		}
		// a general 4x4 inverse by cofactors
		const inv = new Array(16);
		inv[0] = m[5]*m[10]*m[15]-m[5]*m[11]*m[14]-m[9]*m[6]*m[15]+m[9]*m[7]*m[14]+m[13]*m[6]*m[11]-m[13]*m[7]*m[10];
		inv[4] = -m[4]*m[10]*m[15]+m[4]*m[11]*m[14]+m[8]*m[6]*m[15]-m[8]*m[7]*m[14]-m[12]*m[6]*m[11]+m[12]*m[7]*m[10];
		inv[8] = m[4]*m[9]*m[15]-m[4]*m[11]*m[13]-m[8]*m[5]*m[15]+m[8]*m[7]*m[13]+m[12]*m[5]*m[11]-m[12]*m[7]*m[9];
		inv[12] = -m[4]*m[9]*m[14]+m[4]*m[10]*m[13]+m[8]*m[5]*m[14]-m[8]*m[6]*m[13]-m[12]*m[5]*m[10]+m[12]*m[6]*m[9];
		inv[1] = -m[1]*m[10]*m[15]+m[1]*m[11]*m[14]+m[9]*m[2]*m[15]-m[9]*m[3]*m[14]-m[13]*m[2]*m[11]+m[13]*m[3]*m[10];
		inv[5] = m[0]*m[10]*m[15]-m[0]*m[11]*m[14]-m[8]*m[2]*m[15]+m[8]*m[3]*m[14]+m[12]*m[2]*m[11]-m[12]*m[3]*m[10];
		inv[9] = -m[0]*m[9]*m[15]+m[0]*m[11]*m[13]+m[8]*m[1]*m[15]-m[8]*m[3]*m[13]-m[12]*m[1]*m[11]+m[12]*m[3]*m[9];
		inv[13] = m[0]*m[9]*m[14]-m[0]*m[10]*m[13]-m[8]*m[1]*m[14]+m[8]*m[2]*m[13]+m[12]*m[1]*m[10]-m[12]*m[2]*m[9];
		inv[2] = m[1]*m[6]*m[15]-m[1]*m[7]*m[14]-m[5]*m[2]*m[15]+m[5]*m[3]*m[14]+m[13]*m[2]*m[7]-m[13]*m[3]*m[6];
		inv[6] = -m[0]*m[6]*m[15]+m[0]*m[7]*m[14]+m[4]*m[2]*m[15]-m[4]*m[3]*m[14]-m[12]*m[2]*m[7]+m[12]*m[3]*m[6];
		inv[10] = m[0]*m[5]*m[15]-m[0]*m[7]*m[13]-m[4]*m[1]*m[15]+m[4]*m[3]*m[13]+m[12]*m[1]*m[7]-m[12]*m[3]*m[5];
		inv[14] = -m[0]*m[5]*m[14]+m[0]*m[6]*m[13]+m[4]*m[1]*m[14]-m[4]*m[2]*m[13]-m[12]*m[1]*m[6]+m[12]*m[2]*m[5];
		inv[3] = -m[1]*m[6]*m[11]+m[1]*m[7]*m[10]+m[5]*m[2]*m[11]-m[5]*m[3]*m[10]-m[9]*m[2]*m[7]+m[9]*m[3]*m[6];
		inv[7] = m[0]*m[6]*m[11]-m[0]*m[7]*m[10]-m[4]*m[2]*m[11]+m[4]*m[3]*m[10]+m[8]*m[2]*m[7]-m[8]*m[3]*m[6];
		inv[11] = -m[0]*m[5]*m[11]+m[0]*m[7]*m[9]+m[4]*m[1]*m[11]-m[4]*m[3]*m[9]-m[8]*m[1]*m[7]+m[8]*m[3]*m[5];
		inv[15] = m[0]*m[5]*m[10]-m[0]*m[6]*m[9]-m[4]*m[1]*m[10]+m[4]*m[2]*m[9]+m[8]*m[1]*m[6]-m[8]*m[2]*m[5];
		const det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
		return new DOMMatrix(inv.map((x) => det ? x / det : NaN));
	}
	transformPoint(p = {}) {
		const m = this._m, x = p.x || 0, y = p.y || 0, z = p.z || 0, w = p.w === undefined ? 1 : p.w;
		return new DOMPoint(m[0] * x + m[4] * y + m[8] * z + m[12] * w, m[1] * x + m[5] * y + m[9] * z + m[13] * w,
			m[2] * x + m[6] * y + m[10] * z + m[14] * w, m[3] * x + m[7] * y + m[11] * z + m[15] * w);
	}
	flipX() { return this.scale(-1, 1); }
	flipY() { return this.scale(1, -1); }
	toFloat32Array() { return new Float32Array(this._m); }
	toFloat64Array() { return new Float64Array(this._m); }
	toString() {
		const m = this._m;
		return this._2d ? 'matrix(' + [m[0], m[1], m[4], m[5], m[12], m[13]].join(', ') + ')' : 'matrix3d(' + m.join(', ') + ')';
	}
	toJSON() {
		const o = {a: this.a, b: this.b, c: this.c, d: this.d, e: this.e, f: this.f, is2D: this._2d, isIdentity: this.isIdentity};
		MKEYS.forEach((k, i) => { o[k] = this._m[i]; });
		return o;
	}
}
MKEYS.forEach((k, i) => defineProperty(DOMMatrixReadOnly.prototype, k, {get() { return this._m[i]; }, configurable: true}));

class DOMMatrix extends DOMMatrixReadOnly {
	multiplySelf(o) { this._m = this.multiply(o)._m; return this; }
	preMultiplySelf(o) { this._m = DOMMatrixReadOnly.fromMatrix(o)._mul(this)._m; return this; }
	translateSelf(x, y, z) { const r = this.translate(x, y, z); this._m = r._m; this._2d = r._2d; return this; }
	scaleSelf(...a) { const r = this.scale(...a); this._m = r._m; this._2d = r._2d; return this; }
	rotateSelf(...a) { const r = this.rotate(...a); this._m = r._m; this._2d = r._2d; return this; }
	invertSelf() { this._m = this.inverse()._m; return this; }
	setMatrixValue(s) { const r = new DOMMatrix(str(s)); this._m = r._m; this._2d = r._2d; return this; }
}
for (const [k, i] of [['a', 0], ['b', 1], ['c', 4], ['d', 5], ['e', 12], ['f', 13]].concat(MKEYS.map((k, i) => [k, i])))
	defineProperty(DOMMatrix.prototype, k, {get() { return this._m[i]; }, set(v) { this._m[i] = +v; }, configurable: true});

// ---- inline style and dataset ----

// a declaration block's declarations: cut at each ; that is not in a
// string, a bracket or a comment, the last closed where it ends
function declpieces(s) {
	if (!/["'[{\\]|\/\*/.test(s)) {
		const l = s.split(';');
		if (l.every(evenparens))
			return l;
	}
	const r = [], open = [];
	let from = 0;
	for (let i = 0; i < s.length; i++) {
		const c = s[i];
		if (c === '\\')
			i++;
		else if (c === '"' || c === "'") {
			for (i++; i < s.length && s[i] !== c; i++)
				if (s[i] === '\\')
					i++;
		} else if (c === '/' && s[i + 1] === '*') {
			const j = s.indexOf('*/', i + 2);
			i = j < 0 ? s.length : j + 1;
		} else if (c === '(' && /(?:^|[^\w-])url$/i.test(s.slice(Math.max(0, i - 4), i)) && !/^\s*["']/.test(s.slice(i + 1, i + 20))) {
			const j = s.indexOf(')', i);
			i = j < 0 ? s.length : j;
		} else if (c === '(' || c === '[' || c === '{')
			open.push(c === '(' ? ')' : c === '[' ? ']' : '}');
		else if (open.length && c === open[open.length - 1])
			open.pop();
		else if (c === ';' && !open.length) {
			r.push(s.slice(from, i));
			from = i + 1;
		}
	}
	const last = s.slice(from);
	r.push(closedvalue(last) ?? last);
	return r;
}
function parsedecls(s) {
	const m = new Map();
	if (!s)
		return m;
	for (const d of declpieces(s)) {
		const k = d.indexOf(':');
		if (k < 0)
			continue;
		const name = d.slice(0, k).trim().toLowerCase();
		let v = d.slice(k + 1).trim();
		let pri = '';
		const im = /\s*!\s*important$/i.exec(v);
		if (im) {
			v = v.slice(0, im.index);
			pri = 'important';
		}
		if (name)
			m.set(name, [v, pri]);
	}
	return m;
}

function unparsedecls(m) {
	let s = '';
	for (const [k, [v, pri]] of m)
		s += (s ? ' ' : '') + k + ': ' + v + (pri ? ' !important' : '') + ';';
	return s;
}

class CSSStyleDeclaration {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
}

function evenparens(v) {
	const i = v.indexOf('('), j = v.indexOf(')');
	return i < 0 ? j < 0 : i < j && v.split('(').length === v.split(')').length;
}

// a value as the parser leaves it: what is open at its end closed there,
// null for one that would end its declaration before it
// (as it is where it plainly closes what it opens: it may be megabytes)
function closedvalue(v) {
	if (!/[;"'[\]{}\\]|\/\*/.test(v) && evenparens(v))
		return v;
	const open = [];
	for (let i = 0; i < v.length; i++) {
		const c = v[i];
		if (c === '\\')
			i++;
		else if (c === '"' || c === "'") {
			for (i++; i < v.length && v[i] !== c; i++)
				if (v[i] === '\\')
					i++;
			if (i >= v.length)
				v += c;
		} else if (c === '/' && v[i + 1] === '*') {
			const j = v.indexOf('*/', i + 2);
			if (j < 0)
				return v.slice(0, i) + open.reverse().join('');
			i = j + 1;
		} else if (c === '(' && /(?:^|[^\w-])url$/i.test(v.slice(0, i)) && !/^\s*["']/.test(v.slice(i + 1))) {
			const j = v.indexOf(')', i);	// (it may have anything in it)
			if (j < 0)
				return v + ')' + open.reverse().join('');
			i = j;
		} else if (c === '(' || c === '[' || c === '{')
			open.push(c === '(' ? ')' : c === '[' ? ']' : '}');
		else if (c === ')' || c === ']' || c === '}') {
			if (open.pop() !== c)
				return null;
		} else if (c === ';' && !open.length)
			return null;
	}
	return v + open.reverse().join('');
}

const STYLEMETHODS = {
	getPropertyValue(o, name) {
		const d = o.decls().get(str(name).toLowerCase());
		return d ? d[0] : '';
	},
	getPropertyPriority(o, name) {
		const d = o.decls().get(str(name).toLowerCase());
		return d ? d[1] : '';
	},
	setProperty(o, name, v, pri = '') {
		if (o.readonly)
			throw domerr('NoModificationAllowedError', 'computed style is read-only');
		name = str(name).toLowerCase();
		const m = o.decls();
		if (v === null || v === undefined || str(v) === '')
			m.delete(name);
		else {
			v = closedvalue(str(v));
			if (v === null)
				return;
			m.set(name.startsWith('--') ? str(name) : name, [v, pri ? 'important' : '']);
		}
		o.save(m);
	},
	removeProperty(o, name) {
		if (o.readonly)
			throw domerr('NoModificationAllowedError', 'computed style is read-only');
		name = str(name).toLowerCase();
		const m = o.decls();
		const d = m.get(name);
		m.delete(name);
		o.save(m);
		return d ? d[0] : '';
	},
	item(o, k) {
		const keys = [...o.decls().keys()];
		return keys[k >>> 0] || '';
	},
};

// what this engine has no machinery for: it neither animates nor
// transitions, and keeps no vendor-prefixed properties, so a page asking
// whether it can (style.animationName !== undefined, 'transition' in style)
// is told no and takes its static path, instead of waiting for an
// animationend that never comes; one the page set itself still reads back
function absentprop(k) {
	return /^(animation|transition)|^(webkit|Webkit|moz|Moz|ms|O)[A-Z]|^-(webkit|moz|ms|o)-/.test(k);
}

function styledecl(o) {
	const target = new CSSStyleDeclaration(KEY);
	return new Proxy(target, {
		get(t, k, r) {
			if (typeof k === 'symbol')
				return k === Symbol.iterator ? function* () { yield* o.decls().keys(); } : undefined;
			if (k in STYLEMETHODS)
				return (...a) => STYLEMETHODS[k](o, ...a);
			if (k === 'cssText')
				return o.readonly ? '' : unparsedecls(o.decls());
			if (k === 'length')
				return o.decls().size;
			if (k === 'parentRule')
				return null;
			if (k === 'cssFloat')
				k = 'float';
			if (/^\d+$/.test(k))
				return STYLEMETHODS.item(o, +k);
			if (k === 'constructor')
				return CSSStyleDeclaration;
			if (k === 'toString')
				return () => '[object CSSStyleDeclaration]';
			if (absentprop(k) && !o.decls().has(kebab(k)))
				return undefined;
			return STYLEMETHODS.getPropertyValue(o, k.startsWith('--') ? k : kebab(k));
		},
		set(t, k, v) {
			if (typeof k === 'symbol')
				return true;
			if (o.readonly)
				return true;
			if (k === 'cssText') {
				o.save(parsedecls(str(v)));
				return true;
			}
			STYLEMETHODS.setProperty(o, k.startsWith('--') ? k : kebab(k), v);
			return true;
		},
		has(t, k) {
			return typeof k === 'string' && (k in STYLEMETHODS || k === 'cssText' || k === 'length' || CSSPROPS.has(k) || o.decls().has(kebab(k)));
		},
		ownKeys() {
			return [...o.decls().keys()].map((k, j) => String(j));
		},
		getOwnPropertyDescriptor(t, k) {
			if (/^\d+$/.test(k) && +k < o.decls().size)
				return {value: STYLEMETHODS.item(o, +k), enumerable: true, configurable: true, writable: false};
			return undefined;
		},
		getPrototypeOf() { return CSSStyleDeclaration.prototype; },
	});
}

const CSSPROPS = new Set(('alignContent alignItems alignSelf background backgroundColor ' +
	'backgroundImage border borderRadius bottom boxShadow boxSizing clear clip color columnGap content ' +
	'cursor display flex flexBasis flexDirection flexGrow flexShrink flexWrap float font fontFamily ' +
	'fontSize fontStyle fontWeight gap grid gridArea gridTemplateColumns height inset justifyContent ' +
	'left letterSpacing lineHeight listStyle margin marginBottom marginLeft marginRight marginTop ' +
	'maxHeight maxWidth minHeight minWidth objectFit opacity order outline overflow overflowX overflowY ' +
	'padding paddingBottom paddingLeft paddingRight paddingTop pointerEvents position right rowGap ' +
	'textAlign textDecoration textOverflow textTransform top transform userSelect ' +
	'verticalAlign visibility whiteSpace width wordBreak zIndex aspectRatio scrollBehavior').split(' '));

const STYLES = new Map();

function inlinestyle(i) {
	let s = STYLES.get(i);
	if (!s) {
		s = styledecl({
			readonly: false,
			decls: () => parsedecls(N.attr(i, 'style')),
			save: (m) => {
				const t = unparsedecls(m);
				if (t === '')
					delattr(i, 'style');
				else
					setattr(i, 'style', t);
			},
		});
		STYLES.set(i, s);
	}
	return s;
}

function computedstyle(i, pseudo) {
	if (RATED.size)
		rated();
	// of an element, or of its ::before and the like
	const m = pseudo === null || pseudo === undefined ? null : /^::?(before|after|marker|first-letter|first-line|placeholder|backdrop)$/i.exec(str(pseudo));
	const h = m || pseudo === null || pseudo === undefined ? null : /^::?(selection|target-text|highlight\([^() ]+\))$/i.exec(str(pseudo));
	if (m || h) {
		const pre = '::' + (m ? lower(m[1]) : h[1].replace(/^[^(]*/, lower)) + ' ';
		return computeddecl((name) => N.computed(i, pre + name));
	}
	if (/^::/.test(str(pseudo)))
		return computeddecl(() => '');
	return computeddecl((name) => N.computed(i, name));
}

function computeddecl(value) {
	const names = () => value('').split(' ').filter((x) => x);
	return styledecl({
		readonly: true,
		decls: () => ({
			get: (name) => [value(name), ''],
			has: (name) => value(name) !== '',
			keys: () => names()[Symbol.iterator](),
			get size() { return names().length; },
		}),
		save() {},
	});
}

const DATASETS = new Map();

function dataset(i) {
	let d = DATASETS.get(i);
	if (d)
		return d;
	const attr = (k) => 'data-' + str(k).replace(/[A-Z]/g, (c) => '-' + lower(c));
	const prop = (a) => a.slice(5).replace(/-([a-z])/g, (m, c) => upper(c));
	d = new Proxy({}, {
		get(t, k) {
			if (typeof k === 'symbol')
				return undefined;
			const v = N.attr(i, attr(k));
			return v === null ? undefined : v;
		},
		set(t, k, v) {
			if (typeof k === 'string')
				setattr(i, attr(k), str(v));
			return true;
		},
		deleteProperty(t, k) {
			if (typeof k === 'string')
				delattr(i, attr(k));
			return true;
		},
		has(t, k) {
			return typeof k === 'string' && N.attr(i, attr(k)) !== null;
		},
		ownKeys() {
			const a = N.attrs(i), r = [];
			for (let k = 0; k < a.length; k += 2)
				if (a[k].startsWith('data-'))
					r.push(prop(a[k]));
			return r;
		},
		getOwnPropertyDescriptor(t, k) {
			const v = typeof k === 'string' ? N.attr(i, attr(k)) : null;
			return v === null ? undefined : {value: v, writable: true, enumerable: true, configurable: true};
		},
	});
	DATASETS.set(i, d);
	return d;
}

// ---- HTML elements ----

let focused = 0;

class HTMLElement extends Element {
	constructor(key, i) {
		if (key === KEY) {
			super(KEY, i);
			return;
		}
		// a custom element's constructor, through new or an upgrade
		const def = CUSTOMBYCTOR.get(new.target);
		if (!def)
			throw new TypeError('Illegal constructor');
		const n = upgrading || N.create(ELEMENT, def.name, 0);
		upgrading = 0;
		super(KEY, n);
		W[n] = this;
	}
	get style() { return inlinestyle(idof(this)); }
	set style(v) { setattr(idof(this), 'style', str(v)); }
	get dataset() { return dataset(idof(this)); }
	get innerText() { return N.textof(idof(this)); }
	set innerText(v) { this.textContent = v; }
	get outerText() { return N.textof(idof(this)); }
	get hidden() { return N.attr(idof(this), 'hidden') !== null; }
	set hidden(v) { if (v) setattr(idof(this), 'hidden', ''); else delattr(idof(this), 'hidden'); }
	get tabIndex() {
		return intattr(idof(this), 'tabindex', -MAXINT - 1,
			['a', 'button', 'input', 'select', 'textarea'].includes(N.name(idof(this))) ? 0 : -1);
	}
	set tabIndex(v) { setattr(idof(this), 'tabindex', str(v | 0)); }
	get offsetWidth() { return N.box(idof(this))[3]; }
	get offsetHeight() { return N.box(idof(this))[4]; }
	get offsetTop() { return offsetpos(idof(this), 2); }
	get offsetLeft() { return offsetpos(idof(this), 1); }
	get offsetParent() { return wrap(offsetparent(idof(this))); }
	get contentEditable() { return N.attr(idof(this), 'contenteditable') || 'inherit'; }
	set contentEditable(v) { setattr(idof(this), 'contenteditable', str(v)); }
	get isContentEditable() { const v = N.attr(idof(this), 'contenteditable'); return v === '' || v === 'true'; }
	focus(o) {
		const old = focused, i = idof(this);
		if (old === i || !canfocus(i))
			return;
		focused = i;
		// a control the pointer focused is :focus and not :focus-visible
		// unless it takes text, as Chrome has it, nor is what a script
		// then focuses until a key is pressed (style.b reads the mark)
		if (old && N.attr(old, NORING) !== null)
			N.delattr(old, NORING);
		if (bypointer && !textentry(i))
			N.setattr(i, NORING, '');
		N.focus(i);
		showctlsel();
		if (old && W[old])
			fire(W[old], 'blur', {}, FocusEvent), fire(W[old], 'focusout', {bubbles: true}, FocusEvent);
		fire(this, 'focus', {}, FocusEvent);
		fire(this, 'focusin', {bubbles: true}, FocusEvent);
		if (!pointerfocus && focused === i && !(o && o.preventScroll))
			scrollinto(i, {block: 'center', inline: 'center'}, true);
	}
	blur() {
		if (focused === idof(this)) {
			focused = 0;
			N.focus(0);
			showctlsel();
			fire(this, 'blur', {}, FocusEvent);
			fire(this, 'focusout', {bubbles: true}, FocusEvent);
		}
	}
	click() {
		if (this.disabled)
			return;
		const ev = new MouseEvent('click', {bubbles: true, cancelable: true, composed: true});
		if (dispatch(this, ev))
			defaultaction(idof(this), null);
	}
	get draggable() {
		const i = idof(this), v = (N.attr(i, 'draggable') || '').toLowerCase();
		return v === 'true' || v !== 'false' && (N.name(i) === 'img' || N.name(i) === 'a' && N.attr(i, 'href') !== null);
	}
	set draggable(v) { setattr(idof(this), 'draggable', v ? 'true' : 'false'); }
	get spellcheck() { return !/^false$/i.test(N.attr(idof(this), 'spellcheck') || ''); }
	set spellcheck(v) { setattr(idof(this), 'spellcheck', v ? 'true' : 'false'); }
	// HTML §6.12: open is the browser's own state (the attribute
	// layout and :popover-open read), not one a page can set
	showPopover(o) {
		const i = idof(this);
		if (N.attr(i, 'popover') === null)
			throw new DOMException('not a popover', 'NotSupportedError');
		if (N.attr(i, '\u0000popover-open') === null) {
			if (o && o.source instanceof Element)	// its implicit anchor
				N.setattr(i, '\u0000popover-from', String(idof(o.source)));
			else
				N.delattr(i, '\u0000popover-from');
			N.setattr(i, '\u0000popover-open', String(++toplayers));
		}
	}
	hidePopover() {
		const i = idof(this);
		if (N.attr(i, 'popover') === null)
			throw new DOMException('not a popover', 'NotSupportedError');
		if (N.attr(i, '\u0000popover-open') !== null)
			N.delattr(i, '\u0000popover-open');
	}
	togglePopover(force) {
		const open = N.attr(idof(this), '\u0000popover-open') !== null;
		const want = force === undefined ? !open : !!force;
		if (want && !open)
			this.showPopover();
		else if (!want && open)
			this.hidePopover();
		return want;
	}
	attachInternals() {
		return {setFormValue() {}, setValidity() {}, checkValidity: () => true, reportValidity: () => true,
			states: new Set(), form: null, labels: []};
	}
}
handlerprops(HTMLElement.prototype, EVENTNAMES);
let activated = -Infinity;	// when a person last clicked or typed
const FULLSCREENS = [];	// elements made fullscreen, the last on top
function fullscreened(el) {
	return new Promise((done) => requestAnimationFrame(() => {
		fire(el.isConnected ? el : document, 'fullscreenchange', {bubbles: true, composed: true});
		done();
	}));
}
function fullscreenel() {
	while (FULLSCREENS.length && !FULLSCREENS[FULLSCREENS.length-1].isConnected)
		N.delattr(idof(FULLSCREENS.pop()), '\u0000fullscreen');
	return FULLSCREENS.length ? FULLSCREENS[FULLSCREENS.length-1] : null;
}
function leavefullscreen() {
	const el = fullscreenel();
	if (!el)
		return Promise.reject(new TypeError("Failed to execute 'exitFullscreen' on 'Document': Document not active"));
	FULLSCREENS.pop();
	if (!FULLSCREENS.includes(el))
		N.delattr(idof(el), '\u0000fullscreen');
	return fullscreened(el);
}
let toplayers = 0;	// popovers and modal dialogs opened: the top layer's order

// Reflected attributes (HTML §2.6.1): [property, attribute, kind, its
// default or description].  The kinds: s a string (z: null is the empty
// one), b boolean, u a URL, t a list of tokens, n a long, N one not
// negative, U an unsigned long, P one not zero, F one that is its default
// for zero, C one held to [default, least, most], D a double above zero,
// e enumerated: {k: its words, m: when missing, i: when none of them,
// c: other spellings, z: whether missing is null}.
const INTEGER = /^[ \t\n\f\r]*([-+]?\d+)/;
const REAL = /^[ \t\n\f\r]*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)/;
const MAXINT = 2147483647;
// an attribute's integer, or dflt if it has none from least to MAXINT
function intattr(i, attr, least, dflt) {
	const v = N.attr(i, attr), m = v === null ? null : INTEGER.exec(v);
	if (m === null)
		return dflt;
	const n = +m[1] + 0;
	return n < least || n > MAXINT ? dflt : n;
}
function urlattr(i, attr) {
	const v = N.attr(i, attr);
	if (v === null)
		return '';
	const u = parseurl(v.trim(), baseurl());
	return u ? serialize(u) : v;
}
const wellformed = (v) => str(v).toWellFormed();
const lowascii = (v) => v.replace(/[A-Z]/g, (c) => c.toLowerCase());
const TOKENLISTS = new WeakMap();	// element -> its lists by attribute
function tokenlist(el, attr) {
	let l = TOKENLISTS.get(el);
	if (!l)
		TOKENLISTS.set(el, l = {});
	return l[attr] ||= new DOMTokenList(KEY, idof(el), attr);
}
const toosmall = (prop, v) => domerr('IndexSizeError', "Failed to set the '" + prop + "' property: the value provided (" + v + ') is not one it may have.');
function reflect(C, list) {
	for (let [prop, a, kind, d] of list) {
		const attr = a || prop.toLowerCase();
		let get, set = function (v) { setattr(idof(this), attr, str(v)); };
		switch (kind) {
		case 'b':
			get = function () { return N.attr(idof(this), attr) !== null; };
			set = function (v) { if (v) setattr(idof(this), attr, ''); else delattr(idof(this), attr); };
			break;
		case 'n':
			get = function () { return intattr(idof(this), attr, -MAXINT - 1, d || 0); };
			set = function (v) { setattr(idof(this), attr, str(v | 0)); };
			break;
		case 'N':
			get = function () { return intattr(idof(this), attr, 0, d); };
			set = function (v) {
				if ((v |= 0) < 0)
					throw toosmall(prop, v);
				setattr(idof(this), attr, str(v));
			};
			break;
		case 'U': case 'P': case 'F':
			d = d || 0;
			get = function () { return intattr(idof(this), attr, kind === 'U' ? 0 : 1, d); };
			set = function (v) {
				v >>>= 0;
				if (v === 0 && kind === 'P')
					throw toosmall(prop, v);
				setattr(idof(this), attr, str(v > MAXINT || v === 0 && kind === 'F' ? d : v));
			};
			break;
		case 'C':
			get = function () {
				const v = N.attr(idof(this), attr), m = v === null ? null : INTEGER.exec(v), n = m === null ? -1 : +m[1] + 0;
				return n < 0 ? d[0] : Math.min(Math.max(n, d[1]), d[2]);
			};
			set = function (v) { v >>>= 0; setattr(idof(this), attr, str(v > MAXINT ? d[0] : v)); };
			break;
		case 'D':
			get = function () {
				const v = N.attr(idof(this), attr), m = v === null ? null : REAL.exec(v), n = m === null ? 0 : +m[1];
				return n > 0 && isFinite(n) ? n : d;
			};
			set = function (v) {
				if (!isFinite(v = +v))
					throw new TypeError("Failed to set the '" + prop + "' property: the value provided is not a finite number.");
				if (v > 0)
					setattr(idof(this), attr, str(v));
			};
			break;
		case 'u':
			get = function () { return urlattr(idof(this), attr); };
			set = function (v) { setattr(idof(this), attr, wellformed(v)); };
			break;
		case 't':
			get = function () { return tokenlist(this, attr); };
			break;
		case 'e': {
			const words = new Set(d.k), other = d.c || {}, i = d.i === undefined ? d.m || '' : d.i;
			get = function () {
				let v = N.attr(idof(this), attr);
				if (v === null)
					return d.z ? null : d.m || '';
				v = lowascii(v);
				return other[v] !== undefined ? other[v] : words.has(v) ? v : i;
			};
			if (d.z)
				set = function (v) { if (v === null || v === undefined) delattr(idof(this), attr); else setattr(idof(this), attr, str(v)); };
			break;
		}
		case 'z':
			set = function (v) { setattr(idof(this), attr, v === null ? '' : str(v)); };
			// fall through
		default:
			get = function () {
				const v = N.attr(idof(this), attr);
				return v === null ? '' : v;
			};
		}
		defineProperty(C.prototype, prop, {get, set, enumerable: true, configurable: true});
	}
}
// what several elements have
const REFERRER = ['referrerPolicy', 'referrerpolicy', 'e', {k: ['', 'no-referrer', 'no-referrer-when-downgrade', 'same-origin', 'origin',
	'strict-origin', 'origin-when-cross-origin', 'strict-origin-when-cross-origin', 'unsafe-url']}];
const CROSSORIGIN = ['crossOrigin', 'crossorigin', 'e', {k: ['anonymous', 'use-credentials'], c: {'': 'anonymous'}, i: 'anonymous', z: true}];
const PRIORITY = ['fetchPriority', 'fetchpriority', 'e', {k: ['high', 'low', 'auto'], m: 'auto'}];
const LOADING = ['loading', 'loading', 'e', {k: ['lazy', 'eager'], m: 'eager'}];
const ENCTYPES = {k: ['application/x-www-form-urlencoded', 'multipart/form-data', 'text/plain'], i: 'application/x-www-form-urlencoded'};
const CELLALIGN = [['align'], ['ch', 'char'], ['chOff', 'charoff'], ['vAlign', 'valign']];

reflect(HTMLElement, [['title'], ['lang'], ['dir', 'dir', 'e', {k: ['ltr', 'rtl', 'auto']}], ['autofocus', 'autofocus', 'b'],
	['accessKey', 'accesskey'], ['inert', 'inert', 'b'],
	['popover', 'popover', 'e', {k: ['auto', 'hint', 'manual'], c: {'': 'auto'}, i: 'manual', z: true}],
	['enterKeyHint', 'enterkeyhint', 'e', {k: ['enter', 'done', 'go', 'next', 'previous', 'search', 'send']}],
	['inputMode', 'inputmode', 'e', {k: ['none', 'text', 'tel', 'url', 'email', 'numeric', 'decimal', 'search']}]]);
// an ancestor's, and not the attribute's word
defineProperty(HTMLElement.prototype, 'translate', {
	get() {
		for (let i = idof(this); i && N.kind(i) === ELEMENT; i = N.parent(i)) {
			const v = N.attr(i, 'translate');
			if (v !== null && /^(?:yes|no|)$/i.test(v))
				return v.toLowerCase() !== 'no';
		}
		return true;
	},
	set(v) { setattr(idof(this), 'translate', v ? 'yes' : 'no'); }, enumerable: true, configurable: true});
// given by a script it is not put in the attribute, which style sheets can read
const NONCES = new WeakMap();	// element -> [its nonce, the attribute then]
defineProperty(HTMLElement.prototype, 'nonce', {
	get() {
		const v = N.attr(idof(this), 'nonce'), n = NONCES.get(this);
		return n && n[1] === v ? n[0] : v === null ? '' : v;
	},
	set(v) { NONCES.set(this, [str(v), N.attr(idof(this), 'nonce')]); }, enumerable: true, configurable: true});

// the parts of a URL, as HTMLAnchorElement and Location have them
function urlparts(C, getu, setu) {
	for (const p of ['protocol', 'username', 'password', 'host', 'hostname', 'port', 'pathname', 'search', 'hash']) {
		defineProperty(C.prototype, p, {
			get() {
				const u = getu(this);
				return u ? URLPARTS[p].get(u) : '';
			},
			set(v) {
				const u = getu(this);
				if (!u)
					return;
				URLPARTS[p].set(u, str(v));
				setu(this, serialize(u));
			},
			enumerable: true, configurable: true,
		});
	}
	defineProperty(C.prototype, 'origin', {get() { const u = getu(this); return u ? origin(u) : ''; }, configurable: true});
}

const HTMLCLASSES = {};

function htmlclass(name, tags, props, base = HTMLElement) {
	const C = {[name]: class extends base {}}[name];
	if (props)
		reflect(C, props);
	for (const t of tags)
		HTMLCLASSES[t] = C;
	globals({[name]: C});
	return C;
}

const HTMLAnchorElement = htmlclass('HTMLAnchorElement', ['a'], [['href', 'href', 'u'], ['target'],
	['rel'], ['relList', 'rel', 't'], ['download'], ['hreflang'], ['type'], REFERRER, ['ping'],
	['coords'], ['charset'], ['name'], ['rev'], ['shape']]);
hidden(HTMLAnchorElement.prototype, {toString() { return this.href; }});
defineProperty(HTMLAnchorElement.prototype, 'text', {get() { return this.textContent; }, set(v) { this.textContent = v; }, configurable: true});
urlparts(HTMLAnchorElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : parseurl(h.trim(), baseurl()); },
	(a, v) => setattr(idof(a), 'href', v));
const HTMLAreaElement = htmlclass('HTMLAreaElement', ['area'], [['href', 'href', 'u'], ['alt'], ['coords'], ['shape'], ['target'], ['rel'],
	['relList', 'rel', 't'], ['download'], ['ping'], REFERRER, ['hreflang'], ['type'], ['noHref', 'nohref', 'b']]);
urlparts(HTMLAreaElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : parseurl(h.trim(), baseurl()); },
	(a, v) => setattr(idof(a), 'href', v));
hidden(HTMLAreaElement.prototype, {toString() { return this.href; }});
const HTMLScriptElement = htmlclass('HTMLScriptElement', ['script'], [['src', 'src', 'u'], ['type'],
	['charset'], ['defer', 'defer', 'b'], ['noModule', 'nomodule', 'b'], ['integrity'], CROSSORIGIN,
	REFERRER, ['event'], ['htmlFor', 'for'], PRIORITY]);
defineProperty(HTMLScriptElement.prototype, 'async', {
	get() { return N.attr(idof(this), 'async') !== null || !PARSERSCRIPT.has(idof(this)) && !ASYNCOFF.has(idof(this)); },
	set(v) { if (v) setattr(idof(this), 'async', ''); else { delattr(idof(this), 'async'); ASYNCOFF.add(idof(this)); } },
	configurable: true});
defineProperty(HTMLScriptElement.prototype, 'text', {get() { return N.textof(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
hidden(HTMLScriptElement, {supports(t) { return t === 'classic' || t === 'module'; }});
const HTMLLinkElement = htmlclass('HTMLLinkElement', ['link'], [['href', 'href', 'u'], ['rel'], ['relList', 'rel', 't'], ['type'],
	['media'], ['as', 'as', 'e', {k: ['fetch', 'audio', 'document', 'embed', 'font', 'image', 'manifest', 'object', 'report', 'script',
		'sharedworker', 'style', 'track', 'video', 'worker', 'xslt']}],
	CROSSORIGIN, ['hreflang'], ['integrity'], ['sizes', 'sizes', 't'], ['disabled', 'disabled', 'b'],
	REFERRER, PRIORITY, ['imageSrcset', 'imagesrcset'], ['imageSizes', 'imagesizes'], ['charset'], ['rev'], ['target']]);
defineProperty(HTMLLinkElement.prototype, 'sheet', {get() {
	const i = idof(this);
	return connected(i) && /(^|\s)stylesheet(\s|$)/i.test(N.attr(i, 'rel') || '') ? stylesheet(i) : null;
}, configurable: true});
const HTMLImageElement = htmlclass('HTMLImageElement', ['img'], [['src', 'src', 'u'], ['alt'], ['srcset'],
	['sizes'], CROSSORIGIN, ['useMap', 'usemap'], ['isMap', 'ismap', 'b'], LOADING,
	['decoding', 'decoding', 'e', {k: ['async', 'sync', 'auto'], m: 'auto'}], REFERRER, PRIORITY,
	['name'], ['lowsrc', 'lowsrc', 'u'], ['align'], ['hspace', 'hspace', 'U'], ['vspace', 'vspace', 'U'],
	['longDesc', 'longdesc', 'u'], ['border', 'border', 'z']]);
for (const d of ['width', 'height'])
	defineProperty(HTMLImageElement.prototype, d, {
		get() {
			const b = N.box(idof(this));
			if (b[0])
				return b[d === 'width' ? 3 : 4];
			const v = parseInt(N.attr(idof(this), d), 10);
			return isNaN(v) ? this[d === 'width' ? 'naturalWidth' : 'naturalHeight'] : v;
		},
		set(v) { v >>>= 0; setattr(idof(this), d, str(v > MAXINT ? 0 : v)); },
		configurable: true});
hidden(HTMLImageElement.prototype, {decode() {
	const i = idof(this);
	if (connected(i) || !imgsource(i))
		return Promise.resolve();
	return new Promise((ok, no) => {
		const d = loosefetch(i);
		const end = () => d.st === 1 ? ok() : no(domerr('EncodingError', 'The source image cannot be decoded.'));
		if (d.st !== 0)
			end();
		else
			d.then.push(end);
	});
}});
// images not in the document: node -> {url, st: 0 coming, 1 come, 2
// failed, size, then: what waits for it}
const LOOSEIMG = new Map();
function loosefetch(i) {
	const src = N.attr(i, 'src'), url = src === null ? null : resolve(src.trim());
	let d = LOOSEIMG.get(i);
	if (d && d.url === url)
		return d;
	d = {url, st: 0, size: [0, 0], then: []};
	LOOSEIMG.set(i, d);
	const end = (st) => {
		if (LOOSEIMG.get(i) !== d)
			return;
		d.st = st;
		if (!connected(i))
			fire(wrap(i), st === 1 ? 'load' : 'error', {});
		for (const f of d.then.splice(0))
			f();
	};
	if (url === null) {
		queuetask(() => end(2));
		return d;
	}
	startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) => {
		if (err !== undefined || status < 200 || status >= 300)
			return end(2);
		const b = bodybytes(body), size = imagesize(b);
		if (!size)
			return end(2);
		d.size = size;
		end(1);
	});
	return d;
}
function heard(i) {
	const w = wrap(i), m = LISTENERS.get(w);
	return !!w.onload || !!w.onerror || !!m && ['load', 'error'].some((t) => { const l = m.get(t); return !!l && l.length > 0; });
}
function loosewait(i) {
	LOOSEIMG.delete(i);
	queuetask(() => {
		if (!connected(i) && imgsource(i) && heard(i))
			loosefetch(i);
	});
}
// whether a JPEG's EXIF orientation lays it on its side
function sideways(b) {
	for (let k = 2; k + 20 < b.length && b[k] === 0xff && b[k + 1] !== 0xda; k += 2 + (b[k + 2] << 8 | b[k + 3])) {
		if (b[k + 1] !== 0xe1 || String.fromCharCode(...b.slice(k + 4, k + 8)) !== 'Exif')
			continue;
		const t = k + 10, little = b[t] === 0x49;
		const u16 = (o) => little ? b[o] | b[o + 1] << 8 : b[o] << 8 | b[o + 1];
		const u32 = (o) => little ? u16(o) | u16(o + 2) << 16 : u16(o) << 16 | u16(o + 2);
		const d = t + u32(t + 4), n = u16(d);
		for (let j = 0; j < n && d + 14 + 12 * j <= b.length; j++)
			if (u16(d + 2 + 12 * j) === 0x112)
				return u16(d + 10 + 12 * j) >= 5;
	}
	return false;
}
// an image file's size, from its first bytes: [w, h], as it stands
function imagesize(b) {
	const be = (k) => b[k] << 8 | b[k + 1], le = (k) => b[k] | b[k + 1] << 8;
	const at = (k, s) => { for (let j = 0; j < s.length; j++) if (b[k + j] !== s.charCodeAt(j)) return false; return true; };
	if (at(1, 'PNG') && b.length > 24)
		return [be(16) * 65536 + be(18), be(20) * 65536 + be(22)];
	if (at(0, 'GIF8') && b.length > 10)
		return [le(6), le(8)];
	if (b[0] === 0xff && b[1] === 0xd8) {
		for (let k = 2; k + 9 < b.length && b[k] === 0xff; k += 2 + be(k + 2)) {
			const m = b[k + 1];
			if (m >= 0xc0 && m <= 0xcf && m !== 0xc4 && m !== 0xc8 && m !== 0xcc)
				return sideways(b) ? [be(k + 5), be(k + 7)] : [be(k + 7), be(k + 5)];
		}
		return null;
	}
	if (at(0, 'RIFF') && at(8, 'WEBP') && b.length > 30) {
		if (at(12, 'VP8X'))
			return [1 + (le(24) | b[26] << 16), 1 + (le(27) | b[29] << 16)];
		if (at(12, 'VP8L'))
			return [1 + (le(21) & 0x3fff), 1 + (le(22) >> 6 | (b[24] & 15) << 10)];
		return [le(26) & 0x3fff, le(28) & 0x3fff];
	}
	const t = unutf8(b.slice(0, 2048)), m = /<svg\b[^>]*>/.exec(t);
	if (!m)
		return null;
	const len = (n) => { const a = new RegExp('\\s' + n + '\\s*=\\s*["\']\\s*([0-9.]+)(px)?\\s*["\']').exec(m[0]); return a ? +a[1] : 0; };
	const vb = /\sviewBox\s*=\s*["']\s*\S+[\s,]+\S+?[\s,]+([0-9.]+)[\s,]+([0-9.]+)/.exec(m[0]);
	let w = len('width'), h = len('height');
	if (vb && +vb[1] > 0 && +vb[2] > 0) {
		if (!w && !h)
			[w, h] = [+vb[1], +vb[2]];
		else if (!w)
			w = h * vb[1] / vb[2];
		else if (!h)
			h = w * vb[2] / vb[1];
	}
	return [w || 300, h || 150];
}
// An image in the document is the page's to fetch (the host's), and its
// state is asked of it: complete once it has come or failed (or has no
// source), its natural size when it has come.  One not in the document
// is fetched here, and only when the page would know: it has a load or
// an error handler, or is decoded or drawn on a canvas (a tracker's
// image nobody waits for is never sent for).
function imgsource(i) { return N.ns(i) === 1 ? N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null : N.attr(i, 'src') !== null || N.attr(i, 'srcset') !== null; }
defineProperty(HTMLImageElement.prototype, 'complete', {get() {
	const i = idof(this);
	if (!connected(i)) {
		const d = LOOSEIMG.get(i);
		return !d || d.st !== 0;
	}
	return !imgsource(i) || N.image(i)[0] !== 0;
}, configurable: true});
for (const [p, k] of [['naturalWidth', 1], ['naturalHeight', 2]])
	defineProperty(HTMLImageElement.prototype, p, {get() {
		const i = idof(this);
		if (connected(i))
			return N.image(i)[k];
		const d = LOOSEIMG.get(i);
		return d && d.st === 1 ? d.size[k - 1] : 0;
	}, configurable: true});
// A link to a style sheet, or to something to fetch ahead, has a load or
// an error event too, and loaders wait for it: a bundler's run time
// puts in a link for a chunk's CSS and starts the chunk's code at its
// load (with none ever sent, a Next.js page never started: it stayed as
// the server sent it); pages write <link rel=preload as=style
// onload="this.rel='stylesheet'">.  One a script puts in, or changes,
// is fetched here to know which to send (the page fetches the sheet for
// itself when it next lays out); one in the markup the page has already
// read, and is told of.
const LINKRELS = /(^|\s)(stylesheet|preload|modulepreload|prefetch)(\s|$)/i;
const LINKTOLD = new Map();
function linkwait(i, fetchit) {
	const href = N.attr(i, 'href'), rel = N.attr(i, 'rel') || '';
	if (href === null || href.trim() === '' || !LINKRELS.test(rel))
		return;
	const url = resolve(href.trim());
	if (url === null)
		return;
	const key = rel + ' ' + url;
	if (LINKTOLD.get(i) === key)
		return;
	LINKTOLD.set(i, key);
	const tell = (type) => {
		if (LINKTOLD.get(i) === key && connected(i))
			fire(wrap(i), type, {});
	};
	if (!fetchit) {
		queuetask(() => tell('load'));
		return;
	}
	startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) =>
		tell(err !== undefined || status < 200 || status >= 300 ? 'error' : 'load'));
}

// A frame's load event: a frame is a picture of its document, made when
// the page is next laid out, so a task after it is put in or given
// another address is when it has loaded, as far as a script can tell
// (its document is not to be reached: contentWindow is null).
const FRAMES = ['iframe', 'frame', 'object', 'embed'];	// (what an object shows, too)
const FRAMEWAIT = new Set();
function framewait(i) {
	if (FRAMEWAIT.has(i))
		return;
	FRAMEWAIT.add(i);
	queuetask(() => {
		FRAMEWAIT.delete(i);
		if (connected(i) && !(wrap(i).localName === 'object' && N.computed(i, 'display') === 'none'))	// (an object not shown loads nothing, HTML 4.8.7)
			fire(wrap(i), 'load', {});
	});
}

// Its load or error event, when the page has it or has failed to get
// it: asked for, as the page tells a realm nothing; often at first,
// when most come, then each second (an image far down the page comes
// when the view nears it).
const IMGWAIT = new Set();
let imgtimer = 0, imgasked = 0;
function imgwait(i) {
	if (!imgsource(i))
		return;
	IMGWAIT.add(i);
	if (!imgtimer) {
		imgasked = 0;
		imgtimer = settimer(imgask, 100, [], false);
	}
}
function imgask() {
	imgtimer = 0;
	for (const i of [...IMGWAIT]) {
		if (!connected(i)) {
			IMGWAIT.delete(i);
			continue;
		}
		const st = N.image(i)[0];
		if (st === 0)
			continue;
		IMGWAIT.delete(i);
		fire(wrap(i), st === 1 ? 'load' : 'error', {});
	}
	if (IMGWAIT.size)
		imgtimer = settimer(imgask, ++imgasked < 40 ? 250 : 1000, [], false);
}
defineProperty(HTMLImageElement.prototype, 'currentSrc', {get() { return this.src; }, configurable: true});

// the form control i is in (HTML §4.10.17.3): the one its form attribute
// names, by id in its tree, else the form it is in; not one round a
// template's content, which is not in the document; 0 if none
function formowner(i) {
	const f = N.attr(i, 'form');
	if (f !== null) {
		const e = f === '' ? 0 : N.descendants(treeroot(i), 'id', f);
		return e && N.name(e) === 'form' && N.ns(e) === 0 ? e : 0;
	}
	for (let p = N.parent(i); p && N.kind(p) === ELEMENT; p = N.parent(p))
		if (N.ns(p) === 0 && (N.name(p) === 'form' || N.name(p) === 'template'))
			return N.name(p) === 'form' ? p : 0;
	return 0;
}

// form's controls of the kinds sel names, in tree order
function formcontrols(form, sel) {
	return select(treeroot(form), sel, true).filter((c) => formowner(c) === form);
}

function formcontrol(C) {
	defineProperty(C.prototype, 'form', {
		get() { return wrap(formowner(idof(this))); }, configurable: true});
	hidden(C.prototype, {
		checkValidity() { return true; },
		reportValidity() { return true; },
		setCustomValidity() {},
	});
	defineProperty(C.prototype, 'validity', {get() { return {valid: true, valueMissing: false, typeMismatch: false, patternMismatch: false, tooLong: false, tooShort: false, rangeUnderflow: false, rangeOverflow: false, stepMismatch: false, badInput: false, customError: false}; }, configurable: true});
	defineProperty(C.prototype, 'willValidate', {get() { return true; }, configurable: true});
	defineProperty(C.prototype, 'validationMessage', {get() { return ''; }, configurable: true});
	defineProperty(C.prototype, 'labels', {get() {
		const id = this.id;
		return new NodeList(KEY, id ? select(1, 'label[for="' + id.replace(/"/g, '\\"') + '"]', true).map(wrap) : []);
	}, configurable: true});
}

// what a submit button says in its form's place
const SUBMITS = [['formAction', 'formaction', 'u'], ['formEnctype', 'formenctype', 'e', ENCTYPES],
	['formNoValidate', 'formnovalidate', 'b'], ['formTarget', 'formtarget'],
	['popoverTargetAction', 'popovertargetaction', 'e', {k: ['toggle', 'show', 'hide'], m: 'toggle'}]];

// Charon keeps a control's state in its attributes: the value attribute
// is the value, checked is checkedness
const HTMLInputElement = htmlclass('HTMLInputElement', ['input'], [['name'], ['disabled', 'disabled', 'b'],
	['placeholder'], ['readOnly', 'readonly', 'b'], ['required', 'required', 'b'], ['autocomplete'],
	['accept'], ['alt'], ['max'], ['min'], ['step'], ['pattern'], ['multiple', 'multiple', 'b'],
	['maxLength', 'maxlength', 'N', -1], ['minLength', 'minlength', 'N', -1], ['size', 'size', 'P', 20],
	['src', 'src', 'u'], ...SUBMITS, ['formMethod', 'formmethod', 'e', {k: ['get', 'post'], i: 'get'}], ['dirName', 'dirname'],
	['align'], ['useMap', 'usemap'], ['width', 'width', 'U'], ['height', 'height', 'U'],
	['defaultValue', 'value'], ['defaultChecked', 'checked', 'b'], ['indeterminate', 'data-indeterminate', 'b']]);
defineProperty(HTMLInputElement.prototype, 'type', {
	get() {
		const t = (N.attr(idof(this), 'type') || '').toLowerCase();
		return INPUTTYPES.has(t) ? t : 'text';
	},
	set(v) { setattr(idof(this), 'type', str(v)); }, configurable: true});
// a control's state is kept as the attribute that gives its first: what
// that was is kept beside it, for the form's reset (browser.b's too)
const wasmark = (i, name) => {
	if (N.attr(i, '\u0000was-' + name) === null) {
		const v = N.attr(i, name);
		N.setattr(i, '\u0000was-' + name, v === null ? '' : '=' + v);
	}
};
const setstate = (i, name, v) => { wasmark(i, name); setattr(i, name, v); };
const unsetstate = (i, name) => { wasmark(i, name); delattr(i, name); };
const unmark = (i, name) => {
	const v = N.attr(i, '\u0000was-' + name);
	if (v === null)
		return;
	N.delattr(i, '\u0000was-' + name);
	if (v === '')
		delattr(i, name);
	else
		setattr(i, name, v.slice(1));
};
const INPUTTYPES = new Set(['hidden', 'text', 'search', 'tel', 'url', 'email', 'password', 'date', 'month',
	'week', 'time', 'datetime-local', 'number', 'range', 'color', 'checkbox', 'radio', 'file', 'submit',
	'image', 'reset', 'button']);
defineProperty(HTMLInputElement.prototype, 'value', {
	get() {
		const v = N.attr(idof(this), 'value');
		if (v === null)
			return this.type === 'checkbox' || this.type === 'radio' ? 'on' : '';
		return v;
	},
	set(v) { setstate(idof(this), 'value', v === null ? '' : str(v)); }, configurable: true});
defineProperty(HTMLInputElement.prototype, 'checked', {
	get() { return N.attr(idof(this), 'checked') !== null; },
	set(v) {
		const i = idof(this);
		if (v) {
			if (this.type === 'radio' && this.name)
				for (const r of select(1, 'input[type=radio]', true))
					if (r !== i && N.attr(r, 'name') === this.name)
						unsetstate(r, 'checked');
			setstate(i, 'checked', '');
		} else
			unsetstate(i, 'checked');
	}, configurable: true});
defineProperty(HTMLInputElement.prototype, 'valueAsNumber', {get() { return parseFloat(this.value); }, set(v) { this.value = str(v); }, configurable: true});
defineProperty(HTMLInputElement.prototype, 'files', {get() { return null; }, configurable: true});
defineProperty(HTMLInputElement.prototype, 'list', {get() { const l = N.attr(idof(this), 'list'); return l ? document.getElementById(l) : null; }, configurable: true});
// what of a text control's value is selected (HTML 4.10.20): [start,
// end, direction], by node; shown while the control has the focus
const ctlsel = new Map();
// where the caret is in what is edited, for a caret with a shape
let carettold = '';
function showcaret() {
	let n = 0, o = 0;
	const v = ctlsel.get(focused);
	if (focused && wrap(focused) instanceof HTMLTextAreaElement) {
		o = v ? v[2] === 'backward' ? v[0] : v[1] : 0;
		n = focused;
		for (const i of N.children(focused, false)) {
			const l = N.data(i).length;
			n = i;
			if (o <= l)
				break;
			o -= l;
		}
	} else if (focused && wrap(focused).isContentEditable) {
		n = focused;
		const s = SELECTION && SELECTION.focusNode;
		if (s && !SELECTION.isCollapsed)
			n = 0;	// (no caret with something selected)
		else if (s && wrap(focused).contains(s))
			[n, o] = [idof(s), SELECTION.focusOffset];
		while (n && N.kind(n) === ELEMENT) {
			const k = N.children(n, false);
			if (o < k.length) {
				n = k[o];
				o = 0;
			} else if (k.length && N.kind(k[o - 1]) !== ELEMENT) {
				n = k[o - 1];
				o = N.data(n).length;
			} else {
				if (k.length > 1 && N.name(k[o - 1]) === 'br')
					n = k[o - 1];	// on the line the last of them holds open
				break;
			}
		}
	}
	const t = '!' + n + ' ' + o;
	if (t !== carettold && (n || carettold))
		N.textrects(carettold = t, true);
}
let ctlshown = false;	// the selection shown is a control's, not the document's
function showctlsel() {
	showcaret();
	const v = ctlsel.get(focused), el = v && wrap(focused);
	if (!el || v[0] >= v[1]) {
		if (ctlshown) {
			ctlshown = false;
			if (SELECTION)
				SELECTION._show();
		}
		return;
	}
	ctlshown = true;
	let [s, e] = v;
	if (el instanceof HTMLInputElement) {
		N.textrects(focused + ' ' + s + ' ' + e, true);
		return;
	}
	const l = [];
	for (const i of N.children(focused, false)) {
		const n = N.data(i).length;
		if (s < n && e > 0)
			l.push(i + ' ' + Math.max(s, 0) + ' ' + Math.min(e, n));
		s -= n;
		e -= n;
	}
	N.textrects(l.join(' '), true);
}
function textcontrol(C) {
	const texty = (el) => el instanceof HTMLTextAreaElement || ['text', 'search', 'url', 'tel', 'password'].includes(el.type);
	const need = (el) => {
		if (!texty(el))
			throw domerr('InvalidStateError', "The input element's type ('" + el.type + "') does not support selection.");
	};
	const sel = (el) => {
		const n = el.value.length, v = ctlsel.get(idof(el)) || [n, n, 'none'];
		return [Math.min(v[0], n), Math.min(v[1], n), v[2]];
	};
	const set = (el, s, e, d) => {
		const n = el.value.length;
		e = Math.min(e, n);
		s = Math.min(s, e);
		const [a, b, c] = sel(el);
		d = d === 'forward' || d === 'backward' ? d : 'none';
		ctlsel.set(idof(el), [s, e, d]);
		if (a !== s || b !== e || c !== d)
			settimer(() => fire(el, 'select', {bubbles: true}), 0, [], false);
		showctlsel();
	};
	const prop = (name, get, put) => defineProperty(C.prototype, name, {
		get() { return texty(this) ? get(sel(this)) : null; },
		set(v) { need(this); put(this, sel(this), v); },
		configurable: true,
	});
	prop('selectionStart', (v) => v[0], (el, [, e, d], v) => set(el, v >>> 0, Math.max(v >>> 0, e), d));
	prop('selectionEnd', (v) => v[1], (el, [s, , d], v) => set(el, s, v >>> 0, d));
	prop('selectionDirection', (v) => v[2], (el, [s, e], v) => set(el, s, e, str(v)));
	hidden(C.prototype, {
		select() {
			if (C === HTMLInputElement && !texty(this) && !textentry(idof(this)))
				return;
			set(this, 0, this.value.length, 'none');
			this.focus();
		},
		setSelectionRange(s, e, d) { need(this); set(this, s >>> 0, e >>> 0, d); },
		setRangeText(t, s, e, mode = 'preserve') {
			need(this);
			let [a, b, d] = sel(this);
			if (s === undefined)
				[s, e] = [a, b];
			if (s > e)
				throw domerr('IndexSizeError', 'The start is past the end.');
			const v = this.value;
			t = str(t);
			s = Math.min(s >>> 0, v.length);
			e = Math.min(e >>> 0, v.length);
			this.value = v.slice(0, s) + t + v.slice(e);
			const end = s + t.length, by = t.length - (e - s);
			if (mode === 'select')
				[a, b] = [s, end];
			else if (mode === 'start')
				a = b = s;
			else if (mode === 'end')
				a = b = end;
			else {
				a = a > e ? a + by : a > s ? s : a;
				b = b > e ? b + by : b > s ? end : b;
			}
			set(this, a, b, 'none');
		},
	});
}

// a select's list dropped down (:open), one at a time
const dropdown = (el, on) => {
	const i = idof(el);
	if (!on) {
		N.delattr(i, '\u0000select-open');
		return;
	}
	for (const o of document.querySelectorAll('select:open'))
		if (o !== el)
			N.delattr(idof(o), '\u0000select-open');
	if (N.attr(i, '\u0000select-open') === null)
		N.setattr(i, '\u0000select-open', String(++toplayers));
};

hidden(HTMLInputElement.prototype, {
	showPicker() {},
	stepUp() {}, stepDown() {},
});
textcontrol(HTMLInputElement);
formcontrol(HTMLInputElement);
const HTMLTextAreaElement = htmlclass('HTMLTextAreaElement', ['textarea'], [['name'], ['disabled', 'disabled', 'b'],
	['placeholder'], ['readOnly', 'readonly', 'b'], ['required', 'required', 'b'], ['rows', 'rows', 'F', 2],
	['cols', 'cols', 'F', 20], ['wrap'], ['autocomplete'], ['maxLength', 'maxlength', 'N', -1],
	['minLength', 'minlength', 'N', -1], ['dirName', 'dirname']]);
defineProperty(HTMLTextAreaElement.prototype, 'value', {get() { return N.textof(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
defineProperty(HTMLTextAreaElement.prototype, 'defaultValue', {get() { return N.textof(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
defineProperty(HTMLTextAreaElement.prototype, 'type', {get() { return 'textarea'; }, configurable: true});
textcontrol(HTMLTextAreaElement);
formcontrol(HTMLTextAreaElement);
const HTMLButtonElement = htmlclass('HTMLButtonElement', ['button'], [['name'], ['disabled', 'disabled', 'b'],
	['value'], ...SUBMITS, ['formMethod', 'formmethod', 'e', {k: ['get', 'post', 'dialog'], i: 'get'}]]);
defineProperty(HTMLButtonElement.prototype, 'type', {
	get() { const t = (N.attr(idof(this), 'type') || '').toLowerCase(); return t === 'reset' || t === 'button' ? t : 'submit'; },
	set(v) { setattr(idof(this), 'type', str(v)); }, configurable: true});
formcontrol(HTMLButtonElement);
const HTMLOptionElement = htmlclass('HTMLOptionElement', ['option'], [['disabled', 'disabled', 'b'], ['label'],
	['defaultSelected', 'selected', 'b']]);
defineProperty(HTMLOptionElement.prototype, 'value', {
	get() { const v = N.attr(idof(this), 'value'); return v === null ? N.textof(idof(this)).trim().replace(/\s+/g, ' ') : v; },
	set(v) { setattr(idof(this), 'value', str(v)); }, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'text', {get() { return N.textof(idof(this)).trim().replace(/\s+/g, ' '); }, set(v) { this.textContent = v; }, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'selected', {
	get() { return N.attr(idof(this), 'selected') !== null; },
	set(v) {
		const i = idof(this);
		const sel = this.closest('select');
		if (v && sel && !sel.multiple)
			for (const o of select(idof(sel), 'option', true))
				unsetstate(o, 'selected');
		if (v) setstate(i, 'selected', ''); else unsetstate(i, 'selected');
	}, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'index', {get() {
	const sel = this.closest('select');
	return sel ? select(idof(sel), 'option', true).indexOf(idof(this)) : 0;
}, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'form', {get() { return this.closest('form'); }, configurable: true});
const HTMLSelectElement = htmlclass('HTMLSelectElement', ['select'], [['name'], ['disabled', 'disabled', 'b'],
	['multiple', 'multiple', 'b'], ['required', 'required', 'b'], ['size', 'size', 'U', 0], ['autocomplete']]);
defineProperty(HTMLSelectElement.prototype, 'options', {get() {
	const c = collection(select(idof(this), 'option', true));
	const sel = this;
	hidden(c, {add(o, before) { sel.add(o, before); }, remove(k) { sel.remove(k); }});
	defineProperty(c, 'selectedIndex', {get() { return sel.selectedIndex; }, set(v) { sel.selectedIndex = v; }});
	return c;
}, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'selectedOptions', {get() {
	return collection(select(idof(this), 'option', true).filter((o) => N.attr(o, 'selected') !== null));
}, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'selectedIndex', {
	get() {
		const os = select(idof(this), 'option', true);
		const k = os.findIndex((o) => N.attr(o, 'selected') !== null);
		return k >= 0 || this.multiple ? k : os.length ? 0 : -1;
	},
	set(v) {
		const os = select(idof(this), 'option', true);
		for (const o of os)
			unsetstate(o, 'selected');
		if (v >= 0 && v < os.length)
			setstate(os[v], 'selected', '');
	}, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'value', {
	get() { const k = this.selectedIndex; return k < 0 ? '' : wrap(select(idof(this), 'option', true)[k]).value; },
	set(v) {
		const os = select(idof(this), 'option', true);
		this.selectedIndex = os.findIndex((o) => wrap(o).value === str(v));
	}, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'length', {get() { return select(idof(this), 'option', true).length; }, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'type', {get() { return this.multiple ? 'select-multiple' : 'select-one'; }, configurable: true});
hidden(HTMLSelectElement.prototype, {
	showPicker() {
		if (this.disabled)
			throw new DOMException('the select is disabled', 'InvalidStateError');
		dropdown(this, true);
	},
	item(k) { return wrap(select(idof(this), 'option', true)[k] || 0); },
	namedItem(name) { return this.options.namedItem(name); },
	add(o, before) { this.insertBefore(o, typeof before === 'number' ? this.options[before] || null : before || null); },
	remove(k) { if (arguments.length === 0) Element.prototype.remove.call(this); else { const o = this.item(k); if (o) o.remove(); } },
});
formcontrol(HTMLSelectElement);
const HTMLFormElement = htmlclass('HTMLFormElement', ['form'], [['action', 'action', 'u'],
	['method', 'method', 'e', {k: ['get', 'post', 'dialog'], m: 'get'}], ['target'], ['name'],
	['enctype', 'enctype', 'e', {k: ENCTYPES.k, m: ENCTYPES.i}], ['encoding', 'enctype', 'e', {k: ENCTYPES.k, m: ENCTYPES.i}],
	['acceptCharset', 'accept-charset'], ['noValidate', 'novalidate', 'b'],
	['autocomplete', 'autocomplete', 'e', {k: ['on', 'off'], m: 'on'}], ['rel'], ['relList', 'rel', 't']]);
// with none, or an empty one, where a form is sent is the page itself
for (const [C, prop, attr] of [[HTMLFormElement, 'action', 'action'], [HTMLInputElement, 'formAction', 'formaction'], [HTMLButtonElement, 'formAction', 'formaction']])
	defineProperty(C.prototype, prop, {
		get() { return N.attr(idof(this), attr) ? urlattr(idof(this), attr) : document.URL; },
		set(v) { setattr(idof(this), attr, wellformed(v)); }, enumerable: true, configurable: true});
// A form's controls are properties of it and of its elements, by name
// and id (form.q, form.elements.q: HTML's named properties).  The names
// are those of the controls there when the form is wrapped, when its
// elements are asked for and when it hears an event; each is looked up
// when read.  Several of a name (radio buttons) are an array with the
// value of the one checked.
function formnamed(form, name) {
	const l = formcontrols(form, 'input,select,textarea,button,fieldset,output,object')
		.filter((c) => N.attr(c, 'name') === name || N.attr(c, 'id') === name)
		.filter((c) => !(N.name(c) === 'input' && (N.attr(c, 'type') || '').toLowerCase() === 'image'));
	if (l.length === 0)
		return undefined;
	if (l.length === 1)
		return wrap(l[0]);
	const a = l.map(wrap);
	defineProperty(a, 'value', {
		get() { for (const c of a) if (c.checked) return c.value; return ''; },
		set(v) { for (const c of a) if (c.value === String(v)) c.checked = true; }, configurable: true});
	hidden(a, {item(k) { return a[k] || null; }});
	return a;
}

function formnames(form, o) {
	for (const c of formcontrols(form, 'input,select,textarea,button,fieldset,output,object'))
		for (const name of [N.attr(c, 'name'), N.attr(c, 'id')])
			if (name && !(name in o))
				defineProperty(o, name, {get() { return formnamed(form, name); },
					set(v) { defineProperty(o, name, {value: v, writable: true, configurable: true, enumerable: true}); },
					configurable: true});
}

defineProperty(HTMLFormElement.prototype, 'elements', {get() {
	const form = idof(this);
	formnames(form, this);
	const l = collection(formcontrols(form, 'input,select,textarea,button,fieldset,output,object'));
	formnames(form, l);
	return l;
}, configurable: true});
defineProperty(HTMLFormElement.prototype, 'length', {get() { return this.elements.length; }, configurable: true});
hidden(HTMLFormElement.prototype, {
	submit() { submitform(idof(this), 0); },
	requestSubmit(submitter) {
		if (fire(this, 'submit', {bubbles: true, cancelable: true, submitter: submitter || null}, SubmitEvent))
			submitform(idof(this), submitter ? idof(submitter) : 0);
	},
	reset() {
		if (fire(this, 'reset', {bubbles: true, cancelable: true}))
			for (const c of formcontrols(idof(this), 'input,select')) {
				unmark(c, 'value');
				unmark(c, 'checked');
				if (N.name(c) === 'select')
					for (const o of select(c, 'option', true))
						unmark(o, 'selected');
			}
	},
	checkValidity() { return true; },
	reportValidity() { return true; },
});
htmlclass('HTMLFieldSetElement', ['fieldset'], [['disabled', 'disabled', 'b'], ['name']]);
htmlclass('HTMLLabelElement', ['label'], [['htmlFor', 'for']]);
defineProperty(G.HTMLLabelElement.prototype, 'control', {get() { const f = N.attr(idof(this), 'for'); return f ? document.getElementById(f) : this.querySelector('input,select,textarea,button'); }, configurable: true});
htmlclass('HTMLLegendElement', ['legend'], [['align']]);
htmlclass('HTMLOutputElement', ['output'], [['name'], ['htmlFor', 'for', 't']]);
htmlclass('HTMLMetaElement', ['meta'], [['name'], ['content'], ['httpEquiv', 'http-equiv'], ['charset'], ['media'], ['scheme']]);
htmlclass('HTMLStyleElement', ['style'], [['type'], ['media'], ['disabled', 'disabled', 'b']]);
defineProperty(G.HTMLStyleElement.prototype, 'sheet', {get() { return connected(idof(this)) ? stylesheet(idof(this)) : null; }, configurable: true});
htmlclass('HTMLBaseElement', ['base'], [['href', 'href', 'u'], ['target']]);
htmlclass('HTMLTitleElement', ['title']);
defineProperty(G.HTMLTitleElement.prototype, 'text', {get() { return N.textof(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
const HTMLIFrameElement = htmlclass('HTMLIFrameElement', ['iframe'], [['src', 'src', 'u'], ['srcdoc'], ['name'],
	['allow'], ['allowFullscreen', 'allowfullscreen', 'b'], ['width'], ['height'], LOADING, REFERRER, ['sandbox', 'sandbox', 't'],
	['align'], ['scrolling'], ['frameBorder', 'frameborder'], ['longDesc', 'longdesc', 'u'],
	['marginHeight', 'marginheight', 'z'], ['marginWidth', 'marginwidth', 'z']]);
for (const p of ['contentWindow', 'contentDocument'])
	defineProperty(HTMLIFrameElement.prototype, p, {get() { return null; }, configurable: true});
htmlclass('HTMLFrameElement', ['frame'], [['src', 'src', 'u'], ['name'], ['scrolling'], ['frameBorder', 'frameborder'],
	['longDesc', 'longdesc', 'u'], ['noResize', 'noresize', 'b'], ['marginHeight', 'marginheight', 'z'], ['marginWidth', 'marginwidth', 'z']]);
htmlclass('HTMLFrameSetElement', ['frameset'], [['cols'], ['rows']]);
htmlclass('HTMLEmbedElement', ['embed'], [['src', 'src', 'u'], ['type'], ['width'], ['height'], ['align'], ['name']]);
htmlclass('HTMLObjectElement', ['object'], [['data', 'data', 'u'], ['type'], ['name'], ['width'], ['height'],
	['useMap', 'usemap'], ['align'], ['archive'], ['code'], ['declare', 'declare', 'b'], ['hspace', 'hspace', 'U'], ['standby'],
	['vspace', 'vspace', 'U'], ['codeBase', 'codebase', 'u'], ['codeType', 'codetype'], ['border', 'border', 'z']]);
const HTMLTemplateElement = htmlclass('HTMLTemplateElement', ['template']);
defineProperty(HTMLTemplateElement.prototype, 'content', {get() { return wrap(templatecontent(idof(this))); }, configurable: true});
const HTMLCanvasElement = htmlclass('HTMLCanvasElement', ['canvas'], [['width', 'width', 'U', 300], ['height', 'height', 'U', 150]]);
handlerprops(HTMLCanvasElement.prototype, ['paint']);
// ---- Web Animations (Element.animate) ----
// Layout samples an animation once, as style does a style sheet's
// (style(2)): a script's animations are given to it as CSS, the
// element's @keyframes and an animation list in two of the browser's
// own attributes.  A paused animation's current time is a negative
// delay; a running one's start, a delay from the document's.
const scriptanims = new Map();	// element id -> its animations, in order
// The style sheets' animations, as far as a script sees them: an
// element a rule naming an animation matches has one, ready at once
// (the style engine samples it itself; testcommon.js and reftests wait
// for document.getAnimations()[0].ready)
const cssanimof = new Map();	// element id -> its CSSAnimation
// a scroll timeline's, whose end someone waits for: looked at as it scrolls
const ALONG = new Set();
let alongtimer = 0;
function along() {
	for (const a of ALONG)
		if (+N.computed(idof(a._el), '\u0000along') >= 1) {
			ALONG.delete(a);
			a._fin(a);
		}
	if (ALONG.size && !alongtimer)
		alongtimer = settimer(() => { alongtimer = 0; along(); }, 50, [], false);
}
class CSSAnimation extends EventTarget {
	constructor(el, name) {
		super();
		const get = () => this._timing();
		this.animationName = name;
		this.effect = {target: el, getTiming: get, getComputedTiming() { const t = get(); t.activeDuration = t.duration * t.iterations; t.endTime = t.delay + t.activeDuration; return t; }, getKeyframes() { return []; }};
		this.id = '';
		this._rate = 1;
		this.onfinish = this.oncancel = null;
		this.ready = Promise.resolve(this);
		hidden(this, {_over: new Promise((r) => { this._fin = r; })});
		this.timeline = globalThis.document ? document.timeline : null;
		this._el = el;
		this._at = null;
		this._text = '';
		this._turn = 0;
	}
	get finished() {
		if (!this._done && this._el && N.computed(idof(this._el), '\u0000along') !== '') {
			ALONG.add(this);
			along();
		}
		return this._over;
	}
	// its timing, as its declarations have it
	_timing() {
		const kind = this.animationName === 'transition' ? 'transition' : 'animation';
		const last = (p) => { let v = null; for (const m of this._text.matchAll(new RegExp('(?:^|[;{\\s])' + kind + p + '\\s*:\\s*([^;}]*)', 'g'))) v = m[1]; return v; };
		const ms = (w) => { const m = /^([-+]?[\d.]+)(ms|s)$/i.exec(w || ''); return m ? +m[1] * (m[2].toLowerCase() === 's' ? 1000 : 1) : null; };
		const t = {delay: 0, endDelay: 0, duration: 0, iterations: 1, direction: 'normal', fill: 'none', easing: 'linear', iterationStart: 0};
		const words = (last('') || '').split(',')[0].trim().split(/\s+/), times = words.map(ms).filter((v) => v !== null);
		t.duration = times[0] || 0;
		t.delay = times[1] || 0;
		for (const w of words)
			if (w === 'infinite') t.iterations = Infinity;
			else if (/^[\d.]+$/.test(w)) t.iterations = +w;
			else if (/^(?:forwards|backwards|both)$/.test(w)) t.fill = w;
		const one = (p) => (last(p) || '').split(',')[0].trim();
		let v;
		if ((v = ms(one('-duration'))) !== null) t.duration = v;
		if ((v = ms(one('-delay'))) !== null) t.delay = v;
		if ((v = one('-iteration-count')) !== '') t.iterations = v === 'infinite' ? Infinity : +v || 0;
		if ((v = one('-fill-mode')) !== '') t.fill = v;
		return t;
	}
	_end() { const t = this._timing(); return t.delay + t.duration * t.iterations; }
	// what style is told of it (animdecls, transdecls): cancelled, or at a time
	_set(v) {
		if (v === null)
			N.delattr(idof(this._el), '\u0000animat');
		else
			N.setattr(idof(this._el), '\u0000animat', this.animationName + ' ' + v);
	}
	get playState() { return this._at === 'off' ? 'idle' : this._done ? 'finished' : this._stopped ? 'paused' : 'running'; }
	get pending() { return false; }
	get currentTime() { return typeof this._at === 'number' ? this._at : null; }
	// put at a time, it goes on from there to its end
	set currentTime(v) {
		if (v == null)
			return;
		this._at = +v;
		this._done = false;
		this._set(String(this._at));
		const turn = ++this._turn, end = this._end();
		if (!this._stopped && isFinite(end))
			setTimeout(() => { if (turn === this._turn && !this._stopped) this.finish(); }, Math.max(0, end - this._at));
	}
	get startTime() { return null; }
	play() { this._stopped = false; if (this._at === 'off') { this._at = null; this._set(null); } else if (this._at !== null) this.currentTime = this._at; }
	pause() { this._stopped = true; this._turn++; }
	cancel() { this._at = 'off'; this._turn++; this._set('off'); }
	finish() {
		const end = this._end();
		if (!isFinite(end))
			throw domerr('InvalidStateError', 'an animation without end cannot be finished');
		this._at = end;
		this._done = true;
		this._turn++;
		this._set(String(end));
		this._fin(this);
		setTimeout(() => {
			if (typeof this.onfinish === 'function')
				this.onfinish({type: 'finish', target: this, currentTime: end});
			const tr = this.animationName === 'transition', o = {bubbles: true, elapsedTime: this._timing().duration / 1000};
			if (!tr)
				o.animationName = this.animationName;
			else
				o.propertyName = this._prop || 'all';
			const C = tr ? globalThis.TransitionEvent : globalThis.AnimationEvent;
			if (C)
				this._el.dispatchEvent(new C(tr ? 'transitionend' : 'animationend', o));
		}, 0);
	}
	reverse() { this.playbackRate = -this._rate; }
	get playbackRate() { return this._rate; }
	set playbackRate(r) {	// (which way is all style is told, for one that a scroll timeline drives, now or later)
		const was = this._rate;
		this._rate = +r;
		if (this._at === null && was < 0 !== r < 0)
			this._set(r < 0 ? 'back' : null);
	}
	updatePlaybackRate(r) { this.playbackRate = r; }
	persist() {}
	commitStyles() {}
}
function cssanims() {
	const r = [];
	if (!globalThis.document)
		return r;
	const seen = new Set();
	const add = (el, name, text) => {
		const i = idof(el);
		const o = cssanimof.get(i);
		if (seen.has(i) && o)
			o._text += ';' + text;
		if (seen.has(i) || name === '' || name === 'none')
			return;
		seen.add(i);
		let a = cssanimof.get(i);
		if (!a) {
			a = new CSSAnimation(el, name);
			cssanimof.set(i, a);
		}
		a.animationName = name;
		a._text = text;
		r.push(a);
	};
	const named = (t) => {
		const m = /(?:^|[;{\s])animation(?:-name)?\s*:\s*([^;}]*)/.exec(t);
		return m ? m[1].trim().split(/[\s,]+/).find((w) => /^[a-zA-Z_-][\w-]*$/.test(w) && !/^(?:infinite|linear|ease|ease-in|ease-out|ease-in-out|alternate|alternate-reverse|reverse|normal|forwards|backwards|both|running|paused|none|step-start|step-end)$/.test(w)) || '' : '';
	};
	try {
		for (const sh of document.styleSheets) {
			let rules;
			try { rules = sh.cssRules; } catch (e) { continue; }
			for (const ru of rules) {
				const t = ru._t || '';
				if (t.indexOf('animation') < 0 || /^\s*@/.test(t))
					continue;
				const nm = named(t.slice(t.indexOf('{')));
				const sel = ru.selectorText;
				if (!nm || !sel)
					continue;
				let els;
				try { els = document.querySelectorAll(sel); } catch (e) { continue; }
				for (const el of els)
					add(el, nm, t.slice(t.indexOf('{')));
			}
		}
		for (const el of document.querySelectorAll('[style*=animation]'))
			add(el, named(';' + (el.getAttribute('style') || '')), el.getAttribute('style') || '');
		// the transitions style runs (style(2)), one for each element a
		// rule or its style attribute gives a transition, ready at once
		const trans = (t) => {
			const m = /(?:^|[;{\s])transition(?:-property)?\s*:\s*([^;}]*)/.exec(t);
			return m && !/^\s*none\s*$/.test(m[1]) ? 'transition' : '';
		};
		for (const sh of document.styleSheets) {
			let rules;
			try { rules = sh.cssRules; } catch (e) { continue; }
			for (const ru of rules) {
				const t = ru._t || '';
				if (t.indexOf('transition') < 0 || /^\s*@/.test(t) || !ru.selectorText)
					continue;
				if (!trans(t.slice(t.indexOf('{'))))
					continue;
				let els;
				try { els = document.querySelectorAll(ru.selectorText); } catch (e) { continue; }
				for (const el of els)
					add(el, 'transition', t.slice(t.indexOf('{')));
			}
		}
		for (const el of document.querySelectorAll('[style*=transition]'))
			add(el, trans(';' + (el.getAttribute('style') || '')), el.getAttribute('style') || '');
	} catch (e) {}
	return r;
}
let animseq = 0;
function waoffsets(fr) {
	// missing offsets spaced evenly between known ones (Web Animations 1 §5.3.4)
	const n = fr.length;
	if (n === 0)
		return;
	if (fr[0].offset == null)
		fr[0].offset = n === 1 ? 1 : 0;
	if (fr[n - 1].offset == null)
		fr[n - 1].offset = 1;
	for (let i = 1; i < n; i++)
		if (fr[i].offset == null) {
			let j = i;
			while (fr[j].offset == null)
				j++;
			const a = fr[i - 1].offset, b = fr[j].offset;
			for (let k = i; k < j; k++)
				fr[k].offset = a + (b - a) * (k - i + 1) / (j - i + 1);
		}
}
function wakeyframes(kf) {
	const fr = [];
	if (kf == null)
		return fr;
	if (Array.isArray(kf) || typeof kf[Symbol.iterator] === 'function') {
		for (const k of kf) {
			const f = {offset: k.offset == null ? null : +k.offset, easing: k.easing, composite: k.composite, props: {}};
			for (const p of Object.keys(k))
				if (p !== 'offset' && p !== 'easing' && p !== 'composite')
					f.props[p] = str(k[p]);
			fr.push(f);
		}
		waoffsets(fr);
		return fr;
	}
	// property-indexed: each property's values spaced evenly
	const byoff = new Map();
	for (const p of Object.keys(kf)) {
		if (p === 'offset' || p === 'easing' || p === 'composite')
			continue;
		const vs = Array.isArray(kf[p]) ? kf[p] : [kf[p]];
		vs.forEach((v, i) => {
			const o = vs.length === 1 ? 1 : i / (vs.length - 1);
			if (!byoff.has(o))
				byoff.set(o, {offset: o, props: {}});
			byoff.get(o).props[p] = str(v);
		});
	}
	return [...byoff.values()].sort((x, y) => x.offset - y.offset);
}
class KeyframeEffect {
	constructor(target, kf, opts) {
		this.target = target;
		this._frames = wakeyframes(kf);
		this.pseudoElement = opts && typeof opts === 'object' && opts.pseudoElement ? str(opts.pseudoElement).replace(/^:(?=(before|after|first-l)[a-z]*$)/, '::') : null;
		const t = {delay: 0, endDelay: 0, duration: 0, iterations: 1, direction: 'normal', fill: 'auto', easing: 'linear', composite: 'replace'};
		if (typeof opts === 'number')
			t.duration = opts;
		else if (opts && typeof opts === 'object')
			for (const k of Object.keys(t))
				if (opts[k] !== undefined && opts[k] !== 'auto')
					t[k] = opts[k];
		this._t = t;
	}
	getTiming() { return Object.assign({}, this._t); }
	getComputedTiming() { return Object.assign({}, this._t, {activeDuration: this._t.duration * this._t.iterations}); }
	updateTiming(o) { Object.assign(this._t, o || {}); }
	getKeyframes() { return this._frames.map((f) => Object.assign({offset: f.offset, easing: f.easing || 'linear'}, f.props)); }
	setKeyframes(kf) { this._frames = wakeyframes(kf); }
}
globalThis.KeyframeEffect = KeyframeEffect;
// Scroll-driven Animations 1: a timeline that is how far a scroller is
// scrolled, or a subject through it.  Layout knows where that is: the
// style engine is told which, as animation-timeline names one
class AnimationTimeline { get duration() { return null; } }
class DocumentTimeline extends AnimationTimeline {
	constructor(o) {
		super();
		hidden(this, {_o: o && +o.originTime || 0});
	}
	get currentTime() { return N.now() - this._o; }
}
globalThis.DocumentTimeline = DocumentTimeline;
class ScrollTimeline extends AnimationTimeline {
	constructor(o) {
		super();
		o = o || {};
		hidden(this, {_src: o.source === undefined ? document.scrollingElement : o.source, _ax: o.axis === undefined ? 'block' : str(o.axis)});
	}
	get source() { return this._src; }
	get axis() { return this._ax; }
	get duration() { return CSS.percent(100); }
	get currentTime() {
		const s = this._src;
		if (!s)
			return null;
		const x = this._ax === 'x' || this._ax === 'inline';
		const most = x ? s.scrollWidth - s.clientWidth : s.scrollHeight - s.clientHeight;
		return most > 0 ? CSS.percent(Math.abs(x ? s.scrollLeft : s.scrollTop) / most * 100) : null;
	}
	_css() {
		if (!this._src)
			return 'none';
		const i = idof(this._src);
		return `scroll(${isviewportel(i) ? rootel() : i} ${this._ax})`;
	}
}
class ViewTimeline extends ScrollTimeline {
	constructor(o) {
		super({source: null, axis: o && o.axis});
		o = o || {};
		const l = o.inset === undefined ? [] : Array.isArray(o.inset) ? o.inset : [o.inset];
		hidden(this, {_subj: o.subject || null, _inset: l.map(String).join(' ')});
	}
	get subject() { return this._subj; }
	get source() {
		for (let e = this._subj && this._subj.parentElement; e; e = e.parentElement) {
			const s = getComputedStyle(e);
			if (!/visible|clip/.test(s.overflowY) || !/visible|clip/.test(s.overflowX))
				return e;
		}
		return this._subj && this._subj.isConnected ? document.scrollingElement : null;
	}
	get currentTime() { return null; }
	_css() { return this._subj ? `view(${idof(this._subj)} ${this._ax} ${this._inset})` : 'none'; }
}
globalThis.AnimationTimeline = AnimationTimeline;
globalThis.ScrollTimeline = ScrollTimeline;
globalThis.ViewTimeline = ViewTimeline;
const rangeend = (r) => r == null || r === '' ? 'normal' : typeof r === 'object' && r.rangeName ? `${r.rangeName === 'none' ? '' : r.rangeName} ${r.offset || ''}` : String(r);
let doctimeline = null;
// those running at another speed than 1: style's clock has only that one,
// so it is told where they are, each frame
const RATED = new Set();
function rated() {
	for (const a of RATED)
		if (a._state !== 'running' || a._rate === 1 || a._scrolled())
			RATED.delete(a);
		else
			a._sync();
}
class Animation extends EventTarget {
	constructor(effect, timeline) {
		super();
		this.effect = effect || null;
		this.id = '';
		hidden(this, {_rate: 1});
		this.onfinish = null;
		this.oncancel = null;
		this._n = animseq++;
		this._start = null;	// ms on the document's clock
		this._held = null;	// current time while paused
		this._state = 'idle';
		this.ready = Promise.resolve(this);
		this.finished = new Promise((r) => { this._fin = r; });
		hidden(this, {_line: timeline !== undefined ? timeline : globalThis.document ? document.timeline : null, _r0: 'normal', _r1: 'normal'});
	}
	get playbackRate() { return this._rate; }
	// (its current time stays as it is)
	set playbackRate(r) {
		const ct = this._held == null && !this._scrolled() ? this.currentTime : null;
		this._rate = +r;
		if (ct != null && this._rate)
			this._start = performance.now() - ct / this._rate;
		if (this._rate !== 1 && this._state === 'running') {
			RATED.add(this);
			this._arm();
		}
		this._sync();
	}
	get timeline() { return this._line; }
	set timeline(t) { this._line = t; this._sync(); }
	get rangeStart() { return this._r0; }
	set rangeStart(r) { this._r0 = rangeend(r); this._sync(); }
	get rangeEnd() { return this._r1; }
	set rangeEnd(r) { this._r1 = rangeend(r); this._sync(); }
	_scrolled() { return this._line instanceof ScrollTimeline; }
	get playState() { return this._state; }
	get pending() { return false; }
	get startTime() { return this._start; }
	set startTime(v) { this._start = v == null ? null : +v; this._held = null; this._state = 'running'; this._sync(); }
	get currentTime() {
		if (this._held != null)
			return this._held;
		if (this._start == null)
			return null;
		if (this._scrolled())
			return this._line.currentTime;
		return (performance.now() - this._start) * this.playbackRate;
	}
	set currentTime(v) {
		if (v instanceof CSSUnitValue && v.unit === 'percent') {
			const t = this.effect && this.effect._t;
			v = t ? v.value / 100 * (t.delay + (+t.duration || 1000) * t.iterations + t.endDelay) : 0;
		}
		v = +v;
		if (this._held != null || this._state === 'idle')
			this._held = v;
		else
			this._start = performance.now() - v / this.playbackRate;
		this._sync();
	}
	play() {
		if (this._scrolled())
			this._start = this._held = null;	// (where its timeline is)
		if (this._held != null && this._state === 'paused') {
			this._start = performance.now() - this._held;
			this._held = null;
		} else if (this._start == null)
			this._start = performance.now();
		this._state = 'running';
		this._sync();
		this._arm();
	}
	// finished when its time runs out, not only when finish() is called
	// (testcommon.js's waitForCompositorReady awaits a 1 ms animation)
	_arm() {
		const t = this.effect ? this.effect._t : null;
		if (!t || !this._rate || this._scrolled())
			return;
		const back = this._rate < 0;
		const end = back ? 0 : t.delay + t.duration * t.iterations + t.endDelay;
		const ct = this.currentTime;
		if (!isFinite(end) || ct == null)
			return;
		setTimeout(() => {
			if (this._state !== 'running')
				return;
			if (back !== this._rate < 0)
				return;
			if (back ? this.currentTime > end : this.currentTime < end) {
				this._arm();	// (early by a rounding)
				return;
			}
			this._held = end;
			this._state = 'finished';
			this._sync();
			this._fin(this);
			if (typeof this.onfinish === 'function')
				this.onfinish({type: 'finish', target: this, currentTime: end});
		}, Math.max(0, (end - ct) / this.playbackRate));
	}
	pause() {
		if (this._held == null)
			this._held = this._start == null ? 0 : this.currentTime;
		this._state = 'paused';
		this._sync();
	}
	finish() {
		const t = this.effect ? this.effect._t : null;
		if (t) {
			const end = this._rate < 0 ? 0 : t.delay + t.duration * t.iterations + t.endDelay;
			this._held = end;
			this._state = 'finished';
			this._sync();
		}
		this._fin(this);
	}
	cancel() {
		this._state = 'idle';
		this._start = this._held = null;
		this._sync();
	}
	reverse() {
		if (this._state === 'finished' || this._state === 'idle') {
			// played again, from the end it is to leave
			const t = this.effect && this.effect._t;
			this._rate = -this._rate;
			this._start = performance.now() - (this._rate < 0 && t ? (t.delay + t.duration * t.iterations + t.endDelay) / this._rate : 0);
			this._held = null;
			this._state = 'running';
			this.playbackRate = this._rate;
		} else
			this.playbackRate = -this._rate;
	}
	updatePlaybackRate(r) { this.playbackRate = r; }
	persist() {}
	commitStyles() {}
	_sync() {
		const e = this.effect;
		if (!e || !e.target)
			return;
		const i = idof(e.target);
		let l = scriptanims.get(i) || [];
		if (this._state === 'idle')
			l = l.filter((a) => a !== this);
		else if (!l.includes(this))
			l.push(this);
		if (l.length)
			scriptanims.set(i, l);
		else
			scriptanims.delete(i);
		const lines = [];
		const kfs = [], list = [], pe = e.pseudoElement || '';
		for (const a of l) {
			if ((a.effect.pseudoElement || '') !== pe)
				continue;
			const t = a.effect._t, nm = 'wa' + a._n;
			kfs.push(`@keyframes ${nm} {` + a.effect._frames.map((f) =>
				`${+(f.offset * 100).toFixed(6)}% {` + Object.keys(f.props).map((p) =>
					`${p.startsWith('--') ? p : kebab(p)}: ${f.props[p]};`).join(' ') +
				(f.easing ? ` animation-timing-function: ${f.easing};` : '') +
				((f.composite || t.composite) && (f.composite || t.composite) !== 'auto' ? ` animation-composition: ${f.composite && f.composite !== 'auto' ? f.composite : t.composite};` : '') + '}').join(' ') + '}');
			// CSS's time is the document's: a delay that puts its start where the animation's is
			// (at another speed, or backwards: where it is now)
			const at = a._held != null ? a._held : a._rate !== 1 && !a._scrolled() ? a.currentTime : null;
			const paused = at != null;
			const by = a._scrolled() && !paused;
			lines.push(by ? `${a._line._css()} / ${a._r0} / ${a._r1}` : a._rate < 0 ? 'auto / back / normal' : 'auto');
			const delay = paused ? t.delay - at : by ? t.delay : t.delay + a._start;
			const fill = t.fill === 'auto' ? 'none' : t.fill;
			const it = t.iterations === Infinity ? 'infinite' : t.iterations;
			list.push(`${nm} ${Math.min(+t.duration || (by ? 1000 : 0), 1e12)}ms ${t.easing && t.easing !== 'linear' ? t.easing : 'linear'} ${delay}ms ${it} ${t.direction} ${fill} ${paused ? 'paused' : 'running'}`);
		}
		if (list.length) {
			N.setattr(i, '\u0000keyframes' + pe, kfs.join('\n'));
			N.setattr(i, '\u0000animation' + pe, list.join(', '));
			if (lines.some((x) => x !== 'auto'))
				N.setattr(i, '\u0000animline' + pe, lines.join(', '));
			else
				N.delattr(i, '\u0000animline' + pe);
			// the page's time now: begun by then, whatever moment is drawn
			N.setattr(i, '\u0000animnow', String(performance.now() / 1000));
		} else {
			N.delattr(i, '\u0000keyframes' + pe);
			N.delattr(i, '\u0000animation' + pe);
			N.delattr(i, '\u0000animline' + pe);
			if (!l.length)
				N.delattr(i, '\u0000animnow');
		}
	}
}
globalThis.Animation = Animation;

function svgesc(s) { return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;'); }
// Typed OM, read alone: a computed value as its text, an image's drawn to a canvas
class CSSStyleValue { constructor(s) { hidden(this, {_s: s}); } toString() { return this._s; } }
class CSSImageValue extends CSSStyleValue { constructor(s, u) { super(s); hidden(this, {_u: u}); } }
class CSSKeywordValue extends CSSStyleValue { get value() { return this._s; } }
// a numeric value; a bare number stands for CSS.number of it
function cssnum(v) { return v instanceof CSSNumericValue ? v : new CSSUnitValue(+v, 'number'); }
const inmath = (v) => v instanceof CSSMathValue ? v._in() : String(v);
class CSSNumericValue extends CSSStyleValue {
	add(...v) { return new CSSMathSum(this, ...v); }
	sub(...v) { return new CSSMathSum(this, ...v.map((x) => new CSSMathNegate(x))); }
	mul(...v) { return new CSSMathProduct(this, ...v); }
	div(...v) { return new CSSMathProduct(this, ...v.map((x) => new CSSMathInvert(x))); }
	min(...v) { return new CSSMathMin(this, ...v); }
	max(...v) { return new CSSMathMax(this, ...v); }
}
class CSSUnitValue extends CSSNumericValue {
	constructor(v, u) { super(''); hidden(this, {_v: +v, _n: str(u).toLowerCase()}); }
	get value() { return this._v; }
	set value(v) { this._v = +v; }
	get unit() { return this._n; }
	toString() { return this._v + (this._n === 'number' ? '' : this._n === 'percent' ? '%' : this._n); }
}
class CSSMathValue extends CSSNumericValue {
	constructor(op, l) { super(''); hidden(this, {_op: op, _l: l.map(cssnum)}); }
	get operator() { return this._op; }
	get values() { return this._l; }
	toString() { const t = this._in(); return /^(calc|min|max|clamp)\(/.test(t) ? t : 'calc' + (t[0] === '(' ? t : '(' + t + ')'); }
}
class CSSMathSum extends CSSMathValue {
	constructor(...l) { super('sum', l); }
	_in() { return '(' + this._l.map((v, k) => (k === 0 ? '' : v instanceof CSSMathNegate ? ' - ' : ' + ') + (k !== 0 && v instanceof CSSMathNegate ? inmath(v.value) : inmath(v))).join('') + ')'; }
}
class CSSMathProduct extends CSSMathValue {
	constructor(...l) { super('product', l); }
	_in() { return '(' + this._l.map((v, k) => (k === 0 ? '' : v instanceof CSSMathInvert ? ' / ' : ' * ') + (k !== 0 && v instanceof CSSMathInvert ? inmath(v.value) : inmath(v))).join('') + ')'; }
}
class CSSMathNegate extends CSSMathValue {
	constructor(v) { super('negate', [v]); }
	get value() { return this._l[0]; }
	_in() { return '(-1 * ' + inmath(this._l[0]) + ')'; }
}
class CSSMathInvert extends CSSMathValue {
	constructor(v) { super('invert', [v]); }
	get value() { return this._l[0]; }
	_in() { return '(1 / ' + inmath(this._l[0]) + ')'; }
}
class CSSMathMin extends CSSMathValue {
	constructor(...l) { super('min', l); }
	_in() { return 'min(' + this._l.map(inmath).join(', ') + ')'; }
}
class CSSMathMax extends CSSMathValue {
	constructor(...l) { super('max', l); }
	_in() { return 'max(' + this._l.map(inmath).join(', ') + ')'; }
}
class CSSMathClamp extends CSSMathValue {
	constructor(a, b, c) { super('clamp', [a, b, c]); }
	get lower() { return this._l[0]; }
	get value() { return this._l[1]; }
	get upper() { return this._l[2]; }
	_in() { return 'clamp(' + this._l.map(inmath).join(', ') + ')'; }
}
// the parts of a transform
class CSSTransformComponent {
	constructor(f, l, is2D) { hidden(this, {_f: f, _l: l}); this.is2D = is2D; }
	toString() { return this._f + '(' + this._l.join(', ') + ')'; }
}
class CSSTranslate extends CSSTransformComponent {
	constructor(x, y, z) { super(z === undefined ? 'translate' : 'translate3d', z === undefined ? [x, y] : [x, y, z], z === undefined); }
}
class CSSRotate extends CSSTransformComponent {
	constructor(...a) { super(a.length === 1 ? 'rotate' : 'rotate3d', a.map(cssnum), a.length === 1); }
	get angle() { return this._l[this._l.length - 1]; }
}
class CSSScale extends CSSTransformComponent {
	constructor(x, y, z) { super(z === undefined ? 'scale' : 'scale3d', (z === undefined ? [x, y] : [x, y, z]).map(cssnum), z === undefined); }
}
class CSSSkew extends CSSTransformComponent { constructor(x, y) { super('skew', [x, y], true); } }
class CSSSkewX extends CSSTransformComponent { constructor(x) { super('skewX', [x], true); } }
class CSSSkewY extends CSSTransformComponent { constructor(y) { super('skewY', [y], true); } }
class CSSPerspective extends CSSTransformComponent { constructor(l) { super('perspective', [l], false); } }
class CSSMatrixComponent extends CSSTransformComponent {
	constructor(m) { super('', [], m.is2D); this.matrix = m; }
	toString() { return String(this.matrix); }
}
class CSSTransformValue extends CSSStyleValue {
	constructor(l) { super(''); hidden(this, {_l: [...l]}); this._l.forEach((c, k) => { this[k] = c; }); }
	get length() { return this._l.length; }
	get is2D() { return this._l.every((c) => c.is2D); }
	[Symbol.iterator]() { return this._l[Symbol.iterator](); }
	toString() { return this._l.join(' '); }
}
class CSSVariableReferenceValue {
	constructor(v, f = null) { this.variable = str(v); this.fallback = f; }
	toString() { return 'var(' + this.variable + (this.fallback ? ',' + this.fallback : '') + ')'; }
}
class CSSUnparsedValue extends CSSStyleValue {
	constructor(l) { super(''); hidden(this, {_l: [...l]}); }
	get length() { return this._l.length; }
	[Symbol.iterator]() { return this._l[Symbol.iterator](); }
	toString() { return this._l.join(''); }
}
CSSStyleValue.parse = (p, t) => stylevalue(str(t));
CSSStyleValue.parseAll = (p, t) => [stylevalue(str(t))];
CSSNumericValue.parse = (t) => stylevalue(str(t));
function stylevalue(s) {
	let m = /^url\("([^"]*)"\)$/.exec(s);
	if (m)
		return new CSSImageValue(s, m[1]);
	m = /^\s*([-+]?[0-9.]+(?:e[-+]?[0-9]+)?)([a-z]+|%|)\s*$/i.exec(s);
	if (m)
		return new CSSUnitValue(+m[1], {'': 'number', '%': 'percent'}[m[2]] || m[2]);
	return /^[a-z-]+$/i.test(s) ? new CSSKeywordValue(s) : new CSSStyleValue(s);
}
class StylePropertyMapReadOnly {
	constructor(el) { hidden(this, {_el: el}); }
	get(p) {
		const s = computedstyle(nodeid(this._el)).getPropertyValue(str(p));
		if (!s)
			return undefined;
		return stylevalue(s);
	}
	getAll(p) { const v = this.get(p); return v === undefined ? [] : [v]; }
	has(p) { return this.get(p) !== undefined; }
}
// an element's style attribute as typed values
class StylePropertyMap extends StylePropertyMapReadOnly {
	get(p) {
		const s = this._el.style.getPropertyValue(str(p));
		return s ? stylevalue(s) : undefined;
	}
	set(p, ...v) { this._el.style.setProperty(str(p), v.map(String).join(', ')); }
	append(p, ...v) {
		const s = this._el.style.getPropertyValue(str(p));
		this.set(p, ...(s ? [s] : []), ...v);
	}
	delete(p) { this._el.style.removeProperty(str(p)); }
	clear() { this._el.removeAttribute('style'); }
	get size() { return this._el.style.length; }
}
const STYLEMAPS = new WeakMap();
// canvas.js
// media.js
htmlclass('HTMLSourceElement', ['source'], [['src', 'src', 'u'], ['type'], ['srcset'], ['sizes'], ['media']]);
htmlclass('HTMLPictureElement', ['picture']);
htmlclass('HTMLBodyElement', ['body'], [['text', 'text', 'z'], ['link', 'link', 'z'], ['vLink', 'vlink', 'z'], ['aLink', 'alink', 'z'], ['bgColor', 'bgcolor', 'z'], ['background']]);
handlerprops(G.HTMLBodyElement.prototype, WINDOWEVENTS);
htmlclass('HTMLHeadElement', ['head']);
htmlclass('HTMLHtmlElement', ['html'], [['version']]);
htmlclass('HTMLDivElement', ['div'], [['align']]);
htmlclass('HTMLSpanElement', ['span']);
htmlclass('HTMLParagraphElement', ['p'], [['align']]);
htmlclass('HTMLHeadingElement', ['h1', 'h2', 'h3', 'h4', 'h5', 'h6'], [['align']]);
htmlclass('HTMLUListElement', ['ul'], [['type'], ['compact', 'compact', 'b']]);
htmlclass('HTMLOListElement', ['ol'], [['start', 'start', 'n', 1], ['reversed', 'reversed', 'b'], ['type'], ['compact', 'compact', 'b']]);
htmlclass('HTMLLIElement', ['li'], [['value', 'value', 'n'], ['type']]);
htmlclass('HTMLDListElement', ['dl'], [['compact', 'compact', 'b']]);
htmlclass('HTMLPreElement', ['pre', 'listing', 'xmp'], [['width', 'width', 'n']]);
htmlclass('HTMLQuoteElement', ['blockquote', 'q'], [['cite', 'cite', 'u']]);
htmlclass('HTMLBRElement', ['br'], [['clear']]);
htmlclass('HTMLHRElement', ['hr'], [['align'], ['color'], ['noShade', 'noshade', 'b'], ['size'], ['width']]);
htmlclass('HTMLTableElement', ['table'], [['align'], ['border'], ['frame'], ['rules'], ['summary'], ['width'],
	['bgColor', 'bgcolor', 'z'], ['cellPadding', 'cellpadding', 'z'], ['cellSpacing', 'cellspacing', 'z']]);
defineProperty(G.HTMLTableElement.prototype, 'rows', {get() { return collection(select(idof(this), 'tr', true)); }, configurable: true});
defineProperty(G.HTMLTableElement.prototype, 'tBodies', {get() { return collection(N.children(idof(this), true).filter((c) => N.name(c) === 'tbody')); }, configurable: true});
htmlclass('HTMLTableSectionElement', ['tbody', 'thead', 'tfoot'], CELLALIGN);
defineProperty(G.HTMLTableSectionElement.prototype, 'rows', {get() { return collection(N.children(idof(this), true).filter((c) => N.name(c) === 'tr')); }, configurable: true});
htmlclass('HTMLTableRowElement', ['tr'], [...CELLALIGN, ['bgColor', 'bgcolor', 'z']]);
defineProperty(G.HTMLTableRowElement.prototype, 'cells', {get() { return collection(N.children(idof(this), true).filter((c) => N.name(c) === 'td' || N.name(c) === 'th')); }, configurable: true});
htmlclass('HTMLTableCellElement', ['td', 'th'], [['colSpan', 'colspan', 'C', [1, 1, 1000]],
	['rowSpan', 'rowspan', 'C', [1, 0, 65534]], ['headers'], ['scope', 'scope', 'e', {k: ['row', 'col', 'rowgroup', 'colgroup']}],
	['abbr'], ['axis'], ['height'], ['width'], ['noWrap', 'nowrap', 'b'], ['bgColor', 'bgcolor', 'z'], ...CELLALIGN]);
htmlclass('HTMLTableCaptionElement', ['caption'], [['align']]);
htmlclass('HTMLTableColElement', ['col', 'colgroup'], [['span', 'span', 'C', [1, 1, 1000]], ['width'], ...CELLALIGN]);
htmlclass('HTMLDetailsElement', ['details'], [['open', 'open', 'b'], ['name']]);
htmlclass('HTMLDialogElement', ['dialog'], [['open', 'open', 'b']]);
hidden(G.HTMLDialogElement.prototype, {
	show() { this.open = true; },
	showModal() {
		const i = idof(this), modal = N.attr(i, '\u0000modal') !== null;
		if (this.open) {
			if (modal)
				return;
			throw new DOMException("Failed to execute 'showModal' on 'HTMLDialogElement': The element already has an 'open' attribute, and therefore cannot be opened modally.", 'InvalidStateError');
		}
		if (!this.isConnected)
			throw new DOMException("Failed to execute 'showModal' on 'HTMLDialogElement': The element is not in a Document.", 'InvalidStateError');
		N.setattr(i, '\u0000modal', String(++toplayers));	// layout, :modal and the top layer read it
		this.open = true;
	},
	close(v) {
		if (!this.open)
			return;
		this.open = false;
		N.delattr(idof(this), '\u0000modal');
		if (v !== undefined)
			this.returnValue = str(v);
		fire(this, 'close', {});
	},
});
htmlclass('HTMLMapElement', ['map'], [['name']]);
htmlclass('HTMLModElement', ['ins', 'del'], [['cite', 'cite', 'u'], ['dateTime', 'datetime']]);
htmlclass('HTMLTimeElement', ['time'], [['dateTime', 'datetime']]);
htmlclass('HTMLDataElement', ['data'], [['value']]);
htmlclass('HTMLDataListElement', ['datalist']);
htmlclass('HTMLOptGroupElement', ['optgroup'], [['disabled', 'disabled', 'b'], ['label']]);
htmlclass('HTMLProgressElement', ['progress'], [['max', 'max', 'D', 1]]);
htmlclass('HTMLMeterElement', ['meter']);
htmlclass('HTMLSlotElement', ['slot'], [['name']]);
hidden(G.HTMLSlotElement.prototype, {
	assignedNodes(opts) { return slotted(idof(this), !!(opts && opts.flatten)).map(wrap); },
	assignedElements(opts) { return slotted(idof(this), !!(opts && opts.flatten)).filter((i) => N.kind(i) === ELEMENT).map(wrap); },
	assign() {},
});
htmlclass('HTMLMenuElement', ['menu'], [['compact', 'compact', 'b']]);
htmlclass('HTMLDirectoryElement', ['dir'], [['compact', 'compact', 'b']]);
htmlclass('HTMLMarqueeElement', ['marquee'], [['behavior', 'behavior', 'e', {k: ['scroll', 'slide', 'alternate'], m: 'scroll'}],
	['bgColor', 'bgcolor'], ['direction', 'direction', 'e', {k: ['up', 'right', 'down', 'left'], m: 'left'}], ['height'],
	['hspace', 'hspace', 'U'], ['scrollAmount', 'scrollamount', 'U', 6], ['scrollDelay', 'scrolldelay', 'U', 85],
	['trueSpeed', 'truespeed', 'b'], ['vspace', 'vspace', 'U'], ['width']]);
hidden(G.HTMLMarqueeElement.prototype, {start() {}, stop() {}});
htmlclass('HTMLParamElement', ['param'], [['name'], ['value'], ['type'], ['valueType', 'valuetype']]);
htmlclass('HTMLFontElement', ['font'], [['color', 'color', 'z'], ['face'], ['size']]);
const HTMLUnknownElement = htmlclass('HTMLUnknownElement', []);
const KNOWNTAGS = new Set(('abbr address article aside b bdi bdo cite code dd dfn dt em figcaption figure footer ' +
	'header hgroup i kbd main mark nav noscript rp rt ruby s samp search section small strong sub summary sup u var ' +
	'wbr center tt big strike nobr acronym basefont bgsound blink marquee noembed noframes plaintext image').split(' '));

class SVGElement extends Element {
	get style() { return inlinestyle(idof(this)); }
	get dataset() { return dataset(idof(this)); }
	get ownerSVGElement() { const p = this.parentElement; return p ? p.closest('svg') : null; }
	getBBox() { const r = N.bbox(idof(this)); return r.length === 4 ? new DOMRect(...r) : new DOMRect(0, 0, 0, 0); }
	focus() {}
	blur() {}
}
handlerprops(SVGElement.prototype, EVENTNAMES);
for (const C of [HTMLElement, SVGElement])
	defineProperty(C.prototype, 'attributeStyleMap', {get() {
		if (!STYLEMAPS.has(this))
			STYLEMAPS.set(this, new StylePropertyMap(this));
		return STYLEMAPS.get(this);
	}, enumerable: true, configurable: true});
Object.assign(globalThis, {CSSStyleValue, CSSImageValue, CSSKeywordValue, CSSNumericValue, CSSUnitValue, StylePropertyMapReadOnly, StylePropertyMap,
	CSSMathValue, CSSMathSum, CSSMathProduct, CSSMathNegate, CSSMathInvert, CSSMathMin, CSSMathMax, CSSMathClamp,
	CSSTransformComponent, CSSTranslate, CSSRotate, CSSScale, CSSSkew, CSSSkewX, CSSSkewY, CSSPerspective, CSSMatrixComponent, CSSTransformValue,
	CSSVariableReferenceValue, CSSUnparsedValue});
hidden(Element.prototype, {computedStyleMap() { return new StylePropertyMapReadOnly(this); }});
// a transform attribute's list (SVG 2 §8.8), read; what is written goes to
// the attribute
class SVGTransform {
	constructor(type = 0, matrix = new DOMMatrix(), angle = 0) { hidden(this, {type, matrix, angle}); }
	setMatrix(m) { this.type = 1; this.matrix = DOMMatrix.fromMatrix(m); this.angle = 0; this._put(); }
	setTranslate(x, y) { this.type = 2; this.matrix = new DOMMatrix([1, 0, 0, 1, +x, +y]); this.angle = 0; this._put(); }
	setScale(x, y) { this.type = 3; this.matrix = new DOMMatrix([+x, 0, 0, +y, 0, 0]); this.angle = 0; this._put(); }
	setRotate(a, x, y) { this.type = 4; this.matrix = new DOMMatrix().translate(+x, +y).rotate(+a).translate(-x, -y); this.angle = +a; this._put(); }
	setSkewX(a) { this.type = 5; this.matrix = new DOMMatrix([1, 0, Math.tan(a * Math.PI / 180), 1, 0, 0]); this.angle = +a; this._put(); }
	setSkewY(a) { this.type = 6; this.matrix = new DOMMatrix([1, Math.tan(a * Math.PI / 180), 0, 1, 0, 0]); this.angle = +a; this._put(); }
	_put() { if (this._list) this._list._put(); }
	_text() { const m = this.matrix; return `matrix(${[m.a, m.b, m.c, m.d, m.e, m.f].join(' ')})`; }
}
Object.assign(SVGTransform, {SVG_TRANSFORM_UNKNOWN: 0, SVG_TRANSFORM_MATRIX: 1, SVG_TRANSFORM_TRANSLATE: 2, SVG_TRANSFORM_SCALE: 3,
	SVG_TRANSFORM_ROTATE: 4, SVG_TRANSFORM_SKEWX: 5, SVG_TRANSFORM_SKEWY: 6});
class SVGTransformList {
	constructor(el, attr) {
		const l = [];
		for (const [, f, a] of (N.attr(idof(el), attr) || '').matchAll(/(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)/g)) {
			const v = a.trim().split(/[\s,]+/).map(Number), t = new SVGTransform();
			if (f === 'matrix') t.setMatrix(new DOMMatrix(v.length === 6 ? v : undefined));
			else if (f === 'translate') t.setTranslate(v[0], v[1] || 0);
			else if (f === 'scale') t.setScale(v[0], v[1] ?? v[0]);
			else if (f === 'rotate') t.setRotate(v[0], v[1] || 0, v[2] || 0);
			else if (f === 'skewX') t.setSkewX(v[0]);
			else t.setSkewY(v[0]);
			l.push(t);
		}
		hidden(this, {_el: el, _attr: attr, _l: l});
		for (const t of l)
			hidden(t, {_list: this});
		l.forEach((t, k) => { this[k] = t; });
	}
	get length() { return this._l.length; }
	get numberOfItems() { return this._l.length; }
	_put() { setattr(idof(this._el), this._attr, this._l.map((t) => t._text()).join(' ')); }
	_set(l) {
		for (let k = 0; k < this._l.length; k++)
			delete this[k];
		this._l = l;
		l.forEach((t, k) => { hidden(t, {_list: this}); this[k] = t; });
		this._put();
	}
	clear() { this._set([]); }
	initialize(t) { this._set([t]); return t; }
	getItem(k) {
		if (!(k >= 0 && k < this._l.length))
			throw domerr('IndexSizeError', 'The index is not in the list.');
		return this._l[k];
	}
	appendItem(t) { this._set([...this._l, t]); return t; }
	insertItemBefore(t, k) { const l = [...this._l]; l.splice(k, 0, t); this._set(l); return t; }
	replaceItem(t, k) { this.getItem(k); const l = [...this._l]; l[k] = t; this._set(l); return t; }
	removeItem(k) { const t = this.getItem(k), l = [...this._l]; l.splice(k, 1); this._set(l); return t; }
	createSVGTransformFromMatrix(m) { const t = new SVGTransform(); t.setMatrix(m); return t; }
	consolidate() {
		if (!this._l.length)
			return null;
		const t = this.createSVGTransformFromMatrix(this._l.reduce((m, x) => m.multiply(x.matrix), new DOMMatrix()));
		this._set([t]);
		return t;
	}
	[Symbol.iterator]() { return this._l[Symbol.iterator](); }
}
const SVGGRAPHICS = new Set(['a', 'circle', 'clipPath', 'defs', 'ellipse', 'foreignObject', 'g', 'image', 'line', 'path', 'polygon', 'polyline',
	'rect', 'switch', 'text', 'textPath', 'tspan', 'use']);
class SVGGraphicsElement extends SVGElement {
	get transform() { const l = new SVGTransformList(this, 'transform'); return {baseVal: l, animVal: l}; }
}
// an attribute's length (SVG 2 §4.3.5): what is written goes to it
const SVGUNITS = ['', '', '%', 'em', 'ex', 'px', 'cm', 'mm', 'in', 'pt', 'pc'];
const SVGPX = [0, 1, 0, 0, 0, 1, 96 / 2.54, 96 / 25.4, 96, 4 / 3, 16];
class SVGLength {
	constructor(el, attr, dflt = '0') { hidden(this, {_el: el, _attr: attr, _s: dflt}); }
	_get() {
		const v = this._el ? N.attr(idof(this._el), this._attr) : null;
		const m = /^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)\s*(%|[a-z]*)\s*$/i.exec(v === null ? this._s : v);
		const u = m ? m[2] === '' ? 1 : SVGUNITS.indexOf(m[2].toLowerCase(), 2) : 0;
		return m && u > 0 ? [+m[1], u] : [0, 1];
	}
	_put(v, u) {
		this._s = v + SVGUNITS[u];
		if (this._el)
			setattr(idof(this._el), this._attr, this._s);
	}
	_per(u) {	// a unit's pixels
		if (SVGPX[u])
			return SVGPX[u];
		if (u === 2) {
			const s = this._el && this._el.ownerSVGElement;
			const r = s ? s.getBoundingClientRect() : {width: 0, height: 0}, vb = s ? s.viewBox.baseVal : {width: 0, height: 0};
			const w = vb.width || r.width, h = vb.height || r.height;
			return (/^(x|cx|rx|fx|width|x1|x2|dx|startOffset|textLength|markerWidth|refX)$/.test(this._attr) ? w :
				/^(y|cy|ry|fy|height|y1|y2|dy|markerHeight|refY)$/.test(this._attr) ? h : Math.sqrt((w * w + h * h) / 2)) / 100;
		}
		const f = this._el && this._el.isConnected ? parseFloat(computedstyle(idof(this._el)).fontSize) || 16 : 16;
		return u === 3 ? f : f / 2;
	}
	get unitType() { return this._get()[1]; }
	get valueInSpecifiedUnits() { return this._get()[0]; }
	set valueInSpecifiedUnits(v) { this._put(+v, this._get()[1]); }
	get value() { const [v, u] = this._get(); return v * this._per(u); }
	set value(v) { const u = this._get()[1], k = this._per(u); if (k) this._put(v / k, u); else this._put(+v, 1); }
	get valueAsString() { const [v, u] = this._get(); return v + SVGUNITS[u]; }
	set valueAsString(s) {
		s = str(s).trim();
		if (!/^[-+]?(\d+\.?\d*|\.\d+)(e[-+]?\d+)?(%|em|ex|px|cm|mm|in|pt|pc)?$/i.test(s))
			throw domerr('SyntaxError', `The value provided ('${s}') is invalid.`);
		this._s = s;
		if (this._el)
			setattr(idof(this._el), this._attr, s);
	}
	newValueSpecifiedUnits(u, v) {
		if (!(u >= 1 && u <= 10))
			throw domerr('NotSupportedError', 'Cannot set value with unknown or invalid units.');
		this._put(+v, u);
	}
	convertToSpecifiedUnits(u) { const px = this.value, k = this._per(u); if (k) this._put(px / k, u); }
}
Object.assign(SVGLength, {SVG_LENGTHTYPE_UNKNOWN: 0, SVG_LENGTHTYPE_NUMBER: 1, SVG_LENGTHTYPE_PERCENTAGE: 2, SVG_LENGTHTYPE_EMS: 3, SVG_LENGTHTYPE_EXS: 4,
	SVG_LENGTHTYPE_PX: 5, SVG_LENGTHTYPE_CM: 6, SVG_LENGTHTYPE_MM: 7, SVG_LENGTHTYPE_IN: 8, SVG_LENGTHTYPE_PT: 9, SVG_LENGTHTYPE_PC: 10});
// an attribute as an animated value: an enumeration by its number, a
// number, a string
class SVGAnimated {
	constructor(el, attr, get, put) { hidden(this, {_el: el, _attr: attr, _g: get, _p: put}); }
	get baseVal() { return this._g(N.attr(idof(this._el), this._attr)); }
	set baseVal(v) { setattr(idof(this._el), this._attr, this._p(v)); }
	get animVal() { return this.baseVal; }
}
const SVGUNITTYPES = ['userSpaceOnUse', 'objectBoundingBox'];
const svgenum = (words, dflt) => [(v) => { const k = words.indexOf(v === null ? dflt : v.trim()); return k + 1; }, (n) => {
	if (!(n >= 1 && n <= words.length))
		throw new TypeError('The enumeration value provided is out of range.');
	return words[n - 1];
}];
const svgnumber = (dflt) => [(v) => { const x = parseFloat(v); return isNaN(x) ? dflt : x; }, (v) => String(+v)];
// tag -> [property, attribute, kind]
const SVGMEMBERS = (() => {
	const t = Object.create(null), add = (tags, prop, get, attr = prop) => {
		for (const n of tags.split(' '))
			(t[n] = t[n] || []).push([prop, attr, get]);
	};
	const len = (dflt = '0') => (el, attr) => { const l = new SVGLength(el, attr, dflt); return {baseVal: l, animVal: l}; };
	const any = ([g, p]) => (el, attr) => new SVGAnimated(el, attr, g, p);
	const units = (d) => any(svgenum(SVGUNITTYPES, d));
	const list = (el, attr) => { const l = new SVGTransformList(el, attr); return {baseVal: l, animVal: l}; };
	const obb = 'objectBoundingBox', usr = 'userSpaceOnUse';
	add('clipPath', 'clipPathUnits', units(usr));
	add('mask', 'maskUnits', units(obb));
	add('mask', 'maskContentUnits', units(usr));
	add('filter', 'filterUnits', units(obb));
	add('filter', 'primitiveUnits', units(usr));
	add('linearGradient radialGradient', 'gradientUnits', units(obb));
	add('linearGradient radialGradient', 'spreadMethod', any(svgenum(['pad', 'reflect', 'repeat'], 'pad')));
	add('linearGradient radialGradient', 'gradientTransform', list);
	add('pattern', 'patternUnits', units(obb));
	add('pattern', 'patternContentUnits', units(usr));
	add('pattern', 'patternTransform', list);
	add('marker', 'markerUnits', any(svgenum([usr, 'strokeWidth'], 'strokeWidth')));
	add('text tspan textPath', 'lengthAdjust', any(svgenum(['spacing', 'spacingAndGlyphs'], 'spacing')));
	add('path rect circle ellipse line polyline polygon', 'pathLength', any(svgnumber(0)));
	add('stop', 'offset', any([(v) => { const x = parseFloat(v); return isNaN(x) ? 0 : /%\s*$/.test(v) ? x / 100 : x; }, (v) => String(+v)]));
	for (const k of ['x', 'y'])
		add('svg rect image use foreignObject', k, len());
	for (const k of ['width', 'height']) {
		add('svg', k, len('100%'));
		add('rect image use foreignObject', k, len());
	}
	for (const [k, d] of [['x', '-10%'], ['y', '-10%'], ['width', '120%'], ['height', '120%']])
		add('mask filter', k, len(d));
	for (const k of ['x', 'y', 'width', 'height'])
		add('pattern', k, len());
	for (const k of ['rx', 'ry'])
		add('rect ellipse', k, len());
	for (const k of ['cx', 'cy'])
		add('circle ellipse', k, len());
	add('circle', 'r', len());
	for (const k of ['x1', 'y1', 'x2', 'y2']) {
		add('line', k, len());
		add('linearGradient', k, len(k === 'x2' ? '100%' : '0%'));
	}
	for (const k of ['cx', 'cy', 'r'])
		add('radialGradient', k, len('50%'));
	for (const k of ['markerWidth', 'markerHeight'])
		add('marker', k, len('3'));
	for (const k of ['refX', 'refY'])
		add('marker', k, len());
	add('textPath', 'startOffset', len());
	add('text tspan textPath', 'textLength', len());
	add('a use image pattern linearGradient radialGradient textPath mpath feImage script', 'href', (el) => ({
		get baseVal() { const i = idof(el), h = N.attr(i, 'href'); return h !== null ? h : N.attr(i, 'xlink:href') || ''; },
		set baseVal(v) { const i = idof(el); setattr(i, N.attr(i, 'href') === null && N.attr(i, 'xlink:href') !== null ? 'xlink:href' : 'href', str(v)); },
		get animVal() { return this.baseVal; },
	}));
	return t;
})();
const SVGTAGCLASSES = Object.create(null);
// an SVG element's class by its tag: its base with the tag's own members
function svgclass(name, base) {
	if (!SVGMEMBERS[name] && !SVGSHAPES.has(name))
		return base;
	let C = SVGTAGCLASSES[name];
	if (!C) {
		C = SVGTAGCLASSES[name] = SVGSHAPES.has(name) ? class extends SVGGeometryElement {} : class extends base {};
		defineProperty(C, 'name', {value: 'SVG' + name[0].toUpperCase() + name.slice(1) + 'Element', configurable: true});
		defineProperty(C.prototype, Symbol.toStringTag, {value: C.name, configurable: true});
		for (const [prop, attr, get] of SVGMEMBERS[name] || [])
			defineProperty(C.prototype, prop, {get() { return get(this, attr); }, enumerable: true, configurable: true});
	}
	return C;
}
const SVGSHAPES = new Set(['path', 'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon']);
class SVGGeometryElement extends SVGGraphicsElement {
	_lines() {	// its outline, as points
		const p = new CPath(), i = idof(this), v = (k) => {
			const c = this.isConnected ? parseFloat(computedstyle(i)[k]) : NaN;
			return isNaN(c) ? this[k].baseVal.value : c;
		};
		const pts = () => (N.attr(i, 'points') || '').trim().split(/[\s,]+/).map(Number);
		switch (N.name(i)) {
		case 'path': {
			const m = /(?:^|;)\s*d\s*:\s*path\(\s*(["'])(.*?)\1/.exec(N.attr(i, 'style') || '');
			svgpath(p, m ? m[2] : N.attr(i, 'd') || '');
			break;
		}
		case 'line':
			p.move(this.x1.baseVal.value, this.y1.baseVal.value);
			p.line(this.x2.baseVal.value, this.y2.baseVal.value);
			break;
		case 'polyline': case 'polygon': {
			const l = pts();
			for (let k = 0; k + 1 < l.length; k += 2)
				k ? p.line(l[k], l[k + 1]) : p.move(l[0], l[1]);
			if (N.name(i) === 'polygon')
				p.close();
			break;
		}
		case 'rect': {
			const [x, y, w, h] = ['x', 'y', 'width', 'height'].map(v);
			if (w > 0 && h > 0)
				svgpath(p, `M${x} ${y}h${w}v${h}h${-w}z`);
			break;
		}
		default: {
			const x = v('cx'), y = v('cy'), e = N.name(i) === 'ellipse', a = v(e ? 'rx' : 'r'), b = e ? v('ry') : a;
			if (a > 0 && b > 0)
				svgpath(p, `M${x + a} ${y}A${a} ${b} 0 0 1 ${x} ${y + b}A${a} ${b} 0 0 1 ${x - a} ${y}A${a} ${b} 0 0 1 ${x} ${y - b}A${a} ${b} 0 0 1 ${x + a} ${y}z`);
		}
		}
		return p.lines().map((c) => c.closed ? [...c, c[0]] : c).filter((c) => c.length > 1);
	}
	getTotalLength() {
		let t = 0;
		for (const c of this._lines())
			for (let k = 1; k < c.length; k++)
				t += Math.hypot(c[k][0] - c[k - 1][0], c[k][1] - c[k - 1][1]);
		return t;
	}
	getPointAtLength(s) {
		s = Math.max(0, +s);
		let last = [0, 0];
		for (const c of this._lines())
			for (let k = 1; k < c.length; k++) {
				const [ax, ay] = c[k - 1], [bx, by] = last = c[k], w = Math.hypot(bx - ax, by - ay);
				if (w > 0 && s <= w)
					return new DOMPoint(ax + (bx - ax) * s / w, ay + (by - ay) * s / w);
				s -= w;
			}
		return new DOMPoint(last[0], last[1]);
	}
}
class SVGRectOf {	// a viewBox: writing a member writes the attribute
	constructor(el) { hidden(this, {_el: el}); }
	_get() {
		const v = (N.attr(idof(this._el), 'viewBox') || '').trim().split(/[\s,]+/).map(Number);
		return v.length === 4 && !v.some(isNaN) ? v : [0, 0, 0, 0];
	}
	_put(k, x) { const v = this._get(); v[k] = +x; setattr(idof(this._el), 'viewBox', v.join(' ')); }
}
['x', 'y', 'width', 'height'].forEach((nm, k) => defineProperty(SVGRectOf.prototype, nm, {
	get() { return this._get()[k]; }, set(v) { this._put(k, v); }, configurable: true, enumerable: true}));
class SVGSVGElement extends SVGGraphicsElement {
	get viewBox() { const r = new SVGRectOf(this); return {baseVal: r, animVal: r}; }
	// a script's zoom and pan of the whole drawing: page.b draws it so
	_pan() { return (N.attr(idof(this), '\u0000svgpan') || '1 0 0').split(' ').map(Number); }
	_setpan(k, v) { const p = this._pan(); p[k] = +v; if (p.every(isFinite) && !this.ownerSVGElement) setattr(idof(this), '\u0000svgpan', p.join(' ')); }
	get currentScale() { return this._pan()[0]; }
	set currentScale(v) { this._setpan(0, v); }
	get currentTranslate() {
		const el = this;
		return {get x() { return el._pan()[1]; }, set x(v) { el._setpan(1, v); }, get y() { return el._pan()[2]; }, set y(v) { el._setpan(2, v); }};
	}
	setCurrentTime(t) { setattr(idof(this), '\u0000svgtime', String(+t)); }
	getCurrentTime() { const t = N.attr(idof(this), '\u0000svgtime'); return t === null ? performance.now() / 1000 : +t; }
	get currentTime() { return this.getCurrentTime(); }
	set currentTime(t) { this.setCurrentTime(t); }
	pauseAnimations() { hidden(this, {_paused: true}); }
	unpauseAnimations() { hidden(this, {_paused: false}); }
	animationsPaused() { return !!this._paused; }
	createSVGPoint() { return {x: 0, y: 0, matrixTransform() { return this; }}; }
	// what feature tests ask for (Modernizr's svg test: createSVGRect,
	// without which python.org hid its icons as a browser without SVG)
	createSVGRect() { return new DOMRect(0, 0, 0, 0); }
	createSVGMatrix() { return new DOMMatrix(); }
	createSVGTransform() { const t = new SVGTransform(); t.setMatrix(new DOMMatrix()); return t; }
	createSVGTransformFromMatrix(m) { const t = new SVGTransform(); t.setMatrix(m); return t; }
	createSVGNumber() { return {value: 0}; }
	createSVGLength() { return {value: 0, unitType: 1, valueInSpecifiedUnits: 0, valueAsString: '0'}; }
}
// an animation element: what engine it moves is smil.b's, which reads the
// times a script began and ended it from an attribute of the browser's own
class SVGAnimationElement extends SVGElement {
	get targetElement() {
		const h = N.attr(idof(this), 'href') || N.attr(idof(this), 'xlink:href');
		return h ? document.getElementById(h.slice(1)) : this.parentElement;
	}
	_mark(a, off) {
		const i = idof(this), l = N.attr(i, a), t = this.ownerSVGElement ? this.ownerSVGElement.getCurrentTime() : 0;
		setattr(i, a, (l ? l + ' ' : '') + (t + (+off || 0)));
	}
	beginElement() { this.beginElementAt(0); }
	beginElementAt(o) { this._mark('\u0000begun', o); smiltimer(() => fire(this, 'beginEvent', {}), 1000 * o); }
	endElement() { this.endElementAt(0); }
	endElementAt(o) { this._mark('\u0000ended', o); smiltimer(() => fire(this, 'endEvent', {}), 1000 * o); }
	getStartTime() { return smilclock(N.attr(idof(this), 'begin') || '0'); }
	getSimpleDuration() { return smilclock(N.attr(idof(this), 'dur') || ''); }
}
const SMIL = new Set(['animate', 'set', 'animateTransform', 'animateMotion', 'animateColor']);
const smiltimer = (f, ms) => G.setTimeout(f, Math.max(0, ms || 0));
handlerprops(SVGAnimationElement.prototype, []);
for (const t of ['begin', 'end', 'repeat'])
	defineProperty(SVGAnimationElement.prototype, 'on' + t, {
		get() { return this['_on' + t] || null; },
		set(f) { hidden(this, {['_on' + t]: typeof f === 'function' ? f : null}); }, configurable: true, enumerable: true});
function smilclock(s) {
	const m = /^\s*([-+]?[0-9.]+)(ms|s|min|h|)\s*$/.exec(s);
	return m ? m[1] * {ms: 0.001, s: 1, min: 60, h: 3600, '': 1}[m[2]] : NaN;
}
// their begin and end events, for those that something waits for
function smilevents() {
	for (const nm of SMIL)
		for (const el of document.getElementsByTagName(nm)) {
			if (!(el instanceof SVGAnimationElement))
				continue;
			for (const t of ['begin', 'end']) {
				const src = N.attr(idof(el), 'on' + t);
				const f = src !== null ? inlinehandler(el, 'on' + t, src) : null;
				el.addEventListener(t + 'Event', (e) => { const g = el['on' + t] || f; if (g) g.call(el, e); });
			}
			// those that begin or end with another element's event (SMIL 3 §3.4: eventbase.click+1s)
			for (const t of ['begin', 'end'])
				for (const w of (N.attr(idof(el), t) || '').split(';')) {
					const m = /^\s*(?:([^\s.+]+)\.)?([A-Za-z]+)\s*(?:\+\s*([0-9.]+(?:ms|s|min|h|)))?\s*$/.exec(w);
					if (!m || ['begin', 'end', 'indefinite', 'repeat'].includes(m[2]))
						continue;
					const base = m[1] ? document.getElementById(m[1]) : el.targetElement;
					if (base)
						base.addEventListener(m[2], () => el[t + 'ElementAt'](m[3] ? smilclock(m[3]) : 0));
				}
			const now = performance.now() / 1000;
			const b = Math.min(...(N.attr(idof(el), 'begin') || '0').split(';').map(smilclock).filter((v) => !isNaN(v)));
			if (!isFinite(b))
				continue;
			smiltimer(() => fire(el, 'beginEvent', {}), 1000 * (b - now));
			const d = smilclock(N.attr(idof(el), 'dur') || ''), n = N.attr(idof(el), 'repeatCount');
			if (d > 0 && n !== 'indefinite')
				smiltimer(() => fire(el, 'endEvent', {}), 1000 * (b + d * (+n || 1) - now));
		}
}

class MathMLElement extends Element {
	get style() { return inlinestyle(idof(this)); }
}

class CharacterData extends Node {
	get data() { return N.data(idof(this)); }
	set data(v) { setdata(idof(this), v === null ? '' : str(v)); }
	get length() { return N.data(idof(this)).length; }
	appendData(s) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'appendData' on 'CharacterData': 1 argument required.");
		replacedata(idof(this), this.length, 0, str(s));
	}
	substringData(o, n) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'substringData' on 'CharacterData': 2 arguments required.");
		const d = this.data;
		o >>>= 0;
		if (o > d.length)
			throw domerr('IndexSizeError', 'The offset ' + o + ' is larger than the node\'s length (' + d.length + ').');
		return d.substr(o, n >>> 0);
	}
	insertData(o, s) { replacedata(idof(this), o >>> 0, 0, str(s)); }
	deleteData(o, n) { replacedata(idof(this), o >>> 0, n >>> 0, ''); }
	replaceData(o, n, s) { replacedata(idof(this), o >>> 0, n >>> 0, str(s)); }
	get nextElementSibling() { return wrap(firstel(N.next(idof(this)))); }
	get previousElementSibling() { let c = N.prev(idof(this)); while (c && N.kind(c) !== ELEMENT) c = N.prev(c); return wrap(c); }
	remove() { removenode(idof(this)); }
	before(...nodes) { const p = N.parent(idof(this)); if (p) insertnode(p, nodesof(nodes), idof(this)); }
	after(...nodes) { const p = N.parent(idof(this)); if (p) insertnode(p, nodesof(nodes), N.next(idof(this))); }
	replaceWith(...nodes) { Element.prototype.replaceWith.apply(this, nodes); }
}

class Text extends CharacterData {
	constructor(data = '') {
		if (data === KEY) {
			super(KEY, arguments[1]);
			return;
		}
		const i = textnode(str(data));
		super(KEY, i);
		W[i] = this;
	}
	get wholeText() { return this.data; }
	splitText(o) {
		const d = this.data, i = idof(this);
		o >>>= 0;
		if (o > d.length)
			throw domerr('IndexSizeError', 'The offset ' + o + ' is larger than the node\'s length (' + d.length + ').');
		const t = document.createTextNode(d.slice(o));
		const p = N.parent(i);
		if (p) {
			insertnode(p, t, N.next(i));
			if (watched()) {
				const x = childindex(i), n = idof(t);
				points((a, k) => a === p && k === x + 1 ? k + 1 : k, (a, k) => a === i && k > o ? [n, k - o] : null);
			}
		}
		replacedata(i, o, Infinity, '');
		return t;
	}
	get assignedSlot() { return assignedslotof(idof(this)); }
}

class CDATASection extends Text {
	get nodeType() { return 4; }
	get nodeName() { return '#cdata-section'; }
}

class Comment extends CharacterData {
	constructor(data = '') {
		if (data === KEY) {
			super(KEY, arguments[1]);
			return;
		}
		const i = N.create(COMMENT, '#comment', 0);
		N.setdata(i, str(data));
		super(KEY, i);
		W[i] = this;
	}
}

// (a comment to the tree, named ? and its target)
class ProcessingInstruction extends CharacterData {
	get nodeType() { return 7; }
	get nodeName() { return this.target; }
	get target() { return N.name(idof(this)).slice(1); }
	// its data read as attributes, where the whole of it is some
	// (xml-stylesheet's pseudo-attributes); none where it is not
	_attrs() {
		const s = this.data, m = new Map(), re = /\s*([^\s"'<>\/=]+)\s*=\s*("[^"]*"|'[^']*')(?=\s|$)/y;
		while (re.lastIndex < s.length && /\S/.test(s.slice(re.lastIndex))) {
			const a = re.exec(s);
			if (!a || m.has(a[1]))
				return new Map();
			m.set(a[1], a[2].slice(1, -1).replace(/&(lt|gt|quot|apos|amp);/g, (x, n) => ({lt: '<', gt: '>', quot: '"', apos: "'", amp: '&'})[n]));
		}
		return m;
	}
	_save(m) {
		this.data = [...m].map(([k, v]) => k + '="' + v.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;') + '"').join(' ');
	}
	hasAttributes() { return this._attrs().size > 0; }
	getAttributeNames() { return [...this._attrs().keys()]; }
	getAttribute(k) { const v = this._attrs().get(str(k)); return v === undefined ? null : v; }
	hasAttribute(k) { return this._attrs().has(str(k)); }
	setAttribute(k, v) {
		k = str(k);
		if (!/^[^\s"'<>\/=]+$/.test(k))
			throw domerr('InvalidCharacterError', "'" + k + "' is not a valid attribute name.");
		const m = this._attrs();
		m.set(k, str(v));
		this._save(m);
	}
	removeAttribute(k) { const m = this._attrs(); if (m.delete(str(k))) this._save(m); }
	toggleAttribute(k, force) {
		k = str(k);
		if (!/^[^\s"'<>\/=]+$/.test(k))
			throw domerr('InvalidCharacterError', "'" + k + "' is not a valid attribute name.");
		const has = this.hasAttribute(k);
		if (has && force !== true)
			this.removeAttribute(k);
		else if (!has && force !== false)
			this.setAttribute(k, '');
		return has ? force === true : force !== false;
	}
}

class DocumentType extends Node {
	get name() { return N.name(idof(this)); }
	// (the parser's kept as its data, a NUL between them)
	get publicId() { const i = idof(this), l = DOCTYPEIDS.get(i) || N.data(i).split('\0'); return l[0]; }
	get systemId() { const i = idof(this), l = DOCTYPEIDS.get(i) || N.data(i).split('\0'); return l[1] || ''; }
	before(...nodes) { CharacterData.prototype.before.apply(this, nodes); }
	after(...nodes) { CharacterData.prototype.after.apply(this, nodes); }
	replaceWith(...nodes) { Element.prototype.replaceWith.apply(this, nodes); }
	remove() { removenode(idof(this)); }
}

class DocumentFragment extends Node {
	constructor(key, i) {
		if (key === KEY) {
			super(KEY, i);
			return;
		}
		const f = N.create(DOCUMENT, '', 0);
		super(KEY, f);
		W[f] = this;
	}
	get children() { return collection(N.children(idof(this), true)); }
	get childElementCount() { return N.children(idof(this), true).length; }
	get firstElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get lastElementChild() { let c = N.last(idof(this)); while (c && N.kind(c) !== ELEMENT) c = N.prev(c); return wrap(c); }
	getElementById(id) { return wrap(N.descendants(idof(this), 'id', str(id))); }
	querySelector(sel) { return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
	replaceChildren(...nodes) { const f = nodesof(nodes); replaceall(idof(this), []); insertnode(idof(this), f, 0); }
	get innerHTML() { return N.markup(idof(this), false); }
	set innerHTML(v) { replaceall(idof(this), fragparse(str(v))); }
}

class ShadowRoot extends DocumentFragment {
	get host() { return this._host; }
	get mode() { return this._mode; }
	get delegatesFocus() { return false; }
	elementFromPoint(x, y) { return frompoint(idof(this), x, y); }
	elementsFromPoint(x, y) { return allfrompoint(idof(this), x, y); }
	get activeElement() { return null; }
	get styleSheets() {
		const l = select(idof(this), 'style, link[rel~=stylesheet i]', true).map(stylesheet);
		l.item = (k) => l[k] || null;
		return l;
	}
	get adoptedStyleSheets() { return adoptedget(idof(this)); }
	set adoptedStyleSheets(v) { adoptedset(idof(this), v); }
}

// ---- custom elements ----

const SHADOWS = [];		// every shadow root, in the order they were made
const CUSTOM = new Map(), CUSTOMBYCTOR = new Map(), WHENDEFINED = new Map();
let upgrading = 0;

class CustomElementRegistry {
	define(name, ctor, options) {
		name = str(name);
		if (!/^[a-z][-.0-9_a-z·À-￿]*-[-.0-9_a-z·À-￿]*$/.test(name))
			throw domerr('SyntaxError', "'" + name + "' is not a valid custom element name");
		if (CUSTOM.has(name))
			throw domerr('NotSupportedError', "the name '" + name + "' has already been used with this registry");
		if (typeof ctor !== 'function')
			throw new TypeError('the constructor is not a function');
		const def = {name, ctor, observed: (ctor.observedAttributes && [...ctor.observedAttributes]) || []};
		CUSTOM.set(name, def);
		CUSTOMBYCTOR.set(ctor, def);
		for (const e of N.descendants(1, 'name', name))
			if (!inert(e))
				upgrade(e, def);
		for (const sr of SHADOWS.slice())
			if (connected(idof(sr)))
				for (const e of N.descendants(idof(sr), 'name', name))
					if (!inert(e))
						upgrade(e, def);
		const w = WHENDEFINED.get(name);
		if (w) {
			w.resolve(ctor);
			WHENDEFINED.delete(name);
		}
	}
	get(name) {
		const d = CUSTOM.get(str(name));
		return d ? d.ctor : undefined;
	}
	getName(ctor) {
		const d = CUSTOMBYCTOR.get(ctor);
		return d ? d.name : null;
	}
	whenDefined(name) {
		name = str(name);
		const d = CUSTOM.get(name);
		if (d)
			return Promise.resolve(d.ctor);
		let w = WHENDEFINED.get(name);
		if (!w) {
			let resolve;
			const p = new Promise((r) => { resolve = r; });
			WHENDEFINED.set(name, w = {promise: p, resolve});
		}
		return w.promise;
	}
	upgrade(root) {
		for (const e of [idof(root), ...N.descendants(idof(root), 'name', '*')]) {
			const d = CUSTOM.get(N.name(e));
			if (d)
				upgrade(e, d);
		}
	}
}

function upgrade(i, def) {
	const old = W[i];
	if (old && Object.getPrototypeOf(old) === def.ctor.prototype)
		return;
	delete W[i];
	upgrading = i;
	let w;
	try {
		w = Reflect.construct(def.ctor, []);
	} catch (x) {
		upgrading = 0;
		W[i] = old;
		report(x);
		return;
	}
	upgrading = 0;
	if (old && old !== w)
		for (const k of Reflect.ownKeys(old))
			try { w[k] = old[k]; } catch (x) {}
	for (const a of def.observed) {
		const v = N.attr(i, a);
		if (v !== null && typeof w.attributeChangedCallback === 'function')
			try { w.attributeChangedCallback(a, null, v); } catch (x) { report(x); }
	}
	if (connected(i))
		nowconnected(i, w);
}

// an image whose source is a blob: URL: what the blob holds, for layout,
// as the browser cannot ask a page's scripts for it (imgsrc)
function blobimage(i, v) {
	const b = typeof v === 'string' && v.trim().startsWith('blob:') ? BLOBURLS.get(v.trim()) : null;
	if (b)
		N.setattr(i, '\u0000blob', 'data:' + (b.type || '') + ';base64,' + btoa(bytestr(b._b)));
	else if (N.attr(i, '\u0000blob') !== null)
		N.delattr(i, '\u0000blob');
}

function attrchanged(i, name, old, v) {
	if (i === focused && (name === 'contenteditable' || name === 'tabindex' || name === 'disabled') && !canfocus(i))
		// the focus fixup (HTML 6.6.4), once this task is done
		settimer(() => { if (i === focused && !canfocus(i)) wrap(i).blur(); }, 0, [], false);
	if (name === 'src' && N.name(i) === 'img' && N.ns(i) === 0)
		blobimage(i, v);
	if ((name === 'src' || name === 'srcset') && !loading && N.name(i) === 'img' && N.ns(i) === 0 && connected(i))
		imgwait(i);
	else if (name === 'src' && N.name(i) === 'img' && N.ns(i) === 0)
		loosewait(i);
	if ((name === 'src' || name === 'srcdoc') && !loading && (N.name(i) === 'iframe' || N.name(i) === 'frame') && N.ns(i) === 0 && connected(i))
		framewait(i);
	if ((name === 'href' || name === 'rel' || name === 'disabled' && v === null) && !loading && N.name(i) === 'link' && N.ns(i) === 0 && connected(i))
		linkwait(i, true);
	if ((name === 'href' || name === 'xlink:href') && !loading && N.name(i) === 'image' && N.ns(i) === 1 && connected(i))
		imgwait(i);
	if (name === 'src' && (N.name(i) === 'video' || N.name(i) === 'source' || N.name(i) === 'track') && N.ns(i) === 0)
		mediachanged(i);
	if (name === 'controls' && MEDIA.has(W[i]))
		mediaof(W[i]).show();
	const w = W[i];
	if (!w)
		return;
	if ((name === 'width' || name === 'height') && w instanceof HTMLCanvasElement)
		csized(w);
	if (N.name(i).indexOf('-') < 0)
		return;
	const def = CUSTOM.get(N.name(i));
	if (def && def.observed.includes(name) && typeof w.attributeChangedCallback === 'function')
		try { w.attributeChangedCallback(name, old, v); } catch (x) { report(x); }
}

// ---- wrappers ----

function classof(i) {
	switch (N.kind(i)) {
	case ELEMENT: {
		const ns = N.ns(i), name = N.name(i);
		if (ns === 1)
			return svgclass(name, name === 'svg' ? SVGSVGElement : SMIL.has(name) ? SVGAnimationElement : SVGGRAPHICS.has(name) ? SVGGraphicsElement : SVGElement);
		if (ns === 2)
			return MathMLElement;
		const C = HTMLCLASSES[name];
		if (C)
			return C;
		if (name.indexOf('-') > 0 || KNOWNTAGS.has(name))
			return HTMLElement;
		return HTMLUnknownElement;
	}
	case TEXT: return N.name(i) === '#cdata-section' ? CDATASection : Text;
	case COMMENT: return N.name(i).charCodeAt(0) === 63 ? ProcessingInstruction : Comment;
	case DOCTYPE: return DocumentType;
	default: return i === 1 ? HTMLDocument : DocumentFragment;
	}
}

function wrap(i) {
	if (!i)
		return null;
	let w = W[i];
	if (w)
		return w;
	if (N.kind(i) === ELEMENT && N.ns(i) === 0) {
		const def = CUSTOM.get(N.name(i));
		if (def && !inert(i)) {
			upgrading = i;
			try {
				w = Reflect.construct(def.ctor, []);
				upgrading = 0;
				return w;
			} catch (x) {
				upgrading = 0;
				report(x);
			}
		}
	}
	const C = classof(i);
	w = new C(KEY, i);
	W[i] = w;
	if (C === HTMLFormElement)
		formnames(i, w);
	return w;
}

// ---- URLs (the WHATWG URL Standard, in the main; no IDNA) ----

const SPECIAL = {'ftp:': '21', 'file:': '', 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443'};
const C0SET = '', FRAGSET = ' "<>`', QUERYSET = ' "#<>', SQUERYSET = ' "#<>\'',
	PATHSET = ' "#<>?`{}^', USERSET = ' "#<>?`{}/:;=@[\\]^|';

function utf8(s) {
	const b = [];
	for (let k = 0; k < s.length; k++) {
		let c = s.charCodeAt(k);
		if (c >= 0xd800 && c <= 0xdbff && k + 1 < s.length) {
			const d = s.charCodeAt(k + 1);
			if (d >= 0xdc00 && d <= 0xdfff) {
				c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
				k++;
			} else
				c = 0xfffd;
		} else if (c >= 0xd800 && c <= 0xdfff)
			c = 0xfffd;
		if (c < 0x80)
			b.push(c);
		else if (c < 0x800)
			b.push(0xc0 | c >> 6, 0x80 | c & 63);
		else if (c < 0x10000)
			b.push(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
		else
			b.push(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
	}
	return b;
}

function unutf8(b, start = 0, end = b.length) {
	let s = '';
	for (let k = start; k < end; ) {
		const c = b[k];
		let cp, n;
		if (c < 0x80) { cp = c; n = 1; }
		else if (c >= 0xc2 && c < 0xe0) { cp = c & 31; n = 2; }
		else if (c >= 0xe0 && c < 0xf0) { cp = c & 15; n = 3; }
		else if (c >= 0xf0 && c < 0xf5) { cp = c & 7; n = 4; }
		else { s += '�'; k++; continue; }
		let ok = k + n <= end;
		for (let j = 1; ok && j < n; j++) {
			if ((b[k + j] & 0xc0) !== 0x80)
				ok = false;
			else
				cp = cp << 6 | b[k + j] & 63;
		}
		if (!ok || n === 3 && (cp < 0x800 || cp >= 0xd800 && cp <= 0xdfff) || n === 4 && (cp < 0x10000 || cp > 0x10ffff)) {
			s += '�';
			k++;
			continue;
		}
		s += String.fromCodePoint(cp);
		k += n;
	}
	return s;
}

const HEX = '0123456789ABCDEF';

// what a part of a URL may not hold as it stands, percent-encoded: the
// host's, as most strings need nothing and every URL asks several times
function pct(s, set) {
	return N.pct(s, set);
}

function unpct(s) {
	if (s.indexOf('%') < 0)
		return s;
	const b = utf8(s), o = [];
	for (let k = 0; k < b.length; k++) {
		if (b[k] === 37 && k + 2 < b.length) {
			const h = parseInt(String.fromCharCode(b[k + 1], b[k + 2]), 16);
			if (!isNaN(h) && /^[0-9a-fA-F]{2}$/.test(String.fromCharCode(b[k + 1], b[k + 2]))) {
				o.push(h);
				k += 2;
				continue;
			}
		}
		o.push(b[k]);
	}
	return unutf8(o);
}

function parsehost(h, special) {
	if (h.startsWith('[')) {
		if (!h.endsWith(']') || !/^\[[0-9a-fA-F:.]+\]$/.test(h))
			return null;
		return h.toLowerCase();
	}
	if (!special)
		return /[ #/:<>?@[\\\]^|]/.test(h) ? null : pct(h, C0SET);
	h = lower(unpct(h));
	if (h === '' || /[\u0000- #%/:<>?@[\\\]^|\u007f]/.test(h))
		return null;
	return h;
}

function normpath(p, special) {
	const segs = p.split('/');
	const out = [];
	for (let k = 1; k < segs.length; k++) {
		const seg = segs[k], ls = seg.toLowerCase();
		const last = k === segs.length - 1;
		if (ls === '.' || ls === '%2e') {
			if (last)
				out.push('');
		} else if (ls === '..' || ls === '.%2e' || ls === '%2e.' || ls === '%2e%2e') {
			out.pop();
			if (last)
				out.push('');
		} else
			out.push(pct(seg, PATHSET));
	}
	return '/' + out.join('/');
}

let basestr = null, baseparsed = null;
function parseurl(input, base) {
	if (typeof base === 'string') {
		// the base is the same string from one address to the next
		if (base !== basestr) {
			baseparsed = parseurl(base);
			basestr = base;
		}
		base = baseparsed;
		if (!base)
			return null;
	}
	let s = str(input).toWellFormed();
	if (s.length > 0 && (s.charCodeAt(0) <= 32 || s.charCodeAt(s.length - 1) <= 32))
		s = s.replace(/^[\u0000- ]+|[\u0000- ]+$/g, '');
	if (s.indexOf('\n') >= 0 || s.indexOf('\t') >= 0 || s.indexOf('\r') >= 0)
		s = s.replace(/[\t\n\r]/g, '');
	const u = {protocol: '', username: '', password: '', host: null, port: '', path: '', opaque: false, query: null, fragment: null};
	const h = s.indexOf('#');
	if (h >= 0) {
		u.fragment = pct(s.slice(h + 1), FRAGSET);
		s = s.slice(0, h);
	}
	const m = /^([a-zA-Z][a-zA-Z0-9+.\-]*):/.exec(s);
	let rel = false;
	if (m) {
		u.protocol = lower(m[1]) + ':';
		s = s.slice(m[0].length);
		if (SPECIAL[u.protocol] === undefined && !s.startsWith('/')) {
			const k = s.indexOf('?');
			if (k >= 0) {
				u.query = pct(s.slice(k + 1), QUERYSET);
				s = s.slice(0, k);
			}
			u.opaque = true;
			// (a blank stays one, but for one that would end it before a ? or #)
			u.path = s.split(' ').map((x) => pct(x, C0SET)).join(' ');
			if (s.endsWith(' ') && (u.query !== null || u.fragment !== null))
				u.path = u.path.slice(0, -1) + '%20';
			return u;
		}
		if (base && SPECIAL[u.protocol] !== undefined && base.protocol === u.protocol && !/^[\/\\]/.test(s))
			rel = true;
	} else {
		if (!base)
			return null;
		if (base.opaque) {
			if (s !== '' || h < 0)
				return null;
			return Object.assign({}, base, {fragment: u.fragment});
		}
		u.protocol = base.protocol;
		rel = true;
	}
	const special = SPECIAL[u.protocol] !== undefined;
	const q = s.indexOf('?');
	if (q >= 0) {
		u.query = pct(s.slice(q + 1), special ? SQUERYSET : QUERYSET);
		s = s.slice(0, q);
	}
	if (special)
		s = s.replace(/\\/g, '/');
	if (rel && !s.startsWith('//')) {
		u.username = base.username;
		u.password = base.password;
		u.host = base.host;
		u.port = base.port;
		if (s === '') {
			u.path = base.path;
			if (q < 0)
				u.query = base.query;
		} else if (s.startsWith('/'))
			u.path = normpath(s, special);
		else
			u.path = normpath(base.path.slice(0, base.path.lastIndexOf('/') + 1) + s, special);
		return u;
	}
	let auth;
	if (u.protocol === 'file:') {
		if (s.startsWith('//')) {
			s = s.slice(2);
			const k = s.indexOf('/');
			auth = k < 0 ? s : s.slice(0, k);
			s = k < 0 ? '/' : s.slice(k);
		} else
			auth = '';
		u.host = auth === 'localhost' ? '' : parsehost(auth, auth !== '') ?? '';
		u.path = normpath(s.startsWith('/') ? s : '/' + s, true);
		return u;
	}
	if (special)
		s = s.replace(/^\/*/, '');
	else if (s.startsWith('//'))
		s = s.slice(2);
	else {
		u.path = normpath(s, false);
		return u;
	}
	const k = s.indexOf('/');
	auth = k < 0 ? s : s.slice(0, k);
	s = k < 0 ? '' : s.slice(k);
	const at = auth.lastIndexOf('@');
	if (at >= 0) {
		const ui = auth.slice(0, at);
		auth = auth.slice(at + 1);
		const c = ui.indexOf(':');
		u.username = pct(c < 0 ? ui : ui.slice(0, c), USERSET);
		u.password = c < 0 ? '' : pct(ui.slice(c + 1), USERSET);
	}
	let host = auth, port = '';
	const pm = /:(\d*)$/.exec(auth);
	if (pm && !(auth.startsWith('[') && auth.lastIndexOf(']') > pm.index)) {
		host = auth.slice(0, pm.index);
		port = pm[1];
	} else if (/:[^\]]*$/.test(auth) && !auth.startsWith('['))
		return null;
	if (port !== '') {
		const n = parseInt(port, 10);
		if (n > 65535)
			return null;
		port = String(n);
		if (port === SPECIAL[u.protocol])
			port = '';
	}
	u.host = parsehost(host, special);
	if (u.host === null)
		return null;
	u.port = port;
	u.path = s === '' ? (special ? '/' : '') : normpath(s, special);
	return u;
}

function serialize(u, nofrag) {
	let s = u.protocol;
	if (u.host !== null) {
		s += '//';
		if (u.username !== '' || u.password !== '')
			s += u.username + (u.password !== '' ? ':' + u.password : '') + '@';
		s += u.host + (u.port !== '' ? ':' + u.port : '');
	} else if (!u.opaque && u.path.startsWith('//'))
		s += '/.';
	s += u.path;
	if (u.query !== null)
		s += '?' + u.query;
	if (u.fragment !== null && !nofrag)
		s += '#' + u.fragment;
	return s;
}

function origin(u) {
	if (u.protocol === 'blob:') {
		const inner = parseurl(u.path);
		return inner ? origin(inner) : 'null';
	}
	if (SPECIAL[u.protocol] === undefined || u.protocol === 'file:')
		return 'null';
	return u.protocol + '//' + u.host + (u.port !== '' ? ':' + u.port : '');
}

const URLPARTS = {
	protocol: {
		get: (u) => u.protocol,
		set(u, v) {
			const m = /^([a-zA-Z][a-zA-Z0-9+.\-]*)/.exec(v);
			if (!m)
				return;
			const p = lower(m[1]) + ':';
			if ((SPECIAL[p] !== undefined) !== (SPECIAL[u.protocol] !== undefined))
				return;
			u.protocol = p;
			if (u.port === SPECIAL[p])
				u.port = '';
		},
	},
	username: {get: (u) => u.username, set(u, v) { if (u.host) u.username = pct(v, USERSET); }},
	password: {get: (u) => u.password, set(u, v) { if (u.host) u.password = pct(v, USERSET); }},
	host: {
		get: (u) => u.host === null ? '' : u.host + (u.port !== '' ? ':' + u.port : ''),
		set(u, v) {
			if (u.opaque)
				return;
			const m = /^([^:/?#]*)(?::(\d*))?/.exec(v);
			const h = parsehost(m[1], SPECIAL[u.protocol] !== undefined);
			if (h === null)
				return;
			u.host = h;
			if (m[2] !== undefined && m[2] !== '')
				URLPARTS.port.set(u, m[2]);
		},
	},
	hostname: {
		get: (u) => u.host === null ? '' : u.host,
		set(u, v) {
			if (u.opaque)
				return;
			const h = parsehost(v.replace(/[:/?#].*$/, ''), SPECIAL[u.protocol] !== undefined);
			if (h !== null)
				u.host = h;
		},
	},
	port: {
		get: (u) => u.port,
		set(u, v) {
			if (u.host === null || u.host === '' || u.protocol === 'file:')
				return;
			if (v === '') {
				u.port = '';
				return;
			}
			const m = /^\d+/.exec(v);
			if (!m || +m[0] > 65535)
				return;
			u.port = String(+m[0]) === SPECIAL[u.protocol] ? '' : String(+m[0]);
		},
	},
	pathname: {
		get: (u) => u.path,
		set(u, v) {
			if (u.opaque)
				return;
			const special = SPECIAL[u.protocol] !== undefined;
			if (special)
				v = v.replace(/\\/g, '/');
			u.path = normpath(v.startsWith('/') ? v : '/' + v, special);
		},
	},
	search: {
		get: (u) => u.query === null || u.query === '' ? '' : '?' + u.query,
		set(u, v) {
			if (v.startsWith('?'))
				v = v.slice(1);
			u.query = v === '' ? null : pct(v, SPECIAL[u.protocol] !== undefined ? SQUERYSET : QUERYSET);
		},
	},
	hash: {
		get: (u) => u.fragment === null || u.fragment === '' ? '' : '#' + u.fragment,
		set(u, v) {
			if (v.startsWith('#'))
				v = v.slice(1);
			u.fragment = v === '' ? null : pct(v, FRAGSET);
		},
	},
};

class URL {
	constructor(url, base) {
		let b;
		if (base !== undefined) {
			b = parseurl(str(base));
			if (!b)
				throw new TypeError("Failed to construct 'URL': Invalid base URL");
		}
		const u = parseurl(str(url), b);
		if (!u)
			throw new TypeError("Failed to construct 'URL': Invalid URL");
		hidden(this, {_u: u, _sp: null});
	}
	static canParse(url, base) {
		try {
			new URL(url, base);
			return true;
		} catch (x) {
			return false;
		}
	}
	static parse(url, base) {
		try {
			return new URL(url, base);
		} catch (x) {
			return null;
		}
	}
	get href() { return serialize(this._u); }
	set href(v) {
		const u = parseurl(str(v));
		if (!u)
			throw new TypeError("Failed to set the 'href' property on 'URL': Invalid URL");
		this._u = u;
		if (this._sp)
			this._sp._load(u.query || '');
	}
	get origin() { return origin(this._u); }
	get searchParams() {
		if (!this._sp) {
			this._sp = new URLSearchParams(this._u.query || '');
			hidden(this._sp, {_url: this});
		}
		return this._sp;
	}
	toString() { return this.href; }
	toJSON() { return this.href; }
}
for (const p in URLPARTS)
	defineProperty(URL.prototype, p, {
		get() { return URLPARTS[p].get(this._u); },
		set(v) {
			URLPARTS[p].set(this._u, str(v));
			if (p === 'search' && this._sp)
				this._sp._load(this._u.query || '');
		},
		enumerable: true, configurable: true});

function formencode(s) {
	let r = '';
	for (const b of utf8(str(s))) {
		const c = String.fromCharCode(b);
		if (b === 0x20)
			r += '+';
		else if (/[*\-._0-9A-Za-z]/.test(c))
			r += c;
		else
			r += '%' + HEX[b >> 4] + HEX[b & 15];
	}
	return r;
}

function formdecode(s) {
	return unpct(s.replace(/\+/g, ' '));
}

class URLSearchParams {
	constructor(init = '') {
		hidden(this, {_l: [], _url: null});
		if (typeof init === 'object' && init !== null) {
			if (typeof init[Symbol.iterator] === 'function') {
				for (const p of init) {
					const a = [...p];
					if (a.length !== 2)
						throw new TypeError("Failed to construct 'URLSearchParams': Invalid sequence");
					this._l.push([str(a[0]), str(a[1])]);
				}
			} else
				for (const k of Object.keys(init))
					this._l.push([k, str(init[k])]);
		} else
			this._load(str(init));
	}
	_load(s) {
		if (s.startsWith('?'))
			s = s.slice(1);
		this._l = [];
		for (const part of s.split('&')) {
			if (part === '')
				continue;
			const k = part.indexOf('=');
			this._l.push(k < 0 ? [formdecode(part), ''] : [formdecode(part.slice(0, k)), formdecode(part.slice(k + 1))]);
		}
	}
	_update() {
		if (this._url) {
			const s = this.toString();
			this._url._u.query = s === '' ? null : s;
		}
	}
	get size() { return this._l.length; }
	append(k, v) { this._l.push([str(k), str(v)]); this._update(); }
	delete(k, v) {
		k = str(k);
		this._l = this._l.filter(([a, b]) => a !== k || v !== undefined && b !== str(v));
		this._update();
	}
	get(k) { k = str(k); const e = this._l.find(([a]) => a === k); return e ? e[1] : null; }
	getAll(k) { k = str(k); return this._l.filter(([a]) => a === k).map(([, b]) => b); }
	has(k, v) { k = str(k); return this._l.some(([a, b]) => a === k && (v === undefined || b === str(v))); }
	set(k, v) {
		k = str(k);
		v = str(v);
		const k0 = this._l.findIndex(([a]) => a === k);
		if (k0 < 0)
			this._l.push([k, v]);
		else {
			this._l[k0][1] = v;
			this._l = this._l.filter(([a], j) => a !== k || j === k0);
		}
		this._update();
	}
	sort() {
		this._l = this._l.map((e, j) => [e, j]).sort((x, y) => x[0][0] < y[0][0] ? -1 : x[0][0] > y[0][0] ? 1 : x[1] - y[1]).map(([e]) => e);
		this._update();
	}
	forEach(f, self) { for (const [k, v] of this._l.slice()) f.call(self, v, k, this); }
	*entries() { for (const [k, v] of this._l) yield [k, v]; }
	*keys() { for (const [k] of this._l) yield k; }
	*values() { for (const [, v] of this._l) yield v; }
	[Symbol.iterator]() { return this.entries(); }
	toString() { return this._l.map(([k, v]) => formencode(k) + '=' + formencode(v)).join('&'); }
}

// ---- the page's address ----

// (what follows :~: in a fragment is the browser's, not the page's)
const nodirective = (u) => u.replace(/(#.*?):~:.*$/s, '$1');
let pageurl = nodirective(N.url);
let historystate = null;

// The page's address parsed, for those that only read it: it was parsed
// again at every document.cookie, and pages read that hundreds of times.
let pageufor = null, pageu = null;
function pageparsed() {
	if (pageufor !== pageurl) {
		pageu = parseurl(pageurl);
		pageufor = pageurl;
	}
	return pageu;
}

// whether the page at u has webfs's cookie jar (not a file: page, and a webfs there)
let hasjar;
function webjar(u) {
	if (!u || SPECIAL[u.protocol] === undefined || u.protocol === 'file:')
		return false;
	if (hasjar === undefined)
		hasjar = N.hasjar();
	return hasjar;
}

// The base for the page's relative addresses: looked for in the whole
// document, so kept until the document or the address changes (every
// address a script resolves asked for it).
let basegen = -1, basefor = null, baseval = null;
function baseurl() {
	const g = N.gen();
	if (g === basegen && basefor === pageurl)
		return baseval;
	let r = pageurl;
	const b = N.descendants(1, 'name', 'base').find((e) => N.attr(e, 'href') !== null);
	if (b !== undefined) {
		const u = parseurl(N.attr(b, 'href').trim(), pageurl);
		if (u)
			r = serialize(u);
	}
	basegen = g;
	basefor = pageurl;
	baseval = r;
	return r;
}

function resolve(ref) {
	const u = parseurl(str(ref), baseurl());
	return u ? serialize(u) : null;
}

class Location {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get href() { return pageurl; }
	set href(v) { navigate(v, false); }
	assign(v) { navigate(v, false); }
	replace(v) { navigate(v, true); }
	reload() { N.navigate(pageurl, true); }
	toString() { return pageurl; }
	get ancestorOrigins() { return {length: 0, item() { return null; }, contains() { return false; }}; }
}
urlparts(Location, () => parseurl(pageurl), (l, v) => navigate(v, false));
// Location's hash is not a URL's (HTML, the Location hash setter): an
// empty value is an empty fragment, not none, and so moves the view
// within the page (to its top); a fragment the URL has already is
// nothing to do.  As a URL's, location.hash = "" dropped the fragment,
// which is a navigation to another document: the page loaded again, and
// a page that set it as it loaded loaded for ever.
defineProperty(Location.prototype, 'hash', {
	get() {
		const u = parseurl(pageurl);
		return u ? URLPARTS.hash.get(u) : '';
	},
	set(v) {
		const u = parseurl(pageurl);
		if (!u)
			return;
		v = str(v);
		if (v.startsWith('#'))
			v = v.slice(1);
		const f = pct(v, FRAGSET);
		if (f === u.fragment)
			return;
		u.fragment = f;
		navigate(serialize(u), false);
	},
	enumerable: true, configurable: true,
});

function navigate(v, replace) {
	const u = resolve(v);
	if (u === null)
		throw domerr('SyntaxError', "'" + v + "' is not a valid URL.");
	if (/^javascript:/i.test(u)) {
		runjsurl(u);
		return;
	}
	const a = parseurl(u), b = parseurl(pageurl);
	if (a && b && serialize(a, true) === serialize(b, true) && a.fragment !== null) {
		// only the fragment: the view moves, the page stays
		const old = pageurl;
		pageurl = nodirective(u);
		revealfor(a.fragment);
		N.navigate(u, replace);
		if (old !== u)
			queuetask(() => fire(G, 'hashchange', {oldURL: old, newURL: u}, HashChangeEvent));
		return;
	}
	N.navigate(u, replace);
}

// the element a fragment names, and what it is in, shown if it was
// hidden until found (HTML 6.5.1)
function revealfor(id) {
	const l = [];
	for (let p = id ? wrap(1).getElementById(decoded(id)) : null; p; p = p.parentElement)
		if (/^until-found$/i.test(p.getAttribute('hidden') || ''))
			l.push(p);
	for (const p of l) {
		fire(p, 'beforematch', {bubbles: true});
		p.removeAttribute('hidden');
	}
}
function decoded(s) { try { return decodeURIComponent(s); } catch (e) { return s; } }

function runjsurl(u) {
	const src = unpct(u.slice(u.indexOf(':') + 1));
	const [bad, v] = N.eval(src, pageurl);
	if (bad)
		report(v);
}

class History {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get length() { return 1; }
	get state() { return historystate; }
	get scrollRestoration() { return 'auto'; }
	set scrollRestoration(v) {}
	pushState(state, title, url) { this.replaceState(state, title, url); }
	replaceState(state, title, url) {
		if (url !== undefined && url !== null) {
			const u = resolve(url);
			if (u === null)
				throw domerr('SecurityError', 'bad URL');
			const a = parseurl(u), b = parseurl(pageurl);
			if (origin(a) !== origin(b))
				throw domerr('SecurityError', "A history state object with URL '" + u + "' cannot be created in a document with origin '" + origin(b) + "'.");
			pageurl = nodirective(u);
		}
		historystate = state === undefined ? null : structuredClone(state);
	}
	back() {}
	forward() {}
	go() {}
}

// ---- the document ----

let readystate = 'loading';
let currentScript = null;
let cookiejar = [];		// [name, value, path, expires (ms or 0)]

const HTMLTYPE = 'text/html', XMLTYPE = 'application/xml', XHTMLTYPE = 'application/xhtml+xml';
// names (DOM 1.4, 2025): what the parser would take, not XML's
const ELEMENTNAME = /^(?:[A-Za-z][^\0\t\n\f\r \/>]*|[:_\u0080-\uffff][A-Za-z0-9\-.:_\u0080-\uffff]*)$/;
const ATTRNAME = /^[^\0\t\n\f\r \/=>]+$/, PREFIXNAME = /^[^\0\t\n\f\r \/>]+$/, DOCTYPENAME = /^[^\0\t\n\f\r >]*$/;
const badname = (n) => domerr('InvalidCharacterError', "The name provided ('" + n + "') is not a valid name.");
const XMLNSNS = 'http://www.w3.org/2000/xmlns/';
// a namespace and qualified name, checked: [namespace, prefix, local name]
function qualified(ns, qname, ok) {
	ns = ns === null || ns === undefined || ns === '' ? null : str(ns);
	qname = str(qname);
	const k = qname.indexOf(':'), prefix = k < 0 ? null : qname.slice(0, k), local = k < 0 ? qname : qname.slice(k + 1);
	if (prefix !== null && !PREFIXNAME.test(prefix) || !ok.test(local))
		throw badname(qname);
	if (prefix !== null && ns === null || prefix === 'xml' && ns !== XMLNS ||
		(qname === 'xmlns' || prefix === 'xmlns') !== (ns === XMLNSNS))
		throw domerr('NamespaceError', "The namespace URI provided ('" + ns + "') is not valid for the qualified name provided ('" + qname + "').");
	return [ns, prefix, local];
}

class Document extends Node {
	constructor(key, i) {
		if (key !== KEY) {
			i = N.create(DOCUMENT, '#document', 0);
			super(KEY, i);
			W[i] = this;
			otherdocs++;
			hidden(this, {_type: XMLTYPE, _xml: true, _url: 'about:blank', _quirks: false});
			return;
		}
		super(KEY, i);
		if (i === 1)
			hidden(this, {_type: N.xml ? /\.svg$/i.test(pageurl.split(/[?#]/)[0]) ? 'image/svg+xml' : XHTMLTYPE : HTMLTYPE, _xml: N.xml, _quirks: N.quirks});
	}
	get documentElement() { return wrap(firstel(N.first(idof(this)))); }
	get head() { const r = firstel(N.first(idof(this))); return r ? wrap(N.children(r, true).find((c) => N.name(c) === 'head') || 0) : null; }
	get body() {
		const r = firstel(N.first(idof(this)));
		return r ? wrap(N.children(r, true).find((c) => N.name(c) === 'body' || N.name(c) === 'frameset') || 0) : null;
	}
	set body(v) {
		const old = this.body;
		if (old)
			this.documentElement.replaceChild(v, old);
		else
			this.documentElement.appendChild(v);
	}
	get title() {
		const t = N.descendants(idof(this), 'name', 'title')[0];
		return t ? N.textof(t).trim().replace(/[ \t\n\f\r]+/g, ' ') : '';
	}
	set title(v) {
		let t = N.descendants(idof(this), 'name', 'title')[0];
		if (!t) {
			const head = this.head;
			if (!head)
				return;
			t = N.create(ELEMENT, 'title', 0);
			insertnode(idof(head), wrap(t), 0);
		}
		wrap(t).textContent = v;
	}
	get URL() { return this._url || pageurl; }
	get documentURI() { return this.URL; }
	get location() { return idof(this) === 1 ? location : null; }
	set location(v) { if (idof(this) === 1) navigate(v, false); }
	get domain() { const u = pageparsed(); return u && u.host || ''; }
	set domain(v) {}
	get referrer() { return ''; }
	// webfs's jar, chosen by RFC 6265's rules for this page; cookies kept
	// in the page only when there is no webfs (a file: page)
	get cookie() {
		if (idof(this) !== 1)
			return '';
		const u = pageparsed();
		const now = Date.now();
		// webfs's cookies for this page, chosen by RFC 6265's rules in the
		// host (N.cookies); the page's own when there is no webfs
		const mine = webjar(u) ? N.cookies(u.host, u.path, u.protocol === 'https:', now) : null;
		if (mine !== null)
			return mine;
		cookiejar = cookiejar.filter((c) => !c[3] || c[3] > now);
		const path = u ? u.path : '/';
		return cookiejar.filter((c) => path.startsWith(c[2])).map((c) => c[0] === '' ? c[1] : c[0] + '=' + c[1]).join('; ');
	}
	set cookie(v) {
		if (idof(this) !== 1)
			return;
		const parts = str(v).split(';');
		const nv = parts[0].trim();
		const k = nv.indexOf('=');
		const name = k < 0 ? '' : nv.slice(0, k).trim(), value = k < 0 ? nv : nv.slice(k + 1).trim();
		const u = pageparsed();
		let path = u ? u.path.slice(0, Math.max(1, u.path.lastIndexOf('/'))) : '/', expires = 0, domain = null, secure = 0;
		for (const p of parts.slice(1)) {
			const j = p.indexOf('=');
			const a = (j < 0 ? p : p.slice(0, j)).trim().toLowerCase(), av = j < 0 ? '' : p.slice(j + 1).trim();
			if (a === 'path' && av.startsWith('/'))
				path = av;
			else if (a === 'max-age' && /^-?\d+$/.test(av))
				expires = +av <= 0 ? -1 : Date.now() + 1000 * av;	// none or less: gone now
			else if (a === 'expires' && !expires) {
				const t = Date.parse(av);
				if (!isNaN(t))
					expires = t || -1;
			} else if (a === 'domain' && av)
				domain = av.replace(/^\./, '').toLowerCase();
			else if (a === 'secure')
				secure = 1;
		}
		const jarok = webjar(u);
		if (!jarok) {
			cookiejar = cookiejar.filter((c) => c[0] !== name || c[2] !== path);
			if (expires === 0 || expires > Date.now())
				cookiejar.push([name, value, path, expires]);
			return;
		}
		const host = u.host;
		if (domain !== null && host !== domain && !host.endsWith('.' + domain))
			return;	// a domain the page is not in
		if (name === '' || /[\s;]/.test(name) || /[\s;]/.test(value))
			return;
		if (secure && u.protocol !== 'https:')
			return;	// the jar refuses it
		const secs = expires === 0 ? 0 : expires < 0 ? 1 : Math.ceil(expires / 1000);
		N.jaradd((domain || host) + ' ' + path + ' ' + name + '=' + value + ' ' + secs + ' ' + secure + ' 0 ' + (domain ? 0 : 1));
	}
	get readyState() { return idof(this) === 1 ? readystate : 'complete'; }
	get characterSet() { return 'UTF-8'; }
	get charset() { return 'UTF-8'; }
	get inputEncoding() { return 'UTF-8'; }
	get contentType() { return this._type; }
	get compatMode() { return this._quirks ? 'BackCompat' : 'CSS1Compat'; }
	get hidden() { return false; }
	get visibilityState() { return idof(this) === 1 ? 'visible' : 'hidden'; }
	get webkitVisibilityState() { return 'visible'; }
	get prerendering() { return false; }
	get wasDiscarded() { return false; }
	get designMode() { return 'off'; }
	set designMode(v) {}
	get dir() { const r = this.documentElement; return r && r.dir || ''; }
	set dir(v) { const r = this.documentElement; if (r) r.dir = v; }	// (dir-style-02b)
	get activeElement() { return idof(this) === 1 && focused && connected(focused) ? wrap(focused) : this.body; }
	get defaultView() { return idof(this) === 1 ? G : null; }
	get currentScript() { return idof(this) === 1 ? currentScript : null; }
	get doctype() { return wrap(N.children(idof(this), false).find((c) => N.kind(c) === DOCTYPE) || 0); }
	get scripts() { return collection(N.descendants(idof(this), 'name', 'script')); }
	get images() { return collection(N.descendants(idof(this), 'name', 'img')); }
	get links() { return collection(select(idof(this), 'a[href],area[href]', true)); }
	get forms() { return collection(N.descendants(idof(this), 'name', 'form')); }
	get embeds() { return collection(N.descendants(idof(this), 'name', 'embed')); }
	get plugins() { return this.embeds; }
	get anchors() { return collection(select(idof(this), 'a[name]', true)); }
	get children() { return collection(N.children(idof(this), true)); }
	get childElementCount() { return N.children(idof(this), true).length; }
	get firstElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get lastElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get all() { return undefined; }
	get styleSheets() {
		const l = select(idof(this), 'style, link[rel~=stylesheet i]', true).map(stylesheet);
		l.item = (k) => l[k] || null;
		return l;
	}
	get adoptedStyleSheets() { return adoptedget(idof(this)); }
	set adoptedStyleSheets(v) { adoptedset(idof(this), v); }
	get fonts() { return FONTS; }
	get implementation() { return this._impl ||= new DOMImplementation(KEY, this); }
	get scrollingElement() { return idof(this) !== 1 ? null : N.quirks ? this.body : wrap(rootel()); }
	get fullscreenElement() { return fullscreenel(); }
	get webkitFullscreenElement() { return fullscreenel(); }
	get fullscreenEnabled() { return true; }
	get webkitFullscreenEnabled() { return true; }
	get pictureInPictureEnabled() { return false; }
	get timeline() { return doctimeline ||= new DocumentTimeline(); }
	getAnimations() { const r = cssanims(); for (const l of scriptanims.values()) r.push(...l); return r; }
	get featurePolicy() { return {allowsFeature() { return false; }, features() { return []; }, allowedFeatures() { return []; }}; }
	get permissionsPolicy() { return this.featurePolicy; }
	get lastModified() { return new Date().toLocaleString(); }
	getElementById(id) { return wrap(N.descendants(idof(this), 'id', str(id))); }
	getElementsByName(name) { return new NodeList(KEY, N.descendants(idof(this), 'nameattr', str(name)).map(wrap)); }
	getElementsByTagName(name) { return collection(N.descendants(idof(this), 'name', str(name))); }
	getElementsByTagNameNS(ns, name) { return bytagns(idof(this), ns, name); }
	getElementsByClassName(names) { return collection(N.descendants(idof(this), 'class', str(names))); }
	querySelector(sel) { return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	createElement(name, options) {
		name = str(name);
		if (!ELEMENTNAME.test(name))
			throw badname(name);
		if (this._xml && this._type !== XHTMLTYPE)
			return wrap(ownedby(othernode(null, name), this));
		if (!this._xml)
			name = lower(name);
		return htmlelement(this, name, options);
	}
	createElementNS(ns, qname, options) {
		const [u, prefix, local] = qualified(ns, qname, ELEMENTNAME);
		const n = NSURIS.indexOf(u);
		if (n === 0 && prefix === null && lower(local) === local)
			return htmlelement(this, local, options);
		const i = n >= 0 ? N.create(ELEMENT, local, n) : othernode(u, local);
		if (prefix !== null)
			PREFIXES.set(i, prefix);
		return wrap(ownedby(i, this));
	}
	createTextNode(s) { return wrap(ownedby(textnode(str(s)), this)); }
	createComment(s) { const c = new Comment(s); ownedby(idof(c), this); return c; }
	createCDATASection(s) {
		if (!this._xml)
			throw domerr('NotSupportedError', 'This document is HTML, which has no CDATA sections.');
		if ((s = str(s)).includes(']]>'))
			throw domerr('InvalidCharacterError', "The data provided holds ']]>'.");
		const i = N.create(TEXT, '#cdata-section', 0);
		N.setdata(i, s);
		return wrap(ownedby(i, this));
	}
	createProcessingInstruction(t, d) {
		t = str(t);
		d = str(d);
		if (!/^[A-Za-z:_\u00c0-\uffff][-A-Za-z0-9:_.\u00b7-\uffff]*$/.test(t) || d.includes('?>'))
			throw domerr('InvalidCharacterError', "The target provided ('" + t + "') is not a valid name, or the data holds '?>'.");
		const i = N.create(COMMENT, '?' + t, 0);
		N.setdata(i, d);
		return wrap(ownedby(i, this));
	}
	createDocumentFragment() { const f = new DocumentFragment(); ownedby(idof(f), this); return f; }
	createAttribute(name) {
		name = str(name);
		if (!ATTRNAME.test(name))
			throw badname(name);
		return looseattr(this, null, null, this._xml ? name : lower(name));
	}
	createAttributeNS(ns, qname) { return looseattr(this, ...qualified(ns, qname, ATTRNAME)); }
	createEvent(kind) {
		const C = {event: Event, events: Event, htmlevents: Event, uievent: UIEvent, uievents: UIEvent,
			mouseevent: MouseEvent, mouseevents: MouseEvent, keyboardevent: KeyboardEvent,
			customevent: CustomEvent, messageevent: MessageEvent, focusevent: FocusEvent,
			touchevent: TouchEvent, errorevent: ErrorEvent}[str(kind).toLowerCase()];
		if (!C)
			throw domerr('NotSupportedError', "The provided event type ('" + kind + "') is invalid.");
		const e = new C('');
		return e;
	}
	createRange() { return liverange(new Range()); }
	createTreeWalker(root, what = 0xffffffff, filter = null) { return new TreeWalker(KEY, root, what, filter, false); }
	createNodeIterator(root, what = 0xffffffff, filter = null) { return new TreeWalker(KEY, root, what, filter, true); }
	importNode(n, deep = false) {
		if (isdoc(wrap(nodeid(n))) || n instanceof ShadowRoot)
			throw domerr('NotSupportedError', 'A document or a shadow root is not imported.');
		return wrap(ownedby(clone(idof(n), deep && typeof deep === 'object' ? !deep.selfOnly : !!deep), this));
	}
	adoptNode(n) {
		if (isdoc(wrap(nodeid(n))))
			throw domerr('NotSupportedError', 'A document is not adopted.');
		if (n instanceof ShadowRoot)
			throw domerr('HierarchyRequestError', 'A shadow root is not adopted.');
		removenode(idof(n));
		ownedby(idof(n), this);
		return n;
	}
	hasFocus() { return idof(this) === 1; }
	getSelection() { return idof(this) === 1 ? SELECTION : null; }
	elementFromPoint(x, y) { return idof(this) === 1 ? frompoint(1, x, y) : null; }
	elementsFromPoint(x, y) { return idof(this) === 1 ? allfrompoint(1, x, y) : []; }
	caretRangeFromPoint() { return null; }
	execCommand(c) {
		if (str(c).toLowerCase() !== 'selectall' || !this.body)
			return false;
		SELECTION.selectAllChildren(this.body);
		return true;
	}
	queryCommandSupported(c) { return str(c).toLowerCase() === 'selectall'; }
	queryCommandEnabled() { return false; }
	exitFullscreen() { return leavefullscreen(); }
	webkitExitFullscreen() { leavefullscreen().catch(() => {}); }
	hasStorageAccess() { return Promise.resolve(true); }
	requestStorageAccess() { return Promise.resolve(); }
	startViewTransition(f) {
		const p = Promise.resolve().then(() => f && f());
		return {finished: p, ready: p, updateCallbackDone: p, skipTransition() {}};
	}
	write(...parts) { docwrite(parts.join('')); }
	writeln(...parts) { docwrite(parts.join('') + '\n'); }
	open() { return this; }
	close() {}
	replaceChildren(...nodes) { const f = nodesof(nodes); mayinsert(idof(this), idof(f), 0, null); replaceall(idof(this), []); insertnode(idof(this), f, 0); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
}
handlerprops(Document.prototype, EVENTNAMES.concat(['readystatechange', 'visibilitychange', 'DOMContentLoaded',
	'fullscreenchange', 'pointerlockchange', 'securitypolicyviolation']));

// the body's colours, by the names a document has for them
for (const [p, q] of [['fgColor', 'text'], ['linkColor', 'link'], ['vlinkColor', 'vLink'], ['alinkColor', 'aLink'], ['bgColor', 'bgColor']])
	defineProperty(Document.prototype, p, {
		get() { const b = this.body; return b && b[q] || ''; },
		set(v) { const b = this.body; if (b) b[q] = v; }, enumerable: true, configurable: true});

// an HTML element of doc's, a custom one by its constructor
function htmlelement(doc, name, options) {
	const is = options && typeof options === 'object' ? options.is : undefined;
	const def = idof(doc) === 1 ? CUSTOM.get(name) : undefined;
	if (def)
		return Reflect.construct(def.ctor, []);
	const i = N.create(ELEMENT, name, 0);
	if (is)
		N.setattr(i, 'is', str(is));
	return wrap(ownedby(i, doc));
}
// an element in no namespace (null), or one of the page's own: not
// HTML's element of that name
function othernode(ns, local) {
	let h = 0;	// (its number, as html.b's otherns has it)
	if (ns !== null)
		for (let k = 0; k < ns.length; k++)
			h = h * 31 + ns.charCodeAt(k) & 0x3ffffff;
	const e = N.create(ELEMENT, local, ns === null ? -1 : 16 + h);
	if (ns !== null)
		OTHERNS.set(e, ns);
	return e;
}
function bytagns(i, ns, name) {
	ns = ns === '' || ns === undefined ? null : ns;
	name = str(name);
	return collection(N.descendants(i, 'name', '*').filter((e) => (name === '*' || N.name(e) === name) &&
		(ns === '*' || wrap(e).namespaceURI === ns)));
}

class HTMLDocument extends Document {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(key, i);
	}
}

class XMLDocument extends Document {}

// another document, its tree at node i if it has been read
function newdoc(C, type, i) {
	const n = i || N.create(DOCUMENT, '#document', 0);
	const d = new C(KEY, n);
	W[n] = d;
	otherdocs++;
	hidden(d, {_type: type, _xml: type !== HTMLTYPE, _url: 'about:blank', _quirks: false});
	return d;
}
function clonedoc(doc, deep) {
	const c = newdoc(doc instanceof HTMLDocument ? HTMLDocument : doc instanceof XMLDocument ? XMLDocument : Document, doc._type, 0);
	hidden(c, {_url: doc.URL, _quirks: doc._quirks});
	if (deep)
		for (const n of N.children(idof(doc), false))
			N.insert(idof(c), clone(n, true), 0);
	return c;
}

// document.write: during loading, what is written goes in after the
// running script; after it, the markup is appended to the body
function docwrite(s) {
	const nodes = N.parse(s);
	const cs = currentScript ? idof(currentScript) : 0;
	if (readystate === 'loading' && cs && N.parent(cs)) {
		let next = N.next(cs);
		for (const n of nodes)
			N.insert(N.parent(cs), n, next), next = N.next(n);
		mutated(N.parent(cs), 'childList', {added: nodes});
		return;
	}
	const b = document.body;
	if (b)
		for (const n of nodes)
			insertnode(idof(b), wrap(n), 0);
}

class DOMImplementation {
	constructor(key, doc) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_doc: doc});
	}
	hasFeature() { return true; }
	createDocumentType(name, pub, sys) {
		if (arguments.length < 3)
			throw new TypeError("Failed to execute 'createDocumentType' on 'DOMImplementation': 3 arguments required, but only " + arguments.length + ' present.');
		if (!DOCTYPENAME.test(name = str(name)))
			throw badname(name);
		const i = N.create(DOCTYPE, name, 0);
		DOCTYPEIDS.set(i, [str(pub), str(sys)]);
		return wrap(ownedby(i, this._doc));
	}
	createDocument(ns, qname, doctype = null) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'createDocument' on 'DOMImplementation': 2 arguments required, but only " + arguments.length + ' present.');
		if (doctype !== null && !(doctype instanceof DocumentType))
			throw new TypeError("Failed to execute 'createDocument' on 'DOMImplementation': parameter 3 is not of type 'DocumentType'.");
		const d = newdoc(XMLDocument, ns === HTMLNS ? XHTMLTYPE : ns === SVGNS ? 'image/svg+xml' : XMLTYPE, 0);
		const root = qname === null || qname === '' ? null : d.createElementNS(ns, qname);
		if (doctype !== null)
			d.appendChild(doctype);
		if (root !== null)
			d.appendChild(root);
		return d;
	}
	createHTMLDocument(title) {
		const d = newdoc(HTMLDocument, HTMLTYPE, 0);
		d.appendChild(this.createDocumentType('html', '', ''));
		const html = d.createElement('html'), head = d.createElement('head');
		if (title !== undefined) {
			const t = d.createElement('title');
			t.appendChild(d.createTextNode(title));
			head.appendChild(t);
		}
		html.append(head, d.createElement('body'));
		d.appendChild(html);
		return d;
	}
}

// ---- fonts (CSS Font Loading 3) ----
//
// The document's faces are its @font-face rules', which the page fetches
// as its text needs them, and those a script made and added, which are
// @font-face rules of an adopted sheet of their own (pushadopted).

const FACES = new Set();
const FACEDESCS = {style: ['font-style', 'normal'], weight: ['font-weight', 'normal'], stretch: ['font-stretch', 'normal'],
	width: ['font-width', 'normal'],
	unicodeRange: ['unicode-range', 'U+0-10FFFF'], featureSettings: ['font-feature-settings', 'normal'],
	variationSettings: ['font-variation-settings', 'normal'], display: ['font-display', 'auto'],
	ascentOverride: ['ascent-override', 'normal'], descentOverride: ['descent-override', 'normal'],
	lineGapOverride: ['line-gap-override', 'normal'], sizeAdjust: ['size-adjust', '100%']};

function unquote(s) {
	s = s.trim();
	return /^(["']).*\1$/.test(s) ? s.slice(1, -1) : s;
}

// one descriptor's value, as a rule may hold it: no end of the
// declaration or the block in it outside a string or parentheses
function facevalue(s) {
	s = str(s).trim();
	if (s === '' || /[;{}]/.test(s.replace(/"[^"]*"|'[^']*'|\([^()]*\)/g, '')) || /[\n\\]/.test(s))
		throw domerr('SyntaxError', "Failed to construct 'FontFace': '" + s + "' is not a value.");
	return s;
}

class FontFace {
	constructor(family, source, descs = {}) {
		if (arguments.length < 2)
			throw new TypeError("Failed to construct 'FontFace': 2 arguments required, but only " + arguments.length + ' present.');
		const d = {};
		for (const k in FACEDESCS)
			d[k] = descs && descs[k] !== undefined ? facevalue(descs[k]) : FACEDESCS[k][1];
		hidden(this, {_family: str(family), _d: d, _css: false, _status: 'unloaded', _url: null, _src: ''});
		hidden(this, {_loaded: new Promise((ok, no) => hidden(this, {_ok: ok, _no: no}))});
		this._loaded.catch(() => {});	// (one never asked for is no unhandled rejection)
		if (source instanceof ArrayBuffer || ArrayBuffer.isView(source)) {
			const b = source instanceof ArrayBuffer ? new Uint8Array(source) : new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
			let s = '';
			for (let k = 0; k < b.length; k += 4096)
				s += String.fromCharCode(...b.subarray(k, k + 4096));
			this._src = 'url("data:font/ttf;base64,' + btoa(s) + '")';
			this._done();
			return;
		}
		// each url() against the page's address, as the rule has none of its own
		this._src = facevalue(source).replace(/url\(\s*("[^"]*"|'[^']*'|[^)\s]*)\s*\)/gi, (m, u) => {
			u = resolve(unquote(u)) || '';
			if (this._url === null)
				this._url = u;
			return 'url("' + u.replace(/"/g, '%22') + '")';
		});
	}
	_done() {
		this._status = 'loaded';
		this._ok(this);
	}
	_rule() {
		const n = '"' + this._family.replace(/["\\]/g, '\\$&').replace(/\n/g, '\\a ') + '"';
		let s = '@font-face { font-family: ' + n + '; src: ' + this._src + ';';
		for (const k in FACEDESCS)
			if (this._d[k] !== FACEDESCS[k][1])
				s += ' ' + FACEDESCS[k][0] + ': ' + this._d[k] + ';';
		return s + ' }';
	}
	get family() { return this._family; }
	set family(v) { this._family = str(v); this._changed(); }
	_changed() {
		if (FACES.has(this))
			pushadopted(1);
	}
	get status() { return this._status; }
	get loaded() { return this._loaded; }
	load() {
		if (this._status === 'unloaded') {
			if (this._css || this._url === null) {
				this._done();	// a rule's: the page fetches it for the text that needs it
				return this._loaded;
			}
			this._status = 'loading';
			fetch(this._url).then((r) => {
				if (!r.ok)
					throw 0;
				this._done();
			}).catch(() => {
				this._status = 'error';
				this._no(domerr('NetworkError', 'A network error occurred.'));
			});
		}
		return this._loaded;
	}
}
for (const k in FACEDESCS)
	defineProperty(FontFace.prototype, k, {
		get() { return this._d[k]; },
		set(v) { this._d[k] = facevalue(v); this._changed(); },
		enumerable: true, configurable: true,
	});

const RULEFACES = new Map();	// by a rule's text, so that a face is the same object each time

function cssfaces() {
	const l = [], seen = new Set();
	const rules = (rs) => {
		for (const r of rs)
			if (/^\s*@font-face/i.test(r)) {
				let f = RULEFACES.get(r);
				if (!f) {
					const m = parsedecls(r.slice(r.indexOf('{') + 1, r.lastIndexOf('}')));
					const val = (n) => { const v = m.get(n); return v === undefined ? undefined : str(Array.isArray(v) ? v[0] : v.value !== undefined ? v.value : v); };
					const fam = val('font-family'), src = val('src');
					if (fam === undefined || src === undefined)
						continue;
					const d = {};
					for (const k in FACEDESCS)
						if (val(FACEDESCS[k][0]) !== undefined)
							d[k] = val(FACEDESCS[k][0]);
					try {
						f = new FontFace(unquote(fam), src, d);
					} catch (e) {
						continue;
					}
					f._css = true;
					RULEFACES.set(r, f);
				}
				if (!seen.has(f)) {
					seen.add(f);
					l.push(f);
				}
			} else if (/^\s*@(media|supports|layer)\b[^;{]*\{/i.test(r))
				rules(splitrules(r.slice(r.indexOf('{') + 1, r.lastIndexOf('}'))));
	};
	for (const sh of document.styleSheets)
		if (!sh.disabled)
			rules(sh._load().map((r) => r._t));
	return l;
}

// the faces of the families a font shorthand names
function facesfor(font) {
	font = str(font);
	const m = /^(?:.*?\s)?[\d.]+(?:[a-z]+|%)(?:\s*\/\s*\S+)?\s+(.+)$/i.exec(font.trim());
	if (!m)
		throw domerr('SyntaxError', "Could not resolve '" + font + "' as a font.");
	const want = new Set((m[1].match(/"[^"]*"|'[^']*'|[^,]+/g) || []).map((s) => unquote(s).toLowerCase()));
	return [...FONTS].filter((f) => want.has(f.family.toLowerCase()));
}

class FontFaceSet extends EventTarget {
	get status() { return 'loaded'; }
	get size() { return cssfaces().length + FACES.size; }
	get ready() { return FONTSREADY; }
	[Symbol.iterator]() { return this.values(); }
	values() { return [...cssfaces(), ...FACES][Symbol.iterator](); }
	keys() { return this.values(); }
	entries() { return [...this].map((f) => [f, f])[Symbol.iterator](); }
	has(f) { return FACES.has(f) || cssfaces().includes(f); }
	forEach(fn, self) {
		for (const f of this)
			fn.call(self, f, f, this);
	}
	add(f) {
		if (!(f instanceof FontFace))
			throw new TypeError("Failed to execute 'add' on 'FontFaceSet': parameter 1 is not of type 'FontFace'.");
		if (f._css)
			throw domerr('InvalidModificationError', "Failed to execute 'add' on 'FontFaceSet': Cannot add a CSS-connected FontFace.");
		if (!FACES.has(f)) {
			FACES.add(f);
			pushadopted(1);
		}
		return this;
	}
	delete(f) {
		if (!FACES.delete(f))
			return false;
		pushadopted(1);
		return true;
	}
	clear() {
		if (FACES.size === 0)
			return;
		FACES.clear();
		pushadopted(1);
	}
	load(font) {
		let l;
		try {
			l = facesfor(font);
		} catch (e) {
			return Promise.reject(e);
		}
		return Promise.all(l.map((f) => f.load()));
	}
	// (whether text would wait for a face: a rule's are fetched with the page)
	check(font) { return facesfor(font).every((f) => f._css || f._status === 'loaded'); }
}
const FONTS = new FontFaceSet();
const FONTSREADY = Promise.resolve(FONTS);

// ---- ranges and the selection (DOM 5, Selection API) ----
//
// A boundary point is [node, offset] in node numbers.  A range is not
// live: a point past what its node now holds is taken as its end.

function pointlen(i) {
	const k = N.kind(i);
	return k === TEXT || k === COMMENT ? N.data(i).length : k === DOCTYPE ? 0 : N.children(i, false).length;
}

function childindex(i) {
	let k = 0;
	while ((i = N.prev(i)))
		k++;
	return k;
}

// where the point (i, o) is: the indices down to it
function pointpath(i, o) {
	const r = [o];
	for (let p = N.parent(i); p; p = N.parent(i = p))
		r.unshift(childindex(i));
	r.unshift(i);	// the root
	return r;
}

// -1, 0 or 1 as (a, ao) is before, at or after (b, bo)
function pointcmp(a, ao, b, bo) {
	if (a === b)
		return Math.sign(ao - bo);
	const p = pointpath(a, ao), q = pointpath(b, bo);
	for (let k = 1; ; k++) {
		if (k === p.length - 1 && k === q.length - 1)
			return Math.sign(p[k] - q[k]);
		if (k === p.length - 1)
			return p[k] <= q[k] ? -1 : 1;	// q goes on down into child q[k]
		if (k === q.length - 1)
			return q[k] <= p[k] ? 1 : -1;
		if (p[k] !== q[k])
			return p[k] < q[k] ? -1 : 1;
	}
}

function rootof(i) {
	for (let p; (p = N.parent(i)); )
		i = p;
	return i;
}

function pointcheck(n, o) {
	const i = nodeid(n);
	if (N.kind(i) === DOCTYPE)
		throw domerr('InvalidNodeTypeError', 'a doctype has no boundary points');
	o >>>= 0;
	if (o > pointlen(i))
		throw domerr('IndexSizeError', 'The offset ' + o + ' is larger than the node\'s length (' + pointlen(i) + ').');
	return [i, o];
}

// the same where one may be in a shadow tree: a shadow root is before
// its host's children
function composedcmp(a, ao, b, bo) {
	const path = (i, o) => {
		const r = [];
		for (;;) {
			r.unshift(...pointpath(i, o).slice(1));
			i = hostid(rootof(i));
			if (!i)
				return [1, ...r];
			o = -1;
		}
	};
	if (a === b)
		return Math.sign(ao - bo);
	const p = path(a, ao), q = path(b, bo);
	for (let k = 1; ; k++) {
		if (k === p.length - 1)
			return k === q.length - 1 ? Math.sign(p[k] - q[k]) : p[k] <= q[k] ? -1 : 1;
		if (k === q.length - 1)
			return q[k] <= p[k] ? 1 : -1;
		if (p[k] !== q[k])
			return p[k] < q[k] ? -1 : 1;
	}
}
// in the document, or a shadow tree of it
function inpage(i) {
	for (;;) {
		const r = rootof(i);
		if (r === 1)
			return true;
		if (!(i = hostid(r)))
			return false;
	}
}
// Range._pieces, of what is shown between two points: through the flat
// tree, a host's children its shadow root's and a slot's what it is given
function flatpieces(a, ao, b, bo) {
	const r = [];
	let at = 0;	// 0 before it, 1 in it, 2 past it
	const visit = (i) => {
		const k = N.kind(i);
		if (k === TEXT || k === COMMENT) {
			if (i === a)
				at = 1;
			if (k === TEXT && at === 1) {
				const f = i === a ? ao : 0, t = i === b ? bo : N.data(i).length;
				if (t > f)
					r.push([i, f, t]);
			}
			if (i === b)
				at = 2;
			return;
		}
		const h = k === ELEMENT && W[i] && W[i]._shadowroot, c = h ? idof(h) : i;
		const given = k === ELEMENT && N.name(i) === 'slot' ? slotted(i, false) : [];
		const kids = given.length ? given : N.children(c, false);
		const whole = c !== i || given.length;	// i's own points are at its ends
		if (whole) {
			if (i === a && ao === 0)
				at = 1;
			if (i === b && bo === 0) {
				at = 2;
				return;
			}
		}
		if (k === ELEMENT && !kids.length && at === 1 && i !== a && i !== b)
			r.push([i, 0, 0]);
		for (let x = 0; x <= kids.length; x++) {
			if (!given.length && (c === i || c === a || c === b)) {
				if (c === a && x === ao)
					at = 1;
				if (c === b && x === bo) {
					at = 2;
					return;
				}
			}
			if (x < kids.length)
				visit(kids[x]);
			if (at === 2)
				return;
		}
		if (whole) {
			if (i === a && ao !== 0)
				at = 1;
			if (i === b)
				at = 2;
		}
	};
	visit(1);
	return r;
}

// n's parent and its place there
function pointat(n, after) {
	const i = nodeid(n), p = N.parent(i);
	if (!p)
		throw domerr('InvalidNodeTypeError', 'the given Node has no parent.');
	return [p, childindex(i) + after];
}

function liverange(r) {
	if (RANGES.push(r) > 64)
		RANGES.shift();
	return r;
}

class Range {
	#s = [1, 0];
	#e = [1, 0];
	_points() {
		return [this.#s[0], Math.min(this.#s[1], pointlen(this.#s[0])), this.#e[0], Math.min(this.#e[1], pointlen(this.#e[0]))];
	}
	// its points, moved: f gives one's new offset, node a new point or null
	_move(f, node) {
		const go = (p) => { const n = node && node(p[0], p[1]); if (n) return n; const k = f(p[0], p[1]); return k === p[1] ? p : [p[0], k]; };
		const s = go(this.#s), e = go(this.#e);
		if (s !== this.#s || e !== this.#e)
			this._set(s, e);
	}
	_set(s, e) {
		this.#s = s;
		this.#e = e;
		if (SELECTION)
			SELECTION._changed(this);
		if (HIGHLIGHTS.size)
			highlighted();
	}
	get startContainer() { return wrap(this.#s[0]); }
	get startOffset() { return this._points()[1]; }
	get endContainer() { return wrap(this.#e[0]); }
	get endOffset() { return this._points()[3]; }
	get collapsed() { const [a, ao, b, bo] = this._points(); return a === b && ao === bo; }
	get commonAncestorContainer() {
		const up = new Set();
		for (let i = this.#s[0]; i; i = N.parent(i))
			up.add(i);
		for (let i = this.#e[0]; i; i = N.parent(i))
			if (up.has(i))
				return wrap(i);
		return document;
	}
	setStart(n, o) {
		const p = pointcheck(n, o);
		this._set(p, rootof(p[0]) !== rootof(this.#e[0]) || pointcmp(p[0], p[1], this.#e[0], this.#e[1]) > 0 ? p : this.#e);
	}
	setEnd(n, o) {
		const p = pointcheck(n, o);
		this._set(rootof(p[0]) !== rootof(this.#s[0]) || pointcmp(p[0], p[1], this.#s[0], this.#s[1]) < 0 ? p : this.#s, p);
	}
	setStartBefore(n) { const p = pointat(n, 0); this.setStart(wrap(p[0]), p[1]); }
	setStartAfter(n) { const p = pointat(n, 1); this.setStart(wrap(p[0]), p[1]); }
	setEndBefore(n) { const p = pointat(n, 0); this.setEnd(wrap(p[0]), p[1]); }
	setEndAfter(n) { const p = pointat(n, 1); this.setEnd(wrap(p[0]), p[1]); }
	selectNode(n) { this._set(pointat(n, 0), pointat(n, 1)); }
	selectNodeContents(n) { const i = nodeid(n); pointcheck(n, 0); this._set([i, 0], [i, pointlen(i)]); }
	collapse(tostart = false) { if (tostart) this._set(this.#s, this.#s); else this._set(this.#e, this.#e); }
	cloneRange() { const r = new Range(); r.#s = this.#s; r.#e = this.#e; return liverange(r); }
	detach() {}
	comparePoint(n, o) {
		const [i, k] = pointcheck(n, o), [a, ao, b, bo] = this._points();
		if (rootof(i) !== rootof(a))
			throw domerr('WrongDocumentError', 'the node is not in the range\'s tree');
		return pointcmp(i, k, a, ao) < 0 ? -1 : pointcmp(i, k, b, bo) > 0 ? 1 : 0;
	}
	isPointInRange(n, o) { return rootof(nodeid(n)) === rootof(this.#s[0]) && this.comparePoint(n, o) === 0; }
	intersectsNode(n) {
		const i = nodeid(n), [a, ao, b, bo] = this._points();
		if (rootof(i) !== rootof(a))
			return false;
		const p = N.parent(i);
		if (!p)
			return true;
		const k = childindex(i);
		return pointcmp(p, k, b, bo) < 0 && pointcmp(p, k + 1, a, ao) > 0;
	}
	compareBoundaryPoints(how, r) {
		const [a, ao, b, bo] = this._points(), [c, co, d, dq] = r._points();
		switch (how & 0xffff) {
		case 0: return pointcmp(a, ao, c, co);	// START_TO_START
		case 1: return pointcmp(b, bo, c, co);	// START_TO_END
		case 2: return pointcmp(b, bo, d, dq);	// END_TO_END
		case 3: return pointcmp(a, ao, d, dq);	// END_TO_START
		}
		throw domerr('NotSupportedError', 'The comparison method provided must be one of START_TO_START, START_TO_END, END_TO_END or END_TO_START.');
	}
	// the text in it, [node, from, to] for each text node, and [node,
	// 0, 0] for each element with nothing in it (an image)
	_pieces() {
		const [a, ao, b, bo] = this._points(), r = [];
		const visit = (i) => {
			const k = N.kind(i);
			if (k === TEXT) {
				const from = i === a ? ao : 0, to = i === b ? bo : N.data(i).length;
				if (to > from && (i === a || pointcmp(i, 0, a, ao) >= 0) && (i === b || pointcmp(i, 0, b, bo) < 0))
					r.push([i, from, to]);
				return;
			}
			const p = N.parent(i);
			if (p && i !== a && i !== b) {
				const x = childindex(i);
				if (pointcmp(p, x + 1, a, ao) <= 0 || pointcmp(p, x, b, bo) >= 0)
					return;
			}
			const kids = N.children(i, false);
			if (k === ELEMENT && kids.length === 0 && i !== a && i !== b)
				r.push([i, 0, 0]);
			for (const c of kids)
				visit(c);
		};
		visit(idof(this.commonAncestorContainer));
		return r;
	}
	toString() { return this._pieces().map(([i, f, t]) => N.kind(i) === TEXT ? N.data(i).slice(f, t) : '').join(''); }
	// its content in a fragment: taken out of the document, or copied;
	// a node wholly inside goes whole, one it is partly in is copied
	// with what of it is inside
	_contents(take, keep) {
		const f = new DocumentFragment(), [a, ao, b, bo] = this._points(), todo = [];
		const part = (i, into) => {
			const p = N.parent(i), x = childindex(i);
			if (pointcmp(p, x + 1, a, ao) <= 0 && i !== a || pointcmp(p, x, b, bo) >= 0 && i !== b)
				return;
			if (i !== a && i !== b && pointcmp(p, x, a, ao) >= 0 && pointcmp(p, x + 1, b, bo) <= 0) {
				if (take)
					todo.push(() => { if (keep) into.appendChild(wrap(i)); else removenode(i); });
				else
					into.appendChild(wrap(i).cloneNode(true));
				return;
			}
			const c = wrap(i).cloneNode(false);
			if (N.kind(i) === TEXT || N.kind(i) === COMMENT) {
				const from = i === a ? ao : 0, to = i === b ? bo : N.data(i).length;
				c.data = N.data(i).slice(from, to);
				if (take)
					todo.push(() => wrap(i).deleteData(from, to - from));
			}
			if (!take)
				into.appendChild(c);
			else if (keep)
				todo.push(() => into.appendChild(c));
			for (const k of N.children(i, false))
				part(k, c);
		};
		const top = idof(this.commonAncestorContainer);
		let after = null;
		if (N.kind(top) === TEXT || N.kind(top) === COMMENT)
			part(top, f);
		else {
			for (const k of N.children(top, false))
				part(k, f);
			// where it is once its content is gone
			let i = a;
			if (i !== top) {
				while (N.parent(i) !== top)
					i = N.parent(i);
				after = i;
			}
		}
		for (const g of todo)
			g();
		if (take) {
			let p = [a, ao];
			if (after)
				p = [top, childindex(after) + 1];
			this._set(p, p);
		}
		return f;
	}
	cloneContents() { return this._contents(false, true); }
	extractContents() { return this._contents(true, true); }
	deleteContents() { this._contents(true, false); }
	insertNode(n) {
		let [a, ao, b, bo] = this._points();
		const was = a === b && ao === bo;
		let ref = null, p = a;
		if (N.kind(a) === TEXT) {
			p = N.parent(a);
			if (!p)
				throw domerr('HierarchyRequestError', 'the text has no parent');
			ref = wrap(a).splitText(ao);
			if (b === a)
				[b, bo] = [idof(ref), bo - ao];
		} else
			ref = wrap(N.children(a, false)[ao] || 0);
		if (ref === n)
			ref = n.nextSibling;
		if (n.parentNode)
			n.parentNode.removeChild(n);
		const last = n instanceof DocumentFragment ? n.lastChild : n;
		wrap(p).insertBefore(n, ref);
		if (was && last)
			this._set([a, ao], [p, childindex(idof(last)) + 1]);
		else
			this._set([a, ao], b === p && b === a ? [b, bo + 1] : [b, bo]);
	}
	surroundContents(n) {
		const f = this.extractContents();
		n.replaceChildren();
		this.insertNode(n);
		n.appendChild(f);
		this.selectNode(n);
	}
	getClientRects() {
		const v = N.textrects(this._pieces().map((p) => p.join(' ')).join(' '), false), [, , sx, sy] = N.viewport(), r = [];
		for (let k = 0; k + 3 < v.length; k += 4)
			r.push(new DOMRect(v[k] - sx, v[k+1] - sy, v[k+2], v[k+3]));
		return r;
	}
	getBoundingClientRect() {
		const l = this.getClientRects();
		if (l.length === 0)
			return new DOMRect(0, 0, 0, 0);
		const x = Math.min(...l.map((r) => r.left)), y = Math.min(...l.map((r) => r.top));
		return new DOMRect(x, y, Math.max(...l.map((r) => r.right)) - x, Math.max(...l.map((r) => r.bottom)) - y);
	}
	createContextualFragment(html) {
		const f = new DocumentFragment();
		for (const n of N.parse(str(html)))
			N.insert(idof(f), n, 0);
		return f;
	}
}
for (const [k, v] of [['START_TO_START', 0], ['START_TO_END', 1], ['END_TO_END', 2], ['END_TO_START', 3]])
	for (const o of [Range, Range.prototype])
		defineProperty(o, k, {value: v, enumerable: true});

let SELECTION;

// ranges that stay as they were made (DOM 5.2)
class StaticRange {
	#p;
	constructor(init) {
		if (!init)
			throw new TypeError("Failed to construct 'StaticRange': 1 argument required, but only 0 present.");
		for (const n of [init.startContainer, init.endContainer])
			if (n instanceof DocumentType || n instanceof Attr)
				throw domerr('InvalidNodeTypeError', 'a boundary point in a doctype or attribute');
		this.#p = [nodeid(init.startContainer), init.startOffset >>> 0, nodeid(init.endContainer), init.endOffset >>> 0];
	}
	get startContainer() { return wrap(this.#p[0]); }
	get startOffset() { return this.#p[1]; }
	get endContainer() { return wrap(this.#p[2]); }
	get endOffset() { return this.#p[3]; }
	get collapsed() { return this.#p[0] === this.#p[2] && this.#p[1] === this.#p[3]; }
	_pieces() {
		const [a, ao, b, bo] = this.#p, r = new Range();
		if (ao > pointlen(a) || bo > pointlen(b) || rootof(a) !== rootof(b) || pointcmp(a, ao, b, bo) > 0)
			return [];	// (no longer valid: not painted)
		r._set([a, ao], [b, bo]);
		return r._pieces();
	}
}

// the CSS Custom Highlight API (Highlight API 1)
let hltold = false;
function highlighted() {
	if (hltold)
		return;
	hltold = true;
	queueMicrotask(() => {
		let k = 0;
		const l = [...HIGHLIGHTS].map(([name, h]) => [name, h, k++]).sort((a, b) => a[1].priority - b[1].priority || a[2] - b[2]);
		N.textrects(l.map(([name, h]) => '@' + name + ' ' + united([...h].flatMap((r) => rootof(idof(r.startContainer)) === 1 ? r._pieces() : []))).join('') || '@', true);
		hltold = false;	// (after: a StaticRange's text is found with a Range, which tells of its change)
	});
}
// pieces of text, those that meet or lie over each other made one: a
// highlight is painted once
function united(l) {
	const m = new Map();
	for (const p of l)
		if (m.has(p[0]))
			m.get(p[0]).push(p);
		else
			m.set(p[0], [p]);
	const r = [];
	for (const ps of m.values()) {
		ps.sort((a, b) => a[1] - b[1]);
		let u = null;
		for (const p of ps)
			if (u && p[1] <= u[2])
				u[2] = Math.max(u[2], p[2]);
			else
				r.push(u = [...p]);
	}
	return r.map((p) => p.join(' ')).join(' ');
}
class Highlight extends Set {
	#priority = 0;
	#type = 'highlight';
	constructor(...ranges) {
		super();
		for (const r of ranges)
			this.add(r);
	}
	get priority() { return this.#priority; }
	set priority(v) { this.#priority = v | 0; highlighted(); }
	get type() { return this.#type; }
	set type(v) {
		if (['highlight', 'spelling-error', 'grammar-error'].includes(v))
			this.#type = v;
		highlighted();
	}
	add(r) {
		if (!(r instanceof Range || r instanceof StaticRange))
			throw new TypeError("Failed to execute 'add' on 'Highlight': parameter 1 is not of type 'AbstractRange'.");
		super.add(r);
		highlighted();
		return this;
	}
	delete(r) { highlighted(); return super.delete(r); }
	clear() { highlighted(); super.clear(); }
}
class HighlightRegistry extends Map {
	set(name, h) {
		if (!(h instanceof Highlight))
			throw new TypeError("Failed to execute 'set' on 'HighlightRegistry': parameter 2 is not of type 'Highlight'.");
		name = str(name);
		super.set(name, h);
		highlighted();
		return this;
	}
	delete(name) { highlighted(); return super.delete(str(name)); }
	clear() { highlighted(); super.clear(); }
}
const HIGHLIGHTS = new HighlightRegistry();

class Selection {
	#r = null;
	#c = null;	// its start and end where one is in a shadow tree: the range, which cannot say so, is at its end
	#back = false;	// its focus is its start
	#told = false;
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	// the range is the selection's and has changed (or the selection
	// has): shown, and the page told once this task is done
	_changed(r) {
		if (r) {
			if (r !== this.#r)
				return;
			this.#c = null;
		}
		this._show();
		if (this.#told)
			return;
		this.#told = true;
		settimer(() => { this.#told = false; fire(document, 'selectionchange', {}); }, 0, [], false);
	}
	_show() {
		showcaret();
		const l = !this.#r ? [] : SHADOWS.length ? flatpieces(...(this.#c || this.#r._points())) : this.#r._pieces();
		N.textrects(l.map((p) => p.join(' ')).join(' '), true);
	}
	// the live ranges with its own; its points in shadow trees moved
	_live(set, f, node) {
		if (this.#r && !this.#c)
			set.add(this.#r);
		else if (this.#c) {
			const [a, ao, b, bo] = this.#c;
			const go = (i, k) => node && node(i, k) || [i, f(i, k)];
			this.#c = [...go(a, ao), ...go(b, bo)];
			if (this.#c.some((x, k) => x !== [a, ao, b, bo][k]))
				this._changed();
		}
	}
	// a selection made in what is edited gives it the focus
	_edits() {
		let host = 0;
		for (let i = idof(this.#r.commonAncestorContainer); i; i = N.parent(i)) {
			const v = N.kind(i) === ELEMENT ? N.attr(i, 'contenteditable') : null;
			if (v === 'false')
				break;
			if (v !== null) {
				if (i === focused)
					return;	// (a host in another keeps it)
				host = i;
			}
		}
		if (host && host !== focused)
			wrap(host).focus();
	}
	_put(a, ao, b, bo) {	// anchor and focus
		const r = new Range();
		this.#r = this.#c = null;
		this.#back = composedcmp(a, ao, b, bo) > 0;
		if (this.#back)
			[a, ao, b, bo] = [b, bo, a, ao];
		if (rootof(a) !== rootof(b)) {
			r._set([b, bo], [b, bo]);
			this.#c = [a, ao, b, bo];
		} else
			r._set([a, ao], [b, bo]);
		this.#r = r;
		this._changed();
		this._edits();
	}
	_ends() {
		if (!this.#r)
			return [0, 0, 0, 0];
		const [a, ao, b, bo] = this.#c || this.#r._points();
		return this.#back ? [b, bo, a, ao] : [a, ao, b, bo];
	}
	get anchorNode() { return wrap(this._ends()[0]); }
	get anchorOffset() { return this._ends()[1]; }
	get focusNode() { return wrap(this._ends()[2]); }
	get focusOffset() { return this._ends()[3]; }
	get isCollapsed() { return !this.#r || !this.#c && this.#r.collapsed; }
	get rangeCount() { return this.#r ? 1 : 0; }
	get type() { return !this.#r ? 'None' : this.isCollapsed ? 'Caret' : 'Range'; }
	// (Selection API: the points as they are, those in shadow roots not named moved out to their hosts)
	getComposedRanges(...o) {
		if (!this.#r)
			return [];
		const known = o.length && o[0] && Array.isArray(o[0].shadowRoots) ? o[0].shadowRoots : o;
		let [a, ao, b, bo] = this.#c || this.#r._points();
		const out = (i, k, after) => {
			for (let r, h; (h = hostid(r = rootof(i))) && !known.includes(wrap(r)); )
				[i, k] = [N.parent(h), childindex(h) + after];
			return [i, k];
		};
		[a, ao] = out(a, ao, 0);
		[b, bo] = out(b, bo, 1);
		return [new StaticRange({startContainer: wrap(a), startOffset: ao, endContainer: wrap(b), endOffset: bo})];
	}
	get direction() { return this.isCollapsed ? 'none' : this.#back ? 'backward' : 'forward'; }
	getRangeAt(k) {
		if (!this.#r || k >>> 0)
			throw domerr('IndexSizeError', "Failed to execute 'getRangeAt' on 'Selection': " + k + ' is not a valid index.');
		return this.#r;
	}
	addRange(r) {
		if (this.#r || !(r instanceof Range) || rootof(r._points()[0]) !== 1)
			return;
		this.#r = r;
		this.#back = false;
		this._changed();
		this._edits();
	}
	removeRange(r) {
		if (r !== this.#r)
			throw domerr('NotFoundError', 'the range is not the selection\'s');
		this.removeAllRanges();
	}
	removeAllRanges() {
		if (!this.#r)
			return;
		this.#r = this.#c = null;
		this._changed();
	}
	empty() { this.removeAllRanges(); }
	collapse(n, o = 0) {
		if (n === null || n === undefined) {
			this.removeAllRanges();
			return;
		}
		const [i, k] = pointcheck(n, o);
		if (inpage(i))
			this._put(i, k, i, k);
	}
	setPosition(n, o = 0) { this.collapse(n, o); }
	_need() {
		if (!this.#r)
			throw domerr('InvalidStateError', 'there is no selection');
		return this.#r._points();
	}
	collapseToStart() { const [a, ao] = this._need(); this._put(a, ao, a, ao); }
	collapseToEnd() { const [, , b, bo] = this._need(); this._put(b, bo, b, bo); }
	extend(n, o = 0) {
		this._need();
		const [i, k] = pointcheck(n, o), [a, ao] = this._ends();
		if (inpage(i))
			this._put(a, ao, i, k);
	}
	setBaseAndExtent(a, ao, b, bo) {
		const p = pointcheck(a, ao), q = pointcheck(b, bo);
		if (inpage(p[0]) && inpage(q[0]))
			this._put(p[0], p[1], q[0], q[1]);
	}
	selectAllChildren(n) {
		const i = nodeid(n);
		pointcheck(n, 0);
		if (inpage(i))
			this._put(i, 0, i, N.children(i, false).length);
	}
	modify() {}
	deleteFromDocument() { if (this.#r) this.#r.deleteContents(); }
	containsNode(n, partly = false) {
		if (!this.#r)
			return false;
		if (partly)
			return this.#r.intersectsNode(n);
		const i = nodeid(n), p = N.parent(i), [a, ao, b, bo] = this.#r._points();
		if (!p || rootof(i) !== 1)
			return false;
		const k = childindex(i);
		return pointcmp(p, k, a, ao) >= 0 && pointcmp(p, k + 1, b, bo) <= 0;
	}
	toString() { return !this.#r ? '' : this.#c ? flatpieces(...this.#c).map(([i, f, t]) => N.kind(i) === TEXT ? N.data(i).slice(f, t) : '').join('') : this.#r.toString(); }
}
SELECTION = new Selection(KEY);

const NodeFilter = {FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3, SHOW_ALL: 0xffffffff,
	SHOW_ELEMENT: 1, SHOW_ATTRIBUTE: 2, SHOW_TEXT: 4, SHOW_CDATA_SECTION: 8, SHOW_PROCESSING_INSTRUCTION: 64,
	SHOW_COMMENT: 128, SHOW_DOCUMENT: 256, SHOW_DOCUMENT_TYPE: 512, SHOW_DOCUMENT_FRAGMENT: 1024};

class TreeWalker {
	constructor(key, root, what, filter, iter) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {root, whatToShow: what >>> 0, filter, currentNode: root, _iter: iter, _ref: root, _before: true});
	}
	_accept(n) {
		const t = n.nodeType;
		if (!(this.whatToShow & (1 << (t - 1))))
			return 3;
		if (!this.filter)
			return 1;
		const f = typeof this.filter === 'function' ? this.filter : this.filter.acceptNode.bind(this.filter);
		return f(n);
	}
	_nextin(i) {
		const r = idof(this.root);
		if (N.first(i))
			return N.first(i);
		for (; i && i !== r; i = N.parent(i))
			if (N.next(i))
				return N.next(i);
		return 0;
	}
	_previn(i) {
		const r = idof(this.root);
		if (i === r)
			return 0;
		let p = N.prev(i);
		if (!p)
			return N.parent(i);
		while (N.last(p))
			p = N.last(p);
		return p;
	}
	nextNode() {
		if (this._iter) {
			let i = idof(this._ref);
			if (this._before) {
				this._before = false;
				if (this._accept(this._ref) === 1)
					return this._ref;
			}
			for (i = this._nextin(i); i; i = this._nextin(i)) {
				this._ref = wrap(i);
				if (this._accept(this._ref) === 1)
					return this._ref;
			}
			return null;
		}
		for (let i = this._nextin(idof(this.currentNode)); i; i = this._nextin(i)) {
			const w = wrap(i);
			const a = this._accept(w);
			if (a === 1) {
				this.currentNode = w;
				return w;
			}
		}
		return null;
	}
	previousNode() {
		for (let i = this._previn(idof(this._iter ? this._ref : this.currentNode)); i; i = this._previn(i)) {
			const w = wrap(i);
			if (this._accept(w) === 1) {
				if (this._iter)
					this._ref = w;
				else
					this.currentNode = w;
				return w;
			}
		}
		return null;
	}
	get referenceNode() { return this._ref; }
	parentNode() {
		for (let i = N.parent(idof(this.currentNode)); i && i !== N.parent(idof(this.root)); i = N.parent(i)) {
			const w = wrap(i);
			if (this._accept(w) === 1) {
				this.currentNode = w;
				return w;
			}
		}
		return null;
	}
	_sib(first, next) {
		for (let i = first(idof(this.currentNode)); i; i = next(i)) {
			const w = wrap(i);
			if (this._accept(w) === 1) {
				this.currentNode = w;
				return w;
			}
		}
		return null;
	}
	firstChild() { return this._sib(N.first, N.next); }
	lastChild() { return this._sib(N.last, N.prev); }
	nextSibling() { return this._sib(N.next, N.next); }
	previousSibling() { return this._sib(N.prev, N.prev); }
	detach() {}
}

// ---- timers ----

const TIMERS = new Map();
let timerid = 0;

function settimer(f, ms, args, repeat) {
	const id = ++timerid;
	if (typeof f !== 'function') {
		const src = str(f);
		f = () => { const [bad, v] = N.eval(src, pageurl); if (bad) report(v); };
	}
	ms = +ms || 0;
	if (ms < 0 || ms !== ms)
		ms = 0;
	TIMERS.set(id, {f, args, ms: repeat ? Math.max(ms, 4) : ms, repeat});
	N.timer(id, ms);
	return id;
}

function timerfired(id) {
	const t = TIMERS.get(id);
	if (!t)
		return;
	if (t.repeat)
		N.timer(id, t.ms);
	else
		TIMERS.delete(id);
	try {
		t.f.apply(G, t.args);
	} catch (x) {
		report(x);
	}
}

function queuetask(f) {
	settimer(f, 0, [], false);
}

let rafs = [], rafid = 0, rafpending = false;

function requestAnimationFrame(f) {
	if (typeof f !== 'function')
		throw new TypeError("Failed to execute 'requestAnimationFrame': The callback provided as parameter 1 is not a function.");
	const id = ++rafid;
	rafs.push([id, f]);
	if (!rafpending) {
		rafpending = true;
		settimer(frame, 16, [], false);
	}
	return id;
}

// scroll containers a script has scrolled: told of it, once each, in the
// next frame before its callbacks, and that it has ended there (CSSOM
// View §13.1)
const SCROLLED = new Set();
function wasscrolled(i) {
	SCROLLED.add(i);
	atframe();
}
function atframe() {
	if (!rafpending) {
		rafpending = true;
		settimer(frame, 16, [], false);
	}
}
// one a person scrolls has ended once it has been still a moment
const SCROLLENDS = new Map();
function scrollends(i) {
	if (SCROLLENDS.has(i))
		TIMERS.delete(SCROLLENDS.get(i));
	SCROLLENDS.set(i, settimer(() => {
		SCROLLENDS.delete(i);
		if (i === 0)
			fire(document, 'scrollend', {bubbles: true});
		else if (element(i))
			fire(wrap(i), 'scrollend', {});
	}, 120, [], false));
}

function frame() {
	rafpending = false;
	const sc = [...SCROLLED];
	SCROLLED.clear();
	for (const type of ['scroll', 'scrollend'])
		for (const i of sc)
			if (element(i))
				try { fire(wrap(i), type, {}); } catch (x) { report(x); }
	const now = N.now();
	const l = rafs;
	rafs = [];
	if (RATED.size)
		rated();
	for (const [, f] of l)
		try { f(now); } catch (x) { report(x); }
	observe();
	if (PAINTS.size)
		canvaspaints();
}

function cancelAnimationFrame(id) {
	rafs = rafs.filter(([k]) => k !== id);
}

function requestIdleCallback(f, opts) {
	return settimer(() => {
		const end = N.now() + 50;
		f({didTimeout: false, timeRemaining: () => Math.max(0, end - N.now())});
	}, 1, [], false);
}

// ---- storage ----

class Storage {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_m: new Map()});
	}
}

const STORAGEMETHODS = {
	getItem(m, k) { k = str(k); return m.has(k) ? m.get(k) : null; },
	setItem(m, k, v) { m.set(str(k), str(v)); },
	removeItem(m, k) { m.delete(str(k)); },
	clear(m) { m.clear(); },
	key(m, n) { const a = [...m.keys()]; n = n >>> 0; return n < a.length ? a[n] : null; },
};

// localStorage lives in the origin's store, when it has one: lines of
// key and value, a tab between, with backslash, tab and newline escaped;
// written a moment after a change, all of it.  It is read when the page
// first uses it, not when the page starts (a site's megabyte of it was a
// quarter of a second before its first script), and a key's line is
// kept as it was read or last written, so that writing the store after
// a change escapes what changed and not all of it.
function unesc(s) {
	if (s.indexOf('\\') < 0)
		return s;
	const p = s.split('\\\\');
	for (let i = 0; i < p.length; i++)
		if (p[i].indexOf('\\') >= 0) {
			p[i] = p[i].split('\\t').join('\t').split('\\n').join('\n');
			if (p[i].indexOf('\\') >= 0)	// not as esc writes it
				return s.replace(/\\(.)/g, (m, c) => c === 't' ? '\t' : c === 'n' ? '\n' : c);
		}
	return p.join('\\');
}

function esc(s) {
	if (s.indexOf('\\') >= 0)
		s = s.split('\\').join('\\\\');
	if (s.indexOf('\t') >= 0)
		s = s.split('\t').join('\\t');
	if (s.indexOf('\n') >= 0)
		s = s.split('\n').join('\\n');
	return s;
}

function persistent(name) {
	const m = new Map();
	const lines = new Map();	// a key's line in the store, while it is still the key's value
	let nostore = false, pending = false;
	return storage(m, (key) => {
		if (nostore)
			return;
		if (key === undefined)
			lines.clear();
		else
			lines.delete(key);
		if (pending)
			return;
		pending = true;
		queuetask(() => {
			pending = false;
			const t = [];
			for (const [k, v] of m) {
				let l = lines.get(k);
				if (l === undefined) {
					l = esc(k) + '\t' + esc(v);
					lines.set(k, l);
				}
				t.push(l);
			}
			t.push('');
			N.storesave(name, t.join('\n'));
		});
	}, () => {
		const text = N.storeload(name);
		if (text === null) {
			nostore = true;
			return;
		}
		for (const line of text.split('\n')) {
			const k = line.indexOf('\t');
			if (k >= 0) {
				const key = unesc(line.slice(0, k));
				m.set(key, unesc(line.slice(k + 1)));
				lines.set(key, line);
			}
		}
	});
}

// changed(key) after a key's value changes (no key: all of them); load()
// fills m, once, before its first use
function storage(m = new Map(), changed = null, load = null) {
	const use = () => {
		if (load) {
			const f = load;
			load = null;
			f();
		}
	};
	return new Proxy(new Storage(KEY), {
		get(t, k) {
			if (typeof k === 'symbol')
				return t[k];
			if (k in STORAGEMETHODS)
				return (...a) => {
					use();
					const r = STORAGEMETHODS[k](m, ...a);
					if (changed && (k === 'setItem' || k === 'removeItem'))
						changed(str(a[0]));
					else if (changed && k === 'clear')
						changed();
					return r;
				};
			if (k === 'constructor')
				return Storage;
			if (k === 'toString')
				return () => '[object Storage]';
			use();
			if (k === 'length')
				return m.size;
			return m.has(k) ? m.get(k) : undefined;
		},
		set(t, k, v) {
			if (typeof k === 'string') {
				use();
				m.set(k, str(v));
				if (changed)
					changed(k);
			}
			return true;
		},
		deleteProperty(t, k) {
			use();
			m.delete(str(k));
			if (changed)
				changed(str(k));
			return true;
		},
		has(t, k) { use(); return typeof k === 'string' && (m.has(k) || k in STORAGEMETHODS); },
		ownKeys() { use(); return [...m.keys()]; },
		getOwnPropertyDescriptor(t, k) {
			use();
			return m.has(k) ? {value: m.get(k), writable: true, enumerable: true, configurable: true} : undefined;
		},
	});
}

// ---- encodings, base64, blobs ----

class TextEncoder {
	get encoding() { return 'utf-8'; }
	encode(s = '') { return new Uint8Array(utf8(str(s))); }
	encodeInto(s, dst) {
		const b = utf8(str(s));
		const n = Math.min(b.length, dst.length);
		dst.set(b.slice(0, n));
		return {read: str(s).length, written: n};
	}
}

class TextDecoder {
	constructor(label = 'utf-8', opts = {}) {
		label = str(label).trim().toLowerCase();
		const enc = {'utf-8': 'utf-8', utf8: 'utf-8', 'unicode-1-1-utf-8': 'utf-8', 'iso-8859-1': 'windows-1252',
			latin1: 'windows-1252', 'us-ascii': 'windows-1252', ascii: 'windows-1252', 'windows-1252': 'windows-1252',
			'utf-16le': 'utf-16le', 'utf-16': 'utf-16le'}[label];
		if (!enc)
			throw new RangeError("Failed to construct 'TextDecoder': The encoding label provided ('" + label + "') is invalid.");
		hidden(this, {_enc: enc, _fatal: !!opts.fatal, _bom: !opts.ignoreBOM});
	}
	get encoding() { return this._enc; }
	get fatal() { return this._fatal; }
	get ignoreBOM() { return !this._bom; }
	decode(input) {
		if (input === undefined)
			return '';
		let b;
		if (input instanceof ArrayBuffer)
			b = new Uint8Array(input);
		else if (ArrayBuffer.isView(input))
			b = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
		else
			throw new TypeError("Failed to execute 'decode' on 'TextDecoder': The provided value is not of type '(ArrayBuffer or ArrayBufferView)'");
		if (this._enc === 'windows-1252') {
			let s = '';
			for (let k = 0; k < b.length; k++)
				s += String.fromCharCode(b[k]);
			return s;
		}
		if (this._enc === 'utf-16le') {
			let s = '';
			for (let k = 0; k + 1 < b.length; k += 2)
				s += String.fromCharCode(b[k] | b[k + 1] << 8);
			return this._bom && s.charCodeAt(0) === 0xfeff ? s.slice(1) : s;
		}
		let start = 0;
		if (this._bom && b[0] === 0xef && b[1] === 0xbb && b[2] === 0xbf)
			start = 3;
		const s = unutf8(b, start);
		if (this._fatal && s.indexOf('�') >= 0)
			throw new TypeError("Failed to execute 'decode' on 'TextDecoder': The encoded data was not valid.");
		return s;
	}
}

const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function btoa(s) {
	s = str(s);
	let r = '';
	for (let k = 0; k < s.length; k += 3) {
		const a = s.charCodeAt(k), b = s.charCodeAt(k + 1), c = s.charCodeAt(k + 2);
		if (a > 255 || b > 255 || c > 255)
			throw domerr('InvalidCharacterError', "Failed to execute 'btoa' on 'Window': The string to be encoded contains characters outside of the Latin1 range.");
		r += B64[a >> 2] + B64[(a & 3) << 4 | (k + 1 < s.length ? b >> 4 : 0)] +
			(k + 1 < s.length ? B64[(b & 15) << 2 | (k + 2 < s.length ? c >> 6 : 0)] : '=') +
			(k + 2 < s.length ? B64[c & 63] : '=');
	}
	return r;
}

function atob(s) {
	s = str(s).replace(/[\t\n\f\r ]/g, '');
	if (s.length % 4 === 0)
		s = s.replace(/==?$/, '');
	if (s.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(s))
		throw domerr('InvalidCharacterError', "Failed to execute 'atob' on 'Window': The string to be decoded is not correctly encoded.");
	let r = '', acc = 0, n = 0;
	for (let k = 0; k < s.length; k++) {
		acc = acc << 6 | B64.indexOf(s[k]);
		n += 6;
		if (n >= 8) {
			n -= 8;
			r += String.fromCharCode(acc >> n & 255);
		}
	}
	return r;
}

function bytesof(x) {
	if (typeof x === 'string')
		return utf8(x);
	if (x instanceof ArrayBuffer)
		return [...new Uint8Array(x)];
	if (ArrayBuffer.isView(x))
		return [...new Uint8Array(x.buffer, x.byteOffset, x.byteLength)];
	if (x instanceof Blob)
		return x._b.slice();
	return utf8(str(x));
}

class Blob {
	constructor(parts = [], opts = {}) {
		const b = [];
		for (const p of parts)
			for (const c of bytesof(p))
				b.push(c);
		hidden(this, {_b: b, _type: opts.type ? str(opts.type).toLowerCase() : ''});
	}
	get size() { return this._b.length; }
	get type() { return this._type; }
	text() { return Promise.resolve(unutf8(this._b)); }
	arrayBuffer() { return Promise.resolve(new Uint8Array(this._b).buffer); }
	bytes() { return Promise.resolve(new Uint8Array(this._b)); }
	slice(start = 0, end = this._b.length, type = '') {
		const r = new Blob([], {type});
		r._b = this._b.slice(start, end);
		return r;
	}
	stream() { return streamof(this._b); }
}

class File extends Blob {
	constructor(parts, name, opts = {}) {
		super(parts, opts);
		hidden(this, {_name: str(name), _mod: opts.lastModified || Date.now()});
	}
	get name() { return this._name; }
	get lastModified() { return this._mod; }
}

class FileReader extends EventTarget {
	constructor() {
		super();
		hidden(this, {result: null, readyState: 0, error: null, onload: null, onloadend: null, onerror: null});
	}
	_done(r) {
		this.result = r;
		this.readyState = 2;
		queuetask(() => {
			const ev = new ProgressEvent('load');
			if (typeof this.onload === 'function') this.onload(ev);
			this.dispatchEvent(ev);
			if (typeof this.onloadend === 'function') this.onloadend(new ProgressEvent('loadend'));
		});
	}
	readAsText(b) { this._done(unutf8(b._b)); }
	readAsArrayBuffer(b) { this._done(new Uint8Array(b._b).buffer); }
	readAsDataURL(b) { this._done('data:' + (b.type || 'application/octet-stream') + ';base64,' + btoa(String.fromCharCode(...b._b))); }
	abort() {}
}

const BLOBURLS = new Map();

hidden(URL, {
	createObjectURL(b) {
		const u = 'blob:' + origin(parseurl(pageurl)) + '/' + crypto.randomUUID();
		BLOBURLS.set(u, b);
		return u;
	},
	revokeObjectURL(u) { BLOBURLS.delete(str(u)); },
});

class FormData {
	constructor(form) {
		hidden(this, {_l: []});
		if (form instanceof HTMLFormElement)
			for (const [k, v] of formentries(idof(form), 0))
				this._l.push([k, v]);
	}
	append(k, v, name) { this._l.push([str(k), v instanceof Blob ? v : str(v)]); }
	delete(k) { k = str(k); this._l = this._l.filter(([a]) => a !== k); }
	get(k) { k = str(k); const e = this._l.find(([a]) => a === k); return e ? e[1] : null; }
	getAll(k) { k = str(k); return this._l.filter(([a]) => a === k).map(([, v]) => v); }
	has(k) { k = str(k); return this._l.some(([a]) => a === k); }
	set(k, v) { this.delete(k); this.append(k, v); }
	forEach(f, self) { for (const [k, v] of this._l) f.call(self, v, k, this); }
	*entries() { yield* this._l.map((e) => e.slice()); }
	*keys() { for (const [k] of this._l) yield k; }
	*values() { for (const [, v] of this._l) yield v; }
	[Symbol.iterator]() { return this.entries(); }
}

// a form's entries (HTML §4.10.21.4), with its submitter
function formentries(form, submitter) {
	const r = [];
	for (const c of formcontrols(form, 'input,select,textarea,button')) {
		const name = N.attr(c, 'name');
		if (name === null || name === '' || N.attr(c, 'disabled') !== null)
			continue;
		const w = wrap(c);
		const tag = N.name(c);
		if (tag === 'input') {
			const t = w.type;
			if ((t === 'checkbox' || t === 'radio') && !w.checked)
				continue;
			if ((t === 'submit' || t === 'image' || t === 'button' || t === 'reset') && c !== submitter)
				continue;
			if (t === 'file')
				continue;
			r.push([name, w.value]);
		} else if (tag === 'button') {
			if (c === submitter)
				r.push([name, w.value]);
		} else if (tag === 'select') {
			for (const o of select(c, 'option', true))
				if (N.attr(o, 'selected') !== null)
					r.push([name, wrap(o).value]);
			if (!w.multiple && !select(c, 'option[selected]', true).length && select(c, 'option', true).length)
				r.push([name, wrap(select(c, 'option', false)).value]);
		} else
			r.push([name, w.value]);
	}
	return r;
}

function submitform(form, submitter) {
	const f = wrap(form);
	const action = (submitter && N.attr(submitter, 'formaction')) || N.attr(form, 'action') || pageurl;
	const method = ((submitter && N.attr(submitter, 'formmethod')) || N.attr(form, 'method') || 'get').toLowerCase();
	const u = parseurl(action, baseurl());
	if (!u)
		return;
	const body = new URLSearchParams(formentries(form, submitter)).toString();
	if (method === 'get') {
		u.query = body;
		navigate(serialize(u), false);
	} else if (method === 'post') {
		// a sign-in's password, an OAuth form_post: posted as a person's
		// submit is, url-encoded whatever the enctype (no file is sent)
		N.navigate(serialize(u), false, 'POST', 'application/x-www-form-urlencoded', body);
	}
}

// ---- fetch ----

const FETCHES = new Map();
let fetchid = 0;

function startfetch(method, url, headers, body, done) {
	const id = ++fetchid;
	FETCHES.set(id, done);
	if (url.startsWith('blob:')) {
		const b = BLOBURLS.get(url);
		queuetask(() => fetched(id, b ? 200 : 404, b ? 'OK' : 'Not Found', url, b && b.type ? 'Content-Type: ' + b.type : '',
			b ? unutf8(b._b) : '', undefined, b ? bytestr(b._b) : undefined));
		return id;
	}
	if (body instanceof Bin)
		N.fetch(id, method, url, headers, body.s, true);
	else
		N.fetch(id, method, url, headers, body, false);
	return id;
}

// ---- CORS ----
//
// The page's /mnt/web is an origin filter (appl/lib/web/originfs.b), not
// webfs: it sends the Origin, makes the preflight, decides the cookies,
// and gives a cross-origin response back only if CORS lets this origin
// read it.  A request says only its mode and credentials.

function pageorigin() {
	const u = parseurl(pageurl);
	return u ? origin(u) : 'null';
}

function crossorigin(url) {
	if (/^(data|blob|about):/i.test(url))
		return false;
	const u = parseurl(url);
	return !u || origin(u) !== pageorigin() || origin(u) === 'null';
}

// a script's request: (method, url, headers, body, credentials, mode, done)
function corsfetch(method, url, headers, body, creds, mode, done) {
	const lines = 'mode ' + mode + '\ncredentials ' + creds + '\n' + headerlines(headers);
	if (mode === 'no-cors' && crossorigin(url))
		// sent, but nothing of it is given back: an opaque response
		return startfetch(method, url, lines, body, (status, st, u, header, b, err) =>
			done(err !== undefined ? 0 : -1, '', '', '', '', err));
	return startfetch(method, url, lines, body, done);
}

// a response's body comes as text, and as bytes (raw, a character
// each) when they are not UTF-8
function fetched(id, status, statustext, url, header, body, err, raw) {
	const done = FETCHES.get(id);
	if (!done)
		return;
	FETCHES.delete(id);
	done(status, statustext, url, header, raw !== undefined ? new Bin(raw) : body, err);
}

// a body that is bytes, not text: s holds them a character each
class Bin {
	constructor(s) { this.s = s; }
	bytes() { const b = new Array(this.s.length); for (let k = 0; k < b.length; k++) b[k] = this.s.charCodeAt(k); return b; }
	text() { return unutf8(this.bytes()); }
}

function bytestr(b) {
	let s = '';
	for (let k = 0; k < b.length; k += 8192)
		s += String.fromCharCode.apply(null, b.slice(k, k + 8192));
	return s;
}

// a body's text, and its bytes
function bodytext(b) { return b instanceof Bin ? b.text() : b; }
function bodybytes(b) { return b instanceof Bin ? b.bytes() : utf8(b); }

function headerlines(h) {
	let s = '';
	for (const [k, v] of h)
		s += k + ': ' + v + '\n';
	return s;
}

class Headers {
	constructor(init) {
		hidden(this, {_m: new Map()});
		if (init instanceof Headers)
			for (const [k, v] of init._m)
				this._m.set(k, v.slice());
		else if (init && typeof init[Symbol.iterator] === 'function')
			for (const [k, v] of init)
				this.append(k, v);
		else if (init && typeof init === 'object')
			for (const k of Object.keys(init))
				this.append(k, init[k]);
	}
	append(k, v) {
		k = str(k).toLowerCase();
		v = str(v).trim();
		const l = this._m.get(k);
		if (l)
			l.push(v);
		else
			this._m.set(k, [v]);
	}
	set(k, v) { this._m.set(str(k).toLowerCase(), [str(v).trim()]); }
	get(k) { const l = this._m.get(str(k).toLowerCase()); return l ? l.join(', ') : null; }
	getSetCookie() { return this._m.get('set-cookie') || []; }
	has(k) { return this._m.has(str(k).toLowerCase()); }
	delete(k) { this._m.delete(str(k).toLowerCase()); }
	forEach(f, self) { for (const [k, v] of this) f.call(self, v, k, this); }
	*entries() { for (const k of [...this._m.keys()].sort()) yield [k, this._m.get(k).join(', ')]; }
	*keys() { for (const [k] of this.entries()) yield k; }
	*values() { for (const [, v] of this.entries()) yield v; }
	[Symbol.iterator]() { return this.entries(); }
}

function parseheaders(s) {
	const h = new Headers();
	for (const line of str(s).split(/\r?\n/)) {
		const k = line.indexOf(':');
		if (k > 0)
			h.append(line.slice(0, k).trim(), line.slice(k + 1).trim());
	}
	return h;
}

function streamof(bytes) {
	let done = false;
	return new ReadableStream({
		pull(c) {
			if (!done) {
				c.enqueue(new Uint8Array(bytes));
				done = true;
			}
			c.close();
		},
	});
}

class ReadableStream {
	constructor(source = {}) {
		const q = [];
		let closed = false, waiting = null;
		const controller = {
			enqueue(v) { if (waiting) { const w = waiting; waiting = null; w({value: v, done: false}); } else q.push(v); },
			close() { closed = true; if (waiting) { const w = waiting; waiting = null; w({value: undefined, done: true}); } },
			error(e) { closed = true; },
			desiredSize: 1,
		};
		hidden(this, {_q: q, locked: false, _pull: () => {
			if (q.length)
				return Promise.resolve({value: q.shift(), done: false});
			if (closed)
				return Promise.resolve({value: undefined, done: true});
			return new Promise((r) => {
				waiting = r;
				if (source.pull)
					Promise.resolve().then(() => source.pull(controller));
			});
		}});
		if (source.start)
			source.start(controller);
	}
	getReader() {
		this.locked = true;
		return {read: () => this._pull(), releaseLock: () => { this.locked = false; }, cancel: () => Promise.resolve(),
			closed: Promise.resolve()};
	}
	cancel() { return Promise.resolve(); }
	async *[Symbol.asyncIterator]() {
		for (;;) {
			const r = await this._pull();
			if (r.done)
				return;
			yield r.value;
		}
	}
	tee() { return [this, this]; }
	pipeTo() { return Promise.resolve(); }
	pipeThrough(t) { return t.readable; }
}

function bodyof(b, headers) {
	if (b === undefined || b === null)
		return null;
	if (typeof b === 'string' || b instanceof Bin)
		return b;
	if (b instanceof URLSearchParams) {
		if (headers && !headers.has('content-type'))
			headers.set('content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
		return b.toString();
	}
	if (b instanceof FormData) {
		const boundary = '----infernode' + Math.random().toString(36).slice(2);
		let s = '';
		for (const [k, v] of b._l)
			s += '--' + boundary + '\r\nContent-Disposition: form-data; name="' + k + '"' +
				(v instanceof Blob ? '; filename="' + (v.name || 'blob') + '"\r\nContent-Type: ' + (v.type || 'application/octet-stream') : '') +
				'\r\n\r\n' + (v instanceof Blob ? unutf8(v._b) : v) + '\r\n';
		s += '--' + boundary + '--\r\n';
		if (headers && !headers.has('content-type'))
			headers.set('content-type', 'multipart/form-data; boundary=' + boundary);
		return s;
	}
	if (b instanceof Blob) {
		if (headers && b.type && !headers.has('content-type'))
			headers.set('content-type', b.type);
		return new Bin(bytestr(b._b));
	}
	if (b instanceof ArrayBuffer || ArrayBuffer.isView(b))
		return new Bin(bytestr(bytesof(b)));
	return str(b);
}

class Body {
	_take() {
		if (this._used)
			return Promise.reject(new TypeError('body stream already read'));
		this._used = true;
		return Promise.resolve(this._body === null ? '' : this._body);
	}
	get bodyUsed() { return this._used; }
	get body() { return this._body === null ? null : streamof(bodybytes(this._body)); }
	text() { return this._take().then(bodytext); }
	json() { return this._take().then((s) => JSON.parse(bodytext(s))); }
	arrayBuffer() { return this._take().then((s) => new Uint8Array(bodybytes(s)).buffer); }
	bytes() { return this._take().then((s) => new Uint8Array(bodybytes(s))); }
	blob() { return this._take().then((s) => new Blob([new Uint8Array(bodybytes(s))], {type: this.headers.get('content-type') || ''})); }
	formData() { return this._take().then((s) => { const f = new FormData(); for (const [k, v] of new URLSearchParams(bodytext(s))) f.append(k, v); return f; }); }
}

class Request extends Body {
	constructor(input, init = {}) {
		super();
		let url, method = 'GET', headers, body = null, signal = null;
		if (input instanceof Request) {
			url = input.url;
			method = input.method;
			headers = new Headers(input.headers);
			body = input._body;
			signal = input.signal;
		} else {
			url = resolve(input);
			if (url === null)
				throw new TypeError("Failed to construct 'Request': Invalid URL");
			headers = new Headers();
		}
		if (init.method !== undefined)
			method = str(init.method).toUpperCase();
		if (init.headers !== undefined)
			headers = new Headers(init.headers);
		if (init.body !== undefined)
			body = bodyof(init.body, headers);
		if (init.signal !== undefined)
			signal = init.signal;
		hidden(this, {_url: url, _method: method, _headers: headers, _body: body, _used: false, _signal: signal,
			_credentials: init.credentials || 'same-origin', _mode: init.mode || 'cors', _cache: init.cache || 'default',
			_redirect: init.redirect || 'follow', _referrer: init.referrer || 'about:client'});
	}
	get url() { return this._url; }
	get method() { return this._method; }
	get headers() { return this._headers; }
	get signal() { return this._signal || new AbortController().signal; }
	get credentials() { return this._credentials; }
	get mode() { return this._mode; }
	get cache() { return this._cache; }
	get redirect() { return this._redirect; }
	get referrer() { return this._referrer; }
	get destination() { return ''; }
	get keepalive() { return false; }
	clone() { return new Request(this); }
}

class Response extends Body {
	constructor(body = null, init = {}) {
		super();
		const headers = new Headers(init.headers);
		hidden(this, {_body: bodyof(body, headers), _used: false, _status: init.status === undefined ? 200 : init.status | 0,
			_statusText: init.statusText === undefined ? '' : str(init.statusText), _headers: headers, _url: '',
			_type: 'default', _redirected: false});
	}
	static json(data, init = {}) {
		const r = new Response(JSON.stringify(data), init);
		if (!r.headers.has('content-type'))
			r.headers.set('content-type', 'application/json');
		return r;
	}
	static error() {
		const r = new Response(null, {status: 0});
		r._type = 'error';
		return r;
	}
	static redirect(url, status = 302) {
		return new Response(null, {status, headers: {location: resolve(url)}});
	}
	get status() { return this._status; }
	get ok() { return this._status >= 200 && this._status < 300; }
	get statusText() { return this._statusText; }
	get headers() { return this._headers; }
	get url() { return this._url; }
	get type() { return this._type; }
	get redirected() { return this._redirected; }
	clone() {
		const r = new Response(this._body, {status: this._status, statusText: this._statusText, headers: this._headers});
		r._url = this._url;
		r._type = this._type;
		return r;
	}
}

function abortreason(signal) {
	return signal.reason !== undefined ? signal.reason : domerr('AbortError', 'The user aborted a request.');
}

function fetch(input, init = {}) {
	let req;
	try {
		req = new Request(input, init);
	} catch (x) {
		return Promise.reject(x);
	}
	return new Promise((resolve_, reject) => {
		const signal = req._signal;
		if (signal && signal.aborted) {
			reject(abortreason(signal));
			return;
		}
		const id = corsfetch(req.method, req.url, req.headers, req._body, req._credentials, req._mode, (status, st, url, header, body, err) => {
			if (err !== undefined || status === 0) {
				if (err !== undefined && /^blocked by CORS/.test(err))
					console.error(err);
				reject(new TypeError('Failed to fetch'));
				return;
			}
			if (status === -1) {
				const r = new Response(null, {status: 0});
				r._type = 'opaque';
				resolve_(r);
				return;
			}
			const r = new Response(body === undefined ? null : body, {status, statusText: st, headers: parseheaders(header)});
			r._url = url;
			r._type = crossorigin(req.url) ? 'cors' : 'basic';
			r._redirected = url !== req.url;
			resolve_(r);
		});
		if (signal)
			signal.addEventListener('abort', () => {
				if (FETCHES.delete(id))
					reject(abortreason(signal));
			});
	});
}

class AbortSignal extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_aborted: false, _reason: undefined});
	}
	get aborted() { return this._aborted; }
	get reason() { return this._reason; }
	throwIfAborted() { if (this._aborted) throw this._reason; }
	_abort(reason) {
		if (this._aborted)
			return;
		this._aborted = true;
		this._reason = reason === undefined ? domerr('AbortError', 'signal is aborted without reason') : reason;
		fire(this, 'abort', {});
	}
	static abort(reason) {
		const s = new AbortSignal(KEY);
		s._abort(reason);
		return s;
	}
	static timeout(ms) {
		const s = new AbortSignal(KEY);
		setTimeout(() => s._abort(domerr('TimeoutError', 'signal timed out')), ms);
		return s;
	}
	static any(signals) {
		const s = new AbortSignal(KEY);
		for (const x of signals) {
			if (x.aborted) {
				s._abort(x.reason);
				break;
			}
			x.addEventListener('abort', () => s._abort(x.reason));
		}
		return s;
	}
}
handlerprops(AbortSignal.prototype, ['abort']);

class AbortController {
	constructor() {
		hidden(this, {_signal: new AbortSignal(KEY)});
	}
	get signal() { return this._signal; }
	abort(reason) { this._signal._abort(reason); }
}

// ---- XMLHttpRequest ----

class XMLHttpRequestEventTarget extends EventTarget {}
handlerprops(XMLHttpRequestEventTarget.prototype, ['abort', 'error', 'load', 'loadend', 'loadstart', 'progress', 'timeout']);

class XMLHttpRequestUpload extends XMLHttpRequestEventTarget {}

class XMLHttpRequest extends XMLHttpRequestEventTarget {
	constructor() {
		super();
		hidden(this, {_state: 0, _method: 'GET', _url: '', _async: true, _headers: new Headers(), _status: 0,
			_statusText: '', _rheaders: '', _text: '', _bin: null, _url2: '', _id: 0, responseType: '', timeout: 0,
			withCredentials: false, _upload: new XMLHttpRequestUpload(), _sent: false, _timer: 0});
	}
	get readyState() { return this._state; }
	get status() { return this._status; }
	get statusText() { return this._statusText; }
	get responseURL() { return this._url2; }
	get responseText() {
		if (this.responseType !== '' && this.responseType !== 'text')
			throw domerr('InvalidStateError', "The value is only accessible if the object's 'responseType' is '' or 'text'.");
		return this._text;
	}
	get responseXML() { return null; }
	get response() {
		if (this._state !== 4 && this.responseType !== '' && this.responseType !== 'text')
			return null;
		switch (this.responseType) {
		case 'json':
			try { return JSON.parse(this._text); } catch (x) { return null; }
		case 'arraybuffer':
			return new Uint8Array(this._bin ? this._bin.bytes() : utf8(this._text)).buffer;
		case 'blob':
			return new Blob([new Uint8Array(this._bin ? this._bin.bytes() : utf8(this._text))]);
		case 'document':
			return null;
		default:
			return this._text;
		}
	}
	get upload() { return this._upload; }
	_setstate(s) {
		this._state = s;
		fire(this, 'readystatechange', {});
	}
	open(method, url, async = true) {
		const u = resolve(url);
		if (u === null)
			throw domerr('SyntaxError', "Failed to execute 'open' on 'XMLHttpRequest': Invalid URL");
		this._method = str(method).toUpperCase();
		this._url = u;
		this._async = async !== false;
		this._headers = new Headers();
		this._status = 0;
		this._text = '';
		this._sent = false;
		this._setstate(1);
	}
	setRequestHeader(k, v) {
		if (this._state !== 1 || this._sent)
			throw domerr('InvalidStateError', "Failed to execute 'setRequestHeader' on 'XMLHttpRequest': The object's state must be OPENED.");
		this._headers.append(k, v);
	}
	getResponseHeader(k) {
		if (this._state < 2)
			return null;
		return parseheaders(this._rheaders).get(k);
	}
	getAllResponseHeaders() {
		if (this._state < 2)
			return '';
		let s = '';
		for (const [k, v] of parseheaders(this._rheaders))
			s += k + ': ' + v + '\r\n';
		return s;
	}
	overrideMimeType() {}
	send(body = null) {
		if (this._state !== 1 || this._sent)
			throw domerr('InvalidStateError', "Failed to execute 'send' on 'XMLHttpRequest': The object's state must be OPENED.");
		this._sent = true;
		const b = this._method === 'GET' || this._method === 'HEAD' ? null : bodyof(body, this._headers);
		if (!this._async) {
			const r = N.fetchsync(this._url);
			if (r[0] === 0) {
				this._state = 4;
				throw domerr('NetworkError', "Failed to execute 'send' on 'XMLHttpRequest': Failed to load '" + this._url + "'.");
			}
			this._status = r[0];
			this._statusText = r[0] === 200 ? 'OK' : '';
			this._rheaders = 'Content-Type: ' + r[1];
			this._text = r[2];
			this._url2 = r[3];
			this._setstate(4);
			fire(this, 'load', {}, ProgressEvent);
			fire(this, 'loadend', {}, ProgressEvent);
			return;
		}
		fire(this, 'loadstart', {}, ProgressEvent);
		this._id = corsfetch(this._method, this._url, this._headers, b, this.withCredentials ? 'include' : 'same-origin', 'cors', (status, st, url, header, text, err) => {
			if (this._timer)
				clearTimeout(this._timer);
			if (err !== undefined || status === 0) {
				if (err !== undefined && /^blocked by CORS/.test(err))
					console.error(err);
				this._state = 4;
				this._setstate(4);
				fire(this, 'error', {}, ProgressEvent);
				fire(this, 'loadend', {}, ProgressEvent);
				return;
			}
			this._status = status;
			this._statusText = st;
			this._rheaders = header;
			this._url2 = url;
			this._setstate(2);
			this._bin = text instanceof Bin ? text : null;
			this._text = text === undefined ? '' : bodytext(text);
			this._setstate(3);
			this._setstate(4);
			const n = this._text.length;
			fire(this, 'progress', {lengthComputable: true, loaded: n, total: n}, ProgressEvent);
			fire(this, 'load', {lengthComputable: true, loaded: n, total: n}, ProgressEvent);
			fire(this, 'loadend', {lengthComputable: true, loaded: n, total: n}, ProgressEvent);
		});
		if (this.timeout > 0)
			this._timer = setTimeout(() => {
				if (FETCHES.delete(this._id)) {
					this._setstate(4);
					fire(this, 'timeout', {}, ProgressEvent);
					fire(this, 'loadend', {}, ProgressEvent);
				}
			}, this.timeout);
	}
	abort() {
		if (FETCHES.delete(this._id)) {
			this._setstate(4);
			fire(this, 'abort', {}, ProgressEvent);
			fire(this, 'loadend', {}, ProgressEvent);
		}
		this._state = 0;
	}
}
handlerprops(XMLHttpRequest.prototype, ['readystatechange']);
for (const [k, v] of [['UNSENT', 0], ['OPENED', 1], ['HEADERS_RECEIVED', 2], ['LOADING', 3], ['DONE', 4]]) {
	defineProperty(XMLHttpRequest, k, {value: v, enumerable: true});
	defineProperty(XMLHttpRequest.prototype, k, {value: v, enumerable: true});
}

function sendBeacon(url, data) {
	const u = resolve(url);
	if (u === null)
		return false;
	startfetch('POST', u, 'mode no-cors\ncredentials include\n', bodyof(data, null), () => {});
	return true;
}

// ---- observers of layout ----

const INTERSECTIONS = [];	// {observer, el, last}
const RESIZES = [];		// {observer, el, last}
let observepending = false;

function scheduleobserve() {
	if (!observepending) {
		observepending = true;
		settimer(() => { observepending = false; observe(); }, 16, [], false);
	}
}

function observe() {
	if (INTERSECTIONS.length === 0 && RESIZES.length === 0)
		return;
	const [vw, vh, sx, sy] = N.viewport();
	const byobs = new Map();
	for (const e of INTERSECTIONS) {
		const [shown, x, y, w, h] = seenbox(idof(e.el));
		const rect = shown ? new DOMRectReadOnly(x - sx, y - sy, w, h) : new DOMRectReadOnly();
		const m = e.observer._margin;
		const vis = shown && rect.bottom >= -m && rect.top <= vh + m && rect.right >= -m && rect.left <= vw + m;
		let ratio = 0;
		if (vis) {
			const iw = Math.max(0, Math.min(rect.right, vw) - Math.max(rect.left, 0));
			const ih = Math.max(0, Math.min(rect.bottom, vh) - Math.max(rect.top, 0));
			ratio = w * h > 0 ? Math.min(1, iw * ih / (w * h)) : 1;
		}
		if (e.last === vis && e.lastratio === ratio)
			continue;
		e.last = vis;
		e.lastratio = ratio;
		const ir = vis ? new DOMRectReadOnly(Math.max(rect.left, 0), Math.max(rect.top, 0),
			Math.max(0, Math.min(rect.right, vw) - Math.max(rect.left, 0)), Math.max(0, Math.min(rect.bottom, vh) - Math.max(rect.top, 0))) : new DOMRectReadOnly();
		const entry = {target: e.el, isIntersecting: vis, intersectionRatio: ratio, boundingClientRect: rect,
			intersectionRect: ir, rootBounds: new DOMRectReadOnly(0, 0, vw, vh), time: N.now(), isVisible: vis};
		let l = byobs.get(e.observer);
		if (!l)
			byobs.set(e.observer, l = []);
		l.push(entry);
	}
	for (const e of RESIZES) {
		const [shown, , , w, h] = N.box(idof(e.el));
		const key = shown + ',' + w + ',' + h;
		if (e.last === key)
			continue;
		e.last = key;
		const sz = [{inlineSize: w, blockSize: h}];
		const entry = {target: e.el, contentRect: new DOMRectReadOnly(0, 0, w, h), borderBoxSize: sz, contentBoxSize: sz,
			devicePixelContentBoxSize: sz};
		let l = byobs.get(e.observer);
		if (!l)
			byobs.set(e.observer, l = []);
		l.push(entry);
	}
	for (const [o, entries] of byobs)
		try { o._callback.call(o, entries, o); } catch (x) { report(x); }
}

class IntersectionObserver {
	constructor(callback, opts = {}) {
		if (typeof callback !== 'function')
			throw new TypeError("Failed to construct 'IntersectionObserver': The callback provided as parameter 1 is not a function.");
		const m = parseInt(opts.rootMargin || '0', 10) || 0;
		hidden(this, {_callback: callback, _margin: m, root: opts.root || null, rootMargin: opts.rootMargin || '0px 0px 0px 0px',
			thresholds: [].concat(opts.threshold === undefined ? 0 : opts.threshold)});
	}
	observe(el) {
		nodeid(el);
		if (!INTERSECTIONS.some((e) => e.observer === this && e.el === el))
			INTERSECTIONS.push({observer: this, el, last: undefined, lastratio: undefined});
		scheduleobserve();
	}
	unobserve(el) {
		const k = INTERSECTIONS.findIndex((e) => e.observer === this && e.el === el);
		if (k >= 0)
			INTERSECTIONS.splice(k, 1);
	}
	disconnect() {
		for (let k = INTERSECTIONS.length - 1; k >= 0; k--)
			if (INTERSECTIONS[k].observer === this)
				INTERSECTIONS.splice(k, 1);
	}
	takeRecords() { return []; }
}

class ResizeObserver {
	constructor(callback) {
		if (typeof callback !== 'function')
			throw new TypeError("Failed to construct 'ResizeObserver': The callback provided as parameter 1 is not a function.");
		hidden(this, {_callback: callback});
	}
	observe(el) {
		nodeid(el);
		if (!RESIZES.some((e) => e.observer === this && e.el === el))
			RESIZES.push({observer: this, el, last: undefined});
		scheduleobserve();
	}
	unobserve(el) {
		const k = RESIZES.findIndex((e) => e.observer === this && e.el === el);
		if (k >= 0)
			RESIZES.splice(k, 1);
	}
	disconnect() {
		for (let k = RESIZES.length - 1; k >= 0; k--)
			if (RESIZES[k].observer === this)
				RESIZES.splice(k, 1);
	}
}

// ---- performance ----

const PERFENTRIES = [];
const timeorigin = Date.now() - N.now();

class PerformanceEntry {
	constructor(key, f) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		Object.assign(this, f);
	}
	toJSON() { return Object.assign({}, this); }
}

const PERFOBSERVERS = [];

function perfentry(f) {
	const e = new PerformanceEntry(KEY, f);
	PERFENTRIES.push(e);
	for (const o of PERFOBSERVERS)
		if (o.types.includes(e.entryType))
			queueMicrotask(() => {
				const list = {getEntries: () => [e], getEntriesByType: (t) => t === e.entryType ? [e] : [], getEntriesByName: (n) => n === e.name ? [e] : []};
				try { o.observer._callback.call(o.observer, list, o.observer); } catch (x) { report(x); }
			});
	return e;
}

let navtiming = null;

const performance = Object.assign(Object.create(EventTarget.prototype), {
	now: () => N.now(),
	get timeOrigin() { return timeorigin; },
	timing: null,
	navigation: {type: 0, redirectCount: 0, TYPE_NAVIGATE: 0, TYPE_RELOAD: 1, TYPE_BACK_FORWARD: 2},
	getEntries: () => PERFENTRIES.slice(),
	getEntriesByType: (t) => t === 'navigation' ? [navtiming] : PERFENTRIES.filter((e) => e.entryType === t),
	getEntriesByName: (n, t) => PERFENTRIES.filter((e) => e.name === n && (t === undefined || e.entryType === t)),
	mark(name, opts = {}) {
		return perfentry({name: str(name), entryType: 'mark', startTime: opts.startTime !== undefined ? opts.startTime : N.now(),
			duration: 0, detail: opts.detail === undefined ? null : opts.detail});
	},
	measure(name, start, end) {
		const at = (m) => {
			if (m === undefined)
				return undefined;
			if (typeof m === 'number')
				return m;
			const e = PERFENTRIES.filter((x) => x.name === m).pop();
			// the names of PerformanceTiming's attributes are marks too
			const pt = performance.timing;
			if (!e && pt && typeof pt[m] === 'number' && m !== 'toJSON') {
				if (pt[m] === 0)
					throw domerr('InvalidAccessError', "'" + m + "' is empty: either the event hasn't happened yet, or it would provide cross-origin timing information.");
				return pt[m] - pt.navigationStart;
			}
			if (!e)
				throw domerr('SyntaxError', "The mark '" + m + "' does not exist.");
			return e.startTime;
		};
		let s = 0, t = N.now();
		if (start && typeof start === 'object') {
			s = at(start.start) ?? 0;
			t = at(start.end) ?? (start.duration !== undefined ? s + start.duration : t);
		} else {
			s = at(start) ?? 0;
			t = at(end) ?? t;
		}
		return perfentry({name: str(name), entryType: 'measure', startTime: s, duration: t - s, detail: null});
	},
	clearMarks(name) { remove(PERFENTRIES, (e) => e.entryType === 'mark' && (name === undefined || e.name === name)); },
	clearMeasures(name) { remove(PERFENTRIES, (e) => e.entryType === 'measure' && (name === undefined || e.name === name)); },
	clearResourceTimings() {},
	setResourceTimingBufferSize() {},
	toJSON() { return {timeOrigin: timeorigin}; },
	eventCounts: new Map(),
});

function remove(a, f) {
	for (let k = a.length - 1; k >= 0; k--)
		if (f(a[k]))
			a.splice(k, 1);
}

function navigationtiming() {
	const t = N.now();
	const f = {name: pageurl, entryType: 'navigation', startTime: 0, duration: t, initiatorType: 'navigation',
		nextHopProtocol: 'http/1.1', workerStart: 0, redirectStart: 0, redirectEnd: 0, fetchStart: 0,
		domainLookupStart: 0, domainLookupEnd: 0, connectStart: 0, connectEnd: 0, secureConnectionStart: 0,
		requestStart: 0, responseStart: 0, responseEnd: 0, transferSize: 0, encodedBodySize: 0, decodedBodySize: 0,
		serverTiming: [], unloadEventStart: 0, unloadEventEnd: 0, domInteractive: t, domContentLoadedEventStart: t,
		domContentLoadedEventEnd: t, domComplete: t, loadEventStart: t, loadEventEnd: t, type: 'navigate',
		redirectCount: 0, activationStart: 0, deliveryType: '', renderBlockingStatus: 'non-blocking'};
	navtiming = new PerformanceEntry(KEY, f);
	const o = {};
	for (const k of ['navigationStart', 'unloadEventStart', 'unloadEventEnd', 'redirectStart', 'redirectEnd', 'fetchStart',
		'domainLookupStart', 'domainLookupEnd', 'connectStart', 'connectEnd', 'secureConnectionStart', 'requestStart',
		'responseStart', 'responseEnd', 'domLoading', 'domInteractive', 'domContentLoadedEventStart',
		'domContentLoadedEventEnd', 'domComplete', 'loadEventStart', 'loadEventEnd'])
		o[k] = k.startsWith('unload') || k.startsWith('redirect') || k === 'secureConnectionStart' ? 0 :
			Math.round(timeorigin + (k.startsWith('dom') || k.startsWith('load') ? t : 0));
	o.toJSON = function () { return Object.assign({}, this); };
	performance.timing = o;
}

class PerformanceObserver {
	constructor(callback) {
		hidden(this, {_callback: callback});
	}
	observe(opts = {}) {
		const types = opts.entryTypes || (opts.type ? [opts.type] : []);
		PERFOBSERVERS.push({observer: this, types});
		if (opts.buffered)
			for (const t of types) {
				const es = t === 'navigation' && navtiming ? [navtiming] : PERFENTRIES.filter((e) => e.entryType === t);
				if (es.length)
					queueMicrotask(() => {
						try {
							this._callback.call(this, {getEntries: () => es, getEntriesByType: (x) => es.filter((e) => e.entryType === x),
								getEntriesByName: (n) => es.filter((e) => e.name === n)}, this);
						} catch (x) { report(x); }
					});
			}
	}
	disconnect() { remove(PERFOBSERVERS, (o) => o.observer === this); }
	takeRecords() { return []; }
	static get supportedEntryTypes() { return ['mark', 'measure', 'navigation']; }
}

// ---- console ----

function inspect(v, depth = 0, seen = new Set()) {
	switch (typeof v) {
	case 'string':
		return depth ? JSON.stringify(v) : v;
	case 'undefined':
		return 'undefined';
	case 'function':
		return '[Function: ' + (v.name || 'anonymous') + ']';
	case 'symbol':
		return v.toString();
	case 'bigint':
		return v + 'n';
	case 'object':
		if (v === null)
			return 'null';
		if (seen.has(v))
			return '[Circular]';
		if (v instanceof Error)
			return depth ? '[' + v.name + ': ' + v.message + ']' : (v.stack || v.name + ': ' + v.message);
		if (isnode(v))
			return v.nodeType === 1 ? '<' + v.localName + (v.id ? '#' + v.id : '') + '>' : v.nodeName;
		if (depth > 2)
			return Array.isArray(v) ? '[Array]' : '[Object]';
		seen.add(v);
		try {
			if (Array.isArray(v))
				return '[' + v.slice(0, 50).map((x) => inspect(x, depth + 1, seen)).join(', ') + (v.length > 50 ? ', ...' : '') + ']';
			const ks = Object.keys(v).slice(0, 30);
			const name = v.constructor && v.constructor.name !== 'Object' ? v.constructor.name + ' ' : '';
			return name + '{' + ks.map((k) => k + ': ' + inspect(v[k], depth + 1, seen)).join(', ') + '}';
		} catch (x) {
			return '[object]';
		} finally {
			seen.delete(v);
		}
	default:
		return String(v);
	}
}

function format(args) {
	if (args.length === 0)
		return '';
	let out = '';
	let k = 0;
	if (typeof args[0] === 'string' && args[0].indexOf('%') >= 0) {
		out = args[0].replace(/%[sdifoOcj%]/g, (m) => {
			if (m === '%%')
				return '%';
			if (k + 1 >= args.length)
				return m;
			const a = args[++k];
			switch (m) {
			case '%s': return typeof a === 'string' ? a : inspect(a, 1);
			case '%d': case '%i': return String(parseInt(a, 10));
			case '%f': return String(parseFloat(a));
			case '%c': return '';
			default: return inspect(a, 1);
			}
		});
		k++;
	} else {
		out = inspect(args[0]);
		k = 1;
	}
	for (; k < args.length; k++)
		out += ' ' + inspect(args[k]);
	return out;
}

const counts = new Map(), timers = new Map();
let indent = '';

function logger(level) {
	return function (...args) {
		N.log(indent + (level ? level + ': ' : '') + format(args));
	};
}

const console = {
	log: logger(''), info: logger(''), debug: logger(''), warn: logger('warning'), error: logger('error'),
	trace: logger('trace'), dir: (v) => N.log(indent + inspect(v)), dirxml: logger(''),
	table: (v) => N.log(indent + inspect(v)),
	group(...a) { if (a.length) N.log(indent + format(a)); indent += '  '; },
	groupCollapsed(...a) { this.group(...a); },
	groupEnd() { indent = indent.slice(2); },
	time(l = 'default') { timers.set(l, N.now()); },
	timeEnd(l = 'default') { const t = timers.get(l); if (t !== undefined) { N.log(indent + l + ': ' + (N.now() - t) + ' ms'); timers.delete(l); } },
	timeLog(l = 'default') { const t = timers.get(l); if (t !== undefined) N.log(indent + l + ': ' + (N.now() - t) + ' ms'); },
	count(l = 'default') { const n = (counts.get(l) || 0) + 1; counts.set(l, n); N.log(indent + l + ': ' + n); },
	countReset(l = 'default') { counts.delete(l); },
	assert(c, ...a) { if (!c) N.log(indent + 'Assertion failed' + (a.length ? ': ' + format(a) : '')); },
	clear() {},
	profile() {}, profileEnd() {}, timeStamp() {},
};

// what script threw and nothing caught: the window's error event, then the console
let reporting = false;

function report(x) {
	if (reporting) {
		N.log('error: ' + inspect(x));
		return;
	}
	reporting = true;
	try {
		const message = x instanceof Error ? (INWORKER ? 'Uncaught ' : '') + x.name + ': ' + x.message : 'Uncaught ' + inspect(x, 1);
		const ev = trusted(new ErrorEvent('error', {cancelable: true, message, error: x, filename: pageurl}));
		const said = !dispatch(G, ev);
		if (INWORKER && !said)
			N.worker('post', 0, 'e' + JSON.stringify({message, filename: pageurl}));
		if (!said)
			N.log('Uncaught ' + (x instanceof Error ? (x.stack && x.stack.indexOf(x.message) >= 0 ? x.stack : x.name + ': ' + x.message) : inspect(x, 1)));
	} catch (y) {
		N.log('error: ' + inspect(x));
	} finally {
		reporting = false;
	}
}

// ---- the rest of the window ----

const crypto = {
	getRandomValues(a) {
		if (!ArrayBuffer.isView(a) || a instanceof Float32Array || a instanceof Float64Array || a instanceof DataView)
			throw domerr('TypeMismatchError', "Failed to execute 'getRandomValues' on 'Crypto': The provided ArrayBufferView is of type '" + (a && a.constructor && a.constructor.name) + "', which is not an integer array type.");
		if (a.byteLength > 65536)
			throw domerr('QuotaExceededError', "Failed to execute 'getRandomValues' on 'Crypto': The ArrayBufferView's byte length (" + a.byteLength + ') exceeds the number of bytes of entropy available via this API (65536).');
		const b = N.random(a.byteLength);
		new Uint8Array(a.buffer, a.byteOffset, a.byteLength).set(b);
		return a;
	},
	randomUUID() {
		const b = N.random(16);
		b[6] = b[6] & 0x0f | 0x40;
		b[8] = b[8] & 0x3f | 0x80;
		const h = b.map((x) => (x < 16 ? '0' : '') + x.toString(16)).join('');
		return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
	},
	subtle: new Proxy({}, {get: (t, k) => typeof k === 'string' ? () => Promise.reject(domerr('NotSupportedError', 'Web Crypto is not supported')) : undefined}),
};

const UA = 'Mozilla/5.0 (InferNode; Inferno) Charon/1.0';

const navigator = {
	userAgent: UA, appVersion: UA.slice(8), appName: 'Netscape', appCodeName: 'Mozilla', product: 'Gecko',
	productSub: '20030107', vendor: '', vendorSub: '', platform: 'Inferno', language: 'en-US', languages: ['en-US', 'en'],
	onLine: true, cookieEnabled: true, doNotTrack: '1', hardwareConcurrency: 1, maxTouchPoints: 0, deviceMemory: 1,
	webdriver: false, pdfViewerEnabled: false, globalPrivacyControl: true,
	plugins: Object.assign([], {item: () => null, namedItem: () => null, refresh() {}}),
	mimeTypes: Object.assign([], {item: () => null, namedItem: () => null}),
	connection: {effectiveType: '4g', downlink: 10, rtt: 50, saveData: false, type: 'unknown', addEventListener() {}, removeEventListener() {}},
	sendBeacon,
	javaEnabled: () => false,
	vibrate: () => false,
	share: () => Promise.reject(domerr('NotAllowedError', 'sharing is not supported')),
	canShare: () => false,
	registerProtocolHandler() {},
	getGamepads: () => [],
	clipboard: {writeText: () => Promise.reject(domerr('NotAllowedError', 'no clipboard')), readText: () => Promise.reject(domerr('NotAllowedError', 'no clipboard'))},
	permissions: {query: (d) => Promise.resolve({state: 'denied', name: d && d.name, onchange: null, addEventListener() {}})},
	storage: {estimate: () => Promise.resolve({quota: 0, usage: 0}), persist: () => Promise.resolve(false), persisted: () => Promise.resolve(false)},
	mediaDevices: undefined,
	geolocation: undefined,
	serviceWorker: undefined,
	scheduling: {isInputPending: () => false},
	locks: undefined,
};

const screen = {width: 1280, height: 800, availWidth: 1280, availHeight: 800, availLeft: 0, availTop: 0,
	colorDepth: 24, pixelDepth: 24, orientation: {type: 'landscape-primary', angle: 0, addEventListener() {}, removeEventListener() {}},
	isExtended: false};

class MediaQueryList extends EventTarget {
	constructor(key, q) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_q: q, onchange: null});
	}
	get media() { return this._q; }
	get matches() { return N.media(this._q); }
	addListener(f) { this.addEventListener('change', f); }
	removeListener(f) { this.removeEventListener('change', f); }
}

function matchMedia(q) {
	return new MediaQueryList(KEY, str(q));
}

// worker.js
// (among this page's own scripts: other pages and workers are not told)
const CHANNELS = new Set();
class BroadcastChannel extends EventTarget {
	constructor(name) {
		super();
		hidden(this, {_name: str(name)});
		CHANNELS.add(this);
	}
	get name() { return this._name; }
	postMessage(data) {
		if (!CHANNELS.has(this))
			throw domerr('InvalidStateError', "Failed to execute 'postMessage' on 'BroadcastChannel': Channel is closed");
		for (const c of CHANNELS)
			if (c !== this && c._name === this._name) {
				const v = structuredClone(data);
				queuetask(() => { if (CHANNELS.has(c)) fire(c, 'message', {data: v, origin: pageorigin()}, MessageEvent); });
			}
	}
	close() { CHANNELS.delete(this); }
}
handlerprops(BroadcastChannel.prototype, ['message', 'messageerror']);

function postMessage(data, target, l) {
	l = transfers(target !== null && typeof target === 'object' ? target : l);
	const v = structuredClone(data, {transfer: l});
	const o = origin(parseurl(pageurl));
	queuetask(() => fire(G, 'message', {data: v, origin: o, source: G, ports: l.filter((x) => x instanceof MessagePort)}, MessageEvent));
}

// (opts.transfer: an array already looked over by transfers)
function structuredClone(v, opts, seen = new Map()) {
	if (typeof v !== 'object' || v === null) {
		if (typeof v === 'function' || typeof v === 'symbol')
			throw domerr('DataCloneError', String(v) + ' could not be cloned.');
		return v;
	}
	if (seen.has(v))
		return seen.get(v);
	let r;
	if (Array.isArray(v)) {
		r = [];
		seen.set(v, r);
		for (let k = 0; k < v.length; k++)
			r[k] = structuredClone(v[k], opts, seen);
		return r;
	}
	if (v instanceof Date)
		return new Date(v.getTime());
	if (v instanceof RegExp)
		return new RegExp(v.source, v.flags);
	if (v instanceof Map) {
		r = new Map();
		seen.set(v, r);
		for (const [a, b] of v)
			r.set(structuredClone(a, opts, seen), structuredClone(b, opts, seen));
		return r;
	}
	if (v instanceof Set) {
		r = new Set();
		seen.set(v, r);
		for (const a of v)
			r.add(structuredClone(a, opts, seen));
		return r;
	}
	const l = opts && opts.transfer || [];
	if (v instanceof ArrayBuffer)
		r = l.includes(v) ? detach.call(v) : v.slice(0);
	else if (ArrayBuffer.isView(v)) {
		const [at, n] = [v.byteOffset, v instanceof DataView ? v.byteLength : v.length];
		r = new VIEWS[v instanceof DataView ? 'DataView' : viewname.call(v)](structuredClone(v.buffer, opts, seen), at, n);
	} else
		r = cloneof(v, l);
	if (r !== undefined) {
		seen.set(v, r);
		return r;
	}
	if (v instanceof Error) {
		const e = new (G[v.name] || Error)(v.message);
		return e;
	}
	if (isnode(v))
		throw domerr('DataCloneError', 'a node could not be cloned.');
	r = {};
	seen.set(v, r);
	for (const k of Object.keys(v))
		r[k] = structuredClone(v[k], opts, seen);
	return r;
}

const SUPPORTS = new Map();	// what CSS.supports was asked, answered
const CSS = {
	highlights: HIGHLIGHTS,
	supports(prop, value) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'supports' on 'CSS': 1 argument required, but only 0 present.");
		let c = str(prop);
		if (arguments.length > 1) {	// a declaration: nothing of it may end it or begin another
			value = str(value);
			if (!/^(?:--.+|-?[a-z][-a-z0-9]*)$/i.test(c) || !evenparens(value) || /!\s*important\s*$/i.test(value) || !/\S/.test(value))
				return false;
			c = '(' + c + ':' + value + ')';
		}
		if (!SUPPORTS.has(c))
			SUPPORTS.set(c, N.computed(1, '\u0000supports ' + c) === '1');
		return SUPPORTS.get(c);
	},
	escape(s) {
		s = str(s);
		let r = '';
		for (let k = 0; k < s.length; k++) {
			const c = s.charCodeAt(k);
			if (c === 0)
				r += '�';
			else if (c >= 1 && c <= 0x1f || c === 0x7f || k === 0 && c >= 0x30 && c <= 0x39 || k === 1 && c >= 0x30 && c <= 0x39 && s[0] === '-')
				r += '\\' + c.toString(16) + ' ';
			else if (k === 0 && s.length === 1 && s === '-')
				r += '\\-';
			else if (c >= 0x80 || c === 0x2d || c === 0x5f || c >= 0x30 && c <= 0x39 || c >= 0x41 && c <= 0x5a || c >= 0x61 && c <= 0x7a)
				r += s[k];
			else
				r += '\\' + s[k];
		}
		return r;
	},
	registerProperty(d) {
		const n = str(d.name), syn = d.syntax === undefined ? '*' : str(d.syntax);
		if (!/^--./.test(n))
			throw domerr('SyntaxError', "Failed to execute 'registerProperty' on 'CSS': Custom property names must start with '--'.");
		if (REGISTERED.has(n))
			throw domerr('InvalidModificationError', "Failed to execute 'registerProperty' on 'CSS': The name provided has already been registered.");
		if (d.initialValue === undefined && syn !== '*')
			throw domerr('SyntaxError', "Failed to execute 'registerProperty' on 'CSS': An initial value must be provided if the syntax is not '*'");
		REGISTERED.set(n, '@property ' + n + ' { syntax: ' + JSON.stringify(syn) + '; inherits: ' + !!d.inherits + ';' +
			(d.initialValue === undefined ? '' : ' initial-value: ' + str(d.initialValue) + ';') + ' }');
		pushadopted(1);
	},
};

for (const u of ['number', 'percent', 'cap', 'ch', 'em', 'ex', 'ic', 'lh', 'rcap', 'rch', 'rem', 'rex', 'ric', 'rlh', 'vw', 'svw', 'lvw', 'dvw',
	'vh', 'svh', 'lvh', 'dvh', 'vi', 'svi', 'lvi', 'dvi', 'vb', 'svb', 'lvb', 'dvb', 'vmin', 'svmin', 'lvmin', 'dvmin', 'vmax', 'svmax', 'lvmax', 'dvmax',
	'cqw', 'cqh', 'cqi', 'cqb', 'cqmin', 'cqmax', 'cm', 'mm', 'Q', 'in', 'pt', 'pc', 'px', 'deg', 'grad', 'rad', 'turn', 's', 'ms',
	'Hz', 'kHz', 'dpi', 'dpcm', 'dppx', 'fr'])
	CSS[u] = (v) => new CSSUnitValue(v, u);

const trustedTypes = {
	createPolicy(name, rules = {}) {
		return {
			name,
			createHTML: (s, ...a) => rules.createHTML ? rules.createHTML(s, ...a) : s,
			createScript: (s, ...a) => rules.createScript ? rules.createScript(s, ...a) : s,
			createScriptURL: (s, ...a) => rules.createScriptURL ? rules.createScriptURL(s, ...a) : s,
		};
	},
	isHTML: () => false, isScript: () => false, isScriptURL: () => false,
	emptyHTML: '', emptyScript: '', defaultPolicy: null,
	getAttributeType: () => null, getPropertyType: () => null,
};

function Image(width, height) {
	const img = document.createElement('img');
	if (width !== undefined)
		img.setAttribute('width', str(width));
	if (height !== undefined)
		img.setAttribute('height', str(height));
	return img;
}
Image.prototype = HTMLImageElement.prototype;

function Option(text = '', value, defaultSelected = false, selected = false) {
	const o = document.createElement('option');
	if (text !== '')
		o.textContent = text;
	if (value !== undefined)
		o.setAttribute('value', str(value));
	if (defaultSelected || selected)
		o.setAttribute('selected', '');
	return o;
}
Option.prototype = HTMLOptionElement.prototype;

function Audio(src) {
	const a = document.createElement('audio');
	if (src !== undefined)
		a.setAttribute('src', str(src));
	return a;
}
Audio.prototype = G.HTMLAudioElement.prototype;

class DOMParser {
	parseFromString(s, type) {
		type = str(type);
		if (![HTMLTYPE, 'text/xml', XMLTYPE, XHTMLTYPE, 'image/svg+xml'].includes(type))
			throw new TypeError("Failed to execute 'parseFromString' on 'DOMParser': The provided value '" + type + "' is not a valid enum value of type SupportedType.");
		const [i, quirks] = N.parsedoc(str(s), type !== HTMLTYPE);
		const d = newdoc(type === HTMLTYPE ? HTMLDocument : XMLDocument, type, i);
		hidden(d, {_url: document.URL, _quirks: quirks});
		return d;
	}
}

class XMLSerializer {
	serializeToString(n) {
		return N.markup(idof(n), true);
	}
}

class Window extends EventTarget {}
handlerprops(Window.prototype, EVENTNAMES.concat(WINDOWEVENTS));

// the root element, or the body as the viewport's (quirks: scrollTop
// on <body>): the window's scroll, not a box's
function isviewportel(i) {
	// the root, or in quirks mode the body in its place
	return N.quirks ? N.name(i) === 'body' && N.parent(i) === rootel() : i === rootel();
}
function scrollnum(v) {
	v = +v;
	return isFinite(v) ? Math.trunc(v) : 0;
}
// how far to scroll for [pos, pos + size) to be where how says in the
// view [at, at + room) (CSSOM View's scrollIntoView)
function alignby(how, pos, size, at, room) {
	const start = pos - at, end = pos + size - (at + room);
	if (how === 'nearest') {
		if (start >= 0 && end <= 0 || start <= 0 && end >= 0)
			return 0;
		return (start < 0) === (size <= room) ? start : end;
	}
	return how === 'end' ? end : how === 'center' ? Math.round((start + end) / 2) : start;
}

// element i scrolled into view: through each scroll container it is in,
// then the window
function scrollinto(i, o, needed) {
	let block = 'start', inline = 'nearest';
	if (o !== null && typeof o === 'object') {
		block = o.block === undefined ? 'start' : str(o.block);
		inline = o.inline === undefined ? 'nearest' : str(o.inline);
	} else if (o === false)
		block = 'end';
	if (!N.box(i)[0])
		return;
	// block and inline are the element's own directions
	const vert = /^vertical|^sideways/.test(N.computed(i, 'writing-mode')), rl = /-rl$/.test(N.computed(i, 'writing-mode')), rtl = N.computed(i, 'direction') === 'rtl';
	const flip = (h, f) => f && h === 'start' ? 'end' : f && h === 'end' ? 'start' : h;
	const hx = vert ? flip(block, rl) : flip(inline, rtl), hy = vert ? flip(inline, rtl) : block;
	// its scroll-margin, and each scroller's scroll-padding (Scroll Snap 1 §4.2, §5.1)
	const px = (n, p, room) => {
		const v = N.computed(n, p);
		return v === 'auto' ? 0 : v.endsWith('%') ? parseFloat(v) * room / 100 : parseFloat(v) || 0;
	};
	const four = (n, p, w, h) => [px(n, p + '-top', h), px(n, p + '-right', w), px(n, p + '-bottom', h), px(n, p + '-left', w)];
	const mar = four(i, 'scroll-margin', 0, 0);
	const by = (n, x, y, w, h) => {
		let [, bx, byy, bw, bh] = seenbox(i);
		const pad = four(n, 'scroll-padding', w, h);
		bx -= mar[3];
		byy -= mar[0];
		bw += mar[1] + mar[3];
		bh += mar[0] + mar[2];
		x += pad[3];
		y += pad[0];
		w -= pad[1] + pad[3];
		h -= pad[0] + pad[2];
		if (needed && bx >= x && bx + bw <= x + w && byy >= y && byy + bh <= y + h)
			return [0, 0];
		return [alignby(hx, bx, bw, x, w), alignby(hy, byy, bh, y, h)];
	};
	let fixed = N.computed(i, 'position') === 'fixed', holder = i;
	// up the tree as it is shown: a slot may be what scrolls
	const up = (n) => {
		const s = assignedslotof(n), q = N.parent(n), h = q && W[q] && W[q]._host;
		return s ? idof(s) : h ? idof(h) : q;
	};
	for (let p = up(i); p > 1 && !isviewportel(p); p = up(p)) {
		if (!fixed && N.computed(p, 'position') === 'fixed')
			fixed = true, holder = p;
		if (!/hidden|auto|scroll/.test(N.computed(p, 'overflow-x') + N.computed(p, 'overflow-y')))
			continue;
		const s = N.elscroll(p, 0, 0, false);
		if (s && (s[4] > s[2] || s[5] > s[3])) {
			const [shown, x, y] = N.box(p);
			if (shown) {
				let top = y + (parseFloat(N.computed(p, 'border-top-width')) || 0), ch = s[3];
				if (N.name(p) === 'fieldset') {	// what scrolls is below its legend
					const l = N.children(p, true).find((c) => N.name(c) === 'legend');
					const b = l && N.box(l), d = b && b[0] ? b[2] + b[4] - top : 0;
					if (d > 0) {
						top += d;
						ch = Math.max(0, ch - d);
					}
				}
				const [dx, dy] = by(p, x + (parseFloat(N.computed(p, 'border-left-width')) || 0), top, s[2], ch);
				N.elscroll(p, s[0] + dx, s[1] + dy, true, i);
			}
		}
	}
	// a fixed box moves with the page on the axes its anchor places it by
	const axes = fixed ? +N.computed(holder, '\u0000follows') : 3;
	if (!axes)
		return;
	const [vw, vh, sx, sy] = N.viewport();
	const [dx, dy] = by(rootel(), sx, sy, vw, vh);
	if (axes & 1 && dx !== 0 || axes & 2 && dy !== 0)
		N.scroll(axes & 1 ? sx + dx : sx, axes & 2 ? sy + dy : sy);
}

function elscrollto(el, a, b, by) {
	const i = idof(el);
	let x, y;
	if (isviewportel(i)) {
		const vp = N.viewport();
		x = vp[2]; y = vp[3];
	} else {
		const s = N.elscroll(i, 0, 0, false);
		if (!s)
			return;
		x = s[0]; y = s[1];
	}
	let dx, dy;
	if (a !== null && typeof a === 'object')
		[dx, dy] = [a.left, a.top];
	else
		[dx, dy] = [a, b];
	if (by) {
		if (dx !== undefined) x += scrollnum(dx);
		if (dy !== undefined) y += scrollnum(dy);
	} else {
		if (dx !== undefined) x = scrollnum(dx);
		if (dy !== undefined) y = scrollnum(dy);
	}
	if (isviewportel(i))
		N.scroll(x, y);
	else
		N.elscroll(i, x, y, true);
}

// The window's named properties (HTML's named properties object, on the
// global's prototype chain): an element by its id, or an embed, form,
// iframe, img or object by its name, for a name nothing else on the
// global has (a script's `toggler.classList`, WPT's invalidation tests)
const NAMEDTAGS = 'embed[name],form[name],iframe[name],img[name],object[name]';
function namedelement(k) {
	if (typeof k !== 'string' || k === '')
		return null;
	const e = document.getElementById(k);
	if (e !== null)
		return e;
	for (const x of document.querySelectorAll(NAMEDTAGS))
		if (x.getAttribute('name') === k)
			return x;
	return null;
}
function namedproperties(proto) {
	return new Proxy(proto, {
		has(o, k) { return Reflect.has(o, k) || namedelement(k) !== null; },
		get(o, k, r) {
			if (Reflect.has(o, k))
				return Reflect.get(o, k, r);
			const e = namedelement(k);
			return e === null ? undefined : e;
		},
	});
}

// ---- the global object ----

document = wrap(1);
const location = new Location(KEY);
const history = new History(KEY);
const localStorage = persistent('local'), sessionStorage = storage();
const customElements = new CustomElementRegistry();

Object.setPrototypeOf(G, namedproperties(Window.prototype));

globals({
	window: G, self: G, frames: G, parent: G, top: G,
	EventTarget, Event, UIEvent, MouseEvent, PointerEvent, WheelEvent, KeyboardEvent, FocusEvent, InputEvent,
	CompositionEvent, TouchEvent, CustomEvent, ErrorEvent, MessageEvent, PageTransitionEvent, PopStateEvent,
	HashChangeEvent, ProgressEvent, SubmitEvent, AnimationEvent, TransitionEvent, StorageEvent,
	PromiseRejectionEvent, BeforeUnloadEvent, SecurityPolicyViolationEvent, DOMException,
	Node, Element, HTMLElement, SVGElement, SVGGraphicsElement, SVGGeometryElement, SVGSVGElement, SVGLength, SVGAnimationElement, MathMLElement, CharacterData, Text,
	CDATASection, Comment, ProcessingInstruction, DocumentType, DocumentFragment, ShadowRoot, Document, HTMLDocument,
	XMLDocument, Attr, NamedNodeMap, NodeList, HTMLCollection, DOMTokenList, CSSStyleDeclaration, DOMRect,
	DOMRectReadOnly, MutationObserver, WebKitMutationObserver: MutationObserver, MutationRecord,
	IntersectionObserver, ResizeObserver, PerformanceObserver, PerformanceEntry, CustomElementRegistry,
	Range, StaticRange, Highlight, HighlightRegistry, Selection, TreeWalker, NodeIterator: TreeWalker, NodeFilter, Location, History, Storage, Window,
	FontFace, FontFaceSet, CSSStyleSheet, CSSRule, CSSStyleRule, CSSMediaRule, CSSCounterStyleRule, CSSPageRule, CSSMarginRule, StyleSheet: CSSStyleSheet,
	DOMPoint, DOMPointReadOnly, DOMMatrix, DOMMatrixReadOnly, WebKitCSSMatrix: DOMMatrix,
	URL, URLSearchParams, TextEncoder, TextDecoder, Blob, File, FileReader, FormData, Headers, Request,
	Response, ReadableStream, AbortController, AbortSignal, XMLHttpRequest, XMLHttpRequestEventTarget,
	XMLHttpRequestUpload, MediaQueryList, MessageChannel, MessagePort, BroadcastChannel, Worker, DOMParser,
	XMLSerializer, Image, Option, Audio, HTMLUnknownElement,
	document, location, history, navigator, screen, performance, console, crypto, localStorage,
	sessionStorage, customElements, CSS, trustedTypes, visualViewport: undefined,
	setTimeout: (f, ms, ...args) => settimer(f, ms, args, false),
	setInterval: (f, ms, ...args) => settimer(f, ms, args, true),
	clearTimeout: (id) => { TIMERS.delete(+id); },
	clearInterval: (id) => { TIMERS.delete(+id); },
	requestAnimationFrame, cancelAnimationFrame, requestIdleCallback,
	cancelIdleCallback: (id) => { TIMERS.delete(+id); },
	queueMicrotask(f) {
		if (typeof f !== 'function')
			throw new TypeError("Failed to execute 'queueMicrotask' on 'Window': The callback provided as parameter 1 is not a function.");
		Promise.resolve().then(() => { try { f(); } catch (x) { report(x); } });
	},
	structuredClone(v, opts) {
		const l = transfers(opts), r = structuredClone(v, {transfer: l});
		for (const x of l)
			if (x instanceof ArrayBuffer && !x.detached)
				detach.call(x);
		return r;
	},
	fetch, atob, btoa, matchMedia, postMessage,
	getComputedStyle: (el, pseudo) => computedstyle(nodeid(el), pseudo),
	getSelection: () => SELECTION,
	scrollTo(x, y) { if (typeof x === 'object' && x) { y = x.top; x = x.left; } N.scroll(+x || 0, +y || 0); },
	scroll(x, y) { G.scrollTo(x, y); },
	scrollBy(x, y) { if (typeof x === 'object' && x) { y = x.top; x = x.left; } const v = N.viewport(); N.scroll(v[2] + (+x || 0), v[3] + (+y || 0)); },
	alert(m) { N.log('alert: ' + str(m === undefined ? '' : m)); },
	confirm(m) { N.log('confirm: ' + str(m === undefined ? '' : m)); return false; },
	prompt(m) { N.log('prompt: ' + str(m === undefined ? '' : m)); return null; },
	print() {}, stop() {}, focus() {}, blur() {}, close() {},
	open() { return null; },
	moveTo() {}, moveBy() {}, resizeTo() {}, resizeBy() {},
	reportError: (x) => report(x),
	captureEvents() {}, releaseEvents() {},
	name: '', status: '', closed: false, opener: null, length: 0, frameElement: null,
	isSecureContext: true, crossOriginIsolated: false, originAgentCluster: false,
	external: {AddSearchProvider() {}, IsSearchProviderInstalled() {}},
	clientInformation: navigator, styleMedia: {type: 'screen', matchMedium: () => false},
	speechSynthesis: undefined, indexedDB: undefined, caches: undefined,
});
for (const [k, f] of [['innerWidth', () => N.viewport()[0]], ['innerHeight', () => N.viewport()[1]],
	['outerWidth', () => N.viewport()[0]], ['outerHeight', () => N.viewport()[1]],
	['scrollX', () => N.viewport()[2]], ['scrollY', () => N.viewport()[3]],
	['pageXOffset', () => N.viewport()[2]], ['pageYOffset', () => N.viewport()[3]],
	['screenX', () => 0], ['screenY', () => 0], ['screenLeft', () => 0], ['screenTop', () => 0],
	['devicePixelRatio', () => 1], ['event', () => currentEvent], ['origin', () => origin(parseurl(pageurl))]])
	defineProperty(G, k, {get: f, set(v) { defineProperty(G, k, {value: v, writable: true, configurable: true}); }, configurable: true});
defineProperty(G, 'location', {get: () => location, set: (v) => navigate(v, false), configurable: INWORKER});
defineProperty(G, 'document', {value: document, writable: false, configurable: INWORKER});

// ---- scripts ----

const STARTED = new Set();	// scripts run, or begun
const PARSERSCRIPT = new Set();	// scripts the parser put in
const ASYNCOFF = new Set();
let loading = true;

const JSTYPES = new Set(['application/ecmascript', 'application/javascript', 'application/x-ecmascript',
	'application/x-javascript', 'text/ecmascript', 'text/javascript', 'text/javascript1.0', 'text/javascript1.1',
	'text/javascript1.2', 'text/javascript1.3', 'text/javascript1.4', 'text/javascript1.5', 'text/jscript',
	'text/livescript', 'text/x-ecmascript', 'text/x-javascript']);

function scripttype(i) {
	const t = N.attr(i, 'type'), l = N.attr(i, 'language');
	if (t === null && (l === null || l === '') || t === '')
		return 'classic';
	if (t === null)
		return JSTYPES.has('text/' + l.toLowerCase()) ? 'classic' : null;
	const tt = t.trim().toLowerCase();
	if (JSTYPES.has(tt))
		return 'classic';
	if (tt === 'module')
		return 'module';
	return null;
}

function execute(i, type, src, url) {
	const prev = currentScript;
	currentScript = type === 'classic' ? wrap(i) : null;
	try {
		const [bad, v] = type === 'module' ? N.evalmodule(src, url, scriptsrc(i) === null) : N.eval(src, url);
		if (bad)
			report(v);
	} finally {
		currentScript = prev;
	}
}

// the document's scripts' sources, fetched at once and in parallel (as
// a browser's preload scanner does), by URL: [status, text, url] when come
// a classic script element's request: no-cors, with cookies
const SCRIPTFETCH = 'mode no-cors\ncredentials include\n';

const PREFETCH = new Map();

function prefetch(url) {
	if (PREFETCH.has(url))
		return;
	const ent = {done: false, r: null};
	PREFETCH.set(url, ent);
	startfetch('GET', url, SCRIPTFETCH, null, (status, st, u, header, body, err) => {
		ent.done = true;
		// (said: a script that did not come is why a page does nothing)
		if (err !== undefined)
			N.log('a script was not fetched: ' + url + ': ' + err);
		ent.r = err !== undefined ? [0, '', url] : [status, bodytext(body || ''), u];
		if (waitingfor === url) {
			waitingfor = null;
			queuetask(step);
		}
	});
}

let waitingfor = null;

// run one script of the document's, in order; false if it must wait for its source
// a script of HTML's, or an svg's (SVG 2 §15.2), whose source is its href
const scriptns = (i) => N.ns(i) === 0 || N.ns(i) === 1;
const scriptsrc = (i) => N.ns(i) === 0 ? N.attr(i, 'src') : N.attr(i, 'href') ?? N.attr(i, 'xlink:href');
function runscript(i) {
	if (STARTED.has(i))
		return true;
	const type = scripttype(i);
	if (!type || type === 'classic' && N.attr(i, 'nomodule') !== null) {
		STARTED.add(i);
		return true;
	}
	const src = scriptsrc(i);
	if (src === null) {
		STARTED.add(i);
		execute(i, type, N.textof(i), pageurl);
		return true;
	}
	const url = resolve(src.trim());
	if (url === null || src.trim() === '') {
		STARTED.add(i);
		queuetask(() => fire(wrap(i), 'error', {}));
		return true;
	}
	prefetch(url);
	const ent = PREFETCH.get(url);
	if (!ent.done) {
		waitingfor = url;
		return false;
	}
	STARTED.add(i);
	const r = ent.r;
	if (r[0] < 200 || r[0] >= 300) {
		fire(wrap(i), 'error', {});
		return true;
	}
	execute(i, type, r[1], r[2]);
	fire(wrap(i), 'load', {});
	return true;
}

// HTML's fragment parsing (innerHTML, outerHTML, insertAdjacentHTML)
// marks the scripts it makes already started: they never run, so
// body.innerHTML += ... does not run the page's scripts again
// (in a table's parts or a select, the markup parsed inside them, as
// the context element sets the insertion mode: a tbody's innerHTML of
// <tr>s, insert-after-colgroup)
const FRAGCTX = {table: ['table'], tbody: ['table', 'tbody'], thead: ['table', 'thead'], tfoot: ['table', 'tfoot'],
	tr: ['table', 'tbody', 'tr'], colgroup: ['table', 'colgroup'], select: ['select']};
function fragparse(s, ctx) {
	let nodes;
	const path = ctx ? FRAGCTX[ctx] : undefined;
	if (path) {
		let w = 0, l = N.parse(path.map((t) => '<' + t + '>').join('') + s);
		for (const t of path) {
			w = l.find((n) => N.kind(n) === ELEMENT && N.name(n) === t) || 0;
			if (!w)
				break;
			l = N.children(w, false);
		}
		nodes = w ? l : N.parse(s);
		if (w)
			for (const n of nodes)
				N.remove(n);
	} else
		nodes = N.parse(s);
	for (const n of nodes) {
		if (N.kind(n) !== ELEMENT)
			continue;
		if (N.name(n) === 'script')
			STARTED.add(n);
		for (const d of N.descendants(n, 'name', 'script'))
			STARTED.add(d);
	}
	return nodes;
}

// a script put into the document by script: an inline one runs now, one
// with a source when it has come
function scriptinserted(i) {
	if (loading || STARTED.has(i))
		return;
	const src = scriptsrc(i);
	if (src === null) {
		if (N.first(i) === 0)
			return;		// not started: one that gets text later runs then
		runscript(i);
		return;
	}
	STARTED.add(i);
	const type = scripttype(i);
	if (!type || type === 'classic' && N.attr(i, 'nomodule') !== null)
		return;
	const url = resolve(src.trim());
	if (url === null || src.trim() === '') {
		queuetask(() => fire(wrap(i), 'error', {}));
		return;
	}
	startfetch('GET', url, SCRIPTFETCH, null, (status, st, u, header, body, err) => {
		if (err !== undefined || status < 200 || status >= 300) {
			fire(wrap(i), 'error', {});
			return;
		}
		execute(i, type, bodytext(body || ''), u);
		fire(wrap(i), 'load', {});
	});
}

// a handler from an on... attribute, made when first wanted
function attrhandler(t, type) {
	let el = null;
	if (t === G) {
		if (WINDOWEVENTS.includes(type) || ['load', 'error', 'resize', 'scroll', 'focus', 'blur'].includes(type))
			el = document.body;
	} else if (isnode(t) && N.kind(idof(t)) === ELEMENT)
		el = t;
	if (!el)
		return undefined;
	const src = N.attr(idof(el), 'on' + lower(type));
	if (src === null)
		return undefined;
	const key = src;
	let cache = ATTRHANDLERS.get(t);
	if (!cache)
		ATTRHANDLERS.set(t, cache = new Map());
	const c = cache.get(type);
	if (c && c[0] === key)
		return c[1];
	const f = inlinehandler(el, 'on' + type, src);
	cache.set(type, [key, f]);
	return f;
}
const ATTRHANDLERS = new WeakMap();

// what clicking does when no handler prevents it, for a click from script
function defaultaction(i, submitter) {
	for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p)) {
		const name = N.name(p);
		if ((name === 'a' || name === 'area') && N.attr(p, 'href') !== null) {
			const href = N.attr(p, 'href').trim();
			if (href.startsWith('#') || /^javascript:/i.test(href) || N.attr(p, 'target') === null || N.attr(p, 'target') === '_self')
				navigate(href, false);
			return;
		}
		if ((name === 'button' || name === 'input') && N.attr(p, 'popovertarget') && N.attr(p, 'disabled') === null) {
			const t = document.getElementById(N.attr(p, 'popovertarget'));
			if (t && N.attr(idof(t), 'popover') !== null) {
				const act = (N.attr(p, 'popovertargetaction') || '').toLowerCase(), open = N.attr(idof(t), '\u0000popover-open') !== null;
				if (open && act !== 'show')
					t.hidePopover();
				else if (!open && act !== 'hide')
					t.showPopover({source: wrap(p)});
				return;
			}
		}
		if (name === 'button' || name === 'input' && /^(submit|image)$/i.test(N.attr(p, 'type') || (name === 'button' ? 'submit' : ''))) {
			const t = (N.attr(p, 'type') || 'submit').toLowerCase();
			if (t !== 'submit' && t !== 'image')
				return;
			const f = wrap(p).form;
			if (f && fire(f, 'submit', {bubbles: true, cancelable: true, submitter: wrap(p)}, SubmitEvent))
				submitform(idof(f), p);
			return;
		}
		if (name === 'input' && /^(checkbox|radio)$/i.test(N.attr(p, 'type') || '')) {
			const w = wrap(p);
			w.checked = N.attr(p, 'type').toLowerCase() === 'radio' ? true : !w.checked;
			fire(w, 'input', {bubbles: true}, InputEvent);
			fire(w, 'change', {bubbles: true});
			return;
		}
	}
}

function element(i) {
	while (i && N.kind(i) !== ELEMENT)
		i = N.parent(i);
	return i;
}

let pointerfocus = false;	// focus() called for a click
let bypointer = false;	// the pointer moved the focus last, no key since
const NORING = '\0noring';

function textentry(i) {
	const t = N.name(i);
	if (t === 'textarea' || N.attr(i, 'contenteditable') !== null)
		return true;
	if (t !== 'input')
		return false;
	const ty = (N.attr(i, 'type') || 'text').toLowerCase();
	return !['button', 'submit', 'reset', 'checkbox', 'radio', 'image', 'file', 'color', 'range', 'hidden'].includes(ty);
}

// whether focus() moves the focus to i (HTML §6.6.2): <div>s do not take
// it without a tabindex
function canfocus(i) {
	const nm = N.name(i);
	if (N.attr(i, 'tabindex') !== null || W[i] && W[i]._shadowroot || (N.attr(i, 'contenteditable') ?? 'false') !== 'false')
		return true;
	switch (nm) {
	case 'input': case 'select': case 'textarea': case 'button':
		return N.attr(i, 'disabled') === null;
	case 'a': case 'area':
		return N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null;
	case 'iframe': case 'object': case 'embed': case 'summary':
		return true;
	case 'audio': case 'video':
		return N.attr(i, 'controls') !== null;
	}
	return nm.includes('-');
}

function focusable(i) {
	for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
		if (['input', 'select', 'textarea', 'button', 'a'].includes(N.name(p)) || N.attr(p, 'tabindex') !== null)
			return p;
	return 0;
}

const KEYNAMES = {8: 'Backspace', 9: 'Tab', 10: 'Enter', 13: 'Enter', 27: 'Escape', 127: 'Delete', 0xf00e: 'ArrowUp',
	0x80: 'ArrowDown', 0xf011: 'ArrowLeft', 0xf012: 'ArrowRight', 0xf00d: 'Home', 0xf018: 'End', 0xf00f: 'PageUp',
	0xf013: 'PageDown'};

// the element the pointer was last over, and it with its ancestors,
// a shadow tree's host after its root
let over = 0;
function overchain(i) {
	const r = [];
	while (i) {
		if (N.kind(i) === ELEMENT)
			r.push(i);
		const p = N.parent(i);
		i = p || (W[i] && W[i]._host ? idof(W[i]._host) : 0);
	}
	return r;
}

function hostevent(kind, node, x, y, key) {
	if (kind === 'click' || kind === 'key')
		activated = N.now();
	switch (kind) {
	case 'move': {
		const i = element(node);
		const [, , sx, sy] = N.viewport();
		const init = {bubbles: true, cancelable: true, composed: true, view: G, clientX: x - sx, clientY: y - sy,
			pageX: x, pageY: y, screenX: x - sx, screenY: y - sy, x: x - sx, y: y - sy, button: 0, buttons: 0};
		const prev = over && connected(over) ? over : 0;
		over = i;
		if (i !== prev) {
			const from = overchain(prev), to = overchain(i);
			const still = Object.assign({}, init, {bubbles: false, cancelable: false});
			if (prev) {
				init.relatedTarget = still.relatedTarget = i ? wrap(i) : null;
				fire(wrap(prev), 'pointerout', init, PointerEvent);
				for (const e of from)
					if (!to.includes(e))
						fire(wrap(e), 'pointerleave', still, PointerEvent);
				fire(wrap(prev), 'mouseout', init, MouseEvent);
				for (const e of from)
					if (!to.includes(e))
						fire(wrap(e), 'mouseleave', still, MouseEvent);
			}
			if (i) {
				init.relatedTarget = still.relatedTarget = prev ? wrap(prev) : null;
				fire(wrap(i), 'pointerover', init, PointerEvent);
				for (const e of to.slice().reverse())
					if (!from.includes(e))
						fire(wrap(e), 'pointerenter', still, PointerEvent);
				fire(wrap(i), 'mouseover', init, MouseEvent);
				for (const e of to.slice().reverse())
					if (!from.includes(e))
						fire(wrap(e), 'mouseenter', still, MouseEvent);
			}
			init.relatedTarget = null;
		}
		if (i) {
			fire(wrap(i), 'pointermove', init, PointerEvent);
			fire(wrap(i), 'mousemove', init, MouseEvent);
		}
		return false;
	}
	case 'click': {
		const i = element(node);
		if (!i)
			return false;
		const w = wrap(i);
		const [, , sx, sy] = N.viewport();
		const init = {bubbles: true, cancelable: true, composed: true, view: G, detail: 1, clientX: x - sx, clientY: y - sy,
			pageX: x, pageY: y, screenX: x - sx, screenY: y - sy, x: x - sx, y: y - sy, button: 0, buttons: 1};
		fire(w, 'pointerdown', init, PointerEvent);
		fire(w, 'mousedown', init, MouseEvent);
		const f = focusable(i);
		if (f) {
			pointerfocus = bypointer = true;
			try { wrap(f).focus(); } finally { pointerfocus = false; }
		}
		else if (focused && W[focused])
			W[focused].blur();
		init.buttons = 0;
		fire(w, 'pointerup', init, PointerEvent);
		fire(w, 'mouseup', init, MouseEvent);
		if (!fire(w, 'click', init, MouseEvent))
			return true;
		// a javascript: link runs here, not in the host
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if (N.name(p) === 'a' && N.attr(p, 'href') !== null) {
				const href = N.attr(p, 'href').trim();
				if (/^javascript:/i.test(href)) {
					runjsurl(href);
					return true;
				}
				break;
			}
		return false;
	}
	case 'input': {
		const i = element(node);
		if (!i)
			return false;
		fire(wrap(i), 'input', {bubbles: true, composed: true}, InputEvent);
		fire(wrap(i), 'change', {bubbles: true});
		return false;
	}
	case 'submit':
		formnames(node, wrap(node));
		return !fire(wrap(node), 'submit', {bubbles: true, cancelable: true, submitter: wrap(x || 0)}, SubmitEvent);
	case 'key': {
		const i = element(node) || focused || idof(document.body || document.documentElement);
		const w = wrap(i);
		const name = KEYNAMES[key] || String.fromCodePoint(key);
		if (name === 'Escape' && fullscreenel()) {	// the person's way out: the page is not asked
			leavefullscreen();
			return true;
		}
		const init = {bubbles: true, cancelable: true, composed: true, view: G, key: name, code: name.length === 1 ? 'Key' + upper(name) : name,
			keyCode: key === 10 ? 13 : key < 128 ? key : 0, which: key === 10 ? 13 : key < 128 ? key : 0};
		bypointer = false;
		let prevented = !fire(w, 'keydown', init, KeyboardEvent);
		if (!prevented && name.length === 1)
			prevented = !fire(w, 'keypress', Object.assign({}, init, {charCode: key}), KeyboardEvent);
		fire(w, 'keyup', init, KeyboardEvent);
		return prevented;
	}
	case 'resize':
		fire(G, 'resize', {}, UIEvent);
		scheduleobserve();
		return false;
	case 'scroll':
		if (node && element(node))
			fire(wrap(element(node)), 'scroll', {});
		else
			fire(document, 'scroll', {bubbles: true});
		scrollends(node && element(node) ? element(node) : 0);
		scheduleobserve();
		return false;
	}
	return false;
}

// the page's load: its scripts in document order, each a task of its
// own (so that one slow script does not hold the page, and the page is
// drawn between them), then the load events
function start() {
	if (INWORKER)
		return;	// (its script comes in a message)
	// the shadow roots the page came with (declarative ones)
	const roots = N.shadowroots();
	for (let k = 0; k + 2 < roots.length; k += 3) {
		const host = wrap(roots[k]), sr = wrap(roots[k + 1]);
		Object.setPrototypeOf(sr, ShadowRoot.prototype);
		hidden(sr, {_host: host, _mode: roots[k + 2] === 'closed' ? 'closed' : 'open'});
		hidden(host, {_shadowroot: sr});
		if (sr._mode === 'open')
			hidden(host, {_shadow: sr});
		SHADOWS.push(sr);
	}
	navigationtiming();
	importmaps();
	for (const s of N.descendants(1, 'name', 'script')) {
		PARSERSCRIPT.add(s);
		const src = N.attr(s, 'src');
		if (src !== null && scripttype(s) !== null && N.attr(s, 'nomodule') === null) {
			const u = resolve(src.trim());
			if (u !== null && src.trim() !== '')
				prefetch(u);
		}
	}
	step();
}

function step() {
	const next = N.descendants(1, 'name', 'script').find((s) => !STARTED.has(s) && scriptns(s));
	if (next === undefined) {
		loaded();
		return;
	}
	importmaps();
	if (runscript(next))
		queuetask(step);
}

function loaded() {
	loading = false;
	for (const i of N.descendants(1, 'name', 'img'))
		imgwait(i);
	for (const i of N.descendants(1, 'name', 'image'))
		if (N.ns(i) === 1)
			imgwait(i);
	for (const t of FRAMES)
		for (const i of N.descendants(1, 'name', t))
			framewait(i);
	for (const i of N.descendants(1, 'name', 'video')) {
		mediachanged(i);
		for (const t of N.descendants(i, 'name', 'track'))
			mediachanged(t);
	}
	for (const i of N.descendants(1, 'name', 'link'))
		linkwait(i, false);
	readystate = 'interactive';
	fire(document, 'readystatechange', {});
	fire(document, 'DOMContentLoaded', {bubbles: true});
	N.drain();
	// (HTML §6.6.7: the first with autofocus that is shown, if nothing has the focus)
	if (!focused)
		for (const i of select(1, '[autofocus]', true))
			if (N.box(i)[0] && N.attr(i, 'disabled') === null) {
				wrap(i).focus();
				break;
			}
	whole(Date.now() + LOADWAIT);
}
// The window's load event waits for the page's pictures: scripts take
// their sizes then.  The ones it leaves for the view to come near are
// not among them, and a server that never answers is not waited for
// past LOADWAIT.
const LOADWAIT = 8000;
function whole(until) {
	if (!N.image(0)[0] && Date.now() < until) {
		settimer(whole, 10, [until], false);
		return;
	}
	TIMERS.delete(imgtimer);
	imgask();	// (each picture's own load event before the window's)
	readystate = 'complete';
	fire(document, 'readystatechange', {});
	for (const e of document.getElementsByTagName('svg'))
		if (N.attr(idof(e), 'onload') !== null)
			fire(e, 'load', {});
	smilevents();
	const ev = trusted(new Event('load'));
	ev._target = document;
	dispatchwindow(ev);
	dispatchwindow(trusted(new PageTransitionEvent('pageshow', {persisted: false})));
	scheduleobserve();
	N.loaded();
}

// an event at the window whose target is the document (load), as browsers send it
function dispatchwindow(ev) {
	ev[DISPATCHING] = true;
	if (!ev._target)
		ev._target = G;
	ev._path = [G];
	const saved = currentEvent;
	currentEvent = ev;
	try {
		ev._phase = 2;
		invoke(G, ev, 2);
	} finally {
		currentEvent = saved;
		ev._phase = 0;
		ev._current = null;
		ev[DISPATCHING] = false;
	}
}

// ---- import maps ----

const IMPORTS = [], SCOPES = [];	// [key, address], keys longest first

function urllike(s) {
	return /^(\.{0,2}\/)/.test(s) ? resolve(s) : (parseurl(s) ? serialize(parseurl(s)) : null);
}

function importmaps() {
	for (const s of N.descendants(1, 'name', 'script')) {
		if ((N.attr(s, 'type') || '').trim().toLowerCase() !== 'importmap' || STARTED.has(s))
			continue;
		STARTED.add(s);
		let m;
		try {
			m = JSON.parse(N.textof(s));
		} catch (x) {
			report(x);
			continue;
		}
		const add = (list, map) => {
			for (const k of Object.keys(map || {})) {
				const key = urllike(k) || k, v = map[k];
				const addr = typeof v === 'string' ? resolve(v) : null;
				if (addr !== null && !list.some(([a]) => a === key))
					list.push([key, addr]);
			}
			list.sort((a, b) => b[0].length - a[0].length);
		};
		add(IMPORTS, m.imports);
		for (const sk of Object.keys(m.scopes || {})) {
			const scope = resolve(sk);
			if (scope === null)
				continue;
			let e = SCOPES.find(([k]) => k === scope);
			if (!e)
				SCOPES.push(e = [scope, []]);
			add(e[1], m.scopes[sk]);
		}
		SCOPES.sort((a, b) => b[0].length - a[0].length);
	}
}

function mapin(list, spec) {
	for (const [k, addr] of list) {
		if (k === spec)
			return addr;
		if (k.endsWith('/') && spec.startsWith(k))
			return addr + spec.slice(k.length);
	}
	return null;
}

function modresolve(base, spec) {
	base = base || baseurl();
	const asurl = /^(\.{0,2}\/)/.test(spec) ? (parseurl(spec, base) ? serialize(parseurl(spec, base)) : null) : (parseurl(spec) ? serialize(parseurl(spec)) : null);
	const key = asurl || spec;
	for (const [scope, list] of SCOPES)
		if (base === scope || scope.endsWith('/') && base.startsWith(scope)) {
			const r = mapin(list, key);
			if (r !== null)
				return r;
		}
	const r = mapin(IMPORTS, key);
	if (r !== null)
		return r;
	if (asurl === null)
		throw new TypeError("Failed to resolve module specifier '" + spec + "': relative references must start with '/', './', or '../'");
	return asurl;
}

// Object.prototype.toString names the interface: [object HTMLDivElement],
// [object Window], as pages test for
for (const k of Reflect.ownKeys(G)) {
	if (typeof k !== 'string' || !(k >= 'A' && k < '[') || ENGINEGLOBALS.has(k))
		continue;
	const d = Object.getOwnPropertyDescriptor(G, k);
	const C = d && d.value;
	if (typeof C !== 'function' || C.name !== k || !C.prototype || Object.prototype.hasOwnProperty.call(C.prototype, Symbol.toStringTag))
		continue;
	defineProperty(C.prototype, Symbol.toStringTag, {value: k, configurable: true});
}
defineProperty(G, Symbol.toStringTag, {value: 'Window', configurable: true});

// a promise a task left rejected with nothing to tell of it (HTML 8.1.4.7)
function rejected(promise, reason) {
	const ev = trusted(new PromiseRejectionEvent('unhandledrejection', {cancelable: true, promise, reason}));
	if (dispatch(G, ev))
		N.log('Uncaught (in promise) ' + (reason instanceof Error ? (reason.stack && reason.stack.indexOf(reason.message) >= 0 ? reason.stack : reason.name + ': ' + reason.message) : inspect(reason, 1)));
}

return {
	start,
	rejected,
	timer: timerfired,
	fetched,
	event: hostevent,
	resolve: modresolve,
	message: gotmessage,
};
})
