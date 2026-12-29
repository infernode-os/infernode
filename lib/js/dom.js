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
	for (const k of Reflect.ownKeys(props))	// (its operations and attributes enumerable, its interfaces not)
		defineProperty(G, k, {value: props[k], writable: true, configurable: true, enumerable: typeof k === 'string' && !/^[A-Z]/.test(k)});
	// (an interface's attributes and operations are enumerable, Web IDL 3.7)
	for (const k in props) {
		const C = props[k];
		if (typeof C !== 'function' || !C.prototype || !/^[A-Z]/.test(k))
			continue;
		for (const o of [C.prototype, C])
			for (const n of Object.getOwnPropertyNames(o)) {
				if (n[0] === '_' || n === 'constructor' || o === C && (n === 'prototype' || n === 'name' || n === 'length'))
					continue;
				const d = Object.getOwnPropertyDescriptor(o, n);
				if (!d.enumerable && d.configurable)
					(d.enumerable = true, Object.defineProperty(o, n, d));
			}
	}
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
	InUseAttributeError: 10, TimeoutError: 23, InvalidNodeTypeError: 24, DataCloneError: 25};

class DOMException extends Error {
	constructor(message = '', name = 'Error') {
		super(str(message));
		defineProperty(this, 'name', {value: str(name), writable: true, configurable: true});
	}
	get code() {
		return EXCODES[this.name] || 0;
	}
}

// (each error's number, by the name it had when it was a constant)
for (const n of ['IndexSizeError', 'DOMStringSizeError', 'HierarchyRequestError', 'WrongDocumentError', 'InvalidCharacterError', 'NoDataAllowedError',
	'NoModificationAllowedError', 'NotFoundError', 'NotSupportedError', 'InUseAttributeError', 'InvalidStateError', 'SyntaxError', 'InvalidModificationError',
	'NamespaceError', 'InvalidAccessError', 'ValidationError', 'TypeMismatchError', 'SecurityError', 'NetworkError', 'AbortError', 'URLMismatchError',
	'QuotaExceededError', 'TimeoutError', 'InvalidNodeTypeError', 'DataCloneError'].entries())
	for (const o of [DOMException, DOMException.prototype])
		defineProperty(o, n[1] === 'DOMStringSizeError' ? 'DOMSTRING_SIZE_ERR' : n[1] === 'URLMismatchError' ? 'URL_MISMATCH_ERR' :
			n[1].slice(0, -5).replace(/([a-z])([A-Z])/g, '$1_$2').toUpperCase() + '_ERR', {value: n[0] + 1, enumerable: true});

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
		if (init === null)
			init = {};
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
	get pseudoTarget() { return pseudotarget(this); }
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

// an interface of event with fields, each an attribute of its prototype;
// given as its default is: a flag, a number, a string, or anything
function evclass(name, parent, fields, check) {	// (check: of what it is made with)
	const ks = Object.keys(fields), of = ks.map((k) => fields[k] === null ? '' : typeof fields[k]);
	const C = class extends parent {
		constructor(type, init = {}) {
			if (arguments.length === 0)
				throw new TypeError(`Failed to construct '${name}': 1 argument required, but only 0 present.`);
			if (init === null)
				init = {};
			if (check)
				check(init);
			super(type, init);
			if (!this._f)
				hidden(this, {_f: {}});
			const f = this._f;
			for (let i = 0; i < ks.length; i++) {
				const k = ks[i], v = init === null ? undefined : init[k], t = of[i];
				f[k] = v === undefined ? fields[k] : t === typeof v || t !== 'boolean' && t !== 'number' && t !== 'string' ? v : t === 'boolean' ? !!v : t === 'number' ? +v || 0 : str(v);
			}
		}
	};
	for (const k of ks)
		defineProperty(C.prototype, k, getter(k, function () {
			if (!this._f)
				throw new TypeError('Illegal invocation');
			const v = this._f[k];
			return k === 'relatedTarget' && isnode(v) ? retarget(v, this._current || document) : v;
		}));
	defineProperty(C, 'name', {value: name});
	return C;
}
// an attribute k got by f, its getter named as Web IDL names one
function getter(k, f) {
	const d = Object.getOwnPropertyDescriptor({get [k]() { return f.call(this); }}, k);
	return {get: d.get, enumerable: true, configurable: true};
}
// likewise its setter
const setter = (k, f) => Object.getOwnPropertyDescriptor({set [k](v) { f.call(this, v); }}, k).set;
// C's attributes refuse an object that is not one of its own
// (and its interface object's length is n: how many of its constructor's
// arguments must be given)
const STRICTLATER = Symbol();
// (and its operations)
function strictops(C) {
	const P = C.prototype;
	for (const k of Object.getOwnPropertyNames(P)) {
		const d = Object.getOwnPropertyDescriptor(P, k), f = d.value;
		if (typeof f !== 'function' || k[0] === '_' || k === 'constructor' || !d.configurable)
			continue;
		d.value = {[k](...a) {
			if (this === P || !(this instanceof C))
				throw new TypeError('Illegal invocation');
			return f.apply(this, a);
		}}[k];
		defineProperty(d.value, 'length', {value: f.length, configurable: true});
		defineProperty(P, k, d);
	}
}
function strict(C, n = 0) {
	defineProperty(C, 'length', {value: n, configurable: true});
	if (INWORKER)	// (what is held so is a document's)
		return;
	const P = C.prototype;
	for (const k of Object.getOwnPropertyNames(P)) {
		const d = Object.getOwnPropertyDescriptor(P, k), g = d.get;
		if (!g || k[0] === '_' || !d.configurable)
			continue;
		const later = P[STRICTLATER] && P[STRICTLATER].includes(k);	// (a promise is given, that fails)
		d.get = getter(k, function () {
			if (this === P || !(this instanceof C)) {
				if (later)
					return Promise.reject(new TypeError('Illegal invocation'));
				throw new TypeError('Illegal invocation');
			}
			return g.call(this);
		}).get;
		const s = d.set;
		if (s)
			d.set = setter(k, function (v) {
				if (this === P || !(this instanceof C))
					throw new TypeError('Illegal invocation');
				s.call(this, v);
			});
		defineProperty(P, k, d);
	}
}

const UIEvent = evclass('UIEvent', Event, {view: null, detail: 0});
const MOUSE = {screenX: 0, screenY: 0, clientX: 0, clientY: 0, pageX: 0, pageY: 0, offsetX: 0, offsetY: 0,
	x: 0, y: 0, ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, button: 0, buttons: 0,
	relatedTarget: null, movementX: 0, movementY: 0};
const MouseEvent = evclass('MouseEvent', UIEvent, MOUSE);
const MODIFIERS = {Control: 'ctrlKey', Shift: 'shiftKey', Alt: 'altKey', Meta: 'metaKey'};
function getModifierState(k) { return MODIFIERS[k] !== undefined && this._f[MODIFIERS[k]]; }
hidden(UIEvent.prototype, {initUIEvent(type, b, c, view = null, detail = 0) {
	if (this[DISPATCHING])
		return;
	this.initEvent(type, b, c);
	Object.assign(this._f, {view, detail: detail | 0});
}});
hidden(MouseEvent.prototype, {getModifierState, initMouseEvent(type, b, c, view, detail, screenX = 0, screenY = 0, clientX = 0, clientY = 0,
	ctrlKey, altKey, shiftKey, metaKey, button = 0, relatedTarget = null) {
	if (this[DISPATCHING])
		return;
	this.initUIEvent(type, b, c, view, detail);
	Object.assign(this._f, {screenX, screenY, clientX, clientY, x: clientX, y: clientY, pageX: clientX, pageY: clientY, ctrlKey: !!ctrlKey, altKey: !!altKey, shiftKey: !!shiftKey, metaKey: !!metaKey, button, relatedTarget});
}});
const PointerEvent = evclass('PointerEvent', MouseEvent, {pointerId: 1, width: 1, height: 1, pressure: 0,
	tiltX: 0, tiltY: 0, pointerType: 'mouse', isPrimary: true});
const WheelEvent = evclass('WheelEvent', MouseEvent, {deltaX: 0, deltaY: 0, deltaZ: 0, deltaMode: 0});
const KeyboardEvent = evclass('KeyboardEvent', UIEvent, {key: '', code: '', location: 0, ctrlKey: false,
	shiftKey: false, altKey: false, metaKey: false, repeat: false, isComposing: false, charCode: 0,
	keyCode: 0, which: 0});
hidden(KeyboardEvent.prototype, {getModifierState, initKeyboardEvent(type, b, c, view, key = '', location = 0, ctrlKey, altKey, shiftKey, metaKey) {
	if (this[DISPATCHING])
		return;
	this.initUIEvent(type, b, c, view, 0);
	Object.assign(this._f, {key: str(key), location, ctrlKey: !!ctrlKey, altKey: !!altKey, shiftKey: !!shiftKey, metaKey: !!metaKey});
}});
const FocusEvent = evclass('FocusEvent', UIEvent, {relatedTarget: null});
const InputEvent = evclass('InputEvent', UIEvent, {data: null, inputType: '', isComposing: false});
const CompositionEvent = evclass('CompositionEvent', UIEvent, {data: ''});
const TouchEvent = evclass('TouchEvent', UIEvent, {touches: [], targetTouches: [], changedTouches: []});
const CustomEvent = evclass('CustomEvent', Event, {detail: null});
hidden(CustomEvent.prototype, {initCustomEvent(type, b, c, d) { if (this[DISPATCHING]) return; this.initEvent(type, b, c); this._f.detail = d === undefined ? null : d; }});
const ErrorEvent = evclass('ErrorEvent', Event, {message: '', filename: '', lineno: 0, colno: 0, error: undefined});
const MessageEvent = evclass('MessageEvent', Event, {data: null, origin: '', lastEventId: '', source: null, ports: []});
const PageTransitionEvent = evclass('PageTransitionEvent', Event, {persisted: false});
const PopStateEvent = evclass('PopStateEvent', Event, {state: null, hasUAVisualTransition: false});
const HashChangeEvent = evclass('HashChangeEvent', Event, {oldURL: '', newURL: ''});
const ProgressEvent = evclass('ProgressEvent', Event, {lengthComputable: false, loaded: 0, total: 0});
const SubmitEvent = evclass('SubmitEvent', Event, {submitter: null});
const SnapEvent = evclass('SnapEvent', Event, {snapTargetBlock: null, snapTargetInline: null});
const elapsed = (init) => {
	if (init.elapsedTime !== undefined && !Number.isFinite(+init.elapsedTime))
		throw new TypeError("Failed to read the 'elapsedTime' property: The provided double value is non-finite.");
};
const ContentVisibilityAutoStateChangeEvent = evclass('ContentVisibilityAutoStateChangeEvent', Event, {skipped: false});
const AnimationEvent = evclass('AnimationEvent', Event, {animationName: '', elapsedTime: 0, pseudoElement: '', animation: null}, elapsed);
const TransitionEvent = evclass('TransitionEvent', Event, {propertyName: '', elapsedTime: 0, pseudoElement: '', animation: null}, elapsed);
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

const PASSIVES = new Set(['touchstart', 'touchmove', 'wheel', 'mousewheel']);
let wheels = 0;	// what the browser has been told: it asks before it scrolls, if a listener may not have it
function hearswheel(passive) {
	const w = wheels | (passive ? 1 : 3);
	if (w !== wheels && !INWORKER)
		N.computed(1, '\0wheels ' + (wheels = w));
}
function listenopts(o) {
	if (typeof o === 'boolean' || o === undefined || o === null)
		return {capture: !!o, once: false, passive: false, signal: null};
	return {capture: !!o.capture, once: !!o.once, passive: !!o.passive, signal: o.signal || null};
}

let FORMCLASS = null;
class EventTarget {
	constructor() {
		if (new.target === FORMCLASS && FORMCLASS !== null) {	// (what is private in a form is its proxy's)
			const h = new FormNames();
			return h.me = new Proxy(this, h);
		}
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
		if (PASSIVES.has(type)) {	// (one on the window or what fills it is passive unless said not to be: DOM 2.6)
			if ((options === null || typeof options !== 'object' || options.passive === undefined) && !INWORKER && (t === G || t === document || t === document.documentElement || t === document.body))
				o.passive = true;
			if (type === 'wheel')
				hearswheel(o.passive);
		}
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
		hearssnaps(type);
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
		if (!smilon)
			smilhear();
		return dispatch(this === undefined || this === null ? G : this, ev);
	}
}

let currentEvent;
let clickact = 0;	// what the last click was for

// The event's path (DOM §2.9): up the parents, but a node a slot has
// takes that slot's place in its host's shadow tree, and a shadow root
// is followed by its host unless the event is not composed and began in
// that tree.
const PRESSED = new WeakSet();	// mousedown, mouseup and click of a person's
function offcontrol(i) {
	if (N.kind(i) !== ELEMENT || N.ns(i) !== 0)
		return false;
	const nm = N.name(i);
	return ['button', 'input', 'select', 'textarea'].includes(nm) ? isdisabled(i) :
		nm.includes('-') && N.attr(i, 'disabled') !== null && !!wrap(i).constructor.formAssociated;
}
function eventpath(target, ev) {
	const path = [target];
	// what the event is between goes no further out than the tree both are in
	const rel = ev._source || ev._f && ev._f.relatedTarget || null;
	if (isnode(target)) {
		if (rel && rel !== target && !ev._source && retarget(rel, target) === target)
			return [];
		const top = treeroot(idof(target));
		for (let n = target; ;) {
			const p = eventparent(n, ev, top);
			if (!p || rel && !inclusiveshadow(W[top], p) && retarget(rel, p) === p)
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
const SLOTSEEN = new Map(), SLOTPENDING = new Set(), SLOTFALLS = new Set();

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
	if (sr && type === 'childList' && N.name(i) === 'slot' && N.ns(i) === 0 && W[treeroot(i)] === sr && !slotted(i, false).length)
		SLOTFALLS.add(i);	// (what it shows with nothing assigned to it)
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
			if ((seen.get(x) || '') !== v || SLOTFALLS.has(x))
				SLOTFALLS.delete(x), fire(wrap(x), 'slotchange', {bubbles: true});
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
	// its on<type> handler comes where it was first set among them
	let hdone = phase === 1;
	if (l && l.length) {
		if (!hdone && !l.some((e) => e.handler)) {
			hdone = true;
			invokehandler(t, ev);
			if (ev[STOPNOW])
				return;
		}
		for (const e of l.slice()) {
			if (e.removed)
				continue;
			if (e.handler) {
				if (!hdone) {
					hdone = true;
					invokehandler(t, ev);
					if (ev[STOPNOW])
						return;
				}
				continue;
			}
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
	if (!hdone)
		invokehandler(t, ev);
}
function invokehandler(t, ev) {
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

function dispatch(target, ev) {
	const path = eventpath(target, ev);
	if (!path.length)
		return true;
	if (PRESSED.has(ev)) {
		// a person's press goes no further up than a control that is disabled (HTML 4.10.18.5)
		const k = path.findIndex((t) => isnode(t) && offcontrol(idof(t)));
		if (k === 0)
			return true;
		if (k > 0)
			path.length = k;
	}
	const click = ev._type === 'click' && ev instanceof MouseEvent;
	let act = click ? activator(path, ev) : 0;
	const undo = act ? preactivate(act) : null;
	const same = undo && undo.same;
	ev[DISPATCHING] = true;
	ev._target = target;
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
		for (const how of [1, 3])	// (capturing listeners first there too)
			if (!ev[STOP]) {
				ev._target = target;
				ev._phase = 2;
				invoke(target, ev, how);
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
		if (ev._source)
			ev._source = retarget(ev._source, document);
	}
	if (click && !undo)	// (as its listeners left them: whatwg/html 10032)
		act = activator(path, ev);
	if (act) {
		if (ev[CANCELED])
			undo && undo();
		else if (!PRESSED.has(ev) || didclick(act))
			activate(act, ev, same, target);
		clickact = act;
	}
	return !ev[CANCELED];
}

function fire(target, type, init, C = Event) {
	const ev = trusted(new C(type, init || {}));
	return dispatch(target, ev);
}

// on<type> properties, on a prototype; an attribute of the same name sets one too
const EVENTNAMES = ['beforetoggle', 'command', 'abort', 'animationend', 'animationiteration', 'animationstart', 'auxclick',
	'beforeinput', 'blur', 'cancel', 'canplay', 'canplaythrough', 'change', 'click', 'close', 'contextmenu', 'copy', 'cut', 'dblclick',
	'drag', 'dragend', 'dragenter', 'dragleave', 'dragover', 'dragstart', 'drop', 'durationchange', 'emptied', 'ended', 'error', 'focus',
	'focusin', 'focusout', 'input', 'invalid', 'keydown', 'keypress', 'keyup', 'load', 'loadeddata',
	'loadedmetadata', 'loadstart', 'mousedown', 'mouseenter', 'mouseleave', 'mousemove', 'mouseout',
	'mouseover', 'mouseup', 'paste', 'pause', 'play', 'playing', 'pointercancel', 'pointerdown',
	'pointerenter', 'pointerleave', 'pointermove', 'pointerout', 'pointerover', 'pointerup', 'progress',
	'ratechange', 'reset', 'resize', 'scroll', 'scrollend', 'seeked', 'seeking', 'stalled', 'suspend', 'timeupdate', 'volumechange', 'waiting', 'select', 'selectionchange', 'submit', 'toggle',
	'transitionend', 'transitionrun', 'transitionstart', 'transitioncancel', 'animationcancel', 'beforematch', 'cuechange', 'formdata',
	'gotpointercapture', 'lostpointercapture', 'pointerrawupdate', 'securitypolicyviolation', 'selectstart', 'slotchange', 'contextlost',
	'contextrestored', 'contentvisibilityautostatechange', 'scrollsnapchange', 'scrollsnapchanging', 'webkitanimationend', 'webkitanimationiteration', 'webkitanimationstart',
	'webkittransitionend', 'wheel'];	// (no ontouch*: as a desktop browser, where 'ontouchstart' in window is how pages tell a touch screen)
const WINDOWEVENTS = ['afterprint', 'beforeprint', 'beforeunload', 'hashchange', 'languagechange',
	'message', 'messageerror', 'offline', 'online', 'pagehide', 'pageshow', 'popstate',
	'rejectionhandled', 'storage', 'unhandledrejection', 'unload', 'DOMContentLoaded'];
const WINDOWSTOO = ['blur', 'error', 'focus', 'load', 'resize', 'scroll'];	// (an element's too, but for the body: HTML 8.1.8.2)

// the handler for type at t set, or taken away: listeners there before
// it was are told first
function handlerset(t, type, was, is) {
	if (is)
		hearssnaps(type);
	if (type === 'wheel' && is)
		hearswheel(false);
	if (was === is)
		return;
	const m = LISTENERS.get(t), l = m && m.get(type);
	if (!l)
		return;
	const k = l.findIndex((e) => e.handler);
	if (k >= 0)
		l.splice(k, 1);
	if (is && l.length)
		l.push({handler: true, capture: false, removed: false});
}
function handlerprops(proto, names, window) {	// window: its are the window's
	const own = (o) => {	// (a window's are the window's though nothing is said to be: onload = f)
		if ((o === undefined || o === null) && proto === G)
			return G;
		if (o !== G && (!(o instanceof EventTarget) || o === proto))
			throw new TypeError('Illegal invocation');
		return window ? G : o;
	};
	for (const t of names) {
		const k = 'on' + lower(t);
		defineProperty(proto, k, Object.getOwnPropertyDescriptor({
			get [k]() {
				const o = own(this), m = HANDLERS.get(o);
				const h = m && m.has(t) ? m.get(t) : attrhandler(o, t);
				return h === undefined ? null : h;
			},
			set [k](f) {
				const o = own(this);
				let m = HANDLERS.get(o);
				if (!m)
					HANDLERS.set(o, m = new Map());
				const was = this[k];
				m.set(t, typeof f === 'function' ? f : null);
				handlerset(o, t, was !== null, typeof f === 'function');
				if (t === 'paint')
					cwatch(o);
			}
		}, k));
	}
}

// an inline handler's source made a function, scoped as a browser scopes it
function inlinehandler(el, name, src) {
	try {
		if (!el)	// a window's, its body has the attribute for: the global scope alone (HTML 8.1.8.1)
			return new Function('return function (event) {\n' + src + '\n};')();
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

// DOM 4.4's locate a namespace, and a namespace prefix
const nsholder = (i) => N.kind(i) === ELEMENT ? i : isdoc(wrap(i)) ? firstel(N.first(i)) : N.kind(i) === DOCTYPE || isfragment(i) || !N.parent(i) || N.kind(N.parent(i)) !== ELEMENT ? 0 : N.parent(i);
function nsofprefix(i, prefix) {
	i = nsholder(i);
	if (!i)
		return null;
	if (prefix === 'xml')
		return XMLNS;
	if (prefix === 'xmlns')
		return XMLNSNS;
	for (; i && N.kind(i) === ELEMENT; i = N.parent(i)) {
		const w = wrap(i);
		if (w.namespaceURI !== null && w.prefix === prefix)
			return w.namespaceURI;
		for (const k of attrkeys(i)) {
			const [ns, p, l] = keyparts(i, k);
			if (ns === XMLNSNS && (p === 'xmlns' && l === prefix || p === null && l === 'xmlns' && prefix === null))
				return attrof(i, k) || null;
		}
	}
	return null;
}
function prefixofns(i, ns) {
	for (i = nsholder(i); i && N.kind(i) === ELEMENT; i = N.parent(i)) {
		const w = wrap(i);
		if (w.namespaceURI === ns && w.prefix !== null)
			return w.prefix;
		for (const k of attrkeys(i)) {
			const [, p, l] = keyparts(i, k);
			if (p === 'xmlns' && attrof(i, k) === ns)
				return l;
		}
	}
	return null;
}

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
	get lastChild() {	// (as far as the parser has come: where append puts one)
		const end = readystate === 'loading' ? parsedend(this.#i) : 0;
		return wrap(end ? N.prev(end) : N.last(this.#i));
	}
	get nextSibling() { return wrap(N.next(this.#i)); }
	get previousSibling() { return wrap(N.prev(this.#i)); }
	get childNodes() { const i = this.#i; return live(this, 'childNodes', () => N.children(i, false), {C: NodeList}); }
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
		if (N.kind(a) === ELEMENT && (this.namespaceURI !== other.namespaceURI || this.prefix !== other.prefix) ||
		    N.kind(a) === DOCTYPE && (this.publicId !== other.publicId || this.systemId !== other.systemId))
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
		const c = nodeid(child), o = nodeid(old);
		mayinsert(this.#i, c, 0, null);
		if (N.parent(o) !== this.#i)
			throw domerr('NotFoundError', "The node to be replaced is not a child of this node.");
		if (child === old) {
			const next = N.next(o);
			removenode(o);
			insertnode(this.#i, child, next);
			return old;
		}
		mayinsert(this.#i, c, o, true);	// (before anything is taken out)
		let next = N.next(o);
		if (next && next === idof(child))
			next = N.next(next);
		insertnode(this.#i, child, next, o);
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
			const text = (n) => N.kind(n) === TEXT && !(W[n] instanceof CDATASection);
			if (text(c)) {
				if (N.data(c) === '') {
					removenode(c);
				} else {
					let n = next;
					while (n && text(n)) {
						const nn = N.next(n), len = N.data(c).length, x = watched() ? childindex(n) : 0;
						replacedata(c, len, 0, N.data(n));
						if (watched())	// (points in n, and where it was, go into c: DOM 4.4)
							points((p, k) => k, (p, k) => p === n ? [c, len + k] : p === i && k === x ? [c, len] : null);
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
	lookupNamespaceURI(prefix) { return nsofprefix(this.#i, prefix === undefined || prefix === null || prefix === '' ? null : str(prefix)); }
	lookupPrefix(ns) { return ns === undefined || ns === null || ns === '' ? null : prefixofns(this.#i, str(ns)); }
	isDefaultNamespace(ns) { return nsofprefix(this.#i, null) === (ns === undefined || ns === null || ns === '' ? null : str(ns)); }
}
const NODECONSTS = {ELEMENT_NODE: 1, ATTRIBUTE_NODE: 2, TEXT_NODE: 3, CDATA_SECTION_NODE: 4,
	ENTITY_REFERENCE_NODE: 5, ENTITY_NODE: 6, NOTATION_NODE: 12,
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
// whether node i is where no script runs (HTML's scripting flag, which
// says what a noscript's content is): in another document than the
// page's, or a template's
function scriptless(i) {
	return otherdocs > 0 && docof(i) !== document || TEMPLATES.size > 0 && (TEMPLATES.has(i) || CONTENTS.has(treeroot(i)));
}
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
	return N.ns(i) === 0 && !(otherdocs ? docof(i)._xml : N.xml) ? upper(n) : n;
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
	const kids = inplace === 'all' ? [] : N.children(parent, false), at = before ? kids.indexOf(before) : kids.length;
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
	const from = N.parent(c);
	movedwhole = true;
	try { insertnode(parent, child, before); } finally { movedwhole = false; }
	if (k === ELEMENT && connected(c))
		movedcustom(c);
	if (focused) {
		const f = focused;
		for (let p = f; p; p = N.parent(p))
			if (p === c) {	// (the focus fixup, HTML 6.6.4, at the next frame)
				requestAnimationFrame(() => { if (f === focused && (!canfocus(f) || inertat(f) || !N.box(f)[0])) wrap(f).blur(); });
				break;
			}
	}
	if (mirrors && k === ELEMENT) {
		const a = selectof(from), b = selectof(parent);
		if (a !== b && (N.name(c) === 'option' || N.descendants(c, 'name', 'option').length))
			mirrorlater(a), mirrorlater(b);
		for (const i of N.name(c) === 'selectedcontent' ? [c] : a !== b ? N.descendants(c, 'name', 'selectedcontent') : [])
			mirrorlater(mirrorof(i), true);
	}
}
let movedwhole = false;
function movedcustom(n) {
	for (const e of [n, ...N.descendants(n, 'name', '*')]) {
		const w = W[e];
		if (!w)
			continue;
		if (CONNECTED.has(e))
			try {
				if (typeof w.connectedMoveCallback === 'function')
					w.connectedMoveCallback();
				else {
					if (typeof w.disconnectedCallback === 'function')
						w.disconnectedCallback();
					if (typeof w.connectedCallback === 'function')
						w.connectedCallback();
				}
			} catch (x) { report(x); }
		if (w._shadowroot instanceof ShadowRoot)
			for (const c of N.children(idof(w._shadowroot), true))
				movedcustom(c);
	}
}

function insertnode(parent, child, before, old = 0) {	// (in place of old, when it is given)
	const c = nodeid(child);
	if (!old)	// (replaceChild has asked)
		mayinsert(parent, c, before);
	if (before === c)
		before = N.next(c);
	if (before === 0)
		before = parsedend(parent);
	let nodes;
	if (isfragment(c)) {
		nodes = N.children(c, false);
		for (const n of nodes) {
			watchon(c, n);
			takeout(n);
		}
		if (nodes.length)
			mutated(c, 'childList', {removed: nodes});
	} else {
		const from = N.parent(c);
		if (from) {
			const prev = N.prev(c), next = N.next(c);
			watchon(from, c);
			const in0 = !movedwhole && connected(from);
			takeout(c);
			mutated(from, 'childList', {removed: [c], prev, next});
			if (!movedwhole)
				mirrorout(c, from);
			if (in0)
				removed(c, from, next);
		}
		nodes = [c];
	}
	const gone = old && connected(old), was = old && N.prev(old);
	if (old) {
		watchon(parent, old);
		takeout(old);
	}
	MIRROREDNOW.size && MIRROREDNOW.clear();
	for (const n of nodes)
		putin(parent, n, before);
	optionsinall(nodes);
	if (old && !nodes.includes(old))
		mirrorout(old, parent);
	if (readystate === 'loading')	// (at the end too: the next goes after it, custom-highlight-painting-staticrange-004)
		for (const n of nodes)
			SCRIPTADDED.add(n);
	if (old && !nodes.length)
		mutated(parent, 'childList', {removed: [old], prev: was, next: before});
	if (gone)
		removed(old, parent, before);
	if (old && !nodes.includes(old))
		radiosin(old);
	if (nodes.length) {
		mutated(parent, 'childList', {removed: old ? [old] : [], added: nodes, prev: N.prev(nodes[0]), next: before});
		if (!loading)
			for (const n of nodes)
				radiosin(n);
		if (connected(parent))
			for (const n of nodes)
				inserted(n);
		else if (N.name(parent) === 'video' || N.name(parent) === 'audio')
			for (const n of nodes)	// (one not in a page has its tracks and sources too)
				if (N.name(n) === 'track' || N.name(n) === 'source')
					mediachanged(n);
	}
	return child;
}

function removenode(c) {
	const p = N.parent(c);
	if (!p)
		return;
	const was = connected(c);
	const prev = N.prev(c), next = N.next(c);
	watchon(p, c);
	takeout(c);
	mutated(p, 'childList', {removed: [c], prev, next});
	mirrorout(c, p);
	if (was)
		removed(c, p, next);
	else
		pictured(c, p, next);
}

let clearing = false;
function replaceall(parent, nodes) {
	const old = N.children(parent, false);
	const was = connected(parent);
	for (const c of old)
		optionout(c);
	clearing = true;	// (none is chosen for one that goes when all do)
	for (const c of old) {
		watchon(parent, c);
		takeout(c);
	}
	clearing = false;
	MIRROREDNOW.size && MIRROREDNOW.clear();
	for (const n of nodes)
		putin(parent, n, 0);
	optionsinall(nodes);
	for (const c of old)
		mirrorout(c, parent);
	if (readystate === 'loading')
		for (const n of nodes)
			SCRIPTADDED.add(n);
	if (old.length || nodes.length)
		mutated(parent, 'childList', {removed: old, added: nodes});
	if (was) {
		for (const c of old)
			removed(c, parent, 0);
		for (const n of nodes)
			inserted(n);
	}
}

// replaceChildren: one change to parent, whatever is put in it
function replacekids(parent, list) {
	const f = nodesof(list), c = idof(f), from = N.parent(c);
	mayinsert(parent, c, 0, 'all');	// (as though it had none)
	if (isfragment(c)) {
		const nodes = N.children(c, false);
		for (const n of nodes) {
			watchon(c, n);
			takeout(n);
		}
		if (nodes.length)
			mutated(c, 'childList', {removed: nodes});
		replaceall(parent, nodes);
		return;
	}
	if (from && from !== parent)
		removenode(c);
	replaceall(parent, [c]);
}
// the first of i's siblings one way that is not in list, 0 for none
function viable(i, list, step) {
	const s = new Set();
	for (const n of list)
		if (isnode(n))
			s.add(idof(n));
	for (i = step(i); i && s.has(i); )
		i = step(i);
	return i;
}
const CHILDNODE = {
	before(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const prev = viable(i, nodes, N.prev), f = nodesof(nodes);
		insertnode(p, f, prev ? N.next(prev) : N.first(p));
	},
	after(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const next = viable(i, nodes, N.next);
		insertnode(p, nodesof(nodes), next);
	},
	replaceWith(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const next = viable(i, nodes, N.next), f = nodesof(nodes);
		if (N.parent(i) === p)
			wrap(p).replaceChild(f, this);
		else
			insertnode(p, f, next);
	},
};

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
	const f = focused || (typeof navfrom === 'number' ? navfrom : 0);
	if (f)
		for (let p = f; p; p = N.parent(p))
			if (p === n) {
				navgone(n);
				break;
			}
	for (const it of ITERATORS)
		it._leaving(n);
	clearing || optionout(n);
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

// what a control's state was given by (value, checked, selected) and is
// no longer: an attribute as the page has it, not as the control is
const STATES = new Set(['value', 'checked', 'selected']);
function attrof(i, name) {
	if (STATES.has(name)) {
		const w = N.attr(i, '\u0000was-' + name);
		if (w !== null)
			return w === '' ? null : w.slice(1);
	}
	return N.attr(i, name);
}

function setattr(i, name, v) {
	const old = attrof(i, name);
	if (STATES.has(name) && N.attr(i, '\u0000was-' + name) !== null)
		N.setattr(i, '\u0000was-' + name, '=' + v);
	else
		N.setattr(i, name, v);
	if (name === 'style' && !moving && /transition|animation|content-visibility/i.test(v))
		maymove = true;
	if (LISTEDBY.has(name))
		ATTRGEN++;
	const of = name.charCodeAt(0) === 0 || NSATTRS || name.indexOf(':') > 0 ? keyparts(i, name) : null;
	mutated(i, 'attributes', {name: of ? of[2] : name, ns: of && of[0], old});
	attrchanged(i, name, old, v, of);
}

function delattr(i, name) {
	const old = attrof(i, name);
	if (old === null)
		return;
	const of = name.charCodeAt(0) === 0 || NSATTRS ? keyparts(i, name) : null;
	parted(i, name);
	if (STATES.has(name) && N.attr(i, '\u0000was-' + name) !== null)
		N.setattr(i, '\u0000was-' + name, '');
	else
		N.delattr(i, name);
	if (NSATTRS)
		N.delattr(i, '\0pre ' + name);
	if (name === 'disabled' && N.name(i) === 'link')
		N.setattr(i, '\0enabled', '');	// (explicitly enabled, HTML 4.2.4: an alternate sheet too)
	if (LISTEDBY.has(name))
		ATTRGEN++;
	mutated(i, 'attributes', {name: of ? of[2] : name, ns: of && of[0], old});
	attrchanged(i, name, old, null, of);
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
	if (k === ELEMENT && N.attr(i, '\0indeterminate') !== null)
		N.setattr(c, '\0indeterminate', '');
	if (NSATTRS && k === ELEMENT && N.attr(i, '\0anyns') !== null) {
		N.setattr(c, '\0anyns', '');
		for (let x = 0; x < a.length; x += 2) {
			const p = N.attr(i, '\0pre ' + a[x]);
			if (p !== null)
				N.setattr(c, '\0pre ' + a[x], p);
		}
	}
	if (k === ELEMENT && N.ns(i) === 0 && (N.name(i) === 'input' || N.name(i) === 'option'))
		for (const n of STATES) {	// (as it is now, and that it was changed: HTML 4.10.5's cloning steps)
			const w = N.attr(i, '\u0000was-' + n), v = N.attr(i, n);
			if (w === null)
				continue;
			N.setattr(c, '\u0000was-' + n, w);
			if (v !== null)
				N.setattr(c, n, v);
			else
				N.delattr(c, n);
		}
	// a script's copy has begun as the script has (HTML §4.12.1.1,
	// "already started" is cloned): it ran again when put in the
	// document, and a script that copied the document into itself
	// copied it again from each copy, until the heap was gone
	if (k === ELEMENT && scriptns(i) && N.name(i) === 'script' && STARTED.has(i))
		STARTED.add(c);
	if (deep || CHANGEDTEXT.size && CHANGEDTEXT.has(i))	// (a textarea's value is cloned with it)
		for (let ch = N.first(i); ch; ch = N.next(ch))
			N.insert(c, clone(ch, true), 0);
	const sr = k === ELEMENT && W[i] && W[i]._shadowroot;
	if (sr instanceof ShadowRoot && sr._clonable && !(W[c] && W[c]._shadowroot)) {
		const to = wrap(c).attachShadow({mode: sr._mode, delegatesFocus: sr._delegates, clonable: true, serializable: sr._serial, slotAssignment: sr._slots || 'named'});
		to._declared = sr._declared;
		for (const ch of N.children(idof(sr), false))
			N.insert(idof(to), clone(ch, true), 0);
	}
	if (deep && k === ELEMENT && TEMPLATES.has(i)) {
		const f = templatecontent(c);
		for (const ch of N.children(TEMPLATES.get(i), false))
			N.insert(f, clone(ch, true), 0);
	}
	return c;
}

// a node and what it holds have come into the document
// a select that takes one option has the last of those said to be selected:
// of those put in (under n), if there are any, else of all (HTML 4.10.7)
function oneselected(s, n) {
	if (N.attr(s, 'multiple') !== null)
		return;
	const on = select(s, 'option', true).filter((o) => N.attr(o, 'selected') !== null);
	if (on.length < 2)
		return;
	const fresh = n === s ? on : on.filter((o) => { for (; o && o !== s; o = N.parent(o)) if (o === n) return true; return false; });
	if (!fresh.length)
		return;
	const keep = fresh[fresh.length - 1];
	for (const o of on)
		if (o !== keep)
			unsetstate(o, 'selected');
	return true;
}
// for each of the nodes put in together: the last chosen of them all is
function optionsinall(nodes) {
	for (let k = nodes.length; --k >= 0; )
		if (optionsin(nodes[k]))
			return;
}
function optionsin(n) {
	if (N.kind(n) !== ELEMENT)
		return;
	const name = N.name(n);
	if (name !== 'option' && !N.first(n))
		return;
	for (let p = N.parent(n), k = 0; p && k < 8; p = N.parent(p), k++)
		if (N.name(p) === 'select') {
			if (name === 'option' || N.descendants(n, 'name', 'option').length) {
				N.attr(p, '\u0000none') !== null && N.delattr(p, '\u0000none');
				W[p] && selectnumbers(N.descendants(p, 'name', 'option').length);
				return oneselected(p, n);
			}
			return;
		}
}

function inserted(n) {
	const into = N.parent(n);
	if (into && N.name(into) === 'script' && N.kind(into) === ELEMENT && scriptns(into) && !STARTED.has(into))
		scriptinserted(into);	// (it has text now)
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	const els = N.kind(n) === ELEMENT ? [n] : [];
	for (const e of N.descendants(n, 'name', '*'))
		els.push(e);
	pictured(n, N.parent(n), N.next(n));
	for (const e of els) {
		const name = N.name(e);
		if (name === 'script' && scriptns(e))
			scriptinserted(e);
		else if ((name === 'img' && N.ns(e) === 0 || name === 'image' && N.ns(e) === 1 || name === 'input' && N.attr(e, 'src') !== null && lowtype(e) === 'image') && !loading)
			!IMGTOLD.has(e) && imgwait(e);	// (one that has been told of stays as it is where it is moved)
		else if (FRAMES.includes(name) && N.ns(e) === 0 && !loading)
			framewait(e);
		else if ((name === 'video' || name === 'audio' || name === 'source' || name === 'track') && N.ns(e) === 0)
			mediachanged(e);
		else if (name === 'link' && N.ns(e) === 0 && !loading)
			linkwait(e, true);
		else if (name === 'style' && !loading)
			stylewait(e);
		else if (name === 'details' && N.ns(e) === 0)
			detailsin(e);
		else if ((name === 'option' && mirrors || name === 'selectedcontent') && N.ns(e) === 0)
			mirrorin(e, name);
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

function removed(n, p, next) {
	pictured(n, p, next);
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	if (N.name(n) === 'track' && N.ns(n) === 0)
		trackout(n);
	const els = [n, ...N.descendants(n, 'name', '*')];
	if (toplayers)
		for (const e of els)
			if (N.kind(e) === ELEMENT) {	// out of the top layer (HTML §4.11.4, §6.12)
				if (N.name(e) === 'dialog' && N.attr(e, '\0modal') !== null)
					N.delattr(e, '\0modal');
				if (popshowing(e))
					hidepopover(e, false, false, false, null, true);
			}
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

let MOSEQ = 0;
// what observes the ancestors of a node about to be taken out goes on
// observing it until its observers are next told (DOM 4.3.3's transient
// registered observers)
function watchon(p, n) {
	if (OBSERVERS.length === 0)
		return;
	for (; p; p = N.parent(p))
		for (const o of OBSERVED.get(p) || [])
			if (o.options.subtree && !(OBSERVED.get(n) || []).some((x) => x.of === (o.of || o))) {
				observes({observer: o.observer, target: n, options: o.options, of: o.of || o});
				tell(o.observer);
			}
}
function observes(e) {
	OBSERVERS.push(e);
	const l = OBSERVED.get(e.target);
	if (l)
		l.push(e);
	else
		OBSERVED.set(e.target, [e]);
}
function unobserve(gone) {
	for (let k = OBSERVERS.length - 1; k >= 0; k--)
		if (gone(OBSERVERS[k])) {
			const e = OBSERVERS[k], l = OBSERVED.get(e.target).filter((x) => x !== e);
			if (l.length)
				OBSERVED.set(e.target, l);
			else
				OBSERVED.delete(e.target);
			OBSERVERS.splice(k, 1);
		}
}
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
	if (type !== 'attributes' && !sheetwrites) {
		const st = type === 'characterData' ? N.parent(i) : i;
		if (st && N.kind(st) === ELEMENT && N.name(st) === 'style') {	// (its sheet is another now, HTML 4.2.6)
			const sh = SHEETS.get(st);
			if (sh && !DIRTYSHEETS.has(sh)) {
				sh._owner = 0;
				SHEETS.delete(st);
			}
			if (!loading && connected(st))
				stylewait(st);
		}
	}
	if (type === 'childList' && (SELECTION && SELECTION.rangeCount || HIGHLIGHTS && HIGHLIGHTS.size))
		retellranges();
	if (OBSERVERS.length === 0)
		return;
	let rec = null;
	const told = new Map();	// observer -> its record: one, whatever its registrations
	for (let p = i; p; p = N.parent(p)) {
		const l = OBSERVED.get(p);
		if (!l)
			continue;
		for (const o of l) {
			if (p !== i && !o.options.subtree)
				continue;
			const opt = o.options;
			if (type === 'attributes' && (!opt.attributes || opt.attributeFilter && (f.ns || !opt.attributeFilter.includes(f.name))))
				continue;
			if (type === 'characterData' && !opt.characterData)
				continue;
			if (type === 'childList' && !opt.childList)
				continue;
			if (!rec)
				rec = {type, target: wrap(i), addedNodes: new NodeList(KEY, (f.added || []).map(wrap)),
					removedNodes: new NodeList(KEY, (f.removed || []).map(wrap)),
					previousSibling: wrap(f.prev || 0), nextSibling: wrap(f.next || 0),
					attributeName: type === 'attributes' ? f.name : null, attributeNamespace: type === 'attributes' ? f.ns || null : null,
					oldValue: null};
			let r = told.get(o.observer);
			if (!r) {
				told.set(o.observer, r = new MutationRecord(KEY, rec));
				o.observer._records.push(r);
			}
			if (type === 'attributes' && opt.attributeOldValue || type === 'characterData' && opt.characterDataOldValue)
				r.oldValue = f.old;
			tell(o.observer);
		}
	}
}

const TOTELL = new Set();	// observers with something to hear, or whose watch on what was taken out is to end
function tell(mo) {
	TOTELL.add(mo);
	if (!mopending) {
		mopending = true;
		queueMicrotask(deliver);
	}
}
function deliver() {
	mopending = false;
	const l = [...TOTELL].sort((a, b) => a._seq - b._seq);
	TOTELL.clear();
	for (const mo of l) {
		unobserve((e) => e.of && e.observer === mo);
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
		hidden(this, {_callback: callback, _records: [], _seq: ++MOSEQ});
	}
	observe(target, options = {}) {
		const t = nodeid(target);
		const o = Object.assign({}, options);
		if (o.attributes === undefined && (o.attributeOldValue !== undefined || o.attributeFilter !== undefined))
			o.attributes = true;
		if (o.characterData === undefined && o.characterDataOldValue !== undefined)
			o.characterData = true;
		if (o.attributeFilter !== undefined)
			o.attributeFilter = [...o.attributeFilter].map(str);
		if (!o.attributes && (o.attributeOldValue || o.attributeFilter) || !o.characterData && o.characterDataOldValue)
			throw new TypeError("Failed to execute 'observe' on 'MutationObserver': The options object asks for the old value, or a filter, of what it says is not observed.");
		if (!o.childList && !o.attributes && !o.characterData)
			throw new TypeError("Failed to execute 'observe' on 'MutationObserver': The options object must set at least one of 'attributes', 'characterData', or 'childList' to true.");
		for (const e of OBSERVERS)
			if (e.observer === this && e.target === t && !e.of) {
				unobserve((x) => x.of === e);
				e.options = o;
				return;
			}
		observes({observer: this, target: t, options: o});
	}
	disconnect() {
		unobserve((e) => e.observer === this);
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
}
for (const k of ['entries', 'keys', 'values', 'forEach'])	// (arrays' own: Web IDL 3.7.9)
	defineProperty(NodeList.prototype, k, {value: Array.prototype[k], writable: true, enumerable: true, configurable: true});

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
		if ((name = str(name)) === '')
			return null;
		for (let k = 0; k < this._n; k++)
			if (this[k].id === name || this[k].getAttribute('name') === name && N.ns(idof(this[k])) === 0)
				return this[k];
		return null;
	}
}
for (const C of [NodeList, HTMLCollection])
	defineProperty(C.prototype, Symbol.iterator, {value: Array.prototype.values, writable: true, configurable: true});

// A live collection (DOM 4.2.10): an array of what fn lists, asked again
// when the tree has changed since, or an attribute one goes by.  One
// object for each of an element's, however often it is asked for.
let TREEGEN = 0, ATTRGEN = 0;
for (const k of ['insert', 'remove']) {
	const f = N[k];
	N[k] = k === 'insert' ? (a, b, c) => { TREEGEN++; return f(a, b, c); } : (a) => { TREEGEN++; return f(a); };
}
const LISTEDBY = new Set(['class', 'name', 'id', 'href', 'form', 'type', 'for']);
const indexed = (k) => {	// the index k is, -1 for none
	if (typeof k !== 'string')
		return -1;
	const c = k.charCodeAt(0);
	return c >= 48 && c <= 57 && String(k >>> 0) === k ? k >>> 0 : -1;
};
class Live {
	constructor(fn, gen, named, put) {
		this.fn = fn;
		this.gen = gen;
		this.named = named;
		this.put = put;
		this.at = -1;
		this.l = null;
	}
	ids() {
		const g = this.gen();
		if (g !== this.at) {
			this.at = g;
			this.l = this.fn();
		}
		return this.l;
	}
	get(t, k, r) {
		const n = indexed(k);
		if (n >= 0) {
			const i = this.ids()[n];
			return i === undefined ? undefined : wrap(i);
		}
		if (k === 'length' || k === '_n')
			return this.ids().length;
		if (this.named && typeof k === 'string' && !(k in t))
			return this.named(k) ?? undefined;
		return Reflect.get(t, k, r);
	}
	has(t, k) {
		const n = indexed(k);
		return n >= 0 ? n < this.ids().length : k in t || typeof k === 'string' && !!this.named && this.named(k) != null;
	}
	names() {
		const r = new Set();
		if (this.named)
			for (const i of this.ids())
				for (const v of [N.attr(i, 'id'), N.ns(i) === 0 ? N.attr(i, 'name') : null])
					if (v)
						r.add(v);
		return r;
	}
	ownKeys(t) {
		const r = this.ids().map((i, k) => String(k)), own = Reflect.ownKeys(t);
		for (const v of this.names())
			if (indexed(v) < 0 && !own.includes(v))
				r.push(v);
		return [...r, ...own];
	}
	getOwnPropertyDescriptor(t, k) {
		const n = indexed(k);
		if (n >= 0) {
			const i = this.ids()[n];
			return i === undefined ? undefined : {value: wrap(i), writable: false, enumerable: true, configurable: true};
		}
		const d = Reflect.getOwnPropertyDescriptor(t, k);
		if (d || typeof k !== 'string' || !this.named || k in t)
			return d;
		const v = this.named(k);
		return v == null ? undefined : {value: v, writable: false, enumerable: false, configurable: true};
	}
	set(t, k, v, r) {
		const n = indexed(k);
		if (n >= 0)
			return this.put ? (this.put(n, v), true) : false;
		if (this.named && typeof k === 'string' && !(k in t) && this.named(k) != null)
			return false;
		return Reflect.set(t, k, v, r);
	}
	defineProperty(t, k, d) {
		return indexed(k) < 0 && !(this.named && typeof k === 'string' && !(k in t) && this.named(k) != null) && Reflect.defineProperty(t, k, d);
	}
	deleteProperty(t, k) {
		const n = indexed(k);
		if (n >= 0)
			return n >= this.ids().length;
		return !(this.named && typeof k === 'string' && !(k in t) && this.named(k) != null) && Reflect.deleteProperty(t, k);
	}
}
const LIVES = new WeakMap();
const bytree = () => TREEGEN, byattrs = () => TREEGEN + ATTRGEN, byany = () => N.gen();
const LIVEOF = new WeakMap();	// the Live of each
function live(owner, key, fn, {C = HTMLCollection, gen = bytree, named, put} = {}) {
	let m = LIVES.get(owner);
	if (!m)
		LIVES.set(owner, m = new Map());
	let p = m.get(key);
	if (!p) {
		const t = Object.create(C.prototype), h = new Live(fn, gen, null, put);
		if (named !== undefined)
			h.named = named;
		else if (C !== NodeList)
			h.named = (name) => {	// (the first of that id, or of that name)
				const i = name === '' ? undefined : h.ids().find((x) => N.attr(x, 'id') === name || N.ns(x) === 0 && N.attr(x, 'name') === name);
				return i === undefined ? null : wrap(i);
			};
		m.set(key, p = new Proxy(t, h));
		LIVEOF.set(p, h);
	}
	return p;
}

function collection(ids) {
	return new HTMLCollection(KEY, ids.map(wrap));
}

const LINKTYPES = ' alternate apple-touch-icon apple-touch-icon-precomposed canonical compression-dictionary dns-prefetch expect icon manifest modulepreload next preconnect prefetch preload prerender stylesheet ';
const KNOWNTOKENS = {
	rel: ' noopener noreferrer opener ',
	blocking: ' render ',
	sandbox: ' allow-downloads allow-forms allow-modals allow-orientation-lock allow-pointer-lock allow-popups allow-popups-to-escape-sandbox ' +
		'allow-presentation allow-same-origin allow-scripts allow-storage-access-by-user-activation allow-top-navigation ' +
		'allow-top-navigation-by-user-activation allow-top-navigation-to-custom-protocols ',
	allow: '',
	controlslist: ' nodownload nofullscreen noplaybackrate noremoteplayback ',
};
class DOMTokenList {
	constructor(key, el, attr) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_el: el, _attr: attr, _n: 0, _was: null});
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
	_now() {	// (filled again if the attribute is not as it was)
		if (N.attr(this._el, this._attr) !== this._was)
			this._fill();
	}
	_fill() {
		this._was = N.attr(this._el, this._attr);
		for (let k = 0; k < this._n; k++)
			delete this[k];
		const t = this._tokens();
		for (let k = 0; k < t.length; k++)
			defineProperty(this, k, {value: t[k], enumerable: true, configurable: true});
		this._n = t.length;
		return t;
	}
	_set(t) {
		if (!t.length && N.attr(this._el, this._attr) === null)
			return;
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
		if (str(a) === '' || str(b) === '')
			throw domerr('SyntaxError', 'The token provided must not be empty.');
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
	supports(v) {
		const known = this._attr === 'rel' && N.name(this._el) === 'link' ? LINKTYPES : KNOWNTOKENS[this._attr];
		if (!known)
			throw new TypeError("Failed to execute 'supports' on 'DOMTokenList': DOMTokenList has no supported tokens.");
		return known.includes(' ' + lowascii(str(v)) + ' ');
	}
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

// An attribute as a node (DOM 4.9.2).  Of an element (_el) it is the
// attribute the tree keeps under _key; of none it has its own value.
// The element has one for each attribute asked for, the same each time.
class AttrNode {
	constructor(key, el, k, ns, pre, local, doc) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_el: el, _key: k, _ns: ns, _pre: pre, _local: local, _v: '', _doc: doc});
	}
	get name() { return this._pre === null ? this._local : this._pre + ':' + this._local; }
	get localName() { return this._local; }
	get nodeName() { return this.name; }
	get namespaceURI() { return this._ns; }
	get prefix() { return this._pre; }
	get specified() { return true; }
	get nodeType() { return 2; }
	get ownerElement() { return wrap(this._el); }
	get ownerDocument() { return this._el ? docof(this._el) : this._doc; }
	get value() { return this._el ? attrof(this._el, this._key) ?? '' : this._v; }
	set value(v) {
		if (this._el)
			setattr(this._el, this._key, str(v));
		else
			this._v = str(v);
	}
	get nodeValue() { return this.value; }
	set nodeValue(v) { this.value = v === null ? '' : v; }
	get textContent() { return this.value; }
	set textContent(v) { this.value = v === null ? '' : v; }
	get parentNode() { return null; }
	get parentElement() { return null; }
	get firstChild() { return null; }
	get lastChild() { return null; }
	get nextSibling() { return null; }
	get previousSibling() { return null; }
	get childNodes() { return new NodeList(KEY, []); }
	get isConnected() { return false; }
	hasChildNodes() { return false; }
	getRootNode() { return this; }
	contains(n) { return n === this; }
	normalize() {}
	lookupNamespaceURI(p) { return this._el ? wrap(this._el).lookupNamespaceURI(p) : null; }
	lookupPrefix(ns) { return this._el ? wrap(this._el).lookupPrefix(ns) : null; }
	isDefaultNamespace(ns) { return this._el ? wrap(this._el).isDefaultNamespace(ns) : !ns; }
	cloneNode() {
		const a = looseattr(this.ownerDocument, this._ns, this._pre, this._local);
		a._v = this.value;
		return a;
	}
	isEqualNode(n) {
		return n instanceof AttrNode && n._ns === this._ns && n._local === this._local && n.value === this.value;
	}
	appendChild() { throw domerr('HierarchyRequestError', 'An attribute has no children.'); }
	insertBefore() { throw domerr('HierarchyRequestError', 'An attribute has no children.'); }
}
Object.setPrototypeOf(AttrNode.prototype, Attr.prototype);
// an attribute no element has: a script made it
const looseattr = (doc, ns, pre, local) => new AttrNode(KEY, 0, null, ns, pre, local, doc);

// An attribute's key is what the tree keeps it under: its name; or, in
// a namespace HTML, SVG and MathML have no use for, foreignattr's,
// which no page can give.  A prefix a script gave is kept beside it
// ('\0pre ' and the key), once there is any (NSATTRS).
let NSATTRS = false;
const XLINKNS = 'http://www.w3.org/1999/xlink';
const ATTRNODES = new Map();	// element -> key -> its AttrNode
function keyparts(i, k) {	// [namespace, prefix, local name]
	const p = NSATTRS ? N.attr(i, '\0pre ' + k) : null;
	if (k.charCodeAt(0) === 0) {
		const sp = k.lastIndexOf(' ');
		return [k.slice(4, sp), p, k.slice(sp + 1)];
	}
	if (p === null && N.ns(i) === 0 && !docof(i)._xml)
		return [null, null, k];
	const c = k.indexOf(':'), pre = c < 0 ? null : k.slice(0, c);
	const ns = k === 'xmlns' || pre === 'xmlns' ? XMLNSNS : pre === 'xml' ? XMLNS : pre === 'xlink' ? XLINKNS : null;
	return ns === null ? [null, null, k] : [ns, p === null ? pre : p || null, k.slice(c + 1)];
}
const keyname = (i, k) => {
	if (k.charCodeAt(0) !== 0 && !NSATTRS)
		return k;
	const [, pre, local] = keyparts(i, k);
	return pre === null ? local : pre + ':' + local;
};
function attrkeys(i) {
	const a = N.attrs(i), r = [];
	for (let k = 0; k < a.length; k += 2)
		r.push(a[k]);
	return r;
}
// the key of the first attribute with a qualified name; the name if none
function qkey(i, name) {
	if (!NSATTRS || N.attr(i, '\0anyns') === null)
		return name;
	return attrkeys(i).find((k) => keyname(i, k) === name) ?? name + '\0';
}
// the key of the one with a namespace and local name, null if none
function nskey(i, ns, local) {
	const k = nsattr(ns, local);
	return attrof(i, k) !== null && keyparts(i, k)[0] === ns ? k : null;
}
const nsof = (ns) => ns === null || ns === undefined || ns === '' ? null : str(ns);
// attribute k is to be made with a prefix
function newprefix(i, k, ns, pre) {
	if (ns === null)
		return;
	const c = k.indexOf(':');
	if (k.charCodeAt(0) !== 0 && N.ns(i) !== 0 && pre === (c < 0 ? null : k.slice(0, c)))
		return;	// (as the parser has it)
	NSATTRS = true;
	N.setattr(i, '\0anyns', '');
	if (pre !== null || k.charCodeAt(0) !== 0)
		N.setattr(i, '\0pre ' + k, pre ?? '');
}
function attrnode(i, k) {
	let m = ATTRNODES.get(i);
	if (!m)
		ATTRNODES.set(i, m = new Map());
	let a = m.get(k);
	if (!a)
		m.set(k, a = new AttrNode(KEY, i, k, ...keyparts(i, k), null));
	return a;
}
// attribute k of element i is to go, or another node to take its place
function parted(i, k) {
	const m = ATTRNODES.get(i), a = m && m.get(k);
	if (!a)
		return;
	const v = a.value;
	hidden(a, {_doc: docof(i), _el: 0});
	a._v = v;
	m.delete(k);
	if (!m.size)
		ATTRNODES.delete(i);
}
function putattrnode(i, a) {
	if (!(a instanceof AttrNode))
		throw new TypeError("parameter 1 is not of type 'Attr'.");
	if (a._el === i)
		return a;
	if (a._el)
		throw domerr('InUseAttributeError', 'The node provided is an attribute node that is already an attribute of another Element; attribute nodes must be explicitly cloned.');
	let k = nskey(i, a._ns, a._local), old = null;
	if (k !== null) {
		old = attrnode(i, k);
		parted(i, k);
		N.delattr(i, '\0pre ' + k);
	} else
		k = nsattr(a._ns, a._local);
	newprefix(i, k, a._ns, a._pre);
	setattr(i, k, a._v);
	a._el = i;
	a._key = k;
	if (!ATTRNODES.has(i))
		ATTRNODES.set(i, new Map());
	ATTRNODES.get(i).set(k, a);
	return old;
}

class NamedNodeMap {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get length() { return attrkeys(MAPOF.get(this)).length; }
	item(k) { const l = attrkeys(MAPOF.get(this)); k >>>= 0; return k < l.length ? attrnode(MAPOF.get(this), l[k]) : null; }
	getNamedItem(name) {
		const i = MAPOF.get(this), k = qkey(i, attrname(i, name));
		return attrof(i, k) === null ? null : attrnode(i, k);
	}
	getNamedItemNS(ns, name) {
		const k = nskey(MAPOF.get(this), nsof(ns), str(name));
		return k === null ? null : attrnode(MAPOF.get(this), k);
	}
	setNamedItem(a) { return putattrnode(MAPOF.get(this), a); }
	setNamedItemNS(a) { return putattrnode(MAPOF.get(this), a); }
	removeNamedItem(name) { return this._drop(this.getNamedItem(name)); }
	removeNamedItemNS(ns, name) { return this._drop(this.getNamedItemNS(ns, name)); }
}
hidden(NamedNodeMap.prototype, {_drop(a) {
	if (!a)
		throw domerr('NotFoundError', 'No item with that name was found.');
	delattr(MAPOF.get(this), a._key);
	return a;
}});
defineProperty(NamedNodeMap.prototype, Symbol.iterator, {value: Array.prototype[Symbol.iterator], writable: true, configurable: true});
class Attrs {	// a NamedNodeMap's properties: the attributes by place, and by name unless the name is its own
	constructor(i) { this.i = i; }
	at(t, k) {
		const n = indexed(k);
		if (n >= 0) {
			const key = attrkeys(this.i)[n];
			return key === undefined ? null : attrnode(this.i, key);
		}
		if (typeof k !== 'string' || k in t || N.ns(this.i) === 0 && /[A-Z]/.test(k) && !docof(this.i)._xml)
			return null;
		const key = qkey(this.i, k);
		return attrof(this.i, key) === null ? null : attrnode(this.i, key);
	}
	get(t, k, r) { return this.at(t, k) ?? Reflect.get(t, k, r); }
	has(t, k) { return k in t || this.at(t, k) !== null; }
	ownKeys(t) {
		const l = attrkeys(this.i), r = l.map((x, n) => String(n)), html = N.ns(this.i) === 0 && !docof(this.i)._xml;
		const names = new Set();
		for (const k of l) {
			const n = keyname(this.i, k);
			if (indexed(n) < 0 && !(n in t) && !(html && /[A-Z]/.test(n)))
				names.add(n);
		}
		return [...r, ...names, ...Reflect.ownKeys(t)];
	}
	getOwnPropertyDescriptor(t, k) {
		const a = this.at(t, k);
		return a ? {value: a, writable: false, enumerable: indexed(k) >= 0, configurable: true} : Reflect.getOwnPropertyDescriptor(t, k);
	}
	set(t, k, v, r) { return this.at(t, k) === null && indexed(k) < 0 && Reflect.set(t, k, v, r); }
	defineProperty(t, k, d) { return this.at(t, k) === null && indexed(k) < 0 && Reflect.defineProperty(t, k, d); }
	deleteProperty(t, k) { return this.at(t, k) === null && Reflect.deleteProperty(t, k); }
}
const ATTRMAPS = new WeakMap(), MAPOF = new WeakMap();	// element -> its map, map -> its element's number
function attrmap(el) {
	let m = ATTRMAPS.get(el);
	if (!m) {
		const t = Object.create(NamedNodeMap.prototype);
		ATTRMAPS.set(el, m = new Proxy(t, new Attrs(idof(el))));
		MAPOF.set(m, idof(el));
	}
	return m;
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
	if (ns === XLINKNS)
		return 'xlink:' + name;
	if (ns === XMLNSNS)
		return name === 'xmlns' ? name : 'xmlns:' + name;
	return foreignns(ns) ? foreignattr(ns, name) : name;
}
// an attribute in a namespace HTML, SVG and MathML have no use for is
// not the one of that name with none: kept under a name no page can give
const foreignns = (ns) => typeof ns === 'string' && ns !== '' && ns !== XMLNS && ns !== 'http://www.w3.org/1999/xlink' && ns !== 'http://www.w3.org/2000/xmlns/';
const foreignattr = (ns, name) => '\0ns ' + ns + ' ' + name;

function attrname(el, name) {
	name = str(name);
	return N.ns(el) === 0 && !(otherdocs && docof(el)._xml) && !N.xml ? lower(name) : name;
}

// an element's box on the page as shown: [shown, x, y, width, height],
// N.box's unless it or what it is in is transformed (shown is 2)
// whether an svg's element, or what it is in, has display: none
function shownnot(el) {
	for (; el && N.ns(idof(el)) === 1; el = el.parentElement)
		if (N.computed(idof(el), 'display') === 'none')
			return true;
	return false;
}
function seenbox(i) {
	const b = N.box(i);
	if ((b[0] & 3) !== 2)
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
	get classList() { return tokenlist(this, 'class'); }
	set classList(v) { setattr(idof(this), 'class', str(v)); }
	get part() { return tokenlist(this, 'part'); }
	set part(v) { setattr(idof(this), 'part', str(v)); }
	get slot() { return N.attr(idof(this), 'slot') || ''; }
	set slot(v) { setattr(idof(this), 'slot', str(v)); }
	getAttribute(name) { const i = idof(this); return attrof(i, qkey(i, attrname(i, name))); }
	getAttributeNS(ns, name) { const i = idof(this), k = nskey(i, nsof(ns), str(name)); return k === null ? null : attrof(i, k); }
	setAttribute(name, v) {
		const i = idof(this);
		name = attrname(i, name);
		if (!ATTRNAME.test(name))
			throw badname(name);
		v = str(v);
		const k = qkey(i, name);
		setattr(i, k.endsWith('\0') ? name : k, v);
	}
	setAttributeNS(ns, name, v) {
		const i = idof(this), [n, pre, local] = qualified(ns, name, ATTRNAME);
		v = str(v);
		if (n === XMLNS && local === 'lang' && N.ns(i) === 0)
			N.setattr(i, '\u0000xmllang', v);	// (one written in HTML is not this: style's xmllang)
		const k = nsattr(n, local);
		if (attrof(i, k) === null)
			newprefix(i, k, n, pre);
		setattr(i, k, v);
	}
	removeAttribute(name) { const i = idof(this); delattr(i, qkey(i, attrname(i, name))); }
	removeAttributeNS(ns, name) {
		const i = idof(this), k = nskey(i, nsof(ns), str(name));
		if (ns === XMLNS && str(name) === 'lang')
			N.delattr(i, '\u0000xmllang');
		if (k !== null)
			delattr(i, k);
	}
	hasAttribute(name) { const i = idof(this); return attrof(i, qkey(i, attrname(i, name))) !== null; }
	hasAttributeNS(ns, name) { return nskey(idof(this), nsof(ns), str(name)) !== null; }
	hasAttributes() { return N.attrs(idof(this)).length > 0; }
	toggleAttribute(name, force) {
		const i = idof(this);
		name = attrname(i, name);
		if (!ATTRNAME.test(name))
			throw badname(name);
		const k = qkey(i, name);
		const has = attrof(i, k) !== null;
		if (has && force !== true) {
			if (force === undefined || !force)
				delattr(i, k);
			return false;
		}
		if (!has && (force === undefined || force))
			setattr(i, name, '');
		return has || force === undefined || !!force;
	}
	getAttributeNames() { const i = idof(this); return attrkeys(i).map((k) => keyname(i, k)); }
	getAttributeNodeNS(ns, name) { return this.attributes.getNamedItemNS(ns, name); }
	setAttributeNode(a) { return putattrnode(idof(this), a); }
	setAttributeNodeNS(a) { return putattrnode(idof(this), a); }
	removeAttributeNode(a) {
		if (!(a instanceof AttrNode))
			throw new TypeError("parameter 1 is not of type 'Attr'.");
		if (a._el !== idof(this))
			throw domerr('NotFoundError', 'The node provided is owned by another element.');
		delattr(a._el, a._key);
		return a;
	}
	get attributes() { return attrmap(this); }
	getAttributeNode(name) { return this.attributes.getNamedItem(name); }
	get children() { const i = idof(this); return live(this, 'children', () => N.children(i, true)); }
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
	get innerHTML() { const i = idof(this); return isxml(i) ? N.children(templateholder(i), false).map((c) => xmltext(c)).join('') : N.markup(i, false, scriptless(i)); }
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
			const l = N.parse(v, true).slice(1).filter((n) => n);
			started(l);
			replaceall(i, l);
			return;
		}
		replaceall(templateholder(i), fragparse(v, i));
	}
	get outerHTML() { const i = idof(this); return isxml(i) ? xmltext(i) : N.markup(i, true, scriptless(i)); }
	set outerHTML(v) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const f = N.create(DOCUMENT, '', 0);
		for (const n of fragparse(str(v), p))
			N.insert(f, n, 0);
		insertnode(p, wrap(f), N.next(i), i);
	}
	insertAdjacentHTML(where, html) {
		const f = N.create(DOCUMENT, '', 0), i = idof(this), at = lower(str(where));
		const out = at === 'beforebegin' || at === 'afterend';
		if (out && !(N.parent(i) && N.kind(N.parent(i)) === ELEMENT))
			throw domerr('NoModificationAllowedError', 'The element has no parent.');
		if (!out && at !== 'afterbegin' && at !== 'beforeend')
			throw domerr('SyntaxError', "The value provided ('" + where + "') is not one of 'beforeBegin', 'afterBegin', 'beforeEnd', or 'afterEnd'.");
		for (const n of fragparse(str(html), out ? N.parent(i) : i))
			N.insert(f, n, 0);
		adjacent(this, where, wrap(f));
	}
	insertAdjacentElement(where, el) { return adjacent(this, where, el); }
	insertAdjacentText(where, text) { adjacent(this, where, document.createTextNode(text)); }
	querySelector(sel) { return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	matches(sel) { return matches(idof(this), sel); }
	pseudo(type) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'pseudo' on 'Element': 1 argument required, but only 0 present.");
		return pseudoel(this, this, type);
	}
	webkitMatchesSelector(sel) { return matches(idof(this), sel); }
	msMatchesSelector(sel) { return matches(idof(this), sel); }
	closest(sel) {
		const i = idof(this);
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if (matches(p, sel, i))
				return wrap(p);
		return null;
	}
	getElementsByTagName(name) { const i = idof(this); name = str(name); return live(this, 'tag ' + name, () => bytag(i, name)); }
	getElementsByTagNameNS(ns, name) { return bytagns(idof(this), ns, name); }
	getElementsByClassName(names) { const i = idof(this); names = str(names); return live(this, 'class ' + names, () => N.descendants(i, N.quirks && !(otherdocs && docof(i) !== document) ? 'classq' : 'class', names), {gen: byattrs}); }
	remove() { removenode(idof(this)); }
	before(...nodes) { CHILDNODE.before.apply(this, nodes); }
	after(...nodes) { CHILDNODE.after.apply(this, nodes); }
	replaceWith(...nodes) { CHILDNODE.replaceWith.apply(this, nodes); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
	getBoundingClientRect() {
		const [shown, x, y, w, h] = seenbox(idof(this));
		const [, , sx, sy] = N.viewport();
		return shown ? new DOMRect(x - sx, y - sy, w, h) : new DOMRect(0, 0, 0, 0);
	}
	getClientRects() {
		// a box each: an inline element's are its lines'; none in what is drawn only where it is asked for
		if (N.ns(idof(this)) === 1 && this.closest('clipPath, mask, marker, pattern, defs, symbol, linearGradient, radialGradient, filter') || shownnot(this))
			return [];
		const b = seenbox(idof(this)), r = (b[0] & 3) === 2 ? b.slice(1) : N.rects(idof(this)), a = [];
		const [, , sx, sy] = N.viewport();
		for (let k = 0; k + 3 < r.length; k += 4)
			a.push(new DOMRect(r[k] - sx, r[k + 1] - sy, r[k + 2], r[k + 3]));
		if (!a.length && this.isConnected && N.computed(idof(this), 'display') === 'inline' && !this.firstChild) {
			// an inline box with nothing in it has a box still, of no size where it would be
			const p = this.previousElementSibling || this.parentElement, q = p && p.getBoundingClientRect();
			a.push(q ? new DOMRect(p === this.parentElement ? q.left : q.right, q.top, 0, 0) : new DOMRect(0, 0, 0, 0));
		}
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
			return scrolledview()[3];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[1] : 0;
	}
	set scrollTop(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			scrollgo(0, N.viewport()[2], +v | 0);
			return;
		}
		const s = N.elscroll(i, 0, 0, false);
		if (s)
			scrollgo(i, s[0], scrollnum(v));
	}
	get scrollLeft() {
		const i = idof(this);
		if (isviewportel(i))
			return scrolledview()[2];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[0] : 0;
	}
	set scrollLeft(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			scrollgo(0, scrollnum(v), N.viewport()[3]);
			return;
		}
		const s = N.elscroll(i, 0, 0, false);
		if (s)
			scrollgo(i, scrollnum(v), s[1]);
	}
	scrollIntoView(o = true) { return promised(() => scrollinto(idof(this), o)); }
	scrollIntoViewIfNeeded(centre = true) { scrollinto(idof(this), centre ? {block: 'center', inline: 'center'} : {block: 'nearest'}, true); }
	// scroll(x, y), scroll({left, top}); scrollBy the same, from where it is
	scroll(...a) { return promised(() => elscrollto(this, a, false)); }
	scrollTo(...a) { return promised(() => elscrollto(this, a, false)); }
	scrollBy(...a) { return promised(() => elscrollto(this, a, true)); }
	get currentCSSZoom() {	// (1 where it is not shown)
		let z = 1;
		if (N.box(idof(this))[0])
			for (let e = this; e instanceof Element; e = e.assignedSlot || e.parentElement || e.parentNode && e.parentNode._host)
				z *= +N.computed(idof(e), 'zoom') || 1;
		return z;
	}
	attachShadow(init) {
		if (arguments.length === 0 || init === null || typeof init !== 'object' && typeof init !== 'function' && init !== undefined)
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': 1 argument required, but only " + arguments.length + ' present, or it is no ShadowRootInit.');
		const mode = init && init.mode, slots = init && init.slotAssignment !== undefined ? str(init.slotAssignment) : 'named';
		if (mode === undefined || !['open', 'closed'].includes(str(mode)))
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': Failed to read the 'mode' property from 'ShadowRootInit': " + (mode === undefined ? 'Required member is undefined.' : "The provided value '" + str(mode) + "' is not a valid enum value of type ShadowRootMode."));
		if (!['named', 'manual'].includes(slots))
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': Failed to read the 'slotAssignment' property from 'ShadowRootInit': The provided value '" + slots + "' is not a valid enum value of type SlotAssignmentMode.");
		const nm = N.name(idof(this));
		if (N.ns(idof(this)) !== 0 || !(SHADOWHOSTS.has(nm) || nm.includes('-')))
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': This element does not support attachShadow");
		if (this._shadowroot && this._shadowroot._declared && this._shadowroot._mode === str(mode)) {	// (its declarative one is the script's to fill)
			this._shadowroot._declared = false;
			replaceall(idof(this._shadowroot), []);
			return this._shadowroot;
		}
		if (this._shadowroot)
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': Shadow root cannot be created on a host which already hosts a shadow tree.");
		const f = N.create(DOCUMENT, '', 0);
		const sr = wrap(f);
		Object.setPrototypeOf(sr, ShadowRoot.prototype);
		hidden(sr, {_host: this, _mode: str(mode), _delegates: !!init.delegatesFocus, _slots: slots, _clonable: !!init.clonable, _serial: !!init.serializable, _declared: false});
		hidden(this, {_shadowroot: sr});
		if (sr._mode === 'open')
			hidden(this, {_shadow: sr});
		N.attachshadow(idof(this), f);
		SHADOWS.push(sr);
		return sr;
	}
	get shadowRoot() { return this._shadow || null; }
	get assignedSlot() { return assignedslotof(idof(this)); }
	// (the page's view, not the screen: an element that fills the window it is in)
	requestFullscreen() {
		if (!this.isConnected)
			return Promise.reject(new TypeError("Failed to execute 'requestFullscreen' on 'Element': Element is not in a document."));
		const i = idof(this);
		if (popshowing(i) || N.name(i) === 'dialog' && N.ns(i) === 0) {
			fire(this, 'fullscreenerror', {bubbles: true, composed: true});
			return Promise.reject(new TypeError("Failed to execute 'requestFullscreen' on 'Element': it is a dialog, or a popover that is showing."));
		}
		if (N.now() - activated > 5000) {	// (HTML §6.4.1: a page does not take the view by itself)
			fire(this, 'fullscreenerror', {bubbles: true, composed: true});
			return Promise.reject(new TypeError("Failed to execute 'requestFullscreen' on 'Element': API can only be initiated by a user gesture."));
		}
		hideuntil(popabove(i, HINTS, 0) || popabove(i, AUTOS, 0), false, true);
		FULLSCREENS.push(this);
		N.setattr(idof(this), '\u0000fullscreen', String(++toplayers));
		return fullscreened(this);
	}
	webkitRequestFullscreen() { this.requestFullscreen().catch(() => {}); }
	setPointerCapture() {}
	releasePointerCapture() {}
	hasPointerCapture() { return false; }
	// CSSOM View 6: with a box, and not hidden in the ways asked about
	checkVisibility(o = undefined) {
		const i = idof(this), want = (...k) => o !== undefined && o !== null && k.some((n) => !!o[n]);
		if (N.box(i)[0] === 0)
			return false;
		if (want('checkVisibilityCSS', 'visibilityProperty') && N.computed(i, 'visibility') !== 'visible')
			return false;
		const faint = want('checkOpacity', 'opacityProperty'), auto = want('contentVisibilityAuto');
		if (faint || auto)
			for (let p = i; p; p = flatup(p)) {
				if (N.kind(p) !== ELEMENT)
					continue;
				if (faint && +N.computed(p, 'opacity') === 0)
					return false;
				if (auto && p !== i && N.computed(p, 'content-visibility') === 'auto' && farfromview(p))
					return false;
			}
		return true;
	}
}

// whether an element is so far from what is in view that a browser skips
// its contents (CSS Contain 2 4.2: near is the user agent's to say)
function farfromview(i) {
	const r = wrap(i).getBoundingClientRect(), by = 3000;
	return r.bottom < -by || r.right < -by || r.top > G.innerHeight + by || r.left > G.innerWidth + by;
}

const RAWTEXT = new Set(['script', 'style', 'xmp', 'iframe', 'noembed', 'noframes', 'noscript', 'plaintext']);

// RCDATA's text: character references decoded, nothing else
function rcdata(v) {
	if (v.indexOf('&') < 0)
		return v;
	const nodes = N.parse('<textarea>' + v.replace(/<\/(textarea)/gi, '&lt;/$1') + '</textarea>');
	return nodes.length ? N.textof(nodes[0]) : v;
}

// the viewport, scrolled to where the document as it now is leaves it:
// what is in view is held there as the page is laid out (scroll anchoring)
let laidgen = -1;
function scrolledview() {
	const v = N.viewport(), r = v[2] || v[3] || laidgen !== N.gen() ? rootel() : 0;	// (or to where its snap positions now have it)
	if (!r)
		return v;
	N.elscroll(r, 0, 0, false);
	laidgen = N.gen();
	return N.viewport();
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
		if (N.computed(a, '\0abscb') === '1')
			return a;
		if (!own && N.ns(a) === 0 && ['td', 'th', 'table'].includes(N.name(a)))
			return a;
	}
	const b = document.body;
	return b ? idof(b) : 0;
}

// offsetLeft (k 1) and offsetTop (2): from the offset parent's padding
// edge, in its content as it lies unscrolled; from the page for the body
function firstbox(i) {	// (of a box broken between columns, where its first piece is)
	const b = N.box(i);
	if (b[0]) {
		const r = N.rects(i);
		if (r.length > 4 && !/^(inline|table|inline-table|contents)$/.test(N.computed(i, 'display')))
			return [b[0], r[0], r[1], b[3], b[4]];
	}
	return b;
}
// how many times what it says of itself a box is shown, given what N.box
// has first (CSS Viewport 1 3: a zoomed element's lengths are its own px)
const zoomby = (i, how) => how & 16 ? +N.computed(i, '\0zoom') || 1 : 1;
function offsetpos(i, k) {
	const b = firstbox(i);
	if (!b[0] || N.name(i) === 'body')
		return 0;
	const z = zoomby(i, b[0]);
	return z === 1 ? offsetpos1(i, k, b) : Math.round(offsetpos1(i, k, b) / z);
}
// whether element a is round i
function isround(a, i) {
	while ((i = N.parent(i)) && i !== a)
		;
	return i === a;
}
function offsetpos1(i, k, b) {
	let v = offsetpos2(i, k, b);
	if (EVERSCROLLED.size) {	// (as though what is between the two were not scrolled, as Chromium has it)
		const p = offsetparent(i) || 0;
		for (const e of EVERSCROLLED)
			if (e && e !== i && e !== p && !isviewportel(e) && N.live(e) && isround(e, i) && (!p || isround(p, e)) && N.computed(i, 'position') !== 'absolute') {
				const s = N.elscroll(e, 0, 0, false);
				if (s && s[k - 1])
					v += s[k - 1] * zoomby(e, firstbox(e)[0]);
			}
	}
	return v;
}
function offsetpos2(i, k, b) {
	const p = offsetparent(i);
	if (!p && k === 2 && N.computed(i, 'position') === 'fixed')
		return b[k] - N.viewport()[3];	// from the viewport's top, which it stays by
	if (!p || N.name(p) === 'body')
		return b[k];
	const pb = firstbox(p);
	if (!pb[0])
		return b[k];
	const z = zoomby(p, pb[0]), bw = (parseFloat(N.computed(p, k === 1 ? 'border-left-width' : 'border-top-width')) || 0) * z;
	const s = N.elscroll(p, 0, 0, false);
	if (!s && N.computed(p, 'display') === 'inline')
		return b[k] - pb[k];	// (an inline's is measured from its border edge, as Chromium has it)
	return b[k] - pb[k] - bw + (s ? s[k - 1] * z : 0);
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
	const [w, h, sx, sy] = scrolledview();
	x = +x;
	y = +y;
	if (!(x >= 0 && y >= 0 && x <= w && y <= h))
		return 0;
	return seenby(root, N.nodeat(Math.floor(x) + sx, Math.floor(y) + sy) || rootel());
}

function frompoint(root, x, y) {
	const i = hitpoint(root, x, y);
	return i ? wrap(i) : null;
}

// where a caret would be put by a press at a point: the node, the offset
// in it. The text nearest it in what is under it, by line and then along
// the line; a control's is a place in its value
function caretunder(x, y) {
	let i = hitpoint(1, x, y);
	if (!i)
		return null;
	if (N.ns(i) === 1)
		return [i, 0];
	const name = N.name(i), [, , sx, sy] = N.viewport();
	if (name === 'audio' || name === 'video' || name === 'canvas' || name === 'img' || name === 'object' || name === 'iframe')
		return [N.parent(i), childindex(i)];
	const field = name === 'input' ? i : 0;
	x = +x + sx;
	y = +y + sy;
	const all = (n, a, b) => N.textrects((field ? i : n) + ' ' + a + ' ' + b, false);
	const texts = field ? [i] : [];
	const visit = (n) => { for (const c of N.children(n, false)) N.kind(c) === TEXT ? texts.push(c) : N.kind(c) === ELEMENT && visit(c); };
	field || visit(i);
	let best = 0, near = Infinity;
	for (const t of texts) {
		const r = all(t, 0, field ? wrap(i).value.length : N.data(t).length);
		for (let k = 0; k + 3 < r.length; k += 4) {
			const dy = y < r[k + 1] ? r[k + 1] - y : y >= r[k + 1] + r[k + 3] ? y - r[k + 1] - r[k + 3] : 0;
			const dx = x < r[k] ? r[k] - x : x > r[k] + r[k + 2] ? x - r[k] - r[k + 2] : 0;
			const d = dy * 1e6 + dx;
			if (d < near)
				(near = d, best = t);
		}
	}
	if (!best)
		return [i, 0];
	// the first character the point is not past the middle of
	const s = field ? wrap(i).value : N.data(best);
	let lo = 0, hi = s.length;
	while (lo < hi) {
		const m = lo + hi >> 1, r = all(best, m, m + 1), k = r.length - 4;
		if (k >= 0 && (y >= r[k + 1] + r[k + 3] || y >= r[k + 1] && x >= r[k] + r[k + 2] / 2))
			lo = m + 1;
		else
			hi = m;
	}
	return name === 'textarea' ? [i, lo] : [best, lo];
}
function twonumbers(f, a) {
	if (a.length < 2)
		throw new TypeError("Failed to execute '" + f + "' on 'Document': 2 arguments required, but only " + a.length + ' present.');
	if (!isFinite(+a[0]) || !isFinite(+a[1]))
		throw new TypeError("Failed to execute '" + f + "' on 'Document': The provided double value is non-finite.");
}
class CaretPosition {
	constructor(key, p) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_node: wrap(p[0]), _off: p[1]});
	}
	get offsetNode() { return this._node; }
	get offset() { return this._off; }
	getClientRect() {
		if (!(this instanceof CaretPosition))
			throw new TypeError('Illegal invocation');
		if (this._node.nodeType !== 3)
			return this._node.getBoundingClientRect();
		const r = new Range();
		r.setStart(this._node, this._off);
		return r.getBoundingClientRect();
	}
}
globals({CaretPosition});
strict(CaretPosition);

// the same, then what it is in that is under the point too
function allfrompoint(root, x, y) {
	const a = [], [w, h, sx, sy] = scrolledview();
	x = +x;
	y = +y;
	if (!(x >= 0 && y >= 0 && x <= w && y <= h))
		return a;
	const seen = new Set();
	const over = (i) => {	// an inline box round what was hit, which only its content draws
		for (const r of wrap(i).getClientRects())
			if (x >= r.left && x < r.right && y >= r.top && y < r.bottom)
				return true;
		return false;
	};
	for (const n of N.textrects('\0at ' + (Math.floor(x) + sx) + ' ' + (Math.floor(y) + sy), false)) {
		const i = seenby(root, n);
		if (!i || seen.has(i))
			continue;
		seen.add(i);
		a.push(wrap(i));
		for (let p = N.parent(i); p && N.kind(p) === ELEMENT && N.computed(p, 'display') === 'inline'; p = N.parent(p))
			if (!seen.has(p) && N.computed(p, 'pointer-events') !== 'none' && N.computed(p, 'visibility') === 'visible' && over(p)) {
				seen.add(p);
				a.push(wrap(p));
			}
	}
	const top = rootel();
	if (root === 1 && top && !seen.has(top))
		a.push(wrap(top));
	return a;
}
// the element node i is, or is in, as a tree sees it: the host of a
// shadow tree it is in; 0 if it is not of that tree at all
function seenby(root, i) {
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

// the elements under i of a qualified name
function bytag(i, name) {
	if (!PREFIXES.size || name === '*')
		return N.descendants(i, 'name', name);
	if (name.indexOf(':') < 0)
		return N.descendants(i, 'name', name).filter((e) => !PREFIXES.get(e));
	const low = lower(name), html = !isxml(i);
	return N.descendants(i, 'name', '*').filter((e) => {
		const p = PREFIXES.get(e), n = p ? p + ':' + N.name(e) : N.name(e);
		return n === (html && N.ns(e) === 0 ? low : name);
	});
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
	if (m[1] && m[1] !== '*' && otherdocs && docof(i)._xml || m[3] && N.quirks)	// (whose names have prefixes; classes without case)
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

// sel as it is for i: the values of HTML's attributes match without case
// only in an HTML document
function selfor(i, sel) {
	sel = str(sel);
	if (!otherdocs || N.xml || !sel.includes('=') || !docof(i)._xml)
		return sel;
	return sel.replace(/\[(?:[^\]"'\\]|\\[^]|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*')*\]/g, (m) => !m.includes('=') || /["'\s][is]\s*\]$/i.test(m) ? m : m.slice(0, -1) + ' s]');
}

let marking = false;	// validmarks is at it
function select(i, sel, all) {
	sel = selfor(i, sel);
	if (sel.indexOf('\\') >= 0) {	// (escapes are the host's to read; at the end, one of nothing: Syntax 4.3.7)
		sel = sel.replace(/\r\n?|\f/g, '\n');
		return selectall(i, /(?:^|[^\\])(?:\\\\)*\\$/.test(sel) ? sel.slice(0, -1) + '\ufffd' : sel, all);
	}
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
	if (cand.length === 0 && !SELOK.has(sel)) {
		if (N.match(i, sel, i) < 0)
			throw domerr('SyntaxError', "'" + sel + "' is not a valid selector.");
		if (SELOK.size > 1000)
			SELOK.clear();
		SELOK.add(sel);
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

const SELOK = new Set();	// complex ones known to be selectors, though nothing here could match
function selectall(i, sel, all) {
	if (VALIDSEL.test(sel) && !marking)
		validmarks(treeroot(i));
	const r = N.select(i, sel, all);
	if (r === null)
		throw domerr('SyntaxError', "'" + sel + "' is not a valid selector.");
	return r;
}

// scope: the element :scope is, the one asked (closest() asks its ancestors)
function matches(i, sel, scope = i) {
	if (VALIDSEL.test(sel))
		validmarks(treeroot(i));
	const r = N.match(i, selfor(i, sel), scope);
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
		N.setattr(i, '\0content', String(f));	// (for markup)
		CONTENTS.add(f);
		TEMPLATEOF.set(f, i);
	}
	return f;
}

// what was parsed: its templates' contents put out of the tree they are
// written in, which nothing looked for in that tree finds
function splittemplates(top) {
	for (const t of N.descendants(top, 'name', 'template'))
		if (N.ns(t) === 0 && N.first(t) !== 0 && N.attr(t, 'shadowrootmode') === null && !TEMPLATES.has(t))
			splittemplates(templatecontent(t));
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


// cssrules.js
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
let sheetwrites = false;	// a sheet's own text is being put in its element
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

const SHEETS = new Map();

// adopted style sheets (CSSOM §6.1.1): by root (the document's node, or a
// shadow root's), the constructed sheets it has adopted; by sheet, the
// roots that have
const ADOPTED = new Map(), ADOPTERS = new Map();

const REGISTERED = new Map();

function pushadopted(root) {
	const l = ADOPTED.get(root) || [];
	const t = l.filter((sh) => !sh._disabled && !(sh._media && !G.matchMedia(sh._media).matches)).map((sh) => sh._rules.map((r) => r._src()).join('\n'));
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
		if (!(sh instanceof CSSStyleSheet))
			throw new TypeError("Failed to set the 'adoptedStyleSheets' property: Failed to convert value to 'CSSStyleSheet'.");
		if (!sh._constructed)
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

// a document's or shadow root's sheets
function sheetsof(root) {
	const l = [];
	for (const i of select(root, 'style, link[rel~=stylesheet i]', true)) {
		if (N.name(i) === 'style' && (!/^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || '') || N.ns(i) > 1) || N.name(i) === 'link' && N.attr(i, 'disabled') !== null)
			continue;
		l.push(stylesheet(i));
	}
	return l;
}

function stylesheet(i) {
	let sh = SHEETS.get(i);
	if (!sh) {
		sh = new CSSStyleSheet();
		(sh._owner = i, sh._constructed = false);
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

function mparse(s) {	// a transform list as a matrix: six numbers, or sixteen if any of it is not flat
	const text = str(s), bad = () => domerr('SyntaxError', "Failed to parse '" + text + "' as a transform list.");
	s = text.replace(/\/\*[^]*?\*\//g, '').trim();
	if (s === '' || s.toLowerCase() === 'none')
		return [1, 0, 0, 1, 0, 0];
	const ID = () => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1], PX = {px: 1, in: 96, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6, pt: 4 / 3, pc: 16}, DEG = {deg: 1, grad: 0.9, rad: 180 / Math.PI, turn: 360};
	const mul = (a, b) => {
		const r = [];
		for (let c = 0; c < 4; c++)
			for (let k = 0; k < 4; k++)
				r.push(a[k] * b[4 * c] + a[4 + k] * b[4 * c + 1] + a[8 + k] * b[4 * c + 2] + a[12 + k] * b[4 * c + 3]);
		return r;
	};
	const about = (x, y, z, d) => {
		const l = Math.hypot(x, y, z);
		if (!l)
			return ID();
		[x, y, z] = [x / l, y / l, z / l];
		const q = ((d % 360) + 360) % 360, cos = q === 90 || q === 270 ? 0 : Math.cos(q * Math.PI / 180), sin = q === 180 ? 0 : Math.sin(q * Math.PI / 180), t = 1 - cos;
		return [t * x * x + cos, t * x * y + sin * z, t * x * z - sin * y, 0, t * x * y - sin * z, t * y * y + cos, t * y * z + sin * x, 0, t * x * z + sin * y, t * y * z - sin * x, t * z * z + cos, 0, 0, 0, 0, 1];
	};
	let m = ID(), flat = true, at = 0;
	const re = /\s*([A-Za-z0-9]+)\(([^()]*)\)\s*/y;
	while (at < s.length) {
		re.lastIndex = at;
		const f = re.exec(s);
		if (!f)
			throw bad();
		at = re.lastIndex;
		const a = f[2].split(',').map((x) => x.trim()), n = a.length;
		const read = (x, units, bare) => {
			const c = /^([-+]?(?:\d*\.\d+|\d+)(?:e[-+]?\d+)?)([a-z]*)$/i.exec(x), u = c ? c[2].toLowerCase() : '';
			if (!c || u === '' && !bare && +c[1] !== 0 || u !== '' && (!units || units[u] === undefined))
				throw bad();
			return u === '' ? +c[1] : c[1] * units[u];
		};
		const len = (x) => read(x, PX), ang = (x) => read(x, DEG), num = (x) => x.endsWith('%') ? read(x.slice(0, -1), null, true) / 100 : read(x, null, true);
		const want = (...l) => { if (!l.includes(n)) throw bad(); }, solid = (...l) => { (want(...l), flat = false); };
		const t = ID(), tan = (x) => Math.tan(ang(x) * Math.PI / 180);
		let r = t;
		switch (f[1].toLowerCase()) {
		case 'matrix': want(6); [t[0], t[1], t[4], t[5], t[12], t[13]] = a.map(num); break;
		case 'matrix3d': solid(16); r = a.map(num); break;
		case 'translate': want(1, 2); (t[12] = len(a[0]), t[13] = n > 1 ? len(a[1]) : 0); break;
		case 'translatex': want(1); t[12] = len(a[0]); break;
		case 'translatey': want(1); t[13] = len(a[0]); break;
		case 'translatez': solid(1); t[14] = len(a[0]); break;
		case 'translate3d': solid(3); [t[12], t[13], t[14]] = a.map(len); break;
		case 'scale': want(1, 2); (t[0] = num(a[0]), t[5] = n > 1 ? num(a[1]) : t[0]); break;
		case 'scalex': want(1); t[0] = num(a[0]); break;
		case 'scaley': want(1); t[5] = num(a[0]); break;
		case 'scalez': solid(1); t[10] = num(a[0]); break;
		case 'scale3d': solid(3); [t[0], t[5], t[10]] = a.map(num); break;
		case 'rotate': want(1); r = about(0, 0, 1, ang(a[0])); break;
		case 'rotatex': solid(1); r = about(1, 0, 0, ang(a[0])); break;
		case 'rotatey': solid(1); r = about(0, 1, 0, ang(a[0])); break;
		case 'rotatez': solid(1); r = about(0, 0, 1, ang(a[0])); break;
		case 'rotate3d': solid(4); r = about(num(a[0]), num(a[1]), num(a[2]), ang(a[3])); break;
		case 'skew': want(1, 2); (t[4] = tan(a[0]), t[1] = n > 1 ? tan(a[1]) : 0); break;
		case 'skewx': want(1); t[4] = tan(a[0]); break;
		case 'skewy': want(1); t[1] = tan(a[0]); break;
		case 'perspective':
			solid(1);
			if (a[0].toLowerCase() !== 'none') {
				const p = len(a[0]);
				if (p < 0)
					throw bad();
				t[11] = -1 / Math.max(p, 1);
			}
			break;
		default: throw bad();
		}
		m = mul(m, r);
	}
	return flat ? [m[0], m[1], m[4], m[5], m[12], m[13]] : m;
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
// a rule's descriptors, as they are written
function rawdecls(s) {
	const m = new Map();
	if (!s)
		return m;
	for (const d of declpieces(s)) {
		const k = d.indexOf(':');
		if (k < 0)
			continue;
		let name = d.slice(0, k).trim().toLowerCase();
		if (name === 'font-width')	// (another name for it: Fonts 4 4.4)
			name = 'font-stretch';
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

function rawtext(m) {
	let s = '';
	for (const [k, [v, pri]] of m)
		s += (s ? ' ' : '') + k + ': ' + v + (pri ? ' !important' : '') + ';';
	return s;
}

// A declaration block (CSSOM 1 §6.6): a Map from each longhand to its
// canonical text, its priority, and the shorthand's declaration that set
// it ({name, text}), if one did.  What a property and a value come to is
// declared.m's to say, asked of the host and kept.
const DECLARED = new Map(), CSSNAMES = new Map(), SHORTHANDS = new Map(), JOINED = new Map();

function asked(what, p) {
	return N.computed(1, '\u0000' + what + ' ' + p).split('\u0000');
}
// a property's own name and its longhands (null: it is one), or null
function cssprop(name) {
	if (name.startsWith('--'))
		return name.length > 2 ? {name, long: null} : null;
	let p = CSSNAMES.get(name);
	if (p === undefined) {
		const r = /^-?[a-z][-a-z0-9]*$/i.test(name) ? asked('property', name) : [''];
		p = r[0] === '' ? null : {name: r[0], long: r[1] === '' ? null : r[1].split(' ')};
		if (CSSNAMES.size > 4000)
			CSSNAMES.clear();
		CSSNAMES.set(name, p);
	}
	return p;
}
// the shorthands a longhand is of, those of most longhands first
function shorthandsof(name) {
	let l = SHORTHANDS.get(name);
	if (l === undefined) {
		l = name.startsWith('--') ? [] : asked('shorthands', name).filter((x) => x).map((x) => {
			const w = x.split(' ');
			return {name: w[0], long: w.slice(1)};
		});
		SHORTHANDS.set(name, l);
	}
	return l;
}
// what name: value declares: {name, text, long: [longhand, text, ...]}, null if nothing
const MOVEPROPS = new Set(['left', 'top', 'right', 'bottom', 'margin-left', 'margin-top']);
function declared(name, value) {
	if (MOVEPROPS.has(name) && /^-?[1-9]\d{0,4}px$/.test(value))
		return {name, text: value, long: [name, value]};	// (what a script that moves things sets)
	const k = name + ':' + value;
	let d = DECLARED.get(k);
	if (d === undefined) {
		const r = asked('declare', k);
		d = r[0] === '' ? null : {name: r[0].slice(1), text: r[1], long: r.slice(2)};
		if (d && value.includes('cubic-bezier('))
			wholecurves(value, d.text);
		if (DECLARED.size > 4000)
			DECLARED.clear();
		if (k.length < 4096)
			DECLARED.set(k, d);
	}
	return d;
}
// what all sets: every property but these (Cascade 4 §3.2)
const byall = (n) => n !== 'direction' && n !== 'unicode-bidi' && n !== 'all' && !n.startsWith('--');
function putdecl(m, d, pri, last) {
	if (d.name === 'all')
		for (const [n, o] of [...m])
			if (byall(n) && (!last || pri || !o[1]))
				m.delete(n);
	const sh = d.long.length > 2 || d.long[0] !== d.name ? {name: d.name, text: d.text} : null;
	let changed = false;
	for (let j = 0; j < d.long.length; j += 2) {
		const n = d.long[j], v = d.long[j + 1], o = m.get(n);
		if (last) {	// a block's: the later wins, but for an important one before it
			if (o && o[1] && !pri)
				continue;
			m.delete(n);
		} else if (o && o[0] === v && o[1] === pri && (v !== '' || o[2] && sh && o[2].text === sh.text))
			continue;
		m.set(n, [v, pri, sh]);
		changed = true;
	}
	return changed;
}
function parsedecls(s, extra, allow) {
	const m = new Map();
	if (!s)
		return m;
	if (s.indexOf('/*') >= 0)
		s = s.replace(/"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|\/\*[^]*?(?:\*\/|$)/g, (c) => c[0] === '/' ? ' ' : c);
	for (const p of declpieces(s)) {
		const k = p.indexOf(':');
		if (k < 0)
			continue;
		const name = p.slice(0, k).trim();
		let v = p.slice(k + 1).trim(), pri = '';
		if (v.indexOf('!') >= 0) {
			const im = /\s*!\s*important$/i.exec(v);
			if (im) {
				v = v.slice(0, im.index);
				pri = 'important';
			}
		}
		let d = null;
		if (name !== '' && !/\s/.test(name)) {
			const n = name.startsWith('--') ? name : lower(name), x = extra && extra(n, v);
			d = extra && x !== undefined ? x && {name: n, text: x, long: [n, x]} : declared(n, v);
		}
		if (d && !(allow && d.name === 'all' && !allow('all', null)))	// (before it takes what comes before it)
			putdecl(m, d, pri, true);
	}
	return m;
}
// a shorthand's text from the block's longhands, '' if it has not all of
// them, of one priority, or they are none of its values
function shorthandtext(m, name, long) {
	const a = m.get(long[0]);
	if (!a)
		return '';
	let one = a[2] !== null && a[2] !== undefined && a[2].name === name, vars = a[0] === '';
	for (let j = 1; j < long.length; j++) {
		const b = m.get(long[j]);
		if (!b || b[1] !== a[1])
			return '';
		if (b[2] !== a[2])
			one = false;
		if (b[0] === '')
			vars = true;
	}
	if (one)
		return a[2].text;
	if (vars)
		return '';
	const k = name + '\u0000' + long.map((n) => m.get(n)[0]).join('\u0000');
	let t = JOINED.get(k);
	if (t === undefined) {
		t = N.computed(1, '\u0000assemble ' + k);
		if (JOINED.size > 2000)
			JOINED.clear();
		JOINED.set(k, t);
	}
	return t;
}
function unparsedecls(m) {
	let s = '', first = '';
	const done = new Set();
	for (const [k, d] of m) {
		if (done.has(k))
			continue;
		let name = k, v = d[0];
		for (const sh of m.size > 1 || d[2] ? shorthandsof(k) : []) {
			if (sh.long.length > m.size || /^(min-|max-)?size$/.test(sh.name) || sh.long.some((n) => done.has(n)))
				continue;
			const t = shorthandtext(m, sh.name, sh.long);
			if (t !== '') {
				(name = sh.name, v = t);
				for (const n of sh.long)
					done.add(n);
				break;
			}
		}
		if (v === '' && d[2] && d[2].text) {
			// (of a shorthand whose value awaits a variable, some of it set
			// since: said whole, before all else)
			if (!done.has(d[2])) {
				done.add(d[2]);
				first += d[2].name + ': ' + d[2].text + (d[1] ? ' !important' : '') + '; ';
			}
			continue;
		}
		s += (s ? ' ' : '') + name + ':' + (v === '' ? '' : ' ' + v) + (d[1] ? ' !important' : '') + ';';
	}
	return (first + s).trimEnd();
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

// (o.raw: descriptors, by the names and in the words they have)
const STYLEMETHODS = {
	_find(o, name) {	// [text, priority]
		name = str(name);
		const m = o.decls();
		if (o.readonly || o.raw || o.extra && o.extra(lower(name), null) !== undefined)
			return m.get(name.startsWith('--') ? name : lower(name)) || ['', ''];
		const p = cssprop(name.startsWith('--') ? name : lower(name));
		if (p === null)
			return ['', ''];
		const all = m.get('all');
		if (p.name === 'all')
			return all && ![...m.keys()].some(byall) ? all : ['', ''];
		if (all && byall(p.name) && !(p.long || [p.name]).some((n) => m.has(n)))
			return all;
		if (p.long === null)
			return m.get(p.name) || ['', ''];
		const pri = p.long.every((n) => (m.get(n) || '')[1]) ? 'important' : '';
		return [shorthandtext(m, p.name, p.long), pri];
	},
	getPropertyValue(o, name) { return this._find(o, name)[0]; },
	getPropertyPriority(o, name) { return this._find(o, name)[1]; },
	setProperty(o, name, v, pri = '') {
		if (o.readonly)
			throw domerr('NoModificationAllowedError', "Failed to execute 'setProperty' on 'CSSStyleDeclaration': These styles are computed, and therefore the '" + str(name) + "' property is read-only.");
		name = str(name);
		if (!name.startsWith('--'))
			name = lower(name);
		v = v === null ? '' : str(v);
		pri = pri === null ? '' : lower(str(pri));
		if (v === '') {
			this.removeProperty(o, name);
			return;
		}
		if (pri !== '' && pri !== 'important')
			return;
		v = closedvalue(v);
		if (v === null || o.allow && !o.allow(name, null))
			return;
		const m = o.decls();
		if (o.raw) {
			if (o.fix && (v = o.fix(name, v)) === null)
				return;
			m.set(name, [v, pri]);
		}
		else {
			const x = o.extra && o.extra(name, v.trim());
			const p = x === undefined || !o.extra ? cssprop(name) : null, d = p ? declared(p.name, v.trim()) : x && {name, text: x, long: [name, x]};
			const had = m.size;
			if (!d || !putdecl(m, d, pri, false))
				return;
			// (one more longhand, that makes no shorthand whole, is only added to the text)
			const k = d.long[0];
			if (d.long.length === 2 && m.size === had + 1 && had > 0 && !shorthandsof(k).some((sh) => sh.long.every((n) => m.has(n)))) {
				const v = m.get(k);
				if (v[0] !== '') {
					o.save(m, k + ': ' + v[0] + (v[1] ? ' !important' : '') + ';');
					return;
				}
			}
		}
		o.save(m);
	},
	removeProperty(o, name) {
		if (o.readonly)
			throw domerr('NoModificationAllowedError', "Failed to execute 'removeProperty' on 'CSSStyleDeclaration': These styles are computed, and the properties are therefore read-only.");
		name = str(name);
		if (!name.startsWith('--'))
			name = lower(name);
		const was = this._find(o, name)[0], m = o.decls();
		const p = o.raw || o.extra && o.extra(name, null) !== undefined ? {name, long: null} : cssprop(name);
		if (p === null)
			return '';
		let any = false;
		for (const n of name === 'all' ? [...m.keys()].filter((n) => n === 'all' || byall(n)) : p.long || [p.name])
			any = m.delete(n) || any;
		if (any)
			o.save(m);
		return was;
	},
	item(o, k) {
		const keys = [...o.decls().keys()];
		return keys[k >>> 0] || '';
	},
};

// (what each of these objects is of: the methods are its class's, on
// what they are called with)
const DECLSOF = new WeakMap();
function declsof(d) {
	const o = DECLSOF.get(d);
	if (!o)
		throw new TypeError('Illegal invocation');
	return o;
}
{
	const needs = (n, what, a) => {
		if (a.length < n)
			throw new TypeError("Failed to execute '" + what + "' on 'CSSStyleDeclaration': " + n + ' argument' + (n > 1 ? 's' : '') + ' required, but only ' + a.length + ' present.');
	};
	const P = CSSStyleDeclaration.prototype;
	const methods = {
		item(index) { const o = declsof(this); needs(1, 'item', arguments); return STYLEMETHODS.item(o, index); },
		getPropertyValue(property) { const o = declsof(this); needs(1, 'getPropertyValue', arguments); return STYLEMETHODS.getPropertyValue(o, property); },
		getPropertyPriority(property) { const o = declsof(this); needs(1, 'getPropertyPriority', arguments); return STYLEMETHODS.getPropertyPriority(o, property); },
		setProperty(property, value, priority = '') { const o = declsof(this); needs(2, 'setProperty', arguments); STYLEMETHODS.setProperty(o, property, value, priority); },
		removeProperty(property) { const o = declsof(this); needs(1, 'removeProperty', arguments); return STYLEMETHODS.removeProperty(o, property); },
	};
	for (const k in methods)
		defineProperty(P, k, {value: methods[k], writable: true, enumerable: true, configurable: true});
	defineProperty(P, 'cssText', {get() { const o = declsof(this); return o.readonly ? '' : (o.raw ? rawtext : unparsedecls)(o.decls()); },
		set(v) {
			const o = declsof(this);
			if (o.readonly)
				throw domerr('NoModificationAllowedError', "Failed to set the 'cssText' property on 'CSSStyleDeclaration': These styles are computed, and the properties are therefore read-only.");
			o.save(o.raw ? rawdecls(str(v)) : parsedecls(str(v), o.extra, o.allow));
		}, enumerable: true, configurable: true});
	defineProperty(P, 'length', {get() { return declsof(this).decls().size; }, enumerable: true, configurable: true});
	defineProperty(P, 'parentRule', {get() { return declsof(this).rule || null; }, enumerable: true, configurable: true});
	defineProperty(P, Symbol.iterator, {value: Array.prototype[Symbol.iterator], writable: true, configurable: true});
	defineProperty(P, Symbol.toStringTag, {value: 'CSSStyleDeclaration', configurable: true});
	defineProperty(CSSStyleProperties.prototype, Symbol.toStringTag, {value: 'CSSStyleProperties', configurable: true});
	defineProperty(CSSStyleProperties.prototype, 'cssFloat', {get() { return this.getPropertyValue('float'); }, set(v) { this.setProperty('float', v); }, enumerable: true, configurable: true});
	defineProperty(CSSPageDescriptors.prototype, Symbol.toStringTag, {value: 'CSSPageDescriptors', configurable: true});
	defineProperty(CSSFontFaceDescriptors.prototype, Symbol.toStringTag, {value: 'CSSFontFaceDescriptors', configurable: true});
	defineProperty(CSSPositionTryDescriptors.prototype, Symbol.toStringTag, {value: 'CSSPositionTryDescriptors', configurable: true});
	const sides = ['top', 'right', 'bottom', 'left'], logical = ['', '-start', '-end'].flatMap((e) => ['-block' + e, '-inline' + e]);
	for (const k of ['margin', ...sides.map((s) => 'margin-' + s), ...logical.map((s) => 'margin' + s), 'inset', ...logical.map((s) => 'inset' + s), ...sides,
		...['width', 'height', 'block-size', 'inline-size'].flatMap((s) => [s, 'min-' + s, 'max-' + s]),
		'place-self', 'align-self', 'justify-self', 'position-anchor', 'position-area'])
		descattr(CSSPositionTryDescriptors, k);
	for (const k of ['src', 'font-family', 'font-style', 'font-weight', 'font-stretch', 'font-width', 'font-size', 'size-adjust', 'unicode-range', 'font-feature-settings',
		'font-variation-settings', 'font-named-instance', 'font-display', 'font-language-override', 'ascent-override', 'descent-override', 'line-gap-override',
		'superscript-position-override', 'subscript-position-override', 'superscript-size-override', 'subscript-size-override'])
		descattr(CSSFontFaceDescriptors, k);
	for (const k of ['margin', ...sides.map((s) => 'margin-' + s), 'size', 'page-orientation', 'marks', 'bleed'])
		descattr(CSSPageDescriptors, k);
	for (const [C, k] of [[P, 'cssText'], [P, 'length'], [P, 'parentRule'], [CSSStyleProperties.prototype, 'cssFloat']])
		attrnames(C, k);
}
// a declaration's attribute k of a descriptors' class, by both its names
function descattr(C, k) {
	for (const n of new Set([k, k.replace(/-(.)/g, (m, c) => c.toUpperCase())])) {
		defineProperty(C.prototype, n, {get() { return this.getPropertyValue(k); }, set(v) { this.setProperty(k, v); }, enumerable: true, configurable: true});
		attrnames(C.prototype, n);
	}
}
// (named as an attribute's functions are)
function attrnames(P, n) {
	const d = Object.getOwnPropertyDescriptor(P, n);
	for (const how of ['get', 'set'])
		if (d[how])
			defineProperty(d[how], 'name', {value: how + ' ' + n, configurable: true});
}
const styleown = (o, n) => o.raw ? o.allow ? o.allow(n) : o.decls().has(n) : o.extra && o.extra(n, null) !== undefined || cssprop(n) !== null;

// the properties are attributes of CSSStyleProperties.prototype, one for
// each way a script writes them (CSSOM 6.6.1). There are some hundreds, and
// few pages look: they are put there when a style is asked its prototype
let STYLEKEYS = null;
function styleattrs() {
	const s = rootel() ? N.computed(rootel(), '') : '';
	if (STYLEKEYS || s === '')
		return;
	STYLEKEYS = new Set();
	const P = CSSStyleProperties.prototype;
	for (const n of [...s.split(' ').filter((x) => x && !x.startsWith('--')), ...FLOWNAMES, 'margin', 'padding', 'border', 'background', 'font', 'flex',
		'animation', 'transition', 'inset', 'outline', 'overflow', 'gap']) {
		const k = n.replace(/^-webkit-/, 'webkit-').replace(/-([a-z])/g, (m, c) => upper(c));
		for (const a of k === n ? [k] : [k, n]) {
			if (a in P)
				continue;
			STYLEKEYS.add(a);
			defineProperty(P, a, {get: getter(a, function () { return this.getPropertyValue(n); }).get,
				set: setter(a, function (v) { this.setProperty(n, v); }), enumerable: true, configurable: true});
		}
	}
}
function styledecl(o) {
	const target = new (o.C || CSSStyleProperties)(KEY);
	const d = new Proxy(target, {
		get(t, k, r) {
			if (typeof k === 'symbol' || k in t && !(STYLEKEYS && STYLEKEYS.has(k)))
				return Reflect.get(t, k, r);
			const i = indexed(k);
			if (i >= 0)
				{ const m = o.decls(); return m.at ? m.at(i) : [...m.keys()][i]; }
			const n = kebab(k);
			if (k.startsWith('--') || !o.readonly && !styleown(o, n) || o.C && o.allow && !o.allow(n))
				return undefined;
			return STYLEMETHODS.getPropertyValue(o, n);
		},
		set(t, k, v, r) {
			if (typeof k === 'symbol' || k in t && !(STYLEKEYS && STYLEKEYS.has(k)))
				return Reflect.set(t, k, v, r);
			const n = kebab(k);
			if (o.readonly) {
				if (cssprop(n) !== null)
					throw domerr('NoModificationAllowedError', "Failed to set the '" + k + "' property on 'CSSStyleDeclaration': These styles are computed, and therefore the '" + n + "' property is read-only.");
				return Reflect.set(t, k, v, r);
			}
			if (k.startsWith('--') || !styleown(o, n))
				return indexed(k) < 0 && Reflect.set(t, k, v, r);	// (no property: what the script keeps there)
			STYLEMETHODS.setProperty(o, n, v);
			return true;
		},
		has(t, k) {
			if (typeof k !== 'string' || k in t)
				return k in t;
			const i = indexed(k);
			return i >= 0 ? i < o.decls().size : !k.startsWith('--') && styleown(o, kebab(k));
		},
		getPrototypeOf(t) {
			if (!STYLEKEYS && !o.C)
				styleattrs();
			return Reflect.getPrototypeOf(t);
		},
		ownKeys(t) {
			return [...o.decls().keys()].map((k, j) => String(j)).concat(Reflect.ownKeys(t));
		},
		getOwnPropertyDescriptor(t, k) {
			const i = indexed(k);
			if (i >= 0)
				return i < o.decls().size ? {value: STYLEMETHODS.item(o, i), enumerable: true, configurable: true, writable: false} : undefined;
			return Reflect.getOwnPropertyDescriptor(t, k);
		},
		defineProperty(t, k, d) { return indexed(k) < 0 && Reflect.defineProperty(t, k, d); },
	});
	DECLSOF.set(d, o);
	return d;
}

const STYLES = new Map();

function inlinestyle(i) {
	let s = STYLES.get(i);
	if (!s) {
		let of, m = new Map(), ours = false;	// (ours: the text is as unparsedecls writes it)
		s = styledecl({
			readonly: false,
			// (the attribute's text, read again only when it is another)
			decls: () => {
				const t = N.attr(i, 'style');
				if (t !== of)
					(of = t, m = parsedecls(t), ours = false);
				return m;
			},
			save: (n, more) => {
				(of = more && of && ours ? of + ' ' + more : unparsedecls(n), m = n, ours = true);
				setattr(i, 'style', of);
			},
		});
		STYLES.set(i, s);
	}
	return s;
}

// The pseudo-element getComputedStyle is asked for, null if s is none
// (CSSOM §6.8: as a selector writes it, unclosed parentheses and all)
const PSEUDOS = new Set(['before', 'after', 'marker', 'first-letter', 'first-line', 'placeholder', 'backdrop', 'file-selector-button', 'selection',
	'target-text', 'search-text', 'grammar-error', 'spelling-error', 'details-content', 'scroll-marker', 'scroll-marker-group', 'checkmark', 'picker-icon', 'view-transition']);
const PSEUDOFNS = new Set(['highlight', 'view-transition-group', 'view-transition-image-pair', 'view-transition-old', 'view-transition-new', 'picker']);
function pseudoarg(s) {
	const ID = '(?:--|-?(?:[a-z_\\u0080-\\uffff]|\\\\[^\\n]))(?:[-\\w\\u0080-\\uffff]|\\\\[\\da-f]{1,6}\\s?|\\\\[^\\n\\da-f])*';
	const m = new RegExp('^(::?)(' + ID + ')(?:(\\()\\s*(' + ID + ')\\s*\\)?)?$', 'i').exec(s);
	if (!m)
		return null;
	const plain = (t) => t.replace(/\\(?:([\da-f]{1,6})\s?|(.))/gi, (x, h, c) => h ? String.fromCodePoint(parseInt(h, 16)) : c);
	const name = lower(plain(m[2]));
	if (m[1] === ':' && !['before', 'after', 'first-letter', 'first-line'].includes(name))
		return null;
	if (m[3] && name === 'scroll-button') {	// (as style.b names them)
		const d = lower(plain(m[4])), k = {up: 'block-start', down: 'block-end', left: 'inline-start', right: 'inline-end'}[d] || d;
		return /^(block|inline)-(start|end)$/.test(k) ? 'scroll-button(' + k + ')' : null;
	}
	return m[3] ? PSEUDOFNS.has(name) && (name !== 'picker' || lower(plain(m[4])) === 'select') ? name + '(' + plain(m[4]) + ')' : null : PSEUDOS.has(name) ? name : null;
}
function computedstyle(i, pseudo) {
	// of an element, or of its ::before and the like
	if (pseudo !== null && pseudo !== undefined && str(pseudo)[0] === ':') {
		const which = pseudoarg(str(pseudo));
		if (which === null)
			return computeddecl(() => '');
		return computeddecl((name) => { validstyles(i); return N.computed(i, '::' + which + ' ' + name); });
	}
	return computeddecl((name) => { validstyles(i); return N.computed(i, name); });
}

// the longhands told by the flow of the text, which are listed with those they stand for
const FLOWNAMES = ['block-size', 'inline-size', 'max-block-size', 'max-inline-size', 'min-block-size', 'min-inline-size'];
for (const x of ['block-start', 'block-end', 'inline-start', 'inline-end'])
	FLOWNAMES.push('inset-' + x, 'margin-' + x, 'padding-' + x, 'border-' + x + '-color', 'border-' + x + '-style', 'border-' + x + '-width');
let COMPUTEDNAMES = null;	// (the same for every element that has a style)
function computeddecl(value) {
	const names = () => {
		const s = value('');
		if (s === '')
			return [];
		if (!COMPUTEDNAMES || COMPUTEDNAMES.s !== s)
			COMPUTEDNAMES = {s, l: [...new Set([...s.split(' ').filter((x) => x), ...FLOWNAMES])].sort((a, b) => (a[0] === '-') - (b[0] === '-') || (a < b ? -1 : a > b ? 1 : 0))};
		return COMPUTEDNAMES.l;
	};
	const m = {
		get: (name) => [value(name), ''],
		has: (name) => value(name) !== '',
		keys: () => names()[Symbol.iterator](),
		get size() { return names().length; },
		at: (k) => names()[k],
	};
	return styledecl({
		readonly: true,
		decls: () => m,
		save() {},
	});
}

const DATASETS = new Map();
class DOMStringMap { constructor() { throw new TypeError('Illegal constructor'); } }

function dataset(i) {
	let d = DATASETS.get(i);
	if (d)
		return d;
	const attr = (k) => 'data-' + str(k).replace(/[A-Z]/g, (c) => '-' + lower(c));
	const prop = (a) => a.slice(5).replace(/-([a-z])/g, (m, c) => upper(c));
	d = new Proxy(Object.create(DOMStringMap.prototype), {
		get(t, k) {
			const v = typeof k === 'symbol' || /-[a-z]/.test(k) ? null : N.attr(i, attr(k));
			return v === null ? t[k] : v;
		},
		set(t, k, v) {
			if (typeof k !== 'string')
				return Reflect.defineProperty(t, k, {value: v, writable: true, enumerable: true, configurable: true});
			if (/-[a-z]/.test(k))
				throw domerr('SyntaxError', `'${k}' is not a valid property name.`);
			if (/[\s\/>=\0]/.test(k))
				throw domerr('InvalidCharacterError', `'${k}' is not a valid attribute name.`);
			setattr(i, attr(k), str(v));
			return true;
		},
		deleteProperty(t, k) {
			if (typeof k === 'string' && !/-[a-z]/.test(k))
				delattr(i, attr(k));
			return true;
		},
		has(t, k) {
			return typeof k === 'string' && !/-[a-z]/.test(k) && N.attr(i, attr(k)) !== null || k in t;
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
let ctltext = 0;	// the text control that has the selection: the last to have the focus, until something in the page is selected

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
		N.setattr(n, '\u0000defined', '');	// (:defined)
		super(KEY, n);
		W[n] = this;
	}
	get style() { return inlinestyle(idof(this)); }
	set style(v) { setattr(idof(this), 'style', str(v)); }
	get dataset() { return dataset(idof(this)); }
	get innerText() { return N.computed(idof(this), '\u0000innertext'); }
	set innerText(v) { replaceall(idof(this), linesof(v)); }
	get outerText() { return this.innerText; }
	set outerText(v) {
		const p = this.parentNode, next = this.nextSibling, prev = this.previousSibling, l = linesof(v);
		if (!p)
			throw new DOMException("Failed to set the 'outerText' property on 'HTMLElement': The element has no parent.", 'NoModificationAllowedError');
		const f = document.createDocumentFragment();
		for (const i of l)
			f.appendChild(wrap(i));
		if (!l.length)
			f.appendChild(document.createTextNode(''));
		p.replaceChild(f, this);
		if (next && next.previousSibling)
			joinnext(next.previousSibling);
		if (prev)
			joinnext(prev);
	}
	get hidden() { const v = N.attr(idof(this), 'hidden'); return v === null ? false : /^until-found$/i.test(v) ? 'until-found' : true; }
	set hidden(v) {
		if (typeof v === 'string' && /^until-found$/i.test(v))
			setattr(idof(this), 'hidden', 'until-found');
		else if (v)
			setattr(idof(this), 'hidden', '');
		else
			delattr(idof(this), 'hidden');
	}
	get tabIndex() {
		return intattr(idof(this), 'tabindex', -MAXINT - 1,
			['a', 'button', 'input', 'select', 'textarea'].includes(N.name(idof(this))) ? 0 : -1);
	}
	set tabIndex(v) { setattr(idof(this), 'tabindex', str(v | 0)); }
	get offsetWidth() {	// (its width rounded, whichever pixels its edges fell on: how has 4 or 8 where they made it one more or less)
		const [how, , , w] = N.box(idof(this));
		return Math.round((how & 4 ? w - 1 : how & 8 ? w + 1 : w) / zoomby(idof(this), how));
	}
	get offsetHeight() { const b = N.box(idof(this)); return Math.round(b[4] / zoomby(idof(this), b[0])); }
	get offsetTop() { return offsetpos(idof(this), 2); }
	get offsetLeft() { return offsetpos(idof(this), 1); }
	get offsetParent() { return wrap(offsetparent(idof(this))); }
	get contentEditable() {
		const v = N.attr(idof(this), 'contenteditable'), l = v === null ? '' : lowascii(v);
		return v === '' ? 'true' : l === 'true' || l === 'false' || l === 'plaintext-only' ? l : 'inherit';
	}
	set contentEditable(v) {
		v = str(v);
		const l = lowascii(v);
		if (l === 'inherit')
			this.removeAttribute('contenteditable');
		else if (l === 'true' || l === 'false' || l === 'plaintext-only')
			setattr(idof(this), 'contenteditable', l);
		else
			throw domerr('SyntaxError', `Failed to set the 'contentEditable' property on 'HTMLElement': The value provided ('${v}') is not one of 'true', 'false', 'plaintext-only', or 'inherit'.`);
	}
	get isContentEditable() { return edithost(idof(this)) !== 0; }
	focus(o = {}) {
		const old = focused, i = idof(this);
		if (N.name(i) === 'label' && N.ns(i) === 0 && !canfocus(i) && this.control) {	// (what it labels has it)
			this.control.focus(o);
			return;
		}
		const sr = this._shadowroot;
		if (sr && sr._delegates && N.name(i) !== 'dialog') {	// (it is not itself focused: what it gives the focus to is)
			const d = old && flatin(old, i) && old !== i ? 0 : delegate(i);
			if (d)
				wrap(d).focus(o);
			return;
		}
		if (old === i || !connected(i) || !canfocus(i) && i !== anyfocus && !userscroller(i) || inertat(i) || canvasoff(i))
			return;
		if (old && TYPED.has(old))
			committed(old);
		if (activemark && activemark !== i && !pointerfocus) {	// (what the focus leaves is let go of)
			markactive(0);
			spacedown = 0;
		}
		if (!pointerfocus)
			N.press(0);
		focused = i;
		if (istextfield(i))
			ctltext = i;
		// a control the pointer focused is :focus and not :focus-visible
		// unless it takes text, as Chrome has it, nor is what a script
		// then focuses until a key is pressed (style.b reads the mark)
		if (old && N.attr(old, NORING) !== null)
			N.delattr(old, NORING);
		const ring = o ? o.focusVisible : undefined;
		if (ring === undefined ? bypointer && !textentry(i) : !ring)
			N.setattr(i, NORING, '');
		N.focus(i);
		fgfocused(i);
		interestat('focus', i);
		showctlsel();
		if (!pointerfocus && edithost(i) === i) {	// (its caret is there before anything hears of the focus)
			const s = document.getSelection();
			if (!(s.focusNode && this.contains(s.focusNode)))
				s.collapse(...firstplace(i));
		}
		if (old && W[old])
			fire(W[old], 'blur', {}, FocusEvent), fire(W[old], 'focusout', {bubbles: true}, FocusEvent);
		fire(this, 'focus', {}, FocusEvent);
		fire(this, 'focusin', {bubbles: true}, FocusEvent);
		if (!pointerfocus && focused === i && !(o && o.preventScroll))
			scrollinto(i, {block: 'center', inline: 'center'}, istextarea(i) ? 2 : 1);	// (2: its middle, if any of it is out of view: where its caret is may be)
	}
	blur() {
		if (focused === idof(this)) {
			if (TYPED.has(focused))
				committed(focused);
			navfrom = idof(this);
			focused = 0;
			N.focus(0);
			interestat('focus', 0);
			showctlsel();
			fire(this, 'blur', {}, FocusEvent);
			fire(this, 'focusout', {bubbles: true}, FocusEvent);
		}
	}
	click() {
		const i = idof(this);
		if (isdisabledctl(i) || offcontrol(i) || CLICKING.has(i))
			return;
		CLICKING.add(i);
		try {
			dispatch(this, new PointerEvent('click', {bubbles: true, cancelable: true, composed: true, view: G, pointerId: -1}));
		} finally {
			CLICKING.delete(i);
		}
	}
	get draggable() {
		const i = idof(this), v = (N.attr(i, 'draggable') || '').toLowerCase();
		return v === 'true' || v !== 'false' && (N.name(i) === 'img' || N.name(i) === 'a' && N.attr(i, 'href') !== null);
	}
	set draggable(v) { setattr(idof(this), 'draggable', v ? 'true' : 'false'); }
	get spellcheck() { return !/^false$/i.test(N.attr(idof(this), 'spellcheck') || ''); }
	set spellcheck(v) { setattr(idof(this), 'spellcheck', v ? 'true' : 'false'); }
	get writingSuggestions() {
		for (let i = idof(this); i && N.kind(i) === ELEMENT; i = N.parent(i)) {
			const v = N.attr(i, 'writingsuggestions');
			if (v !== null)
				return lower(v) === 'false' ? 'false' : 'true';
		}
		return 'true';
	}
	set writingSuggestions(v) { setattr(idof(this), 'writingsuggestions', str(v)); }
	// HTML §6.12 (popover.js): open is the browser's own state (the
	// attribute layout and :popover-open read), not one a page can set
	showPopover(o) { showpopover(idof(this), true, popsource(o)); }
	hidePopover() { hidepopover(idof(this), true, true, true, null); }
	togglePopover(o) {
		const i = idof(this), open = popshowing(i), src = o !== null && typeof o === 'object' ? popsource(o) : null;
		const force = o !== null && typeof o === 'object' ? o.force === undefined ? undefined : !!o.force : o === undefined ? undefined : !!o;
		if (open && force !== true)
			hidepopover(i, true, true, true, null);
		else if (!open && force !== false)
			showpopover(i, true, src);
		else
			popvalid(i, open, true);
		return popshowing(i);
	}
}
handlerprops(HTMLElement.prototype, EVENTNAMES);
let activated = -Infinity;	// when a person last clicked or typed

// ---- a person's doing something, which some things wait for (HTML 6.4) ----

let everactive = false;
const consumeactivation = () => { activated = -Infinity; };
const isactive = () => N.now() - activated <= 5000;
class UserActivation {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get hasBeenActive() { return everactive; }
	get isActive() { return isactive(); }
}
globals({UserActivation});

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
// showPopover's and togglePopover's options' source
function popsource(o) {
	const v = o === null || o === undefined ? undefined : o.source;
	if (v !== undefined && !(v instanceof HTMLElement))
		throw new TypeError("Failed to read the 'source' property from 'ShowPopoverOptions': Failed to convert value to 'HTMLElement'.");
	return v || null;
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
	if (l[attr])
		l[attr]._now();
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
			if (kind === 't')
				set = function (v) { setattr(idof(this), attr, str(v)); };
			break;
		case 'e': {
			const words = new Set(d.k), other = d.c || {}, i = d.i === undefined ? d.m || '' : d.i;
			get = function () {
				let v = N.attr(idof(this), attr);
				if (v === null)
					return d.z ? d.m === undefined ? null : d.m : d.m || '';
				v = lowascii(v);
				return other[v] !== undefined ? other[v] : words.has(v) ? v : i;
			};
			if (d.z)
				set = function (v) { if (v === null || v === undefined) delattr(idof(this), attr); else setattr(idof(this), attr, str(v)); };
			break;
		}
		case 'q':	// (null for none, and to take it out)
			get = function () { return N.attr(idof(this), attr); };
			set = function (v) { if (v === null || v === undefined) delattr(idof(this), attr); else setattr(idof(this), attr, str(v)); };
			break;
		case 'z':
			set = function (v) { setattr(idof(this), attr, v === null ? '' : str(v)); };
			// fall through
		default:
			get = function () {
				const v = N.attr(idof(this), attr);
				return v === null ? '' : v;
			};
		}
		defineProperty(get, 'name', {value: 'get ' + prop});
		defineProperty(set, 'name', {value: 'set ' + prop});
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

// ARIA in HTML's (WAI-ARIA 1.3 §10): those of a few words say the word meant
reflect(Element, [['role', 'role', 'q']].concat(['BrailleLabel', 'BrailleRoleDescription', 'ColCount', 'ColIndex', 'ColIndexText', 'ColSpan', 'Description', 'KeyShortcuts',
	'Label', 'Level', 'Placeholder', 'PosInSet', 'Relevant', 'RoleDescription', 'RowCount', 'RowIndex', 'RowIndexText', 'RowSpan', 'SetSize',
	'ValueMax', 'ValueMin', 'ValueNow', 'ValueText'].map((n) => ['aria' + n, 'aria-' + lower(n), 'q']),
	[['Atomic', '', 'false', 'false', null], ['AutoComplete', 'inline list both none', undefined, 'none', 'none'], ['Busy', '', 'false', 'false', 'false'],
	['Checked', 'mixed', null, null, null], ['Current', 'page step location date time', 'false', 'true', 'false'], ['Disabled', '', 'false', 'false', 'false'],
	['Expanded', '', null, null, null], ['HasPopup', 'menu dialog listbox tree grid', undefined, 'false', null], ['Hidden', '', 'false', 'false', 'false'],
	['Invalid', 'spelling grammar', 'false', 'true', 'false'], ['Live', 'polite assertive off', undefined, 'off', 'off'], ['Modal', '', 'false', 'false', 'false'],
	['MultiLine', '', 'false', 'false', 'false'], ['MultiSelectable', '', 'false', 'false', 'false'], ['Orientation', 'horizontal vertical', null, null, null],
	['Pressed', 'mixed', null, null, null], ['ReadOnly', '', 'false', 'false', 'false'], ['Required', '', 'false', 'false', 'false'],
	['Selected', '', null, null, null], ['Sort', 'ascending descending other none', undefined, 'none', 'none']].map(([n, k, empty, i, m]) =>
		['aria' + n, 'aria-' + lower(n), 'e', {k: k.split(' ').filter((x) => x).concat(/AutoComplete|Live|Orientation|Sort/.test(n) ? [] : ['true', 'false']), c: empty === undefined ? {} : {'': empty}, i, m: null, z: true}])));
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
// (HTML 6.8.7, 6.8.8: a form's controls have the form's where they say nothing)
const FORMCASED = new Set(['button', 'fieldset', 'input', 'output', 'select', 'textarea']);
const formsattr = (i, a) => {
	const v = N.attr(i, a);
	if (v !== null && (v !== '' || a !== 'autocapitalize') || !FORMCASED.has(N.name(i)))
		return v;
	const f = formowner(i);
	return f ? N.attr(f, a) : v;
};
defineProperty(HTMLElement.prototype, 'autocapitalize', {
	get() {
		const v = formsattr(idof(this), 'autocapitalize');
		if (v === null || v === '')
			return '';
		switch (lowascii(v)) {
		case 'none': case 'off': return 'none';
		case 'words': return 'words';
		case 'characters': return 'characters';
		}
		return 'sentences';
	},
	set(v) { setattr(idof(this), 'autocapitalize', str(v)); }, enumerable: true, configurable: true});
defineProperty(HTMLElement.prototype, 'autocorrect', {
	get() {
		const i = idof(this);
		if (N.name(i) === 'input' && /^(?:password|url|email)$/.test(lowertype(i)))
			return false;
		const v = formsattr(i, 'autocorrect');
		return v === null || lowascii(v) !== 'off';
	},
	set(v) { setattr(idof(this), 'autocorrect', v ? 'on' : 'off'); }, enumerable: true, configurable: true});
// given by a script it is not put in the attribute, which style sheets can read
const NONCES = new WeakMap();	// element -> [its nonce, the attribute then]
// (focusgroup: keys.js)
reflect(HTMLElement, [['focusGroup', 'focusgroup', 't'], ['focusGroupStart', 'focusgroupstart', 'b']]);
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

function hrefof(a, C) {
	if (!(a instanceof C))
		throw new TypeError('Illegal invocation');
	return urlattr(idof(a), 'href');
}
const HTMLAnchorElement = htmlclass('HTMLAnchorElement', ['a'], [['href', 'href', 'u'], ['target'],
	['rel'], ['relList', 'rel', 't'], ['download'], ['hreflang'], ['type'], REFERRER, ['ping'],
	['coords'], ['charset'], ['name'], ['rev'], ['shape']]);
hidden(HTMLAnchorElement.prototype, {toString() { return hrefof(this, HTMLAnchorElement); }});
defineProperty(HTMLAnchorElement.prototype, 'text', {get() { return this.textContent; }, set(v) { this.textContent = v; }, configurable: true});
urlparts(HTMLAnchorElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : parseurl(h.trim(), baseurl()); },
	(a, v) => setattr(idof(a), 'href', v));
const HTMLAreaElement = htmlclass('HTMLAreaElement', ['area'], [['href', 'href', 'u'], ['alt'], ['coords'], ['shape'], ['target'], ['rel'],
	['relList', 'rel', 't'], ['download'], ['ping'], REFERRER, ['hreflang'], ['type'], ['noHref', 'nohref', 'b']]);
urlparts(HTMLAreaElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : parseurl(h.trim(), baseurl()); },
	(a, v) => setattr(idof(a), 'href', v));
hidden(HTMLAreaElement.prototype, {toString() { return hrefof(this, HTMLAreaElement); }});
const HTMLScriptElement = htmlclass('HTMLScriptElement', ['script'], [['src', 'src', 'u'], ['type'],
	['charset'], ['defer', 'defer', 'b'], ['noModule', 'nomodule', 'b'], ['integrity'], CROSSORIGIN,
	REFERRER, ['event'], ['htmlFor', 'for'], PRIORITY]);
defineProperty(HTMLScriptElement.prototype, 'async', {
	get() { return N.attr(idof(this), 'async') !== null || !PARSERSCRIPT.has(idof(this)) && !ASYNCOFF.has(idof(this)); },
	set(v) { if (v) setattr(idof(this), 'async', ''); else { delattr(idof(this), 'async'); ASYNCOFF.add(idof(this)); } },
	configurable: true});
defineProperty(HTMLScriptElement.prototype, 'text', {get() { return scripttext(idof(this)); }, set(v) { this.textContent = str(v); }, configurable: true});
reflect(HTMLScriptElement, [['blocking', 'blocking', 't']]);
hidden(HTMLScriptElement, {supports(t) { return t === 'classic' || t === 'module'; }});
const HTMLLinkElement = htmlclass('HTMLLinkElement', ['link'], [['href', 'href', 'u'], ['blocking', 'blocking', 't'], ['rel'], ['relList', 'rel', 't'], ['type'],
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
const IMAGEDIMS = {};
for (const d of ['width', 'height'])
	defineProperty(HTMLImageElement.prototype, d, IMAGEDIMS[d] = {
		get() {
			const b = N.box(idof(this));
			if (b[0]) {	// (its content box's)
				let x = b[d === 'width' ? 3 : 4];
				for (const e of d === 'width' ? ['left', 'right'] : ['top', 'bottom'])
					x -= (parseFloat(N.computed(idof(this), 'border-' + e + '-width')) || 0) + (parseFloat(N.computed(idof(this), 'padding-' + e)) || 0);
				return Math.max(0, Math.round(x));
			}
			const v = parseInt(N.attr(idof(this), d), 10);
			return isNaN(v) || v < 0 ? this[d === 'width' ? 'naturalWidth' : 'naturalHeight'] ?? N.image(idof(this))[d === 'width' ? 1 : 2] : v + 0;
		},
		set(v) { v >>>= 0; setattr(idof(this), d, str(v > MAXINT ? 0 : v)); },
		configurable: true});
const imgurl = (i) => N.ns(i) === 1 ? N.attr(i, 'href') ?? N.attr(i, 'xlink:href') : N.computed(i, '\0currentsrc');
const DECODE = {decode() {
	const i = idof(this);
	const bad = () => domerr('EncodingError', 'The source image cannot be decoded.');
	if (!imgsource(i))
		return Promise.reject(bad());
	if (connected(i))
		return new Promise((ok, no) => {
			const at = imgurl(i);
			let n = 0;
			const look = () => {
				const st = connected(i) && imgurl(i) === at ? N.image(i)[0] : 2;
				st === 0 ? settimer(look, ++n < 10 ? 50 : 250, [], false) : st === 1 ? ok() : no(bad());
			};
			queueMicrotask(look);
		});
	return new Promise((ok, no) => {
		const src = imgurl(i), had = DECODED.has(src), d = loosefetch(i);
		const end = () => d.st === 1 ? ok() : no(bad());
		DECODED.add(src);
		if (d.st !== 0)
			end();
		else
			d.then.push(end), DECODING.set(i, [...DECODING.get(i) || [], (s, same) => !had && !same || s !== src ? (no(bad()), true) : false]);	// (one had before is not fetched again)
	});
}};
hidden(HTMLImageElement.prototype, DECODE);
// images not in the document: node -> {url, st: 0 coming, 1 come, 2
// failed, size, then: what waits for it}
const LOOSEIMG = new Map();
const HADIMG = new Map();	// the sizes of those had, by URL (HTML's list of available images)
function loosefetch(i) {
	const src = imgurl(i), url = !src ? null : resolve(src.trim());
	let d = LOOSEIMG.get(i);
	if (d && d.url === url)
		return d;
	d = {url, st: 0, size: [0, 0], then: []};
	LOOSEIMG.set(i, d);
	const end = (st) => {
		if (LOOSEIMG.get(i) !== d)
			return;
		d.st = st;
		IMGTOLD.add(i);
		if (!connected(i))
			fire(wrap(i), st === 1 ? 'load' : 'error', {});
		for (const f of d.then.splice(0))
			f();
	};
	if (url === null) {
		queuetask(() => end(2));
		return d;
	}
	if (HADIMG.has(url)) {
		[d.st, d.size] = [1, HADIMG.get(url)];
		queuetask(() => end(1));
		return d;
	}
	startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) => {
		if (err !== undefined)
			return end(2);
		const b = bodybytes(body), size = imagesize(b);
		if (!size)
			return end(2);
		d.size = size;
		HADIMG.set(url, size);
		end(1);
	}, 'img');
	return d;
}
function heard(i, types = ['load', 'error']) {
	const w = wrap(i), m = LISTENERS.get(w);
	return types.some((t) => !!w['on' + t]) || !!m && types.some((t) => { const l = m.get(t); return !!l && l.length > 0; });
}
function loosewait(i) {
	LOOSEIMG.delete(i);
	undecode(i, true);
	queuetask(() => {
		if (!connected(i) && imgsource(i) && lowascii(N.attr(i, 'loading') || '') !== 'lazy' && (heard(i) || drawnon && readystate !== 'complete'))
			loosefetch(i);	// (one made to be drawn, too)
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
function imgsource(i) {
	if (N.ns(i) === 1)
		return N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null;
	if (N.attr(i, 'src') !== null || N.attr(i, 'srcset') !== null)
		return true;
	const p = N.parent(i);
	if (p && N.name(p) === 'picture' && N.ns(p) === 0)
		for (let c = N.first(p); c && c !== i; c = N.next(c))
			if (N.kind(c) === ELEMENT && N.name(c) === 'source' && N.attr(c, 'srcset') !== null)
				return true;
	return false;
}
// whether i's src says nothing, and nothing else does
const noimage = (i) => N.attr(i, 'src') === '' && N.attr(i, 'srcset') === null && !N.computed(i, '\0currentsrc');
defineProperty(HTMLImageElement.prototype, 'complete', {get() {
	const i = idof(this);
	if (!connected(i)) {
		return !imgsource(i) || noimage(i) || (IMGTOLD.has(i) && !LOOSEIMG.has(i)) || loosefetch(i).st !== 0;
	}
	return !imgsource(i) || noimage(i) || N.image(i)[0] !== 0;
}, configurable: true});
for (const [p, side, k] of [['x', 'Left', 1], ['y', 'Top', 2]])	// where it is in the page, transforms aside; 0 with no box
	defineProperty(HTMLImageElement.prototype, p, {get() {
		let v = 0;
		if (N.box(idof(this))[0])
			for (let e = this, on = null; e; on = e, e = e.offsetParent) {
				const i = idof(e), b = firstbox(i);
				v += (N.name(i) === 'body' ? 0 : offsetpos1(i, k, b)) + (on ? e['client' + side] * zoomby(i, b[0]) : 0);
			}
		else {
			// in contents that are skipped, which are laid out for no
			// script here: where they begin (content-visibility-img)
			let i = idof(this);
			while (i && !N.box(i)[0] && N.computed(i, 'display') !== 'none')
				i = N.parent(i);
			if (i && N.box(i)[0] && N.computed(i, 'content-visibility') === 'hidden') {
				for (let e = wrap(i); e; e = e.offsetParent)
					v += e['offset' + side] + e['client' + side];
				v += parseFloat(N.computed(i, 'padding-' + side.toLowerCase())) || 0;
			}
		}
		return v;
	}, enumerable: true, configurable: true});
for (const [p, k] of [['naturalWidth', 1], ['naturalHeight', 2]])
	defineProperty(HTMLImageElement.prototype, p, {get() {
		const i = idof(this);
		if (connected(i))
			return N.image(i)[k];
		const d = LOOSEIMG.get(i);
		return d && d.st === 1 ? Math.trunc(d.size[k - 1] / (+N.computed(i, '\0density') || 1)) : 0;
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
	const rel = N.attr(i, 'rel') || '';
	const href = /(^|\s)preload(\s|$)/i.test(rel) && N.attr(i, 'imagesrcset') !== null && /^image$/i.test(N.attr(i, 'as') || '') ?
		N.computed(i, '\0currentsrc') : N.attr(i, 'href');
	if (!href || href.trim() === '' || !LINKRELS.test(rel))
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
	if (!fetchit && !heard(i, ['error'])) {
		queuetask(() => tell('load'));
		return;
	}
	if (/(^|\s)stylesheet(\s|$)/i.test(rel))
		sheetgot(url, 0, (ok) => tell(ok ? 'load' : 'error'));
	else
		startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) =>
			tell(err !== undefined || status < 200 || status >= 300 ? 'error' : 'load'), 'link');
}
// done is told whether the style sheet at url came, and was one, with
// every sheet it imports (HTML 4.6.7.13: critical subresources)
function sheetgot(url, depth, done) {
	startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) => {
		if (err !== undefined || status < 200 || status >= 300)
			return done(false);
		const h = parseheaders(header || "");
		const type = lowascii((h.get('content-type') || '').split(';')[0].trim());
		const known = /^[^\/\s]+\/[^\/\s]+$/.test(type);
		if (type !== 'text/css' && (/nosniff/i.test(h.get('x-content-type-options') || '') ||
		    known && (document.compatMode === 'CSS1Compat' || new URL(u || url).origin !== location.origin ||
		    // (sent on, and back here: by another origin, as far as is known here)
		    u && u.replace(/#.*/, '') !== url.replace(/#.*/, ''))))
			return done(false);
		importsgot(body || '', u || url, depth, done);
	});
}
function importsgot(text, base, depth, done) {
	const urls = [];
	let t = text.replace(/\/\*[^]*?\*\//g, '');
	for (let m; m = /^\s*(?:@charset[^;]*;|@layer[^;{]*;|@import\s+(?:url\(\s*(?:"([^"]*)"|'([^']*)'|([^)"']*?))\s*\)|"([^"]*)"|'([^']*)')([^;]*)(?:;|$))/i.exec(t); t = t.slice(m[0].length)) {
		const u = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5];
		if (u !== undefined)
			try { urls.push(new URL(u, base).href); } catch (x) { return done(false); }
	}
	if (!urls.length || depth > 4)
		return done(true);
	let left = urls.length, ok = true;
	for (const u of urls)
		sheetgot(u, depth + 1, (got) => { ok = ok && got; if (!--left) done(ok); });
}
// A <style>'s: told once its text, or its being in the page, has
// changed, after its imports; asked for only where something listens
const STYLETOLD = new Map();
function stylewait(i) {
	if (STYLETOLD.has(i))
		return;
	STYLETOLD.set(i, true);
	queuetask(() => {
		STYLETOLD.delete(i);
		if (!connected(i) || !heard(i) || !/^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || ''))
			return;
		importsgot(N.textof(i), document.baseURI, 0, (ok) => { if (connected(i)) fire(wrap(i), ok ? 'load' : 'error', {}); });
	});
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
			['object', 'embed'].includes(N.name(i)) ? objectwait(i, 0) : fire(wrap(i), 'load', {});
	});
}
// an object's data is sent for when it is laid out: told of when it has come
function objectwait(i, asked) {
	if (!connected(i))
		return;
	const st = N.image(i)[0];
	const u = N.attr(i, N.name(i) === 'object' ? 'data' : 'src');
	if (st === 0)
		settimer(objectwait, asked < 40 ? asked < 4 ? 10 : 100 : 1000, [i, asked + 1], false);
	else
		fire(wrap(i), st === 2 && N.name(i) === 'object' && u !== null && !/^\s*about:blank/i.test(u) ? 'error' : 'load', {});
}

// Its load or error event, when the page has it or has failed to get
// it: asked for, as the page tells a realm nothing; often at first,
// when most come, then each second (an image far down the page comes
// when the view nears it).
const IMGWAIT = new Set(), IMGTOLD = new Set();
let imgtimer = 0, imgasked = 0;
function imgwait(i) {
	IMGTOLD.delete(i);
	if (!imgsource(i))
		return;
	IMGWAIT.add(i);
	if (!imgtimer) {
		imgasked = 0;
		imgtimer = settimer(imgask, 100, [], false);
	}
}
// An image's data is updated for more than its own src: HTML 4.8.4.3's
// relevant mutations
const DECODED = new Set();	// what decode() has been asked of
const DECODING = new Map();	// decode()'s refusals, by the img its picture changes under
function undecode(i, same) {	// i's picture may be another; same: and it is not where i is that changed
	if (!DECODING.has(i))
		return;
	const src = imgurl(i), l = DECODING.get(i);
	DECODING.delete(i);
	const left = l.filter((f) => !f(src, same));
	left.length && DECODING.set(i, left);
}
function imgagain(i) {
	undecode(i, false);
	if (!loading)
		connected(i) ? imgwait(i) : loosewait(i);
}
const inpicture = (p) => p && N.kind(p) === ELEMENT && N.name(p) === 'picture' && N.ns(p) === 0;
function pictured(n, p, next) {	// n put in p before next, or taken from there
	if (loading || !inpicture(p) || N.kind(n) !== ELEMENT || N.ns(n) !== 0)
		return;
	if (N.name(n) === 'img')
		imgagain(n);
	else if (N.name(n) === 'source')
		sourced(next);
}
function sourced(c) {	// a source before c changed
	for (; c; c = N.next(c))
		if (N.kind(c) === ELEMENT && N.name(c) === 'img' && N.ns(c) === 0)
			imgagain(c);
}
const corsstate = (v) => v === null || v === undefined ? 0 : lowascii(v) === 'use-credentials' ? 2 : 1;
const refstate = (v) => v && REFERRER[3].k.includes(lowascii(v)) ? lowascii(v) : '';
function imgchanged(i, name, old, v) {
	if (N.ns(i) !== 0 || loading)
		return;
	if (N.name(i) === 'img') {
		if (name === 'sizes' && imgsource(i) || name === 'crossorigin' && corsstate(old) !== corsstate(v) ||
		    name === 'referrerpolicy' && refstate(old) !== refstate(v))
			imgagain(i);
	} else if (N.name(i) === 'source' && inpicture(N.parent(i)) && ['srcset', 'sizes', 'media', 'type', 'width', 'height'].includes(name))
		sourced(N.next(i));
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
		IMGTOLD.add(i);
		fire(wrap(i), st === 1 ? 'load' : 'error', {});
	}
	if (IMGWAIT.size)
		imgtimer = settimer(imgask, ++imgasked < 40 ? 250 : 1000, [], false);
}
defineProperty(HTMLImageElement.prototype, 'currentSrc', {get() { const u = N.computed(idof(this), '\0currentsrc'); return u ? resolve(u) ?? u : ''; }, enumerable: true, configurable: true});

// the form control i is in (HTML §4.10.17.3): the one its form attribute
// names, by id in its tree, else the form it is in; not one round a
// template's content, which is not in the document; 0 if none
function formowner(i) {
	const f = N.attr(i, 'form');
	if (f !== null && connected(i)) {
		const e = f === '' ? 0 : N.descendants(treeroot(i), 'id', f);
		return e && N.name(e) === 'form' && N.ns(e) === 0 ? e : 0;
	}
	const m = N.attr(i, '\0form');	// (the form open when the parser made it: html.b)
	if (m !== null && N.name(+m) === 'form' && treeroot(+m) === treeroot(i))
		return +m;
	for (let p = N.parent(i); p && N.kind(p) === ELEMENT; p = N.parent(p))
		if (N.ns(p) === 0 && (N.name(p) === 'form' || N.name(p) === 'template'))
			return N.name(p) === 'form' ? p : 0;
	return 0;
}

// form's controls of the kinds sel names, in tree order
function formcontrols(form, sel) {
	if (sel.startsWith('input,select,textarea'))	// (and the page's own kinds, internals.js)
		for (const [name, d] of CUSTOM)
			if (d.face)
				sel += ',' + name.replace(/[^-_a-z0-9]/g, '\\$&');
	return select(treeroot(form), sel, true).filter((c) => formowner(c) === form);
}

function formcontrol(C) {
	defineProperty(C.prototype, 'form', {
		get() { return wrap(formowner(idof(this))); }, configurable: true});
}

// what a submit button says in its form's place
const SUBMITS = [['formAction', 'formaction', 'u'], ['formEnctype', 'formenctype', 'e', ENCTYPES],
	['formNoValidate', 'formnovalidate', 'b'], ['formTarget', 'formtarget'],
	['popoverTargetAction', 'popovertargetaction', 'e', {k: ['toggle', 'show', 'hide'], m: 'toggle'}]];

// Charon keeps a control's state in its attributes: the value attribute
// is the value, checked is checkedness
const HTMLInputElement = htmlclass('HTMLInputElement', ['input'], [['name'], ['disabled', 'disabled', 'b'],
	['placeholder'], ['readOnly', 'readonly', 'b'], ['required', 'required', 'b'],
	['accept'], ['alt'], ['max'], ['min'], ['step'], ['pattern'], ['multiple', 'multiple', 'b'],
	['maxLength', 'maxlength', 'N', -1], ['minLength', 'minlength', 'N', -1], ['size', 'size', 'P', 20],
	['src', 'src', 'u'], ...SUBMITS, ['formMethod', 'formmethod', 'e', {k: ['get', 'post'], i: 'get'}], ['dirName', 'dirname'],
	['align'], ['useMap', 'usemap'], ['width', 'width', 'U'], ['height', 'height', 'U'],
	['defaultValue', 'value'], ['defaultChecked', 'checked', 'b'], ['switch', 'switch', 'b']]);
defineProperty(HTMLInputElement.prototype, 'indeterminate', {
	get() { return N.attr(idof(this), '\u0000indeterminate') !== null; },
	set(v) { if (v) N.setattr(idof(this), '\u0000indeterminate', ''); else N.delattr(idof(this), '\u0000indeterminate'); }, enumerable: true, configurable: true});
defineProperty(HTMLInputElement.prototype, 'type', {
	get() {
		const t = lowascii(N.attr(idof(this), 'type') || '');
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
const setstate = (i, name, v) => { wasmark(i, name); N.setattr(i, name, v); };
const unsetstate = (i, name) => { wasmark(i, name); N.delattr(i, name); };
const unmark = (i, name) => {
	const v = N.attr(i, '\u0000was-' + name);
	if (v === null)
		return;
	N.delattr(i, '\u0000was-' + name);
	if (v === '')
		N.delattr(i, name);
	else
		N.setattr(i, name, v.slice(1));
};
const INPUTTYPES = new Set(['hidden', 'text', 'search', 'tel', 'url', 'email', 'password', 'date', 'month',
	'week', 'time', 'datetime-local', 'number', 'range', 'color', 'checkbox', 'radio', 'file', 'submit',
	'image', 'reset', 'button']);
defineProperty(HTMLInputElement.prototype, 'checked', {
	get() { return N.attr(idof(this), 'checked') !== null; },
	set(v) {
		const i = idof(this);
		if (v) {
			if (this.type === 'radio' && this.name)
				for (const r of radiogroup(i))
					if (r !== i && N.attr(r, 'checked') !== null)
						unsetstate(r, 'checked');
			setstate(i, 'checked', '');
		} else
			unsetstate(i, 'checked');
	}, configurable: true});
for (const d of ['width', 'height'])
	defineProperty(HTMLInputElement.prototype, d, {
		get() { return this.type === 'image' ? IMAGEDIMS[d].get.call(this) : 0; },
		set: IMAGEDIMS[d].set, enumerable: true, configurable: true});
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
// selectionchange at a text control, once for what a task changed
const SELTOLD = new Set();
function seltold(i) {
	if (SELTOLD.has(i))
		return;
	SELTOLD.add(i);
	settimer(() => { SELTOLD.delete(i); fire(wrap(i), 'selectionchange', {bubbles: true}); }, 0, [], false);
}
function textcontrol(C) {
	const texty = (el) => el instanceof HTMLTextAreaElement || ['text', 'search', 'url', 'tel', 'password'].includes(el.type);
	const need = (el) => {
		if (!texty(el))
			throw domerr('InvalidStateError', "The input element's type ('" + el.type + "') does not support selection.");
	};
	const sel = (el) => {
		const n = el.value.length, v = ctlsel.get(idof(el)) || [0, 0, 'none'];
		return [Math.min(v[0], n), Math.min(v[1], n), v[2]];
	};
	const set = (el, s, e, d) => {
		const n = el.value.length;
		e = Math.min(e, n);
		s = Math.min(s, e);
		const [a, b, c] = sel(el);
		d = d === 'forward' || d === 'backward' ? d : 'none';
		ctlsel.set(idof(el), [s, e, d]);
		if (a !== s || b !== e || c !== d) {
			settimer(() => fire(el, 'select', {bubbles: true}), 0, [], false);
			seltold(idof(el));
		}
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
			if (arguments.length === 0)
				throw new TypeError('1 argument required, but only 0 present.');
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
			ctlsel.set(idof(this), [a, b, d]);	// (moved below, and told of if it is)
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

// a select's open picker closes once either stops having its base
// appearance, when the page is next drawn (HTML 4.10.7.3)
let pickerwatch = 0, pickerwas = false;
function pickerbased() {
	const i = pickerwatch;
	if (!element(i) || N.attr(i, '\u0000select-open') === null) {
		pickerwas = false;
		return;
	}
	const base = N.computed(i, 'appearance') === 'base-select' && N.computed(i, '::picker(select) appearance') === 'base-select';
	if (pickerwas && !base)
		N.delattr(i, '\u0000select-open');
	pickerwas = base;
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
	pickerwatch = i;
	pickerwas = false;
	pickerbased();
};

hidden(HTMLInputElement.prototype, {
	showPicker() {
		const i = idof(this), t = lowertype(i);
		if (isdisabled(i) || N.attr(i, 'readonly') !== null && FORREADONLY.has(t))
			throw domerr('InvalidStateError', "Failed to execute 'showPicker' on 'HTMLInputElement': HTMLInputElement::showPicker() cannot be used on immutable controls.");
		if (!isactive())
			throw domerr('NotAllowedError', "Failed to execute 'showPicker' on 'HTMLInputElement': HTMLInputElement::showPicker() requires a user gesture.");
		consumeactivation();
	},
});
textcontrol(HTMLInputElement);
formcontrol(HTMLInputElement);
const HTMLTextAreaElement = htmlclass('HTMLTextAreaElement', ['textarea'], [['name'], ['disabled', 'disabled', 'b'],
	['placeholder'], ['readOnly', 'readonly', 'b'], ['required', 'required', 'b'], ['rows', 'rows', 'F', 2],
	['cols', 'cols', 'F', 20], ['wrap'], ['maxLength', 'maxlength', 'N', -1],
	['minLength', 'minlength', 'N', -1], ['dirName', 'dirname']]);
// (its value is its text: what is in its other children, which only a
// script can give it, is none of it)
const CHANGEDTEXT = new Set();	// textareas a script has given a value
const owntext = (i) => {
	if (!N.children(i, true).length)
		return N.textof(i);
	let r = '';
	for (let c = N.first(i); c; c = N.next(c))
		if (N.kind(c) === TEXT)
			r += N.data(c);
	return r;
};
defineProperty(HTMLTextAreaElement.prototype, 'value', {
	get() { const v = owntext(idof(this)); return v.includes('\r') ? v.replace(/\r\n?/g, '\n') : v; },
	set(v) {
		const i = idof(this), old = this.value;
		CHANGEDTEXT.add(i);
		if (!TEXTDEFAULTS.has(i))
			TEXTDEFAULTS.set(i, old);
		this.textContent = v === null ? '' : v;
		if ((v = this.value) !== old)
			ctlsel.set(i, [v.length, v.length, 'none']);
	}, configurable: true});
// what a textarea held before its value was set: what reset gives it back
// (its text is its value here, HTML 4.10.11)
const TEXTDEFAULTS = new Map();
defineProperty(HTMLTextAreaElement.prototype, 'defaultValue', {
	get() { const i = idof(this); return TEXTDEFAULTS.has(i) ? TEXTDEFAULTS.get(i) : owntext(i); },
	set(v) {
		const i = idof(this);
		v = str(v);
		if (TEXTDEFAULTS.has(i))
			TEXTDEFAULTS.set(i, v);
		else
			this.textContent = v;
	}, configurable: true});
defineProperty(HTMLTextAreaElement.prototype, 'type', {get() { return 'textarea'; }, configurable: true});
textcontrol(HTMLTextAreaElement);
formcontrol(HTMLTextAreaElement);
const HTMLButtonElement = htmlclass('HTMLButtonElement', ['button'], [['name'], ['disabled', 'disabled', 'b'],
	['value'], ...SUBMITS, ['formMethod', 'formmethod', 'e', {k: ['get', 'post', 'dialog'], i: 'get'}]]);
formcontrol(HTMLButtonElement);
// the option of a select with none selected that it shows as though it were: 0 for none
function groupoff(o) {	// whether an option's group is disabled
	for (let p = N.parent(o); p && N.kind(p) === ELEMENT && !['select', 'option', 'hr', 'datalist'].includes(N.name(p)); p = N.parent(p))
		if (N.name(p) === 'optgroup')
			return N.attr(p, 'disabled') !== null;
	return false;
}
function shownoption(s) {
	if (N.attr(s, 'multiple') !== null || parseInt(N.attr(s, 'size') || '1') > 1 || N.attr(s, '\u0000none') !== null)
		return 0;
	let first = 0;
	for (const o of select(s, 'option', true)) {
		if (N.attr(o, 'selected') !== null)
			return 0;
		if (!first && N.attr(o, 'disabled') === null && !groupoff(o))
			first = o;
	}
	return first;
}
const HTMLOptionElement = htmlclass('HTMLOptionElement', ['option'], [['disabled', 'disabled', 'b'], ['label'],
	['defaultSelected', 'selected', 'b']]);
// an option's text: its scripts' left out, its blanks as one (HTML 4.10.10)
function optiontext(i) {
	let s = '';
	const go = (n) => {
		for (let c = N.first(n); c; c = N.next(c)) {
			const k = N.kind(c);
			if (k === TEXT)
				s += N.data(c);
			else if (k === ELEMENT && !(N.name(c) === 'script' && [HTMLNS, SVGNS].includes(wrap(c).namespaceURI)))
				go(c);
		}
	};
	if (N.descendants(i, 'name', 'script').length)
		go(i);
	else
		s = N.textof(i);
	return s.replace(/[\t\n\f\r ]+/g, ' ').replace(/^ | $/g, '');
}
defineProperty(HTMLOptionElement.prototype, 'label', {
	get() { const v = this.getAttributeNS(null, 'label'); return v === null ? optiontext(idof(this)) : v; },
	set(v) { setattr(idof(this), 'label', str(v)); }, enumerable: true, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'value', {
	get() { const v = N.attr(idof(this), 'value'); return v === null ? optiontext(idof(this)) : v; },
	set(v) { setattr(idof(this), 'value', str(v)); }, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'text', {get() { return optiontext(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'selected', {
	get() {
		const i = idof(this);
		if (N.attr(i, 'selected') !== null)
			return true;
		// the one a list that drops down shows with none chosen (HTML 4.10.7)
		const sel = this.closest('select');
		return !!sel && shownoption(idof(sel)) === i;
	},
	set(v) {
		const i = idof(this);
		const sel = this.closest('select');
		if (v && sel && !sel.multiple)
			for (const o of select(idof(sel), 'option', true))
				unsetstate(o, 'selected');
		if (v) setstate(i, 'selected', ''); else unsetstate(i, 'selected');
		if (sel) {
			N.attr(idof(sel), '\u0000none') !== null && N.delattr(idof(sel), '\u0000none');
			mirrorselect(idof(sel));
		}
	}, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'index', {get() {
	const sel = this.closest('select');
	return sel ? select(idof(sel), 'option', true).indexOf(idof(this)) : 0;
}, configurable: true});
// its select's (HTML 4.10.10), a select it is an option of
defineProperty(HTMLOptionElement.prototype, 'form', {get() {
	let groups = 0;
	for (let p = N.parent(idof(this)); p; p = N.parent(p)) {
		const t = N.ns(p) === 0 ? N.name(p) : '';
		if (t === 'select')
			return wrap(formowner(p));
		if (t === 'datalist' || t === 'hr' || t === 'option' || t === 'optgroup' && groups++)
			return null;
	}
	return null;
}, configurable: true});
const HTMLSelectElement = htmlclass('HTMLSelectElement', ['select'], [['name'], ['disabled', 'disabled', 'b'],
	['multiple', 'multiple', 'b'], ['required', 'required', 'b'], ['size', 'size', 'U', 0]]);
class HTMLOptionsCollection extends HTMLCollection {
	get length() { return super.length; }
	set length(n) { OPTIONSOF.get(this).length = n; }
	add(o, before) { OPTIONSOF.get(this).add(o, before); }
	remove(k) { OPTIONSOF.get(this).remove(+k); }
	get selectedIndex() { return OPTIONSOF.get(this).selectedIndex; }
	set selectedIndex(v) { OPTIONSOF.get(this).selectedIndex = v; }
}
// select[k] is its option k: a property of its class's for each there has been one of
let NUMBERED = 0;
function selectnumbers(n) {
	for (n = Math.min(n, 5000); NUMBERED < n; NUMBERED++) {
		const k = NUMBERED;
		defineProperty(HTMLSelectElement.prototype, k, {get() { return this.item(k) || undefined; }, set(o) { this.options[k] = o; }, configurable: true});
	}
}
const OPTIONSOF = new WeakMap();
globals({HTMLOptionsCollection});
defineProperty(HTMLSelectElement.prototype, 'options', {get() {
	const i = idof(this), l = live(this, 'options', () => select(i, 'option', true), {C: HTMLOptionsCollection, put: (k, o) => {
		if (o === null || o === undefined) {
			this.remove(k);
			return;
		}
		if (!(o instanceof HTMLOptionElement))
			throw new TypeError("Failed to set an indexed property on 'HTMLOptionsCollection': parameter 2 is not of type 'HTMLOptionElement'.");
		const n = this.length;
		if (k >= n) {
			this.length = k;
			this.appendChild(o);
		} else
			this.item(k).replaceWith(o);
	}});
	OPTIONSOF.set(l, this);
	return l;
}, enumerable: true, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'selectedOptions', {get() {
	const i = idof(this);
	return live(this, 'selectedOptions', () => select(i, 'option', true).filter((o) => wrap(o).selected), {gen: byany});
}, enumerable: true, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'selectedIndex', {
	get() {
		const os = select(idof(this), 'option', true);
		const k = os.findIndex((o) => N.attr(o, 'selected') !== null);
		return k >= 0 || this.multiple ? k : os.indexOf(shownoption(idof(this)));
	},
	set(v) {
		const os = select(idof(this), 'option', true);
		for (const o of os)
			unsetstate(o, 'selected');
		const i = idof(this);
		if (v >= 0 && v < os.length) {
			setstate(os[v], 'selected', '');
			N.attr(i, '\u0000none') !== null && N.delattr(i, '\u0000none');
		} else
			N.setattr(i, '\u0000none', '');	// (none, till options come or go)
		mirrorselect(i, true);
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
		if (isdisabled(idof(this)))
			throw domerr('InvalidStateError', "Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() cannot be used on immutable controls.");
		if (!isactive())
			throw domerr('NotAllowedError', "Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() requires a user gesture.");
		consumeactivation();
		if (!N.box(idof(this))[0])
			throw domerr('NotSupportedError', "Failed to execute 'showPicker' on 'HTMLSelectElement': the element is not being rendered.");
		dropdown(this, true);
	},
	item(k) { return wrap(select(idof(this), 'option', true)[k] || 0); },
	namedItem(name) { return this.options.namedItem(name); },
	add(o, before) {
		if (!(o instanceof HTMLOptionElement || o instanceof G.HTMLOptGroupElement))
			throw new TypeError("Failed to execute 'add' on 'HTMLSelectElement': The provided value is not of type '(HTMLOptGroupElement or HTMLOptionElement)'.");
		const at = before === null || before === undefined ? null : isnode(before) ? before : this.item(+before | 0);
		(at ? at.parentNode : this).insertBefore(o, at);
	},
	remove(k) { if (arguments.length === 0) Element.prototype.remove.call(this); else { const o = this.item(k); if (o) o.remove(); } },
});
formcontrol(HTMLSelectElement);
// the autofill detail tokens (HTML 4.10.19.7.2), in lower case; none if it is not made of them
const AUTOFILL = new Set(('name honorific-prefix given-name additional-name family-name honorific-suffix nickname username new-password current-password ' +
	'one-time-code organization-title organization street-address address-line1 address-line2 address-line3 address-level4 address-level3 address-level2 ' +
	'address-level1 country country-name postal-code cc-name cc-given-name cc-additional-name cc-family-name cc-number cc-exp cc-exp-month cc-exp-year ' +
	'cc-csc cc-type transaction-currency transaction-amount language bday bday-day bday-month bday-year sex url photo').split(' '));
const AUTOCONTACT = new Set(['tel', 'tel-country-code', 'tel-national', 'tel-area-code', 'tel-local', 'tel-local-prefix', 'tel-local-suffix', 'tel-extension', 'email', 'impp']);
for (const C of [HTMLInputElement, HTMLTextAreaElement, HTMLSelectElement])
	defineProperty(C.prototype, 'autocomplete', {
		get() {
			const l = lower(N.attr(idof(this), 'autocomplete') || '').split(/[ \t\n\f\r]+/).filter((x) => x), out = l.join(' ');
			if (!l.length)
				return '';
			if (l.length === 1 && (l[0] === 'on' || l[0] === 'off'))
				return this instanceof HTMLInputElement && this.type === 'hidden' ? '' : l[0];
			if (l[l.length - 1] === 'webauthn') {
				l.pop();
				if (!l.length)
					return out;
			}
			const f = l.pop();
			if (AUTOCONTACT.has(f)) {
				if (['home', 'work', 'mobile', 'fax', 'pager'].includes(l[l.length - 1]))
					l.pop();
			} else if (!AUTOFILL.has(f))
				return '';
			if (l[l.length - 1] === 'shipping' || l[l.length - 1] === 'billing')
				l.pop();
			if (l.length && l[l.length - 1].startsWith('section-'))
				l.pop();
			return l.length ? '' : out;
		},
		set(v) { setattr(idof(this), 'autocomplete', str(v)); },
		enumerable: true, configurable: true});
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
// and id (form.q, form.elements.q: HTML's named properties).  Several
// of a name (radio buttons) are an array with the value of the one
// checked.
const namedcontrols = (form, name) => formcontrols(form, 'input,select,textarea,button,fieldset,output,object')
	.filter((c) => N.attr(c, 'name') === name || N.attr(c, 'id') === name)
	.filter((c) => !(N.name(c) === 'input' && lowertype(c) === 'image'));
function formnamed(form, name) {
	const l = namedcontrols(form, name);
	if (l.length === 0)
		return undefined;
	if (l.length === 1)
		return wrap(l[0]);
	return live(wrap(form), 'named ' + name, () => namedcontrols(form, name), {C: RadioNodeList, gen: byattrs});
}
// several of a name: a list with the value of the radio button checked
class RadioNodeList extends NodeList {
	get value() {
		for (const c of this)
			if (c.type === 'radio' && c.checked)
				return c.value;
		return '';
	}
	set value(v) {
		v = str(v);
		for (const c of this)
			if (c.type === 'radio' && c.value === v) {
				c.checked = true;
				return;
			}
	}
}
class HTMLFormControlsCollection extends HTMLCollection {
	namedItem(name) { return (name = str(name)) in this && !(name in HTMLFormControlsCollection.prototype) ? this[name] : null; }
}
globals({RadioNodeList, HTMLFormControlsCollection});

// The names of a form's controls, then of its images with none of that
// name, are properties of it before its own class's, and one had is so
// while what had it is the form's, whatever it is called since (HTML
// 4.10.3's named properties, past names map).  They are looked up as
// they are asked for: a control put in later is there
class FormNames {
	constructor() {
		this.me = null;
		this.at = -1;
		this.names = null;
		this.past = null;	// name -> node
	}
	read() {
		const g = byattrs();
		if (this.names !== null && g === this.at)
			return this.names;
		const f = idof(this.me), m = new Map(), im = new Map();
		const add = (to, c) => {
			for (const n of [N.attr(c, 'id'), N.attr(c, 'name')])
				if (n) {
					const l = to.get(n);
					if (l === undefined)
						to.set(n, [c]);
					else if (l[l.length - 1] !== c)
						l.push(c);
				}
		};
		for (const c of formcontrols(f, 'input,select,textarea,button,fieldset,output,object'))
			if (!(N.name(c) === 'input' && lowertype(c) === 'image'))
				add(m, c);
		for (const c of N.descendants(treeroot(f), 'name', 'img'))
			if (N.ns(c) === 0 && formowner(c) === f)
				add(im, c);
		for (const [n, l] of im)
			if (!m.has(n))
				m.set(n, l);
		this.at = g;
		return this.names = m;
	}
	named(t, k) {
		if (!isnode(this.me) || typeof k !== 'string' || k === '' || k[0] === '_' && k in t)
			return undefined;
		const l = this.read().get(k);
		if (l !== undefined) {
			if (l.length > 1) {
				const h = this;
				return live(this.me, 'named ' + k, () => h.read().get(k) || [], {C: RadioNodeList, gen: byattrs});
			}
			(this.past ??= new Map()).set(k, l[0]);
			return wrap(l[0]);
		}
		const p = this.past === null ? undefined : this.past.get(k);
		if (p !== undefined) {
			if (formowner(p) === idof(this.me))
				return wrap(p);
			this.past.delete(k);
		}
		return undefined;
	}
	at_(k) {
		const n = indexed(k);
		return n < 0 || !isnode(this.me) ? undefined : ELEMENTSOF.get.call(this.me)[n];
	}
	get(t, k, r) {
		if (typeof k !== 'string' || Object.hasOwn(t, k))
			return Reflect.get(t, k, r);
		return this.at_(k) ?? this.named(t, k) ?? Reflect.get(t, k, r);
	}
	has(t, k) {
		return k in t || this.at_(k) !== undefined || this.named(t, k) !== undefined;
	}
	getOwnPropertyDescriptor(t, k) {
		const i = this.at_(k);
		if (i !== undefined)
			return {value: i, writable: false, enumerable: true, configurable: true};
		const d = Reflect.getOwnPropertyDescriptor(t, k);
		if (d)
			return d;
		const v = this.named(t, k);
		return v === undefined ? undefined : {value: v, writable: false, enumerable: false, configurable: true};
	}
	set(t, k, v, r) {
		return indexed(k) < 0 && Reflect.set(t, k, v, r);
	}
	defineProperty(t, k, d) {
		return indexed(k) < 0 && (Object.hasOwn(t, k) || this.named(t, k) === undefined) && Reflect.defineProperty(t, k, d);
	}
	deleteProperty(t, k) {
		if (indexed(k) >= 0)
			return this.at_(k) === undefined;
		return Object.hasOwn(t, k) ? Reflect.deleteProperty(t, k) : this.named(t, k) === undefined;
	}
	ownKeys(t) {
		const n = !isnode(this.me) ? 0 : ELEMENTSOF.get.call(this.me).length, r = [];
		for (let i = 0; i < n; i++)
			r.push(String(i));
		const own = Reflect.ownKeys(t);
		if (isnode(this.me))
			for (const k of this.read().keys())
				if (indexed(k) < 0 && !own.includes(k))
					r.push(k);
		return [...r, ...own];
	}
}
const FORMMETHOD = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'method');
FORMCLASS = HTMLFormElement;

defineProperty(HTMLFormElement.prototype, 'elements', {get() {
	const form = idof(this);
	return live(this, 'elements', () => formcontrols(form, 'input,select,textarea,button,fieldset,output,object')
		.filter((c) => !(N.name(c) === 'input' && lowertype(c) === 'image')),
		{C: HTMLFormControlsCollection, gen: byattrs, named: (name) => name === '' ? null : formnamed(form, name) ?? null});
}, configurable: true});
const ELEMENTSOF = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'elements');
defineProperty(HTMLFormElement.prototype, 'length', {get() { return ELEMENTSOF.get.call(this).length; }, configurable: true});
hidden(HTMLFormElement.prototype, {
	submit() { if (connected(idof(this))) submitform(idof(this), 0); },
	requestSubmit(submitter) {
		if (submitter !== undefined && submitter !== null) {
			const b = idof(submitter);
			if (!(submitter instanceof HTMLElement) || !(N.name(b) === 'button' && buttontype(b) === 'submit' ||
			    N.name(b) === 'input' && /^(submit|image)$/.test(lowertype(b))))
				throw new TypeError("Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not a submit button.");
			if (formowner(b) !== idof(this))
				throw domerr('NotFoundError', 'The specified element is not owned by this form element.');
		}
		if (!connected(idof(this)) || !maysend(idof(this), submitter ? idof(submitter) : 0))
			return;
		if (fire(this, 'submit', {bubbles: true, cancelable: true, submitter: submitter || null}, SubmitEvent))
			submitform(idof(this), submitter ? idof(submitter) : 0);
	},
	reset() {
		if (fire(this, 'reset', {bubbles: true, cancelable: true}))
			for (const c of formcontrols(idof(this), 'input,select,textarea,output')) {
				if (N.name(c) === 'output') {
					const o = wrap(c), v = o.defaultValue;
					OUTDEFAULTS.delete(o);
					o.textContent = v;
					continue;
				}
				USERED.delete(c);
				if (FACE(c)) {
					queueMicrotask(() => wrap(c).formResetCallback?.());
					continue;
				}
				unmark(c, 'value');
				unmark(c, 'checked');
				if (TEXTDEFAULTS.has(c)) {
					wrap(c).textContent = TEXTDEFAULTS.get(c);
					TEXTDEFAULTS.delete(c);
					CHANGEDTEXT.delete(c);
				}
				if (N.name(c) === 'select') {
					for (const o of select(c, 'option', true))
						unmark(o, 'selected');
					N.attr(c, '\u0000none') !== null && N.delattr(c, '\u0000none');
					mirrorselect(c);
				}
			}
	},
	checkValidity() { return checkform(idof(this), false); },
	reportValidity() { return checkform(idof(this), true); },
});
htmlclass('HTMLFieldSetElement', ['fieldset'], [['disabled', 'disabled', 'b'], ['name']]);
htmlclass('HTMLLabelElement', ['label'], [['htmlFor', 'for']]);
defineProperty(G.HTMLLabelElement.prototype, 'control', {get() { const f = N.attr(idof(this), 'for'); return f ? document.getElementById(f) : this.querySelector('input,select,textarea,button'); }, configurable: true});
defineProperty(G.HTMLFieldSetElement.prototype, 'type', {get() { idof(this); return 'fieldset'; }, enumerable: true, configurable: true});
defineProperty(G.HTMLFieldSetElement.prototype, 'elements', {get() {
	const i = idof(this);
	return live(this, 'elements', () => select(i, 'input,select,textarea,button,fieldset,output,object', true)
		.filter((c) => N.ns(c) === 0 && !(N.name(c) === 'input' && lowertype(c) === 'image')), {gen: byattrs});
}, enumerable: true, configurable: true});
htmlclass('HTMLLegendElement', ['legend'], [['align']]);
defineProperty(G.HTMLLegendElement.prototype, 'form', {get() {
	const p = N.parent(idof(this));
	return p && N.ns(p) === 0 && N.name(p) === 'fieldset' ? wrap(formowner(p)) : null;
}, enumerable: true, configurable: true});
htmlclass('HTMLOutputElement', ['output'], [['name'], ['htmlFor', 'for', 't']]);
// an output's default is its text until its value is set (HTML 4.10.12)
const OUTDEFAULTS = new WeakMap();
for (const [k, d] of Object.entries({
	type: {get() { idof(this); return 'output'; }},
	value: {get() { return N.textof(idof(this)); }, set(v) {
		v = str(v);
		if (!OUTDEFAULTS.has(this))
			OUTDEFAULTS.set(this, N.textof(idof(this)));
		this.textContent = v;
	}},
	defaultValue: {get() { return OUTDEFAULTS.has(this) ? OUTDEFAULTS.get(this) : N.textof(idof(this)); }, set(v) {
		v = str(v);
		if (OUTDEFAULTS.has(this))
			OUTDEFAULTS.set(this, v);
		else
			this.textContent = v;
	}},
}))
	defineProperty(G.HTMLOutputElement.prototype, k, Object.assign(d, {enumerable: true, configurable: true}));
htmlclass('HTMLMetaElement', ['meta'], [['name'], ['content'], ['httpEquiv', 'http-equiv'], ['charset'], ['media'], ['scheme']]);
htmlclass('HTMLStyleElement', ['style'], [['type'], ['blocking', 'blocking', 't'], ['media'], ['disabled', 'disabled', 'b']]);
defineProperty(G.HTMLStyleElement.prototype, 'sheet', {get() { const i = idof(this); return connected(i) && /^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || '') ? stylesheet(i) : null; }, enumerable: true, configurable: true});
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
const HTMLTemplateElement = htmlclass('HTMLTemplateElement', ['template'], [['htmlFor', 'for']]);
defineProperty(HTMLTemplateElement.prototype, 'content', {get() { return wrap(templatecontent(idof(this))); }, configurable: true});
const HTMLCanvasElement = htmlclass('HTMLCanvasElement', ['canvas'], [['width', 'width', 'U', 300], ['height', 'height', 'U', 150]]);
handlerprops(HTMLCanvasElement.prototype, ['paint']);
function svgesc(s) { return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;'); }
for (const [C, prop, attr] of [[HTMLInputElement, 'defaultValue', 'value'], [HTMLInputElement, 'defaultChecked', 'checked'], [HTMLOptionElement, 'defaultSelected', 'selected']]) {
	const {set} = Object.getOwnPropertyDescriptor(C.prototype, prop);
	defineProperty(C.prototype, prop, {
		get: attr === 'value' ? function () { return attrof(idof(this), attr) || ''; } : function () { return attrof(idof(this), attr) !== null; },
		set, enumerable: true, configurable: true});
}
// canvas.js
// media.js
htmlclass('HTMLSourceElement', ['source'], [['src', 'src', 'u'], ['type'], ['srcset'], ['sizes'], ['media'], ['width', 'width', 'U'], ['height', 'height', 'U']]);
htmlclass('HTMLPictureElement', ['picture']);
htmlclass('HTMLBodyElement', ['body'], [['text', 'text', 'z'], ['link', 'link', 'z'], ['vLink', 'vlink', 'z'], ['aLink', 'alink', 'z'], ['bgColor', 'bgcolor', 'z'], ['background']]);
handlerprops(G.HTMLBodyElement.prototype, WINDOWEVENTS.concat(WINDOWSTOO), true);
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
htmlclass('HTMLTableSectionElement', ['tbody', 'thead', 'tfoot'], CELLALIGN);
htmlclass('HTMLTableRowElement', ['tr'], [...CELLALIGN, ['bgColor', 'bgcolor', 'z']]);
htmlclass('HTMLTableCellElement', ['td', 'th'], [['colSpan', 'colspan', 'C', [1, 1, 1000]],
	['rowSpan', 'rowspan', 'C', [1, 0, 65534]], ['headers'], ['scope', 'scope', 'e', {k: ['row', 'col', 'rowgroup', 'colgroup']}],
	['abbr'], ['axis'], ['height'], ['width'], ['noWrap', 'nowrap', 'b'], ['bgColor', 'bgcolor', 'z'], ...CELLALIGN]);
htmlclass('HTMLTableCaptionElement', ['caption'], [['align']]);
htmlclass('HTMLTableColElement', ['col', 'colgroup'], [['span', 'span', 'C', [1, 1, 1000]], ['width'], ...CELLALIGN]);
// tables.js
htmlclass('HTMLDetailsElement', ['details'], [['open', 'open', 'b'], ['name']]);
htmlclass('HTMLDialogElement', ['dialog'], [['open', 'open', 'b']]);
// popover.js

htmlclass('HTMLMapElement', ['map'], [['name']]);
htmlclass('HTMLModElement', ['ins', 'del'], [['cite', 'cite', 'u'], ['dateTime', 'datetime']]);
htmlclass('HTMLTimeElement', ['time'], [['dateTime', 'datetime']]);
htmlclass('HTMLDataElement', ['data'], [['value']]);
htmlclass('HTMLDataListElement', ['datalist']);
htmlclass('HTMLOptGroupElement', ['optgroup'], [['disabled', 'disabled', 'b'], ['label']]);
htmlclass('HTMLProgressElement', ['progress'], [['max', 'max', 'D', 1]]);
defineProperty(G.HTMLProgressElement.prototype, 'value', {
	get() {
		const v = N.attr(idof(this), 'value'), m = v === null ? null : REAL.exec(v), n = m === null ? 0 : +m[1];
		return n > 0 && isFinite(n) ? Math.min(n, this.max) : 0;
	},
	set(v) {
		if (!isFinite(v = +v))
			throw new TypeError("Failed to set the 'value' property on 'HTMLProgressElement': The provided double value is non-finite.");
		setattr(idof(this), 'value', str(v));
	}, enumerable: true, configurable: true});
defineProperty(G.HTMLProgressElement.prototype, 'position', {
	get() { return N.attr(idof(this), 'value') === null ? -1 : this.value / this.max; }, enumerable: true, configurable: true});
{
	// HTML 4.10.14: each held to those before it
	const C = htmlclass('HTMLMeterElement', ['meter']);
	const num = (el, k) => {
		const m = /^[ \t\n\f\r]*([-+]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][-+]?\d+)?)/.exec(N.attr(idof(el), k) || '');
		const v = m ? Number(m[1]) : NaN;
		return isFinite(v) ? v : null;
	};
	const held = (v, lo, hi) => Math.min(Math.max(v, lo), hi);
	const get = {
		min: (e) => num(e, 'min') ?? 0,
		max: (e) => Math.max(num(e, 'max') ?? 1, e.min),
		value: (e) => held(num(e, 'value') ?? 0, e.min, e.max),
		low: (e) => held(num(e, 'low') ?? e.min, e.min, e.max),
		high: (e) => held(num(e, 'high') ?? e.max, e.low, e.max),
		optimum: (e) => held(num(e, 'optimum') ?? (e.min + e.max) / 2, e.min, e.max),
	};
	for (const k in get)
		defineProperty(C.prototype, k, {
			get() { return get[k](this); },
			set(v) {
				v = +v;
				if (!isFinite(v))
					throw new TypeError("Failed to set the '" + k + "' property on 'HTMLMeterElement': The provided double value is non-finite.");
				setattr(idof(this), k, String(v));
			}, enumerable: true, configurable: true});
}
// forms.js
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
	'wbr center tt big strike nobr acronym basefont marquee noembed noframes plaintext rb rtc').split(' '));

// svg.js

// interest.js

// smil.js

class MathMLElement extends Element {
	get style() { return inlinestyle(idof(this)); }
	get dataset() { return dataset(idof(this)); }
}
for (const k of ['focus', 'blur', 'tabIndex', 'autofocus', 'dataset', 'nonce', 'focusGroup', 'focusGroupStart'])
	if (Object.getOwnPropertyDescriptor(HTMLElement.prototype, k))
		defineProperty(MathMLElement.prototype, k, Object.getOwnPropertyDescriptor(HTMLElement.prototype, k));
handlerprops(MathMLElement.prototype, EVENTNAMES);
defineProperty(MathMLElement.prototype, 'attributeStyleMap', {get() { return stylemap(this); }, enumerable: true, configurable: true});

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
	before(...nodes) { CHILDNODE.before.apply(this, nodes); }
	after(...nodes) { CHILDNODE.after.apply(this, nodes); }
	replaceWith(...nodes) { CHILDNODE.replaceWith.apply(this, nodes); }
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
	get wholeText() {
		let i = idof(this), r = '';
		for (let p; (p = N.prev(i)) && N.kind(p) === TEXT; )
			i = p;
		for (; i && N.kind(i) === TEXT; i = N.next(i))
			r += N.data(i);
		return r;
	}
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
		if (s.includes('\0'))
			return m;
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
	get children() { const i = idof(this); return live(this, 'children', () => N.children(i, true)); }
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
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
	get innerHTML() { return N.markup(idof(this), false, scriptless(idof(this))); }
	set innerHTML(v) { replaceall(idof(this), fragparse(str(v), idof(this))); }
}

class ShadowRoot extends DocumentFragment {
	get host() { return this._host; }
	get mode() { return this._mode; }
	get delegatesFocus() { return !!this._delegates; }
	get slotAssignment() { return this._slots || 'named'; }
	get clonable() { return !!this._clonable; }
	get serializable() { return !!this._serial; }
	elementFromPoint(x, y) { return frompoint(idof(this), x, y); }
	elementsFromPoint(x, y) { return allfrompoint(idof(this), x, y); }
	get activeElement() {	// what has the focus, or its host that is in this tree
		if (!focused || !connected(focused))
			return null;
		for (let i = focused; ; ) {
			const r = W[treeroot(i)];
			if (r === this)
				return wrap(i);
			if (!(r instanceof ShadowRoot))
				return null;
			i = idof(r._host);
		}
	}
	get styleSheets() {
		return this._sheets || (hidden(this, {_sheets: new StyleSheetList(KEY, () => sheetsof(idof(this)))}), this._sheets);
	}
	get adoptedStyleSheets() { return adoptedget(idof(this)); }
	set adoptedStyleSheets(v) { adoptedset(idof(this), v); }
}

// the shadow trees markup declares (<template shadowrootmode>), where a
// script asks for them
function declareshadows(top) {
	for (const t of select(top, 'template[shadowrootmode]', true)) {
		const h = N.parent(t), mode = lowascii(N.attr(t, 'shadowrootmode')), has = (a) => N.attr(t, 'shadowroot' + a) !== null;
		if (!h || N.kind(h) !== ELEMENT || mode !== 'open' && mode !== 'closed')
			continue;
		let r;
		try {
			r = wrap(h).attachShadow({mode, delegatesFocus: has('delegatesfocus'), clonable: has('clonable'), serializable: has('serializable'),
				slotAssignment: lowascii(N.attr(t, 'shadowrootslotassignment') || '') === 'manual' ? 'manual' : 'named'});
		} catch (x) {
			continue;
		}
		const c = wrap(t).content;
		r.append(...c.childNodes);
		r._declared = true;
		wrap(t).remove();
		declareshadows(idof(r));
	}
}
hidden(Element.prototype, {setHTMLUnsafe(html) {
	if (arguments.length === 0)
		throw new TypeError("Failed to execute 'setHTMLUnsafe' on 'Element': 1 argument required, but only 0 present.");
	this.innerHTML = str(html);
	declareshadows(idof(this));
}});
hidden(ShadowRoot.prototype, {setHTMLUnsafe(html) {
	if (arguments.length === 0)
		throw new TypeError("Failed to execute 'setHTMLUnsafe' on 'ShadowRoot': 1 argument required, but only 0 present.");
	this.innerHTML = str(html);
	declareshadows(idof(this));
}});

// ---- custom elements ----

const SHADOWHOSTS = new Set(['article', 'aside', 'blockquote', 'body', 'div', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'main', 'nav', 'p', 'section', 'span']);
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
		const def = {name, ctor, observed: (ctor.observedAttributes && [...ctor.observedAttributes]) || [],
			face: !!ctor.formAssociated, nointernals: !!ctor.disabledFeatures && [...ctor.disabledFeatures].map(str).includes('internals')};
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
	const ahead = yettocome(i);
	delete W[i];
	if (ahead) {	// (as when the parser comes to it: what is before it is there)
		const at = lastparsed;
		lastparsed = i;
		try { upgradenow(i, def, old); } finally { lastparsed = at; }
	} else
		upgradenow(i, def, old);
}
function upgradenow(i, def, old) {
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
			try { w.attributeChangedCallback(a, null, v, null); } catch (x) { report(x); }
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

function attrchanged(i, name, old, v, of) {
	if (NAMED.size && NAMING.has(name))
		unnamed(i, name);
	if ((name === 'selected' || name === 'disabled' || name === 'multiple' || name === 'size') && N.ns(i) === 0 && ['select', 'option', 'optgroup'].includes(N.name(i)))
		optionattr(i, name, v);
	if (name === 'popover' && popshowing(i) && popof(i).mode !== popkind(i))
		hidepopover(i, true, true, false, null, true);
	if (name === 'type' && N.name(i) === 'input' && N.ns(i) === 0)
		typechanged(i, old, v);
	if ((name === 'type' || name === 'name' || name === 'form') && N.name(i) === 'input' && N.ns(i) === 0 && lowertype(i) === 'radio')
		radiojoined(i);
	if (name === 'id' && (N.name(i) === 'form'))	// (whose controls are its by its id)
		for (const r of N.descendants(treeroot(i), 'name', 'input'))
			if (N.attr(r, 'form') !== null && (N.attr(r, 'form') === v || N.attr(r, 'form') === old) && N.ns(r) === 0 && lowertype(r) === 'radio')
				radiojoined(r);
	if (name === 'open' && N.name(i) === 'dialog' && N.ns(i) === 0)
		dialogchanged(i, v !== null);
	if (N.name(i) === 'details' && N.ns(i) === 0) {
		if (name === 'open')
			detailsopen(i, old !== null && old !== undefined, v !== null);
		else if (name === 'name')
			detailsin(i);
	}
	if (focused && i !== focused && name === 'disabled' && v !== null && N.name(i) === 'fieldset' && N.ns(i) === 0 && wrap(focused).matches(':disabled'))
		settimer(() => { if (focused && wrap(focused).matches(':disabled')) wrap(focused).blur(); }, 0, [], false);
	if (i === focused && (name === 'contenteditable' || name === 'tabindex' || name === 'disabled') && !canfocus(i))
		// the focus fixup (HTML 6.6.4), once this task is done
		settimer(() => { if (i === focused && !canfocus(i)) wrap(i).blur(); }, 0, [], false);
	if (N.name(i) === 'script' && (name === 'src' && N.ns(i) === 0 || name.endsWith('href') && N.ns(i) === 1) && N.attr(i, name) !== null && !STARTED.has(i) && connected(i))
		scriptinserted(i);
	if (N.ns(i) === 0 && (name === 'src' && ['img', 'embed'].includes(N.name(i)) || name === 'data' && N.name(i) === 'object'))
		blobimage(i, v);
	if ((name === 'src' || name === 'srcset') && !loading && (N.name(i) === 'img' || N.name(i) === 'input' && lowtype(i) === 'image') && N.ns(i) === 0 && connected(i))
		imgwait(i);
	else if ((name === 'src' || name === 'srcset') && N.name(i) === 'img' && N.ns(i) === 0) {
		IMGTOLD.delete(i);
		loosewait(i);
	}
	imgchanged(i, name, old, v);
	if ((name === 'src' || name === 'srcdoc') && !loading && (N.name(i) === 'iframe' || N.name(i) === 'frame') && N.ns(i) === 0 && connected(i))
		framewait(i);
	if ((name === 'data' && N.name(i) === 'object' || name === 'src' && N.name(i) === 'embed') && v !== null && !loading && N.ns(i) === 0 && connected(i))
		framewait(i);
	if ((name === 'href' || name === 'rel' || name === 'disabled' && v === null) && !loading && N.name(i) === 'link' && N.ns(i) === 0 && connected(i))
		linkwait(i, true);
	if ((name === 'href' || name === 'xlink:href') && !loading && N.name(i) === 'image' && N.ns(i) === 1)
		connected(i) ? imgwait(i) : loosewait(i);
	if (name === 'src' && N.name(i) === 'track' && N.ns(i) === 0)
		tracksrc(wrap(i).track);
	else if (name === 'src' && (N.name(i) === 'video' || N.name(i) === 'audio' || N.name(i) === 'source' && v !== null && old === null) && N.ns(i) === 0) {
		if (N.name(i) !== 'source' && MEDIA.has(W[i]))
			mediaof(W[i]).reset();
		mediachanged(i);
	}
	if (name === 'controls' && MEDIA.has(W[i]))
		mediaof(W[i]).show();
	const w = W[i];
	if (!w)
		return;
	if (name.startsWith('on')) {
		const t = name.slice(2), hm = HANDLERS.get(w), had = hm && hm.has(t) ? hm.get(t) !== null : old !== null && old !== undefined;
		if (hm)
			hm.delete(t);
		handlerset(w, t, had, v !== null);
	}
	if ((name === 'width' || name === 'height') && w instanceof HTMLCanvasElement)
		csized(w);
	if (N.name(i).indexOf('-') < 0)
		return;
	const def = CUSTOM.get(N.name(i));
	if (def && def.observed.includes(of ? of[2] : name) && typeof w.attributeChangedCallback === 'function')
		try { w.attributeChangedCallback(of ? of[2] : name, old, v, of ? of[0] : null); } catch (x) { report(x); }
}

// ---- wrappers ----

function classof(i) {
	switch (N.kind(i)) {
	case ELEMENT: {
		const ns = N.ns(i), name = N.name(i);
		if (ns === 1)
			return SVGTAGS[name] || SVGElement;
		if (ns === 2)
			return MathMLElement;
		if (ns > 2 || ns < 0)	// (of no namespace there are elements of)
			return Element;
		const C = HTMLCLASSES[name];
		if (C)
			return C;
		if (KNOWNTAGS.has(name) || name.indexOf('-') > 0 && /^[a-z][^A-Z]*$/.test(name))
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
	if (C === HTMLSelectElement)
		selectnumbers(N.descendants(i, 'name', 'option').length);
	return w;
}

// ---- URLs (the WHATWG URL Standard, in the main; no IDNA) ----

const SPECIAL = {'ftp:': '21', 'file:': '', 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443'};
const C0SET = '', FRAGSET = ' "<>`', QUERYSET = ' "#<>', SQUERYSET = ' "#<>\'',
	PATHSET = ' "#<>?`{}^', USERSET = ' "#<>?`{}/:;=@[\\]^|';

// (a Uint8Array of a string, and a string of one)
function utf8(s) { return N.bytes('utf8', s); }
function unutf8(b, start = 0, end = b.length) { return N.bytes('text', start === 0 && end === b.length ? b : b.slice(start, end)); }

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

// ---- origins as values (HTML, the Origin interface) ----

// the site of a tuple origin: its scheme and the name it is registered
// under, by the same rule as webclient.b's cookies have (publicsuffix)
const SUFFIXES = new Set(['github.io', 'gitlab.io', 'pages.dev', 'workers.dev', 'netlify.app', 'vercel.app', 'web.app', 'firebaseapp.com', 'herokuapp.com', 'blogspot.com', 'azurewebsites.net', 'cloudfront.net', 'appspot.com']);
function siteof(o) {
	const u = parseurl(o), h = u.host, l = h.split('.');
	if (/^\[|^[\d.]+$/.test(h))
		return u.protocol + h;
	let n = 2;
	if (l.length > 2 && (SUFFIXES.has(l.slice(-2).join('.')) || l[l.length-1].length === 2 && /^(?:ac|co|com|edu|gob|gov|go|ne|net|nom|or|org|sch|mil|id|web|info|biz)$/.test(l[l.length-2])))
		n = 3;
	return u.protocol + l.slice(-n).join('.');
}

let OWNORIGIN = null;	// an opaque page's

class Origin {
	#o = null;	// a tuple's text, or null: opaque, itself alone
	static #of(o) {
		const r = new Origin();
		if (o !== 'null')
			r.#o = o;
		return r;
	}
	static from(v) {
		if (typeof v === 'object' && v !== null || typeof v === 'function') {
			if (#o in v) {	// (the same one, opaque too)
				if (v.#o !== null)
					return Origin.#of(v.#o);
				return v;
			}
			if (v === G)
				return G.origin === 'null' ? (OWNORIGIN ||= new Origin()) : Origin.#of(G.origin);
			if (v instanceof URL)
				return Origin.#of(v.origin);
			let h = null;
			if (typeof HTMLElement === 'function' && v instanceof Element && lower(v.localName) in {a: 1, area: 1})
				h = v.getAttribute('href') ?? v.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
			if (typeof MessageEvent === 'function' && v instanceof MessageEvent && v.isTrusted && v.origin)
				return Origin.#of(v.origin);
			const u = h === null ? null : parseurl(h, typeof document === 'object' ? parseurl(document.baseURI) : undefined);
			if (u)
				return Origin.#of(origin(u));
		} else if (typeof v === 'string') {
			const u = parseurl(v);
			if (u)
				return Origin.#of(origin(u));
		}
		throw typeerr("Failed to execute 'from' on 'Origin': the value has no origin.");
	}
	get opaque() { return this.#o === null; }
	isSameOrigin(o) { return this === o || this.#o !== null && this.#o === o.#o; }
	isSameSite(o) { return this === o || this.#o !== null && o.#o !== null && siteof(this.#o) === siteof(o.#o); }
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
let historystate = null, restoration = 'auto';
let [histat, histlen, histleft] = INWORKER ? [0, 1, ''] : N.history('');	// (histleft: what this entry had when its page was left, read when first wanted)
let histseq = 0;	// how many entries have been told of
function statenow() {
	if (histleft !== '') {
		const s = histleft;
		histleft = '';
		try { historystate = unpack(s, 0)[0]; } catch (e) { historystate = null; }
	}
	return historystate;
}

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
	set href(v) { navigate(v, notloaded()); }
	assign(v) { navigate(v, notloaded()); }
	replace(v) { navigate(v, true); }
	reload() { N.history('go', '', '', 0); }
	toString() { if (this !== location) throw new TypeError('Illegal invocation'); return pageurl; }
	get ancestorOrigins() { return {length: 0, item() { return null; }, contains() { return false; }}; }
}
urlparts(Location, () => parseurl(pageurl), (l, v) => navigate(v, notloaded()));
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
		if (v === '' && u.fragment === null)
			return;
		if (v.startsWith('#'))
			v = v.slice(1);
		const f = pct(v, FRAGSET);
		if (f === u.fragment)
			return;
		u.fragment = f;
		navigate(serialize(u), notloaded());
	},
	enumerable: true, configurable: true,
});
// a page not loaded yet that goes elsewhere is no entry of its own (HTML 7.4.2.2)
const notloaded = () => readystate !== 'complete' && !activated;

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
		replace = replace || nodirective(u) === old;
		pageurl = nodirective(u);
		(historystate = null, histleft = '');
		if (!replace)
			histlen = ++histat + 1;
		revealfor(a.fragment);
		N.navigate(u, replace);
		fire(G, 'popstate', {state: null}, PopStateEvent);
		if (old !== pageurl)
			queuetask(() => fire(G, 'hashchange', {oldURL: old, newURL: u}, HashChangeEvent));
		return;
	}
	N.navigate(u, replace || u === pageurl);
}

// the element a fragment names, and what it is in, shown if it was
// hidden until found (HTML 6.5.1)
function revealfor(id) {
	const l = [];
	for (let p = id ? wrap(1).getElementById(id) || wrap(1).getElementById(decoded(id)) : null; p; p = p.parentElement)
		if (/^until-found$/i.test(p.getAttribute('hidden') || ''))
			l.push(p);
	for (const p of l) {
		fire(p, 'beforematch', {bubbles: true});
		p.removeAttribute('hidden');
	}
}
function decoded(s) { return unpct(s); }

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
	get length() { return histlen; }
	get state() { return statenow(); }
	get scrollRestoration() { return restoration; }
	set scrollRestoration(v) {
		v = str(v);
		if (v !== 'auto' && v !== 'manual' || v === restoration)
			return;
		restoration = v;
		N.history(v, '', '', 0);
	}
	pushState(state, title, url) { arity('pushState', arguments, 2); histentry('push', state, url); }
	replaceState(state, title, url) { arity('replaceState', arguments, 2); histentry('replace', state, url); }
	back() { this.go(-1); }
	forward() { this.go(1); }
	go(n = 0) {
		n = n | 0;
		queuetask(() => N.history('go', '', '', n));
	}
}

// an entry for this document with a state of its script's (HTML 7.4.4,
// "shared history push/replace state steps").  More than 200 in ten
// seconds is a script run away with: no more are made for a while.
let histmade = 0, histsince = 0;
function histentry(op, state, url) {
	const kept = pack(state, [], 0);	// (what is no state throws first)
	let u = pageurl;
	if (url !== undefined && url !== null) {
			u = str(url) === '' ? pageurl : resolve(url);
			if (u === null)
				throw domerr('SecurityError', 'bad URL');
			const a = parseurl(u), b = parseurl(pageurl);
			if (origin(a) !== origin(b))
				throw domerr('SecurityError', "A history state object with URL '" + u + "' cannot be created in a document with origin '" + origin(b) + "'.");
	}
	const now = Date.now();
	if (now - histsince > 10000)
		(histmade = 0, histsince = now);
	if (++histmade > 200) {
		if (histmade === 201)
			N.log('history: too many entries at once; the rest are not made');
		return;
	}
	pageurl = nodirective(u);
	(historystate = state === undefined ? null : unpack(kept, 0)[0], histleft = '');
	if (op === 'push')
		histlen = ++histat + 1;
	N.history(op, pageurl, state === undefined ? '' : kept, ++histseq);
}

// Back or Fwd has come to another entry of this document, by whoever asked
function traversed(url, state, pos, length, seq) {
	if (seq < histseq)
		return;		// (it has made one since: that is where it is)
	const old = pageurl;
	(pageurl = url, histat = pos, histlen = length, historystate = null, histleft = state);
	fire(G, 'popstate', {state: statenow()}, PopStateEvent);
	const a = parseurl(old), b = parseurl(url);
	if (a && b && a.fragment !== b.fragment)
		fire(G, 'hashchange', {oldURL: old, newURL: url}, HashChangeEvent);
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

// each document's own, and not to be changed (Web IDL's LegacyUnforgeable)
const DOCLOCATION = {configurable: false, enumerable: true,
	get: {'get location'() { return idof(this) === 1 ? location : null; }}['get location'],
	set: {'set location'(v) { if (idof(this) === 1) navigate(v, notloaded()); }}['set location']};
class Document extends Node {
	constructor(key, i) {
		if (key !== KEY) {
			i = N.create(DOCUMENT, '#document', 0);
			super(KEY, i);
			defineProperty(this, 'location', DOCLOCATION);
			W[i] = this;
			otherdocs++;
			hidden(this, {_type: XMLTYPE, _xml: true, _url: 'about:blank', _quirks: false});
			return;
		}
		super(KEY, i);
		defineProperty(this, 'location', DOCLOCATION);
		if (i === 1)
			hidden(this, {_type: N.xml ? /\.svg$/i.test(pageurl.split(/[?#]/)[0]) ? 'image/svg+xml' : XHTMLTYPE : HTMLTYPE, _xml: N.xml, _quirks: N.quirks});
	}
	get documentElement() { return wrap(firstel(N.first(idof(this)))); }
	get head() { const r = firstel(N.first(idof(this))); return r ? wrap(N.children(r, true).find((c) => N.name(c) === 'head' && N.ns(c) === 0) || 0) : null; }
	get body() {
		const r = firstel(N.first(idof(this)));
		return r && N.name(r) === 'html' && N.ns(r) === 0 ?
			wrap(N.children(r, true).find((c) => (N.name(c) === 'body' || N.name(c) === 'frameset') && N.ns(c) === 0) || 0) : null;
	}
	set body(v) {
		if (v !== null && !(v instanceof HTMLElement))
			throw new TypeError("Failed to set the 'body' property on 'Document': the value is not an HTML element.");
		if (v === null || N.name(idof(v)) !== 'body' && N.name(idof(v)) !== 'frameset')
			throw domerr('HierarchyRequestError', 'The new body element is neither a body nor a frameset.');
		const old = this.body;
		if (old === v)
			return;
		if (!old && !this.documentElement)
			throw domerr('HierarchyRequestError', 'There is no document element.');
		if (old)
			this.documentElement.replaceChild(v, old);
		else
			this.documentElement.appendChild(v);
	}
	_title() {	// the element that names the document (HTML 3.1.5)
		const r = this.documentElement, i = r ? idof(r) : 0;
		if (i && N.ns(i) === 1 && N.name(i) === 'svg')
			return N.children(i, false).find((c) => N.kind(c) === ELEMENT && N.ns(c) === 1 && N.name(c) === 'title');
		return N.descendants(idof(this), 'name', 'title').find((c) => N.ns(c) === 0);
	}
	get title() {
		const t = this._title();
		return t ? N.textof(t).replace(/[ \t\n\f\r]+/g, ' ').replace(/^ | $/g, '') : '';
	}
	set title(v) {
		let t = this._title();
		const r = this.documentElement;
		if (!r)
			return;
		if (N.ns(idof(r)) === 1 && N.name(idof(r)) === 'svg') {
			if (!t) {
				const e = this.createElementNS(SVGNS, 'title');
				r.insertBefore(e, r.firstChild);
				t = idof(e);
			}
		} else if (N.ns(idof(r)) !== 0)
			return;
		else if (!t) {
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
		v = str(v);
		if (/[\0-\x08\n-\x1f\x7f]/.test(v))	// (none, with a control in it: RFC 6265bis 5.7)
			return;
		const parts = v.split(';');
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
	get characterSet() { return csname(idof(this) === 1 ? N.charset() : this._charset); }
	get charset() { return this.characterSet; }
	get inputEncoding() { return this.characterSet; }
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
	get activeElement() { return idof(this) === 1 && focused && connected(focused) ? retarget(wrap(focused), this) : this.body; }
	get defaultView() { return idof(this) === 1 ? G : null; }
	get currentScript() { return idof(this) === 1 ? currentScript : null; }
	get doctype() { return wrap(N.children(idof(this), false).find((c) => N.kind(c) === DOCTYPE) || 0); }
	get scripts() { const i = idof(this); return live(this, 'scripts', () => N.descendants(i, 'name', 'script')); }
	get images() { const i = idof(this); return live(this, 'images', () => N.descendants(i, 'name', 'img').filter((c) => N.ns(c) === 0)); }
	get links() { const i = idof(this); return live(this, 'links', () => select(i, 'a[href],area[href]', true), {gen: byattrs}); }
	get forms() { const i = idof(this); return live(this, 'forms', () => N.descendants(i, 'name', 'form')); }
	get embeds() { const i = idof(this); return live(this, 'embeds', () => N.descendants(i, 'name', 'embed')); }
	get plugins() { return this.embeds; }
	get anchors() { const i = idof(this); return live(this, 'anchors', () => select(i, 'a[name]', true), {gen: byattrs}); }
	get children() { const i = idof(this); return live(this, 'children', () => N.children(i, true)); }
	get childElementCount() { return N.children(idof(this), true).length; }
	get firstElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get lastElementChild() { return wrap(firstel(N.first(idof(this)))); }
	get all() { return undefined; }
	get styleSheets() {
		return this._sheets || (hidden(this, {_sheets: new StyleSheetList(KEY, () => sheetsof(idof(this)))}), this._sheets);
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
	get featurePolicy() { return {allowsFeature() { return false; }, features() { return []; }, allowedFeatures() { return []; }}; }
	get permissionsPolicy() { return this.featurePolicy; }
	get lastModified() {
		const d = new Date(), two = (n) => String(n).padStart(2, '0');
		return `${two(d.getMonth() + 1)}/${two(d.getDate())}/${d.getFullYear()} ${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}`;
	}
	getElementById(id) {
		const i = N.descendants(idof(this), 'id', str(id));
		return i && idof(this) === 1 && yettocome(i) ? null : wrap(i);
	}
	getElementsByName(name) { const i = idof(this); name = str(name); return live(this, 'name ' + name, () => N.descendants(i, 'nameattr', name).filter((e) => N.ns(e) === 0), {C: NodeList, gen: byattrs}); }
	getElementsByTagName(name) { const i = idof(this); name = str(name); return live(this, 'tag ' + name, () => bytag(i, name)); }
	getElementsByTagNameNS(ns, name) { return bytagns(idof(this), ns, name); }
	getElementsByClassName(names) { const i = idof(this); names = str(names); return live(this, 'class ' + names, () => N.descendants(i, N.quirks && !(otherdocs && docof(i) !== document) ? 'classq' : 'class', names), {gen: byattrs}); }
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
	createComment(s) { const c = new Comment(str(s)); ownedby(idof(c), this); return c; }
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
		if (!/^[A-Za-z:_\u00c0-\u00d6\u00d8-\u00f6\u00f8-\u02ff\u0370-\u037d\u037f-\u1fff\u200c\u200d\u2070-\u218f\u2c00-\u2fef\u3001-\ud7ff\uf900-\ufdcf\ufdf0-\ufffd\u{10000}-\u{effff}][A-Za-z:_\u00c0-\u00d6\u00d8-\u00f6\u00f8-\u02ff\u0370-\u037d\u037f-\u1fff\u200c\u200d\u2070-\u218f\u2c00-\u2fef\u3001-\ud7ff\uf900-\ufdcf\ufdf0-\ufffd\u{10000}-\u{effff}\-.0-9\u00b7\u0300-\u036f\u203f\u2040]*$/u.test(t) || d.includes('?>'))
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
	createRange() { return new Range(); }
	createTreeWalker(root, what = 0xffffffff, filter = null) { return new TreeWalker(KEY, root, what, filter, false); }
	createNodeIterator(root, what = 0xffffffff, filter = null) { return new NodeIterator(KEY, root, what, filter); }
	importNode(n, deep = false) {
		if (n instanceof AttrNode) {
			const a = n.cloneNode();
			a._doc = this;
			return a;
		}
		if (isdoc(wrap(nodeid(n))) || n instanceof ShadowRoot)
			throw domerr('NotSupportedError', 'A document or a shadow root is not imported.');
		return wrap(ownedby(clone(idof(n), deep && typeof deep === 'object' ? !deep.selfOnly : !!deep), this));
	}
	adoptNode(n) {
		if (n instanceof AttrNode) {
			if (n._el)
				delattr(n._el, n._key);
			n._doc = this;
			return n;
		}
		if (isdoc(wrap(nodeid(n))))
			throw domerr('NotSupportedError', 'A document is not adopted.');
		if (n instanceof ShadowRoot)
			throw domerr('HierarchyRequestError', 'A shadow root is not adopted.');
		removenode(idof(n));
		ownedby(idof(n), this);
		if (this === document && N.kind(idof(n)) === ELEMENT)	// (its images are sent for now)
			for (const e of N.name(idof(n)) === 'img' ? [idof(n)] : N.descendants(idof(n), 'name', 'img'))
				imgsource(e) && loosewait(e);
		return n;
	}
	hasFocus() { return idof(this) === 1; }
	getSelection() { return idof(this) === 1 ? SELECTION : null; }
	elementFromPoint(x, y) { twonumbers('elementFromPoint', arguments); return idof(this) === 1 ? frompoint(1, x, y) : null; }
	elementsFromPoint(x, y) { twonumbers('elementsFromPoint', arguments); return idof(this) === 1 ? allfrompoint(1, x, y) : []; }
	caretPositionFromPoint(x, y) {
		twonumbers('caretPositionFromPoint', arguments);
		const p = idof(this) === 1 ? caretunder(x, y) : null;
		return p && new CaretPosition(KEY, p);
	}
	caretRangeFromPoint(x = 0, y = 0) {
		const p = idof(this) === 1 ? caretunder(x, y) : null;
		if (!p)
			return null;
		const r = new Range();
		const at = hitpoint(1, x, y);
		if (/^(input|textarea|canvas)$/.test(N.name(at)))	// (what is in one is not the document's)
			p.splice(0, 2, at, 0);
		r.setStart(wrap(p[0]), p[1]);
		return r;
	}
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
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
}
// (DOM 4.2.6, 4.2.8, 4.2.9: names an event handler's own scope does not find on its element)
for (const [C, names] of [[Element, ['after', 'append', 'before', 'moveBefore', 'prepend', 'remove', 'replaceChildren', 'replaceWith', 'slot']],
	[Document, ['append', 'fullscreen', 'moveBefore', 'prepend', 'replaceChildren']], [DocumentFragment, ['append', 'moveBefore', 'prepend', 'replaceChildren']],
	[CharacterData, ['after', 'before', 'remove', 'replaceWith']], [DocumentType, ['after', 'before', 'remove', 'replaceWith']]]) {
	const o = Object.create(null);
	for (const n of names)
		o[n] = true;
	defineProperty(C.prototype, Symbol.unscopables, {value: o, configurable: true});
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
	return live(wrap(i), 'tagns ' + ns + ' ' + name, () => N.descendants(i, 'name', '*').filter((e) => (name === '*' || wrap(e).localName === name) &&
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
// running script, and what that has written already; after it, the
// markup is appended to the body
const WROTE = new Map();	// a script: the last node it wrote
function docwrite(s) {
	if (nowrites)
		return;
	const nodes = N.parse(s);
	const cs = currentScript ? idof(currentScript) : 0;
	if (readystate === 'loading' && cs && N.parent(cs) && nodes.length) {
		let at = cs;
		while (WROTE.has(at) && N.parent(WROTE.get(at)) === N.parent(cs))
			at = WROTE.get(at);
		let next = N.next(at);
		for (const n of nodes)
			N.insert(N.parent(cs), n, next), next = N.next(n);
		WROTE.set(cs, nodes[nodes.length - 1]);
		mutated(N.parent(cs), 'childList', {added: nodes});
		const l = [];
		for (const n of nodes)
			for (const x of N.kind(n) === ELEMENT ? [n, ...N.descendants(n, 'name', 'script')] : [])
				if (N.name(x) === 'script' && scriptns(x))
					(STARTED.delete(x), TOPARSE.add(x), l.push(x));
		// what it wrote runs as it is parsed, up to one that must be fetched
		for (const x of l) {
			if (writewaits && TOPARSE.has(writewaits))
				break;
			if (!TOPARSE.has(x) || putoff(x) || scripttype(x) === null)
				continue;
			if (scriptsrc(x) !== null) {
				writewaits = x;
				break;
			}
			TOPARSE.delete(x);
			const e = prepare(x, true);
			if (e)
				runscript(e, false);
		}
		return;
	}
	const b = document.body;
	if (b)
		for (const n of nodes)
			insertnode(idof(b), wrap(n), 0);
}
let writewaits = 0;	// a script written that is to be fetched: those written after it wait for it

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

const FACEFORMATS = /\bformat\(\s*(["']?)(?:(?:woff2?|truetype|opentype)(?:-variations)?|collection|embedded-opentype|svg)\1\s*\)/i;
function unquote(s) {
	s = s.trim();
	return /^(["']).*\1$/.test(s) ? s.slice(1, -1) : s;
}

// one descriptor's value, as a rule may hold it: no end of the
// declaration or the block in it outside a string or parentheses
function facevalue(s, name) {
	const t = str(s).trim();
	s = name ? facedesc(name, t) : t;
	if (s === null || s === '' || /[;{}]/.test(s.replace(/"[^"]*"|'[^']*'|\([^()]*\)/g, '')) || /[\n\\]/.test(s))
		throw domerr('SyntaxError', "Failed to construct 'FontFace': '" + s + "' is not a value.");
	return s;
}

// a family's name, quoted when it is not one as it is
function facename(v) {
	if (/^(["']).*\1$/.test(v))
		return v;
	const id = /^(?:-?(?:[a-z_\u0080-\uffff]|\\[^\n])(?:[-\w\u0080-\uffff]|\\[^\n])*|--(?:[-\w\u0080-\uffff]|\\[^\n])*)$/i;
	const w = v.split(' ');
	return w.every((x) => id.test(x)) && !(w.length === 1 && /^(serif|sans-serif|cursive|fantasy|monospace|system-ui|ui-[a-z]+|math|emoji|fangsong|inherit|initial|unset|default|revert|revert-layer)$/i.test(v)) ?
		v : '"' + v + '"';
}
class FontFace {
	constructor(family, source, descs = {}) {
		if (arguments.length < 2)
			throw new TypeError("Failed to construct 'FontFace': 2 arguments required, but only " + arguments.length + ' present.');
		const d = {};
		let bad = null;
		for (const k in FACEDESCS)
			try {
				d[k] = descs && descs[k] !== undefined ? facevalue(descs[k], FACEDESCS[k][0]) : FACEDESCS[k][1];
			} catch (e) {
				bad = e;
				d[k] = '';
			}
		if (d.width !== 'normal')	// (one, by two names)
			d.stretch = d.width;
		else
			d.width = d.stretch;
		hidden(this, {_family: facename(str(family)), _d: d, _css: false, _status: 'unloaded', _url: null, _src: ''});
		hidden(this, {_loaded: new Promise((ok, no) => hidden(this, {_ok: ok, _no: no}))});
		this._loaded.catch(() => {});	// (one never asked for is no unhandled rejection)
		if (source instanceof ArrayBuffer || ArrayBuffer.isView(source)) {
			const b = source instanceof ArrayBuffer ? new Uint8Array(source) : new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
			const s = bytestr(b);
			if (b.length < 12 || !/^(\0\x01\0\0|OTTO|true|ttcf|wOF[F2])/.test(s)) {
				this._src = 'local("")';
				this._failed(domerr('SyntaxError', 'The font could not be read.'));
				return;
			}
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
		// (one source at least is of a format known: Fonts 4 §4.3.2)
		if (!commapieces(this._src).some((s) => !/\bformat\(/i.test(s) || FACEFORMATS.test(s)))
			bad = domerr('SyntaxError', "Failed to construct 'FontFace': The source provided ('" + this._src + "') could not be parsed as a value list.");
		if (bad)
			this._failed(bad);
	}
	_done() {
		this._status = 'loaded';
		this._ok(this);
		faceloaded(this, true);
	}
	_failed(why) {
		this._status = 'error';
		this._no(why);
		faceloaded(this, false);
	}
	_rule() {
		const n = '"' + unquote(this._family).replace(/["\\]/g, '\\$&').replace(/\n/g, '\\a ') + '"';
		let s = '@font-face { font-family: ' + n + '; src: ' + this._src + ';';
		for (const k in FACEDESCS)
			if (k !== 'width' && this._d[k] !== FACEDESCS[k][1])
				s += ' ' + FACEDESCS[k][0] + ': ' + this._d[k] + ';';
		return s + ' }';
	}
	get family() { return this._family; }
	set family(v) { this._family = facename(str(v)); this._changed(); }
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
			if (FACES.has(this))
				faceloading(this);
			facesasked++;	// (the window's load event waits for it)
			fetch(this._url).then((r) => {
				if (!r.ok)
					throw 0;
				this._done();
			}).catch(() => this._failed(domerr('NetworkError', 'A network error occurred.'))).then(() => queuetask(() => facesasked--));
		}
		return this._loaded;
	}
}
for (const k in FACEDESCS)
	defineProperty(FontFace.prototype, k, {
		get() { return this._d[k]; },
		set(v) {
			this._d[k] = facevalue(v, FACEDESCS[k][0]);
			if (k === 'width' || k === 'stretch')
				this._d.width = this._d.stretch = this._d[k];
			this._changed();
		},
		enumerable: true, configurable: true,
	});

let facesasked = 0;
const RULEFACES = new Map();	// by a rule's text, so that a face is the same object each time

function cssfaces() {
	const l = [], seen = new Set();
	const rules = (rs) => {
		for (const r of rs)
			if (/^\s*@font-face/i.test(r)) {
				let f = RULEFACES.get(r);
				if (!f) {
					const m = rawdecls(r.slice(r.indexOf('{') + 1, r.lastIndexOf('}')));
					const val = (n) => { const v = m.get(n); return v === undefined ? undefined : str(Array.isArray(v) ? v[0] : v.value !== undefined ? v.value : v); };
					const fam = val('font-family'), src = val('src');
					if (fam === undefined || src === undefined)
						continue;
					const d = {};
					for (const k in FACEDESCS)
						if (val(FACEDESCS[k][0]) !== undefined)
							try { d[k] = facevalue(val(FACEDESCS[k][0]), FACEDESCS[k][0]); } catch (e) {}	// (one that is none is left out)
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
			rules(sh._load().map((r) => r._src()));
	return l;
}

// the faces of the families a font shorthand names
function facesfor(font) {
	font = str(font);
	const m = /^(?:.*?\s)?[\d.]+(?:[a-z]+|%)(?:\s*\/\s*\S+)?\s+(.+)$/i.exec(font.trim());
	if (!m)
		throw domerr('SyntaxError', "Could not resolve '" + font + "' as a font.");
	const want = new Set((m[1].match(/"[^"]*"|'[^']*'|[^,]+/g) || []).map((s) => unquote(s).toLowerCase()));
	return [...FONTS].filter((f) => want.has(unquote(f.family).toLowerCase()));
}

// the faces of the document's being fetched, and what became of those that have been (Font Loading 3 3.4)
const FACESOUT = new Set();
let facesin = [], facesbad = [];
function faceloading(f) {
	const first = FACESOUT.size === 0;
	FACESOUT.add(f);
	if (!first)
		return;
	if (readystate !== 'loading' || INWORKER)
		FONTSREADY = new Promise((ok) => { fontsok = ok; });
	queuetask(() => fire(FONTS, 'loading', {fontfaces: []}, FontFaceSetLoadEvent));
}
function faceloaded(f, well) {
	if (!FACESOUT.delete(f))
		return;
	(well ? facesin : facesbad).push(f);
	if (FACESOUT.size)
		return;
	queuetask(() => {
		if (FACESOUT.size)
			return;
		const a = facesin, b = facesbad;
		facesin = [], facesbad = [];
		fire(FONTS, 'loadingdone', {fontfaces: a}, FontFaceSetLoadEvent);
		if (b.length)
			fire(FONTS, 'loadingerror', {fontfaces: b}, FontFaceSetLoadEvent);
		if (readystate !== 'loading' || INWORKER)
			fontsok(FONTS);
	});
}
class FontFaceSetLoadEvent extends Event {
	constructor(type, o) {
		super(type, o);
		hidden(this, {_faces: Object.freeze([...((o && o.fontfaces) || [])])});
	}
	get fontfaces() { return this._faces; }
}
globals({FontFaceSetLoadEvent});
class FontFaceSet extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
	}
	get status() { return FACESOUT.size ? 'loading' : 'loaded'; }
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
			if (f._status === 'loading')
				faceloading(f);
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
const FONTS = new FontFaceSet(KEY);
let fontsok = null, FONTSREADY = new Promise((ok) => { fontsok = ok; });	// (not while the document is being parsed)
if (INWORKER)
	fontsok(FONTS);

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
	constructor() { liverange(this); }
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
		if (this.collapsed && this.startContainer instanceof Text) {
			// a caret's place: the edge of the character it is before, or after
			const i = idof(this.startContainer), o = this.startOffset, n = N.data(i).length, [, , sx, sy] = scrolledview();
			if (N.ns(N.parent(i)) === 1)
				return [];
			let v = o < n ? N.textrects(i + ' ' + o + ' ' + (o + 1), false) : [], x = v[0];
			if (!v.length && o > 0)
				(v = N.textrects(i + ' ' + (o - 1) + ' ' + o, false), x = v[0] + v[2]);
			return v.length ? [new DOMRect(x - sx, v[1] - sy, 0, v[3])] : [];
		}
		const r = [], ps = this._pieces().filter((p) => {
			const s = N.kind(p[0]) === TEXT && N.ns(N.parent(p[0])) === 1 ? svgtextrects(...p) : null;
			return s ? (r.push(...s), false) : true;
		});
		const v = N.textrects(ps.map((p) => p.join(' ')).join(' '), false), [, , sx, sy] = N.viewport();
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
		for (const n of N.parse(str(html), false, scriptless(this._points()[0])))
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
			set.delete(this.#r);	// (its points are not the selection's, and moving forgets those that are)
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
		const r = new Range(), was = this._ends(), same = this.#r && [a, ao, b, bo].every((x, k) => x === was[k]);
		this.#r = this.#c = null;
		ctltext = 0;
		this.#back = composedcmp(a, ao, b, bo) > 0;
		if (this.#back)
			[a, ao, b, bo] = [b, bo, a, ao];
		if (rootof(a) !== rootof(b)) {
			r._set([b, bo], [b, bo]);
			this.#c = [a, ao, b, bo];
		} else
			r._set([a, ao], [b, bo]);
		this.#r = r;
		if (same)	// (where it was: nothing to tell)
			this._show();
		else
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
		this._args(arguments, 1, 'getRangeAt');
		if (!this.#r || k >>> 0)
			throw domerr('IndexSizeError', "Failed to execute 'getRangeAt' on 'Selection': " + k + ' is not a valid index.');
		return this.#r;
	}
	addRange(r) {
		if (arguments.length < 1)
			throw new TypeError("Failed to execute 'addRange' on 'Selection': 1 argument required, but only 0 present.");
		if (this.#r || !(r instanceof Range) || rootof(r._points()[0]) !== 1)
			return;
		this.#r = r;
		this.#back = false;
		this._changed();
		this._edits();
	}
	removeRange(r) {
		this._args(arguments, 1, 'removeRange');
		if (!(r instanceof Range))
			throw new TypeError("Failed to execute 'removeRange' on 'Selection': parameter 1 is not of type 'Range'.");
		if (r !== this.#r)
			throw domerr('NotFoundError', 'the range is not the selection\'s');
		this.removeAllRanges();
	}
	removeAllRanges() {
		ctltext = 0;
		if (!this.#r)
			return;
		this.#r = this.#c = null;
		this._changed();
	}
	empty() { this.removeAllRanges(); }
	collapse(n, o = 0) {
		this._args(arguments, 1, 'collapse');
		if (n === null || n === undefined) {
			this.removeAllRanges();
			return;
		}
		const [i, k] = pointcheck(n, o);
		if (inpage(i))
			this._put(i, k, i, k);
	}
	setPosition(n, o = 0) { this._args(arguments, 1, 'setPosition'); this.collapse(n, o); }
	_args(a, n, f) {	// (and that this is one)
		if (this.#told === undefined || a.length < n)
			throw new TypeError(`Failed to execute '${f}' on 'Selection': ${n} argument${n > 1 ? 's' : ''} required, but only ${a.length} present.`);
	}
	_need() {
		if (!this.#r)
			throw domerr('InvalidStateError', 'there is no selection');
		return this.#r._points();
	}
	collapseToStart() { const [a, ao] = this._need(); this._put(a, ao, a, ao); }
	collapseToEnd() { const [, , b, bo] = this._need(); this._put(b, bo, b, bo); }
	extend(n, o = 0) {
		this._args(arguments, 1, 'extend');
		if (!inpage(nodeid(n)))	// (first, whatever the offset is)
			return;
		this._need();
		const [i, k] = pointcheck(n, o), [a, ao] = this._ends();
		this._put(a, ao, i, k);
	}
	setBaseAndExtent(a, ao, b, bo) {
		this._args(arguments, 4, 'setBaseAndExtent');
		const p = pointcheck(a, ao), q = pointcheck(b, bo);
		if (inpage(p[0]) && inpage(q[0]))
			this._put(p[0], p[1], q[0], q[1]);
	}
	selectAllChildren(n) {
		this._args(arguments, 1, 'selectAllChildren');
		const i = nodeid(n);
		pointcheck(n, 0);
		if (inpage(i))
			this._put(i, 0, i, N.children(i, false).length);
	}
	modify(alter = '', dir = '', unit = '') {
		this._args(arguments, 0, 'modify');
		alter = lower(str(alter));
		dir = lower(str(dir));
		unit = lower(str(unit));
		if ((alter === 'move' || alter === 'extend') && ['forward', 'backward', 'left', 'right'].includes(dir) &&
		    /^(character|word|((sentence|line|paragraph)(boundary)?)|documentboundary)$/.test(unit) &&
		    !(focused && edithost(focused) === focused && this.focusNode && !wrap(focused).contains(this.focusNode)))	// (the focus is somewhere else that is edited)
			selmove(alter, dir, unit, true);
	}
	deleteFromDocument() { if (this.#r) this.#r.deleteContents(); }
	containsNode(n, partly = false) {
		this._args(arguments, 1, 'containsNode');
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
	toString() {	// as it is shown: text-transform is its (the APIs of a range's give the document's)
		if (ctltext && connected(ctltext) && istextfield(ctltext)) {
			const w = wrap(ctltext);
			return lowtype(ctltext) === 'password' ? '' : w.value.slice(w.selectionStart ?? 0, w.selectionEnd ?? 0);
		}
		if (!this.#r)
			return '';
		const cased = new Map();
		return (this.#c ? flatpieces(...this.#c) : this.#r._pieces()).map(([i, f, t]) => {
			if (N.kind(i) !== TEXT)
				return '';
			const s = N.data(i), p = N.parent(i);
			if (!cased.has(p))
				cased.set(p, p !== 0 && N.kind(p) === ELEMENT && N.computed(p, 'text-transform') !== 'none');
			if (!cased.get(p))
				return s.slice(f, t);
			const w = N.computed(p, '\u0000transformed ' + s);
			return (w.length === s.length ? w.slice(f, t) : N.computed(p, '\u0000transformed ' + s.slice(f, t)));
		}).join('');
	}
}
SELECTION = new Selection(KEY);

const NodeFilter = {FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3, SHOW_ALL: 0xffffffff,
	SHOW_ELEMENT: 1, SHOW_ATTRIBUTE: 2, SHOW_TEXT: 4, SHOW_CDATA_SECTION: 8, SHOW_PROCESSING_INSTRUCTION: 64,
	SHOW_COMMENT: 128, SHOW_DOCUMENT: 256, SHOW_DOCUMENT_TYPE: 512, SHOW_DOCUMENT_FRAGMENT: 1024};

const FILTERING = new WeakSet();
function filtered(w, n) {	// DOM 6: 1 taken, 2 rejected, 3 skipped
	if (FILTERING.has(w))
		throw domerr('InvalidStateError', "Failed to execute 'acceptNode' on 'NodeFilter': the filter is being asked already.");
	if (!(w.whatToShow & (1 << (n.nodeType - 1))))
		return 3;
	const f = w.filter;
	if (!f)
		return 1;
	FILTERING.add(w);
	try {
		if (typeof f === 'function')
			return f.call(undefined, n) & 0xffff;
		const g = f.acceptNode;
		if (typeof g !== 'function')
			throw new TypeError("Failed to execute 'acceptNode' on 'NodeFilter': The provided callback is not callable.");
		return g.call(f, n) & 0xffff;
	} finally {
		FILTERING.delete(w);
	}
}
function walkerargs(root, what, filter) {
	if (!isnode(root))
		throw new TypeError("parameter 1 is not of type 'Node'.");
	if (filter !== null && filter !== undefined && typeof filter !== 'object' && typeof filter !== 'function')
		throw new TypeError("parameter 3 is not of type 'NodeFilter'.");
	return {_root: root, _what: what >>> 0, _filter: filter === undefined ? null : filter};
}
class TreeWalker {
	constructor(key, root, what, filter) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, walkerargs(root, what, filter));
		hidden(this, {_cur: root});
	}
	get root() { return this._root; }
	get whatToShow() { return this._what; }
	get filter() { return this._filter; }
	get currentNode() { return this._cur; }
	set currentNode(n) {
		if (!isnode(n))
			throw new TypeError("Failed to set the 'currentNode' property on 'TreeWalker': Failed to convert value to 'Node'.");
		this._cur = n;
	}
	parentNode() {
		const r = idof(this._root);
		for (let i = idof(this._cur); i && i !== r; ) {
			i = N.parent(i);
			if (i && filtered(this, wrap(i)) === 1)
				return this._cur = wrap(i);
		}
		return null;
	}
	_kids(first, next) {
		const r = idof(this._root), c = idof(this._cur);
		for (let i = first(c); i; ) {
			const a = filtered(this, wrap(i));
			if (a === 1)
				return this._cur = wrap(i);
			if (a === 3 && first(i)) {
				i = first(i);
				continue;
			}
			for (;;) {
				const s = next(i);
				if (s) {
					i = s;
					break;
				}
				i = N.parent(i);
				if (!i || i === r || i === c)
					return null;
			}
		}
		return null;
	}
	_beside(first, next) {
		const r = idof(this._root);
		let i = idof(this._cur);
		if (i === r)
			return null;
		for (;;) {
			let s = next(i);
			while (s) {
				i = s;
				const a = filtered(this, wrap(i));
				if (a === 1)
					return this._cur = wrap(i);
				s = first(i);
				if (a === 2 || !s)
					s = next(i);
			}
			i = N.parent(i);
			if (!i || i === r || filtered(this, wrap(i)) === 1)
				return null;
		}
	}
	firstChild() { return this._kids(N.first, N.next); }
	lastChild() { return this._kids(N.last, N.prev); }
	nextSibling() { return this._beside(N.first, N.next); }
	previousSibling() { return this._beside(N.last, N.prev); }
	previousNode() {
		const r = idof(this._root);
		let i = idof(this._cur);
		while (i && i !== r) {
			for (let s = N.prev(i); s; s = N.prev(i)) {
				i = s;
				let a = filtered(this, wrap(i));
				while (a !== 2 && N.last(i)) {
					i = N.last(i);
					a = filtered(this, wrap(i));
				}
				if (a === 1)
					return this._cur = wrap(i);
			}
			if (i === r || !(i = N.parent(i)))
				return null;
			if (filtered(this, wrap(i)) === 1)
				return this._cur = wrap(i);
		}
		return null;
	}
	nextNode() {
		const r = idof(this._root);
		let i = idof(this._cur), a = 1;
		for (;;) {
			while (a !== 2 && N.first(i)) {
				i = N.first(i);
				a = filtered(this, wrap(i));
				if (a === 1)
					return this._cur = wrap(i);
			}
			for (;; i = N.parent(i)) {
				if (!i || i === r)
					return null;
				if (N.next(i))
					break;
			}
			i = N.next(i);
			a = filtered(this, wrap(i));
			if (a === 1)
				return this._cur = wrap(i);
		}
	}
}

// the iterators to be told of what is taken out of the document: as many as are lately made
const ITERATORS = [];
function nextin(i, r) {
	if (N.first(i))
		return N.first(i);
	return nextpast(i, r);
}
function nextpast(i, r) {	// after what i holds, in r
	for (; i && i !== r; i = N.parent(i))
		if (N.next(i))
			return N.next(i);
	return 0;
}
function previn(i, r) {
	if (i === r)
		return 0;
	let p = N.prev(i);
	if (!p)
		return N.parent(i);
	while (N.last(p))
		p = N.last(p);
	return p;
}
class NodeIterator {
	constructor(key, root, what, filter) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, walkerargs(root, what, filter));
		hidden(this, {_ref: root, _before: true});
		if (ITERATORS.push(this) > 64)
			ITERATORS.shift();
	}
	get root() { return this._root; }
	get whatToShow() { return this._what; }
	get filter() { return this._filter; }
	get referenceNode() { return this._ref; }
	get pointerBeforeReferenceNode() { return this._before; }
	_go(on) {
		const r = idof(this._root);
		let i = idof(this._ref), before = this._before;
		for (;;) {
			if (before !== on)
				i = on ? nextin(i, r) : previn(i, r);
			else
				before = !on;
			if (!i)
				return null;
			if (filtered(this, wrap(i)) === 1) {
				this._ref = wrap(i);
				this._before = before;
				return this._ref;
			}
		}
	}
	nextNode() { return this._go(true); }
	previousNode() { return this._go(false); }
	detach() {}
	_leaving(n) {	// n is about to be taken out (DOM 6.1's pre-removal steps)
		const r = idof(this._root);
		let k = idof(this._ref);
		if (n === r)
			return;
		for (; k && k !== n; k = N.parent(k))
			if (k === r)
				return;
		if (!k)
			return;
		if (this._before) {
			const x = nextpast(n, r);
			if (x) {
				this._ref = wrap(x);
				return;
			}
			this._before = false;
		}
		this._ref = wrap(previn(n, r));
	}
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
		settimer(frame, Math.max(16, Math.min(4 * spent, 1000)), [], false);
	}
	return id;
}

// scroll containers a script has scrolled: told of it, once each, in the
// next frame before its callbacks, and that it has ended there (CSSOM
// View §13.1)
const SCROLLED = new Set(), EVERSCROLLED = new Set();
const noteScroll = (i) => { SCROLLED.add(i); EVERSCROLLED.add(i); };
function wasscrolled(i) {
	noteScroll(i);
	atframe();
}
// what each scroller is snapped to, asked once a script listens for its
// changes (Scroll Snap 2 4): by scroller, "across down"
var framed0 = false;	// (a frame has been: what is snapped to before the first is news at it)
var SNAPBASE = null, SNAPREST = null;	// (and what each was when it last came to rest)
function snapsnow() {
	return new Map(N.computed(rootel(), '\0snapped').split(';').filter((t) => t !== '').map((t) => {
		const at = t.indexOf(' ');
		return [+t.slice(0, at), t.slice(at + 1)];
	}));
}
function hearssnaps(type) {
	if (SNAPBASE === null && type.startsWith('scrollsnapchang') && rootel())
		SNAPREST = SNAPBASE = framed0 ? snapsnow() : new Map();
}
function snapevents() {
	const now = rootel() ? snapsnow() : new Map(), rest = new Map(now);
	for (const k of SMOOTH.keys())	// (one on its way is changing: it has changed when it is there)
		SNAPREST.has(k) ? rest.set(k, SNAPREST.get(k)) : rest.delete(k);
	const changing = snapdiff(SNAPBASE, now), change = snapdiff(SNAPREST, rest);
	(SNAPBASE = now, SNAPREST = rest);
	for (const [type, l] of [['scrollsnapchanging', changing], ['scrollsnapchange', change]])
		for (const [t, o] of l)
			fire(t, type, o, SnapEvent);
}
function snapdiff(was, now) {
	const l = [];
	for (const k of new Set([...was.keys(), ...now.keys()]))
		if (was.get(k) !== now.get(k)) {
			const of = (n) => n < 0 ? -n >> 3 : n, i = of(k);	// (a pseudo-element's are its element's)
			if (k !== 0 && !(element(i) && connected(i)))
				continue;
			const [x, y] = (now.get(k) || '0 0').split(' ').map((n) => (n = of(+n), element(n) ? wrap(n) : null));
			const at = k === 0 ? document : wrap(i);	// (as seen from there)
			l.push([at, {bubbles: k === 0, snapTargetBlock: retarget(y, at), snapTargetInline: retarget(x, at)}]);
		}
	return l;
}
function atframe() {
	if (!rafpending) {
		rafpending = true;
		settimer(frame, Math.max(16, Math.min(4 * spent, 1000)), [], false);
	}
}
// one a person scrolls has ended once it has been still a moment
const SCROLLENDS = new Map();
function scrollends(i) {
	if (SCROLLENDS.has(i))
		TIMERS.delete(SCROLLENDS.get(i));
	SCROLLENDS.set(i, settimer(() => {
		SCROLLENDS.delete(i);
		if (SMOOTH.has(i) || rootel() && N.computed(i || rootel(), '\0settling') === '1')	// (it goes on to where it snaps)
			return scrollends(i);
		if (SNAPBASE !== null)
			snapevents();
		if (i === 0)
			fire(document, 'scrollend', {bubbles: true});
		else if (element(i))
			fire(wrap(i), 'scrollend', {});
	}, 120, [], false));
}

// <link rel=expect href=#x blocking=render>: no frame until the parser has
// come to x, or to its end (HTML 2.6.7); it has come as far as the script
// it last ran
const blocksrender = (i) => /(^|\s)render(\s|$)/i.test(N.attr(i, 'blocking') || '') && !!document.head && document.head.contains(wrap(i));
// whether i is the parser's and it has not come to it: it is there, as
// the page was parsed whole before its scripts ran, but not to them
function yettocome(i) {
	if (readystate !== 'loading' || !lastparsed || i >= parsedto || i <= lastparsed)
		return false;
	if (!W[i]) {	// (no script has had it: where the parser put it.  To wrap it could make a custom element of it)
		for (let p = i; p; p = N.parent(p))
			if (p === lastparsed)
				return false;
		return true;
	}
	return (wrap(lastparsed).compareDocumentPosition(wrap(i)) & 21) === 4;	// (nor what is in it)
}
let lastparsed = 0, parsedto = 0;	// (nodes up to parsedto are the parser's)
const EXPECTED = new Set();	// the links whose element the parser has come to
function expecting() {
	if (!loading || !document.head)
		return false;
	for (const l of N.descendants(1, 'name', 'link')) {
		if (EXPECTED.has(l))
			continue;
		const has = (a, w) => (N.attr(l, a) || '').toLowerCase().split(/\s+/).includes(w), href = resolve((N.attr(l, 'href') || '').trim()) || '', at = href.indexOf('#');
		if (at < 0 || href.slice(0, at) !== pageurl.replace(/#.*/, '') || !has('rel', 'expect') || !has('blocking', 'render') || !document.head.contains(wrap(l)))
			continue;
		const id = href.slice(at + 1), de = decoded(id);
		const e = document.getElementById(id) || document.getElementById(de) || [...document.getElementsByName(id), ...document.getElementsByName(de)].find((x) => N.name(idof(x)) === 'a');
		// (it is come to once its end is parsed)
		if (!e || lastparsed && idof(e) < parsedto && (wrap(lastparsed).compareDocumentPosition(e) & 10) !== 2)
			return true;
		EXPECTED.add(l);	// (for good, whatever becomes of its id)
	}
	return false;
}
// The last sizes of the elements with contain-intrinsic-size: auto, for
// when their contents are skipped (CSS Sizing 4 5.2): told to the style
// engine by an attribute no script sees
const REMEMBERED = new Set();
function remember() {
	const l = N.computed(1, '\0cisautos');
	if (l === '' && !REMEMBERED.size)
		return;
	const now = new Set(l.trim().split(' ').map(Number));
	for (const i of REMEMBERED)
		if (!now.has(i) && (!element(i) || !connected(i) || !/^auto/.test(N.computed(i, 'contain-intrinsic-width')) && !/^auto/.test(N.computed(i, 'contain-intrinsic-height')))) {
			REMEMBERED.delete(i);
			if (element(i))
				N.delattr(i, '\0rem');
		}
	for (const i of now) {
		if (!i || !connected(i) || !N.rects(i).length)
			continue;
		if (N.computed(i, 'content-visibility') === 'hidden')
			continue;
		const px = (p) => parseFloat(N.computed(i, p)) || 0;
		const w = Math.max(0, clientsize(i, 3) - px('padding-left') - px('padding-right')), h = Math.max(0, clientsize(i, 4) - px('padding-top') - px('padding-bottom'));
		const [aw, ah] = ['width', 'height'].map((a) => N.computed(i, 'contain-intrinsic-' + a).startsWith('auto'));	// (-1: not remembered)
		const v = N.computed(i, 'writing-mode').startsWith('horizontal') ? (aw ? w : -1) + ' ' + (ah ? h : -1) : (ah ? h : -1) + ' ' + (aw ? w : -1);
		if (N.attr(i, '\0rem') !== v)
			N.setattr(i, '\0rem', v);
		REMEMBERED.add(i);
	}
}
// Which elements of content-visibility: auto are of use to the user (CSS
// Contain 2 4.2): within half a viewport of it, or holding what has the
// focus; each is told when it first is or is not, and when that changes
const CVSTATE = new Map();
function cvauto() {
	const l = N.computed(1, '\0cvautos');
	if (l === '' && !CVSTATE.size)
		return;
	const now = new Set(l.trim().split(' ').map(Number));
	for (const i of CVSTATE.keys())
		if (!now.has(i))
			CVSTATE.delete(i);
	const [vw, vh, sx, sy] = scrolledview(), a = document.activeElement, tell = [];
	const anch = N.computed(1, '\0anchused').split(' ').filter((n) => +n && element(+n)).map((n) => wrap(+n));	// (what places something else is of use too)
	for (const i of now) {
		if (!i || !connected(i))
			continue;
		const [shown, x, y, w, h] = seenbox(i);
		if (!shown)
			continue;
		const skipped = !(x - sx <= vw * 1.5 && x + w - sx >= -vw / 2 && y - sy <= vh * 1.5 && y + h - sy >= -vh / 2 || a && a !== document.body && wrap(i).contains(a) || anch.some((e) => wrap(i).contains(e)));
		if (CVSTATE.get(i) !== skipped) {
			CVSTATE.set(i, skipped);
			tell.push([wrap(i), skipped]);
		}
	}
	for (const [e, skipped] of tell)
		try { fire(e, 'contentvisibilityautostatechange', {bubbles: true, skipped}, ContentVisibilityAutoStateChangeEvent); } catch (x) { report(x); }
}
function frame() {
	if (expecting()) {
		settimer(frame, 16, [], false);
		return;
	}
	if (PENDINGSCRIPTS.size || DEFERRED.length)
		for (const e of [...PENDINGSCRIPTS, ...DEFERRED])
			if (e.until > Date.now() && blocksrender(e.i)) {
				settimer(frame, 16, [], false);
				return;
			}
	rafpending = false;
	if (pickerwatch)
		pickerbased();
	for (const i of N.computed(1, '\0moved').split(' '))
		if (+i && !SMOOTH.has(+i))
			noteScroll(+i);
	framed0 = true;
	const sc = [...SCROLLED], gen0 = N.gen();
	SCROLLED.clear();
	if (sc.length)
		triggersat = watchgen = -1;
	for (const type of ['scroll', 'snap', 'scrollend'])
		if (type === 'snap') {
			if (SNAPBASE !== null)
				snapevents();
		} else for (const i of sc)
			if (element(i) && !(type === 'scrollend' && SMOOTH.has(i)))	// (not while it is on its way)
				try { fire(wrap(i), type, {}); } catch (x) { report(x); }
	if (sc.length)
		N.drain();
	const again = N.gen() !== gen0;	// (what they changed may scroll again: told of at the next)
	if (snapgen !== N.gen() && rootel()) {	// (the window rests at a snap position whatever has moved, Scroll Snap 1 6.2)
		snapgen = N.gen();
		if (!SMOOTH.has(0) && N.computed(rootel(), 'scroll-snap-type') !== 'none')
			N.scroll(...N.viewport().slice(2, 4));
	}
	if (maymove && rootel()) {
		maymove = false;
		N.computed(rootel(), 'display');
	}
	animframe();
	if (smilon)
		smiltick();
	framegen = N.gen();
	const now = clock();
	const l = rafs;
	rafs = [];
	for (const [, f] of l) {
		try { f(now); } catch (x) { report(x); }
		N.drain();	// (its microtasks before the next one's callback)
	}
	readied();
	if (l.length && N.gen() !== framegen)
		framed();
	if (again && N.computed(1, '\0cvany') === '1')
		atframe();
	N.canvas('anchframe', [], '');
	observe();
	remember();
	cvauto();
	if (MARKFOCUS)
		marksmoved();
	if (PAINTS.size)
		canvaspaints();
	if (animating())
		atframe();
}
let framegen = -1, snapgen = -1;
// a style attribute has said something of a transition or an animation,
// and no style has been made since that the engine would know it by: made
// at the next frame, or on a page nothing asks the look of (one with no
// window) it would never begin
let maymove = false;
// after each task (jsdom.b): the document changed, styles with it, and
// what is to go from one value to another begins
function changed() {
	if (validasked)
		validstyles(0);
	if (N.gen() !== framegen && (watching() || moving || maymove || (moving = motions0()) || N.computed(1, '\0cvany') === '1') || smilon && N.gen() !== smilgen && smilany())
		atframe();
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

// the encodings there are tables for (lib/convcs), by the labels most used
// for them (Encoding 4.2)
const ENCODINGS = new Map();
for (const l of ['utf-8 utf8 unicode-1-1-utf-8 x-unicode20utf8', 'ibm866 866 cp866 csibm866', 'iso-8859-2 latin2 l2 iso8859-2 iso88592 iso_8859-2 csisolatin2',
	'iso-8859-3 latin3 l3 iso8859-3 iso88593 iso_8859-3', 'iso-8859-4 latin4 l4 iso8859-4 iso88594 iso_8859-4', 'iso-8859-5 cyrillic iso8859-5 iso88595 iso_8859-5',
	'iso-8859-6 arabic iso8859-6 iso88596 iso_8859-6 asmo-708 ecma-114', 'iso-8859-7 greek greek8 iso8859-7 iso88597 iso_8859-7 elot_928 ecma-118',
	'iso-8859-8 hebrew visual iso8859-8 iso88598 iso_8859-8', 'iso-8859-10 latin6 l6 iso8859-10', 'iso-8859-15 iso8859-15 iso885915 l9',
	'koi8-r koi koi8 koi8_r cskoi8r', 'windows-874 dos-874 iso-8859-11 iso8859-11 tis-620', 'windows-1250 cp1250 x-cp1250', 'windows-1251 cp1251 x-cp1251',
	'windows-1252 cp1252 x-cp1252 iso-8859-1 iso8859-1 iso88591 iso_8859-1 latin1 l1 cp819 ibm819 us-ascii ascii', 'gbk gb2312 chinese csgb2312 gb_2312 gb_2312-80 x-gbk',
	'big5 big5-hkscs cn-big5 csbig5 x-x-big5', 'shift_jis shift-jis sjis x-sjis ms_kanji ms932 windows-31j csshiftjis', 'euc-jp x-euc-jp cseucpkdfmtjapanese',
	'utf-16le utf-16 ucs-2 unicode iso-10646-ucs-2 unicodefeff csunicode', 'utf-16be unicodefffe']) {
	const names = l.split(' ');
	for (const n of names)
		ENCODINGS.set(n, names[0]);
}
const csname = (cs) => {
	if (!cs)
		return 'UTF-8';
	cs = ({gb2312: 'gbk', cp932: 'shift_jis', 'utf-16': 'utf-16le'})[cs] || ENCODINGS.get(cs) || cs;
	return /^windows/.test(cs) ? cs : cs === 'big5' ? 'Big5' : cs === 'shift_jis' ? 'Shift_JIS' : cs.toUpperCase();
};
// bytes (one a character) as text, and the encoding they turned out to be
// in: said to be cs, or by what they are if that is HTML (1) or XML (2)
const bytesin = (s, cs, kind = 0) => N.canvas('decode', [kind], cs + '\n' + s);

class TextDecoder {
	constructor(label = 'utf-8', opts = {}) {
		label = str(label).replace(/^[ \t\n\f\r]+|[ \t\n\f\r]+$/g, '').toLowerCase();
		const enc = ENCODINGS.get(label);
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
		if (this._enc !== 'utf-8' && this._enc !== 'utf-16le') {
			const s = bytesin(bytestr(Array.from(b)), this._enc)[0];
			if (this._fatal && s.indexOf('\ufffd') >= 0)
				throw new TypeError("Failed to execute 'decode' on 'TextDecoder': The encoded data was not valid.");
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

function btoa(s) {
	const r = N.bytes('btoa', str(s));
	if (r === undefined)
		throw domerr('InvalidCharacterError', "Failed to execute 'btoa' on 'Window': The string to be encoded contains characters outside of the Latin1 range.");
	return r;
}

function atob(s) {
	s = str(s).replace(/[\t\n\f\r ]/g, '');
	if (s.length % 4 === 0)
		s = s.replace(/==?$/, '');
	if (s.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(s))
		throw domerr('InvalidCharacterError', "Failed to execute 'atob' on 'Window': The string to be decoded is not correctly encoded.");
	return N.bytes('atob', s);
}

function bytesof(x) {	// a copy of its own
	if (typeof x === 'string')
		return utf8(x);
	if (x instanceof ArrayBuffer)
		return new Uint8Array(x.slice(0));
	if (ArrayBuffer.isView(x))
		return new Uint8Array(x.buffer, x.byteOffset, x.byteLength).slice();
	if (x instanceof Blob)
		return x._b.slice();
	return utf8(str(x));
}

class Blob {
	constructor(parts = [], opts = {}) {
		const l = [];
		for (const p of parts)
			l.push(bytesof(p));
		let b = l[0] || new Uint8Array(0), n = 0;
		if (l.length > 1) {
			b = new Uint8Array(l.reduce((t, x) => t + x.length, 0));
			for (const x of l)
				(b.set(x, n), n += x.length);
		}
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
	readAsDataURL(b) { this._done('data:' + (b.type || 'application/octet-stream') + ';base64,' + btoa(bytestr(b._b))); }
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
	constructor(form = undefined, submitter = null) {
		hidden(this, {_l: []});
		if (form === undefined)
			return;
		if (!(form instanceof HTMLFormElement))
			throw new TypeError("Failed to construct 'FormData': parameter 1 is not of type 'HTMLFormElement'.");
		if (submitter !== null && submitter !== undefined) {
			const b = submitter;
			if (!(b instanceof HTMLButtonElement && b.type === 'submit' || b instanceof HTMLInputElement && (b.type === 'submit' || b.type === 'image')))
				throw new TypeError("Failed to construct 'FormData': The specified element is not a submit button.");
			if (b.form !== form)
				throw new DOMException("Failed to construct 'FormData': The specified element is not owned by this form element.", 'NotFoundError');
		}
		for (const [k, v] of formentries(idof(form), submitter ? idof(submitter) : 0))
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
		if (isdisabled(c))
			continue;
		if (FACE(c)) {
			r.push(...faceentries(c, name));
			continue;
		}
		if (name === null || name === '')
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
			if (shownoption(c))
				r.push([name, wrap(shownoption(c)).value]);
		} else
			r.push([name, w.value]);
	}
	return r;
}

const submitby = (form, b) => lowascii((b && N.attr(b, 'formmethod')) || N.attr(form, 'method') || 'get');
function submitform(form, submitter, at) {	// (at: where an image was clicked)
	const f = wrap(form);
	const action = (submitter && N.attr(submitter, 'formaction')) || N.attr(form, 'action') || pageurl;
	const method = submitby(form, submitter);
	if (method === 'dialog') {	// (HTML §4.10.22.3)
		const d = f.closest('dialog');
		if (d && d.open)
			closedialog(d, at ? at : submitter ? N.attr(submitter, 'value') : null, submitter ? wrap(submitter) : null);
		return;
	}
	const u = parseurl(action, baseurl());
	if (!u)
		return;
	const body = new URLSearchParams(formentries(form, submitter)).toString();
	// its target a frame of the page's: shown there, by GET alone, and not
	// in the page's place
	const at0 = (submitter && N.attr(submitter, 'formtarget')) || N.attr(form, 'target') || '';
	const frame = at0 && at0[0] !== '_' && [...document.getElementsByTagName('iframe')].find((e) => e.getAttribute('name') === at0);
	if (frame) {
		if (method === 'get') {
			u.query = body;
			frame.src = serialize(u);
		}
		return;
	}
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

function startfetch(method, url, headers, body, done, kind) {
	const id = ++fetchid, t0 = N.now();
	FETCHES.set(id, !/^https?:/.test(url) ? done : (status, st, u, header, ...rest) => {
		fetchtimed(url, kind || 'fetch', t0, status, u, header, rest[0]);
		done(status, st, u, header, ...rest);
	});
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
	bytes() { return N.bytes('bin', this.s); }
	text() { return unutf8(this.bytes()); }
}

function bytestr(b) { return N.bytes('str', b); }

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
	blob() { return this._take().then((s) => new Blob([bodybytes(s)], {type: this.headers.get('content-type') || ''})); }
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
			withCredentials: false, _upload: new XMLHttpRequestUpload(), _sent: false, _timer: 0, _mime: null, _doc: undefined});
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
	get responseXML() {
		if (this.responseType !== '' && this.responseType !== 'document')
			throw domerr('InvalidStateError', "The value is only accessible if the object's 'responseType' is '' or 'document'.");
		return this._state === 4 ? this._document() : null;
	}
	// its final MIME type, and the charset said with it
	_type() {
		const t = this._mime ?? parseheaders(this._rheaders).get('content-type') ?? '';
		const cs = /;\s*charset\s*=\s*("([^"]*)"|[^;\s]*)/i.exec(t);
		return [t.split(';')[0].trim().toLowerCase(), cs ? (cs[2] ?? cs[1]).toLowerCase() : ''];
	}
	// the response as a document (XMLHttpRequest 3.6.6: a document response)
	_document() {
		if (this._doc !== undefined)
			return this._doc;
		const [type, cs] = this._type(), ishtml = type === HTMLTYPE;
		if (this._status === 0 || this._text === '' || ishtml && this.responseType === '' ||
				!ishtml && type !== '' && type !== 'text/xml' && type !== XMLTYPE && !type.endsWith('+xml'))
			return this._doc = null;
		let text = this._text, name = 'utf-8';
		if (this._bin || cs || ishtml) {
			const r = bytesin(this._bin ? this._bin.s : bytestr(utf8(this._text)), cs, ishtml ? 1 : 2);
			if (r && r.length > 1)
				[text, name] = r;
		}
		const [i, quirks] = N.parsedoc(text, !ishtml);
		const d = newdoc(ishtml ? HTMLDocument : XMLDocument, ishtml ? HTMLTYPE : type || 'text/xml', i);
		hidden(d, {_url: this._url2, _quirks: quirks, _charset: name});
		return this._doc = d;
	}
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
			return this._document();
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
		this._bin = null;
		this._doc = undefined;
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
	overrideMimeType(t) {
		if (this._state >= 3)
			throw domerr('InvalidStateError', 'MimeType cannot be overridden when the state is LOADING or DONE.');
		this._mime = str(t);
	}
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
			if (this._bin && (this.responseType === '' || this.responseType === 'text')) {
				const [, cs] = this._type();	// (not UTF-8, and said to be in another)
				if (cs && ENCODINGS.has(cs) && cs !== 'utf-8' && cs !== 'utf8')
					this._text = bytesin(this._bin.s, cs)[0];
			}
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

// observers.js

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

// What a script's fetches took (Resource Timing), as far as is known
// here: when each was asked for and had come.  Another origin's says no
// more unless it is sent for this one's page to time.
class PerformanceResourceTiming extends PerformanceEntry {}
// When the page was first drawn with something in it (Paint Timing): once
// it has loaded, as far as its scripts are told, for the browser shows it
// before they begin
class PerformancePaintTiming extends PerformanceEntry {}
let painted = false;
function firstpaint() {
	const b = document.body;
	if (painted || !b || !(b.scrollHeight > 0) || !(N.computed(idof(b), '\0innertext') || N.descendants(idof(b), 'name', 'img').length || N.descendants(idof(b), 'name', 'svg').length || N.descendants(idof(b), 'name', 'canvas').length))
		return;
	painted = true;
	const t = N.now();
	for (const name of ['first-paint', 'first-contentful-paint'])
		perfentry({name, entryType: 'paint', startTime: t, duration: 0, paintTime: t, presentationTime: t}, PerformancePaintTiming);
}
let restimings = 250;	// (the buffer: no more are kept until it is cleared)
function fetchtimed(url, kind, t0, status, at, header, body) {
	if (PERFENTRIES.reduce((n, e) => n + (e.entryType === 'resource' ? 1 : 0), 0) >= restimings)
		return;
	const t1 = N.now(), h = parseheaders(header || ''), tao = (h.get('timing-allow-origin') || '').split(',').map((s) => s.trim());
	let open = new URL(url).origin === location.origin && (!at || new URL(at, url).origin === location.origin);
	open = open || tao.includes('*') || tao.includes(location.origin);
	const n = open && typeof body === 'string' ? body.length : 0, t = open ? t0 : 0;
	perfentry({name: url.replace(/#.*/, ''), entryType: 'resource', startTime: t0, duration: t1 - t0, initiatorType: kind,
		nextHopProtocol: open ? 'http/1.1' : '', workerStart: 0, redirectStart: 0, redirectEnd: 0, fetchStart: t0,
		domainLookupStart: t, domainLookupEnd: t, connectStart: t, connectEnd: t,
		secureConnectionStart: url.startsWith('https:') ? t : 0, requestStart: t, responseStart: open ? t1 : 0, responseEnd: t1,
		transferSize: n ? n + 300 : 0, encodedBodySize: n, decodedBodySize: n, responseStatus: open ? status || 0 : 0,
		renderBlockingStatus: 'non-blocking', contentType: open ? (h.get('content-type') || '').split(';')[0].trim() : '',
		deliveryType: '', firstInterimResponseStart: 0, finalResponseHeadersStart: open ? t1 : 0, serverTiming: []}, PerformanceResourceTiming);
}

function perfentry(f, of = PerformanceEntry) {
	const e = new of(KEY, f);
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
	clearResourceTimings() { remove(PERFENTRIES, (e) => e.entryType === 'resource'); },
	setResourceTimingBufferSize(n) { restimings = n >>> 0; },
	clearMarks(name) { remove(PERFENTRIES, (e) => e.entryType === 'mark' && (name === undefined || e.name === name)); },
	clearMeasures(name) { remove(PERFENTRIES, (e) => e.entryType === 'measure' && (name === undefined || e.name === name)); },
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

const SUPPORTEDTIMINGS = Object.freeze(['mark', 'measure', 'navigation', 'paint', 'resource']);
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
	static get supportedEntryTypes() { return SUPPORTEDTIMINGS; }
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
	userActivation: new UserActivation(KEY),
	clipboard: {writeText: () => Promise.reject(domerr('NotAllowedError', 'no clipboard')), readText: () => Promise.reject(domerr('NotAllowedError', 'no clipboard'))},
	permissions: {query: (d) => Promise.resolve({state: 'denied', name: d && d.name, onchange: null, addEventListener() {}})},
	storage: {estimate: () => Promise.resolve({quota: 0, usage: 0}), persist: () => Promise.resolve(false), persisted: () => Promise.resolve(false)},
	mediaDevices: undefined,
	geolocation: undefined,
	serviceWorker: undefined,
	scheduling: {isInputPending: () => false},
	locks: undefined,
};

class Screen {
	constructor(key) { if (key !== KEY) throw new TypeError('Illegal constructor'); }
	get width() { return 1280; }
	get height() { return 800; }
	get availWidth() { return 1280; }
	get availHeight() { return 800; }
	get availLeft() { return 0; }
	get availTop() { return 0; }
	get colorDepth() { return 24; }
	get pixelDepth() { return 24; }
	get orientation() { return ORIENTATION; }
	get isExtended() { return false; }
}
const ORIENTATION = {type: 'landscape-primary', angle: 0, addEventListener() {}, removeEventListener() {}};
const screen = new Screen(KEY);
// (the page is not magnified but as the whole of it is)
class VisualViewport extends EventTarget {
	constructor(key) { if (key !== KEY) throw new TypeError('Illegal constructor'); super(); }
	get offsetLeft() { return 0; }
	get offsetTop() { return 0; }
	get pageLeft() { return scrolledview()[2]; }
	get pageTop() { return scrolledview()[3]; }
	get width() { return document.documentElement ? document.documentElement.clientWidth : N.viewport()[0]; }
	get height() { return document.documentElement ? document.documentElement.clientHeight : N.viewport()[1]; }
	get scale() { return 1; }
}
handlerprops(VisualViewport.prototype, ['resize', 'scroll', 'scrollend']);
const visualViewport = new VisualViewport(KEY);

class MediaQueryList extends EventTarget {
	constructor(key, q) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_q: q});
	}
	get media() { return mediatext(this._q); }
	get matches() { return N.media(this._q); }
	addListener(f) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'addListener' on 'MediaQueryList': 1 argument required, but only 0 present.");
		this.addEventListener('change', f);
	}
	removeListener(f) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'removeListener' on 'MediaQueryList': 1 argument required, but only 0 present.");
		this.removeEventListener('change', f);
	}
}

handlerprops(MediaQueryList.prototype, ['change']);
const MediaQueryListEvent = evclass('MediaQueryListEvent', Event, {media: '', matches: false});

function matchMedia(q) {
	if (this !== undefined && this !== null && this !== G)
		throw new TypeError('Illegal invocation');
	if (!arguments.length)
		throw new TypeError("Failed to execute 'matchMedia' on 'Window': 1 argument required, but only 0 present.");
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

// text as innerText has it set: its lines parted by <br>
function linesof(v) {
	const l = [];
	(v === null ? '' : str(v)).split(/\r\n|\n|\r/).forEach((s, k) => {
		if (k)
			l.push(N.create(ELEMENT, 'br', 0));
		if (s === '')
			return;
		const t = N.create(TEXT, '#text', 0);
		N.setdata(t, s);
		l.push(t);
	});
	return l;
}

// text node t takes in the one after it
function joinnext(t) {
	const n = t.nextSibling;
	if (t.nodeType !== 3 || !n || n.nodeType !== 3)
		return;
	t.appendData(n.data);
	n.remove();
}

// CSS text without its strings and addresses
function unquoted(s) {
	return s.replace(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|url\([^)]*\)/g, '');
}

const SUPPORTS = new Map();	// what CSS.supports was asked, answered
const CSS = {
	[Symbol.toStringTag]: 'CSS',
	highlights: HIGHLIGHTS,
	supports(prop, value = undefined) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'supports' on 'CSS': 1 argument required, but only 0 present.");
		let c = str(prop);
		if (value !== undefined || arguments.length > 1) {	// a declaration: nothing of it may end it or begin another
			value = closedvalue(str(value));
			if (value === null || !/^(?:--.+|-?[a-z][-a-z0-9]*)$/i.test(c) || !evenparens(value) || /[!;]/.test(unquoted(value)) || !/\S/.test(value))
				return false;
			const p = cssprop(c.startsWith('--') ? c : lower(c));
			return !!p && (c.startsWith('--') || !!declared(p.name, value.trim()));
		}
		const one = /^\s*\(\s*([a-z][-a-z0-9]*|-(?:webkit|moz)-[-a-z0-9]+)\s*:([^()]*)\)\s*$/i.exec(c);
		if (one && CSS.supports(one[1], one[2].replace(/!\s*important\s*$/i, '')))
			return true;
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
		if (d === null || typeof d !== 'object' && typeof d !== 'function' && d !== undefined)
			throw typeerr("Failed to execute 'registerProperty' on 'CSS': The provided value is not of type 'PropertyDefinition'.");
		for (const k of ['inherits', 'name'])
			if (d === undefined || d[k] === undefined)
				throw typeerr("Failed to execute 'registerProperty' on 'CSS': Failed to read the '" + k + "' property from 'PropertyDefinition': Required member is undefined.");
		const n = str(d.name), syn = d.syntax === undefined ? '*' : str(d.syntax).trim();
		if (!/^--./.test(n))
			throw domerr('SyntaxError', "Failed to execute 'registerProperty' on 'CSS': Custom property names must start with '--'.");
		if (REGISTERED.has(n))
			throw domerr('InvalidModificationError', "Failed to execute 'registerProperty' on 'CSS': The name provided has already been registered.");
		if (d.initialValue === undefined && syn !== '*')
			throw domerr('SyntaxError', "Failed to execute 'registerProperty' on 'CSS': An initial value must be provided if the syntax is not '*'");
		let iv = d.initialValue === undefined ? '' : str(d.initialValue);
		if (d.initialValue !== undefined && ((iv = closedvalue(iv)) === null || /!/.test(unquoted(iv))) ||
		    N.computed(1, '\u0000regprop syntax: ' + cssquote(syn) + '; inherits: false' + (d.initialValue === undefined ? '' : '; initial-value: ' + iv)) !== '1')
			throw domerr('SyntaxError', "Failed to execute 'registerProperty' on 'CSS': The initial value provided does not parse for the given syntax.");
		REGISTERED.set(n, '@property ' + n + ' { syntax: ' + cssquote(syn) + '; inherits: ' + !!d.inherits + ';' +
			(d.initialValue === undefined ? '' : ' initial-value: ' + iv + ';') + ' }');
		pushadopted(1);
	},
};

// typedom.js
// animate.js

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

// an element of HTML's, whatever kind of document this is (in an SVG
// file createElement's are of no namespace, and are not images or canvases)
function htmlel(name) { return document.createElementNS(HTMLNS, name); }
function Image(width, height) {
	const img = htmlel('img');
	if (width !== undefined)
		img.setAttribute('width', str(width));
	if (height !== undefined)
		img.setAttribute('height', str(height));
	return img;
}
defineProperty(Image, 'prototype', {value: HTMLImageElement.prototype, writable: false});

function Option(text = '', value, defaultSelected = false, selected = false) {
	const o = htmlel('option');
	if (text !== '')
		o.textContent = text;
	if (value !== undefined)
		o.setAttribute('value', str(value));
	if (defaultSelected)
		o.setAttribute('selected', '');
	if (selected)
		setstate(idof(o), 'selected', '');
	else if (defaultSelected)
		unsetstate(idof(o), 'selected');
	return o;
}
Option.prototype = HTMLOptionElement.prototype;

function Audio(src) {
	if (new.target === undefined)
		throw new TypeError("Failed to construct 'Audio': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
	const a = htmlel('audio');
	a.setAttribute('preload', 'auto');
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
		if (!(n instanceof AttrNode) && !isnode(n))
			throw new TypeError("Failed to execute 'serializeToString' on 'XMLSerializer': parameter 1 is not of type 'Node'.");
		return n instanceof AttrNode ? '' : xmltext(idof(n));
	}
}

// a node as XML (DOM Parsing 2.1.2)
const isxml = (i) => otherdocs ? !!docof(i)._xml : N.xml;
const xmlesc = (s) => s.replace(/[&<>]/g, (c) => c === '&' ? '&amp;' : c === '<' ? '&lt;' : '&gt;');
const xmlattresc = (s) => s.replace(/[&<>"\t\n\r]/g, (c) => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', '\t': '&#9;', '\n': '&#xA;', '\r': '&#xD;'})[c]);
const VOIDS = new Set(['area', 'base', 'basefont', 'bgsound', 'br', 'col', 'embed', 'frame', 'hr', 'img', 'input', 'keygen', 'link', 'meta', 'param', 'source', 'track', 'wbr']);
function xmltext(i, ns = null, map = new Map([[XMLNS, ['xml']]]), gen = [1]) {
	switch (N.kind(i)) {
	case TEXT:
		return N.name(i) === '#cdata-section' ? '<![CDATA[' + N.data(i) + ']]>' : xmlesc(N.data(i));
	case COMMENT:
		return N.name(i).charCodeAt(0) === 63 ? '<' + N.name(i) + ' ' + N.data(i) + '?>' : '<!--' + N.data(i) + '-->';
	case DOCTYPE: {
		const w = wrap(i);
		return '<!DOCTYPE ' + w.name + (w.publicId ? ' PUBLIC "' + w.publicId + '"' : w.systemId ? ' SYSTEM' : '') + (w.systemId ? ' "' + w.systemId + '"' : '') + '>';
	}
	case ELEMENT:
		break;
	default:
		return N.children(i, false).map((c) => xmltext(c, ns, map, gen)).join('');
	}
	const w = wrap(i), own = w.namespaceURI, local = w.localName, keys = attrkeys(i).map((k) => [...keyparts(i, k), attrof(i, k) ?? '']);
	map = new Map([...map].map(([k, l]) => [k, l.slice()]));
	const add = (u, p) => { const l = map.get(u); if (l) l.push(p); else map.set(u, [p]); };
	const best = (u, p) => { const l = map.get(u); return l ? l.includes(p) ? p : l[l.length - 1] : null; };
	const make = (u) => { const p = 'ns' + gen[0]++; add(u, p); return p; };
	const here = {__proto__: null};
	let def = null, ignore = false, name, out = '';
	for (const [u, p, l, v] of keys) {
		if (u !== XMLNSNS)
			continue;
		if (p === null)
			def = v;
		else if (v !== XMLNS && !(map.get(v || null) || []).includes(l)) {
			add(v || null, l);
			here[l] = v;
		}
	}
	let inner = ns;
	if (ns === own) {
		ignore = def !== null;
		name = own === XMLNS ? 'xml:' + local : local;
	} else {
		let p = w.prefix;
		const c = p === 'xmlns' ? p : best(own, p);
		if (c !== null && c !== undefined && (p !== null || def !== own)) {
			name = c + ':' + local;
			if (def !== null && def !== XMLNS)
				inner = def || null;
		} else if (p !== null) {
			if (p in here)
				p = make(own);
			else
				add(own, p);
			name = p + ':' + local;
			out = ' xmlns:' + p + '="' + xmlattresc(own ?? '') + '"';
			if (def !== null)
				inner = def || null;
		} else {
			name = local;
			inner = own;
			if (def === null || (def || null) !== own) {
				ignore = true;
				out = ' xmlns="' + xmlattresc(own ?? '') + '"';
			}
		}
	}
	for (const [u, p, l, v] of keys) {
		let c = null;
		if (u !== null) {
			c = best(u, p);
			if (u === XMLNSNS) {
				if (v === XMLNS || p === null && ignore || p !== null && (!(l in here) || here[l] !== v) && (map.get(v) || []).includes(l))
					continue;
				c = p === 'xmlns' ? p : null;
			} else if (c === null) {
				if (p !== null && !(p in here) && !(map.get(u) || []).includes(p)) {
					c = p;
					add(u, p);
				} else
					c = make(u);
				here[c] = u;
				out += ' xmlns:' + c + '="' + xmlattresc(u) + '"';
			}
		}
		out += ' ' + (c ? c + ':' : '') + l + '="' + xmlattresc(v) + '"';
	}
	const kids = N.children(own === HTMLNS && local === 'template' ? templateholder(i) : i, false);
	if (!kids.length && own !== HTMLNS)
		return '<' + name + out + '/>';
	if (!kids.length && VOIDS.has(local))
		return '<' + name + out + ' />';
	return '<' + name + out + '>' + kids.map((k) => xmltext(k, inner, map, gen)).join('') + '</' + name + '>';
}

class Window extends EventTarget {}
handlerprops(INWORKER ? Window.prototype : G, EVENTNAMES.concat(WINDOWEVENTS));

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
	const how = scrollhow(o), all = [];
	const done = () => all.length === 1 ? all[0] : Promise.all(all).then((l) => ({interrupted: l.some((r) => r.interrupted)}));
	if (!N.box(i)[0])
		return done();
	// block and inline are the element's own directions
	const vert = /^vertical|^sideways/.test(N.computed(i, 'writing-mode')), rl = /-rl$/.test(N.computed(i, 'writing-mode')), rtl = N.computed(i, 'direction') === 'rtl';
	const flip = (h, f) => f && h === 'start' ? 'end' : f && h === 'end' ? 'start' : h;
	const hx = vert ? flip(block, rl) : flip(inline, rtl), hy = vert ? flip(inline, rtl !== (N.computed(i, 'writing-mode') === 'sideways-lr')) : block;	// (whose lines run up)
	// its scroll-margin, and each scroller's scroll-padding (Scroll Snap 1 §4.2, §5.1)
	const px = (n, p, room) => {
		const v = N.computed(n, p);
		return v === 'auto' ? 0 : v.endsWith('%') ? parseFloat(v) * room / 100 : parseFloat(v) || 0;
	};
	const four = (n, p, w, h) => [px(n, p + '-top', h), px(n, p + '-right', w), px(n, p + '-bottom', h), px(n, p + '-left', w)];
	const mar = four(i, 'scroll-margin', 0, 0);
	let mx = 0, my = 0;	// (what the scrollers inside have still to go)
	const by = (n, x, y, w, h) => {
		let [, bx, byy, bw, bh] = seenbox(i);
		bx -= mx;
		byy -= my;
		const pad = four(n, 'scroll-padding', w, h);
		bx -= mar[3];
		byy -= mar[0];
		bw += mar[1] + mar[3];
		bh += mar[0] + mar[2];
		x += pad[3];
		y += pad[0];
		w -= pad[1] + pad[3];
		h -= pad[0] + pad[2];
		if (needed)	// (in view: left there; in part: the nearest edge)
			return [bx >= x && bx + bw <= x + w ? 0 : alignby(needed !== 2 && bx < x + w && bx + bw > x ? 'nearest' : hx, bx, bw, x, w),
				byy >= y && byy + bh <= y + h ? 0 : alignby(needed !== 2 && byy < y + h && byy + bh > y ? 'nearest' : hy, byy, bh, y, h)];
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
				all.push(needed ? scrollgo(p, s[0] + dx, s[1] + dy, how) : scrollgo(p, s[0] + dx, s[1] + dy, how, i));
				if (SMOOTH.has(p)) {
					const to = (was, d, most) => d === 0 ? 0 : (was + d > 0 ? Math.min(was + d, most) : Math.max(was + d, -most)) - was;
					const at = N.elscroll(p, 0, 0, false);
					mx += to(s[0], dx, s[4] - s[2]) - (at[0] - s[0]);
					my += to(s[1], dy, s[5] - s[3]) - (at[1] - s[1]);
				}
			}
		}
	}
	// a fixed box moves with the page on the axes its anchor places it by
	const axes = fixed ? +N.computed(holder, '\u0000follows') : 3;
	if (!axes)
		return done();
	const [vw, vh, sx, sy] = scrolledview();
	const [dx, dy] = by(rootel(), sx, sy, vw, vh);
	if (axes & 1 && dx !== 0 || axes & 2 && dy !== 0)
		all.push(scrollgo(0, axes & 1 ? sx + dx : sx, axes & 2 ? sy + dy : sy, how));
	return done();
}

// What is scrolled by a script goes there at once, or a part of the way
// at each frame where the script or its scroll-behavior says smooth.
// The promise is of its having got there, or of something else having
// scrolled it meanwhile (CSSOM View's scroll methods).
const SMOOTH = new Map();	// what is on its way: stopped by calling
const SMOOTHMS = 250;
// what an operation that gives a promise throws is its promise's (Web IDL 3.7.7)
function promised(f) {
	try { return f(); } catch (e) { return Promise.reject(e); }
}
function scrollargs(a) {
	if (a.length === 1 && a[0] !== undefined && a[0] !== null && typeof a[0] !== 'object' && typeof a[0] !== 'function')
		throw new TypeError("Failed to execute 'scroll': The provided value is not of type 'ScrollToOptions'.");
	return a;
}
function scrollhow(o) {
	const h = o !== null && typeof o === 'object' && o.behavior !== undefined ? str(o.behavior) : 'auto';
	if (h !== 'auto' && h !== 'instant' && h !== 'smooth')
		throw new TypeError(`Failed to read the 'behavior' property from 'ScrollOptions': The provided value '${h}' is not a valid enum value of type ScrollBehavior.`);
	return h;
}
var pagekey = 0;	// (8: by a key that scrolls a page)
function scrollgo(i, x, y, how = 'auto', into, by = 0) {	// i: 0 is the window; by: 1, said how far to go, not where
	by |= pagekey;
	const el = i || rootel(), snaps = el && N.computed(el, 'scroll-snap-type') !== 'none', snapway = (n) => { if (snaps) N.computed(el, '\0snapway ' + n); };
	const at = () => i ? N.elscroll(i, 0, 0, false) || [0, 0] : N.viewport().slice(2, 4);
	const set = (x, y) => { i ? into === undefined ? N.elscroll(i, x, y, true) : N.elscroll(i, x, y, true, into) : N.scroll(x, y); };
	if (how === 'auto') {
		const e = i || rootel();
		how = e && N.computed(e, 'scroll-behavior') === 'smooth' ? 'smooth' : 'instant';
	}
	const now = SMOOTH.get(i);
	if (now && how === 'smooth' && now.x === x && now.y === y)	// (it is going there)
		return now.done;
	if (now)
		now.stop();
	const [fx, fy] = at();
	if (how === 'instant' || fx === x && fy === y) {
		snapway(by);
		set(x, y);
		return Promise.resolve({interrupted: false});
	}
	const [ax, ay] = [x, y];
	if (snaps) {	// (on its way to where it will snap)
		snapway(by | 4);
		[x, y] = i ? into === undefined ? N.elscroll(i, x, y, true) : N.elscroll(i, x, y, true, into) : N.computed(el, '\0snapdest ' + Math.trunc(x) + ' ' + Math.trunc(y)).split(' ').map(Number);
		if (fx === x && fy === y)
			return Promise.resolve({interrupted: false});
	}
	const way = {x: ax, y: ay};
	return way.done = new Promise((resolve) => {
		const t0 = N.now(), end = (interrupted) => { SMOOTH.delete(i); going = false; if (!SMOOTH.size) N.computed(1, '\0gliding 0'); resolve({interrupted}); };
		let was = [fx, fy], going = true;
		way.stop = () => end(true);
		SMOOTH.set(i, way);
		N.computed(1, '\0gliding 1');
		const step = () => {
			if (!going)
				return;
			const [cx, cy] = at();
			if (cx !== was[0] || cy !== was[1])
				return end(true);
			const k = Math.min(1, (N.now() - t0) / SMOOTHMS), e = k * k * (3 - 2 * k);
			if (k === 1) {
				set(x, y);
				if (i)
					wasscrolled(i);	// (it may have been there a frame ago)
				return end(false);
			}
			snapway(2);
			set(Math.trunc(fx + (x - fx) * e), Math.trunc(fy + (y - fy) * e));
			was = at().slice(0, 2);
			settimer(step, 16, [], false);
		};
		settimer(step, 16, [], false);
	});
}

function winscroll(a, by) {
	const v = N.viewport(), how = scrollhow(a[0]);
	let [x, y] = scrollargs(a);
	if (typeof x === 'object' && x)
		[x, y] = [x.left, x.top];
	x = x === undefined ? by ? 0 : v[2] : +x || 0;
	y = y === undefined ? by ? 0 : v[3] : +y || 0;
	const p = scrollgo(0, by ? v[2] + x : x, by ? v[3] + y : y, how, undefined, by ? 1 : 0);
	if (by)
		scrolledby(rootel(), v[2], v[3], N.viewport().slice(2), v[2] + x, v[3] + y);
	return p;
}
function elscrollto(el, args, by) {
	const i = idof(el), [a, b] = scrollargs(args);
	let x, y;
	if (isviewportel(i)) {
		const vp = N.viewport();
		x = vp[2]; y = vp[3];
	} else {
		const s = N.elscroll(i, 0, 0, false);
		if (!s)
			return Promise.resolve({interrupted: false});
		x = s[0]; y = s[1];
	}
	const how = scrollhow(a), ox = x, oy = y;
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
	const p = scrollgo(isviewportel(i) ? 0 : i, x, y, how, undefined, by ? 1 : 0);
	if (by)
		scrolledby(i, ox, oy, isviewportel(i) ? N.viewport().slice(2) : N.elscroll(i, 0, 0, false), x, y);
	return p;
}
// i was at (x, y), is at now and is going to (tx, ty), told how far: what
// scroll-state(scrolled) is of
function scrolledby(i, x, y, now, tx, ty) {
	const on = SMOOTH.has(i === rootel() ? 0 : i);
	const dx = (on ? tx : now[0]) - x, dy = (on ? ty : now[1]) - y;
	if (dx || dy)
		N.computed(i, '\u0000scrolledby ' + Math.sign(dx) + ' ' + Math.sign(dy));
}

// The window's named properties (HTML's named properties object, on the
// global's prototype chain): an element by its id, or an embed, form,
// iframe, img or object by its name, for a name nothing else on the
// global has (a script's `toggler.classList`, WPT's invalidation tests)
const NAMEDTAGS = 'embed[name],form[name],iframe[name],img[name],object[name]';
function namedelement(k) {
	if (typeof k !== 'string' || k === '')
		return null;
	const e = document.getElementById(k), l = [];
	if (e !== null && N.ns(idof(e)) === 0 && document.querySelectorAll('[id="' + CSS.escape(k) + '"]').length === 1)
		return e;
	for (const x of document.querySelectorAll(NAMEDTAGS))
		if (N.ns(idof(x)) === 0 && x.getAttribute('name') === k && x !== e)
			l.push(x);
	if (e === null && l.length < 2)
		return l[0] || null;
	const all = document.querySelectorAll('[id="' + CSS.escape(k) + '"]');
	if (all.length + l.length === 1)
		return e;
	return new HTMLCollection(KEY, [...all, ...l].sort((a, b) => a.compareDocumentPosition(b) & 4 ? -1 : 1));
}
function namedproperties(proto) {
	const o = Object.create(proto, {[Symbol.toStringTag]: {value: 'WindowProperties', configurable: true}});
	return new Proxy(o, {
		getOwnPropertyDescriptor(o, k) {
			const d = Reflect.getOwnPropertyDescriptor(o, k);
			if (d || typeof k !== 'string' || Reflect.has(o, k))
				return d;
			const e = namedelement(k);
			return e === null ? undefined : {value: e, writable: true, enumerable: false, configurable: true};
		},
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
// (its members are its own and stay as they are: WebIDL's LegacyUnforgeable)
for (const k of Reflect.ownKeys(Location.prototype))
	if (k !== 'constructor' && k !== Symbol.toStringTag) {
		const d = Object.getOwnPropertyDescriptor(Location.prototype, k);
		(d.configurable = false, d.enumerable = true);
		if ('value' in d)
			d.writable = false;
		defineProperty(location, k, d);
		delete Location.prototype[k];
	}
defineProperty(location, 'valueOf', {value: Object.prototype.valueOf});
defineProperty(location, Symbol.toPrimitive, {value: undefined});
N.fixproto(location);
const history = new History(KEY);
// a document's named properties (HTML 3.1.6), asked for when it has no
// other of the name: an iframe by its window, several as a collection
{
	const named = (k) => {
		if (k === '')
			return undefined;
		const all = live(document, 'nameables', () => N.select(1, 'embed[name],form[name],iframe[name],img[name],object[name],object[id]', true).filter((i) => N.ns(i) === 0), {gen: byattrs});
		if (k === undefined) {	// all of them
			const names = new Set();
			for (const i of LIVEOF.get(all).ids()) {
				const t = N.name(i), id = N.attr(i, 'id'), name = N.attr(i, 'name');
				if (id && (t === 'object' || t === 'img' && name))
					names.add(id);
				if (name)
					names.add(name);
			}
			return [...names];
		}
		const of = (i) => N.attr(i, 'name') === k || N.attr(i, 'id') === k && (N.name(i) === 'object' || N.name(i) === 'img' && N.attr(i, 'name') !== '');
		const l = LIVEOF.get(all).ids().filter(of);
		if (l.length > 1)
			return live(document, 'nameables ' + k, () => LIVEOF.get(all).ids().filter(of), {gen: byattrs});
		return l.length === 0 ? undefined : N.name(l[0]) === 'iframe' ? wrap(l[0]).contentWindow : wrap(l[0]);
	};
	N.onmiss(document, named);
}
const localStorage = persistent('local'), sessionStorage = storage();
const customElements = new CustomElementRegistry();

Object.setPrototypeOf(Window.prototype, namedproperties(EventTarget.prototype));
Object.setPrototypeOf(G, Window.prototype);
if (!INWORKER)
	N.fixproto(G);

globals({
	window: G, self: G, frames: G, parent: G, top: G,
	EventTarget, Event, UIEvent, MouseEvent, PointerEvent, WheelEvent, KeyboardEvent, FocusEvent, InputEvent,
	CompositionEvent, TouchEvent, CustomEvent, ErrorEvent, MessageEvent, PageTransitionEvent, PopStateEvent,
	HashChangeEvent, ProgressEvent, SubmitEvent, SnapEvent, ContentVisibilityAutoStateChangeEvent, AnimationEvent, TransitionEvent, StorageEvent,
	PromiseRejectionEvent, BeforeUnloadEvent, SecurityPolicyViolationEvent, DOMException,
	Node, Element, HTMLElement, ...SVGCLASSES, MathMLElement, CharacterData, Text,
	CDATASection, Comment, ProcessingInstruction, DocumentType, DocumentFragment, ShadowRoot, Document, HTMLDocument,
	XMLDocument, Attr, NamedNodeMap, NodeList, HTMLCollection, DOMTokenList, DOMStringMap, CSSStyleDeclaration, CSSStyleProperties, CSSFontFaceDescriptors, CSSPositionTryDescriptors, CSSFunctionDescriptors, StyleSheetList, DOMRect,
	DOMRectReadOnly, MutationObserver, WebKitMutationObserver: MutationObserver, MutationRecord,
	IntersectionObserver, IntersectionObserverEntry, ResizeObserver, ResizeObserverEntry, ResizeObserverSize, PerformanceObserver, PerformanceEntry, PerformanceResourceTiming, PerformancePaintTiming, CustomElementRegistry,
	DOMImplementation, Range, StaticRange, Highlight, HighlightRegistry, Selection, TreeWalker, NodeIterator, NodeFilter, Location, History, Storage, Window,
	FontFace, FontFaceSet, StyleSheet, CSSStyleSheet, MediaList, CSSRuleList, CSSRule, CSSGroupingRule, CSSStyleRule, CSSNestedDeclarations, CSSConditionRule, CSSMediaRule,
	CSSSupportsRule, CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSStartingStyleRule, CSSImportRule, CSSNamespaceRule,
	CSSFontFaceRule, CSSPageRule, CSSMarginRule, CSSPageDescriptors, CSSKeyframesRule, CSSKeyframeRule, CSSCounterStyleRule, CSSPropertyRule, CSSPositionTryRule, CSSFunctionRule, CSSFunctionDeclarations,
	CSSFontPaletteValuesRule, CSSFontFeatureValuesRule, CSSFontFeatureValuesMap, CSSViewTransitionRule,
	DOMPoint, DOMPointReadOnly, DOMMatrix, DOMMatrixReadOnly, WebKitCSSMatrix: DOMMatrix,
	URL, URLSearchParams, Origin, TextEncoder, TextDecoder, Blob, File, FileReader, FormData, Headers, Request,
	Response, ReadableStream, AbortController, AbortSignal, XMLHttpRequest, XMLHttpRequestEventTarget,
	XMLHttpRequestUpload, MediaQueryList, MessageChannel, MessagePort, BroadcastChannel, Worker, DOMParser,
	XMLSerializer, Image, Option, Audio, HTMLUnknownElement,
	document, location, history, navigator, performance, console, crypto, localStorage,
	sessionStorage, customElements, CSS, trustedTypes, Screen, VisualViewport, MediaQueryListEvent,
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
	scrollTo(...a) { return promised(() => winscroll(a, false)); },
	scroll(...a) { return promised(() => winscroll(a, false)); },
	scrollBy(...a) { return promised(() => winscroll(a, true)); },
	alert(m) { N.log('alert: ' + str(m === undefined ? '' : m)); },
	confirm(m) { N.log('confirm: ' + str(m === undefined ? '' : m)); return false; },
	prompt(m) { N.log('prompt: ' + str(m === undefined ? '' : m)); return null; },
	print() {}, stop() {}, focus() {}, blur() {}, close() {},
	open() { return null; },
	...Object.fromEntries(['moveTo', 'moveBy', 'resizeTo', 'resizeBy'].map((k) => [k, ({[k](x, y) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute '" + k + "' on 'Window': 2 arguments required, but only " + arguments.length + ' present.');
	}})[k]])),
	reportError: (x) => report(x),
	captureEvents() {}, releaseEvents() {},
	name: '', status: '', closed: false, opener: null, length: 0, frameElement: null,
	isSecureContext: true, crossOriginIsolated: false, originAgentCluster: false,
	external: {AddSearchProvider() {}, IsSearchProviderInstalled() {}},
	clientInformation: navigator, styleMedia: {type: 'screen', matchMedium: () => false},
	speechSynthesis: undefined, indexedDB: undefined, caches: undefined,
});
if (!INWORKER) {	// (strings, whatever they are given)
	let windowname = '', windowstatus = '';
	defineProperty(G, 'name', {get: () => windowname, set: (v) => { windowname = str(v); }, enumerable: true, configurable: true});
	defineProperty(G, 'status', {get: () => windowstatus, set: (v) => { windowstatus = str(v); }, enumerable: true, configurable: true});
}
for (const [k, f] of [['innerWidth', () => N.viewport()[0]], ['innerHeight', () => N.viewport()[1]],
	['outerWidth', () => N.viewport()[0]], ['outerHeight', () => N.viewport()[1]],
	['scrollX', () => scrolledview()[2]], ['scrollY', () => scrolledview()[3]],
	['pageXOffset', () => scrolledview()[2]], ['pageYOffset', () => scrolledview()[3]],
	['screenX', () => 0], ['screenY', () => 0], ['screenLeft', () => 0], ['screenTop', () => 0],
	['devicePixelRatio', () => 1], ['screen', () => screen], ['visualViewport', () => visualViewport], ['event', () => currentEvent], ['origin', () => origin(parseurl(pageurl))]])
	defineProperty(G, k, {get: getter(k, function () {
		if (this !== undefined && this !== null && this !== G)
			throw new TypeError('Illegal invocation');
		return f();
	}).get, set: setter(k, function (v) {
		if (this !== undefined && this !== null && this !== G)
			throw new TypeError('Illegal invocation');
		defineProperty(G, k, {value: v, writable: true, configurable: true, enumerable: true});
	}), configurable: true, enumerable: true});
defineProperty(G, 'location', {get: () => location, set: (v) => navigate(v, notloaded()), configurable: INWORKER, enumerable: true});
defineProperty(G, 'document', {value: document, writable: false, configurable: INWORKER, enumerable: true});

for (const C of [StyleSheet, CSSStyleSheet, MediaList, CSSRuleList, MediaQueryList, Screen, VisualViewport, CSSRule, CSSGroupingRule, CSSStyleRule, CSSConditionRule, CSSMediaRule,
	CSSSupportsRule, CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSImportRule, CSSNamespaceRule, CSSFontFaceRule, CSSPageRule, CSSMarginRule,
	CSSKeyframesRule, CSSKeyframeRule, CSSCounterStyleRule, CSSPropertyRule, CSSPositionTryRule, CSSFontPaletteValuesRule, CSSFontFeatureValuesRule])
	strict(C);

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
	const t = N.attr(i, 'type'), l = N.ns(i) === 0 ? N.attr(i, 'language') : null;
	const tt = t !== null ? t === '' ? 'text/javascript' : lowascii(t.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, '')) :
		l !== null && l !== '' ? 'text/' + l.toLowerCase() : 'text/javascript';
	if (JSTYPES.has(tt)) {
		// (for=window event=onload, as old pages have it: any other never runs)
		const f = N.attr(i, 'for'), e = N.attr(i, 'event');
		if (N.ns(i) === 0 && f !== null && e !== null && (!/^[\t\n\f\r ]*window[\t\n\f\r ]*$/i.test(f) || !/^[\t\n\f\r ]*onload(\(\))?[\t\n\f\r ]*$/i.test(e)))
			return null;
		return 'classic';
	}
	if (t !== null && lowascii(t) === 'module')
		return 'module';
	return null;
}

// a classic script element's request: no-cors, with cookies; or as its crossorigin says
const SCRIPTFETCH = 'mode no-cors\ncredentials include\n';
function scriptmode(i) {
	const c = N.attr(i, 'crossorigin');
	return c === null ? SCRIPTFETCH : 'mode cors\ncredentials ' + (lowascii(c) === 'use-credentials' ? 'include' : 'same-origin') + '\n';
}

// the document's scripts' sources, fetched at once and in parallel (as
// a browser's preload scanner does), by URL and mode
const PREFETCH = new Map();
function prefetch(url, mode) {
	const key = mode + url;
	let e = PREFETCH.get(key);
	if (e)
		return e;
	PREFETCH.set(key, e = {r: null, then: []});
	startfetch('GET', url, mode, null, (status, st, u, header, body, err) => {
		// (said: a script that did not come is why a page does nothing)
		if (err !== undefined)
			N.log('a script was not fetched: ' + url + ': ' + err);
		e.r = {ok: err === undefined && status >= 200 && status < 300, url: u || url, header, body};
		for (const f of e.then.splice(0))
			f(e.r);
	}, 'script');
	return e;
}

// what is not a script whatever is asked for (Fetch 2.2.7), or is not when its server says so
function scriptblocked(r) {
	const t = mimeof(r.header);
	return /^(image|audio|video)\//.test(t) || t === 'text/csv' ||
		/^nosniff$/i.test((parseheaders(r.header || '').get('x-content-type-options') || '').split(',')[0].trim()) && !JSTYPES.has(t);
}

// a script of HTML's, or an svg's (SVG 2 §15.2), whose source is its href
const scriptns = (i) => N.ns(i) === 0 || N.ns(i) === 1;
const scriptsrc = (i) => N.ns(i) === 0 ? N.attr(i, 'src') : N.attr(i, 'href') ?? N.attr(i, 'xlink:href');
const scripttext = (i) => N.children(i, false).filter((k) => N.kind(k) === TEXT).map((k) => N.data(k)).join('');

// What is to be run of a script element (HTML 4.12.1.1, "prepare the
// script element"): undefined for one that is never to be, or not yet.
// parser: it is the parser that has come to it.
function prepare(i, parser) {
	if (STARTED.has(i))
		return undefined;
	const type = scripttype(i), src = scriptsrc(i), text = src === null ? scripttext(i) : '';
	if (type === null || src === null && text === '' || !parser && !connected(i))
		return undefined;
	if (parser)
		PARSERSCRIPT.add(i);
	STARTED.add(i);
	if (type === 'classic' && N.ns(i) === 0 && N.attr(i, 'nomodule') !== null)
		return undefined;
	const e = {i, type, src, text, url: null, async: N.ns(i) === 0 ? wrap(i).async : N.attr(i, 'async') !== null || !parser,
		ready: false, then: null, rec: null, r: null, until: 0, before: 0};
	e.waits = type === 'module' || src !== null && N.ns(i) === 0 && N.attr(i, 'defer') !== null;	// (for all the page to be parsed)
	e.integrity = N.attr(i, 'integrity') || '';
	e.creds = lowascii(N.attr(i, 'crossorigin') || '') === 'use-credentials' ? 'include' : 'same-origin';
	e.charset = N.attr(i, 'charset') || '';
	if (src !== null)
		e.url = src.trim() === '' ? null : resolve(src.trim());
	return e;
}

// e's source fetched, or what it imports, and done called in a task when it can be run
function readyscript(e, done) {
	const told = () => queuetask(() => { e.ready = true; done(); });
	if (e.src !== null && e.url === null)
		return told();
	if (e.type === 'classic') {
		if (e.src === null)
			return told();
		const p = prefetch(e.url, scriptmode(e.i)), got = (r) => { e.r = r; e.ready = true; done(); };
		return p.r ? queuetask(() => got(p.r)) : p.then.push(got);
	}
	(async () => {
		const opts = {creds: e.creds};
		const rec = e.src !== null ? await fetchmodule(e.url, '', opts, e.integrity) : modulerecord(e.text, baseurl(), true, opts);
		if (rec && await modulegraph(rec))
			e.rec = rec;
		told();
	})();
}

// a script run (HTML 4.12.1.1, "execute the script element").  top: from
// a task, so what it leaves to be done is done as it returns.
let nowrites = false;	// document.write does nothing: the parser waits for no such script
function runscript(e, top) {
	const i = e.i, from = e.src !== null;
	if (W[i] && docof(i) !== document)
		return;	// (it is another document's now)
	const r = e.r;
	let ok = e.type === 'module' ? e.rec !== null : !from || e.url !== null && r.ok && !scriptblocked(r);
	if (ok && r && e.integrity !== '' && !integral(e.integrity, r.body)) {
		N.log(`a script was not run: ${e.url}: its integrity is not what was asked for`);
		ok = false;
	}
	if (!ok)
		return fire(wrap(i), 'error', {});
	const prev = currentScript, writes = nowrites;
	currentScript = e.type === 'classic' && !inshadow(i) ? wrap(i) : null;
	nowrites = e.type === 'module' || from && (e.async || e.waits || !PARSERSCRIPT.has(i));
	try {
		if (e.type === 'module')
			runmodule(e.rec);
		else {
			const [bad, v] = from ? N.eval(bodychars(r.body, charsetof(r.header) || e.charset || document.characterSet), r.url) : N.eval(e.text, pageurl);
			if (bad)
				report(v);
		}
		if (top)
			N.drain();
	} finally {
		(currentScript = prev, nowrites = writes);
	}
	if (from)
		fire(wrap(i), 'load', {});
}
const charsetof = (header) => { const m = /;\s*charset\s*=\s*"?([^\s;"]+)/i.exec(parseheaders(header || '').get('content-type') || ''); return m ? m[1] : ''; };
const inshadow = (i) => SHADOWS.length > 0 && wrap(i).getRootNode() instanceof ShadowRoot;

// HTML's fragment parsing (innerHTML, outerHTML, insertAdjacentHTML)
// marks the scripts it makes already started: they never run, so
// body.innerHTML += ... does not run the page's scripts again
// (in a table's parts or a select, the markup parsed inside them, as
// the context element sets the insertion mode: a tbody's innerHTML of
// <tr>s, insert-after-colgroup)
const FRAGCTX = {table: ['table'], tbody: ['table', 'tbody'], thead: ['table', 'thead'], tfoot: ['table', 'tfoot'],
	tr: ['table', 'tbody', 'tr'], colgroup: ['table', 'colgroup'], select: ['select']};
// (ctx: the context element or its name; one of SVG or MathML has what
// is in it of its namespace, and CDATA sections)
function fragparse(s, ctx) {
	let nodes, path;
	const quiet = typeof ctx === 'number' && scriptless(ctx);
	if (typeof ctx === 'number') {
		const ns = N.kind(ctx) === ELEMENT ? N.ns(ctx) : 0;
		if (ns === 1 || ns === 2) {
			const root = ns === 1 ? 'svg' : 'math', name = N.name(ctx);
			path = name === root ? [root] : [root, name];
		} else
			ctx = N.kind(ctx) === ELEMENT && ns === 0 ? N.name(ctx) : undefined;
	}
	const foreign = path !== undefined;
	if (!foreign && ctx)
		path = FRAGCTX[ctx];
	if (path) {
		let w = 0, l = N.parse(path.map((t) => '<' + t + '>').join('') + s, false, quiet);
		let after = [];	// what comes once an end tag has closed the context, which it cannot
		for (const t of path) {
			w = l.find((n) => N.kind(n) === ELEMENT && N.name(n) === t) || 0;
			if (!w)
				break;
			after = l.slice(l.indexOf(w) + 1).concat(after);
			l = N.children(w, false);
		}
		nodes = w ? l : N.parse(s, false, quiet);
		if (w && foreign)
			nodes = nodes.concat(after);
		if (w)
			for (const n of nodes)
				N.remove(n);
	} else
		nodes = N.parse(s, false, quiet);
	started(nodes);
	for (const n of nodes)
		if (N.kind(n) === ELEMENT) {
			N.name(n) === 'select' && oneselected(n, n);
			for (const s of N.descendants(n, 'name', 'select'))
				oneselected(s, s);
		}
	return nodes;
}
function started(nodes) {
	for (const n of nodes) {
		if (N.kind(n) !== ELEMENT)
			continue;
		if (N.name(n) === 'script')
			STARTED.add(n);
		for (const d of N.descendants(n, 'name', 'script'))
			STARTED.add(d);
		if (N.name(n) === 'template' && N.ns(n) === 0 && N.first(n) !== 0 && N.attr(n, 'shadowrootmode') === null)
			templatecontent(n);
		splittemplates(n);
	}
}

// a script put into the document by script, or given a source or text
// there: an inline one runs now, any other when it has all come
// (one the parser put in runs in its turn: step)
function scriptinserted(i) {
	if (loading && TOPARSE.has(i) || movedwhole)	// (moveBefore's moving steps run none)
		return;
	const e = prepare(i, false);
	if (!e)
		return;
	if (e.type === 'classic' && e.src === null)
		runscript(e, false);
	else
		launch(e);
}

// a script run when it has come; one that is not async, after those
// before it that are not.  The window's load event waits for those
// begun before it.
const PENDINGSCRIPTS = new Set();
const INORDER = [];
// (before: the parser met i only once it had run that one)
const HELD = [];
const heldby = (b) => b && !STARTED.has(b) && connected(b);
function unheld() {
	for (const e of HELD.splice(0))
		if (heldby(e.before))
			HELD.push(e);
		else
			queuetask(() => launched(e));
}
function launched(e) {
	PENDINGSCRIPTS.delete(e);
	if (e.before !== undefined && yettocome(e.i))	// (it runs, so the parser has come to it)
		mirrorparsed(lastparsed = e.i);
	runscript(e, true);
}
function launch(e) {
	if (blocksrender(e.i))
		e.until = Date.now() + 5000;	// no frame until it has run (HTML §2.6.7), or it is not coming
	PENDINGSCRIPTS.add(e);
	if (!e.async)
		INORDER.push(e);
	readyscript(e, () => {
		if (heldby(e.before))
			HELD.push(e);
		else if (e.async)
			launched(e);
		else
			nextinorder();
	});
}
function nextinorder() {
	if (!INORDER.length || !INORDER[0].ready)
		return;
	const e = INORDER.shift();
	if (INORDER.length)
		queuetask(nextinorder);
	launched(e);
}

// a handler from an on... attribute, made when first wanted
function attrhandler(t, type) {
	let el = null;
	if (t === G) {
		if (WINDOWEVENTS.includes(type) || WINDOWSTOO.includes(type))
			el = document.body;
	} else if (isnode(t) && N.kind(idof(t)) === ELEMENT)
		el = t;
	if (!el)
		return undefined;
	const smil = el instanceof SVGAnimationElement;	// (its onend is of endEvent: SVG 2 §19.5)
	if (smil && /^(begin|end|repeat)$/.test(type))
		return undefined;
	const src = N.attr(idof(el), 'on' + (smil ? type.replace(/^(begin|end|repeat)Event$/, '$1') : lower(type)));
	if (src === null)
		return undefined;
	const key = src;
	let cache = ATTRHANDLERS.get(t);
	if (!cache)
		ATTRHANDLERS.set(t, cache = new Map());
	const c = cache.get(type);
	if (c && c[0] === key)
		return c[1];
	const f = inlinehandler(t === G ? null : el, 'on' + type, src);
	cache.set(type, [key, f]);
	return f;
}
const ATTRHANDLERS = new WeakMap();

// ---- what a click does (DOM 2.9's activation behavior, HTML 6.4) ----

const lowtype = (i) => lowascii(N.attr(i, 'type') || '');
// the element among those a click goes to that it activates: the first
// that does anything for one.  What is interactive and does its own
// thing (a player's controls, a frame, a select) keeps a click from the
// summary or label it is in.
function activator(path, ev) {
	let labels = 0;
	for (let k = 0; k < path.length; k++) {
		if (k > 0 && !ev._bubbles)
			return 0;
		if (!isnode(path[k]))
			continue;
		const i = idof(path[k]);
		if (N.kind(i) !== ELEMENT)
			continue;
		const ns = N.ns(i);
		if (ns === 1 && N.name(i) === 'a')
			if (N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null)
				return i;
		if (ns !== 0)
			continue;
		switch (N.name(i)) {
		case 'a': case 'area':
			if (N.attr(i, 'href') !== null)
				return i;
			break;
		case 'input':
			if (lowtype(i) === 'hidden')
				break;
			return isdisabled(i) ? 0 : i;
		case 'button':
			return isdisabled(i) ? 0 : i;
		case 'label':
			if (labels++)	// (a label in a label keeps the click from it)
				return 0;
			if (wrap(i).control)
				return i;
			break;
		case 'summary':
			if (summaryfor(i))
				return i;
			break;
		case 'select': case 'textarea': case 'embed': case 'iframe': case 'details':
			return 0;
		case 'audio': case 'video':
			if (N.attr(i, 'controls') !== null)
				return 0;
			break;
		case 'img':
			if (N.attr(i, 'usemap') !== null)
				return 0;
			break;
		}
	}
	return 0;
}
// a checkbox or a radio button is as clicked while its click is told of,
// and is put back if a handler prevents it: what puts it back, or null
function preactivate(i) {
	if (N.name(i) !== 'input' || N.ns(i) !== 0)
		return null;
	const t = lowtype(i), w = wrap(i);
	if (t === 'checkbox') {
		const was = w.checked, ind = w.indeterminate;
		w.checked = !was;
		w.indeterminate = false;
		return () => { w.checked = was; w.indeterminate = ind; };
	}
	if (t === 'radio') {
		const was = w.checked, other = radiogroup(i).find((r) => r !== i && N.attr(r, 'checked') !== null) || 0;
		if (was)
			return Object.assign(() => {}, {same: true});	// (nothing changes: nothing is told)
		w.checked = true;
		return () => {
			if (other && lowtype(other) === 'radio' && radiogroup(i).includes(other))
				wrap(other).checked = true;
			else
				w.checked = false;
		};
	}
	return null;
}
const FORWARDING = new Set();	// labels whose click is being given to their control
function activate(i, ev, same, target) {
	const name = N.name(i), w = wrap(i);
	if (name === 'a' || name === 'area') {
		const href = (N.attr(i, 'href') ?? N.attr(i, 'xlink:href')).trim(), t = N.attr(i, 'target');
		if (connected(i) && (href.startsWith('#') || /^javascript:/i.test(href) || t === null || t === '' || t === '_self'))
			navigate(href, false);
		return;
	}
	if (name === 'summary') {
		summaryworks(i);
		return;
	}
	if (name === 'label') {
		const c = w.control;
		if (!c || FORWARDING.has(i) || isdisabledctl(idof(c)))
			return;
		FORWARDING.add(i);
		try {
			const e = new PointerEvent('click', Object.assign({}, ev._f, {bubbles: true, cancelable: true, composed: true, view: ev.view, detail: ev.detail}));
			if (dispatch(c, ev.isTrusted ? trusted(e) : e) !== false && ev.isTrusted && !e.defaultPrevented && c instanceof HTMLSelectElement &&
			    !(parseInt(N.attr(idof(c), 'size') || (c.multiple ? '4' : '1')) > 1) && N.attr(idof(c), '\u0000select-open') === null)
				dropdown(c, true);
		} finally {
			FORWARDING.delete(i);
		}
		return;
	}
	const t = name === 'button' ? buttontype(i) : lowtype(i), f = w.form;
	if (t === 'checkbox' || t === 'radio') {
		if (!w.isConnected || same)
			return;
		usered(i);
		fire(w, 'input', {bubbles: true, composed: true});
		fire(w, 'change', {bubbles: true});
		return;
	}
	if ((!f || t !== 'reset' && t !== 'submit' && t !== 'image') &&
	    (N.attr(i, 'popovertarget') !== null || N.attr(i, 'commandfor') !== null))
		buttonworks(i, isnode(target) ? idof(target) : i);
	if (f && !connected(i))
		return;
	if (!f || t !== 'reset' && t !== 'submit' && t !== 'image') {
		// a control that sends or resets no form leaves the click to the
		// link it is in too, as browsers have it (whatwg/html 10032)
		const a = w.closest('a[href]');
		if (a && !/^(file|color)$/.test(t))
			activate(idof(a), ev, same, target);
		return;
	}
	if (t === 'reset' && f)
		f.reset();
	else if ((t === 'submit' || t === 'image') && f && maysend(idof(f), i) && fire(f, 'submit', {bubbles: true, cancelable: true, submitter: w}, SubmitEvent))
		submitform(idof(f), i, t === 'image' ? Math.round(ev.offsetX || 0) + ',' + Math.round(ev.offsetY || 0) : null);
}
// a person's click on i, told of: whether what it does is done (what
// goes to another page or sends a form is the browser's to do)
function didclick(i) {
	if (!i || N.ns(i) !== 0)
		return false;
	const name = N.name(i);
	if (name === 'summary' || name === 'input' && /^(checkbox|radio|reset)$/.test(lowtype(i)) || name === 'button' && buttontype(i) === 'reset')
		return true;
	// a form that closes its dialog sends nothing
	const f = name === 'button' && buttontype(i) === 'submit' || name === 'input' && /^(submit|image)$/.test(lowtype(i)) ? wrap(i).form : null;
	return !!f && submitby(idof(f), i) === 'dialog';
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
const UNDRAWNSVG = new Set(['clipPath', 'defs', 'desc', 'linearGradient', 'marker', 'mask', 'metadata', 'pattern', 'radialGradient', 'script', 'style', 'title', 'symbol', 'filter']);
const CLICKING = new Set();	// what click() is being done to
const hastab = (i) => /^[\t\n\f\r ]*[-+]?[0-9]/.test(N.attr(i, 'tabindex') ?? '');	// (one that is no integer is none)
function canvasoff(i) {	// in a canvas that is not shown, or not shown itself were it not in one: no fallback content (HTML 4.12.5)
	let c = 0;
	for (let p = N.parent(i); p; p = N.parent(p))
		if (N.name(p) === 'canvas' && N.ns(p) === 0)
			c = p;
	if (!c)
		return false;
	if (!N.box(c)[0] || !flatin(i, c))
		return true;
	for (let p = i; p && p !== c; p = flatup(p))
		if (N.kind(p) === ELEMENT && N.computed(p, 'display') === 'none')
			return true;
	return false;
}
function canfocus(i) {
	const nm = N.name(i);
	if (N.ns(i) === 1)	// what is in an svg's definitions is not rendered (SVG 2 §16.1.1)
		for (let p = i; p && N.kind(p) === ELEMENT && N.ns(p) === 1; p = N.parent(p))
			if (UNDRAWNSVG.has(N.name(p)))
				return false;
	if (hastab(i) || W[i] && W[i]._shadowroot || (N.attr(i, 'contenteditable') ?? 'false') !== 'false')
		return true;
	switch (nm) {
	case 'input': case 'select': case 'textarea': case 'button':
		return N.attr(i, 'disabled') === null;
	case 'a': case 'area':
		return N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null;
	case 'iframe': case 'object': case 'embed': case 'summary':
		return true;
	case 'details':	// (with no summary of its own it is given one)
		return N.ns(i) === 0 && !N.children(i, true).some((c) => N.name(c) === 'summary');
	case 'audio': case 'video':
		return N.attr(i, 'controls') !== null;
	}
	return nm.includes('-');
}

// whether a person can scroll i: its keys can, so it takes the focus
function userscroller(i) {
	if (i === rootel() || !/auto|scroll/.test(N.computed(i, 'overflow-y') + N.computed(i, 'overflow-x')))
		return false;
	const s = N.elscroll(i, 0, 0, false);
	return !!s && (s[4] > s[2] || s[5] > s[3]);
}
function focusable(i) {	// what a press on i gives the focus to
	for (let p = i; p; p = flatup(p)) {
		if (N.kind(p) !== ELEMENT)
			continue;
		if (inertat(p))
			return 0;
		const d = W[p] && W[p]._shadowroot && W[p]._shadowroot._delegates ? delegate(p) : 0;
		if (d)
			return d;
		const nm = N.name(p);
		if (hastab(p) || edithost(p) === p || ['input', 'select', 'textarea', 'button', 'a', 'area', 'summary', 'iframe'].includes(nm) && canfocus(p) && !isdisabledctl(p))
			return p;
	}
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

// keys.js
// drag.js
// internals.js
// partial.js

function hostevent(kind, node, x, y, key) {
	if (kind === 'click' || kind === 'key' && key !== 27) {
		activated = N.now();
		everactive = true;
	}
	if (kind === 'click')
		for (let p = element(node); p; p = N.parent(p))
			if (N.name(p) === 'select' && N.ns(p) === 0) {	// (it may open: pickerbased)
				pickerwatch = p;
				pickerwas = false;
				settimer(pickerbased, 0, [], false);
				break;
			}
	switch (kind) {
	case 'move': {
		const i = element(node);
		const [, , sx, sy] = N.viewport();
		const init = {bubbles: true, cancelable: true, composed: true, view: G, clientX: x - sx, clientY: y - sy,
			pageX: x, pageY: y, screenX: x - sx, screenY: y - sy, x: x - sx, y: y - sy, button: 0, buttons: downat ? 1 : 0};
		if (dragmove(i, init))
			return false;
		const prev = over && connected(over) ? over : 0;
		over = i;
		interestat('hover', i);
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
			if (dragging)
				dragcaret(i, x - sx, y - sy);
		}
		return false;
	}
	case 'wheel': {
		const i = element(node) || rootel(), [dx, dy] = key.split(' ').map(Number);
		return !!i && !fire(wrap(i), 'wheel', Object.assign(pointinit(x, y, downat ? 1 : 0), {detail: 0, deltaX: dx, deltaY: dy, deltaMode: 0}), WheelEvent);
	}
	case 'press':
		try {
			if (x < 0 && drag && drag.target && connected(drag.target))
				return release(drag.target, drag.px, drag.py);	// (come up where it was dragged to)
			return x < 0 ? release(0, downx, downy) : press(element(node) || rootel(), x, y);
		} catch (e) {
			report(e);
			return false;
		}
	case 'click': {
		const i = element(node) || rootel();
		clickact = 0;
		if (key === 3) {	// (on a scroll marker or button: what it does is done once this is heard)
			const m = markerat(i, x, y);
			if (!i || !clicked(i, x, y, 0))
				return true;
			if (m && connected(i))
				markclicked(i, m);
			return false;
		}
		if (!i || !clicked(i, x, y, key) || didclick(clickact))
			return true;
		// so does what a button does to a popover or a dialog
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if ((N.name(p) === 'button' || N.name(p) === 'input') && N.ns(p) === 0) {
				if ((N.attr(p, 'popovertarget') !== null || N.attr(p, 'commandfor') !== null) &&
				    !isdisabled(p) && !(wrap(p).form && /^(submit|reset|image)$/.test(N.name(p) === 'button' ? buttontype(p) : lowtype(p))) && buttonworks(p, i))
					return true;
				break;
			}
		// a javascript: link runs here, not in the host
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if (N.name(p) === 'a' && N.attr(p, 'href') !== null) {
				const href = N.attr(p, 'href').trim();
				if (/^javascript:/i.test(href)) {
					runjsurl(href);
					return true;
				}
				// (to elsewhere in the page, the page is told of it)
				const u = N.ns(p) === 0 && N.attr(p, 'download') === null && /^(_self)?$/i.test(wrap(p).target) ? resolve(href) : null, a = u && parseurl(u), b = a && parseurl(pageurl);
				if (b && a.fragment !== null && serialize(a, true) === serialize(b, true)) {
					navigate(href);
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
		usered(i);
		fire(wrap(i), 'input', {bubbles: true, composed: true}, InputEvent);
		fire(wrap(i), 'change', {bubbles: true});
		return false;
	}
	case 'submit':
		if (!maysend(node, x || 0) || !fire(wrap(node), 'submit', {bubbles: true, cancelable: true, submitter: wrap(x || 0)}, SubmitEvent))
			return true;
		if ((x && N.attr(x, 'formmethod') !== null ? wrap(x).formMethod : FORMMETHOD.get.call(wrap(node))) === 'dialog') {
			submitform(node, x || 0);	// (a dialog's: nothing is sent)
			return true;
		}
		return false;
	case 'key': {
		return keyed(node, key, x || 0);
	}
	case 'resize':
		fire(G, 'resize', {}, UIEvent);
		scheduleobserve();
		return false;
	case 'scroll': {
		const at = N.viewport().slice(2).join(' ');
		if (node === -1) {	// what is in view held there (scroll anchoring)
			node = 0;
			if (at === scrolltold)
				return false;
		}
		scrolltold = at;
		if (node && element(node))
			fire(wrap(element(node)), 'scroll', {});
		else
			fire(document, 'scroll', {bubbles: true});
		if (SNAPBASE !== null || CVSTATE.size)
			atframe();
		scrollends(node && element(node) ? element(node) : 0);
		scheduleobserve();
		return false;
	}
	}
	return false;
}

let scrolltold = '0 0';	// where the page was scrolled to when that was last told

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
		const how = roots[k + 2].split(' ');
		hidden(sr, {_host: host, _mode: how[0] === 'closed' ? 'closed' : 'open', _delegates: how.includes('focus'), _slots: how.includes('manual') ? 'manual' : 'named', _clonable: how.includes('clone'), _serial: how.includes('serial'), _declared: true});
		hidden(host, {_shadowroot: sr});
		if (sr._mode === 'open')
			hidden(host, {_shadow: sr});
		SHADOWS.push(sr);
	}
	splittemplates(1);
	for (const s of SHADOWS)
		splittemplates(idof(s));
	for (const s of N.descendants(1, 'name', 'select'))
		oneselected(s, s);
	navigationtiming();
	for (const d of N.descendants(1, 'name', 'details'))
		if (N.ns(d) === 0)
			detailsin(d, true);
	importmaps();
	let before = 0;
	for (const s of N.descendants(1, 'name', 'script')) {
		if (!scriptns(s) || STARTED.has(s))
			continue;
		TOPARSE.add(s);
		const src = scriptsrc(s), type = scripttype(s);
		// (what one that waits is to run is settled as it is parsed)
		if (type !== null && N.ns(s) === 0 && N.attr(s, 'async') !== null && (src !== null || type === 'module')) {
			TOPARSE.delete(s);
			const e = prepare(s, true);
			if (e)
				(e.before = before, launch(e));
			continue;
		}
		if (putoff(s)) {
			putoffscript(s);
			continue;
		}
		before = s;
		const u = type !== null && src !== null && src.trim() !== '' && N.attr(s, 'nomodule') === null ? resolve(src.trim()) : null;
		if (u !== null)
			prefetch(u, scriptmode(s));
	}
	step();
}

const TOPARSE = new Set();	// scripts of the document's, or written into it, that the parser is to come to yet
// a script that waits for all the page to be parsed: a module, or one with defer
const putoff = (s) => {
	const t = scripttype(s);
	return t === 'module' || t === 'classic' && N.ns(s) === 0 && N.attr(s, 'src') !== null && N.attr(s, 'defer') !== null;
};
const DEFERRED = [];	// those, in the document's order
function putoffscript(s) {
	TOPARSE.delete(s);
	const e = prepare(s, true);
	if (!e)
		return;
	if (blocksrender(s))
		e.until = Date.now() + 5000;	// (as launch's)
	let k = DEFERRED.length;
	while (k > 0 && connected(DEFERRED[k - 1].i) && wrap(s).compareDocumentPosition(wrap(DEFERRED[k - 1].i)) & 4)
		k--;
	DEFERRED.splice(k, 0, e);
	readyscript(e, () => e.then && e.then());
}
function parsed() {
	if (readystate !== 'loading')
		return;
	readystate = 'interactive';
	if (!FACESOUT.size)
		fontsok(FONTS);
	fire(document, 'readystatechange', {});
}

function step() {
	let next;
	for (const s of N.descendants(1, 'name', 'script'))
		if (TOPARSE.has(s)) {
			if (!putoff(s)) {
				next = s;
				break;
			}
			putoffscript(s);
		}
	if (next === undefined) {
		// all parsed: then those put off until it was, in order
		parsed();
		mirrorparsed(0);
		if (DEFERRED.length) {
			const e = DEFERRED[0];
			e.then = () => queuetask(() => {
				DEFERRED.shift();
				runscript(e, true);
				queuetask(step);
			});
			if (e.ready)
				e.then();
			return;
		}
		if (HELD.length)
			unheld();
		loaded();
		return;
	}
	mirrorparsed(readystate === 'loading' ? next : 0);
	importmaps();
	parsedto ||= N.create(COMMENT, '', 0);
	lastparsed = next;
	expecting();
	TOPARSE.delete(next);
	const e = prepare(next, true), go = () => {
		if (e)
			runscript(e, true);
		if (HELD.length)
			unheld();
		queuetask(step);
	};
	if (e && e.async && e.src !== null)	// (one that was not there as the page came)
		(launch(e), queuetask(step));
	else if (e && e.src !== null)
		readyscript(e, go);
	else
		go();
}

function loaded() {
	mirrorparsed(0);
	loading = false;
	if (N.computed(rootel() || 1, 'scroll-snap-type') !== 'none')
		atframe();
	for (const i of N.descendants(1, 'name', 'img'))
		imgwait(i);
	for (const i of N.descendants(1, 'name', 'input'))
		if (lowtype(i) === 'image')
			imgwait(i);
	for (const i of N.descendants(1, 'name', 'image'))
		if (N.ns(i) === 1)
			imgwait(i);
	for (const t of FRAMES)
		for (const i of N.descendants(1, 'name', t))
			framewait(i);
	for (const i of [...N.descendants(1, 'name', 'video'), ...N.descendants(1, 'name', 'audio')]) {
		mediachanged(i);
		for (const t of N.descendants(i, 'name', 'track'))
			mediachanged(t);
	}
	for (const i of N.descendants(1, 'name', 'link'))
		linkwait(i, false);
	for (const i of N.descendants(1, 'name', 'style'))
		stylewait(i);
	detailsread();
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
// The window's load event waits for the page's pictures, and those of
// images not in it (HTML 4.8.4.3.5): scripts take their sizes then.  The ones it leaves for the view to come near are
// not among them, and a server that never answers is not waited for
// past LOADWAIT.
const LOADWAIT = 8000;
function whole(until) {
	if ((!N.image(0)[0] || PENDINGSCRIPTS.size || facesasked || [...LOOSEIMG.values()].some((d) => d.st === 0)) && Date.now() < until) {
		settimer(whole, 10, [until], false);
		return;
	}
	TIMERS.delete(imgtimer);
	imgask();	// (each picture's own load event before the window's)
	readystate = 'complete';
	if (!moving)
		N.computed(1, '\0shown');	// (styled, as it is to be shown: that says whether anything moves, which nothing else may ask)
	motion();
	atframe();
	fire(document, 'readystatechange', {});
	for (const e of document.getElementsByTagName('svg'))
		if (N.attr(idof(e), 'onload') !== null)
			fire(e, 'load', {});
	smilhear();
	const ev = trusted(new Event('load'));
	ev._target = document;
	dispatchwindow(ev);
	smilstart();
	dispatchwindow(trusted(new PageTransitionEvent('pageshow', {persisted: false})));
	scheduleobserve();
	settimer(firstpaint, 16, [], false);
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

// modules.js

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
	if (typeof C === 'function' && d.enumerable && d.configurable)
		defineProperty(G, k, {value: C, writable: true, enumerable: false, configurable: true});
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
	importcall,
	importmeta,
	message: gotmessage,
	traversed,
	changed,
};
})
